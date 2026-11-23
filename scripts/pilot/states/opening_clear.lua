-- The `opening_clear` state.
--
-- Ported from game/act1.lua (lines 3893-3919) as it stood on 2026-11-23, without change of
-- behaviour (scripts/pilot/ADAPTER.md). The code runs with the pilot's state
-- table as its environment (pilot/state.lua): a name that was a chunk-level local
-- of act1 is a field of that table, shared by every pilot module.
return function(P)
setfenv(1, P)
  -- With the portal by the Den standing: the Blood Moor is cleared, all of
  -- it, as a place where everything must die (see OPENING.clear_moor).
return {
    enter = function(m)
      players(m, 1)
      explorer = explore.new(game.me().area, nil, solid_zones, avoid_zones)
    end,
    tick = function(m)
      local me = game.me()
      if me.area ~= 2 then return 'decide' end
      -- Her first spell and her potions: that is what the Moor is cleared for.
      if me.level >= OPENING.level and means(me) >= OPENING.stock then
        m.data.moor_cleared = true
        print(string.format('opening: level %d and stocked (%d mana doses within her means: %d gold, %d in her pack) after %d kills',
          me.level, means(me), stock.gold(me), pack_value(), combat.kills))
        return 'decide', 'level 2 and stocked: on to the Cold Plains'
      end
      note_packs(me)
      if reflexes(me, CLEAR_SIGHT) then return end
      if explorer:tick(me, bot.explore_deadline) == 'done' then
        m.data.moor_cleared = true
        print(string.format('opening: the Blood Moor is cleared (level %d, %d kills, %d gold)', me.level, combat.kills, stock.gold(me)))
        return 'decide', 'Blood Moor cleared'
      end
    end,
}
end
