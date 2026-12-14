-- Elective recovery movement for the pilot's same-area farm state.
local stamina = require 'lib.stamina'
local intent = require 'lib.intent'
local world = require 'lib.world'
local kite = {}
kite.__index = kite

local HEALTH_POTION = 100 -- native STATE_healthpot
local RANGE = 32         -- the local shooter window from the Tower probe
local MAX_SHOOTERS = 8    -- bound LOS work per candidate
local MAX_MONSTERS = 256 -- the fixed-leg binding's threat limit
local LEG = 3            -- straight adjacent subtiles, within the native four-cell limit
local DIRECTIONS = {{1,0},{1,1},{0,1},{-1,1},{-1,0},{-1,-1},{0,-1},{1,-1}}

local function finite(n) return type(n) == 'number' and n > -math.huge and n < math.huge end
local function coordinate(n) return finite(n) and n >= 0 and n <= 65535 end
local function before(deadline) return finite(deadline) and charon.wall and charon.wall() < deadline end
local function gap(me, x, y) return (me.x-x-0.5)^2 + (me.y-y-0.5)^2 end

function kite.new() return setmetatable({}, kite) end

function kite:release(reason)
  local e = self.episode
  if e then
    print(string.format('potionkite: release f=%d start=%d reason=%s hits=%d attempts=%d exact=%d cover=%d goal_hp=%.2f',
      charon.frame(), e.start, reason, e.hits, e.attempts, e.exact, e.cover, e.goal))
  end
  self.episode, self.shooters, self.leg, self.attempt = nil, nil, nil, nil
end

function kite:reset(reason)
  self:release(reason)
  self.sample = nil
end

local function local_shooters(c, me, deadline)
  local units = c:monsters()
  if #units > MAX_MONSTERS then return nil, 'scene_limit' end
  local shooters = {}
  for i, u in ipairs(units) do
    if i % 32 == 1 and not before(deadline) then return nil, 'budget' end
    if u.area == me.area and u.ranged and world.hostile(u) and coordinate(u.x) and coordinate(u.y)
      and (me.x-u.x)^2 + (me.y-u.y)^2 <= RANGE^2 then
      if #shooters == MAX_SHOOTERS then return nil, 'shooter_limit' end
      shooters[#shooters+1] = u
    end
  end
  return shooters
end

-- Observe before reflexes, so preemption cannot hide a witnessed drop. This
-- never issues a request. A quiet healing frame updates only the HP sample.
function kite:observe(c, me, frame, in_farm, deadline, pressure)
  local game_id = charon.game_id and charon.game_id()
  if not in_farm or not charon.frame or not me.alive or me.in_town or not game_id or game_id == 0
    or not finite(frame) or not finite(me.id) or not finite(me.area) or me.area <= 0 or not finite(me.level)
    or not finite(me.max_life) or me.max_life <= 0
    or not finite(me.life) or me.life <= 0 or not coordinate(me.x) or not coordinate(me.y) then
    return self:reset('context')
  end
  if not game.state or game.state('player', me.id, HEALTH_POTION) ~= true then return self:reset('effect_ended') end
  local prior = self.sample
  if prior and (prior.frame ~= frame-1 or prior.game_id ~= game_id or prior.id ~= me.id
    or prior.area ~= me.area or prior.level ~= me.level or prior.pool ~= me.max_life) then
    self:reset('context')
    prior = nil
  end
  self.sample = {frame=frame, game_id=game_id, id=me.id, area=me.area, level=me.level, pool=me.max_life, life=me.life}
  local e = self.episode
  if e and me.life >= e.goal then
    self:release('recovered')
    return e.exact > 0
  end
  local drop = prior and me.life < prior.life
  if not e and not (drop and pressure) then return end
  self.shooters = nil
  if not before(deadline) then return end
  local shooters, why = local_shooters(c, me, deadline)
  if not shooters then
    if why ~= 'budget' then self:release(why) end
    return
  end
  if #shooters == 0 then return self:release('threat_ended') end
  if e then
    if drop then e.goal, e.hits = math.max(e.goal, prior.life), e.hits+1 end
    -- Ordinary movement may already be helping. Keep the unmet HP goal
    -- through that respite in case the same healing episode comes under fire again.
    if e.exact == 0 and not pressure then return end
  else
    self.episode = {start=frame, goal=prior.life, hits=1, attempts=0, exact=0, cover=0}
    print(string.format('potionkite: start f=%d game=%d area=%d level=%d hp=%.2f goal_hp=%.2f shooters=%d',
      frame, game_id, me.area, me.level, me.life, prior.life, #shooters))
  end
  self.shooters = shooters
end

local function current(m, me, sample)
  return m and m.frame == sample.frame and m.game_id == sample.game_id and m.player_id == me.id
    and m.area == me.area and m.mode == me.mode and finite(m.map_revision) and type(m.active) == 'boolean'
    and m.pending_action == 0 and m.queued_action == 0 and m.target_token_present == false and not m.path_target
end

local function exact(m, x, y)
  return m and m.active == true and (m.mode == 2 or m.mode == 3) and m.goal_x == x and m.goal_y == y
    and m.target_x == x and m.target_y == y and m.end_x == x and m.end_y == y
end

local function owns_leg(leg, motion, me, frame, c)
  local r, m = leg.receipt, leg.receipt.motion
  if frame ~= leg.frame+1 or leg.action ~= c.last_action or not exact(motion, r.x, r.y)
    or motion.mode ~= m.mode or motion.map_revision ~= r.map_revision or not finite(motion.path_flags)
    or bit.band(bit.bxor(motion.path_flags, m.path_flags), bit.bnot(0x08)) ~= 0 -- crossed-cell history
    or motion.path_count ~= m.path_count or motion.path_index ~= m.path_index
    or motion.waypoint_x ~= m.waypoint_x or motion.waypoint_y ~= m.waypoint_y then return false end
  local remaining = gap(me, m.waypoint_x, m.waypoint_y)
  if remaining >= leg.remaining then return false end
  leg.frame, leg.remaining = frame, remaining
  return true
end

-- An elective path can be replaced only while its mover still matches the
-- native coordinate path and no combat action has intervened since its send.
local function elective_motion(explorer, c, me, sample, motion)
  local mover = explorer and explorer.mover
  local at = mover and mover.path and mover.path[mover.index]
  return at and mover.status == 'moving' and mover.issued == mover.index and mover.tick_frame == sample.frame-1
    and mover.issued_game_id == sample.game_id and mover.issued_player_id == me.id and mover.issued_area == me.area
    and finite(mover.issued_at) and (c.last_action or 0) < mover.issued_at
    and not mover.door and not mover.door_mover and not mover.object_action and not mover.replan_pending
    and exact(motion, math.floor(at.x), math.floor(at.y))
end

local function position(shooters, me, x, y, seconds, deadline)
  local exposed, sideways, nearest = 0, math.huge, math.huge
  for _, u in ipairs(shooters) do
    if not before(deadline) then return end
    local ok, seen = pcall(map.line_of_sight,x,y,u.x,u.y)
    if not ok or type(seen) ~= 'boolean' then return end
    if seen then
      exposed = exposed + 1
      local rx, ry = u.x-me.x, u.y-me.y
      sideways = math.min(sideways, math.abs(rx*(y-me.y)-ry*(x-me.x)) / (math.max(0.01, math.sqrt(rx*rx+ry*ry))*seconds))
    end
    nearest = math.min(nearest, (u.x-x)^2+(u.y-y)^2)
  end
  return exposed, exposed > 0 and sideways or 0, nearest
end

local function choose_leg(c, me, s, shooters, motion, walk, exposed_here, deadline, starting)
  local ax, ay = math.floor(me.x), math.floor(me.y)
  local options = {threats=c:threats(me), missiles=c.missile_lanes, hazards=c.ground_hazards,
    risk=true, clearance=1, occupied=1, lead=0.5, pace=walk and 9.4 or 14.1, coordinate_footprint=true}
  if #options.threats > MAX_MONSTERS then return end
  local best
  for _, dir in ipairs(DIRECTIONS) do
    if not before(deadline) then return end
    local x, y = ax+dir[1]*LEG, ay+dir[2]*LEG
    if coordinate(x) and coordinate(y) and not (motion.active and motion.goal_x == x and motion.goal_y == y) then
      local path = {}
      for j=1,LEG do path[j] = {x=ax+dir[1]*j, y=ay+dir[2]*j} end
      local ok, leg, reason = pcall(map.evaluate_safe_leg, options, path)
      if not ok or not leg and reason ~= 'blocked' and reason ~= 'hazard' then return end
      if leg then
        if not leg.coordinate_footprint or leg.capture_frame ~= s.frame or leg.game_id ~= s.game_id
          or leg.player_id ~= me.id or leg.area ~= me.area or leg.anchor_x ~= ax or leg.anchor_y ~= ay
          or leg.map_revision ~= motion.map_revision or leg.x ~= x or leg.y ~= y
          or not finite(leg.travel_seconds) or leg.travel_seconds <= 0
          or not finite(leg.risk_here) or not finite(leg.risk_there) then return end
        if leg.found and leg.risk_there <= leg.risk_here and leg.hazard_there == 0 then
          local exposed, sideways, nearest = position(shooters,me,x+0.5,y+0.5,leg.travel_seconds,deadline)
          if exposed == nil then return end
          local gains_cover = exposed < exposed_here
          local leaves_lane = finite(leg.missile_here) and finite(leg.missile_there) and leg.missile_there < leg.missile_here
          local entry_ok = not starting or gains_cover or leaves_lane
          if entry_ok and exposed <= exposed_here
            and (not best or exposed < best.exposed or exposed == best.exposed
            and (sideways > best.sideways or sideways == best.sideways and nearest > best.nearest)) then
            best = {x=x, y=y, exposed=exposed, sideways=sideways, nearest=nearest}
          end
        end
      end
    end
  end
  return best
end

-- Called only in place of elective exploration, after every primary owner.
function kite:walk(c, me, explorer, deadline)
  local e, s, shooters = self.episode, self.sample, self.shooters
  local frame = charon.frame and charon.frame()
  if self.attempt and self.attempt.frame == frame then return true end
  if not e or not shooters or not before(deadline) or not map.evaluate_safe_leg or not map.line_of_sight
    or not game.motion or not act.move_observed or not act.ready() then return false end
  local mover = explorer and explorer.mover
  if mover and (mover.door or mover.door_mover or (mover.owns_object and mover:owns_object())) then return false end
  if s.frame ~= frame or s.game_id ~= charon.game_id() or s.id ~= me.id or s.area ~= me.area or s.level ~= me.level
    or not me.alive or me.in_town or s.pool ~= me.max_life or s.life ~= me.life or c.missile_frame ~= frame or c.missile_area ~= me.area
    or #(c.missile_lanes or {}) > 64 or #(c.ground_hazards or {}) > 128 or not c:ground_clear(me) then return false end
  local motion = game.motion()
  if not current(motion, me, s) then return false end
  if self.leg then
    local r = self.leg.receipt
    local arrived = math.floor(me.x) == r.x and math.floor(me.y) == r.y
    if not arrived and c:ground_clear(me, r) and owns_leg(self.leg, motion, me, frame, c) then return true end
    self.leg = nil
    if not arrived then return false end
  end
  if motion.active and not elective_motion(explorer, c, me, s, motion) then return false end
  local exposed = position(shooters, me, me.x, me.y, 1, deadline)
  if exposed == nil or not before(deadline) then return false end
  if exposed == 0 then
    if motion.active or #(c.missile_lanes or {}) > 0 then return false end
    for _, t in ipairs(c:threats(me)) do
      if world.distance(me, t) <= t.reach then return false end
    end
    if not before(deadline) then return false end
    e.cover = e.cover+1
    return true
  end
  local ax, ay = math.floor(me.x), math.floor(me.y)
  if self.attempt and self.attempt.ax == ax and self.attempt.ay == ay then return false end
  local walk = stamina.walk(me, true)
  local best = choose_leg(c, me, s, shooters, motion, walk, exposed, deadline, e.exact == 0)
  if not best or not before(deadline) then return false end
  local fresh = game.motion()
  if charon.frame() ~= frame or charon.game_id() ~= s.game_id or not current(fresh, me, s)
    or fresh.map_revision ~= motion.map_revision or fresh.active ~= motion.active
    or fresh.active and not elective_motion(explorer, c, me, s, fresh) or not act.ready() or not before(deadline) then return false end

  self.attempt = {frame=frame, ax=ax, ay=ay}
  e.attempts = e.attempts+1
  intent.purpose, intent.step = 'retreat:potionkite', nil
  stamina.walk(me) -- commit the same preview only when issuing the move
  local sent, receipt = act.move_observed(best.x, best.y, walk)
  local m = receipt and receipt.motion
  if sent == true and receipt and receipt.status == 'active_exact' and receipt.same_context == true
    and receipt.matched_before == false and receipt.frame == frame and receipt.x == best.x and receipt.y == best.y
    and receipt.walk == walk and receipt.game_id == s.game_id and receipt.player_id == me.id
    and receipt.area == me.area and receipt.map_revision == fresh.map_revision and exact(m, best.x, best.y)
    and m.frame == frame and m.player_id == me.id and m.pending_action == 0 and m.queued_action == 0
    and m.target_token_present == false and not m.path_target and finite(m.path_flags) and finite(m.path_count)
    and finite(m.path_index) and coordinate(m.waypoint_x) and coordinate(m.waypoint_y) then
    e.exact = e.exact+1
    self.leg = {receipt=receipt, frame=frame, action=c.last_action, remaining=gap(me,m.waypoint_x,m.waypoint_y)}
  end
  if e.attempts == 1 then
    print(string.format('potionkite: dispatch f=%d start=%d hp=%.2f goal_hp=%.2f x=%d y=%d los=%d->%d proof=%s',
      frame,e.start,me.life,e.goal,best.x,best.y,exposed,best.exposed,self.leg and 'exact' or (receipt and receipt.status or 'unavailable')))
  end
  return true -- a request was already attempted in this frame
end

return kite
