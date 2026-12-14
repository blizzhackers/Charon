#include "headers/combat_race.h"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <stdexcept>

namespace CombatRace {
namespace {

constexpr long double ProbabilityTolerance = 1e-12L;

long double MeanLife(const std::vector<long double>& mass) {
    long double mean = 0;
    for (size_t hp = 1; hp < mass.size(); ++hp) mean += hp * mass[hp];
    return mean;
}

struct Transfer { long double killed, survived; };

Transfer Advance(std::vector<long double>& mass, std::vector<long double>& scratch,
    const Event& event, long double total) {
    std::fill(scratch.begin(), scratch.begin() + mass.size(), 0.0L);
    const int64_t maximum = static_cast<int64_t>(mass.size() - 1);
    for (size_t hp = 1; hp < mass.size(); ++hp) {
        if (mass[hp] == 0) continue;
        for (const auto& outcome : event.outcomes) {
            const int64_t next = std::clamp(int64_t(hp) - outcome.loss, int64_t(0), maximum);
            scratch[static_cast<size_t>(next)] += mass[hp] * (outcome.probability / total);
        }
    }
    long double alive = 0;
    for (size_t hp = 1; hp < mass.size(); ++hp) alive += scratch[hp];
    const long double totalMass = scratch[0] + alive;
    const Transfer transfer = {scratch[0] / totalMass, alive / totalMass};
    mass[0] = 0;
    for (size_t hp = 1; hp < mass.size(); ++hp)
        mass[hp] = alive > 0 ? scratch[hp] / alive : 0;
    return transfer;
}

void DecisionTime(long double weight, double seconds, long double& total, long double& mean) {
    if (weight == 0) return;
    total += weight;
    // An online weighted mean avoids overflowing a sum near DBL_MAX or losing
    // early tiny decisions by first scaling all times to a distant horizon.
    mean = std::min(static_cast<long double>(seconds),
        mean + (seconds - mean) * (weight / total));
}

}

Result Evaluate(const std::vector<Event>& events, int playerLife, int playerMaxLife,
    int enemyLife, int enemyMaxLife, size_t maxStates) {
    if (playerLife <= 0 || playerMaxLife < playerLife || enemyLife <= 0 || enemyMaxLife < enemyLife)
        throw std::invalid_argument("combat race requires positive initial HP within each maximum");
    const uint64_t playerStates = uint64_t(playerMaxLife) + 1;
    const uint64_t enemyStates = uint64_t(enemyMaxLife) + 1;
    const size_t arrayLimit = std::vector<long double>().max_size();
    if (playerStates + enemyStates > maxStates || playerStates > arrayLimit || enemyStates > arrayLimit)
        throw std::length_error("combat race exceeds state-domain limit");
    std::vector<long double> totals;
    totals.reserve(events.size());
    double previousTime = 0;
    for (const auto& event : events) {
        if (!std::isfinite(event.seconds) || event.seconds < previousTime)
            throw std::invalid_argument("combat race times must be finite, nonnegative and ordered");
        previousTime = event.seconds;
        if (event.outcomes.empty()) throw std::invalid_argument("combat race event must have outcomes");
        long double total = 0;
        for (const auto& outcome : event.outcomes) {
            if (!std::isfinite(outcome.probability) || outcome.probability < 0)
                throw std::invalid_argument("combat race probability must be finite and nonnegative");
            total += outcome.probability;
        }
        if (!std::isfinite(total) || std::abs(total - 1.0L) > ProbabilityTolerance)
            throw std::invalid_argument("combat race probabilities must sum to one");
        totals.push_back(total);
    }

    std::vector<long double> player(static_cast<size_t>(playerStates), 0);
    std::vector<long double> enemy(static_cast<size_t>(enemyStates), 0);
    std::vector<long double> scratch(std::max(player.size(), enemy.size()));
    player[playerLife] = enemy[enemyLife] = 1;
    long double ongoing = 1, win = 0, loss = 0, playerHP = 0, enemyHP = 0;
    long double decisionWeight = 0, decisionMean = 0;
    for (size_t i = 0; i < events.size() && ongoing > 0; ++i) {
        const auto& event = events[i];
        const auto transfer = Advance(event.damagesPlayer ? player : enemy, scratch, event, totals[i]);
        const long double terminal = ongoing * transfer.killed;
        if (event.damagesPlayer) {
            loss += terminal;
            enemyHP += terminal * MeanLife(enemy);
        } else {
            win += terminal;
            playerHP += terminal * MeanLife(player);
        }
        DecisionTime(terminal, event.seconds, decisionWeight, decisionMean);
        ongoing *= transfer.survived;
    }
    playerHP += ongoing * MeanLife(player);
    enemyHP += ongoing * MeanLife(enemy);
    DecisionTime(ongoing, events.empty() ? 0 : events.back().seconds, decisionWeight, decisionMean);
    return {
        static_cast<double>(std::clamp(win, 0.0L, 1.0L)),
        static_cast<double>(std::clamp(loss, 0.0L, 1.0L)),
        static_cast<double>(std::clamp(ongoing, 0.0L, 1.0L)),
        static_cast<double>(std::clamp(playerHP, 0.0L, static_cast<long double>(playerMaxLife))),
        static_cast<double>(std::clamp(enemyHP, 0.0L, static_cast<long double>(enemyMaxLife))),
        static_cast<double>(decisionMean)
    };
}

}
