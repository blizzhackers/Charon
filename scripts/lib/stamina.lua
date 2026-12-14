-- Stamina: run with a reserve, then recover it while continuing to walk.
--
--   local stamina = require 'lib.stamina'
--   stamina.upkeep(me)                      -- once per tick, before moving
--   act.move(x, y, stamina.walk(me))          -- every movement request

local stamina = {}
local supplies = require 'lib.supplies'

local WALK_BELOW = 0.20   -- reserve for the movement segment already in progress
local RUN_ABOVE = 0.60    -- rebuild enough for a useful run, avoiding rapid toggles
local DRINK_BELOW = 0.40  -- refill before the walking reserve is exhausted
local RETRY_MS = 3000     -- refused uses must not flood the client
local REFILL_MS = 20000   -- leave an acknowledged potion time to cover travel

local walking = false
local retry_at = 0

local function fraction(me)
  return me.max_stamina > 0 and me.stamina / me.max_stamina or 1
end

-- Exact item disappearance acknowledges the dose; a refill alone may be natural.
function stamina.upkeep(me)
  local t=charon.now()
  local status,receipt=supplies.poll(me,'stamina')
  if status=='done' and receipt.consumed then retry_at=receipt.at+REFILL_MS end
  if not me.alive or me.in_town or status=='pending' or t<retry_at
    or fraction(me)>=DRINK_BELOW or not act.ready() then return false end
  for _,item in ipairs((game.inventory_slots or game.items)()) do
    if item.location=='container' and item.page==0 and item.code=='vps' and supplies.available(item,me) then
      local sent=supplies.use(me,item,'stamina')
      if sent then retry_at=t+RETRY_MS end
      return sent
    end
  end
  return false
end

-- True when the next move should be a walk. Preview leaves the latch alone.
function stamina.walk(me, preview)
  local f = fraction(me)
  local walk = walking
  if walking and f > RUN_ABOVE then walk = false end
  if not walking and f < WALK_BELOW then walk = true end
  if not preview then walking = walk end
  return walk
end

-- Whether she is walking for want of stamina, as last decided by `walk`.
function stamina.walking()
  return walking
end

return stamina
