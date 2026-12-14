-- The shadow compares current conditional incoming effects, never executes actions.
package.path='scripts/?.lua;'..package.path
local original={game=game,map=map,act=act,policy=policy,charon=charon}
policy={rollout=assert(original.policy.rollout)}
local forecast=require 'lib.combat_forecast'
local function counts()
  local line,old_print=nil,print
  print=function(value) line=value end
  forecast.report()
  print=old_print
  local calls,supported,unavailable=line:match('calls=(%d+) supported_results=(%d+) unavailable=(%d+)')
  return tonumber(calls),tonumber(supported),tonumber(unavailable)
end
local initial_calls,initial_supported,initial_unavailable=counts()
local animation={ordinary_valid=true,sequence=false,phase256=0,speed256=256,cycle256=1024,
  attack_target_known=true,attack_target_type=0,attack_target_id=7,
  markers={{frame=0,kind=1},{frame=2,kind=2},{frame=3,kind=4},{frame=4,kind=1},{frame=1,kind=5}}}
local pending=assert(forecast.pending(animation))
assert(#pending==2 and pending[1].frame==2 and pending[2].frame==3,
  'all future kinds1..4 before strict cycle, not first-kind1 or already-reached markers')
animation.phase256=512
pending=assert(forecast.pending(animation))
assert(#pending==1 and pending[1].frame==1,'reached marker cannot manufacture a next-frame hit')
animation.phase256=0
animation.sequence=true; assert(forecast.pending(animation)==nil); animation.sequence=false
do
  local odd={ordinary_valid=true,sequence=false,phase256=0,speed256=300,cycle256=600,
    markers={{frame=2,kind=3}}}
  assert(#forecast.pending(odd)==0,'marker at strict terminal boundary is not scheduled')
  odd.cycle256=601
  assert(forecast.pending(odd)[1].frame==2)
  odd.phase256=300; assert(forecast.pending(odd)[1].frame==1)
  odd.phase256=512; assert(#forecast.pending(odd)==0)
end

local info={mode_chart=0,attack_missile=-1,attack_has_additions=false,attack_moves=false,
  attack_min=1,attack_max=2,critical_chance=0,melee_range=0}
local me={id=7,alive=true,in_town=false,can_act=true,difficulty=0,life=10,max_life=10,size_x=2,x=10.25,y=10.5,area=2}
local monster={id=8,class_id=99191,type='monster',alive=true,attackable=true,owner=-1,
  area=2,x=11,y=10,size_x=2,mode=4}
local capture,closed,projected=0,0,0
local fail_project,fail_capture=false,false
act=setmetatable({}, {__index=function() error('forecast attempted a game command') end})
game={monster_info=function() return info end,animation=function() return animation end,
  attack_chance=function() return {to_hit=100,block=0} end,stat=function() return 0 end}
map={arrival_field=function(options)
  if fail_capture then error('capture failed') end
  capture=capture+1
  assert(options.radius==40 and options.speed==10 and #options.monsters==0)
  return {close=function() closed=closed+1 end,project=function(_,spec)
    projected=projected+1
    if fail_project then error('stale capture') end
    assert(spec.start.x==me.x and spec.start.y==me.y and spec.start.size_x==2 and #spec.attacks==2)
    assert(#spec.candidates[1].path==0 and #spec.candidates[2].path==1 and spec.candidates[2].key==2)
    assert(#spec.candidates==4 or #spec.candidates==5)
    local candidates={}
    for i,candidate in ipairs(spec.candidates) do
      local key=candidate.key
      assert(key~=4 and (key==1 or #candidate.path==1),'casts and waits share one stationary projection')
      local contacts={}
      for _,attack in ipairs(spec.attacks) do
        contacts[#contacts+1]={key=attack.key,frame=attack.frame,in_range=key==1 or key==6
          or (key==5 and attack==spec.attacks[1])}
      end
      if key==6 then
        assert(candidate.path==spec.candidates[2].path and candidate.commit_frames==13,
          'delayed escape must use the same leg, with only cast commitment changed')
      end
      candidates[i]={key=key,supported=key~=3,reason=key==3 and 'outside_window' or 'none',contacts=contacts}
    end
    return {frame=100,cell_checks=12,candidates=candidates}
  end}
end}
local actions={{name='cast',skill={id=38}},{name='escape',spot={path={{x=15,y=10}}}},
  {name='outside',spot={path={{x=80,y=10}}}},{name='wait'},
  {name='move',spot={path={{x=11,y=10}}}}}
local rollout,simulations=policy.rollout,0
policy.rollout=function(spec) simulations=simulations+1; return rollout(spec) end
local result=forecast.evaluate(me,{monster},actions,10)
assert(result.supported and result.complete==false and result.covered==1 and result.events==2)
assert(result.scope=='conditional_pending_incoming_only' and result.candidates[1].mean_life<10
  and result.candidates[1].mean_life>=6 and result.candidates[2].mean_life==10)
assert(result.candidates[1].events==2 and result.candidates[2].events==0
  and result.candidates[3].supported==false and result.candidates[3].reason=='outside_window')
assert(simulations==2 and result.candidates[4].mean_life==result.candidates[1].mean_life
  and result.candidates[4].deaths==result.candidates[1].deaths and result.candidates[5].events==1,
  'identical schedules share a simulation, while different schedules stay distinct')
for i,row in ipairs(result.candidates) do assert(row.key==i) end
assert(#result.candidates==#actions and result.candidates[1]~=result.candidates[4])
assert(closed==1 and actions[1].name=='cast' and actions[2].spot.path[1].x==15)
me.life,me.max_life=10.25,10.5
result=forecast.evaluate(me,{monster},actions,10)
assert(result.supported and result.candidates[2].mean_life==10.25,'fixed-point HP does not require integer maxima')
assert(simulations==4,'a new capture cannot reuse prior risk results')
policy.rollout=rollout
me.life,me.max_life=10,10
info.attack_missile=0
result=forecast.evaluate(me,{monster},actions,10)
assert(not result.supported and result.omitted.missile==1 and capture==2,
  'unsupported dispatch is not fabricated zero damage or paid capture work')
info.attack_missile=-1
monster.minion=true
result=forecast.evaluate(me,{monster},actions,10)
assert(result.omitted.modifiers==1 and capture==2)
monster.minion=nil
animation.attack_target_id=999
assert(forecast.evaluate(me,{monster},actions,10).omitted.target_or_skill==1)
animation.attack_target_id=7
fail_project=true
result=forecast.evaluate(me,{monster},actions,10)
assert(not result.supported and result.reason:find('stale capture',1,true) and closed==3,
  'projection rejection closes capture without affecting the controller')
fail_project=false; fail_capture=true
result=forecast.evaluate(me,{monster},actions,10)
assert(not result.supported and result.reason:find('capture failed',1,true))
fail_capture=false
me.can_act=false
assert(forecast.evaluate(me,{monster},actions,10).reason=='player_unavailable')
assert(forecast.evaluate(me,{monster},actions,10).reason=='player_unavailable')
local calls,supported,unavailable=counts()
assert(calls-initial_calls==9 and supported-initial_supported==2 and unavailable-initial_unavailable==7,
  'all evaluations count once, including repeated unavailable reasons and caught failures')
local again=counts()
assert(again==calls,'reporting cannot add evaluations')
do
  me.can_act=true
  local timing_reads=0
  game.cast_animation=function(id)
    assert(id==38)
    timing_reads=timing_reads+1
    return {client_passes=13}
  end
  charon={frame=function() return 100 end}
  local spot=actions[2].spot
  spot.travel_seconds,spot.capture_frame,spot.player_id,spot.area=0.5,100,me.id,me.area
  spot.anchor_x,spot.anchor_y=10,10
  local pair={cast=1,escape=2}
  local result=forecast.evaluate(me,{monster},actions,10,pair)
  local comparison=assert(result.commitment)
  assert(#result.candidates==#actions and comparison.cast==1 and comparison.escape==2)
  assert(comparison.immediate.events==0 and comparison.delayed.events==2 and comparison.commit_frames==13)
  assert(comparison.delayed.mean_life==result.candidates[1].mean_life,
    'cast delay with identical contacts shares the standing outcome')
  spot.capture_frame=99
  result=forecast.evaluate(me,{monster},actions,10,pair)
  assert(result.supported and not result.commitment and result.commitment_reason=='unchecked_leg' and timing_reads==1)

  spot.capture_frame=100
  local compiles,solves=0,0
  policy.rollout=function() error('bounded solver should replace sampling for supported schedules') end
  policy.compile_melee=function(spec)
    compiles=compiles+1
    assert(spec.bin_width==1 and #spec.attacks==1 and spec.max_life256==me.max_life*256)
    return original.policy.compile_melee(spec)
  end
  policy.melee_risk_exact=function(bank,life256,schedule)
    solves=solves+1
    assert(life256==me.life*256 and schedule[1].seconds==2/25)
    return original.policy.melee_risk_exact(bank,life256,schedule)
  end
  me.life,me.max_life=10.25,10.5
  result=forecast.evaluate(me,{monster},actions,10,pair)
  comparison=assert(result.commitment)
  assert(compiles==1 and solves==2 and result.samples==nil)
  assert(comparison.immediate.life_lower==me.life and comparison.immediate.life_upper==me.life)
  assert(comparison.delayed.life_lower<=comparison.delayed.life_upper and comparison.delayed.life_upper<me.life)
  assert(comparison.delayed.life_lower==result.candidates[1].life_lower and comparison.delayed.death_upper==0)
  game.animation=function() error('non-attacking class must not read animation') end
  monster.mode=1
  result=forecast.evaluate(me,{monster},actions,10,pair)
  assert(result.omitted.unsupported_mode==1 and result.reason=='no_supported_pending_attacks')
end
do
  monster.mode=4
  game.animation=function() return animation end
  local now,captures,compiled,solved=0,0,0,0
  charon={wall=function() return now end}
  local mode='success'
  map.arrival_field=function()
    captures,now=captures+1,now+2
    return {close=function() end,project=function(_,spec)
      assert(spec.max_ms==14 and #spec.attacks==2)
      now=now+2
      local a,b=spec.attacks[1],spec.attacks[2]
      return {frame=100,cell_checks=1,candidates={
        {key=1,supported=true,contacts={{key=a.key,frame=a.frame,in_range=true},{key=b.key,frame=b.frame,in_range=true}}},
        {key=2,supported=true,contacts={{key=a.key,frame=a.frame,in_range=true}}}}}
    end}
  end
  policy={compile_melee=function(spec)
      assert(spec.max_ms==12)
      compiled,now=compiled+1,now+3
      if mode=='compile_expired' then return nil,'budget' end
      return {}
    end,melee_risk_exact=function(_,_,schedule,max_ms)
      assert(max_ms==9 or max_ms==8)
      solved,now=solved+1,now+1
      if #schedule==1 and mode=='second_expired' then return nil,'budget' end
      if #schedule==1 and mode=='late' then now=now+8 end
      return 0,0,8,9
    end}
  local pair={{name='wait'},{name='escape',spot={path={{x=15,y=10}}}}}
  local function compare(max_ms) return forecast.evaluate(me,{monster},pair,10,nil,nil,max_ms) end
  assert(compare(0).reason=='budget' and captures==0 and compare(17).reason=='invalid_budget')
  mode='compile_expired'
  assert(compare(16).reason=='budget' and captures==1 and compiled==1 and solved==0)
  mode='second_expired'
  local partial=compare(16)
  assert(partial.reason=='budget' and partial.candidates==nil and solved==2)
  mode='late'
  assert(compare(16).reason=='budget' and solved==4)
  mode='success'
  local complete=compare(16)
  assert(complete.supported and complete.candidates[2].life_lower==8 and complete.elapsed_ms==9 and solved==6)
  policy={rollout=function() error('deadline admitted unbounded sampling') end}
  assert(compare(16).reason=='bounded_risk_unavailable' and captures==4)
end
do
  local now,captures,closed,compiles,solves,observation_reads=0,0,0,0,0,0
  local stage='sync'
  local live={id=7,area=2,x=10.25,y=10.5,alive=true,game_id=44,frame=100}
  local chance,defense,timing={to_hit=80,block=25},{[34]=1,[36]=20},{client_passes=13}
  local function observe(snapshot)
    assert(stage~='after','resolve repeated an attack, defense or commitment observation')
    observation_reads=observation_reads+1
    return snapshot
  end
  charon={game_id=function() return live.game_id end,frame=function() return stage=='sync' and 100 or 900 end,
    wall=function() return now end}
  game.me=function() return live end
  game.command_trace=function(limit) assert(limit==0); return {},live.frame,0 end
  game.stat=function(_,_,id) return observe(defense[id]) end
  game.animation=function() return observe(animation) end
  game.attack_chance=function() return observe(chance) end
  game.cast_animation=function(id) assert(id==38); return observe(timing) end
  policy={compile_melee=function(spec)
    assert(stage~='before')
    compiles=compiles+1
    assert(spec.max_life256==2688 and spec.flat_reduction==1 and spec.resistance==20)
    assert(#spec.attacks==1 and spec.attacks[1].to_hit==.8 and spec.attacks[1].block==.25)
    if stage=='after' then assert(spec.max_ms==5) end
    spec.max_ms=nil
    return original.policy.compile_melee(spec)
  end,melee_risk_exact=function(bank,life,schedule,max_ms)
    assert(stage~='before')
    solves=solves+1
    assert(life==2624 and #schedule==2 and schedule[1].seconds==2/25 and schedule[2].seconds==3/25)
    if stage=='after' then assert(max_ms==5) end
    return original.policy.melee_risk_exact(bank,life,schedule)
  end}
  map.arrival_field=function(options)
    assert(stage~='before' and options.speed==10)
    captures,now=captures+1,now+1
    return {close=function() closed=closed+1 end,project=function(_,spec)
      if stage=='after' then assert(spec.max_ms==6) end
      now=now+1
      assert(spec.start.x==10.25 and spec.start.y==10.5 and spec.start.size_x==2)
      assert(#spec.attacks==2 and spec.attacks[1].key==8*256+2 and spec.attacks[2].frame==3)
      assert(spec.attacks[1].x==11 and spec.attacks[1].mode==4)
      local a,b,delay=unpack(spec.candidates)
      assert(#spec.candidates==3 and a.key==1 and #a.path==0 and b.key==2 and delay.key==4)
      assert(b.path[1].x==15.25 and b.path[1].y==10 and delay.path==b.path and delay.commit_frames==13)
      local prefix=spec.missiles[1]
      assert(#spec.missiles==1 and prefix.key==99 and #prefix.poses==2)
      assert(prefix.poses[1].x==10.5 and prefix.poses[1].crossed_cells[1].x==11
        and #prefix.poses[2].crossed_cells==0)
      local rows={}
      for i,candidate in ipairs(spec.candidates) do
        local contacts={}
        for _,attack in ipairs(spec.attacks) do
          contacts[#contacts+1]={key=attack.key,frame=attack.frame,in_range=candidate.key~=2}
        end
        rows[i]={key=candidate.key,supported=true,contacts=contacts,missiles={{key=prefix.key,observed_frames=2}}}
      end
      return {frame=live.frame,player_id=live.id,level=live.area,cell_checks=8,candidates=rows,
        missile_comparisons=6,crossed_cell_tests=6}
    end}
  end
  local function inputs()
    local player={id=7,area=2,x=10.25,y=10.5,alive=true,can_act=true,life=10.25,max_life=10.5,
      size_x=2,difficulty=0}
    local attacker={id=8,class_id=monster.class_id,area=2,x=11,y=10,mode=4,size_x=2,type='monster',
      alive=true,attackable=true,owner=-1}
    local leg={path={{x=15.25,y=10}},capture_frame=100,game_id=44,player_id=7,area=2,
      anchor_x=10,anchor_y=10,travel_seconds=.5}
    local offered={{name='cast',skill={id=38}},{name='escape',spot=leg},{name='wait'}}
    local pair={cast=1,escape=2}
    local missiles={{key=99,poses={{x=10.5,y=10.5,crossed_cells={{x=11,y=10}}},
      {x=11.5,y=10.5,crossed_cells={}}}}}
    return player,{attacker},offered,10,pair,missiles
  end
  local expected=forecast.evaluate(inputs())
  assert(expected.supported and expected.elapsed_ms==2)
  local calls=counts()
  stage='before'
  local player,attackers,offered,pace,pair,missiles=inputs()
  local ticket,failure=forecast.prepare(player,attackers,offered,pace,pair,missiles,10)
  assert(ticket,failure and failure.reason)
  assert(captures==1 and compiles==1 and solves==1 and counts()==calls)
  local reads=observation_reads
  player.id,player.x,player.life,player.max_life,live.can_act=999,10.75,1,2,false
  attackers[1].x,attackers[1].mode,animation.attack_target_id=13,1,999
  chance.to_hit,defense[34],timing.client_passes=1,999,75
  local path=offered[2].spot.path
  path[1].x=99
  offered[2],offered[3],pair.escape={}, {spot={path={}}},3
  missiles[1].poses[1].x,missiles[1].poses[1].crossed_cells[1].x=0,0
  missiles[1].poses[2].crossed_cells[1]={x=1,y=1}
  missiles[1].key=100
  now,stage=now+3,'after'
  local actual=forecast.resolve(ticket)
  assert(actual.supported,actual.reason)
  assert(actual.elapsed_ms==5 and observation_reads==reads)
  local function equal(a,b)
    if type(a)~='table' then assert(a==b); return end
    for key,v in pairs(a) do equal(v,b[key]) end
    for key in pairs(b) do assert(a[key]~=nil) end
  end
  expected.elapsed_ms=5 -- Includes the elapsed dispatch gap for the split call.
  equal(expected,actual)
  assert(forecast.resolve(ticket).reason=='invalid_prepared' and captures==2 and closed==2)
  assert(counts()==calls+1)

  stage='before'
  animation.attack_target_id,chance.to_hit,defense[34],timing.client_passes=7,80,1,13
  for _,field in ipairs({'game_id','frame','id','area','x','y'}) do
    local ticket=assert(forecast.prepare(inputs()))
    local old=live[field]
    live[field]=old+((field=='x' or field=='y') and .125 or 1)
    local stale=forecast.resolve(ticket)
    assert(stale.reason==((field=='x' or field=='y') and 'stale_start' or 'stale_context'))
    live[field]=old
    assert(forecast.resolve(ticket).reason=='invalid_prepared')
  end
  local player,attackers,offered,pace,pair,missiles=inputs()
  local ticket=assert(forecast.prepare(player,attackers,offered,pace,pair,missiles,4))
  now=now+4
  local expired=forecast.resolve(ticket)
  assert(expired.reason=='budget' and expired.budget_phase=='before_resolve'
    and not expired.candidates and expired.elapsed_ms==4)
  assert(forecast.resolve(ticket).reason=='invalid_prepared' and captures==2 and compiles==2)
  offered[2].spot.path[129]={x=0,y=0}
  local rejected,why,admission=forecast.prepare(player,attackers,offered,pace,pair,missiles,nil,true)
  assert(not rejected and why.reason=='invalid_candidate_path' and admission.scan=='complete')
  assert(admission.rows[1][4]=='admitted','source admission precedes candidate path validation')
  offered[2].spot.path[129]=nil
  missiles[1].poses[2].crossed_cells=nil
  rejected,why=forecast.prepare(player,attackers,offered,pace,pair,missiles)
  assert(not rejected and why.reason=='invalid_missiles')

  local function hostile(id,mode,unique)
    local row={}
    for key,value in pairs(attackers[1]) do row[key]=value end
    row.id,row.mode,row.unique=id,mode,unique
    return row
  end
  local enemies={hostile(89,2,true),attackers[1],hostile(90,1,false)}
  local function traced(roster,max_ms)
    return forecast.prepare(player,roster,offered,pace,pair,nil,max_ms,true)
  end
  local ticket,err,trace=traced(enemies)
  assert(ticket and not err and trace.scan=='complete' and #trace.rows==3)
  assert(trace.rows[1][4]=='modifiers' and trace.rows[2][4]=='admitted' and trace.rows[3][4]=='unsupported_mode')
  assert(select('#',forecast.prepare(player,enemies,offered,pace,pair))==1,'disabled prepare preserves return arity')
  assert(captures==2 and compiles==2 and solves==2,'tracing preparation does no native compute')

  local old_animation=game.animation
  game.animation=function(...) now=now+2; return old_animation(...) end
  local _,budget,partial=traced(enemies,1)
  game.animation=old_animation
  assert(budget.reason=='budget' and partial.scan=='partial' and #partial.rows==2 and partial.rows[2][4]=='admitted')
  local _,invalid,bad=traced({enemies[1],hostile('bad',4,false),enemies[3]})
  assert(invalid.reason=='invalid_monsters' and bad.scan=='partial' and #bad.rows==2 and bad.rows[2][4]=='invalid_monsters')

  local roster={}
  for i=1,33 do roster[i]=hostile(i,2,true) end
  local _,omitted,batch=traced(roster)
  assert(omitted.reason=='no_supported_pending_attacks' and batch.scan=='complete' and #batch.rows==33)
  local _,early,empty=traced(enemies,0)
  assert(early.reason=='budget' and empty.scan=='not_started' and #empty.rows==0)

  local lines,old_print={},print
  print=function(line) lines[#lines+1]=line end
  roster[1].id,live.frame,live.game_id=999,101,45
  -- The reporter must operate entirely on frozen facts, even after the game has gone.
  local old_me=game.me
  game.me=function() error('admission publication queried the game') end
  forecast.report_admission(batch)
  forecast.report_admission(empty)
  game.me,live.frame,live.game_id,print=old_me,100,44,old_print
  assert(#lines==3 and #lines[1]<4096 and lines[1]:find('game_id=44 frame=100 player_id=7',1,true))
  assert(lines[1]:find('count=33 part=1/2 sources={1/',1,true) and lines[2]:find('part=2/2 sources={33/',1,true))
  assert(lines[3]:find('game_id=unavailable frame=unavailable player_id=unavailable',1,true)
    and lines[3]:find('scan=not_started prepare=failed outcome=prepare_failed reason=budget count=0',1,true))

  game.command_trace=nil
  rejected,why=forecast.prepare(inputs())
  assert(not rejected and why.reason=='provenance_unavailable')
end
do -- Class 38 mana drain and Extra Fast do not decide its geometric reach.
  local value=require 'lib.value'
  local class_reader=value.monster
  local ghost={mode_chart=0,attack_missile=-1,attack_moves=false,melee_range=2,
    attack_has_additions=true,additions={{mode=4,type=7,chance=40,min=3,max=5}}}
  value.monster=function(class) if class==38 then return ghost end end
  local attacker={id=89,class_id=38,type='monster',alive=true,attackable=true,owner=-1,
    area=23,x=13.5,y=10.5,size_x=1,mode=4,unique=true,enchants={6}}
  local player={id=7,area=23,x=10.5,y=10.5,size_x=2,alive=true,can_act=true,difficulty=0,life=55,max_life=117}
  local frame,wall,captures,closes=6586,10,0,0
  charon={game_id=function() return 44 end,wall=function() return wall end}
  local function damage_read() error('geometry consulted the HP model') end
  game={me=function() return player end,command_trace=function(limit) assert(limit==0); return {},frame,0 end,
    animation=function(kind,id)
      assert(kind=='monster' and id==89)
      return {ordinary_valid=true,sequence=false,phase256=2944,speed256=128,cycle256=4608,
        markers={{frame=12,kind=1}},attack_target_known=true,attack_target_type=0,attack_target_id=player.id}
    end,attack_chance=damage_read,stat=damage_read}
  policy={compile_melee=damage_read,melee_risk_exact=damage_read,rollout=damage_read}
  map={arrival_field=function()
    captures=captures+1
    return {close=function() closes=closes+1 end,project=function(_,spec)
      local attack=spec.attacks[1]
      assert(#spec.attacks==1 and attack.key==89*256+12 and attack.frame==1
        and attack.x==13.5 and attack.y==10.5 and attack.mode==attacker.mode
        and attack.size_x==1 and attack.melee_range==2)
      assert(#spec.candidates==3 and #spec.candidates[1].path==0 and #spec.candidates[2].path==1)
      return {frame=frame,player_id=player.id,level=player.area,cell_checks=4,candidates={
        {key=1,supported=true,contacts={{key=attack.key,frame=attack.frame,in_range=true}}},
        {key=2,supported=true,contacts={{key=attack.key,frame=attack.frame,in_range=false}}},
        {key=3,supported=false,reason='outside_window',contacts={}}}}
    end}
  end}
  local candidates={{},{spot={path={{x=9.5,y=10.5}}}},{spot={path={{x=80,y=10}}}},{}}
  local function prepare(geometry,ms)
    return forecast.prepare(player,{attacker},candidates,10,nil,nil,ms,true,geometry)
  end
  local function rejects(first_reason,geometry)
    local no,why,admission=prepare(geometry)
    assert(not no and why.reason=='no_supported_pending_attacks' and why.omitted[first_reason]==1,first_reason)
    assert(admission.scan=='complete' and #admission.rows==1 and admission.rows[1][4]==first_reason)
  end
  rejects('modifiers',false)
  attacker.unique,attacker.enchants=false,{}
  rejects('additions',false)
  attacker.unique,attacker.enchants=true,{6}
  player.life,player.max_life=nil,nil
  local ticket,why,admission=prepare(true,10)
  assert(ticket and not why and admission.scope=='conditional_pending_melee_geometry'
    and admission.rows[1][4]=='admitted' and captures==0)
  local geometry=forecast.resolve(ticket)
  assert(geometry.supported and not geometry.complete and geometry.scope==admission.scope and geometry.covered==1)
  assert(geometry.risk_ms==nil and geometry.samples==nil and captures==closes and captures==1)
  local stand,escape,outside,alias=unpack(geometry.candidates)
  assert(stand.contact_count==1 and stand.contact_keys[1]==89*256+12 and stand.life_lower==nil and stand.mean_life==nil
    and stand.death_lower==nil and stand.deaths==nil)
  assert(escape.contact_count==0 and #escape.contact_keys==0 and escape.life_lower==nil)
  assert(outside.reason=='outside_window' and outside.contact_count==nil and alias.contact_count==1)
  assert(forecast.resolve(ticket).reason=='invalid_prepared')

  ticket=assert(prepare(true,1)); wall=wall+1
  assert(forecast.resolve(ticket).reason=='budget' and captures==1)
  ticket=assert(prepare(true,10)); frame=frame+1
  assert(forecast.resolve(ticket).reason=='stale_context' and captures==1)

  attacker.class_id=99; rejects('mode_chart',true); attacker.class_id=38
  ghost.mode_chart=1; rejects('mode_chart',true); ghost.mode_chart=0
  ghost.attack_missile=0; rejects('missile',true); ghost.attack_missile=-1
  ghost.attack_moves=true; rejects('moving_attack',true)
  ghost.attack_moves=nil; rejects('movement_unknown',true); ghost.attack_moves=false
  attacker.mode=7; rejects('unsupported_mode',true); attacker.mode=5
  ghost.attack2_missile,ghost.attack2_moves=-1,false
  policy,game.attack_chance=nil,nil
  assert(forecast.resolve(assert(prepare(true,10))).supported and captures==2 and closes==2,
    'ordinary A2 uses its own class geometry columns without damage or chance APIs')
  attacker.x=math.huge; rejects('position',true); attacker.x=13.5
  ghost.melee_range=255; rejects('geometry',true)
  value.monster=class_reader
end
game,map,act,policy,charon=original.game,original.map,original.act,original.policy,original.charon
print('conditional combat forecast checks passed')
