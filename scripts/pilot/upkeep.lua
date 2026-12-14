-- Upkeep beside control, in the incumbent's order (ADAPTER.md section 1.1: C6, C7,
-- C25, C26, C38): the durable potion requests, the levelling measurements, combat's
-- own upkeep (points, potions, the belt), stamina, and the pickup within reach.
--
-- Ported from game/act1.lua (lines 5831-5840, 5855-5856, 5965-5966, 6204) as it stood on
-- 2026-11-23, without change of behaviour. Runs with the pilot's state table as its
-- environment (pilot/state.lua).
--
-- lib/supplies is stepped up to three times a tick (here in C6, inside combat:upkeep,
-- and inside its drink): each durable request is stepped once a frame all the same,
-- by its own frame guard (supplies.lua `polled_frame`). An order that polls supplies
-- differently must keep that guard. Teardown: the requests are the store's and survive
-- a reload; lib/supplies purges them on a new game id.
local andariel = require 'lib.andariel'
local action = require 'lib.action'
local world = require 'lib.world'

local function combat_supply(item)
  local code = item.code
  return code == 'tsc' or code == 'yps' or code == 'vps' or world.potion_kind(code) ~= nil
end

return function(P)
setfenv(1, P)
UPKEEP = {}

-- C6 (act1 5855): observe/quarantine handoffs before death or other early returns.
function UPKEEP.supplies(me)
  if stock.upkeep then stock.upkeep(me) end
  if build.boss_delivery then
    combat.boss_delivery=combat.boss_delivery or require('pilot.bossdelivery').new(combat)
    combat.boss_delivery:observe(me,bot)
  end
end

-- C7 (act1 5831-5840, bot.observe_leveling): what levelling measures where she farms.
function UPKEEP.leveling(me)
  local active = bot:is('farm') and me.area == bot.data.farm_area and me.alive == true and not me.in_town
  local context
  if active then
    local policy = combat.neural
    local power = policy and policy.cast_power and policy.cast_power(combat:known_skills()) or 0
    context = leveling.context(me,build,power,game.players().configured)
  end
  leveling.observe(me,active,context)
end

-- C25-C26 (act1 5965-5966). combat:upkeep reads the campaign flags of the last tick:
-- ADAPTER.flags writes this tick's after it.
function UPKEEP.vitals(me)
  combat:upkeep(me)
  stamina.upkeep(me)
end

-- C38 (act1 6204)
function UPKEEP.loot(me)
  local accept
  -- Keep needed supplies in reach while an engaged fight has a funded town visit.
  if build.boss_loot_priority and not me.in_town and me.alive and me.area == andariel.AREA
    and bot:is('andariel') and bot.data.boss_engaged and bot.data.boss_id
    and stock.gold(me) >= restock_gold() then
    local boss = game.unit('monster', bot.data.boss_id)
    if boss and boss.class_id == andariel.CLASS and boss.area == me.area and andariel.can_engage(me, boss) then
      accept = combat_supply
    end
  end
  loot:grab(me, bot.travel_deadline, accept)
end

local shrine_request, shrine_scan = nil, 0
local shrine_attempts = {}
function UPKEEP.shrine(me)
  if not build.use_nearby_shrines or not act.use_shrine then return end
  if shrine_request then
    if shrine_request:tick() == 'pending' then return end
    shrine_request = nil
  end
  if combat.transit_held or me.in_town or (me.mode ~= 1 and me.mode ~= 2 and me.mode ~= 3) or now() < shrine_scan
    or not (bot:is('travel') or bot:is('farm') or bot:is('opening_clear') or bot:is('clear'))
    or bot.travel_deadline and charon.wall() >= bot.travel_deadline then return end
  shrine_scan = now() + 200
  if #combat:hostiles(me, 8) > 0 or #(combat.missile_lanes or {}) > 0 or not combat:ground_clear(me) then return end
  local life = me.max_life - me.life >= math.min(30, me.max_life * .25)
  local mana = me.max_mana - me.mana >= math.min(30, me.max_mana * .4)
  local xp_active = game.state('player', me.id, 137)
  local want = { [1] = life or mana, [2] = life, [3] = mana,
    [14] = not xp_active and me.stamina < me.max_stamina * .6 and not game.state('player', me.id, 136),
    [15] = not xp_active and not flag('progress') }
  local x, y = math.floor(me.x), math.floor(me.y)
  local object = world.nearest(game.units('object'), me, function(unit)
    local tried = shrine_attempts[unit.id]
    return unit.area == me.area and unit.mode == 0 and unit.x and want[unit.shrine_code]
      and not (tried and (tried.sent or tried.x == x and tried.y == y))
      and world.distance(me, unit) <= 4
  end)
  if not object or bot.travel_deadline and charon.wall() >= bot.travel_deadline then return end
  local function check()
    local seen = game.unit('object', object.id)
    return seen and seen.area == object.area and seen.class_id == object.class_id and seen.shrine_code == object.shrine_code
      and (seen.mode == 1 or seen.mode == 2)
  end
  local request = action.new{
    name = 'use shrine ' .. object.shrine_code, send = function() return act.use_shrine(object, object.shrine_code) end,
    done = check,
  }
  local status = request:tick()
  shrine_attempts[object.id] = { x = x, y = y, sent = status == 'pending' }
  if status == 'pending' then shrine_request = request; return true end
end
end
