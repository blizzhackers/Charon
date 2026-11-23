-- The `done` state.
--
-- Ported from game/act1.lua (lines 5651-5658) as it stood on 2026-11-23, without change of
-- behaviour (scripts/pilot/ADAPTER.md). The code runs with the pilot's state
-- table as its environment (pilot/state.lua): a name that was a chunk-level local
-- of act1 is a field of that table, shared by every pilot module.
return function(P)
setfenv(1, P)
return {
    enter = function(m)
      local me = game.me()
      print(string.format('Act 1 done: Andariel killed at level %d, %.0f s this game, %d deaths',
        me.level, (now() - started) / 1000, flag('deaths') or 0))
      store.set('act1.finished', 'done')
    end,
}
end
