-- The `decide` state.
--
-- Ported from game/act1.lua (lines 3089-3360) as it stood on 2026-11-23, without change of
-- behaviour (scripts/pilot/ADAPTER.md). The code runs with the pilot's state
-- table as its environment (pilot/state.lua): a name that was a chunk-level local
-- of act1 is a field of that table, shared by every pilot module.
-- Changed by hand since: the stop rule's refusals (`-- pilot: the stop rule`; ADAPTER.md
-- section 0). The module is the source now; act1 is the reference.
return function(P)
setfenv(1, P)
return {
    exit = function(_, to) if to ~= 'farm' then trip:discard_leg_resume() end end,
    tick = function(m)
      local me = game.me()
      local cursor_owned = stock.cursor_owned and stock.cursor_owned(me)
      if cursor_owned and me.in_town then
        m.data.cursor_wait = true
        return 'town', 'consumables retain their cursor request'
      end
      -- Her corpse before anything else: it lies where she came in, and she
      -- has nothing on until she has it.
      if flag('corpse_area') and me.in_town then return 'corpse' end
      -- Request a full quest record once before trusting the client's quest bits.
      if not m.data.quests_synced and (me.in_town or m.data.andariel_credit_refresh) then return 'sync_quests' end
      -- Likewise the waypoint list is only current once a waypoint panel has
      -- opened this game (before that it is missing or left over from the last
      -- game): open the town's once per game, unless the goal is next door.
      -- Her points are never reset unasked (the maintainer, 2026-11-15:
      -- "Don't do this automatically. If the spec doesn't match then we
      -- should restart the character. There's no implicit respecs allowed
      -- going forward. Charon makes them infinite, but let's assume the
      -- normal behavior of 'only once'"; "we're going to use respecs at very
      -- specific points... I'll tell you when they need to be used"). A
      -- character whose points have strayed from the build order is not
      -- played on: the run is given up and says so. (The `respec` state
      -- below is for a reset the maintainer asks for; nothing leads to it.)
      -- Until then Akara's reset was taken whenever the points strayed.
      if me.in_town and not m.data.build_checked then
        m.data.build_checked = true
        local off, skill = combat:off_build()
        if off then
          bot.abort(me, tostring(skill) .. ' is off the build order; her points are not reset unasked, a new character is needed')
          return
        end
      end
      -- A Rogue hireling: extra damage, and monsters split their attention.
      -- Hired of Kashya from the build's `hireling` level, when she has the
      -- gold to spare for it, and for a build that says so one who shoots
      -- cold (the maintainer, 2026-11-15: "level until kashya organically
      -- offers a merc without the quest, then hire a cold merc and it's
      -- business as usual"). Not while one lies dead: she is brought back.
      local merc = town.mercenary()
      -- Hiring requires a new game to clear the hire list, which would undo damage to Andariel.
      local can_hire = me.in_town and not m.data.hire_tried
        and not (build.andy_finish and m.data.andariel_supply_damaged)
      if can_hire and (build.hireling or me.class ~= 'sorceress') and (not merc or merc.dead)
        and me.level >= (build.hireling or 8) and not town.dead_mercenary()
        and RAVEN.liquid(me) >= HIRE_MIN_GOLD then
        m.data.hire_cold = build.hireling and true or nil
        return 'hire', build.hireling and 'a Rogue of Kashya, one who shoots cold' or nil
      end
      -- Blood Raven's reward is Kashya's to give: the Rogue.
      local raven = build.blood_raven and game.quest(RAVEN.quest)
      if me.in_town and raven and raven.reward_pending and not raven.completed and not m.data.raven_reward_tried then
        return 'raven_reward', 'Kashya, for Blood Raven'
      end
      -- Dead, she is brought back by Kashya on the next visit to town: in
      -- the first fifteen minutes with her she fell after two and was gone
      -- for the other thirteen.
      -- (One who fell in an earlier game is in no roster: the client has
      -- only that there is one to bring back, and what it costs.)
      local fallen = build.hireling and me.in_town and not m.data.revive_tried and town.dead_mercenary()
      if fallen and RAVEN.liquid(me) >= fallen.cost then
        return 'revive', string.format('Kashya, for the Rogue (%d gold)', fallen.cost)
      end
      -- And a Rogue who shoots fire is changed for one who shoots cold, at
      -- once, with the gold for it.
      if can_hire and build.hireling and merc and not merc.dead
        and RAVEN.cold(merc) == false and (flag('raven_hires') or 0) < RAVEN.hires
        and RAVEN.liquid(me) >= HIRE_MIN_GOLD then
        m.data.hire_cold = true
        return 'hire', 'a Cold Arrow Rogue in place of the Fire Arrow one'
      end
      -- Once per session: the list read then is kept in the store, and every
      -- waypoint activated since is recorded as it happens.
      if me.in_town and not m.data.waypoints_synced and not flag('waypoints_read') then
        local goal = next_goal(me) or CATACOMBS_4
        local route = travel.route(me.area, goal)
        if route and #route > 1 then return 'sync_waypoints' end
      end
      if quest_done(QUEST_ANDARIEL) then return 'done', 'Andariel quest credited' end
      -- One visit per town stay, so a failed sale cannot loop.
      if not me.in_town then m.data.town_done, m.data.revive_tried = nil, nil end
      -- An item left on the cursor (a change cut short, a game left in the
      -- middle of one) is put away before anything else: with her hands
      -- full she can do nothing.
      if not cursor_owned and me.cursor_item and not m.data.stow_failed then
        m.data.gear_change = nil
        return 'gear', 'an item left on the cursor'
      end
      -- Before anything is sold: what is better than what she wears goes on.
      local can_start_gear = not cursor_owned and (me.in_town or act.ready())
      local wear = can_start_gear and gear_plan(m, me)
      if wear and not me.cursor_item and (me.in_town or #combat:hostiles(me, GEAR.quiet) == 0) then
        m.data.gear_change = wear
        local off = {}
        for _, old in ipairs(wear.removes or {}) do off[#off + 1] = tostring(old.name) end
        return 'gear', string.format('%s (quality %s) into slot %d, %s %.1f -> %.1f%s', tostring(wear.item.name),
          tostring(wear.item.quality), wear.slot, tostring(wear.gain), wear.was or 0, wear.becomes or 0,
          #off > 0 and ', taking off ' .. table.concat(off, ' and ') or '')
      end
      -- Her Rogue gets the best of what remains in the pack after the player's change.
      local hers = can_start_gear and RAVEN.wear(m, me)
      if hers then
        m.data.gear_change = hers
        return 'gear', string.format('%s for the Rogue (%s)', tostring(hers.item.name), tostring(hers.gain))
      end
      if me.in_town and not m.data.town_done and visit:needs(me) then return 'town', 'heal and restock' end
      -- With the restock done and gold beyond the next one: the smith's stock, for her, once a game.
      if build.hireling and me.in_town and not m.data.rogue_shopped and merc and not merc.dead
        and RAVEN.liquid(me) >= RAVEN.shop and RAVEN.unfilled(merc) then
        if now() < (m.data.rogue_shop_after or 0) then return end -- (a moment in town, then back to the counter)
        return 'rogue_shop', 'Charsi, for the Rogue'
      end
      -- With the scrolls bought: what she found is read, and weighed on the next asking.
      if me.in_town and not me.cursor_item and services.scrolls('isc') > 0 and #unread(me) > 0 then
        return 'identify', string.format('%d to read', #unread(me))
      end
      for _, unit in ipairs(game.units('player')) do
        -- Our corpse in sight (for example brought to town by save and exit).
        if unit.name == me.name and unit.id ~= me.id then set_flag('corpse_area', me.area) end
      end
      if flag('corpse_area') then return 'corpse' end
      -- The Den's reward is Akara's to give, and a new game starts beside her.
      local den = game.quest(QUEST_DEN)
      if den and den.reward_pending and not den.completed then
        -- Credit can arrive during a gear swap. Resume the clear state's return to Akara.
        if me.area == DEN then return 'clear', 'Den reward pending' end
        if me.in_town and not m.data.den_reward_tried then return 'den_reward', 'Akara, for the Den' end
      end
      local step, step_why = opening(m, me)
      if step then return step, step_why end
      local staging = m.data.boss_supply_stage
      if not staging and me.in_town and flag('progress_supply_recovery') then
        staging = { recover = true }
        m.data.boss_supply_stage, m.data.farm_commit = staging, nil
      end
      if staging then
        if PROGRESS.supply_deficit(staging.recover) == 0 then
          m.data.boss_supply_stage, m.data.farm_commit = nil, nil
          if staging.recover then
            set_flag('progress_supply_recovery', nil)
            if build.check_boss_departure then set_flag('recovery_failed_area', nil) end
            set_flag('dead_end.level', nil)
            set_flag('dead_end.count', nil)
          end
          print('andariel: carried supply reserve restored; resume the boss route')
        else
          if not build.andy_finish then SCOPE.refuse('boss_supply_stage', 'supplies for Andariel') end
          staging.farm = PROGRESS.supply_farm(m, me, staging.farm, staging.recover)
          if not staging.farm then return 'save_exit', 'no unspent boss supply farm via a known waypoint' end
          return 'farm', (staging.recover and 'rebuild the depleted reserve via ' or 'supplies for Andariel via ')
            .. game.level_name(staging.farm.via)
        end
      end
      -- Blood Raven, once she is of the level for it: to the Burial Grounds
      -- like any goal, and the fight is the state's.
      if RAVEN.due(me) then
        SCOPE.refuse('raven', 'Blood Raven') -- pilot: the stop rule
        if me.area == RAVEN.area then return 'raven', 'Blood Raven' end
        if me.in_town then
          local level = best_waypoint(RAVEN.area)
          if level then
            m.data.waypoint_to = level
            return 'take_waypoint', 'waypoint to ' .. game.level_name(level) .. ', for Blood Raven'
          end
        end
        -- On foot only from next door: from farther off she is taken from
        -- town, the next time she is there. (Due at level 6 in a Tower
        -- cellar, she set out to walk back through five levels and left the
        -- game on the stairs.)
        local route = travel.route(me.area, RAVEN.area)
        if route and #route > 0 and #route <= RAVEN.walk then
          trip:to(route[1].to)
          return 'travel', game.level_name(route[1].to) .. ', for Blood Raven'
        end
      end
      if build.follow_pay and quest_done(QUEST_DEN) then
        -- A boss is always fought once she stands on its level.
        if me.area == CATACOMBS_4 then return 'andariel' end
        local goal, trial = objective(m, me, nil, true)
        if goal and goal.progress and me.in_town and not m.data.town_done and visit:needs(me) then
          return 'town', 'stock supplies for Andariel'
        end
        local sell, sell_why = cash_in(m, me)
        if sell then return sell, sell_why end
        if not goal then return 'save_exit', 'nothing left in this game that pays' end
        -- A new game heals her without replacing a single dose. Check
        -- what actually left the shop before committing to the waypoint.
        if build.check_boss_departure and goal.progress and me.in_town and store.get('pilot.autonomous') == true then
          local due, tp, hp, mp = PROGRESS.supply_deficit(true)
          local gold = stock.gold(me)
          if due > gold and (hp == 0 or mp == 0) then
            set_flag('progress_supply_recovery', true)
            m.data.town_done = true
            print(string.format('objective: unfunded departure hp=%d mp=%d tp=%d gold=%d reserve_cost=%d', hp, mp, tp, gold, due))
            return -- the ordinary recovery owner chooses the farm on the next tick
          end
        end
        if goal.refresh then
          m.data.objective = nil
          return 'save_exit', goal.refresh
        end
        if trial then
          local baseline, chosen = trial.baseline, trial.chosen
          if baseline then
            print(string.format('objective: route_time_trial scope=completion_conditioned origin=%d baseline_area=%d baseline_family=%s baseline_via=%s baseline_seconds=%.6f trial_area=%d trial_family=%s trial_via=%s trial_seconds=%.6f comparison=executable baseline_edge_hops=%d baseline_kind_hops=%d trial_edge_hops=%d trial_kind_hops=%d',
              me.area, goal.area, baseline.family, tostring(baseline.via or 'none'), baseline.seconds,
              trial.area, chosen.family, tostring(chosen.via or 'none'), chosen.seconds,
              baseline.edge_hops, baseline.kind_hops, chosen.edge_hops, chosen.kind_hops))
          else
            local q = trial.acquisition
            print(string.format('objective: route_time_trial scope=optimistic_acquisition_sampled_walk origin=%d baseline_area=%d baseline_family=%s baseline_via=%d baseline_measured_walk_s=%.6f baseline_score=%.6f ignored=[%s] ignored_ride_prior_s=%.6f unpriced_walks=%d baseline_edge_hops=%d baseline_kind_hops=%d trial_area=%d trial_family=%s trial_via=%s trial_seconds=%.6f trial_score=%.6f comparison=executable_vs_acquisition',
              me.area, goal.area, q.entry, q.via, q.measured, trial.baseline_score, table.concat(q.ignored, ','),
              q.fixed, q.unpriced, q.directed, q.pooled, trial.area, chosen.family,
              tostring(chosen.via or 'none'), chosen.seconds, trial.score))
          end
          goal.area, goal.via = trial.area, trial.via
          goal.why = game.level_name(goal.area) .. ': completion-conditioned travel trial'
          PROGRESS.show(goal)
        end
        return 'farm', game.level_name(goal.area)
      end
      local optional_tower = build.tower_prep and me.class == 'sorceress' and me.difficulty == 0 and quest_done(QUEST_DEN)
      -- One descent only: the Countess's first drop funds the potions; repeats did not pay.
      if optional_tower and build.tower_prep == 'once' and (flag('tower_cleared') or quest_done(QUEST_TOWER))
        and not flag('tower_prep_done') then
        set_flag('tower_prep_done', true)
        set_flag('tower_prep', nil)
      end
      local tower_prep = false
      if optional_tower and me.level >= TOWER_PREP_START and not flag('tower_prep_done')
        and (flag('tower_prep') or me.area == 6 or known_waypoints()[6] or (me.area >= 20 and me.area <= COUNTESS_CELLAR)) then
        local choice = optional_tower_choice(m, me)
        tower_prep = choice == 'tower'
        if choice == 'progress' and me.area >= 20 and me.area <= COUNTESS_CELLAR then
          return 'save_exit', 'Tower strategy chose the main route; resume from town via waypoint'
        end
      end
      if tower_prep and m.data.countess_done then
        return 'save_exit', 'Tower strategy chose another descent; refresh the cleared Countess'
      end
      if m.data.countess_failed and (not optional_tower or tower_prep) then
        return 'save_exit', 'Countess search exhausted; abandon this attempt'
      end
      if me.area == CATACOMBS_4 then return 'andariel' end
      if me.area == DEN and not quest_done(QUEST_DEN) then return 'clear', 'Den of Evil' end
      local supply = supplies(me)
      local carried = supplies(me, true)
      local tower_descent = tower_prep and tower_descent_ready(me)
      if early_forward_ready(me) then
        set_flag('gold_farm', nil)
        m.data.farm_commit = nil
      elseif tower_descent then
        -- Packs can replenish a committed descent; recover when mana is actually low.
        set_flag('gold_farm', nil)
      else
        -- A resource sweep that yielded nothing is not repeated: a dry
        -- sorceress then refills at the healer by portal or a new game and
        -- keeps to the plan. Repeating it looped without funding a reserve.
        if carried >= SUPPLY_LOW then set_flag('farm_dry', nil) end
        local pays = not flag('farm_dry')
        if flag('gold_farm') and (carried >= recovery_target(me) or not pays) then set_flag('gold_farm', nil) end
        pays = pays and build.gold_farm ~= false
        if pays and not flag('gold_farm') and supply < SUPPLY_LOW and quest_done(QUEST_DEN) then set_flag('gold_farm', true) end
        if pays and tower_prep and carried < SUPPLY_LOW then set_flag('gold_farm', true) end
        local restock, restock_why = recovery_restock(m, me)
        if restock then return restock, restock_why end
      end
      -- Preparation starts at Black Marsh, never as an early detour; other
      -- builds retain their optional, level-appropriate resource run.
      local cellar = game.level_info(COUNTESS_CELLAR)
      local countess_ok = cellar and cellar.monster_level <= me.level + ENTER_ABOVE
        and travel.route(me.area, COUNTESS_CELLAR) ~= nil
      local countess = not m.data.countess_done and (tower_descent or carried >= SUPPLY_LOW)
        and ((tower_prep and not flag('gold_farm') and travel.route(me.area, COUNTESS_CELLAR) ~= nil)
          or (countess_ok and me.class ~= 'sorceress' and flag('gold_farm')))
      if countess and me.area == COUNTESS_CELLAR then return 'countess' end
      if not countess and flag('gold_farm') and me.area ~= DEN then
        if m.data.countess_done and me.class ~= 'sorceress' then return 'save_exit', 'Countess run done; a new game brings her back' end
        return 'farm', string.format('gold: %d mana potions in hand or affordable (%d gold)', supply, me.gold + (me.stash_gold or 0))
      end
      local goal, why
      if countess then
        SCOPE.refuse('countess', 'countess run') -- pilot: the stop rule
        goal = COUNTESS_CELLAR
        if bot.state == 'decide' and not m.data.countess_logged then
          m.data.countess_logged = true
          print(string.format('countess run (%d mana potions in hand or affordable, %d gold)', supply, me.gold + (me.stash_gold or 0)))
        end
      else
        -- A stop to level that is under way is seen through. Asked again from
        -- a waypoint on the way to the chosen area, the plan found the next
        -- hop easy, walked her back to the gate, and sent her off to level
        -- again: three times round at the Monastery Gate.
        local stop = m.data.farm_commit
        if stop and stop.mode == 'xp' and stop.gate and me.level < stop.gate
          and not (m.data.spent and m.data.spent[stop.area]) then
          return 'farm', 'levelling in ' .. game.level_name(stop.area)
        end
        goal, why = next_goal(me)
        if not goal then return 'farm', why end
      end
      return PROGRESS.toward(m, me, goal)
    end,
}
end
