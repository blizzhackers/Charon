#include "headers/melee_geometry.h"
#include <algorithm>
#include <limits>
#include <stdexcept>

namespace MeleeGeometry {
namespace {

// Immutable int[64] at 0x6EB180; indexed dx + 8*dy by 0x641628..0x64162B.
constexpr int32_t ShortDistance[8][8] = {
    {-1,-1,-1, 0, 2, 4, 6, 8},
    {-1,-1, 0, 1, 2, 4, 6, 8},
    {-1, 0, 0, 2, 3, 5, 7, 8},
    { 0, 1, 2, 2, 4, 5, 7, 8},
    { 2, 2, 3, 4, 5, 6, 7, 9},
    { 4, 4, 5, 5, 6, 7, 8, 9},
    { 6, 6, 7, 7, 7, 8,10,10},
    { 8, 8, 8, 8, 9, 9,10,11},
};

void ValidateSize(int32_t size) {
    if (size < 0 || size > 127) throw std::invalid_argument("melee geometry: sizeX must be 0..127");
}

int64_t Delta(int32_t a, int32_t b) {
    const int64_t delta = int64_t(a)-int64_t(b);
    return delta < 0 ? -delta : delta;
}

}

int32_t Distance(Body attacker, Body target) {
    ValidateSize(attacker.sizeX);
    ValidateSize(target.sizeX);
    const int64_t dx = Delta(attacker.x,target.x), dy = Delta(attacker.y,target.y);
    if (dx < 8 && dy < 8 && attacker.sizeX < 4 && target.sizeX < 4) {
        int32_t distance = ShortDistance[size_t(dy)][size_t(dx)];
        if (distance < 0) return 0;
        if (attacker.sizeX == 3 || target.sizeX == 3) --distance;
        distance = (std::max)(int32_t(0),distance);
        if (attacker.sizeX <= 1 || target.sizeX <= 1) ++distance;
        return distance;
    }
    // 0x641666..0x6416C6: subtract half-sizes, then 2*larger + smaller.
    const int64_t halfSizes = int64_t(attacker.sizeX/2)+int64_t(target.sizeX/2);
    const int64_t x = (std::max)(int64_t(0),dx-halfSizes);
    const int64_t y = (std::max)(int64_t(0),dy-halfSizes);
    const int64_t distance = 2*(std::max)(x,y)+(std::min)(x,y);
    if (distance > (std::numeric_limits<int32_t>::max)())
        throw std::overflow_error("melee geometry: distance exceeds int32");
    return int32_t(distance);
}

bool BasicGeometryInRange(Body attacker, Body target, int32_t resolvedRange, int32_t extension) {
    if (resolvedRange < 0 || resolvedRange > 254 || extension < 0 || extension > 3)
        throw std::invalid_argument("melee geometry: resolved range must be 0..254 and extension 0..3");
    const int32_t distance = Distance(attacker,target);
    return distance <= 0 || int64_t(distance) <= int64_t(resolvedRange)+1+int64_t(extension);
}

}
