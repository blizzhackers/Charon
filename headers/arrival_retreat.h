// Completed-arrival retreat query: rooted POD input/output, no live game reads.
#pragma once
#include "arrival_source.h"
#include <type_traits>

namespace ScriptMap {
struct ArrivalRetreatPoint { int x, y; };
struct ArrivalRetreatInput {
    double horizon;
    bool hasStart;
    ArrivalRetreatPoint start;
    int refugeCount;
    ArrivalRetreatPoint refuges[128];
};
// Existing arrival radius <=40 bounds the witness without truncating a path.
constexpr int ArrivalRetreatMaxCells = 81*81;
struct ArrivalRetreatOutput {
    uint32_t frame, playerId;
    int level;
    ArrivalRetreatPoint start;
    double horizon, latestDeparture;
    bool reachable;
    const char* scope;
    int pathCount;
    ArrivalRetreatPoint path[ArrivalRetreatMaxCells];
};
static_assert(std::is_trivial<ArrivalRetreatInput>::value && std::is_trivial<ArrivalRetreatOutput>::value,
    "Retreat Lua scratch must own no resources");

inline ArrivalRetreatPoint ReadRetreatPoint(lua_State* L, int table) {
    if (lua_type(L,table) != LUA_TTABLE) throw Script::Error("retreat position must be a table");
    if (table < 0) table += lua_gettop(L)+1;
    Script::RawField(L,table,"x");
    const int x = Script::ArgInt(L,-1);
    lua_pop(L,1);
    Script::RawField(L,table,"y");
    const int y = Script::ArgInt(L,-1);
    lua_pop(L,1);
    return {x,y};
}

inline int ReadRetreatPoints(lua_State* L, int table, const char* name, ArrivalRetreatPoint* points, bool optional = false) {
    Script::RawField(L,table,name);
    if (optional && lua_isnil(L,-1)) { lua_pop(L,1); return 0; }
    if (lua_type(L,-1) != LUA_TTABLE) throw Script::Error(std::string("retreat ")+name+" must be a dense array");
    const int count = ArrivalSourceCount(L,-1,name);
    if (optional && count == 0) throw Script::Error("retreat query_cells cannot be empty");
    for (int i = 0; i < count; ++i) {
        lua_rawgeti(L,-1,i+1);
        points[i] = ReadRetreatPoint(L,-1);
        lua_pop(L,1);
    }
    lua_pop(L,1);
    return count;
}

inline void ReadArrivalRetreat(lua_State* L, int table, ArrivalRetreatInput& input, bool allowStart = true) {
    if (lua_type(L,table) != LUA_TTABLE) throw Script::Error("arrival retreat expects options");
    if (table < 0) table += lua_gettop(L)+1;
    Script::RawField(L,table,"horizon");
    input.horizon = Script::ArgNumber(L,-1);
    lua_pop(L,1);
    if (!std::isfinite(input.horizon) || input.horizon <= 0) throw Script::Error("retreat horizon must be finite and positive");
    for (const char* key : {"speed","pace"}) {
        Script::RawField(L,table,key);
        const bool present = !lua_isnil(L,-1);
        lua_pop(L,1);
        if (present) throw Script::Error("retreat uses the captured player speed; no override");
    }
    Script::RawField(L,table,"start");
    input.hasStart = !lua_isnil(L,-1);
    if (input.hasStart && !allowStart) throw Script::Error("retreat job takes the start in sample(x,y)");
    if (input.hasStart) input.start = ReadRetreatPoint(L,-1);
    lua_pop(L,1);
    input.refugeCount = ReadRetreatPoints(L,table,"refuges",input.refuges);
}

inline std::vector<Pathing::Point> RetreatRefuges(const Pathing::Grid& grid, const ArrivalRetreatInput& input) {
    if (grid.blocked.size() > ArrivalRetreatMaxCells) throw Script::Error("retreat snapshot exceeds arrival bounds");
    if (input.refugeCount < 0 || input.refugeCount > 128) throw Script::Error("retreat refuge count exceeds bounds");
    std::vector<Pathing::Point> refuges;
    refuges.reserve(input.refugeCount);
    for (int i = 0; i < input.refugeCount; ++i) {
        const auto& point = input.refuges[i];
        if (!grid.Contains(point.x,point.y)) throw Script::Error("retreat refuge is outside snapshot");
        refuges.push_back({point.x,point.y});
    }
    return refuges;
}

// No Lua calls here: all RAII work ends before serializing the rooted output.
inline void ComputeArrivalRetreat(const Pathing::Grid& grid, const std::vector<uint8_t>& occupied,
    const std::vector<double>& deadlines, double playerSpeed, Pathing::Point center,
    const ArrivalRetreatInput& input, ArrivalRetreatOutput& output, bool meleeContact = false, bool assumedPace = false) {
    const Pathing::Point start = input.hasStart ? Pathing::Point{input.start.x,input.start.y} : center;
    if (!grid.Contains(start.x,start.y)) throw Script::Error("retreat start is outside snapshot");
    const auto refuges = RetreatRefuges(grid,input);
    const auto field = Pathing::LatestRetreatDepartures(grid,playerSpeed,deadlines,refuges,input.horizon,occupied);
    size_t cell = grid.Index(start.x,start.y);
    output.start = {start.x,start.y};
    output.scope = ArrivalScope(meleeContact,assumedPace);
    output.horizon = input.horizon;
    output.latestDeparture = field.latestDeparture[cell];
    output.reachable = field.next[cell] != -1;
    output.pathCount = 0;
    if (!output.reachable) return;
    for (size_t steps = 0; steps < grid.blocked.size(); ++steps) {
        output.path[output.pathCount++] = {grid.originX+int(cell%grid.width),grid.originY+int(cell/grid.width)};
        const int32_t next = field.next[cell];
        if (next == int32_t(cell)) return;
        if (next < 0 || size_t(next) >= grid.blocked.size()) throw Script::Error("retreat witness is invalid");
        cell = size_t(next);
    }
    throw Script::Error("retreat witness is cyclic");
}
inline int PushArrivalRetreat(lua_State* L, const ArrivalRetreatOutput& output) {
    lua_createtable(L,0,10);
    Script::SetField(L,"frame",output.frame);
    Script::SetField(L,"player_id",output.playerId);
    Script::SetField(L,"level",output.level);
    Script::SetField(L,"horizon",output.horizon);
    Script::SetField(L,"latest_departure",output.latestDeparture);
    Script::SetField(L,"reachable",output.reachable);
    Script::SetField(L,"scope",output.scope);
    Script::SetField(L,"bounded",true);
    lua_createtable(L,0,2);
    Script::SetField(L,"x",output.start.x);
    Script::SetField(L,"y",output.start.y);
    lua_setfield(L,-2,"start");
    lua_createtable(L,output.pathCount,0);
    for (int i = 0; i < output.pathCount; ++i) {
        lua_createtable(L,0,2);
        Script::SetField(L,"x",output.path[i].x);
        Script::SetField(L,"y",output.path[i].y);
        lua_rawseti(L,-2,i+1);
    }
    lua_setfield(L,-2,"path");
    return 1;
}
}
