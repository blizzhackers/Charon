-- The step beside the target taken first (pilot arms `closefirst` and `closeall`, field
-- `close_step` = 'first' or 'all': pilot/arms.lua; contract P1, work/yarb/council/p4-contracts.md
-- Part 5 as amended by p4-screen2-sol.md "P1 contract"). Where the incumbent would cast Charged
-- Bolt at its target from range although its own step up beside that target is on offer and not
-- refused for danger, the step is what is executed, and the shipped F1 hold (pilot/facehold.lua,
-- shared, not copied) lets it be walked before the next volley.
--
-- Swapped in by reference when the pilot is made (game/pilot.lua), on the combat instance:
--
--   local arm = require('pilot.closefirst').new(deps)
--   P.combat.neural.rank, P.combat.neural.choose = arm.rank, arm.choose
--
-- The rank capture. `rank` stands in for neural:rank (lib/neural_combat.lua:1695), calls it once,
-- unchanged, and keeps what it returned: the candidates, their rows and final scores (after the
-- second pass it may make), and the winner's index. The capture is cleared at the start of every
-- choose (facehold's `begin`), so only the decision's own ranking can be read.
--
-- The substitution, on a local decision with no hold taken or ended that tick (all else: the
-- incumbent's decision in force):
--   - the capture is there, and its winner is the decision's own action;
--   - that winner is the fanned bolt: family 'bolt', name 'Charged Bolt', with her more than 2.5
--     subtiles from the target;
--   - it is no finishing cast: its own row's `finish` (the incumbent's clamp of what it lands
--     over what the target has left) is under 1;
--   - the same decision's `close` (the step up beside this target) is among the ranked
--     candidates, with a final score finite and above -5 (the policy's flat refusal);
--   - on the close row the active model's unit `grave_exposure` is inactive, and for
--     `closefirst` also `heavy_exposure`: a unit is active when its preactivation, b1 + w1 . row
--     (lib/combat_weights.lua, with the run's residual), is above 0;
--   - and the units, summed through their output weights, give the close row the score the
--     native scorer gave it (else the model read is not the model played: evidence missing).
-- Then the executed action is that close candidate itself. The hold arms on it as on any close
-- the incumbent executes.
--
-- Log lines (prefix the arm's name):
--   `<arm>: step for the bolt at target=<id> from <d> (margin <m>; heavy=<0|1>) game=<g> frame=<f>`
--      each substitution: the bolt's score less the step's, and whether the step's heavy unit
--      was active (closeall's added band);
--   `<arm>: kept the bolt (<cause>) at target=<id> from <d>`, at most once a second a cause,
--      for finisher, flat, grave, heavy, unoffered (no close among the candidates) and evidence;
--   the hold's lines (`close leg`, `held`, `released`, `cast`, `no cast`) under the arm's name,
--      a substituted leg marked `(substituted)`.
--
-- Plain Lua over explicit inputs (scripts/pilot/DESIGN.md section 10). `deps`:
--   variant          'first' or 'all'
--   weights          the network played: residual.apply(combat_weights, train.residual), as
--                    neural.new makes it (features, w1, b1, w2, b2, units)
--   rank(policy, actions, rows)   the incumbent's neural.rank
--   now(), frame(), game_id(), motion(), unit(id), state(), line_clear(...)   as facehold's
--   log(line)
local facehold = require('pilot.facehold')

local closefirst = {}

closefirst.FAR = 2.5        -- beyond this the volley lands about half of what it lands beside
closefirst.FLAT = -5        -- the policy's flat refusal (lib/neural_combat.lua: scores <= -5)
closefirst.QUIET_MS = 1000  -- a `kept the bolt` line at most this often for each cause
closefirst.SCORE_EPS = 1e-6 -- the units' sum against the native score

local function distance(a, b) return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2) end

function closefirst.new(deps)
  local name = deps.variant == 'all' and 'closeall' or 'closefirst'
  local heavy_too = deps.variant ~= 'all'
  local w = deps.weights
  local n = #w.features
  local unit_index, feature_index = {}, {}
  for u, unit in ipairs(w.units or {}) do unit_index[unit] = u end
  for i, feature in ipairs(w.features) do feature_index[feature] = i end
  local GRAVE, HEAVY, FINISH = unit_index.grave_exposure, unit_index.heavy_exposure, feature_index.finish
  assert(GRAVE and HEAVY and FINISH, 'closefirst: the network has no grave_exposure, heavy_exposure or finish')
  local log = deps.log
  local capture
  local said = {}
  local swapped -- the close candidate executed in place of the winner this tick (for its leg line)
  local counts = { substituted = 0, heavy = 0, kept = {} }

  local function preactivation(row, u)
    local v = w.b1[u]
    for i = 1, n do v = v + (w.w1[(u - 1) * n + i] or 0) * (row[i] or 0) end
    return v
  end
  local function score_of(row)
    local total = w.b2 or 0
    for u = 1, #w.b1 do
      local v = preactivation(row, u)
      if v > 0 then total = total + w.w2[u] * v end
    end
    return total
  end

  local function rank(self, actions, rows)
    local index, scores = deps.rank(self, actions, rows)
    capture = { actions = actions, rows = rows, index = index, scores = scores }
    return index, scores
  end

  local function kept(cause, target, d)
    counts.kept[cause] = (counts.kept[cause] or 0) + 1
    local t = deps.now()
    if said[cause] and t - said[cause] < closefirst.QUIET_MS and t >= said[cause] then return end
    said[cause] = t
    log(string.format('%s: kept the bolt (%s) at target=%s from %.1f', name, cause, tostring(target and target.id), d or -1))
  end

  -- The close candidate to execute in place of the winner, or nil (see the header).
  local function substitute(self, c, me, target, decision)
    local a = decision.action
    if not (a and target and me and me.x and target.x) then return nil end
    if not (a.family == 'bolt' and a.name == 'Charged Bolt') then return nil end
    local d = distance(me, target)
    if not (d > closefirst.FAR) then return nil end
    local cap = capture
    if not cap or decision.target ~= target.id or cap.actions[cap.index] ~= a then return kept('evidence', target, d) end
    local winner_row = cap.rows[cap.index]
    if not winner_row or not ((winner_row[FINISH] or 0) < 1) then return kept('finisher', target, d) end
    local close
    for i, candidate in ipairs(cap.actions) do
      if candidate.name == 'close' then close = i end
    end
    if not close then return kept('unoffered', target, d) end
    local score, row = cap.scores[close], cap.rows[close]
    if type(score) ~= 'number' or score ~= score or score == math.huge or score == -math.huge or not row then
      return kept('evidence', target, d)
    end
    if math.abs(score_of(row) - score) > closefirst.SCORE_EPS * math.max(1, math.abs(score)) then
      return kept('evidence', target, d)
    end
    if not (score > closefirst.FLAT) then return kept('flat', target, d) end
    if preactivation(row, GRAVE) > 0 then return kept('grave', target, d) end
    local heavy = preactivation(row, HEAVY) > 0
    if heavy and heavy_too then return kept('heavy', target, d) end
    local winner_score = cap.scores[cap.index] or 0
    counts.substituted = counts.substituted + 1
    if heavy then counts.heavy = counts.heavy + 1 end
    log(string.format('%s: step for the bolt at target=%s from %.1f (margin %.3f; heavy=%d) game=%s frame=%s', name,
      tostring(target.id), d, winner_score - score, heavy and 1 or 0, tostring(deps.game_id()), tostring(deps.frame())))
    swapped = cap.actions[close]
    return swapped
  end

  local hold = facehold.new({ name = name, now = deps.now, frame = deps.frame, game_id = deps.game_id,
    motion = deps.motion, unit = deps.unit, state = deps.state, line_clear = deps.line_clear, log = log,
    begin = function() capture, swapped = nil, nil end, substitute = substitute,
    leg_note = function(action) return action == swapped and ' (substituted)' or '' end })

  return { rank = rank, choose = hold.choose, counts = counts, hold_counts = hold.counts, holding = hold.holding,
    name = name, capture = function() return capture end }
end

return closefirst
