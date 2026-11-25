-- The step beside the target taken first (scripts/pilot/closefirst.lua; pilot arms `closefirst`
-- and `closeall`).
--
-- 1. The substitution, with the real network (lib/combat_weights, the native scorer) ranking the
--    rows a scripted decide hands the instance's own rank, and the real lib/combat executor: on
--    each condition and its negation, for both arms. The executed action is the incumbent's own
--    close candidate exactly when the winner is the Charged Bolt from beyond 2.5, no finishing
--    cast, the close step ranked with a finite score above -5, its grave unit inactive (and its
--    heavy unit too for `closefirst`), and the model read agrees with the scores ranked; anything
--    else leaves the incumbent's winner in force.
-- 2. The shared hold (pilot/facehold.lua) after a substituted step: armed, a Charged Bolt held with
--    nothing sent, released on arrival to the incumbent's own bolt that tick, the cast logged;
--    under the arm's name. (The hold's every release is the facehold suite's, which runs unchanged.)
-- 3. The pilot with and without the arms in the fake client: nothing loaded and the same streams
--    without; an unknown name and two arms on one choose refused.
-- 4. Two planted faults, each caught: `heavy` ignored under `closefirst`; a finishing cast replaced.
--
-- Run in a Lua state of its own (tests/script_host.cpp); paths are relative to the repository root.
local PW = dofile('tests/pilot_world.lua')
package.path = 'scripts/?.lua;' .. package.path
local real_print = print

local SOURCE = 'scripts/pilot/closefirst.lua'
local function read(path)
  local f = assert(io.open(path, 'rb'))
  local text = f:read('*a')
  f:close()
  return text
end
local function module_from(swap)
  local text = read(SOURCE)
  if swap then
    local at = text:find(swap[1], 1, true)
    assert(at and not text:find(swap[1], at + 1, true), 'planted fault: the text to replace is in the module once')
    text = text:sub(1, at - 1) .. swap[2] .. text:sub(at + #swap[1])
  end
  return assert(loadstring(text, '=' .. SOURCE))()
end
local function find(lines, pattern)
  local n = 0
  for _, line in ipairs(lines) do if line:find(pattern, 1, true) then n = n + 1 end end
  return n
end

------------------------------------------------------------------------------
-- The world: the real combat and policy instance, a scripted decide over rows the real scorer
-- ranks through the instance's own rank.
------------------------------------------------------------------------------
local function world(closefirst, variant, opts)
  opts = opts or {}
  for name in pairs(package.loaded) do if name:match('^lib%.') then package.loaded[name] = nil end end
  local S = { t = 10000, frame = 100, sent = {}, log = {}, clear = true, state = 'farm', entered = 1 }
  local kv = {}
  store = { get = function(k) return kv[k] end, set = function(k, v) kv[k] = v end }
  charon = { game_id = function() return 7 end, now = function() return S.t end, frame = function() return S.frame end }
  S.me = { id = 100, type = 0, class_id = 1, name = 'F', x = opts.mx or 0.5, y = 0.5, area = 2, life = 100, max_life = 100,
    mana = 100, max_mana = 100, alive = true, stamina = 100, max_stamina = 100, mode = 1, left_skill = 0, right_skill = 38 }
  S.target = { id = 1, type = 'monster', alive = true, owner = -1, attackable = true, class_id = 1, name = 'test',
    life_percent = 100, x = 4.5, y = 0.5, area = 2 }
  S.monsters = { S.target }
  game = {
    me = function() return S.me end,
    units = function(kind) return kind == 'monster' and S.monsters or {} end,
    unit = function(_, id) for _, u in ipairs(S.monsters) do if u.id == id then return u end end end,
    skills = function() return {} end, state = function() return false end, items = function() return {} end,
    motion = function() return S.motion end,
    monster_info = function() return nil end, level_name = function(id) return 'area' .. id end,
  }
  act = {
    ready = function() return true end,
    select_skill = function(_, id) S.sent[#S.sent + 1] = 'skill ' .. id; return true end,
    cast_at = function(_, target) S.sent[#S.sent + 1] = 'cast ' .. target.id; return { started = true } end,
    cast = function(_, x, y) S.sent[#S.sent + 1] = 'self ' .. x .. ',' .. y; return { started = true } end,
    move = function(x, y) S.sent[#S.sent + 1] = string.format('move %.1f,%.1f', x, y); return true end,
  }
  map = { line_clear = function() return S.clear end, line_of_sight = function() return true end,
    hazard_clear = function() return true end,
    safe_spot = function() return { found = false, path = {}, danger_here = 0, danger_there = 0, open_sectors = 8 } end }
  print = function(line) S.log[#S.log + 1] = tostring(line) end
  local value = require('lib.value')
  value.life = function() return 100 end
  value.cast_damage = function() return 10 end
  local combat = require('lib.combat')
  local neural = require('lib.neural_combat')
  local c = combat.new({ range = 7, element = 'lightning' })
  c.target_id = 1
  local inst = c.neural
  -- The candidates of a decision and their features (rows made by the real scorer).
  function S.candidates(spec)
    local actions, rows = {}, {}
    local function add(action, features)
      actions[#actions + 1] = action
      rows[#rows + 1] = inst.scorer:row(features)
    end
    local x = math.floor(S.target.x) - 0.5
    S.spot = { x = x, y = 0.5 }
    add({ name = 'Charged Bolt', family = 'bolt', skill = { id = 38, name = 'Charged Bolt', level = 4, mana = 3 },
      damage = 10, target_damage = 10, seconds = 0.5, attack = true },
      { tempo = 1, finish = spec.finish or 0.5, engaged = true, mana = 1, mana_cost = 0.1, thrift = 1, continuity = true })
    if spec.close ~= false then
      add({ name = 'close', family = 'move', spot = { found = true, x = x, y = 0.5, path = { { x = x, y = 0.5 } },
        danger_here = 0, danger_there = 0, missile_there = 0, hazard_there = 0 } },
        { tempo = spec.tempo or 0.8, progress = spec.progress or 0, move = true, time = 0.2, engaged = true, mana = 1,
          lethality_after = spec.lethality or 0.1, missile_after = spec.missile or 0, thrift = 1 })
    end
    if spec.kite then
      add({ name = 'kite', family = 'move', away = true, spot = { found = true, x = -3.5, y = 0.5, path = { { x = -3.5, y = 0.5 } },
        danger_here = 3, danger_there = 0 } }, { tempo = 0, move = true, engaged = true, mana = 1, thrift = 1, wait = false,
          continuity = false, finish = 0, outlast = 0, target_priority = 0, relief = 0, nova = false, progress = 0,
          lethality_after = 0, missile_after = 0, time = 0.1, target_chill = false, kite_intent = 0, mana_cost = 0,
          [spec.kite] = 1 })
    end
    return actions, rows
  end
  -- The policy's decide, scripted: the rows ranked by the instance's own rank, the winner chosen.
  inst.decide = function(self, cc, me, target, global)
    local actions, rows = S.candidates(S.spec)
    local index, scores
    if not S.spec.unranked then index, scores = self:rank(actions, rows) else index = 1 end
    S.scores, S.actions = scores, actions
    local action = actions[index]
    if S.spec.mismatch then action = { name = 'Charged Bolt', family = 'bolt', skill = actions[1].skill, attack = true } end
    return { owner = self, combat = cc, at = charon.now(), frame = charon.frame(), player = me.id, area = me.area,
      player_type = me.type, player_class = me.class_id, player_name = me.name,
      target = target and target.id, target_type = target and target.type, target_class = target and target.class_id,
      target_area = target and target.area, global = global, evaluated = true, action = action }
  end
  inst.execute = function(self, ...)
    S.executed = select(4, ...) and select(4, ...).action
    return neural.execute(self, ...)
  end
  if closefirst then
    local weights = opts.weights or require('lib.residual').apply(require('lib.combat_weights'), nil)
    local arm = closefirst.new({ variant = variant, weights = weights, rank = neural.rank,
      now = charon.now, frame = charon.frame, game_id = charon.game_id,
      motion = function() return game.motion() end, unit = function(id) return game.unit('monster', id) end,
      state = function() return S.state, S.entered end,
      line_clear = function(...) return map.line_clear(...) end, log = print })
    inst.rank, inst.choose = arm.rank, arm.choose
    S.arm = arm
  end
  function S.step(dx, moving)
    S.t, S.frame = S.t + 40, S.frame + 1
    S.me.x = S.me.x + (dx or 0)
    local spot = S.spot or { x = math.floor(S.target.x) - 0.5, y = 0.5 }
    S.motion = moving ~= false and { game_id = 7, frame = S.frame, player_id = 100, area = 2, active = true, mode = 3,
      target_token_present = false, pending_action = 0, queued_action = 0,
      goal_x = math.floor(spot.x), goal_y = math.floor(spot.y), end_x = math.floor(spot.x), end_y = math.floor(spot.y),
      target_x = math.floor(spot.x), target_y = math.floor(spot.y) } or nil
  end
  function S.choose(spec, global)
    S.spec, S.executed = spec, nil
    -- (The executor's own pacing, so that a move may go at once; never under a hold, whose action
    -- clock must stand.)
    if not (S.arm and S.arm.holding()) then c.last_action = S.t - 200 end
    local before = #S.sent
    local result = inst:choose(c, S.me, S.target, global)
    return S.executed and S.executed.name or 'none', #S.sent - before, result
  end
  return S, c, inst
end
local function restore() print = real_print end

------------------------------------------------------------------------------
-- 1. The substitution.
------------------------------------------------------------------------------
local function score(S, name)
  for i, a in ipairs(S.actions) do if a.name == name then return S.scores[i] end end
end
local function unit_checks(closefirst)
  for _, variant in ipairs({ 'first', 'all' }) do
    local arm = variant == 'all' and 'closeall' or 'closefirst'
    local function case(spec, opts)
      local S = world(closefirst, variant, opts)
      local executed, sent = S.choose(spec)
      restore()
      return executed, S, sent
    end
    -- Every condition holds: the incumbent's own close step is what is executed.
    local executed, S, sent = case({})
    assert(score(S, 'Charged Bolt') > score(S, 'close') and score(S, 'close') > -5, 'the bolt wins, the step is ranked above -5')
    assert(executed == 'close' and sent == 1 and S.sent[1] == 'move 3.5,0.5', arm .. ': the step is taken: ' .. executed)
    assert(S.executed == S.actions[2], arm .. ': the incumbent\'s own close candidate, not a copy')
    assert(find(S.log, arm .. ': step for the bolt at target=1 from 4.0 (margin ') == 1
      and find(S.log, '; heavy=0) game=7 frame=100') == 1, arm .. ': the substitution is logged')
    assert(find(S.log, arm .. ': close leg episode 1 target=1 to (3.5,0.5)') == 1 and find(S.log, '(substituted)') == 1,
      arm .. ': and its leg armed the hold, marked substituted')
    -- The step's heavy unit active (grave not, score above -5): `closefirst` keeps the bolt, `closeall` steps.
    executed, S = case({ lethality = 0.3 })
    assert(score(S, 'close') > -5, 'heavy case: above the flat refusal')
    if variant == 'first' then
      assert(executed == 'Charged Bolt' and find(S.log, 'closefirst: kept the bolt (heavy) at target=1 from 4.0') == 1,
        'closefirst: heavy keeps the bolt: ' .. executed)
    else
      assert(executed == 'close' and find(S.log, '; heavy=1) game=7') == 1, 'closeall: heavy is stepped: ' .. executed)
    end
    -- The grave unit active with the score still above -5: both keep the bolt.
    executed, S = case({ lethality = 0.42, tempo = 1, progress = 1 })
    assert(score(S, 'close') > -5, 'grave case: above the flat refusal: ' .. score(S, 'close'))
    assert(executed == 'Charged Bolt' and find(S.log, arm .. ': kept the bolt (grave)') == 1, arm .. ': grave keeps the bolt')
    -- The flat refusal (a missile at the step's end), grave inactive: the bolt.
    executed, S = case({ missile = 1 })
    assert(score(S, 'close') <= -5 and executed == 'Charged Bolt' and find(S.log, arm .. ': kept the bolt (flat)') == 1,
      arm .. ': a flatly refused step is not taken')
    -- A finishing cast: the bolt.
    executed, S = case({ finish = 1 })
    assert(executed == 'Charged Bolt' and find(S.log, arm .. ': kept the bolt (finisher)') == 1, arm .. ': a finishing cast stands')
    -- From 2.5 or nearer: the bolt, and nothing said.
    executed, S = case({}, { mx = 2.0 })
    assert(executed == 'Charged Bolt' and find(S.log, arm .. ':') == 0, arm .. ': near enough: the incumbent, silently')
    -- No step on offer: the bolt.
    executed, S = case({ close = false })
    assert(executed == 'Charged Bolt' and find(S.log, arm .. ': kept the bolt (unoffered)') == 1, arm .. ': no step offered')
    -- Another winner (a kite with the incumbent's escape weight): passed as chosen, nothing said.
    executed, S = case({ kite = 'relief' })
    assert(executed == 'kite' and find(S.log, arm .. ':') == 0, arm .. ': another winner is the incumbent\'s: ' .. executed)
    -- Evidence: a decision whose action is not the ranked winner, no ranking at all, a model that
    -- is not the one played; and a global decision (a dodge) is never touched.
    executed, S = case({ mismatch = true })
    assert(executed == 'Charged Bolt' and find(S.log, arm .. ': kept the bolt (evidence)') == 1, arm .. ': mismatched winner')
    executed, S = case({ unranked = true })
    assert(executed == 'Charged Bolt' and find(S.log, arm .. ': kept the bolt (evidence)') == 1, arm .. ': no capture')
    local other = require('lib.residual').apply(require('lib.combat_weights'), nil)
    local changed = {}
    for k, v in pairs(other) do changed[k] = v end
    changed.w2 = {}
    for i, v in ipairs(other.w2) do changed.w2[i] = v end
    changed.w2[1] = changed.w2[1] + 1 -- tempo's output weight: not the model the scorer plays
    executed, S = case({}, { weights = changed })
    assert(executed == 'Charged Bolt' and find(S.log, arm .. ': kept the bolt (evidence)') == 1, arm .. ': another model')
    S = world(closefirst, variant)
    executed = S.choose({}, true)
    restore()
    assert(executed == 'Charged Bolt' and find(S.log, arm .. ':') == 0, arm .. ': a global decision is not touched')
    -- The `kept` lines are said at most once a second a cause.
    S = world(closefirst, variant)
    S.choose({ finish = 1 }); S.step(0); S.choose({ finish = 1 })
    restore()
    assert(find(S.log, 'kept the bolt (finisher)') == 1, arm .. ': at most once a second')
  end

  -- 2. The shared hold after a substituted step, under the arm's name.
  local S = world(closefirst, 'first')
  local executed, sent = S.choose({})
  assert(executed == 'close' and sent == 1 and S.arm.holding(), 'substituted, dispatched, held')
  S.step(0.5)
  executed, sent = S.choose({})
  assert(executed == 'none' and sent == 0, 'a Charged Bolt while the step is walked: held, nothing sent')
  assert(find(S.log, 'closefirst: held Charged Bolt at target=1 (incumbent pick)') == 1)
  for _ = 1, 10 do
    S.step(0.5)
    executed, sent = S.choose({})
    if not S.arm.holding() then break end
  end
  assert(find(S.log, 'closefirst: released (arrived) episode 1') == 1, 'arrival releases the hold')
  assert(executed == 'Charged Bolt' and S.sent[#S.sent] == 'cast 1', 'to the incumbent\'s bolt that tick, not another step')
  assert(find(S.log, 'closefirst: cast episode 1 Charged Bolt at target=1 from ') == 1, 'the cast after the step is logged')
  assert(find(S.log, 'facehold:') == 0, 'all under the arm\'s name')
  -- Beside the target now: the bolt is the incumbent's, and no new step.
  S.step(0)
  executed = S.choose({})
  restore()
  assert(executed == 'Charged Bolt', 'from beside the target the bolt is cast')
  -- Every other choice clears the hold (the facehold suite covers each release).
  S = world(closefirst, 'all')
  S.choose({})
  S.step(0.5)
  executed = S.choose({ kite = 'relief' })
  restore()
  assert(executed == 'kite' and not S.arm.holding() and find(S.log, 'closeall: released (policy:kite)') == 1,
    'a kite passes and clears the hold')
  -- With neither arm the instance has no rank or choose of its own.
  local _, _, inst = world(nil)
  restore()
  assert(rawget(inst, 'choose') == nil and rawget(inst, 'rank') == nil, 'no arm: the incumbent\'s methods')
end

------------------------------------------------------------------------------
-- 3. The pilot with and without the arms.
------------------------------------------------------------------------------
local function world_checks()
  local scenario = function(build)
    return { area = PW.TOWN, level = 7, den = 'done', frames = 16, gold = 2000, store = { ['act1.build'] = build } }
  end
  local base = PW.run('scripts/game/pilot.lua', scenario('level12'))
  assert(package.loaded['pilot.closefirst'] == nil and package.loaded['pilot.facehold'] == nil, 'no arm: nothing of it loaded')
  for _, arm in ipairs({ 'closefirst', 'closeall' }) do
    local run = PW.run('scripts/game/pilot.lua', scenario('level12+' .. arm))
    assert(find(run.log, 'pilot: arm ' .. arm .. ':') == 1 and find(base.log, 'pilot: arm') == 0, arm .. ': said once')
    PW.compare(arm, base.requests, run.requests, 'requests')
    PW.compare(arm, base.transitions, run.transitions, 'transitions')
  end
  for _, pair in ipairs({ 'facehold+closefirst', 'closefirst+closeall' }) do
    local ok, err = pcall(PW.run, 'scripts/game/pilot.lua', scenario('level12+' .. pair))
    assert(not ok and tostring(err):find('cannot be played together', 1, true), pair .. ' refused: ' .. tostring(err))
  end
  local ok, err = pcall(PW.run, 'scripts/game/pilot.lua', scenario('level12+closenone'))
  assert(not ok and tostring(err):find('no build variant "closenone"', 1, true), 'an unknown name raises: ' .. tostring(err))
end

------------------------------------------------------------------------------
-- 4. Planted faults.
------------------------------------------------------------------------------
local FAULTS = {
  { name = 'heavy ignored under closefirst',
    swap = { "if heavy and heavy_too then return kept('heavy', target, d) end", '' } },
  { name = 'a finishing cast replaced by a step',
    swap = { "if not winner_row or not ((winner_row[FINISH] or 0) < 1) then return kept('finisher', target, d) end", '' } },
}

local saved = { game = game, act = act, map = map, charon = charon, store = store }
local function reset() for k, v in pairs(saved) do _G[k] = v end; restore() end
unit_checks(module_from(nil))
reset()
world_checks()
for _, fault in ipairs(FAULTS) do
  local mutant = module_from(fault.swap)
  local ok, err = pcall(unit_checks, mutant)
  reset()
  assert(not ok, 'planted fault not caught: ' .. fault.name)
  real_print(string.format('closefirst: planted fault caught (%s): %s', fault.name, tostring(err):gsub('\n.*', '')))
end
for name in pairs(package.loaded) do if name:match('^lib%.') or name:match('^pilot%.') then package.loaded[name] = nil end end

print('pilot closefirst checks passed')
