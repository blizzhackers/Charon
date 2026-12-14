package.path = 'scripts/?.lua;' .. package.path
local neural = require 'lib.neural_combat'
local flow = require 'pilot.flowcombat'
local model = neural.new(require('lib.flow_combat_weights'), {'departure_used', 'avoidable_pressure'})
local incumbent = neural.new()
local spot, me, target = {}, {id=1, area=2}, {id=2}
local native_capture=123
charon = {frame=function() return 123 end, wall=function() return 1 end}
game = {cast_animation=function(id) assert(id == 38); return {client_passes=10} end}
model.flow_counts = {compared=0, changed=0}
model.forecast_deadline = 8

do
  local arms, builds = require('pilot.arms'), require('lib.builds')
  local build = arms.resolve(builds,'sorceress','level12+flowcombat+recoverycast')
  assert(build.recovery_cast and not arms.resolve(builds,'sorceress','level12+flowcombat').recovery_cast)
  assert(not pcall(arms.resolve,builds,'sorceress','level12+recoverycast'))
  local frame, game_id, hero = 700, 4, {id=7,area=37,mode=4,alive=true}
  charon.client_frame = function() return frame end
  charon.game_id = function() return game_id end
  local pilot = flow.new()
  local function rank(name, global, alt, option, retreat)
    local actions = {{name=name,spot={}}, alt or {name='Charged Bolt',attack=true,skill={id=38}}}
    local rows = {pilot.scorer:row{tempo=.9, move=true, mana=1},pilot.scorer:row{tempo=.35,mana=1}}
    if retreat then
      actions[3] = {name='escape',spot={}}
      rows[3] = pilot.scorer:row{tempo=retreat,move=true,mana=1}
    end
    assert(neural.rank(pilot,actions,rows)==1)
    return pilot:rank(actions,rows,{},hero,target,global,option)
  end
  assert(rank('close')==1)
  pilot:observe_hit(hero)
  hero.mode=1
  assert(rank('close')==1)
  frame=701
  assert(rank('approach')==2 and rank('close')==2)
  assert(rank('approach',true)==1 and rank('escape')==1 and rank('kite')==1)
  assert(rank('close',false,{name='wait'})==1 and rank('approach',false,{name='melee',attack=true,melee=true})==1)
  assert(rank('close',false,{name='Frost Nova',attack=true,skill={id=44},kite_only=true})==1)
  assert(rank('close',false,nil,nil,.75)==1 and rank('close',false,nil,nil,.12)==2)
  pilot.forecast_deadline=8
  local compared=0
  assert(rank('close',false,nil,function()
    compared=compared+1
  end)==2 and compared==1, 'the alternative must still face the checked field comparison')
  hero.mode=3
  assert(rank('close')==1)
  hero.mode,hero.area=1,36
  assert(rank('close')==1)
  hero.area,hero.id=37,8
  assert(rank('close')==1)
  hero.id,game_id=7,5
  assert(rank('close')==1)
  game_id,frame=4,702
  assert(rank('close')==1)
  charon.client_frame,charon.game_id=nil,nil
end

local function compare(slack, harm, reserve, frame, global)
  local cast = {name='Charged Bolt', attack=true, skill={id=38}}
  local original = {name='escape', spot={}}
  local actions = {cast, original}
  local cast_features = {tempo=.35, lethality_after=harm, outlast=reserve, mana=1}
  local function rows(policy)
    return {policy.scorer:row(cast_features), policy.scorer:row{move=true, mana=1}}
  end
  local old, before = incumbent:rank(actions, rows(incumbent))
  assert(old == 1)
  local calls = 0
  local function option()
    calls = calls + 1
    if not slack then return end
    local w = {spot=spot, slack_seconds=slack, capture_frame=frame or native_capture,script_frame=123,
      sources=1, scope='conditional_melee_contact'}
    return {name='escape', spot=spot, witness=w}, model.scorer:row{move=true, tempo=1, mana=1}
  end
  local chosen, scores = flow.rank(model, actions, rows(model), {}, me, target, global, option)
  assert(actions[2] == original and scores[1] == before[1] and scores[2] == before[2])
  return chosen, scores[3], calls, #actions
end

for _, slack in ipairs({-1, .4, 1}) do
  local chosen, extra = compare(slack, .17, 0)
  assert(chosen == 1 and extra == nil)
end
assert(compare(nil, .17, 0) == 1 and compare(0, .17, 0, 122) == 1)
local chosen, extra, calls = compare(0, .17, 0, nil, true)
assert(chosen == 1 and not extra and calls == 0)
-- Losing the window is cheap if the pack does little harm or she wins in place.
assert(compare(0, .02, 0) == 1 and compare(0, .17, 1) == 1)
chosen, extra = compare(.1, .17, 0)
assert(chosen == 1 and math.abs(extra - (-.4 + .17*6)) < 1e-8)
-- A sufficiently valuable escape wins without receiving any phantom volley.
chosen, extra = compare(.1, .21, 0)
assert(chosen == 3 and math.abs(extra - (-.4 + .21*6)) < 1e-8)
chosen, extra = compare(.38, .17, 0)
assert(chosen == 1 and math.abs(extra - (-.4 + .05*6)) < 1e-8)
model.forecast_deadline = 1
chosen, extra, calls = compare(0, .17, 0)
assert(chosen == 1 and not extra and calls == 0)
model.forecast_deadline = 8
model.flow_counts.cast_compared, model.flow_counts.cast_changed = 0, 0
model.flow_counts.cast_missing = {}
local function attack_window(slack, walk, missile, omitted, retaliates)
  local cast = {name='Charged Bolt', attack=true, skill={id=38}, seconds=.55}
  local escape = {name='escape', spot=spot}
  local actions = {cast, escape}
  local rows = {model.scorer:row{tempo=1, mana=1, lethality_after=.6},
    model.scorer:row{tempo=.45, mana=1, move=true}}
  assert(neural.rank(model, actions, rows) == 2)
  local c = {missile_lanes=missile and {{}} or {}, ground_hazards={}}
  local function option()
    local w = {spot=spot,capture_frame=native_capture,script_frame=123,slack_seconds=slack,escape_seconds=walk,
      omissions={ranged=0,outside_window=omitted or 0},scope='conditional_melee_contact_with_recovery'}
    return {spot=spot,witness=w},model.scorer:row{lethality_after=.04},not retaliates
  end
  return flow.rank(model,actions,rows,c,me,target,false,option)
end
assert(attack_window(.6,.1) == 1)
assert(attack_window(.4,.1) == 2 and attack_window(.6,2) == 2)
assert(attack_window(.6,.1,true) == 2 and attack_window(.6,.1,false,1) == 2)
assert(attack_window(.6,.1,false,0,true) == 2)
assert(model.flow_counts.cast_missing.missile_or_ground_hazard == 1 and
  model.flow_counts.cast_missing.incomplete_pack == 1 and model.flow_counts.cast_missing.retaliation == 1)
do -- Ranking consumes native captures while retaining the Lua tick identity.
  local reads=0
  local native=1040
  charon.client_frame=function() reads=reads+1;return native end
  native_capture=1040
  assert(compare(.1,.21,0)==3 and attack_window(.6,.1)==1,'offset field witnesses support both comparisons')
  native=1041
  assert(compare(.1,.21,0)==1 and attack_window(.6,.1)==2,'stale native field witnesses cannot change ranking')
  native=nil
  assert(compare(.1,.21,0)==1 and attack_window(.6,.1)==2,'present unavailable native clock fails closed')
  local before=reads
  compare(nil,.21,0,nil,true)
  assert(reads==before,'unrelated/global ranking does not read native frame')
  native=123;native_capture=123
  assert(compare(.1,.21,0)==3 and attack_window(.6,.1)==1,'aligned new-host field witnesses retain behavior')
  charon.client_frame=nil
end
do
  local pilot=flow.new('delivery')
  local history=pilot.delivery
  local player={id=1,level=7,area=21,alive=true,life=100,max_life=120,mode=10}
  for f=0,25 do
    player.life=100-f
    player.mode=f>=1 and f<=5 and 4 or 10
    history:observe(f,player,true,.25,true)
  end
  assert(math.abs(history.net-25/120)<1e-8)
  local function penalty(seconds,held,ratio)
    local row=pilot.scorer:row{tempo=.8}
    local _,before=pilot.scorer:rank{row}
    history:price(pilot.scorer,row,seconds,held,ratio)
    local _,after=pilot.scorer:rank{row}
    return before[1]-after[1]
  end
  local margin=75/120-.25
  assert(math.abs(penalty(3,.5,1)-30*(75/120-margin))<1e-8)
  assert(penalty(.5,.5,1)==0,'completed GetHit frames do not charge the next legal cast')
  assert(penalty(3,.5,0)==0 and penalty(3,3,0)>0)
  history:observe(26,player,true,.25,true,true)
  assert(history.net>0 and not history.melee_only)
  assert(penalty(3,.5,0)==penalty(3,.5,1),'mixed-source loss cannot be credited to walking away from melee')
  for f=27,55 do
    player.life=f<45 and 75 or 55
    history:observe(f,player,true,.25,true)
  end
  assert(history.net==0 and history.melee_only,'one hit cannot establish sustained damage')
  history:observe(56,player,false,.25,true)
  assert(history.healing_frames==0)
  history:observe(58,player,true,.25,true)
  assert(history.count==1 and history.net==0,'missing frame resets the estimate')
  player.area=22
  history:observe(59,player,true,.25,true)
  assert(history.count==1)
  history:observe(60,player,true,.25,false)
  assert(history.count==0 and history.net==0)
end
print('script_pilot_flowcombat: bounded retreat credit and unchanged fallback passed')
