-- Vendor value broadens income without selling the supplies that keep us alive.
package.loaded['lib.loot']=nil
local loot=require('lib.loot')
local t,quotes,price=10000,0,250
charon={now=function() return t end}
game={items=function() return {} end}
town={sell_value=function() quotes=quotes+1; return price end}
local picker=loot.new()
local gem={id=100,class_id=1,code='gcb',quality=2,width=1,height=1,identified=true}
assert(loot.sellable(gem) and picker:wanted(gem,5),'a valuable chipped gem must fund potions')
assert(quotes==1,'repeated decisions reuse the short-lived quote')
local weapon={id=101,class_id=2,code='axe',quality=4,width=2,height=3}
price=600
assert(loot.sellable(weapon) and picker:wanted(weapon,10),'valuable large gear is not rejected by a four-cell whitelist')
assert(not picker:wanted(weapon,9),'vendor loot must retain room for supplies')
price=100; t=t+1001
assert(not loot.sellable(weapon),'low value per occupied cell must not consume inventory space')
do
  local me={class='sorceress',level=2,gold=14}
  game.me=function() return me end
  local armor={id=102,class_id=3,code='lea',quality=2,width=2,height=3}
  price=240
  assert(loot.sellable(armor) and picker:wanted(armor,10),'an underfunded opening can sell leather armor for four mana potions')
  local cheap={id=103,class_id=4,code='axe',quality=2,width=2,height=3}
  price=30
  assert(not loot.sellable(cheap))
  loot.fund_den=true
  me.area=2
  assert(loot.sellable(cheap) and not picker:wanted(cheap,9),'cheap gear leaves four free cells')
  me.area=8
  assert(not loot.sellable(cheap),'no expansion once the Den begins')
  cheap.location,cheap.page='container',0
  assert(not loot.sellable(cheap),'the low sale price also expires away from the opening')
  me.in_town=true
  assert(loot.sellable(cheap),'opening vendor loot can be sold even when sufficient gold arrives')
  me.in_town=nil
  price=240
  me.area=2
  loot.fund_den=nil
  me.gold=300
  assert(not loot.sellable(armor),'available funds restore the normal value-per-cell filter')
  me.gold=0; me.level=5
  assert(not loot.sellable(armor),'cheap opening loot must not clutter the later route')
  me.level=2
  game.items=function() return {{code='mp1',location='belt'},{code='mp1',location='belt'},
    {code='mp1',location='container',page=0},{code='mp1',location='container',page=0}} end
  assert(not loot.sellable(armor),'carried mana reserves also end the cheap-loot exception')
  armor.location,armor.page='container',0
  me.level=5; me.gold=5000
  assert(loot.sellable(armor),'funding the reserve must not strand already-carried opening loot unsold')
  game.me=nil; game.items=function() return {} end
end
price=1000; weapon.identified=true
assert(loot.sellable(weapon),'identification changes must refresh the quote immediately')
price=0; t=t+1001
assert(not loot.sellable(weapon),'a zero quote is a valid rejection, not a missing answer')
price=5000
for _,code in ipairs({'mp1','hp5','rvs','rvl','r01','r33','gld','tsc','isc'}) do
  assert(not loot.sellable({id=200,code=code,width=1,height=1}),'protected supplies/runes must never become vendor loot: '..code)
end
assert(picker:wanted({code='tsc'},1),'a free portal scroll avoids a purchase')
game.items=function() return {{code='tsc',location='container',page=0}} end
assert(not picker:wanted({code='tsc'},1),'portal pickup is bounded')
picker.reserve = {tsc=2}
assert(picker:wanted({code='tsc'},1) and not picker:wanted({code='tsc'},0))
picker.reserve = nil
local carried = {}
game.items=function() return carried end
for _,family in ipairs({{prefix='hp',codes={'hp1','hp2','hp3','hp4','hp5'},cap=4},
  {prefix='mp',codes={'mp1','mp2','mp3','mp4','mp5'},cap=10},
  {prefix='rv',codes={'rvs','rvl'},cap=4}}) do
  carried = {
    {code=family.codes[1],location='container',page=1},
    {code=family.codes[1],location='equipped'},
    {code=family.codes[1],location='ground'},
    {code=family.prefix=='mp' and 'hp1' or 'mp1',location='container',page=0},
  }
  for i=1,family.cap-1 do
    carried[#carried+1]={code=family.codes[(i-1)%#family.codes+1],location=i==1 and 'belt' or 'container',page=0}
  end
  for _,code in ipairs(family.codes) do
    assert(picker:wanted({code=code},1),'below cap must count only carried same-family potions: '..code)
  end
  carried[#carried+1]={code=family.codes[#family.codes],location='container',page=0}
  for _,code in ipairs(family.codes) do
    assert(not picker:wanted({code=code},40),'all tiers share the carried family cap: '..code)
  end
  assert(picker:wanted({code='gld'},0),'gold is always wanted at potion cap')
  picker.reserve = {hp=8,mp=10}
  assert(picker:wanted({code=family.codes[1]},1)==(family.prefix=='hp'))
  picker.reserve = nil
end
do
  local frame, reads = 1234567, 0
  local supplies = require 'lib.supplies'
  charon.frame = function() return frame end
  game.inventory_slots = function()
    reads = reads + 1
    return {{code='hp1',location='belt'}}
  end
  assert(supplies.healing() == 1)
  assert(picker:wanted({code='hp5'},1) and picker:wanted({code='mp2'},1) and reads == 1,
    'ground potion scoring shares the current frame stock with combat')
  frame = frame + 1
  assert(picker:wanted({code='hp1'},1) and reads == 2)
  charon.frame, game.inventory_slots = nil, nil
end
carried = {{code='hp1',location='belt'},{code='hp1',location='belt'},
  {code='hp1',location='belt'},{code='hp1',location='belt'}}
assert(not picker:wanted({code='mp1'},0),'a full starter belt needs inventory room')
assert(picker:wanted({code='mp1'},1),'inventory room permits pickup with a full starter belt')
carried = {}
assert(picker:wanted({code='hp1'},0),'an available belt does not require inventory space')
town.sell_value=function() return nil end
assert(loot.sellable({id=300,code='jav',quality=2,width=1,height=3}),'unavailable quotes retain the known early vendor items')
local ground, visible = {}, true
game.units=function() return ground end
map={line_of_sight=function() return visible end}
town.sell_value=function(item) return item.price end
local traveler=loot.new(6)
local me={x=0,y=0}
local near={id=400,code='rin',location='ground',x=5,y=0,price=120}
local rich={id=401,code='rin',location='ground',x=10,y=0,price=600}
ground={near,rich}
assert(traveler:nearby(me)==near,'cheap nearby vendor loot remains eligible')
ground={rich}
assert(not traveler:nearby(me),'valuable radius expansion is opt-in')
traveler.valuable_radius=12
for _,distance in ipairs({8,10,12}) do
  rich.x=distance
  assert(traveler:nearby(me)==rich,'visible valuable drops inside expanded radius must be collected')
end
rich.x=13
assert(not traveler:nearby(me),'valuable drops beyond expanded radius are excluded')
rich.x=10; visible=false
assert(not traveler:nearby(me),'walls prevent valuable radius detours')
visible=true
for _,item in ipairs({
  {id=402,code='rin',price=599}, {id=403,code='rin'},
  {id=404,code='hp1',price=600}, {id=405,code='r01',price=600},
  {id=406,code='vps',price=600}, {id=407,code='tsc',price=600},
  {id=408,code='gld',price=600},
  {id=409,code='axe',price=600,width=3,height=4},
}) do
  item.location,item.x,item.y='ground',10,0
  ground={item}
  assert(not traveler:nearby(me),'low/unknown value and protected supplies do not expand pickup range: '..item.code)
end
ground={rich}
carried={{location='container',page=0,width=9,height=4}}
assert(not traveler:nearby(me),'valuable detours still preserve free supply cells')
carried={}; ground={rich,near}
assert(traveler:nearby(me)==near,'expanded radius retains nearest valid selection')
traveler.ignored[near.id]=t+1000
assert(traveler:nearby(me)==rich,'ignore times remain effective with expanded radius')
do
  package.loaded['lib.loot']=nil
  local quick=require('lib.loot')
  local picker,gatherer=quick.new(),quick.new(30)
  local requests,moves={},0
  local accepted=true
  me={x=0,y=0,alive=true,can_act=false,mode=10,stamina=20,max_stamina=20}
  carried={}
  t=20000
  game.me=function() return me end
  act={ready=function() error('nearby pickups must not wait for casting/movement readiness') end,
    pickup=function(item,cursor,nearby)
      assert(cursor==false and nearby==true,'quick grabs require native nearby-only validation')
      requests[#requests+1]=item.id
      return accepted
    end}
  picker.mover.stop=function() error('quick grabs must not stop the movement owner') end
  picker.mover.to=function() error('quick grabs must not plan a route') end
  picker.mover.tick=function() error('quick grabs must not advance a movement owner') end
  local gold={id=500,code='gld',location='ground',x=2,y=0}
  local junk={id=501,code='axe',location='ground',x=1,y=0,price=0}
  ground={junk,gold}
  assert(picker:grab(me) and requests[1]==gold.id,'casting must allow a filtered nearby gold pickup')
  assert(picker:nearby(me)==gold and picker:tick(me)=='looting',
    'pending pickup cooldown must not make a final gather declare the last drop gone')
  assert(not gatherer:grab(me) and #requests==1,'normal and gather instances share pickup pacing')
  local potion={id=502,code='mp1',location='ground',x=2.5,y=0}
  ground={gold,potion}; t=t+501
  assert(gatherer:grab(me) and requests[2]==potion.id,'a pending pile must not starve another useful item')
  ground={gold}; t=t+1000
  assert(picker:grab(me),'an unacknowledged pickup becomes retryable after its bounded cooldown')
  gold.id=503; gold.x=3.01; t=t+501
  assert(not picker:grab(me) and #requests==3,'quick grabs must never approach an out-of-range item')
  gold.x=2; accepted=false
  assert(not picker:grab(me) and requests[4]==gold.id,'native blocked/range refusals must not be reported as sent')
  assert(picker:nearby(me)==gold and picker:tick(me)=='looting',
    'a native pickup refusal must remain visible to collection completion checks')
  t=t+40; ground={gold,potion}; potion.id=504; accepted=true
  assert(picker:grab(me) and requests[5]==potion.id,'a refused nearby item must yield to another candidate')
  t=t+2000; ground={gold}
  for _,field in ipairs({'cursor_item','in_town'}) do
    me[field]=true
    assert(not picker:grab(me) and #requests==5,'owned UI/cursor work excludes opportunistic pickups')
    me[field]=nil
  end
  me.alive=false
  assert(not picker:grab(me) and #requests==5,'dead players must not pick up items')
  me.alive=true
  local ring={id=505,code='rin',location='ground',x=6,y=0,price=120}
  ground={ring}
  local safe,ready=true,true
  local function safe_item(item) assert(item==ring); return safe end
  act.ready=function() return ready end
  act.move=function(x,y) assert(math.abs(x*x+y*y-2.5^2)<0.001,'loot walks must commit only a short step'); moves=moves+1; return true end
  assert(picker:approach(me,safe_item) and moves==1,'a safe simple approach may take priority over discretionary combat')
  t=t+40
  assert(picker:approach(me,safe_item) and moves==1,'approach requests must be paced')
  ring.id=506; ring.x=0; ring.y=6
  assert(picker:approach(me,safe_item) and moves==2,'a new safe target must immediately replace the old movement direction')
  safe=false
  assert(not picker:approach(me,safe_item) and moves==2,'new danger must release approach ownership immediately')
  safe=true; ready=false; t=t+200
  assert(not picker:approach(me,safe_item) and moves==2,'walking to loot must not interrupt an unfinished cast')
  ring.x=2; ring.y=0
  assert(picker:approach(me,safe_item) and requests[6]==ring.id,'a valid nearby item can be grabbed without waiting for that cast')
  ring.id=507; ring.x=6; ready=true; t=t+2000
  assert(picker:approach(me,safe_item))
  t=t+12001
  assert(not picker:approach(me,safe_item) and picker.ignored[ring.id]>t,
    'an approach that never succeeds must stop retrying finitely')
  quick.fund_den=true
  me.class,me.area,me.level='sorceress',2,2
  ring.id,ring.class_id,ring.x=509,12,1
  t=t+2000
  assert(picker:grab(me) and not quick.found_here(ring),'a sent pickup is not an owned item')
  local worn={id=509,class_id=12,code='rin',location='equipped'}
  ground,carried={}, {worn}
  t=t+40
  picker:nearby(me)
  assert(quick.found_here(worn) and not quick.found_here({id=509,code='amu',class_id=13}))
  assert(not quick.found_here({id=508,code='rin',class_id=12}),'protect pre-existing gear')
  me.level,ring.id=4,510
  ground,carried={ring},{}
  t=t+2000
  assert(picker:grab(me))
  ground,carried={},{{id=510,class_id=12,code='rin',location='equipped'}}
  t=t+40
  picker:nearby(me)
  assert(not quick.found_here(carried[1]),'stop recording jewelry once past the opening')
end
do
  package.loaded['lib.loot']=nil
  local pacing=require('lib.loot')
  local picker,other=pacing.new(),pacing.new(30)
  local requests,proofs,fallbacks,accepted=0,0,0,true
  local safe=true
  t=80000
  me={x=0,y=0,alive=true,mode=10,gold=0}
  carried={}
  game.me=function() return me end
  act={ready=function() error('in-reach pacing must not need animation readiness') end,
    move=function() error('an in-reach pickup must not issue movement') end,
    pickup=function() requests=requests+1; return accepted end}
  local first={id=810,code='gld',location='ground',x=1,y=0}
  local second={id=811,code='gld',location='ground',x=2,y=0}
  local third={id=812,code='gld',location='ground',x=2,y=0}
  ground={first}
  t=100
  assert(not picker:approach(me,function() return true end) and requests==0,
    'initial clock pacing without a successful pickup must not claim ownership')
  t=80000
  assert(other:grab(me) and requests==1,'another pickup instance must start the shared successful-pickup pacing')
  local function reflex_tick()
    if not picker:approach(me,function() proofs=proofs+1; return safe end) then fallbacks=fallbacks+1 end
  end
  ground={second}
  for offset=40,480,40 do t=80000+offset; reflex_tick() end
  t=80499; reflex_tick()
  assert(fallbacks==0 and requests==1 and proofs==13,
    'each fresh safe in-reach candidate must own paced ticks without pickup packets or fallback route movement')
  t=80500; reflex_tick()
  assert(fallbacks==0 and requests==2,'the next pickup must resume at the unchanged 500 ms boundary')
  t=80540; reflex_tick()
  assert(fallbacks==1 and requests==2,'an unconfirmed item must yield rather than owning its receipt retry delay')
  ground={third}; safe=false; t=80580; reflex_tick()
  assert(fallbacks==2 and requests==2,'new danger must release ownership even while shared pacing is active')
  ground={}; t=80620; reflex_tick()
  assert(fallbacks==3,'a missing candidate must release ownership during pacing')
  ground={{id=813,code='axe',location='ground',x=1,y=0,price=0}}; t=80660; reflex_tick()
  assert(fallbacks==4,'an unwanted item must not hold pickup ownership')
  ground={third}; safe=true
  for _,field in ipairs({'alive','in_town','cursor_item'}) do
    me[field]=field~='alive'
    reflex_tick()
    me[field]=field=='alive' or nil
  end
  assert(fallbacks==7 and requests==2,'death, town and cursor ownership must still exclude the paced pickup')
  t=81000; accepted=false; reflex_tick()
  assert(fallbacks==8 and requests==3,'a genuine native refusal must yield instead of claiming all pickup failures')
  t=81040; reflex_tick()
  assert(fallbacks==9 and requests==3,'a refused pending identity must continue yielding during its retry delay')
  ground={{id=814,code='gld',location='ground',x=2,y=0}}; accepted=true; reflex_tick()
  assert(fallbacks==9 and requests==4,'a refusal must not start the successful-pickup pacing for another fresh item')
end

-- Both inventory APIs feed the same filters and fresh, once-per-frame receipts.
do
  local saved_game,saved_charon,saved_town,saved_act,saved_print,saved_loot =
    game,charon,town,act,print,package.loaded['lib.loot']
  for _,compact in ipairs{false,true} do
    package.loaded['lib.loot']=nil
    local probe=require 'lib.loot'
    local picker,other=probe.new(),probe.new()
    local now,frame,reads=100000,1,0
    local player={x=0,y=0,class='sorceress',level=2,gold=14}
    local inventory={
      {code='vps',location='container',page=0,width=2,height=3},
      {code='vps',location='container',page=1,width=2,height=3},
      {code='mp1',location='container',page=0},
      {code='mp2',location='belt'},{code='mp3',location='belt'},{code='mp4',location='cursor'},
    }
    local function read() reads=reads+1; return inventory end
    charon={now=function() return now end,frame=function() return frame end}
    game={me=function() return player end,units=function() return {} end,items=read}
    if compact then
      game.inventory_slots=read
      game.items=function() error('loot slot reads must use the compact API when present') end
    end
    town={sell_value=function() return 240 end}
    act={pickup=function() return true end}
    local acks={}
    print=function(line)
      local id=line:match('ack carried id=(%d+)')
      if id then acks[tonumber(id)]=true end
    end
    local armor={id=900,code='lea',width=2,height=3}
    assert(probe.used_cells()==7 and probe.supply_count('vps')==1 and probe.sellable(armor) and reads==3)
    inventory[6].location='belt'
    assert(not probe.sellable(armor) and reads==4,'opening stock is read fresh even within a frame')

    assert(picker:pickup({id=1,class_id=20,code='rin',x=2,y=0},true) and reads==4)
    now,frame=now+500,frame+1
    assert(other:pickup({id=2,class_id=21,code='amu',x=2,y=0},true) and reads==5)
    inventory={{id=1,class_id=99,code='rin',location='belt'},{id=2,class_id=21,code='amu',location='cursor'}}
    now,frame=now+40,frame+1
    picker:nearby(player); other:nearby(player)
    assert(reads==6 and not next(acks),'two pending items share one read and require exact carried identity')
    inventory[1].class_id,inventory[1].code=20,'amu'
    inventory[2].location,inventory[2].page='container',0
    picker:nearby(player)
    assert(reads==6 and not next(acks),'observation stays once per frame across callers')
    now,frame=now+40,frame+1; other:nearby(player)
    assert(reads==7 and not acks[1] and acks[2],'fresh carried state confirms only the matching code and class')
    inventory[1].code='rin'
    now,frame=now+40,frame+1; picker:nearby(player)
    assert(reads==8 and acks[1])
  end
  game,charon,town,act,print,package.loaded['lib.loot'] =
    saved_game,saved_charon,saved_town,saved_act,saved_print,saved_loot
end

-- Requests require ownership receipts; missing ground units and gold deltas are not ID receipts.
do
  package.loaded['lib.loot']=nil
  local receipts=require('lib.loot')
  local picker,other=receipts.new(),receipts.new()
  local requests,logs,frame,reads=0,{},0,0
  local original_print=print
  print=function(line) logs[#logs+1]=line end
  t=100000
  me={x=0,y=0,mode=10,alive=true,gold=0}
  carried={}
  game.me=function() return me end
  game.items=function() reads=reads+1; return carried end
  local resolved={}
  game.unit=function(kind,id) assert(kind=='item'); return resolved[id] end
  charon.frame=function() return frame end
  act.pickup=function(item,cursor,nearby)
    assert(not cursor and nearby,'receipt tracking must preserve nearby casting/running pickup')
    requests=requests+1
    return true
  end
  local function advance(ms) t=t+ms; frame=frame+1 end
  local function logged(text)
    for _,line in ipairs(logs) do if line:find(text,1,true) then return true end end
    return false
  end
  local potion={id=600,code='mp1',location='ground',x=2,y=0}
  ground={potion}
  assert(picker:grab(me))
  ground={}; advance(40)
  other:nearby(me)
  assert(not logged('ack carried'),'ground disappearance cannot confirm an acquisition')
  -- A tracked carried unit could belong to another TCP/IP player.
  resolved[600]={id=600,code='mp1',location='belt'}
  advance(40); other:nearby(me)
  assert(not logged('ack carried id=600'),'another player carrying a tracked item is not our receipt')
  carried={resolved[600]}
  advance(40); other:nearby(me)
  assert(logged('ack carried id=600'),'membership in our inventory confirms the delayed receipt')
  carried={}

  local ring={id=601,code='rin',location='ground',x=2,y=0,price=120}
  ground={ring}
  assert(other:grab(me),'a confirmed pickup releases the shared guard for a different drop next frame')
  carried={{id=601,code='rin',location='container',page=0}}
  ground={}; advance(40); picker:nearby(me)
  assert(logged('ack carried id=601'),'inventory identity confirms a pickup across instances')
  carried={}
  -- A delayed receipt is still useful after the first retry window has elapsed.
  local late={id=607,code='mp1',location='ground',x=2,y=0}
  advance(1500); ground={late}; assert(picker:grab(me))
  advance(1500); ground={}; picker:nearby(me)
  carried={{id=607,code='mp1',location='belt'}}
  advance(40); picker:nearby(me)
  assert(logged('ack carried id=607'),'late carried receipts remain valid after an unconfirmed timeout')
  carried={}

  local failed={id=602,code='mp1',location='ground',x=2,y=0}
  advance(1500); ground={failed}; assert(picker:grab(me))
  for attempt=2,3 do advance(1500); assert(other:grab(me)) end
  local before=requests
  advance(1500)
  assert(not picker:grab(me) and not other:nearby(me) and other:tick(me)=='done',
    'three unconfirmed attempts must suppress the drop for all pickup modes and instances')
  assert(requests==before and logged('timeout suppressed id=602'))
  local alternative={id=603,code='mp1',location='ground',x=2.5,y=0}
  ground={failed,alternative}
  assert(other:grab(me) and requests==before+1,'suppressed nearest drop must yield to an alternative')
  advance(60001); ground={failed}
  assert(picker:grab(me),'suppression must expire to allow a later retry')

  -- A cursor is not inventory ownership, and pickup restrictions still hold.
  resolved[602]={id=602,code='mp1',location='cursor'}
  advance(40); me.cursor_item=true
  assert(not picker:grab(me) and not picker:approach(me,function() return true end))
  assert(not logged('ack carried id=602'),'cursor identity is not a completed pickup')
  me.cursor_item=nil

  local first={id=604,code='gld',location='ground',x=2,y=0}
  local second={id=605,code='gld',location='ground',x=2.5,y=0}
  advance(1500); ground={first,second}; assert(picker:grab(me))
  advance(500); assert(other:grab(me))
  me.gold=37; ground={}; advance(40)
  picker:nearby(me)
  assert(logged('gold delta=37 pending=2') and not logged('ack carried id=604') and not logged('ack carried id=605'),
    'gold balance growth with overlapping requests must remain unattributed')
  local scanned=reads
  other:nearby(me); picker:grab(me)
  assert(reads==scanned,'pending ownership must be scanned only once per frame across instances')
  advance(1500); ground={first}
  assert(picker:grab(me),'ambiguous gold evidence must not falsely acknowledge a particular pile')
  -- Native refusal consumes the same finite request budget without pretending it was sent.
  local refused={id=606,code='mp1',location='ground',x=1,y=0}
  act.pickup=function() requests=requests+1; return false end
  ground={refused}; advance(1500)
  for attempt=1,3 do assert(not picker:grab(me)); advance(1500) end
  before=requests
  assert(not other:grab(me) and requests==before and not other:nearby(me),
    'native refusals must also stop after the shared attempt budget')
  assert(logged('request refused id=606') and logged('timeout suppressed id=606'))
  -- Churning failed IDs cannot grow tracking beyond its fixed game-local budget.
  package.loaded['lib.loot']=nil
  local bounded=require('lib.loot').new()
  act.pickup=function() requests=requests+1; return true end
  carried={}; resolved={}; advance(60001)
  for id=700,763 do
    ground={{id=id,code='gld',location='ground',x=2,y=0}}
    assert(bounded:grab(me),'available tracking slots must allow requests')
    advance(500)
  end
  before=requests
  ground={{id=764,code='mp1',location='ground',x=2,y=0}}
  assert(bounded:grab(me) and requests==before+1,
    'bounded tracking must evict absent history so fresh supplies remain collectible')
  assert(not logged('ack carried id=700'),'evicting absent history must not invent a receipt')
  advance(60001)
  assert(bounded:grab(me),'expired tracking records must release capacity')
  charon.frame=nil
  print=original_print
end
-- In-flight consumable cursor ownership starts before the cursor snapshot changes.
do
  local original={game=game,act=act,charon=charon,town=town,map=map,store=store}
  local supplies=require 'lib.supplies'
  local ledger,clock,trace={},1000000000,{}
  local me={id=70,name='LootOwner',alive=true,in_town=false,cursor_item=false,x=0,y=0,gold=0}
  local inventory={{id=900,code='hp1',class_id=1,location='container',page=0,grid_x=0,grid_y=0,width=1,height=1}}
  local ground={{id=901,code='gld',location='ground',x=2,y=0}}
  local calls={pick=0,pickup=0,move=0,hand=0}
  local merc={id=71,dead=false}
  charon={now=function() return clock end,frame=function() return clock end,game_id=function() return 901 end}
  store={get=function(k) return ledger[k] end,set=function(k,v) ledger[k]=v end}
  game={me=function() return me end,items=function() return inventory end,units=function() return ground end,
    cursor_trace=function() return trace,clock,#trace end}
  town={mercenary=function() return merc end,mercenary_drink=function() calls.hand=calls.hand+1; return true end}
  map={line_of_sight=function() return true end}
  act={ready=function() return true end,pick_item=function() calls.pick=calls.pick+1 end,
    pickup=function() calls.pickup=calls.pickup+1; return true end,
    move=function() calls.move=calls.move+1; return true end}
  local picker=loot.new()
  picker.mover={stop=function() error('owned consumable cursor cannot start a loot route') end}
  assert(supplies.use(me,inventory[1],'merc_heal',merc) and not me.cursor_item)
  assert(not picker:pickup(ground[1],true) and not picker:grab(me)
    and not picker:approach(me,function() return true end),'all nearby pickup entry points honor the in-flight cursor owner')
  ground[1].x=5
  assert(not picker:approach(me,function() return true end) and picker:tick(me)=='looting'
    and calls.pickup==0 and calls.move==0 and calls.pick==1,
    'loot must not begin approach movement or packet pickup before the cursor lift even arrives')
  clock=clock+40; inventory[1].location='cursor'; me.cursor_item=true; supplies.upkeep(me)
  clock=clock+40; supplies.upkeep(me)
  clock=clock+40; inventory={}; me.cursor_item=false
  trace[1]={sequence=1,game=901,frame=clock,player=70,item=900,class_id=1}
  supplies.upkeep(me)
  assert(supplies.poll(me,'merc_heal')=='done' and not supplies.cursor_owned(me))
  ground[1].x=2
  assert(picker:grab(me) and calls.pickup==1 and calls.move==0,'normal pickup resumes after exact ownership settlement')
  game,act,charon,town,map,store=original.game,original.act,original.charon,original.town,original.map,original.store
end
-- Every judgement gives its reason, and the recorder's trace changes no decision.
do
  local original={game=game,charon=charon,town=town,map=map,act=act}
  local held={}
  charon={now=function() return 70000 end}
  game={items=function() return held end,me=function() return nil end}
  town={sell_value=function(item) return item.price end}
  local judge=loot.new()
  local function why(item,free) return select(2,judge:wanted(item,free)) end
  assert(why({code='gld'},0)=='gold')
  assert(why({id=500,code='rin',price=30,width=1,height=1},10)=='under the minimum sale')
  assert(why({id=501,code='axe',price=100,width=2,height=3},10)=='under the per-cell price')
  assert(why({id=502,code='axe',price=600,width=2,height=3},10)=='to sell')
  assert(why({id=503,code='axe',price=600,width=2,height=3},9)=='no room')
  assert(why({id=504,code='isc'},10)=='not a kind she sells')
  assert(why({id=505,code='qqq',quality=2,width=2,height=2},10)=='no quote and not a known kind')
  assert(why({id=506,code='qqq',quality=4,width=1,height=1},10)=='to sell unquoted: small magic')
  assert(why({code='tsc'},0)=='no room' and why({code='r01'},1)=='rune')
  held={{code='hp1',location='belt'},{code='hp1',location='belt'},{code='hp1',location='belt'},{code='hp1',location='belt'}}
  assert(why({code='hp2'},10)=='potion cap reached' and why({code='mp1'},10)=='potion')
  held={}
  local ground={{id=510,code='rin',location='ground',x=1,y=0,price=30},{id=511,code='gld',location='ground',x=2,y=0}}
  game.units=function() return ground end
  local traced={}
  loot.trace=function(event,item,wanted,reason,terms,picker)
    traced[#traced+1]={event=event,id=item.id,wanted=wanted,reason=reason,quote=terms and terms.quote,
      minimum=terms and terms.min_sale,radius=picker and picker.radius}
  end
  local chosen=judge:nearby({x=0,y=0})
  assert(chosen==ground[2] and #traced==2,'each judged ground item is traced once a pass')
  assert(traced[1].id==510 and traced[1].wanted==false and traced[1].reason=='under the minimum sale'
    and traced[1].quote==30 and traced[1].minimum==60 and traced[1].radius==12,'a trace carries the thresholds in force')
  assert(traced[2].id==511 and traced[2].wanted==true and traced[2].reason=='gold' and traced[2].quote==nil)
  judge.ignored[510]=80000
  judge:nearby({x=0,y=0})
  assert(traced[3].id==510 and traced[3].reason=='ignored after a failed approach')
  loot.trace=nil
  assert(judge:nearby({x=0,y=0})==chosen,'without a recorder the same item is chosen')
  game,charon,town,map,act=original.game,original.charon,original.town,original.map,original.act
end
-- The pilot's routine grab can consider a wanted outer drop without taking
-- movement ownership. The extended radius uses the current item list once.
do
  local original={game=game,act=act,charon=charon,town=town}
  local armed, arms=require('pilot.arms').resolve(require('lib.builds'), 'sorceress', 'level12+reachloot')
  assert(armed.reach_loot and arms[1]=='reachloot')
  assert(not require('pilot.arms').resolve(require('lib.builds'), 'sorceress', 'level12').reach_loot)

  local now, scans, checked, sent, quoted = 2000000000,0,{},{},{}
  local me={x=0,y=0,alive=true,mode=10}
  local function drop(id,x,y,price)
    return {id=id,x=x,y=y,location='ground',code='spc',width=1,height=1,price=price or 120}
  end
  local near, junk = drop(1001,3,0), drop(1002,3.01,0,0)
  local blocked, found = drop(1003,3.3,0), drop(1004,3.57,0)
  local boundary, diagonal = drop(1005,4,0), drop(1006,3,3)
  local items={diagonal,boundary,found,blocked,junk,near}
  charon={now=function() return now end}
  game={me=function() return me end,items=function() return {} end,
    units=function(kind) assert(kind=='item'); scans=scans+1; return items end}
  town={sell_value=function(item) quoted[#quoted+1]=item.id; return item.price end}
  local function probe(item)
    checked[#checked+1]=item.id
    return item~=blocked
  end
  act={pickup_in_reach=probe,
    ready=function() error('routine pickups do not require readiness') end,
    move=function() error('routine pickups do not take movement ownership') end,
    pickup=function(item, cursor, nearby)
      assert(cursor==false and nearby==true)
      sent[#sent+1]=item.id
      return true
    end}
  package.loaded['lib.loot']=nil
  local quick=require 'lib.loot'
  local picker,gather=quick.new(),quick.new(30)
  picker.reach_pickup=armed.reach_loot

  assert(picker:grab(me) and scans==1 and sent[1]==near.id and #checked==0)
  assert(#quoted==1 and quoted[1]==near.id,'do not price outer items while an incumbent candidate wins')
  items={diagonal,boundary,found,blocked,junk}
  assert(not picker:grab(me) and #checked==0,'shared pacing precedes outer checks')
  now=now+500
  assert(not gather:grab(me) and #checked==0,'the separate gatherer retains the incumbent radius')
  act.pickup_in_reach=nil
  assert(not picker:grab(me) and #sent==1,'an older host retains the incumbent radius')
  act.pickup_in_reach=probe
  me.cursor_item=true
  assert(not picker:grab(me) and #checked==0,'cursor guards precede any reach check')
  me.cursor_item=false
  assert(picker:grab(me) and sent[2]==found.id)
  assert(#checked==2 and checked[1]==blocked.id and checked[2]==found.id,
    'check wanted outer drops nearest first, skipping an unvalued drop and refusing the blocked one')
  items={diagonal,boundary,found}
  now=now+500
  assert(picker:grab(me) and sent[3]==boundary.id and #checked==3 and checked[3]==boundary.id,
    'the exact outer boundary is tested, and a pending item cannot hold it')
  items={diagonal}
  now=now+500
  assert(not picker:grab(me) and #checked==3 and #sent==3,'the outer limit is Euclidean')

  local quote_count=#quoted
  items={}
  for i=1,9 do items[i]=drop(1010+i,3+i/10,0) end
  assert(not picker:grab(me) and #quoted==quote_count and #checked==3,
    'an overflowing outer band skips all optional valuation and reach checks')

  local wall=10
  charon.wall=function() return wall end
  items={drop(1030,3.5,0)}
  assert(not picker:grab(me,10) and #quoted==quote_count and #checked==3,
    'an expired deadline skips all optional valuation and reach checks')
  wall=9
  town.sell_value=function(item) wall=10; quoted[#quoted+1]=item.id; return item.price end
  assert(not picker:grab(me,10) and #quoted==quote_count+1 and #checked==3,
    'valuation that uses the remaining budget cannot start a reach check')
  items={drop(1031,2.9,0)}
  assert(picker:grab(me,10) and #sent==4 and sent[4]==1031 and #checked==3,
    'an expired optional budget preserves the incumbent pickup')
  package.loaded['lib.loot']=loot
  game,act,charon,town=original.game,original.act,original.charon,original.town
end
do -- Outer reach failures must not evict saturated pickup history.
  local original={game=game,act=act,charon=charon,print=print}
  local intent=require 'lib.intent'
  local clock, scans, ground, sent, checks = 3000000000,0,{},{},{}
  local me={x=0,y=0,alive=true,mode=10}
  charon={now=function() return clock end}
  game={me=function() return me end,items=function() return {} end,
    units=function(kind) assert(kind=='item'); scans=scans+1; return ground end}
  local native_reach=false
  act={pickup_in_reach=function(item) checks[#checks+1]=item.id; return native_reach end,
    pickup=function(item,cursor,nearby)
      assert(not cursor and nearby)
      sent[#sent+1]={id=item.id, step=intent.step}
      return true
    end}
  print=function() end
  package.loaded['lib.loot']=nil
  local picker=require('lib.loot').new()
  picker.reach_pickup=true
  local function drop(id,x) return {id=id,code='gld',location='ground',x=x,y=0} end
  local outstanding={}
  for id=1,64 do
    outstanding[id]=drop(id,2)
    ground={outstanding[id]}
    assert(picker:grab(me))
    clock=clock+500
  end

  local new, other=drop(65,3.2),drop(66,3.4)
  ground,scans={new,other},0
  assert(not picker:grab(me) and scans==1 and #checks==2 and #sent==64,
    'blocked outer drops must share the initial scan and leave the pending table alone')
  native_reach=true
  outstanding[1].x=3.7
  ground,scans={outstanding[1]},0
  assert(picker:grab(me) and scans==1 and sent[65].id==1 and sent[65].step=='resend',
    'a rejected outer probe must not evict the oldest record')

  clock=clock+500
  for _, item in ipairs(outstanding) do item.x=5 end
  outstanding[2].x=3.8
  ground,scans,checks=outstanding,0,{}
  ground[#ground+1],ground[#ground+2]=new,other
  assert(picker:grab(me) and scans==1 and sent[66].id==2 and sent[66].step=='resend',
    'a nearer new drop with no tracking slot must yield to a valid tracked retry')
  assert(#checks==2 and checks[1]==new.id and checks[2]==2,
    'after a failed capacity check, skip other new drops and still probe the tracked drop')

  clock=clock+500
  ground,scans={new},0
  assert(picker:grab(me) and scans==1 and sent[67].id==new.id and sent[67].step==nil,
    'a reachable drop can evict absent history using the same scan')
  package.loaded['lib.loot']=loot
  game,act,charon,print=original.game,original.act,original.charon,original.print
end
print('loot value and opportunistic pickup regressions passed')
