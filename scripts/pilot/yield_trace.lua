-- `yieldtrace` records the selected target of each receipt-backed Charged Bolt.
-- Start rows hold decision snapshots. End rows hold one continuous post-control
-- track's last sample and first lower life. Client life is in game.unit's units.
-- The marker is cast animation evidence. Life and death reflect the whole scene.
local world = require('lib.world')
local trace = {}
trace.__index = trace

local BOLT, CAST, MONSTER = 38, 10, 1
local MAX_PENDING = 2 -- an old lock can end on the frame a new one starts
local MAX_LOCK = 64 -- bound the lifetime of a track even for unusual animation timing

local function finite(n)
  return type(n) == 'number' and n == n and math.abs(n) < math.huge
end

local function life(unit)
  local hp, max, pct = unit.life, unit.max_life, unit.life_percent
  if not finite(hp) or hp < 0 then hp = nil end
  if not finite(max) or max <= 0 then
    -- PushMonster synthesizes 0% when it has no positive denominator.
    if max ~= nil then pct = nil end
    max = nil
  end
  if not finite(pct) or pct < 0 then pct = nil end
  return hp, max, pct
end

-- Fixed scalar key/value records, '-' for unavailable, with enough digits to
-- round-trip the exact fractional positions and client life percentages.
local function emit(event, row, keys)
  local fields = {'yieldtrace v1', event}
  for key in keys:gmatch('%S+') do
    local v = row[key]
    if type(v) == 'number' then v = finite(v) and string.format('%.17g', v) or nil end
    fields[#fields + 1] = key .. '=' .. (v == nil and '-' or tostring(v))
  end
  print(table.concat(fields, '|'))
end

local START_KEYS = 'seq game_id frame script_frame player_id area target_id target_class hostile '
  .. 'source_x source_y target_x target_y target_mode alive life max_life life_pct '
  .. 'bolts estimated_per_bolt phase256 cycle256 speed256 lock_frames due aim_x aim_y'
local END_KEYS = 'seq game_id frame status reason end_frame samples marker_frame first_lower_frame '
  .. 'first_lower_life first_lower_max_life first_lower_life_pct '
  .. 'last_frame last_alive last_mode last_life last_max_life last_life_pct marker_x marker_y last_x last_y'

local function finish(row, status, reason, frame)
  row.status, row.reason, row.end_frame = status, reason, frame
  emit('end', row, END_KEYS)
end

function trace.new()
  return setmetatable({seq = 0, pending = {}}, trace)
end

function trace:start(receipt, me, target, script_frame, bolts, per_bolt, aim)
  if receipt.started ~= true or receipt.skill_id ~= BOLT then return end
  self.seq = self.seq + 1
  local row = {
    seq = self.seq, game_id = charon.game_id and charon.game_id(), frame = receipt.frame,
    script_frame = script_frame, player_id = me.id, area = me.area,
    target_id = target.id, target_class = target.class_id, hostile = world.hostile(target),
    source_x = me.x, source_y = me.y, target_x = target.x, target_y = target.y,
    target_mode = target.mode, alive = target.alive, bolts = bolts, estimated_per_bolt = per_bolt,
    aim_x = aim and aim.x, aim_y = aim and aim.y,
    phase256 = receipt.phase256, cycle256 = receipt.cycle256, speed256 = receipt.speed256,
    samples = 0,
  }
  row.life, row.max_life, row.life_pct = life(target)
  local reason
  -- The intended monster is the one to follow, even for a coordinate cast.
  -- Either kind of receipt proves only the start of the animation.
  local aimed = aim and finite(aim.x) and finite(aim.y) and receipt.x == aim.x and receipt.y == aim.y
    and receipt.target_type == nil and receipt.target_id == nil
  local direct = not aim and receipt.target_type == MONSTER and receipt.target_id == row.target_id
  if not row.game_id or not finite(row.frame) or receipt.player_id ~= row.player_id
      or receipt.area ~= row.area or not (aimed or direct) or receipt.current_skill_id ~= BOLT then
    reason = 'receipt_context'
  elseif not row.hostile or target.alive ~= true or not finite(row.target_class) or target.area ~= row.area then
    reason = 'target_context'
  elseif receipt.after_mode ~= CAST or receipt.ordinary_valid ~= true or not finite(row.phase256)
      or not finite(row.cycle256) or not finite(row.speed256) or row.phase256 ~= 0
      or row.speed256 <= 0 or row.speed256 >= row.cycle256 then
    reason = 'cast_timing'
  else
    -- Same ordinary client pass count as game.cast_animation().
    row.lock_frames = math.ceil(row.cycle256 / row.speed256) - 1
    row.due = row.frame + row.lock_frames
    if row.lock_frames > MAX_LOCK then reason = 'lock_limit' end
  end
  emit('start', row, START_KEYS)
  if #self.pending >= MAX_PENDING then reason = reason or 'pending_limit' end
  if reason then return finish(row, 'censored', reason, row.frame) end
  self.pending[#self.pending + 1] = row
end

function trace:close(reason, frame)
  for _, row in ipairs(self.pending) do finish(row, 'censored', reason, frame) end
  self.pending = {}
end

local function expired(deadline)
  return deadline and charon.wall() >= deadline
end

local function sample(row, frame)
  local unit = game.unit('monster', row.target_id)
  if not unit then return 'missing', 'target_missing' end
  if unit.type ~= 'monster' or unit.id ~= row.target_id or unit.class_id ~= row.target_class
      or unit.area ~= row.area then return 'censored', 'target_identity' end
  if type(unit.alive) ~= 'boolean' then return 'censored', 'target_alive_unknown' end
  row.samples = row.samples + 1
  row.last_frame, row.last_alive, row.last_mode = frame, unit.alive, unit.mode
  row.last_x, row.last_y = unit.x, unit.y
  row.last_life, row.last_max_life, row.last_life_pct = life(unit)
  if not row.first_lower_frame then
    local lower
    if row.life and row.last_life and row.max_life and row.last_max_life then
      lower = row.max_life == row.last_max_life and row.last_life < row.life
    elseif row.life_pct and row.last_life_pct then
      lower = row.last_life_pct < row.life_pct
    end
    if lower then
      row.first_lower_frame = frame
      row.first_lower_life, row.first_lower_max_life = row.last_life, row.last_max_life
      row.first_lower_life_pct = row.last_life_pct
    end
  end
end

local function observe(self, deadline)
  if expired(deadline) then return self:close('budget') end
  if not game.ready() then return self:close('not_ready') end
  local game_id = charon.game_id and charon.game_id()
  if not game_id then return self:close('game_unknown') end
  local _, frame
  if game.trade_trace then _, frame = game.trade_trace(0) end
  if frame == nil and game.net_trace then _, frame = game.net_trace(0) end
  if not finite(frame) then return self:close('frame_unknown') end
  if expired(deadline) then return self:close('budget', frame) end
  local me = game.me()
  if not me or me.alive ~= true then return self:close('player_unavailable', frame) end

  local animation, animation_read
  local index = 1
  while index <= #self.pending do
    local row = self.pending[index]
    local status, reason
    if row.game_id ~= game_id or row.player_id ~= me.id or row.area ~= me.area then
      status, reason = 'censored', 'context_changed'
    elseif frame ~= row.last_frame then
      local next_frame = row.last_frame and (row.last_frame + 1) or row.frame
      if frame ~= next_frame then
        status, reason = 'censored', 'frame_gap'
      elseif expired(deadline) then
        status, reason = 'censored', 'budget'
      else
        status, reason = sample(row, frame)
        if not status and frame < row.due then
          if me.mode ~= CAST then
            status, reason = 'censored', 'cast_interrupted'
          elseif expired(deadline) then
            status, reason = 'censored', 'budget'
          else
            if not animation_read then
              animation = game.animation and game.animation('player', me.id)
              animation_read = true
            end
            if not animation or animation.ordinary_valid ~= true then
              status, reason = 'censored', 'cast_timing_unavailable'
            elseif animation.cycle256 ~= row.cycle256 or animation.speed256 ~= row.speed256
                or animation.phase256 ~= row.phase256 + (frame - row.frame) * row.speed256 then
              status, reason = 'censored', 'cast_interrupted'
            elseif animation.action_kind == 1 and not row.marker_frame then
              row.marker_frame = frame
              row.marker_x, row.marker_y = row.last_x, row.last_y
            end
          end
        end
        if not status then
          if row.last_alive == false then status, reason = 'dead', 'target_dead'
          elseif frame == row.due then status, reason = 'observed', 'lock_end' end
        end
      end
    end
    if status then
      table.remove(self.pending, index)
      finish(row, status, reason, frame)
    else
      index = index + 1
    end
  end
end

function trace:observe(deadline)
  if #self.pending > 0 and not pcall(observe, self, deadline) then
    self:close('observation_error')
  end
end

return trace
