/**
 * Grid path finding for scripts. See headers/pathfinding.h.
 */
#include "headers/pathfinding.h"
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdlib>
#include <deque>
#include <limits>
#include <queue>
#include <stdexcept>
#include <utility>

namespace Pathing {

namespace {

const int StraightCost = 10, DiagonalCost = 14;
const int Directions[8][2] = { { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 }, { 1, 1 }, { 1, -1 }, { -1, 1 }, { -1, -1 } };

int64_t Octile(Point a, Point b) {
    const int64_t dx = std::abs(int64_t(a.x) - b.x), dy = std::abs(int64_t(a.y) - b.y);
    return StraightCost * (dx + dy) + (DiagonalCost - 2 * StraightCost) * std::min(dx, dy);
}

bool GroundCellOverlap(int size, int dx, int dy) {
    dx = std::abs(dx);
    dy = std::abs(dy);
    // AddCollision_Width (0x64EA00): point, cross, or 3x3, expanded
    // by the player's cross (GetUnitSizeX 0x620510).
    if (size == 1) return dx + dy <= 1;
    if (size == 2) return dx + dy <= 2;
    return size == 3 && std::max(dx, dy) <= 2 && dx + dy <= 3;
}

}

double PathLength(const std::vector<Point>& points) {
    double distance = 0;
    for (size_t i = 1; i < points.size(); ++i) {
        const double dx = double(points[i].x) - double(points[i - 1].x);
        const double dy = double(points[i].y) - double(points[i - 1].y);
        distance += std::hypot(dx, dy);
    }
    return distance;
}

namespace {

constexpr int PassageWorldSize = 65536;
constexpr int PassageWindow = 20;
constexpr int PassageSide = 2 * PassageWindow + 1;
constexpr double PassageMinLeg = 2.5;

bool PassageWorldPosition(double x) {
    return x >= 0 && x < PassageWorldSize;
}

bool PassageDiskContains(const PassageDisk& disk, double x, double y, double radius) {
    const double dx = x - disk.x, dy = y - disk.y;
    return dx * dx + dy * dy <= radius * radius;
}

bool PassageDiskPieceClear(const PassageDisk& disk, double fromX, double fromY,
    double toX, double toY, double fromRadius, double toRadius) {
    if (PassageDiskContains(disk, fromX, fromY, fromRadius)
        || PassageDiskContains(disk, toX, toY, toRadius)) return false;

    const double x = fromX - disk.x, y = fromY - disk.y;
    const double dx = toX - fromX, dy = toY - fromY, grow = toRadius - fromRadius;
    // The squared clearance is quadratic in fractional segment progress.
    // After testing both endpoints, only an interior minimum can intersect.
    const double curvature = dx * dx + dy * dy - grow * grow;
    const double toward = fromRadius * grow - x * dx - y * dy;
    if (toward <= 0 || toward >= curvature) return true;

    // The sign at the vertex is the quadratic's determinant divided by
    // its positive curvature. Expand the determinant as squared cross terms
    // so a small clearance does not require subtracting two along-leg terms.
    const double cross = dx * y - dy * x;
    const double rx = dx * fromRadius - grow * x, ry = dy * fromRadius - grow * y;
    return cross * cross > rx * rx + ry * ry;
}

// In relative coordinates each leg is a straight chord. Clip first to
// the active time interval, then to the disk. Inside the disk the price
// is a quadratic, so three samples integrate it exactly, even on a very
// short grazing contact between two game frames.
double PassageCost(const PassageExposure& zone, double fromX, double fromY,
    double toX, double toY, double start, double seconds) {
    const double begin = std::max(start, zone.begin), end = std::min(start + seconds, zone.end);
    if (end <= begin) return 0;
    const double vx = (toX - fromX) / seconds - zone.vx, vy = (toY - fromY) / seconds - zone.vy;
    const double x = fromX - zone.x - zone.vx * start + vx * (begin - start);
    const double y = fromY - zone.y - zone.vy * start + vy * (begin - start);
    const double r2 = zone.radius * zone.radius;
    const auto height = [&](double t) {
        const double px = x + vx * t, py = y + vy * t;
        return std::max(0., 1 - (px * px + py * py) / r2);
    };
    double a = 0, b = end - begin;
    if (height(a) == 0 || height(b) == 0) {
        const double speed2 = vx * vx + vy * vy;
        if (speed2 == 0) return 0;
        const double dot = -(x * vx + y * vy);
        const double cross = x * vy - y * vx;
        const double discriminant = speed2 * r2 - cross * cross;
        if (discriminant <= 0) return 0;
        const double half = std::sqrt(discriminant);
        a = std::max(a, (dot - half) / speed2);
        b = std::min(b, (dot + half) / speed2);
        if (b <= a) return 0;
    }
    return zone.cost * (b - a) * (height(a) + 4 * height((a + b) / 2) + height(b)) / 6;
}

struct PassageSearch {
    const PassageOptions& options;
    const GoalTest& blocked;
    const std::function<bool()>& expired;
    Point startCell;
    PassageResult result;
    std::array<uint8_t, PassageSide * PassageSide> cells{};
    std::array<PassageDisk, MaxPassageDisks> disks;
    size_t diskCount = 0;

    bool Exhausted() {
        // A priced direct leg may already have been found. Never expose it
        // as the winner of an incomplete search, even to a native caller.
        const auto reads = result.reads, work = result.work;
        result = {};
        result.status = PassageStatus::Budget;
        result.reads = reads;
        result.work = work;
        return false;
    }

    bool Poll() {
        if (result.status == PassageStatus::Budget) return false;
        if (!expired || !expired()) return true;
        return Exhausted();
    }

    bool Charge() {
        if (result.work == MaxPassageWork) return Exhausted();
        ++result.work;
        return result.work % 32 != 0 || Poll();
    }

    bool CellClear(int x, int y) {
        if (!Charge()) return false;
        if (x == startCell.x && y == startCell.y) return true;
        if (!PassageWorldPosition(x) || !PassageWorldPosition(y)) return false;
        const int dx = x - startCell.x + PassageWindow, dy = y - startCell.y + PassageWindow;
        if (dx < 0 || dy < 0 || dx >= PassageSide || dy >= PassageSide) return false;
        uint8_t& cell = cells[dy * PassageSide + dx];
        if (cell == 0) {
            if (!Poll()) return false;
            ++result.reads;
            cell = blocked(x, y) ? 2 : 1;
        }
        return cell == 1;
    }

    bool TerrainClear(double fromX, double fromY, Point to) {
        int x = int(std::floor(fromX)), y = int(std::floor(fromY));
        if (!CellClear(x, y)) return false;
        // A fractional departure can be exactly on a closed cell edge.
        // Include all cells touched at that instant, even behind the motion.
        if (fromX == x && !CellClear(x - 1, y)) return false;
        if (fromY == y && !CellClear(x, y - 1)) return false;
        if (fromX == x && fromY == y && !CellClear(x - 1, y - 1)) return false;

        const int sx = x < to.x ? 1 : -1, sy = y < to.y ? 1 : -1;
        const double dx = std::abs(to.x + 0.5 - fromX), dy = std::abs(to.y + 0.5 - fromY);
        constexpr double done = std::numeric_limits<double>::infinity();
        while (x != to.x || y != to.y) {
            // Compare the crossing times by cross multiplication, using the
            // original start on every iteration to avoid accumulated error.
            const double nextX = x == to.x ? done : std::abs(x + (sx > 0) - fromX) * dy;
            const double nextY = y == to.y ? done : std::abs(y + (sy > 0) - fromY) * dx;
            if (nextX == nextY && (!CellClear(x + sx, y) || !CellClear(x, y + sy))) return false;
            if (nextX <= nextY) x += sx;
            if (nextY <= nextX) y += sy;
            if (!CellClear(x, y)) return false;
        }
        return true;
    }

    bool DisksClear(double fromX, double fromY, double toX, double toY,
        double elapsed, double travel) {
        const double beginTime = std::min(elapsed, options.horizon);
        const double endTime = std::min(elapsed + travel, options.horizon);
        const bool split = elapsed < options.horizon && options.horizon < elapsed + travel;
        const double fraction = split ? (options.horizon - elapsed) / travel : 1;
        const double splitX = fromX + fraction * (toX - fromX);
        const double splitY = fromY + fraction * (toY - fromY);
        for (size_t i = 0; i < diskCount; ++i) {
            if (!Charge()) return false;
            const auto& disk = disks[i];
            const double r0 = disk.radius + disk.pace * beginTime;
            const double r1 = disk.radius + disk.pace * endTime;
            // In the disk's frame the center is fixed and the player still
            // follows straight segments. Time starts at capture, even for
            // the second leg, and only radial growth stops at the horizon.
            const double ax = fromX - disk.vx * elapsed, ay = fromY - disk.vy * elapsed;
            const double bx = toX - disk.vx * (elapsed + travel), by = toY - disk.vy * (elapsed + travel);
            if (split && disk.pace > 0) {
                const double sx = splitX - disk.vx * endTime, sy = splitY - disk.vy * endTime;
                if (!PassageDiskPieceClear(disk, ax, ay, sx, sy, r0, r1)
                    || !PassageDiskPieceClear(disk, sx, sy, bx, by, r1, r1)) return false;
            } else if (!PassageDiskPieceClear(disk, ax, ay, bx, by, r0, r1)) {
                return false;
            }
        }
        return true;
    }

    bool LegClear(double fromX, double fromY, Point to, double elapsed, double travel) {
        return DisksClear(fromX, fromY, to.x + 0.5, to.y + 0.5, elapsed, travel)
            && TerrainClear(fromX, fromY, to);
    }

    bool Price(double fromX, double fromY, Point to, double elapsed, double travel, double& cost) {
        for (size_t i = 0; i < options.exposureCount; ++i) {
            if (!Charge()) return false;
            cost += PassageCost(options.exposures[i], fromX, fromY, to.x + 0.5, to.y + 0.5, elapsed, travel);
        }
        return true;
    }
};

}

PassageResult FindPassage(const PassageOptions& options, const GoalTest& blocked,
    const std::function<bool()>& expired) {
    const double startX = options.startX, startY = options.startY;
    const double goalX = options.goal.x + 0.5, goalY = options.goal.y + 0.5;
    const double dx = goalX - startX, dy = goalY - startY;
    if (!blocked || !PassageWorldPosition(startX) || !PassageWorldPosition(startY)
        || !PassageWorldPosition(goalX) || !PassageWorldPosition(goalY)
        || std::abs(dx) > 16 || std::abs(dy) > 16
        || !(options.pace >= 0.01 && options.pace <= 1000)
        || !(options.detourSeconds >= 0 && options.detourSeconds <= 60)
        || !(options.horizon >= 0 && options.horizon <= 60)
        || options.diskCount > MaxPassageDisks || (options.diskCount && !options.disks)
        || options.exposureCount > MaxPassageDisks || (options.exposureCount && !options.exposures)) return {};

    const Point startCell{int(std::floor(startX)), int(std::floor(startY))};
    PassageSearch search{options, blocked, expired, startCell};
    if (!search.Poll()) return search.result;
    for (size_t i = 0; i < options.exposureCount; ++i) {
        if (!search.Charge()) return search.result;
        const auto& z = options.exposures[i];
        if (!PassageWorldPosition(z.x) || !PassageWorldPosition(z.y)
            || !(z.radius >= 0.01 && z.radius <= 1000 && z.cost >= 0 && z.cost <= 1000)
            || !(std::abs(z.vx) <= 1000 && std::abs(z.vy) <= 1000)
            || !(z.begin >= 0 && z.begin < z.end && z.end <= 3600)) return {};
    }

    const double direct = std::sqrt(dx * dx + dy * dy), directTime = direct / options.pace;
    const double extraLength = options.detourSeconds * options.pace;
    const double lengthLimit = direct + extraLength;
    const double lastTime = std::min(options.horizon, directTime + options.detourSeconds);
    bool endpointBlocked = false;
    for (size_t i = 0; i < options.diskCount; ++i) {
        if (!search.Charge()) return search.result;
        const auto& disk = options.disks[i];
        if (!PassageWorldPosition(disk.x) || !PassageWorldPosition(disk.y)
            || !(disk.radius >= 0 && disk.radius <= 1000) || !(disk.pace >= 0 && disk.pace <= 1000)
            || !(std::abs(disk.vx) <= 1000 && std::abs(disk.vy) <= 1000)) return {};
        if (disk.vx != 0 || disk.vy != 0) {
            // A later arrival can find the goal clear. Test moving disks
            // along each candidate, including those starting outside the window.
            endpointBlocked |= PassageDiskContains(disk, startX, startY, disk.radius);
            search.disks[search.diskCount++] = disk;
            continue;
        }
        // Discard disks that cannot reach the local window by the route's
        // latest admissible arrival. The window contains both legs in full.
        const double nearestX = std::clamp(disk.x, double(startCell.x - PassageWindow),
            double(startCell.x + PassageWindow + 1));
        const double nearestY = std::clamp(disk.y, double(startCell.y - PassageWindow),
            double(startCell.y + PassageWindow + 1));
        if (!PassageDiskContains(disk, nearestX, nearestY, disk.radius + disk.pace * lastTime)) continue;
        endpointBlocked |= PassageDiskContains(disk, startX, startY, disk.radius)
            || PassageDiskContains(disk, goalX, goalY,
                disk.radius + disk.pace * std::min(options.horizon, directTime));
        search.disks[search.diskCount++] = disk;
    }
    if (endpointBlocked) {
        if (search.Poll()) search.result.status = PassageStatus::Blocked;
        return search.result;
    }
    double bestCost = std::numeric_limits<double>::infinity();
    if (search.LegClear(startX, startY, options.goal, 0, directTime)) {
        double price = 0;
        if (!search.Price(startX, startY, options.goal, 0, directTime, price) || !search.Poll()) return search.result;
        search.result.status = PassageStatus::Direct;
        search.result.seconds = directTime;
        search.result.directExposureSeconds = search.result.exposureSeconds = price;
        if (price == 0 || extraLength == 0) return search.result;
        bestCost = direct + price * options.pace;
    } else if (extraLength == 0 || !search.CellClear(options.goal.x, options.goal.y)) {
        if (search.Poll()) search.result.status = PassageStatus::Blocked;
        return search.result;
    }

    // The length cap places every admissible via inside an ellipse with the
    // two endpoints as foci. Its axis-aligned bounds cut the enumeration on
    // short legs and small detour budgets. Round outwards before clamping.
    const double minorSquared = extraLength * (lengthLimit + direct) / 4;
    const double radiusX = std::sqrt(minorSquared + dx * dx / 4);
    const double radiusY = std::sqrt(minorSquared + dy * dy / 4);
    const double centerX = startX + dx / 2 - 0.5, centerY = startY + dy / 2 - 0.5;
    const int minX = std::max({0, startCell.x - PassageWindow, int(std::floor(centerX - radiusX))});
    const int minY = std::max({0, startCell.y - PassageWindow, int(std::floor(centerY - radiusY))});
    const int maxX = std::min({PassageWorldSize - 1, startCell.x + PassageWindow, int(std::ceil(centerX + radiusX))});
    const int maxY = std::min({PassageWorldSize - 1, startCell.y + PassageWindow, int(std::ceil(centerY + radiusY))});

    std::optional<Point> via;
    double chosen = 0;
    const double advanceEnd = dx * dx + dy * dy;
    for (int y = minY; y <= maxY; ++y) {
        for (int x = minX; x <= maxX; ++x) {
            if (search.result.status == PassageStatus::Budget || !search.Charge()) return search.result;
            const double vx = x + 0.5 - startX, vy = y + 0.5 - startY;
            const double advance = vx * dx + vy * dy;
            if (advance <= 0 || advance >= advanceEnd) continue;
            // A collinear waypoint repeats the rejected direct motion.
            if (vx * dy == vy * dx) continue;
            const double wx = x + 0.5 - goalX, wy = y + 0.5 - goalY;
            const double firstSquared = vx * vx + vy * vy, secondSquared = wx * wx + wy * wy;
            if (firstSquared < PassageMinLeg * PassageMinLeg || secondSquared < PassageMinLeg * PassageMinLeg) continue;
            const double first = std::sqrt(firstSquared), second = std::sqrt(secondSquared);
            const double length = first + second;
            if (length > lengthLimit || length >= bestCost) continue;
            const double firstTime = first / options.pace;
            const double secondTime = second / options.pace;
            if (search.LegClear(startX, startY, {x, y}, 0, firstTime)
                && search.LegClear(x + 0.5, y + 0.5, options.goal, firstTime, secondTime)) {
                double price = 0;
                if (!search.Price(startX, startY, {x, y}, 0, firstTime, price)
                    || !search.Price(x + 0.5, y + 0.5, options.goal, firstTime, secondTime, price)) return search.result;
                const double cost = length + price * options.pace;
                if (cost >= bestCost) continue;
                via = Point{x, y};
                bestCost = cost;
                chosen = length;
                search.result.exposureSeconds = price;
            }
        }
    }
    if (search.Poll()) {
        if (via) {
            search.result.status = PassageStatus::Via;
            search.result.via = *via;
            search.result.seconds = chosen / options.pace;
            search.result.extraSeconds = std::max(0., chosen - direct) / options.pace;
        } else if (!search.result.directExposureSeconds) {
            search.result.status = PassageStatus::Blocked;
        }
    }
    return search.result;
}

void Grid::Reset(int x, int y, int w, int h) {
    originX = x;
    originY = y;
    width = w;
    height = h;
    blocked.assign(size_t(w) * size_t(h), 1);
    level.assign(size_t(w) * size_t(h), 0);
}

namespace {

// Separable dilation. The first row sweep writes the entire scratch, so its
// allocation needs no fill. The column sweeps read only the finished rows.
class GridPadding {
    Grid& grid;
    int radius;
    std::unique_ptr<uint8_t[]> rows;
    int pass = 0, line = 0, offset = 0;
    uint32_t distance;

public:
    GridPadding(Grid& grid, int radius)
        : grid(grid), radius(radius), rows(new uint8_t[grid.blocked.size()]), distance(uint32_t(radius)+1) {}

    bool Done() const { return pass == 4; }
    size_t HeapBytes() const { return sizeof(GridPadding) + grid.blocked.size(); }

    void Advance(size_t cells) {
        while (cells && !Done()) {
            const bool horizontal = pass < 2, reverse = (pass & 1) != 0;
            const int length = horizontal ? grid.width : grid.height;
            const int lines = horizontal ? grid.height : grid.width;
            const size_t stride = horizontal ? 1 : grid.width;
            const int from = reverse ? length - 1 - offset : offset;
            size_t at = (horizontal ? size_t(line)*grid.width : size_t(line)) + from*stride;
            const int count = int(std::min(cells,size_t(length-offset)));
            const uint8_t* source = horizontal ? grid.blocked.data() : rows.get();
            uint8_t* target = horizontal ? rows.get() : grid.blocked.data();
            if (pass == 0) {
                for (int i = 0; i < count; ++i, ++at) {
                    distance = source[at] ? 0 : distance+1;
                    target[at] = distance <= uint32_t(radius);
                }
            } else {
                const size_t advance = reverse ? size_t(0)-stride : stride;
                for (int i = 0; i < count; ++i, at += advance) {
                    distance = source[at] ? 0 : distance+1;
                    if (distance <= uint32_t(radius)) target[at] = 1;
                }
            }
            cells -= count;
            offset += count;
            if (offset == length) {
                offset = 0;
                distance = uint32_t(radius)+1;
                if (++line == lines) {
                    line = 0;
                    ++pass;
                }
            }
        }
    }
};

}

void Grid::Inflate(int radius) {
    if (radius <= 0 || blocked.empty()) return;
    GridPadding padding(*this,radius);
    while (!padding.Done()) padding.Advance(65536);
}

struct GridMerge::Impl {
    static constexpr size_t CellsPerWork = 256;
    Grid grid;
    size_t cells, sourceCount, layer = 0, copied = 0;
    int padding;
    std::unique_ptr<GridPadding> inflate;
    bool done = false;

    Impl(const std::vector<const Grid*>& sources, int padding)
        : sourceCount(sources.size()), padding(padding) {
        if (sources.empty()) throw std::invalid_argument("grid merge needs at least one source");
        int64_t left = INT32_MAX, top = INT32_MAX, right = INT32_MIN, bottom = INT32_MIN;
        for (const Grid* source : sources) {
            if (!source || source->width <= 0 || source->height <= 0 ||
                uint64_t(source->width)*source->height != source->blocked.size() ||
                source->blocked.size() != source->level.size())
                throw std::invalid_argument("invalid grid merge source");
            left = std::min(left,int64_t(source->originX));
            top = std::min(top,int64_t(source->originY));
            right = std::max(right,int64_t(source->originX)+source->width);
            bottom = std::max(bottom,int64_t(source->originY)+source->height);
        }
        constexpr int64_t maxCells = 32*1024*1024;
        const int64_t width = right-left, height = bottom-top;
        if (right > INT32_MAX || bottom > INT32_MAX || width > maxCells || height > maxCells ||
            width*height > maxCells) throw std::length_error("combined levels are too large");
        cells = size_t(width*height);
        grid.originX = int(left);
        grid.originY = int(top);
        grid.width = int(width);
        grid.height = int(height);
    }

    void One(const std::vector<const Grid*>& sources) {
        if (grid.blocked.size() < cells) {
            if (grid.blocked.empty()) {
                grid.blocked.reserve(cells);
                grid.level.reserve(cells);
            }
            const size_t count = std::min(CellsPerWork,cells-grid.blocked.size());
            grid.blocked.insert(grid.blocked.end(),count,uint8_t(1));
            grid.level.insert(grid.level.end(),count,uint16_t(0));
        } else if (layer < sourceCount) {
            const Grid& source = *sources[layer];
            const size_t end = std::min(source.level.size(),copied+CellsPerWork);
            while (copied < end) {
                const int x = int(copied%source.width), y = int(copied/source.width);
                const size_t count = std::min(end-copied,size_t(source.width-x));
                const size_t to = grid.Index(source.originX+x,source.originY+y);
                for (size_t i = 0; i < count; ++i) {
                    if (!source.level[copied+i]) continue;
                    grid.blocked[to+i] = source.blocked[copied+i];
                    grid.level[to+i] = source.level[copied+i];
                }
                copied += count;
            }
            if (copied == source.level.size()) {
                ++layer;
                copied = 0;
                done = layer == sourceCount && padding <= 0;
            }
        } else {
            if (!inflate) inflate = std::make_unique<GridPadding>(grid,padding);
            inflate->Advance(CellsPerWork);
            done = inflate->Done();
            if (done) inflate.reset();
        }
    }
};

GridMerge::GridMerge(const std::vector<const Grid*>& sources, int padding)
    : impl(std::make_unique<Impl>(sources,padding)) {}
GridMerge::~GridMerge() = default;
bool GridMerge::Done() const { return impl->done; }

size_t GridMerge::HeapBytes() const {
    return sizeof(Impl) + impl->grid.blocked.capacity() * sizeof(uint8_t) +
        impl->grid.level.capacity() * sizeof(uint16_t) + (impl->inflate ? impl->inflate->HeapBytes() : 0);
}

size_t GridMerge::Step(const std::vector<const Grid*>& sources, size_t maxWork) {
    if (sources.size() != impl->sourceCount) throw std::invalid_argument("grid merge source count changed");
    size_t used = 0;
    for (; used < maxWork && !Done(); ++used) impl->One(sources);
    return used;
}

Grid GridMerge::Result() && {
    if (!Done()) throw std::logic_error("grid merge is incomplete");
    return std::move(impl->grid);
}

namespace {
void ValidateSearchGrid(const Grid& grid) {
    if (grid.width < 0 || grid.height < 0 || int64_t(grid.originX) + grid.width > INT32_MAX ||
        int64_t(grid.originY) + grid.height > INT32_MAX ||
        uint64_t(grid.width) * grid.height != grid.blocked.size())
        throw std::invalid_argument("path search: invalid grid dimensions or collision size");
    if (grid.blocked.size() > INT32_MAX) throw std::length_error("path search: grid exceeds indexed cell limit");
}
}

struct PathSearch::Impl {
    static constexpr size_t InitCells = 256;
    static constexpr int32_t Closed = -1;
    struct Cell { int32_t cost, parent; };
    using Entry = std::pair<int64_t, int32_t>; // estimate, then cell index

    const Grid& grid;
    const Grid* padded;
    int marginCost;
    std::vector<uint8_t> exposure;
    GoalTest isGoal;
    Point hint;
    size_t maxExpansions, pops = 0, initialized = 0, pathSize = 0;
    PathSearchOutput output;
    int goalCost = 0;
    uint64_t work = 0;
    std::unique_ptr<Cell[]> cells;
    // Segmented storage avoids relocating all heap entries on a push.
    std::priority_queue<Entry, std::deque<Entry>, std::greater<Entry>> open;
    std::vector<Point> path;
    int32_t startIndex = -1, cursor = -1, successor = -1;
    PathSearchStatus status = PathSearchStatus::Running;
    enum Phase { Initialize, Search, Trace, Emit } phase = Initialize;

    Impl(const Grid& grid, const Grid* padded, int marginCost, Point start, GoalTest isGoal, Point hint,
        size_t maxExpansions, PathSearchOutput output)
        : grid(grid), padded(padded), marginCost(marginCost), isGoal(std::move(isGoal)), hint(hint),
          maxExpansions(maxExpansions), output(output) {
        ValidateSearchGrid(grid);
        if (padded) ValidateSearchGrid(*padded);
        if (!grid.Passable(start.x, start.y)) status = PathSearchStatus::Exhausted;
        else if (maxExpansions == 0) status = PathSearchStatus::Limit;
        else {
            startIndex = int32_t(grid.Index(start.x, start.y));
            cells.reset(new Cell[grid.blocked.size()]); // No value initialization; Step fills each block.
        }
    }

    Point Position(int32_t cell) const {
        return {grid.originX + cell % grid.width, grid.originY + cell / grid.width};
    }

    void Expand() {
        const int32_t current = open.top().second;
        open.pop();
        ++pops;
        const int32_t currentCost = cells[current].cost;
        if (currentCost == Closed) return;
        cells[current].cost = Closed;
        const int localX = current % grid.width, localY = current / grid.width;
        const Point p = {grid.originX + localX, grid.originY + localY};
        if (isGoal(p.x, p.y)) {
            goalCost = currentCost;
            if (output == PathSearchOutput::Cost) {
                status = PathSearchStatus::Found;
                return;
            }
            cursor = current;
            phase = Trace;
            return;
        }
        for (int d = 0; d < 8; ++d) {
            const int x = localX + Directions[d][0], y = localY + Directions[d][1];
            if (x < 0 || x >= grid.width || y < 0 || y >= grid.height) continue;
            const int nx = grid.originX + x, ny = grid.originY + y;
            const int32_t next = int32_t(size_t(y) * grid.width + x);
            if (grid.blocked[next]) continue;
            // No corner cutting: both orthogonal neighbours must be open for a diagonal step.
            if (d >= 4 && (!grid.Passable(nx, p.y) || !grid.Passable(p.x, ny))) continue;
            const int64_t step = d >= 4 ? DiagonalCost : StraightCost;
            int64_t nextCost = currentCost + step;
            if (padded && !padded->Passable(nx, ny)) {
                const int extra = exposure.empty() ? 0 : exposure[next];
                nextCost += extra ? (step * extra + 5) / 10 : step * (marginCost - 1);
            }
            if (nextCost >= cells[next].cost) continue; // Closed and out-of-range costs cannot improve a cell.
            cells[next] = {int32_t(nextCost), current};
            open.push({nextCost + Octile({nx, ny}, hint), next});
        }
    }

    void One() {
        ++work;
        switch (phase) {
        case Initialize: {
            const size_t count = std::min(InitCells, grid.blocked.size() - initialized);
            std::fill_n(cells.get() + initialized, count, Cell{INT32_MAX, -1});
            initialized += count;
            if (initialized == grid.blocked.size()) {
                cells[startIndex].cost = 0;
                open.push({Octile(Position(startIndex), hint), startIndex});
                phase = Search;
            }
            break;
        }
        case Search:
            Expand();
            if (phase == Search && status == PathSearchStatus::Running) {
                if (open.empty()) status = PathSearchStatus::Exhausted;
                else if (pops == maxExpansions) status = PathSearchStatus::Limit;
            }
            break;
        case Trace: {
            // Reverse links in retired search scratch, so emission is forward
            // and reserve can allocate once without copying or filling cells.
            const int32_t parent = cells[cursor].parent;
            cells[cursor].parent = successor;
            successor = cursor;
            cursor = parent;
            ++pathSize;
            if (cursor < 0) {
                path.reserve(pathSize);
                cursor = successor;
                phase = Emit;
            }
            break;
        }
        case Emit:
            path.push_back(Position(cursor));
            cursor = cells[cursor].parent;
            if (cursor < 0) status = PathSearchStatus::Found;
            break;
        }
    }
};

PathSearch::PathSearch(const Grid& grid, const Grid* padded, int marginCost, Point start, GoalTest isGoal,
    Point goalHint, size_t maxExpansions, PathSearchOutput output)
    : impl(std::make_unique<Impl>(grid, padded, marginCost, start, std::move(isGoal), goalHint, maxExpansions, output)) {}

PathSearch::PathSearch(const Grid& grid, Point start, GoalTest isGoal, Point goalHint, size_t maxExpansions,
    PathSearchOutput output)
    : PathSearch(grid, nullptr, 1, start, std::move(isGoal), goalHint, maxExpansions, output) {}

PathSearch::PathSearch(const Grid& exact, const Grid& padded, Point start, GoalTest isGoal, Point goalHint,
    int marginCost, size_t maxExpansions, std::vector<uint8_t> exposure)
    : PathSearch(exact, &padded, std::max(1, marginCost), start, std::move(isGoal), goalHint, maxExpansions,
        PathSearchOutput::Path) {
    if (!exposure.empty() && exposure.size() != exact.blocked.size())
        throw std::invalid_argument("path exposure must have one entry per cell");
    impl->exposure = std::move(exposure);
}

PathSearch::~PathSearch() = default;
PathSearchStatus PathSearch::Status() const { return impl->status; }
uint64_t PathSearch::WorkDone() const { return impl->work; }
int PathSearch::CostTenths() const {
    if (Status() != PathSearchStatus::Found) throw std::logic_error("path search: no goal cost");
    return impl->goalCost;
}
PathSearchStatus PathSearch::Step(size_t maxWork) {
    for (size_t i = 0; i < maxWork && Status() == PathSearchStatus::Running; ++i) impl->One();
    return Status();
}
const std::vector<Point>& PathSearch::Result() const & {
    if (Status() == PathSearchStatus::Running) throw std::logic_error("path search: result is not complete");
    return impl->path;
}
std::vector<Point> PathSearch::Result() && {
    if (Status() == PathSearchStatus::Running) throw std::logic_error("path search: result is not complete");
    return std::move(impl->path);
}

struct ReversePathSearch::Impl {
    struct Cell { int32_t cost, next; }; // a nonnegative next commits the goal distance
    struct Entry { int64_t key; int32_t cell, cost, next; };
    struct Later {
        bool operator()(const Entry& a, const Entry& b) const {
            return a.key != b.key ? a.key > b.key : a.cell > b.cell;
        }
    };

    const Grid& grid;
    const size_t maxPops;
    std::unique_ptr<Cell[]> cells;
    // Each settled cell can make at most eight offers. A rekey replaces its
    // popped entry, so retargeting cannot add to the live frontier bound.
    std::priority_queue<Entry, std::deque<Entry>, Later> open;
    std::vector<Point> path;
    Point focus;
    int32_t goalIndex, startIndex = -1, cursor = -1;
    int64_t modifier = 0;
    size_t initialized = 0, pops = 0, pathSize = 0;
    uint64_t work = 0;
    PathSearchStatus status = PathSearchStatus::Exhausted;
    enum Phase { Search, Trace, Emit } phase = Search;

    Impl(const Grid& padded, Point start, Point goal, size_t maxPops) : grid(padded), maxPops(maxPops) {
        ValidateSearchGrid(grid);
        // A simple path plus one relaxation must fit below the unseen sentinel.
        if (grid.blocked.size() > size_t((INT32_MAX - 1) / DiagonalCost))
            throw std::length_error("reverse path search: grid exceeds integer cost range");
        if (!grid.Passable(goal.x, goal.y)) throw std::invalid_argument("reverse path search: goal is not passable");
        goalIndex = int32_t(grid.Index(goal.x, goal.y));
        Retarget(start);
    }

    Point Position(int32_t at) const {
        return {grid.originX + at % grid.width, grid.originY + at / grid.width};
    }

    int64_t Key(int32_t at, int32_t cost) const {
        return cost + Octile(Position(at), focus) + modifier;
    }

    void CheckFrontier() {
        if (cells[startIndex].next >= 0) {
            cursor = startIndex;
            phase = Trace;
        } else if (open.empty()) status = PathSearchStatus::Exhausted;
        else if (pops == maxPops) status = PathSearchStatus::Limit;
    }

    void Retarget(Point start) {
        if (status == PathSearchStatus::Limit) return;
        path.clear();
        pathSize = 0;
        phase = Search;
        if (!grid.Passable(start.x, start.y)) {
            status = PathSearchStatus::Exhausted;
            return;
        }
        const int64_t moved = startIndex < 0 ? 0 : Octile(focus, start);
        constexpr int64_t maxModifier = INT64_MAX - 2LL * INT32_MAX; // room for cost and heuristic
        if (moved > maxModifier - modifier) {
            status = PathSearchStatus::Limit;
            return;
        }
        modifier += moved;
        focus = start;
        startIndex = int32_t(grid.Index(start.x, start.y));
        status = PathSearchStatus::Running;
        if (initialized == grid.blocked.size()) CheckFrontier();
        else if (!maxPops) status = PathSearchStatus::Limit;
        else if (!cells) cells.reset(new Cell[grid.blocked.size()]);
    }

    void Expand() {
        auto entry = open.top();
        open.pop();
        ++pops;
        auto& here = cells[entry.cell];
        if (here.next >= 0 || here.cost != entry.cost) return;
        // Octile's triangle inequality makes the stored key a lower bound.
        // A current-key minimum can therefore settle, by consistency. Until
        // then an offer carries only a tentative distance and a settled parent.
        const auto key = Key(entry.cell,entry.cost);
        if (entry.key != key) {
            if (entry.key > key) throw std::logic_error("reverse path search: key decreased");
            entry.key = key;
            open.push(entry);
            return;
        }
        here.next = entry.next;
        const int localX = entry.cell % grid.width, localY = entry.cell / grid.width;
        const Point point = Position(entry.cell);
        // Expand the requested start too, so future starts can lie beyond it.
        for (int d = 0; d < 8; ++d) {
            const int x = localX + Directions[d][0], y = localY + Directions[d][1];
            if (x < 0 || x >= grid.width || y < 0 || y >= grid.height) continue;
            const int32_t next = int32_t(size_t(y) * grid.width + x);
            if (grid.blocked[next]) continue;
            const bool diagonal = d >= 4;
            if (diagonal && (!grid.Passable(grid.originX+x,point.y) || !grid.Passable(point.x,grid.originY+y))) continue;
            const int32_t cost = entry.cost + (diagonal ? DiagonalCost : StraightCost);
            if (cost >= cells[next].cost) continue;
            if (cells[next].next >= 0) throw std::logic_error("reverse path search: settled distance improved");
            cells[next].cost = cost;
            open.push({Key(next,cost),next,cost,entry.cell});
        }
    }

    void One() {
        if (work == UINT64_MAX) {
            status = PathSearchStatus::Limit;
            path.clear();
            return;
        }
        ++work;
        if (initialized < grid.blocked.size()) {
            const size_t count = std::min<size_t>(256,grid.blocked.size()-initialized);
            std::fill_n(cells.get()+initialized,count,Cell{INT32_MAX,-1});
            initialized += count;
            if (initialized == grid.blocked.size()) {
                cells[goalIndex].cost = 0;
                open.push({Key(goalIndex,0),goalIndex,0,goalIndex});
            }
            return;
        }
        switch (phase) {
        case Search:
            Expand();
            CheckFrontier();
            break;
        case Trace:
            ++pathSize;
            if (cursor == goalIndex) {
                // Keep settled links intact. A charged counting pass lets the
                // emitting pass avoid relocating an already emitted prefix.
                path.reserve(pathSize);
                cursor = startIndex;
                phase = Emit;
            } else cursor = cells[cursor].next;
            break;
        case Emit:
            path.push_back(Position(cursor));
            if (cursor == goalIndex) status = PathSearchStatus::Found;
            else cursor = cells[cursor].next;
            break;
        }
    }
};

ReversePathSearch::ReversePathSearch(const Grid& padded, Point start, Point goal, size_t maxPops)
    : impl(std::make_unique<Impl>(padded,start,goal,maxPops)) {}
ReversePathSearch::~ReversePathSearch() = default;
PathSearchStatus ReversePathSearch::Retarget(Point start) { impl->Retarget(start); return Status(); }
PathSearchStatus ReversePathSearch::Status() const { return impl->status; }
uint64_t ReversePathSearch::WorkDone() const { return impl->work; }
size_t ReversePathSearch::HeapBytes() const {
    return sizeof(Impl) + (impl->cells ? impl->grid.blocked.size()*sizeof(Impl::Cell) : 0)
        + impl->open.size()*sizeof(Impl::Entry) + impl->path.capacity()*sizeof(Point);
}
PathSearchStatus ReversePathSearch::Step(size_t maxWork) {
    for (size_t i = 0; i < maxWork && Status() == PathSearchStatus::Running; ++i) impl->One();
    return Status();
}
const std::vector<Point>& ReversePathSearch::Result() const & {
    if (Status() == PathSearchStatus::Running) throw std::logic_error("reverse path search: result is not complete");
    return impl->path;
}

std::vector<Point> FindPath(const Grid& grid, Point start, const GoalTest& isGoal, Point goalHint, size_t maxExpansions) {
    PathSearch search(grid, start, std::cref(isGoal), goalHint, maxExpansions);
    while (search.Step(65536) == PathSearchStatus::Running) {}
    return std::move(search).Result();
}

std::vector<Point> FindPathSqueezing(const Grid& exact, const Grid& padded, Point start, const GoalTest& isGoal,
    Point goalHint, int marginCost, size_t maxExpansions) {
    PathSearch search(exact, padded, start, std::cref(isGoal), goalHint, marginCost, maxExpansions);
    while (search.Step(65536) == PathSearchStatus::Running) {}
    return std::move(search).Result();
}

std::vector<Point> FindPath(const Grid& grid, Point start, Point goal, size_t maxExpansions) {
    ValidateSearchGrid(grid);
    if (!grid.Passable(goal.x, goal.y)) return {};
    return FindPath(grid, start, [goal](int x, int y) { return x == goal.x && y == goal.y; }, goal, maxExpansions);
}

namespace {

// Supercover-style walk: checks every cell the segment passes through.
struct GridLineWalk {
    Point at, target;
    int64_t dx, dy, error;
    int sx, sy;
    enum State { Start, Walking, Blocked, Clear } state;

    void Reset(Point a, Point b) {
        at = a;
        target = b;
        dx = std::abs(int64_t(b.x) - a.x);
        dy = std::abs(int64_t(b.y) - a.y);
        sx = b.x > a.x ? 1 : -1;
        sy = b.y > a.y ? 1 : -1;
        error = dx - dy;
        state = Start;
    }

    bool Done() const { return state == Blocked || state == Clear; }

    template<bool Budgeted, typename Distance, class Collision>
    size_t Walk(const Collision& grid, size_t maxWork) {
        int x = at.x, y = at.y;
        const int tx = target.x, ty = target.y;
        const Distance run = Distance(dx), rise = Distance(dy);
        Distance accumulated = Distance(error);
        size_t used = 0;
        if (state == Start) {
            if constexpr (Budgeted) ++used;
            if (!grid.Passable(x,y)) {
                state = Blocked;
                return used;
            }
        }
        while (x != tx || y != ty) {
            if constexpr (Budgeted) {
                if (used == maxWork) break;
                ++used;
            }
            const Distance e2 = 2 * accumulated;
            const bool stepX = e2 > -rise, stepY = e2 < run;
            // Diagonal move: both side cells must be open, as for A*.
            if (stepX && stepY && (!grid.Passable(x + sx,y) || !grid.Passable(x,y + sy))) {
                state = Blocked;
                return used;
            }
            if (stepX) {
                accumulated -= rise;
                x += sx;
            }
            if (stepY) {
                accumulated += run;
                y += sy;
            }
            if (!grid.Passable(x,y)) {
                state = Blocked;
                return used;
            }
        }
        if (x == tx && y == ty) state = Clear;
        else {
            at = {x,y};
            error = accumulated;
            state = Walking;
        }
        return used;
    }

    template<bool Budgeted, class Collision>
    size_t Advance(const Collision& grid, size_t maxWork = 0) {
        if constexpr (Budgeted) if (!maxWork) return 0;
        // Preserve the normal subtiles' 32-bit arithmetic on Win32. Use the
        // wide variant when even doubling a step's accumulated error could overflow.
        if (dx <= INT32_MAX/4 && dy <= INT32_MAX/4) return Walk<Budgeted,int>(grid,maxWork);
        return Walk<Budgeted,int64_t>(grid,maxWork);
    }
};

}

bool LineClear(const Grid& grid, Point a, Point b) {
    GridLineWalk walk;
    walk.Reset(a,b);
    walk.Advance<false>(grid);
    return walk.state == GridLineWalk::Clear;
}

std::optional<Point> ShortenLocalLine(Point start, Point goal, const GoalTest& passable) {
    constexpr int MaxSteps = 12; // local tactical window
    const auto steps = std::max(std::abs(int64_t(goal.x)-start.x),std::abs(int64_t(goal.y)-start.y));
    if (steps < 2 || steps > MaxSteps) return {};
    struct Collision {
        const GoalTest& test;
        bool Passable(int x, int y) const { return test(x,y); }
    } collision{passable};

    GridLineWalk walk;
    walk.Reset(start,goal);
    walk.Advance<true>(collision,1); // Check the start without taking a step.
    std::array<Point,MaxSteps-1> prefix;
    size_t count = 0;
    while (!walk.Done()) {
        walk.Advance<true>(collision,1);
        if (!walk.Done()) prefix[count++] = walk.at;
    }
    // Asking for an earlier cell can change the slope and the raster.
    while (count) {
        const Point candidate = prefix[--count];
        walk.Reset(start,candidate);
        walk.Advance<false>(collision);
        if (walk.state == GridLineWalk::Clear) return candidate;
    }
    return {};
}

std::vector<Point> Simplify(const Grid& grid, const std::vector<Point>& path, int maxStep) {
    if (path.size() <= 2) return path;
    std::vector<Point> waypoints = { path.front() };
    size_t anchor = 0;
    while (anchor + 1 < path.size()) {
        size_t best = anchor + 1;
        for (size_t candidate = anchor + 2; candidate < path.size(); ++candidate) {
            const Point a = path[anchor], b = path[candidate];
            const double length = std::hypot(double(b.x - a.x), double(b.y - a.y));
            if (length > maxStep) break;
            if (LineClear(grid, a, b)) best = candidate;
        }
        waypoints.push_back(path[best]);
        anchor = best;
    }
    return waypoints;
}

std::vector<Point> SimplifySqueezing(const Grid& exact, const Grid& padded, const std::vector<Point>& path,
    int maxStep, int squeezeStep) {
    if (path.size() <= 2) return path;
    std::vector<Point> waypoints = { path.front() };
    size_t anchor = 0;
    while (anchor + 1 < path.size()) {
        const Point a = path[anchor];
        size_t best = anchor + 1;
        for (size_t candidate = anchor + 2; candidate < path.size(); ++candidate) {
            const Point b = path[candidate];
            if (std::hypot(double(b.x - a.x), double(b.y - a.y)) > maxStep) break;
            if (LineClear(padded, a, b)) best = candidate;
        }
        if (best == anchor + 1) {
            // In or beside the margin: follow the planned cells a short way at a time.
            for (size_t candidate = anchor + 2; candidate < path.size() && candidate - anchor <= size_t(squeezeStep); ++candidate) {
                if (!LineClear(exact, a, path[candidate])) break;
                best = candidate;
            }
        }
        waypoints.push_back(path[best]);
        anchor = best;
    }
    return waypoints;
}

size_t BlockZones(Grid& grid, const std::vector<Zone>& zones, Point start, const Point* goal, bool exemptEndpoints,
    std::vector<uint8_t>* exposure) {
    size_t marked = 0;
    if (exposure) {
        exposure->clear();
        if (std::any_of(zones.begin(), zones.end(), [](const Zone& z) { return z.exposure > 0; }))
            exposure->resize(grid.blocked.size());
        else exposure = nullptr;
    }
    auto inside = [](const Zone& zone, Point p) {
        const double dx = p.x + 0.5 - zone.x, dy = p.y + 0.5 - zone.y;
        return dx * dx + dy * dy <= zone.radius * zone.radius;
    };
    for (const Zone& zone : zones) {
        if (zone.radius <= 0 || (exemptEndpoints && (inside(zone, start) || (goal && inside(zone, *goal))))) continue;
        const int reach = (int)std::ceil(zone.radius);
        const int cx = (int)std::floor(zone.x), cy = (int)std::floor(zone.y);
        for (int y = cy - reach; y <= cy + reach; ++y) {
            for (int x = cx - reach; x <= cx + reach; ++x) {
                if (!grid.Contains(x, y) || !inside(zone, { x, y })) continue;
                const size_t index = grid.Index(x, y);
                if (exposure) {
                    auto& extra = (*exposure)[index];
                    // Flat zones supersede graded ones in either input order. Distinct
                    // sources otherwise contribute independently at the cell center.
                    if (grid.blocked[index] && !extra) continue;
                    if (zone.exposure > 0) {
                        const double dx = x + 0.5 - zone.x, dy = y + 0.5 - zone.y;
                        const double r2 = zone.radius * zone.radius;
                        const double weight = r2 > 0 ? 1 - (dx * dx + dy * dy) / r2 : 1.0;
                        const int price = int(std::min(255.0, 10 * zone.exposure * weight + 0.5));
                        if (!price) continue;
                        extra = uint8_t(std::min(255, extra + price));
                    } else extra = 0;
                }
                grid.blocked[index] = 1;
            }
        }
        ++marked;
    }
    return marked;
}

bool NearestPassable(const Grid& grid, Point near, int maxRadius, Point& found) {
    for (int radius = 0; radius <= maxRadius; ++radius) {
        bool hit = false;
        double bestDistance = 0;
        for (int dy = -radius; dy <= radius; ++dy) {
            for (int dx = -radius; dx <= radius; ++dx) {
                if (std::max(std::abs(dx), std::abs(dy)) != radius) continue;
                if (!grid.Passable(near.x + dx, near.y + dy)) continue;
                const double distance = std::hypot(double(dx), double(dy));
                if (!hit || distance < bestDistance) {
                    hit = true;
                    bestDistance = distance;
                    found = { near.x + dx, near.y + dy };
                }
            }
        }
        if (hit) return true;
    }
    return false;
}

bool MovementStart(const Grid& grid, Point actual, Point& start) {
    if (!grid.Passable(actual.x, actual.y)) return false;
    start = actual;
    return true;
}

bool OpenMovementStart(Grid& grid, Point actual) {
    if (!grid.Contains(actual.x, actual.y) || !grid.LevelAt(actual.x, actual.y)) return false;
    if (grid.Passable(actual.x, actual.y)) return true;
    for (int d = 0; d < 4; ++d) {
        if (grid.Passable(actual.x + Directions[d][0], actual.y + Directions[d][1])) {
            grid.blocked[grid.Index(actual.x, actual.y)] = 0;
            return true;
        }
    }
    return false;
}

double Danger(const std::vector<Threat>& threats, double x, double y, double reach) {
    double danger = 0;
    for (const Threat& t : threats) {
        const double d = std::hypot(t.x - x, t.y - y);
        if (d < reach) danger += t.weight * (1 - std::max(0.0, d - 1) / std::max(1.0, reach - 1));
    }
    return danger;
}

// How much a point is in a missile's lane: 1 on the line ahead of it, 0 from
// a subtile and a half to the side and behind it.
static double LaneNearness(const Missile& m, double x, double y) {
    const double dx = m.toX - m.x, dy = m.toY - m.y;
    const double length2 = dx * dx + dy * dy;
    if (length2 < 0.01) return 0; // stationary effects have no observed flight
    const double projection = ((x - m.x) * dx + (y - m.y) * dy) / length2;
    if (projection < 0) return 0; // the missile has already passed this point
    const double along = std::min(projection, 1.0);
    const double distance = std::hypot(x - (m.x + along * dx), y - (m.y + along * dy));
    // A short sidestep clears the lane; running directly away does not.
    return std::max(0.0, 1 - distance / 1.5);
}

static double MissileDangerAt(const Missile& missile, double x, double y) {
    return 2 * LaneNearness(missile,x,y);
}

double MissileDanger(const std::vector<Missile>& missiles, double x, double y) {
    double danger = 0;
    for (const Missile& m : missiles) danger += MissileDangerAt(m,x,y);
    return danger;
}

double MissileDangerOnLeg(const Missile* missiles, size_t count, double x, double y,
                          double toX, double toY, double travel, MissileWeight weight, const double* releases,
                          const bool* aimAtRelease) {
    const double dx = toX - x, dy = toY - y, length = std::hypot(dx,dy);
    const double stop = travel > length ? length / travel : 1;
    const double scale = length > travel ? travel / length : 1;
    double danger = 0;
    for (size_t i = 0; i < count; ++i) {
        auto m = missiles[i];
        const double release = releases ? releases[i] : 0;
        if (aimAtRelease && aimAtRelease[i]) {
            // Normal 1.14d observations for missiles 2 and 3 match the
            // release-frame cell. After release the projectile is straight.
            const double fraction = length > 0 ? std::min(1.,travel*release/length) : 0.;
            const double aimX = std::floor(x + dx*fraction) + .5 - m.x;
            const double aimY = std::floor(y + dy*fraction) + .5 - m.y;
            const double distance = std::hypot(aimX, aimY);
            const double flight = std::hypot(m.toX - m.x, m.toY - m.y);
            if (flight < .1) continue;
            if (distance == 0) {
                // Same cell at launch. No direction can separate them in time.
                danger += weight == MissileWeight::LifeShare ? m.hit : 2.0;
                continue;
            }
            m.toX = m.x + aimX * (flight / distance);
            m.toY = m.y + aimY * (flight / distance);
        }
        const double vx = m.toX - m.x, vy = m.toY - m.y;
        if (vx*vx + vy*vy < 0.01) continue; // stationary effects belong to the ground layer
        const double cost = weight == MissileWeight::LifeShare ? m.hit : 2.0;
        if (length == 0 || travel == 0) {
            danger += cost * LaneNearness(m,x,y);
            continue;
        }
        if (release >= stop) {
            danger += cost * LaneNearness(m,toX,toY);
            continue;
        }
        // Measure the common part of the moving leg in the missile's
        // clock. Never extend a delayed shot backwards before release.
        const double walked = release > 0 ? release / stop : 0;
        const double moving = release > 0 ? (stop - release) / (1 - release) : stop;
        const double ax = m.x - x - dx*scale*walked, ay = m.y - y - dy*scale*walked;
        const double sx = vx*moving - dx*scale*(1-walked), sy = vy*moving - dy*scale*(1-walked);
        const double square = sx*sx + sy*sy, toward = -(ax*sx + ay*sy);
        double nearest = 1.5;
        if (toward >= 0) {
            const double t = square > 0 ? std::min(1.,toward/square) : 0;
            nearest = std::hypot(ax + t*sx,ay + t*sy);
        }
        if (stop < 1) {
            const double bx = ax + sx, by = ay + sy;
            const double t = std::clamp(-(bx*vx + by*vy)/(vx*vx + vy*vy),0.,1-moving);
            if (t > 0) nearest = std::min(nearest,std::hypot(bx + t*vx,by + t*vy));
        }
        danger += cost * std::max(0.,1 - nearest/1.5);
    }
    return danger;
}

double MissileShare(const std::vector<Missile>& missiles, double x, double y) {
    double share = 0;
    for (const Missile& m : missiles) share += m.hit * LaneNearness(m, x, y);
    return share;
}

double GroundRate(const std::vector<GroundHazard>& hazards, double x, double y) {
    double rate = 0;
    const int px = (int)std::floor(x), py = (int)std::floor(y);
    for (const GroundHazard& hazard : hazards) {
        const int hx = (int)std::floor(hazard.x), hy = (int)std::floor(hazard.y);
        if (GroundCellOverlap(hazard.size, hx - px, hy - py)) rate += hazard.rate;
    }
    return rate;
}

double GroundDanger(const std::vector<GroundHazard>& hazards, double x, double y) {
    double danger = 0;
    const int px = (int)std::floor(x), py = (int)std::floor(y);
    for (const GroundHazard& hazard : hazards) {
        const int hx = (int)std::floor(hazard.x), hy = (int)std::floor(hazard.y);
        if (GroundCellOverlap(hazard.size, hx - px, hy - py)) danger += 100;
    }
    return danger;
}

bool GroundHazardClear(const std::vector<GroundHazard>& hazards, double x1, double y1, double x2, double y2) {
    if (x1 == x2 && y1 == y2) return GroundDanger(hazards, x1, y1) == 0;
    for (const GroundHazard& hazard : hazards) {
        const int hx = (int)std::floor(hazard.x), hy = (int)std::floor(hazard.y);
        for (int dy = -2; dy <= 2; ++dy) {
            for (int dx = -2; dx <= 2; ++dx) {
                if (!GroundCellOverlap(hazard.size, dx, dy)) continue;
                // Clip the segment against each expanded cell. Closed edges
                // include corner-touching cells, with work bounded by hazards.
                double begin = 0, end = 1;
                auto clip = [&](double from, double delta, int cell) {
                    if (delta == 0) return from >= cell && from <= cell + 1;
                    const double a = (cell - from) / delta, b = (cell + 1 - from) / delta;
                    begin = std::max(begin, std::min(a, b));
                    end = std::min(end, std::max(a, b));
                    return begin <= end;
                };
                if (clip(x1, x2-x1, hx+dx) && clip(y1, y2-y1, hy+dy)) return false;
            }
        }
    }
    return true;
}

namespace {

constexpr double SafeSpotDiagonal = 1.414;

bool HasVolley(const SafeSpotOptions& options) {
    return options.risk && options.volley.damage > 0 && !options.targets.empty();
}

std::vector<Threat> ProjectSafeSpotThreats(Point player, const std::vector<Threat>& threats,
    const SafeSpotSettings& settings) {
    const double px = player.x + 0.5, py = player.y + 0.5;
    std::vector<Threat> predicted = threats;
    for (Threat& t : predicted) {
        const double d = std::hypot(px - t.x, py - t.y);
        // Never projected closer than the occupied radius.
        const double step = std::min(settings.lead, d - settings.occupied);
        if (step > 0) {
            t.x += (px - t.x) / d * step;
            t.y += (py - t.y) / d * step;
        }
    }
    return predicted;
}

bool SafeSpotBodyAt(const Threat& t, int x, int y, double occupied) {
    return std::hypot(t.x - (x + 0.5), t.y - (y + 0.5)) < occupied;
}

double ThreatRateAt(const Threat& t, double x, double y) {
    const double d = std::hypot(t.x - x, t.y - y);
    return d >= t.reach ? 0.0 : t.rate * (1 - std::max(0.0, d - t.full) / std::max(0.5, t.reach - t.full));
}

double SafeSpotRateAt(const std::vector<GroundHazard>& hazards, const std::vector<Threat>& predicted, double x, double y) {
    double rate = GroundRate(hazards,x,y);
    for (const Threat& t : predicted) rate += ThreatRateAt(t,x,y);
    return rate;
}

double StandingRisk(double rate, double lane, double horizon) { return rate * horizon + lane; }
double TacticalPace(const SafeSpotSettings& settings) { return std::max(1.0,settings.pace); }

double SafeSpotCrossingLoss(double distance, double rate, double lane, double pace) {
    // Time on the destination cell, plus half a missile hit per subtile of lane.
    return distance * (rate / pace + 0.5 * lane);
}

double RiskAfterWalking(double loss, double rate, double lane, double length, double pace, double horizon) {
    return loss + rate * std::max(0.0,horizon - length / pace) + lane;
}

void SafeSpotHere(SafeSpotValues& result, Point player, const std::vector<Threat>& predicted,
    const SafeSpotOptions& options) {
    const double px = player.x + 0.5, py = player.y + 0.5;
    result.missileHere = MissileDanger(options.missiles,px,py);
    result.hazardHere = GroundDanger(options.hazards,px,py);
    if (options.risk) {
        result.riskHere = StandingRisk(SafeSpotRateAt(options.hazards,predicted,px,py),
            MissileShare(options.missiles,px,py),options.horizon);
        result.dangerHere = options.lifeWeight * result.riskHere;
    } else {
        result.dangerHere = Danger(predicted,px,py,options.reach) + result.missileHere + result.hazardHere;
    }
}

}

namespace Detail {

// The caller provides zero-filled rasters. Visit sources in input order so
// each cell accumulates the same contributions as the scalar queries.
void StampSafeSpotHazards(Point origin, int side, const SafeSpotOptions& options,
    std::vector<double>& ground, std::vector<double>& rate, std::vector<double>& lanes) {
    const int right = origin.x + side - 1, bottom = origin.y + side - 1;
    auto index = [&](int x, int y) { return size_t(y - origin.y) * side + size_t(x - origin.x); };
    for (const GroundHazard& hazard : options.hazards) {
        const int hx = int(std::floor(hazard.x)), hy = int(std::floor(hazard.y));
        const int x0 = std::max(origin.x, hx - 2), x1 = std::min(right, hx + 2);
        const int y0 = std::max(origin.y, hy - 2), y1 = std::min(bottom, hy + 2);
        for (int y = y0; y <= y1; ++y) {
            for (int x = x0; x <= x1; ++x) {
                if (!GroundCellOverlap(hazard.size, hx - x, hy - y)) continue;
                const size_t i = index(x, y);
                ground[i] += 100;
                if (options.risk) rate[i] += hazard.rate;
            }
        }
    }
    for (const Missile& m : options.missiles) {
        // A cell center with nonzero nearness lies within 1.5 of the segment,
        // including its endpoint. These bounds leave a full cell of slack
        // for fractional endpoints and rounding at supported world coordinates.
        const int x0 = std::max(origin.x, int(std::floor(std::min(m.x, m.toX))) - 2);
        const int x1 = std::min(right, int(std::floor(std::max(m.x, m.toX))) + 2);
        const int y0 = std::max(origin.y, int(std::floor(std::min(m.y, m.toY))) - 2);
        const int y1 = std::min(bottom, int(std::floor(std::max(m.y, m.toY))) + 2);
        const double weight = options.risk ? m.hit : 2.0;
        for (int y = y0; y <= y1; ++y) {
            for (int x = x0; x <= x1; ++x) {
                const double contribution = weight * LaneNearness(m, x + 0.5, y + 0.5);
                if (contribution != 0) lanes[index(x, y)] += contribution;
            }
        }
    }
}

}

struct SafeSpotSearch::Impl {
    using Entry = std::pair<double, int32_t>; // exact ordering by cost, then cell index
    using Queue = std::priority_queue<Entry, std::vector<Entry>, std::greater<Entry>>;
    enum Phase { Route, Stay, Scan, Finish, Missiles, Trace, Emit, Complete };

    const std::shared_ptr<const Grid> owner; // empty for a synchronous borrow
    const Grid& grid;
    const Point player;
    const SafeSpotSettings settings;
    const int side, originX, originY, wanted;
    const size_t cells, start, heapCapacity;
    const bool risk;
    const double pace;
    const std::vector<Missile> frozenMissiles;
    SafeSpot result;
    std::vector<double> danger, ground, rate, lane, loss, cost, length;
    std::vector<uint8_t> usable, clearance;
    std::vector<int32_t> parent;
    Queue open;
    Phase phase = Route;
    double headingX = 0, headingY = 0, initialGoalDistance = 0;
    double currentCost = 0;
    int32_t current = 0;
    int currentX = 0, currentY = 0, direction = 8;
    size_t nextCell = 0, missile = 0, pathSize = 0;
    double stayScore = 0, bestScore = 0, bestProgress = 0, penalty = 0;
    int32_t best = -1, cursor = -1, successor = -1;
    bool sectorOpen[8] = {};
    bool scoring = false;
    bool hasTarget;
    Point scoredCell, targetCell;
    GridLineWalk ray;

    Impl(const Grid& grid, Point player, const std::vector<Threat>& threats, const SafeSpotOptions& input,
        int radius, std::shared_ptr<const Grid> owner = {})
        : owner(std::move(owner)), grid(grid), player(player), settings(input),
          side(2 * radius + 1), originX(player.x - radius), originY(player.y - radius),
          wanted(std::max(1,input.clearance)), cells(size_t(side) * side),
          start(size_t(radius) * side + radius), heapCapacity(this->owner ? 8 * cells + 1 : 0),
          risk(input.risk), pace(TacticalPace(input)),
          frozenMissiles(this->owner ? input.missiles : std::vector<Missile>{}), hasTarget(input.hasTarget) {
        Prepare(threats,input);
        if (hasTarget)
            targetCell = {int(std::floor(settings.targetX)),int(std::floor(settings.targetY))};
        cost.assign(cells,1e30);
        length.assign(cells,0);
        parent.assign(cells,-1);
        if (heapCapacity) {
            // At most one successful relaxation per directed edge on a nonnegative field.
            std::vector<Entry> heap;
            heap.reserve(heapCapacity);
            open = Queue(std::greater<Entry>{},std::move(heap));
        }
        cost[start] = 0;
        open.push({0,int32_t(start)});
    }

    Point Position(int32_t i) const { return {originX + i % side,originY + i / side}; }
    void Prepare(const std::vector<Threat>& threats, const SafeSpotOptions& input);
    void AdvanceRoutes(size_t& remaining);
    void AdvanceScan(size_t& remaining);
    void BeginPenalty(Point at);
    bool AdvancePenalty(size_t& remaining);
    void ScoreCandidate(size_t i, Point at, double targetPenalty);
    void ScoreVolley(const SafeSpotOptions& input);
    void FinishSelection();
    size_t Advance(size_t maxWork, const std::vector<Missile>& missiles);
    SafeSpot Drain(const std::vector<Missile>& missiles) {
        while (phase != Complete) Advance(65536,missiles);
        return std::move(result);
    }
    void RestartAimedSelection(const SafeSpotValues& here, const std::vector<Point>& path);
};

void SafeSpotSearch::Impl::Prepare(const std::vector<Threat>& threats, const SafeSpotOptions& options) {
    auto inside = [&](int x, int y) { return x >= originX && y >= originY && x < originX + side && y < originY + side; };
    auto index = [&](int x, int y) { return size_t(y - originY) * side + size_t(x - originX); };
    if (settings.hasProgressGoal) {
        if (!(std::abs(settings.progressGoalX) <= 65535 && std::abs(settings.progressGoalY) <= 65535))
            throw std::invalid_argument("safe spot search: invalid progress goal");
        if (settings.headingX != 0 || settings.headingY != 0)
            throw std::invalid_argument("safe spot search: heading and progress goal are mutually exclusive");
        if (HasVolley(options))
            throw std::invalid_argument("safe spot search: progress goal is unavailable with active volley scoring");
        initialGoalDistance = std::hypot((player.x+0.5)-settings.progressGoalX,(player.y+0.5)-settings.progressGoalY);
    } else {
        const double headingScale = std::max(std::abs(options.headingX), std::abs(options.headingY));
        const double headingLength = headingScale > 0 && std::isfinite(headingScale)
            ? std::hypot(options.headingX / headingScale, options.headingY / headingScale) : 0;
        headingX = headingLength > 0 ? (options.headingX / headingScale) / headingLength : 0;
        headingY = headingLength > 0 ? (options.headingY / headingScale) / headingLength : 0;
    }

    const auto predicted = ProjectSafeSpotThreats(player,threats,options);

    // Per-cell danger (from predicted positions) and usability.
    danger.assign(cells,0);
    ground.assign(cells,0);
    rate.assign(risk ? cells : 0,0);
    lane.assign(risk ? cells : 0,0);
    loss.assign(risk ? cells : 0,0);
    usable.assign(cells,0);
    std::vector<uint8_t> wall(risk ? cells : 0, 0);
    Detail::StampSafeSpotHazards({originX, originY}, side, options, ground, rate, risk ? lane : danger);
    for (int y = originY; y < originY + side; ++y) {
        for (int x = originX; x < originX + side; ++x) {
            const size_t i = index(x, y);
            if (risk) {
                wall[i] = grid.Passable(x, y) ? 0 : 1;
            } else {
                danger[i] = Danger(predicted, x + 0.5, y + 0.5, options.reach) + danger[i] + ground[i];
            }
            // (Risk mode covers a wider window: bodies are stamped below instead.)
            bool occupied = false;
            for (size_t t = 0; !risk && t < threats.size() && !occupied; ++t) {
                occupied = SafeSpotBodyAt(threats[t],x,y,options.occupied)
                    || SafeSpotBodyAt(predicted[t],x,y,options.occupied);
            }
            usable[i] = grid.Passable(x, y) && !occupied && !(options.liveBlocked && options.liveBlocked(x, y)) ? 1 : 0;
        }
    }
    if (risk) {
        auto body = [&](const Threat& t) {
            const int x0 = std::max(originX, (int)std::floor(t.x - options.occupied)), x1 = std::min(originX + side - 1, (int)std::floor(t.x + options.occupied));
            const int y0 = std::max(originY, (int)std::floor(t.y - options.occupied)), y1 = std::min(originY + side - 1, (int)std::floor(t.y + options.occupied));
            for (int y = y0; y <= y1; ++y) {
                for (int x = x0; x <= x1; ++x) {
                    if (SafeSpotBodyAt(t,x,y,options.occupied)) usable[index(x, y)] = 0;
                }
            }
        };
        for (const Threat& t : threats) body(t);
        for (const Threat& t : predicted) body(t);
    }
    if (risk) {
        // Each monster is stamped on the cells within its reach, and a cell's
        // danger is what standing on it for the whole horizon would cost.
        for (const Threat& t : predicted) {
            if (t.rate <= 0) continue;
            const int x0 = std::max(originX, (int)std::floor(t.x - t.reach)), x1 = std::min(originX + side - 1, (int)std::floor(t.x + t.reach));
            const int y0 = std::max(originY, (int)std::floor(t.y - t.reach)), y1 = std::min(originY + side - 1, (int)std::floor(t.y + t.reach));
            for (int y = y0; y <= y1; ++y) {
                for (int x = x0; x <= x1; ++x) rate[index(x, y)] += ThreatRateAt(t,x + 0.5,y + 0.5);
            }
        }
        for (size_t i = 0; i < cells; ++i) danger[i] = options.lifeWeight * StandingRisk(rate[i],lane[i],options.horizon);
    }
    SafeSpotHere(result,player,predicted,options);
    // The player's own cell is always a start, even when crowded.
    usable[start] = 1;

    // Clearance: Chebyshev distance to the nearest unusable cell (capped), so a
    // route needs a corridor, not a one-subtile gap that closes as monsters move.
    const uint8_t cap = uint8_t(wanted + 1);
    clearance.assign(cells,cap);
    std::vector<int32_t> frontier;
    for (size_t i = 0; i < cells; ++i) {
        // (In risk mode the margin is from walls: what a monster's nearness
        // costs is in the cells' rates.)
        if (risk ? wall[i] != 0 : !usable[i]) {
            clearance[i] = 0;
            frontier.push_back((int32_t)i);
        }
    }
    for (uint8_t level = 1; level < cap && !frontier.empty(); ++level) {
        std::vector<int32_t> next;
        for (int32_t i : frontier) {
            const int cx = originX + i % side, cy = originY + i / side;
            for (int d = 0; d < 8; ++d) {
                const int nx = cx + Directions[d][0], ny = cy + Directions[d][1];
                if (!inside(nx, ny)) continue;
                const size_t n = index(nx, ny);
                if (clearance[n] > level) {
                    clearance[n] = level;
                    next.push_back((int32_t)n);
                }
            }
        }
        frontier.swap(next);
    }
}

void SafeSpotSearch::Impl::AdvanceRoutes(size_t& remaining) {
    // Dijkstra over usable cells. `cost` (danger-weighted) picks the route;
    // `length` (plain steps) prices the trip. Beyond the first two steps out of
    // where we stand, a route needs the full clearance.
    while (remaining) {
        if (direction == 8) {
            if (open.empty()) break;
            const auto [c, cell] = open.top();
            open.pop();
            --remaining;
            if (c > cost[cell]) continue;
            currentCost = c;
            current = cell;
            currentX = current % side;
            currentY = current / side;
            direction = 0;
        }
        const int count = int(std::min(remaining,size_t(8 - direction)));
        const int end = direction + count;
        const double c = currentCost;
        for (int d = direction; d < end; ++d) {
            const int dx = Directions[d][0], dy = Directions[d][1];
            const int nx = currentX + dx, ny = currentY + dy;
            if (nx < 0 || nx >= side || ny < 0 || ny >= side) continue;
            // With both axes in bounds, reuse the side indices for collision and fire.
            const int32_t sideX = current + dx, sideY = current + dy * side;
            const int32_t next = sideY + dx;
            if (!usable[next] || (d >= 4 && (!usable[sideX] || !usable[sideY]))) continue;
            // Escape an existing overlap, but never enter fire once clear.
            // A diagonal also sweeps its two orthogonal side cells.
            // (In risk mode fire is ground that costs: it is in the cells' rates.)
            if (!risk && ground[current] == 0 && (ground[next] > 0 || (d >= 4
                && (ground[sideX] > 0 || ground[sideY] > 0)))) continue;
            if (clearance[next] < wanted && length[current] >= 2) continue;
            const double distance = d >= 4 ? SafeSpotDiagonal : 1.0;
            // Risk mode: what crossing the cell costs her: the time on it at
            // its rate, and half a missile's hit for each subtile of its line
            // (the least term keeps equal routes short).
            const double crossing = risk ? SafeSpotCrossingLoss(distance,rate[next],lane[next],pace) : 0;
            const double step = risk
                ? distance * 0.001 + settings.lifeWeight * crossing
                : distance * (1 + 6 * danger[next]);
            if (c + step < cost[next]) {
                if (heapCapacity && open.size() == heapCapacity)
                    throw std::length_error("safe spot search heap limit");
                cost[next] = c + step;
                length[next] = length[current] + distance;
                if (risk) loss[next] = loss[current] + crossing;
                parent[next] = current;
                open.push({ c + step, next });
            }
        }
        direction = end;
        remaining -= count;
    }
    if (direction == 8 && open.empty()) phase = Stay;
}

void SafeSpotSearch::Impl::BeginPenalty(Point at) {
    scoring = true;
    scoredCell = at;
    penalty = 0;
    if (hasTarget) {
        const double d = std::hypot(settings.targetX - (at.x + 0.5), settings.targetY - (at.y + 0.5));
        if (d > settings.range) penalty += (d - settings.range) * settings.rangeWeight;
        ray.Reset(at,targetCell);
    }
}

bool SafeSpotSearch::Impl::AdvancePenalty(size_t& remaining) {
    if (hasTarget) {
        if (owner) remaining -= ray.Advance<true>(grid,remaining);
        else ray.Advance<false>(grid);
        if (!ray.Done()) return false;
        if (ray.state == GridLineWalk::Blocked) penalty += 0.25;
    }
    scoring = false;
    return true;
}

void SafeSpotSearch::Impl::ScoreVolley(const SafeSpotOptions& options) {
    // The trade: what one cast from a cell deals, what it costs her, and the
    // damage that buys before her life or mana is gone.
    const Volley& volley = options.volley;
    const size_t targetCount = options.targets.size();
    const Target* targets = options.targets.data();
    const bool fanned = volley.spread > 0;
    const bool checkPack = fanned && targetCount > 1;
    struct RelativeTarget { double x, y, distance; };
    std::vector<RelativeTarget> relativeTargets(checkPack ? targetCount : 0);
    enum class PairRange : uint8_t { Unchecked, Outside, Within };
    std::vector<PairRange> pairRanges(checkPack ? targetCount * targetCount : 0, PairRange::Unchecked);
    struct Trade { double dealt = 0, cost = 0, worth = 0, rate = 0; };
    auto dealtFrom = [&](int x, int y) {
        const double cx = x + 0.5, cy = y + 0.5;
        auto* relative = relativeTargets.data();
        if (checkPack) {
            for (size_t i = 0; i < targetCount; ++i) {
                const double dx = targets[i].x - cx, dy = targets[i].y - cy;
                relative[i] = {dx, dy, std::hypot(dx, dy)};
            }
        }
        double most = 0;
        for (size_t i = 0; i < targetCount; ++i) {
            const Target& aim = targets[i];
            const double d = checkPack ? relative[i].distance : std::hypot(aim.x - cx, aim.y - cy);
            if (d > volley.range || aim.life <= 0) continue;
            const Point at = { (int)std::floor(aim.x), (int)std::floor(aim.y) };
            if (options.sight ? !options.sight({ x, y }, at) : !LineClear(grid, { x, y }, at)) continue;
            const double share = fanned
                ? std::min(1.0, volley.spread / std::max(d, 0.1))
                    * std::max(volley.least, volley.close - volley.fall * std::max(0.0, d - volley.from))
                : 1.0;
            const double onTarget = std::min(volley.damage * share, aim.life);
            double total = onTarget;
            if (checkPack) {
                const auto& aimed = relative[i];
                auto* pairs = pairRanges.data() + i * targetCount;
                int pack = 0;
                double packLife = 0, packNear = d;
                for (size_t j = 0; j < targetCount; ++j) {
                    const Target& other = targets[j];
                    if (j == i || other.life <= 0) continue;
                    const auto& offset = relative[j];
                    const double away = offset.distance;
                    const bool ahead = away > 0 && d > 0 && away <= d + volley.packReach
                        && (offset.x * aimed.x + offset.y * aimed.y) / (away * d) >= volley.fanCos;
                    if (!ahead) {
                        // This fallback is independent of the casting cell.
                        // Cache on first use so out-of-range or occluded aims need no pair setup.
                        auto& range = pairs[j];
                        if (range == PairRange::Unchecked)
                            range = std::hypot(other.x - aim.x, other.y - aim.y) > volley.packReach
                                ? PairRange::Outside : PairRange::Within;
                        if (range == PairRange::Outside) continue;
                    }
                    ++pack;
                    packLife += other.life;
                    if (ahead) packNear = std::min(packNear, away);
                }
                if (pack > 0) {
                    const double first = std::min(d, std::max(volley.spread, packNear));
                    const double connect = std::min(1.0, volley.spread / std::max(first, 0.1) * (1 + volley.packShare * pack));
                    total += std::max(0.0, std::min(volley.damage * connect - onTarget, packLife));
                }
            }
            most = std::max(most, total);
        }
        return most;
    };
    auto tradeAt = [&](size_t i, int x, int y) {
        Trade t;
        t.dealt = dealtFrom(x, y);
        t.cost = options.safety * (loss[i] + rate[i] * volley.seconds + lane[i]);
        // Each cast spends a share of the life she may lose and a share of
        // her mana: the casts made by the time the two shares come to one.
        if (options.casts > 0 && (options.life > 0 || t.cost <= 0))
            t.worth = t.dealt / ((t.cost > 0 ? t.cost / options.life : 0) + 1 / options.casts);
        // ...less for the walk before the first of them: a spot must be worth
        // the going, and where she stands is not left for a little more.
        t.worth /= 1 + length[i] / pace / std::max(0.5, options.horizon);
        t.rate = t.dealt / (length[i] / pace + std::max(0.05, volley.seconds));
        return t;
    };
    {
        const int stride = std::max(1, options.stride);
        const Trade here = tradeAt(start, player.x, player.y);
        std::vector<std::pair<int32_t, Trade>> rated;
        double most = here.worth;
        for (size_t i = 0; i < cells; ++i) {
            if (i == start || cost[i] >= 1e30 || !usable[i] || clearance[i] < wanted) continue;
            const int x = originX + int(i % side), y = originY + int(i / side);
            // (The same subtiles wherever she stands: a lattice that moved
            // with her would offer a new spot with every step.)
            if (x % stride != 0 || y % stride != 0) continue;
            const Trade t = tradeAt(i, x, y);
            if (t.worth <= 0) continue;
            rated.push_back({ (int32_t)i, t });
            most = std::max(most, t.worth);
        }
        // Of the spots as good as the best, the one that deals soonest; she
        // stays when where she stands is one of them and none deals sooner.
        const double enough = most * (1 - options.band);
        Trade chosen = here;
        double soonest = here.worth >= enough ? here.rate : -1;
        for (const auto& entry : rated) {
            if (entry.second.worth >= enough && entry.second.rate > soonest + 1e-9) {
                soonest = entry.second.rate;
                best = entry.first;
                chosen = entry.second;
            }
        }
        double pool = 0;
        for (const Target& target : options.targets) pool += std::max(0.0, target.life);
        result.traded = true;
        result.dealtHere = here.dealt;
        result.costHere = here.cost;
        result.tradeHere = here.worth;
        result.dealtThere = chosen.dealt;
        result.costThere = chosen.cost;
        result.tradeThere = chosen.worth;
        result.won = pool > 0 && chosen.worth >= pool;
    }
    phase = Finish;
}

void SafeSpotSearch::Impl::ScoreCandidate(size_t i, Point at, double targetPenalty) {
    const int x = at.x, y = at.y;
    // An open sector: a roomy cell at least 6 away that is clearly safer than here.
    const double away = std::hypot(double(x - player.x), double(y - player.y));
    if (away >= 6 && danger[i] < result.dangerHere * 0.6) {
        const double pi = 3.14159265358979;
        const double angle = std::atan2(double(y - player.y), double(x - player.x));
        sectorOpen[int(std::floor((angle + pi) / (2 * pi) * 8)) & 7] = true;
    }
    double progress = 0;
    if (settings.hasProgressGoal) {
        if (i != start)
            progress = initialGoalDistance - std::hypot((x+0.5)-settings.progressGoalX,(y+0.5)-settings.progressGoalY);
    } else {
        progress = (x - player.x) * headingX + (y - player.y) * headingY;
    }
    const double cellDanger = risk
        ? settings.lifeWeight * RiskAfterWalking(loss[i],rate[i],lane[i],length[i],pace,settings.horizon)
        : danger[i];
    const double score = -(cellDanger + settings.travelWeight * length[i] + targetPenalty)
        + settings.headingWeight * progress;
    const bool better = score > bestScore + 1e-9;
    if (better || (best >= 0 && score > stayScore + 1e-9
        && std::abs(score - bestScore) <= 1e-9 && progress > bestProgress + 1e-9)) {
        if (better) bestScore = score; // Progress ties never lower the primary score anchor.
        bestProgress = progress;
        best = (int32_t)i;
    }
}

void SafeSpotSearch::Impl::AdvanceScan(size_t& remaining) {
    if (phase == Stay) {
        if (!scoring) {
            --remaining;
            BeginPenalty(player);
        }
        if (!AdvancePenalty(remaining)) return;
        stayScore = -(result.dangerHere + penalty);
        bestScore = !risk && result.hazardHere > 0 ? -1e30 : stayScore;
        phase = Scan;
    }
    while (remaining && (nextCell < cells || scoring)) {
        if (!scoring) {
            const size_t i = nextCell++;
            --remaining;
            if (cost[i] >= 1e30 || !usable[i] || clearance[i] < wanted || (!risk && ground[i] > 0)) continue;
            const Point at = Position(int32_t(i));
            if (!hasTarget) {
                ScoreCandidate(i,at,0);
                continue;
            }
            BeginPenalty(at);
        }
        if (!AdvancePenalty(remaining)) return;
        ScoreCandidate(nextCell - 1,scoredCell,penalty);
    }
    if (nextCell == cells && !scoring) phase = Finish;
}

void SafeSpotSearch::Impl::FinishSelection() {
    for (bool sector : sectorOpen) result.openSectors += sector ? 1 : 0;
    if (best < 0 || best == (int32_t)start) {
        phase = Complete;
        return;
    }
    result.found = true;
    result.spot = Position(best);
    result.dangerThere = danger[best];
    result.hazardThere = ground[best];
    if (risk) {
        result.riskThere = RiskAfterWalking(loss[best],rate[best],lane[best],length[best],pace,settings.horizon);
        result.lossThere = loss[best];
    }
    cursor = best;
    phase = Missiles;
}

size_t SafeSpotSearch::Impl::Advance(size_t maxWork, const std::vector<Missile>& missiles) {
    size_t remaining = maxWork;
    while (remaining && phase != Complete) {
        switch (phase) {
        case Route: AdvanceRoutes(remaining); break;
        case Stay:
        case Scan: AdvanceScan(remaining); break;
        case Finish:
            --remaining;
            FinishSelection();
            break;
        case Missiles:
            while (remaining && missile < missiles.size()) {
                --remaining;
                result.missileThere += MissileDangerAt(missiles[missile++],result.spot.x + 0.5,result.spot.y + 0.5);
            }
            if (missile == missiles.size()) phase = Trace;
            break;
        case Trace: {
            --remaining;
            // Reverse parent links in retired scratch, then allocate once and emit forward.
            const int32_t next = parent[cursor];
            parent[cursor] = successor;
            successor = cursor;
            cursor = next;
            ++pathSize;
            if (cursor < 0) {
                result.path.reserve(pathSize);
                cursor = successor;
                phase = Emit;
            }
            break;
        }
        case Emit:
            --remaining;
            result.path.push_back(Position(cursor));
            cursor = parent[cursor];
            if (cursor < 0) phase = Complete;
            break;
        case Complete: break;
        }
    }
    return maxWork - remaining;
}

void SafeSpotSearch::Impl::RestartAimedSelection(const SafeSpotValues& here, const std::vector<Point>& path) {
    // Reconstruction reversed just these links. Recover them from the emitted
    // route so the second endpoint can reuse the same parents without a copy.
    int32_t previous = -1;
    for (Point p : path) {
        const int32_t i = (p.y - originY) * side + (p.x - originX);
        parent[i] = previous;
        previous = i;
    }
    result = {};
    static_cast<SafeSpotValues&>(result) = here;
    for (bool& sector : sectorOpen) sector = false;
    best = cursor = successor = -1;
    nextCell = missile = pathSize = 0;
    stayScore = bestScore = bestProgress = penalty = 0;
    scoring = false;
    hasTarget = true;
    phase = Stay;
}

namespace {
int ValidateSafeSpotWindow(const Grid& grid, Point player, const SafeSpotOptions& options) {
    ValidateSearchGrid(grid);
    const int r = std::max(2,options.radius);
    if (r > 64 || int64_t(player.x) - r < INT32_MIN || int64_t(player.x) + r + 1 > INT32_MAX ||
        int64_t(player.y) - r < INT32_MIN || int64_t(player.y) + r + 1 > INT32_MAX)
        throw std::invalid_argument("safe spot search: invalid window");
    if (options.hasTarget && !(options.targetX >= INT32_MIN && options.targetX < double(INT32_MAX) + 1 &&
        options.targetY >= INT32_MIN && options.targetY < double(INT32_MAX) + 1))
        throw std::invalid_argument("safe spot search: invalid target");
    return r;
}
}

SafeSpotSearch::SafeSpotSearch(std::shared_ptr<const Grid> grid, Point player,
    const std::vector<Threat>& threats, const SafeSpotOptions& options) {
    if (!grid) throw std::invalid_argument("safe spot search: grid snapshot required");
    if (HasVolley(options)) throw std::invalid_argument("safe spot search: volley requires synchronous search");
    const int r = ValidateSafeSpotWindow(*grid,player,options);
    impl = std::make_unique<Impl>(*grid,player,threats,options,r,grid);
}

SafeSpotSearch::~SafeSpotSearch() = default;
bool SafeSpotSearch::Done() const { return impl->phase == Impl::Complete; }
size_t SafeSpotSearch::Step(size_t maxWork) { return impl->Advance(maxWork,impl->frozenMissiles); }
const SafeSpot& SafeSpotSearch::Result() const & {
    if (!Done()) throw std::logic_error("safe spot search is incomplete");
    return impl->result;
}
SafeSpot SafeSpotSearch::Result() && {
    if (!Done()) throw std::logic_error("safe spot search is incomplete");
    return std::move(impl->result);
}

SafeSpot FindSafeSpot(const Grid& grid, Point player, const std::vector<Threat>& threats, const SafeSpotOptions& options) {
    SafeSpotSearch::Impl search(grid,player,threats,options,std::max(2,options.radius));
    if (HasVolley(options)) {
        while (search.phase == SafeSpotSearch::Impl::Route) {
            size_t work = 65536;
            search.AdvanceRoutes(work);
        }
        search.ScoreVolley(options);
    }
    return search.Drain(options.missiles);
}

SafeSpotPair FindSafeSpotPair(const Grid& grid, Point player, const std::vector<Threat>& threats,
    const SafeSpotOptions& options) {
    if (!options.hasTarget || HasVolley(options)) throw std::invalid_argument("safe spot pair: non-volley aim required");
    const int radius = ValidateSafeSpotWindow(grid,player,options);
    SafeSpotSearch::Impl search(grid,player,threats,options,radius);
    const SafeSpotValues here = search.result;
    search.hasTarget = false;
    auto targetless = search.Drain(options.missiles);
    search.RestartAimedSelection(here,targetless.path);
    return {std::move(targetless),search.Drain(options.missiles)};
}

SafeLegStatus EvaluateSafeLeg(const Grid& grid, Point player, const std::vector<Threat>& threats,
    const SafeSpotOptions& options, const Point* path, size_t count, SafeLeg& result) {
    result = {};
    if (!options.risk || options.clearance != 1 || !(options.occupied >= 0) || HasVolley(options) ||
        !path || !count || count > MaxSafeLegCells)
        return SafeLegStatus::Unsupported;
    Point previous = player;
    for (size_t i = 0; i < count; ++i) {
        const Point at = path[i];
        if (at == player) return SafeLegStatus::AnchorInPath;
        if (at == previous || std::abs(int64_t(at.x) - previous.x) > 1 || std::abs(int64_t(at.y) - previous.y) > 1)
            return SafeLegStatus::NotAdjacent;
        previous = at;
    }

    const auto predicted = ProjectSafeSpotThreats(player,threats,options);
    const auto open = [&](int x, int y) {
        // Clearance 1 on the padded grid needs only the destination and side cells.
        if (!grid.Passable(x,y) || (options.liveBlocked && options.liveBlocked(x,y))) return false;
        for (const auto& t : threats) if (SafeSpotBodyAt(t,x,y,options.occupied)) return false;
        for (const auto& t : predicted) if (SafeSpotBodyAt(t,x,y,options.occupied)) return false;
        return true;
    };
    const double pace = TacticalPace(options);
    double length = 0, loss = 0, rate = 0, lane = 0;
    previous = player;
    for (size_t i = 0; i < count; ++i) {
        const Point at = path[i];
        const double x = at.x + 0.5, y = at.y + 0.5;
        if (!GroundHazardClear(options.hazards,previous.x + 0.5,previous.y + 0.5,x,y))
            return SafeLegStatus::Hazard;
        const bool diagonal = at.x != previous.x && at.y != previous.y;
        if (!open(at.x,at.y) || (diagonal && (!open(at.x,previous.y) || !open(previous.x,at.y))))
            return SafeLegStatus::Blocked;
        const double distance = diagonal ? SafeSpotDiagonal : 1.0;
        rate = SafeSpotRateAt(options.hazards,predicted,x,y);
        lane = MissileShare(options.missiles,x,y);
        loss += SafeSpotCrossingLoss(distance,rate,lane,pace);
        length += distance;
        previous = at;
    }

    auto& spot = result.spot;
    SafeSpotHere(spot,player,predicted,options);
    spot.found = true;
    spot.spot = previous;
    spot.dangerThere = options.lifeWeight * StandingRisk(rate,lane,options.horizon);
    spot.missileThere = MissileDanger(options.missiles,previous.x + 0.5,previous.y + 0.5);
    spot.hazardThere = GroundDanger(options.hazards,previous.x + 0.5,previous.y + 0.5);
    spot.riskThere = RiskAfterWalking(loss,rate,lane,length,pace,options.horizon);
    spot.lossThere = loss;
    if (!std::isfinite(spot.riskHere) || !std::isfinite(spot.riskThere) || !std::isfinite(spot.lossThere) ||
        !std::isfinite(spot.dangerHere) || !std::isfinite(spot.dangerThere)) {
        result = {};
        return SafeLegStatus::RiskUnavailable;
    }
    spot.path.reserve(count + 1);
    spot.path.push_back(player);
    spot.path.insert(spot.path.end(),path,path + count);
    result.distance = length;
    result.travelSeconds = length / pace;
    return SafeLegStatus::Legal;
}

bool FindNearest(const Grid& grid, Point start, uint16_t level, const GoalTest& isGoal, Point& result, int& distance) {
    if (!grid.Passable(start.x, start.y)) return false;

    std::vector<int32_t> steps(grid.blocked.size(), -1);
    std::vector<int32_t> queue;
    queue.reserve(4096);
    const size_t first = grid.Index(start.x, start.y);
    steps[first] = 0;
    queue.push_back((int32_t)first);
    static const int directions[8][2] = { { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 }, { 1, 1 }, { 1, -1 }, { -1, 1 }, { -1, -1 } };
    for (size_t head = 0; head < queue.size(); ++head) {
        const int32_t current = queue[head];
        const int x = grid.originX + current % grid.width, y = grid.originY + current / grid.width;
        if (isGoal(x, y)) { result = { x, y }; distance = steps[current]; return true; }
        for (const auto& d : directions) {
            const int nx = x + d[0], ny = y + d[1];
            if (!grid.Passable(nx, ny) || grid.LevelAt(nx, ny) != level) continue;
            if (d[0] && d[1] && (!grid.Passable(nx, y) || !grid.Passable(x, ny))) continue;
            const size_t next = grid.Index(nx, ny);
            if (steps[next] >= 0) continue;
            steps[next] = steps[current] + 1;
            queue.push_back((int32_t)next);
        }
    }
    return false;
}

// An unsearched region up to this many blocks counts as a pocket, in
// proportion; a region that size or larger counts 1 + PocketWeight times as far.
const double PocketBlocks = 64, PocketWeight = 4;

int64_t Work = 0;

struct ExploreSearch::Impl {
    enum class Phase {
        Initialize, Reach, Targets, InitializePatches, Exclusions,
        RegionSeeds, RegionFlood, BlockSeeds, BlockFlood, Representative, Score, Finish, Done
    };
    static constexpr int32_t Blocked = -2, Unreached = -1;

    const Grid& grid;
    const std::vector<uint8_t>& seen;
    const ExploreOptions& options;
    const Point start;
    const uint16_t level;
    const int w, h, cell;
    const size_t cells;
    size_t blocks = 0;
    int columns = 0;
    std::unique_ptr<int32_t[]> steps, queue, region, regionSizes, fill, component;
    std::unique_ptr<uint8_t[]> visited, excluded;
    ExploreChoice result;
    Phase phase = Phase::Done;

    size_t index = 0, head = 0, reached = 0, seedAt = 0, count = 0;
    int32_t seed = 0, regionCount = 0, representative = 0;
    int left = 0, top = 0, right = 0, bottom = 0;
    double sumX = 0, sumY = 0, cx = 0, cy = 0, nearest = 0;
    double headingLength = 0, bestScore = -1;

    Impl(const Grid& grid, Point start, uint16_t level, const std::vector<uint8_t>& seen, const ExploreOptions& options)
        : grid(grid), seen(seen), options(options), start(start), level(level),
          w(grid.width), h(grid.height), cell(options.cell), cells(grid.blocked.size()) {
        if (cell < 4 || cell > 40 || options.minimum < 1 || options.minimum > 1600
            || !std::isfinite(options.headingX) || !std::isfinite(options.headingY)
            || std::abs(options.headingX) > 65535 || std::abs(options.headingY) > 65535
            || options.targets.size() > 512 || options.exclude.size() > 64
            || w <= 0 || h <= 0 || int64_t(grid.originX) + w > INT32_MAX || int64_t(grid.originY) + h > INT32_MAX
            || uint64_t(w) * h != cells || cells > INT32_MAX || grid.level.size() < cells
            || seen.size() != cells || !grid.Passable(start.x, start.y)
            || grid.LevelAt(start.x, start.y) != level) return;
        columns = 1 + (w - 1) / cell;
        blocks = size_t(columns) * (1 + (h - 1) / cell);
        steps.reset(new int32_t[cells]);
        queue.reset(new int32_t[cells]);
        visited.reset(new uint8_t[cells]);
        excluded.reset(new uint8_t[blocks]);
        component.reset(new int32_t[size_t(cell) * cell]);
        if (options.organized) {
            region.reset(new int32_t[cells]);
            regionSizes.reset(new int32_t[cells]);
            fill.reset(new int32_t[cells]);
        }
        phase = Phase::Initialize;
    }

    void Initialize(size_t& work) {
        const size_t charge = std::min(work, cells - index);
        const size_t end = index + charge;
        for (; index < end; ++index)
            steps[index] = !grid.blocked[index] && grid.level[index] == level ? Unreached : Blocked;
        Work += int64_t(charge);
        work -= charge;
        if (index != cells) return;
        const auto first = int32_t(grid.Index(start.x, start.y));
        steps[first] = 0;
        queue[reached++] = first;
        index = 0;
        phase = Phase::Reach;
    }

    void Reach(size_t& work) {
        for (; work && head < reached; --work, ++head, ++Work) {
            const int32_t i = queue[head];
            result.unseen += !seen[i];
            const int x = i % w, y = i / w;
            for (const auto& d : Directions) {
                const int nx = x + d[0], ny = y + d[1];
                if (nx < 0 || nx >= w || ny < 0 || ny >= h) continue;
                const int32_t next = ny * w + nx;
                if (steps[next] != Unreached) continue;
                if (d[0] && d[1] && (steps[y * w + nx] == Blocked || steps[ny * w + x] == Blocked)) continue;
                steps[next] = steps[i] + 1;
                queue[reached++] = next;
            }
        }
        if (head == reached) phase = Phase::Targets;
    }

    void Targets(size_t& work) {
        for (; work && index < options.targets.size(); --work, ++index) {
            const auto& target = options.targets[index];
            if (!grid.Contains(target.point.x, target.point.y)) continue;
            const int distance = steps[grid.Index(target.point.x, target.point.y)];
            if (distance < 0 || (result.found && (distance > result.steps
                || (distance == result.steps && target.id >= result.id)))) continue;
            result.found = result.monster = true;
            result.id = target.id;
            result.point = target.point;
            result.steps = distance;
        }
        if (index != options.targets.size()) return;
        index = 0;
        phase = result.found ? Phase::Finish : Phase::InitializePatches;
    }

    void InitializePatches(size_t& work) {
        // Labels for unreachable cells are never read.
        for (; work && index < reached; --work, ++index) {
            const int32_t i = queue[index];
            visited[i] = 0;
            if (region) region[i] = -1;
        }
        if (index < reached) return;
        const size_t charge = std::min(work, reached + blocks - index);
        std::fill_n(excluded.get() + (index - reached), charge, uint8_t(0));
        index += charge;
        work -= charge;
        if (index != reached + blocks) return;
        index = 0;
        phase = Phase::Exclusions;
    }

    void Exclusions(size_t& work) {
        for (; work && index < options.exclude.size(); --work, ++index) {
            const Point p = options.exclude[index];
            if (grid.Contains(p.x, p.y))
                excluded[size_t((p.y - grid.originY) / cell) * columns + (p.x - grid.originX) / cell] = 1;
        }
        if (index == options.exclude.size()) {
            headingLength = std::hypot(options.headingX, options.headingY);
            phase = region ? Phase::RegionSeeds : Phase::BlockSeeds;
        }
    }

    void RegionSeeds(size_t& work) {
        while (work && seedAt < reached) {
            --work;
            const int32_t i = queue[seedAt++];
            if (seen[i] || region[i] >= 0) continue;
            fill[0] = i;
            region[i] = regionCount;
            head = 0;
            count = 1;
            phase = Phase::RegionFlood;
            return;
        }
        if (seedAt != reached) return;
        seedAt = 0;
        phase = Phase::BlockSeeds;
    }

    void RegionFlood(size_t& work) {
        // Regions are four-connected unseen cells, regardless of block exclusions.
        for (; work && head < count; --work, ++head, ++Work) {
            const int32_t i = fill[head];
            const int x = i % w, y = i / w;
            for (int d = 0; d < 4; ++d) {
                const int nx = x + Directions[d][0], ny = y + Directions[d][1];
                if (nx < 0 || nx >= w || ny < 0 || ny >= h) continue;
                const int32_t next = ny * w + nx;
                if (steps[next] < 0 || seen[next] || region[next] >= 0) continue;
                region[next] = regionCount;
                fill[count++] = next;
            }
        }
        if (head == count) {
            regionSizes[regionCount++] = int32_t(count);
            phase = Phase::RegionSeeds;
        }
    }

    void BlockSeeds(size_t& work) {
        while (work && seedAt < reached) {
            --work;
            seed = queue[seedAt++];
            if (seen[seed] || visited[seed]) continue;
            const int bx = seed % w / cell, by = seed / w / cell;
            if (excluded[size_t(by) * columns + bx]) continue;
            left = bx * cell;
            top = by * cell;
            right = left + std::min(w - left, cell);
            bottom = top + std::min(h - top, cell);
            visited[seed] = 1;
            component[0] = seed;
            head = 0;
            count = 1;
            sumX = sumY = 0;
            phase = Phase::BlockFlood;
            return;
        }
        if (seedAt == reached) phase = Phase::Finish;
    }

    void BlockFlood(size_t& work) {
        // Separate pockets on opposite sides of a wall within this block.
        for (; work && head < count; --work, ++head, ++Work) {
            const int32_t i = component[head];
            const int x = i % w, y = i / w;
            sumX += x;
            sumY += y;
            for (int d = 0; d < 4; ++d) {
                const int nx = x + Directions[d][0], ny = y + Directions[d][1];
                if (nx < left || nx >= right || ny < top || ny >= bottom) continue;
                const int32_t next = ny * w + nx;
                if (steps[next] < 0 || seen[next] || visited[next]) continue;
                visited[next] = 1;
                component[count++] = next;
            }
        }
        if (head != count) return;
        const int gain = int(count);
        if (gain < options.minimum) {
            phase = Phase::BlockSeeds;
            return;
        }
        cx = sumX / gain;
        cy = sumY / gain;
        representative = seed;
        nearest = HUGE_VAL;
        head = 0;
        phase = Phase::Representative;
    }

    void Represent(size_t& work) {
        for (; work && head < count; --work, ++head, ++Work) {
            const int32_t i = component[head];
            const double dx = i % w - cx, dy = i / w - cy, distance = dx * dx + dy * dy;
            if (distance < nearest || (distance == nearest && (steps[i] < steps[representative]
                || (steps[i] == steps[representative] && i < representative)))) {
                nearest = distance;
                representative = i;
            }
        }
        if (head == count) phase = Phase::Score;
    }

    void Score() {
        phase = Phase::BlockSeeds;
        const int gain = int(count);
        const Point p = {grid.originX + representative % w, grid.originY + representative / w};
        const double dx = double(p.x) - start.x, dy = double(p.y) - start.y, length = std::hypot(dx, dy);
        const double alignment = headingLength > 0 && length > 0
            ? (dx * options.headingX + dy * options.headingY) / (length * headingLength) : 0;
        double score = gain / (steps[representative] + 12.0) * (1.0 + 0.05 * alignment);
        if (region) {
            // Rank nearby pockets before the large region ahead.
            const double pocket = PocketBlocks * cell * cell;
            const double share = std::min(double(regionSizes[region[seed]]), pocket) / pocket;
            score = 1.0 / ((steps[representative] + 12.0) * (1.0 + PocketWeight * share)) * (1.0 + 0.05 * alignment);
        }
        if (score < bestScore || (score == bestScore && result.found
            && (steps[representative] > result.steps || (steps[representative] == result.steps
                && representative >= (int32_t)grid.Index(result.point.x, result.point.y))))) return;
        bestScore = score;
        result.found = true;
        result.point = p;
        result.steps = steps[representative];
        result.gain = gain;
    }

    size_t Advance(size_t maxWork) {
        size_t work = maxWork;
        while (work && phase != Phase::Done) {
            switch (phase) {
            case Phase::Initialize: Initialize(work); break;
            case Phase::Reach: Reach(work); break;
            case Phase::Targets: Targets(work); break;
            case Phase::InitializePatches: InitializePatches(work); break;
            case Phase::Exclusions: Exclusions(work); break;
            case Phase::RegionSeeds: RegionSeeds(work); break;
            case Phase::RegionFlood: RegionFlood(work); break;
            case Phase::BlockSeeds: BlockSeeds(work); break;
            case Phase::BlockFlood: BlockFlood(work); break;
            case Phase::Representative: Represent(work); break;
            case Phase::Score: Score(); --work; break;
            case Phase::Finish:
                result.total = int(reached);
                phase = Phase::Done;
                --work;
                break;
            case Phase::Done: break;
            }
        }
        return maxWork - work;
    }
};

ExploreSearch::ExploreSearch(std::shared_ptr<const Grid> grid, Point start, uint16_t level,
    std::vector<uint8_t> seen, ExploreOptions options)
    : grid(std::move(grid)), seen(std::move(seen)), options(std::move(options)) {
    if (this->grid) impl = std::make_unique<Impl>(*this->grid, start, level, this->seen, this->options);
}

ExploreSearch::~ExploreSearch() = default;

size_t ExploreSearch::Advance(size_t maxWork) { return impl ? impl->Advance(maxWork) : 0; }

bool ExploreSearch::Done() const { return !impl || impl->phase == Impl::Phase::Done; }

ExploreChoice ExploreSearch::Result() const {
    if (!Done()) throw std::logic_error("explore search is incomplete");
    return impl ? impl->result : ExploreChoice{};
}

ExploreChoice ChooseExploration(const Grid& grid, Point start, uint16_t level,
    const std::vector<uint8_t>& seen, const ExploreOptions& options) {
    ExploreSearch::Impl search(grid, start, level, seen, options);
    while (search.Advance(65536)) {}
    return search.result;
}

std::vector<Point> PlanCoverage(const Grid& grid, Point start, int cell, uint16_t level) {
    std::vector<Point> tour;
    if (cell < 2 || !grid.Passable(start.x, start.y)) return tour;
    const int w = grid.width, h = grid.height;
    const size_t cells = size_t(w) * h;

    // 1. Flood fill (4-way; diagonal steps need both side cells open anyway)
    // over a flat walkable mask: plain array lookups, linear in the grid.
    std::vector<uint8_t> reached(cells, 0);
    for (size_t i = 0; i < cells; ++i) {
        reached[i] = (!grid.blocked[i] && (!level || grid.level[i] == level)) ? 1 : 0; // 1 = walkable
    }
    Work += (int64_t)cells;
    std::vector<int32_t> queue;
    queue.reserve(cells / 4);
    const int32_t origin = (int32_t)grid.Index(start.x, start.y);
    queue.push_back(origin);
    reached[origin] = 2; // 2 = reached
    for (size_t head = 0; head < queue.size(); ++head) {
        const int32_t i = queue[head];
        const int x = i % w, y = i / w;
        if (x > 0 && reached[i - 1] == 1) { reached[i - 1] = 2; queue.push_back(i - 1); }
        if (x + 1 < w && reached[i + 1] == 1) { reached[i + 1] = 2; queue.push_back(i + 1); }
        if (y > 0 && reached[i - w] == 1) { reached[i - w] = 2; queue.push_back(i - w); }
        if (y + 1 < h && reached[i + w] == 1) { reached[i + w] = 2; queue.push_back(i + w); }
    }

    Work += 2 * (int64_t)queue.size(); // the flood above, and the pass over what it reached below
    // 2. Coverage blocks of `cell` subtiles, each represented by its reachable
    // cell nearest the block centre (integer squared distances).
    const int blocksX = (w + cell - 1) / cell, blocksY = (h + cell - 1) / cell;
    std::vector<int32_t> nodeOf(size_t(blocksX) * blocksY, -1);
    std::vector<Point> represent;
    std::vector<int> representDistance;
    for (int32_t i : queue) {
        const int x = i % w, y = i / w;
        const int bx = x / cell, by = y / cell;
        const size_t block = size_t(by) * blocksX + bx;
        const int dx = 2 * (x - bx * cell) + 1 - cell, dy = 2 * (y - by * cell) + 1 - cell;
        const int d = dx * dx + dy * dy;
        if (nodeOf[block] < 0) {
            nodeOf[block] = (int32_t)represent.size();
            represent.push_back({ grid.originX + x, grid.originY + y });
            representDistance.push_back(d);
        }
        else if (d < representDistance[nodeOf[block]]) {
            represent[nodeOf[block]] = { grid.originX + x, grid.originY + y };
            representDistance[nodeOf[block]] = d;
        }
    }
    const size_t nodes = represent.size();
    if (nodes == 0) return tour;

    // Blocks are linked when reachable ground crosses between them: only cells
    // on a block's right or bottom edge can cross, so only those are checked.
    std::vector<std::vector<int32_t>> links(nodes);
    auto link = [&](int32_t a, int32_t b) {
        if (std::find(links[a].begin(), links[a].end(), b) == links[a].end()) {
            links[a].push_back(b);
            links[b].push_back(a);
        }
    };
    for (int by = 0; by < blocksY; ++by) {
        for (int bx = 0; bx < blocksX; ++bx) {
            const int32_t a = nodeOf[size_t(by) * blocksX + bx];
            if (a < 0) continue;
            const int right = std::min(w - 1, (bx + 1) * cell - 1), bottom = std::min(h - 1, (by + 1) * cell - 1);
            if (right + 1 < w) {
                const int32_t b = nodeOf[size_t(by) * blocksX + bx + 1];
                for (int y = by * cell; b >= 0 && y <= bottom; ++y) {
                    const size_t i = size_t(y) * w + right;
                    if (reached[i] == 2 && reached[i + 1] == 2) { link(a, b); break; }
                }
            }
            if (bottom + 1 < h) {
                const int32_t b = nodeOf[size_t(by + 1) * blocksX + bx];
                for (int x = bx * cell; b >= 0 && x <= right; ++x) {
                    const size_t i = size_t(bottom) * w + x;
                    if (reached[i] == 2 && reached[i + w] == 2) { link(a, b); break; }
                }
            }
        }
    }

    // 3. Order: depth-first over the block graph from the start block. At each
    // block go next to the unvisited neighbour with the fewest unvisited
    // neighbours of its own (dead ends first, so less backtracking), keeping the
    // current heading on ties. Linear in the number of blocks.
    const size_t first = (size_t)nodeOf[size_t((start.y - grid.originY) / cell) * blocksX + (start.x - grid.originX) / cell];
    std::vector<uint8_t> visited(nodes, 0);
    std::vector<size_t> order, stack = { first };
    visited[first] = 1;
    order.push_back(first);
    auto unvisitedLinks = [&](size_t node) {
        int count = 0;
        for (int32_t next : links[node]) count += visited[next] ? 0 : 1;
        return count;
    };
    while (!stack.empty()) {
        const size_t current = stack.back();
        const int headingX = stack.size() > 1 ? represent[current].x - represent[stack[stack.size() - 2]].x : 0;
        const int headingY = stack.size() > 1 ? represent[current].y - represent[stack[stack.size() - 2]].y : 0;
        size_t best = nodes;
        int bestFree = 0;
        double bestAlign = 0;
        for (int32_t next : links[current]) {
            if (visited[next]) continue;
            const int free = unvisitedLinks((size_t)next);
            const double dx = represent[next].x - represent[current].x, dy = represent[next].y - represent[current].y;
            const double align = (dx * headingX + dy * headingY) / (std::hypot(dx, dy) * std::hypot(double(headingX), double(headingY)) + 1e-9);
            if (best == nodes || free < bestFree || (free == bestFree && align > bestAlign)) {
                best = (size_t)next;
                bestFree = free;
                bestAlign = align;
            }
        }
        if (best == nodes) {
            stack.pop_back();
            continue;
        }
        visited[best] = 1;
        order.push_back(best);
        stack.push_back(best);
    }
    // (The block graph: each block's two edges of `cell` cells, and each block once in the order.)
    Work += (int64_t)blocksX * blocksY * 2 * cell + (int64_t)order.size();
    for (size_t node : order) tour.push_back(represent[node]);
    return tour;
}

}
