#pragma once

#include <cstdint>
#include <limits>

namespace CastAnimation {

struct Timing {
    int effectiveFcr, speed256, cycle256, clientPasses;
};

// Ordinary player SC: UpdateAnimSpeed (0x623FCB..0x62401D), followed by
// the client completion checks before/after AdvanceAnimFrame (0x463487..503).
// Reject native signed-32-bit overflow rather than model wrapped inputs.
inline bool Calculate(int frames, int baseSpeed, int fcr, Timing& result) {
    const int maximum = (std::numeric_limits<int32_t>::max)();
    if (frames <= 0 || frames > 144 || baseSpeed <= 0 || fcr < 0 ||
        fcr > maximum / 120) return false;
    const int effective = (fcr * 120) / (fcr + 120);
    const int rate = effective + 100 > 175 ? 175 : effective + 100;
    if (baseSpeed > maximum / rate) return false;
    int speed = baseSpeed * rate / 100;
    if (speed > 32767) speed = 32767;
    const int cycle = frames * 256;
    if (speed <= 0 || speed >= cycle) return false;
    result = { effective, speed, cycle, (cycle + speed - 1) / speed - 1 };
    return true;
}

}
