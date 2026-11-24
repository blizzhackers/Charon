-- The pilot: the new driver of the Act 1 bot (scripts/pilot/DESIGN.md), at milestone M0:
-- the incumbent's combat modules (lib/combat, lib/neural_combat) driven unchanged, with
-- everything game/act1.lua did around them ported into scripts/pilot/ and run in the
-- incumbent's order. This file is the frame pipeline and nothing else.
--
--   Game.exe -oogscript scripts\oog\campaign.lua -gamescript scripts\game\pilot.lua
--
-- The scope (scripts/pilot/ADAPTER.md section 0): everything the `level12` build plays on the
-- way to level 12, from a fresh character's opening to the level. An intent the incumbent
-- would act on outside it (Andariel, the Countess, Blood Raven, the respec, progression past
-- level 12) stops the run before anything of it is sent (pilot/scope.lua): the tick unwinds
-- from the branch, and the guarded save and exit is the only thing the pilot does after.
--
-- Each step names its row of ADAPTER.md section 1.1 (C1-C42, W1-W12). The order is the
-- incumbent's and is part of its behaviour: upkeep reads last tick's campaign flags; a
-- transition in the recovery block runs the new state's tick in the same frame; who owns
-- movement is asked before anything else and again after the recovery block.

local P = require('pilot.state').new()
for _, name in ipairs({ 'rules', 'scope', 'adapter', 'requests', 'hooks', 'objective', 'machine', 'supervisor', 'trail', 'upkeep' }) do
  require('pilot.' .. name)(P)
end
-- Honest means (build field `honest_min`, variant `honestmin`): two ported functions of
-- pilot/hooks.lua replaced by reference, here and nowhere else (pilot/honestmin.lua).
if P.build.honest_min then
  local incumbent_means = P.means -- (for the log line where the figures part: it decides nothing)
  local honest = require('pilot.honestmin').new({
    -- (Looked up at each call, as the ported function looks them up.)
    items = function() return game.items() end, sellable = function(item) return P.loot_lib.sellable(item) end,
    wearable = function() return P.cash.wearable end,
    quote = function(item) return P.loot_lib.sell_value(item) end, honest = function(item) return town.sell_value(item) end,
    cash = P.cash, check_ms = P.CASH.check_ms, now = P.now,
    mana = function() return P.stock.mana() end, gold = function(me) return P.stock.gold(me) end,
    portal_scrolls = function() return P.services.portal_scrolls() end,
    wanted_tsc = function() return P.visit and P.visit.wanted and P.visit.wanted.tsc end,
    scroll_gold = P.SCROLL_GOLD, mana_gold = P.MANA_POTION_GOLD, log = print, incumbent = incumbent_means })
  P.pack_value, P.means = honest.pack_value, honest.means
  P.honest_counts = honest.counts
  print('pilot: honest means (honest_min): the pack at its own quotes, the scroll off whenever the shop buys one first')
end
-- Loot memory (build field `loot_memory`, variant `lootmem`): the ported reflexes of
-- pilot/adapter.lua replaced by reference, calling them first (pilot/lootmem.lua).
if P.build.loot_memory then
  local band = require('pilot.macro_weights').bands.pre_credit
  local lootmem = require('pilot.lootmem')
  local fetcher = P.move.new({ purpose = 'lootmem:fetch', avoid = P.solid_zones })
  local SHOP = { hp = P.HEALING_POTION_GOLD, mp = P.MANA_POTION_GOLD }
  local function route_goal(mover)
    if mover and mover.status == 'moving' and mover.x and mover.y then return { x = mover.x, y = mover.y } end
  end
  local memory = lootmem.new({
    now = P.now, me = function() return game.me() end,
    game_id = function() return charon.game_id and charon.game_id() or 0 end,
    trace = function() return P.loot_lib.trace end, set_trace = function(f) P.loot_lib.trace = f end,
    -- What it is worth as it lies: a pile of gold its amount (ItemStatCost row 14), a potion the
    -- shop's price for one (pilot/rules.lua), anything else the client's quote for it as it is.
    -- (Each read guarded as the ground ledger guards its quote: one that raises values nothing.)
    value = function(item)
      if item.code == 'gld' then
        local ok, amount = pcall(game.stat, 'item', item.id, 14)
        return ok and amount or nil, 'gold'
      end
      local kind = item.code and item.code:match('^(%a%a)%d$')
      if SHOP[kind] then return SHOP[kind], 'shop' end
      local ok, quote = pcall(town.sell_value, item)
      return ok and quote or nil, 'sale'
    end,
    -- The opening band's price (the generated calibration, pilot/macro_weights.lua: A, seconds a
    -- gold piece at x = 0), until the Den's reward is credited; none after.
    price = function()
      local q = game.quest(P.QUEST_DEN)
      if q and q.completed then return nil end
      return band.A
    end,
    -- Her measured pace (lib/neural_combat KITE: 9.4 walking, 14.1 running), as lib/stamina
    -- would have her move next.
    pace = function(me) return P.stamina.walk(me, true) and 9.4 or 14.1 end,
    path = function(me, x, y)
      local zones = P.solid_zones()
      local path = map.path(x, y, { step = 15, avoid = #zones > 0 and zones or nil })
      return path and path.distance
    end,
    -- Her own route: the trip's on the way, the search's otherwise.
    goal = function(me)
      if P.bot.state == 'travel' then return route_goal(P.trip.mover) end
      return route_goal(P.explorer and P.explorer.mover)
    end,
    safe = function(me, point) return P.combat:loot_safe(me, point) end,
    can_walk = function(me) return not P.loot.can_walk or P.loot.can_walk(me) end,
    wanted = function(item) return P.loot:wanted(item, 40 - P.loot_lib.used_cells()) end,
    fits = function(item)
      if item.code == 'gld' or (item.code and item.code:match('^%a%a%d$') and SHOP[item.code:sub(1, 2)]) then return true end
      return P.gear_lib.free_cell(item.width or 1, item.height or 1) ~= nil
    end,
    ignored = function(id) return (P.loot.ignored[id] or 0) >= P.now() end,
    -- A live target held (lib/combat keeps the id of a target that died until the next fight
    -- or a disengage, so the id alone is not a fight).
    fighting = function()
      local id = P.combat.target_id
      local unit = id and game.unit('monster', id)
      return unit ~= nil and unit.alive ~= false
    end,
    state = function() return P.bot.state end,
    zones = function() return P.avoid_zones() end,
    unit = function(id) return game.unit('item', id) end,
    ground = function() return game.units('item') end,
    live = function(x, y)
      local ok, room = pcall(map.room_state, x, y)
      return ok and room ~= nil and room.live == true
    end,
    mover = fetcher, log = print })
  P.reflexes = memory.wrap(P.reflexes)
  print(string.format('pilot: loot memory (loot_memory): wanted items fetched after the fight, at %.4f s a gold piece, %d s a trip, %d trips or %d s an area',
    band.A, lootmem.TRIP_S, lootmem.AREA_TRIPS, lootmem.AREA_S))
end
-- Mana before the scroll (build field `den_mana`, variant `manafirst`): a probe that breaks the
-- maintainer's "a way home before potions" on purpose. The ported new_visit of pilot/adapter.lua
-- replaced by reference, calling it first; the visit already made is wrapped the same way
-- (pilot/manafirst.lua).
if P.build.den_mana then
  local manafirst = require('pilot.manafirst')
  local mana = manafirst.new({
    new_visit = P.new_visit,
    credited = function() local q = game.quest(P.QUEST_DEN); return q and q.completed or false end,
    funds = function(visit) return visit:funds(game.me()) end,
    doses = function() return P.stock.mana() end,
    scroll_gold = P.SCROLL_GOLD, mana_gold = P.MANA_POTION_GOLD, log = print })
  P.new_visit, P.visit = mana.new_visit, mana.wrap(P.visit)
  print(string.format('pilot: mana before the scroll (den_mana), a rule-change probe: before the Den is credited, no scroll while short of %d mana doses and of a scroll and the doses',
    manafirst.DOSES))
end
-- The Tower at levels 10 and 11 (build field `tower_levels`, variant `tower1011`): the ported
-- all_farms and objective of pilot/objective.lua and the farm state's enter and tick replaced by
-- reference, each calling the ported one (pilot/tower1011.lua).
if P.build.tower_levels then
  local tower = require('pilot.tower1011').new({
    all_farms = P.all_farms, objective = P.objective,
    me = function() return game.me() end, game_id = function() return charon.game_id and charon.game_id() or 0 end,
    levels = P.build.tower_levels, level_name = function(area) return game.level_name(area) end,
    new_evaluation = function() return P.leveling.new_evaluation() end,
    hops_from = function(from, evaluation) return P.leveling.hops_from(from, evaluation) end,
    prior = function(level, player_level, evaluation) return P.leveling.prior(level, P.build, player_level, nil, evaluation) end,
    enter_gap = P.build.enter_gap,
    known = function() return P.known_waypoints() end, refused = function(level) return P.wp_refused[level] end,
    farm_left = function() return P.flag('farm_left') end,
    follows = function() return P.build.follow_pay and P.quest_done(P.QUEST_DEN) end,
    town = P.TOWN, store = store, log = print })
  P.all_farms, P.objective = tower.all_farms, tower.objective
  tower.wrap_farm(P.bot.states.farm)
  P.tower_counts = tower.counts
  print(string.format('pilot: the Tower at levels %d to %d (tower_levels): only its cellars are scored there',
    P.build.tower_levels[1], P.build.tower_levels[#P.build.tower_levels]))
end
-- The pilot's own recorder is opt-in (store key `pilot.capture`): its wrappers cost about
-- half a millisecond a tick, and the harness records requests from outside on its own.
local capture = require('pilot.capture')
capture = store.get('pilot.capture') and capture.install(P) or capture.off()
local ADAPTER, SUPERVISOR, UPKEEP, SCOPE, bot = P.ADAPTER, P.SUPERVISOR, P.UPKEEP, P.SCOPE, P.bot

local function control(frame, ms)
  if not game.ready() then return ADAPTER.not_ready() end -- C1
  local me = game.me()
  capture:epoch(me)
  ADAPTER.observe(me, frame, ms) -- C2-C4
  P.GEAR.check(me, bot) -- C5
  UPKEEP.supplies(me) -- C6
  UPKEEP.leveling(me) -- C7
  if bot:is('save_exit') then return bot:tick() end -- C8
  local owner, protected = SUPERVISOR.owner() -- C9
  local held = SUPERVISOR.held(me, owner) -- C10-C12
  if held == 'tick' then return bot:tick() end
  if held == 'stop' then return end
  if SUPERVISOR.repeated(me, protected) then return end -- C13
  if SUPERVISOR.dead(me) then return bot:tick() end -- C14
  if SUPERVISOR.credited() then return end -- C15
  ADAPTER.mark(me) -- C16-C17
  if not protected and bot.swap_gear(bot, me) then return end -- C18 (out of scope: stops)
  ADAPTER.players(me, protected) -- C19-C21
  if SUPERVISOR.frozen(me) then return end -- C22
  if SUPERVISOR.stalled(me, owner) then return end -- C23
  if SUPERVISOR.no_gain(me) then return end -- C24
  UPKEEP.vitals(me) -- C25-C26
  local broke_mode = ADAPTER.flags(me) -- C27
  if SUPERVISOR.recover(me, broke_mode) then return end -- C28-C34
  if SUPERVISOR.owned(me) then return bot:tick() end -- C35-C37
  if not bot:is('save_exit') then
    UPKEEP.loot(me) -- C38
    if ADAPTER.dodge_and_buff(me) then return end -- C39-C41
  end
  bot:tick() -- C42
end

-- The stop rule's unwind (pilot/scope.lua) is caught here and nothing else is: any other
-- error goes on to the host with its traceback, as it would from act1.
local function traced(err)
  if err == SCOPE.STOP then return err end
  return debug.traceback(tostring(err), 2)
end

function tick(frame, ms)
  capture:begin_tick(frame)
  local deadline, previous_explorer, previous_state = ADAPTER.begin_frame() -- W1-W5
  local ok, result = xpcall(control, traced, frame, ms)
  if not ok then
    if result ~= SCOPE.STOP then error(result, 0) end
    SCOPE.settle() -- the guarded save and exit, the only thing after the stop
    result = nil
  end
  ADAPTER.finish_frame(frame, deadline, previous_explorer, previous_state) -- W6-W12
  capture:end_tick()
  return result
end

-- The host calls this only on normal world teardown, never on reload or stop.
function on_game_end()
  ADAPTER.game_end()
end
-- honestmin's extra quotes, counted for the screen's logs (work/yarb/council/e-min-sol-1.md 2.1).
if P.honest_counts then
  local ended = on_game_end
  function on_game_end()
    ended()
    print(string.format('honestmin: this game asked %d extra quotes; %d refreshes fell back', P.honest_counts.quotes, P.honest_counts.fallbacks))
  end
end
