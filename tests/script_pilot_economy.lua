-- The economy module and macro network v0 (scripts/pilot/ECONOMY.md): the hard certificates,
-- the one stock target, honest means, the pack as geometry, the pickup and basket comparisons;
-- and the artifact through the native scorer against an independently written reference.
--
-- Run in a Lua state of its own (tests/script_host.cpp); paths are relative to the repository
-- root. Outside the host, tests/policy_reference.lua stands in for the native scorer.
package.path = 'scripts/?.lua;' .. package.path
local native = policy ~= nil
dofile('tests/policy_reference.lua')
for _, name in ipairs({ 'pilot.economy', 'pilot.macro', 'pilot.macro_weights', 'lib.residual' }) do package.loaded[name] = nil end
local economy = require 'pilot.economy'
local macro_lib = require 'pilot.macro'
local residual = require 'lib.residual'
local W = require 'pilot.macro_weights'
local macro = macro_lib.new()
local value = macro:valuer()

local function near(a, b, tol, what)
  tol = tol or 1e-9
  assert(type(a) == 'number' and math.abs(a - b) <= tol * math.max(1, math.abs(b)),
    string.format('%s: %.17g against %.17g', what or 'value', tostring(a) == a and a or a, b))
end

------------------------------------------------------------------------------
-- Snapshots built by hand.
------------------------------------------------------------------------------
local DOSES = { hp1 = 30, hp2 = 60, hp3 = 100, hp4 = 180, hp5 = 320, mp1 = 20, mp2 = 40, mp3 = 80, mp4 = 150, mp5 = 250 }
local next_id = 100
local function item(code, location, extra)
  next_id = next_id + 1
  local it = { id = next_id, code = code, location = location }
  for k, v in pairs(extra or {}) do it[k] = v end
  if location == 'pack' then it.w, it.h = it.w or 1, it.h or 1 end
  return it
end
local function snap(over)
  local s = { version = 'economy-snapshot-v0', key = { game = 1, frame = 100 }, class = 'sorceress',
    band = 'pre_credit', experience = 1200,
    cash = { carried = 0, stash = 0, state = 'settled' }, pending = {}, items = {},
    pack = { cols = 10, rows = 4 }, belt = { free = { hp = 0, mp = 0, rv = 0 } },
    prices = { hp = { code = 'hp1', gold = 30 }, mp = { code = 'mp1', gold = 60 }, tsc = { code = 'tsc', gold = 100 },
      source = 'reference' },
    doses = DOSES, vendor = { reachable = true, p_sale = 1 },
    leg = { need = { mp = 2 } }, fallback = { need = { tsc = 1 }, executable = true },
    policy = { base = {} } }
  for k, v in pairs(over or {}) do s[k] = v end
  return s
end
local function cash(carried, stash, state, answered)
  return { carried = carried, stash = stash or 0, state = state or 'settled', answered = answered }
end
local function has(list, pattern)
  for _, v in ipairs(list) do if tostring(v):find(pattern, 1, true) then return true end end
  return false
end

------------------------------------------------------------------------------
-- Validation refuses a malformed snapshot whole.
------------------------------------------------------------------------------
do
  assert(economy.validate(snap()))
  local ok, p = economy.validate(snap{ items = { item('mp1', 'pack', { x = 9, y = 0, w = 2, h = 1 }) } })
  assert(not ok and has(p, 'not a rectangle inside the pack'), 'an item past the grid edge is refused')
  ok, p = economy.validate(snap{ items = { item('mp1', 'pack', { x = 0, y = 0 }), item('mp1', 'pack', { x = 0, y = 0 }) } })
  assert(not ok and has(p, 'overlap'), 'overlapping items are refused')
  ok, p = economy.validate(snap{ cash = cash(10.5) })
  assert(not ok, 'fractional gold is refused')
  ok = economy.validate(snap{ leg = { need = { stamina = 1 } } })
  assert(not ok, 'a requirement outside hp, mp and tsc is refused')
  assert(not pcall(economy.certify, snap{ band = 'act2' }), 'a decision on a refused snapshot raises')
end

------------------------------------------------------------------------------
-- The funded-departure certificate.
------------------------------------------------------------------------------
do
  local funded = function(over)
    local s = snap{ cash = cash(200), items = { item('mp1', 'belt'), item('mp1', 'belt'), item('tsc', 'pack', { x = 0, y = 0 }) } }
    for k, v in pairs(over or {}) do s[k] = v end
    return s
  end
  local c = economy.certify(funded())
  assert(c.ok and #c.causes == 0, 'held stock for the leg and its fallback certifies')
  assert(economy.format(c):find('economy: certify -> depart', 1, true), 'the record names its decision')
  -- A stale balance: the stats lag a trade that has no answer yet.
  c = economy.certify(funded{ cash = cash(200, 0, 'stale') })
  assert(not c.ok and has(c.causes, 'stale balance'))
  assert(economy.settled(funded{ cash = cash(200, 0, 'stale') }) == nil, 'a stale balance has no settled value')
  -- The vendor's answer stands while the stats lag it.
  assert(economy.settled(funded{ cash = cash(200, 0, 'answered', { carried = 140, stash = 0 }) }) == 140)
  -- A pending sale is no money, and blocks a departure.
  local s = funded{ pending = { { op = 'sell', id = 9, quote = 400 } } }
  assert(economy.settled(s) == 200, 'pending sale revenue stays out of cash')
  c = economy.certify(s)
  assert(not c.ok and has(c.causes, 'pending commitment'))
  -- A pending purchase is debited at its full quoted cost until its receipt.
  s = funded{ pending = { { op = 'buy', code = 'mp1', cost = 60 } } }
  assert(economy.settled(s) == 140)
  assert(not economy.certify(s).ok)
  -- A missing scroll: gold cannot stand in for it at a departure.
  c = economy.certify(snap{ cash = cash(5000), items = { item('mp1', 'belt'), item('mp1', 'belt') } })
  assert(not c.ok and has(c.causes, 'missing tsc x1'), 'no return scroll, no departure, whatever the gold')
  -- A tome's charges are scrolls.
  c = economy.certify(snap{ items = { item('mp1', 'belt'), item('mp1', 'belt'), item('tbk', 'pack', { x = 0, y = 0, h = 2, quantity = 3 }) } })
  assert(c.ok, 'a tome of town portal with charges covers the fallback')
  -- The last dose: one of the two required is being drunk (reserved).
  c = economy.certify(snap{ items = { item('mp1', 'belt'), item('mp1', 'belt', { reserved = true }), item('tsc', 'pack', { x = 0, y = 0 }) } })
  assert(not c.ok and has(c.causes, 'missing mp x1'), 'a reserved last dose is not stock')
  -- A dose on the cursor is not usable either; a greater grade counts by what it restores.
  c = economy.certify(snap{ items = { item('mp2', 'belt'), item('tsc', 'pack', { x = 0, y = 0 }) } })
  assert(c.ok, 'one Light Mana Potion restores two minor doses')
  c = economy.certify(snap{ items = { item('mp1', 'belt'), item('mp1', 'cursor'), item('tsc', 'pack', { x = 0, y = 0 }) } })
  assert(not c.ok)
  -- No checked fallback.
  c = economy.certify(funded{ fallback = { need = { tsc = 1 }, executable = false } })
  assert(not c.ok and has(c.causes, 'no checked fallback'))
  -- Rejuvenations cover one unit each, the dearer replacement first (mana at 60 over healing at 30).
  local f = economy.floor(snap{ leg = { need = { mp = 1, hp = 1 } }, items = { item('rvs', 'belt'), item('tsc', 'pack', { x = 0, y = 0 }) } })
  assert(f.uncovered.mp == 0 and f.uncovered.hp == 1 and f.rejuvenation[1].covers == 'mp')
  f = economy.floor(snap{ prices = { hp = { code = 'hp1', gold = 60 }, mp = { code = 'mp1', gold = 60 }, tsc = { code = 'tsc', gold = 100 } },
    leg = { need = { mp = 1, hp = 1 } }, items = { item('rvs', 'belt'), item('tsc', 'pack', { x = 0, y = 0 }) } })
  assert(f.rejuvenation[1].covers == 'hp', 'equal prices: the rejuvenation goes to healing')
end

------------------------------------------------------------------------------
-- The optional-spend guard and the floor.
------------------------------------------------------------------------------
do
  -- Leg 2 mp and 2 hp, fallback 1 scroll, nothing held: M = 2x60 + 2x30 + 100 = 280.
  local s = snap{ cash = cash(200, 100), leg = { need = { mp = 2, hp = 2 } } }
  local f = economy.floor(s)
  assert(f.M == 280 and f.R == 280, 'floor ' .. f.M)
  local x = economy.x(s)
  assert(x == 20)
  local g = economy.can_spend(s, 150, 'staff')
  assert(not g.ok and has(g.causes, 'of the reserve'), 'optional spending cannot use the reserve')
  assert(economy.can_spend(s, 20, 'staff').ok and g.spendable == 20)
  -- Held stock outside the requirement does not cancel it: extra healing is no mana.
  local t = snap{ cash = cash(300), leg = { need = { mp = 2 } }, items = { item('hp1', 'belt'), item('hp1', 'belt'), item('hp1', 'belt'), item('hp1', 'belt') } }
  assert(economy.floor(t).M == 220, 'four healing potions leave two mana and the scroll uncovered')
  assert(not economy.can_spend(snap{ cash = cash(300, 0, 'stale') }, 1).ok, 'no spending on a stale balance')
  local far = snap{ cash = cash(5000), vendor = { reachable = false } }
  assert(economy.floor(far).M == math.huge and economy.x(far) == nil, 'no executable vendor: no finite obligation')
  assert(not economy.can_spend(far, 1).ok, 'no finite obligation, no optional spending')
  assert(not economy.can_spend(snap{ cash = cash(300), pending = { { op = 'buy', code = 'mp1', cost = 250 } } }, 100).ok,
    'a pending debit counts against the guard')
end

------------------------------------------------------------------------------
-- An unaffordable opening yields the executable fallback, never an empty decision.
------------------------------------------------------------------------------
do
  local legs = {
    { name = 'den', leg = { need = { mp = 4 } }, fallback = { need = { tsc = 1 }, executable = true }, seconds = 300 },
    { name = 'den-light', leg = { need = { mp = 2 } }, fallback = { need = { tsc = 1 }, executable = true }, seconds = 360 },
  }
  local d = economy.depart(snap{ cash = cash(0), bootstrap = { earn = { executable = true, limit_s = 240 } } }, legs)
  assert(not d.ok and d.chosen == 'earn', 'no funded departure: the bounded earning loop')
  assert(#d.alternatives == 4 and d.alternatives[3].predicted.until_certified == 'den-light')
  d = economy.depart(snap{ cash = cash(0) }, legs)
  assert(d.chosen == 'recover', 'and with no earning option, a new game')
  d = economy.depart(snap{ items = { item('mp1', 'belt'), item('mp1', 'belt'), item('tsc', 'pack', { x = 0, y = 0 }) } }, legs)
  assert(d.ok and d.chosen == 'den-light', 'the funded leg is taken when one certifies')
end

------------------------------------------------------------------------------
-- One stock target: the shop and the ground give the same answer.
------------------------------------------------------------------------------
do
  local base = { base = { hp = 4, mp = 2, tsc = 1 }, extra = { per = 1000, step = 2, cap = 10, kinds = { 'hp', 'mp' } }, basis = 600 }
  local held = { item('mp1', 'belt'), item('mp1', 'belt'), item('tsc', 'pack', { x = 0, y = 0 }),
    item('hp1', 'belt'), item('hp1', 'belt'), item('hp1', 'belt') }
  local s = snap{ cash = cash(600), policy = base, items = held, belt = { free = { hp = 1, mp = 0, rv = 0 } } }
  assert(economy.target(s).want.hp == 4, 'base 4, and 600 gold adds nothing')
  assert(economy.short(s, 'hp') == 1 and economy.target(s).basket.hp == 1, 'the shop buys one healing potion')
  local offer = { id = 9, code = 'hp1', detour_s = 0.5, request_s = 0.04 }
  local p = economy.pickup(s, offer, value)
  assert(p.chosen == 'take' and p.alternatives[1].predicted.belt, 'the ground hp1 fills the same shortfall: ' .. economy.format(p))
  -- Picked up: neither owner wants more.
  local after = {}
  for i, v in ipairs(held) do after[i] = v end
  after[#after + 1] = item('hp1', 'belt')
  local t = snap{ cash = cash(600), policy = base, items = after, belt = { free = { hp = 0, mp = 0, rv = 0 } } }
  assert(economy.short(t, 'hp') == 0 and economy.target(t).basket.hp == 0)
  p = economy.pickup(t, offer, value)
  assert(p.chosen == 'leave' and has(p.alternatives[1].causes, 'target is met'))
  -- The basis adds two of each per thousand: 2000 gold makes the target 8.
  local rich = snap{ cash = cash(2000), policy = { base = base.base, extra = base.extra, basis = 2000 }, items = held }
  assert(economy.target(rich).want.hp == 8 and economy.target(rich).want.mp == 6)
end

------------------------------------------------------------------------------
-- Honest means: actual quantities and the scroll that will be bought.
------------------------------------------------------------------------------
do
  -- Five keys of a stack of twelve quote 110 at their count: they count 110, not a full stack's 264.
  local keys = item('key', 'pack', { x = 3, y = 0, quantity = 5, max_stack = 12, sale = 110, sell = true })
  local m = economy.means(snap{ cash = cash(147), items = { keys } })
  assert(m.sale == 110 and m.scroll == 100 and m.total == 157, 'means ' .. m.total)
  assert(m.doses == 2, 'two mana doses within 157 gold after the scroll')
  m = economy.means(snap{ cash = cash(147), items = { keys, item('tsc', 'pack', { x = 0, y = 0 }) } })
  assert(m.scroll == 0 and m.total == 257 and m.doses == 4, 'a held scroll is not bought again')
  -- Protected, reserved and non-sale items fetch nothing.
  m = economy.means(snap{ cash = cash(0), items = { item('wnd', 'pack', { x = 0, y = 0, h = 2, sale = 300, sell = true, protected = true }),
    item('sst', 'pack', { x = 1, y = 0, h = 3, sale = 300, sell = false }), item('tsc', 'pack', { x = 2, y = 0 }) } })
  assert(m.sale == 0)
  assert(economy.means(snap{ cash = cash(0, 0, 'stale') }) == nil)
end

------------------------------------------------------------------------------
-- The pack as the real 10 x 4 grid.
------------------------------------------------------------------------------
local function filler(skip)
  -- Columns of 1 x 3 under row 0 (30 cells), and row 0 filled except the cells in `skip`.
  local items = {}
  for x = 0, 9 do items[#items + 1] = item('jav', 'pack', { x = x, y = 1, h = 3 }) end
  for x = 0, 9 do
    if not skip[x] then items[#items + 1] = item('gem', 'pack', { x = x, y = 0 }) end
  end
  return items
end
do
  local s = snap{ items = filler({ [0] = true, [2] = true, [4] = true, [6] = true }) }
  local place, free = economy.fit(s, 1, 1)
  assert(free == 4 and place.x == 0 and place.y == 0)
  assert(economy.fit(s, 2, 1) == nil, 'four free cells, no two side by side')
  assert(economy.fit(s, 1, 2) == nil, 'and none above another')
  local open = snap{ items = { item('sst', 'pack', { x = 0, y = 0, h = 3 }) } }
  local p = economy.fit(open, 2, 4)
  assert(p and p.x == 1 and p.y == 0)
  assert(economy.fit(open, 10, 4) == nil)
end

------------------------------------------------------------------------------
-- The pickup comparison: a free cell that would stay free costs nothing.
------------------------------------------------------------------------------
do
  local held = { item('mp1', 'belt'), item('mp1', 'belt'), item('tsc', 'pack', { x = 0, y = 0 }) }
  for x = 0, 9 do held[#held + 1] = item('jav', 'pack', { x = x, y = 1, h = 3 }) end
  -- Free: nine cells of row 0. Two future cells are worth 5 and 3 s; the ninth is worth nothing.
  local s = snap{ cash = cash(300), items = held, space = { u = { 5, 3 } } }
  local loot = { id = 50, code = 'rin', w = 1, h = 1, sale = 60, detour_s = 1, request_s = 0.04 }
  local p = economy.pickup(s, loot, value)
  local take = p.alternatives[1]
  assert(take.predicted.space == 0, 'the ninth free cell would stay free: no charge')
  local gain = -value('pre_credit', 300, 360, 1200)
  near(take.predicted.gain, gain, 1e-12, 'gain is the finite difference of whole values')
  assert(p.chosen == (gain > 1.04 and 'take' or 'leave'))
  -- With two cells free the same cell costs the second's measured worth.
  local crowded = {}
  for i, v in ipairs(held) do crowded[i] = v end
  for x = 1, 7 do crowded[#crowded + 1] = item('gem', 'pack', { x = x, y = 0 }) end
  p = economy.pickup(snap{ cash = cash(300), items = crowded, space = { u = { 5, 3 } } }, loot, value)
  assert(p.alternatives[1].predicted.space == 3, 'K(2) - K(1) = u(2)')
  -- No free rectangle: nothing is swapped out.
  p = economy.pickup(snap{ cash = cash(300), items = filler({ [0] = true, [2] = true }), space = { u = {} } },
    { id = 51, code = 'wnd', w = 1, h = 2, sale = 400, detour_s = 0, request_s = 0 }, value)
  assert(p.chosen == 'leave' and has(p.alternatives[1].causes, 'swapping'), economy.format(p))
  -- No validated detour, no measured fill table, no sale appointment: unknown or no value.
  assert(economy.pickup(s, { id = 52, code = 'rin', sale = 60, request_s = 0 }, value).chosen == 'unknown')
  assert(economy.pickup(snap{ cash = cash(300), items = held }, loot, value).chosen == 'unknown')
  assert(economy.pickup(snap{ cash = cash(300), items = held, space = { u = {} }, vendor = { reachable = true, p_sale = 0 } }, loot, value).chosen == 'leave')
  -- Room the stock target needs is not given to loot.
  p = economy.pickup(snap{ cash = cash(300), items = crowded, space = { u = {} }, policy = { base = { tsc = 3 } } }, loot, value)
  assert(p.chosen == 'leave' and has(p.alternatives[1].causes, 'room the stock target needs'))
  -- A long detour at the same quote is refused.
  p = economy.pickup(s, { id = 53, code = 'rin', w = 1, h = 1, sale = 60, detour_s = 1e6, request_s = 0 }, value)
  assert(p.chosen == 'leave' and has(p.alternatives[1].causes, 'not worth the time'))
end

------------------------------------------------------------------------------
-- A discrete purchase, by the finite difference of whole values, across a knot.
------------------------------------------------------------------------------
do
  -- G 250, the scroll uncovered (M 100): x = 150, between the knots at 135 and 180.
  local s = snap{ cash = cash(250), items = { item('mp1', 'belt'), item('mp1', 'belt') } }
  assert(economy.x(s) == 150)
  local q = macro:quote{ band = 'pre_credit', x = 150, experience = 1200, obligation = 100 }
  assert(q.segment[1] == 135 and q.segment[2] == 180)
  local candidates = {
    { name = 'scroll', items = { { kind = 'tsc', units = 1, price = 100 } }, saving_s = 0 },
    { name = 'scroll+mp', items = { { kind = 'tsc', units = 1, price = 100 }, { kind = 'mp', units = 1, price = 60 } }, saving_s = 30 },
    { name = 'nothing', items = {}, saving_s = 0 },
  }
  local r = economy.baskets(s, candidates, value)
  local a = r.alternatives
  assert(a[1].feasible and a[1].predicted.liquidity_s == 0 and a[1].predicted.x_after == 150, 'required units do not move x')
  assert(not a[3].feasible and has(a[3].causes, 'leaves tsc x1 uncovered'), 'a basket must cover the requirement')
  local d = macro:difference('pre_credit', 150, 90, 1200)
  near(a[2].predicted.liquidity_s, d, 1e-12, 'whole-value difference')
  assert(math.abs(d - q.price_spend * 60) > 1, 'crossing the knot at 135 is not the local price times 60')
  assert(r.chosen == (d < 30 and 'scroll+mp' or 'scroll'), economy.format(r))
  -- More than the settled gold, or more cells than are free: infeasible.
  r = economy.baskets(s, { { name = 'all', items = { { kind = 'tsc', units = 1, price = 100 }, { kind = 'mp', units = 3, price = 60 } } } }, value)
  assert(not r.ok and has(r.alternatives[1].causes, 'costs 280 of 250'))
end

------------------------------------------------------------------------------
-- The artifact through the native scorer against an independent reference.
------------------------------------------------------------------------------
local LEVELS = { 0, 500, 1500, 3750, 7875, 14175, 22680, 32886, 44396, 57715, 72144, 90180 } -- Experience.txt
for i, v in ipairs(LEVELS) do assert(W.levels[i] == v, 'level thresholds are Experience.txt\'s') end
local function interp(b, x)
  -- The chord of A S exp(-x/S) between the knots around x, written here from the curve's form.
  local k = b.knots
  for i = 1, #k - 1 do
    if x >= k[i] and x <= k[i + 1] then
      local v0, v1 = b.A * b.S * math.exp(-k[i] / b.S), b.A * b.S * math.exp(-k[i + 1] / b.S)
      return v0 + (v1 - v0) * (x - k[i]) / (k[i + 1] - k[i])
    end
  end
  error('x outside the knots')
end
local function progress(xp)
  local t = 0
  for L = 1, 11 do
    local lo, hi = math.max(xp, LEVELS[L]), LEVELS[L + 1]
    if hi > lo then t = t + W.seconds_per_xp[L].median * (hi - lo) end
  end
  return t
end
local worst, checks = 0, 0
local function compare(band, x, xp)
  local got = assert(macro:value(band, x, xp))
  local want = interp(W.bands[band], x) + progress(xp)
  local err = math.abs(got - want)
  assert(err <= 1e-9 * math.max(1, math.abs(want)), string.format('%s x=%.17g xp=%d: %.17g against %.17g', band, x, xp, got, want))
  worst, checks = math.max(worst, err), checks + 1
end
local seed = 20261123
local function random()
  seed = (seed * 1103515245 + 12345) % 2147483648
  return seed / 2147483648
end
for band, b in pairs(W.bands) do
  -- A from its anchor, recomputed: c = A S exp(-x/S) (1 - exp(-g/S)).
  local a = b.anchor
  near(b.A, a.c / (b.S * math.exp(-a.x / b.S) * (1 - math.exp(-a.g / b.S))), 1e-12, band .. ' A')
  assert(b.provisional == true, 'every band rests on the Den scenario')
  near(macro:difference(band, a.x, a.x + a.g, 1200), -a.c, 1e-9, band .. ' anchor reproduced')
  assert(b.lo == b.knots[1] and b.hi == b.knots[#b.knots] and b.lo == -b.S and b.hi == 4 * b.S)
  local xs = { b.lo, b.hi }
  for _, k in ipairs(b.knots) do
    xs[#xs + 1] = k
    if k - 0.5 >= b.lo then xs[#xs + 1] = k - 0.5 end
    if k + 0.5 <= b.hi then xs[#xs + 1] = k + 0.5 end
  end
  for _ = 1, 40 do xs[#xs + 1] = b.lo + (b.hi - b.lo) * random() end
  local xps = { 0, 90179 }
  for L = 2, 11 do xps[#xps + 1] = LEVELS[L]; xps[#xps + 1] = LEVELS[L] - 1; xps[#xps + 1] = LEVELS[L] + 1 end
  for _ = 1, 10 do xps[#xps + 1] = math.floor(90180 * random()) end
  for _, x in ipairs(xs) do for _, xp in ipairs(xps) do compare(band, x, xp) end end
  -- The price is the slope within each segment, the left one at a knot for spending.
  for i = 1, #b.knots - 1 do
    local k0, k1 = b.knots[i], b.knots[i + 1]
    local slope = -(interp(b, k1) - interp(b, k0)) / (k1 - k0)
    local q = assert(macro:quote{ band = band, x = (k0 + k1) / 2, experience = 5000, obligation = 0 })
    near(q.price, slope, 1e-9, band .. ' price in segment ' .. i)
    near(q.price_spend, slope, 1e-9, band .. ' price both ways inside a segment')
    if i > 1 then
      local at = assert(macro:quote{ band = band, x = k0, experience = 5000, obligation = 0 })
      near(at.price, slope, 1e-9, band .. ' right slope at a knot')
      near(at.price_spend, -(interp(b, k0) - interp(b, b.knots[i - 1])) / (k0 - b.knots[i - 1]), 1e-9, band .. ' left slope at a knot')
    end
    assert(slope > 0, 'gold has a positive price everywhere on the support')
    if i > 1 then assert(slope < -(interp(b, k0) - interp(b, b.knots[i - 1])) / (k0 - b.knots[i - 1]), 'convex: the price falls') end
  end
  -- The going seconds per experience at each level.
  for L = 1, 11 do
    local q = assert(macro:quote{ band = band, x = 0, experience = math.floor((LEVELS[L] + LEVELS[L + 1]) / 2), obligation = 0 })
    assert(q.level == L)
    near(q.seconds_per_xp, W.seconds_per_xp[L].median, 1e-9, 'seconds per experience at level ' .. L)
  end
end

-- Weights inside the scorer's limits, names for every unit.
assert(#W.b1 <= 64 and #W.features <= 64 and #W.units == #W.b1)
for _, t in ipairs({ W.w1, W.b1, W.w2 }) do for _, v in ipairs(t) do assert(math.abs(v) <= 1000) end end

------------------------------------------------------------------------------
-- Residuals: zero is the artifact bit for bit; a floor shift translates; a price scale scales.
------------------------------------------------------------------------------
do
  assert(macro_lib.apply(W, nil) == W and macro_lib.apply(W, '') == W)
  assert(macro_lib.apply(W, 'floor_pre_credit=0,price_from_8=0') == W, 'zeros are the artifact itself')
  local zero = residual.extend(W, {})
  local m0 = policy.compile(W)
  local m1 = policy.compile(zero)
  local rows = {}
  for r = 1, 64 do
    local band = ({ 'pre_credit', 'credit_to_8', 'from_8' })[r % 3 + 1]
    local b = W.bands[band]
    rows[r] = assert(macro:encode(band, b.lo + (b.hi - b.lo) * random(), math.floor(90179 * random())))
  end
  local _, s0 = policy.rank(m0, rows)
  local _, s1 = policy.rank(m1, rows)
  for r = 1, #rows do assert(s0[r] == s1[r], 'a zero residual is the programmed score exactly') end
  local shifted = macro_lib.new(nil, 'floor_pre_credit=40')
  assert(shifted.version == 'macro-v0+floor_pre_credit=40')
  for _, x in ipairs({ -400, -100, 0, 175, 500, 1500 }) do
    near(assert(shifted:value('pre_credit', x, 3000)), assert(macro:value('pre_credit', x - 40, 3000)), 1e-9, 'translation at ' .. x)
    near(assert(shifted:value('from_8', x, 3000)), assert(macro:value('from_8', x, 3000)), 1e-12, 'other bands unmoved')
  end
  local scaled = macro_lib.new(nil, 'price_credit_to_8=0.2')
  for _, x in ipairs({ -500, -180, 0, 300, 2000 }) do
    local t = progress(4000)
    near(assert(scaled:value('credit_to_8', x, 4000)) - t, 1.2 * (assert(macro:value('credit_to_8', x, 4000)) - t), 1e-9, 'scale at ' .. x)
  end
  assert(not pcall(macro_lib.new, nil, 'floor_pre_credit=1000'), 'a shift beyond its bound is refused')
  assert(not pcall(macro_lib.new, nil, 'price_pre_credit=0.6'), 'a scale beyond its bound is refused')
  assert(not pcall(macro_lib.new, nil, 'exposure=1'), 'an unknown direction is refused')
end

------------------------------------------------------------------------------
-- Refusals: masks and out-of-range inputs are refused, never clamped.
------------------------------------------------------------------------------
do
  local b = W.bands.pre_credit
  local function refused(state, code)
    local q, why, c = macro:quote(state)
    assert(q == nil and type(why) == 'string', 'refused: ' .. tostring(why))
    if code then assert(c == code, string.format('code %s, wanted %s (%s)', tostring(c), code, why)) end
  end
  refused({ band = 'pre_credit', x = 0, experience = 100 }, 'obligation')
  refused({ band = 'pre_credit', x = 0, experience = 100, obligation = math.huge }, 'obligation')
  refused({ band = 'pre_credit', x = 0, experience = 100, obligation = 0 / 0 }, 'obligation')
  refused({ band = 'act2', x = 0, experience = 100, obligation = 0 }, 'band')
  refused({ band = 'pre_credit', x = b.lo - 1, experience = 100, obligation = 0 }, 'below_support')
  refused({ band = 'pre_credit', x = b.hi + 1, experience = 100, obligation = 0 }, 'above_support')
  refused({ band = 'pre_credit', x = 0, experience = 90180, obligation = 0 }, 'goal')
  refused({ band = 'pre_credit', x = 0 / 0, experience = 100, obligation = 0 })
  refused({ band = 'pre_credit', x = 0, experience = -1, obligation = 0 })
  assert(macro:value('pre_credit', b.hi + 1, 0) == nil)
  assert(macro:difference('pre_credit', 0, b.hi + 1, 0) == nil)
  local good = { cash = 0.5, experience = 0.1, pre_credit = 1, credit_to_8 = 0, from_8 = 0 }
  assert(macro_lib.row(W, good))
  local function bad(change)
    local v = {}
    for k, x in pairs(good) do v[k] = x end
    for k, x in pairs(change) do v[k] = x end
    if change.drop then v[change.drop], v.drop = nil, nil end
    assert(macro_lib.row(W, v) == nil)
  end
  bad{ cash = 1.5 }
  bad{ experience = -0.01 }
  bad{ from_8 = 0 / 0 }
  bad{ drop = 'pre_credit' }
  bad{ stance = 1 }
end

print(string.format('pilot economy regressions passed (%s scorer; %d reference comparisons, largest error %.3g s)',
  native and 'native' or 'reference', checks, worst))
