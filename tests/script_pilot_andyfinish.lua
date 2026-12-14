-- The real pilot machine, from a level-11 farm through the progression decision and boss credit.
local PW = dofile('tests/pilot_world.lua')
local ANDARIEL_AREA, ANDARIEL_QUEST = 37, 6

local function run(build, credit, autonomous, leave_refused)
  return PW.run('scripts/game/pilot.lua', {
    area = PW.COLD_PLAINS, level = 11, frames = leave_refused and 160 or 100, refresh_delay = 5,
    store = { ['act1.build'] = build, ['act1.Diff.waypoints_read'] = true,
      ['pilot.autonomous'] = autonomous, character = 'Diff' },
    setup = function(W)
      local leave = act.leave_game
      act.leave_game = function()
        assert(not W.store['campaign.result'], 'the result must await game teardown')
        if leave_refused then W:request('act.leave_game', 'refused'); return false end
        return leave()
      end
      local leveling = require 'lib.leveling'
      local choose, hops = leveling.choose, leveling.hops_from
      leveling.choose = function(me, policy, options, evaluation)
        if options.layout_unavailable then
          assert(not policy.boss_route or me.level < policy.progress_level, 'bossroute skips Act II scoring at the open gate')
          return 41, 'next act', '', 2
        end
        return choose(me, policy, options, evaluation)
      end
      leveling.hops_from = function(area, evaluation)
        if area == PW.COLD_PLAINS then return { [PW.COLD_PLAINS] = 0, [ANDARIEL_AREA] = 4 } end
        return hops(area, evaluation)
      end
      require('lib.progression').short = function(me, policy) return me.level < policy.progress_level end

      local services = require 'lib.services'
      local new_visit = services.new
      services.new = function(wanted, order)
        W.stock_target = wanted
        return new_visit(wanted, order)
      end
      services.prepare_antidote = function() W:request('services.prepare_antidote', '') end
      require('lib.value').dps = function() return 1 end
      local presets = map.presets
      map.presets = function(area)
        if area == ANDARIEL_AREA then return { { type = 'monster', class_id = 156, x = 550, y = 500 } } end
        return presets(area)
      end

      local refresh = act.request_quest_refresh
      act.request_quest_refresh = function()
        assert(W.machine:is('sync_quests') and W.machine.data.andariel_credit_refresh == 1560)
        W.refresh_frame = W.frame
        refresh()
        if credit then -- Incremental bits precede the full-record response.
          W:after(1, function(w) w.quests[ANDARIEL_QUEST] = { reward_pending = true } end)
        end
      end
    end,
    script = function(W)
      if W.frame == 8 then
        assert(W.machine:is('farm') and not W.store['act1.Diff.progress'], 'level 11 still farms')
        W.me.level, W.flags.healing = 12, 0
      end
      if W.me.in_town then
        assert(W.stock_target.hp == 8 and W.stock_target.yps == 2, 'boss restock uses current stock targets')
        W.flags.healing = 3
      end
      if W.machine.data.andariel_goal and not W.boss_shown then
        W.boss_shown = true
        W.hostiles = {
          { id = 1560, class_id = 156, alive = true, boss = true, area = ANDARIEL_AREA,
            x = W.me.x + 14, y = W.me.y, life_percent = 40 },
          { id = 50, class_id = 5, alive = true, area = ANDARIEL_AREA,
            x = W.me.x + 11, y = W.me.y, life_percent = 40 },
        }
      end
      if W.refresh_frame and W.frame - W.refresh_frame <= W.refresh_delay then
        assert(not W.store['act1.finished'], 'completion must await a full quest record')
      end
    end,
  })
end

local function after(stream, patterns)
  local i = 1
  for _, pattern in ipairs(patterns) do
    while stream[i] and not stream[i]:find(pattern, 1, true) do i = i + 1 end
    assert(stream[i], 'missing ' .. pattern .. '\n' .. table.concat(stream, '\n'))
    i = i + 1
  end
end

local default = run('level12')
assert(default.store['pilot.out_of_scope'] == 'andariel' and not default.store['act1.Diff.progress'])
after(default.transitions, { 'decide -> farm', 'farm -> save_exit (out of scope: andariel' })
after(default.requests, { 'act.leave_game' })

local credited = run('level12+andyfinish', true)
assert(credited.store['act1.finished'] == 'done' and credited.store['act1.Diff.progress'] and not credited.left,
  table.concat(credited.log, '\n'))
assert(not credited.store['pilot.out_of_scope'])
after(credited.transitions, { 'farm -> decide (the objective is now area37)', 'decide -> farm (area37)',
  'farm -> decide (on the level of Andariel)', 'decide -> andariel', 'andariel -> portal_heal (restock healing',
  'portal_heal -> decide', 'decide -> andariel', 'andariel -> sync_quests', 'sync_quests -> done' })
after(credited.requests, { 'trip.to 37 farm', 'act.use_item 300', 'town.buy 601', 'act.interact 778',
  'act.move 550,500 andariel', 'services.prepare_antidote', 'act.cast_at right #50 andariel',
  'act.cast_at right #1560 andariel', 'act.request_quest_refresh  sync_quests' })

local uncredited = run('level12+andyfinish', false)
assert(not uncredited.store['act1.finished'] and uncredited.left and not uncredited.store['pilot.out_of_scope'])
after(uncredited.transitions, { 'andariel -> sync_quests', 'sync_quests -> save_exit (Andariel remains uncredited' })
local refreshes = 0
for _, request in ipairs(uncredited.requests) do
  if request:find('act.request_quest_refresh', 1, true) then refreshes = refreshes + 1 end
end
assert(refreshes == 1, 'an uncredited corpse must not trigger another refresh after a full reply')

local saved = run('level12+andyfinish', true, true)
assert(saved.left and saved.store['campaign.result'] == 'done' and saved.store['campaign.game_id'] == saved.game)
after(saved.transitions, { 'sync_quests -> done', 'done -> save_exit' })
after(saved.requests, { 'act.request_quest_refresh', 'act.leave_game' })

local boss_route_build = 'level12+andyfinish+bossroute'
do
  local resolve = require('pilot.arms').resolve
  local builds = require('lib.builds')
  assert(not pcall(resolve, builds, 'sorceress', boss_route_build .. '+gatepull'))
  assert(not pcall(resolve, builds, 'sorceress', boss_route_build .. '+wayrecover'))
  assert(not pcall(resolve, builds, 'sorceress', boss_route_build .. '+firstpass'))
  assert(not pcall(resolve, builds, 'sorceress', 'level12+returnprogress'))
  local direct = resolve(builds, 'sorceress', boss_route_build .. '+routeadapt+firstpass+returnprogress')
  assert(direct.direct_first_pass and direct.credit_landing_kills)
  local build = resolve(builds, 'sorceress', boss_route_build .. '+lurehold+gatepull+routeadapt+wayrecover')
  assert(build.pull_across_gate and build.remember_interrupted_detour)
  local pull = require 'pilot.gate_pull'
  local entry, boss = {x=100,y=40}, {x=10,y=40}
  local doors = {{x=70,y=40}, {x=40,y=40}, {x=9,y=40}}
  local gate = pull.find(entry, boss, doors)
  assert(gate and gate.x == 40, 'choose the door closest to the boss on the way in')
  local here = {x=22,y=40}
  local trail = {entry, {x=52,y=42}, {x=45,y=40}, here}
  local point, distance = gate:meeting(here, trail, 9)
  assert(point == trail[2] and distance > 30 and distance < 31)
  assert(not gate:meeting(entry, trail, 9), 'never pull forward on the approach side')
  assert(not gate:meeting(here, {trail[3], here}, 9), 'no visited meeting point after reentry')
  assert(not pull.find(entry, boss, {}) and not pull.find(entry, boss, {boss}))
  local rotated = pull.find({x=10,y=10}, {x=70,y=90}, {{x=40,y=50}})
  local corner = {x=32,y=44}
  assert(rotated:meeting({x=58,y=74}, {corner, {x=40,y=50}}, 9) == corner,
    'use the direction from the boss to the door on either axis')
end
local valid, why = pcall(require('pilot.arms').resolve, require('lib.builds'), 'sorceress', 'level12+bossroute')
assert(not valid and why:find('bossroute requires andyfinish', 1, true))
valid, why = pcall(require('pilot.arms').resolve, require('lib.builds'), 'sorceress', 'andyfinish+bossroute')
assert(not valid and why:find('bossroute requires a progression level', 1, true))
valid, why = pcall(require('pilot.arms').resolve, require('lib.builds'), 'sorceress', boss_route_build .. '+tower1011')
assert(not valid and why:find('cannot be played together', 1, true))
local direct = run(boss_route_build, true, true)
assert(direct.left and direct.store['campaign.result'] == 'done')
after(direct.log, { 'objective: level gate open; on to Andariel' })

local function marsh_route(options)
  options = options or {}
  local level = options.level or (options.retries and 12 or 7)
  return PW.run('scripts/game/pilot.lua', {
    area = 6, level = level, frames = 20,
    store = { ['act1.build'] = boss_route_build .. (options.reserve and '+reservegate' or '')
        .. (options.adapt and '+p3+setbackpx' or ''),
      ['act1.Diff.boss_route_p1'] = options.easy,
      ['act1.Diff.waypoints_read'] = true,
      ['act1.Diff.farm_left'] = options.farm_left, ['act1.Diff.progress'] = options.prior_early or options.retries and true,
      ['act1.Diff.reserve_progress'] = options.prior_early, ['act1.Diff.progress_fails.8'] = options.early_retries,
      ['act1.Diff.progress_fails.12'] = options.retries,
      ['act1.Diff.corpse_area'] = options.corpse_area,
      ['act1.Diff.boss_route_setback_level'] = options.setback, character = 'Diff' },
    setup = function()
      local leveling = require 'lib.leveling'
      local hops = leveling.hops_from
      leveling.hops_from = function(area, evaluation)
        if area == 6 then return { [6] = 0, [35] = 9 } end
        if area == 35 then return { [35] = 0, [37] = 2 } end
        return hops(area, evaluation)
      end
      require('lib.progression').short = function(me, policy) return me.level < policy.progress_level end
      if options.reserve then
        require('lib.supplies').carried = function() return { mp=6,hp=options.reserve,rv=0,tsc=1 } end
        local combat = require 'lib.combat'
        local new = combat.new
        combat.new = function(...)
          local fighter = new(...)
          fighter.known_skills = function() return { ['Static Field'] = {base_level=1} } end
          return fighter
        end
      end
      if options.exit == 'no_gain' then
        require('lib.travel').new().tick = function() return 'moving' end
      end
    end,
    loaded = function(W)
      if options.spent then W.machine.data.spent = { [35] = true } end
      if options.corpse_area then
        W:arrive(options.corpse_area, 500, 500)
        W.me.alive = false
      end
      if options.cached then
        W.machine.data.objective = { area = 35, via = 35, level = level, poor = false, boss_route = true }
      end
    end,
    script = function(W)
      if not options.exit or not W.machine:is('farm') then return end
      if options.exit == 'ordinary' then
        W.machine:go('save_exit', 'refresh a cleared game')
        return
      end
      W:arrive(options.exit_area or 28, 500 + W.frame * 3, 500)
      if options.exit == 'no_gain' then
        if W.transit_observed then W.t = W.t + 241000 end
        W.transit_observed = true
        return
      elseif options.exit == 'death' then
        W.me.alive = false
        return
      end
      W.flags.healing = 0
      W.me.life = options.exit == 'chicken' and 10 or 40
      if options.exit == 'chicken' then
        W.hostiles = { { id = 19, class_id = 5, alive = true, x = W.me.x + 1, y = W.me.y, area = W.me.area } }
      end
    end,
    until_ = function(W) return not options.exit and W.machine.data.farm_area ~= nil end,
  })
end
local forward = marsh_route()
assert(forward.machine.data.farm_area == 35 and forward.machine.data.farm_via[35] == 35)
assert(not forward.store['act1.Diff.progress'] and forward.players.configured == 5)
assert(marsh_route({ farm_left = '35:7' }).machine.data.farm_area == PW.COLD_PLAINS, 'unsafe Cat2 yields to ordinary farming')
assert(marsh_route({ spent = true }).machine.data.farm_area == PW.COLD_PLAINS, 'exhausted Cat2 yields to ordinary farming')
assert(marsh_route({ retries = 2 }).machine.data.farm_area == PW.COLD_PLAINS, 'boss retry allowance still applies')
assert(marsh_route({ level=8,reserve=4 }).machine.data.farm_area == ANDARIEL_AREA, 'funded early boss attempt')
assert(marsh_route({ level=8,reserve=3 }).machine.data.farm_area == 35, 'short reserve keeps levelling on the forward route')
assert(marsh_route({ level=8,reserve=4,prior_early=true,early_retries=2 }).machine.data.farm_area == 35,
  'exhausted early attempts return to the levelling route')

local early_death = marsh_route({ level = 8, reserve = 4, exit = 'death' }).store
local early_failures = 'act1.Diff.progress_fails.8'
local early_latch = 'act1.Diff.reserve_progress'
assert(early_death[early_latch] and early_death[early_failures] == 1,
  'death spends one attempt after the early route starts')
local reloaded = marsh_route({ level = 8, reserve = 4, prior_early = early_death[early_latch],
  early_retries = early_death[early_failures], corpse_area = early_death['act1.Diff.corpse_area'] }).store
assert(reloaded[early_failures] == 1, 'reloading while dead does not spend another attempt')
local second_death = marsh_route({ level = 8, reserve = 4, prior_early = reloaded[early_latch],
  early_retries = reloaded[early_failures], exit = 'death' }).store
assert(second_death[early_failures] == 2, 'another death after corpse recovery exhausts the allowance')
local fallback = marsh_route({ level = 8, reserve = 4, prior_early = second_death[early_latch],
  early_retries = second_death[early_failures] })
assert(fallback.machine.data.farm_area == 35 and not fallback.store[early_latch] and not fallback.store['act1.Diff.progress'],
  'after two deaths the next run resumes levelling, even with a full reserve')
local ordinary_death = marsh_route({ level = 12, reserve = 4, prior_early = true, exit = 'death' }).store
assert(not ordinary_death['act1.Diff.progress_fails.12'], 'the normal level gate keeps its original death behavior')

-- Two losses on opposite sides of a new permanent waypoint no longer
-- measure the cost of retrying the same journey.
local function waypoint_losses(arm, old, history, refused)
  local key = 'act1.Diff.progress_fails.7'
  local W = PW.run('scripts/game/pilot.lua', { area = ANDARIEL_AREA, level = 7, frames = 0,
    store = { ['act1.build'] = boss_route_build .. arm, ['act1.Diff.progress'] = true,
      [key]=1, [key..'.anchor']=old }, waypoints=history,
    setup = function()
      if not refused then return end
      local state = require('pilot.state')
      local new = state.new
      state.new = function()
        local p = new()
        p.wp_refused[refused] = true
        return p
      end
    end })
  W.machine.progress_failed(W.me)
  return W.store[key],W.store[key..'.anchor']
end
local deep = { [6]=true, [29]=true, [35]=true }
assert(waypoint_losses('', 29, deep) == 2)
local count, anchor = waypoint_losses('+returnpoint', 29, deep)
assert(count == 1 and anchor == 35)
assert(waypoint_losses('+returnpoint', 35, deep) == 2)
assert(waypoint_losses('+returnpoint', nil, deep) == 2)
assert(waypoint_losses('+returnpoint', 29, { [35]=true }) == 2)
assert(waypoint_losses('+returnpoint', 29, { [29]=true, [4]=true }) == 2)
assert(waypoint_losses('+returnpoint', 29, { [29]=true, [37]=true }) == 2)
local _, refused = waypoint_losses('+returnpoint', nil, deep, 35)
assert(refused == 35, 'a refused ride cannot erase a confirmed waypoint')
assert(waypoint_losses('+returnpoint', 29, deep, 29) == 1)

local function repeated_emergency(level, mode)
  local pilot
  local W = PW.run('scripts/game/pilot.lua', { area = ANDARIEL_AREA, level = level, frames = 0,
    store = { ['act1.build'] = boss_route_build .. '+reservegate', ['act1.Diff.progress'] = true,
      [early_latch] = true },
    setup = function()
      local state = require('pilot.state')
      local new = state.new
      state.new = function()
        pilot = new()
        return pilot
      end
      require('lib.progression').short = function(me, build) return me.level < build.progress_level end
    end,
  })
  local bot, me = W.machine, W.me
  local failures = 'act1.Diff.progress_fails.' .. level
  local boss_class = require('lib.andariel').CLASS
  local threat = { id = 50, class_id = 5, alive = true, area = me.area, x = me.x + 5, y = me.y }
  for attempt = 1, 3 do
    bot.state = 'farm' -- Back through the portal, into the same encounter.
    me.life, W.hostiles = me.max_life, {}
    if attempt == 3 and mode == 'boss death' then
      bot.state, bot.data.boss_id = 'andariel', 1560
      W.hostiles = { { id = 1560, class_id = boss_class, area = me.area, alive = true, life_percent = 100,
        x = me.x + 5, y = me.y } }
    end
    W:step()
    pilot.SUPERVISOR.recover(me, false)
    W:step()
    if attempt == 3 and mode == 'boss death' then
      W.hostiles[1].alive, W.hostiles[1].life_percent, W.hostiles[2] = false, 0, threat
    else
      W.hostiles = { threat }
    end
    if attempt == 3 and mode == 'quest' then
      bot.state, bot.data.andariel_credit_refresh = 'sync_quests', 1560
    elseif attempt == 3 and mode == 'supplies' then
      bot.data.boss_supply_stage = {}
    end
    me.life = 55
    pilot.SUPERVISOR.recover(me, false)
    if attempt < 3 then
      assert(bot:is('portal_heal') and not W.store[failures], 'a returnable portal spends no retries')
    end
  end
  assert(bot:is('save_exit'), 'the third emergency takes the existing reset branch')
  bot:tick()
  assert(W.left, 'the existing reset still dispatches a native leave request')
  return W.store[failures]
end

assert(repeated_emergency(8) == 1, 'a third-emergency exit spends one early progression retry')
assert(not repeated_emergency(12), 'normal progression keeps its existing retry accounting')
for _, mode in ipairs({ 'boss death', 'quest', 'supplies' }) do
  assert(not repeated_emergency(8, mode), mode .. ' spends no early retry')
end

local setback_key = 'act1.Diff.boss_route_setback_level'
do
  local trial = marsh_route({ adapt = true, exit = 'chicken' })
  local easy = trial.store['act1.Diff.boss_route_p1']
  assert(easy == 7 and not trial.store[setback_key], table.concat(trial.log, '\n'))
  assert(marsh_route({ adapt = true, easy = easy }).players.configured == 1)
  assert(marsh_route({ adapt = true, easy = easy, level = 8 }).players.configured == 3)
  assert(marsh_route({ adapt = true, easy = easy, exit = 'chicken' }).store[setback_key] == 7)
end
for _, exit in ipairs({ 'chicken', 'hurt', 'no_gain' }) do
  local forced = marsh_route({ exit = exit })
  assert(forced.left and forced.store[setback_key] == 7, table.concat(forced.log, '\n'))
end
local killed = marsh_route({ exit = 'death' })
assert(killed.store[setback_key] == 7, table.concat(killed.log, '\n'))
for _, options in ipairs({ { exit = 'ordinary' }, { exit = 'chicken', exit_area = 35 } }) do
  local ignored = marsh_route(options)
  assert(ignored.left and ignored.store[setback_key] == nil, table.concat(ignored.log, '\n'))
end
local deferred = marsh_route({ setback = 7, cached = true })
assert(deferred.machine.data.farm_area == PW.COLD_PLAINS, 'setback invalidates the cached provisional route')
assert(marsh_route({ setback = 7, level = 8 }).machine.data.farm_area == 35, 'the next level can resume the route')

local retry = run('level12+andyfinish', false, true)
assert(retry.left and not retry.store['campaign.result'], 'ordinary resets must re-enter the same character')

local refused = run('level12', false, true)
assert(refused.left and refused.store['campaign.result'] == 'out_of_scope')

local unsaved = run('level12+andyfinish', true, true, true)
assert(not unsaved.left and unsaved.store['campaign.result'] == 'failed'
  and unsaved.store['campaign.detail']:find('save and exit failed', 1, true))
local leave_attempts = 0
for _, request in ipairs(unsaved.requests) do
  if request:find('act.leave_game', 1, true) then leave_attempts = leave_attempts + 1 end
end
assert(leave_attempts == 1, 'an unconfirmed terminal leave must not be repeated')

for _, mismatch in ipairs({ 'name', 'class', 'difficulty', 'terminal' }) do
  local inert = PW.run('scripts/game/pilot.lua', {
    frames = 3, store = { ['pilot.autonomous'] = true, character = 'Diff' },
    setup = function(W)
      if mismatch == 'name' then W.me.name = 'Other'
      elseif mismatch == 'class' then W.me.class = 'paladin'
      elseif mismatch == 'difficulty' then W.me.difficulty = 1
      else W.store['campaign.result'] = 'done' end
    end,
  })
  assert(#inert.requests == 0 and not inert.machine and not inert.store['campaign.game_id'])
  assert(inert.store['campaign.result'] == (mismatch == 'terminal' and 'done' or 'failed'))
end

local supply_store = { ['pilot.autonomous'] = true, character = 'Diff', ['act1.build'] = 'level12+andyfinish',
  ['act1.Diff.progress'] = true, ['act1.Diff.waypoints_read'] = true }
local function depleted(W)
  W.items = {}
  require('lib.supplies').carried = function()
    if W.reserve_found then return { hp = 2, mp = 2, rv = 0, tsc = 1 } end
    return { hp = 0, mp = 0, rv = 0, tsc = 0 }
  end
end
local stranded = PW.run('scripts/game/pilot.lua', {
  area = ANDARIEL_AREA, level = 12, gold = 5, frames = 45, store = supply_store,
  setup = depleted,
  script = function(W)
    if W.frame == 2 then W.machine.dead_end(W.me, 'unfunded reserve') end
  end,
})
assert(stranded.left and stranded.store['act1.Diff.progress_supply_recovery'] and not stranded.store['campaign.result'])

local recovery = PW.run('scripts/game/pilot.lua', {
  level = 12, gold = 5, frames = 30, store = stranded.store,
  setup = depleted,
  script = function(W)
    if W.machine.data.boss_supply_stage and W.me.area == PW.COLD_PLAINS then W.reserve_found = true end
  end,
  until_ = function(W) return W.reserve_found and not W.store['act1.Diff.progress_supply_recovery'] end,
})
after(recovery.transitions, { 'decide -> farm (rebuild the depleted reserve via area3)' })
assert(recovery.reserve_found and not recovery.store['act1.Diff.dead_end.count'], 'the recovered reserve retires the failed sortie')

do -- A healthy start after an emergency exit can still have an empty belt.
  local function departing(gold, ready, enabled, emergency)
    local store = { ['pilot.autonomous'] = true, character = 'Diff', ['act1.Diff.progress'] = true,
      ['act1.Diff.waypoints_read'] = true, ['act1.Diff.recovery_failed_area'] = PW.COLD_PLAINS,
      ['act1.build'] = boss_route_build .. (enabled and '+supplyreturn' or '') }
    return PW.run('scripts/game/pilot.lua', {
      level = 12, gold = gold, frames = 45, store = store,
      setup = function(W)
        depleted(W)
        require('lib.progression').short = function() return false end
        W.reserve_found = ready
      end,
      script = function(W)
        if not W.machine.data.boss_supply_stage or W.me.area ~= PW.COLD_PLAINS then return end
        W.servicing = true
        if emergency then
          if not W.failed then
            W.store['act1.Diff.recovery_failed_area'], W.failed = nil, true
            W.machine.dead_end(W.me, 'unfunded recovery')
          end
        else W.reserve_found = true end
      end,
      until_ = function(W)
        return W.left or W.servicing and not W.store['act1.Diff.progress_supply_recovery']
          or W.machine.data.farm_area == ANDARIEL_AREA and not W.machine.data.boss_supply_stage
      end,
    })
  end
  local refill = departing(26, false, true)
  assert(refill.servicing and refill.reserve_found, 'empty departure recovers even if the only waypoint was tried ' ..
    table.concat(refill.transitions, ' / '))
  assert(not refill.store['act1.Diff.recovery_failed_area'] and not refill.store['act1.Diff.progress_supply_recovery'])
  local failure = departing(26, false, true, true)
  assert(failure.failed and failure.left and failure.store['act1.Diff.recovery_failed_area'] == PW.COLD_PLAINS)
  for _, w in ipairs({departing(26, true, true), departing(1000, false, true), departing(26, false, false)}) do
    assert(not w.servicing and not w.store['act1.Diff.progress_supply_recovery'] and w.machine.data.farm_area == ANDARIEL_AREA,
      'ordinary, supplied or funded departures keep the route')
  end
end

local function show_boss(W, life, distance)
  W.hostiles = { { id = 1560, class_id = 156, alive = true, boss = true, area = ANDARIEL_AREA,
    x = W.me.x + distance, y = W.me.y, life_percent = life } }
  require('lib.value').dps = function() return 1 end
end

local andy_store = { ['act1.build'] = 'level12+andyfinish', ['act1.Diff.waypoints_read'] = true }

do -- Crossing back into a pack can leave the player unable to portal again.
  local function landing(held, life, second)
    return PW.run('scripts/game/pilot.lua', {
      area = ANDARIEL_AREA, level = 12, frames = 30, store = andy_store,
      setup = function(W)
        local state = game.state
        game.state = function(kind, id, which)
          if kind == 'player' and id == W.me.id and which == 102 then return held end
          return state(kind, id, which)
        end
        require('lib.services').prepare_antidote = function() end
      end,
      script = function(W)
        if W.machine:is('andariel') and not W.hit then
          show_boss(W, 70, 6)
          W.me.life, W.hit = life, W.frame
        elseif W.hit and second then
          W.me.life = second
        end
      end,
      until_ = function(W) return W.hit and W.frame >= W.hit + 1 end,
    })
  end
  local clear = landing(false, 45)
  after(clear.requests, { 'act.use_item 300', 'act.interact' })
  local waiting = landing(true, 55)
  assert(waiting.machine:is('portal_heal') and waiting.machine.data.portal_held, 'still safe to wait')
  local blocked = landing(true, 45)
  assert(blocked.left and blocked.frame == blocked.hit and #blocked.items == 1,
    'no time to wait for a crossing or spend the scroll on a lethal repeat')
  local hurt = landing(true, 55, 45)
  assert(hurt.left and hurt.frame == hurt.hit + 1, 'reassess even after the scroll has been read')
end

local function injured_at_death(outcome, options)
  options = options or {}
  return PW.run('scripts/game/pilot.lua', {
    area = ANDARIEL_AREA, level = 12, frames = 280, refresh_delay = 5, store = andy_store,
    setup = function(W)
      local scroll = W.items[1]
      W.items = {}
      W.store['act1.Diff.progress'] = outcome ~= 'credit'
      require('lib.services').prepare_antidote = function() end
      if options.scroll then W.scroll = scroll end
      if options.full then
        act.cast_at = function() return { started = false } end
      end
      if outcome == 'stuck' then
        require('lib.combat').new().stuck = function() return W.death_frame and W.frame > W.death_frame end
      end
      local refresh = act.request_quest_refresh
      W.refreshes = 0
      act.request_quest_refresh = function()
        assert(W.machine:is('sync_quests') and W.frame > W.death_frame)
        W.refreshes = W.refreshes + 1
        if outcome == 'timeout' then return end
        refresh()
        if outcome == 'credit' then
          W:after(1, function(w) w.quests[ANDARIEL_QUEST] = { reward_pending = true } end)
        end
      end
    end,
    script = function(W)
      if W.machine:is('andariel') and not W.hostiles[1] then
        show_boss(W, options.full and 100 or 80, 14)
        if options.corpse then W.hostiles[1].alive, W.hostiles[1].life_percent = false, 0 end
      end
      local boss = W.hostiles[1]
      if options.full and boss and W.machine.data.boss_id and boss.alive then
        if W.full_frame then
          assert(boss.life_percent == 100)
          boss.alive, boss.life_percent = false, 0
        else
          W.full_frame = W.frame
        end
      end
      if boss and not boss.alive and not W.death_frame then
        W.death_frame = W.frame
        W.me.life, W.flags.healing = 44, options.last_dose and 1 or 0
        if W.scroll then W.items = { W.scroll } end
        if outcome == 'stale' then W.game = W.game + 1 end
      end
      local injury_frame = W.death_frame and W.death_frame + (options.last_dose and 1 or 0)
      if W.frame == injury_frame then
        W.flags.healing = 0
        if outcome == 'chicken' or outcome == 'urgent' or outcome == 'dry' then
          if outcome == 'chicken' then W.me.life = 10 end
          if outcome == 'dry' then W.flags.oom = true end
          W.hostiles[2] = { id = 50, class_id = 5, alive = true, area = ANDARIEL_AREA,
            x = W.me.x + (outcome == 'dry' and 14 or 4), y = W.me.y }
        end
      end
      if outcome == 'stale_owner' and W.refreshes == 1 then W.game = W.game + 1 end
      if W.death_frame and W.revision == 10 then
        assert(not W.store['act1.finished'], 'early credit does not settle the owned refresh')
      end
    end,
    until_ = function(W) return W.death_frame and W.machine:is('portal_heal') end,
  })
end

local injured = injured_at_death('credit')
after(injured.transitions, { 'f' .. injured.death_frame .. ' andariel -> sync_quests', 'sync_quests -> done' })
assert(injured.refreshes == 1 and injured.revision == 11 and injured.store['act1.finished'] == 'done')

local no_credit = injured_at_death('uncredited')
after(no_credit.transitions, { 'andariel -> sync_quests', 'sync_quests -> save_exit (Andariel remains uncredited' })
assert(no_credit.refreshes == 1 and no_credit.revision == 11 and no_credit.left)

local expired = injured_at_death('timeout')
after(expired.transitions, { 'andariel -> sync_quests', 'sync_quests -> save_exit (quest refresh timed out)' })
assert(expired.refreshes == 3 and expired.revision == 10 and expired.left)

local stale = injured_at_death('stale')
after(stale.transitions, { 'andariel -> save_exit (dead end:' })
assert(stale.refreshes == 0 and stale.left)

local stale_owner = injured_at_death('stale_owner')
after(stale_owner.transitions, { 'andariel -> sync_quests', 'sync_quests -> save_exit (dead end:' })
assert(stale_owner.refreshes == 1 and stale_owner.revision == 10 and stale_owner.left)

local chickened = injured_at_death('chicken')
after(chickened.transitions, { 'andariel -> save_exit (chicken:' })
assert(chickened.refreshes == 0 and chickened.left)

local dose_depleted = injured_at_death('credit', { last_dose = true, scroll = true })
after(dose_depleted.transitions, { 'f' .. dose_depleted.death_frame .. ' andariel -> sync_quests', 'sync_quests -> done' })
assert(dose_depleted.refreshes == 1 and dose_depleted.revision == 11 and dose_depleted.store['act1.finished'] == 'done')

local stale_corpse = injured_at_death('stale', { last_dose = true })
after(stale_corpse.transitions, { 'andariel -> sync_quests', 'sync_quests -> save_exit (dead end:' })
assert(stale_corpse.refreshes == 0 and stale_corpse.left)

local sync_chicken = injured_at_death('chicken', { last_dose = true })
after(sync_chicken.transitions, { 'andariel -> sync_quests', 'sync_quests -> save_exit (chicken:' })
assert(sync_chicken.refreshes == 0 and sync_chicken.left)

local full = injured_at_death('credit', { full = true, scroll = true })
after(full.transitions, { 'f' .. full.death_frame .. ' andariel -> sync_quests', 'sync_quests -> done' })
assert(full.refreshes == 1 and full.revision == 11 and full.store['act1.finished'] == 'done')

local corpse_only = injured_at_death('uncredited', { corpse = true, scroll = true })
after(corpse_only.transitions, { 'andariel -> portal_heal (low life and no potions)' })
assert(corpse_only.refreshes == 0)

local urgent = injured_at_death('urgent', { scroll = true })
after(urgent.transitions, { 'andariel -> portal_heal (rapid life loss; portal before chicken)' })
assert(urgent.refreshes == 0 and urgent.machine.data.portal_urgent_at)

local dry = injured_at_death('dry', { scroll = true })
after(dry.transitions, { 'andariel -> portal_heal (low life and no potions)' })
assert(dry.refreshes == 0)

local stuck = injured_at_death('stuck', { last_dose = true })
after(stuck.transitions, { 'andariel -> sync_quests', 'sync_quests -> save_exit (dead end:' })
assert(stuck.refreshes == 0)

local function town_hire(rogue, boss_life, previous)
  return PW.run('scripts/game/pilot.lua', {
    area = boss_life and ANDARIEL_AREA or PW.TOWN, level = 12, gold = 5000, frames = 70,
    store = previous and previous.store or andy_store,
    npcs = { Kashya = { id = 210, name = 'Kashya', x = 106, y = 100 } },
    offers = { { index = 1, name = 'Cold Rogue', level = 8, life = 110, cost = 240, skills = { 11 } } },
    setup = function(W)
      if previous then W.game = previous.game + 1 end
      if boss_life then
        W.flags.healing = 0
        show_boss(W, boss_life, 14)
      end
      if rogue then
        W.merc = { id = 2100, dead = false, near = true, life_percent = 100, skills = { 7 } }
      end
      town.dead_mercenary = function() return W.fallen end
      town.resurrect = function(npc)
        W:request('town.resurrect', npc.id)
        W:after(1, function(w)
          w.me.gold = w.me.gold - w.fallen.cost
          w.merc.dead, w.fallen = false, nil
        end)
      end
    end,
    script = function(W)
      if not W.me.in_town or not boss_life then return end
      W.flags.healing = 3
      -- The return portal has disappeared. The next town decision is still in this game.
      if W.town_portal then W.town_portal = nil; W:place() end
      if rogue == 'fallen' and not W.fallen_seen and W.machine:is('decide') then
        W.fallen_seen, W.fallen, W.merc.dead = true, { cost = 480 }, true
      end
    end,
  })
end

local function no_hire_or_exit(W, case)
  for _, request in ipairs(W.requests) do
    assert(not request:find('town.hire', 1, true) and not request:find('act.leave_game', 1, true), case .. ': ' .. request)
  end
end

local function check_town_return(W)
  after(W.transitions, { 'decide -> andariel', 'andariel -> portal_heal', 'portal_heal -> decide' })
  after(W.requests, { 'act.use_item 300', 'act.interact 777', 'town.buy 601', 'town.buy 602' })
end

local wounded = town_hire(nil, 60)
check_town_return(wounded)
no_hire_or_exit(wounded, 'first hire after damage')

local fire = town_hire('fire', 60)
check_town_return(fire)
no_hire_or_exit(fire, 'replacement after damage')
assert(fire.merc.skills[1] == 7, 'the Fire Arrow Rogue stays')

local revived = town_hire('fallen', 60)
check_town_return(revived)
after(revived.transitions, { 'decide -> revive', 'revive -> decide (the Rogue is back)' })
after(revived.requests, { 'town.resurrect 210 revive' })
no_hire_or_exit(revived, 'revive after damage')
assert(revived.merc.id == 2100 and not revived.merc.dead and revived.me.gold == 4520, 'revival and payment settled')

local unwounded = town_hire(nil, 100)
check_town_return(unwounded)
after(unwounded.transitions, { 'decide -> hire (a Rogue of Kashya' })
after(unwounded.requests, { 'town.hire 1 hire', 'act.leave_game' })

local replacement = town_hire('fire', 100)
check_town_return(replacement)
after(replacement.transitions, { 'decide -> hire (a Cold Arrow Rogue in place of the Fire Arrow one)' })
after(replacement.requests, { 'town.hire 1 hire', 'act.leave_game' })

local emergency = PW.run('scripts/game/pilot.lua', {
  area = ANDARIEL_AREA, level = 12, frames = 30, store = andy_store,
  setup = function(W)
    require('lib.services').prepare_antidote = function() W:request('services.prepare_antidote', '') end
  end,
  script = function(W)
    local boss = W.hostiles[1]
    if boss and boss.life_percent < 100 then W.me.life = 10 end
    if not boss and W.machine:is('andariel') then show_boss(W, 100, 7) end
  end,
})
assert(emergency.machine.data.andariel_supply_damaged, 'the emergency occurred after damage was observed')
after(emergency.transitions, { 'andariel -> save_exit (chicken:' })
after(emergency.requests, { 'act.cast_at right #1560 andariel', 'act.leave_game' })

local next_game = town_hire(nil, nil, emergency)
after(next_game.requests, { 'town.hire 1 hire', 'act.leave_game' })

local P
PW.run('scripts/game/pilot.lua', {
  area = ANDARIEL_AREA, level = 11, gold = 2000, frames = 0,
  store = { ['act1.build'] = 'level12+andyfinish+bossloot' },
  setup = function()
    local state = require 'pilot.state'
    local new_state = state.new
    state.new = function() P = new_state(); return P end
  end,
  loaded = function(W)
    P.loot = dofile('scripts/lib/loot.lua').new()
    W.machine.state = 'andariel'
    show_boss(W, 21, 10)
    W.machine.data.boss_id = W.hostiles[1].id

    local gold = { id = 1, code = 'gld', location = 'ground', x = W.me.x + 1, y = W.me.y }
    local drop = { id = 2, code = 'hp1', location = 'ground', x = W.me.x + 2, y = W.me.y }
    local units = game.units
    game.units = function(kind) return kind == 'item' and {gold, drop} or units(kind) end
    local picked
    act.pickup = function(item, cursor, nearby)
      assert(not cursor and nearby)
      picked = item.code
      return true
    end
    local function check(code)
      W:step()
      W.t, picked = W.t + 600, nil
      gold.id, drop.id = gold.id + 2, drop.id + 2
      P.UPKEEP.loot(W.me)
      assert(picked == code, 'wanted pickup ' .. code .. ', got ' .. tostring(picked))
    end

    check('gld') -- Still approaching and clearing.
    W.machine.data.boss_engaged = true
    check('hp1')
    drop.code = 'yps'
    check('yps')
    W.me.gold = 5
    check('gld') -- A town visit still needs money.
    W.me.gold = 2000
    map.line_of_sight = function() return false end
    check('gld') -- The boss no longer owns the immediate fight.
    map.line_of_sight = function() return true end
    W.machine.state = 'farm'
    check('gld')
  end,
})

PW.run('scripts/game/pilot.lua', {
  area = ANDARIEL_AREA, level = 8, frames = 0,
  loaded = function(W)
    local funded = true
    local checked = false
    local fighter = {}
    local state = require('lib.andariel').new({
      combat = fighter, boss_sight = 30, quest_done = function() return false end,
      restock = function() end, route_approach = true, hold_approach_retreat = true,
      can_press = function() return funded end,
      reflexes = function(me, _, _, accept)
        assert(fighter.boss_retreat, 'the approach observes ordinary combat retreat receipts')
        if funded then
          assert(accept({x=me.x-2,y=me.y}), 'close threat from behind')
          assert(accept({x=me.x+6,y=me.y+1}), 'blocker on the current leg')
          assert(not accept({x=me.x+6,y=me.y+6}), 'pack to the side')
        else
          assert(not accept, 'short supplies restore ordinary approach clearing')
        end
        checked = true
        return true
      end,
    })
    local m = { data = {} }
    state.enter(m)
    m.data.andariel_mover.heading = function() return {x=8,y=0} end
    state.tick(m)
    assert(checked and not fighter.boss_retreat, 'the approach receipt option is scoped to the fight')
    funded, checked = false, false
    state.tick(m)
    assert(checked)
  end,
})

PW.run('scripts/game/pilot.lua', {
  area = ANDARIEL_AREA, level = 8, frames = 0,
  loaded = function(W)
    local ground_clear, retained = true, true
    local polls, fights = 0, 0
    local fighter = { observe_missiles = function() end }
    function fighter:ground_clear() return ground_clear end
    local state = require('lib.andariel').new({
      combat = fighter, boss_sight = 30, path_watch = true,
      quest_done = function() return false end, restock = function() end,
      reflexes = function() fights = fights + 1; return true end,
    })
    local m = { data = {} }
    state.enter(m)
    local movement = dofile('scripts/lib/move.lua')
    local mover = movement.new({ purpose = 'hunt:andariel' })
    m.data.andariel_mover = mover
    mover.x, mover.y = W.me.x + 20, W.me.y
    m.data.andariel_goal = { x = mover.x, y = mover.y }
    local door = { id = 90, area = W.me.area, x = W.me.x + 4, y = W.me.y }
    game.motion = function()
      return { pending_action = retained and 1 or 0, queued_action = 0x13, pending_type = 2, pending_id = door.id }
    end
    mover.object_action = { door = door, state = 'pending', spec = {
      busy = function() return require('lib.action').interacting(2, door.id) end,
    } }
    mover.poll_object = function(_, defer_route)
      assert(defer_route, 'receipt polling leaves path work to the mover')
      polls = polls + 1
    end
    state.tick(m)
    assert(polls == 1 and fights == 0, 'a quiet pending door approach keeps movement ownership')
    W.hostiles[1] = { id = 91, type = 'monster', owner = -1, alive = true, attackable = true,
      area = W.me.area, x = door.x + 4, y = door.y }
    map.line_of_sight = function() return false end
    state.tick(m)
    W.hostiles[1], ground_clear = nil, false
    state.tick(m)
    ground_clear, fighter.missile_lanes = true, {{}}
    state.tick(m)
    fighter.missile_lanes, retained = nil, false
    state.tick(m)
    assert(polls == 1 and fights == 4, 'a hazard or lost client intent yields to combat')
    mover.x, retained = W.me.x - 5, true
    m.data.lure, m.data.lured = { x = mover.x, y = mover.y, since = charon.now() - 10000 }, true
    state.tick(m)
    assert(polls == 1 and fights == 5, 'an expired lure does not hold a hunt door')
    mover.x = m.data.andariel_goal.x
    mover.door_mover = movement.new()
    mover.door_mover.object_action, mover.object_action = mover.object_action, nil
    mover.door_mover.poll_object = mover.poll_object
    mover.poll_object = function() error('only the owner should poll') end
    state.tick(m)
    assert(polls == 2 and fights == 5, 'a nested mover receives its own door receipt')
  end,
})

local function hunt_cycle(case)
  PW.run('scripts/game/pilot.lua', {
    area = ANDARIEL_AREA, level = 8, frames = 0,
    loaded = function(W)
      local me = W.me
      local origin = me.x
      local hunt = { x = math.floor(origin) + 10, y = math.floor(me.y) }
      local next_leg = { x = hunt.x + 10, y = hunt.y }
      local chase = { x = math.floor(origin), y = hunt.y }
      local target = { id = 91, class_id = 61, type = 'monster', alive = true, attackable = true,
        owner = -1, area = me.area, x = origin - 25, y = me.y }
      local near = { id = 92, class_id = 22, type = 'monster', alive = true, attackable = true,
        owner = -1, area = me.area, x = origin + 4, y = me.y }
      W.hostiles = { target, near }
      local motion, send, admitted
      charon.client_frame = function() return W.frame + 100 end
      game.motion = function()
        return { game_id = W.game, frame = charon.client_frame(), player_id = me.id, area = me.area,
          mode = me.mode, active = motion ~= nil, pending_action = 0, queued_action = 0,
          target_token_present = false, goal_x = motion and motion.x, goal_y = motion and motion.y }
      end
      local fighter = { build = { range = 8 }, neural = { blows = function() return 3, 6 end },
        observe_missiles = function() end, ground_clear = function() return case ~= 'ground fire' end }
      local state = require('lib.andariel').new({
        combat = fighter, boss_sight = 40, path_watch = case ~= 'disabled',
        quest_done = function() return false end, restock = function() end,
        reflexes = function(_, _, _, accept)
          admitted = not accept or accept(target)
          assert(not accept or accept(near), 'the nearby threat is always admitted')
          if send == 'chase' and admitted then
            fighter.target_id, fighter.neural.last_target, fighter.neural.last_family = target.id, target.id, 'move'
            fighter.plan = { neural = true }
            fighter.escape_progress = { arrival = { x = chase.x, y = chase.y, script_frame = W.frame,
              game_id = W.game, player_id = me.id, area = me.area } }
            return true
          end
          return false
        end,
      })
      local goal = { x = hunt.x + 20, y = hunt.y }
      goal.observed = goal
      local m = { data = { lair = goal, andariel_goal = goal } }
      state.enter(m)
      local mover = m.data.andariel_mover
      mover.path, mover.index = { hunt, next_leg }, 1
      function mover:follow(x, y)
        self.x, self.y, self.status = x, y, 'moving'
        if send == 'next' then self.index = self.index + 1 end
        if send == 'hunt' or send == 'next' then
          self.issued, self.admitted_index, self.issued_frame, self.issued_game_id =
            self.index, self.index, W.frame, W.game
        end
        return self.status
      end
      local function step(request, native, x)
        W:step()
        send, motion, me.x, me.mode = request, native, x or origin, native and 3 or 1
        state.tick(m)
        return admitted
      end
      assert(step('hunt'), 'ordinary hunt begins without any restriction')
      assert(step('chase', hunt, origin + 2), 'the first combat handoff remains available')
      assert(step(nil, case == 'unmatched' and hunt or chase))
      assert(step('hunt', nil, case == 'progress' and origin + 2 or origin))
      if case == 'new target' then target.id = 93 end
      assert(step('chase', hunt, origin + 3), 'one handoff leaves the target available')
      assert(step(nil, chase))
      assert(step('hunt', nil, case == 'progress' and origin + 2 or origin))
      if case == 'missile' then fighter.missile_lanes = { {} } end
      if case == 'close' then target.x = origin - 4 end
      if case == 'on leg' then target.x, target.y = hunt.x, hunt.y end
      local deferred = not step('chase', hunt)
      assert(deferred == (case == 'repeat' or case == 'interrupt' or case == 'new route'),
        case .. ': guard requires a repeated, safe reversal')
      if deferred then
        assert(not step('chase', hunt, origin + 3), 'the verified leg keeps its owner while advancing')
        if case == 'interrupt' then
          fighter.missile_lanes = { {} }
          assert(step('chase', hunt, origin + 4), 'new danger ends an active handoff immediately')
        else
          assert(not step('next', hunt, origin + 9), 'the first leg finishes without a renewed chase')
          if case == 'new route' then
            mover.path = { hunt, next_leg }
            assert(step('chase', next_leg, origin + 10), 'a replacement route clears the deferral')
          else
            assert(not step('chase', next_leg, origin + 10), 'verify the next waypoint before yielding to a chase')
            assert(step('chase', nil, origin + 19), 'ownership ends when the native leg ends')
          end
        end
      end
    end,
  })
end
for _, case in ipairs({ 'repeat', 'disabled', 'unmatched', 'progress', 'new target',
  'missile', 'ground fire', 'close', 'on leg', 'interrupt', 'new route' }) do
  hunt_cycle(case)
end

PW.run('scripts/game/pilot.lua', {
  area = ANDARIEL_AREA, level = 8, frames = 0,
  loaded = function(W)
    show_boss(W, 90, 5)
    local boss = W.hostiles[1]
    local nearby = { id = 4, x = W.me.x + 2, y = W.me.y + 2 }
    local distant = { id = 5, x = W.me.x - 15, y = W.me.y, name = 'Zombie' }
    local shaman = { id = 6, x = distant.x, y = distant.y, name = 'Fallen Shaman' }
    local hybrid = { id = 7, x = distant.x, y = distant.y, ranged = true }
    local value = require 'lib.value'
    value.is_resurrector = function(u) return u == shaman end
    local funded, window = true, true
    local combat = {build={range=7}, neural={blows=function() return 3.5,6 end}}
    function combat:threat(_, _, accept)
      assert(not accept(boss) and accept(nearby) and accept(shaman) and accept(hybrid))
      assert(accept(distant) ~= window, 'only the funded boss window defers distant melee')
      return nearby
    end
    function combat:fight(_, _, accept, focus)
      assert(accept(nearby) and not focus, 'close company retains fight priority')
    end
    local state = require('lib.andariel').new({
      combat = combat, quest_done = function() end, restock = function() end, boss_sight = 40,
      company_window = true, company_pursuit = true, can_press = function() return funded end,
    })
    local m = { data = { boss_engaged = true, andariel_logged = true, andariel_noted = charon.now() } }
    state.enter(m)
    m.data.lured = true
    require('lib.services').prepare_antidote = function() end
    state.tick(m)
    boss.x = W.me.x + 9
    state.tick(m) -- within the boss's cast-and-escape horizon, beyond ordinary bolt range
    boss.x, window = W.me.x + 15, false
    state.tick(m) -- boss too far to interrupt the ordinary clearing policy
    boss.x, funded = W.me.x + 9, false
    state.tick(m)
    local beside_boss = { id = 8, x = boss.x + 13, y = boss.y }
    local remote = { id = 9, x = W.me.x - 25, y = W.me.y }
    function combat:threat(_, _, accept)
      assert(accept(nearby) and accept(beside_boss) and not accept(boss) and not accept(remote))
      return nearby
    end
    state = require('lib.andariel').new({
      combat = combat, quest_done = function() end, restock = function() end, boss_sight = 40,
      guard_radius = 16,
    })
    state.tick(m)
  end,
})

PW.run('scripts/game/pilot.lua', {
  area = ANDARIEL_AREA, level = 8, frames = 0,
  loaded = function(W)
    show_boss(W, 82, 9)
    local boss = W.hostiles[1]
    local shaman = { id = 112, x = W.me.x + 27, y = W.me.y, ranged = true }
    local add = { id = 134, x = W.me.x - 7, y = W.me.y }
    W.hostiles = { boss, shaman, add }
    for _, unit in ipairs(W.hostiles) do
      unit.type, unit.owner, unit.alive, unit.attackable = 'monster', -1, true, true
      unit.area, unit.life_percent = W.me.area, 82
    end
    local value = require 'lib.value'
    value.is_resurrector = function(u) return u == shaman end
    value.is_resurrectable = function() return false end
    value.priority = function(u) return u == shaman and 50 or 1 end
    local selected
    local combat = dofile('scripts/lib/combat.lua').new({range=7}, {
      blows = function() return 3.5, 6 end,
      fight = function(_, _, _, target) selected = target end,
    })
    local state = require('lib.andariel').new({
      combat = combat, quest_done = function() end, restock = function() end, boss_sight = 40,
      company_window = true, company_pursuit = true, hold_retreat = true, can_press = function() return true end,
    })
    local m = { data = { boss_engaged = true, andariel_logged = true, andariel_noted = charon.now() } }
    state.enter(m)
    m.data.lured = true
    require('lib.services').prepare_antidote = function() end
    local function target()
      W:step()
      selected = nil
      state.tick(m)
      return selected
    end
    combat.target_id, combat.retargeted = shaman.id, charon.now()
    assert(target() == add and combat.boss_last == boss.id, 'break a long chase for a nearby attack')
    add.alive = false
    assert(target() == shaman and combat.boss_last == boss.id, 'the distant shaman still blocks a duel')
    add.alive, shaman.x, combat.attack_reach = true, W.me.x + 8, 8
    assert(target() == shaman, 'keep a valid shot at the resurrector')
    shaman.x = W.me.x + 27
    -- A closing boss changes which company is worth pursuing. The caster
    -- can be busy with the near pack even when the far one has priority.
    state = require('lib.andariel').new({
      combat = combat, quest_done = function() end, restock = function() end,
      boss_sight = 40, hold_retreat = true, guard_cast = true,
    })
    combat.attack_reach = 7
    boss.x = W.me.x + 6
    add.x = W.me.x - 8.5 -- 3.5 contact plus two casts of 2.5 movement
    assert(target() == add and combat.boss_last == boss.id, 'two-cast boundary protects the casting position')
    add.x = W.me.x - 8.51
    assert(target() == boss and not combat.boss_last, 'do not chase the far shaman under boss pressure')
    combat.attack_reach = 9
    assert(target() == add and combat.boss_last == boss.id, 'a longer shot can clear company without chasing')
    boss.x = W.me.x + 6.01
    add.alive = false
    assert(target() == shaman and combat.boss_last == boss.id, 'restore full clearance outside boss reach')
    boss.x, add.alive = W.me.x + 6, true
    combat.holds_ordinary_retreat = function() return true end
    combat.ordinary_retreat = { waypoint = {x = W.me.x - 2, y = W.me.y} }
    combat.ground_clear = function() return true end
    assert(not target(), 'no new attack can interrupt a checked escape')
  end,
})

PW.run('scripts/game/pilot.lua', {
  area = ANDARIEL_AREA, level = 8, frames = 0,
  store = { ['act1.build'] = 'level12+andyfinish+bossdodge' },
  setup = function()
    local state = require('pilot.state')
    local new = state.new
    state.new = function(...) P = new(...); return P end
  end,
  loaded = function(W)
    show_boss(W, 75, 8)
    W.machine.state = 'andariel'
    W.machine.data.boss_engaged = true
    W.machine.data.boss_id = W.hostiles[1].id
    P.combat.dodge_with_retreat_owner = function() return true end
    P.combat.dodge = function() return false end
    P.combat.buff = function() return false end
    map.line_of_sight = function() return true end
    assert(not P.ADAPTER.dodge_and_buff(W.me), 'a visible duel keeps its ordinary controller')
    map.line_of_sight = function() return false end
    assert(P.ADAPTER.dodge_and_buff(W.me), 'loss of sight can retain a checked retreat despite past engagement')
    W.me.area = PW.COLD_PLAINS
    assert(not P.ADAPTER.dodge_and_buff(W.me), 'the boss handoff cannot follow the player into another area')
  end,
})

PW.real_print('script_pilot_andyfinish: all cases passed')
