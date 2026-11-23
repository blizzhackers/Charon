-- Fresh Normal sorceress, observation only: harness -Game melee_probe.lua -Finished bench.melee_probe.
local travel = require 'lib.travel'
local explore = require 'lib.explore'
local move = require 'lib.move'
local world = require 'lib.world'
local value = require 'lib.value'
local TOTAL_MS = 180000 -- finite search, not a campaign behavior
local HOLD_MS = 30000 -- cap deliberate exposure to one candidate
local LIFE_FLOOR = 0.5 -- stop exposure before risking the fresh test character
local ISOLATION = 12 -- screening radius around both player and candidate
local CONTACT = 3.5 -- ordinary-melee observation distance, not a hit guarantee
local ZOMBIE, TOWN, MOOR = 5, 1, 2
local trip, mover, explorer = travel.new(), move.new{step=3}, nil
local stage, started, target_id, held_at, held_frame, last_life = 'start'
local declines = 0
local function shadow_risk(me,target)
  if not policy or not policy.compile_melee then return end
  local info=game.monster_info(ZOMBIE)
  local attacks={}
  for index,mode in ipairs({4,5}) do
    local chance=assert(game.attack_chance(ZOMBIE,mode,'melee'))
    local base,why=value.physical_attack(info,mode)
    assert(base and not base.moving,'unsupported stationary physical class: '..tostring(why))
    attacks[index]={min=base.min,max=base.max,to_hit=chance.to_hit/100,block=chance.block/100,critical=base.critical}
  end
  local clock=charon.wall or charon.now
  local started=clock()
  local model=policy.compile_melee{max_life256=me.max_life*256,bin_width=1,
    flat_reduction=game.stat('player',me.id,34),resistance=game.stat('player',me.id,36),attacks=attacks}
  local built=clock()-started
  -- Two explicit hypothetical schedules, not an inferred AI attack-choice law.
  -- Receipt age, movement and actual damage timing remain outside this fixture.
  for index,mode in ipairs({4,5}) do
    local swing
    for _,candidate in ipairs(info.swings) do if candidate.mode==mode then swing=candidate end end
    assert(swing and info.ai_delay,'missing hypothetical schedule metadata')
    local delay=swing.hit*256/swing.speed/25
    local period=(swing.frames*256/swing.speed+info.ai_delay)/25
    assert(period>0 and period<math.huge and delay>=0 and delay<math.huge,'invalid hypothetical cadence')
    local events={}
    while delay<=3 do
      assert(#events<128,'hypothetical schedule exceeds native event budget')
      events[#events+1]={seconds=delay,attack=index}
      delay=delay+period
    end
    started=clock()
    local low,high,life_low,life_high=policy.melee_risk(model,me.life,events)
    local elapsed=clock()-started
    assert(low>=0 and low<=high and high<=1 and life_low>=0 and life_low<=life_high and life_high<=me.max_life,
      'invalid shadow risk bounds')
    print(string.format('melee-probe: hypothetical mode=%d events=%d horizon=3 client_report=%s death=[%.6f,%.6f] expected_hp=[%.6f,%.6f] compile_ms=%.6f evaluate_ms=%.6f; no action control or hit attribution',
      mode,#events,tostring(me.life),low,high,life_low,life_high,built,elapsed))
    if policy.rollout then
      local attack={victim=1,flat_reduction=game.stat('player',me.id,34),resistance=game.stat('player',me.id,36)}
      for key,value in pairs(attacks[index]) do attack[key]=value end
      local scheduled={}
      for ordinal,event in ipairs(events) do
        scheduled[ordinal]={frame=math.ceil(event.seconds*25),key=target.id*256+mode*32+ordinal,
          source=2,distribution=1,survives_source_death=false}
      end
      -- Enemy HP is a class-average estimate; this hold scenario never damages it.
      local enemy_max=math.max(256,math.floor((info.min_life+info.max_life)/2*256))
      local enemy_hp=math.max(256,math.floor(enemy_max*(target.life_percent or 100)/100))
      started=clock()
      local result=policy.rollout{actors={{id=me.id*2,life256=me.life*256,max_life256=me.max_life*256},
          {id=target.id*2+1,life256=enemy_hp,max_life256=enemy_max}},
        distributions={{physical=attack}},events=scheduled,player=1,horizon=75,seed=4243,samples=256}
      local elapsed=clock()-started
      local deaths,total=0,0
      assert(#result.samples==256)
      for _,sample in ipairs(result.samples) do
        local hp=sample.life256[1]
        assert(hp>=0 and hp<=me.max_life*256 and sample.life256[2]==enemy_hp)
        deaths=deaths+(hp==0 and 1 or 0); total=total+hp/256
      end
      print(string.format('melee-probe: rollout mode=%d samples=256 deaths=%d expected_hp=%.6f work=%d evaluate_ms=%.6f; same hypothetical hold schedule, no AI prediction or action control',
        mode,deaths,total/256,result.work.estimated_sample_work,elapsed))
    end
  end
end
local interact = act.interact
-- lib.move can strike breakables through interact; this fixture must never do so.
act.interact = function() error('melee_probe: interaction disallowed') end
store.set('bench.melee_probe', nil)

local function finish(status, reason)
  stage = 'done'
  act.interact = interact
  store.set('bench.melee_probe.reason', reason)
  store.set('bench.melee_probe.declines', declines)
  store.set('bench.melee_probe', status)
  print(string.format('melee-probe: finish %s reason=%s client_hp_decreases=%d', status, reason, declines))
end
local function observed(reason)
  finish(declines > 0 and 'observed' or 'inconclusive', reason)
end
local function clear_recovery(me)
  return game.state('player',me.id,100) == false and game.state('player',me.id,106) == false
    and game.stat('player',me.id,74) == 0
end
local function no_merc(monsters)
  if town.mercenary() or town.dead_mercenary() then return false end
  for _, unit in ipairs(monsters) do if unit.mercenary then return false end end
  return true
end
local function normal(unit)
  return world.hostile(unit) and unit.class_id == ZOMBIE and unit.area == MOOR
    and unit.unique == false and unit.superunique == false and unit.champion == false
    and unit.minion == false and unit.boss == false and type(unit.enchants) == 'table' and #unit.enchants == 0
end
local function isolated(me, target, monsters)
  for _, unit in ipairs(monsters) do
    if unit.id ~= target.id and world.hostile(unit)
      and (world.distance(me,unit) <= ISOLATION or world.distance(target,unit) <= ISOLATION) then return false end
  end
  return #game.units('missile') == 0
end
local function validate(me)
  assert(me.class == 'sorceress' and me.level == 1 and me.difficulty == 0,
    'fresh level-1 Normal sorceress required')
  assert(me.area == TOWN or me.area == MOOR, 'start in Act1 town or Blood Moor')
  assert(me.size_x==2,'missing native player body size')
  assert(clear_recovery(me), 'potion/recovery state present or unavailable at start')
  local info = assert(game.monster_info(ZOMBIE), 'missing Zombie metadata')
  assert(type(info.melee_range)=='number' and info.melee_range>=0 and info.melee_range<255,
    'missing ordinary Zombie melee range')
  assert(info.attack_min == 1 and info.attack_max == 3 and info.attack2_min == 2 and info.attack2_max == 3,
    'unexpected Zombie A1/A2 damage')
  assert(type(info.critical_chance) == 'number' and info.critical_chance >= 0 and info.critical_chance <= 100,
    'missing Zombie critical chance')
  assert(type(info.additions) == 'table' and type(info.missiles) == 'table' and type(info.swings) == 'table',
    'missing Zombie attack metadata')
  for _, add in ipairs(info.additions) do
    assert(type(add.mode) == 'number' and type(add.chance) == 'number', 'incomplete Zombie elemental metadata')
    assert(not ((add.mode == 4 or add.mode == 5) and (add.chance or 0) > 0), 'Zombie elemental addition')
  end
  for _, missile in ipairs(info.missiles) do
    assert(missile.mode ~= 4 and missile.mode ~= 5, 'Zombie attack missile')
  end
  for _, mode in ipairs({4,5}) do
    local swing
    for _, candidate in ipairs(info.swings) do if candidate.mode == mode then swing = candidate end end
    assert(swing and swing.frames > 0 and swing.speed > 0 and type(swing.hit) == 'number'
      and swing.hit >= 0 and swing.hit < swing.frames, 'missing Zombie attack animation')
    local chance = assert(game.attack_chance(ZOMBIE,mode,'melee'), 'missing attack chance')
    assert(chance.provenance == 'class' and type(chance.to_hit) == 'number' and type(chance.block) == 'number',
      'missing class attack chance estimate')
    print(string.format('melee-probe: metadata class=5 mode=%d damage=%d-%d critical=%s provenance=class frames=%s speed256=%s marker=%s to_hit=%s block=%s includes_avoidance=%s',
      mode, mode == 4 and info.attack_min or info.attack2_min, mode == 4 and info.attack_max or info.attack2_max,
      tostring(info.critical_chance),tostring(swing.frames),tostring(swing.speed),tostring(swing.hit),
      tostring(chance.to_hit),tostring(chance.block),tostring(chance.includes_avoidance)))
  end
  print('melee-probe: class estimate only; Zombie default A1 0x5A7670->0x5A5490 full128; AI0x5EFE20 A1/A2; hidden attacker modifiers unverified')
end
local function run()
  local me, now = game.me(), charon.now()
  if stage == 'hold' and last_life and me.life < last_life then
    declines = declines + 1
    print(string.format('melee-probe: client_hp_decrease %.6f -> %.6f; not an attributed hit',last_life,me.life))
  end
  last_life = me.life
  if not me.alive then return finish('failure','character dead') end
  started = started or now
  local monsters = game.units('monster')
  if not no_merc(monsters) then return finish('inconclusive','mercenary present') end
  if stage == 'hold' then
    local target = game.unit('monster',target_id)
    if not target or not normal(target) or not isolated(me,target,monsters) or not clear_recovery(me) then
      return finish('inconclusive','hold contamination or target lost')
    end
  end
  if me.life <= me.max_life * LIFE_FLOOR then return observed('life safety cutoff') end
  if now-started >= TOTAL_MS then return observed('total diagnostic limit') end
  if stage == 'start' then
    validate(me)
    trip:to(MOOR)
    stage = 'travel'
  end
  if stage == 'travel' then
    if me.area ~= MOOR then
      if trip:tick() == 'failed' then return finish('inconclusive','town departure failed') end
      return
    end
    trip:stop()
    explorer = explore.new(MOOR,true)
    explorer.accept = function(unit) return normal(unit) and isolated(game.me(),unit,game.units('monster')) end
    stage = 'search'
  end
  if me.area ~= MOOR then return finish('inconclusive','left Blood Moor') end
  if stage == 'search' then
    local target = world.nearest(monsters,me,function(unit) return normal(unit) and isolated(me,unit,monsters) end)
    if not target then
      explorer:observe(me,monsters)
      if explorer:tick(me) == 'done' then return finish('inconclusive','no isolated normal Zombie found') end
      return
    end
    explorer.mover:stop()
    target_id, stage = target.id, 'approach'
  end
  local target = game.unit('monster',target_id)
  if not target or not normal(target) then return finish('inconclusive','target lost or changed') end
  if not isolated(me,target,monsters) then return finish('inconclusive','hostile or missile contamination') end
  if stage == 'approach' then
    if world.distance(me,target) <= CONTACT and me.mode == 1 then
      if not clear_recovery(me) then return finish('inconclusive','recovery before hold') end
      mover:stop()
      local _, frame = game.trade_trace(0)
      assert(type(frame) == 'number', 'missing client frame')
      held_at, held_frame, stage = now, frame, 'hold'
      assert(type(target.size_x)=='number' and target.size_x>=0 and target.size_x<=127,'missing native monster body size')
      print(string.format('melee-probe: geometry player_size=%d monster_size=%d melee_range=%d',
        me.size_x,target.size_x,game.monster_info(ZOMBIE).melee_range))
      print(string.format('melee-probe: hold id=%s frame=%s standing near target; no further actions',target_id,frame))
      shadow_risk(me,target)
    else
      if mover.status ~= 'moving' and me.mode == 1 then
        local beside = move.beside(target.x,target.y,1)
        if not beside then return finish('inconclusive','no short approach cell') end
        mover:to(beside.x,beside.y)
      end
      if mover.status == 'moving' and mover:tick() == 'failed' then return finish('inconclusive','approach failed') end
      return
    end
  end
  if not clear_recovery(me) then return finish('inconclusive','recovery during hold') end
  if world.distance(me,target) > CONTACT or me.mode == 2 or me.mode == 3 then
    return finish('inconclusive','hold position changed')
  end
  local animation = game.animation('monster',target.id)
  if not animation or animation.sequence ~= false or animation.ordinary_valid ~= true then
    return finish('inconclusive','ordinary animation unavailable')
  end
  local _, frame = game.trade_trace(0)
  local chance = (target.mode == 4 or target.mode == 5) and game.attack_chance(ZOMBIE,target.mode,'melee') or nil
  if (target.mode == 4 or target.mode == 5) and not chance then return finish('inconclusive','attack chance unavailable') end
  print(string.format('melee-probe: frame=%s elapsed_frames=%s game_ms=%s id=%s mode=%s phase256=%s speed256=%s cycle256=%s action_kind=%s player_hp=%.6f player_x=%.6f player_y=%.6f player_mode=%s dr=%s dr_percent=%s to_hit=%s block=%s provenance=%s',
    tostring(frame),tostring(frame and frame-held_frame),tostring(now),tostring(target.id),tostring(target.mode),
    tostring(animation.phase256),tostring(animation.speed256),tostring(animation.cycle256),tostring(animation.action_kind),
    me.life,me.x,me.y,tostring(me.mode),tostring(game.stat('player',me.id,34)),tostring(game.stat('player',me.id,36)),
    tostring(chance and chance.to_hit),tostring(chance and chance.block),tostring(chance and chance.provenance)))
  if now-held_at >= HOLD_MS then return observed('hold diagnostic limit') end
end
function tick()
  if stage == 'done' then return end
  local ok, reason = pcall(run)
  if not ok then finish('failure',tostring(reason)) end
end
