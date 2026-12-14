-- The real candidate enumerator and authored model, with deterministic game snapshots.
package.path='scripts/?.lua;'..package.path
local saved_policy=policy
dofile('tests/policy_reference.lua')
local combat=require 'lib.combat'
local value=require 'lib.value'
local saved={cast_damage=value.cast_damage,life=value.life,resist=value.resist,monster=value.monster}
-- A volley's paths are left out of these cases (they hang on where each
-- stands, to the subtile): the measured share stands in. The cases at the
-- end put them back.
local bolts=require 'lib.bolts'
local real_volley=bolts.volley
bolts.volley=function() return nil end
value.cast_damage=function(skill,target) return (skill.damage or 0)*(1-(target.resist or 0)/100) end
value.life=function() return 100 end
value.resist=function(target,element) return element=='cold' and target.cold_resist or target.resist or 0 end
value.monster=function() return {cold_effect=-50} end
local function scenario(options)
  local potion_store={}
  store={get=function(k) return potion_store[k] end,set=function(k,v) potion_store[k]=v end}
  options=options or {}
  -- `hit` is every monster's damage per blow; without it they are level-one weaklings.
  value.monster=function() return {cold_effect=options.cold_effect or -50,min_life=100,max_life=100,experience=100,level=1,
    speed=options.speed,run=options.run,attack_min=options.hit,attack_max=options.hit,attack2_min=0,attack2_max=0} end
  local t=10000
  local me={id=100,x=0,y=0,area=2,life=options.life or 100,max_life=100,mana=options.mana or 100,
    max_mana=100,alive=true,stamina=100,max_stamina=100,mode=1,left_skill=0,right_skill=0}
  local enemies=options.enemies or {{x=5,y=0}}
  for i,u in ipairs(enemies) do
    u.id=i; u.type='monster'; u.alive=true; u.owner=-1; u.attackable=true
    u.class_id=1; u.name='test'; u.life_percent=100
  end
  local skills=options.skills or {{name='Charged Bolt',id=38,level=4,mana=10,usable=true,damage=20}}
  local calls={casts=0,moves=0,searches=0}
  charon={game_id=function() return 1 end,now=function() return t end,frame=function() return t end}
  game={me=function() return me end,units=function(kind) return kind=='monster' and enemies or {} end,
    unit=function(_,id) return enemies[id] end,skills=function() return skills end,
    state=function(_,id,state) -- (11, cold: the one state these cases set)
      return state==11 and (type(options.chilled)=='table' and options.chilled[id] or options.chilled==true) or false
    end,
    difficulty_info=function() return {static_field_min=0} end,
    items=function() return options.items or {} end,
    attack_damage=function() return {min=12,max=12} end}
  act={ready=function() return true end,select_skill=function(_,id)
    calls.skill=id; return not options.selection_refused end,
    cast_at=function(hand,target,standstill)
      calls.casts=calls.casts+1; calls.hand,calls.standstill=hand,standstill
      if options.cast_refused then return false end
      return {started=true}
    end,
    cast=function()
      calls.casts=calls.casts+1
      if options.cast_refused then return false end
      return {started=true}
    end,
    move=function() calls.moves=calls.moves+1; return not options.move_refused end}
  map={line_of_sight=function() return not options.blocked end,
    hazard_clear=function() return not options.fire end,
    safe_spot=function(o)
      calls.searches=calls.searches+1
      if options.spot then return options.spot end
      return {found=false,path={},danger_here=options.danger or 0,danger_there=0,
        missile_here=options.incoming or 0,open_sectors=8,hazard_here=0,hazard_there=0}
    end}
  local c=combat.new(options.build or {range=7,element='lightning'})
  c.melee_ok=options.melee
  c.target_id=1
  c.target_progress=t
  c:observe_missiles(me)
  return c,me,enemies,calls,function(delta) t=t+delta end
end
local function selected(c,me,target,global)
  local actions,rows=c.neural:candidates(c,me,target,global)
  local i=c.neural:rank(actions,rows)
  return actions[i],actions,rows
end
local function feature(c,row,name) return c.neural.scorer:get(row,name) end
do
  local native,cells=policy.bolt_aim,policy.bolt_aim_cells
  for _,sample in ipairs{{true},{false},{true,2},{false,3},{true,1}} do
    local clear,width=sample[1],sample[2]
    local c,me,enemies,calls=scenario{enemies={{x=3,y=0}},build={range=7,element='lightning',ground_bolt=true,
      cell_bolt=width~=nil}}
    enemies[1].size_x=width
    local decision=c.neural:decide(c,me,enemies[1],false)
    assert(decision.action.name=='Charged Bolt')
    local point
    local function choose(from,targets,count,closing)
      assert(from==me and targets[1]==enemies[1] and count==6 and closing)
      return {x=5,y=1,primary=4,others=0,direct_primary=2,direct_others=0}
    end
    local function unexpected() error('wrong Charged Bolt geometry') end
    local sized=width==2 or width==3
    policy.bolt_aim=sized and unexpected or choose
    policy.bolt_aim_cells=sized and choose or unexpected
    map.line_of_sight=function(_,_,x,y) return clear or x~=5 or y~=1 end
    act.cast=function(hand,x,y) assert(hand=='right' and x==5 and y==1); point=true; return {started=true} end
    assert(c.neural:execute(c,me,enemies[1],decision))
    assert((point or false)==clear and calls.casts==(clear and 0 or 1),'blocked ground clicks retain the unit cast')
    policy.bolt_aim,policy.bolt_aim_cells=native,cells
  end
end
do
  local aim,intercept=policy.bolt_aim,policy.bolt_intercept
  for _,case in ipairs{'moving','hold','stale','blocked','budget','unknown'} do
    local c,me,units,calls=scenario{enemies={{x=3,y=0}},build={range=7,element='lightning',
      ground_bolt=true,intercept_bolt=true}}
    local target=units[1]
    target.mode,target.size_x=case=='hold' and 3 or 2,case=='unknown' and 1 or 2
    local decision=c.neural:decide(c,me,target,false)
    assert(decision.action.name=='Charged Bolt')
    game.cast_animation=function(id)
      assert(id==38)
      return {client_passes=13,speed256=256,markers={{kind=1,frame=7}}}
    end
    game.monster_motion=function(id,count)
      assert(case~='hold' and case~='unknown' and count==3 and id==1)
      return {active=true,id=1,class_id=1,game_id=1,area=2,mode=2,x=3,y=0,
        frame=charon.frame()-(case=='stale' and 1 or 0),step_scale=1024,velocity=1024,
        direction_x4096=-4096,direction_y4096=0,points={{x=1,y=0}}}
    end
    local ground,chosen=false,0
    policy.bolt_aim=function()
      assert(case=='stale' or case=='unknown')
      chosen=chosen+1
    end
    policy.bolt_intercept=function(from,targets,n,course)
      chosen=chosen+1
      assert(from==me and targets[1]==target and n==6 and course.release==7)
      assert(course.dy==0 and course.dx==(case=='hold' and 0 or -0.25))
      assert(case=='hold' or course.points[1].x==1)
      if case=='budget' then return nil,'budget' end
      return {x=5,y=1,primary=4,others=0,direct_primary=2,direct_others=0}
    end
    act.cast=function(hand,x,y) assert(hand=='right' and x==5 and y==1);ground=true;return {started=true} end
    map.line_of_sight=function(_,_,x,y) return case~='blocked' or x~=5 or y~=1 end
    assert(c.neural:execute(c,me,target,decision))
    assert(chosen==1 and calls.moves==0)
    assert(ground==(case=='moving' or case=='hold') and calls.casts==(ground and 0 or 1))
  end
  policy.bolt_aim,policy.bolt_intercept=aim,intercept
end
do
  local c,me,enemies=scenario{enemies={{x=-4.5,y=0}},speed=9}
  local u,h=enemies[1],{x=2,y=0}
  me.mode=3
  assert(c.neural.outruns(me,u,h) and not c.neural.outruns(me,u,{x=0,y=-2}))
  assert(not c.neural.outruns(me,u,{x=-2,y=0}))
  me.mode=2
  assert(not c.neural.outruns(me,u,h),'walking cannot open the same gap')
  me.mode,u.enchants=3,{6}
  assert(not c.neural.outruns(me,u,h),'Extra Fast matters in pursuit')
  u.enchants,u.ranged=nil,true
  assert(not c.neural.outruns(me,u,h))
  u.ranged,u.x,u.y=false,0,9
  assert(c.neural.outruns(me,u,h),'a lateral pack outside its interception cone cannot catch her')
  u.x=8
  assert(not c.neural.outruns(me,u,h),'crossing the cone can put a lateral pack in contact')
  assert(not c.neural.outruns(me,u,{x=0,y=0}))
end
do
  local c,me,enemies,_,advance=scenario{enemies={{x=4.5,y=0}}}
  local find,seen=map.safe_spot,{}
  map.safe_spot=function(o) seen[#seen+1]=o; return find(o) end
  c.route_goal={x=7.5,y=3.5}
  c.neural:routes(c,me,enemies[1],6)
  assert(#seen>0)
  for _,o in ipairs(seen) do assert(o.progress_goal==c.route_goal and o.heading_weight>0 and not o.heading) end
  advance(1000)
  local heading={x=1,y=0}
  c.neural:routes(c,me,nil,nil,heading)
  assert(seen[#seen].heading==heading and not seen[#seen].progress_goal,'the live dodge direction takes priority')
end
do
  local stamina=require 'lib.stamina'
  local c,me,enemies=scenario{enemies={{x=4.5,y=0}}}
  local find,pace=map.safe_spot
  map.safe_spot=function(options) pace=options.pace; return find(options) end
  assert(not stamina.walk(me))
  me.stamina=19
  c.neural:candidates(c,me,enemies[1],false)
  assert(pace==9.4 and not stamina.walking(), 'the first walking leg is priced without committing the gait')
  assert(stamina.walk(me))
  me.stamina=61
  c.neural:candidates(c,me,enemies[1],false)
  assert(pace==14.1 and stamina.walking(), 'the first running leg is priced without committing the gait')
  assert(not stamina.walk(me))
end

do
  local function check(actual,expected)
    assert(math.abs(actual-expected)<1e-8,string.format('castclock: %.9f ~= %.9f',actual,expected))
  end
  local function rows(c,me,target,global)
    local actions,features=c.neural:candidates(c,me,target,global)
    local by_name={}
    for i,a in ipairs(actions) do by_name[a.name]={action=a,tempo=feature(c,features[i],'tempo')} end
    return by_name
  end
  local build={range=7,element='lightning',cast_clock=true}
  local skills={
    {name='Fire Bolt',id=36,level=1,mana=5,usable=true,damage=40},
    {name='Ice Bolt',id=39,level=1,mana=5,usable=true,damage=50},
  }
  local approach={found=true,x=3,y=0,path={{x=3,y=0}},danger_here=0,danger_there=0,hazard_there=0}
  local c,me,targets,calls=scenario{build=build,skills=skills,spot=approach}
  local reads,passes=0,10
  game.cast_animation=function(id,owner)
    assert(id==36 and (owner==nil or owner==-1),'only supported natural player skills are queried')
    reads=reads+1
    return passes and {client_passes=passes}
  end
  rows(c,me,targets[1],true)
  assert(reads==0,'a global movement-only check must not read cast animations')

  local timed=rows(c,me,targets[1])
  assert(reads==1 and calls.casts==0 and calls.moves==0)
  check(timed['Fire Bolt'].action.seconds,0.4)
  check(timed['Fire Bolt'].tempo,1)
  check(timed['Ice Bolt'].action.seconds,0.55)
  check(timed['Ice Bolt'].tempo,50/0.55/(40/0.4))
  check(timed.approach.tempo,1-timed.approach.action.seconds/3)

  passes=20
  local slower=rows(c,me,targets[1])
  assert(reads==2,'a new decision must observe changed cast timing even in the same frame')
  check(slower['Fire Bolt'].action.seconds,0.8)
  check(slower['Ice Bolt'].tempo,1)
  check(slower.approach.tempo,1-slower.approach.action.seconds/3)

  passes=nil
  local unavailable=rows(c,me,targets[1])
  assert(reads==3,'cache an unavailable result for the whole decision')
  check(unavailable['Fire Bolt'].action.seconds,0.55)
  local wall=9
  c.neural.forecast_deadline=10
  charon.wall=function() return wall end
  game.cast_animation=function() reads=reads+1; wall=10; return {client_passes=10} end
  local late=rows(c,me,targets[1])
  assert(reads==4,'one lookup may cross the immediate deadline')
  check(late['Fire Bolt'].action.seconds,0.55)
  rows(c,me,targets[1])
  assert(reads==4,'a decision past its immediate deadline must skip the lookup')
  c.build={range=7,element='lightning'}
  c.neural.forecast_deadline=nil
  rows(c,me,targets[1])
  assert(reads==4,'the incumbent must never query cast animations')

  c,me,targets=scenario{build=build,skills={},melee=true,enemies={{x=2,y=0}},hit=4}
  game.cast_animation=function() error('pure melee must not query cast animations') end
  check(rows(c,me,targets[1]).melee.action.seconds,0.7)

  c,me,targets=scenario{build=build,hit=4,enemies={{x=3,y=0,boss=true}},skills={
    {name='Fire Bolt',id=36,level=1,mana=5,usable=true,damage=15},
    {name='Static Field',id=42,level=1,mana=5,usable=true},
    {name='Frost Nova',id=44,level=1,mana=5,usable=true},
  }}
  local counts={}
  game.cast_animation=function(id)
    counts[id]=(counts[id] or 0)+1
    return {client_passes=id==42 and 20 or 10}
  end
  local duel=rows(c,me,targets[1])
  check(duel['Static Field'].action.seconds,0.8)
  check(duel['Frost Nova'].action.seconds,0.4)
  check(c.neural.stay,1-value.harm(targets[1],me)*(2*0.8+4*0.4)*1.25/me.life)
  assert(counts[36]==1 and counts[42]==1 and counts[44]==1,'outlast and cast rows share the decision reads')

  c,me,targets=scenario{build={range=7,element='lightning',cast_clock=true,trade=true},speed=2,
    enemies={{x=8,y=0}},spot=approach}
  local safe_spot=map.safe_spot
  local search_range,trade_seconds,trade_searches
  trade_searches=0
  map.safe_spot=function(options)
    if options.target then search_range=options.range end
    if options.volley then
      trade_seconds=options.volley.seconds
      trade_searches=trade_searches+1
    end
    return safe_spot(options)
  end
  passes=10
  game.cast_animation=function() return passes and {client_passes=passes} end
  local fanned=rows(c,me,targets[1])
  local walking=fanned.approach.action.seconds
  local landed=5-2*1.17*(walking+0.4)
  local landing=c.neural.volley_landing
  local entry={spread=2.5}
  check(fanned.approach.tempo,landing(entry,landed)/landing(entry,2.5)*(1-walking/3))
  check(search_range,3.5+2*1.17*0.4)
  check(trade_seconds,0.4)
  rows(c,me,targets[1])
  assert(trade_searches==1,'reuse trade geometry while the observed cast duration matches')
  passes=nil
  rows(c,me,targets[1])
  assert(trade_searches==2,'an unavailable timing cannot reuse a trade priced with it')
  check(search_range,3.5+2*1.17*0.55)
  check(trade_seconds,0.55)
end
do
  local original_life=value.life
  value.life=function(unit) return unit and unit.fixture_hp or original_life(unit) end
  local function staff_at(x,hp,hit,enabled,skills)
    local c,me,enemies=scenario{build={range=7,whole_staff_swings=enabled},melee=true,hit=hit,mana=0,life=51,skills=skills or {},
      enemies={{x=x,y=0,fixture_hp=hp}}}
    local _,actions=selected(c,me,enemies[1])
    for _,action in ipairs(actions) do
      if action.name=='melee' then
        assert(action.damage==12 and action.seconds==0.7)
        return c.neural.stay,c.neural.stay_mana,value.harm(enemies[1],me)
      end
    end
    error('fixture must admit a basic staff attack')
  end
  local stay,mana,incoming=staff_at(0,100,4,true)
  assert(incoming>0 and mana==0 and math.abs(stay-(1-incoming*9*0.7*1.25/51))<1e-8,
    '100 HP at 12 damage takes nine complete staff swings, priced at 0.7 seconds each')
  for _,enabled in ipairs{false,true} do
    for _,skills in ipairs{{},{{name='Static Field',id=42,level=1,mana=9,usable=true}}} do
      assert(staff_at(0,100,4,enabled,skills)==staff_at(0.01,100,4,enabled,skills),
        'an overlapping monster cannot introduce unavailable Static Field')
    end
  end
  local old=staff_at(0,100,4)
  assert(math.abs(old-(1-incoming*11*0.55*1.25/51))<1e-8,'default estimate uses the original DPS time step')
  local limit,_,at_limit=staff_at(0,360,1,true)
  assert(limit>0 and math.abs(limit-(1-at_limit*30*0.7*1.25/51))<1e-8,
    'the staff cap admits exactly thirty complete hits')
  assert(staff_at(0,362,1,true)==0,'a result requiring a thirty-first hit must fail the standing estimate')
  value.life=original_life
end
do
  local c,me,enemies,calls=scenario{}
  local target=enemies[1]
  local aimed,detours=0,0
  local safe_spot=map.safe_spot
  map.safe_spot=function(options)
    if options.target then aimed=aimed+1 end
    return safe_spot(options)
  end
  c.neural.detour=function() detours=detours+1 end
  c.neural:candidates(c,me,target,true)
  assert(calls.searches==1 and aimed==0 and detours==0,
    'a global dodge with a known monster must only search for escape')
  c.neural:candidates(c,me,target,false)
  assert(aimed==1 and detours==1,
    'the following fight must still plan an approach to that monster')
end
local function names(actions)
  local result={}
  for _,a in ipairs(actions) do result[a.name]=true end
  return result
end
do
  -- The range correction changes a solitary fallback cast at its admission
  -- boundary. A computed volley from the same position supplies its own hits.
  local yield=require 'pilot.volley_yield'
  local function vote(gain)
    local c,me,targets=scenario{enemies={{x=6.5,y=0,ranged=true}}}
    c.neural.volley_landing=yield.landing(c.neural.volley_landing,{range_gain=gain})
    local winner,actions=selected(c,me,targets[1])
    for _,action in ipairs(actions) do
      if action.name=='Charged Bolt' then return winner.name,action.target_damage end
    end
    return winner.name
  end
  local lower,low_damage=vote(-0.045)
  local higher,high_damage=vote(0.045)
  assert(lower~='Charged Bolt' and not low_damage and higher=='Charged Bolt' and high_damage>0)
  local saved=bolts.volley
  bolts.volley=function() return 1,0 end
  local _,exact_low=vote(-0.045)
  local _,exact_high=vote(0.045)
  bolts.volley=saved
  assert(exact_low and exact_low==exact_high)
end
do
  for _,life in ipairs{100,45} do
    for _,melee in ipairs{false,true} do
      for _,incoming in ipairs{0,2} do
        local c,me,enemies,calls=scenario{life=life,incoming=incoming,
          skills=melee and {} or nil,enemies={{x=2,y=0},{x=2,y=1},{x=3,y=0}},danger=7.6}
        c:fight(me,12)
        assert(calls.casts==1 and calls.moves==0,
          'a trapped ready fighter must attack instead of waiting under the same melee or missile exposure')
        assert(calls.hand==(melee and 'left' or 'right') and calls.standstill==not melee,
          'trapped pressure must preserve native melee versus stand-still bolt requests')
      end
    end
  end
  for _,refused in ipairs{false,true} do
    local c,me,enemies,calls,advance=scenario{move_refused=refused,hit=12,
      enemies={{x=2,y=0},{x=2,y=1},{x=3,y=0}},
      spot={found=true,x=-4,y=0,path={{x=-4,y=0}},danger_here=7.6,danger_there=0,
        missile_here=0,open_sectors=2,hazard_there=0}}
    c:fight(me,12)
    assert(calls.moves==1 and calls.casts==0,'a usable escape from a pack that hurts must still beat attacking')
    if refused then
      assert(c.last_action==0 and not c.escape_progress and not c.plan and c.escape_retry_until==10400,
        'native refusal must not claim movement progress or an accepted action')
      advance(40); c:fight(me,12)
      assert(calls.casts==1 and calls.moves==1 and c.last_action==10040 and not c.escape_progress
        and not c.plan and c.escape_retry_until==10400,
        'the refusal cooldown must allow a real attack without inventing escape progress or retrying movement')
    end
  end
  for _,guard in ipairs{'busy','paced','fire','mana','immune'} do
    local enemies={{x=2,y=0},{x=2,y=1},{x=3,y=0}}
    if guard=='immune' then for _,unit in ipairs(enemies) do unit.resist=100 end end
    local c,me,targets,calls=scenario{enemies=enemies,danger=7.6,mana=guard=='mana' and 0 or 100,fire=guard=='fire'}
    if guard=='busy' then act.ready=function() return false end end
    if guard=='paced' then c.last_action=10000 end
    if guard=='fire' then c.ground_hazards={{x=0,y=0,size=1}} end
    c:fight(me,12)
    assert(calls.casts==0 and calls.moves==0,'trapped attack preference must preserve hard constraints: '..guard)
    if guard=='mana' then assert(c.resting,'an unaffordable bolt must still request mana recovery') end
    if guard=='immune' then assert(c.target_id==nil and c.ignored[1]>10000,'spell immunity must still release the target') end
  end
  local builds=require 'lib.builds'
  for _,class in ipairs{'barbarian','amazon','necromancer','paladin','druid','assassin'} do
    local c,me,enemies,calls=scenario{build=builds.for_class(class),skills={},enemies={{x=2,y=0}}}
    assert(c.neural,'all combat constructors must install the neural policy')
    c:fight(me,12)
    assert(calls.casts==1 and calls.hand=='left' and calls.standstill==false and calls.moves==0,
      'non-spell builds retain a normal basic melee attack: '..class)
  end
  for _,case in ipairs{{}, {mana=0}, {unusable=true}, {owner=123}, {level=0}, {blocked=true}, {distance=4.01}} do
    local c,me,enemies,calls=scenario{build=builds.barbarian,mana=case.mana,blocked=case.blocked,
      skills={{name='Bash',id=126,level=case.level or 1,mana=2,usable=not case.unusable,owner=case.owner or -1,damage=4}},
      enemies={{x=case.distance or 2,y=0}}}
    local actions=c.neural:candidates(c,me,enemies[1],false)
    local permitted=not (case.mana or case.unusable or case.owner or case.level or case.blocked or case.distance)
    assert(not not names(actions).Bash==permitted,'Bash must respect innate ownership, level, usability, mana, contact and sight')
    c:fight(me,12)
    if permitted then
      assert(calls.casts==1 and calls.skill==126 and calls.hand=='left' and not calls.standstill,
        'the neural policy must rank and execute usable Bash as a native melee unit action')
    elseif not case.blocked and not case.distance then
      assert(calls.casts==1 and calls.skill~=126 and calls.hand=='left','unavailable Bash must preserve basic melee fallback')
    else
      assert(calls.casts==0,'out-of-contact or obscured melee cannot start an attack')
    end
  end
end

do
  local c,me,enemies,calls=scenario{}
  local plan={neural=true,x=12,y=0,since=9000}
  local away={x=-4,y=0,due=9999}
  local goal={x=0,y=0,target=1,due=9999}
  local nova_at=c.neural.nova_at
  c.plan,c.neural.away,c.neural.aim_goal,c.neural.aimed=plan,away,goal,9000
  local saved_act=act
  act=setmetatable({},{__index=function(_,name) error('decision called act.'..name) end})
  local decision=c.neural:decide(c,me,enemies[1],false)
  act=saved_act
  assert(decision.action and c.plan==plan and c.neural.away==away and c.neural.aim_goal==goal
    and c.neural.aimed==9000 and c.last_action==0 and c.neural.nova_at==nova_at and not c.neural.struck,
    'decision must leave accepted routes and action/cast timers untouched')
  assert(c.neural:execute(c,me,enemies[1],decision) and calls.casts==1 and calls.moves==0,
    'the selected attack must dispatch immediately')
  assert(not c.neural:execute(c,me,enemies[1],decision) and calls.casts==1,
    'a dispatched decision cannot send a second request')

  c,me,enemies,calls=scenario{}
  assert(c.neural:choose(c,me,enemies[1],false) and calls.casts==1 and calls.moves==0
    and calls.skill==38 and c.last_action==10000 and c.misses==1,
    'choose must retain immediate attack behavior and success bookkeeping')

  for _,stale in ipairs{'player','area','time','frame','target','target_type','target_class','target_area','dead'} do
    local advance
    c,me,enemies,calls,advance=scenario{}
    decision=c.neural:decide(c,me,enemies[1],false)
    if stale=='player' then me.id=101
    elseif stale=='area' then me.area=3
    elseif stale=='time' then advance(1)
    elseif stale=='frame' then charon.frame=function() return 10001 end
    elseif stale=='target' then enemies[1].id=2
    elseif stale=='target_type' then enemies[1].type='player'
    elseif stale=='target_class' then enemies[1].class_id=2
    elseif stale=='target_area' then enemies[1].area=3
    else enemies[1].alive=false end
    assert(not c.neural:execute(c,me,enemies[1],decision) and calls.casts==0 and calls.moves==0
      and calls.skill==nil and c.last_action==0,'stale '..stale..' must be rejected before skill selection')
  end

  c,me,enemies,calls=scenario{cast_refused=true}
  nova_at=c.neural.nova_at
  decision=c.neural:decide(c,me,enemies[1],false)
  assert(not c.neural:execute(c,me,enemies[1],decision) and calls.casts==1 and c.last_action==0
    and c.misses==0 and c.neural.nova_at==nova_at and not c.neural.struck and not c.neural.last_family,
    'a refused cast must not start success timers or count damage attempts')
  assert(not c.neural:execute(c,me,enemies[1],decision) and calls.casts==1,
    'a refused request also consumes its decision')

  for _,reason in ipairs{'wait','immune','skip'} do
    c,me,enemies,calls=scenario{mana=reason=='wait' and 0 or 100}
    if reason=='immune' then enemies[1].resist=100 end
    if reason=='skip' then c.target_progress=1; charon.now=function() return 40000 end end
    decision=c.neural:decide(c,me,enemies[1],false)
    assert(not c.neural:execute(c,me,enemies[1],decision) and calls.casts==0 and calls.moves==0
      and calls.skill==nil,'non-action '..reason..' must preserve false return without commands')
  end

  c,me,enemies,calls=scenario{hit=12,enemies={{x=2,y=0},{x=2,y=1},{x=3,y=0}},
    spot={found=true,x=-4,y=0,path={{x=-4,y=0}},danger_here=7.6,danger_there=0,
      missile_here=0,open_sectors=2,hazard_there=0}}
  decision=c.neural:decide(c,me,enemies[1],false)
  assert(decision.action.spot and not c.plan and calls.moves==0,
    'selecting an escape must leave route execution idle')
  assert(c.neural:execute(c,me,enemies[1],decision) and calls.moves==1 and calls.casts==0
    and c.plan and c.plan.neural,'executing the escape must retain native route following')
  assert(not c.neural:execute(c,me,enemies[1],decision) and calls.moves==1,
    'an accepted route decision cannot dispatch twice')

  c,me,enemies,calls=scenario{}
  c.missile_lanes={{x=20,y=0,to_x=22,to_y=0}}
  c.plan,c.neural.away,c.neural.aim_goal,c.neural.aimed=plan,away,goal,9000
  local candidates=c.neural.candidates
  c.neural.candidates=function(self,...)
    local actions,rows,shortage,immune,exposed=candidates(self,...)
    assert(not self.away and not self.aim_goal and self.aimed==10000,
      'preview fixture must exercise real candidate retirement of expired steps')
    return actions,rows,shortage,immune,exposed
  end
  saved_act=act
  act=setmetatable({},{__index=function(_,name) error('preview called act.'..name) end})
  assert(not c.neural:dodge(c,me,enemies[1]),'a retained-target preview should yield to its attack')
  act=saved_act
  assert(c.plan==plan and c.neural.away==away and c.neural.aim_goal==goal and c.neural.aimed==9000
    and calls.moves==0 and calls.casts==0 and c.last_action==0,
    'yielding dodge preview must preserve active execution fields without commands')
end

for _,name in ipairs{'escape','aim','close'} do
  for _,mode in ipairs{'blocker','busy','not ready','move','refused'} do
    local c,me,enemies,calls=scenario{}
    local target=enemies[1]
    local spot={x=-4,y=0,path={{x=-4,y=0}},danger_here=1,danger_there=0}
    local function decision()
      local d=c.neural:decide(c,me,target,false)
      d.action={name=name,family='move',spot=spot,seconds=0.3,away=name=='escape'}
      d.evaluated=false
      return d
    end
    local d=decision()
    c.neural.wait_at,c.neural.wait_target=9000,99
    c.neural.last_family,c.neural.last_target='attack',99
    local interactions=0
    if mode=='blocker' or mode=='busy' or mode=='not ready' then
      c.plan={neural=true,x=spot.x,y=spot.y,path=spot.path,since=10000,issued=true,from=1,why='test'}
    end
    if mode=='blocker' then
      local blocker={id=7,x=-1,y=0,mode=0,operate=5,name='Barrel'}
      game.units=function(kind) return kind=='object' and {blocker} or kind=='monster' and enemies or {} end
      act.interact=function(unit) assert(unit==blocker); interactions=interactions+1 end
      c.escape_progress={x=me.x,y=me.y,at=9000,requested=10000}
    elseif mode=='busy' then c.last_action=10000
    elseif mode=='not ready' then act.ready=function() return false end
    elseif mode=='refused' then act.move=function() calls.moves=calls.moves+1; return false end end
    local owned=c.neural:execute(c,me,target,d)
    assert(owned==(mode~='refused') and interactions==(mode=='blocker' and 1 or 0),
      name..' must preserve tick ownership separately from movement issuance for '..mode)
    if mode=='move' then
      assert(calls.moves==1 and c.neural.last_family=='move' and c.neural.last_target==target.id
        and not c.neural.wait_at and not c.neural.wait_target,'actual movement must update its execution history')
      if name=='escape' then assert(c.neural.away and c.neural.away.x==spot.x)
      elseif name=='aim' then assert(c.neural.aim_goal==spot and spot.target==target.id)
      else assert(c.neural.close_tried and c.neural.close_tried.count==1) end
      local away,goal,tried=c.neural.away,c.neural.aim_goal,c.neural.close_tried
      for _=1,4 do assert(c.neural:execute(c,me,target,decision())) end
      assert(calls.moves==1 and c.neural.away==away and c.neural.aim_goal==goal and c.neural.close_tried==tried
        and (not tried or tried.count==1),'servicing a retained route must not count repeated movement attempts')
    else
      assert(calls.moves==(mode=='refused' and 1 or 0) and not c.neural.away and not c.neural.aim_goal
        and not c.neural.close_tried and c.neural.last_family=='attack' and c.neural.last_target==99
        and c.neural.wait_at==9000 and c.neural.wait_target==99,
        name..' must not credit movement history for '..mode)
      if mode=='blocker' then assert(not c.plan,'the blocker interruption must not restore its cancelled route') end
    end
  end
end

do
  for _,result in ipairs{'started','unconfirmed','nil','unknown','legacy','refused'} do
    for _,kind in ipairs{'ranged','self','dodge'} do
      local c,me,enemies,calls=scenario{}
      local target=enemies[1]
      local decision=c.neural:decide(c,me,target,kind=='dodge')
      decision.evaluated=false
      decision.action={name='Charged Bolt',family='attack',skill={id=38,level=4,damage=20},
        self_cast=kind~='ranged',nova=kind~='ranged'}
      local progress={at=9000}
      c.escape_progress,c.dodge_cast=progress,false
      c.neural.strike,c.neural.struck=true,8000
      c.neural.last_family,c.neural.last_target='move',99
      c.neural.wait_at,c.neural.wait_target=9000,99
      c.neural.nova_at,c.neural.aimed,c.neural.shot_at=7000,6000,99
      local function cast()
        calls.casts=calls.casts+1
        if result=='started' then return {started=true}
        elseif result=='unconfirmed' then return {started=false}
        elseif result=='unknown' then return {}
        elseif result=='legacy' then return true
        elseif result=='refused' then return false end
      end
      act.cast,act.cast_at=cast,cast
      local logs,old_print={},print
      print=function(line) logs[#logs+1]=line end
      local owns=c.neural:execute(c,me,target,decision)
      print=old_print
      assert(owns==(result~='refused') and calls.casts==1,
        'only native pre-send refusal releases the tick: '..result..' '..kind)
      assert(not c.neural:execute(c,me,target,decision) and calls.casts==1,
        'every dispatched receipt consumes its decision: '..result..' '..kind)
      if result=='started' then
        assert(c.last_action==10000 and not c.escape_progress and c.neural.last_family=='attack'
          and c.neural.last_target==target.id and not c.neural.wait_at and not c.neural.wait_target,
          'a confirmed start commits cast history')
        assert(c.neural.struck==(kind=='dodge' and 8000 or 10000)
          and c.dodge_cast==(kind=='dodge') and c.neural.nova_at==(kind=='ranged' and 7000 or 10000),
          'confirmed self casts commit nova and strike history in their owning context')
        assert(c.misses==(kind=='ranged' and 1 or 0)
          and c.neural.aimed==(kind~='ranged' and 6000 or nil)
          and c.neural.shot_at==(kind=='ranged' and target.id or 99) and #logs==(kind=='ranged' and 1 or 0),
          'only confirmed ranged starts count and log shots')
      else
        assert(c.last_action==0 and c.escape_progress==progress and not c.dodge_cast
          and c.neural.struck==8000 and c.neural.last_family=='move' and c.neural.last_target==99
          and c.neural.wait_at==9000 and c.neural.wait_target==99 and c.neural.nova_at==7000
          and c.misses==0 and c.neural.aimed==6000 and c.neural.shot_at==99 and #logs==0,
          'an unconfirmed or refused cast cannot commit success bookkeeping: '..result..' '..kind)
      end
    end
  end

  for _,started in ipairs{false,true} do
    local c,me,enemies,calls=scenario{skills={
      {name='Frost Nova',id=44,level=1,mana=9,usable=true,damage=10}},enemies={{x=2,y=0}}}
    c.missile_lanes={{x=6,y=0,to_x=0,to_y=0}}
    local rank=c.neural.rank
    c.neural.rank=function(self,actions,rows)
      for index,a in ipairs(actions) do if a.name=='Frost Nova' then return index,{} end end
      return rank(self,actions,rows)
    end
    act.cast=function() calls.casts=calls.casts+1; return {started=started} end
    if not c:dodge(me,enemies[1]) then c:fight(me,12) end
    assert(calls.casts==1 and calls.moves==0 and not not c.dodge_cast==started,
      'a dispatched global dodge cast owns the tick without a second combat command')
  end
end

do
  local weights=require 'lib.combat_weights'
  for slot,old_name in pairs({[4]='danger_after',[12]='resource_shortage'}) do
    local expected=weights.features[slot]
    weights.features[slot]=old_name
    local ok,message=pcall(require('lib.neural_combat').new)
    weights.features[slot]=expected
    assert(not ok and tostring(message):find('feature',1,true),'old same-shaped weights must fail clearly')
  end
end

do
  local function retreat_case(options)
    options=options or {}
    options.enemies=options.enemies or {{x=4,y=0}}
    options.hit=80 -- one blow from this target is most of our life: kiting it is worthwhile
    options.skills={{name='Charged Bolt',id=38,level=4,mana=10,usable=true,damage=20},
      {name='Frost Nova',id=44,level=1,mana=9,usable=not options.nova_unusable,damage=2}}
    options.spot={found=true,x=-4,y=0,path={{x=-4,y=0}},danger_here=2,danger_there=0,
      missile_here=options.incoming or 0,missile_there=0,open_sectors=6,hazard_there=0}
    return scenario(options)
  end
  local c,me,enemies,calls,advance=retreat_case()
  local actions,rows=c.neural:candidates(c,me,enemies[1],false)
  local eligible,eligible_rows={},{}
  for i,a in ipairs(actions) do
    if not a.kite_only then eligible[#eligible+1],eligible_rows[#eligible_rows+1]=a,rows[i] end
  end
  -- What a chill spares her is in Frost Nova's own row now, and it stands in
  -- the first ranking with the rest: against a target that hits this hard it
  -- is cast before anything else, a step away included.
  local baseline=policy.rank(c.neural.model,eligible_rows)
  assert(eligible[baseline].name=='Frost Nova','what hits this hard is chilled first, on what the chill spares her')
  for i,row in ipairs(rows) do
    assert(feature(c,row,'target_chill')==1 and feature(c,row,'kite_intent')==0,
      'baseline exposes a reachable unchilled target without kite intent')
    assert((feature(c,row,'relief')>0.03)==(actions[i].name=='Frost Nova'),'only the chill is credited with what it spares her')
  end
  assert(actions[c.neural:rank(actions,rows)].name=='Frost Nova','an unchilled target must be chilled before an intended kite')
  c.neural:fight(c,me,enemies[1])
  assert(calls.casts==1 and calls.moves==0 and calls.skill==44,'runtime execution must use the two-pass chill setup decision')
  local kite,during_cooldown=selected(c,me,enemies[1])
  assert(kite.name=='escape' and not names(during_cooldown)['Frost Nova'],
    'an accepted Nova owns its real cooldown and lets the intended kite proceed')
  advance(1200)
  game.state=function(_,id,state) return id==enemies[1].id and state==11 end
  local action,_,chilled_rows=selected(c,me,enemies[1])
  local _,chilled_actions=selected(c,me,enemies[1])
  assert(action.name~='Frost Nova' and not names(chilled_actions)['Frost Nova']
    and feature(c,chilled_rows[1],'target_chill')==0,'a chilled primary must not receive another chill setup')
  for _,case in ipairs{
    {mana=8}, {nova_unusable=true}, {enemies={{x=4,y=0,cold_resist=100}},invalid_primary=true},
    {cold_effect=0,invalid_primary=true}, {enemies={{x=7.1,y=0}},invalid_primary=true},
    {incoming=2},
  } do
    local fighter,player,targets=retreat_case(case)
    local decision,_,features=selected(fighter,player,targets[1])
    assert(decision.name=='escape',
      'unavailable, ineffective, unreachable or missile-inhibited chill must preserve escape, got '..decision.name)
    if case.invalid_primary then
      assert(feature(fighter,features[1],'target_chill')==0,
        'immune, unchillable or distant targets must not receive the setup feature')
    end
  end
  do -- A target behind a wall neither threatens us nor qualifies for a chill setup.
    local fighter,player,targets=retreat_case{blocked=true}
    local decision,_,features=selected(fighter,player,targets[1])
    assert(decision.name=='wait' and feature(fighter,features[1],'target_chill')==0
      and feature(fighter,features[1],'lethality_after')==0,'an unseen monster must not trigger kiting or a setup')
  end
  -- Chilling the primary must not discard a useful defensive AoE for other hostiles.
  c,me,enemies=retreat_case{chilled={[1]=true},life=50,
    enemies={{x=3,y=0},{x=2,y=1},{x=3,y=1}}}
  local eligible=c.neural:candidates(c,me,enemies[1],false)
  assert(names(eligible)['Frost Nova'],'unchilled nearby enemies must retain defensive Nova after the primary is chilled')
end

do
  -- Live range gap: no cast yet, no useful approach cell, only a harmless retreat.
  local c,me,enemies=scenario{enemies={{x=7.2,y=0}},skills={
    {name='Fire Bolt',id=36,level=1,mana=2,usable=true,damage=4}},
    spot={found=true,x=-2,y=0,path={{x=-2,y=0}},danger_here=.2,danger_there=.05,
      missile_here=0,open_sectors=8,hazard_there=0}}
  assert(selected(c,me,enemies[1]).name=='wait',
    'a safe range gap must not bounce away simply because waiting had a penalty')
end
do
  local c,me,enemies=scenario{skills={
    {name='Charged Bolt',id=38,level=4,mana=10,usable=true,damage=20},
    {name='Fire Bolt',id=36,level=1,mana=2,usable=true,damage=10}}}
  assert(selected(c,me,enemies[1]).name=='Charged Bolt','best damage per cast should win')
end
do
  -- A portal return can leave a live, selectable monster at zero client life.
  -- The boss was still charging the player in the recorded encounter.
  local c,me,enemies,calls=scenario{enemies={{x=3,y=0}},skills={
    {name='Charged Bolt',id=38,level=5,mana=5,usable=true,damage=2.5},
    {name='Static Field',id=42,level=1,mana=9,usable=true}}}
  local u=enemies[1]
  u.class_id,u.life,u.max_life,u.life_percent=156,0,32768,0
  local action,actions=selected(c,me,u)
  assert(action.name=='Charged Bolt' and action.target_damage==1,
    'zero life on a live target must still admit a direct finisher')
  assert(not names(actions)['Static Field'],'no proportional damage can be inferred at zero')
  local decision=c.neural:decide(c,me,u,false)
  assert(c.neural:execute(c,me,u,decision) and calls.casts==1 and calls.moves==0)
  u.life,u.life_percent=128,100*128/32768
  assert(selected(c,me,u).target_damage==100*128/32768,'preserve a positive fraction below one HP')
  u.life,u.life_percent=0,0
  u.resist=100
  local _,immune=selected(c,me,u)
  assert(not names(immune)['Charged Bolt'],'the life estimate must not imply a damage floor')
end
do
  local c,me,enemies,calls=scenario{skills={
    {name='Charged Bolt',id=38,level=4,mana=10,usable=true,damage=20},
    {name='Frost Nova',id=44,level=1,mana=9,usable=true,damage=2}},enemies={{x=5,y=0,unique=true}}}
  local action,actions=selected(c,me,enemies[1])
  assert(names(actions)['Frost Nova'] and action.name=='Charged Bolt',
    'an elite that cannot hurt us is shot; control is offered but not worth the cast')
end
do
  local c,me,enemies=scenario{mana=3,skills={
    {name='Charged Bolt',id=38,level=4,mana=10,usable=true,damage=20},
    {name='Fire Bolt',id=36,level=1,mana=2,usable=true,damage=1}}}
  local _,actions=selected(c,me,enemies[1])
  assert(not names(actions)['Fire Bolt'],'mana shortage must not promote the weak backup')
  assert(c.neural:fight(c,me,enemies[1])=='resting')
end
do
  local c,me,enemies=scenario{enemies={{x=2,y=0,resist=100}}}
  c.neural:fight(c,me,enemies[1])
  assert(not c.resting and c.target_id==nil and c.ignored[1]>10000,'immunity must release the target')
end
for _,life in ipairs{100,30} do
  local c,me,enemies=scenario{life=life,hit=12,enemies={{x=2,y=0},{x=2,y=1},{x=3,y=0}},
    spot={found=true,x=-4,y=0,path={{x=-4,y=0}},danger_here=7,danger_there=0,
      missile_here=0,open_sectors=2,hazard_there=0}}
  assert(selected(c,me,enemies[1]).name=='escape','a pack that hurts must favor a safe native route')
end
do -- no step back from what costs her next to nothing where it stands
  local spot={found=true,x=-4,y=0,path={{x=-4,y=0}},danger_here=0,danger_there=0,missile_here=0,open_sectors=8,hazard_there=0}
  local c,me,enemies=scenario{hit=1,speed=3,run=3,enemies={{x=4.5,y=0}},spot=spot}
  map.walkable=function() return true end
  map.line_clear=function() return true end
  local _,actions=selected(c,me,enemies[1])
  for _,action in ipairs(actions) do assert(action.name~='kite','a weak, slow monster 4.5 off is not stepped back from') end
  c,me,enemies=scenario{hit=30,speed=3,run=3,enemies={{x=4.5,y=0}},spot=spot}
  map.walkable=function() return true end
  map.line_clear=function() return true end
  _,actions=selected(c,me,enemies[1])
  local kites=0
  for _,action in ipairs(actions) do kites=kites+(action.name=='kite' and 1 or 0) end
  assert(kites==1,'one that hits hard is')
end
do -- a step away, once begun, is finished before she attacks again
  local c,me,enemies,calls,advance=scenario{life=100,hit=12,enemies={{x=2,y=0},{x=2,y=1},{x=3,y=0}},
    spot={found=true,x=-4,y=0,path={{x=-4,y=0}},danger_here=7,danger_there=0,
      missile_here=0,open_sectors=2,hazard_there=0}}
  assert(c.neural:fight(c,me,enemies[1])=='fighting' and calls.moves==1 and c.neural.away,'the step is begun')
  advance(160)
  local _,actions=selected(c,me,enemies[1])
  for _,action in ipairs(actions) do assert(not action.attack,'no cast and no blow until it is made, got '..action.name) end
  advance(700)
  _,actions=selected(c,me,enemies[1])
  local attacks=0
  for _,action in ipairs(actions) do attacks=attacks+(action.attack and 1 or 0) end
  assert(attacks>0 and not c.neural.away,'after as long as the step takes she may attack again')
end
for _,life in ipairs{100,70} do
  -- (A blow of 1 each: with no table to read a monster is taken to do 1.75 a second.)
  local c,me,enemies=scenario{life=life,hit=1,enemies={{x=2,y=0},{x=2,y=1},{x=3,y=0}},
    spot={found=true,x=-4,y=0,path={{x=-4,y=0}},danger_here=7,danger_there=0,
      missile_here=0,open_sectors=2,hazard_there=0}}
  assert(selected(c,me,enemies[1]).name=='Charged Bolt','weak monsters in our face are shot, not fled from')
end
do
  local c,me,enemies=scenario{life=50,hit=10,enemies={{x=2,y=0},{x=2,y=1},{x=3,y=0}},
    skills={{name='Charged Bolt',id=38,level=4,mana=10,usable=true,damage=20},
      {name='Frost Nova',id=44,level=1,mana=9,usable=true,damage=2}},
    spot={found=false,path={},danger_here=7,danger_there=7,
      missile_here=0,open_sectors=2,hazard_there=0}}
  local action,actions=selected(c,me,enemies[1])
  assert(names(actions)['Frost Nova'] and action.attack,
    'a trapped caster keeps attacking the surrounding pack instead of waiting for more hits')
end
do
  local c,me,enemies=scenario{skills={},enemies={{x=2,y=0}},
    spot={found=true,x=-4,y=0,path={{x=-4,y=0}},danger_here=3,danger_there=0,
      missile_here=0,open_sectors=6,hazard_there=0}}
  assert(selected(c,me,enemies[1]).name=='melee','healthy untrained melee should fight isolated ordinary enemies')
end
do
  local c,me,enemies,calls=scenario{fire=true}
  c.ground_hazards={{x=0,y=0,size=2}}
  c.neural:fight(c,me,enemies[1])
  assert(calls.casts==0,'known ground fire prohibits starting attacks')
end
do
  local c,me,enemies=scenario{blocked=true}
  local _,actions=selected(c,me,enemies[1])
  assert(not names(actions)['Charged Bolt'],'a unit attack needs confirmed line of sight')
  enemies[1].x=10
  local _,far=selected(c,me,enemies[1])
  assert(not names(far)['Charged Bolt'],'bolts cannot be started outside usable range')
end
do
  local c,me,enemies=scenario{}
  local _,actions=selected(c,me,enemies[1],true)
  local available=names(actions)
  assert(not available['Charged Bolt'] and not available.approach and not available['Static Field'],
    'travel arbitration cannot start offensive attacks or off-route approaches')
end
do
  local c,me,enemies,calls=scenario{move_refused=true,hit=12,enemies={{x=2,y=0},{x=2,y=1},{x=3,y=0}},
    spot={found=true,x=-4,y=0,path={{x=-4,y=0}},danger_here=7,danger_there=0,
      missile_here=0,open_sectors=2,hazard_there=0}}
  c.neural:fight(c,me,enemies[1])
  assert(calls.moves==1 and c.last_action==0 and c.plan==nil and c.escape_retry_until>10000,
    'refused movement must retain shared refusal semantics')
end
do
  local c,me,enemies,calls=scenario{cast_refused=true,skills={
    {name='Frost Nova',id=44,level=1,mana=9,usable=true,damage=2}},enemies={{x=5,y=0,unique=true}}}
  c.neural:fight(c,me,enemies[1])
  assert(calls.casts==1 and c.neural.nova_at<0 and c.last_action==0,'refused casts do not consume cooldown')
end
do
  local c,me,enemies=scenario{selection_refused=true}
  assert(not pcall(c.neural.fight,c.neural,c,me,enemies[1]),'skill-selection refusal must surface')
end
do
  local c,me,enemies,calls,advance=scenario{}
  selected(c,me,enemies[1]); selected(c,me,enemies[1])
  assert(calls.searches==2,'short native candidate searches are cached within a tick')
  advance(120); selected(c,me,enemies[1])
  assert(calls.searches==4,'native search budget renews once after 120 ms')
end
do
  local c,me,enemies=scenario{mana=0,melee=true,enemies={{x=6,y=0}},
    spot={found=true,x=4,y=0,path={{x=4,y=0}},danger_here=0,danger_there=0,
      missile_here=0,open_sectors=8,hazard_there=0}}
  local seen_range
  local original=map.safe_spot
  map.safe_spot=function(options)
    if options.target then seen_range=options.range end
    return original(options)
  end
  assert(selected(c,me,enemies[1]).name=='approach' and seen_range==2.25,
    'mana-starved melee fallback must approach into usable melee range')
end
do
  -- Live Gargantuan Beast contact: the adjacent ground corner was repeatedly refused.
  local c,me,enemies,calls=scenario{mana=0,melee=true,move_refused=true,
    enemies={{x=7599.5,y=5101.5}},spot={found=true,x=7600,y=5102,
      path={{x=7599,y=5103},{x=7600,y=5102}},danger_here=1,danger_there=1,
      missile_here=0,open_sectors=8,hazard_there=0}}
  me.x,me.y=7599.5,5104.5
  game.attack_damage=function() return {min=3,max=3} end
  c.neural:fight(c,me,enemies[1])
  assert(calls.casts==1 and calls.hand=='left' and calls.standstill==false and calls.moves==0,
    'contact melee must beat closing a tiny deficit through a refused ground corner')
end
do
  local c,me,enemies=scenario{}
  c.resting=true
  c.neural:choose(c,me,enemies[1],true)
  assert(c.resting,'global arbitration must preserve mana-resting state')
end
do
  local c,me,enemies=scenario{enemies={{x=12,y=0},{x=3,y=0},{x=4,y=0}},skills={
    {name='Charged Bolt',id=38,level=4,mana=10,usable=true,damage=20},
    {name='Static Field',id=42,level=1,mana=10,usable=true,damage=0}}}
  local _,actions,rows=selected(c,me,enemies[1])
  for i,a in ipairs(actions) do
    if a.name=='Static Field' then
      assert(feature(c,rows[i],'tempo')>0 and feature(c,rows[i],'finish')==0,
        'aggregate AoE damage cannot imply finishing an out-of-range target')
    end
  end
end
do
  local c,me,enemies=scenario{hit=12,enemies={{x=2,y=0},{x=2,y=1},{x=3,y=0}},
    spot={found=true,x=-4,y=0,path={{x=-4,y=0}},danger_here=7,danger_there=0,
      missile_here=0,open_sectors=2,hazard_there=0}}
  c.neural.wait_at,c.neural.wait_target=5000,1
  c.neural:fight(c,me,enemies[1])
  assert(c.neural.wait_at==nil,'accepted tactical movement resets nonproductive waiting')
end
do
  local c,me,enemies,calls=scenario{mana=0,melee=true,enemies={{x=2,y=0}}}
  assert(c.neural:fight(c,me,enemies[1])=='fighting' and calls.casts==1 and not c.resting,
    'permitted melee fallback must not request a mana-resting town trip')
  assert(not c:out_of_mana(),'accepted fallback melee must keep campaign recovery inactive')
end
do
  local c,me,enemies,calls,advance=scenario{skills={
    {name='Frost Nova',id=44,level=1,mana=9,usable=true,damage=2}},enemies={{x=5,y=0,unique=true}}}
  c.missile_lanes={{x=20,y=0,to_x=22,to_y=0}}
  assert(c:dodge(me,enemies[1]) and c.dodge_cast and calls.casts==1)
  act.ready=function() return false end
  advance(40)
  assert(c:dodge(me,enemies[1]),'global defensive cast owns the tick through its busy animation')
  act.ready=function() return true end
  advance(80)
  assert(not c:dodge(me,enemies[1]) and not c.dodge_cast,'ready travel resumes after defensive cast')
end
do
  local c,me,enemies,calls=scenario{}
  selected(c,me,enemies[1],true)
  selected(c,me,enemies[1],false)
  selected(c,me,enemies[1],true)
  selected(c,me,enemies[1],false)
  assert(calls.searches==2,'global and fight arbitration must share the native escape query')
end
do
  -- (From 3.2 subtiles: from 5, where a third less of the volley lands, the step closer is taken first,
  -- and from 3.5 as well since her steps are reckoned at the pace she runs, 14.1 subtiles a second, not at 6.)
  local c,me,enemies,_,advance=scenario{enemies={{x=3.2,y=0}},
    spot={found=true,x=1,y=0,path={{x=1,y=0}},danger_here=0,danger_there=0,
      missile_here=0,open_sectors=8,hazard_there=0}}
  assert(selected(c,me,enemies[1]).name=='Charged Bolt','working bolts should keep their casting window, got '
    ..selected(c,me,enemies[1]).name)
  local _,_,working_rows=selected(c,me,enemies[1])
  assert(feature(c,working_rows[1],'kite_intent')==0,'a productive attack must not arm kite intent')
  c.misses=3
  local range
  local original=map.safe_spot
  map.safe_spot=function(options) if options.target then range=options.range end; return original(options) end
  advance(120) -- the next native search
  assert(selected(c,me,enemies[1]).name=='approach' and range==2.5,
    'repeated misses must discount the volley here and close to where it connects')
end
do
  -- Out of range, a spot beside what would take a third of our life is
  -- traded for one where the farthest bolts reach.
  local ranges
  local function spots(options)
    if options.target then
      ranges[#ranges+1]=options.range
      local x=15-options.range
      return {found=true,x=x,y=0,path={{x=x,y=0}},danger_here=0,danger_there=0,
        missile_here=0,missile_there=0,open_sectors=8,hazard_there=0}
    end
    return {found=false,path={},danger_here=0,missile_here=0,open_sectors=8}
  end
  local c,me,enemies=scenario{hit=20,enemies={{x=15,y=0}}}
  ranges={}; map.safe_spot=spots
  local a=selected(c,me,enemies[1])
  -- The near spot is where a closing monster walks into most of the volley
  -- (SURE, 0.6) in the time the cast takes (four subtiles a second, 0.55 s).
  local near=2.5/0.6+4*0.55
  assert(math.abs(ranges[1]-near)<1e-9 and ranges[2]==9.5 and a.name=='approach' and a.spot.x==5.5,
    'a target beyond the bolts whose side is dangerous is approached to casting range, got '..a.name)
  c,me,enemies=scenario{hit=1,enemies={{x=15,y=0}}}
  ranges={}; map.safe_spot=spots
  a=selected(c,me,enemies[1])
  assert(#ranges==1 and a.name=='approach' and math.abs(a.spot.x-(15-near))<1e-9,
    'a harmless one is walked up to as before, got '..a.name)
end
do
  local c,me,enemies,calls=scenario{enemies={{x=8,y=0}},
    spot={found=true,x=-4,y=0,path={{x=-4,y=0}},danger_here=1,danger_there=0,
      missile_here=0,missile_there=0,open_sectors=8,hazard_there=0}}
  c.missile_lanes={{x=20,y=0,to_x=22,to_y=0}}
  local plan={neural=true,why='neural approach'}
  c.plan=plan
  assert(not c:dodge(me,enemies[1]) and calls.moves==0 and c.plan==plan,
    'distant harmless flight must not trigger global retreats or cancel combat approaches')
end
do
  -- Engaged, the step out of a lane is the fight's to take or leave: the
  -- missile check takes the tick only when the fight itself would step away.
  local spot={found=true,x=-1,y=0,path={{x=-1,y=0}},danger_here=7,danger_there=6.9,
    missile_here=1,missile_there=0,open_sectors=1,hazard_there=0}
  local skills={{name='Charged Bolt',id=38,level=6,mana=5,usable=true,damage=400}}
  local c,me,enemies,calls=scenario{hit=12,enemies={{x=2,y=0},{x=2,y=1},{x=3,y=0}},skills=skills,spot=spot}
  c.missile_lanes={{x=6,y=0,to_x=0,to_y=0}}
  local free=c.neural:dodge(c,me,enemies[1])
  c,me,enemies,calls=scenario{hit=12,enemies={{x=2,y=0},{x=2,y=1},{x=3,y=0}},skills=skills,spot=spot}
  c.missile_lanes={{x=6,y=0,to_x=0,to_y=0}}
  c.target_id=enemies[1].id
  assert(free and c.neural:dodge(c,me,enemies[1]) and calls.moves==1,
    'with no fight in hand, and in one that would itself step away, the lane is stepped out of')
  -- A fight that would rather cast: the ranking is the policy's; here it is told to prefer the bolt.
  c,me,enemies,calls=scenario{hit=12,enemies={{x=2,y=0},{x=2,y=1},{x=3,y=0}},skills=skills,spot=spot}
  c.missile_lanes={{x=6,y=0,to_x=0,to_y=0}}
  c.target_id=enemies[1].id
  local policy_rank=c.neural.rank
  c.neural.rank=function(self,actions,rows)
    for index,action in ipairs(actions) do
      if action.name=='Charged Bolt' then return index,{} end
    end
    return policy_rank(self,actions,rows)
  end
  assert(not c.neural:dodge(c,me,enemies[1]) and calls.moves==0 and calls.casts==0,
    'engaged, the missile check leaves the tick to a fight that would rather cast')
end
do
  local c,me,enemies=scenario{enemies={{x=10.2,y=0}},skills={
    {name='Charged Bolt',id=38,level=4,mana=10,usable=true,damage=20},
    {name='Fire Bolt',id=36,level=1,mana=2,usable=true,damage=10}}}
  local range
  map.safe_spot=function(options)
    if options.target then
      range=options.range
      return {found=true,x=1,y=0,path={{x=1,y=0}},danger_here=.1,danger_there=.1,
        missile_here=0,open_sectors=8,hazard_there=0}
    end
    return {found=false,path={},danger_here=.1,missile_here=0,open_sectors=8}
  end
  assert(selected(c,me,enemies[1]).name=='approach' and math.abs(range-(2.5/0.6+4*0.55))<1e-9,
    'beyond casting range the main volley should close to where a closing monster walks into it')
  do -- and what she can step away from, to its reach and what it covers while the cast is made
    local slow_range
    local sc,sme,sen=scenario{hit=1,speed=3,run=3,enemies={{x=15,y=0}}}
    map.safe_spot=function(options)
      if options.target then
        slow_range=options.range
        return {found=true,x=1,y=0,path={{x=1,y=0}},danger_here=.1,danger_there=.1,
          missile_here=0,open_sectors=8,hazard_there=0}
      end
      return {found=false,path={},danger_here=.1,missile_here=0,open_sectors=8}
    end
    selected(sc,sme,sen[1])
    -- (A table Velocity of 3 is 3.51 subtiles a second: 1.17 to the unit.)
    assert(math.abs(slow_range-(3.5+3*1.17*0.55))<1e-9,'a zombie: its reach and what it covers in one cast, got '..tostring(slow_range))
  end
end
do
  local c,me,enemies,calls=scenario{enemies={{x=5,y=0}},skills={
    {name='Charged Bolt',id=38,level=4,mana=10,usable=true,damage=20},
    {name='Frost Nova',id=44,level=1,mana=9,usable=true,damage=2}}}
  c.missile_lanes={{x=20,y=0,to_x=22,to_y=0}}
  local plan={neural=true,why='neural approach'}
  c.plan=plan
  assert(not c:dodge(me,enemies[1]) and calls.casts==0 and calls.moves==0 and c.plan==plan,
    'a harmless distant missile must not turn single-target kite setup into an unsolicited Nova')
  assert(selected(c,me,enemies[1]).name=='Charged Bolt',
    'single-target setup must not displace productive combat before the network intends to kite')
end
do
  -- Unavailable Static has zero range. A monster on the player's coordinates
  -- must still require the same staff work as one immediately beside her.
  for _,skills in ipairs({{},{{name='Static Field',id=42,level=1,mana=9,usable=true}}}) do
    local function projected_stay(x)
      local c,me,enemies=scenario{melee=true,hit=4,enemies={{x=x,y=0}},mana=0,life=51,skills=skills}
      selected(c,me,enemies[1])
      return c.neural.stay
    end
    local beside=projected_stay(0.01)
    assert(beside>0 and projected_stay(0)==beside,'an unavailable spell contributed damage at zero range')
  end
end
do
  -- The staff finishes the encounter after four Static Fields. Those swings
  -- stay available when the fourth cast uses the last point of mana.
  local spells={{name='Static Field',id=42,level=1,mana=9,usable=true,damage=0}}
  for _,bank in ipairs({35,36}) do
    local c,me,enemies=scenario{melee=true,hit=1,mana=bank,enemies={{x=1,y=0}},skills=spells}
    selected(c,me,enemies[1])
    if bank==35 then
      assert(c.neural.stay==0,'the quoted clear needs all four casts')
    else
      assert(c.neural.stay>0 and c.neural.stay_mana==36,'staff swings must cost zero mana')
    end
  end
end
do
  -- One monster that hurts: Static Field and a few volleys end it in four casts.
  -- (8.9 a bolt: 5 before the measured share of a volley that lands took its
  -- place, 6.4 until that share was measured again at 0.47 from three subtiles.)
  local spot={found=true,x=-4,y=0,path={{x=-4,y=0}},danger_here=7,danger_there=0,
    missile_here=0,open_sectors=2,hazard_there=0}
  local skills={{name='Charged Bolt',id=38,level=4,mana=10,usable=true,damage=8.9},
    {name='Static Field',id=42,level=1,mana=9,usable=true,damage=0}}
  local potions={{code='hp1',location='belt',grid_x=0},{code='hp1',location='belt',grid_x=1}}
  local c,me,enemies,_,elapse=scenario{hit=15,enemies={{x=3,y=0,boss=true,area=2}},skills=skills,items=potions,spot=spot}
  local a,_,rows=selected(c,me,enemies[1])
  assert(a.attack and c.neural.stay>0.5,
    'a fight that ends in a few casts with healing in hand is finished where we stand, got '..a.name)
  c:fight(me,12)
  assert(c:winning(0.4) and c.mana_need and c.mana_need>=36,
    'the projection of the fight in hand is published for the survival rules and the potions')
  local projection = c.fight_projection
  elapse(40)
  act.ready=function() return false end
  c:fight(me,12)
  assert(c.fight_projection==projection and c:winning(0.4),
    'the current fight can keep its estimate through a cast animation')
  local function reject(object,key,observed,reason)
    local original=object[key]
    object[key]=observed
    assert(not c:winning(0.4),reason)
    object[key]=original
  end
  reject(me,'id',me.id+1,'a different player cannot use the old projection')
  reject(me,'area',me.area+1,'another area cannot use the old projection')
  reject(charon,'game_id',function() return 2 end,'another game cannot use the old projection')
  reject(c,'target_id',c.target_id+1,'a different engagement cannot use the old projection')
  reject(enemies[1],'alive',false,'a dead target cannot veto recovery')
  reject(enemies[1],'area',enemies[1].area+1,'the target moved to another area')
  me.life=me.life-1
  assert(c:winning(0.4),'small observed damage can leave the same encounter ahead')
  local observed_fraction=1-projection.loss/(projection.budget-1)
  local old_fraction=1-projection.loss/projection.budget
  assert(not c:winning((observed_fraction+old_fraction)/2),
    'observed damage can spend enough of the modeled reserve to remove a narrow margin')
  me.life=projection.life-math.floor(projection.loss)-1
  assert(not c:winning(0),'damage that exceeds the whole estimated fight invalidates the estimate')
  me.life=projection.life
  elapse(500)
  assert(not c:winning(0.4),'expired estimates cannot veto recovery')
  elapse(-500)
  c:disengage()
  assert(not c.fight_projection and not c:winning(0.4) and not c.mana_need,
    'releasing the engagement also clears the projection used for recovery and mana')
  c,me,enemies=scenario{hit=15,life=50,enemies={{x=3,y=0,boss=true}},skills=skills,spot=spot}
  a,_,rows=selected(c,me,enemies[1])
  assert(c.neural.stay<0.25,
    'the same monster is kited when the fight would take the life we have left, got '..a.name)
  c,me,enemies=scenario{hit=15,items=potions,enemies={{x=3,y=0}},skills=skills,spot=spot}
  a=selected(c,me,enemies[1])
  assert(c.neural.stay==0 and a.name=='escape',
    'the same monster without the standing of a boss is kited as packs are, got '..a.name)
  c,me,enemies=scenario{hit=15,mana=20,enemies={{x=3,y=0,boss=true}},skills=skills,items=potions,spot=spot}
  a,_,rows=selected(c,me,enemies[1])
  assert(c.neural.stay==0,'a fight the mana in hand cannot finish is not decided where we stand')
end
do
  -- The tables call these three weak; the life we are losing says otherwise.
  local spot={found=true,x=-4,y=0,path={{x=-4,y=0}},danger_here=7,danger_there=0,
    missile_here=0,open_sectors=2,hazard_there=0}
  local c,me,enemies=scenario{hit=2,enemies={{x=2,y=0},{x=2,y=1},{x=3,y=0}},spot=spot}
  assert(selected(c,me,enemies[1]).name=='Charged Bolt','three weak monsters are shot where they stand')
  -- (They are what their tables say and no more, whatever she has just lost:
  -- "monsters don't get stronger once they've spawned".)
  c.losses={{at=10000,loss=60}}
  local a=selected(c,me,enemies[1])
  assert(a.name=='Charged Bolt' and c.neural.harder==1,
    'what she has just lost does not mark the monsters here as stronger than their tables, got '..a.name)
  me.life=90; c:observe_life(me); me.life=70; c:observe_life(me); me.life=100; c:observe_life(me)
  assert(math.abs(c:intake()-40)<1e-9,'only drops in life count toward the measured intake')
end
do
  -- A boss: too much life to finish where we stand, too fast to shed. With a
  -- way out it is struck once, the step away is taken, and it is struck again.
  local old_life=value.life
  value.life=function() return 1000 end
  local spot={found=true,x=-6,y=0,path={{x=-6,y=0}},danger_here=7,danger_there=0,
    missile_here=0,open_sectors=2,hazard_there=0}
  local skills={{name='Charged Bolt',id=38,level=4,mana=10,usable=true,damage=5},
    {name='Static Field',id=42,level=1,mana=9,usable=true,damage=0}}
  local c,me,enemies,calls,advance=scenario{hit=20,enemies={{x=4,y=0,boss=true}},skills=skills,spot=spot}
  local a=selected(c,me,enemies[1])
  assert(c.neural.stay==0 and a.name=='Static Field','a boss in reach is struck with what takes most of it, got '..a.name)
  c:fight(me,12)
  assert(calls.casts==1 and c.neural.struck,'the strike is cast')
  advance(600)
  a=selected(c,me,enemies[1])
  assert(a.name=='Static Field','with most of our life in hand the boss is struck again at once, got '..a.name)
  -- Below the floor the step away is owed before the next cast.
  c,me,enemies,calls,advance=scenario{hit=20,life=55,enemies={{x=4,y=0,boss=true}},skills=skills,spot=spot}
  a=selected(c,me,enemies[1])
  assert(a.name=='Static Field','hurt, she still strikes once, got '..a.name)
  c:fight(me,12)
  assert(calls.casts==1 and c.neural.struck,'the strike is cast and the step away is owed')
  advance(600)
  a=selected(c,me,enemies[1])
  assert(a.name=='escape','after a strike the next cast in danger counts in full: leave first, got '..a.name)
  advance(2600)
  a=selected(c,me,enemies[1])
  assert(a.name=='Static Field','once the step away is paid for, the next strike is due, got '..a.name)
  -- Without a way out there is no strike to speak of: the exposure counts in full.
  c,me,enemies=scenario{hit=20,enemies={{x=4,y=0,boss=true}},skills=skills}
  local _,_,rows=selected(c,me,enemies[1])
  assert(not c.neural.strike and math.abs(feature(c,rows[1],'lethality_after')-(20*5/7*4/100)/(1+20*5/7*4/100))<1e-6,
    'a trapped fighter is exposed for the whole window, got '..tostring(c.neural.strike)..' '..feature(c,rows[1],'lethality_after'))
  -- Short of mana, a volley from where a quarter of it connects waits: the
  -- mana buys ten times more as Static Field once the boss has come.
  c,me,enemies=scenario{hit=20,mana=16,enemies={{x=6.6,y=0}},skills=skills}
  a,_,rows=selected(c,me,enemies[1])
  assert(a.name=='wait' and rows[1] and feature(c,rows[1],'thrift')<0.1,'scarce mana is kept for its best use, got '..a.name)
  c,me,enemies=scenario{hit=20,mana=100,enemies={{x=6.6,y=0}},skills=skills}
  assert(selected(c,me,enemies[1]).name=='Charged Bolt','a full pool spends freely')
  -- From where next to none of it lands (measured: a twentieth from nine
  -- subtiles) the volley is not cast, whatever the pool.
  c,me,enemies=scenario{hit=20,mana=100,enemies={{x=9.5,y=0}},skills=skills}
  a=selected(c,me,enemies[1])
  assert(a.name~='Charged Bolt','a volley is not cast from where it does not land, got '..a.name)
  value.life=old_life
end
do
  -- A chilled monster walks at half speed: what it reaches within the window halves.
  local c,me,enemies=scenario{hit=20,enemies={{x=6,y=0}},chilled=true}
  local _,_,rows=selected(c,me,enemies[1])
  assert(feature(c,rows[#rows],'lethality_after')==0,'a chilled melee monster six subtiles off does not reach us in the window')
  c,me,enemies=scenario{hit=20,enemies={{x=6,y=0}},cold_effect=0}
  _,_,rows=selected(c,me,enemies[1])
  assert(feature(c,rows[#rows],'lethality_after')>0.2,'the same monster unchilled does')
end
do
  -- What a monster does is what its tables say: nothing she loses marks its class up.
  local kept={}
  store={get=function(k) return kept[k] end,set=function(k,v) kept[k]=v end}
  assert(value.learn==nil and value.harder==nil,'no danger is learned from what she loses, and none is set by hand')
  local c,me,enemies=scenario{hit=4,enemies={{x=2,y=0},{x=2,y=1},{x=3,y=0}}}
  local t=10000
  charon.now=function() return t end
  charon.frame=charon.now
  for _=1,4 do
    t=t+400; c.losses={{at=t,loss=60}}
    selected(c,me,enemies[1])
  end
  assert(c.neural.harder==1 and kept['value.harder.1']==nil,
    'losses far off the table mark nothing: monsters do not get stronger once they have spawned')
  -- And the other way: a class that lands a fraction of what its table promises is rated down to it.
  assert(value.lands(1)==1,'until she has stood in its reach a class is taken at its table')
  c,me,enemies=scenario{hit=10,enemies={{x=2,y=0}}}
  t=60000
  charon.now=function() return t end
  charon.frame=charon.now
  local before=c.neural:candidates(c,me,enemies[1])
  for _=1,40 do t=t+400; selected(c,me,enemies[1]) end -- sixteen seconds beside it, and not a scratch
  assert(value.lands(1)<1 and value.lands(1)>=0.1,'sixteen seconds in its reach unhurt: it does not land what the table says, got '..value.lands(1))
  local rated=value.lands(1)
  assert(math.abs(value.dps({class_id=1})-value.table_dps({class_id=1})*rated)<1e-9,'and that is what it is taken to do from now on')
  c.lost_total=0
  for _=1,140 do t=t+400; c.lost_total=c.lost_total+4*rated*10*0.4; selected(c,me,enemies[1]) end -- now it lands four times that (rated at a tenth, the evidence takes longer to come in)
  assert(value.lands(1)>rated,'when it starts landing more, the rating follows it back up')
  kept['value.lands.1']=nil
  -- A blow taken beside a monster she has since stepped back from is what its table says, not many times it.
  kept['value.harder.1']=nil
  c,me,enemies=scenario{hit=10,enemies={{x=2,y=0}}}
  t=20000
  charon.now=function() return t end
  charon.frame=charon.now
  for _=1,4 do t=t+400; selected(c,me,enemies[1]) end
  enemies[1].x=8.5 -- at the edge of its reach the tables give it a fourteenth of its blow
  t=t+200; c.losses={{at=t,loss=22}}
  selected(c,me,enemies[1])
  assert(c.neural.harder==1 and kept['value.harder.1']==nil,'and no loss, from wherever, marks its class as stronger')
  store=nil
end
do
  -- A new dry decision after a break cannot inherit the last fight's clock.
  local c,me,_,_,advance=scenario{mana=0}
  c:fight(me,12)
  assert(c.stuck_since==charon.now())
  advance(2200)
  c:fight(me,12)
  assert(not c:stuck() and c.stuck_since==charon.now(),'a lapsed observation must start a new interval')
  for _=1,5 do advance(400); c:fight(me,12) end
  assert(c:stuck(),'consecutive observations still prove a sustained shortage')
  local state=game.state
  game.state=function(_,_,id) return id==106 end
  advance(40)
  c:fight(me,12)
  assert(not c:stuck() and not c.stuck_since,'an active mana dose ends that interval')
  game.state=state
  advance(40)
  c:fight(me,12)
  assert(c.stuck_since==charon.now())
  c:disengage()
  assert(not c.stuck_since and not c.stuck_seen,'disengaging retires the shortage')
end
do
  -- When sent to use the staff, she can still fire it at a pack she will not club.
  local skills={{name='Charged Bolt',id=38,level=5,mana=5,usable=true,damage=9},
    {name='Fire Bolt',id=36,level=1,mana=2.5,usable=true,damage=5}}
  local c,me,_,calls=scenario{mana=3,skills=skills,melee=true,enemies={{x=5,y=0,unique=true}}}
  c:fight(me,12)
  assert(calls.skill==36 and calls.casts==1 and not c.stuck_since,'an affordable staff spell still works')
  skills[2].usable=false
  c,me,_,calls=scenario{mana=3,skills=skills,melee=true,enemies={{x=5,y=0,unique=true}}}
  c:fight(me,12)
  assert(calls.casts==0 and c.stuck_since,'a disabled spell cannot pay for an attack')
end
do
  -- Dry: the attack is unaffordable and nothing restores mana. It lasts until half the pool is back.
  local c,me,enemies,_,advance=scenario{mana=3}
  assert(not c:dry(me),'before any fight the attack cost is unknown: not dry')
  c:fight(me,12)
  assert(c.attack_mana==10 and c:dry(me),'an unaffordable attack with no potions is dry')
  me.mana=20; assert(c:dry(me),'a trickle of mana does not end it')
  me.mana=50; assert(not c:dry(me),'half a pool does')
  me.mana=3; assert(c:dry(me))
  assert(c.reserve_open and c.stuck_since,'with no cast and no blow she will strike, the policy says so')
  do -- (a potion already drunk and still filling her pool is not being out of mana)
    local asked
    local kept_state=game.state
    game.state=function(kind,id,state) asked=state; return state==106 end
    c.stuck_since=nil; c:fight(me,12)
    assert(asked==106 and not c.stuck_since,'the mana potion state is what is asked, and it holds the count off')
    game.state=kept_state
    c:fight(me,12)
    assert(c.stuck_since,'without it the count starts')
  end
  game.items=function() return {{code='mp1',location='belt',grid_x=0},{code='mp1',location='belt',grid_x=1}} end
  advance(40)
  assert(not c:dry(me),'and then her last two mana potions are hers to drink, whatever they were kept for')
  assert(not c:stuck(),'which is not yet being stuck: that takes two seconds of it')
  c.stuck_seen=charon.now()+2000; advance(2000)
  assert(c:stuck(),'two seconds of it is')
  advance(600)
  assert(not c:stuck(),'and it lapses when the fight no longer reports it')
  c.reserve_open,c.stuck_since=nil,nil
  assert(c:dry(me),'her last two mana potions are kept for an elite: with only those she is dry')
  c.elite_at=charon.now()
  assert(not c:dry(me),'and in a fight with one they are hers to drink')
  c.elite_at=nil; me.mana=3; assert(c:dry(me))
  c.elite_reserve=false
  assert(not c:dry(me),'as they are when she can pay for more')
  c.elite_reserve=nil; assert(c:dry(me))
  game.items=function() return {{code='mp1',location='belt',grid_x=0},{code='mp1',location='belt',grid_x=1},
    {code='mp1',location='belt',grid_x=2}} end
  advance(40)
  assert(not c:dry(me),'a mana potion beyond those is not dry')
end
do
  -- Out of mana where staff hits are allowed: what dies in a few blows and
  -- hurts little is clubbed; what does not is left alone as before.
  local spot={found=true,x=-4,y=0,path={{x=-4,y=0}},danger_here=7,danger_there=0,
    missile_here=0,open_sectors=2,hazard_there=0}
  local pack={{x=2,y=0},{x=2,y=1},{x=3,y=0}}
  local old_life=value.life
  value.life=function() return 4 end
  local c,me,enemies=scenario{melee=true,mana=0,hit=3,life=40,enemies=pack,spot=spot}
  local a=selected(c,me,enemies[1])
  assert(a.name=='melee' and c.neural.stay>0.3,'three weak monsters are clubbed rather than waited out, got '..a.name)
  local potions={{code='hp1',location='belt',grid_x=0},{code='hp1',location='belt',grid_x=1}}
  local with_potions,potion_me,potion_enemies=scenario{melee=true,mana=0,hit=3,life=40,enemies=pack,spot=spot,items=potions}
  charon.frame=function() return 10001 end -- a new frame: what she carries is counted afresh
  selected(with_potions,potion_me,potion_enemies[1])
  assert(with_potions.neural.stay>c.neural.stay,'healing in hand counts toward what staff work may cost, '
    ..tostring(with_potions.neural.stay)..' against '..tostring(c.neural.stay))
  value.life=function() return 100 end
  c,me,enemies=scenario{melee=true,mana=0,hit=3,life=40,enemies=pack,spot=spot}
  a=selected(c,me,enemies[1])
  assert(a.name=='escape' and c.neural.stay==0,'monsters that take many blows are not clubbed, got '..a.name)
  value.life=function() return 4 end
  c,me,enemies=scenario{melee=true,mana=0,hit=12,life=40,enemies=pack,spot=spot}
  a=selected(c,me,enemies[1])
  assert(a.name=='escape','monsters that hit hard are not clubbed either, got '..a.name)
  -- Staff work she can afford only with the healing in her belt begins with a potion.
  local hurt=scenario{melee=true,mana=0,hit=6,life=20,enemies=pack,spot=spot}
  assert(hurt.heal_first==nil,'nothing to drink for: no mark')
  local found
  for _,hit in ipairs{4,5,6,7,8,9,10} do
    local bare,bare_me,bare_enemies=scenario{melee=true,mana=0,hit=hit,life=20,enemies=pack,spot=spot}
    charon.frame=function() return 20000+hit end -- a frame of its own: what she carries is counted afresh
    selected(bare,bare_me,bare_enemies[1])
    local stocked,stocked_me,stocked_enemies=scenario{melee=true,mana=0,hit=hit,life=20,enemies=pack,spot=spot,items=potions}
    charon.frame=function() return 30000+hit end
    selected(stocked,stocked_me,stocked_enemies[1])
    assert(not bare.heal_first,'without potions there is nothing to mark')
    found=found or stocked.heal_first~=nil
  end
  assert(found,'where her life alone will not pay for the blows and her potions will, the policy asks for one first')
  c,me,enemies=scenario{mana=0,hit=3,life=40,enemies=pack,spot=spot}
  a=selected(c,me,enemies[1])
  assert(a.name~='melee' and c.neural.stay==0,'without the leave of the campaign the staff stays down')
  -- Mana is rationed when there is none to drink: the staff takes the weak and lone, the pool the rest.
  local bolt={{name='Charged Bolt',id=38,level=3,mana=4,usable=true,damage=6}}
  local function choice(options)
    local cc,cme,cenemies=scenario(options)
    charon.frame=function() return 50000+(options.frame or 0) end
    return selected(cc,cme,cenemies[1]).name
  end
  value.life=function() return 4 end
  assert(choice{melee=true,hit=1,life=40,enemies={{x=2,y=0}},skills=bolt,frame=1,mana=10}=='melee',
    'a lone weak monster beside her is clubbed, with a full pool and nothing to drink')
  assert(choice{melee=true,hit=1,life=40,enemies={{x=2,y=0}},skills=bolt,items={{code='mp1',location='belt',grid_x=0}},frame=2,mana=10}=='melee',
    'and with a potion or two in her belt as well: they are for the packs')
  local plenty={}
  for slot=0,3 do plenty[#plenty+1]={code='mp1',location='belt',grid_x=slot} end
  assert(choice{melee=true,hit=1,life=40,enemies={{x=2,y=0}},skills=bolt,items=plenty,frame=7}=='Charged Bolt',
    'with plenty to drink there is nothing to ration')
  assert(choice{melee=true,hit=1,life=40,enemies={{x=2,y=0}},skills=bolt,frame=13}=='Charged Bolt',
    'nor with most of her pool: it fills by itself')
  do
    local cc,cme,cenemies=scenario{melee=true,hit=1,life=40,enemies={{x=2,y=0}},skills=bolt,mana=30}
    charon.frame=function() return 50014 end
    cc.save_mana=true
    assert(selected(cc,cme,cenemies[1]).name=='melee','unless the campaign is saving it for something ahead')
    cc,cme,cenemies=scenario{melee=true,hit=1,life=40,enemies={{x=2,y=0}},skills=bolt,mana=10}
    charon.frame=function() return 50018 end
    cc.spend_at=charon.now()
    assert(selected(cc,cme,cenemies[1]).name=='Charged Bolt','and where the pool is for spending she casts while she can')
  end
  assert(choice{melee=true,hit=1,life=40,enemies={{x=3.5,y=0}},skills=bolt,frame=8,mana=10}=='melee',
    'the game walks a unit attack in: a swing is asked for from a little beyond contact')
  -- A fanned volley waits for the step closer while most of it would miss.
  value.life=function() return 60 end
  local near={found=true,x=6,y=0,path={{x=6,y=0}},danger_here=0,danger_there=0,missile_there=0,hazard_there=0}
  assert(choice{hit=1,life=40,enemies={{x=9,y=0}},skills=bolt,spot=near,frame=15}=='approach',
    'from the edge of her range, with a safe way closer, she closes before she casts')
  assert(choice{hit=1,life=40,enemies={{x=3,y=0}},skills=bolt,spot=near,frame=16}=='Charged Bolt',
    'and casts from where the volley lands')
  value.life=function() return 4 end
  assert(choice{hit=1,life=40,enemies={{x=7,y=0}},skills=bolt,spot=near,frame=17}=='Charged Bolt',
    'what the bolts that do arrive will kill is shot where it stands')
  assert(choice{hit=1,life=40,enemies={{x=9,y=0}},skills=bolt,spot=near,frame=18}=='approach',
    'but from nine subtiles next to none arrive (measured), and she closes on that too')
  -- An elite and its company are for the pool, full or empty.
  assert(choice{melee=true,hit=1,life=40,enemies={{x=2,y=0,minion=true}},skills=bolt,frame=9}=='Charged Bolt',
    'a minion is not clubbed')
  assert(choice{melee=true,hit=1,life=40,enemies={{x=2,y=0},{x=6,y=0,superunique=true}},skills=bolt,frame=10}=='Charged Bolt',
    'nor is what stands beside an elite')
  assert(choice{melee=true,mana=0,hit=1,life=40,enemies={{x=2,y=0,minion=true}},skills=bolt,frame=11}=='melee',
    'dry, one of them alone is clubbed (and two are stepped away from: see the kiting cases)')
  assert(choice{melee=true,mana=0,hit=1,life=40,enemies={{x=2,y=0}},skills=bolt,frame=12}=='melee',
    'while a common monster is clubbed dry as before')
  assert(choice{melee=true,hit=1,life=40,enemies={{x=2,y=0},{x=2,y=1},{x=3,y=0}},skills=bolt,frame=3}=='Charged Bolt',
    'a pack is worth the cast')
  assert(choice{hit=1,life=40,enemies={{x=2,y=0}},skills=bolt,frame=4}=='Charged Bolt',
    'and where the campaign has not allowed the staff she casts')
  value.life=function() return 100 end
  assert(choice{melee=true,hit=1,life=40,enemies={{x=2,y=0}},skills=bolt,frame=5}=='Charged Bolt',
    'what would take many blows is for the pool')
  value.life=function() return 4 end
  assert(choice{melee=true,hit=12,life=40,enemies={{x=2,y=0}},skills=bolt,frame=6}~='melee',
    'and so is what hits hard')
  do -- a blow has to be walked to: behind a fence she can see over there is none
    local fc,fme,fen=scenario{melee=true,hit=1,life=40,enemies={{x=2,y=0}},skills=bolt,mana=10}
    charon.frame=function() return 50030 end
    map.line_clear=function() return false end
    local fa,factions=selected(fc,fme,fen[1])
    for _,action in ipairs(factions) do assert(not action.melee,'no swing across a fence') end
    assert(fa.name=='Charged Bolt','with a cast she sends it over, got '..fa.name)
    fc,fme,fen=scenario{melee=true,mana=0,hit=1,life=40,enemies={{x=2,y=0}},skills=bolt}
    charon.frame=function() return 50031 end
    map.line_clear=function() return false end
    local kept_print=print; print=function() end
    fc.neural:fight(fc,fme,fen[1])
    print=kept_print
    assert(fc.target_id==nil and fc.ignored[1] and not fc.stuck_since,
      'and without one it is left for what she can reach: that is not being stuck')
  end
  -- No safe route ends beside a monster: staff work goes straight at it.
  c,me,enemies=scenario{melee=true,mana=0,hit=3,life=40,enemies={{x=6,y=0}}}
  a=selected(c,me,enemies[1])
  assert(a.name=='approach' and math.abs(a.spot.x-3.75)<1e-9 and a.spot.y==0,
    'a weak monster out of reach is walked up to, got '..a.name)
  c,me,enemies=scenario{melee=true,mana=0,hit=3,life=40,enemies={{x=6,y=0}}}
  map.line_clear=function() return false end
  a=selected(c,me,enemies[1])
  assert(a.name~='approach','but not straight across ground she cannot walk, got '..a.name)
  value.life=old_life
end
do
  -- Kiting: with a way out, a cast is charged what can reach her while she
  -- makes it; what walks at half her pace is shed by stepping away.
  local way={found=true,x=-6,y=0,path={{x=-6,y=0}},danger_here=7,danger_there=0,missile_here=0,
    missile_there=0,open_sectors=8,hazard_there=0}
  local function pack() return {{x=5,y=0},{x=5.5,y=1.5},{x=5.5,y=-1.5},{x=6.5,y=0}} end
  local function probe(options,open)
    local c,me,enemies=scenario(options)
    if open then map.walkable,map.line_clear=open,function(_,_,x,y) return open(x,y) end end
    local a,actions,rows=selected(c,me,enemies[1])
    local found={chosen=a.name}
    for i,action in ipairs(actions) do
      found[action.name]={lethal=feature(c,rows[i],'lethality_after'),spot=action.spot}
    end
    return found
  end
  local slow=probe{hit=12,speed=3,run=3,enemies=pack(),spot=way}
  -- (A Black Rogue's Velocity and Run: at 12 it runs as she does, 14 subtiles a second. Until her own
  -- pace was reckoned as she runs, 9 was already "keeping up": that is three quarters of her pace.)
  local fast=probe{hit=12,speed=7,run=12,enemies=pack(),spot=way}
  local cornered=probe{hit=12,speed=3,run=3,enemies=pack()}
  assert(slow['Charged Bolt'].lethal<0.8*cornered['Charged Bolt'].lethal,
    'a cast among slow monsters with a way out costs by how soon they can be upon her')
  local contact=probe{hit=12,speed=3,run=3,enemies={{x=2,y=0},{x=2,y=1}},spot=way}
  local contact_cornered=probe{hit=12,speed=3,run=3,enemies={{x=2,y=0},{x=2,y=1}}}
  assert(math.abs(contact['Charged Bolt'].lethal-contact_cornered['Charged Bolt'].lethal)<0.05*contact_cornered['Charged Bolt'].lethal,
    'what is already upon her costs what standing there costs, slow or not')
  assert(math.abs(fast['Charged Bolt'].lethal-cornered['Charged Bolt'].lethal)<1e-9,
    'what keeps up with her, and any monster when she is cornered, costs the whole window as before')
  assert(not slow.kite,'without open ground known behind her no step back is offered')
  -- The step back: straight away from them, short, and never into a wall.
  local stepping=probe({hit=12,speed=3,run=3,enemies={{x=2,y=0},{x=2.5,y=1.5},{x=2.5,y=-1.5},{x=3,y=0}},spot=way},
    function() return true end)
  -- (5.7 subtiles: its reach and what a zombie covers in a strike, less the two it stands off.)
  assert(stepping.kite and stepping.kite.spot.x<-1 and stepping.kite.spot.x>=-6 and math.abs(stepping.kite.spot.y)<0.5,
    'slow monsters upon her: a short step straight back is on offer')
  assert(stepping.kite.lethal<stepping['Charged Bolt'].lethal,'and it costs less than casting where she stands')
  local walled=probe({hit=12,speed=3,run=3,enemies={{x=2,y=0},{x=2.5,y=1.5},{x=2.5,y=-1.5},{x=3,y=0}},spot=way},
    function(x) return x>-3 end)
  assert(not walled.kite or walled.kite.spot.x>-3,'with a wall behind her the step goes to a side or is not offered')
  local far=probe({hit=12,speed=3,run=3,enemies={{x=7,y=0},{x=8,y=1}},spot=way},function() return true end)
  assert(not far.kite,'with nothing about to reach her there is nothing to step away from')
  print('kiting: slow '..slow.chosen..', stepping '..stepping.chosen..', walled '..walled.chosen)
  -- Dry among an elite's company: the staff, one of them at a time.
  local one=probe({melee=true,mana=0,hit=3,speed=3,run=3,enemies={{x=2,y=0,minion=true},{x=9,y=0,superunique=true}},spot=way},
    function() return true end)
  assert(one.chosen=='melee','dry, with one of the pack upon her and the rest far off, she clubs it, got '..one.chosen)
  local two=probe({melee=true,mana=0,hit=3,speed=3,run=3,enemies={{x=2,y=0,minion=true},{x=2.5,y=1,minion=true},
    {x=9,y=0,superunique=true}},spot=way},function() return true end)
  assert(two.chosen=='melee','two that hit lightly are stood up to, got '..two.chosen)
  local crowd=probe({melee=true,mana=0,hit=15,speed=3,run=3,enemies={{x=2,y=0,minion=true},{x=2.5,y=1,minion=true},
    {x=2.5,y=-1,minion=true},{x=3,y=0,superunique=true}},spot=way},function() return true end)
  assert(crowd.melee and crowd.chosen~='melee','a crowd that hits hard is stepped away from, got '..crowd.chosen)
  assert(crowd.melee.lethal>crowd.kite.lethal,'the blow being charged what they take while the staff kills one')
  -- A monster in sight across ground she cannot walk is gone round by the level's own path: the search
  -- around her ends at the foot of the wall, which is where she used to press herself.
  do
    local wall={found=true,x=5,y=0,path={{x=5,y=0}},danger_here=0,danger_there=0,missile_here=0,missile_there=0,
      open_sectors=8,hazard_there=0}
    local c,me,enemies=scenario{hit=3,speed=3,run=3,enemies={{x=14,y=0}},spot=wall}
    local kept_clear,kept_path=map.line_clear,map.path
    map.line_clear=function() return false end
    map.path=function() return {{x=0,y=6},{x=7,y=6},{x=14,y=6},{x=14,y=1}} end
    local quiet=print; print=function() end
    local _,actions=selected(c,me,enemies[1])
    print=quiet
    local approach
    for _,action in ipairs(actions) do if action.name=='approach' then approach=action end end
    assert(approach and approach.spot~=wall and approach.spot.path[1].y==6 and approach.spot.x==7,
      'across a wall she can see over, the approach is the first leg of the way round')
    local old_begin=map.begin_path
    local opened,polled,published,closed=0,0,0,0
    local state='running'
    local fake_wall,step_end,step_args,result_reason
    map.path=function() error('deferred detours must not use synchronous point search') end
    map.begin_path=function(x,y,opts)
      assert(x==14 and y==0 and opts.step==4)
      opened=opened+1
      if opened==1 then return nil,'busy' end
      return {
        step=function(_,...)
          polled=polled+1
          step_args={n=select('#',...),...}
          if step_end then fake_wall=step_end end
          return state
        end,
        result=function()
          published=published+1
          if result_reason then return nil,result_reason end
          return {{x=0,y=6},{x=7,y=6},{x=14,y=6},{x=14,y=1}}
        end,
        close=function() closed=closed+1 end,
      }
    end
    local target=enemies[1]
    local controller=require('lib.neural_combat').new()
    controller.deferred_detours=true
    assert(select(2,controller:routes(c,me,target,6))==wall and opened==0)
    controller:advance_detour(me,target) -- slot busy
    assert(opened==1 and polled==0 and closed==0)
    controller:advance_detour(me,target) -- capture only
    assert(opened==2 and polled==0 and closed==0)
    controller:advance_detour(me,target)
    assert(polled==1 and step_args.n==0 and closed==0
      and select(2,controller:routes(c,me,target,6))==wall)
    state='stale'; controller:advance_detour(me,target)
    assert(closed==1 and not controller.detour_request.finished)
    controller:advance_detour(me,target)
    state='found'; controller:advance_detour(me,target)
    local _,finished=controller:routes(c,me,target,6)
    assert(opened==3 and polled==3 and closed==2 and finished.path[1].y==6 and finished.x==7,
      'a complete result becomes available while the local search key remains cached')
    target.x=15
    assert(not controller:request_detour(me,target,6),'changed target cannot reuse a route')
    controller:cancel_detour()

    local old_wall=charon.wall
    charon.wall=function() return fake_wall end
    target.x=14
    for _,outcome in ipairs({'published','stale'}) do
      local b,s,r,k=opened,polled,published,closed
      controller:request_detour(me,target,6)
      local request=controller.detour_request
      fake_wall=100
      controller:advance_detour(me,target,100)
      assert(opened==b and not request.job and not request.finished,'expiry defers capture')
      controller:advance_detour(me,target,108)
      local job=request.job
      assert(opened==b+1 and polled==s and job)
      fake_wall=109
      controller:advance_detour(me,target,108)
      assert(polled==s and request.job==job and not request.finished,'expiry defers step')
      local deadline=outcome=='stale' and 140 or 111.5
      state,step_end,result_reason='found',deadline,outcome=='stale' and 'stale' or nil
      controller:advance_detour(me,target,deadline)
      assert(polled==s+1 and step_args.n==2 and step_args[1]==256
        and step_args[2]==math.min(deadline-109,16))
      assert(published==r and closed==k and request.job==job and not request.finished,
        'found work that spent its deadline retains the unpublished handle')
      controller:advance_detour(me,target,deadline)
      assert(polled==s+1 and published==r and request.job==job)
      controller:advance_detour(me,target,deadline+8)
      assert(opened==b+1 and polled==s+1 and published==r+1 and closed==k+1 and not request.job)
      if outcome=='published' then
        assert(request.finished and request.spot and request.spot.x==7)
      else
        assert(not request.finished and not request.found and not request.spot,
          'native stale result retires the handle without finishing the request')
        controller:advance_detour(me,target,deadline+8)
        assert(opened==b+2 and request.job,'the next eligible tick can recapture')
        target.x=15
        controller:advance_detour(me,target,deadline)
        assert(closed==k+2 and not controller.detour_request,
          'an incompatible scene retires the job even with no headroom')
      end
      controller:cancel_detour()
    end
    charon.wall=old_wall
    map.begin_path=old_begin
    map.line_clear,map.path=kept_clear,kept_path
  end
  -- A boss she can leave behind is kited like the rest; one that keeps up with her is stood up to as before.
  do
    local slow=probe({hit=30,speed=8,run=8,enemies={{x=3,y=0,boss=true}},spot=way},function() return true end)
    local fast=probe({hit=30,speed=12,run=12,enemies={{x=3,y=0,boss=true}},spot=way},function() return true end)
    assert(slow.kite,'a boss that moves at two thirds of her pace is stepped away from, chose '..slow.chosen)
    assert(not fast.kite,'a boss that keeps up with her is not, chose '..fast.chosen)
  end
  -- The trade: with a better spot to cast from she goes there and the cast
  -- waits; on the best of them she casts and no other step is offered.
  do
    local trading={range=7,element='lightning',trade=true}
    local better={found=true,x=-4,y=0,path={{x=-4,y=0}},danger_here=7,danger_there=0,missile_here=0,missile_there=0,
      open_sectors=8,hazard_there=0,traded=true,won=true,dealt_here=3,dealt_there=8,cost_here=0.2,cost_there=0,
      trade_here=10,trade_there=40}
    local quiet=print; print=function() end
    local going=probe({build=trading,hit=12,speed=3,run=3,enemies=pack(),spot=better},function() return true end)
    print=quiet
    assert(going.chosen=='trade' and going.trade.spot==better and not going['Charged Bolt'] and not going.kite
      and not going.approach,'a better spot to cast from is gone to before she casts, got '..going.chosen)
    local here={found=false,path={},danger_here=7,danger_there=0,missile_here=0,missile_there=0,open_sectors=8,
      hazard_here=0,hazard_there=0,traded=true,won=true,dealt_here=8,dealt_there=8,cost_here=0,cost_there=0,
      trade_here=40,trade_there=40}
    local standing=probe({build=trading,hit=12,speed=3,run=3,enemies=pack(),spot=here},function() return true end)
    assert(standing.chosen=='Charged Bolt' and not standing.trade and not standing.kite and not standing.approach,
      'on the best spot she casts and no step is offered, got '..standing.chosen)
    local untouched=probe({hit=12,speed=3,run=3,enemies=pack(),spot=better},function() return true end)
    assert(not untouched.trade,'and without the switch nothing is traded')
  end
  -- Coming round her: with little open around her, staying is charged in
  -- full, and the step goes out through what is open.
  local front=probe({hit=12,speed=3,run=3,enemies={{x=6,y=0},{x=6,y=2},{x=6,y=-2}},spot=way},function() return true end)
  local round=probe({hit=12,speed=3,run=3,enemies={{x=6,y=0},{x=0,y=6},{x=0,y=-6}},spot=way},function() return true end)
  local round_cornered=probe({hit=12,speed=3,run=3,enemies={{x=6,y=0},{x=0,y=6},{x=0,y=-6}}})
  assert(front['Charged Bolt'] and front['Charged Bolt'].lethal<0.8*round_cornered['Charged Bolt'].lethal,
    'monsters in front are cast at for what a strike costs; all round her and cornered, for what staying costs')
  assert(round.kite and not round['Charged Bolt'] and round.chosen=='kite',
    'coming round her sides with a way out open, she steps out before she casts again, got '..round.chosen)
  assert(round.kite and round.kite.spot.x<-1 and math.abs(round.kite.spot.y)<0.5,
    'and the step is out through the middle of what is open')
  local casting=probe({melee=true,mana=100,hit=3,speed=3,run=3,enemies={{x=2,y=0,minion=true},{x=9,y=0,superunique=true}},spot=way},
    function() return true end)
  assert(not casting.melee,'and with a cast in her pool the pack is for the spell, as before')
  local himself=probe({melee=true,mana=0,hit=3,speed=3,run=3,enemies={{x=2,y=0,superunique=true}},spot=way},
    function() return true end)
  assert(not himself.melee,'the elite itself is never clubbed while she has a spell that touches it')
end
do -- up close a volley is worked out, and she stands where it lands
  bolts.volley=real_volley
  local kept_print=print
  local world=require 'lib.world'
  print=function() end
  local function open() map.walkable=function() return true end; map.line_clear=function() return true end end
  local skills={{name='Charged Bolt',id=38,level=2,mana=3,usable=true,damage=3}}
  -- Four subtiles east of her (7520,5060 to 7524,5060) one bolt of four ends
  -- on the target, as the game sends them; a step away more do. (A shooter:
  -- it stands where it is while she casts.)
  local c,me,enemies=scenario{enemies={{x=7524.5,y=5060.5,ranged=true}},skills=skills}
  open()
  me.x,me.y=7520.5,5060.5
  local a,actions=selected(c,me,enemies[1])
  local aim
  for _,action in ipairs(actions) do if action.name=='aim' then aim=action end end
  local here=bolts.volley(me,enemies[1],{},4)
  assert(here==1,'one bolt of four from where she stands')
  assert(aim and aim.spot.on_target>=here+1 and world.distance(aim.spot,enemies[1])<=4.5
    and world.distance(aim.spot,enemies[1])>=2,'a spot within reach that lands more is offered')
  assert(a.name=='aim','and taken before the cast, got '..a.name)
  c.neural.aimed=charon.now()
  a,actions=selected(c,me,enemies[1])
  for _,action in ipairs(actions) do assert(action.name~='aim','from there she casts before she looks again') end
  -- A volley that would put nothing on anything is not cast.
  local cx
  for x=7500,7560 do
    if real_volley({x=x,y=5060},{x=x+4,y=5060},{},4)==0 then cx=x; break end
  end
  assert(cx,'some spot four subtiles off lands nothing')
  c,me,enemies=scenario{enemies={{x=cx+4.5,y=5060.5,ranged=true}},skills=skills}
  open()
  me.x,me.y=cx+0.5,5060.5
  c.neural.aimed=charon.now()
  a,actions=selected(c,me,enemies[1])
  for _,action in ipairs(actions) do assert(action.name~='Charged Bolt','a volley worked out to miss is not cast') end
  -- Nor one sent at something nine subtiles off, with or without a monster
  -- standing nearer in its fan, unless its bolts end on that one.
  c,me,enemies=scenario{enemies={{x=7529.5,y=5060.5,ranged=true},{x=7524.5,y=5066.5,ranged=true}},skills=skills}
  open()
  me.x,me.y=7520.5,5060.5
  c.neural.aimed=charon.now()
  assert(real_volley(me,enemies[1],{enemies[2]},4)==0 and select(2,real_volley(me,enemies[1],{enemies[2]},4))==0,
    'nothing of this volley ends on either')
  a,actions=selected(c,me,enemies[1])
  for _,action in ipairs(actions) do assert(action.name~='Charged Bolt','a far volley that ends on nothing is not cast') end
  print=kept_print
end
do
  -- What shoots does not come to her: with nothing to cast from where she
  -- stands and a walk up on offer, standing there is not among her choices.
  local spot={found=true,x=4,y=0,path={{x=4,y=0}},danger_here=0,danger_there=0,
    missile_here=0,open_sectors=8,hazard_there=0}
  local c,me,enemies=scenario{hit=2,enemies={{x=11,y=0,ranged=true}},spot=spot}
  local on_offer=names(c.neural:candidates(c,me,enemies[1],false))
  assert(on_offer.approach and not on_offer['Charged Bolt'],'out of her volley\'s reach the walk up is on offer and the volley is not')
  assert(not on_offer.wait,'and waiting for an archer to come is not')
  c,me,enemies=scenario{hit=2,enemies={{x=11,y=0}},spot=spot}
  assert(names(c.neural:candidates(c,me,enemies[1],false)).wait,'what walks up to her may still be waited for')
end
do
  -- Static Field checks the distance between integer subtile positions.
  local skills={{name='Static Field',id=42,level=1,mana=9,usable=true}}
  for _,case in ipairs({
    {player={100.125,100.5}, monster={105.875,100.5}, inside=true},
    {player={100.75,100.75}, monster={105,103}, inside=false},
    {player={100.125,100.5}, monster={103.875,104.75}, inside=true},
  }) do
    local c,me,enemies=scenario{skills=skills,enemies={{x=case.monster[1],y=case.monster[2]}}}
    me.x,me.y=case.player[1],case.player[2]
    local offers=names(c.neural:candidates(c,me,enemies[1],false))
    assert((offers['Static Field']~=nil)==case.inside,'wrong Static Field candidate at fractional radius edge')
  end
end
do -- Static Field resolves before the monster moves on the marker frame.
  for _,case in ipairs({'closing','last step','next step','turn','stale','blocked','turn at send','company','outbound'}) do
    local c,me,enemies,calls=scenario{build={range=7,element='lightning',lead_field=true},
      enemies={{x=16.5,y=10.5,area=2}},skills={{name='Static Field',id=42,level=1,mana=9,usable=true}}}
    me.x,me.y=10.5,10.5
    local target,changed=enemies[1],false
    -- At 3/16 subtile per tick, the cell at x=15 is just inside radius 5.
    -- The second target reaches it only after the caster's seventh update.
    if case=='last step' then target.x=17.0625 end
    if case=='next step' then target.x=17.125 end
    if case=='company' then c.boss_last=target.id end
    game.monster_motion=function(id,limit)
      assert(id==target.id and limit==1)
      local turn=case=='turn' or case=='turn at send' and changed
      return {id=id,class_id=1,area=2,game_id=1,frame=case=='stale' and 0 or charon.frame(),
        active=true,mode=2,x=target.x,y=target.y,velocity=768,step_scale=1024,
        direction_x4096=case=='outbound' and 4096 or -4096,direction_y4096=0,
        points={{x=turn and 15 or 12,y=10}}}
    end
    game.cast_animation=function(id)
      assert(id==42)
      return {client_passes=13,speed256=256,markers={{frame=7,kind=1}}}
    end
    map.line_clear=function() return case~='blocked' end
    local decision=c.neural:decide(c,me,target,false)
    local casts=case=='closing' or case=='last step'
    local eligible=casts or case=='turn at send'
    assert((decision.action and decision.action.name=='Static Field' or false)==eligible,case)
    if eligible then
      changed=true
      assert(c.neural:execute(c,me,target,decision)==casts,case)
      assert(calls.casts==(casts and 1 or 0),case)
    end
  end
end
do
  -- A boss left for last is not what Static Field is cast for, until she is alone.
  local old_life=value.life
  value.life=function(u) return u.boss and 1000 or 20 end
  local skills={{name='Charged Bolt',id=38,level=4,mana=4,usable=true,damage=5},
    {name='Static Field',id=42,level=4,mana=9,usable=true,damage=0}}
  local function static(c,me,target)
    for _,a in ipairs(c.neural:candidates(c,me,target,false)) do if a.name=='Static Field' then return a end end
  end
  local c,me,enemies=scenario{hit=2,skills=skills,enemies={{x=6,y=0},{x=3,y=0,boss=true}}}
  local all=static(c,me,enemies[1])
  assert(all and all.damage>200,'with nothing set aside, Static Field counts the boss beside her')
  c.boss_last=enemies[2].id
  local some=static(c,me,enemies[1])
  assert(some and some.damage<10,'with the boss left for last it is worth what it takes from her company, got '..tostring(some and some.damage))
  c.boss_last=nil
  assert(static(c,me,enemies[2]).damage>200,'and alone, as the target, she is what it is cast for')
  -- Only Static Field: a volley is still reckoned on everything it lands on.
  local function bolt(fighter,player,target)
    for _,a in ipairs(fighter.neural:candidates(fighter,player,target,false)) do if a.name=='Charged Bolt' then return a end end
  end
  c,me,enemies=scenario{hit=2,skills=skills,enemies={{x=5,y=0},{x=6,y=0,boss=true}}}
  local with=bolt(c,me,enemies[1])
  c.boss_last=enemies[2].id
  local still=bolt(c,me,enemies[1])
  assert(with and still and math.abs(with.damage-still.damage)<1e-6,'what a volley lands beside its target counts the boss as before')
  value.life=old_life
end
do
  -- Nova, the ring of lightning: on offer when it buys more damage for the
  -- mana than her other spells do from where she stands, which is a pack
  -- around her and never one monster.
  local skills={{name='Charged Bolt',id=38,level=4,mana=4,usable=true,damage=5},
    {name='Nova',id=48,level=1,mana=15,usable=true,damage=10}}
  local c,me,enemies=scenario{hit=2,enemies={{x=3,y=0}},skills=skills}
  assert(not names(c.neural:candidates(c,me,enemies[1],false))['Nova'],
    'one monster is not worth a Nova: the volley buys more for the mana')
  c,me,enemies=scenario{hit=2,skills=skills,
    enemies={{x=4,y=0},{x=-4,y=0},{x=0,y=4},{x=0,y=-4},{x=3,y=3},{x=-3,y=-3},{x=3,y=-3},{x=-3,y=3}}}
  local offered
  for _,a in ipairs(c.neural:candidates(c,me,enemies[1],false)) do if a.name=='Nova' then offered=a end end
  assert(offered and offered.self_cast and offered.attack and offered.damage>=8*10-1e-6,
    'a pack around her is: everything within its reach, each for what it has left to lose')
  c,me,enemies=scenario{hit=2,skills=skills,
    enemies={{x=4,y=0},{x=9,y=0},{x=0,y=9},{x=0,y=-9},{x=9,y=9}}}
  assert(not names(c.neural:candidates(c,me,enemies[1],false))['Nova'],'what stands outside its reach does not count toward it')
end
do
  -- Up beside it: a volley from the next subtile lands nearly whole, and the
  -- step there is hers to take when standing there costs her little.
  local facing={range=7,element='lightning',face=true,aim_bolts=false} -- (by the measured share, as the sorceress)
  local bolt={{name='Charged Bolt',id=38,level=4,mana=4,usable=true,damage=2}}
  local function cast(actions)
    for _,a in ipairs(actions) do if a.name=='Charged Bolt' then return a end end
  end
  local c,me,enemies=scenario{build=facing,hit=1,speed=3,run=3,skills=bolt,enemies={{x=3.5,y=0.5}}}
  local action,actions=selected(c,me,enemies[1])
  assert(names(actions).close and action.name=='close','a weak monster three subtiles off is stepped up to, got '..action.name)
  assert(action.spot.x==2.5 and action.spot.y==0.5,'to the subtile beside it on her side')
  local from_three=cast(actions).target_damage
  local exposure_calls=0
  map.missile_exposure=function(lanes,x,y)
    assert(lanes==c.missile_lanes and x==2.5 and y==0.5)
    exposure_calls=exposure_calls+1
    return 2
  end
  c.build.close_missile_exposure=true
  assert(selected(c,me,enemies[1]).name=='close' and exposure_calls==0,'empty lanes need no endpoint query')
  c.missile_lanes={{x=2.5,y=0,to_x=2.5,to_y=3,hit=100}}
  local under_fire,offered,rows=selected(c,me,enemies[1])
  assert(names(offered).close and under_fire.name~='close' and exposure_calls==1,
    'a projectile crossing the firing position changes the choice while the move remains available')
  for i,candidate in ipairs(offered) do
    if candidate.name=='close' then assert(feature(c,rows[i],'missile_after')==1) end
  end
  -- When the host can price individual lanes, use the actual first leg
  -- in cell centers. The strong arrow misses both paths and a weaker one
  -- only crosses the approach. Waiting and casting stay on the same spot.
  local stay_queries,approaches=0,0
  c.missile_lanes={{x=6,y=1,to_x=6,to_y=2,hit=40,share=.4},
    {x=2.5,y=0,to_x=2.5,to_y=3,hit=5,share=.05}}
  map.missile_loss=function(lanes,x,y,tx,ty,travel)
    assert(lanes==c.missile_lanes and x==me.x and y==me.y)
    if not tx then stay_queries=stay_queries+1;return 0 end
    if tx==2.5 and ty==.5 then
      assert(travel>2.5)
      approaches=approaches+1
      return lanes[2].share
    end
    return 0
  end
  local _,priced,features=selected(c,me,enemies[1])
  assert(stay_queries==1 and approaches>0,'check the player and the requested step for separate missile impacts')
  for i,candidate in ipairs(priced) do
    local cost=feature(c,features[i],'missile_after')
    if candidate.name=='close' then assert(math.abs(cost-.2)<1e-6)
    elseif not candidate.spot then assert(cost==0) end
  end
  assert(exposure_calls==1,'lane cost supersedes the unweighted endpoint check')
  map.missile_loss=nil
  c.build.close_missile_exposure=nil
  assert(selected(c,me,enemies[1]).name=='close' and exposure_calls==1,'control keeps the original scoring')
  c,me,enemies=scenario{hit=1,speed=3,run=3,skills=bolt,enemies={{x=3.5,y=0.5}}}
  assert(not names(c.neural:candidates(c,me,enemies[1],false)).close,'only a build that asks for it')
  c,me,enemies=scenario{build=facing,hit=1,speed=3,run=3,skills=bolt,enemies={{x=1,y=0}}}
  action,actions=selected(c,me,enemies[1])
  assert(not names(actions).close and action.name=='Charged Bolt','beside it already, she casts')
  assert(math.abs(cast(actions).target_damage/from_three-0.85/0.47)<1e-6,'and what lands from there is nearly the whole volley')
  -- What hits hard is not walked up to: the same step, charged what standing there costs.
  c,me,enemies=scenario{build=facing,hit=40,speed=3,run=3,skills=bolt,enemies={{x=3.5,y=0.5}}}
  action=selected(c,me,enemies[1])
  assert(action.name~='close','what would take a great share of her life is not stood beside, got '..action.name)
  -- A step that never ends beside it is given up for a while.
  c,me,enemies=scenario{build=facing,hit=1,speed=3,run=3,skills=bolt,enemies={{x=3.5,y=0.5}}}
  c.follow_plan=function() return true,true end
  for _=1,4 do c.neural:choose(c,me,enemies[1],false) end
  assert(not names(c.neural:candidates(c,me,enemies[1],false)).close,'after three steps that did not get her there')
end
do -- A direct close move may have a clear line and a blocked destination footprint.
  local function fixture(opt_in, player_x)
    local c,me,enemies,calls,advance=scenario{build={range=7,element='lightning',face=true,aim_bolts=false},
      hit=1,speed=3,run=3,skills={{name='Charged Bolt',id=38,level=4,mana=4,usable=true,damage=2}},
      enemies={{x=7839.5,y=8040.5}}}
    me.x,me.y=player_x,8040.5
    c.neural.coordinate_footprint=opt_in
    calls.endpoints=0
    map.line_clear=function() return true end
    map.coordinate_endpoint_clear=function(x,y,prefix)
      calls.endpoints=calls.endpoints+1
      assert(x==7840.5 and y==8040.5 and prefix==true)
      return false
    end
    act.move=function(x,y)
      calls.moves=calls.moves+1
      assert(math.floor(x)==7840 and math.floor(y)==8040)
      return false
    end
    return c,me,enemies[1],calls,advance
  end

  local c,me,target,calls,advance=fixture(false,7841.5)
  for _=1,4 do
    c.neural:choose(c,me,target,false)
    assert(c.neural.last_pick.name=='close')
    advance(500)
  end
  assert(calls.moves==4 and calls.casts==0 and calls.endpoints==0,'option off repeats the incident request')

  for _,player_x in ipairs{7841.5,7843.5} do
    c,me,target,calls,advance=fixture(true,player_x)
    for _=1,4 do
      local action,actions=selected(c,me,target)
      assert(not names(actions).close and action.name=='Charged Bolt','a blocked endpoint must be removed before ranking')
      c.neural:choose(c,me,target,false)
      advance(500)
    end
    assert(calls.moves==0 and calls.casts==4 and calls.endpoints==8,'rechecking a blocked endpoint lets the cast execute')
    assert((c.escape_retry_until or 0)==0,'endpoint admission does not start a retry cooldown')
    map.coordinate_endpoint_clear=function() return true end
    assert(names(c.neural:candidates(c,me,target,false)).close,'a cleared endpoint is offered immediately')
  end

  c,me,target=fixture(true,7841.5)
  map.coordinate_endpoint_clear=function() return nil,'footprint_unavailable' end
  assert(selected(c,me,target).name=='close','unsupported or unavailable capture preserves the candidate')
  map.coordinate_endpoint_clear=nil
  assert(selected(c,me,target).name=='close','an older host preserves the candidate')
  me.x,target.x=0.5,-1.5
  map.coordinate_endpoint_clear=function() error('out-of-range destination must not reach the binding') end
  assert(not names(c.neural:candidates(c,me,target,false)).close)
end
do -- The two observed partial approaches become one priced coordinate move each.
  local saved_volley=bolts.volley
  bolts.volley=function() return 1,0 end -- A poor shot from the standing position makes moving competitive.
  local function offered(c,me,target)
    local actions,rows=c.neural:candidates(c,me,target,false)
    for i,a in ipairs(actions) do if a.name=='close' then return a,rows[i] end end
  end
  for _,case in ipairs{
    {7834.29,8171.68,7834.5,8175.5,8174.5,8173},
    {4883.23,5000.40,4883.5,4997.5,4998.5,4999},
  } do
    local x,y,tx,ty,blocked_y,prefix_y=unpack(case)
    local c,me,enemies,calls=scenario{build={range=7,element='lightning',face=true},
      hit=1,speed=3,run=3,skills={{name='Charged Bolt',id=38,level=4,mana=4,usable=true,damage=2}},
      enemies={{x=tx,y=ty}}}
    me.x,me.y=x,y
    c.neural.coordinate_footprint=true
    map.line_clear=function() return true end
    map.coordinate_endpoint_clear=function() return true end
    local target=enemies[1]
    local exact=assert(offered(c,me,target))
    assert(exact.spot.x==tx and exact.spot.y==blocked_y)

    local cell=math.floor(tx)
    map.coordinate_endpoint_clear=function(gx,gy,want_prefix)
      assert(gx==tx and gy==blocked_y and want_prefix==true)
      return false,cell,prefix_y
    end
    local close,row=offered(c,me,target)
    assert(close and close.spot.x==tx and close.spot.y==prefix_y+0.5 and #close.spot.path==1)
    local walk=math.sqrt((x-tx)^2+(y-prefix_y-0.5)^2)
    local exact_walk=math.sqrt((x-tx)^2+(y-blocked_y)^2)
    assert(math.abs(close.seconds/exact.seconds-walk/exact_walk)<1e-7)
    assert(feature(c,row,'time')==close.seconds and close.rate<exact.rate,'price the shorter walk and actual firing distance')
    c.build.close_missile_exposure=true
    c.missile_lanes={{x=tx,y=blocked_y,to_x=tx,to_y=prefix_y+0.5}}
    map.missile_exposure=function(_,ex,ey)
      assert(ex==tx and ey==prefix_y+0.5,'sample the actual shortened endpoint')
      return 0
    end
    assert(offered(c,me,target).spot.missile_there==0)
    c.missile_lanes={}

    act.move=function(mx,my)
      calls.moves=calls.moves+1
      assert(mx==tx and my==prefix_y+0.5)
      return true
    end
    c.plan={neural=true,x=tx,y=prefix_y+0.5,since=charon.now(),why='neural aim',
      path={{x=tx+1,y=y},{x=tx,y=prefix_y+0.5}}}
    local decision=c.neural:decide(c,me,target,false)
    assert(decision.action.name=='close','the partial approach from '..y..' should win, got '..decision.action.name)
    assert(c.neural:execute(c,me,target,decision))
    assert(not c.neural:execute(c,me,target,decision) and calls.moves==1 and calls.casts==0)

    local start_y=math.floor(y)
    for _,no_gain_y in ipairs{start_y,start_y+(y<ty and -1 or 1)} do
      map.coordinate_endpoint_clear=function() return false,cell,no_gain_y end
      assert(not offered(c,me,target),'the replacement must leave the current cell and get closer')
    end
    map.coordinate_endpoint_clear=function() return false,cell,prefix_y end
    map.line_of_sight=function(_,from_y) return from_y==y end
    assert(not offered(c,me,target),'the shortened position needs a line to the target')
  end
  bolts.volley=saved_volley
end
do
  -- A Lightning Enchanted elite answers every hit with bolts of its own:
  -- striking it costs her, and from beside it most of all.
  local facing={range=7,element='lightning',face=true,aim_bolts=false} -- (by the measured share, as the sorceress)
  local bolt={{name='Charged Bolt',id=38,level=4,mana=4,usable=true,damage=2}}
  local function fixture(enchants)
    local c,me,enemies=scenario{build=facing,hit=1,speed=3,run=3,skills=bolt,
      enemies={{x=3.5,y=0.5,unique=true,enchants=enchants}}}
    game.missile_info=function() return {min=0,max=0,element=2,element_min=3,element_max=5} end
    return c,me,enemies
  end
  local function lethal(c,actions,rows,name)
    for i,a in ipairs(actions) do if a.name==name then return feature(c,rows[i],'lethality_after') end end
  end
  local c,me,enemies=fixture({})
  local _,actions,rows=selected(c,me,enemies[1])
  local plain_cast,plain_close=lethal(c,actions,rows,'Charged Bolt'),lethal(c,actions,rows,'close')
  c,me,enemies=fixture({17})
  local action
  action,actions,rows=selected(c,me,enemies[1])
  local cast,close=lethal(c,actions,rows,'Charged Bolt'),lethal(c,actions,rows,'close')
  assert(cast>plain_cast+0.05,'a cast at it is charged what comes back')
  assert(close>cast+0.2 and close>plain_close+0.3,'and a step up beside it far more: most of its bolts start on top of her')
  assert(action.name~='close','so it is not engaged up close, got '..action.name)
end
do
  -- Frost Nova on her way: only for what could catch her.
  local skills={{name='Charged Bolt',id=38,level=4,mana=4,usable=true,damage=2},
    {name='Frost Nova',id=44,level=1,mana=9,usable=true,damage=2}}
  local pack={{x=2,y=0},{x=0,y=2},{x=-2,y=0}}
  local c,me,enemies=scenario{hit=4,speed=3,run=3,skills=skills,enemies=pack}
  assert(not names(c.neural:candidates(c,me,nil,true))['Frost Nova'],'what she outruns at a walk is not chilled on the way')
  assert(names(c.neural:candidates(c,me,enemies[1],false))['Frost Nova'],'in a fight with them it is on offer')
  c,me,enemies=scenario{hit=4,speed=9,run=9,skills=skills,enemies={{x=2,y=0},{x=0,y=2},{x=-2,y=0}}}
  assert(names(c.neural:candidates(c,me,nil,true))['Frost Nova'],'what is faster than her walk is')
  -- What a chill spares her is by the monster's own cold effect.
  local function relief(cold_effect)
    local fighter,player,targets=scenario{hit=10,speed=3,run=3,skills=skills,cold_effect=cold_effect,
      enemies={{x=2,y=0},{x=0,y=2},{x=-2,y=0}}}
    local actions,rows=fighter.neural:candidates(fighter,player,targets[1],false)
    for i,a in ipairs(actions) do if a.name=='Frost Nova' then return feature(fighter,rows[i],'relief') end end
  end
  assert(relief(-50)>relief(-25)+0.01 and relief(-25)>0,'a monster slowed by half is spared her more than one slowed by a quarter')
end
do
  -- With a healing potion still at work in her she takes no step toward an
  -- elite or its company; she still casts at one from where she stands.
  local facing={range=7,element='lightning',face=true,aim_bolts=false}
  local bolt={{name='Charged Bolt',id=38,level=4,mana=4,usable=true,damage=2}}
  local toward={found=true,x=2,y=0,path={{x=2,y=0}},danger_here=0,danger_there=0,missile_here=0,missile_there=0,
    open_sectors=8,hazard_there=0}
  local function steps(flag,mending,x,company)
    local c,me,enemies=scenario{build=facing,hit=1,speed=3,run=3,skills=bolt,life=60,enemies={{x=x or 5.5,y=0.5,[flag]=true},company},spot=toward}
    game.state=function(kind,_,state) return kind=='player' and state==100 and mending or false end
    local found=names(c.neural:candidates(c,me,enemies[1],false))
    return found.approach or found.close or found.aim or false,found['Charged Bolt']
  end
  assert(steps('unique',false),'an elite is walked up to like another while no potion is at work')
  local walks,casts=steps('unique',true)
  assert(not walks and casts,'with one at work she takes no step toward it, and casts from where she stands')
  assert(not steps('minion',true),'nor toward its company')
  assert(steps('plain',true),'what is no elite is walked up to as ever')
  assert(steps('boss',true,12),'and a boss is not put off')
  local function company() return {x=8,y=1} end
  local _,incumbent_cast=steps('unique',true,9.5,company())
  assert(not incumbent_cast,'the ordinary pilot retains its thin-volley decision')
  facing.healing_volley=true
  local healthy_step,healthy_cast=steps('unique',false,9.5,company())
  local healing_step,healing_cast=steps('unique',true,9.5,company())
  assert(healthy_step and not healthy_cast,'the thin volley yields to an available approach')
  assert(not healing_step and healing_cast,'when healing rules out the approach, score the volley from here')
end
do -- Supported and failed shadow evaluation cannot dispatch or replace baseline decisions.
  local rollout=policy.rollout
  policy.rollout=function() error('zero-contact scenario must skip rollout') end
  for _,fail in ipairs{false,true} do
    local c,me,enemies,calls,advance=scenario{}
    local baseline=selected(c,me,enemies[1]).name
    me.can_act,me.difficulty,me.size_x=true,0,2
    enemies[1].area,enemies[1].mode,enemies[1].size_x=me.area,4,2
    local class=value.monster()
    class.mode_chart,class.attack_missile,class.attack_has_additions,class.attack_moves=0,-1,false,false
    class.attack_min,class.attack_max,class.critical_chance,class.melee_range=1,2,0,0
    value.monster=function() return class end
    game.animation=function() return {ordinary_valid=true,sequence=false,phase256=0,speed256=256,cycle256=4096,
      markers={{frame=4,kind=1}},attack_target_known=true,attack_target_type=0,attack_target_id=me.id} end
    game.attack_chance=function() return {to_hit=100,block=0} end
    game.stat=function() return 0 end
    local captures=0
    map.arrival_field=function()
      captures=captures+1
      if fail then error('injected shadow capture failure') end
      return {close=function() end,project=function(_,spec)
        local candidates={}
        for _,candidate in ipairs(spec.candidates) do
          candidates[#candidates+1]={key=candidate.key,supported=true,contacts={}}
        end
        return {frame=100,player_id=me.id,level=me.area,cell_checks=1,candidates=candidates}
      end}
    end
    local decision=c.neural:decide(c,me,enemies[1],false)
    assert(decision.action.name==baseline and decision.forecast.supported==not fail and calls.casts==0 and calls.moves==0)
    assert(c.neural:execute(c,me,enemies[1],decision) and calls.casts==1 and calls.moves==0)
    assert(c.neural:decide(c,me,enemies[1],false).forecast==nil and captures==1,
      'actual evaluation, not only logging, is rate limited')
    advance(1000)
    assert(c.neural:decide(c,me,enemies[1],false).forecast and captures==2)
    advance(1000)
    charon.wall=function() return 10 end
    c.neural.forecast_deadline=10
    local expired=c.neural:decide(c,me,enemies[1],false)
    assert(expired.forecast.reason=='budget' and captures==2 and calls.casts==1 and calls.moves==0,
      'an expired shadow allowance never captures a scene or sends another command')
    if not fail then
      advance(1000)
      game.command_trace=function(limit) assert(limit==0); return {},100 end
      c.neural.deferred_forecast,c.neural.forecast_deadline=true,18
      store.set('bench.forecast_admission_trace',true)
      local staged=c.neural:decide(c,me,enemies[1],false)
      assert(staged.shadow_forecast.ticket and not staged.forecast and not c.neural.pending_forecast)
      local admission=c.neural.forecast_admission
      assert(admission.context.frame==100 and #admission.rows==1 and admission.rows[1][1]==enemies[1].id
        and admission.rows[1][4]=='admitted','the real deferred prepare freezes admission before dispatch')
      assert(captures==2 and calls.casts==1)
      assert(c.neural:execute(c,me,enemies[1],staged) and calls.casts==2 and captures==2,
        'choose and dispatch before capturing the projection grid or computing risk')
      assert(c.neural:resolve_forecast().supported and captures==3 and calls.casts==2)
      assert(not c.neural:resolve_forecast() and not c.neural.pending_forecast and captures==3)
      advance(1000)
      store.set('bench.forecast_melee_geometry',true)
      local geometry=c.neural:decide(c,me,enemies[1],false)
      assert(geometry.action.name==staged.action.name and geometry.shadow_forecast.ticket and captures==3)
      assert(c.neural:execute(c,me,enemies[1],geometry) and calls.casts==3 and captures==3)
      local logged,old_print=nil,print
      print=function(line) logged=line end
      local compared=c.neural:resolve_forecast()
      print=old_print
      assert(compared.scope=='conditional_pending_melee_geometry' and captures==4)
      assert(logged:find('forecast: melee contact geometry',1,true) and logged:find('in_range=0',1,true)
        and not logged:find('hp=',1,true) and not logged:find('risk_ms=',1,true))
    end
  end
  policy.rollout=rollout
end
do
  local c,me,_,calls,advance=scenario{}
  local neural=c.neural
  neural.deferred_escape=true
  local local_path={{x=0,y=-1},{x=0,y=-2}}
  local far_path={{x=1,y=0},{x=2,y=0},{x=3,y=0},{x=4,y=0},{x=4,y=1}}
  map.safe_spot=function(options)
    assert(options.radius==24,'the immediate controller must not run the broad search')
    calls.searches=calls.searches+1
    return {found=true,path=local_path,missile_here=1}
  end
  local checked,blocked,closed
  local revision=1
  local wall, steps=10,0
  charon.wall=function() return wall end
  map.evaluate_safe_leg=function(options,path)
    assert(options.risk and options.clearance==1 and not options.target)
    checked=path
    local last=path[#path]
    if blocked and last.x>0 then return nil,'blocked' end
    return {found=true,path=path,x=last.x,y=last.y,risk_here=1,
      risk_there=last.x>0 and 0.1 or 0.2,loss_there=0.01,travel_seconds=0.14,
      game_id=1,capture_frame=charon.frame(),player_id=me.id,area=me.area,
      anchor_x=math.floor(me.x),anchor_y=math.floor(me.y),map_revision=revision}
  end
  map.begin_safe_spot=function(options)
    assert(options.radius==60 and not options.target)
    return {step=function(_,work,ms)
        assert(work==32768 and ms==8,'pass the remaining wall time to native search')
        steps=steps+1
        if steps==1 then wall=wall+ms end
        return 'complete'
      end,close=function() closed=true end,
      result=function() return {found=true,path=far_path,game_id=1,player_id=me.id,area=me.area,
        anchor_x=0,anchor_y=0,risk_there=900} end}
  end
  assert(neural:routes(c,me).y==-2,'an immediate escape exists before publication')
  neural:advance_escape(me,10)
  assert(not neural.escape_job,'an expired budget does not start capture')
  neural:advance_escape(me,18)
  advance(40); neural:advance_escape(me,18)
  assert(neural.escape_job and not closed and not neural.escape_result,'publication yields at the deadline')
  advance(40); neural:advance_escape(me,26)
  assert(closed and neural:routes(c,me).x==4 and #checked==4,'the first straight leg uses fresh cost')
  me.x=2
  assert(neural:routes(c,me).x==4 and #checked==2 and checked[1]==far_path[3],'advance from the current path cell')
  me.x=0
  local function offer()
    return {owner=neural,combat=c,at=charon.now(),frame=charon.frame(),player=me.id,area=me.area,
      player_type=me.type,player_class=me.class_id,player_name=me.name,global=true,
      action={name='escape',spot=neural:routes(c,me)}}
  end
  local pushes=0
  act.move_observed=function() error('fixture dispatches through its follow_plan stub') end
  c.follow_plan=function(self,player,requires_proof)
    assert(requires_proof and player==me and self.plan.x==4)
    pushes=pushes+1
    return true,true
  end
  local stale=offer()
  blocked=true
  assert(not neural:execute(c,me,nil,stale) and pushes==0,'recheck the selected leg before dispatch')
  blocked=false
  local retired=offer()
  retired.action.witness={spot=retired.action.spot}
  revision=2
  assert(not neural:execute(c,me,nil,retired) and pushes==0,'a retired contact field cannot authorize dispatch')
  local current=offer()
  current.action.witness={spot=current.action.spot}
  assert(neural:execute(c,me,nil,current) and pushes==1,'dispatch the rechecked leg with receipt proof')
  assert(not neural:execute(c,me,nil,current) and pushes==1,'do not retry a used decision')
  do -- A checked field leg retains distinct native and Lua decision stamps.
    local evaluate=map.evaluate_safe_leg
    local native,stale
    charon.client_frame=function() return native end
    map.evaluate_safe_leg=function(...)
      local fresh,reason=evaluate(...)
      if fresh then fresh.capture_frame=native and native-(stale and 1 or 0) end
      return fresh,reason
    end
    for _,case in ipairs{'offset','aligned','stale capture','advanced native','unavailable','revision','scope'} do
      native=charon.frame()+(case=='aligned' and 0 or 917)
      stale=case=='stale capture'
      local decision=offer()
      decision.native_frame,decision.game_id=native,1
      decision.action.witness={spot=decision.action.spot,capture_frame=native,script_frame=decision.frame}
      if case=='advanced native' then native=native+1
      elseif case=='unavailable' then native=nil
      elseif case=='revision' then revision=revision+1
      elseif case=='scope' then charon.game_id=function() return 2 end end
      local before=pushes
      local valid=case=='offset' or case=='aligned'
      assert(neural:execute(c,me,nil,decision)==valid and pushes==before+(valid and 1 or 0),
        'checked coordinate dispatch needs current clock domains and scope: '..case)
      charon.game_id=function() return 1 end
    end
    map.evaluate_safe_leg=evaluate
    charon.client_frame=nil
  end
  me.x=0; blocked=true
  assert(neural:routes(c,me).y==-2,'fresh collision refusal falls back to the local leg')
  blocked=false; neural.escape_result.player_id=me.id+1
  assert(neural:routes(c,me).y==-2 and not neural.escape_result,'retire proposals for another player')
  neural:cancel_escape()
  assert(not neural.escape_request,'retirement clears the capture request')
end
do -- Equal clocks and cell identity do not preserve a fractional dispatch prefix.
  for _,native_api in ipairs{false,true} do
    for _,pose in ipairs{'original','same cell shifted','other cell'} do
      local c,me=scenario{enemies={}}
      local controller=c.neural
      me.x,me.y=.5,.5
      local frame=charon.frame()
      local native=frame+(native_api and 917 or 0)
      if native_api then charon.client_frame=function() return native end end
      local path={{x=1,y=0},{x=2,y=0},{x=3,y=0},{x=4,y=0}}
      local spot={found=true,x=4,y=0,path=path,options={},travel_seconds=.3,
        risk_here=1,risk_there=0,danger_here=1,anchor_x=0,anchor_y=0,
        capture_frame=native,game_id=1,player_id=me.id,area=me.area,map_revision=7}
      map.evaluate_safe_leg=function() return spot end
      local sent=0
      c.follow_plan=function() sent=sent+1;return true,true end
      local decision={owner=controller,combat=c,at=charon.now(),frame=frame,native_frame=native,game_id=1,
        player=me.id,area=me.area,player_type=me.type,player_class=me.class_id,player_name=me.name,
        global=true,action={name='escape',spot=spot}}
      assert(c.tactical_leg(me,path).x==4)
      if pose=='same cell shifted' then
        me.x=0
        assert(math.floor(me.x)==spot.anchor_x and c.tactical_leg(me,path).x==3,
          'same-cell fractional displacement changes the endpoint actually sent')
      elseif pose=='other cell' then me.x=1.5 end
      local valid=pose=='original'
      assert(controller:execute(c,me,nil,decision)==valid and sent==(valid and 1 or 0),
        'checked endpoint must match the caller pose and real send preview: '..pose)
    end
  end
end

do -- A cached escape can finish between searches, even at a fractional pose.
  local c,me=scenario{enemies={}}
  local controller=c.neural
  controller.coordinate_footprint=true
  me.x,me.y=10.9,20.9
  local reached={found=true,x=10,y=20,path={{x=10,y=20}},danger_here=0,missile_here=0}
  map.safe_spot=function(options)
    assert(not options.coordinate_footprint,'already at the escape goal: no alternate search')
    return reached
  end
  map.evaluate_safe_leg=function() error('there is no pending leg to validate') end
  local escape,_,proof=controller:routes(c,me,nil,nil,nil,true)
  assert(escape==reached and not proof)
end
do -- The experimental global dodge checks the exact prefix and can replan its first direction.
  for _,scope in ipairs{'blocked','clear_after_turn','shifted_clear','shifted_gap','footprint_unavailable','missing_proof','disabled','no_alternate','blocked_at_send',
    'offset','aligned','stale_native','nil_native','changed_native','revision_at_send','refused','unrelated_clock',
    'native_stale','native_not_in_game','alternate_stale','alternate_not_in_game'} do
    local c,me=scenario{enemies={}}
    local controller=c.neural
    controller.coordinate_footprint=scope~='disabled' and scope~='unrelated_clock'
    local clock_case=scope=='offset' or scope=='aligned' or scope=='stale_native' or scope=='nil_native'
      or scope=='changed_native' or scope=='revision_at_send' or scope=='refused'
    local native=charon.frame()+(scope=='aligned' and 0 or 917)
    local clock_reads=0
    if clock_case or scope=='unrelated_clock' then
      charon.client_frame=function() clock_reads=clock_reads+1;if scope~='nil_native' then return native end end
    end
    me.x,me.y,me.class_id=7646.5,8159.5,1
    c.target_id=nil
    c.missile_lanes={{hit=100}}
    local south,west={x=7646,y=8160},{x=7645,y=8159}
    local searches,checks,sent=0,0,0
    local raw={found=true,x=7648,y=8160,path={south,{x=7647,y=8160},{x=7648,y=8160}},
      danger_here=8,danger_there=0,missile_here=1,missile_there=0}
    if scope=='shifted_clear' or scope=='shifted_gap' then
      raw.anchor_x,raw.anchor_y=7647,8159
      if scope=='shifted_gap' then
        south.x=7648
        raw.x,raw.y=7649,8161
        raw.path={south,{x=7648,y=8161},{x=7649,y=8161}}
      end
    end
    local alternate={found=scope~='no_alternate',x=west.x,y=8157,path={west,{x=west.x,y=8158},{x=west.x,y=8157}},
      danger_here=8,danger_there=0,missile_here=1,missile_there=0}
    map.safe_spot=function(options)
      if not options.coordinate_footprint then return raw end
      searches=searches+1
      assert(options.radius==12 and options.missiles==c.missile_lanes)
      return alternate
    end
    map.evaluate_safe_leg=function(options,path)
      checks=checks+1
      assert(options.coordinate_footprint and #path==1)
      local endpoint=path[1]
      if scope=='native_stale' or scope=='native_not_in_game' then
        return nil,scope=='native_stale' and 'stale' or 'not_in_game'
      end
      if endpoint==west and (scope=='alternate_stale' or scope=='alternate_not_in_game') then
        return nil,scope=='alternate_stale' and 'stale' or 'not_in_game'
      end
      if endpoint==south and scope=='shifted_gap' then return nil,'not_adjacent' end
      if endpoint==south and not clock_case and scope~='clear_after_turn' and scope~='shifted_clear' and scope~='missing_proof' then
        return nil,scope=='footprint_unavailable' and scope or 'blocked'
      end
      assert(endpoint==west or endpoint==south)
      if scope=='blocked_at_send' and checks==3 then return nil,'blocked' end
      if scope=='changed_native' and checks==2 then native=native+1 end
      return {found=true,x=endpoint.x,y=endpoint.y,path=path,travel_seconds=1/14,
        coordinate_footprint=scope~='missing_proof',
        risk_here=1,risk_there=1.1,danger_here=8,danger_there=8.8,missile_here=1,missile_there=1,
        game_id=1,capture_frame=clock_case and native-(scope=='stale_native' and 1 or 0) or charon.frame(),
        map_revision=scope=='revision_at_send' and checks>=2 and 8 or 7,
        player_id=me.id,area=me.area,anchor_x=7646,anchor_y=8159}
    end
    act.move=function(x,y)
      local endpoint=scope=='blocked' and west or south
      assert(x==endpoint.x and y==endpoint.y)
      sent=sent+1
      return scope~='refused'
    end
    act.move_observed=function() error('ordinary escape should not enter field-witness dispatch') end
    if scope=='blocked' then
      assert(controller:dodge(c,me) and searches==1 and checks==3 and sent==1)
      assert(c.plan.path==alternate.path and c.plan.y==alternate.y)
    elseif scope=='clear_after_turn' or scope=='shifted_clear' or scope=='offset' or scope=='aligned' then
      local decision=controller:decide(c,me,nil,true)
      assert(decision.action.name=='escape' and decision.action.spot==raw and decision.action.seconds>2/14)
      assert(controller:execute(c,me,nil,decision) and searches==0 and checks==2 and sent==1)
      assert(c.plan.path==raw.path and c.plan.x==raw.x)
    elseif clock_case then
      assert(not controller:dodge(c,me) and not c.plan and sent==(scope=='refused' and 1 or 0),scope)
      if scope=='refused' then assert(c.escape_retry_until>charon.now(),'native refusal retains retry behavior') end
    elseif scope=='native_stale' or scope=='native_not_in_game' then
      assert(not controller:dodge(c,me) and searches==0 and checks==1 and sent==0 and not c.plan,
        'explicit native context refusal cannot downgrade to an uncredentialed raw path: '..scope)
    elseif scope=='alternate_stale' or scope=='alternate_not_in_game' then
      assert(not controller:dodge(c,me) and searches==1 and checks==2 and sent==0 and not c.plan,
        'alternate context refusal cannot dispatch either raw path: '..scope)
    elseif scope=='blocked_at_send' then
      assert(not controller:dodge(c,me) and searches==1 and checks==3 and sent==0 and not c.plan)
    elseif scope=='no_alternate' then
      assert(not controller:dodge(c,me) and searches==1 and checks==1 and sent==0)
    else
      local expected_checks=(scope=='disabled' or scope=='unrelated_clock') and 0 or 1
      assert(controller:dodge(c,me) and searches==0 and checks==expected_checks and sent==1)
      if scope=='unrelated_clock' then assert(clock_reads==0,'plain movement does not read the native clock') end
    end
  end
end
do -- Watch g2 f27071: a close portal landing has a checked way out before Static.
  local life=value.life
  value.life=function() return 1024 end
  local skills={{name='Charged Bolt',id=38,level=4,mana=10,usable=true,damage=5},
    {name='Static Field',id=42,level=1,mana=9,usable=true,damage=0}}
  local contact_cases={['contact return']=true,['corner outside']=true,['company']=true,['company policy']=true,
    ['missing receipt']=true,['stale receipt']=true,['wrong owner']=true,['cleared state']=true,
    ['changed boss']=true,['higher dispatch risk']=true,['toward boss']=true}
  for _,case in ipairs{'safe','same risk','unavailable','blocked at dispatch','expired','distant','shooter',
    'contact return','corner outside','company','company policy','missing receipt','stale receipt','wrong owner','cleared state',
    'changed boss','higher dispatch risk','toward boss'} do
    local contact=contact_cases[case]
    local units={{x=(contact or case=='distant') and 14.9 or 12.7,y=10.5,boss=true,ranged=case=='shooter'}}
    if case=='company' then units[2]={x=11,y=10,area=37} end
    local c,me,enemies,calls=scenario{hit=18,skills=skills,enemies=units}
    local target=enemies[1]
    me.x,me.y,me.area,me.size_x=10.5,10.5,37,2
    target.life_percent,target.area=36,me.area
    if contact then
      target.class_id,target.size_x=156,3
      if case=='corner outside' then target.x,target.y=15,14 end
      if case=='company policy' then c.boss_last=target.id end
      if case~='missing receipt' then
        c.boss_contact_return={boss=target.id,player=case=='wrong owner' and 99 or me.id,game=1,
          frame=charon.frame()-(case=='stale receipt' and 75 or 16)}
      end
      game.state=function(kind,id,state) return kind=='player' and id==me.id and state==102 and case~='cleared state' end
    else
      c.reentry_frame=charon.frame()-(case=='expired' and 1 or 0)
    end
    local native_frame=charon.frame()+917
    charon.client_frame=function() return native_frame end
    local point={x=case=='toward boss' and 11 or 9,y=10}
    local raw={found=true,x=point.x,y=point.y,path={point},danger_here=0,danger_there=0,hazard_there=0}
    map.safe_spot=function(options)
      assert(not options.coordinate_footprint,'reentry uses an existing search result')
      return raw
    end
    local checked=0
    map.evaluate_safe_leg=function(options,path)
      checked=checked+1
      assert(options.coordinate_footprint and #path==1 and path[1]==point)
      if case=='unavailable' or (case=='blocked at dispatch' and checked==2) then return nil,'blocked' end
      return {found=true,path=path,x=point.x,y=point.y,coordinate_footprint=true,travel_seconds=1/14,
        risk_here=0.3,risk_there=(case=='same risk' or case=='higher dispatch risk' and checked==2) and 0.3 or 0.1,
        game_id=1,capture_frame=native_frame,map_revision=7,player_id=me.id,area=me.area,anchor_x=10,anchor_y=10}
    end
    act.move_observed=function(x,y,walk)
      assert(x==point.x and y==point.y)
      calls.moves=calls.moves+1
      return true,{status='active_exact',same_context=true,matched_before=false,game_id=1,
        frame=native_frame,player_id=me.id,area=me.area,x=x,y=y,walk=walk}
    end
    local decision=c.neural:decide(c,me,target,false)
    if case=='corner outside' then
      assert(not decision.escape_preference and checked==0,case)
    else
      assert(decision.action.name=='Static Field',case)
    end
    if case=='changed boss' then
      game.unit=function() return {id=target.id,class_id=156,area=37,size_x=3,x=16.2,y=10.5,
        type='monster',alive=true,owner=-1,attackable=true} end
    end
    assert(c.neural:execute(c,me,target,decision),case)
    local escapes=case=='safe' or case=='contact return'
    assert(calls.moves==(escapes and 1 or 0) and calls.casts==(escapes and 0 or 1),case)
    if escapes or case=='blocked at dispatch' or case=='higher dispatch risk' then assert(checked==2,case) end
    if case=='expired' or case=='distant' or case=='shooter' then assert(checked==0) end
  end
  value.life=life
end
do -- The optional longer shot competes with movement only in a clear Andariel duel.
  for _,case in ipairs{'clear','off','other monster','company','engagement boundary','waiting','blocked',
      'old game','new company','retargeted','moved','closed lane','cast refused','short'} do
    local c,me,units,calls,advance=scenario{enemies={{x=30.5,y=10.5,boss=true,size_x=3}},
      build={range=7,element='fire',clear_fire_bolt=case~='off'},cast_refused=case=='cast refused',
      skills={{name='Fire Bolt',id=36,level=1,mana=3,usable=true,damage=10}}}
    local target=units[1]
    me.x,me.y,me.area=10.5,10.5,37
    target.area,target.class_id=37,case=='other monster' and 1 or 156
    if case=='short' then target.x=17.5 elseif case=='engagement boundary' then target.x=40.5 end
    local function add_company()
      units[2]={id=2,type='monster',class_id=22,alive=true,attackable=true,owner=-1,area=37,x=10.5,y=11.5}
    end
    if case=='company' then add_company() end
    local blocked=case=='blocked'
    map.line_of_sight=function() return not blocked end
    local admitted
    c.neural.rank=function(_,actions)
      local scores,fire,wait={}
      for i,a in ipairs(actions) do
        scores[i]=0
        if a.name=='Fire Bolt' then fire=i elseif a.name=='wait' then wait=i end
      end
      admitted=fire and actions[fire]
      return (case~='waiting' and fire or wait),scores
    end
    local decision=c.neural:decide(c,me,target,false)
    local eligible=case~='off' and case~='other monster' and case~='company' and case~='engagement boundary' and case~='blocked'
    assert((admitted~=nil)==eligible and calls.casts==0,'clearfire admission '..case)
    if eligible then
      assert((admitted.clearfire~=nil)==(case~='short'),case)
      if case=='old game' then charon.game_id=function() return 2 end end
      if case=='new company' then add_company() end
      if case=='retargeted' then game.unit=function() return nil end end
      if case=='moved' then target.x=target.x-1 end
      if case=='closed lane' then blocked=true end
      local sent=case=='clear' or case=='short' or case=='cast refused'
      assert(c.neural:execute(c,me,target,decision)==(sent and case~='cast refused'),case)
      assert(calls.casts==(sent and 1 or 0) and calls.skill==(sent and 36 or nil),case)
      assert(not c.neural:execute(c,me,target,decision) and calls.casts==(sent and 1 or 0),case)
      if sent then
        advance(600)
        c.neural:decide(c,me,target,false)
        assert((admitted~=nil)==(case~='clear'),'unchanged long shot after '..case)
        if case=='clear' then
          target.life,target.max_life,target.life_percent=0,32768,0 -- Displayed zero alone does not prove death.
          local finish=c.neural:decide(c,me,target,false)
          assert(admitted and c.neural:execute(c,me,target,finish) and calls.casts==2)
          advance(600)
          c:disengage()
          target.x=30.125
          c.neural:decide(c,me,target,false)
          assert(not admitted,'unchanged cells and 0% must not produce an endless volley')
          target.x=29.875
          c.neural:decide(c,me,target,false)
          assert(admitted,'a fresh target cell can change the ray')
          target.x,me.y=30.5,11.5
          c.neural:decide(c,me,target,false)
          assert(admitted,'a new firing cell can change the ray')
        end
      end
    end
  end
end
do -- Early Fire Bolt enters ordinary ranking only on a held, verified pursuit line.
  for _,case in ipairs{'clear','loses ranking','absent marker','blocked lane','company','geometry',
      'turn','contact','late marker','walking caster','pending interaction','motion changed','blocked at send'} do
    local enemies={{x=18.5,y=10.5,boss=true,size_x=3}}
    if case=='company' then enemies[2]={x=11.5,y=10.5,area=37} end
    local c,me,targets,calls=scenario{enemies=enemies,hit=4,
      build={range=7,element='fire',early_fire_bolt=true},
      skills={{name='Fire Bolt',id=36,level=1,mana=3,usable=true,damage=10}}}
    local target=targets[1]
    me.x,me.y,me.area,me.size_x=10.5,10.5,37,2
    target.area,target.class_id=37,156
    if case=='contact' then target.x=18.375 elseif case=='late marker' then target.x=19.5 end
    local frame,native=charon.frame(),charon.frame()+917
    charon.client_frame=function() return native end
    c.boss_spacing_frame,c.boss_spacing_id=frame,target.id
    local changed=false
    game.monster_motion=function(id,limit)
      assert(id==target.id and limit==1)
      return {id=id,class_id=156,area=37,frame=native,game_id=1,active=true,mode=15,
        x=target.x+(case=='motion changed' and changed and 0.125 or 0),y=target.y,velocity=768,step_scale=1024,
        direction_x4096=-4096,direction_y4096=case=='geometry' and 1 or 0,
        points={{x=case=='turn' and 16 or 12,y=10}}}
    end
    game.motion=function()
      return {frame=native,game_id=1,player_id=me.id,area=37,mode=1,active=case=='walking caster',
        pending_action=case=='pending interaction' and 1 or 0,queued_action=0}
    end
    local animation_reads=0
    game.cast_animation=function(id)
      assert(id==36)
      animation_reads=animation_reads+1
      return {client_passes=13,speed256=256,markers=case=='absent marker' and {} or {{frame=7,kind=1}}}
    end
    map.line_clear=function() return case~='blocked lane' and not (case=='blocked at send' and changed) end
    local admitted
    c.neural.rank=function(_,actions)
      local scores,fire,wait={}
      for i,a in ipairs(actions) do
        scores[i]=0
        if a.name=='Fire Bolt' then fire=i elseif a.name=='wait' then wait=i end
      end
      admitted=fire and actions[fire]
      return (case~='loses ranking' and fire or wait),scores
    end
    local decision=c.neural:decide(c,me,target,false)
    local eligible=case=='clear' or case=='loses ranking' or case=='motion changed' or case=='blocked at send'
    assert((admitted~=nil)==eligible and calls.casts==0 and not calls.skill,case)
    if eligible then
      assert(admitted.earlyfire and admitted.earlyfire.release==7 and admitted.earlyfire.at_marker<=7
        and admitted.seconds==13/25 and admitted.target_damage>0 and animation_reads==1,case)
    end
    changed=true
    assert(c.neural:execute(c,me,target,decision)==(case=='clear'),case)
    assert(calls.casts==(case=='clear' and 1 or 0),case)
    if case=='clear' then assert(calls.skill==36 and calls.standstill and animation_reads==2,case)
    else assert(not calls.skill,case) end
  end
end
do -- A pursuing Andariel can defer a companion cast only for a checked retreat.
  for _,case in ipairs{'clear','blocked','changed motion','wrong boss','wrong area','not engaged',
      'unseen','moving away','already close','too far','closer endpoint'} do
    local c,me,enemies,calls=scenario{enemies={{x=11.5,y=10.5},{x=17,y=10.5,boss=true}},hit=4}
    c.build.prefer_boss_spacing=true
    local target,boss=enemies[1],enemies[2]
    me.x,me.y,me.area=10.5,10.5,37
    target.area,boss.area,boss.class_id=37,37,156
    if case=='already close' then boss.x=13.5 elseif case=='too far' then boss.x=25 end
    local native=charon.frame()+917
    charon.client_frame=function() return native end
    if case~='not engaged' then c.boss_spacing_frame,c.boss_spacing_id=charon.frame(),boss.id end
    local snapshots=0
    game.monster_motion=function(id,limit)
      assert(id==boss.id and limit==1)
      snapshots=snapshots+1
      return {game_id=1,frame=native,id=case=='wrong boss' and target.id or id,class_id=boss.class_id,
        area=case=='wrong area' and 36 or 37,active=true,mode=15,x=boss.x,y=boss.y,velocity=1200,step_scale=1024,
        direction_x4096=(case=='moving away' or case=='changed motion' and snapshots==2) and 4096 or -4096,
        direction_y4096=0}
    end
    map.line_of_sight=function(_,_,x) return case~='unseen' or x~=boss.x end
    local point={x=case=='closer endpoint' and 11 or 9,y=10}
    local raw={found=true,x=point.x,y=point.y,path={point},danger_here=0,danger_there=0,hazard_there=0}
    map.safe_spot=function() return raw end
    local checked=0
    map.evaluate_safe_leg=function(options,path)
      checked=checked+1
      assert(options.coordinate_footprint and #path==1 and path[1]==point)
      if case=='blocked' and checked==2 then return nil,'blocked' end
      return {found=true,path=path,x=point.x,y=point.y,coordinate_footprint=true,travel_seconds=1/14,
        risk_here=0.3,risk_there=0.1,game_id=1,capture_frame=native,map_revision=7,
        player_id=me.id,area=me.area,anchor_x=10,anchor_y=10}
    end
    act.move_observed=function(x,y,walk)
      assert(x==point.x and y==point.y)
      calls.moves=calls.moves+1
      return true,{status='active_exact',same_context=true,matched_before=false,game_id=1,
        frame=native,player_id=me.id,area=me.area,x=x,y=y,walk=walk}
    end
    local cast_at=act.cast_at
    act.cast_at=function(hand,unit,standstill)
      assert(unit.id==target.id,'the regular combat target must remain the companion')
      return cast_at(hand,unit,standstill)
    end
    c.neural.rank=function(_,actions)
      local scores={}
      local cast
      for i,a in ipairs(actions) do
        scores[i]=0
        if a.name=='Charged Bolt' then cast=i end
      end
      return assert(cast,case),scores
    end
    local decision=c.neural:decide(c,me,target,false)
    assert(decision.target==target.id and decision.action.name=='Charged Bolt',case)
    assert(c.neural:execute(c,me,target,decision),case)
    assert(calls.moves==(case=='clear' and 1 or 0) and calls.casts==(case=='clear' and 0 or 1),case)
    if case=='clear' or case=='blocked' then assert(checked==2 and snapshots==2,case) end
    if case=='changed motion' then assert(checked==1 and snapshots==2,case) end
    if case=='not engaged' then assert(checked==0 and snapshots==0,case) end
  end
end
do -- When a retreat cell has been reached, a late inward step can lose the next firing position.
  local spot={found=true,x=14,y=10,path={{x=14,y=10}},danger_here=0,danger_there=0,hazard_there=0}
  local skill={name='Fire Bolt',id=36,level=1,mana=5,usable=true,damage=40}
  for _,case in ipairs{'radial','across','blocked','company','current cast','changed owner','unsafe','expiry',
      'still moving inward','reached retreat cell'} do
    local enemies={{x=18.1,y=10.5,boss=true}}
    if case=='company' then enemies[2]={x=12,y=10.5} end
    if case=='current cast' then enemies[1].x=17.4 end
    local c,me,targets,calls,advance=scenario{enemies=enemies,skills={skill},spot=spot,
      build={range=7,element='fire',wait_boss_pursuit=true}}
    local boss=targets[1]
    me.x,me.y,me.area=10.5,10.5,37
    boss.area,boss.class_id=37,156
    local first=charon.frame()
    charon.frame=function() return first+math.floor((charon.now()-10000)/40) end
    local native=function() return charon.frame()+800 end
    charon.client_frame=native
    c.boss_spacing_frame,c.boss_spacing_id=charon.frame(),boss.id
    local id=1
    charon.game_id=function() return id end
    act.move_observed=function() error('pursuit wait has no checked escape here') end
    local blocked,unsafe=false,false
    map.line_clear=function(_,_,x) return not blocked or x==boss.x end
    map.hazard_clear=function() return not unsafe end
    game.monster_motion=function(owner,limit)
      assert(owner==boss.id and limit==1)
      return {game_id=id,frame=native(),id=owner,class_id=156,area=37,active=true,mode=15,x=boss.x,y=boss.y,
        velocity=1400,step_scale=1024,direction_x4096=case=='across' and -32 or -4096,
        direction_y4096=case=='across' and 4096 or 0,points={{x=13,y=10}}}
    end
    if case=='still moving inward' or case=='reached retreat cell' then
      me.mode=3
      local cell=case=='still moving inward' and 14 or 10
      game.motion=function()
        return {active=true,frame=native(),game_id=id,player_id=me.id,area=37,mode=3,target_token_present=false,
          pending_action=0,queued_action=0,target_x=cell,target_y=10,end_x=cell,end_y=10,goal_x=cell,goal_y=10,
          waypoint_x=cell,waypoint_y=10}
      end
    end
    local choose_cast=case=='current cast'
    c.neural.rank=function(_,actions)
      local pick,scores=nil,{}
      for i,a in ipairs(actions) do
        scores[i]=0
        if choose_cast and a.name=='Fire Bolt' or not choose_cast and (a.name=='approach' or a.name=='close') then pick=i end
      end
      return assert(pick,case),scores
    end
    local decision=c.neural:decide(c,me,boss,false)
    if case=='blocked' then blocked=true end
    if case=='unsafe' then unsafe,c.ground_hazards=true,{{}} end
    assert(c.neural:execute(c,me,boss,decision),case)
    local held=case=='radial' or case=='changed owner' or case=='expiry' or case=='reached retreat cell'
    assert((c.neural.pursuit_wait~=nil)==held and calls.moves==((held or choose_cast) and 0 or 1)
      and calls.casts==(choose_cast and 1 or 0),case)
    if held then
      local due=c.neural.pursuit_wait.due
      advance(40)
      c.boss_spacing_frame=charon.frame()
      if case=='changed owner' then c.boss_spacing_id=2 end
      assert(c.neural:execute(c,me,boss,c.neural:decide(c,me,boss,false)),case)
      if case=='changed owner' then
        assert(calls.moves==1 and not c.neural.pursuit_wait,case)
      else
        assert(calls.moves==0 and c.neural.pursuit_wait.due==due,case)
      end
      if case=='expiry' then
        advance(due-charon.now())
        c.boss_spacing_frame=charon.frame()
        assert(c.neural:execute(c,me,boss,c.neural:decide(c,me,boss,false)),case)
        assert(calls.moves==1 and not c.neural.pursuit_wait,case)
      elseif case=='radial' then
        advance(due-charon.now())
        c.boss_spacing_frame=charon.frame()
        boss.x,choose_cast=17.3,true
        assert(c.neural:execute(c,me,boss,c.neural:decide(c,me,boss,false)),case)
        assert(calls.casts==1 and calls.moves==0 and not c.neural.pursuit_wait,case)
      end
    end
  end
end
do
  local c,me,enemies,calls,advance=scenario{}
  local neural,target=c.neural,enemies[1]
  local escape={found=false,missile_here=1}
  local approach={found=true,x=target.x,y=target.y}
  local pairs=0
  neural.deferred_escape=true
  map.safe_spot_pair=function(options)
    assert(options.radius==24 and options.target.x==target.x and options.range==7 and options.range_weight==4)
    pairs=pairs+1
    return escape,approach
  end
  map.safe_spot=function(options)
    calls.searches=calls.searches+1
    return options.target and approach or escape
  end
  local e,a=neural:routes(c,me,target,7)
  assert(e.missile_here==1 and a==approach and pairs==1 and calls.searches==0)
  local broad=neural.escape_request.options
  assert(not broad.target and not broad.range and not broad.range_weight,
    'the deferred escape must retain the unaimed view of the shared search')
  assert(select(2,neural:routes(c,me,target,7))==approach and pairs==1 and calls.searches==0)
  neural:routes(c,me,target,8)
  assert(pairs==1 and calls.searches==1 and not neural.escape_request.options.target,
    'a new aim with a cached escape still uses the single approach query')
  advance(1000)
  map.safe_spot_pair=nil
  assert(select(2,neural:routes(c,me,target,7))==approach and calls.searches==3,
    'an older binding retains the two searches')
end
for name,fn in pairs(saved) do value[name]=fn end
policy=saved_policy
if policy and policy.bolt_intercept then
  local positions=assert(policy.bolt_positions)
  local here={x=100.5,y=100.5,delay=0}
  do
    local stationary={{x=106.5,y=100.5,size_x=2}}
    local path={release=7,dx=0,dy=0,click_radius=20}
    local far=assert(policy.bolt_intercept(here,stationary,7,path))
    assert(far.x==120 and far.y==100 and far.primary==3 and far.direct_primary==0)
    local row=assert(positions({here},stationary,7,path))[1]
    assert(row.x==far.x and row.y==far.y and row.primary==far.primary)
    path.max_ms=0
    local no,reason=policy.bolt_intercept(here,stationary,7,path)
    assert(no==nil and reason=='budget')
    for _,radius in ipairs{0,-1,21,1.5,'20',false} do
      path.click_radius=radius
      assert(not pcall(policy.bolt_intercept,here,stationary,7,path))
      assert(not pcall(positions,{here},stationary,7,path))
    end
  end
  local later={x=100.5,y=100.5,delay=4}
  local shifted={x=101.5,y=102.5,delay=4}
  local targets={{x=108.5,y=102.5,size_x=2}}
  local course={release=7,dx=-0.5,dy=0,points={{x=104,y=102},{x=104,y=106}}}
  local origins={here,later,shifted}
  local rows=assert(positions(origins,targets,8,course))
  assert(#rows==#origins and rows[1].x and rows[1].direct_primary~=rows[2].direct_primary)
  for i,origin in ipairs(origins) do
    local legacy=policy.bolt_intercept(origin,targets,8,
      {release=7+origin.delay,dx=course.dx,dy=course.dy,points=course.points})
    local row=rows[i]
    if legacy then
      for _,field in ipairs{'x','y','primary','others','direct_primary','direct_others'} do
        assert(row[field]==legacy[field],field)
      end
    else
      assert(row.x==nil and row.y==nil and row.primary==row.direct_primary and row.others==row.direct_others)
    end
  end

  local stay={release=16,dx=0,dy=0}
  local far={x=100.5,y=100.5,delay=12}
  local widest={}
  for i=1,12 do widest[i]=far end
  local blocked={targets[1],{x=here.x,y=here.y,size_x=3}}
  rows=assert(positions(widest,blocked,8,stay))
  assert(#rows==12 and not policy.bolt_intercept(far,blocked,8,stay))
  for _,row in ipairs(rows) do
    assert(row.x==nil and row.y==nil and row.primary==0 and row.direct_primary==0)
    assert(row.others==8 and row.direct_others==8)
  end

  local escaping={{x=25,y=0,size_x=2}}
  local exit_course={release=7,dx=-1,dy=0}
  assert(positions({here},escaping,8,exit_course))
  local answer,reason=positions({here,far},escaping,8,exit_course)
  assert(answer==nil and reason=='unsupported')

  stay.max_ms=0
  answer,reason=positions(widest,blocked,8,stay)
  assert(answer==nil and reason=='budget')
  for _,invalid in ipairs{{},{[2]=here},{here,[3]=far},{here,extra=far},{here,[13]=far},
    {here,{x=here.x,y=here.y}},{here,{x=here.x,y=here.y,delay='4'}},
    {here,{x=here.x,y=here.y,delay=0.5}},{here,{x=here.x,y=here.y,delay=-1}},
    {here,{x=here.x,y=here.y,delay=13}},{here,{x=65536,y=0,delay=0}},
    {here,{x=-0.5,y=0,delay=0}},{here,{x=0/0,y=0,delay=0}}} do
    assert(not pcall(positions,invalid,targets,8,stay),'invalid origin hidden by deadline')
  end
  for _,invalid in ipairs{{release=17,dx=0,dy=0,max_ms=0},{release=7,dx=0,dy=0,max_ms=-1},
    {release=7,dx=0,dy=0,max_ms=17},{release=7,dx=0,dy=0,max_ms='0'},
    {release=7,dx=0,dy=0,max_ms=0,points={{x=1.1,y=0}}}} do
    assert(not pcall(positions,{here},targets,8,invalid),'invalid course accepted')
  end
end
do -- Only spend a cast on movement if its first leg actually avoids the impact.
  local c,me,units,calls=scenario()
  local u=units[1]
  me.area,me.x,me.y,me.size_x=37,103.5,100.5,2
  u.area,u.x,u.y,u.size_x,u.mode=37,100,100,2,4
  local info={mode_chart=0,attack_missile=-1,attack_moves=false,melee_range=0}
  local anim={ordinary_valid=true,sequence=false,speed256=256,cycle256=4096,phase256=0,
    attack_target_known=true,attack_target_type=0,attack_target_id=me.id,markers={{frame=11,kind=1}}}
  game.animation=function(kind,id) assert(kind=='monster' and id==u.id); return anim end
  local monster,harm,cadence=value.monster,value.harm,value.cadence
  value.monster=function() return info end
  value.harm=function() return 20 end
  value.cadence=function() return 1 end
  c.hostiles=function() return units end
  local spot={x=109,y=100,found=true,path={{x=109,y=100}}}
  local actions={{name='Charged Bolt',attack=true,skill={id=38},seconds=.52},{name='escape',spot=spot}}
  local net=c.neural
  local rows={net.scorer:row{lethality_after=.5},net.scorer:row{lethality_after=.1}}
  local scores={2,1}
  local function choose() return net:avoid_impact(c,me,actions,rows,scores,1) end
  assert(choose()==2,'timely step against an observed targeted windup')
  anim.markers[1].frame=1
  assert(choose()==1,'an immediate strike reaches both paths')
  anim.markers[1].frame=14
  assert(choose()==1,'a later strike is outside the proposed cast')
  anim.markers[1].frame=11
  spot.path={{x=102,y=100},{x=109,y=100}}
  assert(choose()==1,'do not rely on a turn after the dispatched leg')
  spot.path={{x=109,y=100}}
  spot.hazard_there=1
  assert(choose()==1,'do not redirect through a hazard')
  spot.hazard_there=0
  net.scorer:set(rows[2],'lethality_after',.6)
  assert(choose()==1,'the full route also has to be viable')
  net.scorer:set(rows[2],'lethality_after',.1)
  info.attack_missile=27
  assert(choose()==1,'a ranged marker is not a melee swing')
  info.attack_missile=-1
  anim.attack_target_id=9
  assert(choose()==1,'an attack against someone else cannot force a dodge')
  c.missile_lanes={{}}
  map.missile_loss=function(_,x,y,tx,ty)
    assert(x==me.x and y==me.y)
    if tx then assert(tx==109.5 and ty==100.5); return 0 end
    return .1
  end
  assert(choose()==2,'incoming lane avoids enough loss to repay the step')
  anim.attack_target_id,u.x=me.id,111
  assert(choose()==1,'do not introduce a melee contact while avoiding a missile')
  anim.attack_target_id,net.forecast_deadline=9,100
  charon.wall=function() return 100 end
  assert(choose()==1 and calls.moves==0 and calls.casts==0,'expiry keeps the incumbent and never dispatches')
  value.monster,value.harm,value.cadence=monster,harm,cadence
end
print('neural combat checks passed')
