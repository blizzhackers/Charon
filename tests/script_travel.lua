-- Reactive headings use only the issued leg and matching current client motion.
local travel = require('lib.travel')
local old_game, old_map, old_act = game, map, act
local old_frame,old_game_id=charon.frame,charon.game_id
local frame,game_id=100,9
charon.frame=function() return frame end
charon.game_id=function() return game_id end
local me={id=7,x=18.5,y=5.5,area=2,mode=3,stamina=40,max_stamina=40}
local door,motion
local plans,sends=0,0
game={me=function() return me end,units=function() return door and {door} or {} end,motion=function() return motion end}
map={path=function() plans=plans+1; return {{x=25,y=5},{x=30,y=0}} end,
  path_to_level=function() error('heading must not search a level route') end,line_of_sight=function() return false end}
act={ready=function() return true end,move=function() sends=sends+1; return true end}
local trip=travel.new()
local mover=trip.mover
mover:to(30,0); mover:tick()
assert(plans==1 and sends==1 and mover.issued_player_id==me.id and mover.issued_game_id==game_id,
  'ordinary planning and accepted movement must record the issued leg identity')
local issued_path=mover.path
local saved={}; for k,v in pairs(mover) do saved[k]=v end
map.path=function() error('heading must not search a point route') end
act=setmetatable({}, {__index=function() error('heading must not dispatch commands') end})
local function reset()
  for k in pairs(mover) do mover[k]=nil end
  for k,v in pairs(saved) do mover[k]=v end
  frame,game_id=100,9
  me.id,me.area,me.mode,me.x,me.y=7,2,3,18.5,5.5
  trip.status,trip.target,trip.hop='moving',3,{from=2,to=3,kind='warp',x=30,y=0}
  motion={frame=frame,player_id=me.id,active=true,mode=3,pending_action=0,
    goal_x=25,goal_y=5,target_x=23,target_y=5,waypoint_x=19,waypoint_y=6}
  door=nil
end
reset()
local heading=trip:dodge_heading(me)
assert(heading.x==1 and heading.y==1,'native current corner, not a later route point or shortened target, supplies the bias')
for k,v in pairs(saved) do assert(mover[k]==v,'heading must not change mover state: '..k) end
for k in pairs(mover) do assert(saved[k]~=nil,'heading must not add mover state: '..k) end
assert(mover.path==issued_path and plans==1 and sends==1)
trip.hop.kind='border'
assert(trip:dodge_heading(me).x==1,'border bias uses the same live leg without a topology query')
frame=101; motion.frame=frame
assert(trip:dodge_heading(me),'the previously ticked mover can provide the next frame bias')
do
  local saved_clock=charon.client_frame
  local native=1018
  charon.client_frame=function() return native end
  motion.frame=native
  motion.game_id,motion.area,motion.target_token_present=game_id,me.area,false
  assert(trip:dodge_heading(me),'the live waypoint uses the native observation clock')
  motion.target_token_present=true
  assert(not trip:dodge_heading(me),'an unresolved unit target can retain the same goal')
  motion.target_token_present=false
  motion.area=me.area+1
  assert(not trip:dodge_heading(me),'a different area invalidates the movement sample')
  motion.area=me.area
  motion.game_id=game_id+1
  assert(not trip:dodge_heading(me),'a new game can reuse both the player ID and the waypoint')
  motion.game_id=game_id
  motion.frame=frame
  assert(not trip:dodge_heading(me),'a stale motion matching only the script tick cannot authorize a heading')
  native=nil
  assert(not trip:dodge_heading(me),'an unavailable native clock cannot authorize a heading')
  charon.client_frame=saved_clock
end
for _,change in ipairs({
  function() trip.status='failed' end, function() trip.status='idle' end,
  function() trip.hop=nil end, function() trip.hop.from=4 end, function() trip.target=me.area end,
  function() trip.hop.x=me.x+5; trip.hop.y=me.y end,
  function() mover.status='failed' end, function() mover.door={} end, function() mover.door_mover={} end,
  function() mover.object_action={} end, function() mover.replan_pending=true end,
  function() mover.path=nil end, function() mover.index=2 end, function() mover.issued=nil end,
  function() mover.issued_area=4 end, function() mover.issued_player_id=8 end,
  function() mover.issued_game_id=10 end, function() mover.issued_frame=101 end,
  function() game_id=0 end, function() me.id=nil end, function() mover.tick_y=nil end,
  function() frame=102; motion.frame=frame end, function() me.x=4 end,
  function() motion=nil end, function() motion.frame=99 end, function() motion.player_id=8 end,
  function() motion.active=false end, function() motion.pending_action=1 end,
  function() motion.pending_action=nil end, function() motion.path_target={type_id=1,id=8} end,
  function() motion.mode=4; me.mode=4 end, function() me.mode=1 end,
  function() motion.goal_x=30 end, function() motion.goal_y=nil end,
  function() motion.waypoint_x=nil end,
  function() motion.waypoint_x=18; motion.waypoint_y=5 end,
}) do
  reset(); change()
  assert(not trip:dodge_heading(me),'stale, interrupted or unproved coordinate legs must supply no bias')
end
reset(); door={id=1,x=19,y=6,door=true,mode=0}
assert(not trip:dodge_heading(me),'a nearby closed door suppresses the native-corner bias')
assert(plans==1 and sends==1,'all reactive heading checks must make zero full path calls and zero sends')
charon.frame,charon.game_id=old_frame,old_game_id
-- A route to a stair may cut through a corner of a neighbouring level: keep
-- following it instead of planning again from each side of the open border.
do
  local now=10000
  local saved_now=charon.now
  charon.now=function() return now end
  local player={x=0,y=0,area=2}
  game={me=function() return player end,units=function() return {} end,level_name=function(id) return 'area'..id end}
  local plans,ticks=0,0
  local detour=travel.new()
  detour.mover={status='moving',tick=function(self) ticks=ticks+1; return self.status end,
    to=function(self) plans=plans+1; self.status='moving' end,
    to_level=function(self) plans=plans+1; self.status='moving' end,stop=function() end}
  detour.status,detour.target='moving',8
  detour.hop={from=2,to=8,kind='warp',x=100,y=100,attempts=0,used_at=0}
  player.area=1
  for _=1,20 do now=now+40; assert(detour:tick()=='moving') end
  assert(plans==0 and ticks==20,'a warp route crossing a third level must keep its plan')
  player.area=2
  now=now+40; detour:tick()
  assert(plans==0 and detour.hop.cross_since==nil,'returning to the hop level clears the detour clock')
  player.area=1
  now=now+40; detour:tick()
  now=now+20001
  map.exits=function() return {} end
  detour:tick()
  assert(detour.status=='failed' or plans>0,'an expired detour releases the route to the actual area')
  charon.now=saved_now
end

-- Route jobs wait for an eligible travel tick and publish only a current route.
do
  local saved_now, saved_frame, saved_wall = charon.now, charon.frame, charon.wall
  local frame, wall, wall_reads = 1, 0, 0
  charon.now=function() return frame*40 end
  charon.frame=function() return frame end
  charon.wall=function() wall_reads=wall_reads+1; return wall end
  local player={x=0.5,y=0.5,area=2,mode=1,stamina=40,max_stamina=40}
  local door, warp, sends, scans, invalidations, sync = nil, nil, 0, 0, 0, 0
  game={me=function() return player end,level_name=tostring,
    units=function(kind)
      if kind=='warp' then return warp and {warp} or {} end
      scans=scans+1
      return door and {door} or {}
    end}
  local route={{x=10,y=0},cost=7}
  local status, detour, stale_result, busy, active = 'running', true, false, false, nil
  local begins, steps, results, closes = 0, 0, 0, 0
  local step_ms, step_cost, avoid_cost = nil, 0, 0
  local zones={}
  for i=1,65 do zones[i]={x=i,y=1,radius=1} end
  local function begin(opts)
    begins=begins+1
    assert(opts.step==15 and not opts.levels)
    assert(#opts.avoid==64 and opts.avoid[1]==zones[1] and opts.avoid[64]==zones[64] and #zones==65)
    for i=1,#opts.avoid do assert(opts.avoid[i]==zones[i],'keep the first 64 zones in order') end
    if busy then return nil, 'busy' end
    assert(not active,'a replacement may not leak the old native slot')
    local x, area=math.floor(player.x), player.area
    local job={}
    function job:step(...)
      assert(active==self)
      if step_ms then
        local work, ms = ...
        assert(select('#',...)==2 and work==8192 and ms==step_ms)
      else
        assert(select('#',...)==0,'the default keeps the old step arity')
      end
      steps=steps+1
      wall=wall+step_cost
      if x~=math.floor(player.x) or area~=player.area then return 'stale',0 end
      return status,0
    end
    function job:result()
      assert(active==self and status=='found')
      results=results+1
      if stale_result or x~=math.floor(player.x) or area~=player.area then return nil,'stale' end
      return route,0.1,0.2,detour
    end
    function job:close()
      assert(active==self,'the mover must close the owned handle exactly once')
      closes=closes+1
      active=nil
    end
    active=job
    return job,0.1
  end
  map={
    exits=function(area)
      return area==2 and {{level=3,kind='border'}} or {{level=4,kind='border'}}
    end,
    invalidate=function() invalidations=invalidations+1 end,
    path_to_level=function() sync=sync+1; return route end,
    begin_level_path=function(level, opts)
      assert(level==player.area+1)
      return begin(opts)
    end,
  }
  act={ready=function() return true end,move=function(x,y)
    assert(x==10 and y==0)
    sends=sends+1
    return true
  end}
  local legacy=travel.new()
  legacy:to(3); assert(legacy:tick()=='moving' and sync==1)
  legacy:stop()
  local trip=travel.new{async_routes=true,avoid=function() wall=wall+avoid_cost; return zones end}
  local mover=trip.mover
  local function advance()
    frame=frame+1
    return trip:tick()
  end
  trip:to(4)
  assert(not trip:dodge_heading(player) and begins==0)
  assert(advance()=='moving' and begins==0 and mover.route_plan)
  busy=true
  assert(advance()=='moving' and begins==1 and not active and steps==0 and sync==1)
  assert(trip:tick()=='moving' and begins==1,'same frame must defer another begin')
  busy=false
  assert(advance()=='moving' and active and begins==2 and steps==0)
  door={door=true,id=5,mode=0,x=2,y=0}
  assert(advance()=='moving' and steps==1 and trip:tick()=='moving' and steps==1)
  assert(not trip:dodge_heading(player) and not mover.path and not mover.detour and not mover.through)
  assert(not mover.door and scans==0 and sends==0 and invalidations==0 and trip.hop.attempts==0)

  -- Reactive movement skipped trip service. Resuming must reject its old start,
  -- then capture the actual position, without counting a route failure.
  frame=frame+2
  player.x=1.5
  assert(not trip:dodge_heading(player) and steps==1 and begins==2 and active)
  assert(advance()=='moving' and not active and closes==1 and not mover.progress_at)
  assert(trip.hop.attempts==0 and invalidations==0 and scans==0)
  assert(advance()=='moving' and active and begins==3)
  status, stale_result = 'found', true
  assert(advance()=='moving' and not active and closes==2 and results==1 and not mover.path)
  assert(trip.hop.attempts==0 and not mover.progress_at)
  assert(advance()=='moving' and active and begins==4)
  stale_result=false
  assert(advance()=='moving' and not active and closes==3 and results==2 and mover.path==route)
  assert(mover.path.cost==7 and mover.detour and not mover.through and sends==0)
  door=nil
  assert(advance()=='moving' and sends==1)

  -- Avoid refresh discards unpublished classification and retains progress time.
  local progress=mover.progress_at
  trip:replan()
  assert(not mover.detour and not mover.through and not mover.path and mover.progress_at==progress)
  assert(advance()=='moving' and active)
  trip:replan()
  assert(not active and closes==4 and mover.progress_at==progress)
  assert(advance()=='moving' and active)
  trip:release_plan()
  assert(not active and closes==5 and mover.route_plan and mover.progress_at==progress)
  assert(advance()=='moving' and active)
  detour=false
  assert(advance()=='moving' and closes==6 and mover.through and not mover.detour and mover.progress_at==progress)

  trip:replan()
  assert(advance()=='moving' and active)
  player.area=3 -- an old native move carried us across the hop before publication
  assert(advance()=='moving' and not active and closes==7 and trip.hop.from==3 and mover.route_plan)
  assert(advance()=='moving' and active)
  trip:to(4)
  assert(not active and closes==8 and not mover.route_plan)
  assert(advance()=='moving' and advance()=='moving' and active)
  trip:stop()
  assert(not active and closes==9 and not mover.route_plan and sends==1)

  -- Each terminal search gets the existing door/no-route recovery once.
  local interactions=0
  act.interact=function(object)
    assert(not active and object==door)
    interactions=interactions+1
    return true
  end
  for _, outcome in ipairs({'limit','blocked_start','exhausted'}) do
    status='running'
    trip:to(4)
    assert(advance()=='moving' and advance()=='moving' and active)
    local checked, refreshed = scans, invalidations
    assert(advance()=='moving' and scans==checked and invalidations==refreshed)
    door=outcome=='limit' and {door=true,id=6,mode=0,x=2,y=0} or nil
    status=outcome
    assert(advance()=='moving' and not active and scans==checked+1)
    if door then
      assert(mover.door.id==door.id and mover.tried_doors[door.id] and trip.hop.attempts==0 and interactions==0)
      assert(advance()=='moving' and advance()=='moving' and interactions==1)
      door.mode=1
      assert(advance()=='moving' and mover.route_plan and not active and invalidations==refreshed+1)
    else
      assert(invalidations==refreshed+1 and trip.hop.attempts==1 and mover.route_plan)
    end
    assert(sync==1 and sends==1)
    trip:stop()
  end

  local warp_x, warp_y = 100.75, 0.25
  local warp_exit = {level=5,kind='warp',x=warp_x,y=warp_y}
  map.exits=function(area)
    if area==2 then return {{level=3,kind='border'}} end
    return area==3 and {warp_exit} or {}
  end
  local point_begins, point_sync = 0, 0
  map.path=function(x,y)
    assert(x==warp_x and y==warp_y)
    point_sync=point_sync+1
    return route
  end
  map.begin_path=function(x,y,opts)
    assert(x==warp_x and y==warp_y,'point capture must use the warp exit coordinates')
    point_begins=point_begins+1
    return begin(opts)
  end
  legacy:to(5)
  assert(legacy:tick()=='moving' and point_sync==1 and point_begins==0)
  legacy:stop()

  status, player.area = 'running', 2
  trip:to(5)
  assert(advance()=='moving' and advance()=='moving' and active and mover.route_plan.area==2)
  player.area=3
  assert(trip:tick()=='moving' and not active and trip.hop.kind=='warp' and mover.route_plan)
  assert(trip:tick()=='moving' and point_begins==0,'the frame gate must span border and point replacements')
  progress=mover.progress_at
  busy=true
  assert(advance()=='moving' and not active and point_begins==1)
  assert(not mover.path and not trip:dodge_heading(player) and mover.progress_at==progress)
  busy=false
  assert(advance()=='moving' and active and mover.route_plan.area==3)
  trip:replan()
  assert(not active and trip:tick()=='moving' and point_begins==2)
  assert(advance()=='moving' and active and point_begins==3)
  local hop, before_steps=trip.hop, steps
  player.area=6 -- a temporary corner outside the original hop area
  assert(advance()=='moving' and not active and trip.hop==hop and hop.cross_since)
  assert(advance()=='moving' and active and mover.route_plan.area==6 and trip.hop==hop)
  assert(advance()=='moving' and steps==before_steps+2 and mover.progress_at==progress and sends==1)
  assert(hop.attempts==0 and hop.used_at==0,'pending routes do not consume warp requests or movement retries')
  status='found'
  assert(advance()=='moving' and not active and mover.path==route and mover.through and sends==1)
  player.area=3
  assert(advance()=='moving' and not hop.cross_since and sends==2)

  -- While native motion approaches a nearby warp, the point job releases its
  -- slot. It leaves no old route dispatch if the player backs out again.
  local near_moves, uses, ready = 0, 0, false
  warp={id=12,x=warp_x+1,y=warp_y}
  act.ready=function() return ready end
  act.move=function(x,y)
    assert(not active and x==math.floor(warp.x) and y==math.floor(warp.y))
    near_moves=near_moves+1
    return true
  end
  act.interact=function(object)
    assert(not active)
    if object==warp then uses=uses+1
    else assert(object==door); interactions=interactions+1 end
    return true
  end
  trip:replan()
  status='running'
  assert(advance()=='moving' and active)
  player.x, player.y=warp_x-5,warp_y
  assert(advance()=='moving' and not active and mover.route_plan and near_moves==0)
  ready=true
  assert(advance()=='moving' and near_moves==1)
  player.x=warp_x-9
  assert(advance()=='moving' and active and near_moves==1)
  player.x=warp_x-2
  frame=frame+31
  assert(advance()=='moving' and not active and uses==1)

  -- A door receipt on the approach keeps being polled once within warp range.
  trip:to(5)
  player.x=warp_x-9
  assert(advance()=='moving' and advance()=='moving' and active)
  door={door=true,id=13,mode=0,x=player.x+1,y=player.y}
  status='limit'
  assert(advance()=='moving' and not active and mover.door.id==door.id)
  assert(advance()=='moving' and interactions==2 and mover.object_action)
  player.x=warp_x-2
  assert(advance()=='moving' and mover.object_action and uses==1)
  door.mode=1
  assert(advance()=='moving' and not mover.object_action and uses==1)
  assert(advance()=='moving' and uses==2 and not active)

  player.x=warp_x-9
  status='running'
  assert(advance()=='moving' and active)
  player.area=5
  assert(advance()=='arrived' and not active and not mover.route_plan and point_sync==1)

  player.area, door = 3, nil
  trip:to(5)
  assert(advance()=='moving' and advance()=='moving' and active)
  status='exhausted'
  assert(advance()=='failed' and not active and mover.reason=='exhausted' and point_sync==1)
  assert(wall_reads==0,'legacy movers never consult the optional clock')

  -- A budgeted border job defers capture and keeps its completed handle until publication.
  local function budgeted(at, deadline)
    wall,mover.route_deadline=at,deadline
    return advance()
  end
  act.move=function(x,y) assert(x==10 and y==0 and not active); sends=sends+1; return true end
  player.area,player.x,player.y,status=2,0.5,0.5,'running'
  trip:to(3)
  local b,s,r,k,sent,checked=begins,steps,results,closes,sends,scans
  assert(budgeted(100,100)=='moving' and budgeted(101,101)=='moving' and begins==b and not active)
  avoid_cost=2
  assert(budgeted(102,104)=='moving' and begins==b and not active,'capture rechecks after its avoid options')
  avoid_cost=0
  assert(budgeted(105,112)=='moving' and begins==b+1 and active)
  local held, progress_at=active,mover.progress_at
  frame=frame+100 -- game-time stall clocks must not turn a pending route into a retry
  assert(budgeted(114,113)=='moving' and steps==s and active==held and mover.progress_at==progress_at)
  assert(closes==k and sends==sent and scans==checked and trip.hop.attempts==0 and not mover.reason)
  assert(budgeted(116,nil)=='moving' and steps==s+1 and active==held,'disabling the trial restores the old call on the same job')
  s=steps
  step_ms=3.5
  assert(budgeted(118,121.5)=='moving' and steps==s+1 and trip:tick()=='moving' and steps==s+1)
  step_ms,step_cost,status=1,1,'found'
  assert(budgeted(124,125)=='moving' and steps==s+2 and active==held and results==r and not mover.path)
  assert(budgeted(127,127)=='moving' and steps==s+2 and active==held and results==r and sends==sent)
  assert(budgeted(128,136)=='moving' and steps==s+2 and results==r+1 and closes==k+1 and not active)
  assert(mover.path==route and mover.path.cost==7 and mover.progress_at==charon.now() and sends==sent)
  assert(budgeted(137,145)=='moving' and sends==sent+1)

  -- A held point result revalidates a displaced anchor. The same lifecycle can resume and fail normally.
  player.area,status,step_ms,step_cost=3,'running',16,31
  trip:to(5)
  b,s,r,k,sent=point_begins,steps,results,closes,sends
  assert(budgeted(146,154)=='moving' and budgeted(147,155)=='moving' and point_begins==b+1 and active)
  status='found'
  assert(budgeted(156,186)=='moving' and steps==s+1 and results==r and active)
  player.x=1.5
  assert(budgeted(188,196)=='moving' and steps==s+1 and results==r+1 and closes==k+1 and not active)
  assert(not mover.path and mover.route_plan and not mover.route_plan.found and trip.hop.attempts==0 and sends==sent)
  assert(budgeted(197,205)=='moving' and point_begins==b+2 and active)
  status,step_ms,step_cost='exhausted',1,1
  held,checked=active,scans
  assert(budgeted(206,207)=='moving' and active==held and scans==checked and sends==sent and not mover.reason)
  step_ms,step_cost=8,0
  assert(budgeted(208,216)=='failed' and not active and mover.reason=='exhausted' and sends==sent)
  charon.now,charon.frame,charon.wall=saved_now,saved_frame,saved_wall
end

do -- Samples measure completed trips without taking control from a combat pause.
  local saved_print,saved_now,saved_frame,saved_store=print,charon.now,charon.frame,store
  local rows,interrupted,journeys,bank,receipt_order
  store={get=function(key) return bank[key] end,set=function(key,value)
    bank[key]=value
    if key=='travel.leg_totals.v1' then receipt_order[#receipt_order+1]='bank' end
  end}
  print=function(line)
    if line:find('travel: hop_observed ',1,true)==1 then
      rows[#rows+1]=line; receipt_order[#receipt_order+1]='observed'
    elseif line:find('travel: hop_interrupted ',1,true)==1 then
      interrupted[#interrupted+1]=line; receipt_order[#receipt_order+1]='interrupted'
    elseif line:find('travel: hop_journey ',1,true)==1 then
      journeys[#journeys+1]=line; receipt_order[#receipt_order+1]='journey'
    end
  end
  local function begin(kind,owner,configured)
    rows,interrupted,journeys,bank,receipt_order={},{},{},{},{}
    local player={id=7,area=2,x=100.125,y=64.5,experience=1000,alive=true,stamina=20,max_stamina=20}
    local scene={ms=10000,frame=301,game_id=4,reads=0,uses=0,moves=0,player_reads=0,configured=configured}
    local warp={id=55,x=100,y=65}
    charon.now=function() return scene.ms end
    charon.frame=function() return scene.frame-200 end
    game={me=function() return player end,level_name=tostring,
      units=function() return scene.no_warp and {} or {warp} end,motion=function()
        scene.reads=scene.reads+1
        return {game_id=scene.game_id,frame=scene.frame,player_id=player.id,area=player.area}
      end}
    if configured~=nil then
      player.level=8
      game.players=function()
        scene.player_reads=scene.player_reads+1
        if scene.players_error then error('configuration unavailable') end
        return {configured=scene.configured}
      end
    end
    map={exits=function(area)
      if area==2 then return {{level=3,kind=kind,x=warp.x,y=warp.y}} end
      if area==3 then return {{level=4,kind='border'}} end
      return {}
    end,invalidate=function() end}
    act={ready=function() return true end,move=function() scene.moves=scene.moves+1 end,
      interact=function(target)
        assert(target==warp)
        scene.uses=scene.uses+1
        if scene.refused then return false end
      end}
    local trip=travel.new{observe_legs=true}
    trip.mover={status='idle',to_level=function(m) m.status='moving' end,to=function(m) m.status='moving' end,
      stop=function(m) m.status='idle' end,tick=function(m) return scene.failure and 'failed' or m.status end}
    trip:to(3,owner)
    assert(trip:tick()=='moving' and scene.reads==1 and #rows==0)
    return trip,player,scene
  end
  local function travel_pose(player,scene,area,x,ms)
    player.area,player.x,scene.ms,scene.frame=area,x,ms,scene.frame+1
  end
  local trip,player,scene=begin('border',nil,4)
  for i=1,10 do
    travel_pose(player,scene,2,100+i/4,10000+200*i)
    player.experience=player.experience+13
    player.level,scene.configured=9,2
    trip:observe_leg(player) -- combat, not trip ticks
  end
  trip:release_plan() -- temporary planner eviction is part of the same observation
  assert(scene.reads==1 and scene.player_reads==1 and #rows==0 and #interrupted==0)
  travel_pose(player,scene,3,103.5,12040)
  trip:observe_leg(player) -- Act I sees the destination before travel acts
  assert(#rows==1 and scene.reads==2 and scene.player_reads==2)
  assert(rows[1]=='travel: hop_observed game_id=4 player_id=7 from=2 to=3 kind=border'
    ..' start_frame=301 end_frame=312 start_ms=10000.000000 end_ms=12040.000000 elapsed_ms=2040.000000'
    ..' start_x=100.12500000 start_y=64.50000000 end_x=103.50000000 end_y=64.50000000'
    ..' start_xp=1000 end_xp=1130 warp_id=none'
    ..' trip_target=3 start_level=8 start_configured_players=4 end_level=9 end_configured_players=2')
  assert(trip:tick()=='arrived' and #rows==1 and #interrupted==0 and scene.reads==2,'arrival is recorded once')
  local times,count=travel.leg_time_snapshot()
  assert(count==1 and times(2,3,'border')==2.04 and table.concat(receipt_order,',')=='bank,observed',
    'the printed row is delivered to the bank once before the diagnostic')

  trip,player,scene=begin('border',nil,false)
  player.level,scene.players_error=nil,true
  travel_pose(player,scene,3,101,10320)
  trip:observe_leg(player)
  times,count=travel.leg_time_snapshot()
  assert(#rows==1 and count==1 and times(2,3,'border')==0.32 and scene.player_reads==2)
  assert(rows[1]:find('start_configured_players=unavailable end_level=unavailable end_configured_players=unavailable',1,true))

  do -- The 23.48 s walk, 0.28 s gear handoff and 0.48 s resumed walk are one bank sample.
    local owner={area=3}
    trip,player,scene=begin('border',owner,4)
    player.level,scene.configured=9,3
    travel_pose(player,scene,2,101,33480); trip:observe_leg(player)
    trip:release_plan(true,owner)
    assert(#interrupted==1 and interrupted[1]:find('elapsed_ms=23480.000000 status=abandoned reason=handoff'
      ..' trip_target=3 start_level=8 start_configured_players=4 last_level=9',1,true))
    assert(scene.reads==2 and not travel.leg_time_snapshot())
    travel_pose(player,scene,2,101.5,33600); trip:observe_leg(player)
    assert(scene.reads==2 and scene.player_reads==1,'the paused observer uses only the provided snapshot')
    travel_pose(player,scene,2,102,33760); trip:to(3,owner); trip:tick()
    player.level,scene.configured=10,2
    travel_pose(player,scene,3,103,34240); trip:observe_leg(player)
    assert(trip:tick()=='arrived' and #rows==1 and #journeys==1 and scene.reads==4 and scene.player_reads==3)
    assert(rows[1]:find('elapsed_ms=480.000000',1,true)
      and rows[1]:find('trip_target=3 start_level=9 start_configured_players=3 end_level=10 end_configured_players=2',1,true))
    assert(journeys[1]:find('start_frame=301 resumed_frame=304 end_frame=305',1,true)
      and journeys[1]:find('elapsed_ms=24240.000000 gear_pauses=1 banked=true'
        ..' trip_target=3 start_level=8 start_configured_players=4 end_level=10 end_configured_players=2',1,true))
    times,count=travel.leg_time_snapshot()
    assert(count==1 and times(2,3,'border')==24.24 and scene.moves==0 and scene.uses==0
      and table.concat(receipt_order,',')=='interrupted,bank,journey,observed')

    trip,player,scene=begin('border',owner)
    for i=1,2 do
      travel_pose(player,scene,2,100+i,10000+400*i); trip:observe_leg(player)
      trip:release_plan(true,owner)
      travel_pose(player,scene,2,100+i+0.5,10120+400*i); trip:to(3,owner); trip:tick()
    end
    travel_pose(player,scene,3,103,11000); trip:observe_leg(player)
    times,count=travel.leg_time_snapshot()
    assert(#interrupted==2 and #rows==1 and #journeys==1 and count==1 and times(2,3,'border')==1
      and journeys[1]:find('elapsed_ms=1000.000000 gear_pauses=2 banked=true ',1,true))

    for _,case in ipairs{'same area new owner','different target','different edge','different kind','intermediate area',
      'different actor','different game','missing pause identity','missing resume identity','other handoff','teardown',
      'new active objective','failure'} do
      trip,player,scene=begin('border',owner)
      local motion=game.motion
      travel_pose(player,scene,2,101,10400); trip:observe_leg(player)
      if case=='missing pause identity' then game.motion=function() end end
      trip:release_plan(true,owner)
      game.motion=motion
      if case=='different edge' then
        map.exits=function(area)
          if area==2 then return {{level=5,kind='border'}} end
          if area==5 then return {{level=3,kind='border'}} end
          return {}
        end
      elseif case=='different kind' then
        map.exits=function() return {{level=3,kind='warp',x=101,y=65}} end
      elseif case=='intermediate area' then
        travel_pose(player,scene,1,201,10440); trip:observe_leg(player)
      elseif case=='different actor' then
        player.id=8; trip:observe_leg(player); player.id=7
      elseif case=='different game' then scene.game_id=5
      elseif case=='other handoff' then trip:release_plan(true)
      elseif case=='teardown' then trip:release_plan('game_teardown') end
      travel_pose(player,scene,2,101,10520)
      trip:to(case=='different target' and 4 or 3,case=='same area new owner' and {area=3} or owner)
      if case=='missing resume identity' then
        game.motion=function() end
        trip:tick()
        game.motion=motion
        trip:to(3,owner)
      end
      trip:tick()
      if case=='new active objective' then trip:discard_leg_resume() end
      if case=='failure' then
        scene.failure=true
        for i=1,4 do travel_pose(player,scene,2,101,10520+40*i); trip:tick() end
        assert(trip.status=='failed' and #journeys==0 and not travel.leg_time_snapshot())
        scene.failure=false
        travel_pose(player,scene,2,101,10760); trip:to(3,owner); trip:tick()
      end
      if case=='different kind' then trip:tick() end -- the fresh warp attempt still needs its own send
      travel_pose(player,scene,case=='different edge' and 5 or 3,case=='different kind' and 600 or 102,11000)
      trip:observe_leg(player)
      times,count=travel.leg_time_snapshot()
      assert(#rows==1 and #journeys==0 and count==1,case)
      assert(times(2,player.area,case=='different kind' and 'warp' or 'border')==(case=='failure' and 0.24 or 0.48),case)
    end

    for _,sent in ipairs{false,true} do
      trip,player,scene=begin('warp',owner)
      if sent then trip:tick() end
      travel_pose(player,scene,2,108,10400); trip:observe_leg(player) -- outside the old send's proof range
      trip:release_plan(true,owner)
      travel_pose(player,scene,2,100,10520); trip:to(3,owner); trip:tick()
      trip:tick() -- the resumed warp requires its own send in both cases
      travel_pose(player,scene,3,600,11000); trip:observe_leg(player)
      times,count=travel.leg_time_snapshot()
      assert(scene.uses==(sent and 2 or 1) and #rows==1 and count==1)
      assert(#journeys==(sent and 0 or 1) and times(2,3,'warp')==(sent and 0.48 or 1))
    end
  end

  trip,player,scene=begin('border')
  trip:to(4)
  assert(trip:tick()=='moving')
  travel_pose(player,scene,3,101,10320)
  assert(trip:tick()=='moving' and #rows==1 and trip.hop.from==3)
  travel_pose(player,scene,4,102,10800)
  assert(trip:tick()=='arrived' and #rows==2 and rows[2]:find('from=3 to=4',1,true))
  assert(#interrupted==1 and interrupted[1]:find('status=abandoned reason=target_replaced trip_target=3',1,true))
  assert(rows[1]:find('from=2 to=3',1,true) and rows[1]:find('trip_target=4 start_level=unavailable'
    ..' start_configured_players=unavailable end_level=unavailable end_configured_players=unavailable',1,true))
  times,count=travel.leg_time_snapshot()
  assert(count==2 and times(2,3,'border')==0.32 and times(3,4,'border')==0.48
    and table.concat(receipt_order,',')=='interrupted,bank,observed,bank,observed')

  for _,case in ipairs{'direct detour','return detour','expired detour'} do
    trip,player,scene=begin('border')
    local hop=trip.hop
    travel_pose(player,scene,6,101,10040)
    assert(trip:tick()=='moving' and trip.hop==hop,'the real bounded border detour must retain its hop')
    local t=10120
    if case=='return detour' then
      travel_pose(player,scene,2,101.5,10080)
      assert(trip:tick()=='moving')
    elseif case=='expired detour' then t=15040 end
    travel_pose(player,scene,3,102,t)
    assert(trip:tick()=='arrived' and #rows==(case=='expired detour' and 0 or 1),case)
    assert(#interrupted==(case=='expired detour' and 1 or 0))
  end
  for _,case in ipairs{'replaced','stopped','handoff','failed','different game','different actor',
    'frame did not advance','jump to target','jump to other area'} do
    trip,player,scene=begin('border')
    if case=='replaced' then trip:to(4)
    elseif case=='stopped' then trip:stop()
    elseif case=='handoff' then trip:release_plan(true)
    elseif case=='failed' then
      scene.failure=true
      for i=1,4 do
        travel_pose(player,scene,2,100,10000+i*40)
        trip:tick()
        assert(#interrupted==(i==4 and 1 or 0),'a blocked retry retains its leg until exhaustion')
      end
      assert(trip.status=='failed')
    elseif case=='different game' then scene.game_id=5
    elseif case=='different actor' then
      player.id=8
      trip:observe_leg(player)
      player.id=7
    elseif case=='frame did not advance' then scene.frame=scene.frame-1
    elseif case=='jump to other area' then
      travel_pose(player,scene,6,200,10040)
      trip:observe_leg(player)
    end
    travel_pose(player,scene,3,case=='jump to target' and 200 or 101,10120)
    trip:observe_leg(player)
    assert(#rows==0,case)
    local outcomes={
      replaced='abandoned reason=target_replaced',stopped='abandoned reason=stopped',
      handoff='abandoned reason=handoff',failed='failed reason=border_retries_exhausted',
      ['different game']='attribution_lost reason=game_changed',['different actor']='attribution_lost reason=player_changed',
      ['frame did not advance']='attribution_lost reason=arrival_clock_unavailable',
      ['jump to target']='attribution_lost reason=incompatible_transition',
      ['jump to other area']='attribution_lost reason=incompatible_transition',
    }
    assert(#interrupted==1 and interrupted[1]:find('status='..outcomes[case],1,true),case)
    trip:stop()
    assert(#interrupted==1 and not travel.leg_time_snapshot() and scene.moves==0 and scene.uses==0,case)
  end

  for _,case in ipairs{'use','approach only','refused','lost warp','handoff after use','no jump'} do
    trip,player,scene=begin('warp',nil,4)
    if case=='approach only' then travel_pose(player,scene,2,105,10040) end
    scene.refused=case=='refused'
    assert(trip:tick()=='moving')
    if case=='approach only' then assert(scene.moves==1 and scene.uses==0)
    else assert(scene.uses==1) end
    if case=='lost warp' then
      travel_pose(player,scene,2,108,10080)
      trip:observe_leg(player)
      travel_pose(player,scene,2,100.125,10120)
      trip:observe_leg(player)
    elseif case=='handoff after use' then trip:release_plan(true) end
    travel_pose(player,scene,3,case=='no jump' and 101 or 600.5,10320)
    assert(trip:tick()=='arrived' and #rows==(case=='use' and 1 or 0),case)
    assert(#interrupted==(case=='use' and 0 or 1),case)
    assert(scene.player_reads==(case=='use' and 2 or 1),case)
    if case=='use' then assert(rows[1]:find('kind=warp',1,true) and rows[1]:find('warp_id=55 ',1,true)) end
  end

  for _,case in ipairs{'hop replaced','detour mover failed','warp approach failed','missing warp','warp attempts exhausted'} do
    local border=case=='hop replaced' or case=='detour mover failed'
    trip,player,scene=begin(border and 'border' or 'warp')
    if border then
      trip.mover.status=case=='hop replaced' and 'idle' or 'moving'
      scene.failure=case=='detour mover failed'
      travel_pose(player,scene,6,101,10040)
    elseif case=='warp approach failed' then
      scene.failure=true
      travel_pose(player,scene,2,125,10040)
    elseif case=='missing warp' then
      scene.no_warp=true
    else
      for i=1,6 do
        travel_pose(player,scene,2,100,10000+i*1240)
        assert(trip:tick()=='moving' and #interrupted==0)
      end
      travel_pose(player,scene,2,100,10000+7*1240)
    end
    assert(trip:tick()=='failed')
    local outcomes={['hop replaced']='attribution_lost reason=hop_replaced',
      ['detour mover failed']='failed reason=detour_mover_failed',['warp approach failed']='failed reason=warp_approach_failed',
      ['missing warp']='failed reason=warp_not_loaded',['warp attempts exhausted']='failed reason=warp_attempts_exhausted'}
    assert(#interrupted==1 and interrupted[1]:find('status='..outcomes[case],1,true),case)
    trip:release_plan(true); trip:stop()
    assert(#interrupted==1 and #rows==0 and not travel.leg_time_snapshot())
    assert(scene.moves==0 and scene.uses==(case=='warp attempts exhausted' and 6 or 0))
  end

  for _,boundary in ipairs{'handoff','late handoff','game_teardown'} do
    trip,player,scene=begin('border',nil,4)
    travel_pose(player,scene,2,101,10240)
    player.experience,player.level=1040,9
    trip:observe_leg(player,102,10240)
    assert(scene.reads==1 and #interrupted==0)
    player.level=10 -- A later change without an observation cannot supply a level.
    if boundary=='game_teardown' then
      game.motion=function() error('teardown cannot read motion') end
      charon.frame=function() error('teardown cannot read the current frame') end
      charon.now=function() error('teardown cannot read the current clock') end
      player.x,player.experience=400,2000 -- later changes did not get observed
      trip:release_plan('game_teardown')
    elseif boundary=='late handoff' then
      travel_pose(player,scene,2,110,10320)
      trip:release_plan(true)
    else
      trip:release_plan(true)
    end
    trip:release_plan('game_teardown')
    assert(#interrupted==1 and #rows==0 and not travel.leg_time_snapshot())
    local row=interrupted[1]
    assert(row:find('last_tick=102 last_ms=10240.000000 last_area=2 last_x=101.00000000 last_y=64.50000000 last_xp=1040',1,true))
    assert(scene.player_reads==1 and row:find('trip_target=3 start_level=8 start_configured_players=4',1,true))
    if boundary=='game_teardown' then
      assert(scene.reads==1 and row:find('last_game_id=unavailable last_player_id=7 last_frame=unavailable',1,true)
        and row:find('elapsed_ms=unavailable status=attribution_lost reason=game_teardown ',1,true)
        and row:match('last_level=unavailable$'))
    elseif boundary=='late handoff' then
      assert(scene.reads==1 and row:find('last_frame=unavailable',1,true)
        and row:find('elapsed_ms=unavailable status=abandoned reason=handoff ',1,true)
        and row:match('last_level=unavailable$'))
    else
      assert(scene.reads==2 and row:find('last_game_id=4 last_player_id=7 last_frame=302',1,true)
        and row:find('elapsed_ms=240.000000 status=abandoned reason=handoff ',1,true)
        and row:match('last_level=9$'))
    end
  end
  print,charon.now,charon.frame,store=saved_print,saved_now,saved_frame,saved_store
end
game, map, act = old_game, old_map, old_act
