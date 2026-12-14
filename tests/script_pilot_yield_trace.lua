package.path = 'scripts/?.lua;' .. package.path
local trace = require('pilot.yield_trace')
local neural = require('lib.neural_combat')
local arms = require('pilot.arms')

local stock = {}
local builds = {for_class = function(_, variant) assert(variant == nil); return stock end}
assert(arms.resolve(builds, 'sorceress') == stock)
local build, active = arms.resolve(builds, 'sorceress', 'yieldtrace')
assert(build.yield_trace and active[1] == 'yieldtrace' and next(stock) == nil)

local records, client_frame, game_id, wall, ready, player, target, current, unit_calls, animation_calls
local original_print = print
print = function(line)
  local event = line:match('^yieldtrace v1|([^|]+)')
  if not event then return end
  local row = {event = event}
  for key, val in line:gmatch('|(%w[%w_]*)=([^|]+)') do row[key] = tonumber(val) or val end
  records[#records + 1] = row
end

charon = {
  now = function() return client_frame * 40 end,
  frame = function() return client_frame + 1000 end,
  wall = function() return wall end,
  game_id = function() return game_id end,
}
game = {
  ready = function() return ready end,
  me = function() return player end,
  trade_trace = function(limit) assert(limit == 0); return {}, client_frame end,
  unit = function(kind, id)
    assert(kind == 'monster' and id == 202)
    unit_calls = unit_calls + 1
    return target
  end,
  animation = function(kind, id)
    assert(kind == 'player' and id == 7)
    animation_calls = animation_calls + 1
    return {ordinary_valid = true, cycle256 = 3584, speed256 = 256,
      phase256 = (client_frame - current.frame) * 256, action_kind = client_frame == current.frame + 7 and 1 or 0}
  end,
  skill_damage = function() return {physical_min=0, physical_max=0, elemental_min=5, elemental_max=8} end,
  skill_info = function() return {element=2} end,
  monster_info = function() return nil end,
}
act = {
  cast_at = function(hand, unit, stand_still)
    assert(hand == 'right' and unit == target and stand_still)
    return current
  end,
}

local function receipt()
  return {started=true, frame=client_frame, player_id=7, area=3, target_type=1,
    target_id=202, skill_id=38, current_skill_id=38, after_mode=10, ordinary_valid=true,
    phase256=0, cycle256=3584, speed256=256}
end

local function setup()
  records, client_frame, game_id, wall, ready = {}, 100, 2, 3, true
  player = {id=7, class_id=1, type='player', name='Fixture', alive=true, mode=10,
    area=3, x=24.1250152587890625, y=35.75, right_skill=38}
  target = {id=202, class_id=19, type='monster', alive=true, attackable=true,
    owner=-1, area=3, x=28.9999847412109375, y=37.5, mode=4, life=280, max_life=300, life_percent=280/3}
  current, unit_calls, animation_calls = receipt(), 0, 0
  return trace.new()
end

local function dispatch(recorder, id, name)
  local controller, combat = setmetatable({yield_trace=recorder}, neural), {misses=0}
  local decision = {owner=controller, combat=combat, at=charon.now(), frame=charon.frame(),
    player=player.id, area=player.area, player_class=player.class_id, player_type=player.type,
    player_name=player.name, target=target.id, target_class=target.class_id,
    target_type=target.type, target_area=target.area,
    action={name=name or 'Charged Bolt', attack=true, skill={id=id or 38, level=7}}}
  assert(controller:execute(combat, player, target, decision))
  assert(not controller:execute(combat, player, target, decision))
  assert(combat.misses == (current.started and 1 or 0))
end

local recorder = setup()
current.started = false
dispatch(recorder)
assert(#records == 0)
current.started = true
current.skill_id, current.current_skill_id, player.right_skill = 47, 47, 47
dispatch(recorder, 47, 'Fire Ball')
assert(#records == 0)
current, player.right_skill = receipt(), 38
dispatch(nil)
assert(#records == 0 and unit_calls == 0)
dispatch(recorder)
local start = records[1]
assert(#records == 1 and start.event == 'start' and unit_calls == 0)
assert(start.game_id == 2 and start.frame == 100 and start.script_frame == 1100)
assert(start.target_id == 202 and start.target_class == 19 and start.hostile == 'true')
assert(start.bolts == 9 and start.estimated_per_bolt == 6.5)
assert(start.source_x == player.x and start.source_y == player.y)
assert(start.target_x == target.x and start.target_y == target.y)
assert(start.lock_frames == 13 and start.due == 113 and start.life == 280 and start.max_life == 300)
player.x, target.x = 999, 888
for frame = 100, 112 do
  client_frame = frame
  if frame == 108 then target.life, target.life_percent = 275, 275/3 end
  recorder:observe(8)
  recorder:observe(8) -- a repeated tick for the same native frame adds no sample
end
assert(#records == 1 and unit_calls == 13 and animation_calls == 13)
client_frame, player.mode = 113, 2 -- control already sent a new action at the boundary
recorder:observe(8)
local ending = records[2]
assert(ending.status == 'observed' and ending.reason == 'lock_end' and ending.end_frame == 113)
assert(ending.seq == start.seq and ending.frame == start.frame and ending.game_id == start.game_id)
assert(ending.marker_frame == 107 and ending.first_lower_frame == 108 and ending.samples == 14)
assert(ending.first_lower_life == 275 and ending.first_lower_max_life == 300)
assert(ending.last_alive == 'true' and ending.last_life == 275 and ending.last_frame == 113)
assert(animation_calls == 13 and unit_calls == 14)

recorder = setup()
dispatch(recorder)
for frame = 100, 112 do client_frame = frame; recorder:observe(8) end
client_frame = 113
current = receipt() -- next verified start resets the phase in the same mode by the time we observe
dispatch(recorder)
recorder:observe(8)
assert(records[2].event == 'start' and records[2].seq == 2)
assert(records[3].status == 'observed' and records[3].seq == 1 and records[3].last_frame == 113)
recorder:close('game_end')
assert(records[4].seq == 2 and records[4].samples == 1 and records[4].last_frame == 113)

local function opened()
  local rec = setup()
  rec:start(current, player, target, charon.frame(), 9, 6.5)
  rec:observe(8)
  client_frame = 101
  return rec
end

recorder = setup()
current.phase256 = 256
dispatch(recorder)
assert(records[2].status == 'censored' and records[2].reason == 'cast_timing' and unit_calls == 0)

recorder = opened()
target = nil
recorder:observe(8)
assert(records[2].status == 'missing' and records[2].last_frame == 100 and records[2].last_alive == 'true')
recorder:observe(8)
assert(#records == 2 and unit_calls == 2)

recorder = opened()
target.alive, target.life, target.life_percent = false, 0, 0
recorder:observe(8)
assert(records[2].status == 'dead' and records[2].last_alive == 'false' and records[2].last_life == 0)

recorder = opened()
player.mode, target.alive = 4, false
recorder:observe(8)
assert(records[2].status == 'censored' and records[2].reason == 'cast_interrupted')
assert(records[2].last_alive == 'false' and records[2].last_frame == 101)

for _, scenario in ipairs({
  {'target_identity', function() target.class_id = 20 end},
  {'target_alive_unknown', function() target.alive = nil end},
  {'frame_gap', function() client_frame = 102 end},
  {'frame_gap', function() client_frame = 99 end},
  {'context_changed', function() game_id = 3 end},
  {'context_changed', function() player.area = 4 end},
  {'context_changed', function() player.id = 8 end},
  {'not_ready', function() ready = false end},
  {'budget', function() wall = 8 end},
}) do
  recorder = opened()
  scenario[2]()
  recorder:observe(8)
  assert(records[2].status == 'censored' and records[2].reason == scenario[1], scenario[1])
  assert(records[2].last_alive == 'true' and records[2].last_frame == 100)
  assert(unit_calls == (scenario[1]:match('^target_') and 2 or 1))
end

recorder = opened()
local animation = game.animation
game.animation = function() local a = animation('player', 7); a.phase256 = 0; return a end
recorder:observe(8)
assert(records[2].reason == 'cast_interrupted') -- witnessed same-mode reset
game.animation = animation

recorder = setup()
target.life, target.max_life, target.life_percent = nil, nil, 88.25
recorder:start(current, player, target, charon.frame(), 9, 6.5)
recorder:observe(8)
client_frame, target.life_percent = 101, 87.75
recorder:observe(8)
recorder:close('game_end')
assert(records[1].life == '-' and records[1].life_pct == 88.25)
assert(records[2].reason == 'game_end' and records[2].first_lower_frame == 101 and records[2].last_life_pct == 87.75)
assert(records[2].first_lower_life == '-' and records[2].first_lower_life_pct == 87.75)

do
  local r = setup()
  current.target_type, current.target_id, current.x, current.y = nil, nil, 27, 36
  r:start(current, player, target, charon.frame(), 9, 6.5, {x=27,y=36})
  assert(records[1].aim_x == 27 and records[1].aim_y == 36 and records[1].target_id == target.id)
  for f=100,113 do
    client_frame, target.x = f, 30-(f-100)/4
    r:observe(8)
  end
  assert(records[2].status=='observed' and records[2].marker_x==28.25 and records[2].last_x==26.75)
  r:start(current, player, target, charon.frame(), 9, 6.5, {x=27,y=35})
  assert(records[4].reason=='receipt_context')
end

recorder = setup()
target.max_life, target.life_percent = 0, 0
for _ = 1, 3 do recorder:start(current, player, target, charon.frame(), 9, 6.5) end
assert(#records == 4 and records[4].reason == 'pending_limit' and records[4].samples == 0)
assert(records[1].max_life == '-' and records[1].life_pct == '-')
recorder:observe(8)
assert(unit_calls == 2 and animation_calls == 1)
recorder:close('game_end')
assert(#records == 6 and records[6].last_frame == 100)

recorder = setup()
current.speed256 = 1
recorder:start(current, player, target, charon.frame(), 9, 6.5)
recorder:observe(8)
assert(records[2].reason == 'lock_limit' and unit_calls == 0)

print = original_print
