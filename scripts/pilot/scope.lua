-- The stop rule (scripts/pilot/ADAPTER.md section 0): where the incumbent would act on an
-- intent outside the pilot's scope, the pilot does nothing of it.
--
--   require('pilot.scope')(P)               -- before the modules that call SCOPE.refuse
--   SCOPE.refuse('andariel', 'progression') -- at the branch, before its first side effect
--
-- Out of scope (the M0 milestone, 2026-11-23): Andariel, the Countess, Blood Raven as a
-- quest, the respec, and progression past level 12. Everything else `level12` plays on
-- the way to level 12 is ported. The `andyfinish` arm admits Andariel and her supplies.
--
-- `SCOPE.refuse` logs the boundary, publishes a typed terminal result in the store, and
-- unwinds the tick (a Lua error carrying `SCOPE.STOP`, caught by game/pilot.lua), so that
-- nothing after the branch runs: no request of the excluded intent is ever sent, wherever
-- the decision was made (decide, the objective, a state's entry, a library callback). The
-- pipeline then enters the guarded `save_exit`, which is the only owner of the leave; the
-- harness reads the result and leaves the save and exit to the pilot.
--
-- The result, in the store (strings and numbers; the store holds no tables):
--   pilot.out_of_scope         the refused intent (the key the harness ends on)
--   pilot.out_of_scope.reason  why the incumbent would have taken it
--   pilot.out_of_scope.state   the pilot's state when it was refused
--   pilot.out_of_scope.game    charon.game_id() at the refusal (the game epoch)
--   pilot.out_of_scope.frame   charon.frame() at the refusal
--   pilot.out_of_scope.level, .area, .xp   the client's player at the refusal
-- Only the first refusal of a process is published; a later one only unwinds.
--
-- Teardown: none. The result outlives the game on purpose (the harness reads it).
return function(P)
setfenv(1, P)

SCOPE = { STOP = setmetatable({}, { __tostring = function() return 'pilot: out of scope' end }) }

-- The incumbent's states outside the scope (game/act1.lua 3370, 4309, 4497, 5262, 5315).
SCOPE.STATES = { respec = true, raven = true, raven_reward = true, countess = true, andariel = true }

function SCOPE.refuse(intent, reason)
  if not store.get('pilot.out_of_scope') then
    local me = game.me()
    print(string.format('pilot: OUT OF SCOPE %s (%s)', intent, tostring(reason)))
    local function put(k, v) store.set('pilot.out_of_scope.' .. k, v) end
    put('reason', tostring(reason))
    put('state', tostring(bot and bot.state))
    put('game', charon.game_id and charon.game_id() or -1)
    put('frame', charon.frame and charon.frame() or -1)
    put('level', me and me.level or -1)
    put('area', me and me.area or -1)
    put('xp', me and me.experience or -1)
    store.set('pilot.out_of_scope', intent)
  end
  SCOPE.refused = SCOPE.refused or { intent = intent, reason = reason }
  error(SCOPE.STOP, 0)
end

-- After the unwind (game/pilot.lua): the guarded save and exit, entered once. Its `enter`
-- runs at once (the escape menu's closure, if it is up); its tick leaves on the next frame.
function SCOPE.settle()
  local refused = SCOPE.refused
  if not refused or SCOPE.settled then return end
  SCOPE.settled = true
  bot.raw_go(bot, 'save_exit', 'out of scope: ' .. refused.intent .. (refused.reason and ' (' .. refused.reason .. ')' or ''))
end
end
