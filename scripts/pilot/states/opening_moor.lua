-- The `opening_moor` state.
--
-- Ported from game/act1.lua (lines 4209-4232) as it stood on 2026-11-23, without change of
-- behaviour (scripts/pilot/ADAPTER.md). The code runs with the pilot's state
-- table as its environment (pilot/state.lua): a name that was a chunk-level local
-- of act1 is a field of that table, shared by every pilot module.
return function(P)
setfenv(1, P)
  -- Search for supplies in the Moor or at the activated Cold Plains waypoint.
  -- In the Plains a spare scroll alone makes the first Den restock possible.
return {
    enter = function(m)
      if game.me().area == 2 then players(m, 1) end
      explorer = explore.new(game.me().area, nil, solid_zones, avoid_zones)
      explorer.accept = function(unit) return worth(game.me(), unit) end
    end,
    tick = function(m)
      local me = game.me()
      local plains = m.data.plains_searched and me.area == COLD_PLAINS
      if me.area ~= 2 and not plains then return 'decide' end
      local doses, sales = means(m, me)
      if plains then
        if stock.gold(me) + sales >= SCROLL_GOLD or services.portal_scrolls() > 0 or stock.mana() >= OPENING.stock then
          return 'decide', string.format('Cold Plains reserve, %d gold and %d to sell', stock.gold(me), sales)
        end
      elseif doses >= SUPPLY_OK then
        m.data.moor_done = true
        return 'decide', string.format('%d gold and what sells for %d: on to the Cold Plains', stock.gold(me), sales)
      end
      note_packs(me)
      if reflexes(me, CLEAR_SIGHT, true) then return end
      if explorer:tick(me, bot.explore_deadline) == 'done' then
        if plains then return 'decide', 'Cold Plains searched' end
        m.data.moor_done = true
        return 'decide', 'Blood Moor searched'
      end
    end,
}
end
