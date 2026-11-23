-- The `clear` state.
--
-- Ported from game/act1.lua (lines 4519-4584) as it stood on 2026-11-23, without change of
-- behaviour (scripts/pilot/ADAPTER.md). The code runs with the pilot's state
-- table as its environment (pilot/state.lua): a name that was a chunk-level local
-- of act1 is a field of that table, shared by every pilot module.
return function(P)
setfenv(1, P)
return {
    enter = function(m) explorer = game.me().area == DEN and DEN_PACK.explorer(m) or explore.new(game.me().area) end,
    tick = function(m)
      local me = game.me()
      if me.area ~= DEN then return 'decide' end
      if quest_done(QUEST_DEN) then
        print(string.format('Den of Evil cleared (level %d, %d kills)', me.level, combat.kills))
        -- With the Cold Plains waypoint a new game is the way home and on:
        -- it starts beside Akara and the shop, and nothing is walked twice.
        if build.den_marker and known_waypoints()[COLD_PLAINS] then
          return 'save_exit', 'Den of Evil cleared; a new game starts in town with the Cold Plains waypoint'
        end
        if services.portal_scrolls() > 0 then
          m.data.portal_town_only = true
          return 'portal_heal', 'portal to Akara for the reward'
        end
        trip:to(TOWN)
        return 'travel', 'back to Akara for the reward'
      end
      local held = DEN_PACK.note(m, me)
      local pack = m.data.den_pack
      if reflexes(me, CLEAR_SIGHT, nil, DEN_PACK.only(m, me)) then return end
      -- Hers, and out of sight: she walks back to where it was. The search
      -- has seen that ground already and the client holds no monster so far
      -- off: left to the search, with a pool refilled at a distance, she
      -- toured the last scraps of the Den for four minutes until the game
      -- was given up for want of gain.
      if pack and not held and not pack.gone and pack.x and not pack.unreachable
        and world.distance(me, pack) > pack.radius then
        local walk = m.data.pack_mover or move.new({purpose = 'hunt:den pack'})
        m.data.pack_mover = walk
        if walk.status ~= 'moving' then
          if walk.status == 'failed' then
            pack.walk_fails = (pack.walk_fails or 0) + 1
            if pack.walk_fails >= 3 then pack.unreachable = true end -- the search may yet come upon it
            map.invalidate()
          end
          if not pack.unreachable then
            print(string.format('den: back to the elite pack at (%.0f,%.0f), %.0f off', pack.x, pack.y, world.distance(me, pack)))
            walk:to(pack.x, pack.y)
          end
        end
        if not pack.unreachable then
          walk:tick()
          return
        end
      end
      if explorer:tick(me, bot.explore_deadline) ~= 'done' then return end
      if held then
        -- Nothing else is left: the pack is next, with what she has (see
        -- DEN_PACK). (A portal to the healer in its place was tried for one
        -- batch and withdrawn on the maintainer's word: "I never portal to
        -- town just to refill mana... I'd rather melee with my staff and
        -- save a couple potions for elite packs".)
        pack.last, pack.held, m.data.den_rest_done = true, false, true
        print(string.format('den: the rest is searched; the elite pack is next, with what she has (%d of %d mana)',
          me.mana, me.max_mana))
        explorer = DEN_PACK.explorer(m)
      elseif not explorer:cleanup() then
        -- Only quest credit proves the Den cleared; revisit after exhaustive search.
        explorer = DEN_PACK.explorer(m, true)
        explorer:cleanup()
      end
    end,
}
end
