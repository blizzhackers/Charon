#pragma once

#include "headers/script_game.h"
#include "headers/script_host.h"
#include <algorithm>
#include <cmath>

namespace Game {

constexpr int LightningUniqueMissile = 195;
constexpr int RandomizedMissilePath = 10;

struct MissilePathSnapshot {
    uint64_t gameId;
    uint32_t frame, id, mode, x, y, pathFlags;
    int area, pathIndex, pathCount, clientDo, missileFrame;
    int32_t velocity, acceleration, maxVelocity, accelerationCounter, directionX, directionY, stepScale;
    bool ownerAvailable, pathTargetPresent;
    uint32_t ownerType, ownerGuid;
    PathPoint points[sizeof(DynamicPath::points) / sizeof(PathPoint)];
};

inline uint32_t ReadMissilePathId(lua_State* L) {
    const double id = Script::ArgNumber(L, 1);
    if (!(id >= 0 && id <= UINT32_MAX) || std::floor(id) != id)
        throw Script::Error("missile id must be an unsigned 32-bit integer");
    return uint32_t(id);
}

inline const char* CaptureMissilePath(const Unit* unit, uint32_t id, uint64_t gameId, uint32_t frame,
    const MissilesTxt* row, int32_t stepScale, MissilePathSnapshot& out) {
    if (!gameId) return "not_in_game";
    if (!unit || unit->type != UnitType::Missile || unit->guid != id) return "missile_unavailable";
    if (unit->classId != LightningUniqueMissile) return "unsupported_missile_class";
    const auto* path = static_cast<const DynamicPath*>(unit->path);
    if (!path) return "no_path";
    if (path->owner != unit) return "path_owner_mismatch";
    if (path->pathType != RandomizedMissilePath) return "unsupported_path_type";
    if (path->pointCount < 0 || path->pointCount > int(sizeof(out.points) / sizeof(PathPoint)) ||
        path->pointIndex < 0 || path->pointIndex > path->pointCount) return "invalid_path";
    if (!(path->flags & 0x20) || path->pointIndex == path->pointCount || path->velocity == 0) return "inactive_path";
    const auto* room = path->room;
    if (!room || !room->room2 || !room->room2->level || room->room2->level->id <= 0) return "area_unavailable";
    const auto* data = static_cast<const MissileFrameData*>(unit->data);
    if (!data || !row) return "missile_data_unavailable";

    out.gameId = gameId;
    out.frame = frame;
    out.id = unit->guid;
    out.mode = unit->mode;
    out.area = room->room2->level->id;
    out.x = path->x;
    out.y = path->y;
    out.pathFlags = path->flags;
    out.pathIndex = path->pointIndex;
    out.pathCount = path->pointCount;
    out.pathTargetPresent = path->targetToken != nullptr;
    out.clientDo = row->clientDo;
    out.missileFrame = data->currentFrame;
    out.velocity = path->velocity;
    out.directionX = path->directionX;
    out.directionY = path->directionY;
    out.acceleration = path->acceleration;
    if (out.acceleration) {
        out.maxVelocity = path->maxVelocity;
        out.accelerationCounter = path->accelerationCounter;
    }
    out.stepScale = stepScale;
    out.ownerAvailable = (unit->flagsEx & 0x400) != 0;
    if (out.ownerAvailable) {
        out.ownerType = unit->ownerType;
        out.ownerGuid = unit->ownerGuid;
    }
    std::copy_n(path->points + out.pathIndex, out.pathCount - out.pathIndex, out.points);
    return nullptr;
}

inline int PushMissilePath(lua_State* L, const MissilePathSnapshot& snapshot, const char* reason) {
    if (reason) {
        lua_pushnil(L);
        lua_pushstring(L, reason);
        return 2;
    }
    lua_createtable(L, 0, 24);
    Script::SetField(L, "game_id", double(snapshot.gameId));
    Script::SetField(L, "frame", double(snapshot.frame));
    Script::SetField(L, "id", double(snapshot.id));
    Script::SetField(L, "class_id", LightningUniqueMissile);
    Script::SetField(L, "mode", double(snapshot.mode));
    Script::SetField(L, "area", snapshot.area);
    Script::SetField(L, "x", snapshot.x / 65536.0);
    Script::SetField(L, "y", snapshot.y / 65536.0);
    Script::SetField(L, "path_type", RandomizedMissilePath);
    Script::SetField(L, "path_flags", double(snapshot.pathFlags));
    Script::SetField(L, "path_index", snapshot.pathIndex);
    Script::SetField(L, "path_count", snapshot.pathCount);
    Script::SetField(L, "path_target_present", snapshot.pathTargetPresent);
    Script::SetField(L, "client_do", snapshot.clientDo);
    Script::SetField(L, "missile_frame", snapshot.missileFrame);
    Script::SetField(L, "velocity", snapshot.velocity);
    Script::SetField(L, "direction_x4096", snapshot.directionX);
    Script::SetField(L, "direction_y4096", snapshot.directionY);
    Script::SetField(L, "acceleration", snapshot.acceleration);
    if (snapshot.acceleration) {
        Script::SetField(L, "max_velocity", snapshot.maxVelocity);
        Script::SetField(L, "acceleration_counter", snapshot.accelerationCounter);
    }
    Script::SetField(L, "step_scale", snapshot.stepScale);
    if (snapshot.ownerAvailable) {
        Script::SetField(L, "owner_type", double(snapshot.ownerType));
        Script::SetField(L, "owner", double(snapshot.ownerGuid));
    }
    const int count = snapshot.pathCount - snapshot.pathIndex;
    lua_createtable(L, count, 0);
    for (int i = 0; i < count; ++i) {
        lua_createtable(L, 0, 2);
        Script::SetField(L, "x", int(snapshot.points[i].x));
        Script::SetField(L, "y", int(snapshot.points[i].y));
        lua_rawseti(L, -2, i + 1);
    }
    lua_setfield(L, -2, "points");
    return 1;
}

}
