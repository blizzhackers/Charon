-- Stash requests are proved from exact client ownership, grids and gold replies.
package.path = 'scripts/?.lua;' .. package.path
local stash = require 'lib.stash'
local old_game, old_act, old_charon, old_map = game, act, charon, map
local t, me, items, opened, sent
local function reset()
  t, items, opened, sent = 10000, {}, true, {pick=0,place=0,gold=0,open=0,close=0}
  me = {gold=0,stash_gold=0,expansion=true,cursor_item=false,x=0,y=0}
  charon = {now=function() return t end}
  game = {me=function() return me end,items=function() return items end,
    ui=function() return opened end,
    units=function() return {{id=5,operate=32,x=0,y=0}} end}
  act = {ready=function() return true end,
    interact=function() sent.open=sent.open+1 end,
    pick_item=function() sent.pick=sent.pick+1 end,
    place_item=function(item,where,x,y)
      sent.place=sent.place+1; sent.id,sent.where,sent.x,sent.y=item.id,where,x,y
    end,
    transfer_gold=function(way,amount) assert(way=='deposit'); sent.gold=sent.gold+1; sent.amount=amount end,
    close_panel=function(panel) assert(panel=='stash'); sent.close=sent.close+1; opened=false; return true end}
  local v=stash.new(function() return true end)
  v.mover={stop=function() end}
  return v
end
local function rune(id, location, page, x, y)
  return {id=id,location=location or 'container',page=page or 0,grid_x=x or 3,grid_y=y or 1,width=1,height=1}
end
local function step(v,frames) t=t+(frames or 1)*40; return v:tick(me) end
local function cursor(id)
  items={rune(id,'cursor')}; me.cursor_item=true
end
local function placed(id,page,x,y)
  items={rune(id,'container',page,x,y)}; me.cursor_item=false
end

-- Finish proves only the stash panel closed; a failed close never repeats.
do
  local v=reset()
  act.close_panel=function(panel) assert(panel=='stash'); sent.close=sent.close+1; return true end
  assert(v:tick(me)=='busy' and sent.close==1)
  for _=1,9 do assert(step(v)=='busy' and sent.close==1) end
  opened=false
  assert(step(v)=='done' and sent.close==1)
  v=reset()
  act.close_panel=function() sent.close=sent.close+1; return true end
  assert(v:finish()=='busy')
  assert(step(v,11)=='failed' and sent.close==1)
  v=reset()
  act.close_panel=function() sent.close=sent.close+1; return false end
  assert(v:finish()=='failed' and sent.close==1)
  assert(v:tick(me)=='failed' and sent.close==1)
end

-- A delayed open is asked once; no item request before the panel is visible.
do
  local v=reset(); opened=false; items={rune(8)}
  assert(v:tick(me)=='busy' and sent.open==1)
  for _=1,9 do assert(step(v)=='busy' and sent.open==1 and sent.pick==0) end
  opened=true
  assert(step(v)=='busy' and sent.pick==1)
  v=reset(); opened=false; items={rune(8)}; v:tick(me)
  assert(step(v,11)=='failed' and sent.open==1)
end

-- A retained interaction gets its measured approach budget, including interruptions.
do
  local v=reset(); opened=false; items={rune(8)}; me.x=-3
  game.motion=function() return {pending_action=1,queued_action=0x13,pending_type=2,pending_id=5} end
  v:tick(me); me.mode=2
  assert(step(v)=='busy')
  assert(step(v,12)=='busy' and sent.open==1 and sent.pick==0)
  assert(step(v,7)=='failed' and sent.open==1,'walking cannot keep an unfinished open alive forever')
  v=reset(); opened=false; items={rune(8)}; me.mode=2
  game.motion=function() return {active=true,pending_action=0,queued_action=0,pending_type=0,pending_id=0} end
  v:tick(me)
  assert(step(v,11)=='failed' and sent.open==1,
    'an active route without the stash interaction must not extend its reply deadline')
end

-- No 400ms success wait: exact cursor evidence starts placement on the next frame.
do
  local v=reset(); items={rune(8)}
  assert(v:tick(me)=='busy' and sent.pick==1)
  for _=1,4 do assert(step(v)=='busy' and sent.pick==1 and sent.place==0) end
  cursor(99)
  assert(step(v)=='busy' and sent.place==0,'an unrelated cursor item cannot prove our lift')
  cursor(8)
  assert(step(v)=='busy' and sent.place==1 and sent.id==8 and sent.where=='stash' and sent.x==0 and sent.y==0)
  placed(8,4,1,0)
  assert(step(v)=='busy' and v.held,'the right item in the wrong grid is not proof')
  placed(8,4,0,0)
  assert(step(v)=='busy' and not v.held and sent.place==1 and sent.close==1)
  assert(v:wanted(me) and step(v)=='done','the close acknowledgment remains owned after the panel disappears')
end

-- An unanswered lift fails boundedly, retaining ownership for a late reply.
do
  local v=reset(); items={rune(8)}; v:tick(me)
  assert(step(v,11)=='failed' and sent.pick==1 and sent.place==0 and v.held and sent.close==0)
  cursor(8)
  assert(v:settle(me,true)=='busy' and sent.place==1 and sent.where=='inventory')
  placed(8,0,3,1)
  assert(v:settle(me,true)==nil and not v.held)
end

-- A request explicitly refused before sending can safely release the unchanged source.
do
  local v=reset(); items={rune(8)}
  act.pick_item=function() sent.pick=sent.pick+1; return false end
  assert(v:tick(me)=='busy')
  assert(step(v)=='busy' and sent.pick==1 and sent.place==0 and not v.held)
  assert(step(v)=='done')
end

-- A refused stash placement rolls back to the exact source cell once.
do
  local v=reset(); items={rune(8)}; v:tick(me); cursor(8); step(v)
  assert(step(v,11)=='busy' and sent.place==2 and sent.where=='inventory' and sent.x==3 and sent.y==1)
  assert(step(v,11)=='failed' and v.held and sent.place==2 and sent.close==0)
  placed(8,0,4,1)
  assert(v:settle(me,true)=='failed' and v.held,'wrong rollback grid cannot release ownership')
  placed(8,0,3,1)
  assert(v:settle(me,true)==nil and not v.held,'late exact rollback releases ownership')
end

-- Both the stash timeout and an external visit timeout recover an owned cursor first.
for _,external in ipairs{false,true} do
  local v=reset(); items={rune(8)}; v:tick(me); cursor(8)
  if external then
    t=t+10001
    assert(v:settle(me,true)=='busy')
  else
    v.started=t-40001
    assert(v:tick(me)=='busy')
  end
  assert(sent.place==1 and sent.where=='inventory' and sent.close==0)
  placed(8,0,3,1)
  if external then assert(v:settle(me,true)==nil) else assert(step(v)=='busy' and step(v)=='done') end
end

-- A full stash returns the held item to its source cell.
do
  local v=reset(); items={rune(8)}; v:tick(me); cursor(8)
  items[2]={id=90,location='container',page=4,grid_x=0,grid_y=0,width=6,height=8}
  assert(step(v)=='busy' and sent.place==1 and sent.where=='inventory')
  placed(8,0,3,1)
  assert(step(v)=='busy' and not v.held and v.full[8])
  assert(step(v)=='done')
end

-- A closed panel never prevents returning our held item to inventory.
do
  local v=reset(); items={rune(8)}; v:tick(me); cursor(8); opened=false
  assert(step(v)=='busy' and sent.place==1 and sent.where=='inventory')
  placed(8,0,3,1)
  assert(step(v)=='done' and not v.held)
end

-- Carried and banked gold can arrive separately in either order; neither permits a resend.
for _,first in ipairs{'carried','banked'} do
  local v=reset(); me.gold,me.stash_gold=1000,50
  assert(v:tick(me)=='busy' and sent.gold==1 and sent.amount==1000)
  if first=='carried' then me.gold=0 else me.stash_gold=1050 end
  assert(step(v)=='busy' and v.gold_pending)
  for _=1,20 do assert(step(v)=='busy' and sent.gold==1) end
  if first=='carried' then me.stash_gold=1050 else me.gold=0 end
  assert(step(v)=='busy' and not v.gold_pending and sent.gold==1)
  assert(step(v)=='busy' and step(v)=='done')
end

do
  local v=reset(); me.gold=1000; v:tick(me)
  assert(step(v,20)=='busy' and sent.gold==1,'the first gold reply may need a vitals cycle')
  assert(step(v,11)=='failed' and sent.gold==1,'no gold reply fails without resending')
  v=reset(); me.gold=1000; v:tick(me); me.gold=0; step(v)
  assert(step(v,31)=='failed' and sent.gold==1,'a missing second gold reply expires finitely')
  v=reset(); me.gold=1000; v:tick(me)
  assert(step(v,20)=='busy')
  me.gold,me.stash_gold=0,1000
  assert(step(v)=='busy' and not v.gold_pending and sent.gold==1,'both replies after a vitals cycle prove the transfer')
end

game, act, charon, map = old_game, old_act, old_charon, old_map
print('stash action regressions passed')

