-- Whether to ration mana and take the staff to the target, decided by the
-- programmed stance network (lib/stance_weights.lua) with the residual a
-- training run gives it (store `train.stance`, lib/residual.lua).
--
-- The network was written from the rule lib/neural_combat.lua played by
-- (RATION there), and with no residual it decides as that rule does: exactly
-- on whole numbers, and outside a 1/1000 rise at the pool and harm thresholds
-- (tests/script_stance.lua). The rule is kept beside it as an audit: every
-- decision where the two differ is counted, and logged while there is no
-- residual (when they should agree), so parity is watched in live play too.
-- What makes rationing possible at all (a weapon in reach, a spell to save,
-- not a boss) stays outside the network, as a mask.
--
--   local stance = require('lib.stance').new(RATION)
--   local ration = stance:decide{ potions = 3, pool = .4, saving = false, blows = 2, pack = 0, harm = .05 }
local residual = require 'lib.residual'
local weights = require 'lib.stance_weights'

local stance = {}
stance.__index = stance

-- A decision is 'ration' when every one of the network's five steps is on.
local ON = 4.5

function stance.new(rule)
  assert(policy and policy.compile and policy.rank, 'stance requires the native policy binding')
  local spec = store and store.get and store.get('train.stance') or nil
  local played, _, label = residual.apply(weights, spec)
  if played ~= weights then print('stance: playing ' .. label) end
  local index = {}
  for i, name in ipairs(weights.features) do index[name] = i end
  return setmetatable({ model = policy.compile(played), index = index, rule = rule, label = label,
    trained = played ~= weights, decisions = 0, rationed = 0, disagreements = 0 }, stance)
end

-- The rule the network was written from, at the programmed thresholds.
function stance:by_rule(s)
  local r = self.rule
  return s.potions < r.plenty and s.pool < (s.saving and r.saved or r.keep) and s.blows <= r.swings
    and s.pack <= r.pack and s.harm <= r.harm
end

function stance:decide(s)
  local row, i = {}, self.index
  row[i.potions] = math.max(0, math.min(s.potions, 8)) / 8
  row[i.pool] = math.max(0, math.min(s.pool, 1))
  row[i.saving] = s.saving and 1 or 0
  row[i.blows] = (s.blows ~= s.blows and 10 or math.max(0, math.min(s.blows, 10))) / 10
  row[i.pack] = math.max(0, math.min(s.pack, 4)) / 4
  row[i.harm] = s.harm ~= s.harm and 1 or math.max(0, math.min(s.harm, 1))
  local _, scores = policy.rank(self.model, { row })
  local ration = scores[1] > ON
  self.decisions = self.decisions + 1
  if ration then self.rationed = self.rationed + 1 end
  local rule = self:by_rule(s)
  if rule ~= ration then
    self.disagreements = self.disagreements + 1
    if not self.trained then
      print(string.format('stance: network %s, rule %s (score %.4f) at potions=%d pool=%.4f saving=%s blows=%s pack=%d harm=%.4f',
        tostring(ration), tostring(rule), scores[1], s.potions, s.pool, tostring(s.saving), tostring(s.blows), s.pack, s.harm))
    end
  end
  return ration
end

function stance:report()
  print(string.format('stance: tally %s decisions=%d rationed=%d disagreements_with_rule=%d',
    self.label, self.decisions, self.rationed, self.disagreements))
end

return stance
