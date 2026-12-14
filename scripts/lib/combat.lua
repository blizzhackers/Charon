-- Fighting, potions and point spending for in-game scripts, one tick at a time.
--
--   local combat = require('lib.combat').new(builds.for_class(game.me().class))
--   function tick()
--     local me = game.me()
--     combat:upkeep(me)                       -- potions, stat and skill points
--     if combat:dodge(me) then return end
--     if combat:buff(me) then return end
--     if combat:threat(me, 20) then combat:fight(me, 20) end
--   end
--
-- The authored neural policy ranks legal attacks and native tactical routes.
-- This module owns shared survival, target acquisition and action readiness.

local move = require 'lib.move'
local stamina = require 'lib.stamina'
local supplies = require 'lib.supplies'
local value = require 'lib.value'
local world = require 'lib.world'
local action = require 'lib.action'
local intent = require 'lib.intent'

local combat = {}
combat.__index = combat

local REJUV_LIFE, POTION_MANA = 0.30, 0.25
local HEALTH_FLOOR = 0.50 -- oversized potions remain available below or at half current life
local HEAL_FIRST_MS = 1000 -- how long the policy's word that a fight waits on her life stands
local HEALTH_POTION_STATE = 100 -- STATE_healthpot, headers/ghidra/enums.h
local HEALTH_PROJECTION = 74 -- client hpregen holds projected final life percent (health orb)
-- Fit the normal dose; unpredictable critical doubling is reflected in the later projection.
local HEALTH_DOSES, HEALTH_COEFFICIENT = supplies.HEALTH_DOSES, supplies.HEALTH_COEFFICIENT
local REJUV_PERCENT = supplies.REJUV_PERCENT
local WIN_MS = 500 -- how long the policy's last projection of the fight stays current
-- The last mana potions are for elites (the maintainer: "save a couple
-- potions for elite packs"; "in normal we basically need to reserve enough
-- mana potions to kill elites, since they drop a lot of potions (it's
-- basically a net zero)"). With this many or fewer left she drinks only in a
-- fight with an elite, its company or a boss, and counts as out of potions
-- otherwise: the staff where it will do, a restock where it will not. That
-- is for a character who cannot pay for a restock; one who can drinks what
-- she has and buys more (the campaign says which, in `elite_reserve`).
local ELITE_RESERVE = 2

-- Mana potions she may drink in the fight in hand.
-- (None where the campaign says they are to be kept, `hold_mana`: the Blood
-- Moor, whose monsters fall to a blow or two of the staff. The maintainer,
-- 2026-11-15: "we can probably just make a 'no mana potions in the blood
-- moor' since we can 1 or 2 shot stuff even with a staff". With no cast and
-- no blow she will strike they are hers all the same: see combat:stuck.)
function combat:spare_mana()
  if self.hold_mana and not self.reserve_open then return 0 end
  local t = charon.now()
  local elite = (self.elite_at and t - self.elite_at <= WIN_MS) or (self.boss_at and t - self.boss_at <= WIN_MS)
  -- (Nor are they kept while she has no cast and no blow she will strike: see combat:stuck.)
  return math.max(0, supplies.mana() - ((elite or self.elite_reserve == false or self.reserve_open) and 0 or ELITE_RESERVE))
end

-- In a fight she is casting or striking; there is no waiting for her pool
-- (the maintainer, 2026-11-14: "she should never wait to regen anything... if
-- she's out of mana and meleeing is risky that's essentially a fail mode";
-- "we're always casting or meleeing in combat mode, if we can't do either we
-- need to restock, and if we can't restock, then we abort"). The policy
-- notes each tick it has a target, no mana for a cast, nothing left to drink
-- and no blow it will strike (`stuck_since`, `stuck_seen`); true once that
-- has lasted STUCK_MS, which is a step back and the walk up to a blow.
local STUCK_MS = 2000
local STUCK_REPORT_MS = 400 -- tolerate gaps between decisions, including a short dodge
function combat:report_stuck(blocked)
  if not blocked then
    self.stuck_since, self.stuck_seen = nil, nil
    return
  end
  local t = charon.now()
  if not self.stuck_since or not self.stuck_seen or t < self.stuck_seen or t - self.stuck_seen > STUCK_REPORT_MS then
    self.stuck_since = t
  end
  self.stuck_seen = t
end

function combat:stuck()
  local t = charon.now()
  return self.stuck_since ~= nil and t - self.stuck_since >= STUCK_MS
    and t - self.stuck_seen <= STUCK_REPORT_MS
end

local INTAKE_MS = 2000 -- life lost is measured over this window: long enough for a few blows
combat.INTAKE_MS = INTAKE_MS -- the policy models the same seconds
local DRY_RESUME = 0.5 -- once dry, fights are sought again from this share of the mana pool
local MANA_POTION_STATE = 106 -- STATE_manapot, headers/ghidra/enums.h
-- A mana potion already drunk is still filling her pool.
function combat:mana_coming(me)
  return game.state('player', me.id, MANA_POTION_STATE) and true or false
end
local BELT_RETRY_MS = 3000 -- retry refused inventory transfers without flooding the belt
local ACTION_MS = 80        -- selection is synchronous; animation readiness governs cast cadence
local RETARGET_MS = 400     -- keep focus without chasing a stale target through a pack
local MISSILE_LEAD = 600    -- ms of observed flight to avoid while starting the next cast
combat.MISSILE_LEAD = MISSILE_LEAD
local DODGE_CHECK_MS = 120  -- short native searches, at most eight per second
local ESCAPE_RETRY_MS = 400 -- let attacks proceed between refused native paths, then reassess changing traffic
local LOOT_WALK = 12       -- match nearby loot range; only straight walks, never planned detours
local LOOT_MELEE = 7       -- melee reach plus room for enemies to close during the walk
local LOOT_SIGHT = 24      -- match the nearby missile observation radius for ranged exposure
local LOOT_DOOR = 4        -- wide doors can block a corridor away from their center

function combat.new(build, controller)
  local self = setmetatable({
    build = build,
    ignored = {},        -- unit id -> time until which it is skipped
    kills = 0,
    last_potion = 0, last_mana = 0, last_points = 0, last_action = 0,
    losses = {}, -- recent drops in life, for intake()
    misses = 0, -- casts at the target since its life last dropped
  }, combat)
  self.neural = controller or require('lib.neural_combat').new()
  return self
end

local function now() return charon.now() end

function combat:known_skills()
  local known = {}
  for _, skill in ipairs(game.skills()) do
    if skill.name ~= '' and (skill.owner == nil or skill.owner == -1 or skill.owner == 4294967295) then
      known[skill.name] = skill
    end
  end
  return known
end

local function skill_level_cap(info, level)
  local cap = info.max_level
  if level and info.required_level and info.required_level > 0 then
    cap = math.min(cap, math.max(0, level - info.required_level + 1))
  end
  return cap
end

-- Next skill to put a point in, following the build order and learning
-- prerequisites first.
function combat:next_skill(me)
  local ranks = {}
  for _, skill in pairs(self:known_skills()) do ranks[skill.id] = skill.base_level end
  local by_name, by_id = {}, {}
  for _, info in ipairs(game.class_skills()) do by_name[info.name], by_id[info.id] = info, info end
  local function learnable(info, depth)
    if depth > 4 or info.required_level > me.level or (ranks[info.id] or 0) >= skill_level_cap(info, me.level) then
      return nil
    end
    for _, required in ipairs(info.prerequisites) do
      if (ranks[required] or 0) == 0 then
        return by_id[required] and learnable(by_id[required], depth + 1)
      end
    end
    return info
  end
  local wanted = {}
  local overflow = self.build.skill_overflow
  for _, name in ipairs(self.build.skills) do
    wanted[name] = (wanted[name] or 0) + 1
    local info = by_name[name]
    if info and (ranks[info.id] or 0) < wanted[name] then
      local pick = learnable(info, 0)
      if pick then return pick end
      if overflow and overflow ~= name and info.required_level <= me.level
        and (ranks[info.id] or 0) >= skill_level_cap(info, me.level) then
        local spare = by_name[overflow]
        if spare then return learnable(spare, 0) end
      end
      return nil -- hold the point when the next planned skill is not ready
    end
  end
  if overflow and by_name[overflow] then return learnable(by_name[overflow], 0) end
end

-- Whether the points already spent stray from the build order: a skill the
-- order never takes, or more ranks than it wants by now. A reset fixes that.
function combat:off_build()
  local ranks, spent = {}, 0
  for _, skill in pairs(self:known_skills()) do
    -- base_level counts spent points only (item bonuses excluded); class -1
    -- is the shared basics (Attack, Throw, scrolls).
    local info = game.skill_info(skill.id)
    if info and info.class_id >= 0 then
      ranks[skill.name] = skill.base_level
      spent = spent + skill.base_level
    end
  end
  local wanted, overflow_cap = {}, 0
  local overflow = self.build.skill_overflow
  for i = 1, math.min(spent, #self.build.skills) do
    local name = self.build.skills[i]
    wanted[name] = (wanted[name] or 0) + 1
  end
  if overflow then
    for _, name in ipairs(self.build.skills) do
      if name == overflow then overflow_cap = overflow_cap + 1 end
    end
  end
  for name, rank in pairs(ranks) do
    local cap = wanted[name] or 0
    if overflow and name == overflow then cap = math.max(cap, overflow_cap) end
    if rank > cap then return true, name end
  end
  return false
end

local STRENGTH = 0 -- act.add_stat's and the game's number for it
local ALLOCATION = 'combat.allocation.'
local ALLOCATION_FIELDS = {'kind','id','base','state','why','sends','first_sent','waiting_from','frame','inconsistent','refused'}
local function allocation_save(r,scope)
  store.set(ALLOCATION..'publication','writing:'..scope)
  for _,field in ipairs(ALLOCATION_FIELDS) do store.set(ALLOCATION..field,r[field]) end
  store.set(ALLOCATION..'publication','ready:'..scope)
end
local function allocation_rank(kind,id,me)
  if kind=='stat' then return game.base_stat and game.base_stat('player',me.id,id) end
  if not game.skills then return nil end
  local skills,complete=game.skills()
  if type(skills)~='table' or complete~=true then return nil end
  local rank
  for _,skill in ipairs(skills) do
    if skill.id==id and (type(skill.owner)~='number' or (skill.owner~=-1
      and (skill.owner<0 or skill.owner>4294967295 or skill.owner%1~=0))) then return nil end
    if skill.id==id and (skill.owner==-1 or skill.owner==4294967295) then
      if rank~=nil or type(skill.base_level)~='number' then return nil end
      rank=skill.base_level
    end
  end
  return rank or 0
end
local function spend_points(self,me)
  local function status(state,why,r)
    if state=='blocked' and why~=self.allocation_failure then print('combat: allocation blocked: '..why) end
    self.allocation_state,self.allocation_failure=state,why
    return state,r
  end
  local epoch=charon.game_id and charon.game_id()
  if not epoch or not me or not me.id or not me.name or not me.alive then
    return status('blocked','no live player in a ready game')
  end
  local scope=tostring(epoch)..':'..tostring(me.id)..':'..#me.name..':'..me.name
  if self.allocation_scope~=scope then
    self.allocation_scope,self.allocation_fault=scope,nil
  end
  local publication=store.get(ALLOCATION..'publication')
  if publication=='writing:'..scope then error('incomplete allocation publication') end
  if publication~='ready:'..scope then
    if publication==nil then
      for _,field in ipairs(ALLOCATION_FIELDS) do
        if store.get(ALLOCATION..field)~=nil then error('unversioned allocation ownership') end
      end
    elseif type(publication)~='string' or not (publication:match('^ready:%d+:%d+:%d+:')
      or publication:match('^writing:%d+:%d+:%d+:')) then
      error('invalid allocation publication')
    end
    allocation_save({},scope)
  end
  local r={}
  for _,field in ipairs(ALLOCATION_FIELDS) do r[field]=store.get(ALLOCATION..field) end
  local frame=charon.frame()
  if r.kind then
    if (r.kind~='stat' and r.kind~='skill') or type(r.id)~='number' or r.id<0 or r.id%1~=0
      or type(r.base)~='number' or r.base<0 or r.base%1~=0
      or (r.state~='pending' and r.state~='done' and r.state~='failed') or type(r.sends)~='number'
      or type(r.first_sent)~='number' or type(r.waiting_from)~='number' or type(r.frame)~='number' then
      error('invalid durable allocation receipt')
    end
    if r.state=='done' then
      if r.frame==frame then return status('done',nil,r) end
      allocation_save({},scope)
    else
      local rank=allocation_rank(r.kind,r.id,me)
      if not r.refused and not r.inconsistent and rank==r.base+1 then
        if r.state=='failed' then
          print('combat: allocation late proof: '..r.kind..' '..r.id)
        else
          local receipt=action.new {name='allocate '..r.kind..' '..r.id,send=function() end,done=function() return true end}
          receipt.sends,receipt.first_sent=r.sends,r.first_sent
          receipt:tick()
        end
        r.state,r.why,r.frame='done',nil,frame
        allocation_save(r,scope)
        return status('done',nil,r)
      end
      if not r.refused and rank~=nil and rank~=r.base then
        if not r.inconsistent then print('combat: allocation FAILED: inconsistent allocated base rank') end
        r.state,r.why,r.inconsistent='failed','inconsistent allocated base rank',true
      end
      if r.state~='failed' then
        local request=action.new {
          name='allocate '..r.kind..' '..r.id,
          send=function() error('an owned allocation cannot be resent') end,
          done=function() return false end,
        }
        request.state,request.sends,request.first_sent,request.waiting_from=r.state,r.sends,r.first_sent,r.waiting_from
        r.state,r.why=request:tick()
      end
      allocation_save(r,scope)
      return status(r.state,r.why,r)
    end
  else
    for _,field in ipairs(ALLOCATION_FIELDS) do
      if r[field]~=nil then error('invalid empty allocation receipt') end
    end
  end
  if self.allocation_fault then return status('failed',self.allocation_fault) end
  if type(me.stat_points)~='number' or type(me.skill_points)~='number' then
    return status('blocked','missing unspent point metadata')
  end
  r={}
  if me.stat_points > 0 then
    local stats = self.build.stats
    -- Strength first, to what the build's armour asks for: by her own
    -- points, since what gear adds goes when the gear does.
    local goal = self.build.strength
    local own = goal and me.level >= (self.build.strength_level or 1)
      and game.base_stat and game.base_stat('player', me.id, STRENGTH) or nil
    if goal and me.level >= (self.build.strength_level or 1) and type(own)~='number' then
      return status('blocked','missing base strength')
    end
    if own and own < goal then
      r.id=STRENGTH
    else
      if not stats or #stats==0 then return status('blocked','missing build stat order') end
      r.id=stats[(me.stat_points - 1) % #stats + 1]
    end
    r.kind='stat'
  elseif me.skill_points > 0 then
    local ok,info=pcall(self.next_skill,self,me)
    if not ok then return status('blocked','missing skill allocation metadata') end
    if info then
      r.kind,r.id='skill',info.id
    end
  end
  if not r.kind then return status('idle') end
  r.base=allocation_rank(r.kind,r.id,me)
  if type(r.base)~='number' then return status('blocked','missing allocated base rank') end
  local request=action.new {
    name='allocate '..r.kind..' '..r.id,
    done=function() return false end,
    send=function()
      -- Publish ownership before the native call, including a reload during it.
      r.state,r.sends,r.first_sent,r.waiting_from,r.frame='pending',1,now(),now(),frame
      allocation_save(r,scope)
      local ok,sent=pcall(function()
        if r.kind=='stat' then return act.add_stat(r.id,1) else return act.add_skill(r.id) end
      end)
      if not ok then return false,'native allocation error: '..tostring(sent) end
      if sent==false then r.refused,r.sends=true,0; return false,'native allocation refused' end
    end,
  }
  r.state,r.why=request:tick()
  allocation_save(r,scope)
  return status(r.state,r.why,r)
end

function combat:spend_points(me)
  local ok,state,receipt=pcall(spend_points,self,me)
  if ok then return state,receipt end
  local why='allocation observation/storage error: '..tostring(state)
  if self.allocation_failure~=why then print('combat: allocation FAILED: '..why) end
  self.allocation_state,self.allocation_failure,self.allocation_fault='failed',why,why
  return 'failed'
end

local function potion_slots()
  return (game.inventory_slots or game.items)()
end

-- Uses a belt slot, or the inventory when the belt has none of that kind.
local function use_potion(me,prefix,kind)
  local best
  for _,item in ipairs(potion_slots()) do
    if world.potion_kind(item.code)==prefix and supplies.available(item,me)
      and (item.location=='belt' or item.location=='container' and item.page==0)
      and (not best or item.location=='belt' and (best.location~='belt' or item.grid_x<best.grid_x)) then best=item end
  end
  if not best then return false end
  return supplies.use(me,best,kind)
end

-- Largest complete dose that fits; with none, the largest of which half
-- would be used (the maintainer, 2026-11-15, watching her walk into elites
-- hurt: "she should probably potion proactively, let's raise the minimum
-- potion threshold to half of the potion's full healing value"); with
-- emergency fallbacks when none does. Until then a potion was drunk only
-- when she lacked all it heals: with a potion of 30 and a life of 90, not
-- above two thirds of her life. (Healing potions: a rejuvenation is still
-- kept until all of it would be used.)
--   FIGHT_DOSE  for staff work that waits on her life (`fight`): the share
--               of a potion that must still be of use. Any potion at all
--               was drunk for that: the first sorceress at one player, at
--               level 1 among nine Fallen, drank three in ten seconds
--               lacking 2 and 4 life of her 40 (each one filled her at
--               once, its state ended, and the next blow asked for another),
--               and the run was given up a moment later with none left.
local DOSE_USED, FIGHT_DOSE = 0.5, 0.25
local function health_potion(me, gap, emergency, critical, fight)
  local hp, strongest, first_hp, rv, first_rv, half_hp, fight_hp
  local function before(item, other)
    if not other then return true end
    if item.location ~= other.location then return item.location == 'belt' end
    if item.location == 'belt' then return item.grid_x < other.grid_x end
    return item.id < other.id
  end
  local function better(candidate, current)
    return not current or candidate.amount > current.amount
      or (candidate.amount == current.amount and before(candidate.item, current.item))
  end
  for _, item in ipairs(potion_slots()) do
    if item.location == 'belt' or (item.location == 'container' and item.page == 0) then
      -- Only potions fit a belt, so an unlisted tier there is still a dose;
      -- loose inventory items must be exact potion codes.
      local kind = item.location == 'belt' and item.code and item.code:sub(1, 2) or world.potion_kind(item.code)
      if (kind == 'hp' or kind == 'rv') and supplies.available(item,me) then
        local amount
        if HEALTH_DOSES[item.code] and HEALTH_COEFFICIENT[me.class] then
          amount = HEALTH_DOSES[item.code] * HEALTH_COEFFICIENT[me.class]
        elseif REJUV_PERCENT[item.code] then
          amount = me.max_life * REJUV_PERCENT[item.code] / 100
        end
        local candidate = {item=item, amount=amount}
        -- Legacy emergency ordering: lowest belt slot, otherwise the first inventory item.
        local first
        if kind == 'hp' then first = first_hp else first = first_rv end
        if not first or (item.location == 'belt' and before(item, first.item)) then
          if kind == 'hp' then first_hp = candidate else first_rv = candidate end
        end
        if amount then
          if kind == 'hp' then
            if better(candidate, strongest) then strongest = candidate end
            if amount <= gap and better(candidate, hp) then hp = candidate end
            if amount * DOSE_USED <= gap and better(candidate, half_hp) then half_hp = candidate end
            if fight and amount * FIGHT_DOSE <= gap and better(candidate, fight_hp) then fight_hp = candidate end
          elseif amount <= gap and better(candidate, rv) then rv = candidate end
        end
      end
    end
  end
  local selected = (critical and first_rv) or hp or (emergency and (strongest or first_hp)) or half_hp or fight_hp
    or (emergency and first_rv) or rv
  if not selected then return false end
  local item = selected.item
  local sent,receipt=supplies.use(me,item,'health')
  if not sent then return false end
  print(string.format('combat: health potion request %s (normal %s, unfilled %.1f, %s)', item.code,
    selected.amount and string.format('%.1f', selected.amount) or 'unknown', gap,
    item.location == 'belt' and ('belt slot ' .. item.grid_x) or 'inventory'))
  return true,receipt
end

-- Her hireling is given a healing potion from the belt when she is hurt, as
-- a player does with shift and the belt key (the maintainer, 2026-11-15:
-- "the rogue dies easily. Are we giving her health potions?" She was given
-- none: in her first fifteen minutes the Rogue fell after two and was gone
-- for the other thirteen).
--   below  the share of her life under which she is given one,
--   every  no sooner than this after the last: a potion heals over seconds,
--   keep   healing potions in the belt that stay the sorceress's own
--   poisoned   the game's state for poison (States.txt; 11, cold, is the one read for a chill),
--   cure_every no sooner than this after the last antidote
local HIRELING_POTION = { below = 60, every = 3000, keep = 1, poisoned = 2, cure_every = 10000 }
function combat:tend(me)
  local t=now()
  for _,kind in ipairs{'merc_heal','merc_cure'} do
    local status,receipt=supplies.poll(me,kind)
    if status=='done' and receipt.consumed then
      if kind=='merc_cure' then self.cured_at=receipt.at else self.tended_at=receipt.at end
      print('combat: hireling potion acknowledged '..receipt.code)
    end
  end
  local with=town and town.mercenary and town.mercenary()
  if not with or with.dead then return end
  if game.state('monster',with.id,HIRELING_POTION.poisoned) and not me.cursor_item and act.ready()
    and (t-(self.cured_at or 0)>=HIRELING_POTION.cure_every or t<(self.cured_at or 0)) then
    local key='services.antidote.'..tostring(charon.game_id())..'.'..tostring(me.id)..'.'..tostring(me.name)..'.'
    local own=t<(store.get(key..'until') or 0) and math.max(0,2-(store.get(key..'count') or 0)) or 2
    own=math.max(0,own-supplies.outstanding(me,'antidote'))
    local count,first=0,nil
    for _,item in ipairs(potion_slots()) do
      if item.code=='yps' and item.location=='container' and item.page==0 and supplies.available(item,me) then
        count=count+1; first=first or item
      end
    end
    if first and count>own and supplies.use(me,first,'merc_cure',with) then return end
  end
  if t-(self.tended_at or 0)<HIRELING_POTION.every and t>=(self.tended_at or 0) then return end
  if (with.life_percent or 100)>=HIRELING_POTION.below then return end
  local count,belt,loose=0,nil,nil
  for _,item in ipairs(potion_slots()) do
    if world.potion_kind(item.code)=='hp' and supplies.available(item,me) then
      if item.location=='belt' then
        count=count+1
        if not belt or item.grid_x<belt.grid_x then belt=item end
      elseif item.location=='container' and item.page==0 then count=count+1; loose=loose or item end
    end
  end
  if count<=HIRELING_POTION.keep then return end
  if belt then supplies.use(me,belt,'merc_heal',with)
  elseif loose and not me.cursor_item and act.ready() then supplies.use(me,loose,'merc_heal',with) end
end

local function health_projection(me, life)
  local projected = game.stat and game.stat('player', me.id, HEALTH_PROJECTION)
  if type(projected) == 'number' and projected >= 0 and projected <= 100 then
    local upper = math.min(100, projected + 1)
    -- The potion state can arrive before the stat agrees with current life.
    if upper >= life * 100 then return projected, upper end
  end
end

-- The reported lower percent for an active dose, without the dosing round-up.
function combat:projected_health_percent(me, life)
  if game.stat and game.state and game.state('player', me.id, HEALTH_POTION_STATE) then
    local projected = health_projection(me, life)
    return projected
  end
end

-- Reuse the race through an action's animation while its encounter is live.
local function live_fight_projection(self, me)
  local projection = self.fight_projection
  if not projection or self.target_id ~= projection.target or not me or not me.alive or me.in_town
    or me.id ~= projection.player or me.name ~= projection.player_name or me.class_id ~= projection.player_class
    or me.area ~= projection.area or me.max_life ~= projection.max_life
    or (charon.game_id and charon.game_id()) ~= projection.game_id then return end
  local age = now() - projection.at
  if age < 0 or age > WIN_MS then return end
  local target = game.unit('monster', projection.target)
  if not target or not target.alive or target.id ~= projection.target
    or target.class_id ~= projection.target_class or target.area ~= projection.target_area then return end
  -- Damage beyond the estimate for the entire fight invalidates the old race.
  -- Keep the remaining heal budget conservative while the current action settles.
  local lost = math.max(0, projection.life - me.life)
  if lost > projection.loss then return end
  return projection, projection.budget - lost
end

function combat:drink(me)
  supplies.upkeep(me)
  while supplies.poll(me,'belt')=='done' do end
  -- Town is safe and the healer (services) restores life and mana for free.
  if me.in_town then return end
  local health_state,health_receipt=supplies.poll(me,'health')
  if self.boss_delivery then self.boss_delivery:receipt(me,health_state,health_receipt) end
  supplies.poll(me,'mana')
  self:tend(me)
  local life = me.max_life > 0 and me.life / me.max_life or 1
  local health_active = (life < 1 or self.health_wait_logged)
    and game.state('player', me.id, HEALTH_POTION_STATE)
  if not health_active then self.health_wait_logged = nil end
  if life < 1 and now() - self.last_potion > 1200 then
    -- Below half, or when the staff work in hand waits on her life (the
    -- policy marks it each tick): then a potion though it heals more than
    -- she lacks. One at a time.
    local for_fight = self.heal_first ~= nil and now() - self.heal_first <= HEAL_FIRST_MS and not health_active
    local emergency = life <= HEALTH_FLOOR
    local gap = math.max(0, me.max_life - me.life)
    if health_active and not emergency then
      local _, upper = health_projection(me, life)
      if upper then
        local final = me.max_life * upper / 100
        gap = math.max(0, me.max_life - math.max(me.life, final))
      else
        gap = nil
      end
    end
    local used,receipt
    if gap then used,receipt=health_potion(me, gap, emergency, life < REJUV_LIFE, for_fight) end
    if used then
      self.last_potion = now()
      if self.boss_delivery then self.boss_delivery:requested(me,receipt,health_active) end
    elseif health_active and not emergency and not self.health_wait_logged then
      print('combat: waiting for queued health recovery (' .. (gap and string.format('unfilled %.1f', gap) or 'projection pending') .. ')')
      self.health_wait_logged = true
    end
  end
  local mana = me.max_mana > 0 and me.mana / me.max_mana or 1
  -- A potion restores mana over seconds: the fight in hand that needs more than
  -- we hold is fed from its first cast, not from the moment the mana is gone.
  local ahead = self.mana_need and me.mana < self.mana_need and mana < 0.8
    and live_fight_projection(self, me) ~= nil
  local low = mana < POTION_MANA or ahead
  -- A boss in sight (the campaign says so each tick) takes more mana than the
  -- pool holds: Andariel was met at 38% mana with ten potions in the belt,
  -- and two casts of Static Field later there was nothing to cast with.
  local boss = self.boss_at and now() - self.boss_at <= WIN_MS and mana < 0.8
  -- More mana potions extend regeneration; rejuvenations restore mana
  -- instantly and are kept for when it is low.
  if (low or boss) and now() - self.last_mana > 1500 and self:spare_mana() > 0
    and ((not game.state('player', me.id, MANA_POTION_STATE) and use_potion(me,'mp','mana')) or (low and use_potion(me,'rv','mana'))) then
    self.last_mana = now()
  end
end

-- Moves inventory potions into the belt between fights (the server fills free slots).
function combat:refill_belt(me)
  supplies.poll(me,'belt')
  if now() - (self.last_refill or 0) < 3000 then return end
  self.last_refill = now()
  self.belted = self.belted or {}
  local next_item, next_retry
  for _, item in ipairs(potion_slots()) do
    local kind = world.potion_kind(item.code)
    local retry = self.belted[item.id] or 0
    if item.location == 'container' and item.page == 0 and (kind == 'hp' or kind == 'mp' or kind == 'rv')
      and now() >= retry and supplies.available(item,me) and game.belt_slot(item) ~= nil then
      -- A refused potion must not monopolize every later refill tick.
      if not next_item or retry < next_retry then next_item, next_retry = item, retry end
    end
  end
  if next_item then
    -- Not sent while the belt is settling after a drink (the binding says
    -- so: see act.to_belt in the README): asked again in a moment.
    if not supplies.belt(me,next_item) then
      self.last_refill = now() - 2800
      print(string.format('combat: belt still settling, %s (item %s) not sent to it yet', tostring(next_item.code), tostring(next_item.id)))
      return
    end
    self.belted[next_item.id] = now() + BELT_RETRY_MS
    print(string.format('combat: to the belt, %s (item %s)', tostring(next_item.code), tostring(next_item.id)))
  end
end

-- Recasts a self-buff (build.buffs) whose state has run out, when nothing is
-- in our face and the mana is there. True when a cast (or the skill swap
-- before it) was issued this tick. Native deferred requests take precedence.
local BUFF_RETRY = 2000 -- after a cast, wait this long for the state to show
function combat:buff(me)
  local buffs = self.build.buffs
  if not buffs or me.in_town or self.resting then return false end
  local motion = game.motion and game.motion()
  if motion and (motion.pending_action or 0) ~= 0 then return false end
  if not act.ready() or now() - self.last_action < 150 then return false end
  if #self:hostiles(me, 5) > 0 then return false end
  self.buff_tried = self.buff_tried or {}
  local known
  for _, name in ipairs(buffs) do
    known = known or self:known_skills()
    local skill = known[name]
    if skill and skill.level > 0 and skill.usable and me.mana >= skill.mana
      and now() >= (self.buff_tried[name] or 0) then
      local info = game.skill_info(skill.id)
      local state = info and info.state or 0
      if state > 0 and not game.state('player', me.id, state) then
        if self:holds_checked_leg(me, motion or false) then return false end
        if me.right_skill ~= skill.id then
          if not act.select_skill('right', skill.id) then
            self.buff_tried[name] = now() + BUFF_RETRY
            print('combat: could not select buff ' .. name)
          end
        else
          act.cast('right', math.floor(me.x), math.floor(me.y))
          self.escape_progress = nil
          self.buff_tried[name] = now() + BUFF_RETRY
          print(string.format('combat: casting %s', name))
        end
        self.last_action = now()
        return true
      end
    end
  end
  return false
end

-- Life lost per second over the last INTAKE_MS. Only the drops between ticks
-- count: potions and regeneration raise life and must not hide the blows.
function combat:observe_life(me)
  local t = now()
  if self.life_seen and me.life < self.life_seen and not me.in_town then
    table.insert(self.losses, { at = t, loss = self.life_seen - me.life })
    self.lost_total = (self.lost_total or 0) + self.life_seen - me.life -- all of it, for value.observe
  end
  self.life_seen = me.life
  while self.losses[1] and t - self.losses[1].at > INTAKE_MS do table.remove(self.losses, 1) end
end

function combat:intake()
  local t, sum = now(), 0
  for _, entry in ipairs(self.losses) do
    if t - entry.at <= INTAKE_MS then sum = sum + entry.loss end
  end
  return sum / (INTAKE_MS / 1000)
end

-- Release engagement ownership without asking the client to do anything.
function combat:disengage(observed)
  self.stuck_since, self.stuck_seen = nil, nil
  if observed and observed.id == self.target_id and observed.alive == false then self.kills = self.kills + 1 end
  self.target_id, self.target_life, self.target_progress = nil, nil, nil
  self.plan, self.escape_progress, self.resting = nil, nil, false
  self.fight_projection, self.mana_need = nil, nil
  self.neural.wait_at, self.neural.wait_target = nil, nil
end

function combat:upkeep(me)
  supplies.upkeep(me)
  self:observe_life(me)
  if me.in_town then
    -- A town visit ends the field engagement, including its no-progress clocks.
    self:disengage()
  end
  if not me.alive then return end
  self:observe_missiles(me)
  self:spend_points(me)
  self:drink(me)
  if not self:threat(me, 12) then self:refill_belt(me) end
end

-- Whether the fight in hand is being won where we stand: the policy's own
-- projection leaves at least `margin` of what the fight may cost us.
function combat:winning(margin)
  if not self.fight_projection then return false end
  local projection, budget = live_fight_projection(self, game.me())
  return projection ~= nil and projection.loss <= (1 - margin) * budget
end

-- The fight with the monsters standing around `unit`, fought the way she
-- fights what she can: beside them, chilled, casting. A race (the
-- maintainer, 2026-11-15, of the measure this replaced, "a third of her life
-- in four seconds": "why a third of our life? Why aren't we comparing 'time
-- to die' to 'time to kill'?"):
--   to kill   the casts it takes, one monster after another, each for what a
--             cast lands on it from beside it (lib/neural_combat's `beside`),
--             at a cast every CAST_S; forever when her mana and the potions
--             in hand do not pay for them
--   to die    her life, and the healing in hand up to POTION_SHARE of a full
--             life, over what the pack takes from her a second at close
--             quarters: its blows (value.dps), chilled if she has Frost Nova
--             and they can be chilled, and what a Lightning Enchanted one of
--             them answers each cast with from there (value.answer)
-- Returns her share of the race lost, to kill / (to kill + to die): 0 for a
-- pack that cannot hurt her, a third when it would kill her in twice the
-- time she needs for it, a half when both take as long; and the two times.
local PACK_RADIUS, CAST_S, POTION_SHARE, BESIDE = 8, 0.55, 0.5, 1.4
function combat:pack_lethality(me, unit)
  local known = self.known_skills and self:known_skills() or {}
  local beside = self.neural and self.neural.beside
  local nova = known['Frost Nova']
  local chills = nova and (nova.level or 0) > 0 and nova.usable ~= false
  local rate, casts, cost = 0, 0, 0
  for _, other in ipairs(self:hostiles(me, 30)) do
    if world.distance(other, unit) <= PACK_RADIUS then
      local chilled = chills and value.chill(other.class_id) < 1 and value.through(value.resist(other, 'cold')) > 0
      rate = rate + value.dps(other, chilled) + value.answer(other, BESIDE)
      if beside then
        local lands, mana = beside(known, other)
        local life = value.life(other) * (other.life_percent or 100) / 100
        local needed = lands > 0 and math.ceil(life / lands) or math.huge
        casts, cost = casts + needed, cost + needed * mana
      end
    end
  end
  local to_kill = casts * CAST_S
  if cost > (me.mana or 0) + supplies.mana_points(me) then to_kill = math.huge end
  local purse = math.max(1, (me.life or 1) + math.min(supplies.life_points(me), POTION_SHARE * (me.max_life or 0)))
  local to_die = rate > 0 and purse / rate or math.huge
  if to_die == math.huge then return 0, to_kill, to_die end
  if to_kill == math.huge then return 1, to_kill, to_die end
  -- (A host with no way to reckon her casts: by what the pack takes in four
  -- seconds, as before.)
  if not beside then
    local share = rate * 4 / math.max(1, me.life)
    return share / (1 + share), to_kill, to_die
  end
  return to_kill / math.max(1e-6, to_kill + to_die), to_kill, to_die
end

-- Whether the build has nothing to fight with: its attack is unaffordable and
-- there is no mana potion to drink or at work. Once dry it stays dry until
-- half the pool is back, so that the trickle of regeneration is not spent a
-- cast at a time in the middle of what it cannot kill.
function combat:dry(me)
  local stocked = self:spare_mana() > 0 or game.state('player', me.id, MANA_POTION_STATE)
  if stocked or not self.attack_mana or (me.max_mana or 0) <= 0 then
    self.ran_dry = false
  elseif me.mana < self.attack_mana then
    self.ran_dry = true
  elseif self.ran_dry and me.mana >= me.max_mana * DRY_RESUME then
    self.ran_dry = false
  end
  return self.ran_dry or false
end

-- Spells are out of reach: resting for mana with no mana potion left to drink.
function combat:out_of_mana()
  local me = game.me()
  return self.resting and self:spare_mana() == 0
    and not (me and game.state('player', me.id, MANA_POTION_STATE))
end

-- Whether `unit` can reach us or be hit now: in line of sight (walls and
-- closed doors block it). A pack behind a wall is
-- not a threat until it walks round into view; counting it made us flee from,
-- and chase, monsters we could neither hit nor be hit by.
function combat:in_sight(unit)
  if not unit.x then return false end
  -- A door can change even when both actors stand still. Share the ray
  -- across selectors in this client update, with the same player snapshot.
  local frame = charon.frame and charon.frame() or now()
  if self.sight_frame ~= frame then
    self.sight_me, self.sight_frame = game.me(), frame
  end
  local me = self.sight_me
  self.sight = self.sight or {}
  local cached = self.sight[unit.id]
  if cached and cached.frame == frame and cached.x == unit.x and cached.y == unit.y then return cached.seen end
  local ok, seen = pcall(map.line_of_sight, me.x, me.y, unit.x, unit.y)
  seen = not ok or seen -- no answer (between rooms): count it, as before
  if not cached then
    cached = {}
    self.sight[unit.id] = cached
  end
  cached.frame, cached.x, cached.y, cached.seen = frame, unit.x, unit.y, seen
  return seen
end

function combat:usable(unit)
  if not world.hostile(unit) then return false end
  if (self.ignored[unit.id] or 0) >= now() then
    -- One given up from beyond her reach (see the policy's wait) is hers
    -- again when it is within it: the search of a level walks up to what is
    -- left, and with the monster still set aside she arrived beside the last
    -- one in the Den, did nothing, and walked off, for four minutes.
    local me = self.unreached and self.unreached[unit.id] and unit.x and game.me()
    if not me or world.distance(me, unit) > self.build.range then return false end
    self.ignored[unit.id], self.unreached[unit.id] = nil, nil
  end
  return self:in_sight(unit)
end

-- Reuse one client snapshot throughout a tick; ignored targets still threaten us.
function combat:monsters()
  local frame = charon.frame and charon.frame() or now()
  if self.monster_frame ~= frame then
    self.monster_frame, self.monster_list = frame, game.units('monster')
  end
  return self.monster_list
end

-- Whether a healing potion is still at work in her: hurt, with the game's
-- state for one on her.
function combat:mending(me)
  return (me.life or 0) < (me.max_life or 0) and game.state('player', me.id, HEALTH_POTION_STATE) or false
end

-- Smith's rule minimizes cumulative harm for independent targets that
-- keep attacking until killed. Estimate that order for a bolt caster on
-- the road. Use one snapshot for both initial choice and retargeting.
local function priority(self, me, unit)
  if not self.build.order_by_exposure or not me.area or me.area < 26 or me.area >= 37
    or unit.class_id == 156 then return value.priority(unit, me, self.build.element) end
  local frame = charon.frame and charon.frame() or now()
  if self.order_frame ~= frame or self.order_area ~= me.area then
    self.order_frame, self.order_area = frame, me.area
    self.order_scores, self.order_skills = {}, self:known_skills()
  end
  local score = self.order_scores[unit.id]
  if score then return score end
  local seconds = self.neural.clear_seconds(self.order_skills, me, unit)
  score = seconds and value.harm(unit, me) / seconds or -1
  -- Keep the resurrector preference from value.priority within reach.
  if seconds and value.is_resurrector(unit) and world.distance(me, unit) <= self.build.range then score = score + 50 end
  self.order_scores[unit.id] = score
  return score
end

-- Best hostile to fight within `radius`, or nil.
-- While a healing potion is still at work in her, an elite and its minions
-- are not picked a fight with (the maintainer, 2026-11-15: "let her avoid
-- engaging elite monsters when a potion is still doing work"): only one
-- that is upon her, or a boss. The fight's own choices do the rest
-- (lib/neural_combat: no step toward one meanwhile).
local MENDING_UPON = 4.5
function combat:threat(me, radius, accept)
  local best, best_score
  local mending = self:mending(me)
  for _, unit in ipairs(self:monsters()) do
    local put_off = mending and not unit.boss and (unit.unique or unit.superunique or unit.champion or unit.minion)
      and unit.x and world.distance(me, unit) > MENDING_UPON
    if not put_off and unit.x and world.distance(me, unit) <= radius and self:usable(unit) and (not accept or accept(unit)) then
      local score = priority(self, me, unit)
      -- Immune monsters only matter when they are in our face.
      if score >= 0 or world.distance(me, unit) < 4 then
        if not best_score or score > best_score then best, best_score = unit, score end
      end
    end
  end
  return best
end

-- What stands in the way of a target she cannot reach yet (see combat:fight).
--   upon   this near her, wherever it stands
--   aside  or this far at most from the straight line to the target
local WAY = { upon = 4.5, aside = 3 }
-- What ground fire takes a second, as a share of her full life, on the map
-- of what each subtile costs her (the maintainer: "make ground effects like
-- burning fire contribute to the damage taken per second in the risk
-- calculations"). Assumed: the client does not hold a patch's damage, and
-- none burned in twenty-three runs of Act 1 to measure one by.
local FIRE_SHARE = 0.25
local SAFER_GAIN = 0.175    -- minimum danger reduction logged as a safer completed route
local EVADE_TIMEOUT = 600    -- moving enemies invalidate a route quickly
local ESCAPE_PROGRESS = 0.75 -- actual subtiles traveled before renewing a tactical movement budget
local STALL_BREAK_MS = 600   -- time for a blow at what stands in the way to land (lib.move's BREAK_MS)

local function exact_coordinate_motion(motion, point)
  return motion and motion.active == true and (motion.mode == 2 or motion.mode == 3 or motion.mode == 6)
    and motion.target_token_present == false and not motion.path_target
    and motion.pending_action == 0 and motion.queued_action == 0
    and motion.target_x == point.x and motion.target_y == point.y
    and motion.goal_x == point.x and motion.goal_y == point.y
    and motion.end_x == point.x and motion.end_y == point.y
end

local function arrival_mode(mode)
  return mode == 1 or mode == 2 or mode == 3 or mode == 6
end
local function arrival_integer(n)
  return type(n) == 'number' and n >= 0 and n < 9007199254740992 and n == math.floor(n)
end
local function arrival_coord(n)
  if type(n) == 'number' and n >= 0 and n <= 65535 then return math.floor(n) end
end
local function at_arrival_point(me, leg, owned_cell)
  return me and me.alive and not me.in_town and me.id == leg.player_id and me.area == leg.area
    and (not leg.name or me.name == leg.name)
    and (me.x == leg.x+0.5 and me.y == leg.y+0.5
      or owned_cell and arrival_coord(me.x) == leg.x and arrival_coord(me.y) == leg.y)
end
local function movement_native_frame(frame)
  if charon.client_frame then return charon.client_frame() end
  return frame -- legacy checked-path proofs require aligned counters
end
local function arrival_superseded(motion, leg)
  if motion.target_token_present == true or motion.path_target
    or arrival_integer(motion.pending_action) and motion.pending_action ~= 0
    or arrival_integer(motion.queued_action) and motion.queued_action ~= 0 then return true end
  if motion.active ~= true then return false end
  for _,key in ipairs({'target_x','goal_x','end_x'}) do
    if arrival_integer(motion[key]) and motion[key] ~= leg.x then return true end
  end
  for _,key in ipairs({'target_y','goal_y','end_y'}) do
    if arrival_integer(motion[key]) and motion[key] ~= leg.y then return true end
  end
  return false
end

-- A stopped player in the final cell has finished an owned path even if GetHit
-- stopped the player just before its center.
local function reconcile_escape_arrival(self, me)
  local progress = self.escape_progress
  local leg = progress and (progress.arrival or progress.exact_leg)
  if not leg then return end
  local owned_cell = leg.final_plan and self.plan == leg.final_plan
  local at_center = at_arrival_point(me, leg)
  local at_endpoint = at_center or owned_cell and at_arrival_point(me, leg, true)
  local hit_endpoint = me.mode == 4 and at_endpoint
  if self.last_action ~= leg.at or not me.alive or me.in_town or not (arrival_mode(me.mode) or hit_endpoint)
    or me.id ~= leg.player_id or me.area ~= leg.area or leg.name and me.name ~= leg.name then
    progress.arrival, progress.exact_leg = nil, nil;return
  end
  if not at_endpoint or not game.motion or not game.me
    or not charon.game_id or charon.game_id() ~= leg.game_id then return end
  local frame = charon.frame and charon.frame()
  if not frame or not leg.script_frame or frame <= leg.script_frame then return end
  local native_frame = charon.client_frame and charon.client_frame()
  if charon.client_frame and not arrival_integer(native_frame) then return end
  local motion = game.motion()
  if not motion or not arrival_integer(motion.frame)
    or charon.client_frame and motion.frame ~= native_frame
    or leg.native_frame and motion.frame <= leg.native_frame then return end
  if arrival_integer(motion.game_id) and motion.game_id ~= leg.game_id
    or arrival_integer(motion.player_id) and motion.player_id ~= leg.player_id
    or arrival_integer(motion.area) and motion.area ~= leg.area then
    progress.arrival, progress.exact_leg = nil, nil;return
  end
  if motion.game_id ~= leg.game_id or motion.player_id ~= leg.player_id or motion.area ~= leg.area then return end
  if arrival_superseded(motion, leg) then
    progress.arrival, progress.exact_leg = nil, nil;return
  end
  local ok, live = pcall(game.me)
  if hit_endpoint then
    -- GetHit preserves the observation until the player can move again.
    if ok and live and (not at_arrival_point(live, leg, owned_cell) or live.mode ~= 4) then
      progress.arrival, progress.exact_leg = nil, nil
    end
    return
  end
  if not at_center and (motion.mode ~= 1 or motion.active ~= false) then return end
  if motion.mode ~= me.mode or not arrival_mode(motion.mode)
    or not (exact_coordinate_motion(motion, leg) or motion.active == false
      and motion.pending_action == 0 and motion.queued_action == 0
      and motion.target_token_present == false and not motion.path_target) then return end
  if not ok or not at_arrival_point(live, leg, owned_cell) or live.x ~= me.x or live.y ~= me.y
    or live.mode ~= motion.mode or charon.game_id() ~= leg.game_id
    or charon.frame() ~= frame then return end
  local exact = progress.exact_leg
  progress.arrival, progress.exact_leg, self.escape_progress = nil, nil, nil
  if self.plan and self.plan.exact_leg == exact then self.plan.exact_leg = nil end
end

local function escape_progress_state(me, progress, t)
  if t-progress.requested > EVADE_TIMEOUT+ESCAPE_RETRY_MS then return 'inactive' end
  if world.distance(me, progress) >= ESCAPE_PROGRESS then return 'moved' end
  if t-progress.at >= EVADE_TIMEOUT then return 'stalled' end
end

-- Charge only an interval observed entirely in forced hit recovery. A gap,
-- changed request or uncertain identity cannot extend the movement budget.
-- The plan, action cadence and absolute expiry still use their original times.
local function observe_recovery(self, me, ready)
  local p = self.escape_progress
  if not p or not p.issue_game then return end
  local frame = charon.client_frame and charon.client_frame()
  local t = now()
  if ready or me.mode ~= 4 or p.requested ~= self.last_action
    or me.id ~= p.issue_player or me.area ~= p.issue_area or charon.game_id() ~= p.issue_game
    or not arrival_integer(frame) or t < p.requested then
    p.hit_frame = nil
    return
  end
  if p.hit_frame and frame == p.hit_frame + 1 and t > p.hit_at
    and p.hit_at >= p.at and p.hit_at - p.at < EVADE_TIMEOUT then
    p.at = p.at + (t - p.hit_at)
  end
  p.hit_frame, p.hit_at = frame, t
end

-- Accepted requests can still be blocked by live traffic; replacement plans
-- share the same progress budget until the player actually moves.
local function stalled_escape(self, me)
  local progress, t = self.escape_progress, now()
  if not progress or not act.ready() then return false, false end
  local status = escape_progress_state(me, progress, t)
  if status == 'inactive' then
    self.escape_progress = nil -- an inactive escape must not poison the next fight
  elseif status == 'moved' then
    progress.x, progress.y, progress.at = me.x, me.y, t
  elseif status == 'stalled' then
    local plan = self.plan
    local point = plan and plan.path and plan.path[plan.index or 1]
    self.plan, self.escape_progress = nil, nil
    self.escape_retry_until = t+ESCAPE_RETRY_MS
    self.pinned = { x = me.x, y = me.y, area = me.area, at = t }
    print(string.format('evade: accepted movement made no progress at (%.1f,%.1f)%s; yielding until retry', me.x, me.y,
      point and string.format(' toward (%d,%d) (%s)', point.x, point.y, tostring(plan.why)) or ''))
    -- What breaks and stands in the way is broken, as on a route (lib.move).
    local blocker = point and move.breakable_ahead and move.breakable_ahead(me, point)
    local acted = false
    if blocker then
      print('evade: breaking ' .. tostring(blocker.name or blocker.id) .. ', which stands in the way')
      intent.purpose, intent.step = plan and plan.purpose, 'break'
      acted = act.interact(blocker) ~= false
      if acted then self.last_action, self.escape_retry_until = t, t+STALL_BREAK_MS end
    end
    -- What stands there, once for each place: the log is where a blocker gets its name.
    local place = math.floor(me.x/4)..','..math.floor(me.y/4)
    if self.stall_place ~= place then
      self.stall_place = place
      for _, object in ipairs(game.units('object')) do
        if object.x and world.distance(me, object) <= 6 then
          print(string.format('evade:   beside %s (class %s, operate %s, mode %s) at (%d,%d), %.1f away', tostring(object.name),
            tostring(object.class_id), tostring(object.operate), tostring(object.mode), object.x, object.y,
            world.distance(me, object)))
        end
      end
    end
    return true, acted
  end
  return false, false
end

-- Hostiles within `radius`.
function combat:hostiles(me, radius)
  local list = {}
  for _, unit in ipairs(self:monsters()) do
    if world.hostile(unit) and unit.x and world.distance(me, unit) <= radius and self:in_sight(unit) then list[#list + 1] = unit end
  end
  return list
end

-- Threats for map.safe_spot's map of what she would lose a second on each
-- subtile (the maintainer, 2026-11-15: "baking each monster's melee threat
-- (damage contribution within its melee range) and ranged threat (damage
-- contribution based on missile location + the line of its trajectory) into
-- some kind of heat map"). `rate` is the share of her life a monster's blows
-- take a second, whole to `full` and gone at `reach` (how far it gets while
-- she makes one cast: lib/neural_combat). What only shoots has no rate
-- ("exclusively ranged monsters would not contribute"): its missiles are on
-- the map as lanes, each with the share of her life it takes, and ground
-- fire as a rate under it. `weight` is the head count of the older mode.
-- THREAT_REACH is the widest search (60) and the longest reach on top of it.
local THREAT_REACH = 72
function combat:threats(me)
  local threats = {}
  local life = math.max(1, me.life or 1)
  for _, unit in ipairs(self:hostiles(me, THREAT_REACH)) do
    local weight = (unit.unique or unit.superunique or unit.boss) and 3 or unit.champion and 2 or 1
    if unit.ranged then weight = weight * 0.5 end
    local full, reach = self.neural.blows(unit)
    threats[#threats + 1] = { x = unit.x, y = unit.y, weight = weight,
      rate = value.shooter(unit) and 0 or value.harm(unit, me) / life, full = full, reach = reach }
  end
  return threats
end

-- Estimate flight from consecutive snapshots. Verified ground fire is dangerous
-- on first sight, including environmental fire without a monster owner.
function combat:observe_missiles(me)
  local t = now()
  local frame = charon.frame and charon.frame() or t
  if self.missile_frame == frame and self.missile_area == me.area then return end
  local previous = self.missile_area == me.area and self.missile_samples or {}
  local samples, lanes, owners, hits, hazards = {}, {}, {}, {}, {}
  if not me.in_town then
    for _, unit in ipairs(game.units('missile')) do
      if unit.ground_fire and unit.x and unit.y and world.distance(me, unit) <= 24 then
        local owner = unit.owner_type == 1 and game.unit('monster', unit.owner)
        -- Player spells and known hirelings/pets cannot damage us. Unknown or
        -- environmental owners remain dangerous until the patch disappears.
        if unit.owner_type ~= 0 and (not owner or (owner.owner == -1 and not owner.npc and not owner.mercenary)) then
          hazards[#hazards+1] = {x=unit.x,y=unit.y,size=unit.ground_size,
            rate=FIRE_SHARE*(me.max_life or me.life or 1)/math.max(1,me.life or 1)}
        end
      end
      if unit.owner_type == 1 and unit.x and unit.y and world.distance(me, unit) <= 24 then
        local old = previous and previous[unit.id]
        if old and (old.owner ~= unit.owner or old.class_id ~= unit.class_id
          or t-(old.seen or old.at)>200) then old = nil end
        if owners[unit.owner] == nil then
          local owner = game.unit('monster', unit.owner)
          owners[unit.owner] = owner and world.hostile(owner) and owner or false
        end
        if owners[unit.owner] or (old and old.hostile) then
          local sample = { x=unit.x, y=unit.y, at=t, seen=t,
            owner=unit.owner, class_id=unit.class_id, hostile=true }
          samples[unit.id] = sample
          local dt = old and t-old.at or 0
          if dt > 0 and dt <= 200 then
            local dx, dy = unit.x-old.x, unit.y-old.y
            local moved = dx*dx+dy*dy
            if moved <= 0.0025 then
              -- Repeated positions do not erase measured flight or shorten its time baseline.
              sample.x, sample.y, sample.at = old.x, old.y, old.at
              sample.vx, sample.vy = old.vx, old.vy
            elseif moved < (dt*0.2)^2 then
              sample.vx, sample.vy = dx/dt, dy/dt
            end
          end
          if sample.vx and #lanes < 64 and map.line_of_sight(me.x, me.y, unit.x, unit.y) then
            local owner = owners[unit.owner]
            local hit
            if owner then
              local by_class = hits[unit.owner] or {}
              hits[unit.owner] = by_class
              local id = unit.class_id or false
              hit = by_class[id] or value.incoming(owner, id)
              by_class[id] = hit
            end
            lanes[#lanes+1] = {x=unit.x, y=unit.y, hit=hit, source=unit.owner, kind=unit.class_id,
              share=math.min(1,(hit or me.life or 1)/math.max(1,me.life or 1)),
              to_x=unit.x+sample.vx*MISSILE_LEAD, to_y=unit.y+sample.vy*MISSILE_LEAD}
          end
        end
      end
    end
  end
  if #hazards > 128 then
    table.sort(hazards, function(a,b) return world.distance(me,a)<world.distance(me,b) end)
    for i = #hazards, 129, -1 do hazards[i] = nil end
  end
  self.ground_hazards = hazards
  self.missile_samples, self.missile_lanes, self.missile_frame, self.missile_area = samples, lanes, frame, me.area
end

-- Shared native footprint checks for staying, repositioning and short loot walks.
function combat:ground_clear(from, to)
  to = to or from
  return #(self.ground_hazards or {}) == 0
    or map.hazard_clear(math.floor(from.x)+0.5, math.floor(from.y)+0.5,
      math.floor(to.x)+0.5, math.floor(to.y)+0.5, self.ground_hazards)
end

-- Closest point on a straight loot approach; no path search or movement request.
local function loot_segment(me, item, point)
  local dx, dy = item.x-me.x, item.y-me.y
  local length = dx*dx+dy*dy
  local t = length > 0 and math.max(0, math.min(1,
    ((point.x-me.x)*dx+(point.y-me.y)*dy)/length)) or 0
  local x, y = me.x+t*dx, me.y+t*dy
  return x, y, (point.x-x)^2+(point.y-y)^2
end

-- Permission for a short opportunistic walk, not for looting through a fight.
-- Sample fresh visibility along the whole short walk: walls can conceal an
-- offset doorway from both endpoints and the closest point beside a threat.
function combat:loot_safe(me, item)
  if not me or not me.alive or not item or not me.x or not me.y or not item.x or not item.y
    or me.life < me.max_life*0.45 or world.distance(me, item) > LOOT_WALK
    or (self.plan and (self.plan.pressure or self.plan.missile)
      and (not self.plan.since or now()-self.plan.since <= EVADE_TIMEOUT)) then return false end
  local ok, clear = pcall(map.line_clear, me.x, me.y, item.x, item.y)
  if not ok or not clear then return false end
  ok, clear = pcall(map.line_of_sight, me.x, me.y, item.x, item.y)
  if not ok or not clear then return false end
  for _, object in ipairs(game.units('object')) do
    if object.door and object.mode == 0 then
      if not object.x or not object.y then return false end
      local _, _, distance2 = loot_segment(me, item, object)
      if distance2 <= LOOT_DOOR^2 then return false end
    end
  end
  local corridor = {}
  local steps = math.max(1, math.ceil(world.distance(me, item)))
  for i = 0, steps do
    corridor[#corridor+1] = {x=me.x+(item.x-me.x)*i/steps, y=me.y+(item.y-me.y)*i/steps}
  end
  ok = pcall(self.observe_missiles, self, me)
  if not ok or #(self.missile_lanes or {}) > 0 then return false end
  if not self:ground_clear(me, item) then return false end
  for _, sample in pairs(self.missile_samples or {}) do
    local _, _, distance2 = loot_segment(me, item, sample)
    if distance2 <= LOOT_SIGHT^2 then
      for _, point in ipairs(corridor) do
        if world.distance(point, sample) <= LOOT_SIGHT then
          ok, clear = pcall(map.line_of_sight, point.x, point.y, sample.x, sample.y)
          if not ok or clear then return false end
        end
      end
    end
  end
  for _, unit in ipairs(self:monsters()) do
    -- Untargetable/immune and ignored enemies can still make this walk unsafe.
    if unit.type == 'monster' and unit.alive and not unit.npc and unit.owner == -1 and not unit.mercenary then
      if not unit.x or not unit.y then return false end
      local _, _, distance2 = loot_segment(me, item, unit)
      local radius = unit.ranged and LOOT_SIGHT or LOOT_MELEE
      if distance2 <= radius^2 then
        for _, point in ipairs(corridor) do
          if world.distance(point, unit) <= radius then
            ok, clear = pcall(map.line_of_sight, point.x, point.y, unit.x, unit.y)
            if not ok or clear then return false end
          end
        end
      end
    end
  end
  return true
end

-- A short sidestep out of incoming fire, also usable during travel. Native
-- scoring keeps the entire route off walls and monster footprints.
-- passage_heading(me) supplies optional onward intent lazily, without a retained-target leash.
-- retain_engagement lets an active fight keep its approach target beyond firing range.
function combat:dodge(me, target, passage_heading, retain_engagement)
  self:observe_missiles(me)
  local lanes = self.missile_lanes
  if me.in_town or not me.alive then self.dodge_cast = nil; return false end
  reconcile_escape_arrival(self, me)
  local burning = not self:ground_clear(me)
  if now() < (self.escape_retry_until or 0) then return burning end
  local ready = act.ready()
  if self.build.recovery_clock then observe_recovery(self, me, ready) end
  if not ready or now()-self.last_action < ACTION_MS then
    return burning or self.dodge_cast or self.plan and self.plan.missile or false
  end
  self.dodge_cast = nil -- travel may resume only after the defensive cast is ready again
  local handled, acted = stalled_escape(self, me)
  if handled then return acted or burning end
  -- Leave damaging floor effects before starting another spell animation. Replan
  -- against fresh patches, without a target leash pulling us back into the fire.
  if burning then
    if now()-(self.fire_checked or 0) < DODGE_CHECK_MS then return true end
    self.fire_checked = now()
    local options = {threats=self:threats(me),missiles=lanes,hazards=self.ground_hazards,
      radius=24,occupied=2.5,clearance=1,lead=0.5,risk=true}
    local spot = map.safe_spot(options)
    if not spot.found or #spot.path == 0 or (spot.hazard_there or 0) > 0 then
      options.occupied, options.lead = 1, 0
      spot = map.safe_spot(options)
    end
    if spot.found and #spot.path > 0 and spot.hazard_there == 0 then
      if not self.plan or not self.plan.ground then
        print(string.format('combat: leaving ground fire (risk %.2f -> %.2f)', spot.hazard_here, spot.hazard_there))
      end
      self.plan = {x=spot.x,y=spot.y,path=spot.path,since=now(),from=spot.danger_here,
        start={x=me.x,y=me.y},lead=options.lead,occupied=options.occupied,
        why='ground fire',purpose='dodge:ground fire',missile=true,ground=true}
      self:follow_plan(me)
    end
    return true -- readiness, refusal and trapped routes never authorize more casting in fire
  end
  if self.plan and self.plan.ground then self.plan = nil end
  return self.neural:dodge(self, me, target, passage_heading, retain_engagement)
end

-- Preview the route prefix follow_plan can send from this position. Both
-- indices refer to the supplied path. On a missing point only first is set.
function combat.tactical_leg(me, path, index)
  local first = index or 1
  local point = path and path[first]
  if not point then return nil, nil, first end
  -- Native waypoints name cells; game.me has fractional positions (often +0.5).
  local cell_x, cell_y = math.floor(me.x), math.floor(me.y)
  local count = #path
  while first < count and point.x == cell_x and point.y == cell_y do
    first = first + 1
    point = path[first]
    if not point then return nil, nil, first end
  end
  -- Follow the tactical route's corners: static line_clear alone cannot prove
  -- that a shortcut avoids the monsters the planner routed around.
  local before = path[first-1]
  local dx = point.x - (before and before.x or cell_x)
  local dy = point.y - (before and before.y or cell_y)
  local endpoint = first
  for i = first + 1, count do
    local p = path[i]
    if p.x-point.x ~= dx or p.y-point.y ~= dy or world.distance(me,p)>4 then break end
    point, endpoint = p, i
  end
  return point, endpoint, first
end

local function leg_remaining(me, point)
  return (me.x-point.x-0.5)^2 + (me.y-point.y-0.5)^2
end

local function exact_leg_remaining(self, me, point, walk, leg, motion)
  if not leg or not self.escape_progress or self.escape_progress.exact_leg ~= leg
    or self.last_action ~= leg.at or walk ~= leg.walk
    or point.x ~= leg.x or point.y ~= leg.y
    or me.id ~= leg.player_id or me.area ~= leg.area or me.mode ~= leg.mode
    or not charon.game_id or charon.game_id() ~= leg.game_id then return end
  local frame = charon.frame and charon.frame()
  local native_frame = movement_native_frame(frame)
  if not frame or not leg.script_frame or frame <= leg.script_frame
    or not arrival_integer(native_frame) or native_frame <= leg.frame then return end
  local remaining = leg_remaining(me, point)
  if remaining >= leg.remaining then return end
  if motion == nil and game.motion then motion = game.motion() end
  if not exact_coordinate_motion(motion, point) or motion.frame ~= native_frame
    or motion.game_id ~= leg.game_id or motion.player_id ~= leg.player_id or motion.area ~= leg.area
    or motion.map_revision ~= leg.map_revision or motion.mode ~= leg.mode then return end
  return remaining
end

local function escape_finished(plan, me, t)
  return plan.x == math.floor(me.x) and plan.y == math.floor(me.y) or t-plan.since > EVADE_TIMEOUT
end

-- Held where she stands: a step away was accepted and not walked, and she has
-- not moved since. Proof that walking off is not on offer (see act1 worth_filter).
local PINNED_MS = 5000 -- after this the way out is tried afresh before she counts as held again
function combat:is_pinned(me)
  local p = self.pinned
  if not p then return false end
  if me.area ~= p.area or world.distance(me, p) >= ESCAPE_PROGRESS or now() - p.at > PINNED_MS or now() < p.at then
    self.pinned = nil
    return false
  end
  return true
end

-- Admission check for requests that can displace an already accepted leg.
function combat:holds_checked_leg(me, motion)
  local plan, progress = self.plan, self.escape_progress
  if not plan or not plan.issued or not plan.exact_leg or plan.ground or not progress
    or not me.alive or me.in_town then return false end
  local t = now()
  if t < (self.escape_retry_until or 0) or escape_finished(plan, me, t) then return false end
  local status = escape_progress_state(me, progress, t)
  if status == 'stalled' or status == 'inactive' then return false end
  local point = combat.tactical_leg(me, plan.path, plan.index)
  return point ~= nil and exact_leg_remaining(self, me, point, stamina.walk(me, true), plan.exact_leg, motion) ~= nil
    and self:ground_clear(me, point)
end

local function matching_move_receipt(accepted, receipt, game_id, me, point, walk)
  return accepted == true and type(receipt) == 'table' and receipt.status == 'active_exact'
    and receipt.same_context == true and receipt.matched_before == false
    and game_id and game_id ~= 0 and receipt.game_id == game_id
    and me.id ~= nil and receipt.player_id == me.id and me.area ~= nil and receipt.area == me.area
    and receipt.x == point.x and receipt.y == point.y and receipt.walk == walk
end

local function record_ordinary_retreat(self, me, point, walk, accepted, receipt, game_id, approach_dodge)
  local cell = {x=math.floor(point.x),y=math.floor(point.y)}
  if not matching_move_receipt(accepted, receipt, game_id, me, cell, walk) then return end
  local motion = receipt.motion
  local frame = charon.frame()
  local native_frame = movement_native_frame(frame)
  if not frame or not arrival_integer(native_frame) or receipt.frame ~= native_frame or type(receipt.map_revision) ~= 'number'
    or not exact_coordinate_motion(motion, cell) or motion.frame ~= native_frame or motion.player_id ~= me.id
    or type(motion.path_flags) ~= 'number' or type(motion.path_count) ~= 'number'
    or type(motion.path_index) ~= 'number' or type(motion.waypoint_x) ~= 'number'
    or type(motion.waypoint_y) ~= 'number' then return end
  local waypoint = {x=motion.waypoint_x,y=motion.waypoint_y}
  self.ordinary_retreat = {receipt=receipt, waypoint=waypoint, issue_frame=frame,frame=frame,native_frame=native_frame,
    at=self.last_action, remaining=leg_remaining(me, waypoint), approach_dodge=approach_dodge,
    transit=self.transit_escape}
end

-- The client can finish a retreat after combat drops its engagement. This
-- receipt arbitrates elective exploration and hunting and has no effect on resends.
function combat:holds_ordinary_retreat(me)
  local leg = self.ordinary_retreat
  if not leg then return false end
  local receipt = leg.receipt
  local frame = charon.frame and charon.frame()
  local native_frame = movement_native_frame(frame)
  if frame == leg.issue_frame and frame == leg.frame and native_frame == receipt.frame then
    return false -- the issue tick has no movement observation
  end
  local same_sample = frame == leg.frame and native_frame == leg.native_frame and frame ~= leg.issue_frame
  local next_sample = frame and frame == leg.frame+1 and native_frame == leg.native_frame+1
  local prior = receipt.motion
  local motion = game.motion and game.motion()
  if not arrival_integer(native_frame) or not (same_sample or next_sample) or not me.alive or me.in_town
    or me.id ~= receipt.player_id or me.area ~= receipt.area or me.mode ~= prior.mode
    or not charon.game_id or charon.game_id() ~= receipt.game_id
    or self.last_action ~= leg.at or now() < (self.escape_retry_until or 0)
    or (math.floor(me.x) == receipt.x and math.floor(me.y) == receipt.y)
    or not exact_coordinate_motion(motion, receipt) or motion.frame ~= native_frame
    or motion.player_id ~= receipt.player_id or motion.game_id ~= receipt.game_id
    or motion.area ~= receipt.area or motion.mode ~= prior.mode or motion.map_revision ~= receipt.map_revision
    -- 0x08 records crossed cells. The same active path can toggle it in flight.
    or type(motion.path_flags) ~= 'number'
    or bit.band(bit.bxor(motion.path_flags, prior.path_flags), bit.bnot(0x08)) ~= 0
    or motion.path_count ~= prior.path_count
    or motion.path_index ~= prior.path_index or motion.waypoint_x ~= leg.waypoint.x
    or motion.waypoint_y ~= leg.waypoint.y then
    self.ordinary_retreat = nil
    return false
  end
  local remaining = leg_remaining(me, leg.waypoint)
  if same_sample then
    if remaining == leg.remaining and me.x == leg.sample_x and me.y == leg.sample_y then return true end
    self.ordinary_retreat = nil
    return false
  end
  if remaining >= leg.remaining then
    self.ordinary_retreat = nil
    return false
  end
  leg.frame, leg.native_frame, leg.remaining = frame, native_frame, remaining
  leg.sample_x, leg.sample_y = me.x, me.y
  return true
end

function combat:holds_clear_retreat(me)
  local prior = self.ordinary_retreat
  if not prior then return false end
  local lanes = self.missile_lanes or {}
  local w = prior.waypoint
  if self:holds_ordinary_retreat(me) and self:ground_clear(me, w)
    and (#lanes == 0 or map.missile_exposure(lanes, w.x + 0.5, w.y + 0.5) == 0) then return true end
  self.ordinary_retreat = nil
  return false
end

-- Fresh hazards still get the usual dodge decision before a retained move
-- can delay an elective approach. A duel retreat may have just broken sight.
function combat:dodge_with_retreat_owner(me, target, passage)
  local prior = self.ordinary_retreat
  self.observe_approach_dodge = true
  local dodged = self:dodge(me, target, passage, true)
  self.observe_approach_dodge = nil
  if not prior or self.ordinary_retreat ~= prior then return dodged end
  return self:holds_clear_retreat(me) or dodged
end

-- Returns tick ownership and whether a leg was issued (with proof when required).
function combat:follow_plan(me, require_exact, ordinary_retreat, approach_dodge)
  reconcile_escape_arrival(self, me)
  local observed
  if require_exact and self.plan and not self.plan.ground then
    observed = act.move_observed
    if not observed then return false, false end
  end
  local handled, acted = stalled_escape(self, me)
  if handled then return acted, false end
  local plan = self.plan
  if not plan then return false, false end
  if escape_finished(plan, me, now()) then
    self.plan = nil
    -- Report whether the completed tactical route reduced danger.
    local spot = map.safe_spot({ threats = self:threats(me), radius = 2, risk = true,
      lead = plan.lead, occupied = plan.occupied, missiles = plan.missile and self.missile_lanes or nil,
      hazards = self.ground_hazards })
    local danger_now = spot and spot.danger_here or plan.from
    local worked = danger_now <= plan.from - SAFER_GAIN
    print(string.format('evade (%s): danger %.2f -> %.2f, moved %.1f (%s)', plan.why, plan.from, danger_now,
      plan.start and world.distance(me, plan.start) or 0, worked and 'safer' or 'reassessing'))
    return false, false
  end
  local point, waypoint_index, first = combat.tactical_leg(me, plan.path, plan.index)
  if not observed then plan.index = first end
  if not point then self.plan = nil; return false, false end
  local t, leg = now(), plan.exact_leg
  if leg and (not observed or point.x ~= leg.x or point.y ~= leg.y
    or (t > leg.at and me.mode ~= leg.mode)) then
    plan.exact_leg, leg = nil, nil
  end
  local due = t - self.last_action >= (plan.issued and 160 or ACTION_MS)
  if due and act.ready() then
    if self:ground_clear(me) and not self:ground_clear(me, point) then
      self.plan = nil -- a new patch invalidated this previously safe route
      return false, false
    end
    local walk = stamina.walk(me)
    local remaining = plan.issued and exact_leg_remaining(self, me, point, walk, leg)
    if remaining then
      leg.remaining = remaining
      plan.index = waypoint_index
      return true, false
    end
    plan.exact_leg = nil
    local accepted, receipt, game_id
    local issue_frame = charon.frame and charon.frame()
    local issue_game = charon.game_id and charon.game_id()
    local requested_x, requested_y = point.x, point.y
    local observe_retreat = (approach_dodge or (self.transit_escape and ordinary_retreat)
      or ((self.build.retreat_owner or self.boss_retreat)
      and ordinary_retreat and not plan.missile))
      and not plan.ground and charon.frame and charon.game_id and game.motion and act.move_observed
    self.ordinary_retreat = nil -- a new request supersedes the last proof
    -- The record's label (lib/intent): the same leg again is a resend.
    intent.purpose, intent.step = plan.purpose, plan.issued and plan.sent_x == point.x and plan.sent_y == point.y and 'resend' or nil
    plan.sent_x, plan.sent_y = point.x, point.y
    if observed or observe_retreat then
      game_id = issue_game
      accepted, receipt = (observed or observe_retreat)(requested_x, requested_y, walk)
    else
      accepted = act.move(requested_x, requested_y, walk)
    end
    if accepted == false then
      self.plan, self.escape_progress = nil, nil
      self.escape_retry_until = now() + ESCAPE_RETRY_MS
      print(string.format('evade: movement refused at (%.2f,%.2f) to (%d,%d), path %d/%d, mode %s (%s)',
        me.x, me.y, point.x, point.y, waypoint_index, #plan.path, tostring(me.mode), plan.why))
      return false, false
    end
    self.escape_progress = self.escape_progress or {x=me.x,y=me.y,at=now()}
    self.escape_progress.exact_leg = nil
    self.escape_progress.arrival = nil -- each request supersedes its predecessor
    self.escape_progress.requested = now()
    self.last_action = now()
    if self.build.recovery_clock then
      local p = self.escape_progress
      p.hit_frame, p.issue_game = nil, nil
      if accepted == true and arrival_integer(issue_game) and issue_game > 0
        and arrival_integer(me.id) and arrival_integer(me.area) and charon.game_id() == issue_game then
        p.issue_game, p.issue_player, p.issue_area = issue_game, me.id, me.area
      end
    end
    local cell_x, cell_y = arrival_coord(requested_x), arrival_coord(requested_y)
    if accepted == true and cell_x and cell_y
      and (me.x ~= cell_x+0.5 or me.y ~= cell_y+0.5)
      and me.alive and not me.in_town and arrival_mode(me.mode)
      and arrival_integer(me.id) and arrival_integer(me.area) and type(me.name) == 'string'
      and arrival_integer(issue_frame) and arrival_integer(issue_game) and issue_game ~= 0 and charon.frame() == issue_frame
      and charon.game_id() == issue_game then
      local final_plan = self.build.settle_retreat_cell and plan.x == cell_x and plan.y == cell_y
        and (arrival_coord(me.x) ~= cell_x or arrival_coord(me.y) ~= cell_y) and plan or nil
      self.escape_progress.arrival = {x=cell_x,y=cell_y,player_id=me.id,name=me.name,area=me.area,final_plan=final_plan,
        game_id=issue_game,script_frame=issue_frame,at=self.last_action,
        native_frame=type(receipt)=='table' and arrival_integer(receipt.frame) and receipt.frame or nil}
    end
    if observed and not matching_move_receipt(accepted, receipt, game_id, me, point, walk) then
      self.plan = nil -- The admitted request consumed the tick, but the route needs a fresh decision.
      return true, false
    end
    if observe_retreat then record_ordinary_retreat(self, me, point, walk, accepted, receipt, game_id, approach_dodge) end
    if observed and exact_coordinate_motion(receipt.motion, point) and type(receipt.frame) == 'number'
      and issue_frame and charon.frame() == issue_frame
      and arrival_integer(receipt.frame) and receipt.frame == movement_native_frame(issue_frame)
      and type(receipt.map_revision) == 'number' and receipt.motion.frame == receipt.frame
      and receipt.motion.player_id == receipt.player_id then
      plan.exact_leg = {x=receipt.x,y=receipt.y,walk=walk,mode=receipt.motion.mode,at=self.last_action,
        game_id=game_id,frame=receipt.frame,script_frame=issue_frame,native_frame=receipt.frame,
        player_id=receipt.player_id,area=receipt.area,
        map_revision=receipt.map_revision,remaining=leg_remaining(me,point)}
      self.escape_progress.exact_leg = plan.exact_leg
    end
    plan.index, plan.issued = waypoint_index, true
    return true, true
  end
  if observed then plan.index = first end
  return true, false
end

-- One step of fighting within `radius`, preferring a valid quest focus when supplied.
-- Returns 'fighting', 'resting' (waiting for mana) or 'clear'.
function combat:fight(me, radius, accept, focus_id)
  local target = self.target_id and game.unit('monster', self.target_id)
  if target and not target.alive then
    self.kills = self.kills + 1
    target = nil
  end
  local focus = focus_id and game.unit('monster', focus_id)
  if focus then
    if self.sight then self.sight[focus.id] = nil end -- quest focus needs current line of sight
    if not self:usable(focus) or world.distance(me, focus) > radius or (accept and not accept(focus)) then
      focus = nil
    end
  end
  -- The source of endlessly renewed Fallen comes first, hurt or not (the
  -- maintainer's rule: it saves the work of killing them twice). Kept for
  -- when she had nine tenths of her life, it was off for most of every Den:
  -- she drinks at seven tenths.
  local shaman_priority = not focus_id
  if shaman_priority then
    for _, unit in ipairs(self:monsters()) do
      if value.is_resurrector(unit) and self.sight then self.sight[unit.id] = nil end
    end
  end
  local candidate = focus or self:threat(me, radius, accept)
  if shaman_priority and (value.is_resurrectable(candidate) or value.is_resurrector(candidate)) then
    local shaman = self:threat(me, radius, function(unit)
      if not value.is_resurrector(unit) or (accept and not accept(unit)) then return false end
      local ok, seen = pcall(map.line_of_sight, me.x, me.y, unit.x, unit.y)
      return ok and seen -- bypassing a blocker requires confirmed sight, not a failed query
    end)
    candidate, shaman_priority = shaman or candidate, shaman ~= nil
  else
    shaman_priority = false
  end
  -- A shaman she cannot strike from where she stands is reached through what
  -- stands in her way (the maintainer: "I don't ignore the monsters in my way
  -- when I'm trying to kill a high priority monster like a shaman ... I'll
  -- essentially clear a path toward the monster and kill"): whatever is upon
  -- her, or on the line to it and nearer than it, the nearest first, Fallen
  -- included. With every Fallen passed over she walked at a shaman eleven
  -- subtiles off, across ground the game refused her, while six of them took
  -- her from 71% of her life to a chicken; she struck at none of them.
  local clearing = false
  if shaman_priority and value.is_resurrector(candidate) then
    local away = world.distance(me, candidate)
    if away > (self.attack_reach or self.build.range) then
      local ax, ay = (candidate.x - me.x) / away, (candidate.y - me.y) / away
      local in_way = world.nearest(self:hostiles(me, math.min(away, radius)), me, function(u)
        if u.id == candidate.id or not self:usable(u) or (accept and not accept(u)) then return false end
        local along = (u.x - me.x) * ax + (u.y - me.y) * ay
        local aside = math.abs((u.x - me.x) * ay - (u.y - me.y) * ax)
        return world.distance(me, u) <= WAY.upon or (along > 0 and along < away and aside <= WAY.aside)
      end)
      -- (What is in her face and no Fallen still comes before either.)
      local guard = world.nearest(self:hostiles(me, math.min(3.5, radius)), me, function(u)
        return self:usable(u) and (not accept or accept(u)) and not value.is_resurrectable(u) and u.id ~= candidate.id
      end)
      if guard or in_way then candidate, clearing, shaman_priority = guard or in_way, true, false end
    end
  end
  local target_distance = target and world.distance(me, target)
  -- Clear blockers on approach; a boss already in close range keeps damage focus.
  -- Retain an acquired blocker through the wider release radius.
  if focus and target and target_distance <= 4.5 and target_distance <= radius
    and self:usable(target) and (not accept or accept(target)) then
    candidate = target
  elseif clearing then -- chosen above
  elseif (focus and world.distance(me, focus) > 4.5) or (not focus and target and target_distance > 4.5)
    or (shaman_priority and value.is_resurrector(candidate)) then
    local bypass_fallen = shaman_priority and value.is_resurrector(candidate)
    local blocking = world.nearest(self:hostiles(me, math.min(3.5, radius)), me,
      function(u) return self:usable(u) and (not accept or accept(u))
        and (not bypass_fallen or not value.is_resurrectable(u)) end)
    candidate = blocking or candidate
  end
  local replace = not target or not self:usable(target) or world.distance(me, target) > radius
    or (accept and not accept(target))
  if not replace and candidate and candidate.id ~= target.id and now() - (self.retargeted or 0) >= RETARGET_MS then
    local d, next_d = world.distance(me,target), world.distance(me,candidate)
    replace = focus ~= nil or (shaman_priority and value.is_resurrector(candidate) and value.is_resurrectable(target))
      or (clearing and value.is_resurrector(target))
      or (next_d < 3.5 and d > 4.5) or ((target.life_percent or 100)>25
      and priority(self,me,candidate)>priority(self,me,target)*1.5)
  end
  if replace then
    target = candidate
    if not target then
      self:disengage()
      return 'clear'
    end
    self.target_id = target.id
    self.retargeted = now()
    if not (self.plan and (self.plan.missile or self.plan.pressure)) then self.plan = nil end
    self.target_life, self.target_progress = target.life_percent, now()
    self.misses = 0
  end
  self.engagement_radius = radius
  -- Actual damage resets the neural policy's failed-cast and no-progress history.
  if (target.life_percent or 100) < (self.target_life or 100) - 0.5 then
    self.target_life, self.target_progress = target.life_percent, now()
    self.misses = 0
  end

  -- Never cancel an animation with a movement or another attack request.
  if self.neural.deferred_detours then self.fight_frame=charon.frame() end
  if not act.ready() or now() - self.last_action < ACTION_MS then return 'fighting' end
  return self.neural:fight(self, me, target)
end

return combat
