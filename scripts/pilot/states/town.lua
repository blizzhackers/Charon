-- The `town` state.
--
-- Ported from game/act1.lua (lines 3506-3523) as it stood on 2026-11-23, without change of
-- behaviour (scripts/pilot/ADAPTER.md). The code runs with the pilot's state
-- table as its environment (pilot/state.lua): a name that was a chunk-level local
-- of act1 is a field of that table, shared by every pilot module.
return function(P)
setfenv(1, P)
return {
    tick = function(m)
      if m.data.cursor_wait and not (stock.cursor_owned and stock.cursor_owned(game.me())) then
        m.data.cursor_wait = nil
        return 'decide', 'consumable cursor ownership settled'
      end
      if visit:tick(game.me()) == 'done' then
        visit = new_visit()
        m.data.town_done = true
        local den = game.quest(QUEST_DEN)
        -- Akara can grant the point during shopping while the quest record is stale.
        if den and den.reward_pending and not den.completed and not m.data.den_reward_tried then
          return 'sync_quests', 'confirm the Den reward after town services'
        end
        return 'decide', 'town visit done'
      end
    end,
}
end
