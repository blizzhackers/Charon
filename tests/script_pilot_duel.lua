-- Same-frame execution and actions legal in a Normal Andariel duel.
package.path = 'scripts/?.lua;' .. package.path
charon, game, act, map = {}, {}, {}, {}
local duel = require 'pilot.duel'
local arms, builds = require('pilot.arms'), require('lib.builds')
assert(not pcall(arms.resolve, builds, 'sorceress', 'sprint+duel'))
assert(arms.resolve(builds, 'sorceress', 'sprint+andyfinish+duel').time_boss_attacks)

local me = {id=1, alive=true, area=37, difficulty=0, mode=1, x=104.5, y=100.5,
  stamina=100, max_stamina=100, life=100, max_life=100}
local boss = {type='monster', id=9, alive=true, owner=-1, attackable=true, class_id=156,
  area=37, mode=4, x=100.5, y=100.5, life_percent=60}
local frame, now, moves, revision, held, declined, blocked = 200, 0, 0, 5
local swing = {ordinary_valid=true, attack_target_known=true, attack_target_type=0, attack_target_id=1,
  phase256=0, speed256=256, markers={{frame=9, kind=1}}}
local fan = {sequence=true, sequence_mode=7, sequence_speed256=256, sequence_cycle256=4608, sequence_phase256=0}
local animation = swing
charon.wall = function() return now end
charon.game_id = function() return 42 end
charon.client_frame = function() return frame end
game.unit = function(kind, id) assert(kind == 'monster' and id == boss.id) return boss end
game.animation = function() return animation end
local function motion()
  local m = {game_id=42, frame=frame, area=37, player_id=1, map_revision=revision, pending_action=0,
    queued_action=0, target_token_present=false, active=held ~= nil, mode=me.mode}
  if held then
    m.path_index, m.path_count = 0, 1
    for _, key in ipairs({'goal','target','end','waypoint'}) do m[key..'_x'], m[key..'_y'] = held.x, held.y end
  end
  return m
end
game.motion = motion
act.ready = function() return true end
act.move_observed = function(x, y, walk)
  assert(walk == false)
  moves = moves + 1
  if declined then return true, {status='other_goal'} end
  me.mode, held = 3, {x=x,y=y}
  return true, {x=x,y=y,walk=false,status='active_exact',same_context=true,matched_before=false,
    player_id=1,area=37,frame=frame,game_id=42,map_revision=revision,motion=motion()}
end
map.line_of_sight = function() return true end
map.passage = function(t)
  if not blocked then
    return {direct=true,x=t.x,y=t.y,capture_frame=frame,game_id=42,player_id=1,
      map_revision=revision,area=37,start_x=me.x,start_y=me.y}
  end
end
local checked = 0
map.missile_losses = function(lanes, x, y, travel, points)
  assert(#lanes == 9 and lanes[1].release_fraction == .2 and lanes[9].release_fraction == .52)
  assert(math.abs(lanes[5].to_y-boss.y) < .001 and lanes[5].to_x > boss.x)
  checked = checked + 1
  local t = {1}
  for i=2,#points do t[i]=0 end
  return t
end
map.missile_loss = function(lanes)
  assert(#lanes == 1 and lanes[1].source ~= boss.id)
  return 1
end
local neural = {forecast_deadline=10, rank=function() return 1, {1,0,0} end}
local c = {neural=neural, ground_clear=function() return true end, is_pinned=function() return false end,
  observe_missiles=function() end, missiles={}, missile_lanes={}, monsters=function() return {boss} end,
  hostiles=function() return {boss} end}
local d = duel.new(c, .6)
local function step(dt)
  frame = frame + (dt or 1)
  return d:step(me, 9, 10)
end

swing.attack_target_id = 99
assert(not step())
swing.attack_target_id = 1
swing.markers[1].kind = 2
assert(not step())
swing.markers[1].kind = 1
now = 10
assert(not step())
now = 0
blocked = true
assert(not step() and moves == 0)
blocked = false
c.plan, c.ordinary_retreat = {}, {}
assert(step() and moves == 1 and held.x == 106 and not c.plan and not c.ordinary_retreat)
me.x, swing.phase256 = 105, 256
assert(step() and moves == 1, 'retain only the matching motion')
me.x, swing.phase256, revision = 105.25, 512, 6
assert(not step() and not d.track.leg and moves == 1, 'a revised map invalidates the held leg')
me.x, me.mode, held, declined = 104.5, 1, nil, true
c.plan = {}
swing.phase256 = 0
assert(step(2) and moves == 2 and not d.track.leg and c.plan, 'no ownership without proof')
swing.phase256 = 256
assert(not step() and moves == 2, 'one request per marker')
declined = false

boss.mode, animation = 14, fan
fan.sequence_phase256 = 256
assert(not step(2) and checked == 0, 'missing start cannot establish a spray heading')
fan.sequence_phase256 = 0
c.missile_lanes = {{source=boss.id,kind=32},{source=3,kind=32}}
assert(not step() and checked == 1 and moves == 2, 'other missile owners retain their veto')
c.missile_lanes = {{source=boss.id,kind=32}}
assert(step(2) and checked == 2 and moves == 3)
me.mode, held, c.missile_lanes = 1, nil, {}

-- A spell is due late in the observed recovery. Wait only for this
-- boss and frame, with no company and a scored wait action.
boss.mode = 1
for i=0,6 do assert(not step()) end
local actions = {{name='Charged Bolt', attack=true, skill={}, target_damage=10},
  {name='wait'}, {name='Static Field', attack=true, skill={}, target_damage=80}}
local function rank() return neural:rank(actions, {}, c, me, boss, false) end
assert(rank() == 2)
c.boss_last = boss.id
assert(rank() == 1)
c.boss_last = nil
frame = frame + 1
assert(rank() == 1, 'expired reservation')
require('lib.value').life = function() return 1024 end
assert(not step(2))
assert(rank() == 3)
me.life = 40
assert(rank() == 1, 'preserve a recovery decision at low life')

-- The scorer wanted to move. A lethal bolt beats a pulse on the last
-- sliver, even though the bolt itself would remove over 11% of it.
me.life, boss.life_percent = 100, .78
actions[3].target_damage = 1
neural.forecast_deadline = 10
assert(d:prefer(me, boss, actions, 2, {1,0,0}, 10) == 1, 'credit each spell only its own damage')
actions[3].target_damage = 0
assert(d:prefer(me, boss, actions, 2, {1,0,0}, 10) == 1, 'a pulse out of range cannot finish')
actions[3].target_damage = 10
boss.life_percent = 8
assert(d:prefer(me, boss, actions, 2, {1,0,0}, 10) == 3, 'prefer a pulse at equal damage')
