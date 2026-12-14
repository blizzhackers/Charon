#pragma once

#include "work_deadline.h"
#include <cstddef>
#include <limits>
#include <vector>

namespace ChargedBolt {

struct Position { double x = 0, y = 0; };

struct Hit {
    int victim = -1; // zero-based target index; -1 means no contact before Travel
    double distance = std::numeric_limits<double>::infinity();
};

// Fitted parameters from OUR scripts/lib/bolts.lua, not proven native missile
// collision radius or lifetime. Distance is along the modeled path in subtiles.
constexpr double Radius = 1;
constexpr double Travel = 7;
constexpr size_t MaxBolts = 128;
constexpr size_t MaxTargets = 128;

// Ports bolts.volley's deterministic direction/LCG/segment-contact model.
// targets[0] aims/seeds the volley; all targets compete for each bolt's first
// contact. Exact ties favor the earlier target. Returns one Hit per bolt.
// Positions are floored, including negatives. Coordinates must be finite with
// floors representable as int32; targets must contain 1..MaxTargets entries,
// count must be <=MaxBolts (zero is allowed). Invalid input throws
// std::invalid_argument before path work. Work <=4*MaxBolts*MaxTargets contact
// tests; storage O(MaxTargets+count). No game reads or Lua cache/state.
std::vector<Hit> TraceVolley(Position caster, const std::vector<Position>& targets, size_t count);

constexpr size_t MaxAimBolts = 24;
constexpr size_t MaxAimTargets = 16;
struct Aim {
    bool improved = false;
    Position point;
    double primary = 0, others = 0, directPrimary = 0, directOthers = 0;
};

// Keep the actual victims separate from the ground click. A moving target
// gets a second scenario one subtile closer, as in neural_combat.lua.
Aim AimVolley(Position caster, const std::vector<Position>& targets, size_t count, bool closing);

// Client class-56 observation model. Each stationary target has size 2
// (cross) or 3 (box). Use only newly entered cells through update 25.
// As above, a contact is geometric evidence, not proof of damage.
Aim AimCellVolley(Position caster, const std::vector<Position>& targets,
    const std::vector<int>& sizes, size_t count, bool closing);

// The unit cast follows the target until the release marker. A coordinate
// request fixes its direction and seed now. Other bodies stay at capture.
constexpr int FlightWindow = 16;
constexpr int MaxCoursePoints = 3;
constexpr int MaxClickRadius = 20;
struct Course {
    int release = 0;                 // client updates before the marker, 1..16
    Position step;                   // observed subtiles per update, zero to hold
    int count = 0;
    Position points[MaxCoursePoints]{}; // integer waypoints, reached at cell centers
    int clickRadius = 0; // 0 keeps the target window, 1..20 searches a disk about the caster
};

// Compare first contacts over several conditional paths. A missed deadline
// throws WorkDeadline::Exhausted and never publishes a partial winner.
Aim AimIntercept(Position caster, const std::vector<Position>& targets,
    const std::vector<int>& sizes, size_t bolts, const Course& course, WorkDeadline::Token deadline = {});

constexpr size_t MaxCastOrigins = 12;
constexpr int MaxCastDelay = 12;
struct CastOrigin {
    Position point;
    int delay; // client updates from capture to dispatch
};

struct PositionAims {
    struct Row {
        bool improved;
        double x, y, primary, others, directPrimary, directOthers;
    } rows[MaxCastOrigins];
    bool supported;
};

// Compare unit aim and clicks at each origin in order. When unit aim wins,
// the row's primary and others equal its direct estimates. All rows are
// discarded on an unsupported pose or when the shared deadline expires.
PositionAims AimPositions(const CastOrigin* origins, size_t count,
    const std::vector<Position>& targets, const std::vector<int>& sizes, size_t bolts,
    const Course& course, WorkDeadline::Token deadline = {});

}
