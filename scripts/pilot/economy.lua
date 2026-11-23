-- The economy: one owner of stock, cash and the funded departure (scripts/pilot/ECONOMY.md).
--
--   local economy = require 'pilot.economy'
--   local macro = require('pilot.macro').new()
--   local snap = economy.observe{ band = 'pre_credit', leg = ..., fallback = ..., policy = ..., ... }
--   local cert = economy.certify(snap)          -- { ok, causes, ... }: the funded departure
--   local spend = economy.can_spend(snap, 240)  -- { ok, spendable, causes }: the optional-spend guard
--   local pick = economy.pickup(snap, offer, macro:valuer())  -- a typed decision with alternatives
--   print(economy.format(pick))
--
-- Every decision function takes a read-only snapshot (section 2 of the specification) and
-- calls nothing in the game: only `observe` reads bindings. Numbers come from the snapshot (game
-- tables, the shelf, the incumbent's own quantities passed in) or from the macro network; none is
-- written here. Nothing here sends a request.
local economy = {}
economy.VERSION = 'economy-v0'
economy.SNAPSHOT = 'economy-snapshot-v0'
economy.BANDS = { pre_credit = true, credit_to_8 = true, from_8 = true }
-- The kinds a requirement or the stock target is counted in.
economy.KINDS = { 'hp', 'mp', 'rv', 'tsc', 'vps', 'yps', 'isc' }
local REQUIRED = { 'hp', 'mp', 'tsc' } -- kinds a leg or fallback can require
local BELTED = { hp = true, mp = true, rv = true }

local function finite(v) return type(v) == 'number' and v == v and v > -math.huge and v < math.huge end
local function whole(v) return finite(v) and v >= 0 and v == math.floor(v) end

-- The kind an item code is counted as, or nil.
function economy.kind(code)
  if type(code) ~= 'string' then return nil end
  if code:match('^hp%d$') then return 'hp' end
  if code:match('^mp%d$') then return 'mp' end
  if code == 'rvs' or code == 'rvl' then return 'rv' end
  if code == 'tsc' or code == 'tbk' then return 'tsc' end
  if code == 'isc' or code == 'ibk' then return 'isc' end
  if code == 'vps' or code == 'yps' then return code end
  return nil
end

------------------------------------------------------------------------------
-- Validation: a snapshot is checked once (by identity) and refused whole when malformed.
------------------------------------------------------------------------------
local checked = setmetatable({}, { __mode = 'k' })

local function problems(s)
  local p = {}
  local function bad(what) p[#p + 1] = what end
  if type(s) ~= 'table' then return { 'not a table' } end
  if s.version ~= economy.SNAPSHOT then bad('version is not ' .. economy.SNAPSHOT) end
  if type(s.key) ~= 'table' or not whole(s.key.game) or not whole(s.key.frame) then bad('key needs game and frame') end
  if not economy.BANDS[s.band] then bad('unknown band ' .. tostring(s.band)) end
  if not whole(s.experience) then bad('experience is not a whole number') end
  local c = s.cash
  if type(c) ~= 'table' then bad('no cash') else
    if c.state ~= 'settled' and c.state ~= 'answered' and c.state ~= 'stale' then bad('cash.state is ' .. tostring(c.state)) end
    if not whole(c.carried) or not whole(c.stash) then bad('cash.carried and cash.stash must be whole gold') end
    if c.state == 'answered' and (type(c.answered) ~= 'table' or not whole(c.answered.carried) or not whole(c.answered.stash)) then
      bad('an answered balance needs the vendor\'s carried and stash gold')
    end
  end
  for i, t in ipairs(s.pending or {}) do
    if t.op ~= 'buy' and t.op ~= 'sell' then bad('pending ' .. i .. ' is neither buy nor sell') end
    if t.op == 'buy' and not whole(t.cost) then bad('pending buy ' .. i .. ' has no cost') end
  end
  if type(s.pack) ~= 'table' or not whole(s.pack.cols) or not whole(s.pack.rows) or s.pack.cols < 1 or s.pack.rows < 1 then
    bad('pack needs cols and rows')
  end
  local cells = {}
  for i, item in ipairs(s.items or {}) do
    if item.id == nil then bad('item ' .. i .. ' has no id') end
    if item.location ~= 'belt' and item.location ~= 'pack' and item.location ~= 'cursor' then
      bad('item ' .. tostring(item.id) .. ' location ' .. tostring(item.location))
    end
    if item.location == 'pack' and type(s.pack) == 'table' then
      local x, y, w, h = item.x, item.y, item.w, item.h
      if not (whole(x) and whole(y) and whole(w) and whole(h)) or w < 1 or h < 1
        or x + w > (s.pack.cols or 0) or y + h > (s.pack.rows or 0) then
        bad('item ' .. tostring(item.id) .. ' is not a rectangle inside the pack')
      else
        for dy = 0, h - 1 do for dx = 0, w - 1 do
          local k = (y + dy) * s.pack.cols + x + dx
          if cells[k] then bad('items ' .. tostring(cells[k]) .. ' and ' .. tostring(item.id) .. ' overlap') end
          cells[k] = item.id
        end end
      end
    end
    if item.sale ~= nil and not whole(item.sale) then bad('item ' .. tostring(item.id) .. ' sale quote is not whole gold') end
    if item.quantity ~= nil and not whole(item.quantity) then bad('item ' .. tostring(item.id) .. ' quantity') end
  end
  if type(s.prices) ~= 'table' then bad('no prices') else
    for kind, ref in pairs(s.prices) do
      if kind ~= 'source' and kind ~= 'frame' and (type(ref) ~= 'table' or not whole(ref.gold) or ref.gold < 1 or type(ref.code) ~= 'string') then
        bad('price of ' .. tostring(kind) .. ' needs a code and whole gold')
      end
    end
  end
  if type(s.doses) ~= 'table' then bad('no dose table') end
  for _, part in ipairs({ 'leg', 'fallback' }) do
    local l = s[part]
    if l ~= nil then
      if type(l) ~= 'table' or type(l.need) ~= 'table' then bad(part .. ' needs a need table') else
        for kind, n in pairs(l.need) do
          local known = false
          for _, k in ipairs(REQUIRED) do if k == kind then known = true end end
          if not known or not whole(n) then bad(part .. ' need ' .. tostring(kind) .. ' is not a whole count of hp, mp or tsc') end
        end
      end
    end
  end
  if s.space ~= nil then
    if type(s.space) ~= 'table' or type(s.space.u) ~= 'table' then bad('space needs u') else
      local last = math.huge
      for i, v in ipairs(s.space.u) do
        if not finite(v) or v < 0 or v > last then bad('space.u must be nonnegative and descending (cell ' .. i .. ')') end
        last = v
      end
    end
  end
  return p
end

function economy.validate(s)
  if type(s) == 'table' and checked[s] then return true end
  local p = problems(s)
  if #p > 0 then return false, p end
  checked[s] = true
  return true
end

local function check(s)
  local ok, p = economy.validate(s)
  if not ok then error('economy: snapshot refused: ' .. table.concat(p, '; '), 3) end
end

------------------------------------------------------------------------------
-- Cash: settled gold apart from pending commitments.
------------------------------------------------------------------------------
-- G, the settled spendable gold: the client's stats when they are settled, the vendor's answer
-- while the stats lag it, nothing when the balance is stale. Pending purchases are debited at
-- their full quoted cost; pending sales are not credited. Returns G or nil and why.
function economy.settled(s)
  check(s)
  local c = s.cash
  if c.state == 'stale' then return nil, 'stale balance' end
  local g = c.state == 'answered' and c.answered.carried + c.answered.stash or c.carried + c.stash
  for _, t in ipairs(s.pending or {}) do
    if t.op == 'buy' then g = g - t.cost end
  end
  return g
end

local function pending_count(s)
  return #(s.pending or {})
end

------------------------------------------------------------------------------
-- Stock: physical units by kind, usable or reserved.
------------------------------------------------------------------------------
local function units_of(item)
  local kind = economy.kind(item.code)
  if (item.code == 'tbk' or item.code == 'ibk') then return kind, item.quantity or 0 end
  return kind, 1
end

-- Usable (physically held, unreserved, not on the cursor) counts by kind, and the items.
function economy.available(s)
  check(s)
  local count, items = {}, {}
  for _, kind in ipairs(economy.KINDS) do count[kind] = 0; items[kind] = {} end
  for _, item in ipairs(s.items or {}) do
    local kind, n = units_of(item)
    if kind and not item.reserved and item.location ~= 'cursor' then
      count[kind] = count[kind] + n
      local list = items[kind]
      list[#list + 1] = item
    end
  end
  for _, list in pairs(items) do
    table.sort(list, function(a, b) return tostring(a.id) < tostring(b.id) end)
  end
  return count, items
end

-- What one held potion is worth in nominal doses of its kind (the amount it restores over the
-- amount of the nominal grade on the shelf, supplies.lua's tables carried in s.doses).
local function amount(s, code)
  return s.doses[code]
end

------------------------------------------------------------------------------
-- The floor: the uncovered requirements of the next leg and its fallback.
------------------------------------------------------------------------------
-- Returns { R, M, need, uncovered, rejuvenation, locked, reasons }: R the nominal cost of every
-- required unit, M the cost of the uncovered ones at the next usable shop (math.huge when that
-- cannot be bought: no executable vendor or no price), `uncovered` by kind in nominal units,
-- `locked` the item ids the requirement holds (kept from optional spending and sale), and how
-- each rejuvenation was assigned.
function economy.floor(s)
  check(s)
  local need = {}
  for _, kind in ipairs(REQUIRED) do
    need[kind] = ((s.leg and s.leg.need[kind]) or 0) + ((s.fallback and s.fallback.need[kind]) or 0)
  end
  local _, items = economy.available(s)
  local uncovered, locked, reasons = {}, {}, {}
  for _, kind in ipairs(REQUIRED) do
    if kind == 'tsc' then
      local held = 0
      for _, item in ipairs(items.tsc) do
        if held >= need.tsc then break end
        local _, n = units_of(item)
        if n > 0 then held = held + n; locked[#locked + 1] = item.id end
      end
      uncovered.tsc = math.max(0, need.tsc - held)
    else
      local price = s.prices[kind]
      local nominal = price and amount(s, price.code)
      if need[kind] > 0 and not nominal then
        uncovered[kind] = need[kind]
        reasons[#reasons + 1] = 'no nominal dose for ' .. kind
      else
        -- In amounts, exactly: need x nominal less what the held potions restore, best first.
        local want = need[kind] * (nominal or 0)
        local list = {}
        for _, item in ipairs(items[kind]) do list[#list + 1] = item end
        table.sort(list, function(a, b)
          local x, y = amount(s, a.code) or 0, amount(s, b.code) or 0
          if x ~= y then return x > y end
          return tostring(a.id) < tostring(b.id)
        end)
        for _, item in ipairs(list) do
          if want <= 0 then break end
          local a = amount(s, item.code)
          if a and a > 0 then want = want - a; locked[#locked + 1] = item.id end
        end
        uncovered[kind] = want > 0 and math.ceil(want / nominal) or 0
      end
    end
  end
  -- Rejuvenations: each covers one unit, of the dearer remaining replacement, ties to healing.
  local rejuvenation = {}
  for _, item in ipairs(items.rv) do
    local hp, mp = s.prices.hp and s.prices.hp.gold or 0, s.prices.mp and s.prices.mp.gold or 0
    local to
    if uncovered.mp > 0 and (uncovered.hp == 0 or mp > hp) then to = 'mp' elseif uncovered.hp > 0 then to = 'hp' end
    if not to then break end
    uncovered[to] = uncovered[to] - 1
    locked[#locked + 1] = item.id
    rejuvenation[#rejuvenation + 1] = { id = item.id, covers = to }
  end
  local R, M = 0, 0
  for _, kind in ipairs(REQUIRED) do
    local price = s.prices[kind]
    if need[kind] > 0 then
      if price then R = R + need[kind] * price.gold else R = math.huge end
    end
    if uncovered[kind] > 0 then
      if not price then
        M = math.huge
        reasons[#reasons + 1] = 'no price for ' .. kind
      else
        M = M + uncovered[kind] * price.gold
      end
    end
  end
  if M > 0 and not (s.vendor and s.vendor.reachable) then
    M = math.huge
    reasons[#reasons + 1] = 'no executable vendor'
  end
  return { R = R, M = M, need = need, uncovered = uncovered, locked = locked, rejuvenation = rejuvenation,
    reasons = reasons }
end

-- x = G - M, the signed distance from the floor in fungible gold, or nil and why.
function economy.x(s)
  local G, why = economy.settled(s)
  if not G then return nil, why end
  local f = economy.floor(s)
  if f.M == math.huge then return nil, 'no finite obligation: ' .. table.concat(f.reasons, ', ') end
  return G - f.M, nil, G, f
end

------------------------------------------------------------------------------
-- The stock target, read by the shop and by ground pickup alike.
------------------------------------------------------------------------------
-- { want = { kind = count }, minimum = { kind = count }, basket = { kind = units }, cost }.
-- The incumbent's quantity rule, from the snapshot: base counts plus, for the named kinds,
-- min(cap, step x floor(basis / per)); never less than the contract's requirement.
function economy.target(s)
  check(s)
  local pol = s.policy or {}
  local base, extra = pol.base or {}, pol.extra
  local basis = pol.basis or economy.settled(s) or 0
  local f = economy.floor(s)
  local want, minimum = {}, {}
  for _, kind in ipairs(economy.KINDS) do
    local n = base[kind] or 0
    if extra then
      for _, k in ipairs(extra.kinds or {}) do
        if k == kind then n = n + math.min(extra.cap, extra.step * math.floor(basis / extra.per)) end
      end
    end
    minimum[kind] = f.need[kind] or 0
    want[kind] = math.max(n, minimum[kind])
  end
  local count = economy.available(s)
  local basket, cost = {}, 0
  for _, kind in ipairs(economy.KINDS) do
    basket[kind] = math.max(want[kind] - count[kind], 0)
    local price = s.prices[kind]
    if basket[kind] > 0 then cost = price and cost + basket[kind] * price.gold or math.huge end
  end
  return { want = want, minimum = minimum, basket = basket, cost = cost, basis = basis }
end

-- What the target still lacks of a kind: the one answer the shop and the ground both read.
function economy.short(s, kind)
  local t = economy.target(s)
  return t.basket[kind] or 0
end

------------------------------------------------------------------------------
-- Honest means.
------------------------------------------------------------------------------
-- { cash, sale, scroll, total, doses, sold }: settled cash, what the saleable carried items fetch
-- at their actual quantities (their own quotes; nothing reserved, protected, locked or on the
-- cursor), the price of the return scroll that will be bought when none is held, and the mana
-- doses within those means. An estimate for a visit; never money to spend in the field.
function economy.means(s)
  check(s)
  local G, why = economy.settled(s)
  if not G then return nil, why end
  local f = economy.floor(s)
  local locked = {}
  for _, id in ipairs(f.locked) do locked[id] = true end
  local sale, sold = 0, {}
  for _, item in ipairs(s.items or {}) do
    if item.location == 'pack' and item.sell and not item.reserved and not item.protected and not locked[item.id]
      and item.sale and item.sale > 0 then
      sale = sale + item.sale
      sold[#sold + 1] = item.id
    end
  end
  local count = economy.available(s)
  local scroll = 0
  if count.tsc == 0 then
    if not s.prices.tsc then return nil, 'no price for the return scroll' end
    scroll = s.prices.tsc.gold
  end
  local total = G + sale - scroll
  local doses = count.mp + count.rv
  if s.prices.mp and total > 0 then doses = doses + math.floor(total / s.prices.mp.gold) end
  return { cash = G, sale = sale, scroll = scroll, total = total, doses = doses, sold = sold }
end

------------------------------------------------------------------------------
-- The pack as geometry: the real grid and each item's rectangle.
------------------------------------------------------------------------------
local function grid(s)
  local used, free = {}, s.pack.cols * s.pack.rows
  for _, item in ipairs(s.items or {}) do
    if item.location == 'pack' then
      for dy = 0, item.h - 1 do for dx = 0, item.w - 1 do
        used[(item.y + dy) * s.pack.cols + item.x + dx] = true
        free = free - 1
      end end
    end
  end
  return used, free
end

-- The first free placement of a w x h item (row by row, as the client fills), or nil; and the
-- free cells. Fitting is into free space only: nothing is moved out of the way.
function economy.fit(s, w, h)
  check(s)
  local used, free = grid(s)
  local cols, rows = s.pack.cols, s.pack.rows
  for y = 0, rows - h do
    for x = 0, cols - w do
      local fits = true
      for dy = 0, h - 1 do for dx = 0, w - 1 do
        if used[(y + dy) * cols + x + dx] then fits = false end
      end end
      if fits then return { x = x, y = y }, free end
    end
  end
  return nil, free
end

-- Cells the target's shortfall will need in the pack: what does not go to the belt.
local function reserved_cells(s)
  local t = economy.target(s)
  local belt = (s.belt and s.belt.free) or {}
  local cells = 0
  for _, kind in ipairs(economy.KINDS) do
    local n = t.basket[kind]
    if n > 0 then
      if BELTED[kind] then n = math.max(0, n - (belt[kind] or 0)) end
      cells = cells + n
    end
  end
  return cells
end
economy.reserved_cells = reserved_cells

-- K(F) - K(F - c): the future value of the c free cells a pickup takes, from the measured
-- descending per-cell values u (padded with zeros): a cell that would stay free costs nothing.
local function space_charge(u, F, c)
  local total = 0
  for k = math.max(F - c, 0) + 1, F do total = total + (u[k] or 0) end
  return total
end
economy.space_charge = space_charge

------------------------------------------------------------------------------
-- Decision records.
------------------------------------------------------------------------------
local function record(kind, s, chosen, alternatives, inputs)
  return { decision = kind, version = economy.VERSION, key = s.key, band = s.band, chosen = chosen,
    alternatives = alternatives, inputs = inputs or {} }
end

local function show(v)
  if type(v) == 'number' then
    if v == math.huge then return 'inf' end
    if v == math.floor(v) then return string.format('%d', v) end
    return string.format('%.3f', v)
  end
  if type(v) == 'table' then
    local keys = {}
    for k in pairs(v) do keys[#keys + 1] = k end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    local parts = {}
    for _, k in ipairs(keys) do
      parts[#parts + 1] = (type(k) == 'number' and '' or tostring(k) .. '=') .. show(v[k])
    end
    return '{' .. table.concat(parts, ',') .. '}'
  end
  return tostring(v)
end

-- One log line: the decision, the chosen alternative and every alternative weighed, with its
-- feasibility, causes and predicted outcome, in a fixed order.
function economy.format(r)
  local parts = { string.format('economy: %s -> %s [g%s f%s %s]', r.decision, tostring(r.chosen),
    tostring(r.key and r.key.game), tostring(r.key and r.key.frame), tostring(r.band)), 'in ' .. show(r.inputs) }
  for _, a in ipairs(r.alternatives or {}) do
    parts[#parts + 1] = string.format('%s %s%s %s', a.name, a.feasible and 'ok' or 'no',
      (a.causes and #a.causes > 0) and ' (' .. table.concat(a.causes, '; ') .. ')' or '', show(a.predicted or {}))
  end
  return table.concat(parts, ' | ')
end

------------------------------------------------------------------------------
-- Hard conditions: the funded-departure certificate and the optional-spend guard.
------------------------------------------------------------------------------
-- Holds when the balance is settled, nothing is pending, a checked fallback exists, and every
-- unit the leg and the fallback require is physically held, usable and allocated. Gold counts
-- for nothing at a departure: the next vendor comes after the leg.
function economy.certify(s)
  check(s)
  local causes = {}
  if s.cash.state == 'stale' then causes[#causes + 1] = 'stale balance' end
  if pending_count(s) > 0 then causes[#causes + 1] = 'pending commitment' end
  if not s.leg then causes[#causes + 1] = 'no leg' end
  if not (s.fallback and s.fallback.executable) then causes[#causes + 1] = 'no checked fallback' end
  local f = economy.floor(s)
  for _, kind in ipairs(REQUIRED) do
    if f.uncovered[kind] > 0 then causes[#causes + 1] = string.format('missing %s x%d', kind, f.uncovered[kind]) end
  end
  local x, why = economy.x(s)
  local r = record('certify', s, #causes == 0 and 'depart' or 'hold',
    { { name = 'depart', feasible = #causes == 0, causes = causes, predicted = { uncovered = f.uncovered } } },
    { G = economy.settled(s), M = f.M, x = x or why })
  r.ok, r.causes, r.floor = #causes == 0, causes, f
  return r
end

-- Optional spending (staff, hire, identify, repair, optional potions) may use G - M and no more.
function economy.can_spend(s, cost, purpose)
  check(s)
  local causes = {}
  if not finite(cost) or cost < 0 then causes[#causes + 1] = 'cost is not a nonnegative number' end
  local x, why, G, f = economy.x(s)
  if not x then causes[#causes + 1] = why end
  if x and finite(cost) and cost > x then
    causes[#causes + 1] = string.format('would spend %d of the reserve (spendable %d)', cost - math.max(x, 0), math.max(x, 0))
  end
  local r = record('spend', s, #causes == 0 and 'spend' or 'keep',
    { { name = 'spend', feasible = #causes == 0, causes = causes, predicted = { x_after = x and cost and x - cost } } },
    { purpose = purpose, cost = cost, G = G, M = f and f.M, x = x })
  r.ok, r.causes, r.spendable = #causes == 0, causes, x and math.max(x, 0) or 0
  return r
end

------------------------------------------------------------------------------
-- The pickup comparison.
------------------------------------------------------------------------------
-- offer = { id, code, w, h, sale (gold at its actual quantity, for vendor loot), detour_s,
-- request_s }. value(band, x0, x1, xp) is the macro's finite difference V(x1) - V(x0) (nil and a
-- code outside support). Stock is wanted by the same shortfall the shop buys to, and is worth
-- the purchase it saves; vendor loot is worth p x [V(x) - V(x + sale)]. Both are charged the
-- detour, the request and the future value of the free cells they take, and fit into free
-- space only. Returns a decision: chosen 'take', 'leave' or 'unknown' (the incumbent decides).
function economy.pickup(s, offer, value)
  check(s)
  local stock = economy.kind(offer.code)
  local alternatives = { { name = 'leave', feasible = true, predicted = { seconds = 0 } } }
  local take = { name = 'take', feasible = false, causes = {}, predicted = {} }
  table.insert(alternatives, 1, take)
  local function done(chosen, inputs)
    local r = record('pickup', s, chosen, alternatives, inputs)
    r.offer = offer.id
    return r
  end
  local function no(cause, chosen) take.causes[#take.causes + 1] = cause; return done(chosen or 'leave') end
  local cost = (offer.request_s or 0) + (offer.detour_s or 0)
  if not finite(offer.detour_s) or not finite(offer.request_s or 0) then
    return no('no validated approach and rejoin', 'unknown')
  end
  local x, why = economy.x(s)
  -- Where it goes: the belt for a potion with a free slot of its kind, else a free rectangle.
  local belt = stock and BELTED[stock] and s.belt and s.belt.free and (s.belt.free[stock] or 0) > 0
  local cells = 0
  if not belt then
    local place = economy.fit(s, offer.w or 1, offer.h or 1)
    if not place then return no('no free placement (swapping out of a full pack is deferred)') end
    cells = (offer.w or 1) * (offer.h or 1)
    take.predicted.place = place
  end
  local _, free = grid(s)
  local reserve = reserved_cells(s)
  local gain, price
  if stock then
    local short = economy.short(s, stock)
    if short <= 0 then return no('the stock target is met') end
    price = s.prices[stock] and s.prices[stock].gold
    if not price then return no('no price for ' .. stock, 'unknown') end
    -- Its own shortfall's cell was reserved for it: the reserve falls by what it fills.
    if not belt then reserve = reserve - 1 end
  else
    if not finite(offer.sale) or offer.sale <= 0 then return no('no positive sale quote') end
    price = offer.sale
  end
  if not belt and free - cells < reserve then return no('takes room the stock target needs') end
  if not x then return no(why, 'unknown') end
  local p = stock and 1 or ((s.vendor and finite(s.vendor.p_sale)) and s.vendor.p_sale or 0)
  if p <= 0 then return no('no supported sale appointment') end
  local d, _, code = value(s.band, x, x + price, s.experience)
  local space = 0
  if cells > 0 then
    if not s.space then return no('no measured future-fill table for the pack', 'unknown') end
    space = space_charge(s.space.u, math.max(free - reserve, 0), cells)
  end
  if d == nil then
    if code == 'above_support' then
      -- Beyond the band's top knot the curve's remaining value is below V(hi): a sound bound.
      local band = s.band
      local hi = s.bounds and s.bounds[band] and s.bounds[band].hi
      local bound = s.bounds and s.bounds[band] and s.bounds[band].value_hi
      if bound and p * bound <= cost + space then
        take.predicted = { gain_at_most = p * bound, cost = cost, space = space }
        return no('gold is worth at most ' .. show(p * bound) .. ' s above the support (' .. tostring(hi) .. ')')
      end
    end
    return no('outside the supported cash range', 'unknown')
  end
  gain = p * -d
  local net = gain - space - cost
  take.predicted = { gain = gain, space = space, seconds = -net, x_after = x + price,
    cells = cells, belt = belt and true or false, place = take.predicted.place }
  if net > 0 then
    take.feasible = true
    return done('take', { x = x, price = price, p = p, free = free, reserve = reserve })
  end
  take.causes[#take.causes + 1] = 'not worth the time'
  return done('leave', { x = x, price = price, p = p, free = free, reserve = reserve })
end

------------------------------------------------------------------------------
-- Baskets, by the finite difference of whole values.
------------------------------------------------------------------------------
-- candidates = { { name, items = { { kind, units, price } }, saving_s } }: what each basket buys
-- and the seconds its optional part is predicted to save (with the caller's provenance). A
-- basket is feasible when the balance is settled with nothing pending, its cost is within G, it
-- leaves no requirement uncovered and it fits (belt slots of its kind first, then free cells).
-- Its score is [V(x') - V(x)] - saving_s, x' = G' - M' after it; required units do not move x.
function economy.baskets(s, candidates, value)
  check(s)
  local G, gwhy = economy.settled(s)
  local f = economy.floor(s)
  local x = G and f.M ~= math.huge and G - f.M or nil
  local _, free = grid(s)
  local alternatives, best = {}, nil
  for order, c in ipairs(candidates) do
    local a = { name = c.name, feasible = false, causes = {}, predicted = {} }
    alternatives[#alternatives + 1] = a
    local cost, units, bought, cells = 0, 0, {}, 0
    local belt = {}
    for k, v in pairs((s.belt and s.belt.free) or {}) do belt[k] = v end
    for _, item in ipairs(c.items or {}) do
      cost = cost + item.units * item.price
      units = units + item.units
      bought[item.kind] = (bought[item.kind] or 0) + item.units
      local n = item.units
      if BELTED[item.kind] then
        local into = math.min(n, belt[item.kind] or 0)
        belt[item.kind] = (belt[item.kind] or 0) - into
        n = n - into
      end
      cells = cells + n
    end
    if not G then a.causes[#a.causes + 1] = gwhy end
    if pending_count(s) > 0 then a.causes[#a.causes + 1] = 'pending commitment' end
    if G and cost > G then a.causes[#a.causes + 1] = string.format('costs %d of %d settled', cost, G) end
    if cells > free then a.causes[#a.causes + 1] = string.format('needs %d cells of %d free', cells, free) end
    local Mafter = 0
    for _, kind in ipairs(REQUIRED) do
      local left = math.max(0, f.uncovered[kind] - (bought[kind] or 0))
      if left > 0 then
        a.causes[#a.causes + 1] = string.format('leaves %s x%d uncovered', kind, left)
        Mafter = Mafter + left * ((s.prices[kind] and s.prices[kind].gold) or math.huge)
      end
    end
    if f.M == math.huge then a.causes[#a.causes + 1] = 'no finite obligation' end
    if #a.causes == 0 then
      local x1 = (G - cost) - Mafter
      local d, why = value(s.band, x, x1, s.experience)
      if d == nil then
        a.causes[#a.causes + 1] = 'outside the supported cash range (' .. tostring(why) .. ')'
      else
        a.feasible = true
        a.predicted = { cost = cost, x_after = x1, liquidity_s = d, saving_s = c.saving_s or 0,
          seconds = d - (c.saving_s or 0), units = units }
        local better = not best or a.predicted.seconds < best.a.predicted.seconds
          or (a.predicted.seconds == best.a.predicted.seconds and units < best.a.predicted.units)
        if better then best = { a = a, order = order } end
      end
    end
  end
  local r = record('basket', s, best and best.a.name or 'none', alternatives, { G = G, M = f.M, x = x })
  r.ok = best ~= nil
  return r
end

------------------------------------------------------------------------------
-- The departure, with the bootstrap's bounded earning and recovery option.
------------------------------------------------------------------------------
-- legs = { { name, leg = { need }, fallback = { need, executable }, seconds } }: the candidate
-- departures. The fastest certified one is chosen. With none certified the decision is the
-- executable bootstrap, never empty: earn (the incumbent's earning loop, bounded by
-- s.bootstrap.earn.limit_s, until the cheapest candidate certifies), or, when earning is not
-- executable, recover (a new game: the healer is free and the shop beside her).
function economy.depart(s, legs)
  check(s)
  local alternatives, best, closest = {}, nil, nil
  for _, option in ipairs(legs) do
    -- The same snapshot with this leg and fallback, validated like any other.
    local copy = {}
    for k, v in pairs(s) do copy[k] = v end
    copy.leg, copy.fallback = option.leg, option.fallback
    local cert = economy.certify(copy)
    local a = { name = option.name, feasible = cert.ok, causes = cert.causes,
      predicted = { seconds = option.seconds, uncovered = cert.floor.uncovered, M = cert.floor.M } }
    alternatives[#alternatives + 1] = a
    if cert.ok and finite(option.seconds) and (not best or option.seconds < best.predicted.seconds) then best = a end
    if not cert.ok and cert.floor.M ~= math.huge and (not closest or cert.floor.M < closest.predicted.M) then closest = a end
  end
  local boot = s.bootstrap or {}
  local earn = { name = 'earn', feasible = boot.earn and boot.earn.executable or false, causes = {},
    predicted = { limit_s = boot.earn and boot.earn.limit_s, until_certified = closest and closest.name } }
  if not earn.feasible then earn.causes[#earn.causes + 1] = 'no executable earning option' end
  local recover = { name = 'recover', feasible = true, causes = {}, predicted = { action = 'new game' } }
  alternatives[#alternatives + 1] = earn
  alternatives[#alternatives + 1] = recover
  local chosen = best and best.name or (earn.feasible and 'earn' or 'recover')
  local r = record('depart', s, chosen, alternatives, { G = economy.settled(s) })
  r.ok = best ~= nil
  return r
end

------------------------------------------------------------------------------
-- The one thin reader of the game (not used by the tests; see the specification, section 2).
------------------------------------------------------------------------------
-- args: band, leg, fallback, policy, vendor, space, bootstrap, prices (the shelf or the
-- reference), doses (lib/supplies' tables), pending (outstanding trades from the shop's own
-- receipts), ledger (the shop's last vendor answer: { carried, stash }) and stale (true while a
-- trade went out unanswered), belt_free ({ hp, mp, rv } from game.belt_slot over the pack).
-- Returns a snapshot or nil and why.
function economy.observe(args)
  local me = game.me and game.me()
  if not me then return nil, 'no player' end
  local supplies = require 'lib.supplies'
  if not args.doses then
    -- What each grade restores (lib/supplies' tables). Only ratios within a kind are used, so
    -- the class coefficient, which multiplies every grade of a kind alike, is left out.
    args.doses = {}
    for code, v in pairs(supplies.HEALTH_DOSES) do args.doses[code] = v end
    for code, v in pairs(supplies.MANA_DOSES) do args.doses[code] = v end
  end
  local items = {}
  for _, item in ipairs(game.items()) do
    local location = item.location == 'belt' and 'belt' or item.location == 'cursor' and 'cursor'
      or (item.location == 'container' and item.page == 0) and 'pack' or nil
    if location then
      items[#items + 1] = { id = item.id, code = item.code, location = location,
        x = item.grid_x, y = item.grid_y, w = item.width or 1, h = item.height or 1,
        quantity = item.quantity, max_stack = item.max_stack,
        reserved = not supplies.available(item, me),
        sale = location == 'pack' and town and town.sell_value and town.sell_value(item) or nil,
        sell = args.sellable and args.sellable(item) or false,
        protected = args.protected and args.protected(item) or false }
    end
  end
  local state = args.stale and 'stale' or args.ledger and 'answered' or 'settled'
  local snap = {
    version = economy.SNAPSHOT,
    key = { game = charon.game_id and charon.game_id() or 0, frame = charon.frame and charon.frame() or 0, player = me.id },
    class = me.class, band = args.band, experience = me.experience,
    cash = { carried = me.gold, stash = me.stash_gold or 0, state = state, answered = args.ledger },
    pending = args.pending or {}, items = items,
    -- The inventory page: 10 columns by 4 rows (lib/gear.free_cell; the client's grid).
    pack = { cols = args.cols or 10, rows = args.rows or 4 },
    belt = { free = args.belt_free or {} },
    prices = args.prices, doses = args.doses,
    vendor = args.vendor, leg = args.leg, fallback = args.fallback, policy = args.policy,
    space = args.space, bootstrap = args.bootstrap, bounds = args.bounds,
  }
  local ok, p = economy.validate(snap)
  if not ok then return nil, table.concat(p, '; ') end
  return snap
end

return economy
