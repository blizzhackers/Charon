-- Observed net life loss during continuous potion healing in a field fight.
-- local history = require('pilot.combat_delivery').new()
local delivery = {}
delivery.__index = delivery
local FRAMES = 25 -- one second of game logic; include both life endpoints
local RING = FRAMES + 1

function delivery.new()
  return setmetatable({hp={}, count=0}, delivery)
end

function delivery:observe(frame, me, healing, floor_fraction, near, mixed)
  if self.frame ~= frame-1 or self.player ~= me.id or self.area ~= me.area
    or self.pool ~= me.max_life or self.level ~= me.level or not near then
    self.count, self.healing_frames, self.last_mixed = 0, 0, nil
  end
  self.frame, self.player, self.area, self.pool, self.level = frame, me.id, me.area, me.max_life, me.level
  self.net = 0
  if not near or not me.alive or me.in_town or me.life <= 0 or me.max_life <= 0 then
    self.count, self.healing_frames = 0, 0
    return
  end
  local slot = frame % RING
  self.hp[slot] = me.life
  self.count = math.min(RING, self.count + 1)
  self.healing_frames = healing and math.min(RING, (self.healing_frames or 0) + 1) or 0
  self.margin = math.max(0, me.life / me.max_life - floor_fraction)
  if mixed then self.last_mixed = frame end
  self.melee_only = not self.last_mixed or frame-self.last_mixed > FRAMES
  if self.count < RING then return end
  local first, middle = (frame-FRAMES)%RING, (frame-13)%RING
  if self.healing_frames == RING then
    -- A single large hit in either half cannot establish sustained depletion.
    self.net = math.max(0, math.min((self.hp[first]-self.hp[middle])*FRAMES/12,
      (self.hp[middle]-me.life)*FRAMES/13)) / me.max_life
  end
end

-- Measured rates are conditional on the recent pack persisting. Charge the
-- original pressure through the first commitment; only then use the modeled
-- ratio at the firing position. A quick pack finish cuts the exposure short.
function delivery:price(scorer, row, seconds, held, pressure_ratio)
  local time = math.min(seconds, held)
  -- Life lost while missiles or fire were present remains observed. Moving
  -- away from a melee unit alone cannot explain how much of it is avoided.
  local exposed = self.melee_only and time + (seconds-time)*pressure_ratio or seconds
  scorer:set(row, 'net_loss', self.net*exposed)
  scorer:set(row, 'life_margin', self.margin)
end

return delivery
