#pragma once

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

}
