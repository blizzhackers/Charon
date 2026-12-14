-- The pilot against the incumbent (scripts/pilot/DESIGN.md section 6, ADAPTER.md
-- section 5 item 7): game/act1.lua and game/pilot.lua are each driven through the same
-- scripted client (tests/pilot_world.lua), frame by frame, and must ask the game for the
-- same requests in the same order (kind, target, count), from the same state, with the
-- same transitions. Where a scenario leaves the slice the streams part by design, and the
-- case says where.
--
-- Run in a Lua state of its own (tests/script_host.cpp); paths are relative to the
-- repository root.
local PW = dofile('tests/pilot_world.lua')
local TOWN, COLD_PLAINS, differential = PW.TOWN, PW.COLD_PLAINS, PW.differential
------------------------------------------------------------------------------
-- Scenario 1: a game starts in town: the quest refresh, the town's waypoint list, the
-- town visit, then the farm by waypoint: the click, the ride, and the search there.
------------------------------------------------------------------------------
do
  local _, new = differential('town visit and waypoint ride', { area = TOWN, level = 7, frames = 70,
    store = { ['act1.build'] = 'level12' } },
    { 'act.request_quest_refresh', 'decide -> sync_waypoints', 'town.buy 601', 'town.buy 602',
      'decide -> farm', 'farm -> take_waypoint', 'act.waypoint 3', 'take_waypoint -> decide', 'act.players 5' })
  assert(new.store['act1.Diff.waypoints_read'] == true, 'scenario 1: the town waypoint list is read and kept')
end

------------------------------------------------------------------------------
-- Scenario 2: a fight in the farm area, then out of mana with a scroll: the portal to
-- town (the read, the crossing), the visit, and the crossing back.
------------------------------------------------------------------------------
do
  differential('fight and portal recovery', { area = COLD_PLAINS, level = 7, frames = 90,
    store = { ['act1.build'] = 'level12', ['act1.Diff.waypoints_read'] = true },
    script = function(W)
      if W.frame == 8 then
        W.hostiles = { { id = 50, class_id = 5, name = 'Zombie', alive = true, area = COLD_PLAINS, x = 504, y = 501,
          life_percent = 1000 } }
      end
      if W.frame == 12 then W.flags.oom = true end
      if W.me.in_town then W.flags.oom = false end
    end },
    { 'act.cast_at right #50', 'farm -> portal_heal', 'act.use_item 300', 'act.interact 777', 'town.buy 601',
      'act.interact 778', 'portal_heal -> decide' })
end

------------------------------------------------------------------------------
-- Scenario 3: a fight that turns: two close and her life falling, the chicken, the save
-- and exit sent in the same frame.
------------------------------------------------------------------------------
do
  differential('fight and chicken', { area = COLD_PLAINS, level = 7, frames = 60,
    store = { ['act1.build'] = 'level12', ['act1.Diff.waypoints_read'] = true },
    script = function(W)
      if W.frame == 8 then
        W.hostiles = {
          { id = 51, class_id = 5, name = 'Zombie', alive = true, area = COLD_PLAINS, x = 502, y = 501, life_percent = 400 },
          { id = 52, class_id = 5, name = 'Zombie', alive = true, area = COLD_PLAINS, x = 503, y = 499, life_percent = 400 } }
      end
      if W.frame > 10 and W.me.life > 10 then W.me.life = W.me.life - 9 end
    end },
    { 'farm -> save_exit', 'act.leave_game' })
end

------------------------------------------------------------------------------
-- The supervisor (ADAPTER.md section 5 item 4), each case through both drivers.
------------------------------------------------------------------------------
local FIELD = { ['act1.build'] = 'level12', ['act1.Diff.waypoints_read'] = true }
local function field(extra)
  local store = {}
  for k, v in pairs(FIELD) do store[k] = v end
  for k, v in pairs(extra or {}) do store[k] = v end
  return store
end
local function zombie(id, x, y)
  return { id = id, class_id = 5, name = 'Zombie', alive = true, area = COLD_PLAINS, x = x, y = y, life_percent = 100000 }
end
local function first(lines, pattern)
  for i, line in ipairs(lines) do if line:find(pattern, 1, true) then return i, line end end
end
local function frame_of(line) return tonumber(line:match('^f(%d+)')) end

do -- the chicken, crowded: under a quarter of her life with two within five subtiles
  local _, new = differential('chicken among two', { area = COLD_PLAINS, frames = 400, store = field(),
    script = function(W)
      if W.frame == 8 then W.hostiles = { zombie(51, 502, 501), zombie(52, 503, 499) } end
      if W.frame > 10 then W.me.life = W.me.life - 0.25 end -- slower than a burst
    end },
    { 'farm -> save_exit (chicken: 24% life with 2 monsters close)', 'act.leave_game' })
  local _, leave = first(new.requests, 'act.leave_game')
  local _, chicken = first(new.transitions, 'chicken')
  assert(frame_of(leave) == frame_of(chicken), 'chicken: the save and exit is sent in the frame of the transition')
end

do -- the chicken, low: under 15% with one near (and no burst)
  differential('chicken low', { area = COLD_PLAINS, frames = 400, store = field(),
    script = function(W)
      if W.frame == 8 then W.hostiles = { zombie(53, 507, 500) } end
      if W.frame > 10 then W.me.life = W.me.life - 0.25 end
    end },
    { 'farm -> save_exit (chicken: 14% life with monsters near)', 'act.leave_game' })
end

do -- the chicken, burst: what two seconds took is as much as what is left
  differential('chicken burst', { area = COLD_PLAINS, frames = 40, store = field(),
    script = function(W)
      if W.frame == 8 then W.hostiles = { zombie(54, 507, 500) } end
      if W.frame == 12 then W.me.life = 45 end
    end },
    { 'farm -> save_exit (chicken: 45% life after losing 55% in 2 s)', 'act.leave_game' })
end

do -- the levelling reset: hurt with nothing to drink, where a town heal is not worth it
  differential('levelling reset', { area = COLD_PLAINS, frames = 40, store = field(),
    script = function(W)
      if W.frame == 8 then W.hostiles = { zombie(55, 520, 500) }; W.flags.healing = 0; W.me.life = 40 end
    end },
    { 'farm -> save_exit (low life and no potions; a new game, not a town heal)', 'act.leave_game' })
end

do -- the urgent portal: its clock starts after the entry that clears it, and runs out in 4 s
  local _, new = differential('urgent portal clock', { area = COLD_PLAINS, frames = 200,
    store = field({ ['act1.Diff.progress'] = true }),
    script = function(W)
      if W.frame == 8 then W.hostiles = { zombie(56, 506, 500) } end
      if W.frame == 12 then W.me.life = 55; W.busy = true end -- not ready: the scroll waits, she dodges
    end },
    { 'farm -> portal_heal (rapid life loss; portal before chicken)', 'portal_heal -> save_exit (urgent town portal timed out)' })
  local _, entry = first(new.transitions, 'farm -> portal_heal')
  local _, out = first(new.transitions, 'urgent town portal timed out')
  assert(frame_of(out) - frame_of(entry) == 100, 'urgent portal: 4000 ms of game time from the entry, 100 frames')
end

do -- the frozen client: five seconds unable to act out of town
  local _, new = differential('frozen client', { area = COLD_PLAINS, frames = 200, store = field(),
    script = function(W) if W.frame == 10 then W.me.can_act = false end end },
    { 'farm -> save_exit (client frozen)', 'act.leave_game' })
  local _, out = first(new.transitions, 'client frozen')
  assert(frame_of(out) == 10 + 126, 'frozen: the first frame more than 5000 ms after it began')
end

do -- the position watch: a minute without a change of place or experience, three times
  local _, new = differential('stalled three times', { area = COLD_PLAINS, frames = 4700, store = field() },
    { 'farm -> decide (stalled)', 'farm -> save_exit (stalled three times)' })
  local stalls = 0
  for _, line in ipairs(new.transitions) do if line:find('(stalled)', 1, true) then stalls = stalls + 1 end end
  assert(stalls == 2, 'stall: twice a re-plan, the third time a new game')
end

do -- the gain watch: moving, but four minutes without experience, gold, a kill or new ground
  differential('no gain', { area = COLD_PLAINS, frames = 6200, store = field(),
    script = function(W) W.me.x = W.frame % 2 == 0 and 500.5 or 503.5 end },
    { 'farm -> save_exit (no experience, gold or new ground for four minutes)', 'act.leave_game' })
end

do -- the repeat watch: a new game the first time, the run given up the second
  local scenario = { area = COLD_PLAINS, frames = 10, store = field(),
    loaded = function(W) W.machine.repeated = { from = 'farm', to = 'decide', reason = 'a loop', count = 12 } end }
  local _, new = differential('repeat watch, first game', scenario,
    { 'warm -> save_exit (the same step over and over: farm -> decide (a loop))' })
  assert(new.store['act1.repeated'] == 'farm -> decide (a loop)' and not new.store['act1.abort'],
    'repeat: remembered, not given up')
  scenario.store = new.store
  local _, again = differential('repeat watch, second game', scenario, { 'abort: the same step over and over, in two games' })
  assert(again.store['act1.abort'] == 'the same step over and over, in two games: farm -> decide (a loop)',
    'repeat: given up in the second game')
end

do -- death: a new game, and the corpse before anything else in it
  local scenario = { area = COLD_PLAINS, frames = 120, store = field(),
    script = function(W)
      if W.frame == 10 then W.me.alive, W.me.mode = false, 17 end
      if W.frame == 100 then W.me.alive, W.me.mode = true, 1; W.me.area, W.me.in_town = TOWN, true; W:place() end
    end }
  local _, new = differential('death', scenario,
    { 'farm -> dead (died)', 'act.key 27', 'dead -> save_exit (died: a new game, and her corpse first)' })
  assert(new.store['act1.Diff.corpse_area'] == COLD_PLAINS and new.store['act1.Diff.deaths'] == 1, 'death: the corpse is remembered')
  local _, after = differential('death, next game', { area = TOWN, frames = 80, store = new.store },
    { 'decide -> corpse', 'corpse -> save_exit (her corpse is not where she came in; another game)' })
  local i = first(after.transitions, 'decide -> ')
  assert(after.transitions[i]:find('decide -> corpse', 1, true), 'death: the corpse is the first work of the next game')
end

------------------------------------------------------------------------------
-- The opening, the Den, a change of gear and the hire (the third slice: the whole run to
-- level 12). Each through both drivers, frame by frame.
------------------------------------------------------------------------------
local BLOOD_MOOR, DEN = PW.BLOOD_MOOR, PW.DEN
do -- a fresh character's first steps: the count is set and acknowledged before the first step out
  local _, new = differential('opening', { area = TOWN, level = 1, den = 'open', frames = 120,
    waypoints = { [TOWN] = true }, store = { ['act1.build'] = 'level12' } },
    { 'act.players 8', 'trip.to 2', 'decide -> travel (Blood Moor, to leave a portal by the Den)',
      'decide -> den_marker (a town portal by the Den as the way back)', 'act.use_item 300',
      'den_marker -> decide (the portal by the Den stands)' })
  local players, out, step
  for i, line in ipairs(new.requests) do
    if not players and line:find('act.players 8', 1, true) then players = i end
    if not out and line:find('trip.to 2', 1, true) then out = i end
    if not step and line:find('act.move', 1, true) then step = i end
  end
  assert(players and out and step and players < out and out < step,
    'opening: the count is acknowledged before the trip is planned and before the first step')
end

do -- the Den cleared, and the credit read from the quest record
  local zombies = {}
  local _, new = differential('Den clear', { area = DEN, level = 2, den = 'open', frames = 120,
    store = { ['act1.build'] = 'level12', ['act1.Diff.waypoints_read'] = true },
    script = function(W)
      if W.frame == 4 then
        W.hostiles = {}
        for k = 1, 3 do
          W.hostiles[k] = { id = 60 + k, class_id = 5, name = 'Zombie', alive = true, area = DEN, x = 503 + k, y = 501,
            life_percent = 100 }
        end
      end
      if W.kills >= 3 and not W.quests[1].completed then W.quests[1].completed = true end
    end },
    { 'act.cast_at right #61', 'act.cast_at right #63',
      'clear -> save_exit (Den of Evil cleared; a new game starts in town with the Cold Plains waypoint)', 'act.leave_game' })
  local _, cleared = first(new.transitions, 'clear -> save_exit')
  assert(cleared, 'Den: the credit ends the clear')
end

do -- a change of gear in town: lift, equip, the old one into the pack
  local items = {
    { id = 400, code = 'sst', name = 'Short Staff', location = 'container', page = 0, grid_x = 3, grid_y = 0,
      quality = 4, class_id = 63, identified = true, width = 1, height = 3 },
    { id = 401, code = 'wnd', name = 'Wand', location = 'equipped', body_location = 4, quality = 2, class_id = 10,
      identified = true, width = 1, height = 2 },
  }
  local _, new = differential('gear change', { area = TOWN, level = 6, frames = 60, items = items,
    store = { ['act1.build'] = 'level12', ['act1.Diff.waypoints_read'] = true },
    setup = function(W)
      W.plan = function(w)
        local staff = w.items[2]
        if staff.location ~= 'container' then return nil end
        return { item = staff, slot = 4, gain = 'damage', was = 10, becomes = 14, removes = { w.items[3] } }
      end
    end },
    { 'decide -> gear (Short Staff (quality 4) into slot 4, damage 10.0 -> 14.0, taking off Wand)',
      'act.pick_item 400', 'act.equip 4', 'act.place_item 401 inventory 0,0', 'gear -> decide (wearing Short Staff)' })
  assert(new.items[2].location == 'equipped' and new.items[3].location == 'container', 'gear: the staff is worn')
end

do -- the hire at level 8: Kashya's offers, a Rogue who shoots cold, and a new game
  local _, new = differential('hire', { area = TOWN, level = 8, gold = 5000, frames = 40,
    npcs = { Kashya = { id = 210, name = 'Kashya', x = 106, y = 100 } },
    offers = { { index = 0, name = 'Fire Rogue', level = 6, life = 120, cost = 250, skills = { 7 } },
      { index = 1, name = 'Cold Rogue', level = 5, life = 110, cost = 240, skills = { 11 } } },
    store = { ['act1.build'] = 'level12', ['act1.Diff.waypoints_read'] = true } },
    { 'decide -> hire (a Rogue of Kashya, one who shoots cold)', 'town.hire 1',
      'hire -> save_exit (hired a Rogue; new game to reset the hire list)', 'act.leave_game' })
  assert(new.merc and new.merc.skills[1] == 11, 'hire: the Rogue who shoots cold')
end

------------------------------------------------------------------------------
-- The stop rule (ADAPTER.md section 0, pilot/scope.lua): standing on Andariel's level, the
-- incumbent goes for her and the pilot stops there. The streams are the same until that
-- transition; the pilot's next request is the save and exit.
------------------------------------------------------------------------------
do
  local scenario = { area = 37, level = 12, frames = 30, store = { ['act1.build'] = 'level12', ['act1.Diff.waypoints_read'] = true } }
  local old = PW.run('scripts/game/act1.lua', scenario)
  local new = PW.run('scripts/game/pilot.lua', scenario)
  local i_old = first(old.transitions, 'decide -> andariel')
  local i_new, stop = first(new.transitions, 'decide -> save_exit (out of scope: andariel')
  assert(i_old and i_new and i_old == i_new, 'stop: the incumbent goes for Andariel where the pilot stops, at the same transition')
  for i = 1, i_old - 1 do assert(old.transitions[i] == new.transitions[i], 'stop: the same transitions before it') end
  local cut = frame_of(stop)
  local before_old, before_new, after_new = {}, {}, {}
  for _, line in ipairs(old.requests) do if frame_of(line) < cut then before_old[#before_old + 1] = line end end
  for _, line in ipairs(new.requests) do
    if frame_of(line) < cut then before_new[#before_new + 1] = line else after_new[#after_new + 1] = line end
  end
  PW.compare('stop rule', before_old, before_new, 'requests before the stop')
  assert(#after_new == 1 and after_new[1]:find('act.leave_game', 1, true), 'stop: nothing after the stop but the save and exit')
  assert(new.store['pilot.out_of_scope'] == 'andariel' and new.store['pilot.out_of_scope.state'] == 'decide'
    and new.store['pilot.out_of_scope.level'] == 12, 'stop: the typed result is published')
  assert(old.store['pilot.out_of_scope'] == nil, 'stop: the incumbent knows nothing of it')
end

print('pilot differential checks passed')
