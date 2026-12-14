-- Legal actions share one authored candidate scorer (lib/combat_weights.lua).
--   local c = require('lib.combat').new(build)
-- Lua enumerates requests and describes each by its expected outcome: how much
-- of the best achievable damage rate it keeps, and how much of our remaining
-- life the monsters in reach would take meanwhile. Native safe_spot computes
-- the tactical routes; the network ranks the candidates.
local supplies = require 'lib.supplies'
local stamina = require 'lib.stamina'
local value = require 'lib.value'
local bolts = require 'lib.bolts'
local world = require 'lib.world'
local scorer = require 'lib.scorer'
local weights = require 'lib.combat_weights'
local forecast = require 'lib.combat_forecast'
local residual = require 'lib.residual'
local stance_lib = require 'lib.stance'
-- The record's label for a tactical route, by the action that chose it (lib/intent;
-- never read to decide). A step chosen by the travel-time missile check is a dodge.
local PURPOSE = {escape='retreat:escape',kite='retreat:kite',trade='position:trade',
  approach='approach:approach',close='approach:close',aim='approach:aim'}
local neural = {}
neural.__index = neural
local SEARCH_MS = 120 -- reuse local geometry for three ticks unless position/area changes
local ESCAPE_WORK = 32768 -- broad escape search work allowed per planning tick
local NOVA_MS = 1200 -- allow the client chill state to arrive before repeating control
-- Speeds are subtiles a second, as measured (2026-11-14, the harness's
-- `motion:` and `pace:` lines): she walks at 9.4 and runs at 14.1, and a
-- monster covers 1.17 subtiles a second for each unit of its MonStats
-- Velocity or Run (Warriv and Kashya, 3: 3.5; a Devilkin Shaman, 5: 5.9; a
-- Devilkin, 6: 7.0; a Black Rogue running, 12: about 14). Until then she was
-- taken to move at 6 and a monster at its table figure, so that a Devilkin,
-- at half her running pace, "kept up with her": no step away from one was
-- thought worth making, and she stood casting among them in the Barracks
-- until they were all round her (the maintainer, watching: "I've seen her
-- let enemies get too close and they cut off her escape routes").
-- (The figures are kept in KITE, below: `walk`, `run`, `monster`, and
-- `pace`, hers at the moment.)
-- A unit attack is walked in by the game itself, so a swing is asked for
-- from a little beyond contact. Held to contact (3), she stood three to four
-- subtiles from a zombie with neither a swing nor a step on offer: too far
-- for the one, and the game refused the other because the zombie's bulk
-- stood on the ground asked for. Stepping back and coming in again, two
-- zombies took 100 seconds of one crossing of the Blood Moor.
local MELEE_CONTACT = 4
local MELEE_CLOSE = 2.25 -- where a melee approach aims: inside contact, so arriving is enough to swing
local HORIZON = 3 -- seconds of dealing damage that a move is judged over
local EXPOSURE_S = 4 -- seconds of taking damage that a position is judged over
local STRIKE_S = 1.2 -- one cast and the first steps away: what a strike adds to the exposure of leaving
local STRIKE_MS = 2500 -- after a strike the next cast in danger is judged over EXPOSURE_S again, this long
local STRIKE_CLEAR = 0.2 -- ...or until the exposure has dropped below this
-- Above this share of life a duel takes every cast it can get. A boss that
-- outruns us is not left by stepping away: with one strike in 2.5 s Andariel
-- lost three quarters of her life in thirty seconds beside her, where six
-- casts of Static Field in four take more. Below it the step is owed as
-- before, and the survival rules decide when to leave.
local DUEL_FLOOR = 0.6
local FAR_LETHAL = 0.2 -- an approach whose end would cost this much is traded for one that ends at casting range
local CAST_S, SWING_S = 0.55, 0.7 -- fallback spell duration and weapon duration, in seconds
local ORDINARY_CAST = {[36]=true,[38]=true,[42]=true,[44]=true,[48]=true} -- supported combat skills in game.cast_animation
local MELEE_FULL, MELEE_REACH = 2, 9 -- a melee monster threatens fully this close, not at all this far
local RANGED_SHARE = 0.5 -- a shooter in sight threatens wherever we stand (value.far_share has each kind's)
local NOVA_REACH, CLOSE = 7, 4.5 -- Frost Nova's reach; monsters this near are in our face
local PACK_REACH, PACK_SHARE = 3.5, 0.5 -- stray bolts find monsters this close to the target or its line
local FAN_COS = 0.8 -- a fanned volley also meets monsters within about 35 degrees of the aim
local MISSILE_LETHAL = 0.25 -- a missile taking this share of our remaining life is a full threat
local CLOSING = 4 -- subtiles per second a melee monster walks into a volley already in flight
local ESCAPE_EXPOSURE = 0.1 -- below this lethality there is nothing to escape from but missiles
local MISS_DISCOUNT = 0.25 -- each recent cast without damage lowers the hit estimate here (three at most)
local CLEAR_CASTS = 14 -- a fight that takes more casts than this is not decided where we stand
-- Staff work may take longer than that: it costs no mana, only the life the
-- arithmetic already charges for, and the other choice is to walk round what
-- she will not club. At eight players a Blood Moor zombie takes some twenty
-- blows; held to fourteen she kited it instead, and it is slow enough to
-- kite for ever.
local STAFF_BLOWS = 30
local CLEAR_SLACK = 1.25 -- fights run longer than their arithmetic: retargeting, misses, a potion
local POTION_BUDGET = 0.5 -- healing in hand counts toward what a fight may cost, up to this share of full life
local STATIC_SHARE = 0.25 -- of its current life Static Field takes from everything in reach
-- Rationing mana (see `ration` below).
--   swings  the staff takes what it kills in this many blows
--   pack    with more than this many others in the volley's way, the cast is worth its mana
--   harm    and only what would take less than this share of her life while she swings
--   plenty  with this many mana potions in hand there is nothing to ration
--   keep    nor with more than this share of her pool: it fills by itself (all
--           of it in two minutes), and what it would gain while full is lost.
--           Rationed whatever the pool held, it stood between 70% and full
--           through two whole Den clears while she walked up to a hundred
--           monsters to club them. The campaign's `save_mana` (something
--           ahead that will take a pool) rations up to `saved`: nearly a
--           full one, the top of it being what would otherwise be lost.
local RATION = { swings = 5, pack = 1, harm = 0.15, plenty = 4, keep = 0.6, saved = 0.9 }
-- A fanned volley is cast from where at least this share of it lands (the
-- maintainer: "unless we're sure charged bolt can hit multiple monsters"),
-- while there is a way closer that is safe to take. From the edge of her
-- range a quarter of it connects: four casts to a zombie of Corpsefire's
-- pack, a whole pool for one kill, and two minutes for the next pool.
--
-- The standard was half a volley, reckoned with the pack's share in it: at
-- nine subtiles from Corpsefire's five that came to four fifths, she cast
-- from there, and ten casts killed three zombies. The maintainer: on one
-- player the bolt "can 1-shot almost every normal monster due to multiple
-- bolts hitting the same monster... it's like a very random machinegun", so
-- "you can hold higher standards for the spell". It is now the share that
-- reaches the nearest monster in the fan, whatever stands behind it.
local SURE = 0.6
-- Kiting (the maintainer: "the secret is being able to attack and avoid
-- damage at the same time while gauging risk"; "we don't have to avoid all
-- damage, we can accept lower anticipated incoming dps in exchange for
-- higher outgoing dps, and that's where we save time"). With a way out, a
-- cast is charged what lands on her while she makes it and takes her first
-- steps (STRIKE_S), by when each monster can be upon her: one that walks at
-- half her pace or less is shed by stepping away and costs nothing more,
-- one that keeps up with her costs the whole window as before. Judged as if
-- she would stand for four seconds wherever she cast, every spot near a
-- pack of zombies was too dangerous to cast from, and she shot from the
-- edge of her range where a quarter of a volley lands.
--   slow, fast  a monster this slow is shed entirely, this fast not at all,
--               as shares of her own pace at the moment (running, or
--               walking for want of stamina). A cast and a step of five
--               subtiles take her 0.9 seconds: what covers less than the
--               step meanwhile, four tenths of her pace, falls behind
--               (a zombie, at a quarter); a Devilkin, at half, gains a
--               subtile on each cast and step; what runs as she does (a
--               Black Rogue) is not left by any step
--   contact     how near a melee monster lands its blows from. Taken as two
--               subtiles, a pack of zombies 3.4 off counted as a third of
--               a second away, and took a quarter of her life in two casts
--   strike      the seconds she is held where she stands: one cast. After
--               that what is slow is behind her. (0.7 until 2026-11-14, with
--               a moment for her feet: the maintainer, of where she casts
--               from: "get as close as we can considering the melee range
--               and travel speed of monsters")
--   least, step the step back: no shorter and no longer than this (five
--               until 2026-11-14: from what moves at half her pace the
--               step that keeps it off her for the next cast is nearer
--               eight)
--   ahead       ground that must be open beyond the step: never into a wall
--               or a corner (the maintainer: "I'll never let myself get
--               trapped in a corner or on a wall, I'll always strafe and
--               backtrack to stay safe")
--   turns       the ways tried, straight back first, then to either side
--   matter      the share of her life a spot must cost her before a step
--               back from it is worth offering. With any cost at all enough,
--               eight subtiles from one monster and too far to cast at it,
--               she stepped a subtile nearer and a subtile back, tick about,
--               across the line between two Crypt rooms: 417 times in one
--               stay, with neither a cast nor a kill
--   arc         with less than this many degrees around her free of what can
--               reach her, they are coming round her: staying is charged in
--               full and the step goes out through the middle of what is
--               open (the maintainer: "we back off to prevent being
--               surrounded, not in response to it; if we're surrounded,
--               it's too late", and: "it doesn't have to back off any time
--               there's more than one monster")
local KITE = { walk = 9.4, run = 14.1, monster = 1.17, pace = 14.1, slow = 0.4, fast = 0.85, contact = 3.5, strike = 0.55, matter = 0.03, least = 1.5, step = 8, ahead = 3, turns = { 0, 40, -40, 80, -80 }, arc = 200, window = 60,
  detour = { ms = 800, moved = 3, step = 4, leg = 12 }, near = 24 }
-- With somewhere to go, a subtile onward is worth twice what a subtile walked
-- costs the safe-spot search (its travel weight, 0.04): a dodge on the way
-- then steps on out of the lane. With onward only breaking ties she dodged
-- back and forth under archers in the Tower's cellars and got nowhere.
local ONWARD = 0.08
-- Missiles: `count` bolts leave together and fan out, so all connect within
-- `spread` subtiles and proportionally fewer beyond; `range` is the farthest we cast from.
local BOLTS = {
  { name = 'Charged Bolt', range = 10, spread = 2.5, walks = true, count = function(level) return math.min(24, level + 2) end },
  { name = 'Fire Bolt', range = 7 },
  { name = 'Ice Bolt', range = 7 },
}
-- How much of a fanned volley reaches one target `d` subtiles off, measured:
-- 313 Charged Bolts over five Den clears (2026-11-14), each cast's distance
-- against the life the client showed on its target before and after. From
-- three to five subtiles a cast took 5.3 to 6.1 off a target that had more
-- to lose, of a volley of about 14; from five to six 4.5; from six to eight
-- and a half 2.1; from farther 0.7. Reckoned as `spread`/d alone that was
-- 0.71, 0.56, 0.45, 0.36 and 0.26 of a volley: right in shape up close and
-- a fifth too high, and from six subtiles on two to five times too high
-- (the bolts wander and die out). Half her casts in those clears were made
-- from six subtiles or more.
-- Measured again over the day's full runs (2026-11-15, some 7,700 casts at
-- targets with more to lose than the volley): beside her target, on the
-- next subtile, 0.81 to 0.97 of a volley lands (35 casts); from 1.6 to 3.6
-- subtiles 0.41 to 0.52, from 4 about 0.43, from 5 0.38, from 6 0.33, from
-- 7 0.26 (0.28, 0.23 and 0.13 for volleys of five bolts or fewer). The
-- maintainer: "charged bolt's damage is essentially exponential.. the
-- closer she is the more bolts can hit". Until then everything within two
-- and a half subtiles was taken to land 0.78, so nothing drew her nearer
-- than that, and she stood off at four or five.
--   point  as far as "beside it" goes: the next subtile, straight or diagonal
--   flush  what lands from there
--   mid    and the most that lands from anywhere farther
--   near   of what the fan's width alone would put on the target, up close
--   from   the distance past which that falls,
--   fall   by this much a subtile,
--   least  to this
--   worth  a volley putting less than this share on the nearest monster in
--          its fan is not cast, unless what arrives would kill: past six and
--          a half subtiles it is a third of a Fire Bolt for more mana
local LANDING = { point = 1.6, flush = 0.85, mid = 0.47, near = 0.78, from = 5.5, fall = 0.22, least = 0.15, worth = 0.2 }
function neural.volley_landing(entry,d)
  if not entry.spread then return 1 end
  if d<=LANDING.point then return LANDING.flush end
  return math.min(LANDING.mid,math.min(1,entry.spread/math.max(d,0.1))
    *math.max(LANDING.least,LANDING.near-LANDING.fall*math.max(0,d-LANDING.from)))
end
-- Stepping up beside a target (the `close` candidate): after this many
-- steps that did not end beside it (it moved, or the game would not have
-- her there) it is left for a while.
local CLOSE_UP = { tries = 3, rest_ms = 4000, window_ms = 3000 }

-- A Charged Bolt volley is the same volley every time from the same spot at
-- the same target (lib/bolts): up close, what a cast will put on its target
-- is worked out, not estimated, and she stands where the most of it lands
-- (the maintainer, watching her at Corpsefire's pack: "she's just not getting
-- enough bolts to hit the target... if you can actually predict where the
-- bolts will go so they can all hit, that would be more precise").
--   reach   as far as the working-out is trusted: within it a cast predicted
--           to put nothing on its target took nothing off it; from six
--           subtiles on the bolts did not arrive whatever was predicted
--   trust   of what is predicted, what was measured: one bolt predicted took
--           1.1 bolts' worth, two 1.5, three or more 1.8 (the target moves,
--           and the client shows its life late)
--   near    no closer than this by choice,
--   step    a spot is looked for this many subtiles around her,
--   tries   and the best few are checked against the map
--   gain    it is worth the step when it lands this many more bolts than here,
--   walk_ms a step begun is finished before the volley is cast (begun and
--           cast from short of it, the first one tried landed nothing more),
--           given this long,
--   hold_ms and after a step she casts before she looks for another
local AIM = { reach = 4.5, trust = 0.75, near = 2, step = 3, tries = 6, gain = 1, walk_ms = 800, hold_ms = 900 }

-- What one cast of the best learned bolt does to what it hits, at most: every
-- bolt of the volley connecting. `known` is combat:known_skills().
function neural.cast_power(known)
  local best = 0
  for _, entry in ipairs(BOLTS) do
    local s = known and known[entry.name]
    if s and (s.level or 0) > 0 then
      best = math.max(best, (entry.count and entry.count(s.level) or 1) * value.cast_damage(s))
    end
  end
  return best
end

-- One cast of her best learned bolt at `target` from beside it: what lands
-- (a fanned volley's measured share from the next subtile, LANDING.flush),
-- and what the cast costs. For lib/combat's race against a pack.
function neural.beside(known, target)
  local best, mana = 0, 0
  for _, entry in ipairs(BOLTS) do
    local s = known and known[entry.name]
    if s and (s.level or 0) > 0 then
      local total = (entry.count and entry.count(s.level) or 1) * value.cast_damage(s, target) * (entry.spread and LANDING.flush or 1)
      if total > best then best, mana = total, s.mana or 0 end
    end
  end
  return best, mana
end

-- A common estimate for comparing targets, independent of which one has
-- the current route. The controller still plans the actual move and cast.
local BASE_CAST = 13 / 25 -- ordinary Sorceress cast with no faster cast rate
function neural.clear_seconds(known, me, unit)
  local damage = neural.beside(known, unit)
  if damage <= 0 then return end
  local life = value.life(unit) * (unit.life_percent or 100) / 100
  local approach = math.max(0, world.distance(me, unit) - LANDING.point) / KITE.run
  return BASE_CAST * math.max(1, life / damage) + approach
end

-- The same for one bolt at a level she may not have yet: what lib/gear asks
-- when it weighs an item that adds to it.
function neural.power_at(name, id, level)
  for _, entry in ipairs(BOLTS) do
    if entry.name == name then
      return (entry.count and entry.count(level) or 1) * value.cast_damage({ id = id, level = level })
    end
  end
  return 0
end

-- Every input this module fills in; lib.scorer checks it against the artifact.
local FEATURES = {'tempo','finish','progress','lethality_after','outlast','missile_after','move','time','mana',
  'mana_cost','thrift','nova','target_chill','kite_intent','continuity','target_priority','wait','engaged','relief'}
local function now() return charon.now() end
local function clip(n) return math.max(0, math.min(1,n)) end
local function ratio(n,d) return d > 0 and clip(n/d) or 0 end
local function elite(u) return u.unique or u.superunique or u.champion or u.boss end
local function elite_pack(u) return elite(u) or u.minion end
local function available(s,me)
  return s and s.level > 0 and s.usable and type(s.mana)=='number' and me.mana >= s.mana
end
local function can_chill(unit)
  local info=unit.class_id and value.monster(unit.class_id)
  return value.through(value.resist(unit,'cold'))>0 and (not info or info.cold_effect==nil or info.cold_effect<0)
    and not game.state('monster',unit.id,11)
end
-- The programmed network, with the residual a training run names in the
-- store (`train.residual`, lib/residual.lua) and nothing otherwise.
function neural.new(alternate, additional)
  local spec=store and store.get and store.get('train.residual') or nil
  local source=alternate or weights
  local played,_,label=residual.apply(source,spec)
  if played~=weights then print('neural: playing '..label) end
  local features=FEATURES
  if additional then
    features={unpack(FEATURES)}
    for _,name in ipairs(additional) do features[#features+1]=name end
  end
  local s=scorer.new(played,features)
  return setmetatable({scorer=s,model=s.model,version=label,nova_at=-NOVA_MS,stance=stance_lib.new(RATION)},neural)
end

-- Only the straight prefix that follow_plan can dispatch is evidence for the next action.
local function coordinate_frame(frame)
  if charon.client_frame then return charon.client_frame() end
  return frame
end

-- This pose comes from the loaded actor's ordinary walk/run path. Use its
-- held step for a contact scenario through one cast, with no inferred pace.
local function pursuit_step(me,id,class_id,frame)
  if not id or not game.monster_motion or not charon.game_id then return end
  local native=coordinate_frame(frame)
  local motion=game.monster_motion(id,1)
  if not motion or motion.frame~=native or motion.game_id~=charon.game_id() or motion.id~=id
    or motion.class_id~=class_id or motion.area~=me.area or not motion.active
    or (motion.mode~=2 and motion.mode~=15) or motion.velocity<=0
    or not map.line_of_sight(me.x,me.y,motion.x,motion.y) then return end
  -- Fixed-point step components before the path can snap, turn, or collide.
  local q=math.floor(motion.velocity*(motion.step_scale>0 and motion.step_scale or 1024)/64)
  local dx=math.floor(motion.direction_x4096*q/4096)/65536
  local dy=math.floor(motion.direction_y4096*q/4096)/65536
  if (me.x-motion.x)*dx+(me.y-motion.y)*dy>0 then
    motion.step_x,motion.step_y=dx,dy
    return motion
  end
end

local function boss_pursuit(c,me,frame)
  if c.boss_spacing_frame==frame and me.area==37 then return pursuit_step(me,c.boss_spacing_id,156,frame) end
end

local function spacing_escape(me,boss,cast,spot)
  if not boss or not ORDINARY_CAST[cast.skill.id] then return false end
  local distance=world.distance(me,boss)
  if distance<=KITE.contact or world.distance({x=spot.x+0.5,y=spot.y+0.5},boss)<=distance then return false end
  local x,y=me.x-boss.x,me.y-boss.y
  local dx,dy=boss.step_x,boss.step_y
  local passes=math.min(cast.seconds*25,(x*dx+y*dy)/(dx*dx+dy*dy))
  return (x-dx*passes)^2+(y-dy*passes)^2<=KITE.contact^2
end

local function near_boss_company(c,me,boss_id,units)
  for _,unit in ipairs(units or c:monsters()) do
    if unit.id~=boss_id and world.hostile(unit) and unit.x and world.distance(me,unit)<=16 then return true end
  end
end

-- Fire Bolt travels straight. In a duel the seven-subtile approach can
-- cost a whole cast and bring the sorceress into melee. Use the same
-- encounter envelope as the boss state. A clear ray does not prove a hit.
local function clear_fire(c,me,target,distance,prior)
  if me.area==37 and target.area==me.area and target.class_id==156 and c.boss_last~=target.id
    and distance<30 and world.hostile(target) and not near_boss_company(c,me,target.id) then
    -- A started cast proves neither a hit nor a kill, even at a displayed 0%.
    -- Reopen that long shot on a changed ray or observed life progress.
    local game_id=charon.game_id()
    if prior and prior.game==game_id and prior.player==me.id and prior.id==target.id
      and math.floor(me.x)==math.floor(prior.x) and math.floor(me.y)==math.floor(prior.y)
      and math.floor(target.x)==math.floor(prior.tx) and math.floor(target.y)==math.floor(prior.ty)
      and not (target.life_percent and prior.hp and target.life_percent<prior.hp) then return end
    return {game=game_id,player=me.id,id=target.id,x=me.x,y=me.y,tx=target.x,ty=target.y,
      hp=target.life_percent,distance=distance}
  end
end

local function clear_fire_current(c,shot,me,target,frame)
  if charon.game_id()~=shot.game or not act.ready() or c.boss_last==target.id then return false end
  local player,boss=game.me(),game.unit('monster',target.id)
  if not player or player.id~=me.id or not player.alive or player.area~=37 or player.x~=shot.x or player.y~=shot.y
    or not boss or boss.id~=target.id or boss.class_id~=156 or boss.area~=37 or not world.hostile(boss)
    or boss.x~=shot.tx or boss.y~=shot.ty then return false end
  return not near_boss_company(c,player,boss.id,game.units('monster'))
    and map.line_of_sight(player.x,player.y,boss.x,boss.y) and charon.frame()==frame and charon.game_id()==shot.game
end

-- Only a sent, reconciled Andariel return grants the state-102 window.
local function boss_reentry_contact(c,me,target,frame)
  local returned=c.boss_contact_return
  if not returned or not target or target.id~=returned.boss or c.boss_last==returned.boss or me.area~=37 or me.size_x~=2
    or returned.player~=me.id or returned.game~=charon.game_id()
    or frame<returned.frame or frame-returned.frame>=75 or not game.state('player',me.id,102) then return end
  local boss=game.unit('monster',returned.boss)
  if not boss or boss.id~=returned.boss or boss.class_id~=156 or boss.area~=me.area or boss.size_x~=3
    or not boss.x or not world.hostile(boss) or near_boss_company(c,me,boss.id)
    or not map.line_of_sight(me.x,me.y,boss.x,boss.y) then return end
  -- Native short-distance table for size 3 vs size 2 and Andariel's
  -- MeleeRng 0 with the ordinary monster hit extension of 3.
  local dx=math.abs(math.floor(me.x)-math.floor(boss.x))
  local dy=math.abs(math.floor(me.y)-math.floor(boss.y))
  local major,minor=math.max(dx,dy),math.min(dx,dy)
  if major<=4 or (major==5 and minor<=3) then return boss end
end

local function farther_from(me,spot,boss)
  return world.distance({x=spot.x+0.5,y=spot.y+0.5},boss)>world.distance(me,boss)
end

local function action_marker(id)
  local timing=game.cast_animation(id)
  local lock=timing and timing.client_passes
  if not lock or lock<1 or not timing.markers or not timing.speed256 or timing.speed256<=0 then return end
  local release
  for _,marker in ipairs(timing.markers) do
    if marker.kind==1 then
      if release then return end -- one ordinary action marker
      release=math.ceil(marker.frame*256/timing.speed256)
    end
  end
  if release and release>=1 and release<=lock then return release,lock end
end

-- Offer an early request only if Andariel will already be in the ordinary
-- firing envelope at the animation marker, on one held row or column.
local function early_fire(c,me,target,frame,range)
  if not target or target.id~=c.boss_spacing_id or target.class_id~=156 or target.area~=me.area
    or not world.hostile(target) or target.size_x~=3 or me.size_x~=2
    or me.mode~=1 or not game.motion or not game.cast_animation or not map.line_clear
    or not c:ground_clear(me) or #(c.missile_lanes or {})>0 then return end
  if near_boss_company(c,me,target.id) then return end
  local boss=boss_pursuit(c,me,frame)
  local point=boss and boss.points and boss.points[1]
  if not point then return end
  local motion=game.motion()
  if not motion or motion.frame~=boss.frame or motion.game_id~=boss.game_id or motion.player_id~=me.id
    or motion.area~=me.area or motion.mode~=me.mode or motion.active~=false
    or motion.pending_action~=0 or motion.queued_action~=0 then return end
  local step,along,goal
  if boss.step_y==0 and math.floor(boss.y)==math.floor(me.y) and point.y==math.floor(me.y) then
    step,along,goal=boss.step_x,boss.x,point.x
  elseif boss.step_x==0 and math.floor(boss.x)==math.floor(me.x) and point.x==math.floor(me.x) then
    step,along,goal=boss.step_y,boss.y,point.y
  else return end
  local release,lock=action_marker(36)
  if not release then return end
  -- Stop before entering the waypoint cell; path snapping can change the step.
  local entry=step>0 and goal or goal+1
  if (entry-along)/step<=lock then return end
  local x,y=me.x-boss.x,me.y-boss.y
  local dx,dy=boss.step_x,boss.step_y
  local closest=(x*dx+y*dy)/(dx*dx+dy*dy)
  local distance,at_marker=world.distance(me,boss),math.sqrt((x-dx*release)^2+(y-dy*release)^2)
  if distance<=range or at_marker>range or closest<=lock then return end
  local end_x,end_y=boss.x+dx*lock,boss.y+dy*lock
  -- MonStats2 Andariel (SizeX 3, MeleeRng 0), Sorceress SizeX 2. On one
  -- axis the native short-range distance is 3 at five cells and 5 at
  -- six. The ordinary monster hit comparison includes extension 3 (<=4).
  local cells=math.abs(math.floor(end_x)-math.floor(me.x))+math.abs(math.floor(end_y)-math.floor(me.y))
  if cells<=5 then return end
  if not map.line_clear(boss.x,boss.y,end_x,end_y,true)
    or not map.line_of_sight(me.x,me.y,boss.x+dx*release,boss.y+dy*release) then return end
  return {boss=boss,point=point,x=me.x,y=me.y,range=range,distance=distance,at_marker=at_marker,release=release,lock=lock}
end

-- Hold only through the current straight segment, before the client can
-- turn or snap at the next waypoint. Recheck the segment on the next frame.
local function pursuit_crossing(c,me,target,frame,shot)
  if not map.line_clear or not c:ground_clear(me) or #(c.missile_lanes or {})>0 then return end
  local boss=boss_pursuit(c,me,frame)
  local point=boss and boss.points and boss.points[1]
  if not point or boss.id~=target.id then return end
  local x,y=me.x,me.y
  if me.mode~=1 then
    if me.mode~=2 and me.mode~=3 and me.mode~=6 then return end
    local motion=game.motion and game.motion()
    local cell_x,cell_y=math.floor(x),math.floor(y)
    if not motion or motion.frame~=boss.frame or motion.game_id~=boss.game_id or motion.player_id~=me.id
      or motion.area~=me.area or motion.mode~=me.mode or not motion.active or motion.target_token_present~=false
      or motion.path_target or motion.pending_action~=0 or motion.queued_action~=0
      or motion.target_x~=cell_x or motion.target_y~=cell_y or motion.end_x~=cell_x or motion.end_y~=cell_y
      or motion.goal_x~=cell_x or motion.goal_y~=cell_y
      or motion.waypoint_x~=cell_x or motion.waypoint_y~=cell_y then return end
    -- Check the firing geometry at the endpoint of the almost-finished step.
    x,y=cell_x+0.5,cell_y+0.5
  end
  if not map.line_clear(x,y,boss.x,boss.y,true) then return end
  local vx,vy=boss.step_x,boss.step_y
  local speed2=vx*vx+vy*vy
  local wx,wy=point.x+0.5-boss.x,point.y+0.5-boss.y
  local extent=(wx*vx+wy*vy)/speed2
  local frames=math.min(math.ceil(extent)-1,math.floor(shot.seconds*25+1e-6))
  local present=(boss.x-x)^2+(boss.y-y)^2
  if present<=shot.range^2 then return end
  for pass=1,frames do
    local px,py=boss.x+pass*vx,boss.y+pass*vy
    local d2=(px-x)^2+(py-y)^2
    if d2<=shot.range^2 then
      if d2>KITE.contact^2 and map.line_clear(boss.x,boss.y,px,py,true)
        and map.line_of_sight(x,y,px,py) and c:ground_clear(me,{x=x,y=y}) then
        return pass,boss.game_id
      end
      return
    end
    if d2>=present then return end
    present=d2
  end
end

local function assess_escape(c,me,options,spot,anchor_x,anchor_y)
  if not spot or not spot.found then return nil end
  local x,y=math.floor(me.x),math.floor(me.y)
  local start=1
  if x~=anchor_x or y~=anchor_y then
    start=nil
    for i,p in ipairs(spot.path) do
      if p.x==x and p.y==y then start=i+1; break end
    end
    if not start then
      if not options.coordinate_footprint then return nil end
      -- A step sideways can still leave the first waypoint adjacent. Test
      -- that exact leg from her current cell before discarding the route.
      start=1
    end
  end
  local _, last, first=c.tactical_leg(me,spot.path,start)
  if not last then return nil,'no_step' end
  if options.coordinate_footprint and last-first+1>4 then return nil,'not_adjacent' end
  local path={}
  for i=first,math.min(first+3,last) do
    path[#path+1]=spot.path[i]
  end
  local checked,reason=map.evaluate_safe_leg(options,path)
  if checked and options.coordinate_footprint and not checked.coordinate_footprint then return nil,'footprint_unavailable' end
  if checked then checked.options=options end
  return checked,reason,first
end

-- Flowcombat checks the actual dispatched prefix of the incumbent escape.
-- If it is obstructed, one local search can find a different first direction.
local function coordinate_escape(self,c,me,options,escape,prefix_only)
  if not escape or not escape.found or not map.evaluate_safe_leg or not charon.game_id or #options.threats>256 then return escape end
  local x,y=math.floor(me.x),math.floor(me.y)
  -- There is no coordinate request to validate once she occupies the destination.
  if escape.x==x and escape.y==y then return escape end
  local deadline=self.forecast_deadline
  if deadline and charon.wall()>=deadline then return escape end
  local search={}
  for key,value in pairs(options) do search[key]=value end
  search.coordinate_footprint=true
  search.radius=12 -- the pilot's local contact window
  local anchor_x=escape.anchor_x or math.floor(self.route_from.x)
  local anchor_y=escape.anchor_y or math.floor(self.route_from.y)
  local checked,reason=assess_escape(c,me,search,escape,anchor_x,anchor_y)
  if checked then return escape,{options=search,anchor_x=anchor_x,anchor_y=anchor_y,
    capture_frame=checked.capture_frame,map_revision=checked.map_revision,game_id=checked.game_id},checked end
  if prefix_only then return escape end
  if reason=='stale' or reason=='not_in_game' then return {found=false,missile_here=escape.missile_here} end
  -- Missing intermediate cells leave the native coordinate route unresolved.
  -- Only observed collision or fire warrants replacing the incumbent here.
  if reason~='blocked' and reason~='hazard' then
    return escape
  end
  if not deadline or charon.wall()<deadline then
    local alternate=map.safe_spot(search)
    checked=assess_escape(c,me,search,alternate,x,y)
    if checked then return alternate,{options=search,anchor_x=x,anchor_y=y,
      capture_frame=checked.capture_frame,map_revision=checked.map_revision,game_id=checked.game_id},checked end
  end
  return {found=false,missile_here=escape.missile_here}
end

function neural:cancel_escape()
  if self.escape_job then self.escape_job:close() end
  self.escape_job,self.escape_request,self.escape_result=nil,nil,nil
end

-- Capture only a scene requested this frame. An admitted search can then finish
-- while an animation owns the immediate controller.
function neural:advance_escape(me, deadline)
  local remaining=deadline and deadline-charon.wall()
  if remaining and remaining<=0 then return end
  local job=self.escape_job
  if not job then
    local request=self.escape_request
    if not request or request.frame~=charon.frame() or request.area~=me.area then return end
    request.options.radius=KITE.window
    self.escape_job=map.begin_safe_spot(request.options)
    return
  end
  local status=job:step(ESCAPE_WORK,remaining)
  if status=='running' then return end
  if status=='complete' and deadline and charon.wall()>=deadline then return end
  local result=status=='complete' and job:result()
  self.escape_result=result and result.found and result or nil
  self.escape_job=nil
  job:close()
end

-- Two short native routes give the scorer an escape and a useful firing position.
-- Cache only their geometry/metrics; legal actions and fire checks are rebuilt every tick.
function neural:routes(c,me,target,range,heading,for_dispatch,reentry)
  local key = tostring(me.area)..':'..tostring(target and target.id)..':'..tostring(range)
  -- (Rated by the life she would lose, the walk included: see
  -- Pathing::FindSafeSpot. A monster's own body is all that is closed.)
  local options={threats=c:threats(me),missiles=c.missile_lanes,hazards=c.ground_hazards,
    radius=self.deferred_escape and KITE.near or KITE.window,occupied=1,clearance=1,lead=0.5,risk=true,pace=KITE.pace,
    heading=heading,progress_goal=not heading and c.route_goal or nil,
    heading_weight=(heading or c.route_goal) and ONWARD or nil}
  local aimed
  if self.route_area~=me.area or not self.route_from or now()-(self.route_at or 0)>=SEARCH_MS
    or world.distance(me,self.route_from)>=1 then
    self.route_area,self.route_at,self.route_from=me.area,now(),{x=me.x,y=me.y}
    if target and self.deferred_escape and map.safe_spot_pair then
      options.target,options.range,options.range_weight={x=target.x,y=target.y},range,4
      self.escape,aimed=map.safe_spot_pair(options)
      options.target,options.range,options.range_weight=nil,nil,nil
    else
      self.escape=map.safe_spot(options)
    end
    self.route_key,self.approach=nil,nil
  end
  local escape=self.escape
  if self.deferred_escape and #options.threats<=256 then
    local frame=charon.frame()
    local result=self.escape_result
    if result and (result.area~=me.area or result.player_id~=me.id or result.game_id~=charon.game_id()) then
      self.escape_result,result=nil,nil
    end
    self.escape_request={frame=frame,area=me.area,options=options}
    local near=assess_escape(c,me,options,escape,math.floor(self.route_from.x),math.floor(self.route_from.y))
    local far=result and assess_escape(c,me,options,result,result.anchor_x,result.anchor_y)
    local best=far and (not near or far.risk_there<near.risk_there) and far or near
    if best then
      best.found=best.risk_there<best.risk_here
      escape=best
    else
      escape={found=false,missile_here=escape.missile_here}
    end
  end
  local coordinate,reentry_leg
  if self.coordinate_footprint and for_dispatch then
    escape,coordinate,reentry_leg=coordinate_escape(self,c,me,options,escape)
  elseif reentry then
    local _,_,leg=coordinate_escape(self,c,me,options,escape,true)
    reentry_leg=leg
  end
  if not reentry then reentry_leg=nil end
  -- Global missile checks and the fight in the same tick share the escape
  -- query; a target-less check must not discard the cached approach.
  if target and self.route_key~=key then
    if not aimed then
      if self.escape_request and self.escape_request.options==options then
        local approach_options={}
        for field,v in pairs(options) do approach_options[field]=v end
        options=approach_options
      end
      options.target={x=target.x,y=target.y}
      options.range,options.range_weight=range,4
      options.radius=KITE.near
      aimed=map.safe_spot(options)
    end
    self.approach=aimed
    self.route_key=key
    -- That search sees twelve subtiles around her. A monster in sight across
    -- a wall that stops feet and not eyes (a low wall, a fence, a pit) has
    -- its way round outside that window: the search then ends at the spot
    -- nearest it, which is the foot of the wall, and she pressed herself
    -- against it step after step (the maintainer, 2026-11-15: "she's not
    -- always pathing properly around walls that aren't vision blocking...
    -- are we not giving a big enough area for A* to run over"). When the spot
    -- found is short of range with no walkable line on to the target, or
    -- none is found, the way is the level's own path (map.path), a leg of it
    -- at a time.
    local found=self.approach
    local blocked=not (found and found.found)
    if not blocked and world.distance(found,target)>range+1 then
      local asked,clear=pcall(map.line_clear,found.x,found.y,target.x,target.y)
      blocked=asked and clear==false
    end
    self.detour_route_key=blocked and key or nil
    if blocked and not self.deferred_detours then
      local round=self:detour(me,target,range)
      if round then self.approach=round end
    end
  end
  if self.deferred_detours and target and self.detour_route_key==key then
    return escape,self:request_detour(me,target,range) or self.approach,coordinate,reentry_leg
  end
  if self.deferred_detours and target then self:cancel_detour() end
  return escape,target and self.approach or nil,coordinate,reentry_leg
end

-- (How far the searches around her look: `KITE.window` for a way out, sixty
-- subtiles each way, which is twenty-four tiles across and more than the
-- screen; `KITE.near` for where to stand to cast, beyond which the level's
-- own path takes over, so that there is always a way to find. The
-- maintainer, 2026-11-15: "we need pathfinding to always be able to find a
-- path. Limiting it to a smaller area prevents our full potential. If you
-- have to pick a limited area, then make it much larger, like 24x24 full
-- tiles". They were eight to twenty-four subtiles.)
-- The first leg of the level's own path to a target she cannot walk straight
-- at: as far as KITE.detour.leg, or to where the target is in range and in
-- sight. Kept for KITE.detour.ms while she and it stay put.
local function detour_leg(me,target,range,path)
  if type(path)~='table' or #path==0 then return nil end
  local walked,previous,leg=0,me,{}
  for _,point in ipairs(path) do
    walked=walked+world.distance(previous,point)
    previous=point
    leg[#leg+1]={x=point.x,y=point.y}
    if walked>=KITE.detour.leg then break end
    if world.distance(point,target)<=range then
      local asked,seen=pcall(map.line_of_sight,point.x,point.y,target.x,target.y)
      if asked and seen then break end
    end
  end
  local last=leg[#leg]
  if not last or world.distance(me,last)<1 then return nil end
  return {found=true,x=last.x,y=last.y,path=leg,danger_here=0,danger_there=0,missile_there=0,hazard_there=0}
end

function neural:detour(me,target,range)
  local t,set=now(),KITE.detour
  if self.detour_target==target.id and t-(self.detour_at or 0)<set.ms and t>=(self.detour_at or 0)
    and world.distance(me,self.detour_from)<set.moved then return self.detour_spot end
  local first=self.detour_target~=target.id
  self.detour_target,self.detour_at,self.detour_from,self.detour_spot=target.id,t,{x=me.x,y=me.y},nil
  local ok,path=pcall(map.path,math.floor(target.x),math.floor(target.y),{step=set.step})
  if not ok then return nil end
  self.detour_spot=detour_leg(me,target,range,path)
  if not self.detour_spot then return nil end
  if first then
    print(string.format('neural: target=%s is %.1f off across ground she cannot walk; going round by the level path',
      tostring(target.id),world.distance(me,target)))
  end
  return self.detour_spot
end

function neural:cancel_detour()
  local request=self.detour_request
  if request and request.job then request.job:close() end
  self.detour_request=nil
end

local function same_detour(request,me,target)
  return request and target and target.x and target.y and target.alive~=false and request.area==me.area
    and request.player==me.id and request.id==target.id and request.class==target.class_id
    and (not target.area or target.area==me.area)
    and request.x==math.floor(target.x) and request.y==math.floor(target.y)
end

-- Candidate generation records intent. Only Act 1's planning pass runs the search.
function neural:request_detour(me,target,range)
  local request=self.detour_request
  if same_detour(request,me,target) and request.range==range then
    if not request.finished then return nil end
    if now()-request.finished<KITE.detour.ms and world.distance(me,request.from)<KITE.detour.moved then
      return request.spot
    end
  end
  self:cancel_detour()
  self.detour_request={id=target.id,class=target.class_id,player=me.id,area=me.area,
    x=math.floor(target.x),y=math.floor(target.y),range=range}
end

function neural:advance_detour(me,target,deadline)
  local request=self.detour_request
  if not same_detour(request,me,target) then self:cancel_detour(); return end
  if request.finished then return end
  if not request.job then
    if deadline and charon.wall()>=deadline then return end
    local ok,job,why=pcall(map.begin_path,request.x,request.y,{step=KITE.detour.step,owner='neural detour'})
    if ok and job then request.job=job
    elseif not ok or why~='busy' then
      request.from,request.finished={x=me.x,y=me.y},now()
      print('neural: detour capture failed: '..tostring(ok and why or job))
    end
    return
  end
  local ok,status=true,'found'
  if not request.found then
    if deadline then
      local remaining=deadline-charon.wall()
      if remaining<=0 then return end
      ok,status=pcall(request.job.step,request.job,256,math.min(remaining,16)) -- native default work and time cap
    else
      ok,status=pcall(request.job.step,request.job)
    end
  end
  if ok and status=='running' then return end
  local result_ok,path,why
  if ok and status=='found' then
    request.found=true
    -- Publication revalidates the native anchor when there is time to read it.
    if deadline and charon.wall()>=deadline then return end
    result_ok,path,why=pcall(request.job.result,request.job)
  end
  request.job:close()
  request.job,request.found=nil,nil
  if (ok and status=='stale') or (result_ok and not path and why=='stale') then return end
  request.from,request.finished={x=me.x,y=me.y},now()
  if not ok or result_ok==false then print('neural: detour route failed: '..tostring(ok and path or status)) end
  if result_ok then request.spot=detour_leg(me,target,request.range,path) end
  if request.spot and self.detour_reported~=target.id then
    self.detour_reported=target.id
    print(string.format('neural: deferred detour to target=%s, first leg ends at (%.0f,%.0f)',
      tostring(target.id),request.spot.x,request.spot.y))
  end
end

-- The approach that ends at casting range rather than where the volley
-- connects, searched and cached apart from the usual one.
function neural:far_approach(c,me,target,range,heading)
  local key=tostring(me.area)..':'..tostring(target.id)..':'..tostring(range)
  if self.far_key~=key or not self.far_from or now()-(self.far_at or 0)>=SEARCH_MS
    or world.distance(me,self.far_from)>=1 then
    self.far=map.safe_spot{threats=c:threats(me),missiles=c.missile_lanes,hazards=c.ground_hazards,
      radius=KITE.near,occupied=1,clearance=1,lead=0.5,risk=true,pace=KITE.pace,heading=heading,
      target={x=target.x,y=target.y},range=range,range_weight=4}
    self.far_key,self.far_at,self.far_from=key,now(),{x=me.x,y=me.y}
  end
  return self.far
end

local function route_legal(c,me,spot)
  if not spot or not spot.found or not spot.path or #spot.path==0
    or (spot.hazard_there or 0)>0 or (not spot.travel_seconds and world.distance(me,spot)<1) then return false end
  -- Check every segment for newly appeared fire; a straight endpoint shortcut
  -- would reject legitimate native detours around a patch.
  local previous=me
  for _,point in ipairs(spot.path) do
    if not c:ground_clear(previous,point) then return false end
    previous=point
  end
  return true
end

-- How fast a monster of this class closes in (the faster of its walk and its run).
local function pace_of(class_id)
  local info=class_id and value.monster(class_id)
  local pace=info and math.max(info.speed or 0,info.run or 0) or 0
  return pace>0 and pace*KITE.monster or KITE.pace -- unknown: it keeps up with her
end
-- And this monster: its kind's pace, and what Extra Fast makes of it (value.quickened).
function KITE.pace_of(unit)
  return pace_of(unit.class_id)*value.quickened(unit)
end

-- Compare the live heading to a melee pursuer's expanding contact disk.
-- Squared clearance at time t is (v²-w²)t² - 2bt + d²-r².
function neural.outruns(me,unit,heading)
  if unit.ranged or (me.mode~=2 and me.mode~=3) then return false end
  local info=unit.class_id and value.monster(unit.class_id)
  if not info or math.max(info.speed or 0,info.run or 0)<=0 then return false end
  local v,w=me.mode==3 and KITE.run or KITE.walk,KITE.pace_of(unit)
  local length=math.sqrt(heading.x^2+heading.y^2)
  if w>=v or length==0 then return false end
  local dx,dy=unit.x-me.x,unit.y-me.y
  local along=(dx*heading.x+dy*heading.y)/length
  local d2,r=dx*dx+dy*dy,KITE.contact
  -- Already inside the disk, walk on only if the gap is opening faster than pursuit.
  if d2<=r*r then return -v*along>w*math.sqrt(d2) end
  local b=v*along+w*r
  return b<=0 or b*b<(d2-r*r)*(v*v-w*w)
end

-- Where a monster's blows count on the map of what each subtile costs her
-- (combat:threats): whole within contact, gone where it cannot get to her
-- while she makes one cast. For a Tainted, at 7 subtiles a second, that is
-- 3.5 and 7.35, which is what was measured among them (value.far_share):
-- 5% of her life a second under 4.5 subtiles, 2.8% to 6, 0.8% to 8.
-- (The second figure is also how far a pack that must close in is kept
-- off, game/act1's AVOID: the maintainer, 2026-11-15, "set distance by speed
-- and the amount of time we need to cast a spell".)
function neural.blows(unit)
  return KITE.contact,KITE.contact+KITE.pace_of(unit)*KITE.strike
end

-- For the pilot's short running diversion. Use the same pace, reach and
-- commitment interval as the comparison against pursuing a melee target.
function neural.passage_motion()
  return KITE.run,KITE.strike
end

function neural.passage_obstacle(unit)
  return KITE.contact,KITE.pace_of(unit)
end

-- How far a monster moving at `speed` keeps up with her: 0 when a step away
-- sheds it, 1 when no step does (see KITE.slow and KITE.fast).
function KITE.keeps(speed)
  return clip((speed/KITE.pace-KITE.slow)/(KITE.fast-KITE.slow))
end

-- Price the gait that the next coordinate request would use. Ranking does
-- not commit it, since a spell or another action may win instead.
function KITE.tick(self,me)
  local pace=stamina.walk(me,true) and KITE.walk or KITE.run
  if self.movement_pace and self.movement_pace~=pace then
    -- These results used the old travel time to choose their destination.
    self.route_from,self.far_from,self.trade_from,self.kite_from,self.aim_from=nil,nil,nil,nil,nil
    self.aim_goal=nil
    self:cancel_escape()
  end
  self.movement_pace,KITE.pace=pace,pace
end

-- The Static Field radius test (1.14d, 0x56B94F) uses integer subtile
-- positions. These poses are a forecast until the spell takes effect.
local function static_in_range(at, unit, radius)
  local dx=math.floor(at.x)-math.floor(unit.x)
  local dy=math.floor(at.y)-math.floor(unit.y)
  return dx*dx+dy*dy<=radius*radius
end

-- 1.14d runs player timers (0x541517/26) before monster timers
-- (0x541535/47). At Static Field's marker the approaching monster has
-- made one fewer advance. Only use a clear leg up to its first turn.
local function field_entry(me,target,reach,frame)
  if not game.cast_animation or not map.line_clear or not target or not world.hostile(target)
    or target.area~=me.area or static_in_range(me,target,reach) then return end
  local motion=pursuit_step(me,target.id,target.class_id,frame)
  local end_cell=motion and motion.points and motion.points[1]
  if not end_cell or motion.x~=target.x or motion.y~=target.y then return end
  local release=action_marker(42)
  if not release or release<=1 then return end
  local advances=release-1
  local dx,dy=motion.step_x*advances,motion.step_y*advances
  local predicted={x=motion.x+dx,y=motion.y+dy}
  if (end_cell.x+0.5-predicted.x)*dx+(end_cell.y+0.5-predicted.y)*dy<=0
    or math.floor(predicted.x)==end_cell.x and math.floor(predicted.y)==end_cell.y
    or not static_in_range(me,predicted,reach)
    or not map.line_clear(motion.x,motion.y,predicted.x,predicted.y,true) then return end
  return {x=predicted.x,y=predicted.y,frame=motion.frame,game=motion.game_id,release=release}
end

-- What each visible hostile would take from us per second, whether Nova would
-- slow it, and the life it has left (`static`: the part Static Field can take).
local function threat_list(me,near,floor)
  local list={}
  for _,u in ipairs(near) do
    local chillable=can_chill(u)
    local chilled=not chillable and game.state('monster',u.id,11)
    local full=value.life(u)
    local life=full*(u.life_percent or 100)/100
    -- A chilled monster walks slower, so it reaches less far within the
    -- window, and swings slower: both by its own cold effect (value.chill;
    -- the game holds a walk at a quarter of its pace at the least, 0x623F50).
    -- Until 2026-11-15 a chill was taken to leave six tenths of its damage
    -- whatever the monster.
    local slow=math.max(0.25,value.chill(u.class_id))
    local pace=KITE.pace_of(u)
    local cold=value.harm(u,me,true)
    list[#list+1]={id=u.id,x=u.x,y=u.y,ranged=u.ranged,dps=chilled and cold or value.harm(u,me),chilled_dps=cold,
      burst=value.retaliation(u),
      stands_off=value.shooter(u),far=value.far_share(u),
      speed=pace*(chilled and slow or 1),chilled_speed=pace*slow,
      class_id=u.class_id,reach=MELEE_FULL+(MELEE_REACH-MELEE_FULL)*(chilled and slow or 1),
      chilled_reach=MELEE_FULL+(MELEE_REACH-MELEE_FULL)*slow,
      nova=chillable and world.distance(me,u)<=NOVA_REACH,life=life,
      static=math.max(0,life-full*floor/100)*value.through(value.resist(u,'lightning'))}
  end
  return list
end

-- Life per second the threats would take if we stood at `at`, and the one
-- that takes most. `chilled` applies a Frost Nova cast from here.
local function pressure(list,at,chilled)
  local rate,worst,worst_rate=0,nil,0
  for _,t in ipairs(list) do
    local slowed=chilled and t.nova
    local dps=slowed and t.chilled_dps or t.dps
    -- (What shoots may come and strike as well: it costs what a melee
    -- monster costs when near, and never less than its share from afar:
    -- a shooter's half, or a tenth for what does its damage up close.)
    local taken=0
    local d,reach=world.distance(at,t),slowed and t.chilled_reach or t.reach
    if d<reach then taken=dps*(1-math.max(0,d-MELEE_FULL)/(reach-MELEE_FULL)) end
    if t.ranged then taken=math.max(taken,dps*t.far) end
    rate=rate+taken
    if taken>worst_rate then worst,worst_rate=t,taken end
  end
  return rate,worst
end

-- What the threats that can strike her where she stands would take a
-- second, and the one that takes most: those in contact, in full, and what
-- shoots by its share from afar. This is what a class's blows are measured
-- against (value.observe). Measured against `pressure`, which also charges
-- a monster for the ground it has yet to cross, a class she kept at a
-- distance was rated down for blows it never had the chance to strike, and
-- was then taken for harmless when it stood beside her: on 2026-11-15, the
-- least rating lowered to a tenth, she stood 3.8 subtiles from an elite
-- Blood Clan pack at an exposure of 0.13 and lost a tenth of her life a
-- second.
function KITE.touching(list,at)
  local rate,worst,worst_rate=0,nil,0
  for _,t in ipairs(list) do
    local taken=world.distance(at,t)<=KITE.contact and t.dps or 0
    if t.ranged then taken=math.max(taken,t.dps*t.far) end
    rate=rate+taken
    if taken>worst_rate then worst,worst_rate=t,taken end
  end
  return rate,worst
end

-- How much of our remaining life that is over EXPOSURE_S, as x/(1+x) so that
-- it keeps rising past "all of it": 0.33 is half our life, 0.5 all of it.
local function lethality(list,at,life,chilled)
  local share=pressure(list,at,chilled)*EXPOSURE_S/math.max(1,life)
  return share/(1+share)
end

-- Life the threats take over a strike made from `at`, reached after `lead`
-- seconds of walking, by a character who then steps away (see KITE).
local function strike(list,at,lead,chilled)
  local taken=0
  local window=math.min(EXPOSURE_S,lead+KITE.strike)
  for _,t in ipairs(list) do
    local slowed=chilled and t.nova
    local dps=slowed and t.chilled_dps or t.dps
    do
      local d,reach=world.distance(at,t),slowed and t.chilled_reach or t.reach
      local speed=slowed and t.chilled_speed or t.speed
      -- The share of the strike it is upon her for, at the price of the
      -- whole window: what is in contact costs what standing there costs,
      -- what is a second off costs little. Charged for the seconds of one
      -- strike alone, contact with anything slow was three times cheaper
      -- than before: she cast at Corpsefire's pack from three subtiles and
      -- lost a third of her life in two seconds.
      local upon=math.max(0,window-math.max(0,d-KITE.contact)/math.max(0.5,speed))/window
      local stays=d<reach and 1-math.max(0,d-MELEE_FULL)/(reach-MELEE_FULL) or 0
      local keeps=KITE.keeps(speed)
      local near=dps*EXPOSURE_S*(keeps*stays+(1-keeps)*upon)
      taken=taken+(t.ranged and math.max(near,dps*t.far*EXPOSURE_S) or near)
    end
  end
  return taken
end

-- What a monster must take a second to count for whether she is being
-- surrounded: under it, contact with it for the whole window costs less
-- than the step away is offered for. Any monster within reach closed its
-- side of her, the weak like the strong (the maintainer: "disqualifying
-- small escape routes because they're within the range of another weaker
-- monster").
function KITE.slight(me)
  return KITE.matter*me.life/EXPOSURE_S
end

-- A route's lethality with the walk counted: what waits at its end and the
-- share of her life lost on the way there (map.safe_spot's loss_there).
function KITE.through(lethal,loss)
  if not loss or loss<=0 then return lethal end
  local share=lethal/math.max(0.01,1-lethal)+loss
  return share/(1+share)
end

-- The widest arc around `at` free of monsters that can reach her and take
-- `least` a second or more: its width in degrees, and its middle as a
-- direction (nil with none about).
local function free_arc(list,at,least)
  local angles={}
  for _,t in ipairs(list) do
    if world.distance(at,t)<MELEE_REACH and (t.dps or 0)>=(least or 0) then
      angles[#angles+1]=math.atan2(t.y-at.y,t.x-at.x)
    end
  end
  if #angles==0 then return 360,nil end
  table.sort(angles)
  local width,middle=-1,0
  for i,a in ipairs(angles) do
    local following=angles[i+1] or angles[1]+2*math.pi
    if following-a>width then width,middle=following-a,a+(following-a)/2 end
  end
  return math.deg(width),{x=math.cos(middle),y=math.sin(middle)}
end

-- Where to cast from, by the trade (the build's `trade`; the maintainer,
-- 2026-11-15: "figure out the incoming dps of each subtile and the potential
-- outgoing dps of each subtile... then we could straight up solve positioning
-- mathematically"; "how much damage could I theoretically do until my ehp is
-- depleted"; "this should allow us to avoid using hard rules and then just
-- treat everything as the most efficient trade"). The native search rates
-- every other subtile within TRADE.radius of her: what one cast of the
-- leading bolt lands from it (the measured share and the pack's, as
-- `volley` below reckons them), what the walk there and the cast cost her
-- on the map of what each subtile takes (combat:threats), and so the damage
-- she could deal from it before the life she may spend and her mana are
-- gone. The result is map.safe_spot's: `found` with a spot worth going to,
-- or not found where she stands on the best of them.
--   radius  as far as she looks for a spot,
--   stride  on every this many subtiles,
--   safety  what the map says a cast costs her, charged this many times
--           over: among the Tainted she lost a twentieth of her life a
--           second on average and a quarter to two thirds of it in the two
--           seconds before each chicken,
--   floor   the share of her full life she does not count as hers to spend:
--           a burst that ends under four tenths is a chicken.
local TRADE = { radius = 16, stride = 2, safety = 1.5, floor = 0.3 }
function neural:trade(c,me,target,near,best,range)
  local skill,entry=best.skill,best.entry
  local timing_skill=best.timing and skill.id
  if self.trade_from and now()-(self.trade_at or 0)<SEARCH_MS and world.distance(me,self.trade_from)<1
    and self.trade_target==target.id and self.trade_timing==best.timing
    and self.trade_timing_skill==timing_skill then return self.traded end
  self.trade_at,self.trade_from,self.trade_target=now(),{x=me.x,y=me.y},target.id
  self.trade_timing,self.trade_timing_skill=best.timing,timing_skill
  local per=value.cast_damage(skill,target)
  local count=entry.count and entry.count(skill.level) or 1
  -- (A monster's life in points of the volley as it lands on the target:
  -- what resists the spell has that much more of it.)
  local targets={}
  for _,u in ipairs(near) do
    local through=value.cast_damage(skill,u)
    if through>0 and #targets<64 then
      targets[#targets+1]={x=u.x,y=u.y,life=value.life(u)*(u.life_percent or 100)/100*per/through}
    end
  end
  local spend=me.life-TRADE.floor*me.max_life+math.min(supplies.life_points(me),POTION_BUDGET*me.max_life)
  self.traded=map.safe_spot{threats=c:threats(me),missiles=c.missile_lanes,hazards=c.ground_hazards,
    radius=TRADE.radius,occupied=1,clearance=1,lead=0,risk=true,pace=KITE.pace,stride=TRADE.stride,
    targets=targets,volley={damage=count*per,seconds=best.timing or CAST_S,range=range,spread=entry.spread or 0,
      near=LANDING.near,from=LANDING.from,fall=LANDING.fall,least=LANDING.least,
      pack_share=PACK_SHARE,pack_reach=PACK_REACH,fan_cos=FAN_COS},
    life=math.max(0,spend)/math.max(1,me.life),
    casts=(me.mana+supplies.mana_points(me))/math.max(1,skill.mana or 1),safety=TRADE.safety}
  local spot=self.traded
  if spot.traded and spot.found and (self.trade_x~=spot.x or self.trade_y~=spot.y) then
    self.trade_x,self.trade_y=spot.x,spot.y
    print(string.format('trade: to (%.0f,%.0f), %.1f off: a cast deals %.1f for %.0f%% of her life there, %.1f for %.0f%% here (worth %.0f against %.0f)%s',
      spot.x,spot.y,world.distance(me,spot),spot.dealt_there or 0,(spot.cost_there or 0)*100,spot.dealt_here or 0,
      (spot.cost_here or 0)*100,spot.trade_there or 0,spot.trade_here or 0,spot.won and '' or '; not enough for all of them'))
  end
  return spot
end

-- A short step away from what is arriving that keeps the target in the
-- volley: straight back, or to a side when a wall is there. Nil when there
-- is nothing to step away from or nowhere open to step to.
function neural:kite_spot(c,me,target,list,range)
  if self.kite_from and now()-(self.kite_at or 0)<SEARCH_MS and world.distance(me,self.kite_from)<1
    and self.kite_target==target.id then return self.kite end
  self.kite,self.kite_at,self.kite_from,self.kite_target=nil,now(),{x=me.x,y=me.y},target.id
  local nearest,pace=math.huge,KITE.pace
  for _,t in ipairs(list) do
    local d=world.distance(me,t)
    if d<MELEE_REACH and d<nearest then nearest,pace=d,t.speed end
  end
  -- Out through the middle of what is open: straight back from one monster
  -- or from a pack in front of her, between them when they are on two sides.
  local _,open_way=free_arc(list,me,KITE.slight(me))
  if not open_way then _,open_way=free_arc(list,me) end
  if not open_way then return nil end
  local ax,ay=open_way.x,open_way.y
  -- Far enough that the nearest is not upon her before the next cast is made.
  local step=KITE.contact+pace*STRIKE_S-nearest
  if step<=0 then return nil end
  step=math.max(KITE.least,math.min(KITE.step,step))
  local function open(x,y)
    local ok,clear=pcall(map.walkable,math.floor(x),math.floor(y))
    return ok and clear
  end
  local best,best_cost
  for _,turn in ipairs(KITE.turns) do
    local r=math.rad(turn)
    local dx,dy=ax*math.cos(r)-ay*math.sin(r),ax*math.sin(r)+ay*math.cos(r)
    local x,y=me.x+dx*step,me.y+dy*step
    local spot={found=true,x=x,y=y,path={{x=x,y=y}},danger_here=0,danger_there=0,missile_there=0,hazard_there=0}
    local ok,clear=pcall(map.line_clear,me.x,me.y,x,y)
    if ok and clear and open(x,y) and open(x+dx*KITE.ahead,y+dy*KITE.ahead)
      and world.distance(spot,target)<=range and c:ground_clear(me,spot) then
      local seen,sight=pcall(map.line_of_sight,x,y,target.x,target.y)
      if seen and sight then
        local cost=strike(list,spot,step/KITE.pace)
        if not best_cost or cost<best_cost-0.01 then best,best_cost=spot,cost end
      end
    end
  end
  self.kite=best
  return best
end

-- The spot within AIM.step of her from which a volley puts the most on
-- `target` and the monsters around it: `landing(spot)` gives the bolts on
-- the target and beside it, `worth` what those are worth; nil when none is
-- better than `least`. `safe(spot,seconds)` is the caller's judgment of what
-- standing there costs.
function neural:aim_spot(c,me,target,landing,worth,least,safe,floor)
  local tx,ty=math.floor(target.x),math.floor(target.y)
  if self.aim_from and now()-(self.aim_at or 0)<SEARCH_MS and world.distance(me,self.aim_from)<1
    and self.aim_target==target.id and self.aim_tx==tx and self.aim_ty==ty then return self.aim end
  self.aim,self.aim_at,self.aim_from,self.aim_target,self.aim_tx,self.aim_ty=nil,now(),{x=me.x,y=me.y},target.id,tx,ty
  local mx,my=math.floor(me.x),math.floor(me.y)
  local found={}
  for dx=-AIM.step,AIM.step do
    for dy=-AIM.step,AIM.step do
      if dx~=0 or dy~=0 then
        local spot={found=true,x=mx+dx+0.5,y=my+dy+0.5,danger_here=0,danger_there=0,missile_there=0,hazard_there=0}
        local d=world.distance(spot,target)
        if d>=math.max(AIM.near,floor or 0) and d<=AIM.reach then
          local on_target,on_others=landing(spot)
          if not on_target then return nil end
          spot.worth,spot.on_target,spot.on_others=worth(on_target,on_others),on_target,on_others
          -- (The nearer of two as good: less of a walk.)
          spot.order=spot.worth-0.01*world.distance(me,spot)
          if spot.worth>least then found[#found+1]=spot end
        end
      end
    end
  end
  table.sort(found,function(a,b) return a.order>b.order end)
  for i=1,math.min(#found,AIM.tries) do
    local spot=found[i]
    spot.path={{x=spot.x,y=spot.y}}
    local ok,open=pcall(map.walkable,math.floor(spot.x),math.floor(spot.y))
    local lined,clear=pcall(map.line_clear,me.x,me.y,spot.x,spot.y)
    local seen,sight=pcall(map.line_of_sight,spot.x,spot.y,target.x,target.y)
    if ok and open and lined and clear and seen and sight and c:ground_clear(me,spot)
      and safe(spot,world.distance(me,spot)/KITE.pace) then
      self.aim=spot
      return spot
    end
  end
  return nil
end

-- Hold during a cast. For a move, follow only the straight leg the
-- executor can actually request, then hold at its cell center. The host
-- clips travel to the observed flight horizon and prices each lane once.
local function missile_cost(c,me,lanes)
  if not c.build.close_missile_exposure or #lanes==0 or not map.missile_loss then return end
  local still=map.missile_loss(lanes,me.x,me.y)/MISSILE_LETHAL
  local travel=(stamina.walk(me,true) and KITE.walk or KITE.run)*c.MISSILE_LEAD/1000
  return function(spot)
    local point=spot and spot.path and c.tactical_leg(me,spot.path)
    if not point then return still end
    local x,y=math.floor(point.x)+.5,math.floor(point.y)+.5
    return map.missile_loss(lanes,me.x,me.y,x,y,travel)/MISSILE_LETHAL
  end
end

-- Compare a cast with a retreat the controller already offered. Restoring
-- a full pool is priced at 18 seconds here. Emergency visits took about 12
-- seconds on the Catacombs checkpoints and usually restored part of a pool.
-- Charge both legs of the detour. Do not assume an unobserved hit or use a
-- landing beyond the first movement command to justify going there.
local RECOVERY_SECONDS = 18
local MARKER_LIMIT = 16 -- matches policy.melee_leg's strike count and frame bounds
local WINDUP_REACH = 16 -- local stationary swings and a cast-length run fit in this window
local function cast_strikes(c,me,lock,price)
  local strikes={}
  for _,u in ipairs(c:hostiles(me,WINDUP_REACH)) do
    if u.mode==4 or u.mode==5 then
      local source=forecast.melee_windup(me,u)
      if source then
        for _,marker in ipairs(source.pending) do
          if marker.frame<=lock then
            if #strikes==MARKER_LIMIT then return end
            local pace=value.cadence(value.monster(u.class_id),u.mode,1)
            if pace>0 then
              strikes[#strikes+1]={x=math.floor(u.x),y=math.floor(u.y),size_x=u.size_x,
                range=source.range,frames=marker.frame,seconds=math.min(3600,value.harm(u,me)/pace*price)}
            end
          end
        end
      end
    end
  end
  return strikes
end

local function retreat_candidate(a,score)
  return score and a.spot and (a.name=='escape' or a.name=='kite')
end

function neural:avoid_impact(c,me,actions,rows,scores,index)
  local cast=actions[index]
  local deadline=self.forecast_deadline
  if not (cast and cast.attack and cast.skill and not cast.melee and me.size_x and me.life>0 and me.max_life>0)
    or deadline and charon.wall()>=deadline then return index end
  local offered=false
  for i,a in ipairs(actions) do
    if retreat_candidate(a,scores[i]) then offered=true; break end
  end
  if not offered then return index end
  local price=RECOVERY_SECONDS/me.max_life
  local lock=math.min(MARKER_LIMIT,math.ceil((cast.seconds or CAST_S)*25))
  local strikes=cast_strikes(c,me,lock,price)
  if not strikes then return index end
  local lanes=c.missile_lanes or {}
  local still=#lanes>0 and map.missile_loss(lanes,me.x,me.y) or 0
  if #strikes==0 and still<=0 then return index end
  local speed=stamina.walk(me,true) and KITE.walk or KITE.run
  local risk=self.scorer:get(rows[index],'lethality_after')
  local best,gain=index,0
  for i,a in ipairs(actions) do
    if deadline and charon.wall()>=deadline then return index end
    if retreat_candidate(a,scores[i]) and self.scorer:get(rows[i],'lethality_after')<=risk
      and route_legal(c,me,a.spot) then
      local point=c.tactical_leg(me,a.spot.path)
      if point then
        local x,y=math.floor(point.x),math.floor(point.y)
        local hold,move,added=policy.melee_leg(me,strikes,speed,x,y)
        local walking=#lanes>0 and map.missile_loss(lanes,me.x,me.y,x+.5,y+.5,speed*c.MISSILE_LEAD/1000) or 0
        local relief=hold-move+(still-walking)*me.life*price
        local cost=2*world.distance(me,point)/speed
        if not added and relief-cost>gain then best,gain=i,relief-cost end
      end
    end
  end
  if best~=index then
    print(string.format('impact: %s before %s, %d markers, %.3f lane loss, %.3fs saved',
      actions[best].name,cast.name,#strikes,still,gain))
  end
  return best
end

function neural:candidates(c,me,target,global,heading,for_dispatch)
  KITE.tick(self,me)
  local landing_share = self.volley_landing
  local known=c:known_skills()
  local cast_animation=c.build.cast_clock and game.cast_animation
  local deadline=self.forecast_deadline
  local timings
  local function cast_timing(s)
    -- known_skills returns only the character's own skills (native owner -1).
    if not (cast_animation and s and ORDINARY_CAST[s.id]) then return nil end
    timings=timings or {}
    local id=s.id
    if timings[id]==nil then
      timings[id]=false
      if not deadline or charon.wall()<deadline then
        local snapshot=cast_animation(id)
        local passes=snapshot and snapshot.client_passes
        if type(passes)=='number' and passes>=1 and passes%1==0 and (not deadline or charon.wall()<deadline) then
          timings[id]=passes/25
        end
      end
    end
    return timings[id] or nil
  end
  local near=c:hostiles(me,16)
  local reentry,pursuit,landing
  local spacing=c.build.prefer_boss_spacing and c.boss_spacing_id and (not c.build.space_with_deferred_route
    or c.deferred_boss_spacing_frame==charon.frame())
  if for_dispatch and not global and (c.reentry_frame or spacing or c.boss_contact_return)
    and now()>=(c.escape_retry_until or 0) and act.move_observed then
    if c.reentry_frame and c.reentry_frame==charon.frame() then
      for _,u in ipairs(near) do
        if not value.shooter(u) and world.distance(me,u)<=KITE.contact then
          reentry=true
          break
        end
      end
    end
    if spacing and (not deadline or charon.wall()<deadline) then
      pursuit=boss_pursuit(c,me,charon.frame())
    end
    if c.boss_contact_return and (not deadline or charon.wall()<deadline) then
      landing=boss_reentry_contact(c,me,target,charon.frame())
    end
  end
  local distance=target and world.distance(me,target) or 0
  local reported_life=target and value.life(target)*(target.life_percent or 100)/100 or 0
  -- A live, attackable monster can read 0/32768 after a portal return.
  -- Keep one HP of useful direct damage in that censored bin. Retain the
  -- reported ratio for Static Field and leave hit chance and resistance alone.
  local target_life=reported_life
  if target and target.alive and target.attackable and target.life==0 and (target.max_life or 0)>0
    and target.life_percent==0 then target_life=1 end
  -- A fanned volley also meets the target's neighbours and whatever stands
  -- between us and it: their life adds to what one cast can usefully remove,
  -- and the nearest of them is where the bolts start connecting.
  local pack,pack_life,pack_near=0,0,distance
  if target and distance>0 then
    local ax,ay=(target.x-me.x)/distance,(target.y-me.y)/distance
    for _,u in ipairs(near) do
      if u.id~=target.id then
        local d=world.distance(me,u)
        local ahead=d>0 and d<=distance+PACK_REACH and ((u.x-me.x)*ax+(u.y-me.y)*ay)/d>=FAN_COS
        if ahead or world.distance(u,target)<=PACK_REACH then
          pack,pack_life=pack+1,pack_life+value.life(u)*(u.life_percent or 100)/100
          if ahead then pack_near=math.min(pack_near,d) end
        end
      end
    end
  end
  local miss=1-MISS_DISCOUNT*math.min(3,c.misses or 0)
  local others={}
  for _,u in ipairs(near) do
    if target and u.id~=target.id then others[#others+1]=u end
  end
  -- What a volley of bolts that walk will put on the target and on the rest,
  -- cast from `from`: the game's own paths (lib/bolts), where they are
  -- trusted. What comes at her will have come a subtile nearer by the time
  -- the bolts leave, and its place is what seeds them: both are tried.
  -- From any distance: a bolt is spent within seven subtiles, so a volley
  -- sent at something far lands on what stands nearer along its paths or on
  -- nothing. (Reckoned by distance alone when a monster stood nearer in the
  -- fan, six volleys went at Corpsefire from eight to ten subtiles with her
  -- last 21 mana and took a quarter of his life; that run was given up.)
  local function aimed(entry,skill,from)
    if c.build.aim_bolts==false then return nil end -- the build's switch: by the measured share alone
    if not (entry.walks and target and from) then return nil end
    local count=entry.count(skill.level)
    local on_target,on_others=bolts.volley(from,target,others,count)
    if not on_target then return nil end -- not worked out: by the measured share
    local d=world.distance(from,target)
    if not target.ranged and d>1.5 then
      local nearer={x=target.x+(from.x-target.x)/d,y=target.y+(from.y-target.y)/d}
      local t2,o2=bolts.volley(from,nearer,others,count)
      on_target,on_others=(on_target+t2)/2,(on_others+o2)/2
    end
    return on_target,on_others,count
  end
  -- Target resistance and skill level are shared by all firing positions
  -- considered in this decision. Re-read both on the next decision.
  local bolt_damage_by_skill
  local function bolt_damage(skill)
    bolt_damage_by_skill=bolt_damage_by_skill or {}
    local amount=bolt_damage_by_skill[skill]
    if amount==nil then
      amount=value.cast_damage(skill,target)
      bolt_damage_by_skill[skill]=amount
    end
    return amount
  end
  -- Expected damage of one volley from `d` subtiles: on the target, and in
  -- all. With `from` (where she would stand) and the paths known, by those.
  local function volley(entry,skill,d,discount,from)
    local per=bolt_damage(skill)
    local count=entry.count and entry.count(skill.level) or 1
    local hits,beside=aimed(entry,skill,from)
    if hits then
      local on_target=math.min(hits*per*AIM.trust*(discount or 1),target_life)
      return on_target,on_target+math.min(beside*per*AIM.trust,pack_life),hits,beside
    end
    local share=landing_share(entry,d)
    local on_target=math.min(count*per*share*(discount or 1),target_life)
    if not entry.spread or pack==0 then return on_target,on_target end
    -- Bolts that miss the target still connect with the pack, from its nearest member on.
    local first=math.min(d,math.max(entry.spread,pack_near-(distance-d)))
    -- (By the fan's width, not by the share measured on one target: that
    -- was measured on single monsters, and into a pack a far volley lands.
    -- Sent at Corpsefire from nine subtiles, twelve of them killed the five
    -- zombies standing between. Reckoned by the single-target share, her
    -- casts in the Tower fell from four tenths of her choices to under a
    -- quarter, she walked up to the packs instead, and chickens there went
    -- from three a run to six and eight.)
    local connect=math.min(1,entry.spread/math.max(first,0.1)*(1+PACK_SHARE*pack))
    return on_target,on_target+math.max(0,math.min(count*per*connect-on_target,pack_life))
  end
  -- The learned bolt with the best damage rate from its ideal distance leads the build.
  local best,has_spells,affordable
  if target then
    for _,entry in ipairs(BOLTS) do
      local s=known[entry.name]
      if s and s.level>0 then
        has_spells=true
        local _,total=volley(entry,s,entry.spread or entry.range)
        if bolt_damage(s)>0 then
          local timing=not global and cast_timing(s) or nil
          local rate=total/(timing or CAST_S)
          local leads=not best or rate>best.rate
          local ready=c.melee_ok and not global and distance<=entry.range and available(s,me)
            and (not affordable or rate>affordable.rate)
          if leads or ready then
            local shot={entry=entry,skill=s,total=total,rate=rate,timing=timing}
            if leads then best=shot end
            if ready then affordable=shot end
          end
        end
      end
    end
  else
    for _,entry in ipairs(BOLTS) do
      local s=known[entry.name]
      if s and s.level>0 then has_spells=true end
    end
  end
  -- An elite and its company are fought from range or not at all, while she
  -- has a spell that touches them: the staff among them is paid for by the
  -- whole pack at once. Dry in the Den at 59% life she clubbed the zombies
  -- around Corpsefire, drank her three potions in ten seconds and left the
  -- game; that pack ended two runs of five.
  local company=false
  if target and best and not target.boss then
    company=elite_pack(target) and true or false
    for _,u in ipairs(near) do
      if company then break end
      company=elite_pack(u) and world.distance(u,target)<=MELEE_REACH or false
    end
  end
  self.elite_fight=not global and target and (company or elite(target)) or false
  -- With a healing potion still at work in her she takes no step toward an
  -- elite or its company (the maintainer, 2026-11-15, watching her "run face
  -- first into some elites while her health is low": "let her avoid engaging
  -- elite monsters when a potion is still doing work"). What comes to her
  -- is cast at from where she stands, and stepped away from, as ever; a boss
  -- is not put off.
  self.shy=self.elite_fight and not target.boss and c.mending and c:mending(me) or false
  -- Dry among them (no cast in the pool and no potion she may drink) the
  -- staff is hers again, one of them at a time: see the melee candidate.
  -- Barred from it altogether, with the pack on her heels and nothing to
  -- cast, she ran to and fro before it for two minutes (the maintainer:
  -- "I'd rather melee with my staff"; "I can basically kill anything by
  -- playing defensively").
  -- Its minions, that is: the elite itself hits for many times its table
  -- (Corpsefire took a seventh of her life with each blow), and "he's too
  -- strong for that" (the maintainer, watching her club him).
  local spent=best~=nil and me.mana<best.skill.mana and (not c.spare_mana or c:spare_mana()==0)
  local melee_allowed=not has_spells or c.melee_ok
  -- A blow has to be walked to. What stands behind a fence she can see over
  -- is in sight and out of the staff's reach: 2.2 subtiles from a Fallen
  -- across a low wall in the Den she swung at it, and was walked nowhere,
  -- for 110 seconds (the maintainer saw it: "on the other side of a wall
  -- that didn't obscure sight").
  -- (On the collision as it is: with the margin paths keep from walls,
  -- every monster beside one was out of reach, and she left the Den's pack
  -- seven times in a row.)
  local afoot=true
  if target and melee_allowed then
    local asked,clear=pcall(map.line_clear,me.x,me.y,target.x,target.y,true)
    afoot=not asked or clear~=false
  end
  self.fenced=target and not afoot or false
  local melee=melee_allowed and afoot and (not company or spent and not elite(target))
  -- Staff fallback against an elite pack or across a fence has no legal
  -- swing. Use a cheaper shot already in range if no dose can pay for the
  -- main attack. Ordinary restock and voluntary rationing still take priority.
  if spent and c.melee_ok and not melee and affordable and supplies.mana()==0
    and not (c.mana_coming and c:mana_coming(me)) then best=affordable end
  -- Stance is shared by every candidate: a dry or weaponless caster closes to
  -- contact, a caster with mana closes to where its volley connects.
  local weapon=melee and game.attack_damage and game.attack_damage()
  local weapon_damage=weapon and (weapon.min+weapon.max)/2 or 1
  weapon_damage=weapon_damage*(target and value.through(value.resist(target,'physical')) or 1)
  local swing=target and math.min(weapon_damage,math.max(target_life,1)) or weapon_damage
  -- Mana is rationed (the maintainer, on how runners clear the Den: "they
  -- just ration their mana and melee enemies that could reliably be killed
  -- with melee instead of forcing use of spells for every single one", and
  -- later: "use melee more often unless we're sure charged bolt can hit
  -- multiple monsters"). Where the campaign allows the staff it takes what
  -- dies in RATION.swings blows and will not hurt her much in that time,
  -- when a cast would not take a pack along with it; the pool is kept for
  -- packs and for what the staff cannot deal with. Cast at everything, a
  -- new character's pool was gone in ten casts and she fought half of every
  -- Den clear without it. It was rationed only with no mana potion in her
  -- belt; then the two or three she had went the way of the pool first.
  local blows=weapon_damage>0 and math.ceil(target_life/weapon_damage) or math.huge
  -- (Not where the campaign says the pool is for spending: `spend_at`.)
  local spending=c.spend_at and now()-c.spend_at<=1000
  -- What makes rationing possible at all is a mask; whether to ration where
  -- it is possible is the stance network's (lib/stance.lua: written from the
  -- RATION rule, so it decides as the rule did until a residual is trained).
  local can_ration=melee and c.melee_ok and has_spells and best~=nil and target and not target.boss and not spending or false
  local ration=can_ration and self.stance:decide{potions=supplies.mana(),pool=me.mana/math.max(me.max_mana,1),
    saving=c.save_mana and true or false,blows=blows,pack=pack,
    harm=value.dps(target)*blows*SWING_S/math.max(me.life,1)} or false
  local melee_stance=melee and (ration or not best or me.mana<best.skill.mana or swing/SWING_S>=best.rate)
  local range=melee_stance and MELEE_CONTACT or best and best.entry.range or c.build.range
  -- Close to where the whole volley connects; single missiles only need their range.
  local firing_range=melee_stance and MELEE_CLOSE or best and best.entry.spread or math.max(2.5,range-0.5)
  -- A fanned volley is cast at what comes at her from where it will not be
  -- upon her before the cast is made, if most of the volley lands from
  -- there: it walks into the bolts. A shooter stands off, and is closed with.
  -- (A shooter may come at her as well: the Afflicted and their kin shoot
  -- and strike, and the game's tables do not tell them from an archer. Closed
  -- with as "what stands off", they met her halfway.)
  local closing=target and math.min(CLOSING,KITE.pace_of(target)) or 0
  local fanned=not melee_stance and best and best.entry.spread or nil
  -- Not after casts that took nothing off it, though: then it is not walking
  -- into anything, and she closes to where the whole volley lands (the
  -- maintainer: "when I see that I'm missing with charged bolt I'll
  -- immediately reposition").
  if fanned and target and (c.misses or 0)<2 then
    -- As close as she can cast from and not be struck for it (the
    -- maintainer: "for charged bolt closer is always better for damage, so
    -- just balance damage against safety"; "as close as we can considering
    -- the melee range and travel speed of monsters"). What she can step
    -- away from must not be upon her before the cast is made: its reach and
    -- what it covers meanwhile (5.15 subtiles from a zombie, where it was
    -- 5.6). What keeps up with her will be upon her wherever she casts
    -- from: that is cast at as it comes, from where it walks into most of
    -- the volley, as before.
    local pace=KITE.pace_of(target)
    local keeps=KITE.keeps(pace)
    local seconds=best.timing or CAST_S
    firing_range=math.max(fanned,(1-keeps)*(KITE.contact+pace*(best.timing or KITE.strike))+keeps*(fanned/SURE+closing*seconds))
  end
  local shortage=ration or best and me.mana<best.skill.mana or false
  self.attack_mana=best and best.skill.mana or nil -- what the build's attack costs, for combat:dry
  -- How far she strikes from as she is, for combat:fight: a fanned volley from where it lands.
  self.reach=target and (fanned and fanned/SURE or range) or nil
  local sight=target and map.line_of_sight(me.x,me.y,target.x,target.y) or false
  local function landing_distance(d,walk_seconds,cast_seconds)
    if not walk_seconds then return d end
    return math.min(d,math.max(fanned,d-closing*(walk_seconds+cast_seconds)))
  end
  -- Best attack rate, observed spell duration, swing flag and mana per action.
  -- Evaluated at rest or after a walk, with sight assumed.
  local function offense(d,walk_seconds)
    local rate,timing,mana=0,nil,0
    if not shortage then
      for _,entry in ipairs(BOLTS) do
        local s=known[entry.name]
        if available(s,me) then
          local seconds=not global and cast_timing(s) or nil
          local landed=landing_distance(d,walk_seconds,seconds or CAST_S)
          if landed<=entry.range then
            local _,total=volley(entry,s,landed)
            local worth=total/(seconds or CAST_S)
            if worth>rate then rate,timing,mana=worth,seconds,s.mana end
          end
        end
      end
    end
    if melee and landing_distance(d,walk_seconds,CAST_S)<=MELEE_CONTACT and swing/SWING_S>rate then
      return swing/SWING_S,nil,true,0
    end
    return rate,timing,false,mana
  end
  -- Every candidate's damage rate is judged against the best one on offer,
  -- including what the leading attack would reach from its ideal distance.
  local best_rate=math.max(melee and swing/SWING_S or 0,best and not shortage and best.rate or 0)
  -- A global dodge can use the target for defensive spells. Only a fight
  -- can use an approach route or request a detour toward that target.
  local route_target
  if not global then route_target=target end
  local escape,approach,coordinate,checked_escape=self:routes(c,me,route_target,firing_range,heading,for_dispatch,reentry or pursuit or landing)
  local here=escape or approach or {}
  -- Staff work walks up to its target. The safe-spot search will not end a
  -- route beside a monster, which left a dry sorceress waiting six subtiles
  -- from a Fallen she could have clubbed: go straight at it instead.
  -- That holds whether or not the search found a spot of its own: the spot
  -- it finds is never beside the monster, and with one found and useless
  -- she stood three or four subtiles from her target with neither a swing
  -- nor a step on offer, more than half the time she was that near. The
  -- step is at least one subtile, which is the least a route may be.
  -- Only over ground she can walk, though. A missile's line of sight crosses
  -- what feet cannot: asked to step straight at a monster twenty subtiles
  -- off, the game refused every step for a minute, until the stall rule; and
  -- eleven subtiles from a shaman, while six Fallen took most of her life.
  if not global and target and melee_stance and c.melee_ok and sight and distance>MELEE_CONTACT then
    local k=math.max(1,distance-MELEE_CLOSE)/distance
    local x,y=me.x+(target.x-me.x)*k,me.y+(target.y-me.y)*k
    local asked,clear=pcall(map.line_clear,me.x,me.y,x,y)
    if not asked or clear then
      approach={found=true,x=x,y=y,path={{x=x,y=y}},danger_here=0,danger_there=0,missile_there=0,hazard_there=0}
    end
  end
  -- A lane counts for what its missile would take from us: a Fallen Shaman's
  -- fireball is not worth a step, an arrow volley that halves our life is.
  local lanes=c.missile_lanes or {}
  local lane_cost=missile_cost(c,me,lanes)
  local harm=1 -- danger without a known lane counts in full
  if not lane_cost and #lanes>0 then
    harm=0
    for _,lane in ipairs(lanes) do
      harm=math.max(harm,(lane.hit or me.life)/math.max(1,me.life)/MISSILE_LETHAL)
    end
    harm=math.min(1,harm)
  end
  local incoming=here.missile_here or 0
  local static=known['Static Field']
  local static_ok=available(static,me)
  local static_reach=static_ok and 5+static.level-1 or 0
  local floor=static_ok and (game.difficulty_info() or {}).static_field_min or 0
  local threats=threat_list(me,near,floor)
  local modelled,worst=KITE.touching(threats,me)
  local window=c.INTAKE_MS or 2000
  local at=now()
  if #lanes>0 or incoming>0 then self.missiles_at=at end
  -- What the class that presses hardest lands of what its table promises,
  -- stretch by stretch (value.observe): a stretch is the time since the last
  -- decision, and not one with missiles in the air, whose hits are not blows.
  local lost_total=c.lost_total or 0
  local stretch=math.min(500,at-(self.stood_at or at))
  local lost=lost_total-(self.lost_seen or lost_total)
  self.stood_at,self.lost_seen=at,lost_total
  if worst and worst.class_id and modelled>0 and stretch>0 and at-(self.missiles_at or -math.huge)>window then
    local rated=value.observe(worst.class_id,modelled*stretch/1000,lost,me.max_life)
    if rated then
      print(string.format('neural: class %d lands %.0f%% of its table damage',worst.class_id,rated*100))
    end
  end
  -- (What she loses is no longer set against what the tables say, to mark
  -- the threats here or their class as hitting harder: "there's no reason
  -- for a 'dynamic threat system' since monsters don't get stronger once
  -- they've spawned". See lib/value.)
  self.harder=1
  local exposed=lethality(threats,me,me.life)
  local chilled_exposure
  local function standing_exposure(chilled)
    if not chilled then return exposed end
    if not chilled_exposure then chilled_exposure=lethality(threats,me,me.life,true) end
    return chilled_exposure
  end
  -- Out of range, with the spot where the whole volley connects too dangerous
  -- to walk to, the leg on offer ends where the farthest bolts reach instead;
  -- closing in is a second step, taken or not once she can shoot. With only
  -- the close spot on offer and a pack beside it, a sorceress with full life
  -- and mana waited fifteen subtiles off until the stall rule left the game,
  -- and the Den was cleared three times over.
  -- With a way out and a spell in hand she kites (see KITE): what a spot
  -- costs is what a strike from it costs. Cornered, with a boss, or at
  -- staff work, it is what standing there costs, as before.
  -- (A boss she can leave behind is kited like the rest: `shed` below.)
  local shed=target and target.boss and KITE.keeps(KITE.pace_of(target))<1 or false
  local kiting=not global and target and (not target.boss or shed) and (not melee_stance or company) and best~=nil
    and route_legal(c,me,escape) or false
  local function risk(at,lead,chilled)
    if not kiting then
      if at==me then return standing_exposure(chilled) end
      return lethality(threats,at,me.life,chilled)
    end
    local share=strike(threats,at,lead or 0,chilled)/math.max(1,me.life)
    return share/(1+share)
  end
  local function walk(spot) return world.distance(me,spot)/KITE.pace end
  local flanked=kiting and free_arc(threats,me,KITE.slight(me))<KITE.arc
  -- A blow at one of an elite's company is charged what all of them take
  -- while the staff kills it, not what they take during one swing: one or
  -- two that hit lightly are stood up to, a crowd is stepped away from.
  local kill_lead=company and math.max(0,math.min(blows,STAFF_BLOWS)*SWING_S-KITE.strike) or 0
  if not global and target and not melee_stance and best and best.entry.spread and distance>range
    and approach and approach.found and risk(approach,walk(approach))>=FAR_LETHAL then
    approach=self:far_approach(c,me,target,math.max(2.5,range-0.5),heading)
  end
  -- Two kinds of fight are settled where we stand rather than kited.
  -- A duel: an act boss must die, cannot be shed and has more life than any
  -- kite is worth. And staff work: out of mana where the campaign allows
  -- swinging, waiting for mana costs more time than clubbing what dies in a
  -- few blows and hurts little (ninety seconds in the Den went to 305
  -- escapes and 224 waits against ten swings).
  -- (Andariel moves at 9.4 subtiles a second against her 14.1: she can be
  -- shed, and is kited, not duelled. The maintainer, 2026-11-15: "she's
  -- mostly standing and trying to fight her which a sorceress mostly can't
  -- handle, she needs to kite and dodge missiles if possible"; a day
  -- earlier, "she should never be that close to andariel to get hit by
  -- her". The duel was written when Andariel was taken to outrun her.)
  local duel=not global and target and target.boss and not shed or false
  local staff=not global and target and melee_stance and c.melee_ok and not company or false
  -- A duel may cost the life we have plus part of the healing in hand, and
  -- the mana we hold plus what the potions carried restore. So may staff
  -- work. It was paid for in life alone, to save the gold potions cost;
  -- then, in the Den with her mana gone and her life at 56%, she stood off
  -- the last monsters for ten minutes with three healing potions in her
  -- belt, neither drinking (a potion heals more than she lacked) nor going
  -- in. Ten minutes cost more than the potions.
  local budget=math.max(1,me.life+math.min(supplies.life_points(me),POTION_BUDGET*me.max_life))
  local mana_bank=me.mana+supplies.mana_points(me)
  -- Share of that budget left once the threats in reach are dead, fighting
  -- from `at` with the target `d` away: every melee monster in reach arrives,
  -- each action uses the better damage of Static Field and the leading attack.
  -- The existing action and mana limits still apply. Also returns
  -- the mana the fight takes.
  --
  -- Against packs with spells in hand this plan and the strike below were
  -- tried and withdrawn: every one of eighteen sudden losses of life in a
  -- run followed an attack they had allowed at an exposure of 0.3 or more.
  local function outlast(at,d)
    if not (duel or staff) then return 0,0 end
    local rate,pool,in_static=0,0,0
    for _,t in ipairs(threats) do
      local reach=world.distance(at,t)
      if t.ranged or reach<MELEE_REACH then
        rate=rate+t.dps*(t.stands_off and RANGED_SHARE or 1) -- what also strikes arrives like the rest
        pool=pool+t.life
        if static_ok and static_in_range(at,t,static_reach) then in_static=in_static+t.static end
      end
    end
    if rate<=0 then return 1,0 end
    local offense_rate,timing,staff_hit,hit_mana=offense(d)
    local whole_swing=staff_hit and c.build.whole_staff_swings
    local seconds=whole_swing and SWING_S or timing or CAST_S
    local damage=whole_swing and swing or offense_rate*seconds
    local actions,timing_delta,need=0,0,0
    while pool>1 do
      local field=in_static*STATIC_SHARE
      local hit=math.min(damage,pool)
      if math.max(field,hit)<=0 or actions>=(staff and STAFF_BLOWS or CLEAR_CASTS) then return 0,0 end
      if field>hit then
        need=need+static.mana
        in_static,pool=in_static-field,pool-field
        timing_delta=timing_delta+((cast_timing(static) or CAST_S)-CAST_S)
      else
        need=need+hit_mana
        in_static,pool=in_static*(1-hit/pool),pool-hit
        timing_delta=timing_delta+(seconds-CAST_S)
      end
      actions=actions+1
    end
    if need>mana_bank then return 0,0 end
    -- The same sequence now supplies damage, elapsed time and mana spent.
    local loss=rate*(actions*CAST_S+timing_delta)*CLEAR_SLACK
    local remaining=clip(1-loss/budget)
    return remaining,need,remaining>0 and loss>=math.max(1,me.life)
  end
  local stay,stay_mana,stay_needs_heal=outlast(me,distance)
  self.stay,self.stay_mana,self.stay_budget=stay,stay_mana,budget
  local target_chill=target and distance<=NOVA_REACH and can_chill(target) and sight or false
  local priority=target and (elite(target) or value.is_resurrector(target)) and 1 or 0
  local actions={}
  local function describe(a)
    if a.spot then
      a.seconds=a.spot.travel_seconds
      if not a.seconds then
        local previous=me
        a.seconds=0
        for _,point in ipairs(a.spot.path) do
          a.seconds=a.seconds+world.distance(previous,point)/KITE.pace
          previous=point
        end
      end
      -- A move keeps the damage we can deal from its end for the rest of the horizon.
      -- An approach still short of range is the first leg of a longer walk.
      local from=target and world.distance(a.spot,target) or 0
      local beyond=a.name=='approach' and math.max(0,from-range) or 0
      -- What comes at her goes on coming while she walks and casts.
      local landed=from-beyond
      -- (Never farther than the spot itself: a step up beside it ends there.)
      local walking=fanned and closing>0 and landed<=range and (kiting or a.name=='approach') and a.seconds or nil
      a.rate=0
      if target and not global then
        local rate,timing=offense(landed,walking)
        a.rate=rate*math.max(0,HORIZON-a.seconds-beyond/KITE.pace)/HORIZON
        a.cast_timing=timing
      end
      -- (A step taken for where the volley lands is worth what lands from there.)
      if a.aim then
        a.cast_timing=cast_timing(known['Charged Bolt']) -- the only walking volley with modeled paths
        a.rate=a.aim/(a.cast_timing or CAST_S)*math.max(0,HORIZON-a.seconds)/HORIZON
      end
      -- Out of range, an approach that still ends short closes part of the gap;
      -- within range its worth is the damage rate at its end (tempo).
      local gap=target and distance-range or 0
      if a.name=='approach' and gap>0 then
        a.progress=(gap-math.max(0,world.distance(a.spot,target)-range))/gap
      end
    else
      a.rate=a.damage and a.damage/a.seconds or 0
    end
    a.family=a.family or a.name
    return a
  end
  local function add(a)
    describe(a)
    best_rate=math.max(best_rate,a.rate)
    actions[#actions+1]=a
  end
  if not global and target then
    -- The healing-volley trial counts only approaches the controller can take.
    local closer=not (self.shy and c.build.healing_volley) and now()>=(c.escape_retry_until or 0) and route_legal(c,me,approach)
      and world.distance(approach,target)<distance-0.5 and risk(approach,walk(approach))<FAR_LETHAL
    -- A step to where the volley lands (see AIM), once begun, is finished:
    -- until she is there, or it has taken too long, the volley waits.
    local goal=self.aim_goal
    if goal and (goal.target~=target.id or now()>goal.due
      or (math.floor(me.x)==math.floor(goal.x) and math.floor(me.y)==math.floor(goal.y))) then
      self.aim_goal,goal,self.aimed=nil,nil,now()
    end
    -- A step away, once begun, is finished before she attacks again. Each
    -- cast roots her for half a second: choosing the step, then a cast, then
    -- the step, tick about, she stood 2.2 to 4.4 subtiles from one of
    -- Corpsefire's zombies and went from 87% of her life to a chicken in
    -- seven seconds, with a full pool.
    -- (While there is a way out to finish it by: with none, she attacks.)
    local away=self.away
    if away and (now()>=away.due or world.distance(me,away)<1 or not route_legal(c,me,escape)) then
      self.away,away=nil,nil
    end
    -- Keep the current mana plan, including any decision to save the dose.
    local here_hits,here_worth
    for _,entry in ipairs(BOLTS) do
      local s=known[entry.name]
      local ready=available(s,me) and not shortage and sight
      local early
      if ready and for_dispatch and c.build.early_fire_bolt and s.id==36 and distance>entry.range and not away
        and (not deadline or charon.wall()<deadline) then early=early_fire(c,me,target,charon.frame(),entry.range) end
      local clear
      if ready and for_dispatch and not global and c.build.clear_fire_bolt and s.id==36
        and distance>entry.range and not away and not early and (not deadline or charon.wall()<deadline) then
        clear=clear_fire(c,me,target,distance,self.fired_lane)
      end
      if ready and (distance<=entry.range or early or clear) then
        local seconds=early and early.lock/25 or cast_timing(s) or CAST_S
        -- A monster keeps coming while the cast completes.
        local meets=entry.spread
          and math.max(entry.spread,distance-closing*seconds) or distance
        -- (What lands is reckoned from where she casts: the measured share
        -- is by that distance, whatever the target did meanwhile.)
        local on_target,total,hits,beside=volley(entry,s,distance,miss,me)
        if hits then
          -- Worked out: a volley that puts nothing on anything is not cast.
          if hits+beside<0.5 then total=0 end
          here_hits,here_worth=hits+beside,total
        else
          -- The share that reaches the nearest monster in the fan (see SURE);
          -- what the bolts that do arrive would kill is shot where it stands.
          if entry.spread and closer and on_target<target_life
            and entry.spread/math.max(0.1,math.min(meets,pack_near))<SURE-1e-6 then total=0 end
          -- Nor at one monster from where next to none of it lands, step or
          -- no step. (At a pack it lands on something: see `connect`.)
          if entry.spread and pack==0 and on_target<target_life
            and landing_share(entry,distance)<LANDING.worth then total=0 end
        end
        if (goal and entry.walks) or away then total=0 end
        if total>0 then
          add{name=entry.name,family='bolt',skill=s,damage=total,target_damage=on_target,seconds=seconds,attack=true,earlyfire=early,clearfire=clear}
          if early and now()-(self.earlyfire_at or -1000)>=1000 then
            self.earlyfire_at=now()
            print(string.format('earlyfire: candidate boss=%d range=%.2f marker_range=%.2f marker=%d lock=%d',
              target.id,early.distance,early.at_marker,early.release,early.lock))
          end
        end
      end
    end
    -- The step to where the volley lands: see AIM. Not while the last such
    -- step is still to be cast from.
    if goal and self.shy then
      self.aim_goal,goal=nil,nil
    end
    if goal then
      add{name='aim',family='move',spot=goal,aim=goal.worth}
    elseif best and best.entry.walks and not melee_stance and not shortage and available(best.skill,me) and not self.shy
      and distance<=AIM.reach+AIM.step and not (self.aimed and now()-self.aimed<AIM.hold_ms) then
      local per=bolt_damage(best.skill)*AIM.trust
      local function worth(on_target,on_others)
        return math.min(on_target*per,target_life)+math.min(on_others*per,pack_life)
      end
      local count=best.entry.count(best.skill.level)
      local least=(here_worth or 0)+AIM.gain*per-1e-6
      -- (Not into the reach of what she is kiting, by choice.)
      local spot=least<count*per and self:aim_spot(c,me,target,
        function(spot) return aimed(best.entry,best.skill,spot) end,worth,least,
        function(spot,seconds) return risk(spot,seconds)<FAR_LETHAL end,
        kiting and KITE.contact or nil)
      if spot then
        add{name='aim',family='move',spot=spot,aim=spot.worth}
      end
    end
    -- Up beside it: a volley cast from the next subtile lands nearly whole,
    -- twice what lands from three (LANDING). The maintainer, 2026-11-15, of
    -- a run of their own to the Tower: "I never kited anything once"; "get
    -- right up in everything's face and kept them chilled and then got the
    -- highest dps I could"; "I was always trying to stay in a state of dps,
    -- instead of trying to dodge things"; and of shooters, "I basically
    -- always bum rushed them and did max dps so they barely had a chance to
    -- attack". No rule decides it: the step is one more candidate, worth the
    -- damage that lands from its end and charged what standing there costs
    -- ("make the math do this, not a hard rule. For example the smith is not
    -- a dude we can casually face tank"), a Lightning Enchanted elite's
    -- answer to her casts included. The build's `face` switches it on.
    local shut=self.close_shut and self.close_shut[target.id]
    if shut and now()>=shut then self.close_shut[target.id],shut=nil,nil end
    if c.build.face and fanned and best and not shortage and not away and not goal and sight and not shut and not self.shy
      and distance>LANDING.point and distance<=range and available(best.skill,me)
      and now()>=(c.escape_retry_until or 0) then
      local dx,dy=me.x-target.x,me.y-target.y
      local sx=dx>0.5 and 1 or dx<-0.5 and -1 or 0
      local sy=dy>0.5 and 1 or dy<-0.5 and -1 or 0
      if sx~=0 or sy~=0 then
        local x,y=math.floor(target.x)+0.5+sx,math.floor(target.y)+0.5+sy
        local legal=not self.coordinate_footprint or (x>=0 and x<=65535 and y>=0 and y<=65535)
        local shortened=false
        if legal and self.coordinate_footprint and map.coordinate_endpoint_clear then
          local clear,px,py=map.coordinate_endpoint_clear(x,y,true)
          if clear==false then
            -- Use the center of the checked cell for both pricing and dispatch.
            legal=false
            if px and (px~=math.floor(me.x) or py~=math.floor(me.y)) then
              local at={x=px+0.5,y=py+0.5}
              if world.distance(at,target)<distance and map.line_of_sight(at.x,at.y,target.x,target.y) then
                x,y,legal,shortened=at.x,at.y,true,true
              end
            end
          end
        end
        if legal and not shortened then
          local asked,clear=pcall(map.line_clear,me.x,me.y,x,y)
          legal=(not asked or clear) and world.distance(me,{x=x,y=y})>=1
        end
        if legal then
          local missile_there=0
          if c.build.close_missile_exposure and #lanes>0 and not lane_cost then
            missile_there=map.missile_exposure(lanes,x,y)
          end
          add{name='close',family='move',close_prefix=shortened,spot={found=true,x=x,y=y,path={{x=x,y=y}},
            danger_here=0,danger_there=0,missile_there=missile_there,hazard_there=0}}
        end
      end
    end
    if melee and distance<=MELEE_CONTACT and sight and not away then
      -- Use the existing character-screen binding; old hosts conservatively use one damage.
      if weapon_damage>0 then
        add{name='melee',damage=swing,target_damage=swing,seconds=SWING_S,attack=true,melee=true}
      end
      local skill=c.build.melee_skill and known[c.build.melee_skill]
      if available(skill,me) then
        -- Conservative: the skill API supplies flat components, not Bash's full weapon multiplier.
        local damage=math.min(weapon_damage+value.cast_damage(skill,target),math.max(target_life,1))
        if damage>0 then
          add{name=c.build.melee_skill,skill=skill,damage=damage,target_damage=damage,seconds=SWING_S,attack=true,melee=true}
        end
      end
    end
    -- (A boss left for last, c.boss_last, is not in what Static Field is
    -- reckoned on until she is alone: the maintainer, 2026-11-15, "we want
    -- to exclude her from static field calculations until she's alone". She
    -- is still struck by it. Counted, a quarter of Andariel's thousand life
    -- outweighed everything: eleven casts "at" a minion as far as 37
    -- subtiles off took 72% of her life from two to seven subtiles, inside
    -- her reach, with her company still about, and the sorceress died there.
    -- Left out of every reckoning, as it stood for an hour, was "too far".)
    if static_ok and not away then
      local total,target_damage=0,0
      local lead=c.build.lead_field or c.build.time_boss_attacks and me.difficulty==0 and me.area==37
        and target and target.class_id==156
      local entry=lead and for_dispatch and target.id~=c.boss_last
        and (not deadline or charon.wall()<deadline) and field_entry(me,target,static_reach,charon.frame())
      for _,u in ipairs(near) do
        if (static_in_range(me,u,static_reach) or entry and u.id==target.id)
          and (u.id~=c.boss_last or u.id==target.id) then
          local full=value.life(u)
          local hp=full*(u.life_percent or 100)/100
          local damage=math.min(hp*STATIC_SHARE,math.max(0,hp-full*floor/100))*value.through(value.resist(u,'lightning'))
          total=total+damage
          if u.id==target.id then target_damage=damage end
        end
      end
      if total>0 then
        add{name='Static Field',skill=static,damage=total,target_damage=target_damage,
          seconds=cast_timing(static) or CAST_S,attack=true,self_cast=true,reach=static_reach,entry=entry}
      end
    end
    -- Nova: a ring of lightning around her, on everything within its reach
    -- (taken to be Frost Nova's; not measured yet). It is cast when it buys
    -- more damage for the mana than any other spell on offer from here (the
    -- maintainer, 2026-11-15: "add handling for casting nova when it's more
    -- mana efficient than the other options"; Maxroll, whose build takes it
    -- from level 12: "Don't use it at Level 12, it has a terrible Mana per
    -- cast efficiency"). At level 1 that is 15 mana for about ten a monster:
    -- a pack around her, never one monster.
    local ring=known['Nova']
    if available(ring,me) and not away then
      local total,target_damage=0,0
      for _,u in ipairs(near) do
        if world.distance(me,u)<=NOVA_REACH then
          local hit=math.min(value.cast_damage(ring,u),value.life(u)*(u.life_percent or 100)/100)
          total=total+hit
          if u.id==target.id then target_damage=hit end
        end
      end
      local thrift=0
      for _,a in ipairs(actions) do
        if a.attack and not a.melee and a.skill and (a.skill.mana or 0)>0 then
          thrift=math.max(thrift,(a.damage or 0)/a.skill.mana)
        end
      end
      if total>0 and total/math.max(1,ring.mana)>thrift then
        add{name='Nova',skill=ring,damage=total,target_damage=target_damage,
          seconds=cast_timing(ring) or CAST_S,attack=true,self_cast=true}
      end
    end
  end
  local nova=known['Frost Nova']
  if available(nova,me) and now()-self.nova_at>=NOVA_MS then
    local chill,close_chill,elite_chill,damage,target_damage=0,0,false,0,0
    for _,u in ipairs(near) do
      if world.distance(me,u)<=NOVA_REACH then
        local hit=math.min(value.cast_damage(nova,u),value.life(u)*(u.life_percent or 100)/100)
        damage=damage+hit
        if target and u.id==target.id then target_damage=hit end
        -- (On her way, only what could catch her: the maintainer, 2026-11-15,
        -- "during travel it should likely only be used if they're faster than
        -- her walking speed, otherwise they have zero chance of catching her".)
        if can_chill(u) and (not global or KITE.pace_of(u)>KITE.walk) then
          chill=chill+1; elite_chill=elite_chill or elite(u)
          if world.distance(me,u)<=CLOSE then close_chill=close_chill+1 end
        end
      end
    end
    local defensive=elite_chill or chill>=3 or close_chill>=2 or (me.life<me.max_life*0.7 and close_chill>0)
    -- In a fight it is on offer whenever there is something in reach to
    -- chill: what it spares her is in its row (`relief`), and that decides
    -- ("if we're deciding to fight we need to chill any time it would open
    -- up dps windows by reducing attack speeds of the monsters... it lowers
    -- the 'threat' enough that I can just stand and dps and kill them before
    -- they do much damage to me"). Until then it was offered to set up a
    -- step away, or among three and more.
    local spares=not global and chill>0
    if target_chill or defensive or spares then
      add{name='Frost Nova',skill=nova,damage=damage,target_damage=target_damage,seconds=cast_timing(nova) or CAST_S,attack=true,
        self_cast=true,nova=true,kite_only=not (defensive or spares),reach=NOVA_REACH}
    end
  end
  local field_eligible
  if now()>=(c.escape_retry_until or 0) then
    local dodging=incoming>0.25 and escape and escape.found and incoming-(escape.missile_there or 0)>=0.25
    local relevant=dodging or not global and exposed>=ESCAPE_EXPOSURE
    field_eligible=self.escape_field and for_dispatch and not global and target and escape and escape.found
    if relevant and route_legal(c,me,escape) and ((escape.danger_here or 0)-(escape.danger_there or 0)>0.05) then
      add{name='escape',family='move',spot=escape,coordinate=coordinate}
    end
    if kiting and (fanned or company) and (flanked or risk(me,0)>=KITE.matter) then
      local spot=self:kite_spot(c,me,target,threats,fanned and range or MELEE_REACH+KITE.step)
      if spot then add{name='kite',family='move',spot=spot,away=true} end
    end
    -- (Not while a step away is being made: that is finished first. Nor
    -- toward an elite or its company while a healing potion is still at work
    -- in her: `shy` below.)
    if not global and target and not self.away and not self.shy and route_legal(c,me,approach) then
      -- Closer by a real step, or the step that brings an out-of-reach target into reach.
      local ends=world.distance(approach,target)
      local useful=ends<distance-0.5 or distance>range and ends<=range
        or (c.misses or 0)>=3 and world.distance(me,approach)>=4
      if useful then add{name='approach',family='move',spot=approach} end
    end
  end
  -- What shoots does not come to her. With a spell in hand, nothing to cast
  -- from where she stands and a walk up on offer, standing there is not a
  -- choice: she closes (the maintainer: "she should never wait to regen
  -- anything"; of shooters, "I'll dodge and advance on them at the same
  -- time, and then when I'm close enough to kill with my spells, that's
  -- when I commit"). Blood Raven at level 5, the first run with the quest
  -- there: marked three times as dangerous after one lost fight, the walk
  -- up scored below waiting every time, and she stood nine subtiles off
  -- with a full pool for eleven minutes, three trips to town and 800 gold.
  local stand=true
  if target and (target.ranged or value.shooter(target)) and has_spells and not shortage then
    local walk_up,attack=false,false
    for _,a in ipairs(actions) do
      if a.name=='approach' then walk_up=true elseif a.attack then attack=true end
    end
    stand=not walk_up or attack
  end
  if stand then add{name='wait'} end
  -- They are coming round her and there is a way out through what is open:
  -- she takes it before she casts again (the maintainer: "we back off to
  -- prevent being surrounded, not in response to it; if we're surrounded,
  -- it's too late"; watching her in the Barracks at six players: "I've seen
  -- her let enemies get too close and they cut off her escape routes").
  -- Charged in full for staying, a cast still outscored the step until a
  -- third of her life was at stake: among seven Devilkin she cast Static
  -- Field, Frost Nova, Static Field and a volley from three subtiles, and by
  -- then no step was open. Frost Nova stays on offer: what is chilled is
  -- slow enough to leave.
  if flanked then
    local out=false
    for _,a in ipairs(actions) do out=out or a.name=='kite' end
    if out then
      local kept={}
      for _,a in ipairs(actions) do
        if not a.attack or a.nova then kept[#kept+1]=a end
      end
      actions=kept
    end
  end
  -- The trade decides where she casts from (see neural:trade): with a
  -- better spot she goes to it, and the cast waits; on the best of them she
  -- casts, and the walk nearer and the step back are not offered. Leaving
  -- is still the policy's to choose from a missile's lane, and from a fight
  -- the trade does not reckon she has the life and mana for (`won`); Frost
  -- Nova and waiting stay with it as well.
  local traded=c.build.trade and not global and target and not target.boss and not melee_stance and not staff
    and best and not shortage and self:trade(c,me,target,near,best,range) or nil
  if traded and traded.traded then
    local go=traded.found and route_legal(c,me,traded)
    if go or (traded.dealt_here or 0)>0 then
      if traded.won and incoming<=0.25 then field_eligible=false end
      local kept={}
      for _,a in ipairs(actions) do
        local move=a.name=='approach' or a.name=='kite' or a.name=='aim' or a.name=='close'
          or a.name=='escape' and traded.won and incoming<=0.25
        if a.name~='wait' and not move and not (go and a.attack and not a.nova) then kept[#kept+1]=a end
      end
      actions=kept
      if go then add{name='trade',family='move',spot=traded,away=true} end
      add{name='wait'}
    end
  end
  -- The most damage a point of mana buys: the leading volley from its
  -- distance, Static Field on the target once in reach, or what is on offer now.
  local frugal=best and not shortage and best.total/math.max(1,best.skill.mana) or 0
  if static_ok and target then
    local full=value.life(target)
    frugal=math.max(frugal,math.min(reported_life*STATIC_SHARE,math.max(0,reported_life-full*floor/100))
      *value.through(value.resist(target,'lightning'))/math.max(1,static.mana))
  end
  for _,a in ipairs(actions) do
    if a.skill and (a.skill.mana or 0)>0 then frugal=math.max(frugal,(a.damage or 0)/a.skill.mana) end
  end
  -- An attack is judged by the cheaper of two plans. Staying: the fight is
  -- finished here (outlast) under the full exposure window. Striking, with a
  -- way out: one cast, exposed for STRIKE_S, and then what leaving costs
  -- anyway. The step away is then owed: until it is taken, the next cast in
  -- danger counts in full again.
  if self.struck and (now()-self.struck>STRIKE_MS or exposed<STRIKE_CLEAR) then self.struck=nil end
  local way_out
  for _,a in ipairs(actions) do
    if a.name=='escape' then way_out=a.spot end
  end
  local leaving=way_out and pressure(threats,way_out)*EXPOSURE_S or 0
  local function strike_cost(chilled) -- share of our remaining life
    return (pressure(threats,me,chilled)*STRIKE_S+leaving)/math.max(1,me.life)
  end
  -- Staff work she can afford only with the healing in her belt begins
  -- with a potion (the maintainer's rule: "if she's kiting because of
  -- health, but otherwise would melee, she needs to drink a potion anyway
  -- so she can get back in the fight"). combat:drink reads the mark.
  if staff then
    for _,a in ipairs(actions) do
      if a.name=='melee' or a.name=='approach' then
        local needs_heal=stay_needs_heal
        if a.spot then
          local remaining,_,assisted=outlast(a.spot,world.distance(a.spot,target))
          a.staff_remaining,needs_heal=remaining,assisted
        end
        if needs_heal then c.heal_first=now() end
      end
    end
  end
  -- What she takes for striking a Lightning Enchanted elite, a second
  -- (value.answer): its bolts back for each hit, more of them the nearer
  -- she stands. An aimed attack strikes its target; what she casts around
  -- herself strikes whatever is in its reach; a step toward the target is
  -- charged what casting from its end will cost.
  local function answered(a)
    if not target then return 0 end
    local total=0
    for _,t in ipairs(threats) do
      if (t.burst or 0)>0 then
        local d=world.distance(a.spot or me,t)
        local strikes
        if a.spot then strikes=t.id==target.id and not a.away and a.name~='escape'
        elseif a.name=='Static Field' then strikes=static_in_range(me,t,static_reach) or a.entry and target.id==t.id
        elseif a.self_cast then strikes=d<=(a.reach or NOVA_REACH)
        else strikes=a.attack and t.id==target.id end
        if strikes then
          local seconds=a.spot and (a.cast_timing or CAST_S) or a.seconds
          total=total+t.burst/8*value.bolts_back(d)/math.max(seconds,value.LIGHTNING_BURST)
        end
      end
    end
    return total
  end
  -- A lethality with `dps` more taken over the same window.
  local function with(lethal,dps)
    if dps<=0 then return lethal end
    local share=lethal/math.max(1e-6,1-lethal)+dps*EXPOSURE_S/math.max(1,me.life)
    return share/(1+share)
  end
  local committed=duel and me.life>=DUEL_FLOOR*me.max_life
  local striking=duel and way_out and (committed or not self.struck) and (stay<=0 or 1-stay>strike_cost())
  self.strike=striking and exposed>=STRIKE_CLEAR
  local price
  local delivery=self.delivery
  if delivery and not global and target and delivery.frame==charon.frame()
    and (not self.forecast_deadline or charon.wall()<self.forecast_deadline)
    and (delivery.net or 0)>0 then
    local here_rate=pressure(threats,me)
    if #threats>0 and (here_rate>0 or not delivery.melee_only) then
      local pack_hp=0
      for _,t in ipairs(threats) do pack_hp=pack_hp+t.life end
      local standing_rate=offense(distance)
      price=function(a,features,at,held)
        at,held=at or a.spot or me,held or a.seconds or 0
        local rate=at==me and standing_rate or offense(world.distance(at,target))
        local left=math.max(0,pack_hp-(a.damage or 0))
        local seconds=math.min(HORIZON,held+(left<=0 and 0 or rate>0 and left/rate or HORIZON))
        local relative=1
        if delivery.melee_only and (at~=me or a.nova) then relative=pressure(threats,at,a.nova)/here_rate end
        delivery:price(self.scorer,features,seconds,held,relative)
      end
    end
  end
  local function row(a)
    local features=self.scorer:row{
      tempo=best_rate>0 and a.rate/best_rate or 0,
      finish=ratio(a.target_damage or 0,target_life),progress=a.progress or 0,
      lethality_after=with(a.spot and KITE.through(risk(a.spot,a.seconds),a.spot.loss_there)
        or a.attack and striking and strike_cost(a.nova)/(1+strike_cost(a.nova))
        or a.attack and flanked and standing_exposure(a.nova)
        or a.attack and risk(me,a.melee and kill_lead or 0,a.nova)
        or standing_exposure(a.nova),answered(a)),
      relief=a.nova and not global and math.max(0,exposed-standing_exposure(true)) or 0,
      outlast=(a.name=='wait' or a.attack and striking) and 0
        or a.staff_remaining or a.spot and outlast(a.spot,target and world.distance(a.spot,target) or 0) or stay,
      missile_after=lane_cost and lane_cost(a.spot) or (a.spot and (a.spot.missile_there or 0) or incoming)/2*harm,
      move=a.spot~=nil,time=a.seconds or 0,
      mana=ratio(me.mana,me.max_mana),mana_cost=ratio(a.skill and a.skill.mana or 0,me.max_mana),
      thrift=a.skill and (a.skill.mana or 0)>0 and frugal>0 and ratio((a.damage or 0)/a.skill.mana,frugal) or 1,
      nova=a.nova,target_chill=target_chill,wait=a.name=='wait',engaged=target~=nil and not global,
      continuity=self.last_family==a.family and self.last_target==(target and target.id),
      -- kite_intent stays 0 here; rank() raises it for the second pass.
      target_priority=(a.damage or a.name=='approach') and priority or 0}
    if price then price(a,features) end
    return features
  end
  local rows={}
  for i,a in ipairs(actions) do rows[i]=row(a) end
  -- The prefix has its own damage opportunity and exposure. Construct it only
  -- for an actual spell decision, after all incumbent candidates are scored.
  local option
  if field_eligible then
    option=function()
      local w=self:escape_field(c,me,escape)
      if not w or w.slack_seconds<0 or not route_legal(c,me,w.spot) then return end
      local a=describe{name='escape',family='move',spot=w.spot,witness=w}
      local ordinary=true
      for _,t in ipairs(threats) do
        if (t.burst or 0)>0 then ordinary=false; break end
      end
      return a,row(a),ordinary,price
    end
  end
  local preference=checked_escape and {leg=checked_escape,reentry=reentry,pursuit=pursuit,landing=landing}
  local pursuit_shot
  if for_dispatch and not global and c.build.wait_boss_pursuit and target and target.id==c.boss_spacing_id
    and target.class_id==156 and sight and not shortage and incoming==0 then
    local alone=true
    for _,u in ipairs(near) do if u.id~=target.id then alone=false; break end end
    if alone then
      for _,a in ipairs(actions) do if a.attack and not a.kite_only then alone=false; break end end
    end
    if alone then
      for _,entry in ipairs(BOLTS) do
        local skill=known[entry.name]
        if not entry.spread and distance>entry.range and available(skill,me) and value.cast_damage(skill,target)>0 then
          pursuit_shot={range=entry.range,seconds=math.min(CAST_S,cast_timing(skill) or CAST_S)}
          break
        end
      end
    end
  end
  local impact=lane_cost and lane_cost() or incoming/2*harm
  return actions,rows,shortage,has_spells and not best and not melee_allowed,exposed,option,impact,preference,pursuit_shot
end

function neural:rank(actions,rows)
  -- Ask the same model whether it wants to escape before rewarding chill setup.
  local baseline,indices={},{}
  for i,row in ipairs(rows) do
    self.scorer:set(row,'kite_intent',0)
    if not actions[i].kite_only then baseline[#baseline+1],indices[#indices+1]=row,i end
  end
  local selected,values=self.scorer:rank(baseline)
  local index,scores=indices[selected],{}
  for i,value in ipairs(values) do scores[indices[i]]=value end
  if actions[index].name=='escape' then
    for _,row in ipairs(rows) do self.scorer:set(row,'kite_intent',1) end
    index,scores=self.scorer:rank(rows)
  end
  return index,scores
end

local function forecast_summary(row,samples)
  if not row.supported then return tostring(row.reason) end
  if row.contact_count~=nil then return string.format('in_range=%d',row.contact_count) end
  if row.life_lower then return string.format('hp=[%.2f,%.2f] death=[%.5f,%.5f] events=%d',
    row.life_lower,row.life_upper,row.death_lower,row.death_upper,row.events) end
  return string.format('hp=%.2f deaths=%d/%d events=%d',row.mean_life,row.deaths,samples,row.events)
end

local function report_forecast(self,shadow,result)
  if result.supported then
    local geometry=result.scope=='conditional_pending_melee_geometry'
    local summary,omitted,schedule={},{},{}
    for reason,count in pairs(result.omitted) do omitted[#omitted+1]=reason..'='..count end
    table.sort(omitted)
    for _,event in ipairs(result.schedule) do
      schedule[#schedule+1]=string.format('%d@%d/%d',event.key,event.frame,event.mode)
    end
    for _,row in ipairs(result.candidates) do
      summary[#summary+1]=shadow.names[row.key]..':'..forecast_summary(row,result.samples)
    end
    if geometry then
      print(string.format('forecast: melee contact geometry, incomplete scope=%s game_id=%s frame=%d player_id=%d covered=%d/%d omitted={%s} schedule={%s} phase=from-client sources=stationary/alive target=current-player-retained speed=current-client-held baseline=%s total_ms=%.3f capture_ms=%.3f project_ms=%.3f [%s]',
        result.scope,tostring(shadow.game_id),result.frame,shadow.player_id,result.covered,result.total,
        table.concat(omitted,','),table.concat(schedule,','),shadow.baseline,result.elapsed_ms,result.capture_ms,
        result.project_ms,table.concat(summary,',')))
    else
      print(string.format('forecast: pending incoming only, incomplete game_id=%s frame=%d player_id=%d covered=%d/%d omitted={%s} schedule={%s} phase=client-aligned sources=stationary/alive target=current-player-retained speed=current-client-held chance=current-player-mode-held damage=class-base outgoing=omitted recovery=omitted baseline=%s total_ms=%.3f capture_ms=%.3f project_ms=%.3f risk_ms=%.3f [%s]',
        tostring(shadow.game_id),result.frame,shadow.player_id,result.covered,result.total,
        table.concat(omitted,','),table.concat(schedule,','),shadow.baseline,result.elapsed_ms,result.capture_ms,
        result.project_ms,result.risk_ms,table.concat(summary,',')))
    end
    local comparison=result.commitment
    if comparison and comparison.immediate and comparison.delayed
      and comparison.immediate.supported and comparison.delayed.supported then
      print(string.format('forecast: %s frame=%d cast=%s lock=%d immediate={%s} delayed={%s}',
        geometry and 'geometry escape commitment' or 'escape commitment',
        result.frame,shadow.names[comparison.cast],comparison.commit_frames,
        forecast_summary(comparison.immediate,result.samples),forecast_summary(comparison.delayed,result.samples)))
    end
    self.forecast_unavailable=nil
  else
    local reason=result.scope and (tostring(result.reason)..' scope='..result.scope) or result.reason
    if reason~=self.forecast_unavailable then
      self.forecast_unavailable=reason
      print('forecast: unavailable '..tostring(reason))
    end
  end
end

function neural:resolve_forecast()
  local shadow=self.pending_forecast
  self.pending_forecast=nil
  if not shadow then return end
  local result=shadow.ticket and forecast.resolve(shadow.ticket) or shadow.failure
  report_forecast(self,shadow,result)
  return result
end

-- Observation and ranking may update diagnostics, but never dispatch a request.
function neural:decide(c,me,target,global,heading)
  local decision={owner=self,combat=c,at=now(),frame=charon.frame and charon.frame(),player=me.id,area=me.area,
    player_type=me.type,player_class=me.class_id,player_name=me.name,
    target=target and target.id,target_type=target and target.type,target_class=target and target.class_id,
    target_area=target and target.area,global=global}
  if not global and c.target_progress and now()-c.target_progress>30000 then
    c.ignored[target.id],c.target_id=now()+30000,nil
    c.resting=false
    print('neural: skipping target after 30 seconds without damage '..tostring(target.id))
    return decision
  end
  -- Candidate searches may retire an accepted step; only execution commits that change.
  local away,goal,aimed=self.away,self.aim_goal,self.aimed
  local actions,rows,shortage,immune,exposed,option,incoming,preference,pursuit_shot=self:candidates(c,me,target,global,heading,true)
  decision.evaluated=true
  decision.away,decision.aim_goal,decision.aimed=self.away,self.aim_goal,self.aimed
  self.away,self.aim_goal,self.aimed=away,goal,aimed
  decision.strike=self.strike
  if not global then
    c.resting=shortage and not c.melee_ok
    c.attack_mana=self.attack_mana or c.attack_mana
    c.attack_reach=self.reach or c.attack_reach
    -- A fight with an elite or its company: what the last potions are kept for (combat:spare_mana).
    if self.elite_fight then c.elite_at=now() end
    -- The projection of the fight in hand, for the survival rules and the potions.
    local budget=self.stay_budget
    c.fight_projection=target and self.stay>0 and {
      at=decision.at,game_id=charon.game_id and charon.game_id(),area=me.area,
      player=me.id,player_name=me.name,player_class=me.class_id,life=me.life,max_life=me.max_life,
      target=target.id,target_class=target.class_id,target_area=target.area,
      budget=budget,loss=(1-self.stay)*budget,
    } or nil
    c.mana_need=c.fight_projection and self.stay_mana or nil
  end
  if immune and not global then
    c.ignored[target.id],c.target_id=now()+30000,nil
    print('neural: skipping immune target '..tostring(target.id))
    return decision
  end
  -- Behind a fence with no cast to send over it: not a fight she is in. It
  -- is left for a while, for what she can reach.
  if not global and self.fenced and shortage and (not self.attack_mana or me.mana<self.attack_mana) then
    c.ignored[target.id],c.target_id=now()+10000,nil
    print('neural: leaving target '..tostring(target.id)..', which she cannot walk to and has no cast for')
    return decision
  end
  local index,scores=self:rank(actions,rows,c,me,target,global,option)
  if c.build.price_cast_exposure and not global and target and me.area==37 then
    index=self:avoid_impact(c,me,actions,rows,scores,index)
  end
  local a=assert(actions[index],'policy.rank returned an invalid candidate')
  decision.action=a
  if pursuit_shot and (a.name=='approach' or a.name=='close') and a.spot and a.spot~=self.detour_spot
    and (not self.detour_request or a.spot~=self.detour_request.spot) then decision.pursuit_shot=pursuit_shot end
  if preference and a.attack and a.skill and not a.melee then
    local leg=preference.leg
    if leg.risk_there<leg.risk_here and (preference.reentry or spacing_escape(me,preference.pursuit,a,leg)
      or preference.landing and farther_from(me,leg,preference.landing))
      and route_legal(c,me,leg) then decision.escape_preference=preference end
  end
  if a.spot and (a.coordinate or a.spot.travel_seconds~=nil) then
    decision.native_frame=coordinate_frame(decision.frame)
    decision.game_id=charon.game_id and charon.game_id()
  end
  -- Sampling the diagnostic model is bounded independently of the action cadence.
  if now()-(self.forecast_at or -1000)>=1000 then
    self.forecast_at=now()
    local cast,escape
    for i,action in ipairs(actions) do
      if action.name=='escape' and action.spot and action.spot.travel_seconds then escape=i end
      if action.attack and action.skill and not action.melee and scores[i]
        and (not cast or scores[i]>scores[cast]) then cast=i end
    end
    local first_actions=cast and escape and {cast=cast,escape=escape} or nil
    local monsters=c.monsters and c:monsters() or {}
    local bench_get=self.deferred_forecast and store and store.get
    local admission_trace=bench_get and bench_get('bench.forecast_admission_trace')==true
    local melee_geometry=bench_get and bench_get('bench.forecast_melee_geometry')==true
    local allowance=self.forecast_deadline and math.max(0,self.forecast_deadline-charon.wall())
    local shadow={game_id=charon.game_id and charon.game_id() or 0,player_id=me.id,baseline=a.name,names={}}
    for i,action in ipairs(actions) do shadow.names[i]=action.name end
    if self.deferred_forecast then
      shadow.ticket,shadow.failure,self.forecast_admission=forecast.prepare(
        me,monsters,actions,KITE.pace,first_actions,nil,allowance,admission_trace,melee_geometry)
      decision.shadow_forecast=shadow
    else
      decision.forecast=forecast.evaluate(me,monsters,actions,KITE.pace,first_actions,nil,allowance)
      report_forecast(self,shadow,decision.forecast)
    end
  end
  -- Out of mana with no blow she will strike (see combat:stuck): her last
  -- potions are for now, whatever they were kept for, and with none the
  -- campaign is told how long this has lasted.
  if not global and target then
    local cost=self.attack_mana
    local blocked=cost and me.mana<cost and not (a.attack or a.name=='approach')
    c.reserve_open=blocked or nil
    c:report_stuck(blocked and supplies.mana()==0 and not (c.mana_coming and c:mana_coming(me)))
  end
  -- The last choice, for the campaign's report of a stand (act1 `idle:` lines).
  self.last_pick={name=a.name,global=global or nil,target=target and target.id,frame=charon.frame and charon.frame()}
  -- The travel-time missile check has nothing to report while it only waits.
  if (self.logged~=a.name or now()-(self.logged_at or 0)>=1000) and not (global and a.name=='wait') then
    local summary={}
    for i,candidate in ipairs(actions) do
      summary[#summary+1]=candidate.name..'='..(scores[i] and string.format('%.2f',scores[i]) or 'kite setup only')
      -- A move turned down flat says why: how long the walk, what waits at its end.
      if candidate.spot and scores[i] and scores[i]<=-5 then
        summary[#summary]=summary[#summary]..string.format('{%.1fs lethal %.2f missile %.2f%s}',candidate.seconds or 0,
          self.scorer:get(rows[i],'lethality_after'),self.scorer:get(rows[i],'missile_after'),
          (candidate.spot.loss_there or 0)>=0.005 and string.format(' walk %.2f',candidate.spot.loss_there) or '')
      end
    end
    -- (The target's own life, as the client shows it, and what it heals in a second: to see what a cast took off it.)
    local of=target and string.format(' target of %.0f%s at %d%% +%.2f/s',value.life(target),
      elite(target) and ' elite' or target.minion and ' minion' or '',target.life_percent or 100,value.regen(target)) or ''
    print(string.format('neural %s: %s target=%s at %.1f life=%.2f mana=%.2f exposed=%.2f%s outlast=%.2f incoming=%.2f [%s]%s',
      self.version,a.name,tostring(target and target.id),target and world.distance(me,target) or -1,
      ratio(me.life,me.max_life),self.scorer:get(rows[index],'mana'),exposed,
      (self.harder or 1)>1 and string.format(' (x%.1f measured)',self.harder) or '',self.stay or 0,
      incoming,table.concat(summary,','),of))
    self.logged,self.logged_at=a.name,now()
  end
  if a.name=='wait' then
    -- (Waiting on mana is no failure to reach it; with the staff allowed she is not waiting on mana.)
    if not global and (not shortage or c.melee_ok) then
      local away=world.distance(me,target)
      if self.wait_target~=target.id or not self.wait_at then
        self.wait_target,self.wait_at,self.wait_from=target.id,now(),away
      end
      if now()-self.wait_at>5000 then
        c.ignored[target.id],c.target_id=now()+30000,nil
        -- From beyond her reach: see combat:usable.
        c.unreached=c.unreached or {}
        c.unreached[target.id]=world.distance(me,target)>c.build.range or nil
      end
    end
    return decision
  end
  return decision
end

local function checked_leg_current(c,me,spot,native_frame)
  local fresh=map.evaluate_safe_leg(spot.options,spot.path)
  local endpoint=c.tactical_leg(me,spot.path)
  return fresh and fresh.x==spot.x and fresh.y==spot.y and fresh.capture_frame==native_frame
    and fresh.game_id==spot.game_id and fresh.game_id==charon.game_id() and fresh.player_id==me.id and fresh.area==me.area
    and fresh.anchor_x==spot.anchor_x and fresh.anchor_y==spot.anchor_y
    and fresh.anchor_x==math.floor(me.x) and fresh.anchor_y==math.floor(me.y)
    and endpoint and endpoint.x==fresh.x and endpoint.y==fresh.y
    and (spot.map_revision==nil or fresh.map_revision==spot.map_revision)
    and (not spot.options.coordinate_footprint or fresh.coordinate_footprint)
    and fresh.risk_there<fresh.risk_here
end

-- A decision belongs to this snapshot and can be dispatched at most once, even on refusal.
-- Unit casts keep tracking until the action marker. A ground click instead
-- fixes the heading and the seeds immediately. Compare both on this frame.
local function bolt_course(me,target,targets,deadline)
  if not policy.bolt_intercept or not game.cast_animation then return end
  for _,unit in ipairs(targets) do
    if unit.size_x~=2 and unit.size_x~=3 then return end
  end
  local release=action_marker(38)
  if not release or release>16 then return end
  local course={release=release,dx=0,dy=0}
  if target.mode==2 or target.mode==15 then
    if not game.monster_motion or not charon.game_id then return end
    local p=game.monster_motion(target.id,3)
    if not p or not p.active or p.id~=target.id or p.class_id~=target.class_id
      or p.area~=me.area or p.mode~=target.mode or p.x~=target.x or p.y~=target.y
      or p.frame~=coordinate_frame(charon.frame()) or p.game_id~=charon.game_id() then return end
    local q=math.floor(p.velocity*(p.step_scale>0 and p.step_scale or 1024)/64)
    course.dx=math.floor(p.direction_x4096*q/4096)/65536
    course.dy=math.floor(p.direction_y4096*q/4096)/65536
    if math.abs(course.dx)>2 or math.abs(course.dy)>2 then return end
    course.points=p.points
  end
  if deadline then course.max_ms=math.min(16,math.max(0,deadline-charon.wall())) end
  return course
end

-- Refine an already selected cast without changing its timing or target priority.
-- The contact model is a comparison of directions, not a damage estimate.
local function ground_bolt(c,me,target,level,deadline)
  if not policy.bolt_aim or not target or not act.ready() or (deadline and charon.wall()>=deadline) then return end
  local targets={target}
  for _,unit in ipairs(c:hostiles(me,10)) do
    if unit.id~=target.id then
      if #targets==16 then return end -- keep every potential first contact or use the unit cast
      targets[#targets+1]=unit
    end
  end
  local model,scenario=policy.bolt_aim,not target.ranged
  local course=c.build.intercept_bolt and bolt_course(me,target,targets,deadline)
  if course then
    model,scenario=policy.bolt_intercept,course
  elseif c.build.cell_bolt and policy.bolt_aim_cells then
    model=policy.bolt_aim_cells
    for _,u in ipairs(targets) do
      if u.size_x~=2 and u.size_x~=3 then model=policy.bolt_aim; break end
    end
  end
  if deadline and course and course.max_ms<=0 then return end
  local aim=model(me,targets,math.min(24,level+2),scenario)
  if aim and aim.primary>aim.direct_primary and map.line_of_sight(me.x,me.y,aim.x,aim.y)
    and (not deadline or charon.wall()<deadline) then return aim end
end

function neural:execute(c,me,target,decision)
  if not decision or decision.owner~=self or decision.combat~=c or decision.used
    or decision.at~=now() or decision.frame~=(charon.frame and charon.frame()) or not me or me.alive==false
    or decision.player~=me.id or decision.area~=me.area or decision.player_type~=me.type
    or decision.player_class~=me.class_id or decision.player_name~=me.name
    or decision.target~=(target and target.id) or decision.target_type~=(target and target.type)
    or decision.target_class~=(target and target.class_id) or decision.target_area~=(target and target.area)
    or target and target.alive==false then return false end
  decision.used=true
  if decision.shadow_forecast then self.pending_forecast=decision.shadow_forecast end
  local a,global=decision.action,decision.global
  if decision.evaluated then
    self.away,self.aim_goal,self.aimed=decision.away,decision.aim_goal,decision.aimed
    self.strike=decision.strike
  end
  if not a then return false end
  if not global and c.build and c.build.wait_boss_pursuit then
    local shot=decision.pursuit_shot
    local prior=self.pursuit_wait
    local passes,game_id
    if shot and (not self.forecast_deadline or charon.wall()<self.forecast_deadline) then
      passes,game_id=pursuit_crossing(c,me,target,decision.frame,shot)
    end
    local same=prior and target and prior.target==target.id and prior.player==me.id and prior.game_id==game_id
    if passes and (not same or decision.frame==prior.frame+1 and now()<prior.due) then
      if not same then
        prior={target=target.id,player=me.id,game_id=game_id,due=now()+passes*40}
        print(string.format('pursuitwait: holding for Andariel %d to enter cast range in %d ms',target.id,passes*40))
      end
      prior.frame=decision.frame
      self.pursuit_wait=prior
      if self.last_pick then self.last_pick.name='wait' end
      return true
    end
    self.pursuit_wait=nil
  end
  local preference,verified=decision.escape_preference
  if preference and act.move_observed and act.ready()
    and (not self.forecast_deadline or charon.wall()<self.forecast_deadline) then
    local leg=preference.leg
    local reentry=preference.reentry and c.reentry_frame==decision.frame
    local spacing=not reentry and preference.pursuit and c.boss_spacing_id==preference.pursuit.id
      and (not (c.build and c.build.space_with_deferred_route) or c.deferred_boss_spacing_frame==decision.frame)
      and spacing_escape(me,boss_pursuit(c,me,decision.frame),a,leg) and route_legal(c,me,leg)
    local landing=not (reentry or spacing) and preference.landing and boss_reentry_contact(c,me,target,decision.frame)
    if landing and (not farther_from(me,leg,landing) or not route_legal(c,me,leg)) then landing=nil end
    local native_frame=coordinate_frame(decision.frame)
    if (reentry or spacing or landing) and type(native_frame)=='number' and leg.capture_frame==native_frame
      and type(leg.map_revision)=='number' and leg.game_id==charon.game_id() then
      local clear=checked_leg_current(c,me,leg,native_frame)
      if coordinate_frame(decision.frame)~=native_frame or charon.frame()~=decision.frame
        or charon.game_id()~=leg.game_id then return false end
      if clear then
        print(string.format('%s: %s yields to escape (risk %.3f -> %.3f)',
          landing and 'bosscontactreturn' or reentry and 'reentrymove' or 'bossspacing',
          a.name,leg.risk_here,leg.risk_there))
        a,verified={name='escape',family='move',spot=leg},true
        decision.native_frame,decision.game_id=native_frame,leg.game_id
        if self.last_pick then self.last_pick.name=a.name end
      end
    end
  end
  if a.name=='wait' then
    if not global or c.plan and c.plan.missile then c.plan=nil end
    return false
  end
  if a.spot then
    local spot=a.spot
    local checked=spot.travel_seconds~=nil
    local native_frame
    if checked or a.coordinate then
      native_frame=coordinate_frame(decision.frame)
      local captured=decision.native_frame
      if not charon.client_frame and captured==nil then captured=decision.frame end
      if type(native_frame)~='number' or native_frame<0 or native_frame>=math.huge or native_frame~=captured
        or decision.game_id and decision.game_id~=charon.game_id() then c.plan=nil;return false end
      if a.witness and charon.client_frame and (a.witness.capture_frame~=native_frame
        or a.witness.script_frame~=decision.frame) then c.plan=nil;return false end
    end
    local coordinate_index
    if a.coordinate then
      local proof=a.coordinate
      local fresh,_,first=assess_escape(c,me,proof.options,spot,proof.anchor_x,proof.anchor_y)
      if proof.capture_frame~=native_frame or proof.game_id~=charon.game_id()
        or not fresh or fresh.capture_frame~=native_frame or fresh.player_id~=me.id or fresh.area~=me.area
        or type(proof.map_revision)~='number' or fresh.map_revision~=proof.map_revision
        or fresh.game_id~=charon.game_id() or fresh.anchor_x~=math.floor(me.x) or fresh.anchor_y~=math.floor(me.y) then
        c.plan=nil
        return false
      end
      coordinate_index=first
    end
    if checked and not verified then
      -- Recheck the same straight leg after ranking and any diagnostic capture.
      if (a.witness and spot.map_revision==nil) or not checked_leg_current(c,me,spot,native_frame) then
        c.plan=nil
        return false
      end
    end
    if (checked or a.coordinate) and (coordinate_frame(decision.frame)~=native_frame
      or charon.frame()~=decision.frame or decision.game_id and charon.game_id()~=decision.game_id) then
      c.plan=nil;return false
    end
    -- Reuse accepted routes until the next search, retaining follow_plan's real
    -- progress budget and refusal handling rather than renewing it each tick.
    if not c.plan or not c.plan.neural or c.plan.x~=a.spot.x or c.plan.y~=a.spot.y
      or (a.close_prefix and c.plan.why~='neural close')
      or now()-c.plan.since>600 then
      c.plan={x=a.spot.x,y=a.spot.y,path=a.spot.path,since=now(),from=a.spot.danger_here,
        start={x=me.x,y=me.y},lead=0.5,occupied=1.5,why='neural '..a.name,
        missile=global,pressure=a.name=='escape' or a.away,neural=true,
        purpose=global and 'dodge:'..a.name or (a.spot==self.detour_spot
          or self.detour_request and a.spot==self.detour_request.spot) and 'detour:wall'
          or PURPOSE[a.name] or 'combat:'..a.name}
    end
    -- A checked prefix is anchored to this decision, even when its endpoint repeats.
    if checked then c.plan.path,c.plan.index=a.spot.path,nil end
    if coordinate_index then c.plan.path,c.plan.index=spot.path,coordinate_index end
    local retreat=(not global or c.transit_escape) and (a.name=='escape' or a.name=='kite')
    local approach_dodge=global and c.observe_approach_dodge and a.name=='escape'
    local owns_tick,movement_issued=c:follow_plan(me,checked and act.move_observed~=nil,retreat,approach_dodge)
    if movement_issued then
      -- (See `away` in the candidates: as long as the step takes, 700 ms at most.)
      if not global and target and (a.name=='escape' or a.away) and not self.away then
        self.away={x=a.spot.x,y=a.spot.y,due=now()+math.min(700,(a.seconds or 0.3)*1000+100)}
      end
      if a.name=='close' and target then
        local tried=self.close_tried
        if not tried or tried.id~=target.id or now()-tried.at>CLOSE_UP.window_ms then
          tried={id=target.id,count=0}
          self.close_tried=tried
        end
        tried.count,tried.at=tried.count+1,now()
        if tried.count>CLOSE_UP.tries then
          self.close_shut=self.close_shut or {}
          self.close_shut[target.id]=now()+CLOSE_UP.rest_ms
          self.close_tried=nil
        end
      end
      if a.name=='aim' and self.aim_goal~=a.spot then
        self.aim_goal=a.spot
        a.spot.target,a.spot.due=target.id,now()+AIM.walk_ms
        print(string.format('aim: to (%.0f,%.0f), %.1f from target=%s: %.1f of its bolts on it and %.1f beside',
          a.spot.x,a.spot.y,world.distance(a.spot,target),tostring(target.id),
          a.spot.on_target or 0,a.spot.on_others or 0))
      end
      self.last_family,self.last_target=a.family,target and target.id
      -- A dodge that brings her no nearer does not start the wait over: with
      -- a shaman in sight across ground she could not cross, every dodge of
      -- its fireballs did, and she stood there until the thirty-second rule.
      if not ((a.name=='escape' or a.away) and target and self.wait_target==target.id and self.wait_from
        and world.distance(me,target)>self.wait_from-1) then
        self.wait_at,self.wait_target=nil,nil
      end
    end
    return owns_tick
  end
  if a.clearfire then
    if (self.forecast_deadline and charon.wall()>=self.forecast_deadline)
      or not clear_fire_current(c,a.clearfire,me,target,decision.frame)
      or (self.forecast_deadline and charon.wall()>=self.forecast_deadline) then return false end
  elseif a.earlyfire then
    local prior=a.earlyfire
    if (self.forecast_deadline and charon.wall()>=self.forecast_deadline) or not act.ready() then return false end
    local fresh=early_fire(c,me,target,decision.frame,prior.range)
    if not fresh or (self.forecast_deadline and charon.wall()>=self.forecast_deadline)
      or fresh.release~=prior.release or fresh.lock~=prior.lock or fresh.x~=prior.x or fresh.y~=prior.y
      or fresh.boss.frame~=prior.boss.frame or fresh.boss.game_id~=prior.boss.game_id
      or fresh.boss.x~=prior.boss.x or fresh.boss.y~=prior.boss.y or fresh.boss.mode~=prior.boss.mode
      or fresh.boss.step_x~=prior.boss.step_x or fresh.boss.step_y~=prior.boss.step_y
      or fresh.point.x~=prior.point.x or fresh.point.y~=prior.point.y
      or charon.frame()~=decision.frame or coordinate_frame(decision.frame)~=fresh.boss.frame
      or charon.game_id()~=fresh.boss.game_id then return false end
  end
  if a.entry then
    if not act.ready() or (self.forecast_deadline and charon.wall()>=self.forecast_deadline) then return false end
    local fresh=field_entry(me,target,a.reach,decision.frame)
    if not fresh or fresh.x~=a.entry.x or fresh.y~=a.entry.y or fresh.release~=a.entry.release
      or fresh.game~=a.entry.game or fresh.frame~=a.entry.frame or c.boss_last==target.id then return false end
  end
  c.plan=nil
  local skill=a.skill and a.skill.id or 0
  local hand=a.melee and 'left' or 'right'
  local aim=skill==38 and c.build and c.build.ground_bolt and ground_bolt(c,me,target,a.skill.level,self.forecast_deadline)
  if (hand=='left' and me.left_skill or hand=='right' and me.right_skill)~=skill
    and not act.select_skill(hand,skill) then error('neural: could not select skill '..skill) end
  local receipt
  if a.self_cast then receipt=act.cast(hand,math.floor(me.x),math.floor(me.y))
  elseif aim then receipt=act.cast(hand,aim.x,aim.y)
  else receipt=act.cast_at(hand,target,not a.melee) end
  if receipt==false then return false end
  -- A dispatched request owns this tick even when its animation start is unconfirmed.
  if type(receipt)~='table' or receipt.started~=true then return true end
  if a.entry then
    print(string.format('fieldlead: target=%d now=%.1f before marker %d=%.1f',target.id,
      world.distance(me,target),a.entry.release,world.distance(me,a.entry)))
  end
  if aim then
    print(string.format('bolt_aim: target=%d point=(%d,%d) contacts=%.1f+%.1f direct=%.1f+%.1f',
      target.id,aim.x,aim.y,aim.primary,aim.others,aim.direct_primary,aim.direct_others))
  end
  if a.clearfire then
    self.fired_lane=a.clearfire
    print(string.format('clearfire: started boss=%d range=%.2f',target.id,a.clearfire.distance))
  elseif a.earlyfire then
    print(string.format('earlyfire: started boss=%d range=%.2f marker_range=%.2f',
      target.id,a.earlyfire.distance,a.earlyfire.at_marker))
  end
  if c.boss_delivery then c.boss_delivery:cast_started(me,receipt) end
  c.last_action,c.escape_progress=now(),nil
  if self.strike and not global then self.struck=now() end
  if global and a.self_cast then c.dodge_cast=true end
  self.last_family,self.last_target=a.family,target and target.id
  self.wait_at,self.wait_target=nil,nil
  if a.nova then self.nova_at=now() end
  if not a.self_cast and not a.melee then
    c.misses=c.misses+1
    self.aimed=nil
    -- Every cast at a target, with the life the client showed on it as the
    -- cast was made: what a volley takes off from each distance is read out
    -- of these lines, one against the next.
    if target then
      -- (And where both stood, how many bolts and what each does: a volley's
      -- paths follow from those, see LANDING.)
      local entry
      for _,e in ipairs(BOLTS) do if e.name==a.name then entry=e end end
      local range, life = world.distance(me,target), value.life(target)
      local bolts = entry and entry.count and a.skill and entry.count(a.skill.level) or 1
      local per_bolt = a.skill and value.cast_damage(a.skill,target) or 0
      print(string.format('shot: %s target=%d at %.1f, %d%% of %.0f from (%.2f,%.2f) to (%.2f,%.2f) %d bolts of %.2f',
        a.name,target.id,range,target.life_percent or 100,life,
        me.x,me.y,target.x,target.y,bolts,per_bolt))
      if self.yield_trace and skill==38 then
        pcall(self.yield_trace.start,self.yield_trace,receipt,me,target,decision.frame,bolts,per_bolt,aim)
      end
      self.shot_at=target.id
    end
  end
  return true
end

function neural:choose(c,me,target,global,heading)
  return self:execute(c,me,target,self:decide(c,me,target,global,heading))
end

-- The end of a run of casts at one target: what it was left with.
function neural:shot_over(target)
  local id=self.shot_at
  if not id or (target and target.id==id) then return end
  self.shot_at=nil
  local unit=game.unit and game.unit('monster',id)
  if unit then
    print(string.format('shot: left target=%d at %d%%',id,unit.alive==false and 0 or unit.life_percent or 100))
  end
end

function neural:fight(c,me,target)
  self:shot_over(target)
  c:observe_missiles(me)
  if not c:ground_clear(me) then c:dodge(me,target); return 'fighting' end
  self:choose(c,me,target,false)
  return c.resting and 'resting' or 'fighting'
end
function neural:dodge(c,me,target,passage_heading,retain_engagement)
  -- Global travel never attacks or approaches a target. A retained target is
  -- diagnostic context only; passage intent is passed to the native search.
  if #(c.missile_lanes or {})==0 then
    if c.plan and c.plan.missile then c.plan=nil end
    return false
  end
  if not target and not passage_heading and c.target_id then
    local fresh=game.unit('monster',c.target_id)
    if fresh and c:usable(fresh) and world.distance(me,fresh)<=
      (retain_engagement and c.engagement_radius or c.build.range) then target=fresh end
  end
  local heading=passage_heading and passage_heading(me)
  -- With a fight in hand the step out of a lane is the fight's to take or
  -- leave: it sets the step against the attack it could make instead. Asked
  -- here, where the only other choice is to wait, the step won every time,
  -- and boxed in by a pack that spat lightning she gave every other action
  -- to a sidestep that left her in as much danger as before: "all she could
  -- do was dodge". So with a target engaged the fight's own ranking is asked
  -- first, and this check acts only when that, too, would step away.
  if target and c.target_id==target.id then
    local away,goal,aimed=self.away,self.aim_goal,self.aimed
    local actions,rows=self:candidates(c,me,target,false,heading)
    self.away,self.aim_goal,self.aimed=away,goal,aimed
    local chosen=actions[self:rank(actions,rows)]
    -- (A Nova cast in defence is this check's own to make, as before.)
    if chosen and chosen.name~='escape' and not chosen.nova then
      if c.plan and c.plan.missile then c.plan=nil end
      return false
    end
  end
  return self:choose(c,me,target,true,heading)
end
return neural
