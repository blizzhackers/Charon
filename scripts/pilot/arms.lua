-- The pilot's own arms: trials that only the pilot plays, named in the run's build string beside
-- lib/builds variants and laid over the pilot's own copy of the build. lib/builds knows nothing
-- of them, and game/act1.lua never sees one (to the old script an arm's name is an unknown
-- variant, an error, as any unknown variant is).
--
--   local arms = require('pilot.arms')
--   build, active = arms.resolve(builds, class, store.get('act1.build')) -- in pilot/adapter.lua
--
-- `resolve` splits the variant string ('level12+tower1011+facehold'), takes out the names below,
-- hands the rest to builds.for_class unchanged (an unknown name still raises there), and lays
-- each arm's fields over a copy of what it returns. With no arm named it returns exactly what
-- builds.for_class returns, the same table: the pilot is the incumbent.
--
-- Arms either set a build option or swap a module in game/pilot.lua.
local arms = {}

arms.FIELDS = {
  castclock = { cast_clock = true },
  staffsteps = { whole_staff_swings = true },
  reachloot = { reach_loot = true }, -- Check the native gate for already-wanted drops beyond routine grab range.
  volleyyield = { volley_yield = true },
  groundbolt = { ground_bolt = true },
  cellbolt = { ground_bolt = true, cell_bolt = true },
  interceptbolt = { ground_bolt = true, intercept_bolt = true },
  fieldlead = { lead_field = true },
  healvolley = { healing_volley = true },
  flowcombat = { flow_combat = true },
  recoverycast = { recovery_cast = true },
  lanefire = { close_missile_exposure = true },
  yieldtrace = { yield_trace = true },
  healingrace = { flow_combat = 'delivery' },
  retreatowner = { retreat_owner = true },
  retreatcell = { settle_retreat_cell = true },
  potionkite = { potion_kite = true },
  kiterestock = { potion_kite = true, post_kite_reset = true },
  -- The Tower at levels 10 and 11 (pilot/circuit.lua, pilot/circuit_driver.lua).
  tower1011 = { tower_levels = { 10, 11 } },
  andyfinish = { andy_finish = true },
  bossroute = { boss_route = true },
  reservegate = { reserve_progress_gate = true },
  headstart = { headstart_route = true },
  shortreturn = { clear_boss_return = true },
  returnrisk = { price_boss_return = true },
  bosslanding = { boss_landing_progress = true, boss_unsafe_return = true },
  bossreuse = { boss_landing_progress = true },
  returnprogress = { credit_landing_kills = true },
  roadprogress = { credit_route_kills = true },
  retryroute = { avoid_repeat_returns = true },
  bossretreat = { hold_boss_retreat = true },
  bossdodge = { hold_boss_approach_escape = true },
  routedodge = { hold_forward_escape = true },
  transitowner = { hold_transit_escape = true },
  recoveryclock = { recovery_clock = true },
  lurehold = { hold_boss_lure = true },
  gatepull = { pull_across_gate = true },
  gatewait = { wait_across_gate = true },
  duel = { time_boss_attacks = true },
  impactstep = { price_cast_exposure = true },
  reentrymove = { prefer_boss_reentry_move = true },
  bosscontactreturn = { prefer_boss_contact_reentry = true },
  bossspacing = { prefer_boss_spacing = true },
  pursuitwait = { wait_boss_pursuit = true },
  earlyfire = { early_fire_bolt = true },
  clearfire = { clear_fire_bolt = true },
  bossloot = { boss_loot_priority = true },
  bossmarch = { boss_sprint = true },
  routefight = { fight_toward_exit = true },
  passby = { pass_pursuers = true },
  rushline = { keep_moving = true },
  passage = { run_around = true },
  -- Crossing a shooter's full 36-subtile field at 14/s costs about one 18 s town trip extra.
  toll = { avoid_cost = 8 },
  -- A seven-subtile contact costs the two casts needed to clear an ordinary blocker.
  bodies = { body_cost = 3 },
  bossapproach = { approach_boss_through_route = true },
  guardroom = { guard_boss_room = true },
  bosswindow = { local_boss_company = true },
  guardcast = { guard_boss_cast = true },
  companyleash = { bound_boss_company_pursuit = true },
  bosspath = { boss_path_watch = true },
  scrollreserve = { boss_scroll_reserve = true },
  bosssupplies = { balance_boss_supplies = true },
  routebalance = { balance_boss_supplies = true, balance_route_supplies = true },
  returnstock = { stage_unsafe_progress_return = true },
  waypointshop = { boss_waypoint_shop = true },
  waypointproof = { prove_waypoint_approach = true },
  jailpass = { opportunistic_jail = true },
  catpass = { defer_catacombs_waypoint = true },
  catcommit = { retain_funded_catacombs_route = true },
  routeadapt = { defer_catacombs_waypoint = true, value_catacombs_detour = true,
    prefer_boss_spacing = true, space_with_deferred_route = true, travel_stamina_after_gate = true },
  waycost = { price_catacombs_walk = true },
  wayrecover = { remember_interrupted_detour = true },
  firstpass = { direct_first_pass = true },
  marshpass = { opportunistic_marsh = true },
  marshp1 = { solo_monastery_route = true },
  repairvalue = { repair_economy = true },
  firststaff = { buy_first_staff_rank = true },
  leancarry = { lean_carry = true },
  stockorder = { keep_purchase_order = true },
  staminastock = { travel_stamina = true, lean_carry = true },
  mana1 = { stats = { 3, 3, 3, 3, 1 } },
  denadvance = { funded_den_advance = true },
  denadmit = { retain_den_entry_players = true },
  openingfund = { opening_funding = true },
  denlight = { den_spawn_players = 3 },
  denrefill = { den_spawn_players = 3, moor_refill = true },
  -- Earn the early levels in the one area we have to clear. Lighter
  -- encounters save casts and recovery trips on the road afterwards.
  denrush = { den_spawn_players = 7, moor_refill = true, solo_after_den = true },
  plainsxp = { field_players = 2 },
  roadstock = { route_stamina = 5 }, -- carry through the long outdoor crossings
  roadorder = { order_by_exposure = true }, -- compare harm removed per second on the monastery route
  salvage = { fund_detours = true },
  fundden = { fund_den = true },
  plainsfund = { fund_at_waypoint = true },
  supplyreturn = { check_boss_departure = true },
  sellspares = { sell_spare_jewelry = true },
  fundreturn = { fund_return = true }, -- charge lost mana capacity against the extra doses bought
  readfinds = { identify_on_demand = true },
  denrecall = { remember_den = true },
  returnpoint = { progress_by_waypoint = true },
  moorfund = { opening_moor_cap = 3 },
  solorun = { hireling = false },
  bossdelivery = { boss_delivery = true },
  -- The step beside the target finished before the volley (pilot/facehold.lua).
  facehold = { close_hold = true },
  -- The step beside the target taken first, where the incumbent would cast from range
  -- (pilot/closefirst.lua): below the side cell's `heavy` exposure knee, or below `grave` alone.
  closefirst = { close_step = 'first' },
  closeall = { close_step = 'all' },
  -- Eight players for a sortie that leaves town on a funds floor (pilot/p8floor.lua).
  p8floor = { rich_players = { count = 8, gold = 1000 } },
  passage3 = { passage_player_cap = 3 },
  setbackpx = { adjust_fixed_players = true },
  transitstock = { refill_during_farm_transit = true },
  routeheal = { heal_during_boss_route = true },
  portalreflex = { urgent_portal_while_busy = true },
  xphorizon = { xp_horizon = true },
  shrines = { use_nearby_shrines = true },
}
-- Arms that would direct the same combat or campaign decision.
arms.EXCLUSIVE = { close_hold = 'choose', close_step = 'choose', flow_combat = 'choose',
  tower_levels = 'route', boss_route = 'route' }

local function copy(value)
  if type(value) ~= 'table' then return value end
  local out = {}
  for k, v in pairs(value) do out[k] = copy(v) end
  return out
end

-- The build for the run and the list of arms in it (in the order named).
function arms.resolve(builds, class, variant)
  local active, rest = {}, {}
  if variant and variant ~= '' then
    for name in variant:gmatch('[^+]+') do
      if arms.FIELDS[name] then active[#active + 1] = name else rest[#rest + 1] = name end
    end
  end
  if #active == 0 then return builds.for_class(class, variant), active end
  local base = builds.for_class(class, #rest > 0 and table.concat(rest, '+') or nil)
  local build = {}
  for field, value in pairs(base) do build[field] = value end
  build.variant = variant
  local owner = {}
  for _, name in ipairs(active) do
    for field, value in pairs(arms.FIELDS[name]) do
      local seat = arms.EXCLUSIVE[field] or field
      if owner[seat] then error('pilot arms ' .. owner[seat] .. ' and ' .. name .. ' cannot be played together', 2) end
      owner[seat] = name
      build[field] = copy(value)
    end
  end
  if build.recovery_cast and not build.flow_combat then error('pilot arm recoverycast requires flowcombat or healingrace', 2) end
  if build.boss_route and not build.andy_finish then error('pilot arm bossroute requires andyfinish', 2) end
  if build.boss_landing_progress and not build.clear_boss_return then error('bosslanding and bossreuse require shortreturn', 2) end
  if build.price_boss_return and not build.clear_boss_return then error('returnrisk requires shortreturn', 2) end
  if build.hold_boss_retreat and not build.andy_finish then error('pilot arm bossretreat requires andyfinish', 2) end
  if build.hold_boss_approach_escape and not build.andy_finish then error('pilot arm bossdodge requires andyfinish', 2) end
  if build.hold_forward_escape and not build.boss_route then error('pilot arm routedodge requires bossroute', 2) end
  if build.hold_boss_lure and not build.andy_finish then error('pilot arm lurehold requires andyfinish', 2) end
  if build.pull_across_gate and not build.hold_boss_lure then error('gatepull requires lurehold', 2) end
  if build.wait_across_gate and not build.pull_across_gate then error('gatewait requires gatepull', 2) end
  if build.field_players and not build.solo_after_den then error('plainsxp requires denrush', 2) end
  if build.time_boss_attacks and not build.andy_finish then error('duel requires andyfinish', 2) end
  if build.price_cast_exposure and not build.andy_finish then error('impactstep requires andyfinish', 2) end
  if build.credit_landing_kills and not build.andy_finish then error('returnprogress requires andyfinish', 2) end
  if build.prefer_boss_reentry_move and not build.andy_finish then error('pilot arm reentrymove requires andyfinish', 2) end
  if build.prefer_boss_contact_reentry and not build.andy_finish then error('pilot arm bosscontactreturn requires andyfinish', 2) end
  if build.prefer_boss_spacing and not build.andy_finish then error('pilot arm bossspacing requires andyfinish', 2) end
  if build.wait_boss_pursuit and not build.andy_finish then error('pilot arm pursuitwait requires andyfinish', 2) end
  if build.early_fire_bolt and not build.andy_finish then error('pilot arm earlyfire requires andyfinish', 2) end
  if build.clear_fire_bolt and not build.andy_finish then error('pilot arm clearfire requires andyfinish', 2) end
  if build.boss_loot_priority and not build.andy_finish then error('pilot arm bossloot requires andyfinish', 2) end
  if build.approach_boss_through_route and not build.andy_finish then error('pilot arm bossapproach requires andyfinish', 2) end
  if build.local_boss_company and not build.andy_finish then error('pilot arm bosswindow requires andyfinish', 2) end
  if build.guard_boss_cast and not build.andy_finish then error('pilot arm guardcast requires andyfinish', 2) end
  if build.bound_boss_company_pursuit and not build.local_boss_company then error('pilot arm companyleash requires bosswindow', 2) end
  if build.boss_path_watch and not build.andy_finish then error('pilot arm bosspath requires andyfinish', 2) end
  if build.boss_scroll_reserve and not build.andy_finish then error('pilot arm scrollreserve requires andyfinish', 2) end
  if build.check_boss_departure and not build.andy_finish then error('pilot arm supplyreturn requires andyfinish', 2) end
  if build.sell_spare_jewelry and not build.andy_finish then error('pilot arm sellspares requires andyfinish', 2) end
  if build.fund_return and not build.sell_spare_jewelry then error('pilot arm fundreturn requires sellspares', 2) end
  if build.boss_waypoint_shop and not build.boss_route then error('pilot arm waypointshop requires bossroute', 2) end
  if build.stage_unsafe_progress_return and not build.boss_route then error('pilot arm returnstock requires bossroute', 2) end
  if build.heal_during_boss_route and not build.boss_route then error('pilot arm routeheal requires bossroute', 2) end
  if build.boss_sprint and not build.boss_route then error('pilot arm bossmarch requires bossroute', 2) end
  if build.opportunistic_jail and not build.boss_route then error('pilot arm jailpass requires bossroute', 2) end
  if build.opportunistic_marsh and not build.boss_route then error('pilot arm marshpass requires bossroute', 2) end
  if build.defer_catacombs_waypoint and not build.boss_route then error('catpass and routeadapt require bossroute', 2) end
  if build.retain_funded_catacombs_route and not build.defer_catacombs_waypoint then error('catcommit requires catpass or routeadapt', 2) end
  if build.price_catacombs_walk and not build.value_catacombs_detour then error('waycost requires routeadapt', 2) end
  if build.remember_interrupted_detour and not build.value_catacombs_detour then error('wayrecover requires routeadapt', 2) end
  if build.direct_first_pass and not build.value_catacombs_detour then error('firstpass requires routeadapt', 2) end
  if build.headstart_route and not build.boss_route then error('pilot arm headstart requires bossroute', 2) end
  if build.xp_horizon and not build.boss_route then error('pilot arm xphorizon requires bossroute', 2) end
  if build.reserve_progress_gate and not build.boss_route then error('pilot arm reservegate requires bossroute', 2) end
  if build.boss_route and (not build.follow_pay or not build.progress_level) then
    error('pilot arm bossroute requires a progression level and the campaign optimizer', 2)
  end
  return build, active
end

return arms
