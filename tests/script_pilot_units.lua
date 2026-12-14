-- The pilot's modules on their own (scripts/pilot/ADAPTER.md section 5): the decision
-- state (store keys and lifetimes), the capture (bounds, receipts, replay), and the
-- adapter's order within one tick (upkeep, flags, dry and stuck, emergency, loot, dodge,
-- buff, state), with the first tick's nil `elite_reserve`.
--
-- Run in a Lua state of its own (tests/script_host.cpp); paths are relative to the
-- repository root.
local PW = dofile('tests/pilot_world.lua')
package.path = 'scripts/?.lua;' .. package.path
local real_print = PW.real_print
local function noop() end

------------------------------------------------------------------------------
-- State: every per-character flag of ADAPTER.md section 4 under the incumbent's key,
-- and a fresh table for each Lua state.
------------------------------------------------------------------------------
do
  local data = {}
  store = { get = function(k) return data[k] end, set = function(k, v) data[k] = v end }
  charon = { now = function() return 5000 end }
  game = { me = function() return { name = 'Keys' } end, quest = function(id) return { reward_pending = id == 1 } end }
  local state = require('pilot.state')
  local P = state.new()
  local flags = { 'corpse_area', 'corpse_exits', 'deaths', 'dead_end.level', 'dead_end.count', 'deep', 'farm_left',
    'wp.3', 'waypoints_read', 'no_wp.3', 'portal_x', 'portal_y', 'progress', 'progress_fails.7', 'px_down.7.2',
    'travel_resets', 'travel_reset_target', 'gear_request', 'gear_request_game', 'gear_request_player', 'objective',
    'gold_farm', 'farm_dry', 'tower_px_cap' }
  for i, name in ipairs(flags) do
    P.set_flag(name, i)
    assert(data['act1.Keys.' .. name] == i and P.flag(name) == i, 'state: ' .. name .. ' is the incumbent\'s key')
    data['act1.Keys.' .. name] = -i -- and what the incumbent writes, the pilot reads
    assert(P.flag(name) == -i, 'state: ' .. name .. ' is read back from the store')
  end
  assert(P.quest_done(1) == true and P.quest_done(2) == false, 'state: a quest pending its reward counts as done')
  -- A new Lua state (a new game, a reload) starts every chunk-level table afresh.
  P.avoided[1], P.wp_refused[3], P.stall.count, P.replanned.at = { x = 1 }, true, 2, 99
  local Q = state.new()
  assert(next(Q.avoided) == nil and next(Q.wp_refused) == nil and Q.stall.count == 0 and Q.replanned.at == 0
    and Q.avoided ~= P.avoided and Q.stall ~= P.stall, 'state: the chunk-level tables are the Lua state\'s')
  assert(Q.print == print and Q.game == game and rawget(Q, 'game') == nil, 'state: what P does not hold is a global')
  -- Every key the state names for the machine's data is one the ported code uses.
  local text = {}
  for _, file in ipairs({ 'adapter', 'requests', 'hooks', 'objective', 'supervisor', 'trail', 'upkeep' }) do
    text[#text + 1] = assert(io.open('scripts/pilot/' .. file .. '.lua')):read('*a')
  end
  for _, name in ipairs({ 'warm', 'decide', 'sync_quests', 'sync_waypoints', 'town', 'travel', 'activate_waypoint',
    'take_waypoint', 'farm', 'portal_heal', 'retreat', 'dead', 'collect', 'save_exit', 'corpse' }) do
    text[#text + 1] = assert(io.open('scripts/pilot/states/' .. name .. '.lua')):read('*a')
  end
  text = table.concat(text, '\n')
  for _, key in ipairs(state.DATA_KEYS) do
    assert(text:find('data.' .. key, 1, true), 'state: data.' .. key .. ' is not used by the ported code')
  end
end

------------------------------------------------------------------------------
-- Capture: bounded at normal pacing, queries not taken for requests, receipts by kind.
------------------------------------------------------------------------------
local capture = require('pilot.capture')
do
  local sent = 0
  act = { ready = function() return true end, move = function() sent = sent + 1; return true end, equip_action = function() return 0 end }
  town = { buy = function() sent = sent + 1 end, price = function() return 3 end }
  game, map = { ready = function() return false end }, {}
  charon = { now = function() return 1 end, frame = function() return 1 end, game_id = function() return 4 end }
  package.loaded['lib.action'] = nil
  local action = require('lib.action')
  local rec = capture.new({ limit = 3, per_tick = 2, owner = function() return 'farm' end }):wrap()
  local proof = false
  local request = action.new({ name = 'probe', send = function() act.move(1, 1) end, done = function() return proof end })
  for i = 1, 5 do
    rec:begin_tick(i)
    act.move(i, i); act.ready(); act.move(i, i + 1); town.price(); town.buy({ id = 148 }, { id = 600 + i })
    if i == 4 then request:tick() end
    if i == 5 then proof = true; request:tick() end
    rec:end_tick()
  end
  local kept = rec:kept()
  assert(#kept == 3 and kept[1].frame == 3, 'capture: the last `limit` ticks are kept')
  for _, tick in ipairs(kept) do
    assert(#tick.requests == 2 and tick.dropped == (tick.frame == 4 and 2 or 1), 'capture: at most `per_tick` requests a tick, the rest counted')
    assert(tick.requests[1].kind == 'act.move' and tick.requests[2].kind == 'act.move', 'capture: queries are not requests')
    assert(tick.requests[1].owner == 'farm' and tick.requests[1].game == 4, 'capture: each request with its owner and game')
  end
  assert(kept[3].receipts and kept[3].receipts.probe.done == 1 and not kept[2].receipts, 'capture: a receipt in the tick it settled')
  assert(sent == 5 * 3 + 1, 'capture: every request still reaches the game')
  rec:unwrap()
  assert(act.move ~= nil and town.buy ~= nil, 'capture: unwrapped')
end

-- Replay: a script fed the recorded replies asks for the same requests; one that reads
-- otherwise is stopped where it parts from the record.
do
  local function script()
    local me = game.me()
    if map.line_of_sight(me.x, me.y, 0, 0) then act.move(me.x + 1, me.y) else act.key(27) end
    if charon.now() % 80 == 0 then town.buy({ id = 148 }, { id = me.x }) end
  end
  local x = 10
  game = { me = function() return { x = x, y = 5, area = 3 } end }
  map = { line_of_sight = function() return x % 3 ~= 0 end }
  local t = 0
  charon = { now = function() return t end }
  local moves = {}
  act = { move = function(a, b) moves[#moves + 1] = a .. ',' .. b; return true end, key = function() return true end }
  town = { buy = function() end }
  local rec = capture.new({ reads = true }):wrap()
  for i = 1, 6 do
    rec:begin_tick(i); t = t + 40; x = x + 1
    script()
    rec:end_tick()
  end
  rec:unwrap()
  local recorded = rec:requests()
  assert(#recorded >= 6, 'replay: the recording holds the requests')
  local function replay(body)
    local replayer = capture.replay(rec:kept())
    for name, fakes in pairs(replayer.globals) do _G[name] = fakes end
    local again = capture.new({ observe = false }):wrap()
    for i = 1, 6 do
      again:begin_tick(i)
      body()
      again:end_tick()
      replayer.step()
    end
    again:unwrap()
    return again:requests()
  end
  local replayed = replay(script)
  assert(#replayed == #recorded, 'replay: as many requests')
  for i, r in ipairs(recorded) do
    assert(replayed[i].kind == r.kind and replayed[i].target == r.target and replayed[i].frame == r.frame,
      'replay: the same request, kind and target, in the same tick')
  end
  local ok, err = pcall(replay, function() local _ = map.line_of_sight(0, 0, 0, 0); script() end)
  assert(not ok and tostring(err):find('replay diverged in tick 1 at call 1', 1, true), 'replay: a different read is stopped where it parts')
end

------------------------------------------------------------------------------
-- The adapter's order within one tick (ADAPTER.md section 1.2 item 1): upkeep reads the
-- flags of the last tick, then the flags are written in the incumbent's order, then dry
-- and stuck, the emergency block, loot, dodge, buff, and the state.
------------------------------------------------------------------------------
do
  local order, first_reserve, recorder = {}, 'unset', nil
  local before_globals
  local W = PW.run('scripts/game/pilot.lua', { area = PW.COLD_PLAINS, frames = 6,
    store = { ['act1.build'] = 'level12', ['act1.Diff.waypoints_read'] = true, ['pilot.capture'] = true },
    setup = function()
      before_globals = {}
      for k in pairs(_G) do before_globals[k] = true end
      local combat = package.loaded['lib.combat']
      local make = combat.new
      combat.new = function(build)
        local raw = make(build)
        local watched = { elite_reserve = true, hold_mana = true, spend_at = true, melee_ok = true, save_mana = true }
        local proxy = setmetatable({}, { __index = raw, __newindex = function(_, k, v)
          if watched[k] then order[#order + 1] = k end
          raw[k] = v
        end })
        for _, name in ipairs({ 'upkeep', 'stuck', 'out_of_mana', 'dodge', 'buff', 'hostiles' }) do
          local method = raw[name]
          raw[name] = function(self, me, radius, ...)
            if name == 'upkeep' and first_reserve == 'unset' then first_reserve = raw.elite_reserve end
            order[#order + 1] = name == 'hostiles' and 'hostiles' .. tostring(radius) or name
            return method(self, me, radius, ...)
          end
        end
        return proxy
      end
      local loot = package.loaded['lib.loot']
      local new_loot = loot.new
      loot.new = function(...)
        local l = new_loot(...)
        l.grab = function() order[#order + 1] = 'grab'; return false end
        return l
      end
      local explore = package.loaded['lib.explore']
      local new_explorer = explore.new
      explore.new = function(...)
        local e = new_explorer(...)
        local step = e.tick
        e.tick = function(...) order[#order + 1] = 'state'; return step(...) end
        return e
      end
      local cap = require('pilot.capture')
      local install = cap.install
      cap.install = function(P) recorder = install(P); return recorder end
    end,
    loaded = function()
      for k in pairs(_G) do
        assert(before_globals[k] or k == 'tick' or k == 'on_game_end', 'pilot: no global but tick and on_game_end: ' .. tostring(k))
      end
    end,
    script = function(W) if W.frame == 5 then order = {} end end })
  assert(first_reserve == nil, 'order: the first tick\'s upkeep sees no elite reserve yet')
  local seen = {}
  for _, step in ipairs(order) do
    if step ~= 'hostiles8' and step ~= 'hostiles24' and step ~= 'hostiles12' and step ~= 'hostiles30' then seen[#seen + 1] = step end
  end
  local want = { 'upkeep', 'elite_reserve', 'hold_mana', 'melee_ok', 'save_mana', 'stuck', 'out_of_mana', 'hostiles5',
    'grab', 'dodge', 'buff', 'state' }
  -- (Frame 5 and frame 6 each: the order of one tick, twice.)
  local text = table.concat(seen, ' ')
  local one = table.concat(want, ' ')
  assert(text == one .. ' ' .. one, 'order: one farm tick is ' .. one .. '; it was ' .. text)
  -- The pilot's own recorder holds what it sent, by the client's bindings.
  local binding = 0
  for _, line in ipairs(W.requests) do if not line:find(' trip.to ', 1, true) then binding = binding + 1 end end
  assert(recorder and #recorder:requests() == binding, 'capture: the pilot records every request it sent')
end
do -- opt-in: without `pilot.capture` the pilot installs no recorder around the bindings
  local installed = false
  PW.run('scripts/game/pilot.lua', { area = PW.COLD_PLAINS, frames = 2,
    store = { ['act1.build'] = 'level12', ['act1.Diff.waypoints_read'] = true },
    setup = function()
      local cap = require('pilot.capture')
      local install = cap.install
      cap.install = function(P) installed = true; return install(P) end
    end })
  assert(not installed, 'capture: the recorder is opt-in')
end

do -- The optional Jail detour is skipped only on the forward boss trip.
  local jail, catacombs, inner = 29, 35, 32
  local objects, clear = {}, true
  local P = setmetatable({
    build = {},
    PORTAL = {},
    game = {
      level_info = function() return { waypoint = true } end,
      units = function(kind)
        assert(kind == 'object')
        return objects
      end,
    },
    map = { line_of_sight = function() return clear end },
    world = require('lib.world'),
    known_waypoints = function() return {} end,
    flag = function() end,
    set_flag = function() end,
    trip = { status = 'moving', target = catacombs },
  }, { __index = _G })
  require('pilot.rules')(P)
  require('pilot.objective')(P)
  local me = { area = jail, x = 0, y = 0 }
  local m = { data = { objective = { area = catacombs, boss_route = true }, farm_area = catacombs } }
  assert(P.select_waypoint(m, me, 'farm'), 'control takes the Jail anchor even when unseen')
  P.build.opportunistic_jail = true
  assert(not P.select_waypoint(m, me, 'farm'), 'forward trip passes an unseen waypoint')
  objects = { { x = P.WAYPOINT.beside + 1, y = 0, waypoint = true } }
  assert(not P.select_waypoint(m, me, 'farm'), 'forward trip passes a visible waypoint requiring a detour')
  objects[1].x, clear = P.WAYPOINT.beside, false
  assert(not P.select_waypoint(m, me, 'farm'), 'an obstructed waypoint is not accessible')
  clear = true
  assert(P.select_waypoint(m, me, 'farm') and m.data.wp_spawn == objects[1] and m.data.wp_resume == 'farm',
    'interact with a visible waypoint already in range')
  objects = {}
  m.data.objective = { area = P.CATACOMBS_4, progress = true }
  m.data.farm_area = P.CATACOMBS_4
  assert(not P.select_waypoint(m, me, 'farm'), 'the same rule applies when Catacombs 2 is the way to Andariel')
  assert(P.select_waypoint(m, me, 'travel'), 'ordinary travel retains the Jail anchor')
  m.data.farm_wp_walk = jail
  assert(P.select_waypoint(m, me, 'farm'), 'an explicit waypoint return retains the Jail anchor')
  m.data.farm_wp_walk, P.trip.target = nil, 28
  assert(P.select_waypoint(m, me, 'farm'), 'backward travel retains the Jail anchor')
  me.area, P.trip.target = inner, catacombs
  assert(P.select_waypoint(m, me, 'farm'), 'forward travel still takes Inner Cloister')
  local marsh_deficit = 0
  me.area = 6
  P.build.opportunistic_marsh = true
  P.PROGRESS.supply_deficit = function() return marsh_deficit end
  assert(not P.select_waypoint(m, me, 'farm'), 'a funded forward leg passes an unseen Marsh waypoint')
  marsh_deficit = 60
  assert(P.select_waypoint(m, me, 'farm'), 'short supplies preserve the Marsh waypoint detour')
end

do -- A funded Catacombs 2 detour stays deferred through Catacombs 3.
  local inner, cat2, cat3, cat4 = 32, 35, 36, 37
  local me = { area = cat2, x = 0, y = 0, life = 100, max_life = 100 }
  local held, known, objects = { hp = 9, mp = 15, rv = 0, tsc = 1 }, { [inner] = true }, {}
  local goal = { area = cat4, via = cat2, progress = true }
  local m = { data = { objective = goal, farm_area = cat4, farm_via = { [cat4] = cat2 }, spent = {} } }
  local prep, traversals, replans, reserved = 0, 0, 0, 0
  local P = setmetatable({
    build = { defer_catacombs_waypoint = true }, PORTAL = {},
    game = { me = function() return me end, level_info = function(area) return { waypoint = area == cat2 } end },
    map = { line_of_sight = function() return true end }, world = require('lib.world'),
    known_waypoints = function() return known end, flag = noop, print = noop,
    stock = { carried = function() return held end }, spare_scrolls = function(n) return n - reserved end,
    waypoint_spawn = function() prep = prep + 1; return { x = 60, y = 0 } end,
    combat = { ground_clear = function() return true end },
    trip = { status = 'moving', target = cat2, to = function(self, target) self.target = target; replans = replans + 1 end },
    travel = { route = function() return {} end },
    AVOID = { tick_trip = function() traversals = traversals + 1; return 'moving' end },
    level_ready = noop, tower_descent_ready = noop, replan_around = noop, reflexes = noop,
  }, { __index = _G })
  P.game.units = function() return objects end
  require('pilot.rules')(P)
  require('pilot.objective')(P)
  P.recovery_restock, P.best_waypoint, P.level_ready = noop, noop, noop
  local farm = require('pilot.states.farm')(P)
  P.build.defer_catacombs_waypoint = false
  assert(farm.tick(m) == 'activate_waypoint' and prep == 0, 'the unarmed build takes its mandatory waypoint')
  P.build.defer_catacombs_waypoint = true
  assert(farm.tick(m) == nil and P.trip.target == cat4 and traversals == 1 and prep == 1,
    'a distant preset in Catacombs 2 bypasses both anchor owners')
  objects = { { x = 12, y = 0, waypoint = true } }
  assert(farm.tick(m) == 'activate_waypoint' and m.data.wp_spawn == objects[1], 'a nearby live waypoint is still taken')
  objects, me.area = {}, cat3
  assert(farm.tick(m) == nil and P.trip.target == cat4 and traversals == 2 and replans == 1,
    'a funded Catacombs 3 route does not turn around for the missing anchor')
  reserved = 1
  P.trip.hop = { from = cat3, to = cat4, interacted_at = 1000 }
  assert(farm.tick(m) == nil and P.trip.target == cat4 and traversals == 3 and replans == 1,
    'a pending warp retains ownership until it settles')
  P.trip.hop = nil
  assert(farm.tick(m) == nil and P.trip.target == cat2 and traversals == 4 and replans == 2,
    'without a spare portal, the normal waypoint recovery resumes')
  reserved, me.area = 0, cat2
  known[inner] = nil
  assert(farm.tick(m) == 'activate_waypoint', 'the Catacombs anchor is required without Inner Cloister')
  known[inner], me.in_town = true, true
  assert(P.PROGRESS.catacombs_waypoint(m, me) == nil and not m.data.cat_waypoint_deferred
    and m.data.farm_via[cat4] == cat2, 'town keeps the original waypoint for recovery')

  P.build.value_catacombs_detour, me.in_town, me.x = true, false, 300
  local prices, exit_reads, quotes, evidence = 0, 0, 0, 'edge'
  local exits = { { level = cat3, kind = 'warp', x = 400, y = 0 } }
  P.map.exits = function(area)
    assert(area == cat2)
    exit_reads = exit_reads + 1
    return exits
  end
  P.travel.leg_time_snapshot = function()
    prices = prices + 1
    return function(from, to, kind)
      assert(to == from + 1 and from >= inner and to <= cat2)
      assert(kind == (from == inner and 'border' or 'warp'))
      quotes = quotes + 1
      return 7, evidence
    end
  end
  objects = { { x = 45, y = 0, waypoint = true } }
  assert(farm.tick(m) == nil and P.trip.target == cat4, 'a 36s geometric detour exceeds the observed 21s restart walk')
  me.x = 200
  assert(farm.tick(m) == nil and prices == 1 and quotes == 3 and exit_reads == 1,
    'travel uses the captured entry quote rather than pricing while she moves')
  P.build.retain_funded_catacombs_route, me.life = true, 80
  assert(P.PROGRESS.catacombs_waypoint(m, me) == 'defer', 'ordinary damage does not reverse a funded admitted route')
  me.life = 59
  assert(P.PROGRESS.catacombs_waypoint(m, me) == nil, 'the emergency reserve still releases the commitment')
  me.life = 80
  assert(P.PROGRESS.catacombs_waypoint(m, me) == nil, 'new commitments still require the healthy admission reserve')
  me.life = 100
  assert(P.PROGRESS.catacombs_waypoint(m, me) == 'defer')
  me.area = cat3
  assert(farm.tick(m) == nil and not m.data.cat_waypoint_entry, 'Catacombs 3 retires only the entry quote')
  objects, me.area, me.x = { { x = 231, y = 0, waypoint = true } }, cat2, 300
  assert(farm.tick(m) == 'activate_waypoint' and prices == 2 and exit_reads == 2,
    'a new Catacombs entry with a cheap distant anchor acquires it')
  me.area = 34
  P.PROGRESS.catacombs_waypoint(m, me)
  objects, me.area, evidence = { { x = 45, y = 0, waypoint = true } }, cat2, 'kind'
  assert(farm.tick(m) == 'activate_waypoint' and prices == 3 and exit_reads == 2,
    'pooled warp times cannot justify skipping an anchor')
  me.area = 34
  P.PROGRESS.catacombs_waypoint(m, me)
  me.area, evidence, exits[1].x = cat2, 'edge', nil
  assert(farm.tick(m) == 'activate_waypoint' and prices == 4 and exit_reads == 3,
    'missing onward coordinates keep the waypoint mandatory')
  -- The maze can put a waypoint on a side branch even where the straight
  -- line suggests only a small detour. A trip from town starts at the fork.
  P.build.price_catacombs_walk = true
  P.bot, P.charon = { travel_deadline = 103 }, { wall = function() return 100 end }
  local function reenter()
    me.area = 34
    P.PROGRESS.catacombs_waypoint(m, me)
    me.area, exits[1].x, objects[1].x = cat2, 400, 231
  end
  reenter()
  local capture, steps, closes, publications, prior = 0, 0, 0, 0, traversals
  local state = 'running'
  local path = {to_via = 301, via_to_goal = 401, direct = 100, extra = 602}
  P.map.begin_detour = function(x, y, gx, gy, fixed)
    assert(x == 231 and y == 0 and gx == 400 and gy == 0 and fixed == true)
    capture = capture + 1
    return {
      step = function(_, work, ms)
        assert(work > 0 and ms == 3)
        steps = steps + 1
        return state
      end,
      result = function() publications = publications + 1; return path end,
      close = function() closes = closes + 1 end,
    }, 0.05
  end
  P.reflexes = function() return true end
  assert(farm.tick(m) == nil and capture == 0 and traversals == prior, 'reactive control precedes capture')
  P.reflexes = noop
  assert(farm.tick(m) == nil and capture == 1 and steps == 1 and closes == 0 and traversals == prior)
  P.reflexes = function() return true end
  assert(farm.tick(m) == nil and steps == 1 and traversals == prior, 'combat also precedes later work')
  P.reflexes, state = noop, 'found'
  assert(farm.tick(m) == nil and closes == 1 and publications == 1 and traversals == prior)
  assert(farm.tick(m) == nil and traversals == prior + 1 and capture == 1 and m.data.cat_waypoint_deferred,
    'a remote spur is skipped when the floor is still funded')

  reenter()
  path = {to_via = 500, via_to_goal = 150, direct = 300, extra = 350}
  assert(farm.tick(m) == nil and closes == 2 and publications == 2)
  assert(farm.tick(m) == 'activate_waypoint', 'a forward waypoint also saves part of this floor on return')
  reenter()
  state = 'stale'
  assert(farm.tick(m) == nil and closes == 3 and publications == 2)
  assert(farm.tick(m) == 'activate_waypoint', 'stale routes cannot excuse a missing anchor')
  reenter()
  state = 'running'
  assert(farm.tick(m) == nil and closes == 3)
  reserved = 1
  assert(farm.tick(m) == 'activate_waypoint' and closes == 4, 'lost reserve releases the pending quote')
  reserved = 0
  reenter()
  P.bot.travel_deadline = 100
  assert(farm.tick(m) == nil and capture == 4)
  assert(farm.tick(m) == 'activate_waypoint', 'an expired frame defaults to the anchor')

  -- A rescue during the trip to this anchor is evidence about this floor.
  -- A normal exit or interrupted supply job is not.
  P.build.remember_interrupted_detour, P.build.price_catacombs_walk = true, false
  local flags, blocked = {}, false
  P.flag = function(key) return flags[key] end
  P.set_flag = function(key, value) flags[key] = value end
  P.move = { closed_door_ahead = function() return blocked end }
  P.MOVEMENT = { retire = noop }
  local activate = require('pilot.states.activate_waypoint')(P)
  me.difficulty, reserved = 0, 1
  reenter()
  assert(farm.tick(m) == 'activate_waypoint')
  m.data.wp_spawn = P.waypoint_spawn(cat2)
  activate.exit(m, 'farm')
  m.data.boss_supply_stage = {}
  activate.exit(m, 'portal_heal')
  assert(not flags.interrupted_catacombs)
  m.data.boss_supply_stage = nil
  activate.exit(m, 'portal_heal')
  assert(P.PROGRESS.catacombs_waypoint(m, me) == 'defer', 'a portal return can reuse the original entry quote')
  activate.exit(m, 'save_exit')
  assert(flags.interrupted_catacombs)
  reenter()
  assert(P.PROGRESS.catacombs_waypoint(m, me) == 'defer', 'interrupted detour: take the direct path')
  P.trip.mover = { owns_object = function() return true end }
  assert(P.PROGRESS.catacombs_waypoint(m, me) == 'owned')
  P.trip.mover, objects[1].x = nil, me.x + 5
  blocked = true
  assert(P.PROGRESS.catacombs_waypoint(m, me) == 'defer', 'no second detour through a door')
  blocked = false
  local status, nearby = P.PROGRESS.catacombs_waypoint(m, me)
  assert(status == nil and nearby == objects[1], 'still take a reachable waypoint beside the route')
  me.area = cat3
  assert(P.PROGRESS.catacombs_waypoint(m, me) == 'defer', 'do not backtrack from Catacombs 3')
  reenter()
  known[inner] = nil
  assert(P.PROGRESS.catacombs_waypoint(m, me) == nil, 'keep the anchor without a fallback')
  known[inner], me.difficulty = true, 1
  reenter()
  assert(P.PROGRESS.catacombs_waypoint(m, me) == nil, 'a different difficulty gets a fresh attempt')
  me.difficulty = 0
  reenter()
  exits[1].x = 401
  assert(P.PROGRESS.catacombs_waypoint(m, me) == nil, 'a different floor gets a fresh attempt')
  reenter()
  exits[1].x = nil
  assert(P.PROGRESS.catacombs_waypoint(m, me) == nil, 'unidentified floors keep their waypoint')
  P.build.direct_first_pass, flags.interrupted_catacombs, known[inner] = true, nil, nil
  reenter()
  assert(P.PROGRESS.catacombs_waypoint(m, me) == nil and not flags.onward_once,
    'a missing return route never consumes the direct attempt')
  known[inner] = true
  P.trip.mover = { owns_object = function() return true end }
  assert(P.PROGRESS.catacombs_waypoint(m, me) == 'owned' and not flags.onward_once)
  P.trip.mover = nil
  assert(P.PROGRESS.catacombs_waypoint(m, me) == 'defer' and flags.onward_once)
  assert(P.PROGRESS.catacombs_waypoint(m, me) == 'defer' and not m.data.cat_waypoint_entry.interrupted)
  objects[1].x = me.x + 5
  status, nearby = P.PROGRESS.catacombs_waypoint(m, me)
  assert(status == nil and nearby == objects[1], 'the first pass still takes a waypoint along the route')
  me.area = cat3
  assert(P.PROGRESS.catacombs_waypoint(m, me) == 'defer')
  reenter()
  assert(P.PROGRESS.catacombs_waypoint(m, me) == nil and not flags.interrupted_catacombs,
    'a second approach considers the anchor again')
end

do -- The boss sprint avoids side packs only while there is a funded route.
  local pilot
  local run = PW.run('scripts/game/pilot.lua', { area = 34, level = 10, frames = 0,
    store = { ['act1.build'] = 'level12+andyfinish+bossroute+bossmarch' },
    setup = function()
      local state = require('pilot.state')
      local new = state.new
      state.new = function()
        pilot = new()
        return pilot
      end
    end })
  local deficit = 0
  local me = run.me
  local side = { x = me.x + 6, y = me.y + 3 }
  local blocker = { x = me.x + 6, y = me.y }
  pilot.bot.data.farm_area = pilot.CATACOMBS_4
  pilot.bot.is = function(_, name) return name == 'farm' end
  pilot.progressing = function() return true end
  pilot.AVOID.blocker = function()
    return function(unit) return true, true, unit == blocker end
  end
  pilot.worth = function() return true end
  pilot.PROGRESS.supply_deficit = function() return deficit end
  local accept = pilot.travel_filter(me)
  assert(accept(blocker) and not accept(side), 'funded boss transit still fights a route blocker')
  deficit = 1
  assert(pilot.travel_filter(me)(side), 'a resource shortage restores matching pack opportunities')
  pilot.build.keep_moving = true
  pilot.AVOID.forward_leg = function() return true end
  pilot.trip.dodge_heading = function() return {x = 7, y = 0} end
  accept = pilot.travel_filter(me)
  assert(not accept(side) and accept(blocker), 'on a live crossing only a blocker stops travel')
  pilot.trip.dodge_heading = function() return nil end
  assert(pilot.travel_filter(me)(side), 'loss of live movement restores ordinary threat selection')
end

do -- Quoted loot can fund a town visit, but a carried reserve authorizes the Den.
  local me = { area = 2, level = 2, x = 1, y = 2, life = 51, max_life = 51, mana = 37, max_mana = 37 }
  local marker, portal = { x = 1, y = 2 }, { x = 1, y = 2 }
  local rank, gold, sales, hostiles = 0, 20, 220, {}
  local held = { hp = 4, mp = 0, tsc = 1 }
  local P = setmetatable({
    build = { den_marker = true, funded_den_advance = true, skills = { 'Charged Bolt' } },
    game = { me = function() return me end },
    act = { ready = function() return true end },
    map = { line_of_sight = function() return true end },
    world = require('lib.world'),
    move = { new = function() return {} end },
    combat = {
      known_skills = function() return { ['Charged Bolt'] = { base_level = rank } } end,
      hostiles = function() return hostiles end,
      ground_clear = function() return true end,
    },
    stock = { carried = function() return held end, gold = function() return gold end },
    services = { sale_value = function() return sales end },
    CASH = { check_ms = 2000 },
    PORTAL = { own = function() return portal end, read = function() error('a second scroll is not needed') end },
    trip = { to = function(self, area) self.target = area end },
    players = noop, reflexes = noop, flag = noop,
    now = function() return 10000 end,
    known_waypoints = function() return {} end,
    quest_done = function() return false end,
  }, { __index = _G })
  require('pilot.rules')(P)
  require('pilot.objective')(P)
  P.OPENING.only = noop
  local m = { data = { den_marker = marker } }
  assert(P.opening(m, me) == 'opening_clear', 'a staff spell cannot substitute for the learned first spell')
  rank, sales = 1, 219
  m.data.supply_sale_at = nil
  assert(P.opening(m, me) == 'opening_clear', 'do not divert to town without enough to restock')
  sales, m.data.supply_sale_at = 220, nil
  assert(P.opening(m, me) == 'den_marker' and m.data.den_advance_approach,
    'affordability sends her to the existing portal')
  local den_marker = require('pilot.states.den_marker')(P)
  den_marker.enter(m)
  assert(den_marker.tick(m) == 'portal_heal' and m.data.den_marker == marker,
    'town services reuse the standing portal')
  assert(P.opening(m, me) == 'travel' and P.trip.target == P.COLD_PLAINS,
    'a short shop visit falls back to the Cold Plains without repeating the portal trip')
  held.mp, hostiles = P.OPENING.stock, { {} }
  assert(P.opening(m, me) == 'travel' and P.trip.target == P.COLD_PLAINS,
    'a nearby fight blocks the optional advance')
  hostiles = {}
  assert(P.opening(m, me) == 'travel' and P.trip.target == P.DEN and m.data.opening_off,
    'the carried reserve and learned spell authorize the direct Den trip')
end

do -- An opening funding drop can take one checked leg after combat yields.
  local me = { id = 1, area = 2, level = 2, x = 0, y = 0 }
  local drop = { id = 12, code = 'lea', class_id = 1, location = 'ground', x = 4, y = 0 }
  local busy, safe, stocked, price, clock = true, false, 1, 212, 1000
  local moves, explorations, quotes, sightings = 0, 0, 0, 0
  local m = { data = {} }
  local P = setmetatable({
    build = { opening_funding = true }, OPENING = { advance = noop, level = 2, stock = 4 },
    CLEAR_SIGHT = 20, MANA_POTION_GOLD = 60,
    world = require('lib.world'), bot = {}, now = function() return clock end,
    charon = { wall = function() return clock end },
    game = { me = function() return me end, unit = function() return drop end },
    loot = { radius = 12, can_walk = function() return true end },
    loot_lib = { sellable = function() return true end, sell_value = function() return 212 end },
    town = { sell_value = function() quotes = quotes + 1; return price end },
    combat = { kills = 0, loot_safe = function() return safe end },
    map = { line_clear = function() return true end },
    act = { ready = function() return true end, move = function(x, y)
      assert(x == -4 and y == 0, 'movement is a checked leg into ordinary loot range')
      moves = moves + 1
      return true
    end },
    stamina = { walk = function() return false end },
    explore = { new = function() return { tick = function() explorations = explorations + 1 end } end },
    means = function() return stocked end, players = noop, note_packs = noop, print = noop,
    reflexes = function(_, _, _, _, observe_loot)
      if observe_loot and busy then observe_loot(drop); sightings = sightings + 1 end
      return busy
    end,
  }, { __index = _G })
  local opening_clear = require('pilot.states.opening_clear')(P)
  opening_clear.enter(m)
  opening_clear.tick(m)
  assert(sightings == 1 and moves == 0 and explorations == 0 and quotes == 0,
    'combat retains control while the drop is observed')
  -- Move farther out on the other side of the drop, then recover it from a quiet frame.
  busy, me.x = false, -12
  opening_clear.tick(m)
  assert(moves == 0 and explorations == 1 and quotes == 1, 'a safety veto yields to exploration')
  safe = true
  opening_clear.tick(m)
  assert(moves == 0 and explorations == 2 and quotes == 1, 'the same scene is not requoted or checked again')
  P.combat.kills = 1
  P.bot.travel_deadline = clock
  opening_clear.tick(m)
  assert(moves == 0 and explorations == 3 and quotes == 1, 'an expired travel budget skips optional checks')
  P.bot.travel_deadline = nil
  opening_clear.tick(m)
  assert(moves == 1 and explorations == 3 and quotes == 2, 'new threat evidence reopens the same drop')
  me.x, clock = -11.5, 1040
  opening_clear.tick(m)
  assert(moves == 1 and explorations == 3, 'observed progress holds the checked walk without resending')
  me.x = -4
  opening_clear.tick(m)
  assert(moves == 1 and explorations == 4, 'ordinary loot and exploration resume within range')

  opening_clear.enter(m)
  busy = true
  opening_clear.tick(m)
  busy, me.x = false, -12
  opening_clear.tick(m)
  opening_clear.tick(m)
  assert(moves == 2 and explorations == 5, 'native boolean without observed progress yields promptly')

  P.act.move_observed = function(x, y, walk)
    moves = moves + 1
    return true, { status = 'active_exact', same_context = true, player_id = 1, area = 2, x = x, y = y, walk = walk }
  end
  opening_clear.enter(m)
  busy, me.x = true, 0
  opening_clear.tick(m)
  busy, me.x = false, -12
  opening_clear.tick(m)
  clock = 1080
  opening_clear.tick(m)
  assert(moves == 3 and explorations == 5, 'a verified native path gets a short chance to move')
  clock = 1200
  opening_clear.tick(m)
  assert(moves == 3 and explorations == 6, 'a verified path without progress releases exploration')

  opening_clear.enter(m)
  busy = true
  opening_clear.tick(m)
  busy, drop = false, { id = 12, code = 'lea', class_id = 1, location = 'ground', x = 5, y = 0 }
  opening_clear.tick(m)
  assert(moves == 3 and quotes == 4, 'the same ID with different ground coordinates is never repriced')

  P.build.opening_funding, busy = false, true
  opening_clear.enter(m)
  opening_clear.tick(m)
  assert(sightings == 4 and moves == 3, 'the ordinary opening does not observe funding')
  P.build.retain_den_entry_players = true
  P.EARLY_FORWARD_LIFE, P.EARLY_FORWARD_MANA = 0.8, 0.5
  me.life, me.max_life, me.mana, me.max_mana, me.level = 52, 52, 42, 42, 3
  P.stock = { healing = function() return 2 end }
  local bolt = { level = 2, base_level = 1 }
  P.combat.known_skills = function() return { ['Charged Bolt'] = bolt } end
  assert(not opening_clear.tick(m), 'a staff bonus cannot qualify the underfunded crossing')
  bolt.base_level, me.mana = 2, 1
  assert(not opening_clear.tick(m), 'a spent pool cannot fund the crossing')
  me.mana = me.max_mana
  assert(opening_clear.tick(m) == 'decide' and m.data.moor_cleared, 'use the refill for the waypoint before a stock-based Den')
end

do -- The early Catacombs route needs Den credit, carried reserves and a reachable anchor.
  local town, plains, marsh, catacombs = 1, 3, 6, 35
  local den, known, flags = { completed = true }, { [plains] = true }, {}
  local held = { hp = 4, mp = 6, rv = 0, tsc = 1 }
  local route = { { to = plains }, { to = marsh }, { to = catacombs } }
  local P = setmetatable({
    build = { boss_route = true }, PORTAL = {}, wp_refused = {},
    game = { quest = function() return den end, level_name = tostring },
    flag = function(name) return flags[name] end,
    set_flag = function(name, value) flags[name] = value end,
    known_waypoints = function() return known end,
    stock = { carried = function() return held end },
    supplies = function() return 20 end, -- Plenty of buying power in all cases.
    progressing = function() return false end,
    trip = { discard_leg_resume = noop },
    travel = { route = function() return route end },
    require = function(name)
      if name == 'lib.progression' then return { short = function() return true end } end
      return require(name)
    end,
  }, { __index = _G })
  require('pilot.rules')(P)
  require('pilot.objective')(P)
  P.spare_scrolls = function(n) return n end
  local forward = { area = catacombs }
  assert(P.PROGRESS.return_after_sale(forward, marsh), 'keep progress after an en-route sale')
  known[catacombs] = true
  assert(not P.PROGRESS.return_after_sale(forward, marsh), 'a farther waypoint supersedes the portal')
  known[catacombs] = nil
  assert(not P.PROGRESS.return_after_sale(forward, 8), 'do not return to a side area after a sale')
  held.hp, held.mp, held.rv = 1, 1, 1
  assert(P.PROGRESS.supply_deficit() == P.HEALING_POTION_GOLD, 'one rejuvenation cannot cover both reserve slots')
  held.rv = 2
  assert(P.PROGRESS.supply_deficit() == 0)
  assert(P.PROGRESS.supply_deficit(false, 3) == P.HEALING_POTION_GOLD)
  do
    local gold = P.SCROLL_GOLD + P.HEALING_POTION_GOLD
    local trip, player = { data = {} }, { area = 4 }
    P.stock.gold, P.stock.healing = function() return gold end, function() return held.hp + held.rv end
    P.combat, P.act = { hostiles = function() return {} end }, { ready = function() return true end }
    P.quest_done, P.PROGRESS.sale_value = function() return true end, function() return 0 end
    held.rv, held.mp = 0, 2
    gold = gold - 1
    assert(not P.travel_restock(trip, player), 'save a scroll if its replacement cannot be bought')
    gold = gold + 1
    assert(P.travel_restock(trip, player) == 'portal_heal', 'enough for the missing dose and replacement')
  end
  held.hp, held.mp, held.rv = 4, 6, 0
  local me = { area = town, level = 6, in_town = true }
  local incumbent = { area = plains, level = me.level, poor = false }
  local m = { data = { objective = incumbent } }
  assert(P.objective(m, me) == incumbent, 'the normal route still waits for Black Marsh')
  P.build.headstart_route = true
  den.completed, den.reward_pending = false, true
  assert(P.objective(m, me) == incumbent, 'Den credit alone does not prove its skill point was received')
  den.completed, den.reward_pending, held.mp = true, false, 0
  assert(P.objective(m, me) == incumbent, 'buying power cannot replace carried mana')
  held.mp, known[plains] = 6, nil
  assert(P.objective(m, me) == incumbent, 'town departure needs a known route waypoint')
  known[plains], route = true, nil
  assert(P.objective(m, me) == incumbent, 'town departure needs a route to the Catacombs')
  route, flags.boss_route_setback_level = { { to = plains }, { to = catacombs } }, 6
  assert(P.objective(m, me) == incumbent, 'a setback defers another attempt at the same level')
  flags.boss_route_setback_level = nil
  local goal = P.objective(m, me)
  assert(goal.area == catacombs and goal.via == catacombs and goal.boss_route,
    'a funded level-six departure takes the normal forward route executor')
  me.area, me.in_town, held.mp = plains, false, 2
  assert(P.objective(m, me) == goal and goal.headstart_from == plains, 'walking draws on the launch reserve')
  held.hp = 0
  assert(P.objective(m, me) == goal, 'keep the route while the travel controller handles a mid-leg shortage')
  held.hp = 4
  m.data.objective, held.tsc = incumbent, 0
  assert(P.objective(m, me) == incumbent, 'the early route requires a way out')
  me.level, incumbent.level, P.build.players = 4, 4, 3
  assert(P.objective(m, me) == incumbent, 'a poor crossing keeps the ordinary area choice')
  held.tsc = 1
  local early = P.objective(m, me)
  assert(early.area == catacombs and early.via == catacombs, 'the P3 opening levels on the required walk through Dark Wood')
  P.build.players, m.data.objective = 1, incumbent
  early = P.objective(m, me)
  assert(early.area == catacombs and early.via == catacombs, 'P1 can use the same funded route')
  me.area, me.level = 10, 5
  assert(P.objective(m, me) == early, 'a level in the Passage preserves the walk')
  m.data.objective, incumbent.level, m.data.spent[catacombs] = incumbent, 5, true
  assert(P.objective(m, me) == incumbent, 'an exhausted route releases the ordinary area choice')
end

do -- The last kill can post while equipment still owns the cursor.
  for _,driver in ipairs{'scripts/game/pilot.lua','scripts/game/act1.lua'} do
    local W = PW.run(driver, { area = 8, level = 4, den = 'pending', frames = 0,
      store = { ['act1.build'] = 'level12', ['act1.Diff.wp.3'] = true } })
    local m = W.machine
    m.state = 'decide'
    assert(m.states.decide.tick(m) == 'clear', driver .. ' must collect the pending Den reward before farming')
    assert(m.states.clear.tick(m) == 'save_exit', 'the Cold Plains waypoint survives the return to Akara')
  end
end

do -- The Passage cap follows the owned route and uses the normal count receipt.
  local stony, passage, dark_wood = 4, 10, 5
  local function pilot_with(variant)
    local pilot
    local run = PW.run('scripts/game/pilot.lua', { area = stony, level = 6, frames = 0,
      store = { ['act1.build'] = variant },
      setup = function()
        local state = require('pilot.state')
        local new = state.new
        state.new = function()
          pilot = new()
          return pilot
        end
      end,
    })
    run.machine.state, run.machine.data.farm_area = 'farm', dark_wood
    pilot.trip.status = 'moving'
    return pilot, run
  end

  local pilot, run = pilot_with('level12+passage3')
  local function count(expected)
    pilot.keep_players(run.machine, run.me)
    assert(run.players.configured == expected, 'expected P' .. expected .. ', saw P' .. run.players.configured)
  end
  count(5)
  pilot.trip.hop = { from = stony, to = passage, kind = 'warp' }
  run.machine.data.farm_area = stony
  count(5) -- A retained trip cannot claim a farm in the current area.
  run.machine.data.farm_area = dark_wood
  run.quests[pilot.QUEST_DEN] = { completed = false, reward_pending = true }
  count(5)
  run.quests[pilot.QUEST_DEN].completed = true
  run.busy = true
  count(5)
  run.busy = false
  run.hostiles = { { area = stony, alive = true, x = run.me.x + 5, y = run.me.y } }
  count(5)
  run.hostiles = {}
  count(3)
  run:arrive(passage, 500, 500)
  pilot.trip.hop = { from = passage, to = dark_wood, kind = 'warp' }
  count(3)
  run:arrive(dark_wood, 500, 500)
  count(5)
  run:arrive(passage, 500, 500)
  run.me.level = pilot.build.progress_level
  count(5)
  run.me.level = 6
  pilot.set_flag('progress', true)
  count(1)

  for variant, expected in pairs({ level12 = 5, ['level12+p3'] = 3 }) do
    pilot, run = pilot_with(variant)
    run:arrive(passage, 500, 500)
    count(expected)
    run:arrive(dark_wood, 500, 500)
    count(expected)
  end

  -- Preserve XP on the way to the Marsh. Off-route farms still use their
  -- configured count. Never switch while a nearby pack or an action owns play.
  pilot, run = pilot_with('level12+p3+marshp1')
  run.quests[pilot.QUEST_DEN] = { completed = true }
  run:arrive(dark_wood, 500, 500)
  count(3)
  run:arrive(6, 500, 500)
  run.busy = true
  count(3)
  run.busy = false
  run.hostiles = { { area = 6, alive = true, x = 505, y = 500 } }
  count(3)
  run.hostiles = {}
  count(1)
  for _, area in ipairs({ 7, 26, 29, 33, 35, 37 }) do
    run:arrive(21, 500, 500)
    count(3)
    run:arrive(area, 500, 500)
    count(1)
  end
  run:arrive(6, 500, 500)
  run.quests[pilot.QUEST_DEN] = { completed = false, reward_pending = true }
  count(1) -- cleared, even if the reward has not yet been collected
  run.quests[pilot.QUEST_DEN].reward_pending = false
  pilot.build.den_players = 3
  count(3)
  run:arrive(pilot.DEN, 500, 500)
  count(3)
  pilot, run = pilot_with('level12+p3')
  run:arrive(6, 500, 500)
  count(3)

  pilot, run = pilot_with('level12+setbackpx')
  local level_info = game.level_info
  game.level_info = function(area)
    if area == stony then return {monster_level = 2} end
    if area == passage then return {monster_level = 4} end
    if area == dark_wood then return {monster_level = 5} end
    return level_info(area)
  end
  count(5)
  run:arrive(passage, 500, 500)
  pilot.px_setback(run.me, 'fixture emergency')
  run.busy = true
  count(5)
  run.busy = false
  count(4)
  run:arrive(dark_wood, 500, 500)
  count(4)
  run:arrive(stony, 500, 500)
  count(5)
  run:arrive(passage, 500, 500)
  run.me.level = run.me.level + 1
  count(5)
  pilot.set_flag('progress', true)
  count(1)
  game.level_info = level_info

  pilot, run = pilot_with('level12+moorfund')
  run:arrive(2, 500, 500)
  run.quests[pilot.QUEST_DEN] = {completed = false, reward_pending = false}
  run.machine.state, run.me.level = 'opening_clear', 2
  local first_spell = {base_level = 0}
  pilot.combat.known_skills = function() return {[pilot.build.skills[1]] = first_spell} end
  count(8)
  first_spell.base_level = 1
  count(3)
  run.machine.state = 'travel'
  count(8)
end

do -- The acknowledged Den travel quote owns entry, including an emergency portal round trip.
  local function den_travel(variant)
    local pilot
    local run = PW.run('scripts/game/pilot.lua', { area = PW.BLOOD_MOOR, level = 3, frames = 0,
      store = { ['act1.build'] = variant }, setup = function()
        local state = require('pilot.state')
        local new = state.new
        state.new = function() pilot = new(); return pilot end
      end,
    })
    run.quests[pilot.QUEST_DEN] = { completed = false, reward_pending = false }
    run.machine.state = 'travel'
    pilot.trip.target, pilot.trip.hop = pilot.DEN, { from = PW.BLOOD_MOOR, to = pilot.DEN, kind = 'warp' }
    pilot.stock.healing = function() return 4 end
    pilot.services.portal_scrolls = function() return 2 end
    return pilot, run
  end

  local P, W = den_travel('level12+denadmit')
  do
    local rows = {{id=1,type_id=4,location='container',page=4,code='tsc'},
                  {id=2,type_id=4,location='container',page=0,code='tsc'}}
    local prior = P.game
    P.game = {inventory_slots=function() return rows end,
      items=function() error('portal selection should only need inventory slots') end}
    assert(P.portal_scroll() == rows[2], 'only the loose inventory scroll is usable')
    rows[2] = nil
    assert(not P.portal_scroll(), 'scroll selection observes changes even in the same frame')
    P.game = prior
  end
  do
    local portal, sale = P.services.portal_scrolls, P.services.sale_value
    local gold, mana = P.stock.gold, P.stock.mana
    P.services.portal_scrolls = function() return 0 end
    P.services.sale_value = function() return 110 end
    P.stock.gold, P.stock.mana = function() return 31 end, function() return 2 end
    local doses, sales = P.means(W.machine, W.me)
    assert(doses == 2 and sales == 110, 'a partial key stack pays for the missing scroll before mana')
    P.services.portal_scrolls = portal
    assert(P.means(W.machine, W.me) == 4, 'a carried portal releases the purchase budget')
    local area = W.me.area
    W.me.area, W.machine.state, W.machine.data.supply_sale_at = P.DEN, 'clear', nil
    P.services.sale_value = function() return 480 end
    P.ADAPTER.flags(W.me)
    assert(not P.combat.elite_reserve and not P.combat.save_mana, 'a reachable full refill releases the reserve')
    P.services.portal_scrolls = function() return 0 end
    P.ADAPTER.flags(W.me)
    assert(P.combat.elite_reserve and P.combat.save_mana, 'unsold goods alone cannot release the reserve')
    W.machine.data.den_pack = { gone = true }
    P.ADAPTER.flags(W.me)
    assert(not P.combat.elite_reserve and not P.combat.save_mana, 'no more potions held back for a cleared pack')
    W.machine.data.den_pack = nil
    W.me.area, W.machine.state, P.services.portal_scrolls = area, 'travel', portal
    P.services.sale_value, P.stock.gold, P.stock.mana = sale, gold, mana
  end
  local doses = 4
  P.supplies = function() return doses end
  P.keep_players(W.machine, W.me)
  assert(W.players.configured == 8, 'the build still sets the Moor count before a quote exists')
  P.ADAPTER.players(W.me, false)
  assert(W.players.configured == 1 and W.machine.data.den_entry_quote.count == 1,
    'four mana doses admit P1 and upkeep preserves the explicit native receipt')
  doses = 10
  P.travel_players(W.machine, W.me)
  assert(W.players.configured == 1, 'an existing Den approach does not reprice every tick')
  W:arrive(P.DEN, 700, 700)
  P.ADAPTER.players(W.me, false)
  W.machine.state = 'clear'
  P.keep_players(W.machine, W.me)
  assert(W.players.configured == 1 and W.machine.data.den_entry_quote.entered, 'hold P1 through the Den clear')

  W.machine.state, W.machine.data.from_area = 'portal_heal', P.DEN
  W:arrive(P.TOWN, 500, 500)
  P.keep_players(W.machine, W.me)
  assert(W.players.configured == 1, 'restocking before a portal return retains the Den attempt')
  W:arrive(P.DEN, 700, 700)
  P.keep_players(W.machine, W.me)
  assert(W.players.configured == 1, 'the portal return does not invent a new Den travel quote')

  W:arrive(PW.BLOOD_MOOR, 500, 500)
  W.machine.state = 'decide'
  P.keep_players(W.machine, W.me)
  assert(W.players.configured == 8, 'the finished approach quote has no authority over the Moor')
  W.machine.state = 'travel'
  P.ADAPTER.players(W.me, false)
  assert(W.players.configured == 8 and W.machine.data.den_entry_quote.count == 8
    and not W.machine.data.den_entry_quote.entered, 'a fresh funded entry acknowledges its own P8 quote')
  W.machine.state = 'decide'
  P.keep_players(W.machine, W.me)
  assert(not W.machine.data.den_entry_quote, 'an interrupted approach cannot supply a later admission')
  W.machine.state, doses = 'travel', 4
  P.ADAPTER.players(W.me, false)
  assert(W.players.configured == 1, 'another committed approach checks its current supplies')
  W.quests[P.QUEST_DEN].reward_pending = true
  P.keep_players(W.machine, W.me)
  assert(not W.machine.data.den_entry_quote, 'Den credit retires the entry quote')

  P, W = den_travel('level12')
  P.supplies = function() return 4 end
  P.ADAPTER.players(W.me, false)
  assert(W.players.configured == 8 and not W.machine.data.den_entry_quote, 'the control retains the fixed Den count')
  P, W = den_travel('level12+denadmit+denlight')
  P.ADAPTER.players(W.me, false)
  assert(W.players.configured == 3 and not W.machine.data.den_entry_quote, 'the explicit Den spawn count takes precedence')
  do -- The trip to a known way home has its own budget. The Den keeps its spawn count.
    local function crossing(mana, scrolls, gold, sales)
      local p, w = den_travel('sprint+denrush+plainsfund')
      local m = w.machine
      w.waypoints[PW.COLD_PLAINS] = nil
      w.me.gold = gold
      m.data.den_marker, m.data.moor_cleared = { x = 4500, y = 5100 }, true
      p.stock.mana = function() return mana > 0 and 1 or 0 end
      p.stock.mana_points = function() return mana end
      p.stock.mana_dose = function() return 40 end
      p.services.portal_scrolls = function() return scrolls end
      p.services.sale_value = function() return sales end
      p.trip.hop = nil
      assert(p.opening(m, w.me) == 'travel' and p.trip.target == PW.COLD_PLAINS)
      p.ADAPTER.players(w.me, false)
      w:arrive(PW.COLD_PLAINS, 500, 500)
      p.keep_players(m, w.me)
      assert(p.opening(m, w.me) == 'activate_waypoint', 'secure the return before looking for supplies')
      w.waypoints[PW.COLD_PLAINS] = true
      return p, w, m
    end
    local p, w, m = crossing(14, 0, 23, 0)
    assert(w.players.configured == 3 and p.opening(m, w.me) == 'opening_moor')
    local stage = require('pilot.states.opening_moor')(p)
    stage.enter(m)
    local searched = 0
    p.note_packs, p.reflexes = noop, noop
    p.explorer.tick = function() searched = searched + 1; return 'moving' end
    p.means = function() return 1, 76 end
    assert(stage.tick(m) == nil and searched == 1, '99 gold would still leave the return scroll at Akara')
    p.means = function() return 1, 77 end
    assert(stage.tick(m) == 'decide' and p.opening(m, w.me) == 'take_waypoint' and m.data.waypoint_to == p.TOWN)
    assert(searched == 1, 'no further exploration once the scroll is affordable')
    w:arrive(p.TOWN, 500, 500)
    assert(p.opening(m, w.me) == 'den_return' and not m.data.plains_players)
    w:arrive(PW.BLOOD_MOOR, 500, 500)
    p.trip:to(p.DEN)
    p.ADAPTER.players(w.me, false)
    assert(w.players.configured == 7, 'the Den has its own player count')

    p, w, m = crossing(40, 0, 0, 0)
    assert(w.players.configured == 8 and p.opening(m, w.me) == 'opening_moor')
    assert(p.opening(m, w.me) == 'take_waypoint', 'an interrupted search cannot hold the return hostage')
    for _, offer in ipairs{{0, 1, 0, 0}, {0, 0, 20, 40}} do
      p, w, m = crossing(unpack(offer))
      assert(w.players.configured == 8 and p.opening(m, w.me) == 'take_waypoint')
    end
  end
  P, W = den_travel('sprint+denrush+roadstock')
  assert(P.new_visit().wanted.vps == 0, 'stamina cannot displace opening supplies')
  P.ADAPTER.players(W.me, false)
  assert(W.players.configured == 7, 'load the Den at seven players')
  W:arrive(P.DEN, 700, 700)
  W.machine.state = 'clear'
  P.keep_players(W.machine, W.me)
  assert(W.players.configured == 7)
  P.quest_done = function(id) return id == P.QUEST_DEN end
  W:arrive(P.COLD_PLAINS, 500, 500)
  P.keep_players(W.machine, W.me)
  assert(W.players.configured == 1, 'drop to one immediately after the mandatory clear')
  assert(P.new_visit().wanted.vps == 5 and P.loot_lib.SUPPLIES.vps == 5)
  P.set_flag('deep', true)
  assert(P.new_visit().wanted.vps == 0 and P.loot_lib.SUPPLIES.vps == 4)
  -- The XP leg only applies after the Den, in the first fields below
  -- the Frost Nova unlock. Existing supply and progression overrides win.
  P, W = den_travel('sprint+denrush+plainsxp')
  P.ADAPTER.players(W.me, false)
  assert(W.players.configured == 7)
  P.quest_done = function(id) return id == P.QUEST_DEN end
  W.machine.state, W.me.level = 'decide', 5
  for _, area in ipairs{P.COLD_PLAINS, 4, 10} do
    W:arrive(area, 500, 500)
    P.keep_players(W.machine, W.me)
    assert(W.players.configured == 2, 'field XP after the Den')
  end
  W.machine.data.poor = true
  P.keep_players(W.machine, W.me)
  assert(W.players.configured == 1, 'protect a short reserve')
  W.machine.data.poor = nil
  P.keep_players(W.machine, W.me)
  assert(W.players.configured == 2)
  W:arrive(5, 500, 500)
  P.keep_players(W.machine, W.me)
  assert(W.players.configured == 1, 'Dark Wood is outside the XP leg')
  W:arrive(P.COLD_PLAINS, 500, 500)
  W.me.level = 6
  P.keep_players(W.machine, W.me)
  assert(W.players.configured == 1, 'Frost Nova unlock ends the XP leg')
  W.me.level = 5
  P.set_flag('progress', true)
  P.keep_players(W.machine, W.me)
  assert(W.players.configured == 1, 'one player for the boss route even on a recovery detour')
  P, W = den_travel('level12+denrefill')
  P.ADAPTER.players(W.me, false)
  assert(W.players.configured == 3 and not W.machine.data.den_entry_quote)
  local state = require('pilot.states.opening_clear')(P)
  local rank, healing = 2, 2
  P.combat.known_skills = function() return {['Charged Bolt'] = {base_level = rank, level = 3}} end
  P.means = function() return 0, 0 end
  P.stock.healing = function() return healing end
  P.note_packs, P.reflexes = noop, function() return true end
  local me, m = W.me, W.machine
  me.mana, me.max_mana, me.life, me.max_life = 75, 100, 85, 100
  me.level = 2
  assert(not state.tick(m), 'the first refill does not buy the walk')
  me.level, rank = 3, 1
  assert(not state.tick(m), 'equipment cannot supply the second learned rank')
  rank, me.mana = 2, 74
  assert(not state.tick(m))
  me.mana, me.life = 75, 84
  assert(not state.tick(m))
  me.life, healing = 85, 1
  assert(not state.tick(m))
  healing, P.build.moor_refill = 2, nil
  assert(not state.tick(m) and not m.data.moor_cleared, 'the fixed count alone keeps the funding search')
  P.build.moor_refill = true
  local sends = #W.requests
  assert(state.tick(m) == 'decide' and m.data.moor_cleared and #W.requests == sends,
    'two ranks and the observed reserve release the Moor without a speculative request')
end

do -- A pre-gate completion route can recover progress before it acquires an anchor.
  local pilot
  local run = PW.run('scripts/game/pilot.lua', {area = 6, level = 7, frames = 0,
    store = { ['act1.build'] = 'level12+andyfinish+bossroute+routeheal+routedodge' },
    setup = function()
      local state = require('pilot.state')
      local new = state.new
      state.new = function() pilot = new(); return pilot end
    end,
  })
  local data = run.machine.data
  pilot.known_waypoints = function() return {} end
  assert(not run.machine.town_heals(false, run.me), 'ordinary leveling can still restart')
  data.objective, data.farm_area = {area = 35, boss_route = true}, 35
  assert(run.machine.town_heals(false, run.me), 'preserve the unanchored forward route')
  pilot.known_waypoints = function() return {[6] = true} end
  assert(not run.machine.town_heals(false, run.me), 'a saved anchor can get her back')
  pilot.set_flag('progress', true)
  assert(run.machine.town_heals(false, run.me), 'boss progression retains its normal recovery')

  run.machine.state = 'farm'
  pilot.trip.status, pilot.trip.hop = 'moving', {from = run.me.area}
  pilot.combat.target_id = nil
  pilot.combat.dodge = function() return false end
  pilot.combat.buff = function() return false end
  pilot.combat.dodge_with_retreat_owner = function(_, _, target, passage)
    assert(not target and passage == pilot.passage_heading)
    return true
  end
  assert(pilot.ADAPTER.dodge_and_buff(run.me), 'forward travel retains a verified dodge before the next route step')
  pilot.trip.hop.interacted_at = 1200
  assert(not pilot.ADAPTER.dodge_and_buff(run.me), 'a sent warp keeps the existing arbitration')
end

do -- A verified retreat can finish without blocking new combat or an owned object.
  local P
  local run = PW.run('scripts/game/pilot.lua', {area = 28, level = 7, frames = 0,
    store = { ['act1.build'] = 'level12+andyfinish+bossroute+transitowner' },
    setup = function()
      local state = require('pilot.state')
      local new = state.new
      state.new = function() P = new(); return P end
    end,
  })
  local m, me = run.machine, run.me
  local c, owns, threat, held, fights, loot = P.combat, false, false, true, 0, 0
  m.data.wp_mover = {owns_object = function() return owns end}
  m.data.objective, m.data.farm_area = {area = 37, boss_route = true}, 37
  P.trip.status, P.trip.hop = 'moving', {from = me.area}
  P.trip.mover.owns_object = function() return owns end
  P.loot.approach = function() loot = loot + 1; return true end
  P.travel_filter, P.worth_filter = function() end, function() end
  P.cross_reach = function() return false end
  c.buff, c.dodge = function() return false end, function() return false end
  c.holds_clear_retreat = function() return held end
  c.threat = function() return threat end
  c.fight = function() fights = fights + 1 end
  c.dry = function() return false end
  for _, state in ipairs{'activate_waypoint','farm','travel'} do
    m.state, held, owns, threat = state, true, false, false
    c.ordinary_retreat = {transit=state}
    local before, before_fights = loot, fights
    P.ADAPTER.begin_frame()
    assert(not P.ADAPTER.dodge_and_buff(me) and c.transit_escape==state)
    assert(P.reflexes(me, P.TRAVEL_SIGHT, true) and loot==before,
      'a progressing escape owns the elective approach in '..state)
    threat = true
    assert(P.reflexes(me, P.TRAVEL_SIGHT, true) and fights==before_fights+1)
    threat, held = false, false
    P.ADAPTER.begin_frame()
    assert(not P.ADAPTER.dodge_and_buff(me))
    assert(P.reflexes(me, P.TRAVEL_SIGHT, true) and loot==before+1, 'release on lost motion')
  end
  m.state, owns = 'activate_waypoint', true
  assert(not P.AVOID.transit_owner(me))
  m.state, P.trip.hop.interacted_at = 'travel', 1200
  assert(not P.AVOID.transit_owner(me))
end

do -- Elective transit restocking yields to an accepted warp or route object.
  local object_owned, clear, checks = false, true, 0
  local me = {area = 6}
  local P = setmetatable({build = {refill_during_farm_transit = true}, CATACOMBS_4 = 37,
    game = {me = function() return me end}, flag = function() return false end,
    trip = {mover = {owns_object = function() return object_owned end}},
    combat = {ground_clear = function() return clear end},
    select_waypoint = function() return true end,
    travel_restock = function() checks = checks + 1; return 'portal_heal' end,
  }, {__index = _G})
  local farm = require('pilot.states.farm')(P)
  local m = {data = {farm_area = 35}}
  assert(farm.tick(m) == 'portal_heal' and checks == 1, 'restock before taking the next anchor')
  P.trip.hop = {from = 6, to = 20, interacted_at = 1000}
  assert(farm.tick(m) == 'activate_waypoint' and checks == 1, 'do not displace a warp request')
  P.trip.hop, object_owned = nil, true
  assert(farm.tick(m) == 'activate_waypoint' and checks == 1, 'do not displace any route object interaction')
  object_owned, clear = false, false
  assert(farm.tick(m) == 'activate_waypoint' and checks == 1, 'ground hazards cannot authorize an elective portal')
end

do -- Balance an underfunded potion purchase on the way to the boss.
  local pilot
  local W = PW.run('scripts/game/pilot.lua', { area = 1, level = 5, frames = 0,
    store = { ['act1.build'] = 'level12+andyfinish+bossroute+routebalance' },
    setup = function()
      local state = require('pilot.state')
      local new = state.new
      state.new = function()
        pilot = new()
        return pilot
      end
    end,
  })
  W.quests[pilot.QUEST_DEN] = { completed = false }
  assert(not pilot.new_visit().base_potion_prices)
  W.quests[pilot.QUEST_DEN].completed = true
  local prices = pilot.new_visit().base_potion_prices
  assert(prices and prices.hp == pilot.HEALING_POTION_GOLD and prices.mp == pilot.MANA_POTION_GOLD)
  local before = pilot.restock_gold()
  pilot.set_flag('progress', true)
  assert(pilot.new_visit().wanted.hp == 8 and pilot.restock_gold() == before + 4 * prices.hp)
  pilot.set_flag('progress', false)
  pilot.build.balance_route_supplies = false
  assert(not pilot.new_visit().base_potion_prices)
  pilot.set_flag('progress', true)
  pilot.build.boss_scroll_reserve = true
  pilot.set_flag('deep', true)
  local visit = pilot.new_visit()
  assert(visit.base_potion_prices and pilot.loot.reserve == visit.wanted and pilot.gather.reserve == visit.wanted)
  assert(visit.wanted.tsc == 2 and visit.wanted.hp == 8)
  assert(visit.readings_needed == nil, 'usual visits retain their book and reserve')
  pilot.build.identify_on_demand = true
  local waiting = { {id=7}, {id=8} }
  pilot.unread = function(player)
    assert(player)
    return waiting
  end
  visit = pilot.new_visit()
  assert(visit.wanted.isc == 2)
  waiting = { waiting[1] }
  assert(visit.readings_needed(game.me()) == 1, 'only the unsold item still needs identification')
end

do -- One horizon prices every Act I alternative and preserves an unchanged route.
  local pilot
  local W = PW.run('scripts/game/pilot.lua', { area = PW.COLD_PLAINS, level = 6, frames = 0,
    store = { ['act1.build'] = 'level12+andyfinish+bossroute+xphorizon' },
    setup = function()
      local state = require('pilot.state')
      local new = state.new
      state.new = function()
        pilot = new()
        return pilot
      end
    end,
  })
  local quotes, discards, selected = {}, 0, 5
  pilot.leveling.choose = function(_, _, options)
    quotes[#quotes + 1] = options
    return selected, 'chosen farm', '', 1
  end
  pilot.trip.discard_leg_resume = function() discards = discards + 1 end
  W.me.experience = 22680 -- The XP and reported level temporarily disagree.
  pilot.objective(W.machine, W.me)
  assert(#quotes == 4 and not quotes[1].xp_horizon, 'an inconsistent snapshot prices the ordinary stay')
  W.me.experience, quotes = 21833, {}
  local goal = pilot.objective(W.machine, W.me)
  local horizon = quotes[1].xp_horizon
  assert(#quotes == 4 and horizon.needed == 847 and horizon.fraction == 847 / 8505)
  assert(quotes[2].xp_horizon == horizon and quotes[3].xp_horizon == horizon and not quotes[4].xp_horizon)
  W.me.experience = 22000
  assert(pilot.objective(W.machine, W.me) == goal and #quotes == 4, 'the quote holds while still in the same area')
  assert(pilot.objective(W.machine, W.me, nil, true) == goal and #quotes == 8 and quotes[5].xp_horizon.needed == 680
    and discards == 1, 'a new decision prices current XP without replacing the same route')
  W.me.experience = 22100
  W:arrive(4, 500, 500)
  assert(pilot.objective(W.machine, W.me) == goal and #quotes == 12 and quotes[9].xp_horizon.needed == 580
    and discards == 1, 'a new area reprices the same stop without retiring the current owner')
  selected = 4
  W:arrive(10, 500, 500)
  assert(pilot.objective(W.machine, W.me).area == 4 and discards == 2, 'a different stop retires the replaced owner')
end

do -- A one-level recovery must pay for the walk from a waypoint we can actually use.
  local pilot
  local W = PW.run('scripts/game/pilot.lua', { area = PW.TOWN, level = 6, frames = 0,
    store = { ['act1.build'] = 'sprint+andyfinish+bossroute+returnpoint' },
    waypoints = { [PW.TOWN] = true, [PW.COLD_PLAINS] = true, [27] = true },
    setup = function()
      local state = require('pilot.state')
      local new = state.new
      state.new = function() pilot = new(); return pilot end
      require('lib.progression').short = function() return false end
    end,
  })
  W.me.experience = 22448
  local flags = { progress = true, ['progress_fails.6'] = pilot.PROGRESS.tries }
  pilot.flag = function(name) return flags[name] end
  local marsh, tower, outer = 6, 20, 27
  local hops = { [PW.COLD_PLAINS] = 7, [marsh] = 2, [outer] = 4, [PW.TOWN] = 9 }
  local evaluation = { level_info = function(id)
    return { monster_level = 6, waypoint = id ~= PW.TOWN and hops[id] ~= nil }
  end }
  pilot.leveling.hops_from = function(from) return { [tower] = hops[from] } end
  local quotes = {}
  pilot.leveling.choose = function(_, _, options)
    quotes[#quotes + 1] = options
    return tower, 'chosen farm', '', 1
  end
  local _, via = pilot.all_farms(evaluation)
  assert(via[tower] == marsh, 'ordinary long-term farming can acquire the Marsh waypoint')
  local goal = pilot.objective(W.machine, W.me, evaluation)
  assert(goal.via == outer and quotes[1].hops[tower] == 5 and quotes[3].hops[tower] == 6,
    'recovery has to walk from the Outer Cloister, including on restart')
  assert(quotes[1].xp_horizon.needed == 232 and quotes[2].xp_horizon == quotes[1].xp_horizon
    and quotes[3].xp_horizon == quotes[1].xp_horizon and not quotes[4].xp_horizon)
  W.machine.data.objective, flags['wp.6'] = nil, true
  assert(pilot.objective(W.machine, W.me, evaluation).via == marsh, 'remembered activation is enough to ride')
  W.machine.data.objective, pilot.wp_refused[marsh] = nil, true
  assert(pilot.objective(W.machine, W.me, evaluation).via == outer, 'refused rides are unavailable')
  W.machine.data.objective, W.waypoints, pilot.wp_refused[marsh], flags['wp.6'] = nil, {}, nil, nil
  assert(pilot.objective(W.machine, W.me, evaluation).via == marsh, 'without a waypoint plan an acquisition')
end

do -- Retire only a complete, stable set of terminal waypoint approaches.
  local me = { area = 29, x = 0, y = 0 }
  local wp = { id = 121, waypoint = true, x = 200, y = 0, mode = 0 }
  local door = { id = 124, door = true, x = 2, y = 0, mode = 0 }
  local moves, door_pending, clicks, panel, ready = {}, false, 0, false, true
  local result = 'failed'
  local mover = { status = 'idle' }
  function mover:to(x, y)
    moves[#moves + 1] = string.format('%.3f,%.3f', x, y)
    self.status = result
  end
  function mover:owns_object() return door_pending end
  function mover:tick()
    if door_pending then door_pending, self.status = false, 'failed' end
    return self.status
  end
  local P = setmetatable({
    build = { prove_waypoint_approach = true }, PORTAL = {},
    game = { me = function() return me end, ui = function() return panel end,
      units = function() return { wp, door } end, level_name = tostring,
      level_info = function() return { waypoint = true } end,
      waypoints = function() return { [29] = true } end },
    map = { line_of_sight = function() return true end },
    move = { new = function() mover.status = 'idle'; return mover end,
      closed_door_ahead = dofile('scripts/lib/move.lua').closed_door_ahead },
    world = require('lib.world'), wp_refused = {}, known_waypoints = function() return {} end,
    act = { ready = function() return ready end }, trip = {},
    waypoint_spawn = function() return wp end, now = function() return 1000 end,
    players = noop, reflexes = noop, opening_sight = noop, print = noop, flag = noop, set_flag = noop,
    MOVEMENT = { route = noop, retire = noop },
  }, { __index = _G })
  require('pilot.rules')(P)
  require('pilot.objective')(P)
  P.OPENING.only = noop
  P.RAVEN.close = function(_, to) return to end
  P.WAYPOINT.click = function()
    return { tick = function() clicks = clicks + 1; return 'pending' end }
  end
  local state = require('pilot.states.activate_waypoint')(P)
  local function start()
    local m = { data = { wp_resume = 'farm' } }
    state.enter(m)
    moves = {}
    return m
  end
  local m = start()
  for _ = 1, 9 do assert(state.tick(m) == nil and not m.data.no_wp) end
  local endpoints = {}
  for _, xy in ipairs(moves) do assert(not endpoints[xy]); endpoints[xy] = true end
  assert(#moves == 9, 'the entire ring must be tried')
  door_pending, mover.status = true, 'moving'
  assert(state.tick(m) == nil and not door_pending and #moves == 9, 'settle the open door receipt before retiring')
  assert(state.tick(m) == 'farm' and m.data.no_wp == me.area and #moves == 9, 'all nine failed; keep the main route')

  wp.x = 20
  assert(not P.select_waypoint(m, me, 'farm'), 'an exhausted waypoint outside click reach cannot restart the loop')
  wp.x = 10
  assert(not P.select_waypoint(m, me, 'farm'), 'a clear missile ray through a closed door cannot restart an exhausted approach')
  door.mode = 2
  assert(P.select_waypoint(m, me, 'farm'), 'a waypoint that can be clicked renews the attempt')
  state.enter(m)
  door.mode = 0
  -- The Jail doorway admits a missile ray while the closed door still stops a walk.
  local prior = #moves
  assert(state.tick(m) == nil and clicks == 0 and #moves == prior + 1 and not m.data.wp_click,
    'keep the approach under mover control at a closed door even with line of sight')
  door_pending, mover.status, door.mode = true, 'moving', 2
  assert(state.tick(m) == nil and not door_pending and clicks == 0, 'reconcile the door before the waypoint')
  assert(state.tick(m) == nil and clicks == 1 and m.data.wp_click, 'the nearby native click owns its receipt')
  panel = true
  assert(state.tick(m) == 'farm' and clicks == 2, 'the opened panel settles the click and resumes the route')

  panel, wp.x, door.mode = false, 200, 0
  m = start()
  for _ = 1, 8 do assert(state.tick(m) == nil) end
  me.x = P.WAYPOINT.stand
  assert(state.tick(m) == nil and not m.data.no_wp, 'material movement renews the proof')
  for _ = 1, 8 do assert(state.tick(m) == nil) end
  door.mode = 2
  assert(state.tick(m) == nil and not m.data.no_wp, 'an observed changing door renews the proof')
  for _ = 1, 8 do assert(state.tick(m) == nil) end
  assert(state.tick(m) == 'farm', 'all nine terminal failures can settle after the door stays stable')

  m = start()
  result = 'arrived'
  assert(state.tick(m) == nil)
  result = 'failed'
  for _ = 1, 9 do assert(state.tick(m) == nil and not m.data.no_wp) end
  assert(state.tick(m) == 'farm', 'an arrived endpoint never contributes a terminal failure')
end

do -- Use freshly opened Catacombs waypoint only when it can fund a real refill.
  local deficit, gold = 130, 150
  local history = { [1] = true, [35] = true }
  local P = setmetatable({
    build = { boss_waypoint_shop = true }, TOWN = 1, wp_refused = {},
    game = {me=function() return {area=35} end, ui=function() return true end,
      waypoints=function() return history end, level_name=function() return 'Catacombs 2' end},
    set_flag = noop, progressing = function() return true end, new_visit = function() return {} end,
    stock = {gold=function() return gold end},
    PROGRESS={supply_deficit=function() return deficit end},
    finish_waypoint=function() return 'farm' end,
    RAVEN={close=function(_, next_state) return next_state end},
  }, { __index = _G })
  local state = require('pilot.states.activate_waypoint')(P)
  local m = { data = { wp_resume = 'farm' } }
  assert(state.tick(m) == 'take_waypoint' and m.data.waypoint_to == 1 and P.visit)
  m.data.wp_resume, gold = 'farm', 10
  assert(state.tick(m) == 'farm', 'no return to town when the reserves are unaffordable')
  deficit, gold = 0, 160
  assert(state.tick(m) == 'farm', 'no return to town with reserves intact')
end

do -- The marker by the Den reserves the scroll while the Cold Plains waypoint is the way home.
  local function marker_trip(mode, fund)
    local pilot
    return PW.run('scripts/game/pilot.lua', {
      area = PW.COLD_PLAINS, den = 'open', level = 3, frames = 24,
      store = { ['act1.build'] = fund and 'sprint+plainsfund' or 'sprint', ['act1.Diff.waypoints_read'] = true },
      setup = function(W)
        local state = require('pilot.state')
        local new = state.new
        state.new = function()
          pilot = new()
          return pilot
        end
        if mode == 'refusal' then
          act.waypoint = function(level)
            W:request('act.waypoint', level)
            return false
          end
        end
      end,
      loaded = function(W)
        W.items = {}
        W.machine.data.den_marker = { x = 4500, y = 5100 }
        if fund then
          W.me.gold, W.me.stash_gold = 0, 0
          pilot.stock.mana, pilot.services.portal_scrolls, pilot.services.sale_value = function() return 0 end,
            function() return 0 end, function() return 0 end
        end
        W.machine:go('decide')
        if mode == 'stuck' then
          pilot.combat.stuck = function() return true end
        else
          W.me.life, W.flags.healing = 45, 0
        end
        if mode == 'unknown' then W.waypoints[PW.COLD_PLAINS] = nil end
        if mode == 'missing' then
          W.objects = {}
          pilot.waypoint_spawn = noop
        end
        if mode == 'chicken' then
          W.me.life = 10
          W.hostiles = { { id = 19, class_id = 5, alive = true, area = PW.COLD_PLAINS, x = W.me.x + 2, y = W.me.y } }
        end
      end,
      until_ = function(W) return W.me.in_town or W.machine:is('save_exit') end,
    })
  end
  for _, mode in ipairs{'stuck', 'hurt'} do
    local W = marker_trip(mode)
    local ride = W.action.tally['ride by waypoint']
    assert(W.me.in_town and ride and ride.done == 1, 'marker recovery must finish the waypoint ride when ' .. mode)
    W = marker_trip(mode, true)
    assert(W.me.in_town and W.machine.data.plains_searched and W.action.tally['ride by waypoint'].done == 1,
      'a recovery order must supersede even a pending search for supplies when ' .. mode)
  end
  for _, mode in ipairs{'unknown', 'missing', 'chicken', 'refusal'} do
    local W = marker_trip(mode)
    assert(W.machine:is('save_exit'), 'do not persist with an unavailable or unsafe ride: ' .. mode)
    local ride = W.action.tally['ride by waypoint']
    if mode == 'refusal' then assert(ride and ride.failed == 1) else assert(not ride) end
  end
end

do -- The real pilot reconciles the open-panel handoff before elective recovery.
  local function waypoint_shop(mode)
    local pilot
    return PW.run('scripts/game/pilot.lua', { area = 35, level = 12, frames = 15,
      store = { ['act1.build'] = 'level12+andyfinish+bossroute' .. (mode == 'ordinary' and '' or '+waypointshop'),
        ['act1.Diff.progress'] = true },
      waypoints = { [PW.TOWN] = true, [35] = true },
      setup = function(W)
        W.objects = { { id = 935, waypoint = true, class_id = 119, mode = 0, x = 503, y = 500 } }
        local presets = map.presets
        map.presets = function(area)
          if area == 35 then return { { type = 'object', class_id = 119, x = 503, y = 500 } } end
          return presets(area)
        end
        local state = require('pilot.state')
        local new = state.new
        state.new = function()
          pilot = new()
          return pilot
        end
        if mode == 'refused' then
          act.waypoint = function(level)
            W:request('act.waypoint', level)
            return false
          end
        elseif mode == 'dry' then
          act.waypoint = function(level)
            W:request('act.waypoint', level)
            W.ui.waypoint = false
            W:after(3, function(w) w:arrive(level, 104.5, 100.5) end)
          end
        end
      end,
      loaded = function(W)
        pilot.PROGRESS.supply_deficit = function() return 120 end
        pilot.loot.grab = function()
          if W.machine:is('take_waypoint') then W:request('fixture.loot_grab', '') end
        end
        W.machine.data.wp_resume = 'farm'
        W.machine:go('activate_waypoint')
      end,
      script = function(W)
        if not W.machine:is('take_waypoint') or W.me.in_town then return end
        W.flags.dry = mode == 'dry' or mode == 'lost'
        if mode == 'lost' then W.ui.waypoint = false end
        if mode == 'emergency' or mode == 'chicken' then
          W.me.life = mode == 'chicken' and 10 or 55
          W.hostiles = { { id = 19, class_id = 5, alive = true, area = 35, x = 505, y = 500 } }
        end
      end,
      until_ = function(W)
        return W.machine:is('decide') or W.machine:is('farm') or W.machine:is('portal_heal') or W.machine:is('save_exit')
      end,
    })
  end

  local dry = waypoint_shop('dry')
  local sent, opened = 0, 0
  for _, request in ipairs(dry.requests) do
    assert(not request:find('fixture.loot_grab', 1, true) and not request:find('act.use_item', 1, true))
    if request:find('act.waypoint 1 take_waypoint', 1, true) then sent = sent + 1 end
    if request:find('act.interact 935 activate_waypoint', 1, true) then opened = opened + 1 end
  end
  local receipt = dry.action.tally['ride by waypoint']
  assert(opened == 1 and sent == 1 and receipt and receipt.done == 1 and receipt.frames == 3
    and dry.me.in_town and dry.machine:is('decide'),
    table.concat(dry.log, '\n'))
  assert(not dry.machine.data.wp_open_ride, 'arrival retires the open-panel handoff')

  local ordinary = waypoint_shop('ordinary')
  assert(ordinary.machine:is('farm') and not ordinary.ui.waypoint and not ordinary.action.tally['ride by waypoint'],
    'ordinary activation closes its panel and resumes the route')
  local refused = waypoint_shop('refused')
  assert(refused.machine:is('decide') and not refused.ui.waypoint and not refused.machine.data.wp_open_ride
    and refused.action.tally['ride by waypoint'].failed == 1, 'refusal settles both ride and handoff')
  for mode, target in pairs({ chicken = 'save_exit', emergency = 'portal_heal', lost = 'portal_heal' }) do
    local stopped = waypoint_shop(mode)
    assert(stopped.machine:is(target) and not stopped.machine.data.wp_open_ride
      and not stopped.action.tally['ride by waypoint'], mode .. ' preempts the handoff\n' .. table.concat(stopped.log, '\n'))
  end
end

do
  local clock, sent, mode, danger = 1000, 0, 0, false
  local me = { id=1, area=2, x=10.5, y=10.5, mode=1, life=50, max_life=50,
    mana=3, max_mana=30, stamina=20, max_stamina=60 }
  local object = { id=2, area=2, class_id=7, x=11.5, y=10.5, shrine_code=3 }
  local function observe()
    object.mode = mode
    return object
  end
  local env = setmetatable({
    build={use_nearby_shrines=true},
    bot={is=function(_, state) return state=='travel' end},
    combat={hostiles=function() return danger and {{}} or {} end, ground_clear=function() return true end},
    now=function() return clock end, flag=function() return false end,
    game={unit=observe, units=function() return {observe()} end, state=function() return false end},
    act={use_shrine=function(target, code)
      assert(target.id==2 and code==3)
      sent=sent+1
      return true
    end},
  }, {__index=_G})
  local old_charon=charon
  charon={now=env.now}
  require('pilot.upkeep')(env)
  danger=true
  assert(not env.UPKEEP.shrine(me) and sent==0)
  danger=false
  me.mode=3
  clock=clock+240
  assert(env.UPKEEP.shrine(me) and sent==1)
  clock=clock+40
  assert(not env.UPKEEP.shrine(me) and sent==1)
  mode=1
  clock=clock+240
  assert(not env.UPKEEP.shrine(me) and sent==1)
  charon=old_charon
end

do -- Supply recovery shares the route deadline. Other states can opt into the same policy.
  local P
  local W = PW.run('scripts/game/pilot.lua', { area = PW.COLD_PLAINS, level = 3, frames = 0,
    setup = function()
      local state = require('pilot.state')
      local new = state.new
      state.new = function() P = new(); return P end
    end,
  })
  map.begin_explore, map.begin_path = noop, noop
  assert(P.ADAPTER.begin_frame() == W.t + 8 and not P.bot.explore_deadline)
  local original = P.bot.state
  P.bot.state = 'farm'
  P.ADAPTER.begin_frame()
  assert(not P.bot.explore_deadline)
  P.bot.data.boss_supply_stage = {recover=true}
  local budget = P.ADAPTER.begin_frame()
  assert(type(P.bot.explore_deadline)=='table' and P.bot.explore_deadline.deadline==budget)
  P.bot.explore_deadline.explore_step = true
  P.ADAPTER.begin_frame()
  assert(not P.bot.explore_deadline.explore_step, 'a new frame must release the previous work charge')
  map.begin_path = nil
  P.ADAPTER.begin_frame()
  assert(not P.bot.explore_deadline, 'both native job types are required')
  map.begin_path = noop
  P.bot.state = 'take_waypoint'
  P.ADAPTER.begin_frame()
  assert(not P.bot.explore_deadline, 'a pending supply trip does not own the waypoint tick')
  P.bot.state, P.bot.data.boss_supply_stage = original, nil
  W.store['bench.async_explore'] = true
  assert(P.ADAPTER.begin_frame() == W.t + 8 and P.bot.explore_deadline == W.t + 8)
  W.store['bench.explore_frame'] = true
  local closed, canceled = 0, 0
  P.explorer = {level=W.me.area, choice_query={}, cancel_choice=function(self)
    canceled=canceled+1; self.choice_query=nil
  end, mover={async_doors=true, route_plan={}, release_route_job=function() closed=closed+1 end}}
  local deadline, previous, state = P.ADAPTER.begin_frame()
  assert(P.bot.explore_deadline.deadline == deadline and P.bot.travel_deadline == deadline)
  local neural = P.combat.neural
  neural.deferred_detours, neural.detour_request = true, {id=42}
  P.combat.fight_frame, P.combat.target_id = W.frame, 42
  neural.advance_detour = function(self)
    assert(closed==1, 'the explorer releases the route slot before a combat detour captures')
    self.detour_request=nil
  end
  P.ADAPTER.finish_frame(W.frame,deadline,previous,state)
  assert(closed==1 and canceled==0 and not P.bot.explore_deadline)
  deadline,previous,state=P.ADAPTER.begin_frame()
  P.explorer=nil
  P.ADAPTER.finish_frame(W.frame,deadline,previous,state)
  assert(closed==2 and canceled==1,'replacing the explorer retires both kinds of jobs')
end

real_print('pilot unit checks passed')
dofile('tests/script_pilot_bossdelivery.lua')
