-- Time a step between Andariel's windup and contact. The pilot calls
--   local duel = require('pilot.duel').new(P.combat, P.PORTAL_DANGER_LIFE)
--   if duel:step(me, boss_id, deadline) then return end
-- after urgent recovery, before ordinary movement. Only :step issues a
-- request. The rank hook can preserve an upcoming opening for that step.
local duel = {}
duel.__index = duel
local world = require 'lib.world'
local value = require 'lib.value'
local stamina = require 'lib.stamina'
local intent = require 'lib.intent'
local encounter = require 'lib.andariel'
local floor, abs, min, max = math.floor, math.abs, math.min, math.max

local RUN = 14.1                  -- ordinary sorceress, subtiles per second
local FRAME = RUN / 25            -- projected distance per game frame
local MARKER = 9                  -- ordinary mode 4, single kind-1 action
local FAN = 32                    -- observed missile class of the nine rays
local RAY_SPEED = .703125         -- subtiles per frame, class 32
local WINDOW = 25                 -- one second from the current client frame
local MAX_PROBES = 6              -- each tests a whole leg against live collision
local MAX_MS = 1                  -- per probe within the shared control budget

local function distance2(me, p)
  return (me.x - p.x - .5)^2 + (me.y - p.y - .5)^2
end

local straight = require 'pilot.straight'

-- Contact estimates use the integer cells seen at the swing marker.
-- Leave one cell beyond an edge whenever the remaining time permits.
local function contact(x, y)
  local major, minor = max(abs(x), abs(y)), min(abs(x), abs(y))
  return major <= 4 or major == 5 and minor <= 3
end

local function windup(me, boss)
  local a = game.animation('monster', boss.id)
  if not a or not a.ordinary_valid or not a.attack_target_known
    or a.attack_target_type ~= 0 or a.attack_target_id ~= me.id or a.speed256 <= 0
    or not a.markers or #a.markers ~= 1 or a.markers[1].kind ~= 1 or a.markers[1].frame ~= MARKER then return end
  local remaining = math.ceil((MARKER * 256 - a.phase256) / a.speed256)
  if remaining > 0 and remaining <= 13 then return remaining end
end

-- On a lost tick, do not infer the old fan direction from her new position.
local function observe(self, me, boss, frame, id)
  local o = self.track
  if not o or o.game ~= id or o.player ~= me.id or o.boss ~= boss.id or o.frame + 1 ~= frame then
    o = {game=id, player=me.id, boss=boss.id}
    self.track = o
  end
  local age = o.mode == boss.mode and o.age + 1 or 0
  local recovery = boss.mode == 1 and (o.mode == 4 or o.mode == 14 or o.recovery)
  local before = o.x and (o.x - me.x)^2 + (o.y - me.y)^2
  local d2 = (boss.x - me.x)^2 + (boss.y - me.y)^2
  local closing = boss.mode == 2 and before and d2 + .001 < before
  o.frame, o.mode, o.age, o.recovery, o.x, o.y = frame, boss.mode, age, recovery, boss.x, boss.y
  -- Observed neutral recovery is usually 15 frames. A 13-frame cast
  -- late in it can lock out the step for most of the next windup.
  o.reserve = d2 <= 6^2 and (recovery and age >= 5 and age <= 14 or closing and d2 <= 5.5^2 and age <= 30)
  o.eta = boss.mode == 4 and windup(me, boss) or nil
  o.spray = nil
  if boss.mode == 14 then
    local a = game.animation('monster', boss.id)
    if a and a.sequence and a.sequence_mode == 7 and a.sequence_speed256 == 256 and a.sequence_cycle256 == 4608 then
      local elapsed = a.sequence_phase256 / 256
      if elapsed == 0 then
        local x, y = floor(me.x) - floor(boss.x), floor(me.y) - floor(boss.y)
        o.heading = math.pi * .25 * floor(.5 + math.atan2(y, x) * 4 / math.pi)
        o.start = frame
      end
      if o.start == frame - elapsed then o.spray = elapsed end
    end
  end
  return o
end

-- A candidate cannot enter another monster's reach while giving ground
-- to the boss. Price the boss's spray once, in the fan comparison below.
local function clear(c, me, b, point, deadline, fan)
  if charon.wall() >= deadline or not c:ground_clear(me, point) then return end
  local disks = {}
  local destination = {x=point.x+.5, y=point.y+.5}
  for _, u in ipairs(c:monsters()) do
    if world.hostile(u) and u.x and world.distance(me, u) < 16 then
      if #disks >= 32 then return end
      local radius = u.size_x == 3 and 2.5 or u.size_x == 1 and 1.3 or 2
      local dist = world.distance(me, u)
      if dist <= radius then return end
      if u.id ~= b.id then
        local reach = c.neural.blows(u)
        local landing = world.distance(destination, u)
        if landing <= reach and landing < dist then return end
      end
      disks[#disks+1] = {x=u.x, y=u.y, radius=radius}
    end
  end
  local air = {}
  for _, v in ipairs(c.missile_lanes or {}) do
    if not fan or v.source ~= b.id or v.kind ~= FAN then air[#air+1] = v end
  end
  if #air > 0 and map.missile_loss(air, me.x, me.y, destination.x, destination.y, RUN*.6) > 0 then return end
  local left = deadline - charon.wall()
  if left <= 0 then return end
  local p = map.passage{x=point.x, y=point.y, pace=RUN, detour_s=0, horizon_s=0,
    disks=disks, max_ms=min(left, MAX_MS)}
  if p and p.direct and p.x == point.x and p.y == point.y and p.area == me.area and p.player_id == me.id
    and p.game_id == charon.game_id() and p.capture_frame == charon.client_frame()
    and p.start_x == me.x and p.start_y == me.y and charon.wall() < deadline then return p end
end

-- Windup timing, measured on single-player Normal. No promise about
-- future AI or delivery delay. Control is returned on every lost receipt.
local function swing_candidates(o, me, b)
  local bx, by = floor(b.x), floor(b.y)
  if not contact(floor(me.x)-bx, floor(me.y)-by) then return end
  local options = {}
  for dx = -6, 6 do
    for dy = -6, 6 do
      local r2 = dx*dx + dy*dy
      if r2 <= 56 and not contact(dx, dy) then
        local p = {x=bx+dx, y=by+dy}
        local frames = math.ceil(math.sqrt(distance2(me, p)) / FRAME)
        if frames <= o.eta then
          p.cost = frames + 2 * (math.sqrt(r2) - 6)
          options[#options+1] = p
        end
      end
    end
  end
  return options
end

-- The attack-start bearing predicts the center ray in 311/313 sampled
-- releases. The intermediate headings are fits to observed missile tracks.
local function fan_candidates(o, me, b, deadline)
  local hx, hy = math.cos(o.heading), math.sin(o.heading)
  local diagonal = abs(hx) > .5 and abs(hy) > .5
  local m = diagonal and 24 or hy < -.9 and 14 or 26
  local n = diagonal and 19 or 18
  local bx, by = floor(b.x)+.5, floor(b.y)+.5
  local lanes = {}
  for i, angle in ipairs({45, 34, m, n, 0, -n, -m, -34, -45}) do
    local a = o.heading + math.rad(angle)
    local vx, vy = math.cos(a) * RAY_SPEED, math.sin(a) * RAY_SPEED
    local age = o.spray - (i+4) -- releases on frames 5 through 13
    lanes[i] = {x=bx+max(0,age)*vx, y=by+max(0,age)*vy, share=1,
      to_x=bx+vx*(WINDOW+age), to_y=by+vy*(WINDOW+age), release_fraction=max(0,-age)/WINDOW}
  end
  local points = {{x=me.x, y=me.y}}
  for i = -1, 1 do
    for j = -1, 1 do
      if i ~= 0 or j ~= 0 then
        local reach = i*j == 0 and 7 or 5
        for k = reach, reach-3, -1 do
          local x, y = floor(me.x)+i*k+.5, floor(me.y)+j*k+.5
          local range = math.sqrt((x-bx)^2 + (y-by)^2)
          if range > 2.5 then points[#points+1] = {x=x, y=y, range=range} end
        end
      end
    end
  end
  if charon.wall() >= deadline then return end
  local losses = map.missile_losses(lanes, me.x, me.y, WINDOW * FRAME, points)
  if losses[1] <= 0 then return end
  local options = {}
  for i = 2, #points do
    local p = points[i]
    if losses[i] < losses[1] then
      -- Prefer finishing by the last release, still in Static Field range.
      local wait = max(0, world.distance(p, me)/FRAME - (13-o.spray))
      local cost = losses[i] + .025*wait + .08*max(0,p.range-5) + .04*abs(p.range-4.7)
      options[#options+1] = {x=floor(p.x), y=floor(p.y), cost=cost}
    end
  end
  return options
end

local function sooner(a, b) return a.cost < b.cost end

local function act_on(self, o, me, b, kind, key, options, deadline, motion)
  if not options or #options == 0 then return end
  local c = self.combat
  table.sort(options, sooner)
  for i = 1, min(#options, MAX_PROBES) do
    if charon.wall() >= deadline then return end
    local p = clear(c, me, b, options[i], deadline, kind == 'fan')
    if p and p.map_revision == motion.map_revision and act.ready() and o.frame == charon.client_frame() then
      o[kind] = key
      local accepted = straight.exact(motion, p, me, o.frame)
      local status = 'continuing'
      if not accepted then
        intent.purpose, intent.step = 'retreat:'..kind, 'sidestep'
        local sent, r = act.move_observed(p.x, p.y, false)
        accepted = sent and straight.accepted(r, p, me, o.frame, false)
        status = accepted and 'confirmed' or 'unconfirmed'
      end
      if accepted then
        p.distance, p.kind, p.key = distance2(me, p), kind, key
        o.leg, c.plan, c.ordinary_retreat = p, nil, nil
      end
      print(string.format('duel: %s f%d reference f%d toward (%d,%d) %s', kind, o.frame, key, p.x, p.y, status))
      return true -- do not issue a competing request even if no proof arrived
    end
  end
end

function duel:step(me, boss_id, deadline)
  if not boss_id or not deadline or me.area ~= encounter.AREA or me.difficulty ~= 0 or not me.alive
    or me.in_town or charon.wall() >= deadline then return end
  local b = game.unit('monster', boss_id)
  if not b or b.id ~= boss_id or not b.alive or b.class_id ~= encounter.CLASS or not b.x or b.area ~= me.area then return end
  local c = self.combat
  local o = observe(self, me, b, charon.client_frame(), charon.game_id())
  local leg = o.leg
  o.leg = nil
  if not (leg or o.eta or o.spray) or me.cursor_item or (me.mode ~= 1 and me.mode ~= 3)
    or stamina.walk(me,true) or c:is_pinned(me) or not act.ready() then return end
  c:observe_missiles(me)
  local motion = game.motion()
  if not straight.free(motion, me.id, o.frame) or motion.game_id ~= o.game or motion.area ~= me.area
    or not c:ground_clear(me) then return end
  if leg and straight.exact(motion, leg, me, o.frame) then
    local d = distance2(me, leg)
    local current = leg.kind == 'fan' and o.spray and leg.key == o.start
      or leg.kind == 'marker' and o.eta and leg.key == o.frame + o.eta
    if current and d < leg.distance and d > .3
      and clear(c, me, b, leg, deadline, leg.kind == 'fan') then
      leg.distance, o.leg = d, leg
      return true
    end
  end
  if world.distance(me, b) > 11 or not map.line_of_sight(me.x, me.y, b.x, b.y) then return end
  if o.eta and o.marker ~= o.frame + o.eta then
    return act_on(self, o, me, b, 'marker', o.frame + o.eta, swing_candidates(o, me, b), deadline, motion)
  elseif o.spray and o.spray <= 11 and o.fan ~= o.start then
    return act_on(self, o, me, b, 'fan', o.start, fan_candidates(o, me, b, deadline), deadline, motion)
  end
end

-- Only change the ranking of already legal casts against an isolated
-- boss. Preserve the base policy whenever another enemy can engage.
function duel:prefer(me, target, actions, index, scores, deadline)
  local o, c = self.track, self.combat
  if not o or not target or o.boss ~= target.id or o.frame ~= charon.client_frame()
    or o.game ~= charon.game_id() or o.player ~= me.id or target.class_id ~= encounter.CLASS
    or me.area ~= encounter.AREA or target.area ~= me.area or c.boss_last or me.cursor_item
    or not deadline or charon.wall() >= deadline or not act.ready() or c:is_pinned(me) then return end
  local others = c:hostiles(me, 18)
  if #others ~= 1 or others[1].id ~= target.id or not c:ground_clear(me) then return end
  local lanes = c.missile_lanes or {}
  if #lanes > 0 and (o.mode == 14 or map.missile_loss(lanes, me.x, me.y) > 0) then return end
  if o.reserve and #lanes == 0 and (me.mode == 1 or me.mode == 3) and not stamina.walk(me, true)
    and (target.life_percent or 0) > 1 then
    if actions[index].attack then
      for i, a in ipairs(actions) do if a.name == 'wait' and scores[i] then return i end end
    end
    return
  end
  -- Compare the damage of each legal spell on this target. Static Field
  -- scales with current life. Another spell's damage cannot justify a
  -- pulse, especially when a single volley could finish the fight.
  local best, damage
  for i, a in ipairs(actions) do
    if scores[i] and a.attack and a.skill and not a.melee and not a.kite_only then
      local hit = a.target_damage or 0
      if hit > (damage or 0) or (hit == damage and a.name == 'Static Field') then
        best, damage = i, hit
      end
    end
  end
  if not best or best == index then return end
  local remaining = value.life(target) * (target.life_percent or 100) / 100
  if remaining <= 0 or me.life <= self.floor * me.max_life and damage < remaining then return end
  return best
end

function duel.new(c, life_floor)
  local self = setmetatable({combat=c, floor=life_floor}, duel)
  local rank = c.neural.rank
  c.neural.rank = function(net, actions, rows, combat, me, target, global, option)
    local index, scores = rank(net, actions, rows, combat, me, target, global, option)
    if not global and self.track and target and target.id == self.track.boss then
      local alternative = self:prefer(me, target, actions, index, scores, net.forecast_deadline)
      if alternative and alternative ~= index then
        print(string.format('duel: f%d %s instead of %s', self.track.frame, actions[alternative].name, actions[index].name))
        index = alternative
      end
    end
    return index, scores
  end
  return self
end

return duel
