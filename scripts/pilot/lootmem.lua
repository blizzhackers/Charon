-- Loot memory (build field `loot_memory`, variant `lootmem` in lib/builds): what she wanted and
-- did not get, walked back for once the fight is over, when the walk is worth it. Swapped in by
-- reference when the pilot is made (game/pilot.lua), in place of the ported `reflexes` of
-- pilot/adapter.lua, which it calls first and unchanged.
--
--   local memory = require('pilot.lootmem').new(deps)
--   P.reflexes = memory.wrap(P.reflexes)
--
-- What was wrong (2026-11-23): lib/loot walks to an item only while lib/combat's `loot_safe`
-- allows it and only within its own radius, and nothing remembers an item once the search has
-- carried her out of that radius. In the first 490 s of two instrumented runs she left 939 gold
-- of value on the ground in items lib/loot itself had judged wanted.
--
-- The decision, and nothing else (scripts/pilot/DESIGN.md section 10; the review of 2026-11-23,
-- work/yarb/council/e-min-sol-1.md section 3):
--   remember  an item lib/loot judges wanted (its trace hook: `judged`, wanted true) while the
--             opening's price of gold applies, with its id, class, quality, place, game and area
--             and what it is worth as it lies: a pile of gold its amount, a potion the shop's price
--             for it (lib/loot's own cap for the kind decides whether it is wanted), anything else
--             the client's quote for it at its own quantity. At most MEMORY items, oldest out.
--   retire    when lib/loot declines it or gives it up (`judged` false, `abandoned`), when it is
--             received (`picked`; a pile of gold gone from the ground after a pickup request),
--             when it is gone from a room the client holds live, when the live match is ambiguous
--             or another item has its id, when she leaves its area, after ATTEMPTS failed
--             attempts or ATTEMPTS decisions that it is not worth it; everything on a new game.
--   fetch     when the incumbent's reflexes have nothing to do this tick (no fight, no pickup, no
--             container), combat holds no target, no other movement owner holds her (lib/loot's
--             own `can_walk`), she is in a state a detour may interrupt (`STATES`) and in no avoid
--             zone. A candidate is matched to exactly one live ground item, lib/loot's own wanted
--             test is run on it again (with the pack's free cells, as lib/loot counts them) and,
--             for what goes in the pack, a place for it is found (lib/gear free_cell); lib/loot's
--             own suppression (`ignored`) is respected; the incumbent's safety test (`loot_safe`)
--             must pass for the first leg. And the detour must be worth it:
--               extra = (route to it + PICKUP_S x pace + straight line on to her route's goal
--                        - route to that goal) / pace
--               extra <= min(what is left of the trip's budget, value x price of gold)
--             nearest first. (The leg on from the item is a straight line, never more than the
--             walk it saves: no route from an arbitrary point is planned. With no route goal the
--             detour is there and back.) The walk is a lib/move route; the incumbent's own pickup
--             takes the item (its grab within reach, its approach within its radius): no second
--             pickup sender.
--   budgets   one of TRIP_S a trip, from its start, that pauses (the incumbent's own work, a
--             fight), retries and retargets all draw on; and AREA_TRIPS trips or AREA_S seconds an
--             area visit, whichever first.
-- The price of gold is the opening band's (`pre_credit`, the only band whose quotes may decide:
-- pilot/macro.lua); once the Den is credited there is none, and memory is cleared.
--
-- Plain Lua over explicit inputs. `deps`:
--   now(), game_id(), me()
--   trace(), set_trace(f)  lib/loot's trace hook, read and set (the harness's ground ledger may set
--                          its own after the pilot is made: the hook is chained, never replaced)
--   value(item)            what the item is worth in gold as it lies, and its kind ('gold', 'shop',
--                          'sale'), or nil
--   price()                seconds a gold piece is worth now, or nil when none may decide
--   pace(me)               her pace, subtiles a second
--   path(me, x, y)         the route's length from her, in subtiles, or nil
--   goal(me)               where her own route is going, { x, y }, or nil
--   safe(me, point)        the incumbent's safety test for walking to a point (combat:loot_safe)
--   can_walk(me)           lib/loot's own movement guard (another owner holds her: false)
--   wanted(item)           lib/loot's wanted test on a live item, with the pack's free cells
--   fits(item)             a place in the pack for it (true for gold and potions)
--   ignored(id)            lib/loot's own suppression of an item
--   fighting(), state(), zones()   whether combat holds a live target; the machine's state; the avoid zones { x, y, radius }
--   unit(id), ground()     the client's unit for an item id; the client's items
--   live(x, y)             whether the client holds the room at a place live (its units are known)
--   mover                  a lib/move mover of its own
--   log(line)
local lootmem = {}

lootmem.TRIP_S = 10      -- a trip's budget, pauses, retries and retargets included
lootmem.AREA_TRIPS = 3   -- trips an area visit
lootmem.AREA_S = 20      -- seconds of trips an area visit
lootmem.ATTEMPTS = 2     -- failed attempts at one item, then it is retired
lootmem.MEMORY = 32      -- remembered items at most; the oldest goes first
lootmem.DECIDE_MS = 1000 -- after a decision that planned routes (two at most), the next is this far off
lootmem.PICKUP_S = 0.5   -- the pickup itself: lib/loot's PICKUP_MS pacing between requests
lootmem.PLACE = 1.5      -- a live item matches a remembered one within this of its place
lootmem.LEG = 11.5       -- the safety test's point: lib/combat's LOOT_WALK (12) less a margin
-- The states a trip may interrupt: clearing, searching, levelling and travelling. Not the
-- opening's marker portal, a waypoint's activation, the corpse, a town visit or any recovery.
lootmem.STATES = { opening_moor = true, opening_clear = true, clear = true, farm = true, travel = true }

local function distance(a, b) return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2) end
local function inside(zones, p)
  for _, zone in ipairs(zones) do
    if (p.x - zone.x) ^ 2 + (p.y - zone.y) ^ 2 < zone.radius ^ 2 then return true end
  end
  return false
end

function lootmem.new(deps)
  local memory, count, serial = {}, 0, 0
  local game, trip, decided_at, visit, routed = nil, nil, nil, nil, false
  local previous, hook
  local log = deps.log

  local function describe(e)
    return string.format('id=%s code=%s class=%s value=%s kind=%s', tostring(e.id), tostring(e.code),
      tostring(e.class_id), tostring(e.value), tostring(e.kind))
  end
  local function retire(id, why)
    local entry = memory[id]
    if not entry then return end
    memory[id], count = nil, count - 1
    log(string.format('lootmem: retire %s attempts=%d (%s)', describe(entry), entry.attempts, why))
    if trip and trip.target == id then trip.target = nil end
  end
  local function clear(why)
    for id in pairs(memory) do memory[id] = nil end
    if count > 0 then log(string.format('lootmem: forget all %d (%s)', count, why)) end
    count = 0
    if trip then trip = nil; deps.mover:stop() end
  end

  -- A new game: nothing remembered carries over (asked by the hook and by each tick, whichever
  -- comes first in the game).
  local function sync_game()
    local id = deps.game_id()
    if id ~= game then
      clear('new game')
      game, visit = id, nil
    end
  end

  local function remember(item)
    sync_game()
    local entry = memory[item.id]
    if entry then
      if entry.class_id == item.class_id and entry.quality == item.quality and item.x then entry.x, entry.y = item.x, item.y end
      return
    end
    local me = deps.me()
    if not me or me.in_town or not item.x or not item.y or not deps.price() then return end
    local value, kind = deps.value(item)
    if not value or value <= 0 then return end
    if count >= lootmem.MEMORY then
      local oldest
      for id, e in pairs(memory) do
        if not oldest or e.serial < memory[oldest].serial then oldest = id end
      end
      retire(oldest, 'memory full')
    end
    serial = serial + 1
    entry = { id = item.id, code = item.code, class_id = item.class_id, quality = item.quality, x = item.x, y = item.y,
      game = game, area = me.area, value = value, kind = kind, serial = serial, attempts = 0, at = deps.now() }
    memory[item.id], count = entry, count + 1
    log(string.format('lootmem: remember %s area=%s at=(%s,%s) distance=%.1f', describe(entry), tostring(me.area),
      tostring(item.x), tostring(item.y), distance(me, item)))
  end

  hook = function(event, item, wanted, reason, terms, picker)
    if item and item.id and memory[item.id] then
      if event == 'judged' and not wanted then
        retire(item.id, 'declined by lib/loot: ' .. tostring(reason))
      elseif event == 'abandoned' then
        retire(item.id, 'abandoned by lib/loot: ' .. tostring(reason))
      elseif event == 'picked' then
        retire(item.id, 'received: carried')
      elseif event == 'requested' and wanted then
        memory[item.id].requested = true
      end
    elseif item and item.id and event == 'judged' and wanted then
      remember(item)
    end
    if previous then return previous(event, item, wanted, reason, terms, picker) end
  end
  local function chain()
    local current = deps.trace()
    if current ~= hook then previous = current; deps.set_trace(hook) end
  end
  chain()

  -- The one live ground item a remembered one is, or nil and why. An id the client still holds
  -- must be the same item (class, quality, place); a room loaded again gives its items new ids, so
  -- an id it no longer holds is matched by class, quality and place, and only if one item fits.
  local function match(entry)
    local unit = deps.unit(entry.id)
    if unit and unit.location == 'ground' then
      if unit.class_id ~= entry.class_id or unit.quality ~= entry.quality or not unit.x
        or distance(unit, entry) > lootmem.PLACE then return nil, 'another item has its id' end
      return unit
    end
    if unit then return nil, entry.requested and 'received: off the ground after a request' or 'off the ground' end
    local found, n = nil, 0
    for _, u in ipairs(deps.ground()) do
      if u.location == 'ground' and u.class_id == entry.class_id and u.quality == entry.quality and u.x
        and distance(u, entry) <= lootmem.PLACE then found, n = u, n + 1 end
    end
    if n == 1 then return found, 'id changed' end
    if n > 1 then return nil, 'ambiguous' end
    if not deps.live(entry.x, entry.y) then return nil, 'unobserved' end
    if entry.requested then return nil, 'received: gone from the ground after a request' end
    return nil, 'gone'
  end
  local function rebind(entry, unit)
    memory[entry.id] = nil
    log(string.format('lootmem: rebind %s to id=%s (room loaded again)', describe(entry), tostring(unit.id)))
    if trip and trip.target == entry.id then trip.target = unit.id end
    entry.id = unit.id
    memory[unit.id] = entry
  end

  -- The point the safety test is asked about: the route's next point (or the item), no farther
  -- than the incumbent's own walk.
  local function leg(me, point)
    local d = distance(me, point)
    if d <= lootmem.LEG then return { x = point.x, y = point.y } end
    return { x = me.x + (point.x - me.x) * lootmem.LEG / d, y = me.y + (point.y - me.y) * lootmem.LEG / d }
  end
  local function free(me)
    return not me.in_town and lootmem.STATES[deps.state()] and not deps.fighting() and deps.can_walk(me)
      and not inside(deps.zones(), me)
  end

  local function attempt_failed(entry, why)
    entry.attempts = entry.attempts + 1
    if entry.attempts >= lootmem.ATTEMPTS then retire(entry.id, 'attempts used: ' .. why) end
  end
  local function end_trip(me, why)
    local spent = (deps.now() - trip.started) / 1000
    visit.seconds = visit.seconds + spent
    log(string.format('lootmem: trip ends after %.2f s (%s); area %s: %d trips, %.2f s', spent, why,
      tostring(me.area), visit.trips, visit.seconds))
    if trip.target and memory[trip.target] then
      local entry = memory[trip.target]
      log(string.format('lootmem: attempt %s planned=%.2f realized=%.2f outcome=%s', describe(entry), trip.planned,
        (deps.now() - trip.attempt_at) / 1000, why))
      attempt_failed(entry, why)
    end
    trip = nil
    deps.mover:stop()
  end

  -- The best candidate within `budget` seconds, or nil. One decision: at most two routes.
  local function choose(me, budget)
    local price = deps.price()
    if not price then return nil end
    local zones, list = deps.zones(), {}
    for id, entry in pairs(memory) do
      if entry.area ~= me.area or entry.game ~= game then
        list[#list + 1] = { retire = id, why = 'area left' }
      else
        list[#list + 1] = { entry = entry, d = distance(me, entry) }
      end
    end
    table.sort(list, function(a, b)
      if (a.retire ~= nil) ~= (b.retire ~= nil) then return a.retire ~= nil end
      if a.retire then return a.retire < b.retire end
      if a.d ~= b.d then return a.d < b.d end
      return a.entry.id < b.entry.id
    end)
    local pace = deps.pace(me)
    local goal = deps.goal(me)
    for _, row in ipairs(list) do
      if row.retire then
        retire(row.retire, row.why)
      else
        local entry = row.entry
        local unit, why = match(entry)
        if not unit then
          if why ~= 'unobserved' then retire(entry.id, why) end
        else
          if why == 'id changed' then rebind(entry, unit) end
          local limit = math.min(budget, entry.value * price)
          -- The straight line is the least the detour can be: worth a route only within the limit.
          if row.d / pace <= limit and not inside(zones, unit) and not deps.ignored(unit.id) then
            if not deps.wanted(unit) then
              retire(entry.id, 'no longer wanted by lib/loot')
            elseif not deps.fits(unit) then
              retire(entry.id, 'no place in the pack')
            else
              routed = true
              local there = deps.path(me, unit.x, unit.y)
              local extra
              if there and goal then
                local onward = deps.path(me, goal.x, goal.y) or distance(me, goal)
                extra = (there + lootmem.PICKUP_S * pace + math.min(distance(unit, goal), there + onward) - onward) / pace
              elseif there then
                extra = 2 * there / pace + lootmem.PICKUP_S
              end
              if not extra or extra > limit then
                log(string.format('lootmem: not worth it %s distance=%.1f extra=%s limit=%.2f', describe(entry), row.d,
                  extra and string.format('%.2f', extra) or 'no route', limit))
                -- Weighed twice and not worth it: it would be weighed every second from here on.
                entry.refusals = (entry.refusals or 0) + 1
                if entry.refusals >= lootmem.ATTEMPTS then retire(entry.id, 'not worth it twice') end
                return nil
              end
              if not deps.safe(me, leg(me, unit)) then return nil end
              return entry, unit, extra, row.d
            end
          end
        end
      end
    end
  end

  local function dispatch(me, entry, unit, extra, d)
    trip.target, trip.planned, trip.attempt_at = entry.id, extra, deps.now()
    log(string.format('lootmem: fetch %s distance=%.1f planned=%.2f budget=%.2f', describe(entry), d, extra,
      trip.budget - (deps.now() - trip.started) / 1000))
    deps.mover:to(unit.x, unit.y)
  end

  local function continue(me)
    if deps.now() - trip.started >= trip.budget * 1000 then end_trip(me, 'budget spent'); return false end
    if not free(me) then return false end -- a pause: the trip's clock runs on
    local entry = trip.target and memory[trip.target]
    if not entry then
      -- Received or retired: another target on what is left of the budget, or home.
      local left = trip.budget - (deps.now() - trip.started) / 1000
      local next_entry, unit, extra, d = choose(me, left)
      if not next_entry then end_trip(me, 'nothing more worth it'); return false end
      dispatch(me, next_entry, unit, extra, d)
      entry = next_entry
    end
    local unit, why = match(entry)
    if not unit then
      if why ~= 'unobserved' then retire(entry.id, why) end
      return continue(me)
    end
    if why == 'id changed' then rebind(entry, unit) end
    local path = deps.mover.path
    local next_point = path and deps.mover.index and path[deps.mover.index] or unit
    if not deps.safe(me, leg(me, next_point)) then end_trip(me, 'unsafe'); return false end
    local status = deps.mover:tick()
    if status == 'failed' or status == 'idle' then end_trip(me, 'route ' .. tostring(status)); return false end
    if status == 'arrived' then
      -- Beside it and not taken: the incumbent's pickup had its chance.
      end_trip(me, 'arrived, not received')
      return false
    end
    return true
  end

  local function start(me)
    if visit.trips >= lootmem.AREA_TRIPS or visit.seconds >= lootmem.AREA_S then return false end
    local t = deps.now()
    if decided_at and t - decided_at < lootmem.DECIDE_MS and t >= decided_at then return false end
    if not free(me) then return false end
    local budget = math.min(lootmem.TRIP_S, lootmem.AREA_S - visit.seconds)
    -- The gate counts from a decision that planned a route: the cheap checks run every tick.
    routed = false
    local entry, unit, extra, d = choose(me, budget)
    if routed then decided_at = t end
    if not entry then return false end
    visit.trips = visit.trips + 1
    trip = { started = t, budget = budget }
    dispatch(me, entry, unit, extra, d)
    return continue(me)
  end

  -- The ported reflexes, then the fetch when they have nothing to do.
  local function wrap(reflexes)
    return function(me, sight, worth, only)
      chain()
      sync_game()
      if not visit or visit.area ~= me.area then
        if trip then end_trip(me, 'area left') end
        visit = { area = me.area, trips = 0, seconds = 0 }
      end
      local busy = reflexes(me, sight, worth, only)
      if busy then return busy end -- the incumbent's own work: a trip pauses, its clock runs on
      if count == 0 and not trip then return busy end
      if not deps.price() then clear('the Den is credited'); return busy end
      if trip then return continue(me) end
      return start(me)
    end
  end

  return { wrap = wrap, hook = hook, memory = memory,
    remembered = function() return count end, trip = function() return trip end }
end

return lootmem
