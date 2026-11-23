#pragma once

#include <chrono>

namespace WorkDeadline {

struct Exhausted {};

// Deterministic budgets (Charon's -deterministic, for training): a computation is cut
// short only by its own work limits, never by the time it took, so the same game
// state gives the same result at any machine load. An explicit zero allowance still
// means none. Live play leaves this off and keeps its wall-clock guard.
inline bool IgnoreWallTime = false;

// Borrowed monotonic checkpoint. The caller owns context through the call.
struct Token {
    const void* context = nullptr;
    bool (*expired)(const void*) noexcept = nullptr;

    bool Expired() const noexcept { return expired && expired(context); }
    void Check() const { if (Expired()) throw Exhausted{}; }
};

template<class Clock = std::chrono::steady_clock>
struct WallBudget {
    typename Clock::time_point began;
    double maxMs; // negative means omitted

    Token Native() const noexcept {
        if (maxMs < 0 || (IgnoreWallTime && maxMs > 0)) return {};
        return {this, [](const void* context) noexcept {
            const auto& budget = *static_cast<const WallBudget*>(context);
            return budget.maxMs == 0 ||
                std::chrono::duration<double,std::milli>(Clock::now()-budget.began).count() >= budget.maxMs;
        }};
    }
};

}
