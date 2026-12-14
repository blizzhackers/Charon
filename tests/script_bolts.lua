-- lib/bolts: a Charged Bolt volley's paths, against the game's own arithmetic
-- (reference values worked out separately from the routines named in the module).
local bolts = require('lib.bolts')

local function same(points, expected)
  if #points ~= #expected then return false end
  for i, point in ipairs(points) do
    if point[1] ~= expected[i][1] or point[2] ~= expected[i][2] then return false end
  end
  return true
end

do -- the direction a volley is sent in: straight where one offset is twice the other
  assert(bolts.direction(4, 0) == 0 and bolts.direction(4, 2) == 0 and bolts.direction(4, -2) == 0, 'east')
  assert(bolts.direction(4, 3) == 1 and bolts.direction(3, 3) == 1, 'between: the diagonal')
  assert(bolts.direction(2, 4) == 2 and bolts.direction(0, 3) == 2 and bolts.direction(-2, 4) == 2, 'south')
  assert(bolts.direction(-3, -6) == 6 and bolts.direction(-4, -3) == 5 and bolts.direction(-5, 1) == 4, 'and the rest')
end
do -- each bolt's path follows from the target's x and its own number
  local paths = bolts.paths(7520, 5060, 7524, 5060, 3, 3)
  assert(same(paths[1], { { 7520, 5060 }, { 7522, 5062 }, { 7524, 5064 }, { 7526, 5066 } }), 'the first bolt')
  assert(same(paths[2], { { 7520, 5060 }, { 7522, 5060 }, { 7524, 5060 }, { 7526, 5058 } }), 'the second')
  assert(same(paths[3], { { 7520, 5060 }, { 7522, 5058 }, { 7524, 5056 }, { 7526, 5054 } }), 'the third')
  paths = bolts.paths(100, 100, 97, 94, 2, 3)
  assert(same(paths[1], { { 100, 100 }, { 102, 98 }, { 100, 96 }, { 100, 94 } }), 'north, wandering')
  assert(same(paths[2], { { 100, 100 }, { 100, 98 }, { 100, 96 }, { 98, 94 } }), 'and its sibling')
  local again = bolts.paths(7520, 5060, 7524, 5060, 3, 3)
  assert(same(again[1], paths and bolts.paths(7520, 5060, 7524, 5060, 3, 3)[1]), 'the same cast is the same volley')
end
do -- what a volley puts on its target depends on where she stands
  local function volley(cx, cy, tx, ty, count, others)
    return bolts.volley({ x = cx + 0.4, y = cy + 0.9 }, { x = tx + 0.5, y = ty + 0.1 }, others, count)
  end
  assert(volley(7520, 5060, 7524, 5060, 4) == 1, 'four subtiles east of her: one bolt of four')
  assert(volley(7520, 5060, 7523, 5063, 4) == 2, 'on the diagonal: two')
  assert(volley(7520, 5060, 7522, 5060, 5) == 2, 'two subtiles off, five bolts: two')
  assert(volley(7521, 5057, 7524, 5060, 4) == 1 and volley(7520, 5060, 7516, 5062, 6) == 2, 'other spots, other counts')
  assert(volley(7520, 5060, 7529, 5060, 4) == 0, 'nine subtiles off none arrives')
  local on_target, on_others = volley(7520, 5060, 7524, 5060, 4, { { x = 7522, y = 5060 } })
  assert(on_target == 0 and on_others == 1, 'a monster in the way takes the bolt meant for the target')
  on_target, on_others = volley(7520, 5060, 7524, 5060, 4, { { x = 7522.5, y = 5062.5 }, { x = 7522, y = 5058 } })
  assert(on_target == 1 and on_others == 3, 'and those beside the line take the ones that wander')
end
do -- Per-victim records retain first-contact ownership, including exact ties.
  local from,target={x=7520,y=5060},{x=7524,y=5060}
  local hits=bolts.contacts(from,target,{{x=7522,y=5060},{x=7522,y=5060}},4)
  for _,hit in ipairs(hits) do assert(hit.victim~=3,'earlier equal victim wins') end
  assert(hits[2].victim==2 and hits[2].distance==1)
end
if policy and policy.bolt_contacts then
  local native_policy=policy
  local seed=917
  local function random(n) seed=(seed*16807)%2147483647; return seed%n end
  for _=1,600 do
    local from={x=random(200)-100+0.3,y=random(200)-100+0.9}
    local target={x=from.x+random(21)-10,y=from.y+random(21)-10}
    local others={}
    for i=1,random(8) do others[i]={x=from.x+random(17)-8,y=from.y+random(17)-8} end
    local count=random(25)
    local native=bolts.contacts(from,target,others,count)
    policy=nil
    local reference=bolts.contacts(from,target,others,count)
    policy=native_policy
    assert(#native==#reference)
    for i,hit in ipairs(native) do
      assert(hit.victim==reference[i].victim,'native/Lua first victim differs')
      assert(not hit.victim or math.abs(hit.distance-reference[i].distance)<1e-10,'native/Lua contact distance differs')
    end
  end
  local origin={x=0,y=0}
  local aim=policy.bolt_aim(origin,{{x=4,y=0}},1)
  assert(aim and aim.x==5 and aim.y==0 and aim.primary==1 and aim.direct_primary==0)
  assert(not policy.bolt_aim(origin,{{x=4,y=0},{x=1,y=0}},7,true),'competing victims take the bolt first')
  assert(not pcall(policy.bolt_aim,origin,{origin},25))
  assert(not pcall(policy.bolt_aim,origin,{origin},2,1))
  assert(not pcall(policy.bolt_aim,origin,{{x=65536,y=0}},2))
  local cell = policy.bolt_aim_cells
  local a = cell({x=100,y=100},{{x=103,y=101,size_x=2}},7)
  assert(a.x==106 and a.y==104 and a.direct_primary==4 and a.primary==5)
  assert(not cell({x=100,y=100},{{x=103,y=101,size_x=3}},7))
  local intercept=policy.bolt_intercept
  local here={x=100.5,y=100.5}
  local victims={{x=103.2,y=101.8,size_x=2}}
  local held={release=7,dx=0,dy=0,points={}}
  local best=assert(intercept(here,victims,7,held))
  assert(best.primary>best.direct_primary and best.direct_primary==4)
  assert(math.abs(best.x-103)<=6 and math.abs(best.y-101)<=6)
  held.max_ms=0
  local expired,reason=intercept(here,victims,7,held)
  assert(not expired and reason=='budget')
  for _,invalid in ipairs{{release=0,dx=0,dy=0,max_ms=0},{release=17,dx=0,dy=0},
    {release=7,dx=0/0,dy=0},{release=7,dx=0,dy=0,max_ms=17},
    {release=7,dx=0,dy=0,points={[2]=origin}},{release=7,dx=0,dy=0,points={origin,origin,origin,origin}},
    {release=7,dx=0,dy=0,points={{x=1.1,y=0}},max_ms=0}} do
    assert(not pcall(intercept,here,victims,7,invalid))
  end
  assert(not pcall(cell,origin,{{x=4,y=0}},1))
  for _,width in ipairs{0,1,2.5,4,'3',false,0/0} do
    assert(not pcall(cell,origin,{{x=4,y=0,size_x=2},{x=2,y=0,size_x=width}},1))
  end
  for _,args in ipairs({{origin,{},1},{origin,{origin},129},{origin,{origin},0.5},
    {origin,{[2]=origin},1},{origin,{{x=0/0,y=0}},1},{origin,{{x=2147483648,y=0}},1},
    {origin,{{x=0,y='0'}},1},{origin,{origin,bad=origin},1}}) do
    assert(not pcall(policy.bolt_contacts,unpack(args)),'invalid native contacts accepted')
    assert(not pcall(policy.bolt_aim,unpack(args)),'invalid native aim accepted')
  end
  -- An extra competing victim beyond the native limit must not be discarded.
  local others={}
  for i=1,127 do others[i]={x=999,y=999} end
  others[128]={x=7522,y=5060}
  local hits=bolts.contacts({x=7520,y=5060},{x=7524,y=5060},others,4)
  assert(hits[2].victim==129)
end
print('bolt path regressions passed')
