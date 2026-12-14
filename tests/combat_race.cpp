#include "headers/combat_race.h"

#include <algorithm>
#include <cassert>
#include <cmath>
#include <cstdint>
#include <limits>
#include <map>
#include <random>
#include <stdexcept>
#include <tuple>

#ifdef NDEBUG
#error Build this self-check with assertions enabled.
#endif

using namespace CombatRace;

namespace {

void Near(double value, double expected) {
    assert(std::abs(value - expected) < 1e-11);
}

template<class Exception, class F> void Rejects(F function) {
    bool rejected = false;
    try { function(); }
    catch (const Exception&) { rejected = true; }
    assert(rejected);
}

Result JointOracle(const std::vector<Event>& events, int player, int playerMax, int enemy, int enemyMax) {
    // Full joint HP distribution, retaining death time on absorbing terminal states.
    using State = std::tuple<int, int, double>;
    std::map<State, long double> mass = {{{player, enemy, -1}, 1}};
    for (const auto& event : events) {
        long double total = 0;
        for (const auto& outcome : event.outcomes) total += outcome.probability;
        std::map<State, long double> next;
        for (const auto& state : mass) {
            const int p = std::get<0>(state.first), e = std::get<1>(state.first);
            if (p == 0 || e == 0) {
                next[state.first] += state.second;
                continue;
            }
            for (const auto& outcome : event.outcomes) {
                int nextP = p, nextE = e;
                if (event.damagesPlayer)
                    nextP = static_cast<int>(std::clamp(int64_t(p) - outcome.loss, int64_t(0), int64_t(playerMax)));
                else
                    nextE = static_cast<int>(std::clamp(int64_t(e) - outcome.loss, int64_t(0), int64_t(enemyMax)));
                const double time = nextP == 0 || nextE == 0 ? event.seconds : -1;
                next[{nextP, nextE, time}] += state.second * (outcome.probability / total);
            }
        }
        mass.swap(next);
    }
    long double win = 0, loss = 0, unresolved = 0, playerHP = 0, enemyHP = 0, time = 0;
    for (const auto& state : mass) {
        const int p = std::get<0>(state.first), e = std::get<1>(state.first);
        const double stopped = std::get<2>(state.first);
        if (p == 0) loss += state.second;
        else if (e == 0) win += state.second;
        else unresolved += state.second;
        playerHP += p * state.second;
        enemyHP += e * state.second;
        time += state.second * (stopped >= 0 ? stopped : events.empty() ? 0 : events.back().seconds);
    }
    return {static_cast<double>(win), static_cast<double>(loss), static_cast<double>(unresolved),
        static_cast<double>(playerHP), static_cast<double>(enemyHP), static_cast<double>(time)};
}

void Compare(const std::vector<Event>& events, int player, int playerMax, int enemy, int enemyMax) {
    const auto expected = JointOracle(events, player, playerMax, enemy, enemyMax);
    const auto actual = Evaluate(events, player, playerMax, enemy, enemyMax,
        static_cast<size_t>(playerMax) + enemyMax + 2);
    Near(actual.winProbability, expected.winProbability);
    Near(actual.lossProbability, expected.lossProbability);
    Near(actual.unresolvedProbability, expected.unresolvedProbability);
    Near(actual.winProbability + actual.lossProbability + actual.unresolvedProbability, 1);
    Near(actual.expectedPlayerLife, expected.expectedPlayerLife);
    Near(actual.expectedEnemyLife, expected.expectedEnemyLife);
    Near(actual.expectedDecisionSeconds, expected.expectedDecisionSeconds);
}

}

int main() {
    const auto empty = Evaluate({}, 2, 3, 4, 5, 10);
    Near(empty.winProbability, 0); Near(empty.lossProbability, 0);
    Near(empty.unresolvedProbability, 1);
    Near(empty.expectedPlayerLife, 2); Near(empty.expectedEnemyLife, 4);
    Near(empty.expectedDecisionSeconds, 0);
    const auto victory = Evaluate({{1, false, {{4, 1}}}, {2, true, {{100, 1}}}}, 5, 5, 4, 4, 11);
    Near(victory.winProbability, 1); Near(victory.lossProbability, 0);
    Near(victory.expectedPlayerLife, 5); Near(victory.expectedEnemyLife, 0);
    Near(victory.expectedDecisionSeconds, 1);
    const auto defeat = Evaluate({{1, true, {{5, 1}}}, {2, false, {{4, 1}}}, {3, false, {{-10, 1}}}},
        5, 5, 4, 10, 17);
    Near(defeat.lossProbability, 1); Near(defeat.expectedEnemyLife, 4);
    Near(defeat.expectedPlayerLife, 0); Near(defeat.expectedDecisionSeconds, 1);
    const auto playerFirst = Evaluate({{0, true, {{1, 1}}}, {0, false, {{1, 1}}}}, 1, 1, 1, 1, 4);
    const auto enemyFirst = Evaluate({{0, false, {{1, 1}}}, {0, true, {{1, 1}}}}, 1, 1, 1, 1, 4);
    Near(playerFirst.lossProbability, 1); Near(enemyFirst.winProbability, 1);
    Compare({{0, true, {{-10, 1}}}, {1, false, {{4, 1}}}, {2, true, {{100, 1}}}}, 2, 5, 4, 4);
    const std::vector<Event> mixed = {{1, false, {{3, .5}, {0, .5}}},
        {2, true, {{3, .5}, {0, .5}}}, {3, true, {{-10, 1}}}};
    const auto mixture = Evaluate(mixed, 3, 10, 3, 3, 15);
    Near(mixture.winProbability, .5); Near(mixture.lossProbability, .25);
    Near(mixture.unresolvedProbability, .25);
    Near(mixture.expectedPlayerLife, 4); Near(mixture.expectedEnemyLife, 1.5);
    Near(mixture.expectedDecisionSeconds, 1.75);
    Compare(mixed, 3, 10, 3, 3);
    Compare({{0, true, {{0, .1}, {1, .2}, {-2, .7 + 1e-13}}},
        {1, false, {{0, .6}, {2, .4}}}, {2, true, {{3, 0}, {0, 1}}}}, 1, 3, 2, 4);

    std::mt19937 random(88421);
    for (int trial = 0; trial < 1000; ++trial) {
        const int playerMax = 1 + static_cast<int>(random() % 5);
        const int enemyMax = 1 + static_cast<int>(random() % 5);
        const int player = 1 + static_cast<int>(random() % playerMax);
        const int enemy = 1 + static_cast<int>(random() % enemyMax);
        std::vector<Event> events;
        for (int frame = 0; frame < 8; ++frame) {
            Event event = {frame / 2.0, random() % 2 != 0, {}};
            for (int outcome = 0; outcome < 4; ++outcome)
                event.outcomes.push_back({static_cast<int>(random() % 11) - 4, .25});
            events.push_back(event);
        }
        Compare(events, player, playerMax, enemy, enemyMax);
    }

    Compare({{0, true, {{std::numeric_limits<int>::min(), 1}}},
        {1, false, {{std::numeric_limits<int>::max(), 1}}}}, 1, 2, 1, 1);
    const auto rareSurvivor = Evaluate({{0, true, {{1, 1}, {0, 1e-20}}}}, 1, 1, 1, 1, 4);
    assert(rareSurvivor.unresolvedProbability > 0);
    assert(rareSurvivor.expectedPlayerLife > 0);
    const double largest = std::numeric_limits<double>::max();
    const auto hugeTime = Evaluate({{largest / 2, false, {{1, .5}, {0, .5}}},
        {largest, true, {{1, 1}}}}, 1, 1, 1, 1, 4);
    Near(hugeTime.expectedDecisionSeconds / largest, .75);
    const double smallest = std::numeric_limits<double>::denorm_min();
    const auto tinyTime = Evaluate({{smallest, false, {{1, 1}}}, {largest, true, {{1, 1}}}},
        1, 1, 1, 1, 4);
    assert(tinyTime.expectedDecisionSeconds == smallest);

    for (int invalid : {0, -1, std::numeric_limits<int>::min()}) {
        Rejects<std::invalid_argument>([&] { Evaluate({}, invalid, 2, 1, 2, 6); });
        Rejects<std::invalid_argument>([&] { Evaluate({}, 1, invalid, 1, 2, 6); });
        Rejects<std::invalid_argument>([&] { Evaluate({}, 1, 2, invalid, 2, 6); });
        Rejects<std::invalid_argument>([&] { Evaluate({}, 1, 2, 1, invalid, 6); });
    }
    Rejects<std::invalid_argument>([] { Evaluate({}, 3, 2, 1, 2, 6); });
    Rejects<std::invalid_argument>([] { Evaluate({}, 1, 2, 3, 2, 6); });
    Rejects<std::length_error>([] { Evaluate({}, 1, 1, 1, 1, 3); });
    Rejects<std::length_error>([] { Evaluate({}, 1, 1, 1, 1, 0); });
    Rejects<std::length_error>([] {
        Evaluate({}, 1, std::numeric_limits<int>::max(), 1, std::numeric_limits<int>::max(), 100);
    });
    const double nan = std::numeric_limits<double>::quiet_NaN();
    const double infinity = std::numeric_limits<double>::infinity();
    for (double invalid : {-1.0, nan, infinity}) {
        Rejects<std::invalid_argument>([&] { Evaluate({{invalid, true, {{0, 1}}}}, 1, 1, 1, 1, 4); });
        Rejects<std::invalid_argument>([&] { Evaluate({{0, true, {{0, invalid}}}}, 1, 1, 1, 1, 4); });
    }
    Rejects<std::invalid_argument>([] { Evaluate({{1, true, {{0, 1}}}, {0, false, {{0, 1}}}}, 1, 1, 1, 1, 4); });
    Rejects<std::invalid_argument>([] { Evaluate({{0, true, {}}}, 1, 1, 1, 1, 4); });
    for (double invalid : {0.0, .9, 1.1})
        Rejects<std::invalid_argument>([&] { Evaluate({{0, true, {{0, invalid}}}}, 1, 1, 1, 1, 4); });
    Rejects<std::invalid_argument>([&] {
        Evaluate({{0, false, {{1, 1}}}, {1, true, {{0, 1}, {0, nan}}}}, 1, 1, 1, 1, 4);
    });
    Rejects<std::invalid_argument>([] {
        Evaluate({{0, false, {{1, 1}}}, {1, true, {}}}, 1, 1, 1, 1, 4);
    });
}
