-- Raw timeline preserves missing values, client identity and explicit observations.
local previous_game, previous_charon, previous_act = game, charon, act
local previous_module = package.loaded['lib.observations']
package.loaded['lib.observations'] = nil
local observations = require 'lib.observations'
local now, wall, frame, actions = 100, 500, 10, 0
local units, states, animations = {}, {}, {}
local me = {id=1,area=2,mode=1,x=3.25,y=4.5,alive=true,in_town=false,
  life=30.125,max_life=40,mana=7.375,max_mana=35,stamina=6.5,max_stamina=75,
  experience=123,gold=20,stash_gold=500}
local monster = {id=7,type='monster',class_id=22,area=2,x=8,y=4,mode=1,
  alive=true,attackable=true,owner=-1,npc=false,mercenary=false,life_percent=75.125,
  unique=false,enchants={17,5}}
local item = {id=9,class_id=1,location='belt',grid_x=0,grid_y=0,code='hp1'}
local missile = {id=20,class_id=195,owner_type=1,owner=7,x=5,y=4,mode=0,ground_fire=false}
local ordinary = {phase256=128,speed256=256,cycle256=2560,record_frames=10,
  action_kind=1,sequence=false,ordinary_valid=true,markers={{frame=3,kind=1},{frame=6,kind=2}}}
animations.player, animations.monster = ordinary, ordinary
charon = {now=function() return now end,wall=function() return wall end}
act = setmetatable({}, {__index=function() return function() actions=actions+1; error('observation acted') end end})
game = {
  trade_trace=function(limit) assert(limit==0); return {},frame,0 end,
  net_trace=function(limit) assert(limit==0); return {},frame end,
  units=function(kind) assert(kind=='missile'); return units end,
  state=function(kind,id,state)
    assert((kind=='player' and id==1 and (state==100 or state==106))
      or (kind=='monster' and id==7 and state==11))
    return states[state]
  end,
  stat=function(kind,id,stat) assert(kind=='player' and id==1 and stat==74); return 83 end,
  animation=function(kind,id) assert(id==(kind=='player' and 1 or 7)); return animations[kind] end,
}
local rows = {}
local recorder = observations.new(function(kind, row)
  local named = {}
  for i,name in ipairs(observations.columns[kind]) do named[name]=row[i] end
  rows[#rows+1] = {kind=kind,fields=named,row=row}
end)
local function find(kind, event)
  local found = {}
  for _,row in ipairs(rows) do
    if row.kind==kind and (not event or row.fields.event==event) then found[#found+1]=row.fields end
  end
  return found
end
local function tick(monsters, items, epoch)
  recorder:tick(me, monsters or {monster}, items or {item}, 'farm', epoch or 1)
end
units={missile}
states[100], states[106], states[11] = true, false, false
tick()
assert(#find('frame')==1 and #find('actor','appear')==1 and #find('missile','appear')==1
  and #find('item','appear')==1 and find('reset')[1].reason=='start')
local first = find('frame')[1]
assert(first.life==30.125 and first.mana==7.375 and first.stamina==6.5, 'preserve fractional vitals')
assert(first.health_potion_active==true and first.mana_potion_active==false
  and first.projection_percent==83 and first.regen==nil, 'raw potion/projection observations')
assert(first.game_ms==100 and first.wall_ms==500 and first.client_frame==10 and first.game==1)
assert(first.hostiles_seen==1 and first.actors_seen==1 and first.missiles_seen==1 and first.items_seen==1)
local actor=find('actor')[1]
assert(actor.life_percent==75.125 and actor.unique==false and actor.superunique==nil
  and actor.chilled==false and actor.enchants=='17;5')
assert(actor.markers=='3:1;6:2' and actor.sequence==false and actor.ordinary_valid==true)
assert(monster.event==nil and ordinary.markers[1].frame==3, 'do not mutate supplied snapshots')
rows={}; now,wall,frame=140,510,11; tick()
assert(#rows==1 and rows[1].kind=='frame', 'time changes alone do not repeat entity records')

rows={}; monster.attackable=false; tick()
actor=find('actor','change')[1]
assert(actor and actor.hostile==false and actor.attackable==false and actor.alive==true
  and #find('removed')==0 and #find('actor','appear')==0
  and find('frame')[1].actors_seen==1 and find('frame')[1].hostiles_seen==0,
  'temporary untargetability is a visible actor change, not disappearance')
rows={}; monster.attackable=true; monster.owner=me.id; tick()
actor=find('actor','change')[1]
assert(actor and actor.hostile==false and actor.owner==me.id and actor.attackable==true
  and #find('removed')==0 and #find('actor','appear')==0,
  'a charmed actor stays tracked while client-held')
rows={}; monster.owner=-1; tick()
actor=find('actor','change')[1]
assert(actor and actor.hostile==true and #find('removed')==0 and #find('actor','appear')==0
  and find('frame')[1].hostiles_seen==1, 'returning hostile retains the same observation identity')

rows={}; ordinary.attack_target_known=true; ordinary.attack_target_type=1; ordinary.attack_target_id=81; tick()
actor=find('actor','change')[1]
assert(actor and actor.attack_target_known and actor.attack_target_type==1 and actor.attack_target_id==81,
  'retain client attack target identity without assigning its damage to the player')
rows={}; ordinary.attack_target_known=false; ordinary.attack_target_type=nil; ordinary.attack_target_id=nil; tick()
actor=find('actor','change')[1]
assert(actor and actor.attack_target_known==false and actor.attack_target_id==nil,
  'unknown eligible attack target clears previously observed identity')
rows={}; ordinary.attack_target_known=nil; tick()
assert(find('actor','change')[1].attack_target_known==nil,'outside attack scope differs from an unknown attack target')
rows={}; monster.x=9; missile.x=6; item.grid_x=1; tick()
assert(#find('actor','change')==1 and #find('missile','change')==1 and #find('item','change')==1)
rows={}; units={}; tick({}, {})
assert(#find('removed')==3 and #find('actor','dead')==0, 'disappearance is never labelled a kill')
for _,gone in ipairs(find('removed')) do assert(gone.reason=='not_client_held') end
assert(find('frame')[1].actors_seen==0 and find('frame')[1].items_seen==0)
rows={}; units={missile}; tick()
assert(#find('actor','appear')==1 and #find('item','appear')==1 and #find('missile','appear')==1,
  'same GUID reappears after a client visibility gap')

rows={}; monster.alive=false; monster.attackable=false; tick()
assert(#find('actor','dead')==1 and find('actor','dead')[1].alive==false
  and find('frame')[1].hostiles_seen==0 and find('frame')[1].actors_seen==1)
rows={}; tick(); assert(#rows==1, 'unchanged dead snapshot is compressed')
rows={}; tick({}, {}); assert(#find('actor','dead')==0 and #find('removed')==2)
monster.alive,monster.attackable=true,true

rows={}
animations.monster={phase256=500,speed256=100,record_frames=10,action_kind=4,
  sequence=true,ordinary_valid=false,sequence_phase256=700,sequence_speed256=88,
  sequence_cycle256=2048,sequence_remaining256=1024,sequence_mode=5}
tick()
actor=find('actor','appear')[1]
assert(actor.sequence==true and actor.ordinary_valid==false and actor.phase256==500
  and actor.sequence_phase256==700 and actor.sequence_mode==5 and actor.markers==nil and actor.cycle256==nil,
  'sequence metadata must not masquerade as ordinary animation markers')

rows={}; frame=1; tick()
assert(find('reset')[1].reason=='frame_rollback' and #find('actor','appear')==1 and #find('removed')==0)
rows={}; tick(nil,nil,2)
assert(find('reset')[1].reason=='game_changed' and find('frame')[1].game==2)
rows={}; me.area=3; tick(nil,nil,2)
assert(find('reset')[1].reason=='area_changed' and #find('item','appear')==1)

-- Native bindings can return zero results for missing client state.
rows={}; game.trade_trace=function() end; animations.player=nil
states[100],states[106],states[11]=nil,nil,nil
tick(nil,nil,2)
first=find('frame')[1]
assert(first.client_frame==1 and first.phase256==nil and first.health_potion_active==nil,
  'missing trade clock falls back to net clock; unavailable readings stay nil')
assert(#find('actor','change')==1 and find('actor','change')[1].chilled==nil,
  'false and unavailable are distinct changes')
rows={}; game.net_trace=function() end; game.animation=function() end; game.stat=function() end
tick(nil,nil,2)
first=find('frame')[1]
assert(first.client_frame==nil and first.projection_percent==nil and first.experience==123,
  'nil array holes do not drop later schema columns')
assert(#find('actor','change')==1 and find('actor','change')[1].phase256==nil)
rows={}
local ally={id=8,type='monster',class_id=271,area=3,x=7,y=4,mode=1,alive=true,
  attackable=true,owner=1,mercenary=true,life_percent=100}
game.state=function() return false end
recorder:tick(me,{ally},{},'farm',2)
local ally_row=find('actor','appear')[1]
assert(ally_row and ally_row.id==8 and ally_row.mercenary==true and ally_row.hostile==false,
  'retain hirelings so attacks aimed at an ally are not attributed to the player')
assert(find('frame')[1].hostiles_seen==0 and find('frame')[1].actors_seen==1)

local receipts, latest = {{sequence=10,frame=80,opcode=149,reported_life=30,player=1}}, 10
game.vital_trace=function(limit)
  assert(limit>=0 and limit<=128)
  if limit==0 then return {},frame,latest end
  local result={}
  for i=math.max(1,#receipts-limit+1),#receipts do result[#result+1]=receipts[i] end
  return result,frame,latest
end
rows={}; tick(nil,nil,2)
assert(#find('vital')==0 and find('vital_cursor')[1].sequence==10,
  'baseline excludes historical receipts whose game is unknown')
receipts[2]={sequence=11,frame=81,opcode=149,reported_life=30,player=1}
receipts[3]={sequence=12,frame=81,opcode=24,reported_life=29}
latest=12; rows={}; tick(nil,nil,2)
local reports=find('vital')
assert(#reports==2 and reports[1].sequence==11 and reports[1].reported_life==30
  and reports[1].receipt_frame==81 and reports[2].opcode==24 and reports[2].player_id==nil,
  'unchanged HP is still a new receipt; multiple receipts retain order and optional identity')
rows={}; tick(nil,nil,2); assert(#find('vital')==0, 'each receipt is written once')
receipts={{sequence=15,frame=82,opcode=149,reported_life=28,player=1}}; latest=15
rows={}; me.area=4; tick(nil,nil,2)
assert(find('vital_gap')[1].first_sequence==13 and find('vital_gap')[1].last_sequence==14
  and find('vital')[1].sequence==15 and #find('vital_cursor')==0,
  'ring overwrite is explicit and area changes retain the process cursor')
receipts={{sequence=16,frame=1,opcode=149,reported_life=40,player=1}}; latest=16
rows={}; tick(nil,nil,3)
assert(#find('vital')==0 and find('vital_cursor')[1].reason=='game_changed',
  'a new game starts a fresh capture boundary even when player GUID is reused')
latest=0; receipts={}; rows={}; tick(nil,nil,3)
assert(find('vital_cursor')[1].sequence==0 and #find('vital_gap')==0,
  'unexpected sequence rollback resets explicitly rather than inventing receipts')
assert(actions==0, 'timeline never calls an action')

local intent={frame=90,player_id=1,mode=3,active=true,path_flags=32,path_index=0,path_count=2,
  velocity=1500,target_x=10,target_y=20,goal_x=12,goal_y=22,end_x=10,end_y=20,
  path_target={type_id=2,id=41},pending_action=1,queued_action=19,pending_type=2,pending_id=42}
game.motion=function() return intent end
rows={}; tick(nil,nil,3)
local motion=find('motion')[1]
assert(motion.available and motion.motion_frame==90 and motion.path_target_id==41 and motion.pending_id==42,
  'native path and deferred target identities remain distinct')
rows={}; intent.frame=91; tick(nil,nil,3)
assert(#find('motion')==0,'clock changes alone do not repeat unchanged intent')
rows={}; intent.active=false; intent.path_target=nil; tick(nil,nil,3)
motion=find('motion')[1]
assert(motion.active==false and motion.path_target_id==nil and motion.pending_id==42,
  'inactive and missing identity must replace previous values')
rows={}; game.motion=function() return nil,'no path' end; tick(nil,nil,3)
motion=find('motion')[1]
assert(motion.available==false and motion.reason=='no path' and motion.end_x==nil,
  'unavailable state clears every stale path field')
rows={}; tick(nil,nil,3); assert(#find('motion')==0)
rows={}; tick(nil,nil,4); assert(#find('motion')==1,'new game restarts intent capture')
rows={}; game.motion=function() end; tick(nil,nil,4)
assert(find('motion')[1].reason==nil and find('motion')[1].available==false,
  'zero-result native query does not invent a reason')
assert(intent.motion_frame==nil and actions==0,'motion observation neither mutates snapshots nor acts')
-- The live harness owns columns.command for outgoing requests/results. Incoming
-- evidence must survive that override without changing the outgoing CSV contract.
local outgoing_columns={'game_ms','wall_ms','client_frame','game','sequence','phase',
  'name','state','caller','count','a1','a2','a3','a4'}
observations.columns.command=outgoing_columns
local outgoing_header=table.concat(outgoing_columns,',')
local commands, command_latest = {}, 20
game.command_trace=function(limit)
  assert(limit>=0 and limit<=128)
  if limit==0 then return {},frame,command_latest end
  local result={}
  for i=math.max(1,#commands-limit+1),#commands do result[#result+1]=commands[i] end
  return result,frame,command_latest
end
rows={}; tick(nil,nil,4)
assert(find('incoming_command_cursor')[1].sequence==20 and #find('incoming_command')==0)
commands={
  {sequence=21,game=50,frame=90,opcode=108,monster=7,action=10,target_type=0,target=1,
    observed_available=true,observed_phase256=128,observed_sequence=false},
  {sequence=22,game=50,frame=90,opcode=108,monster=7,action=10,target_type=0,target=1,
    observed_available=true,observed_phase256=128,observed_sequence=false},
  {sequence=23,game=50,frame=90,opcode=149,reported_life=30,player=1},
  {sequence=24,game=51,frame=1,opcode=109,monster=8,x=12,y=13,observed_available=false},
}
command_latest=24; rows={}; tick(nil,nil,5)
local command_rows=find('incoming_command')
assert(#command_rows==4 and command_rows[1].sequence==21 and command_rows[2].sequence==22
  and command_rows[3].reported_life==30 and command_rows[4].receipt_game==51
  and command_rows[1].receipt_game==50 and command_rows[4].game==5
  and command_rows[4].receipt_frame==1 and command_rows[4].observed_available==false
  and command_rows[4].observed_phase256==nil and command_rows[1].observed_sequence==false,
  'repeat commands and interleaved HP retain receipt order and native game identity across reset')
assert(commands[1].receipt_game==nil and commands[1].receipt_frame==nil,'do not mutate native snapshots')
rows={}; tick(nil,nil,5); assert(#find('incoming_command')==0)
commands={{sequence=27,game=51,frame=3,opcode=107,monster=9,action=11,target_x=1,target_y=2,
  observed_available=false}}; command_latest=28; rows={}; me.area=6; tick(nil,nil,5)
local gaps=find('incoming_command_gap')
assert(#gaps==2 and gaps[1].first_sequence==25 and gaps[1].last_sequence==26
  and gaps[2].first_sequence==28 and gaps[2].last_sequence==28
  and find('incoming_command')[1].target_x==1 and #find('incoming_command_cursor')==0,
  'overwritten and trailing omitted windows are explicit; area changes retain cursor')
command_latest=0; commands={}; rows={}; tick(nil,nil,5)
assert(find('incoming_command_cursor')[1].sequence==0 and #find('incoming_command_gap')==0)
assert(actions==0,'command stream remains diagnostic')
rows={}
recorder.emit('command',{100,500,10,5,1,'request','cast','fight','fixture.lua:1',2,'38','7'})
local outgoing=find('command')[1]
assert(outgoing.name=='cast' and outgoing.phase=='request' and outgoing.a1=='38'
  and outgoing.a2=='7' and outgoing.receipt_game==nil and #find('incoming_command')==0,
  'outgoing harness rows retain their existing positional schema')
assert(observations.columns.command==outgoing_columns
  and table.concat(observations.columns.command,',')==outgoing_header,
  'incoming capture leaves outgoing observed-command.csv header unchanged')

-- A training run leaves the heavy tables out, unread.
local lean_rows = {}
local lean = observations.new(function(kind, row)
  local named = {}
  for i,name in ipairs(observations.columns[kind]) do named[name]=row[i] end
  lean_rows[#lean_rows+1] = {kind=kind,fields=named}
end, {skip={actor=true,missile=true,motion=true,incoming_command=true}})
local units_fn, trace_fn, motion_fn = game.units, game.command_trace, game.motion
game.units = function() error('skipped missiles are not read') end
game.command_trace = function() error('skipped commands are not read') end
game.motion = function() error('skipped motion is not read') end
monster.owner, monster.attackable, monster.alive = -1, true, true
me.area = 2
lean:tick(me, {monster}, {item}, 'farm', 9)
local kinds = {}
for _,row in ipairs(lean_rows) do kinds[row.kind] = (kinds[row.kind] or 0) + 1 end
local lean_frame
for _,row in ipairs(lean_rows) do if row.kind=='frame' then lean_frame=row.fields end end
assert(lean_frame and kinds.actor==nil and kinds.missile==nil and kinds.motion==nil
  and kinds.incoming_command==nil and kinds.incoming_command_cursor==nil and kinds.item==1,
  'skipped tables emit nothing; frame and items remain')
assert(lean_frame.hostiles_seen==1 and lean_frame.actors_seen==1 and lean_frame.missiles_seen==nil
  and lean_frame.items_seen==1, 'frame counts stay; an unread missile count is unavailable')
game.units, game.command_trace, game.motion = units_fn, trace_fn, motion_fn

-- The ground ledger: one 'seen' an item, a judgement only when it changes and at most
-- eight of them, and the pickup, for items by her pack and for gold by a request.
do
  local ledger = {}
  local recorder = observations.new(function(kind, row)
    if kind ~= 'ground' then return end
    local named = {}
    for i,name in ipairs(observations.columns.ground) do named[name]=row[i] end
    ledger[#ledger+1] = named
  end, {skip={actor=true,missile=true,motion=true,incoming_command=true}})
  local saved_town, saved_me, saved_units = town, game.me, game.units
  game.units = function() error('the ledger reads the units it is given') end
  town = {sell_value=function(item) return item.code=='jav' and 40 or nil end}
  game.me = function() return me end
  me.level = 4
  local jav = {id=60,class_id=5,code='jav',location='ground',x=5,y=4,quantity=20,max_stack=80,width=1,height=3,quality=2}
  local gold = {id=61,code='gld',location='ground',x=4,y=4}
  local function events(kind, id)
    local n = 0
    for _,row in ipairs(ledger) do if row.event==kind and (not id or row.id==id) then n=n+1 end end
    return n
  end
  recorder:tick(me, {}, {}, 'farm', 11)
  recorder:ground(me, {jav, gold})
  recorder:ground(me, {jav, gold})
  assert(events('seen')==2 and ledger[1].quote==40 and ledger[1].stack_quote==160 and ledger[1].level==4
    and ledger[2].quote==nil and ledger[2].reason==nil,'an item is seen once, with both quotes; gold has no quote')
  local terms = {quote=160,opening=false,min_sale=60,per_cell=60}
  for _=1,20 do recorder:loot('judged', jav, false, 'under the per-cell price', terms, {radius=12}) end
  assert(events('judged',60)==1,'the same judgement is written once')
  local judged
  for _,row in ipairs(ledger) do if row.event=='judged' then judged=row end end
  assert(judged.decision=='declined' and judged.min_sale==60 and judged.per_cell==60 and judged.opening==false
    and judged.radius==12,'a judgement carries the thresholds in force')
  for i=1,20 do recorder:loot('judged', jav, i%2==0, i%2==0 and 'to sell' or 'no room') end
  assert(events('judged',60)==8,'a flipping judgement is bounded')
  recorder:loot('requested', gold, true, 'sent', {attempts=1}, {radius=12})
  recorder:tick(me, {}, {{id=60,class_id=5,location='container',page=0,code='jav'}}, 'farm', 11)
  recorder:ground(me, {})
  assert(events('picked',60)==1 and events('picked',61)==1,'items reach her pack, requested gold leaves the ground')
  recorder:loot('picked', jav, true, 'carried')
  assert(events('picked')==2,'a pickup is written once')
  recorder:tick(me, {}, {}, 'farm', 12)
  recorder:ground(me, {jav})
  assert(events('seen',60)==2,'a new game starts a new ledger')
  town, game.me, game.units, me.level = saved_town, saved_me, saved_units, nil
end



game,charon,act=previous_game,previous_charon,previous_act
package.loaded['lib.observations']=previous_module
print('observation timeline checks passed')
