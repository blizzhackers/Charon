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
return function(P)
setfenv(1, P)
UPKEEP = {}

-- C6 (act1 5855): observe/quarantine handoffs before death or other early returns.
function UPKEEP.supplies(me)
  if stock.upkeep then stock.upkeep(me) end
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
  loot:grab(me)
end
end
