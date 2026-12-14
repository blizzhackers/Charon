#pragma once

#include "script_game.h"
#include "script_host.h"
#include <algorithm>
#include <cmath>
#include <cstring>
#include <new>
#include <type_traits>

namespace Game {

constexpr uint32_t MissileScanTraceCapacity = 256;
constexpr int MissileScanRoomLimit = 32, MissileScanUnitLimit = 16;
constexpr uint64_t MissileScanMaxSequence = 9007199254740991ULL; // exact Lua number

enum class MissileScanProof : uint8_t { Unknown, No, Yes };

struct MissileScanActor {
    uint32_t type, id, mode, flags;
    bool present;
};

struct MissileScanEvent {
    uint32_t frame, missileId, missileMode, missileX, missileY, playerX, playerY, playerCollisionFlag;
    int32_t cellX, cellY, cellIndex, cellCount, width, pathWidth, playerPattern;
    uint16_t collisionResult;
    MissileScanActor player, returned;
    bool captured, missilePath, playerPath, scanRoom;
    int32_t scanRoomX, scanRoomY, playerRoomIndex;
    MissileScanProof playerRoomInScanList, playerLinkedInPathRoom;
};
static_assert(alignof(MissileScanEvent) <= 4 && std::is_trivially_destructible_v<MissileScanEvent>,
    "scanner thunk uses a 4-byte-aligned stack record");
static_assert(offsetof(DynamicPath, room) == 0x1C && offsetof(DynamicPath, owner) == 0x30 &&
    offsetof(DynamicPath, unitSize) == 0x44 && offsetof(DynamicPath, collisionPattern) == 0x48 &&
    offsetof(DynamicPath, collisionFlag) == 0x4C && offsetof(DynamicPath, collisionResult) == 0x54 &&
    offsetof(Unit, roomNext) == 0xE8, "client paths and Room1 unit chain used by the scan trace");

inline MissileScanActor FreezeMissileScanActor(const Unit* unit) noexcept {
    return unit ? MissileScanActor{unit->type,unit->guid,unit->mode,unit->flags,true} : MissileScanActor{};
}

// 0x464820 returns one for the dead flag, player modes 0/17 or monster
// modes 0/12. The caller tests nonnull at 0x4D32F2 and zero at 0x4D32FD.
inline bool MissileScanResolverWouldFollow(const MissileScanActor& actor) noexcept {
    return actor.present && !(actor.flags & 0x10000) &&
        (actor.type != UnitType::Player || (actor.mode != 0 && actor.mode != 17)) &&
        (actor.type != UnitType::Monster || (actor.mode != 0 && actor.mode != 12));
}

inline void FreezeMissileScan(MissileScanEvent& event, const Unit& missile, const Unit* player,
    const Room1* anchor, uint32_t frame, int index, int count, int x, int y, int width) noexcept {
    event = {};
    event.captured = true;
    event.frame = frame;
    event.missileId = missile.guid;
    event.missileMode = missile.mode;
    event.cellIndex = index;
    event.cellCount = count;
    event.cellX = x;
    event.cellY = y;
    event.width = width;
    const auto* missilePath = static_cast<const DynamicPath*>(missile.path);
    if (missilePath && missilePath->owner == &missile) {
        event.missilePath = true;
        event.missileX = missilePath->x;
        event.missileY = missilePath->y;
        event.pathWidth = missilePath->unitSize;
        event.collisionResult = missilePath->collisionResult;
    }
    if (anchor) {
        event.scanRoom = true;
        event.scanRoomX = anchor->x;
        event.scanRoomY = anchor->y;
    }
    if (!player || player->type != UnitType::Player) return;
    event.player = FreezeMissileScanActor(player);
    const auto* path = static_cast<const DynamicPath*>(player->path);
    if (!path || path->owner != player) return;
    event.playerPath = true;
    event.playerX = path->x;
    event.playerY = path->y;
    event.playerPattern = path->collisionPattern;
    event.playerCollisionFlag = path->collisionFlag;
    const Room1* playerRoom = path->room;
    if (!anchor || !playerRoom || width < 1 || width > 3 || anchor->nearCount < 0 ||
        (anchor->nearCount && !anchor->nearRooms)) return;

    // 0x619790 returns the anchor's ordered nearRooms array as-is. Inspect
    // just the player's path room, without claiming other rooms were visited.
    const int inspected = (std::min)(anchor->nearCount,MissileScanRoomLimit);
    for (int i = 0; i < inspected; ++i) {
        if (anchor->nearRooms[i] != playerRoom) continue;
        event.playerRoomIndex = i;
        event.playerRoomInScanList = MissileScanProof::Yes;
        const Unit* linked = playerRoom->firstUnit;
        for (int j = 0; linked && j < MissileScanUnitLimit; ++j, linked = linked->roomNext) {
            if (linked == player) {
                event.playerLinkedInPathRoom = MissileScanProof::Yes;
                return;
            }
        }
        if (!linked) event.playerLinkedInPathRoom = MissileScanProof::No;
        return;
    }
    if (inspected == anchor->nearCount) event.playerRoomInScanList = MissileScanProof::No;
}

struct MissileScanScope {
    uint64_t session, game, start;
};

struct MissileScanBatch {
    MissileScanEvent rows[MissileScanTraceCapacity];
    MissileScanScope scope;
    uint64_t cursor, latest, lost;
    uint32_t count;
};

class MissileScanRing {
public:
    MissileScanScope Scope() const noexcept { return scope; }
    bool CanOpen() const noexcept { return !scope.session && sessions < MissileScanMaxSequence; }
    MissileScanScope Open(uint64_t game) noexcept {
        if (game && CanOpen()) scope = {++sessions,game,latest};
        return scope;
    }
    void Close() noexcept { scope = {}; }
    void Append(const MissileScanEvent& event) noexcept {
        if (!scope.session || !event.captured || latest == MissileScanMaxSequence) return;
        rows[latest++ % MissileScanTraceCapacity] = event;
    }
    bool Read(uint64_t after, uint32_t limit, MissileScanBatch& out) const noexcept {
        if (!scope.session || after < scope.start || after > latest || limit > MissileScanTraceCapacity) return false;
        const uint64_t oldest = latest - (std::min)(latest - scope.start, uint64_t(MissileScanTraceCapacity));
        const uint64_t first = (std::max)(after,oldest);
        out.scope = scope;
        out.lost = first - after;
        out.latest = latest;
        out.count = uint32_t((std::min)(latest - first,uint64_t(limit)));
        out.cursor = first + out.count;
        for (uint32_t i = 0; i < out.count; ++i) out.rows[i] = rows[(first + i) % MissileScanTraceCapacity];
        return true;
    }

private:
    MissileScanEvent rows[MissileScanTraceCapacity];
    uint64_t latest = 0, sessions = 0;
    MissileScanScope scope{};
};

inline int PushMissileScanBatch(lua_State* L, const MissileScanBatch& batch) {
    lua_createtable(L,int(batch.count),0);
    for (uint32_t i = 0; i < batch.count; ++i) {
        const auto& row = batch.rows[i];
        lua_createtable(L,0,29);
        Script::SetField(L,"sequence",double(batch.cursor - batch.count + i + 1));
        Script::SetField(L,"game",double(batch.scope.game));
        Script::SetField(L,"session",double(batch.scope.session));
        Script::SetField(L,"frame",row.frame);
        Script::SetField(L,"missile",row.missileId);
        Script::SetField(L,"missile_mode",row.missileMode);
        Script::SetField(L,"cell_x",row.cellX);
        Script::SetField(L,"cell_y",row.cellY);
        Script::SetField(L,"cell_index",row.cellIndex);
        Script::SetField(L,"cell_count",row.cellCount);
        Script::SetField(L,"width",row.width);
        if (row.missilePath) {
            Script::SetField(L,"missile_x",row.missileX / 65536.0);
            Script::SetField(L,"missile_y",row.missileY / 65536.0);
            Script::SetField(L,"path_width",row.pathWidth);
            Script::SetField(L,"collision_flags",int(row.collisionResult));
        }
        if (row.scanRoom) {
            Script::SetField(L,"scan_room_x",row.scanRoomX);
            Script::SetField(L,"scan_room_y",row.scanRoomY);
        }
        if (row.player.present) {
            Script::SetField(L,"player",row.player.id);
            Script::SetField(L,"player_mode",row.player.mode);
            Script::SetField(L,"player_flags",row.player.flags);
        }
        if (row.playerPath) {
            Script::SetField(L,"player_x",row.playerX / 65536.0);
            Script::SetField(L,"player_y",row.playerY / 65536.0);
            Script::SetField(L,"player_collision_pattern",row.playerPattern);
            Script::SetField(L,"player_collision_flag",row.playerCollisionFlag);
        }
        if (row.playerRoomInScanList != MissileScanProof::Unknown) {
            const bool found = row.playerRoomInScanList == MissileScanProof::Yes;
            Script::SetField(L,"player_path_room_in_scan_list",found);
            if (found) Script::SetField(L,"player_path_room_index",row.playerRoomIndex);
        }
        if (row.playerLinkedInPathRoom != MissileScanProof::Unknown)
            Script::SetField(L,"player_linked_in_path_room",row.playerLinkedInPathRoom == MissileScanProof::Yes);
        if (row.returned.present) {
            Script::SetField(L,"target_type",row.returned.type);
            Script::SetField(L,"target_id",row.returned.id);
            Script::SetField(L,"target_mode",row.returned.mode);
            Script::SetField(L,"target_flags",row.returned.flags);
        }
        Script::SetField(L,"resolver_would_follow",MissileScanResolverWouldFollow(row.returned));
        lua_rawseti(L,-2,int(i)+1);
    }
    lua_pushnumber(L,double(batch.cursor));
    lua_pushnumber(L,double(batch.latest));
    lua_pushnumber(L,double(batch.lost));
    return 4;
}

// Source owns the single client patch and supplies game identity. The
// standalone host uses these exact Lua methods with a synthetic source.
template<class Source>
struct MissileScanTrace {
    inline static MissileScanRing ring;

    static int Begin(lua_State* L) {
        if (lua_gettop(L) != 0) throw Script::Error("missile scan trace takes no arguments");
        if (ring.Scope().session) return Unavailable(L,"busy");
        auto* handle = new (lua_newuserdata(L,sizeof(Handle))) Handle{};
        handle->identity = reinterpret_cast<uintptr_t>(handle);
        luaL_getmetatable(L,Metatable);
        lua_setmetatable(L,-2);
        // Arm only after allocating and rooting the Lua owner.
        if (ring.Scope().session) return Unavailable(L,"busy");
        const uint64_t game = Source::CurrentGame();
        if (!game) return Unavailable(L,"not_in_game");
        if (!ring.CanOpen()) return Unavailable(L,"session_limit");
        if (!Source::Install()) return Unavailable(L,"unexpected_scanner_slot");
        handle->scope = ring.Open(game);
        return 1;
    }

    static int Read(lua_State* L) {
        if (lua_gettop(L) > 3) throw Script::Error("missile scan read takes cursor and limit");
        const bool defaultAfter = lua_isnoneornil(L,2);
        const double after = defaultAfter ? 0 : Script::ArgNumber(L,2);
        const int limit = Script::OptInt(L,3,MissileScanTraceCapacity);
        if (!(after >= 0 && after <= double(MissileScanMaxSequence)) || std::floor(after) != after)
            throw Script::Error("missile scan cursor must be a nonnegative exact integer");
        if (limit < 0 || uint32_t(limit) > MissileScanTraceCapacity)
            throw Script::Error("missile scan limit must be 0..256");
        const auto scope = Require(L).scope;
        if (!scope.session || scope.session != ring.Scope().session) return Unavailable(L,"closed");
        if (scope.game != Source::CurrentGame()) {
            Stop();
            return Unavailable(L,"stale");
        }
        // Freeze the whole batch before Lua allocation, including if GC closes
        // or reopens the trace during serialization.
        MissileScanBatch batch;
        if (!ring.Read(defaultAfter ? scope.start : uint64_t(after),uint32_t(limit),batch))
            throw Script::Error("missile scan cursor outside this session");
        return PushMissileScanBatch(L,batch);
    }

    static void Stop() {
        if (!ring.Scope().session) return;
        ring.Close();
        Source::Uninstall();
    }

    static int Close(lua_State* L) {
        if (lua_gettop(L) != 1) throw Script::Error("missile scan close takes no arguments");
        auto& handle = Require(L);
        if (handle.scope.session == ring.Scope().session) Stop();
        handle.scope = {};
        return 0;
    }

    static void Register(lua_State* L) {
        luaL_newmetatable(L,Metatable);
        lua_pushliteral(L,"class-195 scan trace");
        lua_setfield(L,-2,"__metatable");
        lua_pushcfunction(L,Script::Bind<Close>);
        lua_setfield(L,-2,"__gc");
        static const luaL_Reg methods[] = {
            { "read", Script::Bind<Read> },
            { "close", Script::Bind<Close> },
            { nullptr, nullptr },
        };
        lua_newtable(L);
        luaL_setfuncs(L,methods,0);
        lua_setfield(L,-2,"__index");
        lua_pop(L,1);
    }

private:
    static constexpr const char* Metatable = "charon.game.missile_scan_trace";
    struct Handle { uintptr_t identity; MissileScanScope scope; };

    static Handle& Require(lua_State* L) {
        if (lua_type(L,1) != LUA_TUSERDATA || lua_objlen(L,1) != sizeof(Handle) || !lua_getmetatable(L,1))
            throw Script::Error("invalid missile scan trace");
        luaL_getmetatable(L,Metatable);
        const bool matches = lua_rawequal(L,-1,-2) != 0;
        lua_pop(L,2);
        void* memory = lua_touserdata(L,1);
        uintptr_t identity;
        std::memcpy(&identity,memory,sizeof(identity));
        if (!matches || identity != reinterpret_cast<uintptr_t>(memory))
            throw Script::Error("invalid missile scan trace");
        return *static_cast<Handle*>(memory);
    }

    static int Unavailable(lua_State* L, const char* reason) {
        lua_pushnil(L);
        lua_pushstring(L,reason);
        return 2;
    }
};

} // namespace Game
