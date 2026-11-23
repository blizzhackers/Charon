#pragma once

#include "headers/level_path.h"
#include "headers/script_map_cache.h"
#include "headers/script_safe_spot.h"
#include <algorithm>
#include <chrono>
#include <cstring>
#include <new>

namespace ScriptMap {

struct SafeSpotContext {
    uint64_t gameId = 0, revision = 0;
    uint32_t playerId = 0, frame = 0;
    int area = 0;
};

struct SafeSpotProvenance {
    SafeSpotContext context;
    Pathing::Point anchor;
};

inline std::shared_ptr<const Pathing::Grid> WarmSafeSpotGrid(const std::shared_ptr<const GridSnapshot>& slot,
    const SafeSpotContext& context) {
    if (!slot || !slot->grid || slot->exact || slot->revision != context.revision ||
        slot->levels.size() != 1 || slot->levels.front() != context.area) return {};
    return {slot,slot->grid.get()};
}

inline void PushSafeSpotProvenance(lua_State* L, const SafeSpotProvenance& capture) {
    Script::SetField(L,"game_id",double(capture.context.gameId));
    Script::SetField(L,"player_id",capture.context.playerId);
    Script::SetField(L,"capture_frame",capture.context.frame);
    Script::SetField(L,"area",capture.context.area);
    Script::SetField(L,"anchor_x",capture.anchor.x);
    Script::SetField(L,"anchor_y",capture.anchor.y);
}

// Source supplies client identity and synchronous capture. The fixture uses the
// same Lua methods and slot rules with a synthetic source. Jobs keep no Source.
template<class Source, class Clock = std::chrono::steady_clock>
struct SafeSpotJobs {
    static int Begin(lua_State* L) {
        const auto began = Clock::now();
        CheckStack(L);
        const auto input = ReadSafeSpotInput(L,true);
        if (active) return Unavailable(L,"busy");
        auto* handle = new (lua_newuserdata(L,sizeof(Handle))) Handle{};
        handle->identity = reinterpret_cast<uintptr_t>(handle);
        luaL_getmetatable(L,Metatable);
        lua_setmetatable(L,-2);
        // Lua allocation may have collected or started another job.
        if (active) return Unavailable(L,"busy");

        double prepareMs = 0;
        {
            SafeSpotProvenance capture{};
            auto options = MakeSafeSpotOptions(input);
            auto grid = Source::Capture(capture,options);
            if (grid) {
                const auto prepare = Clock::now();
                handle->job = new Job(capture,std::move(grid),input,options);
                active = handle->job;
                prepareMs = Elapsed(prepare);
            }
        }
        if (!handle->job) return Unavailable(L,"grid_cold");
        lua_pushnumber(L,Elapsed(began));
        lua_pushnumber(L,prepareMs);
        return 3;
    }

    static int Step(lua_State* L) {
        const auto began = Clock::now();
        CheckStack(L);
        const int budget = Script::ArgInt(L,2);
        if (budget < 0 || budget > 65536) throw Script::Error("safe spot max_work must be 0..65536");
        const bool timed = !lua_isnoneornil(L,3);
        const double maxMs = timed ? Script::ArgNumber(L,3) : 0;
        if (timed && !(maxMs >= 0 && maxMs <= 16)) throw Script::Error("safe spot max_ms must be finite and 0..16");
        const char* status;
        size_t used = 0;
        {
            auto* job = RequireHandle(L).job;
            uint32_t frame = 0;
            status = Problem(job,&frame);
            if (!status) {
                if (budget && !job->search.Done() && (!timed || (maxMs > 0 && Elapsed(began) < maxMs)) &&
                    gate.Take(job->capture.context.gameId,frame)) {
                    try {
                        const size_t limit = size_t(budget);
                        if (!timed) used = job->search.Step(limit);
                        else {
                            do {
                                used += job->search.Step(std::min<size_t>(256,limit-used));
                                if (Elapsed(began) >= maxMs) break;
                            } while (used < limit && !job->search.Done());
                        }
                    } catch (...) { job->failed = true; throw; }
                }
                status = job->search.Done() ? "complete" : "running";
            }
        }
        const double elapsed = Elapsed(began);
        lua_pushstring(L,status);
        lua_pushinteger(L,int(used));
        lua_pushnumber(L,elapsed);
        return 3;
    }

    static int Result(lua_State* L) {
        const auto began = Clock::now();
        CheckStack(L);
        FrozenSafeSpot frozen;
        SafeSpotProvenance capture{};
        const char* reason;
        {
            auto* job = RequireHandle(L).job;
            reason = Problem(job);
            if (!reason && !job->search.Done()) reason = "running";
            if (!reason) {
                capture = job->capture;
                FreezeSafeSpot(job->search.Result(),capture.anchor,job->radius,job->risk,frozen);
            }
        }
        if (reason) return Unavailable(L,reason);
        const double prepareMs = Elapsed(began);
        const auto serialize = Clock::now();
        PushSafeSpot(L,frozen);
        PushSafeSpotProvenance(L,capture);
        const double serializeMs = Elapsed(serialize);
        // Table allocation may run a finalizer that closed the job or reset the map.
        reason = Problem(RequireHandle(L).job);
        if (reason) {
            lua_pop(L,1);
            return Unavailable(L,reason);
        }
        lua_pushnumber(L,prepareMs);
        lua_pushnumber(L,serializeMs);
        return 3;
    }

    static int EvaluateLeg(lua_State* L) {
        CheckStack(L);
        const auto input = ReadSafeSpotInput(L,true);
        if (!input.risk || input.clearance != 1) throw Script::Error("safe leg requires risk=true and clearance=1");
        if (input.occupied < 0) throw Script::Error("safe leg occupied radius must be nonnegative");
        const auto path = ReadSafeLegPath(L);
        FrozenSafeSpot frozen;
        SafeSpotProvenance capture{};
        double distance = 0, travelSeconds = 0;
        const char* reason;
        {
            auto options = MakeSafeSpotOptions(input);
            std::shared_ptr<const Pathing::Grid> grid;
            reason = Source::CaptureLeg(capture,options,grid);
            if (!reason) {
                Pathing::SafeLeg leg;
                using Status = Pathing::SafeLegStatus;
                switch (Pathing::EvaluateSafeLeg(*grid,capture.anchor,MakeSafeSpotThreats(input),options,
                    path.cells,path.count,leg)) {
                case Status::Legal:
                    FreezeSafeSpot(leg.spot,capture.anchor,int(Pathing::MaxSafeLegCells),true,frozen);
                    distance = leg.distance;
                    travelSeconds = leg.travelSeconds;
                    break;
                case Status::Unsupported: reason = "unsupported"; break;
                case Status::NotAdjacent: reason = "not_adjacent"; break;
                case Status::AnchorInPath: reason = "anchor_in_path"; break;
                case Status::Blocked: reason = "blocked"; break;
                case Status::Hazard: reason = "hazard"; break;
                case Status::RiskUnavailable: reason = "risk_unavailable"; break;
                }
            }
        }
        if (reason) return Unavailable(L,reason);
        PushSafeSpot(L,frozen,false);
        PushSafeSpotProvenance(L,capture);
        Script::SetField(L,"distance",distance);
        Script::SetField(L,"travel_seconds",travelSeconds);
        if (!Source::LegCurrent(capture)) {
            lua_pop(L,1);
            return Unavailable(L,"stale");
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
        lua_pushliteral(L,"padded tactical search job");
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

private:
    static constexpr const char* Metatable = "charon.map.safe_spot_job";

    struct Job {
        const SafeSpotProvenance capture;
        const int radius;
        const bool risk;
        Pathing::SafeSpotSearch search;
        bool stale = false, failed = false;

        Job(SafeSpotProvenance capture, std::shared_ptr<const Pathing::Grid> grid,
            const SafeSpotInput& input, const Pathing::SafeSpotOptions& options)
            : capture(capture), radius(input.radius), risk(input.risk),
              search(std::move(grid),capture.anchor,MakeSafeSpotThreats(input),options) {}
    };
    struct Handle {
        uintptr_t identity;
        Job* job;
    };

    inline static Job* active = nullptr;
    inline static LevelPathFrameGate gate;

    static double Elapsed(typename Clock::time_point start) {
        // Deterministic runs: only work limits cut a step short (WorkDeadline::IgnoreWallTime).
        if (WorkDeadline::IgnoreWallTime) return 0.0;
        return std::chrono::duration<double,std::milli>(Clock::now()-start).count();
    }

    static void CheckStack(lua_State* L) {
        if (!lua_checkstack(L,16)) throw Script::Error("safe spot job: insufficient Lua stack");
    }

    static Handle& RequireHandle(lua_State* L) {
        if (lua_type(L,1) != LUA_TUSERDATA || lua_objlen(L,1) != sizeof(Handle) || !lua_getmetatable(L,1))
            throw Script::Error("expected safe spot job");
        luaL_getmetatable(L,Metatable);
        const bool matches = lua_rawequal(L,-1,-2) != 0;
        lua_pop(L,2);
        void* memory = lua_touserdata(L,1);
        uintptr_t identity = 0;
        std::memcpy(&identity,memory,sizeof(identity));
        if (!matches || identity != reinterpret_cast<uintptr_t>(memory)) throw Script::Error("invalid safe spot job");
        return *static_cast<Handle*>(memory);
    }

    static const char* Problem(Job* job, uint32_t* frame = nullptr) {
        if (!job) return "closed";
        if (job->stale) return "stale";
        const SafeSpotContext& saved = job->capture.context;
        const auto live = Source::Current(saved);
        if (!live.gameId || live.gameId != saved.gameId || live.playerId != saved.playerId ||
            live.area != saved.area || live.revision != saved.revision) {
            job->stale = true;
            return "stale";
        }
        if (frame) *frame = live.frame;
        return job->failed ? "failed" : nullptr;
    }

    static int Unavailable(lua_State* L, const char* reason) {
        lua_pushnil(L);
        lua_pushstring(L,reason);
        return 2;
    }
};

} // namespace ScriptMap
