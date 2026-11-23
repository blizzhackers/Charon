-- Raw client timeline, before policy actions; no damage attribution or inference.
--   local recorder = require('lib.observations').new(function(kind, row) ... end)
--   recorder:tick(me, monsters, items, state, game_number)
--   require('lib.observations').new(emit, {skip={actor=true, missile=true}})
-- `skip` leaves tables out unread: actor, missile, motion, incoming_command. The frame
-- row still counts hostiles and actors; missiles_seen is then unavailable.
-- Rows are positional: use #observations.columns[kind], never #row (nil is unavailable).
--
-- The ground ledger (table `ground`): what lay on the ground and what lib/loot made of it.
--   recorder:ground(me, game.units('item'))    -- after tick: 'seen' once an item, 'picked'
--   require('lib.loot').trace = function(...) recorder:loot(...) end
-- An item gives one 'seen' row, at most GROUND_ROWS 'judged' rows (one each time
-- loot's decision or reason changes) and as many 'requested' and 'abandoned' rows,
-- and one 'picked' row: bounded however long she stands beside it.
local world = require 'lib.world'
local observations = {}
observations.__index = observations

local prefix = {'game_ms','wall_ms','client_frame','game','epoch'}
local animation = {'phase256','speed256','cycle256','record_frames','action_kind',
  'sequence','ordinary_valid','sequence_phase256','sequence_speed256','sequence_cycle256',
  'sequence_remaining256','sequence_mode','markers','attack_target_known','attack_target_type','attack_target_id'}
local function columns(fields, animated)
  local result = {}
  for _, name in ipairs(prefix) do result[#result+1] = name end
  for _, name in ipairs(fields) do result[#result+1] = name end
  if animated then for _, name in ipairs(animation) do result[#result+1] = name end end
  return result
end
observations.columns = {
  frame = columns({'area','player_id','mode','x','y','alive','life','max_life','mana','max_mana',
    'stamina','max_stamina','experience','gold','stash_gold','state','in_town',
    'health_potion_active','mana_potion_active','projection_percent',
    'hostiles_seen','actors_seen','missiles_seen','items_seen'}, true),
  actor = columns({'event','id','class_id','area','x','y','mode','alive','life_percent',
    'hostile','attackable','owner','npc','mercenary',
    'unique','superunique','champion','minion','boss','enchants','chilled'}, true),
  missile = columns({'event','id','class_id','area','owner_type','owner','x','y','mode',
    'ground_fire','ground_size'}),
  item = columns({'event','id','class_id','location','grid_x','grid_y','page','body_location',
    'code','quantity','max_stack'}),
  removed = columns({'kind','id','reason'}),
  reset = columns({'reason','area','player_id'}),
  incoming_command = columns({'sequence','receipt_game','receipt_frame','opcode','monster','action','param',
    'param2','target_type','target','target_x','target_y','x','y','hp_percent128','reported_life','player',
    'observed_available','observed_class_id','observed_mode','observed_phase256','observed_speed256',
    'observed_cycle256','observed_record_frames','observed_sequence','observed_ordinary_valid'}),
  incoming_command_cursor = columns({'sequence','reason'}),
  incoming_command_gap = columns({'first_sequence','last_sequence'}),
  vital = columns({'sequence','receipt_frame','opcode','reported_life','player_id'}),
  vital_cursor = columns({'sequence','reason'}),
  vital_gap = columns({'first_sequence','last_sequence'}),
  ground = columns({'event','id','class_id','code','quality','width','height','quantity','max_stack',
    'area','x','y','distance','level','in_town','quote','stack_quote','decision','reason',
    'opening','min_sale','per_cell','radius','attempt'}),
  motion = columns({'available','reason','motion_frame','player_id','mode','active',
    'path_flags','path_index','path_count','velocity','target_x','target_y','goal_x','goal_y',
    'waypoint_x','waypoint_y','end_x','end_y','path_target_type','path_target_id',
    'pending_action','queued_action','pending_type','pending_id'}),
}

-- Existing client states: combat.lua uses healthpot=100, manapot=106, cold=11.
local HEALTH_POTION, MANA_POTION, COLD, HP_PROJECTION = 100, 106, 11, 74
-- Rows of each event kind kept for one ground item: loot judges an item every tick,
-- and a reason can flip (free cells, the potion cap) while she stands beside it.
local GROUND_ROWS = 8
-- A gold pile leaves no item behind: one that goes from the ground after a
-- request, while she is this near where it lay, was picked up.
local GOLD_REACH = 6
local function query(fn, ...)
  if fn then return fn(...) end
end
local function numbers(list, markers)
  if not list then return nil end
  local parts = {}
  for i, value in ipairs(list) do
    parts[i] = markers and (tostring(value.frame)..':'..tostring(value.kind)) or tostring(value)
  end
  return table.concat(parts, ';')
end
local function animate(fields, kind, id)
  local snapshot = query(game.animation, kind, id)
  if snapshot then
    for _, name in ipairs(animation) do fields[name] = snapshot[name] end
    -- Sequences have no ordinary markers; do not invent a damage event for them.
    fields.markers = numbers(snapshot.markers, true)
  end
end
local function equal(a, b)
  for key, value in pairs(a) do if b[key] ~= value then return false end end
  for key, value in pairs(b) do if a[key] ~= value then return false end end
  return true
end

function observations.new(emit, options)
  assert(type(emit) == 'function', 'observations needs an emitter')
  return setmetatable({emit=emit, epoch=0, actors={}, missiles={}, items={},
    ground_items={}, ground_present={}, skip=options and options.skip or {}}, observations)
end

function observations:write(kind, fields)
  local row = {}
  for i, name in ipairs(observations.columns[kind]) do
    local value = fields[name]
    if value == nil then value = self.context[name] end
    row[i] = value
  end
  self.emit(kind, row)
end

function observations:changes(kind, previous, current)
  for id, fields in pairs(current) do
    local old = previous[id]
    if not old or not equal(old, fields) then
      local event = not old and 'appear' or 'change'
      if kind == 'actor' and old and old.class_id == fields.class_id
        and old.alive == true and fields.alive == false then event = 'dead' end
      fields.event = event
      self:write(kind, fields)
      fields.event = nil
    end
  end
  for id in pairs(previous) do
    if not current[id] then self:write('removed', {kind=kind,id=id,reason='not_client_held'}) end
  end
end

-- One process cursor spans games: receipt_game is native identity, not recorder context.
function observations:commands()
  if not game.command_trace then return end
  local _, _, latest = game.command_trace(0)
  if self.command_sequence == nil or latest < self.command_sequence then
    self:write('incoming_command_cursor', {sequence=latest,reason='capture started or sequence reset'})
    self.command_sequence = latest
    return
  end
  if latest == self.command_sequence then return end
  local events
  events, _, latest = game.command_trace(math.min(128, latest-self.command_sequence))
  for _, event in ipairs(events) do
    if event.sequence > self.command_sequence then
      if event.sequence > self.command_sequence + 1 then
        self:write('incoming_command_gap', {first_sequence=self.command_sequence+1,last_sequence=event.sequence-1})
      end
      local fields = {}
      for _, name in ipairs(observations.columns.incoming_command) do
        if name ~= 'game' and name ~= 'client_frame' then fields[name] = event[name] end
      end
      fields.receipt_game, fields.receipt_frame = event.game, event.frame
      self:write('incoming_command', fields)
      self.command_sequence = event.sequence
    end
  end
  if latest > self.command_sequence then
    self:write('incoming_command_gap', {first_sequence=self.command_sequence+1,last_sequence=latest})
    self.command_sequence = latest
  end
end

function observations:vitals(reset)
  if not game.vital_trace then return end
  local _, _, latest = game.vital_trace(0)
  if self.vital_sequence == nil or reset or latest < self.vital_sequence then
    -- Reports before capture began cannot be assigned to this recorder's game.
    self:write('vital_cursor', {sequence=latest,reason=reset or 'capture started or sequence reset'})
    self.vital_sequence = latest
    return
  end
  if latest == self.vital_sequence then return end
  local events
  events, _, latest = game.vital_trace(math.min(128, latest-self.vital_sequence))
  for _, event in ipairs(events) do
    if event.sequence > self.vital_sequence then
      if event.sequence > self.vital_sequence + 1 then
        self:write('vital_gap', {first_sequence=self.vital_sequence+1,last_sequence=event.sequence-1})
      end
      self:write('vital', {sequence=event.sequence,receipt_frame=event.frame,opcode=event.opcode,
        reported_life=event.reported_life,player_id=event.player})
      self.vital_sequence = event.sequence
    end
  end
  if latest > self.vital_sequence then
    self:write('vital_gap', {first_sequence=self.vital_sequence+1,last_sequence=latest})
    self.vital_sequence = latest
  end
end

-- Native intent is evidence, not proof that a script request still owns the path.
function observations:motion()
  if not game.motion then return end
  local snapshot, reason = game.motion()
  local fields = {available=snapshot ~= nil,reason=reason}
  if snapshot then
    for _, name in ipairs(observations.columns.motion) do
      if name ~= 'client_frame' and name ~= 'motion_frame' then fields[name] = snapshot[name] or fields[name] end
    end
    fields.active = snapshot.active -- preserve false
    fields.path_target_type = snapshot.path_target and snapshot.path_target.type_id
    fields.path_target_id = snapshot.path_target and snapshot.path_target.id
  end
  if not self.motion_seen or not equal(self.motion_seen, fields) then
    self.motion_seen = fields
    local row = {}
    for name, value in pairs(fields) do row[name] = value end
    row.motion_frame = snapshot and snapshot.frame
    self:write('motion', row)
  end
end

function observations:tick(me, monsters, items, state, game_number)
  local _, frame = query(game.trade_trace, 0)
  if frame == nil then _, frame = query(game.net_trace, 0) end
  local reason
  if not self.started then reason = 'start'
  elseif game_number ~= self.game_number then reason = 'game_changed'
  elseif me.id ~= self.player_id then reason = 'player_changed'
  elseif frame and self.frame and frame < self.frame then reason = 'frame_rollback'
  elseif me.area ~= self.area then reason = 'area_changed' end
  if reason then
    self.epoch = self.epoch + 1
    self.actors, self.missiles, self.items = {}, {}, {}
    self.motion_seen = nil
    -- Item identities last a game; the ledger keeps them across areas.
    if reason ~= 'area_changed' then self.ground_items, self.ground_present = {}, {} end
  end
  self.started, self.game_number, self.player_id, self.frame, self.area = true, game_number, me.id, frame, me.area
  self.context = {game_ms=query(charon.now),wall_ms=query(charon.wall),client_frame=frame,
    game=game_number,epoch=self.epoch}
  if reason then self:write('reset', {reason=reason,area=me.area,player_id=me.id}) end
  local skip = self.skip
  if not skip.incoming_command then self:commands() end
  self:vitals(reason ~= 'area_changed' and reason or nil)
  if not skip.motion then self:motion() end

  local actors, missiles, owned = {}, {}, {}
  local hostiles_seen, actors_seen, missiles_seen, items_seen = 0, 0, 0, 0
  for _, unit in ipairs(monsters) do
    local hostile = world.hostile(unit)
    local old = self.actors[unit.id]
    if hostile then hostiles_seen = hostiles_seen + 1 end
    if skip.actor then
      if hostile or unit.mercenary then actors_seen = actors_seen + 1 end
    -- Admission is hostile-only; a retained actor can change allegiance or die in view.
    -- A nearby hireling can be the attack's target; retain it for attribution checks.
    elseif hostile or unit.mercenary or (old and old.class_id == unit.class_id) then
      local fields = {id=unit.id,class_id=unit.class_id,area=unit.area,x=unit.x,y=unit.y,
        mode=unit.mode,alive=unit.alive,life_percent=unit.life_percent,hostile=hostile,
        attackable=unit.attackable,owner=unit.owner,npc=unit.npc,mercenary=unit.mercenary,unique=unit.unique,
        superunique=unit.superunique,champion=unit.champion,minion=unit.minion,boss=unit.boss,
        enchants=numbers(unit.enchants),chilled=query(game.state,'monster',unit.id,COLD)}
      animate(fields, 'monster', unit.id)
      actors[unit.id], actors_seen = fields, actors_seen + 1
    end
  end
  for _, unit in ipairs(skip.missile and {} or game.units('missile')) do
    missiles[unit.id] = {id=unit.id,class_id=unit.class_id,area=unit.area,
      owner_type=unit.owner_type,owner=unit.owner,x=unit.x,y=unit.y,mode=unit.mode,
      ground_fire=unit.ground_fire,ground_size=unit.ground_size}
    missiles_seen = missiles_seen + 1
  end
  for _, item in ipairs(items) do
    owned[item.id] = {id=item.id,class_id=item.class_id,location=item.location,
      grid_x=item.grid_x,grid_y=item.grid_y,page=item.page,body_location=item.body_location,
      code=item.code,quantity=item.quantity,max_stack=item.max_stack}
    items_seen = items_seen + 1
  end
  if skip.missile then missiles_seen = nil end
  local fields = {area=me.area,player_id=me.id,mode=me.mode,x=me.x,y=me.y,alive=me.alive,
    life=me.life,max_life=me.max_life,mana=me.mana,max_mana=me.max_mana,stamina=me.stamina,
    max_stamina=me.max_stamina,experience=me.experience,gold=me.gold,stash_gold=me.stash_gold,
    state=state,in_town=me.in_town,health_potion_active=query(game.state,'player',me.id,HEALTH_POTION),
    mana_potion_active=query(game.state,'player',me.id,MANA_POTION),
    projection_percent=query(game.stat,'player',me.id,HP_PROJECTION),hostiles_seen=hostiles_seen,
    actors_seen=actors_seen,missiles_seen=missiles_seen,items_seen=items_seen}
  animate(fields, 'player', me.id)
  self:write('frame', fields)
  self:changes('actor', self.actors, actors)
  self:changes('missile', self.missiles, missiles)
  self:changes('item', self.items, owned)
  self.actors, self.missiles, self.items = actors, missiles, owned
end

local function distance(me, x, y)
  if not (me and me.x and x) then return nil end
  return math.sqrt((me.x-x)^2 + (me.y-y)^2)
end

-- The ledger's entry for a ground item, made (with its 'seen' row) the first time.
-- The quote is the client's own (town.sell_value), asked here rather than through
-- lib/loot, whose short-lived quote cache must not change for being recorded.
function observations:ground_entry(item, me)
  local entry = self.ground_items[item.id]
  if entry then return entry end
  entry = {judged=0, requested=0, abandoned=0, code=item.code, area=me and me.area, x=item.x, y=item.y}
  self.ground_items[item.id] = entry
  local quote, stack_quote
  if town and town.sell_value and item.code ~= 'gld' then
    local ok, value = pcall(town.sell_value, item)
    if ok then quote = value end
  end
  -- As lib/loot reckons a stack: by what a full one fetches.
  stack_quote = quote
  if quote and (item.max_stack or 0) > 0 and (item.quantity or 0) > 0 and item.quantity < item.max_stack then
    stack_quote = quote * item.max_stack / item.quantity
  end
  self:write('ground', {event='seen',id=item.id,class_id=item.class_id,code=item.code,quality=item.quality,
    width=item.width,height=item.height,quantity=item.quantity,max_stack=item.max_stack,area=me and me.area,
    x=item.x,y=item.y,distance=distance(me,item.x,item.y),level=me and me.level,in_town=me and me.in_town,
    quote=quote,stack_quote=stack_quote,reason=quote==nil and item.code~='gld' and 'no quote' or nil})
  return entry
end

-- Each frame, after tick: new ground items, and those that left the ground for her pack.
function observations:ground(me, units)
  local present = {}
  for _, item in ipairs(units) do
    if item.location == 'ground' and item.id then
      present[item.id] = true
      self:ground_entry(item, me)
    end
  end
  for id in pairs(self.ground_present) do
    local entry = self.ground_items[id]
    if not present[id] and entry and not entry.picked then
      local owned = self.items[id]
      local away = distance(me, entry.x, entry.y)
      if owned or (entry.code == 'gld' and entry.requested > 0 and me.area == entry.area
        and away and away <= GOLD_REACH) then
        entry.picked = true
        self:write('ground', {event='picked',id=id,code=entry.code,area=me.area,distance=away,level=me.level,
          in_town=me.in_town,reason=owned and 'carried' or 'gold left the ground after a request'})
      end
    end
  end
  self.ground_present = present
end

-- lib/loot's account of an item (loot.trace): what it decided and why, a request, an
-- abandonment, a pickup it saw carried. A judgement is written only when it changes.
function observations:loot(event, item, wanted, reason, terms, picker)
  if not self.context or not item or not item.id then return end
  local entry = self.ground_items[item.id]
  if event == 'judged' then
    if entry and entry.decided == wanted and entry.reason == reason then return end
  elseif event == 'picked' then
    if not entry or entry.picked then return end
  end
  local me = game.me and game.me()
  entry = entry or self:ground_entry(item, me)
  local count
  if event == 'judged' then
    entry.decided, entry.reason = wanted, reason
    entry.judged = entry.judged + 1; count = entry.judged
  elseif event == 'requested' then
    entry.requested = entry.requested + 1; count = entry.requested
  elseif event == 'abandoned' then
    entry.abandoned = entry.abandoned + 1; count = entry.abandoned
  elseif event == 'picked' then
    entry.picked = true; count = 1
  end
  if not count or count > GROUND_ROWS then return end
  local fields = {event=event,id=item.id,class_id=item.class_id,code=item.code,quality=item.quality,
    width=item.width,height=item.height,quantity=item.quantity,max_stack=item.max_stack,
    area=me and me.area,x=item.x,y=item.y,distance=me and distance(me,item.x,item.y),level=me and me.level,
    in_town=me and me.in_town,decision=wanted and 'wanted' or 'declined',reason=reason,
    radius=picker and picker.radius}
  if event == 'requested' then
    fields.attempt = terms and terms.attempts
  elseif terms then
    fields.quote, fields.opening, fields.min_sale, fields.per_cell = terms.quote, terms.opening, terms.min_sale, terms.per_cell
  end
  self:write('ground', fields)
end

return observations
