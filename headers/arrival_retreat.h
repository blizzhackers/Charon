// Frozen arrival retreat queries and same-frame leg witnesses.
#pragma once
#include "arrival_capture.h"
#include "arrival_source.h"
#include "safe_spot_job.h"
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
    const ArrivalRetreatInput& input, ArrivalRetreatOutput& output, bool meleeContact = false, bool assumedPace = false,
    bool recovery = false) {
    const Pathing::Point start = input.hasStart ? Pathing::Point{input.start.x,input.start.y} : center;
    if (!grid.Contains(start.x,start.y)) throw Script::Error("retreat start is outside snapshot");
    const auto refuges = RetreatRefuges(grid,input);
    const auto field = Pathing::LatestRetreatDepartures(grid,playerSpeed,deadlines,refuges,input.horizon,occupied);
    size_t cell = grid.Index(start.x,start.y);
    output.start = {start.x,start.y};
    output.scope = ArrivalScope(meleeContact,assumedPace,recovery);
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

struct ArrivalRetreatLegView {
    const ArrivalSearches& field;
    const std::vector<ArrivalSourceDetails>& sources;
    SafeSpotProvenance capture;
    int assumedSources, recoverySources;
};

template<class Source, class Clock = std::chrono::steady_clock>
int QueryArrivalRetreatLeg(lua_State* L) {
    const auto began = Clock::now();
    const auto path = ReadSafeLegPath(L);
    const double horizon = Script::ArgNumber(L,3);
    const int maxWork = Script::ArgInt(L,4);
    const double maxMs = Script::ArgNumber(L,5);
    if (!std::isfinite(horizon) || horizon <= 0 || maxWork < 0 || maxWork > 65536 || !(maxMs >= 0 && maxMs <= 16))
        throw Script::Error("retreat leg requires a finite positive horizon, max_work 0..65536 and max_ms 0..16");
    if (!lua_isnoneornil(L,6) && lua_type(L,6) != LUA_TBOOLEAN)
        throw Script::Error("retreat leg allow_hypothetical must be a boolean");
    const bool allowHypothetical = lua_toboolean(L,6) != 0;
    const WorkDeadline::WallBudget<Clock> budget{began,maxMs};
    SafeSpotProvenance capture;
    const char* scope = nullptr;
    int assumedSources = 0, recoverySources = 0;
    Pathing::ContactRetreatLegResult result{};
    const char* reason = nullptr;
    {
        const auto view = Source::LegField(L);
        const auto& field = view.field;
        capture = view.capture;
        assumedSources = view.assumedSources;
        recoverySources = view.recoverySources;
        scope = ArrivalScope(field.contactRequested,assumedSources != 0,recoverySources != 0);
        if (!field.contactRequested || (assumedSources && !allowHypothetical) || field.failed) reason = "unsupported";
        else if (!Source::LegCurrent(capture)) reason = "stale";
        // A hypothetical witness assigns one pursuit scenario per monster.
        // The solver handles the existing bounds for lists longer than eight.
        if (!reason && assumedSources && view.sources.size() <= 8) {
            for (size_t i = 0; i < view.sources.size(); ++i)
                for (size_t j = 0; j < i; ++j)
                    if (view.sources[i].id == view.sources[j].id) reason = "unsupported";
        }
        if (!reason) {
            using Status = Pathing::ContactRetreatStatus;
            switch (Pathing::EvaluateContactRetreatLeg(field.capture.collision,field.capture.occupied,
                field.contactSources,field.playerSizeX,field.center,field.playerSpeed,path.cells,path.count,
                horizon,size_t(maxWork),budget.Native(),result)) {
            case Status::Complete: break;
            case Status::Budget: reason = "budget"; break;
            case Status::NoRefuge: reason = "no_refuge"; break;
            case Status::DifferentLeg: reason = "different_leg"; break;
            }
        }
    }
    if (!reason) {
        lua_createtable(L,0,12);
        PushSafeSpotProvenance(L,capture);
        Script::SetField(L,"map_revision",double(capture.context.revision));
        Script::SetField(L,"latest_departure",result.latestDeparture);
        Script::SetField(L,"scope",scope);
        Script::SetField(L,"assumed_sources",assumedSources);
        Script::SetField(L,"recovery_sources",recoverySources);
        lua_createtable(L,int(result.pointCount),0);
        for (size_t i = 0; i < result.pointCount; ++i) {
            const auto& point = result.contactProfile[i];
            lua_createtable(L,0,4);
            Script::SetField(L,"x",point.cell.x);
            Script::SetField(L,"y",point.cell.y);
            Script::SetField(L,"arrival_s",point.arrivalSeconds);
            Script::SetField(L,"contact_s",point.contactSeconds);
            lua_rawseti(L,-2,int(i+1));
        }
        lua_setfield(L,-2,"contact_profile");
        if (!Source::LegCurrent(capture)) reason = "stale";
        else if (budget.Native().Expired()) reason = "budget";
        else return 1;
        lua_pop(L,1);
    }
    lua_pushnil(L);
    lua_pushstring(L,reason);
    return 2;
}

template<class Source, class Clock = std::chrono::steady_clock>
int QueryArrivalContactLegs(lua_State* L) {
    const auto began = Clock::now();
    if (!lua_checkstack(L,12)) throw Script::Error("contact legs: insufficient Lua stack");
    if (lua_type(L,2) != LUA_TTABLE) throw Script::Error("contact legs expects a dense endpoint array");
    Pathing::ContactLegQuery query{};
    query.count = SafeSpotArrayCount(L,2,Pathing::MaxContactLegs,true);
    if (!query.count || query.count > Pathing::MaxContactLegs) throw Script::Error("contact legs expects 1..32 endpoints");
    for (size_t i = 0; i < query.count; ++i) {
        lua_rawgeti(L,2,int(i+1));
        const auto at = ReadRetreatPoint(L,-1);
        lua_pop(L,1);
        query.endpoints[i] = {at.x,at.y};
    }
    query.startX = Script::ArgNumber(L,3);
    query.startY = Script::ArgNumber(L,4);
    query.lockSeconds = Script::ArgNumber(L,5);
    query.horizonSeconds = Script::ArgNumber(L,6);
    const int work = Script::ArgInt(L,7);
    const double ms = Script::ArgNumber(L,8);
    if (work < 0 || work > 65536 || !(ms >= 0 && ms <= 16))
        throw Script::Error("contact legs requires max_work 0..65536 and max_ms 0..16");
    const WorkDeadline::WallBudget<Clock> budget{began,ms};
    const auto end = budget.Native();
    SafeSpotProvenance capture;
    int sourceCount = 0, recoverySources = 0;
    Pathing::ContactLegBatch result{};
    const char* reason = nullptr;
    {
        const auto view = Source::LegField(L);
        const auto& field = view.field;
        capture = view.capture;
        sourceCount = int(field.contactSources.size());
        recoverySources = view.recoverySources;
        if (!field.contactRequested || view.assumedSources || field.failed) reason = "unsupported";
        else if (!Source::LegCurrent(capture)) reason = "stale";
        else {
            using Status = Pathing::ContactLegStatus;
            switch (Pathing::EvaluateContactLegs(field.capture.collision,field.capture.occupied,field.contactSources,
                field.playerSizeX,field.center,field.playerSpeed,query,size_t(work),end,result)) {
            case Status::Complete: break;
            case Status::Budget: reason = "budget"; break;
            case Status::Unsupported: reason = "unsupported"; break;
            case Status::NoSources: reason = "no_sources"; break;
            }
        }
    }
    if (!reason) {
        lua_createtable(L,0,19);
        PushSafeSpotProvenance(L,capture);
        Script::SetField(L,"frame",capture.context.frame);
        Script::SetField(L,"map_revision",double(capture.context.revision));
        Script::SetField(L,"scope",ArrivalScope(true,false,recoverySources != 0));
        Script::SetField(L,"monster_count",sourceCount);
        Script::SetField(L,"assumed_sources",0);
        Script::SetField(L,"recovery_sources",recoverySources);
        Script::SetField(L,"work_used",double(result.workUsed));
        Script::SetField(L,"start_x",query.startX);
        Script::SetField(L,"start_y",query.startY);
        Script::SetField(L,"lock_s",query.lockSeconds);
        Script::SetField(L,"horizon_s",query.horizonSeconds);
        Script::SetField(L,"held_contact_s",result.heldContactSeconds);
        lua_createtable(L,int(query.count),0);
        for (size_t i = 0; i < query.count; ++i) {
            if (i % 8 == 0 && end.Expired()) {
                reason = "budget";
                break;
            }
            const auto& endpoint = query.endpoints[i];
            const auto& leg = result.legs[i];
            lua_createtable(L,0,leg.legal ? 6 : 3);
            Script::SetField(L,"x",endpoint.x);
            Script::SetField(L,"y",endpoint.y);
            Script::SetField(L,"legal",leg.legal);
            if (leg.legal) {
                Script::SetField(L,"arrival_s",leg.arrivalSeconds);
                Script::SetField(L,"exposed_s",leg.exposedSeconds);
                Script::SetField(L,"contact_s",leg.contactSeconds);
            }
            lua_rawseti(L,-2,int(i+1));
        }
        lua_setfield(L,-2,"legs");
        if (!Source::LegCurrent(capture)) reason = "stale";
        else if (end.Expired()) reason = "budget";
        else if (!reason) return 1;
        lua_pop(L,1);
    }
    lua_pushnil(L);
    lua_pushstring(L,reason);
    return 2;
}
}
