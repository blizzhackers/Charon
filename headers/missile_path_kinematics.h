#pragma once

#include "headers/script_missile_path.h"
#include "headers/path_kinematics.h"

namespace Game {

// Client initialization at 0x4E2ED0 clamps frames to 77; path type 10
// builds floor(frames/2)+1 points at 0x67A240.
constexpr int MaxMissilePrefixFrames = 77;
constexpr int MaxRandomizedMissilePoints = MaxMissilePrefixFrames / 2 + 1;

enum class MissilePrefixEnd { Horizon, LifetimeEnd, PathEnd, UnsupportedState, InvalidInput, ArithmeticLimit };

struct MissilePrefixStep {
    uint32_t x, y; // unsigned 16.16 world coordinates
    int consumed; // cumulative count from the captured suffix, even when native resets its index
    int32_t nextDirectionX, nextDirectionY; // zero when no waypoint remains
};

struct MissilePrefix {
    MissilePrefixEnd end = MissilePrefixEnd::InvalidInput;
    int count = 0;
    MissilePrefixStep steps[MaxMissilePrefixFrames]{};
};

// One 0x4D30C0 movement advance per 25 Hz frame, with scale held and no
// acceleration, target, collision, room rejection, particle stop or timer
// rewrite. In particular the room check at 0x64FB9F must keep accepting each
// destination; an unloaded/now-invalid owner or town cutoff at 0x4D31EB can
// shorten the life. Results are positions before any hit/explode/removal.
// MissilePathSnapshot is already class 195 / path type 10 by its capture rule.
inline MissilePrefix ProjectMissilePath(const MissilePathSnapshot& missile, int frames) {
    using namespace PathKinematics;
    MissilePrefix result;
    if (frames < 0 || frames > MaxMissilePrefixFrames ||
        missile.missileFrame < 0 || missile.missileFrame > MaxMissilePrefixFrames ||
        missile.pathCount <= 0 || missile.pathCount > MaxRandomizedMissilePoints ||
        missile.pathIndex < 0 || missile.pathIndex >= missile.pathCount ||
        missile.velocity <= 0 || !ValidDirection(missile.directionX,missile.directionY)) return result;

    // ClientDo slot 1 at 0x72A39C is 0x4D30C0 (dispatch at 0x4D2D52).
    // Monster ownership excludes that handler's local-player extra advance.
    // Type 10 sets 0x60000 (0x648D29, 0x6EB6B8); 0x20 is active.
    // Client missile allocation at 0x4CD0FD sets 0x10 via 0x649D00.
    // 0x650660 uses that bit to replan on collision only for monster paths.
    // The only admitted optional flags are room update/change (0x01/0x02,
    // 0x64FBF6/0x64FAD0) and recorded collision steps (0x08, 0x650150).
    constexpr uint32_t RequiredFlags = 0x60030, OptionalFlags = 0x0B;
    if (missile.clientDo != 1 || missile.mode != 3 || !missile.ownerAvailable ||
        missile.ownerType != UnitType::Monster || missile.pathTargetPresent || missile.acceleration ||
        (missile.pathFlags & RequiredFlags) != RequiredFlags ||
        (missile.pathFlags & ~(RequiredFlags | OptionalFlags))) {
        result.end = MissilePrefixEnd::UnsupportedState;
        return result;
    }
    if (missile.missileFrame == 0) {
        result.end = MissilePrefixEnd::LifetimeEnd;
        return result;
    }

    int32_t q;
    if (!ScaledVelocity(missile.velocity,missile.stepScale,q)) {
        result.end = MissilePrefixEnd::ArithmeticLimit;
        return result;
    }
    const int remaining = missile.pathCount - missile.pathIndex;
    Cursor cursor{missile.x,missile.y,missile.directionX,missile.directionY,0};
    result.end = MissilePrefixEnd::Horizon;
    for (int tick = 0; tick < frames; ++tick) {
        const auto status = AdvanceClear(cursor,missile.points,remaining,q);
        if (status == AdvanceResult::ArithmeticLimit) {
            result.end = MissilePrefixEnd::ArithmeticLimit;
            break;
        }
        result.steps[result.count++] = {cursor.x,cursor.y,cursor.consumed,cursor.directionX,cursor.directionY};
        // 0x4D31C0..0x4D31DD moves before decrement and expiry.
        if (tick + 1 == missile.missileFrame) {
            result.end = MissilePrefixEnd::LifetimeEnd;
            break;
        }
        if (status == AdvanceResult::Ended) {
            result.end = MissilePrefixEnd::PathEnd;
            break;
        }
    }
    return result;
}

} // namespace Game
