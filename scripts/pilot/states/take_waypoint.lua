-- The `take_waypoint` state.
--
-- Ported from game/act1.lua (lines 3754-3831) as it stood on 2026-11-23, without change of
-- behaviour (scripts/pilot/ADAPTER.md). The code runs with the pilot's state
-- table as its environment (pilot/state.lua): a name that was a chunk-level local
-- of act1 is a field of that table, shared by every pilot module.
return function(P)
setfenv(1, P)
  -- A ride by waypoint: a click and a ride, each a request proved from what
  -- the client shows within frames of asking (WAYPOINT.click, WAYPOINT.ride;
  -- lib/action), and none taken on trust (the maintainer, 2026-11-15: "none
  -- of our actions should ever just 'assume it worked'"; "I personally can
  -- tell when something doesn't work almost immediately, I don't need 45
  -- damn seconds to figure out failing anything"). Until then the state had
  -- one clock of 45 seconds for all of it and asked again every three. A
  -- ride that fails says why, with what was seen, and is not asked for
  -- again that game (`wp_refused`).
return {
    exit = function(m, to)
      m.data.wp_open_ride = nil
      MOVEMENT.retire(m, 'take_waypoint', to)
    end,
    enter = function(m)
      players(m, 1)
      m.data.wp_click, m.data.wp_ride, m.data.wp_spot = nil, nil, nil
      m.data.ride_mover = move.new({purpose = 'waypoint:walk'})
    end,
    tick = function(m)
      if m.data.panel_close and not MOVEMENT.pending(m) then return RAVEN.close(m) end
      local me = game.me()
      local to = m.data.waypoint_to
      local function off(why)
        set_flag('wp.' .. to, nil)
        wp_refused[to] = true -- not tried again this game
        return RAVEN.close(m, 'decide', why, 'waypoint')
      end
      -- (Each request is stepped until it has seen its own proof: that is
      -- where its outcome is logged and counted.)
      local click = m.data.wp_click
      local clicked, click_why
      if click then clicked, click_why = click:tick() end
      if m.data.wp_ride or game.ui('waypoint') then
        m.data.wp_ride = m.data.wp_ride or WAYPOINT.ride(to)
        local state, why = m.data.wp_ride:tick()
        if state ~= 'pending' then m.data.wp_open_ride = nil end
        if state == 'failed' then return off(string.format('no ride to %s: %s', game.level_name(to), why)) end
        if state == 'done' then return RAVEN.close(m, 'decide', 'arrived by waypoint', 'waypoint') end
        return
      end
      m.data.wp_open_ride = nil -- The panel closed before any ride was asked for.
      if me.area == to then return RAVEN.close(m, 'decide', 'arrived by waypoint', 'waypoint') end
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
          return off(string.format('the waypoint of %s would not open: %s', game.level_name(me.area), click_why))
        end
        return -- (open: the ride is asked for on the next tick)
      end
      -- Not in sight of it yet: to a cell she can stand on beside it (the
      -- waypoint fills its own; see move.beside). A walk there that fails
      -- is a failure of the ride, with the mover's own reason.
      local spawn = waypoint_spawn(me.area)
      if not spawn then
        if me.area == COLD_PLAINS and to == TOWN and marker_stands() then return off('the Cold Plains waypoint cannot be located') end
        return 'decide', 'no waypoint here'
      end
      local spot = m.data.wp_spot
      if not spot then
        spot = move.beside(spawn.x, spawn.y, WAYPOINT.stand) or false
        m.data.wp_spot = spot
        if not spot then return off(string.format('no cell to stand on within %d subtiles of the waypoint of %s at (%d,%d)',
          WAYPOINT.stand, game.level_name(me.area), spawn.x, spawn.y)) end
      end
      local walk = m.data.ride_mover
      local walked = walk:follow(spot.x, spot.y)
      if walked == 'failed' then
        return off(string.format('no way to the waypoint of %s: %s', game.level_name(me.area), tostring(walk.reason)))
      end
      if walked == 'arrived' then
        -- Beside it and it is not in the client, or not in sight: said, not waited out.
        local wp = world.nearest(game.units('object'), me, function(o) return o.waypoint end)
        return off(string.format('she stands beside where the waypoint of %s is, at (%.1f,%.1f), and %s', game.level_name(me.area), me.x, me.y,
          wp and string.format('it is %.1f off at (%d,%d), out of sight', world.distance(me, wp), wp.x, wp.y) or 'the client holds no waypoint'))
      end
    end,
}
end
