-- Pilot field-aware combat. The second comparison asks what one more cast
-- buys while the currently checked retreat is still open.
--   local controller = require('pilot.flowcombat').new()
local neural = require 'lib.neural_combat'
local flow = {}
local function current_witness(w)
  local frame = charon.frame()
  local native_frame = frame
  if charon.client_frame then native_frame = charon.client_frame() end
  return type(native_frame)=='number' and native_frame>=0 and native_frame<math.huge
    and w.capture_frame==native_frame and (w.script_frame==frame or not charon.client_frame and w.script_frame==nil)
end

-- Receding-horizon candidate: stand for this cast, then pay for the checked
-- walk. Only the first action is dispatched. The next decision observes the
-- pack again. The original cast row stays available at its original price.
local function cast_then_step(self, actions, rows, c, target, best, scores, option)
  local function decline(reason)
    local counts = self.flow_counts.cast_missing
    counts[reason] = (counts[reason] or 0) + 1
    return best, scores
  end
  if not option then return decline('no_escape_candidate') end
  if #c.missile_lanes > 0 or #c.ground_hazards > 0 then return decline('missile_or_ground_hazard') end
  local has_cast = false
  for _, a in ipairs(actions) do
    if a.attack and a.skill and not a.melee and not a.kite_only then has_cast = true; break end
  end
  if not has_cast then return decline('no_cast') end
  local step, step_row, ordinary, price = option()
  local w = step and step.witness
  if not w then return decline('no_checked_leg') end
  if not ordinary then return decline('retaliation') end
  if w.spot ~= step.spot or not current_witness(w) then return decline('stale') end
  if w.slack_seconds <= 0 or w.escape_seconds <= 0 then return decline('no_time') end
  if w.omissions.ranged > 0 or w.omissions.outside_window > 0 then return decline('incomplete_pack') end
  if charon.wall() >= self.forecast_deadline then return decline('budget') end
  local score = self.scorer
  local candidates, origins, locks = {}, {}, {}
  for i, a in ipairs(actions) do
    if a.attack and a.skill and not a.melee and not a.kite_only and
        score:get(rows[i], 'lethality_after') > score:get(step_row, 'lethality_after') then
      local timing = game.cast_animation(a.skill.id)
      local lock = timing and timing.client_passes / 25
      if lock and lock > 0 and lock < w.slack_seconds then
        local row = {unpack(rows[i])}
        score:set(row, 'lethality_after', score:get(step_row, 'lethality_after'))
        score:set(row, 'tempo', score:get(rows[i], 'tempo') * lock / (lock + w.escape_seconds))
        score:set(row, 'time', lock + w.escape_seconds)
        -- The cast opens this plan. It receives no credit for chilling a
        -- second time merely because the incumbent ranked escape first.
        score:set(row, 'kite_intent', 0)
        if price then price(a, row, step.spot, lock + w.escape_seconds) end
        candidates[#candidates+1], origins[#origins+1], locks[#locks+1] = row, i, lock
      end
    end
  end
  if #candidates == 0 then return decline('no_lower_exposure_cast_fits') end
  if charon.wall() >= self.forecast_deadline then return decline('budget') end
  local at, values = score:rank(candidates)
  self.flow_counts.cast_compared = self.flow_counts.cast_compared + 1
  if values[at] <= scores[best] or charon.wall() >= self.forecast_deadline then return best, scores end
  local chosen = origins[at]
  self.flow_counts.cast_changed = self.flow_counts.cast_changed + 1
  rows[chosen], scores[chosen] = candidates[at], values[at]
  print(string.format('flowcombat: frame=%d target=%d choice=%s->%s slack_s=%.3f lock_s=%.3f walk_s=%.3f scope=%s',
    w.capture_frame,target.id,actions[best].name,actions[chosen].name,w.slack_seconds,locks[at],w.escape_seconds,w.scope))
  return chosen, scores
end

-- An accepted coordinate move on the first neutral update after GetHit
-- often disappears before the player takes a step. A spell can start on
-- that same update. Only reconsider an elective step toward the target.
local function observe_hit(self, me)
  local frame = charon.client_frame and charon.client_frame()
  if type(frame) == 'number' and charon.game_id and me.alive and not me.in_town then
    self.hit_frame, self.hit_game = frame, charon.game_id()
    self.hit_player, self.hit_area = me.id, me.area
  end
end

local function recovery_choice(actions, scores, best)
  local step = actions[best]
  if not step.spot or (step.name ~= 'approach' and step.name ~= 'close') then return best end
  local alternate, retreat
  for i, a in ipairs(actions) do
    if scores[i] then
      if a.name == 'escape' or a.name == 'kite' then
        retreat = math.max(retreat or -math.huge, scores[i])
      elseif not a.spot and not a.kite_only and (not alternate or scores[i] > scores[alternate]) then
        alternate = i
      end
    end
  end
  local cast = actions[alternate]
  if cast and cast.attack and cast.skill and not cast.melee
    and (not retreat or scores[alternate] > retreat) then return alternate end
  return best
end

function flow.rank(self, actions, rows, c, me, target, global, option)
  local best, scores = neural.rank(self, actions, rows)
  local recovered = self.hit_frame and not global and target and me and me.mode == 1
    and me.alive and not me.in_town and self.hit_player == me.id and self.hit_area == me.area
    and self.hit_game == charon.game_id() and charon.client_frame() == self.hit_frame + 1
  if recovered then
    local before = best
    best = recovery_choice(actions, scores, best)
    if best ~= before then
      print(string.format('flowcombat: recovery frame=%d target=%d choice=%s->%s',
        self.hit_frame + 1, target.id, actions[before].name, actions[best].name))
    end
  end
  local cast = actions[best]
  if global or not target or
      not self.forecast_deadline or charon.wall() >= self.forecast_deadline then return best, scores end
  if cast.name == 'escape' or cast.name == 'kite' then
    return cast_then_step(self, actions, rows, c, target, best, scores, option)
  end
  if not option or not cast.attack or cast.melee or not cast.skill then return best, scores end
  local animation = game.cast_animation(cast.skill.id)
  if not animation or animation.client_passes <= 0 then return best, scores end
  local escape, row = option()
  local w = escape and escape.witness
  local lock = animation.client_passes / 25
  if not w or w.spot ~= escape.spot or not current_witness(w) or w.slack_seconds < 0 or
      w.slack_seconds >= lock or charon.wall() >= self.forecast_deadline then return best, scores end
  local scorer = self.scorer
  local pressure = (scorer:get(rows[best], 'lethality_after') - scorer:get(row, 'lethality_after'))
    * (1 - scorer:get(rows[best], 'outlast'))
  if pressure <= 0 then return best, scores end
  -- This witness ends on arrival. A volley from there would need its own
  -- target, cast window and mana. The escape itself deals no damage.
  scorer:set(row, 'tempo', 0)
  scorer:set(row, 'departure_used', 1 - w.slack_seconds / lock)
  scorer:set(row, 'avoidable_pressure', pressure)
  actions[#actions+1], rows[#rows+1] = escape, row
  local chosen, revised = neural.rank(self, actions, rows)
  if recovered then chosen = recovery_choice(actions, revised, chosen) end
  self.flow_counts.compared = self.flow_counts.compared + 1
  if chosen ~= best then
    self.flow_counts.changed = self.flow_counts.changed + 1
    print(string.format('flowcombat: frame=%d target=%d choice=%s->%s pressure=%.3f slack_s=%.3f lock_s=%.3f sources=%d scope=%s',
      w.capture_frame, target.id, cast.name, actions[chosen].name, pressure, w.slack_seconds, lock, w.sources, w.scope))
  end
  return chosen, revised
end

function flow.new(arm)
  local features = {'departure_used', 'avoidable_pressure'}
  local weights = require 'lib.flow_combat_weights'
  if arm == 'delivery' then
    weights = require 'lib.delivery_combat_weights'
    features = {'departure_used','avoidable_pressure','net_loss','life_margin'}
  end
  local controller = neural.new(weights, features)
  if arm == 'delivery' then controller.delivery = require('pilot.combat_delivery').new() end
  controller.coordinate_footprint = true
  local evasion = require 'pilot.evasion'
  local counts = {requests=0, covered=0, recovering=0, compared=0, changed=0, cast_compared=0, cast_changed=0, missing={}, cast_missing={}}
  controller.flow_counts = counts
  function controller:escape_field(c, me, spot)
    counts.requests = counts.requests + 1
    local witness, reason, rejected = evasion.query(c, me, spot, self.forecast_deadline)
    if witness then
      counts.covered = counts.covered + 1
      if (witness.recovery_sources or 0) > 0 then counts.recovering = counts.recovering + 1 end
      return witness
    end
    reason = reason or 'unavailable'
    if rejected and rejected.mode then reason = reason .. '/mode' .. rejected.mode end
    counts.missing[reason] = (counts.missing[reason] or 0) + 1
  end
  controller.rank = flow.rank
  controller.observe_hit = observe_hit
  return controller
end

function flow.report(counts)
  local missing = {}
  for reason, n in pairs(counts.missing) do missing[#missing+1] = reason .. '=' .. n end
  for reason, n in pairs(counts.cast_missing) do missing[#missing+1] = 'cast/' .. reason .. '=' .. n end
  table.sort(missing)
  print(string.format('flowcombat: requests=%d covered=%d compared=%d changed=%d recovering=%d cast_compared=%d cast_changed=%d missing={%s}',
    counts.requests, counts.covered, counts.compared, counts.changed, counts.recovering, counts.cast_compared, counts.cast_changed, table.concat(missing, ',')))
end

return flow
