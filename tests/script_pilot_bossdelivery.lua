-- Real health request/poll and neural execute wiring; no live game or forced action.
package.path='scripts/?.lua;'..package.path
for name in pairs(package.loaded) do
  if name:match('^lib%.') or name:match('^pilot%.') then package.loaded[name]=nil end
end
local combat=require 'lib.combat'
local supplies=require 'lib.supplies'
local neural=require 'lib.neural_combat'
local arms=require 'pilot.arms'
local builds=require 'lib.builds'
assert(arms.resolve(builds,'sorceress','level12+andyfinish+bossdelivery').boss_delivery)
assert(not arms.resolve(builds,'sorceress','level12+andyfinish').boss_delivery)
local function noop() end
local serial=0

local function fixture(options)
  options=options or {}
  serial=serial+1
  local w={frame=serial*1000+1,time=10000+serial*40000,game=1,active=options.active or false,projection=85,ready=true,
    items={},uses=0,casts=0,flags={},animation=nil,native_offset=options.native_offset or 0,
    evidence={frame=0,game_id=0,state=0,animation=0,motion=0}}
  local me={id=1,name='Delivery',class='sorceress',type='player',class_id=1,area=37,alive=true,in_town=false,
    life=40,max_life=100,mana=100,max_mana=100,mode=1,x=100.5,y=100.5,level=12,gold=0,stash_gold=0}
  local boss={id=306,type='monster',class_id=156,area=37,alive=true,life_percent=1,x=103.5,y=100.5}
  local data={}
  charon={now=function() return w.time end,
    frame=function() w.evidence.frame=w.evidence.frame+1;return w.frame end,
    game_id=function() w.evidence.game_id=w.evidence.game_id+1;return w.game end}
  store={get=function(k) return data[k] end,set=function(k,v) data[k]=v end}
  game={me=function() return me end,items=function() return w.items end,
    inventory_slots=function() return w.items end,state=function(_,_,state)
      w.evidence.state=w.evidence.state+1;return state==100 and w.active end,
    stat=function() return w.projection end,unit=function(_,id) return id==boss.id and boss end,
    animation=function() w.evidence.animation=w.evidence.animation+1;return w.animation end,
    motion=function()
      w.evidence.motion=w.evidence.motion+1
      if w.motion_missing then return end
      local motion={frame=w.frame+w.native_offset,game_id=w.game,player_id=me.id,area=me.area,mode=me.mode}
      for k,v in pairs(w.motion_override or {}) do motion[k]=v end
      return motion
    end,
    level_name=function() return 'Catacombs Level 4' end}
  town={mercenary=function() end}
  local function cast()
    w.casts=w.casts+1;me.mode=10
    w.animation={ordinary_valid=true,sequence=false,phase256=0,cycle256=3584,speed256=256}
    return {started=true,frame=w.frame+w.native_offset,player_id=me.id,area=me.area,after_mode=10,ordinary_valid=true,
      phase256=0,cycle256=3584,speed256=256,skill_id=44,current_skill_id=44,skill_owner=-1,current_skill_owner=-1}
  end
  act={ready=function() return w.ready end,cast=cast,cast_at=cast,
    use_belt=function(slot)
      w.uses=w.uses+1
      for _,item in ipairs(w.items) do if item.grid_x==slot then w.requested=item.id;return true end end
      error('empty belt request')
    end}
  local c=combat.new({range=7}, {})
  c.tend,c.observe_missiles=noop,noop
  c.hostiles=function() return {boss} end
  c.ground_clear=function() return true end
  c.threat=function() return boss end
  c.winning=function() return false end
  c.out_of_mana=function() return w.dry or false end
  c.stuck=function() return w.stuck or false end
  c.holds_checked_leg=function() return w.checked or false end
  c.missile_lanes={}
  local bot={state='andariel',data={boss_id=boss.id,boss_engaged=true}}
  function bot:is(state) return self.state==state end
  function bot:go(state,why) self.state,self.why=state,why end
  bot.town_heals=function() return true end
  bot.observe_andariel_damage,bot.px_setback,bot.progress_failed=noop,noop,noop
  local P=setmetatable({build={boss_delivery=options.enabled~=false},stock=supplies,combat=c,bot=bot,
    PORTAL={},stall={},now=charon.now,RETREAT_LIFE=.5,BURST_MS=2000,CHICKEN_CROWDED=.4,CHICKEN_LOW=.3,
    BURST_BELOW=.65,PORTAL_DANGER_LIFE=.5,PORTAL_DANGER_LOSS=.25,BOSS_PORTAL_LIFE=.7,
    COMMIT_OUTLAST=.5,CLEAR_SIGHT=20,COUNTESS_CELLAR=25,POTION_KITE=false,
    spare_scrolls=function() return 0 end,emergency_scrolls=function() return 0 end,
    marker_stands=function() return false end,crowd=function() return 'Andariel' end,
    flag=function(k) return w.flags[k] end,set_flag=function(k,v) w.flags[k]=v end,
    services={portal_scrolls=function() return 0 end},world={nearest=function() end}}, {__index=_G})
  bot.near_town=function() return false end
  require('pilot.upkeep')(P)
  require('pilot.supervisor')(P)
  bot.near_town=function() return false end
  function w:observe() P.UPKEEP.supplies(me) end
  function w:step()
    self.frame,self.time=self.frame+1,self.time+40
    if self.animation and me.mode==10 then self.animation.phase256=self.animation.phase256+256 end
    self:observe()
  end
  function w:add(id,code)
    self.items[#self.items+1]={id=id,code=code or 'hp4',class_id=580,location='belt',page=255,grid_x=0,grid_y=0}
  end
  function w:consume(id)
    for i,item in ipairs(self.items) do if item.id==id then table.remove(self.items,i);return end end
    error('missing consumed item')
  end
  function w:allow()
    return c.boss_delivery and c.boss_delivery:allow(me,bot,boss,me.life/me.max_life,self.dry or false,self.stuck or false,.5)
  end
  function w:dose(id,code)
    self:add(id,code);c:drink(me)
    assert(self.requested==id,'real health selection sends the exact last item')
    self:consume(id);self.active=true;self:step();c:drink(me)
  end
  w:observe()
  return w,me,boss,c,P
end

local function ordinary_cast(w,me,boss,c)
  local engine=setmetatable({},neural)
  me.right_skill=44
  local decision={owner=engine,combat=c,at=w.time,frame=w.frame,player=me.id,area=me.area,
    player_type=me.type,player_class=me.class_id,player_name=me.name,target=boss.id,target_type=boss.type,
    target_class=boss.class_id,target_area=boss.area,action={name='Frost Nova',self_cast=true,skill={id=44}}}
  return engine:execute(c,me,boss,decision)
end

do -- Inactive->active own dose, then queued top-up while already active.
  local w,me,boss,c,P=fixture();w:dose(1093)
  assert(c.boss_delivery.episode.onset_id==1093 and c.boss_delivery.latest.id==1093)
  me.life=75
  for _=1,33 do w:step() end
  me.life=40;w.projection=97
  assert(ordinary_cast(w,me,boss,c));w.ready=false
  w:dose(1094)
  assert(c.boss_delivery.episode.onset_id==1093 and c.boss_delivery.latest.id==1094,
    'already-active top-up during a native cast retains exact consumption and the aggregate onset')
  assert(supplies.healing()==0,'the last exact healing item has been consumed')
  local uses,casts=w.uses,w.casts
  P.SUPERVISOR.recover(me,false)
  assert(P.bot.state=='andariel' and c.boss_delivery.admission and w.uses==uses and w.casts==casts,
    'only elective dead_end is skipped; helper forces no cast or movement')
  w:step();P.SUPERVISOR.recover(me,false)
  assert(P.bot.state=='andariel','same episode continues without a new admission')
  me.life=51;w:step();assert(not c.boss_delivery.admission)
  me.life=40;w:step();assert(not w:allow(),'same episode cannot re-arm after reserve release')
end

for _,case in ipairs{'unknown_active','rejuv','no_consumption','stale','wrong_id','gap','state','area','game',
    'player','projection','dose_ended','dry','stuck','whole_boss','zero_boss','unknown_boss','unengaged',
    'different_boss','new_encounter','dead_boss','no_control'} do
  local w,me,boss,c,P=fixture({active=case=='unknown_active'})
  if case=='rejuv' then w:dose(1093,'rvs')
  elseif case=='stale' or case=='wrong_id' then
    w:add(1093);c:drink(me);w:consume(1093);w.active=true;w:step()
    local state,r=supplies.poll(me,'health')
    assert(state=='done' and r.consumed,'fault begins with an actual supply completion')
    if case=='stale' then r.at,r.polled_frame=w.time-40,w.frame-1 else r.id=1094 end
    c.boss_delivery:receipt(me,state,r)
  elseif case=='no_consumption' then w:add(1093);c:drink(me);w.active=true;w:step();c:drink(me)
  else w:dose(1093) end
  local d=c.boss_delivery
  if case=='gap' then w.frame=w.frame+1;w:step()
  elseif case=='state' then P.bot.state='collect';w:step();P.bot.state='andariel';w:step()
  elseif case=='area' then me.area=36;w:step()
  elseif case=='game' then w.game=2;w:step()
  elseif case=='player' then me.id=2;w:step()
  elseif case=='projection' then w.projection=20
  elseif case=='dose_ended' then w.active=false;w:step()
  elseif case=='dry' then w.dry=true
  elseif case=='stuck' then w.stuck=true
  elseif case=='whole_boss' then boss.life_percent=100
  elseif case=='zero_boss' then boss.life_percent=0
  elseif case=='unknown_boss' then boss.life_percent=nil
  elseif case=='unengaged' then P.bot.data.boss_engaged=false
  elseif case=='different_boss' then boss.id=307
  elseif case=='new_encounter' then boss.id=307;P.bot.data.boss_id=307;w:step()
  elseif case=='dead_boss' then boss.alive=false
  elseif case=='no_control' then w.ready=false;me.mode=4 end
  assert(not w:allow(),'unknown/stale/different proof must not admit: '..case)
end

do -- A new dose retires a granted deferral, without renewing the same episode.
  local w,me,boss,c,P=fixture();w:dose(1093);assert(w:allow())
  for _=1,33 do w:step();assert(w:allow()) end
  w:dose(1094)
  assert(not w:allow(),'a queued top-up cannot re-arm an episode whose deferral was already granted')
  w.active=false;w:step()
  for _=1,33 do w:step() end
  w:dose(1095)
  assert(w:allow() and c.boss_delivery.episode.onset_id==1095,'only a fresh witnessed episode may admit again')
end
do
  local w,me,boss,c,P=fixture();w:dose(1093);assert(w:allow())
  w:step() -- upkeep observed, but the eligible recovery branch was skipped
  w:step()
  assert(not w:allow(),'a skipped recovery frame consumes the granted deferral')
end
do
  local w,me,boss,c,P=fixture();w:dose(1093);w.ready=false;w.checked=true;me.mode=3
  assert(w:allow(),'existing checked-retreat proof can retain its own movement authority')
end

do -- Normal neural execute retains the native receipt without wrapping bindings.
  local w,me,boss,c,P=fixture({native_offset=917});w:dose(1093)
  local native=act.cast
  assert(ordinary_cast(w,me,boss,c) and act.cast==native and c.boss_delivery.cast,
    'real execute retains its native start without wrapping a binding')
  assert(c.boss_delivery.cast.frame==w.frame and w.evidence.motion==1,
    'offset native clocks prove the synchronous start; script frame owns subsequent pacing')
  w.ready=false;w:step();assert(w:allow(),'current ordinary cast phase witnesses local control')
  me.mode=4;w:step();assert(not w:allow(),'interruption cannot borrow an old cast receipt')
end
for _,case in ipairs{'missing','unavailable','frame','game_id','player_id','area','mode'} do
  local w,me,boss,c,P=fixture({native_offset=917});w:dose(1093)
  if case=='missing' then w.motion_missing=true
  elseif case=='unavailable' then game.motion=nil
  else
    local values={frame=w.frame+w.native_offset+1,game_id=w.game+1,player_id=me.id+1,area=36,mode=4}
    w.motion_override={[case]=values[case]}
  end
  assert(ordinary_cast(w,me,boss,c) and not c.boss_delivery.cast,
    'missing or mismatched native motion cannot prove a cast: '..case)
  w.ready=false;w:step()
  assert(not w:allow(),'an unproved native start cannot retain local cast control: '..case)
end
do
  local w,me,boss,c,P=fixture();w:dose(1093);me.life=20
  P.SUPERVISOR.recover(me,false)
  assert(P.bot.state=='save_exit' and P.bot.why:find('chicken:',1,true),'dominant chicken retains authority')
end
do
  local w,me,boss,c,P=fixture();w:dose(1093);me.life=49
  P.stall.life={{at=w.time-40,life=.75,hp=75}}
  P.emergency_scrolls=function() return 1 end
  P.EMERGENCY_LIMIT,P.PORTAL_ESCAPE_MS=3,4000
  P.SUPERVISOR.recover(me,false)
  assert(P.bot.state=='portal_heal' and not c.boss_delivery.admission,'rapid-loss portal retains authority')
end
do
  local w,me,boss,c,P=fixture({enabled=false});w:dose(1093)
  assert(not c.boss_delivery,'opt-out constructs no witness state')
  P.SUPERVISOR.recover(me,false)
  assert(P.bot.state=='save_exit','default retains its elective dead end')
end
do -- Renew a landing only when there is evidence that the pack is thinning.
  local w,me,boss,c,P=fixture()
  P.EMERGENCY_LIMIT,P.EMERGENCY_REACH,P.CATACOMBS_4=3,30,37
  P.world.distance=require('lib.world').distance
  P.build.credit_landing_kills=true
  local function urgent(xp)
    me.experience=xp
    return P.emergency_again(P.bot,me,true)
  end
  assert(not urgent(100) and not urgent(100))
  assert(not urgent(120) and P.bot.data.emergency.count==1)
  assert(not urgent(120) and urgent(120)==3,'equal XP does not renew the allowance')
  me.area=36
  assert(not urgent(150) and not urgent(200) and urgent(250)==3)
  me.area=37
  P.build.credit_landing_kills=false
  assert(not urgent(300) and not urgent(400) and urgent(500)==3)
  P.bot.data.emergency=nil
  P.build.credit_landing_kills=true
  assert(not urgent(nil) and not urgent(200) and urgent(300)==3,'missing baseline proves no progress')
end
do -- A field crossing can earn another attempt only while she is getting through the pack.
  local _,me,_,_,P=fixture()
  P.EMERGENCY_LIMIT,P.EMERGENCY_REACH,P.CATACOMBS_4=3,30,37
  P.world.distance=require('lib.world').distance
  local b=P.bot
  b.state,b.data.farm_area,me.area='farm',37,28
  local function urgent(xp)
    me.experience=xp
    return P.emergency_again(b,me,false)
  end
  assert(not urgent(100) and not urgent(120) and urgent(130)==3, 'no change for other builds')
  P.build.credit_route_kills=true
  local function reset() b.data.emergency=nil end
  reset()
  assert(not urgent(100) and not urgent(100))
  assert(not urgent(120) and b.data.emergency.count==1)
  assert(not urgent(120) and urgent(120)==3, 'the original limit applies after the last kill')
  reset()
  assert(not urgent(nil) and not urgent(110) and urgent(120)==3, 'no credit without evidence')
  reset()
  b.data.farm_area=me.area
  assert(not urgent(100) and not urgent(120) and urgent(130)==3, 'no extra attempts at a farm destination')
  reset()
  b.data.farm_area,b.data.boss_supply_stage=37,{}
  assert(not urgent(100) and not urgent(120) and urgent(130)==3, 'no extra attempts while resupplying')
  reset()
  b.data.boss_supply_stage,b.state=nil,'travel'
  assert(not urgent(100) and not urgent(120) and urgent(130)==3, 'an unrelated trip keeps the normal limit')
end
do -- Outside the only admissible context, the arm makes no evidence-binding calls.
  local w,me,boss,c,P=fixture();w:dose(1093);assert(w:allow())
  local d=c.boss_delivery
  P.bot.state='farm'
  local before={}
  for k,v in pairs(w.evidence) do before[k]=v end
  d:observe(me,P.bot)
  assert(not d.context and not d.episode and not d.cast and not d.admission)
  for _=1,3 do
    d:observe(me,P.bot);d:requested(me,nil,nil);d:receipt(me,'done',nil);d:cast_started(me,{})
    assert(not d:allow(me,P.bot,boss,.4,false,false,.5))
  end
  P.bot.state='andariel';P.bot.data.boss_id=nil;d:observe(me,P.bot)
  P.bot.data.boss_id=306;me.area=36;d:observe(me,P.bot)
  for k,v in pairs(w.evidence) do assert(v==before[k],'ineligible context queried '..k) end
  me.area=37;w.active=false;d:observe(me,P.bot)
  for _=1,33 do w:step() end
  w:dose(1094)
  assert(w:allow() and d.episode.onset_id==1094,'the first eligible witnessed onset remains admissible')
end
print('pilot bossdelivery: real receipts, top-ups, control continuity and emergencies passed')
