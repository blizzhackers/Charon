-- What the incumbent logs beside play: the room trail while levelling, idle stands, and
-- the route jobs it advances after the tick.
--
-- Ported from game/act1.lua (lines 5692-5736, 6228-6287) as it stood on 2026-11-23, without change of
-- behaviour (scripts/pilot/ADAPTER.md). The code runs with the pilot's state
-- table as its environment (pilot/state.lua): a name that was a chunk-level local
-- of act1 is a field of that table, shared by every pilot module.
return function(P)
setfenv(1, P)
-- A run that has failed (see combat:stuck) is given up where it stands, with
-- what there is to know about how she came to it. `act1.abort` in the store
-- is for whoever is running her: a failed run is looked at before the next.
-- Where levelling takes her, room by room, for seeing how much of it is
-- going back over ground already covered (the maintainer, 2026-11-14:
-- "during leveling mode can you start tracking the level and room
-- coordinates for rooms she visits so you can analyze backtracking?"). A
-- `room:` line each time she steps into another room of the area she is
-- levelling in: the level, the room's corner and size in subtiles, how many
-- times she has now been in it, the seconds since she came to the area and
-- the ground walked since the last line; and a `rooms:` line for the area
-- when she leaves it.
function bot.rooms_summary()
  local trail = bot.trail
  if not (trail and trail.entries > (trail.told or 0)) then return end
  print(string.format('rooms: %s (level %d): %d rooms, %d entries, %d of them into a room already visited, %.0f subtiles walked in %.0f s, %d kills',
    game.level_name(trail.area), trail.area, trail.rooms, trail.entries, trail.back, trail.walked,
    (now() - trail.started) / 1000, (combat.kills or 0) - trail.kills))
  trail.told = trail.entries
end
function bot.note_room(me)
  local asked, room = pcall(map.current_room)
  if not asked or not room then return end
  local trail = bot.trail
  if not trail or trail.area ~= me.area then
    bot.rooms_summary()
    trail = { area = me.area, visits = {}, entries = 0, rooms = 0, back = 0, walked = 0, marked = 0,
      started = now(), kills = combat.kills or 0, x = me.x, y = me.y }
    bot.trail = trail
  end
  local step = math.sqrt((me.x - trail.x) ^ 2 + (me.y - trail.y) ^ 2)
  if step < 20 then trail.walked = trail.walked + step end -- (a portal or a waypoint is not a walk)
  trail.x, trail.y = me.x, me.y
  local key = room.x .. ',' .. room.y
  if key == trail.key then return end
  trail.key = key
  local visit = (trail.visits[key] or 0) + 1
  trail.visits[key] = visit
  trail.entries = trail.entries + 1
  if visit == 1 then trail.rooms = trail.rooms + 1 else trail.back = trail.back + 1 end
  print(string.format('room: %s (level %d) room (%d,%d %dx%d) visit %d, %.0f s in, %.0f walked since the last, %d kills',
    game.level_name(me.area), me.area, room.x, room.y, room.width, room.height, visit, (now() - trail.started) / 1000,
    trail.walked - trail.marked, (combat.kills or 0) - trail.kills))
  trail.marked = trail.walked
end
-- Route search yields to immediate actions and runs only for the fight that
-- kept control this frame.
function bot.advance_route_jobs(neural,deadline)
  if not neural.deferred_detours and not neural.deferred_escape then return end
  local detour, escape, frame = neural.detour_request, neural.escape_request, charon.frame()
  if not detour and not escape then return end
  if bot:is('portal_heal') or bot:is('save_exit') or not game.ready() then
    if detour then neural:cancel_detour() end
    if escape then neural:cancel_escape() end
    return
  end
  if detour and (combat.fight_frame ~= frame or detour.id ~= combat.target_id) then
    neural:cancel_detour()
    detour = nil
  end
  local me = escape and game.me()
  if escape and (not me or not me.alive or me.in_town or me.area ~= escape.area) then
    neural:cancel_escape()
    escape = nil
  end
  if not deadline or charon.wall() >= deadline then return end
  if detour and not detour.finished then
    trip:release_plan()
    local route = MOVEMENT.route(bot, bot.state)
    if route then route:release_route_job() end
    local mover = explorer and explorer.mover
    if mover and mover.async_doors then mover:release_route_job() end
    neural:advance_detour(me or game.me(),game.unit('monster',detour.id),deadline)
  elseif escape and (neural.escape_job or escape.frame == frame) then
    neural:advance_escape(me,deadline)
  end
end

-- A stand is any second out of town in one place with her neutral: what each
-- owner of the tick held then, once a stand, to find what she waited on.
-- (2026-11-22: of 827 s a run standing with nothing sent, the log named the
-- cause of few; one was 3.2 s after a kill and a pickup with no line at all.)
function bot.watch_idle(frame)
  local IDLE_FRAMES = 25 -- a second of play (a chunk-level local would pass Lua's limit of 200)
  frame = frame or charon.frame and charon.frame() -- (a wrapper may call tick without its arguments)
  local ok, me = pcall(game.me)
  if not ok or not me or not me.alive or me.in_town or not frame then bot.idle_watch = nil; return end
  local w = bot.idle_watch
  if not w or w.x ~= me.x or w.y ~= me.y or w.area ~= me.area or me.mode ~= 1 then
    bot.idle_watch = { x = me.x, y = me.y, area = me.area, since = frame }
    return
  end
  if w.reported or frame - w.since < IDLE_FRAMES then return end
  w.reported = true
  local pick = combat.neural and combat.neural.last_pick
  local mv = trip.mover
  local ex = explorer
  print(string.format('idle: %d frames still in %s at (%.1f,%.1f) area %d: combat %s%s target %s (pick at %s), plan %s; loot item %s mover %s; explore %s mover %s target %s query %s; trip %s mover %s plan %s; ready %s',
    frame - w.since, tostring(bot.state), me.x, me.y, me.area,
    tostring(pick and pick.name), pick and pick.global and ' (no target)' or '', tostring(combat.target_id),
    tostring(pick and pick.frame), tostring(combat.plan and (combat.plan.why or 'yes')),
    tostring(loot.item), tostring(loot.mover and loot.mover.status),
    tostring(ex and ex.level == me.area and 'here' or ex and 'elsewhere'), tostring(ex and ex.mover and ex.mover.status),
    tostring(ex and ex.target and (ex.target.id or ex.target.kind or 'point')), tostring(ex and ex.choice_query ~= nil),
    tostring(trip.status), tostring(mv.status), tostring(mv.route_plan and (mv.route_plan.job and 'job' or 'unbegun')),
    tostring(act.ready())))
end
end
