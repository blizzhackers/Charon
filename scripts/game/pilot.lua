-- The pilot: the new driver of the Act 1 bot (scripts/pilot/DESIGN.md), at milestone M0:
-- the incumbent's combat modules (lib/combat, lib/neural_combat) driven unchanged, with
-- everything game/act1.lua did around them ported into scripts/pilot/ and run in the
-- incumbent's order. This file is the frame pipeline and nothing else.
--
--   Game.exe -oogscript scripts\oog\autopilot.lua -gamescript scripts\game\pilot.lua
--
-- The scope (scripts/pilot/ADAPTER.md section 0): everything the `level12` build plays on the
-- way to level 12, from a fresh character's opening to the level. An intent the incumbent
-- would act on outside it (Andariel, the Countess, Blood Raven, the respec, progression past
-- level 12) stops the run before anything of it is sent (pilot/scope.lua): the tick unwinds
-- from the branch, and the guarded save and exit is the only thing the pilot does after.
-- The standalone autopilot selects level12+andyfinish and saves after quest credit.
--
-- Each step names its row of ADAPTER.md section 1.1 (C1-C42, W1-W12). The order is the
-- incumbent's and is part of its behaviour: upkeep reads last tick's campaign flags; a
-- transition in the recovery block runs the new state's tick in the same frame; who owns
-- movement is asked before anything else and again after the recovery block.

local session = store.get('pilot.autonomous') == true and require('pilot.session').new()
if session and (store.get('campaign.stop') or store.get('campaign.result') or not session:admit(game.me())) then
  function tick() end
  return
end
local P = require('pilot.state').new()
for _, name in ipairs({ 'rules', 'scope', 'adapter', 'requests', 'hooks', 'objective', 'machine', 'supervisor', 'trail', 'upkeep' }) do
  require('pilot.' .. name)(P)
end
-- The pilot's own arms (pilot/arms.lua: named in the run's build string, taken out of it by
-- pilot/adapter.lua and laid over the pilot's copy of the build). Each replaces ported or
-- incumbent functions by reference, calling them unchanged; with no arm named nothing here runs.
-- The Tower at levels 10 and 11 (arm `tower1011`, field `tower_levels`): the decision is
-- pilot/circuit.lua's, taken and applied by pilot/circuit_driver.lua, which the pilot's own code
-- calls through `CIRCUIT` at the end of all_farms and the top of objective (pilot/objective.lua),
-- at the farm state's enter and tick (pilot/states/farm.lua), and after the observation (below).
if P.build.tower_levels then
  P.CIRCUIT = require('pilot.circuit_driver').new({
    levels = P.build.tower_levels,
    all_farms = function(evaluation) return P.all_farms(evaluation) end,
    objective = function(m, me) return P.objective(m, me) end,
    me = function() return game.me() end, game_id = function() return charon.game_id and charon.game_id() or 0 end,
    level_name = function(area) return game.level_name(area) end,
    new_evaluation = function() return P.leveling.new_evaluation() end,
    hops_from = function(from, evaluation) return P.leveling.hops_from(from, evaluation) end,
    prior = function(level, player_level, evaluation) return P.leveling.prior(level, P.build, player_level, nil, evaluation) end,
    enter_gap = P.build.enter_gap,
    known = function() return P.known_waypoints() end, refused = function(level) return P.wp_refused[level] end,
    data = function() return P.bot.data end, no_wp = function(level) return P.flag('no_wp.' .. level) end,
    farm_waypoint = function(...) return P.PROGRESS.farm_waypoint(...) end,
    farm_left = function() return P.flag('farm_left') end,
    follows = function() return P.build.follow_pay and P.quest_done(P.QUEST_DEN) end,
    town = P.TOWN, store = store, log = print })
  P.tower_counts = P.CIRCUIT.counts
  print(string.format('pilot: arm tower1011: at levels %d to %d only the Tower cellars she can reach are scored',
    P.build.tower_levels[1], P.build.tower_levels[#P.build.tower_levels]))
end
-- The step beside the target finished (arm `facehold`, field `close_hold`): the combat instance's
-- choose (lib/neural_combat.lua neural:choose) shadowed, calling its own decide and execute
-- (pilot/facehold.lua).
if P.build.close_hold then
  local hold = require('pilot.facehold').new({
    now = function() return charon.now() end, frame = function() return charon.frame and charon.frame() end,
    game_id = function() return charon.game_id and charon.game_id() or 0 end,
    motion = function() return game.motion and game.motion() end,
    unit = function(id) return game.unit('monster', id) end,
    state = function() return P.bot.state, P.bot.entered end,
    line_clear = function(...) return map.line_clear(...) end, log = print })
  P.combat.neural.choose = hold.choose
  P.facehold_counts = hold.counts
  print('pilot: arm facehold: a dispatched step beside the target is walked before a Charged Bolt at it')
end
-- The step beside the target taken first (arms `closefirst` and `closeall`, field `close_step`): the
-- combat instance's rank (lib/neural_combat.lua neural:rank) shadowed to read what it ranked, and its
-- choose by facehold's shared hold with the substitution (pilot/closefirst.lua).
if P.build.close_step then
  local arm = require('pilot.closefirst').new({
    variant = P.build.close_step,
    weights = (require('lib.residual').apply(require('lib.combat_weights'), store.get('train.residual'))),
    rank = require('lib.neural_combat').rank,
    now = function() return charon.now() end, frame = function() return charon.frame and charon.frame() end,
    game_id = function() return charon.game_id and charon.game_id() or 0 end,
    motion = function() return game.motion and game.motion() end,
    unit = function(id) return game.unit('monster', id) end,
    state = function() return P.bot.state, P.bot.entered end,
    line_clear = function(...) return map.line_clear(...) end, log = print })
  P.combat.neural.rank, P.combat.neural.choose = arm.rank, arm.choose
  P.closefirst_counts = arm.counts
  print(string.format('pilot: arm %s: the step beside the target before a Charged Bolt from beyond %.1f, unless %s',
    arm.name, require('pilot.closefirst').FAR, P.build.close_step == 'all' and 'grave' or 'heavy or grave'))
end
-- Eight players behind a funds floor (arm `p8floor`, field `rich_players`; pilot/p8floor.lua).
if P.build.rich_players then require('pilot.p8floor').install(P) end
local duel = P.build.time_boss_attacks and require('pilot.duel').new(P.combat, P.PORTAL_DANGER_LIFE)
-- The pilot's own recorder is opt-in (store key `pilot.capture`): its wrappers cost about
-- half a millisecond a tick, and the harness records requests from outside on its own.
local capture = require('pilot.capture')
capture = store.get('pilot.capture') and capture.install(P) or capture.off()
local ADAPTER, SUPERVISOR, UPKEEP, SCOPE, bot = P.ADAPTER, P.SUPERVISOR, P.UPKEEP, P.SCOPE, P.bot
local CIRCUIT = P.CIRCUIT
local yield_trace
if P.build.yield_trace then
  yield_trace = require('pilot.yield_trace').new()
  P.combat.neural.yield_trace = yield_trace
end

local function control(frame, ms)
  if not game.ready() then return ADAPTER.not_ready() end -- C1
  if session then
    if session.outcome then
      if bot:is('save_exit') then return bot:tick() end
      return
    end
  end
  local me = game.me()
  capture:epoch(me)
  ADAPTER.observe(me, frame, ms) -- C2-C4
  if CIRCUIT then CIRCUIT.frame(me) end -- (arm tower1011: arrival in a cellar, on every playable frame)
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
  local stop, kite_recovered = SUPERVISOR.recover(me, broke_mode) -- C28-C34
  if stop then return end
  if SUPERVISOR.owned(me) then return bot:tick() end -- C35-C37
  if not bot:is('save_exit') then
    if duel and not protected and bot:is('andariel')
      and duel:step(me, bot.data.boss_id, bot.travel_deadline) then return end
    UPKEEP.loot(me) -- C38
    if ADAPTER.dodge_and_buff(me) then return end -- C39-C41
    if not protected and UPKEEP.shrine(me) then return end
  end
  bot:tick(kite_recovered) -- C42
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
  if session then session:settle(bot, SCOPE.refused) end
  ADAPTER.finish_frame(frame, deadline, previous_explorer, previous_state) -- W6-W12
  if yield_trace then yield_trace:observe(deadline) end
  capture:end_tick()
  return result
end

-- The host calls this only on normal world teardown, never on reload or stop.
function on_game_end()
  if session then session:ended() end
  if yield_trace then yield_trace:close('game_end') end
  if P.build.flow_combat then require('pilot.flowcombat').report(P.combat.neural.flow_counts) end
  ADAPTER.game_end()
end
