-- Chooses where to gain experience, weighing what an area pays the build
-- against how far away it is. Nothing else enters the score: no area is
-- given a bonus for what a visit might also achieve.
--
--   local leveling = require 'lib.leveling'
--   local area, why = leveling.choose(me, build, { candidates = {...} })
--
-- Worth per area starts from game data (value.area: experience per point of
-- effective damage, spawn density) and is replaced by the rate actually
-- measured there at the same character level (leveling.observe): what an
-- area paid three levels ago says nothing once its monsters have fallen
-- behind. Areas whose monsters out-level the character by more than
-- SAFE_ABOVE are skipped.

local value = require 'lib.value'

local leveling = {}

local SAFE_ABOVE = 2
-- The way there is paid once, in time: a level's walk against the stay it
-- buys. The stay is the area itself and whatever lies within NEAR hops of it
-- that pays at least NEAR_SHARE as much, each good for one clearing. A flat
-- discount per hop kept a sorceress in the two crypts beside the Cold Plains
-- waypoint at level 8, with the Tower's five cellars eight hops away on foot
-- and scored at less than half their worth.
local HOP_SECONDS = 40    -- crossing a level on the way
local CLEAR_SECONDS = 180 -- what one area occupies her for
local NEAR, NEAR_SHARE = 2, 0.7

-- One synchronous objective decision. Only complete hop tables outlive it.
function leveling.new_evaluation()
  local levels = {}
  return { exits = {}, rates = {}, priors = {}, level_info = function(level)
    if levels[level] == nil then levels[level] = game.level_info(level) or false end
    return levels[level] or nil
  end }
end

-- Fewest level hops from `from` to every level reachable through map.exits.
local hops_cache = {} -- the act's layout does not change within a game
local hop_parents = setmetatable({}, {__mode = 'k'})
function leveling.hops_from(from, evaluation, layout_unavailable)
  if hops_cache[from] then return hops_cache[from] end
  -- An unreadable origin contributes its own zero hops, without a cache entry.
  if layout_unavailable then return { [from] = 0 } end
  local hops, queue, head = { [from] = 0 }, { from }, 1
  local parents, kinds = {}, {}
  local complete = true
  while queue[head] do
    local level = queue[head]
    head = head + 1
    local exits = evaluation and evaluation.exits[level]
    if not exits then
      local ok, found = pcall(map.exits, level)
      if ok and type(found) == 'table' then
        exits = found
        if evaluation then evaluation.exits[level] = exits end
      end
    end
    if exits then
      for _, exit in ipairs(exits) do
        if not hops[exit.level] then
          hops[exit.level] = hops[level] + 1
          parents[exit.level], kinds[exit.level] = level, exit.kind
          queue[#queue + 1] = exit.level
        end
      end
    else
      complete = false -- a level not yet readable: ask again next time
    end
  end
  hop_parents[hops] = {from = parents, kind = kinds}
  if complete then hops_cache[from] = hops end
  return hops
end

function leveling.cached_hops_from(from)
  return hops_cache[from]
end

-- Ordered exit witness from an existing search. Never consult the native map.
function leveling.route_witness(hops, level)
  local count = hops and hops[level]
  if not count then return end
  local witness, route = hop_parents[hops], {}
  for index = count, 1, -1 do
    local parent = witness and witness.from[level]
    if not parent then return end
    route[index] = {from = parent, to = level, kind = witness.kind[level]}
    level = parent
  end
  return route
end

function leveling.fixed_route_time(family, fixed_hops, via)
  return {family = family, via = via, seconds = fixed_hops * HOP_SECONDS, fixed_hops = fixed_hops,
    edge_hops = 0, edge_samples = 0, kind_hops = 0, kind_samples = 0, prior_hops = 0}
end

-- Add the directed BFS witness already used by the objective.
function leveling.add_route_time(quote, hops, level, edge_time)
  if not hops or not hops[level] then return end
  local witness = hop_parents[hops]
  for _ = 1, hops[level] do
    local parent = witness and witness.from[level]
    if not parent then return end
    local seconds, source, count = edge_time(parent, level, witness.kind[level])
    quote.seconds = quote.seconds + (seconds or HOP_SECONDS)
    if source == 'edge' then
      quote.edge_hops, quote.edge_samples = quote.edge_hops + 1, quote.edge_samples + count
    elseif source == 'kind' then
      quote.kind_hops, quote.kind_samples = quote.kind_hops + 1, quote.kind_samples + count
    else
      quote.prior_hops = quote.prior_hops + 1
    end
    level = parent
  end
  return quote
end

function leveling.route_time(hops, level, edge_time, family, fixed_hops, via)
  return leveling.add_route_time(leveling.fixed_route_time(family,fixed_hops,via),hops,level,edge_time)
end

-- Old measurements omitted fighting and mixed levels/builds; never read their keys.
function leveling.context(me, build, cast, players)
  cast = cast or 0
  assert(type(cast) == 'number' and cast >= 0 and cast < math.huge, 'invalid leveling cast power')
  local fields = {me.class or 'unknown', me.difficulty == nil and 'unknown' or me.difficulty,
    build.variant or '', players == nil and 'unknown' or players, string.format('%.17g',cast)}
  local parts = {}
  for i, field in ipairs(fields) do
    local text = tostring(field)
    parts[i] = #text .. ':' .. text
  end
  return 'leveling.v2.' .. table.concat(parts, '.')
end

local audit, previous = {}, nil
local function key(level, player_level, context)
  assert(type(context) == 'string' and context:sub(1,12) == 'leveling.v2.', 'leveling measurement context required')
  return context .. '.' .. level .. '.' .. player_level
end

function leveling.record(level, experience, seconds, player_level, context)
  assert(experience >= 0 and seconds >= 0, 'negative leveling measurement')
  local name = key(level, player_level, context)
  -- The process store survives script errors/reload; on_game_end does not run for those.
  store.set(name .. '.experience', (store.get(name .. '.experience') or 0) + experience)
  store.set(name .. '.seconds', (store.get(name .. '.seconds') or 0) + seconds)
  local total = audit[name] or {experience=0,seconds=0,area=level,level=player_level,context=context}
  total.experience, total.seconds = total.experience + experience, total.seconds + seconds
  audit[name] = total
end

function leveling.flush()
  for _, total in pairs(audit) do
    if total.experience > 0 or total.seconds > 0 then
      print(string.format('leveling: context=%s area=%d player_level=%d xp=%.0f seconds=%.6f',
        total.context,total.area,total.level,total.experience,total.seconds))
    end
  end
  audit = {}
end

-- Observe before any combat or exclusive owner returns. One game frame is 40ms.
function leveling.observe(me, active, context)
  if active then key(me.area,me.level,context) end
  local at = charon.now()
  local frame = charon.frame and charon.frame()
  local same = previous and me.id ~= nil and previous.id == me.id and previous.name == me.name
    and previous.area == me.area
  local consecutive = same and math.abs(at-previous.at-40) < 0.000001
    and (not frame or not previous.frame or frame == previous.frame+1)
  if consecutive and previous.active then
    leveling.record(previous.area, math.max(0,me.experience-previous.experience),
      (at-previous.at)/1000, previous.level, previous.context)
  end
  if previous and (not consecutive or previous.active ~= active or previous.context ~= context
    or previous.level ~= me.level) then leveling.flush() end
  previous = {at=at,frame=frame,id=me.id,name=me.name,area=me.area,level=me.level,
    experience=me.experience,active=active,context=context}
end

-- Teardown has no valid game snapshot. Flush only intervals already observed.
function leveling.end_game()
  leveling.flush()
  previous = nil
end

-- Experience per minute measured in an area at a character level, once there is enough data.
function leveling.measured_rate(level, player_level, context, evaluation)
  local cached = evaluation and evaluation.rates[level]
  if cached ~= nil then
    if cached ~= false then return cached end
    return
  end
  local name = key(level,player_level,context)
  local seconds = store.get(name .. '.seconds') or 0
  local rate
  if seconds >= 60 then
    rate = (store.get(name .. '.experience') or 0) / seconds * 60
  end
  if evaluation then evaluation.rates[level] = rate or false end
  if rate ~= nil then return rate end
end

-- Prior worth of an area for a build: higher is better, comparable across areas.
-- `cast`: what one cast of her attack does (see value.area), when known.
function leveling.prior(level, build, player_level, cast, evaluation)
  local cached = evaluation and evaluation.priors[level]
  if cached ~= nil then
    if cached then return cached[1], cached[2] end
    return nil
  end
  local area = value.area(level, build.element, player_level, cast, evaluation and evaluation.level_info)
  local prior = area and area.experience_per_damage * area.density / 100
  if evaluation then evaluation.priors[level] = area and {prior, area} or false end
  if area then return prior, area end
  return nil
end

-- Ratio of measured experience per minute to the prior, learned from every
-- area with enough data, so estimates and measurements share one scale.
function leveling.calibration(build, player_level, cast, context, evaluation)
  if evaluation then
    local inputs = evaluation.inputs
    if inputs then
      assert(inputs.build == build and inputs.level == player_level and inputs.cast == cast and inputs.context == context,
        'leveling evaluation inputs changed')
    else
      evaluation.inputs = {build=build,level=player_level,cast=cast,context=context}
    end
    if evaluation.scale ~= nil then
      if evaluation.scale ~= false then return evaluation.scale end
      return
    end
  end
  local measured_total, prior_total = 0, 0
  for level = 1, 200 do
    local rate = leveling.measured_rate(level, player_level, context, evaluation)
    local prior = rate and leveling.prior(level, build, player_level, cast, evaluation)
    if rate and prior and prior > 0 then
      measured_total, prior_total = measured_total + rate, prior_total + prior
    end
  end
  -- (Only from areas where something was gained. A stay that gained nothing,
  -- with nothing there worth the fight, measures that area and not the
  -- scale: taken for the scale, two such stays in the Tower's cellars at
  -- level 6 made every area of the act worth 0.0, the first on the list was
  -- the Blood Moor, and she levelled there from 6 to 7.)
  local scale = prior_total > 0 and measured_total > 0 and measured_total / prior_total
  if evaluation then evaluation.scale = scale end
  if scale then return scale end
end

-- options.candidates: level ids to consider; options.spent:
-- level -> true for areas already cleared this game; options.hops: level ->
-- hops, where a waypoint makes the trip shorter than the walk; options.floor:
-- lowest monster level worth the stop (ignored when nothing reaches it);
-- options.cast: the damage of one cast of her attack, so that overkill counts.
-- options.context: measurement namespace when its actual power differs from the prior's cast assumption.
-- options.xp_horizon: experience needed and fraction of the current level remaining.
-- Also returns every candidate's score, best first, for the log, and the
-- best score.
function leveling.choose(me, build, options, evaluation)
  local best, reason, ranking, score, timing = leveling.rank(me, build, options, options.floor, evaluation)
  if not best and options.floor then return leveling.rank(me, build, options, nil, evaluation) end
  if timing then return best, reason, ranking, score, timing end
  return best, reason, ranking, score
end

function leveling.rank(me, build, options, floor, evaluation)
  local hops = options.hops or leveling.hops_from(me.area, evaluation)
  local context = options.context or leveling.context(me,build,options.cast,game.players and game.players().configured)
  local scale = leveling.calibration(build, me.level, options.cast, context, evaluation)
  local best, best_score, best_reason
  local ranking = {}
  local executable = options.executable_quotes and {rows = {}}
  local timing = options.time_quotes and {rows = {}, missing = 0, executable = executable}
  -- What each open candidate pays where it stands.
  local open = {}
  for _, level in ipairs(options.candidates) do
    if not (options.spent and options.spent[level]) and hops[level] then
      local prior, area = leveling.prior(level, build, me.level, options.cast, evaluation)
      -- Where the build may walk in it may also level: with a narrower
      -- bound here it entered the Barracks, found the Jail beyond gated,
      -- and walked back out to level in the Dark Wood.
      if prior and area.monster_level <= me.level + math.max(SAFE_ABOVE, build.enter_gap or 0)
        and (not floor or area.monster_level >= floor) then
        local rate = leveling.measured_rate(level, me.level, context, evaluation)
        -- Experience per minute where known; otherwise the calibrated prior.
        local worth = rate or (scale and prior * scale) or prior
        open[#open + 1] = { level = level, worth = worth, area = area,
          kind = rate and 'measured' or (scale and 'calibrated' or 'estimated') }
      end
    end
  end
  local horizon = options.xp_horizon
  for _, entry in ipairs(open) do
    local stay = CLEAR_SECONDS
    if horizon and entry.kind == 'estimated' then
      -- Price only this stop when there is no XP rate to estimate what remains.
      stay = stay * horizon.fraction
    else
      local around = leveling.hops_from(entry.level, evaluation, options.layout_unavailable)
      for _, other in ipairs(open) do
        if other ~= entry and (around[other.level] or math.huge) <= NEAR and other.worth >= entry.worth * NEAR_SHARE then
          stay = stay + CLEAR_SECONDS
        end
      end
      if horizon and entry.worth > 0 then stay = math.min(stay, horizon.needed * 60 / entry.worth) end
    end
    local level = entry.level
    local gain = entry.worth * stay
    local legacy_seconds = hops[level] * HOP_SECONDS
    local score = gain / (stay + legacy_seconds)
    if timing then
      local quote = options.time_quotes[level]
      if quote then
        local timed = gain / (stay + quote.seconds)
        timing.rows[level] = {score = timed, quote = quote, gain = gain, stay = stay,
          kind = entry.kind, legacy_seconds = legacy_seconds}
        if not timing.score or timed > timing.score then timing.best, timing.score = level, timed end
      else
        timing.missing = timing.missing + 1
      end
      local trial_quote = executable and options.executable_quotes[level]
      if trial_quote then
        local timed = gain / (stay + trial_quote.seconds)
        executable.rows[level] = {score = timed, quote = trial_quote}
        if not executable.score or timed > executable.score then executable.best, executable.score = level, timed end
      end
    end
    ranking[#ranking + 1] = { score = score, text = string.format('%s %.1f', game.level_name(level), score) }
    if not best_score or score > best_score then
      best, best_score = level, score
      best_reason = string.format('%s: %s %.1f, %d hops for a stay of %g s, monster level %d', game.level_name(level),
        entry.kind, entry.worth, hops[level], stay, entry.area.monster_level)
    end
  end
  table.sort(ranking, function(a, b) return a.score > b.score end)
  local texts = {}
  for index, entry in ipairs(ranking) do texts[index] = entry.text end
  if timing then return best, best_reason, table.concat(texts, ', '), best_score, timing end
  return best, best_reason, table.concat(texts, ', '), best_score
end

return leveling
