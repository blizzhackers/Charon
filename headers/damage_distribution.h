#pragma once

#include "work_deadline.h"
#include <cstddef>
#include <cstdint>
#include <memory>
#include <vector>

namespace DamageDistribution {

struct Outcome {
    double damage;
    double probability;
};

struct Event {
    double seconds;
    // Each outcome is joint total damage, including any correlated components.
    std::vector<Outcome> outcomes;
};

struct DeathBounds {
    double seconds;
    double lower;
    double upper;
};

struct Result {
    std::vector<DeathBounds> death;
    double expectedTotalDamage;
};

// Independent events, nonnegative damage, no healing or cessation on enemy death.
// Bounds cover HP binning only, not model uncertainty or floating-point rounding.
// Sum floor(damage/binWidth) and sum ceil(damage/binWidth) absorb at
// ceil(life/binWidth); maxStateCount includes that absorbing state, per chain.
// Times must be finite, nonnegative and nondecreasing (ties keep input order).
// Outcome probabilities must sum to 1 within 1e-12 and are then normalized.
// Invalid input throws invalid_argument; oversized state space throws length_error;
// an unrepresentable expected total throws overflow_error. No runtime game inputs.
Result Evaluate(const std::vector<Event>& events, double life, double binWidth,
    size_t maxStateCount);

struct LifeOutcome {
    double loss; // Negative loss heals; components within an outcome are joint.
    double probability;
    double healingBeforeLoss = 0; // Capped healing before loss, in the same outcome.
};

struct LifeEvent {
    double seconds;
    std::vector<LifeOutcome> outcomes;
};

struct LifeResult {
    std::vector<DeathBounds> death;
    double expectedRemainingLifeLower;
    double expectedRemainingLifeUpper;
};

// Independent signed-loss events with healing capped at maxLife and absorbing death.
// Initial HP and each transition are rounded down/up onto the HP grid; lower HP
// gives upper death probability, upper HP gives lower death probability. Upper
// grid values are clipped to maxLife, preserving the bound on actual remaining HP.
// initialLife and maxLife must be finite, with 0 < initialLife <= maxLife.
// State budget is 1 + ceil(maxLife/binWidth), per chain. The time, probability,
// binWidth and exception contracts match Evaluate (there is no expected-damage sum).
// Bounds cover binning, not floating-point rounding or model uncertainty. Each
// outcome heals by finite nonnegative healingBeforeLoss (capped at maxLife), then
// applies loss, then rounds once. Order separate simultaneous events explicitly.
LifeResult EvaluateLife(const std::vector<LifeEvent>& events, double initialLife,
    double maxLife, double binWidth, size_t maxStateCount);

// Ordinary native death occurs below 256 fixed units (one HP). Wire HP in
// 0x95/0x18 is floor(serverHP256/256) at measurement time, not rounding per hit;
// packet arrival provides no guarantee about current HP or subsequent events.
// reportedLife must be 1..32767; 256<=maxLife256<32768*256 and report*256<=max.
// Model X=HP-255/256, with initial X in [report-255/256,min(report,maxX)].
// Every event loss/healing value, even at zero probability, must be an exact
// signed-int32 multiple of 1/256 HP; others throw invalid_argument. Healing is
// nonnegative as in EvaluateLife. This preserves native integer-fixed death.
// Both chains run once; expected life is physical HP, with dead states valued 0.
// State budget is 1+ceil(maxX/binWidth). Other contracts match EvaluateLife.
LifeResult EvaluateReportedLife(const std::vector<LifeEvent>& events, int32_t reportedLife,
    int32_t maxLife256, double binWidth, size_t maxStateCount);

struct ReportedLifeEvent {
    double seconds;
    size_t distributionIndex;
};

// Reusable immutable bank of checked native distributions, compiled once for
// this maximum life/grid. binWidth*256 must be a positive int32 power of two;
// other grids throw invalid_argument. Other input/bound contracts match
// EvaluateReportedLife. Each evaluation validates its entire schedule before
// running, keeps scratch local, and never mutates the bank. An empty bank permits
// only empty schedules; same-time events keep caller order.
// Optional deadlines are checked after validation and throw WorkDeadline::Exhausted
// without a partial bank or result. An empty token preserves the untimed path.
class ReportedLifeModel {
public:
    ReportedLifeModel(const std::vector<std::vector<LifeOutcome>>& distributions,
        int32_t maxLife256, double binWidth, size_t maxStateCount, WorkDeadline::Token deadline = {});
    LifeResult Evaluate(const std::vector<ReportedLifeEvent>& events, int32_t reportedLife) const;
    // Conditional on a supplied fixed-256 start in [256, maxLife256]. Only
    // grid rounding widens the starting state. No wire-HP interval is added.
    LifeResult EvaluateExact(const std::vector<ReportedLifeEvent>& events, int32_t initialLife256,
        WorkDeadline::Token deadline = {}) const;

private:
    LifeResult EvaluateRange(const std::vector<ReportedLifeEvent>& events,
        double lowerInitial, double upperInitial, WorkDeadline::Token deadline = {}) const;
    struct Impl;
    std::shared_ptr<const Impl> model_;
};

}
