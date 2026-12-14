-- What the incumbent combat modules need from their surroundings: construction, the
-- hooks on shared libraries, the filters and reflexes, the players count, the opening's
-- restriction on what is fought.
--
-- Ported from game/act1.lua (lines 18-33, 283-358, 373-868, 1318-1536, and the two tick functions 5816-5829, 5843-5853, 5897-5908, 5967-6019, 6205-6223, 6291-6324) as it stood on 2026-11-23, without change of
-- behaviour (scripts/pilot/ADAPTER.md). The code runs with the pilot's state
-- table as its environment (pilot/state.lua): a name that was a chunk-level local
-- of act1 is a field of that table, shared by every pilot module.
return function(P)
setfenv(1, P)
local andariel = require 'lib.andariel'
action = require 'lib.action'
fsm = require 'lib.fsm'
builds = require 'lib.builds'
combat_lib = require 'lib.combat'
explore = require 'lib.explore'
leveling = require 'lib.leveling'
gear_lib = require 'lib.gear'
loot_lib = require 'lib.loot'
move = require 'lib.move'
services = require 'lib.services'
stamina = require 'lib.stamina'
stock = require 'lib.supplies'
strategy_lib = require 'lib.strategy'
travel = require 'lib.travel'
world = require 'lib.world'
value = require 'lib.value'
-- (`act1.build` in the store names a variant of the class's build to try:
-- see lib/builds. Whoever starts the run sets it; nothing here does.)
-- (pilot: the pilot's own arms are taken out of the string and laid over a copy of the build
-- here, at construction; with none named this is builds.for_class's own table. pilot/arms.lua)
build, arms_active = require('pilot.arms').resolve(builds, me0.class, store.get('act1.build'))
if build.variant then print('act1: build variant ' .. build.variant) end
combat = combat_lib.new(build, build.flow_combat and require('pilot.flowcombat').new(build.flow_combat) or nil)
if build.volley_yield then
  local landing, version = require('pilot.volley_yield').landing(combat.neural.volley_landing, store.get('train.volley_yield'))
  combat.neural.volley_landing = landing
  print('pilot: volley yield '..version)
end
POTION_KITE = build.potion_kite and require('pilot.potionkite').new() or nil
combat.neural.deferred_detours = map.begin_path ~= nil and charon.frame ~= nil and charon.wall ~= nil
planner = strategy_lib.new()
print('act1: combat controller neural ' .. combat.neural.version)
loot = loot_lib.new()
loot.reach_pickup = build.reach_loot
loot_lib.fund_den = build.fund_den and me0.class == 'sorceress' and me0.difficulty == 0
loot_lib.min_sale = build.loot_sale and build.loot_sale.min
loot_lib.gold_per_cell = build.loot_sale and build.loot_sale.per_cell
loot.can_walk = function(me) return not combat:holds_checked_leg(me) end
gather = loot_lib.new(30) -- wider sweep before leaving a level
containers = require('lib.containers').new(12)
-- A pack that is not worth the fight is gone around, not walked into: a town
-- portal out of one and a new game after it cost the whole walk again. An
-- elite whose pack would take ELITE_RISK of her life is remembered where it
-- was seen, and travel plans around that ground while a way round exists
-- that is not much longer (map.path's avoid option).
-- Ground that only a shooter reaches is another matter (the maintainer's
-- rule): she may walk through it, and slips past what shoots, but does not
-- stand and fight on it. Planned around like the rest, whole stretches of a
-- level were closed to her, and a level full of Quill Rats or archers was
-- hardly searched at all. Such a zone is marked `pass`.
--   sight     how far such packs are judged (pack_lethality sees this far)
--   melee, ranged  subtiles kept from one that must close in, and from one
--             that shoots. The first is for a host that cannot say how fast
--             the monster is: with that known the distance is its reach and
--             what it covers while she makes one cast (lib/neural_combat's
--             `blows`: 6.6 subtiles from a Ghost, 8 from a Blood Clan, twice
--             the run for one that is Extra Fast). The maintainer,
--             2026-11-15, of the twelve it was for every pack: "12 subtiles
--             seems a bit excessive for the speed of typical ghosts"; "set
--             distance by speed and the amount of time we need to cast a
--             spell"
--   ms        how long a pack out of sight is still taken to stand where it was
--   moved     a pack that has moved this far is planned around afresh
--   check_ms  how often the monsters in sight are judged
--   leave_ms  how long she tries to walk out of ground kept off before fighting where she is
--   step_ms   between the steps of that walk
--   cross_ms  how long she keeps to her route across a shooter's ground with
--             something upon her before she turns on it (a zone is crossed in four seconds)
--   replan_ms  least time between two plannings of a route for what packs
--             have done: a pack that shifts makes a way round worth it one
--             moment and not the next, and planned afresh each time the
--             route went round and through by turns, six times in nine seconds
AVOID = { sight = 30, melee = 12, ranged = 18, ms = 45000, moved = 6, check_ms = 400,
  leave_ms = 3000, step_ms = 300, cross_ms = 6000, replan_ms = 2500, pinned_ms = 3000 }
function avoid_zones()
  local me, t, zones = game.me(), charon.now(), {}
  for id, pack in pairs(avoided) do
    local unit = game.unit('monster', id)
    if pack.area ~= me.area or t - pack.at > AVOID.ms or (unit and unit.alive == false) then
      avoided[id] = nil
    else
      zones[#zones + 1] = pack
    end
  end
  return zones
end
-- The ground routes go around: not what a shooter merely reaches.
function solid_zones()
  local zones = {}
  for _, zone in ipairs(avoid_zones()) do
    if not zone.pass then zones[#zones + 1] = zone end
  end
  return zones
end

-- Town clears the list of visible packs. Two emergency departures from
-- the same stretch are still evidence when the next route begins at a
-- waypoint. Keep the cost and fallback rules of the ordinary detour.
local RECENT_EXITS = 8 -- bounded history, newest first when filling the route's spare slots
local ROUTE_ZONES = 64 -- native limit on one path request

function AVOID.remember_return(me, site)
  if site.game ~= charon.game_id() or site.player ~= me.id then return end
  local history = AVOID.exits or {}
  for _, previous in ipairs(history) do
    if previous.game == site.game and previous.player == site.player and previous.area == site.area
      and world.distance(site, previous) <= EMERGENCY_REACH then
      site.repeated, previous.repeated = true, true
    end
  end
  if #history == RECENT_EXITS then table.remove(history, 1) end
  history[#history + 1] = site
  AVOID.exits = history
  if site.repeated then
    print(string.format('travel: repeated unsafe waypoint return from %s at %.1f,%.1f',
      game.level_name(site.area), site.x, site.y))
  end
end

function AVOID.retry_zones(me, zones)
  local history = AVOID.exits
  if not history then return end
  local game_id = charon.game_id()
  for i = #history, 1, -1 do
    if #zones >= ROUTE_ZONES then break end
    local site = history[i]
    if site.repeated and site.game == game_id and site.player == me.id and site.area == me.area then
      zones[#zones + 1] = { x = site.x, y = site.y, radius = AVOID.ranged }
    end
  end
end

local function trip_zones()
  if not build.body_cost or not bot or not bot.data.objective or not bot.data.objective.progress then
    local zones = solid_zones()
    if AVOID.exits and bot and bot:is('farm') then AVOID.retry_zones(game.me(), zones) end
    return zones, build.avoid_cost
  end
  local zones = {}
  for _, unit in ipairs(combat:hostiles(game.me(), AVOID.sight)) do
    local contact = combat.neural.blows(unit)
    zones[#zones + 1] = { x = unit.x, y = unit.y, radius = contact }
  end
  return zones, build.body_cost
end
trip = travel.new({ avoid = trip_zones, async_routes = true, observe_legs = true })
-- Spell builds run on mana: buy mana potions first.
POTION_ORDER = build.mana_first and { 'mp', 'vps', 'hp', 'yps' } or { 'hp', 'vps', 'mp', 'yps' }
-- (visit: declared ahead in act1)
-- (explorer: declared ahead in act1)
-- What a town visit stocks up to. A town portal scroll comes before any
-- potion, before the Den as after it (the maintainer's rule): in the Den
-- town is a three-minute walk there and back without one. Left out before
-- the Den, she came home through a portal with 1,141 gold, bought sixteen
-- potions and went back with no scroll for the next time.
-- (unread: declared ahead in act1) -- forward: what she carries that is worth reading (see below)
local function potion_target()
  if flag('deep') or (build.balance_route_supplies and flag('progress')) then return DEEP_POTIONS end
  return POTIONS
end

function new_visit()
  local wanted = {}
  for kind, count in pairs(potion_target()) do wanted[kind] = count end
  if build.boss_scroll_reserve and flag('progress') then wanted.tsc = 2 end
  if build.travel_stamina or (build.travel_stamina_after_gate and flag('progress')) then wanted.vps = 2 end
  if build.route_stamina then
    if quest_done(QUEST_DEN) and not flag('deep') then wanted.vps = build.route_stamina end
    -- Keep the buying and selling limits consistent on short return trips.
    loot_lib.SUPPLIES.vps = math.max(4, wanted.vps)
  end
  -- Antidotes are for Andariel, once she is the objective, and for nothing
  -- else (the maintainer, 2026-11-15: "we should only buy antidotes when
  -- we're trying to progression kill andy, otherwise poison really isn't
  -- an issue"): two for her, and two more with a Rogue to keep alive, whose
  -- poison it is too. Bought from level 1, four cost a new character 160
  -- gold at level 4, two were sold back at half price on the next visit
  -- and one bought again: she went on with 1 gold and no scroll.
  wanted.yps = flag('progress') and (town.mercenary and town.mercenary() and 4 or 2) or 0
  loot_lib.SUPPLIES.yps = wanted.yps
  loot.reserve, gather.reserve = wanted, wanted
  -- A scroll of identify for each find she means to read.
  local me = game.me and game.me()
  wanted.isc = me and unread and #unread(me) or 0
  local next_visit = services.new(wanted, POTION_ORDER, build.repair_economy, build.lean_carry)
  if build.identify_on_demand then
    next_visit.readings_needed = function(player) return #unread(player) end
  end
  if (build.sell_spare_jewelry or loot_lib.fund_den) and store.get('pilot.autonomous') == true and me0.class == 'sorceress' then
    next_visit.spare_jewelry = function(player, held)
      local opening = loot_lib.fund_den and player.level <= 3 and not quest_done(QUEST_DEN)
      -- Do not liquidate equipped jewelry on a character supplied to the launcher.
      local fresh = player.name and store.get('campaign.created') == player.name
      if not (opening or fresh and build.sell_spare_jewelry and flag('progress'))
        or not outfit or stock.gold(player) >= restock_gold() then return end
      local best, price, base
      for _, item in ipairs(held) do
        if item.location == 'equipped' and (item.code == 'amu' or item.code == 'rin')
          and (not opening or loot_lib.found_here(item)) then
          base = base or outfit:sheet(player).base
          local quote = town.sell_value(item)
          local budget = opening and require('pilot.salvage').mana_budget(P, player, wanted, quote)
          if not opening and build.fund_return and player.difficulty == 0 then
            budget = require('pilot.salvage').refill_budget(P, player, wanted, quote, 40 - loot_lib.used_cells())
          end
          if quote and quote > (price or 0) and (not opening or budget)
            and outfit:spare_jewelry(item, base, budget) then
            best, price = item, quote
          end
        end
      end
      return best
    end
  end
  next_visit.keep_purchase_order = build.keep_purchase_order
  if build.repair_economy and (wanted.tsc or 0) > 0 then next_visit.scroll_replacement_price = SCROLL_GOLD end
  if build.balance_boss_supplies and (flag('progress')
    or build.balance_route_supplies and quest_done(QUEST_DEN)) then
    next_visit.base_potion_prices = { hp = HEALING_POTION_GOLD, mp = MANA_POTION_GOLD }
  end
  return next_visit
end
visit = new_visit()

-- Who is around, for the log lines that explain a retreat: "Dark Ranger x4, Bone Ash*".
function crowd(me)
  local counts, order = {}, {}
  for _, unit in ipairs(combat:hostiles(me, CLEAR_SIGHT)) do
    local name = (unit.name or '?') .. ((unit.unique or unit.superunique) and '*' or unit.champion and '+' or '')
    if not counts[name] then counts[name], order[#order + 1] = 0, name end
    counts[name] = counts[name] + 1
  end
  for i, name in ipairs(order) do order[i] = counts[name] > 1 and name .. ' x' .. counts[name] or name end
  return #order > 0 and table.concat(order, ', ') or 'nothing in sight'
end

-- What a kill pays at this character level (see WORTH), or false.
function usual_pay(me)
  local usual = level_pay[me.level]
  if usual ~= nil then return usual end
  local total, count, names = 0, 0, {}
  local function add(id)
    local area = value.area(id, build.element, me.level)
    if area and area.experience_per_damage > 0 then
      total, count = total + area.experience_per_damage, count + 1
      names[#names + 1] = game.level_name(id)
    end
  end
  for id = WORTH.first, WORTH.last do
    local info = game.level_info(id)
    local level = info and info.monster_level
    if level and level >= me.level - WORTH.below and level <= me.level + (build.enter_gap or 1) then add(id) end
  end
  if count == 0 then add(me.area) end -- nothing around her level: where she is must do
  usual = count > 0 and total / count or false
  level_pay[me.level] = usual
  if usual then
    print(string.format('act1: at level %d a kill pays %.3f experience per point of %s damage (%s)',
      me.level, usual, build.element, table.concat(names, ', ')))
  end
  return usual
end

-- The share of that which this monster pays, or nil when it cannot be judged.
function pay(me, unit)
  if not unit.class_id or not value.monster(unit.class_id) then return nil end
  local usual = usual_pay(me)
  if not usual then return nil end
  local _, _, per_damage = value.kill(unit, build.element, me.level)
  -- A unit's life counts the players setting; the areas' averages do not.
  return per_damage * value.players_life() / usual
end

-- What shoots is never worth it: it is gone around (see AVOID), and fought
-- only when it is upon her. Nor is anything that stands where a shooter
-- reaches, or on other ground kept off: a fight there is paid for in what
-- lands on her meanwhile, whatever the monster itself would pay.
function pays(me, unit)
  if value.shooter(unit) and not build.fight_shooters then return false end
  local share = pay(me, unit)
  return share == nil or share >= WORTH.share
end
-- Whether what has come within five subtiles of her is fought for being
-- there: only what pays (the maintainer, 2026-11-15: "the 'kill while
-- travelling' should probably only apply to stuff that's >= 0.9 and we
-- should just try to walk around < 0.9 unless they literally block the
-- path"; "trying to fight big heads expose a bigger problem in our previous
-- logic"). Until then anything upon her was fought, whatever it paid. A
-- Tainted pays a fifth of what a kill at her level does (it resists 60% of
-- her lightning), so it was left alone until it walked up to her, which it
-- always does, and then fought from inside its reach: thirty-seven chickens
-- in twelve runs were among them. What blocks her path is what stands on
-- the line she walks (AVOID.blocker, on the way) and what has held her
-- within its reach for AVOID.pinned_ms, wherever she is: a corner, a doorway.
-- (By what the kill pays alone: a shooter is not sought out whatever it
-- pays, but one that pays and is upon her is fought like the rest.)
-- Where a boss has to die, and so everything with her: the levels the rule
-- "kill everything" holds on. An act boss's level and no other (the
-- maintainer, 2026-11-15: "I had intended this rule to only be for act
-- bosses, not for all monsters with the 'boss' flag"): one line for each act
-- boss as the acts are added. Until then the Countess's cellar was one, and
-- she was walked up to an elite pack there that the rules for packs kept
-- her off.
AVOID.boss_levels = { [CATACOMBS_4] = true }
-- How far "everything" reaches there: sixteen tiles across, about the screen,
-- so eight tiles (forty subtiles) each way. It was sixteen subtiles at first,
-- a misreading of the maintainer's "16x16 area" (2026-11-15: "No not 16
-- subtiles, I meant 16 tiles, approximately the size of the screen").
AVOID.boss_sight = 40
function AVOID.near(me)
  return AVOID.boss_levels[me.area] and AVOID.boss_sight or 5
end
function AVOID.paying(me, unit)
  local share = pay(me, unit)
  return share == nil or share >= WORTH.share
end
function AVOID.upon(me, unit)
  if AVOID.paying(me, unit) then return true end
  -- On a boss's own level what comes at her is killed, whatever it pays
  -- (the maintainer, 2026-11-15, watching her at Andariel: "she's getting
  -- stuck against a wall, trapped by monsters we likely should have killed
  -- already, so when a boss is present we need to kill other monsters first,
  -- even if they're < 0.9 of the value, it'll have to be an exception").
  -- Walked away from, they follow her to the boss. And from farther off
  -- there (AVOID.near; "we should actively clear the boss level, the 'kill
  -- stuff' rule should be expanded to the 16x16 area instead of just 5x5
  -- when the 'kill everything' rule is in effect").
  if AVOID.boss_levels[me.area] then return true end
  local t = now()
  local held = AVOID.held
  if not held or t - held.last > 1000 or t < held.last then
    held = { since = t }
    AVOID.held = held
  end
  held.last = t
  return t - held.since > AVOID.pinned_ms
end

function worth(me, unit)
  if not pays(me, unit) then return false end
  if unit.x then
    for _, zone in ipairs(avoid_zones()) do
      if (unit.x - zone.x) ^ 2 + (unit.y - zone.y) ^ 2 <= zone.radius ^ 2 then return false end
    end
  end
  return true
end

-- Standing on ground a dangerous pack holds, with nothing upon her, she
-- walks straight out of it before anything else. With `shooters`, the same
-- for ground a shooter reaches, and whether or not something is upon her:
-- that is asked when she is about to fight there (the maintainer's rule:
-- one in range makes her dodge through any fight, and what is upon her
-- comes along when she steps out). True while she walks.
-- (Not on a boss's own level, where everything in sight is hers to kill
-- and nothing is kept off: there the fight took her up to an elite pack
-- and this took her out again, a subtile each way at the edge of its
-- ground, until the game was given up for want of gain. The maintainer,
-- 2026-11-15, watching her in the Countess's cellar: "she keeps walking
-- like 1 subtile NW/SE over and over". It came to light when a pack there
-- was first rated at a third of her life.)
function leave_reach(me, shooters)
  if AVOID.boss_levels[me.area] then return false end
  local leaving = shooters and leaving_pass or leaving_solid
  local worst, depth
  for _, zone in ipairs(avoid_zones()) do
    local inside = zone.radius - world.distance(me, zone)
    if (zone.pass or false) == (shooters or false) and inside > 0 and (not depth or inside > depth) then
      worst, depth = zone, inside
    end
  end
  if not worst or (not shooters and #combat:hostiles(me, 5) > 0) then
    leaving.since = nil
    return false
  end
  local t = now()
  leaving.since = leaving.since or t
  if t - leaving.since > AVOID.leave_ms then return false end -- no way out this way: deal with what is here
  if act.ready() and t - (leaving.stepped or 0) >= AVOID.step_ms then
    leaving.stepped = t
    local away = math.max(0.1, world.distance(me, worst))
    local x = me.x + (me.x - worst.x) / away * (depth + 4)
    local y = me.y + (me.y - worst.y) / away * (depth + 4)
    local intent = require('lib.intent') -- the record's label only
    intent.purpose, intent.step = 'avoid:leave zone', nil
    if act.move(math.floor(x), math.floor(y), stamina.walk(me)) == false then leaving.since = t - AVOID.leave_ms - 1 end
  end
  return true
end

-- On her way across ground a shooter reaches she keeps to her route with
-- something upon her, for AVOID.cross_ms: that is how she slips past. True
-- while she should walk on and not fight.
function cross_reach(me)
  local t, inside = now(), false
  for _, zone in ipairs(avoid_zones()) do
    if zone.pass and world.distance(me, zone) < zone.radius then inside = true; break end
  end
  if not inside or t - (crossing.asked or 0) > 2000 then crossing.since = nil end
  crossing.asked = t
  if not inside then return false end
  crossing.since = crossing.since or t
  return t - crossing.since <= AVOID.cross_ms
end

-- Whom to fight while levelling: what pays, and whatever is upon her. Held
-- where she stands (a step away accepted and not walked), all she can reach:
-- walking round it is not on offer. Asked to walk off again and again, she
-- stood 180 s a run between tries while what she would not fight hurt her.
function worth_filter(me)
  local pinned = combat:is_pinned(me)
  local through = route_through(false)
  return function(unit)
    local distance = world.distance(me, unit)
    -- A pack kept off that the search's route cannot go around is fought from range, on
    -- purpose, rather than walked into, if it pays: as travel_filter has it for the trip's.
    if through and avoided[unit.id] and not avoided[unit.id].pass and AVOID.paying(me, unit) then return true end
    return pinned and distance <= build.range or distance <= AVOID.near(me) and AVOID.upon(me, unit) or worth(me, unit)
  end
end

-- Whether the route she follows goes through kept-off ground for want of a way round (lib/move's
-- `through`, set when map.path was given the zones and could not avoid them): the trip's, and
-- while levelling the search's as well. Only the trip's was asked until 2026-11-24, when on seed
-- 201418 (Tower Cellar Level 2, game 3, f13234 to f20979) the search's route to the ground left,
-- planned `through` a Dark Archer pack it had no way round, took her a step into the pack's
-- ground and leave_reach walked her a step out: 590 search moves and 933 steps out in turn, no
-- subtile gained, until four minutes without gain ended the game.
function route_through(travelling)
  if trip.mover.through then return true end
  if travelling then return false end
  return explorer ~= nil and explorer.mover ~= nil and explorer.mover.through == true
end

-- Judges the elites in sight. True when there is something new to plan around.
function note_packs(me)
  local t = now()
  if t - avoid_checked < AVOID.check_ms then return false end
  avoid_checked = t
  local changed = false
  for _, unit in ipairs(combat:hostiles(me, AVOID.sight)) do
    -- Elites, and anything that shoots: a pack of Tainted is no elite, and
    -- its lightning took most of a level-11 life from across the room.
    local shooter = value.shooter(unit)
    if unit.x and (unit.unique or unit.champion or unit.minion or unit.superunique or shooter) then
      local known = avoided[unit.id]
      local risk, to_kill, to_die
      if not known then risk, to_kill, to_die = combat:pack_lethality(me, unit) end
      -- By what it pays alone: an elite is not kept off for standing on
      -- ground kept off, or every zone would grow by its neighbours.
      local poor = not known and not pays(me, unit)
      if known then
        known.at = t
        if world.distance(known, unit) >= AVOID.moved then
          known.x, known.y = unit.x, unit.y
          if not known.pass then changed = true end
        end
      elseif risk >= ELITE_RISK or poor or (shooter and not build.fight_shooters) then
        -- A shooter whose pack is no danger is passed, not gone around.
        local pass = shooter and risk < ELITE_RISK or nil
        -- (How far: by its pace and one cast, see AVOID.melee.)
        local blows = combat.neural and combat.neural.blows
        local reach = blows and select(2, blows(unit)) or AVOID.melee
        avoided[unit.id] = { x = unit.x, y = unit.y, radius = shooter and AVOID.ranged or reach,
          area = me.area, at = t, pass = pass }
        if not pass then changed = true end
        print(string.format('act1: keeping off %s%s at %.0f, by %.1f, modifiers %s (%s)', tostring(unit.name),
          shooter and ' (ranged)' or '', world.distance(me, unit), shooter and AVOID.ranged or reach,
          table.concat(unit.enchants or {}, ','), pass and 'what shoots is passed by, not fought'
            or risk < ELITE_RISK and poor and string.format('it pays %.0f%% of what a kill at her level does, resisting %d%% of %s',
              (pay(me, unit) or 0) * 100, value.resist(unit, build.element), build.element)
            or string.format('its pack would kill her in %s s, and she it in %s s',
              to_die and to_die < math.huge and string.format('%.1f', to_die) or 'no time she can reckon',
              to_kill and to_kill < math.huge and string.format('%.1f', to_kill) or 'more casts than she has mana for')))
      end
    end
  end
  return changed
end

-- Renews the leg in hand for what the packs in sight have done.
function replan_around(me)
  local changed = note_packs(me)
  local t = now()
  replanned.due = replanned.due or changed
  if not replanned.due or (t - replanned.at < AVOID.replan_ms and t >= replanned.at) then return end
  replanned.due, replanned.at = false, t
  trip:replan()
end

function AVOID.tick_trip(m, who)
  local status = trip:tick()
  if trip.mover.route_plan then return status end
  local state = status == 'moving' and (trip.mover.detour and 'around' or trip.mover.through and 'through') or nil
  if state and state ~= m.data.avoid_logged then
    print(state == 'around' and who .. ': going around what is kept off'
      or who .. ': no way around what is kept off; fighting it from range')
  end
  m.data.avoid_logged = state
  return status
end

-- What stands in her way on the route between levels: ahead of her on its
-- next leg, within nine subtiles and three and a half to a side. Gives a
-- function of a unit (near her way; ahead of her at all; on her way, within
-- two subtiles of the line she walks), or nil with no route in hand.
function AVOID.blocker(me)
  local path = trip.hop and trip.hop.from == me.area and trip.mover.path
  local onward = path and path[trip.mover.index or 1]
  if not onward then return nil end
  local dx, dy = onward.x - me.x, onward.y - me.y
  local length = math.sqrt(dx * dx + dy * dy)
  return function(unit)
    local forward = (unit.x - me.x) * dx + (unit.y - me.y) * dy
    local near = forward >= 0 and length > 0 and world.distance(me, unit) <= 9
    local aside = length > 0 and math.abs((unit.x - me.x) * dy - (unit.y - me.y) * dx) / length or math.huge
    return near and aside <= 3.5, forward >= 0, near and aside <= 2
  end
end
function AVOID.blocked(me)
  local blocks = AVOID.blocker(me)
  if not blocks then return false end
  for _, unit in ipairs(combat:hostiles(me, 9)) do
    local _, _, on = blocks(unit)
    if on then return true end
  end
  return false
end

function travel_filter(me)
  local blocks = AVOID.blocker(me)
  -- Once the boss is next, a stocked character can walk past packs that
  -- contribute neither supplies nor a clear route.
  local rushing = build.boss_sprint and blocks and bot and bot:is('farm')
    and bot.data.farm_area == CATACOMBS_4 and not bot.data.boss_supply_stage
    and progressing(me) and PROGRESS.supply_deficit() == 0
  local pack = not rushing and #combat:hostiles(me, 8) >= 4
  local pinned = combat:is_pinned(me)
  local leg = (build.pass_pursuers or build.keep_moving) and not pinned and not AVOID.boss_levels[me.area]
    and AVOID.forward_leg(me) and trip:dodge_heading(me)
  return function(unit)
    local distance = world.distance(me, unit)
    if pinned and distance <= build.range then return true end -- see worth_filter
    if leg and build.keep_moving and blocks then
      -- Only a body on the next leg interrupts an issued crossing. A lost
      -- request, pin, door, or end of the leg restores the normal selection.
      local _, _, on = blocks(unit)
      return on
    end
    if leg and build.pass_pursuers and combat.neural.outruns(me, unit, leg) then return false end
    -- (What stands in her way comes below; what is merely upon her and does
    -- not pay is walked away from: AVOID.upon.)
    if distance <= AVOID.near(me) and AVOID.upon(me, unit) then return true end
    if unit.id == combat.target_id and distance <= build.range and (unit.life_percent or 100) < 25 then return true end
    -- A pack kept off that the route cannot go around is fought from range,
    -- on purpose, rather than walked into, if it pays. Through one that does
    -- not she runs, and fights what stands on her line.
    if trip.mover.through and avoided[unit.id] and not avoided[unit.id].pass and AVOID.paying(me, unit) then return true end
    -- What stands in her way is fought before she walks into it, whatever
    -- it pays and whether or not it shoots (the maintainer, 2026-11-14:
    -- "she's not fighting monsters that are blocking her way while
    -- travelling (Afflicted type monsters in a doorway)"). Passed by like
    -- other shooters, Afflicted in a Catacombs doorway had her walk at
    -- them for the six seconds she keeps to her route, and she left by
    -- emergency portal three times in a minute.
    local beside, ahead, on
    if blocks then beside, ahead, on = blocks(unit) end
    if on then return true end
    if rushing then return false end
    if not worth(me, unit) then return false end
    -- Elites are worth several kills, but only where their pack is one we
    -- can stand in: Bone Ash's took half a level-12 life bar in two seconds.
    if (unit.unique or unit.superunique or unit.boss or unit.champion or unit.minion)
      and combat:pack_lethality(me, unit) < ELITE_RISK then return true end
    if blocks and not ahead then return false end
    -- Start fighting what is beside the way before travel walks into its reach.
    if beside then return true end
    return pack and distance <= 8
  end
end

-- Where she is going, for a dodge to step toward: the next point of the
-- route between levels, or of the search within one.
function passage_heading(me)
  local heading = trip:dodge_heading(me)
  if heading then return heading end
  if explorer and explorer.level == me.area then return explorer.mover:heading(me) end
end

-- Mana doses carried, plus (unless carried_only) those the gold on hand buys.
function supplies(me, carried_only)
  local count = stock.mana()
  if carried_only then return count end
  return count + math.floor(stock.gold(me) / MANA_POTION_GOLD)
end

function tower_descent_ready(me)
  return flag('tower_prep') and not flag('tower_prep_done')
    and me.area >= 20 and me.area <= COUNTESS_CELLAR
    and (supplies(me, true) >= 1 or ((me.max_mana or 0) > 0 and (me.mana or 0) >= me.max_mana * 0.5))
end

function early_forward_ready(me)
  if me.class ~= 'sorceress' or me.difficulty ~= 0 or me.level < 3 or me.level > 5
    or me.in_town or not EARLY_FORWARD_AREAS[me.area] or not quest_done(QUEST_DEN) or flag('tower_prep')
    or me.max_life <= 0 or me.life < me.max_life * EARLY_FORWARD_LIFE
    or (me.max_mana or 0) <= 0 or (me.mana or 0) < me.max_mana * EARLY_FORWARD_MANA then return false end
  local carried = stock.carried()
  return stock.mana() >= 1 and stock.healing() >= 1
    and carried.mp + carried.hp + carried.rv >= 2 -- one rejuvenation cannot cover both reserves
end

-- `kept`: the call that keeps the count by her gold. With such a build no
-- other call changes it: a state that set one player on entering, or the
-- hop-by-hop rule for the Tower, undid the count between every two steps.
function players(m, count, kept)
  if build.players_by_gold and not kept then return end
  if count == 1 then m.data.px_from, m.data.px_to = nil, nil end
  if type(game.players) ~= 'function' then error('PX requires a DLL with game.players and act.players') end
  local current = game.players()
  if not current.supported then
    if not m.data.px_unsupported then print('act1: PX inactive; player-count commands unsupported in this game') end
    m.data.px_unsupported = true
    return
  end
  if type(act.players) ~= 'function' then error('PX requires a DLL with act.players') end
  if current.configured == count then return true end
  if not act.players(count) then error('PX: player-count request failed for P' .. count) end
  local applied = game.players()
  if applied.configured ~= count or not applied.revision or not current.revision or applied.revision == current.revision then
    error('PX: player-count request was not acknowledged for P' .. count)
  end
  print('act1: PX set P' .. count)
  return true
end

local function den_entry_quote(m, me)
  local quote = m.data.den_entry_quote
  if not quote then return end
  if quest_done(QUEST_DEN) then
    m.data.den_entry_quote = nil
  elseif me.area == DEN then
    quote.entered = true
    return quote
  elseif quote.entered and me.in_town and m:is('portal_heal') and m.data.from_area == DEN
    and not m.data.portal_town_only then
    return quote -- a town visit can still return to this same Den
  elseif not quote.entered then
    if me.area == quote.from and trip.target == DEN and m:is('travel') then return quote end
    m.data.den_entry_quote = nil
  end
end

function travel_players(m, me)
  local quote = build.retain_den_entry_players and den_entry_quote(m, me)
  if not trip.target or me.area == trip.target then return end
  local hop = trip.hop
  local destination = hop and hop.from == me.area and hop.to
  if not destination then
    local route = travel.route(me.area, trip.target)
    destination = route and route[1] and route[1].to
  end
  local admit_den = build.retain_den_entry_players and trip.target == DEN and destination == DEN
    and me.class == 'sorceress' and me.difficulty == 0 and not build.den_spawn_players
    and not m.data.px_unsupported and not quest_done(QUEST_DEN)
  if not destination or (admit_den and quote)
    or (not admit_den and m.data.px_from == me.area and m.data.px_to == destination) then return end
  if destination == DEN and build.den_spawn_players and not quest_done(QUEST_DEN) then
    players(m, build.den_spawn_players, true)
    m.data.px_from, m.data.px_to = me.area, destination
    return
  end
  local xp = me.class == 'sorceress' and me.difficulty == 0
    and ((destination == DEN and me.level >= 2 and not quest_done(QUEST_DEN))
      or (destination >= 20 and destination < COUNTESS_CELLAR and flag('tower_prep') and me.level < TOWER_MAX_LEVEL))
  if xp then combat:observe_missiles(me) end
  local healing = stock.healing()
  local ready = xp and me.max_life > 0 and me.life >= me.max_life * 0.85
    and (me.max_mana or 0) > 0 and (me.mana or 0) >= me.max_mana * 0.75
    and healing >= 2 and supplies(me, true) >= SUPPLY_OK and services.portal_scrolls() > 0
    and #combat:hostiles(me, 12) == 0 and #(combat.missile_lanes or {}) == 0 and act.ready()
  local count = ready and 8 or 1
  local tower = destination >= 20 and destination < COUNTESS_CELLAR
  if tower and ready then
    local static = combat:known_skills()['Static Field']
    -- Supplies alone do not make early Tower packs economical at P8.
    if not static or (static.base_level or 0) <= 0 or (static.level or 0) <= 0 then count = 3 end
  end
  if tower then count = math.min(count, flag('tower_px_cap') or 8) end
  -- The ordinary by-gold rule suppresses travel requests. This Den quote owns its own admission.
  if players(m, count, admit_den) then
    if tower then tower_px_exposure = math.max(tower_px_exposure, count) end
    if admit_den then
      m.data.den_entry_quote = { from = me.area, count = count }
      print('act1: Den entry admitted at P' .. count)
    end
  end
  m.data.px_from, m.data.px_to = me.area, destination
end

-- Chests, urns and the like are opened for the gold in them, so only while
-- she cannot pay for a full restock: with the gold in hand each one is a
-- stop for nothing (the maintainer's rule).
function restock_gold()
  local wanted = potion_target()
  local scrolls = build.boss_scroll_reserve and flag('progress') and 2 or 1
  return wanted.mp * MANA_POTION_GOLD + wanted.hp * HEALING_POTION_GOLD + scrolls * SCROLL_GOLD
end
function broke(me)
  return stock.gold(me) < restock_gold()
end

-- The route supplies a preference, never clearance for a combat move.
function AVOID.forward_leg(me)
  local goal, hop, mover = bot.data.objective, trip.hop, trip.mover
  return bot:is('farm') and goal and (goal.boss_route or goal.progress)
    and bot.data.farm_area == goal.area and me.area ~= goal.area and not bot.data.boss_supply_stage
    and trip.status == 'moving' and hop and hop.from == me.area and not hop.interacted_at
    and not (mover.owns_object and mover:owns_object())
end

-- A click or a mover-owned interaction must still settle. Scope motion
-- evidence to the controller that would otherwise resume its approach.
function AVOID.transit_owner(me)
  if me.in_town then return end
  if bot:is('activate_waypoint') then
    local mover = bot.data.wp_mover
    if mover and not mover:owns_object() then return 'activate_waypoint' end
  elseif AVOID.forward_leg(me) then
    return 'farm'
  elseif bot:is('travel') and trip.status == 'moving' and trip.hop and trip.hop.from == me.area
      and not trip.hop.interacted_at and not trip.mover:owns_object() then
    return 'travel'
  end
end

-- Fight what threatens us, then pick up what is worth it. True when busy.
-- `worth`: this is levelling, not a place where everything must die.
local passage
local salvage = (build.fund_detours or loot_lib.fund_den) and require('pilot.salvage').new(P)
function reflexes(me, sight, worth, only, observe_loot)
  local bid
  local holding = combat.transit_held == true
  loot.radius = sight == TRAVEL_SIGHT and 6 or 12
  loot.valuable_radius = sight == TRAVEL_SIGHT and 12 or nil
  if not holding and loot:approach(me, function(item)
    if observe_loot then observe_loot(item) end
    if combat:loot_safe(me, item) then return true end
    if salvage then bid = salvage:consider(me, item, bid) end
    return false
  end) then return true end
  if bid and salvage:step(me, bid) then return true end
  local travelling = sight == TRAVEL_SIGHT
  local divert = build.run_around and travelling and not holding and not only and AVOID.forward_leg(me)
  if divert then
    passage = passage or require('pilot.passage').new()
    if passage:continue(me, combat, trip, bot.travel_deadline) then return true end
  end
  -- Not where everything must die, nor where the only way leads through (route_through).
  if not holding and (travelling or worth) and not route_through(travelling) and leave_reach(me) then return true end
  local accept = travelling and travel_filter(me) or worth and worth_filter(me) or nil
  -- `only`: the caller's own limit on what is fought, on top of that.
  if only then
    local usual = accept
    accept = function(unit) return only(unit) and (usual == nil or usual(unit)) end
  end
  -- On the way somewhere with nothing to fight with, keep moving: monsters
  -- are outrun, and leaving the game for mana cost the whole walk again.
  if travelling and not combat.melee_ok and combat:dry(me) then
    if combat.target_id then
      combat.target_id, combat.plan, combat.resting = nil, nil, false
    end
    return holding
  end
  if combat:threat(me, sight, accept) then
    if divert and passage:try(me, combat, trip, bot.travel_deadline) then return true end
    -- Not on ground a shooter reaches: on her way she walks on (unless
    -- something stands in that way), and where she is levelling she steps
    -- out of it first.
    if travelling and cross_reach(me) and not AVOID.blocked(me) then
      if combat.target_id then
        combat.target_id, combat.plan, combat.resting = nil, nil, false
      end
      return holding
    end
    if not holding and worth and not travelling and leave_reach(me, true) then return true end
    if travelling and build.fight_toward_exit and AVOID.forward_leg(me) then
      local mover = trip.mover
      local point = mover.status == 'moving' and not mover.replan_pending and not mover.door
        and mover.path and mover.path[mover.index]
      if point then combat.route_goal = {x=point.x+0.5, y=point.y+0.5} end
    end
    combat:fight(me, sight, accept)
    combat.route_goal = nil
    return true
  end
  -- Releasing a skipped target also releases any old mana-rest/evade state.
  if accept and combat.target_id then combat:disengage(game.unit('monster', combat.target_id)) end
  if holding then return true end
  -- Keep moving past skipped threats instead of stopping under their fire.
  if travelling and #combat:hostiles(me, sight) > 0 then return false end
  -- Opening a nearby container can fund the next potions; distant ones cost travel.
  containers.radius = sight == TRAVEL_SIGHT and 5 or 12
  local admit = not me.in_town and broke(me) and (sight ~= TRAVEL_SIGHT or supplies(me) < SUPPLY_OK)
  return containers:tick(me, admit) == 'opening'
end
function progressing(me)
  return flag('progress') and (flag('progress_fails.' .. me.level) or 0) < PROGRESS.tries or false
end
-- Waypoints on the boss route, ordered toward Catacombs 4. A ride refusal
-- applies for this game only. Measure permanent unlocks across restarts.
local RETURN_POINTS = { 3, 5, 6, 27, 29, 32, 35 }
local function retry_from(key, failures)
  local history, prior = game.waypoints(), flag(key .. '.anchor')
  local anchor, passed
  for _, level in ipairs(RETURN_POINTS) do
    if (history and history[level]) or flag('wp.' .. level) then
      anchor = level
      if level == prior then passed = true end
    end
  end
  if anchor and (not prior or passed) then set_flag(key .. '.anchor', anchor) end
  if failures > 0 and passed and anchor ~= prior then
    print(string.format('progress: new return waypoint %d since loss at %d, restart cost fell', anchor, prior))
    return 0
  end
  return failures
end
function progress_failed(me)
  if not progressing(me) then return end
  local key = 'progress_fails.' .. me.level
  local failures = flag(key) or 0
  if build.progress_by_waypoint then failures = retry_from(key, failures) end
  set_flag(key, failures + 1)
  if not progressing(me) then
    print(string.format('act1: %d chickens on the way to the boss at level %d; levelling until the next', PROGRESS.tries, me.level))
  end
end

-- The players setting, kept at all times once the Den is done (builds with
-- players_by_gold): on the way as well as where she levels, since what she
-- kills while travelling pays the same, and a level has spawned its monsters
-- by the time a count set on arrival would apply. Only a boss's level, and
-- the one that leads into it, is entered at one player. More players is
-- more experience from each monster for the same mana per point of it, and
-- more potions drunk, so the count follows her gold (the maintainer's rule),
-- by what a monster's life is at that count: at X players it has (X + 1) / 2
-- times its life at one, and X players is what she is set to once she could
-- pay for that many restocks. So one player with less than a restock and a
-- half in hand, two from there, one more for each half restock after, and
-- eight from four and a half (the maintainer, 2026-11-15: "4.5 restocks for
-- players 8 instead of 8 restocks", "to match monster HP"; until then one
-- more player for each whole restock, eight from seven). Each emergency portal
-- and each chicken out of a stint at more than one player takes one off, at
-- her present level, in every area whose monsters are at least the level of
-- those that caused it: it does nothing for the monsters she left, which
-- keep the life they spawned with, but what spawns next is lighter. (By
-- area alone the next area as hard would be met at full count again; by
-- character level alone the easy crypts would pay for the Tower's packs.)
PX = { most = 8, quiet = 12 }
local STONY_FIELD, UNDERGROUND_PASSAGE_1 = 4, 10
local FROST_LEVEL = 6 -- the sprint build unlocks Frost Nova here, ending the field XP leg
local function px_setbacks(me)
  local info = game.level_info(me.area)
  local down = 0
  for level = 1, info and info.monster_level or 0 do
    down = down + (flag('px_down.' .. me.level .. '.' .. level) or 0)
  end
  return down
end

function px_wanted(me)
  local count = math.max(1, math.min(math.floor(2 * stock.gold(me) / restock_gold() - 1), PX.most))
  local down = px_setbacks(me)
  return math.max(1, count - down), down
end
-- Called every tick out of town. The count moves only when what it rests on
-- does: her gold, her level, an escape, the monsters of the level she is in.
local BLACK_MARSH, TAMOE_HIGHLAND, MONASTERY_GATE = 6, 7, 26
function keep_players(m, me)
  if not build.players_by_gold or me.in_town then return end
  -- On the way to a boss nothing is being levelled: one player throughout
  -- (the maintainer's rule), and on her level in any case.
  -- (Once the act boss is the objective she is at one player for good, the
  -- levels she makes up after two chickens on the way included: the
  -- maintainer, 2026-11-15, "when we're in 'progression mode' we should
  -- probably always have it on players 1". Until then those stretches were
  -- at whatever her gold paid for, eight with the new scaling.)
  local boss = flag('progress') or me.area == CATACOMBS_4 or me.area == CATACOMBS_4 - 1
    or (me.area == RAVEN.area and RAVEN.due(me)) -- (Blood Raven's ground, while she is hers to kill)
  -- Before the Den is done: eight in the Blood Moor on the way out (see
  -- OPENING.moor_players), one everywhere else, the Den above all. On the
  -- way back in through the portal the Moor is at one again, or the Den's
  -- first rooms would spawn at eight.
  local outbound = build.den_marker and me.area == 2 and not m.data.opening_off
    and not known_waypoints()[COLD_PLAINS]
  -- (After the Den a build's `players` is the count, whatever her gold: the
  -- maintainer, 2026-11-15, after a day of the count by gold, "I think the
  -- players settings are just not working for us, let's make it fixed to
  -- players 1". That day she met the Tower's champion packs at four players,
  -- with twice and a half their life.)
  -- Poor (fewer than two mana doses in hand or within her gold: objective's
  -- MEANS), a build's `poor_players` is the count until she can pay for six
  -- again: at one player a kill is a third of the work at five for the same
  -- drops, so gold comes three times as fast for the experience, and what
  -- she meets hits as hard on less life. (Seed 2008 at five players,
  -- 2026-11-22: twenty games in a row of 30 to 70 s, each ended by "low life
  -- and no potions" with 49 gold.)
  local poor = build.poor_players and m.data.poor and quest_done(QUEST_DEN)
  local den_bound = me.area == DEN or me.area == 2 and trip.target == DEN and m.data.px_to == DEN
  local den_quote = build.retain_den_entry_players and den_entry_quote(m, me)
  local plains = m.data.plains_players and (me.area == COLD_PLAINS or me.area == 2 and trip.target == COLD_PLAINS)
  local normal_count = builds.players_at(build, me.level)
  if build.solo_after_den and quest_done(QUEST_DEN) then
    local early = build.field_players and me.level < FROST_LEVEL
      and (me.area <= STONY_FIELD or me.area == UNDERGROUND_PASSAGE_1)
    normal_count = early and build.field_players or 1
  end
  local wanted = boss and 1
    or not quest_done(QUEST_DEN) and (den_quote and den_quote.count or den_bound and build.den_spawn_players
      or plains and m.data.plains_players or build.den_players or outbound and OPENING.moor_players or 1)
    or poor and build.poor_players
    or normal_count or px_wanted(me)
  -- Keep the opening XP multiplier through Dark Wood. The remainder of
  -- the road to Andariel crosses tougher packs before the level gate.
  if build.solo_monastery_route and (me.area == BLACK_MARSH or me.area == TAMOE_HIGHLAND
    or me.area >= MONASTERY_GATE and me.area <= CATACOMBS_4) and quest_done(QUEST_DEN) then
    wanted = 1
  end
  local moor_cap = build.opening_moor_cap
  if moor_cap and wanted > moor_cap and me.area == 2 and m:is('opening_clear') and me.level >= OPENING.level then
    local first = combat:known_skills()[build.skills[1]]
    -- After the first spell, the remaining Moor kills are for supplies.
    if first and (first.base_level or 0) > 0 then wanted = moor_cap end
  end
  if build.adjust_fixed_players and normal_count and wanted > 1 and not poor and quest_done(QUEST_DEN) then
    wanted = flag('boss_route_p1') == me.level and 1 or math.max(1, wanted - px_setbacks(me))
  end
  local cap = build.passage_player_cap
  if cap and wanted > cap and build.progress_level and me.level < build.progress_level then
    -- The active warp can lower the count before entry. Keep it through the whole crossing.
    local hop = trip.hop
    local going = m:is('travel') or (m:is('farm') and m.data.farm_area and m.data.farm_area ~= me.area)
    local entering = me.area == STONY_FIELD and going and trip.status == 'moving' and hop
      and hop.from == me.area and hop.to == UNDERGROUND_PASSAGE_1 and hop.kind == 'warp'
    if me.area == UNDERGROUND_PASSAGE_1 or entering then
      local den = game.quest(QUEST_DEN)
      if den and den.completed then wanted = cap end
    end
  end
  -- Changed only between fights: what has spawned keeps the life it has.
  if game.players().configured ~= wanted and #combat:hostiles(me, PX.quiet) == 0 and act.ready() then
    players(m, wanted, true)
  end
end
-- A stint at more than one player that ended in an emergency.
function px_setback(me, why)
  local count = build.players_by_gold and game.players().configured or 1
  if count <= 1 then return end
  local info = game.level_info(me.area)
  local key = 'px_down.' .. me.level .. '.' .. (info and info.monster_level or 1)
  set_flag(key, (flag(key) or 0) + 1)
  print(string.format('act1: %s at %d players in %s; one fewer among monsters of level %d and up while she is level %d',
    why, count, game.level_name(me.area), info and info.monster_level or 1, me.level))
end

-- Before her first spell the way is cleared, not run: those kills are the
-- level the Den waits for.
function opening_sight(me)
  return build.den_marker and me.level < OPENING.level and not quest_done(QUEST_DEN)
    and (me.area == 2 or me.area == COLD_PLAINS) and CLEAR_SIGHT or TRAVEL_SIGHT
end

-- What she fights on the way out of town in the opening: see OPENING.tough.
function OPENING.only(m, me)
  if not (build.den_marker and (me.area == 2 or me.area == COLD_PLAINS) and not quest_done(QUEST_DEN)
    and not m.data.opening_off and not known_waypoints()[COLD_PLAINS]) then return nil end
  -- With her first spell she has what the fighting was for: from there to
  -- the waypoint only what is upon her is fought. Fighting on, one run made
  -- level 3 in the Blood Moor at 71 seconds and reached the Den at 3:06,
  -- 70 seconds of it clubbing Fallen at eight players with her pool spent;
  -- the runs under 4:30 all entered the Den by 1:45.
  if me.level >= OPENING.level then
    return function(unit) return world.distance(me, unit) <= 5 end
  end
  if me.area ~= 2 then return nil end
  local policy = combat.neural
  local power = policy and policy.cast_power and policy.cast_power(combat:known_skills()) or 0
  -- On this leg the pool is for spending: her first level refills it and
  -- the healer is on the route before the Den (lib/neural_combat's ration).
  -- Kept back, she clubbed Fallen at eight players, four blows to a kill
  -- that two or three casts make in half the time: 34 seconds of staff work
  -- in a crossing where it had been 17.
  -- (At eight players. At one her first level does not come on this leg,
  -- a Fallen dies to one blow of the staff, and the pool is what she has
  -- for the Cold Plains: the first run at one player crossed the Moor in 55
  -- seconds for five kills and 13 of her 35 mana, and was given up at level
  -- 1 among nine Fallen and a shaman on the way to the waypoint.)
  if (build.den_players or OPENING.moor_players) > 1 then combat.spend_at = now() end
  if power <= 0 then return nil end
  OPENING.judged = OPENING.judged or {}
  return function(unit)
    local life = value.life(unit)
    -- (Nor what shoots, light as it is: a Quill Rat is three casts and a walk through its spines.)
    local light = life <= OPENING.tough * power and not unit.ranged
    -- Once for each kind and verdict: what the players setting makes of it.
    local key = tostring(unit.class_id) .. (light and '+' or '-') .. math.floor(power)
    if unit.class_id and not OPENING.judged[key] then
      OPENING.judged[key] = true
      print(string.format('opening: %s has %.0f life at %.1f times its own, %.1f casts of %.1f: %s',
        tostring(unit.name), life, value.players_life(), life / power, power,
        light and 'fought' or unit.ranged and 'it shoots, left alone unless it is upon her'
          or 'left alone unless it is upon her'))
    end
    return world.distance(me, unit) <= 5 or light
  end
end

-- The Den's elite pack (Corpsefire and his zombies) is the one thing in it
-- she cannot club: it is fought from range (lib/neural_combat), and that
-- takes most of a pool. Found with less, it is left where it stands and the
-- rest of the Den cleared first, with the staff where that will do; the pool
-- fills meanwhile (a full one in two minutes, and at once with a level).
--   radius  ground around where the pack was last seen that is left alone
--   casts   it is hers once pool and potions pay for this many casts,
--   pool    or once the pool is this full, whichever is less,
--   low     and left again when she is down to this many casts with it alive
-- With nothing else left it is next, with what she has: she casts as her
-- pool comes back, kites between casts, and clubs a minion left alone when
-- she is dry (lib/neural_combat). Until 2026-11-14 she stood off for the
-- pool first, two minutes at most: 75 seconds once for a pool of ten casts
-- to kill one minion of 19 life with a cast in hand (the maintainer,
-- watching: "she just stood there for a long time just to regen mana and
-- then finished the last den monster... that's a huge problem"). The wait
-- dated from before she kited: sent in with six and eight casts she had
-- "kited the pack dry" and walked home hurt.
DEN_PACK = { radius = 14, casts = 10, pool = 0.9, low = 2 }
function DEN_PACK.member(unit) return unit.superunique or unit.unique or unit.champion or unit.minion end

-- Notes the pack where it is seen. True while it is being left for later.
function DEN_PACK.note(m, me)
  local pack = m.data.den_pack
  local count, x, y = 0, 0, 0
  for _, unit in ipairs(combat:hostiles(me, CLEAR_SIGHT)) do
    if unit.x and DEN_PACK.member(unit) then count, x, y = count + 1, x + unit.x, y + unit.y end
  end
  if count > 0 then
    if not pack or pack.gone then
      -- Lost from sight in the middle of the fight and met again, it is hers
      -- as it was while she has casts left for it. Noted afresh, it was put
      -- off again with six casts in hand, and she stood off a second time.
      pack = { radius = DEN_PACK.radius, held = pack and pack.was == false and false or nil }
      m.data.den_pack = pack
    end
    pack.x, pack.y = x / count, y / count
  elseif pack and not pack.gone and world.distance(me, pack) <= pack.radius then
    pack.gone, pack.was, pack.held = true, pack.held, false -- dead, or not where it was: met again, it is noted again
  end
  -- (With the rest of the Den searched there is nothing to leave it for:
  -- noted again after it moved, it was "left for later" once more, and she
  -- wandered three minutes while her pool came back.)
  if not pack or pack.gone or pack.last or m.data.den_rest_done then return false end
  local cost = combat.attack_mana or 3
  local have = me.mana + stock.mana_points(me)
  local ready = have >= math.min(DEN_PACK.casts * cost, DEN_PACK.pool * me.max_mana)
  if pack.held == nil or (pack.held and ready) or (not pack.held and have < DEN_PACK.low * cost) then
    if pack.held ~= not ready then
      pack.held = not ready
      print(string.format(pack.held and 'den: the elite pack at (%.0f,%.0f) is left for later (mana for %.0f casts)'
        or 'den: the elite pack at (%.0f,%.0f) is hers now (mana for %.0f casts)', pack.x, pack.y, have / cost))
    end
  end
  return pack.held
end

-- While it is left: the ground it stands on, for the search and its routes,
-- and what is fought meanwhile (what is upon her, and nothing of the pack).
function DEN_PACK.only(m, me)
  local pack = m.data.den_pack
  if not (pack and pack.held) then return nil end
  return function(unit)
    if world.distance(me, unit) <= 5 then return true end
    return not DEN_PACK.member(unit) and (unit.x - pack.x) ^ 2 + (unit.y - pack.y) ^ 2 > pack.radius ^ 2
  end
end
function DEN_PACK.explorer(m, reset)
  local function held() return m.data.den_pack and m.data.den_pack.held end
  local search = explore.new(DEN, reset, function() return held() and { m.data.den_pack } or {} end)
  search.accept = function(unit) return not (held() and DEN_PACK.member(unit)) end
  if build.remember_den then
    local hints = not reset and m.data.den_hints
    m.data.den_hints = search:remember(hints, charon.game_id(), game.me().id)
  end
  return search
end

------------------------------------------------------------------------------
-- The adapter's steps in the frame (ADAPTER.md section 1.1), each the incumbent's
-- own code from game/act1.lua's two `tick` functions, in the order game/pilot.lua
-- calls them. Teardown: nothing here outlives the Lua state; `ADAPTER.game_end`
-- settles what a game leaves open (act1's on_game_end, run on a normal world
-- teardown only, never on a reload).
------------------------------------------------------------------------------
ADAPTER = {}

-- W1-W5 (act1 6291-6300). Returns the planning deadline and what W7 compares against.
function ADAPTER.begin_frame()
  combat.transit_escape, combat.transit_held = nil, nil
  local neural = combat.neural
  local deadline = charon.wall and charon.wall() + 8 -- act1 6292: the planning window, 8 ms (under CHARON_DETERMINISTIC the script clock)
  -- Recovery can search an entire outdoor level for supplies. Share the
  -- planning window between choosing a patch and reaching it, including doors.
  local staging = bot:is('farm') and bot.data.boss_supply_stage
  if deadline and map.begin_explore and map.begin_path and (staging or store.get('bench.explore_frame') == true) then
    bot.explore_deadline = {deadline = deadline}
  else
    bot.explore_deadline = deadline and store.get('bench.async_explore') == true and deadline or nil
  end
  neural.deferred_forecast, neural.forecast_deadline = true, deadline
  neural.pending_forecast = nil
  -- Route searches get what is left of the planning window (at the default 256
  -- work units a frame, a trip stood up to 150 s waiting on one search).
  bot.travel_deadline = deadline
  trip.mover.route_deadline = bot.travel_deadline
  return deadline, explorer, bot.state
end

-- W6-W12 (act1 6302-6324): after the control tick. Native work only, no requests.
function ADAPTER.finish_frame(frame, deadline, previous_explorer, previous_state)
  local neural = combat.neural
  bot.watch_idle(frame)
  bot.explore_deadline = nil
  if previous_explorer and (previous_explorer ~= explorer or previous_state ~= bot.state) then
    if previous_explorer.choice_query then previous_explorer:cancel_choice() end
    local mover = previous_explorer.mover
    if mover and mover.async_doors then mover:release_route_job() end
  end
  local mover = explorer and explorer.mover
  if mover and mover.async_doors then
    mover.route_deadline = nil
    if explorer.choice_query or mover.route_plan or mover.door_mover then
      local me = game.ready() and game.me()
      if not me or not me.alive or me.area ~= explorer.level or bot:is('portal_heal') or bot:is('save_exit') then
        explorer:cancel_choice()
        mover:release_route_job()
      end
    end
  end
  trip.mover.route_deadline, bot.travel_deadline = nil, nil
  bot.advance_route_jobs(neural,deadline)
  local forecast_result,discarded
  if neural.pending_forecast then
    if bot:is('portal_heal') or bot:is('save_exit') or not game.ready() then
      neural.pending_forecast = nil
      discarded='campaign_preempted'
    else
      forecast_result=neural:resolve_forecast()
    end
  end
  if neural.forecast_admission then
    local admission=neural.forecast_admission
    neural.forecast_admission=nil
    require('lib.combat_forecast').report_admission(admission,forecast_result,discarded)
  end
  bot.farm_attempt_trace.flush(bot)
end

-- C1 (act1 5843-5847): the client is not ready.
function ADAPTER.not_ready()
  if POTION_KITE then POTION_KITE:reset('not_ready') end
  bot.data.recovery_encounter = nil
  trip:discard_leg_resume()
end

-- C2-C4 (act1 5849-5853): what the trace, the leg timing and the trip observe of her.
function ADAPTER.observe(me, frame, ms)
  if build.recovery_cast and me.mode == 4 then combat.neural:observe_hit(me) end
  bot.farm_attempt_trace.observe(bot, me, ms)
  trip:observe_leg(me, frame, ms)
  if bot.data.recovery_encounter then bot.check_recovery_encounter(me) end
  local plan = trip.mover.route_plan
  if plan and plan.area and plan.area ~= me.area then trip:release_plan() end
end

-- C16-C17 (act1 5897-5903)
function ADAPTER.mark(me)
  if me.area >= CATACOMBS_1 and me.area <= CATACOMBS_4 and not flag('deep') then set_flag('deep', true) end
  -- (Levelling: where she goes in the area she is levelling in, room by room.)
  if bot:is('farm') and not me.in_town and me.area == bot.data.farm_area then
    bot.note_room(me)
  elseif bot.trail and not bot:is('farm') and not bot:is('collect') then
    bot.rooms_summary()
  end
end

-- C19-C21 (act1 5905-5908)
function ADAPTER.players(me, protected)
  -- Reconcile before combat/loot/dodges can move across an open level border.
  if bot:is('travel') then travel_players(bot, me) end
  if not protected then bot.keep_players(bot, me) end
  if explorer then explorer:observe(me, combat:monsters()) end
end

-- C27 (act1 5967-6019): the campaign flags on `combat`, in the incumbent's order, after
-- upkeep has read last tick's. Returns broke_mode, which the recovery block reads.
function ADAPTER.flags(me)
  -- Early gold is scarce. Staff hits can bridge a mana shortage in easy areas
  -- until a town trip can buy a useful reserve or turn carried loot into one.
  local area = game.level_info(me.area)
  local easy = me.area == 2 or me.area == DEN or (area and area.monster_level <= 2)
  local funded = me.gold + (me.stash_gold or 0) >= 2 * MANA_POTION_GOLD
  if easy and not funded then funded = has_vendor_loot() end
  local den_retreat = bot:is('retreat') and bot.data.retreat_den and not quest_done(QUEST_DEN)
  -- Out of mana and broke, anywhere, the staff is tried before the game is
  -- given up (the maintainer's rule): there is nothing a trip to town could
  -- buy, and the policy still judges each fight by what it would cost her.
  local broke_dry = not funded and not has_vendor_loot()
  -- In broke mode (see MEANS) the staff always comes before a restock: she
  -- is there to earn, and a trip to town spends what she has not got.
  local broke_mode = bot.data.poor or false
  -- Town is a scroll away or it is not near: she does not walk there for
  -- mana. Without a scroll the staff is always hers to try, wherever she is.
  local town_near = spare_scrolls() > 0
  -- A sale pays for a refill only where we can reach Akara. Discard the
  -- previous pack's quote while the shop is changing its contents.
  if me.in_town then bot.data.supply_sale_at = nil end
  local budget = SUPPLY_OK * MANA_POTION_GOLD + SCROLL_GOLD
  local cash = stock.gold(me)
  local stocked_up = cash >= budget or (town_near and not me.in_town
    and cash + PROGRESS.sale_value(bot, me) >= budget)
  local melee_ok = easy and (not stocked_up or not town_near or den_retreat) or broke_dry or broke_mode or not town_near
  -- Poor, her last mana potions are kept for elites (lib/combat's ELITE_RESERVE).
  local den_cleared = me.area == DEN and bot:is('clear') and bot.data.den_pack and bot.data.den_pack.gone
  combat.elite_reserve = not stocked_up and not den_cleared
  -- At a build's `spend_players` or more the pool is for spending (act1 6001-6006).
  local spend = combat.build and combat.build.spend_players and game.players
    and (game.players().configured or 1) >= combat.build.spend_players or false
  combat.hold_mana = me.area == 2 and not spend
  if spend then combat.spend_at = charon.now() end
  if combat.melee_ok ~= melee_ok then
    print('act1: mana fallback ' .. (den_retreat and 'defensive melee on the walk home'
      or melee_ok and (broke_mode and 'staff hits: broke mode' or easy and 'staff hits in an easy area'
        or 'staff hits: dry and broke') or 'restock when dry'))
  end
  combat.melee_ok = melee_ok
  -- In the Den the pool is saved for its elite pack, until that is dead.
  combat.save_mana = not spend and combat.elite_reserve and bot:is('clear') and me.area == DEN or false
  return broke_mode
end

-- C39-C41 (act1 6205-6223): the dodge and the buff. True when either acted.
function ADAPTER.dodge_and_buff(me)
  if build.hold_transit_escape then combat.transit_escape = AVOID.transit_owner(me) end
  local prior = combat.ordinary_retreat
  if prior and prior.transit and prior.transit ~= combat.transit_escape then combat.ordinary_retreat = nil end
  local target, passage
  if bot:is('travel') then
    local accept = travel_filter(me)
    target = combat.target_id and game.unit('monster', combat.target_id)
    if target and combat.sight then combat.sight[target.id] = nil end
    -- Global avoidance should share an accepted fight target, not pick a new leash.
    if not (target and combat:usable(target) and world.distance(me, target) <= TRAVEL_SIGHT
      and accept(target) and (value.priority(target, me, combat.build.element) >= 0
        or world.distance(me, target) < 4)) then
      target = combat:threat(me, TRAVEL_SIGHT, accept)
    end
    if not target then passage = passage_heading end
  elseif bot:is('farm') and not combat.target_id then
    -- Searching a level or crossing it with nothing to fight: the same.
    passage = passage_heading
  end
  local retain_engagement = bot:is('clear') or bot:is('farm') or bot:is('countess') or bot:is('andariel')
  local boss_approach = build.hold_boss_approach_escape and bot:is('andariel') and me.area == CATACOMBS_4
  if boss_approach and bot.data.boss_engaged then
    local boss = bot.data.boss_id and game.unit('monster', bot.data.boss_id)
    boss_approach = not andariel.can_engage(me, boss)
  end
  local forward = build.hold_forward_escape and AVOID.forward_leg(me)
  if boss_approach or forward then
    if combat:dodge_with_retreat_owner(me, target, passage) then return true end
  else
    if combat.ordinary_retreat and combat.ordinary_retreat.approach_dodge then combat.ordinary_retreat = nil end
    local dodged = combat:dodge(me, target, passage, retain_engagement)
    if combat.transit_escape and prior and prior.transit and combat.ordinary_retreat == prior then
      combat.transit_held = combat:holds_clear_retreat(me)
    end
    if dodged then return true end
  end
  if build.prefer_boss_reentry_move then
    combat.reentry_frame = bot:is('andariel') and me.area == CATACOMBS_4
      and game.state('player', me.id, 102) and charon.frame() or nil
  end
  if build.prefer_boss_contact_reentry then
    combat.boss_contact_return = bot:is('andariel') and me.area == CATACOMBS_4 and bot.data.boss_return_landing or nil
  end
  if build.prefer_boss_spacing or build.wait_boss_pursuit or build.early_fire_bolt then
    combat.boss_spacing_frame = charon.frame()
    combat.boss_spacing_id = bot:is('andariel') and me.area == CATACOMBS_4
      and bot.data.boss_engaged and bot.data.boss_id or nil
    combat.deferred_boss_spacing_frame = bot.data.cat_waypoint_deferred and combat.boss_spacing_frame or nil
  end
  if not combat.transit_held and combat:buff(me) then return true end
  return false
end

-- act1 5816-5829 (on_game_end): the host calls this only on normal world teardown.
function ADAPTER.game_end()
  if POTION_KITE then POTION_KITE:reset('game_end') end
  bot.data.recovery_encounter = nil
  bot.farm_attempt_trace.teardown(bot)
  trip:release_plan('game_teardown')
  if explorer and explorer.choice_query then explorer:cancel_choice() end
  if combat.neural.deferred_detours then combat.neural:cancel_detour() end
  if combat.neural.deferred_escape then combat.neural:cancel_escape() end
  leveling.end_game()
  local request = bot.data.exit_request
  if bot:is('save_exit') and request and request.state == 'pending' then request:finish('done') end
  action.report()
  require('lib.combat_forecast').report()
  if combat.neural.stance then combat.neural.stance:report() end
end
end
