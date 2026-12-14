-- The `farm` state.
--
-- Ported from game/act1.lua (lines 4587-4931) as it stood on 2026-11-23, without change of
-- behaviour (scripts/pilot/ADAPTER.md). The code runs with the pilot's state
-- table as its environment (pilot/state.lua): a name that was a chunk-level local
-- of act1 is a field of that table, shared by every pilot module.
return function(P)
setfenv(1, P)
return {
    exit = function(m, to)
      if build.price_catacombs_walk then PROGRESS.cancel_catacombs_quote(m) end
      if POTION_KITE then POTION_KITE:reset('farm_exit') end
      if build.retreat_owner then combat.ordinary_retreat = nil end
      local staging = m.data.boss_supply_stage
      trip:release_plan(true, to == 'gear' and m.data.gear_change and (staging and staging.farm or m.data.objective))
      bot.farm_attempt_trace.exit(m, to)
    end,
    enter = function(m, from)
      if build.retreat_owner then combat.ordinary_retreat = nil end
      players(m, 1)
      local me = game.me()
      m.data.spent = m.data.spent or {}
      local hops = leveling.hops_from(me.area)
      local staging = m.data.boss_supply_stage
      if build.defer_catacombs_waypoint and (me.in_town or staging) then m.data.cat_waypoint_deferred = nil end
      if build.value_catacombs_detour and (me.in_town or staging or from == 'take_waypoint'
        or (from == 'portal_heal' and m.data.visit_done)) then m.data.cat_waypoint_entry = nil end
      local goal = staging and staging.farm or build.follow_pay and quest_done(QUEST_DEN) and objective(m, me)
      if goal then
        -- The objective is decided; this state only carries it out.
        local area = goal.area
        -- On foot or by its waypoint: by where she stands now, not where she
        -- stood when the objective was made. Made in the Tower, it said
        -- "walk"; sent to town from there with the portal judged unsafe, she
        -- then walked from the camp through five levels with the Black
        -- Marsh waypoint in her pocket.
        local via = PROGRESS.farm_waypoint(me.in_town, hops[area], goal.via, goal.via and leveling.hops_from(goal.via)[area])
        m.data.farm_via = via and { [area] = via } or nil
        m.data.farm_commit = { area = area, mode = 'xp' }
        m.data.farm_area, explorer = area, nil
        m.data.farm_supply, m.data.farm_gain_at = nil, nil
        m.data.farm_wp_walk, m.data.farm_portal_tried = nil, nil
        if via and not me.in_town and hops[area] and known_waypoints()[via] then
          local onward = leveling.hops_from(via)[area] or math.huge
          local best, best_cost = nil, hops[area]
          for wp in pairs(known_waypoints()) do
            local cost = (hops[wp] or math.huge) + 1 + onward
            if wp ~= via and wp ~= TOWN and cost + 2 <= best_cost then best, best_cost = wp, cost end
          end
          m.data.farm_wp_walk = best
        end
        if area ~= me.area then
          trip:to(area, not goal.progress and goal or nil)
        else
          trip:discard_leg_resume()
        end
        if CIRCUIT then CIRCUIT.entered(m) end -- (arm tower1011: pilot/circuit_driver.lua)
        return
      end
      trip:discard_leg_resume()
      -- No area is given anything beyond what it pays (the maintainer's
      -- rule): a third added for lying on the route put the Blood Moor above
      -- the crypts for a level-3 sorceress.
      local candidates = {}
      -- With no mana reserve, recover where the cheap staff fallback can fight.
      local dry = flag('gold_farm') and supplies(me, true) < SUPPLY_LOW
      m.data.farm_via = nil
      if flag('gold_farm') then
        candidates, m.data.farm_via = gold_farms(me, dry and math.max(GOLD_FARM_BELOW, me.level - 2) or nil)
      end
      if #candidates == 0 then
        -- Anywhere a known waypoint reaches (one hop past it), plus what is
        -- walkable from here; the planner weighs experience per second.
        candidates, m.data.farm_via = gold_farms(me, -math.max(ENTER_ABOVE, build.enter_gap or 0))
        local listed = {}
        for _, level in ipairs(candidates) do listed[level] = true end
        for level, distance in pairs(hops) do
          if listed[level] then distance = math.huge end
          if distance <= 3 and not NOT_FARMED[level] and level ~= DEN then
            candidates[#candidates + 1] = level
          end
        end
      end
      local xp_stop = not flag('gold_farm') and quest_done(QUEST_DEN)
      local onward
      if xp_stop then
        -- A stop to level: every area is weighed. One that ended in a chicken
        -- at this level is left out.
        local every
        every, m.data.farm_via, onward = all_farms()
        candidates = {}
        for _, level in ipairs(every) do
          if flag('farm_left') ~= level .. ':' .. me.level then candidates[#candidates + 1] = level end
        end
      else
        -- Resource farms stay on the main route; optional crypt/cave detours
        -- cannot repay their travel cost during this Act 1 run.
        local route_levels = { [me.area] = true }
        for _, hop in ipairs(travel.route(TOWN, CATACOMBS_4) or {}) do route_levels[hop.to] = true end
        local on_route = {}
        for _, level in ipairs(candidates) do
          local info = dry and game.level_info(level)
          if route_levels[level] and (not dry or (info and info.monster_level <= 2)) then
            on_route[#on_route + 1] = level
          end
        end
        candidates = on_route
      end
      if not quest_done(QUEST_DEN) then candidates = { 2 } end
      local fallback_candidates = candidates
      local forward_recovery = false
      if flag('gold_farm') and quest_done(QUEST_DEN) and hops[COLD_PLAINS] and not m.data.spent[COLD_PLAINS] then
        for _, level in ipairs(candidates) do
          if level == COLD_PLAINS then
            -- Cold Plains earns supplies on the way forward instead of
            -- sweeping the already traversed Moor for its better XP estimate.
            candidates, forward_recovery = { COLD_PLAINS }, true
            break
          end
        end
      end
      -- Levels reached by a waypoint are a jump away, not the walk the map
      -- shows: after a restart in town the Catacombs counted as fifteen hops
      -- and the Dark Wood, ten monster levels lower, won.
      local to_waypoint = me.in_town and 0 or math.huge
      for wp in pairs(known_waypoints()) do
        if wp ~= TOWN and hops[wp] then to_waypoint = math.min(to_waypoint, hops[wp]) end
      end
      local reach = {}
      for _, level in ipairs(candidates) do
        local wp = m.data.farm_via and m.data.farm_via[level]
        reach[level] = hops[level]
        if onward then
          -- A stop to level: one jump and the walk on from the waypoint.
          if wp then reach[level] = math.min(hops[level] or math.huge, 1 + onward[level]) end
        elseif wp and to_waypoint < math.huge then
          reach[level] = math.min(hops[level] or math.huge, to_waypoint + 1 + (level == wp and 0 or 1))
        end
      end
      local policy = combat.neural
      local power = policy and policy.cast_power and policy.cast_power(combat:known_skills()) or 0
      local options = { candidates = candidates, spent = m.data.spent, hops = reach,
        cast = xp_stop and power > 0 and power or nil,
        context = leveling.context(me,build,power,game.players().configured) }
      local area, why, ranking = leveling.choose(me, build, options)
      if forward_recovery and not area then
        forward_recovery = false
        options.candidates = fallback_candidates
        area, why, ranking = leveling.choose(me, build, options)
      end
      -- Stick with a choice until it is cleared or we are ready to move on;
      -- re-choosing after each waypoint hop let travel cost undo the choice.
      local kept = m.data.farm_commit
      local kept_info = kept and dry and game.level_info(kept.area)
      if kept and kept.mode == (flag('gold_farm') and 'gold' or 'xp') and not m.data.spent[kept.area]
        and not (forward_recovery and kept.area == 2)
        and (not dry or (kept_info and kept_info.monster_level <= 2)) then
        area, why = kept.area, game.level_name(kept.area) .. ' (continuing)'
      end
      m.data.farm_commit = area and { area = area, mode = flag('gold_farm') and 'gold' or 'xp',
        gate = kept and kept.area == area and kept.gate or level_gate } or nil
      m.data.farm_area, explorer = area, nil
      m.data.farm_supply, m.data.farm_gain_at = nil, nil
      -- Out in the field and far from it: walk to a known waypoint first when
      -- that (walk + jump + the walk on from its waypoint) saves two levels.
      m.data.farm_wp_walk, m.data.farm_portal_tried = nil, nil
      local via = area and m.data.farm_via and m.data.farm_via[area]
      if area and via and not me.in_town and hops[area] and known_waypoints()[via] then
        local onward = leveling.hops_from(via)[area] or math.huge
        local best, best_cost = nil, hops[area]
        for wp in pairs(known_waypoints()) do
          local cost = (hops[wp] or math.huge) + 1 + onward
          if wp ~= via and wp ~= TOWN and cost + 2 <= best_cost then best, best_cost = wp, cost end
        end
        m.data.farm_wp_walk = best
      end
      if area then
        print('farming ' .. why .. (ranking and ranking ~= '' and ' (scores: ' .. ranking .. ')' or ''))
        if area ~= me.area then trip:to(area) end
      end
      if CIRCUIT then CIRCUIT.entered(m) end -- (arm tower1011: pilot/circuit_driver.lua)
    end,
    tick = function(m, kite_recovered)
      if CIRCUIT then -- (arm tower1011: pilot/circuit_driver.lua)
        local to, why = CIRCUIT.farm_tick(m)
        if to then return to, why end
      end
      local me = game.me()
      local area = m.data.farm_area
      local staging = m.data.boss_supply_stage
      local cost, scrolls
      if staging then
        cost, scrolls = PROGRESS.supply_deficit()
        if cost == 0 then return 'decide', 'carried reserve ready for Andariel' end
        if staging.farm.level ~= me.level then return 'decide', 'recheck the Andariel supply farm at the new level' end
      end
      local returning = staging and area ~= staging.farm.via and trip.target == staging.farm.via and trip.status == 'moving'
      if me.area == area and not returning then trip:release_plan(true) end
      -- A boss is always fought: on her level the choice of area is over.
      if me.area == CATACOMBS_4 and not quest_done(QUEST_ANDARIEL) then return 'decide', 'on the level of Andariel' end
      if build.refill_during_farm_transit and not staging and area and area ~= me.area then
        local hop, mover = trip.hop, trip.mover
        local crossing = hop and hop.from == me.area and hop.interacted_at
        if not crossing and not (mover and mover.owns_object and mover:owns_object()) and combat:ground_clear(me) then
          local restock, why = travel_restock(m, me)
          if restock then return restock, why end
        end
      end
      local cat_waypoint, cat_nearby
      if build.defer_catacombs_waypoint then cat_waypoint, cat_nearby = PROGRESS.catacombs_waypoint(m, me) end
      if build.price_catacombs_walk and cat_waypoint ~= 'quote' then PROGRESS.cancel_catacombs_quote(m) end
      if cat_waypoint ~= 'quote' and not flag('gold_farm') and select_waypoint(m, me, 'farm', cat_waypoint, cat_nearby) then
        return 'activate_waypoint', 'a waypoint close by that she does not have'
      end
      -- The objective is the planner's to change, not this state's to keep:
      -- when it is another area now (she has become poor, or rich again), go back and ask.
      if not staging and build.follow_pay and quest_done(QUEST_DEN) and area then
        local previous = m.data.objective
        local goal = objective(m, me)
        if goal and goal.area ~= area then return 'decide', 'the objective is now ' .. game.level_name(goal.area) end
        if build.xp_horizon and previous and previous.xp_origin
          and (not goal or goal.refresh or goal.via ~= previous.via) then
          return 'decide', 'the farm quote changed'
        end
        -- Asked here, answered by the planner: a second asking there finds the same.
        local left = m.data.cash_left
        local sell = cash_in(m, me)
        m.data.cash_left = left
        if sell then return 'decide', 'what she carries would pay her way' end
      end
      if not staging and flag('gold_farm') and early_forward_ready(me) then
        set_flag('gold_farm', nil)
        m.data.farm_commit = nil
        return 'decide', 'life, mana and carried reserves ready; resume the main route'
      end
      if not staging and tower_descent_ready(me) then
        m.data.farm_commit = nil
        return 'decide', 'mana available; resume the Tower descent'
      end
      local restock, restock_why
      if not staging then restock, restock_why = recovery_restock(m, me) end
      if restock then return restock, restock_why end
      local destination = not staging and area and game.level_info(area)
      if flag('gold_farm') and supplies(me, true) < SUPPLY_LOW and destination and destination.monster_level > 2 then
        m.data.farm_commit = nil
        return 'decide', 'mana reserve spent; recover within staff range'
      end
      local ready = not staging and (flag('gold_farm') and supplies(me, true) >= recovery_target(me)
        or not flag('gold_farm') and level_ready(me))
      if ready then
        m.data.farm_commit = nil
        return 'decide', 'ready at level ' .. me.level
      end
      if not area then
        return 'save_exit', 'no unspent resource area; refresh the game'
      end
      if not staging and flag('gold_farm') and me.area == area then
        local supply = supplies(me)
        if not m.data.farm_supply or supply > m.data.farm_supply then
          m.data.farm_supply, m.data.farm_gain_at = supply, now()
        end
        if has_vendor_loot() then
          m.data.farm_commit = nil
          local route = travel.route(me.area, TOWN)
          if route and #route > 1 then return 'save_exit', 'sell recovery loot; town is far' end
          return 'retreat', 'sell recovery loot and restock'
        end
        if now() - m.data.farm_gain_at >= FARM_DRY_MS then
          m.data.spent[area], m.data.farm_commit = true, nil
          set_flag('farm_dry', true) -- survives the new game: do not come back for more of nothing
          if recovery_anchor(me) and known_waypoints()[COLD_PLAINS] then
            return 'save_exit', 'Cold Plains yielded no extra mana reserve for 90 s; refresh via its waypoint'
          end
          return 'decide', 'resource farm yielded no extra mana reserve for 90 s'
        end
      end
      if flag('gold_farm') and me.area == area and recovery_anchor(me) and select_waypoint(m, me, 'farm') then
        return 'activate_waypoint', 'activate the Cold Plains recovery anchor'
      end
      if me.area == area and not explorer then
        -- What is kept off on the way is kept off while searching too.
        -- Routes go around what is dangerous; nothing is sought on any ground kept off.
        explorer = explore.new(area, nil, solid_zones, avoid_zones)
        explorer.forward = true -- levelling: what is behind her is left behind (lib/explore)
        -- What is not worth fighting is not worth walking up to.
        explorer.accept = function(unit) return worth(game.me(), unit) end
      end
      -- Packs are judged on the way as much as on arrival: this state is how
      -- she gets everywhere now, and with the judging left to the arrival
      -- she walked down the stairs of the Underground Passage into seven
      -- archers and an elite pack, twice through her own portal as well.
      if me.area ~= area then replan_around(me) else note_packs(me) end
      -- Once a recovery can pay for the reserve, stop pursuing distant
      -- packs. The trip home still has to deal with nearby threats.
      local funded = build.check_boss_departure and me.area == area and staging and staging.recover
        and (stock.gold(me) >= cost or stock.gold(me) + PROGRESS.sale_value(m, me) >= cost)
      local busy = reflexes(me, me.area == area and not funded and CLEAR_SIGHT or TRAVEL_SIGHT, true)
      local retreat
      if build.retreat_owner then
        if me.area == area then retreat = combat:holds_ordinary_retreat(me)
        elseif not combat.transit_escape then combat.ordinary_retreat = nil end
      end
      if busy then return end
      -- Run strategic search only after every immediate combat response.
      if cat_waypoint == 'quote' then PROGRESS.price_catacombs(m); return end
      if staging then
        local state, why, moving = PROGRESS.stage_refill(m, me, staging, cost, scrolls)
        if state or moving then return state, why end
      end
      -- A native route may briefly cross a neighboring level before reaching its target.
      if cat_waypoint ~= 'owned' and me.area ~= area and explorer and explorer:tick(me, bot.explore_deadline) == 'moving' then
        trip:release_plan(true)
        return
      end
      -- From town, or from a waypoint on the way, a far farm is reached by
      -- its waypoint.
      local via = m.data.farm_via and m.data.farm_via[area]
      local goal = m.data.objective
      if cat_waypoint and goal and via == goal.via then via = nil end -- keep it for town or an unsafe fallback
      if via and me.area ~= area and not known_waypoints()[via] then
        if staging then return 'decide', 'Andariel supply farm waypoint no longer known' end
        -- The waypoint the area hangs on is not hers yet: she goes and gets it.
        if m.data.no_wp == via or flag('no_wp.' .. via) then
          -- That waypoint is not there on this map (see the known issues):
          -- she rides to the known one nearest to it and walks from there.
          -- (The name kept its old value here, so that the lines below sent
          -- her to ride to the very waypoint she had just found missing:
          -- the panel said it was not hers, the planner chose the area
          -- again, and the panel was opened five times a second until the
          -- maintainer, 2026-11-15, could not get the cursor back: "she's
          -- spamming the wp menu right now and won't stop".)
          local start = best_waypoint(via)
          via = start ~= via and start or nil
          m.data.farm_via[area] = via
        elseif me.area == via then
          m.data.wp_spawn, m.data.wp_resume, m.data.wp_budget = waypoint_spawn(via), 'farm', OPENING.waypoint_ms
          return 'activate_waypoint', 'the waypoint that ' .. game.level_name(area) .. ' is reached from'
        else
          -- By the known waypoint nearest to it, when that is nearer than she is.
          local start, left = best_waypoint(via)
          local afoot = travel.route(me.area, via)
          if PROGRESS.acquisition_shortcut(me, start, left, afoot and #afoot) then
            if me.in_town then
              m.data.waypoint_to = start
              return 'take_waypoint', 'waypoint to ' .. game.level_name(start) .. ', on the way to ' .. game.level_name(via)
            end
            if not m.data.farm_portal_tried and services.portal_scrolls() > 0 then
              m.data.farm_portal_tried = true
              m.data.portal_town_only, m.data.portal_passage = true, true
              return 'portal_heal', 'town portal, then on to the ' .. game.level_name(via) .. ' waypoint'
            end
          end
          if trip.status ~= 'moving' or trip.target ~= via then trip:to(via) end
          if AVOID.tick_trip(m, 'farm') == 'failed' then
            m.data.spent[area] = true
            return 'decide', 'cannot reach the ' .. game.level_name(via) .. ' waypoint'
          end
          return
        end
      end
      local wp_walk = m.data.farm_wp_walk
      if via and me.area ~= area and me.area ~= via and (me.in_town or me.area == wp_walk) then
        m.data.farm_wp_walk = nil
        m.data.waypoint_to = via
        return 'take_waypoint', 'waypoint to ' .. game.level_name(via) .. ' for ' .. game.level_name(area)
      end
      if wp_walk and me.area ~= wp_walk and not me.in_town then
        -- A town portal is the short way to a waypoint: the walk back to the
        -- last one is a level or two each time.
        if not m.data.farm_portal_tried and services.portal_scrolls() > 0 then
          m.data.farm_portal_tried = true
          m.data.portal_town_only, m.data.portal_passage = true, true
          return 'portal_heal', 'town portal, then the waypoint for ' .. game.level_name(area)
        end
        if trip.status ~= 'moving' or trip.target ~= wp_walk then trip:to(wp_walk) end
        if AVOID.tick_trip(m, 'farm') == 'failed' then m.data.farm_wp_walk = nil end
        return
      end
      if me.area ~= area then
        if cat_waypoint ~= 'owned' and (trip.status ~= 'moving' or trip.target ~= area) then trip:to(area) end
        if AVOID.tick_trip(m, 'farm') == 'failed' then
          m.data.spent[area] = true
          return 'decide', 'cannot reach ' .. game.level_name(area)
        end
        return
      end
      local goal = not staging and level_ready(me)
      if not staging and flag('gold_farm') then goal = supplies(me, true) >= recovery_target(me) end
      if retreat and not goal then return end -- defer only farm coverage after reflexes
      if kite_recovered and not goal and not staging and not flag('gold_farm') and not bot.town_heals(false, me)
        and stock.gold(me) >= HEALING_POTION_GOLD and stock.healing() == 0 then
        local mover = explorer.mover
        if not mover or not (mover.door or mover.door_mover or (mover.owns_object and mover:owns_object())) then
          return 'save_exit', 'restock healing after potion kite recovery'
        end
      end
      if POTION_KITE and not goal and POTION_KITE:walk(combat, me, explorer, bot.travel_deadline) then return end
      local exhausted = not retreat and explorer:tick(me, bot.explore_deadline) == 'done'
      if goal or exhausted then
        if exhausted then m.data.spent[area] = true end
        m.data.farm_commit = nil
        return 'decide', string.format('%s at level %d', exhausted and 'worthwhile targets exhausted' or 'ready', me.level)
      end
    end,
}
end
