package.path = 'scripts/?.lua;' .. package.path
local evasion = require 'pilot.evasion'
local combat = require 'lib.combat'

local function cell(x, y) return {x=x,y=y} end
local function scene(native_offset)
  local s = {frame=24,native_frame=24+(native_offset or 0),capture_frame=24+(native_offset or 0),wall=10,closed=0,captures=0,checks=0}
  local me = {x=100.5,y=100.5,id=77,area=3,alive=true,stamina=50,max_stamina=60}
  local mob = {x=94.5,y=100.5,id=16,class_id=1,mode=2,area=3,alive=true,owner=-1,attackable=true,npc=false,ranged=false}
  local c = setmetatable({monster_frame=24,monster_list={mob},missile_frame=24,missile_area=3,
    missile_lanes={{x=97,y=97,to_x=105,to_y=99}},ground_hazards={{x=99,y=97,rate=0.1}},
    threats=function() return {{x=mob.x,y=mob.y,rate=0.1}} end},combat)
  local spot = {game_id=5,area=3,player_id=77,capture_frame=20+(native_offset or 0),anchor_x=99,anchor_y=100,options={pace=99},
    path={cell(100,100),cell(101,100),cell(102,100),cell(102,101)}}
  charon = {frame=function() return s.frame end,wall=function() return s.wall end,game_id=function() return 5 end}
  if native_offset then charon.client_frame=function() return s.native_frame end end
  local function provenance(revision)
    return {game_id=5,area=3,player_id=77,capture_frame=s.capture_frame,map_revision=revision,anchor_x=100,anchor_y=100}
  end
  map = {}
  function map.evaluate_safe_leg(options, path)
    s.checks = s.checks+1
    assert(options ~= spot.options and options.threats[1].x == mob.x and options.pace == 14.1)
    assert(options.missiles == c.missile_lanes and options.hazards == c.ground_hazards)
    assert(options.risk and options.clearance == 1)
    assert(#path == 2 and path[1].x == 101 and path[2].x == 102 and path[2].y == 100)
    if s.leg_reason then return nil, s.leg_reason end
    local checked = provenance(7)
    checked.found, checked.x, checked.y, checked.path = true, 102, 100, path
    checked.travel_seconds, checked.risk_here, checked.risk_there = 2/options.pace, 0.3, 0.2
    s.checked = checked
    return checked
  end
  function map.arrival_field(options)
    s.captures = s.captures+1
    assert(options.radius == 12 and options.contact and options.recovery and options.speed == 14.1)
    assert(#options.monsters == 1+(s.recovering and 1 or 0)+(s.running and 1 or 0))
    assert(options.monsters[1].id == 16 and options.monsters[1].assumed_speed == s.expected_pace)
    assert(options.allow_hypothetical == (s.expected_pace and true or nil))
    if not s.expected_pace and (mob.mode == 1 or mob.mode == 4 or mob.mode == 5) then
      return nil, 'ordinary_locomotion_unavailable'
    end
    local sources = {{id=16,class_id=mob.class_id,mode=s.mode or mob.mode,x=94,y=100,conditional=not s.expected_pace,
      assumed_speed=s.reported_pace or s.expected_pace,speed=s.expected_pace}}
    if s.bad_provenance then sources[1].conditional = not sources[1].conditional end
    if s.recovering then
      assert(options.monsters[2].id == s.recovering.id and not options.monsters[2].assumed_speed)
      sources[2] = {id=s.recovering.id,class_id=s.recovering.class_id,mode=3,x=98,y=99,conditional=true,
        recovery_passes=s.passes,pursuit_pace_basis=s.recovery_basis or 'held_stats_walk_estimate'}
    end
    if s.running then
      local i = #sources+1
      assert(options.monsters[i].id == s.running.id and not options.monsters[i].assumed_speed)
      sources[i] = {id=s.running.id,class_id=s.running.class_id,mode=15,x=97,y=98,conditional=true}
    end
    if s.capture_reason then return nil, s.capture_reason end
    local assumed, recovery = s.expected_pace and 1 or 0, s.recovering and 1 or 0
    local scope = 'conditional_melee_contact'
    if assumed > 0 then scope = 'hypothetical_melee_contact'
    elseif recovery > 0 then scope = 'conditional_melee_contact_with_recovery' end
    return {
      close=function() s.closed = s.closed+1 end,
      info=function()
        return {frame=s.capture_frame,level=3,player_id=77,center_x=100,center_y=100,provided_sources_complete=true,
          monster_count=#sources,sources=sources,assumed_sources=s.info_assumed or assumed,
          recovery_sources=recovery,scope=scope}
      end,
      retreat_leg=function(_, path, horizon, work, ms, allow_hypothetical)
        assert(path == s.checked.path and horizon == 2 and work == 65536 and ms > 0 and ms <= 10)
        assert(allow_hypothetical == options.allow_hypothetical)
        s.retreats = (s.retreats or 0)+1
        if s.throw then error('retreat failure') end
        if s.retreat_reason then return nil, s.retreat_reason end
        s.wall, s.frame = s.end_wall or s.wall, s.end_frame or s.frame
        s.native_frame=s.end_native or s.native_frame
        local result = provenance(s.revision or 7)
        result.latest_departure, result.scope = -0.08, s.witness_scope or scope
        result.contact_profile = {{x=100,y=100,arrival_s=0,contact_s=0},
          {x=101,y=100,arrival_s=1/14.1,contact_s=0}, {x=102,y=100,arrival_s=2/14.1,contact_s=1/8}}
        s.profile = result.contact_profile
        result.assumed_sources, result.recovery_sources = s.witness_assumed or assumed, s.bad_count and 0 or recovery
        return result
      end,
    }
  end
  return s,c,me,spot,mob
end

local s,c,me,spot,mob = scene()
local function ask(deadline)
  return evasion.query(c,me,spot,deadline or 20)
end
local function unavailable(reason)
  local result, why = ask()
  assert(not result and why == reason, tostring(why)..' expected '..reason)
end

for _,case in ipairs{'offset','aligned','stale native','native advanced','native unavailable','script advanced'} do
  local clock,c2,me2,spot2=scene(case=='aligned' and 0 or 917)
  if case=='stale native' then clock.capture_frame=clock.capture_frame-1
  elseif case=='native advanced' then clock.end_native=clock.native_frame+1
  elseif case=='native unavailable' then charon.client_frame=function() return nil end
  elseif case=='script advanced' then clock.end_frame=25 end
  local result,why=evasion.query(c2,me2,spot2,20)
  local valid=case=='offset' or case=='aligned'
  assert((result~=nil)==valid,'field native and script capture identity: '..case)
  if valid then
    assert(result.capture_frame==clock.native_frame and result.script_frame==24 and clock.closed==1)
  else
    assert(why=='stale',case..': '..tostring(why))
    if case=='native advanced' or case=='script advanced' then assert(clock.closed==1,'stale solved field is still closed') end
  end
end
s,c,me,spot,mob=scene()

-- A stale route contributes its direction only. Fresh evidence and the route
-- accepted by the real tactical leg selector agree on what will be dispatched.
local ranged = {x=102,y=101,area=3,alive=true,owner=-1,attackable=true,npc=false,ranged=true}
table.insert(c.monster_list,ranged)
local evidence = assert(ask())
assert(evidence.spot == s.checked and evidence.slack_seconds == -0.08 and evidence.escape_seconds == 2/14.1)
assert(evidence.contact_profile == s.profile)
assert(evidence.scope == 'conditional_melee_contact' and evidence.capture_frame == 24 and evidence.sources == 1)
assert(evidence.omissions.ranged == 1 and evidence.spot.options.threats[1].x == mob.x)
assert(c.tactical_leg(me,evidence.spot.path).x == 102 and s.closed == 1)
spot = {path={cell(101,100),cell(102,100)}}
assert(ask() and s.closed == 2)

s,c,me,spot = scene()
assert(select(2,ask(math.huge)) == 'deadline_required' and select(2,ask(10)) == 'budget' and s.checks == 0)
c.missile_frame = 23
unavailable('stale_scene')
c.missile_frame = 24
spot.anchor_x = 98
spot.path[1] = cell(99,100) -- old route veered away before reaching the current anchor
unavailable('no_leg')
assert(s.checks == 0 and s.captures == 0)

s,c,me,spot,mob = scene()
s.leg_reason = 'hazard'
unavailable('hazard')
assert(s.captures == 0)
s.leg_reason, s.capture_reason = nil, 'ordinary_locomotion_unavailable'
unavailable('ordinary_locomotion_unavailable')
assert(s.closed == 0)
s.capture_reason, s.mode = nil, 15
unavailable('source_changed')
s.mode, s.retreat_reason = nil, 'different_leg'
unavailable('different_leg')
s.retreat_reason, s.throw = nil, true
unavailable('field_error')
s.throw, s.revision = nil, 8
unavailable('stale')
s.revision, s.end_wall = nil, 20
unavailable('budget')
s.wall, s.end_wall, s.end_frame = 10, nil, 25
unavailable('stale')
assert(s.closed == 6)

s,c,me,spot,mob = scene()
s.recovering = {x=98.5,y=99.5,id=17,class_id=2,mode=3,area=3,alive=true,
  owner=-1,attackable=true,npc=false,ranged=false}
c.monster_list[2] = s.recovering
s.capture_reason = 'ordinary_recovery_unavailable'
unavailable('ordinary_recovery_unavailable')
s.capture_reason = nil
unavailable('source_changed') -- no captured timing for the mode-3 actor
s.passes, s.bad_count = 4, true
unavailable('source_changed') -- native publication must retain the recovery source
s.bad_count = false
evidence = assert(ask())
assert(evidence.sources == 2 and evidence.recovery_sources == 1 and s.closed == 3)
assert(evidence.scope == 'conditional_melee_contact_with_recovery')

s,c,me,spot,mob = scene()
local calls = 0
local function provide_pace(source)
  calls = calls+1
  assert(source.id == 16 and source.mode == mob.mode and source.class_id == mob.class_id
    and source.x == 94 and source.y == 100 and source.area == 3 and source ~= mob)
  source.mode, source.id = 99, 17 -- edits to the callback's copy cannot relabel the capture
  return 8
end
local function scenario(callback)
  return evasion.query_scenario(c,me,spot,20,callback)
end
local function scenario_unavailable(reason, callback)
  local result, why = scenario(callback)
  assert(not result and why == reason, tostring(why)..' expected '..reason)
end
evidence = assert(scenario(provide_pace))
assert(calls == 0 and evidence.scope == 'conditional_melee_contact' and evidence.assumed_sources == 0)
mob.mode = 4
unavailable('ordinary_locomotion_unavailable')
scenario_unavailable('pace_unavailable')
for _,bad in ipairs{0,-1,math.huge,0/0,'8',false} do
  scenario_unavailable('pace_unavailable',function() return bad end)
end
scenario_unavailable('pace_unavailable',function() return nil end)
scenario_unavailable('pace_unavailable',function() error('no pace') end)
mob.mode = 8
scenario_unavailable('unsupported',provide_pace)
mob.mode = 4
scenario_unavailable('budget',function() s.wall = 20; return 8 end)
assert(calls == 0 and s.captures == 2 and s.retreats == 1)
s.wall, s.expected_pace = 10, 8
for _,mode in ipairs{1,4,5} do
  mob.mode = mode
  evidence = assert(scenario(provide_pace))
  assert(evidence.scope == 'hypothetical_melee_contact' and evidence.assumed_sources == 1
    and evidence.recovery_sources == 0 and evidence.spot == s.checked and evidence.safe == nil)
  assert(evidence.contact_profile == s.profile)
end
assert(calls == 3)
s.recovering = {x=98.5,y=99.5,id=17,class_id=2,mode=3,area=3,alive=true,
  owner=-1,attackable=true,npc=false,ranged=false}
s.running = {x=97.5,y=98.5,id=18,class_id=2,mode=15,area=3,alive=true,
  owner=-1,attackable=true,npc=false,ranged=false}
c.monster_list[2], c.monster_list[3] = s.recovering, s.running
s.passes = 8
evidence = assert(scenario(provide_pace))
assert(calls == 4 and evidence.scope == 'hypothetical_melee_contact' and evidence.sources == 3
  and evidence.assumed_sources == 1 and evidence.recovery_sources == 1)
local retreats = s.retreats
for key, bad in pairs{reported_pace=9,bad_provenance=true,info_assumed=0,recovery_basis='other',mode=4} do
  s[key] = bad
  scenario_unavailable('source_changed',provide_pace)
  s[key] = nil
end
assert(s.retreats == retreats)
for key, bad in pairs{witness_assumed=0,witness_scope='conditional_melee_contact_with_recovery',bad_count=true} do
  s[key] = bad
  scenario_unavailable('source_changed',provide_pace)
  s[key] = nil
end
s.end_wall = 20
scenario_unavailable('budget',provide_pace)
assert(s.closed == s.captures-1)

print('pilot evasion fixtures passed')
