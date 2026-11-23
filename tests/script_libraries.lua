package.path = 'scripts/?.lua;' .. package.path
local potion_store={}
store={get=function(k) return potion_store[k] end,set=function(k,v) potion_store[k]=v end}
local fixture_epoch=1
local now = 10000
charon = {game_id=function() return fixture_epoch end, now = function() return now end }
local menus = require('lib.menus')
local move = require('lib.move')
local stash = require('lib.stash')
local services = require('lib.services')

dofile('tests/script_move.lua')
dofile('tests/script_travel.lua')

-- Character identity ignores prefixes and extra display cells.
do
  local selected
  local controls = {
    { role = 'character_slot', character_name = 'Anna', text = 'Anna\tOther\nAnn\nLevel 12 Sorceress', id = 1 },
    { role = 'character_slot', character_name = 'Ann', text = 'Title\nAnn\tLevel 2 Sorceress\nExpansion', id = 2 },
    { role = 'select_ok', id = 3 },
  }
  oog = {
    screen = function() return 'character_select' end,
    controls = function() return controls end,
    click = function(c) if c.role == 'character_slot' then selected = c.id end; return true end,
  }
  local machine = menus.enterer('Ann')
  machine:tick()
  assert(selected == 2, 'must select Ann rather than Anna')
end

-- Irrelevant doors are ignored; real but unresponsive doors fail finitely.
do
  local me = { x = 0, y = 0, area = 1, stamina = 20, max_stamina = 20, mode = 1 }
  local door = { id = 9, x = 0, y = 5, door = true, mode = 0 }
  local clicks, moves = 0, 0
  game = {
    me = function() return me end,
    units = function(kind) return kind == 'object' and { door } or {} end,
  }
  map = {
    path = function() return { { x = 10, y = 0 } } end,
    invalidate = function() end,
    line_of_sight = function() return false end,
  }
  act = { ready = function() return true end, interact = function() clicks = clicks + 1 end, move = function() moves = moves + 1 end }
  local mover = move.new()
  mover:to(10, 0)
  for i = 1, 60 do now = now + 1300; mover:tick() end
  assert(mover.status == 'failed' and mover.replans > 0 and clicks == 0 and moves > 0)
  door.x, door.y = 4, 0
  mover:to(10, 0)
  for i = 1, 60 do now = now + 1300; mover:tick() end
  assert(mover.status == 'failed' and clicks > 0 and clicks < 60)
  door.y, clicks = 3, 0 -- A wide door also keeps the finite refusal budget.
  mover:to(10, 0)
  for i = 1, 60 do now = now + 1300; mover:tick() end
  assert(mover.status == 'failed' and clicks > 0 and clicks < 60)
end

-- A blocked route can cross the edge of a wide door, away from its center.
do
  local me = { x = 22548, y = 9612 }
  local point = { x = 22547, y = 9599 }
  local door = { id = 192, class_id = 47, x = 22545, y = 9610, door = true, mode = 0 }
  local clear = false
  game = { units = function() return { door } end }
  map = { line_of_sight = function(x1, y1, x2, y2)
    assert(x1 == me.x and y1 == me.y and x2 == point.x and y2 == point.y)
    return clear
  end }
  assert(move.closed_door_ahead(me, point) == door, 'route crossing a wide closed door must open it')
  clear = true
  assert(move.closed_door_ahead(me, point) == nil, 'a clear route must ignore a wide door beside it')
  clear = false
  me.x, me.y, point.x, point.y = 0, 0, 4, 0
  door.x, door.y = -1, 3
  assert(move.closed_door_ahead(me, point) == nil, 'ignore a wide door behind the player')
  door.x = 5
  assert(move.closed_door_ahead(me, point) == nil, 'ignore a wide door beyond the waypoint')
  door.x, door.y, clear = 2, 0, true
  assert(move.closed_door_ahead(me, point) == door, 'preserve narrow door detection')
end

-- Timeout between lift and placement rolls our item back before completion.
do
  local me = { x = 0, y = 0, area = 1, expansion = true, gold = 0, cursor_item = false }
  local rune = { id = 8, code = 'r01', width = 1, height = 1, location = 'container', page = 0, grid_x = 3, grid_y = 1 }
  local ui, placements = true, 0
  game = {
    me = function() return me end,
    items = function() return { rune } end,
    ui = function(panel) return panel == 'stash' and ui end,
  }
  act = {
    close_panel = function(panel) assert(panel == 'stash'); ui = false; return true end,
    pick_item = function() me.cursor_item = true; rune.location = 'cursor' end,
    place_item = function(item, where)
      assert(item.id == rune.id and where == 'inventory')
      placements = placements + 1; rune.location = 'container'; me.cursor_item = false
    end,
  }
  local stasher = stash.new(function(item) return item.code == 'r01' end)
  stasher.started = now - 39600 -- approach took most of the visit's budget
  assert(stasher:tick(me) == 'busy' and me.cursor_item)
  now = now + 440
  assert(stasher:tick(me) == 'busy' and not me.cursor_item and placements == 1)
  now = now + 440
  assert(stasher:tick(me) == 'busy' and not stasher.held)
  now = now + 40
  assert(stasher:tick(me) == 'done')
end

-- NPC identity is independent of its localized display name.
do
  local me = { x = 0, y = 0, area = 1, stamina = 20, max_stamina = 20, mode = 1 }
  local npc = { id = 7, class_id = 148, name = 'Localized Akara', x = 0, y = 0 }
  local interactions = 0
  game = {
    me = function() return me end,
    units = function(kind) return kind == 'monster' and { npc } or {} end,
    ui = function() return false end,
  }
  map = { presets = function() return { { type = 'monster', class_id = 148, x = 0, y = 0 } } end, path = function() return {} end }
  act = { ready = function() return true end, interact = function() interactions = interactions + 1 end }
  local shown = false
  town = {dialog=function(npc) assert(npc.id==7); return shown and 'menu' or nil end}
  local visit = services.new()
  assert(visit:talk(me, 'Akara') == nil and interactions == 1)
  shown = true; now = now + 40
  assert(visit:talk(me, 'Akara') == npc and interactions == 1)
end


-- Shared-module regression tests, run by charon_script_host_test from the repo root.
-- Game state is mocked; this does not launch or contact the game.
package.path = 'scripts/?.lua;' .. package.path

local function fresh()
  fixture_epoch=fixture_epoch+1
  for name in pairs(package.loaded) do
    if name:sub(1, 4) == 'lib.' then package.loaded[name] = nil end
  end
end

fresh()
do
  local t, sends = 4000, 0
  charon = {game_id=function() return fixture_epoch end, now = function() return t end }
  local inventory = {{ id=123, code='hp1', location='container', page=0 }}
  game = { items = function() return inventory end, belt_slot=function() return 0 end }
  act = { to_belt = function() sends = sends + 1; return sends>1 end }
  local c = require('lib.combat').new({})
  c:refill_belt({alive=true}) -- Client eligibility cannot prove a server acknowledgement.
  t = 8000
  c:refill_belt({alive=true}) -- A later attempt still uses the same owned item ID.
  assert(sends == 2, 'rejected transfer must be retried')
  inventory[1].location = 'belt'
  t = 12000; c:refill_belt({alive=true})
  assert(sends == 2)
  inventory = {
    {id=124, code='hp1', location='container', page=0},
    {id=125, code='mp1', location='container', page=0},
  }
  local attempted = {}
  act.to_belt = function(item) attempted[#attempted+1] = item.id end
  t = 16000; c:refill_belt({alive=true})
  t = 20000; c:refill_belt({alive=true})
  assert(attempted[1] == 124 and attempted[2] == 125,
    'one refused potion must not starve the other inventory transfers')
  -- While the belt is settling after a drink the binding sends nothing and
  -- says so: the same potion is asked again in a moment, not in three seconds.
  inventory = {{id=126, code='mp1', location='container', page=0}}
  local asked, settled = {}, false
  act.to_belt = function(item) asked[#asked+1] = item.id; return settled end
  t = 24000; c:refill_belt({alive=true})
  t = 24100; c:refill_belt({alive=true})
  assert(#asked == 1, 'not every tick')
  settled = true
  t = 24250; c:refill_belt({alive=true})
  assert(#asked == 2 and asked[2] == 126, 'a refill the binding held back is asked again as soon as the belt has settled')
  t = 24500; c:refill_belt({alive=true})
  assert(#asked == 2, 'and once sent it waits its turn as before')
  inventory={{id=127,code='hp1',location='container',page=0},{id=128,code='mp1',location='container',page=0}}
  game.belt_slot=function() return nil end
  local before=#asked
  t=28000; c:refill_belt({alive=true})
  assert(#asked==before,'a full or incompatible belt must not request a transfer')
  game.belt_slot=function(item) if item.id==128 then return 0 end end
  t=32000; c:refill_belt({alive=true})
  assert(#asked==before+1 and asked[#asked]==128,'skip ineligible potions and accept destination zero')

end

local function setup(skills, mana)
  act = {ready=function() return true end}
  local me = {id=1, x=0, y=0, level=21, mana=mana, max_mana=50,
    life=100, max_life=100, stamina=20, max_stamina=20, left_skill=0, right_skill=38}
  local target = {id=2, type='monster', class_id=1, x=7, y=0,
    name='ordinary monster', alive=true, attackable=true, npc=false,
    owner=-1, life_percent=100}
  charon = {game_id=function() return fixture_epoch end, now = function() return 4000 end }
  game = {
    skills=function() return skills end, me=function() return me end,
    items=function() return {} end,
    units=function() return {target} end,
    state=function(kind,_,state) return kind=='monster' and state==11 end, -- The target is already chilled.
    difficulty_info=function() return {static_field_min=0} end,
    monster_info=function() return {min_life=100,max_life=100,experience=100,
      level=21,resist={physical=0,fire=0,lightning=0,cold=0}} end,
    skill_info=function() return {element=1} end,
    skill_damage=function() return {physical_min=0,physical_max=0,
      elemental_min=10,elemental_max=10} end,
  }
  map={line_of_sight=function() return true end, safe_spot=function()
    return {found=false,path={},danger_here=0,missile_here=0,open_sectors=8}
  end}
  return me, target
end

fresh()
do
  -- These mana costs are mocked API inputs; this test proves the logic error,
  -- not exact live Skills.txt costs at this rank. No Fire Bolt item is present.
  local me, target = setup({
    {name='Charged Bolt',id=38,level=19,mana=12,usable=false,owner=-1},
    {name='Frost Nova',id=44,level=1,mana=9,usable=true,owner=-1},
    {name='Static Field',id=42,level=1,mana=9,usable=true,owner=-1},
  }, 9)
  local c=require('lib.combat').new(require('lib.builds').sorceress)
  c:fight(me,12)
  assert(not c.ignored[target.id])
  assert(c.resting and c:out_of_mana())
end

fresh()
do
  local me = setup({
    {name='Fire Bolt',id=36,level=1,mana=3,usable=true,owner=123,charges=20},
  }, 20)
  local attempted_owner, selected = false, false
  act = {
    move=function() end,
    cast_at=function() end,
    ready=function() return true end,
    select_skill=function(hand,id,owner)
      attempted_owner = owner
      -- Match ActSelectSkill: owner defaults to -1; no innate Fire Bolt exists.
      selected = owner == 123
      return selected
    end,
  }
  local c=require('lib.combat').new(require('lib.builds').sorceress)
  c:fight(me,12)
  assert(attempted_owner == false and not selected)
  assert(next(c:known_skills()) == nil, 'item-only skills excluded by campaign policy')
  local innate = {name='Fire Bolt',id=36,level=1,mana=3,usable=true,owner=4294967295}
  game.skills = function() return {innate, {name='Fire Bolt',id=36,owner=123}} end
  assert(c:known_skills()['Fire Bolt'] == innate, 'item duplicate must not replace innate')
end

-- Both deadlines must settle our cursor operation; refusal must stop finitely.
do
  local t, placed, closed = 100000, 0, 0
  charon = {game_id=function() return fixture_epoch end, now = function() return t end }
  local rune = {id=8, code='r01', width=1, height=1, location='cursor', page=0, grid_x=3, grid_y=1}
  local me = {in_town=true, cursor_item=true, expansion=true, gold=0}
  game = {me=function() return me end, items=function() return {rune} end, ui=function() return true end}
  act = {place_item=function(item, where)
    assert(item.id == 8 and where == 'inventory'); placed = placed + 1
  end, key=function() error('no queued Escape') end,
    close_panel=function() closed=closed+1; game.ui=function() return false end; return true end}
  town = {close=function() closed=closed+1; game.ui=function() return false end end}
  local visit = require('lib.services').new()
  visit.started = t - 90001
  visit.stasher.held, visit.stasher.tries, visit.stasher.picked_at = rune, 0, t
  assert(visit:tick(me) == 'busy' and placed == 1 and closed == 0)
  t = t + 11000
  assert(not pcall(function() visit:tick(me) end))
  assert(visit.stasher.held == rune and closed == 0)
  -- A later confirmed rollback permits completion.
  rune.location, me.cursor_item = 'container', false
  assert(visit:tick(me) == 'busy' and closed == 1)
  assert(visit:tick(me) == 'busy', 'stash closure is proved before vendor closure')
  t = t + 40
  assert(visit:tick(me) == 'done', 'timeout completes only after both closures are seen')
  -- An unrelated cursor item is neither placed nor cleared by stash finish.
  local stasher = require('lib.stash').new(function() return false end)
  me.cursor_item = true
  local before = placed
  assert(stasher:finish() == 'done' and placed == before)
end

fresh()
do
  local me, target = setup({{name='Charged Bolt',id=38,level=1,mana=3,usable=true,owner=-1}}, 20)
  target.x=5 -- a legal cast is needed to exercise skill-selection refusal
  local build = require('lib.builds').sorceress
  local c = require('lib.combat').new(build)
  act = {ready=function() return true end, select_skill=function() return false end}
  me.right_skill = 0
  assert(not pcall(function() c:fight(me,12) end), 'failed selection must stop rather than loop')
  game.monster_info=function() return {min_life=100,max_life=100,experience=100,level=21,
    resist={physical=100,fire=100,lightning=100,cold=100}} end
  fresh()
  c = require('lib.combat').new(require('lib.builds').sorceress)
  target.x = 3
  c:fight(me,12)
  assert(c.ignored[target.id], 'actual immunity still permits skipping')
end

-- Services also expires failed belt transfers rather than remembering success.
fresh()
do
  local t, sends = 4000, 0
  charon = {game_id=function() return fixture_epoch end,now=function() return t end}
  local potion = {id=1, code='hp1', location='container', page=0}
  game = {belt_slot=function() return 0 end, items=function() return {potion} end, ui=function(panel) if panel then return false end; return {} end}
  act = {to_belt=function() sends=sends+1 end}
  local visit = require('lib.services').new()
  visit.step, visit.logged_panels = 'belt', true
  local me = {in_town=true,alive=true, gold=0, stash_gold=0}
  local belt_status=visit:tick(me)
  assert(belt_status == 'busy' and sends == 1,'initial belt status '..tostring(belt_status)..' sends '..sends)
  t = 8000
  assert(visit:tick(me) == 'done' and sends == 1, 'one belt pass must finish')
  visit.step = 'belt' -- an unanswered transfer keeps this exact item reserved
  assert(visit:tick(me) == 'done' and sends == 1)
  t = 9000; potion.location='belt'
  visit.step = 'belt'
  visit:tick(me)
  assert(sends == 1, 'late exact belt receipt settles ownership without a duplicate request')
end

-- A full belt and many spare potions must not postpone stashing until timeout.
fresh()
do
  local t, sends, stashed = 4000, 0, 0
  charon = {game_id=function() return fixture_epoch end,now=function() return t end}
  local potions = {}
  for id = 1, 8 do potions[id] = {id=id, code='hp1', location='container', page=0} end
  game = {belt_slot=function() return 0 end, items=function() return potions end, ui=function() return false end}
  act = {to_belt=function() sends=sends+1 end}
  local visit = require('lib.services').new()
  visit.step, visit.logged_panels = 'belt', true
  visit.stasher = {wanted=function() return true end, tick=function() stashed=stashed+1; return 'done' end}
  local status
  for i = 1, 12 do
    status = visit:tick({in_town=true,alive=true, gold=500, stash_gold=0})
    if status == 'done' then break end
    t = t + 720
  end
  assert(status == 'done' and stashed == 1 and sends == 1,
    'refused belt transfers must not cycle and prevent stashing')
end

-- Healed by speaking to Akara with nothing to trade, the visit is not over
-- until her menu has come up and been closed: a speech left running holds the character.
fresh()
do
  local t, clicks, escapes, closed, menu, speech = 100000, 0, 0, 0, false, false
  charon = {game_id=function() return fixture_epoch end,now=function() return t end}
  local akara = {id=7, class_id=148, x=2, y=0, name='Akara'}
  local me = {in_town=true, x=0, y=0, life=20, max_life=40, mana=35, max_mana=35, gold=0, stash_gold=0}
  game = {me=function() return me end, items=function() return {} end,
    units=function() return {akara} end,
    ui=function(panel) if panel then return panel=='npc_menu' and menu end; return {} end}
  act = {ready=function() return true end, interact=function() clicks=clicks+1; me.life=40; speech=true end,
    key=function(key) assert(key==27); escapes=escapes+1; menu=true end}
  town = {close=function() closed=closed+1; menu=false end,
    dialog=function() return speech and 'speech' or (menu and 'menu' or nil) end,
    dismiss=function() speech=false; menu=true; return true end}
  local visit = require('lib.services').new({}, {})
  visit.stasher = {wanted=function() return false end, tick=function() return 'done' end, settle=function() end}
  assert(visit:tick(me) == 'busy' and clicks == 1 and me.life == 40, 'she speaks to Akara and is healed')
  t = t + 40
  assert(visit:tick(me) == 'busy' and visit.step == 'akara' and closed == 0,
    'healed with nothing to trade, the visit still waits for her menu')
  assert(escapes == 0 and not speech, 'observed speech uses dedicated dismissal without Escape')
  t = t + 800
  assert(visit:tick(me) == 'busy' and closed == 1 and visit.step == 'belt', 'with the menu up it is closed, and the visit goes on')
end

-- Gear that is wearing out is mended at the smith's, once a visit.
fresh()
do
  local t, repaired, traded, closed = 200000, 0, 0, 0
  charon = {game_id=function() return fixture_epoch end,now=function() return t end}
  local charsi = {id=9, class_id=154, x=2, y=0, name='Charsi'}
  local cap = {id=21, name='Cap', location='equipped', body_location=1}
  local durability = {[72]=3, [73]=12}
  local me = {in_town=true, x=0, y=0, life=40, max_life=40, mana=35, max_mana=35, gold=500, stash_gold=0}
  local menu, shop = false, false
  game = {me=function() return me end, items=function() return {cap} end, units=function() return {charsi} end,
    stat=function(_, id, stat) return id==21 and durability[stat] or 0 end,
    ui=function(panel) if panel then return panel=='npc_menu' and menu or panel=='npc_shop' and shop end; return {} end}
  game.belt_slot=function() return 0 end
  act = {ready=function() return true end, interact=function() menu=true end, key=function() end, to_belt=function() end}
  town = {dialog=function() return shop and 'shop' or (menu and 'menu' or nil) end,
    close=function() closed=closed+1; menu,shop=false,false end,
    trade=function(npc) assert(npc==charsi); traded=traded+1; shop=true end,
    repair_all=function(npc) assert(npc==charsi and shop); repaired=repaired+1; durability[72]=12; me.gold=me.gold-37; return 37 end}
  local services = require('lib.services')
  local visit = services.new({}, {})
  visit.stasher = {wanted=function() return false end, tick=function() return 'done' end, settle=function() end}
  assert(services.worn_out()==cap and visit:needs(me), 'a cap at a quarter of its durability is a reason for a visit')
  local status
  for _=1,12 do
    status = visit:tick(me)
    if status == 'done' then break end
    t = t + 800
  end
  assert(traded==1 and repaired==1 and closed>=1 and status=='done', 'she goes to Charsi, asks for a repair of everything, and leaves')
  assert(not services.worn_out() and not visit:needs(me), 'and mended gear asks for nothing more')
  durability[72]=5
  assert(not services.worn_out(), 'above a third it is left alone')
end

print('shared Lua library regressions passed')
dofile('tests/script_combat.lua')
dofile('tests/script_bolts.lua')
dofile('tests/script_explore.lua')
dofile('tests/script_stamina.lua')
do -- an action is asked once and then proved from what the client shows, within frames
  local kept_charon,kept_print=charon,print
  local t,lines=0,{}
  charon={game_id=function() return fixture_epoch end,now=function() return t end}
  print=function(line) lines[#lines+1]=line end
  package.loaded['lib.action']=nil
  local action=require 'lib.action'
  local sent,there,walking,ready,gone=0,false,false,true,nil
  local function make(extra)
    local spec={name='open the thing',ready=function() return ready,'she is not beside it' end,
      send=function() sent=sent+1 end,done=function() return there end,
      busy=function() return walking end,broken=function() return gone end,seen=function() return 'mode 5' end}
    for key,value in pairs(extra or {}) do spec[key]=value end
    return action.new(spec)
  end
  -- Asked once, and done when the client shows it.
  local a=make()
  assert(a:tick()=='pending' and sent==1,'the first step asks')
  t=t+40; assert(a:tick()=='pending' and sent==1,'and it is not asked again while the game has time to answer')
  there=true; t=t+40
  assert(a:tick()=='done' and a:tick()=='done' and sent==1,'what was asked for is there: done, and it stays done')
  assert(lines[#lines]:find('done in 2 frames',1,true),'with how long the game took, in frames')
  -- No answer within the frames the game has for it: failed, and said so with what was seen.
  there,sent=false,0
  a=make()
  a:tick(); t=t+400
  assert(a:tick()=='pending','ten frames is still within the answer')
  t=t+40
  local state,why=a:tick()
  assert(state=='failed' and why=='no answer in 10 frames' and sent==1,'the eleventh frame without it: the request was not taken')
  assert(lines[#lines]:find('FAILED after 11 frames: no answer in 10 frames [mode 5]',1,true),'the log says what was seen')
  -- While the game is visibly at it there is no failure; the answer is owed again once it stops.
  sent=0; a=make(); a:tick(); walking=true
  t=t+4000; assert(a:tick()=='pending','she is walking up to it: still being carried out')
  walking=false; t=t+400; assert(a:tick()=='pending','ten frames from when she stopped')
  t=t+40; assert(a:tick()=='failed','and then it is owed')
  -- A bound on the work itself, where the caller can say one.
  sent=0; a=make{limit=25}; a:tick(); walking=true
  t=t+40; assert(a:tick()=='pending','(the work is timed from the frame it is first seen going on)')
  t=t+1000; assert(a:tick()=='pending'); t=t+40
  state,why=a:tick()
  assert(state=='failed' and why=='execution unfinished after 25 frames','a walk that should take a second and does not end is a failure too')
  walking=false
  -- More than one asking, where that is allowed, and no more than that.
  sent=0; a=make{tries=2}; a:tick(); t=t+440; a:tick()
  assert(sent==1 and a:tick()=='pending' and sent==2,'a second asking after the first went unanswered')
  t=t+440
  state,why=a:tick()
  assert(state=='failed' and why=='no answer in 10 frames, asked 2 times' and sent==2,'and never a third')
  -- What cannot be asked is not asked; what the client shows broken is not waited for.
  sent=0; ready=false; a=make()
  state,why=a:tick()
  assert(state=='failed' and why=='not ready: she is not beside it' and sent==0,'a request whose condition does not hold is not sent')
  ready=true; a=make{send=function() return false,'no such panel' end}
  state,why=a:tick()
  assert(state=='failed' and why=='not sent: no such panel','nor one the game would not take')
  a=make(); a:tick(); gone='the waypoint is no longer there'; t=t+40
  state,why=a:tick()
  assert(state=='failed' and why=='broken: the waypoint is no longer there','what can no longer happen fails at once')
  gone=nil
  -- Already so: nothing is asked.
  sent=0; there=true; a=make()
  assert(a:tick()=='done' and sent==0,'what is already there is not asked for')
  there=false
  -- Every outcome is counted by name.
  local row=action.tally['open the thing']
  assert(row.asked==6 and row.done==1 and row.failed==7 and row.causes['no answer in 10 frames']==2 and row.causes['not ready']==1,
    'asked, done and failed, and each failure by its cause')
  a=make(); a:tick(); t=t+440; a:tick(); a:reset(); there=true
  assert(a:tick()=='done','a reset action is a fresh attempt')
  charon,print=kept_charon,kept_print
  package.loaded['lib.action']=nil
end
do -- a machine notices the same step taken over and over, for its owner to stop
  local kept_charon,kept_print=charon,print
  local t=0
  charon={game_id=function() return fixture_epoch end,now=function() return t end}
  print=function() end
  package.loaded['lib.fsm']=nil
  local fsm=require 'lib.fsm'
  local reason='the panel says no'
  local machine=fsm.new('plan',{plan={tick=function() return 'ride','to the waypoint' end},
    ride={tick=function() return 'plan',reason end}},{repeats={limit=12,ms=30000}})
  for _=1,22 do t=t+600; machine:tick() end
  assert(not machine.repeated,'eleven times is not yet over and over')
  t=t+600; machine:tick(); t=t+600; machine:tick()
  assert(machine.repeated and machine.repeated.count==12 and machine.repeated.from=='ride' and machine.repeated.to=='plan'
    and machine.repeated.reason==reason,
    'the twelfth time in half a minute is reported, with the step it was')
  machine.repeated=nil
  local slow=fsm.new('plan',{plan={tick=function() return 'ride','to the waypoint' end},
    ride={tick=function() return 'plan',reason end}},{repeats={limit=12,ms=30000}})
  for _=1,60 do t=t+3000; slow:tick() end
  assert(not slow.repeated,'the same step now and then is not: only a dozen within the window')
  local plain=fsm.new('plan',{plan={tick=function() return 'ride','to the waypoint' end},
    ride={tick=function() return 'plan',reason end}})
  for _=1,60 do t=t+100; plain:tick() end
  assert(not plain.repeated,'and a machine that did not ask is not watched')
  charon,print=kept_charon,kept_print
  package.loaded['lib.fsm']=nil
end
do -- a room the server has shown and not filled: seen from the client, and made to be filled
  local kept_charon,kept_print,kept_game,kept_map=charon,print,game,map
  local kept_move,kept_world=package.loaded['lib.move'],package.loaded['lib.world']
  local t,lines=0,{}
  local me={x=100,y=100}
  local objects,near,shown,fresh=0,true,5,{center_x=160,center_y=100,neighbour_x=180,neighbour_y=60}
  local went
  charon={game_id=function() return fixture_epoch end,now=function() return t end}
  print=function(line) lines[#lines+1]=line end
  game={me=function() return me end}
  map={
    room_state=function() return {x=60,y=60,width=60,height=60,level=35,live=true,near=near,units={object=objects}} end,
    presets=function() return {{type='object',class_id=157,x=94,y=79},{type='monster',class_id=5,x=70,y=70},{type='object',class_id=16,x=300,y=300}} end,
    fresh_room=function() return fresh end,
    rooms_shown=function() return shown end,
  }
  package.loaded['lib.world']={distance=function(a,b) return math.sqrt((a.x-b.x)^2+(a.y-b.y)^2) end}
  package.loaded['lib.move']={
    new=function()
      local mover={status='idle'}
      function mover:to(x,y) went={x=x,y=y}; self.status='moving' end
      function mover:tick() end
      return mover
    end,
    beside=function(x,y) return {x=x+1,y=y} end,
  }
  package.loaded['lib.roomsetup']=nil
  local roomsetup=require 'lib.roomsetup'
  local spot={x=94,y=79}
  local unfilled,_,listed=roomsetup.unfilled(spot)
  assert(unfilled and listed==1,'shown, one object listed in it and none held: the server has not filled it')
  objects=3; assert(not roomsetup.unfilled(spot),'a room that holds objects is filled')
  objects,near=0,false; assert(not roomsetup.unfilled(spot),'a room that is not hers or beside hers has not been shown: nothing is known of it')
  near=true
  -- The walk out, the room newly shown, the walk back, and the proof.
  local trip=roomsetup.new(spot)
  assert(trip:tick()=='pending' and went.x==160 and went.y==100,'she sets off for the room beside one the server has not made')
  t=t+400; assert(trip:tick()=='pending' and went.x==160,'and keeps on until the server shows a room it had not made')
  shown=6; t=t+40
  assert(trip:tick()=='pending' and went.x==95 and went.y==79,'a room shown for the first time: back, to stand beside the spot')
  me.x,me.y=95,80; t=t+40
  assert(trip:tick()=='pending','back at the spot the game has its frames to show the objects')
  objects=5; t=t+40
  assert(trip:tick()=='done' and trip:tick()=='done','the objects in the room are the proof')
  -- Filled while she is still on her way out, the room still beside hers: done there and then.
  objects,shown=0,5
  trip=roomsetup.new(spot); me.x,me.y=100,100
  assert(trip:tick()=='pending')
  objects=5; t=t+40
  assert(trip:tick()=='done','the objects are the proof wherever she is when they come')
  -- Back, shown, and still empty after the frames it has: failed, with what was seen.
  objects,shown=0,5
  trip=roomsetup.new(spot); me.x,me.y=100,100
  trip:tick(); shown=6; trip:tick(); me.x,me.y=95,80
  t=t+40; assert(trip:tick()=='pending')
  t=t+400; assert(trip:tick()=='pending','ten frames is still within the answer')
  t=t+40
  local state,why=trip:tick()
  assert(state=='failed' and why:find('still without its objects after 10 frames',1,true),'the eleventh frame: it did not work, and that is said')
  -- No room left that would make the server make one.
  fresh,shown=nil,5
  trip=roomsetup.new(spot)
  state,why=trip:tick()
  assert(state=='failed' and why:find('has been shown already',1,true),'with no room beside an unmade one there is nothing to try')
  -- Standing in the room beside the unmade one with nothing new shown.
  fresh={center_x=160,center_y=100,neighbour_x=180,neighbour_y=60}
  package.loaded['lib.move'].new=function()
    local mover={status='idle'}
    function mover:to() self.status='arrived' end
    function mover:tick() end
    return mover
  end
  trip=roomsetup.new(spot)
  state,why=trip:tick()
  assert(state=='failed' and why:find('the server has shown nothing new',1,true),'arrived, and nothing was made: said, not waited out')
  charon,print,game,map=kept_charon,kept_print,kept_game,kept_map
  package.loaded['lib.move'],package.loaded['lib.world']=kept_move,kept_world
  package.loaded['lib.roomsetup']=nil
end
dofile('tests/script_supplies.lua')
dofile('tests/script_service_actions.lua')
dofile('tests/script_stash_actions.lua')
dofile('tests/script_campaign.lua')
dofile('tests/script_loot.lua')
dofile('tests/script_value.lua')
dofile('tests/script_gear.lua')
