-- The `activate_waypoint` state.
--
-- Ported from game/act1.lua (lines 3568-3752) as it stood on 2026-11-23, without change of
-- behaviour (scripts/pilot/ADAPTER.md). The code runs with the pilot's state
-- table as its environment (pilot/state.lua): a name that was a chunk-level local
-- of act1 is a field of that table, shared by every pilot module.
return function(P)
setfenv(1, P)
local CATACOMBS_2 = 35
local APPROACH_CANDIDATES = 9 -- the preset and eight ring endpoints

local function reset_approach(proof, me)
  proof.x, proof.y = me.x, me.y
  proof.failed, proof.count, proof.active = {}, 0, nil
end

local function same_topology(previous, current)
  if not previous then return false end
  for id, mode in pairs(current) do if previous[id] ~= mode then return false end end
  for id in pairs(previous) do if current[id] == nil then return false end end
  return true
end

local function note_approach_result(proof, me, objects, status)
  -- Refused paths themselves invalidate the collision cache. Compare observed objects.
  local topology = {}
  for _, object in ipairs(objects) do
    if object.id and (object.door or object.waypoint or object.operate) then topology[object.id] = object.mode or false end
  end
  if not same_topology(proof.topology, topology) then reset_approach(proof, me) end
  proof.topology = topology
  local candidate = proof.active
  proof.active = nil
  if status ~= 'failed' or candidate == nil or proof.failed[candidate] then return end
  proof.failed[candidate], proof.count = true, proof.count + 1
end

  -- Detour for restart anchors; other waypoints are touched only on the route.
return {
    exit = function(m, to)
      local entry = m.data.cat_waypoint_entry
      if entry and entry.layout and (to == 'portal_heal' or to == 'save_exit')
        and m.data.wp_resume == 'farm' and m.data.wp_spawn and not m.data.boss_supply_stage
        and game.me().area == CATACOMBS_2 then
        -- A portal can return through 'decide' with this floor's original
        -- entry quote still live. Update both the quote and the next game.
        entry.interrupted = true
        set_flag('interrupted_catacombs', entry.layout)
        print('waypoint: interrupted Catacombs detour ' .. entry.layout .. ' by ' .. to)
      end
      MOVEMENT.retire(m, 'activate_waypoint', to)
      m.data.wp_approach = nil
    end,
    enter = function(m)
      players(m, 1)
      m.data.wp_since = now()
      local me = game.me()
      m.data.wp_timeout, m.data.wp_budget = m.data.wp_budget or waypoint_budget(me), nil
      if WAYPOINT_ANCHORS[me.area] or recovery_anchor(me) then m.data.wp_spawn = waypoint_spawn(me.area) end
      m.data.wp_mover, m.data.wp_try = move.new({async_routes = m.travel_deadline and map.begin_path ~= nil,
        purpose = 'waypoint:walk'}), 0
      m.data.wp_click, m.data.wp_near_at, m.data.wp_seen_at, m.data.wp_report_at = nil, nil, nil, nil
      m.data.wp_fill, m.data.wp_filled, m.data.wp_absent_since = nil, nil, nil
      local proof = build.prove_waypoint_approach and {} or nil
      if proof then reset_approach(proof, me) end
      m.data.wp_approach = proof
    end,
    tick = function(m)
      if m.data.panel_close and not MOVEMENT.pending(m) then return RAVEN.close(m) end
      local me = game.me()
      -- (The click is stepped until it has seen its own proof: that is where
      -- its outcome is logged and counted.)
      local clicked, click_why
      if m.data.wp_click then clicked, click_why = m.data.wp_click:tick() end
      if game.ui('waypoint') then
        local history = game.waypoints()
        if history and history[me.area] then
          set_flag('wp.' .. me.area, true)
          if build.boss_waypoint_shop and me.area == CATACOMBS_2 and history[TOWN] and not wp_refused[TOWN]
            and m.data.wp_resume == 'farm' and not m.data.boss_supply_stage and progressing(me) then
            local deficit = PROGRESS.supply_deficit()
            if deficit > 0 and stock.gold(me) >= deficit then
              m.data.wp_resume, m.data.waypoint_to, m.data.town_done = nil, TOWN, nil
              m.data.wp_open_ride = true
              visit = new_visit()
              return 'take_waypoint', 'restock before Andariel using the open Catacombs waypoint'
            end
          end
        end
        local to, why = finish_waypoint(m, 'waypoint activated in ' .. game.level_name(me.area))
        return RAVEN.close(m, to, why, 'waypoint')
      end
      if m.data.wp_click then
        if clicked == 'failed' then
          m.data.wp_click = nil
          m.data.no_wp, m.data.wp_refused = me.area, me.area
          return finish_waypoint(m, 'the waypoint would not open: ' .. tostring(click_why))
        end
        return -- an issued click owns its reply/execution budget across the approach deadline
      end
      local mover_, proof = m.data.wp_mover, m.data.wp_approach
      local spawn = m.data.wp_spawn
      local timeout = m.data.wp_timeout or OPTIONAL_WAYPOINT_MS
      local expired = not spawn or now() - m.data.wp_since > timeout
      local owns_object = proof and mover_:owns_object()
      if expired and not owns_object then
        m.data.no_wp = me.area
        return finish_waypoint(m, 'waypoint not reached in ' .. timeout / 1000 .. ' s')
      end
      if proof and world.distance(me, proof) >= WAYPOINT.stand then reset_approach(proof, me) end
      if not expired and reflexes(me, opening_sight(me), true, OPENING.only(m, me)) then return end
      if owns_object then
        mover_.route_deadline = m.travel_deadline
        mover_:tick()
        return -- settle the door or break action before retiring its path
      end
      -- When the client is sent the waypoint's object, against when she came
      -- to where the map puts it: measured into the log each time, because
      -- the verdict below ("not seen") has been wrong (see the known issues).
      local objects = game.units('object')
      local wp = world.nearest(objects, me, function(o) return o.waypoint end)
      if not m.data.wp_near_at and world.distance(me, spawn) <= WAYPOINT.near then m.data.wp_near_at = now() end
      if wp and not m.data.wp_seen_at then
        m.data.wp_seen_at = now()
        print(string.format('waypoint: the client holds its object (class %s at (%d,%d), mode %s), %.1f from her and %.1f from where the map puts it, %s',
          tostring(wp.class_id), wp.x, wp.y, tostring(wp.mode), world.distance(me, wp), world.distance(wp, spawn),
          m.data.wp_near_at and string.format('%d ms after she came within %d subtiles of that spot', now() - m.data.wp_near_at, WAYPOINT.near)
            or 'before she was near that spot'))
      end
      -- Near the spot and the client still without the object: what it does
      -- hold, once a second, for whoever reads the log (see the known issues:
      -- she has stood beside the spot with no object of any kind near her).
      if not wp and m.data.wp_near_at and now() - (m.data.wp_report_at or 0) >= 1000 then
        m.data.wp_report_at = now()
        local held, near, nearest = 0, 0, nil
        for _, object in ipairs(game.units('object')) do
          held = held + 1
          if object.x then
            local d = world.distance(me, object)
            if d <= 60 then near = near + 1 end
            if not nearest or d < nearest then nearest = d end
          end
        end
        local asked, rx, ry, rw, rh = pcall(map.current_room)
        print(string.format('waypoint: not held yet %d ms after she came near: she at (%.1f,%.1f), %.1f from the spot, in room %s; the client holds %d objects, %d within 60 subtiles, the nearest %s',
          now() - m.data.wp_near_at, me.x, me.y, world.distance(me, spawn),
          asked and type(rx) == 'number' and string.format('(%d,%d) %dx%d', rx, ry, rw, rh)
            or asked and type(rx) == 'table' and string.format('(%s,%s) %sx%s', tostring(rx.x), tostring(rx.y), tostring(rx.width), tostring(rx.height)) or 'unknown',
          held, near, nearest and string.format('%.1f away', nearest) or 'none'))
      end
      -- The click, proved (WAYPOINT.click): the panel opens, above, or it failed.
      local click = m.data.wp_click
      local beside = wp and world.distance(me, wp) <= WAYPOINT.beside and map.line_of_sight(me.x, me.y, wp.x, wp.y)
      -- A missile ray can pass a closed door in the Jail. The click's native
      -- approach stops there. Keep the mover and its door receipt until clear.
      if proof and beside and move.closed_door_ahead(me, wp, nil, objects) then beside = false end
      if not click and beside and act.ready() then
        local route = MOVEMENT.route(m, 'activate_waypoint')
        if route then route:stop() end
        click = WAYPOINT.click(wp)
        m.data.wp_click = click
        clicked, click_why = click:tick()
      end
      if click then
        if clicked == 'failed' then
          m.data.wp_click = nil
          m.data.no_wp, m.data.wp_refused = me.area, me.area -- the action has already exhausted its click budget
          return finish_waypoint(m, 'the waypoint would not open: ' .. tostring(click_why))
        end
        return
      end
      -- A waypoint's room that the server has shown and not yet filled
      -- (lib/roomsetup: the cause, and what was seen of it): she steps into a
      -- room beside one the server has not made, which has it fill every room
      -- that is waiting, and comes back. Asked once; proved by the room's
      -- objects. Until 2026-11-15 this was the waypoint that "is not there".
      local fill = m.data.wp_fill
      if fill then
        local filled, fill_why = fill:tick()
        if filled == 'pending' then return end
        m.data.wp_fill, m.data.wp_filled, m.data.wp_since, m.data.wp_absent_since = nil, filled, now(), nil
        if filled == 'failed' then
          m.data.no_wp = me.area -- for this game: its room could not be had filled
          require('lib.netlog').report('waypoint', spawn)
          return finish_waypoint(m, 'the waypoint room was not filled: ' .. tostring(fill_why))
        end
        return
      end
      -- Standing where the map places it without the game showing one.
      if world.distance(me, spawn) <= WAYPOINT_ABSENT_REACH and not world.nearest(game.units('object'), me,
        function(o) return o.waypoint end) then
        local roomsetup = require('lib.roomsetup')
        if not m.data.wp_filled and roomsetup.unfilled(spawn) then
          local route = MOVEMENT.route(m, 'activate_waypoint')
          if route then route:stop() end
          m.data.wp_fill = roomsetup.new(spawn)
          m.data.wp_fill:tick()
          return
        end
        m.data.wp_absent_since = m.data.wp_absent_since or now()
        if now() - m.data.wp_absent_since > WAYPOINT_ABSENT_MS then
          m.data.no_wp = me.area
          set_flag('no_wp.' .. me.area, true)
          -- What she saw, for whoever reads the log: the room is filled and
          -- holds no waypoint, which has no known cause (the maintainer,
          -- 2026-11-15: "I doubt that the waypoint didn't spawn... or that
          -- some other bug occurred": every case looked into so far was a
          -- room not yet filled, which is dealt with above).
          print(string.format('waypoint: none seen from (%.1f,%.1f), %.1f from where the map puts it (%d,%d)',
            me.x, me.y, world.distance(me, spawn), spawn.x, spawn.y))
          for _, preset in ipairs(map.presets(me.area)) do
            local info = preset.type == 'object' and game.object_info(preset.class_id)
            if info and info.waypoint then
              print(string.format('waypoint:   the map lists one (class %s) at (%d,%d), %.1f away', tostring(preset.class_id),
                preset.x, preset.y, world.distance(me, preset)))
            end
          end
          local seen = 0
          for _, object in ipairs(game.units('object')) do
            if object.x and world.distance(me, object) <= 40 then
              seen = seen + 1
              if seen <= 24 then
                print(string.format('waypoint:   the client holds %s (class %s, mode %s%s) at (%d,%d), %.1f away', tostring(object.name),
                  tostring(object.class_id), tostring(object.mode), object.waypoint and ', a waypoint' or '', object.x, object.y,
                  world.distance(me, object)))
              end
            end
          end
          print(string.format('waypoint:   %d objects within 40 subtiles of her', seen))
          -- And what the map lists there: with objects listed and none held,
          -- the client is without this ground's objects, whatever they are.
          local listed = 0
          for _, preset in ipairs(map.presets(me.area)) do
            if preset.type == 'object' and world.distance(me, preset) <= 40 then listed = listed + 1 end
          end
          print(string.format('waypoint:   the map lists %d objects within 40 subtiles of her; the client holds %d objects in all',
            listed, #game.units('object')))
          -- And what the server sent about that room: never shown, shown
          -- without the waypoint, or the waypoint made and taken back.
          require('lib.netlog').report('waypoint', spawn)
          return finish_waypoint(m, string.format('no waypoint at its map position (%d,%d)', spawn.x, spawn.y))
        end
      else
        m.data.wp_absent_since = nil
      end
      mover_.route_deadline = m.travel_deadline
      if mover_.status ~= 'moving' then
        if proof then
          note_approach_result(proof, me, objects, mover_.status)
          if proof.count == APPROACH_CANDIDATES then
            if beside or m.data.wp_absent_since then return end -- wait for the click or the existing absence proof
            m.data.no_wp = me.area
            m.data.wp_approach_blocked = m.data.wp_approach_blocked or {}
            m.data.wp_approach_blocked[me.area] = true
            return finish_waypoint(m, 'all waypoint approaches failed without progress or an observed object change')
          end
        end
        if mover_.status == 'failed' and not m.data.wp_logged then
          m.data.wp_logged = true
          print(string.format('activate_waypoint: no way to the waypoint at (%d,%d) from (%.0f,%.0f): %s',
            spawn.x, spawn.y, me.x, me.y, tostring(mover_.reason)))
        end
        -- Try the spawn, then spots in a ring around it.
        local try = m.data.wp_try
        local angle = try * math.pi / 4
        local radius = try == 0 and 0 or 8
        m.data.wp_try = (try + 1) % APPROACH_CANDIDATES
        if proof then proof.active = try end
        mover_:to(spawn.x + math.cos(angle) * radius, spawn.y + math.sin(angle) * radius)
      end
      mover_:tick()
    end,
}
end
