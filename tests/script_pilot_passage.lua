-- A via move borrows one dispatch. It may retain only a proven moving
-- first leg. The priced second leg always belongs to the travel planner.
package.path = 'scripts/?.lua;' .. package.path
local passage = require 'pilot.passage'
local arms = require 'pilot.arms'
local builds = require 'lib.builds'
local intent = require 'lib.intent'
assert(arms.resolve(builds,'sorceress','level12+passage').run_around)
assert(not arms.resolve(builds,'sorceress','level12').run_around)

local frame, wall, reads, sends = 15, 1, 0, 0
local me = {id=1,area=29,x=40.5,y=20.5,mode=3,alive=true,stamina=50,max_stamina=50}
local point = {x=50,y=20}
local mover = {status='moving',path={point},index=1}
local trip = {hop={},mover=mover,dodge_heading=function() return {x=10,y=0} end}
local hostiles = {{type='monster',id=2,x=46,y=20,area=29,owner=-1,alive=true,attackable=true}}
local c = {is_pinned=function() return false end,monsters=function() return hostiles end,
  neural={passage_motion=function() return 14,.5 end,passage_obstacle=function() return 2,3 end}}
local verdict, status = 'via', 'active_exact'
local function run(x,y)
  return {active=true,mode=3,pending_action=0,queued_action=0,target_token_present=false,
    player_id=1,area=29,game_id=6,map_revision=11,goal_x=x,goal_y=y,path_index=1,path_count=2,
    waypoint_x=x,waypoint_y=y,end_x=x,end_y=y,target_x=x,target_y=y,frame=frame}
end
local motion, diverted = run(point.x,point.y)
charon = {client_frame=function() return frame end,wall=function() return wall end,game_id=function() return 6 end}
game = {motion=function() motion.frame=frame; return motion end}
map = {passage=function(opts)
  reads=reads+1
  assert(#opts.disks==1 and opts.disks[1].pace==3 and opts.pace==14 and opts.horizon_s==.5)
  assert(opts.max_ms>0 and opts.max_ms<=1.5)
  if verdict=='blocked' then return nil,'blocked' end
  if verdict=='slow' then wall=8 end
  local direct=verdict=='direct' or opts.detour_s==0
  return {direct=direct,game_id=6,player_id=1,area=29,capture_frame=verdict=='stale' and frame-1 or frame,
    start_x=me.x,start_y=me.y,x=direct and opts.x or 44,y=direct and opts.y or 25,map_revision=11,
    extra_s=.2,reads=14,work=400}
end}
act = {ready=function() return true end,move_observed=function(x,y,walk)
  sends=sends+1
  assert(x==44 and y==25 and not walk and intent.purpose=='travel:passage')
  motion = run(x,y)
  if diverted then motion.path_count, motion.waypoint_y=3,23 end
  return status~='refused',{x=x,y=y,walk=walk,motion=motion,same_context=true,matched_before=false,player_id=1,
    game_id=6,area=29,frame=frame,map_revision=11,status=status}
end}
local owner=passage.new()
assert(owner:try(me,c,trip,1)==nil and reads==0)
c.missile_lanes={{}}
assert(owner:try(me,c,trip,8)==nil and reads==0)
c.missile_lanes=nil
for _,case in ipairs{'stale','blocked','slow'} do
  verdict,wall=case,1
  assert(owner:try(me,c,trip,8)==nil and sends==0)
end
wall,verdict=1,'direct'
assert(owner:try(me,c,trip,8)==true and sends==0,'the trip cannot advance to an unchecked next leg')
frame,me.x,hostiles[1].area=frame+1,41,30
assert(owner:continue(me,c,trip,8) and sends==0,'renew only after checking threats across the border')
frame,me.x,hostiles[1].area=frame+1,41.5,29
motion.path_count,motion.waypoint_y=3,19
assert(not owner:continue(me,c,trip,8) and not owner.active)
motion,me.x=run(point.x,point.y),40.5
for field,value in pairs{path_count=3,waypoint_y=19,target_y=19,end_y=19,queued_action=2,
                         mode=2,map_revision=12,player_id=2,goal_x=51} do
  motion[field]=value
  assert(owner:try(me,c,trip,8)==nil and sends==0,field)
  motion=run(point.x,point.y)
end
verdict='via'
assert(owner:try(me,c,trip,8) and owner.active and sends==1 and mover.path[1]==point)
frame,me.y=frame+1,21
assert(owner:continue(me,c,trip,8) and sends==1)
frame=frame+1
assert(not owner:continue(me,c,trip,8) and not owner.active,'no progress releases the tick')
assert(owner:try(me,c,trip,8)==nil and sends==1,'no repeated diversion on the same waypoint')
for _,case in ipairs{'missiles','arrival','interrupted','revision','blocked','new route','changed motion','bend'} do
  motion=run(point.x,point.y)
  owner=passage.new()
  assert(owner:try(me,c,trip,8) and owner.active)
  frame,me.y=frame+1,21.5
  if case=='missiles' then c.missile_lanes={{}}
  elseif case=='arrival' then me.x,me.y=44.5,25.5
  elseif case=='interrupted' then frame=frame+1
  elseif case=='revision' then motion.map_revision=12
  elseif case=='blocked' then verdict='blocked'
  elseif case=='new route' then mover.path[1]={x=50,y=20}
  elseif case=='bend' then motion.path_count,motion.waypoint_y=3,23
  elseif case=='changed motion' then motion.goal_x=45 end
  local count=sends
  assert(not owner:continue(me,c,trip,8) and not owner.active and sends==count,case)
  c.missile_lanes,me.x,me.y,motion.map_revision,verdict,mover.path[1],motion.goal_x=nil,40.5,21,11,'via',point,44
end
for _,result in ipairs{'refused','adjusted','active_exact'} do
  motion,diverted=run(point.x,point.y),result=='active_exact'
  owner,status=passage.new(),result
  local count=sends
  assert(owner:try(me,c,trip,8) and not owner.active and sends==count+1)
  assert(owner:try(me,c,trip,8)==nil and sends==count+1)
end
