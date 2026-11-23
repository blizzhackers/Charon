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

real_print('pilot unit checks passed')
