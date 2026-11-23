#include "headers/charged_bolt.h"
#include <cmath>
#include <cstdint>
#include <stdexcept>

namespace ChargedBolt {
namespace {

struct Cell { int64_t x, y; };

Cell Floor(Position p) {
    const double x = std::floor(p.x), y = std::floor(p.y);
    if (!std::isfinite(x) || !std::isfinite(y) || x < INT32_MIN || x > INT32_MAX || y < INT32_MIN || y > INT32_MAX)
        throw std::invalid_argument("charged bolt coordinates must floor to int32");
    return { int64_t(x), int64_t(y) };
}

int Direction(int64_t dx, int64_t dy) {
    // bolts.direction / native 0x678C10, direction table 0x6F1518.
    static const int main[25] = {5,4,4,4,3,6,5,4,3,2,6,6,6,2,2,6,7,0,1,2,7,0,0,0,1};
    const int64_t ax = dx < 0 ? -dx : dx, ay = dy < 0 ? -dy : dy;
    bool clamped = false;
    if (ax >= 2 * ay) dy = dy < 0 ? -1 : dy % 2;
    else if (ay >= 2 * ax) {
        if (dx < 0) { dx = -1; clamped = true; }
        else dx %= 2;
    }
    if (!clamped) dx = dx < -1 ? -2 : dx > 1 ? 2 : dx;
    dy = dy < -1 ? -2 : dy > 1 ? 2 : dy;
    return main[5 * dx + dy + 12];
}

double Meets(Cell a, Cell b, Cell p) {
    const double dx = double(b.x - a.x), dy = double(b.y - a.y);
    const double fx = double(a.x - p.x), fy = double(a.y - p.y);
    const double aa = dx * dx + dy * dy;
    const double bb = 2 * (fx * dx + fy * dy), cc = fx * fx + fy * fy - Radius * Radius;
    if (cc <= 0) return 0;
    const double root = bb * bb - 4 * aa * cc;
    if (root < 0) return -1;
    const double t = (-bb - std::sqrt(root)) / (2 * aa);
    return t >= 0 && t <= 1 ? t : -1;
}

}

std::vector<Hit> TraceVolley(Position caster, const std::vector<Position>& targets, size_t count) {
    if (targets.empty() || targets.size() > MaxTargets || count > MaxBolts)
        throw std::invalid_argument("charged bolt count or target count outside bounds");
    const Cell origin = Floor(caster);
    std::vector<Cell> cells;
    cells.reserve(targets.size());
    for (Position target : targets) cells.push_back(Floor(target));
    const int main = Direction(cells[0].x - origin.x, cells[0].y - origin.y);
    static const int vec[8][2] = {{1,0},{1,1},{0,1},{-1,1},{-1,0},{-1,-1},{0,-1},{1,-1}};
    // SKILL_InitChargedBoltPath 0x5C9290: low=target x + bolt, high=666.
    // Preserve Lua's modulo-65536 treatment for signed target coordinates.
    const uint32_t seed = uint32_t((cells[0].x % 65536 + 65536) % 65536);
    std::vector<Hit> result(count);
    for (size_t bolt = 0; bolt < count; ++bolt) {
        uint32_t low = seed + uint32_t(bolt), high = 666;
        Cell a = origin;
        double travelled = 0;
        for (int step = 0; step < 4; ++step) { // ceil(Travel/2), as bolts.volley
            // DRLGPATH_BuildRandomizedPathPoints 0x67A240 / bolts.advance.
            const uint64_t next = uint64_t(low) * 0x6AC690C5u + high;
            low = uint32_t(next);
            high = uint32_t(next >> 32);
            const int index = low % 32;
            const int turn = index == 31 ? 1 : index % 3 - 1;
            const int direction = (main + turn + 8) % 8;
            const Cell b = {a.x + 2 * vec[direction][0], a.y + 2 * vec[direction][1]};
            const double length = std::hypot(double(b.x - a.x), double(b.y - a.y));
            double first = -1;
            int victim = -1;
            for (size_t i = 0; i < cells.size(); ++i) {
                const double t = Meets(a, b, cells[i]);
                if (t >= 0 && (first < 0 || t < first)) { first = t; victim = int(i); }
            }
            if (first >= 0 && travelled + first * length <= Travel) {
                result[bolt] = {victim, travelled + first * length};
                break;
            }
            travelled += length;
            if (travelled >= Travel) break;
            a = b;
        }
    }
    return result;
}

}
