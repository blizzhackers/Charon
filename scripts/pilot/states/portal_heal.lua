-- The `portal_heal` state.
--
-- Ported from game/act1.lua (lines 4933-5212) as it stood on 2026-11-23, without change of
-- behaviour (scripts/pilot/ADAPTER.md). The code runs with the pilot's state
-- table as its environment (pilot/state.lua): a name that was a chunk-level local
-- of act1 is a field of that table, shared by every pilot module.
return function(P)
setfenv(1, P)
local risk = require 'pilot.portal_risk'
local MONASTERY_GATE = 26 -- first indoor approach area before the boss levels
-- act.ready() tests interruption by the right skill. Reading a scroll
-- and clicking a nearby portal use different client paths. Try only an
-- already urgent departure, with the normal request and its own proof.
local function urgent_action(m, me)
  return build.urgent_portal_while_busy and m.data.portal_urgent_at
    and me.alive and not me.in_town and not me.cursor_item and (me.mode == 4 or me.mode == 10)
end
  -- Town portal out of trouble: free heal and restock, then back through our portal.
return {
    enter = function(m, from)
      players(m, 1)
      m.data.portal_mover = move.new({purpose = 'waypoint:portal walk'})
      -- Leaving a boss fight for town is still that fight: the survival rules
      -- go on treating it as one.
      m.data.portal_boss = from == 'andariel' or from == 'countess'
      if from == 'andariel' then visit = new_visit() end -- Use the current Catacombs and progression stock targets.
      m.data.from_area, m.data.visit_done = game.me().area, false
      m.data.portal_revived, m.data.portal_revive_request, m.data.portal_revive_since = nil, nil, nil
      m.data.portal_urgent_at = nil
      m.data.town_portal = nil
      -- The trip's three requests, each proved from the client (lib/action):
      -- the scroll read, the step out through the portal, the step back.
      m.data.portal_read, m.data.portal_out, m.data.portal_back = nil, nil, nil
      m.data.den_reward_talked, m.data.reward = nil, nil
      m.data.portal_return_unsafe, m.data.return_logged = nil, nil
      m.data.portal_landing_clear = nil
      m.data.portal_risk = nil
      m.data.portal_departure, m.data.portal_departure_boss = nil, nil
      m.data.portal_supply_source = from == 'andariel' and store.get('bench.boss_supply_recovery') == true
      m.data.portal_supply_eligible = nil
    end,
    exit = function(m, to) MOVEMENT.retire(m, 'portal_heal', to) end,
    tick = function(m)
      if m.data.portal_back then return PORTAL.reconcile_back(m, game.me()) end
      if m.data.panel_close and not MOVEMENT.pending(m) then return RAVEN.close(m) end
      local me = game.me()
      -- Ours by owner name; the name arrives in a separate message, so until
      -- then a blue portal (class 59) leading back to where we came from counts.
      local function our_portal()
        return world.nearest(game.units('object'), me, function(o)
          if not o.portal then return false end
          if o.owner_name == me.name then return true end
          return o.class_id == 59 and o.owner_name == '' and (not me.in_town or o.destination == m.data.from_area)
        end)
      end
      -- (Each request is stepped until it has seen its own proof: that is
      -- where its outcome is logged and counted.)
      local read, out = m.data.portal_read, m.data.portal_out
      local read_state, read_why, out_state, out_why
      if read then read_state, read_why = read:tick() end
      if out then out_state, out_why = out:tick() end
      if read_state == 'pending' or out_state == 'pending' then return end -- accepted outbound intent owns dispatch
      if now() - (m.data.status_at or 0) > 5000 then
        m.data.status_at = now()
        local portal = our_portal()
        print(string.format('portal_heal: in %s, portal %s, life %.0f/%.0f, visit %s, just portaled %s',
          game.level_name(me.area),
          portal and string.format('%.1f away (mode %d)', world.distance(me, portal), portal.mode) or 'not seen',
          me.life, me.max_life, tostring(m.data.visit_done), tostring(PORTAL.just_crossed(me))))
      end
      if me.in_town then
        m.data.portal_urgent_at = nil
        -- A deferred approach leaves time for hostiles to move onto the field portal.
        if build.boss_landing_progress and m.data.portal_landing_clear
          and (out_state ~= 'done' or out.sends ~= 1 or out.frames ~= 1) then
          m.data.portal_landing_clear = nil
        end
        if m.data.portal_risk and (out_state ~= 'done' or out.sends ~= 1 or out.frames ~= 1) then
          m.data.portal_risk = nil
        end
        -- Remember where our portal stands: the client only knows units near
        -- the player, and the visit takes us out of its range.
        local seen = our_portal()
        if seen then
          -- A walk already in flight can cross a border before the scroll opens.
          -- Trust a changed origin only when our town end agrees with the field
          -- end used for the completed crossing. An unexpected return still fails.
          if out_state == 'done' and out.departure_area and out.departure_area ~= m.data.from_area
            and seen.owner_name == me.name and seen.destination == out.departure_area then
            print(string.format('portal_heal: return area %d -> %d confirmed on both sides',
              m.data.from_area, out.departure_area))
            m.data.from_area = out.departure_area
          end
          m.data.town_portal = { x = seen.x, y = seen.y }
          set_flag('portal_x', seen.x)
          set_flag('portal_y', seen.y)
        end
        -- Quest rewards require the NPC interaction even when no shopping or
        -- healing is needed; a stash-only service visit can skip Akara.
        -- (A portal taken only as the way to a waypoint has nothing to ask of Akara.)
        if m.data.portal_town_only and not m.data.portal_passage and not m.data.den_reward_talked then
          local status, why = RAVEN.reward(m, QUEST_DEN, 'Akara')
          if status == 'failed' then return 'save_exit', why end
          if status == 'done' then m.data.den_reward_talked = true end
          return
        end
        if not m.data.visit_done then
          -- Tick the visit to the end: its last steps close the shop properly.
          if visit:tick(me) ~= 'done' then return end
          visit = new_visit()
          m.data.visit_done = true
        end
        -- Her Rogue is brought back on every visit to town, not only where a
        -- game begins (the maintainer, 2026-11-15: "she's not checking to
        -- resurrect merc every time she restocks?"). After the restock, out
        -- of what is left above the next one.
        if build.hireling and not m.data.portal_revived then
          local fallen = town.dead_mercenary()
          m.data.portal_revive_since = m.data.portal_revive_since or now()
          if m.data.portal_revive_request then
            local status, why = m.data.portal_revive_request:tick()
            if status == 'pending' then return end
            print('portal_heal: ' .. (status == 'done' and 'the Rogue is back' or 'Kashya did not bring the Rogue back (' .. tostring(why) .. ')'))
            m.data.portal_revived = true
            return RAVEN.close(m)
          elseif not fallen or RAVEN.liquid(me) < fallen.cost or now() - m.data.portal_revive_since > 20000 then
            if m.data.portal_revive_since and now() - m.data.portal_revive_since > 20000 then
              print('portal_heal: Kashya not reached')
            end
            m.data.portal_revived = true
            return RAVEN.close(m)
          else
            local kashya = visit:talk(me, 'Kashya')
            if kashya then
              print(string.format('portal_heal: Kashya, for the Rogue (%d gold)', fallen.cost))
              m.data.portal_revive_request = RAVEN.recruit(kashya)
              m.data.portal_revive_request:tick()
            end
            return
          end
        end
        if m.data.portal_sell then
          -- Sold. If where she was is still where she belongs, she goes
          -- back through the portal; only with somewhere else to be does
          -- the trip end in town. (Ending there always, she left the Crypt
          -- seventeen seconds after reaching it and had it to walk to again.)
          m.data.portal_sell = nil
          local goal = build.follow_pay and objective(m, me)
          if PROGRESS.return_after_sale(goal, m.data.from_area) then
            m.data.portal_town_only, m.data.portal_passage = nil, nil
          end
        end
        if m.data.portal_town_only then
          m.data.portal_town_only, m.data.portal_passage = nil, nil
          m.data.town_done = true
          return 'decide', 'quest return and restock complete'
        end
        if m.data.portal_supply_eligible and out_state == 'done' and out.sends > 0 then
          if game.ui('npc_menu') or game.ui('npc_shop') or game.ui('waypoint') or game.ui('stash')
            or game.ui('inventory') or game.ui('escape_menu') or me.cursor_item then return end
          local state, why = PORTAL.stage_boss_supplies(m, game.me())
          if state then return state, why end
          m.data.portal_supply_eligible = nil
        end
        local origin = game.level_info(m.data.from_area)
        local reserve = flag('gold_farm') and recovery_target(me, m.data.from_area) or SUPPLY_LOW
        -- A build that does not farm gold goes back through its portal with
        -- what the visit could buy: giving the portal up cost the whole walk
        -- from the last waypoint, again and again.
        if build.gold_farm ~= false and supplies(me, true) < reserve and m.data.from_area ~= 2 and m.data.from_area ~= DEN
          and (not origin or origin.monster_level > 2) then
          if supplies(me) >= reserve then
            return 'save_exit', 'mana purchase failed despite funds; reset town services'
          end
          m.data.town_done = true
          if not flag('farm_dry') then set_flag('gold_farm', true) end
          return 'decide', 'mana restock short; recover supplies in an easy area'
        end
        -- A waypoint beats an unsafe portal only when it lands next door: from
        -- farther back the walk costs minutes, and we return healed and stocked.
        local waypoint, hops_left, short_return, priced
        local boss_company = m.data.portal_boss and (m.data.portal_crowd or 0) >= BOSS_CROWD
        local unsafe_boss_landing = build.boss_unsafe_return and m.data.portal_boss
          and m.data.from_area == CATACOMBS_4 and m.data.portal_return_unsafe
        local prior, current = m.data.short_boss_return_damage, m.data.portal_departure_boss
        local progressed = build.boss_landing_progress and prior and current
          and prior.id == current.id and current.life < prior.life
        if m.data.portal_return_unsafe or boss_company then waypoint, hops_left = best_waypoint(m.data.from_area) end
        if waypoint and hops_left <= ((boss_company or unsafe_boss_landing) and BOSS_RETURN_HOPS or UNSAFE_RETURN_HOPS) then
          -- Repeat a clear landing only while it buys damage on the same boss.
          short_return = build.clear_boss_return and boss_company and m.data.from_area == CATACOMBS_4
            and m.data.portal_landing_clear and not m.data.portal_return_unsafe
            and (not m.data.short_boss_return_used or progressed)
          if not short_return and boss_company and m.data.portal_risk then
            priced = risk.can_return(m.data.portal_risk, m.data.last_boss_landing, me, CHICKEN_CROWDED)
              and stock.healing() > 0 and emergency_scrolls() > 0
          end
          if not short_return and not priced then
            local goal = m.data.objective
            if build.stage_unsafe_progress_return and m.data.portal_return_unsafe and not m.data.portal_boss
              and m.data.from_area ~= CATACOMBS_4 and goal and goal.progress and goal.area == CATACOMBS_4
              and progressing(me) and out_state == 'done' and out.sends > 0 then
              if game.ui('npc_menu') or game.ui('npc_shop') or game.ui('waypoint') or game.ui('stash')
                or game.ui('inventory') or game.ui('escape_menu') or me.cursor_item then return end
              local state = PORTAL.stage_boss_supplies(m, me)
              if state then return state, 'unsafe route return without the carried reserve; stage for Andariel' end
            end
            print(string.format('portal_heal: %s; resume via waypoint %s; departure %s; life %.0f/%.0f',
              boss_company and string.format('boss fight left with %d of her company in sight', m.data.portal_crowd)
                or 'unsafe return',
              game.level_name(waypoint), m.data.portal_departure, me.life, me.max_life))
            if out_state == 'done' and out.sends > 0 and out.route_site and out.route_site.area == m.data.from_area then
              AVOID.remember_return(me, out.route_site)
              out.route_site = nil
            end
            m.data.town_done = true
            return 'decide', 'unsafe portal return; resume via waypoint in this game'
          end
        end
        if not m.data.return_logged then
          print(string.format('portal_heal: return via portal (%s); departure %s; life %.0f/%.0f',
            m.data.portal_return_unsafe and 'unsafe, no progression waypoint' or 'departure clear',
            tostring(m.data.portal_departure), me.life, me.max_life))
          m.data.return_logged = true
        end
        -- Healed and restocked: back through our portal to where we were, the
        -- step proved (PORTAL.through). If it will not take her, that is said
        -- with what was seen, and a waypoint gets her most of the way. (Until
        -- 2026-11-15 the portal was clicked every second and a half, by a
        -- hand-built request after three seconds, and given up after ten.)
        local portal = our_portal()
        if not portal then
          local spot = m.data.town_portal
          if not spot then return 'decide', 'no portal back; walking' end
          -- Walk back to where it stood until it is in view again.
          if world.distance(me, spot) < 3 then
            m.data.town_portal = nil
            return 'decide', 'portal is gone; walking'
          end
          local walk = m.data.portal_mover
          local status = walk:follow(spot.x, spot.y)
          if status == 'arrived' then
            return 'decide', 'no way back to where her portal stood: route ended before reaching the remembered location'
          elseif status == 'failed' then
            return 'decide', 'no way back to where her portal stood: ' .. tostring(walk.reason)
          end
          return
        end
        if (priced or short_return and build.boss_landing_progress)
          and (portal.owner_name ~= me.name or portal.destination ~= m.data.from_area) then
          m.data.town_done = true
          return 'decide', 'boss portal ownership or destination unconfirmed; resume via waypoint'
        end
        if world.distance(me, portal) > WAYPOINT.beside or not map.line_of_sight(me.x, me.y, portal.x, portal.y) then
          local walk = m.data.portal_mover
          local status = walk:follow(portal.x, portal.y)
          if status == 'arrived' then
            return 'decide', 'no way to her portal in town: route ended before the portal could be used'
          elseif status == 'failed' then
            return 'decide', 'no way to her portal in town: ' .. tostring(walk.reason)
          end
          return
        end
        if not act.ready() then return end -- in the middle of something: asked when she can act
        if PORTAL.wait(m, me, portal) then return end
        m.data.portal_back = PORTAL.through(portal, m.data.from_area)
        if priced then
          m.data.portal_back.landing = m.data.portal_risk
          print(string.format('portal_heal: direct return with company, estimated loss %.1f of %d life before next crossing',
            m.data.portal_risk.loss, me.life))
        end
        if short_return then
          if build.boss_landing_progress then
            m.data.portal_back.boss_return = {damage = current, progressed = progressed}
          else
            m.data.short_boss_return_used = true
            print('portal_heal: clear landing on departure, take the direct boss return')
          end
        end
        return PORTAL.reconcile_back(m, me)
      end
      if me.area == m.data.from_area and m.data.visit_done then
        return 'decide', 'back from town'
      end
      -- The step out, asked for: she is in town (above, on the next tick), or
      -- it failed. A portal that will not take her out of a fight is a new game.
      local function out_failed(why)
        m.data.portal_out = nil
        return 'save_exit', 'her town portal would not take her (' .. tostring(why) .. ')'
      end
      local function read_failed(why)
        m.data.portal_read = nil
        if m.data.portal_urgent_at then return 'save_exit', 'urgent escape: the town portal would not open (' .. tostring(why) .. ')' end
        local home = travel.route(me.area, TOWN)
        if home and #home > 1 then return 'save_exit', 'the town portal would not open (' .. tostring(why) .. '); town is far' end
        return 'retreat', 'the town portal would not open (' .. tostring(why) .. ')'
      end
      if out then
        if out_state == 'failed' then return out_failed(out_why) end
        combat:dodge(me)
        return
      end
      -- The scroll, read: her portal stands, or the reading failed.
      if read then
        if read_state == 'failed' then return read_failed(read_why) end
        m.data.portal_read = nil -- it stands: the step out is next, below
      end
      local portal = our_portal()
      local nearby = portal and world.distance(me, portal) <= 6
      local scroll = not nearby and portal_scroll() or nil
      -- An old portal across the fight costs more life than opening one here.
      if portal and (nearby or not scroll) then
        local busy = not act.ready()
        if busy and not (nearby and urgent_action(m, me)) then
          combat:dodge(me)
          return
        end
        -- Not into the state in which the client will not use a town portal (PORTAL.held).
        if PORTAL.wait(m, me, portal) then
          combat:dodge(me)
          return
        end
        m.data.portal_risk = nil
        if not m.data.portal_town_only then
          local close, elites = 0, 0
          for _, unit in ipairs(combat:monsters()) do
            if world.hostile(unit) and unit.x and world.distance(portal, unit) <= 5
              and map.line_of_sight(portal.x, portal.y, unit.x, unit.y) then
              close = close + 1
              if unit.unique or unit.superunique or unit.champion or unit.boss then elites = elites + 1 end
            end
          end
          combat:observe_missiles(me)
          local fire = not combat:ground_clear(portal)
          local urgent = m.data.portal_urgent_at ~= nil
          local badly_hurt = me.life < me.max_life * RETREAT_LIFE
          m.data.portal_return_unsafe = close >= 2 or fire or (elites > 0 and (urgent or badly_hurt))
          if build.clear_boss_return then
            local lanes = combat.missile_lanes or {}
            m.data.portal_landing_clear = me.area == CATACOMBS_4 and close == 0 and not fire
              and (not build.boss_landing_progress or portal.owner_name == me.name)
              and (#lanes == 0 or map.missile_exposure(lanes, portal.x, portal.y) == 0)
          end
          if m.data.portal_supply_source and me.area == CATACOMBS_4 and urgent then
            m.data.portal_supply_eligible = PORTAL.observe_boss_departure(m, me)
          end
          local company, boss_seen = 0, nil
          for _, unit in ipairs(m.data.portal_boss and combat:hostiles(me, CLEAR_SIGHT) or {}) do
            if unit.id == m.data.boss_id then boss_seen = unit else company = company + 1 end
          end
          m.data.portal_crowd = boss_seen and company or 0
          if build.price_boss_return and me.area == CATACOMBS_4 and m.data.portal_crowd >= BOSS_CROWD then
            m.data.portal_risk = not fire and risk.capture(combat.neural, me, portal, boss_seen,
              combat:monsters(), CLEAR_SIGHT) or nil
          end
          if build.boss_landing_progress and boss_seen and boss_seen.life_percent then
            m.data.portal_departure_boss = {id = boss_seen.id, life = boss_seen.life_percent}
          end
          m.data.portal_departure = string.format('%.1f,%.1f life %.0f/%.0f close %d elite %d fire %s urgent %s badly_hurt %s unsafe %s',
            portal.x, portal.y, me.life, me.max_life, close, elites, tostring(fire), tostring(urgent), tostring(badly_hurt), tostring(m.data.portal_return_unsafe))
          print('portal_heal: outbound ' .. m.data.portal_departure)
        end
        if busy then print('portal_heal: urgent crossing in mode ' .. me.mode) end
        m.data.portal_out = PORTAL.through(portal, TOWN)
        if build.avoid_repeat_returns and m.data.portal_urgent_at and m.data.portal_return_unsafe
          and not m.data.portal_boss and me.difficulty == 0
          and me.area >= MONASTERY_GATE and me.area < CATACOMBS_4 then
          -- Capture the position that forced the retreat, not the portal
          -- object or the place in town where its crossing is confirmed.
          m.data.portal_out.route_site = { game = charon.game_id(), player = me.id, area = me.area, x = me.x, y = me.y }
        end
        if portal.area == me.area and me.area ~= m.data.from_area then
          m.data.portal_out.departure_area = me.area
        end
        out_state, out_why = m.data.portal_out:tick()
        if out_state == 'failed' then return out_failed(out_why) end
        return
      end
      if scroll then
        local busy = not act.ready()
        if busy and not urgent_action(m, me) then
          combat:dodge(me)
          return
        end
        if busy then print('portal_heal: urgent scroll in mode ' .. me.mode) end
        m.data.portal_read = PORTAL.read()
        read_state, read_why = m.data.portal_read:tick()
        if read_state == 'failed' then return read_failed(read_why) end
        return
      end
      if m.data.portal_urgent_at then return 'save_exit', 'urgent escape lost its town portal' end
      -- A walk of several levels only runs into its one-minute limit: a new game is the way home.
      local home = travel.route(me.area, TOWN)
      if home and #home > 1 then return 'save_exit', 'no town portal scroll; town is far' end
      return 'retreat', 'no town portal scroll'
    end,
}
end
