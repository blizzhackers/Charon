-- Loot memory (scripts/pilot/lootmem.lua; build variant `lootmem`).
--
-- 1. The module on its own, over a fake world with every input explicit: an item lib/loot wanted
--    and she did not get is fetched once, after the fight, within its bound, and taken by the
--    incumbent's pickup; it is retired when lib/loot declines or abandons it, when it is received,
--    when it is gone from a room the client holds live, when the match is ambiguous or its id is
--    another item's, when she leaves its area, after two failed attempts, on a new game and once
--    the Den is credited; a room loaded again rebinds it to the new id; a full or fragmented pack,
--    a competing movement owner, lib/loot's own suppression and the bound each stop a fetch; the
--    detour is priced against her own route; the trip and area budgets hold.
-- 2. The pilot with and without the field through the same scripted opening (tests/pilot_world.lua):
--    the request streams are the same up to the frame the fetch begins; the baseline leaves the
--    item on the ground, the arm walks back once and the incumbent's pickup takes it. With the item
--    beyond the bound the streams never part.
-- 3. Two planted faults, each caught: the ten-second cap left out, the area-left rule left out.
--
-- Run in a Lua state of its own (tests/script_host.cpp); paths are relative to the repository root.
local PW = dofile('tests/pilot_world.lua')
package.path = 'scripts/?.lua;' .. package.path
local real_print = PW.real_print
local BLOOD_MOOR = PW.BLOOD_MOOR

local SOURCE = 'scripts/pilot/lootmem.lua'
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
local function distance(a, b) return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2) end
local function find(lines, pattern)
  local n, first = 0, nil
  for i, line in ipairs(lines) do
    if line:find(pattern, 1, true) then n = n + 1; first = first or i end
  end
  return n, first
end

------------------------------------------------------------------------------
-- 1. The module on its own.
------------------------------------------------------------------------------
-- A fake world: her, the client's ground items, a clock, a mover that walks five subtiles a tick,
-- and lib/loot's judgements made by hand through the hook.
local function fake(lootmem, o)
  o = o or {}
  local F = { t = 100000, game = 1, me = { x = 100, y = 100, area = BLOOD_MOOR, in_town = false }, ground = {},
    busy = false, fighting = false, can_walk = true, unsafe = false, wanted = true, fits = true, ignored = {},
    credited = false, live = true, state = 'opening_clear', zones = {}, log = {}, sent = {}, goal = o.goal,
    previous = 0 }
  local mover = { status = 'idle' }
  function mover:to(x, y) self.goal_x, self.goal_y, self.status = x, y, 'moving'; F.sent[#F.sent + 1] = 'to' end
  function mover:stop() self.status = 'idle' end
  function mover:tick()
    if self.status ~= 'moving' then return self.status end
    local g = { x = self.goal_x, y = self.goal_y }
    local d = distance(F.me, g)
    if d <= 1 then self.status = 'arrived'; return 'arrived' end
    local step = math.min(5, d)
    F.me.x, F.me.y = F.me.x + (g.x - F.me.x) * step / d, F.me.y + (g.y - F.me.y) * step / d
    F.sent[#F.sent + 1] = 'step'
    return 'moving'
  end
  F.mover = mover
  local trace = function() F.previous = F.previous + 1 end -- the harness's ledger, already set
  F.m = lootmem.new({
    now = function() return F.t end, game_id = function() return F.game end, me = function() return F.me end,
    trace = function() return trace end, set_trace = function(f) trace = f end,
    value = function(item) return item.value, item.kind or 'sale' end,
    price = function() return not F.credited and 0.6741 or nil end,
    pace = function() return 14.1 end,
    path = function(me, x, y) return distance(me, { x = x, y = y }) * (o.detour or 1) end,
    goal = function() return F.goal end,
    safe = function() return not F.unsafe end,
    can_walk = function() return F.can_walk end,
    wanted = function() return F.wanted end,
    fits = function() return F.fits end,
    ignored = function(id) return F.ignored[id] or false end,
    fighting = function() return F.fighting end,
    state = function() return F.state end,
    zones = function() return F.zones end,
    unit = function(id) for _, u in ipairs(F.ground) do if u.id == id then return u end end end,
    ground = function() return F.ground end,
    live = function() return F.live end,
    mover = mover, log = function(line) F.log[#F.log + 1] = line end })
  F.trace = function(...) return trace(...) end
  F.reflexes = F.m.wrap(function() return F.busy end)
  -- One tick: the incumbent's pickup takes an item within three subtiles (its grab), then reflexes.
  function F:tick(n)
    for _ = 1, n or 1 do
      self.t = self.t + 40
      for i, u in ipairs(self.ground) do
        if u.location == 'ground' and distance(self.me, u) <= 3 and not self.no_pickup then
          table.remove(self.ground, i)
          self.picked = (self.picked or 0) + 1
          self.trace('picked', u, true, 'carried')
          break
        end
      end
      self.result = self.reflexes(self.me)
    end
  end
  function F:drop(item)
    local u = { location = 'ground', quality = 4, class_id = 30, code = 'sst', value = 60 }
    for k, v in pairs(item) do u[k] = v end
    self.ground[#self.ground + 1] = u
    return u
  end
  function F:judge(u, wanted, why) self.trace('judged', u, wanted, why or 'to sell', nil, nil) end
  function F:logged(pattern) return (find(self.log, pattern)) end
  return F
end

local function unit_checks(lootmem)
  do -- the case the arm is for: wanted, unsafe, carried away, fetched once after the fight
    local F = fake(lootmem)
    local u = F:drop({ id = 41, x = 104, y = 100 })
    F.unsafe = true
    F:judge(u, true)
    assert(F.m.remembered() == 1 and F.previous == 1, 'remembered, and the ledger\'s hook still told')
    F.busy, F.fighting = true, true
    F:tick(5)
    assert(F:logged('lootmem: fetch') == 0, 'no fetch while the fight holds the tick')
    F.busy, F.fighting = false, false
    F.me.x = 140 -- the search carried her 36 subtiles off
    F:tick(1)
    assert(F:logged('lootmem: fetch') == 0, 'no fetch while the incumbent says it is unsafe')
    F.unsafe = false
    F:tick(40)
    assert(F:logged('lootmem: fetch') == 1, 'fetched once after the fight: ' .. table.concat(F.log, ' | '))
    assert(F.picked == 1 and F.m.remembered() == 0, 'the incumbent\'s pickup took it and it is retired')
    local planned = tonumber(F.log[select(2, find(F.log, 'lootmem: fetch'))]:match('planned=([%d.]+)'))
    assert(planned and planned <= 10 and math.abs(planned - (2 * 36 / 14.1 + 0.5)) < 0.05, 'there and back with no route goal: ' .. tostring(planned))
    F:tick(60)
    assert(F:logged('lootmem: fetch') == 1, 'and only once')
    local spent = tonumber(F.log[select(2, find(F.log, 'lootmem: trip ends'))]:match('after ([%d.]+) s'))
    assert(spent and spent <= 10, 'the trip within its budget')
  end
  do -- the bound says no: beyond ten seconds there and back, and an item worth too little
    local F = fake(lootmem)
    local far = F:drop({ id = 42, x = 171, y = 100 }) -- 71 subtiles: 2 x 71 / 14.1 = 10.07 s
    F:judge(far, true)
    F:tick(60)
    assert(F:logged('lootmem: fetch') == 0 and F.sent[1] == nil, 'beyond the ten-second cap: nothing sent')
    local F2 = fake(lootmem)
    local cheap = F2:drop({ id = 43, x = 130, y = 100, value = 4 }) -- 2.7 s of gold, 4.3 s of walk
    F2:judge(cheap, true)
    F2:tick(60)
    assert(F2:logged('lootmem: fetch') == 0, 'worth too little for the walk: not fetched')
    assert(F2:logged('lootmem: retire') == 1 and F2:logged('not worth it twice') == 1, 'weighed twice, then retired')
  end
  do -- priced against her own route: on the way it costs little, against it the whole walk
    local F = fake(lootmem, { goal = { x = 200, y = 100 } })
    local ahead = F:drop({ id = 44, x = 150, y = 100, value = 8 }) -- 5.4 s of gold, 50 subtiles off
    F:judge(ahead, true)
    F:tick(1)
    assert(F:logged('lootmem: fetch') == 1, 'on her way: the extra is only the pickup')
    local F2 = fake(lootmem, { goal = { x = 50, y = 100 } })
    local behind = F2:drop({ id = 45, x = 150, y = 100, value = 8 })
    F2:judge(behind, true)
    F2:tick(1)
    assert(F2:logged('lootmem: fetch') == 0, 'against her way: 7.6 s for 5.4 s of gold, not fetched')
  end
  do -- retired: declined, abandoned, received, gone from a live room, area left, new game, credited
    local F = fake(lootmem)
    local a, b, c = F:drop({ id = 51, x = 130, y = 100 }), F:drop({ id = 52, x = 131, y = 100 }), F:drop({ id = 53, x = 132, y = 100 })
    F:judge(a, true); F:judge(b, true); F:judge(c, true)
    F:judge(a, false, 'no room')
    F.trace('abandoned', b, false, 'approach timed out')
    F.trace('picked', c, true, 'carried')
    assert(F.m.remembered() == 0, 'declined, abandoned and received are retired')
    assert(F:logged('declined by lib/loot: no room') == 1 and F:logged('abandoned by lib/loot') == 1 and F:logged('received: carried') == 1)
    F.ground = {}
    local d = F:drop({ id = 54, x = 130, y = 100 })
    F:judge(d, true)
    table.remove(F.ground)
    F:tick(1)
    assert(F.m.remembered() == 0 and F:logged('(gone)') == 1, 'gone from a room the client holds live')
    local e = F:drop({ id = 55, x = 130, y = 100 })
    F:judge(e, true)
    F.me.area = 3
    F:tick(1)
    assert(F.m.remembered() == 0 and F:logged('area left') == 1, 'her area left')
    F.me.area = BLOOD_MOOR
    local g = F:drop({ id = 56, x = 130, y = 100 })
    F:judge(g, true)
    F.game = 2
    F:tick(1)
    assert(F.m.remembered() == 0 and F:logged('new game') == 1, 'a new game')
    local h = F:drop({ id = 57, x = 130, y = 100 })
    F:judge(h, true)
    F.credited = true
    F:tick(1)
    assert(F.m.remembered() == 0 and F:logged('the Den is credited') == 1, 'the Den credited')
    F:judge(F:drop({ id = 58, x = 130, y = 100 }), true)
    assert(F.m.remembered() == 0, 'nothing remembered once the Den is credited')
  end
  do -- a room unloaded and loaded again: kept while unobserved, rebound to its new id after
    local F = fake(lootmem)
    local u = F:drop({ id = 61, x = 130, y = 100 })
    F:judge(u, true)
    table.remove(F.ground)
    F.live = false
    F.unsafe = true -- not yet: the decision runs, the item is unobserved and kept
    F:tick(1)
    assert(F.m.remembered() == 1 and F:logged('lootmem: retire') == 0, 'unobserved: kept')
    F.live, F.unsafe = true, false
    F:drop({ id = 99, x = 130.5, y = 100 }) -- the same item under a new id
    F:tick(26)
    assert(F:logged('rebind') == 1 and F:logged('lootmem: fetch') == 1, 'rebound and fetched: ' .. table.concat(F.log, ' | '))
    F:tick(20)
    assert(F.picked == 1 and F.m.remembered() == 0, 'received under its new id')
  end
  do -- an id that is another item's now, and two identical drops where one was
    local F = fake(lootmem)
    local u = F:drop({ id = 62, x = 130, y = 100 })
    F:judge(u, true)
    u.class_id, u.quality = 77, 2 -- the id reused by another item
    F:tick(1)
    assert(F.m.remembered() == 0 and F:logged('another item has its id') == 1, 'a reused id retires it')
    local v = F:drop({ id = 63, x = 130, y = 100 })
    F:judge(v, true)
    table.remove(F.ground)
    F:drop({ id = 64, x = 130, y = 100.5 }); F:drop({ id = 65, x = 130.5, y = 100 })
    F:tick(26)
    assert(F.m.remembered() == 0 and F:logged('ambiguous') == 1 and F:logged('lootmem: fetch') == 0, 'ambiguous: retired, nothing sent')
  end
  do -- a full pack, a fragmented one, lib/loot's suppression, a competing movement owner
    local F = fake(lootmem)
    F.wanted = false
    F:judge(F:drop({ id = 71, x = 130, y = 100 }), true)
    F:tick(1)
    assert(F:logged('no longer wanted by lib/loot') == 1 and #F.sent == 0, 'a full pack: lib/loot no longer wants it')
    F.wanted, F.fits = true, false
    F:judge(F:drop({ id = 72, x = 130, y = 100 }), true)
    F:tick(26)
    assert(F:logged('no place in the pack') == 1 and #F.sent == 0, 'a fragmented pack: no place for it')
    F.fits = true
    local s = F:drop({ id = 73, x = 130, y = 100 })
    F:judge(s, true)
    F.ignored[73] = true
    F:tick(26)
    assert(#F.sent == 0 and F.m.remembered() == 1, 'lib/loot\'s own suppression: not fetched')
    F.ignored[73] = nil
    F.can_walk = false
    F:tick(26)
    assert(#F.sent == 0, 'another movement owner holds her: not fetched')
    F.can_walk = true
    F:tick(26)
    assert(F:logged('lootmem: fetch') == 1, 'free again: fetched')
    F.can_walk = false
    local before = #F.sent
    F:tick(5)
    assert(#F.sent == before, 'mid-trip, another owner: the trip pauses and sends nothing')
  end
  do -- a pickup that fails: arrived without a receipt twice, then retired
    local F = fake(lootmem)
    F.no_pickup = true
    F:judge(F:drop({ id = 81, x = 130, y = 100 }), true)
    F:tick(200)
    assert(F:logged('lootmem: fetch') == 2 and F:logged('outcome=arrived, not received') == 2, 'two attempts: ' .. table.concat(F.log, ' | '))
    assert(F:logged('attempts used') == 1 and F.m.remembered() == 0, 'then retired')
  end
  do -- the area's budget: three trips at most (each trip ends without a receipt, so none retargets)
    local F = fake(lootmem)
    F.no_pickup = true
    for i = 1, 5 do
      F:judge(F:drop({ id = 90 + i, x = 100 + 20 * (i % 2 == 0 and 1 or -1), y = 100 + 4 * i }), true)
    end
    F:tick(400)
    assert(F:logged('lootmem: trip ends') == 3, 'three trips an area visit: ' .. F:logged('lootmem: trip ends'))
  end
end

------------------------------------------------------------------------------
-- 2. The two arms through the opening.
------------------------------------------------------------------------------
-- The world's stand-ins, made for loot: ground items the client holds; lib/loot judging what lies
-- within its radius as wanted (through its trace hook, as the real one does), walking to it while
-- its safety test passes and taking it within three subtiles; combat's safety test false while the
-- scenario says so; a search that walks her on two subtiles a tick; routes as straight lines.
local function looting(W)
  W.ground = {}
  local units, unit = game.units, game.unit
  game.units = function(kind) if kind == 'item' then return W.ground end return units(kind) end
  game.unit = function(kind, id)
    if kind == 'item' then for _, u in ipairs(W.ground) do if u.id == id then return u end end return nil end
    return unit(kind, id)
  end
  town.sell_value = function(item) return item.quote end
  map.path = function(x, y) return { distance = distance(W.me, { x = x, y = y }) } end
  map.room_state = function() return { live = true } end
  local lib = { SUPPLIES = { vps = 4, yps = 2 }, sellable = function() return false end, sell_value = function() return 0 end,
    used_cells = function() return 0 end }
  local function take(me, u, owner)
    for i, g in ipairs(W.ground) do if g == u then table.remove(W.ground, i) end end
    u.location, u.page = 'container', 0
    W.items[#W.items + 1] = u
    W:request('act.pickup', u.id)
    if lib.trace then lib.trace('picked', u, true, 'carried', nil, owner) end
  end
  lib.new = function(radius)
    local o = { radius = radius or 12, ignored = {}, mover = {} }
    function o:wanted() return true, 'to sell' end
    function o:nearby() return false end
    function o:tick() return 'done' end
    function o:grab(me)
      for _, u in ipairs(W.ground) do if distance(me, u) <= 3 then take(me, u, self); return true end end
      return false
    end
    function o:approach(me, safe)
      for _, u in ipairs(W.ground) do
        local d = distance(me, u)
        if d <= self.radius then
          if lib.trace then lib.trace('judged', u, true, 'to sell', nil, self) end
          if not safe or safe(u) then
            if d <= 3 then take(me, u, self); return true end
            local step = math.min(2.5, d)
            W.me.x, W.me.y = W.me.x + (u.x - W.me.x) * step / d, W.me.y + (u.y - W.me.y) * step / d
            act.move(math.floor(W.me.x), math.floor(W.me.y))
            return true
          end
        end
      end
      return false
    end
    return o
  end
  package.loaded['lib.loot'] = lib
  local combat = package.loaded['lib.combat']
  local fighter = combat.new({})
  fighter.loot_safe = function() return not W.flags.unsafe end
  package.loaded['lib.explore'] = { new = function(area)
    local explorer = { level = area, mover = { status = 'moving', heading = function() return nil end } }
    function explorer:observe() end
    function explorer:tick(me)
      W.me.x = W.me.x + 2
      act.move(math.floor(W.me.x), math.floor(W.me.y))
      return 'moving'
    end
    function explorer:cancel_choice() end
    function explorer:cleanup() return true end
    return explorer
  end }
end

-- Into the Blood Moor's search at frame 11; at frame 14 a staff lies four subtiles behind her
-- and the incumbent's safety test says no until frame `until_`; the search walks her on.
local function opening(build, until_, quote)
  return { area = BLOOD_MOOR, level = 1, den = 'open', frames = 160, gold = 0, waypoints = { [PW.TOWN] = true },
    store = { ['act1.build'] = build }, setup = looting,
    script = function(W)
      if W.frame == 14 then
        W.flags.unsafe = true
        W.ground[#W.ground + 1] = { id = 4001, type = 'item', code = 'sst', name = 'Short Staff', class_id = 30, quality = 4,
          location = 'ground', x = math.floor(W.me.x) - 4, y = math.floor(W.me.y), quote = quote or 60, width = 1, height = 3 }
      end
      if W.frame == until_ then W.flags.unsafe = false end
    end }
end
local function frame_of(line) return tonumber(line:match('^f(%d+)')) end
local function holds(W, id)
  for _, item in ipairs(W.items) do if item.id == id then return true end end
  return false
end

local function world_checks()
  -- The baseline arm with the field unset is the incumbent's, in this scenario as in every other
  -- differential suite.
  PW.differential('lootmem: baseline opening', opening('level12', 24), { 'act.use_item 300', 'decide -> opening_clear' })

  -- Safe again at frame 24: she is 20 subtiles past it, beyond lib/loot's radius of 12.
  local base = PW.run('scripts/game/pilot.lua', opening('level12', 24))
  local arm = PW.run('scripts/game/pilot.lua', opening('level12+lootmem', 24))
  assert(find(arm.log, 'pilot: loot memory') == 1 and find(base.log, 'pilot: loot memory') == 0, 'the swap is made in the arm only')
  assert(not holds(base, 4001), 'baseline: the staff is left on the ground')
  assert(holds(arm, 4001), 'arm: the staff is in her pack: ' .. table.concat(arm.log, ' | '))
  local fetches, at = find(arm.log, 'lootmem: fetch')
  assert(fetches == 1, 'arm: fetched once')
  -- The fetch's frame: the first request the arm sends that the baseline does not.
  local cut
  for i = 1, math.max(#base.requests, #arm.requests) do
    if base.requests[i] ~= arm.requests[i] then cut = frame_of(arm.requests[i]); break end
  end
  assert(cut and cut >= 24, 'the streams part only once it is safe again: ' .. tostring(cut))
  local function before(lines)
    local out = {}
    for _, line in ipairs(lines) do if frame_of(line) < cut then out[#out + 1] = line end end
    return out
  end
  PW.compare('lootmem', before(base.requests), before(arm.requests), 'requests before the fetch')
  PW.compare('lootmem', before(base.transitions), before(arm.transitions), 'transitions before the fetch')
  local planned = tonumber(arm.log[at]:match('planned=([%d.]+)'))
  assert(planned and planned <= 10, 'arm: within the bound: ' .. arm.log[at])
  assert(find(arm.requests, 'act.pickup 4001') == 1, 'arm: the incumbent\'s pickup took it, once')

  -- Safe again only at frame 60: 72 subtiles past it, 10.2 s there and back. Nothing is fetched and
  -- the arms never part.
  base = PW.run('scripts/game/pilot.lua', opening('level12', 60))
  arm = PW.run('scripts/game/pilot.lua', opening('level12+lootmem', 60))
  assert(find(arm.log, 'lootmem: fetch') == 0 and not holds(arm, 4001), 'beyond the bound: not fetched')
  PW.compare('lootmem, beyond the bound', base.requests, arm.requests, 'requests')
  PW.compare('lootmem, beyond the bound', base.transitions, arm.transitions, 'transitions')
end

------------------------------------------------------------------------------
-- 3. Planted faults.
------------------------------------------------------------------------------
local FAULTS = {
  { name = 'the ten-second cap left out',
    swap = { 'local limit = math.min(budget, entry.value * price)', 'local limit = entry.value * price' } },
  { name = 'the area-left rule left out',
    swap = { 'if entry.area ~= me.area or entry.game ~= game then', 'if entry.game ~= game then' } },
}

unit_checks(module_from(nil))
world_checks()
for _, fault in ipairs(FAULTS) do
  local mutant = module_from(fault.swap)
  local unit_ok, unit_err = pcall(unit_checks, mutant)
  package.preload['pilot.lootmem'] = function() return mutant end
  local world_ok, world_err = pcall(world_checks)
  package.preload['pilot.lootmem'] = nil
  print = real_print
  assert(not unit_ok or not world_ok, 'planted fault not caught: ' .. fault.name)
  real_print(string.format('lootmem: planted fault caught (%s): %s | %s', fault.name,
    unit_ok and 'module checks pass' or tostring(unit_err):gsub('\n.*', ''),
    world_ok and 'opening passes' or tostring(world_err):gsub('\n.*', '')))
end
package.loaded['pilot.lootmem'] = nil
world_checks()

print('pilot lootmem checks passed')
