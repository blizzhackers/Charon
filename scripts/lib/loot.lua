-- Picks up useful ground items near the player, one tick at a time.
--
--   local loot = require('lib.loot').new()
--   loot:grab(me) -- already in reach; does not interrupt the current activity
--   if loot:nearby(me) then loot:tick(me) end   -- returns 'looting' or 'done'
--
-- Takes supplies and runes, plus client-quoted vendor loot worth at least two
-- mana potions and one potion per inventory cell. Known early vendor items
-- remain the fallback when a quote is unavailable.
--
-- loot.trace, when a recorder sets it (the training harness does), is told
-- what was judged and why: trace(event, item, wanted, reason, terms, picker),
-- event 'judged', 'abandoned', 'requested' or 'picked'. `reason` comes back
-- from loot.sellable and loot:wanted as their second result. Nothing here
-- reads what the recorder does with it.

local world = require 'lib.world'
local move = require 'lib.move'
local stamina = require 'lib.stamina'
local supplies = require 'lib.supplies'
local intent = require 'lib.intent'

local loot = {}
loot.__index = loot

local INVENTORY_CELLS = 40 -- 10 x 4
local KEEP_FREE = 4        -- leave room for potions bought later
-- A mana potion's worth for each cell it takes: a mana potion costs 60 and takes a cell, so what is picked
-- up sells evenly for the potions that would lie in its place (the maintainer, 2026-11-15: "the 60 per cell
-- can stay, since that's how much mana potions cost"; "just drop the 120 minimum overall, it works itself
-- out naturally"). Until then nothing under 120 gold was picked up to sell, whatever its size.
local MIN_SALE, GOLD_PER_CELL = 60, 60
local OPENING_SALE, OPENING_PER_CELL = 60, 20 -- modest drops can fund the first mana reserve
local FIRST_SALE, FIRST_PER_CELL = 30, 5 -- one minor heal from up to six empty cells
local VALUABLE_SALE = 600  -- ten minor mana potions justify a wider pickup radius
local QUOTE_MS = 1000      -- stacks and quest discounts can change while an item stays loaded
local GRAB_RANGE = 3       -- margin inside the native pickup distance while the player moves
loot.GRAB_RANGE = GRAB_RANGE
local CHECKED_GRAB_RANGE = 4 -- opt-in outer bound, subject to the live nearby pickup gate
local MAX_CHECKED_GRABS = 8 -- bound optional work before the pilot's reactive dodge
local PICKUP_MS = 500      -- shared guard until the last pickup is proved
local RETRY_MS = 1500      -- let another drop win while a request is pending or refused
local APPROACH_MS = 160    -- short safe approaches use the movement driver's normal cadence
local APPROACH_STEP = 2.5  -- commit only half a tile before the next threat check
local MAX_ATTEMPTS = 3    -- unacknowledged requests must eventually yield to other drops
local IGNORE_MS = 60000   -- retry a failed identity after the client has had time to recover
local MAX_PENDING = 64    -- bound tracking even when loaded drops keep changing
local last_pickup, retry_after = 0, {}
local observed_frame, observed_gold
-- What the last sale judgement weighed (quote, opening branch, minimum sale, price a
-- cell), handed to loot.trace beside the reason; the record's, never read here.
local terms = {}

local function carried(item)
  return item and (item.location == 'belt' or item.location == 'equipped'
    or (item.location == 'container' and item.page == 0))
end

-- The opening sale may trade a small mana bonus for actual potions.
-- Only consider jewelry this script proved it picked up in this game.
local finds = {}
function loot.found_here(item)
  local seen = finds[item.id]
  return seen and seen.code == item.code and seen.class_id == item.class_id
end

local function first_trip(me)
  return loot.fund_den and me and me.class == 'sorceress' and (me.level or 99) <= 3
    and (me.area == 2 or me.area == 3 or me.in_town)
end

local function pickup_log(event, id, request, me)
  local distance = me and me.x and me.y and world.distance(me, request) or -1
  print(string.format('loot: %s id=%s code=%s ground=(%s,%s) player=(%s,%s) distance=%.1f mode=%s attempt=%d elapsed=%d',
    event, tostring(id), tostring(request.code), tostring(request.x), tostring(request.y),
    tostring(me and me.x), tostring(me and me.y), distance, tostring(me and me.mode),
    request.attempts, charon.now()-request.at))
end

-- An item leaving the ground snapshot is not a receipt. Check fresh client ownership.
local function observe_pickups(me)
  local frame = charon.frame and charon.frame() or charon.now()
  if observed_frame == frame then return end
  observed_frame = frame
  local now, inventory, gold_pending = charon.now(), nil, 0
  for id, request in pairs(retry_after) do
    if now >= request.expires then
      retry_after[id] = nil
    elseif request.pending then
      local owned
      if request.code ~= 'gld' then
        inventory = inventory or (game.inventory_slots or game.items)()
        for _, item in ipairs(inventory) do
          if item.id == id then owned = item; break end
        end
      end
      if carried(owned) and owned.code == request.code
        and (not request.class_id or owned.class_id == request.class_id) then
        pickup_log('ack carried', id, request, me)
        if first_trip(me) and request.class_id and (owned.code == 'rin' or owned.code == 'amu') then
          finds[id] = {code=owned.code, class_id=owned.class_id}
        end
        if loot.trace then loot.trace('picked', owned, true, 'carried', nil, nil) end
        if request.at == last_pickup and now > last_pickup then last_pickup = -math.huge end
        retry_after[id] = nil
      else
        if request.code == 'gld' and not request.suppressed then gold_pending = gold_pending + 1 end
        if now >= request.after and not request.timed_out then
          request.timed_out = true
          if request.attempts >= MAX_ATTEMPTS then
            request.suppressed, request.expires = true, now + IGNORE_MS
            pickup_log('timeout suppressed', id, request, me)
          else
            pickup_log('unconfirmed retry eligible', id, request, me)
          end
        end
      end
    end
  end
  -- Spending, other piles and overlapping requests prevent assigning this delta to an ID.
  if me and me.gold then
    if observed_gold and me.gold > observed_gold and gold_pending > 0 then
      print(string.format('loot: gold delta=%d pending=%d (balance increase; item ids unconfirmed)',
        me.gold-observed_gold, gold_pending))
    end
    observed_gold = me.gold
  end
end

local function tracking_slot(items, spent)
  local count = 0
  for _ in pairs(retry_after) do count = count + 1 end
  if count < MAX_PENDING then return not spent or not spent() end
  -- Unconfirmed history for unloaded drops must not disable new pickups.
  local ground, oldest, oldest_at = {}, nil, math.huge
  for _, item in ipairs(items or game.units('item')) do
    if item.location == 'ground' then ground[item.id] = true end
  end
  for id, request in pairs(retry_after) do
    if not ground[id] and charon.now() >= request.after and request.at < oldest_at then
      oldest, oldest_at = id, request.at
    end
  end
  if oldest and (not spent or not spent()) then retry_after[oldest] = nil; return true end
  return false
end
local POTION_CAPS = { hp = 4, mp = 10, rv = 4 } -- keep campaign reserves without crowding vendor loot
local quotes = {}          -- game-local item identity -> client sale quote
loot.SUPPLIES = { vps = 4, yps = 2 } -- useful travel and boss stock, kept in inventory

loot.POTIONS_AND_GOLD = {
  gld = true, hp1 = true, hp2 = true, hp3 = true, hp4 = true, hp5 = true,
  mp1 = true, mp2 = true, mp3 = true, mp4 = true, mp5 = true, rvs = true, rvl = true,
}
loot.JEWELRY = { rin = true, amu = true, jew = true, cm1 = true, cm2 = true, cm3 = true }
local VENDOR_WEAPONS = { jav = true, tkf = true } -- plain stacks fund early mana purchases

-- Briefly cache loaded ground/carried quotes; identification changes value.
function loot.sell_value(item)
  if not item.id or not town or not town.sell_value then return nil end
  local cached = quotes[item.id]
  if cached and charon.now()-cached.at < QUOTE_MS and cached.class_id == item.class_id
    and cached.identified == item.identified then return cached.value end
  local value = town.sell_value(item)
  -- What stacks is judged by what a full stack of it fetches, not by what is
  -- left in this one (the maintainer, 2026-11-15: "we can also judge
  -- stackable items by their 'max stack value' instead of the current
  -- value"; "some stackable items will be worth picking up now, which might
  -- result in more income").
  if value and (item.max_stack or 0) > 0 and (item.quantity or 0) > 0 and item.quantity < item.max_stack then
    value = value * item.max_stack / item.quantity
  end
  if value then quotes[item.id] = {class_id=item.class_id,identified=item.identified,value=value,at=charon.now()} end
  return value
end

-- Inventory cells in use (page 0 only).
function loot.used_cells()
  local used = 0
  for _, item in ipairs((game.inventory_slots or game.items)()) do
    if item.location == 'container' and item.page == 0 then used = used + (item.width or 1) * (item.height or 1) end
  end
  return used
end

function loot.supply_count(code)
  local count = 0
  for _, item in ipairs((game.inventory_slots or game.items)()) do
    if item.location == 'container' and item.page == 0 and item.code == code then count = count + 1 end
  end
  return count
end

-- Judge value per inventory cell, protecting supplies and rune keepers first.
-- The second result is the reason, in words a tool can group on.
function loot.sellable(item)
  -- What she is about to put on is not for sale (loot.wear, set by the bot from lib/gear).
  if loot.wear and loot.wear(item) then return false, 'kept to wear' end
  if loot.SUPPLIES[item.code] then
    if loot.supply_count(item.code) > loot.SUPPLIES[item.code] then return true, 'surplus supply' end
    return false, 'supply kept'
  end
  if loot.POTIONS_AND_GOLD[item.code] or loot.rune(item) or item.code=='tsc' or item.code=='isc' or item.code=='ibk' then
    return false, 'not a kind she sells'
  end
  local value = loot.sell_value(item)
  terms.quote = value
  if value then
    local me = game.me and game.me()
    -- Already-carried vendor loot has no pickup detour or extra space cost.
    local held = item.location == 'container' and item.page == 0
    local opening = held or me and me.class == 'sorceress' and (me.level or 99) <= 4
      and (me.gold or 0) + (me.stash_gold or 0) < 300
    if opening and not held then
      local mana = 0
      for _, held in ipairs((game.inventory_slots or game.items)()) do
        if carried(held) and world.potion_kind(held.code) == 'mp' then mana = mana + 1 end
      end
      opening = mana < 4
    end
    -- (loot.min_sale and loot.gold_per_cell, when a build sets them, stand in
    -- for the defaults: see builds.lua, loot_sale.)
    local minimum = opening and OPENING_SALE or loot.min_sale or MIN_SALE
    local per_cell = opening and OPENING_PER_CELL or loot.gold_per_cell or GOLD_PER_CELL
    if opening and first_trip(me) then
      minimum, per_cell = FIRST_SALE, FIRST_PER_CELL
    end
    terms.opening, terms.min_sale, terms.per_cell = opening and true or false, minimum, per_cell
    if value < minimum then return false, 'under the minimum sale' end
    if value < per_cell * (item.width or 1) * (item.height or 1) then return false, 'under the per-cell price' end
    return true, 'to sell'
  end
  if loot.JEWELRY[item.code] or VENDOR_WEAPONS[item.code] or (item.staff_mods and not item.class_only) then
    return true, 'to sell unquoted: a known kind'
  end
  if (item.quality or 0) >= 4 and (item.width or 9) * (item.height or 9) <= 4 then return true, 'to sell unquoted: small magic' end
  return false, 'no quote and not a known kind'
end

function loot.new(radius)
  return setmetatable({ radius = radius or 12, ignored = {}, mover = move.new({purpose = 'loot:route'}) }, loot)
end

-- Runes (r01 El .. r33 Zod): one cell each, kept for runewords, not sold.
function loot.rune(item)
  return item.code ~= nil and item.code:match('^r%d%d$') ~= nil
end

-- The second result is the reason, in words a tool can group on.
function loot:wanted(item, free)
  terms.quote, terms.opening, terms.min_sale, terms.per_cell = nil, nil, nil, nil
  if loot.SUPPLIES[item.code] then
    if free < (item.width or 1) * (item.height or 1) then return false, 'no room' end
    if loot.supply_count(item.code) >= loot.SUPPLIES[item.code] then return false, 'supply cap reached' end
    return true, 'supply'
  end
  if item.code == 'tsc' then
    if free < 1 then return false, 'no room' end
    if loot.supply_count('tsc') >= (self.reserve and self.reserve.tsc or 1) then return false, 'supply cap reached' end
    return true, 'supply'
  end
  if item.code == 'gld' then return true, 'gold' end
  if loot.POTIONS_AND_GOLD[item.code] then
    local kind = item.code:sub(1, 2)
    local cap = self.reserve and self.reserve[kind] or POTION_CAPS[kind]
    if supplies.carried()[kind] >= cap then return false, 'potion cap reached' end
    if free < 1 and world.starter_belt_full() then return false, 'no room' end
    return true, 'potion'
  end
  if loot.rune(item) then
    if free < 1 then return false, 'no room' end
    return true, 'rune'
  end
  -- What may turn out better than what she wears (loot.candidate, set by the
  -- bot from lib/gear): picked up to be read and weighed, and sold if not.
  if loot.candidate and loot.candidate(item) and (item.width or 1) * (item.height or 1) <= free - KEEP_FREE then
    return true, 'to wear'
  end
  local sellable, why = loot.sellable(item)
  if not sellable then return false, why end
  if (item.width or 1) * (item.height or 1) > free - KEEP_FREE then return false, 'no room' end
  return true, why
end

function loot:nearby(me, maximum, accept, ready_only, reach, deadline)
  observe_pickups(me)
  local free, outside
  local function wanted_at_range(item, distance)
    if distance > self.radius then
      if not self.valuable_radius or distance > self.valuable_radius or loot.SUPPLIES[item.code] then return false end
      local value = loot.sell_value(item)
      local minimum = first_trip(me) and OPENING_SALE or VALUABLE_SALE
      if not value or value < minimum or not loot.sellable(item)
        or not map.line_of_sight(me.x, me.y, item.x, item.y) then return false end
    end
    free = free or INVENTORY_CELLS - loot.used_cells()
    local wanted, why = self:wanted(item, free)
    if loot.trace then loot.trace('judged', item, wanted, why, terms, self) end
    return wanted and (not accept or accept(item))
  end
  local items = game.units('item')
  local nearest, distance = world.nearest(items, me, function(item)
    local request = retry_after[item.id]
    if request and (request.code ~= item.code or (request.class_id and request.class_id ~= item.class_id)) then
      retry_after[item.id], request = nil, nil
    end
    if item.location ~= 'ground' then return false end
    if (self.ignored[item.id] or 0) >= charon.now() then
      if loot.trace then loot.trace('judged', item, false, 'ignored after a failed approach', nil, self) end
      return false
    end
    if request and request.suppressed then
      if loot.trace then loot.trace('judged', item, false, 'ignored after unconfirmed pickups', nil, self) end
      return false
    end
    if request and ready_only and request.after > charon.now() then return false end
    local distance = world.distance(me, item)
    if maximum and distance > maximum then
      if reach and distance <= CHECKED_GRAB_RANGE then
        outside = outside or {}
        if #outside == MAX_CHECKED_GRABS then
          outside, reach = nil, nil -- dense piles keep only the incumbent pass
        else
          outside[#outside+1] = {item=item, distance=distance, request=request, order=#outside+1}
        end
      end
      return false
    end
    return wanted_at_range(item, distance) and (request ~= nil or tracking_slot())
  end)
  if nearest or not outside then return nearest, distance end
  local function spent() return deadline and charon.wall() >= deadline end
  if spent() then return end
  -- The incumbent radius wins without any reach queries. Check farther drops
  -- in nearest-first order, preserving the original item order for ties.
  table.sort(outside, function(a, b)
    if a.distance == b.distance then return a.order < b.order end
    return a.distance < b.distance
  end)
  local no_slot
  for _, candidate in ipairs(outside) do
    if spent() then return end
    local item = candidate.item
    if (candidate.request or not no_slot) and wanted_at_range(item, candidate.distance)
      and not spent() and reach(item) == true then
      if spent() then return end
      if candidate.request or tracking_slot(items, spent) then return item, candidate.distance end
      no_slot = true -- another new item cannot fit, but an existing retry can
    end
  end
end

function loot:pickup(item, nearby_only)
  local me = game.me and game.me()
  observe_pickups(me)
  if supplies.cursor_owned(me) then return false end
  local now = charon.now()
  local request = retry_after[item.id]
  if now - last_pickup < PICKUP_MS or (request and (request.suppressed or request.after > now)) then return false end
  if not request then
    if not tracking_slot() then return false end
    request = {attempts=0}
    retry_after[item.id] = request
  end
  request.attempts = request.attempts + 1
  request.at, request.after, request.expires = now, now + RETRY_MS, now + IGNORE_MS
  request.code, request.class_id, request.x, request.y = item.code, item.class_id, item.x, item.y
  request.gold = me and me.gold
  intent.purpose, intent.step = 'loot:pickup', request.attempts > 1 and 'resend' or nil
  local sent = act.pickup(item, false, nearby_only)
  request.pending, request.timed_out = true, false
  pickup_log(sent == false and 'request refused' or 'request sent', item.id, request, me)
  if loot.trace then loot.trace('requested', item, sent ~= false, sent == false and 'refused' or 'sent', request, self) end
  if sent == false then return false end
  last_pickup = now
  return true
end

-- Pickup packets can accompany a cast or movement; never ask the mover to stop.
function loot:grab(me, deadline, accept)
  observe_pickups(me)
  if me.in_town or me.alive == false or me.cursor_item or supplies.cursor_owned(me)
    or charon.now() - last_pickup < PICKUP_MS then return false end
  local reach = self.reach_pickup and act.pickup_in_reach
  if reach and deadline and charon.wall() >= deadline then reach = nil end
  local item = self:nearby(me, GRAB_RANGE, accept, true, reach, deadline)
  return item and self:pickup(item, true) or false
end

-- The caller proves a short straight corridor safe again on every tick.
-- A caller's can_walk guard applies only to the approach, after nearby pickup.
function loot:approach(me, safe)
  observe_pickups(me)
  if me.in_town or me.alive == false or me.cursor_item or supplies.cursor_owned(me) then return false end
  local item, distance = self:nearby(me, nil, safe, true)
  if not item then self.approach_id = nil; return false end
  if distance <= GRAB_RANGE then
    -- Keep this freshly proven safe pickup from alternating with route moves
    -- while another successful pickup's shared packet pacing is still active.
    if last_pickup > 0 and charon.now() - last_pickup < PICKUP_MS then return true end
    return self:pickup(item, true)
  end
  if not act.ready() or self.can_walk and not self.can_walk(me) then return false end
  local now = charon.now()
  local changed = self.approach_id ~= item.id
  if changed then self.approach_since = now end
  if now - self.approach_since > 12000 then
    self.ignored[item.id], self.approach_id = now + 60000, nil
    if loot.trace then loot.trace('abandoned', item, false, 'approach timed out', nil, self) end
    return false
  end
  if changed or now - (self.approached_at or 0) >= APPROACH_MS then
    local step = math.min(APPROACH_STEP, distance)
    intent.purpose, intent.step = 'loot:approach', not changed and 'resend' or nil
    if act.move(me.x+(item.x-me.x)*step/distance, me.y+(item.y-me.y)*step/distance, stamina.walk(me)) == false then return false end
    self.approached_at, self.approach_id = now, item.id
  end
  return true
end

-- Walks to the nearest wanted item along a planned path (so items behind
-- bars or walls are reached through the doorway, or given up when there is
-- none) and picks it up.
function loot:tick(me)
  if supplies.cursor_owned(me) then return 'looting' end
  local item, d = self:nearby(me, nil, nil, true)
  if not item then return self:nearby(me) and 'looting' or 'done' end
  local now = charon.now()
  if self.item ~= item.id then
    self.item, self.since = item.id, now
    self.mover:stop()
    -- Behind bars or a wall: a pickup click would leave the client stuck.
    if not move.reachable(item.x, item.y, 3) then
      self.ignored[item.id] = now + 60000
      if loot.trace then loot.trace('abandoned', item, false, 'unreachable', nil, self) end
      return 'looting'
    end
  elseif now - self.since > 12000 then
    self.ignored[item.id] = now + 60000
    if loot.trace then loot.trace('abandoned', item, false, 'route timed out', nil, self) end
    self.mover:stop()
    return 'looting'
  end
  -- The path ends beside the item when it is out of reach (behind bars with
  -- no door, across a gap): arriving there still well away means leave it;
  -- just short of it (item on an edge cell) is close enough to click.
  local arrived = self.mover.status == 'arrived' and self.routed == item.id
  if d > 3 and not (arrived and d <= 4.5) then
    if arrived then
      self.ignored[item.id] = now + 60000
      if loot.trace then loot.trace('abandoned', item, false, 'route ended short', nil, self) end
      self.mover:stop()
      return 'looting'
    end
    if self.mover.status ~= 'moving' then
      self.routed = item.id
      if self.mover:to(item.x, item.y) == 'failed' then
        self.ignored[item.id] = now + 60000
        if loot.trace then loot.trace('abandoned', item, false, 'no route', nil, self) end
        return 'looting'
      end
    end
    if self.mover:tick() == 'failed' then
      self.ignored[item.id] = now + 60000
      if loot.trace then loot.trace('abandoned', item, false, 'route failed', nil, self) end
    end
  elseif now - last_pickup >= PICKUP_MS then
    self.mover:stop()
    self:pickup(item, false)
  end
  return 'looting'
end

return loot
