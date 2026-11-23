-- Whether she may make the act boss her objective yet: the build's level gate
-- (`progress_level`) as the programmed progression network
-- (lib/progression_weights.lua), with the residual a training run gives it
-- (store `train.progression`, lib/residual.lua: `levels=-2` lets her go two
-- levels sooner). With no residual it decides as the gate did, on whole levels
-- exactly; the gate is kept beside it as an audit, and a disagreement is
-- logged. A build without a gate has none here either.
--
--   local progression = require 'lib.progression'
--   local short = progression.short(me, build)   -- true: not yet
local residual = require 'lib.residual'
local weights = require 'lib.progression_weights'

local progression = {}
local model, label, trained, index

local function compile()
  if model then return end
  local spec = store and store.get and store.get('train.progression') or nil
  local played
  played, _, label = residual.apply(weights, spec)
  trained = played ~= weights
  if trained then print('progression: playing ' .. label) end
  model = policy.compile(played)
  index = {}
  for i, name in ipairs(weights.features) do index[name] = i end
end

function progression.short(me, build)
  local gate = build and build.progress_level
  if not gate then return false end
  compile()
  local row = {}
  row[index.margin] = math.max(0, math.min(1, (me.level - gate + 15) / 30))
  local _, scores = policy.rank(model, { row })
  local ready = scores[1] > 0.5
  local rule = me.level >= gate
  if ready ~= rule and not trained then
    print(string.format('progression: network %s, gate %s at level %d of %d (score %.4f)',
      tostring(ready), tostring(rule), me.level, gate, scores[1]))
  end
  return not ready
end

return progression
