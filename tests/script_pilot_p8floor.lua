-- Eight players behind a funds floor (scripts/pilot/p8floor.lua; pilot arm `p8floor`).
--
-- 1. The module on its own, over a stand-in of the incumbent's players rule of the same shape
--    (pilot/adapter.lua keep_players: a boss, the Den, poor, then builds.players_at, changed only
--    when quiet and ready): the floor on each side of each term (999 and 1,000 gold, stash gold
--    counted, each basket item one short, a rejuvenation for a healing dose, a tome or a belt is
--    no loose scroll, an open trade or unsettled gold); the latch held through a sortie while gold
--    falls, and read again at the next departure; a deferred eight checked again when it is sent;
--    an eight carried over corrected at the incumbent's first opportunity; a boss, the Den and
--    poor taking precedence, mid-sortie as well; the lines.
-- 2. The pilot in the fake client (tests/pilot_world.lua) with the real adapter's rule: with the
--    arm and the floor met the first field count is eight where the baseline's is five; with the
--    floor short the streams are the baseline's; with the arm unset nothing of it is loaded.
-- 3. Three planted faults, each caught: the floor read once a game, stash gold left out, a tome's
--    scrolls counted as the loose scroll.
--
-- Run in a Lua state of its own (tests/script_host.cpp); paths are relative to the repository root.
local PW = dofile('tests/pilot_world.lua')
package.path = 'scripts/?.lua;' .. package.path
local real_print = print

local SOURCE = 'scripts/pilot/p8floor.lua'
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
-- 1. The module on its own.
------------------------------------------------------------------------------
local function make(p8floor)
  local S = { game = 3, frame = 100, configured = 5, quiet = true, boss = false, den = true, poor = false,
    log = {}, sent = {}, items = {}, carried = { hp = 4, mp = 10, rv = 0 }, cursor = false }
  S.me = { level = 8, area = 6, in_town = true, gold = 600, stash_gold = 400 }
  S.items[1] = { code = 'tsc', location = 'container', page = 0 }
  local build = { poor_players = 1, den_players = 8, players = 5 }
  local env = {}
  -- The incumbent's rule, its shape as in adapter.lua: priorities, then builds.players_at, and the
  -- request only when the count differs, nothing is near and the request is ready.
  local function incumbent(m, me)
    if me.in_town then return end
    local wanted = S.boss and 1 or not S.den and build.den_players or S.poor and build.poor_players
      or env.builds.players_at(build, me.level) or 5
    if S.configured ~= wanted and S.quiet then env.players(m, wanted, true) end
  end
  local function request(m, count, kept)
    S.sent[#S.sent + 1] = count
    S.configured = count
    return true
  end
  local arm = p8floor.new({ count = 8, gold = 1000, build = build, keep_players = incumbent, players = request,
    players_at = function(b) return b.players end, px_wanted = function() return 3 end,
    me = function() return S.me end, game_id = function() return S.game end, frame = function() return S.frame end,
    configured = function() return S.configured end,
    carried = function() return { hp = S.carried.hp, mp = S.carried.mp, rv = S.carried.rv } end,
    items = function() return S.items end, visit = function() return S.visit end,
    cursor = function() return S.cursor end,
    boss = function() return S.boss end, den_done = function() return S.den end, poor = function() return S.poor end,
    log = function(line) S.log[#S.log + 1] = line end })
  env.builds, env.players = { players_at = arm.players_at }, arm.players
  S.arm = arm
  local m = { data = {} }
  -- One tick of the rule: in town, or in the field.
  function S.tick(field)
    S.frame = S.frame + 1
    S.me.in_town = not field
    arm.keep_players(m, S.me)
  end
  -- A departure: a town tick, then the first field tick.
  function S.depart()
    S.tick(false)
    S.tick(true)
    return S.configured
  end
  return S
end

local function unit_checks(p8floor)
  -- The floor met: eight for the sortie, sent and confirmed, and each line.
  local S = make(p8floor)
  assert(S.depart() == 8 and S.sent[1] == 8, 'met: the sortie is at eight')
  assert(find(S.log, 'p8floor: sortie at 8 players (gold 600+400, basket 4/10/1, floor met) game=3 frame=101 field=102 carried=5') == 1,
    'the sortie line: ' .. tostring(S.log[#S.log]))
  assert(find(S.log, 'p8floor: dispatch 8 (floor met, gold 600+400, basket 4/10/1) game=3 frame=102') == 1)
  assert(find(S.log, 'p8floor: configured 8 game=3 frame=102') == 1)

  -- Each side of each term, at the departure.
  local function departs(setup)
    local T = make(p8floor)
    setup(T)
    return T.depart(), T
  end
  assert(departs(function(T) T.me.gold, T.me.stash_gold = 599, 400 end) == 5, '999 gold: short')
  assert(departs(function(T) T.me.gold, T.me.stash_gold = 0, 1000 end) == 8, '1,000 gold, all of it stashed: met')
  local n, T = departs(function(T) T.carried.hp = 3 end)
  assert(n == 5 and find(T.log, 'floor short: healing 3') == 1, 'three healing doses: short')
  assert(departs(function(T) T.carried.hp, T.carried.rv = 3, 1 end) == 8, 'a rejuvenation for the fourth healing dose')
  n, T = departs(function(T) T.carried.hp, T.carried.mp, T.carried.rv = 3, 9, 1 end)
  assert(n == 5 and find(T.log, 'floor short: mana 9') == 1, 'the rejuvenation counts once: toward healing, not mana too')
  n, T = departs(function(T) T.carried.mp = 9 end)
  assert(n == 5 and find(T.log, 'floor short: mana 9') == 1, 'nine mana potions: short')
  n, T = departs(function(T) T.items = {} end)
  assert(n == 5 and find(T.log, 'floor short: no scroll') == 1, 'no scroll: short')
  assert(departs(function(T) T.items = { { code = 'tbk', quantity = 5, location = 'container', page = 0 } } end) == 5,
    'a tome is no loose scroll')
  assert(departs(function(T) T.items = { { code = 'tsc', location = 'belt', page = 0 } } end) == 5, 'nor a scroll elsewhere')
  n, T = departs(function(T) T.visit = { buy_pending = {} } end)
  assert(n == 5 and find(T.log, 'floor short: a trade open') == 1, 'a trade still open at the last town frame: short')
  n, T = departs(function(T) T.visit = { funds = function() return 1100 end } end)
  assert(n == 5 and find(T.log, 'floor short: gold unsettled') == 1, 'the vendor\'s answer not yet in her stats: short')
  n, T = departs(function(T) T.cursor = true end)
  assert(n == 5 and find(T.log, 'floor short: an item on the cursor') == 1, 'an item on the cursor: short')

  -- Held through the sortie while gold and stock fall; read again at the next departure.
  S = make(p8floor)
  S.depart()
  S.me.gold, S.me.stash_gold, S.carried.mp = 0, 0, 0
  S.tick(true); S.tick(true)
  assert(S.configured == 8 and #S.sent == 1, 'the sortie holds its eight as gold falls (attrition is the guard\'s)')
  assert(S.depart() == 5 and S.sent[2] == 5, 'the next departure reads the floor again: five')
  assert(find(S.log, 'p8floor: sortie at 5 players (gold 0+0, basket 4/0/1, floor short: gold 0)') == 1)
  -- A new game: no town frame observed in it yet is no evidence.
  S = make(p8floor)
  S.tick(false)
  S.game = 4
  S.tick(true)
  assert(S.configured == 5 and find(S.log, 'floor short: no town frame observed this game') == 1, 'a town frame of another game')

  -- Deferred: not quiet on the first field tick; by the send the floor no longer holds.
  S = make(p8floor)
  S.quiet = false
  assert(S.depart() == 5 and #S.sent == 0, 'not quiet: nothing sent yet')
  S.carried.hp = 1 -- (two potions drunk meanwhile)
  S.quiet = true
  S.tick(true)
  assert(S.configured == 5 and #S.sent == 0, 'checked again at the send: short, so no eight, and five stands')
  assert(find(S.log, 'p8floor: dispatch 5 (floor short: healing 1') == 1, 'and said')
  S.tick(true)
  assert(#S.sent == 0, 'the sortie is the incumbent\'s from then on')
  -- Deferred and still met: sent at the later tick.
  S = make(p8floor)
  S.quiet = false
  S.depart()
  S.quiet = true
  S.tick(true)
  assert(S.configured == 8 and find(S.log, 'p8floor: dispatch 8 (floor met') == 1, 'deferred and met: sent when quiet')

  -- An eight carried over into a sortie that should be at five: the incumbent's first chance changes it.
  S = make(p8floor)
  S.depart()
  S.me.gold = 0
  S.quiet = false
  S.depart()
  assert(S.configured == 8 and find(S.log, 'p8floor: sortie at 5 players') == 1 and find(S.log, 'carried=8') == 1,
    'the carried eight is said; not quiet, it stands for now')
  S.quiet = true
  S.tick(true)
  assert(S.configured == 5 and S.sent[#S.sent] == 5 and find(S.log, 'p8floor: configured 5') == 1,
    'and is corrected at the incumbent\'s first opportunity')

  -- The incumbent's priorities first, at the departure and mid-sortie.
  for _, case in ipairs({ { 'boss', function(T) T.boss = true end, 1 }, { 'den', function(T) T.den = false end, 8 },
      { 'poor', function(T) T.poor = true end, 1 } }) do
    n, T = departs(case[2])
    assert(n == case[3] and find(T.log, 'p8floor: yielded to ' .. case[1]) == 1
      and find(T.log, 'p8floor: sortie at ' .. case[3] .. ' players') == 1, case[1] .. ' first, at the departure')
    T = make(p8floor)
    T.depart()
    case[2](T)
    T.tick(true)
    assert(T.configured == case[3] and find(T.log, 'p8floor: yielded to ' .. case[1]) == 1, case[1] .. ' first, mid-sortie')
  end
  -- Poor ends mid-sortie: the latched eight returns.
  S = make(p8floor)
  S.depart()
  S.poor = true; S.tick(true)
  S.poor = false; S.tick(true)
  assert(S.configured == 8, 'the latch stands under a priority and applies again when it lifts')
end

------------------------------------------------------------------------------
-- 2. The pilot in the fake client.
------------------------------------------------------------------------------
local function world_checks()
  local function scenario(build, gold, basket)
    return { area = PW.TOWN, level = 7, frames = 70, gold = gold, store = { ['act1.build'] = build },
      setup = function()
        if basket then
          package.loaded['lib.supplies'].carried = function() return { hp = 4, mp = 10, rv = 0, tsc = 1, codes = {} } end
        end
      end }
  end
  local base = PW.run('scripts/game/pilot.lua', scenario('level12', 3000, true))
  assert(package.loaded['pilot.p8floor'] == nil, 'with the arm unset nothing of it is loaded')
  assert(find(base.requests, 'act.players 5') >= 1 and find(base.requests, 'act.players 8') == 0, 'the baseline sets five')
  local arm = PW.run('scripts/game/pilot.lua', scenario('level12+p8floor', 3000, true))
  assert(find(arm.log, 'pilot: arm p8floor') == 1 and find(arm.requests, 'act.players 8') >= 1
    and find(arm.requests, 'act.players 5') == 0, 'the floor met: eight in the field')
  assert(find(arm.log, 'p8floor: sortie at 8 players') == 1 and find(arm.log, 'p8floor: configured 8') == 1)
  -- The streams agree up to the players request.
  local cut
  for i = 1, math.max(#base.requests, #arm.requests) do
    if base.requests[i] ~= arm.requests[i] then cut = i; break end
  end
  assert(cut and base.requests[cut]:find('act.players 5', 1, true) and arm.requests[cut]:find('act.players 8', 1, true),
    'the first difference is the count: ' .. tostring(base.requests[cut]) .. ' / ' .. tostring(arm.requests[cut]))
  -- The basket short (the client's stand-in stock): the arm is the baseline.
  base = PW.run('scripts/game/pilot.lua', scenario('level12', 3000, false))
  arm = PW.run('scripts/game/pilot.lua', scenario('level12+p8floor', 3000, false))
  PW.compare('p8floor short', base.requests, arm.requests, 'requests')
  PW.compare('p8floor short', base.transitions, arm.transitions, 'transitions')
  assert(find(arm.log, 'p8floor: sortie at 5 players') == 1 and find(arm.log, 'floor short: healing 3') == 1)
end

------------------------------------------------------------------------------
-- 3. Planted faults.
------------------------------------------------------------------------------
local FAULTS = {
  { name = 'the floor read once a game', swap = { '      snapshot = evidence(me, true)', '      snapshot = snapshot or evidence(me, true)' } },
  { name = 'stash gold left out', swap = { 'local gold = (me.gold or 0) + (me.stash_gold or 0)', 'local gold = (me.gold or 0)' } },
  { name = 'a tome\'s scrolls counted as the loose scroll',
    swap = { "item.code == 'tsc' then scrolls = scrolls + 1", "(item.code == 'tsc' or item.code == 'tbk') then scrolls = scrolls + 1" } },
}

unit_checks(module_from(nil))
world_checks()
for _, fault in ipairs(FAULTS) do
  local ok, err = pcall(unit_checks, module_from(fault.swap))
  print = real_print
  assert(not ok, 'planted fault not caught: ' .. fault.name)
  real_print(string.format('p8floor: planted fault caught (%s): %s', fault.name, tostring(err):gsub('\n.*', '')))
end

print('pilot p8floor checks passed')
