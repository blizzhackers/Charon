-- Keeps items and gold in the stash during a town visit, one step per tick.
--
--   local stash = require('lib.stash').new(function(item) return is_rune(item) end, 2000)
--   if stash:wanted(me) then local status = stash:tick(me) end  -- 'busy', 'done', 'failed'
--
-- Gold: a death drops the gold carried, but not the stash's, and vendors take
-- stash gold. Carried gold above `float` is deposited.
--
-- Walks to the stash (Objects.txt operate function 32), opens it, then for
-- each wanted inventory item: lift it onto the cursor, drop it into the first
-- free stash cell it fits. An item the server will not place goes back to the
-- inventory cell it came from, so nothing is left on the cursor.

local move = require 'lib.move'
local world = require 'lib.world'
local action = require 'lib.action'
local supplies = require 'lib.supplies'
local intent = require 'lib.intent'

local stash = {}
stash.__index = stash

local OPEN_STASH = 32    -- Objects.txt OperateFn
local TIMEOUT_MS = 40000
local RECOVERY_MS = 10000 -- stop with an error if our cursor item cannot be placed
local GOLD_SETTLE_FRAMES = 20 + 10 -- vitals sync cycle plus delivery, as in services
local WALK_SPEED = 9.4 -- measured walking subtiles/second, as for waypoint interactions
local REACH = 4

local GOLD_SLACK = 200   -- do not walk to the stash for less than this

function stash.new(keep, float)
  return setmetatable({ keep = keep, float = float or 0, mover = move.new({purpose = 'errand:stash'}), full = {} }, stash)
end

-- Gold to move: 'deposit' and the amount, or nil.
function stash:gold_move(me)
  if me.gold > self.float + GOLD_SLACK then return 'deposit', me.gold - self.float end
end

-- Whether a stash visit has anything to do.
function stash:wanted(me)
  return self.held ~= nil or self.closing ~= nil or self.opening ~= nil or self.gold_pending ~= nil
    or self:pending() ~= nil or self:gold_move(me) ~= nil
end

-- Inventory items to store (page 0 only), largest first so they find room.
function stash:pending()
  local list = {}
  for _, item in ipairs(game.items()) do
    if item.location == 'container' and item.page == 0 and not self.full[item.id] and self.keep(item) then
      list[#list + 1] = item
    end
  end
  table.sort(list, function(a, b) return (a.width or 1) * (a.height or 1) > (b.width or 1) * (b.height or 1) end)
  return list[1] and list or nil
end

-- First free stash cell for a w x h item, or nil. The stash is 6 x 8 in an
-- expansion game, 6 x 4 in classic.
local function free_cell(w, h)
  local cols, rows = 6, game.me().expansion and 8 or 4
  local used = {}
  for _, item in ipairs(game.items()) do
    if item.location == 'container' and item.page == 4 and item.grid_x then
      for dy = 0, (item.height or 1) - 1 do
        for dx = 0, (item.width or 1) - 1 do used[(item.grid_y + dy) * cols + item.grid_x + dx] = true end
      end
    end
  end
  for y = 0, rows - h do
    for x = 0, cols - w do
      local fits = true
      for dy = 0, h - 1 do
        for dx = 0, w - 1 do
          if used[(y + dy) * cols + x + dx] then fits = false end
        end
      end
      if fits then return x, y end
    end
  end
end

local function stash_object(me)
  return world.nearest(game.units('object'), me, function(o) return o.operate == OPEN_STASH end)
end

local function stash_spawn()
  for _, preset in ipairs(map.presets()) do
    if preset.type == 'object' then
      local info = game.object_info(preset.class_id)
      if info and info.operate == OPEN_STASH then return preset end
    end
  end
end

local function owned(id)
  for _, item in ipairs(game.items()) do
    if item.id == id then return item end
  end
end

local function at(item, page, x, y)
  return item and item.location == 'container' and item.page == page
    and item.grid_x == x and item.grid_y == y
end

function stash:placement(where, x, y)
  local held = self.held
  self.placing = action.new {
    name = 'stash item to ' .. where,
    ready = function()
      local item = owned(held.id)
      return item and item.location == 'cursor' and (where == 'inventory' or game.ui('stash')),
        'our item is not on the cursor or stash is closed'
    end,
    send = function() return act.place_item(held, where, x, y) end,
    done = function() return at(owned(held.id), where == 'stash' and 4 or 0, x, y) end,
    seen = function()
      local item = owned(held.id)
      return 'item=' .. held.id .. ' location=' .. tostring(item and item.location)
        .. ' page=' .. tostring(item and item.page) .. ' grid=' .. tostring(item and item.grid_x) .. ',' .. tostring(item and item.grid_y)
    end,
  }
  self.returning = where == 'inventory'
end

-- Settle only our own lift before honoring either timeout. Inventory snapshots
-- include the cursor item, so another cursor operation is never placed by us.
function stash:settle(me, cancel)
  local held = self.held
  if not held then return nil end
  local now = charon.now()
  local item = owned(held.id)
  if self.lift then
    local status = self.lift:tick()
    if status == 'pending' then return 'busy' end
    local sent = self.lift.sends > 0
    self.lift = nil
    if status == 'failed' then
      self.full[held.id], cancel = true, true
      if not sent and at(item, 0, held.grid_x, held.grid_y) then self.held = nil; return nil end
      self.lift_failed, self.failed = true, true
    end
  end
  -- An unanswered lift is still ours: its unchanged source cannot rule out a late reply.
  if self.lift_failed then
    if not item or item.location ~= 'cursor' then return 'failed' end
    self.lift_failed, cancel = nil, true
  end
  if self.placing then
    if self.placing.state == 'failed' and self.placing.spec.done() then
      self.held, self.placing, self.returning = nil, nil, nil
      return nil
    end
    local status = self.placing:tick()
    if status == 'done' then
      self.held, self.placing, self.returning = nil, nil, nil
      return nil
    end
    if status == 'pending' then return 'busy' end
    if self.returning then return 'failed' end -- retain ownership; a late reply can still settle it
    self.placing, self.full[held.id], cancel = nil, true, true
  end
  -- A refused lift can arrive late. Once rollback is required, never try the stash again.
  cancel = cancel or self.full[held.id]
  if cancel and at(item, 0, held.grid_x, held.grid_y) then self.held = nil; return nil end
  local expired = now - self.picked_at > RECOVERY_MS
  cancel = cancel or expired
  if expired and (not item or item.location ~= 'cursor') then
    self.failed = true
    print('stash: cursor recovery failed for ' .. tostring(held.id))
    return 'failed'
  end
  if not item or item.location ~= 'cursor' then return 'busy' end
  local x, y = free_cell(held.width or 1, held.height or 1)
  if not cancel and game.ui('stash') and x then
    print('stash: placing ' .. tostring(held.id) .. ' in stash')
    self:placement('stash', x, y)
  else
    self.full[held.id] = true
    print('stash: returning ' .. tostring(held.id) .. ' to inventory')
    self:placement('inventory', held.grid_x, held.grid_y)
  end
  self.placing:tick()
  return 'busy'
end

function stash:tick(me)
  supplies.upkeep(me)
  local cursor,status,why=supplies.cursor_owned(me)
  if cursor then
    if me.in_town and status=='failed' then error('stash: unresolved potion cursor: '..tostring(why)) end
    return 'busy'
  end
  self.started = self.started or charon.now()
  local now = charon.now()
  local timed_out = now - self.started > TIMEOUT_MS
  local settling = self:settle(me, timed_out)
  if settling then return settling end
  if self.failed then return 'failed' end
  if self.closing then return self:finish() end
  if self.gold_pending then
    local status = self.gold_pending:tick()
    if status == 'pending' then return 'busy' end
    self.gold_pending = nil
    if status == 'failed' then self.failed = true; return 'failed' end
    return 'busy'
  end
  if self.opening then
    local status = self.opening:tick()
    if status == 'pending' then return 'busy' end
    self.opening = nil
    if status == 'failed' then self.failed = true; return 'failed' end
  end
  if timed_out then
    print('stash: timed out')
    return self:finish()
  end
  if not game.ui('stash') then
    if not self:wanted(me) then return self:finish() end
    local object = stash_object(me)
    local target = object or stash_spawn()
    if not target then
      print('stash: no stash in this town')
      return self:finish()
    end
    if not object or world.distance(me, object) > REACH then
      if self.mover.status ~= 'moving' then self.mover:to(target.x, target.y) end
      self.mover:tick()
      return 'busy'
    end
    if act.ready() then
      self.mover:stop()
      self.opening = action.new {
        name = 'open stash',
        send = function() intent.purpose, intent.step = 'errand:stash', nil; return act.interact(object) end,
        done = function() return game.ui('stash') end,
        busy = function() return action.interacting(2, object.id) end,
        limit = math.ceil(world.distance(me, object) / WALK_SPEED * 25) + 10,
      }
      self.opening:tick()
    end
    return 'busy'
  end

  -- Gold first, one transfer at a time; the stat updates when the server answers.
  local way, amount = self:gold_move(me)
  if way and not me.cursor_item then
    local carried, banked, received = me.gold, me.stash_gold or 0, false
    self.gold_pending = action.new {
      name = 'stash deposit gold',
      ready = function() return game.ui('stash') and not game.me().cursor_item, 'stash closed or cursor occupied' end,
      send = function() return act.transfer_gold(way, amount) end,
      done = function()
        local current = game.me()
        local debit, credit = current.gold == carried - amount, (current.stash_gold or 0) == banked + amount
        received = received or debit or credit
        return debit and credit
      end,
      busy = function() return received end,
      frames = GOLD_SETTLE_FRAMES, -- this transfer's first evidence is itself a gold reply
      limit = GOLD_SETTLE_FRAMES,
      seen = function() local current = game.me(); return 'carried=' .. current.gold .. ' stash=' .. tostring(current.stash_gold) end,
    }
    self.gold_pending:tick()
    print(string.format('stash: %s %d gold', way, amount))
    return 'busy'
  end
  if me.cursor_item then return 'busy' end -- unrelated cursor item
  local item = (self:pending() or {})[1]
  if not item then return self:finish() end
  self.held, self.picked_at = item, now
  self.lift = action.new {
    name = 'stash lift item',
    ready = function() return not game.me().cursor_item and game.ui('stash'), 'cursor occupied or stash closed' end,
    send = function() return act.pick_item(item) end,
    done = function() local current = owned(item.id); return current and current.location == 'cursor' end,
  }
  self.lift:tick()
  return 'busy'
end

function stash:finish()
  if self.held then return self:settle(game.me(), true) or self:finish() end
  if not self.closing and game.ui('stash') and not game.me().cursor_item then
    self.closing = action.new {
      name = 'close stash',
      send = function() return act.close_panel('stash') end,
      done = function() return not game.ui('stash') end,
    }
  end
  if self.closing then
    local status = self.closing:tick()
    if status == 'pending' then return 'busy' end
    if status == 'failed' then self.failed = true; return 'failed' end
    self.closing = nil
  end
  self.started, self.held = nil, nil
  self.mover:stop()
  return 'done'
end

return stash
