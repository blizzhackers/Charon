-- The `den_marker` state.
--
-- Ported from game/act1.lua (lines 3833-3892) as it stood on 2026-11-23, without change of
-- behaviour (scripts/pilot/ADAPTER.md). The code runs with the pilot's state
-- table as its environment (pilot/state.lua): a name that was a chunk-level local
-- of act1 is a field of that table, shared by every pilot module.
return function(P)
setfenv(1, P)
  -- The opening's portal: walk to the Den's entrance and read the scroll there.
return {
    exit = function(m, to) MOVEMENT.retire(m, 'den_marker', to) end,
    enter = function(m)
      players(m, 1)
      local route = travel.route(2, DEN)
      local hop = route and route[1]
      m.data.marker_spot = hop and hop.to == DEN and { x = hop.x, y = hop.y } or nil
      m.data.marker_mover = move.new({async_routes = m.travel_deadline and map.begin_path ~= nil,
        purpose = 'travel:den marker'})
      m.data.marker_read, m.data.marker_fails = nil, 0
    end,
    tick = function(m)
      local me = game.me()
      local spot = m.data.marker_spot
      local function drop(why)
        m.data.opening_off = true
        return 'decide', why
      end
      if me.area ~= 2 or not spot then return drop('no way to the Den entrance from here') end
      -- The reading of the scroll, proved (PORTAL.read): her portal stands,
      -- or it has failed and that is said. Until 2026-11-15 a reading was
      -- given four seconds and made three times.
      local reading = m.data.marker_read
      if reading then
        local state, why = reading:tick()
        if state == 'done' then
          local portal = PORTAL.own(me)
          m.data.den_marker = { x = portal.x, y = portal.y }
          print(string.format('opening: town portal stands at (%.0f,%.0f), %.1f from the Den entrance',
            portal.x, portal.y, world.distance(portal, spot)))
          return 'decide', 'the portal by the Den stands'
        end
        if state == 'failed' then return drop('the town portal would not open: ' .. tostring(why)) end
        return
      end
      if reflexes(me, CLEAR_SIGHT, true, OPENING.only(m, me)) then return end
      if world.distance(me, spot) > OPENING.reach then
        local walk = m.data.marker_mover
        walk.route_deadline = m.travel_deadline
        if walk.status ~= 'moving' then
          if walk.status == 'failed' then
            m.data.marker_fails = m.data.marker_fails + 1
            if m.data.marker_fails >= 3 then return drop('cannot reach the Den entrance: ' .. tostring(walk.reason)) end
            map.invalidate()
          end
          walk:to(spot.x, spot.y)
        end
        walk:tick()
        return
      end
      if not act.ready() then return end -- in the middle of something: asked when she can act
      local route = MOVEMENT.route(m, 'den_marker')
      if route then route:stop() end
      m.data.marker_read = PORTAL.read()
      local state, why = m.data.marker_read:tick()
      if state == 'failed' then return drop('the town portal would not open: ' .. tostring(why)) end
    end,
}
end
