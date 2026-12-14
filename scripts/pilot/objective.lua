-- Where she goes: the objective, the waypoint and restock rules, the farm candidates,
-- and the step toward a level.
--
-- Ported from game/act1.lua (lines 1857-2773, 2825-2853) as it stood on 2026-11-23, without change of
-- behaviour (scripts/pilot/ADAPTER.md). The code runs with the pilot's state
-- table as its environment (pilot/state.lua): a name that was a chunk-level local
-- of act1 is a field of that table, shared by every pilot module.
-- Changed by hand since: the stop rule's refusals (`-- pilot: the stop rule`; ADAPTER.md
-- section 0). The module is the source now; act1 is the reference.
local waypoint_cost = require('pilot.waypoint_cost')
return function(P)
setfenv(1, P)
local BLACK_MARSH, JAIL_1, INNER_CLOISTER, CATACOMBS_2 = 6, 29, 32, 35
local CATHEDRAL = 33
local CATACOMBS_RUN_PACE = 14.1 -- subtiles per second, as in the movement policy
local cat_waypoint_preset

function OPENING.advance(m, me)
  if not build.funded_den_advance or me.area ~= 2 or me.level < OPENING.level or not m.data.den_marker
    or m.data.opening_off or quest_done(QUEST_DEN) then return end
  local first_spell = combat:known_skills()[build.skills[1]]
  if not first_spell or (first_spell.base_level or 0) == 0 then return end
  local held = stock.carried()
  local cost = math.max(0, OPENING.stock - held.mp) * MANA_POTION_GOLD
    + math.max(0, 2 - held.hp) * HEALING_POTION_GOLD
    + (held.tsc == 0 and SCROLL_GOLD or 0)
  local ready = cost == 0 and me.life >= me.max_life * EARLY_FORWARD_LIFE
    and me.mana >= me.max_mana * EARLY_FORWARD_MANA
  if not ready then
    if m.data.den_advance_tried then return end
    local gold = stock.gold(me)
    if gold < cost and gold + PROGRESS.sale_value(m, me) < cost then return end
  end
  if #combat:hostiles(me, TRAVEL_SIGHT) > 0 or not combat:ground_clear(me) then return end
  if ready then
    m.data.opening_off = true
    trip:to(DEN)
    return 'travel', 'the Den directly, with the first spell and the carried reserve'
  end
  m.data.den_advance_tried, m.data.den_advance_approach, m.data.moor_cleared = true, true, true
  return 'den_marker', 'town through the Den marker, to buy the funded reserve'
end

-- Less than the opening reserve and no way to buy even one mana potion.
local function unfunded(me)
  return services.portal_scrolls() == 0 and stock.mana() < OPENING.stock
    and stock.gold(me) + services.sale_value(me) < MANA_POTION_GOLD
end

-- The next step of the opening, or nothing when it does not apply (no scroll
-- left, the waypoint already known, a later game): then the Den is simply next.
function opening(m, me)
  if not build.den_marker or quest_done(QUEST_DEN) or m.data.opening_off then return end
  local known = known_waypoints()[COLD_PLAINS]
  if not m.data.den_marker then
    if known or not portal_scroll() then return end
    if me.in_town then
      -- Set before she leaves: the rooms by the camp spawn as she nears the gate.
      players(m, build.den_players or OPENING.moor_players, true)
      trip:to(2)
      return 'travel', 'Blood Moor, to leave a portal by the Den'
    end
    if me.area == 2 then return 'den_marker', 'a town portal by the Den as the way back' end
    return
  end
  if not known then
    if m.data.no_wp == COLD_PLAINS or flag('no_wp.' .. COLD_PLAINS) then
      m.data.opening_off = true
      return
    end
    if me.area == COLD_PLAINS then
      m.data.wp_spawn, m.data.wp_resume, m.data.wp_budget = waypoint_spawn(COLD_PLAINS), 'decide', OPENING.waypoint_ms
      return 'activate_waypoint', 'the Cold Plains waypoint, the way on after the Den'
    end
    if me.in_town then
      -- Home to restock in the middle of it: back out, the portal still stands.
      trip:to(2)
      return 'travel', 'Blood Moor, where the opening goes on'
    end
    if me.area ~= 2 then return end
    local direct, why = OPENING.advance(m, me)
    if direct then return direct, why end
    -- The Blood Moor first, until she can pay for her potions (the
    -- maintainer's route): its monsters are hers at level 1, and with
    -- nothing to her name after the Den she was sent back here at level 3.
    if build.moor_first and not m.data.moor_done and means(m, me) < SUPPLY_OK then
      return 'opening_moor', string.format('the Blood Moor, until she can pay for %d mana potions', SUPPLY_OK)
    end
    -- The Blood Moor before the Cold Plains: see OPENING.clear_moor.
    if OPENING.clear_moor and not m.data.moor_cleared then
      return 'opening_clear', 'the Blood Moor, until she is level 2 and stocked'
    end
    -- Price the first rooms before crossing the border. A partial rejuvenation
    -- may be our last heal, and buys less mana than one blue potion.
    if build.fund_at_waypoint and build.players_by_gold and build.players
      and stock.mana_points(me) < stock.mana_dose(me) and unfunded(me) then
      m.data.plains_players = build.players
      players(m, m.data.plains_players, true)
      print('opening: Cold Plains at P' .. m.data.plains_players .. ' without a full mana dose')
    end
    trip:to(COLD_PLAINS)
    return 'travel', 'Cold Plains'
  end
  if me.in_town then
    m.data.plains_players = nil
    return 'den_return', 'through the portal to the Den'
  end
  if me.area ~= COLD_PLAINS then return end
  if wp_refused[TOWN] then return 'save_exit', 'the waypoint back to town was refused during the opening' end
  -- Only search while the activated waypoint can bring us home. A retreat
  -- or an exhausted search consumes the attempt, so the next decision rides.
  if build.fund_at_waypoint and not m.data.plains_searched and unfunded(me) then
    m.data.plains_searched = true
    return 'opening_moor', 'earn supplies beside the Cold Plains waypoint'
  end
  m.data.waypoint_to = TOWN
  return 'take_waypoint', 'town, and the portal to the Den'
end

function has_vendor_loot()
  for _, item in ipairs(game.items()) do
    if item.location == 'container' and item.page == 0 and loot_lib.sellable(item) then return true end
  end
  return false
end

function recovery_anchor(me)
  return me.area == COLD_PLAINS and me.class == 'sorceress' and me.difficulty == 0 and quest_done(QUEST_DEN)
end

function waypoint_budget(me)
  return WAYPOINT_ANCHORS[me.area] and ANCHOR_WAYPOINT_MS
    or recovery_anchor(me) and RECOVERY_WAYPOINT_MS or OPTIONAL_WAYPOINT_MS
end

local function nearby_waypoint(me, reach, require_clear)
  local objects = game.units('object')
  return world.nearest(objects, me, function(o)
    return o.waypoint and world.distance(me, o) <= reach and map.line_of_sight(me.x, me.y, o.x, o.y)
      and (not require_clear or not move.closed_door_ahead(me, o, nil, objects))
  end)
end

function select_waypoint(m, me, resume, cat_waypoint, cat_nearby)
  if cat_waypoint == 'defer' or cat_waypoint == 'owned' then return false end
  local info = game.level_info(me.area)
  if not info or not info.waypoint or me.in_town or known_waypoints()[me.area] then return false end
  -- One seen and clicked that would not open is not tried again this game:
  -- the sight of it is no news. (Jail Level 1, seed 2015, 2026-11-22: the
  -- click from 10.5 subtiles never walked her, and seeing it again sent her
  -- back to it twelve times in thirteen seconds until the run was given up.)
  if m.data.wp_refused == me.area then return false end
  -- A waypoint she gave up on (not seen where the map put it) is hers to
  -- take the moment she sees it: what she sees outranks what she concluded
  -- (the maintainer, 2026-11-15: "in my decades of playing the game I've
  -- never seen it not spawn... it's more likely that we messed up finding
  -- it"). Until then the verdict stood for the session and she walked past it.
  -- On the forward boss trip, defer far anchors when the next leg is funded.
  local goal = m.data.objective
  local opportunistic = resume == 'farm'
    and goal and (goal.boss_route or goal.progress) and m.data.farm_area == goal.area
    and not m.data.boss_supply_stage and not m.data.farm_wp_walk
    and trip.status == 'moving' and (trip.target == CATACOMBS_2 or trip.target == CATACOMBS_4)
    and ((build.opportunistic_jail and me.area == JAIL_1)
      or (build.opportunistic_marsh and me.area == BLACK_MARSH and PROGRESS.supply_deficit() == 0))
  local blocked = m.data.wp_approach_blocked and m.data.wp_approach_blocked[me.area]
  local reach = (opportunistic or blocked) and WAYPOINT.beside or WAYPOINT_NEAR
  local seen
  if blocked or m.data.no_wp == me.area or flag('no_wp.' .. me.area) then
    seen = nearby_waypoint(me, reach, blocked)
    if not seen then
      if blocked then m.data.no_wp = me.area end
      return false
    end
    print(string.format('waypoint: the one given up on in %s is at (%d,%d), %.1f from her: taking it',
      game.level_name(me.area), seen.x, seen.y, world.distance(me, seen)))
    m.data.no_wp = nil
    if blocked then m.data.wp_approach_blocked[me.area] = nil end
    set_flag('no_wp.' .. me.area, nil)
  end
  local recovery = recovery_anchor(me)
  if recovery and has_vendor_loot() then return false end -- cash in useful recovery drops before detouring
  local anchor = not opportunistic and (WAYPOINT_ANCHORS[me.area] or recovery)
  local nearby = seen or cat_nearby or not anchor and nearby_waypoint(me, reach)
  if not anchor and not nearby then return false end
  m.data.wp_spawn, m.data.wp_resume = nearby or nil, resume
  return true
end

function finish_waypoint(m, reason)
  local resume = m.data.wp_resume or 'travel'
  m.data.wp_resume = nil
  return resume, reason
end

local function can_restock(m, me, healing)
  local cost, scrolls = PROGRESS.supply_deficit(false, healing)
  if scrolls == 0 then return false end
  -- The last scroll is spent getting there. Buy its replacement before the next leg.
  if scrolls == 1 then cost = cost + SCROLL_GOLD end
  local gold = stock.gold(me)
  return gold >= cost or gold + PROGRESS.sale_value(m, me) >= cost
end

function boss_restock(m, me)
  if stock.healing() >= BOSS_HEALING then
    m.data.boss_supply_attempted = nil
    return
  end
  if m.data.boss_supply_attempted == me.area then return end
  if me.area == CATACOMBS_4 and (build.balance_route_supplies or store.get('bench.boss_supply_recovery') == true) then
    if #combat:hostiles(me, 7) > 0 or not can_restock(m, me, BOSS_HEALING) then return end
    m.data.boss_supply_attempted = me.area
    return 'portal_heal', 'restock healing before the boss approach'
  end
  local budget = math.max(0, SUPPLY_LOW - supplies(me, true)) * MANA_POTION_GOLD
    + 2 * HEALING_POTION_GOLD -- services buys its minimum mana reserve before healing
  -- Use a quiet staging position while loot can still fund a healing reserve.
  if services.portal_scrolls() > 0 and #combat:hostiles(me, 7) == 0
    and (me.gold + (me.stash_gold or 0) >= budget or has_vendor_loot()) then
    m.data.boss_supply_attempted = me.area
    return 'portal_heal', 'restock healing before the boss approach'
  end
end

function travel_restock(m, me)
  if stock.healing() > 1 then m.data.travel_supply_attempted = nil; return end
  if me.in_town or not quest_done(QUEST_DEN)
    or (m.data.travel_supply_attempted and m.data.travel_supply_attempted[me.area]) then return end
  if #combat:hostiles(me, 12) == 0 and #(combat.missile_lanes or {}) == 0
    and can_restock(m, me) and act.ready() then
    m.data.travel_supply_attempted = m.data.travel_supply_attempted or {}
    m.data.travel_supply_attempted[me.area] = true
    return 'portal_heal', 'restock healing on a quiet stretch of travel'
  end
end

function recovery_target(me, area)
  -- Early forward packs can fund the next refill; do not sweep the Moor for
  -- six doses when an otherwise ready sorceress can carry only two.
  if me.class == 'sorceress' and me.difficulty == 0 and me.level >= 3 and me.level <= 5
    and quest_done(QUEST_DEN) and not flag('tower_prep') and supplies(me) < SUPPLY_OK then
    return SUPPLY_LOW
  end
  -- Tower packs can replenish two reserves; buy six when the cash is available.
  area = area or me.area
  return flag('tower_prep') and ((area >= 20 and area <= COUNTESS_CELLAR)
    or supplies(me) < SUPPLY_OK) and SUPPLY_LOW or SUPPLY_OK
end

function recovery_restock(m, me)
  local target = recovery_target(me)
  if not flag('gold_farm') or supplies(me, true) >= target or supplies(me) < target then return end
  m.data.farm_commit = nil
  if me.in_town then
    if m.data.town_done then return 'save_exit', 'mana purchase failed despite funds; reset town services' end
    return 'town', 'buy the recovery mana reserve'
  end
  if flag('tower_prep') and me.area >= 20 and me.area <= COUNTESS_CELLAR
    and (services.portal_scrolls() > 0 or world.nearest(game.units('object'), me,
      function(o) return o.portal and (o.owner_name == me.name or (o.class_id == 59 and o.owner_name == '')) end)) then
    return 'portal_heal', 'restock without losing the Tower descent'
  end
  local route = travel.route(me.area, TOWN)
  if route and #route > 1 then return 'save_exit', 'recovery reserve affordable; town is far' end
  return 'retreat', 'recovery reserve affordable; restock before moving on'
end

-- Gold-farming areas: easy monsters, at or next to an activated waypoint so a
-- save and exit (which rejoins with full mana) brings us straight back.
-- Returns candidate levels and, per level, the waypoint to reach it by.
function gold_farms(me, below, evaluation, known)
  below = below or GOLD_FARM_BELOW
  local candidates, via = {}, {}
  local level_info = evaluation and evaluation.level_info or game.level_info
  for wp in pairs(known or known_waypoints()) do
    if wp ~= TOWN then
      for level, distance in pairs(leveling.hops_from(wp, evaluation)) do
        local info = level_info(level)
        if distance <= 1 and not NOT_FARMED[level] and level ~= DEN and info
          and info.monster_level > 0 and info.monster_level <= me.level - below then
          if not via[level] then candidates[#candidates + 1] = level end
          if not via[level] or level == wp then via[level] = wp end
        end
      end
    end
  end
  return candidates, via
end

-- Every area of the act, each with the known waypoint that brings it nearest
-- and the hops on from there. Where to level is the optimizer's choice among
-- all of them (lib/leveling: experience per point of damage, spawn density,
-- what was measured, the way there), not only the areas of the main route:
-- the Tower's cellars pay best from level 5 to 12 by its reckoning, and the
-- crypts of the Burial Grounds before that.
--
-- The way to an area is reckoned from the nearest waypoint of the act,
-- whether she has it yet or not (the maintainer's rule). One she lacks is
-- fetched on foot when the choice falls on its area: that walk is made once
-- and pays for all the levelling beyond it. Reckoned from the waypoints she
-- had, she stayed in the two crypts beside the Cold Plains at level 8,
-- because the Tower was eight levels' walk away.
-- After failed attempts she's only shopping for the next level. Price that
-- short trip from a usable waypoint. If none is known yet she still needs
-- the ordinary acquisition route to get one.
function all_farms(evaluation, owned)
  local level_info = evaluation and evaluation.level_info or game.level_info
  local from = {}
  for level = WORTH.first, WORTH.last do
    local info = level_info(level)
    if info and info.waypoint and (not owned or owned[level]) then
      from[level] = leveling.hops_from(level, evaluation)
    end
  end
  if owned and not next(from) then return all_farms(evaluation) end
  local candidates, via, onward = {}, {}, {}
  for level = WORTH.first, WORTH.last do
    local info = level_info(level)
    if not NOT_FARMED[level] and level ~= DEN and info and (info.monster_level or 0) > 0 then
      candidates[#candidates + 1] = level
      for wp, hops in pairs(from) do
        if hops[level] and (not onward[level] or hops[level] < onward[level]
          or (hops[level] == onward[level] and wp < via[level])) then
          via[level], onward[level] = wp, hops[level]
        end
      end
    end
  end
  if CIRCUIT then return CIRCUIT.farms(evaluation, candidates, via, onward, from) end -- (arm tower1011: pilot/circuit_driver.lua)
  return candidates, via, onward, from
end

-- With build.follow_pay the areas are not gated by level at all (the
-- maintainer's experiment): after the Den she is always where the optimizer
-- says a kill pays best, and what moves her on through the act is that an
-- area's pay falls off as she out-levels it. Once its best areas are cleared
-- a game is left for a new one when that pays more even so: everything is
-- back, she starts from town, and leaving and loading are charged as
-- NEW_GAME_HOPS more of travel (the maintainer's rule, in place of a flat
-- share of the fresh game's pay).
NEW_GAME_HOPS = 1
-- What she is doing, for builds with follow_pay: one answer, worked out in
-- one place from the character (level, what her attack does, what is cleared
-- in this game, where the waypoints are), and held until its area is cleared
-- or she gains a level. The planner asks here and nowhere else, and nothing
-- below it (how she gets there, whom she fights on the way) changes the
-- answer. Rules that each decided this for themselves, from where she stood
-- at the time, sent her back and forth between two waypoints four times in
-- a day.
--   area     where a kill pays best (lib/leveling)
--   via      the waypoint it is reached from, hers or not
--   refresh  set when a new game would pay more, its cost counted
--   progress set once an area of the next act pays more than anything a
--            fresh game of this one offers: then the act boss is what stands
--            between her and it, and the boss's level is the objective until
--            the boss is dead (the maintainer's rule; it is not gone back on)
-- The next act's areas are reckoned as NEXT_ACT.hops from a waypoint: its
-- layout cannot be read from this one.
NEXT_ACT = { first = 41, last = 74, hops = 2 }
-- Her means are part of the answer. Without a mana potion in hand or within
-- her gold she casts a dozen times and is left with her staff, which kills
-- where monsters are weak and nowhere else: sent to the Tower like that she
-- arrived dry, left the game for it, and did the same in the next one. So
-- while she is poor the choice is among areas whose monsters are at least
-- MEANS.below levels under her (MEANS.floor at the least; the maintainer's
-- figure): weak enough for the staff and a thin pool, near enough to her
-- level to go on paying experience. There chests are opened and what drops
-- is hers, until she can pay for MEANS.enough doses; poverty begins under
-- MEANS.short. The two figures are apart so that one potion bought does not
-- send her back to the Tower.
-- `below` and `floor` are the maintainer's (2026-11-12): five levels under
-- her, and never under "whatever lets her fight in cold plains, crypts,
-- and mausoleum", which is monster level 3 (the Cold Plains are 2, the
-- Burial Grounds' crypts 3). The floor was 1 at first, and a level-4
-- character was sent back to the Blood Moor after the Den and searched it
-- for 770 seconds, for coins.
MEANS = { below = 5, floor = 3, short = SUPPLY_LOW, enough = SUPPLY_OK }
-- Being poor changes how she fights, not where (the maintainer, 2026-11-14:
-- "broke mode is more of a mindset for me than a specific farm, and I don't
-- even consider monster levels differently"; "I never go out of my way to
-- farm money, I always do it as I level or progress"). Until then the choice
-- of area was held to monsters MEANS.below levels under her; those two
-- figures are kept above for the record and no longer used.
-- (What it is at the moment is kept in the store as `objective`, in words,
-- for whoever shows the run on screen: "Leveling: Catacombs Level 2".)
function PROGRESS.show(goal)
  set_flag('objective', goal and (goal.progress and 'Andariel: ' or 'Leveling: ') .. game.level_name(goal.area) or nil)
end

function PROGRESS.supply_deficit(fresh, healing)
  local held = stock.carried(fresh)
  -- Each emergency dose covers one slot. Replacing mana costs more than healing.
  local mana = math.min(held.rv, math.max(0, SUPPLY_LOW - held.mp))
  local hp, mp = held.hp + held.rv - mana, held.mp + mana
  local scrolls = spare_scrolls(held.tsc)
  local cost = math.max(0, (healing or 2) - hp) * HEALING_POTION_GOLD
    + math.max(0, SUPPLY_LOW - mp) * MANA_POTION_GOLD
    + (scrolls == 0 and SCROLL_GOLD or 0)
  return cost, scrolls, hp, mp
end

function PROGRESS.sale_value(m, me)
  local at = now()
  local elapsed = at - (m.data.supply_sale_at or -math.huge)
  if elapsed < 0 or elapsed >= CASH.check_ms then
    m.data.supply_sale_at, m.data.supply_sale_value = at, services.sale_value(me)
  end
  return m.data.supply_sale_value
end

function PROGRESS.supply_farm(m, me, kept, recover)
  local known = known_waypoints()
  if kept and kept.level == me.level and known[kept.via]
    and not (m.data.spent and m.data.spent[kept.area])
    and flag('farm_left') ~= kept.area .. ':' .. me.level then return kept end
  local evaluation = leveling.new_evaluation()
  local boss = evaluation.level_info(CATACOMBS_4)
  if not boss or not boss.monster_level or boss.monster_level <= 0 then return end
  local candidates, via = gold_farms(me, nil, evaluation, known)
  local eligible, direct, reach = {}, {}, {}
  for _, area in ipairs(candidates) do
    if area ~= 2 and area ~= CATACOMBS_4 and evaluation.level_info(area).monster_level < boss.monster_level
      and flag('farm_left') ~= area .. ':' .. me.level and not (m.data.spent and m.data.spent[area]) then
      local hops = leveling.hops_from(via[area], evaluation)
      if hops[area] then
        eligible[#eligible + 1] = area
        if area == via[area] then direct[#direct + 1] = area end
        reach[area] = 1 + hops[area]
      end
    end
  end
  if #eligible == 0 then return end
  -- A waypoint in the same area avoids another border crossing before a refill.
  if #direct > 0 and spare_scrolls(stock.carried().tsc) == 0 then eligible = direct end
  if recover then
    -- Saving and exiting can put her back at the same waypoint with the
    -- same empty belt. Prefer another reachable area until resupplied.
    local failed = build.check_boss_departure and flag('recovery_failed_area')
    if failed and #eligible > 1 then
      for i, area in ipairs(eligible) do
        if area == failed then
          table.remove(eligible, i)
          print('objective: alternate supply route after ' .. game.level_name(failed))
          break
        end
      end
    end
    -- After a supply failure, choose the least demanding reachable cohort first.
    local lightest, recovery = math.huge, {}
    for _, area in ipairs(eligible) do
      local level = evaluation.level_info(area).monster_level
      if level < lightest then lightest, recovery = level, {} end
      if level == lightest then recovery[#recovery + 1] = area end
    end
    eligible = recovery
  end
  local policy = combat.neural
  local power = policy and policy.cast_power and policy.cast_power(combat:known_skills()) or 0
  local area, why = leveling.choose(me, build, {candidates=eligible, spent=m.data.spent, hops=reach,
    context=leveling.context(me,build,power,game.players().configured)}, evaluation)
  if area then return {area=area, via=via[area], level=me.level, why=why} end
end

-- Keep the original objective while the farm executor uses the temporary goal.
function PORTAL.stage_boss_supplies(m, me)
  if m.data.boss_supply_stage then return 'decide', 'boss supply staging already active' end
  local cost, scrolls, hp, mp = PROGRESS.supply_deficit(true)
  local gold = stock.gold(me)
  if cost == 0 or gold >= cost or (not m.data.portal_return_unsafe and scrolls > 0) then return end
  local farm = PROGRESS.supply_farm(m, me)
  if not farm then return end
  if not build.andy_finish then SCOPE.refuse('boss_supply_stage', 'unfunded supply reserve after urgent boss portal') end
  m.data.boss_supply_stage = {farm=farm}
  m.data.farm_commit, m.data.town_done = nil, true
  trip:discard_leg_resume()
  print(string.format('andariel: supply staging via %s, %s, hp=%d mp=%d tp=%d gold=%d reserve_cost=%d',
    game.level_name(farm.via), farm.why, hp, mp, scrolls, gold, cost))
  return 'decide', 'unfunded supply reserve after urgent boss portal; stage for Andariel'
end

-- Run only when farm keeps control after reflexes. A failed shop visit needs
-- new positive affordability evidence before it can send her back again.
function PROGRESS.stage_refill(m, me, stage, cost, scrolls)
  local via = stage.farm.via
  if me.in_town or (me.area ~= stage.farm.area and me.area ~= via) then return end
  local gold = stock.gold(me)
  local sales = gold < cost and PROGRESS.sale_value(m, me) or nil
  local funds = gold + (sales or 0)
  if funds < cost then return end
  local by_waypoint = me.area == via and not wp_refused[TOWN] and known_waypoints()[via] and waypoint_spawn(via)
  if not by_waypoint and scrolls == 1 then cost = cost + SCROLL_GOLD end
  if funds < cost and sales == nil then funds = gold + PROGRESS.sale_value(m, me) end
  local surplus = funds - cost
  if surplus < 0 or surplus <= (stage.refill_surplus or -1) then return end
  if by_waypoint then
    stage.refill_surplus = surplus
    m.data.waypoint_to, m.data.town_done = TOWN, nil
    return 'take_waypoint', 'buy the Andariel supply reserve'
  end
  if scrolls > 0 then
    stage.refill_surplus = surplus
    m.data.portal_town_only, m.data.portal_passage = true, true
    return 'portal_heal', 'buy the Andariel supply reserve'
  end
  local route = not wp_refused[TOWN] and known_waypoints()[via] and travel.route(me.area, via)
  if route and #route == 1 then
    if trip.status ~= 'moving' or trip.target ~= via then trip:to(via) end
    if AVOID.tick_trip(m, 'farm') ~= 'failed' then return nil, nil, true end
  end
  return 'save_exit', 'Andariel reserve affordable but no way to town; restock next game'
end

function PORTAL.observe_boss_departure(m, me)
  if m.data.andariel_credit_refresh or m.data.andariel_supply_damaged then return false end
  local id = m.data.boss_id
  local boss = id and game.unit('monster', id)
  if boss then
    if boss.id ~= id or boss.class_id ~= ANDARIEL_CLASS or not boss.alive
      or (boss.area and boss.area ~= me.area) then return false end
    bot.observe_andariel_damage(m, boss)
  end
  return not m.data.andariel_supply_damaged and (not m.data.boss_engaged
    or (boss and boss.life_percent == 100))
end

function PROGRESS.farm_waypoint(in_town, foot_hops, via, onward_hops)
  local by_waypoint = via and 1 + (onward_hops or math.huge) or math.huge
  if not in_town and foot_hops ~= nil and foot_hops <= by_waypoint then return nil end
  return via
end

function PROGRESS.waypoint_anchor(route, known)
  if route then
    for index = #route, 1, -1 do
      local level = route[index].to
      if level ~= TOWN and known[level] then return level, #route - index end
    end
  end
end

-- A sale can interrupt a crossing. The portal preserves every hop beyond
-- the last known waypoint, even when its level is not the final goal.
function PROGRESS.return_after_sale(goal, origin)
  if not goal or goal.refresh or not origin then return false end
  if goal.area == origin then return true end
  local route = travel.route(TOWN, goal.area)
  if not route then return false end
  local known = known_waypoints()
  for i = #route, 1, -1 do
    local area = route[i].to
    if area == origin then return true end
    if known[area] then return false end
  end
  return false
end

function PROGRESS.acquisition_shortcut(me, anchor, left, walking_hops)
  return anchor and anchor ~= me.area and (me.in_town or (walking_hops and left + 2 <= walking_hops))
end

function PROGRESS.acquisition(m, me, area, via, from, afoot, edge_time, context)
  if not via or context.known[via] or area == me.area then return end
  local town_hops = me.in_town and afoot or leveling.cached_hops_from(TOWN)
  local town_route = leveling.route_witness(town_hops, via)
  local anchor, left = PROGRESS.waypoint_anchor(town_route, context.known)
  local entry, activation, block = 'walk_to_via', 'required', 'none'
  local legs, ignored = {}, {}
  local measured, directed, pooled, unpriced, fixed = 0, 0, 0, 0, 0
  local function unknown(kind, at)
    legs[#legs + 1] = string.format('%s@%d:unresolved', kind, at)
    ignored[#ignored + 1] = kind
  end
  local function optional_activation()
    unknown('optional_waypoint_access', via)
    unknown('optional_waypoint_activation', via)
  end
  local function walk(hops, destination, opportunistic)
    local route = leveling.route_witness(hops, destination)
    if not route then block = 'walk_witness_to_' .. destination; return end
    local passes_via
    for _, hop in ipairs(route) do
      local seconds, coverage = edge_time(hop.from, hop.to, hop.kind)
      if coverage == 'edge' then directed = directed + 1
      elseif coverage == 'kind' then pooled = pooled + 1
      else unpriced = unpriced + 1 end
      measured = measured + (seconds or 0)
      legs[#legs + 1] = string.format('walk(%d>%d:%s:%s)', hop.from, hop.to, hop.kind,
        seconds and string.format('%s=%.6f', coverage, seconds) or 'unpriced')
      if opportunistic and hop.to == via then passes_via = true; optional_activation() end
    end
    return true, passes_via
  end
  local function ride()
    unknown('waypoint_access', TOWN)
    fixed = leveling.fixed_route_time('waypoint', 1, anchor).seconds
    legs[#legs + 1] = string.format('known_waypoint_ride(%d>%d:prior=%.6f)', TOWN, anchor, fixed)
    ignored[#ignored + 1] = 'known_waypoint_ride'
  end
  local unavailable = m.data.no_wp == via or flag('no_wp.' .. via)
  local function straight_to_farm(hops, origin)
    if origin == via and not unavailable then optional_activation() end
    local _, passes_via = walk(hops, area, not unavailable)
    activation = unavailable and 'unavailable' or (origin == via or passes_via) and 'opportunistic' or 'not_on_route'
  end
  local onward = from[via]
  local use_via = PROGRESS.farm_waypoint(me.in_town, afoot[area], via, onward[area])
  if not use_via then
    entry = 'walk_to_farm'
    straight_to_farm(afoot, me.area)
  elseif unavailable then
    entry, activation = 'unavailable_via', 'unavailable'
    if me.in_town and anchor then ride(); walk(from[anchor], area)
    else walk(afoot, area) end
  elseif me.area == via then
    entry = 'at_via'
  else
    local shortcut = PROGRESS.acquisition_shortcut(me, anchor, left, afoot[via])
    local anchor_unknown
    if not town_hops and afoot[via] and afoot[via] >= 2 then
      for wp in pairs(context.known) do
        if wp ~= TOWN and wp ~= me.area then anchor_unknown = true; break end
      end
    end
    if not me.in_town and (shortcut or anchor_unknown) then
      -- A fresh farm entry clears farm_portal_tried. It still needs a carried scroll.
      if context.scroll == nil then context.scroll = services.portal_scrolls() > 0 end
      if context.scroll then
        if shortcut then
          entry = 'portal_then_ride'
          legs[#legs + 1] = string.format('portal(%d>%d:scroll_present,unresolved)', me.area, TOWN)
          ignored[#ignored + 1] = 'portal'
          unknown('restock_visit', TOWN)
        else
          entry, block = 'undetermined', 'town_route_witness'
        end
      end
    end
    if shortcut and (me.in_town or entry == 'portal_then_ride') then
      if me.in_town then entry = 'known_anchor_ride' end
      ride()
      local anchor_hops = from[anchor] or leveling.cached_hops_from(anchor)
      -- A ride returns through decide/farm entry, which chooses the family again at the anchor.
      if not anchor_hops then block = 'anchor_route_witness'
      elseif not PROGRESS.farm_waypoint(false, anchor_hops[area], via, onward[area]) then
        straight_to_farm(anchor_hops, anchor)
      else
        walk(anchor_hops, via)
      end
    elseif block == 'none' then
      walk(afoot, via)
    end
  end
  if activation == 'required' and block == 'none' then
    if via == area then
      -- Arriving at the farm settles travel even if its waypoint has yet to be opened.
      activation = 'opportunistic'
      optional_activation()
    else
      unknown('waypoint_access', via)
      unknown('waypoint_activation', via)
    end
    walk(onward, area)
  end
  -- A route through a required intermediate activation lacks access proof.
  local access_block = 'none'
  if activation == 'required' then access_block = 'intermediate_waypoint_unproved'
  -- The sync state can finish on failure. The read flag requires an observed town panel.
  elseif fixed > 0 and (not m.data.waypoints_synced or not flag('waypoints_read')
    or m.data.no_wp == TOWN or flag('no_wp.' .. TOWN)) then access_block = 'town_waypoint_unproved' end
  return {via=via, anchor=anchor, town_route=town_route ~= nil, entry=entry, activation=activation, block=block,
    access_block=access_block, admissible=use_via and not unavailable and not wp_refused[via]
      and block == 'none' and access_block == 'none', scroll=context.scroll, ignored=ignored, legs=legs,
    measured=measured, fixed=fixed, directed=directed, pooled=pooled, unpriced=unpriced}
end

function PROGRESS.log_acquisition(me, area, quote, comparison)
  if not quote then return end
  print(string.format('objective: waypoint_acquisition_shadow scope=completion_conditioned origin=%d area=%d via=%d anchor=%s town_route=%s entry=%s activation=%s block=%s scroll=%s supported_subtotal_s=%.6f measured_s=%.6f fixed_ride_s=%.6f directed_walks=%d kind_walks=%d unpriced_walks=%d legs=[%s] comparison=%s access_block=%s',
    me.area, area, quote.via, tostring(quote.anchor or 'none'), quote.town_route and 'witnessed' or 'unwitnessed',
    quote.entry, quote.activation, quote.block, quote.scroll == nil and 'unchecked' or quote.scroll and 'present' or 'absent',
    quote.measured + quote.fixed, quote.measured, quote.fixed, quote.directed, quote.pooled, quote.unpriced,
    table.concat(quote.legs, ';'), comparison, quote.access_block))
end

function PROGRESS.restart_access(me, candidates, via, from, afoot, evaluation)
  local access, known = {}, known_waypoints()
  local town_hops = me.area == TOWN and afoot or nil
  for _, level in ipairs(candidates) do
    local wp = via[level]
    if wp and access[wp] == nil then
      if known[wp] then
        access[wp] = {fixed = 1 + NEW_GAME_HOPS, walk = 0}
      else
        town_hops = town_hops or leveling.hops_from(TOWN,evaluation)
        local route = leveling.route_witness(town_hops,wp)
        if route then
          local anchor = PROGRESS.waypoint_anchor(route,known)
          local approach = anchor and (from[anchor] or leveling.hops_from(anchor,evaluation)) or town_hops
          if approach[wp] then
            access[wp] = {fixed = NEW_GAME_HOPS + (anchor and 1 or 0), walk = approach[wp], approach = approach}
          end
        end
        access[wp] = access[wp] or false
      end
    end
  end
  return access
end

function PROGRESS.route_times(me, candidates, via, from, afoot, edge_time, trial, access)
  local here, restart, missing = {}, {}, 0
  local executable, known = trial and {}, nil
  for _, level in ipairs(candidates) do
    local foot, waypoint
    if not me.in_town and afoot[level] then
      foot = leveling.route_time(afoot, level, edge_time, 'foot', 0)
      if not foot then missing = missing + 1 end
    end
    local wp = via[level]
    if wp then
      waypoint = leveling.route_time(from[wp], level, edge_time, 'waypoint', 1, wp)
      if not waypoint then missing = missing + 1 end
      local entry = access[wp]
      if entry then
        local quote = leveling.route_time(from[wp],level,edge_time,'restart',entry.fixed,wp)
        if quote and entry.approach then quote = leveling.add_route_time(quote,entry.approach,wp,edge_time) end
        restart[level] = quote
        if not quote then missing = missing + 1 end
      end
    end
    here[level] = foot and (not waypoint or foot.seconds <= waypoint.seconds) and foot or waypoint
    if executable then
      local ride = PROGRESS.farm_waypoint(me.in_town, afoot[level], wp, wp and from[wp][level])
      local quote = not ride and foot or nil
      -- shortcut: price rides only from town to an activated waypoint, until approach and acquisition are priced.
      if ride and me.in_town and waypoint then
        known = known or known_waypoints()
        if known[ride] then quote = waypoint end
      end
      if quote and quote.prior_hops == 0 then executable[level] = quote end
    end
  end
  return here, restart, missing, executable
end

function PROGRESS.log_route_time(comparison, area, score, timing)
  local function describe(level)
    if not level then return 'none' end
    local row = timing.rows[level]
    if not row then return 'area=' .. level .. ' quote=unavailable' end
    local q = row.quote
    return string.format('area=%d score=%.6f scale=%s stay_seconds=%g legacy_seconds=%d family=%s via=%s seconds=%.6f edge_hops=%d edge_sample_uses=%d kind_hops=%d kind_sample_uses=%d prior_hops=%d fixed_hops=%d',
      level, row.score, row.kind, row.stay, row.legacy_seconds, q.family, tostring(q.via or 'none'), q.seconds,
      q.edge_hops, q.edge_samples, q.kind_hops, q.kind_samples, q.prior_hops, q.fixed_hops)
  end
  print(string.format('objective: route_time_shadow scope=completion_conditioned comparison=%s legacy_score=%s legacy_area_quote={%s} timed_winner={%s} missing_candidates=%d',
    comparison, score and string.format('%.6f', score) or 'none', describe(area), describe(timing.best), timing.missing))
end

local function boss_route_reached_marsh(me)
  -- Keep the forward route after a reset, even if the Marsh waypoint had not opened.
  if flag('boss_route_started') then return true end
  local reached = me.area == BLACK_MARSH
  if not reached then
    local known = known_waypoints()
    for area in pairs(WAYPOINT_ANCHORS) do
      if known[area] then
        reached = true
        break
      end
    end
  end
  if reached then set_flag('boss_route_started', true) end
  return reached
end

local function carried_route_reserve(healing, mana, held)
  held = held or stock.carried()
  return held.tsc > 0 and held.hp + held.rv >= healing and held.mp + held.rv >= mana
    and held.hp + held.mp + held.rv >= healing + mana
end

local function map_point(point)
  return point and type(point.x) == 'number' and point.x >= 0 and point.x < 65536
    and type(point.y) == 'number' and point.y >= 0 and point.y < 65536
end

local function catacombs_onward()
  local ok, exits = pcall(map.exits, CATACOMBS_2)
  if not ok or type(exits) ~= 'table' then return end
  local onward
  for _, exit in ipairs(exits) do
    if exit.level == CATACOMBS_4 - 1 then
      if onward or exit.kind ~= 'warp' or not map_point(exit) then return end
      onward = exit
    end
  end
  return onward
end

-- Only carry the experience of a costly detour between matching floors.
-- Use the preset rather than the live object, whose id changes between games.
local function catacombs_layout(me, entry)
  if cat_waypoint_preset == nil then cat_waypoint_preset = waypoint_spawn(CATACOMBS_2) or false end
  local anchor = cat_waypoint_preset
  entry.onward = catacombs_onward()
  if not me.difficulty or not map_point(anchor) or not entry.onward then return end
  return table.concat({ me.difficulty, anchor.x, anchor.y, entry.onward.x, entry.onward.y }, ',')
end

local function catacombs_detour_worth_skipping(entry, waypoint)
  if not map_point(entry) or not map_point(waypoint) then return false end
  if entry.pricing then return nil end
  local sample = travel.leg_time_snapshot()
  if not sample then return false end
  local restart = 0
  for from = INNER_CLOISTER, CATACOMBS_1 do
    local to = from == INNER_CLOISTER and CATHEDRAL or from + 1
    local seconds, evidence = sample(from, to, from == INNER_CLOISTER and 'border' or 'warp')
    if evidence ~= 'edge' or not seconds or not (seconds > 0 and seconds < math.huge) then return false end
    restart = restart + seconds
  end
  local onward = entry.onward or catacombs_onward()
  if not onward then return false end
  if build.price_catacombs_walk and map.begin_detour then
    entry.pricing = waypoint_cost.new(waypoint, onward, restart, CATACOMBS_RUN_PACE)
    return nil
  end
  local extra = (world.distance(entry, waypoint) + world.distance(waypoint, onward)
    - world.distance(entry, onward)) / CATACOMBS_RUN_PACE
  if not (extra >= 0 and extra < math.huge) then return false end
  print(string.format('waypoint: Catacombs Level 2 detour %.1fs, measured walk from Inner Cloister %.1fs', extra, restart))
  return extra > restart
end

function PROGRESS.cancel_catacombs_quote(m)
  local entry = m.data.cat_waypoint_entry
  if entry and entry.pricing then
    entry.pricing:close()
    entry.pricing = nil
  end
end

function PROGRESS.price_catacombs(m)
  local entry = m.data.cat_waypoint_entry
  entry.skip = entry.pricing:step(map, charon.wall, bot.travel_deadline)
  if entry.skip ~= nil then entry.pricing = nil end
end

function PROGRESS.catacombs_waypoint(m, me)
  local goal, deferred = m.data.objective, m.data.cat_waypoint_deferred
  if build.value_catacombs_detour and me.area ~= CATACOMBS_2 then
    PROGRESS.cancel_catacombs_quote(m)
    m.data.cat_waypoint_entry = nil
  end
  if me.in_town or not goal or not goal.progress or goal.area ~= CATACOMBS_4
    or goal.via ~= CATACOMBS_2 or m.data.farm_area ~= goal.area
    or m.data.boss_supply_stage or m.data.farm_wp_walk
    or (me.area ~= CATACOMBS_2 and not (deferred and me.area == CATACOMBS_4 - 1)) then
    m.data.cat_waypoint_deferred, m.data.cat_waypoint_bypass = nil, nil
    return
  end
  local entry = m.data.cat_waypoint_entry
  if build.value_catacombs_detour and me.area == CATACOMBS_2 and not entry then
    entry = { x = me.x, y = me.y }
    if build.remember_interrupted_detour then
      entry.layout = catacombs_layout(me, entry)
      entry.interrupted = entry.layout and entry.layout == flag('interrupted_catacombs')
    end
    m.data.cat_waypoint_entry = entry
  end
  if entry then m.data.cat_waypoint_bypass = entry.interrupted or entry.direct end
  local known = known_waypoints()
  if known[CATACOMBS_2] then m.data.cat_waypoint_deferred = nil; return end
  local hop, mover = trip.hop, trip.mover
  if (hop and hop.from == me.area and hop.interacted_at)
    or (mover and mover.owns_object and mover:owns_object()) then return 'owned' end
  -- With an earlier anchor, pay the detour only if we need another
  -- approach. Keep that choice for as long as this entry stays current.
  if build.direct_first_pass and entry and not entry.direct and known[INNER_CLOISTER]
    and not flag('onward_once') then
    set_flag('onward_once', true)
    entry.direct, m.data.cat_waypoint_bypass = true, true
  end
  if m.data.cat_waypoint_bypass and known[INNER_CLOISTER] then
    -- Repeating a blocked excursion can consume the entire reserve. Keep
    -- the direct route through level 3 unless the waypoint is on our path.
    if me.area == CATACOMBS_2 then
      local nearby = nearby_waypoint(me, WAYPOINT.beside, true)
      if nearby then return nil, nearby end
      if not deferred then
        print(entry and entry.direct and 'waypoint: first approach, continue direct'
          or 'waypoint: interrupted detour, continue direct')
      end
      m.data.cat_waypoint_deferred = true
    end
    return 'defer'
  end
  local held = stock.carried()
  -- Use the healthy admission reserve only when committing to the detour.
  -- An advancing funded route need not reverse on an ordinary hit. The
  -- supervisor can still act on acute damage before this elective decision.
  local life_floor = build.retain_funded_catacombs_route and deferred and PORTAL_DANGER_LIFE or EARLY_FORWARD_LIFE
  if not known[INNER_CLOISTER] or me.life < me.max_life * life_floor
    or not carried_route_reserve(BOSS_HEALING, SUPPLY_LOW, held) or spare_scrolls(held.tsc) == 0
    or not combat:ground_clear(me) then
    m.data.cat_waypoint_deferred = nil
    return
  end
  if me.area == CATACOMBS_4 - 1 then return 'defer' end

  if entry and not map_point(me) then return end
  local live = world.nearest(game.units('object'), me, function(object)
    return object.waypoint and (not entry or map_point(object))
  end)
  if not live and cat_waypoint_preset == nil then cat_waypoint_preset = waypoint_spawn(CATACOMBS_2) or false end
  local waypoint = live or cat_waypoint_preset
  if not waypoint or (entry and not map_point(waypoint)) or world.distance(me, waypoint) <= WAYPOINT_NEAR then
    return nil, live and map.line_of_sight(me.x, me.y, live.x, live.y) and live or nil
  end
  if entry then
    if entry.skip == nil then entry.skip = catacombs_detour_worth_skipping(entry, waypoint) end
    if entry.pricing then return 'quote' end
    if not entry.skip then return end
  end
  if not deferred then print('waypoint: Catacombs Level 2 is a detour on the funded walk to Andariel') end
  m.data.cat_waypoint_deferred = true
  return 'defer'
end

local function headstart_ready(me, goal, reached_marsh, poor)
  -- Both P1 and P3 have worthwhile packs on the way through the Passage and Dark Wood.
  local opening = me.level < 6
  if not build.headstart_route or (opening and (me.level < 3 or (build.players ~= 3 and build.players ~= 1)))
    or (not reached_marsh and not me.in_town and not EARLY_FORWARD_AREAS[me.area]) then return false end
  local den = game.quest(QUEST_DEN)
  if not den or not den.completed then return false end

  -- Price supplies at each crossing. Spending them mid-leg calls for a refill,
  -- not a new farming target that gives up the portal back to this fight.
  local walking = not me.in_town and goal and goal.headstart_from ~= nil
  if walking and goal.headstart_from == me.area then return true end
  if opening and poor then return false end
  if not carried_route_reserve(opening and 2 or walking and BOSS_HEALING or POTIONS.hp,
    (opening or walking) and SUPPLY_LOW or SUPPLY_OK) then return false end
  if me.in_town then return not wp_refused[TOWN] and best_waypoint(CATACOMBS_2) ~= nil end
  if not reached_marsh and not known_waypoints()[COLD_PLAINS] then return false end
  return travel.route(me.area, CATACOMBS_2) ~= nil
end

local function xp_horizon(me)
  local den = game.quest(QUEST_DEN)
  if not den or not den.completed then return end
  local levels = require('pilot.economy').LEVELS
  local start, next_level = levels[me.level], levels[me.level + 1]
  local xp = me.experience
  if start and next_level and type(xp) == 'number' and xp >= start and xp < next_level then
    return next_level - xp, (next_level - xp) / (next_level - start)
  end
end

function objective(m, me, evaluation, entering_farm)
  if CIRCUIT then evaluation = CIRCUIT.objective(m, me, evaluation) end -- (arm tower1011: pilot/circuit_driver.lua)
  m.data.spent = m.data.spent or {}
  local goal = m.data.objective
  local doses = supplies(me)
  if doses < MEANS.short then m.data.poor = true elseif doses >= MEANS.enough then m.data.poor = nil end
  local poor = m.data.poor or false
  -- build.progress_level: short of that level only this act's areas are
  -- weighed, for levelling, and the boss is not her objective whatever the
  -- next act would pay; from that level it is progression or levelling as
  -- ever (the maintainer, 2026-11-15: "make it consider only act 1 areas for
  -- leveling until 12, then go back to the 'progression or level' dynamic
  -- that we had before"). The gate is the progression network's
  -- (lib/progression.lua): the build's level exactly, unless a training run
  -- moves it ("we struggle with andariel prior to level 12, so that's why we
  -- set the hard rule, but I'm open to trying anything", 2026-11-21).
  local short = require('lib.progression').short(me, build)
  if short and build.reserve_progress_gate then
    if flag('reserve_progress') then
      if progressing(me) then
        short = false
      else
        set_flag('reserve_progress', nil)
        set_flag('progress', nil)
        visit = new_visit()
        m.data.town_done, m.data.objective, goal = nil, nil, nil
      end
    elseif me.level >= 8 and not me.in_town and (flag('progress_fails.' .. me.level) or 0) == 0
      and carried_route_reserve(POTIONS.hp, SUPPLY_OK) and boss_route_reached_marsh(me) then
      local den, skills = game.quest(QUEST_DEN), combat:known_skills()
      local static = skills['Static Field']
      if den and den.completed and static and (static.base_level or 0) > 0 then
        set_flag('reserve_progress', true)
        short = false
        print('objective: early boss route has its carried reserve and Static Field')
      end
    end
  end
  if build.boss_route and not short and not flag('progress') then
    set_flag('progress', true)
    visit = new_visit()
    m.data.town_done, m.data.objective, goal = nil, nil, nil
    print('objective: level gate open; on to Andariel')
  end
  if progressing(me) and not short then
    if not build.andy_finish then SCOPE.refuse('andariel', 'progression: Andariel stands before the next act') end
    if not goal or goal.area ~= CATACOMBS_4 then
      trip:discard_leg_resume()
      local via = CATACOMBS_2
      if not build.boss_route then
        local _, waypoints = all_farms(evaluation or leveling.new_evaluation())
        via = waypoints[CATACOMBS_4]
      end
      goal = { area = CATACOMBS_4, via = via, level = me.level, progress = true,
        why = game.level_name(CATACOMBS_4) .. ': Andariel stands before the next act' }
      m.data.objective = goal
      PROGRESS.show(goal)
      print('objective: ' .. goal.why)
    end
    return goal
  end
  local reached_marsh = build.boss_route and short and boss_route_reached_marsh(me)
  if build.boss_route and short and flag('boss_route_setback_level') ~= me.level
    and not m.data.spent[CATACOMBS_2] and flag('farm_left') ~= CATACOMBS_2 .. ':' .. me.level then
    local usual = reached_marsh and me.level >= 7
    local headstart = not usual and headstart_ready(me, goal, reached_marsh, poor)
    if usual or headstart then
      if not goal or not goal.boss_route then
        trip:discard_leg_resume()
        goal = { area = CATACOMBS_2, via = CATACOMBS_2, level = me.level, boss_route = true,
          why = game.level_name(CATACOMBS_2) .. ': level on the way to Andariel' }
        m.data.objective = goal
        PROGRESS.show(goal)
        print('objective: ' .. goal.why .. (headstart and ' (funded early route)' or ''))
      end
      goal.level, goal.headstart_from = me.level, headstart and me.area or nil
      return goal
    end
  end
  -- progress_failed calls for one level before retrying, even when this
  -- build normally makes a long-term investment in a farming waypoint.
  local recovering = build.progress_by_waypoint and build.boss_route and flag('progress')
    and not short and not progressing(me)
  local horizon_enabled = recovering or (build.xp_horizon and build.boss_route and short)
  local cached = goal and not goal.boss_route and goal.level == me.level and goal.poor == poor
    and not m.data.spent[goal.area] and flag('farm_left') ~= goal.area .. ':' .. me.level
  if cached and (not horizon_enabled or goal.xp_origin == me.area
    and (not entering_farm or goal.xp_at == me.experience)) then return goal end
  local xp_needed, xp_fraction
  if horizon_enabled then xp_needed, xp_fraction = xp_horizon(me) end
  local reprice = cached and xp_needed ~= nil
  if cached and not reprice then return goal end
  if not reprice then trip:discard_leg_resume() end
  evaluation = evaluation or leveling.new_evaluation()
  local owned = recovering and known_waypoints() or nil
  local every, via, onward, from = all_farms(evaluation, owned)
  local afoot = leveling.hops_from(me.area, evaluation)
  local candidates, reach = {}, {}
  for _, level in ipairs(every) do
    if flag('farm_left') ~= level .. ':' .. me.level
      and not (short and level == CATACOMBS_4) then -- (the boss's own level is the boss)
      candidates[#candidates + 1] = level
      -- On foot from here, or one jump and the walk on from its waypoint.
      reach[level] = math.min(me.in_town and math.huge or afoot[level] or math.huge,
        via[level] and 1 + onward[level] or math.huge)
      if reach[level] == math.huge then reach[level] = nil end
    end
  end
  local policy = combat.neural
  local power = policy and policy.cast_power and policy.cast_power(combat:known_skills()) or 0
  local access = PROGRESS.restart_access(me,candidates,via,from,afoot,evaluation)
  local edge_time, sample_count = travel.leg_time_snapshot()
  local here_time, restart_time, missing_origins, executable
  if edge_time then
    -- Only a fresh decide -> farm transition may adopt the executable quote.
    local trial = entering_farm and store.get('bench.farm_route_time') == true
    here_time, restart_time, missing_origins, executable = PROGRESS.route_times(me, candidates, via, from, afoot, edge_time, trial, access)
  end
  local options = { candidates = candidates, spent = m.data.spent, hops = reach, cast = power > 0 and power or nil,
    context = leveling.context(me,build,power,game.players().configured), time_quotes = here_time,
    executable_quotes = executable, xp_horizon = xp_needed and { needed = xp_needed, fraction = xp_fraction } }
  local area, why, ranking, score, live_time = leveling.choose(me, build, options, evaluation)
  if not area then
    if reprice then trip:discard_leg_resume() end
    if live_time then PROGRESS.log_route_time('live', area, score, live_time) end
    m.data.objective = nil
    PROGRESS.show(nil)
    return nil
  end
  local fresh_area, _, _, fresh, fresh_time = leveling.choose(me, build, { candidates = candidates, hops = reach,
    cast = options.cast, context = options.context, time_quotes = here_time, xp_horizon = options.xp_horizon }, evaluation)
  -- A new game starts in town. To use an unactivated waypoint, first get there.
  local anew = {}
  for _, level in ipairs(candidates) do
    local entry = access[via[level]]
    if entry then anew[level] = entry.fixed + entry.walk + onward[level] end
  end
  local renewed_area, _, _, renewed, renewed_time = leveling.choose(me, build, { candidates = candidates, hops = anew,
    cast = options.cast, context = options.context, time_quotes = restart_time, xp_horizon = options.xp_horizon }, evaluation)
  -- Does the next act pay more by now?
  local beyond, far = {}, {}
  local next_quotes = edge_time and {}
  local next_quote = edge_time and leveling.fixed_route_time('next_act', NEXT_ACT.hops)
  for level = NEXT_ACT.first, NEXT_ACT.last do
    local info = evaluation.level_info(level)
    if info and (info.monster_level or 0) > 0 then
      beyond[#beyond + 1] = level
      far[level] = NEXT_ACT.hops
      if next_quotes then next_quotes[level] = next_quote end
    end
  end
  -- With an Act I player, map.exits rejects Act II levels before loading their layout.
  local next_area, _, _, next_score, next_time = leveling.choose(me, build, { candidates = beyond, hops = far,
    cast = options.cast, context = options.context, layout_unavailable = me.act == 0, time_quotes = next_quotes }, evaluation)
  local can_progress = not short and not flag('progress')
  local go_next = can_progress and next_area and fresh and next_score > fresh
  local refresh = renewed and score < renewed
  local acquisition
  if live_time then
    PROGRESS.log_route_time('live', area, score, live_time)
    PROGRESS.log_route_time('fresh', fresh_area, fresh, fresh_time)
    PROGRESS.log_route_time('restart', renewed_area, renewed, renewed_time)
    PROGRESS.log_route_time('next_act', next_area, next_score, next_time)
    local timed
    if missing_origins > 0 or live_time.missing + fresh_time.missing + renewed_time.missing + next_time.missing > 0 then
      timed = 'partial'
    elseif can_progress and next_time.score and fresh_time.score and next_time.score > fresh_time.score then
      timed = 'progress'
    elseif renewed_time.score and live_time.score < renewed_time.score then
      timed = 'restart'
    else timed = 'farm' end
    print(string.format('objective: route_time_shadow scope=completion_conditioned samples=%d missing_origins=%d legacy=%s timed=%s',
      sample_count, missing_origins, go_next and 'progress' or refresh and 'restart' or 'farm', timed))
    if entering_farm and not go_next and not refresh and not flag('gold_farm') then
      local shadow = live_time.best
      if via[area] or (shadow and via[shadow]) then
        local context = {known = known_waypoints()}
        acquisition = PROGRESS.acquisition(m, me, area, via[area], from, afoot, edge_time, context)
        PROGRESS.log_acquisition(me, area, acquisition, 'legacy')
        if shadow and shadow ~= area then
          local timed_acquisition = PROGRESS.acquisition(m, me, shadow, via[shadow], from, afoot, edge_time, context)
          PROGRESS.log_acquisition(me, shadow, timed_acquisition, 'timed')
        end
      end
    end
  end
  if go_next then
    if not build.andy_finish then SCOPE.refuse('andariel', 'progression: the next act pays more') end
    print(string.format('objective: %s in the next act pays %.1f against %.1f for the best of this one; on to Andariel',
      game.level_name(next_area), next_score, fresh))
    set_flag('progress', true)
    visit = new_visit() -- The next town visit can stock antidotes as soon as the boss is the objective.
    m.data.town_done = nil
    m.data.objective = nil
    return objective(m, me, evaluation)
  end
  -- A refreshed quote for the same stop keeps the route's owner and any resumable leg.
  if not reprice or goal.area ~= area or goal.via ~= via[area] then
    if reprice then trip:discard_leg_resume() end
    goal = { area = area, via = via[area], level = me.level, poor = poor }
  end
  goal.why, goal.ranking, goal.xp_origin = why, ranking, xp_needed and me.area or nil
  goal.xp_at = xp_needed and me.experience or nil
  goal.refresh = refresh and string.format('what is left pays %.1f against %.1f in a new game', score, renewed) or nil
  m.data.objective = goal
  PROGRESS.show(goal)
  print('objective: ' .. (poor and string.format('poor (%d mana doses in hand or within her gold), so the staff before a restock and chests opened: ',
      doses) or '')
    .. why .. (ranking ~= '' and ' (scores: ' .. ranking .. ')' or ''))
  local trial = not refresh and live_time and live_time.executable
  local baseline = trial and trial.rows[area]
  if baseline and trial.score > baseline.score then
    return goal, {area = trial.best, via = via[trial.best], baseline = baseline.quote, chosen = trial.rows[trial.best].quote}
  end
  if not baseline and trial and trial.best and acquisition and acquisition.admissible and acquisition.measured > 0 then
    local row = live_time.rows[area]
    if row then
      -- Give every omitted component zero seconds in this sampled-walk scenario.
      local optimistic = row.gain / (row.stay + acquisition.measured)
      if trial.score > optimistic then
        return goal, {area=trial.best, via=via[trial.best], chosen=trial.rows[trial.best].quote,
          acquisition=acquisition, baseline_score=optimistic, score=trial.score}
      end
    end
  end
  return goal
end

-- Poor, with the way out of it in her pack: what she carries that sells
-- counts as hers once it would pay for MEANS.enough doses, and then selling
-- it is what she does next. Counting gold alone, she searched the Blood
-- Moor for ten minutes at level 4 with 51 gold and two thousand in staves
-- and wands on her back. Returns the state that takes her to town, and why.
function cash_in(m, me)
  -- Out of room, she sells and comes back, poor or not (the maintainer,
  -- 2026-11-15: "if we run out of pack space, then we do the equip/sell
  -- loop and then continue what we're doing"). By portal only: a full pack
  -- is no reason to give up where she stands.
  local full = not me.in_town and 40 - loot_lib.used_cells() <= CASH.room and spare_scrolls() > 0
  if not m.data.poor and not full then return nil end
  local sales = PROGRESS.sale_value(m, me)
  if me.in_town then
    -- What a visit left unsold does not send her back for another.
    if m.data.town_done then m.data.cash_left = sales end
    return nil
  end
  if full and sales > (m.data.cash_left or 0) and sales >= CASH.least then
    m.data.cash_left = sales
    m.data.portal_town_only, m.data.portal_passage, m.data.portal_sell = true, true, true
    return 'portal_heal', string.format('her pack is full, with what sells for %d; a portal to town to sell it', sales)
  end
  if not m.data.poor or sales <= (m.data.cash_left or 0)
    or means(m, me) < MEANS.enough then return nil end
  m.data.cash_left = sales
  local why = string.format('poor with %d gold, carrying what sells for %d', stock.gold(me), sales)
  if spare_scrolls() > 0 then
    m.data.portal_town_only, m.data.portal_passage, m.data.portal_sell = true, true, true
    return 'portal_heal', why .. '; a portal to town to sell it'
  end
  local route = travel.route(me.area, TOWN)
  if route and #route <= 1 then return 'retreat', why .. '; to town to sell it' end
  return 'save_exit', why .. '; town is far, and a new game starts beside the shop'
end

-- The activated waypoint level on the town-to-goal route with the fewest hops left.
function best_waypoint(goal)
  local route = travel.route(TOWN, goal)
  if not route then return nil end
  return PROGRESS.waypoint_anchor(route, known_waypoints())
end

-- (strategy_logged: declared ahead in act1)
function optional_tower_choice(m, me)
  local onward = travel.route(6, CATACOMBS_4)
  local next_area = onward and onward[1] and onward[1].to
  if not next_area then return end -- existing main-route validation owns missing routes
  local known = known_waypoints()
  local inside = me.area >= 20 and me.area <= COUNTESS_CELLAR
  local reset = m.data.countess_done == true or m.data.countess_failed == true
  local tower_from = reset and (known[6] and 6 or TOWN) or me.area
  local tower_route = travel.route(tower_from, COUNTESS_CELLAR)
  local progress_route = travel.route(me.area, next_area)
  local progress_hops
  if known[6] and (inside or me.in_town) then progress_hops = 2
  elseif progress_route then progress_hops = #progress_route
  else return end
  local failures = flag('tower_failures') or 0
  local unavailable = me.level >= TOWER_MAX_LEVEL or failures >= TOWER_FAILURE_LIMIT or not tower_route
  local known_skills = combat:known_skills()
  local function learned(name)
    local skill = known_skills[name]
    return skill and (skill.base_level or 0) > 0 and (skill.level or 0) > 0 and skill.level or 0
  end
  local begun = flag('tower_started')
  local context = {level=me.level, bolt_rank=learned('Charged Bolt'), nova=learned('Frost Nova')>0,
    static=learned('Static Field')>0, first_clear=not flag('tower_cleared') and not quest_done(QUEST_TOWER),
    committed=inside and not m.data.countess_done and not m.data.countess_failed and not unavailable,
    tower_unavailable=not not unavailable, reset=reset, tower_hops=tower_route and #tower_route or 0,
    progress_hops=progress_hops, tower_value=leveling.prior(COUNTESS_CELLAR, build, me.level) or 0,
    progress_value=leveling.prior(next_area, build, me.level) or 0, failures=failures,
    tower_ms=begun and math.max(0, now()-begun) or 0}
  local action, scores = planner:choose(context)
  local signature = table.concat({action,me.level,context.bolt_rank,tostring(context.nova),tostring(context.static),
    tostring(context.first_clear),tostring(context.committed),tostring(reset),failures,context.tower_hops,progress_hops}, ':')
  if signature ~= strategy_logged then
    local function score(n) return n and string.format('%.2f', n) or 'illegal' end
    print(string.format('strategy %s: %s progress=%s tower=%s level=%d CB=%d nova=%s static=%s first=%s committed=%s time=%.1fs hops=%d/%d reset=%s failures=%d',
      planner.version, action, score(scores[1]), score(scores[2]), me.level, context.bolt_rank,
      tostring(context.nova), tostring(context.static), tostring(context.first_clear), tostring(context.committed),
      context.tower_ms/1000, context.tower_hops, progress_hops, tostring(reset), failures))
    strategy_logged = signature
  end
  if action == 'tower' then
    set_flag('tower_prep', true)
    if not begun then set_flag('tower_started', now()) end
  else
    set_flag('tower_prep_done', true)
    set_flag('tower_prep', nil)
  end
  return action
end

-- Where to go next, or nil and why when the character must level first.
-- (level_gate: declared ahead in act1) -- the character level the next area asks for, while we level up for it

function next_goal(me)
  if not quest_done(QUEST_DEN) then
    -- The sorceress needs her first skill, not a cleared Blood Moor.
    if me.level >= (build.den_level or 3) then return DEN end
    return nil, 'level ' .. me.level .. ' is low for the Den of Evil'
  end
  -- The next area on the way, from where the plan goes on: the activated
  -- waypoint nearest the goal when that is ahead of us (or we are in town).
  -- Asked from where she stood, a sorceress sent back to level up found the
  -- next hop easy, jumped ahead to the gated waypoint, and was sent back
  -- again, every two seconds.
  if build.follow_pay then
    level_gate = nil
    return nil, 'where a kill pays best'
  end
  local here = travel.route(me.area, CATACOMBS_4)
  local waypoint, hops_left = best_waypoint(CATACOMBS_4)
  local from = waypoint and (me.in_town or not here or hops_left < #here) and waypoint or me.area
  local route = from == me.area and here or travel.route(from, CATACOMBS_4)
  local ahead = route and route[1] and route[1].to
  local info = ahead and game.level_info(ahead)
  local gap = build.enter_gap -- builds without one walk on regardless
  if gap and info and (info.monster_level or 0) > me.level + gap then
    level_gate = info.monster_level - gap
    return nil, string.format('level %d is low for %s (monster level %d)', me.level,
      game.level_name(ahead), info.monster_level)
  end
  level_gate = nil
  return CATACOMBS_4
end

-- Whether leveling may stop. The gate is fixed where the plan met it: asking
-- again from the farm area would look at a different, easier next hop.
function level_ready(me)
  if not quest_done(QUEST_DEN) then return next_goal(me) end
  if build.follow_pay then return false end -- never done: the next area is chosen when this one is cleared
  return not level_gate or me.level >= level_gate
end


-- The next step toward a level: the waypoint from town, a waypoint ahead
-- from one she stands at when that saves the walk, or the next level on foot.
function PROGRESS.toward(m, me, goal)
  if me.in_town then
    local level = best_waypoint(goal)
    if level then
      m.data.waypoint_to = level
      return 'take_waypoint', 'waypoint to ' .. game.level_name(level)
    end
  end
  local route = travel.route(me.area, goal)
  if not route or #route == 0 then return 'failed', 'no route to ' .. game.level_name(goal) end
  -- Out in a level with an activated waypoint: jump ahead when a known
  -- waypoint is closer to the goal than walking from here. Reaching a far
  -- waypoint costs about a level's walk, so it must save two levels.
  if not me.in_town and known_waypoints()[me.area] then
    local level, hops = best_waypoint(goal)
    local spawn = waypoint_spawn(me.area)
    local saved = level and (#route - hops - 1) or 0
    if level and level ~= me.area and spawn and (saved >= 2 or (saved >= 1 and world.distance(me, spawn) < 60)) then
      m.data.waypoint_to = level
      return 'take_waypoint', 'waypoint ahead to ' .. game.level_name(level)
    end
  end
  trip:to(route[1].to)
  return 'travel', game.level_name(route[1].to)
end

end
