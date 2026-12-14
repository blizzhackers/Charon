-- The driver's facts (scripts/pilot/DESIGN.md section 8: 1 portal, 2 quest refresh,
-- 4 waypoint ride, 10 players count) through both real dispatchers. Each case is one
-- scenario of tests/pilot_world.lua played by game/act1.lua and by game/pilot.lua,
-- each in a fresh load of every module, through the real `tick`, machine (lib/fsm),
-- receipt library (lib/action) and `on_game_end`, with the same client replies at the
-- same frames. Every assertion is made of each driver's own run, names its fact, and
-- says which driver failed it; and the two runs must ask the same requests and make the
-- same transitions. Oracles are what was asked of the game, when, and how it ended
-- (requests, transitions, the store, the receipt and its tally), not either driver's
-- private state names alone.
--
-- Run from tests/script_pilot_fixtures.lua; paths are relative to the repository root.
local PW = dofile('tests/pilot_world.lua')
local TOWN, COLD_PLAINS = PW.TOWN, PW.COLD_PLAINS
local DRIVERS = { 'scripts/game/act1.lua', 'scripts/game/pilot.lua' }

local function frame_of(line) return tonumber(line:match('^f(%d+)')) end
local function find(list, pattern, from)
  for i = from or 1, #list do if list[i]:find(pattern, 1, true) then return i, list[i] end end
end
local function count(list, pattern)
  local n = 0
  for _, line in ipairs(list) do if line:find(pattern, 1, true) then n = n + 1 end end
  return n
end
-- Requests made in frames [a, b].
local function between(W, a, b)
  local out = {}
  for _, line in ipairs(W.requests) do
    local f = frame_of(line)
    if f >= a and f <= b then out[#out + 1] = line end
  end
  return out
end
local function tally(W, name)
  local row = W.action and W.action.tally[name]
  return row and row.done or 0, row and row.failed or 0
end

-- Plays the scenario through each driver, checks each run, then checks the two agree.
local function each(name, scenario, check)
  local runs = {}
  for _, driver in ipairs(DRIVERS) do
    local W = PW.run(driver, scenario)
    local function expect(condition, message)
      if not condition then
        local nl = string.char(10)
        local trace = os.getenv('PILOT_FIXTURE_TRACE') and (nl .. table.concat(W.requests, nl) .. nl .. '--' .. nl
          .. table.concat(W.transitions, nl) .. nl .. tostring(W.error)) or ''
        error(message .. ' [' .. driver .. ']' .. trace, 0)
      end
    end
    check(W, expect, driver)
    runs[#runs + 1] = W
  end
  PW.compare(name, runs[1].requests, runs[2].requests, 'requests')
  PW.compare(name, runs[1].transitions, runs[2].transitions, 'transitions')
  return runs[1], runs[2]
end

local FIELD = { ['act1.build'] = 'level12', ['act1.Diff.waypoints_read'] = true }
local function field(extra)
  local store = {}
  for k, v in pairs(FIELD) do store[k] = v end
  for k, v in pairs(extra or {}) do store[k] = v end
  return store
end
local function zombie(id, x, y, area)
  return { id = id, class_id = 5, name = 'Zombie', alive = true, area = area or COLD_PLAINS, x = x, y = y, life_percent = 1000 }
end

------------------------------------------------------------------------------
-- Fact 1. An own portal must materialise from the scroll, and a crossing must prove
-- the intended destination. While a crossing is pending, competing moves and casts
-- wait. An emergency preemption cannot later credit a stale crossing.
------------------------------------------------------------------------------
do -- the chicken preempts the outbound crossing: retired locally, once, and nothing competes meanwhile
  each('fact 1 chicken', { area = COLD_PLAINS, level = 7, frames = 120, portal_delay = 8, store = field(),
    script = function(W)
      if W.frame == 8 then W.hostiles = { zombie(50, 504, 501) } end
      if W.frame == 12 then W.flags.oom = true end
      local i = not W.crossed and find(W.requests, 'act.interact 777')
      if i then W.crossed, W.receipt = frame_of(W.requests[i]), W.machine.data.portal_out end
      if W.crossed and W.frame == W.crossed + 4 then W.me.life = 10 end -- a chicken before the crossing lands
    end },
    function(W, expect)
      expect(W.crossed and count(W.requests, 'act.interact 777') == 1, 'fact 1: the crossing is asked for once')
      local quiet = between(W, W.crossed + 1, W.crossed + 3)
      expect(#quiet == 0, 'fact 1: while the crossing is pending nothing else moves or casts')
      local _, chicken = find(W.transitions, 'portal_heal -> save_exit (chicken')
      local _, leave = find(W.requests, 'act.leave_game')
      expect(chicken and leave and frame_of(chicken) == W.crossed + 4 and frame_of(leave) == frame_of(chicken),
        'fact 1: the chicken preempts the pending crossing and leaves in its frame')
      expect(W.receipt and W.receipt.state == 'failed' and W.receipt.why == 'interrupted: outbound portal preempted by save_exit',
        'fact 1: preemption retires the crossing locally, once')
      expect(tally(W, 'step through a portal') == 0, 'fact 1: the retired crossing is never credited')
    end)
end

do -- death preempts the return; the late arrival in the area she came from is not a crossing proved
  each('fact 1 death', { area = COLD_PLAINS, level = 7, frames = 200, portal_delay = 8, store = field(),
    script = function(W)
      if W.frame == 8 then W.hostiles = { zombie(50, 504, 501) } end
      if W.frame == 12 then W.flags.oom = true end
      if W.me.in_town then W.flags.oom = false end
      local i = not W.back and find(W.requests, 'act.interact 778')
      if i then W.back, W.receipt = frame_of(W.requests[i]), W.machine.data.portal_back end
      if W.back and W.frame == W.back + 2 then W.me.alive, W.me.mode = false, 17 end
      if W.back and W.frame == W.back + 60 then
        W.me.alive, W.me.mode = true, 1; W:arrive(TOWN, 100.5, 100.5)
      end
    end },
    function(W, expect)
      expect(W.back and count(W.requests, 'act.interact 778') == 1, 'fact 1: the return is asked for once')
      expect(find(W.transitions, 'portal_heal -> dead (died)'), 'fact 1: death preempts the pending return')
      expect(W.receipt and W.receipt.state == 'failed' and W.receipt.why == 'interrupted: return portal preempted by dead',
        'fact 1: death retires the return receipt')
      expect(tally(W, 'step through a portal') == 1, 'fact 1: the late arrival after death credits no return (the outbound only)')
      expect(not find(W.transitions, 'portal_heal -> decide'), 'fact 1: no return is reported done')
    end)
end

------------------------------------------------------------------------------
-- Fact 2. Quest refresh uses a fresh full-record revision without opening the panel.
-- A stale reward-pending state after services triggers a refresh. A banked point or an
-- unrelated allocation does not prove credit.
------------------------------------------------------------------------------
do
  each('fact 2 revision', { area = TOWN, level = 3, frames = 60, refresh_delay = 20, store = { ['act1.build'] = 'level12' },
    script = function(W)
      local i = not W.asked and find(W.requests, 'act.request_quest_refresh')
      if i then W.asked = frame_of(W.requests[i]) end
      if W.asked and W.frame == W.asked + 1 then
        W.me.skill_points, W.me.stat_points = 1, 5 -- a banked point and an allocation
        W.quests[1].bits = 7 -- and the bits change
      end
    end },
    function(W, expect)
      local _, synced = find(W.transitions, 'sync_quests -> decide (quest record refreshed)')
      expect(synced and frame_of(synced) == W.asked + 20,
        'fact 2: a banked point, an allocation or changed bits do not settle the refresh; the fresh revision does')
      expect(count(W.requests, 'act.request_quest_refresh') == 1, 'fact 2: one refresh request')
      expect(count(W.requests, 'act.quest_log') == 0, 'fact 2: the quest panel is never opened')
    end)
end

do -- a reward still pending after services: refreshed again, never read from a banked point
  each('fact 2 pending', { area = TOWN, level = 3, den = 'pending', frames = 160, store = { ['act1.build'] = 'level12' },
    npcs = { Akara = { id = 211, name = 'Akara', x = 104, y = 100 } },
    loaded = function(W) W.me.skill_points = 1 end },
    function(W, expect)
      expect(find(W.transitions, 'town -> sync_quests (confirm the Den reward after town services)'),
        'fact 2: a stale reward-pending record after services sends her to refresh, a banked point notwithstanding')
      expect(count(W.requests, 'act.quest_log') == 0, 'fact 2: the quest panel is never opened')
      expect(count(W.requests, 'act.request_quest_refresh') >= 2, 'fact 2: each check asks for a fresh record')
    end)
end

------------------------------------------------------------------------------
-- Fact 4. A waypoint ride must prove the destination. A refusal excludes that
-- destination for the current game. A delayed panel close retains ownership. A fresh
-- game may check access again.
------------------------------------------------------------------------------
local refused_store
do
  each('fact 4 refusal', { area = TOWN, level = 7, frames = 40, key_delay = 5, waypoints = { [TOWN] = true },
    store = field({ ['act1.Diff.wp.3'] = true }),
    script = function(W)
      local i = not W.closing and find(W.requests, 'act.key 27')
      if i then
        W.closing, W.struck = frame_of(W.requests[i]), W.store['act1.Diff.wp.3'] == nil
        W.at_refusal = {} -- the store as the refusal left it, for the next game
        for k, v in pairs(W.store) do W.at_refusal[k] = v end
      end
      if W.closing and W.frame == W.closing + 5 then W.waypoints[3] = true end -- the list shows it now
    end },
    function(W, expect)
      expect(W.closing and count(between(W, 1, W.closing), 'act.waypoint') == 0,
        'fact 4: a destination the panel does not list is refused without a ride request')
      expect(#between(W, W.closing + 1, W.closing + 4) == 0,
        'fact 4: a delayed panel close keeps ownership without another request')
      expect(W.struck, 'fact 4: the refusal strikes the remembered waypoint')
      expect(count(W.transitions, '-> take_waypoint') == 1 and count(W.requests, 'act.interact 901') == 1
        and count(W.requests, 'act.waypoint') == 0,
        'fact 4: a refused destination is not hers again this game, whatever the list says now')
      expect(find(W.requests, 'trip.to 3'), 'fact 4: she walks instead')
      refused_store = W.at_refusal
    end)
  local carried = refused_store
  each('fact 4 next game, no list', { area = TOWN, level = 7, frames = 60, waypoints = { [TOWN] = true }, store = carried },
    function(W, expect)
      expect(count(W.transitions, '-> take_waypoint') == 0, 'fact 4: the struck record does not re-admit it in a new game')
    end)
  each('fact 4 next game, fresh list', { area = TOWN, level = 7, frames = 60, waypoints = { [TOWN] = true, [3] = true },
    store = carried },
    function(W, expect)
      expect(count(W.requests, 'act.waypoint 3') == 1, 'fact 4: a fresh game admits it again from a fresh read of the list')
    end)
end

------------------------------------------------------------------------------
-- Fact 10. A players count affects eligible future spawns. The assignment is proved
-- before the first possible activation, the opening's included. Resident cohorts keep
-- the life they spawned with.
------------------------------------------------------------------------------
for _, mode in ipairs({ 'refuse', 'unack', 'stale' }) do -- no proof, no step
  each('fact 10 ' .. mode, { area = TOWN, level = 1, den = 'open', frames = 60, waypoints = { [TOWN] = true },
    players_mode = mode, errors = true, store = { ['act1.build'] = 'level12' } },
    function(W, expect)
      expect(count(W.requests, 'act.players 8') == 1 and W.error and W.error:find('PX: player-count request', 1, true),
        'fact 10: an unproved count stops the opening (' .. mode .. ')')
      expect(count(W.requests, 'trip.to') == 0 and count(W.requests, 'act.move') == 0,
        'fact 10: the count is set and acknowledged before the first step toward where it spawns (' .. mode .. ')')
    end)
end

do -- after the Den: residents within reach hold it; not while busy; one proved assignment, never resent
  each('fact 10 residents', { area = COLD_PLAINS, level = 9, frames = 200, store = field(),
    loaded = function(W) W.hostiles = { zombie(55, 509, 500) }; W.hostiles[1].life_percent = 200 end,
    script = function(W)
      if not W.killed and W.hostiles[1] and not W.hostiles[1].alive then W.killed = W.frame; W.busy = true end
      if W.killed and W.frame == W.killed + 10 then W.busy = false end
    end },
    function(W, expect)
      local i, set = find(W.requests, 'act.players 5')
      expect(W.killed and set, 'fact 10: quiet and ready, the count is assigned')
      expect(frame_of(set) > W.killed, 'fact 10: monsters already about keep the life they spawned with')
      expect(frame_of(set) >= W.killed + 10, 'fact 10: not while she is in the middle of something')
      expect(count(W.requests, 'act.players') == 1, 'fact 10: an assignment in force is not sent again')
    end)
end

print('pilot dispatch fixtures passed through both drivers')
