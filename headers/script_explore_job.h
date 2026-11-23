#pragma once

#include "headers/level_path.h"
#include "headers/script_map_cache.h"
#include <iterator>

namespace ScriptMap {

struct ExploreLevelCoverage {
    std::vector<uint8_t> seen;
    uint64_t revision = 0;
};

// Coverage survives collision refresh within the same game and act.
class ExploreCoverage {
public:
    void SetContext(void* nextAct, uint64_t nextGame) {
        if (act == nextAct && gameId == nextGame) return;
        levels.clear();
        act = nextAct;
        gameId = nextGame;
    }

    ExploreLevelCoverage& For(int id, size_t cells) {
        auto& level = levels[id];
        if (level.seen.size() != cells) {
            level.seen.assign(cells,0);
            Changed(level);
        }
        return level;
    }

    uint64_t Revision(int id) const {
        const auto found = levels.find(id);
        return found == levels.end() ? 0 : found->second.revision;
    }

    void Changed(ExploreLevelCoverage& level) { level.revision = ++revision; }

    void Reset(ExploreLevelCoverage& level) {
        std::fill(level.seen.begin(),level.seen.end(),uint8_t(0));
        Changed(level);
    }

    void Invalidate() {
        for (auto& [id, level] : levels) Changed(level);
    }

    size_t SeenBytes() const {
        size_t bytes = 0;
        for (const auto& [id, level] : levels) bytes += level.seen.capacity();
        return bytes;
    }

private:
    void* act = nullptr;
    uint64_t gameId = 0, revision = 0;
    std::map<int, ExploreLevelCoverage> levels;
};

// Parse Lua before building vectors or looking up native capture state.
struct ExploreInput {
    int minimum, cell;
    double headingX, headingY;
    Pathing::ExploreTarget targets[512];
    Pathing::Point exclude[64];
    size_t targetCount, excludeCount;
};

inline ExploreInput ReadExploreInput(lua_State* L) {
    if (lua_type(L,1) != LUA_TTABLE) throw Script::Error("bad argument #1 (table expected)");
    auto number = [&](int table, const char* key, double fallback, double low, double high, bool integer = false) {
        Script::RawField(L,table,key);
        const double value = lua_isnil(L,-1) ? fallback : Script::ArgNumber(L,-1);
        lua_pop(L,1);
        if (!std::isfinite(value) || value < low || value > high || (integer && value != std::floor(value)))
            throw Script::Error(std::string(key) + " is outside the supported range");
        return value;
    };
    ExploreInput input;
    input.minimum = int(number(1,"minimum",24,1,1600,true));
    input.cell = int(number(1,"cell",12,4,40,true));
    input.headingX = number(1,"heading_x",0,-65535,65535);
    input.headingY = number(1,"heading_y",0,-65535,65535);
    auto readPoints = [&](const char* key, size_t limit, bool targets) {
        size_t count = 0;
        Script::RawField(L,1,key);
        if (!lua_isnil(L,-1)) {
            if (lua_type(L,-1) != LUA_TTABLE) throw Script::Error(std::string(key) + " must be a table");
            count = lua_objlen(L,-1);
            if (count > limit) throw Script::Error(std::string(key) + " has too many entries");
            for (size_t i = 0; i < count; ++i) {
                lua_rawgeti(L,-1,int(i+1));
                if (lua_type(L,-1) != LUA_TTABLE) throw Script::Error("exploration point must be a table");
                const Pathing::Point point = {
                    int(std::floor(number(-1,"x",NAN,-65535,65535))),
                    int(std::floor(number(-1,"y",NAN,-65535,65535))) };
                if (targets) input.targets[i] = {uint32_t(number(-1,"id",NAN,0,UINT32_MAX,true)),point};
                else input.exclude[i] = point;
                lua_pop(L,1);
            }
        }
        lua_pop(L,1);
        return count;
    };
    input.targetCount = readPoints("targets",std::size(input.targets),true);
    input.excludeCount = readPoints("exclude",std::size(input.exclude),false);
    return input;
}

inline Pathing::ExploreOptions MakeExploreOptions(const ExploreInput& input) {
    Pathing::ExploreOptions options;
    options.minimum = input.minimum;
    options.cell = input.cell;
    options.headingX = input.headingX;
    options.headingY = input.headingY;
    options.targets.assign(input.targets,input.targets+input.targetCount);
    options.exclude.assign(input.exclude,input.exclude+input.excludeCount);
    return options;
}

inline int PushExploreChoice(lua_State* L, const Pathing::ExploreChoice& choice, double elapsedMs) {
    lua_createtable(L,0,10);
    Script::SetField(L,"found",choice.found);
    Script::SetField(L,"unseen",choice.unseen);
    Script::SetField(L,"total",choice.total);
    Script::SetField(L,"gain",choice.gain);
    Script::SetField(L,"steps",choice.steps);
    Script::SetField(L,"elapsed_ms",elapsedMs);
    if (choice.found) {
        Script::SetField(L,"kind",choice.monster ? "monster" : "patch");
        if (choice.monster) Script::SetField(L,"id",double(choice.id));
        Script::SetField(L,"x",choice.point.x);
        Script::SetField(L,"y",choice.point.y);
    }
    return 1;
}

struct ExploreContext {
    LevelPathAnchor anchor{}; // actual player cell, before snapping
    uint64_t coverageRevision = 0;
    uint32_t frame = 0;

    bool Matches(const ExploreContext& live) const {
        return anchor.gameId && anchor == live.anchor && coverageRevision == live.coverageRevision;
    }
};

struct ExploreCapture {
    ExploreContext context;
    std::shared_ptr<const GridSnapshot> grid;
    std::vector<uint8_t> seen;
};

// The fixture and native binding share the capture checks and Lua lifecycle.
template<class Source, class Clock = std::chrono::steady_clock>
class ExploreJobs {
    static constexpr const char* Metatable = "charon.map.explore_job";

    static Pathing::Point Snap(const ExploreCapture& capture) {
        auto start = capture.context.anchor.start;
        Pathing::NearestPassable(*capture.grid->grid,start,4,start);
        return start;
    }

    struct Job {
        const ExploreContext context;
        Pathing::ExploreSearch search;
        double elapsedMs = 0;
        bool stale = false;

        Job(ExploreCapture&& capture, Pathing::ExploreOptions options)
            : context(capture.context),
              search({capture.grid,capture.grid->grid.get()},Snap(capture),uint16_t(context.anchor.area),
                  std::move(capture.seen),std::move(options)) {}
    };
    struct Handle { uintptr_t identity; Job* job; };
    inline static Job* active = nullptr;
    inline static LevelPathFrameGate gate;

    static double Elapsed(typename Clock::time_point began) {
        // Deterministic runs: only work limits cut a step short (WorkDeadline::IgnoreWallTime).
        if (WorkDeadline::IgnoreWallTime) return 0.0;
        return std::chrono::duration<double,std::milli>(Clock::now()-began).count();
    }

    static Handle& RequireHandle(lua_State* L) {
        if (lua_type(L,1) != LUA_TUSERDATA || lua_objlen(L,1) != sizeof(Handle) || !lua_getmetatable(L,1))
            throw Script::Error("expected exploration job");
        luaL_getmetatable(L,Metatable);
        const bool matches = lua_rawequal(L,-1,-2) != 0;
        lua_pop(L,2);
        void* memory = lua_touserdata(L,1);
        uintptr_t identity = 0;
        std::memcpy(&identity,memory,sizeof(identity));
        if (!matches || identity != reinterpret_cast<uintptr_t>(memory)) throw Script::Error("invalid exploration job");
        return *static_cast<Handle*>(memory);
    }

    static const char* Problem(Job* job, uint32_t* frame = nullptr) {
        if (!job) return "closed";
        if (job->stale) return "stale";
        const auto live = Source::Current(job->context.anchor);
        job->stale = !job->context.Matches(live);
        if (frame) *frame = live.frame;
        return job->stale ? "stale" : nullptr;
    }

    static int Unavailable(lua_State* L, const char* reason) {
        lua_pushnil(L);
        lua_pushstring(L,reason);
        return 2;
    }

public:
    static int Begin(lua_State* L) {
        if (!lua_checkstack(L,12)) throw Script::Error("exploration job: insufficient Lua stack");
        const auto input = ReadExploreInput(L);
        if (active) return Unavailable(L,"busy");
        auto* handle = new (lua_newuserdata(L,sizeof(Handle))) Handle{};
        handle->identity = reinterpret_cast<uintptr_t>(handle);
        luaL_getmetatable(L,Metatable);
        lua_setmetatable(L,-2);
        if (active) return Unavailable(L,"busy"); // Allocation may have started another job.

        const auto began = Clock::now();
        double captureMs = 0, setupMs = 0;
        const char* reason;
        {
            ExploreCapture capture;
            reason = Source::Capture(capture);
            if (!reason) {
                const auto& grid = capture.grid;
                const auto& anchor = capture.context.anchor;
                if (anchor.area <= 0 || anchor.area > UINT16_MAX ||
                    !grid || !grid->grid || !grid->exact || grid->revision != anchor.revision ||
                    grid->levels.size() != 1 || grid->levels.front() != anchor.area ||
                    grid->grid->blocked.size() != capture.seen.size() ||
                    !capture.context.Matches(Source::Current(anchor))) reason = "stale";
            }
            captureMs = Elapsed(began);
            if (!reason) {
                const auto setup = Clock::now();
                handle->job = new Job(std::move(capture),MakeExploreOptions(input));
                active = handle->job;
                setupMs = Elapsed(setup);
                active->elapsedMs = captureMs + setupMs;
            }
        }
        if (reason) return Unavailable(L,reason);
        lua_pushnumber(L,captureMs);
        lua_pushnumber(L,setupMs);
        return 3;
    }

    static int Step(lua_State* L) {
        const auto began = Clock::now();
        const int work = Script::OptInt(L,2,65536);
        if (work < 0 || work > 65536) throw Script::Error("exploration max_work must be 0..65536");
        const bool timed = !lua_isnoneornil(L,3);
        const double maxMs = timed ? Script::ArgNumber(L,3) : -1;
        if (timed && !(maxMs >= 0 && maxMs <= 16))
            throw Script::Error("exploration max_ms must be finite and 0..16");
        const WorkDeadline::WallBudget<Clock> allowance{began,maxMs};
        const auto deadline = allowance.Native();
        size_t used = 0;
        auto* job = RequireHandle(L).job;
        uint32_t frame = 0;
        auto status = Problem(job,&frame);
        if (!status) {
            if (!job->search.Done() && gate.Take(job->context.anchor.gameId,frame,work,deadline)) {
                const auto advancing = Clock::now();
                used = AdvanceLevelPathWork(work,256,deadline,
                    [&](size_t chunk) { return job->search.Advance(chunk); },
                    [&] { return !job->search.Done(); });
                job->elapsedMs += Elapsed(advancing);
            }
            status = job->search.Done() ? "complete" : "running";
        }
        const double elapsed = Elapsed(began);
        lua_pushstring(L,status);
        lua_pushinteger(L,int(used));
        lua_pushnumber(L,elapsed);
        return 3;
    }

    static int Result(lua_State* L) {
        if (!lua_checkstack(L,12)) throw Script::Error("exploration job: insufficient Lua stack");
        Pathing::ExploreChoice choice;
        double elapsedMs = 0;
        {
            auto* job = RequireHandle(L).job;
            if (const char* reason = Problem(job)) return Unavailable(L,reason);
            if (!job->search.Done()) return Unavailable(L,"running");
            choice = job->search.Result();
            elapsedMs = job->elapsedMs;
        }
        PushExploreChoice(L,choice,elapsedMs);
        // Table allocation may have run a finalizer that reset or closed the job.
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
        lua_pushliteral(L,"exploration search job");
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
