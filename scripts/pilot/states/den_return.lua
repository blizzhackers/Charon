-- The `den_return` state.
--
-- Ported from game/act1.lua (lines 4233-4302) as it stood on 2026-11-23, without change of
-- behaviour (scripts/pilot/ADAPTER.md). The code runs with the pilot's state
-- table as its environment (pilot/state.lua): a name that was a chunk-level local
-- of act1 is a field of that table, shared by every pilot module.
return function(P)
setfenv(1, P)
  -- In town with the portal by the Den still open: find it and step through.
return {
    exit = function(m, to) MOVEMENT.retire(m, 'den_return', to) end,
    enter = function(m)
      players(m, 1, true) -- the Den is cleared at one player, and it spawns as she comes through
      m.data.return_mover, m.data.return_step, m.data.return_spot = move.new({purpose = 'waypoint:portal walk'}), nil, 0
    end,
    tick = function(m)
      local me = game.me()
      local function done(why)
        m.data.den_marker, m.data.opening_off = nil, true
        return 'decide', why
      end
      -- The step through it, proved (PORTAL.through): she is in the Blood Moor, or
      -- it failed and that is said. (Until 2026-11-15 the portal was clicked
      -- every second and a half, and the whole errand given 45 seconds.)
      local stepping = m.data.return_step
      local stepped, step_why
      if stepping then stepped, step_why = stepping:tick() end
      if me.area == 2 then return done('at the Den by the portal') end
      if not me.in_town then
        return 'save_exit', 'the portal to the Den reached unexpected area ' .. tostring(me.area)
          .. ' (' .. tostring(step_why or 'expected the Blood Moor') .. ')'
      end
      if stepping then
        if stepped == 'failed' then
          return done('the portal to the Den would not take her (' .. tostring(step_why) .. '); walking')
        end
        return
      end
      local portal = world.nearest(game.units('object'), me, function(o)
        return o.portal and (o.owner_name == me.name or (o.class_id == 59 and o.owner_name == '' and o.destination == 2))
      end)
      local walk = m.data.return_mover
      if portal then
        if world.distance(me, portal) <= WAYPOINT.beside and map.line_of_sight(me.x, me.y, portal.x, portal.y) then
          if not act.ready() then return end -- in the middle of something: asked when she can act
          if PORTAL.wait(m, me, portal) then return end
          m.data.return_step = PORTAL.through(portal, 2)
          stepped, step_why = m.data.return_step:tick()
          if stepped == 'failed' then
            return done('the portal to the Den would not take her (' .. tostring(step_why) .. '); walking')
          end
          return
        end
        if walk.status ~= 'moving' or m.data.return_to ~= portal.id then
          if walk.status == 'failed' and m.data.return_to == portal.id then
            return done('no way to her portal in town (' .. tostring(walk.reason) .. '); walking')
          end
          m.data.return_to = portal.id
          walk:to(portal.x, portal.y)
        end
        walk:tick()
        return
      end
      -- Units are only known near the player. Portals open where a game
      -- starts and where the last one stood.
      local spots = {}
      if flag('portal_x') then spots[#spots + 1] = { x = flag('portal_x'), y = flag('portal_y') } end
      if me0.in_town then spots[#spots + 1] = { x = me0.x, y = me0.y } end
      local spot = spots[m.data.return_spot + 1]
      if not spot then return done('the portal to the Den is not in town; walking') end
      if world.distance(me, spot) < 4 or walk.status == 'failed' then
        m.data.return_spot = m.data.return_spot + 1
        walk:stop()
        return
      end
      if walk.status ~= 'moving' then walk:to(spot.x, spot.y) end
      walk:tick()
    end,
}
end
