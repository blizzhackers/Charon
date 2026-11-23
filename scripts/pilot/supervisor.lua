-- The supervisor: emergency and recovery (the chicken, the urgent portal, the dry and hurt
-- resets, save and exit), the abort and the dead end, death to a new game, and the
-- frozen-client, position, gain and repeat watches.
--
-- Ported from game/act1.lua (lines 2774-2824, 5737-5813, and the control tick 5858-6202) as it stood on 2026-11-23, without change of
-- behaviour (scripts/pilot/ADAPTER.md). The code runs with the pilot's state
-- table as its environment (pilot/state.lua): a name that was a chunk-level local
-- of act1 is a field of that table, shared by every pilot module.
return function(P)
setfenv(1, P)
function PORTAL.same_recovery_hop(hop, encounter)
  return hop.kind == 'warp' and hop.from == encounter.from and hop.to == encounter.to
    and hop.x == encounter.x and hop.y == encounter.y
end

-- Sample the witness at a new urgent decision, when this warp is the active hop.
function PORTAL.recovery_encounter(m, me, boss_fight)
  local encounter = m.data.recovery_encounter
  m.data.recovery_encounter = nil
  if boss_fight or store.get('bench.recovery_encounter') ~= true then return end
  local hop, target = trip.hop, trip.target
  if trip.status ~= 'moving' or not hop or hop.kind ~= 'warp' or hop.from ~= me.area
    or type(target) ~= 'number' or target == me.area or type(hop.to) ~= 'number'
    or type(hop.x) ~= 'number' or type(hop.y) ~= 'number'
    or not (m:is('farm') and m.data.farm_area ~= me.area or m:is('travel') or m:is('retreat') or m:is('corpse')) then return end
  local game_id = charon.game_id and charon.game_id()
  if type(game_id) ~= 'number' or not (game_id > 0) or type(me.id) ~= 'number' then return end
  local witness
  for _, unit in ipairs(combat:hostiles(me, CLEAR_SIGHT)) do
    if unit.superunique then
      if witness or not unit.alive or unit.boss or unit.area ~= me.area
        or type(unit.id) ~= 'number' or type(unit.class_id) ~= 'number' then return end
      witness = unit
    end
  end
  if not witness then return end
  if encounter and encounter.game_id == game_id and encounter.player == me.id and encounter.target == target
    and PORTAL.same_recovery_hop(hop, encounter) and encounter.id == witness.id and encounter.class == witness.class_id then
    encounter.count = encounter.count + 1
  else
    encounter = {game_id=game_id, player=me.id, target=target, from=hop.from, to=hop.to, x=hop.x, y=hop.y,
      id=witness.id, class=witness.class_id, count=1}
  end
  m.data.recovery_encounter = encounter
  return encounter.count >= EMERGENCY_LIMIT and encounter or nil
end

-- Counts emergency portals from one place; returns the count once it is one
-- too many (see EMERGENCY_LIMIT).
function emergency_again(m, me, boss_fight)
  local spot = m.data.emergency
  if spot and spot.area == me.area and world.distance(me, spot) <= EMERGENCY_REACH then
    spot.count = spot.count + 1
  else
    spot = { area = me.area, x = me.x, y = me.y, count = 1 }
    m.data.emergency = spot
  end
  local encounter = PORTAL.recovery_encounter(m, me, boss_fight)
  if spot.count >= EMERGENCY_LIMIT then return spot.count end
  if encounter then return encounter.count, encounter end
end

-- Within a screen or so of town: its level is the next one and its edge
-- no farther than this.
function bot.near_town(me)
  local route = travel.route(me.area, TOWN)
  if not route or #route ~= 1 then return false end
  local asked, x, y, width, height = pcall(map.bounds, TOWN) -- four numbers, not a table
  if not asked or not height then return false end
  local dx = math.max(x - me.x, 0, me.x - (x + width))
  local dy = math.max(y - me.y, 0, me.y - (y + height))
  return math.sqrt(dx * dx + dy * dy) <= 50
end
-- Whether a trip to town to be healed is worth making here (the
-- maintainer, 2026-11-15: "let's stop doing 'town heals' unless we're in
-- progression mode... normal leveling likely does better from just starting
-- a fresh game"). Where the game must not be left it is: with the act boss
-- the objective, in a boss fight (a new game gives the boss her life back),
-- and until the Den is done (a new game undoes the clear). Anywhere else a
-- new game heals her as well, restocks her beside the vendors and puts
-- other monsters where the ones that hurt her stood.
function bot.town_heals(boss_fight)
  return (boss_fight or flag('progress') or not quest_done(QUEST_DEN) or bot:is('raven')) and true or false
end

function bot.observe_andariel_damage(m, boss)
  if boss.class_id == ANDARIEL_CLASS and (boss.alive == false or (boss.alive and boss.life_percent and boss.life_percent < 100)) then
    m.data.andariel_supply_damaged = true
  end
end

function bot.check_recovery_encounter(me)
  local encounter, hop = bot.data.recovery_encounter, trip.hop
  -- A return via a waypoint can backtrack to the source of the same journey.
  if not me.alive or bot:is('save_exit') or bot:is('andariel') or bot:is('countess')
    or (bot:is('portal_heal') and bot.data.portal_boss)
    or (bot:is('farm') and bot.data.farm_area == me.area)
    or store.get('bench.recovery_encounter') ~= true or trip.target ~= encounter.target
    or trip.status ~= 'moving' or me.id ~= encounter.player
    or not charon.game_id or charon.game_id() ~= encounter.game_id or me.area == encounter.to
    or (me.area == encounter.from and hop and hop.from == me.area and not PORTAL.same_recovery_hop(hop, encounter)) then
    bot.data.recovery_encounter = nil
  end
end

function bot.abort(me, why)
  if bot:is('save_exit') then return end
  print(string.format('act1: ABORT in %s at level %d: %s. Life %d/%d, mana %d/%d, potions hp %d mp %d, gold %d+%d, scrolls %d, among %s',
    game.level_name(me.area), me.level, why, me.life or 0, me.max_life or 0, me.mana or 0, me.max_mana or 0,
    stock.healing(), stock.mana(), me.gold or 0, me.stash_gold or 0, spare_scrolls(), crowd(me)))
  store.set('act1.abort', why)
  bot:go('save_exit', 'abort: ' .. why)
end

-- No way to town where the game must not be left (the Den before its
-- credit, a boss, progression): until 2026-11-22 the run was given up here.
-- A new game is what a player does: it puts her beside Akara, who heals her
-- for nothing, at the cost of what this game had done. The maintainer, that
-- day: "All rules are subject to change. We're basically only bound by the
-- leveling speed rule." In the paired batch before it the two runs lost this
-- way were at levels 2 and 4 (seeds 2002 and 2008, three players before the
-- Den). Only a run that keeps coming back to it without gaining a level is
-- given up (DEAD_ENDS of them), as one that cannot help itself.
function bot.dead_end(me, why)
  local DEAD_ENDS = 4
  if bot:is('save_exit') then return end
  local since = flag('dead_end.level')
  local count = since == me.level and (flag('dead_end.count') or 0) + 1 or 1
  set_flag('dead_end.level', me.level)
  set_flag('dead_end.count', count)
  if count >= DEAD_ENDS then
    return bot.abort(me, why .. string.format(' (%d times at level %d)', count, me.level))
  end
  print(string.format('act1: dead end in %s at level %d (%d at this level): %s. Life %d/%d, mana %d/%d, potions hp %d mp %d, gold %d+%d, among %s; a new game',
    game.level_name(me.area), me.level, count, why, me.life or 0, me.max_life or 0, me.mana or 0, me.max_mana or 0,
    stock.healing(), stock.mana(), me.gold or 0, me.stash_gold or 0, crowd(me)))
  bot:go('save_exit', 'dead end: ' .. why .. '; a new game')
end

------------------------------------------------------------------------------
-- The supervisor's steps in the frame (ADAPTER.md section 1.1, C9-C15, C22-C24,
-- C28-C37), each the incumbent's own code from game/act1.lua's control tick, in
-- the order game/pilot.lua calls them. A step that returns true ends the tick
-- (the pipeline then returns, or hands the tick to the state, as act1 did).
-- The session's invariants live here: a death is a new game and the corpse
-- before any other work (death -> `dead` -> `save_exit`; in the next game
-- `decide` sends her to `corpse` first, act1 3100 and 3208); the frozen-client,
-- position, gain and repeat watches; and the chicken, emergency portal and the
-- dry/hurt resets. Teardown: `stall` is P's (a new game or reload starts it
-- afresh), the repeat watch's record is the store's `act1.repeated`.
------------------------------------------------------------------------------
SUPERVISOR = {}

-- C9 (act1 5858-5859): who owns movement, before anything else this tick.
function SUPERVISOR.owner()
  local owner = MOVEMENT.pending(bot)
  local protected = owner and owner ~= 'portal_read' and owner ~= 'portal_out'
  return owner, protected
end

-- C10-C12 (act1 5860-5868). 'tick': the state's tick reconciles first; 'stop': nothing runs.
function SUPERVISOR.held(me, owner)
  if (bot.data.panel_close or bot.data.reward) and not owner then return 'tick' end
  if bot:is('done') or bot:is('failed') then return 'stop' end
  if bot:is('gear') and (bot.data.gear_lift or bot.data.gear_equip or bot.data.gear_stow)
    or bot:is('respec') and bot.data.respec_sent
    or bot:is('hire') and bot.data.hire_request or bot:is('revive') and bot.data.revive_request
    or bot:is('rogue_shop') and bot.data.rogue_bought
    or bot:is('portal_heal') and owner ~= 'portal_back' and me.in_town and bot.data.portal_revive_request and not bot.data.portal_revived then
    return 'tick' -- reconcile a sent request before another controller can interrupt it
  end
end

-- C13 (act1 5874-5889): the same step for the same reason, a dozen times in half a
-- minute, is not tried a thirteenth time: a new game the first time; the same step
-- again in the same session is a run that has failed.
function SUPERVISOR.repeated(me, protected)
  if not bot.repeated then return false end
  local again = bot.repeated
  bot.repeated = nil
  local what = string.format('%s -> %s (%s)', again.from, again.to, again.reason)
  print(string.format('act1: the same step %d times in %d s, and it is not working: %s', again.count, 30, what))
  if not protected and game.ui('waypoint') then act.key(27) end
  if not bot:is('save_exit') then
    if store.get('act1.repeated') == what then
      bot.abort(me, 'the same step over and over, in two games: ' .. what)
    else
      store.set('act1.repeated', what)
      bot:go('save_exit', 'the same step over and over: ' .. what)
    end
  end
  return true
end

-- C14 (act1 5890-5893): dead. True when the tick is the `dead` state's.
function SUPERVISOR.dead(me)
  if me.alive then return false end
  if not bot:is('dead') then bot:go('dead', 'died') end
  return true
end

-- C15 (act1 5894-5896)
function SUPERVISOR.credited()
  if bot.data.quests_synced and quest_done(QUEST_ANDARIEL) then
    bot:go('done', 'Andariel quest credited')
    return true
  end
  return false
end

-- C22 (act1 5909-5920): unable to act for seconds on end only ends with leaving the game.
function SUPERVISOR.frozen(me)
  if me.can_act or me.in_town or bot:is('save_exit') then
    stall.frozen_since = nil
  else
    stall.frozen_since = stall.frozen_since or now()
    if now() - stall.frozen_since > FROZEN_MS then
      stall.frozen_since = nil
      print(string.format('frozen in mode %d for %d s', me.mode, FROZEN_MS / 1000))
      bot:go('save_exit', 'client frozen')
      return true
    end
  end
  return false
end

-- C23 (act1 5921-5951): no movement, area change or experience for a minute is a
-- logic hole. Re-plan; after three stalls in a row, save and exit to reset.
function SUPERVISOR.stalled(me, owner)
  local mark = string.format('%d:%d:%d:%d', me.area, math.floor(me.x / 3), math.floor(me.y / 3), me.experience)
  if mark ~= stall.mark then
    stall.mark, stall.since = mark, now()
    if now() - (stall.last or 0) > 120000 then stall.count = 0 end
  elseif now() - stall.since > 60000
    and not owner
    and not (bot:is('portal_heal') and bot.data.portal_urgent_at and not bot.data.visit_done) then
    stall.count, stall.since, stall.last = stall.count + 1, now(), now()
    local function count(kind) return stock.carried()[kind] end
    local walk = ({ sync_waypoints = bot.data.sync_wp_mover, take_waypoint = bot.data.ride_mover,
      portal_heal = bot.data.portal_mover, andariel = bot.data.andariel_mover, corpse = bot.data.corpse_mover })[bot.state]
    local holder = map.route_job_holder and map.route_job_holder()
    print(string.format('stalled in state %s (%s) for a minute: life %d/%d, mana %d/%d, resting %s, potions hp %d mp %d rv %d, target %s, mover %s/%s, trip %s, route search held by %s since frame %s (%s)',
      bot.state, game.level_name(me.area), me.life, me.max_life, me.mana, me.max_mana, tostring(combat.resting),
      count('hp'), count('mp'), count('rv'), tostring(combat.target_id), tostring(walk and walk.status), tostring(walk and walk.reason),
      tostring(trip.status), tostring(holder and holder.owner), tostring(holder and holder.frame), tostring(holder and holder.state)))
    if explorer then
      local t = explorer.target
      print(string.format('  explorer: target %s, mover %s/%s, path %s, loot item %s/%s, container %s/%s',
        t and string.format('%.0f,%.0f (%.0f away)', t.x, t.y, world.distance(me, t)) or 'none',
        tostring(explorer.mover.status), tostring(explorer.mover.reason), tostring(explorer.mover.path and #explorer.mover.path),
        tostring(loot.item), tostring(loot.mover.status), tostring(containers.object), tostring(containers.mover.status)))
    end
    if stall.count >= 3 and not bot:is('save_exit') then
      stall.count = 0
      bot:go('save_exit', 'stalled three times')
      return true
    end
    bot:go('decide', 'stalled')
    return true
  end
  return false
end

-- C24 (act1 5952-5964): the position watch cannot see pacing between two places.
function SUPERVISOR.no_gain(me)
  stall.areas = stall.areas or {}
  if not stall.areas[me.area] then stall.areas[me.area], stall.area_count = true, (stall.area_count or 0) + 1 end
  local gain = string.format('%d:%d:%d:%d:%d', me.experience, me.gold + (me.stash_gold or 0), combat.kills,
    stall.area_count, math.floor((combat.target_life or 0) / 5))
  if gain ~= stall.gain or me.in_town then
    stall.gain, stall.gain_at = gain, now()
  elseif now() - stall.gain_at > NO_GAIN_MS and not bot:is('save_exit') then
    stall.gain_at = now()
    print(string.format('no gain for %d s in state %s (%s)', NO_GAIN_MS / 1000, bot.state, game.level_name(me.area)))
    bot:go('save_exit', 'no experience, gold or new ground for four minutes')
    return true
  end
  return false
end

-- C28-C34 (act1 6020-6192): hurt, dry and stuck; the chicken; the emergency portal;
-- the dry/hurt resets; the urgent-portal and walk-home clocks. A transition here runs
-- the new state's tick in this same frame (C35, or C42). True only on the third
-- emergency from one place, which ends the tick (act1 6122).
function SUPERVISOR.recover(me, broke_mode)
  local life = me.max_life > 0 and me.life / me.max_life or 1
  local boss_fight = bot:is('andariel') or bot:is('countess') or (bot:is('portal_heal') and bot.data.portal_boss) or false
  local boss = bot.data.boss_id and boss_fight and game.unit('monster', bot.data.boss_id)
  if boss and bot:is('andariel') then bot.observe_andariel_damage(bot, boss) end
  local boss_left = boss and boss.alive and (boss.life_percent or 100) / 100 or nil
  local hurt = life < RETREAT_LIFE and stock.healing() == 0
  local in_transit = bot:is('travel') or bot:is('activate_waypoint') or bot:is('take_waypoint')
    or (bot:is('farm') and bot.data.farm_area ~= me.area)
  -- Out of mana where we fight for a living is a reason to restock. On the
  -- way somewhere it is only when town is a portal away and the gold is there.
  local dry
  -- No cast, nothing to drink and no blow she will strike, for two seconds
  -- of a fight (combat:stuck): a scroll to town, or the run has failed.
  local stuck = not in_transit and combat:stuck()
  if in_transit then
    dry = combat:dry(me) and spare_scrolls() > 0
      and (stock.gold(me) >= SUPPLY_OK * MANA_POTION_GOLD or has_vendor_loot())
  else
    dry = stuck or (combat:out_of_mana() and combat:threat(me, CLEAR_SIGHT))
  end
  -- Chicken: a fight going wrong ends with leaving the game, which takes no
  -- cast and cannot be blocked; potions and portals are too slow once a pack
  -- is on us. A new game and a waypoint bring us back.
  local t = now()
  stall.life = stall.life or {}
  table.insert(stall.life, { at = t, life = life, hp = me.life })
  while stall.life[1] and t - stall.life[1].at > BURST_MS do table.remove(stall.life, 1) end
  local peak, peak_hp = life, me.life
  for _, sample in ipairs(stall.life) do
    peak = math.max(peak, sample.life)
    peak_hp = math.max(peak_hp, sample.hp)
  end
  local close, near = #combat:hostiles(me, 5), #combat:hostiles(me, 8)
  combat:observe_missiles(me)
  local burning = not me.in_town and not combat:ground_clear(me)
  if burning then near = math.max(near, 1) end -- environmental fire can outlive every monster
  -- Shooters kill from beyond melee reach: an archer pack took a healthy
  -- sorceress down from 71% in three seconds without ever counting as near.
  if near == 0 and not me.in_town then
    if #(combat.missile_lanes or {}) > 0 then near = 1 end
    for _, unit in ipairs(near == 0 and combat:hostiles(me, CLEAR_SIGHT) or {}) do
      if unit.ranged then near = 1; break end
    end
  end
  local chicken
  if life < CHICKEN_CROWDED and close >= 2 then
    chicken = string.format('%d%% life with %d monsters close', math.floor(life * 100), close)
  elseif life < CHICKEN_LOW and near >= 1 then
    chicken = string.format('%d%% life with %s', math.floor(life * 100), burning and 'ground fire' or 'monsters near')
  elseif peak - life >= life and (not boss_fight or life < BURST_BELOW) and near >= 1
    and not combat:winning(COMMIT_OUTLAST) then
    -- Another two seconds like the last two would kill her (see BURST_BELOW).
    chicken = string.format('%d%% life after losing %d%% in %d s', math.floor(life * 100),
      math.floor((peak - life) * 100), math.floor(BURST_MS / 1000))
  end
  if chicken and not me.in_town and not bot:is('save_exit') then
    stall.life = {}
    if me.class == 'sorceress' and me.difficulty == 0 and me.area >= 20 and me.area <= COUNTESS_CELLAR
      and tower_px_exposure > 1 then
      local cap = flag('tower_px_cap') or 8
      local next_cap = math.min(cap, tower_px_exposure >= 8 and 3 or 1)
      if next_cap < cap then
        set_flag('tower_px_cap', next_cap)
        print(string.format('act1: Tower PX cap P%d -> P%d after chicken with P%d exposure', cap, next_cap, tower_px_exposure))
      end
    end
    -- Where levelling ended in a chicken is not where to level next (at this level).
    if bot:is('farm') and bot.data.farm_area == me.area and not flag('gold_farm') then
      set_flag('farm_left', me.area .. ':' .. me.level)
    end
    bot.px_setback(me, 'a chicken')
    bot.progress_failed(me)
    if bot:is('raven') then set_flag('raven_fails.' .. me.level, (flag('raven_fails.' .. me.level) or 0) + 1) end
    print(string.format('act1: chicken in %s at level %d among %s', game.level_name(me.area), me.level, crowd(me)))
    bot:go('save_exit', 'chicken: ' .. chicken)
  -- (Only where a town heal is worth it: bot.town_heals. Levelling, she
  -- fights on with her potions and the chicken rules above decide when to
  -- leave: leaving the game takes no cast, so nothing has to be done early.)
  elseif life < PORTAL_DANGER_LIFE and peak_hp - me.life >= me.max_life * PORTAL_DANGER_LOSS and near >= 1
    and (bot.town_heals(boss_fight) or bot:is('portal_heal'))
    and not me.in_town and not bot:is('save_exit') and not combat:winning(COMMIT_OUTLAST)
    and (not bot:is('portal_heal') or not bot.data.visit_done)
    and ((bot:is('portal_heal') and not bot.data.visit_done) or emergency_scrolls() > 0 or world.nearest(game.units('object'), me, function(o)
      return o.portal and (o.owner_name == me.name or (o.class_id == 59 and o.owner_name == ''))
        and world.distance(me, o) <= 6
    end)) then
    combat.resting = false
    if not bot:is('portal_heal') then
      bot.px_setback(me, 'an emergency portal')
      print(string.format('act1: rapid life loss in %s at level %d among %s', game.level_name(me.area), me.level, crowd(me)))
      local again, encounter = emergency_again(bot, me, boss_fight)
      -- (A boss already hurt is worth more trips: a new game gives her life back.
      -- One still whole is not: seven trips went to an elite pack at her stairs.)
      if again and (not boss_fight or (boss_left or 1) >= 1) then
        bot:go('save_exit', encounter
          and string.format('emergency %d on the same warp hop %d -> %d toward %d; superunique id %d observed',
            again, encounter.from, encounter.to, encounter.target, encounter.id)
          or string.format('emergency %d in the same place; a new game has other monsters there', again))
        return true
      end
      bot:go('portal_heal', 'rapid life loss; portal before chicken')
    end
    -- (After the entry, which clears it: the 4-second urgent clock depends on that order.)
    bot.data.portal_urgent_at = bot.data.portal_urgent_at or t
  elseif (bot:is('andariel') or bot:is('countess')) and life < BOSS_PORTAL_LIFE and near >= 1
    and not me.in_town and not combat:winning(COMMIT_OUTLAST)
    and services.portal_scrolls() > 0 then
    combat.resting = false
    print(string.format('act1: losing slowly in %s at level %d among %s', game.level_name(me.area), me.level, crowd(me)))
    bot:go('portal_heal', 'boss fight going down slowly; heal in town before it is a chicken')
    bot.data.portal_urgent_at = bot.data.portal_urgent_at or t
  elseif (hurt or dry) and not me.in_town and not bot:is('retreat') and not bot:is('portal_heal')
    and not bot:is('save_exit') then
    local leveling_reset = hurt and not bot.town_heals(boss_fight)
    -- The last dose can leave the belt before its healing reaches the pool.
    if not leveling_reset or dry or (combat:projected_health_percent(me, life) or 0) < RETREAT_LIFE * 100 then
      local why = hurt and 'low life and no potions' or 'out of mana and mana potions'
      local after
      combat.resting = false
      if leveling_reset then
        -- Levelling, a new game is her heal and her restock.
        after, why = 'save_exit', why .. '; a new game, not a town heal'
      elseif spare_scrolls() > 0 then
        after = 'portal_heal'
      elseif marker_stands() and me.area == COLD_PLAINS then
        -- The opening's own way to town is the waypoint ahead, and its portal the way back.
        if known_waypoints()[COLD_PLAINS] and not bot:is('take_waypoint') and not bot:is('decide') then
          after, why = 'decide', why .. '; by the waypoint, with the portal to the Den standing'
        end
      elseif hurt and bot.near_town(me) then
        -- Hurt, she walks home only from within a screen or so of it.
        after = 'retreat'
      end
      -- For mana she goes by scroll or not at all, and for her life by scroll or
      -- from the doorstep. With neither the run has failed, and says so.
      if hurt and not after then
        bot.dead_end(me, 'hurt with nothing to drink, no scroll, and town out of reach')
      elseif stuck and not after then
        bot.dead_end(me, 'out of mana, no blow she will strike, and no scroll to town')
      -- Out of mana and poor, the staff comes before a trip.
      elseif not after or (not hurt and not stuck and broke_mode) then
        combat.resting = false -- she goes on as she is
      -- Out of mana but healthy: first pick up what the fight dropped. That gold
      -- and loot is what buys the next round of potions.
      elseif not hurt and not bot:is('collect') and gather:nearby(me) then
        bot.data.after, bot.data.after_why = after, why
        bot:go('collect', why .. '; collecting loot first')
      elseif not bot:is('collect') then
        bot:go(after, why)
      end
    end
  end
  -- Reactive dodges must not indefinitely postpone a failed recovery deadline.
  if bot:is('portal_heal') then
    if me.in_town then bot.data.portal_urgent_at = nil end
    if not me.in_town and not bot.data.visit_done and bot.data.portal_urgent_at
      and now() - bot.data.portal_urgent_at >= PORTAL_ESCAPE_MS then
      bot:go('save_exit', 'urgent town portal timed out')
    end
  end
  if bot:is('retreat') and not me.in_town and bot.data.retreat_started
    and now() - bot.data.retreat_started >= (bot.data.retreat_den and DEN_RETREAT_MS or RETREAT_MS) then
    bot:go('save_exit', 'walk to town timed out')
  end
  return false
end

-- C35-C37 (act1 6193-6202): a state whose own request or clock must be settled
-- before loot, dodge or buff can replace it. True when the tick is the state's.
function SUPERVISOR.owned(me)
  if MOVEMENT.pending(bot) or (bot:is('portal_heal') and not me.in_town and not bot.data.visit_done) then
    return true -- reconcile owned movement before loot, dodge or buff can replace it
  end
  if bot:is('activate_waypoint') and bot.data.wp_since
    and now() - bot.data.wp_since > (bot.data.wp_timeout or OPTIONAL_WAYPOINT_MS) then
    return true -- settle the expired attempt or its open panel before another dodge
  end
  if bot:is('sync_quests') and bot:elapsed() > QUEST_SYNC_MS then
    return true -- post-kill synchronization also runs outside town
  end
  return false
end
end
