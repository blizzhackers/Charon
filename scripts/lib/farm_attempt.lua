-- Act I farm episode receipts, independent of the trip's hop receipts.
local stock = require 'lib.supplies'
local trace = {}

local fields = { 'game_id', 'frame', 'player_id', 'ms', 'area', 'difficulty', 'level',
  'xp', 'life', 'max_life', 'mana', 'max_mana', 'gold', 'stash_gold',
  'hp', 'mp', 'rv', 'configured_players' }

local function number(value)
  return type(value) == 'number' and value > -math.huge and value < math.huge and value or nil
end

local function motion()
  local ok, snapshot = pcall(game.motion)
  if ok and type(snapshot) == 'table' and (number(snapshot.game_id) or 0) > 0
    and (number(snapshot.frame) or -1) >= 0 then return snapshot end
end

local function capture(me, ms)
  if not me then return nil, 'player_unavailable' end
  local stamp = motion()
  if not stamp or not number(me.id) or (number(me.area) or 0) <= 0
    or stamp.player_id ~= me.id or stamp.area ~= me.area then return nil, 'native_context_unavailable' end
  ms = number(ms or charon.now())
  if not ms then return nil, 'clock_unavailable' end
  local ok, players = pcall(game.players)
  local count = ok and type(players) == 'table' and number(players.configured)
  local read, counts = pcall(stock.carried, true)
  counts = read and type(counts) == 'table' and counts or {}
  return { game_id = stamp.game_id, frame = stamp.frame, player_id = me.id, ms = ms,
    area = me.area, difficulty = me.difficulty, level = me.level, xp = me.experience,
    life = me.life, max_life = me.max_life, mana = me.mana, max_mana = me.max_mana,
    gold = me.gold, stash_gold = me.stash_gold, hp = counts.hp, mp = counts.mp, rv = counts.rv,
    configured_players = count and count >= 1 and count <= 8 and count % 1 == 0 and count or nil }
end

local function enqueue(m, row)
  local rows = m.data.farm_attempt_rows or {}
  m.data.farm_attempt_rows = rows
  rows[#rows + 1] = row
end

local function finish(m, boundary, successor, endpoint, reason)
  local attempt = m.data.farm_attempt
  m.data.farm_attempt = nil
  local origin = attempt.origin
  if not origin then
    reason = reason or 'origin_unavailable'
  elseif endpoint and (origin.game_id ~= endpoint.game_id or origin.player_id ~= endpoint.player_id) then
    endpoint, reason = nil, 'identity_changed'
  elseif endpoint and (endpoint.frame < origin.frame or endpoint.ms < origin.ms) then
    endpoint, reason = nil, 'clock_regressed'
  end
  enqueue(m, { attempt = attempt, boundary = boundary, successor = successor, endpoint = endpoint, reason = reason })
end

function trace.observe(m, me, ms)
  if not m:is('farm') then return end
  local attempt, area = m.data.farm_attempt, m.data.farm_area
  if attempt and attempt.area == area then return end
  local begin = area and me.act == 0 and me.alive and store.get('bench.farm_attempt_trace') == true
  if not attempt and not begin then return end
  local snapshot, reason = capture(me, ms)
  if attempt then finish(m, 'target_changed', nil, snapshot, reason) end
  if begin then
    local serial = (m.data.farm_attempt_serial or 0) + 1
    attempt = { id = serial, area = area, origin = snapshot, origin_reason = reason }
    m.data.farm_attempt_serial, m.data.farm_attempt = serial, attempt
    enqueue(m, { attempt = attempt, endpoint = snapshot })
  end
end

function trace.exit(m, successor)
  if not m.data.farm_attempt then return end
  local ok, me = pcall(function() if game.ready() then return game.me() end end)
  local endpoint, reason = capture(ok and me)
  finish(m, 'state_exit', successor, endpoint, reason)
end

local function append(parts, prefix, snapshot)
  for _, field in ipairs(fields) do
    parts[#parts + 1] = prefix .. field .. '=' .. tostring(number(snapshot and snapshot[field]) or 'unavailable')
  end
end

function trace.flush(m)
  local rows = m.data.farm_attempt_rows
  if not rows then return end
  m.data.farm_attempt_rows = nil
  for _, row in ipairs(rows) do
    local attempt, endpoint = row.attempt, row.endpoint
    local parts = { row.boundary and 'act1: farm_attempt_end' or 'act1: farm_attempt_start',
      'attempt=' .. attempt.id, 'farm_area=' .. attempt.area,
      'origin_status=' .. (attempt.origin and 'observed' or 'unavailable'),
      'origin_reason=' .. (attempt.origin_reason or 'none') }
    append(parts, 'start_', attempt.origin)
    if row.boundary then
      parts[#parts + 1] = 'boundary=' .. row.boundary
      parts[#parts + 1] = 'successor=' .. (row.successor or 'none')
      parts[#parts + 1] = 'status=' .. (row.reason and 'censored' or 'observed')
      parts[#parts + 1] = 'reason=' .. (row.reason or 'none')
      append(parts, 'end_', endpoint)
    end
    print(table.concat(parts, ' '))
  end
end

function trace.teardown(m)
  if m.data.farm_attempt then finish(m, 'game_teardown', nil, nil, 'world_teardown') end
  trace.flush(m)
end

return trace
