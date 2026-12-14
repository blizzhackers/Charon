-- Town requests send once and complete from client replies, without settling sleeps.
package.path = 'scripts/?.lua;' .. package.path
local services = require 'lib.services'
local old_game, old_town, old_act, old_charon = game, town, act, charon
local old_upgrade, old_liquid = services.upgrade, services.liquid
local fixture_epoch=900
local t, items, shelf, me, ui, sent
local function reset(repair_economy, lean_carry)
  fixture_epoch=fixture_epoch+1
  t, items, shelf, ui, sent = 10000, {}, {}, {}, {}
  me = {in_town=true,alive=true,gold=1000,stash_gold=0,life=40,max_life=40,mana=40,max_mana=40,x=0,y=0}
  charon = {game_id=function() return fixture_epoch end,now=function() return t end}
  game = {belt_slot=function() return 0 end, me=function() return me end, items=function(npc) return npc and shelf or items end,
    ui=function(name) return ui[name] or false end,stat=function() return 0 end}
  town = {close=function() sent.close=(sent.close or 0)+1 end,
    trade=function() sent.trade=(sent.trade or 0)+1; return false end,
    price=function(item) return item.price or 10 end,
    buy=function(_,item) sent.buy=(sent.buy or 0)+1; return item.price or 10 end}
  act = {to_belt=function() sent.belt=(sent.belt or 0)+1; return true end,
    key=function() error('panel closure must not post Escape') end,
    close_panel=function(panel) sent.key=(sent.key or 0)+1 end}
  services.upgrade, services.liquid = nil, nil
  local v = services.new({}, {}, repair_economy, lean_carry)
  v.stasher = {wanted=function() return false end,settle=function() end,finish=function() return 'done' end}
  return v
end
local function tick(v, frames)
  t=t+(frames or 1)*40
  return v:tick(me)
end
local function owned(id, code)
  return {id=id,code=code,class_id=5,location='container',page=0,width=1,height=1}
end

-- Optional potions use only the cells left after the departure stock and loot room.
do
  local function shop()
    local v=reset(false,true)
    v.step,v.akara='buy',{id=90}
    v.wanted,v.order={tsc=1,mp=3,hp=3,vps=1},{'mp','vps','hp'}
    me.gold=5000
    local purchases={}
    town.buy=function(_,item)
      purchases[#purchases+1]=item.code
      items[#items+1]=owned(100+#purchases,item.code)
      me.gold=me.gold-10
      return 10
    end
    for i=1,16 do items[i]=owned(i,'box') end
    return v,purchases
  end
  local function buy_until_closed(v)
    for _=1,80 do
      tick(v)
      if v.closing then return end
    end
    error('the visit never finished its purchase stage')
  end
  local v,purchases=shop()
  shelf={owned(40,'tsc'),owned(41,'mp1'),owned(42,'hp1'),owned(43,'vps')}
  buy_until_closed(v)
  assert(table.concat(purchases,',')=='tsc,mp1,mp1,hp1,hp1,mp1,hp1,vps,mp1,mp1',
    'the portal, both base stocks and ordered supplies precede gold-funded extras')
  local loot=require 'lib.loot'
  assert(40-loot.used_cells()-8 > services.CASH_IN_FREE_CELLS, 'a two-by-four drop fits within the cell budget')
  assert(40-loot.used_cells()-9==services.CASH_IN_FREE_CELLS and not v:short(),
    'extras stop at one cell above the cutoff after the large drop')

  v,purchases=shop()
  shelf={owned(41,'mp1'),owned(42,'hp1'),owned(43,'vps')}
  for i=17,31 do items[i]=owned(i,'box') end
  buy_until_closed(v)
  assert(table.concat(purchases,',')=='mp1,mp1,hp1,hp1,mp1,hp1',
    'base potions can use the loot reserve, and an unavailable portal blocks optional buys')

  v,purchases=shop()
  v.wanted.tsc=2
  shelf={owned(40,'tsc'),owned(41,'mp1'),owned(42,'hp1'),owned(43,'vps')}
  buy_until_closed(v)
  assert(table.concat(purchases,',',1,6)=='tsc,mp1,mp1,hp1,hp1,tsc',
    'the spare portal comes after essentials and before elective potion purchases')
end

do -- A short boss sortie wallet buys missing healing before surplus mana.
  local function purchase_order(balance, ordered)
    local v = reset(false, true)
    v.keep_purchase_order = ordered
    v.step, v.akara = 'buy', { id = 90 }
    v.wanted, v.order = { tsc = 1, hp = 8, mp = 10 }, { 'mp', 'hp' }
    v.base_potion_prices = { hp = 30, mp = 60 }
    me.gold, items = balance, { owned(1, 'tsc'), owned(2, 'hp1'), owned(3, 'hp1') }
    for i = 4, 10 do items[i] = owned(i, 'mp1') end
    shelf = { owned(40, 'hp1'), owned(41, 'mp1') }
    shelf[1].price, shelf[2].price = 30, 60
    local bought = {}
    town.buy = function(_, item)
      bought[#bought + 1] = item.code
      items[#items + 1] = owned(100 + #bought, item.code)
      me.gold = me.gold - item.price
      return item.price
    end
    for _ = 1, ordered and 60 or 25 do
      if v.step ~= 'buy' then break end
      tick(v)
    end
    return table.concat(bought, ',')
  end
  assert(purchase_order(79) == 'hp1,hp1', 'the smaller base is funded when both cannot be bought')
  assert(purchase_order(360) == 'mp1,hp1,mp1,hp1,mp1,hp1,hp1,hp1,hp1',
    'a funded visit interleaves distinct requests and finishes the repeated tail within 25 frames')
  assert(purchase_order(359):sub(1, 7) == 'hp1,hp1', 'fund a short wallet by the most depleted stock first')
  assert(purchase_order(360, true) == 'mp1,mp1,mp1,hp1,hp1,hp1,hp1,hp1,hp1',
    'ordered restocking finishes the preferred stock before spending on the other')
  assert(purchase_order(79, true) == 'hp1,hp1', 'a short wallet still funds the more depleted stock')
end

-- Field financing quotes what the vendor would actually offer for the pack.
do
  reset()
  local loot = require 'lib.loot'
  local sellable, surplus = loot.sellable, loot.surplus
  loot.sellable=function(item) return item.code=='jav' end
  loot.surplus=function(item) return item.code=='orb' end
  local stack, displaced, keeper = owned(1,'jav'), owned(2,'orb'), owned(3,'rin')
  stack.quantity, stack.max_stack = 1, 60
  items={stack,displaced,keeper}
  town.sell_value=function(item)
    assert(item==stack or item==displaced, 'only actual sale candidates may be quoted')
    return item==stack and 25 or 15
  end
  assert(services.sale_value(me)==40, 'sale quotes count surplus gear and use current stack quantities')
  loot.sellable, loot.surplus = sellable, surplus
end

-- Choosing Trade returning false says only that the panel is not visible yet.
do
  local v=reset()
  assert(not v:open_shop({id=90}) and sent.trade==1)
  for _=1,9 do t=t+40; assert(not v:open_shop({id=90}) and sent.trade==1) end
  ui.npc_shop=true
  t=t+40
  assert(v:open_shop({id=90}) and sent.trade==1,'a delayed shop panel proves the single request')
  v=reset()
  assert(not v:open_shop({id=90}))
  t=t+401
  assert(not pcall(function() v:open_shop({id=90}) end) and sent.trade==1,'no shop reply fails without another Trade')
end

-- A Trade request can hide the menu before the shop has appeared.
do
  local v=reset(); v.step='akara'; v.wanted={vps=1}; v.order={'vps'}
  shelf={owned(40,'vps')}; ui.npc_menu=true
  local npc={id=90}
  v.talk=function() assert(ui.npc_menu or ui.npc_shop, 'pending Trade must be polled before talking again'); return npc end
  town.trade=function() sent.trade=(sent.trade or 0)+1; ui.npc_menu=false; return false end
  assert(v:tick(me)=='busy' and sent.trade==1)
  assert(tick(v,1)=='busy' and sent.trade==1)
  ui.npc_shop=true
  tick(v,1)
  assert(sent.trade==1 and sent.buy==1, 'the delayed shop leads to trade without another NPC interaction')
end

-- Closing the vendor must be observed before belt, repair or stash can start.
do
  local v=reset()
  ui.npc_shop=true
  v:finish('belt')
  assert(sent.close==1 and tick(v,1)=='busy' and v.step=='belt')
  ui.npc_shop=false
  assert(tick(v,1)=='done' and sent.close==1,'closure permits immediate progress without 700ms sleep')
  v=reset(); ui.npc_menu=true
  v:finish('belt'); t=t+401
  assert(not pcall(function() v:tick(me) end) and sent.close==1,'unclosed menu fails once')
end

-- Supported panels close synchronously and still require observed completion.
do
  local v=reset(); v.step='belt'; ui.inventory=true
  assert(v:tick(me)=='busy' and sent.key==1)
  assert(tick(v,1)=='busy' and sent.key==1)
  ui.inventory=false
  assert(tick(v,1)=='done' and sent.key==1)
end

-- The opt-in visit defers plain armor while protecting worn gear with other effects.
do
  local v=reset(true)
  local slots=require('lib.gear').SLOT
  local item={id=1,location='equipped',body_location=slots.gloves,quality=2,socketed=false,runeword=false}
  items={item}
  local left=3
  game.stat=function(_,_,stat) return stat==73 and 12 or left end
  assert(services.worn_out()==item and not v:needs(me), 'three of twelve defers only on the opt-in visit')
  left=2
  assert(services.worn_out(true)==item, 'plain armor at or below one fifth still needs repair')
  left=3
  for _,slot in ipairs({slots.belt,slots.right,slots.left}) do
    item.body_location=slot
    assert(services.worn_out(true)==item, 'belt and either hand retain the original repair threshold')
  end
  item.body_location,item.quality=slots.gloves,4
  assert(services.worn_out(true)==item, 'magic armor retains the original threshold')
  item.quality,item.socketed=2,true
  assert(services.worn_out(true)==item, 'socketed armor retains the original threshold')
  item.socketed=false
  game.stat=function(_,_,stat) return stat==73 and 3 or 1 end
  assert(services.worn_out(true)==item, 'a one-point warning does not get deferred')
end

-- The expected post-trade balance governs repair admission at both town boundaries.
do
  local v=reset(true)
  local charsi={id=90,class_id=services.NPC_CLASS.Charsi,x=30,y=0}
  items={{id=1,location='equipped'},{id=2,location='equipped'}}
  game.stat=function(_,id,stat) return stat==73 and 12 or (id==1 and 3 or 10) end
  game.units=function() return {charsi} end
  town.price=function(item,npc,mode)
    assert(npc==charsi and mode=='repair')
    return item.id==1 and 2 or 4
  end
  v:answered({gold=1},2)
  assert(not v:needs(me), 'all damaged equipment is quoted against receipt-owned carried and stash gold')
  v.step='belt'
  v.talk=function() error('an unaffordable repair must not approach Charsi') end
  assert(v:tick(me)=='done' and not sent.repair and not sent.trade)

  v=reset(true)
  v.step,v.repair_since='repair',t
  items={{id=1,location='equipped'}}
  game.stat=function(_,_,stat) return stat==73 and 12 or 3 end
  me.gold,me.stash_gold=1,2
  town.price=function() return 6 end
  v.talk=function() return charsi end
  ui.npc_menu=true
  assert(v:tick(me)=='busy' and sent.close==1 and not sent.trade and not sent.repair)
  ui.npc_menu=false
  assert(tick(v)=='done', 'a newly known counter quote closes the conversation without choosing Trade')
end

-- Ordinary repairs respect the answered balance without opting in to a
-- lower durability trigger or setting aside gold for another scroll.
do
  local v=reset()
  items={{id=79,location='equipped',body_location=3,quality=2,socketed=false,runeword=false}}
  game.stat=function(_,_,stat) return stat==73 and 20 or 5 end
  game.units=function() error('the preflight must not need Charsi') end
  v.scroll_replacement_price=100
  v:answered({gold=2},0)
  assert(v:needs(me), 'older hosts can still visit the smith')
  town.repair_quote=function() return nil,'quests_unavailable' end
  assert(v:needs(me), 'lack of a quote is not evidence of an unaffordable repair')
  local bill=2
  town.repair_quote=function() return bill,{[79]=20} end
  assert(v:needs(me), 'an exact fit at the ordinary wear threshold needs no reserve')
  bill=3
  assert(not v:needs(me), 'the latest receipt rules out the repair despite displayed gold')
  v.step='belt'
  v.talk=function() error('do not walk to Charsi for a bill she cannot pay') end
  assert(v:tick(me)=='done' and not sent.repair and not sent.trade)
end

-- The client can price all equipment before loading the smith. A bow may
-- have a durability stat even when the repair-all operation will ignore it.
do
  local v=reset(true)
  local bill,left,other=37,3,10
  items={{id=1,location='equipped'},{id=79,location='equipped'},{id=3,location='equipped'},owned(91,'tsc')}
  game.stat=function(_,id,stat) return stat==73 and 20 or (id==1 and left or id==79 and 14 or other) end
  game.units=function() error('pricing must not require finding Charsi') end
  local targets={[1]=20,[3]=20}
  town.repair_quote=function() return bill,targets end
  v.scroll_replacement_price=100
  me.gold=136
  assert(not v:needs(me), 'one remaining portal requires gold for its replacement')
  me.gold=137
  assert(v:needs(me), 'the reserve can be met exactly')
  me.gold=37
  items[#items+1]=owned(92,'tsc')
  assert(v:needs(me), 'a spare portal funds the next departure')
  v.step,v.repair_since='repair',t
  ui.npc_shop=true
  v.talk=function() return {class_id=154,id=90} end
  town.repair_all=function() sent.repair=(sent.repair or 0)+1; return bill end
  assert(v:tick(me)=='busy' and sent.repair==1 and not v.repaired)
  left,me.gold=20,0
  assert(tick(v)=='busy' and not v.repaired,'all quoted durability targets still require proof')
  other=20
  assert(tick(v)=='busy' and v.repaired and sent.close==1 and sent.repair==1,
    'the unchanged Short Bow does not block repair proof')

  v=reset(true)
  items={{id=79,location='equipped'},{id=3,location='equipped'}}
  game.stat=function(_,id,stat) return stat==73 and 20 or (id==79 and 1 or 15) end
  town.repair_quote=function() return 5,{[3]=20} end
  assert(not v:needs(me), 'only worn items in the native repair list can trigger a trip')
  town.repair_quote=function() return nil,'inventory_unavailable' end
  assert(not v:needs(me), 'missing inventory evidence cannot authorize a repair')
  town.repair_quote=function() return 14,{[79]=20} end
  v:answered({gold=3},2)
  assert(not v:needs(me), 'a stale displayed balance cannot pay the bill')
  v.step='belt'
  v.talk=function() error('an unaffordable repair must not approach Charsi') end
  assert(v:tick(me)=='done' and not sent.repair)
end

-- A sale may be acknowledged while the character sheet still shows less
-- than the price of the next repair. That stale figure cannot prove a debit.
do
  local function repair(display)
    local v=reset(true)
    v.step,v.repair_since='repair',t
    v.talk=function() return {class_id=154,id=90} end
    ui.npc_shop,me.gold=true,display
    v:answered({gold=800},0)
    items={{id=4,location='equipped'}}
    local life,events=1,{}
    game.stat=function(_,_,stat) return stat==73 and 20 or life end
    game.trade_trace=function() return events,0,#events end
    town.repair_quote=function() return 250,{[4]=20} end
    town.repair_all=function() sent.repair=(sent.repair or 0)+1; return 250 end
    assert(v:tick(me)=='busy' and sent.repair==1)
    life=20
    return v,events
  end
  local v=repair(100)
  assert(tick(v)=='busy' and not v.repaired,'the pre-sale balance is below the target')
  me.gold=550
  assert(tick(v)=='busy' and v.repaired and v:funds(me)==550 and not v.ledger)
  local events
  v,events=repair(550)
  assert(tick(v)=='busy' and not v.repaired,'a coincident old balance is still stale')
  events[1]={sequence=1,direction='in',opcode=0x2A,operation=1,result=2,gold=550}
  assert(tick(v)=='busy' and v.repaired and sent.repair==1)
  v,events=repair(100)
  events[1]={sequence=1,direction='in',opcode=0x2A,operation=0,result=12,gold=800}
  me.gold=550
  assert(tick(v)=='busy' and v.repair_failure and not v.repaired and sent.repair==1)
end

-- All worn repairable items and the vendor debit must be proved independently.
do
  local v=reset()
  v.step,v.repair_since='repair',t
  ui.npc_shop=true
  items={ {id=1,location='equipped'}, {id=2,location='equipped'} }
  local life={[1]=3,[2]=8}
  game.stat=function(_,id,stat) return stat==73 and 12 or life[id] end
  v.talk=function() return {id=90} end
  town.repair_all=function() sent.repair=(sent.repair or 0)+1; return 37 end
  assert(v:tick(me)=='busy' and sent.repair==1 and not v.repaired)
  life[1]=12
  assert(tick(v,1)=='busy' and not v.repaired and sent.repair==1,'one repaired item is not all repaired')
  life[2]=12
  assert(tick(v,1)=='busy' and not v.repaired,'durability replies alone cannot spend stale gold')
  me.gold=963
  assert(tick(v,1)=='busy' and v.repaired and sent.close==1,'all durability plus debit proves repair')
  ui.npc_shop=false
  assert(tick(v,1)=='done' and sent.repair==1)

  v=reset(); v.step,v.repair_since='repair',t; ui.npc_shop=true
  items={{id=1,location='equipped'}}
  game.stat=function(_,_,stat) return stat==73 and 12 or 3 end
  v.talk=function() return {id=90} end
  town.repair_all=function() sent.repair=(sent.repair or 0)+1; return 37 end
  v:tick(me); t=t+401
  local failed=v.repair_pending
  assert(v:tick(me)=='busy' and v.repair_attempted and not v.repaired
    and v.repair_failure=='no answer in 10 frames' and not v.repair_pending
    and failed.state=='failed' and sent.repair==1 and sent.close==1,
    'an optional unanswered repair records failure and closes without claiming success or retry')
  ui.npc_shop=false
  assert(tick(v,1)=='done' and sent.repair==1 and not v.repaired,
    'failed optional repair leaves the visit after proved closure')
  assert(not v:needs(me),'the failed attempt must not invite the same repair again this visit')
end

-- The approach deadline cannot abandon an accepted request or its gold reply.
do
  local function late_repair()
    local v=reset(); v.step,v.repair_since='repair',t-24900; ui.npc_shop=true
    items={{id=50,location='equipped'}}
    local durability=3
    game.stat=function(_,_,stat) return stat==73 and 12 or durability end
    v.talk=function() return {id=90} end
    town.repair_all=function() sent.repair=(sent.repair or 0)+1; return 37 end
    assert(v:tick(me)=='busy' and sent.repair==1)
    return v,function(value) durability=value end
  end
  for _,first in ipairs({'durability','gold'}) do
    local v,restore=late_repair()
    v.talk=function() error('a pending repair must not reopen the conversation') end
    if first=='durability' then restore(12) else me.gold=963 end
    assert(tick(v,3)=='busy' and not v.repaired and not sent.close and sent.repair==1,
      'crossing 25s still waits for the independent '..first..' counterpart')
    assert(v.repair_pending.state=='pending')
    if first=='durability' then me.gold=963 else restore(12) end
    local repair=v.repair_pending
    assert(tick(v,1)=='busy' and v.repaired and sent.close==1 and sent.repair==1,
      'durability and gold together prove the original late repair')
    assert(repair.state=='done' and not v.repair_pending and v.repair_attempted)
  end
  local v=reset(); v.step,v.repair_since='repair',t-25001
  assert(v:tick(me)=='busy' and v.repair_attempted and not v.repaired
    and v.repair_failure=='not reached before approach deadline' and not sent.repair,
    'an expired approach records a failed optional attempt without reporting a repair')
  assert(tick(v,1)=='done' and not sent.repair,'an expired repair approach continues the visit without retry')

  -- The visit deadline also drains the pending action before any teardown.
  local restore
  v,restore=late_repair(); v.started=t-89900
  restore(12)
  assert(tick(v,3)=='busy' and v.repair_pending.state=='pending' and not v.repaired and not sent.close)
  me.gold=963
  local repair=v.repair_pending
  assert(tick(v,1)=='busy' and repair.state=='done' and not v.repair_pending and v.repaired and sent.close==1 and sent.repair==1,
    'the ninety-second visit limit closes only after the owned repair is proved')
  ui.npc_shop=false
  assert(tick(v,1)=='done' and v.repair_attempted and not v.repair_failure)

  v,restore=late_repair(); v.started=t-89900
  local failed=v.repair_pending
  assert(tick(v,3)=='busy' and failed.state=='pending' and not sent.close)
  assert(tick(v,8)=='busy' and failed.state=='failed' and v.repair_attempted and not v.repaired
    and v.repair_failure=='no answer in 10 frames' and not v.repair_pending
    and sent.repair==1 and sent.close==1,'visit timeout drains a failed optional repair before normal closure')
  ui.npc_shop=false
  assert(tick(v,1)=='done' and sent.repair==1)

end

-- A staff purchase cannot be proved by an unrelated inventory arrival.
do
  local v=reset(); v.step,v.akara='buy',{id=90}
  local staff=owned(10,'sst'); staff.name='Attack staff'
  services.upgrade=function() return {item=staff,price=100,adds=2,spare=1000} end
  assert(v:tick(me)=='busy' and sent.buy==1 and v.upgrade_pending)
  items={owned(11,'cap')}; me.gold=900
  assert(tick(v,1)=='busy' and v.upgrade_pending and sent.buy==1)
  items[#items+1]=owned(12,'sst')
  assert(tick(v,1)=='busy' and not v.upgrade_pending and sent.buy==1,'matching staff and debit prove one upgrade')

  v=reset(); v.step,v.akara='buy',{id=90}
  services.upgrade=function() return {item=staff,price=100,adds=2,spare=1000} end
  v:tick(me); items={owned(13,'cap')}; me.gold=900
  t=t+401; v:tick(me)
  assert(sent.buy==1 and v.step=='belt' and not v.upgrade_pending,'unproved staff purchase is never repeated')
end

-- Speed visits only pay for items in hand. A visit may have been planned
-- before she picked them up, and a tome can already hold enough readings.
do
  local function shop(needed)
    local v=reset(false,true)
    v.step,v.akara='buy',{id=90}
    v.readings_needed=function(player) assert(player.gold==me.gold); return needed end
    shelf={owned(20,'ibk'),owned(21,'isc')}
    services.liquid=function() return me.gold end
    return v
  end
  local v=shop(0)
  v.wanted.isc=2
  assert(v:tick(me)=='busy' and v.step=='belt' and not sent.buy,'no speculative tome or stale scroll order')
  v=shop(1)
  assert(v:tick(me)=='busy' and v.buy_pending.kind=='isc' and sent.buy==1)
  me.gold=990
  assert(tick(v,1)=='busy' and v.buy_pending and sent.buy==1,'a debit does not prove a reading')
  items={owned(25,'isc')}
  assert(tick(v,1)=='busy' and not v.buy_pending and v.step=='belt' and sent.buy==1,
    'one unexamined find needs one scroll')
  v=shop(2)
  items={owned(23,'ibk')}; items[1].quantity=2
  assert(v:tick(me)=='busy' and v.step=='belt' and not sent.buy,'use existing charges first')
end

-- Tome ownership and tome quantity are separate purchase acknowledgements.
do
  local v=reset(); v.step,v.akara='buy',{id=90}
  shelf={owned(20,'ibk'),owned(21,'isc')}
  services.liquid=function() return me.gold end
  assert(v:tick(me)=='busy' and sent.buy==1 and v.buy_pending.kind=='ibk')
  items={owned(22,'ibk')}; items[1].quantity=0
  assert(tick(v,1)=='busy' and sent.buy==1,'tome arrival still waits for debit')
  me.gold=990
  tick(v,5)
  assert(sent.buy==2 and v.buy_pending.kind=='isc','tome acquisition permits scroll purchase after wire cadence')
  me.gold=980
  assert(tick(v,1)=='busy' and sent.buy==2,'debit alone cannot prove a scroll in the tome')
  items[1].quantity=1
  tick(v,5)
  assert(sent.buy==3,'increased tome quantity proves its scroll')
end

-- Ineligible inventory potions are not requested or falsely acknowledged.
do
  local v=reset(); v.step='belt'; items={owned(31,'hp1'),owned(32,'mp1')}
  game.belt_slot=function() return nil end
  assert(v:tick(me)=='done' and not sent.belt and not v.belt_pending,
    'a full or incompatible equipped belt finishes without waiting for a request never made')
  v=reset(); v.step='belt'; items={owned(31,'hp1'),owned(32,'mp1')}
  game.belt_slot=function(item) if item.id==32 then return 0 end end
  assert(v:tick(me)=='busy' and sent.belt==1 and v.belt_pending.id==32,
    'an ineligible first potion cannot hide another kind; slot zero is eligible')
  assert(tick(v,1)=='busy' and sent.belt==1 and v.belt_pending,
    'eligibility and a send still do not prove the transfer')
  items[2].location='belt'
  assert(tick(v,1)=='done' and sent.belt==1,'only the client item effect completes the transfer')
end

-- A native belt refusal is not a sent transfer and must not be spammed.
do
  local v=reset(); v.step='belt'; items={owned(30,'hp1'),owned(31,'hp1')}
  act.to_belt=function() sent.belt=(sent.belt or 0)+1; return false end
  v:tick(me)
  assert(tick(v,1)=='done' and sent.belt==1,'native settling refusal finishes one kind without resending')
end

-- Item replies establish acceptance; the separately paced vitals gold reply
-- can follow on server frame 20, without another request or stale spending.
do
  local function transaction(kind)
    local v=reset()
    v.step,v.akara='buy',{id=90}
    local effect, settle, pending
    if kind=='sell' then
      v.step='sell'; items={owned(60,'jav')}; items[1].quality=2
      town.sell=function() sent.sell=(sent.sell or 0)+1 end
      effect=function() items={} end
      settle=function() me.gold=1010 end
    elseif kind=='repair' then
      v.step,v.repair_since='repair',t; ui.npc_shop=true
      items={{id=61,location='equipped'}}
      local durability=3
      game.stat=function(_,_,stat) return stat==73 and 12 or durability end
      v.talk=function() return {id=90} end
      town.repair_all=function() sent.repair=(sent.repair or 0)+1; return 10 end
      effect=function() durability=12 end
      settle=function() me.gold=990 end
    elseif kind=='staff' then
      local staff=owned(62,'sst'); staff.name='Staff'
      services.upgrade=function() return {item=staff,price=10,adds=2,spare=1000} end
      effect=function() items={owned(63,'sst')} end
      settle=function() me.gold=990 end
    else
      v.wanted,v.order={vps=1},{'vps'}; shelf={owned(64,'vps')}
      effect=function() items={owned(65,'vps')} end
      settle=function() me.gold=990 end
    end
    v:tick(me)
    pending=kind=='sell' and v.sell_pending.action or kind=='repair' and v.repair_pending
      or kind=='staff' and v.upgrade_pending or v.buy_pending.action
    local function step()
      t=t+40
      v:tick(me)
      return pending.state
    end
    return v,pending,effect,settle,step
  end
  for _,kind in ipairs({'buy','sell','staff','repair'}) do
    local v,a,effect,settle,step=transaction(kind)
    effect()
    assert(step()=='pending' and a.busy_from,kind..' effect starts settlement on frame one')
    for _=2,19 do assert(step()=='pending' and a.sends==1,kind..' must not retry while gold is pending') end
    settle()
    assert(step()=='done' and a.sends==1,kind..' gold on frame20 completes the single request')

    v,a,effect,settle,step=transaction(kind)
    for _=1,10 do assert(step()=='pending',kind..' has the normal ten-frame answer window') end
    assert(step()=='failed' and a.why=='no answer in 10 frames' and a.sends==1,
      kind..' without an effect fails on frame11')

    v,a,effect,settle,step=transaction(kind)
    effect(); assert(step()=='pending')
    for _=1,30 do assert(step()=='pending' and a.sends==1,kind..' settlement remains bounded') end
    assert(step()=='failed' and a.why=='execution unfinished after 30 frames' and a.sends==1,
      kind..' accepted without gold fails at31 frames after first observed effect')
  end
end

-- Speech is explicit, may be chained, and never requires a synthetic Escape.
do
  local v=reset()
  local npc={id=90,class_id=148,x=0,y=0}
  local dialog, dismissible, lines=nil,false,2
  local retained=false
  game.motion=function()
    return {active=true,pending_action=retained and 1 or 0,queued_action=0x13,pending_type=1,pending_id=npc.id}
  end
  game.units=function() return {npc} end
  town.dialog=function(who) assert(who.id==90); if dialog then return dialog end end
  town.dismiss=function()
    sent.dismiss=(sent.dismiss or 0)+1
    if not dismissible then return false end
    lines=lines-1; dialog=lines>0 and 'speech' or 'menu'
    return true
  end
  act.ready=function() return true end
  act.interact=function() sent.talk=(sent.talk or 0)+1 end
  act.key=function() error('conversation must not post Escape') end
  assert(v:talk(me,'Akara')==nil and sent.talk==1)
  t=t+40; dialog='speech'
  assert(v:talk(me,'Akara')==nil and sent.talk==1 and sent.dismiss==1)
  dismissible=true
  t=t+40; assert(v:talk(me,'Akara')==nil and dialog=='speech')
  t=t+40; assert(v:talk(me,'Akara')==nil and dialog=='menu')
  t=t+40; assert(v:talk(me,'Akara')==npc and sent.talk==1)
  dialog=nil
  assert(v:talk(me,'Akara')==nil and sent.talk==2)
  t=t+440
  assert(not pcall(function() v:talk(me,'Akara') end) and sent.talk==2,
    'unanswered conversation fails once, without a guessed speech or retry flood')

  v=services.new({},{}); npc.x=4; me.mode=6; retained=true
  assert(v:talk(me,'Akara')==nil and sent.talk==3)
  for _=1,15 do t=t+40; assert(v:talk(me,'Akara')==nil) end
  dialog='menu'; t=t+40
  assert(v:talk(me,'Akara')==npc and sent.talk==3,
    'the retained NPC interaction remains pending beyond the response deadline')
  dialog=nil; v=services.new({},{}); assert(v:talk(me,'Akara')==nil)
  t=t+40; v:talk(me,'Akara'); retained=false
  t=t+440
  assert(not pcall(function() v:talk(me,'Akara') end),
    'walking after the NPC interaction is cleared must not renew its reply deadline')
  retained=true
  dialog=nil; v=services.new({},{}); assert(v:talk(me,'Akara')==nil)
  t=t+40; v:talk(me,'Akara')
  t=t+880
  assert(not pcall(function() v:talk(me,'Akara') end), 'a walking approach has a finite execution budget')
  me.mode=1; retained=false
  v=services.new({},{}); npc.x=0
  assert(v:talk(me,'Akara')==nil)
  local before=sent.talk
  dialog='speech'; dismissible=false; t=t+40
  assert(v:talk(me,'Akara')==nil)
  dialog=nil; t=t+40
  assert(v:talk(me,'Akara')==nil)
  t=t+40; assert(v:talk(me,'Akara')==nil and sent.talk==before+1,
    'speech ending naturally before dismissal must not retain a completed action forever')
  local talks=sent.talk
  v=services.new({},{}); ui.npc_menu=true
  assert(v:talk(me,'Akara')==nil and sent.close==1 and sent.talk==talks,
    'another NPC menu is closed before interacting with the intended NPC')
end

-- Optional errands can recover from a lost menu response.
do
  local function missed_menu(repair)
    local v=reset()
    if repair then v.step,v.repair_since='repair',t end
    local npc={id=90,class_id=repair and 154 or 148,x=3.6,y=0}
    local dialog, ready, retained
    game.units=function() return {npc} end
    game.motion=function()
      return {pending_action=retained and 1 or 0,queued_action=0x13,pending_type=1,pending_id=npc.id}
    end
    town.dialog=function(who) assert(who.id==npc.id); return dialog end
    me.life, ready=25,true
    act.ready=function() return ready end
    act.interact=function(who) assert(who.id==npc.id); sent.talk=(sent.talk or 0)+1 end
    assert(tick(v)=='busy' and sent.talk==1)
    assert(tick(v,11)=='busy' and sent.talk==1 and not v.conversation)
    return v, function(value) ready=value end, function(value) retained=value end, function()
      dialog, ui.npc_menu, me.life='menu',true,me.max_life
    end
  end
  local v, set_ready, set_retained, open_menu=missed_menu()
  set_ready(false)
  assert(tick(v)=='busy' and sent.talk==1)
  set_ready(true)
  set_retained(true)
  assert(tick(v)=='busy' and sent.talk==1)
  set_retained(false)
  assert(tick(v)=='busy' and sent.talk==2)
  open_menu()
  assert(tick(v)=='busy' and sent.talk==2 and v.step=='belt' and sent.close==1)

  v, set_ready, set_retained, open_menu=missed_menu()
  open_menu()
  assert(tick(v)=='busy' and sent.talk==1 and v.step=='belt' and sent.close==1,
    'a late menu settles the original conversation before a second send')

  v=missed_menu()
  assert(tick(v)=='busy' and sent.talk==2)
  assert(tick(v,11)=='busy' and sent.talk==2 and v.step=='belt' and not sent.trade)
  tick(v)
  assert(sent.talk==2 and me.life==25, 'an unanswered retry grants no menu or healing')

  v=missed_menu(true)
  assert(tick(v)=='busy' and sent.talk==2)
  assert(tick(v,11)=='busy' and sent.talk==2 and v.step=='belt' and v.repair_failure
    and v.repair_attempted and not v.repaired and not sent.repair)
end

-- The visit deadline drains already-sent operations before closing or completing.
do
  local v=reset(); v.started=t-90001; v.step='stash'
  local ready=false
  local pending=require('lib.action').new {
    name='timeout transfer', send=function() sent.transfer=(sent.transfer or 0)+1 end,
    done=function() return ready end,
  }
  pending:tick(); v.stasher.gold_pending=pending
  v.stasher.finish=function() sent.stash_close=(sent.stash_close or 0)+1; return 'done' end
  assert(v:tick(me)=='busy' and not sent.close and not sent.stash_close)
  ready=true; t=t+40
  assert(v:tick(me)=='busy' and sent.stash_close==1 and sent.transfer==1)
  assert(tick(v)=='done')
  v=reset(); v.started=t-90001; v.step='buy'
  v:purchase(me,owned(40,'mp1'),10,'mp',0)
  v.stasher.finish=function() error('must not close while a purchase is unresolved') end
  assert(v:tick(me)=='busy')
  t=t+440
  assert(not pcall(function() v:tick(me) end),'timeout must preserve failed transaction instead of reporting done')
end

-- The vendor's answer (0x2A) proves a trade in its own frame, and what it says
-- she carries is her gold until the stats show it: no wait for the vitals sync.
do
  local events,seq
  local function with_trace()
    local v=reset()
    events,seq={},0
    game.trade_trace=function(limit)
      if limit==0 then return {},0,seq end
      return events,0,seq
    end
    return v
  end
  local function answer(operation,result,gold)
    seq=seq+1
    events[#events+1]={sequence=seq,direction='in',opcode=0x2A,operation=operation,result=result,gold=gold}
  end
  local v=with_trace()
  v.step,v.akara='buy',{id=90}
  v.wanted,v.order={vps=3},{'vps'}; shelf={owned(64,'vps')}; shelf[1].price=100
  assert(v:tick(me)=='busy' and sent.buy==1)
  local first=v.buy_pending.action
  items={owned(65,'vps')}; answer(4,0,900)
  tick(v,1)
  assert(first.state=='done' and first.sends==1 and me.gold==1000 and v:funds(me)==900,
    'the answer proves the purchase on its frame, with the gold it reports')
  assert(sent.buy==1,'the same shelf item again is an identical request, spaced past the sender window')
  tick(v,5)
  assert(sent.buy==2 and v.buy_pending.balance==800,'the next purchase is priced from the answered gold, not the stale stat')
  answer(0,12,900)
  tick(v,1)
  assert(v.buy_refused.vps and not v.buy_pending and sent.buy==2,'a refusal in the answer fails the purchase at once')
  t=t+31*40
  assert(v:funds(me)==1000,'an answer the stats never confirm expires to what they show')

  v=with_trace(); me.stash_gold=500
  v.step,v.akara='sell',{id=90}
  items={owned(60,'jav')}; items[1].quality=2
  town.sell=function() sent.sell=(sent.sell or 0)+1 end
  assert(v:tick(me)=='busy' and sent.sell==1)
  local sale=v.sell_pending.action
  items={}; answer(3,1,1007)
  tick(v,1)
  assert(sale.state=='done' and v:funds(me)==1507,'a sale pays what the answer says into carried gold; the stash stays')
  me.gold=1007
  assert(v:funds(me)==1507 and not v.ledger,'once the stats agree they are the gold again')

  v=with_trace()
  local ring,amulet=owned(61,'rin'),owned(62,'amu')
  ring.location,amulet.location='equipped','equipped'
  items={owned(60,'jav'),ring,amulet}
  items[1].quality=2
  me.gold=26
  v.step,v.akara='sell',{id=90}
  local sold={}
  town.sell=function(_,item) sold[#sold+1]=item.id end
  town.sell_value=function() return 1400 end
  v.spare_jewelry=function(player,held)
    if player.gold<1000 then return held[1] end
  end
  assert(v:tick(me)=='busy' and sold[1]==60,'ordinary sales come first')
  items={ring,amulet}; answer(3,1,152)
  tick(v,1)
  assert(#sold==2 and sold[2]==61,'an unaffordable restock can use an eligible ring')
  items={amulet}; answer(3,1,1552)
  tick(v,1)
  assert(#sold==2 and me.gold==26 and v:funds(me)==1552,'the sale receipt protects the remaining amulet')
  assert(services.sale_value(me)==0,'the field quote never spends worn jewelry')
  game.trade_trace=nil
end

game,town,act,charon=old_game,old_town,old_act,old_charon
services.upgrade,services.liquid=old_upgrade,old_liquid
print('town service action regressions passed')
