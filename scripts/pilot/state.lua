-- The pilot's decision state: one table per Lua state (a game, or a reload), made here
-- and handed to every pilot module.
--
--   local P = require('pilot.state').new()
--   require('pilot.rules')(P) -- each module installs its names into P
--
-- game/act1.lua kept its state in two hundred chunk-level locals and in its machine's
-- `data`. The pilot keeps the same names, with the same lifetimes, as fields of P: each
-- pilot module runs with P as its environment, so the code ported from act1 reads and
-- writes them as it did. Nothing of the pilot's decisions lives anywhere else: what is
-- not in P is in the machine's `data` (P.bot.data, `m.data` in a state) or in the
-- process-wide store. A name P does not hold is looked up in the globals (the bindings
-- and the standard library).
--
-- Lifetimes (scripts/pilot/ADAPTER.md section 4):
--   P and the machine's data   one Lua state: a new game or a reload starts them afresh
--   the store                  the process: flags under `act1.<character>.` (below), so
--                              that a pilot run and an incumbent run read each other's records
--
-- The chunk-level tables made here, each with the line of game/act1.lua it stood on.
-- Others live where the code that fills them is (hooks.lua `cash`, rules.lua's tables
-- that carry a little state of their own: AVOID.held, GEAR.swapped, RAVEN.said,
-- RAVEN.staff_known, OPENING.judged), and die with P all the same.
local state = {}

-- What the machine's `data` holds in the slice's states (ADAPTER.md section 3), for
-- whoever reads a log or a test: every key is set and read by the ported states.
state.DATA_KEYS = {
  'warm_queue', 'warm_seen', 'spawn', -- warm
  'quests_synced', 'quest_sync', 'waypoints_synced', 'build_checked', 'town_done', 'cursor_wait', -- decide, sync
  'objective', 'poor', 'cash_left', 'spent', 'farm_area', 'farm_via', 'farm_commit', 'farm_wp_walk', -- decide, farm
  'farm_portal_tried', 'farm_supply', 'farm_gain_at', 'portal_town_only', 'portal_passage', 'portal_sell',
  'waypoint_to', 'wp_click', 'wp_ride', 'wp_spot', 'wp_spawn', 'wp_resume', 'wp_budget', 'wp_timeout', -- waypoints
  'wp_since', 'wp_mover', 'wp_try', 'wp_fill', 'wp_filled', 'wp_absent_since', 'wp_refused', 'no_wp', 'panel_close',
  'from_area', 'visit_done', 'portal_read', 'portal_out', 'portal_back', 'portal_urgent_at', -- portal_heal
  'portal_return_unsafe', 'town_portal', 'portal_mover',
  'retreat_started', 'retreat_den', 'retreat_replanned', 'after', 'after_why', -- retreat, collect
  'exit_close', 'exit_request', 'corpse_request', 'corpse_looked', 'corpse_mover', -- save_exit, corpse
  'failures', 'emergency', 'recovery_encounter', 'px_from', 'px_to', -- travel, recovery, players
  -- (The states ported in the third slice keep theirs under their own names: the opening's
  -- den_marker, marker_*, opening_off, moor_*, return_spot; the Den's den_pack, pack_mover,
  -- den_rest_done, reward, den_reward_tried; gear_*, stow_failed; hire_*, revive_*, rogue_*, talker.)
}

function state.new()
  local P = setmetatable({}, { __index = _G })
  P.me0 = game.me() -- act1 283
  -- act1 332: packs kept off, and when the monsters in sight were last judged
  P.avoided, P.avoid_checked = {}, 0
  -- act1 359-361
  P.tower_px_exposure = 1 -- highest acknowledged Tower XP count this game; lowering does not unscale monsters
  P.started = charon.now()
  P.stall = { mark = nil, since = charon.now(), count = 0 }
  P.level_pay = {} -- act1 411: what a kill pays at each character level
  P.leaving_solid, P.leaving_pass = {}, {} -- act1 536: walks out of ground kept off
  P.crossing = {} -- act1 569: a crossing of a shooter's ground
  P.replanned = { at = 0 } -- act1 641: the last replanning of a route for what packs did
  P.wp_refused = {} -- act1 885: waypoints that would not take her this game
  P.outfit_seen = {} -- act1 1656: the last gear plan and what it was asked for
  P.candidates = {} -- act1 1758: items weighed as candidates, a few seconds each
  P.surplus_seen = {} -- act1 1800: items weighed as surplus
  -- act1 363-372: the store's per-character flags, under the incumbent's keys.
  function P.key(name) return 'act1.' .. P.me0.name .. '.' .. name end
  function P.flag(name) return store.get(P.key(name)) end
  function P.set_flag(name, value) store.set(P.key(name), value) end
  function P.now() return charon.now() end
  function P.quest_done(id)
    local q = game.quest(id)
    return q and (q.completed or q.reward_pending) or false
  end
  return P
end

return state
