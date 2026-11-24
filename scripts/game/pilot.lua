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
  local honest = require('pilot.honestmin').new({
    -- (Looked up at each call, as the ported function looks them up.)
    items = function() return game.items() end, sellable = function(item) return P.loot_lib.sellable(item) end,
    wearable = function() return P.cash.wearable end,
    quote = function(item) return P.loot_lib.sell_value(item) end, honest = function(item) return town.sell_value(item) end,
    cash = P.cash, check_ms = P.CASH.check_ms, now = P.now,
    mana = function() return P.stock.mana() end, gold = function(me) return P.stock.gold(me) end,
    portal_scrolls = function() return P.services.portal_scrolls() end,
    wanted_tsc = function() return P.visit and P.visit.wanted and P.visit.wanted.tsc end,
    scroll_gold = P.SCROLL_GOLD, mana_gold = P.MANA_POTION_GOLD })
  P.pack_value, P.means = honest.pack_value, honest.means
  print('pilot: honest means (honest_min): the pack at its own quotes, the scroll off whenever the shop buys one first')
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
