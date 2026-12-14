-- The Rogue's hand-over when the server would ignore it (scripts/pilot/states/gear.lua;
-- framework/script_town.cpp HirelingRequestBlock, read through town.mercenary().blocked).
--
-- 1. The gate before the lift: while town.mercenary().blocked holds, nothing is lifted; the change
--    then runs out of time and is marked failed, with nothing sent.
-- 2. The gate at the hand-over: the item already on the cursor and the Rogue blocked since, the
--    hand-over is not sent and the item goes back to its own cell, proved by the placement.
-- 3. The recovery: a hand-over sent and not answered within its frames, the item's own id still on
--    the cursor and not on her, goes back to its cell and the change is marked failed, with no error.
-- 4. A cursor not accounted for stays an error: after an unanswered hand-over the cursor holds
--    another id (as a late swap of clones would leave it, 0x54CED0), so nothing is placed.
-- 5. A hand-over that is answered still settles as before (the clone receipt), with no placement.
-- 6. Planted fault: the gate removed from the lift; case 1 must then fail.
--
-- Run in a Lua state of its own (tests/script_host.cpp); paths are relative to the repository root.
package.path = 'scripts/?.lua;' .. package.path
local real_print = print

local SOURCE = 'scripts/pilot/states/gear.lua'
local function read(path)
  local f = assert(io.open(path, 'rb'))
  local text = f:read('*a')
  f:close()
  return text
end

local function setup(opts)
  opts = opts or {}
  for name in pairs(package.loaded) do if name:match('^lib%.') then package.loaded[name] = nil end end
  local S = { t = 50000, sent = {}, log = {}, player = {}, merc = {}, blocked = opts.blocked }
  charon = { now = function() return S.t end, frame = function() return math.floor(S.t / 40) end, game_id = function() return 1 end }
  store = { get = function() return nil end, set = function() end }
  S.me = { id = 100, in_town = true, area = 1, alive = true, cursor_item = false, mode = 1 }
  local hireling = { type_id = 1, id = 9100 }
  game = {
    me = function() return S.me end,
    items = function(owner) if owner and owner.id == hireling.id then return S.merc end; return S.player end,
    motion = function() return nil end,
  }
  act = {
    ready = function() return true end,
    pick_item = function(item) S.sent[#S.sent + 1] = 'lift ' .. item.id; return true end,
    place_item = function(item, _, x, y) S.sent[#S.sent + 1] = string.format('place %d %d,%d', item.id, x, y); S.placed = { id = item.id, x = x, y = y }; return true end,
    equip = function() S.sent[#S.sent + 1] = 'equip'; return true end,
  }
  town = {
    mercenary = function() return { id = hireling.id, dead = false, near = true, blocked = S.blocked, mode = 1, life_percent = 4 } end,
    mercenary_equip = function() S.sent[#S.sent + 1] = 'hand-over'; return true end,
  }
  local action = require('lib.action')
  local P = setmetatable({}, { __index = _G })
  P.action = action
  P.print = function(line) S.log[#S.log + 1] = tostring(line) end
  print = P.print -- lib/action prints a failure with its seen string
  P.stock = { cursor_owned = function() return false end }
  P.trip = { discard_leg_resume = function() end }
  P.outfit_seen = {}
  P.new_visit = function() return {} end
  P.gear_lib = { free_cell = function() return 7, 0 end }
  P.RAVEN = { worn = function() return { [4] = S.old } end }
  P.GEAR = { ms = 8000, check = function() end, clear = function() end, record = function() end,
    merc_before = function() return { lineage = true } end,
    merc_done = function() return S.answered == true end }
  local text = read(SOURCE)
  if opts.swap then
    local at = text:find(opts.swap[1], 1, true)
    assert(at and not text:find(opts.swap[1], at + 1, true), 'planted fault: the text to replace is in the module once')
    text = text:sub(1, at - 1) .. opts.swap[2] .. text:sub(at + #opts.swap[1])
  end
  local states = assert(loadstring(text, '=' .. SOURCE))()(P)
  S.item = { id = 9101, name = 'Long Bow', code = 'lbw', location = 'container', page = 0, grid_x = 3, grid_y = 2, width = 2, height = 3 }
  S.old = { id = 9102, name = 'Short Bow', code = 'sbw', location = 'equipped', body_location = 4 }
  S.player, S.merc = { S.item }, { S.old }
  local started = S.t
  local m = { data = { gear_change = { item = S.item, slot = 4, hireling = hireling } },
    elapsed = function() return S.t - started end }
  states.enter(m)
  S.m, S.states = m, states
  S.step = function(frames) S.t = S.t + 40 * (frames or 1); return states.tick(m) end
  return S
end

local function has(list, text)
  for _, v in ipairs(list) do if v == text then return true end end
  return false
end
local function find(lines, pattern)
  for _, line in ipairs(lines) do if line:find(pattern, 1, true) then return true end end
  return false
end

-- 1. Blocked before the lift: nothing is lifted; the change times out as failed.
do
  local S = setup({ blocked = 'the server took the hireling out of the world at frame 4959 and has not sent her since' })
  local result
  for _ = 1, 250 do result = S.step(); if result then break end end
  assert(result == 'decide', 'the blocked change ends')
  assert(#S.sent == 0, 'nothing is sent while the Rogue is blocked: ' .. table.concat(S.sent, '; '))
  assert(S.m.data.gear_failed and S.m.data.gear_failed[S.item.id], 'the change is marked failed')
  local held = 0
  for _, line in ipairs(S.log) do if line:find('cannot take Long Bow now (the server took', 1, true) then held = held + 1 end end
  assert(held == 1, 'the reason is logged once: ' .. held)
end

-- 2. Blocked at the hand-over: lifted while she could take it, blocked since: not sent, put back.
do
  local S = setup()
  assert(S.step() == nil and has(S.sent, 'lift 9101'))
  S.item.location = 'cursor'
  S.blocked = 'the hireling is dying or dead'
  local result
  for _ = 1, 40 do
    result = S.step()
    if S.placed and not S.done_place then
      S.item.location, S.item.page, S.item.grid_x, S.item.grid_y = 'container', 0, S.placed.x, S.placed.y
      S.done_place = true
    end
    if result then break end
  end
  assert(not has(S.sent, 'hand-over'), 'the hand-over is not sent while blocked')
  assert(S.placed and S.placed.id == 9101 and S.placed.x == 3 and S.placed.y == 2, 'the item goes back to its own cell')
  assert(result == 'decide' and S.m.data.gear_failed[9101], 'the change is marked failed')
end

-- 3. Unanswered hand-over, item still on the cursor and not on her: back to its cell, no error.
do
  local S = setup()
  S.step(); S.item.location = 'cursor'
  local ok, result
  for _ = 1, 60 do
    ok, result = pcall(S.step)
    assert(ok, 'an unanswered hand-over with the item on the cursor is not an error: ' .. tostring(result))
    if S.placed and not S.done_place then
      S.item.location, S.item.page, S.item.grid_x, S.item.grid_y = 'container', 0, S.placed.x, S.placed.y
      S.done_place = true
    end
    if result then break end
  end
  assert(has(S.sent, 'hand-over'), 'the hand-over was sent once')
  local n = 0
  for _, v in ipairs(S.sent) do if v == 'hand-over' then n = n + 1 end end
  assert(n == 1, 'and only once')
  assert(S.placed and S.placed.id == 9101 and S.placed.x == 3 and S.placed.y == 2, 'the placement proves the refusal')
  assert(result == 'decide' and S.m.data.gear_failed[9101], 'the change is marked failed')
  assert(find(S.log, 'went unanswered'), 'the log says so')
  assert(find(S.log, 'rogue=[near=true'), "the failure's seen string shows the Rogue's state")
end

-- 4. After an unanswered hand-over the cursor holds another id: an error, nothing placed.
do
  local S = setup()
  S.step(); S.item.location = 'cursor'
  local raised
  for _ = 1, 30 do
    if S.t > 50000 + 40 * 4 then
      S.player = { { id = 9300, name = 'Short Bow', code = 'sbw', location = 'cursor' } } -- a clone of her old bow
      S.merc = { { id = 9301, name = 'Long Bow', code = 'lbw', location = 'equipped', body_location = 4 } }
    end
    local ok, err = pcall(S.step)
    if not ok then raised = err; break end
  end
  assert(raised, 'a cursor that is not the intended item stays an error')
  assert(not S.placed, 'nothing is placed')
end

-- 5. An answered hand-over settles on its receipt, with no placement.
do
  local S = setup()
  S.step(); S.item.location = 'cursor'
  local result
  for _ = 1, 20 do
    if has(S.sent, 'hand-over') and not S.answered then
      S.answered = true
      S.player = {}
      S.merc = { { id = 9301, name = 'Long Bow', code = 'lbw', location = 'equipped', body_location = 4 } }
    end
    result = S.step()
    if result then break end
  end
  assert(result == 'decide' and not S.placed and not (S.m.data.gear_failed or {})[9101], 'an answered hand-over is done')
end

-- 6. Planted fault: without the gate at the lift, case 1 lifts the item.
do
  local S = setup({ blocked = 'the player is dying or dead',
    swap = { 'if not (merc and merc.near and not merc.dead and not merc.blocked) then',
             'if not (merc and merc.near and not merc.dead) then' } })
  for _ = 1, 5 do S.step() end
  assert(has(S.sent, 'lift 9101'), 'the planted fault is caught: without the gate the item is lifted')
end

print = real_print
print('script_pilot_mercgate: all cases passed')
