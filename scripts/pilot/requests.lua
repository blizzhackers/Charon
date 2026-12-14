-- The client requests the slice's states own, each proved from the client (lib/action):
-- the waypoint click and ride, the portal read and crossings, panel closing and the quest
-- refresh; and who owns movement while one is pending (MOVEMENT).
--
-- Ported from game/act1.lua (lines 131-173, 869-1063, 2854-3057) as it stood on 2026-11-23, without change of
-- behaviour (scripts/pilot/ADAPTER.md). The code runs with the pilot's state
-- table as its environment (pilot/state.lua): a name that was a chunk-level local
-- of act1 is a field of that table, shared by every pilot module.
return function(P)
setfenv(1, P)
function WAYPOINT.click(wp)
  local away = world.distance(game.me(), wp)
  return action.new {
    name = 'open a waypoint',
    ready = function()
      if not game.unit('object', wp.id) then return false, 'the client no longer holds the waypoint' end
      return true
    end,
    send = function()
      local intent = require('lib.intent') -- the record's label only
      intent.purpose, intent.step = 'waypoint:click', nil
      act.interact(wp)
    end,
    done = function() return game.ui('waypoint') end,
    busy = function() return action.interacting(2, wp.id) end,
    limit = math.ceil(away / WAYPOINT.walk * 25) + 10,
    tries = WAYPOINT.clicks,
    seen = function()
      local me, unit = game.me(), game.unit('object', wp.id)
      return string.format('waypoint %s at (%d,%d) mode %s, she at (%.1f,%.1f) mode %s, %.1f away', tostring(wp.id), wp.x, wp.y,
        tostring(unit and unit.mode), me.x, me.y, tostring(me.mode), world.distance(me, wp))
    end,
  }
end
-- The ride: asked of the open panel, whose own list says whether the
-- waypoint is hers. Proof: she is in the other level.
function WAYPOINT.ride(to)
  return action.new {
    name = 'ride by waypoint',
    ready = function()
      if not game.ui('waypoint') then return false, 'no waypoint panel is open' end
      local history = game.waypoints()
      if history and not history[to] then return false, game.level_name(to) .. ' waypoint is not activated' end
      return true
    end,
    send = function() act.waypoint(to) end,
    done = function() return game.me().area == to end,
    seen = function()
      return string.format('asked for %s, she is in %s, the panel is %s', game.level_name(to), game.level_name(game.me().area),
        game.ui('waypoint') and 'open' or 'closed')
    end,
  }
end

-- Waypoint object spawn in a level, from presets and Objects.txt.
function waypoint_spawn(level)
  for _, preset in ipairs(map.presets(level)) do
    if preset.type == 'object' then
      local info = game.object_info(preset.class_id)
      if info and info.waypoint then return preset end
    end
  end
end

-- (Not one that would not take her this game, `wp_refused`: the panel said
-- it was not hers, or the ride did not happen in time. The maintainer,
-- 2026-11-15, after she opened the waypoint panel five times a second for
-- one it kept refusing: "if taking a waypoint fails, we shouldn't keep
-- trying it, none of our actions should ever just 'assume it worked'".)
function known_waypoints()
  local history = game.waypoints()
  local known = {}
  for level = 1, 40 do
    if ((history and history[level]) or flag('wp.' .. level)) and not wp_refused[level] then known[level] = true end
  end
  return known
end

function portal_scroll()
  for _, item in ipairs((game.inventory_slots or game.items)()) do
    if item.location == 'container' and item.page == 0 and item.code == 'tsc' then return item end
  end
end

-- Her town portal, and what she asks of one. (One table: this file's main
-- chunk is at Lua's limit of two hundred local names.)
PORTAL = {}
-- The nearest portal that is hers.
function PORTAL.own(me)
  return world.nearest(game.units('object'), me, function(o)
    return o.portal and (o.owner_name == me.name or (o.class_id == 59 and o.owner_name == ''))
  end)
end
-- Reading a scroll of town portal, as a request proved from the client
-- (lib/action). Proof: a portal of hers stands. Measured in the game
-- (2026-11-15): it stands the frame after the scroll is used; there is no
-- animation to wait out. So it is there within the frames any request is
-- given, or the reading failed. (Until then a reading was given four
-- seconds and made three times.)
function PORTAL.read()
  -- (A character has one portal: a new one takes the place of the old. The
  -- proof is one of hers that was not there when the scroll was read.)
  local old = PORTAL.own(game.me())
  local before = old and old.id or nil
  return action.new {
    name = 'open a town portal',
    ready = function()
      if game.me().in_town then return false, 'she is in town' end
      if not portal_scroll() then return false, 'she has no scroll of town portal' end
      return true
    end,
    send = function() return act.use_item(portal_scroll()) end,
    done = function()
      local portal = PORTAL.own(game.me())
      return portal ~= nil and portal.id ~= before
    end,
    seen = function()
      local me = game.me()
      return string.format('she at (%.1f,%.1f) in %s, mode %s, %d scrolls', me.x, me.y, game.level_name(me.area), tostring(me.mode),
        services.portal_scrolls())
    end,
  }
end

-- Whether the client will not use this portal now, and why (nil when it will). Stepping
-- through a town portal (Objects_OperateFn15_Portal, 0x584870) gives the player the state
-- just_portaled (102) on a stat list that ends 0x4B = 75 frames later (0x584C8A-0x584CD7), and
-- the client's own click on a unit (PLAYER_InteractWithUnitByType, 0x461DC0) refuses an object
-- of class 0x3B, a town portal, while she has it (0x461E19-0x461E2E): in range it does nothing,
-- out of range it walks her toward the portal and never asks the server. Nothing is sent, so
-- nothing is answered. Seen 2026-11-24 in batch scr2 on four seeds: she came out of a portal,
-- read a scroll 4 to 56 frames later, asked twice to cross within the 75 frames, and the policy
-- ended the game ("her town portal would not take her"). The state is the client's
-- (game.state); the request waits until it ends.
function PORTAL.just_crossed(me)
  return game.state('player', me.id, 102)
end

function PORTAL.held(me, portal)
  if portal and portal.class_id == 59 and PORTAL.just_crossed(me) then
    return 'she has just come through a portal (state 102): the client will not use a town portal until it ends'
  end
end

-- A crossing waits while PORTAL.held: true while it holds, the wait logged once a portal.
function PORTAL.wait(m, me, portal)
  local held = PORTAL.held(me, portal)
  if not held then return false end
  if m.data.portal_held ~= portal.id then
    m.data.portal_held = portal.id
    print(string.format('portal: waiting to step through portal %s at (%d,%d), %.1f away: %s', tostring(portal.id),
      portal.x, portal.y, world.distance(me, portal), held))
  end
  return true
end

-- Stepping through a portal, as a request proved from the client: the
-- game's own click, which walks her up to it as a player's does. Proof: she
-- is in another level. A matching deferred interaction retains the request,
-- bounded by the expected approach duration.
function PORTAL.through(portal, destination)
  local from, away = game.me().area, world.distance(game.me(), portal)
  return action.new {
    name = 'step through a portal',
    ready = function()
      if not game.unit('object', portal.id) then return false, 'the client no longer holds the portal' end
      local held = PORTAL.held(game.me(), portal)
      if held then return false, held end -- (callers wait for it to end first: PORTAL.held)
      return true
    end,
    send = function()
      local intent = require('lib.intent') -- the record's label only
      intent.purpose, intent.step = 'waypoint:portal', nil
      act.interact(portal)
    end,
    done = function() return game.me().area == destination end,
    broken = function()
      local area = game.me().area
      if area ~= from and area ~= destination then return 'arrived in unexpected area ' .. tostring(area) end
    end,
    busy = function() return action.interacting(2, portal.id) end,
    limit = math.ceil(away / WAYPOINT.walk * 25) + 10,
    tries = WAYPOINT.clicks,
    seen = function()
      local me, unit = game.me(), game.unit('object', portal.id)
      -- (And where the client's walk to it stands: a body in the only way there cut one short at
      -- 4.5 subtiles on seed 837009, and the client drops a second click on the same portal.)
      local motion = game.motion and game.motion() or nil
      return string.format('portal %s at (%d,%d) mode %s, she at (%.1f,%.1f) in %s, mode %s, %.1f away, just portaled %s, walk %s',
        tostring(portal.id), portal.x, portal.y, tostring(unit and unit.mode), me.x, me.y, game.level_name(me.area),
        tostring(me.mode), world.distance(me, portal), tostring(PORTAL.just_crossed(me)),
        motion and string.format('active=%s goal=%s,%s end=%s,%s', tostring(motion.active), tostring(motion.goal_x),
          tostring(motion.goal_y), tostring(motion.end_x), tostring(motion.end_y)) or 'none')
    end,
  }
end

MOVEMENT = {
  portal_heal = {'portal_back', 'portal_read', 'portal_out'},
  sync_waypoints = {'wp_click'},
  activate_waypoint = {'wp_click'},
  take_waypoint = {'wp_ride', 'wp_click'},
  den_marker = {'marker_read'},
  den_return = {'return_step'},
  corpse = {'corpse_request'},
  route_keys = {activate_waypoint = 'wp_mover', den_marker = 'marker_mover'},
  interruptions = {
    portal_back = 'interrupted: return portal preempted by ',
    portal_read = 'interrupted: outbound portal preempted by ',
    portal_out = 'interrupted: outbound portal preempted by ',
    marker_read = 'interrupted: opening scroll preempted by ',
    return_step = 'interrupted: Den return portal preempted by ',
    corpse_request = 'broken: interrupted by ',
  },
}

function MOVEMENT.pending(m)
  local keys = MOVEMENT[m.state]
  if not keys then return end
  for _, key in ipairs(keys) do
    local receipt = m.data[key]
    if receipt and receipt.state == 'pending'
      and (m.state ~= 'portal_heal' or key == 'portal_back' or not m.data.visit_done) then return key end
  end
end

function MOVEMENT.route(m, state)
  local mover = m.data[MOVEMENT.route_keys[state]]
  if mover and mover.async_routes then return mover end
end

function MOVEMENT.retire(m, from, to)
  local route = MOVEMENT.route(m, from)
  if route then route:stop() end
  for _, key in ipairs(MOVEMENT[from]) do
    local receipt = m.data[key]
    if receipt and receipt.state == 'pending' then
      local prefix = MOVEMENT.interruptions[key] or 'interrupted: waypoint preempted by '
      receipt:finish('failed', prefix .. to)
    end
    m.data[key] = nil -- local retirement only; no native cancellation
  end
end

function PORTAL.reconcile_back(m, me)
  local back = m.data.portal_back
  local status, why = back:tick()
  if status == 'done' then -- PORTAL.through proved the destination
    if build.prefer_boss_contact_reentry and back.sends > 0 and m.data.portal_boss
      and m.data.from_area == CATACOMBS_4 and me.area == CATACOMBS_4 and m.data.boss_id then
      m.data.boss_return_landing = {boss = m.data.boss_id, player = me.id,
        game = charon.game_id(), frame = charon.frame()}
    end
    if back.landing and back.sends > 0 and me.area == CATACOMBS_4 and back.landing.player == me.id
      and back.landing.game == charon.game_id() and back.landing.boss == m.data.boss_id then
      m.data.last_boss_landing = back.landing
      m.data.short_boss_return_used = true
    end
    local boss_return = back.boss_return
    if boss_return and back.sends > 0 then
      m.data.short_boss_return_used = true
      m.data.short_boss_return_damage = boss_return.damage
      print(boss_return.progressed and 'portal_heal: clear landing and boss lost life, repeated the direct boss return'
        or 'portal_heal: clear landing on departure, completed the direct boss return')
    end
    return 'decide', 'back from town'
  end
  if status ~= 'failed' then return end
  m.data.portal_back = nil
  if not me.in_town then return 'decide', 'return portal failed in the field (' .. tostring(why) .. ')' end
  -- Step off so the failed town click leaves no pending interaction behind.
  local intent = require('lib.intent') -- the record's label only
  intent.purpose, intent.step = 'waypoint:step off', nil
  act.move(math.floor(me.x) + 4, math.floor(me.y) + 4, stamina.walk(me))
  return 'decide', 'her portal will not take her back (' .. tostring(why) .. '); using a waypoint'
end

-- The portal by the Den is the way back to it, and a character has one
-- portal: a second scroll read on the way to the waypoint closes it (she
-- restocked through one from the Cold Plains, and walked to the Den from
-- town after all). While it stands, scrolls are not for restocking; only
-- the emergency portal, which comes before leaving the game, still is.
-- (bot: declared ahead in act1)
function marker_stands()
  return bot ~= nil and bot.data.den_marker ~= nil and not bot.data.opening_off and not quest_done(QUEST_DEN)
end
-- And before it stands, the scroll it takes is spoken for: a restock from
-- the Blood Moor is a walk of one level, and even the emergency portal
-- gives way to leaving the game, which there costs ten seconds and keeps
-- the scroll. (Dry at eight players on her way to the entrance, she read it
-- to restock, and the opening was over before the portal was placed.)
function marker_pending()
  if bot == nil or build.den_marker ~= true or quest_done(QUEST_DEN) or bot.data.den_marker ~= nil
    or bot.data.opening_off or known_waypoints()[COLD_PLAINS] then return false end
  -- Only where the portal is still to be placed: in town and in the Moor.
  local me = game.me()
  return me.in_town or me.area == 2
end
-- Scrolls she may read to restock, and to get out of trouble.
function spare_scrolls(carried)
  if marker_stands() then return 0 end
  return math.max(0, (carried or services.portal_scrolls()) - (marker_pending() and 1 or 0))
end
function emergency_scrolls()
  return math.max(0, services.portal_scrolls() - (marker_pending() and 1 or 0))
end
-- Close the UI request before handing its continuation to another controller.
function RAVEN.close(m, to, why, kind, npc)
  local closing = m.data.panel_close
  if not closing then
    closing = { to = to, why = why, kind = kind or 'npc', npc = npc }
    m.data.panel_close = closing
  elseif to then
    closing.to, closing.why = to, why
  end
  local function speech()
    return closing.npc and closing.npc.id and town.dialog(closing.npc) == 'speech'
  end
  local function closed()
    if closing.kind == 'waypoint' then return not game.ui('waypoint') end
    if closing.kind == 'quests' then return not game.ui('quests') end
    return not speech() and not game.ui('npc_menu') and not game.ui('npc_shop')
  end
  -- Dismissal is native readiness, not a one-shot server request: false is its
  -- debounce and true can advance to another line from the same speaker.
  if speech() then
    if closing.action then
      if closing.action.spec.done() then closing.action:tick()
      elseif closing.action.state ~= 'failed' and closing.action.state ~= 'done' then
        closing.action:finish('failed', 'interrupted by intended NPC speech')
      end
      closing.action = nil -- the next menu is a new local UI phase, not a retry of this one
    end
    town.dismiss(closing.npc)
    return nil, nil, false
  end
  if not closing.action then
    closing.action = action.new {
      name = 'close campaign ' .. closing.kind,
      send = function()
        if closing.kind == 'waypoint' then act.key(27)
        elseif closing.kind == 'quests' then act.quest_log(false)
        else town.close() end
      end,
      done = function()
        if closing.kind == 'npc' then return not game.ui('npc_menu') and not game.ui('npc_shop') end
        return closed()
      end,
    }
  end
  local status, cause = closing.action:tick()
  if status == 'pending' and closed() then status, cause = closing.action:tick() end
  if status == 'pending' then return nil, nil, false end
  if status == 'failed' then return 'failed', 'campaign panel closure failed (' .. tostring(cause) .. ')', false end
  if not closed() then closing.action = nil; return nil, nil, false end
  m.data.panel_close = nil
  return closing.to, closing.why, true
end

function RAVEN.start_sync(m)
  m.data.quests_synced = nil
  m.data.quest_sync = { phase = 'prepare', attempts = 0, started = now(), request = act.request_quest_refresh }
end
function RAVEN.sync(m)
  local sync, t = m.data.quest_sync, now()
  if t - sync.started > QUEST_SYNC_MS then sync.phase = 'failed' end
  if sync.phase == 'failed' then
    if sync.request then return 'save_exit', 'quest refresh timed out' end
    return RAVEN.close(m, 'save_exit', 'quest refresh timed out', 'quests')
  end
  local waiting = sync.phase == 'waiting'
  -- A full record may arrive between scheduling and sending a retry.
  if waiting or (sync.request and sync.attempts > 0 and sync.phase == 'prepare') then
    if game.quest_revision() ~= sync.revision then
      sync.phase = 'finish'
    elseif waiting then
      if t - sync.action_at >= QUEST_RETRY_MS and sync.attempts < 3 then sync.phase = 'prepare' end
      return
    end
  end
  if sync.phase == 'prepare' then
    if sync.request then
      if sync.attempts == 0 then sync.revision = game.quest_revision() end
      sync.request()
    else
      if game.ui('quests') or sync.closing then
        sync.closing = true
        local state, why, closed = RAVEN.close(m, nil, nil, 'quests')
        if state then return state, why end
        if not closed then return end
        sync.closed_at, sync.closing = t, nil
        return
      end
      if sync.closed_at and t - sync.closed_at < QUEST_REOPEN_MS then return end
      sync.revision = game.quest_revision()
      if act.quest_log(true) == false then return end -- native reopen debounce: no request issued
    end
    sync.phase, sync.action_at, sync.attempts = 'waiting', t, sync.attempts + 1
    return
  end
  if sync.phase == 'finish' then
    if not sync.request then
      local state, why, closed = RAVEN.close(m, nil, nil, 'quests')
      if state then return state, why end
      if not closed then return end
    end
    m.data.quest_sync = nil
    m.data.quests_synced = true
    return 'done', 'quest record refreshed'
  end
end

-- Exact reset receipt: base attributes reach loaded class defaults and every allocated point returns.
function RAVEN.reset(akara)
  local me = game.me()
  local class = CLASS_ID[me.class]
  local defaults = game.class_stats and game.class_stats(class)
  if not defaults then return nil, 'initial class attributes unavailable' end
  local attributes = { 'strength', 'energy', 'dexterity', 'vitality' }
  local stats, allocated = me.stat_points, false
  for index, name in ipairs(attributes) do
    local before = game.base_stat('player', me.id, index - 1)
    if before == nil or defaults[name] == nil then return nil, 'base attributes unavailable' end
    stats = stats + before - defaults[name]
    allocated = allocated or before ~= defaults[name]
  end
  local classes = game.class_skills(class)
  if #classes == 0 then return nil, 'class skill metadata unavailable' end
  local ids, ranks, points = {}, {}, me.skill_points
  for _, info in ipairs(classes) do ids[info.id] = true end
  local function innate(skill) return skill.owner == -1 or skill.owner == 4294967295 end
  for _, skill in ipairs(game.skills()) do
    if ids[skill.id] and innate(skill) then
      if ranks[skill.id] or skill.base_level == nil then return nil, 'ambiguous allocated skill ranks' end
      ranks[skill.id] = skill.base_level
      points = points + skill.base_level
      allocated = allocated or skill.base_level ~= 0
    end
  end
  if not allocated then return nil, 'no allocated points to reset' end
  local request
  request = action.new {
    name = 'explicit skill and stat reset',
    ready = function() return town.dialog(akara) == 'menu', 'Akara menu is not open' end,
    send = function() return town.respec(akara) end,
    done = function()
      if request.sends == 0 then return false end
      local current = game.me()
      if current.skill_points ~= points or current.stat_points ~= stats then return false end
      for index, name in ipairs(attributes) do
        if game.base_stat('player', current.id, index - 1) ~= defaults[name] then return false end
      end
      for _, skill in ipairs(game.skills()) do
        if ids[skill.id] and innate(skill) and skill.base_level ~= 0 then return false end
      end
      return true
    end,
    seen = function()
      local current = game.me()
      return string.format('skill points=%s/%s stat points=%s/%s', tostring(current.skill_points),
        tostring(points), tostring(current.stat_points), tostring(stats))
    end,
  }
  return request
end

-- Menu ownership is conversation proof; only the quest record proves its reward.
function RAVEN.reward(m, quest, name)
  local reward = m.data.reward
  if not reward then
    reward = { quest = quest, started = now() }
    m.data.reward = reward
  end
  if not reward.npc then
    if not game.me().in_town or now() - reward.started > 30000 then
      return 'failed', name .. ' not reached for the quest reward'
    end
    reward.npc = visit:talk(game.me(), name)
    if not reward.npc then return end
  end
  if reward.closed and ((reward.npc.id and town.dialog(reward.npc) ~= nil)
    or game.ui('npc_menu') or game.ui('npc_shop')) then
    -- A later dialog is a new UI generation. Preserve any already-issued quest close first.
    if m.data.panel_close and m.data.panel_close.kind ~= 'npc' then
      local state, why = RAVEN.close(m)
      if state then return 'failed', why end
      return
    end
    reward.closed = nil
  end
  if not reward.closed then
    local state, why, closed = RAVEN.close(m, nil, nil, 'npc', reward.npc)
    if state then return state, why end
    if not closed then return end
    reward.closed = true
    return -- read the screen on another tick before opening a different menu
  end
  local record = game.quest(quest)
  if not reward.refresh and record and record.completed then m.data.reward = nil; return 'done' end
  if not reward.refresh then RAVEN.start_sync(m); reward.refresh = true end
  local state, why = RAVEN.sync(m)
  if state == 'save_exit' or state == 'failed' then return 'failed', why end
  if state ~= 'done' then return end
  record = game.quest(quest)
  if not record or not record.completed then
    return 'failed', name .. ' reward unconfirmed in the fresh quest record'
  end
  m.data.reward = nil
  return 'done'
end
end
