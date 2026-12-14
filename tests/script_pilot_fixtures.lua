-- The pilot's M0 fixtures: the ten facts of scripts/pilot/DESIGN.md section 8,
-- driven through the reused libraries with deterministic client replies; and the
-- facts that live in the driver (1, 2, 4 and 10) through both real dispatchers,
-- game/act1.lua and game/pilot.lua, frame by frame (tests/pilot_world.lua: the
-- real tick, machine, receipt library and on_game_end, one fresh load of every
-- module per run). Each case asserts what was asked of the game (count and
-- order), who owns the request, and what proves its effect, with a message that
-- names its fact: work/m0-mutants/mutate.py requires each planted fault to fail
-- the assertion it names. Cases already asserted by another test are not
-- repeated here: scripts/pilot/ADAPTER.md lists them per fact.
--
-- Run in a Lua state of its own (tests/script_host.cpp). Everything this file
-- requires resolves through 'scripts/?.lua' relative to the working directory,
-- so a planted fault is tried by running the host test from a copy of the tree
-- whose library holds the bug.
package.path = 'scripts/?.lua;' .. package.path

local real_print = print
local log = {}
print = function(...)
  local parts = {}
  for i = 1, select('#', ...) do parts[i] = tostring((select(i, ...))) end
  log[#log + 1] = table.concat(parts, '\t')
end
local function logged(pattern)
  for _, line in ipairs(log) do if line:find(pattern, 1, true) then return true end end
  return false
end

-- One game clock for every case: 40 ms a frame, as charon.now() counts in play.
local clock = { t = 10000, frame = 1, epoch = 1 }
local function advance(frames)
  frames = frames or 1
  clock.t, clock.frame = clock.t + 40 * frames, clock.frame + frames
end
local data
local function fresh_world(me)
  data = {}
  clock.epoch = clock.epoch + 1
  charon = { now = function() return clock.t end, frame = function() return clock.frame end,
    game_id = function() return clock.epoch end }
  store = { get = function(k) return data[k] end, set = function(k, v) data[k] = v end }
  return me
end
local function noop() end

------------------------------------------------------------------------------
-- Fact 3. A waypoint the map lists in a room that is shown but not filled
-- differs from a filled room without the object: a bounded step away and back,
-- and proof that the room was filled, before retrying (lib/roomsetup).
------------------------------------------------------------------------------
local function room_world(me, w)
  w.sent = { moves = 0 }
  game = { me = function() return me end, units = function() return {} end }
  act = { ready = function() return true end, move = function(x, y) w.sent.moves = w.sent.moves + 1; w.sent.x, w.sent.y = x, y end }
  map = {
    room_state = function(x, y)
      if x >= w.room.x and x < w.room.x + w.room.width and y >= w.room.y and y < w.room.y + w.room.height then
        return { live = true, near = w.near, level = 33, x = w.room.x, y = w.room.y, width = w.room.width,
          height = w.room.height, units = { object = w.objects } }
      end
    end,
    fresh_room = function() return w.fresh end,
    rooms_shown = function() return w.shown end,
    presets = function() return { { type = 'object', class_id = 237, x = 105, y = 105 } } end,
    path = function(x, y) return { { x = math.floor(x), y = math.floor(y) } } end,
    walkable = function() return true end, invalidate = noop,
  }
  return w
end
do -- stale: rooms shown before the trip and objects in a room not shown to her prove nothing
  local me = fresh_world({ x = 104, y = 104, area = 33, mode = 1, stamina = 20, max_stamina = 20 })
  local w = room_world(me, { room = { x = 100, y = 100, width = 10, height = 10 }, near = true, objects = 0,
    shown = 7, fresh = { center_x = 140, center_y = 104, neighbour_x = 150, neighbour_y = 100 } })
  package.loaded['lib.roomsetup'] = nil
  local roomsetup = require 'lib.roomsetup'
  local spot = { x = 105, y = 105 }
  assert(roomsetup.unfilled(spot), 'fact 3: shown, listed, and none held: unfilled')
  local trip = roomsetup.new(spot)
  assert(trip:tick() == 'pending' and trip.stage == 'out' and w.sent.moves == 1, 'fact 3: one step out')
  for _ = 1, 5 do
    advance(1); me.x = me.x + 3
    assert(trip:tick() == 'pending' and trip.stage == 'out',
      'fact 3: the rooms already shown before she set out are no news')
  end
  w.near, w.objects = false, 4 -- objects reported for the room while it is not shown to her
  advance(1)
  assert(trip:tick() == 'pending' and trip.stage == 'out', 'fact 3: objects in a room not shown to her prove no fill')
  w.near = true; w.shown = 8; advance(1)
  assert(trip:tick() == 'done', 'fact 3: the room shown to her with its objects proves the fill')
end
do -- preempted and late: combat holds the frames, and the fill comes meanwhile
  local me = fresh_world({ x = 104, y = 104, area = 33, mode = 1, stamina = 20, max_stamina = 20 })
  local w = room_world(me, { room = { x = 100, y = 100, width = 10, height = 10 }, near = true, objects = 0,
    shown = 3, fresh = { center_x = 140, center_y = 104, neighbour_x = 150, neighbour_y = 100 } })
  local roomsetup = require 'lib.roomsetup'
  local trip = roomsetup.new({ x = 105, y = 105 })
  assert(trip:tick() == 'pending' and w.sent.moves == 1)
  w.shown = 4; me.x = 120; advance(1)
  assert(trip:tick() == 'pending' and trip.stage == 'back', 'fact 3: a newly shown room turns her back')
  local moves = w.sent.moves
  advance(60); me.x, me.y = 131, 96 -- a fight took sixty frames and moved her
  w.objects = 2
  assert(trip:tick() == 'done' and w.sent.moves == moves,
    'fact 3: the fill seen after the fight is proof enough; no further step is asked')
end

------------------------------------------------------------------------------
-- Fact 5. Admission proves neither displacement nor the exact goal. The stall
-- clock starts on the first admitted movement after combat releases
-- ownership, and an unchanged resend cannot reset it. A fresh exact arrival
-- retires the request (lib/move).
------------------------------------------------------------------------------
local function move_world(me, s)
  s.calls = {}
  game = { me = function() return me end, units = function() return {} end, motion = s.motion }
  map = { invalidate = noop, path = function(x, y) return { { x = x, y = y } } end }
  act = { ready = function() return s.ready ~= false end,
    move = function(x, y) s.calls[#s.calls + 1] = { x = x, y = y, at = clock.t } return s.accepted ~= false end }
  return s
end
do -- late: the first displacement comes just inside the window; the exact cell retires the request
  local me = fresh_world({ x = 0.5, y = 0.5, area = 1, mode = 3, id = 8, stamina = 20, max_stamina = 20 })
  local s = move_world(me, {})
  s.motion = function() return { frame = clock.frame, player_id = me.id, active = true, mode = me.mode,
    goal_x = 12, goal_y = 0, pending_action = 0, queued_action = 0 } end
  game.motion = s.motion
  package.loaded['lib.move'] = nil
  local move = require 'lib.move'
  local mover = move.new()
  mover:to(12, 0)
  assert(mover:tick() == 'moving' and #s.calls == 1, 'fact 5: one coordinate request')
  local admitted = mover.progress_at
  for _ = 1, 36 do advance(1); mover:tick() end -- 1,440 ms with her matching motion and no displacement
  assert(#s.calls == 1 and mover.progress_at == admitted and mover.replans == 0,
    'fact 5: admission alone is no progress, and an active matching motion asks nothing more')
  me.x = 2.5; advance(1); mover:tick()
  assert(mover.progress_at == clock.t and mover.replans == 0,
    'fact 5: a displacement seen late but inside the window is progress')
  for _ = 1, 20 do advance(1); me.x = me.x + 0.45; mover:tick() end
  me.x = 12.5; advance(1)
  assert(mover:tick() == 'arrived' and #s.calls == 1, 'fact 5: the exact cell reached is the arrival, from one request')
  me.mode = 1; advance(10)
  assert(mover:tick() == 'arrived' and #s.calls == 1, 'fact 5: an arrival retires the request: nothing is resent')
end
do -- stale: a motion snapshot from an earlier frame does not stand for the admitted leg
  local me = fresh_world({ x = 0.5, y = 0.5, area = 1, mode = 3, id = 8, stamina = 20, max_stamina = 20 })
  local s = move_world(me, {})
  local behind = 0
  game.motion = function() return { frame = clock.frame - behind, player_id = me.id, active = true, mode = me.mode,
    goal_x = 20, goal_y = 0, pending_action = 0, queued_action = 0 } end
  local move = require 'lib.move'
  local mover = move.new()
  mover:to(20, 0); mover:tick()
  for _ = 1, 26 do advance(1); me.x = me.x + 0.3; mover:tick() end
  assert(#s.calls == 1, 'fact 5: the live matching motion of this frame retains the leg past the resend interval')
  behind = 1; advance(1); me.x = me.x + 0.3; mover:tick()
  assert(#s.calls == 2, 'fact 5: a snapshot from an earlier frame is no evidence: the leg is asked again')
end

------------------------------------------------------------------------------
-- Fact 7, the Lua side. Identical sends are suppressed on the game-paced clock
-- (200 ms in general). A late effect prevents a resend. Distinct trades need
-- no such delay. (The clock itself: tests/frame_wait.cpp.)
------------------------------------------------------------------------------
local function shop_world(me, w)
  w.sent, w.events, w.seq = { buy = 0 }, {}, 0
  game = { me = function() return me end, items = function(npc) return npc and w.shelf or w.items end,
    ui = function(name) return (w.ui or {})[name] or false end, stat = function() return 0 end,
    belt_slot = function() return 0 end,
    trade_trace = function(limit) if limit == 0 then return {}, 0, w.seq end return w.events, 0, w.seq end }
  town = { close = noop, price = function(item) return item.price or 60 end,
    buy = function(_, item) w.sent.buy = w.sent.buy + 1; w.sent.last = item.id; w.sent.at = clock.t end }
  act = { to_belt = function() return true end, close_panel = noop }
  function w.answer(operation, result, gold)
    w.seq = w.seq + 1
    w.events[#w.events + 1] = { sequence = w.seq, direction = 'in', opcode = 0x2A, operation = operation,
      result = result, gold = gold }
  end
  return w
end
local function potion(id, code) return { id = id, code = code, class_id = 5, location = 'container', page = 0, width = 1, height = 1 } end
do -- distinct trades go at once; the same shelf item again waits out the sender's window
  local me = fresh_world({ in_town = true, alive = true, gold = 1000, stash_gold = 0, life = 40, max_life = 40,
    mana = 40, max_mana = 40, x = 0, y = 0, id = 7, name = 'Fixture' })
  local w = shop_world(me, { items = {}, shelf = { potion(41, 'mp1'), potion(40, 'hp1') } })
  local services = require 'lib.services'
  local v = services.new({ mp = 1, hp = 1 }, { 'mp', 'hp' })
  v.step, v.akara = 'buy', { id = 90 }
  v.stasher = { wanted = function() return false end, settle = noop, finish = function() return 'done' end }
  assert(v:tick(me) == 'busy' and w.sent.buy == 1 and w.sent.last == 41, 'fact 7: the first trade is sent')
  local first_at = w.sent.at
  w.items = { potion(51, 'mp1') }; w.answer(4, 0, 940)
  advance(1)
  assert(v:tick(me) == 'busy' and w.sent.buy == 2 and w.sent.last == 40 and w.sent.at - first_at == 40,
    'fact 7: a different item is bought on the frame the first is proved, with no sender delay')
end
do -- move: an idle admitted leg is not resent inside the window, and is resent once after it
  local me = fresh_world({ x = 0.5, y = 0.5, area = 1, mode = 1, stamina = 20, max_stamina = 20 })
  local s = move_world(me, {})
  local move = require 'lib.move'
  local mover = move.new()
  mover:to(20, 0); mover:tick()
  assert(#s.calls == 1)
  for _ = 1, 6 do advance(1); mover:tick() end -- 240 ms
  assert(#s.calls == 1, 'fact 7: the same coordinate request is not repeated within the sender window')
  advance(1); mover:tick()
  assert(#s.calls == 2 and s.calls[2].at - s.calls[1].at == 280, 'fact 7: and is repeated once past it')
end

------------------------------------------------------------------------------
-- Fact 8, the Lua side. A drink can leave belt slots unsettled. A refill waits
-- for its own eligibility and proves the exact item. A native refusal sends
-- nothing. (BeltSlots::Find and its guard: tests/script_host.cpp.)
------------------------------------------------------------------------------
local function belt_world(me, w)
  w.sent = { belt = 0 }
  game = { me = function() return me end, items = function() return w.items end, state = function() return false end,
    belt_slot = function(item) if w.eligible then return w.eligible(item) end return 0 end,
    units = function() return {} end, skills = function() return {} end }
  town = { mercenary = function() return nil end }
  act = { ready = function() return true end,
    to_belt = function(item) w.sent.belt = w.sent.belt + 1; w.sent.last = item.id; return w.refuse ~= true end }
  return w
end
do -- refused natively: no durable request, and the next try comes after a short pause, not a flood
  local me = fresh_world({ id = 7, name = 'Fixture', alive = true, in_town = false, x = 0, y = 0,
    life = 40, max_life = 40, mana = 40, max_mana = 40 })
  local w = belt_world(me, { items = { potion(300, 'hp1') } })
  local supplies = require 'lib.supplies'
  local combat = require('lib.combat').new({ range = 7 })
  w.eligible = function() return nil end -- a column still settling after a drink: no slot for it
  combat:refill_belt(me)
  assert(w.sent.belt == 0 and supplies.outstanding(me, 'belt') == 0, 'fact 8: no slot, no request')
  w.eligible, w.refuse = nil, true
  advance(76) -- past the refill pacing
  combat:refill_belt(me)
  assert(w.sent.belt == 1 and supplies.outstanding(me, 'belt') == 0 and supplies.available(w.items[1], me),
    'fact 8: a native refusal leaves no request and no reservation behind')
  for _ = 1, 4 do advance(1); combat:refill_belt(me) end
  assert(w.sent.belt == 1, 'fact 8: the refused transfer is not asked again at once')
  w.refuse = false; advance(1); combat:refill_belt(me)
  assert(w.sent.belt == 2 and supplies.outstanding(me, 'belt') == 1, 'fact 8: asked again after the short pause')
  w.items = { { id = 301, code = 'hp1', class_id = 5, location = 'belt', page = 0 } }
  advance(1)
  assert(supplies.poll(me, 'belt') == 'pending', 'fact 8: another potion arriving in the belt is not this one')
  w.items = { { id = 300, code = 'hp1', class_id = 5, location = 'belt', page = 0 } }
  advance(1)
  local state, receipt = supplies.poll(me, 'belt')
  assert(state == 'done' and receipt.id == 300 and not receipt.consumed and w.sent.belt == 2,
    'fact 8: the exact item in the belt proves the transfer')
end
do -- preempted: death while a transfer is pending fails it without a resend
  local me = fresh_world({ id = 7, name = 'Fixture', alive = true, in_town = false, x = 0, y = 0,
    life = 40, max_life = 40, mana = 40, max_mana = 40 })
  local w = belt_world(me, { items = { potion(310, 'mp1') } })
  local supplies = require 'lib.supplies'
  assert(supplies.belt(me, w.items[1]) and w.sent.belt == 1)
  me.alive = false; advance(1)
  assert(supplies.poll(me, 'belt') == 'failed' and w.sent.belt == 1, 'fact 8: death retires the transfer')
  w.items[1].location = 'belt'; advance(1)
  assert(supplies.poll(me, 'belt') == 'failed' and w.sent.belt == 1,
    'fact 8: a late belt placement after death is not credited to the retired request')
end

do -- the slot (an open gap, stated as today's behaviour): attempt and admission apart, then where it lands
  local me = fresh_world({ id = 7, name = 'Fixture', alive = true, in_town = false, x = 0, y = 0,
    life = 40, max_life = 40, mana = 40, max_mana = 40 })
  local w = belt_world(me, { items = { potion(320, 'hp1') } })
  local supplies = require 'lib.supplies'
  w.refuse = true
  assert(not supplies.belt(me, w.items[1]) and w.sent.belt == 1 and supplies.outstanding(me, 'belt') == 0,
    'fact 8: an attempt the binding refuses is not an admission')
  w.refuse = false; advance(10)
  local predicted = game.belt_slot(w.items[1]) -- the slot the native guard saw at admission (0)
  assert(supplies.belt(me, w.items[1]) and w.sent.belt == 2 and supplies.outstanding(me, 'belt') == 1,
    'fact 8: the admitted transfer is a durable request')
  w.items = { { id = 321, code = 'hp1', class_id = 5, location = 'belt', page = 0, grid_x = predicted },
    { id = 320, code = 'hp1', class_id = 5, location = 'container', page = 0 } }
  advance(1)
  assert(supplies.poll(me, 'belt') == 'pending', 'fact 8: another potion in the predicted slot is not this one')
  w.items = { { id = 320, code = 'hp1', class_id = 5, location = 'belt', page = 0, grid_x = predicted + 4 } }
  advance(1)
  local state, receipt = supplies.poll(me, 'belt')
  -- Today the receipt proves the exact item in the belt, in whatever slot: the wrong slot is
  -- credited (ADAPTER.md section 8, open gap; the server chooses the slot, ActToBelt sends the id).
  assert(state == 'done' and receipt.id == 320 and w.sent.belt == 2,
    'fact 8 (open gap): the exact item in another slot than the one predicted is credited today')
end

------------------------------------------------------------------------------
-- Fact 6. Doors and breakables: the shared library suite, named here so that its
-- planted fault is attributed to this block (the same cases run again under
-- tests/script_libraries.lua; they are the only coverage of the mechanic).
------------------------------------------------------------------------------
do
  local ok, err = pcall(dofile, 'tests/script_move.lua')
  if not ok then error('fact 6: ' .. tostring(err), 0) end
end

------------------------------------------------------------------------------
-- Fact 9. A trade is proved by the vendor's answer and the item's effect, with
-- gold reconciled while the stat lags. A refusal or an unrelated arrival in the
-- inventory grants no spendable money.
------------------------------------------------------------------------------
do
  local function shop()
    local me = fresh_world({ in_town = true, alive = true, gold = 1000, stash_gold = 0, life = 40, max_life = 40,
      mana = 40, max_mana = 40, x = 0, y = 0, id = 7, name = 'Fixture' })
    local w = shop_world(me, { items = {}, shelf = { potion(41, 'mp1') } })
    local services = require 'lib.services'
    local v = services.new({ mp = 2 }, { 'mp' })
    v.step, v.akara = 'buy', { id = 90 }
    v.stasher = { wanted = function() return false end, settle = noop, finish = function() return 'done' end }
    return me, w, v
  end
  -- refused: the answer says no; her money is what the stats say
  local me, w, v = shop()
  v:tick(me)
  local p = v.buy_pending
  w.answer(0, 12, 1000); advance(1); v:tick(me)
  assert(p.action.state == 'failed' and v:funds(me) == 1000 and not v.ledger,
    'fact 9: a refusal grants no spendable money')
  -- unrelated arrival: another item comes, no answer, no debit
  me, w, v = shop()
  v:tick(me)
  p = v.buy_pending
  w.items = { potion(77, 'hp1') }
  for _ = 1, 10 do advance(1); assert(v:tick(me) == 'busy' and v:funds(me) == 1000) end
  advance(1); v:tick(me)
  assert(p.action.state == 'failed' and w.sent.buy == 1 and v:funds(me) == 1000,
    'fact 9: an unrelated arrival proves no purchase and grants no money')
  -- stale: answers to earlier trades, already in the trace when this one is asked
  me, w, v = shop()
  w.answer(0, 10, 1000); w.answer(4, 0, 500)
  v:tick(me)
  p = v.buy_pending
  advance(1); v:tick(me)
  assert(p.action.state == 'pending' and v:funds(me) == 1000 and not v.ledger,
    'fact 9: answers older than the request neither refuse nor prove it, and move no money')
  -- late: the answer and the item come on a later frame; the money follows the answer until the stat agrees
  w.items = { potion(52, 'mp1') }; w.answer(4, 0, 940); advance(3); v:tick(me)
  assert(p.action.state == 'done' and v:funds(me) == 940 and me.gold == 1000,
    'fact 9: the late answer proves the trade and its gold stands while the stat lags')
  me.gold = 940; advance(1)
  assert(v:funds(me) == 940 and not v.ledger, 'fact 9: once the stat agrees it is the gold again')
end

print = real_print
dofile('tests/script_pilot_dispatch.lua')
dofile('tests/script_pilot_paths.lua')
print('pilot M0 fixtures passed')
