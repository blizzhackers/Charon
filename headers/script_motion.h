#pragma once

#include "headers/script_game.h"
#include "headers/script_host.h"

namespace Game {

struct MotionProvenance {
    uint64_t gameId, mapRevision;
    int area;
};

inline void PushMotionSnapshot(lua_State* L, const MotionSnapshot& snapshot,
    const MotionProvenance* provenance = nullptr) {
    lua_newtable(L);
    Script::SetField(L, "frame", double(snapshot.frame));
    Script::SetField(L, "player_id", double(snapshot.playerId));
    Script::SetField(L, "mode", double(snapshot.mode));
    Script::SetField(L, "active", snapshot.active);
    Script::SetField(L, "path_flags", double(snapshot.pathFlags));
    Script::SetField(L, "path_index", snapshot.pathIndex);
    Script::SetField(L, "path_count", snapshot.pathCount);
    Script::SetField(L, "velocity", snapshot.velocity);
    Script::SetField(L, "target_x", int(snapshot.targetX));
    Script::SetField(L, "target_y", int(snapshot.targetY));
    Script::SetField(L, "goal_x", int(snapshot.goalX));
    Script::SetField(L, "goal_y", int(snapshot.goalY));
    Script::SetField(L, "target_token_present", snapshot.hasTargetToken);
    if (provenance) {
        Script::SetField(L, "game_id", double(provenance->gameId));
        Script::SetField(L, "area", provenance->area);
        Script::SetField(L, "map_revision", double(provenance->mapRevision));
    }
    if (snapshot.hasWaypoint) {
        Script::SetField(L, "waypoint_x", int(snapshot.waypoint.x));
        Script::SetField(L, "waypoint_y", int(snapshot.waypoint.y));
    }
    if (snapshot.hasEnd) {
        Script::SetField(L, "end_x", int(snapshot.end.x));
        Script::SetField(L, "end_y", int(snapshot.end.y));
    }
    if (snapshot.hasTarget) {
        lua_newtable(L);
        Script::SetField(L, "type_id", int(snapshot.targetType));
        Script::SetField(L, "id", double(snapshot.targetId));
        lua_setfield(L, -2, "path_target");
    }
    if (snapshot.hasPendingData) {
        Script::SetField(L, "pending_action", double(snapshot.pendingAction));
        Script::SetField(L, "queued_action", double(snapshot.queuedAction));
        Script::SetField(L, "pending_type", double(snapshot.pendingType));
        Script::SetField(L, "pending_id", double(snapshot.pendingId));
    }
}

} // namespace Game

namespace ScriptActions {

inline int Coord(lua_State* L, int index) {
    const double value = Script::ArgNumber(L, index);
    if (value < 0 || value > 0xFFFF) throw Script::Error("coordinate out of range");
    return (int)value;
}

struct MoveState {
    uint64_t gameId, mapRevision;
    uintptr_t actor;
    uint32_t frame, playerId;
    int area;
    Game::MotionSnapshot motion;
    const char* reason;
};

inline bool KnownMoveContext(const MoveState& state) {
    return state.gameId && state.actor && state.area > 0;
}

inline bool Locomoting(const Game::MotionSnapshot& motion) {
    return motion.active && (motion.mode == 2 || motion.mode == 3 || motion.mode == 6);
}

inline bool RetainedMoveTarget(const Game::MotionSnapshot& motion) {
    // The existing ground-click cancellation checks 0x13 even with a clear pending flag.
    return motion.hasTarget || motion.pendingAction != 0 || motion.queuedAction == 0x13;
}

inline void PushMoveObservation(lua_State* L, int x, int y, bool walk, bool accepted,
    const MoveState& before, const MoveState& after) {
    const auto& old = before.motion;
    const auto& now = after.motion;
    const bool valid = KnownMoveContext(before) && KnownMoveContext(after);
    const bool same = valid && before.gameId == after.gameId && before.actor == after.actor &&
        before.playerId == after.playerId && before.area == after.area && before.frame == after.frame &&
        before.mapRevision == after.mapRevision;
    // Clearing a unit target can leave the same active route behind.
    const bool knowsOld = !before.reason;
    const bool matched = old.active && old.goalX == x && old.goalY == y;
    const char* status;
    if (!accepted) status = "refused";
    else if (!valid) status = "state_missing";
    else if (!same) status = "state_changed";
    else if (after.reason) status = "state_missing";
    else if (RetainedMoveTarget(now)) status = "retained_target";
    else if (now.hasTargetToken || !now.hasPendingData) status = "ambiguous";
    else if (!Locomoting(now)) status = "inactive";
    else if (now.goalX != x || now.goalY != y) status = "other_goal";
    else if (now.targetX != x || now.targetY != y || now.end.x != x || now.end.y != y) status = "adjusted_path";
    else if (!knowsOld || matched) status = "ambiguous";
    else status = "active_exact";

    lua_newtable(L);
    Script::SetField(L, "status", status);
    Script::SetField(L, "game_id", double(before.gameId));
    Script::SetField(L, "frame", double(before.frame));
    Script::SetField(L, "player_id", double(before.playerId));
    Script::SetField(L, "area", before.area);
    Script::SetField(L, "map_revision", double(before.mapRevision));
    Script::SetField(L, "x", x);
    Script::SetField(L, "y", y);
    Script::SetField(L, "walk", walk);
    Script::SetField(L, "same_context", same);
    if (knowsOld) Script::SetField(L, "matched_before", matched);
    if (before.reason) Script::SetField(L, "before_reason", before.reason);
    if (after.reason) Script::SetField(L, "motion_reason", after.reason);
    if (same && !after.reason) {
        Game::PushMotionSnapshot(L, now);
        lua_setfield(L, -2, "motion");
    }
}

template<class Source, bool Observed>
int CoordinateMove(lua_State* L) {
    auto* player = Source::Actor();
    const int x = Coord(L, 1), y = Coord(L, 2);
    const bool walk = Script::OptBool(L, 3, false);
    if constexpr (Observed) {
        const auto before = Source::Capture(player);
        const bool accepted = Source::Dispatch(player, x, y, walk);
        // Read the actor again after dispatch. Only copied scalars reach Lua.
        const auto after = Source::Capture(Source::CurrentActor());
        lua_pushboolean(L, accepted);
        PushMoveObservation(L, x, y, walk, accepted, before, after);
        return 2;
    } else {
        lua_pushboolean(L, Source::Dispatch(player, x, y, walk));
        return 1;
    }
}

} // namespace ScriptActions
