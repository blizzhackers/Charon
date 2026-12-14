-- Elite resistance estimates follow the client's ordered modifier snapshot.
local previous_game, previous_value = game, package.loaded['lib.value']
package.loaded['lib.value'] = nil
local rows, next_class = {}, 0
game = {
  monster_info = function(id) return rows[id] end,
  skill_info = function() return { element = 2 } end,
  skill_damage = function()
    return { physical_min = 0, physical_max = 0, elemental_min = 10, elemental_max = 10 }
  end,
}
local value = require('lib.value')
local function monster(resists, enchants, flags)
  next_class = next_class + 1
  local base = { physical = 0, magic = 0, fire = 0, lightning = 0, cold = 0, poison = 0 }
  for element, amount in pairs(resists or {}) do base[element] = amount end
  rows[next_class] = { resist = base, min_life = 100, max_life = 100, experience = 100, level = 10 }
  local unit = { class_id = next_class, enchants = enchants or {} }
  for flag, enabled in pairs(flags or { unique = true }) do unit[flag] = enabled end
  return unit, base
end

for _, flag in ipairs({ 'unique', 'superunique', 'champion' }) do
  local unit, base = monster({ lightning = 70 }, { 17 }, { [flag] = true })
  assert(value.resist(unit, 'lightning') == 145, flag .. ' lightning enchant grants immunity')
  assert(value.resist(unit.class_id, 'lightning') == 70 and base.lightning == 70,
    'an elite estimate must not alter the cached class resistance')
end
local minion = monster({ lightning = 70 }, { 8, 17 }, { minion = true })
assert(value.resist(minion, 'lightning') == 70, 'transferred minion enchants do not grant owner resistance')
assert(value.resist({ class_id = minion.class_id }, 'lightning') == 70, 'ordinary snapshots retain base resistance')
assert(value.resist({ class_id = -1 }, 'lightning') == 0, 'unknown monster retains the zero fallback')

for _, bonus in ipairs({ {9, 'fire', 75}, {17, 'lightning', 75}, {18, 'cold', 75},
    {23, 'poison', 75}, {25, 'magic', 20}, {28, 'physical', 50} }) do
  local unit = monster({ [bonus[2]] = 10 }, { bonus[1] })
  assert(value.resist(unit, bonus[2]) == 10 + bonus[3], 'wrong single-element modifier bonus')
end
local capped = monster({ physical = 100, magic = 100, lightning = 70 }, { 17, 28 })
assert(value.resist(capped, 'lightning') == 70 and value.resist(capped, 'physical') == 100,
  'two existing immunities stop all MagicResist bonuses')
local priority = monster({ cold = 60, fire = 60, lightning = 70 }, { 8 })
assert(value.resist(priority, 'cold') == 100 and value.resist(priority, 'fire') == 100
    and value.resist(priority, 'lightning') == 70, 'magic resistance stops between elements in cold/fire/light order')
local already_immune = monster({ cold = 120 }, { 8 })
assert(value.resist(already_immune, 'cold') == 120 and value.resist(already_immune, 'fire') == 40
    and value.resist(already_immune, 'lightning') == 40, 'magic resistance leaves existing elemental immunity alone')
local first = monster({ cold = 60, lightning = 70 }, { 17, 8 })
local second = monster({ cold = 60, lightning = 70 }, { 8, 17 })
assert(value.resist(first, 'lightning') == 145 and value.resist(first, 'fire') == 0
    and value.resist(second, 'lightning') == 110, 'snapshot enchant order controls immunity limits')
local spectral = monster({ cold = 74, fire = 75, lightning = 90 }, { 27 })
assert(value.resist(spectral, 'cold') == 94 and value.resist(spectral, 'fire') == 75
    and value.resist(spectral, 'lightning') == 90, 'spectral hit boosts only resistances below 75')
local ghostly = monster({ physical = 120, magic = 100 }, { 36 }, { champion = true })
assert(value.resist(ghostly, 'physical') == 80, 'ghostly sets physical resistance independently of immunity cap')
local ordinary_champion = monster({ lightning = 70 }, { 16 }, { champion = true })
assert(value.resist(ordinary_champion, 'lightning') == 70, 'ordinary champion grants no elemental resistance')

local immune = monster({ lightning = 70 }, { 17 })
assert(value.cast_damage({ id = 38, level = 8 }, immune) == 0, 'cast ranking uses actual elite resistance')
local experience, effective, score = value.kill(immune, 'lightning')
assert(experience == 500 and effective == math.huge and score == 0, 'unit kill estimates honor elite immunity')
local _, class_effective = value.kill(immune.class_id, 'lightning')
assert(math.abs(class_effective - 100 / 0.3) < 0.0001, 'class kill estimates retain base resistance')
game.level_info = function() return { monsters = { immune.class_id }, density = 100, monster_level = 10 } end
assert(value.area(1, 'lightning').monsters == 1, 'area scoring remains class based')
do -- kinds that shoot are no part of what an area pays, and it counts as that much thinner
  local walker, shooter = monster({}, {}, {}), monster({}, {}, {})
  rows[shooter.class_id].ranged = true
  rows[shooter.class_id].experience = 900
  local kept_info = game.level_info
  game.level_info = function() return { monsters = { walker.class_id, shooter.class_id }, density = 100, monster_level = 5 } end
  local area = value.area(1, 'lightning')
  assert(area.monsters == 1 and area.experience_per_damage == 1 and area.density == 50,
    'only the kind she fights is counted, and half the area is its')
  game.level_info = function() return { monsters = { shooter.class_id }, density = 100, monster_level = 5 } end
  assert(value.area(1, 'lightning') == nil, 'an area of shooters alone pays nothing')
  game.level_info = kept_info
end
do -- one cast is the least a kill costs: overkill is not paid for
  local weak = monster({}, {}, {})
  rows[weak.class_id].min_life, rows[weak.class_id].max_life, rows[weak.class_id].experience = 4, 4, 20
  local kept_info = game.level_info
  game.level_info = function() return { monsters = { weak.class_id }, density = 100, monster_level = 1 } end
  assert(value.area(1, 'lightning').experience_per_damage == 5, 'by damage alone a weak monster looks rich')
  assert(value.area(1, 'lightning', nil, 20).experience_per_damage == 1, 'a volley of twenty into four life pays for twenty')
  assert(value.area(1, 'lightning', nil, 2).experience_per_damage == 5, 'a cast smaller than its life changes nothing')
  game.level_info = kept_info
end

do
  -- An act boss's row is the boss: neither its life nor its blows are scaled as an elite's.
  local boss = monster({}, {}, { unique = true })
  rows[boss.class_id].boss, rows[boss.class_id].attack_min, rows[boss.class_id].attack_max = true, 10, 14
  rows[boss.class_id].attack2_min, rows[boss.class_id].attack2_max = 0, 0
  assert(value.life(boss) == 100 and value.dps(boss) == 12, 'a boss keeps its own life and damage')
  local elite = monster({}, {}, { unique = true })
  rows[elite.class_id].attack_min, rows[elite.class_id].attack_max = 10, 14
  rows[elite.class_id].attack2_min, rows[elite.class_id].attack2_max = 0, 0
  assert(value.life(elite) == 400 and value.dps(elite) == 24, 'another unique is scaled from its class')
end
do
  -- Where a build may walk in it may also level (it once entered the Barracks and left to farm lower).
  local previous_leveling, previous_store = package.loaded['lib.leveling'], store
  package.loaded['lib.leveling'] = nil
  store = { get = function() return nil end, set = function() end }
  local levels = { [28] = 9, [5] = 5 }
  local grunt = monster({}, {}, {})
  game.level_info = function(id)
    return levels[id] and { monsters = { grunt.class_id }, density = 100, monster_level = levels[id], name = 'area' .. id }
  end
  game.level_name = function(id) return 'area' .. id end
  local old_map = map
  map = { exits = function() return {} end }
  local leveling = require('lib.leveling')
  local old_hops = leveling.hops_from
  leveling.hops_from = function() return { [28] = 0, [5] = 4 } end
  local me = { area = 28, level = 6, class = 'sorceress', difficulty = 0 }
  local measurement = leveling.context(me, {}, nil, 1)
  assert(leveling.choose(me, { element = 'lightning', enter_gap = 3 }, { candidates = { 28, 5 }, context = measurement }) == 28,
    'an area the build may enter is one it may level in')
  assert(leveling.choose(me, { element = 'lightning', enter_gap = 1 }, { candidates = { 28, 5 }, context = measurement }) == 5,
    'a narrower gap keeps to areas near its level')
  do -- a stay that gained nothing measures that area, not the worth of every other
    local kept = {}
    store = { get = function(key) return kept[key] end, set = function(key, value) kept[key] = value end }
    leveling.hops_from = function() return { [28] = 0, [5] = 0 } end
    leveling.record(28, 0, 90, 6, measurement)
    local area, _, ranking, score = leveling.choose(me, { element = 'lightning', enter_gap = 3 }, { candidates = { 28, 5 }, context = measurement })
    assert(area == 5 and score > 0, 'the area where nothing was gained is passed over for one that is still an estimate, got '
      .. tostring(area) .. ' (' .. tostring(ranking) .. ')')
    assert(leveling.calibration({ element = 'lightning' }, 6, nil, measurement) == nil, 'and the estimates are not scaled by nothing')
    leveling.record(5, 600, 120, 6, measurement)
    assert(leveling.calibration({ element = 'lightning' }, 6, nil, measurement) > 0, 'what was gained somewhere is what sets the scale')
  end
  leveling.hops_from, map, store = old_hops, old_map, previous_store
  package.loaded['lib.leveling'] = previous_leveling
end
do -- The last few kills should pay for their actual approach, not a whole clearing.
  local leveling = require('lib.leveling')
  local saved = { prior = leveling.prior, measured_rate = leveling.measured_rate, hops_from = leveling.hops_from }
  local rates = { [4] = 300, [22] = 600 }
  leveling.prior = function(area)
    if area == 4 or area == 22 then return area == 4 and 2 or 4, { monster_level = 6 } end
  end
  leveling.measured_rate = function(area) return rates[area] end
  leveling.hops_from = function(area) return { [area] = 0 } end
  local me, build = { area = 4, level = 6 }, {}
  local options = { candidates = { 4, 22 }, hops = { [4] = 0, [22] = 3 }, context = {},
    time_quotes = { [4] = { seconds = 0 }, [22] = { seconds = 120 } } }
  assert(leveling.choose(me, build, options) == 22, 'the longstanding score favors the distant high-rate farm')
  options.xp_horizon = { needed = 60, fraction = 0.01 }
  local area, _, _, _, timing = leveling.choose(me, build, options)
  assert(area == 4 and timing.best == 4 and timing.rows[22].stay == 6, '60 XP takes six seconds at 600 XP per minute')
  rates[22] = nil
  area, _, _, _, timing = leveling.choose(me, build, options)
  assert(area == 4 and timing.rows[22].kind == 'calibrated' and timing.rows[22].stay == 6)
  rates[4] = nil
  leveling.prior = function(level)
    return level == 4 and 2 or 4, {monster_level = 6}
  end
  leveling.hops_from = function(level) return {[level] = 0, [23] = 1} end
  options.candidates[#options.candidates + 1], options.hops[23] = 23, 4
  area, _, _, _, timing = leveling.choose(me, build, options)
  assert(area == 4 and timing.rows[22].kind == 'estimated' and timing.rows[22].stay == 180 * 0.01,
    'without XP per minute, scale a single stop by the remaining level fraction')
  for name, original in pairs(saved) do leveling[name] = original end
end
do -- what a monster is expected to take from her uses the game's own chance that its blow lands
  local kept_now = charon and charon.now
  charon = charon or {}
  local t = 1000
  charon.now = function() return t end
  local unit = { class_id = 9001 }
  local table_rate = value.table_dps(unit)
  assert(table_rate > 0 and value.dps(unit) == table_rate, 'without the figure from the game a blow is taken to land')
  game.hit_chance = function(class_id) assert(class_id == 9001); return 40, 25 end
  t = t + 3000
  assert(math.abs(value.dps(unit) - table_rate * 0.4 * 0.75) < 1e-9, 'four blows in ten land, and a quarter of those are blocked')
  game.hit_chance = function() return 95, 0 end
  assert(math.abs(value.dps(unit) - table_rate * 0.4 * 0.75) < 1e-9, 'the figure is kept a moment')
  t = t + 3000
  assert(math.abs(value.dps(unit) - table_rate * 0.95) < 1e-9, 'and asked again: her defence changes with her gear')
  -- A Bone Mage fire bolt and a physical arrow use different rolls. Keep
  -- the raw class data independent of which attack has been selected.
  local kept_missile, kept_chance = game.missile_info, game.attack_chance
  local calls = 0
  game.hit_chance = function() calls = calls + 1; return 5, 20 end
  game.missile_info = function(id)
    return { min = 0, max = 0, source_damage = 128, checks_to_hit = ({ [9701] = false, [9702] = true })[id] }
  end
  for id = 9701, 9704 do
    rows[id] = { name = 'Shooter', attack_min = 0, attack_max = 0, attack2_min = 0,
      attack2_max = id == 9704 and 20 or 0, missiles = { { mode = 4, id = id == 9704 and 9701 or id } },
      additions = { { mode = 4, type = 1, chance = 100, min = 4, max = 8 } } }
    local shooter = { class_id = id }
    local hit = value.hits(id)
    local rate = value.table_dps(shooter)
    assert(rate == (id == 9704 and 10 or 6))
    local expected = ({ 1, 0.05, 0.04, 0.04 })[id - 9700]
    assert(math.abs(value.dps(shooter) - rate * expected) < 1e-9,
      'ToHit governs the defence roll and physical damage governs the block roll')
    assert(hit == value.hits(id) and math.abs(hit - 0.04) < 1e-9 and calls == id - 9700,
      'the same cached rolls still price a melee attack')
  end
  rows[9705] = { name = 'Hybrid', attack_min = 4, attack_max = 6, attack2_min = 0, attack2_max = 0,
    missiles = { { mode = 4, id = 9702 }, { mode = 5, id = 9701 } },
    additions = { { mode = 5, type = 1, chance = 100, min = 4, max = 8 } },
    swings = { { mode = 4, speed = 256, frames = 50 }, { mode = 5, speed = 256, frames = 25 } } }
  local hybrid = { class_id = 9705 }
  local rolls = 0
  game.attack_chance = function(id, mode, kind)
    assert(id == hybrid.class_id and mode == 4 and kind == 'ar_missile')
    rolls = rolls + 1
    return { to_hit = 60, block = 25 }
  end
  assert(value.dps(hybrid) == 6, 'the stronger attack is a purely elemental missile')
  assert(math.abs(value.incoming(hybrid, 9702) - 2.25) < 1e-9 and rolls == 1,
    'one physical arrow uses its own damage and attack roll, independent of attack speed')
  assert(value.incoming(hybrid, 9701) == 6 and rolls == 1, 'the other projectile bypasses both rolls')
  rows[9706] = { name = 'Physical', attack_min = 4, attack_max = 6, missiles = { { mode = 4, id = 9701 } } }
  game.attack_chance = nil
  assert(value.incoming({ class_id = 9706 }, 9701) == 4, 'physical missiles can be blocked without rolling to hit')
  game.missile_info, game.attack_chance = kept_missile, kept_chance
  game.hit_chance = nil
  charon.now = kept_now
end
do -- an elite's blow comes from the game's rules for its kind and its modifiers
  local kept = { info = game.monster_info, umod = game.umod_constant, difficulty = game.difficulty_info, print = print }
  print = function() end
  local asked
  game.monster_info = function(id, level)
    asked = level or asked
    local scale = level and level / 1 or 1
    return { class_id = id, name = 'Zombie', level = level or 1, own_level = 1, min_life = 10, max_life = 10, experience = 10,
      attack_min = 2 * scale, attack_max = 4 * scale, attack2_min = 0, attack2_max = 0, level_damage = 10 * scale,
      resist = {} }
  end
  local constants = { [11] = 100, [14] = 150, [15] = 200, [28] = 50, [31] = 100 }
  game.umod_constant = function(row) return constants[row] end
  game.difficulty_info = function() return { elite_damage_scale = 100 } end
  local plain = value.table_dps({ class_id = 9101 })
  assert(plain == 3, 'a common monster blows for its table')
  assert(value.table_dps({ class_id = 9101, unique = true, enchants = {} }) == 12 and asked == 4,
    'a unique is three levels above its kind, and its blow is that level\'s')
  assert(value.table_dps({ class_id = 9101, minion = true, enchants = {} }) == 12, 'and so are its minions')
  assert(value.table_dps({ class_id = 9101, champion = true, enchants = {} }) == 9 * 2,
    'a champion is two levels up and blows for its bonus on top')
  assert(value.table_dps({ class_id = 9101, superunique = true, enchants = { 27 } }) == 12 + 0.75 * 40,
    'Spectral Hit adds its share of the level\'s damage figure')
  assert(value.table_dps({ class_id = 9101, unique = true, enchants = { 5 } }) == 12 * 3,
    'Extra Strong raises the blow by the larger of its two figures')
  assert(value.table_dps({ class_id = 9101, unique = true, enchants = { 5, 7, 9 } }) == 12 * 3 * 2 + 30,
    'a curse doubles the physical part and an enchantment adds to it')
  do -- Multiple Shots: three of what it lets fly at a time; nothing for one that strikes
    assert(value.table_dps({ class_id = 9101, unique = true, enchants = { 29 } }) == 12,
      'Multiple Shots does nothing for a monster whose blow is struck')
    local kept_info, kept_missile = game.monster_info, game.missile_info
    game.missile_info = function(id) return { min = 0, max = 0, element = 0, element_min = 0, element_max = 0,
      source_damage = 128, multishot = id ~= 16 } end -- (16: one whose row forbids it)
    game.monster_info = function(id, level)
      local scale = level or 1
      return { class_id = id, name = 'Archer', level = level or 1, own_level = 1, attack_min = 2 * scale, attack_max = 4 * scale,
        level_damage = 10 * scale, resist = {}, missiles = { { mode = 4, id = id == 9103 and 16 or 15 } } }
    end
    assert(value.table_dps({ class_id = 9102, unique = true, enchants = { 29 } }) == 12 * 3,
      'an archer with it lets three arrows fly at a time, each for her blow')
    assert(value.table_dps({ class_id = 9102, unique = true, enchants = {} }) == 12, 'and one without, one')
    assert(value.table_dps({ class_id = 9103, unique = true, enchants = { 29 } }) == 12,
      'a missile whose row forbids it is not multiplied')
    game.monster_info, game.missile_info = kept_info, kept_missile
  end
  game.umod_constant = nil
  assert(value.table_dps({ class_id = 9101, unique = true, enchants = { 27 } }) == plain * 2,
    'without the figures from the game an elite is taken to hit twice as hard, as before')
  game.monster_info, game.umod_constant, game.difficulty_info, print = kept.info, kept.umod, kept.difficulty, kept.print
end
do -- what a class's blows take from her mana counts as harm, read from the game's tables
  local kept = { info = game.monster_info, print = print }
  print = function() end
  game.monster_info = function(id)
    if id == 9201 then -- a ghost: its blow drains 4 to 8 mana every time, and chills now and then
      return { name = 'Ghost', level = 7, attack_min = 4, attack_max = 6, melee = true,
        additions = { { mode = 4, type = 7, chance = 100, min = 4, max = 8 }, { mode = 4, type = 4, chance = 30, min = 1, max = 2 } } }
    elseif id == 9202 then -- half the time
      return { name = 'Wraith', level = 9, attack_min = 4, attack_max = 6, melee = true,
        additions = { { mode = 4, type = 7, chance = 50, min = 4, max = 8 } } }
    end
    return { name = 'Zombie', level = 7, attack_min = 4, attack_max = 6, melee = true }
  end
  assert(value.mana_blow(9201) == 6 and value.mana_blow(9202) == 3 and value.mana_blow(9203) == 0,
    'a blow drains the average of the mana-drain addition, by its chance; other additions are not mana')
  local me = { max_life = 100, max_mana = 50 }
  local plain = value.dps({ class_id = 9203 })
  assert(value.harm({ class_id = 9203 }, me) == plain, 'what drains nothing costs her its blows and no more')
  local ghost = value.harm({ class_id = 9201 }, me)
  assert(math.abs(ghost - value.dps({ class_id = 9201 }) - 6 / 50 * 100) < 1e-9,
    'a share of her pool drained counts as the same share of her life, on top of the blow')
  assert(value.harm({ class_id = 9201 }, { max_life = 100, max_mana = 0 }) == value.dps({ class_id = 9201 }),
    'and for what has no mana to lose it is the blow alone')
  -- What a blow carries in damage is part of the blow: fire, lightning, magic, cold, burning, by their chance.
  assert(value.table_dps({ class_id = 9203 }) == 5, 'a plain blow is its average')
  assert(math.abs(value.table_dps({ class_id = 9201 }) - (5 + 1.5 * 0.3)) < 1e-9,
    'cold on three blows in ten is three tenths of it; the mana it drains is no damage to her life')
  game.monster_info = function()
    return { name = 'Spitter', level = 9, attack_min = 4, attack_max = 6, attack2_min = 0, attack2_max = 0, melee = true,
      additions = { { mode = 5, type = 2, chance = 100, min = 6, max = 8 }, { mode = 4, type = 5, chance = 100, min = 9, max = 9 } } }
  end
  assert(value.table_dps({ class_id = 9204 }) == 7,
    'what goes with the second attack is counted with that attack, the stronger of the two being her blow; poison is left out')
  -- What an animation lets fly is priced as the game prices it: the missile's
  -- own damage and the share of its owner's blow it carries.
  local kept_missile = game.missile_info
  game.missile_info = function(id)
    if id == 15 then return { min = 0, max = 0, element = 0, element_min = 0, element_max = 0, source_damage = 128 } end      -- an arrow
    if id == 3 then return { min = 0, max = 0, element = 2, element_min = 0, element_max = 0, source_damage = 128 } end       -- a spit
    if id == 136 then return { min = 1, max = 3, element = 1, element_min = 5, element_max = 11, source_damage = 0 } end     -- a fire arrow
    if id == 7 then return { min = 1, max = 2, element = 0, element_min = 0, element_max = 0, source_damage = 64 } end        -- half her blow
    if id == 99 then return { min = 50, max = 50, element = 0, element_min = 0, element_max = 0, source_damage = 0, of_skill = true } end
  end
  local function class(id, info)
    game.monster_info = function() return info end
    return value.table_dps({ class_id = id })
  end
  assert(class(9301, { name = 'Archer', level = 7, attack_min = 3, attack_max = 4, missiles = { { mode = 4, id = 15 } } }) == 3.5,
    'an arrow is the whole of the blow it is shot with')
  assert(class(9302, { name = 'Spitter', level = 9, attack_min = 5, attack_max = 8, attack2_min = 0, attack2_max = 0,
      additions = { { mode = 5, type = 2, chance = 100, min = 6, max = 8 } }, missiles = { { mode = 5, id = 3 } } }) == 7,
    'a spit carries what its attack carries: nothing struck, and the lightning the table adds to it')
  assert(class(9303, { name = 'Raven', level = 9, attack_min = 4, attack_max = 6,
      missiles = { { mode = 4, id = 15 }, { mode = 14, id = 136 } } }) == 10,
    'a missile with damage of its own and none of her blow is that damage: the stronger of what she lets fly is her blow')
  assert(class(9304, { name = 'Quill', level = 3, attack_min = 0, attack_max = 0, attack2_min = 2, attack2_max = 4,
      missiles = { { mode = 5, id = 7 } } }) == 3,
    'its own damage and the share of the blow: a point and a half and half of three; as much as the blow struck')
  assert(class(9305, { name = 'Caster', level = 9, attack_min = 2, attack_max = 4, missiles = { { mode = 8, id = 99 } } }) == 3,
    'a missile whose damage is a skill\'s is not worked out from these columns')
  game.missile_info = kept_missile
  game.monster_info, print = kept.info, kept.print
end
do -- how often a monster swings, what a chill and an aura do to it, and the modifiers that answer back
  local kept = { info = game.monster_info, print = print, state = game.state, umod = game.umod_constant, missile = game.missile_info }
  print = function() end
  local zombie = { name = 'Zombie', level = 5, own_level = 5, attack_min = 4, attack_max = 6, melee = true, cold_effect = -50,
    level_damage = 20, ai_delay = 14, swings = { { mode = 4, frames = 16, speed = 256, hit = 8 }, { mode = 5, frames = 20, speed = 128, hit = 9 } } }
  game.monster_info = function(id)
    if id == 9402 then return { name = 'Golem', level = 5, attack_min = 4, attack_max = 6, cold_effect = 0, ai_delay = 14, swings = zombie.swings } end
    if id == 9403 then return { name = 'Untimed', level = 5, attack_min = 4, attack_max = 6, cold_effect = -50 } end
    return zombie
  end
  -- One swing is its animation and then the wait for its next thought.
  assert(math.abs(value.cadence(zombie, 4) - 25 / (16 + 14)) < 1e-9, 'sixteen frames of animation and fourteen idle: 0.83 blows a second')
  assert(math.abs(value.cadence(zombie, 5) - 25 / (40 + 14)) < 1e-9, 'an animation played at half a frame a frame takes twice its frames')
  assert(math.abs(value.cadence(zombie, 4, 0.5) - 25 / (32 + 14)) < 1e-9, 'chilled, the animation takes twice as long; the wait is the same')
  assert(value.cadence(zombie, 9) == 1 and value.cadence(nil, 4) == 1, 'with no animation to read a blow is taken to land once a second')
  assert(math.abs(value.table_dps({ class_id = 9401 }) - 5 * 25 / 30) < 1e-9, 'what it does a second is its blow by that')
  assert(value.chill(9401) == 0.5 and value.chill(9402) == 1, 'a chill slows a monster by its own cold effect, and some not at all')
  assert(math.abs(value.table_dps({ class_id = 9401 }, true) - 5 * 25 / 46) < 1e-9, 'chilled, by the slower swing')
  assert(value.table_dps({ class_id = 9402 }, true) == value.table_dps({ class_id = 9402 }), 'what no chill slows hits as before')
  assert(value.table_dps({ class_id = 9403 }, true) == 2.5, 'with no animation to read, a chilled monster does half')
  -- Auras, by the state each monster shows.
  local states = {}
  game.state = function(_, id, state) return states[id] == state end
  states[7], states[8] = 33, 49
  local plain = value.table_dps({ class_id = 9401, id = 6 })
  assert(math.abs(value.table_dps({ class_id = 9401, id = 7 }) - plain * 1.4) < 1e-9, 'under Might a blow is 40% more')
  assert(math.abs(value.table_dps({ class_id = 9401, id = 8 }) - 5 * 1.5 * 25 / (16 / 1.14 + 14)) < 1e-9,
    'under Fanaticism it is half as much again and swung faster')
  -- Mana Burn: an elite's blows take mana, by the game's own figures.
  game.umod_constant = function(row) return ({ [28] = 50, [31] = 100 })[row] end
  local burner = { class_id = 9401, id = 6, name = 'Burner', unique = true, enchants = { 25 } }
  assert(value.mana_burn(burner) == 0.75 * 20 and value.mana_burn({ class_id = 9401, unique = true, enchants = { 5 } }) == 0,
    'Mana Burn takes between its two shares of the level\'s damage figure with each blow')
  local me = { max_life = 100, max_mana = 50 }
  assert(value.harm(burner, me) > value.dps(burner) + 15 / 50 * 100 * 0.5, 'and that counts against her like any drain')
  -- Extra Fast: by the game's own figure, twice the pace for what walks slowly.
  assert(value.quickened({ class_id = 9401, enchants = { 5 } }) == 1 and value.quickened({ class_id = 9401 }) == 1,
    'what is not Extra Fast moves as its kind does')
  zombie.speed = 7
  assert(value.quickened({ class_id = 9401, enchants = { 6 } }) == 2, 'a walk of 7 is doubled: the bonus is held at 100%')
  zombie.speed = 14
  assert(math.abs(value.quickened({ class_id = 9401, enchants = { 6 } }) - 1.18) < 1e-9, 'a walk of 14 gains 18%')
  zombie.speed = 20
  assert(math.abs(value.quickened({ class_id = 9401, enchants = { 6 } }) - 1.10) < 1e-9, 'and never less than 10%')
  zombie.speed = nil
  -- Lightning Enchanted: eight bolts back for a hit, more of them the nearer she stands.
  game.missile_info = function(id, level)
    assert(id == 195 and level == 4, 'the bolts are missile 195 at half the elite\'s level')
    return { min = 0, max = 0, element = 2, element_min = 3, element_max = 5 }
  end
  local charged = { class_id = 9401, id = 6, name = 'Charged', unique = true, enchants = { 17 } }
  assert(value.retaliation(charged) == 8 * 4 and value.retaliation(burner) == 0, 'eight bolts of the missile\'s damage, from one that has the modifier')
  assert(value.bolts_back(1) > 4 * value.bolts_back(3) and value.bolts_back(3) > value.bolts_back(7),
    'beside it most of them start on top of her; from farther few arrive')
  assert(math.abs(value.answer(charged, 1.4) - 4 * 6 / 0.55) < 1e-9, 'struck from beside it at her casting pace, six bolts a cast')
  assert(math.abs(value.answer(charged, 1.4, 0.1) - 4 * 6 / 0.4) < 1e-9, 'never more often than every ten frames')
  assert(value.answer(burner, 1.4) == 0, 'nothing from what does not answer')
  game.monster_info, print, game.state, game.umod_constant, game.missile_info = kept.info, kept.print, kept.state, kept.umod, kept.missile
end
do -- Class damage support requires explicit native dispatch facts, not absent lists.
  local info={mode_chart=0,attack_missile=-1,attack2_missile=-32768,
    attack_has_additions=false,attack2_has_additions=false,attack_moves=false,attack2_moves=true,
    attack_min=3,attack_max=7,attack2_min=4,attack2_max=8,critical_chance=5}
  local first=assert(value.physical_attack(info,4))
  local second=assert(value.physical_attack(info,5))
  assert(first.min==3 and first.max==7 and first.critical==0.05 and not first.moving and first.provenance=='class')
  assert(second.min==4 and second.max==8 and second.moving,'moving damage support does not imply stationary timing')
  local function rejected(field, replacement, why)
    local old=info[field]
    info[field]=replacement
    local result,reason=value.physical_attack(info,4)
    info[field]=old
    assert(result==nil and reason==why,field..' must reject '..tostring(replacement))
  end
  for _,missile in ipairs({0,1,-math.huge,-32769,-0.5,0/0}) do rejected('attack_missile',missile,'missile') end
  rejected('attack_missile',nil,'missile')
  rejected('mode_chart',1,'mode_chart')
  rejected('attack_has_additions',true,'additions')
  rejected('attack_has_additions',nil,'additions')
  rejected('attack_moves',nil,'movement_unknown')
  rejected('attack_min',math.huge,'damage_unknown')
  rejected('attack_max',0/0,'damage_unknown')
  rejected('critical_chance',101,'damage_unknown')
  rejected('critical_chance',-1,'damage_unknown')
  rejected('critical_chance',nil,'damage_unknown')
  assert(value.physical_attack(info,3)==nil and value.physical_attack(nil,4)==nil)
end

game, package.loaded['lib.value'] = previous_game, previous_value
print('monster resistance regressions passed')
