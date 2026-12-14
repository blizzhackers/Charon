-- The step beside the target finished (scripts/pilot/facehold.lua; pilot arm `facehold`).
--
-- 1. The arm over the real executor: lib/combat's combat with its real follow_plan, and the real
--    neural:execute of lib/neural_combat on its own instance, the decisions scripted in place of
--    the policy's decide. A dispatched close arms the hold; a Charged Bolt at that target is then
--    held with zero requests sent while the step is proved under way; every other choice passes
--    and ends it; each release condition ends it on its own; the episode lines come out; decide and
--    execute are called once a choose, in order, and execute's answer is returned.
-- 2. Parity: the same scripted fight with and without the arm sends the same requests when no
--    close is chosen; and the pilot with and without the arm in the fake client.
-- 3. Two planted faults, each caught: the deadline left out (a stale hold), and every choice but a
--    wait held (a danger choice masked).
--
-- Run in a Lua state of its own (tests/script_host.cpp); paths are relative to the repository root.
local PW = dofile('tests/pilot_world.lua')
package.path = 'scripts/?.lua;' .. package.path
local real_print = print

local SOURCE = 'scripts/pilot/facehold.lua'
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
-- The world: one sorceress, one monster beside the spot she steps to.
------------------------------------------------------------------------------
local function world(facehold, opts)
  opts = opts or {}
  for name in pairs(package.loaded) do if name:match('^lib%.') then package.loaded[name] = nil end end
  local S = { t = 10000, frame = 100, sent = {}, log = {}, clear = true, state = 'farm', entered = 1 }
  local kv = {}
  store = { get = function(k) return kv[k] end, set = function(k, v) kv[k] = v end }
  charon = { game_id = function() return 1 end, now = function() return S.t end, frame = function() return S.frame end }
  S.me = { id = 100, type = 0, class_id = 1, name = 'F', x = 0.5, y = 0.5, area = 2, life = 100, max_life = 100,
    mana = 100, max_mana = 100, alive = true, stamina = 100, max_stamina = 100, mode = 1, left_skill = 0, right_skill = 38 }
  S.target = { id = 1, type = 'monster', alive = true, owner = -1, attackable = true, class_id = 1, name = 'test',
    life_percent = 100, x = opts.tx or 9.5, y = 0.5, area = 2 }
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
  S.decides, S.executes = 0, 0
  -- The policy's decide, scripted: a decision as decide makes one, for S.next.
  inst.decide = function(self, cc, me, target, global)
    S.decides = S.decides + 1
    S.order = (S.order or '') .. 'd'
    return { owner = self, combat = cc, at = charon.now(), frame = charon.frame(), player = me.id, area = me.area,
      player_type = me.type, player_class = me.class_id, player_name = me.name,
      target = target and target.id, target_type = target and target.type, target_class = target and target.class_id,
      target_area = target and target.area, global = global, evaluated = true, action = S.next }
  end
  inst.execute = function(self, ...)
    S.executes = S.executes + 1
    S.order = S.order .. 'e'
    S.executed = select(4, ...) and select(4, ...).action
    return neural.execute(self, ...)
  end
  if facehold then
    local hold = facehold.new({ now = charon.now, frame = charon.frame, game_id = charon.game_id,
      motion = function() return game.motion() end, unit = function(id) return game.unit('monster', id) end,
      state = function() return S.state, S.entered end,
      line_clear = function(...) return map.line_clear(...) end, log = print })
    inst.choose = hold.choose
    S.hold = hold
  end
  -- One frame: she has moved by `dx`; the client's motion shows the walk to the spot (or not).
  function S.step(dx, moving)
    S.t, S.frame = S.t + 40, S.frame + 1
    S.me.x = S.me.x + (dx or 0)
    local spot = S.spot or { x = math.floor(S.target.x) - 0.5, y = 0.5 }
    S.motion = moving ~= false and { game_id = 1, frame = S.frame, player_id = 100, area = 2, active = true, mode = 3,
      target_token_present = false, pending_action = 0, queued_action = 0,
      goal_x = math.floor(spot.x), goal_y = math.floor(spot.y), end_x = math.floor(spot.x), end_y = math.floor(spot.y),
      target_x = math.floor(spot.x), target_y = math.floor(spot.y) } or nil
  end
  -- One choice of the policy, through the instance's choose (the arm's, or the method).
  function S.choose(action, global)
    S.next = action
    local before = #S.sent
    local result = inst:choose(c, S.me, S.target, global)
    return result, #S.sent - before
  end
  S.CLOSE = function()
    local x = math.floor(S.target.x) - 0.5
    S.spot = { x = x, y = 0.5 }
    return { name = 'close', family = 'move', spot = { found = true, x = x, y = 0.5, path = { { x = x, y = 0.5 } },
      danger_here = 0, danger_there = 0, missile_there = 0, hazard_there = 0 } }
  end
  S.BOLT = function() return { name = 'Charged Bolt', family = 'bolt', skill = { id = 38, name = 'Charged Bolt', level = 4, mana = 3 },
    damage = 10, target_damage = 10, seconds = 0.5, attack = true } end
  return S, c, inst
end
local function restore() print = real_print end

------------------------------------------------------------------------------
-- 1. The arm over the real executor.
------------------------------------------------------------------------------
local function unit_checks(facehold)
  -- Armed by a dispatched close; a bolt then held with nothing sent.
  local S, c = world(facehold)
  local result, sent = S.choose(S.CLOSE())
  assert(sent == 1 and S.sent[1] == 'move 8.5,0.5' and result == true, 'the close step is sent by the real executor')
  assert(S.hold.holding() and c.plan.issued and c.plan.sent_x == 8.5, 'and arms the hold on its issued plan')
  assert(find(S.log, 'facehold: close leg episode 1 target=1 to (8.5,0.5): 8.0 from the spot, 1.0 from the target, deadline 971 ms') == 1)
  S.step(0.3)
  S.order = ''
  result, sent = S.choose(S.BOLT())
  assert(sent == 0 and result == false and S.executed == nil, 'a Charged Bolt during the step: held, nothing sent')
  assert(S.order == 'de' and S.decides == 2 and S.executes == 2, 'decide then execute, once each a choose')
  assert(find(S.log, 'facehold: held Charged Bolt at target=1 (incumbent pick), 7.7 from the spot, frame 1 of the hold, episode 1') == 1)
  local tried = c.neural.close_tried
  assert(tried and tried.count == 1 and not (c.neural.close_shut and c.neural.close_shut[1]),
    'held ticks are not close tries: the incumbent counted one, and rests nothing')
  -- Held on every proved frame, then arrival: the bolt passes from beside the target.
  for _ = 1, 26 do
    S.step(0.5)
    result, sent = S.choose(S.BOLT())
    if not S.hold.holding() then break end
    assert(sent == 0, 'still walking: nothing sent')
  end
  assert(find(S.log, 'facehold: released (arrived) episode 1') == 1, 'arrival releases the hold')
  assert(S.sent[#S.sent] == 'cast 1' and sent == 1, 'and the incumbent\'s bolt is cast')
  assert(find(S.log, 'facehold: cast episode 1 Charged Bolt at target=1 from 1.') == 1, 'the cast is logged with its distance')
  restore()

  -- Each release condition on its own: the bolt is then the incumbent's, sent.
  local CASES = {
    { 'deadline', function(S) for _ = 1, 30 do S.step(0.25); if S.t - 10000 > 971 then break end; S.choose(S.BOLT()) end end },
    { 'stalled', function(S) for _ = 1, 4 do S.step(0); if _ < 4 then S.choose(S.BOLT()) end end end },
    { 'life', function(S) S.step(0.3); S.me.life = 99 end },
    { 'missile', function(S, c) S.step(0.3); c.missile_lanes = { {} } end },
    { 'hostile', function(S) S.step(0.3); S.monsters[2] = { id = 2, type = 'monster', alive = true, owner = -1, attackable = true,
      class_id = 1, name = 'new', x = 1.5, y = 1.5, area = 2 } end },
    { 'motion', function(S) S.step(0.3, false) end },
    { 'motion', function(S) S.step(0.3); S.motion.queued_action = 5 end },
    { 'motion', function(S) S.step(0.3); S.motion.goal_x = 3 end },
    { 'motion', function(S) S.step(0.3); S.motion.frame = S.frame - 1 end },
    { 'target_moved', function(S) S.step(0.3); S.target.x = 12.5 end },
    { 'target', function(S) S.step(0.3); S.target.alive = false end },
    { 'line', function(S) S.step(0.3); S.clear = false end },
    { 'action', function(S, c) S.step(0.3); c.last_action = c.last_action - 1 end },
    { 'plan', function(S, c) S.step(0.3); c.plan.sent_x = 7.5 end },
    { 'state', function(S) S.step(0.3); S.entered = 2 end },
    { 'area', function(S) S.step(0.3); S.me.area = 3 end },
    { 'engagement', function(S, c) S.step(0.3); c.target_id = 9 end },
    { 'arrived', function(S) S.step(7.6) end },
  }
  for _, case in ipairs(CASES) do
    local S, c = world(facehold)
    S.choose(S.CLOSE())
    case[2](S, c)
    local before = #S.sent
    S.choose(S.BOLT())
    assert(not S.hold.holding(), 'released: ' .. case[1])
    assert(find(S.log, 'facehold: released (' .. case[1] .. ')') == 1, 'by its own cause: ' .. case[1] .. ' | ' .. (S.log[#S.log - 1] or ''))
    local cast = S.target.alive ~= false and S.me.area == 2
    if cast then assert(#S.sent > before, 'and the bolt passes untouched: ' .. case[1]) end
    restore()
  end

  -- Every other choice passes untouched and ends the hold: the danger responses, the other
  -- attacks, a wait, every move, a global dodge.
  local OTHERS = {
    { 'policy:kite', { name = 'kite', family = 'move', away = true, spot = { found = true, x = -3.5, y = 0.5, path = { { x = -3.5, y = 0.5 } },
      danger_here = 3, danger_there = 0 } }, 'move -3.5,0.5' },
    { 'policy:escape', { name = 'escape', family = 'move', spot = { found = true, x = -3.5, y = 2.5, path = { { x = -3.5, y = 2.5 } },
      danger_here = 3, danger_there = 0 } }, 'move -3.5,2.5' },
    { 'policy:Frost Nova', { name = 'Frost Nova', family = 'nova', skill = { id = 44 }, attack = true, nova = true, self_cast = true,
      damage = 1, seconds = 0.5 }, 'self ' },
    { 'policy:Static Field', { name = 'Static Field', family = 'static', skill = { id = 42 }, attack = true, damage = 5, seconds = 0.5 }, 'cast 1' },
    { 'policy:melee', { name = 'melee', attack = true, melee = true, damage = 2, seconds = 0.6 }, 'cast 1' },
    { 'policy:wait', { name = 'wait' }, nil },
    { 'policy:approach', { name = 'approach', family = 'move', spot = { found = true, x = 6.5, y = 0.5, path = { { x = 6.5, y = 0.5 } },
      danger_here = 0, danger_there = 0 } }, 'move 6.5,0.5' },
    { 'dodge', { name = 'escape', family = 'move', spot = { found = true, x = 0.5, y = 3.5, path = { { x = 0.5, y = 3.5 } },
      danger_here = 1, danger_there = 0 } }, 'move 0.5,3.5', true },
  }
  for _, case in ipairs(OTHERS) do
    local S, c = world(facehold)
    S.choose(S.CLOSE())
    S.step(0.3)
    c.last_action = S.t - 200 -- (the executor's own pacing, so that a move may go at once)
    S.hold.holding().last_action = c.last_action
    local before = #S.sent
    S.choose(case[2], case[4])
    assert(not S.hold.holding() and find(S.log, 'facehold: released (' .. case[1] .. ')') == 1, 'ends the hold: ' .. case[1])
    assert(S.executed == case[2], 'the incumbent\'s choice reaches execute untouched: ' .. case[1])
    if case[3] then
      assert(#S.sent > before and S.sent[#S.sent]:find(case[3], 1, true), 'and is sent: ' .. case[1] .. ' ' .. tostring(S.sent[#S.sent]))
    end
    restore()
  end

  -- A fresh close arms again; an episode with no same-target cast in 3 s is said to be one.
  S, c = world(facehold)
  S.choose(S.CLOSE())
  S.step(0.3)
  S.choose({ name = 'wait' })
  for _ = 1, 80 do S.step(0) end
  S.choose({ name = 'wait' })
  assert(find(S.log, 'facehold: no cast episode 1 target=1 (3 s)') == 1, 'an episode without a cast')
  S.me.x = 0.5
  c.last_action = S.t - 200
  S.choose(S.CLOSE())
  assert(S.hold.holding() and find(S.log, 'facehold: close leg episode 2') == 1, 'a fresh close arms a new episode')
  restore()

  -- A close the executor did not send (refused) arms nothing.
  S, c = world(facehold)
  act.move = function() return false end
  S.choose(S.CLOSE())
  assert(not S.hold.holding() and find(S.log, 'facehold: close leg') == 0, 'a refused step arms no hold')
  restore()
end

------------------------------------------------------------------------------
-- 2. Parity.
------------------------------------------------------------------------------
local function parity_checks(facehold)
  -- A fight without a close: the same requests with and without the arm.
  local function fight(module)
    local S, c = world(module)
    local script = { S.BOLT(), { name = 'wait' }, S.BOLT(),
      { name = 'kite', family = 'move', away = true, spot = { found = true, x = -3.5, y = 0.5, path = { { x = -3.5, y = 0.5 } },
        danger_here = 3, danger_there = 0 } }, S.BOLT() }
    local results = {}
    for i, action in ipairs(script) do
      S.step(0)
      c.last_action = S.t - 200
      results[i] = tostring((S.choose(action)))
    end
    restore()
    return table.concat(S.sent, '|'), table.concat(results, ',')
  end
  local base_sent, base_results = fight(nil)
  local arm_sent, arm_results = fight(facehold)
  assert(base_sent == arm_sent and base_results == arm_results, 'no close chosen: the arm sends what the incumbent sends: '
    .. base_sent .. ' / ' .. arm_sent)
  -- The arm off: the instance has no choose of its own.
  local _, _, inst = world(nil)
  assert(rawget(inst, 'choose') == nil, 'with the arm off the method is the incumbent one')
  restore()
end

local function world_checks()
  local scenario = function(build)
    return { area = PW.TOWN, level = 7, den = 'done', frames = 16, gold = 2000, store = { ['act1.build'] = build } }
  end
  local base = PW.run('scripts/game/pilot.lua', scenario('level12'))
  local arm = PW.run('scripts/game/pilot.lua', scenario('level12+facehold'))
  assert(find(arm.log, 'pilot: arm facehold') == 1 and find(base.log, 'pilot: arm') == 0, 'the arm says it is on, once')
  PW.compare('facehold', base.requests, arm.requests, 'requests')
  PW.compare('facehold', base.transitions, arm.transitions, 'transitions')
  -- A name the pilot does not know is still an error, as an unknown variant is.
  local ok, err = pcall(PW.run, 'scripts/game/pilot.lua', scenario('level12+nosucharm'))
  assert(not ok and tostring(err):find('no build variant "nosucharm"', 1, true), 'an unknown name raises: ' .. tostring(err))
end

------------------------------------------------------------------------------
-- 3. Planted faults.
------------------------------------------------------------------------------
local FAULTS = {
  { name = 'the deadline left out (a stale hold)', swap = { "if t > h.due then return 'deadline' end", '' } },
  { name = 'every choice but a wait held (a danger choice masked)',
    swap = { "local eligible = not global and a and a.family == 'bolt' and a.name == 'Charged Bolt'",
      "local eligible = not global and a and a.name ~= 'wait'" } },
}

local saved = { game = game, act = act, map = map, charon = charon, store = store }
local function reset() for k, v in pairs(saved) do _G[k] = v end; restore() end
local real = module_from(nil)
unit_checks(real)
parity_checks(real)
reset()
world_checks()
for _, fault in ipairs(FAULTS) do
  local ok, err = pcall(unit_checks, module_from(fault.swap))
  reset()
  assert(not ok, 'planted fault not caught: ' .. fault.name)
  real_print(string.format('facehold: planted fault caught (%s): %s', fault.name, tostring(err):gsub('\n.*', '')))
end
for name in pairs(package.loaded) do if name:match('^lib%.') then package.loaded[name] = nil end end

print('pilot facehold checks passed')
