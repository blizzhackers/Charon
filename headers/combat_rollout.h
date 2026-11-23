#pragma once

#include <cstddef>
#include <cstdint>
#include <limits>
#include <vector>

namespace CombatRollout {

constexpr size_t MaxActors = 32;
constexpr size_t MaxEvents = 256;
constexpr size_t MaxDistributions = 128;
constexpr size_t MaxSamples = 256;
constexpr size_t MaxOutcomes = 16384;
constexpr size_t MaxEffects = 65536;
constexpr uint64_t MaxPrimitiveWork = 1048576;
constexpr size_t Environment = std::numeric_limits<size_t>::max();

struct Actor {
    uint64_t identity;
    int32_t life256;
    int32_t maxLife256;
};

struct Effect {
    size_t victim;
    int32_t loss256; // Negative loss heals, capped at maximum life.
    int32_t healingBeforeLoss256 = 0;
};

struct Outcome {
    double probability;
    std::vector<Effect> effects; // Joint outcome; empty means no effect.
};

using Distribution = std::vector<Outcome>;

struct Event {
    uint32_t frame;
    uint64_t key;
    size_t source;
    bool survivesSourceDeath;
    size_t distributionIndex;
};

struct Sample {
    std::vector<int32_t> life256; // Actor order matches the input array; dead HP is 0.
    uint32_t terminalFrame;
};

struct WorkCounts {
    size_t actors, distributions, events, outcomes, effects;
    uint64_t estimatedSampleWork;
    uint64_t eventVisits; // Includes visits cancelled because their source died.
    uint64_t effectApplications; // Selected effects applied to still-alive victims.
};

struct Result {
    std::vector<Sample> samples;
    WorkCounts work;
};

// Supplied schedules only: no spatial motion, AI, calibration, or policy scoring.
// Each event selects one joint outcome using a deterministic 53-bit uniform
// pseudo-random draw keyed only by seed, sample index, and the stable event key.
// Callers must preserve keys across candidate schedules (e.g. actor/attack/roll).
// These finite conditional samples are not calibrated risk/confidence bounds.
// Events execute in caller order, with nondecreasing frames <= horizonFrame.
// Dead sources cancel events unless survivesSourceDeath; Environment never does.
// Joint effects are atomic: apply all to victims alive at event start, then stop
// after player death. Dead victims never revive. Heal first, capped at max, then
// apply signed loss; remaining HP<256 becomes 0. Initial HP is 0 or >=256 and
// <= a maximum >=256. An initially dead player terminates at frame 0.
// Actor identities/event keys must be unique, as must victims within each outcome.
// Bank distributions are immutable inputs shared by event references. Probabilities
// must be finite>=0, total 1 within 1e-12, then normalized. All input, including
// zero-probability/unused bank outcomes and unreachable events, is checked up front.
// Outcome/effect caps count the bank once. Estimated sample work = samples *
// (actors + sum_events(1 + bit_width(referenced_distribution_outcomes)
// + max_effects_in_an_outcome)); bounded alongside input counts above. This is
// a resource limit, not an 8 ms timing guarantee. Invalid input throws
// invalid_argument; input-count/work excess throws length_error.
Result Simulate(const std::vector<Actor>& actors, const std::vector<Distribution>& distributions,
    const std::vector<Event>& events,
    size_t playerIndex, uint32_t horizonFrame, uint64_t seed, size_t samples);

}
