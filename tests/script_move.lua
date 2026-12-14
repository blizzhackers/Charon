-- Native movement refusal is a local path failure, not an issued command.
local move = require('lib.move')
local saved_charon = charon
local function scenario()
  local s = {now=10000, frame=1, ready=true, accepted=false, calls={}, steps={}, invalidations={}}
  local me = {x=0,y=0,area=1,mode=1,stamina=20,max_stamina=20}
  charon = {now=function() return s.now end, frame=function() return s.frame end}
  game = {me=function() return me end, units=function() return {} end}
  map = {invalidate=function(scope) s.invalidations[#s.invalidations+1]=scope or 'full' end, path=function(x,y,options)
    s.steps[#s.steps+1]=options.step
    local path={}
    for at=me.x+options.step,x,options.step do path[#path+1]={x=at,y=y} end
    if #path==0 or path[#path].x~=x then path[#path+1]={x=x,y=y} end
    return path
  end}
  map.path_to_level=function(_,options) return map.path(30,0,options) end
  act = {ready=function() return s.ready end, move=function(x,y)
    s.calls[#s.calls+1]={x=x,y=y,at=s.now}
    return s.accepted
  end}
  function s:tick(mover, ms, frames)
    self.now, self.frame = self.now+(ms or 40), self.frame+(frames or 1)
    return mover:tick()
  end
  return s,me,move.new({step=15})
end

do
  local s,me,mover=scenario()
  s.accepted,me.id=true,8
  charon.game_id=function() return 1 end
  local saved_goal,queries=15,0
  game.motion=function()
    queries=queries+1
    return {frame=s.frame,player_id=me.id,active=true,mode=me.mode,
      goal_x=saved_goal,goal_y=0,pending_action=0}
  end
  mover:to(30,0)
  mover:tick()
  assert(#s.calls==1 and queries==0,'the first coordinate request does not need a motion lookup')
  me.x,me.mode=4,3
  s:tick(mover,1040)
  assert(#s.calls==1 and queries==1 and mover.progress_at==11040,
    'retain active matching motion and count only observed position as progress')
  saved_goal=13
  s:tick(mover,40)
  assert(#s.calls==2 and queries==2,'a mismatching native goal leaves the retry due')
  saved_goal=15
  s:tick(mover,1080)
  assert(#s.calls==2 and mover.progress_at==11040,'an active path alone does not renew stall time')
  s:tick(mover,440)
  assert(mover.replans==1,'a matching path cannot prevent stall recovery')
end

do -- every request carries its owner's label for the record (lib/intent), and a resend says so
  local s,me,mover=scenario()
  local intent=require('lib.intent')
  local labels={}
  s.accepted=true
  act.move=function(x,y)
    labels[#labels+1]=tostring(intent.purpose)..'/'..tostring(intent.step)
    intent.purpose,intent.step=nil,nil -- as the harness takes them
    s.calls[#s.calls+1]={x=x,y=y,at=s.now}
    return true
  end
  mover.purpose='coverage:patch'
  mover:to(30,0)
  mover:tick()
  s:tick(mover,1040)
  assert(labels[1]=='coverage:patch/nil' and labels[2]=='coverage:patch/resend','first request, then a resend of the same leg')
  local plain=move.new({step=15})
  plain:to(30,0); plain:tick()
  assert(labels[3]=='nil/nil','an unlabelled mover leaves its requests unlabelled')
end

do -- and so is one the game accepts and does not walk
  local s,me,mover=scenario()
  local plans=0
  s.accepted=true
  map.path=function() plans=plans+1; return {{x=1,y=0},{x=15,y=0},{x=30,y=0}} end
  mover:to(30,0)
  mover:tick()
  assert(#s.calls==1 and s.calls[1].x==1 and mover.index==1,'the step beside her is asked for')
  local kept_print=print; print=function() end
  for _=1,20 do s:tick(mover,100) end
  print=kept_print
  assert(mover.index>=2 and plans==1 and mover.replans==0 and s.calls[#s.calls].x==15,
    'not walked, it is passed over for the next waypoint without a new route')
end
do -- a refused waypoint beside her is passed over for the next, with no new route
  local s,me,mover=scenario()
  local plans=0
  map.path=function() plans=plans+1; return {{x=1,y=0},{x=15,y=0},{x=30,y=0}} end
  mover:to(30,0)
  mover:tick()
  assert(#s.calls==1 and s.calls[1].x==1 and mover.index==2 and mover.replans==0 and plans==1,
    'a refused step of under a subtile and a half goes on to the next waypoint')
  s:tick(mover,300)
  assert(#s.calls==2 and s.calls[2].x==15 and mover.replans==1,'and that one, refused, is planned around as any other')
end
do
  local s,me,mover=scenario()
  mover:to(30,0)
  mover:tick()
  assert(#s.calls==1 and mover.issued==nil and mover.replans==1 and s.steps[2]==7,
    'a refused waypoint must replan immediately with a shorter step without issuing movement')
  assert(s.invalidations[1]=='collision' and #s.invalidations==1,'movement refusal refreshes only collision')
  assert(mover.progress_at==10000,'refusal must not renew the progress deadline')
  s:tick(mover,100,3)
  assert(#s.calls==1 and mover.replans==1,'resuming without displacement must preserve the refusal throttle and budget')
  s.accepted=true
  s:tick(mover,200)
  assert(#s.calls==2 and mover.issued==1 and mover.issued_at==10300,'a transient refusal must recover when its retry becomes due')
  me.x=7
  s:tick(mover,40)
  assert(mover.index==2 and mover.progress_at==10340,'observed movement must advance the route normally')
  mover:to(50,0)
  assert(s.steps[#s.steps]==15 and mover.step==15 and mover.replans==0 and not mover.retry_at,
    'future routes must restore the configured step and a fresh finite budget')
end

do
  -- What breaks and stands on the next leg is broken on the way, before the step is tried.
  local s,me,mover=scenario()
  local broken={}
  local barrel={id=7,name='Barrel',x=2,y=0,mode=0,operate=29}
  game.units=function(kind) return kind=='object' and {barrel,{id=8,name='Barrel',x=-2,y=0,mode=0,operate=29},
    {id=9,name='Shrine',x=1,y=0,mode=0,operate=2},{id=10,name='Barrel',x=3,y=6,mode=0,operate=29}} or {} end
  act.interact=function(object) broken[#broken+1]=object.id; barrel.mode=2 end
  mover:to(30,0)
  mover:tick()
  assert(#broken==1 and broken[1]==7 and #s.calls==0 and mover.replans==0 and mover.status=='moving',
    'the barrel on the way is struck before a step is tried: not the one behind, the one off to the side, or the shrine')
  s:tick(mover,300)
  assert(#s.calls==0,'the step waits for the blow to land')
  s.accepted=true
  s:tick(mover,400)
  assert(#s.calls==1 and mover.issued==1,'with the barrel gone the step is taken')
  for i=1,40 do
    barrel.mode=0
    s:tick(mover,700)
  end
  assert(#broken==1,'the same attempted object is never asked again after a replan')
  s,me,mover=scenario()
  local objects={}
  for id=1,13 do objects[id]={id=id,name='Barrel',x=2,y=0,mode=0,operate=29} end
  game.units=function() return objects end
  broken={}
  act.interact=function(object) broken[#broken+1]=object.id; object.mode=2 end
  mover:to(30,0)
  for _=1,30 do s:tick(mover,40) end
  assert(#broken==12,'a route asks at most twelve distinct blockers')
  -- The Jail's plain barrel (operate 5) breaks like the rest; the one that explodes (7) is left alone.
  s,me,mover=scenario()
  broken={}
  local plain={id=11,name='Barrel',x=2,y=0,mode=0,operate=5}
  game.units=function(kind) return kind=='object' and {{id=12,name='Barrel',x=1,y=0,mode=0,operate=7},plain} or {} end
  act.interact=function(object) broken[#broken+1]=object.id; plain.mode=2 end
  mover:to(30,0)
  mover:tick()
  assert(#broken==1 and broken[1]==11,'a plain barrel on the way is struck, an exploding one is not')
end

do
  local s,me,mover=scenario()
  mover:to(30,0)
  mover:tick()
  s.ready=false
  s:tick(mover,100,4)
  assert(#s.calls==1 and mover.replans==1,'animation readiness must prevent refusal retries')
  s.ready=true
  for i=1,40 do
    if s:tick(mover,40,3)=='failed' then break end
  end
  assert(mover.status=='failed' and mover.reason=='movement refused' and #s.calls==5,
    'repeated refusal, including resumed ticks without displacement, must exhaust the finite budget')
  assert(s.now<=11340 and mover.progress_at==10000,'refusals must fail promptly without manufacturing progress')
  assert(s.steps[1]==15 and s.steps[2]==7 and s.steps[3]==3 and s.steps[4]==3 and s.steps[5]==3,
    'refused routes must halve their local step down to three while retaining the original setting')
  for i=2,#s.calls do
    assert(s.calls[i].at-s.calls[i-1].at>=300,'refused movement must be throttled')
  end
end

do
  local s,me,mover=scenario()
  s.accepted=true
  mover:to(30,0)
  mover:tick()
  s.ready=false
  s:tick(mover,1600,40)
  assert(mover.replans==0 and mover.progress_at==10000,'not-ready interruptions without displacement must not renew progress or consume retries')
  s.ready=true
  s:tick(mover,40,3)
  assert(mover.replans==1,'resuming without movement must retain the expired no-progress deadline')
  assert(s.invalidations[1]=='collision' and #s.invalidations==1,'a stuck mover refreshes only collision')
end

do
  local s,me,mover=scenario()
  s.ready,s.accepted,mover.async_routes=false,true,true
  map.begin_path=function(x,y,options)
    local path=map.path(x,y,options)
    return {step=function() return 'found' end,result=function() return path end,close=function() end}
  end
  mover:to(30,0)
  mover:tick()
  s:tick(mover)
  local path=mover.path
  assert(path and #s.calls==0,'route publication has no coordinate dispatch')
  me.x=-1
  s:tick(mover,2400,60)
  assert(mover.path==path and #s.calls==0 and mover.replans==0,
    'combat can keep a published leg waiting past the stall interval')
  s.ready=true
  s:tick(mover,40,3)
  local admitted=s.now
  assert(#s.calls==1 and s.calls[1].x==15 and mover.replans==0 and mover.progress_at==admitted and mover.best==16,
    'the first ready dispatch arms the progress clock from the actual pose')
  s:tick(mover,1200,30)
  assert(#s.calls==2 and mover.progress_at==admitted,'resending the same leg after combat keeps its deadline')
  s:tick(mover,300)
  assert(mover.replans==0)
  s:tick(mover,40)
  assert(mover.replans==1 and s.invalidations[1]=='collision','a sent leg that never advances still replans')
end

do
  local function resumed_attempt(goal, fresh)
    local s, me = scenario()
    local mover = move.new({active_attempt_watch = true})
    s.accepted, me.id = true, 8
    charon.game_id = function() return 2 end
    charon.client_frame = function() return s.frame + 100 end
    game.motion = function()
      return { frame = charon.client_frame() - (fresh and 0 or 1), game_id = 2, player_id = me.id,
        area = me.area, active = true, mode = me.mode, goal_x = goal, goal_y = 0,
        pending_action = 0, target_token_present = false }
    end
    mover:to(30, 0)
    mover:tick()
    mover.replans = 4
    me.x, me.mode = -0.3, 2
    s:tick(mover, 1520, 38)
    return s, mover, function() goal = 15 end
  end

  local s, hunt, restore = resumed_attempt(-5, true)
  assert(hunt.status == 'moving' and hunt.replans == 4 and #s.calls == 2 and s.calls[2].x == 15
    and hunt.progress_at == s.now and #s.invalidations == 0,
    'a fresh retreat preemption rearms the hunt watchdog only after the approach is accepted again')
  restore()
  for _ = 1, 38 do s:tick(hunt) end
  assert(hunt.status == 'failed' and hunt.replans == 5, 'restored approach motion must still exhaust its stall budget')

  for _, test in ipairs({ {goal = 15, fresh = true}, {goal = -5, fresh = false} }) do
    local probe, mover = resumed_attempt(test.goal, test.fresh)
    assert(mover.status == 'failed' and mover.replans == 5 and #probe.calls == 1,
      'matching motion and stale motion cannot excuse an expired attempt')
  end
end

do
  local s,me,mover=scenario()
  mover:to_level(2); mover:tick()
  assert(s.steps[2]==7 and mover.replans==1,'level routes must also shorten refused native waypoints')
  me.area=2
  assert(s:tick(mover)=='arrived','a real area change must still complete a level route')
  mover:to_level(3)
  assert(s.steps[#s.steps]==15 and mover.replans==0,'the next level route must restore normal waypoint spacing')
end

do
  local s,me,mover=scenario()
  s.accepted=true
  me.x,me.y=12601.5,9549.5
  map.path=function() return {{x=12601,y=9551},{x=12616,y=9551}} end
  map.line_clear=function(x,y,to_x,to_y)
    assert(x==me.x and y==me.y and to_x==12616 and to_y==9551,
      'corner smoothing must query movement clearance from the actual position to the next waypoint')
    return false
  end
  map.line_of_sight=function() return true end
  mover:to(12616,9551)
  mover:tick()
  assert(mover.index==1 and #s.calls==1 and s.calls[1].x==12601 and s.calls[1].y==9551,
    'an intermediate corner within the arrival radius must be reached before requesting its next segment')
  me.y=9551.1
  s:tick(mover)
  assert(mover.index==2 and #s.calls==2 and s.calls[2].x==12616,
    'entering the corner cell must advance the route even with a fractional player position')
  me.x,me.y=12614.5,9551.5
  assert(s:tick(mover)=='arrived','the final goal must keep its normal arrival radius')
end

for _,clear in ipairs({false,true}) do
  local s,me,mover=scenario()
  s.accepted=true
  me.x,me.y=5.1,0.5
  map.path=function() return {{x=7,y=0},{x=15,y=0}} end
  if clear then
    map.line_clear=function(x,y,to_x,to_y)
      assert(x==5.1 and y==0.5 and to_x==15 and to_y==0)
      return true
    end
  end
  mover:to(15,0); mover:tick()
  assert(mover.index==(clear and 2 or 1) and s.calls[1].x==(clear and 15 or 7),
    'a nearby spacing point may advance only when onward movement clearance is available and true')
end

do -- ground to keep off is handed to the planner, and the route says whether it could
  local kept_map,kept_game=map,game
  local asked
  local outcome=true
  game={me=function() return {x=0,y=0,area=1,mode=1} end,units=function() return {} end}
  map={invalidate=function() end,path=function(x,y,options)
    asked=options
    return {{x=x,y=y}},outcome
  end}
  map.path_to_level=function(_,options) return map.path(30,0,options) end
  local zones={{x=10,y=0,radius=12}}
  local mover=move.new({avoid=function() return zones end,avoid_cost=8})
  mover:to(30,0)
  assert(asked.avoid==zones and asked.avoid_cost==8 and mover.detour and not mover.through,'a route around what is kept off is marked as one')
  outcome=nil
  mover:to_level(2)
  assert(asked.avoid==zones and not mover.detour and mover.through,'a route that could not go around says so')
  zones={}
  mover:to(30,0)
  assert(asked.avoid==nil and not mover.detour and not mover.through,'nothing to keep off is an ordinary route')
  move.new():to(30,0)
  assert(asked.avoid==nil,'a mover without the option plans as before')
  map,game=kept_map,kept_game
end

do -- bind the requested point before considering an older route's result
  local s,me,mover=scenario()
  local plans={}
  s.accepted=true
  map.path=function(x,y)
    plans[#plans+1]={x=x,y=y,area=me.area}
    if x==99 then return nil,'target is not walkable' end
    return {{x=x,y=y}}
  end
  assert(mover:follow(30,0)=='moving' and #plans==1 and #s.calls==0)
  assert(mover:follow(60,0)=='moving' and #plans==2 and #s.calls==0,
    'a moving route to another point must be replaced before issuing its old step')
  mover:follow(60,0)
  assert(#plans==2 and s.calls[1].x==60,'the same requested point advances the route in hand')
  assert(mover:follow(99,0)=='failed' and #plans==3)
  for _=1,5 do assert(mover:follow(99,0)=='failed') end
  assert(#plans==3 and #s.calls==1,'the same failed request must retain its finite result')
  assert(mover:follow(45,0)=='moving' and #plans==4,
    'failure at an old point must not reject a different requested destination')
  mover:stop()
  assert(mover:follow(45,0)=='moving' and #plans==5,'an explicitly stopped request starts afresh')
  me.area=2
  mover:follow(45,0)
  assert(#plans==5 and s.calls[#s.calls].x==45,
    'a route may legitimately cross a neighboring area without losing its requested point')
  mover:to_level(3)
  assert(mover:follow(15,0)=='moving' and not mover.level and mover.x==15,
    'a point request must replace a level destination before advancing it')
end

-- A route owns each request through client proof, rather than repeated clicks.
local function obstruction(door)
  local s,me,mover=scenario()
  s.accepted=true
  local object={id=71,name=door and 'Door' or 'Barrel',x=3,y=0,mode=0,operate=29,door=door}
  local shown,clicks,plans=true,0,0
  game.units=function() return shown and {object} or {} end
  local path=map.path
  map.path=function(...) plans=plans+1; return path(...) end
  act.interact=function() clicks=clicks+1; return s.interact_ok end
  s.interact_ok=true
  game.motion=function() return s.motion end
  mover:to(30,0)
  return s,me,mover,object,function() return clicks,plans end,function(value) shown=value end
end
for _,door in ipairs({false,true}) do
  local s,me,mover,object,counts=obstruction(door)
  mover:tick()
  local asked=mover.object_action
  assert(counts()==1 and asked and mover.progress_at==10000)
  for _=1,5 do s:tick(mover,40) end
  assert(counts()==1 and asked.state=='pending' and mover.progress_at==10000,
    'waiting for an object reply does not repeat or count a request as progress')
  object.mode=2
  s:tick(mover,40)
  local clicks,plans=counts()
  assert(asked.state=='done' and not mover.object_action and clicks==1 and plans==2
    and mover.progress_at==s.now,'observed exact object mode change replans the route')
  assert(s.invalidations[1]=='collision' and #s.invalidations==1,'object proof retains the exit layout')

  s,me,mover,object,counts=obstruction(door)
  mover:tick(); asked=mover.object_action
  for _=1,11 do s:tick(mover,40) end
  assert(asked.state=='failed' and counts()==1 and mover.replans==1 and mover.progress_at==10000,
    'unchanged object fails after its answer window, never renewing progress')
  assert(s.invalidations[1]=='full','an unproved object transition retains the full reset')
  for _=1,80 do if s:tick(mover,100)=='failed' then break end end
  assert(mover.status=='failed' and counts()==1,'an unchanged obstruction cannot renew the route indefinitely')

  s,me,mover,object,counts=obstruction(door)
  s.interact_ok=false
  mover:tick(); asked=mover.object_action
  assert(asked.state=='failed' and asked.why:find('not sent:',1,true) and counts()==1)
  s:tick(mover,40)
  assert(not mover.object_action and mover.replans==1 and counts()==1,'a refused interaction is terminal before replanning')

  s,me,mover,object,counts=obstruction(door)
  mover:tick(); asked=mover.object_action
  s.motion={pending_action=1,queued_action=0x13,pending_type=2,pending_id=71}
  for _=1,12 do s:tick(mover,40) end
  assert(asked.state=='pending' and counts()==1,'deferred intent retains the original object request')
  object.mode=2; s:tick(mover,40)
  assert(asked.state=='done' and counts()==1)

  s,me,mover,object,counts=obstruction(door)
  mover:tick(); asked=mover.object_action
  s.motion={pending_action=1,queued_action=0x13,pending_type=2,pending_id=71}
  for _=1,30 do s:tick(mover,40) end
  assert(asked.state=='failed' and asked.why:find('execution unfinished',1,true) and counts()==1,
    'retained intent has a finite execution budget too')
end

-- A failed deferred click that never moved can leave the door in every optimistic route.
for _, case in ipairs({'container', 'sync', 'async'}) do
  local door = case ~= 'container'
  local s,me,mover,object,counts=obstruction(door)
  local seen_zones
  local hazard={x=25,y=25,radius=3}
  map.path=function(_,_,options)
    seen_zones=options.avoid
    return {{x=5,y=-3},{x=30,y=0}}, seen_zones and seen_zones[1].x==object.x
  end
  if case=='async' then
    mover.async_routes=true
    mover.avoid_cost=8
    map.begin_path=function(x,y,options)
      assert(options.avoid_cost==(options.avoid and options.avoid[1]==hazard and 8 or nil))
      local path, detour=map.path(x,y,options)
      return {step=function() return 'found' end, result=function() return path,0,0,detour end, close=function() end}
    end
  end
  local function publish()
    if case=='async' then s:tick(mover); s:tick(mover) end
  end
  mover:tick()
  s.motion={pending_action=1,queued_action=0x13,pending_type=2,pending_id=71}
  for _=1,30 do
    s:tick(mover,40)
    if not mover.object_action then break end
  end
  publish()
  assert(counts()==1)
  assert(#s.calls==0,'recovery planning precedes the next coordinate dispatch')
  if case=='async' then
    assert(seen_zones and #seen_zones==1 and seen_zones[1].x==object.x and seen_zones[1].y==object.y
      and seen_zones[1].radius==2 and mover.detour,'seek a detour around the still-closed door')
    mover.avoid=function() return {hazard} end
    mover:plan(true)
    publish()
    assert(#seen_zones==1 and seen_zones[1]==hazard and mover.through,
      'preserve the existing fallback when the route already avoids threats')
    mover.avoid=nil
    object.mode=2
    mover:plan(true)
    publish()
    assert(not seen_zones and not mover.detour,'a changed door loses its temporary exclusion')
  else
    assert(not seen_zones and not mover.detour,'containers and synchronous movers retain their route options')
  end
end

-- Polling a confirmed interaction can leave replanning to the next movement tick.
do
  local s,me,mover,door,counts = obstruction(true)
  local path, calls = map.path, 0
  map.path = function(...)
    calls = calls + 1
    return path(...)
  end
  mover:tick()
  local asked = mover.object_action
  assert(asked and asked.state == 'pending' and asked.door.id == door.id
    and asked.door.x == door.x and asked.door.y == door.y and asked.door.area == me.area,
    'synchronous door requests retain the identity used for movement ownership')
  door.mode = 1
  mover:poll_object(true)
  assert(asked.state == 'done' and counts() == 1 and calls == 0 and mover.replan_pending,
    'receipt servicing does not start route work')
  s:tick(mover)
  assert(calls == 1 and not mover.replan_pending and #s.calls == 0,
    'the next movement tick takes the deferred replan before dispatch')
end

-- Disappearance requires loaded-room collision clearance; an unloaded object is unavailable.
for _,clear in ipairs({false,true}) do
  local s,me,mover,object,counts,show=obstruction(false)
  map.walkable=function() return clear and s.cleared or false end
  map.room_state=function() return {live=clear,near=clear,level=1} end
  mover:tick(); local asked=mover.object_action
  show(false); s.cleared=true
  s:tick(mover,40)
  assert(asked.state==(clear and 'done' or 'failed') and counts()==1,
    'unobserved disappearance is never destruction proof')
end
-- A changed mode in another area or after death cannot acknowledge this request.
for _,lost in ipairs({'area','alive'}) do
  local s,me,mover,object=obstruction(false)
  mover:tick(); local asked=mover.object_action
  if lost=='area' then me.area=2 else me.alive=false end
  object.mode=2; s:tick(mover,40)
  assert(asked.state=='failed','object mode changes require the original live area context')
end

-- Door hunting without a route has the same single owned request.
do
  local s,me,mover,door,counts=obstruction(true)
  local path=map.path
  map.path=function(...) if door.mode==0 then return nil,'closed doorway' end; return path(...) end
  mover:to(30,0)
  assert(mover.door and mover.status=='moving')
  mover:tick(); local asked=mover.object_action
  for _=1,5 do s:tick(mover,40) end
  assert(counts()==1 and asked.state=='pending')
  door.mode=1; s:tick(mover,40)
  assert(asked.state=='done' and not mover.door and mover.path and counts()==1)
end
do
  local s,me,mover,object,counts,show=obstruction(false)
  map.walkable=function() return true end
  map.room_state=function() return {live=true,near=true,level=1} end
  mover:tick(); local asked=mover.object_action
  show(false); s:tick(mover,40)
  assert(asked.state=='failed','an already-clear cell cannot prove a vanished object was destroyed')
end

-- Combat interruptions retain an in-flight request until proof/failure; only
-- an explicit route replacement ends our observation as an interruption.
do
  local s,me,mover,object,counts=obstruction(false)
  mover:tick(); local asked=mover.object_action
  s.motion={pending_action=1,queued_action=0x13,pending_type=2,pending_id=71}
  me.x=8
  s:tick(mover,200,5)
  assert(mover.object_action==asked and asked.state=='pending' and counts()==1 and mover.progress_at==10000)
  object.mode=2; s:tick(mover,40)
  assert(asked.state=='done' and not mover.object_action and mover.path[1].x>me.x,
    'proved completion after combat replans from the current position')
end
for _,replace in ipairs({'stop','point','level'}) do
  local s,me,mover,object,counts=obstruction(false)
  mover:tick(); local asked=mover.object_action
  if replace=='stop' then mover:stop()
  elseif replace=='point' then mover:to(45,0)
  else mover:to_level(2) end
  assert(asked.state=='failed' and asked.why:find('interrupted:',1,true) and not mover.object_action and counts()==1,
    'explicit local cancellation is an interruption, never proof of server refusal or completion')
end

-- A parent cannot bypass an approach child's in-flight interaction when its
-- own door becomes close, old, open or unavailable.
local function nested_obstruction()
  local s,me,mover=scenario()
  s.accepted=true
  local door={id=80,name='Door',x=10,y=0,mode=0,door=true}
  local barrel={id=81,name='Barrel',x=3,y=0,mode=0,operate=29}
  local show=true
  game.units=function() return show and {door,barrel} or {barrel} end
  map.path=function(x,y)
    if x==30 and door.mode==0 and show then return nil,'door blocks main route' end
    return {{x=x,y=y}}
  end
  local asked={}
  act.interact=function(object) asked[#asked+1]=object.id; return true end
  game.motion=function() return {pending_action=1,queued_action=0x13,pending_type=2,pending_id=81} end
  mover:to(30,0); mover:tick()
  local child=mover.door_mover
  assert(child and child.object_action and asked[1]==81)
  return s,me,mover,child,child.object_action,door,barrel,asked,function() show=false end
end
for _,change in ipairs({'close','deadline','open','gone','replan'}) do
  local s,me,mover,child,pending,door,barrel,asked,hide=nested_obstruction()
  if change=='close' then me.x=6
  elseif change=='deadline' then mover.door_since=s.now-20001
  elseif change=='open' then door.mode=1
  elseif change=='gone' then hide()
  else
    local old_door=mover.door
    mover:plan(true)
    assert(mover.replan_pending and mover.door==old_door and mover.door_mover==child,
      'an ordinary external replan retains its owned descendant')
  end
  s:tick(mover,40)
  assert(pending.state=='pending' and child.object_action==pending and #asked==1,
    'parent '..change..' cannot abandon the child or issue a competing interaction')
  barrel.mode=2
  s:tick(mover,40)
  assert(pending.state=='done' and not child.object_action and #asked==1,
    'child proof is polled before any ordinary parent transition')
  s:tick(mover,40)
  assert(not mover.replan_pending,'a deferred replan runs only after the owned child is terminal')
end
for _,change in ipairs({'stop','point','level'}) do
  local s,me,mover,child,pending,door,barrel,asked=nested_obstruction()
  -- Two levels deep: interruption must reach every descendant observation.
  local middle=move.new(); middle.status='moving'; middle.door_mover=child
  mover.door_mover=middle
  if change=='stop' then mover:stop()
  elseif change=='point' then mover:to(45,0)
  else mover:to_level(2) end
  assert(pending.state=='failed' and pending.why:find('interrupted:',1,true)
    and not child.object_action and child.status=='idle' and middle.status=='idle'
    and not middle.door_mover and not mover.door_mover and #asked==1,
    'explicit '..change..' recursively terminalizes descendant observations as interruptions')
end
-- Ordinary deferred replanning also drains observations more than one level down.
do
  local s,me,mover,child,pending,door,barrel,asked=nested_obstruction()
  local middle=move.new(); middle.status='moving'; middle.door_mover=child
  mover.door_mover=middle
  mover:plan(true)
  s:tick(mover,40)
  assert(pending.state=='pending' and child.object_action==pending and #asked==1)
  barrel.mode=2; s:tick(mover,40)
  assert(pending.state=='done' and #asked==1)
  s:tick(mover,40)
  assert(not mover.replan_pending and middle.status=='idle' and not middle.door_mover,
    'ordinary replan waits for grandchild proof before retiring its approach chain')
end

-- The child budget still terminates retained intent even past the parent's deadline.
do
  local s,me,mover,child,pending,door,barrel,asked=nested_obstruction()
  mover.door_since=s.now-20001
  for _=1,30 do s:tick(mover,40) end
  assert(pending.state=='failed' and pending.why:find('execution unfinished',1,true)
    and not child.object_action and asked[1]==81,'parent timeout cannot suppress the finite child outcome')
end

do
  local containers = require('lib.containers')
  for _, outcome in ipairs({'cleared', 'left', 'refused', 'unfinished'}) do
    local s, me = scenario()
    local c = containers.new()
    local barrel = {id=81, x=3, y=0, mode=0, operate=29}
    local visible, asked = true, 0
    game.units = function() return visible and {barrel} or {} end
    game.motion = function() return {pending_action=1, queued_action=0x13, pending_type=2, pending_id=81} end
    act.interact = function() asked=asked+1; return outcome ~= 'refused' end
    map.walkable = function() return not visible end
    map.room_state = function() return {live=true, near=true, level=1} end
    c.mover:to(30,0)
    c.object, c.since, c.clicks = barrel.id, s.now-9000, 0
    c.mover:interact(barrel, 'break route blocker')
    local pending = c.mover.object_action
    local function poll()
      s.now, s.frame = s.now+40, s.frame+1
      assert(c:tick(me) == 'opening' and asked == 1)
    end
    if outcome ~= 'refused' then
      poll()
      assert(pending.state == 'pending' and c.mover.object_action == pending,
        'the old selection timeout cannot replace an owned action at click range')
    end
    if outcome == 'cleared' then visible=false
    elseif outcome == 'left' then me.area=2 -- the same ID alone cannot prove an old receipt here
    elseif outcome == 'unfinished' then
      for _=1,30 do
        if pending.state ~= 'pending' then break end
        poll()
      end
    end
    if c.mover.object_action then poll() end
    assert(not c.mover.object_action and c.clicks == 0)
    if outcome == 'cleared' then
      assert(pending.state == 'done' and s.invalidations[1] == 'collision',
        'a disappeared blocker can still clear the original receipt')
    else
      local reasons = {left='player left the area', refused='not sent', unfinished='execution unfinished'}
      assert(pending.state == 'failed' and pending.why:find(reasons[outcome],1,true),
        'the original action retains its own failure and timeout')
    end
  end

  for _, own in ipairs({true,false}) do
    local s,me,mover,child,pending,_,barrel,asked = nested_obstruction()
    local c = containers.new()
    if own then c.mover = mover end
    local path, queries = map.path, 0
    map.path = function(...) queries=queries+1; return path(...) end
    c.mover.stop = function() error('container admission must not stop a route with this receipt') end
    s.now, s.frame = s.now+40, s.frame+1
    assert(c:tick(me) == (own and 'opening' or 'deferred'))
    assert(pending.state == 'pending' and child.object_action == pending and #asked == 1
      and queries == 0 and c.object == nil,
      'a same-object handoff never reaches route stop, reachability or a second send')
    barrel.mode=2
    if own then assert(c:tick(me,false) == 'opening')
    else s:tick(mover,40) end
    assert(pending.state == 'done' and not child.object_action and #asked == 1)
    assert(c:tick(me) == 'done','a settled receipt cannot keep owning the tick')
  end

  for key, mismatch in pairs({pending_action=0, queued_action=0x12, pending_type=1, pending_id=82}) do
    local _,me,_,_,_,_,barrel,asked = nested_obstruction()
    local c = containers.new()
    assert(c:tick(me) == 'deferred' and #asked == 1)
    game.motion = function()
      local motion = {pending_action=1, queued_action=0x13, pending_type=2, pending_id=barrel.id,
        path_target={type_id=2,id=barrel.id}}
      motion[key]=mismatch
      return motion
    end
    assert(c:tick(me) == 'opening' and #asked == 2 and asked[2] == barrel.id,
      'an admitted container does not wait for a mismatched '..key..' or a cached path target')
  end
end

charon = saved_charon
