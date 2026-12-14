#pragma once

#include <algorithm>
#include <cstdint>
#include <cstdlib>

namespace Game::PathKinematics {

struct Direction { int16_t minor, major; };

// 0x64FCDD..0x64FD16 indexes {minor,major,facing} dword triples at 0x6EB7E0.
// Only the movement components are needed. 0x6485F0 writes facing separately.
inline constexpr Direction Directions[128] = {
    {0,4096}, {32,4095}, {64,4095}, {96,4094}, {128,4093}, {161,4092}, {193,4091}, {225,4089},
    {257,4087}, {289,4085}, {321,4083}, {353,4080}, {385,4077}, {417,4074}, {448,4071}, {480,4067},
    {511,4063}, {543,4059}, {574,4055}, {606,4050}, {637,4046}, {668,4041}, {699,4035}, {729,4030},
    {760,4024}, {791,4018}, {821,4012}, {851,4006}, {881,3999}, {911,3993}, {941,3986}, {971,3979},
    {1000,3971}, {1030,3964}, {1059,3956}, {1088,3948}, {1117,3940}, {1145,3932}, {1174,3924}, {1202,3915},
    {1230,3906}, {1258,3897}, {1286,3888}, {1313,3879}, {1340,3870}, {1368,3860}, {1394,3851}, {1421,3841},
    {1448,3831}, {1474,3821}, {1500,3811}, {1526,3800}, {1552,3790}, {1577,3780}, {1602,3769}, {1627,3758},
    {1652,3747}, {1677,3736}, {1701,3725}, {1725,3714}, {1749,3703}, {1773,3692}, {1796,3680}, {1820,3669},
    {1843,3657}, {1866,3646}, {1888,3634}, {1911,3622}, {1933,3610}, {1955,3599}, {1977,3587}, {1998,3575},
    {2020,3563}, {2041,3551}, {2062,3539}, {2082,3526}, {2103,3514}, {2123,3502}, {2143,3490}, {2163,3478},
    {2183,3465}, {2202,3453}, {2221,3441}, {2240,3428}, {2259,3416}, {2278,3403}, {2296,3391}, {2314,3379},
    {2332,3366}, {2350,3354}, {2368,3341}, {2385,3329}, {2402,3317}, {2419,3304}, {2436,3292}, {2453,3279},
    {2469,3267}, {2486,3255}, {2502,3242}, {2518,3230}, {2533,3218}, {2549,3205}, {2564,3193}, {2580,3181},
    {2595,3169}, {2609,3156}, {2624,3144}, {2639,3132}, {2653,3120}, {2667,3108}, {2681,3096}, {2695,3084},
    {2709,3072}, {2722,3060}, {2736,3048}, {2749,3036}, {2762,3024}, {2775,3012}, {2788,3000}, {2800,2988},
    {2813,2977}, {2825,2965}, {2837,2953}, {2849,2942}, {2861,2930}, {2873,2919}, {2884,2907}, {2896,2896},
};

inline uint32_t Center(uint16_t cell) { return (uint32_t(cell) << 16) + 0x8000; }

inline bool NextDirection(int64_t dx, int64_t dy, int32_t& x, int32_t& y) {
    const int64_t ax = std::abs(dx), ay = std::abs(dy);
    const int64_t major = (std::max)(ax, ay), numerator = (std::min)(ax, ay)*127;
    // 0x64FCB1/0x64FCD3/0x64FCD7 use a signed compare, IMUL and IDIV.
    if (major > INT32_MAX || numerator > INT32_MAX) return false;
    const Direction d = Directions[major ? numerator/major : 0];
    x = (dx < 0 ? -1 : 1)*(ax > ay ? d.major : d.minor);
    y = (dy < 0 ? -1 : 1)*(ax > ay ? d.minor : d.major);
    return true;
}

inline int32_t ComponentStep(int32_t direction, int32_t q) {
    const int32_t product = direction*q;
    // 0x650336..0x650345 SAR floors the negative components too.
    return product/4096 - (product%4096 < 0);
}

inline bool ValidDirection(int32_t x, int32_t y) {
    return x >= -4096 && x <= 4096 && y >= -4096 && y <= 4096 &&
        x*x + y*y <= 4096*4096 && (x != 0 || y != 0);
}

// 0x6502D3..0x650339, for positive captured velocity and zero acceleration.
inline bool ScaledVelocity(int32_t velocity, int32_t rawScale, int32_t& q) {
    const int32_t scale = rawScale > 0 ? rawScale : 1024;
    const int64_t product = int64_t(velocity)*scale;
    if (product > INT32_MAX || product/64 > INT32_MAX/4096) return false;
    q = int32_t(product/64);
    return true;
}

struct Cursor {
    uint32_t x, y;
    int32_t directionX, directionY;
    int consumed;
};

enum class AdvanceResult { Active, Ended, ArithmeticLimit };

// One shared 0x650840 advance for an active, non-type-4 path with an
// owned waypoint suffix. The caller supplies the branch and guarantees
// collision/room acceptance for this scenario. No motion is carried into
// the next segment after a snap.
template<class Point>
AdvanceResult AdvanceClear(Cursor& cursor, const Point* points, int remaining, int32_t q) {
    auto& [x,y,directionX,directionY,consumed] = cursor;
    const int32_t stepX = ComponentStep(directionX,q), stepY = ComponentStep(directionY,q);
    const int step = (std::max)(std::abs(stepX),std::abs(stepY));
    if (!step) {
        // 0x6508A3 goes straight to 0x6507B0 without consuming a waypoint.
        x = Center(uint16_t(x >> 16));
        y = Center(uint16_t(y >> 16));
        directionX = directionY = 0;
        return AdvanceResult::Ended;
    }

    const uint32_t targetX = Center(points[consumed].x), targetY = Center(points[consumed].y);
    const int64_t dx = int64_t(targetX)-x, dy = int64_t(targetY)-y;
    if (std::abs(dx) > INT32_MAX || std::abs(dy) > INT32_MAX) return AdvanceResult::ArithmeticLimit;
    // 0x65011D/0x650122 compare both deltas to the largest step component.
    if (std::abs(dx) <= step && std::abs(dy) <= step) {
        x = targetX;
        y = targetY;
        ++consumed; // 0x650792
    } else {
        const int64_t nextX = int64_t(x)+stepX, nextY = int64_t(y)+stepY;
        if (nextX < 0 || nextX > UINT32_MAX || nextY < 0 || nextY > UINT32_MAX)
            return AdvanceResult::ArithmeticLimit;
        x = uint32_t(nextX);
        y = uint32_t(nextY);
    }

    // 0x6508E6 calls 0x64FE40 after every accepted advance. It skips
    // already centered waypoints and recalculates direction even mid-leg.
    while (consumed < remaining && x == Center(points[consumed].x) && y == Center(points[consumed].y)) ++consumed;
    if (consumed == remaining) {
        directionX = directionY = 0; // No next-direction evidence for an ended route.
        return AdvanceResult::Ended;
    }
    if (!NextDirection(int64_t(Center(points[consumed].x))-x,int64_t(Center(points[consumed].y))-y,directionX,directionY))
        return AdvanceResult::ArithmeticLimit;
    return AdvanceResult::Active;
}

} // namespace Game::PathKinematics
