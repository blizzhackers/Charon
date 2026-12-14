-- The production safe-spot Lua methods with synthetic client state and grid slots.
local function context(frame, change)
  change = change or {}
  set_context(change.game or 8, change.revision or 12, change.player or 77, frame,
    change.area or 2, change.x or 0, change.y or 0, change.leaving or false)
end
local function unavailable(expected, ...)
  assert(select('#',...)==2)
  local value, reason = ...
  assert(value==nil and reason==expected,tostring(reason))
end
local function elapsed(n)
  assert(type(n)=='number' and n>=0 and n<math.huge)
end
local function begin(options)
  local job, setup, prepare = begin_safe_spot(options)
  assert(type(job)=='userdata' and getmetatable(job)=='padded tactical search job')
  elapsed(setup); elapsed(prepare)
  assert(setup>=prepare)
  return job
end
local function step(job, budget, status, work, ...)
  local got, used, ms = job:step(budget,...)
  assert(got==status and (work==nil or used==work), tostring(got)..' '..tostring(used))
  assert(used>=0 and used<=budget)
  elapsed(ms)
  return used, ms
end
local function equal(a,b)
  for k,v in pairs(a) do
    if type(v)=='table' then equal(v,b[k]) else assert(v==b[k],tostring(k)) end
  end
  for k in pairs(b) do assert(a[k]~=nil,tostring(k)) end
end

do -- Endpoint admission uses native coordinate truncation and a live cross.
  context(100)
  set_grid('cold')
  local before=counts()
  for _=1,4 do assert(coordinate_endpoint_clear(7840.5,8040.5)==false) end
  assert(coordinate_endpoint_clear(7841.5,8041.5)==true) -- own departing presence is removed
  assert(select('#',coordinate_endpoint_clear(7841.5,8041.5,true))==1)
  assert(select('#',coordinate_endpoint_clear(7840.5,8040.5,true))==1) -- adjacent, no proper prefix
  unavailable('footprint_unavailable',coordinate_endpoint_clear(7843.5,8040.5)) -- missing flank
  unavailable('footprint_unavailable',coordinate_endpoint_clear(7843.5,8040.5,true))
  assert(coordinate_endpoint_clear(7838.5,8040.5)==false) -- observed blocker despite another missing flank
  unavailable('footprint_unavailable',coordinate_endpoint_clear(65535,0)) -- valid coordinate outside scope
  for _,bad in ipairs{-0.5,65535.5,math.huge,-math.huge,0/0,'7840',false} do
    assert(not pcall(coordinate_endpoint_clear,bad,8040))
    assert(not pcall(coordinate_endpoint_clear,7840,bad))
  end
  assert(not pcall(coordinate_endpoint_clear,7840))
  assert(not pcall(coordinate_endpoint_clear,7840,8040,1))
  for _,case in ipairs{{7834,8171,8174,8173},{4883,5000,4998,4999}} do
    local x,start_y,blocked_y,prefix_y=unpack(case)
    context(100,{x=x,y=start_y})
    assert(select('#',coordinate_endpoint_clear(x+0.5,blocked_y+0.5))==1)
    assert(select('#',coordinate_endpoint_clear(x+0.5,blocked_y+0.5,false))==1)
    local clear, px, py=coordinate_endpoint_clear(x+0.5,blocked_y+0.5,true)
    assert(clear==false and px==x and py==prefix_y)
  end
  context(100,{area=0})
  unavailable('footprint_unavailable',coordinate_endpoint_clear(7840,8040))
  context(100,{leaving=true})
  unavailable('footprint_unavailable',coordinate_endpoint_clear(7840,8040))
  assert(counts()==before)
end

do
  context(100,{leaving=true})
  set_grid('cold')
  local captures, reads = counts()
  local forward = {x=-2.5,y=0.25,to_x=3.5,to_y=0.25,share=0}
  local reverse = {x=3.5,y=0.25,to_x=-2.5,to_y=0.25,share=1}
  local still = {x=0.25,y=0.25,to_x=0.25,to_y=0.25}
  assert(missile_exposure({},-65535,65535)==0)
  assert(missile_exposure({still},0.25,0.25)==0)
  assert(missile_exposure({forward,reverse},0.25,0.25)==4)
  assert(missile_exposure({forward,reverse},0.75,0.625)==3)
  assert(missile_exposure({forward},-3.25,0.25)==0)
  assert(missile_exposure({reverse},-3.25,0.25)==1)
  assert(missile_exposure({forward},0.5,-2.75,0.5,3.25,6)==2)
  assert(missile_exposure({forward},0.5,-2.75,0.5,0.25,12)==2)
  assert(missile_exposure({forward},0.5,-2.75,0.5,0.25,0)==0)
  assert(missile_exposure({still},0.5,-2.75,0.5,3.25,6)==0)
  assert(missile_loss({forward,reverse},0.25,0.25)==1)
  assert(missile_loss({forward,reverse},0.75,0.625)==0.75)
  assert(missile_loss({forward},0.5,-2.75,0.5,3.25,6)==0)
  assert(missile_loss({reverse},0.5,-2.75,0.5,3.25,6)==1)
  assert(missile_loss({reverse,reverse},0.5,-2.75,0.5,0.25,12)==2)
  assert(missile_loss({still},0.5,-2.75,0.5,3.25,6)==0)
  local choices={{x=.5,y=3.25},{x=.5,y=.25},{x=.5,y=-2.75}}
  local costs=missile_losses({reverse},.5,-2.75,6,choices)
  assert(#costs==3 and costs[1]==1 and costs[2]==1 and costs[3]==0)
  local late={x=3.5,y=.25,to_x=-2.5,to_y=.25,share=.75,release_fraction=.75}
  costs=missile_losses({reverse,late},.5,-2.75,6,choices)
  assert(costs[1]==1 and costs[2]==1.75 and costs[3]==0)
  -- An aimed spell follows her to the cell she occupies at release. A
  -- short dodge that ends before the release cannot clear the new ray.
  local spit={x=2.5,y=10.5,to_x=18.5,to_y=10.5,share=.5,release_fraction=.5}
  local steps={{x=10.5,y=10.5},{x=10.5,y=13.5},{x=10.5,y=18.5}}
  local fixed=missile_losses({spit},10.5,10.5,8,steps)
  assert(fixed[1]==.5 and fixed[2]==0 and fixed[3]==0)
  spit.aim_at_release=true
  local aimed=missile_losses({spit},10.5,10.5,8,steps)
  assert(aimed[1]==.5 and math.abs(aimed[2]-.5)<1e-9 and aimed[3]==0)
  -- Keep per-lane choices independent. Do not read through a metatable.
  local ordinary=setmetatable({x=spit.x,y=spit.y,to_x=spit.to_x,to_y=spit.to_y,
    share=.5,release_fraction=.5},{__index={aim_at_release=true}})
  local both=missile_losses({ordinary,spit},10.5,10.5,8,steps)
  assert(both[1]==1 and math.abs(both[2]-.5)<1e-9 and both[3]==0)
  for _,invalid in ipairs{0,'true',{}} do
    spit.aim_at_release=invalid
    assert(not pcall(missile_losses,{spit},10.5,10.5,8,steps))
  end
  assert(#missile_losses({},0,0,0,{})==0)
  for _,invalid in ipairs{-.1,1,'0',0/0,math.huge} do
    late.release_fraction=invalid
    assert(not pcall(missile_losses,{late},.5,-2.75,6,choices))
  end
  local too_many={}
  for i=1,65 do too_many[i]=choices[1] end
  for _,invalid in ipairs{false,{{x=1}},{{x='1',y=1}},{{x=1,y=0/0}},{[2]=choices[1]},too_many} do
    assert(not pcall(missile_losses,{reverse},.5,-2.75,6,invalid))
  end
  assert(not pcall(missile_losses,{reverse},.5,-2.75,-1,choices))
  assert(not pcall(missile_loss,{forward},0,0,1,1,-1))
  assert(not pcall(missile_exposure,{forward},0,0,1,1))
  assert(not pcall(missile_exposure,{forward},0,0,1,1,-1))
  assert(not pcall(missile_exposure,{forward},0,0,1,0/0,2))
  local many = {}
  for i=1,64 do many[i]=forward end
  assert(missile_exposure(many,0.25,0.25)==128)
  many[65]=forward
  for _, bad in ipairs{false, {false}, {{x=1,y=2,to_x=3}},
      {{x=0/0,y=2,to_x=3,to_y=4}}, {{x=1,y=2,to_x=3,to_y=math.huge}},
      {{x=1,y=2,to_x=-65536,to_y=4}}, {{x=1,y=2,to_x=3,to_y=4,share=1.1}},
      {{x=1,y=2,to_x=3,to_y=4,share=0/0}}, many} do
    assert(not pcall(missile_exposure,bad,0,0))
    assert(not pcall(missile_loss,bad,0,0))
  end
  for _, bad in ipairs{false, '0.5', 0/0, math.huge, -math.huge, -65535.5, 65535.5} do
    assert(not pcall(missile_exposure,{},bad,0))
    assert(not pcall(missile_exposure,{},0,bad))
  end
  assert(not pcall(missile_exposure,{},0))
  local after, occupied = counts()
  assert(after==captures and occupied==reads)
end

context(100)
for _, kind in ipairs{'cold','exact','other','merged','old'} do
  set_grid(kind)
  unavailable('grid_cold',begin_safe_spot{})
end
set_grid('warm')
local requested = counts()
for _, options in ipairs{false, {radius=0}, {radius=math.huge}, {stride=0/0}, {risk=1},
    {clearance=255}, {occupied=math.huge}, {lead='2'}, {target=true},
    {target={x=65536}}, {target={y=0/0}}, {target={x='2'}}, {heading={x=0}},
    {threats=false}, {threats={[2]={x=4,y=0}}}, {threats={true}},
    {threats={{x=math.huge}}}, {threats={{weight=-1}}}, {threats={{rate=-1}}},
    {missiles={{x=0,y=1,to_x=1}}}, {hazards={{x=0,y=0,size=4}}},
    {targets={[4]={x=2,y=0}}}, {targets={{x=1,y=0,life=-1}}},
    {risk=true,volley={damage=10},targets={{x=2,y=0,life=10}}}} do
  assert(not pcall(begin_safe_spot,options))
end
assert(counts()==requested,'malformed input must fail before native acquisition')

local options = {radius=5,risk=true,occupied=1,clearance=1,heading={x=1,y=0},heading_weight=1,
  target={x=4.25,y=2.5}, threats={{x=-1,y=0,rate=0.1}},
  missiles={{x=-3,y=0.5,to_x=5,to_y=0.5,share=0.1}},hazards={{x=-1,y=0,size=1,rate=0.1}}}
local expected=safe_spot(options)
assert(expected.found and #expected.path>0 and expected.game_id==nil)
assert(missile_exposure(options.missiles,0.5,0.5)==expected.missile_here)
assert(missile_exposure(options.missiles,expected.x+0.5,expected.y+0.5)==expected.missile_there)
local job=begin(options)
local _, occupancy = counts()
assert(occupancy>0)
unavailable('busy',begin_safe_spot(options))
unavailable('running',job:result())
for _, budget in ipairs{-1,1.25,65537,'256',math.huge,0/0,false,{}} do
  assert(not pcall(job.step,job,budget))
end
assert(not pcall(job.step,job) and not pcall(job.close,newproxy(true)))
step(job,0,'running',0)
local baseline_work=step(job,1,'running',1)
step(job,65536,'running',0)
set_grid('cold')
assert(select(3,counts()),'the job owns the evicted grid snapshot')
context(101,{x=3,y=-2})
baseline_work=baseline_work+step(job,65536,'complete')
assert(baseline_work>256)
step(job,65536,'complete',0)
local result, prepare, serialize = job:result()
elapsed(prepare); elapsed(serialize)
assert(result.game_id==8 and result.player_id==77 and result.area==2 and result.capture_frame==100)
assert(result.anchor_x==0 and result.anchor_y==0,'same-area movement preserves the captured anchor')
for _, key in ipairs{'game_id','player_id','area','capture_frame','anchor_x','anchor_y'} do result[key]=nil end
equal(result,expected)
assert(select(2,counts())==occupancy,'stepping and serialization must not query occupancy')
unavailable('busy',begin_safe_spot{})
assert(select('#',job:close())==0)
job:close()
assert(not select(3,counts()))
unavailable('closed',job:result())
step(job,1,'closed',0)

set_grid('trapped')
local same_frame=begin{radius=2}
job=nil; collectgarbage('collect') -- a previously closed handle must not release the new slot
unavailable('busy',begin_safe_spot{})
step(same_frame,65536,'running',0)
context(102,{x=3,y=-2})
assert(step(same_frame,65536,'complete')>0)
local no_spot=same_frame:result()
assert(no_spot.found==false and no_spot.x==nil and no_spot.risk_here==nil and #no_spot.path==0)
local sync_no=safe_spot{radius='2'}
assert(sync_no.found==false and sync_no.game_id==nil and #sync_no.path==0)
same_frame:close()

for _, change in ipairs{{revision=13},{player=78},{game=9},{area=3},{leaving=true}} do
  context(103)
  set_grid('warm')
  local stale=begin{radius=2}
  context(104,change)
  step(stale,65536,'stale',0)
  context(105)
  unavailable('stale',stale:result())
  step(stale,0,'stale',0)
  stale:close()
end

context(106)
set_grid('warm')
local publication=begin{radius=2}
assert(step(publication,65536,'complete')>0)
invalidate_on_check(2)
unavailable('stale',publication:result()) -- after freeze and table serialization
publication:close()

context(107)
set_grid('warm')
local trade=safe_spot{radius=2,risk=1,volley={damage=10,range=5},
  targets={{x=2,y=0,life=10}}}
assert(trade.traded and type(trade.won)=='boolean' and type(trade.trade_here)=='number' and trade.game_id==nil)
local collected=begin{radius=2}
set_grid('cold')
assert(select(3,counts()))
collected=nil
collectgarbage('collect')
assert(not select(3,counts()))
unavailable('grid_cold',begin_safe_spot{})

do
  local function cell(x,y) return {x=x,y=y} end
  local opts={risk=true,clearance=1,radius=2}
  local path={cell(0,-1),cell(0,-2),cell(0,-3),cell(0,-4)}
  context(108)
  for _, kind in ipairs{'cold','exact','other','merged','old'} do
    set_grid(kind)
    unavailable('grid_cold',evaluate_safe_leg(opts,path))
  end
  set_grid('warm')
  local before=counts()
  for _, bad in ipairs{false,{}, {[2]=cell(0,-1)}, {cell(0,0.5)}, {{y=-1}}, {{x='0',y=-1}},
      {cell(0,-65536)}, {cell(0,0/0)}, {cell(0,-1),cell(0,-2),cell(0,-3),cell(0,-4),cell(0,-5)}} do
    assert(not pcall(evaluate_safe_leg,opts,bad))
  end
  assert(not pcall(evaluate_safe_leg,{risk=false,clearance=1},path))
  assert(not pcall(evaluate_safe_leg,{risk=true,clearance=2},path))
  assert(not pcall(evaluate_safe_leg,{risk=true,clearance=1,occupied=-1},path))
  assert(not pcall(evaluate_safe_leg,{risk=true,clearance=1,coordinate_footprint=1},path))
  unavailable('footprint_unavailable',begin_safe_spot{coordinate_footprint=true})
  assert(not pcall(evaluate_safe_leg,{risk=true,clearance=1,volley={damage=1},targets={{x=1,y=1,life=1}}},path))
  assert(counts()==before)
  unavailable('risk_unavailable',evaluate_safe_leg({risk=true,clearance=1,occupied=0,
    threats={{x=0.5,y=0.5,rate=1e308}}},path))
  unavailable('not_adjacent',evaluate_safe_leg(opts,{cell(0,-2)}))
  unavailable('anchor_in_path',evaluate_safe_leg(opts,{cell(0,-1),cell(0,0)}))
  unavailable('blocked',evaluate_safe_leg(opts,{cell(1,1)})) -- live blocked diagonal side, destination open

  local active=begin(opts)
  local _, reads = counts()
  local leg=evaluate_safe_leg(opts,path)
  assert(leg.found and leg.x==0 and leg.y==-4 and #leg.path==4 and leg.open_sectors==nil)
  assert(leg.coordinate_footprint==nil)
  equal(leg.path,path)
  assert(leg.distance==4 and leg.travel_seconds==4/14 and leg.loss_there==0 and leg.risk_here==0 and leg.risk_there==0)
  assert(leg.game_id==8 and leg.player_id==77 and leg.area==2 and leg.capture_frame==108)
  assert(leg.anchor_x==0 and leg.anchor_y==0 and select(2,counts())-reads==4)
  step(active,1,'running',1)
  assert(evaluate_safe_leg(opts,path).distance==4)
  step(active,1,'running',0)
  active:close()

  local changed={risk=true,clearance=1,missiles={{x=0.5,y=1.5,to_x=0.5,to_y=-6.5,share=0.2}}}
  local exposed=evaluate_safe_leg(changed,path)
  assert(exposed.found and exposed.loss_there>leg.loss_there and exposed.missile_there>0)
  changed.hazards={{x=0.5,y=-2.5,size=1,rate=0.1}}
  unavailable('hazard',evaluate_safe_leg(changed,path))
  changed.hazards[1].y=0.5
  unavailable('hazard',evaluate_safe_leg(changed,path))
  context(109,{x=-4})
  unavailable('not_adjacent',evaluate_safe_leg(opts,path))
  context(110,{area=0})
  unavailable('identity_unavailable',evaluate_safe_leg(opts,path))
  context(111,{leaving=true})
  unavailable('not_in_game',evaluate_safe_leg(opts,path))
  context(112)
  invalidate_on_check(1)
  unavailable('stale',evaluate_safe_leg(opts,path))
  set_grid('cold')
  assert(not select(3,counts()),'a returned leg holds no grid snapshot')
end

do -- A deterministic clock places the deadline before or inside the search.
  context(113)
  set_grid('warm')
  local timed=begin(options)
  for _, ms in ipairs{-0.01,16.01,math.huge,-math.huge,0/0,'1',false,{}} do
    assert(not pcall(timed.step,timed,65536,ms))
  end
  step(timed,65536,'running',0,0)
  step(timed,0,'running',0,16)
  set_clock(0,125) -- Current() consumes the whole allowance before the first quantum.
  local _, spent=step(timed,65536,'running',0,0.125)
  assert(spent==0.125)
  unavailable('running',timed:result())
  set_clock(125,0) -- The deadline is reached by the check after the first quantum.
  local total=step(timed,65536,'running',256,0.25)
  set_clock(0,0)
  step(timed,65536,'running',0,nil) -- The successful timed step claimed the frame.

  local frame=114
  context(frame)
  local requested=math.min(300,baseline_work-total-1)
  assert(requested>0)
  total=total+step(timed,requested,'running',requested,16)
  for _=1,100 do
    frame=frame+1
    context(frame)
    local status, used=timed:step(33,16)
    assert(used>0 and used<=33)
    total=total+used
    if status=='complete' then break end
    assert(status=='running')
  end
  assert(total==baseline_work,'timed chunks must charge the same total work as the original step')
  local actual=assert(timed:result())
  for _, key in ipairs{'game_id','player_id','area','capture_frame','anchor_x','anchor_y'} do actual[key]=nil end
  equal(actual,expected)
  timed:close()

  context(frame+1)
  local stale=begin(options)
  context(frame+2,{revision=13})
  step(stale,65536,'stale',0,0)
  context(frame+2)
  step(stale,65536,'stale',0,16)
  stale:close()
  local fresh=begin(options)
  step(fresh,1,'running',1,nil)
  fresh:close()
end

do
  context(1000)
  set_grid('warm')
  local captures, reads = counts()
  for _, bad in ipairs{false, {}, {x=1.5}, {x='1.5',y=0.5}, {x=1.5,y=math.huge},
      {x=0/0,y=0.5}, {x=65536,y=0.5}, {x=1.5,y=-65536}} do
    assert(not pcall(safe_spot,{progress_goal=bad}))
    assert(not pcall(begin_safe_spot,{progress_goal=bad}))
  end
  local goal={x=-0.5,y=0.5}
  local ambiguous={progress_goal=goal,heading={x=0,y=0}}
  assert(not pcall(safe_spot,ambiguous) and not pcall(begin_safe_spot,ambiguous))
  assert(not pcall(safe_spot,{progress_goal=goal,risk=true,volley={damage=10},targets={{x=2,y=0,life=10}}}))
  assert(counts()==captures and select(2,counts())==reads)

  local options={radius=4,clearance=1,progress_goal=goal,heading_weight=1}
  local expected=safe_spot(options)
  assert(expected.found and expected.x==-1 and expected.y==0)
  local job=begin(options)
  step(job,1,'running',1)
  goal.x=3.5
  context(1001)
  step(job,65536,'complete')
  local actual=assert(job:result())
  for _,key in ipairs{'game_id','player_id','area','capture_frame','anchor_x','anchor_y'} do actual[key]=nil end
  equal(actual,expected)
  job:close()
end

do
  local anchor={x=10,y=10}
  context(1002,anchor)
  set_grid('cold')
  local options={x=20,y=10,pace=10,detour_s=0.6,horizon_s=0.5,disks={},max_ms=2}
  local direct=assert(passage(options))
  assert(direct.direct and direct.x==20 and direct.y==10 and direct.extra_s==0)
  assert(direct.game_id==8 and direct.area==2 and direct.player_id==77 and direct.capture_frame==1002)
  assert(direct.anchor_x==10 and direct.anchor_y==10 and direct.start_x==10.75 and direct.start_y==10.5)
  assert(direct.seconds==0.975 and direct.reads==10 and direct.work>=direct.reads)
  assert(direct.exposure_s==nil and direct.direct_exposure_s==nil)
  options.exposures={{x=15.75,y=10.5,radius=2,cost=3}}
  local cheap=assert(passage(options))
  assert(not cheap.direct and cheap.extra_s+cheap.exposure_s<cheap.direct_exposure_s)
  assert(math.abs(cheap.direct_exposure_s-.8)<1e-8)
  options.exposures[1].end_s=.25
  local expired=assert(passage(options))
  assert(expired.direct and expired.exposure_s==0 and expired.direct_exposure_s==0)
  options.exposures[1].begin_s=.25
  assert(not pcall(passage,options))
  options.exposures={{x=15.75,y=10.5,radius=0,cost=3}}
  assert(not pcall(passage,options))
  options.exposures={{x=15.75,y=10.5,radius=2,cost=-1}}
  assert(not pcall(passage,options))
  options.exposures={{x=15.75,y=10.5,radius=2,cost=3,vx=0/0}}
  assert(not pcall(passage,options))
  options.exposures={[2]={x=15.75,y=10.5,radius=2,cost=3}}
  assert(not pcall(passage,options))
  options.exposures=nil
  -- At t=.5 the disk crosses the direct leg at (15.75,10.5).
  options.disks={{x=15.25,y=15.5,radius=0.8,vx=1,vy=-10}}
  local moving=assert(passage(options))
  assert(not moving.direct and moving.extra_s>0,'intercept the crossing in time as well as space')
  options.disks[1].vy=10
  assert(assert(passage(options)).direct)
  options.disks={{x=15.5,y=10.5,radius=1,pace=1}}
  local via=assert(passage(options))
  assert(not via.direct and via.x>10 and via.x<20 and via.y~=10)
  assert(via.extra_s>0 and via.extra_s<=0.6 and via.seconds>direct.seconds)
  options.disks[1].radius=6
  unavailable('blocked',passage(options))
  assert(via.x>10 and via.map_revision==12)
  options.disks={}
  options.x,options.y=12,11 -- Live footprint rejects the destination even with no threat.
  unavailable('blocked',passage(options))
  options.x,options.y=27,10
  unavailable('outside',passage(options))
  options.x,options.y=20,10
  invalidate_on_check(1)
  unavailable('stale',passage(options))
  context(1003,{leaving=true})
  unavailable('not_in_game',passage(options))
  context(1004,anchor)
  local _,reads=counts()
  options.max_ms=0
  unavailable('budget',passage(options))
  assert(select(2,counts())==reads)
  options.max_ms=1
  set_clock(140,0)
  unavailable('budget',passage(options))
  assert(select(2,counts())>reads)
  set_clock(0,1100)
  unavailable('budget',passage(options))
  set_clock(0,0)
  local many={}
  for i=1,33 do many[i]={x=10,y=11,radius=0} end
  for _,bad in ipairs{{x=20.2},{y=-1},{pace=1/0},{max_ms=16.1},{max_ms='2'},{horizon_s=0/0},
      {disks={{x=1,y=2,radius=1,vx=0/0}}},{disks={{x=1,y=2,radius=1,vy=-1001}}},
      {disks={{x=1,y=2,radius=1,vx='2'}}},
      {detour_s=-1},{disks=many},{disks={[2]={x=1,y=2,radius=3}}},{disks={{x=1,y=2,radius=-1}}}} do
    for key,value in pairs(bad) do
      local old=options[key]
      options[key]=value
      assert(not pcall(passage,options))
      options[key]=old
    end
  end
  context(1005)
end

set_grid('warm')
local unfinished=begin{radius=2}
set_grid('cold') -- lua_close must release a still-owned job
assert(select(3,counts()))
assert(unfinished)
