-- Evidence for a single straight coordinate leg, shared by pilot movement.
--   local straight = require 'pilot.straight'
--   if straight.exact(game.motion(), leg, me, charon.client_frame()) then ... end
-- This only identifies the active path. Progress and risk need fresh checks.
local straight = {}

function straight.free(m, player, frame)
  return m and m.player_id == player and m.frame == frame and m.queued_action == 0
    and m.pending_action == 0 and m.target_token_present == false and not m.path_target
end

-- A saved goal alone can also describe a path that turns behind an obstacle.
function straight.segment(m, point, player, frame, walk)
  return straight.free(m, player, frame) and m.active and m.mode == (walk and 2 or 3)
    and m.path_index and m.path_index + 1 == m.path_count
    and m.waypoint_x == point.x and m.waypoint_y == point.y and m.end_x == point.x and m.end_y == point.y
    and m.goal_x == point.x and m.goal_y == point.y and m.target_x == point.x and m.target_y == point.y
end

-- Motion snapshots carry the context themselves. A dispatch receipt carries
-- the context beside its motion snapshot.
function straight.exact(m, leg, me, frame, context, walk)
  context = context or m
  return straight.segment(m, leg, me.id, frame, walk) and context.area == me.area
    and context.game_id == leg.game_id and context.map_revision == leg.map_revision
end

function straight.accepted(r, leg, me, frame, walk)
  return r and r.status == 'active_exact' and r.same_context == true and r.matched_before == false
    and r.x == leg.x and r.y == leg.y and r.frame == frame and r.player_id == me.id and r.walk == walk
    and straight.exact(r.motion, leg, me, frame, r, walk)
end

return straight
