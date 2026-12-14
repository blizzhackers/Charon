#pragma once

#include <cstdint>

namespace MeleeGeometry {

struct Body {
    int32_t x = 0, y = 0; // already-floored world subtiles, as native GetXPos/GetYPos
    int32_t sizeX = 0; // audited GetUnitSizeX, 0..127; not DynamicPath collisionPattern
};

// Native GetDistanceBetweenUnits (0x641530), including its short-range lookup.
// This is the game's integer size-adjusted distance, not a Euclidean distance.
// Invalid sizes throw std::invalid_argument; results beyond INT32_MAX throw
// std::overflow_error. Coordinate differences/intermediates use checked int64.
int32_t Distance(Body attacker, Body target);

// Geometry ONLY: native IsInMeleeRange (0x622C40) distance shortcut/comparison.
// resolvedRange is 0..254 (0xFF weapon fallback must already be resolved).
// extension is 0..3: ordinary start 0, player hit 1, monster hit 3.
// Invalid metadata throws std::invalid_argument even for coincident positions.
// No collision/LOS, height, targetability, skill overrides, or special target
// monster base IDs 0x102/0x105. Callers supply the relevant attack context.
bool BasicGeometryInRange(Body attacker, Body target, int32_t resolvedRange, int32_t extension);

// Straight evasive steps against observed, stationary monster windups.
// Geometry only. The caller must check terrain, occupancy and other attacks.
constexpr int MaxStrikes = 16;
constexpr int MaxSteps = 24;
struct Strike {
    Body attacker;
    int range, frames;  // resolved melee range and frames to the attack marker
    double seconds;     // caller's cost of exposure at the marker
};
struct Step {
    int x, y, frames;
    double exposure, gain;  // remaining exposure, net seconds saved vs standing
};
struct StepOptions {
    Step steps[MaxSteps];
    int count;
    double holding;
};
// Price an existing movement candidate, including contacts it would add.
// The player runs toward the destination cell center and then holds there.
struct Exposure {
    double holding, moving;
    bool introduced;
};
Exposure CompareLeg(double x, double y, int sizeX, double speed, const Strike* strikes, int count, int tx, int ty);
StepOptions Evade(double x, double y, int sizeX, double speed, const Strike* strikes, int count);

}
