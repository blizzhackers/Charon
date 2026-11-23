-- The `den_reward` state.
--
-- Ported from game/act1.lua (lines 4507-4518) as it stood on 2026-11-23, without change of
-- behaviour (scripts/pilot/ADAPTER.md). The code runs with the pilot's state
-- table as its environment (pilot/state.lua): a name that was a chunk-level local
-- of act1 is a field of that table, shared by every pilot module.
return function(P)
setfenv(1, P)

return {
    enter = function(m) m.data.reward = { quest = QUEST_DEN, started = now() } end,
    tick = function(m)
      local status, why = RAVEN.reward(m, QUEST_DEN, 'Akara')
      if status == 'failed' then return 'save_exit', why end
      if status ~= 'done' then return end
      m.data.den_reward_tried = true
      return 'decide', 'Den reward confirmed by the quest record'
    end,
}
end
