/**
 * Grid path finding for scripts, independent of the game so it can be tested.
 * Coordinates are world subtiles. Cells are passable or not; unknown space
 * (outside every known room) is impassable.
 */
#pragma once

#include <cstdint>
#include <functional>
#include <memory>
#include <optional>
#include <vector>

namespace Pathing {

struct Point {
    int x = 0, y = 0;
    bool operator==(const Point& other) const { return x == other.x && y == other.y; }
};

// Geometric polyline length in world subtiles between the supplied lattice
// anchors. Empty and single-point paths have length zero; this is not elapsed
// travel time or a claim that the polyline is the shortest possible route.
double PathLength(const std::vector<Point>& points);

struct Grid {
    int originX = 0, originY = 0, width = 0, height = 0;
    std::vector<uint8_t> blocked;   // 1 = impassable, after clearance inflation
    std::vector<uint16_t> level;    // level id per cell, 0 = unknown

    void Reset(int x, int y, int w, int h);
    bool Contains(int x, int y) const { return x >= originX && y >= originY && x < originX + width && y < originY + height; }
    size_t Index(int x, int y) const { return size_t(y - originY) * width + size_t(x - originX); }
    bool Passable(int x, int y) const { return Contains(x, y) && !blocked[Index(x, y)]; }
    uint16_t LevelAt(int x, int y) const { return Contains(x, y) ? level[Index(x, y)] : 0; }
    // Marks every cell within `radius` of an impassable cell impassable, so paths keep a margin.
    void Inflate(int radius);
};

// Builds a union from raw grids in precedence order. Later nonzero level
// labels replace earlier ones. The same immutable inputs must be supplied to
// each Step, but their pointers are borrowed only for that call.
class GridMerge {
public:
    GridMerge(const std::vector<const Grid*>& sources, int padding);
    ~GridMerge();
    // One unit visits at most 256 cells in initialization, overlay, or the
    // four padding sweeps. Scratch allocations have their own cost.
    size_t Step(const std::vector<const Grid*>& sources, size_t maxWork);
    bool Done() const;
    size_t HeapBytes() const;
    Grid Result() &&;  // no partial grid
private:
    struct Impl;
    std::unique_ptr<Impl> impl;
};

using GoalTest = std::function<bool(int x, int y)>;

constexpr size_t MaxPassageDisks = 32;
constexpr size_t MaxPassageWork = 65536;

struct PassageDisk {
    double x = 0, y = 0, radius = 0, pace = 0;
    double vx = 0, vy = 0; // center velocity in world subtiles per second
};

// Optional, moving region of extra travel cost. The clock starts at the
// original departure and does not restart at a turn. Time is in seconds.
struct PassageExposure {
    double x = 0, y = 0, radius = 0, cost = 0;
    double vx = 0, vy = 0, begin = 0, end = 3600;
};

struct PassageOptions {
    double startX = 0, startY = 0;
    Point goal;
    double pace = 0, detourSeconds = 0, horizon = 0;
    const PassageDisk* disks = nullptr;
    size_t diskCount = 0;
    const PassageExposure* exposures = nullptr;
    size_t exposureCount = 0;
};

enum class PassageStatus { Invalid, Blocked, Budget, Direct, Via };

struct PassageResult {
    PassageStatus status = PassageStatus::Invalid;
    Point via;
    double seconds = 0, extraSeconds = 0;
    size_t reads = 0, work = 0;
    double exposureSeconds = 0;
    std::optional<double> directExposureSeconds;
};

// Least-cost clear direct leg or two legs through one cell center. With
// exposures, minimize time plus the integral of cost * max(0,1-distance^2 /
// radius^2) over each region's active interval. The detour limit is still
// measured in unweighted travel seconds. Direct wins a tie. Point values
// name floor cells (centers at +0.5). Start and disk positions are fractional
// world subtiles in [0,65536). The goal may differ from start by 16 per axis.
// Via centers lie in the +/-20-cell window around floor(start), project
// strictly between the endpoints, and give both legs length at least 2.5.
// Ties favor the first via in row-major order. `blocked` supplies coordinate
// clearance, once per touched cell, with only floor(start) exempt. A disk
// moves at constant velocity (each component within +/-1000) for both legs.
// Its radius grows at its pace for `horizon` seconds and then stays fixed.
// Contact, including tangency, is unsafe. Pace is [0.01,1000] subtiles/sec,
// times are [0,60] seconds, and disk radii and paces are [0,1000].
// The deadline callback may be omitted. Budget results carry counters only.
PassageResult FindPassage(const PassageOptions& options, const GoalTest& blocked,
    const std::function<bool()>& expired = {});

enum class PathSearchStatus { Running, Found, Exhausted, Limit };
enum class PathSearchOutput { Path, Cost };

// Offline A*. Both grids are borrowed and must stay alive and immutable for
// the job. The goal callable is owned, but its captured inputs must also stay
// alive and immutable. Supply a bounded predicate over the frozen inputs only.
// The hint steers heap order; only the predicate decides whether a cell is a goal.
// The padded overload applies the same margin cost as FindPathSqueezing.
// BlockZones can supply a per-cell surcharge in tenths of a step instead.
// A zero entry leaves the normal margin rule in effect.
class PathSearch {
public:
    PathSearch(const Grid& grid, Point start, GoalTest isGoal, Point goalHint, size_t maxExpansions = 2000000,
        PathSearchOutput output = PathSearchOutput::Path);
    PathSearch(const Grid& exact, const Grid& padded, Point start, GoalTest isGoal, Point goalHint,
        int marginCost = 12, size_t maxExpansions = 2000000, std::vector<uint8_t> exposure = {});
    ~PathSearch();

    PathSearchStatus Status() const;
    // One unit initializes up to 256 cells, pops one entry (up to eight
    // relaxations), or traces/emits one path cell. Zero does no work. The legacy
    // maxExpansions cap counts heap pops including stale entries, independently
    // of this budget. Path output needs reconstruction before Found; cost
    // output finishes at the goal pop and does not reconstruct cell links.
    // Construction allocates uninitialized scratch without cloning the grids.
    // Heap comparisons, allocations, callbacks and destruction carry their own
    // cost; work units are not a wall-time guarantee. Discard a job if Step throws.
    PathSearchStatus Step(size_t maxWork);
    uint64_t WorkDone() const;
    // Found goal cost in tenths of a subtile (10 straight, 14 diagonal before
    // any margin cost). Throws unless Found.
    int CostTenths() const;
    // Throws while Running. Exhausted and Limit have empty results. A Found
    // path result includes both endpoints. Cost-only searches have empty paths.
    // The rvalue overload consumes the result.
    const std::vector<Point>& Result() const &;
    std::vector<Point> Result() &&;
private:
    PathSearch(const Grid& grid, const Grid* padded, int marginCost, Point start,
        GoalTest isGoal, Point goalHint, size_t maxExpansions, PathSearchOutput output);
    struct Impl;
    std::unique_ptr<Impl> impl;
};

// Goal-rooted search for a precise passable goal on one immutable padded grid.
// The grid is borrowed for the entire job. Uses the same 10/14 costs and
// diagonal clearance as PathSearch. Ties are deterministic for a given
// history of retargets and steps, but may select different equal-cost paths.
class ReversePathSearch {
public:
    // Invalid grids and blocked or outside goals are construction errors.
    ReversePathSearch(const Grid& padded, Point start, Point goal, size_t maxPops = 2000000);
    ~ReversePathSearch();

    // Withdraws the current path, even for an identical start. A blocked or
    // outside start is Exhausted without losing the frontier. Limit is sticky
    // for the job lifetime. A new start never resets the cumulative pop cap.
    PathSearchStatus Retarget(Point start);
    PathSearchStatus Status() const;
    // One unit initializes up to 256 cells, pops an entry (including obsolete
    // or re-keyed entries, up to eight relaxations), or traces/emits one cell.
    // Zero does no work. The pop cap permits tracing a goalward chain already
    // settled at the cap. Allocations and heap operations are cooperative costs.
    // Discard the job if construction, Retarget or Step throws.
    PathSearchStatus Step(size_t maxWork);
    uint64_t WorkDone() const;
    size_t HeapBytes() const; // scratch payload, excluding the borrowed grid
    // Throws while Running. Exhausted and Limit have empty results. A Found
    // result includes both endpoints and is valid until Retarget or destruction.
    const std::vector<Point>& Result() const &;
private:
    struct Impl;
    std::unique_ptr<Impl> impl;
};

// 8-connected A* without corner cutting. `goalHint` steers the search (it is the
// goal itself for point searches). Returns the cell path including start and
// goal, or empty when unreachable within `maxExpansions`.
std::vector<Point> FindPath(const Grid& grid, Point start, const GoalTest& isGoal, Point goalHint, size_t maxExpansions = 2000000);
std::vector<Point> FindPath(const Grid& grid, Point start, Point goal, size_t maxExpansions = 2000000);

// For when the margin closes the only way (a narrow doorway): A* on `exact`
// where each cell the margin of `padded` covers costs `marginCost` steps. The
// route keeps to open ground and squeezes only where it must, for as few
// cells as it can. The plain shortest path on `exact` hugged the walls the
// whole way instead, and the game accepts a step along a wall's foot or into
// a corner without walking it.
std::vector<Point> FindPathSqueezing(const Grid& exact, const Grid& padded, Point start, const GoalTest& isGoal,
    Point goalHint, int marginCost = 12, size_t maxExpansions = 2000000);

// Waypoints for such a path: straight lines only over open ground (clear in
// `padded`); through the margin the path's own cells are kept, at most
// `squeezeStep` apart, so the squeeze is walked where it was planned.
std::vector<Point> SimplifySqueezing(const Grid& exact, const Grid& padded, const std::vector<Point>& path,
    int maxStep, int squeezeStep = 3);

// Ground to keep off when another way exists (a dangerous pack): a disc.
struct Zone {
    double x = 0, y = 0, radius = 0;
    double exposure = 0; // extra travel time per second at the center, 0 for uniform zones
};

// Hard exclusions skip zones containing either endpoint. A cost mask can
// include both, since traversal is still legal. Returns the number marked.
// Optional graded surcharges use one byte per cell only when needed.
size_t BlockZones(Grid& grid, const std::vector<Zone>& zones, Point start, const Point* goal,
    bool exemptEndpoints = true, std::vector<uint8_t>* exposure = nullptr);

// True when every cell on the line from a to b is passable.
bool LineClear(const Grid& grid, Point a, Point b);

// Farthest proper prefix cell with its own clear direct line from start.
// Uses the ordinary line raster and corner checks. At most 12 cell steps
// along either axis, with no result for a start-only prefix or longer line.
std::optional<Point> ShortenLocalLine(Point start, Point goal, const GoalTest& passable);

// Reduces a cell path to waypoints with clear straight lines, each at most `maxStep` apart.
std::vector<Point> Simplify(const Grid& grid, const std::vector<Point>& path, int maxStep);

// Closest passable cell within `maxRadius` (Chebyshev rings), or false.
bool NearestPassable(const Grid& grid, Point near, int maxRadius, Point& found);

// Movement must start at the actual cell; snapping could cross a wall before
// the first waypoint. False lets the caller retry without clearance inflation.
bool MovementStart(const Grid& grid, Point actual, Point& start);

// Permit departure from the occupied actual cell only. All neighboring
// collision stays intact; an unknown or enclosed start cannot be opened.
bool OpenMovementStart(Grid& grid, Point actual);

struct Threat {
    double x = 0, y = 0;
    double weight = 1;
    // For SafeSpotOptions::risk: the share of her life it takes a second with
    // its blows, and the distances at which that is whole and gone (how far
    // it reaches and walks while she makes one cast). What only shoots has no
    // rate: its missiles are its part of the map.
    double rate = 0, full = 2, reach = 9;
};

// A client-observed missile's short projected flight, in world subtiles.
struct Missile {
    double x = 0, y = 0, toX = 0, toY = 0;
    double hit = 0.25; // risk mode: the share of her life it takes when it lands
};

struct GroundHazard {
    double x = 0, y = 0;
    int size = 1; // game footprint: 1 point, 2 cross, 3 square
    double rate = 0; // risk mode: the share of her life a second it takes from who stands in it
};

// What she fights, for SafeSpotOptions::volley: where it stands and the life
// it has left, counted in points of the volley's damage (so after its resistance).
struct Target {
    double x = 0, y = 0;
    double life = 0;
};

// One cast of her leading spell, reckoned as lib/neural_combat reckons it.
struct Volley {
    double damage = 0;      // every bolt of it landing on one target; 0: no trade is worked out
    double seconds = 0.55;  // one cast
    double range = 0;       // it is not cast from farther
    // The share of it one target takes from a distance d: all of it for a
    // single missile (spread 0); for a fan, spread/d (1 at most) times what
    // was measured, max(least, close - fall * (d - from)).
    double spread = 0, close = 1, from = 0, fall = 0, least = 1;
    // What misses the target meets its company: the monsters within
    // packReach of it, or within fanCos of the aim and no farther than it by
    // more than packReach, each raising what connects by packShare.
    double packShare = 0.5, packReach = 3.5, fanCos = 0.8;
};

struct SafeSpotSettings {
    int radius = 14;            // search window around the player
    double occupied = 2.5;      // cells closer than this to a threat are unusable
    double reach = 9;           // a threat's danger fades to zero at this distance
    double lead = 2;            // threats are also assumed this much closer: gaps about to close count as closed
    int clearance = 2;          // routes and spots keep this many subtiles from anything blocked
    double travelWeight = 0.04; // score cost per subtile walked
    bool hasTarget = false;     // keep a target in range and in line of fire
    double targetX = 0, targetY = 0;
    double range = 7;
    double rangeWeight = 0.15;  // score cost per subtile beyond the target range
    double headingX = 0, headingY = 0; // normalized internally; prefer onward progress only on score ties
    bool hasProgressGoal = false;
    double progressGoalX = 0, progressGoalY = 0; // world coordinates; score progress between cell centers
    double headingWeight = 0;   // score per subtile of heading or goal progress (0: ties only)
    // Rate every cell by the life she would lose instead of by who stands
    // near it (see FindSafeSpot). `occupied` is then a monster's own body.
    bool risk = false;
    double pace = 14;           // her subtiles a second
    double horizon = 4;         // seconds a spot is judged over, the walk there included
    double lifeWeight = 8;      // score cost of losing all her life: a missile lane's 2 is a quarter of it
    // The trade (with risk, a volley and targets): where to cast from. See FindSafeSpot.
    Volley volley;
    double life = 1;            // the life she may spend, as a share of what she has (potions in, the chicken line out)
    double casts = 1;           // the casts her mana pays for
    double safety = 1;          // what the map says a cast costs her is charged this many times over: losses come in bursts
    double band = 0.05;         // spots this close to the best are equals, and the quickest of them is taken
    int stride = 2;             // every this many subtiles is rated
};

struct SafeSpotOptions : SafeSpotSettings {
    bool coordinateFootprint = false; // binding requests native ordinary coordinate clearance
    std::vector<Missile> missiles; // avoid crossing imminent flight lanes
    std::vector<GroundHazard> hazards; // confirmed harmful client ground effects
    std::vector<Target> targets;
    // Optional live check (for example the game's current collision, which
    // includes monster footprints); true means the cell cannot be entered now.
    std::function<bool(int x, int y)> liveBlocked;
    // Whether a missile flies between two cells (none given: a walkable line).
    std::function<bool(Point from, Point to)> sight;
};

struct SafeSpotValues {
    bool found = false;
    Point spot;
    double dangerHere = 0, dangerThere = 0;
    double missileHere = 0, missileThere = 0;
    double hazardHere = 0, hazardThere = 0;
    int openSectors = 0;        // of 8 compass sectors, how many still offer a wide, safer way out
    // With SafeSpotOptions::risk, as shares of her life over the horizon:
    // staying, going (the walk included), and the walk alone.
    double riskHere = 0, riskThere = 0, lossThere = 0;
    // The trade, where she stands and at the spot: what one cast deals, the
    // share of her life it costs, and the damage she could deal that way
    // before her life and her mana ran out. `won`: that is all there is to kill.
    bool traded = false, won = false;
    double dealtHere = 0, dealtThere = 0, costHere = 0, costThere = 0, tradeHere = 0, tradeThere = 0;
};

struct SafeSpot : SafeSpotValues {
    std::vector<Point> path;    // cells from the player to the spot, inclusive
};

struct SafeSpotPair {
    SafeSpot targetless, aimed;
};

// Deferred non-volley search over an owning, immutable grid. Construction
// synchronously prepares occupancy, risk and clearance and initializes scratch.
// liveBlocked is called only during construction. No callback is kept.
// Accepts the local window up to radius 64 and rejects an active volley.
class SafeSpotSearch {
public:
    SafeSpotSearch(std::shared_ptr<const Grid> grid, Point player, const std::vector<Threat>& threats,
        const SafeSpotOptions& options);
    ~SafeSpotSearch();

    // Charges every heap pop (including stale entries), neighbour attempt,
    // candidate cell, sight step, missile contribution and traced/emitted path
    // cell. One additional unit prepares the result. Zero does no work.
    // Heap comparisons and allocator costs are separate from the work count.
    size_t Step(size_t maxWork);
    bool Done() const;
    const SafeSpot& Result() const &;  // throws until complete, including when no spot is found
    SafeSpot Result() &&;

private:
    friend SafeSpot FindSafeSpot(const Grid&, Point, const std::vector<Threat>&, const SafeSpotOptions&);
    friend SafeSpotPair FindSafeSpotPair(const Grid&, Point, const std::vector<Threat>&, const SafeSpotOptions&);
    struct Impl;
    std::unique_ptr<Impl> impl;
};

// Danger at a point: each threat contributes its weight, fading linearly to zero at `reach`.
double Danger(const std::vector<Threat>& threats, double x, double y, double reach);

double MissileDanger(const std::vector<Missile>& missiles, double x, double y);
// Closest approach while moving to a waypoint and then holding. Travel is
// how far the player could move in the time spanned by the missile lanes.
// If supplied, releases[i] is in [0,1) and lane i occupies only the
// remaining fraction of that window. All lanes end at the same time.
// Aimed lanes keep their flight length and take their direction once,
// toward the center of the player's projected cell at release.
enum class MissileWeight { Raw, LifeShare };
double MissileDangerOnLeg(const Missile* missiles, size_t count, double x, double y,
                          double toX, double toY, double travel, MissileWeight weight = MissileWeight::Raw,
                          const double* releases = nullptr, const bool* aimAtRelease = nullptr);
// The same lanes as shares of her life: each missile's `hit`, whole on its line.
double MissileShare(const std::vector<Missile>& missiles, double x, double y);
// The share of her life a second the ground effects under a point take.
double GroundRate(const std::vector<GroundHazard>& hazards, double x, double y);
// Ground footprints overlap the player's size-2 cross; positions name floor cells.
double GroundDanger(const std::vector<GroundHazard>& hazards, double x, double y);
// Includes the endpoints and every touched cell, including diagonal corners.
bool GroundHazardClear(const std::vector<GroundHazard>& hazards, double x1, double y1, double x2, double y2);

// Best nearby cell to stand on: reachable along routes at least `clearance`
// wide that cross no occupied cells (Dijkstra where dangerous cells cost
// more), lowest danger, short trip, and when a target is given, within range
// and with a clear line to it. Threats count both where they are and `lead`
// closer to the player. Also counts the open escape sectors around the player.
//
// With `risk` set the window is a map of the life she would lose a second on
// each subtile: every monster's blows within its own reach, every ground
// effect under it, and beside those what each missile in flight takes along
// the line it flies. Nothing about a monster is a rule but the ground it
// stands on, and fire is ground that costs, not ground that is closed. A
// route costs what she loses walking it at `pace`, and a spot that loss plus
// what standing there costs for the rest of `horizon`; staying is the same
// sum with no walk. The margin routes keep is from walls alone,
// so a gap between two monsters is as dear as those two are dangerous: by the
// rules above an adjacent monster's margin closed open ground behind her, and
// a gap under six subtiles between any two monsters was no way out, whether
// they were Fallen or an elite's pack (the maintainer, watching her among the
// Tainted: "it's just straight up disqualifying small escape routes because
// they're within the range of another weaker monster... it's not rating the
// risk of the escape route against the risk of staying").
//
// With a volley and targets as well, the spot is where to cast from, and
// nothing in the choice is a rule (the maintainer, 2026-11-15: "figure out
// the incoming dps of each subtile and the potential outgoing dps of each
// subtile... then we could straight up solve positioning mathematically";
// "how much damage could I theoretically do until my ehp is depleted";
// "treat everything as the most efficient trade"). Each cell has what one
// cast from it deals (the volley's share on the best target in sight and
// what the rest of it meets) and what that cast costs her: the walk there
// and the cast's seconds at the cell's rate. Its worth is the damage of as
// many such casts as she can make before the life she may lose and her mana
// are spent between them: each cast takes its share of the one and of the
// other, and the casts end when the shares come to one. (By whichever ran
// out first, life cost nothing while mana was the shorter, and she stood in
// a monster's reach to land more with each cast.) Too far to land anything
// is worth nothing, however safe; hurt, what a cast costs her decides; short
// of mana, what it lands. A spot she must walk to is worth less by the
// seconds of the walk against `horizon` (a spot behind the monster where the
// volley lands a fifth more is not worth a second's run round it). Among spots within
// `band` of the best the one that deals soonest is taken, which is staying
// where staying is as good.
SafeSpot FindSafeSpot(const Grid& grid, Point player, const std::vector<Threat>& threats, const SafeSpotOptions& options);

// Synchronous, non-volley assessments on one flood. Options must include the
// aim; the targetless branch ignores target, range and range weight. The
// window/target validation is the same as SafeSpotSearch. liveBlocked supplies
// one frozen sweep in standalone order. Ordinary aim uses grid LOS, as in
// FindSafeSpot; the optional volley sight callback is unused.
SafeSpotPair FindSafeSpotPair(const Grid& grid, Point player, const std::vector<Threat>& threats,
    const SafeSpotOptions& options);

constexpr size_t MaxSafeLegCells = 4;
enum class SafeLegStatus { Legal, Unsupported, NotAdjacent, AnchorInPath, Blocked, Hazard, RiskUnavailable };

struct SafeLeg {
    SafeSpot spot;
    double distance = 0, travelSeconds = 0;
};

// Evaluate only the supplied cells, excluding the start. Risk mode with
// clearance 1 on the padded grid. Inputs use the safe-spot source bounds.
// Reject any ground-hazard overlap, including at departure and diagonal
// corners. A legal result includes the start in spot.path, as FindSafeSpot does.
SafeLegStatus EvaluateSafeLeg(const Grid& grid, Point player, const std::vector<Threat>& threats,
    const SafeSpotOptions& options, const Point* path, size_t count, SafeLeg& result);

// Sweep plan for exploring: blocks of `cell` subtiles of ground reachable from
// `start` (only cells of `level` when nonzero), each represented by its
// reachable cell nearest the block centre, ordered depth-first (dead ends
// first, heading kept on ties). Walking the points in order passes within
// about `cell` of all reachable ground. Linear in the grid size: one flood
// fill plus one pass over the blocks, well within a game frame.
std::vector<Point> PlanCoverage(const Grid& grid, Point start, int cell, uint16_t level = 0);

// How much the planners below have done since it was last set to zero: one
// for each cell a legacy pass handles. PlanCoverage and ExploreSearch add to it.
// It is what their tests hold them to (a few passes over the grid, never more),
// in place of a time limit: a time measures the machine and the build it ran
// on, and the DLL the game loads is not the optimised build the tests are.
extern int64_t Work;

// Nearest reachable goal by 8-way walking distance, without corner cutting.
bool FindNearest(const Grid& grid, Point start, uint16_t level, const GoalTest& isGoal, Point& result, int& distance);

struct ExploreTarget {
    uint32_t id = 0;
    Point point;
};

struct ExploreOptions {
    int minimum = 24, cell = 12;
    double headingX = 0, headingY = 0;
    std::vector<ExploreTarget> targets; // caller supplies alive hostiles of this level only
    std::vector<Point> exclude;        // temporarily suppress entire failed destination blocks
    bool organized = true;             // false: the earlier ranking, kept for comparison in the tests
};

struct ExploreChoice {
    bool found = false, monster = false;
    uint32_t id = 0;
    int steps = 0, gain = 0, unseen = 0, total = 0;
    Point point;
};

// Owns the grid snapshot and frozen inputs. Construction validates and
// allocates scratch without filling it. Advance charges each cell or input
// entry on every pass, including scans of already visited or excluded cells.
// One flood visit handles at most eight neighbors. No allocations in Advance.
// An invalid capture is already done with an empty choice.
class ExploreSearch {
public:
    ExploreSearch(std::shared_ptr<const Grid> grid, Point start, uint16_t level,
        std::vector<uint8_t> seen, ExploreOptions options);
    ~ExploreSearch();
    size_t Advance(size_t maxWork);
    bool Done() const;
    ExploreChoice Result() const; // only when done, including no choice
private:
    struct Impl;
    std::shared_ptr<const Grid> grid;
    std::vector<uint8_t> seen;
    ExploreOptions options;
    std::unique_ptr<Impl> impl;
    friend ExploreChoice ChooseExploration(const Grid&, Point, uint16_t,
        const std::vector<uint8_t>&, const ExploreOptions&);
};

// One same-level flood measures 8-way walking steps, without corner cutting.
// Monsters take priority by shortest distance. Otherwise rank connected unseen
// components within each block by gain/(steps+12), with at most 5% heading bias.
// Coverage counts reachable ground; seen must have the same indexing as grid.
ExploreChoice ChooseExploration(const Grid& grid, Point start, uint16_t level,
    const std::vector<uint8_t>& seen, const ExploreOptions& options);
}
