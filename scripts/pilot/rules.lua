-- The incumbent's figures: every constant act1 decides by, each with its own comment.
--
-- Ported from game/act1.lua (lines 35-130, 174-281, 1065-1093) as it stood on 2026-11-23, without change of
-- behaviour (scripts/pilot/ADAPTER.md). The code runs with the pilot's state
-- table as its environment (pilot/state.lua): a name that was a chunk-level local
-- of act1 is a field of that table, shared by every pilot module.
return function(P)
setfenv(1, P)
TOWN, DEN, CATACOMBS_4 = 1, 8, 37
COLD_PLAINS = 3 -- earn early recovery supplies on the main route after the Den
ANDARIEL_CLASS = 156
QUEST_DEN, QUEST_ANDARIEL = 1, 6
QUEST_TOWER, COUNTESS_CELLAR = 5, 25 -- Forgotten Tower; Tower Cellar Level 5
TOWER_PREP_START, TOWER_MAX_LEVEL = 5, 11 -- optional preparation starts at five; eleven is a hard ceiling
TOWER_FAILURE_LIMIT = 3 -- a missing Countess must not restart preparation forever
QUEST_RESPEC = 41      -- Akara's free reset, armed by the Den of Evil
QUEST_SYNC_MS = 10000  -- reset if the client never receives a fresh quest record
QUEST_RETRY_MS = 1000 -- allow a full record reply before retrying, at most three attempts
QUEST_REOPEN_MS = 250 -- the native quest panel rejects reopening within 250 ms
-- Black Marsh, Outer Cloister, Jail 1 (a chicken in the Jail otherwise re-walks
-- the Barracks: two of them cost six minutes), Inner Cloister (its waypoint
-- stands at the way in from the Jail), Catacombs 2
WAYPOINT_ANCHORS = { [6] = true, [27] = true, [29] = true, [32] = true, [35] = true }
ANCHOR_WAYPOINT_MS, OPTIONAL_WAYPOINT_MS = 90000, 30000 -- restart anchors must survive nearby fights and long approaches
-- A waypoint she passes this close to and does not have is taken on the way,
-- wherever she is going and whatever she is doing: a few steps now against a
-- walk across the act later.
WAYPOINT_NEAR = 25
RECOVERY_WAYPOINT_MS = 45000 -- bound the early supply detour while avoiding repeated walks through the Moor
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
OPENING = { reach = 8, level = 2, tough = 3, clear_moor = true, stock = 4, moor_players = 1,
  waypoint_ms = 150000 }
WAYPOINT_ABSENT_REACH, WAYPOINT_ABSENT_MS = 8, 2000 -- this close for this long without the object: it is not there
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
WAYPOINT = { beside = 12, clicks = 2, walk = 9.4, near = 12, stand = 3 }
-- The click: the game walks her the last steps and opens the panel. Proof:
-- the panel is open. A matching deferred interaction retains the request.
HIRE_MIN_GOLD = 300    -- a Normal Act 1 Rogue costs a few hundred
ENTER_ABOVE = 1        -- resource farms stay near our level
-- Chicken: leave the game (instant, unlike a portal cast) when a fight turns.
CHICKEN_CROWDED, CHICKEN_LOW = 0.25, 0.15 -- with 2+ monsters close / any monster near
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
BURST_BELOW = 0.40
BURST_MS = 2000
PORTAL_DANGER_LIFE, PORTAL_DANGER_LOSS = 0.60, 0.20 -- portal before damage reaches chicken thresholds
-- A fight the combat policy projects to end with this much of our life budget
-- is finished where we stand; leaving it for town hands the monsters the time.
COMMIT_OUTLAST = 0.4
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
BOSS_PORTAL_LIFE = 0.5
-- The third emergency portal from one place is a new game instead. A portal
-- comes back to the pack that caused it: a lightning pack beside the Inner
-- Cloister waypoint sent her home seven times in ninety seconds, and the new
-- game that ended it had other monsters there.
EMERGENCY_REACH, EMERGENCY_LIMIT = 30, 3
PORTAL_ESCAPE_MS = 4000 -- an urgent outbound attempt must not become an endless fight
UNSAFE_RETURN_HOPS = 1 -- walk at most this many levels to avoid returning through a contested portal
-- A boss left with her company in sight is rejoined on foot from this many
-- levels away: they gather at the portal while we are in town. Andariel was
-- at 25% when a portal opened beside her hall came back to five Afflicted,
-- five Dark Ones and their shamans: 68% of a full life in two seconds, a new
-- game, and her life back. Without the boss in sight the portal is the way
-- back as usual: the walk passes the same monsters and more besides.
BOSS_RETURN_HOPS, BOSS_CROWD = 2, 2
FROZEN_MS = 5000      -- unable to act this long: leave the game
NO_GAIN_MS = 240000   -- no experience, gold, kill, new area or target damage this long: start a new game
NOT_FARMED = { [1] = true, [38] = true, [39] = true } -- town, Tristram, Cow Level
-- Supplies: mana potions and rejuvenations carried plus those the gold buys.
-- Below SUPPLY_LOW pushing on is pointless (she runs dry before looting), so
-- she farms gold in an easy area near a waypoint until SUPPLY_OK is carried.
SUPPLY_LOW, SUPPLY_OK = 2, 6 -- a resource detour needs an actual shortage
EARLY_FORWARD_AREAS = { [3] = true, [4] = true, [10] = true, [5] = true } -- main route before Black Marsh
EARLY_FORWARD_LIFE, EARLY_FORWARD_MANA = 0.85, 0.75 -- current resources can bridge one early travel reserve
MANA_POTION_GOLD = 60
HEALING_POTION_GOLD = 30 -- Normal Akara's minor healing potion
SCROLL_GOLD = 100        -- a town portal scroll, with room to spare
GOLD_FARM_BELOW = 3   -- gold farms have monsters at least this many levels below us
FARM_DRY_MS = 90000   -- abandon a money sweep that cannot add one mana potion's budget
TRAVEL_SIGHT = 12      -- worthwhile packs in reach; close threats always count
-- An elite pack is kept off when it would kill her in less than twice the
-- time she needs to kill it, both fought beside it (combat:pack_lethality:
-- her share of that race lost, a third at exactly twice). The margin is for
-- what the reckoning leaves out: blows that land together, what else walks
-- in. Until 2026-11-15 it was a pack that would take about four tenths of
-- her life in four seconds, whatever it took to kill (the maintainer: "Why
-- aren't we comparing 'time to die' to 'time to kill'?").
ELITE_RISK = 1 / 3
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
WORTH = { share = 0.9, below = 2, first = 2, last = 39 } -- first, last: the act's level ids outside town
CLEAR_SIGHT = 24       -- fight everything this close while clearing or farming
RETREAT_LIFE = 0.50   -- leave time to open a portal after the last healing potion
RETREAT_MS = 60000   -- a blocked walk home must not replace a quick reset with endless combat
DEN_RETREAT_MS = 150000 -- out of the Den a reset is not quick: it undoes the clear
RECOVERED_LIFE, RECOVERED_MANA = 0.8, 0.5 -- a level gained on the walk home refills both: turn back
-- No stamina potions are bought (the maintainer, 2026-11-15: "don't buy
-- stamina potions, we don't really need them"): four a visit were 475 gold
-- of the 4,300 a run spent in its first half hour, which sold 3,600 of
-- loot. Those she finds are still kept and drunk (loot.SUPPLIES, lib/stamina).
POTIONS = { hp = 4, mp = 10, vps = 0, yps = 2, tsc = 1 }
-- In the Catacombs the fights are paid for in life: twice the healing.
DEEP_POTIONS = { hp = 8, mp = 10, vps = 0, yps = 2, tsc = 1 }
CATACOMBS_1 = 34
BOSS_HEALING = 3 -- healing doses to walk up to a boss with
ADDS_SIGHT = 16 -- a boss's company this close is fought before the boss is singled out
-- Andariel is met back along the way in, not in her hall: she outruns her
-- company, which then arrives through the door a few at a time.
LURE_BACK, LURE_MIN, LURE_MS = 30, 12, 6000 -- subtiles walked back; least worth walking; give up after
TRAIL_STEP, TRAIL_POINTS = 4, 60 -- breadcrumbs of the approach
-- Progression (see `objective`): the act boss is what she is after. It is
-- put off, at her present level, once the way to the boss has ended in
-- PROGRESS.tries chickens: she levels where it pays until the next level and
-- tries again. Nine chickens in a row went to the elite Afflicted by the
-- stairs to Andariel at level 11, a quarter of an hour, without a level
-- gained or a step nearer.
PROGRESS = { tries = 2 }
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
RAVEN = { quest = 2, area = 17, name = 'Blood Raven', tries = 2, trips = 2, hires = 3, walk = 2, shop = 250, again_ms = 2500, quiet = 20,
  revives = 2, revive_guess = 300 }
end
