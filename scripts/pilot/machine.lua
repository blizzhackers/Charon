-- The pilot's state machine: every state of game/act1.lua that `level12` plays on the way
-- to level 12, under lib/fsm, with the incumbent's repeat watch; and the stop rule for the
-- incumbent's states outside the scope (scripts/pilot/scope.lua).
--
--   require('pilot.machine')(P) -- after the modules the states call into; sets P.bot
--
-- A transition into a state outside the scope is never made: `go` refuses it before the
-- old state's `exit` (SCOPE.refuse unwinds the tick), so neither state runs anything of it.
-- The decisions that would lead there are refused earlier still, at their branches
-- (decide, the objective), before any side effect of theirs.
--
-- Teardown: the machine and its data are the Lua state's (a new game or a reload makes
-- a new one, in `warm`); `on_game_end` (pilot/adapter.lua) settles what a game leaves open.

-- The states, each in pilot/states/, in act1's order.
local STATES = { 'warm', 'decide', 'sync_quests', 'hire', 'sync_waypoints', 'town', 'travel', 'activate_waypoint',
  'take_waypoint', 'den_marker', 'opening_clear', 'identify', 'gear', 'opening_moor', 'den_return', 'rogue_shop',
  'revive', 'den_reward', 'clear', 'farm', 'portal_heal', 'retreat', 'dead', 'collect', 'save_exit', 'corpse',
  'done', 'failed' }

return function(P)
  local states = {}
  for _, name in ipairs(STATES) do states[name] = require('pilot.states.' .. name)(P) end
  -- act1 3059 and 5663: the same initial state and repeat watch; the machine is named for
  -- the driver, so the harness tells the two apart (run.ps1 -Fsm).
  local bot = P.fsm.new('warm', states, { name = 'pilot', repeats = { limit = 12, ms = 30000 } })
  P.bot = bot
  local go = bot.go
  bot.raw_go = go
  bot.go = function(self, state, reason)
    if P.SCOPE.STATES[state] then P.SCOPE.refuse(state, reason) end
    if P.SCOPE.settled and state ~= 'save_exit' and state ~= 'failed' then return end -- nothing after the stop
    return go(self, state, reason)
  end
  -- act1 5664-5666 and 5674
  bot.farm_attempt_trace = require 'lib.farm_attempt'
  bot.px_setback, bot.keep_players, bot.progress_failed = P.px_setback, P.keep_players, P.progress_failed
  bot.swap_gear = P.swap_gear
  return bot
end
