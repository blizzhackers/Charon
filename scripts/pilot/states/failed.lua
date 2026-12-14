-- The `failed` state.
--
-- Ported from game/act1.lua (lines 5660-5662) as it stood on 2026-11-23, without change of
-- behaviour (scripts/pilot/ADAPTER.md). The code runs with the pilot's state
-- table as its environment (pilot/state.lua): a name that was a chunk-level local
-- of act1 is a field of that table, shared by every pilot module.
return function(P)
setfenv(1, P)
return {
    enter = function(m) store.set('act1.finished', 'failed') end,
}
end
