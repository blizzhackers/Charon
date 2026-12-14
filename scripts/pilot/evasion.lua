-- Directional contact evidence for the pilot's continuation score.
--   local evidence, reason = require('pilot.evasion').query(combat, me, escape, deadline)
-- query_scenario adds a pace_for(source) callback for ordinary neutral and attack modes.
-- deadline is an absolute charon.wall() value in ms. The incumbent must have
-- observed monsters and missiles this frame. An old escape supplies geometry only.
-- The refuge is the end of the dispatched leg, and must gain modeled time to
-- contact after paying for that walk. Native retreat must witness the whole leg.
-- Evidence keeps native capture_frame and Lua script_frame as separate stamps.
-- Ordinary contact holds client locomotion and player pace. A captured monster
-- get-hit episode holds its animation registers, then pursues at a walk pace
-- estimated from its current stats. New hits, damage and unseen sources are
-- outside this advisory model. Missiles and fire inform the first-leg check.
local stamina = require('lib.stamina')
local evasion = {}

local RADIUS = 12      -- incumbent near tactical window, in subtiles
local HORIZON = 2      -- seconds, the short end of the control planning horizon
local MAX_WORK = 65536 -- combined contact and retreat work, also in deterministic runs
local MAX_SOURCES = 8  -- native local pursuit scope
local MAX_MONSTERS = 256 -- bound the current threat snapshot and the Lua scan
local MAX_PATH = 128   -- bound rebasing a stale or raw route
local MAX_LEG = 4      -- map.evaluate_safe_leg's path limit
local MONSTER_GET_HIT = 3 -- client monster table, headers/arrival_source.h
local WALK, RUN = 2, 15
local ASSUMED_MODES = {[1]=true,[4]=true,[5]=true} -- neutral, A1, A2
local WALK_PACE, RUN_PACE = 9.4, 14.1 -- incumbent tactical paces in subtiles/second

local function finite(n)
  return type(n) == 'number' and n > -math.huge and n < math.huge
end

local function point(p)
  return type(p) == 'table' and finite(p.x) and finite(p.y)
end

local function same(a, b)
  return a.x == b.x and a.y == b.y
end

local function within(a, b, distance)
  return math.abs(a.x-b.x) <= distance and math.abs(a.y-b.y) <= distance
end

local function first_leg(c, me, spot, anchor)
  local path = spot.path
  if type(path) ~= 'table' or #path == 0 or #path > MAX_PATH then return end
  local first = 1
  if spot.anchor_x ~= nil and (spot.anchor_x ~= anchor.x or spot.anchor_y ~= anchor.y) then
    -- An older anchored route is usable only where it actually ran through here.
    first = nil
    for i = 1, #path do
      local p = path[i]
      if not point(p) then return end
      if same(p,anchor) then first = i+1; break end
    end
    if not first then return end
  elseif point(path[1]) and same(path[1],anchor) then
    first = 2
  end
  local leg, previous = {}, anchor
  for i = first, math.min(first+MAX_LEG-1,#path) do
    local p = path[i]
    if not point(p) or p.x ~= math.floor(p.x) or p.y ~= math.floor(p.y)
      or same(p,anchor) or same(p,previous) or not within(p,previous,1) then return end
    leg[#leg+1], previous = {x=p.x,y=p.y}, p
  end
  local endpoint, last = c.tactical_leg(me,leg)
  if not endpoint then return end
  for i = last+1, #leg do leg[i] = nil end
  return leg
end

local function sources_for(units, area, anchor, deadline, pace_for)
  local sources, expected, omissions = {}, {}, {outside_window=0,other_area=0,ranged=0}
  for i, unit in ipairs(units) do
    if i % 16 == 1 and charon.wall() >= deadline then return nil, 'budget' end
    if unit.alive and not unit.npc and not unit.mercenary and (unit.owner == -1 or unit.owner == nil) then
      if not point(unit) or not finite(unit.area) or unit.area <= 0 then return nil, 'source_unavailable' end
      local at = {x=math.floor(unit.x),y=math.floor(unit.y)}
      if unit.area ~= area then
        omissions.other_area = omissions.other_area+1
      elseif not within(at,anchor,RADIUS) then
        omissions.outside_window = omissions.outside_window+1
      elseif unit.owner == nil or unit.npc == nil or unit.ranged == nil or not unit.attackable then
        return nil, 'source_unavailable'
      elseif unit.ranged then
        omissions.ranged = omissions.ranged+1
      else
        if #sources == MAX_SOURCES then return nil, 'source_limit' end
        local id = unit.id
        if not finite(id) or id < 0 or id > 4294967295 or id ~= math.floor(id) or expected[id]
          or not finite(unit.class_id) or not finite(unit.mode) then return nil, 'source_unavailable' end
        sources[#sources+1] = {id=id}
        at.class_id, at.mode = unit.class_id, unit.mode
        expected[id] = at
      end
    end
  end
  if #sources == 0 then return nil, 'no_sources' end
  local assumed = 0
  if pace_for then
    for _, source in ipairs(sources) do
      local unit = expected[source.id]
      if ASSUMED_MODES[unit.mode] then
        if charon.wall() >= deadline then return nil, 'budget' end
        local ok, pace = pcall(pace_for,{id=source.id,class_id=unit.class_id,mode=unit.mode,x=unit.x,y=unit.y,area=area})
        if charon.wall() >= deadline then return nil, 'budget' end
        if not ok or not finite(pace) or pace <= 0 then return nil, 'pace_unavailable' end
        source.assumed_speed, unit.assumed_speed = pace, pace
        assumed = assumed+1
      elseif unit.mode ~= WALK and unit.mode ~= RUN and unit.mode ~= MONSTER_GET_HIT then
        return nil, 'unsupported'
      end
    end
  end
  return sources, expected, omissions, assumed
end

local function retreat(field, checked, sources, expected, assumed, deadline)
  if charon.wall() >= deadline then return nil, 'budget' end
  if not field.retreat_leg then return nil, 'api_unavailable' end
  local info = field:info()
  if info.frame ~= checked.capture_frame or info.level ~= checked.area or info.player_id ~= checked.player_id
    or info.center_x ~= checked.anchor_x or info.center_y ~= checked.anchor_y then return nil, 'stale' end
  if not info.provided_sources_complete or info.monster_count ~= #sources or #info.sources ~= #sources then
    return nil, 'source_changed'
  end
  local recovering = 0
  for i, captured in ipairs(info.sources) do
    local unit = expected[captured.id]
    if captured.id ~= sources[i].id or not unit or not same(captured,unit) or captured.class_id ~= unit.class_id
      or captured.mode ~= unit.mode then return nil, 'source_changed' end
    if captured.conditional ~= (unit.assumed_speed == nil) or captured.assumed_speed ~= unit.assumed_speed then
      return nil, 'source_changed'
    end
    if unit.assumed_speed then
      if captured.speed ~= unit.assumed_speed then return nil, 'source_changed' end
    end
    if unit.mode == MONSTER_GET_HIT then
      if not finite(captured.recovery_passes) or captured.recovery_passes < 1
        or captured.recovery_passes ~= math.floor(captured.recovery_passes)
        or captured.pursuit_pace_basis ~= 'held_stats_walk_estimate' then return nil, 'source_changed' end
      recovering = recovering+1
    elseif captured.recovery_passes ~= nil or captured.pursuit_pace_basis ~= nil then
      return nil, 'source_changed'
    end
  end
  local scope = 'conditional_melee_contact'
  if assumed > 0 then scope = 'hypothetical_melee_contact'
  elseif recovering > 0 then scope = 'conditional_melee_contact_with_recovery' end
  if (info.assumed_sources or 0) ~= assumed or info.recovery_sources ~= recovering or info.scope ~= scope then
    return nil, 'source_changed'
  end
  local remaining = deadline-charon.wall()
  if remaining <= 0 then return nil, 'budget' end
  local witness, reason = field:retreat_leg(checked.path,HORIZON,MAX_WORK,math.min(16,remaining),assumed > 0 or nil)
  if witness and ((witness.assumed_sources or 0) ~= assumed
    or witness.recovery_sources ~= recovering or witness.scope ~= scope) then
    return nil, 'source_changed'
  end
  return witness, reason
end

local function query(c, me, spot, deadline, pace_for)
  if not finite(deadline) then return nil, 'deadline_required' end
  if not (charon and charon.wall and charon.frame and charon.game_id and map and map.arrival_field
    and map.evaluate_safe_leg) then return nil, 'api_unavailable' end
  if charon.wall() >= deadline then return nil, 'budget' end
  if not point(me) or not me.alive or me.in_town or not finite(me.stamina) or not finite(me.max_stamina) then
    return nil, 'player_unavailable'
  end
  local game_id, frame = charon.game_id(), charon.frame()
  local native_frame = frame
  if charon.client_frame then native_frame = charon.client_frame() end
  if not finite(native_frame) or native_frame < 0 or native_frame ~= math.floor(native_frame) then return nil, 'stale' end
  if not game_id or not frame or not finite(me.id) or not finite(me.area) or me.area <= 0 then return nil, 'stale' end
  if type(spot) ~= 'table' or spot.found == false then return nil, 'no_leg' end
  if spot.game_id and spot.game_id ~= game_id or spot.player_id and spot.player_id ~= me.id
    or spot.area and spot.area ~= me.area or spot.capture_frame and spot.capture_frame > native_frame then return nil, 'stale' end
  if c.monster_frame ~= frame or c.missile_frame ~= frame or c.missile_area ~= me.area then return nil, 'stale_scene' end
  local anchor = {x=math.floor(me.x),y=math.floor(me.y)}
  local path = first_leg(c,me,spot,anchor)
  if not path then return nil, 'no_leg' end
  local units, lanes, hazards = c:monsters(), c.missile_lanes, c.ground_hazards
  if #units > MAX_MONSTERS or #lanes > 64 or #hazards > 128 then return nil, 'scene_limit' end
  local sources, expected, omissions, assumed = sources_for(units,me.area,anchor,deadline,pace_for)
  if not sources then return nil, expected end

  local pace = stamina.walk(me,true) and WALK_PACE or RUN_PACE
  local options = {risk=true,clearance=1,occupied=1,lead=0.5,pace=pace,
    threats=c:threats(me),missiles=lanes,hazards=hazards,
    coordinate_footprint=c.neural and c.neural.coordinate_footprint or nil}
  if charon.wall() >= deadline then return nil, 'budget' end
  local ok, checked, reason = pcall(map.evaluate_safe_leg,options,path)
  if not ok then return nil, 'leg_error' end
  if not checked then return nil, reason end
  if options.coordinate_footprint and not checked.coordinate_footprint then return nil, 'footprint_unavailable' end
  if checked.capture_frame ~= native_frame or checked.game_id ~= game_id or checked.player_id ~= me.id
    or checked.area ~= me.area or checked.anchor_x ~= anchor.x or checked.anchor_y ~= anchor.y then return nil, 'stale' end
  if checked.risk_there >= checked.risk_here then return nil, 'no_refuge' end
  if charon.wall() >= deadline then return nil, 'budget' end

  local captured, field, why, rejected = pcall(map.arrival_field,
    {radius=RADIUS,speed=pace,contact=true,recovery=true,allow_hypothetical=assumed > 0 or nil,monsters=sources})
  if not captured then return nil, 'capture_error' end
  if not field then return nil, why, rejected end
  local solved, witness, unavailable = pcall(retreat,field,checked,sources,expected,assumed,deadline)
  field:close()
  if not solved then return nil, 'field_error' end
  if not witness then return nil, unavailable end
  if charon.wall() >= deadline then return nil, 'budget' end
  local current_native = frame
  if charon.client_frame then current_native = charon.client_frame() end
  if witness.capture_frame ~= native_frame or current_native ~= native_frame
    or witness.game_id ~= game_id or witness.player_id ~= me.id
    or witness.area ~= me.area or witness.anchor_x ~= anchor.x or witness.anchor_y ~= anchor.y
    or witness.map_revision ~= checked.map_revision or charon.frame() ~= frame or charon.game_id() ~= game_id then
    return nil, 'stale'
  end
  checked.options = options
  return {slack_seconds=witness.latest_departure,escape_seconds=checked.travel_seconds,
    contact_profile=witness.contact_profile,
    scope=witness.scope,sources=#sources,assumed_sources=assumed,recovery_sources=witness.recovery_sources,
    capture_frame=native_frame,script_frame=frame,spot=checked,
    radius=RADIUS,horizon=HORIZON,omissions=omissions}
end

function evasion.query(c, me, spot, deadline)
  return query(c,me,spot,deadline)
end

function evasion.query_scenario(c, me, spot, deadline, pace_for)
  if type(pace_for) ~= 'function' then return nil, 'pace_unavailable' end
  return query(c,me,spot,deadline,pace_for)
end

return evasion
