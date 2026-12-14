-- Inventory supplies use exact codes and never occupy health/mana belt slots.
package.path='scripts/?.lua;'..package.path
package.loaded['lib.services']=nil
package.loaded['lib.loot']=nil
local services=require('lib.services')
local loot=require('lib.loot')
local t,uses,buys,belts=10000,0,{},0
local items={}
local me={name='SuppliesTest',alive=true,in_town=true,gold=500,stash_gold=0,
  life=84,max_life=84,mana=60,max_mana=60,x=0,y=0}
local vendor={id=90}
local stock={
  {id=91,code='hp1'},{id=92,code='hp5'},{id=96,code='mp1'},{id=97,code='mp5'},
  {id=93,code='vps'},{id=94,code='yps'},{id=95,code='vp1'},
}
local saved={}
store={get=function(k) return saved[k] end,set=function(k,v) saved[k]=v end}
charon={game_id=function() return 1 end,now=function() return t end}
game={belt_slot=function() return 0 end,me=function() return me end,items=function(v) return v and stock or items end,
  ui=function(p) if p then return false end; return {} end}
town={price=function() return 10 end,close=function() end,buy=function(_,item)
  buys[#buys+1]=item.code; me.gold=me.gold-town.price(item)
end}
act={ready=function() return true end,use_item=function() uses=uses+1 end,to_belt=function() belts=belts+1 end}
local function item(id,code)
  return {id=id,code=code,location='container',page=0,width=1,height=1}
end
local function buying(wanted,order)
  local visit=services.new(wanted,order)
  visit.step,visit.akara='buy',vendor
  return visit
end

-- Enter through the public visit path: the vendor quote, not a cash cutoff,
-- decides what a poor character can buy after healing in town.
do
  local old_game,old_town,old_act,old_me=game,town,act,me
  local akara={id=90,class_id=148,x=0,y=0}
  local market={{id=91,code='hp1',price=30}}
  local carried,requests,selected,menu,shop,refuse
  game={belt_slot=function() return 0 end,me=function() return me end,items=function(v) return v and market or carried end,
    units=function(kind) assert(kind=='monster'); return {akara} end,
    ui=function(name) return name=='npc_menu' and menu or name=='npc_shop' and shop or false end}
  act={ready=function() return true end,
    interact=function(npc)
      assert(npc==akara); menu=true; me.life,me.mana=me.max_life,me.max_mana
    end,
    to_belt=function(potion) potion.location='belt' end}
  town={dialog=function() return shop and 'shop' or (menu and 'menu' or nil) end,price=function(potion,npc,mode)
      assert(npc==akara and mode=='buy'); return potion.price
    end,
    trade=function(npc) assert(npc==akara); requests=requests+1; menu,shop=false,true end,
    close=function() menu,shop=false,false end,
    buy=function(npc,potion)
      assert(npc==akara); selected[#selected+1]=potion
      if refuse then return end
      local cash=math.min(me.gold,potion.price)
      me.gold,me.stash_gold=me.gold-cash,me.stash_gold-(potion.price-cash)
      carried[#carried+1]=item(410+#carried,potion.code)
    end}
  local function run(gold,bank,healthy,stocked,refused)
    me={name='PoorRestock',alive=true,in_town=true,gold=gold,stash_gold=bank,
      life=healthy and 84 or 41,max_life=84,mana=60,max_mana=60,x=0,y=0}
    carried={item(401,'mp1'),item(402,'mp1')}
    for _,potion in ipairs(carried) do potion.location='belt' end
    if stocked then
      carried[#carried+1]=item(403,'hp1'); carried[#carried].location='belt'
      carried[#carried+1]=item(404,'hp1'); carried[#carried].location='belt'
    end
    requests,selected,menu,shop,refuse=0,{},false,false,refused
    local visit=services.new({hp=2,mp=2},{'mp','hp'})
    local needed=visit:needs(me)
    local expected_balance
    for i=1,20 do
      local status=visit:tick(me)
      if visit.buy_pending then expected_balance=expected_balance or visit.buy_pending.balance end
      if status=='done' then return visit,needed,expected_balance end
      t=t+1000
    end
    error('low-gold visit did not finish')
  end
  local visit,needed,balance=run(37,0,true)
  assert(needed and requests==1 and #selected==1 and selected[1].code=='hp1' and me.gold==7 and balance==7,
    '37 gold must open trade and buy a 30-gold heal through start/akara/buy')
  run(37,0,false)
  assert(requests==1 and #selected==1 and me.life==84,'healing must not skip the affordable restock')
  visit,needed=run(0,0,true)
  assert(not needed and requests==0 and #selected==0,'healthy penniless character with no loot avoids trade')
  visit,needed=run(37,0,true,true)
  assert(not needed and requests==0 and #selected==0,'healthy stocked character avoids trade')
  market[#market+1]={id=92,code='hp5',price=80}
  market[#market+1]={id=93,code='hp5',price=70}
  run(37,0,true)
  assert(#selected==1 and selected[1]==market[1],'expensive preferred tier must not hide an affordable lower tier')
  visit,needed,balance=run(37,60,true)
  assert(#selected==1 and selected[1]==market[2] and balance==17 and me.gold+me.stash_gold==17,
    'stash funds the preferred tier, equal tiers keep their first quote and pending balance')
  run(29,0,true)
  assert(requests==1 and #selected==0,'no affordable tier sends no purchase request')
  visit=run(37,0,true,false,true)
  assert(requests==1 and #selected==1 and visit.buy_refused.hp and me.gold==37,
    'refused affordable purchase ends the visit without retrying or buying a lower tier')
  game,town,act,me=old_game,old_town,old_act,old_me
end

local visit=buying({hp=1},{'hp'})
visit:tick(me)
assert(buys[1]=='hp5','hp matches potion tiers and selects the best one')
visit=buying({mp=1},{'mp'})
visit:tick(me)
assert(buys[2]=='mp5','mp also matches potion tiers')
visit=buying({vps=1,yps=1})
visit:tick(me)
assert(buys[3]=='vps','default order includes exact supply codes')
t=t+1500; visit:tick(me)
assert(buys[4]=='yps','refused stamina purchase must not starve antidotes')
t=t+1500; visit:tick(me)
assert(#buys==4,'refused supplies are attempted only once per visit')
visit=buying({vps=2},{'vps'})
visit:tick(me)
items={item(20,'vps')}
t=t+1000; visit:tick(me)
assert(#buys==6,'acknowledged purchase can continue toward requested stock')
items[#items+1]=item(21,'vps')
t=t+1000; visit:tick(me)
assert(#buys==6,'stop purchasing once requested stock is present')

items={item(1,'vps'),item(2,'yps')}
visit=buying({vps=1,yps=1})
assert(not visit:short(),'exact codes count carried inventory supplies')
visit.stasher.wanted=function() return false end
visit.step='belt'; visit:tick(me)
assert(belts==0,'inventory supplies must never be moved to the belt')
items={item(1,'junk')}; items[1].width,items[1].height=10,4
visit=buying({vps=4,yps=2})
assert(not visit:short(),'full inventory does not request more supplies')
visit:tick(me)
assert(#buys==6,'full inventory must not buy supplies')
local picker=loot.new()
assert(not picker:wanted({code='vps'},0),'no pickup without inventory room')
items={}
assert(picker:wanted({code='vps'},1) and picker:wanted({code='yps'},1))
for i=1,4 do items[#items+1]=item(i,'vps') end
items[#items+1]=item(5,'yps'); items[#items+1]=item(6,'yps')
assert(not picker:wanted({code='vps'},1) and not picker:wanted({code='yps'},1),'stock limits bound pickup')
assert(not loot.sellable(items[1]) and not loot.sellable(items[5]),'useful stock survives selling')
items[#items+1]=item(7,'vps')
assert(loot.sellable(items[1]),'excess supply stock may be sold')
for _,code in ipairs({'jav','tkf'}) do
  local weapon={code=code,quality=2,width=1,height=3}
  assert(loot.sellable(weapon),'plain vendor weapon is worth selling')
  assert(picker:wanted(weapon,7),'vendor weapon fits while keeping four cells free')
  assert(not picker:wanted(weapon,6),'vendor weapon preserves the four-cell supply budget')
end
assert(not loot.sellable({code='tk1',quality=2,width=1,height=3}),'vendor weapon matching is exact')

-- The first small mana reserve takes priority over configured travel supplies.
items={}
visit=buying({vps=4,mp=10},{'vps','mp'})
visit:tick(me)
assert(buys[#buys]=='mp5','mana reserve precedes stamina even when stamina is ordered first')
items={item(30,'mp1')}; t=t+1000; visit:tick(me)
assert(buys[#buys]=='mp5','fill two reserve slots regardless of potion tier')
items[#items+1]=item(31,'mp1'); t=t+1000; visit:tick(me)
assert(buys[#buys]=='vps','resume configured order once the mana reserve is present')
items={}; visit=buying({vps=4,mp=0},{'vps','mp'})
visit:tick(me)
assert(buys[#buys]=='vps','zero wanted mana must not force a mana purchase')
visit=buying({vps=4,mp=1},{'vps','mp'})
visit:tick(me)
assert(buys[#buys]=='mp5')
items={item(32,'mp1')}; t=t+1000; visit:tick(me)
assert(buys[#buys]=='vps','mana reserve never inflates a one-potion target')
items={}; visit=buying({vps=4,mp=10},{'vps','mp'})
visit:tick(me)
local reserve_buys=#buys
t=t+1000; visit:tick(me)
assert(#buys==reserve_buys,'refused reserve requests must not spend the budget on optional stock')
local price=town.price
town.price=function(i) return i.code:sub(1,2)=='mp' and 600 or 10 end
visit=buying({vps=4,mp=10},{'vps','mp'}); visit:tick(me)
assert(#buys==reserve_buys,'unaffordable reserve saves cash instead of buying optional stock')
town.price=price

-- Scarce cash buys the missing attack/heal reserve before scrolls or stamina.
do
  local buy=town.buy
  stock[#stock+1]={id=98,code='tsc'}
  town.price=function(i)
    if i.code=='tsc' then return 100 end
    if i.code=='vps' then return 25 end
    if i.code:sub(1,2)=='mp' then return 60 end
    return 30
  end
  town.buy=function(_,potion)
    buys[#buys+1]=potion.code
    me.gold=me.gold-town.price(potion)
    items[#items+1]=item(100+#items,potion.code)
  end
  me.gold=47; items={item(41,'hp1'),item(42,'hp1'),item(43,'vps'),item(44,'vps')}
  visit=buying({mp=10,hp=4,vps=4},{'mp','vps','hp'})
  local before=#buys; visit:tick(me)
  assert(#buys==before and me.gold==47,'47 gold with an empty mana belt must be saved, not spent on stamina')
  items={item(40,'mp1'),item(41,'vps'),item(42,'vps'),item(43,'vps')}
  me.gold=150
  visit=buying({mp=10,hp=4,vps=4,yps=2,tsc=1},{'vps','mp','hp','yps'})
  local n=#buys
  for i=1,3 do visit:tick(me); t=t+1000 end
  assert(buys[n+1]=='tsc' and buys[n+2]=='hp5' and #buys==n+2,
    'a way home is bought first, then what reserve the rest affords, before optional supplies')
  assert(me.gold==20,'the scroll and one heal must leave the expected budget')
  items={item(60,'mp1'),item(61,'mp1'),item(62,'hp1'),item(63,'hp1')}
  me.gold=250
  visit=buying({mp=10,hp=4,vps=4,tsc=1},{'mp','vps','hp'})
  n=#buys
  for i=1,4 do visit:tick(me); t=t+1000 end
  assert(buys[n+1]=='tsc' and buys[n+2]=='mp5' and buys[n+3]=='mp5' and buys[n+4]=='vps',
    'after basic reserves and a portal, campaign cash buys mana before optional stamina')
  items={}; me.gold=150
  visit=buying({hp=4,vps=4,tsc=1},{'vps','hp'})
  n=#buys
  visit:tick(me); t=t+1000; visit:tick(me); t=t+1000
  assert(buys[n+1]=='tsc' and buys[n+2]=='hp5','melee callers buy the scroll, then healing without forced mana')
  items={item(50,'junk')}; items[1].width,items[1].height=10,4
  me.gold=500; visit=buying({mp=2,hp=2,tsc=1},{'mp','hp'})
  n=#buys; visit:tick(me)
  assert(#buys==n,'full inventory must not repeat reserve or scroll purchases')
  town.price,town.buy=price,buy
end

-- Trade pacing follows ownership acknowledgements, with one request in flight.
do
  items={}; me.gold=500
  visit=buying({vps=2,yps=1},{'vps','yps'})
  local n=#buys
  visit:tick(me)
  for i=1,9 do t=t+40; visit:tick(me) end
  assert(#buys==n+1 and not visit.buy_refused.vps,'late purchase reply is neither duplicated nor refused early')
  items={item(200,'vps')}
  t=t+40; visit:tick(me)
  assert(#buys==n+2 and buys[#buys]=='vps','late acknowledged purchase continues toward stock')
  items[#items+1]=item(201,'vps')
  t=t+40; visit:tick(me)
  assert(#buys==n+3 and buys[#buys]=='yps',
    'another kind is not an identical request: it goes as soon as the last purchase is acknowledged')
  -- Another kind arriving, or a changed gold balance, cannot acknowledge yps.
  items[#items+1]=item(202,'vps'); me.gold=490
  t=t+400; visit:tick(me)
  assert(#buys==n+3 and visit.buy_pending,'only the requested carried kind acknowledges a purchase')
  t=t+1; visit:tick(me)
  assert(#buys==n+3 and visit.buy_refused.yps and visit.step=='belt','refused purchase finishes finitely without duplicate stock')

  items={}; visit=buying({mp=2,vps=4},{'vps','mp'})
  n=#buys; visit:tick(me)
  t=t+400; visit:tick(me)
  assert(#buys==n+1 and visit.buy_pending,'missing reserve waits for acknowledgement')
  t=t+1; visit:tick(me)
  assert(#buys==n+1 and visit.buy_refused.mp and visit.step=='belt','refused reserve preserves optional supply budget')

  local sells={}
  town.sell=function(_,sold) sells[#sells+1]=sold.id; me.gold=me.gold+town.price(sold); return true end
  local function sale(id)
    local result=item(id,'jav'); result.quality=2; result.height=3; return result
  end
  items={sale(210),sale(211),sale(212)}
  visit=buying({},{}); visit.step='sell'
  visit:tick(me)
  for i=1,9 do t=t+40; visit:tick(me) end
  assert(#sells==1 and visit.step=='sell','request success cannot acknowledge a sale or skip remaining loot')
  table.remove(items,1)
  t=t+40; visit:tick(me)
  assert(#sells==2 and sells[2]==211,'late sale acknowledgement permits the next item')
  table.remove(items,1)
  t=t+40; visit:tick(me)
  assert(#sells==3 and sells[3]==212,'each sale is of another item, so none waits out the identical-request window')
  t=t+400; visit:tick(me)
  assert(#sells==3 and visit.sell_pending,'sale is not refused before its acknowledgement deadline')
  items[#items+1]=sale(213)
  t=t+1; visit:tick(me)
  assert(#sells==4 and sells[4]==213 and visit.sell_refused[212],'refused sale skips only that identity')
  t=t+401; visit:tick(me)
  assert(#sells==4 and visit.step=='belt','refused sales finish finitely without repeat requests')
  town.sell=nil

  -- The visit timeout must still settle the stash-owned cursor before closing.
  local closes=0
  local close=town.close
  town.close=function() closes=closes+1 end
  visit=buying({},{}); visit.started=t-90001
  local settled=false
  visit.stasher.settle=function(_,_,abandon)
    assert(abandon); if not settled then return 'busy' end
  end
  assert(visit:tick(me)=='busy' and closes==0,'timeout waits for owned cursor recovery')
  settled=true
  assert(visit:tick(me)=='busy' and closes==0,'a closed vendor requires no teardown after cursor recovery')
  assert(visit:tick(me)=='done','timeout completes after confirmed closure')
  town.close=close
end


-- The real high-resolution clock advances between calls within one Lua tick.
do
  local clock=charon.now
  charon.now=function() t=t+0.01; return t end
  items={}; me.gold=500
  visit=buying({vps=2},{'vps'})
  local n=#buys; visit:tick(me)
  items={item(220,'vps')}; t=t+241; visit:tick(me)
  assert(#buys==n+2,'fractional advancing clocks must permit acknowledged purchases after 240ms')
  items={item(221,'mp1'),item(222,'mp1'),item(223,'hp1'),item(224,'hp1')}
  visit=buying({mp=3,hp=2,tsc=1},{'mp','hp'})
  n=#buys; visit:tick(me)
  assert(buys[n+1]=='tsc')
  items[#items+1]=item(225,'tsc'); t=t+241; visit:tick(me)
  assert(#buys==n+2 and buys[n+2]=='mp5','scroll acknowledgement permits the next request after 240ms with a live clock')
  local sells=0
  town.sell=function(seller,sold) sells=sells+1; me.gold=me.gold+town.price(sold,seller,'sell') end
  items={item(226,'jav'),item(227,'jav')}
  visit=buying({},{}); visit.step='sell'; visit:tick(me)
  table.remove(items,1); t=t+241; visit:tick(me)
  assert(sells==2,'sale acknowledgement permits the next request after 240ms with a live clock')
  town.sell=nil; charon.now=clock
end

-- Item and balance replies arrive independently; do not spend stale vendor gold.
do
  local buy,price=town.buy,town.price
  local requests,sales=0,0
  town.price=function() return 60 end
  town.buy=function() requests=requests+1 end
  town.sell=function() sales=sales+1 end
  items={}; me.gold,me.stash_gold=51,60
  visit=buying({mp=2},{'mp'})
  visit:tick(me)
  items={item(230,'mp1')}
  t=t+120; visit:tick(me)
  assert(requests==1 and visit.buy_pending and visit.step=='buy','inventory-first purchase must wait for its debit')
  t=t+120; visit:tick(me)
  assert(requests==1,'stale combined balance must not fund a second mana potion')
  me.stash_gold=0
  t=t+40; visit:tick(me)
  assert(requests==1 and visit.step=='belt','updated carried plus stash balance decides actual affordability')

  -- A debit larger than the quote also settles; equality is unnecessary.
  items={}; me.gold=200
  visit=buying({vps=2},{'vps'}); visit:tick(me)
  items={item(231,'vps')}; me.gold=139
  t=t+240; visit:tick(me)
  assert(requests==3,'a balance below the expected post-purchase amount permits progress')

  items={item(232,'jav')}; me.gold=1
  visit=buying({mp=1},{'mp'}); visit.step='sell'; visit:tick(me)
  items={}
  t=t+120; visit:tick(me)
  assert(sales==1 and requests==3 and visit.step=='sell','inventory-first sale must wait before affordability checks')
  me.stash_gold=61
  t=t+120; visit:tick(me)
  assert(requests==4 and visit.step=='buy','sale credit into stash, including a larger balance, funds the next purchase')

  items={}; me.gold,me.stash_gold=200,0
  visit=buying({vps=2},{'vps'}); visit:tick(me)
  items={item(233,'vps')}
  t=t+400; visit:tick(me)
  assert(requests==5 and visit.buy_pending,'received item starts its gold settlement phase')
  t=t+1200; visit:tick(me)
  assert(requests==5 and visit.buy_pending,'thirty settlement frames remain within the reply allowance')
  t=t+40; visit:tick(me)
  assert(requests==5 and visit.step=='belt' and not visit.buy_refused.vps and not visit.buy_pending,
    'missing debit ends trading finitely without calling the received purchase refused')

  items={item(234,'jav'),item(235,'jav')}
  visit=buying({mp=1},{'mp'}); visit.step='sell'; visit:tick(me)
  table.remove(items,1)
  t=t+400; visit:tick(me)
  assert(sales==2 and visit.sell_pending,'received sale starts its gold settlement phase')
  t=t+1200; visit:tick(me)
  assert(sales==2 and visit.sell_pending,'a received sale waits through the bounded vitals cycle')
  t=t+40; visit:tick(me)
  assert(sales==2 and requests==5 and visit.step=='belt' and not visit.sell_refused[234] and not visit.sell_pending,
    'missing credit ends trading without another sale or stale affordability check')

  town.price=function() return 0 end
  items={}; visit=buying({vps=2},{'vps'}); visit:tick(me)
  items={item(236,'vps')}; t=t+240; visit:tick(me)
  assert(requests==7,'zero-price purchase needs no balance change')
  items={item(237,'jav'),item(238,'jav')}
  visit=buying({},{}); visit.step='sell'; visit:tick(me)
  table.remove(items,1); t=t+240; visit:tick(me)
  assert(sales==4,'zero-price sale needs no balance change')
  town.buy,town.price,town.sell=buy,price,nil
end

items={item(10,'yps'),item(11,'yps'),item(12,'yps')}
assert(not services.prepare_antidote(me) and uses==0,'no town antidote use')
me.in_town=false
assert(services.prepare_antidote(me) and uses==1)
t=t+100; assert(services.prepare_antidote(me) and uses==1,'wait for acknowledgement')
table.remove(items,1)
package.loaded['lib.services']=nil
services=require('lib.services')
t=t+1500; assert(services.prepare_antidote(me) and uses==2,'reload retains pending acknowledgement')
table.remove(items,1)
t=t+1500; assert(not services.prepare_antidote(me) and uses==2,'at most two acknowledged doses')
for i=1,20 do t=t+1000; assert(not services.prepare_antidote(me)) end
assert(uses==2,'do not consume every tick after preparation')
t=t+60000
local before=uses
for i=1,12 do services.prepare_antidote(me); t=t+1500 end
assert(uses-before<=6 and not services.prepare_antidote(me),'refused use has cooldown and bounded total wait')
me.alive=false; t=t+60000
assert(not services.prepare_antidote(me),'dead players cannot prepare')
do
  local t,escapes=10000,0
  charon={game_id=function() return 1 end,now=function() return t end}
  game={belt_slot=function() return nil end,items=function() return {} end,ui=function(name)
    if name then return name=='quest_log' end
    return {quest_log=true}
  end}
  act={key=function() escapes=escapes+1 end}
  local visit=require('lib.services').new()
  visit.step='belt'
  visit.stasher={wanted=function() return false end}
  assert(visit:tick({in_town=true,alive=true})=='done' and escapes==0,
    'quest notification alone must not open the pause menu')
end
do
  local world=require('lib.world')
  local carried={}
  for id=1,4 do carried[id]={id=id,code='hp1',location='belt'} end
  carried[5]={id=5,code='mp1',location='container',page=0}
  game.items=function() return carried end
  game.ui=function() return false end
  act.to_belt=function() error('full starter belt must not receive a transfer') end
  game.belt_slot=function() return nil end
  assert(world.starter_belt_full())
  local visit=services.new()
  visit.step='belt'; visit.stasher={wanted=function() return false end}
  assert(visit:tick({in_town=true,alive=true})=='done','full starter belt must not delay leaving town')
  carried[#carried+1]={location='equipped',body_location=8}
  assert(not world.starter_belt_full(),'equipped belt rows must not be guessed from starter capacity')
end
do
  -- Eligible requests still need their receipts; an unproved kind is bounded.
  charon={game_id=function() return 1 end,now=function() return t end}
  local carried={{id=300,location='equipped',body_location=8}}
  for id=301,318 do
    local code=id<307 and 'hp1' or id<313 and 'mp1' or 'rvs'
    carried[#carried+1]=item(id,code)
  end
  game.items=function() return carried end
  game.ui=function() return false end
  game.belt_slot=function() return 0 end
  local sends={}
  act.to_belt=function(potion) sends[#sends+1]=potion.id end
  local visit=services.new()
  visit.step='belt'; visit.stasher={wanted=function() return false end}
  for i=1,4 do
    local status=visit:tick({in_town=true,alive=true})
    assert(status==(i==4 and 'done' or 'busy'))
    t=t+700
  end
  assert(#sends==3,'full equipped belt attempts at most one potion of each kind')
  -- A later pass resets kind refusals but keeps each item's retry cooldown.
  visit.step='belt'; visit:tick({in_town=true,alive=true})
  assert(#sends==4 and sends[4]~=sends[1],'later visit retries the kind without flooding the same item')
  t=t+700
  visit:tick({in_town=true,alive=true})
  t=t+700
  visit:tick({in_town=true,alive=true})
  t=t+700
  assert(visit:tick({in_town=true,alive=true})=='done')
  visit.step='belt'; visit:tick({in_town=true,alive=true})
  assert(sends[#sends]~=sends[1],'unanswered original item remains reserved beyond its retry cooldown')

  t=t+700 -- the previous pending transfer reaches its explicit failure before this fresh visit
  carried={{id=320,location='equipped',body_location=8},item(321,'hp1'),item(322,'hp1')}
  sends={}
  visit=services.new(); visit.step='belt'; visit.stasher={wanted=function() return false end}
  visit:tick({in_town=true,alive=true})
  t=t+300; visit:tick({in_town=true,alive=true})
  assert(#sends==1 and visit.belt_pending,'fresh ticks wait for the belt receipt')
  carried[2].location='belt'
  t=t+40; visit:tick({in_town=true,alive=true})
  assert(#sends==2 and sends[2]==322,'proved belt receipt permits the next transfer without a settling delay')
  carried[3].location='belt'
  t=t+700
  assert(visit:tick({in_town=true,alive=true})=='done' and #sends==2,'successful transfers finish once inventory potions are gone')
end
do
  game.items=function() return {} end
  game.ui=function() return false end
  local visit=services.new({},{})
  local stashed=0
  visit.stasher={wanted=function() return true end,tick=function() stashed=stashed+1; return 'done' end}
  visit.talk=function() error('a stash-only visit must not walk to Akara') end
  assert(visit:tick({in_town=true,life=100,max_life=100,mana=100,max_mana=100,gold=500})=='done' and stashed==1)
end
print('supply regressions passed')


-- Exact potion ownership survives Lua reload and proves each phase from client items.
do
  local original={game=game,town=town,act=act,charon=charon,store=store}
  local gear=require 'lib.gear'
  local free_cell=gear.free_cell
  gear.free_cell=function() return 3,1 end
  local supplies=require 'lib.supplies'
  local ledger,epoch,t,items,sent,merc,me,trace,sequence
  local function reset()
    ledger,epoch,t,items,sent={},71,10000,{}, {use=0,lift=0,hand=0,place=0}
    me={id=7,name='Ownership',alive=true,in_town=false,cursor_item=false}
    merc={id=9,dead=false,life_percent=40}
    trace,sequence={},0
    charon={now=function() return t end,frame=function() return t end,game_id=function() return epoch end}
    store={get=function(k) return ledger[k] end,set=function(k,v) ledger[k]=v end}
    game={me=function() return me end,items=function() return items end,state=function() return false end,
      cursor_trace=function() return trace,t,sequence end}
    town={mercenary=function() return merc end,mercenary_drink=function() sent.hand=sent.hand+1; return true end}
    act={ready=function() return true end,use_item=function() sent.use=sent.use+1 end,
      use_belt=function(slot,for_merc) sent.use=sent.use+1; sent.slot,sent.for_merc=slot,for_merc end,
      pick_item=function() sent.lift=sent.lift+1 end,
      place_item=function(_,_,x,y) sent.place=sent.place+1; sent.x,sent.y=x,y end}
  end
  local function potion(id,code,location,x)
    return {id=id,class_id=10,code=code or 'hp1',location=location or 'container',page=0,grid_x=x or 0,grid_y=0,width=1,height=1}
  end
  local function destroyed(fields)
    sequence=sequence+1
    local event={sequence=sequence,game=epoch,frame=t,player=me.id,item=100,class_id=10}
    for key,value in pairs(fields or {}) do event[key]=value end
    trace[#trace+1]=event
  end
  local function handoff()
    items={potion(100)}
    assert(supplies.use(me,items[1],'merc_heal',merc))
    items[1].location='cursor'; me.cursor_item=true; t=t+40; supplies.poll(me,'merc_heal')
    t=t+40; supplies.poll(me,'merc_heal')
  end
  for _,compact in ipairs{false,true} do
    reset()
    t=compact and 22000 or 21000
    local read_full,reads=game.items,0
    if compact then
      game.items=function() error('supplies asked for full item descriptions') end
      game.inventory_slots=function()
        reads=reads+1
        local rows={}
        for i,source in ipairs(read_full()) do
          local row={}
          for _,key in ipairs{'id','type_id','class_id','code','mode','location','page','grid_x','grid_y','width','height'} do
            row[key]=source[key]
          end
          rows[i]=row
        end
        return rows
      end
    end
    local item=potion(100)
    item.type_id,item.width,item.height,item.name=4,2,3,'Healing Potion'
    items={item,potion(101,'mp2','belt'),potion(102,'yps','cursor'),potion(103,'tsc')}
    items[4].page=4
    local counts=supplies.carried()
    assert(counts.hp==1 and counts.mp==1 and counts.yps==0 and counts.tsc==0 and counts.codes.mp2==1)
    table.remove(items,3) -- The unrelated cursor item is put away before taking ownership.
    act.pick_item=function(row)
      assert(row.id==100 and row.type_id==4 and row.location=='container')
      if compact then assert(row.name==nil) end
      sent.lift=sent.lift+1
    end
    act.place_item=function(row,page,x,y)
      assert(row.id==100 and row.type_id==4 and row.location=='cursor' and page=='inventory')
      sent.place=sent.place+1
      sent.x,sent.y=x,y
    end
    gear.free_cell=function(w,h) assert(w==2 and h==3); return 3,1 end
    assert(not compact or reads==1)
    assert(supplies.use(me,item,'merc_heal',merc) and sent.lift==1)
    item.location='cursor'; me.cursor_item=true
    local reads_after_send=reads
    assert(supplies.carried()==counts and reads==reads_after_send,'counts keep their existing same-tick cache')
    merc.dead=true
    t=t+40
    assert(supplies.carried().hp==0,'the next count reads the current cursor')
    assert(supplies.poll(me,'merc_heal')=='pending' and sent.hand==0 and sent.place==0)
    t=t+40
    assert(supplies.poll(me,'merc_heal')=='pending' and sent.place==1)
    item.location,item.grid_x,item.grid_y='container',2,1
    me.cursor_item=false
    t=t+40
    assert(supplies.poll(me,'merc_heal')=='pending','a different slot cannot prove return')
    item.grid_x=3
    t=t+40
    local state,receipt=supplies.poll(me,'merc_heal')
    assert(state=='done' and not receipt.consumed and sent.lift==1 and sent.place==1)
    assert(supplies.poll(me,'merc_heal')==nil and not supplies.cursor_owned(me))
  end
  gear.free_cell=function() return 3,1 end
  reset(); items={potion(100,'yps')}
  assert(supplies.use(me,items[1],'antidote') and sent.use==1 and not supplies.available(items[1],me))
  package.loaded['lib.supplies']=nil; supplies=require 'lib.supplies'
  t=t+40; assert(supplies.poll(me,'antidote')=='pending' and sent.use==1,'reload retains the exact pending request')
  items={}; t=t+40
  local state,receipt=supplies.poll(me,'antidote')
  assert(state=='done' and receipt.id==100 and receipt.consumed and supplies.poll(me,'antidote')==nil,
    'one exact disappearance yields one receipt')
  items={potion(100,'yps')}; assert(supplies.use(me,items[1],'antidote'))
  epoch=epoch+1; items={potion(100,'yps')}
  assert(supplies.available(items[1],me) and supplies.poll(me,'antidote')==nil,'new-game GUID reuse is neither claimed nor credited')
  for key in pairs(ledger) do assert(not key:find('^supplies%.potion%.%d+%.'),'old-game item fields must be removed during scope reset') end

  reset(); items={potion(100),potion(101)}
  assert(supplies.use(me,items[1],'health') and not supplies.use(me,items[2],'health'),
    'only one ordinary consume per kind can be actively pending')
  t=t+440; assert(supplies.poll(me,'health')=='failed')
  assert(not supplies.available(items[1],me) and supplies.use(me,items[2],'health') and sent.use==2,
    'an unanswered item remains quarantined while an alternative dose stays usable')
  table.remove(items,1); t=t+40
  assert(supplies.poll(me,'health')=='done' and supplies.poll(me,'health')=='pending',
    'late old consumption is receipted once without consuming the new request')

  reset(); items={potion(100)}
  act.to_belt=function() sent.belt=(sent.belt or 0)+1 end
  assert(supplies.belt(me,items[1]) and sent.belt==1 and not supplies.use(me,items[1],'health'),
    'a pending exact belt transfer excludes consumption of the same still-visible inventory dose')
  t=t+440; assert(supplies.poll(me,'belt')=='failed' and not supplies.available(items[1],me))
  items[1].location='belt'; t=t+40
  state,receipt=supplies.poll(me,'belt')
  assert(state=='done' and not receipt.consumed and sent.belt==1 and supplies.available(items[1],me),
    'a late exact belt receipt releases the claim without another transfer or a consumption credit')
  assert(supplies.use(me,items[1],'health') and not supplies.belt(me,items[1]),
    'a pending exact drink also excludes transfer selection in the other direction')

  reset(); items={potion(100)}
  me.life,me.max_life,me.mana,me.max_mana,me.class,me.x,me.y=20,100,100,100,'sorceress',0,0
  merc.life_percent=100
  local threatened=require('lib.combat').new({})
  local transfer_count=0
  game.belt_slot=function() return 0 end
  act.to_belt=function() transfer_count=transfer_count+1 end
  threatened:refill_belt(me)
  assert(transfer_count==1 and not supplies.available(items[1],me))
  items[1].location='belt'; items[1].grid_x=0; t=t+40
  threatened.observe_life=function() end
  threatened.observe_missiles=function() end
  threatened.spend_points=function() end
  threatened.threat=function() return true end
  threatened:upkeep(me)
  assert(sent.use==1 and sent.slot==0 and transfer_count==1
    and supplies.poll(me,'belt')==nil and not supplies.available(items[1],me),
    'a threat-frame exact belt receipt is drained before emergency drinking, without a second transfer or receipt')

  reset(); items={potion(100)}
  assert(supplies.use(me,items[1],'merc_heal',merc) and sent.lift==1)
  t=t+40; assert(supplies.poll(me,'merc_heal')=='pending' and sent.hand==0)
  items[1].location='cursor'; me.cursor_item=true; t=t+40
  assert(supplies.poll(me,'merc_heal')=='pending' and sent.hand==0,'exact cursor receipt finishes only the lift')
  t=t+40; assert(supplies.poll(me,'merc_heal')=='pending' and sent.hand==1)
  t=t+440; assert(supplies.poll(me,'merc_heal')=='failed' and sent.place==0
    and supplies.cursor_owned(me) and not supplies.available(items[1],me),'an unanswered handoff never rolls back or releases its cursor owner')
  package.loaded['lib.supplies']=nil; supplies=require 'lib.supplies'
  items={}; destroyed(); me.cursor_item=false; me.in_town=true; t=t+40
  supplies.upkeep(me)
  assert(not supplies.cursor_owned(me),'town upkeep settles the durable owner without generic cursor adoption')
  items={potion(101)}
  act.to_belt=function() sent.belt=(sent.belt or 0)+1 end
  assert(supplies.belt(me,items[1]) and sent.belt==1,'an unpolled completed cursor receipt cannot block another inventory request')
  state,receipt=supplies.poll(me,'merc_heal')
  assert(state=='done' and receipt.consumed and sent.hand==1 and sent.place==0,
    'same-game reload can receive a late handoff without resending')

  for _,refuse_return in ipairs{false,true} do
    reset(); items={potion(100)}
    town.mercenary_drink=function() sent.hand=sent.hand+1; return false end
    act.place_item=function(_,_,x,y) sent.place=sent.place+1; sent.x,sent.y=x,y; return not refuse_return end
    assert(supplies.use(me,items[1],'merc_heal',merc))
    items[1].location='cursor'; me.cursor_item=true; t=t+40; supplies.poll(me,'merc_heal')
    t=t+40; assert(supplies.poll(me,'merc_heal')=='pending' and sent.hand==1)
    t=t+40; supplies.poll(me,'merc_heal')
    assert(sent.place==1 and not supplies.available(items[1],me),'rollback send retains ownership, including explicit refusal')
    t=t+440; assert(supplies.poll(me,'merc_heal')=='failed' and not supplies.available(items[1],me))
    items[1].location='container'; items[1].grid_x=sent.x; items[1].grid_y=sent.y; me.cursor_item=false; t=t+40
    state,receipt=supplies.poll(me,'merc_heal')
    assert(state=='done' and not receipt.consumed and supplies.available(items[1],me),
      'only exact returned placement releases rollback ownership and never credits a drink')
  end

  reset(); items={potion(100,'hp1','belt',0),potion(101,'hp1','belt',1),potion(102,'hp1','belt',2)}
  local fighter=require('lib.combat').new({})
  assert(supplies.use(me,items[1],'health'))
  t=t+40; fighter:tend(me)
  assert(sent.use==2 and sent.slot==1 and sent.for_merc and not fighter.tended_at,
    'hireling care excludes the exact delayed player drink and does not credit its own send')
  table.remove(items,1); t=t+40; supplies.poll(me,'health'); fighter:tend(me)
  assert(not fighter.tended_at,'player consumption cannot prove the different reserved hireling dose')
  table.remove(items,1); t=t+40; fighter:tend(me)
  assert(fighter.tended_at==t,'only the exact hireling dose disappearance advances its care timer')

  reset(); items={potion(100,'yps'),potion(101,'yps'),potion(102,'yps'),potion(103,'yps')}
  fighter=require('lib.combat').new({})
  game.state=function(kind) return kind=='monster' end
  act.pick_item=function(item) sent.lift=sent.lift+1; sent.lift_item=item.id end
  assert(services.prepare_antidote(me) and sent.use==1)
  t=t+40; fighter:tend(me)
  assert(sent.lift_item==101 and not fighter.cured_at,
    'the pending player antidote is never lifted for the hireling even while still visible')
  table.remove(items,1); t=t+40; services.prepare_antidote(me)
  local budget='services.antidote.'..epoch..'.'..me.id..'.'..me.name..'.count'
  assert(ledger[budget]==1 and not fighter.cured_at,'only the player-owned antidote credits the player budget')
  package.loaded['lib.services']=nil
  local reloaded_services=require 'lib.services'
  t=t+40; reloaded_services.prepare_antidote(me)
  assert(ledger[budget]==1,'reload cannot credit the old player antidote twice')
  epoch=epoch+1
  items={potion(100,'yps')}; me.cursor_item=false
  assert(reloaded_services.prepare_antidote(me) and ledger['services.antidote.'..epoch..'.'..me.id..'.'..me.name..'.count']==0,
    'a new game starts a new antidote budget without attributing a reused GUID')

  reset(); items={potion(100,'yps'),potion(101,'yps'),potion(102,'yps'),potion(103,'yps')}
  game.inventory_slots=game.items
  game.items=function() error('antidote selection should only need inventory slots') end
  assert(services.prepare_antidote(me) and sent.use==1)
  t=t+440; assert(services.prepare_antidote(me) and sent.use==2)
  for _=1,3 do t=t+440; assert(not services.prepare_antidote(me) and sent.use==2) end
  assert(supplies.outstanding(me,'antidote')==2,'two unanswered sends exhaust the preparation allowance')
  table.remove(items,1); t=t+40
  assert(not services.prepare_antidote(me) and sent.use==2 and supplies.outstanding(me,'antidote')==1)
  package.loaded['lib.services']=nil; reloaded_services=require 'lib.services'
  t=t+40; assert(not reloaded_services.prepare_antidote(me) and sent.use==2)
  table.remove(items,1); t=t+40
  assert(not reloaded_services.prepare_antidote(me) and sent.use==2
    and supplies.outstanding(me,'antidote')==0,'late exact receipts shift potential doses to credits without adding allowance')

  reset(); items={potion(100,'yps'),potion(101,'yps'),potion(102,'yps')}
  act.use_item=function(item) sent.use=sent.use+1; return item.id~=100 end
  assert(services.prepare_antidote(me) and sent.use==2 and supplies.available(items[1],me)
    and supplies.outstanding(me,'antidote')==1,'explicit pre-send refusal leaves allowance for a different potion')
  t=t+440
  assert(services.prepare_antidote(me) and sent.use==3 and supplies.outstanding(me,'antidote')==2,
    'the explicitly refused item cannot starve another usable antidote or consume a dose allowance')

  reset(); items={potion(100,'yps')}
  assert(services.prepare_antidote(me) and sent.use==1)
  me.alive=false; items={}; t=t+40
  supplies.upkeep(me)
  state,receipt=supplies.poll(me,'antidote')
  assert(state=='failed' and receipt.interrupted and sent.use==1,'dead observation quarantines disappearance without another native request')
  package.loaded['lib.supplies']=nil; supplies=require 'lib.supplies'
  me.alive=true; t=t+40
  assert(not services.prepare_antidote(me) and supplies.poll(me,'antidote')=='failed'
    and ledger['services.antidote.'..epoch..'.'..me.id..'.'..me.name..'.count']==0
    and not supplies.available(potion(100,'yps'),me),'revival/reload cannot turn death disappearance into consumption credit or release')

  for _,known_death in ipairs{false,true} do
    reset(); items={potion(100)}
    assert(supplies.use(me,items[1],'merc_heal',merc))
    items[1].location='cursor'; me.cursor_item=true; t=t+40; supplies.poll(me,'merc_heal')
    t=t+40; supplies.poll(me,'merc_heal')
    local intended=merc
    if known_death then merc.dead=true else merc=nil end
    items={}; destroyed(); me.cursor_item=false; t=t+40; supplies.upkeep(me)
    if known_death then
      state,receipt=supplies.poll(me,'merc_heal')
      assert(state=='failed' and receipt.interrupted and sent.place==0,'known hireling death quarantines an unresolved handed-over item')
    end
    merc=intended; merc.dead=false; t=t+40
    state,receipt=supplies.poll(me,'merc_heal')
    assert((known_death and state=='failed' and not receipt.consumed)
      or (not known_death and state=='done' and receipt.consumed),
      'resurrection cannot retrocredit death, while temporary loss of sight alone is not a death')
  end

  -- Destruction settles cursor ownership independently from hireling delivery.
  reset(); handoff(); merc.dead=true; items={}; me.cursor_item=false; destroyed(); t=t+40
  state,receipt=supplies.poll(me,'merc_heal')
  assert(state=='failed' and receipt.interrupted and not receipt.consumed and receipt.cursor_sequence==1
    and receipt.cursor_disposition=='destroyed' and not supplies.cursor_owned(me)
    and supplies.outstanding(me,'merc_heal')==0 and not supplies.available(potion(100),me)
    and supplies.available(potion(101),me),'exact destruction releases other inventory without a delivery credit or exact-ID reuse')
  act.to_belt=function() sent.belt=(sent.belt or 0)+1 end
  items={potion(101)}; assert(supplies.belt(me,items[1]) and sent.belt==1)
  package.loaded['lib.supplies']=nil; supplies=require 'lib.supplies'
  merc.dead=false; t=t+40
  state,receipt=supplies.poll(me,'merc_heal')
  assert(state=='failed' and not receipt.consumed and not supplies.cursor_owned(me)
    and sent.hand==1 and sent.place==0,'reload and resurrection never retrocredit an interrupted handoff')

  for _,fields in ipairs{{player=8},{game=72},{item=101},{class_id=11},{sequence=0},{sequence=0/0},{frame=1.5}} do
    reset(); handoff(); merc.dead=true; items={}; me.cursor_item=false; destroyed(fields); t=t+40
    supplies.upkeep(me)
    assert(supplies.cursor_owned(me) and not supplies.available(potion(101),me) and sent.hand==1 and sent.place==0,
      'wrong, stale or invalid destruction evidence retains uncertainty')
  end
  for _,failure in ipairs{'missing','no_api','watermark','reset','gapped','window'} do
    reset(); sequence=20; handoff(); merc.dead=true; items={}; me.cursor_item=false
    if failure=='no_api' then game.cursor_trace=nil
    elseif failure=='watermark' then ledger['supplies.potion.100.cursor_watermark']=nil
    elseif failure=='reset' then sequence=0
    elseif failure=='gapped' then sequence=200; destroyed{item=101}
    elseif failure=='window' then game.cursor_trace=function() return {},t,math.huge end end
    package.loaded['lib.supplies']=nil; supplies=require 'lib.supplies'; t=t+40; supplies.upkeep(me)
    assert(supplies.cursor_owned(me) and sent.hand==1 and sent.place==0,
      failure..' cannot invent a destruction receipt or resend/return a sent handoff')
    if failure=='reset' then
      sequence=20; destroyed(); t=t+40; supplies.upkeep(me)
      assert(supplies.cursor_owned(me),'an observed sequence reset stays quarantined after the sequence recovers')
    end
  end
  reset(); handoff(); items={}; me.cursor_item=false; t=t+40
  assert(supplies.poll(me,'merc_heal')=='pending' and supplies.cursor_owned(me),
    'mere absence cannot complete even a normal living-recipient handoff')
  destroyed(); epoch=epoch+1; t=t+40
  assert(supplies.poll(me,'merc_heal')==nil and supplies.available(potion(100),me),
    'a receipt and reused item GUID from an old game cannot own the new game')
  for _,field in ipairs{'player','name'} do
    reset(); handoff(); destroyed(); t=t+40
    if field=='player' then me.id=8 else me.name='OtherCharacter' end
    assert(supplies.poll(me,'merc_heal')==nil and supplies.available(potion(100),me),
      'durable receipt ownership remains scoped to the actual local '..field)
  end
  reset(); handoff(); merc=nil; items={}; me.cursor_item=false; sequence=200; destroyed(); t=t+40
  supplies.upkeep(me)
  assert(not supplies.cursor_owned(me) and supplies.poll(me,'merc_heal')=='pending',
    'a retained exact receipt survives lost older entries and releases the cursor while the recipient is unseen')
  merc={id=9,dead=false}; t=t+40
  state,receipt=supplies.poll(me,'merc_heal')
  assert(state=='done' and receipt.consumed,'normal exact destruction credits only after the intended hireling is observed alive')

  reset(); handoff(); me.alive=false; items={}; me.cursor_item=false; destroyed(); t=t+40; supplies.upkeep(me)
  package.loaded['lib.supplies']=nil; supplies=require 'lib.supplies'; me.alive=true; t=t+40
  state,receipt=supplies.poll(me,'merc_heal')
  assert(state=='failed' and receipt.player_interrupted and not receipt.cursor_disposition and supplies.cursor_owned(me),
    'player death and respawn prevent even an exact new destruction receipt from settling the cursor')
  ledger['supplies.potion.100.player_interrupted']=nil
  package.loaded['lib.supplies']=nil; supplies=require 'lib.supplies'; t=t+40; supplies.upkeep(me)
  assert(supplies.cursor_owned(me),'legacy persisted player-death interruption also remains quarantined')

  reset(); items={potion(100)}; assert(supplies.use(me,items[1],'merc_heal',merc))
  items[1].location='cursor'; me.cursor_item=true; t=t+40; supplies.poll(me,'merc_heal')
  merc.dead=true; t=t+40; supplies.poll(me,'merc_heal'); t=t+40; supplies.poll(me,'merc_heal')
  assert(sent.hand==0 and sent.place==1,'a death before dispatch returns the exact held potion')

  reset(); items={potion(100)}; assert(supplies.use(me,items[1],'merc_heal',merc))
  items[1].location='cursor'; me.cursor_item=true; t=t+40; supplies.poll(me,'merc_heal')
  game.cursor_trace=nil; t=t+40; supplies.poll(me,'merc_heal')
  assert(sent.hand==0,'missing native trace prevents handoff dispatch')

  for _,field in ipairs{'first_sent','waiting_from','state'} do
    reset(); handoff()
    ledger['supplies.potion.100.'..field]=field=='state' and 'idle' or nil
    destroyed(); items={}; me.cursor_item=false
    for _=1,2 do
      package.loaded['lib.supplies']=nil; supplies=require 'lib.supplies'
      for _=1,3 do
        t=t+40; supplies.upkeep(me)
        state,receipt=supplies.poll(me,'merc_heal')
        assert(state=='failed' and receipt.publication_invalid and not receipt.cursor_disposition
          and not receipt.consumed and supplies.cursor_owned(me) and sent.hand==1 and sent.place==0,
          'incomplete durable publication stays quarantined through repeated polls, upkeep and reload')
      end
    end
  end

  reset(); items={potion(100)}
  town.mercenary_drink=function()
    assert(ledger['supplies.potion.100.cursor_watermark']==0 and ledger['supplies.potion.100.sent'],
      'the durable sequence watermark is published before synchronous native dispatch')
    sent.hand=sent.hand+1; destroyed(); items={}; me.cursor_item=false; return true
  end
  assert(supplies.use(me,items[1],'merc_heal',merc))
  items[1].location='cursor'; me.cursor_item=true; t=t+40; supplies.poll(me,'merc_heal')
  t=t+40; supplies.poll(me,'merc_heal')
  package.loaded['lib.supplies']=nil; supplies=require 'lib.supplies'; t=t+40
  state,receipt=supplies.poll(me,'merc_heal')
  assert(state=='done' and receipt.consumed and receipt.cursor_sequence==1 and sent.hand==1,
    'a synchronous receipt survives reload without baselining after send')

  -- Campaign frame 22102: an acknowledged lift still occupies the cursor
  -- while its hireling handoff is in flight; native belt use would do nothing.
  reset(); items={potion(100,'yps'),potion(101,'mp1','belt',0)}
  assert(supplies.use(me,items[1],'merc_cure',merc))
  items[1].location='cursor'; me.cursor_item=true; t=t+40
  assert(supplies.poll(me,'merc_cure')=='pending')
  t=t+40; assert(supplies.poll(me,'merc_cure')=='pending' and sent.hand==1)
  assert(not supplies.use(me,items[2],'mana') and sent.use==0
    and supplies.outstanding(me,'mana')==0 and supplies.available(items[2],me)
    and supplies.poll(me,'mana')==nil,
    'occupied cursor must refuse belt dispatch before reserving/quarantining an unsent dose')
  table.remove(items,1); destroyed(); me.cursor_item=false; t=t+40
  assert(supplies.poll(me,'merc_cure')=='done')
  assert(supplies.use(me,items[1],'mana') and sent.use==1 and sent.slot==0,
    'cleared cursor permits one first belt dispatch, without a cooldown or retry')
  game.state=function() return true end; me.mana=100; t=t+40
  assert(supplies.poll(me,'mana')=='pending' and sent.use==1,
    'binding return, active mana state and rising mana do not prove the exact dose was consumed')
  items={}; t=t+40
  state,receipt=supplies.poll(me,'mana')
  assert(state=='done' and receipt.id==101 and receipt.consumed
    and supplies.poll(me,'mana')==nil and sent.use==1,
    'exact item disappearance completes the one dispatched dose once')
  reset(); items={potion(101,'mp1','belt',0)}; me.cursor_item=true
  assert(not supplies.use(me,items[1],'mana') and sent.use==0 and supplies.available(items[1],me),
    'native cursor restriction also applies to a cursor outside supplies ownership')

  reset(); items={potion(100)}
  assert(supplies.use(me,items[1],'merc_heal',merc))
  items[2]=potion(101,'hp1','belt',0); items[3]=potion(102,'hp2')
  me.life,me.max_life,me.mana,me.max_mana,me.class=20,100,100,100,'sorceress'
  fighter=require('lib.combat').new({})
  fighter:drink(me)
  assert(sent.use==1 and sent.slot==0 and not sent.for_merc and sent.lift==1,
    'health dosing ranks only legal actions and uses a belt dose while loose inventory is blocked by cursor ownership')

  reset(); items={potion(100)}
  assert(supplies.use(me,items[1],'merc_heal',merc))
  me.in_town=true
  local visit=services.new()
  for _,step_name in ipairs{'sell','buy','belt','stash'} do
    visit.step=step_name
    assert(visit:tick(me)=='busy' and sent.lift==1 and sent.use==0 and sent.place==0,
      'an already-active town visit yields before inventory work under the pending consumable cursor owner')
  end
  local deposit=require('lib.stash').new(function() return true end)
  assert(deposit:tick(me)=='busy' and sent.lift==1,'direct stash entry also yields before a second lift while the first is in flight')
  t=t+440
  local ok,why=pcall(visit.tick,visit,me)
  assert(not ok and tostring(why):find('unresolved potion cursor',1,true) and supplies.cursor_owned(me),
    'town reports a failed consumable cursor with its ownership retained')
  ok,why=pcall(deposit.tick,deposit,me)
  assert(not ok and tostring(why):find('unresolved potion cursor',1,true) and sent.lift==1,
    'direct stash entry reports the same failure without issuing another item request')
  me.in_town=false; t=t+40
  assert(visit:tick(me)=='busy' and supplies.cursor_owned(me),'field failure remains a yield rather than a global fatal stop')

  for _,case in ipairs{{'yps','antidote',3},{'vps','stamina',5}} do
    reset()
    me.gold,me.stash_gold=100,0
    for id=100,99+case[3] do items[#items+1]=potion(id,case[1]) end
    assert(supplies.use(me,items[1],case[2]))
    t=t+440; supplies.upkeep(me)
    assert(supplies.poll(me,case[2])=='failed' and not supplies.cursor_owned(me))
    me.in_town=true
    local sold={}
    town.price=function() return 10 end
    town.sell=function(_,item)
      sold[#sold+1]=item.id
      for index,owned in ipairs(items) do if owned.id==item.id then table.remove(items,index); break end end
      me.gold=me.gold+10
    end
    -- (A proved sale lets the visit go straight on, to its close.)
    game.ui=game.ui or function() return false end
    town.close=town.close or function() end
    local visit=services.new({},{}); visit.step,visit.akara='sell',{id=99}
    assert(visit:tick(me)=='busy' and sold[1]==101 and sent.use==1,
      'actual surplus sales exclude the exact quarantined '..case[1]..' while another legal surplus item may sell')
    t=t+40; visit:tick(me)
    state,receipt=supplies.poll(me,case[2])
    assert(state=='failed' and not receipt.consumed and receipt.id==100 and not supplies.available(items[1],me),
      'sale of another item cannot acknowledge or release the claimed '..case[1]..' dose')
  end

  reset(); items={potion(100)}
  act.pick_item=function() sent.lift=sent.lift+1; return false end
  assert(not supplies.use(me,items[1],'merc_heal',merc) and supplies.available(items[1],me),
    'confirmed pre-send lift refusal releases its claim')

  reset(); items={potion(100)}
  store.set=function(k,v)
    if k:find('%.state$') and v=='pending' then error('injected store failure') end
    ledger[k]=v
  end
  assert(not pcall(supplies.use,me,items[1],'health') and sent.use==0,
    'a durable publication failure stops before the actual potion request')

  gear.free_cell=free_cell
  game,town,act,charon,store=original.game,original.town,original.act,original.charon,original.store
end
print('durable consumable ownership checks passed')
