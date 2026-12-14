-- Choose a meeting point on the approach side of the boss-room door.
--
--   local gate = require('pilot.gate_pull').find(me, boss, map.doors(me.area))
--   local point, distance = gate:meeting(me, trail, setback)
--
-- The gate only changes the destination of an already approved lure. It
-- neither identifies the room she is in nor filters targets on the way in.
local gate_pull = {}
gate_pull.__index = gate_pull
local world = require 'lib.world'

function gate_pull.find(me, boss, doors)
  if not (boss and boss.x and boss.y) then return end
  local distance = world.distance(me, boss)
  local door, length = world.nearest(doors, boss, function(d)
    return d.y and world.distance(me, d) < distance
  end)
  if not door or length == 0 then return end
  return setmetatable({
    x = door.x, y = door.y,
    nx = (door.x - boss.x) / length, ny = (door.y - boss.y) / length,
  }, gate_pull)
end

local function depth(gate, point)
  return (point.x - gate.x) * gate.nx + (point.y - gate.y) * gate.ny
end

function gate_pull:meeting(me, trail, setback)
  if depth(self, me) >= 0 then return end
  -- Use an actually visited point. The line normal to the doorway can
  -- end in a pillar or on the wrong side of a wall.
  for i = #trail - 1, 1, -1 do
    local p = trail[i]
    if depth(self, p) >= setback then return p, world.distance(me, p) end
  end
end

-- A fresh step toward the meeting point is evidence of pursuit. The
-- boss must still be on the far side, with no guard past the door or
-- within immediate reach. The caller owns hazard and movement checks.
function gate_pull:closing(me, point, boss, previous, monsters, reach, sight)
  if not boss or not boss.alive or not boss.x or not boss.y or boss.area ~= me.area
    or not previous or previous.id ~= boss.id or previous.frame ~= charon.frame() - 1
    or depth(self, point) < 0 or depth(self, boss) >= 0
    or world.distance(boss, point) >= world.distance(previous, point) then return false end
  for _, u in ipairs(monsters) do
    if u.area == me.area and u.x and u.y and u.id ~= boss.id and world.hostile(u) then
      local d = world.distance(me, u)
      if d <= reach or (d <= sight and depth(self, u) >= 0) then return false end
    end
  end
  return true
end

return gate_pull
