-- The `retreat` state.
--
-- Ported from game/act1.lua (lines 5214-5259) as it stood on 2026-11-23, without change of
-- behaviour (scripts/pilot/ADAPTER.md). The code runs with the pilot's state
-- table as its environment (pilot/state.lua): a name that was a chunk-level local
-- of act1 is a field of that table, shared by every pilot module.
return function(P)
setfenv(1, P)
return {
    exit = function() trip:release_plan(true) end,
    enter = function(m)
      players(m, 1)
      -- Keep the original deadline if the stall watchdog replans this walk.
      m.data.retreat_started = m.data.retreat_started or now()
      m.data.retreat_den = m.data.retreat_den or (game.me().area == DEN and not quest_done(QUEST_DEN))
      trip:to(TOWN)
    end,
    tick = function(m)
      local me = game.me()
      if me.in_town then
        m.data.retreat_started, m.data.retreat_den, m.data.town_done = nil, nil, nil
        m.data.retreat_replanned = nil
        return 'decide', 'back in town'
      end
      -- The cleared Den ends the game (see the clear state), whatever she was
      -- doing when its last monster fell: hurt and out of potions she had
      -- turned for home a moment before the credit, and walked all the way.
      if me.area == DEN and quest_done(QUEST_DEN) and build.den_marker and known_waypoints()[COLD_PLAINS] then
        m.data.retreat_started, m.data.retreat_den, m.data.retreat_replanned = nil, nil, nil
        return 'save_exit', 'Den of Evil cleared; a new game starts in town with the Cold Plains waypoint'
      end
      -- A level gained on the way refills life and mana: the reason to walk home is gone.
      if me.life >= me.max_life * RECOVERED_LIFE and (me.max_mana or 0) > 0 and me.mana >= me.max_mana * RECOVERED_MANA then
        m.data.retreat_started, m.data.retreat_den, m.data.retreat_replanned = nil, nil, nil
        return 'decide', 'recovered on the way to town'
      end
      if now() - m.data.retreat_started >= (m.data.retreat_den and DEN_RETREAT_MS or RETREAT_MS) then
        return 'save_exit', 'walk to town timed out'
      end
      -- Fight whatever blocks or chases us; otherwise keep walking.
      if combat:threat(me, 6) then
        combat:fight(me, 6)
        return
      end
      if trip:tick() == 'failed' then
        -- Leaving the game from the Den resets its clear: plan the walk once more first.
        print('retreat: walk failed (' .. tostring(trip.reason) .. ')')
        if m.data.retreat_replanned then return 'save_exit', 'walk to town failed' end
        m.data.retreat_replanned = true
        map.invalidate()
        trip:to(TOWN)
      end
    end,
}
end
