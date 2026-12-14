/**
 * Lua `map` module: level layout, exits and path finding from client data.
 *
 * A level's rooms are generated on the client from the game seed. Rooms that
 * are not loaded around the player are activated to copy their collision,
 * presets and warps, and stay resident, as MapReveal's are: releasing them
 * propagates reference drops to neighbouring rooms that the game or MapReveal
 * still use, which frees rooms out from under them. Snapshots are cached per
 * level for the current act; paths are planned on the union of the requested
 * levels with a one-cell clearance margin.
 */
#define NOMINMAX
#include "headers/common.h"
#include "headers/pathfinding.h"
#include "headers/navigation_fields.h"
#include "headers/arrival_capture.h"
#include "headers/arrival_source.h"
#include "headers/arrival_retreat.h"
#include "headers/arrival_retreat_job.h"
#include "headers/arrival_projection.h"
#include "headers/level_path.h"
#include "headers/level_path_observation.h"
#include "headers/safe_spot_job.h"
#include "headers/script_explore_job.h"
#include "headers/script_collision.h"
#include "headers/script_detour_job.h"
#include "headers/script_map_cache.h"
#include "headers/script_map_exits.h"
#include "headers/script_missile_line.h"
#include "headers/remote.h"
#include "headers/script_game.h"
#include "headers/script_host.h"
#include <algorithm>
#include <chrono>
#include <cmath>
#include <map>
#include <memory>
#include <cstring>
#include <limits>
#include <new>
#include <type_traits>

namespace ScriptMap {

using namespace Game;

namespace {

// A deterministic run (WorkDeadline::IgnoreWallTime) reports no measured time to a
// script: another number is another string and another allocation, and with them the
// collector's timing and the finalizers that close native jobs.
double Measured(double ms) { return WorkDeadline::IgnoreWallTime ? 0.0 : ms; }

const int DefaultStep = 15;
const int DoorRadius = 2;
// Collision a closed door adds (0x806, 0x804 or 0x400), within BlockMask.
const uint16_t DoorBits = 0x0C00;
const uint16_t ObjectBit = 0x0400; // the collision an object adds
// Live collision that stops the player: the static mask plus monster occupancy
// (0x0100). Missing or unloaded rooms answer 0x27, which counts as blocked.
const uint32_t LiveMask = BlockMask | 0x0100;
const uint32_t ArrivalLiveMask = StaticMask | ActorMask;
// Live collision that stops missiles (walls); unloaded rooms answer 0x27 and block.
const uint32_t MissileMask = 0x0004;

MapCache cache;
ExploreCoverage coverage;

// Process-wide epoch. Evicting a slot for a different level key does not change
// the collision those older snapshots describe.
uint64_t mapRevision = 0;

// The player's own level is authoritative; its DRLG (+0x1B4) lists the act's
// levels and points back to the act (+0x46C) that AddRoomData expects.
Level* PlayerLevel(Unit* player) {
    Room1* room = UnitRoom(player);
    return room && room->room2 ? room->room2->level : nullptr;
}

void* LevelDrlg(Level* level) {
    return *reinterpret_cast<void**>(reinterpret_cast<uint8_t*>(level) + 0x1B4);
}

void* PlayerAct(Unit* player) {
    Level* level = PlayerLevel(player);
    void* drlg = level ? LevelDrlg(level) : nullptr;
    return drlg ? *reinterpret_cast<void**>(static_cast<uint8_t*>(drlg) + 0x46C) : nullptr;
}

void ResetIfContextChanged(Unit* player) {
    void* act = PlayerAct(player);
    const uint64_t gameId = Scripting::CurrentGameId();
    cache.SetContext(mapRevision,act,gameId);
    if (cache.GoalGrid()) cache.CheckGoalContext(gameId,player->guid,UnitLevelId(player));
    coverage.SetContext(act,gameId);
}

// Rows in the initialized Levels.txt table; generating a level outside it
// dereferences a missing LevelDefs row natively.
int LevelCount() {
    const uint8_t* data = *reinterpret_cast<uint8_t* const*>(0x744304);
    return data ? *reinterpret_cast<const int*>(data + 0xC5C) : 0;
}

Level* FindLevel(Unit* player, int id) {
    if (id <= 0 || id >= LevelCount()) throw Script::Error("level id out of range");
    if (D2::GetActNoFromLevelNumber(id) != player->act) throw Script::Error("level is in another act");
    Level* here = PlayerLevel(player);
    if (!here || !LevelDrlg(here) || !PlayerAct(player)) throw Script::Error("act layout unavailable");
    if (here->id == id) return here;
    Level* level = GetLevelAndAlloc(LevelDrlg(here), id);
    if (!level) throw Script::Error("level unavailable");
    // InitLevel resets the seed and must run only once per level.
    if (!level->firstRoom) InitLevel(level);
    if (!level->firstRoom) throw Script::Error("level has no rooms");
    return level;
}

void CopyCollision(LevelInfo& info, Room1* room) {
    const CollisionGrid* collision = room ? room->collision : nullptr;
    if (!collision || !collision->cells || collision->width <= 0 || collision->height <= 0) return;
    for (int cy = 0; cy < collision->height; ++cy) {
        for (int cx = 0; cx < collision->width; ++cx) {
            const int x = collision->x + cx, y = collision->y + cy;
            if (!info.raw.Contains(x, y)) continue;
            const size_t index = info.raw.Index(x, y);
            const uint16_t bits = StaticCollision(collision->cells[size_t(cy) * collision->width + cx]);
            info.raw.blocked[index] = bits ? 1 : 0;
            info.doorOnly[index] = bits && !(bits & ~DoorBits) ? 1 : 0;
            info.raw.level[index] = (uint16_t)info.id;
        }
    }
}

// Closed doors block in the snapshot; plan through their doorways and let
// scripts open them on the way (map.doors). Only cells blocked by nothing
// but door/object collision are cleared, so walls beside a door stay solid.
void OpenDoorways(LevelInfo& info) {
    for (const DoorInfo& door : info.doors) {
        for (int y = door.y - DoorRadius; y <= door.y + DoorRadius; ++y) {
            for (int x = door.x - DoorRadius; x <= door.x + DoorRadius; ++x) {
                if (info.raw.LevelAt(x, y) != info.id) continue;
                const size_t index = info.raw.Index(x, y);
                if (info.doorOnly[index]) info.raw.blocked[index] = 0;
            }
        }
    }
}

// Object collision as the room has it now, into a snapshot taken earlier:
// cells an object has come to block, and cells that only an object blocked
// and no longer does. Walls and the rest are left as copied. Record the prior
// bits once, since near rooms can overlap and OpenDoorways can undo changes.
void CopyObjects(LevelInfo& info, Room1* room, std::map<size_t, uint8_t>& previous) {
    const CollisionGrid* collision = room ? room->collision : nullptr;
    if (!collision || !collision->cells || collision->width <= 0 || collision->height <= 0) return;
    for (int cy = 0; cy < collision->height; ++cy) {
        for (int cx = 0; cx < collision->width; ++cx) {
            const int x = collision->x + cx, y = collision->y + cy;
            if (info.raw.LevelAt(x, y) != info.id) continue;
            const size_t index = info.raw.Index(x, y);
            const uint16_t bits = StaticCollision(collision->cells[size_t(cy) * collision->width + cx]);
            if ((bits & ObjectBit) && !info.raw.blocked[index]) {
                previous.try_emplace(index, uint8_t(0));
                info.raw.blocked[index] = 1;
                info.doorOnly[index] = !(bits & ~DoorBits) ? 1 : 0;
            }
            else if (!bits && info.raw.blocked[index] && info.doorOnly[index]) {
                previous.try_emplace(index, uint8_t(1));
                info.raw.blocked[index] = 0;
                info.doorOnly[index] = 0;
            }
        }
    }
}

void CopyRoomData(LevelInfo& info, Room2* room) {
    const int originX = room->tileX * 5, originY = room->tileY * 5;
    for (PresetUnit* preset = room->presets; preset; preset = preset->next) {
        info.presets.push_back({ preset->type, preset->classId, originX + preset->localX, originY + preset->localY });
        if (preset->type == UnitType::Object && preset->classId >= 0 && preset->classId < 0x23D) {
            const uint8_t* txt = GetObjectsTxt(preset->classId);
            if (txt && txt[0x13A]) info.doors.push_back({ preset->classId, originX + preset->localX, originY + preset->localY });
        }
    }
}

RoomInfo ReadLevelBounds(const Level& level, std::vector<RoomInfo>* rooms = nullptr) {
    int minX = INT_MAX, minY = INT_MAX, maxX = INT_MIN, maxY = INT_MIN;
    for (const Room2* room = level.firstRoom; room; room = room->next) {
        minX = std::min(minX, room->tileX * 5);
        minY = std::min(minY, room->tileY * 5);
        maxX = std::max(maxX, (room->tileX + room->tileWidth) * 5);
        maxY = std::max(maxY, (room->tileY + room->tileHeight) * 5);
        if (rooms) rooms->push_back({room->tileX * 5, room->tileY * 5, room->tileWidth * 5, room->tileHeight * 5});
    }
    if (minX >= maxX || minY >= maxY || (int64_t)(maxX - minX) * (maxY - minY) > 16 * 1024 * 1024) {
        throw Script::Error("level bounds are invalid");
    }
    return {minX,minY,maxX - minX,maxY - minY};
}

void EnsureRoomData(Room2& room, void* act, int id) {
    if (!room.room1) AddRoomData(act,id,room.tileX,room.tileY,nullptr);
}

LevelInfo& LoadLevel(Unit* player, int id, int64_t* loadTicks = nullptr) {
    ResetIfContextChanged(player);
    auto found = cache.levels.find(id);
    if (found != cache.levels.end()) return *found->second;

    LARGE_INTEGER started{};
    if (loadTicks) QueryPerformanceCounter(&started);
    Level* level = FindLevel(player, id);
    auto info = std::make_unique<LevelInfo>();
    info->id = id;
    const auto bounds = ReadLevelBounds(*level,&info->rooms);
    info->x = bounds.x;
    info->y = bounds.y;
    info->width = bounds.width;
    info->height = bounds.height;
    info->raw.Reset(bounds.x,bounds.y,bounds.width,bounds.height);
    info->doorOnly.assign(info->raw.blocked.size(), 0);

    void* act = PlayerAct(player);
    // Keep the first exit view, even if incomplete, for the raw cache epoch.
    const bool captureExits = !cache.CachedExits(id);
    LevelExitCapture exits(id);
    for (Room2* room = level->firstRoom; room; room = room->next) {
        EnsureRoomData(*room,act,id);
        CopyCollision(*info, room->room1);
        CopyRoomData(*info,room);
        if (captureExits) exits.AddRoom(*room);
    }
    OpenDoorways(*info);
    std::optional<ExitSnapshot> topology;
    if (captureExits) topology.emplace(std::move(exits).Finish());
    LevelInfo& result = cache.PublishLevel(std::move(info),std::move(topology));
    if (loadTicks) {
        LARGE_INTEGER finished{};
        QueryPerformanceCounter(&finished);
        *loadTicks += finished.QuadPart-started.QuadPart;
    }
    return result;
}

const std::vector<ExitInfo>& ExitsFor(Unit* player, int id) {
    if (const auto* cached = cache.CachedExits(id)) return cached->rows;
    const Level* level = FindLevel(player,id);
    ReadLevelBounds(*level); // Keep the cold layout admission check before activation.
    void* act = PlayerAct(player);
    LevelExitCapture exits(id);
    for (Room2* room = level->firstRoom; room; room = room->next) {
        EnsureRoomData(*room,act,id);
        exits.AddRoom(*room);
    }
    return cache.PublishExits(id,std::move(exits).Finish()).rows;
}

void SortLevelIds(std::vector<int>& ids) {
    std::sort(ids.begin(),ids.end());
    ids.erase(std::unique(ids.begin(),ids.end()),ids.end());
}

// Union of the given levels' snapshots, cached by level set. Normally inflated
// by a one-cell margin; `exact` skips the margin, for passages (gates, narrow
// doorways) that the margin would close.
// Hold the returned owner for a deferred job. Grids contain only copied tiles.
// Before publishing a live result, refresh collision, match mapRevision, and
// revalidate the captured actor/game/area. Matching the current slot is irrelevant.
std::shared_ptr<const GridSnapshot> GridSnapshotFor(Unit* player, std::vector<int> ids, bool exact = false) {
    SortLevelIds(ids);
    ResetIfContextChanged(player);
    if (auto cached = cache.CachedGrid(ids,exact,mapRevision)) return cached;
    for (int id : ids) LoadLevel(player,id);
    return cache.CompleteGrid(ids,exact,mapRevision);
}

// Synchronous borrow only, through the next replacement/reset/Lua allocation.
const Pathing::Grid& GridFor(Unit* player, std::vector<int> ids, bool exact = false) {
    return *GridSnapshotFor(player, std::move(ids), exact)->grid;
}

// A level is copied with the rooms the map module activated itself, and the
// game puts an object's collision (a torch stand, a sarcophagus, a barrel)
// into a room only when it spawns the object there, as the player comes
// near. So the rooms around her are read again as she goes, and the merged
// grids dropped when an object has appeared or gone. Planned over the first
// copy, steps led into torch stands in the Den: accepted, and not walked.
const uint32_t RefreshFrames = 8;
void RefreshNear(Unit* player) {
    ResetIfContextChanged(player);
    static uint32_t last = 0;
    const uint32_t frame = *ClientFrame;
    if (frame - last < RefreshFrames) return;
    last = frame;
    const auto found = cache.levels.find(UnitLevelId(player));
    Room1* here = UnitRoom(player);
    if (found == cache.levels.end() || !here) return;
    LevelInfo& info = *found->second;
    std::map<size_t, uint8_t> previous;
    try {
        CopyObjects(info, here, previous);
        for (int i = 0; i < here->nearCount && here->nearRooms; ++i) {
            Room1* beside = here->nearRooms[i];
            if (beside && beside != here) CopyObjects(info, beside, previous);
        }
    } catch (...) {
        // A failed allocation in the change list must not leave half a refresh
        // behind a current revision.
        cache.Reset(mapRevision,cache.act,cache.gameId);
        coverage.Invalidate();
        throw;
    }
    if (previous.empty()) return;
    OpenDoorways(info);
    for (const auto& [cell, blocked] : previous) {
        if (info.raw.blocked[cell] != blocked) {
            cache.InvalidateMergedGrids(mapRevision);
            break;
        }
    }
}

Unit* LivePlayer() {
    Unit* player = Player();
    if (!player || !UnitLevelId(player)) throw Script::Error("not in game");
    return player;
}

Unit* RequirePlayer(bool refreshCollision = true) {
    Unit* player = LivePlayer();
    if (refreshCollision) RefreshNear(player);
    else ResetIfContextChanged(player);
    return player;
}

int OptLevel(lua_State* L, int index, Unit* player) {
    return lua_isnoneornil(L, index) ? UnitLevelId(player) : Script::ArgInt(L, index);
}

int OptionInt(lua_State* L, int index, const char* key, int fallback) {
    if (lua_type(L, index) != LUA_TTABLE) return fallback;
    Script::RawField(L, index, key);
    const int value = lua_isnumber(L, -1) ? (int)lua_tonumber(L, -1) : fallback;
    lua_pop(L, 1);
    return value;
}

std::vector<int> OptionLevels(lua_State* L, int index) {
    if (lua_type(L, index) != LUA_TTABLE) return {};
    Script::RawField(L, index, "levels");
    std::vector<int> levels;
    if (lua_type(L, -1) == LUA_TTABLE) {
        for (int i = 1; i <= (int)lua_objlen(L, -1); ++i) {
            lua_rawgeti(L, -1, i);
            if (lua_isnumber(L, -1)) levels.push_back((int)lua_tonumber(L, -1));
            lua_pop(L, 1);
        }
    }
    lua_pop(L, 1);
    return levels;
}

Pathing::Point PlayerCell(Unit* player) {
    double x, y;
    Position(player, x, y);
    return { (int)std::floor(x), (int)std::floor(y) };
}

bool MapPlayerActor(Unit* player) {
    return player && player->type == UnitType::Player && player->path &&
        static_cast<const DynamicPath*>(player->path)->owner == player;
}

// Pushes waypoints (excluding the start) or nil + reason.
// {avoid = {{x=, y=, radius=}, ...}}: ground to keep off when another way exists.
std::vector<Pathing::Zone> OptionAvoid(lua_State* L, int index) {
    if (lua_type(L, index) != LUA_TTABLE) return {};
    Script::RawField(L, index, "avoid");
    std::vector<Pathing::Zone> zones;
    if (lua_type(L, -1) == LUA_TTABLE) {
        const int count = std::min(64, (int)lua_objlen(L, -1));
        for (int i = 1; i <= count; ++i) {
            lua_rawgeti(L, -1, i);
            if (lua_type(L, -1) == LUA_TTABLE) {
                Pathing::Zone zone;
                Script::RawField(L, -1, "x"); zone.x = lua_tonumber(L, -1); lua_pop(L, 1);
                Script::RawField(L, -1, "y"); zone.y = lua_tonumber(L, -1); lua_pop(L, 1);
                Script::RawField(L, -1, "radius"); zone.radius = std::min(40.0, lua_tonumber(L, -1)); lua_pop(L, 1);
                ReadZoneExposure(L, zone);
                for (double point : {zone.x, zone.y})
                    if (!std::isfinite(point) || point < double(INT32_MIN)+40 || point >= double(INT32_MAX)-40)
                        throw Script::Error("path avoid center is outside coordinate bounds");
                if (zone.radius > 0) zones.push_back(zone);
            }
            lua_pop(L, 1);
        }
    }
    lua_pop(L, 1);
    return zones;
}

int DepartureCollision(Unit* player, Pathing::Point actual) {
    Room1* room = UnitRoom(player);
    return room ? int(CheckCollision(room, actual.x, actual.y, 0xFFFF)) : -1;
}

void LogDeparture(Script::ScriptHost* host, Pathing::Point actual, int collision) {
    if (host) host->Log("map: departing blocked cell (" + std::to_string(actual.x)
        + "," + std::to_string(actual.y) + "), live collision=" + std::to_string(collision));
}

int PushBlockedMovementStart(lua_State* L, Pathing::Point actual, int collision) {
    lua_pushnil(L);
    lua_pushfstring(L, "player cannot leave cell (%d,%d), live collision=%d", actual.x, actual.y,
        collision);
    return 2;
}

// The levels that share open ground with the player's and lie within
// BorderReach subtiles of her: a path near a border is planned over both
// sides of it. A road can run along a border, most of its width on the far
// side: on one map the road out of the Rogue Encampment was a single column
// of the Blood Moor between its walls (the rest of it the town's), every
// route north was planned up that column, and the game walked none of them.
const int BorderReach = 40;
void AddBorderLevels(Unit* player, std::vector<int>& levels, int64_t* loadTicks) {
    const Pathing::Point at = PlayerCell(player);
    const LevelInfo& here = LoadLevel(player,UnitLevelId(player),loadTicks);
    for (const ExitInfo& exit : cache.Exits(here.id)) {
        if (exit.warp) continue;
        const LevelInfo& other = LoadLevel(player,exit.level,loadTicks);
        if (at.x >= other.x - BorderReach && at.x < other.x + other.width + BorderReach
            && at.y >= other.y - BorderReach && at.y < other.y + other.height + BorderReach) {
            levels.push_back(exit.level);
        }
    }
}

std::vector<int> CaptureRouteLevels(Unit* player, int here, RouteGoal& target, std::vector<int> levels,
    int64_t* loadTicks = nullptr) {
    if (target.level) {
        levels = {here,*target.level};
        SortLevelIds(levels);
        for (int id : levels) LoadLevel(player,id,loadTicks);
        const auto& info = LoadLevel(player,*target.level,loadTicks);
        target.hint = LevelPathHint(info.x,info.y,info.width,info.height);
        return levels;
    }
    levels.push_back(here);
    AddBorderLevels(player,levels,loadTicks);
    SortLevelIds(levels);
    bool covered = false;
    if (auto snapshot = cache.CachedGrid(levels,false,mapRevision)) covered = snapshot->grid->LevelAt(target.hint.x,target.hint.y) != 0;
    else {
        // Zero labels never overwrite a tile, and padding changes only
        // collision. Coverage needs no preliminary union or padding.
        for (int id : levels) {
            const auto& raw = LoadLevel(player,id,loadTicks).raw;
            covered = covered || raw.LevelAt(target.hint.x,target.hint.y) != 0;
        }
    }
    if (!covered) {
        // Include the target's level when it is a known neighbour.
        for (const ExitInfo& exit : cache.Exits(LoadLevel(player,here,loadTicks).id)) {
            const LevelInfo& other = LoadLevel(player,exit.level,loadTicks);
            if (other.raw.LevelAt(target.hint.x,target.hint.y)) {
                levels.push_back(exit.level);
                SortLevelIds(levels);
                break;
            }
        }
    }
    return levels;
}

// Caller supplies the same-key exact snapshot at the padded epoch.
// Only blocked starts need a live collision check.
void PrepareRouteExact(Unit* player, const GridSnapshot& exact, Pathing::Point start, LevelRoute& route,
    int& collision, Script::ScriptHost* host = nullptr) {
    if (!exact.grid->Passable(start.x,start.y)) collision = DepartureCollision(player,start);
    // Native PATH_RemoveUnitCollision (0x649560 -> 0x64EC10) clears the player's
    // 0x80 footprint and 0x1000 center before searching; retain every other blocker.
    if (route.PrepareExact(exact.grid,!(collision & StaticMask))) LogDeparture(host,start,collision);
}

int SynchronousPath(lua_State* L, RouteGoal target, int optionsIndex) {
    RejectSyncGoalReuse(L,optionsIndex);
    const int step = std::max(2, OptionInt(L, optionsIndex, "step", DefaultStep));
    int avoidCost = 0;
    if (lua_istable(L,optionsIndex)) {
        Script::RawField(L,optionsIndex,"avoid_cost");
        if (!lua_isnil(L,-1)) avoidCost = ReadAvoidCost(L);
        lua_pop(L,1);
    }
    Pathing::Point actual;
    std::vector<Pathing::Point> waypoints;
    RouteValues values;
    int collision = 0;
    bool detour = false, blockedStart = false, unwalkableTarget = false;
    {
        auto levels = target.level ? std::vector<int>{} : OptionLevels(L,optionsIndex);
        auto avoid = OptionAvoid(L,optionsIndex);
        if (!avoidCost)
            for (const auto& zone : avoid)
                if (zone.exposure) throw Script::Error("path zone exposure requires avoid_cost");
        auto* host = Script::HostFor(L);
        Unit* player = RequirePlayer();
        const auto padded = GridSnapshotFor(player,CaptureRouteLevels(player,UnitLevelId(player),target,std::move(levels)));
        actual = PlayerCell(player);
        LevelRoute route(padded->grid,actual,target,std::move(avoid),RouteExpansions,DetourExpansions,{},avoidCost);
        while (route.State() == LevelRouteStatus::Running) {
            if (route.NextPhase() == LevelRoutePhase::PrepareExact) {
                const auto exact = GridSnapshotFor(player,padded->levels,true);
                if (exact->revision != padded->revision)
                    throw Script::Error("path collision changed during capture");
                PrepareRouteExact(player,*exact,actual,route,collision,host);
            } else route.Advance(65536);
        }
        if (route.State() == LevelRouteStatus::Found) {
            waypoints = SimplifyLevelRoute(route.ResultGrid(),route.Cells(),step,route.SqueezeMargin());
            values = DescribeRoute(waypoints,route.Cells().size());
            detour = route.Detour();
        }
        blockedStart = route.BlockedStart();
        unwalkableTarget = route.UnwalkableTarget();
    }
    if (blockedStart) return PushBlockedMovementStart(L,actual,collision);
    if (waypoints.empty()) {
        lua_pushnil(L);
        lua_pushstring(L,unwalkableTarget ? "target is not walkable" : "no path");
        return 2;
    }
    PushRoute(L,values,waypoints.data());
    if (!detour) return 1;
    lua_pushboolean(L,1);
    return 2;
}

// The legacy synchronous bindings keep their option parsers and return values.
int MapPath(lua_State* L) {
    return SynchronousPath(L,{ReadPathPoint(L),std::nullopt},3);
}

int MapPathToLevel(lua_State* L) {
    return SynchronousPath(L,{{},Script::ArgInt(L,1)},2);
}

int MapWalkable(lua_State* L) {
    Unit* player = RequirePlayer();
    const int x = (int)std::floor(Script::ArgNumber(L, 1)), y = (int)std::floor(Script::ArgNumber(L, 2));
    const Pathing::Grid& grid = GridFor(player, { UnitLevelId(player) });
    lua_pushboolean(L, grid.Passable(x, y));
    return 1;
}

int MapLineClear(lua_State* L) {
    Unit* player = RequirePlayer();
    const Pathing::Point a = { (int)std::floor(Script::ArgNumber(L, 1)), (int)std::floor(Script::ArgNumber(L, 2)) };
    const Pathing::Point b = { (int)std::floor(Script::ArgNumber(L, 3)), (int)std::floor(Script::ArgNumber(L, 4)) };
    // With a true fifth argument, on the collision as it is: the margin
    // kept from walls for walking closes the line to anything beside one.
    const bool exact = lua_toboolean(L, 5) != 0;
    const Pathing::Grid& grid = GridFor(player, { UnitLevelId(player) }, exact);
    lua_pushboolean(L, Pathing::LineClear(grid, a, b));
    return 1;
}

// map.hazard_clear(x1, y1, x2, y2, hazards) -> bool, including both endpoints.
int MapHazardClear(lua_State* L) {
    double points[4];
    for (int i = 0; i < 4; ++i) {
        points[i] = Script::ArgNumber(L, i+1);
        if (!std::isfinite(points[i]) || std::abs(points[i]) > 65535)
            throw Script::Error("ground hazard coordinates must be finite world coordinates");
    }
    std::vector<Pathing::GroundHazard> hazards;
    ReadGroundHazards(L,5,[&](const auto& hazard) { hazards.push_back(hazard); });
    lua_pushboolean(L, Pathing::GroundHazardClear(hazards, points[0], points[1], points[2], points[3]));
    return 1;
}

bool ReadActorFootprint(Unit* unit, ActorFootprint& footprint);
bool OverlappingActors(Unit* player, Pathing::Point center, std::vector<ActorFootprint>& actors);

struct CoordinateFootprintCapture {
    Room1* room;
    ActorFootprint own;
    uint16_t sharedCenter;
};

std::optional<CoordinateFootprintCapture> CaptureCoordinateFootprint(Unit* player, Room1* room, Pathing::Point center) {
    // Default player path at 0x649E70..81 and 0x648E07. Only the ordinary
    // sorceress move with that owned path, mask and small-presence shape is covered.
    if (!room || room->nearCount < 0 || (room->nearCount && !room->nearRooms) ||
        !MapPlayerActor(player) || player->classId != 1 || player->mode < 1 || player->mode > 3 ||
        (player->flags & 0x10000) || (player->flagsEx & 8)) return {};
    const auto* path = static_cast<const DynamicPath*>(player->path);
    ActorFootprint own;
    if (path->room != room || path->pathType != 7 || !(path->flags & 0x1000) ||
        path->moveCollisionMask != BlockMask || !ReadActorFootprint(player,own) ||
        own.pattern != 1 || own.flags != 0x80 || own.x != center.x || own.y != center.y) return {};
    const uint16_t ownCenter = ActorCollisionAt(own,own.x,own.y);
    if (CheckCollision(room,own.x,own.y,ownCenter) != ownCenter) return {};
    std::vector<ActorFootprint> others;
    if (!OverlappingActors(player,center,others)) return {};
    uint16_t sharedCenter = 0;
    for (const auto& actor : others) sharedCenter |= ActorCollisionAt(actor,own.x,own.y);
    return CoordinateFootprintCapture{room,own,sharedCenter};
}

std::optional<bool> CoordinateBlocked(const CoordinateFootprintCapture& capture, int x, int y) {
    // 0x64D4E0 uses the destination's collision grid directly for cells it
    // contains, resolving adjacent rooms at the edges. Read the loaded cells
    // explicitly because the native missing-grid sentinel is also blocking.
    const auto* at = FindNearbyRoom(capture.room,x,y);
    if (!at || at->nearCount < 0 || (at->nearCount && !at->nearRooms)) return {};
    const auto contains = [](const CollisionGrid* grid, int cx, int cy) {
        return grid && grid->cells && cx >= grid->x && cy >= grid->y &&
            int64_t(cx)-grid->x < grid->width && int64_t(cy)-grid->y < grid->height;
    };
    if (!contains(at->collision,x,y)) return {};
    return KnownCoordinateFootprintBlocked(x,y,capture.own,capture.sharedCenter,[&](int cx, int cy) -> std::optional<uint16_t> {
        const auto* grid = at->collision;
        if (!contains(grid,cx,cy)) {
            const auto* room = FindNearbyRoom(at,cx,cy);
            grid = room ? room->collision : nullptr;
            if (!contains(grid,cx,cy)) return {};
        }
        return grid->cells[size_t(cy-grid->y)*grid->width + size_t(cx-grid->x)];
    });
}

bool UseCoordinateFootprint(Unit* player, Room1* room, Pathing::Point center, Pathing::SafeSpotOptions& options) {
    const auto capture = CaptureCoordinateFootprint(player,room,center);
    if (!capture) return false;
    options.liveBlocked = [capture = *capture](int x, int y) {
        const auto* at = FindNearbyRoom(capture.room,x,y);
        if (!at || at->nearCount < 0 || (at->nearCount && !at->nearRooms)) return true;
        return CoordinateFootprintBlocked(x,y,capture.own,capture.sharedCenter,[at](int cx,int cy) {
            return uint16_t(CheckCollision(const_cast<Room1*>(at),cx,cy,BlockMask));
        });
    };
    return true;
}

const char* CaptureSafeSpot(const SafeSpotInput& input, FrozenSafeSpot& output, FrozenSafeSpot* aimed = nullptr) {
    if (input.coordinateFootprint && input.radius > 12) return "footprint_unavailable";
    Unit* player = RequirePlayer();
    Room1* room = UnitRoom(player);
    const auto& grid = GridFor(player,{UnitLevelId(player)});
    const auto center = PlayerCell(player);
    std::optional<MissileCellCache> missileCache;
    auto options = MakeSafeSpotOptions(input);
    if (room) {
        options.liveBlocked = [room](int x, int y) { return CheckCollision(room,x,y,LiveMask) != 0; };
        if (options.risk && options.volley.damage > 0 && !options.targets.empty()) {
            // 0x64CB30 reads this room or its loaded neighbour. An unresolved
            // cell returns 0x27, which is blocked just as on the uncached path.
            auto* cached = &missileCache.emplace(center,options.radius);
            options.sight = [room,cached](Pathing::Point from, Pathing::Point to) {
                return MissileLine(from,to,[&](int x, int y) {
                    return cached->BlockedAt(x,y,[room](int cx, int cy) {
                        return CheckCollision(room,cx,cy,MissileMask) != 0;
                    });
                });
            };
        }
    }
    if (input.coordinateFootprint && !UseCoordinateFootprint(player,room,center,options))
        return "footprint_unavailable";
    const auto threats = MakeSafeSpotThreats(input);
    if (aimed) {
        const auto spots = Pathing::FindSafeSpotPair(grid,center,threats,options);
        FreezeSafeSpot(spots.targetless,center,options.radius,options.risk,output);
        FreezeSafeSpot(spots.aimed,center,options.radius,options.risk,*aimed);
    } else {
        const auto spot = Pathing::FindSafeSpot(grid,center,threats,options);
        FreezeSafeSpot(spot,center,options.radius,options.risk,output);
    }
    return nullptr;
}

// map.safe_spot{ threats = { {x=, y=, weight=}, ... } [, target = {x=, y=}] [, range=7]
//                [, range_weight=0.15] [, radius=14] [, occupied=2.5] [, reach=9] [, heading={x=,y=}]
//                [, progress_goal={x=,y=}] [, heading_weight=0] }
// Optional missiles = { {x, y, to_x, to_y}, ... } adds imminent flight lanes.
// Optional hazards = { {x, y, size}, ... } adds confirmed ground-fire footprints.
// -> { found, x, y, danger_here, danger_there, missile_here, missile_there,
//      path = { {x, y}, ... } }; found is false when no safer spot is reachable.
// Danger fades from each threat; cells beside a threat count as occupied and
// routes avoid passing near threats. See Pathing::FindSafeSpot.
// With risk = true cells are rated by the life she would lose: each threat
// then gives rate (share of her life a second in contact) and optionally
// full and reach, each missile may give hit and each hazard rate; pace,
// horizon and life_weight are options; the result also has risk_here,
// risk_there and loss_there, as shares of her life.
// With volley = {damage, seconds, range, spread, near, from, fall, least,
// pack_share, pack_reach, fan_cos} and targets = {{x, y, life}, ...} as well,
// the spot is where to cast from (Pathing::FindSafeSpot's trade): life is
// what she may spend (a share of what she has), casts what her mana pays
// for, safety the factor on what a cast costs; the result then has traded,
// won, and dealt_, cost_ and trade_ here and there.
int MapSafeSpot(lua_State* L) {
    const auto options = ReadSafeSpotInput(L);
    FrozenSafeSpot result;
    if (const char* reason = CaptureSafeSpot(options,result)) {
        lua_pushnil(L);
        lua_pushstring(L,reason);
        return 2;
    }
    return PushSafeSpot(L,result);
}

int MapSafeSpotPair(lua_State* L) {
    const auto options = ReadSafeSpotInput(L);
    if (!options.hasTarget || (options.risk && options.volley.damage > 0 && options.targetCount != 0))
        throw Script::Error("safe spot pair requires a single aim without volley scoring");
    FrozenSafeSpot escape, aimed;
    if (const char* reason = CaptureSafeSpot(options,escape,&aimed)) {
        lua_pushnil(L);
        lua_pushstring(L,reason);
        return 2;
    }
    PushSafeSpot(L,escape);
    PushSafeSpot(L,aimed);
    return 2;
}

struct NativeSafeSpotSource {
    static const char* CapturePassage(SafeSpotProvenance& capture, Pathing::PassageOptions& input,
        Pathing::GoalTest& blocked) {
        const auto gameId = Scripting::CurrentGameId();
        if (!gameId || LeavingGame()) return "not_in_game";
        Unit* player = Player();
        if (!MapPlayerActor(player) || !UnitLevelId(player) || !Position(player,input.startX,input.startY))
            return "identity_unavailable";
        capture = {{gameId,mapRevision,player->guid,*ClientFrame,UnitLevelId(player)},PlayerCell(player)};
        const auto feet = CaptureCoordinateFootprint(player,UnitRoom(player),capture.anchor);
        if (!feet) return "footprint_unavailable";
        blocked = [feet = *feet](int x,int y) { return CoordinateBlocked(feet,x,y).value_or(true); };
        return nullptr;
    }

    static bool PassageCurrent(const SafeSpotProvenance& capture, const Pathing::PassageOptions& input) {
        Unit* player = CurrentActor(capture.context);
        double x, y;
        return player && *ClientFrame == capture.context.frame && mapRevision == capture.context.revision &&
            Position(player,x,y) && x == input.startX && y == input.startY;
    }

    static CoordinateEndpointResult CoordinateEndpoint(Pathing::Point goal, bool wantPrefix) {
        if (!Scripting::CurrentGameId() || LeavingGame()) return {};
        Unit* player = Player();
        if (!MapPlayerActor(player) || !UnitLevelId(player)) return {};
        const auto start = PlayerCell(player);
        const auto capture = CaptureCoordinateFootprint(player,UnitRoom(player),start);
        if (!capture) return {};
        return InspectCoordinateEndpoint(start,goal,wantPrefix,[&](int x, int y) {
            return CoordinateBlocked(*capture,x,y);
        });
    }

    static std::shared_ptr<const Pathing::Grid> CaptureWarm(SafeSpotProvenance& capture,
        Pathing::SafeSpotOptions& options, Unit* player, uint64_t gameId) {
        capture.context = {gameId,mapRevision,player->guid,*ClientFrame,UnitLevelId(player)};
        auto grid = WarmSafeSpotGrid(cache.grid,capture.context);
        if (!grid) return {};
        Room1* room = UnitRoom(player);
        if (!room) throw Script::Error("safe spot player room unavailable");
        capture.anchor = PlayerCell(player);
        // The evaluator or search constructor consumes this before returning to Lua.
        options.liveBlocked = [room](int x, int y) { return CheckCollision(room,x,y,LiveMask) != 0; };
        return grid;
    }

    static std::shared_ptr<const Pathing::Grid> Capture(SafeSpotProvenance& capture, Pathing::SafeSpotOptions& options) {
        const uint64_t gameId = Scripting::CurrentGameId();
        if (!gameId || LeavingGame()) throw Script::Error("not in game");
        Unit* player = RequirePlayer();
        if (!MapPlayerActor(player)) throw Script::Error("safe spot player identity unavailable");
        return CaptureWarm(capture,options,player,gameId);
    }

    static const char* CaptureLeg(SafeSpotProvenance& capture, Pathing::SafeSpotOptions& options,
        std::shared_ptr<const Pathing::Grid>& grid) {
        const uint64_t gameId = Scripting::CurrentGameId();
        if (!gameId || LeavingGame()) return "not_in_game";
        Unit* player = Player();
        if (!MapPlayerActor(player) || !UnitLevelId(player)) return "identity_unavailable";
        if (options.coordinateFootprint && !UnitRoom(player)) return "footprint_unavailable";
        // A short validation never scans or refreshes whole rooms.
        if (cache.gameId != gameId || cache.act != PlayerAct(player)) return "grid_cold";
        grid = CaptureWarm(capture,options,player,gameId);
        if (!grid) return "grid_cold";
        if (options.coordinateFootprint && !UseCoordinateFootprint(player,UnitRoom(player),capture.anchor,options))
            return "footprint_unavailable";
        return nullptr;
    }

    static Unit* CurrentActor(const SafeSpotContext& captured) {
        if (Scripting::CurrentGameId() != captured.gameId || LeavingGame()) return nullptr;
        Unit* player = Player();
        return MapPlayerActor(player) && player->guid == captured.playerId && UnitLevelId(player) == captured.area
            ? player : nullptr;
    }

    static bool LegCurrent(const SafeSpotProvenance& capture) {
        Unit* player = CurrentActor(capture.context);
        return player && *ClientFrame == capture.context.frame && mapRevision == capture.context.revision &&
            PlayerCell(player) == capture.anchor;
    }

    static SafeSpotContext Current(const SafeSpotContext& captured) {
        Unit* player = CurrentActor(captured);
        if (!player) return {};
        RefreshNear(player);
        return {captured.gameId,mapRevision,player->guid,*ClientFrame,captured.area};
    }
};

using NativeSafeSpotJobs = SafeSpotJobs<NativeSafeSpotSource>;

// map.line_of_sight(x1, y1, x2, y2) -> bool: whether a missile can fly between
// two units, from the game's live collision (missile barrier bit 0x0004; walls
// and unloaded space block). The cells the two units stand on are not checked,
// unlike map.line_clear, which tests walkability with a safety margin.
int MapLineOfSight(lua_State* L) {
    // The ray only reads live rooms. A sight probe must not advance the
    // object refresh clock or invalidate a route held by another caller.
    Unit* player = LivePlayer();
    const Pathing::Point a = { (int)std::floor(Script::ArgNumber(L, 1)), (int)std::floor(Script::ArgNumber(L, 2)) };
    const Pathing::Point b = { (int)std::floor(Script::ArgNumber(L, 3)), (int)std::floor(Script::ArgNumber(L, 4)) };
    Room1* room = UnitRoom(player);
    if (!room) throw Script::Error("player has no room");
    lua_pushboolean(L, MissileLine(a,b,[room](int x, int y) { return CheckCollision(room,x,y,MissileMask) != 0; }));
    return 1;
}

// map.rooms([levelId]) -> { {x, y, width, height, center_x, center_y}, ... }
// center_x/y is the passable cell nearest the room centre, if any.
int MapRooms(lua_State* L) {
    Unit* player = RequirePlayer();
    const int id = OptLevel(L, 1, player);
    const size_t count = LoadLevel(player, id).rooms.size();
    struct RoomRow { RoomInfo room; Pathing::Point center; bool hasCenter; };
    if (count > SIZE_MAX / sizeof(RoomRow)) throw Script::Error("room list is too large");
    auto* rows = static_cast<RoomRow*>(lua_newuserdata(L, count * sizeof(RoomRow)));
    {
        // A finalizer during scratch allocation can evict or reset the cache.
        player = RequirePlayer();
        const LevelInfo& info = LoadLevel(player, id);
        const Pathing::Grid& grid = GridFor(player, { id });
        if (info.rooms.size() != count) throw Script::Error("room layout changed during capture");
        for (size_t i = 0; i < count; ++i) {
            auto& row = *new (rows + i) RoomRow{info.rooms[i], {}, false};
            const RoomInfo& room = row.room;
            row.hasCenter = Pathing::NearestPassable(grid, { room.x + room.width / 2, room.y + room.height / 2 },
                std::max(room.width, room.height) / 2, row.center);
        }
    }
    lua_createtable(L, (int)count, 0);
    for (size_t i = 0; i < count; ++i) {
        const RoomRow& row = rows[i];
        const RoomInfo& room = row.room;
        lua_createtable(L, 0, 6);
        Script::SetField(L, "x", room.x);
        Script::SetField(L, "y", room.y);
        Script::SetField(L, "width", room.width);
        Script::SetField(L, "height", room.height);
        if (row.hasCenter) {
            Script::SetField(L, "center_x", row.center.x);
            Script::SetField(L, "center_y", row.center.y);
        }
        lua_rawseti(L, -2, (int)i + 1);
    }
    return 1;
}

int MapPresets(lua_State* L) {
    Unit* player = RequirePlayer();
    const LevelInfo& info = LoadLevel(player, OptLevel(L, 1, player));
    static const char* types[UnitTypeCount] = { "player", "monster", "object", "missile", "item", "warp" };
    lua_createtable(L, (int)info.presets.size(), 0);
    int index = 0;
    for (const PresetInfo& preset : info.presets) {
        lua_createtable(L, 0, 4);
        Script::SetField(L, "type", preset.type < UnitTypeCount ? types[preset.type] : "unknown");
        Script::SetField(L, "class_id", preset.classId);
        Script::SetField(L, "x", preset.x);
        Script::SetField(L, "y", preset.y);
        lua_rawseti(L, -2, ++index);
    }
    return 1;
}

// map.exits([levelId]) -> { {level=, kind='warp'|'border', x=, y=}, ... }
int MapExits(lua_State* L) {
    int id;
    size_t count;
    {
        // Leave collision refresh to bindings that read collision.
        Unit* player = RequirePlayer(false);
        id = OptLevel(L,1,player);
        count = ExitsFor(player,id).size();
    }
    if (count > INT_MAX || count > SIZE_MAX / sizeof(ExitInfo)) throw Script::Error("exit list is too large");
    if (count == 0) {
        lua_newtable(L);
        return 1;
    }
    auto* rows = static_cast<ExitInfo*>(lua_newuserdata(L,count * sizeof(ExitInfo)));
    {
        // Scratch allocation may run a finalizer that invalidates or reloads the map.
        const auto& exits = ExitsFor(RequirePlayer(false),id);
        if (exits.size() != count) throw Script::Error("level exits changed during capture");
        std::uninitialized_copy(exits.begin(),exits.end(),rows);
    }
    lua_createtable(L,(int)count,0);
    for (size_t index = 0; index < count; ++index) {
        const ExitInfo& exit = rows[index];
        lua_createtable(L, 0, 4);
        Script::SetField(L, "level", exit.level);
        Script::SetField(L, "kind", exit.warp ? "warp" : "border");
        if (exit.warp) {
            Script::SetField(L, "x", exit.x);
            Script::SetField(L, "y", exit.y);
        }
        lua_rawseti(L,-2,int(index + 1));
    }
    return 1;
}

// map.doors([levelId]) -> { {class_id, x, y}, ... } door spawns; find the live
// door object near one to open it.
int MapDoors(lua_State* L) {
    Unit* player = RequirePlayer();
    const LevelInfo& info = LoadLevel(player, OptLevel(L, 1, player));
    lua_createtable(L, (int)info.doors.size(), 0);
    int index = 0;
    for (const DoorInfo& door : info.doors) {
        lua_createtable(L, 0, 3);
        Script::SetField(L, "class_id", door.classId);
        Script::SetField(L, "x", door.x);
        Script::SetField(L, "y", door.y);
        lua_rawseti(L, -2, ++index);
    }
    return 1;
}

int MapBounds(lua_State* L) {
    Unit* player = RequirePlayer();
    const LevelInfo& info = LoadLevel(player, OptLevel(L, 1, player));
    lua_pushinteger(L, info.x);
    lua_pushinteger(L, info.y);
    lua_pushinteger(L, info.width);
    lua_pushinteger(L, info.height);
    return 4;
}

// map.current_room() -> the player's room: subtile rectangle, tile rectangle and collision origin.
int MapCurrentRoom(lua_State* L) {
    Unit* player = RequirePlayer();
    Room1* room = UnitRoom(player);
    if (!room) return 0;
    lua_newtable(L);
    Script::SetField(L, "x", room->x);
    Script::SetField(L, "y", room->y);
    Script::SetField(L, "width", room->width);
    Script::SetField(L, "height", room->height);
    if (room->room2) {
        Script::SetField(L, "tile_x", room->room2->tileX);
        Script::SetField(L, "tile_y", room->room2->tileY);
        Script::SetField(L, "tile_width", room->room2->tileWidth);
        Script::SetField(L, "tile_height", room->room2->tileHeight);
        if (room->room2->level) Script::SetField(L, "level", room->room2->level->id);
    }
    if (room->collision) {
        Script::SetField(L, "collision_x", room->collision->x);
        Script::SetField(L, "collision_y", room->collision->y);
        Script::SetField(L, "collision_width", room->collision->width);
        Script::SetField(L, "collision_height", room->collision->height);
    }
    return 1;
}

// map.room_state(x, y) -> how the client holds the room of the player's level
// that contains that subtile, or nil: who refers to it (`refs`, `status`: see
// Room2), whether its data is live, whether it is the player's room or next to
// it, and the units the client has in it, by type. For telling why something
// the map lists is not among the client's units.
int MapRoomState(lua_State* L) {
    Unit* player = RequirePlayer();
    const int x = (int)std::floor(Script::ArgNumber(L, 1)), y = (int)std::floor(Script::ArgNumber(L, 2));
    Level* level = PlayerLevel(player);
    if (!level) return 0;
    Room2* found = nullptr;
    int guard = 0;
    for (Room2* room = level->firstRoom; room && guard < 8192; room = room->next, ++guard) {
        if (x >= room->tileX * 5 && x < (room->tileX + room->tileWidth) * 5
            && y >= room->tileY * 5 && y < (room->tileY + room->tileHeight) * 5) {
            found = room;
            break;
        }
    }
    if (!found) return 0;
    lua_newtable(L);
    Script::SetField(L, "x", found->tileX * 5);
    Script::SetField(L, "y", found->tileY * 5);
    Script::SetField(L, "width", found->tileWidth * 5);
    Script::SetField(L, "height", found->tileHeight * 5);
    Script::SetField(L, "tile_x", found->tileX);
    Script::SetField(L, "tile_y", found->tileY);
    Script::SetField(L, "level", level->id);
    Script::SetField(L, "status", (int)found->status);
    Script::SetField(L, "flags", (double)found->flags);
    Script::SetField(L, "live", found->room1 != nullptr);
    lua_createtable(L, 4, 0);
    for (int i = 0; i < 4; ++i) {
        lua_pushinteger(L, found->refs[i]);
        lua_rawseti(L, -2, i + 1);
    }
    lua_setfield(L, -2, "refs");
    Room1* own = UnitRoom(player);
    bool beside = own && own == found->room1;
    for (int i = 0; own && !beside && own->nearRooms && i < own->nearCount; ++i) beside = own->nearRooms[i] == found->room1;
    Script::SetField(L, "near", beside && found->room1 != nullptr);
    int counts[UnitTypeCount] = {};
    guard = 0;
    for (Unit* unit = found->room1 ? found->room1->firstUnit : nullptr; unit && guard < 4096; unit = unit->roomNext, ++guard) {
        if (unit->type < UnitTypeCount) ++counts[unit->type];
    }
    static const char* types[UnitTypeCount] = { "player", "monster", "object", "missile", "item", "warp" };
    lua_createtable(L, 0, UnitTypeCount);
    for (uint32_t type = 0; type < UnitTypeCount; ++type) Script::SetField(L, types[type], counts[type]);
    lua_setfield(L, -2, "units");
    return 1;
}

// map.rooms_shown([levelId]) -> how many rooms of that level the server has shown the client in this game.
int MapRoomsShown(lua_State* L) {
    Unit* player = RequirePlayer();
    const int id = OptLevel(L, 1, player);
    int count = 0;
    for (uint64_t key : ShownRooms) if (int(key >> 32) == id) ++count;
    lua_pushinteger(L, count);
    return 1;
}

// map.fresh_room() -> the nearest room of the player's level, other than her
// own, that has a neighbour the server has not shown the client in this game:
// stepping into it makes the server make that neighbour. { x=, y=, width=,
// height= } of the room, center_x= and center_y= a walkable subtile in it,
// neighbour_x= and neighbour_y= the corner of the room not yet shown. Nil
// when there is none. (What it is for: lib/roomsetup.)
int MapFreshRoom(lua_State* L) {
    Unit* player = RequirePlayer();
    Level* level = PlayerLevel(player);
    if (!level) return 0;
    const int id = level->id;
    LoadLevel(player, id); // every room of the level has been set up once, so each knows its neighbours
    const Pathing::Grid& grid = GridFor(player, { id });
    double playerX, playerY;
    Position(player, playerX, playerY);
    Room1* own = UnitRoom(player);
    Room2* best = nullptr;
    Room2* bestUnseen = nullptr;
    Pathing::Point bestPoint = {};
    double bestDistance = 0;
    int guard = 0;
    for (Room2* room = level->firstRoom; room && guard < 8192; room = room->next, ++guard) {
        if (own && room->room1 == own) continue;
        Room2* unseen = nullptr;
        for (int i = 0; room->nearRooms && i < room->nearCount && !unseen; ++i) {
            Room2* other = room->nearRooms[i];
            if (!other || other == room || !other->level || other->level->id != id) continue;
            if (!ShownRooms.count(RoomKey(id, other->tileX, other->tileY))) unseen = other;
        }
        if (!unseen) continue;
        const int width = room->tileWidth * 5, height = room->tileHeight * 5;
        Pathing::Point point;
        if (!Pathing::NearestPassable(grid, { room->tileX * 5 + width / 2, room->tileY * 5 + height / 2 }, std::max(width, height) / 2, point)) continue;
        const double distance = std::hypot(point.x - playerX, point.y - playerY);
        if (!best || distance < bestDistance) {
            best = room;
            bestUnseen = unseen;
            bestPoint = point;
            bestDistance = distance;
        }
    }
    if (!best) return 0;
    lua_createtable(L, 0, 8);
    Script::SetField(L, "x", best->tileX * 5);
    Script::SetField(L, "y", best->tileY * 5);
    Script::SetField(L, "width", best->tileWidth * 5);
    Script::SetField(L, "height", best->tileHeight * 5);
    Script::SetField(L, "center_x", bestPoint.x);
    Script::SetField(L, "center_y", bestPoint.y);
    Script::SetField(L, "neighbour_x", bestUnseen->tileX * 5);
    Script::SetField(L, "neighbour_y", bestUnseen->tileY * 5);
    return 1;
}

ExploreLevelCoverage& SeenFor(const LevelInfo& info) {
    return coverage.For(info.id,info.raw.blocked.size());
}

// map.explore_reset([levelId]): forget what has been seen in a level.
int MapExploreReset(lua_State* L) {
    Unit* player = RequirePlayer();
    const LevelInfo& info = LoadLevel(player, OptLevel(L, 1, player));
    coverage.Reset(SeenFor(info));
    return 0;
}

// map.explore_mark(x, y, radius): mark the cells of the player's level within
// `radius` that are in sight from (x, y) (walls block sight).
int MapExploreMark(lua_State* L) {
    Unit* player = RequirePlayer();
    const Pathing::Point from = { (int)std::floor(Script::ArgNumber(L, 1)), (int)std::floor(Script::ArgNumber(L, 2)) };
    const int radius = Script::ArgInt(L, 3);
    if (radius < 1 || radius > 40) throw Script::Error("radius must be 1..40");
    const LevelInfo& info = LoadLevel(player, UnitLevelId(player));
    auto& level = SeenFor(info);
    auto& seen = level.seen;
    bool changed = false;
    for (int y = from.y - radius; y <= from.y + radius; ++y) {
        for (int x = from.x - radius; x <= from.x + radius; ++x) {
            if (!info.raw.Contains(x, y) || (x - from.x) * (x - from.x) + (y - from.y) * (y - from.y) > radius * radius) continue;
            const size_t index = info.raw.Index(x, y);
            if (seen[index]) continue;
            // Walls stop sight; a blocked cell itself counts as seen when visible.
            if (Pathing::LineClear(info.raw, from, { x, y }) || info.raw.blocked[index]) {
                seen[index] = 1;
                changed = true;
            }
        }
    }
    if (changed) coverage.Changed(level);
    return 0;
}

// map.explore_mark_rooms() -> cells newly marked: the ground of the room the
// player stands in and of the rooms the game keeps beside it (Room1's near
// list). Those are the rooms whose units the client holds, so what stands in
// them is known without walking up to look: a search for monsters has
// nothing more to find there, whatever sight alone has covered.
int MapExploreMarkRooms(lua_State* L) {
    Unit* player = RequirePlayer();
    const LevelInfo& info = LoadLevel(player, UnitLevelId(player));
    auto& level = SeenFor(info);
    auto& seen = level.seen;
    int marked = 0;
    auto mark = [&](const Room1* room) {
        if (!room || room->width <= 0 || room->height <= 0 || room->width > 400 || room->height > 400) return;
        for (int y = room->y; y < room->y + room->height; ++y) {
            for (int x = room->x; x < room->x + room->width; ++x) {
                if (info.raw.LevelAt(x, y) != info.id) continue;
                const size_t index = info.raw.Index(x, y);
                if (!seen[index]) { seen[index] = 1; ++marked; }
            }
        }
    };
    if (Room1* here = UnitRoom(player)) {
        mark(here);
        for (int i = 0; i < here->nearCount && here->nearRooms; ++i) mark(here->nearRooms[i]);
    }
    if (marked) coverage.Changed(level);
    lua_pushinteger(L, marked);
    return 1;
}

// map.explore_next([minimum]) -> { x, y, steps, unseen, total } or nil when
// nothing reachable is left unseen. The target is the reachable walkable cell
// nearest by walking distance that is unseen and sits in a patch of at least
// `minimum` (default 6) unseen cells, so tiny corners do not cause detours.
// `unseen` / `total` count walkable cells of the level.
int MapExploreNext(lua_State* L) {
    Unit* player = RequirePlayer();
    const int minimum = Script::OptInt(L, 1, 6);
    const int id = UnitLevelId(player);
    const LevelInfo& info = LoadLevel(player, id);
    const auto& seen = SeenFor(info).seen;
    const Pathing::Grid& grid = GridFor(player, { id }, true);
    int total = 0, unseen = 0;
    for (size_t i = 0; i < info.raw.blocked.size(); ++i) {
        if (info.raw.blocked[i] || info.raw.level[i] != id) continue;
        ++total;
        if (!seen[i]) ++unseen;
    }
    auto unseenAt = [&](int x, int y) {
        return info.raw.Contains(x, y) && !info.raw.blocked[info.raw.Index(x, y)] && !seen[info.raw.Index(x, y)];
    };
    auto patch = [&](int x, int y) {
        int count = 0;
        for (int dy = -2; dy <= 2; ++dy) {
            for (int dx = -2; dx <= 2; ++dx) count += unseenAt(x + dx, y + dy) ? 1 : 0;
        }
        return count;
    };
    Pathing::Point start, target;
    int distance = 0;
    if (Pathing::NearestPassable(grid, PlayerCell(player), 4, start) &&
        Pathing::FindNearest(grid, start, (uint16_t)id,
            [&](int x, int y) { return unseenAt(x, y) && patch(x, y) >= minimum; }, target, distance)) {
        lua_createtable(L, 0, 5);
        Script::SetField(L, "x", target.x);
        Script::SetField(L, "y", target.y);
        Script::SetField(L, "steps", distance);
        Script::SetField(L, "unseen", unseen);
        Script::SetField(L, "total", total);
        return 1;
    }
    return 0;
}

// map.explore_choose{minimum=24, cell=12, targets={{id,x,y},...},
//                    exclude={{x,y},...}, heading_x=0, heading_y=0}
// Always returns coverage and found; one flood chooses a monster or unseen patch.
int MapExploreChoose(lua_State* L) {
    if (!lua_checkstack(L,12)) throw Script::Error("exploration choice: insufficient Lua stack");
    const auto input = ReadExploreInput(L);
    Pathing::ExploreChoice choice;
    double elapsedMs;
    {
        Unit* player = RequirePlayer();
        const auto options = MakeExploreOptions(input);
        const auto began = std::chrono::steady_clock::now();
        const int id = UnitLevelId(player);
        const auto grid = GridSnapshotFor(player,{id},true);
        const auto& seen = SeenFor(LoadLevel(player,id)).seen;
        // An exact single-level union retains the raw grid's indexing.
        Pathing::Point start;
        if (Pathing::NearestPassable(*grid->grid,PlayerCell(player),4,start))
            choice = Pathing::ChooseExploration(*grid->grid,start,uint16_t(id),seen,options);
        elapsedMs = Measured(std::chrono::duration<double,std::milli>(std::chrono::steady_clock::now()-began).count());
    }
    return PushExploreChoice(L,choice,elapsedMs);
}

struct NativeExploreSource {
    static const char* Capture(ExploreCapture& capture) {
        const uint64_t gameId = Scripting::CurrentGameId();
        if (!gameId || LeavingGame()) return "not_in_game";
        Unit* player = Player();
        if (!MapPlayerActor(player) || !UnitLevelId(player)) return "identity_unavailable";
        RefreshNear(player);
        const int id = UnitLevelId(player);
        capture.grid = GridSnapshotFor(player,{id},true);
        const auto& level = SeenFor(LoadLevel(player,id));
        capture.context = {{gameId,mapRevision,player->guid,id,PlayerCell(player)},level.revision,*ClientFrame};
        capture.seen = level.seen;
        return nullptr;
    }

    static ExploreContext Current(const LevelPathAnchor& saved) {
        Unit* player = NativeSafeSpotSource::CurrentActor({saved.gameId,saved.revision,saved.playerId,0,saved.area});
        if (!player) return {};
        RefreshNear(player);
        return {{saved.gameId,mapRevision,player->guid,saved.area,PlayerCell(player)},coverage.Revision(saved.area),*ClientFrame};
    }
};

using NativeExploreJobs = ExploreJobs<NativeExploreSource>;

struct NativeDetourSource {
    static const char* Capture(DetourCapture& capture) {
        const uint64_t gameId = Scripting::CurrentGameId();
        if (!gameId || LeavingGame()) return "not_in_game";
        Unit* player = Player();
        if (!MapPlayerActor(player) || !UnitLevelId(player)) return "identity_unavailable";
        const int area = UnitLevelId(player);
        LoadLevel(player,area);
        RefreshNear(player);
        capture = {{{gameId,mapRevision,player->guid,area,PlayerCell(player)},*ClientFrame},
            cache.CachedGrid({area},true,mapRevision)};
        return nullptr;
    }

    static DetourContext Current(const LevelPathAnchor& anchor) {
        Unit* player = NativeSafeSpotSource::CurrentActor({anchor.gameId,anchor.revision,anchor.playerId,0,anchor.area});
        if (!player) return {};
        RefreshNear(player);
        return {{anchor.gameId,mapRevision,player->guid,anchor.area,PlayerCell(player)},*ClientFrame};
    }

    static const Pathing::Grid* Raw(const LevelPathAnchor& anchor) {
        if (anchor.revision != mapRevision) return nullptr;
        const auto found = cache.levels.find(anchor.area);
        return found == cache.levels.end() ? nullptr : &found->second->raw;
    }
};

using NativeDetourJobs = DetourJobs<NativeDetourSource>;

// map.explore_plan([cell]) -> { {x, y}, ... }, milliseconds: a sweep of the
// player's level from where the player stands (Pathing::PlanCoverage with
// blocks of `cell` subtiles, default 12), in walking order.
int MapExplorePlan(lua_State* L) {
    Unit* player = RequirePlayer();
    const int cell = Script::OptInt(L, 1, 12);
    if (cell < 4 || cell > 40) throw Script::Error("cell must be 4..40");
    const int id = UnitLevelId(player);
    const Pathing::Grid& grid = GridFor(player, { id }, true);
    Pathing::Point start;
    if (!Pathing::NearestPassable(grid, PlayerCell(player), 4, start)) return 0;
    LARGE_INTEGER before, after, frequency;
    QueryPerformanceCounter(&before);
    const std::vector<Pathing::Point> tour = Pathing::PlanCoverage(grid, start, cell, (uint16_t)id);
    QueryPerformanceCounter(&after);
    QueryPerformanceFrequency(&frequency);
    lua_createtable(L, (int)tour.size(), 0);
    for (size_t i = 0; i < tour.size(); ++i) {
        lua_createtable(L, 0, 2);
        Script::SetField(L, "x", tour[i].x);
        Script::SetField(L, "y", tour[i].y);
        lua_rawseti(L, -2, (int)i + 1);
    }
    lua_pushnumber(L, Measured(double(after.QuadPart - before.QuadPart) * 1000.0 / double(frequency.QuadPart)));
    return 2;
}

// map.explore_seen(x, y) -> bool
int MapExploreSeen(lua_State* L) {
    Unit* player = RequirePlayer();
    const int x = (int)std::floor(Script::ArgNumber(L, 1)), y = (int)std::floor(Script::ArgNumber(L, 2));
    const LevelInfo& info = LoadLevel(player, UnitLevelId(player));
    const auto& seen = SeenFor(info).seen;
    lua_pushboolean(L, info.raw.Contains(x, y) && seen[info.raw.Index(x, y)] != 0);
    return 1;
}

int MapInvalidate(lua_State* L) {
    const bool full = lua_isnoneornil(L,1);
    InvalidateMapCache(L,cache,mapRevision);
    if (full) coverage.Invalidate();
    return 0;
}

const char* ArrivalMetatable = "charon.map.arrival_field";

struct ArrivalSnapshot : ArrivalSearches {
    std::vector<ArrivalSourceDetails> sourceDetails;
    uint64_t gameId = 0, revision = 0;
    bool recoveryRequested = false;
    int assumedSources = 0, recoverySources = 0;
    uint32_t frame = 0, playerId = 0;
    int level = 0;
    LARGE_INTEGER frequency = {};
    double constructionMs = 0, captureMs = 0, lastStepMs = 0, totalStepMs = 0;

    const char* Scope() const { return ArrivalScope(contactRequested,assumedSources != 0,recoverySources != 0); }
};

struct ArrivalHandle {
    uintptr_t identity;
    ArrivalSnapshot* snapshot;
};

struct ArrivalRejection {
    int sourceIndex = 0;
    Pathing::ArrivalSource source;
    ArrivalSourceDetails details;
    Pathing::Point center, origin;
    uint32_t frame = 0, playerId = 0;
    int level = 0, width = 0, height = 0;
    bool inside = false, cachedKnown = false, cachedBlocked = false, ownCenter = false;
    uint16_t liveBits = 0, staticBits = 0;
};

double ArrivalElapsed(LARGE_INTEGER before, LARGE_INTEGER frequency) {
    LARGE_INTEGER after;
    QueryPerformanceCounter(&after);
    return Measured(double(after.QuadPart-before.QuadPart)*1000.0/double(frequency.QuadPart));
}

ArrivalHandle& RequireArrivalHandle(lua_State* L) {
    if (lua_type(L,1) != LUA_TUSERDATA || lua_objlen(L,1) != sizeof(ArrivalHandle) || !lua_getmetatable(L,1))
        throw Script::Error("expected arrival field");
    luaL_getmetatable(L,ArrivalMetatable);
    const bool matches = lua_rawequal(L,-1,-2) != 0;
    lua_pop(L,2);
    void* memory = lua_touserdata(L,1);
    uintptr_t identity = 0;
    std::memcpy(&identity,memory,sizeof(identity));
    if (!matches || identity != reinterpret_cast<uintptr_t>(memory)) throw Script::Error("invalid arrival field");
    return *static_cast<ArrivalHandle*>(memory);
}

ArrivalSnapshot& RequireArrival(lua_State* L) {
    auto* snapshot = RequireArrivalHandle(L).snapshot;
    if (!snapshot) throw Script::Error("arrival field is closed");
    return *snapshot;
}

struct NativeArrivalRetreatSource {
    static ArrivalRetreatLegView LegField(lua_State* L) {
        const auto& field = RequireArrival(L);
        return {field,field.sourceDetails,{{field.gameId,field.revision,field.playerId,field.frame,field.level},field.center},
            field.assumedSources,field.recoverySources};
    }

    static bool LegCurrent(const SafeSpotProvenance& capture) { return NativeSafeSpotSource::LegCurrent(capture); }

    static ArrivalRetreatView Field(lua_State* L) {
        const auto& field = RequireArrival(L);
        if (field.failed) throw Script::Error("arrival field search failed");
        if (!field.Complete()) throw Script::Error("arrival field is not complete");
        return {field.capture.collision,field.capture.occupied,field.Deadlines(),
            {{field.gameId,field.revision,field.playerId,field.frame,field.level},field.center},
            field.playerSpeed,field.Scope()};
    }

    static SafeSpotContext Current(const SafeSpotContext& saved) { return NativeSafeSpotSource::Current(saved); }
};
using NativeRetreatJobs = ArrivalRetreatJobs<NativeArrivalRetreatSource>;

int ArrivalClose(lua_State* L) {
    auto& handle = RequireArrivalHandle(L);
    LARGE_INTEGER before, frequency;
    QueryPerformanceFrequency(&frequency);
    QueryPerformanceCounter(&before);
    auto* snapshot = handle.snapshot;
    handle.snapshot = nullptr;
    delete snapshot;
    lua_pushnumber(L,ArrivalElapsed(before,frequency));
    return 1;
}

const char* LevelPathMetatable = "charon.map.level_path";

struct LevelPathJob {
    std::vector<int> levels;
    RouteGoal target;
    std::vector<Pathing::Zone> avoid;
    std::shared_ptr<const GridSnapshot> exact;
    std::optional<LevelRoute> route;
    LevelPathAnchor anchor;
    uint32_t captureFrame;
    int spacing, avoidCount, avoidCost, followSteps;
    size_t offset = 0; // exact current cell within the finished path
    bool reuseGoal, reverseSelected = false, goalReused = false;
    bool stale = false, failed = false;
    const char* staleWhy = nullptr; // the anchor component that changed first
    std::string owner;

    LevelPathJob(std::vector<int> levels, LevelPathAnchor anchor, uint32_t frame, RouteGoal target,
        const LevelPathOptions& options)
        : levels(std::move(levels)), target(target), avoid(options.zones.begin(),options.zones.begin()+options.count),
          anchor(anchor), captureFrame(frame), spacing(options.spacing), avoidCount(options.avoidCount), avoidCost(options.avoidCost),
          followSteps(options.followSteps), reuseGoal(options.reuseGoal), owner(options.owner.data()) {
        auto padded = reuseGoal ? cache.PinnedGoalGrid(anchor,this->levels,target.hint) : nullptr;
        if (!padded) padded = cache.BeginGridMerge(this->levels,false,anchor.revision);
        if (padded) StartRoute(padded);
    }

    LevelRouteStatus State() const { return route ? route->State() : LevelRouteStatus::Running; }

    bool Follow(Pathing::Point cell) {
        offset = 0;
        if (cell == anchor.start) return true;
        if (!followSteps) return false;
        // An exact-grid departure can require the live player's footprint at
        // the captured start. Never make that check from a different cell.
        if (State() == LevelRouteStatus::Running)
            return !route || route->NextPhase() != LevelRoutePhase::PrepareExact;
        if (State() != LevelRouteStatus::Found || route->BlockedStart()) return false;
        const auto suffix = LevelPathSuffix(route->Cells(), cell, followSteps);
        if (!suffix) return false;
        offset = *suffix;
        return true;
    }

    void StartRoute(const std::shared_ptr<const GridSnapshot>& padded) {
        auto reverse = reuseGoal && !target.level && avoid.empty()
            ? cache.BorrowGoalSearch(anchor,padded,target.hint,goalReused) : nullptr;
        reverseSelected = bool(reverse);
        route.emplace(padded->grid,anchor.start,target,std::move(avoid),RouteExpansions,DetourExpansions,std::move(reverse),avoidCost);
    }

    std::shared_ptr<const GridSnapshot> MergeGrid(bool raw, size_t budget, WorkDeadline::Token deadline, int& spent) {
        if (anchor.revision != mapRevision) throw Script::Error("map collision changed during merge");
        return cache.AdvanceGridMerge(levels,raw,anchor.revision,[&](auto& merge, const auto& grids) {
            spent = int(AdvanceLevelPathMerge(merge,grids,budget,deadline));
        });
    }

    void Advance(Unit* player, size_t budget, WorkDeadline::Token deadline, int& spent, const char*& phase) {
        if (!route) {
            phase = "merge_padded";
            if (auto padded = MergeGrid(false,budget,deadline,spent)) StartRoute(padded);
        } else if (route->NextPhase() == LevelRoutePhase::PrepareExact) {
            if (!exact) exact = cache.CachedGrid(levels,true,mapRevision);
            if (!exact) {
                phase = "merge_exact";
                exact = MergeGrid(true,budget,deadline,spent);
            } else {
                phase = LevelPathPhase(LevelRoutePhase::PrepareExact);
                int collision = 0;
                PrepareRouteExact(player,*exact,anchor.start,*route,collision);
                exact.reset();
            }
        } else {
            phase = LevelPathPhase(route->NextPhase());
            spent = int(route->AdvanceWithin(budget,deadline));
        }
    }
};

struct LevelPathHandle {
    uintptr_t identity;
    LevelPathJob* job;
};

LevelPathJob* activeLevelPath = nullptr;
LevelPathFrameGate levelPathFrame;

LevelPathHandle& RequireLevelPathHandle(lua_State* L) {
    if (lua_type(L,1) != LUA_TUSERDATA || lua_objlen(L,1) != sizeof(LevelPathHandle) || !lua_getmetatable(L,1))
        throw Script::Error("expected level path job");
    luaL_getmetatable(L,LevelPathMetatable);
    const bool matches = lua_rawequal(L,-1,-2) != 0;
    lua_pop(L,2);
    void* memory = lua_touserdata(L,1);
    uintptr_t identity = 0;
    std::memcpy(&identity,memory,sizeof(identity));
    if (!matches || identity != reinterpret_cast<uintptr_t>(memory)) throw Script::Error("invalid level path job");
    return *static_cast<LevelPathHandle*>(memory);
}

const char* LevelPathProblem(LevelPathJob* job, Unit** current = nullptr) {
    if (!job) return "closed";
    if (job->stale) return "stale";
    if (job->failed) return "failed";
    const uint64_t gameId = Scripting::CurrentGameId();
    Unit* player = gameId == job->anchor.gameId && !LeavingGame() ? Player() : nullptr;
    if (MapPlayerActor(player)) {
        const int area = UnitLevelId(player);
        if (area == job->anchor.area && player->guid == job->anchor.playerId) {
            RefreshNear(player);
            const LevelPathAnchor now = {gameId,mapRevision,player->guid,area,PlayerCell(player)};
            if (CheckLevelPathAnchor(job->anchor,now,job->stale,job->followSteps) && job->Follow(now.start)) {
                if (current) *current = player;
                return nullptr;
            }
            if (!job->staleWhy) job->staleWhy = now.revision != job->anchor.revision ? "collision" : "moved";
        }
    }
    if (!job->staleWhy) job->staleWhy = "player";
    job->stale = true;
    return "stale";
}

int PushLevelPathUnavailable(lua_State* L, const char* status) {
    lua_pushnil(L);
    lua_pushstring(L,status);
    return 2;
}

int BeginPathJob(lua_State* L, RouteGoal target, const LevelPathOptions& options) {
    if (activeLevelPath) return PushLevelPathUnavailable(L,"busy");
    auto* handle = new (lua_newuserdata(L,sizeof(LevelPathHandle))) LevelPathHandle{};
    handle->identity = reinterpret_cast<uintptr_t>(handle);
    luaL_getmetatable(L,LevelPathMetatable);
    lua_setmetatable(L,-2);
    // Scratch allocation may have run a finalizer that opened another job.
    if (activeLevelPath) return PushLevelPathUnavailable(L,"busy");
    LARGE_INTEGER before, frequency;
    QueryPerformanceFrequency(&frequency);
    QueryPerformanceCounter(&before);
    int64_t loadTicks = 0;
    {
        const uint64_t gameId = Scripting::CurrentGameId();
        if (!gameId || LeavingGame()) throw Script::Error("not in game");
        Unit* player = RequirePlayer();
        if (!MapPlayerActor(player)) throw Script::Error("level path player identity unavailable");
        const int here = UnitLevelId(player);
        std::vector<int> levels;
        if (options.levelCount) levels.assign(options.levels,options.levels+options.levelCount);
        levels = CaptureRouteLevels(player,here,target,std::move(levels),&loadTicks);
        const LevelPathAnchor anchor = {gameId,mapRevision,player->guid,here,PlayerCell(player)};
        handle->job = new LevelPathJob(std::move(levels),anchor,*ClientFrame,target,options);
        activeLevelPath = handle->job;
    }
    lua_pushnumber(L,ArrivalElapsed(before,frequency));
    lua_pushnumber(L,Measured(1000.0 * loadTicks / frequency.QuadPart));
    return 3;
}

int MapBeginPath(lua_State* L) {
    const auto target = ReadPathPoint(L);
    const auto options = ReadLevelPathOptions(L,DefaultStep,RouteOptionsKind::AsyncPoint);
    return BeginPathJob(L,{target,std::nullopt},options);
}

// map.route_job_holder() -> nil, or { owner, frame, game, state } of the one route job open
// (begin_path and begin_level_path share the slot and answer 'busy' while it is held).
int MapRouteJobHolder(lua_State* L) {
    const LevelPathJob* job = activeLevelPath;
    if (!job) return 0;
    const char* state = job->stale ? "stale" : job->failed ? "failed"
        : job->State() == LevelRouteStatus::Running ? "running" : "finished";
    lua_createtable(L, 0, 4);
    Script::SetField(L, "owner", job->owner);
    Script::SetField(L, "frame", double(job->captureFrame));
    Script::SetField(L, "game", double(job->anchor.gameId));
    Script::SetField(L, "state", state);
    return 1;
}

int MapBeginLevelPath(lua_State* L) {
    const int target = Script::ArgInt(L,1);
    const auto options = ReadLevelPathOptions(L,DefaultStep,RouteOptionsKind::AsyncLevel);
    return BeginPathJob(L,{{},target},options);
}

int LevelPathStep(lua_State* L) {
    const auto began = std::chrono::steady_clock::now();
    const size_t budget = ReadLevelPathWork(L);
    const WorkDeadline::WallBudget<> allowance{began,ReadLevelPathMaxMs(L)};
    const auto deadline = allowance.Native();
    const char* status;
    const char* phase = nullptr;
    int spent = 0;
    {
        auto* job = RequireLevelPathHandle(L).job;
        Unit* player = nullptr;
        status = LevelPathProblem(job,&player);
        if (!status) {
            if (job->State() == LevelRouteStatus::Running &&
                levelPathFrame.Take(job->anchor.gameId,*ClientFrame,budget,deadline)) {
                try {
                    job->Advance(player,budget,deadline,spent,phase);
                } catch (...) {
                    if (job->route && job->route->NextPhase() == LevelRoutePhase::Reverse) cache.DropGoalSearch();
                    job->failed = true;
                    throw;
                }
            }
            status = LevelPathStatus(job->State());
            // A terminal answer from the old start must never escape as a
            // failure to route from the new cell. Retry from there instead.
            if (job->followSteps && job->State() != LevelRouteStatus::Running && !job->Follow(PlayerCell(player))) {
                job->stale = true;
                job->staleWhy = "moved";
                status = "stale";
            }
        }
    }
    const char* staleWhy = nullptr;
    if (auto* job = RequireLevelPathHandle(L).job) staleWhy = job->staleWhy;
    const double elapsed = Measured(std::chrono::duration<double,std::milli>(std::chrono::steady_clock::now()-began).count());
    lua_pushstring(L,status);
    lua_pushinteger(L,spent);
    lua_pushnumber(L,elapsed);
    if (phase) lua_pushstring(L,phase);
    else lua_pushnil(L);
    if (staleWhy) lua_pushstring(L,staleWhy);
    else lua_pushnil(L);
    return 5;
}

const char* LevelPathResultProblem(LevelPathJob* job) {
    if (const char* problem = LevelPathProblem(job)) return problem;
    const auto status = job->State();
    return status == LevelRouteStatus::Found ? nullptr : LevelPathStatus(status);
}

int LevelPathResult(lua_State* L) {
    if (!lua_checkstack(L,12)) throw Script::Error("level path result: insufficient Lua stack");
    size_t capacity = 0;
    const char* problem;
    {
        auto* job = RequireLevelPathHandle(L).job;
        problem = LevelPathResultProblem(job);
        if (!problem) capacity = job->route->Cells().size();
    }
    if (problem) return PushLevelPathUnavailable(L,problem);
    LARGE_INTEGER before, frequency;
    QueryPerformanceFrequency(&frequency);
    QueryPerformanceCounter(&before);
    // Simplification cannot add waypoints. The raw length bounds this scratch,
    // and no C++ owner or reference to the job crosses the allocation.
    auto* points = static_cast<Pathing::Point*>(lua_newuserdata(L,capacity * sizeof(Pathing::Point)));
    RouteValues values;
    bool detour = false;
    {
        auto* job = RequireLevelPathHandle(L).job;
        problem = LevelPathResultProblem(job);
        if (!problem) {
            const auto& route = *job->route;
            values = FreezeLevelRoute(route.ResultGrid(),route.Cells(),job->spacing,points,capacity,route.SqueezeMargin(),job->offset);
            detour = route.Detour();
        }
    }
    if (problem) return PushLevelPathUnavailable(L,problem);
    const double prepareMs = ArrivalElapsed(before,frequency);
    QueryPerformanceCounter(&before);
    PushRoute(L,values,points);
    const double serializeMs = ArrivalElapsed(before,frequency);
    // Allocating the result table can itself run a finalizer that resets the
    // map or closes this job. Check again before handing Lua the route.
    auto* finished = RequireLevelPathHandle(L).job;
    problem = LevelPathResultProblem(finished);
    if (!problem && finished->followSteps && !(values.first == finished->route->Cells()[finished->offset])) {
        finished->stale = true;
        finished->staleWhy = "moved";
        problem = "stale";
    }
    if (problem) {
        lua_pop(L,1);
        return PushLevelPathUnavailable(L,problem);
    }
    lua_pushnumber(L,prepareMs);
    lua_pushnumber(L,serializeMs);
    lua_pushboolean(L,detour);
    return 4;
}

int LevelPathObservation(lua_State* L) {
    return ObserveLevelPath(L,[](lua_State* state) -> std::optional<LevelPathObservationView> {
        const auto* job = RequireLevelPathHandle(state).job;
        if (!job) return std::nullopt;
        return LevelPathObservationView{job->anchor,job->target,job->captureFrame,job->avoidCount,job->levels,
            job->route ? &job->route->PaddedGrid() : nullptr,job->reverseSelected,job->goalReused};
    });
}

int LevelPathClose(lua_State* L) {
    auto& handle = RequireLevelPathHandle(L);
    if (handle.job) {
        auto* job = handle.job;
        handle.job = nullptr;
        activeLevelPath = nullptr;
        delete job;
    }
    return 0;
}

double ArrivalNumber(lua_State* L, int table, const char* key, bool integer = false) {
    Script::RawField(L,table,key);
    const double value = integer ? double(Script::ArgInt(L,-1)) : Script::ArgNumber(L,-1);
    lua_pop(L,1);
    if (!std::isfinite(value)) throw Script::Error(std::string(key)+" must be finite");
    return value;
}

bool ReadActorFootprint(Unit* unit, ActorFootprint& footprint) {
    if (!unit || (unit->type != UnitType::Player && unit->type != UnitType::Monster) || !unit->path) return false;
    if (AdmitActorFootprint(unit->type,unit->mode) != ActorFootprintAdmission::Current) return false;
    const auto* path = static_cast<const DynamicPath*>(unit->path);
    if (path->owner != unit || path->collisionFlag > UINT16_MAX || (path->collisionFlag & StaticMask)) return false;
    footprint = {int(path->x >> 16),int(path->y >> 16),path->collisionPattern,uint16_t(path->collisionFlag)};
    return SupportedFootprint(footprint);
}

// Only actors whose footprint can overlap the removed local footprint are
// needed: all other live occupancy, including reservations, stays untouched.
bool OverlappingActors(Unit* player, Pathing::Point center, std::vector<ActorFootprint>& actors) {
    size_t visited = 0;
    for (uint32_t type : {UnitType::Player,UnitType::Monster}) {
        for (int bucket = 0; bucket < 128; ++bucket) {
            for (Unit* unit = SyncedUnits[type][bucket]; unit; unit = unit->hashNext) {
                if (++visited > 4096) return false; // Reject incomplete enumeration, never truncate.
                if (unit->type != type) return false;
                if (unit == player || unit->act != player->act || !unit->path) continue;
                const auto* path = static_cast<const DynamicPath*>(unit->path);
                const int64_t dx = int64_t(path->x >> 16)-center.x, dy = int64_t(path->y >> 16)-center.y;
                if (dx < -2 || dx > 2 || dy < -2 || dy > 2) continue;
                const auto admission = AdmitActorFootprint(unit->type,unit->mode);
                if (admission == ActorFootprintAdmission::Corpse) continue;
                if (admission == ActorFootprintAdmission::Unavailable) return false;
                ActorFootprint footprint;
                if (!ReadActorFootprint(unit,footprint)) return false;
                actors.push_back(footprint);
            }
        }
    }
    return true;
}

bool CaptureGetHitRecovery(Unit* unit, int baseClass, ArrivalSourceDetails& details) {
    const auto* table = *reinterpret_cast<const uint8_t* const*>(0x96C8A4); // TXT_AnimTbls_Get 0x611D20
    if (!table || !MonStatsRow(baseClass)) return false;
    // Match the exact non-default record SetAnimData stores at 0x620F40.
    const auto* record = GetAnimationRecord(unit,details.classId,MonsterGetHitMode,UnitType::Monster,unit->inventory);
    if (reinterpret_cast<const uint8_t*>(record) == table + 0x404) return false; // fallback at 0x66AA02
    return CaptureRecoveryTiming(*unit,record,baseClass,GetUnitState(unit,1) != 0,details);
}

// No Lua calls here: a finalizer can invalidate layouts or close other fields.
const char* InitializeArrival(ArrivalSnapshot& snapshot, int radius, double speed, ArrivalRejection& rejection) {
    Unit* player = Player();
    if (!player || !UnitLevelId(player)) throw Script::Error("not in game");
    const int level = UnitLevelId(player);
    RefreshNear(player);
    const auto found = cache.levels.find(level);
    if (found == cache.levels.end()) {
        return "layout unavailable";
    }
    Room1* room = UnitRoom(player);
    if (!room) throw Script::Error("player room unavailable");
    snapshot.frame = *ClientFrame;
    snapshot.gameId = Scripting::CurrentGameId();
    snapshot.revision = mapRevision;
    snapshot.level = level;
    snapshot.playerId = player->guid;
    snapshot.playerSpeed = speed;
    if (snapshot.contactRequested) snapshot.playerSizeX = 2; // GetUnitSizeX 0x620528: all player classes.
    snapshot.center = PlayerCell(player);
    ActorFootprint own;
    if (!ReadActorFootprint(player,own)) return "own actor footprint unavailable";
    if (own.x != snapshot.center.x || own.y != snapshot.center.y) return "own actor position unavailable";
    std::vector<ActorFootprint> others;
    if (!OverlappingActors(player,snapshot.center,others)) return "overlapping actor footprints unavailable";
    LARGE_INTEGER captureStart;
    QueryPerformanceCounter(&captureStart);
    snapshot.capture = CaptureArrivalGrid(found->second->raw,snapshot.center,radius,uint16_t(level),own,others,
        [room](int x,int y) { return CheckCollision(room,x,y,ArrivalLiveMask); });
    snapshot.captureMs = ArrivalElapsed(captureStart,snapshot.frequency);
    const auto& grid = snapshot.capture.collision;
    snapshot.sources.reserve(snapshot.sourceDetails.size());
    for (size_t sourceIndex = 0; sourceIndex < snapshot.sourceDetails.size(); ++sourceIndex) {
        auto& details = snapshot.sourceDetails[sourceIndex];
        const char* sourceReason = nullptr;
        if (details.fromId) {
            Unit* unit = FindUnit(UnitType::Monster,details.id);
            const int sourceArea = unit && unit->type == UnitType::Monster ? UnitLevelId(unit) : 0;
            sourceReason = CaptureOrdinaryIdentity(unit,player->act,level,sourceArea,details,
                [unit](int& type,int& classId,int& mode) {
                    ResolveAnimationTransform(unit,&type,&classId,&mode,__FILE__,__LINE__);
                },snapshot.recoveryRequested);
            if (!sourceReason) {
                const uint8_t* row = MonStatsRow(details.classId);
                if (!row) sourceReason = "monster_class_unavailable";
                else if (!details.assumedPace) {
                    const auto& movement = *reinterpret_cast<const MonStatsMovement*>(row);
                    details.baseVelocity = movement.velocity;
                    details.raw96 = GetUnitStatRaw(unit,96,0);
                    details.current67 = GetUnitStat(unit,67,0);
                    // GetStepsOfMissileMovement 0x44DB10: MOV EAX,[0x7A04C4]; RET.
                    details.stepScale = *reinterpret_cast<const int32_t*>(0x7A04C4);
                    sourceReason = CalculateOrdinaryPace(details);
                    if (!sourceReason && details.mode == MonsterGetHitMode) {
                        if (CaptureGetHitRecovery(unit,movement.baseClass,details)) ++snapshot.recoverySources;
                        else sourceReason = "ordinary_recovery_unavailable";
                    }
                }
            }
            if (!sourceReason && snapshot.contactRequested)
                sourceReason = CaptureOrdinaryGeometry(GetMonStats2Geometry(details.classId),details);
        }
        const auto& source = details.source;
        const bool inside = details.positionAvailable && grid.Contains(source.x,source.y);
        if (sourceReason || !inside || grid.blocked[grid.Index(source.x,source.y)]) {
            rejection.sourceIndex = int(sourceIndex)+1;
            rejection.source = source;
            rejection.details = details;
            rejection.center = snapshot.center;
            rejection.origin = {grid.originX,grid.originY};
            rejection.frame = snapshot.frame;
            rejection.playerId = snapshot.playerId;
            rejection.level = snapshot.level;
            rejection.width = grid.width;
            rejection.height = grid.height;
            rejection.inside = inside;
            const auto& cached = found->second->raw;
            rejection.cachedKnown = details.positionAvailable && cached.Contains(source.x,source.y) && cached.LevelAt(source.x,source.y) == level;
            rejection.cachedBlocked = rejection.cachedKnown && cached.blocked[cached.Index(source.x,source.y)] != 0;
            rejection.ownCenter = details.positionAvailable && source.x == snapshot.center.x && source.y == snapshot.center.y;
            if (rejection.inside) rejection.liveBits = snapshot.capture.liveBits[grid.Index(source.x,source.y)];
            rejection.staticBits = StaticCollision(rejection.liveBits);
            return sourceReason ? sourceReason : "monster source outside snapshot or statically blocked";
        }
        snapshot.sources.push_back(source);
    }
    if (snapshot.contactRequested) {
        snapshot.contactSources.reserve(snapshot.sourceDetails.size());
        for (const auto& details : snapshot.sourceDetails)
            snapshot.contactSources.push_back({details.source.x,details.source.y,details.source.speed,details.sizeX,
                details.resolvedRange,details.recoveryPasses/25.0});
    }
    snapshot.ValidateInputs();
    return nullptr;
}

// Only owned POD is read here; table allocation may run map.invalidate finalizers.
void PushArrivalRejection(lua_State* L, const ArrivalRejection& rejection) {
    lua_createtable(L,0,24);
    Script::SetField(L,"source_index",rejection.sourceIndex);
    Script::SetField(L,"position_available",rejection.details.positionAvailable);
    if (rejection.details.fromId) {
        Script::SetField(L,"id",rejection.details.id);
        Script::SetField(L,"conditional",!rejection.details.assumedPace);
        if (rejection.details.assumedPace) Script::SetField(L,"assumed_speed",rejection.details.source.speed);
        if (rejection.details.identityAvailable) {
            Script::SetField(L,"class_id",rejection.details.classId);
            Script::SetField(L,"mode",rejection.details.mode);
        }
    }
    if (rejection.details.resolvedRange != -1) {
        Script::SetField(L,"size_x",rejection.details.sizeX);
        Script::SetField(L,"resolved_range",rejection.details.resolvedRange);
    }
    Script::SetField(L,"x",rejection.source.x);
    Script::SetField(L,"y",rejection.source.y);
    Script::SetField(L,"speed",rejection.source.speed);
    Script::SetField(L,"frame",rejection.frame);
    Script::SetField(L,"player_id",rejection.playerId);
    Script::SetField(L,"level",rejection.level);
    Script::SetField(L,"center_x",rejection.center.x);
    Script::SetField(L,"center_y",rejection.center.y);
    Script::SetField(L,"origin_x",rejection.origin.x);
    Script::SetField(L,"origin_y",rejection.origin.y);
    Script::SetField(L,"width",rejection.width);
    Script::SetField(L,"height",rejection.height);
    Script::SetField(L,"inside_snapshot",rejection.inside);
    Script::SetField(L,"cached_known",rejection.cachedKnown);
    Script::SetField(L,"static_cached",rejection.cachedBlocked);
    Script::SetField(L,"live_queried",rejection.inside && rejection.cachedKnown);
    Script::SetField(L,"live_bits",unsigned(rejection.liveBits));
    Script::SetField(L,"static_bits",unsigned(rejection.staticBits));
    Script::SetField(L,"own_center",rejection.ownCenter);
    Script::SetField(L,"provided_sources_complete",false);
    Script::SetField(L,"bounded",true);
}

int MapArrivalField(lua_State* L) {
    LARGE_INTEGER before;
    QueryPerformanceCounter(&before);
    if (lua_type(L,1) != LUA_TTABLE) throw Script::Error("arrival_field expects options");
    const int radius = int(ArrivalNumber(L,1,"radius",true));
    const double speed = ArrivalNumber(L,1,"speed");
    const bool contact = ReadArrivalContact(L,1);
    const bool recovery = ReadArrivalFlag(L,1,"recovery");
    const bool allowHypothetical = ReadArrivalFlag(L,1,"allow_hypothetical");
    if (recovery && !contact) throw Script::Error("arrival recovery requires contact=true");
    if (radius < 1 || radius > 40 || speed <= 0) throw Script::Error("arrival_field requires radius 1..40 and speed > 0");
    // Anchor ownership before parsing; acquire native/cache references afterwards.
    auto* handle = static_cast<ArrivalHandle*>(lua_newuserdata(L,sizeof(ArrivalHandle)));
    handle->identity = reinterpret_cast<uintptr_t>(handle);
    handle->snapshot = nullptr;
    luaL_getmetatable(L,ArrivalMetatable);
    lua_setmetatable(L,-2);
    handle->snapshot = new ArrivalSnapshot;
    handle->snapshot->contactRequested = contact;
    handle->snapshot->recoveryRequested = recovery;
    QueryPerformanceFrequency(&handle->snapshot->frequency);
    Script::RawField(L,1,"monsters");
    const int count = ArrivalSourceCount(L,-1);
    for (int i = 1; i <= count; ++i) {
        lua_rawgeti(L,-1,i);
        const auto source = ReadArrivalSource(L,-1,contact);
        if (recovery && source.assumedPace && !allowHypothetical)
            throw Script::Error("arrival recovery with assumed_speed requires allow_hypothetical=true");
        handle->snapshot->assumedSources += source.assumedPace;
        handle->snapshot->sourceDetails.push_back(source);
        lua_pop(L,1);
    }
    lua_pop(L,1);
    ArrivalRejection rejection;
    const char* unavailable = InitializeArrival(*handle->snapshot,radius,speed,rejection);
    if (unavailable) {
        delete handle->snapshot;
        handle->snapshot = nullptr;
        lua_pushnil(L);
        lua_pushstring(L,unavailable);
        if (rejection.sourceIndex) {
            PushArrivalRejection(L,rejection);
            return 3;
        }
        return 2;
    }
    handle->snapshot->constructionMs = ArrivalElapsed(before,handle->snapshot->frequency);
    return 1;
}

int ArrivalRetreat(lua_State* L) {
    if (!lua_checkstack(L,12)) throw Script::Error("arrival retreat: insufficient Lua stack");
    auto* input = new (lua_newuserdata(L,sizeof(ArrivalRetreatInput))) ArrivalRetreatInput;
    ReadArrivalRetreat(L,2,*input);
    auto* output = new (lua_newuserdata(L,sizeof(ArrivalRetreatOutput))) ArrivalRetreatOutput;
    {
        // Parsing and scratch allocation may close the field. Acquire it afterwards;
        // no Lua calls while native references and the solver's owning vectors exist.
        const auto& snapshot = RequireArrival(L);
        if (snapshot.failed) throw Script::Error("arrival field search failed");
        if (!snapshot.Complete()) throw Script::Error("arrival field is not complete");
        ComputeArrivalRetreat(snapshot.capture.collision,snapshot.capture.occupied,
            snapshot.Deadlines(),snapshot.playerSpeed,snapshot.center,*input,*output,snapshot.contactRequested,
            snapshot.assumedSources != 0,snapshot.recoverySources != 0);
        output->frame = snapshot.frame;
        output->playerId = snapshot.playerId;
        output->level = snapshot.level;
    }
    return PushArrivalRetreat(L,*output);
}

int ArrivalStep(lua_State* L) {
    auto& snapshot = RequireArrival(L);
    if (snapshot.failed) throw Script::Error("arrival field search failed");
    LARGE_INTEGER before;
    QueryPerformanceCounter(&before);
    try {
        // QPC is a soft scheduling budget: allocation and each chunk can overrun.
        // A deterministic run counts work instead (WorkDeadline::IgnoreWallTime): what a
        // step finishes, and so what the script allocates after it, must not depend on
        // the machine's speed. 16 chunks are 1,024 units, about what a millisecond did.
        const int DeterministicChunks = 16;
        int chunks = 0;
        while (!snapshot.Complete()) {
            snapshot.Advance(64);
            if (WorkDeadline::IgnoreWallTime ? ++chunks >= DeterministicChunks
                : ArrivalElapsed(before,snapshot.frequency) >= 1.0) break;
        }
    } catch (...) {
        snapshot.failed = true;
        snapshot.lastStepMs = ArrivalElapsed(before,snapshot.frequency);
        snapshot.totalStepMs += snapshot.lastStepMs;
        throw;
    }
    snapshot.lastStepMs = ArrivalElapsed(before,snapshot.frequency);
    snapshot.totalStepMs += snapshot.lastStepMs;
    lua_pushboolean(L,snapshot.Complete());
    return 1;
}

int ArrivalSample(lua_State* L) {
    struct Values { double player, monster, clearance; uint32_t component; bool contactRequested; double contact; const char* scope; } values;
    {
        const auto& snapshot = RequireArrival(L);
        if (!snapshot.Complete()) throw Script::Error("arrival field is not complete");
        const int x = Script::ArgInt(L,2), y = Script::ArgInt(L,3);
        const auto& grid = snapshot.capture.collision;
        if (!grid.Contains(x,y)) throw Script::Error("sample is outside arrival snapshot");
        const size_t i = grid.Index(x,y);
        const auto& fields = snapshot.geometry->Result();
        values = {snapshot.player->Result()[i],snapshot.monsters->Result()[i],fields.wallClearance[i],fields.component[i],
            snapshot.contactRequested,snapshot.contactRequested ? snapshot.contacts->Result()[i] : 0,
            snapshot.Scope()};
    }
    // Lua allocation may collect another finalizer that closes this field.
    lua_createtable(L,0,8);
    Script::SetField(L,"player_seconds",values.player);
    Script::SetField(L,"monster_seconds",values.monster);
    if (values.contactRequested) Script::SetField(L,"contact_seconds",values.contact);
    Script::SetField(L,"wall_clearance",values.clearance);
    Script::SetField(L,"component",values.component);
    Script::SetField(L,"bounded",true);
    Script::SetField(L,"within_snapshot",true);
    Script::SetField(L,"scope",values.scope);
    return 1;
}

int ArrivalInfo(lua_State* L) {
    struct Values {
        uint32_t frame, playerId;
        int level, centerX, centerY, originX, originY, width, height, count;
        bool complete, failed, contactRequested;
        const char* scope;
        int playerSizeX, assumedSources, recoverySources;
        Pathing::ContactArrivalWork contactWork;
        double construction, capture, lastStep, totalStep;
    } values;
    ArrivalSourceDetails sources[128];
    {
        const auto& snapshot = RequireArrival(L);
        const auto& grid = snapshot.capture.collision;
        values = {snapshot.frame,snapshot.playerId,snapshot.level,snapshot.center.x,snapshot.center.y,
            grid.originX,grid.originY,grid.width,grid.height,int(snapshot.sources.size()),snapshot.Complete(),snapshot.failed,
            snapshot.contactRequested,snapshot.Scope(),snapshot.playerSizeX,snapshot.assumedSources,snapshot.recoverySources,
            snapshot.ContactWork(),
            snapshot.constructionMs,snapshot.captureMs,snapshot.lastStepMs,snapshot.totalStepMs};
        std::copy(snapshot.sourceDetails.begin(),snapshot.sourceDetails.end(),sources);
    }
    lua_createtable(L,0,18);
    Script::SetField(L,"frame",values.frame);
    Script::SetField(L,"level",values.level);
    Script::SetField(L,"player_id",values.playerId);
    Script::SetField(L,"center_x",values.centerX);
    Script::SetField(L,"center_y",values.centerY);
    Script::SetField(L,"origin_x",values.originX);
    Script::SetField(L,"origin_y",values.originY);
    Script::SetField(L,"width",values.width);
    Script::SetField(L,"height",values.height);
    Script::SetField(L,"monster_count",values.count);
    Script::SetField(L,"complete",values.complete);
    Script::SetField(L,"failed",values.failed);
    Script::SetField(L,"contact",values.contactRequested);
    Script::SetField(L,"scope",values.scope);
    if (values.contactRequested) {
        Script::SetField(L,"player_size_x",values.playerSizeX);
        Script::SetField(L,"assumed_sources",values.assumedSources);
        Script::SetField(L,"recovery_sources",values.recoverySources);
        PushContactWork(L,values.contactWork);
        lua_setfield(L,-2,"contact_work");
    }
    Script::SetField(L,"bounded",true);
    Script::SetField(L,"provided_sources_complete",true);
    Script::SetField(L,"construction_ms",values.construction);
    Script::SetField(L,"capture_ms",values.capture);
    Script::SetField(L,"last_step_ms",values.lastStep);
    Script::SetField(L,"total_step_ms",values.totalStep);
    lua_createtable(L,values.count,0);
    for (int i = 0; i < values.count; ++i) {
        PushArrivalSource(L,sources[i]);
        lua_rawseti(L,-2,i+1);
    }
    lua_setfield(L,-2,"sources");
    return 1;
}

int ArrivalProject(lua_State* L) {
    const auto began = std::chrono::steady_clock::now();
    if (!lua_checkstack(L,16)) throw Script::Error("arrival projection: insufficient Lua stack");
    auto* input = new (lua_newuserdata(L,sizeof(ProjectionInput))) ProjectionInput;
    ReadProjection(L,*input);
    const ProjectionWallBudget<> budget{began,input->maxMs};
    const auto deadline = budget.Native();
    auto* output = deadline.Expired() ? nullptr : NewProjectionOutput(L,*input);
    {
        // After handle validation, no Lua calls until every native reference and owning vector has
        // gone out of scope. Parsing/output-scratch allocation can close the field.
        const auto& snapshot = RequireArrival(L);
        if (snapshot.failed) throw Script::Error("arrival field search failed");
        Unit* player = Player();
        if (!player || LeavingGame() || snapshot.frame != *ClientFrame || snapshot.playerId != player->guid
            || snapshot.level != UnitLevelId(player))
            throw Script::Error("arrival projection requires current capture frame/player/area");
        double x, y;
        if (!Position(player,x,y) || x != input->start.x || y != input->start.y || input->size != 2)
            throw Script::Error("arrival projection start must match actual player position and size");
        // GetUnitSizeX 0x620528 returns2 for every player class, including transforms.
        if (!snapshot.capture.collision.Contains(int(std::floor(x)),int(std::floor(y))))
            throw Script::Error("arrival projection start is outside snapshot");
        if (output && ComputeArrivalProjection(snapshot.capture.collision,snapshot.capture.occupied,*input,*output,deadline)) {
            output->frame = snapshot.frame;
            output->playerId = snapshot.playerId;
            output->level = snapshot.level;
        } else output = nullptr;
    }
    return PublishProjection(L,output,deadline);
}

template <typename T> size_t VectorBytes(const std::vector<T>& v) { return v.capacity() * sizeof(T); }

size_t GridBytes(const Pathing::Grid& grid) { return VectorBytes(grid.blocked) + VectorBytes(grid.level); }

// Heap held by the layout cache and coverage (rooms the game activated for them are game memory).
size_t CacheBytes() {
    size_t total = cache.PendingGridBytes() + cache.GoalSearchBytes();
    const auto* pinned = cache.GoalGrid();
    for (const auto* slot : {cache.grid.get(), cache.tight.get(), pinned != cache.grid.get() ? pinned : nullptr}) {
        if (slot) total += sizeof(GridSnapshot) + sizeof(Pathing::Grid) + GridBytes(*slot->grid) + VectorBytes(slot->levels);
    }
    for (const auto& [id, info] : cache.levels) {
        total += sizeof(LevelInfo) + GridBytes(info->raw) + VectorBytes(info->doorOnly) + VectorBytes(info->rooms)
            + VectorBytes(info->presets) + VectorBytes(info->doors);
    }
    for (const auto& [id, exits] : cache.exitSnapshots) total += sizeof(exits) + VectorBytes(exits.rows);
    return total + coverage.SeenBytes();
}

const bool reported = (Script::RegisterMemoryUse("map", CacheBytes), true);

const bool registered = (Script::RegisterModule(Script::InGame, [](lua_State* L) {
    // A fresh game script starts from fresh layouts and coverage.
    cache.Reset(mapRevision);
    coverage = ExploreCoverage();
    NativeExploreJobs::Register(L);
    NativeDetourJobs::Register(L);
    NativeRetreatJobs::Register(L);
    luaL_newmetatable(L,ArrivalMetatable);
    lua_pushliteral(L,"immutable local arrival snapshot");
    lua_setfield(L,-2,"__metatable");
    lua_pushcfunction(L,Script::Bind<ArrivalClose>);
    lua_setfield(L,-2,"__gc");
    lua_newtable(L);
    static const luaL_Reg arrivalMethods[] = {
        { "step", Script::Bind<ArrivalStep> },
        { "sample", Script::Bind<ArrivalSample> },
        { "retreat", Script::Bind<ArrivalRetreat> },
        { "retreat_leg", Script::Bind<QueryArrivalRetreatLeg<NativeArrivalRetreatSource>> },
        { "contact_legs", Script::Bind<QueryArrivalContactLegs<NativeArrivalRetreatSource>> },
        { "begin_retreat", Script::Bind<NativeRetreatJobs::Begin> },
        { "info", Script::Bind<ArrivalInfo> },
        { "project", Script::Bind<ArrivalProject> },
        { "close", Script::Bind<ArrivalClose> },
        { nullptr, nullptr },
    };
    luaL_setfuncs(L,arrivalMethods,0);
    lua_setfield(L,-2,"__index");
    lua_pop(L,1);
    luaL_newmetatable(L,LevelPathMetatable);
    lua_pushliteral(L,"padded level path job");
    lua_setfield(L,-2,"__metatable");
    lua_pushcfunction(L,Script::Bind<LevelPathClose>);
    lua_setfield(L,-2,"__gc");
    static const luaL_Reg levelPathMethods[] = {
        { "step", Script::Bind<LevelPathStep> },
        { "result", Script::Bind<LevelPathResult> },
        { "observation", Script::Bind<LevelPathObservation> },
        { "close", Script::Bind<LevelPathClose> },
        { nullptr, nullptr },
    };
    lua_newtable(L);
    luaL_setfuncs(L,levelPathMethods,0);
    lua_setfield(L,-2,"__index");
    lua_pop(L,1);
    NativeSafeSpotJobs::Register(L);
    static const luaL_Reg functions[] = {
        { "arrival_field", Script::Bind<MapArrivalField> },
        { "path", Script::Bind<MapPath> },
        { "path_to_level", Script::Bind<MapPathToLevel> },
        { "begin_path", Script::Bind<MapBeginPath> },
        { "begin_level_path", Script::Bind<MapBeginLevelPath> },
        { "begin_detour", Script::Bind<NativeDetourJobs::Begin> },
        { "route_job_holder", Script::Bind<MapRouteJobHolder> },
        { "walkable", Script::Bind<MapWalkable> },
        { "line_clear", Script::Bind<MapLineClear> },
        { "safe_spot", Script::Bind<MapSafeSpot> },
        { "safe_spot_pair", Script::Bind<MapSafeSpotPair> },
        { "begin_safe_spot", Script::Bind<NativeSafeSpotJobs::Begin> },
        { "passage", Script::Bind<NativeSafeSpotJobs::Passage> },
        { "evaluate_safe_leg", Script::Bind<NativeSafeSpotJobs::EvaluateLeg> },
        { "coordinate_endpoint_clear", Script::Bind<NativeSafeSpotJobs::CoordinateEndpoint> },
        { "missile_exposure", Script::Bind<MapMissileExposure> },
        { "missile_loss", Script::Bind<MapMissileLoss> },
        { "missile_losses", Script::Bind<MapMissileLosses> },
        { "hazard_clear", Script::Bind<MapHazardClear> },
        { "line_of_sight", Script::Bind<MapLineOfSight> },
        { "rooms", Script::Bind<MapRooms> },
        { "presets", Script::Bind<MapPresets> },
        { "exits", Script::Bind<MapExits> },
        { "doors", Script::Bind<MapDoors> },
        { "bounds", Script::Bind<MapBounds> },
        { "current_room", Script::Bind<MapCurrentRoom> },
        { "room_state", Script::Bind<MapRoomState> },
        { "rooms_shown", Script::Bind<MapRoomsShown> },
        { "fresh_room", Script::Bind<MapFreshRoom> },
        { "invalidate", Script::Bind<MapInvalidate> },
        { "explore_reset", Script::Bind<MapExploreReset> },
        { "explore_mark", Script::Bind<MapExploreMark> },
        { "explore_mark_rooms", Script::Bind<MapExploreMarkRooms> },
        { "explore_next", Script::Bind<MapExploreNext> },
        { "explore_choose", Script::Bind<MapExploreChoose> },
        { "begin_explore", Script::Bind<NativeExploreJobs::Begin> },
        { "explore_seen", Script::Bind<MapExploreSeen> },
        { "explore_plan", Script::Bind<MapExplorePlan> },
        { nullptr, nullptr },
    };
    lua_newtable(L);
    luaL_setfuncs(L, functions, 0);
    lua_setglobal(L, "map");
}), true);

}

uint64_t CollisionRevision() { return mapRevision; }

}
