-- Town visits: heal, sell loot and restock potions, one tick at a time.
--
--   local services = require 'lib.services'
--   local visit = services.new({ hp = 4, mp = 6 }, { 'mp', 'hp' })
--   function tick() local status = visit:tick(game.me()) end -- 'busy' or 'done'
--
-- Talking to Akara heals; her Trade menu buys our loot and sells potions.
-- Each request waits for the reply before the next, and results are read back
-- from gold and items, never assumed. Health, mana and rejuvenation potions
-- move to the belt; vps/yps stay in inventory. `order` sets buying priority.

local loot = require 'lib.loot'
local stash = require 'lib.stash'
local move = require 'lib.move'
local world = require 'lib.world'
local action = require 'lib.action'
local supplies = require 'lib.supplies'
local intent = require 'lib.intent'

local services = {}
services.__index = services

local TALK_RANGE = 4
local WALK_SPEED = 9.4 -- measured walking subtiles/second, as for waypoint interactions
-- The client's sender (0x478350) drops a packet identical to the one before
-- it within 200 ms. Buying two of the same potion is two identical packets,
-- so trades are spaced by more. Charon runs the sender's clock at the game's
-- pace in single player (headers/frame_wait.h), so game time measures the
-- gap at any frame rate.
local TRADE_MS = 240
-- Gold is sent by the vitals sync: 0x52D980 forces it every 20 frames;
-- 0x548760 otherwise skips it below 10% life change. An observed item effect
-- gets that cycle plus action's normal ten-frame delivery allowance to settle.
local GOLD_SETTLE_FRAMES = 20 + 10
local BELT_RETRY_MS = 3000 -- retry refused inventory transfers without flooding the belt
local VISIT_TIMEOUT = 90000
-- Vendors take stash gold too, so all gold is stashed: a death drops only
-- what was picked up since the last town visit.
local GOLD_FLOAT = 0
local ANTIDOTE_WINDOW_MS = 60000 -- prepare again only after the boss preparation window
local ANTIDOTE_WAIT_MS = 8000    -- refused uses must never stall the fight indefinitely

-- Monster class ids of town NPCs, for finding their spawn when out of sight.
services.NPC_CLASS = { Akara = 148, Kashya = 150, Charsi = 154, Gheed = 147, Warriv = 155 }

function services.new(wanted, order)
  return setmetatable({
    wanted = wanted or { hp = 4, mp = 4 },
    order = order or { 'hp', 'mp', 'vps', 'yps' },
    mover = move.new({purpose = 'errand:npc'}),
    step = 'start',
    last = 0,
    belted = {},
    stasher = stash.new(loot.rune, GOLD_FLOAT),
  }, services)
end

local function now() return charon.now() end

-- Player doses have the same exclusive item owner as hireling gifts and other drinks.
function services.prepare_antidote(me)
  if not me.alive or me.in_town then return false end
  local key='services.antidote.'..tostring(charon.game_id())..'.'..tostring(me.id)..'.'..tostring(me.name)..'.'
  local t=now()
  local status,receipt=supplies.poll(me,'antidote')
  if status=='done' and receipt.consumed then
    store.set(key..'count',(store.get(key..'count') or 0)+1)
    print('services: antidote acknowledged ('..store.get(key..'count')..'/2)')
  end
  if status=='pending' then return true end
  local outstanding=supplies.outstanding(me,'antidote')
  if t>=(store.get(key..'until') or 0) and status~='done' and outstanding==0 then
    store.set(key..'until',t+ANTIDOTE_WINDOW_MS)
    store.set(key..'count',0)
    store.set(key..'started',nil)
  end
  local count=store.get(key..'count') or 0
  local started=store.get(key..'started')
  if count+outstanding>=2 or started and t-started>=ANTIDOTE_WAIT_MS or not act.ready() then return false end
  for _,item in ipairs(game.items()) do
    if item.code=='yps' and item.location=='container' and item.page==0 and supplies.available(item,me)
      and store.get(key..'refused.'..item.id)~=store.get(key..'until') then
      store.set(key..'started',started or t)
      local accepted,request=supplies.use(me,item,'antidote')
      if accepted then return true end
      if request and not request.sent then store.set(key..'refused.'..item.id,store.get(key..'until')) end
    end
  end
  return false
end

-- Gold a vendor can take: carried plus stashed, as the client's stats show it.
local function spendable(me) return me.gold + (me.stash_gold or 0) end

-- The vendor's answer to a trade. The server answers a purchase
-- (SUNITNPC_BuyItem, 0x577830) and a sale (SUNITNPC_SellItem, 0x579510) in
-- the frame it makes them, with packet 0x2A (sent by 0x53D740; the client's
-- handler is 0x45E0D0): `operation` 4 for an item bought, 5 for one merged
-- into a stack or tome, 3 for a sale, 0 for a refusal (`result` 7 or 9 a bad
-- item, 10 no room, 11 not hers, 12 too poor); and her carried gold after it
-- (`gold`). The client shows that gold only at the next vitals sync, up to
-- twenty frames later, and the trades used to wait for it: 243 trades and
-- 153 s a run at five players (2026-11-22, twelve seeds). Only one trade is
-- outstanding at a time and the server takes one client's requests in order,
-- so the first answer after a request is that request's.
local function trade_mark()
  if type(game.trade_trace) ~= 'function' then return nil end
  local _, _, latest = game.trade_trace(0)
  return latest
end
local function trade_answer(after)
  if not after then return nil end
  for _, event in ipairs(game.trade_trace(16) or {}) do
    if event.sequence > after and event.direction == 'in' and event.opcode == 0x2A then return event end
  end
end
-- What a vendor answered she has, until the client's own stats show it.
local LEDGER_MS = GOLD_SETTLE_FRAMES * 40
function services:funds(me)
  local known = self.ledger
  if known and now() - known.at <= LEDGER_MS
    and not (me.gold == known.carried and (me.stash_gold or 0) == known.stash) then
    return known.carried + known.stash
  end
  self.ledger = nil
  return spendable(me)
end
-- Her snapshot with the gold the vendor last answered, for what the bot
-- decides from her gold in the shop (services.liquid, services.upgrade).
function services:funded(me)
  local known = self.ledger
  if not known or self:funds(me) == spendable(me) then return me end
  local copy = setmetatable({}, { __index = me })
  copy.gold, copy.stash_gold = known.carried, known.stash
  return copy
end
-- Her stash as last known, for working out what a trade leaves in it.
function services:stash_known(me)
  return self.ledger and now() - self.ledger.at <= LEDGER_MS and self.ledger.stash or (me.stash_gold or 0)
end
-- A trade the vendor answered: her gold after it. A purchase may draw on the
-- stash once carried gold runs out, but the total falls by the price either
-- way, so the stash is what the total leaves beside the carried gold; a sale
-- pays into carried gold and leaves the stash as it was.
function services:answered(answer, stash)
  if stash < 0 then self.ledger = nil; return end
  self.ledger = { carried = answer.gold, stash = stash, at = now() }
end

function services.npc_name(unit)
  for name, class_id in pairs(services.NPC_CLASS) do
    if unit.class_id == class_id then return name end
  end
end

local function npc_named(me, name)
  return world.nearest(game.units('monster'), me, function(u) return u.class_id == services.NPC_CLASS[name] end)
end

-- Where an NPC stands in the current town, from the map's preset spawns.
local function npc_spawn(name)
  local class_id = services.NPC_CLASS[name]
  for _, preset in ipairs(map.presets()) do
    if preset.type == 'monster' and preset.class_id == class_id then return preset end
  end
end

local function potion_kind(item)
  if item.code == 'vps' or item.code == 'yps' then return item.code end
  return world.potion_kind(item.code)
end

-- Health/mana tiers count belt and inventory; exact vps/yps codes count inventory.
local function carried(prefix)
  local count = 0
  for _, item in ipairs(game.items()) do
    if ((item.location == 'belt' and not loot.SUPPLIES[prefix]) or (item.location == 'container' and item.page == 0)) and potion_kind(item) == prefix then
      count = count + 1
    end
  end
  return count
end

-- Loot in the inventory worth turning into gold, and gear she will not
-- wear, whatever it fetches (loot.surplus, set by the bot): a staff that
-- came off for a better one is worth a few coins and three cells of the pack.
local function for_sale(me)
  local items = {}
  for _, item in ipairs(game.items()) do
    if item.location == 'container' and item.page == 0 and supplies.available(item,me)
      and (loot.sellable(item) or (loot.surplus and loot.surplus(item))) then
      items[#items + 1] = item
    end
  end
  return items
end

-- Quote the pack that the next shop visit can sell, at its current quantities.
function services.sale_value(me)
  if not town.sell_value then return 0 end
  local value = 0
  for _, item in ipairs(for_sale(me)) do
    value = value + (town.sell_value(item) or 0)
  end
  return value
end

-- Highest affordable potion grade in a vendor's stock, or nil.
local function stock_potion(vendor, prefix, balance)
  local best, best_price
  for _, item in ipairs(game.items(vendor)) do
    if potion_kind(item) == prefix and (not best or item.code > best.code) then
      local price = town.price(item, vendor, 'buy')
      if price <= balance then best, best_price = item, price end
    end
  end
  return best, best_price
end

-- Scrolls of a kind carried in the inventory: 'tsc' town portal, 'isc' identify.
-- For identify, the readings she has in hand: loose scrolls and what her
-- tome of identify ('ibk') holds.
local function scrolls(code)
  local count = 0
  for _, item in ipairs(game.items()) do
    if item.location == 'container' and item.page == 0 then
      if item.code == code then count = count + 1 end
      if code == 'isc' and item.code == 'ibk' then count = count + (item.quantity or 0) end
    end
  end
  return count
end
local function portal_scrolls() return scrolls('tsc') end
services.portal_scrolls = portal_scrolls
services.scrolls = scrolls

-- Potions of a kind to carry: the base stock, plus two more of each per
-- thousand gold on hand (up to ten more) while the inventory has room. Gold
-- does nothing in the pocket; potions save trips back to town.
local INVENTORY_CELLS, KEEP_FREE = 40, 6
function services:want(prefix)
  local base = self.wanted[prefix] or 0
  if loot.SUPPLIES[prefix] then
    local room = INVENTORY_CELLS - loot.used_cells()
    return math.min(base, carried(prefix) + math.max(0, room))
  end
  if prefix ~= 'hp' and prefix ~= 'mp' then return base end
  local me = game.me()
  local extra = math.min(10, 2 * math.floor((me.gold + (me.stash_gold or 0)) / 1000))
  local room = INVENTORY_CELLS - loot.used_cells() - KEEP_FREE
  return base + math.max(0, math.min(extra, room))
end

function services:short()
  if portal_scrolls() < (self.wanted.tsc or 0) or scrolls('isc') < (self.wanted.isc or 0) then return true end
  for _, prefix in ipairs(self.order) do
    if carried(prefix) < self:want(prefix) then return true end
  end
  return false
end

-- Worn gear that is wearing out: something with a third of its durability
-- or less left (ItemStatCost rows 72 and 73; what cannot wear has no
-- maximum, and an ethereal item cannot be mended). A third leaves a long
-- stint's worth of blows before it breaks and gives her nothing.
local REPAIR_SHARE = 0.34
local REPAIR_MS = 25000 -- approach budget only; an issued repair retains its own proof window
function services.worn_out()
  if not game.stat then return nil end
  for _, item in ipairs(game.items()) do
    if item.location == 'equipped' and not item.ethereal and item.id then
      local most = game.stat('item', item.id, 73) or 0
      if most > 0 and (game.stat('item', item.id, 72) or 0) <= most * REPAIR_SHARE then return item end
    end
  end
end

function services:needs_akara(me)
  local hurt = me.life < me.max_life * 0.9 or me.mana < me.max_mana * 0.5
  return hurt or #for_sale(me) > 0 or (self:short() and spendable(me) > 0)
end

function services:needs(me)
  return self:needs_akara(me) or self.stasher:wanted(me) or (not self.repair_attempted and services.worn_out() ~= nil)
end

-- Walks to an NPC and opens their menu; returns the NPC once the menu is open.
function services:talk(me, name)
  local npc = npc_named(me, name)
  if not npc then
    -- Units are only known near the player: walk to the NPC's spawn first.
    if self.mover.status ~= 'moving' then
      local spawn = npc_spawn(name)
      if spawn then
        self.mover:to(spawn.x, spawn.y)
      else
        local x, y, w, h = map.bounds()
        self.mover:to(x + w / 2, y + h / 2)
      end
    end
    self.mover:tick()
    return nil
  end
  if self.conversation_npc ~= npc.id then self.conversation = nil end
  local dialog = town.dialog(npc)
  if dialog == 'speech' then
    if self.conversation then self.conversation:tick() end
    -- The native handler checks the speaker again and cannot open the pause menu.
    if town.dismiss(npc) then self.conversation = nil end
    return nil
  end
  if dialog == 'menu' or dialog == 'shop' then
    if self.conversation then self.conversation:tick() end
    self.conversation = nil
    self.menu_seen = true
    return npc
  end
  if game.ui('npc_menu') or game.ui('npc_shop') then
    town.close() -- a different NPC owns this menu
    self.conversation = nil
    return nil
  end
  if self.conversation then
    local state, why = self.conversation:tick()
    if state == 'failed' then error('services: conversation with ' .. name .. ': ' .. why) end
    if state == 'done' then self.conversation = nil end -- speech may end before dismissal
    return nil
  end
  if world.distance(me, npc) > TALK_RANGE then
    if self.mover.status ~= 'moving' or now() - (self.planned or 0) > 2000 then
      self.mover:to(npc.x, npc.y)
      self.planned = now()
    end
    self.mover:tick()
  elseif act.ready() then
    self.talked_at, self.menu_seen, self.conversation_npc = now(), false, npc.id
    self.conversation = action.new {
      name = 'talk to ' .. name,
      send = function() intent.purpose, intent.step = 'errand:npc', nil; return act.interact(npc) end,
      done = function() return town.dialog(npc) ~= nil end,
      busy = function() return action.interacting(1, npc.id) end,
      limit = math.ceil(world.distance(me, npc) / WALK_SPEED * 25) + 10,
      seen = function()
        local current=game.me()
        return string.format('npc=%s dialog=%s mode=%s distance=%.1f target=%s,%s',
          tostring(npc.id),tostring((town.dialog(npc))),tostring(current.mode),world.distance(current,npc),
          tostring(current.target_x),tostring(current.target_y))
      end,
    }
    self.conversation:tick()
  end
  return nil
end

-- Keep ownership and balance replies together: neither alone licenses another trade.
-- The same shelf item again (a second potion of a kind: the vendor's copy keeps
-- its id) is an identical request, which the sender drops within TRADE_MS of
-- the last; until then nothing is sent and the caller comes back next tick.
-- Any other trade goes at once.
function services:purchase(me, item, price, kind, count)
  if self.traded_id == item.id and self.traded_at and now() - self.traded_at < TRADE_MS then return end
  self.traded_id = item.id
  local p = { kind = kind, count = count, balance = self:funds(me) - price }
  p.action = action.new {
    name = 'buy ' .. kind,
    busy = function() return p.received end,
    limit = GOLD_SETTLE_FRAMES,
    send = function() p.mark = trade_mark(); town.buy(self.akara, item) end,
    broken = function()
      local answer = trade_answer(p.mark)
      if answer and answer.operation == 0 then return 'the vendor refused it (result ' .. tostring(answer.result) .. ')' end
    end,
    done = function()
      local owned = (kind == 'tsc' or kind == 'isc' or kind == 'ibk') and scrolls(kind) or carried(kind)
      p.received = p.received or owned > count
      if not p.received then return false end
      local answer = trade_answer(p.mark)
      if answer and (answer.operation == 4 or answer.operation == 5) then
        self:answered(answer, p.balance - answer.gold)
        return true
      end
      return spendable(game.me()) <= p.balance
    end,
    seen = function() return 'kind=' .. kind .. ' item=' .. tostring(p.received or false) .. ' gold=' .. spendable(game.me()) .. '/' .. p.balance end,
  }
  self.buy_pending, self.traded_at = p, now()
  p.action:tick()
end

function services:finish(step)
  print('services: close (' .. step .. ')')
  self.closing = action.new {
    name = 'close vendor',
    send = function() town.close() end,
    done = function() return not game.ui('npc_menu') and not game.ui('npc_shop') end,
    seen = function() return 'menu=' .. tostring(game.ui('npc_menu')) .. ' shop=' .. tostring(game.ui('npc_shop')) end,
  }
  self.step = step
  self.closing:tick()
  return 'busy'
end

function services:open_shop(npc)
  self.opening = self.opening or action.new {
    name = 'open vendor shop',
    send = function() town.trade(npc) end,
    done = function() return game.ui('npc_shop') end,
    seen = function() return 'menu=' .. tostring(game.ui('npc_menu')) .. ' shop=' .. tostring(game.ui('npc_shop')) end,
  }
  local status, why = self.opening:tick()
  if status == 'pending' then return false end
  self.opening = nil
  if status == 'failed' then error('services: ' .. why) end
  return true
end

-- Repair is optional once a visit; an ended attempt is not proof of mending.
function services:record_repair(status, why)
  self.repair_attempted = true
  self.repaired = status == 'done'
  self.repair_failure = status == 'failed' and tostring(why) or nil
  self.repair_pending = nil
  if self.repair_failure then print('services: repair failed: ' .. self.repair_failure) end
end

function services:tick(me)
  supplies.upkeep(me)
  local cursor,status,why=supplies.cursor_owned(me)
  if cursor then
    if me.in_town and status=='failed' then error('services: unresolved potion cursor: '..tostring(why)) end
    return 'busy'
  end
  if not me.in_town then return 'done' end
  self.started = self.started or now()
  if self.closing then
    local status, why = self.closing:tick()
    if status == 'pending' then return 'busy' end
    self.closing = nil
    if status == 'failed' then error('services: cannot close vendor: ' .. why) end
    if self.step == 'done' then return 'done' end
  end
  -- Trade can close the menu before its shop appears; poll the outstanding
  -- request before talk() asks for a menu again.
  if self.opening then
    local status, why = self.opening:tick()
    if status == 'pending' then return 'busy' end
    self.opening = nil
    if status == 'failed' then error('services: cannot open vendor: ' .. why) end
    if self.step == 'akara' then self.step = 'sell' end
  end
  if now() - self.started > VISIT_TIMEOUT then
    local settling = self.stasher:settle(me, true)
    if settling == 'failed' then error('services: stash cursor recovery failed') end
    if settling then return settling end
    if self.repair_pending then
      local status, why = self.repair_pending:tick()
      if status == 'pending' then return 'busy' end
      self:record_repair(status, why)
    end
    -- Stop starting work, but settle every request already owned before teardown.
    local pending = { self.buy_pending and self.buy_pending.action,
      self.sell_pending and self.sell_pending.action, self.upgrade_pending,
      self.belt_pending and self.belt_pending.action,
      self.panel_close, self.stasher.gold_pending, self.stasher.opening, self.stasher.closing }
    for _, request in pairs(pending) do
      local status, why = request:tick()
      if status == 'pending' then return 'busy' end
      if status == 'failed' then error('services: unfinished request at visit timeout: ' .. tostring(why)) end
    end
    local status = self.stasher:finish()
    if status == 'failed' then error('services: stash closure failed at visit timeout') end
    if status == 'busy' then return 'busy' end
    print('services: visit timed out')
    return self:finish('done')
  end

  if self.step == 'start' then
    self.step = self:needs_akara(me) and 'akara' or 'belt'
  end

  if self.step == 'akara' then
    if not self:needs_akara(me) then
      -- Talking healed us and there is nothing to trade. But she has been
      -- spoken to, and until her menu has come up and been closed the
      -- conversation is still on: on a first meeting she gives the Den's
      -- speech, and with that left running the character answered nothing
      -- for forty seconds, the portal she had come to town for included.
      -- talk() skips the speech and sees the menu up; finish() closes it.
      if self.talked_at and not self.menu_seen and not self:talk(me, 'Akara') then return 'busy' end
      return self:finish('belt')
    end
    local akara = self:talk(me, 'Akara')
    if not akara then return 'busy' end
    self.akara = akara
    if #for_sale(me) == 0 and not (self:short() and spendable(me) > 0) then return self:finish('belt') end
    if self.opening or not game.ui('npc_shop') then
      print('services: trade')
      if not self:open_shop(akara) then return 'busy' end
    end
    self.step = 'sell'
  end

  if self.step == 'sell' then
    self.sell_refused = self.sell_refused or {}
    if self.sell_pending then
      local p = self.sell_pending
      local status = p.action:tick()
      if status == 'pending' then return 'busy' end
      self.sell_pending = nil
      if status == 'failed' then
        if p.received then return self:finish('belt') end
        self.sell_refused[p.id] = true
      end
    end
    -- (Each sale is of another item, so none is an identical request.)
    local item
    for _, candidate in ipairs(for_sale(me)) do
      if not self.sell_refused[candidate.id] then item = candidate; break end
    end
    if item then
      local price = town.price(item, self.akara, 'sell')
      local p = { id = item.id, balance = self:funds(me) + price, stash = self:stash_known(me) }
      p.action = action.new {
        name = 'sell item',
        busy = function() return p.received end,
        limit = GOLD_SETTLE_FRAMES,
        send = function() p.mark = trade_mark(); town.sell(self.akara, item) end,
        broken = function()
          local answer = trade_answer(p.mark)
          if answer and answer.operation == 0 then return 'the vendor refused it (result ' .. tostring(answer.result) .. ')' end
        end,
        done = function()
          local present = false
          for _, owned in ipairs(game.items()) do
            if owned.id == p.id then present = true; break end
          end
          p.received = p.received or not present
          if not p.received then return false end
          -- What she was paid is in the answer: a vendor may pay less than
          -- the quote (SUNITNPC_SellItem caps it at what he would resell for).
          local answer = trade_answer(p.mark)
          if answer and answer.operation == 3 then
            self:answered(answer, p.stash)
            return true
          end
          return spendable(game.me()) >= p.balance
        end,
        seen = function() return 'id=' .. p.id .. ' item_left=' .. tostring(p.received or false) .. ' gold=' .. spendable(game.me()) .. '/' .. p.balance end,
      }
      print(string.format('services: sell %s for %d', tostring(item.name), price))
      self.sell_pending, self.traded_at = p, now()
      p.action:tick()
      return 'busy'
    end
    self.step = 'buy'
  end

  if self.step == 'buy' then
    -- A refused purchase (full grid, unavailable stock) is skipped for this
    -- visit instead of buying it every step until the visit times out.
    self.buy_refused = self.buy_refused or {}
    if self.buy_pending then
      local p = self.buy_pending
      local status = p.action:tick()
      if status == 'pending' then return 'busy' end
      self.buy_pending = nil
      if status == 'failed' then
        if p.received then return self:finish('belt') end
        self.buy_refused[p.kind] = true
      end
    end
    if self.upgrade_pending then
      local status = self.upgrade_pending:tick()
      if status == 'pending' then return 'busy' end
      self.upgrade_pending = nil
      if status == 'failed' then return self:finish('belt') end
    end
    -- (An identical request is spaced in services:purchase; anything else goes at once.)
    local room = INVENTORY_CELLS - loot.used_cells()
    local function buy_potion(kind, target)
      if self.buy_refused[kind] or carried(kind) >= target then return false end
      local potion, price = stock_potion(self.akara, kind, self:funds(me))
      if not potion or (potion.width or 1) * (potion.height or 1) > room then return false end
      print(string.format('services: buy %s (gold %d)', tostring(potion.name), self:funds(me)))
      self:purchase(me, potion, price, kind, carried(kind))
      return true
    end
    -- A way home comes first: without a scroll every later restock is a new
    -- game and the walk back from the last waypoint, minutes against the
    -- price of two mana potions.
    local function buy_scroll(code)
      code = code or 'tsc'
      if room < 1 or self.buy_refused[code] or scrolls(code) >= (self.wanted[code] or 0) then return false end
      for _, item in ipairs(game.items(self.akara)) do
        local price = item.code == code and town.price(item, self.akara, 'buy')
        if price and price <= self:funds(me) then
          print(string.format('services: buy %s (gold %d)', tostring(item.name), self:funds(me)))
          self:purchase(me, item, price, code, scrolls(code))
          return true
        end
      end
      return false
    end
    if buy_scroll() then return 'busy' end
    -- Attack and healing reserves must survive optional travel purchases.
    local reserves_ready = true
    for _, kind in ipairs({ 'mp', 'hp' }) do
      local reserve = math.min(2, self.wanted[kind] or 0)
      if buy_potion(kind, reserve) then return 'busy' end
      if carried(kind) < reserve then reserves_ready = false end
    end
    -- Save toward the missing reserve; cheap stamina must not spend the last
    -- 25 gold each visit and prevent ever affording a 60-gold mana potion.
    if not reserves_ready then return self:finish('belt') end
    for _, prefix in ipairs(self.order) do
      if buy_potion(prefix, self:want(prefix)) then return 'busy' end
    end
    -- Last, with what is left: scrolls to read what she has found (wanted.isc).
    if buy_scroll('isc') then return 'busy' end
    -- Then, out of the gold above a restock, a weapon for her attack if the
    -- shelf has one (services.upgrade, set by the bot; the maintainer,
    -- 2026-11-15: "prioritize below restocking and higher than merc stuff").
    -- One a visit: what is bought is in her pack, not yet in her hand, and
    -- the shelf would be weighed against the old one again.
    local pick = not self.upgraded and services.upgrade and services.upgrade(self:funded(me), self.akara)
    if pick then
      print(string.format('services: buy %s for %d (+%d to her attack; %d gold above a restock)',
        tostring(pick.item.name), pick.price, pick.adds, pick.spare))
      local had = {}
      for _, item in ipairs(game.items()) do had[item.id] = true end
      self.upgraded = true
      local balance, arrived, mark = self:funds(me) - pick.price, false, nil
      self.upgrade_pending = action.new {
        name = 'buy attack staff',
        busy = function() return arrived end,
        limit = GOLD_SETTLE_FRAMES,
        send = function() mark = trade_mark(); town.buy(self.akara, pick.item) end,
        broken = function()
          local answer = trade_answer(mark)
          if answer and answer.operation == 0 then return 'the vendor refused it (result ' .. tostring(answer.result) .. ')' end
        end,
        done = function()
          -- shortcut: receipt GUIDs are not exposed; a new matching item plus
          -- debit proves serialized purchases until concurrent arrivals need distinction.
          for _, item in ipairs(game.items()) do
            if item.location == 'container' and item.page == 0 and not had[item.id]
              and item.code == pick.item.code and item.class_id == pick.item.class_id then arrived = true; break end
          end
          if not arrived then return false end
          local answer = trade_answer(mark)
          if answer and answer.operation == 4 then
            self:answered(answer, balance - answer.gold)
            return true
          end
          return spendable(game.me()) <= balance
        end,
        seen = function() return 'code=' .. tostring(pick.item.code) .. ' gold=' .. spendable(game.me()) .. '/' .. balance end,
      }
      self.traded_at = now()
      self.upgrade_pending:tick()
      return 'busy'
    end
    -- And after everything, out of the gold above a restock (services.liquid,
    -- set by the bot): a tome of identify, and scrolls into it, so that what
    -- she finds is read where she stands and worn at once (the maintainer,
    -- 2026-11-15: "we probably need to keep a tome of identify on hand so we
    -- can do it on the fly"; "we can make filling our identify tome the
    -- lowest priority in a restock"; "we would buy the identify tome only if
    -- we intend to carry more than 1 scroll... if we can only afford to buy 1
    -- scroll, but not a tome, then just take the single scroll"). The tome is
    -- bought once it and two scrolls can be paid for.
    local liquid = services.liquid and services.liquid(self:funded(me)) or 0
    local tome
    for _, item in ipairs(game.items()) do
      if item.location == 'container' and item.page == 0 and item.code == 'ibk' then tome = item end
    end
    local shelf = {}
    for _, item in ipairs(game.items(self.akara)) do
      if (item.code == 'ibk' or item.code == 'isc') and not shelf[item.code] then
        shelf[item.code] = { item = item, gold = town.price(item, self.akara, 'buy') }
      end
    end
    local code
    if tome then
      if (tome.quantity or 0) < (tome.max_stack or 20) and shelf.isc and shelf.isc.gold <= liquid then code = 'isc' end
    elseif shelf.ibk and shelf.isc and room >= 2 and liquid >= shelf.ibk.gold + 2 * shelf.isc.gold then
      code = 'ibk'
    end
    if code and not self.buy_refused[code] then
      print(string.format('services: buy %s (%d gold above a restock)', tostring(shelf[code].item.name), liquid))
      self:purchase(me, shelf[code].item, shelf[code].gold, code, scrolls(code))
      return 'busy'
    end
    return self:finish('belt')
  end

  -- The smith, when something she wears is wearing out: once a visit, after
  -- Akara's business, since the potions come first if the gold is short.
  if self.step == 'belt' and not self.repair_attempted and services.worn_out() then
    self.step, self.repair_since = 'repair', now()
    self.talked_at, self.menu_seen = nil, false
    print('services: ' .. tostring(services.worn_out().name) .. ' is wearing out; to Charsi')
  end
  if self.step == 'repair' then
    -- Once asked, the repair owns this state through durability and gold replies.
    if not self.repair_pending then
      if now() - self.repair_since > REPAIR_MS then
        self:record_repair('failed', 'not reached before approach deadline')
        return self:finish('belt')
      end
      local charsi = self:talk(me, 'Charsi')
      if not charsi then return 'busy' end
      if self.opening or not game.ui('npc_shop') then
        if not self:open_shop(charsi) then return 'busy' end
      end
      local worn = {}
      for _, item in ipairs(game.items()) do
        if item.location == 'equipped' and not item.ethereal then
          local most = game.stat('item', item.id, 73) or 0
          if most > 0 then worn[item.id] = most end
        end
      end
      local balance, restored = spendable(me), false
      self.repair_pending = action.new {
        name = 'repair equipment',
        busy = function() return restored end,
        limit = GOLD_SETTLE_FRAMES,
        send = function()
          local price = town.repair_all(charsi)
          balance = balance - price
          print(string.format('services: repair all for %s (gold %d)', tostring(price), spendable(me)))
        end,
        done = function()
          if not restored then
            for id, most in pairs(worn) do
              if (game.stat('item', id, 72) or 0) < most then return false end
            end
            restored = true
          end
          return spendable(game.me()) <= balance
        end,
        seen = function()
          local rows = {}
          for id, most in pairs(worn) do rows[#rows + 1] = id .. '=' .. tostring(game.stat('item', id, 72)) .. '/' .. most end
          return table.concat(rows, ',') .. ' gold=' .. spendable(game.me()) .. '/' .. balance
        end,
      }
    end
    local status, why = self.repair_pending:tick()
    if status == 'pending' then return 'busy' end
    self:record_repair(status, why)
    return self:finish('belt')
  end

  if self.step == 'belt' then
    -- A refused kind blocks further transfers this pass, even with an equipped belt.
    self.belt_attempted = self.belt_attempted or {}
    self.belt_refused = self.belt_refused or {}
    if not self.logged_panels then
      local panels = { 'npc_menu', 'npc_shop', 'inventory', 'character',
        'skill_tree', 'skill_select', 'chat', 'quests', 'waypoint', 'stash',
        'cube', 'message_log', 'escape_menu', 'belt_rows' }
      self.panel_close = self.panel_close or action.new {
        name = 'close town panels',
        send = function()
          if game.ui('npc_menu') or game.ui('npc_shop') then town.close()
          end
          for _, panel in ipairs({ 'stash', 'inventory', 'belt_rows' }) do
            if game.ui(panel) then act.close_panel(panel) end
          end
        end,
        done = function()
          for _, name in ipairs(panels) do if game.ui(name) then return false end end
          return true
        end,
      }
      local status, why = self.panel_close:tick()
      if status == 'pending' then return 'busy' end
      if status == 'failed' then error('services: cannot close town panels: ' .. why) end
      self.logged_panels = true
    end
    local items = game.items()
    local belt_status,belt_receipt=supplies.poll(me,'belt')
    if belt_status=='pending' then return 'busy' end
    if self.belt_pending then
      if belt_status=='failed' then self.belt_refused[self.belt_pending.kind]=true end
      self.belt_pending=nil
    end
    for _, item in ipairs(items) do
      local kind = potion_kind(item)
      if supplies.available(item,me) and item.location == 'container' and item.page == 0 and not self.belt_attempted[item.id]
        and not self.belt_refused[kind]
        and now() >= (self.belted[item.id] or 0)
        and (kind == 'hp' or kind == 'mp' or kind == 'rv') and game.belt_slot(item) ~= nil then
        self.belt_attempted[item.id] = true
        self.belted[item.id] = now() + BELT_RETRY_MS
        self.belt_pending={id=item.id,kind=kind}
        print('services: belt '..tostring(item.name))
        local accepted=supplies.belt(me,item)
        if not accepted then self.belt_refused[kind]=true end
        return 'busy'
      end
    end
    self.belt_attempted = nil
    self.belt_refused = nil
    self.step = 'stash'
  end

  if self.step == 'stash' then
    -- Keepers (runes) and gold go to the stash: the inventory stays free for
    -- loot and a death costs no banked gold.
    if not self.stasher:wanted(me) and not game.ui('stash') then return 'done' end
    local status = self.stasher:tick(me)
    if status == 'failed' then error('services: stash cursor recovery failed') end
    if status == 'done' then return 'done' end
    return 'busy'
  end
  return 'busy'
end

return services
