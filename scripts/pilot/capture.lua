-- Typed capture of what the pilot asks of the game, tick by tick, and replay of it.
--
--   local capture = require('pilot.capture')
--   local rec = capture.new({ owner = function() return bot.state end })
--   rec:wrap()                          -- every request through `act` and `town` is recorded
--   rec:begin_tick(frame) ... rec:end_tick()
--   rec:requests()                      -- { {frame, kind, target, owner, purpose, ...}, ... }
--
-- Each tick is one record: the epochs it ran in (game id, area, player id, client frame),
-- the clocks it read at its start (`charon.now`, `charon.wall`), every request sent in it
-- with its owner (the machine's state) and its label (lib/intent), and the receipts that
-- settled in it (lib/action's tally, by kind: proved and failed). Requests are every
-- function of `act` but its two queries, and the requests of `town` (README tables).
--
-- With `reads = true` the replies of the client are recorded too: every call into `game`,
-- `map`, `charon`, `act` and `town`, its arguments and what it returned (deep copies).
-- `capture.replay(ticks)` then stands in for those bindings and answers each call with
-- the recorded reply, in order, so a fresh script state fed the same ticks must ask for
-- the same requests; the first call that differs from the record is an error that says
-- where. A reply holding a function or a userdata (a native job's handle, a closure) is
-- not replayable, and the tick says so (`unreplayable`).
--
-- Bounded: the last `limit` ticks are kept (250 by default, ten seconds at 25 frames a
-- second), each with at most `per_tick` requests and, with reads, `per_tick_reads` replies;
-- a tick that had more says how many it dropped. Teardown: the wrappers sit on the
-- binding tables of this Lua state and go with it (a new game, a reload); `unwrap`
-- takes them off earlier.
local capture = {}
capture.__index = capture

-- `act` functions that only read: everything else in `act` sends.
local ACT_QUERIES = { ready = true, equip_action = true }
-- `town` functions that send (README, `town`): the rest read.
local TOWN_REQUESTS = { trade = true, dismiss = true, close = true, respec = true, buy = true, sell = true,
  repair_all = true, hire = true, mercenary_equip = true, mercenary_unequip = true, mercenary_drink = true,
  resurrect = true }
local READ_TABLES = { 'game', 'map', 'charon' }

local function pack(...) return { n = select('#', ...), ... } end

-- What a request was aimed at, as one string: a unit or item by id, a point by its
-- coordinates, a plain value as itself.
local function target_of(args)
  local parts = {}
  for i = 1, args.n do
    local v = args[i]
    if type(v) == 'table' then
      local id = rawget(v, 'id')
      if id ~= nil then parts[#parts + 1] = '#' .. tostring(id)
      elseif rawget(v, 'x') ~= nil then parts[#parts + 1] = tostring(rawget(v, 'x')) .. ',' .. tostring(rawget(v, 'y'))
      else parts[#parts + 1] = '{}' end
    elseif type(v) == 'number' then
      parts[#parts + 1] = v == math.floor(v) and string.format('%d', v) or string.format('%.3f', v)
    else
      parts[#parts + 1] = tostring(v)
    end
  end
  return table.concat(parts, ' ')
end

-- A deep copy of a reply, or nil and false when it cannot be replayed.
local function copy(value, seen)
  local kind = type(value)
  if kind == 'function' or kind == 'userdata' or kind == 'thread' then return nil, false end
  if kind ~= 'table' then return value, true end
  seen = seen or {}
  if seen[value] then return seen[value], true end
  local out = {}
  seen[value] = out
  for k, v in pairs(value) do
    local ck, okk = copy(k, seen)
    local cv, okv = copy(v, seen)
    if not (okk and okv) then return nil, false end
    out[ck] = cv
  end
  if getmetatable(value) ~= nil then return nil, false end
  return out, true
end

function capture.new(options)
  options = options or {}
  return setmetatable({
    limit = options.limit or 250,
    per_tick = options.per_tick or 64,
    per_tick_reads = options.per_tick_reads or 20000,
    reads = options.reads or false,
    -- (observe = false: a recorder that reads nothing of its own, as under a replay.)
    observe = not options.reads and options.observe ~= false,
    owner = options.owner or function() return nil end,
    ticks = {},
    first = 1,
    current = nil,
    originals = {},
    sequence = 0,
  }, capture)
end

function capture:begin_tick(frame)
  local tally = self.tally_source and self.tally_source() or nil
  local before = {}
  for name, row in pairs(tally or {}) do before[name] = { done = row.done or 0, failed = row.failed or 0 } end
  -- (With reads, the epochs and clocks are among the recorded replies, and nothing is
  -- read here: a replay must meet exactly the calls the script made. Likewise for a
  -- recorder made with observe = false.)
  local live = self.observe
  local tick = {
    frame = frame or (live and charon and charon.frame and charon.frame()) or nil,
    game = live and charon and charon.game_id and charon.game_id() or nil,
    now = live and charon and charon.now and charon.now() or nil,
    wall = live and charon and charon.wall and charon.wall() or nil,
    area = nil, player = nil, -- (capture:epoch, from the pipeline's own read of her)
    requests = {}, dropped = 0, replies = self.reads and {} or nil, dropped_reads = 0,
    receipts = nil, before = before,
  }
  self.current = tick
end

-- The area and player the tick ran for, from the snapshot the pipeline already took
-- (no read of its own: an extra snapshot a frame would change what the game allocates).
function capture:epoch(me)
  if self.current and me then self.current.area, self.current.player = me.area, me.id end
end

function capture:end_tick()
  local tick = self.current
  if not tick then return end
  self.current = nil
  local tally = self.tally_source and self.tally_source() or nil
  local receipts
  for name, row in pairs(tally or {}) do
    local was = tick.before[name] or { done = 0, failed = 0 }
    local done, failed = (row.done or 0) - was.done, (row.failed or 0) - was.failed
    if done ~= 0 or failed ~= 0 then
      receipts = receipts or {}
      receipts[name] = { done = done, failed = failed }
    end
  end
  tick.receipts, tick.before = receipts, nil
  local ticks = self.ticks
  ticks[#ticks + 1] = tick
  if #ticks - self.first + 1 > self.limit then
    ticks[self.first] = nil
    self.first = self.first + 1
  end
end

-- The kept ticks, oldest first.
function capture:kept()
  local out = {}
  for i = self.first, #self.ticks do out[#out + 1] = self.ticks[i] end
  return out
end

-- Every kept request, oldest first.
function capture:requests()
  local out = {}
  for _, tick in ipairs(self:kept()) do
    for _, request in ipairs(tick.requests) do out[#out + 1] = request end
  end
  return out
end

function capture:note_request(kind, args, result)
  local tick = self.current
  if not tick then return end
  if #tick.requests >= self.per_tick then tick.dropped = tick.dropped + 1; return end
  self.sequence = self.sequence + 1
  local intent = package.loaded['lib.intent']
  tick.requests[#tick.requests + 1] = { sequence = self.sequence, frame = tick.frame, game = tick.game,
    kind = kind, target = target_of(args), owner = self.owner(), purpose = intent and intent.purpose or nil,
    result = result and result.n > 0 and target_of(result) or nil }
end

function capture:note_read(kind, args, result)
  local tick = self.current
  if not tick or not tick.replies then return end
  if #tick.replies >= self.per_tick_reads then tick.dropped_reads = tick.dropped_reads + 1; return end
  local saved, ok = copy(result)
  local given = copy(args)
  if not ok then tick.unreplayable = tick.unreplayable or kind end
  tick.replies[#tick.replies + 1] = { kind = kind, args = given, result = saved }
end

-- Puts the recorder around the bindings of this Lua state.
function capture:wrap()
  local function around(table_name, name, request)
    local t = _G[table_name]
    local native = t and t[name]
    if type(native) ~= 'function' then return end
    self.originals[#self.originals + 1] = { table_name, name, native }
    local kind = table_name .. '.' .. name
    t[name] = function(...)
      local args = pack(...)
      local result = pack(native(...))
      if request then self:note_request(kind, args, result) end
      if self.reads then self:note_read(kind, args, result) end
      return unpack(result, 1, result.n)
    end
  end
  for _, table_name in ipairs({ 'act', 'town' }) do
    local t = _G[table_name]
    local names = {}
    for name in pairs(t or {}) do names[#names + 1] = name end
    table.sort(names)
    for _, name in ipairs(names) do
      local request = table_name == 'act' and not ACT_QUERIES[name] or table_name == 'town' and TOWN_REQUESTS[name]
      if request or self.reads then around(table_name, name, request) end
    end
  end
  if self.reads then
    for _, table_name in ipairs(READ_TABLES) do
      local names = {}
      for name in pairs(_G[table_name] or {}) do names[#names + 1] = name end
      table.sort(names)
      for _, name in ipairs(names) do around(table_name, name, false) end
    end
  end
  self.tally_source = function()
    local action = package.loaded['lib.action']
    return action and action.tally
  end
  return self
end

function capture:unwrap()
  for i = #self.originals, 1, -1 do
    local entry = self.originals[i]
    _G[entry[1]][entry[2]] = entry[3]
  end
  self.originals = {}
end

-- Stands in for the bindings with the replies of `ticks` (recorded with reads): returns a
-- table of fake `game`, `map`, `charon`, `act` and `town` for the caller to install as
-- globals, and `step(tick_index)` to move to the next recorded tick. A call that is not
-- the next one recorded is an error naming the tick and the call.
function capture.replay(ticks)
  local index, position = 1, 0
  local replayer = {}
  local function answer(kind, ...)
    local tick = ticks[index]
    assert(tick and tick.replies, 'replay: no recorded tick ' .. tostring(index))
    assert(not tick.unreplayable, 'replay: tick ' .. index .. ' holds an unreplayable reply from ' .. tostring(tick.unreplayable))
    position = position + 1
    local reply = tick.replies[position]
    if not reply or reply.kind ~= kind then
      error(string.format('replay diverged in tick %d at call %d: recorded %s, asked %s', index, position,
        reply and reply.kind or 'nothing', kind), 2)
    end
    local result = copy(reply.result)
    return unpack(result, 1, result.n)
  end
  local fakes = {}
  local kinds = {}
  for _, tick in ipairs(ticks) do
    for _, reply in ipairs(tick.replies or {}) do kinds[reply.kind] = true end
  end
  for kind in pairs(kinds) do
    local table_name, name = kind:match('^(%w+)%.(.+)$')
    fakes[table_name] = fakes[table_name] or {}
    fakes[table_name][name] = function(...) return answer(kind, ...) end
  end
  replayer.globals = fakes
  function replayer.step(i)
    local tick = ticks[index]
    assert(not tick or position == #(tick.replies or {}),
      string.format('replay diverged in tick %d: %d of %d recorded calls were asked', index, position, tick and #tick.replies or 0))
    index, position = i or index + 1, 0
  end
  return replayer
end

-- No recorder: what game/pilot.lua runs when `pilot.capture` is not set in the store.
local OFF = { begin_tick = function() end, end_tick = function() end, epoch = function() end }
function capture.off() return OFF end

-- The pilot's own recorder: requests and receipts only (no reads), the last 250 ticks.
function capture.install(P)
  local recorder = capture.new({ owner = function() return P.bot and P.bot.state end })
  recorder:wrap()
  P.capture = recorder
  return recorder
end

return capture
