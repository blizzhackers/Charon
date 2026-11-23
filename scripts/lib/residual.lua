-- A trained correction to a programmed policy network, starting from nothing.
--
-- The network in a weights artifact is written by hand (tools/author_policy_
-- weights.py) and is never changed by training. A residual adds hidden units
-- to it: the artifact names their directions (`residual`: input coefficients
-- and a bias, authored like the rest), and the residual gives each an output
-- weight, the only thing training searches. With every output weight zero the
-- added units contribute exactly nothing (0 x ReLU, added last in the native
-- sum), so the network is the programmed one score for score. A weight must
-- stay inside the direction's `bound`: the search is a small box around the
-- programmed policy, never a free fit.
--
-- A residual is written as text, `name=value` pairs separated by commas
-- (`exposure=3,tempo=-1.5`), so that a harness can pass it on a command line
-- and a log line can say exactly which one played.
--
--   local residual = require 'lib.residual'
--   local weights, theta, label = residual.apply(require 'lib.combat_weights', 'exposure=3')
--   -- weights: a new table with three more units; label: 'combat-v5+exposure=3'
--   residual.apply(w, nil)  -- returns w itself, unchanged, and an empty theta
local residual = {}

-- Parses `name=value,...` into a table of numbers. Nil or blank is no residual.
function residual.parse(text)
  local theta = {}
  if text == nil then return theta end
  assert(type(text) == 'string', 'residual: expected text')
  for pair in text:gmatch('[^,]+') do
    local name, value = pair:match('^%s*([%w_]+)%s*=%s*([-+%d%.eE]+)%s*$')
    assert(name, 'residual: cannot read "' .. pair .. '"')
    assert(theta[name] == nil, 'residual: ' .. name .. ' given twice')
    local number = tonumber(value)
    assert(number and number == number and number > -math.huge and number < math.huge,
      'residual: ' .. name .. ' is not a finite number')
    theta[name] = number
  end
  return theta
end

-- The residual's text in a fixed order (the artifact's), with zeros left out:
-- two residuals that play the same have the same label.
function residual.format(weights, theta)
  local parts = {}
  for _, direction in ipairs(weights.residual or {}) do
    local value = theta[direction.name]
    if value and value ~= 0 then parts[#parts + 1] = direction.name .. '=' .. string.format('%.17g', value) end
  end
  return table.concat(parts, ',')
end

-- The programmed weights with the residual's units appended. A residual with
-- nothing in it returns `weights` itself, so that a run without one is the
-- programmed policy by identity, not merely by arithmetic.
function residual.apply(weights, text)
  local theta = type(text) == 'table' and text or residual.parse(text)
  local known = {}
  for _, direction in ipairs(weights.residual or {}) do known[direction.name] = direction end
  local any = false
  for name, value in pairs(theta) do
    local direction = known[name]
    assert(direction, 'residual: ' .. tostring(weights.version) .. ' has no residual direction named ' .. tostring(name))
    assert(math.abs(value) <= direction.bound,
      string.format('residual: %s=%g is outside its bound of %g', name, value, direction.bound))
    -- A step over whole numbers moved by a fraction would stop being a step.
    assert(not direction.integer or value == math.floor(value),
      'residual: ' .. name .. ' moves a count and must be a whole number')
    if value ~= 0 then any = true end
  end
  if not any then return weights, theta, weights.version end
  local extended = residual.extend(weights, theta)
  return extended, theta, extended.version
end

-- The programmed weights with the residual in them: every `unit` direction
-- appended at the output weight `theta` gives it (0 if none), and every
-- `shift` added to the biases it names. Checked by apply; a test can call it
-- with all zeros to see the result is the programmed network exactly.
function residual.extend(weights, theta)
  local inputs = #weights.features
  local extended = { version = weights.version, features = weights.features, b2 = weights.b2,
    w1 = {}, b1 = {}, w2 = {}, units = {} }
  for i, v in ipairs(weights.w1) do extended.w1[i] = v end
  for i, v in ipairs(weights.b1) do extended.b1[i] = v end
  for i, v in ipairs(weights.w2) do extended.w2[i] = v end
  for i, v in ipairs(weights.units or {}) do extended.units[i] = v end
  local unit_index = {}
  for i, name in ipairs(extended.units) do unit_index[name] = i end
  for _, direction in ipairs(weights.residual) do
    if direction.kind == 'shift' then
      local value = theta[direction.name] or 0
      for unit, per in pairs(direction.per) do
        local i = assert(unit_index[unit], 'residual: shift ' .. direction.name .. ' names no unit ' .. unit)
        extended.b1[i] = extended.b1[i] + per * value
      end
    end
  end
  for _, direction in ipairs(weights.residual) do
    if direction.kind ~= 'shift' then
      assert(#direction.w1 == inputs, 'residual: direction ' .. direction.name .. ' has the wrong number of inputs')
      for i = 1, inputs do extended.w1[#extended.w1 + 1] = direction.w1[i] end
      extended.b1[#extended.b1 + 1] = direction.bias
      extended.w2[#extended.w2 + 1] = theta[direction.name] or 0
      extended.units[#extended.units + 1] = 'residual ' .. direction.name
    end
  end
  local label = residual.format(weights, theta)
  extended.version = label ~= '' and weights.version .. '+' .. label or weights.version
  return extended
end

return residual
