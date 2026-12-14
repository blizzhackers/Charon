-- Deterministic decisions at the game boundary; movement physics stay native.
local combat = require('lib.combat')
local value = require('lib.value')
local saved_priority = value.priority
value.priority = function(unit) return unit.priority or 1 end
-- Fixture monsters are weaklings unless a case gives them `dps` (life per second in reach).
local saved_dps = value.dps
value.dps = function(unit) return unit.dps or saved_dps(unit) end
local function scenario(ranged, enemies)
  local potion_store={}
  store={get=function(k) return potion_store[k] end,set=function(k,v) potion_store[k]=v end}
  local me = {id=1,name='Fixture', x=0,y=0,life=100,max_life=100,mana=20,max_mana=100,
    stamina=20,max_stamina=20,mode=1,level=10,left_skill=0,right_skill=0,alive=true,area=2}
  local calls = {moves={},casts={},selected=0}
  charon = {game_id=function() return 1 end,now=function() return 10000 end, frame=function() return 1 end}
  for i,u in ipairs(enemies) do
    u.id=i; u.type='monster'; u.type_id=1; u.alive=true; u.attackable=true; u.owner=-1
    u.life_percent=100; u.name='target'; u.class_id=1
  end
  game = {me=function() return me end, units=function(kind) return kind=='monster' and enemies or {} end,
    unit=function(_,id) return enemies[id] end, skills=function()
      return ranged and {{name='Charged Bolt',id=38,level=4,mana=10,usable=true,owner=-1}} or {}
    end,
    attack_damage=function() return {min=12,max=12} end,
    skill_damage=function() return {physical_min=0,physical_max=0,elemental_min=20,elemental_max=20} end,
    skill_info=function() return {element=2} end,
    monster_info=function() return {min_life=100,max_life=100,cold_effect=-50,resist={physical=0,lightning=0,cold=0}} end,
    state=function() return false end, items=function() return {} end}
  act = {ready=function() return true end,
    move=function(x,y) calls.moves[#calls.moves+1]={x=x,y=y} end,
    select_skill=function(_,id) calls.skill=id; calls.selected=calls.selected+1; return true end,
    cast=function() calls.casts[#calls.casts+1]='self'; return {started=true} end,
    cast_at=function(_,_,stand) calls.casts[#calls.casts+1]=stand and 'ranged' or 'melee'; return {started=true} end}
  map = {line_of_sight=function() return true end, line_clear=function() return true end,
    safe_spot=function(options)
      if options.target then
        local dx,dy=options.target.x-me.x,options.target.y-me.y
        local distance=math.sqrt(dx*dx+dy*dy)
        if distance>options.range then
          local x,y=options.target.x-dx/distance*options.range,options.target.y-dy/distance*options.range
          return {found=true,x=x,y=y,path={{x=x,y=y}},danger_here=0,danger_there=0,missile_here=0,open_sectors=8}
        end
      end
      return {found=false,path={},danger_here=0,missile_here=0,open_sectors=8}
    end}
  local build={range=ranged and 7 or 2.8,element='lightning'}
  return combat.new(build),me,calls
end

do -- Harm per second of removal can outrank a slow kill on the road.
  local units = {{x=5,y=0,priority=100},{x=3,y=0}}
  local c, me = scenario(true, units)
  local neural = require 'lib.neural_combat'
  local life, harm, beside = value.life, value.harm, neural.beside
  local tick, reads = 1, 0
  charon.frame = function() return tick end
  value.life = function(u) return u.id == 1 and 80 or 10 end
  value.harm = function(u) return u.id == 1 and 20 or 10 end
  neural.beside = function(_,u) reads=reads+1; return u.immune and 0 or 10 end
  me.area=28
  assert(c:threat(me,12)==units[1] and reads==0)
  c.build.order_by_exposure=true
  assert(c:threat(me,12)==units[2] and c:threat(me,12)==units[2] and reads==2)
  tick,units[1].life_percent=2,10
  assert(c:threat(me,12)==units[1] and reads==4,'reprice the new HP snapshot')
  tick,units[1].immune=3,true
  assert(c:threat(me,12)==units[2] and reads==6,'no bolt damage gives no removal time')
  me.area=37
  assert(c:threat(me,12)==units[1] and reads==6,'do not reorder the boss room')
  value.life, value.harm, neural.beside = life, harm, beside
end

do -- Reading the room early must not determine the sight line on later frames.
  local units = {{x=6,y=0},{x=37,y=1}}
  local c, me = scenario(true, units)
  local frame, rays, clear = 20, 0, false
  charon.frame = function() return frame end
  charon.now = function() return frame * 40 end
  game.me = function() return {x=me.x,y=me.y} end -- snapshots, not aliases
  map.line_of_sight = function(x,y,tx,ty)
    rays = rays + 1
    assert(x == me.x and y == me.y and tx == units[1].x and ty == units[1].y)
    return clear
  end
  assert(#c:hostiles(me,8) == 0 and not c:usable(units[1]) and rays == 1)
  frame, me.x, clear = frame+1, 1, true
  assert(c:threat(me,8) == units[1] and #c:hostiles(me,8) == 1 and rays == 2)
  frame, clear = frame+1, false -- closed door, same endpoints
  assert(not c:usable(units[1]) and rays == 3)
  units[1].x, clear = 5, true -- a newer target read in the same frame
  assert(c:usable(units[1]) and rays == 4)
  frame = frame+1
  map.line_of_sight = function() error('room unavailable') end
  assert(c:usable(units[1]), 'an unknown ray must not hide a possible threat')
end

do -- releasing an engagement is pure cleanup, never another combat decision
  local c,me=scenario(true,{})
  local old_act=act
  act=setmetatable({}, {__index=function() error('disengage must not call act') end})
  local belted,losses={},c.losses
  c.belted,c.tend_item,c.tend_at,c.last_potion,c.last_mana=belted,83,9900,9800,9700
  local function engaged()
    c.target_id,c.target_life,c.target_progress=49,12.5,9000
    c.plan,c.escape_progress,c.resting={x=7,y=0},{at=9000},true
    c.neural.wait_at,c.neural.wait_target=9000,49
  end
  local function released()
    assert(not c.target_id and not c.target_life and not c.target_progress and not c.plan
      and not c.escape_progress and not c.resting and not c.neural.wait_at and not c.neural.wait_target,
      'release must clear the owned target, route and engagement clocks')
    assert(c.belted==belted and c.losses==losses and c.tend_item==83 and c.tend_at==9900
      and c.last_potion==9800 and c.last_mana==9700,'release must preserve consumable ownership and pacing')
  end
  engaged(); c:disengage(); released()
  engaged(); c:disengage({id=49,alive=false}); released()
  assert(c.kills==1,'release must retain a confirmed death of its own target')
  c:disengage({id=49,alive=false})
  assert(c.kills==1,'the same death must not be counted again after release')
  engaged(); c:disengage(nil); released()
  assert(c.kills==1,'a missing target is not an observed death')
  engaged(); c:disengage({id=50,alive=false}); released()
  assert(c.kills==1,'a different target cannot credit the engagement being released')
  engaged(); c:disengage({id=49,alive=true}); released()
  assert(c.kills==1,'a living target cannot credit a kill')
  engaged(); assert(c:fight(me,12,function() return false end)=='clear'); released()
  engaged(); me.in_town,me.alive=true,false; c:upkeep(me); released()
  act=old_act
end

do -- fight already credits a target's observed death before its no-target release
  local enemy={x=6,y=0}
  local c,me=scenario(true,{enemy})
  c.target_id=enemy.id; enemy.alive=false
  assert(c:fight(me,12)=='clear' and c.kills==1 and not c.target_id)
  c:disengage(enemy)
  assert(c.kills==1,'release after fight must not double count its death observation')
end

do
  local c,me=scenario(true,{{x=4,y=0},{x=2,y=0}})
  act.ready=function() return false end
  c:fight(me,20,nil,1)
  assert(c.target_id==1,'a boss already in close range keeps focus; crowding is handled by escape decisions')
end
do
  local c,me=scenario(true,{{x=4,y=0},{x=2,y=0},{x=7,y=0}})
  act.ready=function() return false end
  c.target_id,c.retargeted=3,0
  c:fight(me,20,nil,1)
  assert(c.target_id==1,'a distant retained target must not divert a newly close boss focus to nearby trash')
end

for _,case in ipairs({
  {name='zero mana',expected=3},
  {name='weak retained Fallen',weak=true,expected=3},
  {name='healthy boundary',life=90,expected=3},
  {name='hurt',life=40,expected=3},
  {name='Fallen in the way',way=true,expected=2},
  {name='Fallen in the way, hurt',way=true,life=40,expected=2},
  {name='weak retained Fallen in the way',way=true,weak=true,expected=2},
  {name='cooldown',recent=true,expected=1},
  {name='explicit focus',focus=3,expected=2},
  {name='invalid explicit focus',focus=99,expected=2},
  {name='non-Fallen blocker',blocker='Zombie',expected=2},
  {name='unique blocker',flag='unique',expected=2},
  {name='champion blocker',flag='champion',expected=2},
  {name='superunique blocker',flag='superunique',expected=2},
  {name='boss blocker',flag='boss',expected=2},
  {name='minion blocker',flag='minion',expected=2},
  {name='dead Shaman',dead=true,expected=2},
  {name='ignored Shaman',ignored=true,expected=2},
  {name='unattackable Shaman',unattackable=true,expected=2},
  {name='obscured Shaman',obscured=true,expected=2},
  {name='failed sight query',sight_error=true,expected=2},
  {name='outside engagement',distance=21,expected=2},
  {name='rejected Shaman',rejected=true,expected=2},
}) do
  local enemies={{x=7,y=0},{x=2,y=0},{x=case.distance or 12,y=0,priority=100}}
  -- Fallen that are neither upon her nor on the line to the Shaman are passed over for it.
  if case.expected==3 then enemies[1],enemies[2]={x=0,y=7},{x=0,y=6} end
  local c,me,calls=scenario(false,enemies)
  me.mana,me.life=0,case.life or 100
  c.melee_ok=true
  enemies[1].name,enemies[2].name,enemies[3].name='Fallen',case.blocker or 'Fallen','Fallen Shaman'
  if case.flag then enemies[2][case.flag]=true end
  c.target_id,c.target_life,c.target_progress=1,100,10000
  c.retargeted=case.recent and 9800 or 0
  if case.weak then
    c.target_id,c.target_life=2,25
    enemies[2].life_percent=25
  end
  if case.dead then enemies[3].alive=false end
  if case.ignored then c.ignored[3]=20000 end
  if case.unattackable then enemies[3].attackable=false end
  if case.obscured or case.sight_error then
    c.sight={[3]={at=10000,seen=true}}
    map.line_of_sight=function(_,_,x)
      if x==enemies[3].x and case.sight_error then error('room changed') end
      return x~=enemies[3].x
    end
  end
  local accept=case.rejected and function(unit) return unit.id~=3 end or nil
  c:fight(me,20,accept,case.focus)
  assert(c.target_id==case.expected,'healthy Shaman priority must preserve protection: '..case.name)
  if case.expected==3 then
    assert(not c.resting and #calls.casts==0 and #calls.moves>0,
      'zero-mana Shaman selection must allow the existing melee approach outside attack range')
  end
end

for _,pair in ipairs({{'Fallen Shaman','Fallen'},{'Carver Shaman','Carver'},
  {'Devilkin Shaman','Devilkin'},{'Dark Shaman','Dark One'}}) do
  local enemies={{x=0,y=6,priority=100},{x=12,y=0}}
  local c,me=scenario(false,enemies)
  enemies[1].name,enemies[2].name=pair[2],pair[1]
  me.mana=0
  c.melee_ok=true
  c.target_id,c.target_life,c.target_progress=1,25,10000
  enemies[1].life_percent=25
  act.ready=function() return false end
  c:fight(me,20)
  assert(c.target_id==2,'Shaman preference must beat the ordinary Fallen score and weak-target retention: '..pair[1])
end

for _,kind in ipairs({'missile','pressure'}) do
  local enemies={{x=0,y=6},{x=12,y=0,priority=100}}
  local c,me,calls=scenario(false,enemies)
  enemies[1].name,enemies[2].name='Fallen','Fallen Shaman'
  c.target_id,c.target_life,c.target_progress=1,100,10000
  c.plan={ [kind]=true, since=10000 }
  local plan=c.plan
  act.ready=function() return false end
  c:fight(me,20)
  assert(c.target_id==2 and c.plan==plan and #calls.moves==0 and #calls.casts==0,
    'Shaman retargeting must preserve animation readiness and active escape ownership: '..kind)
end

for _,weak in ipairs({false,true}) do
  local enemies={{x=weak and 2 or 7,y=0},{x=2,y=0},{x=12,y=0,priority=100},{x=3,y=0}}
  local c,me=scenario(false,enemies)
  enemies[1].name,enemies[2].name,enemies[3].name,enemies[4].name='Fallen','Fallen','Fallen Shaman','Zombie'
  c.target_id,c.target_life,c.target_progress=1,100,10000
  if weak then enemies[1].life_percent=25; c.target_life=25 end
  act.ready=function() return false end
  c:fight(me,20)
  assert(c.target_id==(weak and 1 or 4),'bypassing ordinary Fallen must not hide a different immediate blocker')
end

for _,retained in ipairs({false,true}) do
  for _,elite in ipairs({false,true}) do
    local enemies={{x=2,y=0},{x=12,y=0,priority=100},{x=3,y=0}}
    local c,me=scenario(false,enemies)
    enemies[1].name,enemies[2].name='Fallen','Fallen Shaman'
    enemies[3].name=elite and 'Fallen' or 'Zombie'
    enemies[3].unique=elite
    if retained then c.target_id,c.target_life,c.target_progress=3,100,10000 end
    act.ready=function() return false end
    c:fight(me,20)
    assert(c.target_id==3,'new or close retained targets must still protect against non-ordinary blockers')
  end
end


for _,case in ipairs({
  {bolt=8,nova=1,static=0,off=true},
  {bolt=7,nova=1,static=1,off=false}, -- level 9 committed Charged Bolt build: 7 CB, 1 FN, 1 SF
  {bolt=4,nova=1,static=4,off=true}, -- old Maxroll build is off the committed Charged Bolt order
  {bolt=5,nova=0,static=0,level=5,off=false},
  {bolt=6,nova=0,static=0,level=6,off=true},
  {bolt=5,nova=1,static=0,level=6,off=false},
  {bolt=5,nova=0,static=1,level=6,off=true},
  {bolt=6,nova=1,static=0,level=7,off=false},
  {bolt=5,nova=1,static=1,level=7,off=true},
  {bolt=6,nova=1,static=1,level=8,off=false},
  {bolt=0,nova=0,static=0,off=false},
  {bolt=2,nova=0,static=0,off=false},
  {bolt=5,nova=0,static=0,fire=1,off=true},
}) do
  local c,me=scenario(true,{})
  c.build=require('lib.builds').sorceress
  me.level,me.skill_points=case.level or 9,12 -- Unspent reset points must not inflate the prefix.
  local skills={
    {id=38,name='Charged Bolt',base_level=case.bolt,level=case.bolt+3,owner=-1},
    {id=44,name='Frost Nova',base_level=case.nova,level=case.nova,owner=-1},
    {id=42,name='Static Field',base_level=case.static,level=case.static,owner=-1},
    {id=36,name='Fire Bolt',base_level=case.fire or 0,level=3,owner=-1},
    {id=0,name='Attack',base_level=20,level=20,owner=-1},
    {id=40,name='Frozen Armor',base_level=1,level=1,owner=123},
    {id=999,name='unknown',base_level=20,level=20,owner=-1},
  }
  game.skills=function() return skills end
  game.skill_info=function(id) if id~=999 then return {class_id=id==0 and -1 or 1} end end
  assert(c:off_build()==case.off,
    'build drift must compare only allocated class points against the current ordered prefix')
end

do
  local c,me=scenario(true,{})
  c.build=require('lib.builds').sorceress
  local bolt={id=38,name='Charged Bolt',base_level=0,level=3,owner=-1}
  local nova={id=44,name='Frost Nova',base_level=0,level=3,owner=-1}
  local static={id=42,name='Static Field',base_level=0,level=3,owner=-1}
  local skills={bolt,nova,static,
    {id=38,name='Charged Bolt',base_level=20,level=20,owner=123},
    {id=44,name='Frost Nova',base_level=20,level=20,owner=123},
    {id=42,name='Static Field',base_level=20,level=20,owner=123}}
  game.skills=function() return skills,true end
  game.skill_info=function() return {class_id=1} end
  game.class_skills=function() return {
    {id=38,name='Charged Bolt',required_level=1,max_level=20,prerequisites={}},
    {id=44,name='Frost Nova',required_level=6,max_level=20,prerequisites={}},
    {id=42,name='Static Field',required_level=6,max_level=20,prerequisites={}},
  } end
  do -- Committed Charged Bolt order: five bolts through level 5 + Den, Frost Nova at 6, bolt at 7, Static Field at 8, then bolts to 20
    local builds=require 'lib.builds'
    local order,count=c.build.skills,{}
    for i=1,22 do count[order[i]]=(count[order[i]] or 0)+1 end
    assert(order[5]=='Charged Bolt' and order[6]=='Frost Nova' and order[7]=='Charged Bolt'
      and order[8]=='Static Field' and order[9]=='Charged Bolt' and order[22]=='Charged Bolt'
      and order[23]=='Static Field' and count['Charged Bolt']==20 and count['Frost Nova']==1 and count['Static Field']==1,
      'the sorceress commits to Charged Bolt through level 20 with Frost Nova at 6, Static Field at 8, and spare points in Static Field')
    local maxroll=builds.for_class('sorceress','maxroll')
    local mcount={}
    for i=1,17 do mcount[maxroll.skills[i]]=(mcount[maxroll.skills[i]] or 0)+1 end
    assert(maxroll.skills[5]=='Frost Nova' and maxroll.skills[6]=='Static Field'
      and maxroll.skills[10]=='Telekinesis' and maxroll.skills[11]=='Frozen Armor'
      and maxroll.skills[12]=='Nova' and mcount['Charged Bolt']==4 and mcount['Static Field']==4 and mcount['Nova']==6,
      'the historical maxroll variant stays intact for comparisons')
    assert(builds.for_class('sorceress')==c.build and builds.for_class('sorceress','')==c.build,'no variant is the build itself')
    local trial=builds.for_class('sorceress','level12')
    assert(trial~=c.build and trial.progress_level==12 and trial.skills~=c.build.skills
      and builds.for_class('sorceress','level12+maxroll').skills==maxroll.skills and trial.variant=='level12'
      and c.build.progress_level==nil,'a variant is the build with what the trial changes laid over it')
    assert(builds.players_at(trial,4)==5 and trial.loot_sale.per_cell==30 and builds.players_at(c.build,4)==1,
      'the level-12 objective plays at five players and sells down to 30 gold a cell')
    assert(builds.players_at(builds.for_class('sorceress','level12+p3'),4)==3,'a later variant overrides its count')
    for name,want in pairs({cbmax={9,1,1},cbstatic={7,3,1}}) do
      local n={}
      for i=1,11 do local s=builds.for_class('sorceress','level12+'..name).skills[i]; n[s]=(n[s] or 0)+1 end
      assert(n['Charged Bolt']==want[1] and n['Static Field']==want[2] and n['Frost Nova']==want[3],
        name..' spends the eleven points to level 12 as its comment says')
    end
    for name,want in pairs({fire9={9,1,1},fire8={8,2,1}}) do
      local fire=builds.for_class('sorceress','level12+'..name)
      local n={}
      for i=1,11 do local s=fire.skills[i]; n[s]=(n[s] or 0)+1 end
      assert(n['Fire Bolt']==want[1] and n['Static Field']==want[2] and n['Frost Nova']==want[3]
        and fire.element=='fire' and fire.attacks[1].name=='Fire Bolt' and fire.players==5,
        name..' spends the eleven points on Fire Bolt and weighs monsters by fire')
    end
    assert(builds.for_class('sorceress','level12+den5').den_players==5 and trial.den_players==8
      and c.build.den_players==nil,'the level-12 objective opens at eight players; a variant can change that')
    assert(not pcall(builds.for_class,'sorceress','levl12'),'a name that is no variant is refused, not taken for the plain build')
    local banded=builds.for_class('sorceress','level12+b358')
    assert(builds.players_at(banded,1)==3 and builds.players_at(banded,5)==3 and builds.players_at(banded,6)==5
      and builds.players_at(banded,8)==5 and builds.players_at(banded,9)==8 and builds.players_at(banded,30)==8,
      'a count by level holds from its level until the next')
    assert(builds.players_at(c.build,4)==1 and builds.players_at({},4)==nil,'a plain count, or none')
  end
  local t,learned=10000,{}
  charon.now=function() return t end
  charon.frame=function() return t/40 end
  me.stat_points,me.skill_points=0,1
  act.add_skill=function(id)
    learned[#learned+1]=id; me.skill_points=me.skill_points-1
    for _,skill in ipairs({bolt,nova,static}) do
      if skill.id==id then skill.base_level=skill.base_level+1 end
    end
  end
  local function spend()
    t=t+40; c:spend_points(me)
    t=t+40; c:spend_points(me)
  end
  do -- stat points, as Maxroll has them: Vitality to level 10, strength with the points of 11 to 13, then Vitality again
    local kept_base,kept_add,kept_level,kept_skill=game.base_stat,act.add_stat,me.level,me.skill_points
    local strength,vitality,spent=10,10,{}
    game.base_stat=function(_,_,stat) return stat==0 and strength or vitality end
    act.add_stat=function(stat)
      spent[#spent+1]=stat
      if stat==0 then strength=strength+1 else vitality=vitality+1 end
      me.stat_points=me.stat_points-1
    end
    me.skill_points=0
    me.level,me.stat_points=2,5
    for _=1,5 do spend() end
    assert(#spent==5 and spent[1]==3 and spent[5]==3,'the points of level 2 go to Vitality')
    me.level,me.stat_points=3,5; spent={}
    for _=1,5 do spend() end
    assert(#spent==5 and spent[1]==3 and spent[5]==3,'and so do those of level 3')
    me.level,me.stat_points=10,5; spent={}
    for _=1,5 do spend() end
    assert(#spent==5 and spent[1]==3 and spent[5]==3 and strength==10,'and those of every level to 10')
    for level=11,13 do
      me.level,me.stat_points=level,5; spent={}
      for _=1,5 do spend() end
      assert(#spent==5 and spent[1]==0 and spent[5]==0,'those of levels 11 to 13 go to strength')
    end
    assert(strength==25,'which they bring to 25')
    me.level,me.stat_points=14,5; spent={}
    for _=1,5 do spend() end
    assert(spent[1]==3 and spent[5]==3,'and from there it is Vitality again')
    game.base_stat,act.add_stat,me.level,me.skill_points=kept_base,kept_add,kept_level,kept_skill
    me.stat_points=0
  end
  for _,level in ipairs({2,3,4,5,5}) do -- the fifth allocation is the Den reward
    me.level,me.skill_points=level,1
    assert(c:next_skill(me).id==38,'opening levels and Den point must learn Charged Bolt despite bonus/item ranks')
    spend()
  end
  assert(bolt.base_level==5 and me.skill_points==0 and not c:off_build(),'five bolts through level 5 + Den without drift')
  me.level,me.skill_points=6,1
  assert(c:next_skill(me).id==44,'Frost Nova must be learned at level 6')
  spend()
  me.level,me.skill_points=7,1
  assert(c:next_skill(me).id==38,'level 7 continues Charged Bolt to rank 6')
  spend()
  me.level,me.skill_points=8,1
  assert(c:next_skill(me).id==42,'Static Field must be learned at level 8 when committing to Andariel')
  spend()
  for level=9,12 do
    me.level,me.skill_points=level,1
    assert(c:next_skill(me).id==38,'levels 9+ continue dumping into Charged Bolt')
    spend()
  end
  assert(bolt.base_level==10 and nova.base_level==1 and static.base_level==1 and not c:off_build(),
    'level 12 has 10 Charged Bolt, 1 Frost Nova, and 1 Static Field without drift')

  -- Verify the level-5 hold path on the maxroll variant.
  c.build=require('lib.builds').for_class('sorceress','maxroll')
  bolt.base_level,nova.base_level,static.base_level=0,0,0
  for _,level in ipairs({2,3,4,4}) do -- the fourth allocation is the early Den reward
    me.level,me.skill_points=level,1
    assert(c:next_skill(me).id==38,'maxroll opening level and Den points must learn Charged Bolt')
    spend()
  end
  me.level,me.skill_points=5,1
  spend()
  assert(bolt.base_level==4 and me.skill_points==1 and c:next_skill(me)==nil and not c:off_build(),
    'four learned bolts at five must hold the spare point without reporting build drift')
  bolt.base_level=0; me.skill_points=5 -- a reset has the same ordered hold
  for _=1,5 do spend() end
  assert(bolt.base_level==4 and me.skill_points==1 and c:next_skill(me)==nil,
    'a reset backlog must fill the first four bolts and then wait for level six')
  me.level,me.skill_points=6,2
  assert(c:next_skill(me).id==44,'Frost Nova must be the first level-six allocation')
  spend()
  assert(c:next_skill(me).id==42,'Static Field must follow Frost Nova as the sixth allocated point')
  spend()
  assert(me.skill_points==0 and nova.base_level==1 and static.base_level==1 and not c:off_build(),
    'the saved point and level-six point must learn both utility skills without drift')
  for level=7,9 do
    me.level,me.skill_points=level,1
    assert(c:next_skill(me).id==42,'the points of levels 7 to 9 go to Static Field')
    spend()
  end
  assert(static.base_level==4 and bolt.base_level==4 and learned[#learned]==42 and not c:off_build(),
    'which has four by level 9, and Charged Bolt its four')
end
do -- Post-respec Nova order (around level 18-20): utility one-pointers, hard Nova up to level cap, spare points to Static Field
  local c,me=scenario(true,{})
  c.build=require('lib.builds').for_class('sorceress','novarespec')
  local warmth={id=37,name='Warmth',base_level=0,owner=-1}
  local fnova={id=44,name='Frost Nova',base_level=0,owner=-1}
  local static={id=42,name='Static Field',base_level=0,owner=-1}
  local tk={id=43,name='Telekinesis',base_level=0,owner=-1}
  local tp={id=54,name='Teleport',base_level=0,owner=-1}
  local nova={id=48,name='Nova',base_level=0,owner=-1}
  local skills={warmth,fnova,static,tk,tp,nova}
  game.skills=function() return skills,true end
  game.skill_info=function() return {class_id=1} end
  game.class_skills=function() return {
    {id=37,name='Warmth',required_level=1,max_level=20,prerequisites={}},
    {id=44,name='Frost Nova',required_level=6,max_level=20,prerequisites={}},
    {id=42,name='Static Field',required_level=6,max_level=20,prerequisites={}},
    {id=43,name='Telekinesis',required_level=6,max_level=20,prerequisites={}},
    {id=54,name='Teleport',required_level=18,max_level=20,prerequisites={43}},
    {id=48,name='Nova',required_level=12,max_level=20,prerequisites={42}},
  } end
  local t=10000
  charon.now=function() return t end
  charon.frame=function() return t/40 end
  act.add_skill=function(id)
    me.skill_points=me.skill_points-1
    for _,s in ipairs(skills) do if s.id==id then s.base_level=s.base_level+1 end end
  end
  local function spend() t=t+40; c:spend_points(me); t=t+40; c:spend_points(me) end
  me.stat_points,me.level,me.skill_points=0,17,5
  for _=1,5 do spend() end
  assert(warmth.base_level==1 and fnova.base_level==1 and static.base_level==1 and tk.base_level==1
    and tp.base_level==0 and me.skill_points==1 and c:next_skill(me)==nil,
    'before level 18 the fifth point holds for Teleport instead of overflowing')
  me.level,me.skill_points=18,15 -- 4 already spent + 15 = 19 total (level 18 + Den + Radament)
  for _=1,15 do spend() end
  assert(tp.base_level==1 and nova.base_level==7 and static.base_level==8 and me.skill_points==0 and not c:off_build(),
    'at level 18 Nova fills to its level-18 cap (7) and all 7 spare points go into Static Field')
  me.level,me.skill_points=19,1
  assert(not c:off_build(),'leveling up before spending the new point must not report drift')
  assert(c:next_skill(me).id==48,'level 19 raises Nova cap to 8 so the next point goes to Nova')
  spend()
  assert(nova.base_level==8 and static.base_level==8 and not c:off_build(),'level 19 reaches 8 Nova and 8 Static Field')
  warmth.base_level=2
  assert(c:off_build(),'an extra point in Warmth must still be caught as off-build')
end
do -- allocations are single owned requests, including across reload and late replies
  local function fixture(kind)
    local c,me=scenario(false,{})
    local t,epoch,rank,sends=10000,1,10,0
    local skills={}
    c.build={stats={3},skills={'Charged Bolt'}}
    me.stat_points,me.skill_points=kind=='stat' and 2 or 0,kind=='skill' and 2 or 0
    charon.now=function() return t end
    charon.frame=function() return t/40 end
    charon.game_id=function() return epoch end
    game.base_stat=function() return rank end
    game.skills=function() return skills,true end
    game.class_skills=function() return {{id=38,name='Charged Bolt',required_level=1,max_level=20,prerequisites={}}} end
    local function send()
      assert(store.get('combat.allocation.state')=='pending' and store.get('combat.allocation.id')~=nil,
        'ownership must be durable before the native allocation')
      sends=sends+1
    end
    act.add_stat,act.add_skill=send,send
    return {
      me=me,skills=skills,build=c.build,
      poll=function() return c:spend_points(me) end,
      advance=function(frames) t=t+40*(frames or 1) end,
      rank=function(value) rank=value end,
      sends=function() return sends end,
      reload=function() package.loaded['lib.combat']=nil; c=require('lib.combat').new(c.build) end,
      epoch=function() epoch=epoch+1 end,
    }
  end
  local f=fixture('stat')
  assert(f.poll()=='pending' and f.sends()==1)
  f.me.stat_points=1; f.me.strength=999; f.advance(2)
  assert(f.poll()=='pending' and f.sends()==1,'gear and unspent counter changes prove nothing')
  f.reload(); f.advance()
  assert(f.poll()=='pending' and f.sends()==1,'reload must restore original ownership')
  f.rank(11); f.advance()
  assert(f.poll()=='done' and f.sends()==1,'one exact base stat point proves completion')
  assert(f.poll()=='done' and f.sends()==1,'same frame cannot send a second allocation')
  f.advance(); assert(f.poll()=='pending' and f.sends()==2,'next allocation starts only on a later tick')

  f=fixture('stat'); f.poll(); f.advance(11)
  assert(f.poll()=='failed' and f.sends()==1,'unanswered request fails at the action budget')
  f.reload(); f.advance(50)
  assert(f.poll()=='failed' and f.sends()==1,'failure quarantines ownership without retry')
  f.rank(11)
  assert(f.poll()=='done' and f.sends()==1,'late exact proof remains observable')

  f=fixture('stat'); f.poll(); f.rank(12); f.advance()
  assert(f.poll()=='failed','more than one rank is inconsistent')
  f.rank(11); f.advance()
  assert(f.poll()=='failed' and f.sends()==1,'an inconsistent rank must never be automatically repaired')

  f=fixture('stat'); f.poll(); f.epoch(); f.advance()
  assert(f.poll()=='pending' and f.sends()==2,'new game must discard old ownership even with the same player')
  f=fixture('stat'); f.poll(); f.me.id=2; f.advance()
  assert(f.poll()=='pending' and f.sends()==2,'new player must discard old ownership')
  f=fixture('stat'); f.poll(); f.me.name='Other'; f.advance()
  assert(f.poll()=='pending' and f.sends()==2,'character name is part of ownership')

  f=fixture('stat'); f.me.alive=false
  assert(f.poll()=='blocked' and f.sends()==0,'dead player cannot allocate')
  f.me.alive=true; game.base_stat=function() end
  assert(f.poll()=='blocked' and f.sends()==0,'missing base stat cannot allocate')
  f=fixture('skill'); game.skills=function() end
  assert(f.poll()=='blocked' and f.sends()==0,'missing skill snapshot cannot allocate')
  for _,rows in ipairs({{},{{id=38,name='Charged Bolt',owner=-1,base_level=0,level=1}}}) do
    f=fixture('skill'); game.skills=function() return rows,false end
    assert(f.poll()=='blocked' and f.sends()==0,'an incomplete skill list must never establish a baseline')
  end
  for _,rows in ipairs({{},{{id=38,name='Charged Bolt',owner=-1,base_level=1,level=1}}}) do
    f=fixture('skill'); assert(f.poll()=='pending')
    game.skills=function() return rows,false end
    f.advance()
    assert(f.poll()=='pending' and f.sends()==1,'an incomplete skill list must never acknowledge allocation')
  end
  f=fixture('skill'); game.skills=function() return {},true end
  local complete_state,complete_receipt=f.poll()
  assert(complete_state=='pending' and complete_receipt.base==0 and f.sends()==1,
    'a complete empty skill list establishes absent innate rank zero')
  f=fixture('skill'); f.skills[1]={id=38,name='Charged Bolt',owner=-1,level=3}
  assert(f.poll()=='blocked' and f.sends()==0,'missing innate base rank cannot allocate')

  for _,owner in ipairs({false,'unknown',-2,0.5,4294967296,0/0}) do
    f=fixture('skill')
    f.build.skills={'Charged Bolt','Charged Bolt'}
    f.me.skill_points=1
    f.skills[1]={id=38,name='Charged Bolt',base_level=1,level=3,owner=owner~=false and owner or nil}
    assert(f.poll()=='blocked' and f.sends()==0,
      'a matching skill with missing or invalid owner cannot establish absent innate rank zero')
  end

  f=fixture('skill'); assert(f.poll()=='pending')
  f.skills[1]={id=38,name='Charged Bolt',base_level=1,level=3}
  f.advance()
  assert(f.poll()=='pending' and f.sends()==1,'missing owner must never prove an innate skill allocation')
  f.skills[1].owner=4294967295
  assert(f.poll()=='done','the unsigned innate owner sentinel proves the exact rank')

  for _,phase in ipairs({'initial reset','pending publish','new scope reset'}) do
    f=fixture('stat')
    if phase=='new scope reset' then f.poll(); f.epoch(); f.advance() end
    local saved_set=store.set
    store.set=function(key,value)
      if key=='combat.allocation.base' and (phase~='pending publish' or value~=nil) then error('injected write failure') end
      return saved_set(key,value)
    end
    local before=f.sends()
    assert(f.poll()=='failed' and f.sends()==before,'partial '..phase..' must fail without native dispatch')
    store.set=saved_set
    f.reload(); f.advance()
    assert(f.poll()=='failed' and f.sends()==before,'partial '..phase..' stays quarantined across reload')
  end

  f=fixture('stat'); assert(f.poll()=='pending')
  store.set('combat.allocation.base',nil)
  f.reload(); f.advance()
  assert(f.poll()=='failed' and f.sends()==1,'a malformed ready receipt must fail before arithmetic or resend')

  f=fixture('stat')
  local saved_get=store.get
  store.get=function() error('injected read failure') end
  assert(f.poll()=='failed' and f.sends()==0,'storage read exceptions must stay inside allocation')
  store.get=saved_get
  assert(f.poll()=='failed' and f.sends()==0,'local quarantine prevents dispatch after unknown storage failure')

  f=fixture('stat')
  local saved_set=store.set
  store.set=function() error('storage unavailable') end
  assert(f.poll()=='failed' and f.sends()==0,'unavailable storage must prevent dispatch')
  store.set=saved_set
  assert(f.poll()=='failed' and f.sends()==0,'local quarantine survives recovery when no marker could be stored')

  f=fixture('stat'); assert(f.poll()=='pending')
  game.base_stat=function() error('injected proof failure') end
  f.advance()
  assert(f.poll()=='failed' and f.sends()==1,'proof exceptions must stay inside allocation')
  game.base_stat=function() return 11 end
  assert(f.poll()=='done' and f.sends()==1,'a transient observation fault must still allow late exact proof')

  f=fixture('skill')
  f.skills[1]={id=38,name='Charged Bolt',owner=17,base_level=5,level=5}
  assert(f.poll()=='pending' and f.sends()==1,'absent innate skill has base rank zero')
  f.skills[1].base_level=6
  f.skills[2]={id=42,name='Static Field',owner=-1,base_level=1,level=1}
  f.me.skill_points=5; f.advance()
  assert(f.poll()=='pending','item-owned copies, unrelated skills and level-up points are not proof')
  f.skills[3]={id=38,name='Charged Bolt',owner=-1,base_level=1,level=9}
  f.advance(); assert(f.poll()=='done' and f.sends()==1,'innate zero-to-one rank proves learning')

  f=fixture('stat'); act.add_stat=function() return false end
  local state,r=f.poll()
  assert(state=='failed' and r.refused and r.sends==0,'native false is a pre-send refusal')
  f.rank(11); f.advance()
  assert(f.poll()=='failed','a refused request cannot claim credit for a later point')

  f=fixture('stat'); act.add_stat=function() error('delivery unknown') end
  assert(f.poll()=='failed','a native error retains ownership without stopping observation')
  f.reload(); f.rank(11); f.advance()
  assert(f.poll()=='done','an uncertain native error still allows late exact proof')
end
do
  local c,me=scenario(false,{})
  local builds=require('lib.builds')
  c.build=builds.barbarian
  me.level=6
  local bash={id=126,name='Bash',base_level=3,owner=-1}
  local sword={id=127,name='Sword Mastery',base_level=1,owner=-1}
  local axe={id=128,name='Axe Mastery',base_level=1,owner=-1}
  local howl={id=130,name='Howl',base_level=0,owner=-1}
  local prerequisites={bash.id}
  local howl_level=7
  game.skills=function() return {bash,sword,axe,howl} end
  game.class_skills=function() return {
    {id=126,name='Bash',required_level=1,max_level=20,prerequisites={}},
    {id=127,name='Sword Mastery',required_level=1,max_level=20,prerequisites={}},
    {id=128,name='Axe Mastery',required_level=1,max_level=20,prerequisites={}},
    {id=130,name='Howl',required_level=howl_level,max_level=20,prerequisites={}},
    {id=133,name='Double Swing',required_level=6,max_level=20,prerequisites=prerequisites},
  } end
  assert(c:next_skill(me)==nil,'an unavailable first required skill must block a later learnable barbarian skill')
  howl_level=1
  assert(c:next_skill(me).id==130,'the barbarian must resume its first required skill when available')
  howl.base_level=1; prerequisites={132}
  local class_skills=game.class_skills
  game.class_skills=function()
    local result=class_skills()
    result[#result+1]={id=132,name='Leap',required_level=6,max_level=20,prerequisites={}}
    return result
  end
  assert(c:next_skill(me).id==132,'a missing barbarian prerequisite must be learned before its planned skill')
  game.skills=function() return {bash,sword,axe,howl,{id=132,name='Leap',base_level=1,owner=-1}} end
  assert(c:next_skill(me).id==133,'the planned barbarian skill must resume after learning its prerequisite')
  c.build=builds.default
  assert(c:next_skill(me)==nil,'the default basic-attack build must still allocate no skills')
  c.build={skills={'Missing Metadata','Bash'}}; bash.base_level=0
  assert(c:next_skill(me).id==126,'missing class metadata must keep its existing skip behavior')
end

local function health_scenario(life, maximum, active, projected, items)
  local c,me=scenario(true,{})
  me.life,me.max_life,me.mana,me.class=life,maximum,100,'sorceress'
  local state={active=active,projected=projected,used={},items=items or {
    {id=40,code='hp1',location='belt',grid_x=0},
    {id=41,code='rvs',location='container',page=0}}}
  game.state=function(kind,id,flag)
    assert(kind=='player' and id==me.id and flag==100)
    return state.active
  end
  game.stat=function(kind,id,stat)
    assert(kind=='player' and id==me.id and stat==74)
    return state.projected
  end
  game.items=function() return state.items end
  act.use_belt=function(slot)
    for _,item in ipairs(state.items) do
      if item.location=='belt' and item.grid_x==slot then state.used[#state.used+1]=item; return end
    end
    error('requested an empty belt slot')
  end
  act.use_item=function(item) state.used[#state.used+1]=item end
  return c,me,state
end

do
  local c,me,state=health_scenario(160,200,false,nil,{
    {id=91,code='hp1',location='container',page=4},
    {id=92,code='hp1',location='container',page=0}})
  game.inventory_slots=game.items
  game.items=function() error('potion selection should use the compact slot read') end
  c:drink(me)
  assert(#state.used==1 and state.used[1].id==92,'drink the owned potion from inventory page zero')
  game.inventory_slots=nil
end

for _,case in ipairs({
  {life=160,max=200,code='hp1'}, -- Drink above 70% when the complete dose fits.
  {life=170,max=200,code='hp1'}, -- Exact 30-point fit.
  {life=185,max=200,code='hp1'}, -- Half the dose would be used: she drinks ("potion proactively").
  {life=185.1,max=200},          -- Less than half of it: kept.
  {life=60,max=100,active=true,projected=69,code='hp1'}, -- Conservative upper percent leaves 30 free.
  {life=60,max=100,active=true,projected=84,code='hp1'}, -- Half a dose still unfilled behind the one at work.
  {life=60,max=100,active=true,projected=85},
  {life=60,max=100,active=true,projected=94},
  {life=160,max=200,projected=94,code='hp1'}, -- Inactive projection is stale.
  {life=948,max=1000,active=true,projected=94,code='hp1'}, -- Integer-percent rounding.
  {life=948,max=1000,active=true,projected=93}, -- Inconsistent even allowing rounding.
}) do
  local c,me,state=health_scenario(case.life,case.max,case.active,case.projected)
  c:drink(me)
  assert((state.used[1] and state.used[1].code)==case.code,'health use must fit the unfilled gap after queued healing')
end

for _,projected in ipairs({0,-1,101,math.huge,0/0,'94',false}) do
  local c,me,state=health_scenario(60,100,true,projected)
  c:drink(me)
  assert(#state.used==0,'pending or invalid active projection must withhold regular stacking')
end
do
  local c,me,state=health_scenario(60,100,true,nil)
  c:drink(me)
  assert(#state.used==0,'missing active projection must withhold regular stacking')
  state.active=false
  c:drink(me)
  assert(state.used[1].code=='hp1','effect end must restore current-gap potion fitting')
end
do
  -- Staff work that waits on her life: a potion though it heals more than she lacks.
  local hp1={{id=40,code='hp1',location='belt',grid_x=0}}
  local c,me,state=health_scenario(90,100,false,nil,hp1)
  c:drink(me)
  assert(#state.used==0,'at nine tenths of her life a potion of thirty is too much, and kept')
  c.heal_first=charon.now()
  c:drink(me)
  assert(state.used[1] and state.used[1].code=='hp1','unless the fight in hand waits on her life: then she drinks and goes in')
  -- (Not one she has next to no use for: lacking 3 of her life, a potion of
  -- thirty fills her at once and the next blow would ask for another.)
  c,me,state=health_scenario(97,100,false,nil,hp1)
  c.heal_first=charon.now()
  c:drink(me)
  assert(#state.used==0,'a fight that waits on her life is no reason to drink a potion of which a tenth would be used')
  c,me,state=health_scenario(80,100,true,90,hp1)
  c.heal_first=charon.now()
  c:drink(me)
  assert(#state.used==0,'one potion at a time: with one at work she waits for it')
  c,me,state=health_scenario(90,100,false,nil,hp1)
  c.heal_first=charon.now()-5000
  c:drink(me)
  assert(#state.used==0,'and an old word from the policy no longer counts')
end

do
  -- With a healing potion still at work in her, an elite and its company are
  -- not picked a fight with: only what is upon her, and a boss.
  local function pick(flag,x,mending,life)
    local c,me=scenario(true,{{x=x,y=0,[flag]=true}})
    me.life,me.max_life=life or 60,100
    game.state=function(kind,id,state) return kind=='player' and state==100 and mending end
    local unit=c:threat(me,20)
    return unit and unit.id
  end
  assert(pick('unique',8,false)==1,'an elite is a target like another while no potion is at work')
  for _,flag in ipairs{'unique','superunique','champion','minion'} do
    assert(pick(flag,8,true)==nil,'with one at work it is not picked a fight with: '..flag)
  end
  assert(pick('unique',3,true)==1,'unless it is upon her')
  assert(pick('boss',8,true)==1,'and a boss is not put off')
  assert(pick('plain',8,true)==1,'nor what is no elite')
  assert(pick('unique',8,true,100)==1,'a potion state on a character with her whole life is nothing at work')
end

do -- a pack is judged by a race: the time she needs to kill it against the time it needs to kill her
  local c,me=scenario(true,{{x=6,y=0,unique=true},{x=7,y=0,minion=true},{x=6,y=1,minion=true}})
  local values=require 'lib.value'
  local supplies=require 'lib.supplies'
  local kept={dps=values.dps,life=values.life,answer=values.answer,chill=values.chill,resist=values.resist,
    mana=supplies.mana_points,heal=supplies.life_points,skills=c.known_skills,neural=c.neural}
  local blow,chillable=5,true
  values.dps=function(_,chilled) return chilled and blow/2 or blow end
  values.life=function() return 40 end
  values.answer=function() return 0 end
  values.chill=function() return chillable and 0.5 or 1 end
  values.resist=function() return 0 end
  supplies.mana_points=function() return 0 end
  supplies.life_points=function() return 0 end
  local nova=false
  c.known_skills=function() return {['Charged Bolt']={level=4,mana=4,usable=true},['Frost Nova']=nova and {level=1,mana=9,usable=true} or nil} end
  c.neural={beside=function() return 20,4 end}
  me.life,me.max_life,me.mana=100,100,100
  local unit=game.units('monster')[1]
  local risk,to_kill,to_die=c:pack_lethality(me,unit)
  -- Three monsters of 40 life, 20 a cast: six casts, 3.3 s. Fifteen a second from them: 6.7 s to die.
  assert(math.abs(to_kill-6*0.55)<1e-9 and math.abs(to_die-100/15)<1e-9,'the two times, each fought beside the pack')
  assert(math.abs(risk-to_kill/(to_kill+to_die))<1e-9 and risk<1/3,'and her share of the race: a pack she kills in under half the time is hers')
  blow=9
  assert(c:pack_lethality(me,unit)>1/3,'the same pack hitting harder would kill her too soon for that')
  nova=true
  local chilled,_,slower=c:pack_lethality(me,unit)
  assert(chilled<1/3 and math.abs(slower-100/13.5)<1e-9,'with Frost Nova it is reckoned chilled, and is hers again')
  chillable=false
  assert(c:pack_lethality(me,unit)>1/3,'unless it cannot be chilled')
  chillable,blow=true,5
  me.mana=10
  local broke,forever=c:pack_lethality(me,unit)
  assert(broke==1 and forever==math.huge,'a pack she has not the mana to kill is not a race she can win')
  supplies.mana_points=function() return 40 end
  assert(c:pack_lethality(me,unit)<1/3,'the mana potions in hand count toward it')
  supplies.life_points=function() return 80 end
  local _,_,with_potions=c:pack_lethality(me,unit)
  assert(math.abs(with_potions-(100+50)/7.5)<1e-9,'and the healing in hand toward what she can take, up to half a life')
  values.answer=function() return 30 end
  assert(c:pack_lethality(me,unit)>1/3,'what a Lightning Enchanted elite answers her casts with from beside it counts against her')
  values.dps,values.life,values.answer,values.chill,values.resist=kept.dps,kept.life,kept.answer,kept.chill,kept.resist
  supplies.mana_points,supplies.life_points,c.known_skills,c.neural=kept.mana,kept.heal,kept.skills,kept.neural
end

do -- where the campaign says mana potions are kept (the Blood Moor), none is hers to drink
  local c=scenario(true,{})
  local supplies=require 'lib.supplies'
  local kept=supplies.mana
  supplies.mana=function() return 4 end
  c.elite_reserve=false
  assert(c:spare_mana()==4,'elsewhere she drinks what she has')
  c.hold_mana=true
  assert(c:spare_mana()==0,'in the Blood Moor none')
  c.reserve_open=true
  assert(c:spare_mana()==4,'unless she has no cast and no blow she will strike')
  supplies.mana=kept
end

for class,coefficient in pairs({sorceress=1,necromancer=1,druid=1,amazon=1.5,paladin=1.5,assassin=1.5,barbarian=2}) do
  local dose=30*coefficient
  local c,me,state=health_scenario(1000-dose,1000,false)
  me.class=class
  c:drink(me)
  assert(state.used[1].code=='hp1','class-adjusted normal dose must fit exactly: '..class)
  c,me,state=health_scenario(1000-dose/2,1000,false)
  me.class=class
  c:drink(me)
  assert(state.used[1].code=='hp1','half the class-adjusted dose is enough to drink it: '..class)
  c,me,state=health_scenario(1000-dose/2+0.1,1000,false)
  me.class=class
  c:drink(me)
  assert(#state.used==0,'less than half the class-adjusted dose is not: '..class)
end

for _,case in ipairs({
  {life=250,max=400,items={{id=1,code='hp1',location='belt',grid_x=0},
    {id=2,code='hp3',location='container',page=0},{id=3,code='hp2',location='belt',grid_x=1}},pick=2},
  {life=160,max=200,items={{id=1,code='hp5',location='belt',grid_x=0},
    {id=2,code='hp1',location='container',page=0}},pick=2},
  {life=160,max=200,items={{id=1,code='hp1',location='container',page=0},
    {id=2,code='hp1',location='belt',grid_x=3},{id=3,code='hp1',location='belt',grid_x=0}},pick=3},
  {life=160,max=200,items={{id=5,code='hp1',location='container',page=0},
    {id=2,code='hp1',location='container',page=0}},pick=2},
  {life=100,max=200,items={{id=1,code='hp5',location='belt',grid_x=0},
    {id=2,code='hp3',location='container',page=0}},pick=2}, -- Floor still prefers a full fitting dose.
  {life=20,max=40,items={{id=1,code='hp1',location='belt',grid_x=0},
    {id=2,code='hp5',location='container',page=0}},pick=2}, -- Oversized emergency picks strongest.
  {life=29,max=100,items={{id=1,code='hp1',location='belt',grid_x=0},
    {id=2,code='rvs',location='belt',grid_x=1},{id=3,code='rvl',location='container',page=0}},pick=2},
  {life=50,max=100,items={{id=1,code='rvl',location='container',page=0}},pick=1},
  {life=125,max=200,items={{id=1,code='rvs',location='container',page=0}},pick=1},
  {life=131,max=200,items={{id=1,code='rvs',location='container',page=0}}},
  {life=60,max=100,items={{id=1,code='rvl',location='belt',grid_x=0}}},
  {life=60,max=100,items={{id=1,code='hp1',location='container',page=4},
    {id=2,code='hp1',location='equipped'}}},
  {life=60,max=100,items={{id=1,code='hpX',location='belt',grid_x=0}}},
  {life=50,max=100,items={{id=1,code='hpX',location='belt',grid_x=0}},pick=1},
  {life=60,max=100,class='unknown',pick=41}, -- Class-independent rejuvenation still fits.
  {life=50,max=100,class='unknown',pick=40},
  {life=50,max=100,class='unknown',items={{id=1,code='rvs',location='container',page=0},
    {id=2,code='hp1',location='container',page=0}},pick=2},
}) do
  local c,me,state=health_scenario(case.life,case.max,true,0,case.items)
  state.active=false
  if case.class then me.class=case.class end
  if case.life/case.max<=0.5 then
    state.active=true
    game.stat=function() error('emergency floor must use current HP without projection') end
  end
  c:drink(me)
  assert((state.used[1] and state.used[1].id)==case.pick,
    'select the largest fitting carried dose, preserving emergency fallback and ties: life=' .. case.life
    .. ' class=' .. tostring(case.class) .. ' expected=' .. tostring(case.pick) .. ' got=' .. tostring(state.used[1] and state.used[1].id))
end

do
  local c,me,state=health_scenario(20,40,true,0)
  c:drink(me)
  assert(state.used[1].code=='hp1','exactly half life must allow an oversized regular dose')
  charon.now=function() return 11200 end
  c:drink(me)
  assert(#state.used==1,'preserve the strict 1200 ms health request gap')
  charon.now=function() return 11201 end
  c:drink(me)
  assert(#state.used==2,'retry health use after the existing gap')
end

do
  local c,me,state=health_scenario(60,100,true,94)
  me.in_town=true
  game.state=function() error('town healing must not inspect potion effects') end
  c:drink(me)
  assert(#state.used==0,'town healing must not request potions')
end

do
  local c,me,state=health_scenario(60,100,true,94)
  local saved_print,logs=print,{}
  print=function(message) logs[#logs+1]=message end
  c:drink(me)
  charon.now=function() return 12000 end
  c:drink(me)
  me.life=95; c:drink(me)
  me.life=60; c:drink(me)
  assert(#logs==1,'log queued-healing waits once while the same recovery remains active')
  state.active=false; me.life=100; c:drink(me)
  state.active=true; me.life=60; c:drink(me)
  assert(#logs==2,'a newly observed recovery gets one waiting trace')
  print=saved_print
end

for _,location in ipairs({'belt','container'}) do
  local c,me=scenario(true,{})
  me.mana=0
  local active,t,used=true,10000,{}
  charon.now=function() return t end
  charon.frame=function() return t+(location=='belt' and 0.5 or 0.25) end -- potions are counted once a frame
  game.state=function(kind,id,state)
    assert(kind=='player' and id==me.id and state==106,'read the client mana-potion state')
    return active
  end
  -- (Three: more than the two she keeps for an elite.)
  local items={{id=40,code='mp1',location=location,page=0,grid_x=0},{id=42,code='mp1',location=location,page=0,grid_x=1},
    {id=43,code='mp1',location=location,page=0,grid_x=2}}
  game.items=function() return items end
  act.use_belt=function(slot) used[#used+1]=items[slot+1].code end
  act.use_item=function(item) used[#used+1]=item.code end
  c:drink(me)
  assert(#used==0 and c.last_mana==0,'active mana regeneration must preserve regular mana potions')
  t=12000
  c:drink(me)
  assert(#used==0,'the retry gap must not consume another potion while mana regeneration continues')
  items[#items+1]={id=41,code='rvs',location=location,page=0,grid_x=3}
  c:drink(me)
  assert(#used==1 and used[1]=='rvs' and c.last_mana==t,'instant rejuvenation remains available during mana regeneration')
  active=false
  t=13000
  c:drink(me)
  assert(#used==1,'preserve the existing mana-potion retry gap')
  t=14000
  c:drink(me)
  assert(#used==2 and used[2]=='mp1','expired mana regeneration permits another regular mana potion')
  c.resting=true
  items={}
  t=15000 -- a new frame: the potions are counted again
  active=true
  assert(not c:out_of_mana(),'active mana regeneration must prevent restocking after the last potion')
  active=false
  assert(c:out_of_mana(),'an exhausted reserve after mana regeneration expires must still request restocking')
end

do -- a boss in sight is fought on a full pool: mana potions are drunk ahead, rejuvenations kept
  local c,me=scenario(true,{})
  me.max_mana,me.mana=100,60
  local active,t,used=false,20000,{}
  charon.now=function() return t end
  game.state=function() return active end
  local items={{id=40,code='mp1',location='belt',page=0,grid_x=0},{id=41,code='rvs',location='belt',page=0,grid_x=1}}
  game.items=function() return items end
  act.use_belt=function(slot) used[#used+1]=items[slot+1].code end
  act.use_item=function(item) used[#used+1]=item.code end
  c:drink(me)
  assert(#used==0,'at 60% mana with nothing special ahead no potion is drunk')
  c.boss_at=t
  c:drink(me)
  assert(#used==1 and used[1]=='mp1','with a boss in sight the pool is topped up from the belt')
  active=true; t=t+2000; c.boss_at=t
  c:drink(me)
  assert(#used==1,'a rejuvenation is not spent on a pool that is only less than full')
  active=false; me.mana=90; t=t+2000; c.boss_at=t
  c:drink(me)
  assert(#used==1,'a nearly full pool needs nothing')
  me.mana=60; t=t+2000
  c:drink(me)
  assert(#used==1,'once she is out of sight the usual threshold applies again')
end

do
  local enemies={{x=7,y=0,priority=100},{x=6,y=0}}
  local c,me=scenario(true,enemies)
  act.ready=function() return false end
  c.target_id,c.target_life,c.target_progress=1,24,10000
  enemies[1].life_percent=24
  c.retargeted=9800
  c:fight(me,20,nil,2)
  assert(c.target_id==1,'quest focus must retain the existing retarget cooldown')
  charon.now=function() return 10400 end
  c:fight(me,20,nil,2)
  assert(c.target_id==2,'quest focus must replace even a weak higher-value generic target after the cooldown')
end
for _,reason in ipairs({'missing','dead','ignored','obscured','distant','rejected'}) do
  local enemies={{x=7,y=0,priority=100},{x=6,y=0}}
  local c,me=scenario(true,enemies)
  act.ready=function() return false end
  local focus_id,accept=2,nil
  if reason=='missing' then focus_id=99 end
  if reason=='dead' then enemies[2].alive=false end
  if reason=='ignored' then c.ignored[2]=20000 end
  if reason=='obscured' then
    c.sight={[2]={at=10000,seen=true}}
    map.line_of_sight=function(_,_,x) return x~=6 end
  end
  if reason=='distant' then enemies[2].x=21 end
  if reason=='rejected' then accept=function(u) return u.id~=2 end end
  c:fight(me,20,accept,focus_id)
  assert(c.target_id==1,'invalid quest focus must fall back to generic selection: '..reason)
end
do
  local c,me=scenario(true,{{x=7,y=0,priority=100},{x=6,y=0},{x=2,y=0}})
  act.ready=function() return false end
  c.target_id,c.target_life,c.target_progress=1,100,10000
  c:fight(me,20,nil,2)
  assert(c.target_id==3,'an immediate blocker must still interrupt approach to a focused boss')
end

do
  local enemies={{x=8,y=0},{x=2,y=0}}
  local c,me=scenario(true,enemies)
  act.ready=function() return false end
  c.target_id,c.target_life,c.target_progress=1,100,10000
  local t=10000
  charon.now=function() return t end
  for i=1,3 do
    t=10000+(i-1)*400
    c:fight(me,20,nil,1)
    assert(c.target_id==2,'an unchanged immediate blocker must not alternate with quest focus')
  end
  t=11200; enemies[2].x=4.5
  c:fight(me,20,nil,1)
  assert(c.target_id==2,'retain a blocker through the release boundary after acquiring within 3.5')
  t=11600; enemies[2].x=4.51
  c:fight(me,20,nil,1)
  assert(c.target_id==1,'quest focus must resume once the blocker leaves personal pressure')
end

for _,reason in ipairs({'dead','ignored','obscured','rejected'}) do
  local enemies={{x=8,y=0},{x=2,y=0}}
  local c,me=scenario(true,enemies)
  act.ready=function() return false end
  c.target_id,c.target_life,c.target_progress=2,100,10000
  local accept
  if reason=='dead' then enemies[2].alive=false end
  if reason=='ignored' then c.ignored[2]=20000 end
  if reason=='obscured' then map.line_of_sight=function(_,_,x) return x~=2 end end
  if reason=='rejected' then accept=function(u) return u.id~=2 end end
  c:fight(me,20,accept,1)
  assert(c.target_id==1,'an invalid blocker must release quest focus: '..reason)
end

for _,rejected in ipairs({false,true}) do
  local c,me=scenario(true,{{x=8,y=0},{x=2,y=0}})
  act.ready=function() return false end
  local accept=rejected and function(u) return u.id~=2 end or nil
  c:fight(me,20,accept,1)
  assert(c.target_id==(rejected and 1 or 2),'initial focus acquisition must respect accepted immediate blockers')
end

for _,pressure in ipairs({false,true}) do
  local c,me=scenario(true,{{x=8,y=0},{x=2,y=0}})
  act.ready=function() return false end
  c.target_id,c.target_life,c.target_progress=1,100,9000
  c.misses=3
  local plan={x=-4,y=0,since=10000,from=2,pressure=pressure,path={{x=-4,y=0}}}
  c.plan=plan
  c:fight(me,20,nil,1)
  assert(c.target_id==2 and (c.plan==plan)==pressure,
    'target changes must preserve pressure retreat ownership and discard voluntary flanks')
  assert(c.misses==0 and c.target_progress==10000,
    'retained escape ownership must not retain the previous target damage history')
end
do
  local c,me,calls=scenario(true,{{x=6,y=0},{x=2,y=0},{x=-2,y=0},{x=0,y=2}})
  me.life=40
  map.safe_spot=function()
    return {found=true,x=0,y=-8,danger_here=3,danger_there=1,open_sectors=2,
      path={{x=0,y=-2},{x=0,y=-4},{x=0,y=-6},{x=0,y=-8}}}
  end
  local value=require 'lib.value'
  local dps=value.dps
  value.dps=function() return 8 end -- each would take a fifth of our remaining life per second
  c:fight(me,20,nil,1)
  value.dps=dps
  assert(c.target_id==2 and #calls.moves==1 and #calls.casts==0,
    'focused boss combat must clear immediate pressure and evade a dangerous close surround')
end

do
  local c,me,calls=scenario(true,{{x=6,y=0,priority=100},{x=3,y=0}})
  c.target_id,c.target_life,c.target_progress=1,100,10000
  c:fight(me,12,function(u) return u.id==2 end)
  assert(c.target_id==2 and #calls.casts==1,'travel filter must release a retained, skipped target')
end
do
  local c,me,calls=scenario(true,{{x=6,y=0}})
  c.target_id,c.target_life,c.target_progress=1,100,10000
  c.resting=true
  assert(c:fight(me,12,function() return false end)=='clear')
  assert(not c.target_id and not c.resting and #calls.moves==0 and #calls.casts==0,
    'skipping the last target must release mana waiting without acting')
end

do
  local c,me,calls=scenario(true,{{x=6,y=0}})
  c:fight(me,20)
  assert(calls.selected==1 and calls.casts[1]=='ranged', 'select then cast without an idle tick')
end

do
  local c,me,calls=scenario(false,{{x=2,y=0}})
  c:fight(me,20)
  assert(calls.casts[1]=='melee' and #calls.moves==0,'single melee target should be attacked aggressively')
end
do
  local c,me,calls=scenario(false,{{x=5,y=0},{x=-5,y=0},{x=0,y=5}})
  map.safe_spot=function()
    return {found=true,x=0,y=-3,danger_here=2,danger_there=1,open_sectors=2,
      path={{x=0,y=-1},{x=0,y=-2},{x=0,y=-3}}}
  end
  c:fight(me,20)
  assert(calls.moves[1].y<0,'melee should flank before three approaching enemies close the exits')
end
do
  local c,me,calls=scenario(true,{{x=2,y=0}})
  map.line_of_sight=function() return false end
  assert(not c:threat(me,20) and #c:hostiles(me,20)==0,'a nearby enemy behind a wall must not cause combat or evasion')
end
do
  local c,me,calls=scenario(true,{{x=6,y=0}})
  c.plan={x=2,y=2,since=10000,from=3,why='test',
    path={{x=0,y=1},{x=0,y=2},{x=1,y=2},{x=2,y=2}}}
  assert(c:follow_plan(me))
  assert(calls.moves[1].x==0 and calls.moves[1].y==2,'must preserve tactical route corners')
end
do
  local c,me,calls=scenario(true,{{x=6,y=0}})
  c.plan={x=3,y=1,since=10000,from=3,why='test',
    path={{x=0,y=1},{x=1,y=1},{x=2,y=1},{x=3,y=1}}}
  c:follow_plan(me)
  assert(calls.moves[1].x==0 and calls.moves[1].y==1,'do not skip an unreached nearby corner')
end
do -- The preview reports the exact straight prefix, with the original waypoints.
  local function leg(me,path,index,first,last)
    local point, endpoint, start = combat.tactical_leg(me,path,index)
    assert(start==first and endpoint==last)
    assert(point==(last and path[last] or nil),'the endpoint must be the source waypoint')
  end
  local line={{x=1,y=0},{x=2,y=0},{x=3,y=0},{x=4,y=0},{x=5,y=0}}
  leg({x=0,y=0},line,nil,1,4) -- exactly four subtiles
  leg({x=0.05,y=0.75},line,nil,1,3) -- the fractional anchor puts waypoint four outside the limit
  leg({x=1.2,y=1.2},line,2,2,5) -- a saved index takes its direction from the previous waypoint
  leg({x=0,y=0},{{x=8,y=0},{x=16,y=0}},nil,1,1) -- the first waypoint has no four-subtile cap
  leg({x=0.5,y=0.5},{{x=0,y=0},{x=0,y=0}},nil,2,2) -- a final current-cell waypoint is retained
  leg({x=0,y=0},nil,nil,1,nil)
  leg({x=0,y=0},{},nil,1,nil)
  leg({x=0,y=0},line,6,6,nil)
end
do -- A deferred dispatch saves only the skipped index, then sends the previewed endpoint.
  local c,me,calls=scenario(true,{})
  me.x,me.y=-0.4,0.5
  local path={{x=-2,y=0},{x=-1,y=0},{x=-1,y=0},{x=0,y=0},{x=1,y=0},{x=1,y=1}}
  local plan={x=1,y=1,path=path,index=2,since=10000,why='preview'}
  c.plan,c.last_action=plan,10000
  local point,endpoint,first=combat.tactical_leg(me,path,plan.index)
  assert(point==path[5] and endpoint==5 and first==4 and plan.index==2 and #calls.moves==0)
  local owns,sent=c:follow_plan(me)
  assert(owns and not sent and plan.index==first and not plan.issued and #calls.moves==0)
  charon.now=function() return 10200 end
  act.ready=function() return false end
  owns,sent=c:follow_plan(me)
  assert(owns and not sent and plan.index==first and not plan.issued and #calls.moves==0)
  act.ready=function() return true end
  owns,sent=c:follow_plan(me)
  assert(owns and sent and plan.index==endpoint and plan.issued and #calls.moves==1)
  assert(calls.moves[1].x==point.x and calls.moves[1].y==point.y)
end
local function exact_movement_fixture()
  local c,me,calls=scenario(true,{})
  local function plan()
    c.plan={x=2,y=0,path={{x=0,y=0},{x=1,y=0},{x=2,y=0}},index=1,since=charon.now(),why='checked leg'}
    return c.plan
  end
  local function receipt(x,y,walk)
    assert(x==2 and y==0 and type(walk)=='boolean')
    return {status='active_exact',x=x,y=y,walk=walk,game_id=1,player_id=me.id,area=me.area,
      same_context=true,matched_before=false}
  end
  return c,me,calls,plan,receipt
end

for _,case in ipairs{
  {'exact'}, {'refused'}, {'other_goal','status','other_goal'}, {'adjusted','status','adjusted_path'},
  {'same goal','status','ambiguous'}, {'retained target','status','retained_target'},
  {'inactive','status','inactive'}, {'missing receipt'}, {'repeat flag','matched_before',true},
  {'unknown prior','matched_before'}, {'wrong x','x',1}, {'wrong y','y',1}, {'wrong walk','walk',true},
  {'wrong player','player_id',2}, {'wrong game','game_id',2}, {'wrong area','area',3},
  {'changed context','same_context',false},
} do
  local name,field,replacement=unpack(case)
  local c,me,calls,plan,receipt=exact_movement_fixture()
  local local_plan,sends=plan(),0
  local progress={x=me.x,y=me.y,at=9900,requested=9950}
  c.escape_progress=progress
  act.move_observed=function(x,y,walk)
    sends=sends+1
    if name=='refused' then return false end
    if name=='missing receipt' then return true end
    local row=receipt(x,y,walk)
    if field then row[field]=replacement end
    return true,row
  end
  local owns,issued=c:follow_plan(me,true)
  assert(sends==1 and #calls.moves==0,name)
  if name=='refused' then
    assert(not owns and not issued and not c.plan and not c.escape_progress)
    assert(c.escape_retry_until>10000 and c.last_action==0)
  else
    assert(owns and issued==(name=='exact'),name)
    assert(c.last_action==10000 and c.escape_progress==progress and progress.requested==10000)
    assert(progress.x==me.x and progress.y==me.y and progress.at==9900,'admission does not prove progress')
    if name=='exact' then
      assert(c.plan==local_plan and local_plan.issued and local_plan.index==3)
    else
      assert(not c.plan and not local_plan.issued and local_plan.index==1,name)
    end
  end
end

do -- Repeated admissions share the original watchdog and the existing dispatch pacing.
  local c,me,_,plan,receipt=exact_movement_fixture()
  local t,sends=10000,0
  charon.now=function() return t end
  act.move_observed=function(x,y,walk)
    sends=sends+1
    local row=receipt(x,y,walk)
    row.status='ambiguous'
    return true,row
  end
  local old=plan()
  old.issued,old.index=true,2
  local owns,issued=c:follow_plan(me,true)
  local progress=c.escape_progress
  assert(owns and not issued and not c.plan and old.issued and old.index==2 and progress.at==t)
  for _,at in ipairs{10000,10200,10400} do
    t=at
    plan()
    owns,issued=c:follow_plan(me,true)
    assert(owns and not issued and c.escape_progress==progress and progress.at==10000)
    assert(progress.requested==t)
  end
  assert(sends==3,'a replacement plan must not resend in the admission tick')
  t=10600
  plan()
  owns,issued=c:follow_plan(me,true)
  assert(not owns and not issued and not c.plan and not c.escape_progress and sends==3)
  assert(c.escape_retry_until>t and c.last_action==10400,'admission does not extend the no-progress deadline')
end

do -- A missing API yields, and a ground-fire leg keeps the existing dispatch.
  local c,me,calls,plan=exact_movement_fixture()
  local offered=plan()
  local owns,issued=c:follow_plan(me,true)
  assert(not owns and not issued and c.plan==offered and #calls.moves==0 and not c.escape_progress)
  offered.ground=true
  act.move_observed=function() error('ground escape used the optional observed dispatch') end
  owns,issued=c:follow_plan(me,true)
  assert(owns and issued and #calls.moves==1 and offered.issued)
end

local function retained_leg_fixture(native_offset)
  local c,me,calls,plan,receipt=exact_movement_fixture()
  local offered=plan()
  offered.from=1
  local scene={now=10000,frame=100,game_id=1,sends=0,reads=0,native_offset=native_offset or 0,
    motion={frame=100+(native_offset or 0),game_id=1,player_id=me.id,area=me.area,map_revision=9,mode=3,active=true,
      end_x=2,end_y=0,goal_x=2,goal_y=0,target_x=2,target_y=0,
      target_token_present=false,pending_action=0,queued_action=0}}
  charon.now=function() return scene.now end
  charon.frame=function() return scene.frame end
  charon.game_id=function() return scene.game_id end
  if native_offset then charon.client_frame=function() return scene.frame+scene.native_offset end end
  game.motion=function()
    scene.reads=scene.reads+1
    return scene.motion
  end
  act.move_observed=function(x,y,walk)
    scene.sends=scene.sends+1
    scene.x,scene.y,scene.walk=x,y,walk
    if scene.sends>1 then return false end
    local row=receipt(x,y,walk)
    row.frame,row.motion,row.map_revision=scene.frame+scene.native_offset,scene.motion,scene.motion.map_revision
    return true,row
  end
  local owns,sent=c:follow_plan(me,true)
  assert(owns and sent and scene.sends==1 and scene.reads==0)
  assert(offered.exact_leg and c.escape_progress.exact_leg==offered.exact_leg)
  me.mode=3
  return c,me,scene,offered,calls
end

local function advance_leg(me,scene,ms,x)
  scene.now=10000+ms
  scene.frame=100+ms/40
  scene.motion.frame=scene.frame+(scene.native_offset or 0)
  me.x=x
end

for _,case in ipairs{'cleared plan','replacement plan','same plan','before action is due','at stall deadline'} do
  local c,me,scene,original,calls=retained_leg_fixture()
  local pending=c.escape_progress
  local plan=case=='replacement plan' and {x=4,y=0,path={{x=4,y=0}},since=10120,why='next decision'}
    or case=='same plan' and original or nil
  c.plan=plan
  local blocked_by_pacing=case=='before action is due'
  local elapsed=blocked_by_pacing and 40 or case=='at stall deadline' and 600 or 160
  advance_leg(me,scene,elapsed,2.5)
  me.y,me.mode,scene.motion.mode,scene.motion.active=0.5,1,1,false
  scene.motion.end_x,scene.motion.end_y=nil,nil
  if case=='at stall deadline' then pending.x,pending.y=me.x,me.y end
  local decisions=0
  c.neural.dodge=function() decisions=decisions+1; return false end
  act.interact=function() error('a completed leg must not trigger a blocker interaction') end
  c.escape_retry_until=9900
  assert(not c:dodge(me) and not c.escape_progress and not pending.exact_leg and c.plan==plan,case)
  assert(decisions==(blocked_by_pacing and 0 or 1) and scene.sends==1 and #calls.moves==0)
  assert(c.last_action==10000 and c.escape_retry_until==9900)
  if plan then assert(not plan.exact_leg and plan.since==(plan==original and 10000 or 10120)) end
  advance_leg(me,scene,760,2.5)
  assert(not c:dodge(me) and not c.escape_progress and c.plan==plan)
  assert(decisions==(blocked_by_pacing and 1 or 2) and c.escape_retry_until==9900)
end

for _,case in ipairs{'short stop','stale pose','stale frame','issue frame','other game','other player','other area',
  'other active goal'} do
  local c,me,scene=retained_leg_fixture()
  local pending=c.escape_progress
  c.plan=nil
  advance_leg(me,scene,160,case=='short stop' and 2.25 or 2.5)
  me.y,me.mode,scene.motion.mode,scene.motion.active=0.5,1,1,false
  pending.x,pending.y,pending.at=me.x,me.y,10080 -- the last measured physical progress
  if case=='stale pose' then
    game.me=function() return {id=me.id,area=me.area,x=2.25,y=0.5,alive=true} end
  elseif case=='stale frame' then scene.motion.frame=100
  elseif case=='issue frame' then scene.frame,scene.motion.frame=100,100
  elseif case=='other game' then scene.game_id,scene.motion.game_id=2,2
  elseif case=='other player' then me.id,scene.motion.player_id=2,2
  elseif case=='other area' then me.area,scene.motion.area=3,3
  elseif case=='other active goal' then scene.motion.active,scene.motion.mode,scene.motion.goal_x=true,3,3 end
  c.neural.dodge=function() return false end
  assert(not c:dodge(me) and c.escape_progress==pending and pending.at==10080,case)
  assert((pending.exact_leg~=nil)==(case~='other player' and case~='other area' and case~='other active goal'),case)
end

local function ordinary_arrival_fixture(owned_cell,recovery_clock)
  local c,me,calls,plan=exact_movement_fixture()
  c.build.settle_retreat_cell=owned_cell
  c.build.recovery_clock=recovery_clock
  local scene={now=10000,frame=100,game_id=1,reads=0,sends=0,native_offset=917}
  charon.now=function() return scene.now end
  charon.frame=function() return scene.frame end
  charon.game_id=function() return scene.game_id end
  charon.client_frame=function() return scene.frame+scene.native_offset end
  act.move=function(x,y)
    scene.sends=scene.sends+1;scene.x,scene.y=x,y;return scene.accepted~=false
  end
  game.motion=function() scene.reads=scene.reads+1;return scene.motion end
  plan()
  assert(c:follow_plan(me) and scene.sends==1 and scene.reads==0)
  assert(c.escape_progress.arrival and not c.escape_progress.exact_leg,
    'an ordinary accepted endpoint is separate from path authority')
  if not owned_cell then c.plan=nil end
  c.neural.dodge=function() return false end
  function scene:arrive()
    self.now,self.frame=10160,104;me.x,me.y,me.mode=2.5,0.5,1
    self.motion={frame=self.frame+self.native_offset,game_id=1,player_id=me.id,area=me.area,mode=1,
      active=false,pending_action=0,queued_action=0,target_token_present=false}
  end
  return c,me,scene,plan
end

-- A trip interrupted by 15 frames of GetHit had spent just two frames
-- trying to move. Only confirmed, consecutive unavailable intervals count.
for _,case in ipairs{'interrupted','off','gap','other game','other player','other area','other action',
    'other mode','ready','unseen','overdue','duplicate','expired'} do
  local c,me,scene=ordinary_arrival_fixture(nil,case~='off')
  local p=c.escape_progress
  local ready=case=='ready'
  act.ready=function() return ready end
  local first=case=='overdue' and 16 or 2
  me.mode=case=='other mode' and 10 or 4
  if case=='unseen' then charon.client_frame=function() return nil end end
  if case=='other game' then scene.game_id=2 end
  if case=='other player' then me.id=2 end
  if case=='other area' then me.area=3 end
  if case=='other action' then c.last_action=10040 end
  local stop=case=='expired' and 27 or 16
  for f=first,stop do
    scene.now,scene.frame=10000+40*f,100+f
    if case~='gap' or f==first or f==stop then
      c:dodge(me)
      if case=='duplicate' then c:dodge(me) end
    end
  end
  me.mode,me.id,me.area,scene.game_id,ready=1,1,2,1,true
  scene.now,scene.frame=scene.now+40,scene.frame+1
  c:dodge(me)
  assert(scene.sends==1 and p.requested==10000 and c.last_action==(case=='other action' and 10040 or 10000),case)
  if case=='interrupted' or case=='duplicate' then
    assert(c.escape_progress==p and not c.escape_retry_until and not c.pinned,
      'a forced GetHit interval must not consume the movement budget: '..case)
    -- Keep the original inactivity expiry, even during a long interruption.
    -- A real stall after a short hold is covered below.
  elseif case=='expired' then
    assert(not c.escape_progress and not c.pinned and not c.escape_retry_until,case)
  else
    assert(not c.escape_progress and c.pinned and c.escape_retry_until,case)
  end
end
do
  local c,me,scene=ordinary_arrival_fixture(nil,true)
  me.mode=4
  act.ready=function() return me.mode~=4 end
  for f=2,6 do
    scene.now,scene.frame=10000+40*f,100+f
    c:dodge(me)
  end
  me.mode,scene.now,scene.frame=1,10720,118
  c:dodge(me)
  assert(c.escape_progress and not c.pinned)
  scene.now,scene.frame=10760,119
  c:dodge(me)
  assert(c.pinned and c.escape_retry_until==11160 and scene.sends==1,'only actual GetHit time may be excluded')
end

for _,case in ipairs{'owned cell','superseded','not stopped','adjacent cell','queued'} do
  local c,me,scene=ordinary_arrival_fixture(true)
  local progress=c.escape_progress
  scene:arrive()
  me.y=0.4375
  me.mode,scene.motion.mode=4,4
  act.ready=function() return me.mode~=4 end
  c:dodge(me)
  assert(c.escape_progress==progress and progress.arrival,'GetHit keeps the owned arrival witness')
  scene.now,scene.frame=10600,115
  scene.motion.frame=scene.frame+scene.native_offset
  me.mode,scene.motion.mode=1,1
  if case=='superseded' then c.plan={x=2,y=0}
  elseif case=='not stopped' then scene.motion.active=true
  elseif case=='adjacent cell' then me.y=-0.0625
  elseif case=='queued' then scene.motion.queued_action=3 end
  progress.x,progress.y=me.x,me.y
  c:dodge(me)
  assert((c.escape_retry_until==nil)==(case=='owned cell'),case)
  assert(not c.escape_progress,case)
end

for _,case in ipairs{'legacy offset','legacy receipt bound','legacy stale receipt','known nil','aligned binding'} do
  local c,me,scene=ordinary_arrival_fixture()
  local progress=c.escape_progress
  if case=='legacy offset' or case=='legacy receipt bound' or case=='legacy stale receipt' then
    charon.client_frame=nil
    if case~='legacy offset' then progress.arrival.native_frame=1017 end
  elseif case=='known nil' then charon.client_frame=function() return nil end
  elseif case=='aligned binding' then scene.native_offset=0 end
  scene:arrive()
  if case=='legacy stale receipt' then scene.motion.frame=1017 end
  c:dodge(me)
  local complete=case~='known nil' and case~='legacy stale receipt'
  assert((c.escape_progress==nil)==complete,'arrival keeps legacy fresh-read proof and known-native fail-closed behavior: '..case)
end

for _,case in ipairs{'arrived','deadline','active coordinate','short','mode','motion mode','game','player','area',
  'name','endpoint','queued','unknown activity','newer action','interrupted','superseded','blocked','preempted'} do
  local c,me,scene,plan=ordinary_arrival_fixture()
  local pending=c.escape_progress
  scene:arrive()
  if case=='deadline' then
    scene.now,scene.frame=10600,115;scene.motion.frame=scene.frame+scene.native_offset
    pending.x,pending.y=me.x,me.y
  elseif case=='active coordinate' then
    me.mode,scene.motion.mode,scene.motion.active=3,3,true
    scene.motion.target_x,scene.motion.goal_x,scene.motion.end_x=2,2,2
    scene.motion.target_y,scene.motion.goal_y,scene.motion.end_y=0,0,0
  elseif case=='short' then me.x=2.25
  elseif case=='mode' then me.mode,scene.motion.mode=4,4
  elseif case=='motion mode' then scene.motion.mode=4
  elseif case=='game' then scene.game_id,scene.motion.game_id=2,2
  elseif case=='player' then me.id,scene.motion.player_id=2,2
  elseif case=='area' then me.area,scene.motion.area=3,3
  elseif case=='name' then me.name='Other'
  elseif case=='endpoint' then
    me.mode,scene.motion.mode,scene.motion.active=3,3,true
    scene.motion.target_x,scene.motion.goal_x,scene.motion.end_x=3,3,3
  elseif case=='queued' then scene.motion.queued_action=3
  elseif case=='unknown activity' then scene.motion.active=nil
  elseif case=='newer action' then c.last_action=10040
  elseif case=='interrupted' then
    me.x,me.mode=0.25,10;c:dodge(me);me.x,me.mode=2.5,1
  elseif case=='superseded' then
    me.x,me.y=0.25,0;local p=plan();p.x,p.path=5,{{x=5,y=0}}
    assert(c:follow_plan(me) and scene.sends==2);c.plan=nil;scene:arrive()
  elseif case=='blocked' then scene.now,scene.frame,me.x,me.y=10600,115,0,0
  elseif case=='preempted' then c:disengage() end
  c:dodge(me)
  local completed=case=='arrived' or case=='deadline' or case=='active coordinate'
  assert((c.escape_progress==nil)==(completed or case=='blocked' or case=='preempted'),case)
  if completed then
    assert(scene.reads==1 and scene.sends==1 and not c.escape_retry_until and not c.pinned,case)
    scene.now,scene.frame=10800,120;c:dodge(me)
    assert(not c.escape_retry_until and scene.reads==1,'settled arrival cannot later false-stall')
  elseif case=='blocked' then assert(c.escape_retry_until>scene.now and scene.reads==0)
  end
end

for _,case in ipairs{'other goal','queued','pending','raw target','resolved target','unknown'} do
  local c,me,scene=ordinary_arrival_fixture()
  scene:arrive()
  local progress=c.escape_progress
  if case=='other goal' then
    scene.motion.active,scene.motion.mode,me.mode=true,3,3
    scene.motion.target_x,scene.motion.target_y=3,0
  elseif case=='queued' then scene.motion.queued_action=3
  elseif case=='pending' then scene.motion.pending_action=1
  elseif case=='raw target' then scene.motion.target_token_present=true
  elseif case=='resolved target' then scene.motion.path_target={type_id=1,id=7}
  elseif case=='unknown' then scene.motion.active=nil end
  c:dodge(me)
  assert(c.escape_progress==progress and (progress.arrival~=nil)==(case=='unknown'),case)
  scene.now,scene.frame,me.mode=10200,105,1
  scene.motion={frame=1022,game_id=1,player_id=me.id,area=me.area,mode=1,active=false,
    pending_action=0,queued_action=0,target_token_present=false}
  c:dodge(me)
  assert((c.escape_progress==nil)==(case=='unknown'),
    'inactive at the old center cannot resurrect revoked arrival proof: '..case)
end

for _,case in ipairs{'recovers','off center','player','name','area','new action','live pose','live owner',
  'motion owner','new goal'} do
  local c,me,scene=ordinary_arrival_fixture()
  scene:arrive();me.mode,scene.motion.mode=4,4
  act.ready=function() return me.mode~=4 end
  local progress=c.escape_progress
  c:dodge(me)
  assert(c.escape_progress==progress and progress.arrival,'centered GetHit cannot settle or discard arrival')
  for i=1,15 do
    scene.now,scene.frame=10160+i*40,104+i
    scene.motion.frame=scene.frame+scene.native_offset
    c:dodge(me)
    assert(c.escape_progress==progress and progress.arrival,'continued centered GetHit keeps only the witness')
  end
  if case=='off center' then me.x=2.25
  elseif case=='player' then me.id=2
  elseif case=='name' then me.name='Other'
  elseif case=='area' then me.area=3
  elseif case=='new action' then c.last_action=scene.now
  elseif case=='live pose' then
    game.me=function() return {id=me.id,name=me.name,area=me.area,x=2.25,y=me.y,mode=4,alive=true} end
  elseif case=='live owner' then
    game.me=function() return {id=2,name=me.name,area=me.area,x=me.x,y=me.y,mode=4,alive=true} end
  elseif case=='motion owner' then scene.motion.player_id=2
  elseif case=='new goal' then scene.motion.active,scene.motion.goal_x=true,3 end
  c:dodge(me)
  if case~='recovers' then assert(not progress.arrival,'GetHit cannot hide changed pose/owner/order: '..case) end
  me.id,me.name,me.area,me.x,me.y,me.mode=1,'Fixture',2,2.5,0.5,1
  game.me=function() return me end
  scene.now,scene.frame=10800,120
  scene.motion={frame=1037,game_id=1,player_id=me.id,area=me.area,mode=1,active=false,
    pending_action=0,queued_action=0,target_token_present=false}
  c:dodge(me)
  if case=='recovers' then
    assert(not c.escape_progress and not c.escape_retry_until and not c.pinned,
      'fresh neutral arrival after held GetHit settles before the overdue watchdog')
  else
    assert(c.escape_progress==progress or c.escape_retry_until,
      'changed GetHit context must not later receive arrival credit: '..case)
  end
end

do -- Exact-path arrival also separates the native and script clocks.
  local c,me,scene=retained_leg_fixture(917)
  c.plan=nil;advance_leg(me,scene,160,2.5)
  me.y,me.mode,scene.motion.mode,scene.motion.active=0.5,1,1,false
  scene.motion.frame=1021
  c.neural.dodge=function() return false end
  assert(not c:dodge(me) and not c.escape_progress,'offset native receipt/frame permits observed exact arrival')
end

for _,case in ipairs{'current','later sample','stale motion','unavailable clock'} do
  local c,me,scene=retained_leg_fixture(917)
  advance_leg(me,scene,case=='later sample' and 240 or 160,0.25)
  if case=='stale motion' then scene.motion.frame=scene.motion.frame-1
  elseif case=='unavailable clock' then charon.client_frame=function() return nil end end
  local valid=case=='current' or case=='later sample'
  assert(c:holds_checked_leg(me)==valid,'checked leg uses current native clock with a separate later script sample: '..case)
end

do -- The real fractional request is sent unchanged, but its receipt names the native cell.
  local c,me,calls=scenario(true,{})
  local frame=566
  charon.frame=function() return frame end
  charon.client_frame=function() return frame+917 end
  local x,y=4737.0646984148,5221.6652840828
  me.x,me.y=4736.5,5221.5
  c.plan={x=x,y=y,path={{x=x,y=y}},since=10000,why='106287 g2 f566'}
  act.move=function(px,py) assert(px==x and py==y,'submitted fractional request remains unchanged');return true end
  assert(c:follow_plan(me) and c.escape_progress.arrival.x==4737 and c.escape_progress.arrival.y==5221)
  c.plan=nil;frame=569;me.x,me.y=4737.5,5221.5
  game.motion=function() return {frame=1486,game_id=1,player_id=me.id,area=me.area,mode=1,active=false,
    pending_action=0,queued_action=0,target_token_present=false} end
  c.neural.dodge=function() return false end
  assert(not c:dodge(me) and not c.escape_progress,'canonical center settles a fractional accepted request')
end

for _,case in ipairs{
  {'zero',0,true}, {'upper bound',65535,true}, {'fraction',12.75,true},
  {'negative',-0.1,false}, {'above bound',65535.1,false}, {'infinity',math.huge,false},
  {'nan',0/0,false}, {'starting center',12.75,false}, {'not explicit true',12.75,false},
} do
  local name,x,expected=unpack(case)
  local c,me=scenario(true,{})
  me.x,me.y=name=='starting center' and 12.5 or 10.5,0.5
  c.plan={x=x,y=0,path={{x=x,y=0}},since=10000,why=name}
  local sends=0
  act.move=function() sends=sends+1;if name~='not explicit true' then return true end end
  assert(c:follow_plan(me) and sends==1)
  assert((c.escape_progress.arrival~=nil)==expected,'only eligible canonical coordinate records arrival: '..name)
end

do -- The genuine no-progress watchdog still retires a blocked checked leg and gates retry.
  local c,me,scene=retained_leg_fixture()
  c.plan=nil
  local decisions=0
  c.neural.dodge=function() decisions=decisions+1; return false end
  advance_leg(me,scene,600,0.25)
  scene.motion.active=false
  assert(not c:dodge(me) and not c.escape_progress and c.escape_retry_until==11000)
  advance_leg(me,scene,640,0.25)
  assert(not c:dodge(me) and decisions==0 and scene.sends==1)
  advance_leg(me,scene,1000,0.25)
  assert(not c:dodge(me) and decisions==1 and c.last_action==10000)
end

for _,kind in ipairs{'legacy','unconfirmed','exact'} do
  local c,me,scene,old,calls=retained_leg_fixture()
  local pending,prior=c.escape_progress,old.exact_leg
  advance_leg(me,scene,160,0.25)
  local next_plan={x=5,y=0,path={{x=5,y=0}},since=scene.now,why='new dispatch'}
  c.plan=next_plan
  act.move_observed=function(x,y,walk)
    assert(x==5 and y==0 and not walk)
    scene.sends=scene.sends+1
    scene.motion.end_x,scene.motion.target_x,scene.motion.goal_x=x,x,x
    return true,{status=kind=='exact' and 'active_exact' or 'ambiguous',same_context=true,matched_before=false,
      game_id=scene.game_id,frame=scene.frame,map_revision=9,area=me.area,player_id=me.id,
      x=x,y=y,walk=walk,motion=scene.motion}
  end
  local owned,issued=c:follow_plan(me,kind~='legacy')
  assert(owned and issued==(kind~='unconfirmed') and scene.sends+#calls.moves==2)
  assert(c.escape_progress==pending and pending.at==10000 and pending.requested==10160)
  assert(pending.exact_leg==next_plan.exact_leg and pending.exact_leg~=prior)
  assert((pending.exact_leg~=nil)==(kind=='exact'))
  if pending.exact_leg then assert(pending.exact_leg.x==5 and pending.exact_leg.frame==104) end
end

do -- The checked decision can rebuild the same leg's point array each tick.
  local c,me,scene,plan=retained_leg_fixture()
  local progress=c.escape_progress
  advance_leg(me,scene,120,0.125)
  assert(c:follow_plan(me,true) and scene.reads==0 and scene.sends==1)
  advance_leg(me,scene,160,0.25)
  plan.path,plan.index={{x=1,y=0},{x=2,y=0}},nil
  local owns,sent=c:follow_plan(me,true)
  assert(owns and not sent and c.plan==plan and plan.index==2 and scene.reads==1 and scene.sends==1)
  advance_leg(me,scene,200,0.5)
  owns,sent=c:follow_plan(me,true)
  assert(owns and not sent and scene.reads==2 and scene.sends==1)
  assert(c.last_action==10000 and plan.since==10000 and c.escape_progress==progress
    and progress.at==10000 and progress.requested==10000 and progress.x==0)
  advance_leg(me,scene,600,0.5)
  owns,sent=c:follow_plan(me,true)
  assert(not owns and not sent and not c.plan and not c.escape_progress and scene.sends==1 and scene.reads==2)
  assert(c.escape_retry_until>scene.now and c.last_action==10000,'retention never extends the stall deadline')
end

for _,case in ipairs{
  {'inactive','active',false}, {'mode','mode',2}, {'stale frame','frame',103},
  {'game','game_id',2}, {'player','player_id',2}, {'area','area',3},
  {'changed revision','map_revision',10}, {'missing revision','map_revision'},
  {'other target x','target_x',1}, {'other target y','target_y',1},
  {'other saved goal','goal_y',1}, {'shortened end','end_x',1}, {'unknown end','end_y'},
  {'raw target','target_token_present',true}, {'unknown target','target_token_present'},
  {'resolved target','path_target',{type_id=1,id=7}}, {'pending action','pending_action',1},
  {'unknown pending','pending_action'}, {'queued movement','queued_action',3}, {'queued interaction','queued_action',0x13},
} do
  local name,field,replacement=unpack(case)
  local c,me,scene=retained_leg_fixture()
  advance_leg(me,scene,160,0.25)
  scene.motion[field]=replacement
  if field=='mode' then me.mode=replacement end
  local owns,sent=c:follow_plan(me,true)
  assert(not owns and not sent and not c.plan and scene.sends==2 and scene.x==2
    and c.escape_retry_until>scene.now,name)
end

for _,case in ipairs{'no position progress','contrary progress','other leg','new plan','other controller',
  'cast since issue','different walk request','legacy caller','missing motion API'} do
  local c,me,scene,plan,calls=retained_leg_fixture()
  advance_leg(me,scene,160,0.25)
  if case=='no position progress' or case=='contrary progress' then
    -- Even a prior retained observation does not prove new movement.
    assert(c:follow_plan(me,true) and scene.sends==1)
    advance_leg(me,scene,200,case=='no position progress' and 0.25 or -0.25)
  elseif case=='other leg' then
    plan.path,plan.index={{x=2,y=1}},1
  elseif case=='new plan' then
    c.plan={path=plan.path,index=plan.index,since=plan.since,x=plan.x,y=plan.y,issued=true,why=plan.why}
  elseif case=='other controller' then
    c.last_action=10040
    advance_leg(me,scene,200,0.25)
  elseif case=='cast since issue' then
    me.mode=10
    act.ready=function() return false end
    assert(c:follow_plan(me,true) and scene.sends==1)
    me.mode=3
    act.ready=function() return true end
  elseif case=='different walk request' then
    me.stamina=0
  elseif case=='missing motion API' then
    game.motion=nil
  end
  local owns,sent=c:follow_plan(me,case~='legacy caller')
  if case=='legacy caller' then
    assert(owns and sent and #calls.moves==1 and scene.sends==1 and scene.reads==0)
  else
    assert(not owns and not sent and not c.plan and scene.sends==2,case)
    if case=='other leg' then assert(scene.y==1) end
    if case=='different walk request' then assert(scene.walk) end
  end
end

for _,case in ipairs{'arrival','new ground hazard','emergency release'} do
  local c,me,scene=retained_leg_fixture()
  advance_leg(me,scene,160,case=='arrival' and 2.5 or 0.25)
  if case=='new ground hazard' then
    c.ground_hazards={{x=2,y=0}}
    map.hazard_clear=function(_,_,x) return x<2 end
  elseif case=='emergency release' then
    c:disengage()
  end
  local owns,sent=c:follow_plan(me,true)
  assert(not owns and not sent and not c.plan and scene.sends==1 and scene.reads==0,case)
end

do -- Opportunistic pickups can accompany a checked leg, while other sends yield.
  local c,me,scene,plan,calls=retained_leg_fixture()
  local progress,remaining,index=c.escape_progress,plan.exact_leg.remaining,plan.index
  local picker=require('lib.loot').new()
  local item={id=94001,code='gld',location='ground',x=6,y=0}
  local pickups,walk_checks=0,0
  picker.can_walk=function(player)
    walk_checks=walk_checks+1
    return not c:holds_checked_leg(player)
  end
  game.units=function(kind) return kind=='item' and {item} or {} end
  act.pickup=function(target,on_cursor,nearby_only)
    assert(target==item and on_cursor==false and nearby_only==true)
    pickups=pickups+1
    return true
  end
  local function safe(target) return c:loot_safe(me,target) end
  c.build.buffs={'Frozen Armor'}
  me.right_skill=40
  game.skills=function() return {{name='Frozen Armor',id=40,level=1,mana=5,usable=true}} end
  game.skill_info=function() return {state=102} end
  advance_leg(me,scene,160,0.25)
  assert(not c:buff(me) and #calls.casts==0 and calls.selected==0 and scene.reads==1)
  me.right_skill=0
  assert(not c:buff(me) and #calls.casts==0 and calls.selected==0 and scene.reads==2)
  assert(not picker:approach(me,safe) and #calls.moves==0 and not picker.approach_since)
  assert(walk_checks==1 and scene.reads==3 and scene.sends==1)
  assert(plan.index==index and plan.exact_leg.remaining==remaining and plan.since==10000
    and c.last_action==10000 and c.escape_progress==progress and progress.at==10000 and progress.requested==10000)

  item.x=2
  assert(picker:approach(me,safe) and pickups==1 and #calls.moves==0)
  assert(walk_checks==1 and scene.reads==3,'in-range pickup bypasses movement admission')

  item={id=94002,code='gld',location='ground',x=6,y=0}
  scene.motion.active=false
  assert(picker:approach(me,safe) and #calls.moves==1,'loot immediately recovers after loss of proof')
  advance_leg(me,scene,200,0.25)
  me.right_skill=40
  assert(c:buff(me) and #calls.casts==1 and #calls.moves==1,'routine buff recovers without a new wait')
  c:disengage()
  local reads=scene.reads
  item.id=94003
  assert(picker:approach(me,safe) and #calls.moves==2 and scene.reads==reads,
    'ordinary loot frames need no native motion snapshot')
end

for _,case in ipairs{'pending','stationary','stall','expired','arrived','new hazard','invalidated','preempted','retry'} do
  local c,me,scene,plan=retained_leg_fixture()
  advance_leg(me,scene,160,0.25)
  if case=='pending' then
    plan.issued,plan.exact_leg=nil,nil
  elseif case=='stationary' then me.x=0
  elseif case=='stall' then advance_leg(me,scene,600,0.25)
  elseif case=='expired' then advance_leg(me,scene,640,1)
  elseif case=='arrived' then me.x=2
  elseif case=='new hazard' then
    c.ground_hazards={{x=2,y=0}}
    map.hazard_clear=function(_,_,x) return x<2 end
  elseif case=='invalidated' then scene.motion.map_revision=10
  elseif case=='preempted' then c:disengage()
  elseif case=='retry' then c.escape_retry_until=scene.now+400 end
  assert(not c:holds_checked_leg(me) and scene.sends==1 and c.last_action==10000,case)
end

do
  local c,me,calls=scenario(false,{{x=10,y=0,priority=100},{x=2,y=0}})
  c.target_id,c.target_life,c.target_progress=1,100,10000
  c:fight(me,20)
  assert(c.target_id==2 and calls.casts[1]=='melee','fight the enemy blocking approach to a distant priority target')
end
do
  local c,me,calls=scenario(true,{{x=6,y=0}})
  c.resting=true
  c:fight(me,20)
  assert(not c.resting and #calls.casts==1,'resume as soon as an effective spell is affordable')
end
do
  local c,me,calls=scenario(true,{{x=6,y=0}})
  c.ignored[1]=20000
  assert(not c:threat(me,20) and #c:hostiles(me,20)==1,'ignored enemies remain physical threats')
end

do
  local c,me,calls=scenario(true,{{x=6,y=0}})
  me.x,me.y=0.5,0.5
  c.plan={x=-1,y=0,since=10000,path={{x=-1,y=0}},from=1,why='emergency gap'}
  c:follow_plan(me)
  assert(#calls.moves==1 and calls.moves[1].x==-1,'an adjacent cell must not be considered reached from a fractional start')
  me.x,me.y=-0.5,0.5 -- center of destination cell (-1, 0)
  map.safe_spot=function() return {danger_here=0} end
  charon.now=function() return 10200 end
  assert(not c:follow_plan(me) and not c.plan and #calls.moves==1,'cell centers must count as arrival without a duplicate movement request')
  me.x,me.y=0.5,1.5
  c.plan={x=0,y=3,since=10200,path={{x=0,y=1},{x=0,y=2},{x=0,y=3}},from=1,why='test'}
  c:follow_plan(me)
  assert(calls.moves[#calls.moves].y==3,'fractional arrival at an intermediate waypoint must advance the route')
end

do
  local enemies={{x=8,y=0,ranged=true}}
  local c,me,calls=scenario(true,enemies)
  local t=10000
  charon.now=function() return t end
  local missiles={{id=40,class_id=1,owner_type=1,owner=1,x=6,y=0},
    {id=41,class_id=1,owner_type=0,owner=1,x=6,y=0},
    {id=42,class_id=1,x=6,y=0}}
  charon.frame=function() return math.floor(t/40) end
  game.units=function(kind) return kind=='missile' and missiles or enemies end
  c:observe_missiles(me)
  assert(#c.missile_lanes==0,'one observation cannot establish incoming flight')
  t=10040; missiles[1].x=5
  c:observe_missiles(me)
  assert(#c.missile_lanes==1 and c.missile_lanes[1].to_x<0,'project only observed hostile flight, never own or unowned missiles')
  t=10041; c:observe_missiles(me)
  assert(#c.missile_lanes==1,'a second call within the same game frame must preserve measured flight')
  local queries=0
  map.safe_spot=function(o)
    queries=queries+1
    assert(o.missiles and o.radius==60 and o.occupied==1 and o.risk,'NN sidesteps use native searches rated by risk')
    return {found=true,x=0,y=2,path={{x=0,y=1},{x=0,y=2}},danger_here=2,danger_there=0,
      missile_here=2,missile_there=0}
  end
  assert(c:dodge(me) and #calls.moves==1 and #calls.casts==0,'incoming lane must yield to a sidestep')
  t=10080; missiles[1].x=4
  assert(c:dodge(me) and queries==1 and #calls.moves==1,'active dodge must retain ownership between requests')
  c:fight(me,12)
  assert(c.plan and c.plan.missile and #calls.casts==0,'acquiring a target must not cancel an active missile dodge')
  c:fight(me,12,nil,1)
  assert(c.plan and c.plan.missile and #calls.casts==0,'quest focus must preserve an active missile dodge')
  t=10200; me.y=2; missiles[1].x=1
  map.safe_spot=function() return {missile_here=0} end
  assert(not c:dodge(me) and not c.plan,'once clear of the lane, resume normal work')
  t=10440; missiles[1].x=0
  c:observe_missiles(me)
  assert(#c.missile_lanes==0,'stale samples cannot invent a velocity')
  t=10480; c:observe_missiles(me)
  assert(#c.missile_lanes==0,'stationary effects do not cause sidesteps')
  t=10520; missiles[1].x=-1; map.line_of_sight=function() return false end
  c:observe_missiles(me)
  assert(#c.missile_lanes==0,'missiles behind walls are not immediate threats')
  t=10560; missiles[1].x=-2; me.area=3; map.line_of_sight=function() return true end
  c:observe_missiles(me)
  assert(#c.missile_lanes==0,'area transitions reset missile tracking')
end
do
  local c,me,calls=scenario(true,{{x=18,y=0}})
  c.target_id=1
  c.observe_missiles=function(self) self.missile_lanes={{x=4,y=0,to_x=-4,to_y=0}} end
  map.safe_spot=function(options)
    assert(not options.target,'global missile avoidance must not leash toward a retained combat target')
    return {found=true,x=0,y=2,path={{x=0,y=1},{x=0,y=2}},danger_here=2,danger_there=0,
      missile_here=2,missile_there=0}
  end
  assert(c:dodge(me) and #calls.moves==1,'unfocused global avoidance must still execute a safe sidestep')
end

do
  local enemies={{x=8,y=0,ranged=true}}
  local c,me,calls=scenario(true,enemies)
  local t=10000
  local missiles={{id=40,class_id=1,owner_type=1,owner=1,x=6,y=0},
    {id=41,class_id=1,owner_type=1,owner=1,x=9,y=0}}
  charon.now=function() return t end
  charon.frame=function() return t end
  game.units=function(kind) return kind=='missile' and missiles or enemies end
  map.safe_spot=function()
    return {found=true,x=0,y=2,path={{x=0,y=1},{x=0,y=2}},danger_here=2,danger_there=0,
      missile_here=2,missile_there=0}
  end
  c:observe_missiles(me)
  t=10040; missiles[1].x=5
  assert(c:dodge(me) and #calls.moves==1)
  local plan=c.plan
  t=10165; missiles[1].x=4
  assert(c:dodge(me) and c.plan==plan and #calls.moves==1)
  t=10194 -- A repeated position at plan age 154 ms, before the next 160 ms move request.
  assert(c:dodge(me) and c.plan==plan and #c.missile_lanes==1 and #calls.moves==1,
    'one unchanged missile snapshot must not release a known-flight dodge before its next movement step')
  assert(c.missile_samples[40].at==10165 and c.missile_samples[40].seen==10194,
    'unchanged flight must keep the position baseline separate from last observation time')
  t=10200
  assert(c:dodge(me) and c.plan==plan and #calls.moves==2,'known flight must retain ownership through the next movement request')
  t=10245; missiles[1].x=3
  c:observe_missiles(me)
  assert(#c.missile_lanes==1 and math.abs(c.missile_lanes[1].to_x-(-4.5))<0.00001,
    'new movement must use elapsed time since the changed-position baseline, without a post-zero velocity spike')
  t=10445
  c:observe_missiles(me)
  assert(#c.missile_lanes==1,'known motion remains valid at the 200 ms boundary')
  t=10446
  assert(not c:dodge(me) and not c.plan and #c.missile_lanes==0,
    'unchanged known flight must expire after 200 ms, while never-moved effects never initiate lanes')
end

-- A volley may contain several kinds of missile from one owner. Only
-- projectiles of the same class from that owner can share an impact estimate.
do
  local enemies={{x=8,y=0,ranged=true},{x=9,y=0,ranged=true}}
  local c,me=scenario(true,enemies)
  local t,queries=10000,0
  local shots={
    {id=40,class_id=127,owner_type=1,owner=1,x=6,y=0},
    {id=41,class_id=198,owner_type=1,owner=1,x=6,y=1},
    {id=42,class_id=127,owner_type=1,owner=1,x=6,y=2},
    {id=43,class_id=127,owner_type=1,owner=2,x=6,y=3},
  }
  local saved=value.incoming
  value.incoming=function(owner,id)
    queries=queries+1
    return owner.id*10+(id==127 and 6 or 4)
  end
  charon.now=function() return t end
  charon.frame=function() return t end
  game.units=function(kind) return kind=='missile' and shots or enemies end
  c:observe_missiles(me)
  assert(queries==0)
  for step=1,2 do
    t=t+40
    me.life=100/step
    for _,shot in ipairs(shots) do shot.x=shot.x-1 end
    c:observe_missiles(me)
    assert(#c.missile_lanes==4 and queries==3*step)
    for i,expected in ipairs({16,14,16,26}) do
      local lane=c.missile_lanes[i]
      assert(lane.hit==expected and lane.share==expected/me.life)
    end
  end
  value.incoming=saved
end

for _,guard in ipairs({'owner_type','owner','class','area','wall','absent','stale'}) do
  local enemies={{x=8,y=0,ranged=true},{x=9,y=0}}
  local c,me=scenario(true,enemies)
  local t=10000
  local missile={id=40,class_id=1,owner_type=1,owner=1,x=6,y=0}
  local missiles={missile}
  enemies[2].owner=1 -- A friendly monster cannot establish hostile flight.
  charon.now=function() return t end
  charon.frame=function() return t end
  game.units=function(kind) return kind=='missile' and missiles or enemies end
  c:observe_missiles(me)
  t=10040; missile.x=5
  c:observe_missiles(me)
  assert(#c.missile_lanes==1)
  t=10080
  if guard=='owner_type' then missile.owner_type=0 end
  if guard=='owner' then missile.owner=2 end
  if guard=='class' then missile.class_id=2 end
  if guard=='area' then me.area=3 end
  if guard=='wall' then map.line_of_sight=function() return false end end
  if guard=='absent' then
    missiles={}; c:observe_missiles(me); t=10120; missiles={missile}
  end
  if guard=='stale' then t=10241; missile.x=4 end
  c:observe_missiles(me)
  assert(#c.missile_lanes==0,'held missile flight must respect current identity, visibility and freshness: '..guard)
end

-- Loot approaches prove the whole short corridor safe without taking actions.
for _,case in ipairs({
  {name='distant melee',enemy={x=5,y=12},safe=true},
  {name='player pressure',enemy={x=-6,y=0}},
  {name='loot pressure',enemy={x=14,y=0}},
  {name='middle pressure',enemy={x=4,y=6.5}},
  {name='ignored monster',enemy={x=4,y=6},ignored=true},
  {name='immune monster',enemy={x=4,y=6},immune=true},
  {name='untargetable monster',enemy={x=4,y=6},untargetable=true},
  {name='ranged exposure',enemy={x=4,y=20,ranged=true}},
  {name='behind wall',enemy={x=4,y=6},wall=true,safe=true},
  {name='item exposes monster',enemy={x=8,y=6},item_visible=true},
  {name='middle exposes monster',enemy={x=4,y=6},middle_visible=true},
  {name='offset doorway exposes monster',enemy={x=6,y=6},doorway=true},
  {name='offset doorway exposes missile',sample=true,doorway=true},
  {name='blocked corridor',blocked=true},
  {name='closed door',door=true},
  {name='pressure escape',pressure=true},
  {name='missile escape',escape=true},
  {name='pressure escape timeout boundary',pressure=true,since=9400},
  {name='expired pressure escape',pressure=true,since=9399,safe=true},
  {name='expired missile escape',escape=true,since=9399,safe=true},
  {name='observed missile',missile=true},
  {name='first hostile missile sighting',sample=true},
  {name='low health',hurt=true},
  {name='long diversion',far=true},
  {name='failed visibility query',los_error=true},
}) do
  local enemies=case.enemy and {case.enemy} or {}
  local c,me,calls=scenario(true,enemies)
  local item={x=case.far and 13 or case.doorway and 12 or 8,y=0}
  local objects=case.door and {{door=true,mode=0,x=7,y=3}} or {}
  local missiles=case.sample and {{id=40,class_id=1,owner_type=1,owner=1,x=5,y=0}} or {}
  if case.sample then
    enemies[1]={id=1,type='monster',alive=true,attackable=true,owner=-1,x=30,y=0}
    if case.doorway then missiles[1].x,missiles[1].y=6,6 end
  end
  game.units=function(kind)
    return kind=='object' and objects or kind=='missile' and missiles or enemies
  end
  if case.ignored then c.ignored[1]=20000 end
  if case.immune then value.priority=function() return -1 end end
  if case.untargetable then enemies[1].attackable=false end
  if case.blocked then map.line_clear=function() return false end end
  if case.wall or case.item_visible or case.middle_visible then
    map.line_of_sight=function(x,_,to_x,to_y)
      if to_x==item.x and to_y==item.y then return true end
      return case.item_visible and x==8 or case.middle_visible and x==4 or false
    end
  end
  if case.los_error then map.line_of_sight=function() error('room unavailable') end end
  if case.doorway then
    map.line_of_sight=function(x,y,to_x,to_y)
      if y==to_y then return true end
      local crossing=x+(to_x-x)*(3-y)/(to_y-y)
      return math.abs(crossing-5)<0.1 -- wall at y=3 with an offset opening at x=5
    end
  end
  if case.pressure then c.plan={pressure=true,since=case.since} end
  if case.escape then c.plan={missile=true,since=case.since} end
  if case.missile then
    c.observe_missiles=function(self) self.missile_lanes={{x=4,y=0,to_x=-4,to_y=0}} end
  end
  if case.hurt then me.life=40 end
  local plan=c.plan
  assert(c:loot_safe(me,item)==(case.safe or false),'loot safety: '..case.name)
  assert(#calls.moves==0 and #calls.casts==0 and calls.selected==0 and c.plan==plan,
    'loot safety must leave combat action ownership unchanged: '..case.name)
  value.priority=function(unit) return unit.priority or 1 end
end

-- Ground effects need no measured velocity, and killing their owner does not
-- extinguish them. Friendly sources and cosmetic missiles remain excluded.
for _,case in ipairs({
  {name='environment',owner_type=-1,expected=true},
  {name='object source',owner_type=2,expected=true},
  {name='unloaded monster',owner_type=1,owner=99,expected=true},
  {name='hostile',owner_type=1,owner=1,expected=true},
  {name='dead hostile',owner_type=1,owner=1,dead=true,expected=true},
  {name='untargetable hostile',owner_type=1,owner=1,untargetable=true,expected=true},
  {name='player',owner_type=0,owner=1},
  {name='pet',owner_type=1,owner=1,friendly=true},
  {name='hireling',owner_type=1,owner=1,mercenary=true},
  {name='cosmetic',owner_type=-1,cosmetic=true},
}) do
  local enemies={{x=10,y=0}}
  local c,me=scenario(true,enemies)
  local t=10000
  charon.frame=function() return t end
  charon.now=function() return t end
  enemies[1].alive=not case.dead
  enemies[1].attackable=not case.untargetable
  enemies[1].owner=case.friendly and 1 or -1
  enemies[1].mercenary=case.mercenary
  local patch={id=40,class_id=331,x=0,y=0,ground_fire=not case.cosmetic,
    ground_size=1,owner_type=case.owner_type,owner=case.owner or -1}
  local missiles={patch}
  game.units=function(kind) return kind=='missile' and missiles or enemies end
  c:observe_missiles(me)
  assert(#c.ground_hazards==(case.expected and 1 or 0),'first ground fire observation: '..case.name)
  t=t+4000; c:observe_missiles(me)
  assert(#c.ground_hazards==(case.expected and 1 or 0),'stationary ground fire persists: '..case.name)
  missiles={}; t=t+40; c:observe_missiles(me)
  assert(#c.ground_hazards==0,'disappeared ground effects must be discarded')
  missiles={patch}; me.area=3; c:observe_missiles(me)
  assert(#c.ground_hazards==(case.expected and 1 or 0),'area changes must refresh even within one frame')
  patch.ground_fire=false; t=t+40; c:observe_missiles(me)
  assert(#c.ground_hazards==0,'a reused unit ID must use current native classification')
end

do
  local c,me=scenario(true,{})
  local missiles={}
  for i=1,160 do missiles[i]={x=10,y=0,ground_fire=true,ground_size=1,owner_type=-1} end
  missiles[161]={x=0,y=0,ground_fire=true,ground_size=2,owner_type=-1}
  game.units=function(kind) return kind=='missile' and missiles or {} end
  c:observe_missiles(me)
  assert(#c.ground_hazards==128 and c.ground_hazards[1].x==0,
    'bounded hazard lists must retain the closest patches even when enumerated last')
end

for _,kind in ipairs({'escape','busy','refused','trapped'}) do
  local c,me,calls=scenario(true,{{x=6,y=0,unique=true}})
  local t=10000
  charon.frame=function() return t end
  charon.now=function() return t end
  game.units=function(type)
    return type=='missile' and {{id=40,x=0,y=0,ground_fire=true,ground_size=1,owner_type=-1}} or {}
  end
  game.skills=function() return {{name='Frost Nova',id=44,level=1,mana=9,usable=true}} end
  map.hazard_clear=function(x,y,tx,ty,hazards)
    assert(#hazards==1 and hazards[1].size==1)
    return x>=3 and tx>=3
  end
  map.safe_spot=function(options)
    assert(#options.hazards==1 and not options.target,'fire escape must have no target leash')
    -- Escaping fire can cost more monster danger; clear floor still takes priority.
    return {found=kind~='trapped',x=3,y=0,path=kind=='trapped' and {} or {{x=1,y=0},{x=2,y=0},{x=3,y=0}},
      danger_here=100,danger_there=110,hazard_here=100,hazard_there=0,missile_here=0,missile_there=0}
  end
  if kind=='busy' then act.ready=function() return false end end
  if kind=='refused' then act.move=function() return false end end
  assert(c:dodge(me),'floor fire owns the tick even without nearby monsters or moving missiles: '..kind)
  assert(#calls.casts==0 and calls.selected==0,'fire escape must not start another spell animation')
  if kind=='escape' then assert(#calls.moves==1 and c.plan.ground,'clear floor must be reached despite higher monster score') end
  if kind=='refused' then
    t=t+40
    assert(c:dodge(me) and c.escape_retry_until>t,'movement refusal must not authorize a cast in fire')
  end
  me.x=3; t=t+500
  assert(not c:dodge(me),'travel/combat resumes when clear of ground fire: '..kind)
end

do
  local c,me,calls=scenario(true,{})
  c.ground_hazards={{x=2,y=0,size=1}}
  c.plan={x=4,y=0,path={{x=1,y=0},{x=2,y=0},{x=3,y=0},{x=4,y=0}},since=10000,why='old escape'}
  map.hazard_clear=function(x,y,tx,ty) return x==tx and y==ty end
  assert(not c:follow_plan(me) and not c.plan and #calls.moves==0,
    'fresh ground fire must invalidate a previously safe tactical segment')
  c.observe_missiles=function() c.missile_lanes={} end
  game.units=function() return {} end
  assert(not c:loot_safe(me,{x=8,y=0}),'simple loot corridors must exclude known ground fire')
  map.hazard_clear=function() return true end
  assert(c:loot_safe(me,{x=8,y=0}),'ground effects away from the corridor must not forbid looting')
end

do
  local c,me,calls=scenario(true,{})
  me.x,me.y=2.5,0.5
  c.ground_hazards={{x=0.5,y=0.5,size=1}}
  c.plan={x=2,y=1,path={{x=2,y=1}},since=10000,why='safe beside fire'}
  map.hazard_clear=function(x,y,tx,ty)
    assert(x==2.5 and y==0.5,'start must use the native cell center')
    assert(tx==2.5 and (ty==0.5 or ty==1.5),'integer waypoints must name native cell centers')
    return true
  end
  assert(c:follow_plan(me) and #calls.moves==1 and calls.moves[1].x==2 and calls.moves[1].y==1,
    'a safe native route beside a patch must not be rejected for touching its raw integer boundary')
end

for _,blocked in ipairs({false,true}) do
  local enemies={{x=14,y=0}}
  local c,me,calls=scenario(true,enemies)
  game.units=function(kind)
    return kind=='missile' and {{id=40,x=5.5,y=0.5,ground_fire=true,ground_size=1,owner_type=-1}} or enemies
  end
  map.hazard_clear=function(x,y,tx,ty) return tx<4 end
  map.safe_spot=function(options)
    assert(options.hazards[1].x==5.5,'both tactical searches must retain floor hazards')
    if options.target then assert(options.target.x==14,'approach must retain its target') end
    return {found=not blocked,x=3,y=1,path=blocked and {} or {{x=1,y=1},{x=2,y=1},{x=3,y=1}},
      danger_here=0,danger_there=0.5,hazard_here=0,hazard_there=0,missile_here=0,missile_there=0}
  end
  assert(c:fight(me,20)=='fighting')
  for _,point in ipairs(calls.moves) do assert(point.x<4,'ordinary approach must never step back into known fire') end
  assert(#calls.moves==(blocked and 0 or 1) and #calls.casts==0,
    'a blocked approach must use the safe native detour, or hold if none is reachable')
end

do
  local c,me,calls=scenario(false,{{x=2,y=0}})
  c.build=require('lib.builds').barbarian
  game.skills=function() return {{name='Bash',id=126,level=1,mana=2,usable=true,owner=-1}} end
  game.skill_info=function() return {element=0} end
  game.skill_damage=function() return {physical_min=4,physical_max=4,elemental_min=0,elemental_max=0} end
  c:fight(me,12)
  assert(calls.skill==126 and calls.casts[1]=='melee','Bash must use client flat skill damage plus the weapon estimate through the public NN fight path')
end

local function escape_scenario()
  local c,me,calls=scenario(true,{{x=2,y=0,dps=12},{x=2,y=1,dps=12},{x=3,y=0,dps=12}})
  local t=10000
  charon.now=function() return t end
  charon.frame=function() return t end
  map.safe_spot=function()
    return {found=true,x=-4,y=0,path={{x=-4,y=0}},danger_here=7,danger_there=0,
      missile_here=0,open_sectors=2,hazard_there=0}
  end
  return c,me,calls,function(ms) t=ms end
end

for _,method in ipairs{'dodge','follow_plan'} do
  for _,case in ipairs{{name='break',blocker=true,claimed=true},{name='no blocker'},
    {name='refused break',blocker=true,refused=true}} do
    local c,me,calls=scenario(true,{})
    local blocker={id=7,x=-1,y=0,mode=0,operate=5,name='Barrel'}
    local interactions=0
    game.units=function(kind) return kind=='object' and case.blocker and {blocker} or {} end
    act.interact=function(unit)
      assert(unit==blocker); interactions=interactions+1
      if case.refused then return false end
    end
    c.observe_missiles=function() end; c.ground_clear=function() return true end
    c.plan={path={{x=-4,y=0}},since=9000,why='test escape'}
    c.escape_progress={x=me.x,y=me.y,at=9000,requested=10000}
    local claimed,movement_issued=c[method](c,me)
    assert(claimed==(case.claimed or false) and interactions==(case.blocker and 1 or 0)
      and #calls.moves==0 and #calls.casts==0,
      method..' must claim a dispatched blocker interaction, and yield a '..case.name..' stall')
    if method=='follow_plan' then assert(movement_issued==false,'blocker handling is not a movement dispatch') end
    assert(not c.plan and not c.escape_progress)
    assert(c.last_action==(case.claimed and 10000 or 0),
      'only a dispatched blocker interaction consumes combat action pacing')
  end
end

do -- maintenance cannot hide an exclusive self-buff request from its caller
  local c,me=scenario(true,{})
  me.stat_points,me.skill_points=0,0
  c.buff=function() error('upkeep must not execute buffs') end
  c:upkeep(me)
end

for _,pending in ipairs{0,1,2} do
  local c,me,calls=scenario(true,{})
  c.build.buffs={'Frozen Armor'}; me.right_skill=40
  game.skills=function() return {{name='Frozen Armor',id=40,level=1,mana=5,usable=true}} end
  game.skill_info=function() return {state=102} end
  game.motion=function() return {pending_action=pending,queued_action=2,active=false} end
  assert(c:buff(me)==(pending==0) and #calls.casts==(pending==0 and 1 or 0) and #calls.moves==0,
    'optional buffs must yield to any nonzero native deferred request, even without an active path')
end

do
  local c,me,calls,time=escape_scenario()
  c:fight(me,12)
  for _,t in ipairs{10160,10320,10480} do time(t); c:fight(me,12) end
  assert(#calls.moves==4 and #calls.casts==0 and c.escape_progress.at==10000,
    'repeated accepted NN movement must retain its original stationary progress budget')
  time(10640); act.ready=function() return false end; c:fight(me,12)
  assert(#calls.moves==4 and c.escape_progress,'an active animation must not consume the stationary retry budget')
  act.ready=function() return true end; time(10641); c:fight(me,12)
  assert(not c.plan and not c.escape_progress and c.escape_retry_until==11041 and c.last_action==10480,
    'stationary NN movement must yield finitely without claiming an action or forcing an unsafe cast')
  time(10681); c:fight(me,12)
  assert(#calls.moves==4,'stationary movement must respect its shared refusal delay')
  time(11041); c:fight(me,12)
  assert(#calls.moves==5 and c.escape_progress.at==11041,'NN escape may reassess traffic after the retry delay')
end

for _,reset in ipairs{'movement','gap','cast','refusal'} do
  local c,me,calls,time=escape_scenario()
  c:fight(me,12)
  time(reset=='gap' and 11120 or 10160)
  if reset=='movement' then me.x=-1 end
  if reset=='refusal' then act.move=function() return false end end
  if reset=='cast' then
    local enemies=game.units('monster')
    enemies[1].x,enemies[2].x,enemies[3].x=5,20,20
    map.safe_spot=function() return {found=false,path={},danger_here=0,missile_here=0,open_sectors=8} end
  end
  c:fight(me,12)
  if reset=='movement' or reset=='gap' then
    assert(c.escape_progress and c.escape_progress.at==(reset=='gap' and 11120 or 10160),
      'actual movement and an inactive gap must renew the NN escape progress budget: '..reset)
  elseif reset=='cast' then
    assert(#calls.casts==1 and not c.escape_progress,'an accepted attack must clear stale escape observations')
  else
    assert(not c.plan and not c.escape_progress and c.escape_retry_until==10560 and c.last_action==10000,
      'a refused NN move must clear progress and throttle without claiming a successful action')
  end
end

for _,refused in ipairs{false,true} do
  local enemy={x=10,y=0}
  local c,me,calls=scenario(true,{enemy})
  local t=10000
  charon.now=function() return t end
  charon.frame=function() return t end
  if refused then
    act.move=function(x,y)
      calls.moves[#calls.moves+1]={x=x,y=y}
      return false
    end
  end
  -- Sample rejected requests at retry expiry, isolating the damage deadline from waiting.
  local step=refused and 400 or 200
  for tick=0,30000/step do
    t=10000+tick*step
    enemy.x=14+tick%3 -- a moving target must not renew the no-damage deadline
    c:fight(me,20)
    assert(c.target_id==enemy.id and not c.ignored[enemy.id],
      'intermediate route yields must preserve the pending engagement')
    assert(c.target_progress==10000,'replanned approaches must not claim damage progress')
  end
  assert(#calls.moves>5 and #calls.casts==0,'exercise repeated routes without reaching attack range')
  if refused then assert(c.last_action==0,'rejected approaches must never claim an accepted action') end
  local before,actions=c.last_action,#calls.moves
  t=40200; c:fight(me,20)
  assert(c.target_id==nil and c.ignored[enemy.id]>t and not c.resting,
    'the NN must release a moving target after 30 seconds of stationary or refused approaches')
  assert(c.last_action==before and #calls.moves==actions and #calls.casts==0,
    'releasing a stalled target must not send or claim an action')
end

do
  local c,me,calls=scenario(true,{{x=14,y=0}})
  local t=10000
  charon.now=function() return t end
  charon.frame=function() return t end
  map.safe_spot=function()
    return {found=false,path={},danger_here=0,missile_here=0,open_sectors=8}
  end
  c:fight(me,20)
  t=15000; c:fight(me,20)
  assert(c.target_id==1 and not c.ignored[1],'unproductive waiting retains its five-second grace period')
  t=15001; c:fight(me,20)
  assert(c.target_id==nil and c.ignored[1]>t and c.last_action==0 and #calls.moves==0 and #calls.casts==0,
    'a target with no legal productive action must be released after five seconds of waiting')
  -- Given up from beyond her reach, it is hers again once she stands within it.
  assert(c.unreached and c.unreached[1],'one given up from afar is remembered as out of reach')
  t=16000
  assert(not c:threat(me,20),'while it is far it stays set aside')
  local kept_me=game.me
  game.me=function() return {x=13,y=0,life=me.life,max_life=me.max_life,area=me.area} end
  local left=c:monsters()[1]
  assert(left and left.id==1 and c:usable(left),'brought within her reach it is fought again')
  assert(c.ignored[1]==nil and not c.unreached[1],'and no longer set aside')
  game.me=kept_me
end

for _,waiting in ipairs{false,true} do
  local enemy={x=14,y=0}
  local c,me,calls=scenario(true,{enemy})
  local t=10000
  charon.now=function() return t end
  charon.frame=function() return t end
  game.units=function(kind) return not me.in_town and kind=='monster' and {enemy} or {} end
  if waiting then
    map.safe_spot=function() return {found=false,path={},danger_here=0,missile_here=0,open_sectors=8} end
  end
  c:fight(me,20)
  assert(c.target_id==1 and c.target_progress==10000,'begin a real field engagement before town')
  if waiting then assert(c.neural.wait_at==10000 and c.neural.wait_target==1,'exercise the real five-second waiting history') end
  me.stat_points,me.skill_points=0,0
  c.kills,c.last_potion,c.last_mana,c.last_points=7,9000,8000,7000
  c.health_wait_logged=true;c.buff_tried={armor=90000};c.belted={[42]=90000};c.neural.nova_at=9000
  c.ignored[99]=90000
  c.resting=true -- town must end a field mana-recovery state as well
  local action_at=c.last_action
  t=12000;me.in_town=true;me.area=1;c:upkeep(me)
  t=43001;c:upkeep(me)
  assert(not c.target_id and not c.target_life and not c.target_progress and not c.neural.wait_at and not c.neural.wait_target,
    'town upkeep must release field target and both no-progress deadlines')
  assert(not c.plan and not c.escape_progress and not c.resting,'town must not retain a tactical field route or mana-wait state')
  assert(c.kills==7 and c.last_potion==9000 and c.last_mana==8000 and c.last_points==7000 and c.last_action==action_at
    and c.health_wait_logged and c.buff_tried.armor==90000 and c.belted[42]==90000 and c.neural.nova_at==9000
    and c.ignored[99]==90000,'town engagement cleanup must preserve survival, skill cooldown and unrelated ignore history')
  me.in_town=false;me.area=2;t=43041
  local before=#calls.casts
  if not waiting then enemy.x=5 end
  c:fight(me,20)
  assert(c.target_id==1 and not c.ignored[1] and c.target_progress==t,'the same living unit must acquire a fresh field engagement after town')
  if waiting then
    assert(c.neural.wait_at==t and c.neural.wait_target==1 and #calls.casts==before,
      'unproductive post-town waiting must receive a fresh five-second grace period')
    enemy.x=5;t=t+80;c:fight(me,20)
  end
  assert(#calls.casts==before+1 and not c.ignored[1] and not c.neural.wait_at,'a real attack after town must not inherit either timeout')
end

do
  local c,me,calls=scenario(true,{})
  me.in_town=true;me.stat_points,me.skill_points=0,0
  c:upkeep(me)
  assert(not c.target_id and c:fight(me,12)=='clear' and #calls.casts==0 and #calls.moves==0,
    'town engagement cleanup must leave an initially targetless combat object valid')
end

do -- Held where she stands: until she moves off the spot, leaves the area, or five seconds pass.
  local c,me=scenario(true,{})
  local t=10000
  charon.now=function() return t end
  me.x,me.y,me.area=10.5,10.5,4
  assert(not c:is_pinned(me))
  c.pinned={x=10.5,y=10.5,area=4,at=t}
  assert(c:is_pinned(me))
  me.x=10.9; assert(c:is_pinned(me),'a shuffle within the progress distance is still held')
  me.x=11.5; assert(not c:is_pinned(me) and not c.pinned,'walking off ends it')
  me.x=10.5; c.pinned={x=10.5,y=10.5,area=4,at=t}
  me.area=5; assert(not c:is_pinned(me),'another area ends it')
  me.area=4; c.pinned={x=10.5,y=10.5,area=4,at=t}
  t=t+5001; assert(not c:is_pinned(me),'the way out is tried afresh after five seconds')
end

value.priority=saved_priority
value.dps=saved_dps
print('combat decision regressions passed')
