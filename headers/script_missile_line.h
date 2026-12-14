#pragma once
#include "headers/pathfinding.h"
#include <cstdlib>

namespace ScriptMap {

template<class Blocked>
bool MissileLine(Pathing::Point a, Pathing::Point b, const Blocked& blocked) {
    int x = a.x, y = a.y;
    const int dx = std::abs(b.x - a.x), dy = std::abs(b.y - a.y);
    const int sx = b.x > a.x ? 1 : -1, sy = b.y > a.y ? 1 : -1;
    int error = dx - dy;
    for (int steps = 0; (x != b.x || y != b.y) && steps < 256; ++steps) {
        const int e2 = 2 * error;
        if (e2 > -dy) {
            error -= dy;
            x += sx;
        }
        if (e2 < dx) {
            error += dx;
            y += sy;
        }
        if (x == b.x && y == b.y) break;
        if (blocked(x,y)) return false;
    }
    return true;
}

// One stable room seed and missile mask for a synchronous search.
class MissileCellCache {
    const int left, top, side;
    std::vector<int8_t> cells;
public:
    MissileCellCache(Pathing::Point center, int radius)
        : left(center.x-radius), top(center.y-radius), side(2*radius+1), cells(size_t(side)*side,-1) {}

    template<class Blocked>
    bool BlockedAt(int x, int y, const Blocked& blocked) {
        if (x < left || y < top || x >= left+side || y >= top+side) return blocked(x,y);
        auto& cell = cells[size_t(y-top)*side + size_t(x-left)];
        if (cell < 0) cell = blocked(x,y) ? 1 : 0;
        return cell != 0;
    }
};

}
