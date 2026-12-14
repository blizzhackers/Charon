-- The `sync_quests` state.
--
-- Ported from game/act1.lua (lines 3362-3368) as it stood on 2026-11-23, without change of
-- behaviour (scripts/pilot/ADAPTER.md). The code runs with the pilot's state
-- table as its environment (pilot/state.lua): a name that was a chunk-level local
-- of act1 is a field of that table, shared by every pilot module.
return function(P)
setfenv(1, P)
return {
    enter = function(m, from)
      RAVEN.start_sync(m)
      SUPERVISOR.claim_andariel_credit(m, from)
    end,
    tick = function(m)
      local state, why = RAVEN.sync(m)
      if state ~= 'done' then return state, why end
      if build.andy_finish and m.data.andariel_credit_refresh then
        if quest_done(QUEST_ANDARIEL) then return 'done', 'Andariel quest credited' end
        return 'save_exit', 'Andariel remains uncredited after a refresh attempt'
      end
      return 'decide', why
    end,
}
end
