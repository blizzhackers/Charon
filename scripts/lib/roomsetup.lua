-- A room the server has shown before filling it, and how it is made to fill it.
--
-- The server fills a room (its preset objects, its monsters) on the frame
-- after it makes the room: one pass over the rooms of the act, after which
-- the act is marked as having nothing new (InitNewRooms, Game.exe 0x52D160;
-- the mark is cleared at 0x52D21D). A room made *during* that pass goes in at
-- the head of the list, behind the pass, and is not noticed. One thing makes
-- a room during it: placing a monster asks how far the spot is from the
-- level's spawn point (SPAWN_FindRandomPositionForMonster 0x54DD2F ->
-- CheckWarpSpawnCoords 0x54DB50 -> FindActSpawnLocation 0x619E50 ->
-- DRLGSPAWN_FindSpawnLocationInLevel 0x66B2B0), which for a level with a
-- waypoint is the waypoint's room, made there and then (InitRoomEx 0x61B730,
-- from DRLGSPAWN_FindWaypointRoomAndCoords 0x66AD80).
--
-- So a level's waypoint room can stand empty, waypoint and all, until the
-- server next makes any room of the act. Walking on makes rooms all the time,
-- and by then it is filled. But where the rooms between the way in and the
-- waypoint were all made in one batch, nothing more is made on the way there,
-- and she stands in the room with no waypoint in it. Seen 2026-11-15 on a
-- map where it happens every time (seed 1328786281, Catacombs Level 2): the
-- server made the room at frame 1084, showed it at 1148, she stood in it at
-- 1460, and it was filled at 1658, when she walked back the way she came and
-- two rooms were made again. Until then this was taken for a waypoint that
-- "is not there" (nine times in Catacombs Level 2, twice in Jail Level 1,
-- against 94 and 89 times it was found).
--
-- What a client can see of it: the server has shown the room, the map lists
-- objects in it, and the client holds none there. What a client can do about
-- it: step into a room next to one the server has not shown yet. That one is
-- made for her, the server's next frame fills every room that is not filled,
-- and the objects are sent when the room is next shown to her.
--
--   local roomsetup = require 'lib.roomsetup'
--   if roomsetup.unfilled(spot) then trip = roomsetup.new(spot) end
--   function tick()
--     local state, why = trip:tick()   -- 'pending', 'done' or 'failed'
--   end
local move = require 'lib.move'
local world = require 'lib.world'

local roomsetup = {}

-- Game frames the client has, standing at the spot with its room shown, to
-- show the room's objects: they come in the frame the room is shown, and ten
-- is what every proved request is given (lib/action).
local ANSWER_FRAMES = 10
local FRAME_MS = 40
-- How near the spot counts as back at it: within its room, in sight of all of it.
local BACK = 10

-- Objects the map lists in the room that `state` describes.
local function listed(state)
  local count = 0
  for _, preset in ipairs(map.presets(state.level)) do
    if preset.type == 'object' and preset.x >= state.x and preset.x < state.x + state.width
      and preset.y >= state.y and preset.y < state.y + state.height then
      count = count + 1
    end
  end
  return count
end

-- True when the room at `spot` is hers or next to hers (so the server has
-- shown it), the map lists objects in it, and the client holds none there.
-- Also returns the room's state and how many objects the map lists.
function roomsetup.unfilled(spot)
  if not (map.room_state and map.fresh_room) then return false end
  local state = map.room_state(spot.x, spot.y)
  if not state or not state.live or not state.near or state.units.object > 0 then return false, state, 0 end
  local count = listed(state)
  return count > 0, state, count
end

local Trip = {}
Trip.__index = Trip

-- A walk into a room beside one the server has not made, and back to `spot`.
function roomsetup.new(spot)
  return setmetatable({ spot = { x = spot.x, y = spot.y }, mover = move.new({purpose = 'waypoint:room fill'}), stage = 'start' }, Trip)
end

function Trip:fail(why)
  self.stage = 'failed'
  print('roomsetup: FAILED: ' .. why)
  return 'failed', why
end

function Trip:tick()
  local me = game.me()
  if self.stage == 'done' or self.stage == 'failed' then return self.stage end
  if self.stage == 'start' then
    local target = map.fresh_room()
    if not target then return self:fail('every room beside one she could step into has been shown already') end
    self.target, self.shown, self.stage = target, map.rooms_shown(), 'out'
    self.mover:to(target.center_x, target.center_y)
    print(string.format('roomsetup: the room at (%d,%d) is shown and holds none of its objects: the server has not filled it. To (%d,%d), %.0f away, in the room beside (%d,%d), which it has not made yet',
      self.spot.x, self.spot.y, target.center_x, target.center_y, world.distance(me, { x = target.center_x, y = target.center_y }),
      target.neighbour_x, target.neighbour_y))
  end
  -- The room's objects are the proof, read from the client's room, and they
  -- may come before she has gone far: any room the server makes fills them
  -- all, one it had dropped and makes again included (first seen: the
  -- waypoint was hers 5.5 seconds after she set off, and the room she was
  -- walking to was still a room away).
  local unfilled, state = roomsetup.unfilled(self.spot)
  if state and state.near and state.units.object > 0 then
    self.stage = 'done'
    print(string.format('roomsetup: the room at (%d,%d) now holds %d objects', self.spot.x, self.spot.y, state.units.object))
    return 'done'
  end
  if self.stage == 'out' then
    -- A room shown for the first time is a room just made: the act has
    -- something new, and its rooms are filled on the server's next frame.
    if map.rooms_shown() > self.shown then
      self.stage = 'back'
      self:home()
      print(string.format('roomsetup: the server has shown a room it had not made before (%d of this level now); back to (%d,%d)',
        map.rooms_shown(), self.spot.x, self.spot.y))
    elseif self.mover.status == 'failed' then
      return self:fail('no way to (' .. self.target.center_x .. ',' .. self.target.center_y .. '): ' .. tostring(self.mover.reason))
    elseif self.mover.status == 'arrived' then
      return self:fail(string.format('she stands at (%.0f,%.0f) beside the room at (%d,%d) and the server has shown nothing new',
        me.x, me.y, self.target.neighbour_x, self.target.neighbour_y))
    else
      self.mover:tick()
      return 'pending'
    end
  end
  -- Back at the spot with its room shown: the objects come in that frame.
  if world.distance(me, self.spot) <= BACK and unfilled then
    self.back_at = self.back_at or charon.now()
    if charon.now() - self.back_at > ANSWER_FRAMES * FRAME_MS then
      return self:fail(string.format('back in the room at (%d,%d), shown, and still without its objects after %d frames',
        self.spot.x, self.spot.y, ANSWER_FRAMES))
    end
    return 'pending'
  end
  self.back_at = nil
  if self.mover.status == 'failed' then
    return self:fail('no way back to (' .. self.spot.x .. ',' .. self.spot.y .. '): ' .. tostring(self.mover.reason))
  end
  if self.mover.status ~= 'moving' then self:home() end
  self.mover:tick()
  return 'pending'
end

-- Back toward the spot: beside it, where the spot is something that fills its own subtile.
function Trip:home()
  local stand = move.beside(self.spot.x, self.spot.y, 3) or self.spot
  self.mover:to(stand.x, stand.y)
end

return roomsetup
