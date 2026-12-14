-- Primary-target share of a Charged Bolt volley in the measured-distance model.
-- local landing, version = require('pilot.volley_yield').landing(neural.volley_landing, 'range_gain=0.02')
local residual = require 'lib.residual'
local programmed = require 'lib.bolt_yield_weights'
local yield = {}

function yield.landing(incumbent, text)
  local played, _, label = residual.apply(programmed, text)
  if played == programmed then return incumbent, label end

  -- The two learnable units are affine on disjoint regimes. Read their total
  -- corrections at unit input once per game. Taking the difference from the
  -- programmed network retains the incumbent's floating-point arithmetic.
  local bounds = {{1,0}, {0,1}}
  local _, initial = policy.rank(policy.compile(programmed), bounds)
  local _, updated = policy.rank(policy.compile(played), bounds)
  local range_delta, close_delta = updated[1]-initial[1], updated[2]-initial[2]
  local function landing(entry, distance)
    local share = incumbent(entry, distance)
    if entry.name ~= 'Charged Bolt' or entry.spread ~= 2.5 then return share end
    local correction = close_delta
    if distance > programmed.point_blank_distance then
      correction = range_delta*math.min(1, programmed.plateau_distance/distance)
    end
    -- At a residual limit the two native scores can differ by a rounding unit.
    return math.max(0, math.min(1, share + correction))
  end
  return landing, label
end

return yield
