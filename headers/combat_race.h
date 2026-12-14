#pragma once

#include <cstddef>
#include <vector>

namespace CombatRace {

struct Outcome {
    int loss; // Negative loss heals, capped at the affected actor's maximum.
    double probability;
};

struct Event {
    double seconds;
    bool damagesPlayer;
    std::vector<Outcome> outcomes;
};

struct Result {
    double winProbability;
    double lossProbability;
    double unresolvedProbability;
    double expectedPlayerLife;
    double expectedEnemyLife;
    double expectedDecisionSeconds;
};

// Exact finite integer-HP model, subject to ordinary floating-point arithmetic.
// Events are independent; each affects one actor. HP<=0 ends the entire race,
// cancelling later events (including healing); equal-time events keep input order.
// Expected HP preserves the surviving actor at termination, with dead HP valued 0.
// Expected decision time includes unresolved probability at the last event time
// (zero for no events). This is not native HP precision or a spatial/AI risk bound.
// Initial HP must be positive and <= its positive maximum. Times must be finite,
// nonnegative and ordered; outcome lists nonempty with finite probabilities>=0,
// summing to one within 1e-12, then normalized. All events are validated up front.
// maxStates bounds the combined domain (playerMaxLife+1)+(enemyMaxLife+1), not
// total bytes: two marginal arrays plus one transient array of the larger size.
// Invalid inputs throw invalid_argument; excessive domains throw length_error.
Result Evaluate(const std::vector<Event>& events, int playerLife, int playerMaxLife,
    int enemyLife, int enemyMaxLife, size_t maxStates);

}
