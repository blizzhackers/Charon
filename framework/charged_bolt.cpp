#include "headers/charged_bolt.h"
#include <algorithm>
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

constexpr int vec[8][2] = {{1,0},{1,1},{0,1},{-1,1},{-1,0},{-1,-1},{0,-1},{1,-1}};

int NextDirection(int main, uint32_t& low, uint32_t& high) {
    // DRLGPATH_BuildRandomizedPathPoints 0x67A240 / bolts.advance.
    const uint64_t next = uint64_t(low) * 0x6AC690C5u + high;
    low = uint32_t(next);
    high = uint32_t(next >> 32);
    const int index = low % 32;
    const int turn = index == 31 ? 1 : index % 3 - 1;
    return (main + turn + 8) % 8;
}

Hit Trace(Cell origin, int main, uint32_t low, const std::vector<Cell>& cells) {
    uint32_t high = 666;
    Cell a = origin;
    double travelled = 0;
    for (int step = 0; step < 4; ++step) { // ceil(Travel/2), as bolts.volley
        const int direction = NextDirection(main, low, high);
        const Cell b = {a.x + 2 * vec[direction][0], a.y + 2 * vec[direction][1]};
        const double length = std::hypot(double(b.x - a.x), double(b.y - a.y));
        double first = -1;
        int victim = -1;
        for (size_t i = 0; i < cells.size(); ++i) {
            const double t = Meets(a, b, cells[i]);
            if (t >= 0 && (first < 0 || t < first)) { first = t; victim = int(i); }
        }
        if (first >= 0 && travelled + first * length <= Travel) {
            return {victim, travelled + first * length};
        }
        travelled += length;
        if (travelled >= Travel) break;
        a = b;
    }
    return {};
}

std::vector<Cell> Victims(const std::vector<Position>& targets) {
    std::vector<Cell> cells;
    cells.reserve(targets.size());
    for (Position target : targets) cells.push_back(Floor(target));
    return cells;
}

}

std::vector<Hit> TraceVolley(Position caster, const std::vector<Position>& targets, size_t count) {
    if (targets.empty() || targets.size() > MaxTargets || count > MaxBolts)
        throw std::invalid_argument("charged bolt count or target count outside bounds");
    const Cell origin = Floor(caster);
    const auto cells = Victims(targets);
    const int main = Direction(cells[0].x - origin.x, cells[0].y - origin.y);
    // SKILL_InitChargedBoltPath 0x5C9290: low=target x + bolt, high=666.
    const uint32_t seed = uint16_t(cells[0].x);
    std::vector<Hit> result(count);
    for (size_t bolt = 0; bolt < count; ++bolt)
        result[bolt] = Trace(origin, main, seed + uint32_t(bolt), cells);
    return result;
}

namespace {
// Observed class-56 steps are 9/16 of a subtile per update. A straight
// two-cell segment enters cells on passes 1 and 3, then snaps on 4. A
// diagonal enters both coordinates together on 2 and 4, then snaps on 6.
// No residual motion is carried through a turn. This bounds the footprint
// lookup to 13 cells per axis in the first second of flight.
struct VolleyGrid {
    static constexpr int Horizon = 25, Radius = (Horizon + 1) / 2;
    unsigned char first[2 * Radius + 1][2 * Radius + 1] = {};

    void Stamp(Cell origin, const std::vector<Cell>& cells, const std::vector<int>& sizes, size_t begin = 0) {
        for (size_t i = begin; i < cells.size(); ++i) {
            for (int dx = -1; dx <= 1; ++dx) for (int dy = -1; dy <= 1; ++dy) {
                if (sizes[i] == 2 && dx && dy) continue;
                const auto x = cells[i].x - origin.x + dx, y = cells[i].y - origin.y + dy;
                if (x < -Radius || x > Radius || y < -Radius || y > Radius) continue;
                auto& victim = first[y + Radius][x + Radius];
                if (!victim) victim = static_cast<unsigned char>(i + 1);
            }
        }
    }

    struct Contact { int victim; int frame; };
    // An optional moving primary is checked in the newly entered cell
    // before the static grid, retaining the first-row tie rule.
    Contact Follow(int main, uint32_t low, const Cell* primary = nullptr, int size = 0) const {
        const int limit = primary ? FlightWindow : Horizon;
        uint32_t high = 666;
        int x = Radius, y = Radius;
        for (int frame = 0; frame < limit;) {
            const int dir = NextDirection(main, low, high);
            const int dx = vec[dir][0], dy = vec[dir][1];
            const bool diagonal = dx && dy;
            for (int offset : {1, 3}) {
                const int at = frame + offset + int(diagonal);
                if (at > limit) return {-1, 0};
                x += dx;
                y += dy;
                if (primary) {
                    const auto a = primary[at].x - (x - Radius), b = primary[at].y - (y - Radius);
                    if (a >= -1 && a <= 1 && b >= -1 && b <= 1 && (size == 3 || !a || !b))
                        return {0, at};
                }
                const int found = first[y][x];
                if (found) return {found - 1, at};
            }
            frame += diagonal ? 6 : 4;
        }
        return {-1, 0};
    }
};

Aim FindAim(Position caster, const std::vector<Position>& targets, size_t count, bool closing,
    const std::vector<int>* sizes) {
    if (targets.empty() || targets.size() > MaxAimTargets || !count || count > MaxAimBolts)
        throw std::invalid_argument("charged bolt aim outside work bounds");
    const Cell origin = Floor(caster);
    auto cells = Victims(targets);
    const Cell target = cells[0];
    const double dx = caster.x - targets[0].x, dy = caster.y - targets[0].y;
    const double distance = std::hypot(dx, dy);
    const bool approach = closing && distance > 1.5;
    const Cell nearer = approach ? Floor({targets[0].x + dx / distance, targets[0].y + dy / distance}) : target;
    constexpr int reach = 3; // a nearby click, at most three subtiles off each axis
    auto legal = [](Cell p) { return p.x >= 0 && p.x <= 65535 && p.y >= 0 && p.y <= 65535; };
    if (!legal(origin) || !legal(target)) throw std::invalid_argument("aim must fit game coordinates");
    // Adjacent x coordinates share all but one path. Cache by direction
    // and seed for each pose, at most 2 * 8 * (24 + 6) single-bolt traces.
    struct Score { int primary = 0, total = 0; double travel = 0; };
    struct Scene {
        Cell victim;
        VolleyGrid grid;
        struct Path { int victim = -2; double travel = 0; };
        Path cache[8][MaxAimBolts + 2 * reach];
        Score direct;
    } scenes[2] = {};
    scenes[0].victim = target;
    scenes[1].victim = nearer;
    const int n = approach ? 2 : 1;
    auto score = [&](Scene& scene, Cell aim) {
        cells[0] = scene.victim;
        const int dir = Direction(aim.x - origin.x, aim.y - origin.y);
        Score value;
        for (size_t i = 0; i < count; ++i) {
            auto& path = scene.cache[dir][size_t(aim.x - target.x + reach) + i];
            if (path.victim == -2) {
                const auto seed = uint32_t(aim.x) + uint32_t(i);
                if (sizes) {
                    const auto hit = scene.grid.Follow(dir, seed);
                    path = {hit.victim, double(hit.frame)};
                } else {
                    const auto hit = Trace(origin, dir, seed, cells);
                    path = {hit.victim, hit.distance};
                }
            }
            value.primary += path.victim == 0;
            value.total += path.victim >= 0;
            if (path.victim >= 0) value.travel += path.travel;
        }
        return value;
    };
    Score direct;
    for (int i = 0; i < n; ++i) {
        auto& scene = scenes[i];
        if (sizes) {
            cells[0] = scene.victim;
            scene.grid.Stamp(origin, cells, *sizes);
        }
        scene.direct = score(scene, scene.victim);
        direct.primary += scene.direct.primary;
        direct.total += scene.direct.total;
    }
    Aim result;
    result.directPrimary = double(direct.primary) / n;
    result.directOthers = double(direct.total - direct.primary) / n;
    Score best = direct;
    int offset = 0;
    for (int x = -reach; x <= reach; ++x) for (int y = -reach; y <= reach; ++y) {
        const Cell aim{target.x + x, target.y + y};
        if (!legal(aim) || (aim.x == origin.x && aim.y == origin.y)) continue;
        Score sum;
        bool worse = false;
        for (int i = 0; i < n; ++i) {
            const Score s = score(scenes[i], aim);
            if (s.primary < scenes[i].direct.primary || s.total < scenes[i].direct.total) {
                worse = true;
                break;
            }
            sum.primary += s.primary;
            sum.total += s.total;
            sum.travel += s.travel;
        }
        const int delta = x * x + y * y;
        if (worse || sum.primary < best.primary) continue;
        if (sum.primary == best.primary) {
            if (sum.total < best.total) continue;
            if (sum.total == best.total && (!result.improved || sum.travel > best.travel ||
                (sum.travel == best.travel && delta >= offset))) continue;
        }
        best = sum;
        offset = delta;
        result.improved = true;
        result.point = {double(aim.x), double(aim.y)};
        result.primary = double(sum.primary) / n;
        result.others = double(sum.total - sum.primary) / n;
    }
    return result;
}
}

Aim AimVolley(Position caster, const std::vector<Position>& targets, size_t count, bool closing) {
    return FindAim(caster, targets, count, closing, nullptr);
}

Aim AimCellVolley(Position caster, const std::vector<Position>& targets,
    const std::vector<int>& sizes, size_t count, bool closing) {
    if (sizes.size() != targets.size()) throw std::invalid_argument("charged bolt needs one size per target");
    for (int width : sizes)
        if (width != 2 && width != 3) throw std::invalid_argument("unsupported charged bolt target size");
    return FindAim(caster, targets, count, closing, &sizes);
}

namespace {
constexpr int Offset = 6, ClickRadius = 12;
static_assert(FlightWindow <= VolleyGrid::Horizon);

// A seed depends on click X and bolt index. Consecutive columns share
// every path but one per heading. The unit cast is scored separately.
static_assert(MaxClickRadius >= Offset);
struct Scenario {
    Cell cells[FlightWindow + 1]; // relative to caster, [0] at release
    struct Hit { int8_t victim = -2, frame = 0; };
    Hit cache[8][MaxAimBolts + 2 * MaxClickRadius];
};

bool InWorld(Cell p) {
    return p.x >= 0 && p.x <= 65535 && p.y >= 0 && p.y <= 65535;
}

// The observed waypoint suffix can end or be replaced mid-cast. Compare
// following it at held speed, continuing at half speed and stopping on
// approach to melee range. These are hypotheses, not an AI forecast.
int Predict(Scenario (&scenes)[3], Cell origin, Position target, const Course& c, int release) {
    const double speed = std::hypot(c.step.x, c.step.y);
    const int n = speed > 0 ? 3 : 1;
    Position path = target, approach = target;
    int next = 0;
    const Position center{origin.x + 0.5, origin.y + 0.5};
    const bool inbound = (target.x - center.x) * c.step.x + (target.y - center.y) * c.step.y < 0;
    for (int i = 1; i <= release + FlightWindow; ++i) {
        if (next < c.count) {
            const double dx = c.points[next].x + 0.5 - path.x, dy = c.points[next].y + 0.5 - path.y;
            const double d = std::hypot(dx, dy);
            if (d <= speed) {
                path = {c.points[next].x + 0.5, c.points[next].y + 0.5};
                ++next;
            } else {
                path.x += dx * speed / d;
                path.y += dy * speed / d;
            }
        }
        const Position straight{target.x + i * c.step.x, target.y + i * c.step.y};
        if (!inbound || std::hypot(approach.x - center.x, approach.y - center.y) > 2.5) approach = straight;
        if (i < release) continue;
        const Position poses[] = {path, approach, {target.x + 0.5 * i * c.step.x, target.y + 0.5 * i * c.step.y}};
        for (int s = 0; s < n; ++s) {
            const Cell at = Floor(poses[s]);
            if (!InWorld(at)) return 0;
            scenes[s].cells[i - release] = {at.x - origin.x, at.y - origin.y};
        }
    }
    return n;
}

struct VolleyScore {
    int primary = 0, worst = int(MaxAimBolts), total = 0, time = 0;
    bool Better(const VolleyScore& other) const {
        if (primary != other.primary) return primary > other.primary;
        if (worst != other.worst) return worst > other.worst;
        if (total != other.total) return total > other.total;
        return time < other.time;
    }
};

std::vector<Cell> InterceptTargets(const std::vector<Position>& targets, const std::vector<int>& sizes,
    size_t bolts, const Course& course) {
    if (targets.empty() || targets.size() > MaxAimTargets || sizes.size() != targets.size() ||
        bolts == 0 || bolts > MaxAimBolts || course.release < 1 || course.release > 16 ||
        course.count < 0 || course.count > MaxCoursePoints ||
        course.clickRadius < 0 || course.clickRadius > MaxClickRadius ||
        !(std::abs(course.step.x) <= 2 && std::abs(course.step.y) <= 2))
        throw std::invalid_argument("charged bolt course outside work bounds");
    auto cells = Victims(targets);
    for (size_t i = 0; i < cells.size(); ++i)
        if (!InWorld(cells[i]) || (sizes[i] != 2 && sizes[i] != 3))
            throw std::invalid_argument("invalid charged bolt course target");
    for (int i = 0; i < course.count; ++i) {
        const auto p = Floor(course.points[i]);
        if (!InWorld(p) || p.x != course.points[i].x || p.y != course.points[i].y)
            throw std::invalid_argument("charged bolt course needs integer waypoints");
    }
    return cells;
}

bool SearchIntercept(Cell origin, Position primary, const std::vector<Cell>& cells,
    const std::vector<int>& sizes, size_t bolts, const Course& course, int release,
    WorkDeadline::Token deadline, PositionAims::Row& aim) {
    deadline.Check();
    Scenario scenes[3]{};
    const int n = Predict(scenes, origin, primary, course, release);
    if (!n) return false;
    VolleyGrid grid;
    grid.Stamp(origin, cells, sizes, 1);
    const Cell target = cells.front();
    const Cell center = course.clickRadius ? origin : target;
    const int extent = course.clickRadius ? course.clickRadius : Offset;
    const int radius = course.clickRadius ? course.clickRadius : ClickRadius;
    auto score = [&](const Cell* fixed) {
        VolleyScore sum;
        for (int s = 0; s < n; ++s) {
            auto& scene = scenes[s];
            const Cell delta = fixed ? Cell{fixed->x - origin.x, fixed->y - origin.y} : scene.cells[0];
            const int dir = Direction(delta.x, delta.y);
            const auto x = origin.x + delta.x;
            int hits = 0;
            for (size_t i = 0; i < bolts; ++i) {
                // The moving unit cast can seed outside the click window.
                Scenario::Hit direct;
                auto& hit = fixed ? scene.cache[dir][size_t(x - center.x + extent) + i] : direct;
                if (hit.victim == -2) {
                    const auto result = grid.Follow(dir, uint32_t(x) + uint32_t(i), scene.cells, sizes[0]);
                    hit = {int8_t(result.victim), int8_t(result.frame)};
                }
                hits += hit.victim == 0;
                sum.total += hit.victim >= 0;
                sum.time += hit.frame;
            }
            sum.primary += hits;
            sum.worst = (std::min)(sum.worst, hits);
        }
        return sum;
    };

    const auto direct = score(nullptr);
    VolleyScore best = direct;
    int64_t distance = 0;
    Cell click{};
    for (int dx = -extent; dx <= extent; ++dx) {
        deadline.Check();
        // For a fixed X, changing Y only selects one of eight headings.
        // Keep the closest click to the target among equivalent volleys.
        VolleyScore column[8];
        bool scored[8]{};
        for (int dy = -extent; dy <= extent; ++dy) {
            const Cell p{center.x + dx, center.y + dy};
            if (!InWorld(p)) continue;
            const auto x = p.x - origin.x, y = p.y - origin.y;
            if ((!x && !y) || x * x + y * y > radius * radius) continue;
            const int dir = Direction(x, y);
            if (!scored[dir]) {
                column[dir] = score(&p);
                scored[dir] = true;
            }
            const auto& candidate = column[dir];
            if (candidate.primary <= direct.primary || candidate.total < direct.total) continue;
            const auto tx = p.x - target.x, ty = p.y - target.y;
            const auto d = tx * tx + ty * ty;
            if (candidate.Better(best) || (!best.Better(candidate) && d < distance)) {
                best = candidate;
                distance = d;
                click = p;
            }
        }
    }
    deadline.Check();
    aim = {best.primary > direct.primary, double(click.x), double(click.y), double(best.primary) / n,
        double(best.total - best.primary) / n, double(direct.primary) / n, double(direct.total - direct.primary) / n};
    return true;
}
}

Aim AimIntercept(Position caster, const std::vector<Position>& targets, const std::vector<int>& sizes,
    size_t bolts, const Course& course, WorkDeadline::Token deadline) {
    const auto cells = InterceptTargets(targets, sizes, bolts, course);
    const Cell origin = Floor(caster);
    if (!InWorld(origin)) throw std::invalid_argument("charged bolt caster outside world");
    PositionAims::Row aim;
    if (!SearchIntercept(origin, targets[0], cells, sizes, bolts, course, course.release, deadline, aim) ||
        !aim.improved) return {};
    return {true, {aim.x, aim.y}, aim.primary, aim.others, aim.directPrimary, aim.directOthers};
}

PositionAims AimPositions(const CastOrigin* origins, size_t count,
    const std::vector<Position>& targets, const std::vector<int>& sizes, size_t bolts,
    const Course& course, WorkDeadline::Token deadline) {
    if (!origins || !count || count > MaxCastOrigins)
        throw std::invalid_argument("charged bolt origin count outside bounds");
    const auto cells = InterceptTargets(targets, sizes, bolts, course);
    Cell casterCells[MaxCastOrigins];
    for (size_t i = 0; i < count; ++i) {
        casterCells[i] = Floor(origins[i].point);
        if (!InWorld(casterCells[i]) || origins[i].delay < 0 || origins[i].delay > MaxCastDelay)
            throw std::invalid_argument("invalid charged bolt origin or delay");
    }
    PositionAims result{};
    for (size_t i = 0; i < count; ++i) {
        const bool supported = SearchIntercept(casterCells[i], targets[0], cells, sizes, bolts, course,
            course.release + origins[i].delay, deadline, result.rows[i]);
        if (!supported) {
            deadline.Check();
            return {};
        }
    }
    result.supported = true;
    return result;
}

}
