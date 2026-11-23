-- Harness: -Game cast_probe.lua -Finished bench.cast_probe; uses an existing sorceress.
-- Measures uninterrupted client playback only; neither damage nor server release.
local travel = require 'lib.travel'
local world = require 'lib.world'
local trip = travel.new()
local stage, started, pending, previous, tested = 'start', nil, nil, nil, {}
local ids = {36,38,42,44,48}
local count = 0
local motion_state
local LIMIT_MS = 120000 -- finite diagnostic search, not campaign behavior
local CLEAR_RANGE = 30 -- reject nearby combat as a confounder; never an engagement rule
store.set('bench.cast_probe',nil)

local function finish(status,why)
  stage='done'
  if previous then act.select_skill('right',previous.id,previous.owner) end
  store.set('bench.cast_probe',status)
  store.set('bench.cast_probe.count',count)
  print(string.format('cast-probe: finish %s count=%d reason=%s',status,count,why))
end
local function clear(me)
  for _,unit in ipairs(game.units('monster')) do
    if world.hostile(unit) and world.distance(me,unit)<=CLEAR_RANGE then return false end
  end
  for _,missile in ipairs(game.units('missile')) do
    if missile.owner_type~=0 or missile.owner~=me.id then return false end
  end
  return true
end
local function frame()
  local _,value=game.net_trace(0)
  return assert(value,'missing client frame')
end
local function run()
  if not game.ready() then return end
  local me=game.me()
  if game.motion then
    local motion,why=game.motion()
    assert(motion,'motion snapshot unavailable: '..tostring(why))
    assert(motion.player_id==me.id and motion.mode==me.mode and motion.frame==frame(),'motion snapshot identity mismatch')
    assert(motion.path_index>=0 and motion.path_index<=motion.path_count and motion.path_count<=78,'invalid path bounds')
    local state=tostring(motion.active)..':'..me.mode
    if state~=motion_state then
      motion_state=state
      print(string.format('motion-probe: frame=%d mode=%d active=%s points=%d/%d end=(%s,%s) pending=%s/%s',
        motion.frame,me.mode,tostring(motion.active),motion.path_index,motion.path_count,
        tostring(motion.end_x),tostring(motion.end_y),tostring(motion.pending_action),tostring(motion.queued_action)))
    end
  end
  started=started or charon.now()
  if not me.alive then return finish('failure','player died') end
  if charon.now()-started>LIMIT_MS then return finish('inconclusive','diagnostic deadline') end
  if stage=='start' then
    assert(me.class=='sorceress' and me.area==1,'start with a sorceress in Act1 town')
    for _,skill in ipairs(game.skills()) do if skill.right then previous=skill end end
    assert(not pcall(game.cast_animation,-1),'negative skill accepted')
    assert(not pcall(game.cast_animation,38,-2),'negative owner accepted')
    local invalid,reason=game.cast_animation(0)
    assert(invalid==nil and reason=='unsupported_skill','unsupported skill contract')
    trip:to(2); stage='travel'
  end
  if stage=='travel' then
    if me.area~=2 then
      if trip:tick()=='failed' then finish('inconclusive','cannot reach Blood Moor') end
      return
    end
    trip:stop(); stage='cast'
  end
  if me.area~=2 or not clear(me) then return finish('inconclusive','combat or missile contamination') end
  if pending then
    local at=frame()
    if at~=pending.last+1 then return finish('inconclusive','nonconsecutive client observations') end
    pending.last=at
    local animation=game.animation('player',me.id)
    print(string.format('cast-probe: frame=%d skill=%d mode=%d phase=%s speed=%s cycle=%s',
      at,pending.id,me.mode,tostring(animation and animation.phase256),
      tostring(animation and animation.speed256),tostring(animation and animation.cycle256)))
    if me.mode~=10 then
      if me.mode~=1 and me.mode~=5 then return finish('inconclusive','animation interrupted') end
      local elapsed=at-pending.started
      print(string.format('cast-probe: completed skill=%d predicted=%d observed=%d',pending.id,pending.passes,elapsed))
      assert(elapsed==pending.passes,'client completion differs from prospective prediction')
      tested[pending.id],count,pending=(tested[pending.id] or 0)+1,count+1,nil
    end
    return
  end
  if not act.ready() then return end
  for _,id in ipairs(ids) do
    if (tested[id] or 0)<2 then
      local known
      for _,skill in ipairs(game.skills()) do
        if skill.id==id and skill.owner==-1 and skill.level>0 and skill.usable and me.mana>=skill.mana then known=skill end
      end
      if known then
        local prediction,why=game.cast_animation(id)
        assert(prediction,'owned cast unsupported: '..tostring(why))
        assert(act.select_skill('right',id),'could not select test skill')
        local at=frame()
        local x,y=math.floor(me.x+5),math.floor(me.y)
        local receipt=act.cast('right',x,y)
        assert(type(receipt)=='table' and receipt.started,'new cast has no start receipt')
        assert(receipt.frame==at and receipt.player_id==me.id and receipt.area==me.area
          and receipt.skill_id==id and receipt.skill_owner==-1 and receipt.hand=='right'
          and receipt.x==x and receipt.y==y and receipt.before_mode~=receipt.after_mode
          and receipt.after_mode==10 and receipt.ordinary_valid,'start receipt correlation mismatch')
        local duplicate=act.cast('right',x,y)
        assert(type(duplicate)=='table' and not duplicate.started and duplicate.before_mode==duplicate.after_mode,
          'same-frame duplicate incorrectly proved a new animation')
        local actual=assert(game.animation('player',me.id),'missing immediate animation')
        assert(game.me().mode==10 and actual.phase256==0,'cast did not begin at SC phase zero')
        assert(actual.speed256==prediction.speed256 and actual.cycle256==prediction.cycle256,
          'prospective speed/cycle mismatch')
        print(string.format('cast-probe: start skill=%d frame=%d predicted=%d fcr=%d speed=%d cycle=%d',
          id,at,prediction.client_passes,prediction.fcr,prediction.speed256,prediction.cycle256))
        pending={id=id,started=at,last=at,passes=prediction.client_passes}
        return
      end
      tested[id]=2
    end
  end
  finish(count>0 and 'passed' or 'inconclusive','available ordinary spells checked')
end
function tick()
  if stage=='done' then return end
  local ok,why=pcall(run)
  if not ok then finish('failure',tostring(why)) end
end
