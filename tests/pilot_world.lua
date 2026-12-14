-- A fake client for driving game/act1.lua and game/pilot.lua frame by frame (the pilot's
-- host tests: tests/script_pilot_diff.lua, tests/script_pilot_units.lua).
--
--   local PW = dofile('tests/pilot_world.lua')
--   local W = PW.run('scripts/game/pilot.lua', { area = PW.TOWN, frames = 70, store = {...},
--     setup = function(W, stubs) end, loaded = function(W) end, script = function(W) end })
--   PW.differential(name, scenario, { 'pattern seen in the stream', ... })
--
-- The client is a fake world that answers the bindings and reacts to requests as the
-- game would at the grain these scenarios need (a click on a waypoint opens its panel
-- on the next frame, a ride moves her, a scroll stands a portal, and so on). The
-- libraries that do heavy work (combat, travel, services, exploration, levelling) are
-- stand-ins that send their own requests through the same bindings, so what they ask
-- is in the stream too. The machine, lib/action, lib/world and lib/builds are real.
--
-- Paths are relative to the repository root.
package.path = 'scripts/?.lua;' .. package.path

local real_print = print
local function noop() end

------------------------------------------------------------------------------
-- The world: one per run, made from a scenario.
------------------------------------------------------------------------------
local TOWN, BLOOD_MOOR, COLD_PLAINS, DEN, WP_CLASS = 1, 2, 3, 8, 119
local function new_world(scenario)
  local W = { frame = 0, t = 100000, game = 7, requests = {}, transitions = {}, log = {}, effects = {},
    ui = {}, store = {}, revision = 10, players = { supported = true, configured = 1, revision = 0 },
    waypoints = { [TOWN] = true, [COLD_PLAINS] = true }, hostiles = {}, flags = {}, kills = 0, left = false }
  for k, v in pairs(scenario.store or {}) do W.store[k] = v end
  W.me = { name = 'Diff', id = 1, class = 'sorceress', difficulty = 0, act = 0, level = scenario.level or 7,
    area = scenario.area or TOWN, in_town = (scenario.area or TOWN) == TOWN, alive = true, can_act = true, mode = 1,
    x = 100.5, y = 100.5, life = 100, max_life = 100, mana = 80, max_mana = 80, gold = scenario.gold or 1000,
    stash_gold = 0, experience = 20000, stat_points = 0, skill_points = 0 }
  W.items = { { id = 300, code = 'tsc', location = 'container', page = 0, name = 'Scroll of Town Portal' } }
  for _, item in ipairs(scenario.items or {}) do -- each run its own copy: the world moves them
    local copy = {}
    for k, v in pairs(item) do copy[k] = v end
    W.items[#W.items + 1] = copy
  end
  -- The Den's quest record: 'done' (the default), 'open' or 'pending' (the reward not yet taken).
  local den = scenario.den or 'done'
  W.quests = { [1] = { completed = den == 'done', reward_pending = den == 'pending', started = den ~= 'open' } }
  W.npcs, W.offers, W.merc = scenario.npcs or {}, scenario.offers or {}, scenario.merc
  -- How the world answers (the fixtures' reply queues): frames until a portal crossing lands,
  -- a key closes its panel, a quest refresh is applied; and how a players count is answered
  -- ('ack' the default, 'refuse': the binding says no, 'unack': no new acknowledgement,
  -- 'stale': the count shown under an unchanged revision).
  W.portal_delay, W.key_delay, W.refresh_delay = scenario.portal_delay or 1, scenario.key_delay or 1, scenario.refresh_delay or 1
  W.players_mode = scenario.players_mode or 'ack'
  if scenario.waypoints then -- each run its own list: a scenario may change it
    W.waypoints = {}
    for k, v in pairs(scenario.waypoints) do W.waypoints[k] = v end
  end
  function W:place()
    -- Objects of the level she is in: its waypoint, and her portal where one stands.
    local objects = {}
    local wp = self.me.area == TOWN and { x = 105, y = 100 } or { x = 503, y = 500 }
    if self.me.area == TOWN or self.me.area == COLD_PLAINS then
      objects[1] = { id = 900 + self.me.area, class_id = WP_CLASS, waypoint = true, x = wp.x, y = wp.y, mode = 0, name = 'Waypoint' }
    end
    if self.portal and self.portal.area == self.me.area then objects[#objects + 1] = self.portal.object end
    if self.town_portal and self.me.area == TOWN then objects[#objects + 1] = self.town_portal end
    self.objects = objects
  end
  function W:arrive(area, x, y)
    self.me.area, self.me.in_town, self.me.x, self.me.y = area, area == TOWN, x, y
    self.ui.waypoint = false
    self:place()
  end
  function W:after(frames, fn)
    local at = self.frame + frames
    self.effects[at] = self.effects[at] or {}
    table.insert(self.effects[at], fn)
  end
  function W:step()
    self.frame, self.t = self.frame + 1, self.t + 40
    for _, fn in ipairs(self.effects[self.frame] or {}) do fn(self) end
    self.effects[self.frame] = nil
  end
  function W:request(kind, target)
    self.requests[#self.requests + 1] = string.format('f%d %s %s %s', self.frame, kind, tostring(target),
      tostring(self.machine and self.machine.state))
  end
  if W.me.area ~= TOWN then W.me.x, W.me.y = 500.5, 500.5 end
  W:place()
  return W
end

local function distance(a, b) return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2) end

local function install_globals(W)
  charon = { now = function() return W.t end, frame = function() return W.frame end,
    wall = function() return W.t end, game_id = function() return W.game end }
  store = { get = function(k) return W.store[k] end, set = function(k, v) W.store[k] = v end }
  local function level_info(id)
    if id == TOWN then return { monster_level = 0, waypoint = true, name = 'town' } end
    if id == COLD_PLAINS then return { monster_level = 2, waypoint = true, name = 'area3' } end
    if id == DEN then return { monster_level = 1, name = 'den' } end
    if id == BLOOD_MOOR then return { monster_level = 1, name = 'area2' } end
    return { monster_level = 30, name = 'area' .. id }
  end
  game = {
    ready = function() return not W.left end,
    me = function() return W.me end,
    ui = function(name) return W.ui[name] or false end,
    quest = function(id) return W.quests[id] or { completed = false } end,
    quest_revision = function() return W.revision end,
    unit = function(kind, id)
      local list = kind == 'object' and W.objects or kind == 'monster' and W.hostiles or {}
      for _, u in ipairs(list) do if u.id == id then return u end end
    end,
    units = function(kind)
      if kind == 'object' then return W.objects end
      if kind == 'monster' then return W.hostiles end
      return {}
    end,
    items = function(filter) if filter then return {} end return W.items end,
    belt_slot = function() return nil end,
    waypoints = function() return W.waypoints end,
    players = function() return W.players end,
    state = function() return false end,
    monster_info = function() return nil end,
    level_info = level_info,
    level_name = function(id) return 'area' .. tostring(id) end,
    object_info = function(class) return { waypoint = class == WP_CLASS } end,
    skill_info = function(id) if id == 11 then return { name = 'Cold Arrow' } end return nil end,
    stat = function() return 0 end,
  }
  map = {
    line_of_sight = function() return true end,
    presets = function(level)
      if level == TOWN then return { { type = 'object', class_id = WP_CLASS, x = 105, y = 100 } } end
      if level == COLD_PLAINS then return { { type = 'object', class_id = WP_CLASS, x = 503, y = 500 } } end
      return {}
    end,
    exits = function() return {} end,
    invalidate = noop,
    current_room = function() return nil end,
    bounds = function() return nil end,
  }
  act = {
    ready = function() return not W.busy end,
    equip_action = function() return 0 end,
    interact = function(o)
      W:request('act.interact', o and o.id)
      if o and o.waypoint then W:after(1, function(w) w.ui.waypoint = true end) end
      if o and o.portal then
        local to = o.destination
        W:after(W.portal_delay, function(w)
          if to == TOWN then w:arrive(TOWN, 110.5, 100.5) else w:arrive(to, w.portal.object.x - 1, w.portal.object.y) end
        end)
      end
      return true
    end,
    waypoint = function(level)
      W:request('act.waypoint', level)
      W:after(1, function(w) w:arrive(level, level == TOWN and 104.5 or 502.5, level == TOWN and 100.5 or 500.5) end)
    end,
    key = function(vk)
      W:request('act.key', vk)
      W:after(W.key_delay, function(w) w.ui.waypoint = false; w.ui.escape_menu = false end)
    end,
    use_item = function(item)
      W:request('act.use_item', item and item.id)
      if item and item.code == 'tsc' then
        for i, it in ipairs(W.items) do if it.id == item.id then table.remove(W.items, i); break end end
        local area = W.me.area
        W:after(1, function(w)
          w.portal = { area = area, object = { id = 777, portal = true, owner_name = 'Diff', class_id = 59, mode = 0,
            x = math.floor(w.me.x) + 2, y = math.floor(w.me.y), destination = TOWN } }
          w.town_portal = { id = 778, portal = true, owner_name = 'Diff', class_id = 59, mode = 0, x = 112, y = 100,
            destination = area }
          w:place()
        end)
      end
    end,
    leave_game = function() W:request('act.leave_game', ''); W.left = true end,
    -- Gear: the item onto the cursor, into its slot (what was there onto the cursor), into the pack.
    pick_item = function(item)
      W:request('act.pick_item', item and item.id)
      W:after(1, function(w)
        for _, it in ipairs(w.items) do if it.id == item.id then it.location, it.page = 'cursor', nil end end
      end)
      return true
    end,
    equip = function(slot)
      W:request('act.equip', slot)
      W:after(1, function(w)
        local held, old
        for _, it in ipairs(w.items) do
          if it.location == 'cursor' then held = it elseif it.location == 'equipped' and it.body_location == slot then old = it end
        end
        if held then held.location, held.body_location = 'equipped', slot end
        if old then old.location, old.body_location = 'cursor', nil end
      end)
      return true
    end,
    place_item = function(item, where, x, y)
      W:request('act.place_item', string.format('%s %s %s,%s', tostring(item and item.id), where, x, y))
      W:after(1, function(w)
        for _, it in ipairs(w.items) do
          if it.id == item.id then it.location, it.page, it.grid_x, it.grid_y = 'container', 0, x, y end
        end
      end)
      return true
    end,
    request_quest_refresh = function()
      W:request('act.request_quest_refresh', '')
      W:after(W.refresh_delay, function(w) w.revision = w.revision + 1 end)
    end,
    quest_log = function(open) W:request('act.quest_log', open); return open end,
    move = function(x, y) W:request('act.move', string.format('%d,%d', x, y)); return true end,
    cast_at = function(hand, unit)
      W:request('act.cast_at', hand .. ' #' .. tostring(unit and unit.id))
      if unit then
        unit.life_percent = unit.life_percent - 40
        if unit.life_percent <= 0 then unit.alive, W.kills = false, W.kills + 1 end
      end
      return { started = true }
    end,
    players = function(count)
      W:request('act.players', count)
      if W.players_mode == 'refuse' then return false end
      if W.players_mode == 'unack' then return true end
      W.players = { supported = true, configured = count,
        revision = W.players.revision + (W.players_mode == 'stale' and 0 or 1) }
      return true
    end,
  }
  town = {
    mercenary = function() return W.merc end, dead_mercenary = function() return nil end,
    hire_offers = function() return W.offers end,
    hire = function(npc, index)
      W:request('town.hire', index)
      local offer
      for _, o in ipairs(W.offers) do if o.index == index then offer = o end end
      W:after(1, function(w)
        w.merc = { id = 500, dead = false, near = true, life_percent = 100, skills = offer.skills, hireling = 1 }
        w.me.gold = w.me.gold - offer.cost
      end)
    end,
    mercenary_wears = function() return false end, dialog = function() return nil end,
    close = function() W:request('town.close', '') end, dismiss = function() return false end,
    price = function() return 1 end,
    buy = function(npc, item) W:request('town.buy', item and item.id) end,
  }
end

------------------------------------------------------------------------------
-- Stand-ins for the libraries that do heavy work. Each run gets fresh ones.
------------------------------------------------------------------------------
local function install_stubs(W)
  local function hostiles(me, radius)
    local out = {}
    for _, u in ipairs(W.hostiles) do
      if u.alive and u.area == me.area and distance(me, u) <= radius then out[#out + 1] = u end
    end
    return out
  end
  local fighter = { kills = 0, target_life = 0, missile_lanes = {}, sight = {} }
  function fighter:hostiles(me, radius) return hostiles(me, radius) end
  function fighter:threat(me, radius, accept)
    for _, u in ipairs(hostiles(me, radius)) do
      if not accept or accept(u) then return u end
    end
  end
  function fighter:fight(me, radius, accept)
    local unit = self:threat(me, radius, accept)
    if not unit then return 'clear' end
    self.target_id = unit.id
    act.cast_at('right', unit)
    self.kills = W.kills
    self.fight_frame = charon.frame()
    return 'fighting'
  end
  fighter.upkeep = noop
  -- Every third frame with something within six subtiles she steps aside: the step
  -- competes with whatever else would send this tick (ownership decides who sends).
  function fighter:dodge(me)
    if W.frame % 3 ~= 0 or #hostiles(me, 6) == 0 then return false end
    act.move(math.floor(me.x) - 1, math.floor(me.y) - 1)
    return true
  end
  function fighter:buff() return false end
  function fighter:dry() return W.flags.dry or false end
  function fighter:stuck() return false end
  function fighter:out_of_mana() return W.flags.oom or false end
  function fighter:winning() return false end
  fighter.observe_missiles = noop
  function fighter:ground_clear() return true end
  function fighter:monsters() return W.hostiles end
  function fighter:is_pinned() return false end
  function fighter:holds_checked_leg() return false end
  function fighter:loot_safe() return true end
  function fighter:usable(unit) return unit and unit.alive end
  function fighter:known_skills() return {} end
  function fighter:off_build() return false end
  function fighter:pack_lethality() return 0, math.huge, math.huge end
  function fighter:projected_health_percent() return nil end
  function fighter:disengage() self.target_id = nil end
  package.loaded['lib.combat'] = { new = function(build)
    fighter.build = build
    fighter.neural = { version = 'diff', cast_power = function() return 10 end, blows = function() return 1, 6 end,
      power_at = function() return 10 end, cancel_detour = noop, cancel_escape = noop, resolve_forecast = noop }
    return fighter
  end }
  -- A trip walks one hop in three frames, asking for a step each frame.
  local routes = { [TOWN] = { [COLD_PLAINS] = 2, [37] = 5, [BLOOD_MOOR] = 1 }, [COLD_PLAINS] = { [TOWN] = 2, [37] = 4 },
    [BLOOD_MOOR] = { [DEN] = 1, [TOWN] = 1, [COLD_PLAINS] = 1 } }
  local function route(from, to)
    if from == to then return {} end
    local hops = (routes[from] or {})[to] or 3
    local out = {}
    for i = 1, hops - 1 do out[i] = { to = 50 + i, x = 530, y = 500 } end
    out[hops] = { to = to, x = 530, y = 500 }
    return out
  end
  local trip = { mover = {} }
  function trip:to(goal) self.target, self.status, self.walked = goal, 'moving', 0; W:request('trip.to', goal) end
  function trip:tick()
    if not self.target then return 'idle' end
    self.walked = (self.walked or 0) + 1
    act.move(math.floor(W.me.x) + 1, math.floor(W.me.y))
    if self.walked >= 3 then
      W:arrive(self.target, self.target == TOWN and 100.5 or 500.5, self.target == TOWN and 100.5 or 500.5)
      self.status = 'arrived'
      return 'arrived'
    end
    return 'moving'
  end
  for _, name in ipairs({ 'replan', 'release_plan', 'discard_leg_resume', 'observe_leg' }) do trip[name] = noop end
  function trip:dodge_heading() return nil end
  package.loaded['lib.travel'] = { new = function() return trip end, route = route, leg_time_snapshot = function() return nil end }
  -- A town visit buys two things a frame apart and is done.
  package.loaded['lib.services'] = {
    new = function(wanted)
      return {
        wanted = wanted,
        needs = function() return not W.restocked end,
        tick = function()
          W.bought = (W.bought or 0) + 1
          town.buy({ id = 148 }, { id = 600 + W.bought })
          if W.bought >= 2 then W.restocked = true; return 'done' end
          return 'busy'
        end,
        talk = function(_, me, name) return me.in_town and W.npcs[name] or nil end,
      }
    end,
    portal_scrolls = function() local n = 0; for _, it in ipairs(W.items) do if it.code == 'tsc' then n = n + 1 end end; return n end,
    scrolls = function() return 0 end,
    sale_value = function() return 0 end,
  }
  package.loaded['lib.supplies'] = {
    upkeep = noop, mana = function() return 6 end, healing = function() return W.flags.healing or 3 end,
    carried = function() return { mp = 6, hp = 3, rv = 0, tsc = 1 } end,
    gold = function(me) return me.gold + (me.stash_gold or 0) end, mana_points = function() return 0 end,
    cursor_owned = function() return false end, mana_dose = function() return 30 end,
  }
  package.loaded['lib.stamina'] = { upkeep = noop, walk = function() return false end }
  package.loaded['lib.loot'] = { new = function() return { mover = {}, nearby = function() return false end,
      approach = function() return false end, grab = function() return false end, tick = noop } end,
    sellable = function() return false end, used_cells = function() return 0 end, sell_value = function() return 0 end,
    SUPPLIES = { vps = 4, yps = 2 } }
  package.loaded['lib.containers'] = { new = function() return { mover = {}, tick = function() return 'done' end } end }
  package.loaded['lib.gear'] = { new = function() return { plan = function() return W.plan and W.plan(W) or nil end, candidate = function() return false end,
      sheet = function() return { base = {} } end, read = function() return { skill = {} } end,
      scales = function() return function() end end } end,
    room = function() return true end, free_cell = function() return 0, 0 end, wearable = function() return false end }
  -- The search of a level asks for a step each frame.
  package.loaded['lib.explore'] = { new = function(area)
    local explorer = { level = area, mover = { status = 'moving', heading = function() return nil end } }
    function explorer:observe() end
    function explorer:tick(me) act.move(math.floor(me.x) + 2, math.floor(me.y) + 1); return 'moving' end
    function explorer:cancel_choice() end
    function explorer:cleanup() return true end
    return explorer
  end }
  -- A mover walks five subtiles a frame toward where it was sent, asking for each step.
  package.loaded['lib.move'] = { new = function()
      local mover = { follow = function(_, x, y) act.move(x, y); return 'moving' end }
      function mover:to(x, y) self.goal, self.status = { x = x, y = y }, 'moving' end
      function mover:stop() self.goal, self.status = nil, nil end
      function mover:tick()
        local goal = self.goal
        if not goal then return self.status end
        local d = distance(W.me, goal)
        if d <= 1 then self.status = 'arrived'; return 'arrived' end
        local step = math.min(5, d)
        local x, y = W.me.x + (goal.x - W.me.x) * step / d, W.me.y + (goal.y - W.me.y) * step / d
        act.move(math.floor(x), math.floor(y))
        W.me.x, W.me.y = x, y
        return 'moving'
      end
      return mover
    end, beside = function(x, y) return { x = x - 1, y = y } end }
  local hops = { [TOWN] = { [TOWN] = 0, [2] = 1, [COLD_PLAINS] = 2 }, [COLD_PLAINS] = { [COLD_PLAINS] = 0, [2] = 1, [TOWN] = 2 } }
  package.loaded['lib.leveling'] = {
    hops_from = function(from) return hops[from] or {} end,
    new_evaluation = function() return { level_info = game.level_info } end,
    choose = function(_, _, options)
      for _, level in ipairs(options.candidates or {}) do if level == COLD_PLAINS then return level, 'area3 (diff)', '', 1 end end
    end,
    context = function() return {} end, observe = noop, end_game = noop, prior = function() return 1 end,
    route_witness = function() return nil end,
  }
  package.loaded['lib.progression'] = { short = function() return true end }
  package.loaded['lib.strategy'] = { new = function() return { version = 'diff', choose = function() return 'progress', {} end } end }
  package.loaded['lib.value'] = { shooter = function() return false end, monster = function() return nil end,
    priority = function() return 0 end, area = function() return nil end, players_life = function() return 1 end,
    resist = function() return 0 end, life = function() return 10 end }
  package.loaded['lib.combat_forecast'] = { report = noop, report_admission = noop }
  -- The real machine, watched for its transitions and its state at each request.
  local fsm = require 'lib.fsm'
  local stub = setmetatable({ new = function(initial, states, options)
    local machine = fsm.new(initial, states, options)
    W.machine = machine
    return machine
  end }, { __index = fsm })
  package.loaded['lib.fsm'] = stub
end

------------------------------------------------------------------------------
-- A run: a driver through a scenario. Returns the world it left.
------------------------------------------------------------------------------
local function run(driver, scenario)
  for name in pairs(package.loaded) do
    if name:match('^lib%.') or name:match('^pilot%.') then package.loaded[name] = nil end
  end
  local W = new_world(scenario)
  install_globals(W)
  install_stubs(W)
  if scenario.setup then scenario.setup(W) end
  print = function(...)
    local parts = {}
    for i = 1, select('#', ...) do parts[i] = tostring((select(i, ...))) end
    local line = table.concat(parts, '\t')
    W.log[#W.log + 1] = line
    -- The machine names itself (act1, pilot); its transitions are compared without the name.
    local from, to = line:match('^%a+1?: (%S+) %-> (.+)$')
    if from then W.transitions[#W.transitions + 1] = string.format('f%d %s -> %s', W.frame, from, to) end
  end
  local ok, err = pcall(dofile, driver)
  if not ok then print = real_print; error(driver .. ': ' .. tostring(err), 0) end
  if scenario.loaded then scenario.loaded(W) end
  for _ = 1, scenario.frames do
    W:step()
    if scenario.script then scenario.script(W) end
    ok, err = pcall(tick, W.frame, 40)
    if not ok and scenario.errors then -- the host would log it and stop the script: so does the run
      W.error = string.format('f%d %s', W.frame, tostring(err))
      break
    end
    if not ok then print = real_print; error(string.format('%s frame %d: %s', driver, W.frame, tostring(err)), 0) end
    if W.left or (scenario.until_ and scenario.until_(W)) then
      if W.left then pcall(on_game_end) end
      break
    end
  end
  print = real_print
  W.action = package.loaded['lib.action'] -- the run's own receipt library, for its tally
  return W
end

-- The two streams must be the same; if not, say where they part.
local function compare(name, a, b, what)
  local n = math.max(#a, #b)
  for i = 1, n do
    if a[i] ~= b[i] then
      error(string.format('%s: the %s part at entry %d: act1 %s, pilot %s', name, what, i, tostring(a[i]), tostring(b[i])), 0)
    end
  end
end

local function differential(name, scenario, expect)
  local old = run('scripts/game/act1.lua', scenario)
  local new = run('scripts/game/pilot.lua', scenario)
  compare(name, old.requests, new.requests, 'requests')
  compare(name, old.transitions, new.transitions, 'transitions')
  assert(#new.requests > 0, name .. ': the scenario asked nothing of the game')
  for _, pattern in ipairs(expect or {}) do
    local seen = false
    for _, line in ipairs(new.requests) do if line:find(pattern, 1, true) then seen = true end end
    for _, line in ipairs(new.transitions) do if line:find(pattern, 1, true) then seen = true end end
    assert(seen, name .. ': expected ' .. pattern .. ' in the stream')
  end
  return old, new
end

return { TOWN = TOWN, BLOOD_MOOR = BLOOD_MOOR, COLD_PLAINS = COLD_PLAINS, DEN = DEN, run = run, compare = compare, differential = differential,
  real_print = real_print }
