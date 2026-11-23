-- The `opening_moor` state.
--
-- Ported from game/act1.lua (lines 4209-4232) as it stood on 2026-11-23, without change of
-- behaviour (scripts/pilot/ADAPTER.md). The code runs with the pilot's state
-- table as its environment (pilot/state.lua): a name that was a chunk-level local
-- of act1 is a field of that table, shared by every pilot module.
return function(P)
setfenv(1, P)
  -- The Blood Moor, searched for what its monsters and chests give, until
  -- she can pay for her potions or there is no more of it.
return {
    enter = function(m)
      players(m, 1)
      explorer = explore.new(game.me().area, nil, solid_zones, avoid_zones)
      explorer.accept = function(unit) return worth(game.me(), unit) end
    end,
    tick = function(m)
      local me = game.me()
      if me.area ~= 2 then return 'decide' end
      if means(me) >= SUPPLY_OK then
        m.data.moor_done = true
        return 'decide', string.format('%d gold and what sells for %d: on to the Cold Plains', stock.gold(me), pack_value())
      end
      note_packs(me)
      if reflexes(me, CLEAR_SIGHT, true) then return end
      if explorer:tick(me, bot.explore_deadline) == 'done' then
        m.data.moor_done = true
        return 'decide', 'Blood Moor searched'
      end
    end,
}
end
