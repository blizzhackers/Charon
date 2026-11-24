-- Mana before the scroll, a rule-change probe (scripts/pilot/manafirst.lua; build variant
-- `manafirst`).
--
-- 1. The module on its own: before the Den's reward, no scroll while she is short of four usable
--    mana doses and of the gold for a scroll and the doses she is short; the incumbent's basket in
--    every other case (enough gold, four doses held, the Den credited); decided once at the buy
--    boundary and kept for that visit; every new visit decides afresh; nothing else changes.
-- 2. The pilot with and without the field, through the same scripted first town visit with a shop
--    that keeps lib/services' buy order (a scroll ahead of every potion, then the mana and healing
--    reserves): with 150 gold before the Den the streams are the same up to the visit's first
--    purchase, where the baseline buys the scroll and the probe two mana potions (and at 300, under
--    the 340 a scroll and four doses cost); with 400 gold,
--    and after the Den's credit with 150, the streams never part. A second visit in the same game
--    decides again (in both arms).
-- 3. Two planted faults, each caught: the scroll's price left out of the gold needed, the Den's
--    credit not consulted.
--
-- Run in a Lua state of its own (tests/script_host.cpp); paths are relative to the repository root.
local PW = dofile('tests/pilot_world.lua')
package.path = 'scripts/?.lua;' .. package.path
local real_print = PW.real_print

local SOURCE = 'scripts/pilot/manafirst.lua'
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
local function unit_checks(manafirst)
  local S = { credited = false, gold = 150, doses = 0, log = {} }
  local made = 0
  local mana = manafirst.new({
    new_visit = function()
      made = made + 1
      return { step = 'start', wanted = { hp = 4, mp = 10, vps = 0, yps = 0, tsc = 1, isc = 2 } }
    end,
    credited = function() return S.credited end, funds = function() return S.gold end,
    doses = function() return S.doses end, scroll_gold = 100, mana_gold = 60,
    log = function(line) S.log[#S.log + 1] = line end })
  local function at_counter(gold, doses, credited)
    S.gold, S.doses, S.credited = gold, doses, credited or false
    local visit = mana.new_visit()
    visit.step = 'buy'
    return visit.wanted.tsc, visit
  end
  assert(at_counter(150, 0) == 0, '150 gold, no doses, before the Den: no scroll (340 needed)')
  assert(at_counter(400, 0) == 1, '400 gold: the scroll and four doses can both be paid for')
  assert(at_counter(150, 0, true) == 1, 'after the Den\'s credit: the incumbent\'s basket')
  assert(at_counter(150, 4) == 1, 'four doses held: nothing short, the incumbent\'s basket')
  assert(at_counter(219, 2) == 0 and at_counter(220, 2) == 1, 'two doses short: 220 is the line')
  assert(at_counter(339, 0) == 0 and at_counter(340, 0) == 1, 'four short: 340 is the line')
  local _, visit = at_counter(150, 0)
  assert(visit.wanted.mp == 10 and visit.wanted.hp == 4 and visit.wanted.isc == 2 and visit.wanted.yps == 0,
    'every other count is the incumbent\'s')
  assert(rawget(visit.wanted, 'tsc') == nil and made == 9, 'the field is answered, and each visit comes from the incumbent')
  -- Decided once at the buy boundary: what the shop does after does not move it.
  S.gold, S.doses = 150, 0
  visit = mana.new_visit()
  assert(visit.wanted.tsc == 0, 'before the counter the rule is asked of the moment')
  S.gold = 500
  assert(visit.wanted.tsc == 1, 'and changes with the moment')
  S.gold = 150
  visit.step = 'buy'
  assert(visit.wanted.tsc == 0, 'at the counter: decided')
  S.gold = 1000
  assert(visit.wanted.tsc == 0, 'and kept for the rest of the visit')
  -- A new visit decides afresh, in either direction.
  local again = mana.new_visit()
  again.step = 'buy'
  assert(again.wanted.tsc == 1, 'the next visit does not inherit the last one\'s choice')
  S.gold = 150
  local third = mana.new_visit()
  third.step = 'buy'
  assert(third.wanted.tsc == 0, 'nor the one after')
  -- A visit that wants no scroll is left alone.
  local none = mana.wrap({ step = 'buy', wanted = { mp = 10, tsc = 0 } })
  assert(getmetatable(none.wanted) == nil and none.wanted.tsc == 0, 'no scroll wanted: untouched')
  assert(find(S.log, 'manafirst: at the counter, no scroll') >= 1 and find(S.log, 'manafirst: at the counter, the scroll') >= 1,
    'each decision at the counter is logged')
end

------------------------------------------------------------------------------
-- 2. The two arms through the first town visit.
------------------------------------------------------------------------------
-- The world's stand-ins, made for the shop: a visit that greets Akara (asking `short`, which reads
-- the scroll count), sells nothing, and buys in lib/services' order one item a frame (a scroll
-- while it holds fewer than the visit wants, then mana and healing up to the reserve of two each);
-- her mana doses counted from what she carries. The visit's wanted counts are the pilot's own.
local PRICE = { tsc = 100, mp = 60, hp = 30 }
local ID = { tsc = 610, mp = 620, hp = 630 }
local function shopping(W)
  local services = package.loaded['lib.services']
  local function count(code)
    local n = 0
    for _, it in ipairs(W.items) do if it.location == 'container' and it.code == code then n = n + 1 end end
    return n
  end
  W.visits = 0
  services.new = function(wanted)
    W.visits = W.visits + 1
    local visit = { wanted = wanted, step = 'start' }
    function visit:funds(me) return me.gold + (me.stash_gold or 0) end
    function visit:needs() return W.visits <= (W.want_visits or 1) and not self.done end
    function visit:talk(me, name) return me.in_town and W.npcs[name] or nil end
    function visit:tick(me)
      if self.step == 'start' then
        W:request('shop.short', tostring(count('tsc') < (self.wanted.tsc or 0)))
        self.step = 'buy'
        return 'busy'
      end
      for _, kind in ipairs({ 'tsc', 'mp', 'hp' }) do
        local target = kind == 'tsc' and (self.wanted.tsc or 0) or math.min(2, self.wanted[kind] or 0)
        if count(kind) < target and self:funds(me) >= PRICE[kind] then
          town.buy({ id = 148 }, { id = ID[kind] })
          me.gold = me.gold - PRICE[kind]
          W.items[#W.items + 1] = { id = ID[kind] * 10 + #W.items, code = kind, location = 'container', page = 0 }
          return 'busy'
        end
        if kind == 'tsc' and count(kind) < target then break end
      end
      self.done = true
      return 'done'
    end
    return visit
  end
  package.loaded['lib.supplies'].mana = function() return count('mp') end
end

-- From town at level 2, the opening to come (the Den open, its marker scroll in the pack unless
-- `read`), or the Den credited.
local function first_visit(build, gold, den, read)
  return { area = PW.TOWN, level = 2, den = den or 'open', frames = 16, gold = gold, waypoints = { [PW.TOWN] = true },
    store = { ['act1.build'] = build },
    setup = function(W)
      shopping(W)
      if read then table.remove(W.items, 1) end
    end }
end
local function frame_of(line) return tonumber(line:match('^f(%d+)')) end
-- The shop's own question before the counter (`short`) reads the rule of the moment and so may
-- answer otherwise in the probe: it is recorded apart and is not a dispatch.
local function sent(lines)
  local out = {}
  for _, line in ipairs(lines) do if not line:find('shop.short', 1, true) then out[#out + 1] = line end end
  return out
end
local function bought(W)
  local out = {}
  for _, line in ipairs(W.requests) do
    local id = line:match('town%.buy (%d+)')
    if id then out[#out + 1] = id == '610' and 'scroll' or id == '620' and 'mana' or 'healing' end
  end
  return table.concat(out, ',')
end

local function world_checks()
  PW.differential('manafirst: baseline visit', first_visit('level12', 150, 'open', true), { 'town.buy 610' })

  -- 150 gold, no mana doses, the marker's scroll read: the baseline buys the scroll first and has
  -- a healing potion with the 50 left; the probe buys two mana potions and a healing potion.
  local base = PW.run('scripts/game/pilot.lua', first_visit('level12', 150, 'open', true))
  local probe = PW.run('scripts/game/pilot.lua', first_visit('level12+manafirst', 150, 'open', true))
  assert(find(probe.log, 'pilot: mana before the scroll') == 1 and find(base.log, 'pilot: mana before the scroll') == 0)
  assert(bought(base) == 'scroll,healing', 'baseline at 150: the scroll, and a healing potion with the 50 left: ' .. bought(base))
  assert(bought(probe) == 'mana,mana,healing', 'probe at 150: mana first: ' .. bought(probe))
  local b_sent, p_sent = sent(base.requests), sent(probe.requests)
  local cut
  for i = 1, math.max(#b_sent, #p_sent) do
    if b_sent[i] ~= p_sent[i] then cut = frame_of(p_sent[i] or b_sent[i]); break end
  end
  local first_buy
  for _, line in ipairs(base.requests) do if line:find('town.buy', 1, true) then first_buy = frame_of(line); break end end
  assert(cut and cut == first_buy, 'the streams part at the first purchase: ' .. tostring(cut) .. ' against ' .. tostring(first_buy))
  local function before(lines)
    local out = {}
    for _, line in ipairs(lines) do if frame_of(line) < cut then out[#out + 1] = line end end
    return out
  end
  PW.compare('manafirst', before(b_sent), before(p_sent), 'requests before the first purchase')
  PW.compare('manafirst', before(base.transitions), before(probe.transitions), 'transitions before the first purchase')
  assert(find(probe.log, 'manafirst: at the counter, no scroll') == 1, 'probe: the decision is logged once')

  -- 300 gold, still short of a scroll and four doses (340): mana first again.
  base = PW.run('scripts/game/pilot.lua', first_visit('level12', 300, 'open', true))
  probe = PW.run('scripts/game/pilot.lua', first_visit('level12+manafirst', 300, 'open', true))
  assert(bought(base) == 'scroll,mana,mana,healing,healing', 'baseline at 300: ' .. bought(base))
  assert(bought(probe) == 'mana,mana,healing,healing', 'probe at 300: no scroll under 340: ' .. bought(probe))

  -- 400 gold: a scroll and four doses can both be paid for, and the arms never part.
  base = PW.run('scripts/game/pilot.lua', first_visit('level12', 400, 'open', true))
  probe = PW.run('scripts/game/pilot.lua', first_visit('level12+manafirst', 400, 'open', true))
  assert(bought(probe) == 'scroll,mana,mana,healing,healing', 'probe at 400: the incumbent\'s basket: ' .. bought(probe))
  PW.compare('manafirst at 400', sent(base.requests), sent(probe.requests), 'requests')
  PW.compare('manafirst at 400', base.transitions, probe.transitions, 'transitions')

  -- The Den credited, 150 gold: the incumbent's basket.
  base = PW.run('scripts/game/pilot.lua', first_visit('level12', 150, 'done', true))
  probe = PW.run('scripts/game/pilot.lua', first_visit('level12+manafirst', 150, 'done', true))
  assert(bought(probe) == 'scroll,healing', 'probe after the Den: the scroll first: ' .. bought(probe))
  PW.compare('manafirst after the Den', sent(base.requests), sent(probe.requests), 'requests')
  PW.compare('manafirst after the Den', base.transitions, probe.transitions, 'transitions')
end

------------------------------------------------------------------------------
-- 3. Planted faults.
------------------------------------------------------------------------------
local FAULTS = {
  { name = 'the scroll\'s price left out of the gold needed',
    swap = { 'local need = deps.scroll_gold + deficit * deps.mana_gold', 'local need = deficit * deps.mana_gold' } },
  { name = 'the Den\'s credit not consulted',
    swap = { "if deps.credited() then return count, 'credited' end", '' } },
}

unit_checks(module_from(nil))
world_checks()
for _, fault in ipairs(FAULTS) do
  local mutant = module_from(fault.swap)
  local unit_ok, unit_err = pcall(unit_checks, mutant)
  package.preload['pilot.manafirst'] = function() return mutant end
  local world_ok, world_err = pcall(world_checks)
  package.preload['pilot.manafirst'] = nil
  print = real_print
  assert(not unit_ok and not world_ok, 'planted fault not caught by both parts: ' .. fault.name)
  real_print(string.format('manafirst: planted fault caught (%s): %s | %s', fault.name,
    tostring(unit_err):gsub('\n.*', ''), tostring(world_err):gsub('\n.*', '')))
end
package.loaded['pilot.manafirst'] = nil
world_checks()

print('pilot manafirst checks passed')
