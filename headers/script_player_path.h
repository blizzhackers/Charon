#pragma once

#include "headers/player_path_kinematics.h"
#include "headers/script_game.h"
#include "headers/script_host.h"

namespace Game {

struct PlayerPathCapture {
    PlayerPathSnapshot path;
    uint64_t gameId;
    uint32_t frame, playerId;
    int area;
    uint16_t goalX, goalY;
};

template<class ReadStamina>
const char* CapturePlayerPath(const Unit* player, uint64_t gameId, uint32_t frame,
    int32_t stepScale, ReadStamina readStamina, PlayerPathCapture& out) {
    if (!gameId || !player || player->type != UnitType::Player) return "no_player";
    const auto* path = static_cast<const DynamicPath*>(player->path);
    if (!path) return "no_path";
    if (path->owner != player) return "path_owner_mismatch";
    const auto* room = path->room;
    const int area = room && room->room2 && room->room2->level ? room->room2->level->id : 0;
    if (area <= 0) return "room_unavailable";
    const int index = path->pointIndex, count = path->pointCount;
    if (count < 0 || count > MaxPlayerPathPoints || index < 0 || index > count) return "invalid_path";
    if (!(path->flags & 0x20) || index == count || !path->velocity) return "inactive_path";

    out.gameId = gameId;
    out.frame = frame;
    out.playerId = player->guid;
    out.area = area;
    out.goalX = path->goalX;
    out.goalY = path->goalY;
    auto& captured = out.path;
    captured.x = path->x;
    captured.y = path->y;
    captured.mode = player->mode;
    captured.pathFlags = path->flags;
    captured.pathType = path->pathType;
    captured.pathIndex = index;
    captured.pathCount = count;
    captured.directionX = path->directionX;
    captured.directionY = path->directionY;
    captured.velocity = path->velocity;
    captured.acceleration = path->acceleration;
    captured.stepScale = stepScale;
    captured.runStamina = player->mode == 3 && player->stats ? readStamina(player) : 0;
    // As in CaptureCastStart, transform resolution is gated by flagsEx bit 8.
    captured.ordinaryLocalPlayer = player->classId >= 0 && player->classId < 7 &&
        !(player->flags & 0x10000) && !(player->flagsEx & 8) && !player->animationSequence;
    captured.pathTargetPresent = path->targetToken != nullptr;
    const auto* actions = static_cast<const PlayerData*>(player->data);
    captured.queuedOrPendingAction = !actions || actions->pending || actions->queuedAction;
    for (int i = index; i < count; ++i) captured.points[i-index] = {path->points[i].x,path->points[i].y};
    return nullptr;
}

inline const char* PlayerProjectionStatus(PlayerPathEnd end) {
    switch (end) {
    case PlayerPathEnd::Horizon: return "horizon";
    case PlayerPathEnd::PathEnd: return "path_end";
    case PlayerPathEnd::UnsupportedState: return "unsupported_state";
    case PlayerPathEnd::TargetOrAction: return "target_or_action";
    case PlayerPathEnd::PaceUnavailable: return "pace_unavailable";
    case PlayerPathEnd::InvalidInput: return "invalid_input";
    case PlayerPathEnd::ArithmeticLimit: return "arithmetic_limit";
    }
    return "invalid_input";
}

template<class Capture>
int ReadAndPushPlayerPath(lua_State* L, Capture capture) {
    if (lua_gettop(L) != 1) throw Script::Error("player_path expects a frame count");
    const int frames = Script::ArgInt(L,1);
    if (frames < 0 || frames > MaxPlayerPathFrames) throw Script::Error("player path frames must be 0..16");
    PlayerPathCapture snapshot{};
    if (const char* reason = capture(snapshot)) {
        lua_pushnil(L);
        lua_pushstring(L,reason);
        return 2;
    }
    const auto& path = snapshot.path;
    const auto prefix = ProjectPlayerPath(path,frames);
    lua_createtable(L,0,21);
    Script::SetField(L,"game_id",double(snapshot.gameId));
    Script::SetField(L,"frame",snapshot.frame);
    Script::SetField(L,"player_id",snapshot.playerId);
    Script::SetField(L,"area",snapshot.area);
    Script::SetField(L,"goal_x",int(snapshot.goalX));
    Script::SetField(L,"goal_y",int(snapshot.goalY));
    Script::SetField(L,"x",path.x/65536.0);
    Script::SetField(L,"y",path.y/65536.0);
    Script::SetField(L,"mode",path.mode);
    Script::SetField(L,"path_type",path.pathType);
    Script::SetField(L,"path_flags",path.pathFlags);
    Script::SetField(L,"path_index",path.pathIndex);
    Script::SetField(L,"path_count",path.pathCount);
    Script::SetField(L,"direction_x4096",path.directionX);
    Script::SetField(L,"direction_y4096",path.directionY);
    Script::SetField(L,"velocity",path.velocity);
    Script::SetField(L,"acceleration",path.acceleration);
    Script::SetField(L,"step_scale",path.stepScale);
    Script::SetField(L,"run_stamina_raw",path.runStamina);
    Script::SetField(L,"path_target_present",path.pathTargetPresent);
    Script::SetField(L,"queued_or_pending",path.queuedOrPendingAction);
    const int remaining = path.pathCount-path.pathIndex;
    lua_createtable(L,remaining,0);
    for (int i = 0; i < remaining; ++i) {
        lua_createtable(L,0,2);
        Script::SetField(L,"x",int(path.points[i].x));
        Script::SetField(L,"y",int(path.points[i].y));
        lua_rawseti(L,-2,i+1);
    }
    lua_setfield(L,-2,"points");
    lua_createtable(L,0,4);
    Script::SetField(L,"conditional",true);
    Script::SetField(L,"requested_frames",frames);
    Script::SetField(L,"status",PlayerProjectionStatus(prefix.end));
    lua_createtable(L,prefix.count,0);
    for (int i = 0; i < prefix.count; ++i) {
        const auto& step = prefix.steps[i];
        lua_createtable(L,0,7);
        Script::SetField(L,"frame_offset",i+1);
        Script::SetField(L,"x",step.x/65536.0);
        Script::SetField(L,"y",step.y/65536.0);
        Script::SetField(L,"path_index",step.nextPathIndex);
        Script::SetField(L,"consumed",step.consumed);
        Script::SetField(L,"direction_x4096",step.nextDirectionX);
        Script::SetField(L,"direction_y4096",step.nextDirectionY);
        lua_rawseti(L,-2,i+1);
    }
    lua_setfield(L,-2,"steps");
    return 2;
}

} // namespace Game
