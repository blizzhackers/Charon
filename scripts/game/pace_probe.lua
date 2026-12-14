-- Live ID-source admission check, using the existing bounded melee-probe route.
-- Harness: -Game pace_probe.lua -Finished bench.pace_probe
require 'game.melee_probe'
local drive = tick
local moving, refused, missing = false, false, false
local field

function tick()
  local me = game.me()
  if not me then return end
  if field then
    if field:step() then
      local info = field:info()
      local source = info.sources[1]
      assert(info.complete and info.contact and source.conditional and source.used_speed > source.nominal_speed)
      assert(field:sample(source.x,source.y).monster_seconds == 0)
      local beside=field:sample(source.x+1,source.y)
      assert(beside.contact_seconds==0 and beside.monster_seconds>0,
        'contact reaches a neighboring cell before the monster center')
      local refuge
      for dx=-1,1 do for dy=-1,1 do
        if dx~=0 or dy~=0 then
          local point={x=info.center_x+dx,y=info.center_y+dy}
          if field:sample(point.x,point.y).player_seconds<math.huge then refuge=point end
        end
      end end
      assert(refuge,'pace-probe: no neighboring refuge for witness check')
      local began=charon.wall()
      local retreat=field:retreat{refuges={refuge},horizon=3}
      local expired=field:retreat{refuges={refuge},horizon=0.001}
      local absent=field:retreat{refuges={},horizon=3}
      assert(retreat.reachable and #retreat.path>=2 and retreat.frame==info.frame
        and retreat.player_id==info.player_id and retreat.level==info.level
        and retreat.scope=='conditional_melee_contact' and retreat.bounded)
      assert(expired.reachable and expired.latest_departure<0 and #expired.path>=2)
      assert(not absent.reachable and absent.latest_departure==-math.huge and #absent.path==0)
      local at=retreat.latest_departure
      for i=2,#retreat.path do
        local a,b=retreat.path[i-1],retreat.path[i]
        local dx,dy=math.abs(a.x-b.x),math.abs(a.y-b.y)
        assert(dx<=1 and dy<=1 and dx+dy>0)
        at=at+math.sqrt(dx*dx+dy*dy)/10
        assert(at<=field:sample(a.x,a.y).contact_seconds+1e-9
          and at<=field:sample(b.x,b.y).contact_seconds+1e-9)
      end
      assert(retreat.path[1].x==info.center_x and retreat.path[1].y==info.center_y
        and retreat.path[#retreat.path].x==refuge.x and retreat.path[#retreat.path].y==refuge.y)
      print(string.format('pace-probe: retreat witness %d cells, latest %.6f, expired %.6f; checks %.3f ms',
        #retreat.path,retreat.latest_departure,expired.latest_departure,charon.wall()-began))
      print(string.format('pace-probe: contact field age=%d frames compute=%.3f ms work=%d',
        charon.frame()-info.frame,info.total_step_ms,info.contact_work.total))
      print(string.format('pace-probe: accepted id=%d mode=%d scale=%d stat67=%d stored=%d recomputed=%d nominal=%.6f used=%.6f',
        source.id,source.mode,source.effective_scale,source.current67,source.stored_velocity,
        source.recomputed_velocity,source.nominal_speed,source.used_speed))
      field:close(); field=nil; moving=true
    end
  end
  if not me.in_town then
    map.rooms(me.area)
    for _, unit in ipairs(game.units('monster')) do
      if unit.alive and unit.area==me.area and unit.x and not unit.npc
        and math.abs(unit.x-me.x)<30 and math.abs(unit.y-me.y)<30 then
        local walking=unit.mode==2 or unit.mode==15
        if (walking and not moving and not field) or (not walking and not refused) then
          local captured,reason,detail=map.arrival_field{radius=40,speed=10,contact=true,monsters={{id=unit.id}}}
          if captured then
            assert(walking,'pace-probe: admitted unsupported mode')
            local source=captured:info().sources[1]
            assert(source.id==unit.id and source.mode==unit.mode and source.conditional)
            field=captured
          elseif not walking and reason=='ordinary_locomotion_unavailable' then
            assert(detail.source_index==1 and detail.id==unit.id and detail.mode==unit.mode)
            refused=true
            print('pace-probe: unsupported mode rejected '..unit.mode)
          end
        end
      end
    end
    if not missing and not game.unit('monster',4294967295) then
      local captured,reason,detail=map.arrival_field{radius=3,speed=10,monsters={{id=4294967295}}}
      assert(not captured and reason=='monster_identity_unavailable' and detail.id==4294967295)
      missing=true
    end
  end
  if moving and refused and missing then
    store.set('bench.pace_probe','passed')
    return
  end
  if store.get('bench.melee_probe') then
    if field then field:close(); field=nil end
    error('pace-probe: bounded route ended without all admission checks')
  end
  drive()
end
