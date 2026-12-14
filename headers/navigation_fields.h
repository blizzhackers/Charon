/**
 * Offline navigation fields on Pathing::Grid; no game state or action policy.
 * Arrays use Grid::Index. Distances use the exact 1/sqrt(2) octile metric,
 * independently of A*'s approximate integer 10/14 search costs;
 * arrival times are seconds when speed is world subtiles per second.
 */
#pragma once

#include "pathfinding.h"
#include "work_deadline.h"
#include <array>
#include <memory>
#include <optional>

namespace Pathing {

struct NavigationFields {
    std::vector<uint32_t> component; // 0 blocked, otherwise a connected-component ID
    std::vector<double> wallClearance; // distance to blocked cell centers, including outside
};

struct ArrivalSource {
    int x = 0, y = 0;
    double speed = 0;
    double delay = 0; // seconds from capture until this source can start
};

// Build once per unchanged collision grid; neither input nor prior results mutate.
NavigationFields BuildNavigationFields(const Grid& grid);

class NavigationFieldSearch {
public:
    explicit NavigationFieldSearch(const Grid& grid);
    ~NavigationFieldSearch();
    // Each scanned cell or component-flood pop consumes one work unit.
    bool Step(size_t maxWork);
    const NavigationFields& Result() const; // throws until complete/after failure
private:
    struct Impl;
    std::unique_ptr<Impl> impl;
};

// The optional mask adds body occupancy to collision, including diagonal sides.
// A blocked source has no reachable cells. Invalid grids, mask lengths, speeds
// (not finite and positive), or out-of-grid sources throw std::invalid_argument;
// unrepresentable grid sizes/times throw std::length_error/std::overflow_error.
std::vector<double> PlayerArrivalTimes(const Grid& grid, Point start, double speed,
    const std::vector<uint8_t>& occupied = {});

struct RetreatField {
    std::vector<double> latestDeparture; // -infinity unreachable; finite negative is reachable only before t=0
    std::vector<int32_t> next; // Grid::Index toward refuge; self at terminal, -1 unreachable
};

// Conditional finite-horizon witness, not indefinite safety or a model of unseen
// monsters. The caller supplies all refuges and their common safe-until horizon;
// no safe region is inferred. Times are seconds relative to the caller's t=0.
// Hostile deadlines must be nonnegative (positive infinity allowed). Speed and
// horizon must be finite and positive; arrays match Grid::Index. Blocked/occupied
// refuges are ignored; out-of-grid refuges throw. Inputs never mutate.
// Every edge's endpoints remain unexpired for its whole duration: for u -> v,
// latest[u] <= min(latest[v]-duration, min(deadline[u],deadline[v])-duration).
// Diagonal sides must be walkable/unoccupied; their deadlines are not sampled.
// Terminal latest=min(deadline[refuge],horizon). These are inclusive bounds;
// the caller must apply any strict safety margin/comparison it needs.
// Fixed queue/index tie ordering and settled-only successors prevent cyclic
// witnesses, including when floating-point subtraction rounds to an equal time.
// Validation/overflow exceptions follow arrival fields. O(N log(N+1) + R)
// time and O(N) working storage for N cells and R supplied refuges.
RetreatField LatestRetreatDepartures(const Grid& grid, double speed,
    const std::vector<double>& deadlines, const std::vector<Point>& refuges,
    double horizon, const std::vector<uint8_t>& occupied = {});

struct RetreatWork {
    size_t cells = 0, refuges = 0, queuePops = 0, stalePops = 0; // cells counts full-field initialization only
};

struct RetreatCell { double latestDeparture; int32_t next; };

class RetreatSearch {
public:
    // Owners can alias already captured fields. All supplied data must stay
    // immutable, including through any other aliases. Null occupied means no mask.
    // Construction validates all inputs and allocates scratch capacity synchronously.
    RetreatSearch(std::shared_ptr<const Grid> grid, double speed,
        std::shared_ptr<const std::vector<double>> deadlines, std::shared_ptr<const std::vector<Point>> refuges,
        double horizon, std::shared_ptr<const std::vector<uint8_t>> occupied = {},
        std::optional<std::vector<Point>> queryCells = std::nullopt);
    ~RetreatSearch();

    // Each full-field initialized cell, considered refuge or heap pop costs one
    // unit. Limited solves initialize labels as part of seeding/relaxation,
    // with at most one seed write or eight offers in the charged unit, respectively.
    // Stale pops are included in queuePops.
    // Zero polls. Heap operations, allocation and destruction are not time-bounded.
    bool Step(size_t maxWork);
    RetreatWork Work() const;
    // Limited searches accept 1..128 in-grid cells (duplicates collapse). They
    // complete atomically when all open queries settle or the frontier exhausts.
    // Sample requires completion and, in limited mode, a requested index.
    RetreatCell Sample(size_t cell) const;
    const RetreatField& Result() const &; // full search only, after successful completion
    RetreatField Result() &&;

private:
    // The synchronous entry point drains the search while its references live.
    friend RetreatField LatestRetreatDepartures(const Grid&, double, const std::vector<double>&,
        const std::vector<Point>&, double, const std::vector<uint8_t>&);
    RetreatSearch(const Grid& grid, double speed, const std::vector<double>& deadlines,
        const std::vector<Point>& refuges, double horizon, const std::vector<uint8_t>& occupied);
    struct Impl;
    std::unique_ptr<Impl> impl;
};

// One multisource flood retains each cell's nondominated (time,speed) labels.
// Only an earlier-or-equal AND faster-or-equal label can suppress another;
// a faster source arriving later may still win farther on. Speeds are never
// quantized. Equal-speed sources share labels. Bodies do not block this field.
std::vector<double> MonsterArrivalTimes(const Grid& grid, const std::vector<ArrivalSource>& sources);

// Owns an immutable collision/source snapshot. Destroy to cancel; no partial
// field is exposed. Construction validates/copies/seeds but does not expand.
class MonsterArrivalSearch {
public:
    // Allocation-free validation, also used when capture precedes search setup.
    static void ValidateInputs(const Grid& grid, const ArrivalSource* sources, size_t count);
    MonsterArrivalSearch(const Grid& grid, const std::vector<ArrivalSource>& sources);
    ~MonsterArrivalSearch();

    // At most maxQueuePops entries, including stale ones; zero does no work.
    // True only when complete. If a step throws, discard the failed search.
    bool Step(size_t maxQueuePops);
    // Throws std::logic_error until complete, or after a failed step.
    const std::vector<double>& Result() const;

private:
    struct Impl;
    std::unique_ptr<Impl> impl;
};

struct ContactArrivalSource {
    int x = 0, y = 0;
    double speed = 0;
    int sizeX = 0, resolvedRange = 0;
    double delay = 0;
};
struct ContactArrivalWork {
    uint64_t total = 0, kernelTests = 0, queuePops = 0, groupInitializations = 0;
    uint64_t candidateInsertions = 0, dequePops = 0, dequeExpiries = 0, contactComparisons = 0;
    uint64_t rowTransitions = 0, spanTransitions = 0, kernelOffsets = 0, kernelSpans = 0;
};

// Immutable conditional ordinary-melee CONTACT geometry on at most 81x81 cells,
// <=128 sources, sizeX 0..127 and resolvedRange 0..254. Validates every source
// up front, including blocked ones. For every player cell p (even blocked p):
// min_s min_reachable_q (delay_s + travel_s[q]) where BasicGeometryInRange(q,s.sizeX,
// p,playerSizeX,s.resolvedRange,3). Center paths use static collision/no corner
// cutting. No LOS/body obstruction of enemies, attack schedule, hit/damage,
// special melee overrides, unseen threats, or future speed changes are modeled.
// A blocked source contributes nothing; zero sources produce +infinity.
class ContactArrivalSearch {
public:
    static void ValidateInputs(const Grid& grid, const std::vector<ContactArrivalSource>& sources, int playerSizeX);
    ContactArrivalSearch(const Grid& grid, const std::vector<ContactArrivalSource>& sources, int playerSizeX);
    ~ContactArrivalSearch();
    // One unit per kernel test, group initialization, flood queue pop, candidate
    // insertion, deque back-pop/front-expiry, output min comparison or row/span
    // setup (including the terminal span transition). No uncharged deque loop;
    // state resumes between individual operations. Step(0) does no work.
    // Work() is cumulative; kernelOffsets/kernelSpans count the admitted shape,
    // included in kernel-test work rather than charged a second time.
    // Initializing/destroying the one current MonsterArrivalSearch costs
    // O(N+S_g*log(S_g+1)) for a group's S_g sources in that unit. Queue/allocation
    // costs mean units bound iterations/comparisons, not time or an 8ms deadline.
    bool Step(size_t maxWork);
    const std::vector<double>& Result() const; // throws until complete/after failure
    const ContactArrivalWork& Work() const;
private:
    struct Impl;
    std::unique_ptr<Impl> impl;
};

enum class ContactRetreatStatus { Complete, Budget, NoRefuge, DifferentLeg };

struct ContactRetreatLegPoint {
    Point cell;
    double arrivalSeconds, contactSeconds;
};

struct ContactRetreatLegResult {
    double latestDeparture;
    size_t pointCount;
    std::array<ContactRetreatLegPoint,MaxSafeLegCells+1> contactProfile;
};

// The leg excludes the anchor and ends at the sole proposed refuge. The
// result is written only on success. Its profile starts at the anchor and
// caps the captured geometric contact times at the horizon.
ContactRetreatStatus EvaluateContactRetreatLeg(const Grid& grid, const std::vector<uint8_t>& occupied,
    const std::vector<ContactArrivalSource>& sources, int playerSizeX, Point anchor, double speed,
    const Point* leg, size_t count, double horizon, size_t maxWork, WorkDeadline::Token deadline,
    ContactRetreatLegResult& result);

constexpr size_t MaxContactLegs = 32;
struct ContactLegQuery {
    std::array<Point,MaxContactLegs> endpoints;
    size_t count;
    double startX, startY, lockSeconds, horizonSeconds;
};

struct ContactLeg {
    bool legal;
    double arrivalSeconds, exposedSeconds, contactSeconds;
};

struct ContactLegBatch {
    double heldContactSeconds;
    size_t workUsed;
    std::array<ContactLeg,MaxContactLegs> legs;
};

enum class ContactLegStatus { Complete, Budget, Unsupported, NoSources };

// One frozen field for all rays. Only a complete batch writes result.
ContactLegStatus EvaluateContactLegs(const Grid& grid, const std::vector<uint8_t>& occupied,
    const std::vector<ContactArrivalSource>& sources, int playerSizeX, Point anchor, double speed,
    const ContactLegQuery& query, size_t maxWork, WorkDeadline::Token deadline, ContactLegBatch& result);
// Local kernels enumerate the exact bounded displacement domain once per
// distinct (sizeX,range) profile, retaining exact contiguous x-spans per dy row
// (holes split spans). Each span uses horizontal monotonic-deque minima over
// qx in [px-dxMax,px-dxMin], qy=py-dy, clipped to the grid. Only min operations
// change; center paths and geometry are unchanged. Sources with
// EXACT (sizeX,range,speed) share one equal-speed multisource flood: min over
// sources and reachable contact cells commutes for that common geometry.
// Kernels are shared across speed groups; blocked sources join no group.
// Let N be cells, S sources, G groups, P profiles, D=(2w-1)(2h-1), H_g spans
// for group g: O(P*D + (G*N+S)*log(N+S+1) + N*sum_g H_g) time;
// O(N+S+sum_profile H) storage, with only one group's arrival field retained.
// Construction O(N+S log(S+1)); cancellation/destruction touches stored arrays
// outside Step's budget. Kernels/results never escape the immutable search.

// Completed fields cover the entire supplied grid without a search cutoff. Outside is
// blocked; +infinity means unreachable IN THIS GRID, never proof of global safety.
// The caller selects the local grid; dimensions must fit signed world coordinates
// and contain at most INT32_MAX cells. Resource exhaustion throws, never truncates.
// With N cells, S sources and G distinct speeds: static O(N) time/storage;
// player O(N*log(N+1)) time, O(N) storage; monsters worst-case
// O(N*G*(G+log(N*G+S+1))+S*G) time and O(N*G+S) storage. Pareto pruning
// reduces typical work. A resumable step bounds queue pops, not elapsed time:
// each pop scans up to G labels and up to eight neighbor frontiers. Construction
// is O(N+S*G+S*log(S+1)) time, O(N+S) storage; final storage remains O(N*G+S).
// Convenience wrappers also copy final arrays and destroy searches synchronously;
// resumable Result() returns a reference. Cancellation/destruction may touch O(N*G+S)
// storage and is outside Step's work budget.

}
