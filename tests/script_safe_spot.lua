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

set_grid('warm')
local unfinished=begin{radius=2}
set_grid('cold') -- lua_close must release a still-owned job
assert(select(3,counts()))
assert(unfinished)
