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

PW.run('scripts/game/pilot.lua', { area = PW.TOWN, frames = 1,
  store = { ['act1.build'] = 'level12+andyfinish+shortreturn' },
  setup = function()
    local state = require('pilot.state')
    local new = state.new
    state.new = function(...) P = new(...); return P end
  end,
  loaded = function(W)
    W.town_portal = { id = 181, class_id = 59, x = W.me.x + 1, y = W.me.y,
      mode = 2, portal = true, owner_name = W.me.name, destination = 37 }
    W:place()
    P.best_waypoint = function(area) assert(area == 37); return 35, 2 end
    local sends = 0
    local reconcile_back = P.PORTAL.reconcile_back
    P.PORTAL.through = function(portal, area)
      assert(portal == W.town_portal and area == 37)
      sends = sends + 1
      return {}
    end
    P.PORTAL.reconcile_back = function() end
    local function recovered(clear, unsafe, used)
      return { data = { from_area = 37, visit_done = true, portal_revived = true, portal_boss = true,
        portal_crowd = 5, portal_landing_clear = clear, portal_return_unsafe = unsafe,
        short_boss_return_used = used, portal_departure = 'fixture' } }
    end
    local tick_portal = W.machine.states.portal_heal.tick
    assert(tick_portal(recovered(false, false)) == 'decide' and sends == 0, 'require an observed clear landing')
    assert(tick_portal(recovered(true, true)) == 'decide' and sends == 0, 'reject unsafe returns')
    local visit = recovered(true, false)
    W.busy = true
    assert(tick_portal(visit) == nil and sends == 0 and not visit.data.short_boss_return_used,
      'waiting in town preserves the direct return')
    W.busy = false
    assert(tick_portal(visit) == nil and sends == 1 and visit.data.portal_back and visit.data.short_boss_return_used,
      'a clear landing can avoid one waypoint detour')
    assert(tick_portal(recovered(true, false, visit.data.short_boss_return_used)) == 'decide' and sends == 1,
      'an unsuccessful quick return cannot repeat indefinitely')

    local arms, builds = require('pilot.arms'), require('lib.builds')
    local reuse = arms.resolve(builds, 'sorceress', 'level12+andyfinish+shortreturn+bossreuse')
    local careful = arms.resolve(builds, 'sorceress', 'level12+andyfinish+shortreturn+bosslanding')
    assert(reuse.boss_landing_progress and not reuse.boss_unsafe_return and careful.boss_unsafe_return)
    P.build.boss_landing_progress = reuse.boss_landing_progress
    local solo = recovered(false, true)
    solo.data.portal_crowd = 0
    P.build.boss_unsafe_return = careful.boss_unsafe_return
    assert(tick_portal(solo) == 'decide' and sends == 1,
      'a known unsafe Catacombs 4 landing takes the two-hop fallback even with no company')
    P.build.boss_unsafe_return = nil

    local function after_fight(id, life, clear, outbound_frames)
      local trip = recovered(clear, false, true)
      trip.data.short_boss_return_damage = {id = 13, life = 82}
      trip.data.portal_departure_boss = {id = id, life = life}
      trip.data.portal_out = {tick = function() return 'done' end, sends = 1, frames = outbound_frames or 1}
      return trip
    end
    assert(tick_portal(after_fight(13, 82, true)) == 'decide', 'equal life is not progress')
    assert(tick_portal(after_fight(14, 50, true)) == 'decide', 'a different boss supplies no evidence')
    assert(tick_portal(after_fight(13, 50, false)) == 'decide', 'progress never substitutes for a clear landing')
    assert(tick_portal(after_fight(13, 50, true, 12)) == 'decide', 'deferred outbound movement invalidates the landing')
    W.town_portal.owner_name = ''
    assert(tick_portal(after_fight(13, 50, true)) == 'decide' and sends == 1, 'an unnamed return portal is not certified')
    W.town_portal.owner_name = W.me.name

    P.PORTAL.reconcile_back = reconcile_back
    local receipt_status = 'pending'
    P.PORTAL.through = function()
      sends = sends + 1
      return {sends = 1, tick = function() return receipt_status end}
    end
    local progress = after_fight(13, 50, true)
    assert(tick_portal(progress) == nil and sends == 2 and progress.data.portal_back
      and progress.data.short_boss_return_damage.life == 82, 'sending the direct return does not spend its allowance')
    receipt_status = 'failed'
    assert(tick_portal(progress) == 'decide' and progress.data.short_boss_return_damage.life == 82,
      'a failed crossing leaves the previous boss observation intact')
    receipt_status = 'done'
    assert(tick_portal(progress) == 'decide' and progress.data.short_boss_return_damage.life == 50,
      'a proved direct return advances the observed boss progress')

    local function landing(status, sends_, area)
      local m = { data = { portal_boss = true, from_area = 37, boss_id = 13,
        portal_back = { sends = sends_, tick = function() return status end } } }
      P.PORTAL.reconcile_back(m, { area = area, id = W.me.id })
      return m.data.boss_return_landing
    end
    assert(not landing('done', 1, 37), 'the incumbent does not record a contact return')
    P.build.prefer_boss_contact_reentry = true
    assert(not landing('pending', 1, 37) and not landing('done', 0, 37) and not landing('done', 1, 1),
      'the contact return requires a sent and reconciled Catacombs 4 crossing')
    local returned = assert(landing('done', 1, 37))
    assert(returned.boss == 13 and returned.player == W.me.id
      and returned.game == charon.game_id() and returned.frame == charon.frame())

    local risk, value = require('pilot.portal_risk'), require('lib.value')
    value.dps = function(unit) return unit.rate end
    value.far_share = function(unit) return unit.ranged and 0.5 or 0 end
    value.is_resurrector = function(unit) return unit.shaman end
    local neural = { passage_obstacle = function() return 3, 5 end }
    local me = {id = W.me.id, area = 37, experience = 4000}
    local function enemy(id, distance, rate)
      return {type='monster', area=37, id=id, x=500+distance, y=500, rate=rate, life_percent=60,
        owner=-1, alive=true, attackable=true}
    end
    local boss, near, shooter = enemy(13, 3, 12), enemy(14, 8, 6), enemy(15, 13, 5)
    boss.boss, shooter.ranged = true, true
    local function observe()
      return risk.capture(neural, me, {x=500,y=500}, boss, {boss,near,shooter}, 24)
    end
    local price = assert(observe())
    assert(price.loss == 36 + 12 + 10, 'contact, pursuit delay and ranged damage during approach')
    near.champion = true
    assert(not observe(), 'never take this shortcut onto an elite pack')
    near.champion, near.shaman = nil, true
    assert(not observe(), 'reviving the company invalidates a fixed exposure estimate')
    near.shaman = nil
    assert(not risk.can_return(price, price, W.me, .25), 'no repeated attempt without progress')
    me.experience = me.experience + 1
    assert(risk.can_return(observe(), price, W.me, .25), 'a kill can make progress')
    me.experience, boss.life_percent = price.experience, 51
    assert(risk.can_return(observe(), price, W.me, .25), 'observed boss damage can make progress')
    boss.id = 99
    assert(not risk.can_return(observe(), price, W.me, .25), 'require the same boss for another attempt')
    boss.id = 13
    W.me.life = 83
    assert(not risk.can_return(price, nil, W.me, .25), 'an exact tie on remaining life favors the waypoint')
    W.me.life = W.me.max_life

    P.build.price_boss_return, P.build.boss_landing_progress = true, false
    P.emergency_scrolls = function() return 1 end
    local function contested(frames)
      local trip = after_fight(13, 60, false, frames)
      trip.data.boss_id, trip.data.portal_return_unsafe, trip.data.portal_risk = 13, true, price
      return trip
    end
    assert(tick_portal(contested(3)) == 'decide', 'an approach makes the captured landing stale')
    W.town_portal.owner_name = ''
    assert(tick_portal(contested(1)) == 'decide', 'confirm ownership before a contested return')
    W.town_portal.owner_name = W.me.name
    local trip = contested(1)
    receipt_status = 'pending'
    assert(not tick_portal(trip) and trip.data.portal_back.landing == price and not trip.data.last_boss_landing)
    receipt_status = 'done'
    assert(P.PORTAL.reconcile_back(trip, me) == 'decide' and trip.data.last_boss_landing == price,
      'remember progress only on a proved return')
  end,
})
PW.run('scripts/game/pilot.lua', { area = PW.TOWN, frames = 1,
  store = { ['act1.build'] = 'level12+andyfinish' },
  setup = function()
    local state = require('pilot.state')
    local new = state.new
    state.new = function(...) P = new(...); return P end
  end,
  loaded = function(W)
    P.build.stage_unsafe_progress_return = true
    W.quests[P.QUEST_DEN] = { completed = true }
    local barracks, cloister, boss = 28, 27, 37
    local held, gold = { hp = 1, mp = 0, rv = 0, tsc = 0 }, 6
    local stage_calls = 0
    local close_farm = { area = cloister, via = cloister, level = W.me.level, why = 'nearby reserve farm' }
    P.best_waypoint = function(area) assert(area == barracks); return cloister, 1 end
    P.progressing = function() return true end
    P.stock.carried = function() return held end
    P.stock.gold = function() return gold end
    P.PROGRESS.supply_farm = function() stage_calls = stage_calls + 1; return close_farm end
    local function trip(receipt)
      return { data = { from_area = barracks, visit_done = true, portal_revived = true,
        portal_return_unsafe = true, portal_departure = 'fixture',
        objective = { progress = true, area = boss },
        portal_out = { sends = 1, tick = function() return receipt end } } }
    end
    local tick_portal = W.machine.states.portal_heal.tick
    for _, status in ipairs({ 'pending', 'failed' }) do
      local t = trip(status)
      tick_portal(t)
      assert(not t.data.boss_supply_stage and stage_calls == 0, 'an unproved outbound crossing cannot stage')
    end
    W.ui.npc_shop = true
    assert(tick_portal(trip('done')) == nil and stage_calls == 0, 'the shop receipt keeps ownership until it closes')
    W.ui.npc_shop = false
    local t = trip('done')
    local next_state, why = tick_portal(t)
    assert(next_state == 'decide' and why:find('stage for Andariel', 1, true)
      and t.data.boss_supply_stage.farm == close_farm and t.data.town_done and stage_calls == 1,
      'the low-supply waypoint return stages before another dangerous walk')
    gold = 300
    t = trip('done')
    assert(tick_portal(t) == 'decide' and not t.data.boss_supply_stage and stage_calls == 1,
      'a reserve she can buy does not divert into a supply farm')
    gold, held = 6, { hp = 2, mp = 2, rv = 0, tsc = 1 }
    t = trip('done')
    assert(tick_portal(t) == 'decide' and not t.data.boss_supply_stage and stage_calls == 1,
      'the minimum useful carried reserve keeps the usual waypoint return')
    P.build.stage_unsafe_progress_return = false
    held = { hp = 1, mp = 0, rv = 0, tsc = 0 }
    t = trip('done')
    assert(tick_portal(t) == 'decide' and not t.data.boss_supply_stage and stage_calls == 1,
      'the ordinary waypoint return remains available with the experiment off')
  end,
})
-- Emergency portal receipts have their own proof. The player can still be
-- locked out of a new combat action on both of the sending frames.
PW.run('scripts/game/pilot.lua', { area = 37, frames = 0,
  store = { ['act1.build'] = 'level12' },
  setup = function()
    local state = require('pilot.state')
    local new = state.new
    state.new = function(...) P = new(...); return P end
  end,
  loaded = function(W)
    local run = W.machine.states.portal_heal.tick
    local m = { data = { from_area = 37, portal_urgent_at = W.t } }
    local function waiting(reason)
      local before = #W.requests
      assert(run(m) == nil and #W.requests == before and not m.data.portal_out, reason)
    end
    W.busy, W.me.mode = true, 4
    waiting('the default still waits for action readiness')
    P.build.urgent_portal_while_busy = true
    m.data.portal_urgent_at = nil
    waiting('a routine restock cannot interrupt a recovery')
    m.data.portal_urgent_at = W.t
    W.me.cursor_item = { id = 80 }
    waiting('never use a scroll with a cursor item')
    W.me.cursor_item, W.me.mode = nil, 1
    waiting('unknown reason for being busy')
    W.me.mode = 4
    assert(run(m) == nil and m.data.portal_read and #W.requests == 1, 'read during hit recovery')
    local read = m.data.portal_read
    waiting('the reading owns the tick until the portal appears')
    W:step()
    W.me.mode = 10
    local active = true
    game.state = function(_, _, id) return id == 102 and active end
    waiting('the crossing still honors just_portaled')
    assert(read.state == 'done' and not m.data.portal_read)
    active = false
    local obj = W.portal.object
    obj.x = W.me.x + 9
    waiting('a distant portal would need an approach')
    obj.x = W.me.x + 2
    W.me.cursor_item = { id = 81 }
    waiting('never click a portal with a cursor item')
    W.me.cursor_item = nil
    assert(run(m) == nil and m.data.portal_out and #W.requests == 2, 'use the near portal during a cast')
    local out = m.data.portal_out
    assert(run(m) == nil and out.state == 'pending' and #W.requests == 2, 'do not repeat the click')
    W:step()
    assert(W.me.in_town and out:tick() == 'done' and #W.requests == 2, 'only arrival proves the crossing')
  end,
})
-- The trip can cross the Outer Cloister border between choosing to restock
-- and seeing the field portal. Only matching evidence on both sides can
-- revise the return receipt's destination.
PW.run('scripts/game/pilot.lua', { area = 28, frames = 0,
  store = { ['act1.build'] = 'level12' },
  loaded = function(W)
    local run = W.machine.states.portal_heal.tick
    W.portal = { area = 28, object = { id = 777, area = 28, class_id = 59, portal = true,
      owner_name = W.me.name, mode = 2, x = W.me.x + 1, y = W.me.y, destination = 1 } }
    W.town_portal = { id = 778, area = 1, class_id = 59, portal = true, owner_name = W.me.name,
      mode = 2, x = 112, y = 100, destination = 28 }
    W:place()
    local m = { data = { from_area = 27, portal_revived = true } }
    assert(run(m) == nil and #W.requests == 1 and m.data.portal_out)
    W:step()
    assert(W.me.in_town and m.data.from_area == 27)
    m.data.visit_done = true
    W.town_portal.destination = 26
    W.busy = true
    run(m)
    assert(m.data.from_area == 27 and #W.requests == 1, 'unrelated destinations cannot rebind the return')
    W.town_portal.destination = 28
    W.busy = false
    run(m)
    assert(m.data.from_area == 28 and m.data.portal_back and #W.requests == 2, 'match the witnessed departure')
    W:step()
    local next_state, why = run(m)
    assert(W.me.area == 28 and next_state == 'decide' and why == 'back from town'
      and m.data.portal_back.state == 'done' and #W.requests == 2)
    W.machine.states.portal_heal.exit(m, next_state)
    assert(not m.data.portal_back, 'the crossing completes once, in the right area')
  end,
})
-- Exercise the actual portal click. A threat at the portal can differ
-- from the player's position, and the player moves to town before proof.
PW.run('scripts/game/pilot.lua', { area = 28, frames = 0,
  store = { ['act1.build'] = 'sprint+andyfinish+bossroute+retryroute' },
  setup = function()
    local state = require('pilot.state')
    local new = state.new
    state.new = function(...) P = new(...); return P end
  end,
  loaded = function(W)
    local me, run = W.me, W.machine.states.portal_heal.tick
    local px, py = me.x, me.y
    W.portal = { area = 28, object = { id = 777, area = 28, class_id = 59, portal = true,
      owner_name = me.name, mode = 2, x = px + 2, y = py, destination = 1 } }
    W.town_portal = { id = 778, area = 1, class_id = 59, portal = true, owner_name = me.name,
      mode = 2, x = 112, y = 100, destination = 28 }
    W:place()
    P.combat.monsters = function()
      return {{ id = 111, area = 28, type = 'monster', attackable = true, alive = true, owner = -1,
        unique = true, x = px + 3, y = py }}
    end
    P.best_waypoint = function() return 27, 1 end
    P.supplies = function() return 500 end
    local m = { data = { from_area = 28, portal_revived = true, portal_urgent_at = W.t } }
    assert(run(m) == nil and #W.requests == 1 and m.data.portal_return_unsafe)
    local site = m.data.portal_out.route_site
    assert(site and site.area == 28 and site.x == px and site.y == py and not P.AVOID.exits,
      'record the field pose but do not use an unproved crossing')
    W:step()
    m.data.visit_done, m.data.portal_urgent_at = true, nil
    assert(W.me.in_town and run(m) == 'decide' and P.AVOID.exits[1] == site and not m.data.portal_out.route_site,
      'retain the exit only after the waypoint wins in town')
  end,
})
-- Only an attested unsafe waypoint return counts. Another emergency on
-- the same stretch is evidence for a detour on the next crossing.
PW.run('scripts/game/pilot.lua', { area = PW.TOWN, frames = 1,
  store = { ['act1.build'] = 'sprint+andyfinish+bossroute+retryroute' },
  setup = function()
    local state = require('pilot.state')
    local new = state.new
    state.new = function(...) P = new(...); return P end
  end,
  loaded = function(W)
    local me = W.me
    local avoid, run = P.AVOID, W.machine.states.portal_heal.tick
    local function leave(area, x, game_id)
      local out = { sends = 1, tick = function() return 'done' end }
      out.route_site = { game = game_id or W.game, player = me.id, area = area, x = x, y = 100 }
      return { data = { from_area = area, visit_done = true, portal_revived = true, portal_out = out,
        portal_return_unsafe = true, portal_departure = 'fixture' } }
    end
    P.best_waypoint = function() return 27, 1 end
    P.supplies = function() return 500 end
    local function zones(area, initial)
      local here = { id = me.id, area = area }
      local result = initial or {}
      avoid.retry_zones(here, result)
      return result
    end
    local function back(m)
      local state, why = run(m)
      assert(state == 'decide' and why:find('unsafe portal return', 1, true))
    end
    local once = leave(28, 100)
    back(once)
    back(once)
    assert(#zones(28) == 0, 'one escape, even if observed twice, must not divert travel')
    local not_sent = leave(28, 101)
    not_sent.data.portal_out.sends = 0
    back(not_sent)
    local failed = leave(28, 102)
    failed.data.portal_out.tick = function() return 'failed' end
    back(failed)
    local moved = leave(28, 103)
    moved.data.from_area = 29
    back(moved)
    back(leave(28, 104, W.game + 1))
    back(leave(29, 105))
    back(leave(28, 100 + P.EMERGENCY_REACH * 3))
    assert(#zones(28) == 0 and #zones(29) == 0, 'require a nearby repeat on the same map and area')
    back(leave(28, 100 + P.EMERGENCY_REACH))
    local two = zones(28)
    assert(#two == 2 and two[1].radius == avoid.ranged and two[2].x == 100)
    two[1].x = -1
    assert(zones(28)[1].x == 100 + P.EMERGENCY_REACH, 'planners cannot change a remembered site')
    local crowded = {}
    for i = 1, 63 do crowded[i] = {x = i} end
    assert(#zones(28, crowded) == 64 and crowded[63].x == 63, 'live threats take priority')
    W.game = W.game + 1
    assert(#zones(28) == 0, 'a new game must start without old hazards')
  end,
})
real_print('script_pilot_portal_wait: all cases passed')
