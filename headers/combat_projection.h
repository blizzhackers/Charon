#pragma once

#include "pathfinding.h"
#include "work_deadline.h"
#include <cstddef>
#include <cstdint>
#include <optional>

namespace CombatProjection {

constexpr size_t MaxCandidates = 32;
constexpr size_t MaxPathPoints = 128;
constexpr uint32_t MaxCandidatePoseFrames = 16;
constexpr size_t MaxAttacks = 32;
constexpr size_t MaxMissiles = 64;
constexpr size_t MaxMissileFrames = 16;
constexpr size_t MaxMissileCrossedCells = 10; // per missile frame
constexpr uint32_t MaxHorizonFrames = 75;
constexpr size_t MaxCandidateCellChecks = 65536;
constexpr size_t MaxTotalCellChecks = 262144;
constexpr uint64_t MaxKey = 9007199254740991ULL;

struct Position { double x = 0, y = 0; };

struct Candidate {
    uint64_t key;
    std::vector<Position> path; // Destinations from actual start; duplicates are allowed.
    uint32_t commitFrames;
    std::optional<std::vector<Position>> poses{}; // Present means one exact supplied pose per frame f=1..horizon.
};

struct PendingAttack {
    uint64_t key;
    uint32_t frame;
    Position source;
    int32_t sourceSize;
    int32_t resolvedRange;
    std::vector<Position> sourcePath; // Destinations from source; empty preserves fixed-source behavior.
    double sourcePace = 0; // Finite nonnegative; must be positive when sourcePath is nonempty.
    uint32_t sourceCommitFrames = 0; // 0..MaxHorizonFrames, including holds beyond the event.
};

enum class Reason { None, OutsideWindow, StaticBlocked, Occupied, WorkLimit, GeometryOverflow, NumericalResolution };
const char* ReasonName(Reason reason);

struct Contact {
    uint64_t key;
    uint32_t frame;
    Position player;
    bool inRange;
};

struct MissilePrefix {
    uint64_t key;
    std::vector<Position> poses; // Dense same-area world centers. poses[0] is frame 1.
    std::vector<std::vector<Pathing::Point>> crossedCells{}; // Empty outer vector omits evidence.
};

struct MissileDistance {
    uint32_t frame;
    double squaredDistance;
};

struct MissileComparison {
    uint64_t key;
    uint32_t observedFrames; // Compared frames are exactly 1..observedFrames.
    std::optional<uint32_t> firstCoincidentFrame;
    std::optional<MissileDistance> closest; // Absent with zero overlap.
    std::optional<uint32_t> crossedCellFrames{}; // Omitted evidence differs from a known empty list.
    std::optional<uint32_t> firstOverlapBeforePlayerUpdate{};
    std::optional<uint32_t> firstOverlapAfterPlayerUpdate{};
};

struct CandidateResult {
    uint64_t key;
    bool supported;
    Reason reason;
    std::vector<Contact> contacts; // Attack input order, only when supported.
    Position end;
    double distance; // Arc length walked through horizon, not displacement.
    size_t cellChecks;
    std::vector<MissileComparison> missiles; // Missile input order, only when supported.
    size_t missileComparisons;
    size_t crossedCellTests = 0; // One test per supplied cell per player update ordering.
};

struct Result {
    std::vector<CandidateResult> candidates; // Candidate input order.
    size_t cellChecks;
    size_t missileComparisons;
    size_t crossedCellTests = 0;
    bool budgetExpired = false; // Expiry discards the entire result.
};

using Deadline = WorkDeadline::Token;

// Frozen scenario only: supplied fixed/moving source positions and future attack
// frames, no AI/pursuit/timing inference. Empty sourcePath preserves fixed-source
// geometry (including no source collision check). Nonempty paths use the same
// segment arithmetic/hold/end behavior as candidates, through that attack's frame;
// no movement or collision claim covers a later source prefix. Source path/pace/
// hold metadata is validated even when no candidate is evaluated or movement is held.
// Movement follows supplied segments at constant pace subtiles/second, at 25 Hz;
// frame<=commitFrames holds, then moves, standing at path end. Only the prefix
// traversed through horizon is checked; no safety claim covers the unused tail.
// Alternatively, a present poses vector supplies the full 0..MaxCandidatePoseFrames
// horizon with implicit frame 0=start, empty path and zero commit. Its segment
// lengths are summed for distance. The same grid checks cover each segment.
// There is no speed interpolation or continuation past the supplied poses.
// Every input value, including unused tail coordinates, is validated up front.
// Route CENTER is checked against blocked (authoritative known-static mask) and
// optional exact-sized occupancy; caller has removed self occupancy, nothing else
// is opened here. Moving source centers use static collision ONLY: the player's
// occupancy mask may include the source itself. Each source route's cell checks
// share the candidate and total caps, including repeated trajectories/events;
// there is no identity inference or deduplication. Fractional traversal checks
// crossed cells and diagonal sides,
// including blockers crossed between sampled frames. No clearance/body inflation.
// Native geometry uses floor coordinates, supplied sizes0..127, resolved range
// 0..254, ordinary monster extension3. Outward arithmetic bounds reject ambiguous
// segment arrival/selection or player/moving-source floor coordinates as
// NumericalResolution. Every integer frame through the event is resolved using
// the same arithmetic as the player's trajectory; later source frames are unused.
// Unsupported FP contexts (non-nearest rounding, FTZ/DAZ, or no verified SSE2
// double path) also return NumericalResolution after input validation; no FP mode changes.
// Reached input waypoints are exact when arrival is proved. inRange is possible contact only,
// not collision/LOS/hit evidence; walls never filter an attack's geometry.
// Bounds/caps above are deterministic resource limits, not an 8 ms guarantee.
// Remaining candidates become WorkLimit after total checks are consumed. Unsupported
// candidates have no contacts, end=start, distance0, and an explicit reason;
// an unsupported source makes the candidate unsupported, never a fixed-source fallback.
// Missile poses must be an already trusted prefix in the same area's world
// coordinates. This comparison does not read the grid for the missile. Each
// supplied prefix has 1..MaxMissileFrames poses, starting at frame 1. Only the
// first min(poses.size(),horizonFrames) frames are compared. observedFrames
// makes partial or zero overlap explicit. Compare floor cells and nominal
// double squared center distances at those frames only, with earliest ties.
// No interpolation, extra radius, extrapolation, or hit/safety claim. Actual
// comparisons are counted separately from cell checks, only for supported
// candidates, and bounded by candidates.size() times the sum of prefix lengths.
// Optional crossedCells is one list per pose, each with 0..10 uint16-world
// cells. The width-1 class-195 / size-X 2 player comparison tests the same
// or an orthogonal floor cell at frames f-1 and f, independently. It requires
// playerSize==2. It does not apply scanner gates, actor ownership or room order.
// crossedCellFrames counts supplied frames through the horizon, including
// empty lists, and is absent for an omitted outer vector. crossedCellTests
// counts both geometry tests per compared cell and is separate from center work.
// Keys must be unique within their input list and <=MaxKey. Invalid input throws
// invalid_argument; excessive input counts/grid size throw length_error.
// Deadline checks begin after full validation. Expiry returns budgetExpired
// with no candidates or counters. The existing work limits continue to apply.
Result Project(const Pathing::Grid& grid, const std::vector<uint8_t>& occupied,
    Position start, int32_t playerSize, double pace,
    const std::vector<Candidate>& candidates, const std::vector<PendingAttack>& attacks,
    uint32_t horizonFrames, const std::vector<MissilePrefix>& missiles = {}, Deadline deadline = {});

}
