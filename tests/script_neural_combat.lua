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
local function names(actions)
  local result={}
  for _,a in ipairs(actions) do result[a.name]=true end
  return result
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
  -- One monster that hurts: Static Field and a few volleys end it in four casts.
  -- (8.9 a bolt: 5 before the measured share of a volley that lands took its
  -- place, 6.4 until that share was measured again at 0.47 from three subtiles.)
  local spot={found=true,x=-4,y=0,path={{x=-4,y=0}},danger_here=7,danger_there=0,
    missile_here=0,open_sectors=2,hazard_there=0}
  local skills={{name='Charged Bolt',id=38,level=4,mana=10,usable=true,damage=8.9},
    {name='Static Field',id=42,level=1,mana=9,usable=true,damage=0}}
  local potions={{code='hp1',location='belt',grid_x=0},{code='hp1',location='belt',grid_x=1}}
  local c,me,enemies=scenario{hit=15,enemies={{x=3,y=0,boss=true}},skills=skills,items=potions,spot=spot}
  local a,_,rows=selected(c,me,enemies[1])
  assert(a.attack and c.neural.stay>0.5,
    'a fight that ends in a few casts with healing in hand is finished where we stand, got '..a.name)
  c:fight(me,12)
  assert(c:winning(0.4) and c.mana_need and c.mana_need>=36,
    'the projection of the fight in hand is published for the survival rules and the potions')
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
  local function steps(flag,mending,x)
    local c,me,enemies=scenario{build=facing,hit=1,speed=3,run=3,skills=bolt,life=60,enemies={{x=x or 5.5,y=0.5,[flag]=true}},spot=toward}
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
      anchor_x=math.floor(me.x),anchor_y=math.floor(me.y)}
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
  local current=offer()
  assert(neural:execute(c,me,nil,current) and pushes==1,'dispatch the rechecked leg with receipt proof')
  assert(not neural:execute(c,me,nil,current) and pushes==1,'do not retry a used decision')
  me.x=0; blocked=true
  assert(neural:routes(c,me).y==-2,'fresh collision refusal falls back to the local leg')
  blocked=false; neural.escape_result.player_id=me.id+1
  assert(neural:routes(c,me).y==-2 and not neural.escape_result,'retire proposals for another player')
  neural:cancel_escape()
  assert(not neural.escape_request,'retirement clears the capture request')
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
print('neural combat checks passed')
