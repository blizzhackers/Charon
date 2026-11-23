-- Counts of the consumables the character carries (belt and inventory).
--
--   local supplies = require 'lib.supplies'
--   local carried = supplies.carried()        -- { hp=, mp=, rv=, vps=, yps=, tsc= }
--   if supplies.mana() == 0 then ... end      -- mana potions plus rejuvenations
--   if supplies.healing() < 2 then ... end    -- healing potions plus rejuvenations
--   local life = supplies.life_points(me)     -- life those doses restore for this class
--   supplies.upkeep(me)                     -- pump owned requests, including in town
--   supplies.use(me,item,'health')           -- reserve and send one exact dose
--   local state,receipt=supplies.poll(me,'health') -- take its completion once
--   if supplies.cursor_owned(me) then ... end   -- never adopt this cursor for gear
--
-- One pass over inventory slots is shared by every count caller within a tick.

local world = require 'lib.world'
local action = require 'lib.action'

local supplies = {}

-- Pending item requests survive a Lua reload, but never cross an actual game.
local PREFIX = 'supplies.potion.'
local FIELDS = {'kind','id','code','class_id','stage','location','page','x','y','return_x','return_y',
  'merc','state','sends','first_sent','waiting_from','why','at','consumed','sent','polled_at','polled_frame','interrupted',
  'player_interrupted','cursor_watermark','cursor_sequence','cursor_disposition','cursor_trace_reset','publication_invalid'}
local cached_ids,cached_revision,cached_records,cached_store
local function context(me)
  local epoch = charon.game_id and charon.game_id()
  if not epoch or not me then return false end
  if store.get(PREFIX..'game')~=epoch or store.get(PREFIX..'player')~=me.id
    or store.get(PREFIX..'name')~=me.name then
    for id in (store.get(PREFIX..'ids') or ''):gmatch('%d+') do
      for _,field in ipairs(FIELDS) do store.set(PREFIX..id..'.'..field,nil) end
    end
    store.set(PREFIX..'ids',nil)
    cached_ids,cached_revision,cached_records,cached_store=nil,nil,nil,nil
    store.set(PREFIX..'game',epoch)
    store.set(PREFIX..'player',me.id)
    store.set(PREFIX..'name',me.name)
  end
  return true
end
local function records()
  local ids,revision=store.get(PREFIX..'ids') or '',store.get(PREFIX..'revision')
  if store==cached_store and ids==cached_ids and revision==cached_revision then return cached_records end
  local found={}
  for id in ids:gmatch('%d+') do
    local r={key=PREFIX..id..'.'}
    for _,field in ipairs(FIELDS) do r[field]=store.get(r.key..field) end
    found[#found+1]=r
  end
  cached_ids,cached_revision,cached_records,cached_store=ids,revision,found,store
  return found
end
local function save(r)
  for _,field in ipairs(FIELDS) do store.set(r.key..field,r[field]) end
  store.set(PREFIX..'revision',(store.get(PREFIX..'revision') or 0)+1)
end
local function remove(r)
  local ids={}
  for _,other in ipairs(records()) do if other.id~=r.id then ids[#ids+1]=other.id end end
  store.set(PREFIX..'ids',table.concat(ids,','))
  for _,field in ipairs(FIELDS) do store.set(r.key..field,nil) end
end
local function owned(r)
  for _,item in ipairs((game.inventory_slots or game.items)()) do
    if item.id==r.id and item.code==r.code and item.class_id==r.class_id then return item end
  end
end

local function integer(value)
  return type(value)=='number' and value>=0 and value<=9007199254740991 and value==math.floor(value)
end
local function destroyed(r)
  return r.cursor_disposition=='destroyed' and integer(r.cursor_watermark)
    and integer(r.cursor_sequence) and r.cursor_sequence>r.cursor_watermark
end
local function owns_cursor(r)
  return r.merc and r.stage~='use' and r.state~='done' and not destroyed(r)
end

-- A reserved item cannot be selected by another drink, transfer or hireling lift.
function supplies.available(item,me)
  if not context(me or game.me()) then return false end
  for _,r in ipairs(records()) do
    if r.id==item.id or owns_cursor(r) and item.location~='belt' then return false end
  end
  return true
end
local function recipient(r)
  local merc=town and town.mercenary and town.mercenary()
  return merc and merc.id==r.merc and not merc.dead and merc.alive~=false
end
local function cursor_trace()
  if not game.cursor_trace then return end
  local events,frame,latest=game.cursor_trace()
  if type(events)~='table' or not integer(frame) or not integer(latest) then return end
  local previous=0
  for _,event in ipairs(events) do
    if type(event)~='table' then return end
    for _,field in ipairs{'sequence','game','frame','player','item','class_id'} do
      if not integer(event[field]) then return end
    end
    if event.sequence<=previous or event.sequence>latest then return end
    previous=event.sequence
  end
  return events,latest
end
local function settle_cursor(r,me)
  if r.stage~='handoff' or not r.sent or r.player_interrupted or r.cursor_trace_reset
    or not integer(r.cursor_watermark) or r.cursor_disposition=='destroyed' then return end
  local events,latest=cursor_trace()
  if not events then return end
  if latest<r.cursor_watermark then r.cursor_trace_reset=true; save(r); return end
  for _,event in ipairs(events) do
    if event.sequence>r.cursor_watermark and event.game==charon.game_id() and event.player==me.id
      and event.item==r.id and event.class_id==r.class_id then
      r.cursor_sequence,r.cursor_disposition=event.sequence,'destroyed'
      save(r) -- The terminal receipt must survive reload before any other cursor user is released.
      return
    end
  end
end
local function next_stage(r,stage)
  r.stage,r.state,r.sends,r.sent=stage,'idle',0,nil
  r.first_sent,r.waiting_from,r.why=nil,nil,nil
  save(r)
end
local function step(r,me)
  if r.state=='done' and r.at then return 'done',r end
  local merc=r.merc and town and town.mercenary and town.mercenary()
  local death=me.alive==false and 'player died while potion request was unresolved'
    or merc and merc.id==r.merc and (merc.dead==true or merc.alive==false)
      and 'intended hireling died while potion request was unresolved'
  if (me.alive==false or r.interrupted=='player died while potion request was unresolved')
    and not r.player_interrupted then r.player_interrupted=true; save(r) end
  if death and not r.interrupted then
    r.interrupted,r.state,r.why=death,'failed',death
    save(r)
    print('supplies: '..death..' item='..r.id)
  end
  if r.player_interrupted then return 'failed',r end
  if r.publication_invalid
    or (r.state=='pending' or r.stage=='handoff' and r.sent)
      and (type(r.first_sent)~='number' or type(r.waiting_from)~='number')
    or r.stage=='handoff' and r.sent and (r.state=='idle' or not integer(r.cursor_watermark)) then
    r.publication_invalid=true
    r.state,r.why='failed','incomplete durable potion publication'
    save(r)
    print('supplies: '..r.why..' item='..r.id)
    return 'failed',r
  end
  settle_cursor(r,me)
  local frame=charon.frame and charon.frame()
  if r.polled_at==charon.now() and r.polled_frame==frame then return r.state=='idle' and 'pending' or r.state,r end
  r.polled_at,r.polled_frame=charon.now(),frame
  local function done()
    if not r.sent and r.stage~='return' then return false end
    local item=owned(r)
    if r.stage=='lift' then return item and item.location=='cursor' end
    if r.stage=='belt' then return item and item.location=='belt' end
    if r.stage=='return' then
      return item and item.location=='container' and item.page==0
        and item.grid_x==r.return_x and item.grid_y==r.return_y
    end
    if r.stage=='handoff' then return not r.interrupted and destroyed(r) and recipient(r) end
    return not r.interrupted and not item and (not r.merc or recipient(r))
  end
  local request=action.new{
    name='potion '..r.kind..' '..r.stage,
    ready=function()
      local item=owned(r)
      if not me.alive then return false,'player is dead' end
      if not item then return false,'the reserved item is absent' end
      if r.stage=='handoff' or r.stage=='return' then
        return item.location=='cursor' and (r.stage=='return' or recipient(r)),
          'reserved cursor item or intended hireling is unavailable'
      end
      return item.location==r.location and item.page==r.page
        and item.grid_x==r.x and item.grid_y==r.y and (r.stage~='lift' or not me.cursor_item)
        and (not r.merc or recipient(r)), 'reserved source or intended hireling changed'
    end,
    send=function()
      if r.stage=='handoff' then
        local events,latest=cursor_trace()
        if not events then return false,'cursor destruction trace unavailable' end
        r.cursor_watermark=latest
      end
      -- Publish before sending: a reload cannot lose an in-flight item request.
      r.sent,r.state,r.sends=true,'pending',1
      r.first_sent,r.waiting_from=charon.now(),charon.now()
      save(r)
      local item=owned(r)
      local accepted
      if r.stage=='lift' then accepted=act.pick_item(item)
      elseif r.stage=='belt' then accepted=act.to_belt(item)
      elseif r.stage=='handoff' then accepted=town.mercenary_drink()
      elseif r.stage=='return' then accepted=act.place_item(item,'inventory',r.return_x,r.return_y)
      elseif item.location=='belt' then accepted=act.use_belt(item.grid_x,r.merc~=nil)
      else accepted=act.use_item(item) end
      if accepted==false then r.sent=nil end
      return accepted
    end,
    done=done,
    seen=function()
      local item=owned(r)
      return 'item='..r.id..' location='..tostring(item and item.location)..' recipient='..tostring(r.merc)
    end,
  }
  request.state,request.sends=r.state or 'idle',r.sends or 0
  request.first_sent,request.waiting_from,request.why=r.first_sent,r.waiting_from,r.why
  local previous=r.state
  local status,why
  if previous=='failed' and done() then
    request.state,status='done','done'
    print('supplies: late potion reply '..r.kind..' '..r.stage..' item='..r.id)
  else status,why=request:tick() end
  r.state,r.sends,r.first_sent,r.waiting_from,r.why=request.state,request.sends,request.first_sent,request.waiting_from,why or request.why
  save(r)
  if status=='done' and not done() then
    r.state,r.why='failed','persisted potion phase has no exact receipt'
    save(r)
    return 'failed',r
  end
  if status=='done' then
    if r.stage=='lift' then
      if previous=='failed' or not recipient(r) then
        local item=owned(r)
        local x,y=require('lib.gear').free_cell(item.width or 1,item.height or 1)
        if not x then r.state,r.why='failed','no inventory cell for reserved potion'; save(r); return 'failed',r end
        r.return_x,r.return_y=x,y
        next_stage(r,'return')
      else next_stage(r,'handoff') end
      return 'pending',r
    end
    r.at,r.consumed=charon.now(),r.stage~='return' and r.stage~='belt'
    save(r)
    return 'done',r
  end
  if status=='failed' and not r.sent then
    if r.stage=='handoff' then
      local item=owned(r)
      local x,y
      if item then x,y=require('lib.gear').free_cell(item.width or 1,item.height or 1) end
      if x then r.return_x,r.return_y=x,y; next_stage(r,'return'); return 'pending',r end
    elseif r.stage~='return' then remove(r); return 'failed',r end
  end
  return status,r
end

-- Recovery keeps running in town; only the owning caller takes a completion receipt.
function supplies.upkeep(me)
  if not context(me) then return end
  for _,r in ipairs(records()) do step(r,me) end
end

function supplies.cursor_owned(me)
  if not context(me) then return false end
  for _,r in ipairs(records()) do
    if owns_cursor(r) then
      return true,r.state=='failed' and 'failed' or 'pending',r.why
    end
  end
  return false
end

-- A sent, unresolved dose may still be consumed; it already occupies its budget.
function supplies.outstanding(me,kind)
  if not context(me) then return 0 end
  local count=0
  for _,r in ipairs(records()) do
    if r.kind==kind and r.sent and not destroyed(r) then count=count+1 end
  end
  return count
end

-- Poll each kind even when no new dose is needed. A completion receipt is taken once.
function supplies.poll(me,kind)
  if not context(me) then return nil end
  local result,record
  for _,r in ipairs(records()) do
    if r.kind==kind then
      local status,receipt=step(r,me)
      if status=='done' then remove(r); return status,receipt end
      if status=='pending' or not result then result,record=status,receipt end
    end
  end
  return result,record
end

-- Consume one exact potion; inventory gifts first prove their own cursor lift.
local function start(me,item,kind,merc,stage)
  if not context(me) or not supplies.available(item,me) then return false end
  -- ClickBeltRight (0x498AAB..B2) sends nothing while an item occupies the cursor.
  if stage=='use' and item.location=='belt' and me.cursor_item then return false end
  for _,r in ipairs(records()) do
    if r.kind==kind and r.state~='failed' then return false end
    if owns_cursor(r) and item.location~='belt' then return false end -- one owner of the cursor
  end
  local r={key=PREFIX..item.id..'.',id=item.id,code=item.code,class_id=item.class_id,kind=kind,
    merc=merc and merc.id,stage=stage,state='idle',sends=0,
    location=item.location,page=item.page,x=item.grid_x,y=item.grid_y}
  save(r)
  local ids=store.get(PREFIX..'ids') or ''
  store.set(PREFIX..'ids',ids=='' and tostring(r.id) or ids..','..r.id)
  local status,receipt=step(r,me)
  return status~='failed',receipt
end

function supplies.use(me,item,kind,merc)
  return start(me,item,kind,merc,merc and item.location~='belt' and 'lift' or 'use')
end

function supplies.belt(me,item)
  return start(me,item,'belt',nil,'belt')
end

-- Vanilla 1.14d patch_d2.mpq Misc.txt calc1, then Items.cpp's class coefficient.
supplies.HEALTH_DOSES = { hp1=30, hp2=60, hp3=100, hp4=180, hp5=320 }
supplies.HEALTH_COEFFICIENT = { amazon=1.5, sorceress=1, necromancer=1, paladin=1.5,
  barbarian=2, druid=1, assassin=1.5 }
supplies.REJUV_PERCENT = { rvs=35, rvl=100 } -- instant percent of the maximum
-- The mana column of the same table and its coefficients, from memory of the
-- data rather than re-read here: used only for estimates, never for dosing.
supplies.MANA_DOSES = { mp1=20, mp2=40, mp3=80, mp4=150, mp5=250 }
supplies.MANA_COEFFICIENT = { amazon=1.5, sorceress=2, necromancer=2, paladin=1.5,
  barbarian=1, druid=2, assassin=1.5 }

local counted_frame, counts

-- Potion counts by kind. hp/mp/rv cover every tier; vps, yps and tsc are exact codes.
function supplies.carried(fresh)
  local frame = charon.frame and charon.frame()
  if not fresh and counts and frame and frame == counted_frame then return counts end
  local found = { hp = 0, mp = 0, rv = 0, vps = 0, yps = 0, tsc = 0, codes = {} }
  for _, item in ipairs((game.inventory_slots or game.items)()) do
    local code = item.code
    if code and (item.location == 'belt' or (item.location == 'container' and item.page == 0)) then
      local kind = found[code] and code or world.potion_kind(code)
      if kind then
        found[kind] = found[kind] + 1
        found.codes[code] = (found.codes[code] or 0) + 1
      end
    end
  end
  if not fresh then counted_frame, counts = frame, found end
  return found
end

-- Doses that restore mana: mana potions and rejuvenations.
function supplies.mana()
  local carried = supplies.carried()
  return carried.mp + carried.rv
end

-- Doses that restore life: healing potions and rejuvenations.
function supplies.healing()
  local carried = supplies.carried()
  return carried.hp + carried.rv
end

-- Life the carried healing potions and rejuvenations restore for this character.
function supplies.life_points(me)
  local total = 0
  for code, count in pairs(supplies.carried().codes) do
    local dose = supplies.HEALTH_DOSES[code] and supplies.HEALTH_DOSES[code] * (supplies.HEALTH_COEFFICIENT[me.class] or 1)
      or supplies.REJUV_PERCENT[code] and me.max_life * supplies.REJUV_PERCENT[code] / 100 or 0
    total = total + dose * count
  end
  return total
end

-- Mana the carried mana potions and rejuvenations restore for this character.
function supplies.mana_points(me)
  local total = 0
  for code, count in pairs(supplies.carried().codes) do
    local dose = supplies.MANA_DOSES[code] and supplies.MANA_DOSES[code] * (supplies.MANA_COEFFICIENT[me.class] or 1)
      or supplies.REJUV_PERCENT[code] and me.max_mana * supplies.REJUV_PERCENT[code] / 100 or 0
    total = total + dose * count
  end
  return total
end

-- What one mana potion restores for this character: the best she carries,
-- and the smallest potion at the least (what she carries is what she could buy).
function supplies.mana_dose(me)
  local best = supplies.MANA_DOSES.mp1
  for code in pairs(supplies.carried().codes) do
    best = math.max(best, supplies.MANA_DOSES[code] or 0)
  end
  return best * (supplies.MANA_COEFFICIENT[me.class] or 1)
end

-- Gold a vendor can take: carried plus stashed.
function supplies.gold(me)
  return me.gold + (me.stash_gold or 0)
end

return supplies
