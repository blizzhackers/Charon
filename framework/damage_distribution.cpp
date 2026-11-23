#include "headers/damage_distribution.h"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <limits>
#include <map>
#include <stdexcept>
#include <type_traits>
#include <utility>

namespace DamageDistribution {
namespace {

constexpr long double ProbabilityTolerance = 1e-12L;
constexpr double NativeAliveOffset = 255 / 256.0;
constexpr size_t KernelQuantum = 64;
constexpr size_t StateQuantum = 128;

size_t DamageBins(long double damage, double width, size_t cap, bool roundUp) {
    const long double ratio = damage / width;
    if (ratio >= cap) return cap;
    if (roundUp && damage > 0 && ratio == 0) return 1;
    return static_cast<size_t>(roundUp ? std::ceil(ratio) : std::floor(ratio));
}

void Advance(std::vector<long double>& mass, std::vector<long double>& next,
    const Event& event, double width, long double total, bool roundUp) {
    std::fill(next.begin(), next.end(), 0.0L);
    const size_t cap = mass.size() - 1;
    next[cap] = mass[cap];
    for (const Outcome& outcome : event.outcomes) {
        const size_t bins = DamageBins(outcome.damage, width, cap, roundUp);
        const long double probability = outcome.probability / total;
        for (size_t state = 0; state < cap; ++state) {
            const size_t destination = bins >= cap - state ? cap : state + bins;
            next[destination] += mass[state] * probability;
        }
    }
    mass.swap(next);
}

long double GridLife(size_t state, double width, double maxLife) {
    return std::min(static_cast<long double>(state) * width,
        static_cast<long double>(maxLife));
}

void AdvanceLife(std::vector<long double>& mass, std::vector<long double>& next,
    const LifeEvent& event, double width, double maxLife, long double total, bool roundUp) {
    std::fill(next.begin(), next.end(), 0.0L);
    const size_t cap = mass.size() - 1;
    next[0] = mass[0];
    for (size_t state = 1; state <= cap; ++state) {
        if (mass[state] == 0) continue;
        const long double hp = GridLife(state, width, maxLife);
        for (const LifeOutcome& outcome : event.outcomes) {
            const long double healed = outcome.healingBeforeLoss >= maxLife - hp ?
                maxLife : hp + outcome.healingBeforeLoss;
            // Compare before subtraction so extreme finite losses cannot overflow.
            const long double after = outcome.loss >= healed ? 0 :
                outcome.loss <= healed - maxLife ? maxLife : healed - outcome.loss;
            const size_t destination = DamageBins(after, width, cap, roundUp);
            next[destination] += mass[state] * (outcome.probability / total);
        }
    }
    mass.swap(next);
}

bool FixedLife(double value, int32_t& fixed) {
    const double scaled = value * 256;
    if (!std::isfinite(scaled) || scaled < std::numeric_limits<int32_t>::min() ||
        scaled > std::numeric_limits<int32_t>::max() || std::trunc(scaled) != scaled)
        return false;
    fixed = static_cast<int32_t>(scaled);
    return true;
}

void ValidateNativeMaximum(int32_t maximum) {
    if (maximum < 256 || maximum >= 32768 * 256)
        throw std::invalid_argument("maximum life exceeds native packet limits");
}

void ValidateReport(int32_t report, int32_t maximum) {
    if (report < 1 || report > 32767 || int64_t(report) * 256 > maximum)
        throw std::invalid_argument("reported life exceeds native packet limits");
}

void ValidateNativeOutcomes(const std::vector<LifeOutcome>& outcomes) {
    for (const auto& outcome : outcomes) {
        int32_t loss, healing;
        if (!FixedLife(outcome.loss, loss) || !FixedLife(outcome.healingBeforeLoss, healing))
            throw std::invalid_argument("reported-life events require native int32 fixed-256 values");
    }
}

long double LifeTotal(const std::vector<LifeOutcome>& outcomes) {
    if (outcomes.empty()) throw std::invalid_argument("event must have outcomes");
    long double total = 0;
    for (const auto& outcome : outcomes) {
        if (!std::isfinite(outcome.loss) || !std::isfinite(outcome.probability) ||
            outcome.probability < 0 || !std::isfinite(outcome.healingBeforeLoss) ||
            outcome.healingBeforeLoss < 0)
            throw std::invalid_argument("loss must be finite; probability and preceding healing finite and nonnegative");
        total += outcome.probability;
    }
    if (!std::isfinite(total) || std::abs(total - 1.0L) > ProbabilityTolerance)
        throw std::invalid_argument("event probabilities must sum to one");
    return total;
}

size_t LifeCap(double maximum, double width, size_t maxStateCount) {
    if (!std::isfinite(width) || width <= 0)
        throw std::invalid_argument("bin width must be finite and positive");
    const long double bins = std::max(1.0L, std::ceil(static_cast<long double>(maximum) / width));
    const size_t limit = std::min(maxStateCount, std::vector<long double>().max_size());
    if (!std::isfinite(bins) || bins >= static_cast<long double>(limit))
        throw std::length_error("life distribution exceeds state limit");
    return static_cast<size_t>(bins);
}

int64_t DivideBins(int64_t value, int64_t width, bool roundUp) {
    const int64_t quotient = value / width, remainder = value % width;
    return quotient + (roundUp ? (remainder > 0 ? 1 : 0) : (remainder < 0 ? -1 : 0));
}

struct LifeKernelOutcome {
    int64_t shift, cap;
    long double probability;
};
using LifeKernel = std::vector<LifeKernelOutcome>;
using KernelMass = std::map<std::pair<int64_t, int64_t>, long double>;

bool CompileLifeKernels(const std::vector<LifeOutcome>& outcomes, int32_t maximum, int32_t width,
    long double total, LifeKernel& lower, LifeKernel& upper, WorkDeadline::Token deadline = {}) {
    KernelMass mass[2];
    size_t visited = 0;
    for (const LifeOutcome& outcome : outcomes) {
        if (deadline.expired && visited++ % KernelQuantum == 0) deadline.Check();
        int32_t loss, healing;
        if (!FixedLife(outcome.loss, loss) || !FixedLife(outcome.healingBeforeLoss, healing))
            return false;
        if (outcome.probability == 0) continue;
        const int64_t ceiling = std::clamp(int64_t(maximum) - loss, int64_t(0), int64_t(maximum));
        const int64_t delta = int64_t(healing) - loss;
        for (size_t bound = 0; bound < 2; ++bound) {
            const bool roundUp = bound != 0;
            mass[bound][{DivideBins(delta, width, roundUp), DivideBins(ceiling, width, roundUp)}]
                += outcome.probability / total;
        }
    }
    LifeKernel* kernels[] = {&lower, &upper};
    for (size_t bound = 0; bound < 2; ++bound) {
        kernels[bound]->clear();
        kernels[bound]->reserve(mass[bound].size());
        visited = 0;
        for (const auto& outcome : mass[bound]) {
            if (deadline.expired && visited++ % KernelQuantum == 0) deadline.Check();
            kernels[bound]->push_back({outcome.first.first, outcome.first.second, outcome.second});
        }
    }
    return true;
}

template<bool Timed = false>
void AdvanceLifeKernel(std::vector<long double>& mass, std::vector<long double>& next,
    const LifeKernel& kernel, WorkDeadline::Token deadline = {}) {
    if constexpr (Timed) {
        for (size_t first = 0; first < next.size(); first += StateQuantum) {
            deadline.Check();
            std::fill_n(next.begin() + first, std::min(StateQuantum, next.size() - first), 0.0L);
        }
    } else {
        std::fill(next.begin(), next.end(), 0.0L);
    }
    const size_t top = mass.size() - 1;
    next[0] = mass[0];
    // For interior HP, f(hp)=max(0,min(clamp(M-loss,0,M),hp+healing-loss)).
    // Power-of-two fixed-point bins make this integer shift/cap exact before rounding.
    [[maybe_unused]] size_t visited = 0;
    for (const auto& outcome : kernel) {
        for (size_t state = 1; state < top; ++state) {
            if constexpr (Timed) if (visited++ % StateQuantum == 0) deadline.Check();
            if (mass[state] == 0) continue;
            const int64_t destination = std::min(outcome.cap,
                std::max(int64_t(0), int64_t(state) + outcome.shift));
            next[static_cast<size_t>(destination)] += mass[state] * outcome.probability;
        }
        // The top grid index holds physically clipped maxLife, not top*binWidth.
        if constexpr (Timed) if (visited++ % StateQuantum == 0) deadline.Check();
        next[static_cast<size_t>(outcome.cap)] += mass[top] * outcome.probability;
    }
    mass.swap(next);
}

template<bool Timed>
double ExpectedLife(const std::vector<long double>& mass, double width, double maxLife,
    double aliveOffset, WorkDeadline::Token deadline) {
    long double expected = 0;
    for (size_t state = 1; state < mass.size(); ++state) {
        if constexpr (Timed) if ((state - 1) % StateQuantum == 0) deadline.Check();
        expected += mass[state] * (GridLife(state, width, maxLife) + aliveOffset);
    }
    return static_cast<double>(std::clamp(expected, 0.0L,
        static_cast<long double>(maxLife) + aliveOffset));
}

}

Result Evaluate(const std::vector<Event>& events, double life, double binWidth,
    size_t maxStateCount) {
    if (!std::isfinite(life) || life <= 0 || !std::isfinite(binWidth) || binWidth <= 0)
        throw std::invalid_argument("life and bin width must be finite and positive");
    const long double bins = std::max(1.0L, std::ceil(static_cast<long double>(life) / binWidth));
    const size_t limit = std::min(maxStateCount, std::vector<long double>().max_size());
    if (!std::isfinite(bins) || bins >= static_cast<long double>(limit))
        throw std::length_error("damage distribution exceeds state limit");
    const size_t cap = static_cast<size_t>(bins);

    std::vector<long double> totals;
    totals.reserve(events.size());
    long double expected = 0;
    double previousTime = 0;
    for (const Event& event : events) {
        if (!std::isfinite(event.seconds) || event.seconds < previousTime)
            throw std::invalid_argument("event times must be finite, nonnegative and ordered");
        previousTime = event.seconds;
        if (event.outcomes.empty())
            throw std::invalid_argument("event must have outcomes");
        long double total = 0;
        for (const Outcome& outcome : event.outcomes) {
            if (!std::isfinite(outcome.damage) || outcome.damage < 0 ||
                !std::isfinite(outcome.probability) || outcome.probability < 0)
                throw std::invalid_argument("damage and probability must be finite and nonnegative");
            total += outcome.probability;
        }
        if (!std::isfinite(total) || std::abs(total - 1.0L) > ProbabilityTolerance)
            throw std::invalid_argument("event probabilities must sum to one");
        totals.push_back(total);
        for (const Outcome& outcome : event.outcomes)
            expected += static_cast<long double>(outcome.damage) * (outcome.probability / total);
    }
    if (!std::isfinite(expected) || expected > std::numeric_limits<double>::max())
        throw std::overflow_error("expected damage is not representable");

    std::vector<long double> lower(cap + 1, 0.0L), upper(cap + 1, 0.0L), next(cap + 1);
    lower[0] = upper[0] = 1;
    Result result = {{}, static_cast<double>(expected)};
    result.death.reserve(events.size());
    for (size_t i = 0; i < events.size(); ++i) {
        Advance(lower, next, events[i], binWidth, totals[i], false);
        Advance(upper, next, events[i], binWidth, totals[i], true);
        result.death.push_back({events[i].seconds,
            static_cast<double>(std::clamp(lower[cap], 0.0L, 1.0L)),
            static_cast<double>(std::clamp(upper[cap], 0.0L, 1.0L))});
    }
    return result;
}

namespace {

template<bool Timed = false, class AdvanceEvent>
LifeResult RunLifeRange(size_t eventCount, double lowerInitial, double upperInitial,
    double maxLife, double binWidth, size_t cap, double aliveOffset, AdvanceEvent advance,
    WorkDeadline::Token deadline = {}) {
    if constexpr (Timed) deadline.Check();
    std::vector<long double> lower(cap + 1, 0.0L);
    if constexpr (Timed) deadline.Check();
    std::vector<long double> upper(cap + 1, 0.0L);
    if constexpr (Timed) deadline.Check();
    std::vector<long double> next(cap + 1);
    lower[DamageBins(lowerInitial, binWidth, cap, false)] = 1;
    upper[DamageBins(upperInitial, binWidth, cap, true)] = 1;
    LifeResult result = {{}, 0, 0};
    result.death.reserve(eventCount);
    for (size_t i = 0; i < eventCount; ++i) {
        const double seconds = advance(i, lower, upper, next);
        result.death.push_back({seconds,
            static_cast<double>(std::clamp(upper[0], 0.0L, 1.0L)),
            static_cast<double>(std::clamp(lower[0], 0.0L, 1.0L))});
    }
    result.expectedRemainingLifeLower = ExpectedLife<Timed>(lower, binWidth, maxLife, aliveOffset, deadline);
    result.expectedRemainingLifeUpper = ExpectedLife<Timed>(upper, binWidth, maxLife, aliveOffset, deadline);
    if constexpr (Timed) deadline.Check();
    return result;
}

LifeResult EvaluateLifeRange(const std::vector<LifeEvent>& events, double lowerInitial,
    double upperInitial, double maxLife, double binWidth, size_t maxStateCount,
    double aliveOffset) {
    if (!std::isfinite(lowerInitial) || lowerInitial <= 0 || !std::isfinite(upperInitial) ||
        upperInitial < lowerInitial || !std::isfinite(maxLife) || maxLife < upperInitial ||
        !std::isfinite(binWidth) || binWidth <= 0)
        throw std::invalid_argument("life limits and bin width must be finite and positive");
    const size_t cap = LifeCap(maxLife, binWidth, maxStateCount);
    std::vector<long double> totals;
    totals.reserve(events.size());
    double previousTime = 0;
    for (const LifeEvent& event : events) {
        if (!std::isfinite(event.seconds) || event.seconds < previousTime)
            throw std::invalid_argument("event times must be finite, nonnegative and ordered");
        previousTime = event.seconds;
        totals.push_back(LifeTotal(event.outcomes));
    }

    int32_t fixedMaximum = 0, fixedWidth = 0;
    const bool fixedGrid = FixedLife(maxLife, fixedMaximum) && FixedLife(binWidth, fixedWidth) &&
        fixedWidth > 0 && (fixedWidth & (fixedWidth - 1)) == 0;
    LifeKernel lowerKernel, upperKernel;
    return RunLifeRange(events.size(), lowerInitial, upperInitial, maxLife, binWidth, cap, aliveOffset,
        [&](size_t i, std::vector<long double>& lower, std::vector<long double>& upper,
            std::vector<long double>& next) {
        if (fixedGrid && CompileLifeKernels(events[i].outcomes, fixedMaximum, fixedWidth,
            totals[i], lowerKernel, upperKernel)) {
            AdvanceLifeKernel(lower, next, lowerKernel);
            AdvanceLifeKernel(upper, next, upperKernel);
        } else {
            AdvanceLife(lower, next, events[i], binWidth, maxLife, totals[i], false);
            AdvanceLife(upper, next, events[i], binWidth, maxLife, totals[i], true);
        }
        return events[i].seconds;
    });
}

}

LifeResult EvaluateLife(const std::vector<LifeEvent>& events, double initialLife,
    double maxLife, double binWidth, size_t maxStateCount) {
    return EvaluateLifeRange(events, initialLife, initialLife, maxLife, binWidth, maxStateCount, 0);
}

LifeResult EvaluateReportedLife(const std::vector<LifeEvent>& events, int32_t reportedLife,
    int32_t maxLife256, double binWidth, size_t maxStateCount) {
    ValidateNativeMaximum(maxLife256);
    ValidateReport(reportedLife, maxLife256);
    for (const LifeEvent& event : events) ValidateNativeOutcomes(event.outcomes);
    const double maxX = maxLife256 / 256.0 - NativeAliveOffset;
    return EvaluateLifeRange(events, reportedLife - NativeAliveOffset, std::min(double(reportedLife), maxX),
        maxX, binWidth, maxStateCount, NativeAliveOffset);
}

struct ReportedLifeModel::Impl {
    struct Distribution { LifeKernel lower, upper; };
    int32_t maxLife256;
    double maxX, width;
    size_t cap;
    std::vector<Distribution> distributions;
};

ReportedLifeModel::ReportedLifeModel(const std::vector<std::vector<LifeOutcome>>& distributions,
    int32_t maxLife256, double binWidth, size_t maxStateCount, WorkDeadline::Token deadline) {
    ValidateNativeMaximum(maxLife256);
    int32_t width;
    if (!FixedLife(binWidth, width) || width <= 0 || (width & (width - 1)) != 0)
        throw std::invalid_argument("reported-life model requires power-of-two native fixed bins");
    const double maxX = maxLife256 / 256.0 - NativeAliveOffset;
    const size_t cap = LifeCap(maxX, binWidth, maxStateCount);
    std::vector<long double> totals;
    if (deadline.expired) {
        // Keep errors anywhere in the bank visible before cancellation.
        totals.reserve(distributions.size());
        for (const auto& outcomes : distributions) {
            ValidateNativeOutcomes(outcomes);
            totals.push_back(LifeTotal(outcomes));
        }
        deadline.Check();
    }
    auto model = std::make_shared<Impl>();
    model->maxLife256 = maxLife256;
    model->maxX = maxX;
    model->width = binWidth;
    model->cap = cap;
    model->distributions.reserve(distributions.size());
    for (size_t i = 0; i < distributions.size(); ++i) {
        const auto& outcomes = distributions[i];
        long double total;
        if (deadline.expired) {
            total = totals[i];
        } else {
            ValidateNativeOutcomes(outcomes);
            total = LifeTotal(outcomes);
        }
        Impl::Distribution compiled;
        if (!CompileLifeKernels(outcomes, maxLife256 - 255, width, total, compiled.lower, compiled.upper, deadline))
            throw std::invalid_argument("reported-life model requires native fixed outcomes");
        model->distributions.push_back(std::move(compiled));
    }
    deadline.Check();
    model_ = std::move(model);
}

LifeResult ReportedLifeModel::Evaluate(const std::vector<ReportedLifeEvent>& events, int32_t reportedLife) const {
    ValidateReport(reportedLife, model_->maxLife256);
    return EvaluateRange(events, reportedLife - NativeAliveOffset, std::min(double(reportedLife), model_->maxX));
}

LifeResult ReportedLifeModel::EvaluateExact(const std::vector<ReportedLifeEvent>& events,
    int32_t initialLife256, WorkDeadline::Token deadline) const {
    if (initialLife256 < 256 || initialLife256 > model_->maxLife256)
        throw std::invalid_argument("initial fixed life is outside the live range");
    const double initial = (initialLife256 - 255) / 256.0;
    return EvaluateRange(events, initial, initial, deadline);
}

LifeResult ReportedLifeModel::EvaluateRange(const std::vector<ReportedLifeEvent>& events,
    double lowerInitial, double upperInitial, WorkDeadline::Token deadline) const {
    double previousTime = 0;
    for (const auto& event : events) {
        if (!std::isfinite(event.seconds) || event.seconds < previousTime)
            throw std::invalid_argument("event times must be finite, nonnegative and ordered");
        if (event.distributionIndex >= model_->distributions.size())
            throw std::invalid_argument("event distribution index is out of range");
        previousTime = event.seconds;
    }
    const auto run = [&](auto timed) {
        constexpr bool Timed = decltype(timed)::value;
        return RunLifeRange<Timed>(events.size(), lowerInitial, upperInitial, model_->maxX, model_->width,
            model_->cap, NativeAliveOffset, [&](size_t i, std::vector<long double>& lower,
                std::vector<long double>& upper, std::vector<long double>& next) {
            const auto& distribution = model_->distributions[events[i].distributionIndex];
            AdvanceLifeKernel<decltype(timed)::value>(lower, next, distribution.lower, deadline);
            AdvanceLifeKernel<decltype(timed)::value>(upper, next, distribution.upper, deadline);
            return events[i].seconds;
        }, deadline);
    };
    return deadline.expired ? run(std::true_type{}) : run(std::false_type{});
}

}
