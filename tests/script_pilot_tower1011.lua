-- The Tower at levels 10 and 11 (scripts/pilot/tower1011.lua; pilot arm `tower1011`, scripts/pilot/arms.lua).
--
-- 1. The module on its own, over a fake act: through level 9 and from 12 the incumbent's tables
--    (the same objects); at 10 and 11 only the cellars she can reach, by a known waypoint, a walk to
--    acquire one, or a walk (then with no waypoint), with the route tables the incumbent's own
--    objects; the monster-level and chicken gates; the incumbent's list when nothing is admitted;
--    spent cellars left to the scoring, so that a game whose cellars are spent has no objective
--    and its farm goes back to decide (the renewal); a cached objective dropped when its area or
--    approach is no longer the assignment's; one attempt a game and level, arrival and a change of
--    level clearing the streak, two misses latching the incumbent's list for that level.
-- 2. The pilot with and without the field in the fake client: below the band the streams are the
--    same; at level 10 the arm scores the cellars and the farm heads for one.
-- 3. Two planted faults, each caught: the route tables filtered to the cellars (identity lost),
--    and spent cellars treated as unreachable (the renewal lost).
--
-- Run in a Lua state of its own (tests/script_host.cpp); paths are relative to the repository root.
local PW = dofile('tests/pilot_world.lua')
package.path = 'scripts/?.lua;' .. package.path
local real_print = PW.real_print or print

local SOURCE = 'scripts/pilot/tower1011.lua'
local function read(path)
  local f = assert(io.open(path, 'rb'))
  local text = f:read('*a')
  f:close()
  return text
end
local function module_from(swap)
  local text = read(SOURCE)
  if swap then
    local at = text:find(swap[1], 1, true)
    assert(at and not text:find(swap[1], at + 1, true), 'planted fault: the text to replace is in the module once')
    text = text:sub(1, at - 1) .. swap[2] .. text:sub(at + #swap[1])
  end
  return assert(loadstring(text, '=' .. SOURCE))()
end
local function find(lines, pattern)
  local n = 0
  for _, line in ipairs(lines) do if line:find(pattern, 1, true) then n = n + 1 end end
  return n
end

------------------------------------------------------------------------------
-- 1. The module on its own.
------------------------------------------------------------------------------
-- The act: town 1, Cold Plains 3 (a waypoint), Black Marsh 6 (the cellars' waypoint), the
-- Forgotten Tower 20, its cellars 21-25, and two other farms (4, 34).
local EVERY = { 3, 4, 6, 20, 21, 22, 23, 24, 25, 34 }
local function world()
  local S = { game = 1, log = {}, kv = {}, known = { [1] = true, [3] = true, [6] = true }, refused = {}, left = nil,
    mlvl = {}, me = { name = 'T', level = 10, area = 6, in_town = false }, data = {}, nowp = {} }
  -- From each place, hops to every level (a line: 1-3-6-20-21-...-25, with 4 and 34 off 3).
  local line = { 1, 3, 6, 20, 21, 22, 23, 24, 25 }
  local function hops(from)
    local at
    for i, level in ipairs(line) do if level == from then at = i end end
    local out = {}
    if at then
      for i, level in ipairs(line) do out[level] = math.abs(i - at) end
      out[4], out[34] = (out[3] or 0) + 1, (out[3] or 0) + 2
    elseif from == 4 or from == 34 then
      for i, level in ipairs(line) do out[level] = (from == 4 and 1 or 2) + math.abs(i - 2) end
      out[from] = 0
    end
    return out
  end
  S.hops = hops
  -- The incumbent's all_farms: fresh tables every call, recorded so identity can be checked.
  S.all_farms = function(evaluation)
    local via, onward = {}, {}
    for _, level in ipairs(EVERY) do
      if level >= 20 then via[level], onward[level] = 6, hops(6)[level] else via[level], onward[level] = 3, hops(3)[level] end
    end
    local every = {}
    for i, level in ipairs(EVERY) do every[i] = level end
    S.returned = { every = every, via = via, onward = onward, from = { [3] = hops(3), [6] = hops(6) } }
    return every, via, onward, S.returned.from
  end
  return S
end
local function make(tower, S, extra)
  local deps = {
    all_farms = S.all_farms, me = function() return S.me end, game_id = function() return S.game end,
    levels = { 10, 11 }, level_name = function(area)
      if area >= 21 and area <= 25 then return 'Tower Cellar Level ' .. (area - 20) end
      return 'area' .. area
    end,
    new_evaluation = function() return { level_info = function() return { monster_level = 1 } end } end,
    hops_from = function(from) return S.hops(from) end,
    prior = function(level) return 1, { monster_level = S.mlvl[level] or 8 } end,
    enter_gap = 1, known = function() return S.known end, refused = function(level) return S.refused[level] end,
    farm_left = function() return S.left end, follows = function() return true end, town = 1,
    data = function() return S.data end, no_wp = function(level) return S.nowp[level] end,
    -- PROGRESS.farm_waypoint (pilot/objective.lua), as written there.
    farm_waypoint = function(in_town, foot_hops, via, onward_hops)
      local by_waypoint = via and 1 + (onward_hops or math.huge) or math.huge
      if not in_town and foot_hops ~= nil and foot_hops <= by_waypoint then return nil end
      return via
    end,
    store = { get = function(k) return S.kv[k] end, set = function(k, v) S.kv[k] = v end },
    log = function(line) S.log[#S.log + 1] = line end,
    spent = function() return S.m and S.m.data.spent or {} end, -- (read only by the planted fault)
  }
  for k, v in pairs(extra or {}) do deps[k] = v end
  local t
  -- The incumbent's objective, at the grain the arm touches: the cached goal while its level holds
  -- and its area is unspent; otherwise the first unspent candidate of all_farms, with its waypoint.
  deps.objective = function(m, me, evaluation)
    local goal = m.data.objective
    if goal and goal.level == me.level and not m.data.spent[goal.area] then return goal end
    local every, via = t.all_farms(evaluation or deps.new_evaluation())
    for _, level in ipairs(every) do
      if not m.data.spent[level] then
        goal = { area = level, via = via[level], level = me.level }
        m.data.objective = goal
        return goal
      end
    end
    m.data.objective = nil
    return nil
  end
  t = tower.new(deps)
  return t, deps
end
local function machine() return { data = { spent = {} } } end
local function same(a, b) for i = 1, math.max(#a, #b) do if a[i] ~= b[i] then return false end end return true end

local function unit_checks(tower)
  -- Below and above the band: the incumbent's own objects, untouched.
  local S = world()
  local t = make(tower, S)
  for _, level in ipairs({ 9, 12 }) do
    S.me.level = level
    local every, via, onward, from = t.all_farms(nil)
    assert(every == S.returned.every and via == S.returned.via and onward == S.returned.onward and from == S.returned.from,
      'level ' .. level .. ': the incumbent\'s tables')
    assert(#every == #EVERY, 'level ' .. level .. ': every area of the list')
  end
  assert(#S.log == 0, 'nothing is said outside the band')

  -- At 10, in the field by the Black Marsh waypoint: the five cellars, in order, by a ride.
  S.me.level = 10
  local every, via, onward, from = t.all_farms(nil)
  assert(same(every, { 21, 22, 23, 24, 25 }), 'level 10: the cellars only: ' .. table.concat(every, ','))
  assert(via == S.returned.via and onward == S.returned.onward and from == S.returned.from,
    'the route tables are the incumbent\'s own objects')
  assert(via[21] == 6 and via[3] == 3 and onward[22] == S.hops(6)[22], 'and their entries are the incumbent\'s')
  assert(find(S.log, 'tower1011: level 10 offers 21:ride 22:ride 23:ride 24:ride 25:ride (incumbent 10 areas)') == 1)
  S.me.level = 11
  assert(same((t.all_farms(nil)), { 21, 22, 23, 24, 25 }), 'level 11 as well')

  -- The chicken gate: the cellar of a chicken at this level is not offered; the others are.
  S.me.level, S.left = 10, '22:10'
  assert(same((t.all_farms(nil)), { 21, 23, 24, 25 }), 'farm_left on 22 at level 10')
  S.left = '22:9'
  assert(same((t.all_farms(nil)), { 21, 22, 23, 24, 25 }), 'a chicken at another level does not count')
  S.left = nil

  -- The monster-level gate (level + max(2, enter_gap)): too high everywhere is the incumbent's list.
  for level = 21, 25 do S.mlvl[level] = 13 end
  every = t.all_farms(nil)
  assert(every == S.returned.every, 'no cellar admitted: the incumbent\'s list')
  assert(find(S.log, "tower1011: fallback to the incumbent's list at level 10: 21:monster level") == 1)
  S.mlvl[24] = 12
  assert(same((t.all_farms(nil)), { 24 }), 'level + 2 is admitted')
  S.mlvl = {}

  -- A waypoint she lacks, not refused: walked to and acquired (the incumbent's waypoint kept).
  S.known = { [1] = true, [3] = true }
  every, via = t.all_farms(nil)
  assert(same(every, { 21, 22, 23, 24, 25 }) and via[21] == 6, 'acquire from the field')
  assert(find(S.log, '21:acquire') >= 1)
  S.me.in_town, S.me.area = true, 1
  every, via = t.all_farms(nil)
  assert(same(every, { 21, 22, 23, 24, 25 }) and via[23] == 6, 'acquire from town')
  -- Refused this game: from the field a walk, with the waypoint cleared and the walk as the hops on.
  S.refused[6] = true
  every, via, onward = t.all_farms(nil)
  assert(every == S.returned.every, 'refused, in town: no foot route counts from town, so the incumbent\'s list')
  assert(find(S.log, '21:waypoint refused') >= 1)
  S.me.in_town, S.me.area = false, 3
  every, via, onward = t.all_farms(nil)
  assert(same(every, { 21, 22, 23, 24, 25 }) and via == S.returned.via and via[21] == nil and onward[21] == S.hops(3)[21],
    'refused, in the field: the walk, no ride anchor, foot hops')
  assert(via[3] == 3 and via[4] == 3, 'other areas keep their waypoints')
  assert(find(S.log, '21:foot') >= 1)
  S.refused, S.known, S.me.area = {}, { [1] = true, [3] = true, [6] = true }, 6

  -- Spent cellars are left to the scoring: all spent, the list is still the Tower's, the
  -- objective is gone, and the farm goes back to decide (from where the game is left).
  local m = machine()
  S.m = m
  for level = 21, 25 do m.data.spent[level] = true end
  every = t.all_farms(nil)
  assert(same(every, { 21, 22, 23, 24, 25 }), 'spent cellars are still offered')
  assert(t.objective(m, S.me) == nil, 'no unspent cellar: no objective')
  local ticked = 0
  local state = t.wrap_farm({ enter = function() end, tick = function() ticked = ticked + 1 end })
  m.data.farm_area = 25
  local to, why = state.tick(m)
  assert(to == 'decide' and ticked == 0, 'the farm whose objective is gone goes back to decide: ' .. tostring(why))
  assert(find(S.log, 'tower1011: the farm in Tower Cellar Level 5 lost its objective at level 10; back to decide') == 1)
  m.data.spent[23] = nil
  to = state.tick(m)
  assert(to == nil and ticked == 1, 'with a cellar left, the incumbent farm goes on')

  -- The cached objective, checked against the assignment when its inputs change.
  m = machine()
  S.m = m
  local goal = t.objective(m, S.me)
  assert(goal.area == 21 and goal.via == 6, 'the objective: the first cellar, by its waypoint')
  assert(t.objective(m, S.me) == goal, 'kept while nothing changes')
  S.refused[6], S.known[6] = true, nil
  local again = t.objective(m, S.me)
  assert(again ~= goal and again.area == 21 and again.via == nil, 'the waypoint refused: the walk, and a new objective')
  assert(find(S.log, 'tower1011: cached objective 21 (via 6) dropped at level 10: the approach is now nil') == 1)
  -- The farm committed to the ride goes back to decide.
  m.data.farm_area, m.data.farm_via = 21, { [21] = 6 }
  to = state.tick(m)
  assert(to == 'decide', 'a farm riding from a waypoint the objective no longer uses goes back to decide')
  assert(find(S.log, 'tower1011: the farm in Tower Cellar Level 1 goes by 6, the objective by nil (from here nil); back to decide') == 1)
  S.refused, S.known = {}, { [1] = true, [3] = true, [6] = true }
  -- A goal outside the assignment (made at level 9 and somehow kept) is dropped too.
  m = machine()
  m.data.objective = { area = 4, via = 3, level = 10 }
  goal = t.objective(m, S.me)
  assert(goal.area == 21, 'an area no longer offered is dropped and the assignment asked')
  assert(find(S.log, 'dropped at level 10: no longer offered') == 1)

  -- Attempts: begun at the farm's commitment, one a game and level.
  S.kv = {}
  local function commit(area)
    local mm = machine()
    S.m = mm
    t.objective(mm, S.me)
    mm.data.farm_area = area
    state.enter(mm)
    return mm
  end
  S.game, S.me.area = 11, 1
  commit(23)
  commit(23)
  assert(find(S.log, 'tower1011: attempt at level 10 in game 11 toward Tower Cellar Level 3') == 1, 'one attempt a game and level')
  S.game = 12 -- a new game, no cellar reached in the last: a miss
  t.all_farms(nil)
  assert(find(S.log, 'tower1011: attempt at level 10 in game 11 missed the cellars; 1 in a row') == 1)
  commit(23)
  S.me.area = 21 -- arrival in any cellar, on any playable frame: the streak is cleared
  t.frame(S.me)
  assert(find(S.log, 'tower1011: game 12 at level 10 reached Tower Cellar Level 1') == 1)
  S.game, S.me.area = 13, 1
  t.all_farms(nil)
  assert(find(S.log, 'missed the cellars') == 1, 'an attempt that arrived is no miss')
  commit(23)
  S.game = 14
  t.all_farms(nil)
  assert(find(S.log, 'tower1011: attempt at level 10 in game 13 missed the cellars; 1 in a row') == 1, 'the count started again')
  commit(23)
  S.game = 15
  every = t.all_farms(nil)
  assert(find(S.log, 'tower1011: attempt at level 10 in game 14 missed the cellars; 2 in a row') == 1)
  assert(find(S.log, "tower1011: level 10 latched to the incumbent's list after 2 attempts without a cellar") == 1)
  assert(every == S.returned.every, 'latched: the incumbent\'s list at level 10')
  assert(find(S.log, "fallback to the incumbent's list at level 10: two attempts without a cellar") == 1)
  -- Another level is the Tower again; a change of level in a game clears its attempt.
  S.me.level = 11
  assert(same((t.all_farms(nil)), { 21, 22, 23, 24, 25 }), 'level 11: not latched')
  commit(22)
  S.me.level = 12
  t.all_farms(nil) -- (outside the band: nothing settled)
  S.me.level = 11
  S.game = 16
  t.all_farms(nil)
  assert(find(S.log, 'tower1011: attempt at level 11 in game 15 missed the cellars; 1 in a row') == 1,
    'game 15 at level 11 missed, a streak of its own')
  S.game = 17 -- an attempt at another level than hers when it is settled: cleared, not missed
  S.kv['pilot.tower1011.T.attempt'] = '16:10:0'
  t.all_farms(nil)
  assert(find(S.log, 'tower1011: attempt at level 10 in game 16 cleared by the level change to 11') == 1)

  -- A waypoint she lacks whose click was refused, or that was not found (this game or for the
  -- session), is no anchor to acquire: a walk from the field, nothing from town.
  S.kv = {}
  S.me.level, S.me.area, S.me.in_town, S.known = 10, 3, false, { [1] = true, [3] = true }
  for _, case in ipairs({ { 'click', function() S.data.wp_refused = 6 end, 'waypoint refused' },
      { 'this game', function() S.data.no_wp = 6 end, 'waypoint not found' },
      { 'the session', function() S.nowp[6] = true end, 'waypoint not found' } }) do
    S.data, S.nowp = {}, {}
    case[2]()
    every, via, onward = t.all_farms(nil)
    assert(same(every, { 21, 22, 23, 24, 25 }) and via[21] == nil and onward[21] == S.hops(3)[21],
      'unknown anchor refused (' .. case[1] .. '): the walk, no ride anchor')
    S.me.area, S.me.in_town = 1, true
    every = t.all_farms(nil)
    assert(every == S.returned.every and find(S.log, '21:' .. case[3]) >= 1,
      'unknown anchor refused (' .. case[1] .. '), in town: the incumbent list')
    S.me.area, S.me.in_town = 3, false
  end
  -- ... and a cached objective that would acquire it is dropped when that becomes known.
  S.data, S.nowp = {}, {}
  m = machine()
  S.m = m
  goal = t.objective(m, S.me)
  assert(goal.area == 21 and goal.via == 6, 'acquire: the objective keeps the waypoint')
  S.data.no_wp = 6
  again = t.objective(m, S.me)
  assert(again ~= goal and again.via == nil, 'the anchor found missing this game: the cache is dropped, the walk taken')
  S.data = {}

  -- Walk against ride: a walk the executor would take from here stays valid; a walk from town
  -- where the objective rides does not.
  S.known = { [1] = true, [3] = true, [6] = true }
  local walking = t.wrap_farm({ enter = function() end, tick = function() return 'farmed' end })
  m = machine()
  S.m, S.me.area, S.me.in_town = m, 6, false
  goal = t.objective(m, S.me)
  m.data.farm_area, m.data.farm_via = goal.area, nil -- committed to the walk (foot 2 <= ride 1 + 2)
  assert(goal.via == 6 and walking.tick(m) == 'farmed', 'walking from the Black Marsh, the objective riding: valid')
  local town = t.wrap_farm({ enter = function() end, tick = function() return 'farmed' end })
  S.me.area, S.me.in_town = 1, true
  assert(town.tick(m) == 'decide', 'in town on foot where the objective rides from its waypoint: back to decide')
  assert(find(S.log, 'goes by nil, the objective by 6 (from here 6); back to decide') == 1)
  S.me.area, S.me.in_town = 6, false

  -- Arrival while the farm is preempted (another state, transit): seen on the playable frame.
  S.kv, S.game = {}, 30
  commit(24)
  S.me.area = 22 -- (never a farm tick: a portal, say)
  t.frame(S.me)
  assert(find(S.log, 'tower1011: game 30 at level 10 reached Tower Cellar Level 2') == 1, 'preempted arrival is seen')
  S.game, S.me.area = 31, 1
  t.all_farms(nil)
  assert(find(S.log, 'in game 30 missed') == 0, 'and is no miss')

  -- Outside the band every wrapper passes straight through.
  S.me.level = 9
  local n = #S.log
  m = machine()
  m.data.farm_area = 3
  local through = t.wrap_farm({ enter = function() return 'e' end, tick = function() return 'kept', 'tick' end })
  assert(through.enter(m) == 'e' and select(2, through.tick(m)) == 'tick', 'level 9: the incumbent farm')
  assert(t.objective(m, S.me).area == 3 and #S.log == n, 'level 9: the incumbent objective, nothing said')

  -- A list that is not the Tower's switches the arm off.
  local T2 = world()
  local off = make(tower, T2, { level_name = function(area) return 'area' .. area end })
  T2.me.level = 10
  assert((off.all_farms(nil)) == T2.returned.every and find(T2.log, 'tower1011: OFF: area 21 is area21') == 1,
    'names that are not the Tower\'s: off, and said')
end

------------------------------------------------------------------------------
-- 2. The pilot with and without the field.
------------------------------------------------------------------------------
-- The fake client's levelling, extended to the Tower: hops along a line through the Black Marsh
-- (6), the Forgotten Tower (20) and the cellars; the Cold Plains (3) and town are waypoints; the
-- planner takes the first candidate it can reach and has not spent.
local function tower_world(W)
  local line = { 1, 2, 3, 6, 20, 21, 22, 23, 24, 25 }
  local function hops(from)
    local at
    for i, level in ipairs(line) do if level == from then at = i end end
    local out = {}
    if at then for i, level in ipairs(line) do out[level] = math.abs(i - at) end end
    return out
  end
  game.level_name = function(id)
    if id >= 21 and id <= 25 then return 'Tower Cellar Level ' .. (id - 20) end
    return 'area' .. tostring(id)
  end
  local info = game.level_info
  game.level_info = function(id)
    if id >= 21 and id <= 25 then return { monster_level = 9, name = 'cellar' } end
    if id == 6 or id == 20 then return { monster_level = 6, name = 'area' .. id } end
    if id > 3 and id ~= 8 and id <= 39 then return nil end
    return info(id)
  end
  local L = package.loaded['lib.leveling']
  L.hops_from = function(from) return hops(from) end
  L.prior = function(level)
    local i = game.level_info(level)
    if i then return 1, i end
  end
  L.choose = function(_, _, options)
    for _, level in ipairs(options.candidates or {}) do
      if not (options.spent and options.spent[level]) and options.hops and options.hops[level] then
        return level, game.level_name(level) .. ' (diff)', '', 1
      end
    end
  end
end
local function at_level(build, level)
  return { area = PW.TOWN, level = level, den = 'done', frames = 24, gold = 2000, store = { ['act1.build'] = build },
    setup = tower_world }
end

local function world_checks()
  -- Level 9: the arm plays the incumbent's game.
  local base = PW.run('scripts/game/pilot.lua', at_level('level12', 9))
  local arm = PW.run('scripts/game/pilot.lua', at_level('level12+tower1011', 9))
  assert(find(arm.log, 'pilot: arm tower1011') == 1 and find(base.log, 'pilot: arm') == 0)
  PW.compare('tower1011 at level 9', base.requests, arm.requests, 'requests')
  PW.compare('tower1011 at level 9', base.transitions, arm.transitions, 'transitions')
  for _, line in ipairs(arm.log) do assert(line:sub(1, 10) ~= 'tower1011:', 'level 9: nothing of the arm is said: ' .. line) end
  -- Level 10: the baseline farms the first area it can reach; the arm a cellar.
  base = PW.run('scripts/game/pilot.lua', at_level('level12', 10))
  arm = PW.run('scripts/game/pilot.lua', at_level('level12+tower1011', 10))
  assert(find(base.log, 'area2 (diff)') >= 1, 'baseline at 10: the first area it can reach')
  assert(find(arm.log, 'tower1011: level 10 offers 21:ride') >= 1, 'arm at 10: the cellars are offered')
  assert(find(arm.log, 'Tower Cellar Level 1 (diff)') >= 1, 'arm at 10: the objective is a cellar')
  assert(find(arm.log, 'tower1011: attempt at level 10') == 1, 'arm at 10: the farm commits, one attempt')
end

------------------------------------------------------------------------------
-- 3. Planted faults.
------------------------------------------------------------------------------
local FAULTS = {
  { name = 'the route tables filtered to the cellars',
    swap = { 'return offered, via, onward, from',
      'local only = {}; for _, level in ipairs(offered) do only[level] = via[level] end; return offered, only, onward, from' } },
  { name = 'spent cellars treated as unreachable',
    swap = { 'if cellar[level] then', 'if cellar[level] and not (deps.spent and deps.spent()[level]) then' } },
}

unit_checks(module_from(nil))
world_checks()
for _, fault in ipairs(FAULTS) do
  local ok, err = pcall(unit_checks, module_from(fault.swap))
  print = real_print
  assert(not ok, 'planted fault not caught: ' .. fault.name)
  real_print(string.format('tower1011: planted fault caught (%s): %s', fault.name, tostring(err):gsub('\n.*', '')))
end

print('pilot tower1011 checks passed')
