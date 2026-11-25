-- A crossing is not asked while the client will not make it (scripts/pilot/requests.lua
-- PORTAL.held, PORTAL.wait; scripts/pilot/states/portal_heal.lua, den_return.lua).
--
-- After a crossing the player holds state 102 (just_portaled) for 75 frames (Objects_OperateFn15_Portal,
-- 0x584870), and the client's own click on a town portal does nothing while she has it (0x461E19).
-- 1. PORTAL.held names it for a town portal (class 59) while state 102 holds, and for nothing else.
-- 2. PORTAL.wait waits while it holds, says so once a portal, and lets the crossing go when it ends.
-- 3. PORTAL.through sends nothing into it: its readiness refuses, and act.interact is not called.
-- 4. Its failure line carries the state and the client's walk.
-- 5. Every crossing the states ask for (portal_heal both ways, den_return) is preceded by PORTAL.wait.
-- 6. Planted faults: PORTAL.held without the state check sends into it (case 3 fails); portal_heal
--    without its outbound wait fails case 5.
--
-- Run in a Lua state of its own (tests/script_host.cpp); paths are relative to the repository root.
local PW = dofile('tests/pilot_world.lua')
package.path = 'scripts/?.lua;' .. package.path
local real_print = PW.real_print

local function read(path)
  local f = assert(io.open(path, 'rb'))
  local text = f:read('*a')
  f:close()
  return text
end

-- 5 (and its planted fault): each PORTAL.through in the states is preceded, in its branch, by PORTAL.wait.
local function waits_before_crossings(text)
  local count, ok, previous = 0, true, 1
  for at in text:gmatch('()PORTAL%.through%(') do
    count = count + 1
    -- (A wait between the crossing before this one, or the start, and this one.)
    if not text:sub(previous, at):find('PORTAL.wait(m, me, portal)', 1, true) then ok = false end
    previous = at
  end
  return ok and count > 0, count
end
for _, path in ipairs({ 'scripts/pilot/states/portal_heal.lua', 'scripts/pilot/states/den_return.lua' }) do
  local ok, count = waits_before_crossings(read(path))
  assert(ok, path .. ': every crossing is preceded by PORTAL.wait (' .. count .. ' crossings)')
end
do -- planted fault: the outbound wait removed from portal_heal
  local text = read('scripts/pilot/states/portal_heal.lua')
  local cut = 'if PORTAL.wait(m, me, portal) then\n          combat:dodge(me)\n          return\n        end'
  local at = text:find(cut, 1, true)
  assert(at, 'planted fault: the outbound wait is in portal_heal')
  assert(not waits_before_crossings(text:sub(1, at - 1) .. text:sub(at + #cut)), 'the planted fault is caught: an outbound crossing without its wait')
end

-- 1 to 4, on the pilot as it loads in the fake client.
local P
local checked = false
PW.run('scripts/game/pilot.lua', { area = PW.COLD_PLAINS, frames = 2,
  store = { ['act1.build'] = 'level12', ['act1.Diff.waypoints_read'] = true },
  setup = function()
    local state = require('pilot.state')
    local new = state.new
    state.new = function(...) P = new(...); return P end
  end,
  script = function(W)
    if W.frame ~= 2 then return end
    local me = game.me()
    local portal = { id = 178, class_id = 59, x = me.x + 2, y = me.y, mode = 2, portal = true }
    local red = { id = 179, class_id = 60, x = me.x + 2, y = me.y, mode = 2, portal = true }
    local just = true
    local state, interact, unit, motion = game.state, act.interact, game.unit, game.motion
    game.state = function(kind, id, which) if which == 102 then return just end; return state(kind, id, which) end
    local sent = 0
    act.interact = function() sent = sent + 1 end
    game.unit = function(kind, id) if kind == 'object' and (id == 178 or id == 179) then return portal end; return unit(kind, id) end
    game.motion = function() return { active = false, goal_x = 1, goal_y = 2 } end
    local log = {}
    local print_ = print
    print = function(line) log[#log + 1] = tostring(line) end
    -- 1.
    assert(P.PORTAL.held(me, portal), 'a town portal is held while state 102 holds')
    assert(not P.PORTAL.held(me, red), 'a red portal is not')
    -- 2.
    local m = { data = {} }
    assert(P.PORTAL.wait(m, me, portal) and P.PORTAL.wait(m, me, portal), 'the crossing waits while it holds')
    local said = 0
    for _, line in ipairs(log) do if line:find('waiting to step through portal 178', 1, true) then said = said + 1 end end
    assert(said == 1, 'the wait is said once a portal: ' .. said)
    -- 3.
    local crossing = P.PORTAL.through(portal, 1)
    local status, why = crossing:tick()
    assert(status == 'failed' and tostring(why):find('state 102', 1, true) and sent == 0, 'nothing is sent into it: ' .. tostring(why))
    -- 4.
    local seen = crossing.spec.seen()
    assert(seen:find('just portaled true', 1, true) and seen:find('walk active=false', 1, true), 'the failure line carries the state: ' .. seen)
    -- 2, after it ends.
    just = false
    assert(not P.PORTAL.held(me, portal) and not P.PORTAL.wait(m, me, portal), 'it ends with the state')
    crossing = P.PORTAL.through(portal, 1)
    crossing:tick()
    assert(sent == 1, 'then the crossing is asked')
    -- 6. Planted fault: PORTAL.held without the state check.
    just = true
    local held = P.PORTAL.held
    P.PORTAL.held = function() return nil end
    P.PORTAL.through(portal, 1):tick()
    assert(sent == 2, 'the planted fault is caught: without the check the crossing is sent into the state')
    P.PORTAL.held = held
    print = print_
    game.state, act.interact, game.unit, game.motion = state, interact, unit, motion
    checked = true
  end })
assert(checked, 'the checks ran')
real_print('script_pilot_portal_wait: all cases passed')
