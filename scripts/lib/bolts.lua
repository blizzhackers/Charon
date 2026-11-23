-- Where the bolts of a Charged Bolt go, as the game itself works it out.
--
-- A volley is not random to the one who casts it: the game seeds each bolt's
-- path from the target's x coordinate and the bolt's number, so the same
-- cast from the same spot at the same target is the same volley every time
-- (the maintainer, watching it: "each bolt from charged bolt travels the same
-- path as the last cast, but each sibling bolt takes a different path").
-- Read from Game.exe 1.14d:
--   Skills_SrvDoFunc_017_ChargedBolt (0x5C9300)  every bolt starts on the
--     caster's own subtile, aimed at the target's
--   SKILL_InitChargedBoltPath (0x5C9290)  seed low = target x + bolt number,
--     high = 666 (0x650E40); path type 10
--   DRLGPATH_BuildRandomizedPathPoints (0x67A240)  one of eight directions
--     toward the target (0x678C10 and the table at 0x6F1518: straight where
--     one offset is at least twice the other, else diagonal), then steps of
--     two subtiles, each straight on or 45 degrees to a side by the low five
--     bits of the seed after low:high = low * 0x6AC690C5 + high
-- So nothing fans out at the caster: a bolt that sidesteps first has already
-- left the line, and which bolts do is known before the cast.
--
-- What is not from the binary: how near a bolt must pass to hit (RADIUS) and
-- how far it lives (TRAVEL). Both are fitted to 139 logged casts in the Den:
-- within four and a half subtiles a cast predicted to put no bolt on its
-- target took 0.13 of a bolt's damage off it, one predicted bolt 1.1, two
-- 1.5, three or more 1.8; from six subtiles on it took 0.2 whatever was
-- predicted.
--
--   local bolts = require('lib.bolts')
--   local on_target, on_others = bolts.volley(me, target, others, count)

local bolts = {}

local RADIUS = 1   -- a bolt passing within this of a monster's subtile hits it
local TRAVEL = 7   -- subtiles of path a bolt covers before it is spent
-- 0x6F1798: the eight directions, east first, turning toward +y.
local VEC = { [0] = { 1, 0 }, { 1, 1 }, { 0, 1 }, { -1, 1 }, { -1, 0 }, { -1, -1 }, { 0, -1 }, { 1, -1 } }
-- 0x6F1518, the first direction of each of its 25 entries: by offset clamped to -2..2, x major.
local MAIN = { [0] = 5, 4, 4, 4, 3, 6, 5, 4, 3, 2, 6, 6, 6, 2, 2, 6, 7, 0, 1, 2, 7, 0, 0, 0, 1 }

-- The direction a volley is sent in for an offset to its target (0x678C10).
function bolts.direction(dx, dy)
  local ax, ay = math.abs(dx), math.abs(dy)
  local clamped = false
  if ax >= 2 * ay then
    dy = dy < 0 and -1 or dy % 2
  elseif ay >= 2 * ax then
    if dx < 0 then dx, clamped = -1, true else dx = dx % 2 end
  end
  if not clamped then dx = dx < -1 and -2 or dx > 1 and 2 or dx end
  dy = dy < -1 and -2 or dy > 1 and 2 or dy
  return MAIN[5 * dx + dy + 12]
end

-- One step of the game's generator: low:high = low * 0x6AC690C5 + high, in
-- halves that a double holds exactly.
local C_HIGH, C_LOW = 0x6AC6, 0x90C5
local function advance(low, high)
  local a1, a0 = math.floor(low / 65536), low % 65536
  local middle = a0 * C_HIGH + a1 * C_LOW
  local bottom = a0 * C_LOW + (middle % 65536) * 65536 + high
  return bottom % 4294967296, a1 * C_HIGH + math.floor(middle / 65536) + math.floor(bottom / 4294967296)
end

-- The turn each step takes by seed.low % 32: left for 0, 3, .. 30, straight
-- for 1, 4, .. 28, right for the rest (31 among them).
local function turn(low)
  local index = low % 32
  if index == 31 then return 1 end
  return index % 3 - 1
end

-- The points of each bolt's path, `steps` steps out: bolts.paths(...)[bolt][point] = { x, y }.
function bolts.paths(cx, cy, tx, ty, count, steps)
  local main = bolts.direction(tx - cx, ty - cy)
  local out = {}
  for bolt = 0, count - 1 do
    local low, high = (tx % 65536 + bolt) % 4294967296, 666
    local x, y = cx, cy
    local points = { { x, y } }
    for _ = 1, steps do
      low, high = advance(low, high)
      local step = VEC[(turn(low) + main) % 8]
      x, y = x + 2 * step[1], y + 2 * step[2]
      points[#points + 1] = { x, y }
    end
    out[bolt + 1] = points
  end
  return out
end

-- How far along the segment a to b (0..1) it first comes within RADIUS of p, or nil.
local function meets(ax, ay, bx, by, px, py)
  local dx, dy = bx - ax, by - ay
  local fx, fy = ax - px, ay - py
  local a, b, c = dx * dx + dy * dy, 2 * (fx * dx + fy * dy), fx * fx + fy * fy - RADIUS * RADIUS
  if c <= 0 then return 0 end
  local root = b * b - 4 * a * c
  if root < 0 then return nil end
  local t = (-b - math.sqrt(root)) / (2 * a)
  return t >= 0 and t <= 1 and t or nil
end

-- One row per bolt: victim 1 is target, 2 is others[1], etc.; misses are {}.
-- Distance is modeled path travel, not measured impact time.
function bolts.contacts(from, target, others, count)
  if policy and policy.bolt_contacts and count>=0 and count<=128 and count==math.floor(count)
    and (not others or #others<128) then
    local targets={target}
    for _,unit in ipairs(others or {}) do targets[#targets+1]=unit end
    return policy.bolt_contacts(from,targets,count)
  end
  -- Preserve older hosts and larger scenes without dropping competing victims.
  local cx, cy = math.floor(from.x), math.floor(from.y)
  local tx, ty = math.floor(target.x), math.floor(target.y)
  local steps = math.ceil(TRAVEL / 2)
  local contacts={}
  for bolt, points in ipairs(bolts.paths(cx, cy, tx, ty, count, steps)) do
    contacts[bolt]={}
    local travelled, spent = 0, false
    for i = 1, #points - 1 do
      local a, b = points[i], points[i + 1]
      local length = math.sqrt((b[1] - a[1]) ^ 2 + (b[2] - a[2]) ^ 2)
      local first, victim = meets(a[1], a[2], b[1], b[2], tx, ty), 1
      for index, unit in ipairs(others or {}) do
        local t = meets(a[1], a[2], b[1], b[2], math.floor(unit.x), math.floor(unit.y))
        if t and (not first or t < first) then first, victim = t, index+1 end
      end
      if first and travelled + first * length <= TRAVEL then
        contacts[bolt]={victim=victim,distance=travelled+first*length}
        spent = true
      end
      travelled = travelled + length
      if spent or travelled >= TRAVEL then break end
    end
  end
  return contacts
end

-- A bolt is spent on its first victim; keep the aggregate interface for callers.
local cache, cached = {}, 0
function bolts.volley(from, target, others, count)
  local key
  if not others or #others == 0 then
    key=math.floor(from.x)..','..math.floor(from.y)..','..math.floor(target.x)..','..math.floor(target.y)..','..count
    if cache[key] then return cache[key],0 end
  end
  local on_target,on_others=0,0
  for _,hit in ipairs(bolts.contacts(from,target,others,count)) do
    if hit.victim==1 then on_target=on_target+1
    elseif hit.victim then on_others=on_others+1 end
  end
  if key then
    if cached > 4000 then cache, cached = {}, 0 end
    cache[key], cached = on_target, cached + 1
  end
  return on_target, on_others
end

return bolts
