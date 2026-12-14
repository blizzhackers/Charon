#pragma once

#include "headers/script_game.h"
#include "headers/script_host.h"
#include "headers/path_kinematics.h"
#include <algorithm>
#include <cmath>

namespace Game::BoltArrivals {

// Class 56 and 9/16 subtile per pass were measured on player-owned
// Charged Bolt tracks. This is conditional on the present pace and on
// uninterrupted flight. Geometry alone never acknowledges a hit.
constexpr int ClassId = 56;
constexpr int MaxTargets = 16, MaxBolts = 24, MaxFrames = 16;

struct Target { int x, y, size; };
struct Request {
    int frames = 0, count = 0;
    Target targets[MaxTargets]{};
};
struct Arrival { uint32_t missile; int target, frame; };
struct Capture {
    uint64_t game = 0;
    uint32_t frame = 0, player = 0;
    int area = 0, seen = 0, count = 0, unsupported = 0;
    const char* reason = nullptr;
    Arrival rows[MaxBolts]{};
};

// Caller has restricted the scan to the local player's own class-56
// missiles. Read the suffix directly, without allocating or entering Lua.
inline const char* Follow(const Unit& unit, int32_t scale, const Request& request, Capture& out) {
    using namespace PathKinematics;
    const auto* path = static_cast<const DynamicPath*>(unit.path);
    const auto* data = static_cast<const MissileFrameData*>(unit.data);
    if (!path || !data || path->owner != &unit || path->pathType != 10) return "path";
    const auto* room = path->room ? path->room->room2 : nullptr;
    if (!room || !room->level || int(room->level->id) != out.area) return "area";
    if (path->pointIndex < 0 || path->pointIndex >= path->pointCount ||
        path->pointCount > int(sizeof(path->points) / sizeof(PathPoint))) return "points";
    // 0x4D330D..0x4D3341 can advance a local missile twice on its
    // first update. Start only after the countdown has already advanced.
    if (data->currentFrame <= 0 || data->totalFrames <= data->currentFrame) return "initial";
    if (path->targetToken || path->acceleration || !(path->flags & 0x20)) return "motion";
    int32_t q;
    if (path->velocity <= 0 || !ScaledVelocity(path->velocity, scale, q) || q != 36864 ||
        !ValidDirection(path->directionX, path->directionY)) return "pace";
    Cursor cursor{path->x,path->y,path->directionX,path->directionY,0};
    for (int step = 1; step <= request.frames && step <= data->currentFrame; ++step) {
        const int x = cursor.x >> 16, y = cursor.y >> 16;
        const auto status = AdvanceClear(cursor, path->points + path->pointIndex, path->pointCount - path->pointIndex, q);
        if (status == AdvanceResult::ArithmeticLimit) return "arithmetic";
        const int nx = cursor.x >> 16, ny = cursor.y >> 16;
        if (x != nx || y != ny) {
            for (int i = 0; i < request.count; ++i) {
                const auto& target = request.targets[i];
                const int dx = std::abs(target.x - nx), dy = std::abs(target.y - ny);
                if (dx > 1 || dy > 1 || (dx && dy && target.size == 2)) continue;
                out.rows[out.count++] = {unit.guid, i + 1, step};
                return nullptr;
            }
        }
        if (status == AdvanceResult::Ended) break;
    }
    return nullptr;
}

inline const char* Scan(Unit* const* buckets, int32_t scale, const Request& request, Capture& out) {
    int visited = 0;
    for (int i = 0; i < 128; ++i) {
        for (const Unit* u = buckets[i]; u; u = u->hashNext) {
            if (++visited > 512) return "busy";
            if (u->type != UnitType::Missile || u->classId != ClassId || !(u->flagsEx & 0x400)
                || u->ownerType != UnitType::Player || u->ownerGuid != out.player) continue;
            if (++out.seen > MaxBolts) return "busy";
            if (const char* reason = Follow(*u, scale, request, out)) {
                if (!out.reason) out.reason = reason;
                ++out.unsupported;
            }
        }
    }
    return nullptr;
}

template<class Reader>
int ReadAndPush(lua_State* L, Reader reader) {
    if (!lua_checkstack(L, 8)) throw Script::Error("bolt_arrivals: stack full");
    if (lua_type(L, 1) != LUA_TTABLE) throw Script::Error("bolt_arrivals: expected targets");
    Request request;
    request.frames = Script::ArgInt(L, 2);
    if (request.frames < 1 || request.frames > MaxFrames) throw Script::Error("bolt_arrivals: expected 1-16 updates");
    int highest = 0;
    lua_pushnil(L);
    while (lua_next(L, 1)) {
        const int index = Script::ArgInt(L, -2);
        if (index < 1 || index > MaxTargets || lua_type(L, -1) != LUA_TTABLE)
            throw Script::Error("bolt_arrivals: expected 1-16 target rows");
        highest = (std::max)(highest, index);
        ++request.count;
        auto& target = request.targets[index - 1];
        auto coordinate = [&](const char* key) {
            Script::RawField(L, lua_gettop(L), key);
            const double v = Script::ArgNumber(L, -1);
            if (!(v >= 0 && v < 65536)) throw Script::Error("bolt_arrivals: invalid coordinate");
            lua_pop(L, 1);
            return int(v);
        };
        target.x = coordinate("x");
        target.y = coordinate("y");
        Script::RawField(L, lua_gettop(L), "size_x");
        target.size = Script::ArgInt(L, -1);
        if (target.size != 2 && target.size != 3) throw Script::Error("bolt_arrivals: unsupported size");
        lua_pop(L, 2);
    }
    if (highest == 0 || highest != request.count) throw Script::Error("bolt_arrivals: expected a dense target list");
    Capture out;
    if (const char* reason = reader(request, out)) {
        lua_pushnil(L);
        lua_pushstring(L, reason);
        return 2;
    }
    lua_createtable(L, out.count, 7);
    Script::SetField(L, "game_id", double(out.game));
    Script::SetField(L, "frame", out.frame);
    Script::SetField(L, "player_id", out.player);
    Script::SetField(L, "area", out.area);
    Script::SetField(L, "seen", out.seen);
    Script::SetField(L, "unsupported", out.unsupported);
    if (out.reason) Script::SetField(L, "first_reason", out.reason);
    for (int i = 0; i < out.count; ++i) {
        const auto& row = out.rows[i];
        lua_createtable(L, 0, 3);
        Script::SetField(L, "id", row.missile);
        Script::SetField(L, "target", row.target);
        Script::SetField(L, "offset", row.frame);
        lua_rawseti(L, -2, i + 1);
    }
    return 1;
}

} // namespace Game::BoltArrivals
