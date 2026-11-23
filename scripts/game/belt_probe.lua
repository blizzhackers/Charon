-- Diagnostic for the full eight-slot Sash checkpoint; never leaves town.
-- Harness: -Game belt_probe.lua -Finished bench.belt_probe -Save Bibril-observation-lag
local world=require('lib.world')
local phase,source_id,drunk_id,slot,asked='inspect'
local function find(items,id)
  for _,item in ipairs(items) do if item.id==id then return item end end
end
function tick()
  if phase=='done' then return end
  local me=game.me()
  assert(me and me.in_town,'belt_probe: requires town')
  local items=game.items()
  local _,frame=game.trade_trace(0)
  if phase=='inspect' then
    local count,belt=0,nil
    for _,item in ipairs(items) do
      if item.location=='belt' then count=count+1 end
      if item.location=='equipped' and item.body_location==8 then belt=item end
    end
    assert(belt and belt.code=='lbl' and count==8,'belt_probe: fixture must have a full Sash')
    for _,item in ipairs(items) do
      if item.location=='container' and item.page==0 and world.potion_kind(item.code) then
        assert(game.belt_slot(item)==nil,'belt_probe: full belt reported space')
        for _,bottom in ipairs(items) do
          if bottom.location=='belt' and bottom.grid_x<4
            and world.potion_kind(bottom.code)==world.potion_kind(item.code) then
            source_id,drunk_id,slot=item.id,bottom.id,bottom.grid_x
            break
          end
        end
        if source_id then break end
      end
    end
    assert(source_id,'belt_probe: needs a matching spare potion')
    assert(act.to_belt(source_id)==false,'belt_probe: full belt transfer must be refused before sending')
    assert(not pcall(game.belt_slot,-1),'belt_probe: invalid id accepted')
    assert(not pcall(game.belt_slot,{type_id=0,id=me.id}),'belt_probe: player accepted as item')
    assert(act.use_belt(slot)~=false,'belt_probe: potion use refused')
    asked,phase=frame,'consumed'
    print(string.format('belt_probe: full belt refused; drinking item %d from slot %d',drunk_id,slot))
    return
  end
  assert(frame-asked<50,'belt_probe: request did not settle within 50 frames')
  if phase=='consumed' then
    if find(items,drunk_id) then return end
    local destination=game.belt_slot(source_id)
    if destination==nil then return end -- Wait for the native column slide to settle.
    assert(destination>=0 and destination<8,'belt_probe: slot outside equipped capacity')
    assert(act.to_belt(source_id)~=false,'belt_probe: legal transfer refused')
    asked,phase=frame,'transferred'
    print(string.format('belt_probe: settled column offers slot %d for item %d',destination,source_id))
    return
  end
  local item=find(items,source_id)
  if not item or item.location~='belt' then return end
  assert(item.grid_x>=0 and item.grid_x<8,'belt_probe: received item outside belt capacity')
  print(string.format('belt_probe: item %d arrived in slot %d; client proof passed',source_id,item.grid_x))
  store.set('bench.belt_probe','probe passed')
  phase='done'
end
