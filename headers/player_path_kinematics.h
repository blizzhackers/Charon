#pragma once

#include "headers/path_kinematics.h"

namespace Game {

constexpr int MaxPlayerPathFrames = 16;
constexpr int MaxPlayerPathPoints = 78; // DynamicPath+0x9C..0x1D4

enum class PlayerPathEnd { Horizon, PathEnd, UnsupportedState, TargetOrAction, PaceUnavailable, InvalidInput, ArithmeticLimit };

struct PlayerPathSnapshot {
    uint32_t x, y; // DynamicPath+0x00/+0x04, unsigned 16.16 world subtiles
    uint32_t mode, pathFlags; // Unit+0x10, DynamicPath+0x34
    int32_t pathType, pathIndex, pathCount; // DynamicPath+0x3C/+0x24/+0x28
    int32_t directionX, directionY, velocity, acceleration; // DynamicPath+0x6A/+0x6E/+0x7C/+0x88
    int32_t stepScale; // signed client 0x7A04C4 (0x44DB10)
    int32_t runStamina; // raw current stat 10. Required positive in mode 3.
    bool ordinaryLocalPlayer; // caller verified alive, untransformed, no sequence/special locomotion, owned loaded path
    bool pathTargetPresent; // actual +0x58 token, even when its identity cannot be resolved
    bool queuedOrPendingAction; // caller verified neither queued nor pending at capture
    struct Waypoint { uint16_t x, y; };
    Waypoint points[MaxPlayerPathPoints]; // frozen suffix begins at points[0], not pathIndex
};

struct PlayerPathPose {
    uint32_t x, y;
    int32_t nextPathIndex; // 0 on reset, otherwise the native absolute index
    int32_t consumed; // waypoints consumed from the suffix, including identical centered entries
    int32_t nextDirectionX, nextDirectionY; // zero sentinel on reset
};

struct PlayerPathPrefix {
    PlayerPathEnd end = PlayerPathEnd::InvalidInput;
    int count = 0;
    PlayerPathPose steps[MaxPlayerPathFrames]{};
};

// Each emitted pose follows one 0x4633B8 -> 0x4807F5 advance, before
// later player mode/collision handling. One such call per client update
// for Walk/Run (0x711E18/24). Start with the accepted active path's
// captured registers. ClientFrame is incremented after unit processing
// (0x44C7A0, 0x44C806). An advance made with counter f contributes to the
// state observed at f+1 if the later callbacks leave its pose intact.
//
// Requires each native step/room transfer to succeed, unchanged path,
// mode, velocity and step scale (and positive run stamina throughout).
// No packet, interrupt, state effect, or player-side callback may replace
// or displace that path. Revalidate those facts from new captures as play
// progresses. The accepted request or returned pose supplies no proof
// of future native progression. No poses are emitted beyond reset.
inline PlayerPathPrefix ProjectPlayerPath(const PlayerPathSnapshot& player, int frames) {
    using namespace PathKinematics;
    PlayerPathPrefix result;
    if (frames < 0 || frames > MaxPlayerPathFrames || player.pathCount <= 0 ||
        player.pathCount > MaxPlayerPathPoints || player.pathIndex < 0 || player.pathIndex >= player.pathCount)
        return result;

    // Stock player path type 7 (0x649E70, 0x648E07, flags table 0x6EB690).
    // 0x20 is active, 0x01 enables room update, 0x08 records crossed cells.
    // Admit only the stock flag combinations seen on ordinary client legs.
    constexpr uint32_t RequiredFlags = 0x21930, OptionalFlags = 0x09;
    if (!player.ordinaryLocalPlayer || (player.mode != 2 && player.mode != 3) || player.pathType != 7 ||
        (player.pathFlags & RequiredFlags) != RequiredFlags || (player.pathFlags & ~(RequiredFlags | OptionalFlags))) {
        result.end = PlayerPathEnd::UnsupportedState;
        return result;
    }
    // Null target plus index<count follows 0x650412..0x650446. The
    // target-unit branch can end in interaction range or recalculate.
    if (player.pathTargetPresent || player.queuedOrPendingAction) {
        result.end = PlayerPathEnd::TargetOrAction;
        return result;
    }
    // 0x4636ED/0x46327B can cancel a run after advancing if stamina is zero.
    if (player.velocity <= 0 || player.acceleration || (player.mode == 3 && player.runStamina <= 0)) {
        result.end = PlayerPathEnd::PaceUnavailable;
        return result;
    }
    if (!ValidDirection(player.directionX,player.directionY)) return result;
    int32_t q;
    // 0x64FEFD also multiplies the unscaled velocity by the new direction.
    if (player.velocity > INT32_MAX/4096 || !ScaledVelocity(player.velocity,player.stepScale,q)) {
        result.end = PlayerPathEnd::ArithmeticLimit;
        return result;
    }

    Cursor cursor{player.x,player.y,player.directionX,player.directionY,0};
    const int remaining = player.pathCount-player.pathIndex;
    result.end = PlayerPathEnd::Horizon;
    for (int frame = 0; frame < frames; ++frame) {
        const auto status = AdvanceClear(cursor,player.points,remaining,q);
        if (status == AdvanceResult::ArithmeticLimit) {
            result.end = PlayerPathEnd::ArithmeticLimit;
            break;
        }
        const bool ended = status == AdvanceResult::Ended;
        result.steps[result.count++] = {cursor.x,cursor.y,ended ? 0 : player.pathIndex+cursor.consumed,
            cursor.consumed,cursor.directionX,cursor.directionY};
        if (ended) {
            result.end = PlayerPathEnd::PathEnd;
            break;
        }
    }
    return result;
}

} // namespace Game
