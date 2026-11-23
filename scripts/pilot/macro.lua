-- The macro network's front end (scripts/pilot/ECONOMY.md section 8): campaign value in game
-- seconds, the local price of gold and the going seconds per experience, through the native
-- scorer, with a strict adapter in place of the scorer's silent clamp.
--
--   local macro = require('pilot.macro').new()            -- the artifact, no residual
--   local q, why = macro:quote{ band = 'pre_credit', x = -120, experience = 1200, obligation = 160 }
--   -- q.value (s), q.price (s/gold, the next gold), q.price_spend (s/gold, the last gold spent),
--   -- q.seconds_per_xp, q.segment = { lo, hi } in gold; nil and a reason when refused
--   local d = macro:difference('pre_credit', -120, -60, 1200)   -- V(-60) - V(-120), one call
--   local m = require('pilot.macro').new(nil, 'floor_pre_credit=40,price_from_8=-0.1')
--
-- Every quote is refused, never clamped: a band the artifact does not carry, an obligation that
-- is not a finite number, cash outside the band's supported knots, experience outside
-- [0, 90180) (level 12 is absorbing), anything that is not a finite number.
local residual = require 'lib.residual'

local macro = {}
macro.__index = macro

local function finite(v) return type(v) == 'number' and v == v and v > -math.huge and v < math.huge end

-- The residual's text split into shifts (lib/residual) and scales (here), each checked against
-- its bound. With nothing in it the artifact itself is returned, by identity.
function macro.apply(weights, text)
  local theta = type(text) == 'table' and text or residual.parse(text)
  local shift, scale, any = {}, {}, false
  local kinds = {}
  for _, d in ipairs(weights.residual or {}) do kinds[d.name] = d end
  for _, d in ipairs(weights.scale or {}) do kinds[d.name] = d end
  for name, value in pairs(theta) do
    local d = kinds[name]
    assert(d, 'macro: ' .. tostring(weights.version) .. ' has no residual direction named ' .. tostring(name))
    assert(math.abs(value) <= d.bound, string.format('macro: %s=%g is outside its bound of %g', name, value, d.bound))
    if d.kind == 'shift' then shift[name] = value else scale[name] = value end
    if value ~= 0 then any = true end
  end
  if not any then return weights, theta, weights.version end
  local played = residual.extend(weights, shift) -- a copy, with the shifts in its biases
  local index = {}
  for i, name in ipairs(played.units) do index[name] = i end
  local labels = {}
  for _, d in ipairs(weights.scale or {}) do
    local value = scale[d.name] or 0
    if value ~= 0 then
      for _, unit in ipairs(d.units) do
        local i = assert(index[unit], 'macro: scale ' .. d.name .. ' names no unit ' .. unit)
        played.w2[i] = played.w2[i] * (1 + value)
      end
      labels[#labels + 1] = d.name .. '=' .. string.format('%.17g', value)
    end
  end
  if #labels > 0 then
    played.version = played.version .. (played.version == weights.version and '+' or ',') .. table.concat(labels, ',')
  end
  return played, theta, played.version
end

-- One input row, by feature name, refused unless every feature is given a finite number in 0..1.
function macro.row(weights, values)
  local row = {}
  for i, name in ipairs(weights.features) do
    local v = values[name]
    if not finite(v) then return nil, 'input ' .. name .. ' is not a finite number' end
    if v < 0 or v > 1 then return nil, string.format('input %s=%.17g is outside 0..1', name, v) end
    row[i] = v
  end
  for name in pairs(values) do
    local known = false
    for _, f in ipairs(weights.features) do if f == name then known = true end end
    if not known then return nil, 'no input named ' .. tostring(name) end
  end
  return row
end

function macro.new(weights, text)
  weights = weights or require 'pilot.macro_weights'
  assert(policy and policy.compile and policy.rank, 'macro requires the native policy binding')
  local played, theta, label = macro.apply(weights, text)
  return setmetatable({ weights = played, artifact = weights, theta = theta, version = label,
    model = policy.compile(played) }, macro)
end

-- The encoded inputs of a state, or nil and why.
function macro:encode(band, x, experience)
  local w = self.artifact
  local b = w.bands[band]
  if not b then return nil, 'unsupported band ' .. tostring(band) end
  if not finite(x) then return nil, 'cash is not a finite number' end
  if not finite(experience) then return nil, 'experience is not a finite number' end
  if x < b.lo then return nil, string.format('x=%.17g below the band support %d', x, b.lo), 'below_support' end
  if x > b.hi then return nil, string.format('x=%.17g above the band support %d', x, b.hi), 'above_support' end
  if experience < 0 or experience > w.encoding.experience_top then
    return nil, 'experience outside 0..' .. w.encoding.experience_top
  end
  local values = { cash = (x - w.encoding.x_lo) / (w.encoding.x_hi - w.encoding.x_lo),
    experience = experience / w.encoding.experience_top }
  for name in pairs(w.bands) do values[name] = name == band and 1 or 0 end
  return macro.row(w, values)
end

local function scores(self, rows)
  local _, s = policy.rank(self.model, rows)
  return s
end

-- V(band, x, xp) in seconds, or nil and why (and a code: 'below_support' or 'above_support').
function macro:value(band, x, experience)
  local row, why, code = self:encode(band, x, experience)
  if not row then return nil, why, code end
  return scores(self, { row })[1] * self.artifact.encoding.out
end

-- V(band, x1, xp) - V(band, x0, xp): the finite difference of whole values, one scorer call.
function macro:difference(band, x0, x1, experience)
  local r0, why0, code0 = self:encode(band, x0, experience)
  if not r0 then return nil, why0, code0 end
  local r1, why1, code1 = self:encode(band, x1, experience)
  if not r1 then return nil, why1, code1 end
  local s = scores(self, { r0, r1 })
  return (s[2] - s[1]) * self.artifact.encoding.out
end

-- The segment of the band's knots that holds x: on the right of x (for the next gold) and on its
-- left (for the last gold spent). At a range end the one side there is used for both.
local function segments(knots, x)
  local right, left
  for i = 1, #knots - 1 do
    if not right and x >= knots[i] and x < knots[i + 1] then right = i end
    if not left and x > knots[i] and x <= knots[i + 1] then left = i end
  end
  return right or left, left or right
end

local function level_segment(levels, xp)
  for L = 1, #levels - 1 do
    if xp >= levels[L] and xp < levels[L + 1] then return L end
  end
end

-- A quote for a campaign state: { band, x, experience, obligation }. Refused (nil, why, code)
-- without a finite obligation, a supported band, cash on the band's support and experience short
-- of level 12.
function macro:quote(state)
  local w = self.artifact
  if type(state) ~= 'table' then return nil, 'no state' end
  if not finite(state.obligation) or state.obligation < 0 then
    return nil, 'no finite obligation for the next leg and its fallback', 'obligation'
  end
  local b = w.bands[state.band]
  if not b then return nil, 'unsupported band ' .. tostring(state.band), 'band' end
  local xp = state.experience
  if finite(xp) and xp >= w.encoding.experience_top then return nil, 'level 12 is reached', 'goal' end
  local here, why, code = self:encode(state.band, state.x, xp)
  if not here then return nil, why, code end
  local ri, li = segments(b.knots, state.x)
  local L = level_segment(w.levels, xp)
  local rows = { here }
  local function add(x, e)
    rows[#rows + 1] = assert(self:encode(state.band, x, e))
    return #rows
  end
  local r0, r1 = add(b.knots[ri], xp), add(b.knots[ri + 1], xp)
  local l0, l1 = add(b.knots[li], xp), add(b.knots[li + 1], xp)
  local e0, e1 = add(state.x, w.levels[L]), add(state.x, w.levels[L + 1])
  local s = scores(self, rows)
  local out = w.encoding.out
  return {
    version = self.version, band = state.band, x = state.x, experience = xp, level = L,
    value = s[1] * out,
    price = (s[r0] - s[r1]) * out / (b.knots[ri + 1] - b.knots[ri]),
    price_spend = (s[l0] - s[l1]) * out / (b.knots[li + 1] - b.knots[li]),
    seconds_per_xp = (s[e0] - s[e1]) * out / (w.levels[L + 1] - w.levels[L]),
    segment = { b.knots[ri], b.knots[ri + 1] },
    provisional = b.provisional,
  }
end

-- The liquidity finite difference the economy module asks for: V(x1) - V(x0) at the state's
-- experience, as a function value(band, x0, x1, experience).
function macro:valuer()
  return function(band, x0, x1, experience) return self:difference(band, x0, x1, experience) end
end

return macro
