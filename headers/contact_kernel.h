// Internal exact contact-kernel spans, built from row-major admitted offsets.
#pragma once
#include <vector>

namespace Pathing { namespace Detail {
struct ContactSpan { int dy, dxMin, dxMax; };

inline void AdmitContactOffset(std::vector<ContactSpan>& spans, int dx, int dy) {
    if (!spans.empty() && spans.back().dy == dy && spans.back().dxMax == dx-1)
        spans.back().dxMax = dx;
    else spans.push_back({dy,dx,dx}); // A hole never joins two spans.
}
} }
