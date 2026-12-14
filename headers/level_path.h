// Shared synchronous/async point and level routes, with no live game reads.
#pragma once
#include "pathfinding.h"
#include "script_host.h"
#include "work_deadline.h"
#include <algorithm>
#include <array>
#include <cmath>
#include <cstring>
#include <new>
#include <optional>
#include <stdexcept>
#include <string>
#include <utility>

namespace ScriptMap {

inline Pathing::Point LevelPathHint(int x, int y, int width, int height) {
    return {x + width / 2, y + height / 2};
}

inline bool InsideLevel(const Pathing::Grid& grid, int level, int x, int y) {
    for (int dy = -3; dy <= 3; ++dy)
        for (int dx = -3; dx <= 3; ++dx)
            if (grid.LevelAt(x + dx, y + dy) != level) return false;
    return true;
}

struct LevelPathAnchor {
    uint64_t gameId, revision;
    uint32_t playerId;
    int area;
    Pathing::Point start;
    bool SameContext(const LevelPathAnchor& other) const {
        return gameId == other.gameId && revision == other.revision && playerId == other.playerId &&
            area == other.area;
    }
    bool operator==(const LevelPathAnchor& other) const { return SameContext(other) && start == other.start; }
};

// While a route is being built its cells are not available yet. Bound movement
// now and require an exact match on the finished path before publishing it.
constexpr int MaxFollowSteps = 64;
inline bool CheckLevelPathAnchor(const LevelPathAnchor& captured, const LevelPathAnchor& current, bool& stale,
    int followSteps = 0) {
    stale = stale || followSteps < 0 || followSteps > MaxFollowSteps ||
        !captured.SameContext(current) ||
        std::abs(int64_t(current.start.x) - captured.start.x) > followSteps ||
        std::abs(int64_t(current.start.y) - captured.start.y) > followSteps;
    return !stale;
}

inline std::optional<size_t> LevelPathSuffix(const std::vector<Pathing::Point>& cells, Pathing::Point start,
    int followSteps) {
    if (followSteps < 0 || followSteps > MaxFollowSteps) return std::nullopt;
    for (size_t i = 0; i < cells.size() && i <= size_t(followSteps); ++i)
        if (cells[i] == start) return i;
    return std::nullopt;
}

struct LevelPathFrameGate {
    uint64_t gameId = 0;
    uint32_t frame = 0;
    bool Take(uint64_t game, uint32_t current, size_t work = 1, WorkDeadline::Token deadline = {}) {
        if (!work || (gameId == game && frame == current) || deadline.Expired()) return false;
        gameId = game;
        frame = current;
        return true;
    }
};

// Preserve the existing avoid acceptance and heap-pop policies.
constexpr size_t RouteExpansions = 2000000;
constexpr size_t DetourExpansions = 150000;
inline bool WorthDetour(size_t detour, size_t direct) { return detour <= direct * 2 + 60; }

inline bool MarginDeparture(const Pathing::Grid& padded, Pathing::Point start, Pathing::Grid& opened) {
    // A stair landing covered by inflation can still depart into the margin-safe route.
    if (padded.Passable(start.x, start.y)) return false;
    opened = padded;
    return Pathing::OpenMovementStart(opened, start);
}

struct LevelPathOptions {
    int spacing, count = 0;
    std::array<Pathing::Zone, 64> zones;
    const int* levels = nullptr; // Lua-rooted scratch, if explicitly supplied for a point route
    size_t levelCount = 0;
    int avoidCount = 0; // supplied rows, including zero-radius entries filtered below
    int avoidCost = 0; // optional movement cost multiplier inside the union of zones
    bool reuseGoal = false;
    int followSteps = 0;
    // Who asked (`owner`, at most 31 characters): only one route job is open at a time,
    // and whoever finds the slot taken can name the holder (map.route_job_holder).
    std::array<char, 32> owner{};
};

constexpr int PointSnapRadius = 6;

inline Pathing::Point ReadPathPoint(lua_State* L) {
    const auto coordinate = [L](int index) {
        const double cell = std::floor(Script::ArgNumber(L,index));
        if (!std::isfinite(cell) || cell < double(INT32_MIN)+PointSnapRadius ||
            cell > double(INT32_MAX)-PointSnapRadius)
            throw Script::Error("path point is outside coordinate bounds");
        return int(cell);
    };
    return {coordinate(1),coordinate(2)};
}

inline void ReadZoneExposure(lua_State* L, Pathing::Zone& zone) {
    Script::RawField(L, -1, "exposure");
    if (!lua_isnil(L, -1)) {
        zone.exposure = Script::ArgNumber(L, -1);
        if (!(zone.exposure > 0 && zone.exposure <= 25.5))
            throw Script::Error("path zone exposure must be positive and at most 25.5");
    }
    lua_pop(L, 1);
}

inline void ReadLevelPathAvoid(lua_State* L, LevelPathOptions& options) {
    if (lua_type(L, -1) != LUA_TTABLE) throw Script::Error("level path avoid must be a dense array");
    const int table = lua_gettop(L);
    int count = 0;
    lua_pushnil(L);
    while (lua_next(L, table)) {
        const int index = Script::ArgInt(L, -2);
        if (index < 1 || index > int(options.zones.size()) || ++count > int(options.zones.size()))
            throw Script::Error("level path avoid supports at most 64 entries");
        lua_pop(L, 1);
    }
    options.avoidCount = count;
    for (int i = 1; i <= count; ++i) {
        lua_rawgeti(L, table, i);
        if (lua_type(L, -1) != LUA_TTABLE) throw Script::Error("level path avoid requires dense zone entries");
        Pathing::Zone zone;
        Script::RawField(L, -1, "x"); zone.x = Script::ArgNumber(L, -1); lua_pop(L, 1);
        Script::RawField(L, -1, "y"); zone.y = Script::ArgNumber(L, -1); lua_pop(L, 1);
        Script::RawField(L, -1, "radius"); zone.radius = Script::ArgNumber(L, -1); lua_pop(L, 1);
        ReadZoneExposure(L, zone);
        // BlockZones rounds centers down and iterates through radius <=40.
        for (double point : {zone.x, zone.y})
            if (!std::isfinite(point) || point < double(INT32_MIN)+40 || point >= double(INT32_MAX)-40)
                throw Script::Error("level path avoid center is outside coordinate bounds");
        if (!std::isfinite(zone.radius) || zone.radius < 0) throw Script::Error("level path avoid radius must be finite and nonnegative");
        zone.radius = (std::min)(40.0, zone.radius);
        if (zone.radius > 0) options.zones[options.count++] = zone;
        lua_pop(L, 1);
    }
}

enum class RouteOptionsKind { Level, Point, AsyncPoint, AsyncLevel };

inline int ReadAvoidCost(lua_State* L) {
    const int cost = Script::ArgInt(L,-1);
    if (cost < 2) throw Script::Error("avoid_cost must be an integer of at least 2");
    return cost;
}

inline LevelPathOptions ReadLevelPathOptions(lua_State* L, int fallback, RouteOptionsKind kind = RouteOptionsKind::Level) {
    LevelPathOptions options{fallback, 0, {}};
    const bool point = kind == RouteOptionsKind::Point || kind == RouteOptionsKind::AsyncPoint;
    const int index = point ? 3 : 2;
    if (lua_isnoneornil(L,index)) return options;
    if (lua_type(L,index) != LUA_TTABLE) throw Script::Error("path options must be a table");
    lua_pushnil(L);
    while (lua_next(L,index)) {
        size_t length = 0;
        const char* key = lua_type(L, -2) == LUA_TSTRING ? lua_tolstring(L, -2, &length) : nullptr;
        if (key && length == 4 && std::memcmp(key, "step", 4) == 0) {
            options.spacing = Script::ArgInt(L, -1);
            if (options.spacing < 2) throw Script::Error("path step must be at least 2");
        } else if (key && length == 5 && std::memcmp(key, "avoid", 5) == 0) ReadLevelPathAvoid(L, options);
        else if (key && length == 10 && std::memcmp(key,"avoid_cost",10) == 0) options.avoidCost = ReadAvoidCost(L);
        else if (kind == RouteOptionsKind::AsyncPoint && key && length == 10 && std::memcmp(key,"reuse_goal",10) == 0)
            options.reuseGoal = Script::ArgBool(L,-1);
        else if ((kind == RouteOptionsKind::AsyncPoint || kind == RouteOptionsKind::AsyncLevel)
            && key && length == 12 && std::memcmp(key,"follow_steps",12) == 0) {
            options.followSteps = Script::ArgInt(L,-1);
            if (options.followSteps < 0 || options.followSteps > MaxFollowSteps)
                throw Script::Error("path follow_steps must be in 0..64");
        }
        else if (key && length == 5 && std::memcmp(key,"owner",5) == 0) {
            const std::string owner = Script::ArgString(L,-1);
            if (owner.size() >= options.owner.size()) throw Script::Error("path owner is longer than 31 characters");
            std::memcpy(options.owner.data(),owner.c_str(),owner.size()+1);
        }
        else if (!(point && key && length == 6 && std::memcmp(key,"levels",6) == 0))
            throw Script::Error("unknown path option");
        lua_pop(L, 1);
    }
    if (point) {
        Script::RawField(L,index,"levels");
        if (lua_isnil(L,-1)) lua_pop(L,1);
        else {
            if (lua_type(L,-1) != LUA_TTABLE) throw Script::Error("path levels must be a dense array");
            const int table = lua_gettop(L);
            const size_t length = lua_objlen(L,table);
            size_t entries = 0;
            lua_pushnil(L);
            while (lua_next(L,table)) {
                const int key = Script::ArgInt(L,-2);
                if (key < 1 || size_t(key) > length) throw Script::Error("path levels must be a dense array");
                ++entries;
                lua_pop(L,1);
            }
            if (entries != length || length > SIZE_MAX/sizeof(int))
                throw Script::Error("path levels must be a dense array");
            auto* ids = static_cast<int*>(lua_newuserdata(L,length*sizeof(int)));
            for (size_t i = 0; i < length; ++i) {
                lua_rawgeti(L,table,int(i+1));
                new (ids+i) int(Script::ArgInt(L,-1));
                lua_pop(L,1);
            }
            options.levels = ids;
            options.levelCount = length;
        }
    }
    if (!options.avoidCost)
        for (int i = 0; i < options.count; ++i)
            if (options.zones[i].exposure) throw Script::Error("path zone exposure requires avoid_cost");
    return options;
}

inline void RejectSyncGoalReuse(lua_State* L, int optionsIndex) {
    if (lua_type(L,optionsIndex) != LUA_TTABLE) return;
    Script::RawField(L,optionsIndex,"reuse_goal");
    const bool present = !lua_isnil(L,-1);
    lua_pop(L,1);
    if (present) throw Script::Error("reuse_goal is only supported by map.begin_path");
}

constexpr int MaxLevelPathWork = 65536;

inline int ReadLevelPathWork(lua_State* L) {
    const int work = Script::OptInt(L, 2, 256);
    // A unit is about 0.7 us in the unoptimized DLL (live seed-1007 Act I trip searches,
    // 2026-11-22); the wall allowance, not this cap, bounds a live frame.
    if (work < 0 || work > MaxLevelPathWork) throw Script::Error("level path max_work must be 0..65536");
    return work;
}

inline double ReadLevelPathMaxMs(lua_State* L) {
    if (lua_isnoneornil(L,3)) return -1;
    const double maxMs = Script::ArgNumber(L,3);
    if (!(maxMs >= 0 && maxMs <= 16)) throw Script::Error("level path max_ms must be finite and 0..16");
    return maxMs;
}

template<class Advance, class Pending>
size_t AdvanceLevelPathWork(size_t work, size_t quantum, WorkDeadline::Token deadline,
    Advance advance, Pending pending) {
    // The frame gate checked the deadline before this phase was admitted.
    if (!deadline.expired) return advance(work);
    size_t used = 0;
    while (used < work) {
        const size_t charged = advance(std::min<size_t>(quantum,work-used));
        used += charged;
        if (deadline.Expired() || !charged || !pending()) break;
    }
    return used;
}

inline size_t AdvanceLevelPathMerge(Pathing::GridMerge& merge, const std::vector<const Pathing::Grid*>& grids,
    size_t work, WorkDeadline::Token deadline) {
    // A unit can initialize, copy, or pad up to 256 cells.
    return AdvanceLevelPathWork(work,8,deadline,
        [&](size_t chunk) { return merge.Step(grids,chunk); }, [&] { return !merge.Done(); });
}

enum class LevelRouteStatus { Running, Found, Exhausted, Limit, BlockedStart };
enum class LevelRoutePhase { Direct, Reverse, PrepareDirect, PrepareAvoid, Avoid, PrepareOpened, Opened, PrepareExact, Exact };

struct RouteGoal {
    Pathing::Point hint; // requested point, or heuristic for a destination level
    std::optional<int> level;
};

inline const char* LevelPathStatus(LevelRouteStatus status) {
    using Status = LevelRouteStatus;
    switch (status) {
    case Status::Running: return "running";
    case Status::Found: return "found";
    case Status::Exhausted: return "exhausted";
    case Status::Limit: return "limit";
    case Status::BlockedStart: return "blocked_start";
    }
    return "failed";
}

inline const char* LevelPathPhase(LevelRoutePhase phase) {
    using Phase = LevelRoutePhase;
    switch (phase) {
    case Phase::Direct: return "direct";
    case Phase::Reverse: return "reverse";
    case Phase::PrepareDirect: return "prepare_direct";
    case Phase::PrepareAvoid: return "prepare_avoid";
    case Phase::Avoid: return "avoid";
    case Phase::PrepareOpened: return "prepare_opened";
    case Phase::Opened: return "opened";
    case Phase::PrepareExact: return "prepare_exact";
    case Phase::Exact: return "exact";
    }
    return "unknown";
}

// One policy for point and level routes. Advance performs one setup or one search chunk.
// Only the caller can supply raw collision and a checked blocked-start admission.
class LevelRoute {
    using Phase = LevelRoutePhase;
    using Status = LevelRouteStatus;
    std::shared_ptr<const Pathing::Grid> padded, exact;
    std::shared_ptr<Pathing::ReversePathSearch> reverse; // exclusive active retarget loan from the cache
    std::unique_ptr<Pathing::Grid> patch;
    std::unique_ptr<Pathing::PathSearch> search; // destroyed before its borrowed grids
    Pathing::Point start;
    RouteGoal target;
    std::vector<Pathing::Zone> avoid;
    size_t cap, detourCap;
    int avoidCost;
    std::vector<Pathing::Point> cells;
    const Pathing::Grid *routeGrid = nullptr, *margin = nullptr;
    Phase phase = Phase::Direct;
    Status status = Status::Running;
    bool hitLimit = false, acceptedDetour = false, blockedStart = false, unwalkableTarget = false;

    bool StartSearch(const Pathing::Grid& grid, size_t maxPops, bool squeeze = false,
        const Pathing::Point* directEnd = nullptr, std::vector<uint8_t> exposure = {}) {
        Pathing::Point hint = target.hint;
        Pathing::GoalTest goal;
        if (target.level) {
            goal = [tiles = &grid, level = *target.level](int x, int y) { return InsideLevel(*tiles, level, x, y); };
        } else {
            // The avoid trial must compare ways to the original snapped goal.
            if (directEnd) hint = *directEnd;
            else if (!Pathing::NearestPassable(grid,target.hint,PointSnapRadius,hint)) return false;
            goal = [hint](int x, int y) { return x == hint.x && y == hint.y; };
        }
        if (squeeze) search = std::make_unique<Pathing::PathSearch>(grid, *padded, start, goal, hint, 12, maxPops);
        else if (directEnd && avoidCost)
            search = std::make_unique<Pathing::PathSearch>(grid, *patch, start, goal, hint, avoidCost, maxPops,
                std::move(exposure));
        else search = std::make_unique<Pathing::PathSearch>(grid, start, goal, hint, maxPops);
        return true;
    }

    void Found(const Pathing::Grid& grid, const Pathing::Grid* squeezeMargin = nullptr) {
        routeGrid = &grid;
        margin = squeezeMargin;
        status = Status::Found;
    }

    void Unavailable(Status reason) { status = hitLimit ? Status::Limit : reason; }

    void Settle(Pathing::PathSearchStatus outcome) {
        using SearchStatus = Pathing::PathSearchStatus;
        const bool found = outcome == SearchStatus::Found;
        hitLimit = hitLimit || outcome == SearchStatus::Limit;
        switch (phase) {
        case Phase::Direct:
            if (!found) { phase = Phase::PrepareExact; return; }
            cells = std::move(*search).Result();
            if (avoid.empty()) Found(*padded);
            else phase = Phase::PrepareAvoid;
            break;
        case Phase::Avoid:
            acceptedDetour = found && WorthDetour(search->Result().size(), cells.size());
            if (acceptedDetour) cells = std::move(*search).Result();
            if (acceptedDetour && avoidCost) {
                // A partial crossing still needs the mover's through-pack defense.
                acceptedDetour = std::all_of(cells.begin(),cells.end(),
                    [&](Pathing::Point p) { return patch->Passable(p.x,p.y); });
                Found(*padded,patch.get());
                break;
            }
            Found(acceptedDetour ? *patch : *padded);
            break;
        case Phase::Opened:
            if (!found) { phase = Phase::PrepareExact; return; }
            cells = std::move(*search).Result();
            Found(*patch);
            break;
        case Phase::Exact:
            if (!found) { Unavailable(Status::Exhausted); return; }
            cells = std::move(*search).Result();
            Found(patch ? *patch : *exact, padded.get());
            break;
        default: throw std::logic_error("cannot settle level path setup");
        }
    }

public:
    LevelRoute(std::shared_ptr<const Pathing::Grid> grid, Pathing::Point start, RouteGoal target,
        std::vector<Pathing::Zone> zones = {}, size_t maxPops = RouteExpansions, size_t maxDetourPops = DetourExpansions,
        std::shared_ptr<Pathing::ReversePathSearch> reusedSearch = {}, int avoidCost = 0)
        : padded(std::move(grid)), reverse(std::move(reusedSearch)), start(start), target(target), avoid(std::move(zones)),
          cap(maxPops), detourCap(maxDetourPops), avoidCost(avoidCost) {
        if (reverse) phase = Phase::Reverse;
        else if (!padded->Passable(start.x, start.y)) phase = Phase::PrepareOpened;
        else if (!StartSearch(*padded, cap)) phase = Phase::PrepareExact;
    }

    Status State() const { return status; }
    Phase NextPhase() const { return phase; }
    bool Detour() const { return acceptedDetour; }
    bool BlockedStart() const { return blockedStart; }
    bool UnwalkableTarget() const { return unwalkableTarget; }
    const Pathing::Grid& PaddedGrid() const { return *padded; }
    const std::vector<Pathing::Point>& Cells() const {
        if (!routeGrid) throw std::logic_error("level path has no selected route");
        return reverse ? reverse->Result() : cells;
    }
    const Pathing::Grid& ResultGrid() const {
        if (!routeGrid) throw std::logic_error("level path has no selected grid");
        return *routeGrid;
    }
    const Pathing::Grid* SqueezeMargin() const { return margin; }

    size_t Advance(size_t work) {
        if (!work || status != Status::Running) return 0;
        switch (phase) {
        case Phase::Reverse: {
            using SearchStatus = Pathing::PathSearchStatus;
            const uint64_t before = reverse->WorkDone();
            const auto outcome = reverse->Step(work);
            const size_t used = size_t(reverse->WorkDone() - before);
            if (outcome == SearchStatus::Found) {
                const auto& path = reverse->Result();
                if (path.empty() || !(path.front() == start)) throw std::logic_error("reverse route start changed");
                Found(*padded);
            } else if (outcome != SearchStatus::Running) {
                reverse.reset();
                // The lifetime reverse cap cannot stand in for the legacy per-route cap.
                phase = outcome == SearchStatus::Limit ? Phase::PrepareDirect : Phase::PrepareExact;
            }
            return used;
        }
        case Phase::PrepareDirect:
            phase = StartSearch(*padded,cap) ? Phase::Direct : Phase::PrepareExact;
            return 0;
        case Phase::PrepareAvoid: {
            search.reset();
            patch = std::make_unique<Pathing::Grid>(*padded);
            std::vector<uint8_t> exposure;
            if (Pathing::BlockZones(*patch, avoid, start, &cells.back(), !avoidCost, avoidCost ? &exposure : nullptr) &&
                StartSearch(avoidCost ? *padded : *patch, detourCap, false, &cells.back(), std::move(exposure))) {
                phase = Phase::Avoid;
            } else {
                patch.reset();
                Found(*padded);
            }
            return 0;
        }
        case Phase::PrepareOpened:
            patch = std::make_unique<Pathing::Grid>();
            if (MarginDeparture(*padded, start, *patch) && StartSearch(*patch, cap)) {
                phase = Phase::Opened;
            } else {
                patch.reset();
                phase = Phase::PrepareExact;
            }
            return 0;
        case Phase::PrepareExact:
            throw std::logic_error("level path requires an exact snapshot");
        default:
            const uint64_t before = search->WorkDone();
            const auto outcome = search->Step(work);
            const size_t used = size_t(search->WorkDone() - before);
            if (outcome != Pathing::PathSearchStatus::Running) Settle(outcome);
            return used;
        }
    }

    size_t AdvanceWithin(size_t work, WorkDeadline::Token deadline) {
        const auto entered = phase;
        return AdvanceLevelPathWork(work,256,deadline,
            [&](size_t chunk) { return Advance(chunk); }, [&] { return status == Status::Running && phase == entered; });
    }

    // Called on its own advancement, only after identity/revision validation.
    // Returns whether an exact departure patch was opened.
    bool PrepareExact(std::shared_ptr<const Pathing::Grid> grid, bool mayOpenStart) {
        if (phase != Phase::PrepareExact || status != Status::Running) throw std::logic_error("unexpected exact snapshot");
        search.reset();
        patch.reset();
        exact = std::move(grid);
        const bool needsPatch = !exact->Passable(start.x, start.y);
        if (needsPatch) {
            if (mayOpenStart) {
                patch = std::make_unique<Pathing::Grid>(*exact);
                if (!Pathing::OpenMovementStart(*patch, start)) patch.reset();
            }
            if (!patch) {
                blockedStart = true;
                Unavailable(Status::BlockedStart);
                return false;
            }
        }
        if (StartSearch(patch ? *patch : *exact, cap, true)) phase = Phase::Exact;
        else {
            unwalkableTarget = true;
            Unavailable(Status::Exhausted);
        }
        return needsPatch;
    }
};

struct RouteValues {
    int count, length;
    double distance;
    Pathing::Point first, last;
};

// Raw path and waypoint array include the start. Lua lists only the steps.
inline RouteValues DescribeRoute(const std::vector<Pathing::Point>& waypoints, size_t cells) {
    return {int(waypoints.size()), int(cells), Pathing::PathLength(waypoints), waypoints.front(), waypoints.back()};
}

inline std::vector<Pathing::Point> SimplifyLevelRoute(const Pathing::Grid& grid,
    const std::vector<Pathing::Point>& cells, int spacing, const Pathing::Grid* margin) {
    return margin ? Pathing::SimplifySqueezing(grid, *margin, cells, spacing) : Pathing::Simplify(grid, cells, spacing);
}

// Capture into Lua-rooted scratch with no Lua calls while native owners are live.
inline RouteValues FreezeLevelRoute(const Pathing::Grid& grid, const std::vector<Pathing::Point>& cells,
    int spacing, Pathing::Point* points, size_t capacity, const Pathing::Grid* margin = nullptr, size_t offset = 0) {
    if (offset >= cells.size()) throw Script::Error("invalid level path start");
    // Re-simplify the suffix with the same collision and margin rules. Cutting
    // the old waypoint list could put a wall across the first segment.
    const auto waypoints = offset ? SimplifyLevelRoute(grid,
        std::vector<Pathing::Point>(cells.begin() + offset, cells.end()), spacing, margin)
        : SimplifyLevelRoute(grid, cells, spacing, margin);
    if (waypoints.empty() || waypoints.size() > capacity) throw Script::Error("invalid level path result size");
    for (size_t i = 0; i < waypoints.size(); ++i) new (points+i) Pathing::Point(waypoints[i]);
    return DescribeRoute(waypoints, cells.size() - offset);
}

inline int PushRoute(lua_State* L, const RouteValues& route, const Pathing::Point* points) {
    lua_createtable(L, route.count, 0);
    for (int i = 1; i < route.count; ++i) {
        lua_createtable(L, 0, 2);
        Script::SetField(L, "x", points[i].x);
        Script::SetField(L, "y", points[i].y);
        lua_rawseti(L, -2, i);
    }
    Script::SetField(L, "length", route.length);
    Script::SetField(L, "distance", route.distance);
    Script::SetField(L, "start_x", route.first.x);
    Script::SetField(L, "start_y", route.first.y);
    Script::SetField(L, "end_x", route.last.x);
    Script::SetField(L, "end_y", route.last.y);
    return 1;
}

}
