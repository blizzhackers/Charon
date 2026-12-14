-- Conditional incoming damage from the unfinished swings the client presents.
--   local forecast = require 'lib.combat_forecast'
--   local result = forecast.evaluate(me, monsters, candidates, pace [, first_actions, missiles, max_ms])
--   local prepared, unavailable = forecast.prepare(...) -- same arguments, before dispatch
--   local result = forecast.resolve(prepared) -- once, in the same native client frame
-- This observes offered actions only; it never selects or executes one. Sources
-- stay alive and stationary, presentation phase is assumed aligned, and omitted
-- attacks, outgoing damage, recovery and notification lag remain unmodelled.
local value = require 'lib.value'
local world = require 'lib.world'
local forecast = {}
local MELEE_GEOMETRY = 'conditional_pending_melee_geometry'
local tally = {calls=0,supported=0,total_ms=0,max_ms=0,reasons={},omitted={}}
local prepared_inputs = setmetatable({}, {__mode='k'})
local admission_serial = 0
local HORIZON = 75 -- same three-second horizon as the candidate model, at 25 Hz
local MISSILE_HORIZON = 16 -- the native class-195 terrain prefix limit
local MISSILE_LIMIT = 64 -- the native projection input limit
local MISSILE_CELLS = 10 -- maximum crossed cells per native missile pose
local PATH_LIMIT = 128 -- points per native projection candidate
local MONSTER_LIMIT = 4096 -- client unit snapshot cap
local MAX_KEY = 9007199254740991 -- largest exact key accepted by the native binding
local SAMPLES = 32 -- paired conditional samples, not a calibrated risk bound
local LIFE_BIN = 1 -- one HP, retaining explicit rounding bounds for the exact initial snapshot
local RADIUS = 40 -- native capture limit; leaving the window is unsupported
local function clock() return charon and charon.wall and charon.wall() or os.clock()*1000 end

local function unavailable(reason,budget_phase)
  return {supported=false,reason=reason,complete=false,budget_phase=budget_phase}
end

local function deadline_for(began,max_ms)
  if max_ms==nil then return nil end
  if type(max_ms)~='number' or not (max_ms>=0 and max_ms<=16) then return nil,'invalid_budget' end
  if max_ms==0 then return nil,'budget' end
  return began+max_ms
end

local function project(me,pace,horizon,candidates,attacks,missiles,deadline)
  local began=clock()
  if deadline and began>=deadline then return nil,'budget',nil,nil,'before_capture' end
  local captured,field,why=pcall(map.arrival_field,{radius=RADIUS,speed=pace,monsters={}})
  local after_capture=clock()
  local capture_ms=after_capture-began
  if not captured then return nil,'capture: '..tostring(field) end
  if not field then return nil,'capture: '..tostring(why) end
  local remaining=deadline and deadline-after_capture
  if remaining and remaining<=0 then field:close(); return nil,'budget',nil,nil,'capture' end
  local ok,result,reason=pcall(field.project,field,{start={x=me.x,y=me.y,size_x=me.size_x},pace=pace,
    horizon_frames=horizon,candidates=candidates,attacks=attacks,missiles=missiles,max_ms=remaining})
  local project_ms=clock()-after_capture
  field:close()
  if not ok then return nil,'projection: '..tostring(result) end
  if not result then return nil,reason,nil,nil,reason=='budget' and 'projection' or nil end
  if deadline and clock()>=deadline then return nil,'budget',nil,nil,'projection_return' end
  return result,nil,capture_ms,project_ms
end

local function integer(n,low,high)
  return type(n)=='number' and n==math.floor(n) and n>=low and n<=high
end

local function coordinate(n)
  return type(n)=='number' and n>=-2147483648 and n<2147483648
end

local function array_count(rows,limit)
  if type(rows)~='table' then return nil end
  local count,last=0,0
  for index in next,rows do
    if not integer(index,1,limit) then return nil end
    count,last=count+1,math.max(last,index)
  end
  if count==last then return count end
end

local function copy_points(rows,limit,cells)
  local count=array_count(rows,limit)
  if not count then return nil end
  local points={}
  for i=1,count do
    local point=rows[i]
    if type(point)~='table' then return nil end
    local x,y=rawget(point,'x'),rawget(point,'y')
    if cells then
      if not integer(x,0,65535) or not integer(y,0,65535) then return nil end
    elseif not coordinate(x) or not coordinate(y) then return nil end
    points[i]={x=x,y=y}
  end
  return points
end

local function copy_missiles(rows,count,deadline)
  local missiles,seen={},{}
  for i=1,count do
    if deadline and clock()>=deadline then return nil,'budget' end
    local row=rows[i]
    if type(row)~='table' then return nil,'invalid_missiles' end
    local key,source=rawget(row,'key'),rawget(row,'poses')
    if not integer(key,0,MAX_KEY) or seen[key] then return nil,'invalid_missiles' end
    local poses=copy_points(source,MISSILE_HORIZON)
    if not poses or #poses==0 then return nil,'invalid_missiles' end
    local has_cells=rawget(source[1],'crossed_cells')~=nil
    for offset,pose in ipairs(poses) do
      local cells=rawget(source[offset],'crossed_cells')
      if (cells~=nil)~=has_cells then return nil,'invalid_missiles' end
      if has_cells then
        pose.crossed_cells=copy_points(cells,MISSILE_CELLS,true)
        if not pose.crossed_cells then return nil,'invalid_missiles' end
      end
    end
    seen[key]=true
    missiles[i]={key=key,poses=poses}
  end
  return missiles
end

local function live_context()
  if not charon or not charon.game_id or not game.me or not game.command_trace then return nil end
  local game_id=charon.game_id()
  if not integer(game_id,1,MAX_KEY) then return nil end
  local ok,me=pcall(game.me)
  if not ok or not me or me.alive~=true or not integer(me.id,0,4294967295)
    or not integer(me.area,1,2147483647) or not coordinate(me.x) or not coordinate(me.y) then return nil end
  -- The zero-row watermark has the native frame used by arrival projection.
  local read,_,frame=pcall(game.command_trace,0)
  if not read or not integer(frame,0,4294967295) or charon.game_id()~=game_id then return nil end
  return {game_id=game_id,frame=frame,id=me.id,area=me.area,x=me.x,y=me.y}
end

local function context_mismatch(me,live)
  if not live or me.id~=live.id or me.area~=live.area
    or me.game_id and (me.game_id~=live.game_id or me.frame~=live.frame) then return 'stale_context' end
  if me.x~=live.x or me.y~=live.y then return 'stale_start' end
end

-- Use confirmed hostile samples from this frame. A partial prefix remains partial.
function forecast.missile_prefixes(me,samples)
  local rows, ids = {}, {}
  if not game.missile_collision or not charon or not charon.frame or not charon.game_id then return rows,0 end
  for id,sample in pairs(samples) do
    if sample.hostile and sample.class_id==195 then ids[#ids+1]=id end
  end
  table.sort(ids)
  local frame,game_id=charon.frame(),charon.game_id()
  for i=1,math.min(#ids,MISSILE_LIMIT) do
    local id=ids[i]
    local snapshot,_,prefix=game.missile_collision(id,MISSILE_HORIZON)
    if snapshot and prefix and prefix.conditional and snapshot.id==id and snapshot.area==me.area
      and snapshot.frame==frame and snapshot.game_id==game_id and snapshot.owner_type==1
      and snapshot.owner==samples[id].owner then
      local poses={}
      for offset,step in ipairs(prefix.steps) do
        if step.frame_offset~=offset or step.area~=me.area then break end
        poses[#poses+1]=step
      end
      if #poses>0 then rows[#rows+1]={key=id,poses=poses} end
    end
  end
  return rows,#ids
end

-- Compare an already-active client route to the nominal interpolation of its
-- same waypoints. A terminal prefix sets the horizon for every candidate.
-- Optional max_ms includes this call's path and field capture and cleanup.
function forecast.compare_active_path(me,pace,missiles,max_ms)
  local deadline,budget_error=deadline_for(clock(),max_ms)
  if budget_error then return unavailable(budget_error) end
  if not game.player_path or not charon or not charon.frame or not charon.game_id or not map.arrival_field then
    return unavailable('player_projection_unavailable')
  end
  if not me or not me.alive or me.in_town or me.size_x~=2 then return unavailable('player_unavailable') end
  if not missiles or #missiles==0 then return unavailable('no_supported_missiles') end
  local path,prefix=game.player_path(MISSILE_HORIZON)
  if not path then return unavailable(prefix) end
  if path.game_id~=charon.game_id() or path.frame~=charon.frame() or path.player_id~=me.id
    or path.area~=me.area or path.x~=me.x or path.y~=me.y then return unavailable('stale_player_path') end
  if not prefix or not prefix.conditional then return unavailable('player_projection_unavailable') end
  if prefix.status~='horizon' and prefix.status~='path_end' then return unavailable(prefix.status) end
  local horizon=#prefix.steps
  if horizon<1 then return unavailable('empty_player_path') end
  local waypoints={}
  for i,point in ipairs(path.points) do waypoints[i]={x=point.x+0.5,y=point.y+0.5} end
  local candidates={{key=1,poses=prefix.steps},{key=2,path=waypoints,commit_frames=0},{key=3,path={},commit_frames=0}}
  local projection,why,capture_ms,project_ms=project(me,pace,horizon,candidates,{},missiles,deadline)
  if not projection then return unavailable(why) end
  if not projection.missile_comparisons then return unavailable('missile_projection_unavailable') end
  return {supported=true,complete=false,scope='conditional_active_path_geometry',horizon_frames=horizon,
    frame=path.frame,path=path,prefix=prefix,exact=projection.candidates[1],nominal=projection.candidates[2],
    hold=projection.candidates[3],capture_ms=capture_ms,project_ms=project_ms,
    missile_comparisons=projection.missile_comparisons,crossed_cell_tests=projection.crossed_cell_tests}
end

-- 0x5539B0 queues every kind 1..4 marker reached before the strict cycle bound.
-- Already-reached client markers are unknown/past, never invented next-frame hits.
function forecast.pending(animation)
  if not animation or animation.ordinary_valid~=true or animation.sequence~=false
    or not integer(animation.phase256,0,2147483647)
    or not integer(animation.speed256,1,32767)
    or not integer(animation.cycle256,1,2147483647)
    or animation.phase256>=animation.cycle256 then return nil end
  local result={}
  for _,marker in ipairs(animation.markers or {}) do
    if not integer(marker.frame,0,143) or not integer(marker.kind,1,255) then return nil end
    if marker.kind<=4 then
      local offset=math.max(1,math.ceil(marker.frame*256/animation.speed256))
      local remaining=math.ceil((marker.frame*256-animation.phase256)/animation.speed256)
      if offset*animation.speed256<animation.cycle256 and remaining>0 and remaining<=HORIZON then
        result[#result+1]={frame=remaining,marker=marker.frame}
      end
    end
  end
  return result
end

-- These two trajectories differ only by a prospective ordinary cast lock.
-- The common escape must be a current, checked straight leg from the controller.
local function committed_escape(me,actions,first_actions)
  if not first_actions then return nil end
  local cast, escape = actions[first_actions.cast], actions[first_actions.escape]
  local spot = escape and escape.spot
  local frame = me.frame or (charon and charon.frame and charon.frame())
  if not cast or not cast.skill or cast.melee or not spot or not spot.travel_seconds
    or not frame or spot.capture_frame~=frame or spot.player_id~=me.id or spot.area~=me.area
    or me.game_id and spot.game_id~=me.game_id
    or spot.anchor_x~=math.floor(me.x) or spot.anchor_y~=math.floor(me.y) then return nil,'unchecked_leg' end
  if not game.cast_animation then return nil,'animation_unavailable' end
  local timing,why=game.cast_animation(cast.skill.id)
  if not timing then return nil,why or 'animation_unavailable' end
  if not integer(timing.client_passes,1,HORIZON) then return nil,'unsupported_commitment' end
  return {cast=first_actions.cast,escape=first_actions.escape,key=#actions+1,commit_frames=timing.client_passes}
end

local function risk_solver(me,distributions,frame,bounded,deadline)
  local life256,max_life256=me.life*256,me.max_life*256
  if bounded then
    local attacks={}
    for i,row in ipairs(distributions) do attacks[i]=row.physical end
    local defense=attacks[1]
    local remaining=deadline and deadline-clock()
    if remaining and remaining<=0 then return nil,'budget' end
    local ok,bank,why=pcall(policy.compile_melee,{max_life256=max_life256,bin_width=LIFE_BIN,
      flat_reduction=defense.flat_reduction,resistance=defense.resistance,attacks=attacks,max_ms=remaining})
    if not ok then return nil,bank end
    if not bank then return nil,why end
    return function(events)
      local schedule={}
      for i,event in ipairs(events) do schedule[i]={seconds=event.frame/25,attack=event.distribution} end
      local remaining=deadline and deadline-clock()
      if remaining and remaining<=0 then return nil,'budget' end
      local death_lower,death_upper,life_lower,life_upper=policy.melee_risk_exact(bank,life256,schedule,remaining)
      if death_lower==nil then return nil,death_upper end
      return {life_lower=life_lower,life_upper=life_upper,death_lower=death_lower,death_upper=death_upper}
    end
  end
  return function(events)
    local simulation=policy.rollout({actors={{id=me.id,life256=life256,max_life256=max_life256}},
      distributions=distributions,events=events,player=1,horizon=HORIZON,seed=frame,samples=SAMPLES})
    local sum,deaths=0,0
    for _,sample in ipairs(simulation.samples) do
      sum=sum+sample.life256[1]
      if sample.life256[1]==0 then deaths=deaths+1 end
    end
    return {mean_life=sum/SAMPLES/256,deaths=deaths}
  end
end

local function class_geometry_rejection(info,mode)
  if not info or info.mode_chart~=0 then return 'mode_chart' end
  local prefix=mode==4 and 'attack' or 'attack2'
  if not integer(info[prefix..'_missile'],-32768,-1) then return 'missile' end
  local moving=info[prefix..'_moves']
  if type(moving)~='boolean' then return 'movement_unknown' end
  if moving then return 'moving_attack' end
end

local function pending_source(me,unit,melee_geometry)
  if unit.area~=me.area or not unit.x or not unit.y then return nil,'position' end
  if melee_geometry and (not coordinate(unit.x) or not coordinate(unit.y)) then return nil,'position' end
  if not melee_geometry and (unit.unique or unit.superunique or unit.champion or unit.minion or #(unit.enchants or {})>0) then
    return nil,'modifiers'
  end
  if unit.mode~=4 and unit.mode~=5 then return nil,'unsupported_mode' end
  local info=value.monster(unit.class_id)
  local base,why
  if melee_geometry then
    why=class_geometry_rejection(info,unit.mode)
    if why then return nil,why end
  else
    base,why=value.physical_attack(info,unit.mode)
    if not base then return nil,why end
    if base.moving then return nil,'moving_attack' end
  end
  local animation=game.animation('monster',unit.id)
  if not animation or animation.attack_target_known~=true
    or animation.attack_target_type~=0 or animation.attack_target_id~=me.id then return nil,'target_or_skill' end
  local pending=forecast.pending(animation)
  if not pending then return nil,'animation' end
  if #pending==0 then return nil,'no_future_marker' end
  if not integer(unit.size_x,0,127) or not integer(info.melee_range,0,254) then return nil,'geometry' end
  if melee_geometry then return {pending=pending,range=info.melee_range} end
  local chance=game.attack_chance(unit.class_id,unit.mode,'melee')
  if not chance then return nil,'attack_probability' end
  return {base=base,pending=pending,range=info.melee_range,chance=chance}
end

-- The live controller can reuse the same admission checks without
-- invoking the rollout, scoring a route or retaining the unit snapshot.
function forecast.melee_windup(me,unit)
  return pending_source(me,unit,true)
end

local function observe(me,monsters,actions,pace,first_actions,missiles,deadline,split,admission,melee_geometry)
  local bounded=not melee_geometry and policy and policy.compile_melee and policy.melee_risk_exact
  local melee=game.animation and (melee_geometry or policy and (bounded or policy.rollout) and game.attack_chance)
  if split then
    local missile_count=missiles==nil and 0 or array_count(missiles,MISSILE_LIMIT)
    if not missile_count then return nil,unavailable('invalid_missiles') end
    if missile_count>0 then
      local copy,why=copy_missiles(missiles,missile_count,deadline)
      if not copy then return nil,unavailable(why) end
      missiles=copy
    else missiles=nil end
  end
  local has_missiles=missiles and #missiles>0
  if not map.arrival_field or not (melee or has_missiles) then return nil,unavailable('api_unavailable') end
  if not me or me.alive~=true or me.in_town or me.can_act~=true then return nil,unavailable('player_unavailable') end
  if not melee_geometry and me.difficulty~=0 then return nil,unavailable('difficulty') end
  local player={id=me.id,area=me.area,x=me.x,y=me.y,size_x=me.size_x}
  if not integer(player.size_x,0,127) then return nil,unavailable('player_metadata') end
  if not melee_geometry then
    if type(me.life)~='number' or type(me.max_life)~='number'
      or not integer(me.life*256,256,2147483647) or not integer(me.max_life*256,me.life*256,2147483647) then
      return nil,unavailable('player_metadata')
    end
    player.life,player.max_life=me.life,me.max_life
  end
  if split then
    local live=live_context()
    if admission then admission.context=live end
    if not live then return nil,unavailable('provenance_unavailable') end
    local why=context_mismatch(player,live)
    if why then return nil,unavailable(why) end
    if player.size_x~=2 then return nil,unavailable('player_metadata') end
    player.game_id,player.frame=live.game_id,live.frame
    if type(pace)~='number' or not (pace>0 and pace<math.huge) then return nil,unavailable('invalid_pace') end
    if not array_count(monsters,MONSTER_LIMIT) then return nil,unavailable('invalid_monsters') end
    if not array_count(actions,32) or #actions==0 then
      return nil,unavailable(type(actions)=='table' and #actions>32 and 'candidate_limit' or 'invalid_candidates')
    end
    if first_actions~=nil and type(first_actions)~='table' then return nil,unavailable('invalid_first_actions') end
  end
  if #actions>32 then return nil,unavailable('candidate_limit') end
  local attacks,event_banks={},{}
  local distributions=not melee_geometry and {} or nil
  local flat_reduction,resistance
  local covered,omitted,total=0,{},0
  if admission and melee then admission.scan='partial' end
  for _,unit in ipairs(monsters) do
    if deadline and clock()>=deadline then return nil,unavailable('budget') end
    if split and type(unit)~='table' then return nil,unavailable('invalid_monsters') end
    if melee and world.hostile(unit) then
      total=total+1
      local row
      if admission then
        row={unit.id,unit.class_id,unit.mode,'interrupted'}
        admission.rows[#admission.rows+1]=row
      end
      if split and (not integer(unit.id,0,4294967295) or not integer(unit.class_id,0,4294967295)) then
        if row then row[4]='invalid_monsters' end
        return nil,unavailable('invalid_monsters')
      end
      local source,why=pending_source(player,unit,melee_geometry)
      if not source then
        if row then row[4]=why end
        omitted[why]=(omitted[why] or 0)+1
      elseif #attacks+#source.pending>32 then
        if row then row[4]='attack_limit' end
        return nil,unavailable('attack_limit')
      else
        local bank
        if distributions then
          if flat_reduction==nil then
            flat_reduction,resistance=game.stat('player',player.id,34),game.stat('player',player.id,36)
            if split and (not integer(flat_reduction,-2147483648,2147483647)
              or not integer(resistance,-2147483648,2147483647)) then
              if row then row[4]='player_metadata' end
              return nil,unavailable('player_metadata')
            end
          end
          bank=#distributions+1
          local base,chance=source.base,source.chance
          distributions[bank]={physical={victim=1,min=base.min,max=base.max,critical=base.critical,
            to_hit=chance.to_hit/100,block=chance.block/100,flat_reduction=flat_reduction,resistance=resistance}}
        end
        for _,event in ipairs(source.pending) do
          local key=unit.id*256+event.marker
          if split and (event_banks[key] or not coordinate(unit.x) or not coordinate(unit.y)) then
            if row then row[4]='invalid_attacks' end
            return nil,unavailable('invalid_attacks')
          end
          attacks[#attacks+1]={key=key,frame=event.frame,x=unit.x,y=unit.y,mode=unit.mode,
            size_x=unit.size_x,melee_range=source.range}
          event_banks[key]=bank or true
        end
        covered=covered+1
        if row then row[4]='admitted' end
      end
    end
  end
  if admission and melee then admission.scan='complete' end
  if distributions and deadline and #attacks>0 and not bounded then return nil,unavailable('bounded_risk_unavailable') end
  if #attacks==0 and not has_missiles then
    local result=unavailable('no_supported_pending_attacks')
    result.omitted,result.total=omitted,total
    return nil,result
  end
  local candidates,standing_aliases={},{}
  local escape_path
  local standing
  for index,candidate in ipairs(actions) do
    if deadline and clock()>=deadline then return nil,unavailable('budget') end
    -- Casts/waits stand throughout this incoming-only scenario. No imagined
    -- outgoing kill or chill is credited to them; movement uses its offered path.
    if candidate.spot then
      local path=candidate.spot.path
      if not path then return nil,unavailable('missing_candidate_path') end
      if split then
        path=copy_points(path,PATH_LIMIT)
        if not path then return nil,unavailable('invalid_candidate_path') end
      end
      candidates[#candidates+1]={key=index,path=path,commit_frames=0}
      if first_actions and index==first_actions.escape then escape_path=path end
    elseif standing then
      standing_aliases[#standing_aliases+1]=index
    else
      standing=index
      candidates[#candidates+1]={key=index,path={},commit_frames=0}
    end
  end
  local comparison,compare_reason
  if first_actions then
    if #candidates<32 then comparison,compare_reason=committed_escape(player,actions,first_actions)
    else compare_reason='candidate_limit' end
  end
  if comparison then
    candidates[#candidates+1]={key=comparison.key,path=escape_path,commit_frames=comparison.commit_frames}
  end
  return {me=player,pace=pace,candidates=candidates,attacks=attacks,missiles=missiles,
    distributions=distributions,event_banks=event_banks,bounded=not not bounded,melee_geometry=melee_geometry,
    covered=covered,omitted=omitted,total=total,standing=standing,standing_aliases=standing_aliases,
    comparison=comparison,compare_reason=compare_reason}
end

local function compute(scratch)
  local me,pace,candidates,attacks,missiles,deadline=
    scratch.me,scratch.pace,scratch.candidates,scratch.attacks,scratch.missiles,scratch.deadline
  if deadline and clock()>=deadline then return unavailable('budget','before_resolve') end
  if me.game_id then
    local why=context_mismatch(me,live_context())
    if why then return unavailable(why) end
  end
  -- Arrival captures current collision and bodies; all other model inputs were observed before dispatch.
  local projection,why,capture_ms,project_ms,budget_phase=project(me,pace,#attacks>0 and HORIZON or MISSILE_HORIZON,
    candidates,attacks,missiles,deadline)
  if not projection then return unavailable(why,budget_phase) end
  if me.game_id and (projection.frame~=me.frame or projection.player_id~=me.id
    or projection.level~=me.area or charon.game_id()~=me.game_id) then return unavailable('stale_context') end
  local has_missiles=missiles and #missiles>0
  if has_missiles and projection.missile_comparisons==nil then return unavailable('missile_projection_unavailable') end
  local bounded,comparison,melee_geometry=scratch.bounded,scratch.comparison,scratch.melee_geometry
  local scope='conditional_pending_incoming_only'
  if has_missiles then scope=#attacks>0 and 'conditional_melee_and_missile_geometry' or 'conditional_missile_geometry' end
  local result={supported=true,complete=false,total=scratch.total,covered=scratch.covered,omitted=scratch.omitted,
    events=#attacks,schedule=attacks,samples=not melee_geometry and #attacks>0 and not bounded and SAMPLES or nil,
    candidates={},cell_checks=projection.cell_checks,frame=projection.frame,scope=scope,
    capture_ms=capture_ms,project_ms=project_ms,risk_ms=not melee_geometry and 0 or nil,
    missile_comparisons=projection.missile_comparisons,crossed_cell_tests=projection.crossed_cell_tests,
    commitment=comparison,commitment_reason=scratch.compare_reason}
  local simulated,solve,solver_error={}
  for _,candidate in ipairs(projection.candidates) do
    if deadline and clock()>=deadline then return unavailable('budget','candidate') end
    local row={key=candidate.key,supported=candidate.supported,reason=candidate.reason,contacts=candidate.contacts,
      missiles=candidate.missiles}
    if comparison and row.key==comparison.key then comparison.delayed=row
    else
      result.candidates[row.key]=row
      if comparison and row.key==comparison.escape then comparison.immediate=row end
    end
    if candidate.supported and melee_geometry then
      local keys={}
      for _,contact in ipairs(candidate.contacts) do
        if contact.in_range then keys[#keys+1]=contact.key end
      end
      row.contact_count,row.contact_keys=#keys,keys
    elseif candidate.supported and #attacks>0 then
      local events={}
      for _,contact in ipairs(candidate.contacts) do
        if contact.in_range then
          events[#events+1]={key=contact.key,frame=contact.frame,distribution=assert(scratch.event_banks[contact.key]),
            survives_source_death=true}
        end
      end
      table.sort(events,function(a,b) return a.frame<b.frame or a.frame==b.frame and a.key<b.key end)
      -- Sources are assumed alive throughout: this scenario contains no outgoing
      -- effects. Environment events express that condition without fabricated HP.
      row.events=#events
      if #events==0 then
        if bounded then row.life_lower,row.life_upper,row.death_lower,row.death_upper=me.life,me.life,0,0
        else row.mean_life,row.deaths=me.life,0 end
      else
        -- Each key fixes the frame and distribution within this capture.
        -- Standing casts with the same schedule share the same paired draws.
        local keys={}
        for i,event in ipairs(events) do keys[i]=event.key end
        local key=table.concat(keys,',')
        local outcome=simulated[key]
        if not outcome then
          local began=clock()
          if not solve and not solver_error then
            solve,solver_error=risk_solver(me,scratch.distributions,projection.frame,bounded,deadline)
          end
          if solver_error=='budget' then return unavailable('budget','risk_compile') end
          local ok,estimate,risk_error
          if solve then ok,estimate,risk_error=pcall(solve,events)
          else ok,estimate=false,solver_error end
          if ok and risk_error=='budget' then return unavailable('budget','risk_solve') end
          result.risk_ms=result.risk_ms+clock()-began
          outcome=ok and estimate or {error='risk: '..tostring(ok and risk_error or estimate)}
          simulated[key]=outcome
        end
        if outcome.error then row.supported,row.reason=false,outcome.error
        else for field,value in pairs(outcome) do row[field]=value end end
      end
    end
  end
  for _,key in ipairs(scratch.standing_aliases) do
    local row={}
    for field,value in pairs(result.candidates[scratch.standing]) do row[field]=value end
    row.key=key
    result.candidates[key]=row
  end
  return result
end

local function finish(result,began,deadline,melee_geometry)
  local ended=clock()
  if deadline and ended>=deadline and result.supported then result=unavailable('budget','publication') end
  if melee_geometry then result.scope=MELEE_GEOMETRY end
  result.elapsed_ms=ended-began
  tally.calls=tally.calls+1
  tally.total_ms=tally.total_ms+result.elapsed_ms
  tally.max_ms=math.max(tally.max_ms,result.elapsed_ms)
  if result.supported then tally.supported=tally.supported+1
  else tally.reasons[result.reason]=(tally.reasons[result.reason] or 0)+1 end
  for reason,count in pairs(result.omitted or {}) do
    tally.omitted[reason]=(tally.omitted[reason] or 0)+count
  end
  return result
end

local function prepare_inputs(began,split,admission,melee_geometry,me,monsters,actions,pace,first_actions,missiles,max_ms)
  local deadline,budget_error=deadline_for(began,max_ms)
  if budget_error then return nil,unavailable(budget_error) end
  local ok,scratch,failure=pcall(observe,me,monsters,actions,pace,first_actions,missiles,deadline,split,admission,melee_geometry)
  if not ok then return nil,unavailable('forecast_error: '..tostring(scratch)) end
  if not scratch then return nil,failure end
  if deadline and clock()>=deadline then return nil,unavailable('budget') end
  scratch.began,scratch.deadline=began,deadline
  return scratch
end

local function resolve_inputs(scratch)
  local ok,result=pcall(compute,scratch)
  if not ok then result=unavailable('forecast_error: '..tostring(result)) end
  return finish(result,scratch.began,scratch.deadline,scratch.melee_geometry)
end

-- Failed preparation returns the usual unavailable result as its second value.
-- A valid ticket is consumed by any resolve attempt, including stale or budget failures.
function forecast.prepare(me,monsters,actions,pace,first_actions,missiles,max_ms,trace_admission,melee_geometry)
  local began=clock()
  melee_geometry=melee_geometry==true
  local admission
  if trace_admission==true then
    admission_serial=admission_serial+1
    admission={attempt=admission_serial,scan='not_started',rows={},scope=melee_geometry and MELEE_GEOMETRY or nil}
  end
  local scratch,failure=prepare_inputs(began,true,admission,melee_geometry,me,monsters,actions,pace,first_actions,missiles,max_ms)
  if not scratch then
    failure=finish(failure,began,nil,melee_geometry)
    if admission then
      admission.prepare_reason=failure.reason
      return nil,failure,admission
    end
    return nil,failure
  end
  local ticket={}
  prepared_inputs[ticket]=scratch
  if admission then return ticket,nil,admission end
  return ticket
end

function forecast.resolve(ticket)
  local scratch=type(ticket)=='table' and prepared_inputs[ticket]
  if not scratch then return unavailable('invalid_prepared') end
  prepared_inputs[ticket]=nil
  return resolve_inputs(scratch)
end

function forecast.evaluate(...)
  local began=clock()
  local scratch,failure=prepare_inputs(began,false,nil,false,...)
  if not scratch then return finish(failure,began) end
  return resolve_inputs(scratch)
end

-- This formats only retained observations. No native context is read here.
function forecast.report_admission(admission,result,discarded)
  local outcome,reason
  if admission.prepare_reason then outcome,reason='prepare_failed',admission.prepare_reason
  elseif result then outcome,reason=result.supported and 'resolved' or 'resolve_failed',result.reason
  else outcome,reason='discarded',discarded or 'decision_not_executed' end
  local context=admission.context or {}
  local function number(value)
    return integer(value,0,MAX_KEY) and tostring(value) or 'unavailable'
  end
  local function token(value)
    return (value or 'none'):sub(1,64):gsub('[^%w_.-]','_')
  end
  local prefix=string.format('forecast: admission attempt=%d game_id=%s frame=%s player_id=%s area=%s scan=%s prepare=%s outcome=%s reason=%s count=%d',
    admission.attempt,number(context.game_id),number(context.frame),number(context.id),number(context.area),
    admission.scan,admission.prepare_reason and 'failed' or 'ready',outcome,token(reason),#admission.rows)
  if result and result.budget_phase then prefix=prefix..' budget_phase='..result.budget_phase end
  if admission.scope then prefix=prefix..' scope='..admission.scope end
  -- At most 32 rows per pipe message, even with maximum-width IDs and reason codes.
  local batches=math.max(1,math.ceil(#admission.rows/32))
  for part=1,batches do
    local rows={}
    for i=(part-1)*32+1,math.min(part*32,#admission.rows) do
      local row=admission.rows[i]
      rows[#rows+1]=number(row[1])..'/'..number(row[2])..'/'..number(row[3])..':'..token(row[4])
    end
    print(string.format('%s part=%d/%d sources={%s}',prefix,part,batches,table.concat(rows,',')))
  end
end

-- Repeated unavailable reasons are quiet per tick, but still count toward coverage and cost.
function forecast.report()
  local function counts(source)
    local rows={}
    for reason,count in pairs(source) do rows[#rows+1]=reason..'='..count end
    table.sort(rows)
    return table.concat(rows,',')
  end
  print(string.format('forecast: tally calls=%d supported_results=%d unavailable=%d total_ms=%.3f max_ms=%.3f reasons={%s} omitted={%s}',
    tally.calls,tally.supported,tally.calls-tally.supported,tally.total_ms,tally.max_ms,counts(tally.reasons),counts(tally.omitted)))
end

return forecast
