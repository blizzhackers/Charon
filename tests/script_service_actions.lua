-- Town requests send once and complete from client replies, without settling sleeps.
package.path = 'scripts/?.lua;' .. package.path
local services = require 'lib.services'
local old_game, old_town, old_act, old_charon = game, town, act, charon
local old_upgrade, old_liquid = services.upgrade, services.liquid
local fixture_epoch=900
local t, items, shelf, me, ui, sent
local function reset()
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
  local v = services.new({}, {})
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
  game.trade_trace=nil
end

game,town,act,charon=old_game,old_town,old_act,old_charon
services.upgrade,services.liquid=old_upgrade,old_liquid
print('town service action regressions passed')
