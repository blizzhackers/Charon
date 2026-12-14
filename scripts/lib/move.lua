-- Follows map waypoints one tick at a time.
--
--   local move = require 'lib.move'
--   local mover = move.new()
--   mover:to(x, y)          -- or mover:to_level(levelId)
--   mover:follow(x, y)      -- bind this point, then advance it on subsequent ticks
--   function tick() local status = mover:tick() end  -- 'moving', 'arrived', 'failed'
--
-- move.new{avoid = function() return {{x=, y=, radius=}, ...} end} plans
-- around that ground when a way round exists that is not much longer
-- (map.path's avoid option); mover.detour tells whether the route in hand
-- does, and mover.through whether zones were given that it could not avoid.
-- async_routes = true advances point and level routes in tick.
-- active_attempt_watch restarts an attempt after another active client move takes over.
-- purpose = 'kind:detail' labels every request the mover sends (lib/intent);
-- an owner may change mover.purpose between legs. Nothing reads it to decide.
--
-- Each waypoint is requested with act.move, which runs the client's own short
-- range path finding with local prediction. Closed doors on the way are opened.
-- A waypoint that makes no progress is retried, then the whole route is planned
-- again from the current position.

local move = {}
local stamina = require 'lib.stamina'
local action = require 'lib.action'
local intent = require 'lib.intent'

move.__index = move

local ARRIVE_DISTANCE = 2.5
local STUCK_MS = 1500
local REPLANS = 4
-- Route job work a tick and the native wall limit. A unit cost about 0.7 us live
-- (2026-11-22), so 8192 is about 6 ms: a typical 25,000-unit trip search finishes
-- in four frames rather than a hundred at the native default of 256, and the
-- planning window's remaining time still bounds a live frame.
local ROUTE_WORK_MAX, ROUTE_MS_MAX = 8192, 16
local REFUSAL_MS = 300 -- let local traffic change without flooding native path requests
local MIN_STEP = 3     -- short native requests can recover where a long waypoint is refused
local NEAR_STEP = 1.5  -- a refused waypoint this near is skipped, not planned around
local DOOR_SEARCH = 40   -- subtiles: closed doors considered when no path exists
local DOOR_REACH = 5     -- open a door from this close
local DOOR_BYPASS_RADIUS = 2 -- prefer nearby routes outside the failed door's center
local DOOR_TIMEOUT = 20000
-- What breaks and stands in her way is broken (the maintainer's rule): a
-- barrel, an urn or a casket on the next leg of the route, before the step
-- is refused, and whatever of the kind stands beside a step that was. Two
-- barrels in a cellar doorway refused every step until the route gave up,
-- four times, and the game was left for a new one.
local BREAK_REACH = 3.5  -- how near a refused step's obstacle is looked for
local BREAK_AHEAD = 7    -- how far along the next leg a breakable is gone for
local BREAK_BESIDE = 2.5 -- and how far to the side of it: her own width and the object's
local WALK_SPEED = 9     -- native walking subtiles per second, as for waypoint/NPC approach budgets
local BREAKS = 12        -- per route: more than that is a storeroom, not a way
-- Objects.txt OperateFn of what breaks when struck (see lib/containers.lua).
-- 5 is the plain barrel of the Barracks and the Jail (object class 7): left
-- out, it stood beside 751 refused steps in the log, and in a Jail doorway
-- one refused every step for two minutes until the maintainer broke it by
-- hand (2026-11-15). 7, the barrel that explodes (class 11), is not struck.
local BREAKABLE = { [5] = true, [18] = true, [29] = true, [51] = true }

local function distance(ax, ay, bx, by)
  return math.sqrt((ax - bx) ^ 2 + (ay - by) ^ 2)
end
move.distance = distance

-- Whether (x, y) can actually be walked up to: the planned path must end
-- within `within` of it. map.path settles for the nearest walkable cell when
-- the goal is out of reach (inside a barred cell, across a gap), which would
-- otherwise look like arrival.
function move.reachable(x, y, within)
  local me = game.me()
  local ok, path = pcall(map.path, x, y)
  if not ok or not path then return false end
  local last = path[#path] or me
  return distance(last.x, last.y, x, y) <= (within or 2.5)
end

-- Where to stand beside something that fills its own subtile (a waypoint, a
-- portal, a chest): the walkable cell within `reach` of (x, y) that is
-- nearest to her, or nil when there is none. Asked for the thing's own cell
-- the path finder answers "target is not walkable", which is true: until
-- 2026-11-15 the waypoint states asked for exactly that every tick, took
-- the refusal for nothing, and rode only when she happened to stand within
-- a click of it already.
function move.beside(x, y, reach)
  local me = game.me()
  reach = reach or 3
  local span = math.ceil(reach)
  local best, best_distance
  for dy = -span, span do
    for dx = -span, span do
      local away = dx * dx + dy * dy
      if away > 0 and away <= reach * reach then
        local cx, cy = math.floor(x) + dx, math.floor(y) + dy
        local asked, walkable = pcall(map.walkable, cx, cy)
        if asked and walkable then
          local d = distance(me.x, me.y, cx + 0.5, cy + 0.5)
          if not best_distance or d < best_distance then best, best_distance = { x = cx, y = cy }, d end
        end
      end
    end
  end
  return best
end

-- A closed door within reach that lies toward `point`, or nil.
function move.closed_door_ahead(me, point, tried, objects)
  for _, object in ipairs(objects or game.units('object')) do
    if object.door and object.mode == 0 and object.x and not (tried or {})[object.id] then
      local d = distance(me.x, me.y, object.x, object.y)
      local dx, dy = point.x - me.x, point.y - me.y
      local length = dx * dx + dy * dy
      local projection = length > 0 and ((object.x - me.x) * dx + (object.y - me.y) * dy) / length or -1
      local sideways = length > 0 and math.abs((object.x - me.x) * dy - (object.y - me.y) * dx) / math.sqrt(length) or math.huge
      -- A route can cross a wide door away from its center; require a blocked
      -- segment before considering those extra subtiles beside the route.
      if d < 6 and projection > 0 and projection <= 1
        and (sideways <= 2 or (sideways <= 4 and not map.line_of_sight(me.x, me.y, point.x, point.y))) then
        return object
      end
    end
  end
end

local function object_now(id)
  for _, object in ipairs(game.units('object')) do if object.id == id then return object end end
end

local function unopened_door_zone(self, me)
  local door = self.unopened_door
  if door.area == me.area then
    local current
    if game.unit then current = game.unit('object', door.id) else current = object_now(door.id) end
    if current and current.door and current.mode == 0 and current.x == door.x and current.y == door.y then
      return {door}
    end
  end
  self.unopened_door = nil
end

function move.new(options)
  -- Named for where it was made, so that a route search it holds can be traced
  -- (map.route_job_holder: one search is open at a time for every mover).
  local made = debug.getinfo(2, 'Sl')
  return setmetatable({
    step = options and options.step or 15,
    status = 'idle',
    shared_doors = options and options.tried_doors, -- doors a parent mover already tried
    avoid = options and options.avoid,
    avoid_cost = options and options.avoid_cost,
    async_routes = options and options.async_routes,
    async_doors = options and options.async_doors,
    active_attempt_watch = options and options.active_attempt_watch,
    owner = options and options.owner
      or (made and (tostring(made.short_src):match('[^/\\]+$') or '?') .. ':' .. tostring(made.currentline)) or 'move',
    purpose = options and options.purpose, -- the record's label only (lib/intent)
    via = options and options.via,
  }, move)
end

function move:plan(keep_progress)
  if self:owns_object() then
    self.replan_pending, self.replan_keep_progress = true, keep_progress
    return self.status
  end
  self.replan_pending = nil
  if self.door_mover then self.door_mover:stop(); self.door_mover = nil end
  local pending = self.route_plan
  if pending then
    self:release_route_job()
    self.route_plan = nil
  end
  if self.async_routes then
    -- Refreshing avoid zones must retain a pending initial plan's clock reset.
    self.route_plan = { keep_progress = keep_progress and (not pending or pending.keep_progress) }
    self.path, self.issued, self.admitted_index, self.door = nil, nil, nil, nil
    self.detour, self.through, self.reason, self.status = nil, nil, nil, 'moving'
    return self.status
  end
  local me = game.me()
  local path, why
  local zones, cost
  if self.avoid then zones, cost = self.avoid() end
  if zones and #zones == 0 then zones = nil end
  local options = { step = self.route_step or self.step, avoid = zones, avoid_cost = cost or self.avoid_cost }
  if self.level then path, why = map.path_to_level(self.level, options)
  else path, why = map.path(self.x, self.y, options) end
  return self:finish_plan(me, path, why, zones ~= nil, keep_progress)
end

function move:release_route_job()
  if self.async_doors and self.door_mover then self.door_mover:release_route_job() end
  local plan = self.route_plan
  if plan and plan.job then
    plan.job:close()
    plan.job, plan.area, plan.found = nil, nil, nil
  end
end

function move:tick_route_plan(me, frame)
  if frame and self.route_plan_frame == frame then return self.status end
  self.route_plan_frame = frame
  local plan, deadline = self.route_plan, self.route_deadline
  if not plan.job then
    if deadline and charon.wall() >= deadline then return self.status end
    local zones, cost
    if self.avoid then zones, cost = self.avoid() end
    if zones and #zones > 64 then
      local first = {}
      for i = 1, 64 do first[i] = zones[i] end
      zones = first
    end
    if zones and #zones == 0 then zones = nil end
    local avoiding_threats = zones ~= nil
    -- A combined avoid search could fall back through an otherwise avoidable threat.
    if not zones and self.unopened_door then zones = unopened_door_zone(self, me) end
    local options = { step = self.route_step or self.step, avoid = zones, owner = self.owner:sub(1, 31) }
    if avoiding_threats then options.avoid_cost = cost or self.avoid_cost end
    local job, why
    if deadline and charon.wall() >= deadline then return self.status end
    if self.level then job, why = map.begin_level_path(self.level, options)
    else job, why = map.begin_path(self.x, self.y, options) end
    if not job then
      if why ~= 'busy' then error('begin route: ' .. tostring(why)) end
      -- Who holds the one route search, each time that changes and every 5 s it does not.
      local holder = map.route_job_holder and map.route_job_holder()
      local key = holder and (tostring(holder.owner) .. '@' .. tostring(holder.frame)) or 'none'
      if key ~= self.busy_key or charon.now() - (self.busy_logged or 0) >= 5000 then
        self.busy_key, self.busy_logged = key, charon.now()
        print(string.format('move: route search for %s waits: slot held by %s since frame %s (%s)', self.owner,
          tostring(holder and holder.owner), tostring(holder and holder.frame), tostring(holder and holder.state)))
      end
      return self.status
    end
    self.busy_key = nil
    plan.job, plan.area, plan.avoid = job, me.area, avoiding_threats
    self.route_begins = (self.route_begins or 0) + 1
    return self.status
  end
  local ok, status, spent, phase, why_stale, step_ms = true, 'found'
  if not plan.found then
    if deadline then
      local remaining = deadline - charon.wall()
      if remaining <= 0 then return self.status end
      ok, status, spent, step_ms, phase, why_stale = pcall(plan.job.step, plan.job, ROUTE_WORK_MAX, math.min(remaining, ROUTE_MS_MAX))
    else
      ok, status, spent, step_ms, phase, why_stale = pcall(plan.job.step, plan.job)
    end
    if ok then
      plan.work, plan.steps = (plan.work or 0) + (spent or 0), (plan.steps or 0) + 1
      plan.ms = (plan.ms or 0) + (step_ms or 0)
      if phase then plan.phase = phase end
    end
  end
  if ok and status == 'running' then return self.status end
  self.route_ended = ok and tostring(status) .. (why_stale and ('/' .. why_stale) or '') or 'error'
  if ok then
    -- Route search outcomes and their work, for the travel diagnostics.
    local key = tostring(status) .. (why_stale and ('/' .. why_stale) or '')
    local tally = self.route_tally or {}
    self.route_tally = tally
    local entry = tally[key] or { n = 0, work = 0, ms = 0 }
    tally[key] = entry
    entry.n, entry.work, entry.ms = entry.n + 1, entry.work + (plan.work or 0), entry.ms + (plan.ms or 0)
  end
  if ok and status == 'found' then plan.found = true end
  -- Leave completed output and terminal retries for a tick with time left. A found
  -- route's result rechecks the native anchor before it can become our path.
  if ok and status ~= 'stale' and deadline and charon.wall() >= deadline then return self.status end
  local path, why = nil, status
  if ok and status == 'found' then
    local detail, _, detour
    ok, path, detail, _, detour = pcall(plan.job.result, plan.job)
    if not ok then why = path
    elseif path then why = detour
    else why = detail end
  end
  self:release_route_job()
  if not ok then error(why) end
  if why == 'stale' then return self.status end
  self.route_plan = nil
  return self:finish_plan(me, path, why, plan.avoid, plan.keep_progress)
end

function move:finish_plan(me, path, why, avoid, keep_progress)
  self.detour = path ~= nil and why == true
  self.through = path ~= nil and avoid and why ~= true
  self.path, self.index, self.issued, self.admitted_index = path, 1, nil, nil
  if not keep_progress then self.progress_at = charon.now() end
  self.best = path and path[1]
    and distance(me.x, me.y, path[1].x, path[1].y) or math.huge
  self.tick_frame = charon.frame and charon.frame()
  self.tick_x, self.tick_y = me.x, me.y
  self.door = nil
  if not path then
    -- No way through: a closed door may be what blocks it. Take the one that
    -- costs the least detour (to it, then on to the goal), walk up to it, open
    -- it and plan again once it has opened (see tick).
    local best, best_cost
    for _, object in ipairs(game.units('object')) do
      if object.door and object.mode == 0 and object.x and not (self.tried_doors or {})[object.id] then
        local reach = distance(me.x, me.y, object.x, object.y)
        if reach < DOOR_SEARCH then
          local cost = reach + (self.x and distance(object.x, object.y, self.x, self.y) or 0)
          if not best_cost or cost < best_cost then best, best_cost = object, cost end
        end
      end
    end
    if best then
      self.door, self.door_since = {id=best.id}, charon.now()
      self.tried_doors = self.tried_doors or {}
      self.tried_doors[best.id] = true
      self.door_mover = nil
      self.status = 'moving'
      return self.status
    end
    self.status, self.reason = 'failed', why
  elseif #path == 0 then
    self.status = 'arrived'
  else
    self.status = 'moving'
  end
  return self.status
end

-- An unbroken barrel, urn or the like on the way from her to `point`: within
-- BREAK_AHEAD of her, and no farther than BREAK_BESIDE from the line. Or nil.
function move.breakable_on_way(me, point, tried)
  local dx, dy = point.x - me.x, point.y - me.y
  local length = math.sqrt(dx * dx + dy * dy)
  if length < 0.1 then return nil end
  local best, best_along
  for _, object in ipairs(game.units('object')) do
    if object.x and object.mode == 0 and BREAKABLE[object.operate] and not (tried or {})[object.id] then
      local ox, oy = object.x - me.x, object.y - me.y
      local along = (ox * dx + oy * dy) / length
      local beside = math.abs(ox * dy - oy * dx) / length
      if along >= 0 and along <= math.min(BREAK_AHEAD, length + BREAK_BESIDE) and beside <= BREAK_BESIDE
        and (not best_along or along < best_along) then
        best, best_along = object, along
      end
    end
  end
  return best
end

-- An unbroken barrel, urn or the like within reach on the side of `point`, or nil.
function move.breakable_ahead(me, point, tried)
  local best, best_distance
  for _, object in ipairs(game.units('object')) do
    if object.x and object.mode == 0 and BREAKABLE[object.operate] and not (tried or {})[object.id] then
      local d = distance(me.x, me.y, object.x, object.y)
      local toward = (object.x - me.x) * (point.x - me.x) + (object.y - me.y) * (point.y - me.y) >= 0
      if d <= BREAK_REACH and toward and (not best_distance or d < best_distance) then
        best, best_distance = object, d
      end
    end
  end
  return best
end

function move:interact(object, kind)
  local me = game.me()
  local id, mode, area, x, y = object.id, object.mode, me.area, object.x, object.y
  local blocked = map.walkable and not map.walkable(x, y)
  local function context()
    local current = game.me()
    return current.area == area and current.alive ~= false
  end
  local function cleared()
    local room = map.room_state and map.room_state(x, y)
    return blocked and room and room.live and room.near and room.level == area
      and map.walkable(x, y)
  end
  self.tried_objects = self.tried_objects or {}
  self.tried_objects[id] = true
  if object.door then
    self.tried_doors = self.tried_doors or {}
    self.tried_doors[id] = true
  end
  self.object_action = action.new {
    name = kind,
    ready = function() return act.ready() and context(), 'player cannot interact here' end,
    send = function()
      local current = object_now(id)
      if not current then return false, 'object is no longer client-held' end
      intent.purpose, intent.step = self.purpose, object.door and 'door' or 'break'
      return act.interact(current)
    end,
    done = function()
      if not context() then return false end
      local current = object_now(id)
      return current and current.mode ~= mode or (not current and cleared())
    end,
    broken = function()
      if not context() then return 'player left the area or is dead' end
      if not object_now(id) then return 'object is no longer client-held; clearance unproved' end
    end,
    busy = function() return action.interacting(2, id) end,
    limit = math.ceil(distance(me.x, me.y, x, y) / WALK_SPEED * 25) + 10,
    seen = function()
      local current = object_now(id)
      return 'id=' .. id .. ' mode=' .. tostring(current and current.mode) .. ' area=' .. tostring(game.me().area)
    end,
  }
  if object.door then
    self.object_action.door = {id=id, x=x, y=y, radius=DOOR_BYPASS_RADIUS, area=area,
      start_x=math.floor(me.x), start_y=math.floor(me.y)}
  end
  self.issued = nil
  self.object_action:tick()
  return self.status
end

function move:poll_object(defer_route)
  local request = self.object_action
  local status, why = request:tick()
  if status == 'pending' then return self.status end
  self.object_action = nil
  if status == 'failed' then
    local door = request.door
    if self.async_routes and door and request.busy_from then
      local me = game.me()
      if me.area == door.area and math.floor(me.x) == door.start_x and math.floor(me.y) == door.start_y then
        -- This approach ended in its starting cell. The cached grid treats
        -- the doorway as open, so ask the same route planner for a way around it.
        self.unopened_door = door
      end
    end
    self.replans = self.replans + 1
    self.reason = why
    if self.replans > REPLANS then self.status, self.admitted_index = 'failed', nil; return self.status end
  else
    self.progress_at = charon.now() -- observed object change, never a sent request
  end
  map.invalidate(status == 'done' and 'collision' or nil)
  if defer_route then
    if not self.replan_pending then self.replan_pending, self.replan_keep_progress = true, true end
    return self.status
  end
  if self.replan_pending then return self:plan(self.replan_keep_progress) end
  return self:plan(true)
end

function move:owns_object()
  if self.object_action then return true, self end
  if self.door_mover then return move.owns_object(self.door_mover) end
end

function move:interrupt_object(why)
  self.replan_pending = nil
  if self.door_mover then
    if self.async_doors then self.door_mover:release_route_job() end
    self.door_mover:interrupt_object(why)
    self.door_mover.status, self.door_mover.path, self.door_mover.admitted_index = 'idle', nil, nil
    self.door_mover = nil
  end
  if self.object_action then
    -- This ends our observation, not the server's operation. The caller's
    -- next movement/interaction preempts deferred intent; survival is not held.
    if self.object_action.state == 'pending' then
      self.object_action:finish('failed', 'interrupted: ' .. why)
    end
    self.object_action = nil
  end
end

function move:to(x, y)
  self:interrupt_object('route replaced')
  self.x, self.y, self.level = x, y, nil
  self.breaks, self.tried_objects = 0, {}
  self.replans, self.tried_doors = 0, self.shared_doors
  self.unopened_door = nil
  self.route_step, self.retry_at = self.step, nil
  return self:plan()
end

-- A terminal result belongs to its requested point, never the caller's next goal.
function move:follow(x, y)
  if self.level or self.x ~= x or self.y ~= y or self.status == 'idle' then return self:to(x, y) end
  return self:tick()
end

function move:to_level(level)
  self:interrupt_object('route replaced')
  self.x, self.y, self.level = nil, nil, level
  self.breaks, self.tried_objects = 0, {}
  self.replans, self.tried_doors = 0, self.shared_doors
  self.unopened_door = nil
  self.route_step, self.retry_at = self.step, nil
  return self:plan()
end

function move:stop()
  self:interrupt_object('route stopped')
  self:release_route_job()
  self.status, self.path, self.route_plan, self.admitted_index = 'idle', nil, nil, nil
  self.detour, self.through, self.unopened_door = nil, nil, nil
end

local function issued_motion(self, me, point, frame)
  local game_id = charon.game_id and charon.game_id()
  if self.issued ~= self.index or not frame or not game_id or game_id == 0 or type(me.id) ~= 'number'
    or self.issued_player_id ~= me.id or self.issued_area ~= me.area or self.issued_game_id ~= game_id
    or not self.issued_frame or self.issued_frame > frame or not game.motion then return end
  local motion = game.motion()
  local native_frame = frame
  if charon.client_frame then
    native_frame = charon.client_frame()
    if not motion or motion.game_id ~= game_id or motion.area ~= me.area
      or motion.target_token_present ~= false then return end
  end
  if not native_frame or not motion or motion.frame ~= native_frame or motion.player_id ~= me.id or not motion.active
    or motion.pending_action ~= 0 or motion.queued_action == 0x13 or motion.target_token_present
    or motion.path_target ~= nil or motion.mode ~= me.mode
    or (motion.mode ~= 2 and motion.mode ~= 3 and motion.mode ~= 6)
    or motion.goal_x ~= point.x or motion.goal_y ~= point.y then return end
  return motion
end

local function displaced_intent(self, me)
  if self.issued ~= self.index or self.admitted_index ~= self.index or not self.issued_game_id
    or self.issued_player_id ~= me.id or self.issued_area ~= me.area
    or not game.motion or not charon.client_frame or not charon.game_id
    or charon.game_id() ~= self.issued_game_id then return false end
  local motion = game.motion()
  if not motion or motion.frame ~= charon.client_frame() or motion.game_id ~= self.issued_game_id
    or motion.player_id ~= me.id or motion.area ~= me.area or motion.mode ~= me.mode or not motion.active
    or (motion.mode ~= 2 and motion.mode ~= 3 and motion.mode ~= 6)
    or motion.pending_action ~= 0 or motion.queued_action == 0x13
    or motion.target_token_present ~= false or motion.path_target ~= nil then return false end
  local point = self.path[self.index]
  return type(motion.goal_x) == 'number' and type(motion.goal_y) == 'number'
    and (motion.goal_x ~= point.x or motion.goal_y ~= point.y)
end

-- Optional bias from the live coordinate leg only; never plan or renew a route.
function move:heading(me)
  local frame = charon.frame and charon.frame()
  local point = self.path and self.path[self.index]
  if self.status ~= 'moving' or not point or self.door or self.door_mover or self.object_action
    or self.replan_pending or not frame or (self.tick_frame ~= frame and self.tick_frame ~= frame-1)
    or not self.tick_x or not self.tick_y or distance(me.x,me.y,self.tick_x,self.tick_y) > ARRIVE_DISTANCE
    or (self.level and self.level == me.area) then return end
  local motion = issued_motion(self,me,point,frame)
  if not motion or type(motion.waypoint_x) ~= 'number' or type(motion.waypoint_y) ~= 'number' then return end
  local waypoint = {x=motion.waypoint_x,y=motion.waypoint_y}
  if waypoint.x == math.floor(me.x) and waypoint.y == math.floor(me.y) then return end
  if move.closed_door_ahead(me,waypoint) then return end
  return {x=waypoint.x+0.5-me.x,y=waypoint.y+0.5-me.y}
end

function move:tick()
  if self.status ~= 'moving' then return self.status end
  local me = game.me()
  local frame = charon.frame and charon.frame()
  local resumed = frame and self.tick_frame and frame > self.tick_frame + 1
  local displaced = resumed and distance(me.x, me.y, self.tick_x, self.tick_y) > ARRIVE_DISTANCE
  self.tick_frame, self.tick_x, self.tick_y = frame, me.x, me.y
  if self.async_doors and self.door_mover then self.door_mover.route_deadline = self.route_deadline end
  if self.object_action then return self:poll_object() end
  if self.door_mover and move.owns_object(self.door_mover) then
    self.door_mover:tick()
    return self.status
  end
  if self.replan_pending then return self:plan(self.replan_keep_progress) end
  if self.door then
    local door = object_now(self.door.id)
    if not door then
      self.reason = 'door is no longer client-held'
      return self:plan(true)
    end
    if door.mode ~= 0 then
      map.invalidate('collision')
      return self:plan(true)
    end
    if charon.now() - self.door_since > DOOR_TIMEOUT then
      -- Not this one: try the next door, if any.
      self.door = nil
      return self:plan()
    end
    if distance(me.x, me.y, door.x, door.y) > DOOR_REACH then
      -- Walk up to it first; clicking from afar leaves it to the client's
      -- short-range path finding.
      if not self.door_mover then
        -- Shares our tried doors: no door hunting in circles.
        self.door_mover = move.new({ step = self.step, tried_doors = self.tried_doors, purpose = self.purpose,
          via = 'door', async_routes = self.async_doors, async_doors = self.async_doors })
        if self.async_doors then self.door_mover.route_deadline = self.route_deadline end
        self.door_mover:to(door.x, door.y)
      end
      if self.door_mover:tick() ~= 'failed' then return self.status end
    end
    if act.ready() then
      if self.door_mover then self.door_mover:stop(); self.door_mover = nil end
      return self:interact(door, 'open route door')
    end
    return self.status
  end
  if self.level and me.area == self.level then
    self:release_route_job()
    self.route_plan = nil
    self.status, self.admitted_index = 'arrived', nil
    return self.status
  end
  if self.route_plan then return self:tick_route_plan(me, frame) end
  if resumed then
    -- Combat/loot owns skipped frames; its movement can leave our old waypoints behind.
    if self.active_attempt_watch and not displaced and displaced_intent(self, me) then
      self.admitted_index = nil -- Arm a fresh deadline on the accepted resend, preserving route retries.
    end
    self.issued = nil -- replace another owner's command even when displacement was small
    if displaced then
      print(string.format('move: resuming route from %.0f,%.0f after interruption', me.x, me.y))
      self.after = 'resume' -- the record's label for the next request (lib/intent)
      return self:plan()
    end
  end
  local point = self.path[self.index]
  local d = distance(me.x, me.y, point.x, point.y)
  -- A nearby corner can still hide the next segment. Smooth ordinary spacing
  -- points only when movement clearance proves the onward segment is open.
  local reached = math.floor(me.x) == point.x and math.floor(me.y) == point.y
  local next_point = self.path[self.index + 1]
  if reached or (d <= ARRIVE_DISTANCE and (not next_point or (map.line_clear
    and map.line_clear(me.x, me.y, next_point.x, next_point.y)))) then
    self.index = self.index + 1
    self.best, self.progress_at = math.huge, charon.now()
    if self.index > #self.path then
      -- Level routes end just inside the border; arrival is the area change.
      self.status = self.level and 'moving' or 'arrived'
      if self.level then return self:plan() end
      return self.status
    end
    point = self.path[self.index]
    d = distance(me.x, me.y, point.x, point.y)
  end
  if d < self.best - 0.5 then
    self.best, self.progress_at = d, charon.now()
  elseif self.admitted_index == self.index and act.ready() and charon.now() - self.progress_at > STUCK_MS then
    -- A waypoint beside her that the game accepts and does not walk is
    -- passed over like one it refuses. In a Tower cellar doorway every
    -- route began with a step of 0.8 subtiles, taken and not walked: five
    -- plans each to three patches, a minute, and the game given up, six
    -- times running on that character's map (twenty minutes of a run).
    if self.index < #self.path and d < NEAR_STEP then
      print(string.format('move: step of %.1f to (%d,%d) not walked; on to the next waypoint', d, point.x, point.y))
      self.index, self.issued, self.after = self.index + 1, nil, 'replan'
      self.best, self.progress_at = math.huge, charon.now()
      return self.status
    end
    self.replans = self.replans + 1
    print(string.format('move: no progress at (%.1f,%.1f) toward (%d,%d), %.1f away, mode %s, route %d/%d, replan %d/%d, step %d',
      me.x, me.y, point.x, point.y, d, tostring(me.mode), self.index, #self.path, self.replans, REPLANS,
      self.route_step or self.step))
    if self.replans > REPLANS then
      self.status, self.reason, self.admitted_index = 'failed', 'stuck', nil
      return self.status
    end
    self.after = 'replan'
    map.invalidate('collision') -- doors and objects may have changed
    return self:plan()
  end
  -- Door requests do not count as movement progress: refusal must reach the
  -- same finite replan limit as any other obstruction.
  local door = move.closed_door_ahead(me, point, self.tried_doors)
  if door then
    if act.ready() then return self:interact(door, 'open route door') end
    return self.status
  end
  -- Issue each waypoint once while its matching client motion remains active.
  local now = charon.now()
  local idle = me.mode == 1 or me.mode == 5
  -- What breaks and stands on this leg is broken on the way, not run into.
  if (self.breaks or 0) < BREAKS and now >= (self.retry_at or 0) and act.ready() then
    local blocker = move.breakable_on_way(me, point, self.tried_objects)
    if blocker then
      self.breaks = (self.breaks or 0) + 1
      print(string.format('move: %s on the way to (%d,%d); breaking it', tostring(blocker.name or blocker.id), point.x, point.y))
      return self:interact(blocker, 'break route blocker')
    end
  end
  -- The same waypoint again is the same packet again, which the client drops
  -- within 200 ms (see lib/services.lua): repeats wait longer than that.
  local due = self.issued ~= self.index or (idle and now - self.issued_at > 250)
    or now - self.issued_at > 1000
  if due and now >= (self.retry_at or 0) and act.ready() then
    if not idle and issued_motion(self,me,point,frame) then return self.status end
    intent.purpose, intent.step = self.purpose, self.issued == self.index and 'resend' or self.after or self.via
    if act.move(point.x, point.y, stamina.walk(me)) == false then
      local blocker = (self.breaks or 0) < BREAKS and move.breakable_ahead(me, point, self.tried_objects)
      if blocker then
        self.breaks = (self.breaks or 0) + 1
        print(string.format('move: step to (%d,%d) refused beside %s; breaking it', point.x, point.y,
          tostring(blocker.name or blocker.id)))
        return self:interact(blocker, 'break route blocker')
      end
      -- A waypoint beside her that the game will not take is passed over
      -- for the one after it: no new route starts anywhere else. On one
      -- map every route out of the Blood Moor's entrance began with a step
      -- of under a subtile, each was refused, and three games in a row
      -- ended there.
      if self.index < #self.path and distance(me.x, me.y, point.x, point.y) < NEAR_STEP then
        print(string.format('move: step of %.1f to (%d,%d) refused; on to the next waypoint',
          distance(me.x, me.y, point.x, point.y), point.x, point.y))
        self.index, self.issued, self.after = self.index + 1, nil, 'replan'
        return self.status
      end
      self.replans = self.replans + 1
      print(string.format('move: refused at (%.2f,%.2f) to (%d,%d), mode %s, route %d/%d, replan %d/%d, step %d',
        me.x, me.y, point.x, point.y, tostring(me.mode), self.index, #self.path,
        self.replans, REPLANS, self.route_step or self.step))
      -- What stands there, the first time: the log is where a blocker gets its name.
      if self.replans == 1 then
        for _, object in ipairs(game.units('object')) do
          if object.x and distance(me.x, me.y, object.x, object.y) <= 8 then
            print(string.format('move:   beside %s (class %s, operate %s, mode %s) at (%d,%d), %.1f away', tostring(object.name),
              tostring(object.class_id), tostring(object.operate), tostring(object.mode), object.x, object.y,
              distance(me.x, me.y, object.x, object.y)))
          end
        end
      end
      self.issued, self.after = nil, 'replan'
      if self.replans > REPLANS then
        self.status, self.reason, self.admitted_index = 'failed', 'movement refused', nil
        return self.status
      end
      self.route_step = math.min(self.route_step or self.step,
        math.max(MIN_STEP, math.floor((self.route_step or self.step) / 2)))
      self.retry_at = now + REFUSAL_MS
      map.invalidate('collision')
      return self:plan(true)
    end
    -- An interruption can clear issued and make a resend due on the same leg.
    if self.admitted_index ~= self.index then
      self.admitted_index, self.progress_at, self.best = self.index, now, d
    end
    self.issued, self.issued_at, self.after = self.index, now, nil
    self.issued_player_id, self.issued_area, self.issued_frame = me.id, me.area, frame
    self.issued_game_id = charon.game_id and charon.game_id()
  end
  return self.status
end

return move
