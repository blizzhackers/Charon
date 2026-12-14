#include "headers/combat_rollout.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <stdexcept>
#include <utility>

namespace CombatRollout {
namespace {

constexpr long double ProbabilityTolerance = 1e-12L;

uint64_t Mix(uint64_t value) {
    value = (value ^ (value >> 30)) * 0xbf58476d1ce4e5b9ULL;
    value = (value ^ (value >> 27)) * 0x94d049bb133111ebULL;
    return value ^ (value >> 31);
}

double Draw(uint64_t seed, size_t sample, uint64_t eventKey) {
    const uint64_t bits = Mix(seed ^ Mix(eventKey + 0x9e3779b97f4a7c15ULL) ^
        Mix(uint64_t(sample) + 0xd1b54a32d192ed03ULL));
    return static_cast<double>(bits >> 11) * (1.0 / 9007199254740992.0);
}

}

Result Simulate(const std::vector<Actor>& actors, const std::vector<Distribution>& distributions,
    const std::vector<Event>& events,
    size_t playerIndex, uint32_t horizonFrame, uint64_t seed, size_t samples) {
    if (actors.size() > MaxActors || distributions.size() > MaxDistributions ||
        events.size() > MaxEvents || samples > MaxSamples)
        throw std::length_error("combat rollout exceeds actor/event/sample limit");
    if (actors.empty() || playerIndex >= actors.size() || samples == 0)
        throw std::invalid_argument("combat rollout requires actors, a player index, and samples");
    for (size_t i = 0; i < actors.size(); ++i) {
        const auto& actor = actors[i];
        if (actor.maxLife256 < 256 || actor.life256 < 0 ||
            (actor.life256 > 0 && actor.life256 < 256) || actor.life256 > actor.maxLife256)
            throw std::invalid_argument("combat rollout actor HP is outside native alive/dead range");
        for (size_t j = 0; j < i; ++j)
            if (actors[j].identity == actor.identity)
                throw std::invalid_argument("combat rollout actor identities must be unique");
    }

    WorkCounts work = {actors.size(), distributions.size(), events.size(), 0, 0, 0, 0, 0};
    std::array<long double, MaxDistributions> totals = {};
    std::array<size_t, MaxDistributions> maxEffects = {}, comparisons = {};
    for (size_t i = 0; i < distributions.size(); ++i) {
        const auto& distribution = distributions[i];
        if (distribution.empty()) throw std::invalid_argument("combat rollout distribution must have outcomes");
        if (distribution.size() > MaxOutcomes - work.outcomes)
            throw std::length_error("combat rollout exceeds total outcome limit");
        work.outcomes += distribution.size();
        long double total = 0;
        for (const auto& outcome : distribution) {
            if (!std::isfinite(outcome.probability) || outcome.probability < 0)
                throw std::invalid_argument("combat rollout probability must be finite and nonnegative");
            total += outcome.probability;
            if (outcome.effects.size() > MaxEffects - work.effects)
                throw std::length_error("combat rollout exceeds total effect limit");
            work.effects += outcome.effects.size();
            maxEffects[i] = std::max(maxEffects[i], outcome.effects.size());
            uint32_t victims = 0;
            for (const auto& effect : outcome.effects) {
                if (effect.victim >= actors.size() || effect.healingBeforeLoss256 < 0)
                    throw std::invalid_argument("combat rollout victim/healing is out of range");
                const uint32_t bit = uint32_t(1) << effect.victim;
                if (victims & bit) throw std::invalid_argument("combat rollout outcome repeats a victim");
                victims |= bit;
            }
        }
        if (!std::isfinite(total) || std::abs(total - 1.0L) > ProbabilityTolerance)
            throw std::invalid_argument("combat rollout probabilities must sum to one");
        totals[i] = total;
        for (size_t count = distribution.size(); count; count >>= 1) ++comparisons[i];
    }
    uint64_t perSample = actors.size();
    uint32_t previousFrame = 0;
    for (size_t i = 0; i < events.size(); ++i) {
        const auto& event = events[i];
        if (event.frame < previousFrame || event.frame > horizonFrame)
            throw std::invalid_argument("combat rollout frames must be ordered within the horizon");
        previousFrame = event.frame;
        if (event.source != Environment && event.source >= actors.size())
            throw std::invalid_argument("combat rollout source index is out of range");
        if (event.distributionIndex >= distributions.size())
            throw std::invalid_argument("combat rollout distribution index is out of range");
        for (size_t j = 0; j < i; ++j)
            if (events[j].key == event.key)
                throw std::invalid_argument("combat rollout event keys must be unique");
        perSample += 1 + comparisons[event.distributionIndex] + maxEffects[event.distributionIndex];
    }
    if (perSample > MaxPrimitiveWork / samples)
        throw std::length_error("combat rollout exceeds primitive work limit");
    work.estimatedSampleWork = perSample * samples;

    std::vector<std::vector<long double>> cumulative(distributions.size());
    for (size_t i = 0; i < distributions.size(); ++i) {
        auto& cdf = cumulative[i];
        cdf.reserve(distributions[i].size());
        long double probability = 0;
        size_t lastPositive = 0;
        for (const auto& outcome : distributions[i]) {
            if (outcome.probability > 0) lastPositive = cdf.size();
            probability = std::min(1.0L, probability + outcome.probability / totals[i]);
            cdf.push_back(probability);
        }
        std::fill(cdf.begin() + lastPositive, cdf.end(), 1.0L);
    }
    Result result = {{}, work};
    result.samples.reserve(samples);
    for (size_t sample = 0; sample < samples; ++sample) {
        Sample terminal = {{}, actors[playerIndex].life256 == 0 ? 0 : horizonFrame};
        terminal.life256.reserve(actors.size());
        for (const auto& actor : actors) terminal.life256.push_back(actor.life256);
        if (terminal.life256[playerIndex] != 0) {
            for (size_t i = 0; i < events.size(); ++i) {
                const auto& event = events[i];
                ++result.work.eventVisits;
                if (event.source != Environment && terminal.life256[event.source] == 0 &&
                    !event.survivesSourceDeath) continue;
                const auto& cdf = cumulative[event.distributionIndex];
                const size_t selected = static_cast<size_t>(std::upper_bound(cdf.begin(), cdf.end(),
                    static_cast<long double>(Draw(seed, sample, event.key))) - cdf.begin());
                for (const auto& effect : distributions[event.distributionIndex][selected].effects) {
                    if (terminal.life256[effect.victim] == 0) continue;
                    ++result.work.effectApplications;
                    const int64_t maximum = actors[effect.victim].maxLife256;
                    const int64_t healed = std::min(maximum,
                        int64_t(terminal.life256[effect.victim]) + effect.healingBeforeLoss256);
                    const int64_t after = std::min(maximum, healed - effect.loss256);
                    terminal.life256[effect.victim] = after < 256 ? 0 : static_cast<int32_t>(after);
                }
                if (terminal.life256[playerIndex] == 0) {
                    terminal.terminalFrame = event.frame;
                    break;
                }
            }
        }
        result.samples.push_back(std::move(terminal));
    }
    return result;
}

}
