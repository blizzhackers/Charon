-- A short diversion while the client is already running a proved travel leg.
--   local passage = require('pilot.passage').new()
--   if passage:continue(me, combat, trip, deadline) then return end
--   if passage:try(me, combat, trip, deadline) then return end
--
-- The predicted second leg prices rejoining the route. It never authorizes a
-- future command. After a diversion the trip resumes from the actual pose.
local passage = {}
passage.__index = passage
local world = require 'lib.world'
local intent = require 'lib.intent'
local stamina = require 'lib.stamina'
local MAX_MS = 1.5 -- one local query inside the pilot's remaining 8 ms window
local MAX_DISKS = 32 -- native limit, never drop a nearby obstacle to fit it
local WINDOW = 20 -- native search radius around the current cell

function passage.new()
  return setmetatable({},passage)
end

local function eligible(me,c,trip,deadline)
  local mover = trip.mover
  if not deadline or not map.passage or not act.move_observed or not charon.client_frame
    or not me.alive or me.mode ~= 3 or me.cursor_item or c.plan or c:is_pinned(me)
    or mover.status ~= 'moving' or mover.replan_pending or mover.door or mover.door_mover
    or mover.object_action or not mover.path or not mover.index or not act.ready()
    or #(c.missile_lanes or {}) > 0 or #(c.ground_hazards or {}) > 0
    or stamina.walk(me,true) or charon.wall() >= deadline then return end
  return mover.path[mover.index]
end

local function route(me,c,goal,deadline,straight)
  local pace, lock = c.neural.passage_motion()
  local disks = {}
  for _,u in ipairs(c:monsters()) do
    -- Open borders can put the next footprint in a neighboring level.
    if world.hostile(u) then
      if not u.x or not u.y then return end
      local radius, speed = c.neural.passage_obstacle(u)
      -- Skip only disks unable to touch the entire candidate window.
      if math.max(math.abs(me.x-u.x), math.abs(me.y-u.y)) <= WINDOW+1+radius+lock*speed then
        if #disks >= MAX_DISKS then return end
        disks[#disks+1] = {x=u.x,y=u.y,radius=radius,pace=speed}
      end
    end
  end
  local remaining = deadline - charon.wall()
  if remaining <= 0 then return end
  local p = map.passage{x=goal.x,y=goal.y,pace=pace,detour_s=straight and 0 or lock,
    horizon_s=lock,disks=disks,max_ms=math.min(remaining,MAX_MS)}
  if p and p.game_id == charon.game_id() and p.capture_frame == charon.client_frame()
    and p.player_id == me.id and p.area == me.area and p.start_x == me.x and p.start_y == me.y
    and charon.wall() < deadline then return p end
end

local function distance(me,p)
  return (me.x-p.x-.5)^2+(me.y-p.y-.5)^2
end

local straight = require('pilot.straight').segment

local function retain(self,me,trip,point,p)
  self.active = {point=point,hop=trip.hop,x=p.x,y=p.y,distance=distance(me,p),game=p.game_id,
    player=me.id,area=me.area,frame=p.capture_frame,revision=p.map_revision}
end

function passage:continue(me,c,trip,deadline)
  local leg = self.active
  if not leg then return false end
  self.active = nil
  local point = eligible(me,c,trip,deadline)
  if point ~= leg.point or trip.hop ~= leg.hop or leg.game ~= charon.game_id()
    or leg.player ~= me.id or leg.area ~= me.area or charon.client_frame() ~= leg.frame+1
    or (math.floor(me.x)==leg.x and math.floor(me.y)==leg.y) then return false end
  local d = distance(me,leg)
  local motion = game.motion()
  if d >= leg.distance or not straight(motion,leg,me.id,leg.frame+1)
    or motion.area ~= me.area or motion.game_id ~= leg.game
    or motion.map_revision ~= leg.revision then return false end
  local current = route(me,c,leg,deadline,true)
  if not current or not current.direct or current.map_revision ~= leg.revision then return false end
  leg.frame, leg.distance, self.active = motion.frame, d, leg
  return true
end

function passage:try(me,c,trip,deadline)
  local point = eligible(me,c,trip,deadline)
  if not point or point == self.attempted or not trip:dodge_heading(me) then return end
  local motion = game.motion()
  if not straight(motion,point,me.id,charon.client_frame()) or motion.game_id ~= charon.game_id()
    or motion.area ~= me.area then return end
  local p = route(me,c,point,deadline,false)
  if not p or p.map_revision ~= motion.map_revision then return end
  -- Let only this proved request continue. Servicing the trip now could
  -- advance its waypoint and send a different, unchecked command.
  if p.direct then
    retain(self,me,trip,point,p)
    return true
  end
  if not act.ready() or charon.wall() >= deadline then return end
  self.attempted = point
  intent.purpose, intent.step = 'travel:passage', 'via'
  local sent, receipt = act.move_observed(p.x,p.y,false)
  if sent and receipt and receipt.status == 'active_exact' and receipt.same_context == true
    and receipt.matched_before == false and receipt.game_id == p.game_id and receipt.player_id == me.id
    and receipt.area == me.area and receipt.x == p.x and receipt.y == p.y and receipt.walk == false
    and receipt.frame == p.capture_frame and receipt.map_revision == p.map_revision
    and straight(receipt.motion,p,me.id,p.capture_frame) then
    retain(self,me,trip,point,p)
  end
  print(string.format('passage: frame %d via %d,%d to %d,%d extra %.3fs work %d reads %d %s',
    p.capture_frame,p.x,p.y,point.x,point.y,p.extra_s,p.work,p.reads,receipt and receipt.status or 'unconfirmed'))
  return true -- one attempt owns the tick even when the request was refused
end

return passage
