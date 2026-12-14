#pragma once

#include "arrival_source.h"
#include <algorithm>
#include <type_traits>

namespace Game {

constexpr int MaxMonsterMotionPoints = 78;
constexpr int DefaultMonsterMotionPoints = 8;

struct MonsterMotionSnapshot {
    uint64_t gameId;
    uint32_t frame, id, mode, x, y, pathFlags;
    int classId, area, pathType, pathIndex, pathCount, pointsCount;
    int32_t velocity, directionX, directionY, stepScale, acceleration, maxVelocity, accelerationCounter;
    uint16_t targetX, targetY, goalX, goalY;
    bool targetPresent;
    PathPoint points[MaxMonsterMotionPoints];
};
static_assert(std::is_trivially_copyable_v<MonsterMotionSnapshot>);
static_assert(MaxMonsterMotionPoints == sizeof(DynamicPath::points)/sizeof(PathPoint));

// Uses the same ordinary client locomotion admission as arrival_field; no prediction.
template<class Transform>
const char* CaptureMonsterMotion(const Unit* unit, uint32_t id, uint64_t gameId, uint32_t frame,
    uint8_t act, int area, int32_t stepScale, int maxPoints, Transform transform, MonsterMotionSnapshot& out) {
    if (!gameId || area <= 0) return "not_in_game";
    if (!unit || unit->type != UnitType::Monster || unit->guid != id) return "no_monster";
    if (maxPoints < 1 || maxPoints > MaxMonsterMotionPoints) return "invalid_point_limit";
    const auto* path = static_cast<const DynamicPath*>(unit->path);
    if (!path) return "monster_path_or_stats_unavailable";
    if (path->owner != unit) return "monster_path_owner_unavailable";
    const auto* room = path->room;
    const int sourceArea = room && room->room2 && room->room2->level ? room->room2->level->id : 0;
    ScriptMap::ArrivalSourceDetails identity;
    identity.id = id;
    if (const char* reason = ScriptMap::CaptureOrdinaryIdentity(unit,act,area,sourceArea,identity,transform)) return reason;
    const int count = path->pointCount, index = path->pointIndex;
    if (count < 0 || count > MaxMonsterMotionPoints || index < 0 || index > count) return "invalid_path";
    if (!(path->flags & 0x20) || index == count || path->velocity <= 0) return "inactive_path";
    out = {};
    out.gameId = gameId; out.frame = frame; out.id = id; out.mode = unit->mode;
    out.classId = unit->classId; out.area = sourceArea;
    out.x = path->x; out.y = path->y;
    out.pathType = path->pathType; out.pathFlags = path->flags;
    out.pathIndex = index; out.pathCount = count;
    out.velocity = path->velocity; out.directionX = path->directionX; out.directionY = path->directionY;
    out.stepScale = stepScale; out.acceleration = path->acceleration;
    out.maxVelocity = path->maxVelocity; out.accelerationCounter = path->accelerationCounter;
    out.targetPresent = path->targetToken != nullptr;
    out.targetX = uint16_t(path->targetX); out.targetY = uint16_t(path->targetY);
    out.goalX = path->goalX; out.goalY = path->goalY;
    out.pointsCount = (std::min)(maxPoints,count-index);
    for (int i = 0; i < out.pointsCount; ++i) out.points[i] = path->points[index+i];
    return nullptr;
}

template<class Capture>
int ReadAndPushMonsterMotion(lua_State* L, Capture capture) {
    if (lua_gettop(L) < 1 || lua_gettop(L) > 2) throw Script::Error("monster_motion expects id and optional max_points");
    const double id = Script::ArgNumber(L,1);
    if (!std::isfinite(id) || id < 0 || id > UINT32_MAX || id != std::floor(id))
        throw Script::Error("monster id must be an unsigned 32-bit integer");
    const int limit = Script::OptInt(L,2,DefaultMonsterMotionPoints);
    if (limit < 1 || limit > MaxMonsterMotionPoints) throw Script::Error("monster motion max_points must be 1..78");
    MonsterMotionSnapshot snapshot{};
    if (const char* reason = capture(uint32_t(id),limit,snapshot)) {
        lua_pushnil(L); lua_pushstring(L,reason); return 2;
    }
    // No live path/unit/room reads after the first Lua allocation.
    lua_createtable(L,0,29);
    Script::SetField(L,"game_id",double(snapshot.gameId));
    Script::SetField(L,"frame",snapshot.frame);
    Script::SetField(L,"id",snapshot.id);
    Script::SetField(L,"class_id",snapshot.classId);
    Script::SetField(L,"area",snapshot.area);
    Script::SetField(L,"mode",snapshot.mode);
    Script::SetField(L,"active",true);
    Script::SetField(L,"x16",snapshot.x); Script::SetField(L,"y16",snapshot.y);
    Script::SetField(L,"x",snapshot.x/65536.0); Script::SetField(L,"y",snapshot.y/65536.0);
    Script::SetField(L,"path_type",snapshot.pathType); Script::SetField(L,"path_flags",snapshot.pathFlags);
    Script::SetField(L,"path_index",snapshot.pathIndex); Script::SetField(L,"path_count",snapshot.pathCount);
    Script::SetField(L,"velocity",snapshot.velocity);
    Script::SetField(L,"direction_x4096",snapshot.directionX); Script::SetField(L,"direction_y4096",snapshot.directionY);
    Script::SetField(L,"step_scale",snapshot.stepScale); Script::SetField(L,"acceleration",snapshot.acceleration);
    Script::SetField(L,"max_velocity",snapshot.maxVelocity); Script::SetField(L,"acceleration_counter",snapshot.accelerationCounter);
    Script::SetField(L,"target_x",int(snapshot.targetX)); Script::SetField(L,"target_y",int(snapshot.targetY));
    Script::SetField(L,"goal_x",int(snapshot.goalX)); Script::SetField(L,"goal_y",int(snapshot.goalY));
    Script::SetField(L,"path_target_present",snapshot.targetPresent);
    Script::SetField(L,"points_complete",snapshot.pointsCount == snapshot.pathCount-snapshot.pathIndex);
    lua_createtable(L,snapshot.pointsCount,0);
    for (int i = 0; i < snapshot.pointsCount; ++i) {
        lua_createtable(L,0,2);
        Script::SetField(L,"x",int(snapshot.points[i].x)); Script::SetField(L,"y",int(snapshot.points[i].y));
        lua_rawseti(L,-2,i+1);
    }
    lua_setfield(L,-2,"points");
    return 1;
}

} // namespace Game
