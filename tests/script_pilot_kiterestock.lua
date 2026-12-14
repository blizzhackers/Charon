-- The farm must use a naturally completed, exact potion strafe on its own tick.
package.path = 'scripts/?.lua;' .. package.path
local arms = require 'pilot.arms'
local builds = require 'lib.builds'
local PW = dofile('tests/pilot_world.lua')

local build, active = arms.resolve(builds, 'sorceress', 'level12+kiterestock')
assert(build.potion_kite and build.post_kite_reset and #active == 1 and active[1] == 'kiterestock')
assert(not arms.resolve(builds, 'sorceress', 'level12+potionkite').post_kite_reset)

local function run(options)
  local area = PW.COLD_PLAINS
  local variant = options.variant or 'level12+kiterestock'
  return PW.run('scripts/game/pilot.lua', {area=area, frames=35,
    store={['act1.build']=variant, ['act1.Diff.waypoints_read']=true},
    setup=function(w)
      w.me.stamina, w.me.max_stamina = 100, 100
      local stock = package.loaded['lib.supplies']
      local hp, rv = options.hp or 0, options.rv or 0
      function stock.carried() return {hp=hp, rv=rv, mp=6, tsc=1} end
      function stock.healing() return hp + rv end
      local explore = package.loaded['lib.explore']
      local new_explorer = explore.new
      function explore.new(...)
        local ex = new_explorer(...)
        if options.door then
          function ex.mover:owns_object() return w.frame == w.recovery end
        end
        return ex
      end
      game.state = function(_, _, state)
        if state ~= 100 or not w.start then return false end
        w.healing_reads = (w.healing_reads or 0) + 1
        return not (options.effect_ended and w.frame >= w.recovery)
      end
      local function motion()
        return {frame=w.frame, game_id=w.game, player_id=w.me.id, area=w.me.area, map_revision=7,
          mode=w.me.mode, active=false, pending_action=0, queued_action=0, target_token_present=false}
      end
      game.motion = motion
      map.line_of_sight = function(x) return x >= w.me.x end
      map.evaluate_safe_leg = function(_, path)
        return {found=true, coordinate_footprint=true, capture_frame=w.frame, game_id=w.game,
          player_id=w.me.id, area=w.me.area, map_revision=7, anchor_x=math.floor(w.me.x), anchor_y=math.floor(w.me.y),
          x=path[#path].x, y=path[#path].y, travel_seconds=0.25, risk_here=0, risk_there=0, hazard_there=0}
      end
      act.move_observed = function(x, y, walk)
        w:request('potionkite.send', x..','..y)
        local m = motion()
        m.mode, m.active, m.path_flags, m.path_count, m.path_index = 3, true, 0x1020, 1, 0
        m.goal_x, m.target_x, m.end_x, m.waypoint_x = x, x, x, x
        m.goal_y, m.target_y, m.end_y, m.waypoint_y = y, y, y, y
        return true, {status=options.ambiguous and 'ambiguous' or 'active_exact', same_context=true,
          matched_before=false, frame=w.frame, game_id=w.game, player_id=w.me.id, area=w.me.area,
          map_revision=7, x=x, y=y, walk=walk, motion=m}
      end
      local lib = package.loaded['lib.combat']
      local new_combat = lib.new
      function lib.new(...)
        local c = new_combat(...)
        local threat = c.threat
        function c:threat(...)
          if options.fight and w.frame == w.recovery then return threat(self, ...) end
        end
        function c:threats() return {} end
        function c:observe_missiles(me) self.missile_frame, self.missile_area = w.frame, me.area end
        function c:projected_health_percent() return 100 end
        function c:winning() return w.frame ~= w.recovery end
        function c:dodge()
          if not options.dodge or w.frame ~= w.recovery then return false end
          w:request('urgent.dodge', '')
          return true
        end
        return c
      end
    end,
    script=function(w)
      if w.machine:is('farm') and not w.start then w.start, w.recovery = w.frame, w.frame+2 end
      if not w.start then return end
      local goal = options.chicken and 48 or options.urgent and 57 or 90
      if w.frame == w.start then
        w.me.life = goal
        w.hostiles = {{id=7, class_id=16, type='monster', alive=true, attackable=true, owner=-1,
          ranged=true, life_percent=100, x=w.me.x+22, y=w.me.y, area=area}}
      elseif w.frame == w.start+1 then
        w.me.life = goal == 90 and 65 or goal-10
      elseif w.frame == w.recovery then
        w.me.life, w.me.gold, w.me.stash_gold = goal, 1, options.poor and 28 or 29
        if options.fight or options.chicken then w.hostiles[1].x = w.me.x+3 end
        if options.progress or options.urgent then w.store['act1.Diff.progress'] = true end
        if options.gold_farm then w.store['act1.Diff.gold_farm'] = true end
        if options.staging then w.machine.data.boss_supply_stage = {farm={area=area, via=area, level=w.me.level}} end
        if options.changed_area then w.me.area = PW.BLOOD_MOOR end
        if options.held then w.machine.data.panel_close = true end
      elseif w.frame == w.recovery+1 then
        w.me.gold, w.me.area = 1000, area
        w.store['act1.Diff.progress'], w.store['act1.Diff.gold_farm'] = nil, nil
        w.machine.data.boss_supply_stage, w.machine.data.panel_close = nil, nil
      end
    end})
end

local function has(lines, pattern)
  for _, line in ipairs(lines) do if line:find(pattern, 1, true) then return true end end
  return false
end

local reason = 'restock healing after potion kite recovery'
local function request(w, offset, name) return has(w.requests, 'f'..(w.start+offset)..' '..name) end
local function transition(w, name) return has(w.transitions, 'f'..w.recovery..' farm -> '..name) end

do
  local w = run({})
  assert(request(w, 1, 'potionkite.send') and has(w.log, 'reason=recovered hits=1 attempts=1 exact=1'))
  assert(transition(w, 'save_exit ('..reason..')'))
  assert(not request(w, 2, 'act.move') and request(w, 3, 'act.leave_game'))
end

for _, case in ipairs{'hp', 'rv', 'poor', 'progress', 'gold_farm', 'staging', 'changed_area', 'effect_ended',
    'ambiguous', 'held', 'door', 'fight', 'dodge', 'chicken', 'urgent'} do
  local w = run({[case]=1})
  assert(request(w, 1, 'potionkite.send'), case)
  assert(not has(w.transitions, reason), case..' must not reset now or on a later frame')
  if case == 'dodge' then assert(request(w, 2, 'urgent.dodge')) end
  if case == 'door' or case == 'held' then assert(request(w, 2, 'act.move')) end
  if case == 'fight' then assert(request(w, 2, 'act.cast_at')) end
  if case == 'chicken' then assert(transition(w, 'save_exit (chicken:')) end
  if case == 'urgent' then assert(transition(w, 'portal_heal (rapid life loss')) end
end

for _, variant in ipairs{'level12', 'level12+potionkite'} do
  local w = run({variant=variant})
  assert(not has(w.transitions, reason) and request(w, 2, 'act.move'))
  assert((w.healing_reads ~= nil) == (variant == 'level12+potionkite'))
end

print('pilot kiterestock: exact recovery tick, affordability, exclusions and ownership passed')
