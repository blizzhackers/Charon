-- The economy: one owner of stock, cash and the funded departure (scripts/pilot/ECONOMY.md).
--
--   local economy = require 'pilot.economy'
--   local quoter = require('pilot.macro').new():quoter()
--   local ledger, cash = economy.reconcile(ledger, { frame = f, stats = ..., sent = ..., answers = ..., present = ... })
--   local snap = assert(economy.capture{ me = game.me(), items = game.items(), cash = cash, leg = ..., ... })
--   local cert = economy.certify(snap)          -- { ok, causes, ... }: the funded departure
--   local spend = economy.can_spend(snap, 240)  -- { ok, spendable, causes }: the optional-spend guard
--   local pick = economy.pickup(snap, offer, quoter)  -- a typed decision with alternatives
--   print(economy.format(pick))
--
-- Every function is plain Lua over explicit inputs: the snapshot (section 2 of the specification)
-- is read and never written, and nothing here reads a binding or sends a request. `capture` builds
-- the snapshot from what the adapter reads at the transaction owner (binding-shaped rows), and
-- `reconcile` keeps the receipt ledger the cash in it comes from.
local economy = {}
economy.VERSION = 'economy-v1'
economy.SNAPSHOT = 'economy-snapshot-v1'
economy.CASH = 'economy-cash-v1'
economy.BANDS = { pre_credit = true, credit_to_8 = true, from_8 = true }
economy.DEN = { uncleared = true, pending = true, credited = true }
-- Experience.txt, Normal: the experience each level begins at (level 12 at 90,180). No binding
-- exposes the table; the macro artifact carries the same thresholds (tested).
economy.LEVELS = { 0, 500, 1500, 3750, 7875, 14175, 22680, 32886, 44396, 57715, 72144, 90180 }
-- The kinds a requirement or the stock target is counted in.
economy.KINDS = { 'hp', 'mp', 'rv', 'tsc', 'vps', 'yps', 'isc' }
local REQUIRED = { 'hp', 'mp', 'tsc' } -- kinds a leg, a fallback or a caller can require
local IS_REQUIRED = { hp = true, mp = true, tsc = true }
local BELTED = { hp = true, mp = true, rv = true }
local TOMES = { tbk = true, ibk = true }
local FALLBACKS = { portal = true, waypoint = true, doorstep = true }
local TIMES = { measured = true, lower_bound = true }
-- The receipt windows (lib/services): the vendor answers a trade in its frame with 0x2A
-- (SUNITNPC_BuyItem 0x577830, SellItem 0x579510); vitals sync shows the gold up to 20 frames
-- later (0x52D980, 0x548760), and an item effect gets ten delivery frames more.
economy.ANSWER_FRAMES = 20 + 10
economy.SYNC_FRAMES = 20 + 10

local function finite(v) return type(v) == 'number' and v == v and v > -math.huge and v < math.huge end
local function whole(v) return finite(v) and v >= 0 and v == math.floor(v) end
local function flag(v) return v == nil or type(v) == 'boolean' end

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

-- The band from the authoritative quest phase and the client level; and whether the joint goal
-- (level 12 with the Den's reward credited) is proved.
function economy.band_of(den, level)
  if den ~= 'credited' then return 'pre_credit' end
  return level < 8 and 'credit_to_8' or 'from_8'
end
local function terminal(s) return s.den == 'credited' and s.level >= 12 end
economy.terminal = terminal

-- Whether the experience agrees with the client level (a transient lag after a level-up does
-- not): experience is priced only when it does.
local function xp_agrees(s)
  local L = economy.LEVELS
  if s.level >= #L then return s.experience >= L[#L] end
  return s.experience >= L[s.level] and s.experience < L[s.level + 1]
end

------------------------------------------------------------------------------
-- Cash: the receipt ledger, reconciled once a frame at the transaction owner.
------------------------------------------------------------------------------
local function copy_txn(t)
  local c = {}
  for k, v in pairs(t) do c[k] = v end
  return c
end

-- reconcile(prev, obs) -> ledger, capture. Pure: prev is not changed.
--   obs.frame       the client frame
--   obs.stats       { carried, stash }: the client's stats this frame
--   obs.sent        requests the shop sent this frame: { id, op = 'buy'|'sell', quote, item, code }
--                   (id unique to the transaction; item: the shelf item bought or the item sold)
--   obs.answers     vendor answers seen since the last frame, in order: { sequence, operation,
--                   gold, result, item } (0x2A: operation 4 bought, 5 merged, 3 sold, 0 refused;
--                   gold is her carried gold after it)
--   obs.present     { [item id] = true } for every item she holds this frame
--   obs.abandon     transaction ids the owner gave up on (lib/services' timeout)
-- The capture is what a snapshot's `cash` is: state 'settled' (nothing open, the stats are the
-- balance), 'answered' (an answer stands while the stats lag it), 'pending' (a request is open),
-- or 'stale' (no answer in time, an answer and the stats that disagree after the sync window, or
-- evidence that conflicts): stale fails closed.
function economy.reconcile(prev, obs)
  local L = { version = economy.CASH, txns = {}, order = {}, answered = nil, stale = nil, stale_until = nil }
  if prev then
    for _, id in ipairs(prev.order) do L.order[#L.order + 1] = id; L.txns[id] = copy_txn(prev.txns[id]) end
    L.answered, L.stale, L.stale_until = prev.answered, prev.stale, prev.stale_until
  end
  local stats = obs.stats
  assert(type(stats) == 'table' and whole(stats.carried) and whole(stats.stash), 'economy.reconcile: stats need whole gold')
  assert(whole(obs.frame), 'economy.reconcile: no frame')
  local present = obs.present or {}
  local function fail(why)
    if not L.stale then L.stale = why end
    -- Stale holds at least a sync window, and while any transaction that caused it is open.
    L.stale_until = math.max(L.stale_until or 0, obs.frame + economy.SYNC_FRAMES)
  end
  local function base()
    if L.answered then return L.answered.carried, L.answered.stash end
    return stats.carried, stats.stash
  end
  for _, id in ipairs(obs.abandon or {}) do
    if L.txns[id] then
      L.txns[id] = nil
      for i, v in ipairs(L.order) do if v == id then table.remove(L.order, i); break end end
      fail('transaction ' .. tostring(id) .. ' abandoned without a receipt')
    end
  end
  for _, t in ipairs(obs.sent or {}) do
    assert(t.id ~= nil and L.txns[t.id] == nil, 'economy.reconcile: a request needs an id of its own')
    assert(t.op == 'buy' or t.op == 'sell', 'economy.reconcile: a request is a buy or a sell')
    assert(whole(t.quote) and (t.op == 'sell' or t.quote >= 1), 'economy.reconcile: a request needs its quoted whole gold')
    local carried, stash = base()
    -- A buy's debit is open (not in any base) until an answer embeds it.
    local open = 0
    for _, id in ipairs(L.order) do
      local o = L.txns[id]
      if o.op == 'buy' and o.state == 'sent' then open = open + o.quote end
    end
    L.txns[t.id] = { id = t.id, op = t.op, quote = t.quote, item = t.item, code = t.code, state = 'sent',
      sent = obs.frame, carried = carried, stash = stash, combined = carried + stash - open }
    L.order[#L.order + 1] = t.id
  end
  for _, a in ipairs(obs.answers or {}) do
    -- The server answers one client's requests in order: the oldest unanswered is this one's.
    local t
    for _, id in ipairs(L.order) do
      if L.txns[id].state == 'sent' then t = L.txns[id]; break end
    end
    if not t then fail('an answer with no open request (sequence ' .. tostring(a.sequence) .. ')')
    elseif a.operation == 0 then
      t.state, t.result, t.answered = 'refused', a.result, obs.frame
    elseif t.op == 'buy' and (a.operation == 4 or a.operation == 5) and whole(a.gold) then
      local after = t.combined - t.quote
      local stash = after - a.gold
      if stash < 0 or stash > t.stash then
        fail(string.format('buy %s: answered %d gold conflicts with %d after a %d quote', tostring(t.id), a.gold, after, t.quote))
      else
        t.state, t.answered, t.received_id = 'answered', obs.frame, a.item
        L.answered = { carried = a.gold, stash = stash, frame = obs.frame }
      end
    elseif t.op == 'sell' and a.operation == 3 and whole(a.gold) then
      local realized = a.gold - t.carried
      if realized < 0 or realized > t.quote then
        fail(string.format('sell %s: paid %d against a %d quote', tostring(t.id), realized, t.quote))
      else
        t.state, t.answered, t.realized = 'answered', obs.frame, realized
        L.answered = { carried = a.gold, stash = t.stash, frame = obs.frame }
      end
    else
      fail(string.format('%s %s: answer operation %s does not match', t.op, tostring(t.id), tostring(a.operation)))
    end
  end
  -- Effects, retirement and timeouts.
  local keep = {}
  for _, id in ipairs(L.order) do
    local t = L.txns[id]
    if t.state == 'refused' then
      L.txns[id] = nil
    else
      if t.state == 'answered' then
        if t.op == 'buy' then t.effect = t.effect or (t.received_id ~= nil and present[t.received_id] == true)
        else t.effect = t.effect or present[t.item] ~= true end
        local agree = L.answered and stats.carried == L.answered.carried and stats.stash == L.answered.stash
        if agree then t.paid = true end
        if t.paid and t.effect then
          L.txns[id] = nil
        elseif not agree and obs.frame - t.answered > economy.SYNC_FRAMES then
          fail(string.format('%s %s: the stats disagree with the answer %d frames on', t.op, tostring(id), obs.frame - t.answered))
        elseif not t.effect and obs.frame - t.answered > economy.SYNC_FRAMES then
          fail(string.format('%s %s: no item effect %d frames after the answer', t.op, tostring(id), obs.frame - t.answered))
        end
      elseif t.state == 'sent' and obs.frame - t.sent > economy.ANSWER_FRAMES then
        fail(string.format('%s %s: no answer in %d frames', t.op, tostring(id), obs.frame - t.sent))
      end
      if L.txns[id] then keep[#keep + 1] = id end
    end
  end
  L.order = keep
  local open = #keep > 0
  local agree = L.answered and stats.carried == L.answered.carried and stats.stash == L.answered.stash
  if not open and (agree or not L.answered) then L.answered = nil end
  if L.stale and not open and L.stale_until and obs.frame >= L.stale_until then
    L.stale, L.stale_until = nil, nil
  end
  -- The capture: one frozen record of the balance, the open debits and the pending sales.
  local carried, stash = base()
  local pending, sold = {}, {}
  for _, id in ipairs(L.order) do
    local t = L.txns[id]
    pending[#pending + 1] = { id = t.id, op = t.op, quote = t.quote, item = t.item, code = t.code, state = t.state,
      embedded = t.state == 'answered' }
    if t.op == 'sell' then sold[#sold + 1] = t.item end
  end
  local state = L.stale and 'stale' or open and 'pending' or L.answered and 'answered' or 'settled'
  if state == 'pending' then
    local all_answered = true
    for _, p in ipairs(pending) do if not p.embedded then all_answered = false end end
    if all_answered then state = 'answered' end
  end
  return L, { version = economy.CASH, frame = obs.frame, state = state, carried = carried, stash = stash,
    pending = pending, sold = sold, why = L.stale }
end

------------------------------------------------------------------------------
-- Validation: a snapshot is checked once (by identity) and refused whole when malformed.
------------------------------------------------------------------------------
local checked = setmetatable({}, { __mode = 'k' })

local function need_problems(bad, part, need)
  if type(need) ~= 'table' then bad(part .. ' needs a need table'); return end
  for kind, n in pairs(need) do
    if not IS_REQUIRED[kind] or not whole(n) then bad(part .. ' need ' .. tostring(kind) .. ' is not a whole count of hp, mp or tsc') end
  end
end

local function problems(s)
  local p = {}
  local function bad(what) p[#p + 1] = what end
  if type(s) ~= 'table' then return { 'not a table' } end
  if s.version ~= economy.SNAPSHOT then bad('version is not ' .. economy.SNAPSHOT) end
  local k = s.key
  if type(k) ~= 'table' or not whole(k.game) or not whole(k.frame) or type(k.character) ~= 'string'
    or not whole(k.area) or type(k.owner) ~= 'string' then
    bad('key needs game, character, area, frame and owner')
  end
  if not whole(s.level) or s.level < 1 or s.level > 99 then bad('level is not a client level') end
  if not whole(s.experience) then bad('experience is not a whole number') end
  if not economy.DEN[s.den] then bad('den phase ' .. tostring(s.den) .. ' is not uncleared, pending or credited') end
  if not economy.BANDS[s.band] then bad('unknown band ' .. tostring(s.band))
  elseif economy.DEN[s.den] and whole(s.level) and s.band ~= economy.band_of(s.den, s.level) then
    bad('band ' .. s.band .. ' is not the one the quest phase and level give')
  end
  local c = s.cash
  if type(c) ~= 'table' or c.version ~= economy.CASH then bad('cash is not a reconciled capture') else
    if c.state ~= 'settled' and c.state ~= 'answered' and c.state ~= 'pending' and c.state ~= 'stale' then
      bad('cash.state is ' .. tostring(c.state))
    end
    if not whole(c.carried) or not whole(c.stash) then bad('cash.carried and cash.stash must be whole gold') end
    local ids = {}
    for i, t in ipairs(c.pending or {}) do
      if t.id == nil or ids[t.id] then bad('pending ' .. i .. ' has no id of its own') end
      if t.id ~= nil then ids[t.id] = true end
      if t.op ~= 'buy' and t.op ~= 'sell' then bad('pending ' .. i .. ' is neither buy nor sell') end
      if not whole(t.quote) then bad('pending ' .. i .. ' has no whole quote') end
      if type(t.embedded) ~= 'boolean' then bad('pending ' .. i .. ' does not say whether its base embeds it') end
      if t.op == 'sell' and t.item == nil then bad('pending sale ' .. i .. ' names no item') end
    end
    if #(c.pending or {}) > 0 and c.state == 'settled' then bad('a settled balance with an open transaction') end
    if type(c.sold) ~= 'table' then bad('cash.sold is not a list') end
  end
  if type(s.pack) ~= 'table' or not whole(s.pack.cols) or not whole(s.pack.rows) or s.pack.cols < 1 or s.pack.rows < 1 then
    bad('pack needs cols and rows')
  end
  local cells, ids = {}, {}
  for i, item in ipairs(s.items or {}) do
    local name = tostring(item.id)
    if item.id == nil then bad('item ' .. i .. ' has no id')
    elseif ids[item.id] then bad('two items have the id ' .. name)
    else ids[item.id] = true end
    if type(item.code) ~= 'string' then bad('item ' .. name .. ' has no code') end
    if item.location ~= 'belt' and item.location ~= 'pack' and item.location ~= 'cursor' then
      bad('item ' .. name .. ' location ' .. tostring(item.location))
    end
    if not (flag(item.reserved) and flag(item.committed) and flag(item.protected) and flag(item.sell)) then
      bad('item ' .. name .. ' has a flag that is not true or false')
    end
    if item.location == 'pack' and type(s.pack) == 'table' then
      local x, y, w, h = item.x, item.y, item.w, item.h
      if not (whole(x) and whole(y) and whole(w) and whole(h)) or w < 1 or h < 1
        or x + w > (s.pack.cols or 0) or y + h > (s.pack.rows or 0) then
        bad('item ' .. name .. ' is not a rectangle inside the pack')
      else
        for dy = 0, h - 1 do for dx = 0, w - 1 do
          local kk = (y + dy) * s.pack.cols + x + dx
          if cells[kk] then bad('items ' .. tostring(cells[kk]) .. ' and ' .. name .. ' overlap') end
          cells[kk] = item.id
        end end
      end
    end
    if item.sale ~= nil and (type(item.sale) ~= 'table' or not whole(item.sale.gold) or type(item.sale.context) ~= 'string') then
      bad('item ' .. name .. ' sale is not an exact quote { gold, context }')
    end
    if item.quantity ~= nil and not whole(item.quantity) then bad('item ' .. name .. ' quantity') end
    if TOMES[item.code] and (not whole(item.quantity) or not whole(item.max_stack)) then
      bad('tome ' .. name .. ' needs its charges and capacity')
    end
  end
  if type(s.doses) ~= 'table' then bad('no dose table') else
    for code, v in pairs(s.doses) do
      if not finite(v) or v <= 0 then bad('dose of ' .. tostring(code) .. ' is not a positive amount') end
    end
  end
  if type(s.prices) ~= 'table' then bad('no prices') else
    for kind, ref in pairs(s.prices) do
      if kind ~= 'source' and kind ~= 'id' then
        if type(ref) ~= 'table' or not whole(ref.gold) or ref.gold < 1 or economy.kind(ref.code) ~= kind then
          bad('price of ' .. tostring(kind) .. ' needs a code of that kind and whole gold')
        elseif (kind == 'hp' or kind == 'mp') and type(s.doses) == 'table' and not (s.doses[ref.code] and s.doses[ref.code] > 0) then
          bad('price of ' .. kind .. ' names a grade (' .. ref.code .. ') with no known restoration')
        end
      end
    end
  end
  if s.leg ~= nil then
    if type(s.leg) ~= 'table' then bad('leg is not a table') else need_problems(bad, 'leg', s.leg.need) end
  end
  if s.fallback ~= nil then
    local f = s.fallback
    if type(f) ~= 'table' then bad('fallback is not a table') else
      need_problems(bad, 'fallback', f.need)
      if f.kind ~= nil and not FALLBACKS[f.kind] then bad('fallback kind ' .. tostring(f.kind)) end
      if f.kind == 'portal' and type(f.need) == 'table' and not ((f.need.tsc or 0) >= 1) then
        bad('a portal fallback must commit a scroll')
      end
    end
  end
  if s.vendor ~= nil then
    local v = s.vendor
    if type(v) ~= 'table' then bad('vendor is not a table') else
      for _, field in ipairs({ 'p_sale', 'p_visit', 'realized' }) do
        if v[field] ~= nil and not (finite(v[field]) and v[field] >= 0 and v[field] <= 1) then bad('vendor.' .. field .. ' is not in 0..1') end
      end
      if v.trade_s ~= nil and not (finite(v.trade_s) and v.trade_s >= 0) then bad('vendor.trade_s is not nonnegative seconds') end
      if v.remnant ~= nil then need_problems(bad, 'vendor.remnant', v.remnant.need) end
    end
  end
  local names = {}
  for i, cl in ipairs(s.callers or {}) do
    if type(cl.name) ~= 'string' or names[cl.name] or cl.name == 'leg' or cl.name == 'fallback' then
      bad('caller ' .. i .. ' needs a name of its own')
    else names[cl.name] = true end
    if not IS_REQUIRED[cl.kind] or not whole(cl.units) then bad('caller ' .. tostring(cl.name) .. ' needs a kind and whole units') end
  end
  if s.shelf ~= nil then
    local sh, seen = s.shelf, {}
    if type(sh) ~= 'table' or type(sh.items) ~= 'table' then bad('shelf needs items') else
      for i, it in ipairs(sh.items) do
        if it.id == nil or seen[it.id] then bad('shelf item ' .. i .. ' has no id of its own') else seen[it.id] = true end
        if not economy.kind(it.code) or not whole(it.price) or it.price < 1 or not whole(it.w) or not whole(it.h) or it.w < 1 or it.h < 1 then
          bad('shelf item ' .. tostring(it.id) .. ' needs a stock code, a whole price and its size')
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

-- Results computed from a snapshot alone, kept by its identity: a snapshot is read and never
-- written, so a scan of many candidates over one snapshot computes its floor and target once.
local memo = setmetatable({}, { __mode = 'k' })
local function remember(s, name, f)
  local m = memo[s]
  if not m then m = {}; memo[s] = m end
  local v = m[name]
  if v == nil then v = f(); m[name] = v end
  return v
end

-- A shallow copy of a snapshot with some fields replaced (validated again on use).
local function with(s, changes)
  local c = {}
  for k, v in pairs(s) do c[k] = v end
  for k, v in pairs(changes) do c[k] = v end
  return c
end

------------------------------------------------------------------------------
-- Settled cash G.
------------------------------------------------------------------------------
-- The balance less every open purchase not yet in its base; a pending sale is never credited.
-- nil and why when the balance is stale.
function economy.settled(s)
  check(s)
  local c = s.cash
  if c.state == 'stale' then return nil, 'stale balance' .. (c.why and (': ' .. c.why) or '') end
  local g = c.carried + c.stash
  for _, t in ipairs(c.pending) do
    if t.op == 'buy' and not t.embedded then g = g - t.quote end
  end
  return g
end

------------------------------------------------------------------------------
-- Stock: physical units, each allocated once.
------------------------------------------------------------------------------
-- Usable physical units by kind: a potion is one unit with its restoration, a tome one unit per
-- charge, a loose scroll one unit. Not usable: on the cursor, reserved by a drink, transfer or
-- hand-off, committed to an action in flight, or being sold.
local function units(s)
  local sold = {}
  for _, id in ipairs(s.cash.sold) do sold[id] = true end
  local by = {}
  for _, kind in ipairs(economy.KINDS) do by[kind] = {} end
  for _, item in ipairs(s.items or {}) do
    local kind = economy.kind(item.code)
    if kind and item.location ~= 'cursor' and not item.reserved and not item.committed and not sold[item.id] then
      local list = by[kind]
      if TOMES[item.code] then
        for i = 1, item.quantity do
          list[#list + 1] = { ref = tostring(item.id) .. '#' .. i, item = item.id, code = item.code, kind = kind, charge = i }
        end
      else
        list[#list + 1] = { ref = tostring(item.id), item = item.id, code = item.code, kind = kind, amount = s.doses[item.code] }
      end
    end
  end
  for _, list in pairs(by) do
    table.sort(list, function(a, b)
      local x, y = a.amount or 0, b.amount or 0
      if x ~= y then return x < y end
      return a.ref < b.ref
    end)
  end
  return by
end

function economy.available(s)
  check(s)
  local by = units(s)
  local count = {}
  for kind, list in pairs(by) do count[kind] = #list end
  return count, by
end

-- The proof the obligation needs: a leg with a proved route and a demand row, a checked and
-- executable fallback, a reachable stocked vendor. Returns a list of what is missing (empty when
-- proved).
local function unproved(s)
  local w = {}
  local leg, fb, v = s.leg, s.fallback, s.vendor
  if not leg then w[#w + 1] = 'no leg'
  else
    if type(leg.id) ~= 'string' then w[#w + 1] = 'the leg has no identity' end
    if not (type(leg.route) == 'table' and leg.route.proved == true) then w[#w + 1] = 'the leg route is not proved' end
    if leg.demand ~= 'measured' and leg.demand ~= 'interim' then w[#w + 1] = 'the leg demand has no provenance' end
  end
  if not fb then w[#w + 1] = 'no fallback'
  else
    if not FALLBACKS[fb.kind] then w[#w + 1] = 'the fallback has no kind' end
    if not (fb.proved == true and fb.executable == true) then w[#w + 1] = 'no checked fallback' end
  end
  if not v then w[#w + 1] = 'no vendor'
  else
    if not (type(v.route) == 'table' and v.route.proved == true and finite(v.route.horizon_s) and v.route.horizon_s >= 0) then
      w[#w + 1] = 'no executable vendor route'
    end
    if v.stocked ~= true then w[#w + 1] = 'the vendor is not known to be stocked' end
  end
  return w
end
economy.unproved = unproved

-- Allocate the physical units across claims, each unit once: the leg, its fallback, then the
-- callers in their order (s.callers: an elite reserve, an upkeep drink). Potions of a kind are
-- taken smallest first in restoration (a large one stays free for a later claim and covers
-- several nominal doses when taken); scrolls one a unit (a tome's charge each); a rejuvenation
-- covers one remaining nominal unit of the dearer replacement, ties to healing.
-- Returns { claims = { name -> { need, assigned, uncovered, rejuvenation } }, owner = { ref ->
-- claim }, locked = { item id -> true }, free = units left by kind, unknown = { causes } }.
-- `list` replaces the default claims; `exclude` is a set of unit refs already spent.
local allocate_claims
function economy.allocate(s, list, exclude)
  check(s)
  if (list == nil or #list == 0) and exclude == nil then
    return remember(s, 'allocate', function() return allocate_claims(s, nil, nil) end)
  end
  return allocate_claims(s, list, exclude)
end

allocate_claims = function(s, list, exclude)
  local by = units(s)
  local free = {}
  for kind, l in pairs(by) do
    free[kind] = {}
    for _, u in ipairs(l) do
      if not (exclude and exclude[u.ref]) then free[kind][#free[kind] + 1] = u end
    end
  end
  local claims, order, owner, locked, unknown = {}, {}, {}, {}, {}
  if list == nil or #list == 0 then
    list = {}
    if s.leg then list[#list + 1] = { name = 'leg', need = s.leg.need } end
    if s.fallback then list[#list + 1] = { name = 'fallback', need = s.fallback.need } end
    for _, cl in ipairs(s.callers or {}) do list[#list + 1] = { name = cl.name, need = { [cl.kind] = cl.units } } end
  end
  local function take(kind, i, name)
    local u = table.remove(free[kind], i)
    owner[u.ref], locked[u.item] = name, true
    return u
  end
  for _, c in ipairs(list) do
    local claim = { need = {}, assigned = {}, uncovered = {}, rejuvenation = {} }
    claims[c.name], order[#order + 1] = claim, c.name
    for _, kind in ipairs(REQUIRED) do
      local n = c.need[kind] or 0
      claim.need[kind] = n
      claim.uncovered[kind] = 0
      if n > 0 and kind == 'tsc' then
        while n > 0 and #free.tsc > 0 do claim.assigned[#claim.assigned + 1] = take('tsc', 1, c.name).ref; n = n - 1 end
        claim.uncovered.tsc = n
      elseif n > 0 then
        local price = s.prices[kind]
        local nominal = price and s.doses[price.code]
        if not nominal then
          claim.uncovered[kind] = n
          unknown[#unknown + 1] = 'no offered grade for ' .. kind
        else
          local want = n * nominal
          while want > 0 and #free[kind] > 0 do
            local u = take(kind, 1, c.name)
            claim.assigned[#claim.assigned + 1] = u.ref
            want = want - u.amount
          end
          claim.uncovered[kind] = want > 0 and math.ceil(want / nominal) or 0
        end
      end
    end
    while #free.rv > 0 and (claim.uncovered.hp > 0 or claim.uncovered.mp > 0) do
      local hp, mp = s.prices.hp, s.prices.mp
      local to
      if claim.uncovered.mp > 0 and claim.uncovered.hp > 0 then
        if not (hp and mp) then unknown[#unknown + 1] = 'no prices to assign a rejuvenation'; break end
        to = mp.gold > hp.gold and 'mp' or 'hp'
      else
        to = claim.uncovered.mp > 0 and 'mp' or 'hp'
      end
      local u = take('rv', 1, c.name)
      claim.uncovered[to] = claim.uncovered[to] - 1
      claim.assigned[#claim.assigned + 1] = u.ref
      claim.rejuvenation[#claim.rejuvenation + 1] = { ref = u.ref, code = u.code, covers = to,
        grade = s.prices[to] and s.prices[to].code }
    end
  end
  return { claims = claims, order = order, owner = owner, locked = locked, free = free, unknown = unknown }
end

------------------------------------------------------------------------------
-- The floor: the uncovered requirements of the next leg and its fallback.
------------------------------------------------------------------------------
-- { status = 'proved' | 'unknown', R, M, need, uncovered, locked, rejuvenation, allocation, causes }.
-- An unknown obligation has no M (nil), never zero: without a proved leg, fallback and vendor,
-- or a price for what is uncovered, nothing is quoted or approved.
local floor_of
function economy.floor(s)
  check(s)
  return remember(s, 'floor', function() return floor_of(s) end)
end

floor_of = function(s)
  local a = economy.allocate(s)
  local causes = unproved(s)
  for _, why in ipairs(a.unknown) do causes[#causes + 1] = why end
  local need, uncovered, rejuvenation = {}, {}, {}
  for _, kind in ipairs(REQUIRED) do need[kind], uncovered[kind] = 0, 0 end
  for _, name in ipairs({ 'leg', 'fallback' }) do
    local c = a.claims[name]
    if c then
      for _, kind in ipairs(REQUIRED) do
        need[kind] = need[kind] + c.need[kind]
        uncovered[kind] = uncovered[kind] + c.uncovered[kind]
      end
      for _, r in ipairs(c.rejuvenation) do rejuvenation[#rejuvenation + 1] = r end
    end
  end
  local R, M = 0, 0
  for _, kind in ipairs(REQUIRED) do
    local price = s.prices[kind]
    if need[kind] > 0 then
      if price and R then R = R + need[kind] * price.gold else R = nil end
    end
    if uncovered[kind] > 0 then
      if not price then causes[#causes + 1] = 'no price for ' .. kind else M = M + uncovered[kind] * price.gold end
    end
  end
  local proved = #causes == 0
  return { status = proved and 'proved' or 'unknown', R = proved and R or nil, M = proved and M or nil, need = need,
    uncovered = uncovered, locked = a.locked, rejuvenation = rejuvenation, allocation = a, causes = causes }
end

-- x = G - M, the signed distance from the floor in fungible gold, or nil and why.
function economy.x(s)
  local G, why = economy.settled(s)
  if not G then return nil, why end
  local f = economy.floor(s)
  if f.status ~= 'proved' then return nil, 'obligation unknown: ' .. table.concat(f.causes, ', ') end
  return G - f.M, nil, G, f
end

-- x at the vendor appointment: settled cash less the remnant obligation there, after the leg has
-- used what is allocated to it (vendor.remnant: the next leg and fallback from the vendor, proved).
local function vendor_x(s, G)
  local v = s.vendor
  if not (v and type(v.remnant) == 'table' and v.remnant.proved == true and type(v.remnant.need) == 'table') then
    return nil, 'no proved remnant obligation at the vendor'
  end
  local a = economy.allocate(s)
  -- The leg's own units (each potion, each tome charge) are spent by the time she is there; the
  -- rest stand against the remnant.
  local spent = {}
  for ref, name in pairs(a.owner) do if name == 'leg' then spent[ref] = true end end
  local r = economy.allocate(s, { { name = 'remnant', need = v.remnant.need } }, spent)
  if #r.unknown > 0 then return nil, table.concat(r.unknown, ', ') end
  local M = 0
  for _, kind in ipairs(REQUIRED) do
    local n = r.claims.remnant.uncovered[kind]
    if n > 0 then
      if not s.prices[kind] then return nil, 'no price for ' .. kind .. ' at the vendor' end
      M = M + n * s.prices[kind].gold
    end
  end
  return G - M, nil, M
end

------------------------------------------------------------------------------
-- The stock target, read by the shop and by ground pickup alike.
------------------------------------------------------------------------------
-- { want, mandatory, basket, cost, status }: `want` the incumbent's physical-count rule (base
-- counts, plus for the named kinds min(cap, step x floor(basis / per))); `mandatory` the missing
-- restoration of the obligation in potions of the offered grade, after the held stock is
-- allocated; `basket` the larger of the policy's count deficit and the mandatory units. With the
-- obligation unknown, `mandatory` is nil and `status` says so.
local target_of
function economy.target(s)
  check(s)
  return remember(s, 'target', function() return target_of(s) end)
end

target_of = function(s)
  local pol = s.policy or {}
  local base, extra = pol.base or {}, pol.extra
  local basis = pol.basis or economy.settled(s) or 0
  local f = economy.floor(s)
  local count = economy.available(s)
  local want, mandatory, basket = {}, {}, {}
  local cost = 0
  for _, kind in ipairs(economy.KINDS) do
    local n = base[kind] or 0
    if extra then
      for _, k in ipairs(extra.kinds or {}) do
        if k == kind then n = n + math.min(extra.cap, extra.step * math.floor(basis / extra.per)) end
      end
    end
    want[kind] = n
    mandatory[kind] = f.status == 'proved' and (f.uncovered[kind] or 0) or nil
    basket[kind] = math.max(n - count[kind], mandatory[kind] or 0)
    local price = s.prices[kind]
    if basket[kind] > 0 then cost = price and cost + basket[kind] * price.gold or math.huge end
  end
  return { want = want, mandatory = f.status == 'proved' and mandatory or nil, basket = basket, cost = cost,
    basis = basis, status = f.status, causes = f.causes }
end

-- What the target still lacks of a kind: the one answer the shop and the ground both read.
function economy.short(s, kind)
  return economy.target(s).basket[kind] or 0
end

------------------------------------------------------------------------------
-- Honest means.
------------------------------------------------------------------------------
-- { cash, sale, sold, scroll, total, held, affordable, doses, contract }: settled cash; what the
-- saleable carried items fetch at their exact current-quantity quotes (nothing reserved,
-- committed, protected, allocated, on the cursor or already being sold); the price of the return
-- scroll that will be bought when none is usable, at any stage; the mana doses held, counted
-- physically as the legacy consumer counts them (mana potions and rejuvenations), less any
-- rejuvenation the obligation assigned to healing; and those the remainder buys at the mana
-- price. An estimate for a visit; never money to spend in the field.
function economy.means(s)
  check(s)
  local G, why = economy.settled(s)
  if not G then return nil, why end
  local f = economy.floor(s)
  local a = f.allocation
  local sold_now = {}
  for _, id in ipairs(s.cash.sold) do sold_now[id] = true end
  local sale, sold = 0, {}
  for _, item in ipairs(s.items or {}) do
    if item.location == 'pack' and item.sell and not item.reserved and not item.committed and not item.protected
      and not a.locked[item.id] and not sold_now[item.id] and item.sale and item.sale.gold > 0 then
      sale = sale + item.sale.gold
      sold[#sold + 1] = item.id
    end
  end
  local count, by = economy.available(s)
  local scroll = 0
  if count.tsc == 0 then
    if not s.prices.tsc then return nil, 'no price for the return scroll' end
    scroll = s.prices.tsc.gold
  end
  local to_hp = {}
  for _, r in ipairs(f.rejuvenation) do if r.covers == 'hp' then to_hp[r.ref] = true end end
  local held = count.mp
  for _, u in ipairs(by.rv) do if not to_hp[u.ref] then held = held + 1 end end
  local total = G + sale - scroll
  local affordable = 0
  if s.prices.mp and total > 0 then affordable = math.floor(total / s.prices.mp.gold) end
  return { cash = G, sale = sale, sold = sold, scroll = scroll, total = total, held = held, affordable = affordable,
    doses = held + affordable, contract = f.status }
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

local function first_fit(used, cols, rows, w, h)
  for y = 0, rows - h do
    for x = 0, cols - w do
      local fits = true
      for dy = 0, h - 1 do for dx = 0, w - 1 do
        if used[(y + dy) * cols + x + dx] then fits = false end
      end end
      if fits then return { x = x, y = y } end
    end
  end
end

-- The first free placement of a w x h item (row by row, as the client fills), or nil; and the
-- free cells. Fitting is into free space only: nothing is moved out of the way.
function economy.fit(s, w, h)
  check(s)
  local used, free = grid(s)
  return first_fit(used, s.pack.cols, s.pack.rows, w, h), free
end

-- Cells the target's shortfall will need in the pack: units short that the belt will not take
-- (scrolls go into a tome only where the snapshot says the merge was observed).
local function reserved_cells(s)
  local t = economy.target(s)
  local belt = (s.belt and s.belt.free) or {}
  local cells = 0
  for _, kind in ipairs(economy.KINDS) do
    local n = t.basket[kind]
    if n > 0 then
      if BELTED[kind] then n = math.max(0, n - (belt[kind] or 0)) end
      if kind == 'tsc' and s.merge and s.merge.tsc then n = 0 end
      cells = cells + n
    end
  end
  return cells
end
economy.reserved_cells = reserved_cells

-- Unreserved free cells: free cells less those the target's shortfall needs (can be negative).
local function unreserved(s)
  local _, free = grid(s)
  return free - reserved_cells(s), free
end
economy.unreserved = unreserved

-- K(F) - K(F - c): the future value of the c unreserved cells a pickup takes, from the measured
-- descending per-cell values u (padded with zeros): a cell that would stay free costs nothing.
local function space_charge(u, F, c)
  local total = 0
  for k = math.max(F - c, 0) + 1, math.max(F, 0) do total = total + (u[k] or 0) end
  return total
end
economy.space_charge = space_charge

------------------------------------------------------------------------------
-- Decision records.
------------------------------------------------------------------------------
local function record(kind, s, quoter, chosen, disposition, alternatives, inputs)
  return { decision = kind, version = economy.VERSION, snapshot = s.version,
    model = quoter and quoter.version or nil, key = s.key, band = s.band, chosen = chosen,
    disposition = disposition, alternatives = alternatives, inputs = inputs or {} }
end

local function show(v)
  if type(v) == 'number' then
    if v == math.huge then return 'inf' end
    if v == -math.huge then return '-inf' end
    if v == math.floor(v) and math.abs(v) < 1e15 then return string.format('%d', v) end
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
economy.show = show

-- One log line: the decision, its disposition, the module, snapshot and model versions, the
-- key, the subject (offer GUID), the incumbent's choice where known, the inputs, and every
-- alternative weighed with its feasibility, support, causes, predicted outcome and branches.
function economy.format(r)
  local k = r.key or {}
  local parts = { string.format('economy: %s -> %s (%s) [%s %s %s g%s %s a%s f%s %s]', r.decision, tostring(r.chosen),
    tostring(r.disposition), tostring(r.version), tostring(r.snapshot), tostring(r.model), tostring(k.game),
    tostring(k.character), tostring(k.area), tostring(k.frame), tostring(k.owner)) .. ' ' .. tostring(r.band) }
  if r.subject ~= nil then parts[#parts + 1] = 'subject ' .. tostring(r.subject) end
  if r.incumbent ~= nil then parts[#parts + 1] = 'incumbent ' .. tostring(r.incumbent) end
  parts[#parts + 1] = 'in ' .. show(r.inputs)
  for _, a in ipairs(r.alternatives or {}) do
    parts[#parts + 1] = string.format('%s %s%s%s %s%s', a.name, a.feasible and 'ok' or 'no',
      a.supported == false and ' unsupported' or '',
      (a.causes and #a.causes > 0) and ' (' .. table.concat(a.causes, '; ') .. ')' or '', show(a.predicted or {}),
      a.branches and (' branches ' .. show(a.branches)) or '')
  end
  if r.yield then parts[#parts + 1] = 'yield ' .. show(r.yield) end
  return table.concat(parts, ' | ')
end

------------------------------------------------------------------------------
-- Hard conditions: the funded-departure certificate and the optional-spend guard.
------------------------------------------------------------------------------
-- Holds when the balance is settled, nothing is pending, the leg, its fallback and the vendor
-- are proved, and every unit the leg and the fallback require is physically held, usable and
-- allocated once. Gold counts for nothing at a departure: the next vendor comes after the leg.
function economy.certify(s)
  check(s)
  local causes = {}
  if s.cash.state == 'stale' then causes[#causes + 1] = 'stale balance' end
  if #s.cash.pending > 0 then causes[#causes + 1] = 'pending commitment' end
  local f = economy.floor(s)
  for _, why in ipairs(f.causes) do causes[#causes + 1] = why end
  for _, kind in ipairs(REQUIRED) do
    if f.uncovered[kind] > 0 then causes[#causes + 1] = string.format('missing %s x%d', kind, f.uncovered[kind]) end
  end
  local G = economy.settled(s)
  local r = record('certify', s, nil, #causes == 0 and 'depart' or 'hold', 'decided',
    { { name = 'depart', feasible = #causes == 0, causes = causes,
        predicted = { uncovered = f.uncovered, assigned = f.allocation.claims } } },
    { G = G, M = f.M, status = f.status })
  r.ok, r.causes, r.floor = #causes == 0, causes, f
  return r
end

-- Optional spending (staff, hire, identify, repair, optional potions) may use G - M and no more,
-- and only on a proved obligation and a balance that is not stale.
function economy.can_spend(s, cost, purpose)
  check(s)
  local causes = {}
  local typed = finite(cost) and cost >= 0
  if not typed then causes[#causes + 1] = 'cost is not a nonnegative number' end
  local x, why, G, f = economy.x(s)
  if not x then causes[#causes + 1] = why end
  if x and typed and cost > x then
    causes[#causes + 1] = string.format('would spend %d of the reserve (spendable %d)', cost - math.max(x, 0), math.max(x, 0))
  end
  local r = record('spend', s, nil, #causes == 0 and 'spend' or 'keep', 'decided',
    { { name = 'spend', feasible = #causes == 0, causes = causes, predicted = { x_after = (x and typed) and x - cost or nil } } },
    { purpose = purpose, cost = typed and cost or tostring(cost), G = G, M = f and f.M, x = x })
  r.ok, r.causes, r.spendable = #causes == 0, causes, x and math.max(x, 0) or 0
  return r
end

------------------------------------------------------------------------------
-- The pickup comparison.
------------------------------------------------------------------------------
local function time_of(t)
  if type(t) ~= 'table' then return nil end
  if not (finite(t.s) and t.s >= 0 and TIMES[t.kind]) then return nil end
  return t
end

-- What is wrong with an offer, before any arithmetic: { causes } (empty when it is well formed).
local function offer_problems(s, offer)
  local p = {}
  if type(offer) ~= 'table' then return { 'the offer is not a table' } end
  if offer.id == nil then p[#p + 1] = 'the offer has no GUID' end
  for _, item in ipairs(s.items or {}) do
    if offer.id ~= nil and item.id == offer.id then p[#p + 1] = 'the offer GUID is already held' end
  end
  if type(offer.code) ~= 'string' then p[#p + 1] = 'the offer has no code' end
  if not (whole(offer.w) and whole(offer.h) and offer.w >= 1 and offer.h >= 1 and offer.w <= s.pack.cols and offer.h <= s.pack.rows) then
    p[#p + 1] = 'the offer is not a valid rectangle'
  end
  if not time_of(offer.request) or offer.request.kind ~= 'measured' then
    p[#p + 1] = 'the request time is not measured nonnegative seconds'
  end
  if not time_of(offer.detour) then p[#p + 1] = 'the detour is not typed nonnegative seconds' end
  if not economy.kind(offer.code) and not (type(offer.sale) == 'table' and whole(offer.sale.gold) and offer.sale.gold > 0
    and type(offer.sale.context) == 'string') then
    p[#p + 1] = 'vendor loot needs an exact positive current-quantity quote'
  end
  return p
end

-- offer = { id, code, w, h, sale = { gold, context } (vendor loot: its quote at the actual
-- quantity), detour = { s, kind = 'measured' | 'lower_bound' }, request = { s, kind = 'measured' },
-- incumbent }. quoter: pilot.macro's quoter. Returns a decision whose `chosen` is 'take',
-- 'leave' or 'incumbent' (unsupported: the incumbent decides), with disposition 'invalid',
-- 'terminal', 'unsupported', 'advisory' or 'decided'.
function economy.pickup(s, offer, quoter)
  check(s)
  local take = { name = 'take', feasible = false, supported = false, causes = {}, predicted = {} }
  local alternatives = { take, { name = 'leave', feasible = true, supported = true, predicted = { seconds = 0 } } }
  local inputs = {}
  local function done(chosen, disposition, cause)
    if cause then take.causes[#take.causes + 1] = cause end
    local r = record('pickup', s, quoter, chosen, disposition, alternatives, inputs)
    r.subject, r.incumbent = type(offer) == 'table' and offer.id or nil, type(offer) == 'table' and offer.incumbent or nil
    return r
  end
  local bad = offer_problems(s, offer)
  if #bad > 0 then
    for _, why in ipairs(bad) do take.causes[#take.causes + 1] = why end
    return done('incumbent', 'invalid')
  end
  if terminal(s) then return done('incumbent', 'terminal', 'the goal is proved') end
  local stock = economy.kind(offer.code)
  -- Physical feasibility first: where it goes.
  local belt = stock and BELTED[stock] and s.belt and s.belt.free and (s.belt.free[stock] or 0) > 0
  local placed = { id = offer.id, code = offer.code }
  if belt then
    placed.location = 'belt'
  else
    local place = economy.fit(s, offer.w, offer.h)
    if not place then return done('leave', 'decided', 'no free placement (swapping out of a full pack is deferred)') end
    placed.location, placed.x, placed.y, placed.w, placed.h = 'pack', place.x, place.y, offer.w, offer.h
    take.predicted.place = place
  end
  local items = {}
  for i, v in ipairs(s.items or {}) do items[i] = v end
  items[#items + 1] = placed
  local beltafter = {}
  for k, v in pairs((s.belt and s.belt.free) or {}) do beltafter[k] = v end
  if belt then beltafter[stock] = beltafter[stock] - 1 end
  local after = with(s, { items = items, belt = { free = beltafter } })
  check(after)
  -- Space: unreserved free cells before against after. A pick that fills its own reserved
  -- shortage, or goes to the belt, takes none.
  local F0 = unreserved(s)
  local F1 = unreserved(after)
  local c = math.max(F0 - F1, 0)
  inputs.F, inputs.cells = F0, c
  if F1 < math.min(0, F0) then return done('leave', 'decided', 'takes room the stock target needs') end
  take.feasible = true
  -- Support: settled cash, a proved obligation, a measured appointment.
  local G, gwhy = economy.settled(s)
  if not G then return done('incumbent', 'unsupported', gwhy) end
  local f = economy.floor(s)
  if f.status ~= 'proved' then return done('incumbent', 'unsupported', 'obligation unknown: ' .. table.concat(f.causes, ', ')) end
  if not xp_agrees(s) then return done('incumbent', 'unsupported', 'experience lags the client level') end
  local v = s.vendor
  if v.band ~= s.band then return done('incumbent', 'unsupported', 'the appointment is in another band (no supported common continuation)') end
  -- The gain, each consequence once: a change of the obligation now, else an avoided purchase at
  -- the vendor, else (vendor loot) the realized sale at the vendor; a failure branch gains nothing.
  local g, x0, M0, p, branch
  local f1 = economy.floor(after)
  if stock then
    local dM = f.M - f1.M
    if dM > 0 then
      g, x0, M0, p, branch = dM, G - f.M, f.M, 1, 'obligation'
    else
      local short0, short1 = economy.short(s, stock), economy.short(after, stock)
      local price = s.prices[stock]
      if short0 <= short1 then return done('leave', 'decided', 'the stock target is met') end
      if not (price and v.sells and v.sells[stock]) then return done('leave', 'decided', 'no purchase of ' .. stock .. ' it would avoid') end
      if not finite(v.p_visit) or not v.p_source then return done('incumbent', 'unsupported', 'no measured appointment') end
      local xv, why, Mv = vendor_x(s, G)
      if not xv then return done('incumbent', 'unsupported', why) end
      g, x0, M0, p, branch = (short0 - short1) * price.gold, xv, Mv, v.p_visit, 'avoided purchase'
    end
  else
    if not finite(v.p_sale) or not v.p_source then return done('incumbent', 'unsupported', 'no measured sale appointment') end
    if not finite(v.realized) then return done('incumbent', 'unsupported', 'no measured realized quote fraction') end
    if v.p_sale <= 0 or v.realized <= 0 then return done('leave', 'decided', 'no supported sale appointment') end
    local xv, why, Mv = vendor_x(s, G)
    if not xv then return done('incumbent', 'unsupported', why) end
    g, x0, M0, p, branch = math.floor(offer.sale.gold * v.realized), xv, Mv, v.p_sale, 'sale'
  end
  local space = 0
  if c > 0 then
    if not s.space then return done('incumbent', 'unsupported', 'no measured future-fill table for the pack') end
    space = space_charge(s.space.u, F0, c)
  end
  local cost = offer.request.s + offer.detour.s
  inputs.G, inputs.M, inputs.x, inputs.gold, inputs.p, inputs.branch = G, M0, x0, g, p, branch
  local d, meta, code = quoter.difference(s.band, x0, x0 + g, s.experience, M0)
  if d == nil then
    if code == 'above_support' then
      local tail = quoter.tail(s.band)
      if tail and x0 >= tail.hi and quoter.decides(s.band) then
        -- From at or above the top knot no gain exceeds the declared tail's value at hi.
        local most = p * tail.value_hi
        take.predicted = { gain_at_most = most, cost = cost, space = space }
        if most <= cost + space then return done('leave', 'decided', 'gold is worth at most ' .. show(most) .. ' s above the support') end
      end
    end
    return done('incumbent', 'unsupported', 'quote refused: ' .. tostring(meta) .. ' (' .. tostring(code) .. ')')
  end
  local gain = p * -d
  local net = gain - space - cost
  take.supported = true
  take.branches = { { name = branch, p = p, gold = g, x_after = x0 + g, seconds = -d },
    { name = branch == 'obligation' and 'none' or 'no ' .. branch, p = 1 - p, gold = 0, seconds = 0 } }
  take.predicted = { gain = gain, space = space, cost = cost, seconds = -net, cells = c, belt = belt and true or false,
    place = take.predicted.place, lower_bound = offer.detour.kind == 'lower_bound' or nil }
  if net <= 0 then return done('leave', 'decided', 'not worth the time') end
  if offer.detour.kind == 'lower_bound' then
    take.supported = false
    return done('incumbent', 'unsupported', 'the detour is a lower bound: it can only reject')
  end
  if not meta.decides then
    take.supported = false
    return done('incumbent', 'advisory', 'the quote is advisory (' .. tostring(meta.authority) .. ')')
  end
  return done('take', 'decided')
end

------------------------------------------------------------------------------
-- Baskets: real shelf items, a successor each, by the finite difference of whole values.
------------------------------------------------------------------------------
-- candidates = { { name, buys = { { id = shelf item id, count } }, incumbent = true|nil,
-- continuation = { s, model, version } | nil } }: what each basket buys off the live shelf, and
-- for its optional part the supported continuation it is predicted to save (`s` seconds saved).
-- A basket is feasible on a live shelf at a reachable vendor, with the balance settled and
-- nothing pending, a proved obligation, the cost within G, no requirement left uncovered, and
-- every item placed (the belt for its kind first, then a real rectangle). Its successor's
-- liquidity is V(x') - V(x); required units do not move x. The order is paid one request at a
-- time, replanned after each receipt. Without a supported score (an unsupported continuation, an
-- advisory or refused quote) the incumbent's basket is kept.
function economy.baskets(s, candidates, quoter)
  check(s)
  local alternatives = {}
  local G, gwhy = economy.settled(s)
  local f = economy.floor(s)
  local shelf, v = s.shelf, s.vendor
  local here = {}
  if not (shelf and shelf.fresh == true and v and shelf.vendor == v.id and shelf.frame == s.key.frame) then
    here[#here + 1] = 'no live shelf at a reachable vendor'
  end
  if not G then here[#here + 1] = gwhy end
  if #s.cash.pending > 0 then here[#here + 1] = 'pending commitment' end
  if f.status ~= 'proved' then here[#here + 1] = 'obligation unknown: ' .. table.concat(f.causes, ', ') end
  local xp_ok = xp_agrees(s)
  local on_shelf = {}
  for _, it in ipairs(shelf and shelf.items or {}) do on_shelf[it.id] = it end
  local x = (G and f.M) and G - f.M or nil
  local best, incumbent, supported_all, first_ok = nil, nil, true, nil
  for order, c in ipairs(candidates) do
    local a = { name = c.name, feasible = false, supported = true, causes = {}, predicted = {}, incumbent = c.incumbent }
    alternatives[#alternatives + 1] = a
    for _, why in ipairs(here) do a.causes[#a.causes + 1] = why end
    local cost, units, bought, requests = 0, 0, {}, {}
    local items = {}
    for i, it in ipairs(s.items or {}) do items[i] = it end
    local used = grid(s)
    local beltfree = {}
    for k, n in pairs((s.belt and s.belt.free) or {}) do beltfree[k] = n end
    for i, b in ipairs(c.buys or {}) do
      local it = type(b) == 'table' and on_shelf[b.id]
      if not it then a.causes[#a.causes + 1] = 'buy ' .. i .. ' is not on the shelf'
      elseif not whole(b.count) or b.count < 1 then a.causes[#a.causes + 1] = 'buy ' .. i .. ' has no whole count'
      else
        local kind = economy.kind(it.code)
        for n = 1, b.count do
          cost, units = cost + it.price, units + 1
          bought[kind] = (bought[kind] or 0) + 1
          requests[#requests + 1] = { shelf = it.id, code = it.code, price = it.price }
          local new = { id = 'buy:' .. tostring(it.id) .. ':' .. n, code = it.code }
          if BELTED[kind] and (beltfree[kind] or 0) > 0 then
            beltfree[kind] = beltfree[kind] - 1
            new.location = 'belt'
          else
            local place = first_fit(used, s.pack.cols, s.pack.rows, it.w, it.h)
            if not place then
              a.causes[#a.causes + 1] = 'no room for ' .. it.code
            else
              for dy = 0, it.h - 1 do for dx = 0, it.w - 1 do used[(place.y + dy) * s.pack.cols + place.x + dx] = true end end
              new.location, new.x, new.y, new.w, new.h = 'pack', place.x, place.y, it.w, it.h
            end
          end
          if new.location then items[#items + 1] = new end
        end
      end
    end
    if G and cost > G then a.causes[#a.causes + 1] = string.format('costs %d of %d settled', cost, G) end
    if #a.causes == 0 then
      -- The successor: the stock bought, the gold spent, the obligation reallocated.
      local cash = { version = economy.CASH, frame = s.cash.frame, state = 'settled', carried = 0, stash = G - cost, pending = {}, sold = {} }
      local after = with(s, { items = items, cash = cash, belt = { free = beltfree } })
      check(after)
      local f1 = economy.floor(after)
      for _, kind in ipairs(REQUIRED) do
        if f1.uncovered[kind] > 0 then a.causes[#a.causes + 1] = string.format('leaves %s x%d uncovered', kind, f1.uncovered[kind]) end
      end
      if #a.causes == 0 then
        a.feasible = true
        if not first_ok then first_ok = a end
        local x1 = (G - cost) - f1.M
        local transaction = v.trade_s and #requests * v.trade_s or nil
        a.predicted = { cost = cost, G_after = G - cost, M_after = f1.M, x_after = x1, units = units,
          stock_after = bought, transaction_s = transaction }
        a.order, a.replan = requests, 'after each receipt'
        local optional = x1 < x or (c.continuation ~= nil)
        local saving = 0
        if optional then
          local cont = c.continuation
          if not (type(cont) == 'table' and finite(cont.s) and type(cont.model) == 'string' and type(cont.version) == 'string') then
            a.supported = false
            a.causes[#a.causes + 1] = 'its optional part has no supported continuation'
          else
            saving = cont.s
          end
        end
        if transaction == nil then a.supported = false; a.causes[#a.causes + 1] = 'no measured transaction seconds' end
        if not xp_ok then a.supported = false; a.causes[#a.causes + 1] = 'experience lags the client level' end
        local d, meta, code = quoter.difference(s.band, x, x1, s.experience, f.M)
        if d == nil then
          a.supported = false
          a.causes[#a.causes + 1] = 'quote refused: ' .. tostring(meta) .. ' (' .. tostring(code) .. ')'
        elseif not meta.decides then
          a.supported = false
          a.causes[#a.causes + 1] = 'the quote is advisory (' .. tostring(meta.authority) .. ')'
        end
        if a.supported then
          a.predicted.liquidity_s, a.predicted.continuation_s = d, saving
          a.predicted.seconds = d + transaction - saving
          local better = not best or a.predicted.seconds < best.predicted.seconds
            or (a.predicted.seconds == best.predicted.seconds and units < best.predicted.units)
          if better then best = a end
        else
          supported_all = false
        end
        if c.incumbent then incumbent = a end
      end
    end
  end
  local chosen, disposition
  if best and supported_all then
    chosen, disposition = best.name, 'decided'
  elseif incumbent then
    chosen, disposition = incumbent.name, 'incumbent'
  elseif first_ok then
    -- Mandatory stock stays executable when its physical and cash checks pass: the first
    -- feasible basket in the incumbent's shop order.
    chosen, disposition = first_ok.name, 'incumbent'
  else
    chosen, disposition = 'none', 'decided'
  end
  local r = record('basket', s, quoter, chosen, disposition, alternatives, { G = G, M = f.M, x = x })
  r.ok = chosen ~= 'none'
  return r
end

------------------------------------------------------------------------------
-- The departure, with the bootstrap's bounded earning and checked recovery.
------------------------------------------------------------------------------
-- legs = { { name, leg, fallback, seconds = { s, kind = 'measured' } } }: the candidate
-- departures, each certified on the same snapshot. The fastest certified one with comparable
-- (measured, nonnegative) time is chosen; certified ones without are taken in the order given.
-- With none certified: `earn` (the incumbent's earning loop, s.bootstrap.earn = { executable,
-- budget_s, elapsed_s, exit = { proved, kind } }, within its finite game-time budget and toward
-- the supported candidate with the least uncovered cost); else `reset` (s.bootstrap.reset =
-- { executable, owner }) only when executable; else `yield`: a typed result for the supervisor,
-- never an action.
function economy.depart(s, legs)
  check(s)
  local alternatives, best, first, closest = {}, nil, nil, nil
  for _, option in ipairs(legs) do
    local copy = with(s, { leg = option.leg, fallback = option.fallback })
    local cert = economy.certify(copy)
    local t = time_of(option.seconds)
    local comparable = t and t.kind == 'measured'
    local a = { name = option.name, feasible = cert.ok, supported = cert.floor.status == 'proved', causes = cert.causes,
      predicted = { seconds = comparable and t.s or nil, uncovered = cert.floor.uncovered, M = cert.floor.M } }
    if cert.ok and not comparable then a.causes[#a.causes + 1] = 'no comparable measured time' end
    alternatives[#alternatives + 1] = a
    if cert.ok then
      if not first then first = a end
      if comparable and (not best or t.s < best.predicted.seconds) then best = a end
    end
    if not cert.ok and cert.floor.status == 'proved' and (not closest or cert.floor.M < closest.predicted.M) then closest = a end
  end
  local boot = s.bootstrap or {}
  local e = boot.earn
  local earn = { name = 'earn', feasible = false, causes = {}, predicted = {} }
  if type(e) ~= 'table' or e.executable ~= true then earn.causes[#earn.causes + 1] = 'no executable earning option'
  else
    if not (finite(e.budget_s) and e.budget_s > 0) then earn.causes[#earn.causes + 1] = 'no finite game-time budget' end
    if not (finite(e.elapsed_s) and e.elapsed_s >= 0) then earn.causes[#earn.causes + 1] = 'no elapsed game time' end
    if not (type(e.exit) == 'table' and e.exit.proved == true) then earn.causes[#earn.causes + 1] = 'no proved exit policy' end
    if finite(e.budget_s) and finite(e.elapsed_s) and e.elapsed_s >= e.budget_s then earn.causes[#earn.causes + 1] = 'its budget is spent' end
    if not closest then earn.causes[#earn.causes + 1] = 'no supported candidate to earn toward' end
    earn.feasible = #earn.causes == 0
    earn.predicted = { budget_s = e.budget_s, remaining_s = (finite(e.budget_s) and finite(e.elapsed_s)) and e.budget_s - e.elapsed_s or nil,
      until_certified = closest and closest.name, exit = type(e.exit) == 'table' and e.exit.kind or nil }
  end
  local rs = boot.reset
  local reset = { name = 'reset', feasible = type(rs) == 'table' and rs.executable == true, causes = {},
    predicted = { owner = type(rs) == 'table' and rs.owner or nil } }
  if not reset.feasible then reset.causes[#reset.causes + 1] = 'no executable reset' end
  alternatives[#alternatives + 1] = earn
  alternatives[#alternatives + 1] = reset
  local pick = best or first
  local chosen = pick and pick.name or earn.feasible and 'earn' or reset.feasible and 'reset' or 'yield'
  local r = record('depart', s, nil, chosen, chosen == 'yield' and 'yield' or 'decided', alternatives, { G = economy.settled(s) })
  r.ok = pick ~= nil
  if chosen == 'yield' then
    r.yield = { to = 'supervisor', reason = 'no certified departure, no executable earning and no executable reset' }
  end
  return r
end

------------------------------------------------------------------------------
-- Capture: the snapshot from what the adapter reads at the transaction owner.
------------------------------------------------------------------------------
-- inputs (all explicit; nothing here reads a binding):
--   me        game.me(): id, class, level, experience, area (gold is the ledger's, not this)
--   game, frame, character, owner   the frame key (charon.game_id, charon.frame, the save name,
--                                   the committed owner)
--   den       the quest phase from the quest record: 'uncleared' | 'pending' | 'credited'
--   items     game.items() rows: id, code, location ('belt' | 'container' | 'cursor' | ...),
--             page, grid_x, grid_y, width, height, quantity, max_stack
--   reserved  { [id] = true } for every item lib/supplies.available refuses
--   committed { [id] = true } items an action in flight owns (a spare the portal owner holds)
--   protected { [id] = true } kept: gear she will wear, a rune, a find to read
--   sellable  { [id] = true } the shop's own disposition (lib/services for_sale)
--   quotes    { [id] = { gold, context } } exact current-quantity quotes (town.sell_value)
--   cash      the reconcile() capture of this frame
--   belt_free, prices, doses, leg, fallback, vendor, shelf, space, bootstrap, callers, policy,
--   merge, pack ({ cols, rows }: 10 x 4 by default)
-- Returns a validated snapshot, or nil and why.
function economy.capture(inputs)
  local me = inputs.me
  if type(me) ~= 'table' then return nil, 'no player' end
  local items = {}
  for _, row in ipairs(inputs.items or {}) do
    local location = row.location == 'belt' and 'belt' or row.location == 'cursor' and 'cursor'
      or (row.location == 'container' and row.page == 0) and 'pack' or nil
    if location then
      local id = row.id
      items[#items + 1] = { id = id, code = row.code, location = location,
        x = location == 'pack' and row.grid_x or nil, y = location == 'pack' and row.grid_y or nil,
        w = location == 'pack' and row.width or nil, h = location == 'pack' and row.height or nil,
        quantity = row.quantity, max_stack = row.max_stack,
        reserved = (inputs.reserved or {})[id] == true, committed = (inputs.committed or {})[id] == true,
        protected = (inputs.protected or {})[id] == true, sell = (inputs.sellable or {})[id] == true,
        sale = location == 'pack' and (inputs.quotes or {})[id] or nil }
    end
  end
  local level = me.level
  local snap = {
    version = economy.SNAPSHOT,
    key = { game = inputs.game, frame = inputs.frame, character = inputs.character, area = me.area, owner = inputs.owner,
      player = me.id },
    class = me.class, level = level, experience = me.experience, den = inputs.den,
    band = (economy.DEN[inputs.den] and whole(level)) and economy.band_of(inputs.den, level) or nil,
    cash = inputs.cash, items = items,
    pack = inputs.pack or { cols = 10, rows = 4 },
    belt = { free = inputs.belt_free or {} },
    prices = inputs.prices, doses = inputs.doses,
    leg = inputs.leg, fallback = inputs.fallback, vendor = inputs.vendor, shelf = inputs.shelf,
    space = inputs.space, bootstrap = inputs.bootstrap, callers = inputs.callers, policy = inputs.policy,
    merge = inputs.merge,
  }
  local ok, p = economy.validate(snap)
  if not ok then return nil, table.concat(p, '; ') end
  return snap
end

return economy
