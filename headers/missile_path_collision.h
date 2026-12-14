#pragma once

#include <cstdint>
#include <cstdlib>
#include <optional>

namespace Game {

// 0x4CD129 loads the mask for mode 3 at 0x72A36C. The width query can
// return unmasked missing-room bits (e.g. 0x27 at 0x64D48F).
inline constexpr uint16_t Class195MoveMask = 0x0184;
inline constexpr uint16_t Class195StopBits = 0x0005;
inline constexpr int Class195CellLimit = 10;
inline constexpr uint32_t Class195SaveCells = 0x20000;

// Size-X 2 for a player (0x620528). The width-1/size-2 case of the
// table at 0x641EF8 uses the same/orthogonal cell test at 0x641E00.
inline bool Class195WidthOnePlayerOverlap(uint16_t cellX, uint16_t cellY, int32_t playerX, int32_t playerY) {
    const int64_t dx = int64_t(cellX)-playerX, dy = int64_t(cellY)-playerY;
    return std::abs(dx)+std::abs(dy) <= 1;
}

enum class MissileStepCollisionStatus { GeometryAllows, GridBlocked, RoomRejected, EvidenceUnavailable, UnsupportedStep };

struct MissileStepCollision {
    MissileStepCollisionStatus status = MissileStepCollisionStatus::EvidenceUnavailable;
    uint16_t flags = 0;   // OR of the observed width query results
    int savedCells = 0;   // successful crossed-cell samples before any stop
};

// One proposed 16.16 movement step of the admitted class-195 mode-3 path.
// widthBits(x,y,mask) supplies frozen native-equivalent width-query results
// (0x64D9B0) using the missile's path room as anchor for each crossed cell.
// Native width 0/1 samples a cell, 2 uses a cross, and 3 splits a 3x3 box
// across room grids. The caller needs the captured width and room evidence.
// The stock 0/0x40 presence bit moved by 0x64ED20 is disjoint from 0x184.
// roomResolves(x,y) supplies the separate placement lookup (0x64FB9F).
// nullopt means unavailable evidence in either query. Keep native sentinel
// bits intact when a query is known to have failed. The zero-velocity
// 0x7FFF recheck at 0x648EB0 and the later unit scan are separate handler stages.
template<class WidthBits, class RoomResolves>
MissileStepCollision CheckClass195StepCollision(uint32_t fromX, uint32_t fromY, uint32_t toX, uint32_t toY,
    WidthBits widthBits, RoomResolves roomResolves) {
    int64_t dx = int64_t(toX)-fromX, dy = int64_t(toY)-fromY;
    constexpr int Subtile = 65536;
    // Bound to the existing kinematics helper's signed component range.
    if (std::abs(dx) > INT32_MAX/4096 || std::abs(dy) > INT32_MAX/4096)
        return {MissileStepCollisionStatus::UnsupportedStep};

    // 0x678F00 halves both components with SAR until both fit a subtile.
    while (std::abs(dx) > Subtile || std::abs(dy) > Subtile) {
        dx = dx/2 - (dx%2 < 0);
        dy = dy/2 - (dy%2 < 0);
    }

    MissileStepCollision out;
    int64_t x = fromX, y = fromY;
    const int endX = int(toX >> 16), endY = int(toY >> 16);
    // 0x650660 bypasses the trace on same-cell movement. 0x650150 probes
    // only changed packed cells, including a diagonal as one cell. It
    // stops sampling on the tenth accepted entry and then tries to place
    // at the original endpoint (0x65023D..0x6502AA).
    while (out.savedCells < Class195CellLimit && (x/Subtile != endX || y/Subtile != endY)) {
        const int64_t nextX = x+dx, nextY = y+dy;
        if (nextX < 0 || nextX > UINT32_MAX || nextY < 0 || nextY > UINT32_MAX) {
            out.status = MissileStepCollisionStatus::UnsupportedStep;
            return out;
        }
        if (nextX/Subtile != x/Subtile || nextY/Subtile != y/Subtile) {
            const std::optional<uint16_t> bits = widthBits(int(nextX/Subtile), int(nextY/Subtile), Class195MoveMask);
            if (!bits) return out;
            out.flags |= *bits;
            if (out.flags & Class195StopBits) {
                out.status = MissileStepCollisionStatus::GridBlocked;
                return out;
            }
            ++out.savedCells;
        }
        x = nextX;
        y = nextY;
    }
    const std::optional<bool> resolved = roomResolves(endX, endY);
    if (resolved) out.status = *resolved ? MissileStepCollisionStatus::GeometryAllows : MissileStepCollisionStatus::RoomRejected;
    return out;
}

enum class Class195PlayerScanStatus { Selected, RuledOut, Unavailable };

struct Class195ScanCell { uint16_t x, y; };

struct Class195ScanPlayer {
    Class195ScanCell cell;
    uint32_t mode, flags;
    // The local player is linked in a room that the post-move anchor's
    // scan enumerates and admits (0x619790, 0x641D07, Room1+0x74).
    std::optional<bool> listedInScanRooms;
    // Distinct 0x4CCF40 gates. The internal owner match (0x64A470) uses
    // MissileData's type/GUID, independent of the resolved owner (0x4639D0).
    std::optional<bool> internalOwnerMatches;
    std::optional<bool> nextHitBlocks; // row NextHit AND player STATE_justhit
    // True if no owner resolved, CollideFriend, or CanInteractWith allows.
    std::optional<bool> ownerInteractionAllows;
};

struct Class195PlayerScan {
    // Caller established client_do 1, mode 3, width 1, stock mask and
    // save flag 0x20000 (0x648F46). One ordinary advance with velocity
    // still nonzero, no alternate branch or CltSrcTown timer rewrite.
    bool ordinaryMovingPass = false;
    // Freeze the player at the same pose/registration during the grid
    // samples and actor scan. This is an explicit phase assumption.
    bool stablePlayerPhase = false;
    bool clientCol = false;
    int16_t missileFrame = 0, activateFrame = 0; // signed pre-advance countdowns
    std::optional<Class195ScanPlayer> player;
    // No other actor can be returned before this player, including in
    // the same cell (a returned dead-flagged actor also ends that cell).
    bool assumeNoEarlierActorReturn = false;
};

// Use only the first step.savedCells width-query positions, in the order
// recorded from the very same CheckClass195StepCollision evaluation.
// Supply the actual grid masks for this phase. Player grid presence is
// stamped via 0x649400/0x64EA90 (see ActorCollisionAt). The OR can also
// come from a monster and cannot establish the player's identity.
// Selected predicts the client call at 0x4D33BE with the player as target.
inline Class195PlayerScanStatus CheckClass195PlayerScan(const MissileStepCollision& step,
    const Class195ScanCell (&cells)[Class195CellLimit], const Class195PlayerScan& scan) {
    using Status = Class195PlayerScanStatus;
    if (!scan.ordinaryMovingPass) return Status::Unavailable;
    // Activation is decided before advance/decrement (0x4D3151), and
    // lifetime expiry is handled before ClientCol (0x4D31DD, 0x4D3292).
    if (!scan.clientCol || scan.missileFrame <= 1 || scan.missileFrame > scan.activateFrame)
        return Status::RuledOut;
    if (!scan.stablePlayerPhase) return Status::Unavailable;
    // Missing collision inputs can return unmasked sentinel bits. A
    // failed placement leaves the post-advance scan state unknown here.
    if (step.flags & ~Class195MoveMask) return Status::Unavailable;
    if (step.status == MissileStepCollisionStatus::GridBlocked && (step.flags & Class195StopBits))
        return Status::RuledOut; // known terrain takes 0x4D3273 before actor scan
    if (step.status != MissileStepCollisionStatus::GeometryAllows || (step.flags & Class195StopBits) ||
        step.savedCells < 0 || step.savedCells > Class195CellLimit)
        return Status::Unavailable;
    // 0x4D329B tests the whole aggregate, not a per-cell or player-only bit.
    if (!step.flags || !step.savedCells) return Status::RuledOut;
    if (!scan.player) return Status::Unavailable;
    const auto& player = *scan.player;
    if (player.mode > 19) return Status::Unavailable;
    if (player.mode == 0 || player.mode == 17 || (player.flags & 0x10000) || (player.flags & 0xC) != 0xC ||
        player.listedInScanRooms == false || player.internalOwnerMatches == true || player.nextHitBlocks == true ||
        player.ownerInteractionAllows == false)
        return Status::RuledOut; // scanner, mode-3 filter and 0x464820 post-filter

    for (int i = 0; i < step.savedCells; ++i) {
        if (!Class195WidthOnePlayerOverlap(cells[i].x,cells[i].y,player.cell.x,player.cell.y)) continue;
        if (!player.listedInScanRooms.has_value() || !player.internalOwnerMatches.has_value() ||
            !player.nextHitBlocks.has_value() || !player.ownerInteractionAllows.has_value() ||
            !scan.assumeNoEarlierActorReturn)
            return Status::Unavailable;
        return Status::Selected;
    }
    return Status::RuledOut;
}

} // namespace Game
