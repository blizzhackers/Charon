-- Where the Tower circuit's decisions are taken and applied (pilot arm `tower1011`; the decisions
-- themselves are pilot/circuit.lua's). Loaded only when the arm is named (game/pilot.lua), which
-- sets the pilot's `CIRCUIT` to what `new` returns; the pilot's own code calls it at the five
-- places the arm acts, each a one-line hook that does nothing while `CIRCUIT` is nil:
--   farms(evaluation, every, via, onward, from)   at the end of all_farms (pilot/objective.lua):
--        the candidate set, from the decision on this evaluation's snapshot;
--   objective(m, me, evaluation)                  at the top of objective (pilot/objective.lua):
--        a cached objective checked against the decision when what it reads has changed;
--        returns the evaluation the objective goes on with;
--   entered(m)                                    at each end of the farm state's enter
--        (pilot/states/farm.lua): the attempt opened where the farm commits to a cellar;
--   farm_tick(m)                                  at the top of the farm state's tick: when what
--        the decision reads has changed, the farm goes back to decide if its objective is gone or
--        its approach is no longer the objective's ('decide', why), else nothing;
--   frame(me)                                     after the per-frame observation (game/pilot.lua
--        control, C2-C4): arrival in a cellar, on every playable frame.
-- The attempt records are the store's (circuit.lua's header). The lines are the arm's, as
-- screened: `tower1011: level L offers ...`, `... fallback to the incumbent's list ...`,
-- `... cached objective ... dropped ...`, `... attempt at level L in game G toward ...`,
-- `... game G at level L reached ...`, `... missed the cellars; N in a row`, `... latched ...`,
-- `... cleared by the level change ...`, `... the farm in ... lost its objective ...` and
-- `... goes by ...; back to decide`.
--
-- `deps` (explicit; the driver reads nothing else):
--   levels                   the arm's field (tower_levels)
--   all_farms(evaluation)    the pilot's all_farms (its hook included)
--   objective(m, me)         the pilot's objective (its hook included)
--   me(), game_id()          game.me(), charon.game_id()
--   level_name(area)         game.level_name
--   new_evaluation()         leveling.new_evaluation
--   hops_from(from, evaluation)   leveling.hops_from
--   prior(level, player_level, evaluation)   leveling.prior with the build
--   enter_gap                the build's enter_gap
--   known()                  known_waypoints();  refused(level)   wp_refused[level]
--   data()                   the machine's data;  no_wp(level)   flag('no_wp.' .. level)
--   farm_waypoint(...)       PROGRESS.farm_waypoint;  farm_left()   flag('farm_left')
--   follows()                build.follow_pay and quest_done(QUEST_DEN)
--   town                     TOWN;  store (get, set);  log(line)
local circuit = require('pilot.circuit')

local driver = {}

function driver.new(deps)
  local names = {}
  for i, area in ipairs(circuit.CELLARS) do names[i] = deps.level_name(area) end
  local cfg = circuit.config(deps.levels, names)
  local store, log = deps.store, deps.log
  for _, line in ipairs(cfg.lines) do log(line) end
  local counts = { offered = 0, fallbacks = 0, dropped = 0, attempts = 0, arrivals = 0, misses = 0, latched = 0, returns = 0 }
  local last = {}           -- the last decision applied: { game, level, tower }
  local said, checked_sig, checked_goal, farm_sig
  local last_anchors = {}   -- the cellars' waypoints in the last list read (for the signature)
  -- The decision's snapshot, kept and refilled (its sets cleared) rather than made anew.
  local snap = { prior = {}, refused = {}, no_wp = {} }

  local function band(me) return me ~= nil and circuit.in_band(cfg, me.level) end
  local function key(me, name) return 'pilot.tower1011.' .. tostring(me.name) .. '.' .. name end
  local function latched(me) return store.get(key(me, 'latched.' .. me.level)) == true end

  local function settle(me)
    local open = store.get(key(me, 'attempt'))
    if not open then return end
    local writes, lines, what = circuit.settle({ attempt = open, streak = store.get(key(me, 'streak')) }, deps.game_id(), me.level)
    for _, w in ipairs(writes) do store.set(key(me, w[1]), w[2]) end
    if what == 'miss' or what == 'latched' then counts.misses = counts.misses + 1 end
    if what == 'latched' then counts.latched = counts.latched + 1 end
    for _, line in ipairs(lines) do log(line) end
  end

  local function clear(t) for k in pairs(t) do t[k] = nil end end

  -- all_farms's end: the decision on this evaluation, applied to the incumbent's own tables.
  local function farms(evaluation, every, via, onward, from)
    local me = deps.me()
    if not band(me) then return every, via, onward, from end
    settle(me)
    local game = deps.game_id()
    local s = snap
    s.level, s.in_town, s.every, s.via, s.onward = me.level, me.in_town, every, via, onward
    s.latched = latched(me)
    clear(s.prior); clear(s.refused); clear(s.no_wp)
    if not s.latched then
      s.known = deps.known()
      s.afoot = not me.in_town and deps.hops_from(me.area, evaluation) or nil
      s.from_town = me.in_town and deps.hops_from(deps.town, evaluation) or nil
      s.farm_left = deps.farm_left()
      s.enter_gap = deps.enter_gap
      local data = deps.data() or {}
      s.wp_refused, s.no_wp_here = data.wp_refused, data.no_wp
      for _, level in ipairs(every) do
        if cfg.cellar[level] then
          local prior, area = deps.prior(level, me.level, evaluation)
          s.prior[level] = prior and area or nil
          local wp = via[level]
          if wp then
            s.refused[wp] = deps.refused(wp) or nil
            s.no_wp[wp] = deps.no_wp(wp) or nil
          end
        end
      end
    end
    local decision = circuit.decide(cfg, s)
    s.every, s.via, s.onward, s.known, s.afoot, s.from_town = nil, nil, nil, nil, nil, nil
    if decision.anchors then last_anchors = decision.anchors end
    local line = circuit.line(me.level, decision, #every)
    if decision.kind == 'incumbent' then
      last = { game = game, level = me.level, tower = false }
      if said ~= line then
        said = line
        counts.fallbacks = counts.fallbacks + 1
        log(line)
      end
      return every, via, onward, from
    end
    for _, entry in ipairs(decision.modes) do
      if entry.mode == 'foot' then via[entry.level], onward[entry.level] = nil, entry.foot end
    end
    last = { game = game, level = me.level, tower = true }
    if said ~= line then
      said = line
      counts.offered = counts.offered + 1
      log(line)
    end
    return decision.offered, via, onward, from
  end

  local function assigned(me)
    return last.tower and last.game == deps.game_id() and last.level == me.level
  end

  local function signature(me)
    local known, wps = deps.known(), {}
    for level in pairs(known) do wps[#wps + 1] = level end
    table.sort(wps)
    local refused, data = {}, deps.data() or {}
    for level in pairs(last_anchors) do
      if deps.refused(level) or deps.no_wp(level) then refused[#refused + 1] = level end
    end
    table.sort(refused)
    return circuit.signature({ game = deps.game_id(), level = me.level, area = me.area, in_town = me.in_town,
      farm_left = deps.farm_left(), latched = latched(me), known = wps, refused = refused,
      no_wp_here = data.no_wp, wp_refused = data.wp_refused })
  end

  -- objective's top: a cached objective dropped when the decision no longer offers it.
  local function objective(m, me, evaluation)
    if band(me) then
      settle(me)
      local goal = m.data.objective
      if goal and goal.level == me.level and not goal.progress then
        local sig = signature(me)
        if sig ~= checked_sig or goal ~= checked_goal then
          checked_sig, checked_goal = sig, goal
          evaluation = evaluation or deps.new_evaluation()
          local every, via = deps.all_farms(evaluation)
          local reason = circuit.cache(goal, every, via)
          if reason then
            counts.dropped = counts.dropped + 1
            log(string.format('tower1011: cached objective %s (via %s) dropped at level %d: %s', tostring(goal.area),
              tostring(goal.via), me.level, reason))
            m.data.objective, checked_goal = nil, nil
          end
        end
      end
    end
    return evaluation
  end

  -- Arrival in a cellar, on every playable frame, whatever state she is in.
  local function frame(me)
    if not band(me) then return end
    settle(me)
    local record, game = circuit.arrived(cfg, store.get(key(me, 'attempt')), deps.game_id(), me.level, me.area)
    if not record then return end
    store.set(key(me, 'attempt'), record)
    store.set(key(me, 'streak'), nil)
    counts.arrivals = counts.arrivals + 1
    log(string.format('tower1011: game %s at level %d reached %s', game, me.level, deps.level_name(me.area)))
  end

  -- The farm state's enter, at each end: the attempt opens where the farm commits to a cellar.
  local function entered(m)
    local me = deps.me()
    local area = m.data.farm_area
    if band(me) and assigned(me) and area and cfg.cellar[area] and not m.data.boss_supply_stage then
      local game = deps.game_id()
      settle(me)
      if not store.get(key(me, 'attempt')) then
        store.set(key(me, 'attempt'), circuit.opened(game, me.level))
        counts.attempts = counts.attempts + 1
        log(string.format('tower1011: attempt at level %d in game %d toward %s', me.level, game, deps.level_name(area)))
      end
      frame(me)
    end
    farm_sig = nil
  end

  -- The farm state's tick, first: back to decide when the assignment has moved under it.
  local function farm_tick(m)
    local me = deps.me()
    local area = m.data.farm_area
    if band(me) and area and not m.data.boss_supply_stage and deps.follows() and assigned(me) then
      local sig = signature(me)
      if sig ~= farm_sig then
        farm_sig = sig
        local goal = deps.objective(m, me)
        if assigned(me) then
          if not goal then
            counts.returns = counts.returns + 1
            farm_sig = nil
            log(string.format('tower1011: the farm in %s lost its objective at level %d; back to decide', deps.level_name(area), me.level))
            return 'decide', 'the Tower assignment has no objective here'
          end
          if goal.area == area then
            local committed = m.data.farm_via and m.data.farm_via[area] or nil
            local effective
            if committed ~= goal.via then
              local foot = deps.hops_from(me.area)[area]
              local onward = goal.via and deps.hops_from(goal.via)[area]
              effective = deps.farm_waypoint(me.in_town, foot, goal.via, onward)
            end
            if not circuit.approach(committed, goal.via, effective) then
              counts.returns = counts.returns + 1
              farm_sig = nil
              log(string.format('tower1011: the farm in %s goes by %s, the objective by %s (from here %s); back to decide',
                deps.level_name(area), tostring(committed), tostring(goal.via), tostring(effective)))
              return 'decide', 'the approach to ' .. deps.level_name(area) .. ' changed'
            end
          end
        end
      end
    end
  end

  return { farms = farms, objective = objective, entered = entered, farm_tick = farm_tick, frame = frame,
    counts = counts, config = cfg }
end

return driver
