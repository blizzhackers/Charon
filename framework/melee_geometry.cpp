#include "headers/melee_geometry.h"
#include <algorithm>
#include <cmath>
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

namespace {
constexpr double fps = 25;
struct Windups {
    bool exposed[MaxStrikes]{};
    int end = 0;
    double holding = 0;
};

Windups Capture(double x, double y, int sizeX, double speed, const Strike* strikes, int count) {
    constexpr int horizon = 16; // frames, one ordinary cast and the dispatch margin
    if (!(x >= 0 && x < 65536 && y >= 0 && y < 65536 && speed > 0 && speed <= 100)
        || count < 0 || count > MaxStrikes || (count && !strikes))
        throw std::invalid_argument("melee steps: invalid start, pace or strike count");
    ValidateSize(sizeX);
    const Body start{int(x), int(y), sizeX};
    Windups w;
    for (int i = 0; i < count; ++i) {
        const auto& s = strikes[i];
        if (s.frames < 1 || s.frames > horizon || !(s.seconds >= 0 && s.seconds <= 3600)
            || s.attacker.x < 0 || s.attacker.x > 65535 || s.attacker.y < 0 || s.attacker.y > 65535)
            throw std::invalid_argument("melee steps: invalid strike");
        w.exposed[i] = BasicGeometryInRange(s.attacker, start, s.range, 3);
        if (w.exposed[i]) {
            w.holding += s.seconds;
            w.end = (std::max)(w.end, s.frames);
        }
    }
    return w;
}

Exposure Along(const Windups& w, double x, double y, int sizeX, double speed,
    const Strike* strikes, int count, double dx, double dy, double length) {
    const auto position = [&](int ticks) {
        const double f = length > 0 ? (std::min)(1.0, ticks * speed / (fps * length)) : 0.0;
        return Body{int(x + f*dx), int(y + f*dy), sizeX};
    };
    Exposure result{w.holding, 0, false};
    for (int i = 0; i < count; ++i) {
        const auto& s = strikes[i];
        // Charge a strike once if either immediate or one-frame-late
        // movement leaves the player inside its reach at the marker.
        if (BasicGeometryInRange(s.attacker, position(s.frames-1), s.range, 3)
            || BasicGeometryInRange(s.attacker, position(s.frames), s.range, 3)) {
            result.introduced |= !w.exposed[i];
            result.moving += s.seconds;
        }
    }
    return result;
}
}

Exposure CompareLeg(double x, double y, int sizeX, double speed, const Strike* strikes, int count, int tx, int ty) {
    if (tx < 0 || ty < 0 || tx > 65535 || ty > 65535)
        throw std::invalid_argument("melee leg: invalid destination");
    const auto w = Capture(x, y, sizeX, speed, strikes, count);
    const double dx = tx+.5-x, dy = ty+.5-y;
    return Along(w, x, y, sizeX, speed, strikes, count, dx, dy, std::sqrt(dx*dx + dy*dy));
}

StepOptions Evade(double x, double y, int sizeX, double speed, const Strike* strikes, int count) {
    constexpr int radius = 8; // local destinations, at most 289 probes
    const auto w = Capture(x, y, sizeX, speed, strikes, count);
    const Body start{int(x), int(y), sizeX};
    StepOptions result{};
    result.holding = w.holding;
    if (!w.holding || w.end < 2) return result;

    Step options[(2*radius+1)*(2*radius+1)];
    int n = 0;
    for (int ty = start.y-radius; ty <= start.y+radius; ++ty) {
        for (int tx = start.x-radius; tx <= start.x+radius; ++tx) {
            if (tx < 0 || ty < 0 || tx > 65535 || ty > 65535 || (tx == start.x && ty == start.y)) continue;
            const double dx = tx+.5-x, dy = ty+.5-y;
            const double length = std::sqrt(dx*dx + dy*dy);
            if (length > speed * w.end / fps) continue;
            const int frames = int(std::ceil(length * fps / speed));
            const auto leg = Along(w, x, y, sizeX, speed, strikes, count, dx, dy, length);
            if (leg.introduced) continue;
            const double loss = leg.moving;
            const double gain = result.holding - loss - frames / fps;
            if (gain > 0) options[n++] = {tx, ty, frames, loss, gain};
        }
    }
    const auto earlier = [](const Step& a, const Step& b) {
        if (a.gain != b.gain) return a.gain > b.gain;
        if (a.frames != b.frames) return a.frames < b.frames;
        return a.y != b.y ? a.y < b.y : a.x < b.x;
    };
    result.count = (std::min)(MaxSteps, n);
    std::partial_sort_copy(options, options+n, result.steps, result.steps+result.count, earlier);
    return result;
}

}
