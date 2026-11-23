-- Town-only supplied-motion binding check; sends no gameplay requests.
-- Harness: -Game projection_motion_probe.lua -Fsm '' -Finished bench.projection_motion
local stale, previous, done
local function scenario(me, dx, dy)
  return {start={x=me.x,y=me.y,size_x=2},pace=25,horizon_frames=8,
    candidates={{key=1,path={},commit_frames=0}},attacks={
      {key=10,frame=8,x=me.x,y=me.y,size_x=2,melee_range=0},
      {key=11,frame=8,x=me.x,y=me.y,size_x=2,melee_range=0,
        source_path={{x=me.x+dx*8,y=me.y+dy*8}},source_pace=25},
      {key=12,frame=8,x=me.x,y=me.y,size_x=2,melee_range=0,
        source_path={{x=me.x+dx*8,y=me.y+dy*8}},source_pace=25,source_commit_frames=8}}}
end
local function run()
  local me=game.me()
  if not me then return end
  assert(me.in_town,'projection-motion: town required')
  if stale then
    assert(not pcall(stale.project,stale,previous),'previous-frame capture accepted')
    stale:close()
    assert(not pcall(stale.project,stale,previous),'closed capture accepted')
    stale=nil
    print('projection-motion: passed moving/held/fixed sources, invalid metadata, stale and closed capture')
    store.set('bench.projection_motion','passed'); done=true
    return
  end
  map.rooms(me.area)
  local field=assert(map.arrival_field{radius=12,speed=25,monsters={}})
  local began=charon.wall()
  local accepted
  for _,direction in ipairs({{1,0},{-1,0},{0,1},{0,-1}}) do
    local spec=scenario(me,direction[1],direction[2])
    local result=field:project(spec)
    local row=result.candidates[1]
    if row.supported then
      assert(result.player_id==me.id and result.level==me.area)
      assert(#row.contacts==3 and row.contacts[1].key==10 and row.contacts[2].key==11 and row.contacts[3].key==12)
      assert(row.contacts[1].in_range and not row.contacts[2].in_range and row.contacts[3].in_range)
      accepted=spec
      break
    end
  end
  assert(accepted,'projection-motion: no supported eight-subtile axial source route in town')
  local bad=scenario(me,1,0)
  bad.attacks[2].source_pace=0
  assert(not pcall(field.project,field,bad),'zero moving pace accepted')
  bad=scenario(me,1,0); bad.attacks[2].source_path={[2]={x=me.x,y=me.y}}
  assert(not pcall(field.project,field,bad),'sparse source path accepted')
  print(string.format('projection-motion: current capture checks %.3f ms',charon.wall()-began))
  stale,previous=field,accepted
end
function tick()
  if done then return end
  local ok,why=pcall(run)
  if not ok then
    if stale then stale:close(); stale=nil end
    print('projection-motion: FAILED '..tostring(why))
    store.set('bench.projection_motion','failed'); done=true
  end
end
