-- Witnessed aggregate healing at the pilot's elective Andariel dead end.
-- The exact consumed item proves a dose, not its individual native contribution.
local supplies = require 'lib.supplies'
local encounter = require 'lib.andariel'
local delivery = {}
delivery.__index = delivery

local function integer(n)
  return type(n)=='number' and n>=0 and n<9007199254740992 and n==math.floor(n)
end
local function owner(n)
  return n==-1 or integer(n) and n<=4294967295
end
local function eligible(me,bot)
  return me and me.alive==true and not me.in_town and me.area==encounter.AREA and integer(me.id)
    and type(me.name)=='string' and me.name~='' and bot and bot.state=='andariel'
    and bot.data and integer(bot.data.boss_id)
end
local function context(me,bot)
  if not eligible(me,bot) then return end
  local game_id=charon.game_id and charon.game_id()
  if not integer(game_id) or game_id==0 then return end
  return {game=game_id,player=me.id,name=me.name,area=me.area,state=bot.state,boss=bot.data and bot.data.boss_id}
end
local function same(a,b)
  return a and b and a.game==b.game and a.player==b.player and a.name==b.name
    and a.area==b.area and a.state==b.state and a.boss==b.boss
end
function delivery.new(combat)
  return setmetatable({combat=combat},delivery)
end
function delivery:retire(why)
  if self.admission then
    self.episode.used=true
    print('bossdelivery: released '..why)
  end
  self.admission,self.latest=nil,nil
end
function delivery:reset(why)
  self:retire(why)
  self.episode,self.pending,self.cast,self.healing=nil,nil,nil,nil
end
function delivery:leave()
  if self.context then self:reset('left the observed boss context') end
  self.context,self.frame,self.bot=nil,nil,nil
end
local function cast_valid(c,me,frame)
  if not c or me.mode~=10 or (frame~=c.frame and frame~=c.frame+1) then return false end
  local a=game.animation and game.animation('player',me.id)
  if not a or a.ordinary_valid~=true or a.sequence~=false or a.cycle256~=c.cycle
    or a.speed256~=c.speed or a.phase256~=c.phase+(frame-c.frame)*c.speed
    or a.phase256>=c.cycle then return false end
  c.frame,c.phase=frame,a.phase256
  return true
end

-- C6 observes every frame, including frames that later yield to another owner.
function delivery:observe(me,bot)
  if not eligible(me,bot) then self:leave();return end
  local frame=charon.frame and charon.frame()
  local ctx=context(me,bot)
  if not integer(frame) or not ctx or not me.alive or me.in_town or type(me.life)~='number'
    or type(me.max_life)~='number' or me.max_life<=0 then
    self:reset('player context unavailable');self.context,self.frame=nil,nil;return
  end
  if frame==self.frame and same(ctx,self.context) then return end
  if not same(ctx,self.context) or self.frame and frame~=self.frame+1 then self:reset('context or frame gap') end
  if self.admission and self.admission.frame~=frame-1 then self:retire('recovery frame skipped') end
  self.context,self.frame,self.bot=ctx,frame,bot
  if self.cast and not cast_valid(self.cast,me,frame) then self.cast=nil end
  local active=game.state and game.state('player',me.id,100)
  if type(active)~='boolean' then self:reset('healing state unavailable');return end
  if self.pending and self.healing==false and active then self.pending.edge=frame end
  self.healing=active
  if not active then
    self:retire('aggregate healing ended');self.episode=nil
    if self.pending and (self.pending.was_active or self.pending.edge) then self.pending=nil end
  elseif self.admission and me.max_life>0 and me.life>=me.max_life*self.admission.reserve then
    self:retire('actual health reached reserve')
  end
end

-- Called only for the caller's accepted own-health request, before any completion.
function delivery:requested(me,r,was_active)
  if not self.context then return end
  if not eligible(me,self.bot) then self:leave();return end
  self:retire('new dose')
  self.pending=nil
  if not r or r.kind~='health' or r.stage~='use' or r.merc or r.sent~=true
    or not supplies.HEALTH_DOSES[r.code] or not integer(r.id) or not integer(r.class_id)
    or type(r.first_sent)~='number' or type(was_active)~='boolean' or was_active~=self.healing
    or self.frame~=charon.frame() or not same(self.context,context(me,self.bot)) then return end
  self.pending={id=r.id,code=r.code,class_id=r.class_id,sent=r.first_sent,context=self.context,
    was_active=was_active,episode=was_active and self.episode or nil}
end

-- The existing health poll is the only consumer; no second poll steals its receipt.
function delivery:receipt(me,status,r)
  if not self.context then return end
  if not eligible(me,self.bot) then self:leave();return end
  if status~='done' then return end
  self:retire('health completion changed')
  local pending=self.pending
  self.pending=nil
  if not pending or not r or not same(self.context,pending.context)
    or not same(self.context,context(me,self.bot)) or self.frame~=charon.frame()
    or r.kind~='health' or r.stage~='use' or r.state~='done' or r.merc or r.sent~=true or r.consumed~=true
    or not integer(r.sends) or r.sends<1
    or r.interrupted or r.player_interrupted or r.publication_invalid
    or r.id~=pending.id or r.code~=pending.code or r.class_id~=pending.class_id or r.first_sent~=pending.sent
    or r.at~=charon.now() or r.polled_frame~=self.frame or self.healing~=true then return end
  if pending.was_active then
    if not pending.episode or pending.episode~=self.episode then return end
  elseif pending.edge then
    self.episode={onset=pending.edge,onset_id=r.id,used=false}
  else return end
  self.latest={id=r.id,class_id=r.class_id,code=r.code,frame=self.frame,episode=self.episode}
end

-- Retain only the native start proved by normal neural execution; no binding wrapper.
function delivery:cast_started(me,r)
  if not self.context then return end
  if not eligible(me,self.bot) then self:leave();return end
  local frame=charon.frame()
  if self.frame~=frame or not same(self.context,context(me,self.bot)) or r.started~=true
    or not integer(r.frame) or r.player_id~=me.id or r.area~=me.area or r.after_mode~=10
    or r.ordinary_valid~=true or not integer(r.phase256) or not integer(r.cycle256)
    or not integer(r.speed256) or r.speed256<=0 or r.phase256>=r.cycle256
    or not integer(r.skill_id) or r.current_skill_id~=r.skill_id or not owner(r.skill_owner)
    or r.current_skill_owner~=r.skill_owner then
    self.cast=nil;return
  end
  -- Receipt and motion use ClientFrame; continuity below uses the script tick.
  local motion=game.motion and game.motion()
  if not motion or motion.frame~=r.frame or motion.game_id~=self.context.game
    or motion.player_id~=me.id or motion.area~=me.area or motion.mode~=r.after_mode then
    self.cast=nil;return
  end
  self.cast={frame=frame,phase=r.phase256,cycle=r.cycle256,speed=r.speed256}
end

function delivery:allow(me,bot,boss,life,dry,stuck,reserve)
  if not self.context then return false end
  if not eligible(me,bot) then self:leave();return false end
  local frame=charon.frame()
  local episode,latest=self.episode,self.latest
  local valid=self.frame==frame and same(self.context,context(me,bot)) and episode and latest
    and latest.episode==episode and self.healing==true and game.state and game.state('player',me.id,100)==true
    and me.alive==true and not me.in_town and me.area==encounter.AREA and bot.state=='andariel'
    and bot.data and bot.data.boss_engaged==true and boss and integer(boss.id) and boss.id==bot.data.boss_id
    and boss.class_id==encounter.CLASS
    and boss.area==me.area and boss.alive==true and type(boss.life_percent)=='number'
    and boss.life_percent>0 and boss.life_percent<100 and not dry and not stuck
    and life<reserve
  local projected=valid and self.combat:projected_health_percent(me,life)
  if not projected or projected<reserve*100 then self:retire('current recovery proof unavailable');return false end
  local control=act.ready()==true and 'ready'
    or self.combat:holds_checked_leg(me)==true and 'checked retreat'
    or self.cast and cast_valid(self.cast,me,frame) and 'ordinary cast'
  if not control then self:retire('current control proof unavailable');return false end
  if self.admission then
    if self.admission.boss~=boss.id or (self.admission.frame~=frame-1 and self.admission.frame~=frame) then
      self:retire('encounter or recovery frame changed');return false
    end
    self.admission.frame=frame
    return true
  end
  if episode.used then return false end
  episode.used=true
  self.admission={boss=boss.id,frame=frame,reserve=reserve}
  print(string.format('bossdelivery: admitted boss=%d onset_item=%d dose=%d projected=%g control=%s',
    boss.id,episode.onset_id,latest.id,projected,control))
  return true
end

return delivery
