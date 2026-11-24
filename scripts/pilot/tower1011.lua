-- The Tower at levels 10 and 11 (build field `tower_levels`, variant `tower1011` in lib/builds;
-- arm C1 of plan 4's first screen: work/yarb/council/p4-contracts.md Part 2 as replaced by
-- p4-contracts-sol.md section 2). Through level 9 and from 12 the incumbent plays as it does. At
-- the levels of the band, the areas the objective scores are the Forgotten Tower's cellars that she
-- can legally reach, and the incumbent's scoring chooses among them. With none admitted, or once
-- two attempts at one level have missed the cellars, the incumbent's own list is used again.
--
-- Swapped in by reference when the pilot is made (game/pilot.lua), each wrapper calling the
-- ported function it stands in for, unchanged:
--
--   local tower = require('pilot.tower1011').new(deps)
--   P.all_farms, P.objective = tower.all_farms, tower.objective
--   tower.wrap_farm(P.bot.states.farm)
--
-- The rule (p4-contracts-sol.md section 2):
--   offered   the cellars of the incumbent's list (pilot/objective.lua all_farms) that pass the
--             monster-level gate (lib/leveling.lua's SAFE_ABOVE, or the build's enter_gap) and the
--             chicken gate (flag `farm_left`, pilot/supervisor.lua), have a prior to score, and
--             can be reached: a ride from a known waypoint, a walk to acquire their waypoint while
--             it is not refused this game, or (out of town) a walk from where she stands. A cellar
--             reached by the walk alone has its waypoint cleared and its onward hops set to the
--             walk, so that nothing plans a ride to it. The route tables are the incumbent's own
--             objects; spent areas are left to the scoring (lib/leveling.rank), so a game whose
--             cellars are all spent has no objective and the incumbent leaves it: the renewal.
--   cache     a cached objective whose area is no longer offered, or whose approach (its
--             waypoint) is no longer the offered one, is dropped before the incumbent is asked.
--   farm      a farm whose objective is gone, or whose committed waypoint is no longer the
--             objective's, goes back to decide.
--   attempts  one a game and level, begun when the farm commits to a cellar (its `enter`).
--             Arrival is any frame of the farm in a cellar. A game that ends at the attempt's
--             level without arrival is a miss; arrival or another level clears the streak; two
--             misses in a row at one level latch the incumbent's list for that level. Kept in the
--             store (the Lua state dies with each game).
--
-- Plain Lua over explicit inputs (scripts/pilot/DESIGN.md section 10). `deps`:
--   all_farms(evaluation)    the ported all_farms
--   objective(m, me, evaluation, entering_farm)   the ported objective
--   me()                     game.me()
--   game_id()                charon.game_id()
--   levels                   the build field: { first, last } character levels of the band
--   cellars                  the frozen list of area ids (Tower Cellar Levels 1 to 5)
--   level_name(area)         game.level_name
--   new_evaluation()         leveling.new_evaluation
--   hops_from(from, evaluation)   leveling.hops_from
--   prior(level, player_level, evaluation)   leveling.prior with the build
--   enter_gap                the build's enter_gap (or 0)
--   known()                  known_waypoints() (pilot/requests.lua: refused ones are left out)
--   refused(level)           wp_refused[level] (pilot/requests.lua, this game)
--   farm_left()              flag('farm_left')
--   follows()                build.follow_pay and quest_done(QUEST_DEN) (the farm's own test)
--   town                     the town's area id (TOWN)
--   store                    the process store (get, set)
--   log(line)
local tower = {}

tower.CELLARS = { 21, 22, 23, 24, 25 } -- Tower Cellar Levels 1-5 (rules.lua COUNTESS_CELLAR = 25)
tower.NAMES = 'Tower Cellar Level ' -- level_name of each, numbered 1 to 5 (checked at construction)
tower.SAFE_ABOVE = 2 -- lib/leveling.lua SAFE_ABOVE: what rank admits above her level
tower.MISSES = 2     -- consecutive missed attempts at one level that latch the incumbent's list

function tower.new(deps)
  local lo, hi = deps.levels[1], deps.levels[1]
  for _, level in ipairs(deps.levels) do
    lo, hi = math.min(lo, level), math.max(hi, level)
  end
  -- The frozen list, checked against the game's own names: a list that is not the Tower's
  -- switches the arm off (every function then answers as the incumbent does), and says so.
  local cellar, off = {}, false
  for i, area in ipairs(deps.cellars or tower.CELLARS) do
    local name = deps.level_name(area)
    if name ~= tower.NAMES .. i then
      off = true
      deps.log(string.format('tower1011: OFF: area %d is %s, not %s%d', area, tostring(name), tower.NAMES, i))
    end
    cellar[area] = true
  end
  local store, log = deps.store, deps.log
  local counts = { offered = 0, fallbacks = 0, dropped = 0, attempts = 0, arrivals = 0, misses = 0, latched = 0, returns = 0 }
  -- The last assignment made, for the farm's checks within the same game and level.
  local last = {}
  local said, checked_sig, checked_goal

  local function band(me) return not off and me ~= nil and me.level >= lo and me.level <= hi end
  local function key(me, name) return 'pilot.tower1011.' .. tostring(me.name) .. '.' .. name end
  local function latched(me) return store.get(key(me, 'latched.' .. me.level)) == true end

  -- Close an attempt from another game or level (see the header).
  local function settle(me)
    local open = store.get(key(me, 'attempt'))
    if not open then return end
    local game, level, arrived = open:match('^(%-?%d+):(%d+):(%d)$')
    game, level = tonumber(game), tonumber(level)
    if game == deps.game_id() and level == me.level then return end
    store.set(key(me, 'attempt'), nil)
    if arrived == '1' then return end
    if level ~= me.level then
      store.set(key(me, 'streak'), nil)
      log(string.format('tower1011: attempt at level %d in game %d cleared by the level change to %d', level, game, me.level))
      return
    end
    local streak = store.get(key(me, 'streak'))
    local at, n = (streak or ''):match('^(%d+):(%d+)$')
    n = tonumber(at) == level and tonumber(n) + 1 or 1
    store.set(key(me, 'streak'), level .. ':' .. n)
    counts.misses = counts.misses + 1
    log(string.format('tower1011: attempt at level %d in game %d missed the cellars; %d in a row', level, game, n))
    if n >= tower.MISSES then
      store.set(key(me, 'latched.' .. level), true)
      counts.latched = counts.latched + 1
      log(string.format("tower1011: level %d latched to the incumbent's list after %d attempts without a cellar", level, n))
    end
  end

  -- The cellars offered from the incumbent's tables, with how each is reached; the tables are
  -- changed only when the offer is taken (`apply`).
  local function assign(me, evaluation, every, via, onward)
    local known = deps.known()
    local afoot = not me.in_town and deps.hops_from(me.area, evaluation) or nil
    local from_town = me.in_town and deps.hops_from(deps.town, evaluation) or nil
    local left = deps.farm_left()
    local offered, modes, refused = {}, {}, {}
    for _, level in ipairs(every) do
      if cellar[level] then
        local prior, area = deps.prior(level, me.level, evaluation)
        local wp = via[level]
        local mode, why
        if not prior or not area or (area.monster_level or math.huge) > me.level + math.max(tower.SAFE_ABOVE, deps.enter_gap or 0) then
          why = 'monster level'
        elseif left == level .. ':' .. me.level then
          why = 'chicken'
        elseif wp and known[wp] and onward[level] then
          mode = 'ride'
        elseif wp and onward[level] and not deps.refused(wp)
          and ((afoot and afoot[wp]) or (from_town and from_town[wp])) then
          mode = 'acquire'
        elseif afoot and afoot[level] then
          mode = 'foot'
        else
          why = wp and deps.refused(wp) and 'waypoint refused' or 'no route'
        end
        if mode then
          offered[#offered + 1], modes[#modes + 1] = level, { level = level, mode = mode, foot = afoot and afoot[level] }
        else
          refused[#refused + 1] = level .. ':' .. why
        end
      end
    end
    return offered, modes, #refused > 0 and table.concat(refused, ' ') or nil
  end

  -- The candidate set (pilot/objective.lua all_farms), as the header says.
  local function all_farms(evaluation)
    local every, via, onward, from = deps.all_farms(evaluation)
    local me = deps.me()
    if not band(me) then return every, via, onward, from end
    settle(me)
    local game = deps.game_id()
    local cause
    if latched(me) then cause = 'two attempts without a cellar' end
    local offered, modes
    if not cause then
      offered, modes, cause = assign(me, evaluation, every, via, onward)
      if #offered > 0 then cause = nil else cause = cause or 'no cellar in the list' end
    end
    if cause then
      last = { game = game, level = me.level, tower = false }
      local line = string.format("tower1011: fallback to the incumbent's list at level %d: %s", me.level, cause)
      if said ~= line then
        said = line
        counts.fallbacks = counts.fallbacks + 1
        log(line)
      end
      return every, via, onward, from
    end
    local shown = {}
    for i, entry in ipairs(modes) do
      if entry.mode == 'foot' then via[entry.level], onward[entry.level] = nil, entry.foot end
      shown[i] = entry.level .. ':' .. entry.mode
    end
    last = { game = game, level = me.level, tower = true }
    local line = string.format('tower1011: level %d offers %s (incumbent %d areas)', me.level, table.concat(shown, ' '), #every)
    if said ~= line then
      said = line
      counts.offered = counts.offered + 1
      log(line)
    end
    return offered, via, onward, from
  end

  local function assigned(me)
    return last.tower and last.game == deps.game_id() and last.level == me.level
  end

  -- What the assignment's inputs are; the cached objective is checked again when they change.
  local function signature(me)
    local known, wps = deps.known(), {}
    for level in pairs(known) do wps[#wps + 1] = level end
    table.sort(wps)
    local refused = {}
    for _, level in ipairs(wps) do if deps.refused(level) then refused[#refused + 1] = level end end
    return table.concat({ deps.game_id(), me.level, me.area, tostring(me.in_town), tostring(deps.farm_left()),
      tostring(latched(me)), table.concat(wps, ','), table.concat(refused, ',') }, '|')
  end

  -- The objective (pilot/objective.lua objective), with its cache checked against the assignment.
  local function objective(m, me, evaluation, entering_farm)
    if band(me) then
      settle(me)
      local goal = m.data.objective
      if goal and goal.level == me.level and not goal.progress then
        local sig = signature(me)
        if sig ~= checked_sig or goal ~= checked_goal then
          checked_sig, checked_goal = sig, goal
          evaluation = evaluation or deps.new_evaluation()
          local every, via = all_farms(evaluation)
          local listed = false
          for _, level in ipairs(every) do if level == goal.area then listed = true; break end end
          if not listed or via[goal.area] ~= goal.via then
            counts.dropped = counts.dropped + 1
            log(string.format('tower1011: cached objective %s (via %s) dropped at level %d: %s', tostring(goal.area),
              tostring(goal.via), me.level, listed and ('the approach is now ' .. tostring(via[goal.area])) or 'no longer offered'))
            m.data.objective, checked_goal = nil, nil
          end
        end
      end
    end
    return deps.objective(m, me, evaluation, entering_farm)
  end

  -- Arrival, on a frame of the farm.
  local function observe(me)
    if not cellar[me.area] then return end
    local open = store.get(key(me, 'attempt'))
    if not open or open:sub(-1) == '1' then return end
    local game, level = open:match('^(%-?%d+):(%d+):')
    if tonumber(game) ~= deps.game_id() or tonumber(level) ~= me.level then return end
    store.set(key(me, 'attempt'), open:sub(1, -2) .. '1')
    store.set(key(me, 'streak'), nil)
    counts.arrivals = counts.arrivals + 1
    log(string.format('tower1011: game %s at level %d reached %s', game, me.level, deps.level_name(me.area)))
  end

  local function wrap_farm(state)
    local enter, tick = state.enter, state.tick
    state.enter = function(m, ...)
      local result = enter(m, ...)
      local me = deps.me()
      local area = m.data.farm_area
      if band(me) and assigned(me) and area and cellar[area] and not m.data.boss_supply_stage then
        local game = deps.game_id()
        settle(me)
        local open = store.get(key(me, 'attempt'))
        if not open then
          store.set(key(me, 'attempt'), game .. ':' .. me.level .. ':0')
          counts.attempts = counts.attempts + 1
          log(string.format('tower1011: attempt at level %d in game %d toward %s', me.level, game, deps.level_name(area)))
        end
        observe(me)
      end
      return result
    end
    state.tick = function(m, ...)
      local me = deps.me()
      if band(me) then
        settle(me)
        observe(me)
        local area = m.data.farm_area
        -- (Asked only while the Tower is the assignment, so that the incumbent's farm is not asked
        -- for its objective any earlier than it asks itself when the arm is not steering.)
        if area and not m.data.boss_supply_stage and deps.follows() and assigned(me) then
          local goal = objective(m, me)
          if assigned(me) then
            if not goal then
              counts.returns = counts.returns + 1
              log(string.format('tower1011: the farm in %s lost its objective at level %d; back to decide', deps.level_name(area), me.level))
              return 'decide', 'the Tower assignment has no objective here'
            end
            local committed = m.data.farm_via and m.data.farm_via[goal.area]
            if goal.area == area and committed and committed ~= goal.via then
              counts.returns = counts.returns + 1
              log(string.format('tower1011: the farm in %s rides from %s, the objective from %s; back to decide',
                deps.level_name(area), tostring(committed), tostring(goal.via)))
              return 'decide', 'the approach to ' .. deps.level_name(area) .. ' changed'
            end
          end
        end
      end
      return tick(m, ...)
    end
    return state
  end

  return { all_farms = all_farms, objective = objective, wrap_farm = wrap_farm, counts = counts,
    settle = settle, band = band }
end

return tower
