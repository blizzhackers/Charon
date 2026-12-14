#include "headers/cast_animation.h"
#include <cassert>
#include <climits>
#include <initializer_list>

#ifdef NDEBUG
#error Build this self-check with assertions enabled.
#endif

int main() {
    CastAnimation::Timing value = {};
    const int breakpoints[][2] = { {0,13}, {9,12}, {20,11}, {37,10},
        {63,9}, {105,8}, {200,7} };
    for (const auto& row : breakpoints) {
        assert(CastAnimation::Calculate(14, 256, row[0], value));
        assert(value.clientPasses == row[1] && value.cycle256 == 3584);
    }
    assert(CastAnimation::Calculate(14, 256, 9, value));
    assert(value.effectiveFcr == 8 && value.speed256 == 276);
    assert(CastAnimation::Calculate(144, 256, 100000, value));
    assert(value.speed256 == 448); // 175% cap, not an uncapped diminished rate.
    assert(CastAnimation::Calculate(144, 1000000, 0, value));
    assert(value.speed256 == 32767); // Native signed-short clamp.
    assert(!CastAnimation::Calculate(145, 256, 0, value));
    assert(!CastAnimation::Calculate(0, 256, 0, value));
    assert(!CastAnimation::Calculate(14, 0, 0, value));
    assert(!CastAnimation::Calculate(14, 256, -1, value));
    assert(!CastAnimation::Calculate(14, 256, INT_MAX, value));
    assert(!CastAnimation::Calculate(14, INT_MAX, 0, value));
    assert(!CastAnimation::Calculate(1, 256, 0, value)); // Unsupported speed >= cycle.
    assert(CastAnimation::Calculate(14, 256, INT_MAX / 120, value));
    assert(!CastAnimation::Calculate(14, 256, INT_MAX / 120 + 1, value));
    // Replay the client's pre/post advance completion checks, including slow rates.
    for (int frames : {2, 7, 14, 144}) for (int base : {1, 129, 256, 351}) {
        for (int fcr = 0; fcr <= 202; ++fcr) {
            if (!CastAnimation::Calculate(frames, base, fcr, value)) continue;
            int phase = 0, passes = 0;
            while (phase + value.speed256 < value.cycle256) {
                phase += value.speed256;
                ++passes;
                if (phase + value.speed256 >= value.cycle256) break;
            }
            assert(passes == value.clientPasses);
        }
    }
}
