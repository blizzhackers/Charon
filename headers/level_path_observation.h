// Historical diagnostics for an open point or level route. No live game reads.
#pragma once
#include "level_path.h"

namespace ScriptMap {

constexpr size_t LevelPathCollisionLimit = 4 * 1024 * 1024;

struct LevelPathObservationView {
    const LevelPathAnchor& anchor;
    const RouteGoal& target;
    uint32_t frame;
    int avoidCount;
    const std::vector<int>& levels;
    const Pathing::Grid* padded;
    bool reverseSelected = false, goalReused = false;
};

inline int PushClosedLevelPathObservation(lua_State* L) {
    lua_pushnil(L);
    lua_pushliteral(L,"closed");
    return 2;
}

template<class Lookup>
int ObserveLevelPath(lua_State* L, Lookup lookup) {
    const bool includeCollision = Script::OptBool(L,2,false);
    if (!lua_checkstack(L,8)) throw Script::Error("level path observation: insufficient Lua stack");
    LevelPathAnchor anchor{};
    RouteGoal target{};
    uint32_t frame;
    int avoidCount, originX = 0, originY = 0, width = 0, height = 0;
    size_t levelCount, bytes = 0;
    bool paddedReady, reverseSelected, goalReused;
    const char* unavailable = "padded_unavailable";
    {
        const auto view = lookup(L);
        if (!view) return PushClosedLevelPathObservation(L);
        anchor = view->anchor;
        target = view->target;
        frame = view->frame;
        avoidCount = view->avoidCount;
        levelCount = view->levels.size();
        reverseSelected = view->reverseSelected;
        goalReused = view->goalReused;
        paddedReady = view->padded != nullptr;
        if (paddedReady) {
            const auto& grid = *view->padded;
            originX = grid.originX;
            originY = grid.originY;
            width = grid.width;
            height = grid.height;
            if (includeCollision) {
                if (grid.blocked.size() <= LevelPathCollisionLimit) {
                    bytes = grid.blocked.size();
                    unavailable = nullptr;
                } else unavailable = "collision_too_large";
            }
        }
    }
    constexpr uint64_t maxExactNumber = uint64_t{1} << 53;
    if (anchor.gameId > maxExactNumber || anchor.revision > maxExactNumber)
        throw Script::Error("level path observation identity exceeds Lua number precision");
    if (levelCount > INT32_MAX || levelCount > (SIZE_MAX - bytes) / sizeof(int))
        throw Script::Error("level path observation level key is too large");

    const size_t keyBytes = levelCount * sizeof(int);
    // Allocation can finalize an object that closes this job. Borrow the
    // vectors again only after obtaining Lua-rooted storage for their bytes.
    auto* scratch = static_cast<char*>(lua_newuserdata(L,keyBytes+bytes));
    {
        const auto view = lookup(L);
        if (!view) return PushClosedLevelPathObservation(L);
        if (view->levels.size() != levelCount ||
            (bytes && (!view->padded || view->padded->blocked.size() != bytes)))
            throw Script::Error("level path observation snapshot changed");
        if (keyBytes) std::memcpy(scratch,view->levels.data(),keyBytes);
        if (bytes) std::memcpy(scratch+keyBytes,view->padded->blocked.data(),bytes);
    }

    lua_createtable(L,0,18);
    Script::SetField(L,"game_id",double(anchor.gameId));
    Script::SetField(L,"player_id",anchor.playerId);
    Script::SetField(L,"area",anchor.area);
    Script::SetField(L,"start_x",anchor.start.x);
    Script::SetField(L,"start_y",anchor.start.y);
    Script::SetField(L,"map_revision",double(anchor.revision));
    Script::SetField(L,"capture_frame",frame);
    Script::SetField(L,"kind",target.level ? "level" : "point");
    if (target.level) Script::SetField(L,"goal_level",*target.level);
    else {
        Script::SetField(L,"goal_x",target.hint.x);
        Script::SetField(L,"goal_y",target.hint.y);
    }
    Script::SetField(L,"avoid_count",avoidCount);
    Script::SetField(L,"reverse_selected",reverseSelected);
    Script::SetField(L,"goal_reused",goalReused);
    Script::SetField(L,"padded_ready",paddedReady);
    if (paddedReady) {
        Script::SetField(L,"origin_x",originX);
        Script::SetField(L,"origin_y",originY);
        Script::SetField(L,"width",width);
        Script::SetField(L,"height",height);
    }
    lua_createtable(L,int(levelCount),0);
    for (size_t i = 0; i < levelCount; ++i) {
        int level;
        std::memcpy(&level,scratch+i*sizeof(int),sizeof(level));
        lua_pushinteger(L,level);
        lua_rawseti(L,-2,int(i+1));
    }
    lua_setfield(L,-2,"levels");
    if (includeCollision) {
        if (unavailable) {
            lua_pushnil(L);
            lua_pushstring(L,unavailable);
        } else lua_pushlstring(L,scratch+keyBytes,bytes);
    }
    // A finalizer during serialization can also close the receiver.
    if (!lookup(L)) return PushClosedLevelPathObservation(L);
    return includeCollision ? (unavailable ? 3 : 2) : 1;
}

}
