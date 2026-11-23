-- The `sync_waypoints` state.
--
-- Ported from game/act1.lua (lines 3446-3504) as it stood on 2026-11-23, without change of
-- behaviour (scripts/pilot/ADAPTER.md). The code runs with the pilot's state
-- table as its environment (pilot/state.lua): a name that was a chunk-level local
-- of act1 is a field of that table, shared by every pilot module.
return function(P)
setfenv(1, P)
return {
    exit = function(m, to) MOVEMENT.retire(m, 'sync_waypoints', to) end,
    enter = function(m)
      m.data.wp_click, m.data.wp_spot = nil, nil
      m.data.sync_wp_mover = move.new({purpose = 'waypoint:walk'})
    end,
    tick = function(m)
      if m.data.panel_close and not MOVEMENT.pending(m) then return RAVEN.close(m) end
      local me = game.me()
      local click = m.data.wp_click
      local clicked, click_why
      if click then clicked, click_why = click:tick() end -- (stepped until it has seen its own proof)
      if game.ui('waypoint') then
        m.data.waypoints_synced = true
        local count = 0
        for level in pairs(game.waypoints() or {}) do
          set_flag('wp.' .. level, true)
          count = count + 1
        end
        set_flag('waypoints_read', true)
        return RAVEN.close(m, 'decide', count .. ' waypoints known', 'waypoint')
      end
      -- The click, proved (WAYPOINT.click): it opens the panel, above, or it
      -- has failed and that is said. (A clock of thirty seconds until then.)
      if not click then
        local wp = world.nearest(game.units('object'), me, function(o) return o.waypoint end)
        if wp and world.distance(me, wp) <= WAYPOINT.beside and map.line_of_sight(me.x, me.y, wp.x, wp.y) then
          if not act.ready() then return end -- in the middle of something: asked when she can act
          click = WAYPOINT.click(wp)
          m.data.wp_click = click
          clicked, click_why = click:tick()
        end
      end
      if click then
        if clicked == 'failed' then
          m.data.waypoints_synced = true
          return 'decide', 'could not open the town waypoint: ' .. tostring(click_why)
        end
        return
      end
      local spawn = waypoint_spawn(me.area)
      if not spawn then
        m.data.waypoints_synced = true
        return 'decide', 'no waypoint in town'
      end
      local spot = m.data.wp_spot
      if not spot then
        spot = move.beside(spawn.x, spawn.y, WAYPOINT.stand) or false
        m.data.wp_spot = spot
      end
      local walk = m.data.sync_wp_mover
      local walked = spot and walk:follow(spot.x, spot.y) or 'failed'
      if walked == 'failed' or walked == 'arrived' then
        m.data.waypoints_synced = true
        return 'decide', walked == 'arrived' and 'beside the town waypoint, and it is not in sight to click'
          or 'no way to the town waypoint: ' .. tostring(spot and walk.reason or 'no cell to stand on beside it')
      end
    end,
}
end
