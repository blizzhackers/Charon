#include "headers/melee_distribution.h"

#include <algorithm>
#include <cassert>
#include <cmath>
#include <limits>
#include <map>
#include <stdexcept>

#ifdef NDEBUG
#error Build this self-check with assertions enabled.
#endif

namespace {

void Near(double value, double expected) {
    assert(std::abs(value - expected) < 1e-12);
}

template<class Exception, class F> void Rejects(F function) {
    bool rejected = false;
    try { function(); }
    catch (const Exception&) { rejected = true; }
    assert(rejected);
}

void CompareEnumeration(int minimum, int maximum, double hit, double block, double critical,
    const DamageMitigation::Defense& defense) {
    const auto actual = MeleeDistribution::Physical(minimum, maximum,
        hit, block, critical, defense, 10000);
    // Independent fixed-unit enumeration with the ordinary physical defense formula.
    minimum = std::max(minimum, 1) * 256;
    maximum = std::max(maximum, 2) * 256;
    if (maximum <= minimum) maximum = minimum + 256;
    std::map<int, double> expected;
    expected[0] = (1 - hit) + hit * block;
    for (int roll = minimum; roll < maximum; ++roll) {
        for (int crit = 0; crit < 2; ++crit) {
            const double probability = hit * (1 - block) * (crit ? critical : 1 - critical) /
                (maximum - minimum);
            if (probability == 0) continue;
            int damage = roll * (crit ? 2 : 1) - defense.flatReduction * 256;
            if (damage > 0) {
                const int resistance = std::clamp(defense.resistance, -100, 50);
                damage = damage * (100 - resistance) / 100;
            }
            expected[std::max(damage, 0)] += probability;
        }
    }
    if (expected[0] == 0) expected.erase(0);
    assert(actual.size() == expected.size());
    size_t i = 0;
    double sum = 0;
    for (const auto& outcome : expected) {
        Near(actual[i].loss, outcome.first / 256.0);
        Near(actual[i].probability, outcome.second);
        Near(actual[i].healingBeforeLoss, 0);
        sum += actual[i++].probability;
    }
    Near(sum, 1);
}

void TestDeadline() {
    struct Clock { mutable size_t checks = 0; size_t stop = SIZE_MAX; } clock;
    const WorkDeadline::Token deadline{&clock, [](const void* context) noexcept {
        const auto& clock = *static_cast<const Clock*>(context);
        return ++clock.checks >= clock.stop;
    }};
    const auto build = [](WorkDeadline::Token time) {
        return MeleeDistribution::Physical(1, 3, .75, .25, .5, {}, 2048, time);
    };
    const auto plain = build({});
    const auto timed = build(deadline);
    const size_t completed = clock.checks;
    assert(completed > 17 && plain.size() == timed.size());
    for (size_t i = 0; i < plain.size(); ++i) {
        assert(plain[i].loss == timed[i].loss);
        assert(plain[i].probability == timed[i].probability);
        assert(plain[i].healingBeforeLoss == timed[i].healingBeforeLoss);
    }
    for (size_t stop : {size_t(1), size_t(3), completed - 1}) {
        clock = {0, stop};
        Rejects<WorkDeadline::Exhausted>([&] { build(deadline); });
        assert(clock.checks == stop);
    }
    DamageMitigation::Defense defense;
    defense.resistance = 50;
    clock = {0, 1};
    // The early rolls are valid. A later roll enters the unsupported percentage branch.
    Rejects<std::range_error>([&] { MeleeDistribution::Physical(4095, 4097, 1, 0, 0, defense, 512, deadline); });
    assert(clock.checks == 0);
}

}

int main() {
    TestDeadline();
    DamageMitigation::Defense defense;
    const auto fixed = MeleeDistribution::Physical(3, 3, 1, 0, 0, defense, 256);
    assert(fixed.size() == 256);
    Near(fixed.front().loss, 3);
    Near(fixed.back().loss, 3 + 255 / 256.0);
    double mean = 0;
    for (const auto& outcome : fixed) {
        Near(outcome.probability, 1 / 256.0);
        mean += outcome.loss * outcome.probability;
    }
    Near(mean, 3.498046875);
    const auto critical = MeleeDistribution::Physical(3, 3, 1, 0, 1, defense, 256);
    Near(critical.front().loss, 6);
    Near(critical.back().loss, 6 + 510 / 256.0);
    for (double hit : {0.0, 1.0}) {
        const auto stopped = MeleeDistribution::Physical(3, 3, hit, 1, 0.5, defense, 256);
        assert(stopped.size() == 1);
        Near(stopped[0].loss, 0);
        Near(stopped[0].probability, 1);
    }
    const auto miss = MeleeDistribution::Physical(3, 3, 0, 0, 0.5, defense, 256);
    assert(miss.size() == 1 && miss[0].loss == 0 && miss[0].probability == 1);
    const auto clamped = MeleeDistribution::Physical(-100, -200, 1, 0, 0, defense, 256);
    Near(clamped.front().loss, 1);
    Near(clamped.back().loss, 2 - 1 / 256.0);

    CompareEnumeration(3, 3, 0.75, 0.25, 0.5, defense);
    defense.flatReduction = 3;
    defense.resistance = 33;
    CompareEnumeration(3, 5, 0.75, 0.25, 0.5, defense);
    defense.resistance = -100;
    CompareEnumeration(3, 5, 0.75, 0.25, 0.5, defense);
    defense.resistance = 90;
    CompareEnumeration(3, 5, 1, 0, 0.5, defense);
    defense.flatReduction = 100;
    const auto merged = MeleeDistribution::Physical(3, 5, 0.75, 0.25, 0.5, defense, 1025);
    assert(merged.size() == 1 && merged[0].loss == 0 && merged[0].probability == 1);

    const double nan = std::numeric_limits<double>::quiet_NaN();
    const double infinity = std::numeric_limits<double>::infinity();
    for (double invalid : {-0.1, 1.1, nan, infinity}) {
        Rejects<std::invalid_argument>([&] { MeleeDistribution::Physical(3, 3, invalid, 0, 0, {}, 1000); });
        Rejects<std::invalid_argument>([&] { MeleeDistribution::Physical(3, 3, 1, invalid, 0, {}, 1000); });
        Rejects<std::invalid_argument>([&] { MeleeDistribution::Physical(3, 3, 1, 0, invalid, {}, 1000); });
    }
    Rejects<std::length_error>([] { MeleeDistribution::Physical(3, 3, 1, 0, 0, {}, 255); });
    Rejects<std::length_error>([] { MeleeDistribution::Physical(3, 3, 0, 0, 0, {}, 255); });
    Rejects<std::length_error>([] { MeleeDistribution::Physical(3, 3, 1, 0, 0.5, {}, 511); });
    Rejects<std::length_error>([] { MeleeDistribution::Physical(3, 3, 0.5, 0, 0.5, {}, 512); });
    Rejects<std::length_error>([] { MeleeDistribution::Physical(3, 3, 1, 0, 0, {}, 0); });
    Rejects<std::overflow_error>([] { MeleeDistribution::Physical(8388608, 3, 1, 0, 0, {}, 1000); });
    Rejects<std::overflow_error>([] { MeleeDistribution::Physical(3, 8388608, 1, 0, 0, {}, 1000); });
    Rejects<std::overflow_error>([] { MeleeDistribution::Physical(8388607, 3, 1, 0, 0, {}, 1000); });
    Rejects<std::overflow_error>([] { MeleeDistribution::Physical(8388606, 8388607, 1, 0, 1, {}, 1000); });
    defense = {}; defense.flatReduction = std::numeric_limits<int32_t>::max();
    Rejects<std::overflow_error>([&] { MeleeDistribution::Physical(3, 3, 1, 0, 0, defense, 256); });
    defense = {}; defense.resistance = 50;
    Rejects<std::range_error>([&] { MeleeDistribution::Physical(4097, 4097, 1, 0, 0, defense, 256); });
}
