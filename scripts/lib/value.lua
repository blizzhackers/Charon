-- What monsters and areas are worth to a build, from the game's own data.
--
-- Experience is weighed against *effective* life: average life divided by what
-- the build's element still does through the monster's resistance. Fallen and
-- Quill Rats (1-5 life, ~20 experience) are worth far more per hit than their
-- level suggests; lightning-resistant Tainted are poor for a Charged Bolt
-- sorceress whatever their level. Scores are experience per point of damage.

local value = {}

local monster_cache = {}

function value.monster(class_id)
  local info = monster_cache[class_id]
  if info == nil then
    info = game.monster_info(class_id) or false
    monster_cache[class_id] = info
    -- The game's own ranking of the class as a target, once in the log for
    -- each: to see whether it tells the ones worth killing first.
    if info and info.threat then
      print(string.format('value: class %d %s, threat %d, %s%s, walks %s runs %s, blow %s-%s, skill %s-%s', class_id,
        tostring(info.name), info.threat, info.melee and 'melee' or 'no melee', info.ranged and ', shoots' or '',
        tostring(info.speed), tostring(info.run), tostring(info.attack_min), tostring(info.attack_max),
        tostring(info.skill_min), tostring(info.skill_max)))
      if (info.attack2_max or 0) > 0 then
        print(string.format('value: class %d %s second attack %s-%s', class_id, tostring(info.name),
          tostring(info.attack2_min), tostring(info.attack2_max)))
      end
      -- What its blows carry besides (MonStats.txt's elemental slots), once for each class.
      local kinds = { 'fire', 'lightning', 'magic', 'cold', 'poison', 'life drain', 'mana drain', 'stamina drain', 'stun',
        'random', 'burning', 'freeze' }
      for _, add in ipairs(info.additions or {}) do
        print(string.format('value: class %d %s adds %s %s-%s to attack mode %s, %s%% of the time', class_id, tostring(info.name),
          tostring(kinds[add.type] or add.type), tostring(add.min), tostring(add.max), tostring(add.mode), tostring(add.chance)))
      end
      -- How often it can swing (AnimData.d2 and aidel), likewise once.
      for _, swing in ipairs(info.swings or {}) do
        if swing.mode == 4 or swing.mode == 5 then
          print(string.format('value: class %d %s attack mode %d takes %.1f frames (%d at %d/256, the blow on frame %d) and %d idle: %.2f a second, %.2f chilled',
            class_id, tostring(info.name), swing.mode, swing.frames * 256 / swing.speed, swing.frames, swing.speed, swing.hit or 0,
            info.ai_delay or 0, value.cadence(info, swing.mode), value.cadence(info, swing.mode, value.chill(class_id))))
        end
      end
      -- And what its animations let fly (Missiles.txt), likewise once.
      for _, entry in ipairs(info.missiles or {}) do
        local missile = game.missile_info and game.missile_info(entry.id)
        if missile then
          print(string.format('value: class %d %s lets fly missile %d in mode %d: %.1f-%.1f physical, %s %.1f-%.1f, %d/128 of her blow%s%s',
            class_id, tostring(info.name), entry.id, entry.mode, missile.min or 0, missile.max or 0,
            tostring(kinds[missile.element] or 'no element'), missile.element_min or 0, missile.element_max or 0,
            missile.source_damage or 0, missile.of_skill and string.format('; a skill\'s (%d), not these', missile.skill or 0) or '',
            missile.formula and '; with a formula on top' or ''))
        end
      end
    end
  end
  return info or nil
end

-- Base class damage path, not actor eligibility or a future attack schedule.
-- Callers still exclude skills, equipment/modifiers and unsupported difficulty;
-- moving attacks use this damage path but need a different timing model.
function value.physical_attack(info, mode)
  if mode~=4 and mode~=5 then return nil,'unsupported_mode' end
  if not info or info.mode_chart~=0 then return nil,'mode_chart' end
  local prefix=mode==4 and 'attack' or 'attack2'
  local missile=info[prefix..'_missile']
  if type(missile)~='number' or missile~=math.floor(missile) or missile < -32768 or missile>=0 then return nil,'missile' end
  if info[prefix..'_has_additions']~=false then return nil,'additions' end
  local moving=info[prefix..'_moves']
  if type(moving)~='boolean' then return nil,'movement_unknown' end
  local minimum,maximum=info[prefix..'_min'],info[prefix..'_max']
  local function integer(n)
    return type(n)=='number' and n==math.floor(n) and n>=-2147483648 and n<=2147483647
  end
  local critical=info.critical_chance
  if not integer(minimum) or not integer(maximum) or not integer(critical) or critical<0 or critical>100 then
    return nil,'damage_unknown'
  end
  return {min=minimum,max=maximum,critical=critical/100,moving=moving,provenance='class'}
end

-- Multiplier on damage that gets through a resistance (0 when immune).
function value.through(resist)
  if resist >= 100 then return 0 end
  return 1 - resist / 100
end

-- Share of a monster's experience a character of `player_level` receives,
-- by the game's level-gap rule (out of 256 for gaps above 5).
local BELOW = { [6] = 207, [7] = 159, [8] = 110, [9] = 61 }  -- monster lower than the player
local ABOVE = { [6] = 225, [7] = 174, [8] = 92, [9] = 38 }   -- monster higher, player below 25

function value.penalty(player_level, monster_level)
  local gap = monster_level - player_level
  if math.abs(gap) <= 5 then return 1 end
  if gap > 0 and player_level >= 25 then return player_level / monster_level end
  local table_ = gap > 0 and ABOVE or BELOW
  return (table_[math.abs(gap)] or (gap > 0 and 5 or 13)) / 256
end

-- Monster life grows by half for every player past the first (/players N).
-- Monsters keep the life they spawned with, so this is exact only for those
-- spawned under the current setting.
function value.players_life()
  local players = game.players and game.players()
  local count = players and players.supported and players.configured or 1
  return 1 + (count - 1) / 2
end

-- What the game multiplies an elite's life by (MONUMOD_ApplyHpBonus,
-- 0x5A0DC0): the life it rolled as one of its kind, raised by MonUMod.txt's
-- percentage for a minion (rows 1 to 3 by difficulty), a champion (4 to 6)
-- or a unique (7 to 9). Without the table: four times for a unique, three
-- for a champion, and a minion as its kind, as it was reckoned before.
local elite_lives = {}
local function elite_life(unit)
  local kind = (unit.unique or unit.superunique) and 7 or unit.champion and 4 or unit.minion and 1 or nil
  if not kind then return 1 end
  if elite_lives[kind] == nil then
    local difficulty = game.difficulty_info and (game.difficulty_info() or {}).difficulty or 0
    local bonus = game.umod_constant and game.umod_constant(kind + difficulty)
    elite_lives[kind] = bonus and 1 + bonus / 100 or (kind == 7 and 4 or kind == 4 and 3 or 1)
    print(string.format('value: the life of a %s is %.1f times its kind\'s%s',
      kind == 7 and 'unique' or kind == 4 and 'champion' or 'minion', elite_lives[kind],
      bonus and '' or ' (assumed: the host has no MonUMod figures)'))
  end
  return elite_lives[kind]
end

-- Estimated full life of a unit snapshot (class average, elites scaled).
-- An act boss's row is the boss itself: its numbers are not scaled again.
function value.life(unit)
  local info = value.monster(unit.class_id)
  if not info then return 0 end
  local life = (info.min_life + info.max_life) / 2 * value.players_life()
  if info.boss then return life end
  return life * elite_life(unit)
end

-- Life a unit heals each second, by the game's rule (MONSTER_InitStats,
-- 0x573CB0, and the regeneration event at 0x5A6920): MonStats.txt's
-- DamageRegen in 4096ths of the life it rolled, every frame. A unique or a
-- champion itself heals nothing (its life bonus sets the figure to 0); a
-- minion heals as one of its kind, on the life it had before its bonus.
-- What is hurt and left alone is whole again: a zombie in about 80 seconds.
local FRAMES_S = 25
function value.regen(unit)
  local info = value.monster(unit.class_id)
  if not info or not info.regen or info.boss or unit.unique or unit.superunique or unit.champion then return 0 end
  return (info.min_life + info.max_life) / 2 * value.players_life() * info.regen / 4096 * FRAMES_S
end

local function kill_metrics(life, experience, through)
  if through <= 0 or life <= 0 then return experience, math.huge, 0 end
  local effective = life / through
  return experience, effective, experience / effective
end

-- Expected experience, effective life and experience per damage point for a
-- monster class (or a unit snapshot, which adds champion/unique scaling).
-- With `player_level`, experience includes the level-gap penalty.
function value.kill(subject, element, player_level)
  local class_id = type(subject) == 'table' and subject.class_id or subject
  local info = value.monster(class_id)
  if not info then return 0, math.huge, 0 end
  -- /players N raises experience by the same (N + 1) / 2 as life (facts of
  -- 2026-11-22: the tables at 0x6E1590 and 0x6E15B4); a unit's life below
  -- already carries it.
  local players = value.players_life()
  local life = (info.min_life + info.max_life) / 2 * players
  local experience = info.experience * players
  if type(subject) == 'table' then
    -- Elites carry several times the life and experience of their kind
    -- (approximate multipliers; measured area rates correct the estimate).
    life = value.life(subject)
    if info.boss then -- its row already carries the boss's own experience
    elseif subject.unique or subject.superunique then
      experience = experience * 5
    elseif subject.champion then
      experience = experience * 3
    end
  end
  if player_level then experience = experience * value.penalty(player_level, info.level) end
  local through = value.through(value.resist(subject, element or 'physical'))
  return kill_metrics(life, experience, through)
end

local RESIST_ELEMENTS = { 'physical', 'magic', 'fire', 'lightning', 'cold', 'poison' }
local ENCHANT_ELEMENTS = { [9] = 'fire', [17] = 'lightning', [18] = 'cold', [23] = 'poison',
  [25] = 'magic', [28] = 'physical' }
local ENCHANT_BONUSES = { [9] = 75, [17] = 75, [18] = 75, [23] = 75, [25] = 20, [28] = 50 }
local ELEMENTAL_RESISTS = { 'cold', 'fire', 'lightning' }

-- Class-base resistance plus visible owner modifiers; minions do not inherit
-- their owner's resistance bonuses (Game.exe 0x5A2120 dispatches apply=false).
function value.resist(target, element)
  local info = value.monster(type(target) == 'table' and target.class_id or target)
  if not info then return 0 end
  local base = info.resist
  if type(target) ~= 'table' or not (target.unique or target.superunique or target.champion)
      or not target.enchants or #target.enchants == 0 then return base[element] or 0 end
  local resists = {}
  for _, name in ipairs(RESIST_ELEMENTS) do resists[name] = base[name] or 0 end
  -- 0x5A1370 stops at two immunities, including between ID8's ordered additions.
  for _, enchant in ipairs(target.enchants) do
    if enchant == 36 then
      resists.physical = 80 -- Ghostly's separate handler, 0x5A1080, has no immunity cap.
    else
      local immunities = 0
      for _, name in ipairs(RESIST_ELEMENTS) do
        if resists[name] >= 100 then immunities = immunities + 1 end
      end
      if immunities < 2 then
        if enchant == 8 or enchant == 27 then
          local threshold, bonus = enchant == 8 and 100 or 75, enchant == 8 and 40 or 20
          for _, name in ipairs(ELEMENTAL_RESISTS) do
            if immunities < 2 and resists[name] < threshold then
              resists[name] = resists[name] + bonus
              if resists[name] >= 100 then immunities = immunities + 1 end
            end
          end
        elseif ENCHANT_ELEMENTS[enchant] then
          local name = ENCHANT_ELEMENTS[enchant]
          resists[name] = resists[name] + ENCHANT_BONUSES[enchant]
        end
      end
    end
  end
  return resists[element] or 0
end

-- Damage element of a skill (Skills.txt EType) as a resistance name.
local ELEMENTS = { [0] = 'physical', [1] = 'fire', [2] = 'lightning', [3] = 'magic', [4] = 'cold', [5] = 'poison' }
local skill_cache = {}

function value.skill_element(skill_id)
  local cached = skill_cache[skill_id]
  if not cached then
    local info = game.skill_info(skill_id)
    cached = ELEMENTS[info and info.element or 0] or 'physical'
    skill_cache[skill_id] = cached
  end
  return cached
end

-- Average damage of one cast of a learned skill against a target, after its
-- resistance. `skill` is a game.skills() entry.
function value.cast_damage(skill, target)
  local damage = game.skill_damage(skill.id, skill.level)
  if not damage then return 0 end
  local average = (damage.physical_min + damage.physical_max + damage.elemental_min + damage.elemental_max) / 2
  local resist = target and value.resist(target, value.skill_element(skill.id)) or 0
  return average * value.through(resist)
end

-- How dangerous a monster is comes from what it is and nothing else: its
-- blow, what the blow carries, and what an elite's modifiers add, all from
-- the game's own tables (the maintainer, 2026-11-15: "we should be able to
-- gauge how dangerous something is just by the damage they deal (IE base
-- damage + elite modifier + extra strong, extra fast, aura enchanted,
-- elemental enchanted, spectral hit, etc), there's no reason for a 'dynamic
-- threat system' since monsters don't get stronger once they've spawned").
-- Until then a class that took more from her than its table said was marked
-- up to four times as dangerous for the session: one lost fight with Blood
-- Raven marked her three times so, the walk up to her then scored below
-- standing still, and she stood off for eleven minutes.
--
-- (The last figure set by hand went the same day: the Tainted, the
-- Afflicted and their kin had been counted at three times their table,
-- which every session had "measured" among elite packs of them. What they
-- spit is in the tables after all: their second attack lets fly a missile
-- that carries the whole of that attack, and MonStats.txt adds lightning to
-- it every time, 6 to 8 for a Tainted or an Afflicted, where the attack
-- columns the bot had read hold nothing. See `blow` below.)

-- What only shoots, and so stands off: the rules for slipping past shooters
-- (game/act1) are for these. MonStats cannot tell them from what shoots and
-- also walks up and strikes: the Afflicted and an archer both read "no melee
-- attack, shoots" there (logged for every class met, 2026-11-14), so that
-- family is named (the maintainer: "Afflicted types also have both ranged
-- and melee attacks, and I'm not sure if it's throwing off our strategies
-- any". It was: passed by as shooters, they were in thirty-three of the
-- forty chickens of twelve runs from the Inner Cloister down). The fight's
-- own arithmetic makes no such difference: there every monster that shoots
-- may also come and strike (lib/neural_combat).
local STRIKES_TOO = { [10] = true, [11] = true, [12] = true, [13] = true, [14] = true }
local function is_shooter(class_id, info)
  return info ~= nil and info.ranged == true and not STRIKES_TOO[class_id]
end
function value.shooter_class(class_id)
  return is_shooter(class_id, class_id and value.monster(class_id))
end
function value.shooter(unit)
  return unit ~= nil and unit.ranged == true and not STRIKES_TOO[unit.class_id or -1]
end
-- The share of its damage a monster does to her wherever she stands: none
-- for what only strikes; half for what stands off and shoots (dodging
-- handles its missiles); a tenth for what shoots and also walks up and
-- strikes, which does its damage up close. Measured over the 37 chickens
-- among Tainted and Afflicted in twelve checkpoint runs (2026-11-14): she
-- lost 5% of her life a second with the nearest under 4.5 subtiles, 2.8%
-- from 4.5 to 6, 0.8% from 6 to 8 and 0.5% beyond, which is what a melee
-- monster's fall-off says with a tenth left over for what they spit from
-- afar. Charged the shooter's half wherever she stood, a pack of six cost as
-- much at seven subtiles as at three (lethality 0.46 where she stood and
-- 0.45 at the end of the step away, over 144 casts), so no step away was
-- worth taking: of her 166 choices in the five seconds before those
-- chickens 93 were casts and 48 a step away, with one on offer in 147. With
-- the tenth, five runs: 38 of 72 a step away, and 28% of that time within
-- 4.5 subtiles of them against 55%.
local FAR_SHOOTER, FAR_HYBRID = 0.5, 0.1
function value.far_share(unit)
  if not unit or not unit.ranged then return 0 end
  return value.shooter(unit) and FAR_SHOOTER or FAR_HYBRID
end

local area_classes, area_game = {}, nil

-- Average worth of an area's spawn list for a build element (and character level).
-- A kill costs at least one cast when known. Pure shooters earn nothing and
-- thin the area, since the campaign goes around them.
function value.area(level_id, element, player_level, cast, level_info)
  local info = (level_info or game.level_info)(level_id)
  if not info or #info.monsters == 0 then return nil end
  element = element or 'physical'
  local compact = game.monster_value
  if compact then
    -- Difficulty is fixed for the life of a game. Normally the module is
    -- unloaded with the game, but also drop compact rows in a retained host.
    local current = charon and charon.game_id and charon.game_id() or nil
    if current ~= area_game then area_classes, area_game = {}, current end
  end
  local total_xp, total_effective, counted = 0, 0, 0
  for _, class_id in ipairs(info.monsters) do
    local kind
    if compact then
      kind = area_classes[class_id]
      if kind == nil then
        kind = compact(class_id) or false
        area_classes[class_id] = kind
      end
    else
      kind = value.monster(class_id)
    end
    if kind and not is_shooter(class_id, kind) then
      local experience = kind.experience
      if player_level then experience = experience * value.penalty(player_level, kind.level) end
      local _, effective = kill_metrics((kind.min_life + kind.max_life) / 2, experience,
        value.through(kind.resist[element] or 0))
      if effective < math.huge then
        if cast and cast > 0 then effective = math.max(effective, cast) end
        total_xp, total_effective, counted = total_xp + experience, total_effective + effective, counted + 1
      end
    end
  end
  if counted == 0 then return nil end
  return {
    experience_per_damage = total_xp / total_effective,
    density = info.density * counted / #info.monsters,
    monster_level = info.monster_level,
    waypoint = info.waypoint,
    monsters = counted,
  }
end

-- And the other way. The tables say what a blow does when it lands, once a
-- second, from everything in reach; they do not say how often it lands, and
-- weak monsters miss, wander and wait their turn. What a class has landed
-- of what the tables promised, while she stood in its reach, scales it down
-- (never under LANDS_FLOOR, and back up toward 1 when it lands more). With
-- every Fallen counted at its full table she would not take a hit from
-- monsters that "don't hit that hard" (the maintainer, watching her kite
-- the Den for most of ten minutes): over six clears the tables promised
-- some 2,700 points of damage for the ground she stood on, and 315 landed.
--   LANDS_EVIDENCE  the promised damage, as a share of her full life, that
--                   must have been stood through before a class is re-rated
--   LANDS_FLOOR     the least a class is rated at. A fifth until 2026-11-15:
--                   in three full runs most classes measured were held
--                   there, and where she stood and fought she still lost
--                   only 0.43 to 0.6 of what the monsters in reach were
--                   charged with (a quarter where they were charged most).
local LANDS_FLOOR, LANDS_EVIDENCE = 0.1, 0.5
local stood = {}
function value.lands(class_id)
  return class_id and store and store.get('value.lands.' .. class_id) or 1
end

-- `promised`: what the tables (as now rated) said `class_id` would take
-- from her over a stretch she stood in its reach; `lost`: the life she lost
-- in it. Returns the new rating when the evidence is in and it has changed.
function value.observe(class_id, promised, lost, max_life)
  if not store or not class_id or promised <= 0 then return nil end
  local seen = stood[class_id] or { promised = 0, lost = 0 }
  stood[class_id] = seen
  seen.promised, seen.lost = seen.promised + promised, seen.lost + lost
  if seen.promised < LANDS_EVIDENCE * math.max(1, max_life) then return nil end
  local before = value.lands(class_id)
  local rated = math.max(LANDS_FLOOR, math.min(1, before * seen.lost / seen.promised))
  seen.promised, seen.lost = 0, 0
  if math.abs(rated - before) < 0.05 then return nil end
  store.set('value.lands.' .. class_id, rated)
  return rated
end

-- The share of its pace a chilled monster's animations keep. A chill puts
-- MonStats.txt's coldeffect on its velocity, its attack rate and its other
-- animations alike (DAMAGE_ApplyCold, 0x57AF80): -50 for most of this act,
-- so it walks and swings at half speed; 0 is a monster no chill slows. The
-- game holds an attack's pace at 15% at the least (UpdateAnimSpeed, 0x623F50).
local CHILL_UNKNOWN = -50 -- what the game itself takes for a unit with no row
function value.chill(class_id)
  local info = class_id and value.monster(class_id)
  local effect = info and info.cold_effect or CHILL_UNKNOWN
  if effect >= 0 then return 1 end
  return math.max(0.15, 1 + effect / 100)
end

-- Blows a second from a monster that stands in reach and does nothing but
-- swing: one attack animation (AnimData.d2: its frames at its speed) and
-- then the wait until it next thinks (MonStats.txt's aidel; the game sets
-- that timer as the monster goes back to standing, 0x5A73E0). The most it
-- can do: what an AI does between swings besides is not in it. Until
-- 2026-11-15 every monster was taken to land a blow a second (the
-- maintainer: "we might be rating things more dangerous than they were";
-- "we need to be more accurate").
--   mode  the animation the blow is: 4 the first attack, 5 the second, 7
--         a cast, 8 to 11 the skills
--   rate  the share of its pace the animation plays at (a chill), 1 unless given
local UNTIMED = 1 -- a second a blow, for a host or a class with no animation to read
function value.cadence(info, mode, rate)
  rate = math.max(0.15, rate or 1)
  local swing
  for _, entry in ipairs(info and info.swings or {}) do
    if entry.mode == mode then swing = entry end
  end
  if not swing or (swing.speed or 0) <= 0 then return UNTIMED * rate end
  return FRAMES_S / (swing.frames * 256 / swing.speed / rate + (info.ai_delay or 0))
end

-- How much faster an Extra Fast elite (6) moves than its kind: the modifier
-- adds to its velocity 2048 over the class's Velocity less 128, in percent,
-- held between 10 and 100 (ExtraFast, 0x5A1910): for everything in this act
-- that walks at 16 or under, twice its pace. 1 for what does not have it.
local EXTRA_FAST = 6
function value.quickened(unit)
  if not (unit and unit.enchants) then return 1 end
  local fast = false
  for _, id in ipairs(unit.enchants) do fast = fast or id == EXTRA_FAST end
  if not fast then return 1 end
  local info = value.monster(unit.class_id)
  local velocity = info and info.speed or 0
  if velocity <= 0 then return 1 end
  return 1 + math.max(10, math.min(100, math.floor(2048 / velocity) - 128)) / 100
end

-- What the auras an elite may carry do to the blows of whatever stands in
-- them, by the state the client shows on each monster (States.txt: 33 might,
-- 49 fanaticism). Which aura it is and at what level are the game's:
-- AuraEnchanted (0x5A1650) picks from the table at 0x73BF68 by the elite's
-- name and sets the skill at its level over the row's divisor, 6 for Might
-- and 8 for Fanaticism, and at least 1. What a level of the skill does is
-- taken from the skill as players know it, not read from Skills.txt: Might
-- 40% more damage and 10 a level; Fanaticism 50% and 17 a level, and
-- swings 14% faster. The level is taken from the monster that shows the
-- state, which for a minion is three under its elite's.
--   Returns the factor on its blow and the factor on its pace.
local AURAS = {
  { state = 33, divisor = 6, damage = 40, damage_level = 10, pace = 0 },
  { state = 49, divisor = 8, damage = 50, damage_level = 17, pace = 14 },
}
function value.auras(unit, level)
  if not (unit and unit.id and game.state) then return 1, 1 end
  local damage, pace = 1, 1
  for _, aura in ipairs(AURAS) do
    if game.state('monster', unit.id, aura.state) then
      local skill = math.max(1, math.floor((level or 1) / aura.divisor))
      damage = damage * (1 + (aura.damage + aura.damage_level * (skill - 1)) / 100)
      pace = pace * (1 + aura.pace / 100)
    end
  end
  return damage, pace
end

-- What a class's blows take from her mana: MonStats.txt's elemental
-- additions of the mana-drain kind (`additions` in game.monster_info, type
-- 7), each by its chance. Ghosts and their kin, and whatever else the
-- tables say (the maintainer, 2026-11-15: "they drain her mana"; "maybe we
-- should give extra threat from those to encourage her to move away from
-- ghost types and other mana drainers (finger mages, wraith types)"). The
-- amounts are taken to be points of mana, as the damage columns are points
-- of life: not yet measured against what a blow takes.
local MANA_DRAIN = 7
function value.mana_blow(class_id)
  local info = class_id and value.monster(class_id)
  local total = 0
  for _, add in ipairs(info and info.additions or {}) do
    if add.type == MANA_DRAIN then
      total = total + ((add.min or 0) + (add.max or 0)) / 2 * math.min(100, add.chance or 0) / 100
    end
  end
  return total
end
-- And what an elite with Mana Burn (25) takes with each blow: the modifier
-- gives it mana-drain damage between MonUMod rows 28 and 31, as percentages
-- of MonLvl's damage figure at its level (ManaBurn, 0x5A1F90: rows 16 and
-- 19 for what is not a unique; the unique's are used for both here). The
-- maintainer, 2026-11-15: "add mana burn to the list of dangerous mods".
local MANA_BURN = 25
local burns = {}
function value.mana_burn(unit)
  if not (unit and unit.enchants and game.umod_constant) then return 0 end
  local burning = false
  for _, id in ipairs(unit.enchants) do burning = burning or id == MANA_BURN end
  if not burning then return 0 end
  local info = value.monster(unit.class_id)
  local level = (info and (info.own_level or info.level) or 1) + ((unit.unique or unit.superunique or unit.minion) and 3 or unit.champion and 2 or 0)
  local key = unit.class_id .. ':' .. level
  if burns[key] == nil then
    local own = game.monster_info(unit.class_id, level)
    burns[key] = ((game.umod_constant(28) or 0) + (game.umod_constant(31) or 0)) / 2 * (own and own.level_damage or 0) / 100
    print(string.format('value: %s (class %d, level %d) burns %.1f mana a blow', tostring(unit.name), unit.class_id, level, burns[key]))
  end
  return burns[key]
end

-- What a monster in reach costs her a second, in life: its blows, and what
-- they drain from her pool, a share of the pool counted as MANA_WORTH of the
-- same share of her life ("that makes the 'mana per cast' way higher than I
-- think we're predicting since she's taking mana damage fighting them if
-- they hit her"). This is what she steps away from and what a spot costs;
-- the rules that leave the game go by her life alone (value.dps).
--   MANA_WORTH  1: emptied of mana she cannot fight, as emptied of life she
--               cannot stand. A figure of the bot's, nothing measured.
local MANA_WORTH = 1
function value.harm(unit, me, chilled)
  local dps = value.dps(unit, chilled)
  local drain = value.mana_blow(unit.class_id) + value.mana_burn(unit)
  if drain <= 0 or not me or (me.max_mana or 0) <= 0 then return dps end
  local info = value.monster(unit.class_id)
  drain = drain * value.cadence(info, 4, chilled and value.chill(unit.class_id) or 1)
    * value.lands(unit.class_id) * value.hits(unit.class_id)
  return dps + drain / me.max_mana * (me.max_life or 0) * MANA_WORTH
end

-- What she takes for striking a Lightning Enchanted elite (17): "each time
-- you hit them, they spit out charged bolts, so the faster we hit, the
-- faster they return damage, it's unlike the other mods" (the maintainer,
-- 2026-11-15; "lightning enchanted monsters should never be engaged up
-- close, and the math is similar to charged bolt... it's exponentially
-- damaging the closer you get"). The game's code: hurt, it lets eight
-- bolts go, two each in four directions, on Charged Bolt's own paths
-- (0x5A29A0; missile 195 at half its level, and no sooner than ten frames
-- after the last time). Each is Missiles.txt's damage for that missile.
--   Returns what one such burst is, all eight bolts, or 0.
--   LIGHTNING_BURST  the least time between two, in seconds (ten frames)
local LIGHTNING, LIGHTNING_MISSILE = 17, 195
value.LIGHTNING_BURST = 10 / FRAMES_S
local bursts = {}
function value.retaliation(unit)
  if not (unit and unit.enchants and game.missile_info) then return 0 end
  local charged = false
  for _, id in ipairs(unit.enchants) do charged = charged or id == LIGHTNING end
  if not charged then return 0 end
  local info = value.monster(unit.class_id)
  local level = (info and (info.own_level or info.level) or 1) + ((unit.unique or unit.superunique or unit.minion) and 3 or unit.champion and 2 or 0)
  local skill = math.max(1, math.floor(level / 2))
  if bursts[skill] == nil then
    local missile = game.missile_info(LIGHTNING_MISSILE, skill)
    local bolt = missile and ((missile.min or 0) + (missile.max or 0)) / 2 + ((missile.element_min or 0) + (missile.element_max or 0)) / 2 or 0
    bursts[skill] = bolt * 8
    print(string.format('value: a Lightning Enchanted elite of level %d answers a hit with eight bolts of %.1f', level, bolt))
  end
  return bursts[skill]
end
-- How many of the eight reach her `d` subtiles off. Not measured: reckoned
-- from her own volleys, which travel the same paths (0x5C9290) and were
-- measured (lib/neural_combat, LANDING): beside it most of them start on
-- top of her; from farther it is the two sent her way, by the share of a
-- volley that lands on one target from there.
function value.bolts_back(d)
  if d <= 1.6 then return 6 end
  if d <= 4 then return 2 * 0.47 end
  if d <= 6 then return 2 * 0.35 end
  if d <= 8 then return 2 * 0.25 end
  return 2 * 0.15
end
-- Life a second she takes for striking it from `d` subtiles, a strike every
-- `period` seconds (a cast, by default).
function value.answer(unit, d, period)
  local burst = value.retaliation(unit)
  if burst <= 0 then return 0 end
  return burst / 8 * value.bolts_back(d) / math.max(period or 0.55, value.LIGHTNING_BURST)
end

-- The attack-rating test and the shield block are two independent gates.
-- Hits (0x5AE04C) consults Missiles.txt ToHit. ApplyMissileHitDamage
-- (0x5AD7F9) only enables the block roll for nonzero physical damage.
-- These are conditional on reaching the player. They say nothing about
-- stepping out of a lane, a wall, or a different unit intercepting it.
local HITS_MS = 2000 -- reuse the legacy class estimate between equipment changes
local hits = {}
local missile_rolls = {}
local function missile_roll(class_id, level, mode)
  if not game.attack_chance or (mode ~= 4 and mode ~= 5 and mode ~= 7 and mode ~= 8) then return end
  local frame = charon.frame and charon.frame()
  local saved = missile_rolls[class_id]
  if frame and saved and saved.frame == frame and saved.level == level and saved.mode == mode then
    return saved.chance
  end
  local chance = game.attack_chance(class_id, mode, 'ar_missile', level)
  if frame then missile_rolls[class_id] = { frame = frame, level = level, mode = mode, chance = chance } end
  return chance
end

function value.hits(class_id, missile, mode, physical, level)
  if not class_id then return 1 end
  local rolls = not missile or missile.checks_to_hit ~= false
  local blockable = physical ~= false
  if not rolls and not blockable then return 1 end
  if missile and missile.checks_to_hit ~= nil then
    -- The block percentage uses the player's current movement. Ignore the
    -- returned AR percentage altogether if this shot skips that roll.
    local chance = missile_roll(class_id, level, mode)
    if chance then
      return (rolls and chance.to_hit / 100 or 1) * (blockable and 1 - chance.block / 100 or 1)
    end
  end
  if not game.hit_chance then return 1 end
  local t = charon.now()
  local known = hits[class_id]
  if not known or t < known.at or t - known.at >= HITS_MS then
    local chance, block = game.hit_chance(class_id)
    if chance and not known then
      print(string.format('value: class %d attack rating roll %d%%, block %d%%', class_id, chance, block or 0))
    end
    known = { at = t, hit = (chance or 100) / 100, unblocked = 1 - (block or 0) / 100 }
    hits[class_id] = known
  end
  return (rolls and known.hit or 1) * (blockable and known.unblocked or 1)
end

-- What a blow carries besides its physical damage: MonStats.txt's elemental
-- additions for that attack (game.monster_info's `additions`), each by its
-- chance. Fire, lightning, magic, cold and burning are damage; the drains,
-- stun and freeze are not, and poison (an amount over time) is left out.
-- Attack modes as the game numbers them: 4 the first attack, 5 the second.
local DAMAGE_KINDS = { [1] = true, [2] = true, [3] = true, [4] = true, [11] = true }
local function carried(info, mode)
  local total = 0
  for _, add in ipairs(info.additions or {}) do
    if add.mode == mode and DAMAGE_KINDS[add.type] then
      total = total + ((add.min or 0) + (add.max or 0)) / 2 * math.min(100, add.chance or 0) / 100
    end
  end
  return total
end
-- The physical damage of one of its animations, by the game's numbering:
-- 4 the first attack, 5 the second, 7 (cast) and 8 (the first skill) the
-- skill's columns.
local function struck(info, mode)
  if mode == 4 then return ((info.attack_min or 0) + (info.attack_max or 0)) / 2 end
  if mode == 5 then return ((info.attack2_min or 0) + (info.attack2_max or 0)) / 2 end
  if mode == 7 or mode == 8 then return ((info.skill_min or 0) + (info.skill_max or 0)) / 2 end
  return 0
end
-- Missiles.txt's row for a missile (game.missile_info), kept; nil when the
-- host cannot say.
local missile_cache = {}
function value.missile(id)
  local known = missile_cache[id]
  if known == nil then
    known = game.missile_info and game.missile_info(id) or false
    missile_cache[id] = known
  end
  return known or nil
end
-- What a missile of hers does when it lands, as the game works it out
-- (EvaluateMissileFormula, 0x64B860): the missile's own damage and its
-- element's, and the share of its owner's blow it carries (SrcDamage in
-- 128ths), what that blow carries included. nil for a missile whose damage
-- is a skill's: that is not worked out here.
local function flown(info, entry)
  local missile = value.missile(entry.id)
  if not missile or missile.of_skill then return nil end
  local own = ((missile.min or 0) + (missile.max or 0)) / 2
  if DAMAGE_KINDS[missile.element or 0] then own = own + ((missile.element_min or 0) + (missile.element_max or 0)) / 2 end
  return own + (missile.source_damage or 0) / 128 * (struck(info, entry.mode) + carried(info, entry.mode))
end
-- Her blow: the strongest of what her two attacks strike and what any of
-- her animations lets fly. (An archer's arrow, a spitter's spit: until
-- 2026-11-15 these were the attack columns alone, which for the Tainted and
-- their kin was a third of what they did.)
-- (Also returns the missile's row when the blow is one let fly, and the
-- animation the blow is, for how long it takes.)
local function blow(info, observed)
  if not (info and info.attack_max) then return 0 end
  local first, second = struck(info, 4) + carried(info, 4), struck(info, 5) + carried(info, 5)
  local best, flies, mode = math.max(first, second), nil, second > first and 5 or 4
  if observed then best = 0 end
  for _, entry in ipairs(info.missiles or {}) do
    local hit = (not observed or observed == entry.id) and flown(info, entry)
    if hit and hit >= best and hit > 0 then best, flies, mode = hit, value.missile(entry.id), entry.mode end
  end
  return best, flies, mode
end

-- An elite's blow by the game's own rules for its kind and for the modifiers
-- the client shows under its name (D2Game's Umod code in Game.exe), or nil
-- when the host cannot say:
--   level    a unique, a superunique or one of its minions is three levels
--            above its kind (0x5A0E40), a champion two (0x5A0E80 takes one
--            back), and MonLvl scales the blow by that level
--   raised   a champion's blow by MonUMod row 11's percentage, an Extra
--            Strong one's (5) by row 14's or 15's, whichever is more
--            (0x5A17E0), each scaled by DifficultyLevels' figure
--   added    Spectral Hit (27) adds between row 28's and row 31's percentage
--            of MonLvl's damage figure at its level, in an element chosen
--            at random (0x5A3040, 0x5A21D0). Lightning Enchanted (17) adds
--            lightning between the same two rows (0x5A1B00; rows 16 and 19
--            for what is not a unique); Fire and Cold Enchanted (9, 18) are
--            reckoned alike, their handlers being of the same build
--   Cursed   (7) casts Amplify Damage with its blows: reckoned as twice the
--            physical part, from what the curse does, not from the binary
-- Reckoned as the table's blow times two, Corpsefire (a zombie three levels
-- up with Spectral Hit) came out at a fifth of what he did: a seventh of a
-- level-3 life with each blow (the maintainer: "we're not estimating
-- incoming damage properly for risk assessment").
local ELITE_ADDED = { 27, 9, 17, 18 }
local elite_rows, elite_blows = {}, {}
local function elite_blow(unit, info, observed)
  if not (game.umod_constant and unit.enchants and info) then return nil end
  local up = (unit.unique or unit.superunique or unit.minion) and 3 or unit.champion and 2 or 0
  if up == 0 then return nil end
  local key = unit.class_id .. ':' .. up .. ':' .. table.concat(unit.enchants, ',') .. (unit.champion and 'c' or '')
  if observed then key = key .. '/shot/' .. observed end
  local last = elite_blows[key]
  if last then return last.hit, last.info, last.missile, last.mode end
  if last == false then return nil end
  local level = (info.own_level or info.level or 1) + up
  local row_key = unit.class_id .. ':' .. level
  if elite_rows[row_key] == nil then elite_rows[row_key] = game.monster_info(unit.class_id, level) or false end
  local own = elite_rows[row_key]
  local hit, flies, mode = blow(own or nil, observed)
  if hit <= 0 then
    elite_blows[key] = false
    return nil
  end
  local function constant(row) return game.umod_constant(row) or 0 end
  local scale = ((game.difficulty_info and game.difficulty_info() or {}).elite_damage_scale or 100) / 100
  local has = {}
  for _, id in ipairs(unit.enchants) do has[id] = true end
  local percent = (unit.champion and constant(11) * scale or 0)
    + (has[5] and math.max(constant(14), constant(15)) * scale or 0)
  local physical = hit * (1 + percent / 100) * (has[7] and 2 or 1)
  -- Multiple Shots (29): with every missile it lets fly go two more, aimed a
  -- subtile to each side of her (0x5A3610), unless the missile's row says no.
  -- All three are taken to land on her where she stands: not measured.
  local shots = not observed and has[29] and flies and flies.multishot ~= false and 3 or 1
  physical = physical * shots
  local added = 0
  for _, id in ipairs(ELITE_ADDED) do
    if has[id] then added = added + (constant(28) + constant(31)) / 2 * (own.level_damage or 0) / 100 end
  end
  elite_blows[key] = { hit = physical + added, info = own, missile = flies, mode = mode }
  print(string.format('value: %s (class %d, level %d, modifiers %s) blows for %.1f: %.1f of its kind at that level, %+.0f%%%s%s, and %.1f added',
    tostring(unit.name), unit.class_id, level, table.concat(unit.enchants, ','), physical + added, hit, percent,
    has[7] and ', doubled by its curse' or '', shots > 1 and ', three shots at a time' or '', added))
  return physical + added, own, flies, mode
end

function value.elite_blow(unit, info)
  local hit = elite_blow(unit, info)
  return hit
end

-- (`chilled`: as under a chill. A boss is left at a blow a second: what an
-- act boss does to her is mostly not its swing.)
local ELITE_DAMAGE, CHAMPION_DAMAGE = 2, 1.5
-- For a shot already in flight, require its own missile row. Never give
-- it the cadence of the shooter's strongest attack or count a volley twice.
local function attack_damage(unit, info, observed)
  local hit, missile, mode = blow(info, observed)
  local elite, own, elevated_missile, elevated_mode = elite_blow(unit, info, observed)
  if elite then hit, info, missile, mode = elite, own, elevated_missile, elevated_mode end
  if observed and not missile then return end
  if hit <= 0 then hit = 1 + 0.75 * (info and info.level or 1) end
  if not elite then
    if unit.unique or unit.superunique then hit = hit * ELITE_DAMAGE
    elseif unit.champion then hit = hit * CHAMPION_DAMAGE end
  end
  local physical
  if missile and not missile.formula and missile.checks_to_hit ~= nil then
    physical = (missile.max or 0) > 0 or ((missile.source_damage or 0) > 0 and struck(info, mode) > 0)
  end
  return hit, missile, mode, physical
end

local function attack_level(unit, info)
  return (info and (info.own_level or info.level) or 1)
    + ((unit.unique or unit.superunique or unit.minion) and 3 or unit.champion and 2 or 0)
end

local function attack_rate(unit, chilled)
  local info = value.monster(unit.class_id)
  if info and info.boss then
    local hit = blow(info)
    return hit > 0 and hit or 1 + 0.75 * (info.level or 1)
  end
  local hit, missile, mode, physical = attack_damage(unit, info)
  local level = attack_level(unit, info)
  local raised, quickened = value.auras(unit, level)
  local pace = value.cadence(info, mode or 4, (chilled and value.chill(unit.class_id) or 1) * quickened) * raised
  return hit * pace, missile, mode, physical, level
end

function value.table_dps(unit, chilled)
  local rate = attack_rate(unit, chilled)
  return rate
end

function value.dps(unit, chilled)
  local rate, missile, mode, physical, level = attack_rate(unit, chilled)
  return rate * value.lands(unit.class_id) * value.hits(unit.class_id, missile, mode, physical, level)
end

function value.incoming(unit, id)
  if not id or not unit.class_id then return value.dps(unit) end
  local info = value.monster(unit.class_id)
  local hit, missile, mode, physical = attack_damage(unit, info, id)
  if hit then
    local level = attack_level(unit, info)
    local raised = value.auras(unit, level)
    return hit * raised * value.hits(unit.class_id, missile, mode, physical, level)
  end
  -- An unidentified skill or formula has no calibrated impact magnitude.
  -- Retain the owner estimate, using the observed projectile's ToHit flag.
  local shot = value.missile(id)
  if not shot or shot.checks_to_hit == nil then return value.dps(unit) end
  return value.table_dps(unit) * value.lands(unit.class_id) * value.hits(unit.class_id, shot)
end

-- Names of monsters that bring others back; killing them first saves time.
-- (Blood Raven raises the dead of her graveyard for as long as she lives:
-- she comes first like a shaman. The name of what she raises is assumed.)
local RESURRECTORS = { ['Fallen Shaman'] = 'Fallen', ['Carver Shaman'] = 'Carver', ['Devilkin Shaman'] = 'Devilkin', ['Dark Shaman'] = 'Dark One',
  ['Blood Raven'] = 'Hungry Dead' }

function value.is_resurrector(unit)
  return unit and RESURRECTORS[unit.name] ~= nil
end

function value.is_resurrectable(unit)
  if not unit or unit.unique or unit.champion or unit.superunique or unit.boss or unit.minion then return false end
  for _, name in pairs(RESURRECTORS) do
    if unit.name == name then return true end
  end
  return false
end

-- Target priority for a unit snapshot: value per damage, resurrectors first,
-- discounted by distance so the bot does not cross the map for a good target.
function value.priority(unit, me, element)
  local _, effective, per_damage = value.kill(unit, element, me.level)
  if effective == math.huge then return -1 end -- immune: only fight it if it blocks us
  local remaining = effective * (unit.life_percent or 100) / 100
  local score = per_damage * 10 + 1 / (1 + remaining / 20)
  if value.is_resurrector(unit) then score = score + 50 end
  -- The game's own ranking of the class as a target (MonStats.txt threat:
  -- ten for most of Act 1, twelve for a Fallen Shaman) scales the rest.
  local info = unit.class_id and value.monster(unit.class_id)
  local threat = info and info.threat or 0
  if threat > 0 then score = score * math.max(0.5, math.min(2, threat / 10)) end
  local d = math.sqrt((unit.x - me.x) ^ 2 + (unit.y - me.y) ^ 2)
  return score / (1 + d / 8)
end

return value
