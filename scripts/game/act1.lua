-- Plays through Act 1 toward Andariel, speedrun style.
--
--   Game.exe -oogscript scripts\oog\campaign.lua -gamescript scripts\game\act1.lua
--
-- Plan, re-evaluated whenever a step finishes (so a fresh game resumes):
--   1. In town: heal and buy potions with the gold picked up (lib/services.lua).
--   2. After a death: walk back and recover the corpse.
--   3. Den of Evil once the build can take it (build.den_level): safe experience
--      plus a skill point from Akara, read back from the quest record.
--   4. Head along the map's known exits toward Catacombs Level 4, fighting what
--      is on or near the way and activating waypoints passed on the route.
--      From town, the waypoint closest to the goal saves the walk.
--   5. A strategy network chooses optional Tower preparation from level 5, capped at 11.
--      Otherwise farm only for the first skill or supplies, fighting useful packs en route.
--   6. Andariel: found from the level's preset spawns; done when the quest
--      record credits her kill.

local action = require 'lib.action'
local fsm = require 'lib.fsm'
local builds = require 'lib.builds'
local combat_lib = require 'lib.combat'
local explore = require 'lib.explore'
local leveling = require 'lib.leveling'
local gear_lib = require 'lib.gear'
local loot_lib = require 'lib.loot'
local move = require 'lib.move'
local services = require 'lib.services'
local stamina = require 'lib.stamina'
local stock = require 'lib.supplies'
local strategy_lib = require 'lib.strategy'
local travel = require 'lib.travel'
local world = require 'lib.world'
local value = require 'lib.value'

local TOWN, DEN, CATACOMBS_4 = 1, 8, 37
local COLD_PLAINS = 3 -- earn early recovery supplies on the main route after the Den
local ANDARIEL_CLASS = 156
local QUEST_DEN, QUEST_ANDARIEL = 1, 6
local QUEST_TOWER, COUNTESS_CELLAR = 5, 25 -- Forgotten Tower; Tower Cellar Level 5
local TOWER_PREP_START, TOWER_MAX_LEVEL = 5, 11 -- optional preparation starts at five; eleven is a hard ceiling
local TOWER_FAILURE_LIMIT = 3 -- a missing Countess must not restart preparation forever
local QUEST_RESPEC = 41      -- Akara's free reset, armed by the Den of Evil
local QUEST_SYNC_MS = 10000  -- reset if the client never receives a fresh quest record
local QUEST_RETRY_MS = 1000 -- allow a full record reply before retrying, at most three attempts
local QUEST_REOPEN_MS = 250 -- the native quest panel rejects reopening within 250 ms
-- Black Marsh, Outer Cloister, Jail 1 (a chicken in the Jail otherwise re-walks
-- the Barracks: two of them cost six minutes), Inner Cloister (its waypoint
-- stands at the way in from the Jail), Catacombs 2
local WAYPOINT_ANCHORS = { [6] = true, [27] = true, [29] = true, [32] = true, [35] = true }
local ANCHOR_WAYPOINT_MS, OPTIONAL_WAYPOINT_MS = 90000, 30000 -- restart anchors must survive nearby fights and long approaches
-- A waypoint she passes this close to and does not have is taken on the way,
-- wherever she is going and whatever she is doing: a few steps now against a
-- walk across the act later.
local WAYPOINT_NEAR = 25
local RECOVERY_WAYPOINT_MS = 45000 -- bound the early supply detour while avoiding repeated walks through the Moor
-- The opening (builds with den_marker). The scroll every character starts with
-- opens a town portal beside the Den's entrance; she fights on to the Cold
-- Plains waypoint, which brings level 2 and her first spell, rides it to town
-- and steps through the portal to clear the Den with both. Then a new game:
-- Akara, the shop, and the waypoint back to the Cold Plains, with no ground
-- walked twice.
--   reach      subtiles from the entrance at which the portal is opened
--   level      the level of her first spell: until it she fights everything in sight
--   tough      but on the way out nothing that would take more than this many
--              casts, unless it is upon her: at eight players a Blood Moor
--              zombie takes ten Fire Bolts or twenty blows, and Fallen are
--              the same experience for a quarter of either
--   clear_moor  with the portal standing by the Den the Blood Moor is
--              cleared until she is level 2 and stocked (`stock` mana
--              potions within her means: in hand, in gold, or in what her
--              pack sells for), or there is no more of it, before she
--              goes on to the Cold Plains and its waypoint; however long
--              that takes, and no mana potion is drunk there. The
--              maintainer, 2026-11-15: "let's change that to 'clear blood
--              moor until level 2 and stocked' instead of a full clear, if
--              that's all we really need to do". Until then, for five Den
--              runs, all of it was cleared: credited at 9:49 to 12:06
--              (entered at 6:55 to 9:18 at level 2 or 3 with 4 to 14 mana
--              potions), none lost. How it came to that (with the Moor at
--              one player: "we can probably just make a 'no mana potions in
--              the blood moor' since we can 1 or 2 shot stuff even with a
--              staff, and then have her just clear blood moor entirely, that
--              may give her enough wiggle room to not spend mana potions
--              early, and make some money for a head start on den... I know
--              our den time will drop drastically, but it might be worth
--              it"; then "do normal town stuff, and use the TP to go to den.
--              That's the opening"). Tried before that, the same day, and
--              withdrawn: on to the Cold Plains at level 1 to level there
--              (the first run was given up at level 1, 92 seconds in, among
--              nine Fallen and a shaman, and another chickened there); and
--              the Moor only until level 2 (of five runs four were
--              credited at 5:13 to 7:39 and one was given up at
--              Corpsefire's pack at level 2 with 24 gold and no potion, its
--              twelve casts spent and none of the pack dead). At eight
--              players none of it was needed: level 2 came a few Fallen in
--   stock      the mana potions that make her stocked for it: four (the
--              maintainer, of the ten of a restock it was first set to: "we
--              had a couple runs that entered den at 4 mana potions and did
--              fine, so why are we waiting for 10 potions?"). The run that
--              went in with four after a full clear of the Moor was
--              credited like the rest, its clear the slowest of the five
--              at 3:39
--   moor_players  the players setting in the Blood Moor on the way out (the
--              runner the maintainer watched: eight there, one for the Den).
--              Experience is four and a half times as much a kill, so her
--              first spell comes a handful of Fallen in, and more drops:
--              the gold and potions the Den is otherwise fought without.
--              One since 2026-11-15, with every other count (the maintainer,
--              of the players settings, "just not working for us, let's
--              make it fixed to players 1"; and of this one, "let's pin
--              that to players 1 also"); eight until then
--   waypoint_ms  time for the walk across the Cold Plains to its waypoint, fights included
local OPENING = { reach = 8, level = 2, tough = 3, clear_moor = true, stock = 4, moor_players = 1,
  waypoint_ms = 150000 }
local WAYPOINT_ABSENT_REACH, WAYPOINT_ABSENT_MS = 8, 2000 -- this close for this long without the object: it is not there
-- A waypoint, as two requests proved from the client (lib/action):
--   beside  how far off she clicks it from, in sight: the click is the
--           game's own (InteractWithUnit), which walks her up to it as a
--           player's click does. Five until 2026-11-15, nearer than the
--           ring of spots she was sent to when no path ended on the
--           waypoint's own subtile (eight off): from those she never clicked
--   clicks  how many clicks that open nothing she makes of it,
--   walk    her walking pace in subtiles a second, measured (lib/neural_combat's
--           KITE): what the last steps to it may take is their length at that
--   near    how near the spot the map gives counts as having come to it,
--           for the measurement of when the client is sent the object
--   stand   how far from it the cell she walks to may be (it fills its own)
local WAYPOINT = { beside = 12, clicks = 2, walk = 9.4, near = 12, stand = 3 }
-- The click: the game walks her the last steps and opens the panel. Proof:
-- the panel is open. A matching deferred interaction retains the request.
function WAYPOINT.click(wp)
  local away = world.distance(game.me(), wp)
  return action.new {
    name = 'open a waypoint',
    ready = function()
      if not game.unit('object', wp.id) then return false, 'the client no longer holds the waypoint' end
      return true
    end,
    send = function()
      local intent = require('lib.intent') -- the record's label only
      intent.purpose, intent.step = 'waypoint:click', nil
      act.interact(wp)
    end,
    done = function() return game.ui('waypoint') end,
    busy = function() return action.interacting(2, wp.id) end,
    limit = math.ceil(away / WAYPOINT.walk * 25) + 10,
    tries = WAYPOINT.clicks,
    seen = function()
      local me, unit = game.me(), game.unit('object', wp.id)
      return string.format('waypoint %s at (%d,%d) mode %s, she at (%.1f,%.1f) mode %s, %.1f away', tostring(wp.id), wp.x, wp.y,
        tostring(unit and unit.mode), me.x, me.y, tostring(me.mode), world.distance(me, wp))
    end,
  }
end
-- The ride: asked of the open panel, whose own list says whether the
-- waypoint is hers. Proof: she is in the other level.
function WAYPOINT.ride(to)
  return action.new {
    name = 'ride by waypoint',
    ready = function()
      if not game.ui('waypoint') then return false, 'no waypoint panel is open' end
      local history = game.waypoints()
      if history and not history[to] then return false, game.level_name(to) .. ' waypoint is not activated' end
      return true
    end,
    send = function() act.waypoint(to) end,
    done = function() return game.me().area == to end,
    seen = function()
      return string.format('asked for %s, she is in %s, the panel is %s', game.level_name(to), game.level_name(game.me().area),
        game.ui('waypoint') and 'open' or 'closed')
    end,
  }
end
local HIRE_MIN_GOLD = 300    -- a Normal Act 1 Rogue costs a few hundred
local ENTER_ABOVE = 1        -- resource farms stay near our level
-- Chicken: leave the game (instant, unlike a portal cast) when a fight turns.
local CHICKEN_CROWDED, CHICKEN_LOW = 0.25, 0.15 -- with 2+ monsters close / any monster near
-- A fight is left on a sudden loss only when another two seconds like the
-- last two would kill her: she has lost in them as much as she has left
-- (the maintainer, 2026-11-15: "I don't know why the bot is chickening so
-- much, I can do it without chickening every time"). Until then two rules
-- left sooner: a third of her life lost in two seconds ending under four
-- tenths, and any loss that, repeated, would end under 15%. Over that day's
-- runs they were 198 of 206 chickens, against one death: the second fired
-- 129 times, at 43% of her life on average after a fall of 35%, and in 114
-- of those the same again would have left her alive. With potions in her
-- belt, a chill to cast and a step away to take, half her life is not
-- where a fight is lost.
--   BURST_BELOW  in a boss fight, only under this much life (a new game
--                gives a boss her life back)
local BURST_BELOW = 0.40
local BURST_MS = 2000
local PORTAL_DANGER_LIFE, PORTAL_DANGER_LOSS = 0.60, 0.20 -- portal before damage reaches chicken thresholds
-- A fight the combat policy projects to end with this much of our life budget
-- is finished where we stand; leaving it for town hands the monsters the time.
local COMMIT_OUTLAST = 0.4
-- (No rule here waits because a boss is nearly dead. Until 2026-11-15 one
-- with less of her life left than a share of ours was "finished rather than
-- left", and one with a tenth left through everything but the lowest
-- chicken: with Andariel under 1% and no healing potion she stood at 45%
-- of her life, was at 22% a moment later and dead the next. The maintainer:
-- "if andy is at 2% then I have no idea why we didn't just try to town heal
-- and finish the fight"; "we shouldn't need a last ditch anything, it's not
-- safe". A boss keeps what she has lost while we are in town.)
-- In a boss fight life is bought back in town below this. Potions that are
-- not keeping up end in a chicken, and a new game gives the boss her life
-- back: Andariel was at 17% when a slide from 72% to 18% over fourteen
-- seconds, six healing potions deep, left the game. (At 0.4 a blow on the
-- way out took her from 50% to 28%, too little to open a portal on.)
local BOSS_PORTAL_LIFE = 0.5
-- The third emergency portal from one place is a new game instead. A portal
-- comes back to the pack that caused it: a lightning pack beside the Inner
-- Cloister waypoint sent her home seven times in ninety seconds, and the new
-- game that ended it had other monsters there.
local EMERGENCY_REACH, EMERGENCY_LIMIT = 30, 3
local PORTAL_ESCAPE_MS = 4000 -- an urgent outbound attempt must not become an endless fight
local UNSAFE_RETURN_HOPS = 1 -- walk at most this many levels to avoid returning through a contested portal
-- A boss left with her company in sight is rejoined on foot from this many
-- levels away: they gather at the portal while we are in town. Andariel was
-- at 25% when a portal opened beside her hall came back to five Afflicted,
-- five Dark Ones and their shamans: 68% of a full life in two seconds, a new
-- game, and her life back. Without the boss in sight the portal is the way
-- back as usual: the walk passes the same monsters and more besides.
local BOSS_RETURN_HOPS, BOSS_CROWD = 2, 2
local FROZEN_MS = 5000      -- unable to act this long: leave the game
local NO_GAIN_MS = 240000   -- no experience, gold, kill, new area or target damage this long: start a new game
local NOT_FARMED = { [1] = true, [38] = true, [39] = true } -- town, Tristram, Cow Level
-- Supplies: mana potions and rejuvenations carried plus those the gold buys.
-- Below SUPPLY_LOW pushing on is pointless (she runs dry before looting), so
-- she farms gold in an easy area near a waypoint until SUPPLY_OK is carried.
local SUPPLY_LOW, SUPPLY_OK = 2, 6 -- a resource detour needs an actual shortage
local EARLY_FORWARD_AREAS = { [3] = true, [4] = true, [10] = true, [5] = true } -- main route before Black Marsh
local EARLY_FORWARD_LIFE, EARLY_FORWARD_MANA = 0.85, 0.75 -- current resources can bridge one early travel reserve
local MANA_POTION_GOLD = 60
local HEALING_POTION_GOLD = 30 -- Normal Akara's minor healing potion
local SCROLL_GOLD = 100        -- a town portal scroll, with room to spare
local GOLD_FARM_BELOW = 3   -- gold farms have monsters at least this many levels below us
local FARM_DRY_MS = 90000   -- abandon a money sweep that cannot add one mana potion's budget
local TRAVEL_SIGHT = 12      -- worthwhile packs in reach; close threats always count
-- An elite pack is kept off when it would kill her in less than twice the
-- time she needs to kill it, both fought beside it (combat:pack_lethality:
-- her share of that race lost, a third at exactly twice). The margin is for
-- what the reckoning leaves out: blows that land together, what else walks
-- in. Until 2026-11-15 it was a pack that would take about four tenths of
-- her life in four seconds, whatever it took to kill (the maintainer: "Why
-- aren't we comparing 'time to die' to 'time to kill'?").
local ELITE_RISK = 1 / 3
-- What a fight pays is experience per point of damage her element gets
-- through (value.kill: resistance, an elite's life and experience, the level
-- penalty), which for a caster is experience per mana. The measure of good
-- and bad is what the monsters around her level pay: the average over the
-- act's areas whose monster level is within WORTH.below under hers and the
-- build's enter_gap over it (the current area alone would call everything
-- usual where everything is poor). A monster that pays less than WORTH.share
-- of that is not worth the mana: it is fought when it is upon her and left
-- alone otherwise, on the way and while levelling. Where everything must die
-- (the Den, a boss and her company) the rule does not apply. The share is
-- the maintainer's: nine tenths of the average, so that little below it is
-- fought (0.4 was "still too much"). For scale, a unique pays 1.25 of its
-- kind (five times the experience over four times the life), a champion 1,
-- a kind half resistant 0.5, a Lightning Enchanted unique 0.31.
local WORTH = { share = 0.9, below = 2, first = 2, last = 39 } -- first, last: the act's level ids outside town
local CLEAR_SIGHT = 24       -- fight everything this close while clearing or farming
local RETREAT_LIFE = 0.50   -- leave time to open a portal after the last healing potion
local RETREAT_MS = 60000   -- a blocked walk home must not replace a quick reset with endless combat
local DEN_RETREAT_MS = 150000 -- out of the Den a reset is not quick: it undoes the clear
local RECOVERED_LIFE, RECOVERED_MANA = 0.8, 0.5 -- a level gained on the walk home refills both: turn back
-- No stamina potions are bought (the maintainer, 2026-11-15: "don't buy
-- stamina potions, we don't really need them"): four a visit were 475 gold
-- of the 4,300 a run spent in its first half hour, which sold 3,600 of
-- loot. Those she finds are still kept and drunk (loot.SUPPLIES, lib/stamina).
local POTIONS = { hp = 4, mp = 10, vps = 0, yps = 2, tsc = 1 }
-- In the Catacombs the fights are paid for in life: twice the healing.
local DEEP_POTIONS = { hp = 8, mp = 10, vps = 0, yps = 2, tsc = 1 }
local CATACOMBS_1 = 34
local BOSS_HEALING = 3 -- healing doses to walk up to a boss with
local ADDS_SIGHT = 16 -- a boss's company this close is fought before the boss is singled out
-- Andariel is met back along the way in, not in her hall: she outruns her
-- company, which then arrives through the door a few at a time.
local LURE_BACK, LURE_MIN, LURE_MS = 30, 12, 6000 -- subtiles walked back; least worth walking; give up after
local TRAIL_STEP, TRAIL_POINTS = 4, 60 -- breadcrumbs of the approach

local me0 = game.me()
-- (`act1.build` in the store names a variant of the class's build to try:
-- see lib/builds. Whoever starts the run sets it; nothing here does.)
local build = builds.for_class(me0.class, store.get('act1.build'))
if build.variant then print('act1: build variant ' .. build.variant) end
local combat = combat_lib.new(build)
combat.neural.deferred_detours = map.begin_path ~= nil and charon.frame ~= nil and charon.wall ~= nil
local planner = strategy_lib.new()
print('act1: combat controller neural ' .. combat.neural.version)
local loot = loot_lib.new()
loot_lib.min_sale = build.loot_sale and build.loot_sale.min
loot_lib.gold_per_cell = build.loot_sale and build.loot_sale.per_cell
loot.can_walk = function(me) return not combat:holds_checked_leg(me) end
local gather = loot_lib.new(30) -- wider sweep before leaving a level
local containers = require('lib.containers').new(12)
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
local AVOID = { sight = 30, melee = 12, ranged = 18, ms = 45000, moved = 6, check_ms = 400,
  leave_ms = 3000, step_ms = 300, cross_ms = 6000, replan_ms = 2500, pinned_ms = 3000 }
local avoided, avoid_checked = {}, 0
local function avoid_zones()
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
local function solid_zones()
  local zones = {}
  for _, zone in ipairs(avoid_zones()) do
    if not zone.pass then zones[#zones + 1] = zone end
  end
  return zones
end

local trip = travel.new({ avoid = solid_zones, async_routes = true, observe_legs = true })
-- Spell builds run on mana: buy mana potions first.
local POTION_ORDER = build.mana_first and { 'mp', 'vps', 'hp', 'yps' } or { 'hp', 'vps', 'mp', 'yps' }
local visit
local explorer
local tower_px_exposure = 1 -- highest acknowledged Tower XP count this game; lowering does not unscale monsters
local started = charon.now()
local stall = { mark = nil, since = charon.now(), count = 0 }

local function key(name) return 'act1.' .. me0.name .. '.' .. name end
local function flag(name) return store.get(key(name)) end
local function set_flag(name, value) store.set(key(name), value) end
local function now() return charon.now() end

local function quest_done(id)
  local q = game.quest(id)
  return q and (q.completed or q.reward_pending) or false
end

-- What a town visit stocks up to. A town portal scroll comes before any
-- potion, before the Den as after it (the maintainer's rule): in the Den
-- town is a three-minute walk there and back without one. Left out before
-- the Den, she came home through a portal with 1,141 gold, bought sixteen
-- potions and went back with no scroll for the next time.
local unread -- forward: what she carries that is worth reading (see below)
local function new_visit()
  local wanted = {}
  for kind, count in pairs(flag('deep') and DEEP_POTIONS or POTIONS) do wanted[kind] = count end
  -- Antidotes are for Andariel, once she is the objective, and for nothing
  -- else (the maintainer, 2026-11-15: "we should only buy antidotes when
  -- we're trying to progression kill andy, otherwise poison really isn't
  -- an issue"): two for her, and two more with a Rogue to keep alive, whose
  -- poison it is too. Bought from level 1, four cost a new character 160
  -- gold at level 4, two were sold back at half price on the next visit
  -- and one bought again: she went on with 1 gold and no scroll.
  wanted.yps = flag('progress') and (town.mercenary and town.mercenary() and 4 or 2) or 0
  loot_lib.SUPPLIES.yps = wanted.yps
  -- A scroll of identify for each find she means to read.
  local me = game.me and game.me()
  wanted.isc = me and unread and #unread(me) or 0
  return services.new(wanted, POTION_ORDER)
end
visit = new_visit()

-- Who is around, for the log lines that explain a retreat: "Dark Ranger x4, Bone Ash*".
local function crowd(me)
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
local level_pay = {}
local function usual_pay(me)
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
local function pay(me, unit)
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
local function pays(me, unit)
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

local function worth(me, unit)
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
local leaving_solid, leaving_pass = {}, {}
local function leave_reach(me, shooters)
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
local crossing = {}
local function cross_reach(me)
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
local function worth_filter(me)
  local pinned = combat:is_pinned(me)
  return function(unit)
    local distance = world.distance(me, unit)
    return pinned and distance <= build.range or distance <= AVOID.near(me) and AVOID.upon(me, unit) or worth(me, unit)
  end
end

-- Judges the elites in sight. True when there is something new to plan around.
local function note_packs(me)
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
local replanned = { at = 0 }
local function replan_around(me)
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

local function travel_filter(me)
  local pack = #combat:hostiles(me, 8) >= 4
  local blocks = AVOID.blocker(me)
  local pinned = combat:is_pinned(me)
  return function(unit)
    local distance = world.distance(me, unit)
    if pinned and distance <= build.range then return true end -- see worth_filter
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
local function passage_heading(me)
  local heading = trip:dodge_heading(me)
  if heading then return heading end
  if explorer and explorer.level == me.area then return explorer.mover:heading(me) end
end

-- Mana doses carried, plus (unless carried_only) those the gold on hand buys.
local function supplies(me, carried_only)
  local count = stock.mana()
  if carried_only then return count end
  return count + math.floor(stock.gold(me) / MANA_POTION_GOLD)
end

local function tower_descent_ready(me)
  return flag('tower_prep') and not flag('tower_prep_done')
    and me.area >= 20 and me.area <= COUNTESS_CELLAR
    and (supplies(me, true) >= 1 or ((me.max_mana or 0) > 0 and (me.mana or 0) >= me.max_mana * 0.5))
end

local function early_forward_ready(me)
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
local function players(m, count, kept)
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

local function travel_players(m, me)
  if not trip.target or me.area == trip.target then return end
  local hop = trip.hop
  local destination = hop and hop.from == me.area and hop.to
  if not destination then
    local route = travel.route(me.area, trip.target)
    destination = route and route[1] and route[1].to
  end
  if not destination or (m.data.px_from == me.area and m.data.px_to == destination) then return end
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
  if players(m, count) and tower then tower_px_exposure = math.max(tower_px_exposure, count) end
  m.data.px_from, m.data.px_to = me.area, destination
end

-- Chests, urns and the like are opened for the gold in them, so only while
-- she cannot pay for a full restock: with the gold in hand each one is a
-- stop for nothing (the maintainer's rule).
local function restock_gold()
  local wanted = flag('deep') and DEEP_POTIONS or POTIONS
  return wanted.mp * MANA_POTION_GOLD + wanted.hp * HEALING_POTION_GOLD + SCROLL_GOLD
end
local function broke(me)
  return stock.gold(me) < restock_gold()
end

-- Fight what threatens us, then pick up what is worth it. True when busy.
-- `worth`: this is levelling, not a place where everything must die.
local function reflexes(me, sight, worth, only)
  loot.radius = sight == TRAVEL_SIGHT and 6 or 12
  loot.valuable_radius = sight == TRAVEL_SIGHT and 12 or nil
  if loot:approach(me, function(item) return combat:loot_safe(me, item) end) then return true end
  local travelling = sight == TRAVEL_SIGHT
  -- Not where everything must die, nor where the only way leads through.
  if (travelling or worth) and not trip.mover.through and leave_reach(me) then return true end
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
    return false
  end
  if combat:threat(me, sight, accept) then
    -- Not on ground a shooter reaches: on her way she walks on (unless
    -- something stands in that way), and where she is levelling she steps
    -- out of it first.
    if travelling and cross_reach(me) and not AVOID.blocked(me) then
      if combat.target_id then
        combat.target_id, combat.plan, combat.resting = nil, nil, false
      end
      return false
    end
    if worth and not travelling and leave_reach(me, true) then return true end
    combat:fight(me, sight, accept)
    return true
  end
  -- Releasing a skipped target also releases any old mana-rest/evade state.
  if accept and combat.target_id then combat:disengage(game.unit('monster', combat.target_id)) end
  -- Keep moving past skipped threats instead of stopping under their fire.
  if travelling and #combat:hostiles(me, sight) > 0 then return false end
  -- Opening a nearby container can fund the next potions; distant ones cost travel.
  containers.radius = sight == TRAVEL_SIGHT and 5 or 12
  local admit = not me.in_town and broke(me) and (sight ~= TRAVEL_SIGHT or supplies(me) < SUPPLY_OK)
  return containers:tick(me, admit) == 'opening'
end

-- Waypoint object spawn in a level, from presets and Objects.txt.
local function waypoint_spawn(level)
  for _, preset in ipairs(map.presets(level)) do
    if preset.type == 'object' then
      local info = game.object_info(preset.class_id)
      if info and info.waypoint then return preset end
    end
  end
end

-- (Not one that would not take her this game, `wp_refused`: the panel said
-- it was not hers, or the ride did not happen in time. The maintainer,
-- 2026-11-15, after she opened the waypoint panel five times a second for
-- one it kept refusing: "if taking a waypoint fails, we shouldn't keep
-- trying it, none of our actions should ever just 'assume it worked'".)
local wp_refused = {}
local function known_waypoints()
  local history = game.waypoints()
  local known = {}
  for level = 1, 40 do
    if ((history and history[level]) or flag('wp.' .. level)) and not wp_refused[level] then known[level] = true end
  end
  return known
end

local function portal_scroll()
  for _, item in ipairs(game.items()) do
    if item.location == 'container' and item.page == 0 and item.code == 'tsc' then return item end
  end
end

-- Her town portal, and what she asks of one. (One table: this file's main
-- chunk is at Lua's limit of two hundred local names.)
local PORTAL = {}
-- The nearest portal that is hers.
function PORTAL.own(me)
  return world.nearest(game.units('object'), me, function(o)
    return o.portal and (o.owner_name == me.name or (o.class_id == 59 and o.owner_name == ''))
  end)
end
-- Reading a scroll of town portal, as a request proved from the client
-- (lib/action). Proof: a portal of hers stands. Measured in the game
-- (2026-11-15): it stands the frame after the scroll is used; there is no
-- animation to wait out. So it is there within the frames any request is
-- given, or the reading failed. (Until then a reading was given four
-- seconds and made three times.)
function PORTAL.read()
  -- (A character has one portal: a new one takes the place of the old. The
  -- proof is one of hers that was not there when the scroll was read.)
  local old = PORTAL.own(game.me())
  local before = old and old.id or nil
  return action.new {
    name = 'open a town portal',
    ready = function()
      if game.me().in_town then return false, 'she is in town' end
      if not portal_scroll() then return false, 'she has no scroll of town portal' end
      return true
    end,
    send = function() return act.use_item(portal_scroll()) end,
    done = function()
      local portal = PORTAL.own(game.me())
      return portal ~= nil and portal.id ~= before
    end,
    seen = function()
      local me = game.me()
      return string.format('she at (%.1f,%.1f) in %s, mode %s, %d scrolls', me.x, me.y, game.level_name(me.area), tostring(me.mode),
        services.portal_scrolls())
    end,
  }
end

-- Stepping through a portal, as a request proved from the client: the
-- game's own click, which walks her up to it as a player's does. Proof: she
-- is in another level. A matching deferred interaction retains the request,
-- bounded by the expected approach duration.
function PORTAL.through(portal, destination)
  local from, away = game.me().area, world.distance(game.me(), portal)
  return action.new {
    name = 'step through a portal',
    ready = function()
      if not game.unit('object', portal.id) then return false, 'the client no longer holds the portal' end
      return true
    end,
    send = function()
      local intent = require('lib.intent') -- the record's label only
      intent.purpose, intent.step = 'waypoint:portal', nil
      act.interact(portal)
    end,
    done = function() return game.me().area == destination end,
    broken = function()
      local area = game.me().area
      if area ~= from and area ~= destination then return 'arrived in unexpected area ' .. tostring(area) end
    end,
    busy = function() return action.interacting(2, portal.id) end,
    limit = math.ceil(away / WAYPOINT.walk * 25) + 10,
    tries = WAYPOINT.clicks,
    seen = function()
      local me, unit = game.me(), game.unit('object', portal.id)
      return string.format('portal %s at (%d,%d) mode %s, she at (%.1f,%.1f) in %s, mode %s, %.1f away', tostring(portal.id),
        portal.x, portal.y, tostring(unit and unit.mode), me.x, me.y, game.level_name(me.area), tostring(me.mode),
        world.distance(me, portal))
    end,
  }
end

local MOVEMENT = {
  portal_heal = {'portal_back', 'portal_read', 'portal_out'},
  sync_waypoints = {'wp_click'},
  activate_waypoint = {'wp_click'},
  take_waypoint = {'wp_ride', 'wp_click'},
  den_marker = {'marker_read'},
  den_return = {'return_step'},
  corpse = {'corpse_request'},
  route_keys = {activate_waypoint = 'wp_mover', den_marker = 'marker_mover'},
  interruptions = {
    portal_back = 'interrupted: return portal preempted by ',
    portal_read = 'interrupted: outbound portal preempted by ',
    portal_out = 'interrupted: outbound portal preempted by ',
    marker_read = 'interrupted: opening scroll preempted by ',
    return_step = 'interrupted: Den return portal preempted by ',
    corpse_request = 'broken: interrupted by ',
  },
}

function MOVEMENT.pending(m)
  local keys = MOVEMENT[m.state]
  if not keys then return end
  for _, key in ipairs(keys) do
    local receipt = m.data[key]
    if receipt and receipt.state == 'pending'
      and (m.state ~= 'portal_heal' or key == 'portal_back' or not m.data.visit_done) then return key end
  end
end

function MOVEMENT.route(m, state)
  local mover = m.data[MOVEMENT.route_keys[state]]
  if mover and mover.async_routes then return mover end
end

function MOVEMENT.retire(m, from, to)
  local route = MOVEMENT.route(m, from)
  if route then route:stop() end
  for _, key in ipairs(MOVEMENT[from]) do
    local receipt = m.data[key]
    if receipt and receipt.state == 'pending' then
      local prefix = MOVEMENT.interruptions[key] or 'interrupted: waypoint preempted by '
      receipt:finish('failed', prefix .. to)
    end
    m.data[key] = nil -- local retirement only; no native cancellation
  end
end

function PORTAL.reconcile_back(m, me)
  local status, why = m.data.portal_back:tick()
  if status == 'done' then return 'decide', 'back from town' end -- PORTAL.through proved the destination
  if status ~= 'failed' then return end
  m.data.portal_back = nil
  if not me.in_town then return 'decide', 'return portal failed in the field (' .. tostring(why) .. ')' end
  -- Step off so the failed town click leaves no pending interaction behind.
  local intent = require('lib.intent') -- the record's label only
  intent.purpose, intent.step = 'waypoint:step off', nil
  act.move(math.floor(me.x) + 4, math.floor(me.y) + 4, stamina.walk(me))
  return 'decide', 'her portal will not take her back (' .. tostring(why) .. '); using a waypoint'
end

-- The portal by the Den is the way back to it, and a character has one
-- portal: a second scroll read on the way to the waypoint closes it (she
-- restocked through one from the Cold Plains, and walked to the Den from
-- town after all). While it stands, scrolls are not for restocking; only
-- the emergency portal, which comes before leaving the game, still is.
local bot
local function marker_stands()
  return bot ~= nil and bot.data.den_marker ~= nil and not bot.data.opening_off and not quest_done(QUEST_DEN)
end
-- And before it stands, the scroll it takes is spoken for: a restock from
-- the Blood Moor is a walk of one level, and even the emergency portal
-- gives way to leaving the game, which there costs ten seconds and keeps
-- the scroll. (Dry at eight players on her way to the entrance, she read it
-- to restock, and the opening was over before the portal was placed.)
local function marker_pending()
  if bot == nil or build.den_marker ~= true or quest_done(QUEST_DEN) or bot.data.den_marker ~= nil
    or bot.data.opening_off or known_waypoints()[COLD_PLAINS] then return false end
  -- Only where the portal is still to be placed: in town and in the Moor.
  local me = game.me()
  return me.in_town or me.area == 2
end
-- Scrolls she may read to restock, and to get out of trouble.
local function spare_scrolls(carried)
  if marker_stands() then return 0 end
  return math.max(0, (carried or services.portal_scrolls()) - (marker_pending() and 1 or 0))
end
local function emergency_scrolls()
  return math.max(0, services.portal_scrolls() - (marker_pending() and 1 or 0))
end

-- Progression (see `objective`): the act boss is what she is after. It is
-- put off, at her present level, once the way to the boss has ended in
-- PROGRESS.tries chickens: she levels where it pays until the next level and
-- tries again. Nine chickens in a row went to the elite Afflicted by the
-- stairs to Andariel at level 11, a quarter of an hour, without a level
-- gained or a step nearer.
local PROGRESS = { tries = 2 }
-- Blood Raven, in the Burial Grounds: Kashya's quest, and a Rogue comes with
-- it (builds with `blood_raven`, the level she is taken on at). The maintainer
-- (2026-11-15): "start implementing something to complete the blood raven
-- quest so we can hire a mercenary"; "once we complete the blood raven quest
-- we should immediately hire a cold arrow rogue if we get a fire arrow rogue.
-- It will do the best against monsters that we're going to struggle against,
-- and slow down bosses like Andariel".
--   quest, area  the game's numbers for the quest and the Burial Grounds
--   tries        ways in that ended in a chicken, at one level, before she
--                leaves it until the next
--   hires        visits to Kashya for a Cold Arrow Rogue that found none
--   walk         levels she will walk to her from where she is; from
--                farther she goes by way of town
--   shop         the gold beyond a restock with which the smith's stock is
--                looked at for her Rogue
--   again_ms     between leaving the smith's counter and going back to it
--   quiet        nothing hostile this near when a thing is handed to her in the field (GEAR.quiet)
--   revives, revive_guess  (no longer used: the Rogue's gold comes last) how many times over her price was kept back from
--                what identify scrolls may cost, and that price before
--                Kashya has named one (180 gold at level 5, 480 at 11)
local RAVEN = { quest = 2, area = 17, name = 'Blood Raven', tries = 2, trips = 2, hires = 3, walk = 2, shop = 250, again_ms = 2500, quiet = 20,
  revives = 2, revive_guess = 300 }
-- Her Rogue's gear (the maintainer, 2026-11-15: "once we do that we need to
-- attempt to gear her up. Consider shopping for a bow at least, and other
-- gear"). What she wears, by body location:
function RAVEN.worn(with)
  local worn = {}
  for _, item in ipairs(game.items({ type_id = 1, id = with.id })) do
    if item.body_location and item.body_location >= 1 then worn[item.body_location] = item end
  end
  return worn
end
-- The best thing for her among `items` (the sorceress's pack, a smith's
-- stock) that the game lets her wear and `accept` passes: nil, or what the
-- gear state carries out. A Rogue's slots are her hands (a bow takes both),
-- her body and her head; where an item goes is the client's own answer.
-- What a change of gear adds to her effective life: her life over the share
-- of a blow that gets through her resistances (the average of the four and
-- damage reduced, as the sorceress's own is reckoned), with `figures` in the
-- place of `base`. Her own figures are the unit's, as she stands.
function RAVEN.ehp_gain(with, figures, base)
  local function stat(id) return game.stat('monster', with.id, id) or 0 end
  local life = stat(7) / 256
  if life <= 0 then life = 100 end -- not told: any life will do to compare two changes by
  local resist = (stat(36) + stat(39) + stat(41) + stat(43) + stat(45)) / 5
  local function effective(l, r) return math.max(0, l) / (1 - math.max(-100, math.min(75, r)) / 100) end
  return effective(life - (base.life or 0) + (figures.life or 0), resist - (base.resist or 0) + (figures.resist or 0))
    - effective(life, resist)
end
-- The order things are got for her in (the maintainer, 2026-11-15: "she
-- should attempt to buy weapon first and then armor or helm based on
-- whatever gives the higher EHP gains, and then buy the other piece with
-- remaining funds"): the best for each slot is found, and of those the bow
-- comes first, then whichever of the body armour and the helm adds more to
-- her effective life.
function RAVEN.better(with, items, accept, quiet, pending, fill, price)
  local worn, bests = RAVEN.worn(with), {}
  RAVEN.said = RAVEN.said or {}
  for _, item in ipairs(items) do
    -- (Of what goes in one of her slots at all: a bow, a body armour, a helm.)
    local slot
    for _, body in ipairs({ 4, 3, 1 }) do
      if not slot and act.equip_action(item, body, true) ~= 0 then slot = body end
    end
    local why
    if slot and item.identified == false then why = 'not read yet'
    elseif slot and accept and not accept(item) then why = nil -- (the caller's own limit: a price)
    elseif slot and not town.mercenary_wears(item) then why = 'the game will not let her wear it'
    elseif slot and fill and ((slot == 4 and (worn[4] or worn[5]) or worn[slot]) or (pending and pending[slot])) then
      why = nil -- (the smith only fills what is empty: see RAVEN.unfilled)
    elseif slot then
      local old = slot == 4 and (worn[4] or worn[5]) or worn[slot]
      local figures = gear_lib.hireling_figures(item)
      -- (`pending`: what is already on its way to a slot, in the place of what she wears there.)
      local base = pending and pending[slot] or gear_lib.hireling_figures(old)
      local gain, line = gear_lib.hireling_compare(figures, base)
      local best = bests[slot]
      local ehp = slot ~= 4 and RAVEN.ehp_gain(with, figures, base) or 0
      -- At a counter, her armour and her helm are the pieces that add the
      -- most effective life for each gold piece asked, not the best ones on
      -- the shelf (the maintainer, 2026-11-15: "not the cheapest, but the
      -- most efficiently priced EHP gain per item"; the best on the shelf
      -- had been a 2,079-gold magic armour taken for its hit recovery).
      -- Between pieces that add none (a plain one adds defence alone), the
      -- most defence for the gold, then the cheaper.
      -- Her bow is the one that hits hardest, and of two that hit alike the
      -- cheaper ("whatever bow gives the most damage, with tie-breakers
      -- being cost").
      local worth = price and (slot == 4 and { figures.damage or 0, -price(item), 0 }
        or { ehp / math.max(1, price(item)),
          ((figures.defense or 0) - (base.defense or 0)) / math.max(1, price(item)), -price(item) }) or nil
      local over
      if worth and best and best.worth then
        over = worth[1] > best.worth[1] or (worth[1] == best.worth[1]
          and (worth[2] > best.worth[2] or (worth[2] == best.worth[2] and worth[3] > best.worth[3])))
      else
        over = not best or gear_lib.hireling_compare(figures, best.figures) > 0
      end
      if gain > 0 and over then
        bests[slot] = { item = item, slot = slot, old = old, gain = line, figures = figures, removes = {},
          hireling = { type_id = 1, id = with.id }, ehp = ehp, worth = worth }
      elseif gain <= 0 then
        why = string.format('no better than her %s', tostring(old and old.name))
      end
    end
    -- Said once for each thing she carries: why it stays in the pack.
    if why and not quiet and RAVEN.said[item.id] ~= why then
      RAVEN.said[item.id] = why
      print(string.format('rogue: %s (slot %d) is not for her: %s', tostring(item.name), slot, why))
    end
  end
  local body, head = bests[3], bests[1]
  return bests[4] or (body and head and (head.ehp > body.ehp and head or body)) or body or head
end
-- Whether a slot of hers is still empty: that, and nothing else, is what
-- the smith is for (the maintainer, 2026-11-15: "the charsi shopping is
-- just a one time deal... it's just to fill the slots once and then rest of
-- gearing should happen organically as we get loot"). Until then she went
-- through Charsi's stock every game and bought whatever bettered what the
-- Rogue wore: a second armour, a second cap, 1,785 gold for a cap with
-- faster hit recovery.
function RAVEN.unfilled(with)
  local worn = RAVEN.worn(with)
  return not ((worn[4] or worn[5]) and worn[3] and worn[1])
end
-- Whether an item, wherever it lies, may turn out better for her Rogue
-- than what the Rogue has (the maintainer, 2026-11-15: "then we'll need to
-- pick up items and equip them for ourselves AND the rogue"). As for the
-- sorceress herself: a thing already known (plain, or read) is weighed
-- where it lies, by the Rogue's own order and if the game lets her wear
-- it; a thing not yet read goes by quality against what is in its slot.
-- Her slots are a bow, a body armour and a helm. An unread bow is told by
-- its name, the game's own check wanting it read first; the English
-- client's names, then.
function RAVEN.candidate(item)
  if not build.hireling then return false end
  local with = town.mercenary()
  if not with or with.dead then return false end
  local slot
  for _, body in ipairs({ 4, 3, 1 }) do
    if not slot and act.equip_action(item, body, true) ~= 0 then slot = body end
  end
  if not slot then return false end
  local worn = RAVEN.worn(with)
  local old = slot == 4 and (worn[4] or worn[5]) or worn[slot]
  if item.identified == false then
    if slot == 4 and not tostring(item.name):find(' Bow$') then return false end
    local function rank(thing) return (thing.quality or 0) >= 5 and 2 or (thing.quality or 0) == 4 and 1 or 0 end
    return not old or rank(item) >= rank(old)
  end
  if not town.mercenary_wears(item) then return false end
  return gear_lib.hireling_compare(gear_lib.hireling_figures(item), gear_lib.hireling_figures(old)) > 0
end
-- Of what the sorceress carries and will not wear herself, in town.
function RAVEN.wear(m, me)
  if not build.hireling or me.cursor_item then return nil end
  -- (In town, or in the field with nothing near: see GEAR.swap.)
  if not me.in_town and #combat:hostiles(me, RAVEN.quiet) > 0 then return nil end
  local with = town.mercenary()
  if not with or with.dead then return nil end
  local pack = {}
  for _, item in ipairs(game.items()) do
    if item.location == 'container' and item.page == 0 and not (m.data.gear_failed and m.data.gear_failed[item.id]) then
      pack[#pack + 1] = item
    end
  end
  local best = RAVEN.better(with, pack)
  -- Once after a visit to the smith: what she holds, and what was made of it.
  if m.data.rogue_shopped and not m.data.rogue_listed then
    m.data.rogue_listed = true
    local names = {}
    for _, item in ipairs(game.items()) do
      if item.location ~= 'belt' and item.location ~= 'equipped' then
        names[#names + 1] = string.format('%s[%s/%s]', tostring(item.name), tostring(item.location), tostring(item.page))
      end
    end
    print(string.format('rogue: after the smith she holds %s; for her Rogue: %s', table.concat(names, ', '),
      best and tostring(best.item.name) or 'nothing'))
  end
  return best
end
-- What may be spent on a hireling: only the gold above a restock (the
-- maintainer, 2026-11-15: "we should only consider money above the cost of
-- a restock as liquid"; "anything regarding mercenaries, we need to consider
-- only the liquid funds we have, never spending below what it would cost to
-- restock"). A hire, her being brought back, the Rogue hired in her place
-- and what the smith sells for her all come out of that.
-- What her gold is for, in order (the maintainer, 2026-11-15): the restock;
-- then the staff for her attack ("prioritize below restocking and higher
-- than merc stuff"); then the tome of identify and its scrolls; and last
-- her Rogue ("honestly merc is optional, we can leave it as the lowest
-- priority, if we have the money for it"). So what the tome and the Rogue
-- may spend is the gold above a restock less what is kept back for the
-- staff, until she wields one (RAVEN.staff_fund, below the gear scales).
-- Earlier that day the Rogue's gold came before the tome's, with twice the
-- price of bringing her back kept out of what scrolls might take.
function RAVEN.liquid(me)
  return me.gold + (me.stash_gold or 0) - restock_gold() - RAVEN.staff_fund(me)
end
services.liquid = RAVEN.liquid
function RAVEN.due(me)
  return build.blood_raven and me.level >= build.blood_raven and quest_done(QUEST_DEN)
    and not quest_done(RAVEN.quest) and (flag('raven_fails.' .. me.level) or 0) < RAVEN.tries or false
end
-- Whether a hireling (town.mercenary() or one of town.hire_offers()) shoots
-- Cold Arrow, by the skills of her row in Hireling.txt; nil when the client
-- does not say what she has.
function RAVEN.cold(hireling)
  local skills = hireling and hireling.skills or {}
  if #skills == 0 then return nil end
  for _, id in ipairs(skills) do
    local info = game.skill_info(id)
    if info and info.name == 'Cold Arrow' then return true end
  end
  return false
end

-- Ownership and the money reply must both arrive before another town request.
function RAVEN.recruit(npc, offer)
  local me, was = game.me(), town.mercenary()
  was = was and was.id
  local cost = offer and offer.cost or town.dead_mercenary().cost
  local balance = me.gold + (me.stash_gold or 0) - cost
  local received = false
  return action.new {
    name = offer and 'hire a Rogue' or 'resurrect the Rogue',
    ready = function() return RAVEN.liquid(game.me()) >= cost, 'gold is reserved for the restock' end,
    send = function()
      if offer then town.hire(npc, offer.index) else town.resurrect(npc) end
    end,
    done = function()
      local merc = town.mercenary()
      received = received or (merc and not merc.dead and
        (offer and merc.id ~= was or not offer and not town.dead_mercenary()))
      local current = game.me()
      return received and current.gold + (current.stash_gold or 0) <= balance
    end,
    busy = function() return received end,
    -- Gold's vitals sync is every 20 frames; then action's ten delivery frames.
    limit = 20 + 10,
    seen = function()
      local current = game.me()
      return string.format('Rogue=%s gold=%d/%d', tostring(received), current.gold + (current.stash_gold or 0), balance)
    end,
  }
end
local function progressing(me)
  return flag('progress') and (flag('progress_fails.' .. me.level) or 0) < PROGRESS.tries or false
end
local function progress_failed(me)
  if not progressing(me) then return end
  local key = 'progress_fails.' .. me.level
  set_flag(key, (flag(key) or 0) + 1)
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
local PX = { most = 8, quiet = 12 }
local function px_wanted(me)
  local count = math.max(1, math.min(math.floor(2 * stock.gold(me) / restock_gold() - 1), PX.most))
  local info = game.level_info(me.area)
  local down = 0
  for level = 1, info and info.monster_level or 0 do
    down = down + (flag('px_down.' .. me.level .. '.' .. level) or 0)
  end
  return math.max(1, count - down), down
end
-- Called every tick out of town. The count moves only when what it rests on
-- does: her gold, her level, an escape, the monsters of the level she is in.
local function keep_players(m, me)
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
  local wanted = boss and 1
    or not quest_done(QUEST_DEN) and (build.den_players or outbound and OPENING.moor_players or 1)
    or poor and build.poor_players
    or builds.players_at(build, me.level) or px_wanted(me)
  -- Changed only between fights: what has spawned keeps the life it has.
  if game.players().configured ~= wanted and #combat:hostiles(me, PX.quiet) == 0 and act.ready() then
    players(m, wanted, true)
  end
end
-- A stint at more than one player that ended in an emergency.
local function px_setback(me, why)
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
local function opening_sight(me)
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
local DEN_PACK = { radius = 14, casts = 10, pool = 0.9, low = 2 }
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
  return search
end

-- Wearing what is better (lib/gear says what is; the order is the maintainer's).
--   quiet    nothing hostile this near while she changes: her hands are full
--   ms       budget to begin a change; sent requests retain their own proof budget
--   swap_ms  how often, in the field, what she carries is looked at for something to put on
local GEAR = { quiet = 20, ms = 8000, swap_ms = 1500 }
GEAR.identity = { 'class_id', 'code', 'quality', 'item_level', 'identified', 'ethereal', 'socketed', 'runeword', 'name' }
function GEAR.descriptor(item)
  assert(item.class_id ~= nil and item.code ~= nil, 'gear: missing client item identity; request not dispatched')
  local descriptor = { id = item.id }
  for _, field in ipairs(GEAR.identity) do descriptor[field] = item[field] end
  return descriptor
end
function GEAR.matches(item, descriptor)
  for _, field in ipairs(GEAR.identity) do
    if descriptor[field] ~= nil and item[field] ~= descriptor[field] then return false end
  end
  return true
end
function GEAR.describe(descriptor)
  local fields = { tostring(descriptor.id) }
  for _, field in ipairs(GEAR.identity) do
    if descriptor[field] ~= nil then fields[#fields + 1] = field .. '=' .. tostring(descriptor[field]) end
  end
  return table.concat(fields, '/')
end
function GEAR.merc_before(change)
  local receipt = { baseline = {}, source = GEAR.descriptor(change.item), displaced = {} }
  for _, item in ipairs(game.items()) do receipt.baseline[item.id] = true end
  for _, item in ipairs(game.items(change.hireling)) do receipt.baseline[item.id] = true end
  local worn = RAVEN.worn(change.hireling)
  local old = change.slot == 4 and (worn[4] or worn[5]) or worn[change.slot]
  if old then receipt.displaced[1] = GEAR.descriptor(old) end
  return receipt
end
function GEAR.merc_done(m, change)
  local receipt = m.data.gear_lineage
  if not receipt then return false end
  local player, merc, present = game.items(), game.items(change.hireling), {}
  for _, items in ipairs { player, merc } do
    for _, item in ipairs(items) do present[item.id] = true end
  end
  if present[receipt.source.id] then return false end
  -- 0x54CED0 clones both sides of a merc swap; only new, uniquely matched IDs prove lineage.
  local function match(items, descriptor, destination, used)
    local found
    for _, item in ipairs(items) do
      if not receipt.baseline[item.id] and not used[item.id] and destination(item) and GEAR.matches(item, descriptor) then
        if found then return nil end
        found = item
      end
    end
    return found
  end
  local used, displaced = {}, {}
  local equipped = match(merc, receipt.source, function(item)
    return item.location == 'equipped' and item.body_location == change.slot
  end, used)
  if not equipped then return false end
  used[equipped.id] = true
  for _, descriptor in ipairs(receipt.displaced) do
    if present[descriptor.id] then return false end
    local returned = match(player, descriptor, function(item)
      return item.location == 'cursor' or item.location == 'container' and item.page == 0
    end, used)
    if not returned then return false end
    used[returned.id], displaced[returned.id] = true, true
  end
  for _, item in ipairs(player) do
    if item.location == 'cursor' and not displaced[item.id] then return false end
  end
  receipt.equipped, receipt.returned = equipped.id, displaced
  m.data.gear_displaced = displaced
  return true
end
-- A reload loses Lua requests, but must not turn their uncertain cursor into a new job.
function GEAR.clear()
  set_flag('gear_request', nil)
  set_flag('gear_request_game', nil)
  set_flag('gear_request_player', nil)
end
function GEAR.check(me, m)
  local record = flag('gear_request')
  if not record then return end
  local token = charon.game_id and charon.game_id()
  if token and token ~= flag('gear_request_game') then GEAR.clear(); return end
  if not token or flag('gear_request_player') ~= tostring(me.id) .. ':' .. tostring(me.name)
    or not m or m.data.gear_ledger ~= record then
    error('gear: unresolved request retained across reload; commands blocked: ' .. record)
  end
end
function GEAR.record(m, stage, item, x, y, cause)
  local token = charon.game_id and charon.game_id()
  if not token then error('gear: no active game identity; request not dispatched') end
  local change, recovery, displaced = m.data.gear_change, m.data.gear_recovery or {}, {}
  for id in pairs(m.data.gear_displaced or {}) do displaced[#displaced + 1] = tostring(id) end
  table.sort(displaced)
  local me = game.me()
  local record = string.format('stage=%s item=%s code=%s class=%s owner=%s slot=%s displaced=%s source=%s:%s,%s return=%s,%s at=%s cause=%s',
    stage, tostring(item.id), tostring(item.code), tostring(item.class_id),
    tostring(change and change.hireling and change.hireling.id or me.id), tostring(change and change.slot),
    table.concat(displaced, ','), tostring(recovery.page), tostring(recovery.x), tostring(recovery.y),
    tostring(x), tostring(y), tostring(now()), tostring(cause or 'before dispatch'))
  if m.data.gear_lineage then
    record = record .. ' expected=' .. GEAR.describe(m.data.gear_lineage.source)
    for _, descriptor in ipairs(m.data.gear_lineage.displaced) do
      record = record .. ' old=' .. GEAR.describe(descriptor)
    end
  end
  set_flag('gear_request_game', token)
  set_flag('gear_request_player', tostring(me.id) .. ':' .. tostring(me.name))
  set_flag('gear_request', record)
  m.data.gear_ledger = record
  m.data.gear_request_item = { id = item.id, code = item.code, class_id = item.class_id }
end
GEAR.check(me0)

local CLASS_ID = { amazon = 0, sorceress = 1, necromancer = 2, paladin = 3, barbarian = 4, druid = 5, assassin = 6 }
local outfit
local outfit_seen = {}
-- The change to make now, or nil. Asked again only when what she carries,
-- wears or is has changed: each asking prices every item in every slot.
local function gear_plan(m, me)
  if not build.attacks then return nil end -- builds that have said what their attack is
  outfit = outfit or gear_lib.new(build, {
    power = function(name, id, level) return combat.neural.power_at(name, id, level) end,
    class_id = CLASS_ID[me.class] })
  local key = { me.level, me.strength or 0 }
  for _, item in ipairs(game.items()) do
    if item.location == 'equipped' or (item.location == 'container' and item.page == 0) then
      key[#key + 1] = tostring(item.id) .. (item.location == 'equipped' and 'e' or item.identified == false and 'u' or 'c')
    end
  end
  key = table.concat(key, ',')
  if outfit_seen.key ~= key then
    outfit.potion = stock.mana_dose(me)
    -- What has come off once is not put back on: it was the worse by this same reckoning.
    outfit_seen.key, outfit_seen.plan = key, outfit:plan(me, m.data.gear_off)
  end
  local plan = outfit_seen.plan
  if not plan or (m.data.gear_failed and m.data.gear_failed[plan.item.id]) or not gear_lib.room(plan) then return nil end
  return plan
end
-- The staff for her attack (build.staff; Maxroll: "With 3,500+ gold, buy a
-- +x to Charged Bolt Short Staff" from Akara).
-- What she wears adds this many levels to her attack:
function RAVEN.attack_levels(me)
  if not build.attacks then return 0 end
  outfit = outfit or gear_lib.new(build, {
    power = function(name, id, level) return combat.neural.power_at(name, id, level) end,
    class_id = CLASS_ID[me.class] })
  local base, id, levels = outfit:sheet(me).base, build.attacks[1].id, 0
  for _, item in ipairs(game.items()) do
    if item.location == 'equipped' then levels = levels + (outfit:read(item, base).skill[id] or 0) end
  end
  return levels
end
-- What is kept back for it from what ranks below it, until she wields one.
function RAVEN.staff_fund(me)
  local want = build.staff
  if not want or not build.attacks then return 0 end
  local t = now()
  local known = RAVEN.staff_known
  if not known or t - known.at > 2000 or t < known.at then
    known = { at = t, fund = RAVEN.attack_levels(me) >= want.levels and 0 or want.gold }
    RAVEN.staff_known = known
  end
  return known.fund
end
-- The one on a vendor's shelf to buy now, for lib/services (its shop is
-- open): what adds the most to her attack of what the gold above a restock
-- pays for and her pack has room for, if the gear scales would put it on
-- for that. Nothing while one that would do is already in her pack.
services.upgrade = function(me, vendor)
  local want = build.staff
  if not want or not build.attacks then return nil end
  local spare = me.gold + (me.stash_gold or 0) - restock_gold()
  if spare <= 0 then return nil end
  outfit = outfit or gear_lib.new(build, {
    power = function(name, id, level) return combat.neural.power_at(name, id, level) end,
    class_id = CLASS_ID[me.class] })
  local base, id = outfit:sheet(me).base, build.attacks[1].id
  for _, item in ipairs(game.items()) do
    if item.location == 'container' and item.page == 0 and item.identified ~= false
      and (outfit:read(item, base).skill[id] or 0) >= want.levels then
      return nil
    end
  end
  local weigh = outfit:scales(me)
  local best
  -- (What the shelf held is said once for each state of it, so that a run
  -- that bought nothing can be told from one that was not offered anything.)
  local most, dearest, short = 0, nil, nil
  for _, item in ipairs(game.items(vendor)) do
    local adds = outfit:read(item, base).skill[id] or 0
    most = math.max(most, adds)
    if adds >= want.levels then
      local price = town.price(item, vendor, 'buy')
      if price > spare then
        dearest = string.format('%s +%d for %d', tostring(item.name), adds, price)
      elseif gear_lib.free_cell(item.width or 2, item.height or 4) == nil then
        short = tostring(item.name)
      else
        local plan = weigh(item, best and best.plan)
        if plan and plan.gain == 'damage' then best = { item = item, price = price, plan = plan, adds = adds, spare = spare } end
      end
    end
  end
  local said = best and '' or string.format('staff: nothing bought, %d gold above a restock; the shelf adds %d to her attack at most%s%s',
    spare, most, dearest and ', and ' .. dearest .. ' is more than that' or '', short and '; no room in her pack for ' .. short or '')
  if said ~= '' and RAVEN.staff_said ~= said then print(said) end
  RAVEN.staff_said = said
  return best
end
-- Whether an item, wherever it lies, may turn out better than what she
-- wears (gear.candidate: the maintainer's rule by quality). Asked for every
-- item in sight every tick, so each answer is kept a few seconds.
--   gold      Akara's price for a scroll of identify
--   keep_ms   how long an answer about an item stands
--   step_ms, ms  between requests to read, and the longest one item may take
local READ = { gold = 100, keep_ms = 3000, step_ms = 400, ms = 5000 }
local candidates = {}
local function candidate(item)
  if not build.attacks or not item.id then return false end
  local t = now()
  local known = candidates[item.id]
  if known and t - known.at < READ.keep_ms and t >= known.at then return known.is end
  local me = game.me()
  outfit = outfit or gear_lib.new(build, {
    power = function(name, id, level) return combat.neural.power_at(name, id, level) end,
    class_id = CLASS_ID[me.class] })
  local ok, is = pcall(outfit.candidate, outfit, me, item)
  if not ok then print('gear: could not weigh ' .. tostring(item.name) .. ': ' .. tostring(is)) end
  -- For herself, or for her Rogue.
  if not (ok and is) then
    local weighed, hers = pcall(RAVEN.candidate, item)
    if not weighed then print('gear: could not weigh ' .. tostring(item.name) .. ' for the Rogue: ' .. tostring(hers)) end
    ok, is = weighed, weighed and hers
  end
  candidates[item.id] = { at = t, is = ok and is or false }
  return candidates[item.id].is
end
loot_lib.candidate = candidate

-- The unidentified finds she carries that are worth reading, as many as she
-- can pay for once her restock is paid: a scroll is the price of two mana
-- potions, and what is not read is sold as it is.
unread = function(me)
  local list = {}
  -- (Or as many as she has readings for already, in her tome or loose.)
  local afford = math.max(services.scrolls('isc'), math.floor((stock.gold(me) - restock_gold()) / READ.gold))
  for _, item in ipairs(game.items()) do
    if #list >= afford then break end
    if item.location == 'container' and item.page == 0 and item.identified == false and candidate(item)
      and not (bot and bot.data.read_failed and bot.data.read_failed[item.id]) then
      list[#list + 1] = item
    end
  end
  return list
end

-- Gear she carries and will not wear is sold for whatever it fetches: what
-- came off, what was read and found wanting, what she cannot pay to read.
local surplus_seen = {}
loot_lib.surplus = function(item)
  if not build.attacks or not item.id or loot_lib.wear(item) then return false end
  if surplus_seen[item.id] == nil then
    local ok, is = pcall(gear_lib.wearable, item)
    surplus_seen[item.id] = ok and is or false
  end
  return surplus_seen[item.id]
end

loot_lib.wear = function(item)
  if outfit_seen.plan ~= nil and outfit_seen.plan.item.id == item.id then return true end
  -- Nor is what her Rogue will wear: it is handed over the next time she is asked in town.
  if item.identified ~= false and item.location == 'container' and candidate(item) then return true end
  -- Nor is what she means to read first.
  if item.identified == false and item.location == 'container' then
    local me = game.me()
    for _, kept in ipairs(unread(me)) do
      if kept.id == item.id then return true end
    end
  end
  return false
end

-- What she carries that sells, by the client's quote.
--   check_ms  how often the pack is priced (each item is a call into the client)
--   room      free cells at which her pack counts as full: what she keeps
--             free for potions, and one more
--   least     what a full pack's sellables must fetch for the trip: a scroll
--             and four mana potions
local CASH = { check_ms = 2000, room = 5, least = 340 }
local cash = { at = 0, value = 0,
  wearable = function(item) return item.identified ~= false and candidate(item) end }
local function pack_value()
  local t = now()
  if t - cash.at >= CASH.check_ms or t < cash.at then
    cash.at, cash.value = t, 0
    for _, item in ipairs(game.items()) do
      -- Not what she would put on: that is not going to be sold. (A rare
      -- armour counted at its price sent her to town from the Crypt, where
      -- she wore it, sold a javelin, and was as poor as before.)
      if item.location == 'container' and item.page == 0 and loot_lib.sellable(item)
        and not (cash.wearable and cash.wearable(item)) then
        cash.value = cash.value + (loot_lib.sell_value(item) or 0)
      end
    end
  end
  return cash.value
end
-- Mana doses within her means: in hand, within her gold, and within what
-- her pack sells for, once the scroll that comes before any potion is paid
-- for (see SCROLL_GOLD) if she has none.
local function means(me)
  local scroll = quest_done(QUEST_DEN) and services.portal_scrolls() == 0 and SCROLL_GOLD or 0
  return stock.mana() + math.max(0, math.floor((stock.gold(me) + pack_value() - scroll) / MANA_POTION_GOLD))
end

-- The next step of the opening, or nothing when it does not apply (no scroll
-- left, the waypoint already known, a later game): then the Den is simply next.
local function opening(m, me)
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
    -- The Blood Moor first, until she can pay for her potions (the
    -- maintainer's route): its monsters are hers at level 1, and with
    -- nothing to her name after the Den she was sent back here at level 3.
    if build.moor_first and not m.data.moor_done and means(me) < SUPPLY_OK then
      return 'opening_moor', string.format('the Blood Moor, until she can pay for %d mana potions', SUPPLY_OK)
    end
    -- The Blood Moor before the Cold Plains: see OPENING.clear_moor.
    if OPENING.clear_moor and not m.data.moor_cleared then
      return 'opening_clear', 'the Blood Moor, until she is level 2 and stocked'
    end
    trip:to(COLD_PLAINS)
    return 'travel', 'Cold Plains'
  end
  if me.in_town then return 'den_return', 'through the portal to the Den' end
  if me.area ~= COLD_PLAINS then return end
  m.data.waypoint_to = TOWN
  return 'take_waypoint', 'town, and the portal to the Den'
end

local function has_vendor_loot()
  for _, item in ipairs(game.items()) do
    if item.location == 'container' and item.page == 0 and loot_lib.sellable(item) then return true end
  end
  return false
end

local function recovery_anchor(me)
  return me.area == COLD_PLAINS and me.class == 'sorceress' and me.difficulty == 0 and quest_done(QUEST_DEN)
end

local function waypoint_budget(me)
  return WAYPOINT_ANCHORS[me.area] and ANCHOR_WAYPOINT_MS
    or recovery_anchor(me) and RECOVERY_WAYPOINT_MS or OPTIONAL_WAYPOINT_MS
end

local function select_waypoint(m, me, resume)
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
  local seen
  if m.data.no_wp == me.area or flag('no_wp.' .. me.area) then
    seen = world.nearest(game.units('object'), me, function(o)
      return o.waypoint and world.distance(me, o) <= WAYPOINT_NEAR and map.line_of_sight(me.x, me.y, o.x, o.y)
    end)
    if not seen then return false end
    print(string.format('waypoint: the one given up on in %s is at (%d,%d), %.1f from her: taking it',
      game.level_name(me.area), seen.x, seen.y, world.distance(me, seen)))
    m.data.no_wp = nil
    set_flag('no_wp.' .. me.area, nil)
  end
  local recovery = recovery_anchor(me)
  if recovery and has_vendor_loot() then return false end -- cash in useful recovery drops before detouring
  local anchor = WAYPOINT_ANCHORS[me.area] or recovery
  local nearby = seen or not anchor and world.nearest(game.units('object'), me, function(o)
    return o.waypoint and world.distance(me, o) <= WAYPOINT_NEAR and map.line_of_sight(me.x, me.y, o.x, o.y)
  end)
  if not anchor and not nearby then return false end
  m.data.wp_spawn, m.data.wp_resume = nearby or nil, resume
  return true
end

local function finish_waypoint(m, reason)
  local resume = m.data.wp_resume or 'travel'
  m.data.wp_resume = nil
  return resume, reason
end

local function boss_restock(m, me)
  if stock.healing() >= BOSS_HEALING then
    m.data.boss_supply_attempted = nil
    return
  end
  if m.data.boss_supply_attempted == me.area then return end
  if me.area == CATACOMBS_4 and store.get('bench.boss_supply_recovery') == true then
    local cost, scrolls = PROGRESS.supply_deficit()
    if scrolls == 0 or #combat:hostiles(me, 7) > 0 then return end
    local budget = cost + (scrolls == 1 and SCROLL_GOLD or 0)
    local gold = stock.gold(me)
    if gold < budget and gold + PROGRESS.sale_value(m, me) < budget then return end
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

local function travel_restock(m, me)
  local healing, mana = stock.healing(), stock.carried().mp
  if healing > 1 then m.data.travel_supply_attempted = nil; return end
  if me.in_town or not quest_done(QUEST_DEN)
    or (m.data.travel_supply_attempted and m.data.travel_supply_attempted[me.area]) then return end
  local budget = math.max(0, SUPPLY_LOW - mana) * MANA_POTION_GOLD
    + 2 * HEALING_POTION_GOLD
  if services.portal_scrolls() > 0 and #combat:hostiles(me, 12) == 0
    and #(combat.missile_lanes or {}) == 0
    and (me.gold + (me.stash_gold or 0) >= budget or has_vendor_loot()) and act.ready() then
    m.data.travel_supply_attempted = m.data.travel_supply_attempted or {}
    m.data.travel_supply_attempted[me.area] = true
    return 'portal_heal', 'restock healing on a quiet stretch of travel'
  end
end

local function recovery_target(me, area)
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

local function recovery_restock(m, me)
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
local function gold_farms(me, below, evaluation, known)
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
local function all_farms(evaluation)
  local level_info = evaluation and evaluation.level_info or game.level_info
  local from = {}
  for level = WORTH.first, WORTH.last do
    local info = level_info(level)
    if info and info.waypoint then from[level] = leveling.hops_from(level, evaluation) end
  end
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
local NEW_GAME_HOPS = 1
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
local NEXT_ACT = { first = 41, last = 74, hops = 2 }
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
local MEANS = { below = 5, floor = 3, short = SUPPLY_LOW, enough = SUPPLY_OK }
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

function PROGRESS.supply_deficit(fresh)
  local held = stock.carried(fresh)
  local hp, mp = held.hp + held.rv, held.mp + held.rv
  local scrolls = spare_scrolls(held.tsc)
  local cost = math.max(0, 2 - hp) * HEALING_POTION_GOLD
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

function PROGRESS.supply_farm(m, me, kept)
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
    return string.format('area=%d score=%.6f scale=%s stay_seconds=%d legacy_seconds=%d family=%s via=%s seconds=%.6f edge_hops=%d edge_sample_uses=%d kind_hops=%d kind_sample_uses=%d prior_hops=%d fixed_hops=%d',
      level, row.score, row.kind, row.stay, row.legacy_seconds, q.family, tostring(q.via or 'none'), q.seconds,
      q.edge_hops, q.edge_samples, q.kind_hops, q.kind_samples, q.prior_hops, q.fixed_hops)
  end
  print(string.format('objective: route_time_shadow scope=completion_conditioned comparison=%s legacy_score=%s legacy_area_quote={%s} timed_winner={%s} missing_candidates=%d',
    comparison, score and string.format('%.6f', score) or 'none', describe(area), describe(timing.best), timing.missing))
end

local function objective(m, me, evaluation, entering_farm)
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
  if progressing(me) and not short then
    if not goal or goal.area ~= CATACOMBS_4 then
      trip:discard_leg_resume()
      local _, via = all_farms(evaluation or leveling.new_evaluation())
      goal = { area = CATACOMBS_4, via = via[CATACOMBS_4], level = me.level, progress = true,
        why = game.level_name(CATACOMBS_4) .. ': Andariel stands before the next act' }
      m.data.objective = goal
      PROGRESS.show(goal)
      print('objective: ' .. goal.why)
    end
    return goal
  end
  if goal and goal.level == me.level and goal.poor == poor and not m.data.spent[goal.area]
    and flag('farm_left') ~= goal.area .. ':' .. me.level then
    return goal
  end
  trip:discard_leg_resume()
  evaluation = evaluation or leveling.new_evaluation()
  local every, via, onward, from = all_farms(evaluation)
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
    executable_quotes = executable }
  local area, why, ranking, score, live_time = leveling.choose(me, build, options, evaluation)
  if not area then
    if live_time then PROGRESS.log_route_time('live', area, score, live_time) end
    m.data.objective = nil
    PROGRESS.show(nil)
    return nil
  end
  local fresh_area, _, _, fresh, fresh_time = leveling.choose(me, build, { candidates = candidates, hops = reach,
    cast = options.cast, context = options.context, time_quotes = here_time }, evaluation)
  -- A new game starts in town. To use an unactivated waypoint, first get there.
  local anew = {}
  for _, level in ipairs(candidates) do
    local entry = access[via[level]]
    if entry then anew[level] = entry.fixed + entry.walk + onward[level] end
  end
  local renewed_area, _, _, renewed, renewed_time = leveling.choose(me, build, { candidates = candidates, hops = anew,
    cast = options.cast, context = options.context, time_quotes = restart_time }, evaluation)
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
    print(string.format('objective: %s in the next act pays %.1f against %.1f for the best of this one; on to Andariel',
      game.level_name(next_area), next_score, fresh))
    set_flag('progress', true)
    m.data.objective = nil
    return objective(m, me, evaluation)
  end
  goal = { area = area, via = via[area], level = me.level, poor = poor, why = why, ranking = ranking,
    refresh = refresh
      and string.format('what is left pays %.1f against %.1f in a new game', score, renewed) or nil }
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
local function cash_in(m, me)
  -- Out of room, she sells and comes back, poor or not (the maintainer,
  -- 2026-11-15: "if we run out of pack space, then we do the equip/sell
  -- loop and then continue what we're doing"). By portal only: a full pack
  -- is no reason to give up where she stands.
  local full = not me.in_town and 40 - loot_lib.used_cells() <= CASH.room and spare_scrolls() > 0
  if not m.data.poor and not full then return nil end
  pack_value()
  if me.in_town then
    -- What a visit left unsold does not send her back for another.
    if m.data.town_done then m.data.cash_left = cash.value end
    return nil
  end
  if full and cash.value > (m.data.cash_left or 0) and cash.value >= CASH.least then
    m.data.cash_left = cash.value
    m.data.portal_town_only, m.data.portal_passage, m.data.portal_sell = true, true, true
    return 'portal_heal', string.format('her pack is full, with what sells for %d; a portal to town to sell it', cash.value)
  end
  if not m.data.poor or cash.value <= (m.data.cash_left or 0)
    or means(me) < MEANS.enough then return nil end
  m.data.cash_left = cash.value
  local why = string.format('poor with %d gold, carrying what sells for %d', stock.gold(me), cash.value)
  if spare_scrolls() > 0 then
    m.data.portal_town_only, m.data.portal_passage, m.data.portal_sell = true, true, true
    return 'portal_heal', why .. '; a portal to town to sell it'
  end
  local route = travel.route(me.area, TOWN)
  if route and #route <= 1 then return 'retreat', why .. '; to town to sell it' end
  return 'save_exit', why .. '; town is far, and a new game starts beside the shop'
end

-- The activated waypoint level on the town-to-goal route with the fewest hops left.
local function best_waypoint(goal)
  local route = travel.route(TOWN, goal)
  if not route then return nil end
  return PROGRESS.waypoint_anchor(route, known_waypoints())
end

local strategy_logged
local function optional_tower_choice(m, me)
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
local level_gate -- the character level the next area asks for, while we level up for it

local function next_goal(me)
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
local function level_ready(me)
  if not quest_done(QUEST_DEN) then return next_goal(me) end
  if build.follow_pay then return false end -- never done: the next area is chosen when this one is cleared
  return not level_gate or me.level >= level_gate
end

function PORTAL.same_recovery_hop(hop, encounter)
  return hop.kind == 'warp' and hop.from == encounter.from and hop.to == encounter.to
    and hop.x == encounter.x and hop.y == encounter.y
end

-- Sample the witness at a new urgent decision, when this warp is the active hop.
function PORTAL.recovery_encounter(m, me, boss_fight)
  local encounter = m.data.recovery_encounter
  m.data.recovery_encounter = nil
  if boss_fight or store.get('bench.recovery_encounter') ~= true then return end
  local hop, target = trip.hop, trip.target
  if trip.status ~= 'moving' or not hop or hop.kind ~= 'warp' or hop.from ~= me.area
    or type(target) ~= 'number' or target == me.area or type(hop.to) ~= 'number'
    or type(hop.x) ~= 'number' or type(hop.y) ~= 'number'
    or not (m:is('farm') and m.data.farm_area ~= me.area or m:is('travel') or m:is('retreat') or m:is('corpse')) then return end
  local game_id = charon.game_id and charon.game_id()
  if type(game_id) ~= 'number' or not (game_id > 0) or type(me.id) ~= 'number' then return end
  local witness
  for _, unit in ipairs(combat:hostiles(me, CLEAR_SIGHT)) do
    if unit.superunique then
      if witness or not unit.alive or unit.boss or unit.area ~= me.area
        or type(unit.id) ~= 'number' or type(unit.class_id) ~= 'number' then return end
      witness = unit
    end
  end
  if not witness then return end
  if encounter and encounter.game_id == game_id and encounter.player == me.id and encounter.target == target
    and PORTAL.same_recovery_hop(hop, encounter) and encounter.id == witness.id and encounter.class == witness.class_id then
    encounter.count = encounter.count + 1
  else
    encounter = {game_id=game_id, player=me.id, target=target, from=hop.from, to=hop.to, x=hop.x, y=hop.y,
      id=witness.id, class=witness.class_id, count=1}
  end
  m.data.recovery_encounter = encounter
  return encounter.count >= EMERGENCY_LIMIT and encounter or nil
end

-- Counts emergency portals from one place; returns the count once it is one
-- too many (see EMERGENCY_LIMIT).
local function emergency_again(m, me, boss_fight)
  local spot = m.data.emergency
  if spot and spot.area == me.area and world.distance(me, spot) <= EMERGENCY_REACH then
    spot.count = spot.count + 1
  else
    spot = { area = me.area, x = me.x, y = me.y, count = 1 }
    m.data.emergency = spot
  end
  local encounter = PORTAL.recovery_encounter(m, me, boss_fight)
  if spot.count >= EMERGENCY_LIMIT then return spot.count end
  if encounter then return encounter.count, encounter end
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

-- Close the UI request before handing its continuation to another controller.
function RAVEN.close(m, to, why, kind, npc)
  local closing = m.data.panel_close
  if not closing then
    closing = { to = to, why = why, kind = kind or 'npc', npc = npc }
    m.data.panel_close = closing
  elseif to then
    closing.to, closing.why = to, why
  end
  local function speech()
    return closing.npc and closing.npc.id and town.dialog(closing.npc) == 'speech'
  end
  local function closed()
    if closing.kind == 'waypoint' then return not game.ui('waypoint') end
    if closing.kind == 'quests' then return not game.ui('quests') end
    return not speech() and not game.ui('npc_menu') and not game.ui('npc_shop')
  end
  -- Dismissal is native readiness, not a one-shot server request: false is its
  -- debounce and true can advance to another line from the same speaker.
  if speech() then
    if closing.action then
      if closing.action.spec.done() then closing.action:tick()
      elseif closing.action.state ~= 'failed' and closing.action.state ~= 'done' then
        closing.action:finish('failed', 'interrupted by intended NPC speech')
      end
      closing.action = nil -- the next menu is a new local UI phase, not a retry of this one
    end
    town.dismiss(closing.npc)
    return nil, nil, false
  end
  if not closing.action then
    closing.action = action.new {
      name = 'close campaign ' .. closing.kind,
      send = function()
        if closing.kind == 'waypoint' then act.key(27)
        elseif closing.kind == 'quests' then act.quest_log(false)
        else town.close() end
      end,
      done = function()
        if closing.kind == 'npc' then return not game.ui('npc_menu') and not game.ui('npc_shop') end
        return closed()
      end,
    }
  end
  local status, cause = closing.action:tick()
  if status == 'pending' and closed() then status, cause = closing.action:tick() end
  if status == 'pending' then return nil, nil, false end
  if status == 'failed' then return 'failed', 'campaign panel closure failed (' .. tostring(cause) .. ')', false end
  if not closed() then closing.action = nil; return nil, nil, false end
  m.data.panel_close = nil
  return closing.to, closing.why, true
end

function RAVEN.start_sync(m)
  m.data.quests_synced = nil
  m.data.quest_sync = { phase = 'prepare', attempts = 0, started = now(), request = act.request_quest_refresh }
end
function RAVEN.sync(m)
  local sync, t = m.data.quest_sync, now()
  if t - sync.started > QUEST_SYNC_MS then sync.phase = 'failed' end
  if sync.phase == 'failed' then
    if sync.request then return 'save_exit', 'quest refresh timed out' end
    return RAVEN.close(m, 'save_exit', 'quest refresh timed out', 'quests')
  end
  local waiting = sync.phase == 'waiting'
  -- A full record may arrive between scheduling and sending a retry.
  if waiting or (sync.request and sync.attempts > 0 and sync.phase == 'prepare') then
    if game.quest_revision() ~= sync.revision then
      sync.phase = 'finish'
    elseif waiting then
      if t - sync.action_at >= QUEST_RETRY_MS and sync.attempts < 3 then sync.phase = 'prepare' end
      return
    end
  end
  if sync.phase == 'prepare' then
    if sync.request then
      if sync.attempts == 0 then sync.revision = game.quest_revision() end
      sync.request()
    else
      if game.ui('quests') or sync.closing then
        sync.closing = true
        local state, why, closed = RAVEN.close(m, nil, nil, 'quests')
        if state then return state, why end
        if not closed then return end
        sync.closed_at, sync.closing = t, nil
        return
      end
      if sync.closed_at and t - sync.closed_at < QUEST_REOPEN_MS then return end
      sync.revision = game.quest_revision()
      if act.quest_log(true) == false then return end -- native reopen debounce: no request issued
    end
    sync.phase, sync.action_at, sync.attempts = 'waiting', t, sync.attempts + 1
    return
  end
  if sync.phase == 'finish' then
    if not sync.request then
      local state, why, closed = RAVEN.close(m, nil, nil, 'quests')
      if state then return state, why end
      if not closed then return end
    end
    m.data.quest_sync = nil
    m.data.quests_synced = true
    return 'done', 'quest record refreshed'
  end
end

-- Exact reset receipt: base attributes reach loaded class defaults and every allocated point returns.
function RAVEN.reset(akara)
  local me = game.me()
  local class = CLASS_ID[me.class]
  local defaults = game.class_stats and game.class_stats(class)
  if not defaults then return nil, 'initial class attributes unavailable' end
  local attributes = { 'strength', 'energy', 'dexterity', 'vitality' }
  local stats, allocated = me.stat_points, false
  for index, name in ipairs(attributes) do
    local before = game.base_stat('player', me.id, index - 1)
    if before == nil or defaults[name] == nil then return nil, 'base attributes unavailable' end
    stats = stats + before - defaults[name]
    allocated = allocated or before ~= defaults[name]
  end
  local classes = game.class_skills(class)
  if #classes == 0 then return nil, 'class skill metadata unavailable' end
  local ids, ranks, points = {}, {}, me.skill_points
  for _, info in ipairs(classes) do ids[info.id] = true end
  local function innate(skill) return skill.owner == -1 or skill.owner == 4294967295 end
  for _, skill in ipairs(game.skills()) do
    if ids[skill.id] and innate(skill) then
      if ranks[skill.id] or skill.base_level == nil then return nil, 'ambiguous allocated skill ranks' end
      ranks[skill.id] = skill.base_level
      points = points + skill.base_level
      allocated = allocated or skill.base_level ~= 0
    end
  end
  if not allocated then return nil, 'no allocated points to reset' end
  local request
  request = action.new {
    name = 'explicit skill and stat reset',
    ready = function() return town.dialog(akara) == 'menu', 'Akara menu is not open' end,
    send = function() return town.respec(akara) end,
    done = function()
      if request.sends == 0 then return false end
      local current = game.me()
      if current.skill_points ~= points or current.stat_points ~= stats then return false end
      for index, name in ipairs(attributes) do
        if game.base_stat('player', current.id, index - 1) ~= defaults[name] then return false end
      end
      for _, skill in ipairs(game.skills()) do
        if ids[skill.id] and innate(skill) and skill.base_level ~= 0 then return false end
      end
      return true
    end,
    seen = function()
      local current = game.me()
      return string.format('skill points=%s/%s stat points=%s/%s', tostring(current.skill_points),
        tostring(points), tostring(current.stat_points), tostring(stats))
    end,
  }
  return request
end

-- Menu ownership is conversation proof; only the quest record proves its reward.
function RAVEN.reward(m, quest, name)
  local reward = m.data.reward
  if not reward then
    reward = { quest = quest, started = now() }
    m.data.reward = reward
  end
  if not reward.npc then
    if not game.me().in_town or now() - reward.started > 30000 then
      return 'failed', name .. ' not reached for the quest reward'
    end
    reward.npc = visit:talk(game.me(), name)
    if not reward.npc then return end
  end
  if reward.closed and ((reward.npc.id and town.dialog(reward.npc) ~= nil)
    or game.ui('npc_menu') or game.ui('npc_shop')) then
    -- A later dialog is a new UI generation. Preserve any already-issued quest close first.
    if m.data.panel_close and m.data.panel_close.kind ~= 'npc' then
      local state, why = RAVEN.close(m)
      if state then return 'failed', why end
      return
    end
    reward.closed = nil
  end
  if not reward.closed then
    local state, why, closed = RAVEN.close(m, nil, nil, 'npc', reward.npc)
    if state then return state, why end
    if not closed then return end
    reward.closed = true
    return -- read the screen on another tick before opening a different menu
  end
  local record = game.quest(quest)
  if not reward.refresh and record and record.completed then m.data.reward = nil; return 'done' end
  if not reward.refresh then RAVEN.start_sync(m); reward.refresh = true end
  local state, why = RAVEN.sync(m)
  if state == 'save_exit' or state == 'failed' then return 'failed', why end
  if state ~= 'done' then return end
  record = game.quest(quest)
  if not record or not record.completed then
    return 'failed', name .. ' reward unconfirmed in the fresh quest record'
  end
  m.data.reward = nil
  return 'done'
end

bot = fsm.new('warm', {
  -- Generate the act's level layouts one per tick (breadth-first from here)
  -- so route and leveling plans never spend a whole frame generating them.
  warm = {
    enter = function(m)
      tower_px_exposure = 1
      players(m, 1)
      m.data.warm_queue, m.data.warm_seen = { game.me().area }, { [game.me().area] = true }
      -- Where she comes into the game: a corpse from the last one lies there.
      m.data.spawn = { x = game.me().x, y = game.me().y }
    end,
    tick = function(m)
      local me = game.me()
      -- A hot reload can start here in the middle of a fight.
      if not me.in_town and combat:threat(me, 10) then combat:fight(me, 10) end
      local queue = m.data.warm_queue
      local level = table.remove(queue, 1)
      if not level then return 'decide', 'act layout ready' end
      local ok, exits = pcall(map.exits, level)
      if ok then
        for _, exit in ipairs(exits) do
          if not m.data.warm_seen[exit.level] then
            m.data.warm_seen[exit.level] = true
            queue[#queue + 1] = exit.level
          end
        end
      end
    end,
  },

  decide = {
    exit = function(_, to) if to ~= 'farm' then trip:discard_leg_resume() end end,
    tick = function(m)
      local me = game.me()
      local cursor_owned = stock.cursor_owned and stock.cursor_owned(me)
      if cursor_owned and me.in_town then
        m.data.cursor_wait = true
        return 'town', 'consumables retain their cursor request'
      end
      -- Her corpse before anything else: it lies where she came in, and she
      -- has nothing on until she has it.
      if flag('corpse_area') and me.in_town then return 'corpse' end
      -- Request a full quest record once before trusting the client's quest bits.
      if me.in_town and not m.data.quests_synced then return 'sync_quests' end
      -- Likewise the waypoint list is only current once a waypoint panel has
      -- opened this game (before that it is missing or left over from the last
      -- game): open the town's once per game, unless the goal is next door.
      -- Her points are never reset unasked (the maintainer, 2026-11-15:
      -- "Don't do this automatically. If the spec doesn't match then we
      -- should restart the character. There's no implicit respecs allowed
      -- going forward. Charon makes them infinite, but let's assume the
      -- normal behavior of 'only once'"; "we're going to use respecs at very
      -- specific points... I'll tell you when they need to be used"). A
      -- character whose points have strayed from the build order is not
      -- played on: the run is given up and says so. (The `respec` state
      -- below is for a reset the maintainer asks for; nothing leads to it.)
      -- Until then Akara's reset was taken whenever the points strayed.
      if me.in_town and not m.data.build_checked then
        m.data.build_checked = true
        local off, skill = combat:off_build()
        if off then
          bot.abort(me, tostring(skill) .. ' is off the build order; her points are not reset unasked, a new character is needed')
          return
        end
      end
      -- A Rogue hireling: extra damage, and monsters split their attention.
      -- Hired of Kashya from the build's `hireling` level, when she has the
      -- gold to spare for it, and for a build that says so one who shoots
      -- cold (the maintainer, 2026-11-15: "level until kashya organically
      -- offers a merc without the quest, then hire a cold merc and it's
      -- business as usual"). Not while one lies dead: she is brought back.
      local merc = town.mercenary()
      if (build.hireling or me.class ~= 'sorceress') and me.in_town and not m.data.hire_tried and (not merc or merc.dead)
        and me.level >= (build.hireling or 8) and not town.dead_mercenary()
        and RAVEN.liquid(me) >= HIRE_MIN_GOLD then
        m.data.hire_cold = build.hireling and true or nil
        return 'hire', build.hireling and 'a Rogue of Kashya, one who shoots cold' or nil
      end
      -- Blood Raven's reward is Kashya's to give: the Rogue.
      local raven = build.blood_raven and game.quest(RAVEN.quest)
      if me.in_town and raven and raven.reward_pending and not raven.completed and not m.data.raven_reward_tried then
        return 'raven_reward', 'Kashya, for Blood Raven'
      end
      -- Dead, she is brought back by Kashya on the next visit to town: in
      -- the first fifteen minutes with her she fell after two and was gone
      -- for the other thirteen.
      -- (One who fell in an earlier game is in no roster: the client has
      -- only that there is one to bring back, and what it costs.)
      local fallen = build.hireling and me.in_town and not m.data.revive_tried and town.dead_mercenary()
      if fallen and RAVEN.liquid(me) >= fallen.cost then
        return 'revive', string.format('Kashya, for the Rogue (%d gold)', fallen.cost)
      end
      -- And a Rogue who shoots fire is changed for one who shoots cold, at
      -- once, with the gold for it.
      if build.hireling and me.in_town and not m.data.hire_tried and merc and not merc.dead
        and RAVEN.cold(merc) == false and (flag('raven_hires') or 0) < RAVEN.hires
        and RAVEN.liquid(me) >= HIRE_MIN_GOLD then
        m.data.hire_cold = true
        return 'hire', 'a Cold Arrow Rogue in place of the Fire Arrow one'
      end
      -- Once per session: the list read then is kept in the store, and every
      -- waypoint activated since is recorded as it happens.
      if me.in_town and not m.data.waypoints_synced and not flag('waypoints_read') then
        local goal = next_goal(me) or CATACOMBS_4
        local route = travel.route(me.area, goal)
        if route and #route > 1 then return 'sync_waypoints' end
      end
      if quest_done(QUEST_ANDARIEL) then return 'done', 'Andariel quest credited' end
      -- One visit per town stay, so a failed sale cannot loop.
      if not me.in_town then m.data.town_done, m.data.revive_tried = nil, nil end
      -- An item left on the cursor (a change cut short, a game left in the
      -- middle of one) is put away before anything else: with her hands
      -- full she can do nothing.
      if not cursor_owned and me.cursor_item and not m.data.stow_failed then
        m.data.gear_change = nil
        return 'gear', 'an item left on the cursor'
      end
      -- Before anything is sold: what is better than what she wears goes on.
      local can_start_gear = not cursor_owned and (me.in_town or act.ready())
      local wear = can_start_gear and gear_plan(m, me)
      if wear and not me.cursor_item and (me.in_town or #combat:hostiles(me, GEAR.quiet) == 0) then
        m.data.gear_change = wear
        local off = {}
        for _, old in ipairs(wear.removes or {}) do off[#off + 1] = tostring(old.name) end
        return 'gear', string.format('%s (quality %s) into slot %d, %s %.1f -> %.1f%s', tostring(wear.item.name),
          tostring(wear.item.quality), wear.slot, tostring(wear.gain), wear.was or 0, wear.becomes or 0,
          #off > 0 and ', taking off ' .. table.concat(off, ' and ') or '')
      end
      -- Her Rogue gets the best of what remains in the pack after the player's change.
      local hers = can_start_gear and RAVEN.wear(m, me)
      if hers then
        m.data.gear_change = hers
        return 'gear', string.format('%s for the Rogue (%s)', tostring(hers.item.name), tostring(hers.gain))
      end
      if me.in_town and not m.data.town_done and visit:needs(me) then return 'town', 'heal and restock' end
      -- With the restock done and gold beyond the next one: the smith's stock, for her, once a game.
      if build.hireling and me.in_town and not m.data.rogue_shopped and merc and not merc.dead
        and RAVEN.liquid(me) >= RAVEN.shop and RAVEN.unfilled(merc) then
        if now() < (m.data.rogue_shop_after or 0) then return end -- (a moment in town, then back to the counter)
        return 'rogue_shop', 'Charsi, for the Rogue'
      end
      -- With the scrolls bought: what she found is read, and weighed on the next asking.
      if me.in_town and not me.cursor_item and services.scrolls('isc') > 0 and #unread(me) > 0 then
        return 'identify', string.format('%d to read', #unread(me))
      end
      for _, unit in ipairs(game.units('player')) do
        -- Our corpse in sight (for example brought to town by save and exit).
        if unit.name == me.name and unit.id ~= me.id then set_flag('corpse_area', me.area) end
      end
      if flag('corpse_area') then return 'corpse' end
      -- The Den's reward is Akara's to give, and a new game starts beside her.
      local den = game.quest(QUEST_DEN)
      if me.in_town and den and den.reward_pending and not den.completed and not m.data.den_reward_tried then
        return 'den_reward', 'Akara, for the Den'
      end
      local step, step_why = opening(m, me)
      if step then return step, step_why end
      local staging = m.data.boss_supply_stage
      if staging then
        if PROGRESS.supply_deficit() == 0 then
          m.data.boss_supply_stage, m.data.farm_commit = nil, nil
          print('andariel: carried supply reserve restored; resume the boss route')
        else
          staging.farm = PROGRESS.supply_farm(m, me, staging.farm)
          if not staging.farm then return 'save_exit', 'no unspent boss supply farm via a known waypoint' end
          return 'farm', 'supplies for Andariel via ' .. game.level_name(staging.farm.via)
        end
      end
      -- Blood Raven, once she is of the level for it: to the Burial Grounds
      -- like any goal, and the fight is the state's.
      if RAVEN.due(me) then
        if me.area == RAVEN.area then return 'raven', 'Blood Raven' end
        if me.in_town then
          local level = best_waypoint(RAVEN.area)
          if level then
            m.data.waypoint_to = level
            return 'take_waypoint', 'waypoint to ' .. game.level_name(level) .. ', for Blood Raven'
          end
        end
        -- On foot only from next door: from farther off she is taken from
        -- town, the next time she is there. (Due at level 6 in a Tower
        -- cellar, she set out to walk back through five levels and left the
        -- game on the stairs.)
        local route = travel.route(me.area, RAVEN.area)
        if route and #route > 0 and #route <= RAVEN.walk then
          trip:to(route[1].to)
          return 'travel', game.level_name(route[1].to) .. ', for Blood Raven'
        end
      end
      if build.follow_pay and quest_done(QUEST_DEN) then
        -- A boss is always fought once she stands on its level.
        if me.area == CATACOMBS_4 then return 'andariel' end
        local goal, trial = objective(m, me, nil, true)
        local sell, sell_why = cash_in(m, me)
        if sell then return sell, sell_why end
        if not goal then return 'save_exit', 'nothing left in this game that pays' end
        if goal.refresh then
          m.data.objective = nil
          return 'save_exit', goal.refresh
        end
        if trial then
          local baseline, chosen = trial.baseline, trial.chosen
          if baseline then
            print(string.format('objective: route_time_trial scope=completion_conditioned origin=%d baseline_area=%d baseline_family=%s baseline_via=%s baseline_seconds=%.6f trial_area=%d trial_family=%s trial_via=%s trial_seconds=%.6f comparison=executable baseline_edge_hops=%d baseline_kind_hops=%d trial_edge_hops=%d trial_kind_hops=%d',
              me.area, goal.area, baseline.family, tostring(baseline.via or 'none'), baseline.seconds,
              trial.area, chosen.family, tostring(chosen.via or 'none'), chosen.seconds,
              baseline.edge_hops, baseline.kind_hops, chosen.edge_hops, chosen.kind_hops))
          else
            local q = trial.acquisition
            print(string.format('objective: route_time_trial scope=optimistic_acquisition_sampled_walk origin=%d baseline_area=%d baseline_family=%s baseline_via=%d baseline_measured_walk_s=%.6f baseline_score=%.6f ignored=[%s] ignored_ride_prior_s=%.6f unpriced_walks=%d baseline_edge_hops=%d baseline_kind_hops=%d trial_area=%d trial_family=%s trial_via=%s trial_seconds=%.6f trial_score=%.6f comparison=executable_vs_acquisition',
              me.area, goal.area, q.entry, q.via, q.measured, trial.baseline_score, table.concat(q.ignored, ','),
              q.fixed, q.unpriced, q.directed, q.pooled, trial.area, chosen.family,
              tostring(chosen.via or 'none'), chosen.seconds, trial.score))
          end
          goal.area, goal.via = trial.area, trial.via
          goal.why = game.level_name(goal.area) .. ': completion-conditioned travel trial'
          PROGRESS.show(goal)
        end
        return 'farm', game.level_name(goal.area)
      end
      local optional_tower = build.tower_prep and me.class == 'sorceress' and me.difficulty == 0 and quest_done(QUEST_DEN)
      -- One descent only: the Countess's first drop funds the potions; repeats did not pay.
      if optional_tower and build.tower_prep == 'once' and (flag('tower_cleared') or quest_done(QUEST_TOWER))
        and not flag('tower_prep_done') then
        set_flag('tower_prep_done', true)
        set_flag('tower_prep', nil)
      end
      local tower_prep = false
      if optional_tower and me.level >= TOWER_PREP_START and not flag('tower_prep_done')
        and (flag('tower_prep') or me.area == 6 or known_waypoints()[6] or (me.area >= 20 and me.area <= COUNTESS_CELLAR)) then
        local choice = optional_tower_choice(m, me)
        tower_prep = choice == 'tower'
        if choice == 'progress' and me.area >= 20 and me.area <= COUNTESS_CELLAR then
          return 'save_exit', 'Tower strategy chose the main route; resume from town via waypoint'
        end
      end
      if tower_prep and m.data.countess_done then
        return 'save_exit', 'Tower strategy chose another descent; refresh the cleared Countess'
      end
      if m.data.countess_failed and (not optional_tower or tower_prep) then
        return 'save_exit', 'Countess search exhausted; abandon this attempt'
      end
      if me.area == CATACOMBS_4 then return 'andariel' end
      if me.area == DEN and not quest_done(QUEST_DEN) then return 'clear', 'Den of Evil' end
      local supply = supplies(me)
      local carried = supplies(me, true)
      local tower_descent = tower_prep and tower_descent_ready(me)
      if early_forward_ready(me) then
        set_flag('gold_farm', nil)
        m.data.farm_commit = nil
      elseif tower_descent then
        -- Packs can replenish a committed descent; recover when mana is actually low.
        set_flag('gold_farm', nil)
      else
        -- A resource sweep that yielded nothing is not repeated: a dry
        -- sorceress then refills at the healer by portal or a new game and
        -- keeps to the plan. Repeating it looped without funding a reserve.
        if carried >= SUPPLY_LOW then set_flag('farm_dry', nil) end
        local pays = not flag('farm_dry')
        if flag('gold_farm') and (carried >= recovery_target(me) or not pays) then set_flag('gold_farm', nil) end
        pays = pays and build.gold_farm ~= false
        if pays and not flag('gold_farm') and supply < SUPPLY_LOW and quest_done(QUEST_DEN) then set_flag('gold_farm', true) end
        if pays and tower_prep and carried < SUPPLY_LOW then set_flag('gold_farm', true) end
        local restock, restock_why = recovery_restock(m, me)
        if restock then return restock, restock_why end
      end
      -- Preparation starts at Black Marsh, never as an early detour; other
      -- builds retain their optional, level-appropriate resource run.
      local cellar = game.level_info(COUNTESS_CELLAR)
      local countess_ok = cellar and cellar.monster_level <= me.level + ENTER_ABOVE
        and travel.route(me.area, COUNTESS_CELLAR) ~= nil
      local countess = not m.data.countess_done and (tower_descent or carried >= SUPPLY_LOW)
        and ((tower_prep and not flag('gold_farm') and travel.route(me.area, COUNTESS_CELLAR) ~= nil)
          or (countess_ok and me.class ~= 'sorceress' and flag('gold_farm')))
      if countess and me.area == COUNTESS_CELLAR then return 'countess' end
      if not countess and flag('gold_farm') and me.area ~= DEN then
        if m.data.countess_done and me.class ~= 'sorceress' then return 'save_exit', 'Countess run done; a new game brings her back' end
        return 'farm', string.format('gold: %d mana potions in hand or affordable (%d gold)', supply, me.gold + (me.stash_gold or 0))
      end
      local goal, why
      if countess then
        goal = COUNTESS_CELLAR
        if bot.state == 'decide' and not m.data.countess_logged then
          m.data.countess_logged = true
          print(string.format('countess run (%d mana potions in hand or affordable, %d gold)', supply, me.gold + (me.stash_gold or 0)))
        end
      else
        -- A stop to level that is under way is seen through. Asked again from
        -- a waypoint on the way to the chosen area, the plan found the next
        -- hop easy, walked her back to the gate, and sent her off to level
        -- again: three times round at the Monastery Gate.
        local stop = m.data.farm_commit
        if stop and stop.mode == 'xp' and stop.gate and me.level < stop.gate
          and not (m.data.spent and m.data.spent[stop.area]) then
          return 'farm', 'levelling in ' .. game.level_name(stop.area)
        end
        goal, why = next_goal(me)
        if not goal then return 'farm', why end
      end
      return PROGRESS.toward(m, me, goal)
    end,
  },

  sync_quests = {
    enter = RAVEN.start_sync,
    tick = function(m)
      local state, why = RAVEN.sync(m)
      return state == 'done' and 'decide' or state, why
    end,
  },

  respec = {
    enter = function(m)
      m.data.talker, m.data.respec_request, m.data.respec_sent = services.new(), nil, nil
    end,
    tick = function(m)
      if m.data.panel_close then return RAVEN.close(m) end
      local me = game.me()
      if m.data.respec_request then
        local status, why = m.data.respec_request:tick()
        if status == 'pending' then return end
        m.data.respec_tried = true
        if status == 'failed' then return 'failed', 'explicit reset unconfirmed (' .. tostring(why) .. ')' end
        return RAVEN.close(m, 'decide', 'exact skill and stat reset confirmed', 'npc', m.data.respec_npc)
      end
      if m:elapsed() > 45000 then
        return RAVEN.close(m, 'failed', 'could not reach Akara for the requested reset')
      end
      local akara = m.data.talker:talk(me, 'Akara')
      if not akara then return end
      local request, why = RAVEN.reset(akara)
      if not request then return 'failed', 'explicit reset not sent: ' .. tostring(why) end
      m.data.respec_request, m.data.respec_npc, m.data.respec_sent = request, akara, true
      request:tick()
    end,
  },

  -- Hire the best affordable Rogue from Kashya (highest level, then life).
  hire = {
    enter = function(m)
      m.data.talker, m.data.hire_request = services.new(), nil
    end,
    tick = function(m)
      if m.data.panel_close then return RAVEN.close(m) end
      local me = game.me()
      if m.data.hire_request then
        local status, why = m.data.hire_request:tick()
        if status == 'pending' then return end
        m.data.hire_tried = true
        if status == 'done' and m.data.hire_cold then set_flag('raven_hires', nil) end
        -- The hire leaves client UI state (the hire list) that has no safe
        -- teardown: a new game resets it, and the Rogue comes along.
        return 'save_exit', status == 'done' and 'hired a Rogue; new game to reset the hire list'
          or 'Rogue hire failed (' .. tostring(why) .. '); new game to reset the hire list'
      end
      if m:elapsed() > 45000 then
        m.data.hire_tried = true
        return RAVEN.close(m, 'decide', 'could not hire a Rogue')
      end
      local kashya = m.data.talker:talk(me, 'Kashya')
      if not kashya then return end
      -- Opening her menu asks the server for the offers; they arrive shortly.
      local offers = town.hire_offers() or {}
      local gold = RAVEN.liquid(me) -- (never below what a restock costs, for any hireling)
      local best
      for _, offer in ipairs(offers) do
        -- (In place of a Rogue who shoots fire, only one who shoots cold.)
        if offer.cost <= gold and (not m.data.hire_cold or RAVEN.cold(offer))
          and (not best or offer.level > best.level
          or (offer.level == best.level and offer.life > best.life)) then
          best = offer
        end
      end
      if not best then
        if #offers > 0 or m:elapsed() > 20000 then
          m.data.hire_tried = true
          if m.data.hire_cold then set_flag('raven_hires', (flag('raven_hires') or 0) + 1) end
          return RAVEN.close(m, 'decide', #offers > 0 and 'no affordable Rogue' or 'no Rogues on offer')
        end
        return
      end
      print(string.format('hiring %s: level %d, life %d, %d gold', best.name, best.level, best.life, best.cost))
      m.data.hire_request = RAVEN.recruit(kashya, best)
      m.data.hire_request:tick()
    end,
  },

  sync_waypoints = {
    exit = function(m, to) MOVEMENT.retire(m, 'sync_waypoints', to) end,
    enter = function(m)
      m.data.wp_click, m.data.wp_spot = nil, nil
      m.data.sync_wp_mover = move.new({purpose = 'waypoint:walk'})
    end,
    tick = function(m)
      if m.data.panel_close and not MOVEMENT.pending(m) then return RAVEN.close(m) end
      local me = game.me()
      local click = m.data.wp_click
      local clicked, click_why
      if click then clicked, click_why = click:tick() end -- (stepped until it has seen its own proof)
      if game.ui('waypoint') then
        m.data.waypoints_synced = true
        local count = 0
        for level in pairs(game.waypoints() or {}) do
          set_flag('wp.' .. level, true)
          count = count + 1
        end
        set_flag('waypoints_read', true)
        return RAVEN.close(m, 'decide', count .. ' waypoints known', 'waypoint')
      end
      -- The click, proved (WAYPOINT.click): it opens the panel, above, or it
      -- has failed and that is said. (A clock of thirty seconds until then.)
      if not click then
        local wp = world.nearest(game.units('object'), me, function(o) return o.waypoint end)
        if wp and world.distance(me, wp) <= WAYPOINT.beside and map.line_of_sight(me.x, me.y, wp.x, wp.y) then
          if not act.ready() then return end -- in the middle of something: asked when she can act
          click = WAYPOINT.click(wp)
          m.data.wp_click = click
          clicked, click_why = click:tick()
        end
      end
      if click then
        if clicked == 'failed' then
          m.data.waypoints_synced = true
          return 'decide', 'could not open the town waypoint: ' .. tostring(click_why)
        end
        return
      end
      local spawn = waypoint_spawn(me.area)
      if not spawn then
        m.data.waypoints_synced = true
        return 'decide', 'no waypoint in town'
      end
      local spot = m.data.wp_spot
      if not spot then
        spot = move.beside(spawn.x, spawn.y, WAYPOINT.stand) or false
        m.data.wp_spot = spot
      end
      local walk = m.data.sync_wp_mover
      local walked = spot and walk:follow(spot.x, spot.y) or 'failed'
      if walked == 'failed' or walked == 'arrived' then
        m.data.waypoints_synced = true
        return 'decide', walked == 'arrived' and 'beside the town waypoint, and it is not in sight to click'
          or 'no way to the town waypoint: ' .. tostring(spot and walk.reason or 'no cell to stand on beside it')
      end
    end,
  },

  town = {
    tick = function(m)
      if m.data.cursor_wait and not (stock.cursor_owned and stock.cursor_owned(game.me())) then
        m.data.cursor_wait = nil
        return 'decide', 'consumable cursor ownership settled'
      end
      if visit:tick(game.me()) == 'done' then
        visit = new_visit()
        m.data.town_done = true
        local den = game.quest(QUEST_DEN)
        -- Akara can grant the point during shopping while the quest record is stale.
        if den and den.reward_pending and not den.completed and not m.data.den_reward_tried then
          return 'sync_quests', 'confirm the Den reward after town services'
        end
        return 'decide', 'town visit done'
      end
    end,
  },

  travel = {
    exit = function() trip:release_plan(true) end,
    tick = function(m)
      local me = game.me()
      travel_players(m, me)
      replan_around(me)
      if reflexes(me, opening_sight(me), true, OPENING.only(m, me)) then return end
      if select_waypoint(m, me, 'travel') then return 'activate_waypoint' end
      local restock, why = travel_restock(m, me)
      if restock then return restock, why end
      local status = AVOID.tick_trip(m, 'travel')
      if status == 'arrived' then
        m.data.failures = 0
        if flag('travel_reset_target') == me.area then
          set_flag('travel_resets', nil)
          set_flag('travel_reset_target', nil)
        end
        return 'decide'
      end
      if status == 'failed' then
        m.data.failures = (m.data.failures or 0) + 1
        print('travel failed: ' .. tostring(trip.reason))
        for _, o in ipairs(game.units('object')) do
          if world.distance(me, o) < 25 then
            print(string.format('  nearby object %d %s at %.0f: door %s, mode %d, subclass %s, open_warp %s',
              o.class_id, tostring(o.name), world.distance(me, o), tostring(o.door), o.mode, tostring(o.subclass), tostring(o.open_warp)))
          end
        end
        if m.data.failures > 3 then
          -- Reset transient obstructions, but earlier successful hops must not
          -- erase repeated failures at the same destination after rejoining.
          if flag('travel_reset_target') ~= trip.target then set_flag('travel_resets', nil) end
          set_flag('travel_reset_target', trip.target)
          set_flag('travel_resets', (flag('travel_resets') or 0) + 1)
          if flag('travel_resets') > 3 then return 'failed', trip.reason end
          return 'save_exit', 'cannot get through (' .. tostring(trip.reason) .. '); trying a new game'
        end
        map.invalidate()
        trip:to(trip.target)
      end
    end,
  },

  -- Detour for restart anchors; other waypoints are touched only on the route.
  activate_waypoint = {
    exit = function(m, to) MOVEMENT.retire(m, 'activate_waypoint', to) end,
    enter = function(m)
      players(m, 1)
      m.data.wp_since = now()
      local me = game.me()
      m.data.wp_timeout, m.data.wp_budget = m.data.wp_budget or waypoint_budget(me), nil
      if WAYPOINT_ANCHORS[me.area] or recovery_anchor(me) then m.data.wp_spawn = waypoint_spawn(me.area) end
      m.data.wp_mover, m.data.wp_try = move.new({async_routes = m.travel_deadline and map.begin_path ~= nil,
        purpose = 'waypoint:walk'}), 0
      m.data.wp_click, m.data.wp_near_at, m.data.wp_seen_at, m.data.wp_report_at = nil, nil, nil, nil
      m.data.wp_fill, m.data.wp_filled, m.data.wp_absent_since = nil, nil, nil
    end,
    tick = function(m)
      if m.data.panel_close and not MOVEMENT.pending(m) then return RAVEN.close(m) end
      local me = game.me()
      -- (The click is stepped until it has seen its own proof: that is where
      -- its outcome is logged and counted.)
      local clicked, click_why
      if m.data.wp_click then clicked, click_why = m.data.wp_click:tick() end
      if game.ui('waypoint') then
        local history = game.waypoints()
        if history and history[me.area] then set_flag('wp.' .. me.area, true) end
        local to, why = finish_waypoint(m, 'waypoint activated in ' .. game.level_name(me.area))
        return RAVEN.close(m, to, why, 'waypoint')
      end
      if m.data.wp_click then
        if clicked == 'failed' then
          m.data.wp_click = nil
          m.data.no_wp, m.data.wp_refused = me.area, me.area
          return finish_waypoint(m, 'the waypoint would not open: ' .. tostring(click_why))
        end
        return -- an issued click owns its reply/execution budget across the approach deadline
      end
      local spawn = m.data.wp_spawn
      local timeout = m.data.wp_timeout or OPTIONAL_WAYPOINT_MS
      if not spawn or now() - m.data.wp_since > timeout then
        m.data.no_wp = me.area
        return finish_waypoint(m, 'waypoint not reached in ' .. timeout / 1000 .. ' s')
      end
      if reflexes(me, opening_sight(me), true, OPENING.only(m, me)) then return end
      -- When the client is sent the waypoint's object, against when she came
      -- to where the map puts it: measured into the log each time, because
      -- the verdict below ("not seen") has been wrong (see the known issues).
      local wp = world.nearest(game.units('object'), me, function(o) return o.waypoint end)
      if not m.data.wp_near_at and world.distance(me, spawn) <= WAYPOINT.near then m.data.wp_near_at = now() end
      if wp and not m.data.wp_seen_at then
        m.data.wp_seen_at = now()
        print(string.format('waypoint: the client holds its object (class %s at (%d,%d), mode %s), %.1f from her and %.1f from where the map puts it, %s',
          tostring(wp.class_id), wp.x, wp.y, tostring(wp.mode), world.distance(me, wp), world.distance(wp, spawn),
          m.data.wp_near_at and string.format('%d ms after she came within %d subtiles of that spot', now() - m.data.wp_near_at, WAYPOINT.near)
            or 'before she was near that spot'))
      end
      -- Near the spot and the client still without the object: what it does
      -- hold, once a second, for whoever reads the log (see the known issues:
      -- she has stood beside the spot with no object of any kind near her).
      if not wp and m.data.wp_near_at and now() - (m.data.wp_report_at or 0) >= 1000 then
        m.data.wp_report_at = now()
        local held, near, nearest = 0, 0, nil
        for _, object in ipairs(game.units('object')) do
          held = held + 1
          if object.x then
            local d = world.distance(me, object)
            if d <= 60 then near = near + 1 end
            if not nearest or d < nearest then nearest = d end
          end
        end
        local asked, rx, ry, rw, rh = pcall(map.current_room)
        print(string.format('waypoint: not held yet %d ms after she came near: she at (%.1f,%.1f), %.1f from the spot, in room %s; the client holds %d objects, %d within 60 subtiles, the nearest %s',
          now() - m.data.wp_near_at, me.x, me.y, world.distance(me, spawn),
          asked and type(rx) == 'number' and string.format('(%d,%d) %dx%d', rx, ry, rw, rh)
            or asked and type(rx) == 'table' and string.format('(%s,%s) %sx%s', tostring(rx.x), tostring(rx.y), tostring(rx.width), tostring(rx.height)) or 'unknown',
          held, near, nearest and string.format('%.1f away', nearest) or 'none'))
      end
      -- The click, proved (WAYPOINT.click): the panel opens, above, or it failed.
      local click = m.data.wp_click
      if not click and wp and world.distance(me, wp) <= WAYPOINT.beside and map.line_of_sight(me.x, me.y, wp.x, wp.y)
        and act.ready() then
        local route = MOVEMENT.route(m, 'activate_waypoint')
        if route then route:stop() end
        click = WAYPOINT.click(wp)
        m.data.wp_click = click
        clicked, click_why = click:tick()
      end
      if click then
        if clicked == 'failed' then
          m.data.wp_click = nil
          m.data.no_wp, m.data.wp_refused = me.area, me.area -- the action has already exhausted its click budget
          return finish_waypoint(m, 'the waypoint would not open: ' .. tostring(click_why))
        end
        return
      end
      -- A waypoint's room that the server has shown and not yet filled
      -- (lib/roomsetup: the cause, and what was seen of it): she steps into a
      -- room beside one the server has not made, which has it fill every room
      -- that is waiting, and comes back. Asked once; proved by the room's
      -- objects. Until 2026-11-15 this was the waypoint that "is not there".
      local fill = m.data.wp_fill
      if fill then
        local filled, fill_why = fill:tick()
        if filled == 'pending' then return end
        m.data.wp_fill, m.data.wp_filled, m.data.wp_since, m.data.wp_absent_since = nil, filled, now(), nil
        if filled == 'failed' then
          m.data.no_wp = me.area -- for this game: its room could not be had filled
          require('lib.netlog').report('waypoint', spawn)
          return finish_waypoint(m, 'the waypoint room was not filled: ' .. tostring(fill_why))
        end
        return
      end
      -- Standing where the map places it without the game showing one.
      if world.distance(me, spawn) <= WAYPOINT_ABSENT_REACH and not world.nearest(game.units('object'), me,
        function(o) return o.waypoint end) then
        local roomsetup = require('lib.roomsetup')
        if not m.data.wp_filled and roomsetup.unfilled(spawn) then
          local route = MOVEMENT.route(m, 'activate_waypoint')
          if route then route:stop() end
          m.data.wp_fill = roomsetup.new(spawn)
          m.data.wp_fill:tick()
          return
        end
        m.data.wp_absent_since = m.data.wp_absent_since or now()
        if now() - m.data.wp_absent_since > WAYPOINT_ABSENT_MS then
          m.data.no_wp = me.area
          set_flag('no_wp.' .. me.area, true)
          -- What she saw, for whoever reads the log: the room is filled and
          -- holds no waypoint, which has no known cause (the maintainer,
          -- 2026-11-15: "I doubt that the waypoint didn't spawn... or that
          -- some other bug occurred": every case looked into so far was a
          -- room not yet filled, which is dealt with above).
          print(string.format('waypoint: none seen from (%.1f,%.1f), %.1f from where the map puts it (%d,%d)',
            me.x, me.y, world.distance(me, spawn), spawn.x, spawn.y))
          for _, preset in ipairs(map.presets(me.area)) do
            local info = preset.type == 'object' and game.object_info(preset.class_id)
            if info and info.waypoint then
              print(string.format('waypoint:   the map lists one (class %s) at (%d,%d), %.1f away', tostring(preset.class_id),
                preset.x, preset.y, world.distance(me, preset)))
            end
          end
          local seen = 0
          for _, object in ipairs(game.units('object')) do
            if object.x and world.distance(me, object) <= 40 then
              seen = seen + 1
              if seen <= 24 then
                print(string.format('waypoint:   the client holds %s (class %s, mode %s%s) at (%d,%d), %.1f away', tostring(object.name),
                  tostring(object.class_id), tostring(object.mode), object.waypoint and ', a waypoint' or '', object.x, object.y,
                  world.distance(me, object)))
              end
            end
          end
          print(string.format('waypoint:   %d objects within 40 subtiles of her', seen))
          -- And what the map lists there: with objects listed and none held,
          -- the client is without this ground's objects, whatever they are.
          local listed = 0
          for _, preset in ipairs(map.presets(me.area)) do
            if preset.type == 'object' and world.distance(me, preset) <= 40 then listed = listed + 1 end
          end
          print(string.format('waypoint:   the map lists %d objects within 40 subtiles of her; the client holds %d objects in all',
            listed, #game.units('object')))
          -- And what the server sent about that room: never shown, shown
          -- without the waypoint, or the waypoint made and taken back.
          require('lib.netlog').report('waypoint', spawn)
          return finish_waypoint(m, string.format('no waypoint at its map position (%d,%d)', spawn.x, spawn.y))
        end
      else
        m.data.wp_absent_since = nil
      end
      local mover_ = m.data.wp_mover
      mover_.route_deadline = m.travel_deadline
      if mover_.status ~= 'moving' then
        if mover_.status == 'failed' and not m.data.wp_logged then
          m.data.wp_logged = true
          print(string.format('activate_waypoint: no way to the waypoint at (%d,%d) from (%.0f,%.0f): %s',
            spawn.x, spawn.y, me.x, me.y, tostring(mover_.reason)))
        end
        -- Try the spawn, then spots in a ring around it.
        local try = m.data.wp_try
        local angle = try * math.pi / 4
        local radius = try == 0 and 0 or 8
        m.data.wp_try = (try + 1) % 9
        mover_:to(spawn.x + math.cos(angle) * radius, spawn.y + math.sin(angle) * radius)
      end
      mover_:tick()
    end,
  },

  -- A ride by waypoint: a click and a ride, each a request proved from what
  -- the client shows within frames of asking (WAYPOINT.click, WAYPOINT.ride;
  -- lib/action), and none taken on trust (the maintainer, 2026-11-15: "none
  -- of our actions should ever just 'assume it worked'"; "I personally can
  -- tell when something doesn't work almost immediately, I don't need 45
  -- damn seconds to figure out failing anything"). Until then the state had
  -- one clock of 45 seconds for all of it and asked again every three. A
  -- ride that fails says why, with what was seen, and is not asked for
  -- again that game (`wp_refused`).
  take_waypoint = {
    exit = function(m, to) MOVEMENT.retire(m, 'take_waypoint', to) end,
    enter = function(m)
      players(m, 1)
      m.data.wp_click, m.data.wp_ride, m.data.wp_spot = nil, nil, nil
      m.data.ride_mover = move.new({purpose = 'waypoint:walk'})
    end,
    tick = function(m)
      if m.data.panel_close and not MOVEMENT.pending(m) then return RAVEN.close(m) end
      local me = game.me()
      local to = m.data.waypoint_to
      local function off(why)
        set_flag('wp.' .. to, nil)
        wp_refused[to] = true -- not tried again this game
        return RAVEN.close(m, 'decide', why, 'waypoint')
      end
      -- (Each request is stepped until it has seen its own proof: that is
      -- where its outcome is logged and counted.)
      local click = m.data.wp_click
      local clicked, click_why
      if click then clicked, click_why = click:tick() end
      if m.data.wp_ride or game.ui('waypoint') then
        m.data.wp_ride = m.data.wp_ride or WAYPOINT.ride(to)
        local state, why = m.data.wp_ride:tick()
        if state == 'failed' then return off(string.format('no ride to %s: %s', game.level_name(to), why)) end
        if state == 'done' then return RAVEN.close(m, 'decide', 'arrived by waypoint', 'waypoint') end
        return
      end
      if me.area == to then return RAVEN.close(m, 'decide', 'arrived by waypoint', 'waypoint') end
      if not click then
        local wp = world.nearest(game.units('object'), me, function(o) return o.waypoint end)
        if wp and world.distance(me, wp) <= WAYPOINT.beside and map.line_of_sight(me.x, me.y, wp.x, wp.y) then
          if not act.ready() then return end -- in the middle of something: asked when she can act
          click = WAYPOINT.click(wp)
          m.data.wp_click = click
          clicked, click_why = click:tick()
        end
      end
      if click then
        if clicked == 'failed' then
          return off(string.format('the waypoint of %s would not open: %s', game.level_name(me.area), click_why))
        end
        return -- (open: the ride is asked for on the next tick)
      end
      -- Not in sight of it yet: to a cell she can stand on beside it (the
      -- waypoint fills its own; see move.beside). A walk there that fails
      -- is a failure of the ride, with the mover's own reason.
      local spawn = waypoint_spawn(me.area)
      if not spawn then return 'decide', 'no waypoint here' end
      local spot = m.data.wp_spot
      if not spot then
        spot = move.beside(spawn.x, spawn.y, WAYPOINT.stand) or false
        m.data.wp_spot = spot
        if not spot then return off(string.format('no cell to stand on within %d subtiles of the waypoint of %s at (%d,%d)',
          WAYPOINT.stand, game.level_name(me.area), spawn.x, spawn.y)) end
      end
      local walk = m.data.ride_mover
      local walked = walk:follow(spot.x, spot.y)
      if walked == 'failed' then
        return off(string.format('no way to the waypoint of %s: %s', game.level_name(me.area), tostring(walk.reason)))
      end
      if walked == 'arrived' then
        -- Beside it and it is not in the client, or not in sight: said, not waited out.
        local wp = world.nearest(game.units('object'), me, function(o) return o.waypoint end)
        return off(string.format('she stands beside where the waypoint of %s is, at (%.1f,%.1f), and %s', game.level_name(me.area), me.x, me.y,
          wp and string.format('it is %.1f off at (%d,%d), out of sight', world.distance(me, wp), wp.x, wp.y) or 'the client holds no waypoint'))
      end
    end,
  },

  -- The opening's portal: walk to the Den's entrance and read the scroll there.
  den_marker = {
    exit = function(m, to) MOVEMENT.retire(m, 'den_marker', to) end,
    enter = function(m)
      players(m, 1)
      local route = travel.route(2, DEN)
      local hop = route and route[1]
      m.data.marker_spot = hop and hop.to == DEN and { x = hop.x, y = hop.y } or nil
      m.data.marker_mover = move.new({async_routes = m.travel_deadline and map.begin_path ~= nil,
        purpose = 'travel:den marker'})
      m.data.marker_read, m.data.marker_fails = nil, 0
    end,
    tick = function(m)
      local me = game.me()
      local spot = m.data.marker_spot
      local function drop(why)
        m.data.opening_off = true
        return 'decide', why
      end
      if me.area ~= 2 or not spot then return drop('no way to the Den entrance from here') end
      -- The reading of the scroll, proved (PORTAL.read): her portal stands,
      -- or it has failed and that is said. Until 2026-11-15 a reading was
      -- given four seconds and made three times.
      local reading = m.data.marker_read
      if reading then
        local state, why = reading:tick()
        if state == 'done' then
          local portal = PORTAL.own(me)
          m.data.den_marker = { x = portal.x, y = portal.y }
          print(string.format('opening: town portal stands at (%.0f,%.0f), %.1f from the Den entrance',
            portal.x, portal.y, world.distance(portal, spot)))
          return 'decide', 'the portal by the Den stands'
        end
        if state == 'failed' then return drop('the town portal would not open: ' .. tostring(why)) end
        return
      end
      if reflexes(me, CLEAR_SIGHT, true, OPENING.only(m, me)) then return end
      if world.distance(me, spot) > OPENING.reach then
        local walk = m.data.marker_mover
        walk.route_deadline = m.travel_deadline
        if walk.status ~= 'moving' then
          if walk.status == 'failed' then
            m.data.marker_fails = m.data.marker_fails + 1
            if m.data.marker_fails >= 3 then return drop('cannot reach the Den entrance: ' .. tostring(walk.reason)) end
            map.invalidate()
          end
          walk:to(spot.x, spot.y)
        end
        walk:tick()
        return
      end
      if not act.ready() then return end -- in the middle of something: asked when she can act
      local route = MOVEMENT.route(m, 'den_marker')
      if route then route:stop() end
      m.data.marker_read = PORTAL.read()
      local state, why = m.data.marker_read:tick()
      if state == 'failed' then return drop('the town portal would not open: ' .. tostring(why)) end
    end,
  },

  -- With the portal by the Den standing: the Blood Moor is cleared, all of
  -- it, as a place where everything must die (see OPENING.clear_moor).
  opening_clear = {
    enter = function(m)
      players(m, 1)
      explorer = explore.new(game.me().area, nil, solid_zones, avoid_zones)
    end,
    tick = function(m)
      local me = game.me()
      if me.area ~= 2 then return 'decide' end
      -- Her first spell and her potions: that is what the Moor is cleared for.
      if me.level >= OPENING.level and means(me) >= OPENING.stock then
        m.data.moor_cleared = true
        print(string.format('opening: level %d and stocked (%d mana doses within her means: %d gold, %d in her pack) after %d kills',
          me.level, means(me), stock.gold(me), pack_value(), combat.kills))
        return 'decide', 'level 2 and stocked: on to the Cold Plains'
      end
      note_packs(me)
      if reflexes(me, CLEAR_SIGHT) then return end
      if explorer:tick(me, bot.explore_deadline) == 'done' then
        m.data.moor_cleared = true
        print(string.format('opening: the Blood Moor is cleared (level %d, %d kills, %d gold)', me.level, combat.kills, stock.gold(me)))
        return 'decide', 'Blood Moor cleared'
      end
    end,
  },

  -- Scrolls of identify read on what she found: one request, then the wait
  -- to see the item known.
  identify = {
    enter = function(m)
      m.data.read_at, m.data.read_item, m.data.read_since = 0, nil, nil
    end,
    tick = function(m)
      local me = game.me()
      -- (Her tome while it holds a reading, a loose scroll otherwise.)
      local scroll
      for _, item in ipairs(game.items()) do
        if item.location == 'container' and item.page == 0 then
          if item.code == 'ibk' and (item.quantity or 0) > 0 then scroll = item; break end
          if item.code == 'isc' then scroll = scroll or item end
        end
      end
      local target = unread(me)[1]
      if not scroll or not target or me.cursor_item then return 'decide', 'nothing more to read' end
      if m.data.read_item ~= target.id then m.data.read_item, m.data.read_since = target.id, now() end
      if now() - m.data.read_since > READ.ms then
        m.data.read_failed = m.data.read_failed or {}
        m.data.read_failed[target.id] = true
        print('identify: ' .. tostring(target.name) .. ' would not be read')
        return
      end
      if act.ready() and now() - m.data.read_at >= READ.step_ms then
        print('identify: reading ' .. tostring(target.name))
        act.identify(target, scroll)
        m.data.read_at = now()
      end
    end,
  },

  -- One change of gear: the item onto the cursor, into its slot, and what
  -- came off into the pack. Each step is a request; the next waits to see it done.
  gear = {
    exit = function(_, to) if to ~= 'decide' then trip:discard_leg_resume() end end,
    enter = function(m)
      m.data.gear_step = 'lift'
      m.data.gear_lift, m.data.gear_equip, m.data.gear_stow = nil, nil, nil
      m.data.gear_owned, m.data.gear_recovery, m.data.gear_displaced = nil, nil, nil
      m.data.gear_lineage = nil
      m.data.gear_refused, m.data.gear_equipped = nil, nil
    end,
    tick = function(m)
      local me = game.me()
      GEAR.check(me, m)
      local change = m.data.gear_change
      if stock.cursor_owned and stock.cursor_owned(me) then
        -- A conflict only once a gear request is out: a change merely planned waits for
        -- the cursor (decide starts no gear while consumables hold it). A healing potion
        -- from the pack took the cursor in the tick after a change was planned (seed 2025).
        if m.data.gear_owned or m.data.gear_lift or m.data.gear_equip or m.data.gear_stow then
          error('gear: cursor ownership conflicts with consumables; both requests retained')
        end
        m.data.gear_change = nil
        return 'decide', 'consumables retain their cursor request'
      end
      local function held()
        for _, item in ipairs(game.items()) do if item.location == 'cursor' then return item end end
      end
      local function owned(id, owner)
        for _, item in ipairs(game.items(owner)) do if item.id == id then return item end end
      end
      -- A sent request has no negative receipt: timeout cannot authorize cursor rollback.
      -- Stop with ownership intact; a late exact effect can settle if execution resumes.
      local function settle(request, kind)
        if request.state == 'failed' and request.spec.done() then
          print('gear: late ' .. kind .. ' effect confirmed after ' .. tostring(request.why))
          return 'done'
        end
        local status, why = request:tick()
        if status == 'failed' and request.sends > 0 then
          GEAR.record(m, kind, m.data.gear_request_item or { id = m.data.gear_owned },
            m.data.gear_return_x, m.data.gear_return_y, why)
          error('gear: unresolved ' .. kind .. ' (' .. tostring(why) .. '); cursor ownership retained')
        end
        return status, why
      end
      local function over(why, failed)
        if failed and change then
          m.data.gear_failed = m.data.gear_failed or {}
          m.data.gear_failed[change.item.id] = true
        end
        outfit_seen.key = nil
        GEAR.clear()
        m.data.gear_change, m.data.gear_owned, m.data.gear_recovery = nil, nil, nil
        m.data.gear_lineage = nil
        if me.in_town and not failed then
          m.data.town_done = nil
          visit = new_visit()
        end
        return 'decide', why
      end
      if m.data.gear_stow then
        local status, why = settle(m.data.gear_stow, 'placement')
        if status == 'pending' then return end
        if status == 'failed' then error('gear: cursor placement refused (' .. tostring(why) .. '); ownership retained') end
        m.data.gear_stow, m.data.gear_owned = nil, nil
      end
      local item = held()
      if not change then
        if not item and not m.data.gear_owned then GEAR.clear(); return 'decide' end
        if not item then error('gear: owned cursor item is not accounted for') end
        m.data.gear_owned = m.data.gear_owned or item.id
      else
        if m.data.gear_step == 'lift' then
          if m.data.gear_lift then
            local status, why = settle(m.data.gear_lift, 'lift')
            if status == 'pending' then return end
            if status == 'failed' then return over('item lift refused (' .. tostring(why) .. ')', true) end
            m.data.gear_step = 'wear'
            return
          end
          if item and item.id ~= change.item.id then error('gear: unrelated cursor item; change retained') end
          if m:elapsed() > GEAR.ms and not item then return over('the change of gear did not go through', true) end
          if not me.in_town and not item and not act.ready() then return end
          -- The server takes gear from the cursor to her only while she stands in the
          -- player's room or a neighbouring one, and ignores it otherwise without an
          -- answer (town.mercenary().near): nothing is lifted until she is there.
          if change.hireling and not item then
            local merc = town.mercenary()
            if not (merc and merc.near and not merc.dead) then return end
          end
          m.data.gear_owned = change.item.id
          m.data.gear_recovery = { id = change.item.id, page = change.item.page,
            x = change.item.grid_x, y = change.item.grid_y }
          m.data.gear_lift = action.new {
            name = 'lift equipment',
            ready = function()
              if held() then return false, 'the cursor is occupied' end
              local source = owned(change.item.id)
              return source and source.location == 'container' and source.page == 0,
                'the intended item is not in the player inventory'
            end,
            send = function()
              GEAR.record(m, 'lift', change.item)
              return act.pick_item(change.item)
            end,
            done = function() local cursor = held(); return cursor and cursor.id == change.item.id end,
          }
          m.data.gear_lift:tick()
          return
        end
        if m.data.gear_step == 'wear' then
          if not m.data.gear_equip then
            if m:elapsed() > GEAR.ms then
              m.data.gear_refused, m.data.gear_step = true, 'stow'
            else
              local displaced = {}
              if change.hireling then
                local worn = RAVEN.worn(change.hireling)
                local old = change.slot == 4 and (worn[4] or worn[5]) or worn[change.slot]
                if old then displaced[old.id] = true end
              else
                -- The gear plan's removes come from the native equip action, not both hands.
                for _, old in ipairs(change.removes or {}) do displaced[old.id] = true end
              end
              m.data.gear_displaced = displaced
              m.data.gear_equip = action.new {
                name = change.hireling and 'equip the Rogue' or 'equip the player',
                ready = function()
                  local cursor = held()
                  if not (cursor and cursor.id == change.item.id) then return false, 'the intended item is not on the cursor' end
                  if change.hireling then
                    local merc = town.mercenary()
                    if not (merc and merc.near and not merc.dead) then return false, 'the Rogue is not beside her' end
                  end
                  return true
                end,
                send = function()
                  if change.hireling then m.data.gear_lineage = GEAR.merc_before(change) end
                  GEAR.record(m, 'equip', change.item)
                  if change.hireling then return town.mercenary_equip() end
                  return act.equip(change.slot)
                end,
                done = function()
                  if change.hireling then return GEAR.merc_done(m, change) end
                  local worn, cursor = owned(change.item.id, change.hireling), held()
                  if not (worn and worn.location == 'equipped' and worn.body_location == change.slot)
                    or cursor and (cursor.id == change.item.id or not displaced[cursor.id]) then return false end
                  -- New-slot and old-item packets can arrive separately; account for every displaced ID.
                  for id in pairs(displaced) do
                    local old = owned(id)
                    if not old or not (old.location == 'cursor' or old.location == 'container' and old.page == 0) then return false end
                  end
                  return true
                end,
                seen = function()
                  local worn, cursor = owned(change.item.id, change.hireling), held()
                  -- What the client now says of the same click, and what it would say
                  -- without her requirements (an equip went unanswered once in 218).
                  local now_action, any_action
                  if cursor and not change.hireling then
                    local ok_now, a1 = pcall(act.equip_action, cursor, change.slot)
                    local ok_any, a2 = pcall(act.equip_action, cursor, change.slot, true)
                    now_action, any_action = ok_now and a1 or 'error', ok_any and a2 or 'error'
                  end
                  local live = game.me()
                  return string.format('item=%s owner=%s slot=%s/%s cursor=%s action=%s/%s str=%s dex=%s mode=%s',
                    tostring(change.item.id), tostring(change.hireling and change.hireling.id or me.id),
                    tostring(worn and worn.body_location), tostring(change.slot), tostring(cursor and cursor.id),
                    tostring(now_action), tostring(any_action), tostring(live and live.strength), tostring(live and live.dexterity),
                    tostring(live and live.mode))
                end,
              }
            end
          end
          if m.data.gear_equip then
            -- The server refuses an equip without a word when her interaction
            -- record (stash, NPC, waypoint) names a unit that is gone
            -- (CheckItemMovePermission, 0x535610, from SCMD_0x1D 0x54AF50), and
            -- it answers one client's requests in order. So with the item still
            -- on her cursor and not worn, the placement back into the pack that
            -- follows proves the equip was refused, not pending: had it applied
            -- late, that placement would not be answered as one. Once in 218
            -- equips; it had ended the run.
            local request = m.data.gear_equip
            if not change.hireling and request.state ~= 'failed' then
              local status, why = request:tick()
              if status == 'failed' and request.sends > 0 then
                local cursor, worn = held(), owned(change.item.id)
                if cursor and cursor.id == change.item.id and not (worn and worn.location == 'equipped') then
                  print('gear: equip of ' .. tostring(change.item.name) .. ' went unanswered (' .. tostring(why)
                    .. '); it is still on the cursor, so it goes back to the pack')
                  m.data.gear_refused, m.data.gear_step = true, 'stow'
                  m.data.gear_equip = nil
                  return
                end
              end
              if status == 'pending' then return end
            end
            local status = settle(request, 'equip')
            if status == 'pending' then return end
            if status == 'done' then m.data.gear_equipped = true else m.data.gear_refused = true end
            m.data.gear_step = 'stow'
          end
        end
        item = held()
        if item then
          local ours = m.data.gear_refused and item.id == change.item.id
            or m.data.gear_equipped and (m.data.gear_displaced or {})[item.id]
          if not ours then error('gear: unrelated cursor item after equip; ownership retained') end
          m.data.gear_owned = item.id
        elseif m.data.gear_equipped then
          if not change.hireling then
            m.data.gear_off = m.data.gear_off or {}
            for _, old in ipairs(change.removes or {}) do m.data.gear_off[old.id] = true end
          end
          return over((change.hireling and 'her Rogue is wearing ' or 'wearing ') .. tostring(change.item.name))
        elseif m.data.gear_refused and not m.data.gear_owned then
          return over(tostring(change.item.name) .. ' would not go on', true)
        else
          error('gear: intended equipment is not accounted for; ownership retained')
        end
      end
      if item.id ~= m.data.gear_owned then error('gear: cursor ownership changed before placement') end
      local recovery = m.data.gear_refused and m.data.gear_recovery
      local x, y
      if recovery and recovery.id == item.id and recovery.page == 0 then x, y = recovery.x, recovery.y end
      if x == nil then x, y = gear_lib.free_cell(item.width or 1, item.height or 1) end
      if x == nil or y == nil then
        m.data.stow_failed = true
        error('gear: no inventory cell for owned cursor item ' .. tostring(item.id))
      end
      local id = item.id
      m.data.gear_return_x, m.data.gear_return_y = x, y
      m.data.gear_stow = action.new {
        name = 'stow equipment',
        ready = function() local cursor = held(); return cursor and cursor.id == id, 'cursor ownership changed' end,
        send = function()
          GEAR.record(m, 'placement', item, x, y)
          return act.place_item(item, 'inventory', x, y)
        end,
        done = function()
          local placed = owned(id)
          return placed and placed.location == 'container' and placed.page == 0 and placed.grid_x == x and placed.grid_y == y
        end,
        seen = function()
          local placed = owned(id)
          return string.format('item=%s location=%s page=%s cell=%s,%s wanted=%s,%s', tostring(id),
            tostring(placed and placed.location), tostring(placed and placed.page), tostring(placed and placed.grid_x),
            tostring(placed and placed.grid_y), tostring(x), tostring(y))
        end,
      }
      m.data.gear_stow:tick()
    end,
  },

  -- The Blood Moor, searched for what its monsters and chests give, until
  -- she can pay for her potions or there is no more of it.
  opening_moor = {
    enter = function(m)
      players(m, 1)
      explorer = explore.new(game.me().area, nil, solid_zones, avoid_zones)
      explorer.accept = function(unit) return worth(game.me(), unit) end
    end,
    tick = function(m)
      local me = game.me()
      if me.area ~= 2 then return 'decide' end
      if means(me) >= SUPPLY_OK then
        m.data.moor_done = true
        return 'decide', string.format('%d gold and what sells for %d: on to the Cold Plains', stock.gold(me), pack_value())
      end
      note_packs(me)
      if reflexes(me, CLEAR_SIGHT, true) then return end
      if explorer:tick(me, bot.explore_deadline) == 'done' then
        m.data.moor_done = true
        return 'decide', 'Blood Moor searched'
      end
    end,
  },

  -- In town with the portal by the Den still open: find it and step through.
  den_return = {
    exit = function(m, to) MOVEMENT.retire(m, 'den_return', to) end,
    enter = function(m)
      players(m, 1, true) -- the Den is cleared at one player, and it spawns as she comes through
      m.data.return_mover, m.data.return_step, m.data.return_spot = move.new({purpose = 'waypoint:portal walk'}), nil, 0
    end,
    tick = function(m)
      local me = game.me()
      local function done(why)
        m.data.den_marker, m.data.opening_off = nil, true
        return 'decide', why
      end
      -- The step through it, proved (PORTAL.through): she is in the Blood Moor, or
      -- it failed and that is said. (Until 2026-11-15 the portal was clicked
      -- every second and a half, and the whole errand given 45 seconds.)
      local stepping = m.data.return_step
      local stepped, step_why
      if stepping then stepped, step_why = stepping:tick() end
      if me.area == 2 then return done('at the Den by the portal') end
      if not me.in_town then
        return 'save_exit', 'the portal to the Den reached unexpected area ' .. tostring(me.area)
          .. ' (' .. tostring(step_why or 'expected the Blood Moor') .. ')'
      end
      if stepping then
        if stepped == 'failed' then
          return done('the portal to the Den would not take her (' .. tostring(step_why) .. '); walking')
        end
        return
      end
      local portal = world.nearest(game.units('object'), me, function(o)
        return o.portal and (o.owner_name == me.name or (o.class_id == 59 and o.owner_name == '' and o.destination == 2))
      end)
      local walk = m.data.return_mover
      if portal then
        if world.distance(me, portal) <= WAYPOINT.beside and map.line_of_sight(me.x, me.y, portal.x, portal.y) then
          if not act.ready() then return end -- in the middle of something: asked when she can act
          m.data.return_step = PORTAL.through(portal, 2)
          stepped, step_why = m.data.return_step:tick()
          if stepped == 'failed' then
            return done('the portal to the Den would not take her (' .. tostring(step_why) .. '); walking')
          end
          return
        end
        if walk.status ~= 'moving' or m.data.return_to ~= portal.id then
          if walk.status == 'failed' and m.data.return_to == portal.id then
            return done('no way to her portal in town (' .. tostring(walk.reason) .. '); walking')
          end
          m.data.return_to = portal.id
          walk:to(portal.x, portal.y)
        end
        walk:tick()
        return
      end
      -- Units are only known near the player. Portals open where a game
      -- starts and where the last one stood.
      local spots = {}
      if flag('portal_x') then spots[#spots + 1] = { x = flag('portal_x'), y = flag('portal_y') } end
      if me0.in_town then spots[#spots + 1] = { x = me0.x, y = me0.y } end
      local spot = spots[m.data.return_spot + 1]
      if not spot then return done('the portal to the Den is not in town; walking') end
      if world.distance(me, spot) < 4 or walk.status == 'failed' then
        m.data.return_spot = m.data.return_spot + 1
        walk:stop()
        return
      end
      if walk.status ~= 'moving' then walk:to(spot.x, spot.y) end
      walk:tick()
    end,
  },

  -- The Burial Grounds: find Blood Raven and kill her. She raises the dead of
  -- her graveyard for as long as she lives, so she is the target as a shaman
  -- is (value's resurrectors; combat:fight reaches her through what stands
  -- in the way), and what comes near meanwhile is fought with her. Dead, she
  -- is reported in the next game, which starts beside Kashya.
  raven = {
    enter = function(m)
      players(m, 1)
      explorer = explore.new(RAVEN.area, true)
      m.data.raven_dead, m.data.raven_engaged = nil, nil
      -- Each time she comes for Blood Raven at this level: the first, and
      -- once more after each trip to town out of the fight.
      local key = 'raven_trips.' .. game.me().level
      set_flag(key, (flag(key) or 0) + 1)
    end,
    tick = function(m)
      local me = game.me()
      if me.area ~= RAVEN.area then return 'decide' end
      -- A fight that keeps sending her to town is put off until her next
      -- level, as one that ends in chickens is. At level 5, the first run
      -- with the quest moved there, she spent eleven minutes and 800 gold on
      -- three trips with her pool full throughout: no volley is cast at one
      -- monster from nine subtiles, the walk up to an archer who takes a
      -- seventh of her life a second was never the better choice, and
      -- nothing ended it.
      if (flag('raven_trips.' .. me.level) or 0) > RAVEN.trips and not m.data.raven_dead then
        set_flag('raven_fails.' .. me.level, RAVEN.tries)
        return 'decide', string.format('Blood Raven is put off until the next level: %d trips to town out of her fight', RAVEN.trips)
      end
      local her = world.nearest(game.units('monster'), me, function(u) return u.name == RAVEN.name end)
      if (her and not her.alive) or quest_done(RAVEN.quest) then m.data.raven_dead = true end
      if m.data.raven_dead then
        if reflexes(me, TRAVEL_SIGHT) then return end
        if gather:nearby(me) then
          gather:tick(me)
          return
        end
        return 'save_exit', 'Blood Raven is dead; a new game starts beside Kashya'
      end
      if not m.data.raven_engaged then
        local restock, why = boss_restock(m, me)
        if restock then return restock, why end
      end
      if her and her.alive and world.distance(me, her) < 25 and map.line_of_sight(me.x, me.y, her.x, her.y) then
        if not m.data.raven_engaged then
          m.data.raven_engaged = true
          print(string.format('raven: %s seen at %.0f, life %.0f, %.1f life a second from her', RAVEN.name,
            world.distance(me, her), value.life(her), value.dps(her)))
        end
        combat:fight(me, 25, function(u) return u.id == her.id or world.distance(me, u) <= ADDS_SIGHT end)
        return
      end
      if reflexes(me, TRAVEL_SIGHT) then return end
      if explorer:tick(me, bot.explore_deadline) == 'done' then
        set_flag('raven_fails.' .. me.level, (flag('raven_fails.' .. me.level) or 0) + 1)
        return 'decide', 'the Burial Grounds searched and Blood Raven not found'
      end
    end,
  },

  -- Charsi's stock, for her Rogue: the best thing she may wear that betters
  -- what she has, bought with gold beyond a restock. Worn on the next asking.
  rogue_shop = {
    enter = function(m)
      m.data.talker, m.data.trade_at, m.data.rogue_bought = services.new(), nil, nil
      m.data.rogue_purchase_count, m.data.rogue_pending, m.data.rogue_refused = 0, {}, {}
    end,
    tick = function(m)
      if m.data.panel_close then return RAVEN.close(m) end
      local me = game.me()
      local with = town.mercenary()
      -- Her bow, her armour and her helm at the one counter: each thing
      -- bought is waited for, noted as what the Rogue will have in that
      -- slot, and the stock gone through again, until nothing betters what
      -- she has or the gold above a restock is gone. They are handed over
      -- afterwards from the current pack, after the player's gear. Leaving after each
      -- to hand it over and talking to the smith again a moment later got
      -- no menu, the talk's key for skipping a speech opened the pause menu
      -- instead, and the run sat there (2026-11-15, twice).
      local bought = m.data.rogue_bought
      if bought then
        local status, why = bought.action:tick()
        if status == 'pending' then return end
        m.data.rogue_bought = nil
        if status == 'failed' then
          m.data.rogue_refused[bought.id] = true
          m.data.rogue_shopped = true
          return RAVEN.close(m, 'decide', 'Rogue purchase failed (' .. tostring(why) .. ')')
        end
        m.data.rogue_purchase_count = m.data.rogue_purchase_count + 1
        m.data.rogue_pending[bought.slot] = bought.figures
      end
      if not me.in_town or not with or with.dead or m:elapsed() > 30000 then
        m.data.rogue_shopped = true
        return RAVEN.close(m, 'decide', m:elapsed() > 30000 and 'Rogue shopping deadline reached' or 'Charsi not reached')
      end
      local charsi = m.data.talker:talk(me, 'Charsi')
      if not charsi then return end
      if not game.ui('npc_shop') then
        if now() - (m.data.trade_at or 0) >= 500 then
          town.trade(charsi)
          m.data.trade_at = now()
        end
        return
      end
      -- (Within the gold above a restock, and with room in her pack for it:
      -- a Cap bought with the pack full never arrived.)
      local spare = RAVEN.liquid(me)
      local pick = RAVEN.better(with, game.items(charsi), function(item)
        return not m.data.rogue_refused[item.id] and town.price(item, charsi, 'buy') <= spare
          and gear_lib.free_cell(item.width or 2, item.height or 3) ~= nil
      end, true, m.data.rogue_pending, true, function(item) return town.price(item, charsi, 'buy') end)
      if pick then
        local price = town.price(pick.item, charsi, 'buy')
        print(string.format('rogue: buying %s for her (%s%s; %d gold of %d to spare)', tostring(pick.item.name), tostring(pick.gain),
          pick.slot ~= 4 and string.format(', %.0f effective life', pick.ehp) or '', price, spare))
        local had = {}
        for _, item in ipairs(game.items()) do had[item.id] = true end
        local purchase = { id = pick.item.id, code = pick.item.code, class_id = pick.item.class_id, slot = pick.slot,
          figures = pick.figures,
          balance = me.gold + (me.stash_gold or 0) - price }
        purchase.action = action.new {
          name = 'buy Rogue equipment',
          send = function() town.buy(charsi, pick.item) end,
          done = function()
            purchase.arrived = nil
            -- shortcut: no receipt GUID; serialized code/class plus debit until concurrent arrivals need distinction.
            for _, item in ipairs(game.items()) do
              if item.location == 'container' and item.page == 0 and not had[item.id]
                and item.code == purchase.code and item.class_id == purchase.class_id
                and (not purchase.received or item.id == purchase.received) then
                purchase.received, purchase.arrived = item.id, item
                break
              end
            end
            local current = game.me()
            return purchase.arrived ~= nil and current.gold + (current.stash_gold or 0) <= purchase.balance
          end,
          busy = function() return purchase.received ~= nil end,
          limit = 20 + 10, -- gold's vitals sync cycle plus action's delivery allowance
          seen = function()
            local current = game.me()
            return string.format('item=%s code=%s class=%s gold=%d/%d', tostring(purchase.received),
              tostring(purchase.code), tostring(purchase.class_id), current.gold + (current.stash_gold or 0), purchase.balance)
          end,
        }
        m.data.rogue_bought = purchase
        purchase.action:tick()
        return
      end
      -- A thing is only bought with room for it in her pack, and what was
      -- bought takes that room until it is handed over: so with something
      -- bought and a slot still empty she comes back once it is on the
      -- Rogue (the maintainer, 2026-11-15: "before buying items we should
      -- probably make sure we have pack space for them"). Not at once:
      -- spoken to again in the moment her shop closed, the smith gave no
      -- menu. A visit that buys nothing is the last of the game.
      if m.data.rogue_purchase_count > 0 then
        m.data.rogue_shop_after = now() + RAVEN.again_ms
        return RAVEN.close(m, 'decide', string.format('%d bought at Charsi for the Rogue', m.data.rogue_purchase_count))
      end
      m.data.rogue_shopped = true
      return RAVEN.close(m, 'decide', 'nothing at Charsi the Rogue would do better with')
    end,
  },

  -- Kashya brings a dead Rogue back, for gold.
  revive = {
    enter = function(m) m.data.talker, m.data.revive_request = services.new(), nil end,
    tick = function(m)
      if m.data.panel_close then return RAVEN.close(m) end
      local me = game.me()
      if m.data.revive_request then
        local status, why = m.data.revive_request:tick()
        if status == 'pending' then return end
        m.data.revive_tried = true
        return RAVEN.close(m, 'decide', status == 'done' and 'the Rogue is back' or 'Kashya did not bring the Rogue back (' .. tostring(why) .. ')')
      end
      if not town.dead_mercenary() then
        m.data.revive_tried = true
        return RAVEN.close(m, 'decide', 'no dead Rogue to bring back')
      end
      if not me.in_town or m:elapsed() > 30000 then
        m.data.revive_tried = true
        return RAVEN.close(m, 'decide', 'Kashya not reached')
      end
      local kashya = m.data.talker:talk(me, 'Kashya')
      if not kashya then return end
      m.data.revive_request = RAVEN.recruit(kashya)
      m.data.revive_request:tick()
    end,
  },

  raven_reward = {
    enter = function(m) m.data.reward = { quest = RAVEN.quest, started = now() } end,
    tick = function(m)
      local status, why = RAVEN.reward(m, RAVEN.quest, 'Kashya')
      if status == 'failed' then return 'save_exit', why end
      if status ~= 'done' then return end
      m.data.raven_reward_tried = true
      return 'decide', 'Blood Raven reward confirmed by the quest record'
    end,
  },

  den_reward = {
    enter = function(m) m.data.reward = { quest = QUEST_DEN, started = now() } end,
    tick = function(m)
      local status, why = RAVEN.reward(m, QUEST_DEN, 'Akara')
      if status == 'failed' then return 'save_exit', why end
      if status ~= 'done' then return end
      m.data.den_reward_tried = true
      return 'decide', 'Den reward confirmed by the quest record'
    end,
  },

  clear = {
    enter = function(m) explorer = game.me().area == DEN and DEN_PACK.explorer(m) or explore.new(game.me().area) end,
    tick = function(m)
      local me = game.me()
      if me.area ~= DEN then return 'decide' end
      if quest_done(QUEST_DEN) then
        print(string.format('Den of Evil cleared (level %d, %d kills)', me.level, combat.kills))
        -- With the Cold Plains waypoint a new game is the way home and on:
        -- it starts beside Akara and the shop, and nothing is walked twice.
        if build.den_marker and known_waypoints()[COLD_PLAINS] then
          return 'save_exit', 'Den of Evil cleared; a new game starts in town with the Cold Plains waypoint'
        end
        if services.portal_scrolls() > 0 then
          m.data.portal_town_only = true
          return 'portal_heal', 'portal to Akara for the reward'
        end
        trip:to(TOWN)
        return 'travel', 'back to Akara for the reward'
      end
      local held = DEN_PACK.note(m, me)
      local pack = m.data.den_pack
      if reflexes(me, CLEAR_SIGHT, nil, DEN_PACK.only(m, me)) then return end
      -- Hers, and out of sight: she walks back to where it was. The search
      -- has seen that ground already and the client holds no monster so far
      -- off: left to the search, with a pool refilled at a distance, she
      -- toured the last scraps of the Den for four minutes until the game
      -- was given up for want of gain.
      if pack and not held and not pack.gone and pack.x and not pack.unreachable
        and world.distance(me, pack) > pack.radius then
        local walk = m.data.pack_mover or move.new({purpose = 'hunt:den pack'})
        m.data.pack_mover = walk
        if walk.status ~= 'moving' then
          if walk.status == 'failed' then
            pack.walk_fails = (pack.walk_fails or 0) + 1
            if pack.walk_fails >= 3 then pack.unreachable = true end -- the search may yet come upon it
            map.invalidate()
          end
          if not pack.unreachable then
            print(string.format('den: back to the elite pack at (%.0f,%.0f), %.0f off', pack.x, pack.y, world.distance(me, pack)))
            walk:to(pack.x, pack.y)
          end
        end
        if not pack.unreachable then
          walk:tick()
          return
        end
      end
      if explorer:tick(me, bot.explore_deadline) ~= 'done' then return end
      if held then
        -- Nothing else is left: the pack is next, with what she has (see
        -- DEN_PACK). (A portal to the healer in its place was tried for one
        -- batch and withdrawn on the maintainer's word: "I never portal to
        -- town just to refill mana... I'd rather melee with my staff and
        -- save a couple potions for elite packs".)
        pack.last, pack.held, m.data.den_rest_done = true, false, true
        print(string.format('den: the rest is searched; the elite pack is next, with what she has (%d of %d mana)',
          me.mana, me.max_mana))
        explorer = DEN_PACK.explorer(m)
      elseif not explorer:cleanup() then
        -- Only quest credit proves the Den cleared; revisit after exhaustive search.
        explorer = DEN_PACK.explorer(m, true)
        explorer:cleanup()
      end
    end,
  },

  -- Pick the most valuable area nearby, go there and clear it until the next
  -- goal is safe. The public tick measures every observed farming frame.
  farm = {
    exit = function(m, to)
      local staging = m.data.boss_supply_stage
      trip:release_plan(true, to == 'gear' and m.data.gear_change and (staging and staging.farm or m.data.objective))
      bot.farm_attempt_trace.exit(m, to)
    end,
    enter = function(m)
      players(m, 1)
      local me = game.me()
      m.data.spent = m.data.spent or {}
      local hops = leveling.hops_from(me.area)
      local staging = m.data.boss_supply_stage
      local goal = staging and staging.farm or build.follow_pay and quest_done(QUEST_DEN) and objective(m, me)
      if goal then
        -- The objective is decided; this state only carries it out.
        local area = goal.area
        -- On foot or by its waypoint: by where she stands now, not where she
        -- stood when the objective was made. Made in the Tower, it said
        -- "walk"; sent to town from there with the portal judged unsafe, she
        -- then walked from the camp through five levels with the Black
        -- Marsh waypoint in her pocket.
        local via = PROGRESS.farm_waypoint(me.in_town, hops[area], goal.via, goal.via and leveling.hops_from(goal.via)[area])
        m.data.farm_via = via and { [area] = via } or nil
        m.data.farm_commit = { area = area, mode = 'xp' }
        m.data.farm_area, explorer = area, nil
        m.data.farm_supply, m.data.farm_gain_at = nil, nil
        m.data.farm_wp_walk, m.data.farm_portal_tried = nil, nil
        if via and not me.in_town and hops[area] and known_waypoints()[via] then
          local onward = leveling.hops_from(via)[area] or math.huge
          local best, best_cost = nil, hops[area]
          for wp in pairs(known_waypoints()) do
            local cost = (hops[wp] or math.huge) + 1 + onward
            if wp ~= via and wp ~= TOWN and cost + 2 <= best_cost then best, best_cost = wp, cost end
          end
          m.data.farm_wp_walk = best
        end
        if area ~= me.area then
          trip:to(area, not goal.progress and goal or nil)
        else
          trip:discard_leg_resume()
        end
        return
      end
      trip:discard_leg_resume()
      -- No area is given anything beyond what it pays (the maintainer's
      -- rule): a third added for lying on the route put the Blood Moor above
      -- the crypts for a level-3 sorceress.
      local candidates = {}
      -- With no mana reserve, recover where the cheap staff fallback can fight.
      local dry = flag('gold_farm') and supplies(me, true) < SUPPLY_LOW
      m.data.farm_via = nil
      if flag('gold_farm') then
        candidates, m.data.farm_via = gold_farms(me, dry and math.max(GOLD_FARM_BELOW, me.level - 2) or nil)
      end
      if #candidates == 0 then
        -- Anywhere a known waypoint reaches (one hop past it), plus what is
        -- walkable from here; the planner weighs experience per second.
        candidates, m.data.farm_via = gold_farms(me, -math.max(ENTER_ABOVE, build.enter_gap or 0))
        local listed = {}
        for _, level in ipairs(candidates) do listed[level] = true end
        for level, distance in pairs(hops) do
          if listed[level] then distance = math.huge end
          if distance <= 3 and not NOT_FARMED[level] and level ~= DEN then
            candidates[#candidates + 1] = level
          end
        end
      end
      local xp_stop = not flag('gold_farm') and quest_done(QUEST_DEN)
      local onward
      if xp_stop then
        -- A stop to level: every area is weighed. One that ended in a chicken
        -- at this level is left out.
        local every
        every, m.data.farm_via, onward = all_farms()
        candidates = {}
        for _, level in ipairs(every) do
          if flag('farm_left') ~= level .. ':' .. me.level then candidates[#candidates + 1] = level end
        end
      else
        -- Resource farms stay on the main route; optional crypt/cave detours
        -- cannot repay their travel cost during this Act 1 run.
        local route_levels = { [me.area] = true }
        for _, hop in ipairs(travel.route(TOWN, CATACOMBS_4) or {}) do route_levels[hop.to] = true end
        local on_route = {}
        for _, level in ipairs(candidates) do
          local info = dry and game.level_info(level)
          if route_levels[level] and (not dry or (info and info.monster_level <= 2)) then
            on_route[#on_route + 1] = level
          end
        end
        candidates = on_route
      end
      if not quest_done(QUEST_DEN) then candidates = { 2 } end
      local fallback_candidates = candidates
      local forward_recovery = false
      if flag('gold_farm') and quest_done(QUEST_DEN) and hops[COLD_PLAINS] and not m.data.spent[COLD_PLAINS] then
        for _, level in ipairs(candidates) do
          if level == COLD_PLAINS then
            -- Cold Plains earns supplies on the way forward instead of
            -- sweeping the already traversed Moor for its better XP estimate.
            candidates, forward_recovery = { COLD_PLAINS }, true
            break
          end
        end
      end
      -- Levels reached by a waypoint are a jump away, not the walk the map
      -- shows: after a restart in town the Catacombs counted as fifteen hops
      -- and the Dark Wood, ten monster levels lower, won.
      local to_waypoint = me.in_town and 0 or math.huge
      for wp in pairs(known_waypoints()) do
        if wp ~= TOWN and hops[wp] then to_waypoint = math.min(to_waypoint, hops[wp]) end
      end
      local reach = {}
      for _, level in ipairs(candidates) do
        local wp = m.data.farm_via and m.data.farm_via[level]
        reach[level] = hops[level]
        if onward then
          -- A stop to level: one jump and the walk on from the waypoint.
          if wp then reach[level] = math.min(hops[level] or math.huge, 1 + onward[level]) end
        elseif wp and to_waypoint < math.huge then
          reach[level] = math.min(hops[level] or math.huge, to_waypoint + 1 + (level == wp and 0 or 1))
        end
      end
      local policy = combat.neural
      local power = policy and policy.cast_power and policy.cast_power(combat:known_skills()) or 0
      local options = { candidates = candidates, spent = m.data.spent, hops = reach,
        cast = xp_stop and power > 0 and power or nil,
        context = leveling.context(me,build,power,game.players().configured) }
      local area, why, ranking = leveling.choose(me, build, options)
      if forward_recovery and not area then
        forward_recovery = false
        options.candidates = fallback_candidates
        area, why, ranking = leveling.choose(me, build, options)
      end
      -- Stick with a choice until it is cleared or we are ready to move on;
      -- re-choosing after each waypoint hop let travel cost undo the choice.
      local kept = m.data.farm_commit
      local kept_info = kept and dry and game.level_info(kept.area)
      if kept and kept.mode == (flag('gold_farm') and 'gold' or 'xp') and not m.data.spent[kept.area]
        and not (forward_recovery and kept.area == 2)
        and (not dry or (kept_info and kept_info.monster_level <= 2)) then
        area, why = kept.area, game.level_name(kept.area) .. ' (continuing)'
      end
      m.data.farm_commit = area and { area = area, mode = flag('gold_farm') and 'gold' or 'xp',
        gate = kept and kept.area == area and kept.gate or level_gate } or nil
      m.data.farm_area, explorer = area, nil
      m.data.farm_supply, m.data.farm_gain_at = nil, nil
      -- Out in the field and far from it: walk to a known waypoint first when
      -- that (walk + jump + the walk on from its waypoint) saves two levels.
      m.data.farm_wp_walk, m.data.farm_portal_tried = nil, nil
      local via = area and m.data.farm_via and m.data.farm_via[area]
      if area and via and not me.in_town and hops[area] and known_waypoints()[via] then
        local onward = leveling.hops_from(via)[area] or math.huge
        local best, best_cost = nil, hops[area]
        for wp in pairs(known_waypoints()) do
          local cost = (hops[wp] or math.huge) + 1 + onward
          if wp ~= via and wp ~= TOWN and cost + 2 <= best_cost then best, best_cost = wp, cost end
        end
        m.data.farm_wp_walk = best
      end
      if area then
        print('farming ' .. why .. (ranking and ranking ~= '' and ' (scores: ' .. ranking .. ')' or ''))
        if area ~= me.area then trip:to(area) end
      end
    end,
    tick = function(m)
      local me = game.me()
      local area = m.data.farm_area
      local staging = m.data.boss_supply_stage
      local cost, scrolls
      if staging then
        cost, scrolls = PROGRESS.supply_deficit()
        if cost == 0 then return 'decide', 'carried reserve ready for Andariel' end
        if staging.farm.level ~= me.level then return 'decide', 'recheck the Andariel supply farm at the new level' end
      end
      local returning = staging and area ~= staging.farm.via and trip.target == staging.farm.via and trip.status == 'moving'
      if me.area == area and not returning then trip:release_plan(true) end
      -- A boss is always fought: on her level the choice of area is over.
      if me.area == CATACOMBS_4 and not quest_done(QUEST_ANDARIEL) then return 'decide', 'on the level of Andariel' end
      if not flag('gold_farm') and select_waypoint(m, me, 'farm') then
        return 'activate_waypoint', 'a waypoint close by that she does not have'
      end
      -- The objective is the planner's to change, not this state's to keep:
      -- when it is another area now (she has become poor, or rich again), go back and ask.
      if not staging and build.follow_pay and quest_done(QUEST_DEN) and area then
        local goal = objective(m, me)
        if goal and goal.area ~= area then return 'decide', 'the objective is now ' .. game.level_name(goal.area) end
        -- Asked here, answered by the planner: a second asking there finds the same.
        local left = m.data.cash_left
        local sell = cash_in(m, me)
        m.data.cash_left = left
        if sell then return 'decide', 'what she carries would pay her way' end
      end
      if not staging and flag('gold_farm') and early_forward_ready(me) then
        set_flag('gold_farm', nil)
        m.data.farm_commit = nil
        return 'decide', 'life, mana and carried reserves ready; resume the main route'
      end
      if not staging and tower_descent_ready(me) then
        m.data.farm_commit = nil
        return 'decide', 'mana available; resume the Tower descent'
      end
      local restock, restock_why
      if not staging then restock, restock_why = recovery_restock(m, me) end
      if restock then return restock, restock_why end
      local destination = not staging and area and game.level_info(area)
      if flag('gold_farm') and supplies(me, true) < SUPPLY_LOW and destination and destination.monster_level > 2 then
        m.data.farm_commit = nil
        return 'decide', 'mana reserve spent; recover within staff range'
      end
      local ready = not staging and (flag('gold_farm') and supplies(me, true) >= recovery_target(me)
        or not flag('gold_farm') and level_ready(me))
      if ready then
        m.data.farm_commit = nil
        return 'decide', 'ready at level ' .. me.level
      end
      if not area then
        return 'save_exit', 'no unspent resource area; refresh the game'
      end
      if not staging and flag('gold_farm') and me.area == area then
        local supply = supplies(me)
        if not m.data.farm_supply or supply > m.data.farm_supply then
          m.data.farm_supply, m.data.farm_gain_at = supply, now()
        end
        if has_vendor_loot() then
          m.data.farm_commit = nil
          local route = travel.route(me.area, TOWN)
          if route and #route > 1 then return 'save_exit', 'sell recovery loot; town is far' end
          return 'retreat', 'sell recovery loot and restock'
        end
        if now() - m.data.farm_gain_at >= FARM_DRY_MS then
          m.data.spent[area], m.data.farm_commit = true, nil
          set_flag('farm_dry', true) -- survives the new game: do not come back for more of nothing
          if recovery_anchor(me) and known_waypoints()[COLD_PLAINS] then
            return 'save_exit', 'Cold Plains yielded no extra mana reserve for 90 s; refresh via its waypoint'
          end
          return 'decide', 'resource farm yielded no extra mana reserve for 90 s'
        end
      end
      if flag('gold_farm') and me.area == area and recovery_anchor(me) and select_waypoint(m, me, 'farm') then
        return 'activate_waypoint', 'activate the Cold Plains recovery anchor'
      end
      if me.area == area and not explorer then
        -- What is kept off on the way is kept off while searching too.
        -- Routes go around what is dangerous; nothing is sought on any ground kept off.
        explorer = explore.new(area, nil, solid_zones, avoid_zones)
        explorer.forward = true -- levelling: what is behind her is left behind (lib/explore)
        -- What is not worth fighting is not worth walking up to.
        explorer.accept = function(unit) return worth(game.me(), unit) end
      end
      -- Packs are judged on the way as much as on arrival: this state is how
      -- she gets everywhere now, and with the judging left to the arrival
      -- she walked down the stairs of the Underground Passage into seven
      -- archers and an elite pack, twice through her own portal as well.
      if me.area ~= area then replan_around(me) else note_packs(me) end
      if reflexes(me, me.area == area and CLEAR_SIGHT or TRAVEL_SIGHT, true) then return end
      if staging then
        local state, why, moving = PROGRESS.stage_refill(m, me, staging, cost, scrolls)
        if state or moving then return state, why end
      end
      -- A native route may briefly cross a neighboring level before reaching its target.
      if me.area ~= area and explorer and explorer:tick(me, bot.explore_deadline) == 'moving' then
        trip:release_plan(true)
        return
      end
      -- From town, or from a waypoint on the way, a far farm is reached by
      -- its waypoint.
      local via = m.data.farm_via and m.data.farm_via[area]
      if via and me.area ~= area and not known_waypoints()[via] then
        if staging then return 'decide', 'Andariel supply farm waypoint no longer known' end
        -- The waypoint the area hangs on is not hers yet: she goes and gets it.
        if m.data.no_wp == via or flag('no_wp.' .. via) then
          -- That waypoint is not there on this map (see the known issues):
          -- she rides to the known one nearest to it and walks from there.
          -- (The name kept its old value here, so that the lines below sent
          -- her to ride to the very waypoint she had just found missing:
          -- the panel said it was not hers, the planner chose the area
          -- again, and the panel was opened five times a second until the
          -- maintainer, 2026-11-15, could not get the cursor back: "she's
          -- spamming the wp menu right now and won't stop".)
          local start = best_waypoint(via)
          via = start ~= via and start or nil
          m.data.farm_via[area] = via
        elseif me.area == via then
          m.data.wp_spawn, m.data.wp_resume, m.data.wp_budget = waypoint_spawn(via), 'farm', OPENING.waypoint_ms
          return 'activate_waypoint', 'the waypoint that ' .. game.level_name(area) .. ' is reached from'
        else
          -- By the known waypoint nearest to it, when that is nearer than she is.
          local start, left = best_waypoint(via)
          local afoot = travel.route(me.area, via)
          if PROGRESS.acquisition_shortcut(me, start, left, afoot and #afoot) then
            if me.in_town then
              m.data.waypoint_to = start
              return 'take_waypoint', 'waypoint to ' .. game.level_name(start) .. ', on the way to ' .. game.level_name(via)
            end
            if not m.data.farm_portal_tried and services.portal_scrolls() > 0 then
              m.data.farm_portal_tried = true
              m.data.portal_town_only, m.data.portal_passage = true, true
              return 'portal_heal', 'town portal, then on to the ' .. game.level_name(via) .. ' waypoint'
            end
          end
          if trip.status ~= 'moving' or trip.target ~= via then trip:to(via) end
          if AVOID.tick_trip(m, 'farm') == 'failed' then
            m.data.spent[area] = true
            return 'decide', 'cannot reach the ' .. game.level_name(via) .. ' waypoint'
          end
          return
        end
      end
      local wp_walk = m.data.farm_wp_walk
      if via and me.area ~= area and me.area ~= via and (me.in_town or me.area == wp_walk) then
        m.data.farm_wp_walk = nil
        m.data.waypoint_to = via
        return 'take_waypoint', 'waypoint to ' .. game.level_name(via) .. ' for ' .. game.level_name(area)
      end
      if wp_walk and me.area ~= wp_walk and not me.in_town then
        -- A town portal is the short way to a waypoint: the walk back to the
        -- last one is a level or two each time.
        if not m.data.farm_portal_tried and services.portal_scrolls() > 0 then
          m.data.farm_portal_tried = true
          m.data.portal_town_only, m.data.portal_passage = true, true
          return 'portal_heal', 'town portal, then the waypoint for ' .. game.level_name(area)
        end
        if trip.status ~= 'moving' or trip.target ~= wp_walk then trip:to(wp_walk) end
        if AVOID.tick_trip(m, 'farm') == 'failed' then m.data.farm_wp_walk = nil end
        return
      end
      if me.area ~= area then
        if trip.status ~= 'moving' or trip.target ~= area then trip:to(area) end
        if AVOID.tick_trip(m, 'farm') == 'failed' then
          m.data.spent[area] = true
          return 'decide', 'cannot reach ' .. game.level_name(area)
        end
        return
      end
      local goal = not staging and level_ready(me)
      if not staging and flag('gold_farm') then goal = supplies(me, true) >= recovery_target(me) end
      local exhausted = explorer:tick(me, bot.explore_deadline) == 'done'
      if goal or exhausted then
        if exhausted then m.data.spent[area] = true end
        m.data.farm_commit = nil
        return 'decide', string.format('%s at level %d', exhausted and 'worthwhile targets exhausted' or 'ready', me.level)
      end
    end,
  },

  -- Town portal out of trouble: free heal and restock, then back through our portal.
  portal_heal = {
    enter = function(m, from)
      players(m, 1)
      m.data.portal_mover = move.new({purpose = 'waypoint:portal walk'})
      -- Leaving a boss fight for town is still that fight: the survival rules
      -- go on treating it as one.
      m.data.portal_boss = from == 'andariel' or from == 'countess'
      m.data.from_area, m.data.visit_done = game.me().area, false
      m.data.portal_revived, m.data.portal_revive_request, m.data.portal_revive_since = nil, nil, nil
      m.data.portal_urgent_at = nil
      m.data.town_portal = nil
      -- The trip's three requests, each proved from the client (lib/action):
      -- the scroll read, the step out through the portal, the step back.
      m.data.portal_read, m.data.portal_out, m.data.portal_back = nil, nil, nil
      m.data.den_reward_talked, m.data.reward = nil, nil
      m.data.portal_return_unsafe, m.data.return_logged = nil, nil
      m.data.portal_departure = nil
      m.data.portal_supply_source = from == 'andariel' and store.get('bench.boss_supply_recovery') == true
      m.data.portal_supply_eligible = nil
    end,
    exit = function(m, to) MOVEMENT.retire(m, 'portal_heal', to) end,
    tick = function(m)
      if m.data.portal_back then return PORTAL.reconcile_back(m, game.me()) end
      if m.data.panel_close and not MOVEMENT.pending(m) then return RAVEN.close(m) end
      local me = game.me()
      -- Ours by owner name; the name arrives in a separate message, so until
      -- then a blue portal (class 59) leading back to where we came from counts.
      local function our_portal()
        return world.nearest(game.units('object'), me, function(o)
          if not o.portal then return false end
          if o.owner_name == me.name then return true end
          return o.class_id == 59 and o.owner_name == '' and (not me.in_town or o.destination == m.data.from_area)
        end)
      end
      -- (Each request is stepped until it has seen its own proof: that is
      -- where its outcome is logged and counted.)
      local read, out = m.data.portal_read, m.data.portal_out
      local read_state, read_why, out_state, out_why
      if read then read_state, read_why = read:tick() end
      if out then out_state, out_why = out:tick() end
      if read_state == 'pending' or out_state == 'pending' then return end -- accepted outbound intent owns dispatch
      if now() - (m.data.status_at or 0) > 5000 then
        m.data.status_at = now()
        local portal = our_portal()
        print(string.format('portal_heal: in %s, portal %s, life %.0f/%.0f, visit %s, just portaled %s',
          game.level_name(me.area),
          portal and string.format('%.1f away (mode %d)', world.distance(me, portal), portal.mode) or 'not seen',
          me.life, me.max_life, tostring(m.data.visit_done), tostring(game.state('player', me.id, 102))))
      end
      if me.in_town then
        m.data.portal_urgent_at = nil
        -- Remember where our portal stands: the client only knows units near
        -- the player, and the visit takes us out of its range.
        local seen = our_portal()
        if seen then
          m.data.town_portal = { x = seen.x, y = seen.y }
          set_flag('portal_x', seen.x)
          set_flag('portal_y', seen.y)
        end
        -- Quest rewards require the NPC interaction even when no shopping or
        -- healing is needed; a stash-only service visit can skip Akara.
        -- (A portal taken only as the way to a waypoint has nothing to ask of Akara.)
        if m.data.portal_town_only and not m.data.portal_passage and not m.data.den_reward_talked then
          local status, why = RAVEN.reward(m, QUEST_DEN, 'Akara')
          if status == 'failed' then return 'save_exit', why end
          if status == 'done' then m.data.den_reward_talked = true end
          return
        end
        if not m.data.visit_done then
          -- Tick the visit to the end: its last steps close the shop properly.
          if visit:tick(me) ~= 'done' then return end
          visit = new_visit()
          m.data.visit_done = true
        end
        -- Her Rogue is brought back on every visit to town, not only where a
        -- game begins (the maintainer, 2026-11-15: "she's not checking to
        -- resurrect merc every time she restocks?"). After the restock, out
        -- of what is left above the next one.
        if build.hireling and not m.data.portal_revived then
          local fallen = town.dead_mercenary()
          m.data.portal_revive_since = m.data.portal_revive_since or now()
          if m.data.portal_revive_request then
            local status, why = m.data.portal_revive_request:tick()
            if status == 'pending' then return end
            print('portal_heal: ' .. (status == 'done' and 'the Rogue is back' or 'Kashya did not bring the Rogue back (' .. tostring(why) .. ')'))
            m.data.portal_revived = true
            return RAVEN.close(m)
          elseif not fallen or RAVEN.liquid(me) < fallen.cost or now() - m.data.portal_revive_since > 20000 then
            if m.data.portal_revive_since and now() - m.data.portal_revive_since > 20000 then
              print('portal_heal: Kashya not reached')
            end
            m.data.portal_revived = true
            return RAVEN.close(m)
          else
            local kashya = visit:talk(me, 'Kashya')
            if kashya then
              print(string.format('portal_heal: Kashya, for the Rogue (%d gold)', fallen.cost))
              m.data.portal_revive_request = RAVEN.recruit(kashya)
              m.data.portal_revive_request:tick()
            end
            return
          end
        end
        if m.data.portal_sell then
          -- Sold. If where she was is still where she belongs, she goes
          -- back through the portal; only with somewhere else to be does
          -- the trip end in town. (Ending there always, she left the Crypt
          -- seventeen seconds after reaching it and had it to walk to again.)
          m.data.portal_sell = nil
          local goal = build.follow_pay and objective(m, me)
          if goal and goal.area == m.data.from_area then
            m.data.portal_town_only, m.data.portal_passage = nil, nil
          end
        end
        if m.data.portal_town_only then
          m.data.portal_town_only, m.data.portal_passage = nil, nil
          m.data.town_done = true
          return 'decide', 'quest return and restock complete'
        end
        if m.data.portal_supply_eligible and out_state == 'done' and out.sends > 0 then
          if game.ui('npc_menu') or game.ui('npc_shop') or game.ui('waypoint') or game.ui('stash')
            or game.ui('inventory') or game.ui('escape_menu') or me.cursor_item then return end
          local state, why = PORTAL.stage_boss_supplies(m, game.me())
          if state then return state, why end
          m.data.portal_supply_eligible = nil
        end
        local origin = game.level_info(m.data.from_area)
        local reserve = flag('gold_farm') and recovery_target(me, m.data.from_area) or SUPPLY_LOW
        -- A build that does not farm gold goes back through its portal with
        -- what the visit could buy: giving the portal up cost the whole walk
        -- from the last waypoint, again and again.
        if build.gold_farm ~= false and supplies(me, true) < reserve and m.data.from_area ~= 2 and m.data.from_area ~= DEN
          and (not origin or origin.monster_level > 2) then
          if supplies(me) >= reserve then
            return 'save_exit', 'mana purchase failed despite funds; reset town services'
          end
          m.data.town_done = true
          if not flag('farm_dry') then set_flag('gold_farm', true) end
          return 'decide', 'mana restock short; recover supplies in an easy area'
        end
        -- A waypoint beats an unsafe portal only when it lands next door: from
        -- farther back the walk costs minutes, and we return healed and stocked.
        local waypoint, hops_left
        local boss_company = m.data.portal_boss and (m.data.portal_crowd or 0) >= BOSS_CROWD
        if m.data.portal_return_unsafe or boss_company then waypoint, hops_left = best_waypoint(m.data.from_area) end
        if waypoint and hops_left <= (boss_company and BOSS_RETURN_HOPS or UNSAFE_RETURN_HOPS) then
          print(string.format('portal_heal: %s; resume via waypoint %s; departure %s; life %.0f/%.0f',
            boss_company and string.format('boss fight left with %d of her company in sight', m.data.portal_crowd)
              or 'unsafe return',
            game.level_name(waypoint), m.data.portal_departure, me.life, me.max_life))
          m.data.town_done = true
          return 'decide', 'unsafe portal return; resume via waypoint in this game'
        end
        if not m.data.return_logged then
          print(string.format('portal_heal: return via portal (%s); departure %s; life %.0f/%.0f',
            m.data.portal_return_unsafe and 'unsafe, no progression waypoint' or 'departure clear',
            tostring(m.data.portal_departure), me.life, me.max_life))
          m.data.return_logged = true
        end
        -- Healed and restocked: back through our portal to where we were, the
        -- step proved (PORTAL.through). If it will not take her, that is said
        -- with what was seen, and a waypoint gets her most of the way. (Until
        -- 2026-11-15 the portal was clicked every second and a half, by a
        -- hand-built request after three seconds, and given up after ten.)
        local portal = our_portal()
        if not portal then
          local spot = m.data.town_portal
          if not spot then return 'decide', 'no portal back; walking' end
          -- Walk back to where it stood until it is in view again.
          if world.distance(me, spot) < 3 then
            m.data.town_portal = nil
            return 'decide', 'portal is gone; walking'
          end
          local walk = m.data.portal_mover
          local status = walk:follow(spot.x, spot.y)
          if status == 'arrived' then
            return 'decide', 'no way back to where her portal stood: route ended before reaching the remembered location'
          elseif status == 'failed' then
            return 'decide', 'no way back to where her portal stood: ' .. tostring(walk.reason)
          end
          return
        end
        if world.distance(me, portal) > WAYPOINT.beside or not map.line_of_sight(me.x, me.y, portal.x, portal.y) then
          local walk = m.data.portal_mover
          local status = walk:follow(portal.x, portal.y)
          if status == 'arrived' then
            return 'decide', 'no way to her portal in town: route ended before the portal could be used'
          elseif status == 'failed' then
            return 'decide', 'no way to her portal in town: ' .. tostring(walk.reason)
          end
          return
        end
        if not act.ready() then return end -- in the middle of something: asked when she can act
        m.data.portal_back = PORTAL.through(portal, m.data.from_area)
        return PORTAL.reconcile_back(m, me)
      end
      if me.area == m.data.from_area and m.data.visit_done then
        return 'decide', 'back from town'
      end
      -- The step out, asked for: she is in town (above, on the next tick), or
      -- it failed. A portal that will not take her out of a fight is a new game.
      local function out_failed(why)
        m.data.portal_out = nil
        return 'save_exit', 'her town portal would not take her (' .. tostring(why) .. ')'
      end
      local function read_failed(why)
        m.data.portal_read = nil
        if m.data.portal_urgent_at then return 'save_exit', 'urgent escape: the town portal would not open (' .. tostring(why) .. ')' end
        local home = travel.route(me.area, TOWN)
        if home and #home > 1 then return 'save_exit', 'the town portal would not open (' .. tostring(why) .. '); town is far' end
        return 'retreat', 'the town portal would not open (' .. tostring(why) .. ')'
      end
      if out then
        if out_state == 'failed' then return out_failed(out_why) end
        combat:dodge(me)
        return
      end
      -- The scroll, read: her portal stands, or the reading failed.
      if read then
        if read_state == 'failed' then return read_failed(read_why) end
        m.data.portal_read = nil -- it stands: the step out is next, below
      end
      local portal = our_portal()
      local nearby = portal and world.distance(me, portal) <= 6
      local scroll = not nearby and portal_scroll() or nil
      -- An old portal across the fight costs more life than opening one here.
      if portal and (nearby or not scroll) then
        if not act.ready() then
          combat:dodge(me)
          return
        end
        if not m.data.portal_town_only then
          local close, elites = 0, 0
          for _, unit in ipairs(combat:monsters()) do
            if world.hostile(unit) and unit.x and world.distance(portal, unit) <= 5
              and map.line_of_sight(portal.x, portal.y, unit.x, unit.y) then
              close = close + 1
              if unit.unique or unit.superunique or unit.champion or unit.boss then elites = elites + 1 end
            end
          end
          combat:observe_missiles(me)
          local fire = not combat:ground_clear(portal)
          local urgent = m.data.portal_urgent_at ~= nil
          local badly_hurt = me.life < me.max_life * RETREAT_LIFE
          m.data.portal_return_unsafe = close >= 2 or fire or (elites > 0 and (urgent or badly_hurt))
          if m.data.portal_supply_source and me.area == CATACOMBS_4 and urgent then
            m.data.portal_supply_eligible = PORTAL.observe_boss_departure(m, me)
          end
          local company, boss_seen = 0, false
          for _, unit in ipairs(m.data.portal_boss and combat:hostiles(me, CLEAR_SIGHT) or {}) do
            if unit.id == m.data.boss_id then boss_seen = true else company = company + 1 end
          end
          m.data.portal_crowd = boss_seen and company or 0
          m.data.portal_departure = string.format('%.1f,%.1f life %.0f/%.0f close %d elite %d fire %s urgent %s badly_hurt %s unsafe %s',
            portal.x, portal.y, me.life, me.max_life, close, elites, tostring(fire), tostring(urgent), tostring(badly_hurt), tostring(m.data.portal_return_unsafe))
          print('portal_heal: outbound ' .. m.data.portal_departure)
        end
        m.data.portal_out = PORTAL.through(portal, TOWN)
        out_state, out_why = m.data.portal_out:tick()
        if out_state == 'failed' then return out_failed(out_why) end
        return
      end
      if scroll then
        if not act.ready() then
          combat:dodge(me)
          return
        end
        m.data.portal_read = PORTAL.read()
        read_state, read_why = m.data.portal_read:tick()
        if read_state == 'failed' then return read_failed(read_why) end
        return
      end
      if m.data.portal_urgent_at then return 'save_exit', 'urgent escape lost its town portal' end
      -- A walk of several levels only runs into its one-minute limit: a new game is the way home.
      local home = travel.route(me.area, TOWN)
      if home and #home > 1 then return 'save_exit', 'no town portal scroll; town is far' end
      return 'retreat', 'no town portal scroll'
    end,
  },

  retreat = {
    exit = function() trip:release_plan(true) end,
    enter = function(m)
      players(m, 1)
      -- Keep the original deadline if the stall watchdog replans this walk.
      m.data.retreat_started = m.data.retreat_started or now()
      m.data.retreat_den = m.data.retreat_den or (game.me().area == DEN and not quest_done(QUEST_DEN))
      trip:to(TOWN)
    end,
    tick = function(m)
      local me = game.me()
      if me.in_town then
        m.data.retreat_started, m.data.retreat_den, m.data.town_done = nil, nil, nil
        m.data.retreat_replanned = nil
        return 'decide', 'back in town'
      end
      -- The cleared Den ends the game (see the clear state), whatever she was
      -- doing when its last monster fell: hurt and out of potions she had
      -- turned for home a moment before the credit, and walked all the way.
      if me.area == DEN and quest_done(QUEST_DEN) and build.den_marker and known_waypoints()[COLD_PLAINS] then
        m.data.retreat_started, m.data.retreat_den, m.data.retreat_replanned = nil, nil, nil
        return 'save_exit', 'Den of Evil cleared; a new game starts in town with the Cold Plains waypoint'
      end
      -- A level gained on the way refills life and mana: the reason to walk home is gone.
      if me.life >= me.max_life * RECOVERED_LIFE and (me.max_mana or 0) > 0 and me.mana >= me.max_mana * RECOVERED_MANA then
        m.data.retreat_started, m.data.retreat_den, m.data.retreat_replanned = nil, nil, nil
        return 'decide', 'recovered on the way to town'
      end
      if now() - m.data.retreat_started >= (m.data.retreat_den and DEN_RETREAT_MS or RETREAT_MS) then
        return 'save_exit', 'walk to town timed out'
      end
      -- Fight whatever blocks or chases us; otherwise keep walking.
      if combat:threat(me, 6) then
        combat:fight(me, 6)
        return
      end
      if trip:tick() == 'failed' then
        -- Leaving the game from the Den resets its clear: plan the walk once more first.
        print('retreat: walk failed (' .. tostring(trip.reason) .. ')')
        if m.data.retreat_replanned then return 'save_exit', 'walk to town failed' end
        m.data.retreat_replanned = true
        map.invalidate()
        trip:to(TOWN)
      end
    end,
  },

  -- Tower Cellar Level 5: sweep it, kill the Countess, pick up her drop.
  countess = {
    enter = function(m) explorer = explore.new(COUNTESS_CELLAR, true) end,
    tick = function(m)
      local me = game.me()
      if me.area ~= COUNTESS_CELLAR then return 'decide' end
      local q = game.quest(QUEST_TOWER)
      local her = world.nearest(game.units('monster'), me, function(u) return u.name == 'The Countess' end)
      if her then m.data.boss_id = her.id end
      if her and not her.alive then m.data.countess_dead = true end
      if q and q.completed_this_game then m.data.countess_dead = true end
      if m.data.countess_dead then
        -- Her gold scatters widely: sweep it all up before leaving.
        if reflexes(me, CLEAR_SIGHT) then return end
        if gather:nearby(me) then
          gather:tick(me)
          return
        end
        m.data.countess_done = true
        set_flag('tower_cleared', true)
        return 'decide', 'the Countess is dead'
      end
      if flag('tower_prep') and me.level >= TOWER_MAX_LEVEL then return 'decide', 'Tower preparation maximum level reached' end
      -- The reserve is topped up on the way in; once the fight is on, leaving
      -- is for the survival rules to decide.
      if not m.data.boss_engaged then
        local restock, why = boss_restock(m, me)
        if restock then return restock, why end
      end
      if her and her.alive and world.distance(me, her) < 25
        and map.line_of_sight(me.x, me.y, her.x, her.y) then
        m.data.boss_engaged = true
        -- Her company first, and she last (see the Andariel fight).
        local function hers(u) return u.id ~= her.id and world.distance(me, u) <= AVOID.boss_sight end
        local company = combat:threat(me, AVOID.boss_sight, hers) ~= nil
        combat.boss_last = company and her.id or nil -- (not in what Static Field is cast for, until she is alone)
        combat:fight(me, AVOID.boss_sight, company and hers or nil, not company and her.id or nil)
        return
      end
      if reflexes(me, CLEAR_SIGHT) then return end
      if explorer:tick(me, bot.explore_deadline) == 'done' then
        if explorer:cleanup() then return end
        m.data.countess_failed = true
        if flag('tower_prep') and not flag('tower_prep_done') then
          local failures = (flag('tower_failures') or 0) + 1
          set_flag('tower_failures', failures)
          print(string.format('Tower preparation: Countess missing after exhaustive sweep (%d/%d)', failures, TOWER_FAILURE_LIMIT))
          if failures >= TOWER_FAILURE_LIMIT then return 'decide', 'Tower preparation retry limit reached; reconsider the main route' end
        end
        return 'save_exit', 'cellar swept without finding the Countess; abandon this attempt'
      end
    end,
  },

  andariel = {
    -- Every way in is a new approach: its own trail, and its own walk back.
    enter = function(m)
      m.data.lure, m.data.lured, m.data.andariel_trail = nil, nil, nil
      m.data.andariel_mover = move.new({purpose = 'hunt:andariel'})
    end,
    tick = function(m)
      local me = game.me()
      if me.area ~= CATACOMBS_4 then return 'decide' end
      if quest_done(QUEST_ANDARIEL) then return 'done', 'Andariel is dead' end
      if m.data.andariel_credit_refresh then
        return 'save_exit', 'Andariel remains uncredited after a refresh attempt'
      end
      local andariel = world.nearest(game.units('monster'), me, function(u) return u.class_id == ANDARIEL_CLASS end)
      if andariel and not andariel.alive then
        m.data.andariel_credit_refresh = andariel.id
        return 'sync_quests', 'Andariel died; refresh quest credit'
      end
      if andariel then
        m.data.boss_id = andariel.id
        bot.observe_andariel_damage(m, andariel)
        m.data.andariel_last_seen = {x=andariel.x,y=andariel.y,id=andariel.id}
        if not m.data.andariel_logged then
          m.data.andariel_logged = true
          print(string.format('andariel: life %.0f at %d%%, %.1f life per second, unique=%s superunique=%s boss=%s',
            value.life(andariel), andariel.life_percent or 100, value.dps(andariel), tostring(andariel.unique),
            tostring(andariel.superunique), tostring(andariel.boss)))
        end
      end
      -- The reserve is topped up on the way in; once the fight is on, leaving
      -- is for the survival rules to decide.
      if not m.data.boss_engaged then
        local restock, why = boss_restock(m, me)
        if restock then return restock, why end
      end
      local trail = m.data.andariel_trail or {}
      m.data.andariel_trail = trail
      if not m.data.lure and (not trail[#trail] or world.distance(me, trail[#trail]) >= TRAIL_STEP) then
        trail[#trail + 1] = { x = me.x, y = me.y }
        if #trail > TRAIL_POINTS then table.remove(trail, 1) end
      end
      -- How the duel goes, once a second: her life is what the fight is paid for.
      if andariel and andariel.alive and now() - (m.data.andariel_noted or 0) >= 1000 then
        local seen = m.data.andariel_seen
        local speed = seen and world.distance(seen, andariel) / math.max(0.001, (now() - seen.at) / 1000) or 0
        m.data.andariel_noted, m.data.andariel_seen = now(), { x = andariel.x, y = andariel.y, at = now() }
        print(string.format('andariel: %d%% at %.1f, %s, moving %.1f subtiles/s; life %d%% mana %d%%',
          andariel.life_percent or 100, world.distance(me, andariel),
          game.state('monster', andariel.id, 11) and 'chilled' or 'not chilled', speed,
          me.life / me.max_life * 100, (me.max_mana or 0) > 0 and me.mana / me.max_mana * 100 or 0))
      end
      -- Once begun, the walk back is finished whether or not she stays in sight.
      local lure = m.data.lure
      if lure and not m.data.lured then
        if world.distance(me, lure) > 3 and now() - lure.since <= LURE_MS
          and not (andariel and andariel.alive and world.distance(me, andariel) <= 5) then
          m.data.andariel_mover.purpose = 'retreat:lure' -- the record's label only
          if m.data.andariel_mover:follow(lure.x, lure.y) ~= 'failed' then return end
        end
        m.data.lured = true
      end
      if andariel and andariel.alive and world.distance(me, andariel) < 30
        and map.line_of_sight(me.x, me.y, andariel.x, andariel.y) then
        services.prepare_antidote(me) -- a delayed item reply must not suspend combat
        m.data.boss_engaged = true
        combat.boss_at = now() -- mana is fed ahead of the duel (combat:drink)
        if not m.data.lured then
          if not m.data.lure then
            local back, walked = nil, 0
            for i = #trail - 1, 1, -1 do
              walked = walked + world.distance(trail[i], trail[i + 1])
              back = trail[i]
              if walked >= LURE_BACK then break end
            end
            if back and walked >= LURE_MIN then
              m.data.lure = { x = math.floor(back.x), y = math.floor(back.y), since = now() }
              print(string.format('andariel: seen at %.0f; meeting her %.0f subtiles back at (%d,%d)',
                world.distance(me, andariel), walked, m.data.lure.x, m.data.lure.y))
            else
              m.data.lured = true
            end
          end
          if m.data.lure then return end -- the walk back starts on the next tick
        end
        -- Her company shoots and resurrects while she is being fought, and
        -- comes round her meanwhile: it goes first, all of it she can fight,
        -- and the boss last (the maintainer, 2026-11-15: "when a boss is
        -- present we'll need to kill it last and focus on clearing monsters
        -- around us, since they tend to trap us while we're fighting the
        -- boss making kiting the boss impossible"). Until then the two were
        -- offered together and the usual target choice took whichever it
        -- rated higher at the moment: in seven runs every one of sixty
        -- logged choices aimed at Andariel had another monster being fought
        -- within five seconds of it.
        local function hers(u) return u.id ~= andariel.id and world.distance(me, u) <= AVOID.boss_sight end
        local company = combat:threat(me, AVOID.boss_sight, hers) ~= nil
        combat.boss_last = company and andariel.id or nil -- (not in what Static Field is cast for, until she is alone)
        combat:fight(me, 40, company and hers or function(u)
          return u.id == andariel.id or world.distance(me, u) <= 5
        end, not company and andariel.id or nil)
        return
      end
      -- On the way in everything within AVOID.boss_sight of her is killed, whatever
      -- it pays: what is run past follows her to the boss (the maintainer,
      -- 2026-11-15: "we should actively clear the boss level"). Until then
      -- the way in was run like any other, after clearing it ended five
      -- games in a row at the elite Afflicted by the stairs.
      if reflexes(me, AVOID.boss_sight) then return end
      local destination, source = andariel or m.data.andariel_last_seen, andariel and 'live' or 'last seen'
      if not destination then
        if not m.data.lair then
          for _, preset in ipairs(map.presets(CATACOMBS_4)) do
            if preset.type == 'monster' and preset.class_id == ANDARIEL_CLASS then m.data.lair = preset end
          end
        end
        if not m.data.lair then return 'failed', "Andariel's spawn is not in the map data" end
        destination, source = m.data.lair, 'spawn'
      end
      local goal = m.data.andariel_goal
      -- Keep subcell jitter from resetting route retries while following a moving boss.
      if not goal or world.distance(goal.observed, destination) > 2.5 then
        goal = {x=math.floor(destination.x),y=math.floor(destination.y),source=source,
          observed={x=destination.x,y=destination.y}}
        m.data.andariel_goal = goal
        print(string.format('andariel: approach %s position (%d,%d)', source, goal.x, goal.y))
      else
        goal.source = source
      end
      local walk = m.data.andariel_mover
      walk.purpose = 'hunt:andariel' -- the record's label only
      local status = walk:follow(goal.x, goal.y)
      if (status == 'failed' or status == 'arrived') and source == 'last seen' then
        -- She has moved on from where she was last seen (we came back on
        -- foot, or she followed us part of the way): look in her hall.
        print('andariel: not where she was last seen; trying her hall')
        m.data.andariel_last_seen, m.data.andariel_goal = nil, nil
        return
      end
      if status == 'failed' or status == 'arrived' then
        -- Refresh a stale collision snapshot once; never reset the mover's
        -- retries/door history every tick or renew this allowance after town.
        if not m.data.lair_refreshed then
          m.data.lair_refreshed = true
          map.invalidate('collision')
          status = walk:plan()
        end
        if status == 'failed' or status == 'arrived' then
          if not m.data.andariel_terminal_logged then
            m.data.andariel_terminal_logged = true
            local endpoint = walk.path and walk.path[#walk.path]
            local function position(unit)
              return unit and string.format('%.2f,%.2f',unit.x,unit.y) or 'unavailable'
            end
            print(string.format('andariel: terminal approach boss=%s alive=%s position=(%s) distance=%s los=%s player=(%s) source=%s goal=(%s) endpoint=(%s) status=%s mover=%s refresh_used=%s',
              tostring(andariel and andariel.id),tostring(andariel and andariel.alive),position(andariel),
              tostring(andariel and world.distance(me,andariel)),
              tostring(andariel and map.line_of_sight(me.x,me.y,andariel.x,andariel.y)),position(me),source,
              position(goal),position(endpoint),status,tostring(walk.status),tostring(m.data.lair_refreshed)))
          end
          return 'save_exit', 'Andariel approach ' .. status .. ' without a visible boss after one map refresh'
        end
      end
    end,
  },

  -- Death: ESC brings us back to life in town; the corpse stays where we fell.
  -- Instead of a naked walk back, save and exit: in single player the corpse
  -- waits in town when the character re-enters (lib campaign re-enters).
  dead = {
    enter = function(m)
      players(m, 1)
      local me = game.me()
      set_flag('corpse_area', me.area)
      set_flag('deaths', (flag('deaths') or 0) + 1)
      print(string.format('died in %s at level %d', game.level_name(me.area), me.level))
    end,
    tick = function(m)
      local me = game.me()
      -- A death is a new game, and her corpse the first thing in it: nothing
      -- is done in this one (the maintainer, 2026-11-15: "if she dies, she
      -- should always start a new game and get her corpse", "without
      -- question, every time"; "don't even bother restocking in the same
      -- game after death, death = new game"). Back in town she had sold and
      -- restocked with nothing on, left the game, restocked again in the
      -- next and then looked for her corpse from Akara's tent, out of sight
      -- of where it lay.
      if me.alive then return 'save_exit', 'died: a new game, and her corpse first' end
      if me.mode == 17 and m:elapsed() > 1500 and now() - (m.data.esc or 0) > 2000 then
        act.key(27)
        m.data.esc = now()
      end
    end,
  },

  -- Save and exit: the next game starts in town (lib campaign re-enters), with
  -- waypoints kept. Used to bring a corpse to town and as the fastest retreat.
  -- Pick up everything worth having nearby, then go on to bot.data.after.
  -- Leaves early when monsters close in (no mana to fight them) or after 30 s.
  collect = {
    enter = function(m) players(m, 1) end,
    tick = function(m)
      local me = game.me()
      local done = not gather:nearby(me) or m:elapsed() > 30000
      if done or #combat:hostiles(me, 5) > 0 then
        return m.data.after or 'decide', (m.data.after_why or 'done') ..
          (done and '' or ', monsters closing in')
      end
      gather:tick(me)
    end,
  },

  save_exit = {
    enter = function(m, from)
      players(m, 1)
      m.data.boss_supply_stage = nil
      if from == 'corpse' or from == 'dead' then set_flag('corpse_exits', (flag('corpse_exits') or 0) + 1) end
      print('save and exit (' .. tostring(from) .. ')')
      action.report() -- what every kind of request came to this game (lib/action)
      m.data.exit_close, m.data.exit_request = nil, nil
      if game.ui('escape_menu') then
        m.data.exit_close = action.new {
          name = 'close the escape menu',
          send = function() act.key(27) end,
          done = function() return not game.ui('escape_menu') end,
        }
        m.data.exit_close:tick()
      end
    end,
    tick = function(m)
      if m.data.exit_close then
        local status, why = m.data.exit_close:tick()
        if status == 'pending' then return end
        if status == 'failed' then return 'failed', 'could not close the escape menu (' .. tostring(why) .. ')' end
      end
      m.data.exit_request = m.data.exit_request or action.new {
        name = 'save and exit',
        send = function() act.leave_game() end, -- false means a leave is already under way
        done = function() return false end, -- only on_game_end proves the world was left
      }
      local status, why = m.data.exit_request:tick()
      if status == 'failed' then return 'failed', 'could not leave the game (' .. tostring(why) .. ')' end
    end,
  },

  corpse = {
    enter = function(m)
      players(m, 1)
      m.data.corpse_request, m.data.corpse_looked, explorer = nil, nil, nil
      m.data.corpse_mover = move.new({purpose = 'corpse:walk'})
    end,
    exit = function(m, to)
      MOVEMENT.retire(m, 'corpse', to)
      trip:release_plan(true)
    end,
    tick = function(m)
      local me = game.me()
      local area = flag('corpse_area')
      if me.area == area or me.in_town then trip:release_plan(me.area == area) end
      if m.data.corpse_request then
        local status, why = m.data.corpse_request:tick()
        if status == 'pending' then return end
        if status == 'failed' then return 'save_exit', 'could not pick up the corpse (' .. tostring(why) .. ')' end
        set_flag('corpse_area', nil)
        set_flag('corpse_exits', nil)
        return 'decide', 'corpse recovered'
      end
      local corpse = world.nearest(game.units('player'), me, function(u) return u.name == me.name and u.id ~= me.id end)
      if not corpse then
        -- A new game lays it where she comes in. From elsewhere in town it
        -- is out of sight: she goes back there to look, and takes another
        -- game if it is not there (three in all), before the walk to where
        -- she died.
        if me.in_town then
          local spawn = m.data.spawn
          if spawn and world.distance(me, spawn) > 4 and not m.data.corpse_looked then
            if m.data.corpse_mover:follow(spawn.x, spawn.y) ~= 'failed' and m:elapsed() < 15000 then return end
          end
          m.data.corpse_looked = m.data.corpse_looked or now()
          if now() - m.data.corpse_looked < 2000 then return end
          if (flag('corpse_exits') or 0) < 3 then return 'save_exit', 'her corpse is not where she came in; another game' end
        end
        if me.area ~= area then
          if trip.status ~= 'moving' or trip.target ~= area then trip:to(area) end
          if reflexes(me, TRAVEL_SIGHT) then return end
          if trip:tick() == 'failed' then trip:to(area) end
          return
        end
        if m:elapsed() > 120000 then
          set_flag('corpse_area', nil)
          set_flag('corpse_exits', nil)
          return 'decide', 'corpse not found'
        end
        explorer = explorer or explore.new(area)
        if reflexes(me, CLEAR_SIGHT) then return end
        explorer:tick(me, bot.explore_deadline)
        return
      end
      trip:release_plan(true)
      if world.distance(me, corpse) > 3 then
        if reflexes(me, TRAVEL_SIGHT) then return end
        local walk = m.data.corpse_mover
        local status = walk:follow(corpse.x, corpse.y)
        if status == 'arrived' then
          return 'save_exit', 'could not reach the corpse: route ended beyond pickup reach'
        elseif status == 'failed' then
          return 'save_exit', 'could not reach the corpse: ' .. tostring(walk.reason)
        end
      else
        local id, area = corpse.id, me.area
        m.data.corpse_request = action.new {
          name = 'pick up the corpse',
          send = function()
            local intent = require('lib.intent') -- the record's label only
            intent.purpose, intent.step = 'corpse:pickup', nil
            return act.interact(corpse)
          end,
          done = function()
            local current = game.me()
            if current.area ~= area or not current.alive then return false end
            for _, unit in ipairs(game.units('player')) do if unit.id == id then return false end end
            return true
          end,
          broken = function()
            local current = game.me()
            if current.area ~= area then return 'left the corpse area' end
            if not current.alive then return 'died before recovering the corpse' end
          end,
          busy = function() return action.interacting(0, id) end,
          limit = math.ceil(world.distance(me, corpse) / WAYPOINT.walk * 25) + 10,
        }
        local status, why = m.data.corpse_request:tick()
        if status == 'failed' then return 'save_exit', 'could not pick up the corpse (' .. tostring(why) .. ')' end
      end
    end,
  },

  done = {
    enter = function(m)
      local me = game.me()
      print(string.format('Act 1 done: Andariel killed at level %d, %.0f s this game, %d deaths',
        me.level, (now() - started) / 1000, flag('deaths') or 0))
      store.set('act1.finished', 'done')
    end,
  },

  failed = {
    enter = function(m) store.set('act1.finished', 'failed') end,
  },
}, { name = 'act1', repeats = { limit = 12, ms = 30000 } })
bot.farm_attempt_trace = require 'lib.farm_attempt'
-- Reached through `bot` by the survival tick, which has no upvalue to spare.
bot.px_setback, bot.keep_players, bot.progress_failed = px_setback, keep_players, progress_failed
-- What is better goes on as soon as there is a quiet moment, hers and her
-- Rogue's, wherever she is (the maintainer, 2026-11-15: "as far as swapping
-- equip for ourselves or our merc we probably should do that even in the
-- field between fights if possible, but we should always be doing it ASAP
-- just so we don't have to think about 'gear being saved'"). Until then it
-- was looked at only when the planner was asked, which in the field is
-- seldom, and for the Rogue only in town. True when the change is begun.
bot.swap_gear = function(m, me)
  if not (m:is('farm') or m:is('travel') or m:is('clear')) or me.in_town or me.cursor_item
    or stock.cursor_owned and stock.cursor_owned(me)
    or now() - (GEAR.swapped or 0) < GEAR.swap_ms or not act.ready()
    or #combat:hostiles(me, GEAR.quiet) > 0 then return false end
  GEAR.swapped = now()
  -- What is not yet read is read first, where she stands, while her tome or a scroll allows.
  if services.scrolls('isc') > 0 and #unread(me) > 0 then
    m:go('identify', string.format('%d to read, between fights', #unread(me)))
    return true
  end
  local wear = gear_plan(m, me)
  local hers = not wear and RAVEN.wear(m, me)
  if not (wear or hers) then return false end
  m.data.gear_change = wear or hers
  m:go('gear', string.format('%s%s, between fights', tostring((wear or hers).item.name), hers and ' for the Rogue' or ''))
  return true
end
-- A run that has failed (see combat:stuck) is given up where it stands, with
-- what there is to know about how she came to it. `act1.abort` in the store
-- is for whoever is running her: a failed run is looked at before the next.
-- Where levelling takes her, room by room, for seeing how much of it is
-- going back over ground already covered (the maintainer, 2026-11-14:
-- "during leveling mode can you start tracking the level and room
-- coordinates for rooms she visits so you can analyze backtracking?"). A
-- `room:` line each time she steps into another room of the area she is
-- levelling in: the level, the room's corner and size in subtiles, how many
-- times she has now been in it, the seconds since she came to the area and
-- the ground walked since the last line; and a `rooms:` line for the area
-- when she leaves it.
function bot.rooms_summary()
  local trail = bot.trail
  if not (trail and trail.entries > (trail.told or 0)) then return end
  print(string.format('rooms: %s (level %d): %d rooms, %d entries, %d of them into a room already visited, %.0f subtiles walked in %.0f s, %d kills',
    game.level_name(trail.area), trail.area, trail.rooms, trail.entries, trail.back, trail.walked,
    (now() - trail.started) / 1000, (combat.kills or 0) - trail.kills))
  trail.told = trail.entries
end
function bot.note_room(me)
  local asked, room = pcall(map.current_room)
  if not asked or not room then return end
  local trail = bot.trail
  if not trail or trail.area ~= me.area then
    bot.rooms_summary()
    trail = { area = me.area, visits = {}, entries = 0, rooms = 0, back = 0, walked = 0, marked = 0,
      started = now(), kills = combat.kills or 0, x = me.x, y = me.y }
    bot.trail = trail
  end
  local step = math.sqrt((me.x - trail.x) ^ 2 + (me.y - trail.y) ^ 2)
  if step < 20 then trail.walked = trail.walked + step end -- (a portal or a waypoint is not a walk)
  trail.x, trail.y = me.x, me.y
  local key = room.x .. ',' .. room.y
  if key == trail.key then return end
  trail.key = key
  local visit = (trail.visits[key] or 0) + 1
  trail.visits[key] = visit
  trail.entries = trail.entries + 1
  if visit == 1 then trail.rooms = trail.rooms + 1 else trail.back = trail.back + 1 end
  print(string.format('room: %s (level %d) room (%d,%d %dx%d) visit %d, %.0f s in, %.0f walked since the last, %d kills',
    game.level_name(me.area), me.area, room.x, room.y, room.width, room.height, visit, (now() - trail.started) / 1000,
    trail.walked - trail.marked, (combat.kills or 0) - trail.kills))
  trail.marked = trail.walked
end

-- Within a screen or so of town: its level is the next one and its edge
-- no farther than this.
function bot.near_town(me)
  local route = travel.route(me.area, TOWN)
  if not route or #route ~= 1 then return false end
  local asked, x, y, width, height = pcall(map.bounds, TOWN) -- four numbers, not a table
  if not asked or not height then return false end
  local dx = math.max(x - me.x, 0, me.x - (x + width))
  local dy = math.max(y - me.y, 0, me.y - (y + height))
  return math.sqrt(dx * dx + dy * dy) <= 50
end
-- Whether a trip to town to be healed is worth making here (the
-- maintainer, 2026-11-15: "let's stop doing 'town heals' unless we're in
-- progression mode... normal leveling likely does better from just starting
-- a fresh game"). Where the game must not be left it is: with the act boss
-- the objective, in a boss fight (a new game gives the boss her life back),
-- and until the Den is done (a new game undoes the clear). Anywhere else a
-- new game heals her as well, restocks her beside the vendors and puts
-- other monsters where the ones that hurt her stood.
function bot.town_heals(boss_fight)
  return (boss_fight or flag('progress') or not quest_done(QUEST_DEN) or bot:is('raven')) and true or false
end

function bot.observe_andariel_damage(m, boss)
  if boss.class_id == ANDARIEL_CLASS and (boss.alive == false or (boss.alive and boss.life_percent and boss.life_percent < 100)) then
    m.data.andariel_supply_damaged = true
  end
end

function bot.check_recovery_encounter(me)
  local encounter, hop = bot.data.recovery_encounter, trip.hop
  -- A return via a waypoint can backtrack to the source of the same journey.
  if not me.alive or bot:is('save_exit') or bot:is('andariel') or bot:is('countess')
    or (bot:is('portal_heal') and bot.data.portal_boss)
    or (bot:is('farm') and bot.data.farm_area == me.area)
    or store.get('bench.recovery_encounter') ~= true or trip.target ~= encounter.target
    or trip.status ~= 'moving' or me.id ~= encounter.player
    or not charon.game_id or charon.game_id() ~= encounter.game_id or me.area == encounter.to
    or (me.area == encounter.from and hop and hop.from == me.area and not PORTAL.same_recovery_hop(hop, encounter)) then
    bot.data.recovery_encounter = nil
  end
end

function bot.abort(me, why)
  if bot:is('save_exit') then return end
  print(string.format('act1: ABORT in %s at level %d: %s. Life %d/%d, mana %d/%d, potions hp %d mp %d, gold %d+%d, scrolls %d, among %s',
    game.level_name(me.area), me.level, why, me.life or 0, me.max_life or 0, me.mana or 0, me.max_mana or 0,
    stock.healing(), stock.mana(), me.gold or 0, me.stash_gold or 0, spare_scrolls(), crowd(me)))
  store.set('act1.abort', why)
  bot:go('save_exit', 'abort: ' .. why)
end

-- No way to town where the game must not be left (the Den before its
-- credit, a boss, progression): until 2026-11-22 the run was given up here.
-- A new game is what a player does: it puts her beside Akara, who heals her
-- for nothing, at the cost of what this game had done. The maintainer, that
-- day: "All rules are subject to change. We're basically only bound by the
-- leveling speed rule." In the paired batch before it the two runs lost this
-- way were at levels 2 and 4 (seeds 2002 and 2008, three players before the
-- Den). Only a run that keeps coming back to it without gaining a level is
-- given up (DEAD_ENDS of them), as one that cannot help itself.
function bot.dead_end(me, why)
  local DEAD_ENDS = 4
  if bot:is('save_exit') then return end
  local since = flag('dead_end.level')
  local count = since == me.level and (flag('dead_end.count') or 0) + 1 or 1
  set_flag('dead_end.level', me.level)
  set_flag('dead_end.count', count)
  if count >= DEAD_ENDS then
    return bot.abort(me, why .. string.format(' (%d times at level %d)', count, me.level))
  end
  print(string.format('act1: dead end in %s at level %d (%d at this level): %s. Life %d/%d, mana %d/%d, potions hp %d mp %d, gold %d+%d, among %s; a new game',
    game.level_name(me.area), me.level, count, why, me.life or 0, me.max_life or 0, me.mana or 0, me.max_mana or 0,
    stock.healing(), stock.mana(), me.gold or 0, me.stash_gold or 0, crowd(me)))
  bot:go('save_exit', 'dead end: ' .. why .. '; a new game')
end

-- The host calls this only on normal world teardown, never reload or stop.
function on_game_end()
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

function bot.observe_leveling(me)
  local active = bot:is('farm') and me.area == bot.data.farm_area and me.alive == true and not me.in_town
  local context
  if active then
    local policy = combat.neural
    local power = policy and policy.cast_power and policy.cast_power(combat:known_skills()) or 0
    context = leveling.context(me,build,power,game.players().configured)
  end
  leveling.observe(me,active,context)
end

function tick(frame, ms)
  if not game.ready() then
    bot.data.recovery_encounter = nil
    trip:discard_leg_resume()
    return
  end
  local me = game.me()
  bot.farm_attempt_trace.observe(bot, me, ms)
  trip:observe_leg(me, frame, ms)
  if bot.data.recovery_encounter then bot.check_recovery_encounter(me) end
  local plan = trip.mover.route_plan
  if plan and plan.area and plan.area ~= me.area then trip:release_plan() end
  GEAR.check(me, bot)
  if stock.upkeep then stock.upkeep(me) end -- observe/quarantine handoffs before death or other early returns
  bot.observe_leveling(me)
  if bot:is('save_exit') then return bot:tick() end
  local owner = MOVEMENT.pending(bot)
  local protected = owner and owner ~= 'portal_read' and owner ~= 'portal_out'
  if (bot.data.panel_close or bot.data.reward) and not owner then return bot:tick() end
  if bot:is('done') or bot:is('failed') then return end
  if bot:is('gear') and (bot.data.gear_lift or bot.data.gear_equip or bot.data.gear_stow)
    or bot:is('respec') and bot.data.respec_sent
    or bot:is('hire') and bot.data.hire_request or bot:is('revive') and bot.data.revive_request
    or bot:is('rogue_shop') and bot.data.rogue_bought
    or bot:is('portal_heal') and owner ~= 'portal_back' and me.in_town and bot.data.portal_revive_request and not bot.data.portal_revived then
    return bot:tick() -- reconcile a sent request before another controller can interrupt it
  end
  -- The same step for the same reason, a dozen times in half a minute: it
  -- is not working, whatever it is, and is not tried a thirteenth time (the
  -- maintainer, 2026-11-15: "none of our actions should ever just 'assume it
  -- worked'"). A new game the first time; the same step again in the same
  -- session is a run that has failed, to be looked at.
  if bot.repeated then
    local again = bot.repeated
    bot.repeated = nil
    local what = string.format('%s -> %s (%s)', again.from, again.to, again.reason)
    print(string.format('act1: the same step %d times in %d s, and it is not working: %s', again.count, 30, what))
    if not protected and game.ui('waypoint') then act.key(27) end
    if not bot:is('save_exit') then
      if store.get('act1.repeated') == what then
        bot.abort(me, 'the same step over and over, in two games: ' .. what)
      else
        store.set('act1.repeated', what)
        bot:go('save_exit', 'the same step over and over: ' .. what)
      end
    end
    return
  end
  if not me.alive then
    if not bot:is('dead') then bot:go('dead', 'died') end
    return bot:tick()
  end
  if bot.data.quests_synced and quest_done(QUEST_ANDARIEL) then
    return bot:go('done', 'Andariel quest credited')
  end
  if me.area >= CATACOMBS_1 and me.area <= CATACOMBS_4 and not flag('deep') then set_flag('deep', true) end
  -- (Levelling: where she goes in the area she is levelling in, room by room.)
  if bot:is('farm') and not me.in_town and me.area == bot.data.farm_area then
    bot.note_room(me)
  elseif bot.trail and not bot:is('farm') and not bot:is('collect') then
    bot.rooms_summary()
  end
  if not protected and bot.swap_gear(bot, me) then return end
  -- Reconcile before combat/loot/dodges can move across an open level border.
  if bot:is('travel') then travel_players(bot, me) end
  if not protected then bot.keep_players(bot, me) end
  if explorer then explorer:observe(me, combat:monsters()) end
  -- Frozen client: unable to act for seconds on end (stuck in an animation
  -- after a bad interaction) only ends with leaving the game.
  if me.can_act or me.in_town or bot:is('save_exit') then
    stall.frozen_since = nil
  else
    stall.frozen_since = stall.frozen_since or now()
    if now() - stall.frozen_since > FROZEN_MS then
      stall.frozen_since = nil
      print(string.format('frozen in mode %d for %d s', me.mode, FROZEN_MS / 1000))
      return bot:go('save_exit', 'client frozen')
    end
  end
  -- Stall watchdog: no movement, area change or experience for a minute means
  -- a logic hole. Re-plan; after three stalls in a row, save and exit to reset.
  local mark = string.format('%d:%d:%d:%d', me.area, math.floor(me.x / 3), math.floor(me.y / 3), me.experience)
  if mark ~= stall.mark then
    stall.mark, stall.since = mark, now()
    if now() - (stall.last or 0) > 120000 then stall.count = 0 end
  elseif now() - stall.since > 60000
    and not owner
    and not (bot:is('portal_heal') and bot.data.portal_urgent_at and not bot.data.visit_done) then
    stall.count, stall.since, stall.last = stall.count + 1, now(), now()
    local function count(kind) return stock.carried()[kind] end
    local walk = ({ sync_waypoints = bot.data.sync_wp_mover, take_waypoint = bot.data.ride_mover,
      portal_heal = bot.data.portal_mover, andariel = bot.data.andariel_mover, corpse = bot.data.corpse_mover })[bot.state]
    local holder = map.route_job_holder and map.route_job_holder()
    print(string.format('stalled in state %s (%s) for a minute: life %d/%d, mana %d/%d, resting %s, potions hp %d mp %d rv %d, target %s, mover %s/%s, trip %s, route search held by %s since frame %s (%s)',
      bot.state, game.level_name(me.area), me.life, me.max_life, me.mana, me.max_mana, tostring(combat.resting),
      count('hp'), count('mp'), count('rv'), tostring(combat.target_id), tostring(walk and walk.status), tostring(walk and walk.reason),
      tostring(trip.status), tostring(holder and holder.owner), tostring(holder and holder.frame), tostring(holder and holder.state)))
    if explorer then
      local t = explorer.target
      print(string.format('  explorer: target %s, mover %s/%s, path %s, loot item %s/%s, container %s/%s',
        t and string.format('%.0f,%.0f (%.0f away)', t.x, t.y, world.distance(me, t)) or 'none',
        tostring(explorer.mover.status), tostring(explorer.mover.reason), tostring(explorer.mover.path and #explorer.mover.path),
        tostring(loot.item), tostring(loot.mover.status), tostring(containers.object), tostring(containers.mover.status)))
    end
    if stall.count >= 3 and not bot:is('save_exit') then
      stall.count = 0
      return bot:go('save_exit', 'stalled three times')
    end
    return bot:go('decide', 'stalled')
  end
  -- Gain watchdog: the position watchdog cannot see pacing between two places
  -- (a route that keeps re-planning across an open border, for example).
  stall.areas = stall.areas or {}
  if not stall.areas[me.area] then stall.areas[me.area], stall.area_count = true, (stall.area_count or 0) + 1 end
  local gain = string.format('%d:%d:%d:%d:%d', me.experience, me.gold + (me.stash_gold or 0), combat.kills,
    stall.area_count, math.floor((combat.target_life or 0) / 5))
  if gain ~= stall.gain or me.in_town then
    stall.gain, stall.gain_at = gain, now()
  elseif now() - stall.gain_at > NO_GAIN_MS and not bot:is('save_exit') then
    stall.gain_at = now()
    print(string.format('no gain for %d s in state %s (%s)', NO_GAIN_MS / 1000, bot.state, game.level_name(me.area)))
    return bot:go('save_exit', 'no experience, gold or new ground for four minutes')
  end
  combat:upkeep(me)
  stamina.upkeep(me)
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
  -- A trip is for stocking up, never for the pool alone (the maintainer:
  -- "I never portal to town just to refill mana... I'd rather melee with my
  -- staff", and: "if we have money to stock up potions it's better to
  -- restock than melee, but in the case that we're still poor, that's when
  -- we use the save mana potions for elites and use melee rule"). With the
  -- gold for two potions she had left the Den for town, twice in one clear,
  -- half a minute each; the first hundred gold of each visit was the next
  -- scroll, and she came back with a full pool and nothing in her belt.
  -- (The scroll is priced as two potions here: this function is at Lua's
  -- limit of upvalues.)
  local stocked_up = me.gold + (me.stash_gold or 0) >= (SUPPLY_OK + 2) * MANA_POTION_GOLD
  -- Town is a scroll away or it is not near: she does not walk there for
  -- mana (the maintainer: "I would accept going to town for mana via TP
  -- scroll (not walking, waste of time!)"). Without a scroll the staff is
  -- always hers to try, wherever she is: it is that or nothing.
  local town_near = spare_scrolls() > 0
  local melee_ok = easy and (not stocked_up or not town_near or den_retreat) or broke_dry or broke_mode or not town_near
  -- Poor, her last mana potions are kept for elites (lib/combat's ELITE_RESERVE).
  combat.elite_reserve = not stocked_up
  -- And none is drunk in the Blood Moor, whose monsters fall to the staff (OPENING.clear_moor).
  -- At a build's `spend_players` or more the pool is for spending, there and
  -- in the Den alike: monsters have (N + 1) / 2 times the life, so a kill the
  -- staff made in a blow or two takes four or more, and 81 of the 162 s of
  -- staff work in the opening at eight players were with mana in her pool
  -- (2026-11-22, 24 seeds). (combat.build and the globals: this function is
  -- at Lua's limit of upvalues.)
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
  -- In the Den the pool is saved for its elite pack, until that is dead:
  -- the staff does for the rest what it can (see DEN_PACK).
  combat.save_mana = not spend and bot:is('clear') and me.area == DEN and not (bot.data.den_pack and bot.data.den_pack.gone) or false
  local life = me.max_life > 0 and me.life / me.max_life or 1
  local boss_fight = bot:is('andariel') or bot:is('countess') or (bot:is('portal_heal') and bot.data.portal_boss) or false
  local boss = bot.data.boss_id and boss_fight and game.unit('monster', bot.data.boss_id)
  if boss and bot:is('andariel') then bot.observe_andariel_damage(bot, boss) end
  local boss_left = boss and boss.alive and (boss.life_percent or 100) / 100 or nil
  local hurt = life < RETREAT_LIFE and stock.healing() == 0
  local in_transit = bot:is('travel') or bot:is('activate_waypoint') or bot:is('take_waypoint')
    or (bot:is('farm') and bot.data.farm_area ~= me.area)
  -- Out of mana where we fight for a living is a reason to restock. On the
  -- way somewhere it is only when town is a portal away and the gold is there.
  local dry
  -- No cast, nothing to drink and no blow she will strike, for two seconds
  -- of a fight (combat:stuck): a scroll to town, or the run has failed.
  local stuck = not in_transit and combat:stuck()
  if in_transit then
    dry = combat:dry(me) and spare_scrolls() > 0
      and (stock.gold(me) >= SUPPLY_OK * MANA_POTION_GOLD or has_vendor_loot())
  else
    dry = stuck or (combat:out_of_mana() and combat:threat(me, CLEAR_SIGHT))
  end
  -- Chicken: a fight going wrong ends with leaving the game, which takes no
  -- cast and cannot be blocked; potions and portals are too slow once a pack
  -- is on us. A new game and a waypoint bring us back.
  local t = now()
  stall.life = stall.life or {}
  table.insert(stall.life, { at = t, life = life, hp = me.life })
  while stall.life[1] and t - stall.life[1].at > BURST_MS do table.remove(stall.life, 1) end
  local peak, peak_hp = life, me.life
  for _, sample in ipairs(stall.life) do
    peak = math.max(peak, sample.life)
    peak_hp = math.max(peak_hp, sample.hp)
  end
  local close, near = #combat:hostiles(me, 5), #combat:hostiles(me, 8)
  combat:observe_missiles(me)
  local burning = not me.in_town and not combat:ground_clear(me)
  if burning then near = math.max(near, 1) end -- environmental fire can outlive every monster
  -- Shooters kill from beyond melee reach: an archer pack took a healthy
  -- sorceress down from 71% in three seconds without ever counting as near.
  if near == 0 and not me.in_town then
    if #(combat.missile_lanes or {}) > 0 then near = 1 end
    for _, unit in ipairs(near == 0 and combat:hostiles(me, CLEAR_SIGHT) or {}) do
      if unit.ranged then near = 1; break end
    end
  end
  local chicken
  if life < CHICKEN_CROWDED and close >= 2 then
    chicken = string.format('%d%% life with %d monsters close', math.floor(life * 100), close)
  elseif life < CHICKEN_LOW and near >= 1 then
    chicken = string.format('%d%% life with %s', math.floor(life * 100), burning and 'ground fire' or 'monsters near')
  elseif peak - life >= life and (not boss_fight or life < BURST_BELOW) and near >= 1
    and not combat:winning(COMMIT_OUTLAST) then
    -- Another two seconds like the last two would kill her (see BURST_BELOW).
    -- (In a boss fight a new game restores the boss: there the portal rule
    -- acts first and this one waits for the lower threshold, also while the
    -- portal it asked for is being opened. Forgetting that then left the
    -- game a third of a second after the portal was decided, twice.)
    chicken = string.format('%d%% life after losing %d%% in %d s', math.floor(life * 100),
      math.floor((peak - life) * 100), math.floor(BURST_MS / 1000))
  end
  if chicken and not me.in_town and not bot:is('save_exit') then
    stall.life = {}
    if me.class == 'sorceress' and me.difficulty == 0 and me.area >= 20 and me.area <= COUNTESS_CELLAR
      and tower_px_exposure > 1 then
      local cap = flag('tower_px_cap') or 8
      local next_cap = math.min(cap, tower_px_exposure >= 8 and 3 or 1)
      if next_cap < cap then
        set_flag('tower_px_cap', next_cap)
        print(string.format('act1: Tower PX cap P%d -> P%d after chicken with P%d exposure', cap, next_cap, tower_px_exposure))
      end
    end
    -- Where levelling ended in a chicken is not where to level next (at this level).
    if bot:is('farm') and bot.data.farm_area == me.area and not flag('gold_farm') then
      set_flag('farm_left', me.area .. ':' .. me.level)
    end
    bot.px_setback(me, 'a chicken')
    bot.progress_failed(me)
    if bot:is('raven') then set_flag('raven_fails.' .. me.level, (flag('raven_fails.' .. me.level) or 0) + 1) end
    print(string.format('act1: chicken in %s at level %d among %s', game.level_name(me.area), me.level, crowd(me)))
    bot:go('save_exit', 'chicken: ' .. chicken)
  -- (Only where a town heal is worth it: bot.town_heals. Levelling, she
  -- fights on with her potions and the chicken rules above decide when to
  -- leave: leaving the game takes no cast, so nothing has to be done early.)
  elseif life < PORTAL_DANGER_LIFE and peak_hp - me.life >= me.max_life * PORTAL_DANGER_LOSS and near >= 1
    and (bot.town_heals(boss_fight) or bot:is('portal_heal'))
    and not me.in_town and not bot:is('save_exit') and not combat:winning(COMMIT_OUTLAST)
    and (not bot:is('portal_heal') or not bot.data.visit_done)
    and ((bot:is('portal_heal') and not bot.data.visit_done) or emergency_scrolls() > 0 or world.nearest(game.units('object'), me, function(o)
      return o.portal and (o.owner_name == me.name or (o.class_id == 59 and o.owner_name == ''))
        and world.distance(me, o) <= 6
    end)) then
    combat.resting = false
    if not bot:is('portal_heal') then
      bot.px_setback(me, 'an emergency portal')
      print(string.format('act1: rapid life loss in %s at level %d among %s', game.level_name(me.area), me.level, crowd(me)))
      local again, encounter = emergency_again(bot, me, boss_fight)
      -- (A boss already hurt is worth more trips: a new game gives her life back.
      -- One still whole is not: seven trips went to an elite pack at her stairs.)
      if again and (not boss_fight or (boss_left or 1) >= 1) then
        bot:go('save_exit', encounter
          and string.format('emergency %d on the same warp hop %d -> %d toward %d; superunique id %d observed',
            again, encounter.from, encounter.to, encounter.target, encounter.id)
          or string.format('emergency %d in the same place; a new game has other monsters there', again))
        return
      end
      bot:go('portal_heal', 'rapid life loss; portal before chicken')
    end
    bot.data.portal_urgent_at = bot.data.portal_urgent_at or t
  elseif (bot:is('andariel') or bot:is('countess')) and life < BOSS_PORTAL_LIFE and near >= 1
    and not me.in_town and not combat:winning(COMMIT_OUTLAST)
    and services.portal_scrolls() > 0 then
    combat.resting = false
    print(string.format('act1: losing slowly in %s at level %d among %s', game.level_name(me.area), me.level, crowd(me)))
    bot:go('portal_heal', 'boss fight going down slowly; heal in town before it is a chicken')
    bot.data.portal_urgent_at = bot.data.portal_urgent_at or t
  elseif (hurt or dry) and not me.in_town and not bot:is('retreat') and not bot:is('portal_heal')
    and not bot:is('save_exit') then
    local leveling_reset = hurt and not bot.town_heals(boss_fight)
    -- The last dose can leave the belt before its healing reaches the pool.
    if not leveling_reset or dry or (combat:projected_health_percent(me, life) or 0) < RETREAT_LIFE * 100 then
      local why = hurt and 'low life and no potions' or 'out of mana and mana potions'
      local after
      combat.resting = false
      if leveling_reset then
        -- Levelling, a new game is her heal and her restock.
        after, why = 'save_exit', why .. '; a new game, not a town heal'
      elseif spare_scrolls() > 0 then
        after = 'portal_heal'
      elseif marker_stands() and me.area == COLD_PLAINS then
        -- The opening's own way to town is the waypoint ahead, and its portal the way back.
        if known_waypoints()[COLD_PLAINS] and not bot:is('take_waypoint') and not bot:is('decide') then
          after, why = 'decide', why .. '; by the waypoint, with the portal to the Den standing'
        end
      elseif hurt and bot.near_town(me) then
        -- Hurt, she walks home only from within a screen or so of it.
        after = 'retreat'
      end
      -- For mana she goes by scroll or not at all (see town_near), and for her
      -- life by scroll or from the doorstep (the maintainer: "we should never
      -- choose to walk back to town if we're not within a screen or so of
      -- town, that would be a failure mode"; a last resort town trip is "town
      -- portal, not walking"). With neither the run has failed, and says so
      -- ("if we can't cast, can't melee, and can't restock, then we've failed").
      if hurt and not after then
        bot.dead_end(me, 'hurt with nothing to drink, no scroll, and town out of reach')
      elseif stuck and not after then
        bot.dead_end(me, 'out of mana, no blow she will strike, and no scroll to town')
      -- Out of mana and poor, the staff comes before a trip (a scroll's trip
      -- is still taken once she will not strike: the healer is free, "an okay
      -- last resort").
      elseif not after or (not hurt and not stuck and broke_mode) then
        combat.resting = false -- she goes on as she is
      -- Out of mana but healthy: first pick up what the fight dropped. That gold
      -- and loot is what buys the next round of potions.
      elseif not hurt and not bot:is('collect') and gather:nearby(me) then
        bot.data.after, bot.data.after_why = after, why
        bot:go('collect', why .. '; collecting loot first')
      elseif not bot:is('collect') then
        bot:go(after, why)
      end
    end
  end
  -- Reactive dodges must not indefinitely postpone a failed recovery deadline.
  if bot:is('portal_heal') then
    if me.in_town then bot.data.portal_urgent_at = nil end
    if not me.in_town and not bot.data.visit_done and bot.data.portal_urgent_at
      and now() - bot.data.portal_urgent_at >= PORTAL_ESCAPE_MS then
      bot:go('save_exit', 'urgent town portal timed out')
    end
  end
  if bot:is('retreat') and not me.in_town and bot.data.retreat_started
    and now() - bot.data.retreat_started >= (bot.data.retreat_den and DEN_RETREAT_MS or RETREAT_MS) then
    bot:go('save_exit', 'walk to town timed out')
  end
  if MOVEMENT.pending(bot) or (bot:is('portal_heal') and not me.in_town and not bot.data.visit_done) then
    return bot:tick() -- reconcile owned movement before loot, dodge or buff can replace it
  end
  if bot:is('activate_waypoint') and bot.data.wp_since
    and now() - bot.data.wp_since > (bot.data.wp_timeout or OPTIONAL_WAYPOINT_MS) then
    return bot:tick() -- settle the expired attempt or its open panel before another dodge
  end
  if bot:is('sync_quests') and bot:elapsed() > QUEST_SYNC_MS then
    return bot:tick() -- post-kill synchronization also runs outside town
  end
  if not bot:is('save_exit') then
    loot:grab(me)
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
    if combat:dodge(me, target, passage, retain_engagement) then return end
    if combat:buff(me) then return end
  end
  bot:tick()
end

-- Route search yields to immediate actions and runs only for the fight that
-- kept control this frame.
function bot.advance_route_jobs(neural,deadline)
  if not neural.deferred_detours and not neural.deferred_escape then return end
  local detour, escape, frame = neural.detour_request, neural.escape_request, charon.frame()
  if not detour and not escape then return end
  if bot:is('portal_heal') or bot:is('save_exit') or not game.ready() then
    if detour then neural:cancel_detour() end
    if escape then neural:cancel_escape() end
    return
  end
  if detour and (combat.fight_frame ~= frame or detour.id ~= combat.target_id) then
    neural:cancel_detour()
    detour = nil
  end
  local me = escape and game.me()
  if escape and (not me or not me.alive or me.in_town or me.area ~= escape.area) then
    neural:cancel_escape()
    escape = nil
  end
  if not deadline or charon.wall() >= deadline then return end
  if detour and not detour.finished then
    trip:release_plan()
    local route = MOVEMENT.route(bot, bot.state)
    if route then route:release_route_job() end
    neural:advance_detour(me or game.me(),game.unit('monster',detour.id),deadline)
  elseif escape and (neural.escape_job or escape.frame == frame) then
    neural:advance_escape(me,deadline)
  end
end

-- A stand is any second out of town in one place with her neutral: what each
-- owner of the tick held then, once a stand, to find what she waited on.
-- (2026-11-22: of 827 s a run standing with nothing sent, the log named the
-- cause of few; one was 3.2 s after a kill and a pickup with no line at all.)
function bot.watch_idle(frame)
  local IDLE_FRAMES = 25 -- a second of play (a chunk-level local would pass Lua's limit of 200)
  frame = frame or charon.frame and charon.frame() -- (a wrapper may call tick without its arguments)
  local ok, me = pcall(game.me)
  if not ok or not me or not me.alive or me.in_town or not frame then bot.idle_watch = nil; return end
  local w = bot.idle_watch
  if not w or w.x ~= me.x or w.y ~= me.y or w.area ~= me.area or me.mode ~= 1 then
    bot.idle_watch = { x = me.x, y = me.y, area = me.area, since = frame }
    return
  end
  if w.reported or frame - w.since < IDLE_FRAMES then return end
  w.reported = true
  local pick = combat.neural and combat.neural.last_pick
  local mv = trip.mover
  local ex = explorer
  print(string.format('idle: %d frames still in %s at (%.1f,%.1f) area %d: combat %s%s target %s (pick at %s), plan %s; loot item %s mover %s; explore %s mover %s target %s query %s; trip %s mover %s plan %s; ready %s',
    frame - w.since, tostring(bot.state), me.x, me.y, me.area,
    tostring(pick and pick.name), pick and pick.global and ' (no target)' or '', tostring(combat.target_id),
    tostring(pick and pick.frame), tostring(combat.plan and (combat.plan.why or 'yes')),
    tostring(loot.item), tostring(loot.mover and loot.mover.status),
    tostring(ex and ex.level == me.area and 'here' or ex and 'elsewhere'), tostring(ex and ex.mover and ex.mover.status),
    tostring(ex and ex.target and (ex.target.id or ex.target.kind or 'point')), tostring(ex and ex.choice_query ~= nil),
    tostring(trip.status), tostring(mv.status), tostring(mv.route_plan and (mv.route_plan.job and 'job' or 'unbegun')),
    tostring(act.ready())))
end

bot.control_tick = tick
function tick(frame, ms)
  local neural = combat.neural
  local deadline = charon.wall and charon.wall() + 8
  bot.explore_deadline = deadline and store.get('bench.async_explore') == true and deadline or nil
  neural.deferred_forecast, neural.forecast_deadline = true, deadline
  neural.pending_forecast = nil
  -- Route searches get what is left of the planning window (at the default 256
  -- work units a frame, a trip stood up to 150 s waiting on one search).
  bot.travel_deadline = deadline
  trip.mover.route_deadline = bot.travel_deadline
  local previous_explorer, previous_state = explorer, bot.state
  local result = bot.control_tick(frame, ms)
  bot.watch_idle(frame)
  bot.explore_deadline = nil
  if previous_explorer and previous_explorer.choice_query and (previous_explorer ~= explorer or previous_state ~= bot.state) then
    previous_explorer:cancel_choice()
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
  return result
end
