-- A short, checked step toward a sale that helps fund the next trips.
--   local salvage = require('pilot.salvage').new(P)
--   best = salvage:consider(me, refused_item, best) -- in loot:approach
--   if best and salvage:step(me, best) then return end
-- The ordinary pickup path still owns every actual pickup. Only an item
-- already wanted and able to fit can be offered here, on this frame alone.
local salvage = {}
salvage.__index = salvage
local world = require 'lib.world'
local stamina = require 'lib.stamina'
local intent = require 'lib.intent'
local straight = require 'pilot.straight'
local RADIUS = 12       -- matches the valuable-item search
local CLOSE = 5         -- leave monsters in immediate reach to combat
local RUN, WALK = 14.1, 9.4 -- subtiles per second, unmodified on foot
local REACH = 2         -- aim a cell inside ordinary pickup range
local WINDOW = .6       -- include a following cast in the missile forecast
local RESTOCKS = 2      -- next restock plus the one after a portal return
-- Discount the lost capacity as if every pool refill used all of it.
-- The 30 stock-drop starts had up to 41 levels plus visits/game starts.
-- Allow 13 more pools for passive recovery over the 25-minute target.
local REFILLS = 54

function salvage.new(pilot)
  return setmetatable({p=pilot, attempts={}}, salvage)
end

-- Mana capacity worth exchanging for extra doses on this visit. Fund
-- the scroll and healing first, then cap by the shop's actual order.
function salvage.mana_budget(p, me, wanted, quote)
  if not quote or quote <= 0 then return end
  local held = p.stock.carried(true)
  if held.mp + held.rv >= p.OPENING.stock then return end
  local cash = p.stock.gold(me)
  local fee = math.max(0, wanted.hp - held.hp) * p.HEALING_POTION_GOLD
    + math.max(0, wanted.tsc - held.tsc) * p.SCROLL_GOLD
  local function doses(gold)
    return math.min(wanted.mp - held.mp, math.floor(math.max(0, gold - fee) / p.MANA_POTION_GOLD))
  end
  local before = doses(cash)
  if held.mp + held.rv + before >= p.OPENING.stock then return end
  local extra = doses(cash + quote) - before
  if extra <= 0 then return end
  return extra * p.stock.MANA_DOSES.mp1 * p.stock.MANA_COEFFICIENT[me.class] / REFILLS
end

-- A return from the road can spend the whole purse on mana in the
-- most favourable case. Count a sale only for doses the old purse could
-- not buy, even then, after funding the complete healing and portal order.
-- Reserve pack space as well as gold. The extra doses must outweigh
-- the capacity lost over REFILLS full pools.
function salvage.refill_budget(p, me, wanted, quote, room)
  if not quote or quote <= 0 then return end
  local held = p.stock.carried(true)
  local mana = wanted.mp - held.mp
  local hp = math.max(0, wanted.hp - held.hp)
  local scrolls = math.max(0, wanted.tsc - held.tsc)
  if mana <= 0 or mana + hp + scrolls > room then return end
  local cash, price = p.stock.gold(me), p.MANA_POTION_GOLD
  local fee = hp * p.HEALING_POTION_GOLD + scrolls * p.SCROLL_GOLD
  local before = math.floor(cash / price)
  local after = math.min(mana, math.floor((cash + quote - fee) / price))
  if after <= before then return end
  return (after - before) * p.stock.MANA_DOSES.mp1 * p.stock.MANA_COEFFICIENT[me.class] / REFILLS
end

local function attempt(self, me, item)
  local a = self.attempts[item.id]
  if a and a.area == me.area and a.code == item.code and a.class_id == item.class_id
    and a.x == item.x and a.y == item.y then return a end
end

function salvage:consider(me, item, best)
  local p = self.p
  local deadline = p.bot.travel_deadline
  if not deadline or charon.wall() >= deadline or item.location ~= 'ground'
    or p.loot_lib.POTIONS_AND_GOLD[item.code] or p.loot_lib.SUPPLIES[item.code] then return best end
  local d = world.distance(me, item)
  if d <= p.loot_lib.GRAB_RANGE or d > RADIUS then return best end
  local a = attempt(self, me, item)
  if a and a.stopped then return best end
  local quote = town.sell_value(item)
  local opening = p.loot_lib.fund_den and (me.level or 99) <= 3 and (me.area == 2 or me.area == 3)
  if not quote or quote < (opening and p.MANA_POTION_GOLD or p.SCROLL_GOLD) then return best end
  local gap = RESTOCKS * p.restock_gold() + p.RAVEN.staff_fund(me) - p.stock.gold(me)
  local credit = math.min(quote, gap)
  if credit <= 0 then return best end
  local bid = credit / math.max(1, d - REACH)
  if best and bid <= best.bid then return best end
  return {item=item, distance=d, bid=bid, credit=credit, frame=charon.client_frame()}
end

-- Re-evaluate only the straight suffix. If the native client took a
-- different path, this leg no longer owns any subsequent tick.
local function price(p, me, o, path, endpoint, bid, motion, deadline)
  local c = p.combat
  if charon.wall() >= deadline or not c:ground_clear(me, endpoint) then return end
  local leg = map.evaluate_safe_leg(o, path)
  if not leg or not leg.found or not leg.coordinate_footprint or leg.x ~= endpoint.x or leg.y ~= endpoint.y
    or leg.capture_frame ~= bid.frame or leg.area ~= me.area or leg.player_id ~= me.id
    or leg.game_id ~= charon.game_id() or leg.map_revision ~= motion.map_revision then return end
  if #o.missiles > 0 and map.missile_exposure(o.missiles, me.x, me.y, leg.x+.5, leg.y+.5, o.pace*WINDOW) > 0 then return end
  local exposure = leg.loss_there + math.max(0, leg.risk_there - leg.risk_here)
  local dose = p.stock.HEALTH_DOSES.hp1 * (p.stock.HEALTH_COEFFICIENT[me.class] or 1)
  -- Price both directions, charging a second of diversion at one scroll.
  local cost = exposure * me.life * p.HEALING_POTION_GOLD / dose + 2 * leg.travel_seconds * p.SCROLL_GOLD
  if (1 - exposure)*me.life >= me.max_life*p.PORTAL_DANGER_LIFE and cost < bid.credit
    and charon.wall() < deadline then return leg, cost end
end

function salvage:step(me, bid)
  local p, item, d = self.p, bid.item, bid.distance
  local m, c, frame = p.bot, p.combat, charon.client_frame()
  local deadline = m.travel_deadline
  local opening = p.loot_lib.fund_den and (m:is('opening_clear') or m:is('den_marker') or m:is('opening_moor'))
  if not deadline or charon.wall() >= deadline or bid.frame ~= frame or me.in_town or not me.alive
    or not (m:is('farm') or m:is('clear') or m:is('travel') or opening) or me.cursor_item or p.stock.cursor_owned(me)
    or not act.ready() or not p.loot.can_walk(me) or c.transit_held or c:holds_ordinary_retreat(me)
    or c.plan and (c.plan.pressure or c.plan.missile) or p.trip.mover:owns_object()
    or not map.line_of_sight(me.x, me.y, item.x, item.y) then return end
  local motion = game.motion()
  if not straight.free(motion, me.id, frame) or motion.area ~= me.area or motion.game_id ~= charon.game_id() then return end
  c:observe_missiles(me)
  if not c:ground_clear(me) or #c:hostiles(me, CLOSE) > 0 then return end
  local walk = stamina.walk(me, true)
  local o = {threats=c:threats(me), missiles=c.missile_lanes, hazards=c.ground_hazards,
    coordinate_footprint=true, risk=true, clearance=1, occupied=1, lead=.5, radius=RADIUS, pace=walk and WALK or RUN}
  if #o.threats > 256 or #o.missiles > 64 or #o.hazards > 128 or charon.wall() >= deadline then return end
  local a = attempt(self, me, item)
  if a then
    if a.stopped then return end
    if d < a.distance and frame == a.frame + 1 and walk == a.walk and a.leg
      and straight.exact(motion, a.leg, me, frame, nil, walk) then
      for i, cell in ipairs(a.path) do
        if cell.x == math.floor(me.x) and cell.y == math.floor(me.y) then
          for _ = 1, i do table.remove(a.path, 1) end
          break
        end
      end
      if #a.path > 0 then
        if not price(p, me, o, a.path, a.leg, bid, motion, deadline) then return end
        a.distance, a.frame = d, frame
        return true
      end
    end
    -- No unbounded resends. Every new leg must start at least one cell
    -- nearer in radial distance, even if a different action intervened.
    if math.ceil(d) >= math.ceil(a.issued) then return end
  end
  o.target, o.range, o.range_weight = {x=item.x,y=item.y}, REACH, 4
  local pick = map.safe_spot(o)
  if not pick or not pick.found or not pick.path or charon.wall() >= deadline then return end
  local point, k, first = c.tactical_leg(me, pick.path)
  if not point or not k or k-first+1 > 4 or world.distance(item, {x=point.x+.5,y=point.y+.5}) >= d then return end
  local path = {}
  for i = first, k do path[#path+1] = pick.path[i] end
  o.target, o.range, o.range_weight = nil, nil, nil
  local leg, cost = price(p, me, o, path, point, bid, motion, deadline)
  if not leg or not act.ready() or charon.client_frame() ~= frame then return end
  intent.purpose, intent.step = 'loot:fund', nil
  local sent, receipt = act.move_observed(point.x, point.y, walk)
  local accepted = sent and straight.accepted(receipt, leg, me, frame, walk)
  self.attempts[item.id] = {area=me.area, code=item.code, class_id=item.class_id, x=item.x, y=item.y,
    issued=d, distance=d, frame=frame, walk=walk, stopped=not accepted,
    leg=accepted and {x=leg.x, y=leg.y, game_id=leg.game_id, map_revision=leg.map_revision} or nil, path=accepted and path or nil}
  print(string.format('salvage: %s %d at %.1f, credit %d cost %.1f, leg %d,%d %s', item.code,
    item.id, d, bid.credit, cost, point.x, point.y, accepted and 'confirmed' or 'unconfirmed'))
  return true
end

return salvage
