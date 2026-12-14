-- Class build data: point allocation, supplies and neural action configuration.
--
-- A build has:
--   element     main damage type, for weighing monsters against resistances
--   range       preferred attack distance in subtiles
--   stats       stat ids spent in rotation (0 str, 1 energy, 2 dex, 3 vit)
--   skills      skill names in the order points are spent (repeat a name to rank it up)
--   skill_overflow  optional skill name that takes spare points when an unlocked
--               planned skill is at its character-level cap (level - req + 1) or max rank
--   respec_skills / respec_skill_overflow  planned post-respec skill order (around level 18-20)
--   den_level   character level at which the Den of Evil is worth entering
--   den_marker  true: open with the starting scroll's portal beside the Den,
--               clear on to the Cold Plains waypoint and level 2, and come
--               back through the portal (game/act1.lua, OPENING)
--   enter_gap   levels an area's monsters may be above the character before
--               it levels up nearby instead of walking in (nil: no such gate)
--   follow_pay  true: no area is gated by level. After the Den she is always
--               where the optimizer says a kill pays best (lib/leveling),
--               and falling pay in out-levelled areas moves her on through
--               the act (game/act1.lua, REFRESH). enter_gap is then unused
--   players_by_gold  true: the players setting follows her gold at all times
--               after the Den (game/act1.lua, PX), and nothing else sets it
--   players     the count she is kept at after the Den instead, whatever her
--               gold (nil: by her gold), or counts by level (builds.players_at)
--   den_players the count until the Den is done: the Blood Moor on the way out,
--               the Cold Plains and the Den itself (nil: one, and the opening's
--               own count on the way out)
--   poor_players the count after the Den while she is poor (game/act1.lua,
--               MEANS), until she can pay for six mana doses (nil: as ever)
--   fight_shooters  true: what shoots is fought like anything else that pays
--   trade           false: where she casts from is worked out, subtile by
--                   subtile, as the most damage for the life and mana it costs
--   blood_raven     the level at which Blood Raven is killed for Kashya's
--                   Rogue (nil: never)
--   hireling        the level from which a Rogue is hired of Kashya with the
--                   gold she has to spare, one who shoots cold (nil: none is
--                   hired, kept alive or outfitted)
--   face            true: she steps up beside her target to cast when that
--                   pays (see the sorceress)
--   aim_bolts       false: a Charged Bolt volley is reckoned by the measured
--                   share that lands from each distance; otherwise by where
--                   its bolts will go (lib/bolts), with a step to the spot
--                   that lands the most
--               and is no danger (the maintainer, 2026-11-14: "I'll dodge and
--               advance on them at the same time, and then when I'm close
--               enough to kill with my spells, that's when I commit and kill
--               them", "but I'll skip if it's not worth the time"). Without
--               it nothing that shoots is fought by choice and the ground it
--               reaches is not fought on (their rule of 2026-11-12)
--   gold_farm   false: never detour to an easy area for gold when the mana
--               reserve is short (default: do)
--   tower_prep  whether the optional Forgotten Tower preparation is considered:
--               true (as often as the strategy network chooses), 'once' (until
--               the Countess has been killed), or false
--   buffs       self-buff skill names kept up outside of close combat
--   mana_first  buy mana before healing supplies for a spell-dependent build
--   melee_skill optional learned melee skill offered alongside basic attacks
--   staff       a weapon bought for her attack (the first of `attacks`), out
--               of the gold above a restock: { levels = the least it must add
--               to that skill, gold = what is kept back for it from what
--               ranks below it (the tome of identify, a hireling) until she
--               wields one }
--   progress_level  short of this level she levels by area in the act she
--               is in and its boss is not her objective, whatever the next
--               act would pay; from it, and without it, the boss becomes the
--               objective once the next act pays more (game/act1.lua)
--
-- The Sorceress commits to Charged Bolt until her Nova respec around level
-- 18-20 (the maintainer, 2026-12-14: Maxroll's D2R leveling order depends on
-- shopping a +3 Charged Bolt staff early, so dump Charged Bolt instead, with
-- Frost Nova at 6 and Static Field at 8 when committing to Andariel). The
-- Maxroll order stays available as the `maxroll` variant for comparison.

-- Committed Charged Bolt leveling order until the Nova respec (around level 18-20):
--   levels 2 to 5 and the Den's reward   Charged Bolt (ranks 1 to 5)
--   level 6                              Frost Nova (1)
--   level 7                              Charged Bolt (6)
--   level 8 (commit to Andariel)         Static Field (1)
--   levels 9 to respec (18-20)           Charged Bolt (to rank 20, spare points to Static Field)
local CHARGED_BOLT = {
  'Charged Bolt', 'Charged Bolt', 'Charged Bolt', 'Charged Bolt', 'Charged Bolt',
  'Frost Nova',
  'Charged Bolt',
  'Static Field',
  'Charged Bolt', 'Charged Bolt', 'Charged Bolt', 'Charged Bolt', 'Charged Bolt',
  'Charged Bolt', 'Charged Bolt', 'Charged Bolt', 'Charged Bolt', 'Charged Bolt',
  'Charged Bolt', 'Charged Bolt', 'Charged Bolt', 'Charged Bolt',
  'Static Field', 'Static Field', 'Static Field', 'Static Field', 'Static Field',
  'Static Field', 'Static Field', 'Static Field', 'Static Field', 'Static Field',
  'Static Field', 'Static Field', 'Static Field', 'Static Field', 'Static Field',
  'Static Field', 'Static Field', 'Static Field', 'Static Field',
}

-- Planned post-respec Nova order (around level 18-20):
--   1 point each in Warmth, Frost Nova, Static Field, Telekinesis, Teleport
--   hard into Nova (capped at level - 12 + 1 per level, up to rank 20)
--   spare points (while Nova is capped at the current level, or once maxed) into Static Field
local NOVA_RESPEC = {
  'Warmth', 'Frost Nova', 'Static Field', 'Telekinesis', 'Teleport',
  'Nova', 'Nova', 'Nova', 'Nova', 'Nova', 'Nova', 'Nova', 'Nova', 'Nova', 'Nova',
  'Nova', 'Nova', 'Nova', 'Nova', 'Nova', 'Nova', 'Nova', 'Nova', 'Nova', 'Nova',
  'Static Field', 'Static Field', 'Static Field', 'Static Field', 'Static Field',
  'Static Field', 'Static Field', 'Static Field', 'Static Field', 'Static Field',
  'Static Field', 'Static Field', 'Static Field', 'Static Field', 'Static Field',
  'Static Field', 'Static Field', 'Static Field', 'Static Field',
}

-- Historical Maxroll Sorceress Leveling order (https://maxroll.gg/d2/guides/sorceress-leveling),
-- retained as the `maxroll` variant for comparisons.
local MAXROLL = {
  'Charged Bolt', 'Charged Bolt', 'Charged Bolt', 'Charged Bolt',
  'Frost Nova', 'Static Field',
  'Static Field', 'Static Field', 'Static Field',
  'Telekinesis',
  'Frozen Armor',
  'Nova', 'Nova', 'Nova', 'Nova', 'Nova', 'Nova',
  'Teleport', 'Nova',
  'Nova', 'Nova',
  'Static Field',
  'Nova', 'Nova', 'Nova', 'Nova', 'Nova', 'Nova',
}
--
-- builds.for_class(class [, variant]) gives a class's build, or that build
-- with the named variants laid over it ('level12', or several joined with
-- '+'): what a trial changes, and nothing else. The Act 1 bot reads the
-- variant from the store key `act1.build`.

local builds = {}

builds.barbarian = {
  element = 'physical',
  den_level = 3,
  range = 2.8,
  stats = { 3, 3, 3, 0, 0 },
  skills = { 'Bash', 'Bash', 'Bash', 'Sword Mastery', 'Axe Mastery', 'Howl', 'Double Swing' },
  melee_skill = 'Bash',
}

builds.sorceress = {
  element = 'lightning',
  den_level = 1, -- the Den's monsters are the Moor's level and denser; without the opening below she goes straight in
  den_marker = true, -- with it she comes back at level 2, with her first spell
  -- Whether the Blood Moor is searched for gold, until she can pay for six
  -- mana potions, before she goes on to the Cold Plains. Off: the
  -- maintainer's target is the Den beaten by 4:30, and the search alone
  -- took 300 to 600 seconds in four runs and on an unlucky map left her as
  -- poor as before. What she finds on the way is sold in town before the
  -- portal as it is (306 gold and ten mana potions in the one run where the
  -- stage ended at once, and that Den was cleared in 142 seconds).
  moor_first = false,
  mana_first = true,
  -- One level behind an area's monsters the route holds. Two behind (7 in the
  -- Barracks, 9 in the Catacombs) nearly every pack forced an emergency
  -- portal or a chicken; three behind, with the Tower skipped as well, she
  -- reached the Barracks at level 6 four minutes sooner and could neither
  -- survive nor pay for potions there (seven exits in five minutes).
  enter_gap = 1,
  -- The Tower is where the first gold and levels come from: without it she
  -- arrives at the monastery broke. The strategy network decides how long.
  players_by_gold = true,
  -- And after the Den that setting is one player, whatever her gold (the
  -- maintainer, 2026-11-15: "I think the players settings are just not
  -- working for us, let's make it fixed to players 1"). Without `players`
  -- the count follows her gold again (game/act1.lua, PX).
  players = 1,
  follow_pay = true, -- the maintainer's experiment of 2026-11-12; enter_gap above is the margin it replaces
  -- No detour to an easy area for gold: where she goes is the optimizer's
  -- choice alone. With both rules she rode the waypoint between the Black
  -- Marsh (short of mana: go and earn in the Cold Plains) and the Cold
  -- Plains (resources will do: go where a kill pays best, the Tower) for as
  -- long as the game ran. Being broke means one player and opened chests.
  gold_farm = false,
  -- Tried on 2026-11-14 and switched off again: in three full runs with it
  -- she was level 10 at 37:27, or not at all in 45 minutes, and reached
  -- Catacombs 4 in none; in two without, level 10 at 25:38 and 38:19 and
  -- Catacombs 4 in both. Being allowed to fight archers is not the
  -- maintainer's dodge-and-advance: she stood under champion Dark Archers
  -- in the Tower's cellars. The switch waits for that to be written.
  fight_shooters = false,
  -- Off: tried side by side on 2026-11-14, five Den clears each on the same
  -- code, it was credited at 5:13 on average with it (4:11 to 6:04) and 5:01
  -- without (4:30 to 5:50), every run clean in both. The working-out is
  -- right about a volley that will miss; a volley it promises three or four
  -- bolts from lands about one and a half.
  aim_bolts = false,
  -- Where she casts from is the best trade on the map of what each subtile
  -- costs her and what a cast lands from it (lib/neural_combat's `trade`).
  -- Off: in its first trial (2026-11-15, five runs of fifteen minutes from a
  -- level 9 checkpoint against five without) she killed 50 a run against 68
  -- and made 164 casts against 252, for as many emergency portals (5.6
  -- against 5.2) and chickens (2.0 against 1.8). Six in ten of the 3,500
  -- steps it took were for the same or less damage at a lower cost, and a
  -- fifth of them from spots costing her 3% of her life a cast or less:
  -- with mana for fifty casts, any cost at all outweighs a quarter second's
  -- walk. Time is not in the measure yet.
  trade = false,
  -- She steps up beside what she casts at when the damage that lands from
  -- there is worth what standing there costs her (lib/neural_combat's
  -- `close`): a Charged Bolt volley from the next subtile lands nearly whole,
  -- twice what lands from three. The maintainer, 2026-11-15, after a run of
  -- their own to the Tower: "I never kited anything once"; "get right up in
  -- everything's face and kept them chilled and then got the highest dps I
  -- could".
  face = true,
  -- The level she takes Blood Raven on at, for the Rogue Kashya gives for it
  -- (the maintainer, 2026-11-15: "her non-lightning damage could really help
  -- smooth out our runs, especially against the big head monsters"). She is
  -- beside the Burial Grounds until then: the crypts are where she levels.
  -- Not any more (the maintainer, later that day: "no point, just remove the
  -- blood raven requirement and level until kashya organically offers a merc
  -- without the quest, then hire a cold merc and it's business as usual").
  -- At 6 she had gone to the Tower at 5, come back across the act for the
  -- quest and gone to the Tower again; at 5 one lost fight had her stand off
  -- Blood Raven for eleven minutes. Kashya hires Rogues out from level 8
  -- without the quest.
  blood_raven = nil,
  hireling = 8,
  tower_prep = false, -- with it the Tower is the optimizer's to choose, not a rule's
  range = 7,
  buffs = { 'Frozen Armor' },
  stats = { 3 },
  -- Maxroll's attributes: Vitality with the points of levels 2 to 10, then
  -- Strength with those of 11 to 13 (10 to 25), then Vitality again. (Its
  -- next step, 22 more into Strength over levels 17 to 21, is past this act
  -- and not written.) Until 2026-11-15 it was Strength to 15 with the points
  -- of level 4, the maintainer's own figure for leather armour, a skull cap
  -- and a buckler.
  strength = 25,
  strength_level = 11,
  -- What lib/gear reckons with. Life and mana a point gives (CharStats.txt
  -- LifePerVitality and ManaPerMagic, in quarters there: 8 and 8).
  life_per_vitality = 2,
  mana_per_energy = 2,
  -- The skills that can be her attack, with the skill tab items name them by
  -- (class x 8 + page: fire 8, lightning 9, cold 10).
  attacks = {
    { name = 'Charged Bolt', id = 38, tab = 9 },
    { name = 'Fire Bolt', id = 36, tab = 8 },
    { name = 'Ice Bolt', id = 39, tab = 10 },
  },
  -- Maxroll: "With 3,500+ gold, buy a +x to Charged Bolt Short Staff" from
  -- Akara ("+2 costs about 3,500 gold and a +3 costs 5,500+"). With Charged
  -- Bolt left at four points the staff is a third of its level.
  staff = { levels = 2, gold = 3500 },
  -- Frames a cast takes by faster cast rate (her casting animation's steps,
  -- from memory of the data like the potion table in lib/supplies: used to
  -- rank gear, never to time a cast).
  cast_frames = { { 0, 13 }, { 9, 12 }, { 20, 11 }, { 37, 10 }, { 63, 9 }, { 105, 8 }, { 200, 7 } },
  -- Committed Charged Bolt leveling order (see CHARGED_BOLT above) and planned
  -- post-respec Nova order (NOVA_RESPEC, around level 18-20).
  skills = CHARGED_BOLT,
  respec_skills = NOVA_RESPEC,
  respec_skill_overflow = 'Static Field',
}

-- Charged Bolt with every point to level 12 but one each in Static Field and
-- Frost Nova (`cbmax` below, and the level-12 default): 9, 1 and 1. After 11
-- it is Maxroll's Nova, with Telekinesis just before Teleport at 18 (the
-- maintainer: "I don't care when we take telekinesis as we can get teleport at
-- level 18"); a respec at 12 may replace all of it.
local CB_MAX = {
  'Charged Bolt', 'Charged Bolt', 'Charged Bolt', 'Charged Bolt', 'Charged Bolt',
  'Static Field', 'Frost Nova', 'Charged Bolt', 'Charged Bolt', 'Charged Bolt', 'Charged Bolt',
  'Nova', 'Nova', 'Nova', 'Nova', 'Nova', 'Telekinesis', 'Teleport', 'Nova', 'Nova', 'Nova',
  'Static Field', 'Nova', 'Nova', 'Nova', 'Nova', 'Nova', 'Nova',
}

-- With the Den point, the first post-opening spell can slow a pack on the
-- approach to the monastery. Static Field is learned at the next level.
local CHILL_FIRST = {unpack(CB_MAX)}
CHILL_FIRST[6], CHILL_FIRST[7] = CHILL_FIRST[7], CHILL_FIRST[6]

-- Fire Bolt from level 2 (the build optimizer's fastest orders to level 12 from
-- level 1, work/yarb/buildopt V3b, 2026-11-22): a straight missile that lands
-- whole on what it is aimed at, at 2.5 mana a cast, where a Charged Bolt volley
-- lands a third to a half from three subtiles. Its element is fire, so what pays
-- is weighed by fire resistance, and the staff she buys adds to Fire Bolt.
-- Frost Nova and Static Field at 6 as in every order; the point of a level-5
-- Den credit waits for them. Past 11, Fire Bolt to Telekinesis and Teleport.
local function fire_order(eleventh)
  local skills = { 'Fire Bolt', 'Fire Bolt', 'Fire Bolt', 'Fire Bolt', 'Frost Nova', 'Static Field',
    'Fire Bolt', 'Fire Bolt', 'Fire Bolt', 'Fire Bolt', eleventh,
    'Fire Bolt', 'Fire Bolt', 'Fire Bolt', 'Fire Bolt', 'Fire Bolt', 'Telekinesis', 'Teleport' }
  return { element = 'fire', skills = skills, attacks = {
    { name = 'Fire Bolt', id = 36, tab = 8 },
    { name = 'Charged Bolt', id = 38, tab = 9 },
    { name = 'Ice Bolt', id = 39, tab = 10 },
  } }
end

-- What a trial lays over a class's build: builds.for_class(class, 'name').
builds.variants = {
  sorceress = {
    -- Level 12 in this act before its boss is the objective, where the build
    -- alone goes on once the next act pays more (the maintainer's trial of
    -- 2026-11-15: "a 'get to level 12' in the tower variant that does that
    -- before attempting to kill Andy for progression", then "make it a 'act
    -- 1 to level 12' instead of tower levels"). One run each that day, on
    -- Maxroll's build: held to the Tower's levels until 12, Andariel was
    -- dead at 52:26 at level 13; without it she was reached at level 10 or
    -- 11 after 61 and 78 minutes and not killed in 80; as Countess runs
    -- ("clear toward the countess specifically, not clear whole levels") the
    -- Countess fell twice in forty minutes, not before level 9, and Andariel
    -- had 7% left at 80.
    -- With it, from 2026-11-22, five players after the Den and 30 gold a cell
    -- for what is picked up to sell (`p5` and `loot30` below): on twelve
    -- paired seeds the pair reached level 12 in all twelve at a median of
    -- about 2,330 s, against 11 of 12 at one player's 4,547 (eight seeds).
    -- The maintainer: "All rules are subject to change. We're basically only
    -- bound by the leveling speed rule." A later variant overrides either.
    -- And eight players until the Den is done (`den8`): over 24 paired seeds
    -- (2001-2024) eight before the Den came to about 2,250 s against about
    -- 2,600 for one before it, with fewer chickens than five before it (53
    -- against 73). Eight after the Den as well (`level12+p8`) was 1,943 s on
    -- the first twelve and 2,441 on the next, against 2,280 and 2,221: no
    -- better on balance, with a slow tail past 3,000 s.
    -- And one player while she is poor (`poor1`): on 24 paired seeds it
    -- changed six runs, took the slowest from 3,553 s to 2,799 (a broke loop
    -- of twenty games on seed 2008, now 2,514) and the mean by -43 s (+-48).
    -- Its points are `cbmax`'s below (the maintainer: "for now you can just
    -- assume 'charged bolt full steam ahead' for the build until we find out
    -- otherwise"; a respec at 12 is allowed, so nothing past 12 binds it). On
    -- 24 paired seeds it was even with Maxroll's (+25 s +-62; `cbstatic` +39
    -- +-78): the time to 12 is not in the casting.
    level12 = { progress_level = 12, players = 5, den_players = 8, poor_players = 1,
      loot_sale = { min = 30, per_cell = 30 }, skills = CB_MAX },
    -- The fast Act I route can commit once the Sorceress reaches level 10.
    earlyandy = { progress_level = 10 },
    -- Normal speed run. Charged Bolt through Act I with Frost Nova at 6 and
    -- Static Field at 8, where she commits to killing Andariel.
    sprint = { progress_level = 8, players = 3, den_players = 8, poor_players = 1,
      loot_sale = { min = 30, per_cell = 30 }, skills = CHARGED_BOLT },
    -- Post-respec Nova order (around level 18-20): Warmth, Frost Nova, Static Field,
    -- Telekinesis, Teleport, then Nova with spare points into Static Field.
    novarespec = { skills = NOVA_RESPEC, skill_overflow = 'Static Field' },
    -- Maxroll's points, kept for comparison against the Charged Bolt order.
    maxroll = { skills = MAXROLL },
    -- The players count after the Den, for the level-12 screen (2026-11-22).
    -- Monster life and experience both scale by (N + 1) / 2, so experience a
    -- cast is the same at any count and experience a subtile walked grows
    -- with it; walking and running were 2,430 s of a run at one player,
    -- casting 733. What a fight costs in time and potions at the higher
    -- count is what the screen measures.
    p1 = { players = 1 },
    p3 = { players = 3 },
    p5 = { players = 5 },
    p8 = { players = 8 },
    -- By level: at five players from the Den one run of eight was broke and
    -- dry at level 4 among Bonebreaker's pack (2 gold, no scroll); the other
    -- seven reached level 12 in 2,220 to 2,842 s against 3,737 to 4,763 at one.
    -- What is picked up to be sold: at five players she makes half the kills
    -- for the same experience, and so half the drops, against the same mana:
    -- 218 to 221 gold earned and 185 to 190 spent per 1,000 experience, and
    -- three runs in 24 aborted broke at levels 7 and 8 (2026-11-22). The default
    -- is 60 gold a cell (lib/loot).
    loot30 = { loot_sale = { min = 30, per_cell = 30 } },
    b35 = { players = { 3, [6] = 5 } },
    -- The count before the Den is done (2026-11-22). Levels 1 to 4 were 566 s
    -- of a 2,357 s run at five players after it, at 300 to 1,600 experience a
    -- minute against 2,600 to 4,000 in the Tower: at one player the Moor and
    -- the Den are mostly walking. Experience a cast is the same at any count.
    den3 = { den_players = 3 },
    den5 = { den_players = 5 },
    den8 = { den_players = 8 },
    -- The count while she is poor, after the Den (game/act1.lua, PX).
    poor1 = { poor_players = 1 },
    poor3 = { poor_players = 3 },
    b358 = { players = { 3, [6] = 5, [9] = 8 } },
    -- The pool is for spending at two players or more (game/act1.lua): no
    -- staff work to save it in the Blood Moor or the Den.
    spend2 = { spend_players = 2 },
    -- Points for the level-12 screen (2026-11-22, the maintainer: "a charged
    -- bolt build might be better possibly but it suffers from range and lack
    -- of true aoe damage"). Maxroll's stops Charged Bolt at four and spends
    -- levels 6 to 11 on Static Field (4), Frost Nova, Telekinesis and Frozen
    -- Armor. A volley's bolts and their damage both grow with its level and
    -- its mana by half a point, so damage a mana grows with it; Static Field
    -- takes a share of a pack's life, which at five or eight players is two to
    -- four times what it is alone. Both keep Frost Nova for the chill. What
    -- follows level 11 is Maxroll's, unchanged.
    cbmax = { skills = CB_MAX },
    chillfirst = { skills = CHILL_FIRST },
    cbstatic = { skills = {
      'Charged Bolt', 'Charged Bolt', 'Charged Bolt', 'Charged Bolt', 'Charged Bolt',
      'Static Field', 'Frost Nova', 'Static Field', 'Static Field', 'Charged Bolt', 'Charged Bolt',
      'Nova', 'Nova', 'Nova', 'Nova', 'Nova', 'Telekinesis', 'Teleport', 'Nova', 'Nova', 'Nova',
      'Static Field', 'Nova', 'Nova', 'Nova', 'Nova', 'Nova', 'Nova',
    } },
    -- Fire Bolt 9 or 8 with Static Field 1 or 2 to level 12 (above). Modelled
    -- at about 160 s faster than `cbmax` with every route held fixed, and no
    -- faster once fitted to the measured runs, where casting time and walking
    -- traded against each other. Live on 24 paired seeds (2101-2124, 2026-11-22):
    -- fire9 +60 s (+-84) and fire8 +101 (+-80) against `level12`'s 2,189, with
    -- 28 and 35 chickens against 57 and the slowest run 2,555 against 3,335.
    -- She cast 210 s more a run and ran 80 s less: at five and eight players a
    -- Fire Bolt does less a second than a volley from up close.
    fire9 = fire_order('Fire Bolt'),
    fire8 = fire_order('Static Field'),
  },
}

-- The players count a build keeps after the Den at her level: a number, or a
-- table of counts by the level each starts at (`{ 3, [6] = 5 }`: three from
-- level 1, five from level 6). Nil when the build keeps none.
function builds.players_at(build, level)
  local players = build.players
  if type(players) ~= 'table' then return players end
  local count, from = nil, 0
  for start, value in pairs(players) do
    if start <= level and start > from then count, from = value, start end
  end
  return count
end

-- Any other class fights with its basic attack until it gets a build.
builds.default = {
  element = 'physical',
  den_level = 3,
  range = 2.8,
  stats = { 3, 0 },
  skills = {},
}

local laid = {}
function builds.for_class(class, variant)
  local base = builds[class] or builds.default
  if not variant or variant == '' then return base end
  local key = class .. ':' .. variant
  if not laid[key] then
    local build = { variant = variant }
    for name, value in pairs(base) do build[name] = value end
    for name in variant:gmatch('[^+]+') do
      local over = (builds.variants[class] or {})[name]
      -- A name that is not a variant is a mistake in whoever asked, not the plain build.
      if not over then error('no build variant "' .. name .. '" for the ' .. class, 2) end
      for field, value in pairs(over) do build[field] = value end
    end
    laid[key] = build
  end
  return laid[key]
end

return builds
