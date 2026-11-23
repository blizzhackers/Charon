#pragma once

#include "headers/missile_path_kinematics.h"

namespace Game {

inline const char* MissileProjectionStatus(MissilePrefixEnd end) {
    switch (end) {
    case MissilePrefixEnd::Horizon: return "horizon";
    case MissilePrefixEnd::LifetimeEnd: return "lifetime_end";
    case MissilePrefixEnd::PathEnd: return "path_end";
    case MissilePrefixEnd::UnsupportedState: return "unsupported_state";
    case MissilePrefixEnd::ArithmeticLimit: return "arithmetic_limit";
    case MissilePrefixEnd::InvalidInput: return "invalid_input";
    }
    return "invalid_input";
}

inline void PushMissileProjection(lua_State* L, const MissilePrefix& prefix, int frames, int pathIndex) {
    lua_createtable(L, 0, 4);
    Script::SetField(L, "conditional", true);
    Script::SetField(L, "requested_frames", frames);
    Script::SetField(L, "status", MissileProjectionStatus(prefix.end));
    lua_createtable(L, prefix.count, 0);
    for (int i = 0; i < prefix.count; ++i) {
        const auto& step = prefix.steps[i];
        lua_createtable(L, 0, 7);
        Script::SetField(L, "frame_offset", i + 1);
        Script::SetField(L, "x", step.x / 65536.0);
        Script::SetField(L, "y", step.y / 65536.0);
        Script::SetField(L, "consumed", step.consumed);
        Script::SetField(L, "path_index", pathIndex + step.consumed);
        Script::SetField(L, "direction_x4096", step.nextDirectionX);
        Script::SetField(L, "direction_y4096", step.nextDirectionY);
        lua_rawseti(L, -2, i + 1);
    }
    lua_setfield(L, -2, "steps");
}

template<class Capture>
int ReadAndPushMissilePath(lua_State* L, Capture capture) {
    const uint32_t id = ReadMissilePathId(L);
    const bool wantsProjection = !lua_isnoneornil(L, 2);
    const int frames = wantsProjection ? Script::ArgInt(L, 2) : 0;
    if (frames < 0 || frames > MaxMissilePrefixFrames)
        throw Script::Error("missile projection frames must be 0..77");

    MissilePathSnapshot snapshot{};
    const char* reason = capture(id, snapshot);
    if (reason || !wantsProjection) return PushMissilePath(L, snapshot, reason);

    // Both return tables use the same frozen data. Lua allocation starts hereafter.
    const MissilePrefix prefix = ProjectMissilePath(snapshot, frames);
    PushMissilePath(L, snapshot, nullptr);
    PushMissileProjection(L, prefix, frames, snapshot.pathIndex);
    return 2;
}

} // namespace Game
