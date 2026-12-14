-- Shared Andariel state for the Act I and pilot campaign machines.
-- Both drivers supply their own combat instance, quest check, restock, and reflexes.
local encounter = { AREA = 37, CLASS = 156, QUEST = 6 }
local world = require 'lib.world'

-- Andariel is met back along the way in, not in her hall: she outruns her
-- company, which then arrives through the door a few at a time.
local LURE_BACK, LURE_MIN, LURE_MS = 30, 12, 6000 -- subtiles walked back; least worth walking; give up after
local LURE_ARRIVAL = 3 -- the existing endpoint tolerance for the walk back
local TRAIL_STEP, TRAIL_POINTS = 4, 60 -- breadcrumbs of the approach
local THREAT_NEAR, APPROACH_REACH, APPROACH_WIDTH = 5, 9, 3.5
local HUNT_REPEATS = 2 -- require two returns to the same hunt leg after a different movement takes over
local HUNT_RETURN = 1 -- subtiles, allowing a return to land on either side of a cell boundary

-- Address nearby threats and anything on the current approach leg.
local function guard_approach(me, mover, leg)
  local heading = leg and {x=leg.x-me.x,y=leg.y-me.y} or mover.heading and mover:heading(me)
  local length_squared = heading and (heading.x^2 + heading.y^2) or 0
  return function(unit)
    if not unit.x or not unit.y then return false end
    local dx, dy = unit.x - me.x, unit.y - me.y
    local d2 = dx*dx + dy*dy
    if d2 <= THREAT_NEAR^2 then return true end
    if length_squared == 0 or (not leg and d2 > APPROACH_REACH^2) then return false end
    local ahead = dx*heading.x + dy*heading.y
    local side = dx*heading.y - dy*heading.x
    return ahead >= 0 and ahead <= length_squared and side^2 <= APPROACH_WIDTH^2 * length_squared
  end
end

local function hunt_point(walk, goal)
  if goal and walk.x == goal.x and walk.y == goal.y and walk.status == 'moving'
    and not (walk.door or walk.door_mover or walk.object_action or walk.replan_pending)
    and walk.issued == walk.index and walk.admitted_index == walk.index then
    return walk.path and walk.path[walk.index]
  end
end

local function matches_motion(motion, point)
  return motion.active and (motion.mode == 2 or motion.mode == 3 or motion.mode == 6)
    and motion.pending_action == 0 and motion.queued_action == 0
    and motion.target_token_present == false and not motion.path_target
    and motion.goal_x == point.x and motion.goal_y == point.y
end

local function watch_hunt(m, me, combat, walk, goal)
  local frame = charon.frame()
  local game_id = charon.game_id and charon.game_id()
  local motion = game.motion and game.motion()
  if not game_id or game_id == 0 or not charon.client_frame or not motion
    or motion.frame ~= charon.client_frame() or motion.game_id ~= game_id
    or motion.player_id ~= me.id or motion.area ~= me.area or motion.mode ~= me.mode then
    m.data.andariel_hunt_watch = nil
    return
  end
  local watch = m.data.andariel_hunt_watch
  if not watch or watch.frame ~= frame - 1 or watch.game_id ~= game_id
    or watch.player_id ~= me.id or watch.goal ~= goal or me.life < watch.life
    or (me.mode ~= 1 and me.mode ~= 2 and me.mode ~= 3 and me.mode ~= 6) then
    watch = { game_id=game_id, player_id=me.id, goal=goal }
    m.data.andariel_hunt_watch = watch
  end
  watch.frame, watch.life = frame, me.life
  local point = hunt_point(walk, goal)
  watch.hunting = point and matches_motion(motion, point)
  local attempt = watch.attempt
  watch.attempt = nil
  if attempt and matches_motion(motion, attempt.point) then
    if attempt.target then
      -- Replacing the hunt with a move toward the same distant target can
      -- count only after the native path actually switched coordinates.
      if watch.target ~= attempt.target or watch.class_id ~= attempt.class_id then watch.repeats = nil end
      watch.target, watch.class_id, watch.chasing = attempt.target, attempt.class_id, true
    elseif point == attempt.point then
      local start = watch.start
      if start and watch.chasing and start.point.x == point.x and start.point.y == point.y
        and world.distance(start, attempt) <= HUNT_RETURN then
        watch.repeats = (watch.repeats or 0) + 1
      elseif not start or watch.chasing or start.point.x ~= point.x or start.point.y ~= point.y then
        watch.start, watch.repeats = attempt, nil
      end
      watch.chasing = nil
      if not watch.leg and watch.repeats and watch.repeats >= HUNT_REPEATS then
        watch.leg, watch.route, watch.index = point, walk.path, walk.index
        watch.issued_frame, watch.started = walk.issued_frame, frame
      end
    end
  elseif attempt and not attempt.target then
    watch.start, watch.repeats, watch.chasing = nil, nil, nil
  end
  if not watch.leg then return watch end
  -- Reaching one waypoint can leave the same chase free to erase the walk
  -- immediately. Accept its successor only on the same route with matching
  -- native intent for the new issue.
  local next_leg = attempt and not attempt.target and attempt.point == point and walk.index == watch.index + 1
  local same_leg = point == watch.leg and walk.issued_frame == watch.issued_frame
  combat:observe_missiles(me)
  if walk.path == watch.route and watch.hunting and (same_leg or next_leg)
    and #(combat.missile_lanes or {}) == 0 and combat:ground_clear(me, point) then
    watch.leg, watch.index, watch.issued_frame = point, walk.index, walk.issued_frame
    return watch
  end
  watch.leg, watch.start, watch.repeats, watch.chasing = nil, nil, nil, nil
  return watch
end

local function elective_chase(me, combat, leg, unit)
  if not unit or unit.area ~= me.area or not world.hostile(unit) or unit.class_id == encounter.CLASS
    or not unit.x or not unit.y or not combat.neural or not combat.neural.blows then return false end
  local _, reach = combat.neural.blows(unit)
  local danger = math.max(reach, combat.attack_reach or combat.build.range, THREAT_NEAR)
  return world.distance(me, unit) > danger and not guard_approach(me, nil, leg)(unit)
end

local function record_hunt_chase(watch, combat, me, target)
  local plan = combat.plan
  local arrival = combat.escape_progress and combat.escape_progress.arrival
  local start = watch.start
  if not watch.hunting or not start or not plan or not plan.neural or plan.pressure or plan.missile
    or not arrival or arrival.script_frame ~= watch.frame or arrival.game_id ~= watch.game_id
    or arrival.player_id ~= me.id or arrival.area ~= me.area
    or not elective_chase(me, combat, start.point, target)
    or combat.neural.last_family ~= 'move' or combat.neural.last_target ~= target.id then return end
  -- Closing on the target has to reverse the hunt, not merely follow an
  -- alternate route in the same direction.
  local dx, dy = arrival.x - me.x, arrival.y - me.y
  if dx*(start.point.x - me.x) + dy*(start.point.y - me.y) < 0
    and world.distance(arrival, target) < world.distance(me, target) then
    watch.attempt = { point=arrival, target=target.id, class_id=target.class_id }
  end
end

function encounter.can_engage(me, boss)
  return boss and boss.alive and boss.x and boss.y and world.distance(me, boss) < 30
    and map.line_of_sight(me.x, me.y, boss.x, boss.y)
end

function encounter.observe_damage(m, boss)
  if boss.class_id == encounter.CLASS and (boss.alive == false or (boss.alive and boss.life_percent and boss.life_percent < 100)) then
    m.data.andariel_supply_damaged = true
  end
end

function encounter.refresh_credit(m, boss)
  m.data.andariel_credit_refresh = boss.id
  return 'sync_quests', 'Andariel died; refresh quest credit'
end

-- Measure closure against the same staging point as she moves away. Live
-- identities from consecutive client snapshots are required to hold there.
local function gaining_on_lure(lure, monsters, sight)
  local frame = charon.frame()
  local prior = lure.pursuit_frame == frame - 1 and lure.pursuit or nil
  local current, gaining = {}, nil
  local range_squared = sight * sight
  for _, unit in ipairs(monsters) do
    if world.hostile(unit) and unit.x and unit.y then
      local dx, dy = unit.x - lure.x, unit.y - lure.y
      local squared = dx * dx + dy * dy
      if squared <= range_squared then
        local old = prior and prior[unit.id]
        if old and old.class_id == unit.class_id and squared < old.squared then gaining = gaining or unit.id end
        current[unit.id] = { class_id = unit.class_id, squared = squared }
      end
    end
  end
  lure.pursuit_frame, lure.pursuit = frame, current
  return gaining
end

function encounter.new(deps)
  local move = require 'lib.move'
  local services, value = require('lib.services'), require('lib.value')
  local combat = deps.combat
  local function now() return charon.now() end
  return {
    -- Every way in is a new approach: its own trail, and its own walk back.
    enter = function(m)
      m.data.lure, m.data.lured, m.data.andariel_trail = nil, nil, nil
      m.data.andariel_hunt_watch = nil
      m.data.andariel_mover = move.new({purpose = 'hunt:andariel', active_attempt_watch = deps.path_watch})
    end,
    tick = function(m)
      local me = game.me()
      if me.area ~= encounter.AREA then return 'decide' end
      if deps.quest_done(encounter.QUEST) then return 'done', 'Andariel is dead' end
      if m.data.andariel_credit_refresh then
        return 'save_exit', 'Andariel remains uncredited after a refresh attempt'
      end
      local monsters = game.units('monster')
      local andariel = world.nearest(monsters, me, function(u) return u.class_id == encounter.CLASS end)
      if andariel and not andariel.alive then
        return encounter.refresh_credit(m, andariel)
      end
      local previous = m.data.andariel_last_seen
      if andariel then
        if deps.gate_pull and not m.data.andariel_gate and not m.data.boss_engaged then
          m.data.andariel_gate = deps.gate_pull.find(me, andariel, map.doors(me.area))
        end
        m.data.boss_id = andariel.id
        encounter.observe_damage(m, andariel)
        m.data.andariel_last_seen = {x=andariel.x,y=andariel.y,id=andariel.id,
          frame=deps.hold_lure and charon.frame() or nil}
        if not m.data.andariel_logged then
          m.data.andariel_logged = true
          print(string.format('andariel: life %.0f at %d%%, %.1f life per second, unique=%s superunique=%s boss=%s',
            value.life(andariel), andariel.life_percent or 100, value.dps(andariel), tostring(andariel.unique),
            tostring(andariel.superunique), tostring(andariel.boss)))
        end
      end
      -- The reserve is topped up on the way in; once the fight is on, leaving
      -- is for the survival rules to decide.
      if not m.data.boss_engaged then
        local restock, why = deps.restock(m, me)
        if restock then return restock, why end
      end
      local trail = m.data.andariel_trail or {}
      m.data.andariel_trail = trail
      if not m.data.lure and (not trail[#trail] or world.distance(me, trail[#trail]) >= TRAIL_STEP) then
        trail[#trail + 1] = { x = me.x, y = me.y }
        if #trail > TRAIL_POINTS then table.remove(trail, 1) end
      end
      -- How the duel goes, once a second: her life is what the fight is paid for.
      if andariel and andariel.alive and now() - (m.data.andariel_noted or 0) >= 1000 then
        local seen = m.data.andariel_seen
        local speed = seen and world.distance(seen, andariel) / math.max(0.001, (now() - seen.at) / 1000) or 0
        m.data.andariel_noted, m.data.andariel_seen = now(), { x = andariel.x, y = andariel.y, at = now() }
        print(string.format('andariel: %d%% at %.1f, %s, moving %.1f subtiles/s; life %d%% mana %d%%',
          andariel.life_percent or 100, world.distance(me, andariel),
          game.state('monster', andariel.id, 11) and 'chilled' or 'not chilled', speed,
          me.life / me.max_life * 100, (me.max_mana or 0) > 0 and me.mana / me.max_mana * 100 or 0))
      end
      -- Once begun, the walk back is finished whether or not she stays in sight.
      local lure = m.data.lure
      local lure_active = lure and now() - lure.since <= LURE_MS
      local gaining = deps.hold_lure and lure_active and (not m.data.lured or lure.staged)
        and gaining_on_lure(lure, monsters, deps.boss_sight)
      if lure and not m.data.lured then
        local arrived = world.distance(me, lure) <= LURE_ARRIVAL
        if not arrived and lure_active
          and not (andariel and andariel.alive and world.distance(me, andariel) <= 5) then
          m.data.andariel_mover.purpose = 'retreat:lure' -- the record's label only
          if m.data.andariel_mover:follow(lure.x, lure.y) ~= 'failed' then return end
        end
        m.data.lured = true
        if deps.hold_lure and arrived and gaining then lure.staged = true end
      end
      -- A sight line through an open door can appear while the boss
      -- is still crossing the room. Do not undo the pull by rushing back.
      local gate = deps.wait_across_gate and lure and lure.staged and m.data.andariel_gate
      if gate and world.distance(me, lure) <= LURE_ARRIVAL
        and not (m.data.andariel_mover.owns_object and m.data.andariel_mover:owns_object())
        and not combat:is_pinned(me)
        and gate:closing(me, lure, andariel, previous, monsters,
          math.max(THREAT_NEAR, combat.build.range), deps.boss_sight) then
        combat:observe_missiles(me)
        if #(combat.missile_lanes or {}) == 0 and combat:ground_clear(me) then
          if not lure.waiting_at_gate then
            print(string.format('andariel: waiting across the gate at (%d,%d) during pursuit', lure.x, lure.y))
            lure.waiting_at_gate = true
          end
          return
        end
      end
      if encounter.can_engage(me, andariel) then
        m.data.andariel_hunt_watch = nil
        if lure and deps.hold_lure then lure.staged, lure.pursuit = nil, nil end
        services.prepare_antidote(me) -- a delayed item reply must not suspend combat
        m.data.boss_engaged = true
        combat.boss_at = now() -- mana is fed ahead of the duel (combat:drink)
        -- Compare both poses to the same player position. Walking toward a stationary
        -- boss must not spend the one pull back through the cleared corridor.
        local closing = previous and previous.id == andariel.id and previous.frame
          and previous.frame == charon.frame() - 1 and world.distance(me, andariel) < world.distance(me, previous)
        if not m.data.lured and (not deps.hold_lure or closing) then
          if not m.data.lure then
            local back, walked = nil, 0
            if m.data.andariel_gate then
              back, walked = m.data.andariel_gate:meeting(me, trail, APPROACH_REACH)
              if back then
                print(string.format('andariel: meeting behind the gate at (%d,%d)', back.x, back.y))
              end
            end
            if not back then
              walked = 0
              for i = #trail - 1, 1, -1 do
                walked = walked + world.distance(trail[i], trail[i + 1])
                back = trail[i]
                if walked >= LURE_BACK then break end
              end
            end
            if back and walked >= LURE_MIN then
              m.data.lure = { x = math.floor(back.x), y = math.floor(back.y), since = now() }
              print(string.format('andariel: seen at %.0f; meeting her %.0f subtiles back at (%d,%d)',
                world.distance(me, andariel), walked, m.data.lure.x, m.data.lure.y))
            else
              m.data.lured = true
            end
          end
          if m.data.lure then return end -- the walk back starts on the next tick
        end
        -- Her company shoots and resurrects while she is being fought, and
        -- comes round her meanwhile: it goes first, all of it she can fight,
        -- and the boss last (the maintainer, 2026-11-15: "when a boss is
        -- present we'll need to kill it last and focus on clearing monsters
        -- around us, since they tend to trap us while we're fighting the
        -- boss making kiting the boss impossible"). Until then the two were
        -- offered together and the usual target choice took whichever it
        -- rated higher at the moment: in seven runs every one of sixty
        -- logged choices aimed at Andariel had another monster being fought
        -- within five seconds of it.
        local selective = deps.company_window and deps.can_press and deps.can_press()
          and combat.neural and combat.neural.blows
        local first_reach
        if selective then
          local reach = combat.build.range
          if deps.company_pursuit then
            -- Use the same cast-and-escape horizon for the boss and her company.
            -- At this distance a chase toward a far target can bring her into the fight.
            local contact, one_cast = combat.neural.blows(andariel)
            first_reach = math.max(reach, combat.attack_reach or 0, one_cast)
            reach = math.max(reach, contact + 3 * (one_cast - contact))
          end
          selective = world.distance(me, andariel) <= reach
        end
        -- Once she can reach this position during one cast, leave distant
        -- targets for later. Clear anything already in spell range or able
        -- to close during the cast and the step out. This bounds pursuit
        -- only. Shooters still contribute to exposure and missile avoidance.
        local guard_cast = false
        if deps.guard_cast and combat.neural and combat.neural.blows then
          local _, reach = combat.neural.blows(andariel)
          guard_cast = world.distance(me, andariel) <= reach
        end
        local function hers(u)
          if u.id == andariel.id then return false end
          local distance = world.distance(me, u)
          if distance > deps.boss_sight then return false end
          if guard_cast then
            local contact, reach = combat.neural.blows(u)
            return distance <= math.max(combat.attack_reach or combat.build.range, reach + (reach - contact))
          end
          -- Keep both sides of the fight clear without pulling remote corners.
          if deps.guard_radius then
            return distance <= deps.guard_radius or world.distance(andariel, u) <= deps.guard_radius
          end
          if not selective or u.unique or u.champion or u.minion or u.superunique or u.boss
            or deps.company_pursuit and u.ranged or value.shooter(u) or value.is_resurrector(u) then return true end
          -- Allow time for a committed cast and a follow-up escape. Melee
          -- near either end of the fight can enter that window.
          local contact, one_cast = combat.neural.blows(u)
          local reach = contact + 3 * (one_cast - contact)
          return distance <= reach or world.distance(andariel, u) <= reach
        end
        -- Clear the casting position before pursuing a distant shooter or shaman.
        -- Limit target retention too. The full threat map still governs escape.
        local nearby = selective and first_reach and combat:threat(me, first_reach, hers)
        local company = nearby or combat:threat(me, deps.boss_sight, hers)
        combat.boss_last = company and andariel.id or nil -- (not in what Static Field is cast for, until she is alone)
        -- Casting roots her. Leave the accepted retreat in control while the
        -- client still proves progress and the remaining leg is clear of ground hazards.
        if deps.hold_retreat and combat:holds_ordinary_retreat(me)
          and combat:ground_clear(me, combat.ordinary_retreat.waypoint) then return end
        combat.boss_retreat = deps.hold_retreat
        combat:fight(me, nearby and first_reach or 40, company and hers or function(u)
          return u.id == andariel.id or world.distance(me, u) <= 5
        end, not company and andariel.id or nil)
        combat.boss_retreat = nil
        if deps.retreat_owner then combat:holds_ordinary_retreat(me) end
        return
      end
      if lure and lure.staged then
        local walk = m.data.andariel_mover
        if gaining and world.distance(me, lure) <= LURE_ARRIVAL and not (walk.owns_object and walk:owns_object()) then
          if not lure.stage_logged then
            lure.stage_logged = true
            print(string.format('andariel: holding the lure at (%d,%d) as monster %d closes', lure.x, lure.y, gaining))
          end
          local reach = math.max(THREAT_NEAR, combat.build.range)
          combat.boss_retreat = deps.hold_approach_retreat
          combat:fight(me, deps.boss_sight, function(unit)
            return unit.class_id ~= encounter.CLASS and (world.distance(me, unit) <= reach
              or unit.ranged or value.is_resurrector(unit) or unit.unique or unit.superunique or unit.champion or unit.boss)
          end)
          combat.boss_retreat = nil
          return
        end
        lure.staged, lure.pursuit = nil, nil
      end
      -- On the way in everything in sight is killed, whatever
      -- it pays: what is run past follows her to the boss (the maintainer,
      -- 2026-11-15: "we should actively clear the boss level"). Until then
      -- the way in was run like any other, after clearing it ended five
      -- games in a row at the elite Afflicted by the stairs.
      local only = deps.route_approach and deps.can_press() and guard_approach(me, m.data.andariel_mover)
      local walk = m.data.andariel_mover
      local goal = m.data.andariel_goal
      -- Elective combat movement can replace an in-flight door approach.
      -- Keep it while the client still owns the request and the approach is clear.
      if deps.path_watch and goal and walk.x == goal.x and walk.y == goal.y
        and not (lure and walk.x == lure.x and walk.y == lure.y) and walk.owns_object then
        local _, owner = walk:owns_object()
        local request = owner and owner.object_action
        local door = request and request.door
        if door and door.area == me.area and request.state == 'pending' and request.spec.busy() then
          m.data.andariel_hunt_watch = nil
          combat:observe_missiles(me)
          if #(combat.missile_lanes or {}) == 0 and combat:ground_clear(me, door) then
            local nearby = world.nearest(monsters, me, function(unit)
              return unit.area == me.area and world.hostile(unit) and unit.x and unit.y
                and (world.distance(me, unit) <= THREAT_NEAR or world.distance(door, unit) <= THREAT_NEAR)
            end)
            if not nearby then
              owner:poll_object(true)
              return
            end
          end
        end
      end
      local watch
      if deps.path_watch and not (walk.door or walk.door_mover or walk.object_action) then
        watch = watch_hunt(m, me, combat, walk, goal)
        if watch and watch.leg then
          local target = game.unit('monster', watch.target)
          if target and target.class_id == watch.class_id and elective_chase(me, combat, watch.leg, target) then
            local accept = only
            only = function(unit)
              return (not accept or accept(unit))
                and (unit.id ~= watch.target or unit.class_id ~= watch.class_id
                  or not elective_chase(me, combat, watch.leg, unit))
            end
            if watch.started == watch.frame then
              print(string.format('andariel: repeated chase of %d reversed hunt; keeping the route from leg (%d,%d)',
                watch.target, watch.leg.x, watch.leg.y))
            end
          else
            m.data.andariel_hunt_watch, watch = nil, nil
          end
        end
      end
      -- An ordinary combat retreat on the approach can also outlive the target's LOS.
      combat.boss_retreat = deps.hold_approach_retreat
      local busy = deps.reflexes(me, deps.guard_radius or deps.boss_sight, nil, only or nil)
      combat.boss_retreat = nil
      -- Observe on busy fight frames too so a still-progressing receipt can reach the next hunt tick.
      local retreat = deps.retreat_owner and combat:holds_ordinary_retreat(me)
      if watch and retreat then m.data.andariel_hunt_watch = nil end
      if watch and busy and not retreat and combat.target_id then
        record_hunt_chase(watch, combat, me, game.unit('monster', combat.target_id))
      end
      if busy or retreat then return end
      local destination, source = andariel or m.data.andariel_last_seen, andariel and 'live' or 'last seen'
      if not destination then
        if not m.data.lair then
          for _, preset in ipairs(map.presets(encounter.AREA)) do
            if preset.type == 'monster' and preset.class_id == encounter.CLASS then m.data.lair = preset end
          end
        end
        if not m.data.lair then return 'failed', "Andariel's spawn is not in the map data" end
        destination, source = m.data.lair, 'spawn'
      end
      -- Keep subcell jitter from resetting route retries while following a moving boss.
      if not goal or world.distance(goal.observed, destination) > 2.5 then
        goal = {x=math.floor(destination.x),y=math.floor(destination.y),source=source,
          observed={x=destination.x,y=destination.y}}
        m.data.andariel_goal = goal
        print(string.format('andariel: approach %s position (%d,%d)', source, goal.x, goal.y))
      else
        goal.source = source
      end
      walk.purpose = 'hunt:andariel' -- the record's label only
      local status = walk:follow(goal.x, goal.y)
      if watch and walk.issued_frame == watch.frame and walk.issued_game_id == watch.game_id then
        local point = hunt_point(walk, goal)
        if point then
          if watch.goal ~= goal then watch.start, watch.repeats, watch.chasing, watch.leg = nil, nil, nil, nil end
          watch.goal = goal
          watch.attempt = { point=point, x=me.x, y=me.y }
        end
      end
      if (status == 'failed' or status == 'arrived') and source == 'last seen' then
        -- She has moved on from where she was last seen (we came back on
        -- foot, or she followed us part of the way): look in her hall.
        print('andariel: not where she was last seen; trying her hall')
        m.data.andariel_last_seen, m.data.andariel_goal = nil, nil
        return
      end
      if status == 'failed' or status == 'arrived' then
        -- Refresh a stale collision snapshot once; never reset the mover's
        -- retries/door history every tick or renew this allowance after town.
        if not m.data.lair_refreshed then
          m.data.lair_refreshed = true
          map.invalidate('collision')
          status = walk:plan()
        end
        if status == 'failed' or status == 'arrived' then
          if not m.data.andariel_terminal_logged then
            m.data.andariel_terminal_logged = true
            local endpoint = walk.path and walk.path[#walk.path]
            local function position(unit)
              return unit and string.format('%.2f,%.2f',unit.x,unit.y) or 'unavailable'
            end
            print(string.format('andariel: terminal approach boss=%s alive=%s position=(%s) distance=%s los=%s player=(%s) source=%s goal=(%s) endpoint=(%s) status=%s mover=%s refresh_used=%s',
              tostring(andariel and andariel.id),tostring(andariel and andariel.alive),position(andariel),
              tostring(andariel and world.distance(me,andariel)),
              tostring(andariel and map.line_of_sight(me.x,me.y,andariel.x,andariel.y)),position(me),source,
              position(goal),position(endpoint),status,tostring(walk.status),tostring(m.data.lair_refreshed)))
          end
          return 'save_exit', 'Andariel approach ' .. status .. ' without a visible boss after one map refresh'
        end
      end
    end,
  }
end

return encounter
