-- The `warm` state.
--
-- Ported from game/act1.lua (lines 3060-3087) as it stood on 2026-11-23, without change of
-- behaviour (scripts/pilot/ADAPTER.md). The code runs with the pilot's state
-- table as its environment (pilot/state.lua): a name that was a chunk-level local
-- of act1 is a field of that table, shared by every pilot module.
return function(P)
setfenv(1, P)
  -- Generate the act's level layouts one per tick (breadth-first from here)
  -- so route and leveling plans never spend a whole frame generating them.
return {
    enter = function(m)
      tower_px_exposure = 1
      players(m, 1)
      m.data.warm_queue, m.data.warm_seen = { game.me().area }, { [game.me().area] = true }
      -- Where she comes into the game: a corpse from the last one lies there.
      m.data.spawn = { x = game.me().x, y = game.me().y }
    end,
    tick = function(m)
      local me = game.me()
      -- A hot reload can start here in the middle of a fight.
      if not me.in_town and combat:threat(me, 10) then combat:fight(me, 10) end
      local queue = m.data.warm_queue
      local level = table.remove(queue, 1)
      if not level then return 'decide', 'act layout ready' end
      local ok, exits = pcall(map.exits, level)
      if ok then
        for _, exit in ipairs(exits) do
          if not m.data.warm_seen[exit.level] then
            m.data.warm_seen[exit.level] = true
            queue[#queue + 1] = exit.level
          end
        end
      end
    end,
}
end
