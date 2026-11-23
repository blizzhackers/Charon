#include "headers/melee_distribution.h"

#include <algorithm>
#include <cmath>
#include <limits>
#include <map>
#include <stdexcept>

namespace MeleeDistribution {
namespace {

constexpr size_t OutcomeQuantum = 64;

int32_t NativeValue(int64_t value) {
    if (value < 0 || value > std::numeric_limits<int32_t>::max())
        throw std::overflow_error("melee damage exceeds native int32 range");
    return static_cast<int32_t>(value);
}

struct PhysicalRolls {
    int32_t minimum, maximum;
    size_t support;
    long double zero, branch[2];
};

PhysicalRolls Prepare(int32_t minDamage, int32_t maxDamage, double toHit, double block, double critical,
    size_t maxOutcomeWork) {
    for (double probability : {toHit, block, critical})
        if (!std::isfinite(probability) || probability < 0 || probability > 1)
            throw std::invalid_argument("melee probabilities must be finite and in [0,1]");
    const int32_t minimum = NativeValue(int64_t(std::max(minDamage, 1)) * 256);
    int32_t maximum = NativeValue(int64_t(std::max(maxDamage, 2)) * 256);
    if (maximum <= minimum) maximum = NativeValue(int64_t(minimum) + 256);
    const size_t support = static_cast<size_t>(maximum - minimum);
    const long double hit = static_cast<long double>(toHit) * (1.0L - block);
    const long double zero = (1.0L - toHit) + static_cast<long double>(toHit) * block;
    const long double branch[] = {hit * (1.0L - critical), hit * critical};
    const size_t branches = (branch[0] > 0 ? 1u : 0u) + (branch[1] > 0 ? 1u : 0u);
    const uint64_t work = uint64_t(support) * branches + (zero > 0 ? 1u : 0u);
    if (support > maxOutcomeWork || work > maxOutcomeWork)
        throw std::length_error("melee distribution exceeds outcome work limit");
    if (branch[1] > 0) NativeValue(int64_t(maximum - 1) * 2);
    return {minimum, maximum, support, zero, {branch[0], branch[1]}};
}

void ValidateMitigation(const PhysicalRolls& rolls, const DamageMitigation::Defense& physicalDefense) {
    std::array<DamageMitigation::Defense, DamageMitigation::Count> defense = {};
    defense[DamageMitigation::Physical] = physicalDefense;
    std::array<int32_t, DamageMitigation::Count> raw = {};
    for (size_t kind = 0; kind < 2; ++kind) {
        if (rolls.branch[kind] == 0) continue;
        const auto probe = [&](int64_t roll) {
            raw[DamageMitigation::Physical] = NativeValue(roll * (kind == 0 ? 1 : 2));
            DamageMitigation::Evaluate(raw, defense);
        };
        // Physical-only mitigation imposes monotone bounds on raw minus
        // flat reduction. The endpoints suffice for a valid branch.
        probe(rolls.minimum);
        try { probe(rolls.maximum - 1); }
        catch (const std::runtime_error&) {
            // Keep the first native error when the far endpoint fails at
            // a different check, e.g. overflow after an unsupported percent.
            int64_t first = int64_t(rolls.minimum) + 1, last = rolls.maximum - 1;
            while (first < last) {
                const auto mid = first + (last - first) / 2;
                try { probe(mid); first = mid + 1; }
                catch (const std::runtime_error&) { last = mid; }
            }
            probe(first);
        }
    }
}

}

void ValidatePhysical(int32_t minDamage, int32_t maxDamage, double toHit, double block, double critical,
    const DamageMitigation::Defense& physicalDefense, size_t maxOutcomeWork) {
    ValidateMitigation(Prepare(minDamage,maxDamage,toHit,block,critical,maxOutcomeWork),physicalDefense);
}

std::vector<DamageDistribution::LifeOutcome> Physical(int32_t minDamage,
    int32_t maxDamage, double toHit, double block, double critical,
    const DamageMitigation::Defense& physicalDefense, size_t maxOutcomeWork, WorkDeadline::Token deadline) {
    const auto rolls = Prepare(minDamage,maxDamage,toHit,block,critical,maxOutcomeWork);
    if (deadline.expired) ValidateMitigation(rolls,physicalDefense);
    deadline.Check();
    std::array<DamageMitigation::Defense, DamageMitigation::Count> defense = {};
    defense[DamageMitigation::Physical] = physicalDefense;
    std::array<int32_t, DamageMitigation::Count> raw = {};
    std::map<int32_t, long double> mass;
    if (rolls.zero > 0) mass[0] = rolls.zero;
    for (size_t kind = 0; kind < 2; ++kind) {
        if (rolls.branch[kind] == 0) continue;
        const long double probability = rolls.branch[kind] / rolls.support;
        for (int64_t roll = rolls.minimum; roll < rolls.maximum; ++roll) {
            if (deadline.expired && (roll-rolls.minimum) % OutcomeQuantum == 0) deadline.Check();
            raw[DamageMitigation::Physical] = NativeValue(roll * (kind == 0 ? 1 : 2));
            const auto result = DamageMitigation::Evaluate(raw, defense);
            mass[result.damage] += probability;
        }
    }
    long double total = 0;
    size_t visited = 0;
    for (const auto& outcome : mass) {
        if (deadline.expired && visited++ % OutcomeQuantum == 0) deadline.Check();
        total += outcome.second;
    }
    std::vector<DamageDistribution::LifeOutcome> outcomes;
    outcomes.reserve(mass.size());
    visited = 0;
    for (const auto& outcome : mass) {
        if (deadline.expired && visited++ % OutcomeQuantum == 0) deadline.Check();
        outcomes.push_back({outcome.first / 256.0, static_cast<double>(outcome.second / total)});
    }
    deadline.Check();
    return outcomes;
}

}
