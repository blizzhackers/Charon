-- Travels between levels of the current act, one tick at a time.
--
--   local travel = require 'lib.travel'
--   local trip = travel.new()
--   trip:to(37)                      -- Catacombs Level 4
--   function tick() local status = trip:tick() end  -- 'moving', 'arrived', 'failed'
--
-- Routes come from map.exits: open borders are crossed by walking, stairs and
-- entrances ('warp' exits) by walking to them and using the warp unit. The
-- caller can stop ticking to fight and resume later; the trip replans from
-- wherever the player is.

local move = require 'lib.move'
local stamina = require 'lib.stamina'
local intent = require 'lib.intent'

local travel = {}
travel.__index = travel

local USE_RANGE = 4         -- interact with a warp from this close
local USE_RETRY_MS = 1200
local USE_ATTEMPTS = 6
local CROSS_LEVEL_MS = 5000 -- let a moving border route finish a brief third-area detour
local WARP_DETOUR_MS = 20000 -- a route to a stair may cut a corner of a neighbouring level
local JUMP = 30             -- subtiles: farther than one tick walks, so a stair or portal moved us

local LEG_TOTALS = 'travel.leg_totals.v1'

local function edge_key(from, to, kind)
  return kind .. ':' .. from .. ':' .. to
end

-- One scalar in the process store keeps totals and the stream watermark together.
local function read_leg_totals()
  local saved = store and store.get and store.get(LEG_TOTALS)
  if type(saved) ~= 'string' then return end
  local game_id, frame, rows = saved:match('^(%d+) (%d+)\n(.*)$')
  if not rows then return end
  local totals = {}
  for key, count, ms in rows:gmatch('([%w:]+) (%d+) ([^\n]+)\n') do
    local n, time = tonumber(count), tonumber(ms)
    if n > 0 and time and time > 0 and time < math.huge then totals[key] = {n = n, ms = time} end
  end
  return totals, tonumber(game_id), tonumber(frame)
end

function travel.record_leg(row)
  if not store or not store.get or not store.set or type(row) ~= 'table'
    or (row.kind ~= 'warp' and row.kind ~= 'border') or type(row.elapsed_ms) ~= 'number'
    or not (row.elapsed_ms > 0 and row.elapsed_ms < math.huge) then return false end
  for _, field in ipairs({'game_id', 'end_frame', 'from', 'to'}) do
    local id = row[field]
    if type(id) ~= 'number' or id < 1 or id >= math.huge or id ~= math.floor(id) then return false end
  end
  if row.from == row.to then return false end
  local totals, game_id, frame = read_leg_totals()
  -- Act I delivers one completion stream, in native game/frame order.
  if game_id and (row.game_id < game_id or row.game_id == game_id and row.end_frame <= frame) then return false end
  totals = totals or {}
  for _, key in ipairs({row.kind, edge_key(row.from, row.to, row.kind)}) do
    local old = totals[key] or {n = 0, ms = 0}
    totals[key] = {n = old.n + 1, ms = old.ms + row.elapsed_ms}
  end
  local lines = {string.format('%d %d\n', row.game_id, row.end_frame)}
  for key, total in pairs(totals) do
    lines[#lines + 1] = string.format('%s %d %.17g\n', key, total.n, total.ms)
  end
  store.set(LEG_TOTALS, table.concat(lines))
  return true
end

-- Frozen for one objective comparison. Means describe completed legs only.
function travel.leg_time_snapshot()
  local totals = read_leg_totals()
  local count = totals and ((totals.warp and totals.warp.n or 0) + (totals.border and totals.border.n or 0))
  if not count or count == 0 then return end
  return function(from, to, kind)
    if kind ~= 'warp' and kind ~= 'border' then return end
    local edge = totals[edge_key(from, to, kind)]
    if edge then return edge.ms / edge.n / 1000, 'edge', edge.n end
    local pooled = totals[kind]
    if pooled then return pooled.ms / pooled.n / 1000, 'kind', pooled.n end
  end, count
end

-- Breadth-first route of exits from level `from` to level `to`, or nil.
function travel.route(from, to)
  if from == to then return {} end
  local previous, queue, head = { [from] = false }, { from }, 1
  while queue[head] do
    local level = queue[head]
    head = head + 1
    local ok, exits = pcall(map.exits, level)
    if ok then
      for _, exit in ipairs(exits) do
        if previous[exit.level] == nil then
          previous[exit.level] = { from = level, exit = exit }
          if exit.level == to then
            local hops = {}
            local at = to
            while previous[at] do
              table.insert(hops, 1, { from = previous[at].from, to = at, kind = previous[at].exit.kind,
                x = previous[at].exit.x, y = previous[at].exit.y })
              at = previous[at].from
            end
            return hops
          end
          queue[#queue + 1] = exit.level
        end
      end
    end
  end
end

local function leg_frame(me)
  local motion = game.motion and game.motion()
  if not motion or motion.player_id ~= me.id or motion.area ~= me.area
    or type(motion.game_id) ~= 'number' or not (motion.game_id > 0)
    or type(motion.frame) ~= 'number' or not (motion.frame >= 0) then return end
  return motion.frame, motion.game_id
end

local function remember(sample, me, tick, ms)
  tick, ms = tick or (charon.frame and charon.frame()), ms or charon.now()
  local last = sample.last
  if last.tick ~= tick or last.ms ~= ms or last.area ~= me.area or last.x ~= me.x
    or last.y ~= me.y or last.xp ~= me.experience then
    last.frame, last.game_id = nil, nil
  end
  last.id, last.area, last.x, last.y, last.xp = me.id, me.area, me.x, me.y, me.experience
  last.level = me.level
  last.tick, last.ms = tick, ms
end

local function field_number(value, format)
  return type(value) == 'number' and string.format(format, value) or 'unavailable'
end

local function configured_players()
  if type(game.players) ~= 'function' then return end
  local ok, state = pcall(game.players)
  if not ok or type(state) ~= 'table' then return end
  local count = rawget(state, 'configured')
  if type(count) == 'number' and count >= 1 and count <= 8 and count % 1 == 0 then return count end
end

local function inception_fields(sample)
  return string.format(' trip_target=%s start_level=%s start_configured_players=%s',
    field_number(sample.target, '%d'), field_number(sample.level, '%d'), field_number(sample.configured_players, '%d'))
end

local function interrupt_leg(hop, status, reason, live)
  local sample = hop and hop.sample
  if not sample then return end
  hop.sample = nil
  local last = sample.last
  -- Stamp only an observation made in this tick. Script ticks are not native frames.
  if live and not last.frame and last.tick and charon.frame and charon.frame() == last.tick then
    last.frame, last.game_id = leg_frame(last)
    if last.game_id and last.game_id ~= sample.game_id then status, reason = 'attribution_lost', 'game_changed' end
  end
  -- Elapsed exposure ends at the stamped observation, even if retirement comes later.
  local elapsed
  if last.game_id == sample.game_id then
    if last.frame > sample.frame and last.ms > sample.ms then elapsed = last.ms - sample.ms
    elseif last.frame == sample.frame and last.ms == sample.ms then elapsed = 0 end
  end
  local last_level = last.frame and last.game_id == sample.game_id and last.id == sample.player_id and last.level
  print(string.format('travel: hop_interrupted game_id=%d player_id=%d from=%d to=%d kind=%s start_frame=%d start_ms=%.6f start_x=%.8f start_y=%.8f start_xp=%d last_game_id=%s last_player_id=%d last_frame=%s last_tick=%s last_ms=%.6f last_area=%d last_x=%.8f last_y=%.8f last_xp=%s elapsed_ms=%s status=%s reason=%s%s last_level=%s',
    sample.game_id, sample.player_id, hop.from, hop.to, hop.kind, sample.frame, sample.ms, sample.x, sample.y, sample.xp,
    field_number(last.game_id, '%d'), last.id, field_number(last.frame, '%d'), field_number(last.tick, '%d'),
    last.ms, last.area, last.x, last.y, field_number(last.xp, '%d'), field_number(elapsed, '%.6f'), status, reason,
    inception_fields(sample), field_number(last_level, '%d')))
end

function travel.new(options)
  local trip = setmetatable({ mover = move.new(options), status = 'idle', observe_legs = options and options.observe_legs }, travel)
  trip.mover.purpose = 'travel:border' -- the record's label (lib/intent); begin_hop names the kind of hop
  return trip
end

function travel:to(level, owner)
  if not owner or owner ~= self.leg_owner or level ~= self.target then self.leg_resume = nil end
  interrupt_leg(self.hop, 'abandoned', 'target_replaced', true)
  if self.mover.route_plan then self.mover:stop() end
  self.mover.detour, self.mover.through = nil, nil
  self.target, self.hop, self.status, self.reason = level, nil, 'moving', nil
  self.leg_owner = owner
  return self.status
end

-- Plans the leg in hand again from here: what it should keep off has changed.
function travel:replan()
  if self.status == 'moving' and self.hop and self.mover.status == 'moving' then self.mover:plan(true) end
end

function travel:discard_leg_resume()
  self.leg_resume = nil
  local sample = self.hop and self.hop.sample
  if sample then sample.journey = nil end
end

-- Every handoff retires the attempt. Only a named farm owner can keep its timing origin.
function travel:release_plan(abandon_leg, gear_owner)
  if abandon_leg then self.leg_resume = nil end
  if abandon_leg == 'game_teardown' then
    self.leg_owner = nil
    interrupt_leg(self.hop, 'attribution_lost', 'game_teardown')
  elseif abandon_leg then
    local hop = self.hop
    local sample = gear_owner and gear_owner == self.leg_owner and self.status == 'moving' and hop and hop.sample
    interrupt_leg(hop, 'abandoned', 'handoff', true)
    local last = sample and sample.last
    -- A previous warp send can still take effect even after its arrival evidence is lost.
    if last and (hop.kind ~= 'warp' or hop.attempts == 0) and last.area == hop.from
      and last.game_id == sample.game_id and last.id == sample.player_id
      and ((last.frame > sample.frame and last.ms > sample.ms) or (last.frame == sample.frame and last.ms == sample.ms))
      and type(last.xp) == 'number' and last.xp >= sample.xp
      and last.tick and charon.frame and last.tick == charon.frame() then
      local resume = sample.journey or {origin=sample,from=hop.from,to=hop.to,kind=hop.kind,pauses=0}
      resume.frame, resume.ms, resume.xp = last.frame, last.ms, last.xp
      resume.pauses = resume.pauses + 1
      self.leg_resume = resume
    end
  end
  if self.mover.route_plan then self.mover:release_route_job() end
end

function travel:stop()
  self.leg_resume, self.leg_owner = nil, nil
  interrupt_leg(self.hop, 'abandoned', 'stopped', true)
  self.status = 'idle'
  self.mover:stop()
  self.hop = nil
end

local function begin_sample(me, target)
  if not me.alive or type(me.id) ~= 'number' or type(me.experience) ~= 'number' then return end
  local frame, game_id = leg_frame(me)
  if not frame then return end
  local sample = { game_id = game_id, player_id = me.id, frame = frame, ms = charon.now(),
    x = me.x, y = me.y, xp = me.experience, target = target, level = me.level, last = {} }
  remember(sample, me, nil, sample.ms)
  sample.last.frame, sample.last.game_id = frame, game_id
  sample.configured_players = configured_players()
  return sample
end

local function detour_allowed(hop, now)
  local limit = hop.kind == 'warp' and WARP_DETOUR_MS or CROSS_LEVEL_MS
  return hop.cross_since and now - hop.cross_since < limit
end

-- Called with an already-read player snapshot, also on campaign ticks spent fighting.
function travel:observe_leg(me, tick, ms)
  local resume = self.leg_resume
  if resume and (not me.alive or me.in_town or me.area ~= resume.from or me.id ~= resume.origin.player_id) then
    self.leg_resume = nil
  end
  local hop = self.hop
  local sample = hop and hop.sample
  if not sample then return end
  if self.status == 'failed' then return interrupt_leg(hop, 'failed', 'trip_failed') end
  if self.status ~= 'moving' then return interrupt_leg(hop, 'abandoned', 'trip_released') end
  if not me.alive or me.area == 0 then return interrupt_leg(hop, 'attribution_lost', 'player_unavailable') end
  if me.id ~= sample.player_id then return interrupt_leg(hop, 'attribution_lost', 'player_changed') end
  local last = sample.last
  if me.area ~= last.area then
    local jumped = move.distance(me.x, me.y, last.x, last.y) > JUMP
    local warp = sample.warp
    local from_detour = last.area ~= hop.from
    local lost
    if me.area == hop.to then
      ms = ms or charon.now()
      if hop.kind == 'warp' then
        if not jumped or not warp or from_detour then lost = 'warp_arrival_unproved' end
      elseif jumped then lost = 'incompatible_transition'
      elseif from_detour and not detour_allowed(hop, ms) then
        lost = hop.cross_since and 'detour_expired' or 'unproved_detour'
      end
      local frame, game_id = leg_frame(me)
      if not frame then return interrupt_leg(hop, 'attribution_lost', 'arrival_identity_unavailable') end
      if game_id ~= sample.game_id then return interrupt_leg(hop, 'attribution_lost', 'game_changed') end
      if frame <= sample.frame or ms <= sample.ms then
        return interrupt_leg(hop, 'attribution_lost', 'arrival_clock_unavailable')
      end
      if type(me.experience) ~= 'number' or me.experience < sample.xp then lost = lost or 'arrival_xp_unavailable' end
      if lost then
        remember(sample, me, tick, ms)
        last.frame, last.game_id = frame, game_id
        return interrupt_leg(hop, 'attribution_lost', lost)
      end
      hop.sample = nil
      local row = {game_id=game_id,player_id=sample.player_id,from=hop.from,to=hop.to,kind=hop.kind,
        start_frame=sample.frame,end_frame=frame,start_ms=sample.ms,end_ms=ms,elapsed_ms=ms-sample.ms,
        start_x=sample.x,start_y=sample.y,end_x=me.x,end_y=me.y,start_xp=sample.xp,end_xp=me.experience,
        warp_id=warp and warp.id}
      local endpoint_fields = string.format(' end_level=%s end_configured_players=%s',
        field_number(me.level, '%d'), field_number(configured_players(), '%d'))
      local journey = sample.journey
      if journey then
        local origin = journey.origin
        local elapsed = ms - origin.ms
        local banked = travel.record_leg {game_id=game_id,end_frame=frame,from=hop.from,to=hop.to,kind=hop.kind,elapsed_ms=elapsed}
        print(string.format('travel: hop_journey scope=gear_continuation game_id=%d player_id=%d from=%d to=%d kind=%s start_frame=%d resumed_frame=%d end_frame=%d start_ms=%.6f end_ms=%.6f elapsed_ms=%.6f gear_pauses=%d banked=%s%s%s',
          game_id, sample.player_id, hop.from, hop.to, hop.kind, origin.frame, sample.frame, frame, origin.ms, ms,
          elapsed, journey.pauses, tostring(banked), inception_fields(origin), endpoint_fields))
      else
        travel.record_leg(row)
      end
      print(string.format('travel: hop_observed game_id=%d player_id=%d from=%d to=%d kind=%s start_frame=%d end_frame=%d start_ms=%.6f end_ms=%.6f elapsed_ms=%.6f start_x=%.8f start_y=%.8f end_x=%.8f end_y=%.8f start_xp=%d end_xp=%d warp_id=%s%s%s',
        row.game_id, row.player_id, row.from, row.to, row.kind, row.start_frame, row.end_frame, row.start_ms,
        row.end_ms, row.elapsed_ms, row.start_x, row.start_y, row.end_x, row.end_y, row.start_xp, row.end_xp,
        row.warp_id and tostring(row.warp_id) or 'none', inception_fields(sample), endpoint_fields))
      return
    elseif jumped or me.area == self.target then
      lost = 'incompatible_transition'
    elseif from_detour and me.area == hop.from and hop.cross_since and not detour_allowed(hop, ms or charon.now()) then
      lost = 'detour_expired'
    end
    if lost then
      remember(sample, me, tick, ms)
      return interrupt_leg(hop, 'attribution_lost', lost, true)
    end
  end
  local warp = sample.warp
  if warp and (me.area ~= hop.from or move.distance(me.x, me.y, warp.x, warp.y) > USE_RANGE) then sample.warp = nil end
  remember(sample, me, tick, ms)
end

-- Starts the hop out of the current level toward the target.
function travel:begin_hop(me)
  local resume = self.leg_resume
  self.leg_resume = nil
  interrupt_leg(self.hop, 'attribution_lost', 'hop_replaced', true)
  local area = me.area
  if self.mover.route_plan then self.mover:stop() end
  local route = travel.route(area, self.target)
  if not route or #route == 0 then
    self.status, self.reason = 'failed', 'no route from ' .. area .. ' to ' .. self.target
    return
  end
  local hop = route[1]
  self.hop = { from = area, to = hop.to, kind = hop.kind, x = hop.x, y = hop.y, attempts = 0, used_at = 0 }
  if self.observe_legs then
    local sample = begin_sample(me, self.target)
    if sample and resume and area == resume.from and hop.to == resume.to and hop.kind == resume.kind
      and sample.game_id == resume.origin.game_id and sample.player_id == resume.origin.player_id
      and sample.frame > resume.frame and sample.ms > resume.ms and sample.xp >= resume.xp then
      sample.journey = resume
    end
    self.hop.sample = sample
  end
  if hop.kind == 'warp' then
    self.mover.purpose = 'travel:warp'
    self.mover:to(hop.x, hop.y)
  else
    self.mover.purpose = 'travel:border'
    self.mover:to_level(hop.to)
  end
  print(string.format('travel: %s -> %s (%s)', game.level_name(area), game.level_name(hop.to), hop.kind))
end

-- The warp unit standing at an exit; warps are only known once nearby.
local function warp_at(x, y)
  local best, best_distance
  for _, unit in ipairs(game.units('warp')) do
    local d = move.distance(unit.x, unit.y, x, y)
    if d < 12 and (not best_distance or d < best_distance) then best, best_distance = unit, d end
  end
  return best
end

-- A passage bias may use only the current issued/live leg, without route search.
function travel:dodge_heading(me)
  local hop, mover = self.hop, self.mover
  if self.status ~= 'moving' or not hop or hop.from ~= me.area or me.area == self.target
    or mover.status ~= 'moving' or mover.door
    or (hop.kind == 'warp' and move.distance(me.x, me.y, hop.x, hop.y) <= USE_RANGE + 2) then return end
  return mover:heading(me)
end

function travel:tick()
  if self.status ~= 'moving' then return self.status end
  -- Ticking the retired hop before farm entry is a different execution path.
  if self.leg_resume and self.hop then self.leg_resume = nil end
  local me = game.me()
  self:observe_leg(me)
  local hop = self.hop
  -- Walking over an open border is continuous; a stair or portal is a jump.
  local last = self.last
  local jumped = last and last.area ~= me.area and move.distance(me.x, me.y, last.x, last.y) > JUMP
  self.last = { x = me.x, y = me.y, area = me.area }
  if hop and (me.area == hop.from or me.area == hop.to) then hop.cross_since = nil end
  if me.area == self.target then
    self.status = 'arrived'
    self.mover:stop()
    return self.status
  end
  if hop and me.area ~= hop.from and me.area ~= hop.to then
    -- The planned path left the hop's level for a neighbour (an open border
    -- beside the route). Keep following it: planning again from each side sent
    -- the player back and forth across the border indefinitely. A jump put us
    -- somewhere the old path does not lead, so that plans again at once.
    hop.cross_since = hop.cross_since or charon.now()
    local within_detour = not jumped and detour_allowed(hop, charon.now())
    local status = self.mover.status
    if within_detour and (hop.kind == 'warp' or not self.mover.route_plan) and status == 'moving' then
      status = self.mover:tick()
      if status == 'moving' then return self.status end
    end
    if not jumped and status == 'failed' then
      interrupt_leg(hop, 'failed', 'detour_mover_failed', true)
    elseif not jumped and not within_detour then
      interrupt_leg(hop, 'attribution_lost', 'detour_expired', true)
    end
    -- A failed replan or expired detour releases ownership to the actual area.
    self:begin_hop(me)
    return self.status
  end
  if not hop or hop.from ~= me.area then
    -- New level, or a fight moved us: plan the next hop from here.
    self:begin_hop(me)
    return self.status
  end
  if hop.kind ~= 'warp' then
    local status = self.mover:tick()
    if status == 'failed' or status == 'idle' then
      -- Replan a few times; monsters or doors can block a border briefly.
      hop.attempts = hop.attempts + 1
      if hop.attempts > 3 then
        self.status, self.reason = 'failed', 'stuck before ' .. game.level_name(hop.to) .. ': ' .. tostring(self.mover.reason)
        interrupt_leg(hop, 'failed', 'border_retries_exhausted', true)
      else
        map.invalidate()
        self.mover:to_level(hop.to)
      end
    end
    return self.status
  end
  local d = move.distance(me.x, me.y, hop.x, hop.y)
  if d > USE_RANGE + 2 then
    if hop.sample then hop.sample.warp = nil end
    -- Visibility for a still approach: what the mover is waiting on, each 5 s that
    -- she has not moved for 3 (a farm trip in the Black Marsh stood 154 s, reported
    -- as moving, sending nothing).
    local t = charon.now()
    if not self.still or self.still.x ~= me.x or self.still.y ~= me.y then
      self.still = { x = me.x, y = me.y, since = t }
    elseif t - self.still.since >= 3000 and t - (self.still.logged or 0) >= 5000 then
      self.still.logged = t
      local mv = self.mover
      local plan = mv.route_plan
      local holder = map.route_job_holder and map.route_job_holder()
      local outcomes = {}
      for key, entry in pairs(mv.route_tally or {}) do outcomes[#outcomes + 1] = string.format('%s %d/%d/%.1fms', key, entry.n, entry.work, entry.ms or 0) end
      table.sort(outcomes)
      print(string.format('travel: still %.0f s approaching %s (%.1f away): mover %s/%s, plan %s%s (%s, %s work in %s steps), waypoint %s/%s, door %s, object %s, replan %s, retry in %s, ready %s, mode %s, searches begun %s, last ended %s, open search %s since %s (%s), outcomes [%s]',
        (t - self.still.since) / 1000, game.level_name(hop.to), d, tostring(mv.status), tostring(mv.reason),
        plan and (plan.job and 'job' or 'unbegun') or 'none', plan and plan.found and ' found' or '', tostring(plan and plan.phase), tostring(plan and plan.work), tostring(plan and plan.steps),
        tostring(mv.index), tostring(mv.path and #mv.path), tostring(mv.door and mv.door.id),
        tostring(mv.object_action ~= nil), tostring(mv.replan_pending), tostring(mv.retry_at and (mv.retry_at - t)),
        tostring(act.ready()), tostring(me.mode), tostring(mv.route_begins), tostring(mv.route_ended),
        tostring(holder and holder.owner), tostring(holder and holder.frame), tostring(holder and holder.state), table.concat(outcomes, ', ')))
    end
    local status = self.mover:tick()
    if status == 'arrived' or status == 'idle' then self.mover:to(hop.x, hop.y) end
    if status == 'failed' then
      self.status, self.reason = 'failed', 'cannot reach the way to ' .. game.level_name(hop.to)
      interrupt_leg(hop, 'failed', 'warp_approach_failed', true)
      print(string.format('travel: way to %s at (%d,%d) is %.1f away from (%.1f,%.1f): %s', game.level_name(hop.to),
        hop.x, hop.y, d, me.x, me.y, tostring(self.mover.reason)))
    end
    return self.status
  end
  -- Direct warp use supersedes the planner, but an outstanding object
  -- interaction still needs its receipt.
  self:release_plan()
  if self.mover.async_routes and self.mover:owns_object() then
    self.mover:tick()
    return self.status
  end
  local warp = warp_at(hop.x, hop.y)
  if not warp then
    self.status, self.reason = 'failed', 'no warp unit near the exit to ' .. game.level_name(hop.to)
    interrupt_leg(hop, 'failed', 'warp_not_loaded', true)
    return self.status
  end
  if move.distance(me.x, me.y, warp.x, warp.y) > USE_RANGE then
    if charon.now() - hop.used_at > 600 and act.ready() then
      intent.purpose, intent.step = 'travel:warp', hop.used_at > 0 and 'resend' or nil
      act.move(math.floor(warp.x), math.floor(warp.y), stamina.walk(me))
      if hop.sample then hop.sample.warp = nil end
      hop.used_at = charon.now()
    end
  -- The retry waits on the last use only: the step that brought her within
  -- range is no reason to stand (it held her up to 1.2 s at every warp).
  elseif charon.now() - (hop.interacted_at or -math.huge) > USE_RETRY_MS and act.ready() then
    hop.attempts = hop.attempts + 1
    if hop.attempts > USE_ATTEMPTS then
      self.status, self.reason = 'failed', 'warp to ' .. game.level_name(hop.to) .. ' does not respond'
      interrupt_leg(hop, 'failed', 'warp_attempts_exhausted', true)
      return self.status
    end
    intent.purpose, intent.step = 'travel:warp', hop.attempts > 1 and 'resend' or nil
    local attempted = act.interact(warp)
    if hop.sample then
      hop.sample.warp = attempted ~= false and warp.id and { id = warp.id, x = warp.x, y = warp.y } or nil
    end
    hop.used_at, hop.interacted_at = charon.now(), charon.now()
  end
  return self.status
end

return travel
