-- Uses the DLL's shared field:project parser, conversion, core and serializer.
local function spec()
    return {
        start={x=10.25,y=1.25,size_x=2}, pace=25, horizon_frames=7,
        candidates={{key=10,path={},commit_frames=0},{key=11,path={{x=15.25,y=1.25}},commit_frames=2}},
        attacks={{key=90,frame=5,x=.25,y=1.25,size_x=2,melee_range=0},
            {key=91,frame=0,x=10.25,y=1.25,size_x=2,melee_range=0}},
    }
end
local function project(s) return projection_fixture({},s) end
local function same(a,b)
    assert(type(a)==type(b))
    if type(a)~="table" then assert(a==b); return end
    for k,v in pairs(a) do same(v,b[k]) end
    for k in pairs(b) do assert(a[k]~=nil) end
end
local function rejects(s) assert(not pcall(project,s), "malformed projection accepted") end

local original=project(spec())
assert(original.frame==42 and original.player_id==7 and original.level==2)
assert(original.candidates[1].supported and not original.candidates[1].contacts[1].in_range)
assert(original.candidates[1].contacts[2].in_range)
do
    local timed=spec()
    timed.max_ms=16
    same(original,project(timed))
    timed.max_ms=nil
    same(original,project(timed))
    for _,budget in ipairs({0,0.0001}) do
        timed.max_ms=budget
        local result,reason=project(timed)
        assert(result==nil and reason=="budget")
    end
    for _,bad in ipairs({false,"1",{},-0.1,16.01,math.huge,-math.huge,0/0}) do
        timed.max_ms=bad
        rejects(timed)
    end
    timed.max_ms=0
    timed.attacks[2].source_commit_frames="2"
    rejects(timed) -- A zero budget still validates unused metadata.
end
local s=spec()
for _,attack in ipairs(s.attacks) do
    attack.source_path={}; attack.source_pace=0; attack.source_commit_frames=0
end
same(original,project(s))
for _,attack in ipairs(s.attacks) do attack.source_pace=100; attack.source_commit_frames=75 end
same(original,project(s)) -- inactive metadata changes no stationary result or cell count

local function attack(key,frame,x,hold)
    return {key=key,frame=frame,x=x,y=1.25,size_x=2,melee_range=0,
        source_path={{x=20.25,y=1.25}},source_pace=25,source_commit_frames=hold}
end
s=spec()
s.candidates={s.candidates[1]}
s.attacks={attack(77,5,.25),attack(78,4,.25),attack(79,6,10.25),attack(80,5,10.25),
    attack(81,7,.25,2),attack(82,6,.25,2)}
local moving=project(s)
assert(moving.candidates[1].supported and moving.candidates[1].key==10)
local expected={true,false,false,true,true,false}
for i,contact in ipairs(moving.candidates[1].contacts) do
    assert(contact.key==s.attacks[i].key and contact.frame==s.attacks[i].frame)
    assert(contact.in_range==expected[i] and contact.x==10.25 and contact.y==1.25)
end
-- Source begins in the fixture's occupied (0,1) cell; only static collision applies.
assert(moving.cell_checks>original.candidates[1].cell_checks)
s.attacks[1].source_path[1].x=999; s.attacks[1].source_pace=0; s.attacks={}
collectgarbage("collect")
assert(moving.candidates[1].contacts[1].key==77 and moving.candidates[1].contacts[1].in_range)

for _,bad in ipairs({false,1,"path",function() end,{[2]={x=1,y=1}},
    {[1]={x=1,y=1},[3]={x=2,y=1}}, {[0]={x=1,y=1}}, {[1.5]={x=1,y=1}}, {extra={x=1,y=1}}}) do
    s=spec(); s.attacks[1].source_path=bad; s.attacks[1].source_pace=25; rejects(s)
end
for _,pace in ipairs({false,"25",-1,-1/math.huge,math.huge,0/0}) do
    for _,path in ipairs({{},{{x=1,y=1}}}) do
        s=spec(); s.attacks[1].source_path=path; s.attacks[1].source_pace=pace; rejects(s)
    end
end
for _,pace in ipairs({0,false,"0"}) do
    s=spec(); s.attacks[1].source_path={{x=1,y=1}}; s.attacks[1].source_pace=pace; rejects(s)
end
s=spec(); s.attacks[1].source_path={{x=1,y=1}}; rejects(s) -- omitted moving pace defaults to invalid zero
for _,hold in ipairs({-1,76,.5,math.huge,0/0,false,"2"}) do
    s=spec(); s.attacks[1].source_commit_frames=hold; rejects(s) -- empty/omitted path does not hide invalid metadata
end
for _,point in ipairs({false,{x="1",y=1},{x=0},{x=math.huge,y=1},{x=0,y=0/0},{x=2147483648,y=1}}) do
    s=spec(); s.attacks[1].source_path={{x=1,y=1},point}
    s.attacks[1].source_pace=25; s.attacks[1].source_commit_frames=75; s.attacks[1].frame=0
    rejects(s) -- even a held, unused tail is validated
end
s=spec(); s.attacks[1].source_path={}; s.attacks[1].source_pace=25
for i=1,128 do s.attacks[1].source_path[i]={x=.25,y=1.25} end
assert(project(s).candidates[1].supported)
s.attacks[1].source_path[129]={x=.25,y=1.25}; rejects(s)

local function source_case(frame,y,pace,hold)
    local scenario=spec()
    scenario.candidates={scenario.candidates[1]}
    scenario.attacks[2]={key=92,frame=frame,x=.25,y=y,size_x=2,melee_range=254,
        source_path={{x=30.25,y=y}},source_pace=pace,source_commit_frames=hold}
    return scenario
end
s=source_case(1,.25,100)
local blocked=project(s).candidates[1]
assert(not blocked.supported and blocked.reason=="static_blocked" and #blocked.contacts==0)
assert(blocked.end_x==10.25 and blocked.end_y==1.25 and blocked.distance==0)
s=source_case(1,.25,25)
assert(project(s).candidates[1].supported) -- only event prefix, despite longer horizon and bad tail
s.attacks[2].frame=2
assert(project(s).candidates[1].reason=="static_blocked")
s.attacks[2].source_commit_frames=1
assert(project(s).candidates[1].supported)
s=source_case(7,3.25,100)
local outside=project(s).candidates[1]
assert(not outside.supported and outside.reason=="outside_window" and #outside.contacts==0)

s=spec()
s.missiles={}
same(original,project(s))
s.missiles={{key=120,poses={{x=13.25,y=1.25},{x=12.25,y=1.25},{x=11.25,y=1.25}}},
    {key=119,poses={{x=11.25,y=1.25}}}}
s.candidates[3]={key=12,path={{x=30.25,y=1.25}},commit_frames=0}
s.horizon_frames=15
local relative=project(s)
assert(relative.missile_comparisons==8 and relative.candidates[1].missile_comparisons==4)
assert(not relative.candidates[3].supported and #relative.candidates[3].missiles==0)
local stay,delay=relative.candidates[1].missiles,relative.candidates[2].missiles
assert(stay[1].key==120 and stay[1].observed_frames==3 and stay[1].first_coincident_frame==nil)
assert(stay[1].closest_frame==3 and stay[1].closest_distance_squared==1)
assert(stay[2].key==119 and stay[2].observed_frames==1 and stay[2].closest_frame==1)
assert(delay[1].first_coincident_frame==3 and delay[1].closest_distance_squared==0)
s.missiles[1].poses[3].x=99
collectgarbage('collect')
assert(delay[1].closest_distance_squared==0)
for _,bad in ipairs({false,{{key=1,poses={}}},{{key=1,poses={{x=0,y=0},{x=1,y=math.huge}}}},
    {{key=1,poses={[2]={x=0,y=0}}}},{{key=1,poses={{x=0,y=0}}},{key=1,poses={{x=1,y=1}}}}}) do
    s=spec(); s.horizon_frames=0; s.attacks={}; s.missiles=bad; rejects(s)
end

do
    s=spec(); s.attacks={}; s.horizon_frames=2; s.candidates[2].commit_frames=0
    s.missiles={{key=120,poses={{x=12.25,y=1.25,crossed_cells={{x=12,y=1}}},
        {x=12.4,y=1.25,crossed_cells={}}}}, {key=121,poses={{x=18,y=1}}}}
    local result=project(s)
    local stay, moving=result.candidates[1],result.candidates[2]
    assert(result.crossed_cell_tests==4 and stay.crossed_cell_tests==2 and moving.crossed_cell_tests==2)
    assert(stay.missiles[1].crossed_cell_frames==2 and stay.missiles[2].crossed_cell_frames==nil)
    assert(stay.missiles[1].first_overlap_after_player_update==nil)
    assert(moving.missiles[1].first_overlap_before_player_update==nil
        and moving.missiles[1].first_overlap_after_player_update==1)
    s.missiles[1].poses[1].crossed_cells[1].x=0
    collectgarbage('collect')
    assert(moving.missiles[1].first_overlap_after_player_update==1)
    s.horizon_frames=0
    result=project(s)
    assert(result.crossed_cell_tests==0 and result.candidates[1].missiles[1].crossed_cell_frames==0)
    for _,bad in ipairs({false,{{x=-1,y=0}},{{x=65536,y=0}},{{x=1.5,y=0}},
        {{x='1',y=0}},{[2]={x=1,y=0}}}) do
        s.missiles[1].poses[2].crossed_cells=bad
        rejects(s)
    end
    s.missiles[1].poses[2].crossed_cells=nil
    rejects(s)
end

do
    local function direct()
        local scenario=spec()
        scenario.horizon_frames=3
        scenario.candidates[1]={key=10,poses={{x=11.125,y=1.25},{x=11.125,y=2.5},{x=11.625,y=2.75}}}
        scenario.attacks[1].frame=3
        scenario.attacks[3]={key=92,frame=1,x=11.125,y=1.25,size_x=2,melee_range=0}
        scenario.missiles={
            {key=120,poses={{x=12.25,y=1.25,crossed_cells={{x=12,y=1}}},
                {x=12.25,y=2.5,crossed_cells={{x=11,y=0}}}}},
            {key=121,poses={{x=11.125,y=1.25},{x=11.125,y=2.5}}},
        }
        return scenario
    end
    s=direct()
    local result=project(s)
    local supplied,held=result.candidates[1],result.candidates[2]
    assert(supplied.supported and supplied.key==10 and supplied.end_x==11.625 and supplied.end_y==2.75)
    assert(math.abs(supplied.distance-(.875+1.25+math.sqrt(.3125)))<1e-12 and supplied.cell_checks==3)
    local last,first,middle=unpack(supplied.contacts)
    assert(first.frame==0 and first.x==10.25 and first.y==1.25)
    assert(middle.frame==1 and middle.x==11.125 and middle.y==1.25)
    assert(last.frame==3 and last.x==11.625 and last.y==2.75)
    assert(held.supported and held.key==11 and held.end_x==11.25 and held.end_y==1.25 and held.distance==1)
    local hazard=supplied.missiles[1]
    assert(hazard.crossed_cell_frames==2 and hazard.first_coincident_frame==nil)
    assert(hazard.first_overlap_before_player_update==2 and hazard.first_overlap_after_player_update==1)
    assert(supplied.crossed_cell_tests==4 and supplied.missiles[2].closest_distance_squared==0)
    s.candidates[1].path={}; s.candidates[1].commit_frames=0
    same(result,project(s))
    s.candidates[1].poses[3].x=99
    collectgarbage('collect')
    assert(supplied.end_x==11.625 and hazard.first_overlap_after_player_update==1)

    s=direct(); s.horizon_frames=0; s.attacks={}; s.candidates[1].poses={}
    supplied=project(s).candidates[1]
    assert(supplied.supported and supplied.end_x==10.25 and supplied.end_y==1.25 and supplied.distance==0)
    assert(supplied.cell_checks==1 and supplied.missile_comparisons==0)
    s.candidates[1].path={{x=10.25,y=1.25}}
    rejects(s) -- Explicit empty evidence still excludes a nonempty path.
    s.candidates[1].poses=nil; s.candidates[1].commit_frames=0
    assert(project(s).candidates[1].supported)
    s.candidates[1].commit_frames=nil; rejects(s) -- Legacy route metadata remains required.
    s.candidates[1].commit_frames=0; s.candidates[1].path=nil; rejects(s)

    for _,bad in ipairs({false,'poses',{},{[2]={x=1,y=1}},{{x=11,y=1}},
        {{x=11,y=1},{x=11,y=1},{x="11",y=1}},{{x=11,y=1},{x=11,y=1},{x=11,y=math.huge}}}) do
        s=direct(); s.candidates[1].poses=bad; rejects(s)
    end
    for _,bad in ipairs({{path=false},{path={{x=11,y=1}}},{commit_frames=1},{commit_frames=false},
        {commit_frames="0"},{commit_frames=.5}}) do
        s=direct()
        for k,v in pairs(bad) do s.candidates[1][k]=v end
        rejects(s)
    end
    s=direct(); s.pace=false; rejects(s) -- Shared pace still validates.
    s=direct(); s.horizon_frames=16; s.candidates[1].poses={}
    for i=1,16 do s.candidates[1].poses[i]={x=10.25,y=1.25} end
    supplied=project(s).candidates[1]
    assert(supplied.supported and supplied.distance==0 and supplied.cell_checks==1)
    s.candidates[1].poses[17]={x=10.25,y=1.25}; s.horizon_frames=17
    rejects(s)

    local function collision(x,y,why)
        local scenario=spec()
        scenario.horizon_frames=1
        scenario.start={x=.25,y=.25,size_x=2}
        scenario.candidates={{key=10,poses={{x=x,y=y}}}}
        scenario.attacks={scenario.attacks[2]}
        local row=project(scenario).candidates[1]
        assert(not row.supported and row.reason==why and #row.contacts==0)
        assert(row.end_x==.25 and row.end_y==.25 and row.distance==0)
    end
    collision(3.25,.25,'static_blocked')
    collision(1.25,1.25,'occupied') -- Conservative diagonal side check.
    collision(-.25,.25,'outside_window')
end

do
  package.path='scripts/?.lua;'..package.path
  local forecast=require 'lib.combat_forecast'
  local me={x=10.25,y=1.25,id=7,area=2,alive=true,in_town=false,can_act=true,size_x=2,
    difficulty=0,life=10,max_life=10}
  charon={frame=function() return 42 end,game_id=function() return 9 end}
  game={cast_animation=function() return {client_passes=2} end,
    missile_collision=function(id,frames)
      assert(frames==16 and (id==199 or id==200))
      return {id=id,area=2,frame=id==199 and 41 or 42,game_id=9,owner_type=1,owner=88}, {},
        {conditional=true,steps={{x=10.25,y=1.25,area=2,frame_offset=1,crossed_cells={{x=11,y=1}}},
          {x=12.25,y=1.25,area=2,frame_offset=2,crossed_cells={}},
          {x=13.25,y=1.25,area=5,frame_offset=3,crossed_cells={{x=13,y=1}}}}}
    end}
  local sample={class_id=195,hostile=true,owner=88}
  local missiles,seen=forecast.missile_prefixes(me,{[199]=sample,[200]=sample,[201]={class_id=195,owner=88}})
  assert(seen==2 and #missiles==1 and missiles[1].key==200 and #missiles[1].poses==2)
  map={arrival_field=function()
    return {project=projection_fixture,close=function() end}
  end}
  local leg={path={{x=15.25,y=1.25}},travel_seconds=0.2,capture_frame=42,player_id=me.id,
    area=me.area,anchor_x=10,anchor_y=1}
  local offered={{name='cast',skill={id=38}},{name='escape',spot=leg},{name='wait'}}
  local result=forecast.evaluate(me,{},offered,25,{cast=1,escape=2},missiles)
  assert(result.supported and not result.complete and result.scope=='conditional_missile_geometry')
  assert(result.missile_comparisons==6 and result.risk_ms==0)
  assert(result.crossed_cell_tests==6 and result.commitment.delayed.missiles[1].crossed_cell_frames==2)
  local hold=result.candidates[3]
  local immediate,delayed=result.commitment.immediate,result.commitment.delayed
  assert(hold.missiles[1].first_coincident_frame==1 and hold.missiles[1].observed_frames==2 and hold.mean_life==nil)
  assert(immediate.missiles[1].first_coincident_frame==2 and delayed.missiles[1].first_coincident_frame==1)
  assert(immediate.death_upper==nil and delayed.life_lower==nil,'geometry alone carries no damage estimate')

  local route={frame=42,game_id=9,player_id=me.id,area=me.area,x=me.x,y=me.y,points={{x=14,y=1}}}
  game.player_path=function(frames)
    assert(frames==16)
    return route,{conditional=true,status='path_end',steps={{x=12.25,y=1.25},{x=13.25,y=1.25}}}
  end
  local threat={{key=200,poses={{x=13.5,y=1.5,crossed_cells={{x=13,y=1}}},
    {x=13.45,y=1.5,crossed_cells={}}}}}
  result=forecast.compare_active_path(me,25,threat)
  assert(result.supported and result.horizon_frames==2 and result.exact.supported and result.nominal.supported)
  assert(result.exact.end_x==13.25 and result.exact.missiles[1].first_overlap_after_player_update==1)
  assert(result.nominal.missiles[1].first_overlap_after_player_update==nil)
  assert(result.hold.missiles[1].first_overlap_after_player_update==nil and result.crossed_cell_tests==6)
  route.frame=41
  assert(forecast.compare_active_path(me,25,threat).reason=='stale_player_path')

  route.frame=42
  local now,captures,projections,closed=0,0,0,0
  local player_path=game.player_path
  charon.wall=function() return now end
  game.player_path=function(frames)
    now=now+1
    return player_path(frames)
  end
  local mode='refuse'
  map.arrival_field=function()
    captures,now=captures+1,now+2
    return {close=function() closed=closed+1; if mode=='late' then now=now+2 end end,
      project=function(handle,spec)
        projections=projections+1
        assert(spec.max_ms==2)
        if mode=='refuse' then return nil,'budget' end
        spec.max_ms=nil
        return projection_fixture(handle,spec)
      end}
  end
  assert(forecast.compare_active_path(me,25,threat,'16').reason=='invalid_budget')
  assert(forecast.compare_active_path(me,25,threat,0).reason=='budget' and now==0)
  assert(forecast.compare_active_path(me,25,threat,3).reason=='budget')
  assert(captures==1 and projections==0 and closed==1)
  assert(forecast.compare_active_path(me,25,threat,5).reason=='budget')
  assert(projections==1 and closed==2)
  mode='late'
  assert(forecast.compare_active_path(me,25,threat,5).reason=='budget' and closed==3)
  mode='allowed'
  assert(forecast.compare_active_path(me,25,threat,5).supported and closed==4)
end

print("projection shared parser/conversion checks passed")
