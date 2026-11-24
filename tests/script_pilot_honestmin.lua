-- Honest means, the smallest form (scripts/pilot/honestmin.lua; build variant `honestmin`).
--
-- 1. The module on its own: a partial stack at its own quote (five keys as five), another
--    stackable likewise, what the incumbent leaves out still left out, and the scroll the shop
--    buys first taken off whenever she holds none and the visit wants one, and only then.
-- 2. The pilot with and without the field, driven through the same scripted opening
--    (tests/pilot_world.lua): the request streams are the same up to the first gate where
--    the two figures fall on different sides of the threshold; there the honest arm stays in
--    the Blood Moor and the baseline leaves. With the figures on the same side the streams
--    never part, and the baseline arm is the incumbent's, request for request.
-- 3. Two planted faults, each caught: the full-stack scaling left in, the scroll not taken off.
--
-- Run in a Lua state of its own (tests/script_host.cpp); paths are relative to the
-- repository root.
local PW = dofile('tests/pilot_world.lua')
package.path = 'scripts/?.lua;' .. package.path
local real_print = PW.real_print
local TOWN, BLOOD_MOOR = PW.TOWN, PW.BLOOD_MOOR

local SOURCE = 'scripts/pilot/honestmin.lua'
local function read(path)
  local f = assert(io.open(path, 'rb'))
  local text = f:read('*a')
  f:close()
  return text
end
-- The module from its source, with `swap` (one exact text, found once) replaced: a planted fault.
local function module_from(swap)
  local text = read(SOURCE)
  if swap then
    local at = text:find(swap[1], 1, true)
    assert(at and not text:find(swap[1], at + 1, true), 'planted fault: the text to replace is in the module once')
    text = text:sub(1, at - 1) .. swap[2] .. text:sub(at + #swap[1])
  end
  return assert(loadstring(text, '=' .. SOURCE))()
end

-- The incumbent's valuation (lib/loot's sell_value, scripts/lib/loot.lua): the client's quote,
-- with a partial stack priced as a full one. Copied here as a stand-in so that the world's
-- stubbed lib/loot values the pack as the real one does.
local function scaled(value, item)
  if value and (item.max_stack or 0) > 0 and (item.quantity or 0) > 0 and item.quantity < item.max_stack then
    value = value * item.max_stack / item.quantity
  end
  return value
end

------------------------------------------------------------------------------
-- 1. The module on its own.
------------------------------------------------------------------------------
local KEYS = { id = 310, code = 'key', name = 'Key', location = 'container', page = 0, quantity = 5, max_stack = 12,
  quote = 110, width = 1, height = 1 }
local KNIVES = { id = 311, code = 'tkf', name = 'Throwing Knife', location = 'container', page = 0, quantity = 40,
  max_stack = 160, quote = 50, width = 1, height = 2 }
local FULL = { id = 312, code = 'tkf', name = 'Throwing Knife', location = 'container', page = 0, quantity = 160,
  max_stack = 160, quote = 200, width = 1, height = 2 }
local STAFF = { id = 313, code = 'sst', name = 'Short Staff', location = 'container', page = 0, quote = 400, width = 1, height = 3 }
local WORN = { id = 314, code = 'cap', name = 'Cap', location = 'container', page = 0, quote = 500, width = 2, height = 2 }
local STASHED = { id = 315, code = 'sst', name = 'Short Staff', location = 'container', page = 4, quote = 900, width = 1, height = 3 }
local SCROLL = { id = 316, code = 'tsc', name = 'Scroll of Town Portal', location = 'container', page = 0, quote = 15 }
local TOME = { id = 317, code = 'tbk', name = 'Tome of Town Portal', location = 'container', page = 0, quantity = 5, quote = 40 }

local function unit_checks(honestmin)
  -- A pack, a clock and the counts the module is told: everything explicit.
  local function fixture(items, o)
    o = o or {}
    local cash = { at = 0, value = 0, wearable = function(item) return item.id == WORN.id end }
    local t = 100000
    local quotes = { scaled = 0, honest = 0 }
    local h = honestmin.new({
      items = function() return items end,
      -- lib/loot's sellable keeps scrolls, tomes and supplies out of the pack's sale.
      sellable = function(item) return item.code ~= 'tsc' and item.code ~= 'tbk' end,
      wearable = function() return cash.wearable end,
      quote = function(item) quotes.scaled = quotes.scaled + 1; return scaled(item.quote, item) end,
      honest = function(item) quotes.honest = quotes.honest + 1; return item.quote end,
      cash = cash, check_ms = 2000, now = function() return t end,
      mana = function() return o.mana or 0 end, gold = function(me) return me.gold end,
      -- services.portal_scrolls: loose scrolls of town portal on the pack's page, nothing else
      -- (lib/services `scrolls`); a tome is not one.
      portal_scrolls = function()
        local n = 0
        for _, item in ipairs(items) do
          if item.location == 'container' and item.page == 0 and item.code == 'tsc' then n = n + 1 end
        end
        return n
      end,
      wanted_tsc = function() return o.wanted_tsc end,
      scroll_gold = 100, mana_gold = 60 })
    return h, cash, quotes, function(dt) t = t + dt end
  end

  do -- five keys are five keys
    local h, cash = fixture({ KEYS, SCROLL }, { wanted_tsc = 1 })
    assert(h.pack_value() == 264, 'the old figure is kept for every other caller: five keys at a full stack\'s 264')
    assert(cash.value == 264, 'the old cache holds the old figure')
    assert(h.honest_value() == 110, 'means: five keys at their own quote, 110')
    assert(h.means({ gold = 0 }) == 1, 'means: 110 gold is one mana dose (the incumbent counted four)')
  end
  do -- a partial stack of another stackable, and the full one unchanged
    local h = fixture({ KNIVES, FULL, STAFF, SCROLL }, { wanted_tsc = 1 })
    assert(h.pack_value() == 200 + 200 + 400, 'the old figure: forty knives at a full stack\'s 200')
    assert(h.honest_value() == 50 + 200 + 400, 'means: forty knives at 50, the full stack and the staff as they are')
  end
  do -- what the incumbent leaves out stays out
    local h, _, quotes = fixture({ WORN, STASHED, SCROLL, TOME, STAFF }, { wanted_tsc = 1 })
    assert(h.pack_value() == 400 and h.honest_value() == 400,
      'excluded: what she would wear, what is not on the pack page, scrolls and tomes')
    assert(quotes.scaled == 1 and quotes.honest == 1, 'only the items counted are priced, once each')
  end
  do -- the refresh: both figures change at the same moment, on the incumbent's clock
    local items = { STAFF, SCROLL }
    local h, _, quotes, advance = fixture(items, { wanted_tsc = 1 })
    assert(h.honest_value() == 400)
    items[3] = KEYS
    advance(1000)
    assert(h.pack_value() == 400 and h.honest_value() == 400 and quotes.honest == 1, 'within 2 s: neither figure moves')
    advance(1000)
    assert(h.pack_value() == 664 and h.honest_value() == 510 and quotes.honest == 3, 'at 2 s: both are priced again')
  end
  do -- the scroll: off whenever she holds none and the visit wants one (the Den does not enter)
    local h = fixture({ STAFF }, { wanted_tsc = 1 })
    assert(h.scroll_first() and h.means({ gold = 140 }) == math.floor((140 + 400 - 100) / 60),
      'none held, one wanted: the scroll comes off')
    h = fixture({ STAFF, SCROLL }, { wanted_tsc = 1 })
    assert(not h.scroll_first() and h.means({ gold = 140 }) == math.floor((140 + 400) / 60),
      'one held: the shop buys none, nothing comes off')
    h = fixture({ STAFF }, { wanted_tsc = 0 })
    assert(not h.scroll_first() and h.means({ gold = 140 }) == math.floor((140 + 400) / 60),
      'a visit that wants none: nothing comes off')
    h = fixture({ STAFF, TOME }, { wanted_tsc = 1 })
    assert(h.scroll_first() and h.means({ gold = 140 }) == math.floor((140 + 400 - 100) / 60),
      'a tome only: the shop counts loose scrolls and buys one, so it comes off')
    h = fixture({}, { wanted_tsc = 1, mana = 3 })
    assert(h.means({ gold = 50 }) == 3, 'never less than what is in hand')
  end
  do -- the log line where the figures part (instrumentation): once when they part, once when they agree
    local cash, logged, old = { at = 0, value = 0 }, {}, 6
    local h = honestmin.new({
      items = function() return { KEYS } end, sellable = function() return true end, wearable = function() return nil end,
      quote = function(item) return scaled(item.quote, item) end, honest = function(item) return item.quote end,
      cash = cash, check_ms = 2000, now = function() return 100000 end,
      mana = function() return 0 end, gold = function(me) return me.gold end,
      portal_scrolls = function() return 1 end, wanted_tsc = function() return 1 end,
      scroll_gold = 100, mana_gold = 60, log = function(line) logged[#logged + 1] = line end,
      incumbent = function() return old end })
    assert(h.means({ gold = 150 }) == 4 and h.means({ gold = 150 }) == 4, 'the figure is unchanged by the log')
    assert(#logged == 1 and logged[1] == "honestmin: means 4 against the incumbent's 6", 'logged once while they differ')
    old = 4
    h.means({ gold = 150 }); h.means({ gold = 150 })
    assert(#logged == 2 and logged[2] == 'honestmin: means agree again', 'and once when they agree again')
  end
  do -- an extra quote that raises or returns nothing: that refresh is the incumbent's figure, counted
    for _, mode in ipairs({ 'raise', 'nothing' }) do
      local cash = { at = 0, value = 0 }
      local t, logged = 100000, {}
      local h = honestmin.new({
        items = function() return { STAFF, KEYS, KNIVES } end, sellable = function() return true end,
        wearable = function() return nil end,
        quote = function(item) return scaled(item.quote, item) end,
        honest = function(item)
          if item.id == KEYS.id then
            if mode == 'raise' then error('town.sell_value: no such item') end
            return nil
          end
          return item.quote
        end,
        cash = cash, check_ms = 2000, now = function() return t end,
        mana = function() return 0 end, gold = function(me) return me.gold end,
        portal_scrolls = function() return 1 end, wanted_tsc = function() return 1 end,
        scroll_gold = 100, mana_gold = 60, log = function(line) logged[#logged + 1] = line end })
      local old = 400 + 264 + 200
      assert(h.pack_value() == old, 'the old figure is unchanged by a failed extra quote')
      assert(h.honest_value() == old, mode .. ': the means take the incumbent figure, never the partial sum')
      assert(h.counts.fallbacks == 1 and #logged == 1, mode .. ': the fallback is counted and logged')
      assert(h.counts.quotes == 2, mode .. ': the extra quotes stop at the first failure')
      assert(h.means({ gold = 0 }) == math.floor(old / 60), mode .. ': means at the incumbent figure')
    end
  end
end

------------------------------------------------------------------------------
-- 2. The two arms through the opening.
------------------------------------------------------------------------------
-- The world's stand-ins, made to price a pack: lib/loot values it as the real one does (the
-- client's quote, full-stack scaled), the client answers `town.sell_value` with the item's
-- quote, the services stand-in keeps the visit's wanted counts, and she holds no mana potion.
local function priced(W)
  local loot = package.loaded['lib.loot']
  loot.sellable = function(item) return item.quote ~= nil and item.code ~= 'tsc' end
  loot.sell_value = function(item) return scaled(town.sell_value(item), item) end
  town.sell_value = function(item) return item.quote end
  local services = package.loaded['lib.services']
  local new = services.new
  services.new = function(wanted, order)
    local visit = new(wanted, order)
    visit.wanted = wanted
    return visit
  end
  package.loaded['lib.supplies'].mana = function() return 0 end
end

local function opening(build, gold)
  return { area = TOWN, level = 2, den = 'open', frames = 40, gold = gold, waypoints = { [TOWN] = true },
    items = { KEYS }, store = { ['act1.build'] = build }, setup = priced }
end
local function first(lines, pattern)
  for i, line in ipairs(lines) do if line:find(pattern, 1, true) then return i, line end end
end
local function frame_of(line) return tonumber(line:match('^f(%d+)')) end
local GATE = 'opening_clear -> decide (level 2 and stocked'

local function world_checks()
  -- The baseline arm with the field unset is the incumbent's, in this scenario as in every
  -- other differential suite.
  PW.differential('honestmin: baseline opening', opening('level12', 150),
    { 'act.use_item 300', 'decide -> opening_clear', GATE, 'trip.to 3' })

  -- 150 gold and five keys, with the marker's scroll read: the incumbent counts
  -- (150 + 264) / 60 = 6 doses, honestly (150 + 110 - 100) / 60 = 2, and the gate is 4.
  local base = PW.run('scripts/game/pilot.lua', opening('level12', 150))
  local honest = PW.run('scripts/game/pilot.lua', opening('level12+honestmin', 150))
  assert(first(honest.log, 'pilot: honest means'), 'honest: the swap is made at construction')
  assert(not first(base.log, 'pilot: honest means'), 'baseline: no swap')
  local _, gate = first(base.transitions, GATE)
  assert(gate, 'baseline: leaves the Blood Moor stocked by its own figure')
  local cut = frame_of(gate)
  assert(not first(honest.transitions, 'opening_clear -> decide'), 'honest: stays in the Blood Moor')
  local function before(lines)
    local out = {}
    for _, line in ipairs(lines) do if frame_of(line) < cut then out[#out + 1] = line end end
    return out
  end
  PW.compare('honestmin', before(base.requests), before(honest.requests), 'requests before the gate')
  PW.compare('honestmin', before(base.transitions), before(honest.transitions), 'transitions before the gate')
  assert(#before(base.requests) > 0 and first(before(base.requests), 'act.use_item 300'),
    'the shared prefix holds the opening: the trip out and the marker')
  -- At the gate they part: the baseline's next request is the trip on to the Cold Plains
  -- (asked in the frame after, from decide), the honest arm's a step of its search of the
  -- Moor in the gate's own frame, and it goes on searching.
  local function after(lines)
    local out = {}
    for _, line in ipairs(lines) do if frame_of(line) >= cut then out[#out + 1] = line end end
    return out
  end
  local b, h = after(base.requests), after(honest.requests)
  assert(b[1] and b[1]:find('trip.to 3', 1, true) and frame_of(b[1]) == cut + 1,
    'baseline: the first request after the gate is the trip on: ' .. tostring(b[1]))
  assert(h[1] and h[1]:find('act.move', 1, true) and frame_of(h[1]) == cut,
    'honest: the first request after the gate is a step in the Moor: ' .. tostring(h[1]))
  assert(not first(honest.requests, 'trip.to 3'), 'honest: no trip on')
  for _, line in ipairs(h) do
    assert(line:find('opening_clear', 1, true), 'honest: in the Moor after the gate: ' .. line)
  end
  assert(honest.me.area == BLOOD_MOOR, 'honest: still in the Blood Moor at the end')

  -- 600 gold: both figures over the gate, and the arms never part.
  base = PW.run('scripts/game/pilot.lua', opening('level12', 600))
  honest = PW.run('scripts/game/pilot.lua', opening('level12+honestmin', 600))
  PW.compare('honestmin, both stocked', base.requests, honest.requests, 'requests')
  PW.compare('honestmin, both stocked', base.transitions, honest.transitions, 'transitions')
  assert(first(honest.transitions, GATE), 'both stocked: the honest arm leaves too')
end

------------------------------------------------------------------------------
-- 3. Planted faults.
------------------------------------------------------------------------------
local FAULTS = {
  { name = 'the full-stack scaling left in',
    swap = { 'local ok, value = pcall(deps.honest, item)', 'local ok, value = pcall(deps.quote, item)' } },
  { name = 'the scroll not taken off',
    swap = { 'local scroll = scroll_first() and deps.scroll_gold or 0', 'local scroll = 0' } },
  { name = 'a partial sum published after a failed quote',
    swap = { '      if failed then', '      if false then' }, unit_only = true }, -- the scripted opening has no failing quote
}

unit_checks(module_from(nil))
world_checks()
for _, fault in ipairs(FAULTS) do
  local mutant = module_from(fault.swap)
  local unit_ok, unit_err = pcall(unit_checks, mutant)
  package.preload['pilot.honestmin'] = function() return mutant end
  local world_ok, world_err = pcall(world_checks)
  package.preload['pilot.honestmin'] = nil
  print = real_print
  assert(not unit_ok, 'planted fault not caught by the module checks: ' .. fault.name)
  assert(fault.unit_only or not world_ok, 'planted fault not caught by the opening: ' .. fault.name)
  real_print(string.format('honestmin: planted fault caught (%s): %s | %s', fault.name,
    tostring(unit_err):gsub('\n.*', ''), tostring(world_err):gsub('\n.*', '')))
end
-- (And the real module again, after the mutants: nothing of theirs stays loaded.)
package.loaded['pilot.honestmin'] = nil
world_checks()

print('pilot honestmin checks passed')
