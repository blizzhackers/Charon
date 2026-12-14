-- Recovery window, native move admission, and the full pilot's dispatch order.
package.path = 'scripts/?.lua;' .. package.path
local kite = require 'pilot.potionkite'
local intent = require 'lib.intent'
local PW = dofile('tests/pilot_world.lua')

local function fields(me, frame, game_id)
  return {frame=frame, game_id=game_id, player_id=me.id, area=me.area, mode=me.mode, map_revision=7,
    active=false, target_token_present=false, pending_action=0, queued_action=0}
end

local function route(me, frame, game_id, x, y, walk)
  me.mode = 3
  local motion = fields(me, frame, game_id)
  motion.active, motion.path_flags, motion.path_count, motion.path_index = true, 0x1020, 1, 0
  motion.goal_x, motion.target_x, motion.end_x, motion.waypoint_x = x,x,x,x
  motion.goal_y, motion.target_y, motion.end_y, motion.waypoint_y = y,y,y,y
  local receipt = {status='active_exact', same_context=true, matched_before=false, frame=frame, game_id=game_id,
    player_id=me.id, area=me.area, map_revision=7, x=x, y=y, walk=walk, motion={}}
  for key, value in pairs(motion) do receipt.motion[key] = value end
  return motion, receipt
end

local function leg(me, frame, game_id, opts, path)
  assert(opts.risk and opts.clearance==1 and opts.coordinate_footprint and #path==3)
  local x, y = math.floor(me.x),math.floor(me.y)
  local dest = path[#path]
  local dx,dy = dest.x-x,dest.y-y
  for j, at in ipairs(path) do assert(at.x==x+j*dx/3 and at.y==y+j*dy/3) end
  return {found=true,coordinate_footprint=true,capture_frame=frame,game_id=game_id,player_id=me.id,
    area=me.area,map_revision=7,anchor_x=x,anchor_y=y,x=dest.x,y=dest.y,
    travel_seconds=math.sqrt(dx^2+dy^2)/opts.pace,risk_here=0.2,risk_there=0.2,hazard_there=0,
    missile_here=#opts.missiles>0 and 1 or 0,missile_there=0}
end

local function shooter(x, y, area)
  return {id=7,class_id=16,type='monster',alive=true,attackable=true,owner=-1,ranged=true,
    life_percent=1000,x=x,y=y,area=area}
end

local function scene()
  local s = {frame=100, game_id=1, wall=1, deadline=9, scans=0, tested=0, sent={}, active=true, farm=true}
  local me = {id=1,area=21,level=8,life=90,max_life=120,alive=true,x=100.5,y=100.5,stamina=100,max_stamina=100,mode=1}
  s.kite,s.me,s.units = kite.new(),me,{shooter(70.5,100.5,me.area)}
  local c = {last_action=0,missile_lanes={},ground_hazards={},
    monsters=function() s.scans=s.scans+1; return s.units end,
    threats=function() return {} end,
    ground_clear=function(_,_,to) return not s.burning and (not to or not s.route_fire) end}
  s.c = c
  charon = {game_id=function() return s.game_id end,frame=function() return s.frame end,wall=function() return s.wall end}
  game = {state=function(typ,id,n) assert(typ=='player' and id==me.id and n==100); return s.active end,
    motion=function()
      local motion = s.motion or fields(me,s.frame,s.game_id)
      motion.frame=s.frame
      return motion
    end}
  act = {ready=function() return not s.busy end,
    move_observed=function(x,y,walk)
      assert(intent.purpose=='retreat:potionkite')
      s.sent[#s.sent+1]={x=x,y=y}
      if s.refused then return false,{status='refused'} end
      local receipt
      s.motion,receipt=route(me,s.frame,s.game_id,x,y,walk)
      if s.ambiguous then receipt.status='ambiguous' end
      return true,receipt
    end}
  map = {line_of_sight=function(...) return not s.cover or not s.cover(...) end,
    evaluate_safe_leg=function(opts,path)
      s.tested=s.tested+1
      if s.expire then s.wall=s.deadline end
      if s.reject then return nil,s.reject end
      local result=leg(me,s.frame,s.game_id,opts,path)
      if s.stale then result.map_revision=6 end
      if s.loss then result.risk_there=0.3 end
      return result
    end}
  function s:observe(hp, frames)
    self.frame = self.frame+(frames or 1)
    me.life=hp
    c.missile_frame,c.missile_area=self.frame,me.area
    self.kite:observe(c,me,self.frame,self.farm,self.deadline,not self.low_pressure)
  end
  function s:walk() return self.kite:walk(c,me,self.explorer,self.deadline) end
  return s
end

do
  local s=scene()
  s:observe(90); s:observe(90)
  assert(s.scans==0 and not s:walk() and s.tested==0,'quiet healing is cheap')
  s.low_pressure=true; s:observe(89)
  assert(not s.kite.episode and s.scans==0,'an affordable hit leaves exploration alone')
  s.low_pressure=false; s:observe(90); s:observe(70)
  assert(s.kite.episode.goal==90)
  s:observe(80); s:observe(65)
  assert(s.kite.episode.goal==90 and s.kite.episode.hits==2)
  s:observe(90)
  assert(not s:walk() and not s.kite.episode and #s.sent==0,'recover to the pre-drop life below the pool')
end

for _,interrupt in ipairs{
  function(s) s.active=false end, function(s) s.units={} end, function(s) s.farm=false end,
  function(s) s.me.id=2 end, function(s) s.me.area=22 end, function(s) s.me.level=9 end,
  function(s) s.me.max_life=130 end, function(s) s.game_id=2 end,
} do
  local s=scene(); s:observe(90); s:observe(70)
  assert(s.kite.episode)
  interrupt(s); s:observe(65)
  assert(not s.kite.episode and not s:walk())
end
do
  local s=scene(); s.active=false; s:observe(90); s.active=true; s:observe(70); s:observe(60,2)
  assert(not s.kite.episode and s.scans==0,'a new effect or a skipped frame cannot witness a drop')
  s.units[1].x=50; s:observe(57); assert(not s.kite.episode,'an out-of-window shooter is no witness')
end

do -- LOS before strafe speed, and no second send while the exact path progresses.
  local s=scene(); s:observe(90); s:observe(70)
  s.cover=function(x,y) return x==103.5 and y==100.5 end
  assert(s:walk() and s.sent[1].x==103 and s.sent[1].y==100 and s.kite.leg)
  assert(s:walk() and #s.sent==1)
  s.me.x=101.25; s:observe(69)
  assert(s:walk() and #s.sent==1 and s.kite.leg)
  s:observe(69)
  assert(not s:walk() and not s.kite.leg and #s.sent==1,'stalled motion yields to exploration')
end
do
  local s=scene(); s:observe(90); s:observe(70)
  assert(not s:walk() and #s.sent==0,'equal exposure alone cannot start a strafe')
  s.c.missile_lanes={{}}
  assert(s:walk() and s.sent[1].x==100 and s.sent[1].y==103,'equal sight chooses transverse travel')
  s.c.missile_lanes={}
  s.me.y=103.5; s.motion=nil; s.me.mode=1; s.cover=function() return true end; s:observe(76)
  assert(s:walk() and #s.sent==1 and s.kite.episode.cover==1,'stationary clear cover needs no request')
  s.c.threats=function() return {{x=s.me.x+1,y=s.me.y,reach=4}} end
  assert(not s:walk(),'archer cover inside melee reach cannot justify standing still')
  s.c.threats=function() return {} end
  s.c.missile_lanes={{}}; s:observe(77)
  assert(not s:walk() and #s.sent==1,'a lane prevents the cover hold')
end

for _,guard in ipairs{{reject='hazard'},{reject='blocked'},{reject='grid_cold'},{expire=true},
    {stale=true},{loss=true},{burning=true},{busy=true}} do
  local s=scene(); s:observe(90); s:observe(70)
  for key,value in pairs(guard) do s[key]=value end
  assert(not s:walk() and #s.sent==0,'unsupported, unsafe and expired candidates use the incumbent')
end
for _,case in ipairs{'refused','ambiguous'} do
  local s=scene(); s:observe(90); s:observe(70); s[case]=true
  s.cover=function(x) return x>102 end
  assert(s:walk() and #s.sent==1 and not s.kite.leg)
  s:observe(68); assert(not s:walk() and #s.sent==1,'never retry an unproved send from the same cell')
end

do -- Only a fresh elective path is replaceable. A combat command invalidates the same goal.
  local s=scene(); s:observe(90); s:observe(70)
  s.cover=function(x) return x<100 end
  s.motion=route(s.me,s.frame,s.game_id,104,100,false)
  assert(not s:walk())
  s.explorer={mover={path={{x=104,y=100}},index=1,issued=1,status='moving',tick_frame=s.frame-1,
    issued_game_id=s.game_id,issued_player_id=s.me.id,issued_area=s.me.area,issued_at=50}}
  s.c.last_action=50
  assert(not s:walk())
  s.c.last_action=49
  assert(s:walk() and #s.sent==1)
end

do -- An owned interaction or a walk already under cover keeps its tick.
  local s=scene(); s:observe(90); s:observe(70)
  s.explorer={mover={owns_object=function() return true end}}
  assert(not s:walk() and s.tested==0)
  s.motion=route(s.me,s.frame,s.game_id,104,100,false)
  s.explorer.mover={path={{x=104,y=100}},index=1,issued=1,status='moving',tick_frame=s.frame-1,
    issued_game_id=s.game_id,issued_player_id=s.me.id,issued_area=s.me.area,issued_at=50}
  s.cover=function(x,y) return x==100.5 and (y==100.5 or y==103.5) end
  assert(not s:walk() and #s.sent==0)
  s.cover=function(x,y) return x==100.5 and y>=100.5 end
  assert(not s:walk() and #s.sent==0,'already under cover: no reason to replace the current route')
end

do
  local s=scene(); s:observe(90); s:observe(70)
  s.cover=function(x) return x>102 end
  s.low_pressure=true; s:observe(82)
  assert(not s:walk() and #s.sent==0,'ordinary recovery already relieved the pressure')
  s.low_pressure=false; s:observe(60)
  assert(s.kite.episode.goal==90 and s:walk(),'renewed pressure retains the outstanding healing goal')
end

local function full_pilot(variant)
  local area = PW.COLD_PLAINS
  return PW.run('scripts/game/pilot.lua',{area=area,level=7,frames=34,
    store={['act1.build']=variant,['act1.Diff.waypoints_read']=true},
    setup=function(w)
      w.me.stamina,w.me.max_stamina=100,100
      game.state=function(_,_,n) return n==100 and w.start~=nil end
      game.motion=function()
        local motion=w.motion or fields(w.me,w.frame,w.game)
        motion.frame=w.frame
        return motion
      end
      map.evaluate_safe_leg=function(opts,path) return leg(w.me,w.frame,w.game,opts,path) end
      local sight = map.line_of_sight
      map.line_of_sight=function(x,y,tx,ty)
        if tx==522 and ty==500.5 and x < 499 then return false end
        return sight(x,y,tx,ty)
      end
      act.move_observed=function(x,y,walk)
        w:request('potionkite.send',x..','..y)
        local receipt
        w.motion,receipt=route(w.me,w.frame,w.game,x,y,walk)
        return true,receipt
      end
      local lib=package.loaded['lib.combat']
      local original=lib.new
      lib.new=function(...)
        local c=original(...)
        local threat=c.threat
        function c:threat(...) if w.fight then return threat(self,...) end end
        function c:threats() return {} end
        function c:observe_missiles(me) self.missile_frame,self.missile_area=w.frame,me.area end
        function c:dodge(me)
          self:observe_missiles(me)
          if not w.dodge then return false end
          w:request('urgent.dodge','')
          w.motion=route(me,w.frame,w.game,498,497,false)
          self.last_action=w.t
          return true
        end
        return c
      end
    end,
    script=function(w)
      if w.machine:is('farm') and not w.start then w.start=w.frame end
      if not w.start then return end
      local passed=w.frame-w.start
      w.fight,w.dodge=passed==1,passed==2
      if passed==0 then w.me.life=90; w.hostiles={shooter(522,500.5,area)} end
      if passed==1 then w.me.life=65 end
      if passed==2 then w.me.life=64 end
      if passed==4 then w.motion=nil; w.me.mode=1 end
      if passed==5 and w.motion then w.me.y=w.me.y+0.5 end
      if passed==6 then w.me.life=90; w.motion=nil; w.me.mode=1 end
      if passed==7 then w.me.life=12; w.hostiles[1].x=w.me.x+2 end
    end})
end

for _,variant in ipairs{'level12','level12+potionkite'} do
  local w=full_pilot(variant)
  assert(w.start)
  local function sent(offset, kind)
    local prefix='f'..(w.start+offset)..' '..kind
    for _,request in ipairs(w.requests) do if request:find(prefix,1,true)==1 then return true end end
    return false
  end
  assert(sent(1,'act.cast_at') and sent(2,'urgent.dodge') and sent(3,'act.move'))
  assert(not sent(1,'potionkite.send') and not sent(2,'potionkite.send') and not sent(3,'potionkite.send'))
  if variant=='level12' then
    assert(sent(4,'act.move') and not sent(4,'potionkite.send'))
  else
    assert(sent(4,'potionkite.send') and not sent(4,'act.move') and not sent(5,'act.move') and not sent(5,'potionkite.send'))
  end
  assert(sent(6,'act.move') and sent(7,'act.leave_game') and not sent(7,'potionkite.send'))
end

print('pilot potionkite: boundaries, native proof and end-to-end arbitration passed')
