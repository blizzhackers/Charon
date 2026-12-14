-- The macro network's front end (scripts/pilot/ECONOMY.md section 8): campaign value in game
-- seconds, the local price of gold and the going seconds per experience, through the native
-- scorer, with a strict adapter in place of the scorer's silent clamp.
--
--   local macro = require('pilot.macro').new()            -- the artifact, no residual
--   local q, why, code = macro:quote{ band = 'pre_credit', x = -120, experience = 1200, obligation = 160 }
--   -- q.value (s), q.price (s/gold, the next gold), q.price_spend (s/gold, the last gold spent),
--   -- q.seconds_per_xp, q.segment = { lo, hi } in gold, q.decides (false: shadow only)
--   local quoter = macro:quoter()        -- what scripts/pilot/economy.lua is given
--   local d, meta = quoter.difference('pre_credit', -120, -60, 1200, 160)   -- V(-60) - V(-120)
--   local m = require('pilot.macro').new(nil, 'floor_pre_credit=40,price_from_8=-0.1')  -- diagnostic
--
-- Every quote is refused, never clamped: a band the artifact does not carry, an obligation that
-- is not a finite nonnegative number, cash outside the band's active support, experience outside
-- [0, 90180), anything that is not a finite number. A proved goal (level 12 with the Den's
-- reward, which the caller proves) is a refusal of its own, `goal`, apart from the domain ones.
-- What may decide: a band whose authority is `screening` (the opening band), at zero residual.
-- A band marked `advisory` (the two later bands, e1-sol-1) and any nonzero residual quote for
-- the log only (`decides = false`).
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
  if not any then return weights, theta, weights.version, false end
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
  return played, theta, played.version, true
end

-- The encoding the artifact must carry, recomputed from its own bands: the cash range is the union
-- of the supports, and the one-hot inputs are exactly the bands.
local function check_encoding(w)
  local lo, hi, n = math.huge, -math.huge, 0
  for _, b in pairs(w.bands) do lo, hi, n = math.min(lo, b.lo), math.max(hi, b.hi), n + 1 end
  assert(w.encoding.x_lo == lo and w.encoding.x_hi == hi, 'macro: the cash encoding is not the union of the supports')
  local listed = {}
  for _, name in ipairs(w.encoding.one_hot or {}) do
    assert(w.bands[name], 'macro: one-hot input ' .. tostring(name) .. ' names no band')
    listed[name] = true
  end
  assert(#(w.encoding.one_hot or {}) == n, 'macro: the one-hot inputs are not exactly the bands')
  for name in pairs(w.bands) do assert(listed[name], 'macro: band ' .. name .. ' has no one-hot input') end
end

-- One input row, by feature name, refused unless every feature is given a finite number in 0..1
-- and the band inputs are strictly one-hot (one exactly 1, the others exactly 0).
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
  local ones = 0
  for _, name in ipairs(weights.encoding.one_hot) do
    local v = values[name]
    if v ~= 0 and v ~= 1 then return nil, string.format('band input %s=%.17g is not 0 or 1', name, v) end
    ones = ones + v
  end
  if ones ~= 1 then return nil, 'the band inputs are not one-hot (' .. ones .. ' set)' end
  return row
end

-- The residual's effect on each band's coordinate: a floor shift theta moves the knots and the
-- support by theta (L'(x) = L(x - theta)); the active support is that, intersected with the cash
-- the encoding can represent.
local function active_bands(w, theta)
  local out = {}
  for name, b in pairs(w.bands) do
    local s = theta['floor_' .. name] or 0
    local lo, hi = math.max(b.lo + s, w.encoding.x_lo), math.min(b.hi + s, w.encoding.x_hi)
    local knots = { lo }
    for _, k in ipairs(b.knots) do
      if k + s > lo and k + s < hi then knots[#knots + 1] = k + s end
    end
    knots[#knots + 1] = hi
    out[name] = { lo = lo, hi = hi, knots = knots, shift = s, scale = 1 + (theta['price_' .. name] or 0) }
  end
  return out
end

function macro.new(weights, text)
  weights = weights or require 'pilot.macro_weights'
  assert(policy and policy.compile and policy.rank, 'macro requires the native policy binding')
  check_encoding(weights)
  local played, theta, label, moved = macro.apply(weights, text)
  return setmetatable({ weights = played, artifact = weights, theta = theta,
    version = label .. '@' .. tostring(weights.calibration), residual_zero = not moved,
    active = active_bands(weights, theta), model = policy.compile(played) }, macro)
end

-- Whether a quote of this band may decide anything: its authority is screening and the residual
-- is zero (the raced artifact). Otherwise its quotes are for the log.
function macro:decides(band)
  local b = self.artifact.bands[band]
  return b ~= nil and not b.advisory and self.residual_zero
end

-- The encoded inputs of a state, or nil, why and a code.
function macro:encode(band, x, experience)
  local w = self.artifact
  local b = self.active[band]
  if not b then return nil, 'unsupported band ' .. tostring(band), 'band' end
  if not finite(x) then return nil, 'cash is not a finite number', 'input' end
  if not finite(experience) then return nil, 'experience is not a finite number', 'input' end
  if x < b.lo then return nil, string.format('x=%.17g below the band support %.17g', x, b.lo), 'below_support' end
  if x > b.hi then return nil, string.format('x=%.17g above the band support %.17g', x, b.hi), 'above_support' end
  if experience < 0 or experience > w.encoding.experience_top then
    return nil, 'experience outside 0..' .. w.encoding.experience_top, 'input'
  end
  local values = { cash = (x - w.encoding.x_lo) / (w.encoding.x_hi - w.encoding.x_lo),
    experience = experience / w.encoding.experience_top }
  for _, name in ipairs(w.encoding.one_hot) do values[name] = name == band and 1 or 0 end
  local row, why = macro.row(w, values)
  if not row then return nil, why, 'input' end
  return row
end

local function scores(self, rows)
  local _, s = policy.rank(self.model, rows)
  return s
end

-- V(band, x, xp) in seconds, or nil, why and a code.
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

-- The segment of the active knots that holds x: on the right of x (for the next gold) and on its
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

-- The state checks every public quote path shares: a finite nonnegative obligation, a supported
-- band, no proved goal. Returns nil or why and a code.
local function refuse(self, band, obligation, goal, experience)
  if goal == true then return 'the goal is proved', 'goal' end
  if not finite(obligation) or obligation < 0 then
    return 'no finite obligation for the next leg and its fallback', 'obligation'
  end
  if not self.active[band] then return 'unsupported band ' .. tostring(band), 'band' end
  if finite(experience) and experience >= self.artifact.encoding.experience_top then
    -- Level 12's experience with the reward still pending is outside v0's quoted domain; it is
    -- not the goal, which the caller proves.
    return 'experience at or above ' .. self.artifact.encoding.experience_top .. ' is outside the quoted domain', 'experience_top'
  end
end

-- A quote for a campaign state: { band, x, experience, obligation, goal }. Refused (nil, why,
-- code) without a finite obligation, a supported band, cash on the band's active support and
-- experience in the quoted domain, or with the goal proved.
function macro:quote(state)
  local w = self.artifact
  if type(state) ~= 'table' then return nil, 'no state', 'input' end
  local why, code = refuse(self, state.band, state.obligation, state.goal, state.experience)
  if why then return nil, why, code end
  local b = self.active[state.band]
  local xp = state.experience
  local here, why2, code2 = self:encode(state.band, state.x, xp)
  if not here then return nil, why2, code2 end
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
  local band = w.bands[state.band]
  return {
    version = self.version, band = state.band, x = state.x, experience = xp, level = L,
    value = s[1] * out,
    price = (s[r0] - s[r1]) * out / (b.knots[ri + 1] - b.knots[ri]),
    price_spend = (s[l0] - s[l1]) * out / (b.knots[li + 1] - b.knots[li]),
    seconds_per_xp = (s[e0] - s[e1]) * out / (w.levels[L + 1] - w.levels[L]),
    segment = { b.knots[ri], b.knots[ri + 1] },
    provisional = band.provisional, authority = band.authority, advisory = band.advisory,
    decides = self:decides(state.band),
  }
end

-- The bound above the support: from x >= hi no gain exceeds the value at hi, which holds only for
-- the artifact as authored (a nonnegative monotone tail declared by the generator) at zero
-- residual. Returns { hi, value_hi } or nil and why.
function macro:tail(band)
  local b = self.artifact.bands[band]
  if not b then return nil, 'unsupported band ' .. tostring(band) end
  if not self.residual_zero then return nil, 'a residual moves the tail: no bound' end
  local t = b.tail
  if not (t and t.nonnegative and t.monotone and finite(t.value_hi)) then return nil, 'no declared tail' end
  return { hi = t.hi, value_hi = t.value_hi }
end

-- What scripts/pilot/economy.lua is given: plain functions over the same checks as `quote`.
--   difference(band, x0, x1, experience, obligation, goal) -> d, meta | nil, why, code
--   tail(band) -> { hi, value_hi } | nil, why
-- meta = { version, decides, advisory, authority }.
function macro:quoter()
  local self_ = self
  return {
    version = self.version,
    decides = function(band) return self_:decides(band) end,
    difference = function(band, x0, x1, experience, obligation, goal)
      local why, code = refuse(self_, band, obligation, goal, experience)
      if why then return nil, why, code end
      local d, why2, code2 = self_:difference(band, x0, x1, experience)
      if d == nil then return nil, why2, code2 end
      local b = self_.artifact.bands[band]
      return d, { version = self_.version, decides = self_:decides(band), advisory = b.advisory, authority = b.authority }
    end,
    tail = function(band) return self_:tail(band) end,
  }
end

return macro
