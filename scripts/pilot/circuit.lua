-- The Tower circuit at levels 10 and 11: which areas the objective may score, as a decision on a
-- snapshot (pilot arm `tower1011`, field `tower_levels`: pilot/arms.lua; contract C1,
-- work/yarb/council/p4-contracts.md Part 2 as replaced by p4-contracts-sol.md section 2 and
-- p4-f1-sol.md section 3; rewritten under scripts/pilot/DESIGN.md section 10 for the adoption gate,
-- p4-confirm-sol.md, with the decisions of the arm as screened).
--
-- Plain functions over explicit values: no shared environment, no game, store or clock. The pilot
-- builds each snapshot where the decision belongs and applies what comes back
-- (pilot/circuit_driver.lua, from the hooks in pilot/objective.lua, pilot/states/farm.lua and
-- game/pilot.lua).
--
--   local cfg = circuit.config({ 10, 11 }, names)       -- names[i]: the game's name of CELLARS[i]
--   local d = circuit.decide(cfg, snapshot)               -- the candidate areas, or the incumbent's
--
-- The decision (`decide`): at the band's levels the areas the objective scores are the Forgotten
-- Tower's cellars of the incumbent's list (pilot/objective.lua all_farms) that pass the
-- monster-level gate (lib/leveling.lua's SAFE_ABOVE, or the build's enter_gap) and the chicken
-- gate (flag `farm_left`), have a prior to score, and can be reached: a ride from a known
-- waypoint; a walk to acquire their waypoint while it is not refused (the panel's wp_refused, the
-- click's m.data.wp_refused) nor given up as missing (m.data.no_wp, flag `no_wp.<area>`); or, out
-- of town, a walk from where she stands, with no ride planned to it. Spent areas are the scoring's
-- (lib/leveling.rank). Otherwise, with the reason, the incumbent's list: below the band or past it,
-- the list not the Tower's, latched after two missed attempts at this level, or no cellar offered.
--
-- The attempts (`settle`, `opened`, `arrived`): one a game and level, opened when the farm commits
-- to a cellar; arrival is any playable frame in a cellar; a game that ends at the attempt's level
-- without arrival is a miss; arrival or another level clears the streak; two misses in a row at
-- one level latch the incumbent's list for that level. The records are the store's, under the
-- keys the arm has always used (`pilot.tower1011.<character>.attempt`, `.streak`, `.latched.<L>`):
-- these functions take their values and say what to write.
local circuit = {}

circuit.CELLARS = { 21, 22, 23, 24, 25 } -- Tower Cellar Levels 1-5 (rules.lua COUNTESS_CELLAR = 25)
circuit.NAMES = 'Tower Cellar Level ' -- level_name of each, numbered 1 to 5
circuit.SAFE_ABOVE = 2 -- lib/leveling.lua SAFE_ABOVE: what rank admits above her level
circuit.MISSES = 2     -- consecutive missed attempts at one level that latch the incumbent's list

-- The arm's configuration: its levels, the cellar set, and whether the list is the Tower's at all
-- (`off`, with the lines that say why).
function circuit.config(levels, names)
  local lo, hi = levels[1], levels[1]
  for _, level in ipairs(levels) do lo, hi = math.min(lo, level), math.max(hi, level) end
  local cfg = { lo = lo, hi = hi, cellar = {}, off = false, lines = {} }
  for i, area in ipairs(circuit.CELLARS) do
    if names[i] ~= circuit.NAMES .. i then
      cfg.off = true
      cfg.lines[#cfg.lines + 1] = string.format('tower1011: OFF: area %d is %s, not %s%d', area, tostring(names[i]), circuit.NAMES, i)
    end
    cfg.cellar[area] = true
  end
  return cfg
end

-- Whether the arm decides at this character level.
function circuit.in_band(cfg, level)
  return not cfg.off and level ~= nil and level >= cfg.lo and level <= cfg.hi
end

-- Why a waypoint she does not have cannot be acquired this game, or nil (see the header).
local function unusable(s, wp)
  if s.refused[wp] or s.wp_refused == wp then return 'waypoint refused' end
  if s.no_wp_here == wp or s.no_wp[wp] then return 'waypoint not found' end
end

-- The decision for one evaluation. `s`, the snapshot (read only):
--   level, in_town          her character level, whether she is in town
--   every, via, onward      the incumbent's list and its route tables (all_farms)
--   prior[L]                for each cellar in the list: { monster_level } when it has a prior, else nil
--   enter_gap, farm_left    the build's enter_gap; flag `farm_left` ('<area>:<level>' or nil)
--   known[wp], refused[wp]  waypoints she holds (known_waypoints), the panel's refusals (wp_refused)
--   wp_refused, no_wp_here  m.data.wp_refused, m.data.no_wp (one area each, or nil)
--   no_wp[wp]               flag `no_wp.<wp>` for each cellar's waypoint
--   afoot, from_town        hops from her area (out of town), from town (in town), or nil
--   latched                 the incumbent's list latched at this level
-- Returns { kind = 'cellars', offered, modes, anchors } or { kind = 'incumbent', reason[, anchors] }.
-- `modes[i]` = { level, mode = 'ride'|'acquire'|'foot', foot = hops }: a 'foot' cellar is applied
-- by clearing its waypoint and setting its onward hops to the walk.
function circuit.decide(cfg, s)
  -- (Latched, the list is not read: `anchors` is nil, and the cellars' waypoints the signature
  -- watches stay those of the last list read.)
  if s.latched then return { kind = 'incumbent', reason = 'two attempts without a cellar' } end
  local anchors = {}
  local offered, modes, refused = {}, {}, {}
  for _, level in ipairs(s.every) do
    if cfg.cellar[level] then
      if s.via[level] then anchors[s.via[level]] = true end
      local p = s.prior[level]
      local wp = s.via[level]
      local mode, why
      if not p or (p.monster_level or math.huge) > s.level + math.max(circuit.SAFE_ABOVE, s.enter_gap or 0) then
        why = 'monster level'
      elseif s.farm_left == level .. ':' .. s.level then
        why = 'chicken'
      elseif wp and s.known[wp] and s.onward[level] then
        mode = 'ride'
      elseif wp and s.onward[level] and not unusable(s, wp)
        and ((s.afoot and s.afoot[wp]) or (s.from_town and s.from_town[wp])) then
        mode = 'acquire'
      elseif s.afoot and s.afoot[level] then
        mode = 'foot'
      else
        why = wp and unusable(s, wp) or 'no route'
      end
      if mode then
        offered[#offered + 1], modes[#modes + 1] = level, { level = level, mode = mode, foot = s.afoot and s.afoot[level] }
      else
        refused[#refused + 1] = level .. ':' .. why
      end
    end
  end
  if #offered > 0 then return { kind = 'cellars', offered = offered, modes = modes, anchors = anchors } end
  return { kind = 'incumbent', reason = #refused > 0 and table.concat(refused, ' ') or 'no cellar in the list', anchors = anchors }
end

-- The line a decision is announced by (said again only when it changes).
function circuit.line(level, decision, incumbent_count)
  if decision.kind == 'incumbent' then
    return string.format("tower1011: fallback to the incumbent's list at level %d: %s", level, decision.reason)
  end
  local shown = {}
  for i, entry in ipairs(decision.modes) do shown[i] = entry.level .. ':' .. entry.mode end
  return string.format('tower1011: level %d offers %s (incumbent %d areas)', level, table.concat(shown, ' '), incumbent_count)
end

-- What the decision reads, as one string: a cached objective is checked again when it changes.
-- `s`: game, level, area, in_town, farm_left, latched, known (a sorted list), refused (the
-- anchors refused or missing, a sorted list), no_wp_here, wp_refused.
function circuit.signature(s)
  return table.concat({ s.game, s.level, s.area, tostring(s.in_town), tostring(s.farm_left), tostring(s.latched),
    table.concat(s.known, ','), table.concat(s.refused, ','), tostring(s.no_wp_here), tostring(s.wp_refused) }, '|')
end

-- Whether a cached objective stands: its area still in the list and its waypoint the list's.
-- Returns nil when it stands, else the reason it is dropped.
function circuit.cache(goal, every, via)
  local listed = false
  for _, level in ipairs(every) do if level == goal.area then listed = true; break end end
  if listed and via[goal.area] == goal.via then return nil end
  return listed and ('the approach is now ' .. tostring(via[goal.area])) or 'no longer offered'
end

-- Whether the farm's committed approach is one the objective allows: its own waypoint, or what
-- the executor would take from where she stands (PROGRESS.farm_waypoint, nil being the walk).
function circuit.approach(committed, goal_via, effective)
  return committed == goal_via or committed == effective
end

-- An attempt record from another game or level, closed. `rec`: { attempt, streak } (the stored
-- strings), game, level. Returns the writes to make, in order ({ name, value }), the lines to
-- say, and what happened ('miss', 'latched', 'cleared' or nil).
function circuit.settle(rec, game, level)
  local open = rec.attempt
  if not open then return {}, {} end
  local g, l, arrived = open:match('^(%-?%d+):(%d+):(%d)$')
  g, l = tonumber(g), tonumber(l)
  if g == game and l == level then return {}, {} end
  local writes, lines = { { 'attempt', nil } }, {}
  if arrived == '1' then return writes, lines end
  if l ~= level then
    writes[#writes + 1] = { 'streak', nil }
    lines[1] = string.format('tower1011: attempt at level %d in game %d cleared by the level change to %d', l, g, level)
    return writes, lines, 'cleared'
  end
  local at, n = (rec.streak or ''):match('^(%d+):(%d+)$')
  n = tonumber(at) == l and tonumber(n) + 1 or 1
  writes[#writes + 1] = { 'streak', l .. ':' .. n }
  lines[1] = string.format('tower1011: attempt at level %d in game %d missed the cellars; %d in a row', l, g, n)
  if n >= circuit.MISSES then
    writes[#writes + 1] = { 'latched.' .. l, true }
    lines[2] = string.format("tower1011: level %d latched to the incumbent's list after %d attempts without a cellar", l, n)
    return writes, lines, 'latched'
  end
  return writes, lines, 'miss'
end

-- The record of an attempt opened at the farm's commitment.
function circuit.opened(game, level)
  return game .. ':' .. level .. ':0'
end

-- The record once she is seen in a cellar, or nil when nothing changes (no attempt open for this
-- game and level, already arrived, or not in a cellar). Also the game the record names.
function circuit.arrived(cfg, open, game, level, area)
  if not cfg.cellar[area] then return nil end
  if not open or open:sub(-1) == '1' then return nil end
  local g, l = open:match('^(%-?%d+):(%d+):')
  if tonumber(g) ~= game or tonumber(l) ~= level then return nil end
  return open:sub(1, -2) .. '1', g
end

return circuit
