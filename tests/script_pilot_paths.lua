-- The driver paths of facts 3, 5, 6 and 9 (scripts/pilot/DESIGN.md section 8), the stale
-- replies across a reset, and a route job across an area change, through both real
-- dispatchers (work/yarb/council/m0-sol-3.md, "Disposition of the remaining gaps"). Each case
-- is one scenario of tests/pilot_world.lua played by game/act1.lua and by game/pilot.lua with
-- the same client replies at the same frames; where a case needs a shared library the world
-- stubs (lib/move, lib/travel, lib/services), the scenario puts the real one back. Every
-- assertion names its fact and the driver that failed it, and the two runs must ask the same
-- requests and make the same transitions. The library oracles of the same facts stay in
-- tests/script_pilot_fixtures.lua.
--
-- Run from tests/script_pilot_fixtures.lua; paths are relative to the repository root.
local PW = dofile('tests/pilot_world.lua')
local TOWN, COLD_PLAINS = PW.TOWN, PW.COLD_PLAINS
local DRIVERS = { 'scripts/game/act1.lua', 'scripts/game/pilot.lua' }

local function frame_of(line) return tonumber(line:match('^f(%d+)')) end
local function find(list, pattern, from)
  for i = from or 1, #list do if list[i]:find(pattern, 1, true) then return i, list[i] end end
end
local function count(list, pattern)
  local n = 0
  for _, line in ipairs(list) do if line:find(pattern, 1, true) then n = n + 1 end end
  return n
end
local function logged(W, pattern) return find(W.log, pattern) ~= nil end

local function each(name, scenario, check)
  local runs = {}
  for _, driver in ipairs(DRIVERS) do
    local W = PW.run(driver, scenario)
    local function expect(condition, message)
      if not condition then
        local nl = string.char(10)
        local trace = os.getenv('PILOT_FIXTURE_TRACE') and (nl .. table.concat(W.requests, nl) .. nl .. '--' .. nl
          .. table.concat(W.transitions, nl) .. nl .. '--' .. nl .. table.concat(W.log, nl) .. nl .. tostring(W.error)) or ''
        error(message .. ' [' .. driver .. ']' .. trace, 0)
      end
    end
    if os.getenv('PILOT_DUMP') == name then print(name .. ' ' .. driver); print(table.concat(W.requests, string.char(10))); print(table.concat(W.transitions, string.char(10))) end
    check(W, expect, driver)
    runs[#runs + 1] = W
  end
  PW.compare(name, runs[1].requests, runs[2].requests, 'requests')
  PW.compare(name, runs[1].transitions, runs[2].transitions, 'transitions')
  return runs[1], runs[2]
end

local FIELD = { ['act1.build'] = 'level12', ['act1.Diff.waypoints_read'] = true }
local function field(extra)
  local store = {}
  for k, v in pairs(FIELD) do store[k] = v end
  for k, v in pairs(extra or {}) do store[k] = v end
  return store
end

------------------------------------------------------------------------------
-- Fact 3. A waypoint the map lists in a room that is shown but not filled: a bounded step
-- away and back, and proof that the room was filled, before the click (activate_waypoint
-- with the real lib/roomsetup).
------------------------------------------------------------------------------
do
  local ROOM = { x = 495, y = 495, width = 15, height = 15 }
  local function room_setup(W)
    W.shown, W.filled = 5, false
    local place = W.place
    function W:place()
      place(self)
      if not self.filled then -- the server has shown the room and not filled it: no waypoint object
        for i = #self.objects, 1, -1 do if self.objects[i].waypoint then table.remove(self.objects, i) end end
      end
    end
    W:place()
    map.room_state = function(x, y)
      if W.me.area == COLD_PLAINS and x >= ROOM.x and x < ROOM.x + ROOM.width and y >= ROOM.y and y < ROOM.y + ROOM.height then
        return { live = true, near = true, level = COLD_PLAINS, x = ROOM.x, y = ROOM.y, width = ROOM.width,
          height = ROOM.height, units = { object = W.filled and 1 or 0 } }
      end
    end
    map.rooms_shown = function() return W.shown end
    map.fresh_room = function() return { center_x = 530, center_y = 500, neighbour_x = 545, neighbour_y = 500 } end
  end
  each('fact 3 room fill', { area = COLD_PLAINS, level = 7, frames = 20, waypoints = { [TOWN] = true }, store = field(),
    setup = room_setup,
    script = function(W)
      -- A room the server had not made, shown once she is 12 subtiles out; the waypoint's room
      -- filled (its object sent) three frames later.
      if not W.made and W.me.x >= 515 then W.made = W.frame; W.shown = 6 end
      if W.made and not W.filled and W.frame == W.made + 3 then W.filled, W.filled_at = true, W.frame; W:place() end
      if W.ui.waypoint then W.waypoints[W.me.area] = true end -- the panel lists the waypoint it opened at
    end },
    function(W, expect)
      local entered = find(W.transitions, '-> activate_waypoint')
      expect(entered, 'fact 3: the unknown anchor waypoint is taken')
      local click = select(2, find(W.requests, 'act.interact 903'))
      expect(W.made and W.filled_at, 'fact 3: she steps out toward the room beside one the server has not made')
      expect(click and frame_of(click) >= W.filled_at, 'fact 3: the fill is proved before the waypoint is clicked')
      expect(logged(W, 'roomsetup: the server has shown a room it had not made before (6 of this level now)'),
        'fact 3: a newly shown room turns her back toward the spot')
      expect(count(W.requests, 'act.interact 903') == 1 and find(W.transitions, 'activate_waypoint -> '),
        'fact 3: one click after the fill opens the panel')
      expect(count(W.log, 'roomsetup: the room at (503,500) is shown') == 1, 'fact 3: one trip out and back, asked once')
    end)
end

------------------------------------------------------------------------------
-- Fact 5. Admission proves neither displacement nor the exact goal. The stall clock starts
-- on the first admitted movement after combat releases ownership, and an unchanged resend
-- cannot reset it (the travel state's trip with the real lib/move; the fight holds the tick).
------------------------------------------------------------------------------
-- The world for a real mover: straight routes, a walk of half a subtile a frame toward the
-- last coordinate asked for, unless `W.blocked`; the trip walks to a point east of her.
local function real_trip(W)
  package.loaded['lib.move'] = nil
  local move = require('lib.move')
  map.path = function(x, y, options)
    local path, step = {}, (options and options.step) or 15
    local sx = math.floor(W.me.x)
    local n = math.max(1, math.ceil(math.abs(x - sx) / step))
    for i = 1, n do path[i] = { x = math.floor(sx + (x - sx) * i / n), y = math.floor(y) } end
    return path
  end
  map.line_clear = function() return true end
  W.invalidations = {}
  map.invalidate = function(what) W.invalidations[#W.invalidations + 1] = W.frame end
  local move_request = act.move
  act.move = function(x, y, ...) W.goal = { x = x, y = y }; return move_request(x, y, ...) end
  local trip = package.loaded['lib.travel'].new()
  trip.mover = move.new({ purpose = 'travel:fixture' })
  trip.hop = { from = COLD_PLAINS }
  function trip:to(goal) self.target, self.status = goal, 'moving'; W:request('trip.to', goal); self.mover:to(560, 500) end
  function trip:tick() self.status = self.mover:tick(); return self.status end
  W.trip = trip
end
local function walk(W)
  local goal, me = W.goal, W.me
  if not goal or W.blocked or not me.alive then me.mode = 1; return end
  local dx, dy = goal.x + 0.5 - me.x, goal.y + 0.5 - me.y
  local d = math.sqrt(dx * dx + dy * dy)
  if d < 0.1 then me.mode = 1; return end
  local step = math.min(0.5, d)
  me.x, me.y, me.mode = me.x + dx * step / d, me.y + dy * step / d, 2
end
do
  each('fact 5 stall clock', { area = COLD_PLAINS, level = 7, frames = 90, store = field(), setup = real_trip,
    loaded = function(W)
      W.hostiles = { { id = 60, class_id = 5, name = 'Zombie', alive = true, area = COLD_PLAINS, x = 505, y = 500, life_percent = 100 } }
      W.trip:to(37)
      W.machine:go('travel', 'fixture')
    end,
    script = function(W)
      walk(W)
      if not W.killed and not W.hostiles[1].alive then W.killed = W.frame end
      -- After the fight she is held where she stands: the leg is admitted and never walked.
      if W.killed and not W.blocked and W.frame > W.killed then W.blocked = W.frame end
    end },
    function(W, expect)
      expect(W.killed, 'fact 5: the fight on her line holds the trip')
      local last_cast, first = 0, nil
      for _, line in ipairs(W.requests) do
        if line:find('act.cast_at', 1, true) then last_cast = frame_of(line) end
        if not first and line:find('act.move 515,500', 1, true) then first = frame_of(line) end
      end
      expect(first and first > last_cast, 'fact 5: the first admitted trip request comes after combat releases the tick')
      local resends = 0
      for _, line in ipairs(W.requests) do
        if line:find('act.move 515,500', 1, true) and frame_of(line) > first and frame_of(line) < first + 38 then resends = resends + 1 end
      end
      expect(resends >= 2, 'fact 5: the unchanged leg is asked again while she does not move')
      -- STUCK_MS (1,500 ms) after the first admitted request, on 40 ms frames: the 38th frame.
      expect(W.invalidations[1] == first + 38,
        'fact 5: the stall clock runs from the first admitted request after the fight, and a resend does not restart it')
    end)
end

------------------------------------------------------------------------------
-- Fact 6. Doors and breakables block otherwise valid routes: one object request, proved by its
-- observed mode. The trip's mover owns the request across a combat hold (no second request, the
-- break seen after the fight proves it), and a replaced route retires it (a late break is not
-- credited).
------------------------------------------------------------------------------
local function barrel_world(W)
  real_trip(W)
  W.barrel = { id = 950, class_id = 7, name = 'Barrel', operate = 5, mode = 0, x = 507, y = 500 }
  local place = W.place
  function W:place()
    place(self)
    if self.me.area == COLD_PLAINS then self.objects[#self.objects + 1] = self.barrel end
  end
  W:place()
end
for _, replaced in ipairs({ false, true }) do
  each(replaced and 'fact 6 route replaced' or 'fact 6 combat hold', { area = COLD_PLAINS, level = 7, frames = 40,
    store = field(), setup = barrel_world,
    loaded = function(W) W.trip:to(37); W.machine:go('travel', 'fixture') end,
    script = function(W)
      walk(W)
      local i = not W.asked and find(W.requests, 'act.interact 950')
      if i then
        W.asked = frame_of(W.requests[i])
        W.receipt = W.trip.mover.object_action
        if replaced then
          W.trip:to(37); W.trip.mover:to(440, 500) -- the parent replaces the route while the break is pending
        else
          W.hostiles = { { id = 61, class_id = 5, name = 'Zombie', alive = true, area = COLD_PLAINS, x = math.floor(W.me.x) + 3,
            y = 500, life_percent = 100 } }
        end
      end
      if W.asked and W.frame == W.asked + 3 then W.barrel.mode = 1 end -- the barrel breaks (during the fight)
    end },
    function(W, expect)
      expect(W.asked and count(W.requests, 'act.interact 950') == 1, 'fact 6: one request for the object on the way')
      local done, failed = W.action.tally['break route blocker'] and W.action.tally['break route blocker'].done or 0,
        W.action.tally['break route blocker'] and W.action.tally['break route blocker'].failed or 0
      if replaced then
        expect(W.receipt and W.receipt.state == 'failed' and W.receipt.why == 'interrupted: route replaced',
          'fact 6: a replaced route retires the pending object request')
        expect(done == 0 and failed == 1, 'fact 6: the late break is not credited to the retired request')
      else
        local cast = find(W.requests, 'act.cast_at')
        expect(cast and frame_of(W.requests[cast]) > W.asked, 'fact 6: a fight takes the tick while the break is pending')
        expect(W.receipt and W.receipt.state == 'done' and done == 1 and failed == 0,
          'fact 6: the request is carried across the fight and proved by the observed mode')
      end
    end)
end

------------------------------------------------------------------------------
-- Fact 9. A trade is proved by the vendor's answer and the item's effect, with gold reconciled
-- while the stat lags: the driver's town state ticks the real lib/services visit (begun at its
-- buying step) while the item, the answer and the stat come on separate ticks. A reply that
-- belongs to a visit retired with its game proves nothing in the next game.
------------------------------------------------------------------------------
local function potion(id, code) return { id = id, code = code, class_id = 5, name = code, location = 'container', page = 0, width = 1, height = 1 } end
local function shop_setup(W)
  W.shelf, W.trades, W.seq = { potion(41, 'mp1') }, W.trades or {}, W.seq or 0
  function W.answer(operation, result, gold)
    W.seq = W.seq + 1
    W.trades[#W.trades + 1] = { sequence = W.seq, game = W.game, direction = 'in', opcode = 0x2A, operation = operation,
      result = result, gold = gold }
  end
  game.items = function(filter) if filter then return W.shelf end return W.items end
  game.trade_trace = function(limit)
    if limit == 0 then return {}, W.frame, W.seq end
    return W.trades, W.frame, W.seq
  end
  game.stat = function() return 0 end
  town.price = function(item) return 60 end
  local buy = town.buy
  town.buy = function(npc, item) W.seq = W.seq + 1; return buy(npc, item) end -- the 'out' event's sequence
  package.loaded['lib.supplies'].cursor_owned = function() return false end
  package.loaded['lib.supplies'].poll = function() return 'idle' end -- (the belt step after the shop: nothing to belt)
  package.loaded['lib.supplies'].available = function() return false end
  package.loaded['lib.loot'].rune = function() return false end
  package.loaded['lib.services'] = nil
  local services = require('lib.services')
  local new = services.new
  W.visits = {}
  services.new = function(...)
    local v = new(...)
    v.step, v.akara = 'buy', { id = 148 }
    v.wanted, v.order = { mp = 2 }, { 'mp' }
    v.stasher = { wanted = function() return false end, settle = function() end, finish = function() return 'done' end }
    W.visits[#W.visits + 1] = v
    return v
  end
end
do
  each('fact 9 separate ticks', { area = TOWN, level = 3, frames = 24, gold = 1000, store = field(), setup = shop_setup,
    loaded = function(W) W.machine:go('town', 'fixture') end,
    script = function(W)
      local i = not W.sent and find(W.requests, 'town.buy 41')
      if i then W.sent = frame_of(W.requests[i]); W.visit = W.visits[#W.visits] end
      if W.sent and W.frame == W.sent + 1 then W.items[#W.items + 1] = potion(51, 'mp1') end -- the item, first
      if W.sent and W.frame == W.sent + 2 then W.answer(4, 0, 940) end -- the vendor's answer, a tick later
      if W.sent and W.frame == W.sent + 12 then W.me.gold = 940 end -- the stat, at the vitals sync
      if W.sent and W.frame == W.sent + 1 then W.funds_item = W.visit:funds(W.me) end
      if W.sent and W.frame == W.sent + 4 then W.funds_answer, W.state_answer = W.visit:funds(W.me), W.receipt_state end
      if W.sent and W.frame == W.sent + 14 then W.funds_stat = W.visit:funds(W.me) end
      if W.visit and W.visit.buy_pending and W.frame == W.sent + 1 then W.receipt = W.visit.buy_pending.action end
    end },
    function(W, expect)
      expect(W.sent and count(W.requests, 'town.buy 41') >= 1, 'fact 9: the purchase is asked of the vendor')
      expect(W.receipt and W.receipt.state == 'done', 'fact 9: the answer and the item together prove the purchase')
      expect(W.funds_item == 1000, 'fact 9: the item alone, with no answer, moves no money')
      expect(W.funds_answer == 940 and W.me.gold == 940 and W.funds_stat == 940,
        'fact 9: the answered gold stands while the stat lags, then the stat')
      local second = select(2, find(W.requests, 'town.buy 41', (find(W.requests, 'town.buy 41')) + 1))
      expect(not second or frame_of(second) >= W.sent + 6, 'fact 9: the same shelf item again waits out the sender window')
    end)
end
do -- a visit retired with its game: its late answer arrives in the next game, before the new visit asks
  local carried
  each('fact 9 retired visit', { area = TOWN, level = 3, frames = 4, gold = 1000, store = field(), setup = shop_setup,
    loaded = function(W) W.machine:go('town', 'fixture') end,
    script = function(W) carried = { trades = W.trades, seq = W.seq } end },
    function(W, expect) expect(find(W.requests, 'town.buy 41'), 'fact 9: the first game asks and leaves unanswered') end)
  local late
  each('fact 9 retired visit, next game', { area = TOWN, level = 3, frames = 20, gold = 1000, store = field(),
    setup = function(W)
      W.game, W.trades, W.seq = 8, {}, carried.seq
      for _, e in ipairs(carried.trades) do W.trades[#W.trades + 1] = e end
      shop_setup(W)
    end,
    loaded = function(W) W.answer(4, 0, 500); late = W.seq end, -- the old game's answer (its gold), after the load
    script = function(W)
      if W.frame == 2 then W.machine:go('town', 'fixture') end
      local i = not W.sent and find(W.requests, 'town.buy 41')
      if i then
        W.sent, W.visit = frame_of(W.requests[i]), W.visits[#W.visits]
        W.receipt, W.funds_before = W.visit.buy_pending and W.visit.buy_pending.action, W.visit:funds(W.me)
      end
      if W.sent and W.frame == W.sent + 1 then W.items[#W.items + 1] = potion(52, 'mp1') end -- her own item
      if W.sent and W.frame == W.sent + 3 then W.pending_then = W.receipt and W.receipt.state; W.answer(4, 0, 940) end
      if W.sent and W.frame == W.sent + 4 then W.funds_after = W.visit:funds(W.me) end
    end },
    function(W, expect)
      expect(W.sent and W.funds_before == 1000, 'fact 9: a retired visit\'s late answer grants the next visit no money')
      expect(W.pending_then == 'pending', 'fact 9: a retired visit\'s late answer does not prove the next purchase')
      expect(W.receipt.state == 'done' and W.funds_after == 940, 'fact 9: its own answer proves it')
    end)
end

------------------------------------------------------------------------------
-- Fact 2 across a reset. The quest revision is a process-wide count: a reply to the last
-- game's refresh that the client applies after the new game has loaded moves it. The new
-- game's request takes its baseline when it is sent, so a reply applied before that is no
-- proof (the order the game allows: see ADAPTER.md 8.8 for the case a reply could land after
-- the new request, which the revision cannot tell apart).
------------------------------------------------------------------------------
do
  each('fact 2 old-epoch reply', { area = TOWN, level = 3, frames = 60, refresh_delay = 20, store = { ['act1.build'] = 'level12' },
    setup = function(W) W.game = 9 end,
    script = function(W)
      if W.frame == 1 then W.revision = W.revision + 1; W.old_reply = W.frame end -- the last game's reply, applied now
      local i = not W.asked and find(W.requests, 'act.request_quest_refresh')
      if i then W.asked = frame_of(W.requests[i]) end
    end },
    function(W, expect)
      local _, synced = find(W.transitions, 'sync_quests -> decide (quest record refreshed)')
      expect(W.asked and W.asked >= W.old_reply, 'fact 2: the new game asks after the old reply was applied')
      expect(synced and frame_of(synced) == W.asked + 20,
        'fact 2: a reply applied before the new request is no proof; the reply to this request is')
      expect(count(W.requests, 'act.request_quest_refresh') == 1, 'fact 2: one refresh request in the new game')
    end)
end

------------------------------------------------------------------------------
-- Teardown. A pending route job cannot publish into a new area: the driver releases the trip's
-- job when she is in another area than the one it was planned in (C4), and the route the old
-- job would have found is never walked. (The same across a script reload, where the host
-- closes the Lua state and the job with it: tests/script_host.cpp, CheckJobAcrossReload.)
------------------------------------------------------------------------------
do
  local function async_trip(W)
    real_trip(W)
    local move = require('lib.move')
    W.trip.mover = move.new({ async_routes = true, purpose = 'travel:fixture' })
    function W.trip:release_plan() if self.mover.route_plan then self.mover:release_route_job() end end -- as lib/travel
    W.jobs = {}
    map.begin_path = function(x, y)
      local job = { area = W.me.area, made = W.frame, steps = 0 }
      W.jobs[#W.jobs + 1] = job
      function job:step() self.steps, self.stepped = self.steps + 1, W.frame; return W.frame >= self.made + 4 and 'found' or 'running', 10 end
      function job:result()
        self.read = W.frame
        -- (A path in the area the search was made in: y 500 in the Cold Plains, 600 elsewhere.)
        local y = self.area == COLD_PLAINS and 500 or 600
        return { { x = 515, y = y }, { x = 530, y = y } }
      end
      function job:close() self.closed = self.closed or W.frame end
      return job
    end
  end
  each('teardown route job across an area change', { area = COLD_PLAINS, level = 7, frames = 16, store = field(),
    setup = async_trip,
    loaded = function(W) W.trip:to(37); W.machine:go('travel', 'fixture') end,
    script = function(W)
      if W.frame == 3 and not W.moved_area then W.moved_area = W.frame; W:arrive(PW.BLOOD_MOOR, 500.5, 600.5) end
    end },
    function(W, expect)
      local first = W.jobs[1]
      expect(first and first.area == COLD_PLAINS and not first.read, 'teardown: the job begun in the Cold Plains publishes nothing')
      expect(first.closed == W.moved_area, 'teardown: the area change releases the pending job on its first tick')
      expect(not first.stepped or first.stepped < W.moved_area, 'teardown: the released job is never stepped again')
      expect(count(W.requests, 'act.move 515,500') == 0, 'teardown: the old area\'s route is never walked')
      local second = W.jobs[2]
      expect(second and second.area == PW.BLOOD_MOOR and find(W.requests, 'act.move 515,600'),
        'teardown: a fresh search in the new area is the one followed')
    end)
end

------------------------------------------------------------------------------
-- A retired receipt whose late reply arrives after a reset: the chicken retires the pending
-- outbound crossing and the game is left; in the next game she stands in town, where that
-- crossing would have taken her, and nothing credits it.
------------------------------------------------------------------------------
do
  local carried
  each('retired crossing, chicken', { area = COLD_PLAINS, level = 7, frames = 120, portal_delay = 30, store = field(),
    script = function(W)
      if W.frame == 8 then W.hostiles = { { id = 50, class_id = 5, name = 'Zombie', alive = true, area = COLD_PLAINS, x = 504,
        y = 501, life_percent = 1000 } } end
      if W.frame == 12 then W.flags.oom = true end
      local i = not W.crossed and find(W.requests, 'act.interact 777')
      if i then W.crossed, W.receipt = frame_of(W.requests[i]), W.machine.data.portal_out end
      if W.crossed and W.frame == W.crossed + 4 then W.me.life = 10 end
      carried = W.store
    end },
    function(W, expect)
      expect(W.receipt and W.receipt.state == 'failed' and find(W.requests, 'act.leave_game'),
        'reset: the chicken retires the pending crossing and leaves')
    end)
  each('retired crossing, next game', { area = TOWN, level = 7, frames = 30, store = carried,
    setup = function(W) W.game = 8; W.me.x, W.me.y = 110.5, 100.5 end }, -- where the late crossing would land
    function(W, expect)
      local done = W.action.tally['step through a portal']
      expect(not done or done.done == 0, 'reset: the late arrival credits no crossing in the next game')
      expect(not find(W.transitions, '-> portal_heal') and count(W.requests, 'act.interact 77') == 0,
        'reset: nothing in the next game owns or resumes the retired crossing')
    end)
end

print('pilot driver paths passed through both drivers')
