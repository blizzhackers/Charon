#pragma once

#include "headers/level_path.h"
#include "headers/script_map_cache.h"
#include <chrono>

namespace ScriptMap {

// All three searches borrow the same immutable exact grid. The raw cache grid
// may be borrowed afresh for one merge step, within the captured revision.
class DetourSearch {
public:
    DetourSearch(Pathing::Point start, Pathing::Point via, Pathing::Point goal,
        std::shared_ptr<const GridSnapshot> warm, size_t maxPops)
        : warm(std::move(warm)), points{start,via,goal}, maxPops(maxPops) {}

    bool NeedsRaw() const { return !warm && !merged; }
    Pathing::PathSearchStatus Status() const { return status; }
    const std::array<int,3>& CostsTenths() const { return costs; }

    size_t Advance(const Pathing::Grid* raw, size_t budget, WorkDeadline::Token deadline) {
        size_t spent = 0;
        while (spent < budget && status == Pathing::PathSearchStatus::Running && !deadline.Expired()) {
            if (NeedsRaw()) {
                const std::vector<const Pathing::Grid*> input{raw};
                if (!merge) merge.emplace(input,0);
                spent += merge->Step(input,std::min<size_t>(8,budget-spent));
                if (merge->Done()) {
                    merged.emplace(std::move(*merge).Result());
                    merge.reset();
                }
            } else if (snapped < points.size()) {
                if (!Snap(Grid(),points[snapped])) status = Pathing::PathSearchStatus::Exhausted;
                ++snapped;
                ++spent;
            } else if (!search) {
                const auto [from,to] = Pairs[pair];
                const auto target = points[to];
                ++spent;
                if (points[from] == target) FinishPair(0);
                else search.emplace(Grid(),points[from],[target](int x, int y) {
                    return Pathing::Point{x,y} == target;
                },target,maxPops,Pathing::PathSearchOutput::Cost);
            } else {
                const auto before = search->WorkDone();
                const auto state = search->Step(std::min<size_t>(32,budget-spent));
                spent += size_t(search->WorkDone()-before);
                if (state == Pathing::PathSearchStatus::Found) FinishPair(search->CostTenths());
                else status = state;
            }
        }
        return spent;
    }

private:
    static constexpr std::pair<size_t,size_t> Pairs[]{{0,1},{1,2},{0,2}};
    std::shared_ptr<const GridSnapshot> warm;
    std::optional<Pathing::Grid> merged;
    std::optional<Pathing::GridMerge> merge;
    std::optional<Pathing::PathSearch> search;
    std::array<Pathing::Point,3> points;
    std::array<int,3> costs{};
    size_t maxPops, snapped = 0, pair = 0;
    Pathing::PathSearchStatus status = Pathing::PathSearchStatus::Running;

    const Pathing::Grid& Grid() const { return warm ? *warm->grid : *merged; }

    static bool Snap(const Pathing::Grid& grid, Pathing::Point& point) {
        if (grid.Passable(point.x,point.y)) return true;
        constexpr int radius = PointSnapRadius;
        int best = radius*radius+1;
        Pathing::Point nearest;
        for (int dy = -radius; dy <= radius; ++dy) {
            for (int dx = -radius; dx <= radius; ++dx) {
                const int distance = dx*dx + dy*dy;
                if (distance >= best) continue;
                const int64_t x = int64_t(point.x)+dx, y = int64_t(point.y)+dy;
                if (x < INT32_MIN || x > INT32_MAX || y < INT32_MIN || y > INT32_MAX ||
                    !grid.Passable(int(x),int(y))) continue;
                nearest = {int(x),int(y)};
                best = distance;
            }
        }
        if (best > radius*radius) return false;
        point = nearest;
        return true;
    }

    void FinishPair(int cost) {
        costs[pair++] = cost;
        search.reset();
        if (pair == costs.size()) status = Pathing::PathSearchStatus::Found;
    }
};

struct DetourContext {
    LevelPathAnchor anchor{};
    uint32_t frame = 0;
};

struct DetourCapture {
    DetourContext context;
    std::shared_ptr<const GridSnapshot> warm;
    size_t maxPops = RouteExpansions;
};

template<class Source, class Clock = std::chrono::steady_clock>
class DetourJobs {
    static constexpr const char* Metatable = "charon.map.detour_job";

    struct Job {
        const DetourContext context;
        const bool fixedOrigin;
        DetourSearch search;
        bool stale = false, failed = false;
        Job(DetourCapture&& capture, Pathing::Point via, Pathing::Point goal, bool fixed)
            : context(capture.context), fixedOrigin(fixed),
              search(context.anchor.start,via,goal,std::move(capture.warm),capture.maxPops) {}
    };
    struct Handle { uintptr_t identity; Job* job; };
    inline static Job* active = nullptr;
    inline static LevelPathFrameGate gate;

    static double Elapsed(typename Clock::time_point began) {
        return WorkDeadline::IgnoreWallTime ? 0.0 :
            std::chrono::duration<double,std::milli>(Clock::now()-began).count();
    }

    static Handle& RequireHandle(lua_State* L) {
        if (lua_type(L,1) != LUA_TUSERDATA || lua_objlen(L,1) != sizeof(Handle) || !lua_getmetatable(L,1))
            throw Script::Error("expected detour job");
        luaL_getmetatable(L,Metatable);
        const bool matches = lua_rawequal(L,-1,-2) != 0;
        lua_pop(L,2);
        void* memory = lua_touserdata(L,1);
        uintptr_t identity = 0;
        std::memcpy(&identity,memory,sizeof(identity));
        if (!matches || identity != reinterpret_cast<uintptr_t>(memory)) throw Script::Error("invalid detour job");
        return *static_cast<Handle*>(memory);
    }

    static const char* Problem(Job* job, uint32_t* frame = nullptr) {
        if (!job) return "closed";
        if (!job->stale) {
            auto live = Source::Current(job->context.anchor);
            // A cost measured from the captured stair stays meaningful while
            // walking off it. Neither mode can publish a path to execute.
            if (job->fixedOrigin) live.anchor.start = job->context.anchor.start;
            CheckLevelPathAnchor(job->context.anchor,live.anchor,job->stale);
            if (frame) *frame = live.frame;
        }
        if (job->stale) return "stale";
        return job->failed ? "failed" : nullptr;
    }

    static const char* Status(Pathing::PathSearchStatus status) {
        switch (status) {
        case Pathing::PathSearchStatus::Running: return "running";
        case Pathing::PathSearchStatus::Found: return "found";
        case Pathing::PathSearchStatus::Exhausted: return "unreachable";
        case Pathing::PathSearchStatus::Limit: return "limit";
        }
        throw std::logic_error("detour job: invalid search status");
    }

    static int Unavailable(lua_State* L, const char* reason) {
        lua_pushnil(L);
        lua_pushstring(L,reason);
        return 2;
    }

public:
    static int Begin(lua_State* L) {
        if (!lua_checkstack(L,12)) throw Script::Error("detour job: insufficient Lua stack");
        const Pathing::Point via{Script::ArgInt(L,1),Script::ArgInt(L,2)};
        const Pathing::Point goal{Script::ArgInt(L,3),Script::ArgInt(L,4)};
        if (!lua_isnoneornil(L,5) && !lua_isboolean(L,5))
            throw Script::Error("map.begin_detour: expected a boolean fixed_origin");
        const bool fixedOrigin = lua_toboolean(L,5) != 0;
        if (active) return Unavailable(L,"busy");
        auto* handle = new (lua_newuserdata(L,sizeof(Handle))) Handle{};
        handle->identity = reinterpret_cast<uintptr_t>(handle);
        luaL_getmetatable(L,Metatable);
        lua_setmetatable(L,-2);
        if (active) return Unavailable(L,"busy");

        const auto began = Clock::now();
        const char* reason;
        {
            DetourCapture capture;
            reason = Source::Capture(capture);
            if (!reason) {
                const auto& anchor = capture.context.anchor;
                const auto live = Source::Current(anchor);
                const auto& warm = capture.warm;
                if (!anchor.gameId || !(live.anchor == anchor) || live.frame != capture.context.frame ||
                    (warm && (!warm->grid || !warm->exact || warm->revision != anchor.revision ||
                        warm->levels.size() != 1 || warm->levels.front() != anchor.area))) reason = "stale";
            }
            if (!reason) {
                handle->job = new Job(std::move(capture),via,goal,fixedOrigin);
                active = handle->job;
            }
        }
        if (reason) return Unavailable(L,reason);
        lua_pushnumber(L,Elapsed(began));
        return 2;
    }

    static int Step(lua_State* L) {
        const auto began = Clock::now();
        const auto work = Script::ArgInt(L,2);
        if (work < 0 || work > MaxLevelPathWork)
            throw Script::Error("detour max_work must be 0..65536");
        const WorkDeadline::WallBudget<Clock> allowance{began,ReadLevelPathMaxMs(L)};
        const auto deadline = allowance.Native();
        size_t spent = 0;
        auto* job = RequireHandle(L).job;
        uint32_t frame = 0;
        const char* status = Problem(job,&frame);
        if (!status) {
            if (job->search.Status() == Pathing::PathSearchStatus::Running &&
                gate.Take(job->context.anchor.gameId,frame,work,deadline)) {
                const auto* raw = job->search.NeedsRaw() ? Source::Raw(job->context.anchor) : nullptr;
                if (job->search.NeedsRaw() && !raw) {
                    job->stale = true;
                    status = "stale";
                } else {
                    try {
                        spent = job->search.Advance(raw,work,deadline);
                    } catch (...) {
                        job->failed = true;
                        throw;
                    }
                }
            }
            if (!status) status = Status(job->search.Status());
        }
        const double elapsed = Elapsed(began);
        lua_pushstring(L,status);
        lua_pushinteger(L,int(spent));
        lua_pushnumber(L,elapsed);
        return 3;
    }

    static int Result(lua_State* L) {
        if (!lua_checkstack(L,12)) throw Script::Error("detour job: insufficient Lua stack");
        auto* job = RequireHandle(L).job;
        if (const char* reason = Problem(job)) return Unavailable(L,reason);
        if (job->search.Status() != Pathing::PathSearchStatus::Found)
            return Unavailable(L,Status(job->search.Status()));
        const auto context = job->context;
        const auto [toVia,viaToGoal,direct] = job->search.CostsTenths();
        lua_createtable(L,0,10);
        Script::SetField(L,"to_via",toVia/10.0);
        Script::SetField(L,"via_to_goal",viaToGoal/10.0);
        Script::SetField(L,"direct",direct/10.0);
        Script::SetField(L,"extra",(int64_t(toVia)+viaToGoal-direct)/10.0);
        Script::SetField(L,"game",double(context.anchor.gameId));
        Script::SetField(L,"player",double(context.anchor.playerId));
        Script::SetField(L,"area",context.anchor.area);
        Script::SetField(L,"frame",double(context.frame));
        Script::SetField(L,"start_x",context.anchor.start.x);
        Script::SetField(L,"start_y",context.anchor.start.y);
        // Lua allocation may run a finalizer that closed the job or invalidated collision.
        if (const char* reason = Problem(RequireHandle(L).job)) {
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
        lua_pushliteral(L,"detour distance job");
        lua_setfield(L,-2,"__metatable");
        lua_pushcfunction(L,Script::Bind<Close>);
        lua_setfield(L,-2,"__gc");
        static const luaL_Reg methods[] = {
            { "step", Script::Bind<Step> },
            { "result", Script::Bind<Result> },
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
