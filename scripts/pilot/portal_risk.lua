-- Price a contested return from the last field observation. A new scroll
-- cannot shorten the client's 75-frame just_portaled state (pilot/requests).
--   local risk = require 'pilot.portal_risk'
--   local landing = risk.capture(combat.neural, me, portal, boss, combat:monsters(), sight)
--   if risk.can_return(landing, previous, me, life_floor) then ... end
local world, value = require 'lib.world', require 'lib.value'
local risk = {}
local LOCKOUT_SECONDS = 75 / 25

-- Assume the company pursues without interruption and survives the entire
-- lockout. The ranged share applies even before contact. This is an estimate
-- of expected loss, not a guarantee about actors after the town visit.
function risk.capture(neural, me, portal, boss, monsters, sight)
  if not boss.life_percent or not me.experience then return end
  local loss, found = 0, false
  for _, unit in ipairs(monsters) do
    -- A new angle on return may expose an enemy behind a corner. Include
    -- loaded threats around the portal even when the player has no sight line.
    if unit.area == me.area and unit.x and world.hostile(unit) and world.distance(unit, portal) <= sight then
      if unit.id == boss.id then found = true
      elseif unit.unique or unit.superunique or unit.champion or unit.minion or unit.boss
        or value.is_resurrector(unit) then
        -- A second elite or a shaman can sustain pressure after this horizon.
        return
      end
      local contact, pace = neural.passage_obstacle(unit)
      local delay = math.max(0, world.distance(unit, portal) - contact) / math.max(1, pace)
      local approach = math.min(LOCKOUT_SECONDS, delay)
      loss = loss + value.dps(unit) * (LOCKOUT_SECONDS - approach + value.far_share(unit) * approach)
    end
  end
  if not found then return end
  return { game = charon.game_id(), player = me.id, boss = boss.id, life = boss.life_percent,
    experience = me.experience, loss = loss }
end

function risk.can_return(landing, previous, me, life_floor)
  if not landing or landing.game ~= charon.game_id() or landing.player ~= me.id
    or me.life - landing.loss <= me.max_life * life_floor then return false end
  -- Further attempts must buy damage against the same boss or kills.
  return not previous or (previous.game == landing.game and previous.player == me.id
    and previous.boss == landing.boss
    and (landing.life < previous.life or landing.experience > previous.experience))
end

return risk
