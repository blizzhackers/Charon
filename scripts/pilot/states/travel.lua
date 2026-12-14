-- The `travel` state.
--
-- Ported from game/act1.lua (lines 3525-3566) as it stood on 2026-11-23, without change of
-- behaviour (scripts/pilot/ADAPTER.md). The code runs with the pilot's state
-- table as its environment (pilot/state.lua): a name that was a chunk-level local
-- of act1 is a field of that table, shared by every pilot module.
return function(P)
setfenv(1, P)
return {
    exit = function() trip:release_plan(true) end,
    tick = function(m)
      local me = game.me()
      travel_players(m, me)
      replan_around(me)
      if reflexes(me, opening_sight(me), true, OPENING.only(m, me)) then return end
      if select_waypoint(m, me, 'travel') then return 'activate_waypoint' end
      local restock, why = travel_restock(m, me)
      if restock then return restock, why end
      local status = AVOID.tick_trip(m, 'travel')
      if status == 'arrived' then
        m.data.failures = 0
        if flag('travel_reset_target') == me.area then
          set_flag('travel_resets', nil)
          set_flag('travel_reset_target', nil)
        end
        return 'decide'
      end
      if status == 'failed' then
        m.data.failures = (m.data.failures or 0) + 1
        print('travel failed: ' .. tostring(trip.reason))
        for _, o in ipairs(game.units('object')) do
          if world.distance(me, o) < 25 then
            print(string.format('  nearby object %d %s at %.0f: door %s, mode %d, subclass %s, open_warp %s',
              o.class_id, tostring(o.name), world.distance(me, o), tostring(o.door), o.mode, tostring(o.subclass), tostring(o.open_warp)))
          end
        end
        if m.data.failures > 3 then
          -- Reset transient obstructions, but earlier successful hops must not
          -- erase repeated failures at the same destination after rejoining.
          if flag('travel_reset_target') ~= trip.target then set_flag('travel_resets', nil) end
          set_flag('travel_reset_target', trip.target)
          set_flag('travel_resets', (flag('travel_resets') or 0) + 1)
          if flag('travel_resets') > 3 then return 'failed', trip.reason end
          return 'save_exit', 'cannot get through (' .. tostring(trip.reason) .. '); trying a new game'
        end
        map.invalidate()
        trip:to(trip.target)
      end
    end,
}
end
