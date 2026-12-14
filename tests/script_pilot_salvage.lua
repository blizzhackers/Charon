-- Funding detours must have both an economic reason and an executable leg.
package.path = 'scripts/?.lua;' .. package.path
charon, game, act, map, town = {}, {}, {}, {}, {}
local salvage = require 'pilot.salvage'
local combat = require 'lib.combat'
local arms = require 'pilot.arms'
assert(arms.resolve(require('lib.builds'), 'sorceress', 'sprint+salvage').fund_detours)
assert(arms.resolve(require('lib.builds'), 'sorceress', 'sprint+fundden').fund_den)
assert(arms.resolve(require('lib.builds'), 'sorceress', 'sprint+salvage+fundden').fund_den)
local function speed_build(profile)
  return arms.resolve(require('lib.builds'), 'sorceress', profile)
end
assert(not pcall(speed_build, 'sprint+andyfinish+fundreturn'), 'field sales require permission to sell spares')
assert(not speed_build('sprint+andyfinish+sellspares').fund_return)
assert(speed_build('sprint+andyfinish+sellspares+fundreturn').fund_return)
do
  local basket = {hp=4, mp=10, tsc=1}
  local stock = {hp=4, mp=0, rv=0, tsc=0}
  local cash = 11
  local p = {OPENING={stock=4}, MANA_POTION_GOLD=60, HEALING_POTION_GOLD=30, SCROLL_GOLD=100,
    stock={MANA_DOSES={mp1=20}, MANA_COEFFICIENT={sorceress=2},
      gold=function() return cash end, carried=function(fresh) assert(fresh); return stock end}}
  local function budget(quote)
    return salvage.mana_budget(p, {class='sorceress'}, basket, quote)
  end
  assert(not budget() and not budget(148), 'reserve the scroll before pricing new mana')
  assert(budget(149)>0 and budget(149)<1)
  assert(budget(1314)>2 and budget(1314)==budget(3000),'cap by the actual order')
  stock.hp=3
  assert(not budget(149), 'allow for missing healing')
  stock.rv=4
  assert(not budget(1314))
  stock.rv=0
  cash=370
  assert(not budget(1314), 'keep the item once existing cash funds the reserve')

  -- A level seven return with four reds, one blue and one scroll. Even
  -- if every one of the 416 gold went toward mana she could buy six.
  basket.hp, basket.tsc = 8, 2
  cash = 416
  stock = {hp=4, mp=1, rv=0, tsc=1}
  local function refill(quote, room)
    return salvage.refill_budget(p, {class='sorceress'}, basket, quote, room)
  end
  assert(not refill(nil, 14) and not refill(223, 14))
  assert(refill(224, 14) < 1, 'one extra dose cannot pay for one mana over a whole run')
  local extra = refill(958, 14)
  assert(extra > 2 and extra < 3 and extra == refill(5000, 14), 'only three more doses fit the order')
  assert(not refill(958, 13), 'reserve room for all fourteen purchases')
  cash = 540
  assert(not refill(958, 14), 'no extra doses over what cash alone can buy')
  cash, stock.mp = 0, basket.mp
  assert(not refill(958, 14), 'full mana reserve')
end

local frame, now, gold, price, revision = 28, 0, 100, 800, 17
local danger, exposure, accepted, held, pending, moves = false, 0, true, false, 0, 0
local me = {id=1,class='sorceress',area=4,x=100.5,y=90.5,life=90,max_life=100,alive=true,stamina=50,max_stamina=50}
local drop = {id=37, code='cap', class_id=306, x=108, y=90, location='ground'}
local pass = function() return true end
local function motion()
  local m = {active=held, mode=held and 3 or 1, area=me.area, player_id=1, frame=frame,
    game_id=1, map_revision=revision, pending_action=pending, queued_action=0, target_token_present=false}
  if held then
    m.path_index, m.path_count = 0, 1
    for _, key in ipairs({'goal','target','end','waypoint'}) do m[key..'_x'], m[key..'_y'] = 104, 90 end
  end
  return m
end
game.motion = motion
charon.client_frame = function() return frame end
charon.wall = function() return now end
charon.game_id = function() return 1 end
town.sell_value = function() return price end
act.ready = pass
act.move_observed = function(x,y,walk)
  assert(x==104 and y==90 and not walk)
  moves, held = moves+1, true
  return true, {status='active_exact', same_context=accepted, matched_before=false, player_id=1, x=x, y=y,
    game_id=1, frame=frame, area=me.area, map_revision=revision, walk=walk, motion=motion()}
end
map.line_of_sight = pass
map.safe_spot = function(o)
  assert(o.target.x==drop.x and o.range and o.coordinate_footprint)
  local path = {}
  for x=math.floor(me.x)+1,104 do path[#path+1] = {x=x,y=90} end
  return {found=true,path=path}
end
local checks = 0
map.evaluate_safe_leg = function(o,path)
  checks = checks+1
  assert(not o.target and #path == 104-math.floor(me.x))
  if danger then return nil,'collision' end
  return {found=true,coordinate_footprint=true,x=104,y=90,player_id=1,area=me.area,game_id=1,
    capture_frame=frame,map_revision=revision,loss_there=exposure,risk_there=0,risk_here=0,travel_seconds=.26}
end
local c = {tactical_leg=combat.tactical_leg, observe_missiles=function() end, ground_clear=pass,
  hostiles=function() return {} end, threats=function() return {} end, missile_lanes={}, ground_hazards={},
  holds_ordinary_retreat=function() return false end}
local p = {combat=c, SCROLL_GOLD=100, HEALING_POTION_GOLD=30, PORTAL_DANGER_LIFE=.6,
  bot={travel_deadline=10,is=function(_,state) return state=='farm' end}, trip={mover={owns_object=function() return false end}},
  loot_lib=require 'lib.loot', loot={can_walk=pass}, restock_gold=function() return 200 end,
  RAVEN={staff_fund=function() return 0 end}, stock={cursor_owned=function() return false end,
  HEALTH_DOSES={hp1=30},HEALTH_COEFFICIENT={sorceress=1},gold=function() return gold end}}
local s = salvage.new(p)
local function offer() return s:consider(me,drop) end
local function step() local bid=offer(); return bid and s:step(me,bid) end
assert(offer().credit==300)
gold=400
assert(not offer())
gold=380
assert(not step() and moves==0,'return travel costs more than the shortfall')
gold=100
price=90
assert(not offer())
price=800
local bid=offer()
frame=frame+1
assert(not s:step(me,bid),'old quote')
pending=1
assert(not step())
pending=0
exposure=.4
assert(not step() and moves==0,'exposure would breach the life reserve')
exposure=0
now=10
assert(not offer())
now=0
assert(step() and moves==1)
me.x, frame=101.1, frame+1
local before=checks
assert(step() and checks==before+1 and moves==1,'price the remaining three cells without a new command')
me.x, frame, danger=101.7, frame+1,true
assert(not step() and moves==1,'new collision releases the leg')
me.x, frame, danger, accepted, held=100.5,frame+1,false,false,false
s=salvage.new(p)
assert(step() and moves==2)
me.x, frame=101.1,frame+1
assert(not step() and moves==2,'no ownership or retry from a changed context')
s=salvage.new(p)
me.x, frame, accepted, held=100.5,frame+1,true,false
assert(step() and moves==3)
me.x, frame, revision=100.6, frame+1,revision+1
assert(not step() and moves==3,'map revision ends continuation')
