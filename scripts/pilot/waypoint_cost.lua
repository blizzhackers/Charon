-- Compare a stop on the way down with one return by waypoint.
--   local q = require('pilot.waypoint_cost').new(wp, exit, rewalk, pace)
--   local skip = q:step(map, charon.wall, deadline) -- nil while the quote is pending
local quote = {}
quote.__index = quote

local WORK = 16384 -- cap heap work even under a simulated clock

local function retain(reason)
  print('waypoint: keep Catacombs waypoint, route quote ' .. tostring(reason))
  return false
end

function quote.new(waypoint, exit, rewalk, pace)
  return setmetatable({ x = math.floor(waypoint.x), y = math.floor(waypoint.y),
    goal_x = math.floor(exit.x), goal_y = math.floor(exit.y), rewalk = rewalk, pace = pace }, quote)
end

function quote:close()
  if self.job then self.job:close(); self.job = nil end
end

function quote:step(map, clock, deadline)
  local function remaining()
    return deadline and clock and math.min(16, deadline - clock()) or 0
  end
  -- The existing waypoint is the fallback whenever the optional comparison
  -- cannot run. An exhausted frame must never hold up the trip indefinitely.
  if not map.begin_detour or remaining() <= 0 then self:close(); return retain('unavailable') end
  if not self.job then
    self.job, self.capture = map.begin_detour(self.x, self.y, self.goal_x, self.goal_y, true)
    if not self.job then return retain(self.capture) end
  end
  local ms = remaining()
  if ms <= 0 then return end
  local status = self.job:step(WORK, ms)
  if status == 'running' or (status == 'found' and remaining() <= 0) then return end
  local route, why
  if status == 'found' then route, why = self.job:result() end
  self:close()
  if not route then return retain(why or status) end

  -- A return from the waypoint starts on a different part of the floor.
  -- Credit only the walk it saves through the *next* stairs, and never
  -- charge for using a waypoint she could elect to ignore.
  local extra = route.extra / self.pace
  local saved = math.max(0, self.rewalk + (route.direct - route.via_to_goal) / self.pace)
  print(string.format('waypoint: walk via=%.1f+%.1f direct=%.1f detour=%.2fs return=%.2fs rewalk=%.2fs capture=%.3fms',
    route.to_via, route.via_to_goal, route.direct, extra, saved, self.rewalk, self.capture or 0))
  return extra > saved
end

return quote
