#include "headers/combat_rollout.h"
#include "headers/combat_race.h"

#include <algorithm>
#include <cassert>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <limits>
#include <map>
#include <stdexcept>

#ifdef NDEBUG
#error Build this self-check with assertions enabled.
#endif

using namespace CombatRollout;

namespace {

template<class Exception, class F> void Rejects(F function) {
    bool rejected = false;
    try { function(); }
    catch (const Exception&) { rejected = true; }
    assert(rejected);
}

Distribution Hit(size_t victim, int32_t loss, int32_t healing = 0) {
    return {{1, {{victim, loss, healing}}}};
}

void Same(const Result& a, const Result& b) {
    assert(a.samples.size() == b.samples.size());
    for (size_t i = 0; i < a.samples.size(); ++i) {
        assert(a.samples[i].life256 == b.samples[i].life256);
        assert(a.samples[i].terminalFrame == b.samples[i].terminalFrame);
    }
}

void CessationAndAtomicity() {
    const std::vector<Actor> actors = {{10, 1024, 1024}, {20, 256, 256}, {30, 256, 256}};
    const std::vector<Distribution> bank = {Hit(1, 256), Hit(0, 512), Hit(0, 256)};
    std::vector<Event> events = {{1, 101, 0, false, 0}, {2, 102, 1, false, 1}, {3, 103, 2, false, 2}};
    const auto cancelled = Simulate(actors, bank, events, 0, 5, 1, 1);
    assert((cancelled.samples[0].life256 == std::vector<int32_t>{768, 0, 256}));
    assert(cancelled.samples[0].terminalFrame == 5);
    assert(cancelled.work.eventVisits == 3 && cancelled.work.effectApplications == 2);
    events[1].survivesSourceDeath = true;
    const auto released = Simulate(actors, bank, events, 0, 5, 1, 1);
    assert((released.samples[0].life256 == std::vector<int32_t>{256, 0, 256}));
    assert(released.work.effectApplications == 3);

    const std::vector<Actor> pair = {{1, 256, 256}, {2, 256, 256}};
    const std::vector<Distribution> hits = {Hit(1, 256), Hit(0, 256)};
    events = {{0, 201, 0, false, 0}, {0, 202, 1, false, 1}};
    const auto first = Simulate(pair, hits, events, 0, 7, 1, 1);
    assert(first.samples[0].life256[0] == 256 && first.samples[0].life256[1] == 0);
    assert(first.samples[0].terminalFrame == 7);
    std::reverse(events.begin(), events.end());
    const auto second = Simulate(pair, hits, events, 0, 7, 1, 1);
    assert(second.samples[0].life256[0] == 0 && second.samples[0].life256[1] == 256);
    assert(second.samples[0].terminalFrame == 0);

    const std::vector<Actor> jointActors = {{1, 256, 256}, {2, 512, 512}, {3, 512, 512}};
    const Distribution joint = {{1, {{0, 1}, {1, 256}, {2, 128, 256}}}};
    const auto atomic = Simulate(jointActors, {joint, Hit(2, 512)},
        {{2, 301, Environment, false, 0}, {3, 302, Environment, false, 1}}, 0, 9, 0, 1);
    assert((atomic.samples[0].life256 == std::vector<int32_t>{0, 256, 384}));
    assert(atomic.samples[0].terminalFrame == 2 && atomic.work.eventVisits == 1);
    assert(atomic.work.effectApplications == 3);

    const auto noRevival = Simulate({{1, 512, 512}, {2, 0, 512}}, {Hit(1, -512, 512)},
        {{0, 401, Environment, false, 0}}, 0, 4, 0, 1);
    assert(noRevival.samples[0].life256[1] == 0 && noRevival.work.effectApplications == 0);
    const auto deadPlayer = Simulate({{1, 0, 512}, {2, 512, 512}}, {Hit(1, 512)},
        {{0, 402, Environment, false, 0}}, 0, 4, 0, 1);
    assert((deadPlayer.samples[0].life256 == std::vector<int32_t>{0, 512}));
    assert(deadPlayer.samples[0].terminalFrame == 0 && deadPlayer.work.eventVisits == 0);
}

void NativeHP() {
    const auto threshold = Simulate({{1, 256, 256}}, {Hit(0, 1)},
        {{3, 1, Environment, false, 0}}, 0, 10, 0, 1);
    assert(threshold.samples[0].life256[0] == 0 && threshold.samples[0].terminalFrame == 3);
    for (int initial : {256, 512}) {
        const auto absorb = Simulate({{1, initial, 512}}, {Hit(0, 256, 256)},
            {{0, 2, Environment, false, 0}}, 0, 4, 0, 1);
        assert(absorb.samples[0].life256[0] == 256); // Cap before loss, not net healing.
    }
    const int32_t largest = std::numeric_limits<int32_t>::max();
    const int32_t smallest = std::numeric_limits<int32_t>::min();
    const auto signedHeal = Simulate({{1, 256, largest}}, {Hit(0, smallest, largest)},
        {{0, 3, Environment, false, 0}}, 0, 5, 0, 1);
    assert(signedHeal.samples[0].life256[0] == largest);
    const auto hugeLoss = Simulate({{1, largest, largest}}, {Hit(0, largest)},
        {{0, 4, Environment, false, 0}}, 0, 5, 0, 1);
    assert(hugeLoss.samples[0].life256[0] == 0);
    const auto zeroProbability = Simulate({{1, 256, 256}}, {{{0, {{0, 256}}}, {1 + 1e-13, {}}, {0, {}}}},
        {{0, 5, Environment, false, 0}}, 0, 5, 0, 256);
    for (const auto& sample : zeroProbability.samples) assert(sample.life256[0] == 256);
    Distribution zeroTail(9, Outcome{1.0 / 9, {}});
    zeroTail.push_back({0, {{0, 256}}});
    // This key/seed gives sample 0 the largest 53-bit draw; roundoff must not
    // assign the trailing zero-probability lethal outcome the CDF's residual.
    const auto tail = Simulate({{1, 256, 256}}, {zeroTail},
        {{0, 555, Environment, false, 0}}, 0, 1, 0x85feb8d488a62db1ULL, 1);
    assert(tail.samples[0].life256[0] == 256);
    const auto empty = Simulate({{1, 512, 512}}, {}, {}, 0, 42, 0, 1);
    assert(empty.samples[0].life256[0] == 512 && empty.samples[0].terminalFrame == 42);
}

void StableDrawsAndJointOutcomes() {
    const std::vector<Actor> actors = {{10, 4096, 4096}, {20, 256, 256}, {30, 256, 256}, {40, 256, 256}};
    const Distribution randomHit = {{.5, {{0, 256}}}, {.5, {{0, 512}}}};
    const std::vector<Distribution> bank = {Hit(1, 256), Hit(0, 512), randomHit};
    const std::vector<Event> events = {{1, 1001, 0, false, 0}, {2, 1002, 1, false, 1}, {3, 1003, 2, false, 2}};
    const auto baseline = Simulate(actors, bank, events, 0, 5, 4242, 256);
    Same(baseline, Simulate(actors, bank, events, 0, 5, 4242, 256));
    auto extra = events;
    extra.insert(extra.begin() + 2, {2, 9999, 1, false, 2});
    const auto extraCancelled = Simulate(actors, bank, extra, 0, 5, 4242, 256);
    Same(baseline, extraCancelled);
    assert(extraCancelled.work.eventVisits == baseline.work.eventVisits + 256);
    assert(extraCancelled.work.effectApplications == baseline.work.effectApplications);

    const size_t oldToNew[] = {1, 3, 0, 2};
    const std::vector<Actor> permuted = {actors[2], actors[0], actors[3], actors[1]};
    auto mappedBank = bank;
    auto mappedEvents = events;
    for (auto& distribution : mappedBank)
        for (auto& outcome : distribution)
            for (auto& effect : outcome.effects) effect.victim = oldToNew[effect.victim];
    for (auto& event : mappedEvents)
        if (event.source != Environment) event.source = oldToNew[event.source];
    const auto remapped = Simulate(permuted, mappedBank, mappedEvents, oldToNew[0], 5, 4242, 256);
    for (size_t sample = 0; sample < baseline.samples.size(); ++sample) {
        assert(baseline.samples[sample].terminalFrame == remapped.samples[sample].terminalFrame);
        for (size_t actor = 0; actor < actors.size(); ++actor)
            assert(baseline.samples[sample].life256[actor] == remapped.samples[sample].life256[oldToNew[actor]]);
    }
    auto reorderedBank = bank;
    std::swap(reorderedBank[0], reorderedBank[2]);
    auto reorderedEvents = events;
    for (auto& event : reorderedEvents)
        if (event.distributionIndex != 1) event.distributionIndex = 2 - event.distributionIndex;
    Same(baseline, Simulate(actors, reorderedBank, reorderedEvents, 0, 5, 4242, 256));

    const std::vector<Actor> independent = {{1, 4096, 4096}, {2, 4096, 4096}, {3, 4096, 4096}};
    const std::vector<Distribution> separate = {
        {{.5, {{1, 256}}}, {.5, {{1, 512}}}}, {{.5, {{2, 256}}}, {.5, {{2, 512}}}}
    };
    std::vector<Event> simultaneous = {{1, 2001, Environment, false, 0}, {1, 2002, Environment, false, 1}};
    const auto ordered = Simulate(independent, separate, simultaneous, 0, 2, 4242, 256);
    std::reverse(simultaneous.begin(), simultaneous.end());
    Same(ordered, Simulate(independent, separate, simultaneous, 0, 2, 4242, 256));

    const Distribution joint = {{.5, {}}, {.5, {{1, 256}, {2, 256}}}};
    const auto shared = Simulate({{1, 1024, 1024}, {2, 256, 256}, {3, 256, 256}}, {joint},
        {{0, 3001, Environment, false, 0}}, 0, 3, 4242, 256);
    size_t deaths = 0;
    for (const auto& sample : shared.samples) {
        assert(sample.life256[1] == sample.life256[2]);
        if (sample.life256[1] == 0) ++deaths;
    }
    assert(deaths > 0 && deaths < 256);
}

void RaceOracle() {
    const std::vector<Actor> actors = {{1, 512, 768}, {2, 768, 1024}};
    for (bool playerDies : {false, true}) {
        const std::vector<Distribution> bank = {Hit(playerDies ? 0 : 1, playerDies ? 512 : 768),
            Hit(playerDies ? 1 : 0, 1024)};
        const std::vector<Event> events = {{1, 4001, playerDies ? 1u : 0u, false, 0},
            {2, 4002, playerDies ? 0u : 1u, false, 1}};
        const auto sampled = Simulate(actors, bank, events, 0, 3, 0, 8);
        const auto exact = CombatRace::Evaluate({{1, playerDies, {{playerDies ? 512 : 768, 1}}},
            {2, !playerDies, {{1024, 1}}}}, 512 - 255, 768 - 255, 768 - 255, 1024 - 255, 1284);
        assert(exact.lossProbability == (playerDies ? 1 : 0));
        for (const auto& sample : sampled.samples) {
            assert(sample.life256[0] == (exact.expectedPlayerLife > 0 ? exact.expectedPlayerLife + 255 : 0));
            assert(sample.life256[1] == (exact.expectedEnemyLife > 0 ? exact.expectedEnemyLife + 255 : 0));
            if (playerDies) assert(sample.terminalFrame == exact.expectedDecisionSeconds);
        }
    }
}

void InvalidInputsAndBounds() {
    const std::vector<Actor> actors = {{1, 512, 512}, {2, 256, 256}};
    const std::vector<Distribution> bank = {Hit(0, 256)};
    const std::vector<Event> events = {{0, 1, Environment, false, 0}};
    Rejects<std::invalid_argument>([&] { Simulate({}, {}, {}, 0, 1, 0, 1); });
    Rejects<std::invalid_argument>([&] { Simulate(actors, bank, events, 2, 1, 0, 1); });
    Rejects<std::invalid_argument>([&] { Simulate(actors, bank, events, 0, 1, 0, 0); });
    Rejects<std::length_error>([&] { Simulate(actors, bank, events, 0, 1, 0, MaxSamples + 1); });
    for (int32_t invalid : {-1, 1, 255, 513}) {
        auto broken = actors;
        broken[0].life256 = invalid;
        Rejects<std::invalid_argument>([&] { Simulate(broken, bank, events, 0, 1, 0, 1); });
    }
    auto duplicate = actors;
    duplicate[1].identity = duplicate[0].identity;
    Rejects<std::invalid_argument>([&] { Simulate(duplicate, bank, events, 0, 1, 0, 1); });
    auto brokenMax = actors;
    brokenMax[0].maxLife256 = 255;
    Rejects<std::invalid_argument>([&] { Simulate(brokenMax, bank, events, 0, 1, 0, 1); });
    Rejects<std::invalid_argument>([&] { Simulate(actors, bank, {{2, 1, Environment, false, 0}}, 0, 1, 0, 1); });
    Rejects<std::invalid_argument>([&] { Simulate(actors, bank,
        {{1, 1, Environment, false, 0}, {0, 2, Environment, false, 0}}, 0, 1, 0, 1); });
    Rejects<std::invalid_argument>([&] { Simulate(actors, bank,
        {{0, 1, Environment, false, 0}, {1, 1, Environment, false, 0}}, 0, 1, 0, 1); });
    Rejects<std::invalid_argument>([&] { Simulate(actors, bank, {{0, 1, 2, false, 0}}, 0, 1, 0, 1); });
    Rejects<std::invalid_argument>([&] { Simulate(actors, bank, {{0, 1, Environment, false, 1}}, 0, 1, 0, 1); });
    Rejects<std::invalid_argument>([&] { Simulate(actors, {{}}, {}, 0, 1, 0, 1); });
    Rejects<std::invalid_argument>([&] { Simulate(actors, {Hit(2, 1)}, events, 0, 1, 0, 1); });
    Rejects<std::invalid_argument>([&] { Simulate(actors, {Hit(0, 1, -1)}, events, 0, 1, 0, 1); });
    Rejects<std::invalid_argument>([&] { Simulate(actors, {{{1, {{0, 1}, {0, -1}}}}}, events, 0, 1, 0, 1); });
    const double nan = std::numeric_limits<double>::quiet_NaN();
    const double infinity = std::numeric_limits<double>::infinity();
    for (double invalid : {-1.0, nan, infinity, .9, 1.1, 0.0})
        Rejects<std::invalid_argument>([&] { Simulate(actors, {{{invalid, {}}}}, events, 0, 1, 0, 1); });
    // Unused bank entries and zero-probability effects are still checked.
    Rejects<std::invalid_argument>([&] { Simulate(actors, {bank[0], {{1, {}}, {0, {{2, 0}}}}}, events, 0, 1, 0, 1); });
    Rejects<std::invalid_argument>([&] { Simulate(actors, {bank[0], {{1, {}}, {0, {{0, 0, -1}}}}}, events, 0, 1, 0, 1); });
    Rejects<std::invalid_argument>([&] { Simulate({{1, 0, 512}}, bank,
        {{0, 1, Environment, false, 0}, {1, 2, 7, false, 0}}, 0, 1, 0, 1); });

    std::vector<Actor> tooManyActors;
    for (size_t i = 0; i <= MaxActors; ++i) tooManyActors.push_back({i, 512, 512});
    Rejects<std::length_error>([&] { Simulate(tooManyActors, {}, {}, 0, 1, 0, 1); });
    std::vector<Distribution> tooManyDistributions(MaxDistributions + 1, Distribution{{1, {}}});
    Rejects<std::length_error>([&] { Simulate(actors, tooManyDistributions, {}, 0, 1, 0, 1); });
    std::vector<Event> tooManyEvents;
    for (size_t i = 0; i <= MaxEvents; ++i) tooManyEvents.push_back({0, i, Environment, false, 0});
    Rejects<std::length_error>([&] { Simulate(actors, bank, tooManyEvents, 0, 1, 0, 1); });
    Distribution outcomes(MaxOutcomes, Outcome{1.0 / MaxOutcomes, {}});
    const auto largestBank = Simulate(actors, {outcomes}, events, 0, 1, 0, 1);
    assert(largestBank.work.outcomes == MaxOutcomes);
    outcomes.push_back({0, {}});
    Rejects<std::length_error>([&] { Simulate(actors, {outcomes}, events, 0, 1, 0, 1); });

    std::vector<Actor> fullActors;
    std::vector<Effect> effects;
    for (size_t i = 0; i < MaxActors; ++i) {
        fullActors.push_back({i, 512, 512});
        effects.push_back({i, 0});
    }
    Distribution fullEffects(2048, Outcome{1.0 / 2048, effects});
    const auto effectBoundary = Simulate(fullActors, {fullEffects}, events, 0, 1, 0, 1);
    assert(effectBoundary.work.effects == MaxEffects);
    fullEffects.push_back({0, {{0, 0}}});
    Rejects<std::length_error>([&] { Simulate(fullActors, {fullEffects}, events, 0, 1, 0, 1); });

    effects.resize(14);
    auto smaller = effects;
    smaller.resize(6);
    std::vector<Distribution> workBank = {{{1, effects}}, {{1, smaller}}};
    std::vector<Event> workEvents;
    for (size_t i = 0; i < MaxEvents; ++i)
        workEvents.push_back({static_cast<uint32_t>(i), i, Environment, false, i < 252 ? 0u : 1u});
    const auto workBoundary = Simulate(fullActors, workBank, workEvents, 0, 255, 0, 256);
    assert(workBoundary.work.estimatedSampleWork == MaxPrimitiveWork);
    workBank[1][0].effects.push_back({6, 0});
    Rejects<std::length_error>([&] { Simulate(fullActors, workBank, workEvents, 0, 255, 0, 256); });
}

void Benchmark() {
    // Supplied 1..3 physical HP PMF: hit .57, conditional crit .05, no defenses.
    std::map<int32_t, double> mass;
    mass[0] = .43;
    for (int32_t roll = 256; roll < 768; ++roll) {
        mass[roll] += .57 * .95 / 512;
        mass[roll * 2] += .57 * .05 / 512;
    }
    Distribution attack;
    for (const auto& outcome : mass)
        attack.push_back({outcome.second, outcome.first == 0 ? std::vector<Effect>{} :
            std::vector<Effect>{{0, outcome.first}}});
    assert(attack.size() == 897);
    const std::vector<Distribution> bank = {attack};
    for (size_t pack : {size_t(1), size_t(4), size_t(8)}) {
        std::vector<Actor> actors = {{1, 160 * 256, 160 * 256}};
        for (size_t i = 1; i <= pack; ++i) actors.push_back({i + 1, 4 * 256, 4 * 256});
        std::vector<Event> events;
        for (size_t attackIndex = 0; attackIndex < 3; ++attackIndex) {
            const uint32_t frame[] = {9, 40, 71};
            for (size_t source = 1; source <= pack; ++source)
                events.push_back({frame[attackIndex], source * 16 + attackIndex, source, false, 0});
        }
        for (size_t samples : {size_t(64), size_t(256)}) {
            const auto reference = Simulate(actors, bank, events, 0, 75, 4242, samples);
            assert(reference.work.eventVisits == samples * events.size());
            const auto start = std::chrono::steady_clock::now();
            for (int repeat = 0; repeat < 20; ++repeat)
                Same(Simulate(actors, bank, events, 0, 75, 4242, samples), reference);
            const double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - start).count() / 20;
            std::printf("rollout pack=%zu samples=%zu outcomes=%zu events=%zu estimated=%llu visits=%llu effects=%llu: %.3f ms average\n",
                pack, samples, attack.size(), events.size(), static_cast<unsigned long long>(reference.work.estimatedSampleWork),
                static_cast<unsigned long long>(reference.work.eventVisits),
                static_cast<unsigned long long>(reference.work.effectApplications), ms);
        }
    }
}

}

int main() {
    CessationAndAtomicity();
    NativeHP();
    StableDrawsAndJointOutcomes();
    RaceOracle();
    InvalidInputsAndBounds();
    Benchmark();
    std::puts("combat rollout checks passed");
}
