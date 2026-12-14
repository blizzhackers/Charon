-- Replay the request order at Tower g1 f8327–8329 through the real executor and farm state.
package.path = 'scripts/?.lua;' .. package.path
local arms = require 'pilot.arms'
local builds = require 'lib.builds'
local combat = require 'lib.combat'
local neural = require 'lib.neural_combat'
local intent = require 'lib.intent'
local noop = function() end

for _, variant in ipairs{'level12+retreatowner+flowcombat', 'level12+healingrace+retreatowner'} do
  local build, active = arms.resolve(builds, 'sorceress', variant)
  assert(build.retreat_owner and build.flow_combat and #active == 2)
end
assert(not arms.resolve(builds, 'sorceress', 'level12').retreat_owner)
assert(not pcall(arms.resolve, builds, 'sorceress', 'level12+bossretreat'))
assert(not pcall(arms.resolve, builds, 'sorceress', 'level12+bossdodge'))
assert(arms.resolve(builds, 'sorceress', 'level12+andyfinish+bossdodge').hold_boss_approach_escape)

local function copy(source)
  local out = {}
  for k, v in pairs(source) do out[k] = v end
  return out
end

local function scene(enabled, options)
  options = options or {}
  local s = {frame=8327,native_frame=8327+(options.native_offset or 0),time=338040,game_id=1,sent={},reflexes=0}
  local me = {id=1,area=options.boss and 37 or 21,mode=1,alive=true,level=8,stamina=74,max_stamina=116,
    x=12556.593414307,y=5086.3026580811}
  local kite = options.checked and {x=12559,y=5082} or {x=12559.394730879,y=5082.4312980759}
  local dodge = {x=12557,y=5087}
  local controller = setmetatable({}, neural)
  local c = combat.new({retreat_owner=enabled}, controller)
  s.c, s.me = c, me
  charon = {frame=function() return s.frame end, now=function() return s.time end, game_id=function() return s.game_id end}
  if options.native_offset then charon.client_frame=function() return s.native_frame end end
  game = {me=function() return me end, motion=function() return s.motion end, units=function() return {} end}
  map = {safe_spot=function() return {danger_here=0} end}

  local function send(api,x,y,walk)
    local purpose, step = intent.purpose,intent.step
    intent.purpose,intent.step=nil,nil
    local cx,cy=math.floor(x),math.floor(y)
    s.sent[#s.sent+1]={api=api,purpose=purpose,step=step,x=cx,y=cy,frame=s.frame}
    if options.refused and purpose=='retreat:kite' then return false end
    local matched = s.motion and s.motion.active and s.motion.goal_x==cx and s.motion.goal_y==cy or false
    s.motion={frame=s.native_frame,game_id=s.game_id,player_id=me.id,area=me.area,map_revision=7,mode=3,
      active=true,path_flags=0x1020,path_count=2,path_index=0,waypoint_x=cx,waypoint_y=cy,
      target_x=cx,target_y=cy,goal_x=cx,goal_y=cy,end_x=cx,end_y=cy,
      target_token_present=false,pending_action=0,queued_action=0}
    if api=='plain' then return true end
    assert((x==kite.x and y==kite.y) or (options.approach_dodge and x==dodge.x and y==dodge.y),
      'use the original dispatch and match its normalized receipt')
    local motion = copy(s.motion)
    motion.game_id,motion.area,motion.map_revision=nil,nil,nil -- nested receipt shape
    return true,{status=options.status or (matched and 'ambiguous' or 'active_exact'),same_context=true,
      matched_before=matched,game_id=s.game_id,frame=s.native_frame+(options.receipt_offset or 0),player_id=me.id,area=me.area,map_revision=7,
      x=cx,y=cy,walk=walk,motion=motion}
  end
  act = {ready=function() return true end,move=function(...) return send('plain',...) end,
    move_observed=not options.missing and function(...) return send('observed',...) end or nil}

  function s:execute(name, global, point)
    local spot={x=point.x,y=point.y,path={point},danger_here=0}
    if options.checked and point==kite then
      spot.travel_seconds,spot.risk_here,spot.risk_there=0.2,1,0
      spot.options,spot.capture_frame,spot.game_id={},s.native_frame,s.game_id
      spot.anchor_x,spot.anchor_y,spot.map_revision=math.floor(me.x),math.floor(me.y),7
      spot.player_id,spot.area=me.id,me.area
      map.evaluate_safe_leg=function() return spot end
    end
    return controller:execute(c,me,nil,{owner=controller,combat=c,frame=s.frame,at=s.time,
      player=me.id,area=me.area,global=global,
      action={name=name,family='move',away=name=='kite',spot=spot}})
  end
  function s:advance(x,y,frames)
    frames=frames or 1
    self.frame,self.time=self.frame+frames,self.time+40*frames
    self.native_frame=self.native_frame+frames
    me.mode,me.x,me.y=3,x,y
    if self.motion then self.motion.frame=self.native_frame end
  end
  if options.boss then return s,kite,dodge end
  local never = function() return false end
  local p = setmetatable({build=c.build,combat=c,CLEAR_SIGHT=20,TRAVEL_SIGHT=12,
    trip={release_plan=noop},CATACOMBS_4=37,flag=never,select_waypoint=never,tower_descent_ready=never,
    recovery_restock=noop,level_ready=never,note_packs=noop,replan_around=noop,bot={farm_attempt_trace={exit=noop}},
    explorer={tick=function()
      intent.purpose='coverage:patch'
      act.move(12555,5088,false)
      return 'moving'
    end},
    reflexes=function()
      s.reflexes=s.reflexes+1
      if s.frame==8327 then s.issued=s:execute(options.checked or 'kite',false,kite); return true end
      if s.renew then return s:execute('approach',false,dodge) end
      c:disengage() -- the previous target passed out of farm admission
      return false
    end}, {__index=_G})
  game.level_info=noop
  local farm=assert(loadfile('scripts/pilot/states/farm.lua'))()(p)
  local m={data={farm_area=me.area,spent={}}}
  s.farm,s.m=farm,m
  farm.tick(m)
  assert(#s.sent==1 and s.sent[1].purpose=='retreat:'..(options.checked or 'kite')
    and s.sent[1].x==12559 and s.sent[1].y==5082)
  return s,kite,dodge
end

local function progress(s)
  s:advance(12556.934814453,5085.8556518555)
end

-- A route can lose its target on the first moving frame while the native
-- path is still walking out. Local kites and global escapes both need proof.
for _, global in ipairs{false,true} do
  local s, point = scene(false, {boss=true, native_offset=917})
  local c = s.c
  c.transit_escape = 'activate_waypoint'
  assert(s:execute(global and 'escape' or 'kite', global, point))
  assert(#s.sent==1 and s.sent[1].api=='observed')
  assert(c.ordinary_retreat.transit == 'activate_waypoint')
  progress(s)
  c:disengage()
  assert(c:holds_clear_retreat(s.me) and #s.sent==1)
  c.missile_lanes = {{}}
  map.missile_exposure = function() return 1 end
  assert(not c:holds_clear_retreat(s.me) and not c.ordinary_retreat)
end

-- Gate7 f16432–f16434: hunt would reverse the native dodge before it got clear.
for _, case in ipairs{'still moving','stale motion','new missile','new fire','new dodge','ambiguous'} do
  local s, escape, alternate = scene(false, {boss=true, approach_dodge=true, native_offset=917,
    status=case=='ambiguous' and 'ambiguous' or nil})
  local c, me = s.c, s.me
  local goal = escape
  function c:dodge(_, target, passage, retain)
    assert(not target and not passage and retain)
    if not goal then self.plan=nil; return false end
    local point=goal
    goal=nil
    return s:execute('escape',true,point)
  end
  assert(c:dodge_with_retreat_owner(me) and #s.sent==1 and s.sent[1].api=='observed'
    and s.sent[1].purpose=='dodge:escape')
  assert((c.ordinary_retreat and c.ordinary_retreat.approach_dodge==true or false)==(case~='ambiguous'))
  progress(s)
  if case=='stale motion' then s.motion.frame=s.motion.frame-1 end
  if case=='new missile' then
    c.missile_lanes={{}}
    map.missile_exposure=function(_,x,y)
      assert(x==12559.5 and y==5082.5)
      return 1
    end
  elseif case=='new fire' then
    function c:ground_clear() return false end
  elseif case=='new dodge' then
    s.time=s.time+80
    goal=alternate
  end
  local held=c:dodge_with_retreat_owner(me)
  if not held then act.move(12555,5088,false) end -- the next elective approach
  if case=='still moving' then
    assert(held and #s.sent==1 and c.ordinary_retreat.frame==8328)
  elseif case=='new dodge' then
    assert(held and #s.sent==2 and s.sent[2].purpose=='dodge:escape' and c.ordinary_retreat.issue_frame==8328)
  else
    assert(not held and #s.sent==2 and s.sent[2].api=='plain' and not c.ordinary_retreat,case)
  end
end

do -- An ordinary duel retreat can continue after it breaks line of sight.
  local s, kite = scene(true, {boss=true, native_offset=917})
  assert(s:execute('kite', false, kite))
  assert(s.c.ordinary_retreat and not s.c.ordinary_retreat.approach_dodge)
  progress(s)
  function s.c:dodge() return false end
  assert(s.c:dodge_with_retreat_owner(s.me) and #s.sent==1)
end

for _,case in ipairs{'current','stale motion','stale receipt','native gap','script gap','scope','current game','unavailable'} do
  local s=scene(true,{native_offset=917,receipt_offset=case=='stale receipt' and -1 or 0})
  if case=='stale receipt' then
    assert(not s.c.ordinary_retreat,'cached receipt cannot establish an ordinary owner')
  else
    assert(s.c.ordinary_retreat and s.c.ordinary_retreat.frame==8327 and s.c.ordinary_retreat.native_frame==9244)
    assert(not s.c:holds_ordinary_retreat(s.me),'issue frame has no movement proof')
    progress(s)
    if case=='stale motion' then s.motion.frame=s.motion.frame-1
    elseif case=='native gap' then s.native_frame=s.native_frame+1;s.motion.frame=s.native_frame
    elseif case=='script gap' then s.frame=s.frame+1
    elseif case=='scope' then s.motion.game_id=2
    elseif case=='current game' then s.game_id=2
    elseif case=='unavailable' then charon.client_frame=function() return nil end end
    local valid=case=='current'
    assert(s.c:holds_ordinary_retreat(s.me)==valid,'ordinary ownership requires consecutive current native/script observations: '..case)
    if valid then
      assert(s.c.ordinary_retreat.frame==8328 and s.c.ordinary_retreat.native_frame==9245)
      s:advance(12557.25,5085.4)
      assert(s.c:holds_ordinary_retreat(s.me),'nonzero clock offset remains valid on the next ordinary sample')
    end
  end
end

for _,case in ipairs{'same pair','replacement','changed pose','native changed','script changed'} do
  local s=scene(true,{native_offset=917})
  progress(s)
  assert(s.c:holds_ordinary_retreat(s.me))
  local leg=s.c.ordinary_retreat
  assert(leg.issue_frame==8327 and leg.frame==8328)
  assert(s.c:holds_ordinary_retreat(s.me) and s.c.ordinary_retreat==leg,
    'same current frame pair and pose is idempotently owned')
  if case=='replacement' then s.motion.queued_action=3
  elseif case=='changed pose' then s.me.x=s.me.x+0.01
  elseif case=='native changed' then s.native_frame=s.native_frame+1;s.motion.frame=s.native_frame
  elseif case=='script changed' then s.frame=s.frame+1 end
  local valid=case=='same pair'
  assert(s.c:holds_ordinary_retreat(s.me)==valid,'same-frame ownership still requires fresh unchanged proof: '..case)
  if valid then
    s:advance(12557.25,5085.4)
    assert(s.c:holds_ordinary_retreat(s.me) and s.c.ordinary_retreat.issue_frame==8327,
      'the immutable issue stamp survives consecutive checked samples')
  else assert(not s.c.ordinary_retreat,'contradictory repeated read revokes ownership') end
end

do -- The checked request already has a receipt. Reuse it after disengage.
  for _, name in ipairs{'escape','kite'} do
    for _, enabled in ipairs{false,true} do
      local s=scene(enabled,{checked=name})
      assert(s.issued and s.sent[1].api=='observed' and s.c.plan.exact_leg)
      assert((s.c.ordinary_retreat~=nil)==enabled)
      progress(s); s.farm.tick(s.m)
      assert(not s.c.plan and #s.sent==(enabled and 1 or 2))
      if not enabled then assert(s.sent[2].purpose=='coverage:patch') end
    end
  end
  local s=scene(true,{checked='escape',status='ambiguous'})
  assert(s.issued and not s.c.plan and not s.c.ordinary_retreat)
  progress(s); s.farm.tick(s.m)
  assert(#s.sent==2 and s.sent[2].purpose=='coverage:patch')

  s=scene(true,{checked='escape'})
  s:advance(s.me.x,s.me.y); s.farm.tick(s.m)
  assert(#s.sent==2 and s.sent[2].purpose=='coverage:patch' and not s.c.ordinary_retreat)
end

do -- Tower f8331: the crossed-cell history flag clears while the same path advances.
  local s=scene(true)
  progress(s)
  s.c.ordinary_retreat.receipt.motion.path_flags=0x21938
  s.motion.path_flags=0x21930
  s.farm.tick(s.m)
  assert(#s.sent==1 and s.c.ordinary_retreat)
end

do -- Baseline reverses the accepted retreat. The opt-in leaves one request on the wire.
  for _, enabled in ipairs{false,true} do
    local s,_,dodge=scene(enabled)
    assert(s.issued and s.sent[1].api==(enabled and 'observed' or 'plain'))
    progress(s)
    s.farm.tick(s.m)
    assert(s.reflexes==2 and not s.c.plan,'combat runs before exploration and can release its target')
    if enabled then
      assert(#s.sent==1 and s.c.ordinary_retreat and s.c.last_action==338040)
      s:advance(12557.25,5085.4)
      assert(s:execute('escape',true,dodge) and #s.sent==2 and s.sent[2].purpose=='dodge:escape')
      assert(s.sent[2].api=='plain' and s.sent[2].frame==8329 and not s.c.ordinary_retreat)
    else
      assert(#s.sent==2 and s.sent[2].purpose=='coverage:patch' and s.sent[2].frame==8328)
    end
  end
end

do -- Combat can take over before the farm gate, even while the retreat is progressing.
  local s=scene(true)
  progress(s); s.farm.tick(s.m)
  s:advance(12557.25,5085.4)
  s.renew=true
  s.farm.tick(s.m)
  assert(s.reflexes==3 and #s.sent==2 and s.sent[2].purpose=='approach:approach' and not s.c.ordinary_retreat)
end

do -- Compare every frame. A later pause or arrival immediately yields to exploration.
  for _, arrived in ipairs{false,true} do
    local s=scene(true)
    progress(s); s.farm.tick(s.m)
    s:advance(12557.25,5085.4); s.farm.tick(s.m)
    assert(#s.sent==1 and s.c.ordinary_retreat.frame==8329)
    s:advance(arrived and 12559.2 or s.me.x,arrived and 5082.4 or s.me.y)
    s.farm.tick(s.m)
    assert(#s.sent==2 and s.sent[2].purpose=='coverage:patch' and not s.c.ordinary_retreat)
    assert(not s.c.escape_retry_until,'yielding ownership does not invent a movement failure')
  end
end

do -- The next frame's observation is required, even if an old goal looks unchanged.
  local s=scene(true)
  s:advance(12556.934814453,5085.8556518555,2)
  s.farm.tick(s.m)
  assert(#s.sent==2 and s.sent[2].purpose=='coverage:patch' and not s.c.ordinary_retreat)
end

for field, value in pairs{active=false, frame=8327, game_id=2, player_id=2, area=22, mode=2, map_revision=8,
    target_x=12558,goal_y=5083,end_x=12558,path_count=3,path_index=1,path_flags=0x1060,waypoint_y=5083,
    pending_action=1,queued_action=0x13,target_token_present=true,path_target={type_id=1,id=2}} do
  local s=scene(true)
  progress(s); s.motion[field]=value
  s.farm.tick(s.m)
  assert(#s.sent==2 and s.sent[2].purpose=='coverage:patch' and not s.c.ordinary_retreat,field)
end

for _,options in ipairs{{missing=true},{status='adjusted_path'},{status='ambiguous'},{refused=true}} do
  local s=scene(true,options)
  assert(not s.c.ordinary_retreat)
  if options.refused then
    assert(not s.issued and s.c.escape_retry_until and not s.c.plan)
  else
    assert(s.issued and s.c.plan.issued and not s.c.escape_retry_until and s.c.last_action==338040)
  end
  progress(s); s.farm.tick(s.m)
  assert(#s.sent==2 and s.sent[2].purpose=='coverage:patch')
end

do -- Still the ordinary resend cadence. An already matching path yields no new proof.
  local s,kite=scene(true)
  s:advance(12557.25,5085.4,3)
  assert(s:execute('kite',false,kite) and #s.sent==1)
  s:advance(12557.6,5085.0)
  assert(s:execute('kite',false,kite) and #s.sent==2 and s.sent[2].step=='resend')
  assert(s.c.plan.issued and not s.c.ordinary_retreat)
end

do -- Farm goal interruption retires the receipt.
  local s=scene(true)
  s.farm.exit(s.m,'travel')
  assert(not s.c.ordinary_retreat)
end

local function boss_scene(opted_in, capture_in_reflexes, hold_retreat)
  local s,kite,dodge=scene(not hold_retreat,{boss=true})
  local me, c = s.me, s.c
  me.life,me.max_life,me.mana,me.max_mana=100,100,50,50
  local boss={id=1560,class_id=156,x=12566,y=5086,alive=true,life_percent=100}
  game.units=function() return s.visible and {boss} or {} end
  game.state=function() return false end
  game.items=function() return {} end
  store={get=noop,set=noop}
  map.line_of_sight=function() return true end
  function c:threat() return nil end
  function c:fight()
    s.fights=(s.fights or 0)+1
    if s.fight_move then s:execute(s.fight_move,false,s.fight_move=='kite' and kite or dodge) end
  end
  local state = require('lib.andariel').new({ combat=c, boss_sight=40, quest_done=noop,
    restock=noop, retreat_owner=opted_in, hold_retreat=hold_retreat, reflexes=function()
      if s.reflex_move=='kite' then return s:execute('kite',false,kite) end
      if s.reflex_move=='escape' then return s:execute('escape',true,dodge) end
      c:disengage()
      return s.busy
    end })
  local m={data={boss_engaged=true,andariel_logged=true}}
  state.enter(m)
  m.data.lured=true
  m.data.andariel_last_seen=boss
  m.data.andariel_goal={x=boss.x,y=boss.y,observed=boss}
  m.data.andariel_mover.follow=function(self,x,y)
    intent.purpose=self.purpose
    act.move(x,y,false)
    return 'moving'
  end
  function s:tick() return state.tick(m) end
  s.visible=not capture_in_reflexes
  s.fight_move,s.reflex_move='kite',capture_in_reflexes and 'kite' or nil
  s:tick()
  assert(#s.sent==1 and s.sent[1].purpose=='retreat:kite' and c.ordinary_retreat.frame==s.frame)
  s.visible,s.fight_move,s.reflex_move=false,nil,nil
  return s,m,boss
end

do -- Without the constructor's opt-in, the shared incumbent hunt still sends its move.
  local s=boss_scene(nil)
  progress(s); s:tick()
  assert(#s.sent==2 and s.sent[2].purpose=='hunt:andariel' and s.sent[2].frame==8328)
end

for _, from_reflexes in ipairs{false,true} do
  local s,m=boss_scene(true,from_reflexes)
  local goal=m.data.andariel_goal
  progress(s)
  s.busy,s.visible=true,not from_reflexes
  s:tick() -- Both busy combat paths still sample the advancing receipt.
  assert(#s.sent==1 and s.c.ordinary_retreat.frame==8328)
  s:advance(12557.25,5085.4)
  s.busy,s.visible=false,false
  s:tick()
  assert(#s.sent==1 and s.c.ordinary_retreat.frame==8329 and m.data.andariel_goal==goal)
  s:advance(s.me.x,s.me.y) -- Same exact path and goal, but she has stopped walking.
  s:tick()
  assert(#s.sent==2 and s.sent[2].purpose=='hunt:andariel' and s.sent[2].frame==8330
    and s.sent[2].x==goal.x and s.sent[2].y==goal.y and not s.c.ordinary_retreat)
end

for _, reacquired in ipairs{false,true} do
  local s=boss_scene(true)
  progress(s); s:tick()
  assert(#s.sent==1)
  s:advance(12557.25,5085.4)
  if reacquired then s.visible,s.fight_move=true,'approach' else s.reflex_move='escape' end
  s:tick()
  assert(#s.sent==2 and s.sent[2].frame==8329 and not s.c.ordinary_retreat)
  assert(s.sent[2].purpose==(reacquired and 'approach:approach' or 'dodge:escape'))
end

do -- Luring is encounter movement and retains its original priority.
  local s,m=boss_scene(true)
  progress(s)
  m.data.lured,m.data.lure=false,{x=12543,y=5090,since=s.time}
  s:tick()
  assert(#s.sent==2 and s.sent[2].purpose=='retreat:lure')
end

for _, safe in ipairs{false,true} do
  local s=boss_scene(nil,nil,true)
  assert(not s.c.boss_retreat and not s.c.build.retreat_owner)
  local leg = s.c.ordinary_retreat
  leg.waypoint = {x=leg.receipt.x-1,y=leg.receipt.y}
  leg.receipt.motion.waypoint_x, s.motion.waypoint_x=leg.waypoint.x,leg.waypoint.x
  progress(s)
  s.visible,s.fight_move=true,'approach'
  s.c.ground_clear=function(_,_,to) return to~=leg.waypoint or safe end
  s:tick()
  assert(s.fights==(safe and 1 or 2), 'only a clear and advancing retreat delays the next fight decision')
  if safe then
    s:advance(s.me.x,s.me.y) -- No further progress. The encounter can act again.
    s:tick()
    assert(s.fights==2 and #s.sent==2 and not s.c.ordinary_retreat)
  end
end

-- The lure through the doorway on p3clean8-436324. Keep fighting what
-- reaches the staging point without walking back at the distant Dark One.
assert(arms.resolve(builds, 'sorceress', 'level12+andyfinish+lurehold').hold_boss_lure)
assert(not pcall(arms.resolve, builds, 'sorceress', 'level12+lurehold'))
for _, reason in ipairs{'stall','outside budget','not opted in','reacquired','lost snapshot','object pending','draw'} do
  local frame, time = 21653, 2000
  local me = {id=1,area=37,x=22556,y=9594,alive=true,life=126,max_life=134}
  local function hostile(id,x,y)
    return {id=id,class_id=5,type='monster',alive=true,attackable=true,owner=-1,x=x,y=y}
  end
  local boss = hostile(1108,22549,9562)
  boss.class_id,boss.boss,boss.life_percent=156,true,100
  local pursuer=hostile(1104,22556,9574)
  local units={boss,pursuer}
  local requests,admitted,visible={}, {}, false
  charon={frame=function() return frame end,now=function() return time end,game_id=function() return 2 end}
  game={me=function() return me end,units=function() return units end,state=noop,items=function() return {} end}
  map={line_of_sight=function() return visible end}
  store={get=noop,set=noop}
  local c={build={range=7},threat=noop}
  function c:fight(_,_,accept)
    requests[#requests+1]='fight'
    admitted={}
    for _,unit in ipairs(units) do
      if accept(unit) then admitted[unit.id]=true end
    end
  end
  local state=require('lib.andariel').new{combat=c,boss_sight=40,quest_done=noop,restock=noop,
    hold_lure=reason~='not opted in',reflexes=noop}
  local m={data={boss_engaged=true,andariel_logged=true,andariel_noted=time}}
  state.enter(m)
  if reason=='draw' then
    visible,boss.y,me.mana,me.max_mana=true,9570,51,51
    m.data.andariel_trail={{x=me.x,y=me.y+32}}
    state.tick(m)
    frame,me.y=frame+1,me.y-1
    state.tick(m)
    assert(not m.data.lure and not m.data.lured,'walking toward a stationary boss preserves the pull')
    frame,boss.y=frame+2,boss.y+1
    state.tick(m)
    assert(not m.data.lure,'do not infer pursuit across missing frames')
    frame,boss.y=frame+1,boss.y+1
    state.tick(m)
    assert(m.data.lure and m.data.lure.y==9626,'pull along the trail when she is actually following')
    state.enter(m)
    requests,visible,boss.y,me.y={},false,9562,9594
    frame=21653
  end
  m.data.lure={x=22556,y=9598,since=400}
  local walk=m.data.andariel_mover
  function walk:follow()
    requests[#requests+1]=self.purpose
    return 'moving'
  end
  state.tick(m)
  assert(requests[1]=='retreat:lure')
  me.y,pursuer.y,frame,time=9596,9574.25,21654,2040
  local close,archer,elite=hostile(1105,22556,9590),hostile(1106,22552,9582),hostile(1107,22554,9583)
  archer.ranged,elite.unique=true,true
  units={boss,pursuer,close,archer,elite}
  state.tick(m)
  if reason=='not opted in' then
    assert(requests[2]=='hunt:andariel')
  else
    assert(requests[2]=='fight' and m.data.lure.staged)
    assert(admitted[close.id] and admitted[archer.id] and admitted[elite.id]
      and not admitted[pursuer.id] and not admitted[boss.id])
    if reason=='stall' then
      frame,time,pursuer.y=frame+1,time+40,pursuer.y+0.25
      state.tick(m)
      assert(requests[#requests]=='fight' and m.data.lure.staged)
    end
    frame,time=frame+1,time+40
    if reason=='outside budget' then time=m.data.lure.since+6001; pursuer.y=pursuer.y+0.25 end
    if reason=='reacquired' then boss.y,visible,pursuer.y=9571,true,pursuer.y+0.25 end
    if reason=='lost snapshot' then frame,pursuer.y=frame+1,pursuer.y+0.25 end
    if reason=='object pending' then walk.owns_object=function() return true end; pursuer.y=pursuer.y+0.25 end
    me.mana,me.max_mana=51,51
    state.tick(m)
    assert(not m.data.lure.staged)
    if reason=='reacquired' then
      assert(requests[#requests]=='fight' and admitted[boss.id])
    else
      assert(requests[#requests]=='hunt:andariel',reason)
    end
  end
end

-- A clear line through the gate does not mean Andariel has crossed it.
assert(not pcall(arms.resolve,builds,'sorceress','sprint+andyfinish+lurehold+gatewait'))
assert(not pcall(arms.resolve,builds,'sorceress','sprint+plainsxp'))
local seated = arms.resolve(builds,'sorceress','sprint+andyfinish+lurehold+gatepull+gatewait')
assert(seated.wait_across_gate)
for _, reason in ipairs{'closing','stationary','passed','near','crossed guard','missile','fire','pinned',
  'pending','lost','changed','off','away','not staged'} do
  local me = {id=1,area=37,x=100,y=110,life=100,max_life=100,alive=true,mana=42,max_mana=42}
  local boss = {id=9,class_id=156,area=37,x=100,y=92,life_percent=100,alive=true}
  local units, fights = {boss}, 0
  local now = 1500
  charon={frame=function() return 100 end, now=function() return now end, game_id=function() return 2 end}
  game={me=function() return me end,units=function() return units end,state=noop,items=function() return {} end}
  map={line_of_sight=function() return true end}
  store={get=noop,set=noop}
  local c={build={range=7},threat=noop,observe_missiles=noop}
  function c:fight() fights=fights+1 end
  function c:is_pinned() return reason=='pinned' end
  function c:ground_clear() return reason~='fire' end
  if reason=='missile' then c.missile_lanes={{}} end
  local state=require('lib.andariel').new{combat=c,boss_sight=40,quest_done=noop,restock=noop,
    hold_lure=true,wait_across_gate=reason~='off',reflexes=noop}
  local m={data={boss_engaged=true,andariel_logged=true,andariel_noted=now}}
  state.enter(m)
  local d=m.data
  d.andariel_gate=require('pilot.gate_pull').find(me,boss,{{x=100,y=100}})
  d.lure={x=100,y=110,since=1000,staged=reason~='not staged'}
  d.lured=true
  d.andariel_last_seen={x=100,y=91,id=9,frame=99}
  if reason=='passed' then boss.y=101 end
  if reason=='stationary' then boss.y=91 end
  if reason=='lost' then d.andariel_last_seen.frame=98 end
  if reason=='changed' then d.andariel_last_seen.id=8 end
  if reason=='pending' then d.andariel_mover.owns_object=function() return true end end
  if reason=='away' then me.x=108 end
  if reason=='near' or reason=='crossed guard' then
    units[2]={id=10,class_id=5,type='monster',alive=true,attackable=true,owner=-1,area=37,
      x=reason=='near' and 103 or 117,y=110}
  end
  state.tick(m)
  if reason=='closing' then
    assert(fights==0 and d.lure.staged,'keep the cleared side during observed pursuit')
  else
    assert(fights==1 and not d.lure.staged,reason)
  end
end

print('pilot retreatowner: observed retreat, farm and Andariel arbitration, fallback and preemption passed')
