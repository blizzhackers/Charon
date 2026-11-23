-- The economy module and macro network v0.1 (scripts/pilot/ECONOMY.md): the receipt ledger,
-- the hard certificates on a proved obligation, allocation of every unit once, the one stock
-- target, honest means, the pack as geometry, the pickup, basket and departure decisions, the
-- binding-shaped capture; and the artifact through the native scorer against independently
-- expressed references. The regressions e1-sol-1 asked for are marked `R:`.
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
local quoter = macro:quoter()

local function near(a, b, tol, what)
  tol = tol or 1e-9
  assert(type(a) == 'number' and math.abs(a - b) <= tol * math.max(1, math.abs(b)),
    string.format('%s: %s against %.17g', what or 'value', tostring(a), b))
end
local function has(list, pattern)
  for _, v in ipairs(list or {}) do if tostring(v):find(pattern, 1, true) then return true end end
  return false
end
local function copy(t)
  if type(t) ~= 'table' then return t end
  local c = {}
  for k, v in pairs(t) do c[k] = copy(v) end
  return c
end

------------------------------------------------------------------------------
-- Snapshots built by hand, on the proved contract.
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
local function cash(carried, stash, state, pending, sold)
  return { version = 'economy-cash-v1', frame = 100, state = state or 'settled', carried = carried, stash = stash or 0,
    pending = pending or {}, sold = sold or {} }
end
local function leg(need, extra)
  local l = { id = 'den', route = { proved = true }, demand = 'interim', provenance = 'incumbent opening quantities', need = need }
  for k, v in pairs(extra or {}) do l[k] = v end
  return l
end
local function fallback(need, extra)
  local f = { id = 'portal-home', kind = 'portal', proved = true, executable = true, need = need or { tsc = 1 } }
  for k, v in pairs(extra or {}) do f[k] = v end
  return f
end
local VENDOR = { id = 'akara', route = { proved = true, horizon_s = 60 }, stocked = true, band = 'pre_credit',
  p_sale = 1, p_visit = 1, p_source = 'fixture', realized = 1, trade_s = 0.1, sells = { hp = true, mp = true, tsc = true },
  remnant = { proved = true, need = {} } }
local function vendor(over)
  local v = copy(VENDOR)
  for k, x in pairs(over or {}) do v[k] = x end
  return v
end
-- NONE in an override clears the field (a nil in a table constructor would not).
local NONE = {}
local function over_into(s, over)
  for k, v in pairs(over or {}) do
    if v == NONE then s[k] = nil else s[k] = v end
  end
  return s
end
local function snap(over)
  local s = { version = 'economy-snapshot-v1',
    key = { game = 1, frame = 100, character = 'Fixture', area = 1, owner = 'opening' }, class = 'sorceress',
    level = 2, experience = 1200, den = 'uncleared', band = 'pre_credit',
    cash = cash(0), items = {}, pack = { cols = 10, rows = 4 }, belt = { free = { hp = 0, mp = 0, rv = 0 } },
    prices = { hp = { code = 'hp1', gold = 30 }, mp = { code = 'mp1', gold = 60 }, tsc = { code = 'tsc', gold = 100 },
      source = 'reference' },
    doses = DOSES, vendor = vendor(), leg = leg({ mp = 2 }), fallback = fallback(), policy = { base = {} } }
  return over_into(s, over)
end
local function offer(code, extra)
  next_id = next_id + 1
  local o = { id = next_id, code = code, w = 1, h = 1, detour = { s = 1, kind = 'measured' }, request = { s = 0.04, kind = 'measured' } }
  for k, v in pairs(extra or {}) do o[k] = v end
  return o
end
local function funded_items()
  return { item('mp1', 'belt'), item('mp1', 'belt'), item('tsc', 'pack', { x = 0, y = 0 }) }
end
local function javelins(items)
  for x = 0, 9 do items[#items + 1] = item('jav', 'pack', { x = x, y = 1, h = 3 }) end
  return items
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
  ok = economy.validate(snap{ cash = cash(10.5) })
  assert(not ok, 'fractional gold is refused')
  ok = economy.validate(snap{ leg = leg({ stamina = 1 }) })
  assert(not ok, 'a requirement outside hp, mp and tsc is refused')
  assert(not pcall(economy.certify, snap{ band = 'act2' }), 'a decision on a refused snapshot raises')
  -- R: two rows with one identifier cannot certify two doses.
  local a = item('mp1', 'belt')
  local twin = { id = a.id, code = 'mp1', location = 'belt' }
  ok, p = economy.validate(snap{ cash = cash(200), items = { a, twin, item('tsc', 'pack', { x = 0, y = 0 }) } })
  assert(not ok and has(p, 'two items have the id'), 'R: duplicate GUIDs are refused')
  assert(not pcall(economy.certify, snap{ cash = cash(200), items = { a, twin, item('tsc', 'pack', { x = 0, y = 0 }) } }),
    'R: and no certificate is given on them')
  -- Malformed rows: a price whose code is another kind, a grade with no restoration, a band the
  -- quest phase and level do not give, a sale quote without its context, a tome without charges.
  assert(not economy.validate(snap{ prices = { hp = { code = 'mp1', gold = 30 }, mp = { code = 'mp1', gold = 60 }, tsc = { code = 'tsc', gold = 100 } } }))
  assert(not economy.validate(snap{ prices = { hp = { code = 'hp1', gold = 30 }, mp = { code = 'mp9', gold = 60 }, tsc = { code = 'tsc', gold = 100 } } }))
  assert(not economy.validate(snap{ den = 'credited' }), 'pre_credit with the reward credited is refused')
  assert(not economy.validate(snap{ items = { item('key', 'pack', { x = 0, y = 0, sale = 110 }) } }))
  assert(not economy.validate(snap{ items = { item('tbk', 'pack', { x = 0, y = 0, h = 2 }) } }))
  assert(not economy.validate(snap{ cash = { carried = 0, stash = 0, state = 'settled', pending = {}, sold = {} } }),
    'cash must be a reconciled capture')
  assert(not economy.validate(snap{ fallback = fallback({}) }), 'a portal fallback must commit a scroll')
  assert(not economy.validate(snap{ callers = { { name = 'leg', kind = 'mp', units = 1 } } }))
end

------------------------------------------------------------------------------
-- R: the receipt ledger: accepted purchase, no answer, refusal, item before gold, gold before
-- item, an agreed combined balance, stale timeout, conflict, a pending sale.
------------------------------------------------------------------------------
do
  local function G(c) return economy.settled(snap{ cash = c }) end
  local L0, c0 = economy.reconcile(nil, { frame = 100, stats = { carried = 200, stash = 0 } })
  assert(c0.state == 'settled' and G(c0) == 200)
  -- Accepted purchase: sent, answered, then the stats and the item agree.
  local L1, c1 = economy.reconcile(L0, { frame = 101, stats = { carried = 200, stash = 0 },
    sent = { { id = 'b1', op = 'buy', quote = 60, item = 902, code = 'mp1' } } })
  assert(c1.state == 'pending' and G(c1) == 140 and not c1.pending[1].embedded, 'R: a sent purchase is debited at its quote')
  assert(L0.order[1] == nil and #L0.order == 0, 'reconcile does not change its input')
  local L2, c2 = economy.reconcile(L1, { frame = 102, stats = { carried = 200, stash = 0 },
    answers = { { sequence = 2, operation = 4, gold = 140, item = 950 } } })
  assert(c2.state == 'answered' and G(c2) == 140 and c2.pending[1].embedded, 'R: the answer stands, debited once')
  -- Gold before item: the stats agree, the item has not arrived: cash is settled into the base,
  -- the transaction stays open, and no departure certifies.
  local L3, c3 = economy.reconcile(L2, { frame = 103, stats = { carried = 140, stash = 0 }, present = {} })
  assert(c3.state == 'answered' and #c3.pending == 1 and G(c3) == 140, 'R: gold before item keeps the trade open')
  local s3 = snap{ cash = c3, items = funded_items() }
  assert(not economy.certify(s3).ok and has(economy.certify(s3).causes, 'pending commitment'))
  local _, c4 = economy.reconcile(L3, { frame = 104, stats = { carried = 140, stash = 0 }, present = { [950] = true } })
  assert(c4.state == 'settled' and #c4.pending == 0 and G(c4) == 140, 'R: item and gold agree: retired')
  -- Item before gold: the item is there at the answer, the stats lag it.
  local _, d2 = economy.reconcile(L1, { frame = 102, stats = { carried = 200, stash = 0 }, present = { [950] = true },
    answers = { { sequence = 2, operation = 4, gold = 140, item = 950 } } })
  assert(d2.state == 'answered' and G(d2) == 140, 'R: item before gold: the answer, not the stale stats, nor a double debit')
  -- No answer: stale after the answer window, and no quote or spending on it.
  local _, n1 = economy.reconcile(L1, { frame = 101 + economy.ANSWER_FRAMES + 1, stats = { carried = 200, stash = 0 } })
  assert(n1.state == 'stale' and G(n1) == nil and n1.why:find('no answer', 1, true), 'R: no answer goes stale')
  assert(not economy.can_spend(snap{ cash = n1, items = funded_items() }, 1).ok)
  -- Refusal: the request is retired with no debit.
  local _, r1 = economy.reconcile(L1, { frame = 102, stats = { carried = 200, stash = 0 },
    answers = { { sequence = 2, operation = 0, result = 12 } } })
  assert(r1.state == 'settled' and #r1.pending == 0 and G(r1) == 200, 'R: a refusal debits nothing')
  -- An agreed combined balance: a purchase that draws on the stash.
  local S0 = economy.reconcile(nil, { frame = 100, stats = { carried = 50, stash = 200 } })
  local S1 = economy.reconcile(S0, { frame = 101, stats = { carried = 50, stash = 200 }, sent = { { id = 'b2', op = 'buy', quote = 100, item = 901 } } })
  local S2, s2 = economy.reconcile(S1, { frame = 102, stats = { carried = 50, stash = 200 }, answers = { { operation = 4, gold = 0, item = 960 } } })
  assert(s2.carried == 0 and s2.stash == 150 and G(s2) == 150, 'the answer and the stash give the combined balance')
  local _, s3c = economy.reconcile(S2, { frame = 106, stats = { carried = 0, stash = 150 }, present = { [960] = true } })
  assert(s3c.state == 'settled' and G(s3c) == 150)
  -- Stale timeout: the stats never come to agree with the answer.
  local _, t1 = economy.reconcile(L2, { frame = 102 + economy.SYNC_FRAMES + 1, stats = { carried = 200, stash = 0 }, present = { [950] = true } })
  assert(t1.state == 'stale' and t1.why:find('disagree', 1, true), 'R: stats that disagree past the sync window are stale')
  -- Conflict: an answer that cannot follow the request.
  local _, k1 = economy.reconcile(L1, { frame = 102, stats = { carried = 200, stash = 0 }, answers = { { operation = 4, gold = 300, item = 950 } } })
  assert(k1.state == 'stale', 'conflicting evidence fails closed')
  local _, k2 = economy.reconcile(L0, { frame = 101, stats = { carried = 200, stash = 0 }, answers = { { operation = 3, gold = 260 } } })
  assert(k2.state == 'stale', 'an answer with no request fails closed')
  -- Abandoned by the owner: stale for a sync window, then the stats are the balance again.
  local A1, a1 = economy.reconcile(L1, { frame = 140, stats = { carried = 200, stash = 0 }, abandon = { 'b1' } })
  assert(a1.state == 'stale')
  local _, a2 = economy.reconcile(A1, { frame = 140 + economy.SYNC_FRAMES, stats = { carried = 200, stash = 0 } })
  assert(a2.state == 'settled' and G(a2) == 200)
  -- A pending sale: the item is excluded while the inventory still shows it, and the realized
  -- payment is what the answer says.
  local P1, p1 = economy.reconcile(L0, { frame = 101, stats = { carried = 200, stash = 0 }, present = { [16] = true },
    sent = { { id = 's1', op = 'sell', quote = 110, item = 16 } } })
  assert(p1.state == 'pending' and p1.sold[1] == 16 and G(p1) == 200, 'R: a pending sale is no money')
  local P2, p2 = economy.reconcile(P1, { frame = 102, stats = { carried = 200, stash = 0 }, present = {},
    answers = { { operation = 3, gold = 300 } } })
  assert(p2.state == 'answered' and G(p2) == 300 and P2.txns.s1.realized == 100, 'the vendor may pay less than the quote')
  local _, p3 = economy.reconcile(P2, { frame = 110, stats = { carried = 300, stash = 0 }, present = {} })
  assert(p3.state == 'settled' and #p3.sold == 0)
end

------------------------------------------------------------------------------
-- The funded-departure certificate, on a proved obligation.
------------------------------------------------------------------------------
do
  local function funded(over)
    return over_into(snap{ cash = cash(200), items = funded_items() }, over)
  end
  local c = economy.certify(funded())
  assert(c.ok and #c.causes == 0, 'held stock for the leg and its fallback certifies: ' .. economy.format(c))
  assert(economy.format(c):find('economy: certify -> depart', 1, true), 'the record names its decision')
  assert(economy.format(c):find('economy-v1', 1, true) and economy.format(c):find('opening', 1, true), 'and its version and owner')
  c = economy.certify(funded{ cash = cash(200, 0, 'stale') })
  assert(not c.ok and has(c.causes, 'stale balance'))
  c = economy.certify(funded{ cash = cash(200, 0, 'pending', { { id = 's', op = 'sell', quote = 400, item = 9, embedded = false } }, { 9 }) })
  assert(not c.ok and has(c.causes, 'pending commitment'))
  c = economy.certify(snap{ cash = cash(5000), items = { item('mp1', 'belt'), item('mp1', 'belt') } })
  assert(not c.ok and has(c.causes, 'missing tsc x1'), 'no return scroll, no departure, whatever the gold')
  c = economy.certify(snap{ items = { item('mp1', 'belt'), item('mp1', 'belt'), item('tbk', 'pack', { x = 0, y = 0, h = 2, quantity = 3, max_stack = 20 }) } })
  assert(c.ok, 'a tome of town portal with charges covers the fallback')
  c = economy.certify(snap{ items = { item('mp1', 'belt'), item('mp1', 'belt'), item('tbk', 'pack', { x = 0, y = 0, h = 2, quantity = 0, max_stack = 20 }) } })
  assert(not c.ok and has(c.causes, 'missing tsc x1'), 'an empty tome is no scroll')
  c = economy.certify(snap{ items = { item('mp1', 'belt'), item('mp1', 'belt', { reserved = true }), item('tsc', 'pack', { x = 0, y = 0 }) } })
  assert(not c.ok and has(c.causes, 'missing mp x1'), 'a reserved last dose is not stock')
  c = economy.certify(snap{ items = { item('mp1', 'belt'), item('mp1', 'belt'), item('tsc', 'pack', { x = 0, y = 0, committed = true }) } })
  assert(not c.ok and has(c.causes, 'missing tsc x1'), 'a scroll committed to an action in flight is no spare')
  c = economy.certify(snap{ items = { item('mp2', 'belt'), item('tsc', 'pack', { x = 0, y = 0 }) } })
  assert(c.ok, 'one Light Mana Potion restores two minor doses')
  c = economy.certify(snap{ items = { item('mp1', 'belt'), item('mp1', 'cursor'), item('tsc', 'pack', { x = 0, y = 0 }) } })
  assert(not c.ok)
  c = economy.certify(funded{ fallback = fallback(nil, { executable = false }) })
  assert(not c.ok and has(c.causes, 'no checked fallback'))
  -- R: an absent leg or fallback is an unknown obligation, not a proved zero.
  c = economy.certify(funded{ leg = NONE, fallback = NONE })
  assert(not c.ok and has(c.causes, 'no leg') and has(c.causes, 'no fallback'))
  assert(economy.floor(funded{ leg = NONE, fallback = NONE }).M == nil, 'R: no M for an unknown obligation')
  c = economy.certify(funded{ vendor = vendor{ stocked = false } })
  assert(not c.ok and has(c.causes, 'stocked'))
  c = economy.certify(funded{ leg = leg({ mp = 2 }, { route = { proved = false } }) })
  assert(not c.ok and has(c.causes, 'route is not proved'))
end

------------------------------------------------------------------------------
-- The optional-spend guard and the floor.
------------------------------------------------------------------------------
do
  local s = snap{ cash = cash(200, 100), leg = leg({ mp = 2, hp = 2 }) }
  local f = economy.floor(s)
  assert(f.status == 'proved' and f.M == 280 and f.R == 280, 'floor ' .. tostring(f.M))
  assert(economy.x(s) == 20)
  local g = economy.can_spend(s, 150, 'staff')
  assert(not g.ok and has(g.causes, 'of the reserve'), 'optional spending cannot use the reserve')
  assert(economy.can_spend(s, 20, 'staff').ok and g.spendable == 20)
  local t = snap{ cash = cash(300), items = { item('hp1', 'belt'), item('hp1', 'belt'), item('hp1', 'belt'), item('hp1', 'belt') } }
  assert(economy.floor(t).M == 220, 'four healing potions leave two mana and the scroll uncovered')
  assert(not economy.can_spend(snap{ cash = cash(300, 0, 'stale') }, 1).ok, 'no spending on a stale balance')
  -- R: no leg and no fallback: before, M was 0 and all 250 gold was spendable.
  local none = snap{ cash = cash(250), leg = NONE, fallback = NONE }
  local n = economy.can_spend(none, 250, 'staff')
  assert(not n.ok and n.spendable == 0 and has(n.causes, 'obligation unknown'), 'R: an unknown obligation approves nothing')
  -- R: physically stocked, no reachable vendor: no x, no spending.
  local far = snap{ cash = cash(5000), items = funded_items(), vendor = vendor{ route = { proved = false } } }
  assert(economy.x(far) == nil and not economy.can_spend(far, 1).ok, 'R: no executable vendor, no quote')
  assert(not economy.can_spend(snap{ cash = cash(300, 0, 'pending', { { id = 'b', op = 'buy', quote = 250, embedded = false } }) }, 100).ok,
    'a pending debit counts against the guard')
  -- R: a string cost is refused before any arithmetic or formatting.
  local ok, r = pcall(economy.can_spend, s, '20', 'staff')
  assert(ok and not r.ok and has(r.causes, 'not a nonnegative number'), 'R: a string cost is refused, not raised')
  assert(economy.format(r):find('cost=20', 1, true))
  ok, r = pcall(economy.can_spend, s, 'twenty', 'staff')
  assert(ok and not r.ok and pcall(economy.format, r), 'R: a non-numeric cost is refused and logged, not raised')
  assert(not economy.can_spend(s, -5).ok and not economy.can_spend(s, 0 / 0).ok)
end

------------------------------------------------------------------------------
-- Allocation: every physical unit once, across obligations and callers.
------------------------------------------------------------------------------
do
  -- Rejuvenations cover one unit each, the dearer replacement first (mana at 60 over healing at 30).
  local f = economy.floor(snap{ leg = leg({ mp = 1, hp = 1 }), items = { item('rvs', 'belt'), item('tsc', 'pack', { x = 0, y = 0 }) } })
  assert(f.uncovered.mp == 0 and f.uncovered.hp == 1 and f.rejuvenation[1].covers == 'mp' and f.rejuvenation[1].grade == 'mp1')
  f = economy.floor(snap{ prices = { hp = { code = 'hp1', gold = 60 }, mp = { code = 'mp1', gold = 60 }, tsc = { code = 'tsc', gold = 100 } },
    leg = leg({ mp = 1, hp = 1 }), items = { item('rvs', 'belt'), item('tsc', 'pack', { x = 0, y = 0 }) } })
  assert(f.rejuvenation[1].covers == 'hp', 'equal prices: the rejuvenation goes to healing')
  -- R: a rejuvenation the floor assigned to healing is not counted as mana in means.
  local s = snap{ cash = cash(0), leg = leg({ hp = 1 }), items = { item('rvs', 'belt'), item('tsc', 'pack', { x = 0, y = 0 }) } }
  local m = economy.means(s)
  assert(m.held == 0 and m.doses == 0, 'R: the rejuvenation went to healing: no mana held (' .. m.held .. ')')
  -- One unit per claim: a large potion covers several nominal doses of one claim and is not
  -- shared with another; smaller potions go first.
  local a = economy.allocate(snap{ leg = leg({ mp = 1 }), fallback = fallback({ tsc = 1, mp = 1 }),
    items = { item('mp3', 'belt'), item('mp1', 'belt'), item('tsc', 'pack', { x = 0, y = 0 }) } })
  assert(#a.claims.leg.assigned == 1 and a.claims.leg.uncovered.mp == 0 and a.claims.fallback.uncovered.mp == 0)
  local seen = {}
  for ref, owner in pairs(a.owner) do assert(not seen[ref], ref); seen[ref] = owner end
  -- R: a level/flag transition consumes the last dose at most once. Before the Den's credit one
  -- mana potion is the leg's, and the elite reserve gets nothing beside it; at the credit frame
  -- the upkeep drink has reserved it, and no claim holds it.
  local last = item('mp1', 'belt')
  local before = snap{ den = 'pending', items = { last, item('tsc', 'pack', { x = 0, y = 0 }) }, leg = leg({ mp = 1 }),
    callers = { { name = 'elite_reserve', kind = 'mp', units = 1 } } }
  local b = economy.allocate(before)
  local holders = 0
  for name, claim in pairs(b.claims) do for _, ref in ipairs(claim.assigned) do if ref == tostring(last.id) then holders = holders + 1 end end end
  assert(holders == 1 and b.owner[tostring(last.id)] == 'leg' and b.claims.elite_reserve.uncovered.mp == 1, 'R: one holder before')
  local drunk = copy(last); drunk.reserved = true
  local after = snap{ den = 'credited', band = 'credit_to_8', key = { game = 1, frame = 101, character = 'Fixture', area = 1, owner = 'upkeep' },
    items = { drunk, item('tsc', 'pack', { x = 0, y = 0 }) }, leg = leg({ mp = 1 }), callers = { { name = 'elite_reserve', kind = 'mp', units = 1 } },
    vendor = vendor{ band = 'credit_to_8' } }
  local c = economy.allocate(after)
  assert(c.owner[tostring(last.id)] == nil and c.claims.leg.uncovered.mp == 1 and c.claims.elite_reserve.uncovered.mp == 1,
    'R: none after: the drink owns it')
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
  local p = economy.pickup(s, offer('hp1'), quoter)
  assert(p.chosen == 'take' and p.alternatives[1].predicted.belt, 'the ground hp1 fills the same shortfall: ' .. economy.format(p))
  local after = {}
  for i, v in ipairs(held) do after[i] = v end
  after[#after + 1] = item('hp1', 'belt')
  local t = snap{ cash = cash(600), policy = base, items = after, belt = { free = { hp = 0, mp = 0, rv = 0 } } }
  assert(economy.short(t, 'hp') == 0 and economy.target(t).basket.hp == 0)
  p = economy.pickup(t, offer('hp1'), quoter)
  assert(p.chosen == 'leave' and has(p.alternatives[1].causes, 'target is met'))
  local rich = snap{ cash = cash(2000), policy = { base = base.base, extra = base.extra, basis = 2000 }, items = held }
  assert(economy.target(rich).want.hp == 8 and economy.target(rich).want.mp == 6)
  -- R: a target of zero, two nominal mana doses required and one Light Mana Potion held needs no
  -- new mandatory potion (the count of potions and the count of doses are not compared).
  local z = snap{ items = { item('mp2', 'belt'), item('tsc', 'pack', { x = 0, y = 0 }) } }
  local zt = economy.target(z)
  assert(zt.basket.mp == 0 and zt.mandatory.mp == 0, 'R: one mp2 covers two nominal doses (basket ' .. zt.basket.mp .. ')')
  -- With the obligation unknown the mandatory units are unknown; the policy deficit stays.
  local u = economy.target(snap{ leg = NONE, policy = { base = { mp = 3 } } })
  assert(u.mandatory == nil and u.status == 'unknown' and u.basket.mp == 3)
end

------------------------------------------------------------------------------
-- Honest means: exact quotes at actual quantities, the scroll, pending sales.
------------------------------------------------------------------------------
do
  local keys = item('key', 'pack', { x = 3, y = 0, quantity = 5, max_stack = 12, sale = { gold = 110, context = 'akara@100' }, sell = true })
  local m = economy.means(snap{ cash = cash(147), items = { keys } })
  assert(m.sale == 110 and m.scroll == 100 and m.total == 157, 'means ' .. m.total)
  assert(m.doses == 2, 'two mana doses within 157 gold after the scroll')
  m = economy.means(snap{ cash = cash(147), items = { keys, item('tsc', 'pack', { x = 0, y = 0 }) } })
  assert(m.scroll == 0 and m.total == 257 and m.doses == 4, 'a held scroll is not bought again')
  m = economy.means(snap{ cash = cash(0), items = { item('wnd', 'pack', { x = 0, y = 0, h = 2, sale = { gold = 300, context = 'q' }, sell = true, protected = true }),
    item('sst', 'pack', { x = 1, y = 0, h = 3, sale = { gold = 300, context = 'q' }, sell = false }), item('tsc', 'pack', { x = 2, y = 0 }) } })
  assert(m.sale == 0)
  assert(economy.means(snap{ cash = cash(0, 0, 'stale') }) == nil)
  -- R: an item being sold is excluded though the inventory still shows it.
  m = economy.means(snap{ cash = cash(147, 0, 'pending', { { id = 's', op = 'sell', quote = 110, item = keys.id, embedded = false } }, { keys.id }),
    items = { keys } })
  assert(m.sale == 0, 'R: a pending-sold item fetches nothing twice')
  -- T1's physical count: held mana potions and rejuvenations, apart from what is affordable.
  m = economy.means(snap{ cash = cash(60), leg = NONE, items = { item('mp1', 'belt'), item('rvs', 'belt'), item('tsc', 'pack', { x = 0, y = 0 }) } })
  assert(m.held == 2 and m.affordable == 1 and m.contract == 'unknown')
end

------------------------------------------------------------------------------
-- The pack as the real 10 x 4 grid.
------------------------------------------------------------------------------
local function filler(skip)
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
-- The pickup comparison.
------------------------------------------------------------------------------
do
  local held = javelins(funded_items())
  -- Free: nine cells of row 0. Two future cells are worth 5 and 3 s; the ninth is worth nothing.
  local s = snap{ cash = cash(300), items = held, space = { u = { 5, 3 } } }
  local loot = offer('rin', { sale = { gold = 60, context = 'akara@100' } })
  local p = economy.pickup(s, loot, quoter)
  local take = p.alternatives[1]
  assert(take.predicted.space == 0, 'the ninth free cell would stay free: no charge')
  local gain = -macro:difference('pre_credit', 300, 360, 1200)
  near(take.predicted.gain, gain, 1e-12, 'gain is the finite difference of whole values')
  assert(p.chosen == (gain > 1.04 and 'take' or 'leave'))
  assert(economy.format(p):find('subject ' .. loot.id, 1, true), 'the record names the offer GUID')
  -- R: the sale is priced at the vendor successor: there the leg's two mana potions are spent and
  -- the remnant needs two more (120 gold), so x there is 180, not the 300 of now.
  local at = economy.pickup(snap{ cash = cash(300), items = held, space = { u = { 5, 3 } },
    vendor = vendor{ remnant = { proved = true, need = { mp = 2 } } } }, loot, quoter)
  near(at.alternatives[1].predicted.gain, -macro:difference('pre_credit', 180, 240, 1200), 1e-12, 'R: priced at x at the vendor')
  assert(math.abs(at.alternatives[1].predicted.gain - gain) > 1, 'R: which differs from the price at the current x')
  -- Weighted branches: p_sale 0.5 halves the gain, the failure branch gains nothing.
  local half = economy.pickup(snap{ cash = cash(300), items = held, space = { u = { 5, 3 } }, vendor = vendor{ p_sale = 0.5 } }, loot, quoter)
  near(half.alternatives[1].predicted.gain, 0.5 * gain, 1e-12, 'p x the sale branch')
  assert(half.alternatives[1].branches[2].p == 0.5 and half.alternatives[1].branches[2].seconds == 0)
  -- With two cells free the same cell costs the second's measured worth.
  local crowded = {}
  for i, v in ipairs(held) do crowded[i] = v end
  for x = 1, 7 do crowded[#crowded + 1] = item('gem', 'pack', { x = x, y = 0 }) end
  p = economy.pickup(snap{ cash = cash(300), items = crowded, space = { u = { 5, 3 } } }, loot, quoter)
  assert(p.alternatives[1].predicted.space == 3, 'K(2) - K(1) = u(2)')
  -- R: a one-cell pick into its own reserved shortage takes no unreserved capacity, even with
  -- positive space prices.
  local short = snap{ cash = cash(300), items = crowded, space = { u = { 5, 3 } }, policy = { base = { hp = 1 } } }
  assert(economy.reserved_cells(short) == 1 and economy.unreserved(short) == 1)
  p = economy.pickup(short, offer('hp1'), quoter)
  assert(p.alternatives[1].predicted.space == 0 and p.inputs.cells == 0, 'R: filling its reserved cell costs no space: ' .. economy.format(p))
  -- No free rectangle: nothing is swapped out.
  p = economy.pickup(snap{ cash = cash(300), items = filler({ [0] = true, [2] = true }), space = { u = {} } },
    offer('wnd', { h = 2, sale = { gold = 400, context = 'q' }, detour = { s = 0, kind = 'measured' } }), quoter)
  assert(p.chosen == 'leave' and has(p.alternatives[1].causes, 'swapping'), economy.format(p))
  -- Unsupported: no measured fill table, no sale appointment, no realized fraction.
  assert(economy.pickup(snap{ cash = cash(300), items = held }, loot, quoter).chosen == 'incumbent')
  assert(economy.pickup(snap{ cash = cash(300), items = held, space = { u = {} }, vendor = vendor{ p_sale = 0 } }, loot, quoter).chosen == 'leave')
  assert(economy.pickup(snap{ cash = cash(300), items = held, space = { u = {} }, vendor = vendor{ p_source = false } }, loot, quoter).chosen == 'incumbent')
  -- Room the stock target needs is not given to loot.
  p = economy.pickup(snap{ cash = cash(300), items = crowded, space = { u = {} }, policy = { base = { tsc = 3 } } }, loot, quoter)
  assert(p.chosen == 'leave' and has(p.alternatives[1].causes, 'room the stock target needs'))
  -- A long detour at the same quote is refused.
  p = economy.pickup(s, offer('rin', { sale = { gold = 60, context = 'q' }, detour = { s = 1e6, kind = 'measured' } }), quoter)
  assert(p.chosen == 'leave' and has(p.alternatives[1].causes, 'not worth the time'))
  -- A lower bound only rejects: a cheap one leaves the decision to the incumbent.
  p = economy.pickup(s, offer('rin', { sale = { gold = 60, context = 'q' }, detour = { s = 1e6, kind = 'lower_bound' } }), quoter)
  assert(p.chosen == 'leave')
  p = economy.pickup(s, offer('rin', { sale = { gold = 600, context = 'q' }, detour = { s = 0.1, kind = 'lower_bound' } }), quoter)
  assert(p.chosen == 'incumbent' and p.disposition == 'unsupported', economy.format(p))
  -- R: a negative detour is refused before arithmetic (it bought time before), and so is an
  -- untyped one and a malformed rectangle.
  p = economy.pickup(s, offer('rin', { sale = { gold = 1, context = 'q' }, detour = { s = -1, kind = 'measured' } }), quoter)
  assert(p.chosen ~= 'take' and p.disposition == 'invalid', 'R: a -1 s detour is invalid: ' .. economy.format(p))
  p = economy.pickup(s, offer('rin', { sale = { gold = 60, context = 'q' }, detour = '1' }), quoter)
  assert(p.disposition == 'invalid')
  p = economy.pickup(s, offer('rin', { sale = { gold = 60, context = 'q' }, w = 0 }), quoter)
  assert(p.disposition == 'invalid')
  p = economy.pickup(s, offer('rin', { sale = 60 }), quoter)
  assert(p.disposition == 'invalid', 'vendor loot needs an exact quote')
  -- R: a pickup that starts below the top knot and ends beyond it is not bounded by the tail: at
  -- x = 0 a lot of 2,500 has hundreds of modeled seconds although the tail is a few.
  local tail = assert(quoter.tail('pre_credit'))
  local big = offer('rin', { sale = { gold = 2500, context = 'q' }, detour = { s = 10, kind = 'measured' } })
  p = economy.pickup(snap{ cash = cash(0), items = javelins(funded_items()), space = { u = {} } }, big, quoter)
  assert(tail.value_hi < 10 and p.chosen == 'incumbent', 'R: below the knot to beyond it: no bound, the incumbent: ' .. economy.format(p))
  -- From at or above the top knot the bound is sound, and it rejects.
  p = economy.pickup(snap{ cash = cash(tail.hi + 40), items = javelins(funded_items()), space = { u = {} } }, big, quoter)
  assert(p.chosen == 'leave' and has(p.alternatives[1].causes, 'above the support'), economy.format(p))
  -- Across a band, and on an advisory band, the incumbent decides.
  p = economy.pickup(snap{ cash = cash(300), items = held, space = { u = { 5, 3 } }, vendor = vendor{ band = 'credit_to_8' } }, loot, quoter)
  assert(p.chosen == 'incumbent' and has(p.alternatives[1].causes, 'another band'))
  local late = snap{ den = 'credited', band = 'credit_to_8', level = 2, cash = cash(300), items = held, space = { u = { 5, 3 } },
    vendor = vendor{ band = 'credit_to_8' } }
  p = economy.pickup(late, offer('rin', { sale = { gold = 600, context = 'q' } }), quoter)
  assert(p.chosen == 'incumbent' and p.disposition == 'advisory' and p.alternatives[1].predicted.gain > 0, economy.format(p))
  -- The goal proved: nothing is quoted.
  p = economy.pickup(snap{ den = 'credited', band = 'from_8', level = 12, experience = 90180, cash = cash(300), items = held,
    vendor = vendor{ band = 'from_8' } }, loot, quoter)
  assert(p.disposition == 'terminal')
  -- Experience lagging the client level: no quote.
  p = economy.pickup(snap{ level = 3, experience = 1200, cash = cash(300), items = held, space = { u = { 5, 3 } } }, loot, quoter)
  assert(p.chosen == 'incumbent' and has(p.alternatives[1].causes, 'lags'))
end

------------------------------------------------------------------------------
-- Baskets off the live shelf.
------------------------------------------------------------------------------
do
  local SHELF = { id = 'akara-shelf', vendor = 'akara', frame = 100, fresh = true,
    items = { { id = 901, code = 'tsc', price = 100, w = 1, h = 1 }, { id = 902, code = 'mp1', price = 60, w = 1, h = 1 },
      { id = 903, code = 'hp1', price = 30, w = 1, h = 1 } } }
  -- G 250, the scroll uncovered (M 100): x = 150, between the knots at 135 and 180.
  local function shop(over)
    return over_into(snap{ cash = cash(250), items = { item('mp1', 'belt'), item('mp1', 'belt') }, shelf = copy(SHELF) }, over)
  end
  local s = shop()
  assert(economy.x(s) == 150)
  local q = macro:quote{ band = 'pre_credit', x = 150, experience = 1200, obligation = 100 }
  assert(q.segment[1] == 135 and q.segment[2] == 180 and q.decides)
  local candidates = {
    { name = 'scroll', buys = { { id = 901, count = 1 } }, incumbent = true },
    { name = 'scroll+mp', buys = { { id = 901, count = 1 }, { id = 902, count = 1 } }, continuation = { s = 30, model = 'fixture', version = 't1' } },
    { name = 'nothing', buys = {} },
  }
  local r = economy.baskets(s, candidates, quoter)
  local a = r.alternatives
  assert(a[1].feasible and a[1].predicted.liquidity_s == 0 and a[1].predicted.x_after == 150, 'required units do not move x')
  assert(a[1].order[1].shelf == 901 and a[1].replan == 'after each receipt', 'the paid order, one request at a time')
  assert(not a[3].feasible and has(a[3].causes, 'leaves tsc x1 uncovered'), 'a basket must cover the requirement')
  local d = macro:difference('pre_credit', 150, 90, 1200)
  near(a[2].predicted.liquidity_s, d, 1e-12, 'whole-value difference')
  assert(math.abs(d - q.price_spend * 60) > 1, 'crossing the knot at 135 is not the local price times 60')
  local want = (d + 0.2 - 30 < 0.1) and 'scroll+mp' or 'scroll'
  assert(r.chosen == want and r.disposition == 'decided', economy.format(r))
  r = economy.baskets(s, { { name = 'all', buys = { { id = 901, count = 1 }, { id = 902, count = 3 } }, incumbent = true } }, quoter)
  assert(not r.ok and has(r.alternatives[1].causes, 'costs 280 of 250'))
  -- R: a basket away from a vendor (no live shelf) is infeasible, whatever M.
  r = economy.baskets(shop{ shelf = NONE, items = funded_items() }, { { name = 'mp', buys = { { id = 902, count = 1 } }, incumbent = true } }, quoter)
  assert(not r.ok and has(r.alternatives[1].causes, 'no live shelf'), 'R: no basket at a non-vendor')
  local stale = copy(SHELF); stale.frame = 90
  r = economy.baskets(shop{ shelf = stale }, candidates, quoter)
  assert(not r.ok, 'a shelf from another frame is not live')
  -- R: an unavailable tier, a negative count, an item not on the shelf.
  r = economy.baskets(s, { { name = 'tier', buys = { { id = 901, count = 1 }, { id = 999, count = 1 } }, incumbent = true } }, quoter)
  assert(not r.ok and has(r.alternatives[1].causes, 'not on the shelf'), 'R: what the shelf does not hold is not bought')
  r = economy.baskets(s, { { name = 'neg', buys = { { id = 901, count = 1 }, { id = 902, count = -1 } }, incumbent = true } }, quoter)
  assert(not r.ok and has(r.alternatives[1].causes, 'no whole count'), 'R: a negative count is refused')
  -- An optional part without a supported continuation: the incumbent's basket.
  r = economy.baskets(s, { candidates[1], { name = 'scroll+mp', buys = candidates[2].buys } }, quoter)
  assert(r.chosen == 'scroll' and r.disposition == 'incumbent' and r.alternatives[2].supported == false)
  -- Out of the quote's range, compulsory stock stays executable by the incumbent's order.
  r = economy.baskets(shop{ cash = cash(5000) }, candidates, quoter)
  assert(r.chosen == 'scroll' and r.disposition == 'incumbent', economy.format(r))
  r = economy.baskets(shop{ cash = cash(5000) }, { candidates[2], { name = 'scroll', buys = candidates[1].buys } }, quoter)
  assert(r.ok and r.disposition == 'incumbent', 'with no incumbent named, the first feasible basket in shop order')
  -- Placement is real: a full pack and a full belt take nothing.
  local full = filler({})
  full[#full + 1] = item('mp1', 'belt'); full[#full + 1] = item('mp1', 'belt')
  r = economy.baskets(shop{ items = full }, candidates, quoter)
  assert(not r.ok and has(r.alternatives[1].causes, 'no room for tsc'))
end

------------------------------------------------------------------------------
-- The departure, and the bootstrap: bounded earning, an executable reset, or a yield.
------------------------------------------------------------------------------
do
  local legs = {
    { name = 'den', leg = leg({ mp = 4 }), fallback = fallback(), seconds = { s = 300, kind = 'measured' } },
    { name = 'den-light', leg = leg({ mp = 2 }, { id = 'den-light' }), fallback = fallback(), seconds = { s = 360, kind = 'measured' } },
  }
  local earn = { executable = true, budget_s = 240, elapsed_s = 0, exit = { proved = true, kind = 'moor exhausted or level 2' } }
  local d = economy.depart(snap{ cash = cash(0), bootstrap = { earn = earn } }, legs)
  assert(not d.ok and d.chosen == 'earn', 'no funded departure: the bounded earning loop')
  assert(d.alternatives[3].predicted.until_certified == 'den-light' and d.alternatives[3].predicted.remaining_s == 240)
  -- R: earning needs a finite budget and a proved exit.
  d = economy.depart(snap{ cash = cash(0), bootstrap = { earn = { executable = true, elapsed_s = 0, exit = { proved = true } } } }, legs)
  assert(d.chosen ~= 'earn' and has(d.alternatives[3].causes, 'no finite game-time budget'), 'R: no unbounded earning')
  d = economy.depart(snap{ cash = cash(0), bootstrap = { earn = { executable = true, budget_s = 240, elapsed_s = 0 } } }, legs)
  assert(d.chosen ~= 'earn' and has(d.alternatives[3].causes, 'no proved exit'))
  d = economy.depart(snap{ cash = cash(0), bootstrap = { earn = { executable = true, budget_s = 240, elapsed_s = 240, exit = { proved = true } },
    reset = { executable = true, owner = 'supervisor' } } }, legs)
  assert(d.chosen == 'reset' and has(d.alternatives[3].causes, 'budget is spent'), 'a spent budget falls to the reset')
  -- R: a reset that is not executable is not chosen; with neither, a typed yield.
  d = economy.depart(snap{ cash = cash(0), bootstrap = { reset = { executable = false } } }, legs)
  assert(d.chosen == 'yield' and d.disposition == 'yield' and d.yield.to == 'supervisor', 'R: no recovery: yield to the supervisor')
  assert(economy.format(d):find('yield', 1, true))
  d = economy.depart(snap{ cash = cash(0) }, legs)
  assert(d.chosen == 'yield', 'R: nothing executable: yield')
  -- R: the earning target is a supported candidate: an uncertified fallback is not one, however cheap.
  local cheap = { name = 'cheap', leg = leg({ mp = 1 }, { id = 'cheap' }), fallback = fallback(nil, { executable = false }), seconds = { s = 200, kind = 'measured' } }
  d = economy.depart(snap{ cash = cash(0), bootstrap = { earn = earn } }, { cheap, legs[1], legs[2] })
  assert(d.chosen == 'earn' and d.alternatives[4].predicted.until_certified == 'den-light', 'R: earn toward a supported leg')
  -- Funded: the leg that certifies; among those, the shorter measured one.
  local stocked = { item('mp1', 'belt'), item('mp1', 'belt'), item('mp1', 'belt'), item('mp1', 'belt'), item('tsc', 'pack', { x = 0, y = 0 }) }
  d = economy.depart(snap{ items = stocked }, legs)
  assert(d.ok and d.chosen == 'den', 'the faster certified leg')
  -- R: a faster leg with an unproved route is not certified; the supported one is chosen.
  local fast = { name = 'fast', leg = leg({ mp = 2 }, { id = 'fast', route = { proved = false } }), fallback = fallback(), seconds = { s = 100, kind = 'measured' } }
  d = economy.depart(snap{ items = stocked }, { fast, legs[2] })
  assert(d.chosen == 'den-light', 'R: the shorter supported route, not the shorter unproved one')
  -- A certified leg without a measured time is not compared by time; the order given decides.
  d = economy.depart(snap{ items = stocked }, { { name = 'a', leg = leg({ mp = 2 }), fallback = fallback(), seconds = { s = -5, kind = 'measured' } }, legs[2] })
  assert(d.chosen == 'den-light' and has(d.alternatives[1].causes, 'comparable'))
end

------------------------------------------------------------------------------
-- R: the snapshot built the way the adapter has to: game.items rows, the reservation, the
-- tome's charges, the cursor, an exact quote, the reconciled ledger.
------------------------------------------------------------------------------
do
  local rows = {
    { id = 11, code = 'mp1', location = 'belt', grid_x = 0, grid_y = 0, width = 1, height = 1 },
    { id = 12, code = 'mp2', location = 'belt', grid_x = 1, grid_y = 0, width = 1, height = 1 },
    { id = 13, code = 'mp1', location = 'belt', grid_x = 2, grid_y = 0, width = 1, height = 1 },  -- being drunk
    { id = 14, code = 'hp1', location = 'belt', grid_x = 3, grid_y = 0, width = 1, height = 1 },
    { id = 15, code = 'tbk', location = 'container', page = 0, grid_x = 0, grid_y = 0, width = 1, height = 2, quantity = 3, max_stack = 20 },
    { id = 16, code = 'key', location = 'container', page = 0, grid_x = 1, grid_y = 0, width = 1, height = 1, quantity = 5, max_stack = 12 },
    { id = 17, code = 'rin', location = 'cursor' },
    { id = 18, code = 'sst', location = 'equipped', body_location = 4 },
    { id = 19, code = 'mp1', location = 'container', page = 4, grid_x = 0, grid_y = 0, width = 1, height = 1 },  -- the stash
  }
  local ledger, c = economy.reconcile(nil, { frame = 100, stats = { carried = 147, stash = 0 } })
  local inputs = { me = { id = 1, class = 'sorceress', level = 2, experience = 1200, area = 1 },
    game = 1, frame = 100, character = 'Fixture', owner = 'opening', den = 'uncleared',
    items = rows, reserved = { [13] = true }, sellable = { [16] = true },
    quotes = { [16] = { gold = 110, context = 'akara npc=12 frame=100 quantity=5' } },
    cash = c, belt_free = { hp = 0, mp = 0, rv = 0 },
    prices = { hp = { code = 'hp1', gold = 30 }, mp = { code = 'mp1', gold = 60 }, tsc = { code = 'tsc', gold = 100 }, source = 'reference' },
    doses = DOSES, leg = leg({ mp = 4 }), fallback = fallback(), vendor = vendor(), policy = { base = {} } }
  local s = assert(economy.capture(inputs))
  assert(#s.items == 7 and s.band == 'pre_credit' and s.key.area == 1, 'belt, pack and cursor rows; not the stash or the body')
  local count, by = economy.available(s)
  assert(count.mp == 2 and count.tsc == 3 and count.hp == 1, 'the drunk dose and the cursor are not stock; the tome is 3 charges')
  local a = economy.allocate(s)
  assert(a.claims.leg.uncovered.mp == 1, 'mp1 and mp2 restore 60 of the 80 needed: one dose short')
  assert(a.claims.fallback.assigned[1] == '15#1' and a.locked[15], 'one charge of the tome, not the whole tome, is the fallback\'s')
  local m = economy.means(s)
  assert(m.sale == 110 and m.scroll == 0 and m.total == 257 and m.held == 2 and m.affordable == 4, economy.show(m))
  assert(economy.x(s) == 147 - 60 and not economy.certify(s).ok and has(economy.certify(s).causes, 'missing mp x1'))
  -- The key is sent for sale: excluded from means while the inventory still shows it.
  local _, c2 = economy.reconcile(ledger, { frame = 101, stats = { carried = 147, stash = 0 }, present = { [16] = true },
    sent = { { id = 'sell:16', op = 'sell', quote = 110, item = 16 } } })
  inputs.cash, inputs.frame = c2, 101
  local s2 = assert(economy.capture(inputs))
  assert(economy.means(s2).sale == 0 and not economy.certify(s2).ok)
  -- A malformed input is refused with a reason, not raised.
  inputs.den = 'done'
  local bad, why = economy.capture(inputs)
  assert(bad == nil and why:find('den phase', 1, true))
end

------------------------------------------------------------------------------
-- The artifact: independent analytic anchors, candidate order, and the scorer against a
-- reference written from the curve's form.
------------------------------------------------------------------------------
for i, v in ipairs(economy.LEVELS) do assert(W.levels[i] == v, 'level thresholds are Experience.txt\'s') end
assert(W.version == 'macro-v0.1' and W.calibration == 'economy-calibration-v1' and macro.version == 'macro-v0.1@economy-calibration-v1')
do
  -- The review's interim table (e1-sol-1), restated here and not read from the artifact: S by
  -- band, the anchor (x = -180, g = 180) and its c; A follows from c = A S e^(-x/S) (1 - e^(-g/S)).
  local TABLE = { pre_credit = { S = 540, c = 144, A = 0.6741, authority = 'screening' },
    credit_to_8 = { S = 585, c = 20, A = 0.0949, authority = 'shadow' }, from_8 = { S = 785, c = 20, A = 0.0989, authority = 'shadow' } }
  for band, t in pairs(TABLE) do
    local b = W.bands[band]
    local A = t.c / (t.S * math.exp(180 / t.S) * (1 - math.exp(-180 / t.S)))
    assert(math.abs(A - t.A) < 5e-5, band .. ' A from the anchor is the review\'s')
    near(b.A, A, 1e-12, band .. ' artifact A')
    assert(b.S == t.S and b.authority == t.authority and b.advisory == (t.authority ~= 'screening'))
    near(macro:difference(band, -180, 0, 1200), -t.c, 1e-9, band .. ' anchor reproduced')
    -- Every knot's value is A S e^(-k/S) exactly, the -3S/4 knot among them.
    local found = false
    for i, k in ipairs(b.knots) do
      near(macro:value(band, k, 0) - macro:value(band, 0, 0) + A * t.S, A * t.S * math.exp(-k / t.S), 1e-9, band .. ' knot ' .. k)
      if k == math.floor(-0.75 * t.S + 0.5) then found = true end
    end
    assert(found and #b.knots == 14, band .. ' has the -3S/4 knot')
    assert(macro:decides(band) == (t.authority == 'screening'), band .. ' decides only as screening')
  end
  assert(#W.b1 == 54, 'one knot more in each band: 54 units')
  -- Candidate order: pickups (gold, seconds) ranked by the artifact and by the exponential at
  -- each x. A flip is allowed only where the exponential's nets lie within twice the band's
  -- worst chord gap; the flips are recorded as the approximation's sensitivity.
  local CANDS = { { 30, 8 }, { 60, 20 }, { 120, 45 }, { 200, 80 }, { 400, 170 }, { 90, 30 } }
  local flips, pairs_n, worst_gap = 0, 0, 0
  for band, t in pairs(TABLE) do
    local A, S = W.bands[band].A, t.S
    local gap = 0
    for x = W.bands[band].lo, W.bands[band].hi do
      local chord = macro:value(band, x, 0) - macro:value(band, 0, 0) + A * S
      gap = math.max(gap, chord - A * S * math.exp(-x / S))
      if x > W.bands[band].lo + 3 * S / 4 then break end
    end
    worst_gap = math.max(worst_gap, gap)
    for _, x in ipairs({ -500, -300, -150, -60, 0, 150, 600 }) do
      if x >= W.bands[band].lo then
        local exact, art = {}, {}
        for i, c in ipairs(CANDS) do
          exact[i] = A * S * math.exp(-x / S) * (1 - math.exp(-c[1] / S)) - c[2]
          art[i] = -macro:difference(band, x, math.min(x + c[1], W.bands[band].hi), 0) - c[2]
        end
        for i = 1, #CANDS do for j = i + 1, #CANDS do
          pairs_n = pairs_n + 1
          if (exact[i] - exact[j]) * (art[i] - art[j]) < 0 then
            flips = flips + 1
            assert(math.abs(exact[i] - exact[j]) <= 2 * gap, string.format('%s x=%d: a flip outside the gap bound', band, x))
          end
        end end
      end
    end
  end
  print(string.format('pilot economy: candidate order: %d of %d pairs flip against the exponential (lowest-segment gap at most %.3f s)',
    flips, pairs_n, worst_gap))
end

local LEVELS = economy.LEVELS
local function interp(b, x)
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
  local a = b.anchor
  near(b.A, a.c / (b.S * math.exp(-a.x / b.S) * (1 - math.exp(-a.g / b.S))), 1e-12, band .. ' A')
  assert(b.provisional == true)
  assert(b.lo == b.knots[1] and b.hi == b.knots[#b.knots] and b.lo == -b.S and b.hi == 4 * b.S)
  assert(b.tail.nonnegative and b.tail.monotone and b.tail.hi == b.hi)
  near(b.tail.value_hi, b.A * b.S * math.exp(-4), 1e-12, band .. ' tail value')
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
  for i = 1, #b.knots - 1 do
    local k0, k1 = b.knots[i], b.knots[i + 1]
    local slope = -(interp(b, k1) - interp(b, k0)) / (k1 - k0)
    local q = assert(macro:quote{ band = band, x = (k0 + k1) / 2, experience = 5000, obligation = 0 })
    near(q.price, slope, 1e-9, band .. ' price in segment ' .. i)
    near(q.price_spend, slope, 1e-9, band .. ' price both ways inside a segment')
    assert(q.advisory == b.advisory and q.decides == not b.advisory)
    if i > 1 then
      local at = assert(macro:quote{ band = band, x = k0, experience = 5000, obligation = 0 })
      near(at.price, slope, 1e-9, band .. ' right slope at a knot')
      near(at.price_spend, -(interp(b, k0) - interp(b, b.knots[i - 1])) / (k0 - b.knots[i - 1]), 1e-9, band .. ' left slope at a knot')
    end
    assert(slope > 0, 'gold has a positive price everywhere on the support')
    if i > 1 then assert(slope < -(interp(b, k0) - interp(b, b.knots[i - 1])) / (k0 - b.knots[i - 1]), 'convex: the price falls') end
  end
  for L = 1, 11 do
    local q = assert(macro:quote{ band = band, x = 0, experience = math.floor((LEVELS[L] + LEVELS[L + 1]) / 2), obligation = 0 })
    assert(q.level == L)
    near(q.seconds_per_xp, W.seconds_per_xp[L].median, 1e-9, 'seconds per experience at level ' .. L)
  end
end
assert(#W.b1 <= 64 and #W.features <= 64 and #W.units == #W.b1)
for _, t in ipairs({ W.w1, W.b1, W.w2 }) do for _, v in ipairs(t) do assert(math.abs(v) <= 1000) end end

------------------------------------------------------------------------------
-- Residuals: zero is the artifact bit for bit; a floor shift translates the curve, its knots
-- and its support; a price scale scales; neither may decide.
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
  assert(shifted.version == 'macro-v0.1+floor_pre_credit=40@economy-calibration-v1' and not shifted:decides('pre_credit'))
  for _, x in ipairs({ -400, -100, 0, 175, 500, 1500 }) do
    near(assert(shifted:value('pre_credit', x, 3000)), assert(macro:value('pre_credit', x - 40, 3000)), 1e-9, 'translation at ' .. x)
    near(assert(shifted:value('from_8', x, 3000)), assert(macro:value('from_8', x, 3000)), 1e-12, 'other bands unmoved')
  end
  -- R: the quote's segment is on the shifted knots: the 0 knot moved to 40, so x = 20 lies in
  -- [-95, 40], not in the unshifted [0, 135].
  local q = assert(shifted:quote{ band = 'pre_credit', x = 20, experience = 3000, obligation = 0 })
  assert(q.segment[1] == -95 and q.segment[2] == 40 and q.decides == false, 'R: shifted segment ' .. q.segment[1] .. '..' .. q.segment[2])
  near(q.price, -(assert(macro:value('pre_credit', 0, 3000)) - assert(macro:value('pre_credit', -135, 3000))) / 135, 1e-9, 'the shifted price')
  -- Both shift limits: the support moves and is cut to what the encoding represents.
  for _, theta in ipairs({ -270, 270 }) do
    local m = macro_lib.new(nil, 'floor_pre_credit=' .. theta)
    local b = m.active.pre_credit
    assert(b.lo == math.max(-540 + theta, W.encoding.x_lo) and b.hi == math.min(2160 + theta, W.encoding.x_hi))
    assert(m:value('pre_credit', b.lo - 1, 0) == nil and m:value('pre_credit', b.hi + 1, 0) == nil)
    for _, x in ipairs({ b.lo, b.lo + 1, 0, b.hi - 1, b.hi }) do
      near(assert(m:value('pre_credit', x, 0)), assert(macro:value('pre_credit', x - theta, 0)), 1e-9, 'shift ' .. theta .. ' at ' .. x)
    end
    assert(m:tail('pre_credit') == nil, 'no tail bound under a residual')
  end
  local fm = macro_lib.new(nil, 'floor_from_8=-392')
  assert(fm.active.from_8.lo == W.encoding.x_lo, 'a shift below the encoded range is cut to it')
  for _, theta in ipairs({ -0.5, 0.5 }) do
    local scaled = macro_lib.new(nil, 'price_credit_to_8=' .. theta)
    for _, x in ipairs({ -500, -180, 0, 300, 2000 }) do
      local t = progress(4000)
      near(assert(scaled:value('credit_to_8', x, 4000)) - t, (1 + theta) * (assert(macro:value('credit_to_8', x, 4000)) - t), 1e-9, 'scale at ' .. x)
    end
  end
  assert(not pcall(macro_lib.new, nil, 'floor_pre_credit=1000'), 'a shift beyond its bound is refused')
  assert(not pcall(macro_lib.new, nil, 'price_pre_credit=0.6'), 'a scale beyond its bound is refused')
  assert(not pcall(macro_lib.new, nil, 'exposure=1'), 'an unknown direction is refused')
  -- A quoter of a residual artifact never decides.
  local d, meta = shifted:quoter().difference('pre_credit', 0, 60, 1200, 0)
  assert(d and meta.decides == false)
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
  -- The domain refusal and the proved goal are distinct.
  refused({ band = 'pre_credit', x = 0, experience = 90180, obligation = 0 }, 'experience_top')
  refused({ band = 'from_8', x = 0, experience = 90180, obligation = 0, goal = true }, 'goal')
  refused({ band = 'pre_credit', x = 0 / 0, experience = 100, obligation = 0 })
  refused({ band = 'pre_credit', x = 0, experience = -1, obligation = 0 })
  assert(macro:value('pre_credit', b.hi + 1, 0) == nil)
  assert(macro:difference('pre_credit', 0, b.hi + 1, 0) == nil)
  -- R: the quoter path checks the obligation as the quote does (the valuer used to bypass it).
  local d, why, code = quoter.difference('pre_credit', 0, 60, 1200, nil)
  assert(d == nil and code == 'obligation', 'R: no obligation, no difference')
  d, why, code = quoter.difference('pre_credit', 0, 60, 90180, 0)
  assert(d == nil and code == 'experience_top')
  d, why, code = quoter.difference('from_8', 0, 60, 90180, 0, true)
  assert(d == nil and code == 'goal')
  local good = { cash = 0.5, experience = 0.1, pre_credit = 1, credit_to_8 = 0, from_8 = 0 }
  assert(macro_lib.row(W, good))
  local function bad(change)
    local v = {}
    for k, x in pairs(good) do v[k] = x end
    for k, x in pairs(change) do v[k] = x end
    if change.drop then v[change.drop], v.drop = nil, nil end
    assert(macro_lib.row(W, v) == nil, economy.show(change))
  end
  bad{ cash = 1.5 }
  bad{ experience = -0.01 }
  bad{ from_8 = 0 / 0 }
  bad{ drop = 'pre_credit' }
  bad{ stance = 1 }
  -- R: strictly one-hot.
  bad{ pre_credit = 0.5, credit_to_8 = 0.5 }
  bad{ pre_credit = 1, from_8 = 1 }
  bad{ pre_credit = 0 }
end

------------------------------------------------------------------------------
-- The warmed scan: 40 candidate pickups on one dirty snapshot.
------------------------------------------------------------------------------
do
  local held = javelins(funded_items())
  local times = {}
  -- os.clock has millisecond resolution on Windows: each sample is ten scans, divided by ten.
  for rep = 1, 60 do
    local t0 = os.clock()
    for k = 1, 10 do
      local s = snap{ cash = cash(300 + rep + k), items = held, space = { u = { 5, 3, 2, 1 } } }  -- a new snapshot each scan
      for i = 1, 40 do
        economy.pickup(s, offer(i % 3 == 0 and 'hp1' or 'rin', { sale = { gold = 20 + i, context = 'q' } }), quoter)
      end
    end
    times[#times + 1] = (os.clock() - t0) * 100
  end
  table.sort(times)
  print(string.format('pilot economy: 40-candidate scan on a fresh snapshot (host, %s scorer): median %.3f ms, p99 %.3f ms, max %.3f ms',
    native and 'native' or 'reference', times[30], times[math.ceil(#times * 0.99)], times[#times]))
end

print(string.format('pilot economy regressions passed (%s scorer; %d reference comparisons, largest error %.3g s)',
  native and 'native' or 'reference', checks, worst))
