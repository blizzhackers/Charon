#include "headers/damage_distribution.h"

#include <algorithm>
#include <cassert>
#include <cmath>
#include <cstdint>
#include <limits>
#include <random>
#include <stdexcept>

#ifdef NDEBUG
#error Build this self-check with assertions enabled.
#endif

using namespace DamageDistribution;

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

// Literal pre-kernel transition algorithm, retained as an independent differential oracle.
LifeResult DirectLife(const std::vector<LifeEvent>& events, double initial, double maximum, double width) {
    const size_t cap = static_cast<size_t>(std::max(1.0L,
        std::ceil(static_cast<long double>(maximum) / width)));
    const auto bins = [&](long double hp, bool up) {
        const long double ratio = hp / width;
        if (ratio >= cap) return cap;
        if (up && hp > 0 && ratio == 0) return size_t(1);
        return static_cast<size_t>(up ? std::ceil(ratio) : std::floor(ratio));
    };
    std::vector<long double> mass[2] = {
        std::vector<long double>(cap + 1), std::vector<long double>(cap + 1)};
    mass[0][bins(initial, false)] = mass[1][bins(initial, true)] = 1;
    std::vector<long double> next(cap + 1);
    LifeResult result = {{}, 0, 0};
    for (const auto& event : events) {
        long double total = 0;
        for (const auto& outcome : event.outcomes) total += outcome.probability;
        for (size_t bound = 0; bound < 2; ++bound) {
            std::fill(next.begin(), next.end(), 0);
            next[0] = mass[bound][0];
            for (size_t state = 1; state <= cap; ++state) {
                const long double hp = std::min(static_cast<long double>(state) * width,
                    static_cast<long double>(maximum));
                for (const auto& outcome : event.outcomes) {
                    const long double healed = outcome.healingBeforeLoss >= maximum - hp ?
                        maximum : hp + outcome.healingBeforeLoss;
                    const long double after = outcome.loss >= healed ? 0 :
                        outcome.loss <= healed - maximum ? maximum : healed - outcome.loss;
                    next[bins(after, bound != 0)] += mass[bound][state] * (outcome.probability / total);
                }
            }
            mass[bound].swap(next);
        }
        result.death.push_back({event.seconds,
            static_cast<double>(std::clamp(mass[1][0], 0.0L, 1.0L)),
            static_cast<double>(std::clamp(mass[0][0], 0.0L, 1.0L))});
    }
    double* expected[] = {&result.expectedRemainingLifeLower, &result.expectedRemainingLifeUpper};
    for (size_t bound = 0; bound < 2; ++bound) {
        long double value = 0;
        for (size_t state = 1; state <= cap; ++state)
            value += mass[bound][state] * std::min(static_cast<long double>(state) * width,
                static_cast<long double>(maximum));
        *expected[bound] = static_cast<double>(std::clamp(value, 0.0L, static_cast<long double>(maximum)));
    }
    return result;
}

void CompareDirect(const std::vector<LifeEvent>& events, double initial, double maximum, double width) {
    const size_t states = static_cast<size_t>(std::max(1.0L,
        std::ceil(static_cast<long double>(maximum) / width))) + 1;
    const auto actual = EvaluateLife(events, initial, maximum, width, states);
    const auto expected = DirectLife(events, initial, maximum, width);
    assert(actual.death.size() == expected.death.size());
    for (size_t i = 0; i < events.size(); ++i) {
        Near(actual.death[i].seconds, expected.death[i].seconds);
        Near(actual.death[i].lower, expected.death[i].lower);
        Near(actual.death[i].upper, expected.death[i].upper);
    }
    const double tolerance = 1e-12 * std::max(1.0, maximum);
    assert(std::abs(actual.expectedRemainingLifeLower - expected.expectedRemainingLifeLower) <= tolerance);
    assert(std::abs(actual.expectedRemainingLifeUpper - expected.expectedRemainingLifeUpper) <= tolerance);
}

void TestLifeKernels() {
    const double fixedMaximum = std::numeric_limits<int32_t>::max() / 256.0;
    const double fixedMinimum = std::numeric_limits<int32_t>::min() / 256.0;
    const double maximum = 5 + 17 / 256.0;
    const std::vector<LifeEvent> edges = {
        {0, {{1 / 256.0, .125}, {63 / 256.0, .125}, {65 / 256.0, .125},
            {-1 / 256.0, .125}, {-63 / 256.0, .125}, {-65 / 256.0, .125},
            {maximum + 1 / 256.0, .125, fixedMaximum}, {10 / 256.0, .125, 5 / 256.0}}},
        {1, {{0, .25, 0.5}, {1, .25, 1}, {fixedMinimum, .25, fixedMaximum}, {0, .25},
            {fixedMaximum, 0, fixedMaximum}}},
        {1, {{maximum, .5}, {maximum - 1 / 256.0, .5, 1}}},
        {2, {{-maximum, 1, maximum}}}
    };
    // Every initial grid state, including the physically clipped fractional top.
    for (int state = 1; state <= 21; ++state)
        CompareDirect(edges, std::min(maximum, state * .25), maximum, .25);
    CompareDirect(edges, .1, maximum, .25);
    CompareDirect(edges, 2.1, maximum, .25);
    CompareDirect({{0, {{10 / 256.0, .1}, {11 / 256.0, .2},
        {12 / 256.0, .3}, {13 / 256.0, .4 + 1e-13}}},
        {1, {{.5, .1}, {1, .2}, {-.5, .7}}}}, 1.1, 2, .25);
    CompareDirect({{0, {{.25, .4}, {-.25, .6}}},
        {1, {{.5, .3}, {.1, .7}}}, {2, {{1, .6}, {-.5, .4}}}}, 1.1, 2, .25);
    CompareDirect({{0, {{fixedMinimum, .5, fixedMaximum}, {fixedMaximum, .5}}}},
        fixedMaximum, fixedMaximum, double(1 << 30) / 256);
    CompareDirect({{0, {{1 / 256.0, .5}, {-1 / 256.0, .5}}}}, 0.1, .25, 1 / 256.0);

    std::mt19937 random(76231);
    for (int trial = 0; trial < 80; ++trial) {
        const int maxFixed = 1 + static_cast<int>(random() % 80);
        const double maxHP = maxFixed / 256.0;
        const double width = double(1 << (random() % 7)) / 256;
        std::vector<LifeEvent> events;
        for (int time = 0; time < 5; ++time) {
            LifeEvent event = {static_cast<double>(time), {}};
            for (int outcome = 0; outcome < 8; ++outcome) {
                const int loss = static_cast<int>(random() % 201) - 100;
                const int healing = static_cast<int>(random() % 101);
                event.outcomes.push_back({loss / 256.0, .125, healing / 256.0});
            }
            events.push_back(event);
        }
        const int cap = static_cast<int>(std::ceil(maxHP / width));
        for (int state = 1; state <= cap; ++state)
            CompareDirect(events, std::min(maxHP, state * width), maxHP, width);
        CompareDirect(events, maxHP / 3, maxHP, width);
    }

    // Ineligible decimals, non-power-of-two bins, and conversion boundaries fall back.
    CompareDirect({{0, {{.1, .5, .3}, {-.2, .5}}}, {1, {{.25, 1, .5}}}}, 1.1, 1.3, .25);
    CompareDirect(edges, 2, maximum, 3 / 256.0);
    CompareDirect({{0, {{.1, 1}}}, {1, {{.5, 1}}}}, 1.1, 2, .25);
    CompareDirect({{0, {{.25, 1, .1}}}}, 1.1, 2, .25);
    CompareDirect({{0, {{fixedMaximum + 1 / 256.0, .5},
        {fixedMinimum - 1 / 256.0, .5, fixedMaximum + 1 / 256.0}}}}, 1, 2, .25);
    CompareDirect({{0, {{0, 1, fixedMaximum + 1 / 256.0}}}}, 1, 2, .25);
    CompareDirect({{0, {{1, 1}}}}, 1, fixedMaximum + 1 / 256.0, double(1 << 30) / 256);
    CompareDirect({{0, {{1, 1}}}}, 1, 2, 2147483648.0 / 256);
    const double largest = std::numeric_limits<double>::max();
    CompareDirect({{0, {{-largest, 1, largest}}}, {1, {{largest, 1}}}}, largest, largest, largest);
    const double smallest = std::numeric_limits<double>::denorm_min();
    CompareDirect({{0, {{0, 1}}}}, smallest, smallest, largest);
}

LifeResult NativeLife(const std::vector<LifeEvent>& events, int initial, int maximum) {
    std::vector<long double> mass(maximum + 1), next(maximum + 1);
    mass[initial] = 1;
    LifeResult result = {{}, 0, 0};
    for (const auto& event : events) {
        long double total = 0;
        for (const auto& outcome : event.outcomes) total += outcome.probability;
        std::fill(next.begin(), next.end(), 0);
        next[0] = mass[0];
        for (int hp = 256; hp <= maximum; ++hp) {
            if (mass[hp] == 0) continue;
            for (const auto& outcome : event.outcomes) {
                const int64_t healing = static_cast<int64_t>(outcome.healingBeforeLoss * 256);
                const int64_t loss = static_cast<int64_t>(outcome.loss * 256);
                const int64_t healed = std::min(int64_t(maximum), hp + healing);
                const int64_t after = std::min(int64_t(maximum), healed - loss);
                const size_t destination = after < 256 ? 0 : static_cast<size_t>(after);
                next[destination] += mass[hp] * (outcome.probability / total);
            }
        }
        mass.swap(next);
        const double dead = static_cast<double>(mass[0]);
        result.death.push_back({event.seconds, dead, dead});
    }
    long double expected = 0;
    for (int hp = 256; hp <= maximum; ++hp) expected += mass[hp] * hp / 256;
    result.expectedRemainingLifeLower = result.expectedRemainingLifeUpper = static_cast<double>(expected);
    return result;
}

void CompareReported(const std::vector<LifeEvent>& events, int report, int maximum, double width) {
    const auto low = NativeLife(events, report * 256, maximum);
    const auto high = NativeLife(events, std::min(report * 256 + 255, maximum), maximum);
    const auto actual = EvaluateReportedLife(events, report, maximum, width, 4096);
    for (size_t i = 0; i < events.size(); ++i) {
        assert(actual.death[i].lower <= high.death[i].lower + 1e-12);
        assert(actual.death[i].upper >= low.death[i].upper - 1e-12);
        if (width == 1 / 256.0) {
            Near(actual.death[i].lower, high.death[i].lower);
            Near(actual.death[i].upper, low.death[i].upper);
        }
    }
    assert(actual.expectedRemainingLifeLower <= low.expectedRemainingLifeLower + 1e-12);
    assert(actual.expectedRemainingLifeUpper >= high.expectedRemainingLifeUpper - 1e-12);
    if (width == 1 / 256.0) {
        Near(actual.expectedRemainingLifeLower, low.expectedRemainingLifeLower);
        Near(actual.expectedRemainingLifeUpper, high.expectedRemainingLifeUpper);
    }
}

void TestReportedLife() {
    const auto nativeDeath = EvaluateReportedLife({{0, {{.5, 1}}}}, 1, 256, 1 / 256.0, 2);
    Near(nativeDeath.death[0].lower, 1);
    Near(nativeDeath.death[0].upper, 1);
    Near(nativeDeath.expectedRemainingLifeUpper, 0);
    const auto survives = EvaluateReportedLife({{0, {{0, 1}}}}, 1, 256, 1 / 256.0, 2);
    Near(survives.death[0].upper, 0);
    Near(survives.expectedRemainingLifeLower, 1);
    const auto belowOne = EvaluateReportedLife({{0, {{1 / 256.0, 1}}}}, 1, 256, 1 / 256.0, 2);
    Near(belowOne.death[0].lower, 1);
    const auto exactOne = EvaluateReportedLife({{0, {{.5, 1}}}}, 1, 384, 1 / 256.0, 130);
    Near(exactOne.death[0].lower, 0);
    Near(exactOne.death[0].upper, 1);
    Near(exactOne.expectedRemainingLifeUpper, 1);
    const auto oneBelow = EvaluateReportedLife({{0, {{129 / 256.0, 1}}}}, 1, 384, 1 / 256.0, 130);
    Near(oneBelow.death[0].lower, 1);
    const auto generic = EvaluateLife({{0, {{.5, 1}}}}, 1, 1, 1 / 256.0, 257);
    Near(generic.death[0].upper, 0);
    Near(generic.expectedRemainingLifeLower, .5);
    const auto noEvents = EvaluateReportedLife({}, 1, 512, 1 / 256.0, 258);
    Near(noEvents.expectedRemainingLifeLower, 1);
    Near(noEvents.expectedRemainingLifeUpper, 511 / 256.0);
    const auto capped = EvaluateReportedLife({}, 1, 320, 1 / 256.0, 66);
    Near(capped.expectedRemainingLifeLower, 1);
    Near(capped.expectedRemainingLifeUpper, 1.25);
    const auto uncertain = EvaluateReportedLife({{0, {{.5, 1}}}}, 1, 512, 1 / 256.0, 258);
    Near(uncertain.death[0].lower, 0);
    Near(uncertain.death[0].upper, 1);
    Near(uncertain.expectedRemainingLifeLower, 0);
    Near(uncertain.expectedRemainingLifeUpper, 383 / 256.0);
    CompareReported({{0, {{.5, .5, .25}, {0, .5}}}, {1, {{-1, 1, 1}}}}, 1, 320, 1 / 256.0);
    CompareReported({{0, {{1, .5, 1}, {.5, .5}}}, {1, {{0, 1, 10}}}}, 1, 512, .25);
    CompareReported({{0, {{1, .1}, {.5, .2, .25}, {-.25, .7 + 1e-13}}}}, 2, 700, .1);

    std::mt19937 random(18624);
    for (int trial = 0; trial < 80; ++trial) {
        const int report = 1 + static_cast<int>(random() % 3);
        const int maximum = report * 256 + static_cast<int>(random() % 300);
        std::vector<LifeEvent> events;
        for (int time = 0; time < 4; ++time) {
            LifeEvent event = {static_cast<double>(time), {}};
            for (int outcome = 0; outcome < 4; ++outcome) {
                const int loss = static_cast<int>(random() % 1000) - 300;
                const int healing = static_cast<int>(random() % 600);
                event.outcomes.push_back({loss / 256.0, .25, healing / 256.0});
            }
            events.push_back(event);
        }
        CompareReported(events, report, maximum, 1 / 256.0);
        CompareReported(events, report, maximum, .25);
    }

    const auto largest = EvaluateReportedLife({}, 32767, 32768 * 256 - 1, 1, 32769);
    assert(largest.expectedRemainingLifeLower <= 32767);
    Near(largest.expectedRemainingLifeUpper, 32768 - 1 / 256.0);
    const double fixedMin = std::numeric_limits<int32_t>::min() / 256.0;
    const double fixedMax = std::numeric_limits<int32_t>::max() / 256.0;
    CompareReported({{0, {{fixedMin, .5, fixedMax}, {fixedMax, .5}}}}, 1, 512, .25);
    for (int invalid : {std::numeric_limits<int32_t>::min(), -1, 0, 32768,
        std::numeric_limits<int32_t>::max()})
        Rejects<std::invalid_argument>([&] { EvaluateReportedLife({}, invalid, 512, 1, 10); });
    for (int invalid : {-1, 0, 255, 32768 * 256, std::numeric_limits<int32_t>::max()})
        Rejects<std::invalid_argument>([&] { EvaluateReportedLife({}, 1, invalid, 1, 10); });
    Rejects<std::invalid_argument>([] { EvaluateReportedLife({}, 2, 511, 1, 10); });
    for (double invalid : {1 / 512.0, .1, fixedMin - 1 / 256.0, fixedMax + 1 / 256.0,
        std::numeric_limits<double>::infinity(), std::numeric_limits<double>::quiet_NaN()}) {
        Rejects<std::invalid_argument>([&] { EvaluateReportedLife({{0, {{invalid, 1}}}}, 1, 512, 1, 10); });
        Rejects<std::invalid_argument>([&] { EvaluateReportedLife({{0, {{0, 1, invalid}}}}, 1, 512, 1, 10); });
        Rejects<std::invalid_argument>([&] { EvaluateReportedLife({{0, {{0, 1}, {invalid, 0}}}}, 1, 512, 1, 10); });
        Rejects<std::invalid_argument>([&] { EvaluateReportedLife({{0, {{0, 1}, {0, 0, invalid}}}}, 1, 512, 1, 10); });
    }
    Rejects<std::invalid_argument>([] { EvaluateReportedLife({{0, {{0, 1, -1}}}}, 1, 512, 1, 10); });
    Rejects<std::invalid_argument>([] { EvaluateReportedLife({{0, {}}}, 1, 512, 1, 10); });
    Rejects<std::invalid_argument>([] { EvaluateReportedLife({{0, {{0, .9}}}}, 1, 512, 1, 10); });
    Rejects<std::invalid_argument>([] { EvaluateReportedLife({}, 1, 512, 0, 10); });
    Rejects<std::length_error>([] { EvaluateReportedLife({}, 1, 512, 1 / 256.0, 257); });
}

void SameLifeResult(const LifeResult& actual, const LifeResult& expected) {
    assert(actual.death.size() == expected.death.size());
    for (size_t i = 0; i < actual.death.size(); ++i) {
        Near(actual.death[i].seconds, expected.death[i].seconds);
        Near(actual.death[i].lower, expected.death[i].lower);
        Near(actual.death[i].upper, expected.death[i].upper);
    }
    Near(actual.expectedRemainingLifeLower, expected.expectedRemainingLifeLower);
    Near(actual.expectedRemainingLifeUpper, expected.expectedRemainingLifeUpper);
}

void TestReportedLifeModel() {
    std::vector<std::vector<LifeOutcome>> bank = {
        {{.5, .1}, {1, .2}, {-.25, .7 + 1e-13}},
        {{.5, .5, 1}, {2, .5, .25}},
        {{1, 0}, {0, 1, 1}}
    };
    const std::vector<ReportedLifeEvent> schedule = {{0, 0}, {0, 1}, {1, 2}, {2, 1}};
    const ReportedLifeModel model(bank, 700, .25, 9);
    for (int report : {1, 2}) {
        std::vector<LifeEvent> expanded;
        for (const auto& event : schedule) expanded.push_back({event.seconds, bank[event.distributionIndex]});
        const auto expected = EvaluateReportedLife(expanded, report, 700, .25, 9);
        SameLifeResult(model.Evaluate(schedule, report), expected);
        SameLifeResult(model.Evaluate({}, report), EvaluateReportedLife({}, report, 700, .25, 9));
        SameLifeResult(model.Evaluate(schedule, report), expected);
        const auto copy = model;
        SameLifeResult(copy.Evaluate(schedule, report), expected);
    }
    const auto before = model.Evaluate(schedule, 2);
    bank[0] = {{100, 1}}; // Model owns compiled data, independent of caller storage.
    SameLifeResult(model.Evaluate(schedule, 2), before);
    const ReportedLifeModel empty({}, 256, 1 / 256.0, 2);
    SameLifeResult(empty.Evaluate({}, 1), EvaluateReportedLife({}, 1, 256, 1 / 256.0, 2));
    Rejects<std::invalid_argument>([&] { empty.Evaluate({{0, 0}}, 1); });

    std::mt19937 random(66218);
    for (int trial = 0; trial < 30; ++trial) {
        std::vector<std::vector<LifeOutcome>> distributions;
        for (int index = 0; index < 4; ++index) {
            std::vector<LifeOutcome> outcomes;
            for (int outcome = 0; outcome < 4; ++outcome)
                outcomes.push_back({(static_cast<int>(random() % 1000) - 300) / 256.0,
                    .25, (random() % 600) / 256.0});
            distributions.push_back(outcomes);
        }
        const int maximum = 512 + static_cast<int>(random() % 250);
        for (double width : {.25, 1 / 256.0}) {
            const ReportedLifeModel candidate(distributions, maximum, width, 1024);
            for (int repetition = 0; repetition < 5; ++repetition) {
                std::vector<ReportedLifeEvent> events;
                std::vector<LifeEvent> expanded;
                const int report = 1 + static_cast<int>(random() % 2);
                for (int time = 0; time < 6; ++time) {
                    const size_t index = random() % distributions.size();
                    const double seconds = time / 2.0;
                    events.push_back({seconds, index});
                    expanded.push_back({seconds, distributions[index]});
                }
                SameLifeResult(candidate.Evaluate(events, report),
                    EvaluateReportedLife(expanded, report, maximum, width, 1024));
                CompareReported(expanded, report, maximum, width);
            }
        }
    }

    const double nan = std::numeric_limits<double>::quiet_NaN();
    const double infinity = std::numeric_limits<double>::infinity();
    for (double invalid : {-1.0, nan, infinity})
        Rejects<std::invalid_argument>([&] { model.Evaluate({{invalid, 0}}, 1); });
    Rejects<std::invalid_argument>([&] { model.Evaluate({{1, 0}, {0, 1}}, 1); });
    Rejects<std::invalid_argument>([&] { model.Evaluate({{0, 0}, {1, 3}}, 1); });
    Rejects<std::invalid_argument>([&] {
        model.Evaluate({{0, std::numeric_limits<size_t>::max()}}, 1);
    });
    for (int invalid : {-1, 0, 3, 32768, std::numeric_limits<int32_t>::max()})
        Rejects<std::invalid_argument>([&] { model.Evaluate({}, invalid); });
    for (int invalid : {-1, 255, 32768 * 256, std::numeric_limits<int32_t>::max()})
        Rejects<std::invalid_argument>([&] { ReportedLifeModel({}, invalid, 1, 10); });
    for (double invalid : {0.0, -1.0, .1, 3 / 256.0, 1 / 512.0, infinity, nan})
        Rejects<std::invalid_argument>([&] { ReportedLifeModel({}, 512, invalid, 10); });
    Rejects<std::length_error>([] { ReportedLifeModel({}, 512, 1 / 256.0, 257); });
    Rejects<std::invalid_argument>([] { ReportedLifeModel({{}}, 512, .25, 10); });
    Rejects<std::invalid_argument>([] { ReportedLifeModel({{{0, .9}}}, 512, .25, 10); });
    for (double invalid : {1 / 512.0, 8388608.0, infinity, nan}) {
        Rejects<std::invalid_argument>([&] { ReportedLifeModel({{{invalid, 1}}}, 512, .25, 10); });
        Rejects<std::invalid_argument>([&] { ReportedLifeModel({{{0, 1, invalid}}}, 512, .25, 10); });
        Rejects<std::invalid_argument>([&] { ReportedLifeModel({{{0, 1}, {invalid, 0}}}, 512, .25, 10); });
    }
    Rejects<std::invalid_argument>([] { ReportedLifeModel({{{0, 1, -1}}}, 512, .25, 10); });
    const ReportedLifeModel largest({{{0, 1}}}, 32768 * 256 - 1, 1, 32768);
    SameLifeResult(largest.Evaluate({{0, 0}}, 32767),
        EvaluateReportedLife({{0, {{0, 1}}}}, 32767, 32768 * 256 - 1, 1, 32768));
}

void TestExactLifeModel() {
    const std::vector<std::vector<LifeOutcome>> bank = {
        {{1 / 256.0, 1}}, {{-3, 1}}, {{444 / 256.0, 1}},
        {{.5, .25, .125}, {.125, .5}, {-.25, .25, 1}}
    };
    const int maximum = 700;
    const ReportedLifeModel fixed(bank, maximum, 1 / 256.0, 1024);
    SameLifeResult(fixed.EvaluateExact({}, 333), NativeLife({}, 333, maximum));
    const auto dies = fixed.EvaluateExact({{0, 0}}, 256);
    const auto survives = fixed.EvaluateExact({{0, 0}}, 257);
    Near(dies.death[0].lower, 1);
    Near(dies.expectedRemainingLifeUpper, 0);
    Near(survives.death[0].upper, 0);
    Near(survives.expectedRemainingLifeLower, 1);

    // Healing caps at 700 before the loss, and swapping equal-time events
    // cannot revive a state that was already absorbed.
    const auto healed = fixed.EvaluateExact({{0, 1}, {0, 2}}, 333);
    Near(healed.death.back().upper, 0);
    Near(healed.expectedRemainingLifeLower, 1);
    const auto reversed = fixed.EvaluateExact({{0, 2}, {0, 1}}, 333);
    Near(reversed.death.back().lower, 1);
    Near(reversed.expectedRemainingLifeUpper, 0);

    const std::vector<ReportedLifeEvent> schedule = {{0, 3}, {0, 0}, {.5, 3}, {1, 2}};
    std::vector<LifeEvent> expanded;
    for (const auto& event : schedule) expanded.push_back({event.seconds, bank[event.distributionIndex]});
    for (double width : {1 / 256.0, .25}) {
        const ReportedLifeModel model(bank, maximum, width, 1024);
        for (int initial : {256, 257, 333, 511, 512, 599, maximum}) {
            const auto oracle = NativeLife(expanded, initial, maximum);
            const auto exact = model.EvaluateExact(schedule, initial);
            const auto wire = model.Evaluate(schedule, initial / 256);
            if (width == 1 / 256.0) SameLifeResult(exact, oracle);
            for (size_t i = 0; i < schedule.size(); ++i) {
                assert(wire.death[i].lower <= exact.death[i].lower + 1e-12);
                assert(exact.death[i].lower <= oracle.death[i].lower + 1e-12);
                assert(oracle.death[i].upper <= exact.death[i].upper + 1e-12);
                assert(exact.death[i].upper <= wire.death[i].upper + 1e-12);
            }
            assert(wire.expectedRemainingLifeLower <= exact.expectedRemainingLifeLower + 1e-12);
            assert(exact.expectedRemainingLifeLower <= oracle.expectedRemainingLifeLower + 1e-12);
            assert(oracle.expectedRemainingLifeUpper <= exact.expectedRemainingLifeUpper + 1e-12);
            assert(exact.expectedRemainingLifeUpper <= wire.expectedRemainingLifeUpper + 1e-12);
        }
    }
    for (int invalid : {-1, 255, maximum + 1, std::numeric_limits<int32_t>::max()})
        Rejects<std::invalid_argument>([&] { fixed.EvaluateExact({}, invalid); });
    Rejects<std::invalid_argument>([&] { fixed.EvaluateExact({{1, 0}, {0, 1}}, 333); });
    Rejects<std::invalid_argument>([&] { fixed.EvaluateExact({{0, bank.size()}}, 333); });
}

void TestReportedLifeDeadline() {
    struct Clock { mutable size_t checks = 0; size_t stop = SIZE_MAX; } clock;
    const WorkDeadline::Token deadline{&clock, [](const void* context) noexcept {
        const auto& clock = *static_cast<const Clock*>(context);
        return ++clock.checks >= clock.stop;
    }};
    std::vector<std::vector<LifeOutcome>> bank(1);
    for (int i = 0; i < 256; ++i) bank[0].push_back({i / 256.0, 1 / 256.0, .125});
    const std::vector<ReportedLifeEvent> events{{0, 0}, {.04, 0}};
    constexpr int maximum = 1024, initial = 699;
    constexpr double width = 1 / 256.0;
    const ReportedLifeModel plain(bank, maximum, width, 1024);
    const ReportedLifeModel model(bank, maximum, width, 1024, deadline);
    assert(clock.checks > 12);
    // Checkpoints in the outcome scan, lower kernel, and upper kernel.
    for (size_t stop : {3u, 8u, 12u}) {
        clock = {0, stop};
        Rejects<WorkDeadline::Exhausted>([&] { ReportedLifeModel(bank, maximum, width, 1024, deadline); });
        assert(clock.checks == stop);
    }

    // Expire during state clearing, transitions, and the no-event reduction.
    for (size_t stop : {1u, 6u, 20u}) {
        clock = {0, stop};
        Rejects<WorkDeadline::Exhausted>([&] { model.EvaluateExact(events, initial, deadline); });
        assert(clock.checks == stop);
    }
    clock = {0, 6};
    Rejects<WorkDeadline::Exhausted>([&] { model.EvaluateExact({}, initial, deadline); });
    assert(clock.checks == 6);
    clock = {};
    const auto a = model.EvaluateExact(events, initial, deadline);
    const auto b = plain.EvaluateExact(events, initial);
    assert(clock.checks > 20 && a.death.size() == b.death.size());
    assert(a.expectedRemainingLifeLower == b.expectedRemainingLifeLower);
    assert(a.expectedRemainingLifeUpper == b.expectedRemainingLifeUpper);
    for (size_t i = 0; i < a.death.size(); ++i) {
        assert(a.death[i].seconds == b.death[i].seconds);
        assert(a.death[i].lower == b.death[i].lower);
        assert(a.death[i].upper == b.death[i].upper);
    }
    SameLifeResult(a, NativeLife({{0, bank[0]}, {.04, bank[0]}}, initial, maximum));

    clock = {0, 1};
    bank.push_back({{0, .9}});
    Rejects<std::invalid_argument>([&] { ReportedLifeModel(bank, maximum, width, 1024, deadline); });
    Rejects<std::invalid_argument>([&] { model.EvaluateExact(events, 255, deadline); });
    Rejects<std::invalid_argument>([&] { model.EvaluateExact({{0, 0}, {.04, 1}}, initial, deadline); });
    Rejects<std::invalid_argument>([&] { model.EvaluateExact({{.04, 0}, {0, 0}}, initial, deadline); });
    assert(clock.checks == 0);
}

void TestLife() {
    const auto before = EvaluateLife({{0, {{-2, 1}}}, {0, {{6, 1}}}}, 5, 10, 1, 11);
    Near(before.death[1].upper, 0);
    Near(before.expectedRemainingLifeLower, 1);
    Near(before.expectedRemainingLifeUpper, 1);
    const auto after = EvaluateLife({{0, {{6, 1}}}, {0, {{-2, 1}}}}, 5, 10, 1, 11);
    Near(after.death[0].lower, 1);
    Near(after.death[1].lower, 1);
    Near(after.expectedRemainingLifeUpper, 0);
    const auto cap = EvaluateLife({{0, {{-100, 1}}}, {1, {{7, 1}}}}, 5, 8, 1, 9);
    Near(cap.expectedRemainingLifeLower, 1);
    Near(cap.expectedRemainingLifeUpper, 1);
    const auto randomHeal = EvaluateLife({{0, {{-2, 0.5}, {0, 0.5}}}, {1, {{5, 1}}}}, 4, 8, 1, 9);
    Near(randomHeal.death[1].lower, 0.5);
    Near(randomHeal.death[1].upper, 0.5);
    Near(randomHeal.expectedRemainingLifeLower, 0.5);
    Near(randomHeal.expectedRemainingLifeUpper, 0.5);
    const auto fractional = EvaluateLife({{0, {{0, 1}}}}, 0.25, 2, 1, 3);
    Near(fractional.death[0].lower, 0);
    Near(fractional.death[0].upper, 1);
    Near(fractional.expectedRemainingLifeLower, 0);
    Near(fractional.expectedRemainingLifeUpper, 1);
    const auto empty = EvaluateLife({}, 1.5, 1.5, 1, 3);
    assert(empty.death.empty());
    Near(empty.expectedRemainingLifeLower, 1);
    Near(empty.expectedRemainingLifeUpper, 1.5);
    const auto normalized = EvaluateLife({{0, {{-1, 1 + 1e-13}}}}, 1, 2, 1, 3);
    Near(normalized.expectedRemainingLifeLower, 2);

    const auto fullAbsorb = EvaluateLife({{0, {{3, 1, 3}}}}, 5, 5, 1, 6);
    Near(fullAbsorb.expectedRemainingLifeLower, 2);
    Near(fullAbsorb.expectedRemainingLifeUpper, 2);
    const auto lifeSavingAbsorb = EvaluateLife({{0, {{4, 1, 3}}}}, 2, 5, 1, 6);
    Near(lifeSavingAbsorb.death[0].upper, 0);
    Near(lifeSavingAbsorb.expectedRemainingLifeLower, 1);
    const auto jointRounding = EvaluateLife({{0, {{0.5, 1, 0.5}}}}, 1, 2, 1, 3);
    Near(jointRounding.death[0].upper, 0);
    Near(jointRounding.expectedRemainingLifeLower, 1);
    Near(jointRounding.expectedRemainingLifeUpper, 1);
    const auto jointAbsorb = EvaluateLife({{0, {{6, 0.5, 4}, {0, 0.5, 0}}}}, 4, 10, 1, 11);
    Near(jointAbsorb.death[0].upper, 0);
    Near(jointAbsorb.expectedRemainingLifeLower, 3);
    const auto independentAbsorb = EvaluateLife({{0, {{0, 0.5, 4}, {0, 0.5, 0}}},
        {0, {{6, 0.5}, {0, 0.5}}}}, 4, 10, 1, 11);
    Near(independentAbsorb.death[1].lower, 0.25);
    const auto deadAbsorb = EvaluateLife({{0, {{4, 1}}}, {1, {{0, 1, 10}}}}, 4, 10, 1, 11);
    Near(deadAbsorb.death[1].lower, 1);
    Near(deadAbsorb.expectedRemainingLifeUpper, 0);

    // Enumerate exact quarter-HP states independently of the rounded-grid kernel.
    std::mt19937 random(4242);
    for (int trial = 0; trial < 200; ++trial) {
        const int maxHP = 4 + static_cast<int>(random() % 29);
        const int initial = 1 + static_cast<int>(random() % maxHP);
        const double width = 0.25 * (1 + random() % 6);
        std::vector<LifeEvent> events;
        for (int time = 0; time < 6; ++time) {
            events.push_back({static_cast<double>(time), {}});
            for (int outcome = 0; outcome < 3; ++outcome) {
                const int loss = static_cast<int>(random() % 33) - 12;
                const int healing = static_cast<int>(random() % 17);
                events.back().outcomes.push_back({loss * 0.25, outcome == 2 ? 0.5 : 0.25,
                    healing * 0.25});
            }
        }
        const auto result = EvaluateLife(events, initial * 0.25, maxHP * 0.25, width, 100);
        std::vector<double> exact(maxHP + 1, 0), next(maxHP + 1);
        exact[initial] = 1;
        for (size_t i = 0; i < events.size(); ++i) {
            std::fill(next.begin(), next.end(), 0);
            next[0] = exact[0];
            for (int hp = 1; hp <= maxHP; ++hp) {
                for (const auto& outcome : events[i].outcomes) {
                    const int loss = static_cast<int>(outcome.loss * 4);
                    const int healing = static_cast<int>(outcome.healingBeforeLoss * 4);
                    const int healed = std::min(maxHP, hp + healing);
                    const int destination = std::max(0, std::min(maxHP, healed - loss));
                    next[destination] += exact[hp] * outcome.probability;
                }
            }
            exact.swap(next);
            assert(result.death[i].lower <= exact[0] + 1e-12);
            assert(result.death[i].upper >= exact[0] - 1e-12);
            if (width == 0.25) {
                Near(result.death[i].lower, exact[0]);
                Near(result.death[i].upper, exact[0]);
            }
            if (i) {
                assert(result.death[i].lower >= result.death[i - 1].lower - 1e-12);
                assert(result.death[i].upper >= result.death[i - 1].upper - 1e-12);
            }
        }
        double expected = 0;
        for (int hp = 1; hp <= maxHP; ++hp) expected += exact[hp] * hp * 0.25;
        assert(result.expectedRemainingLifeLower <= expected + 1e-12);
        assert(result.expectedRemainingLifeUpper >= expected - 1e-12);
        if (width == 0.25) {
            Near(result.expectedRemainingLifeLower, expected);
            Near(result.expectedRemainingLifeUpper, expected);
        }
        const auto healthier = EvaluateLife(events, std::min(initial + 1, maxHP) * 0.25,
            maxHP * 0.25, width, 100);
        for (auto& event : events)
            for (auto& outcome : event.outcomes) outcome.loss -= 0.25;
        const auto moreHealing = EvaluateLife(events, initial * 0.25, maxHP * 0.25, width, 100);
        for (const auto* improved : {&healthier, &moreHealing}) {
            assert(improved->expectedRemainingLifeLower >= result.expectedRemainingLifeLower - 1e-12);
            assert(improved->expectedRemainingLifeUpper >= result.expectedRemainingLifeUpper - 1e-12);
            for (size_t i = 0; i < events.size(); ++i) {
                assert(improved->death[i].lower <= result.death[i].lower + 1e-12);
                assert(improved->death[i].upper <= result.death[i].upper + 1e-12);
            }
        }
    }

    const double largest = std::numeric_limits<double>::max();
    const auto extreme = EvaluateLife({{0, {{-largest, 1}}}}, largest, largest, largest, 2);
    Near(extreme.expectedRemainingLifeLower / largest, 1);
    Near(extreme.expectedRemainingLifeUpper / largest, 1);
    const auto extremeAbsorb = EvaluateLife({{0, {{0, 1, largest}}}}, largest, largest, largest, 2);
    Near(extremeAbsorb.expectedRemainingLifeLower / largest, 1);
    Near(extremeAbsorb.expectedRemainingLifeUpper / largest, 1);
    const auto fatal = EvaluateLife({{0, {{largest, 1}}}, {1, {{-largest, 1}}}}, 1, 2, 1, 3);
    Near(fatal.death[1].lower, 1);
    Near(fatal.expectedRemainingLifeUpper, 0);
    const double nan = std::numeric_limits<double>::quiet_NaN();
    const double infinity = std::numeric_limits<double>::infinity();
    for (double invalid : {0.0, -1.0, nan, infinity}) {
        Rejects<std::invalid_argument>([&] { EvaluateLife({}, invalid, 2, 1, 3); });
        Rejects<std::invalid_argument>([&] { EvaluateLife({}, 1, invalid, 1, 3); });
        Rejects<std::invalid_argument>([&] { EvaluateLife({}, 1, 2, invalid, 3); });
    }
    Rejects<std::invalid_argument>([] { EvaluateLife({}, 2, 1, 1, 3); });
    for (double invalid : {nan, infinity, -infinity})
        Rejects<std::invalid_argument>([&] { EvaluateLife({{0, {{invalid, 1}}}}, 1, 2, 1, 3); });
    for (double invalid : {-1.0, nan, infinity}) {
        Rejects<std::invalid_argument>([&] { EvaluateLife({{invalid, {{0, 1}}}}, 1, 2, 1, 3); });
        Rejects<std::invalid_argument>([&] { EvaluateLife({{0, {{0, invalid}}}}, 1, 2, 1, 3); });
        Rejects<std::invalid_argument>([&] { EvaluateLife({{0, {{0, 1, invalid}}}}, 1, 2, 1, 3); });
    }
    Rejects<std::invalid_argument>([] { EvaluateLife({{0, {}}}, 1, 2, 1, 3); });
    Rejects<std::invalid_argument>([] { EvaluateLife({{0, {{0, 0}}}}, 1, 2, 1, 3); });
    Rejects<std::invalid_argument>([] { EvaluateLife({{0, {{0, 0.9}}}}, 1, 2, 1, 3); });
    Rejects<std::invalid_argument>([] { EvaluateLife({{0, {{0, 1.1}}}}, 1, 2, 1, 3); });
    Rejects<std::invalid_argument>([] { EvaluateLife({{1, {{0, 1}}}, {0, {{0, 1}}}}, 1, 2, 1, 3); });
    Rejects<std::length_error>([] { EvaluateLife({}, 1, 2, 1, 2); });
    Rejects<std::length_error>([] { EvaluateLife({}, 1, 2, 1, 0); });
    Rejects<std::length_error>([] {
        EvaluateLife({}, 1, 2, std::numeric_limits<double>::denorm_min(), 100);
    });
    const double smallest = std::numeric_limits<double>::denorm_min();
    const auto tiny = EvaluateLife({{0, {{0, 1}}}}, smallest, smallest, largest, 2);
    Near(tiny.death[0].lower, 0);
    Near(tiny.death[0].upper, 1);
    assert(tiny.expectedRemainingLifeUpper == smallest);
}

}

int main() {
    TestReportedLifeModel();
    TestExactLifeModel();
    TestReportedLifeDeadline();
    TestReportedLife();
    TestLifeKernels();
    TestLife();
    const std::vector<Event> coin = {
        {0, {{0, 0.5}, {2, 0.5}}},
        {1, {{0, 0.5}, {2, 0.5}}},
        {2, {{0, 0.5}, {2, 0.5}}},
        {3, {{0, 0.5}, {2, 0.5}}}
    };
    const auto binomial = Evaluate(coin, 4, 1, 5);
    const double deaths[] = {0, 0.25, 0.5, 0.6875};
    for (size_t i = 0; i < coin.size(); ++i) {
        Near(binomial.death[i].lower, deaths[i]);
        Near(binomial.death[i].upper, deaths[i]);
        Near(binomial.death[i].seconds, coin[i].seconds);
    }
    Near(binomial.expectedTotalDamage, 4);
    const auto higherLife = Evaluate(coin, 5, 1, 6);
    for (size_t i = 0; i < coin.size(); ++i)
        assert(higherLife.death[i].upper <= binomial.death[i].upper);

    const auto steady = Evaluate({{1, {{4, 1}}}}, 5, 1, 6);
    const auto burst = Evaluate({{1, {{0, 0.5}, {8, 0.5}}}}, 5, 1, 6);
    Near(steady.expectedTotalDamage, burst.expectedTotalDamage);
    Near(steady.death[0].upper, 0);
    Near(burst.death[0].lower, 0.5);
    const auto fatal = Evaluate({{0, {{0, 1}}}, {0, {{5, 1}}}, {1, {{7, 1}}}}, 5, 1, 6);
    Near(fatal.death[0].upper, 0);
    Near(fatal.death[1].lower, 1);
    Near(fatal.death[2].lower, 1);
    Near(fatal.expectedTotalDamage, 12); // Nominal damage continues after absorption.

    const auto fractional = Evaluate({{1, {{0.8, 1}}}, {2, {{0.8, 1}}}}, 1.5, 1, 3);
    Near(fractional.death[0].upper, 0);
    Near(fractional.death[1].lower, 0);
    Near(fractional.death[1].upper, 1);
    const auto boundary = Evaluate({{0, {{1.5, 1}}}}, 1.5, 0.5, 4);
    Near(boundary.death[0].lower, 1);
    Near(boundary.death[0].upper, 1);
    const auto refined = Evaluate({{1, {{0.8, 1}}}, {2, {{0.8, 1}}}}, 1.5, 0.1, 16);
    Near(refined.death[1].lower, 1);
    Near(refined.death[1].upper, 1);
    const auto empty = Evaluate({}, 1, 1, 2);
    assert(empty.death.empty());
    Near(empty.expectedTotalDamage, 0);
    const auto normalized = Evaluate({{0, {{1, 1 + 1e-13}}}}, 1, 1, 2);
    Near(normalized.death[0].lower, 1);

    const double nan = std::numeric_limits<double>::quiet_NaN();
    const double infinity = std::numeric_limits<double>::infinity();
    for (double invalid : {0.0, -1.0, nan, infinity}) {
        Rejects<std::invalid_argument>([&] { Evaluate({}, invalid, 1, 10); });
        Rejects<std::invalid_argument>([&] { Evaluate({}, 1, invalid, 10); });
    }
    for (double invalid : {-1.0, nan, infinity}) {
        Rejects<std::invalid_argument>([&] { Evaluate({{invalid, {{0, 1}}}}, 1, 1, 2); });
        Rejects<std::invalid_argument>([&] { Evaluate({{0, {{invalid, 1}}}}, 1, 1, 2); });
        Rejects<std::invalid_argument>([&] { Evaluate({{0, {{0, invalid}}}}, 1, 1, 2); });
    }
    Rejects<std::invalid_argument>([] { Evaluate({{1, {{0, 1}}}, {0, {{0, 1}}}}, 1, 1, 2); });
    Rejects<std::invalid_argument>([] { Evaluate({{0, {}}}, 1, 1, 2); });
    Rejects<std::invalid_argument>([] { Evaluate({{0, {{1, 0}}}}, 1, 1, 2); });
    Rejects<std::invalid_argument>([] { Evaluate({{0, {{1, 0.9}}}}, 1, 1, 2); });
    Rejects<std::invalid_argument>([] { Evaluate({{0, {{1, 1.1}}}}, 1, 1, 2); });
    Rejects<std::length_error>([] { Evaluate({}, 5, 1, 5); });
    Rejects<std::length_error>([] { Evaluate({}, 1, 1, 0); });
    Rejects<std::length_error>([&] { Evaluate({}, 1, std::numeric_limits<double>::denorm_min(), 100); });
    const double largest = std::numeric_limits<double>::max();
    Rejects<std::overflow_error>([&] {
        Evaluate({{0, {{largest, 1}}}, {1, {{largest, 1}}}}, 1, 1, 2);
    });
    const auto huge = Evaluate({{0, {{largest, 1}}}}, 1, 1, 2);
    Near(huge.death[0].lower, 1);
    const double smallest = std::numeric_limits<double>::denorm_min();
    const auto tiny = Evaluate({{0, {{smallest, 1}}}}, smallest, largest, 2);
    Near(tiny.death[0].lower, 0);
    Near(tiny.death[0].upper, 1);
}
