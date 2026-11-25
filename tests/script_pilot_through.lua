-- A route that goes through kept-off ground for want of a way round (scripts/pilot/adapter.lua
-- route_through): the trip's on her way, and while levelling the search's as well.
--
-- 1. While levelling, with the search's route `through` a solid zone she stands in, reflexes does
--    not walk her out of it (leave_reach is not asked): on seed 201418 the two turned her about in
--    Tower Cellar Level 2 for four minutes, 1,523 requests and no subtile gained.
-- 2. With the search's route going round (not `through`), she is walked out as before.
-- 3. On her way (travel sight), only the trip's route counts, as before: the search's does not.
-- 4. With the trip's route `through`, nothing walks her out, as before.
-- 5. worth_filter: a kept-off pack that pays is fought, on purpose, while the search's route goes
--    through it; not otherwise (worth refuses what stands in a zone).
-- 6. Planted fault: route_through asking only the trip's mover (as before the fix) fails case 1.
--
-- Run in a Lua state of its own (tests/script_host.cpp); paths are relative to the repository root.
local PW = dofile('tests/pilot_world.lua')
package.path = 'scripts/?.lua;' .. package.path
local real_print = PW.real_print

local P
local checked = false
PW.run('scripts/game/pilot.lua', { area = PW.COLD_PLAINS, frames = 3,
  store = { ['act1.build'] = 'level12', ['act1.Diff.waypoints_read'] = true },
  setup = function()
    local state = require('pilot.state')
    local new = state.new
    state.new = function(...) P = new(...); return P end
  end,
  script = function(W)
    if W.frame ~= 3 then return end
    assert(P, 'the pilot state was captured')
    local me = game.me()
    local zone_id = 9001
    P.avoided[zone_id] = { x = me.x, y = me.y + 10, radius = 12, area = me.area, at = charon.now(), pass = false }
    local asked = 0
    local leave = P.leave_reach
    P.leave_reach = function() asked = asked + 1; return true end
    local explorer, trip_through = P.explorer, P.trip.mover.through
    local function with(search_through, trip, sight, worth)
      asked = 0
      P.explorer = { mover = { through = search_through } }
      P.trip.mover.through = trip
      P.reflexes(me, sight, worth)
      return asked
    end
    -- 1 to 4.
    assert(with(true, false, 24, true) == 0, 'levelling, the search\'s route through: she is not walked out')
    assert(with(false, false, 24, true) == 1, 'levelling, the search\'s route round: she is walked out')
    assert(with(true, false, P.TRAVEL_SIGHT, nil) == 1, 'on her way only the trip\'s route counts')
    assert(with(false, true, 24, true) == 0 and with(false, true, P.TRAVEL_SIGHT, nil) == 0, 'the trip\'s route through: not walked out')
    -- 5. A pack that pays, kept off, while the search's route goes through it.
    local unit = { id = zone_id, x = me.x, y = me.y + 10, area = me.area, alive = true, class_id = 19, life_percent = 100 }
    local paying = P.AVOID.paying
    P.AVOID.paying = function() return true end
    P.trip.mover.through = false
    P.explorer = { mover = { through = true } }
    assert(P.worth_filter(me)(unit) == true, 'a paying kept-off pack is fought while the search\'s route goes through it')
    P.explorer = { mover = { through = false } }
    assert(not P.worth_filter(me)(unit), 'and not while it goes round')
    P.AVOID.paying = paying
    -- 6. Planted fault: the guard as it was.
    local fixed = P.route_through
    P.route_through = function() return P.trip.mover.through == true end
    assert(with(true, false, 24, true) == 1, 'the planted fault is caught: the old guard walks her out')
    P.route_through = fixed
    P.leave_reach, P.explorer, P.trip.mover.through = leave, explorer, trip_through
    P.avoided[zone_id] = nil
    checked = true
  end })
assert(checked, 'the checks ran')
real_print('script_pilot_through: all cases passed')
