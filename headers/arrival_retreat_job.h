#pragma once

#include "headers/arrival_retreat.h"
#include "headers/safe_spot_job.h"

namespace ScriptMap {

struct ArrivalRetreatView {
    const Pathing::Grid& collision;
    const std::vector<uint8_t>& occupied;
    const std::vector<double>& deadlines;
    SafeSpotProvenance capture;
    double speed;
    const char* scope; // static provenance label
};

// The source supplies a completed field view and live identity validation.
// The job copies only retreat inputs and holds no reference to the field.
template<class Source, class Clock = std::chrono::steady_clock>
class ArrivalRetreatJobs {
    static constexpr const char* Metatable = "charon.map.retreat_job";
    struct Job {
        const SafeSpotProvenance capture;
        const std::shared_ptr<const Pathing::Grid> grid;
        const double horizon;
        const char* const scope;
        Pathing::RetreatSearch search;
        bool complete, stale = false, failed = false;

        Job(const ArrivalRetreatView& view, std::shared_ptr<const Pathing::Grid> grid,
            std::shared_ptr<const std::vector<uint8_t>> occupied, std::shared_ptr<const std::vector<double>> deadlines,
            std::shared_ptr<const std::vector<Pathing::Point>> refuges, double horizon,
            std::optional<std::vector<Pathing::Point>> queries)
            : capture(view.capture), grid(std::move(grid)), horizon(horizon), scope(view.scope),
              search(this->grid,view.speed,std::move(deadlines),std::move(refuges),horizon,std::move(occupied),std::move(queries)),
              complete(search.Step(0)) {}
    };
    struct Handle { uintptr_t identity; Job* job; };
    inline static Job* active = nullptr;
    inline static LevelPathFrameGate gate;

    static double Elapsed(typename Clock::time_point began) {
        // Deterministic runs: only work limits cut a step short (WorkDeadline::IgnoreWallTime).
        if (WorkDeadline::IgnoreWallTime) return 0.0;
        return std::chrono::duration<double,std::milli>(Clock::now()-began).count();
    }

    static void CheckStack(lua_State* L) {
        if (!lua_checkstack(L,16)) throw Script::Error("retreat job: insufficient Lua stack");
    }

    static Handle& RequireHandle(lua_State* L) {
        if (lua_type(L,1) != LUA_TUSERDATA || lua_objlen(L,1) != sizeof(Handle) || !lua_getmetatable(L,1))
            throw Script::Error("expected retreat job");
        luaL_getmetatable(L,Metatable);
        const bool matches = lua_rawequal(L,-1,-2) != 0;
        lua_pop(L,2);
        void* memory = lua_touserdata(L,1);
        uintptr_t identity = 0;
        std::memcpy(&identity,memory,sizeof(identity));
        if (!matches || identity != reinterpret_cast<uintptr_t>(memory)) throw Script::Error("invalid retreat job");
        return *static_cast<Handle*>(memory);
    }

    static bool Current(const SafeSpotContext& saved, uint32_t& frame) {
        if (!saved.gameId || saved.area <= 0) return false;
        const auto live = Source::Current(saved);
        frame = live.frame;
        return live.gameId == saved.gameId && live.playerId == saved.playerId && live.area == saved.area &&
            live.revision == saved.revision;
    }

    static const char* Problem(Job* job, uint32_t& frame) {
        if (!job) return "closed";
        if (!job->stale) job->stale = !Current(job->capture.context,frame);
        if (job->stale) return "stale";
        return job->failed ? "failed" : nullptr;
    }

    static int Unavailable(lua_State* L, const char* reason) {
        lua_pushnil(L);
        lua_pushstring(L,reason);
        return 2;
    }

    static size_t Units(const Pathing::RetreatSearch& search) {
        const auto work = search.Work();
        return work.cells + work.refuges + work.queuePops;
    }

public:
    static int Begin(lua_State* L) {
        CheckStack(L);
        ArrivalRetreatInput input{};
        ReadArrivalRetreat(L,2,input,false);
        ArrivalRetreatPoint queryCells[128];
        const int queryCount = ReadRetreatPoints(L,2,"query_cells",queryCells,true);
        auto* handle = new (lua_newuserdata(L,sizeof(Handle))) Handle{};
        handle->identity = reinterpret_cast<uintptr_t>(handle);
        luaL_getmetatable(L,Metatable);
        lua_setmetatable(L,-2);
        double copyMs = 0, setupMs = 0;
        const char* unavailable = nullptr;
        {
            // Reacquire the field after allocations which can run its finalizer.
            const auto view = Source::Field(L);
            uint32_t frame;
            if (active) unavailable = "busy";
            else if (!Current(view.capture.context,frame)) unavailable = "stale";
            else {
                const auto copying = Clock::now();
                auto refuges = std::make_shared<const std::vector<Pathing::Point>>(RetreatRefuges(view.collision,input));
                const auto& g = view.collision;
                auto grid = std::make_shared<const Pathing::Grid>(Pathing::Grid{g.originX,g.originY,g.width,g.height,g.blocked,{}});
                auto occupied = std::make_shared<const std::vector<uint8_t>>(view.occupied);
                auto deadlines = std::make_shared<const std::vector<double>>(view.deadlines);
                std::optional<std::vector<Pathing::Point>> queries;
                if (queryCount) {
                    queries.emplace();
                    queries->reserve(queryCount);
                    for (int i = 0; i < queryCount; ++i) queries->push_back({queryCells[i].x,queryCells[i].y});
                }
                copyMs = Elapsed(copying);
                const auto setup = Clock::now();
                handle->job = new Job(view,std::move(grid),std::move(occupied),std::move(deadlines),std::move(refuges),
                    input.horizon,std::move(queries));
                active = handle->job;
                setupMs = Elapsed(setup);
            }
        }
        if (unavailable) return Unavailable(L,unavailable);
        lua_pushnumber(L,copyMs);
        lua_pushnumber(L,setupMs);
        return 3;
    }

    static int Step(lua_State* L) {
        const auto began = Clock::now();
        CheckStack(L);
        const int budget = Script::ArgInt(L,2);
        if (budget < 0 || budget > 65536) throw Script::Error("retreat max_work must be 0..65536");
        const bool timed = !lua_isnoneornil(L,3);
        const double maxMs = timed ? Script::ArgNumber(L,3) : 0;
        if (timed && !(maxMs >= 0 && maxMs <= 16)) throw Script::Error("retreat max_ms must be finite and 0..16");
        const char* status;
        size_t used = 0;
        {
            auto* job = RequireHandle(L).job;
            uint32_t frame = 0;
            status = Problem(job,frame);
            if (!status) {
                if (budget && !job->complete && (!timed || (maxMs > 0 && Elapsed(began) < maxMs)) &&
                    gate.Take(job->capture.context.gameId,frame)) {
                    const size_t before = Units(job->search), limit = size_t(budget);
                    try {
                        do {
                            job->complete = job->search.Step(timed ? std::min<size_t>(256,limit-used) : limit);
                            used = Units(job->search)-before;
                            if (!timed || Elapsed(began) >= maxMs) break;
                        } while (used < limit && !job->complete);
                    } catch (...) { job->failed = true; throw; }
                }
                status = job->complete ? "complete" : "running";
            }
        }
        const double elapsed = Elapsed(began);
        lua_pushstring(L,status);
        lua_pushinteger(L,int(used));
        lua_pushnumber(L,elapsed);
        return 3;
    }

    static int Sample(lua_State* L) {
        CheckStack(L);
        const int x = Script::ArgInt(L,2), y = Script::ArgInt(L,3);
        SafeSpotProvenance capture;
        Pathing::Point successor;
        double latest = 0, horizon = 0;
        bool reachable = false, terminal = false;
        const char* scope = nullptr;
        const char* reason;
        uint32_t frame;
        {
            auto* job = RequireHandle(L).job;
            reason = Problem(job,frame);
            if (!reason && !job->complete) reason = "running";
            if (!reason) {
                const auto& grid = *job->grid;
                if (!grid.Contains(x,y)) throw Script::Error("retreat sample is outside snapshot");
                const auto i = grid.Index(x,y);
                const auto result = job->search.Sample(i);
                const auto next = result.next;
                reachable = next >= 0;
                terminal = reachable && size_t(next) == i;
                if (reachable) successor = {grid.originX+next%grid.width, grid.originY+next/grid.width};
                latest = result.latestDeparture;
                capture = job->capture;
                horizon = job->horizon;
                scope = job->scope;
            }
        }
        if (reason) return Unavailable(L,reason);
        lua_createtable(L,0,16);
        PushSafeSpotProvenance(L,capture);
        Script::SetField(L,"map_revision",double(capture.context.revision));
        Script::SetField(L,"x",x);
        Script::SetField(L,"y",y);
        Script::SetField(L,"horizon",horizon);
        Script::SetField(L,"latest_departure",latest);
        Script::SetField(L,"reachable",reachable);
        Script::SetField(L,"terminal",terminal);
        Script::SetField(L,"bounded",true);
        Script::SetField(L,"scope",scope);
        if (reachable) {
            lua_createtable(L,0,2);
            Script::SetField(L,"x",successor.x);
            Script::SetField(L,"y",successor.y);
            lua_setfield(L,-2,"successor");
        }
        reason = Problem(RequireHandle(L).job,frame);
        if (reason) {
            lua_pop(L,1);
            return Unavailable(L,reason);
        }
        return 1;
    }

    static int Close(lua_State* L) {
        auto& handle = RequireHandle(L);
        if (auto* job = handle.job) {
            handle.job = nullptr;
            active = nullptr;
            delete job;
        }
        return 0;
    }

    static void Register(lua_State* L) {
        luaL_newmetatable(L,Metatable);
        lua_pushliteral(L,"immutable retreat search job");
        lua_setfield(L,-2,"__metatable");
        lua_pushcfunction(L,Script::Bind<Close>);
        lua_setfield(L,-2,"__gc");
        static const luaL_Reg methods[] = {
            { "step", Script::Bind<Step> },
            { "sample", Script::Bind<Sample> },
            { "close", Script::Bind<Close> },
            { nullptr, nullptr },
        };
        lua_newtable(L);
        luaL_setfuncs(L,methods,0);
        lua_setfield(L,-2,"__index");
        lua_pop(L,1);
    }
};

} // namespace ScriptMap
