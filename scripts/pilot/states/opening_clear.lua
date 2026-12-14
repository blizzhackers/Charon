-- The `opening_clear` state.
--
-- Ported from game/act1.lua (lines 3893-3919) as it stood on 2026-11-23, without change of
-- behaviour (scripts/pilot/ADAPTER.md). The code runs with the pilot's state
-- table as its environment (pilot/state.lua): a name that was a chunk-level local
-- of act1 is a field of that table, shared by every pilot module.
return function(P)
setfenv(1, P)
local intent = require('lib.intent')
local FUNDING_WALK_MS = 2000 -- absolute bound for one short leg
local FUNDING_PROGRESS_MS = 160 -- yield to exploration after four ordinary game frames without progress
local funding, funding_tried, funding_landing

local function funding_log(item, why)
  print(string.format('opening: funding %s id=%s %s', item.code, item.id, why))
end

local function observe_funding(item)
  if funding and (funding.checked or funding.id == item.id) then return end
  if not loot_lib.sellable(item) then return end
  local quote = loot_lib.sell_value(item)
  if quote and (item.quantity or 0) > 0 and (item.max_stack or 0) > item.quantity then
    quote = quote * item.quantity / item.max_stack
  end
  if not quote or quote < MANA_POTION_GOLD or funding and quote <= funding.quote then return end
  funding = { id = item.id, code = item.code, class_id = item.class_id, x = item.x, y = item.y, quote = quote }
  funding_log(funding, string.format('remembered at %d gold', quote))
end

local function pursue_funding(me, doses)
  if not funding or bot.travel_deadline and charon.wall() >= bot.travel_deadline then return false end
  local item = game.unit('item', funding.id)
  if not item or item.location ~= 'ground' or item.code ~= funding.code or item.class_id ~= funding.class_id
    or item.x ~= funding.x or item.y ~= funding.y then
    funding_log(funding, 'original ground item no longer loaded')
  elseif funding_landing then
    -- Ordinary reflexes get first claim each tick, including the pickup and any new fight.
    local landing = funding_landing
    local distance = world.distance(me, landing)
    if distance < landing.distance then landing.progress_at, landing.distance = now(), distance end
    if world.distance(me, item) <= loot.radius then
      funding_log(funding, 'within ordinary loot range')
    elseif landing.progress_at and now() - landing.progress_at < FUNDING_PROGRESS_MS
      and now() < landing.until_ms and combat:loot_safe(me, landing)
      and (not bot.travel_deadline or charon.wall() < bot.travel_deadline) then
      return true
    else
      funding_log(funding, 'walk ended before reaching ordinary loot range')
    end
  elseif not act.ready() then
    return false
  else
    local checked = funding.checked
    local lanes = #(combat.missile_lanes or {})
    if checked and world.distance(me, checked) < 1 and checked.kills == combat.kills
      and checked.lanes == lanes and checked.doses == doses then return false end
    funding.checked = { x = me.x, y = me.y, kills = combat.kills, lanes = lanes, doses = doses }
    local quote = loot_lib.sellable(item) and town.sell_value(item)
    if not quote or quote < MANA_POTION_GOLD then
      funding_log(funding, 'live quote no longer funds a potion')
    elseif not loot.can_walk(me) then
      funding_log(funding, 'combat still owns a checked leg')
    else
      -- One nearby landing, with a straight corridor for ordinary loot to take over.
      local landing = { x = math.floor((me.x + item.x) / 2), y = math.floor((me.y + item.y) / 2) }
      if world.distance(me, item) <= loot.radius then
        funding_log(funding, 'ordinary loot approach vetoed within range')
      elseif world.distance(landing, item) > loot.radius then
        funding_log(funding, 'outside a single nearby leg')
      elseif not map.line_clear(landing.x, landing.y, item.x, item.y) then
        funding_log(funding, 'no clear continuation to the drop')
      elseif not combat:loot_safe(me, landing) then
        funding_log(funding, 'combat safety vetoed the approach leg')
      elseif not bot.travel_deadline or charon.wall() < bot.travel_deadline then
        local walk = stamina.walk(me)
        local send = act.move_observed or act.move
        funding_tried = true
        intent.purpose = 'opening:funding'
        local accepted, receipt = send(landing.x, landing.y, walk)
        if accepted then
          landing.distance = world.distance(me, landing)
          if receipt and receipt.status == 'active_exact' and receipt.same_context == true
            and receipt.x == landing.x and receipt.y == landing.y and receipt.walk == walk
            and receipt.player_id == me.id and receipt.area == me.area then landing.progress_at = now() end
          landing.until_ms, funding_landing = now() + FUNDING_WALK_MS, landing
          funding_log(funding, string.format('checked leg toward a %d-gold drop', quote))
          return true
        end
        funding_log(funding, 'move refused')
      else
        funding.checked = checked -- a frame that ran out of time did not veto the leg
      end
    end
    if not funding_tried then return false end
  end
  funding, funding_landing = nil, nil
  return false
end

  -- With the portal by the Den standing: the Blood Moor is cleared, all of
  -- it, as a place where everything must die (see OPENING.clear_moor).
return {
    enter = function(m)
      funding, funding_tried, funding_landing = nil, false, nil
      players(m, 1)
      explorer = explore.new(game.me().area, nil, solid_zones, avoid_zones)
    end,
    tick = function(m)
      local me = game.me()
      if me.area ~= 2 then return 'decide' end
      local direct, why = OPENING.advance(m, me)
      if direct then return direct, why end
      -- Her first spell and her potions: that is what the Moor is cleared for.
      local doses, sales
      if me.level >= OPENING.level or build.opening_funding then doses, sales = means(m, me) end
      if me.level >= OPENING.level and doses >= OPENING.stock then
        m.data.moor_cleared = true
        print(string.format('opening: level %d and stocked (%d mana doses within her means: %d gold, %d in her pack) after %d kills',
          me.level, doses, stock.gold(me), sales, combat.kills))
        return 'decide', 'level 2 and stocked: on to the Cold Plains'
      end
      -- A second learned rank and the level-up refill can carry the walk to
      -- the waypoint. The Den keeps its own player count after the town visit.
      local refill = build.moor_refill or (build.retain_den_entry_players and not build.den_spawn_players)
      if refill and me.level > OPENING.level
        and me.mana >= me.max_mana * EARLY_FORWARD_MANA and me.life >= me.max_life * EARLY_FORWARD_LIFE
        and stock.healing() >= 2 then
        local bolt = combat:known_skills()['Charged Bolt']
        if bolt and (bolt.base_level or 0) >= 2 then
          m.data.moor_cleared = true
          return 'decide', 'level-up refill and Charged Bolt for the Cold Plains waypoint'
        end
      end
      note_packs(me)
      local need_funding = build.opening_funding and doses < OPENING.stock
      if reflexes(me, CLEAR_SIGHT, nil, nil, need_funding and not funding_tried and observe_funding) then
        if funding_landing then funding, funding_landing = nil, nil end
        return
      end
      if need_funding and pursue_funding(me, doses) then return end
      if explorer:tick(me, bot.explore_deadline) == 'done' then
        m.data.moor_cleared = true
        print(string.format('opening: the Blood Moor is cleared (level %d, %d kills, %d gold)', me.level, combat.kills, stock.gold(me)))
        return 'decide', 'Blood Moor cleared'
      end
    end,
}
end
