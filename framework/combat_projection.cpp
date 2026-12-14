#include "headers/combat_projection.h"
#include "headers/melee_geometry.h"
#include "headers/missile_path_collision.h"

#include <algorithm>
#include <array>
#include <cfenv>
#include <cmath>
#include <limits>
#include <stdexcept>
#include <utility>
#if defined(_M_X64) || (defined(_M_IX86_FP) && _M_IX86_FP >= 2) || defined(__SSE2__)
#include <xmmintrin.h>
#endif
#if defined(_M_IX86)
#include <float.h>
#endif

namespace CombatProjection {
namespace {

constexpr size_t BudgetCellQuantum = 128;
constexpr size_t BudgetRoutePointQuantum = 16;
constexpr uint32_t BudgetMissileFrameQuantum = 4;

struct ProjectionExpired {};

void CheckDeadline(const Deadline& deadline) {
    if (deadline.Expired()) throw ProjectionExpired{};
}

bool ArithmeticContext() {
    if (std::fegetround() != FE_TONEAREST) return false;
#if defined(_M_X64) || (defined(_M_IX86_FP) && _M_IX86_FP >= 2) || defined(__SSE2__)
    // Only the verified SSE2 double path is supported. Read context; never
    // change the game's rounding, flush-to-zero, or denormals-are-zero modes.
    if (_mm_getcsr() & (_MM_ROUND_MASK | _MM_FLUSH_ZERO_MASK | 0x0040U)) return false;
#if defined(_M_IX86)
    unsigned int x87 = ~0U;
    __control87_2(0, 0, &x87, nullptr);
    if ((x87 & _MCW_RC) != _RC_NEAR) return false;
#endif
    return true;
#else
    return false;
#endif
}

struct Interval { double low, high; };

Interval Rounded(double value, bool exact) {
    if (exact) return {value, value};
    return {std::nextafter(value, -std::numeric_limits<double>::infinity()),
        std::nextafter(value, std::numeric_limits<double>::infinity())};
}

Interval Sum(double a, double b) {
    const double value = a + b;
    if (!std::isfinite(value)) return Rounded(value, false);
    const double remainder = value - a;
    const double error = (a - (value - remainder)) + (b - remainder);
    return Rounded(value, error == 0);
}

// One spare binade covers threshold rounding: even immediately below this
// scale a 106-bit product's least bit is >=denorm_min, so residual zero is exact.
const double ExactResidualFloor = std::ldexp(std::numeric_limits<double>::min(), 54);

Interval Product(double a, double b) {
    const double value = a * b;
    const bool exact = a == 0 || b == 0 || a == 1 || b == 1 || a == -1 || b == -1 ||
        (std::isfinite(value) && std::abs(value) >= ExactResidualFloor && std::fma(a, b, -value) == 0);
    return Rounded(value, exact);
}

Interval Quotient(double a, double b) {
    const double value = a / b;
    const bool exact = a == 0 || b == 1 ||
        (std::isfinite(value) && std::abs(a) >= ExactResidualFloor && std::fma(-value, b, a) == 0);
    return Rounded(value, exact);
}

Interval Add(Interval a, Interval b) {
    return {Sum(a.low, b.low).low, Sum(a.high, b.high).high};
}

Interval Subtract(Interval a, Interval b) { return Add(a, {-b.high, -b.low}); }

template<class Operation> Interval Corners(Interval a, Interval b, Operation operation) {
    Interval result = {std::numeric_limits<double>::infinity(), -std::numeric_limits<double>::infinity()};
    for (double x : {a.low, a.high}) {
        for (double y : {b.low, b.high}) {
            const auto bound = operation(x, y);
            result.low = std::min(result.low, bound.low);
            result.high = std::max(result.high, bound.high);
        }
    }
    return result;
}

Interval Multiply(Interval a, Interval b) { return Corners(a, b, Product); }
Interval Divide(Interval a, Interval b) { return Corners(a, b, Quotient); }

Interval Absolute(Interval value) {
    if (value.low >= 0) return value;
    if (value.high <= 0) return {-value.high, -value.low};
    return {0, std::max(-value.low, value.high)};
}

Interval LengthBounds(Position from, Position to) {
    const Interval dx = Subtract({to.x, to.x}, {from.x, from.x});
    const Interval dy = Subtract({to.y, to.y}, {from.y, from.y});
    if (from.x == to.x) return Absolute(dy);
    if (from.y == to.y) return Absolute(dx);
    const Interval squared = Add(Multiply(dx, dx), Multiply(dy, dy));
    const auto root = [](double value) {
        value = std::max(0.0, value);
        const double result = std::sqrt(value);
        return Rounded(result, value == 0 || (value >= ExactResidualFloor && std::fma(result, result, -value) == 0));
    };
    return {std::max(0.0, root(squared.low).low), root(squared.high).high};
}

void ValidatePosition(Position p) {
    if (!std::isfinite(p.x) || !std::isfinite(p.y) ||
        std::floor(p.x) < INT32_MIN || std::floor(p.x) > INT32_MAX ||
        std::floor(p.y) < INT32_MIN || std::floor(p.y) > INT32_MAX)
        throw std::invalid_argument("combat projection: coordinates must floor to int32");
}

struct CheckContext {
    const Pathing::Grid& grid;
    const std::vector<uint8_t>& occupied;
    size_t& total;
    size_t& count;
    const Deadline& deadline;

    Reason Cell(int64_t x, int64_t y) {
        if (count >= MaxCandidateCellChecks || total >= MaxTotalCellChecks) return Reason::WorkLimit;
        if (deadline.expired && total % BudgetCellQuantum == 0) CheckDeadline(deadline);
        ++count;
        ++total;
        if (x < grid.originX || y < grid.originY ||
            x >= int64_t(grid.originX) + grid.width || y >= int64_t(grid.originY) + grid.height)
            return Reason::OutsideWindow;
        const size_t index = static_cast<size_t>(y - grid.originY) * grid.width +
            static_cast<size_t>(x - grid.originX);
        if (grid.blocked[index]) return Reason::StaticBlocked;
        if (!occupied.empty() && occupied[index]) return Reason::Occupied;
        return Reason::None;
    }
};

Reason Traverse(Position from, Position to, Position limit, CheckContext& check) {
    int64_t x = static_cast<int64_t>(std::floor(from.x));
    int64_t y = static_cast<int64_t>(std::floor(from.y));
    const int64_t endX = static_cast<int64_t>(std::floor(limit.x));
    const int64_t endY = static_cast<int64_t>(std::floor(limit.y));
    const double dx = to.x - from.x, dy = to.y - from.y;
    const int sx = dx > 0 ? 1 : -1, sy = dy > 0 ? 1 : -1;
    while (x != endX || y != endY) {
        bool stepX = x != endX, stepY = y != endY;
        if (stepX && stepY) {
            const double crossX = std::abs(double(x + (sx > 0 ? 1 : 0)) - from.x) * std::abs(dy);
            const double crossY = std::abs(double(y + (sy > 0 ? 1 : 0)) - from.y) * std::abs(dx);
            // Roundoff near a corner checks both sides conservatively. This
            // error envelope covers the subtractions/products/comparison.
            const double error = 8 * std::numeric_limits<double>::epsilon() * (crossX + crossY);
            if (crossX < crossY - error) stepY = false;
            else if (crossY < crossX - error) stepX = false;
        }
        if (stepX && stepY) {
            Reason reason = check.Cell(x + sx, y);
            if (reason != Reason::None) return reason;
            reason = check.Cell(x, y + sy);
            if (reason != Reason::None) return reason;
        }
        if (stepX) x += sx;
        if (stepY) y += sy;
        const Reason reason = check.Cell(x, y);
        if (reason != Reason::None) return reason;
    }
    return Reason::None;
}

struct Location { bool resolved; Position point; double travel; size_t segment; };

struct Route {
    std::vector<Position> points;
    std::vector<double> distance;
    std::vector<double> length;
    std::vector<Interval> cumulative, lengths;

    Route(Position start, const std::vector<Position>& path, const Deadline& deadline) : points{start} {
        for (size_t i = 0; i < path.size(); ++i) {
            if (deadline.expired && i % BudgetRoutePointQuantum == 0) CheckDeadline(deadline);
            const Position next = path[i];
            if (next.x == points.back().x && next.y == points.back().y) continue;
            points.push_back(next);
        }
        distance.push_back(0);
        cumulative.push_back({0, 0});
        for (size_t i = 1; i < points.size(); ++i) {
            if (deadline.expired && (i-1) % BudgetRoutePointQuantum == 0) CheckDeadline(deadline);
            const double nominal = std::hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y);
            length.push_back(nominal);
            auto bound = LengthBounds(points[i - 1], points[i]);
            bound.low = std::min(bound.low, nominal);
            bound.high = std::max(bound.high, nominal);
            lengths.push_back(bound);
            distance.push_back(distance.back() + nominal);
            bound = Add(cumulative.back(), bound);
            bound.low = std::min(bound.low, distance.back());
            bound.high = std::max(bound.high, distance.back());
            cumulative.push_back(bound);
        }
    }

    Location At(double pace, uint32_t frame, uint32_t commit) const {
        if (frame <= commit || points.size() == 1) return {true, points.front(), 0, 0};
        const double frames = frame - commit;
        Interval travel = Divide(Multiply({pace, pace}, {frames, frames}), {25, 25});
        travel.low = std::max(0.0, travel.low);
        if (travel.low >= cumulative.back().high)
            return {true, points.back(), distance.back(), points.size() - 1};
        for (size_t i = 1; i < points.size(); ++i) {
            if (travel.low == travel.high && cumulative[i].low == cumulative[i].high && travel.low == cumulative[i].low)
                return {true, points[i], distance[i], i};
            if (!(travel.low > cumulative[i - 1].high && travel.high < cumulative[i].low)) continue;
            if (lengths[i - 1].low <= 0 || length[i - 1] <= 0) return {false, {}, 0, 0};
            const Interval local = Subtract(travel, cumulative[i - 1]);
            const double nominalTravel = (pace * frames) / 25;
            const double nominalLocal = nominalTravel - distance[i - 1];
            Position player;
            const auto coordinate = [&](double from, double to, double& value) {
                if (from == to) { value = from; return true; }
                const Interval delta = Subtract({to, to}, {from, from});
                Interval displacement;
                if (points[i - 1].x == points[i].x || points[i - 1].y == points[i].y) {
                    displacement = to > from ? local : Interval{-local.high, -local.low};
                    value = from + (to > from ? nominalLocal : -nominalLocal);
                } else {
                    displacement = Divide(Multiply(delta, local), lengths[i - 1]);
                    value = from + ((to - from) * nominalLocal) / length[i - 1];
                }
                const Interval position = Add({from, from}, displacement);
                value = std::clamp(value, std::min(from, to), std::max(from, to));
                return std::floor(position.low) == std::floor(position.high) && std::floor(value) == std::floor(position.low);
            };
            if (!coordinate(points[i - 1].x, points[i].x, player.x) ||
                !coordinate(points[i - 1].y, points[i].y, player.y)) return {false, {}, 0, 0};
            return {true, player, nominalTravel, i};
        }
        return {false, {}, 0, 0};
    }

    Location Through(double pace, uint32_t frames, uint32_t commit, const Deadline& deadline,
        Position* trajectory = nullptr) const {
        Location endpoint = {};
        for (uint32_t frame = 0; frame <= frames; ++frame) {
            if (deadline.expired) CheckDeadline(deadline);
            endpoint = At(pace,frame,commit);
            if (!endpoint.resolved) break;
            if (trajectory) trajectory[frame] = endpoint.point;
        }
        return endpoint;
    }

    Reason Check(const Location& location, CheckContext& check) const {
        Reason reason = check.Cell(static_cast<int64_t>(std::floor(points[0].x)),
            static_cast<int64_t>(std::floor(points[0].y)));
        if (reason != Reason::None) return reason;
        for (size_t i = 1; i <= location.segment; ++i) {
            if (check.deadline.expired && (i-1) % BudgetRoutePointQuantum == 0) CheckDeadline(check.deadline);
            const Position end = i == location.segment ? location.point : points[i];
            // Keep original segment direction: a rounded partial endpoint must
            // not rotate the line used for its conservative crossed-cell checks.
            reason = Traverse(points[i - 1], points[i], end, check);
            if (reason != Reason::None) return reason;
        }
        return Reason::None;
    }
};

static_assert(MaxMissileCrossedCells == Game::Class195CellLimit, "native saved-cell limit");

MissileComparison CompareMissile(const MissilePrefix& missile, const Position* trajectory, uint32_t horizonFrames,
    size_t& crossedCellTests, const Deadline& deadline) {
    const uint32_t frames = std::min(horizonFrames, uint32_t(missile.poses.size()));
    MissileComparison result = {missile.key, frames, {}, {}};
    for (uint32_t frame = 1; frame <= frames; ++frame) {
        if (deadline.expired && (frame-1) % BudgetMissileFrameQuantum == 0) CheckDeadline(deadline);
        const Position source = missile.poses[frame - 1], player = trajectory[frame];
        if (!result.firstCoincidentFrame && std::floor(source.x) == std::floor(player.x) &&
            std::floor(source.y) == std::floor(player.y)) result.firstCoincidentFrame = frame;
        const double dx = source.x - player.x, dy = source.y - player.y;
        const double squared = dx * dx + dy * dy; // Validated coordinate span fits easily in double.
        if (!result.closest || squared < result.closest->squaredDistance)
            result.closest = MissileDistance{frame, squared};
    }
    if (!missile.crossedCells.empty()) {
        result.crossedCellFrames = frames;
        for (uint32_t frame = 1; frame <= frames; ++frame) {
            if (deadline.expired && (frame-1) % BudgetMissileFrameQuantum == 0) CheckDeadline(deadline);
            const auto& cells = missile.crossedCells[frame-1];
            if (cells.empty()) continue;
            const auto before = trajectory[frame-1], after = trajectory[frame];
            const int32_t beforeX = int32_t(std::floor(before.x)), beforeY = int32_t(std::floor(before.y));
            const int32_t afterX = int32_t(std::floor(after.x)), afterY = int32_t(std::floor(after.y));
            for (const auto& cell : cells) {
                const bool beforeOverlap = Game::Class195WidthOnePlayerOverlap(uint16_t(cell.x),uint16_t(cell.y),beforeX,beforeY);
                const bool afterOverlap = Game::Class195WidthOnePlayerOverlap(uint16_t(cell.x),uint16_t(cell.y),afterX,afterY);
                if (beforeOverlap && !result.firstOverlapBeforePlayerUpdate) result.firstOverlapBeforePlayerUpdate = frame;
                if (afterOverlap && !result.firstOverlapAfterPlayerUpdate) result.firstOverlapAfterPlayerUpdate = frame;
                crossedCellTests += 2;
            }
        }
    }
    return result;
}

}

const char* ReasonName(Reason reason) {
    switch (reason) {
    case Reason::None: return "none";
    case Reason::OutsideWindow: return "outside_window";
    case Reason::StaticBlocked: return "static_blocked";
    case Reason::Occupied: return "occupied";
    case Reason::WorkLimit: return "work_limit";
    case Reason::GeometryOverflow: return "geometry_overflow";
    case Reason::NumericalResolution: return "numerical_resolution";
    }
    return "unknown";
}

Result Project(const Pathing::Grid& grid, const std::vector<uint8_t>& occupied,
    Position start, int32_t playerSize, double pace,
    const std::vector<Candidate>& candidates, const std::vector<PendingAttack>& attacks,
    uint32_t horizonFrames, const std::vector<MissilePrefix>& missiles, Deadline deadline) try {
    if (candidates.size() > MaxCandidates || attacks.size() > MaxAttacks)
        throw std::length_error("combat projection: candidate/attack count exceeds limit");
    if (missiles.size() > MaxMissiles)
        throw std::length_error("combat projection: missile count exceeds limit");
    if (horizonFrames > MaxHorizonFrames || !std::isfinite(pace) || std::signbit(pace) || std::fpclassify(pace) == FP_ZERO ||
        playerSize < 0 || playerSize > 127)
        throw std::invalid_argument("combat projection: invalid horizon, pace, or player size");
    if (grid.width < 0 || grid.height < 0 || (grid.width == 0) != (grid.height == 0) ||
        int64_t(grid.originX) + grid.width > INT32_MAX || int64_t(grid.originY) + grid.height > INT32_MAX)
        throw std::invalid_argument("combat projection: invalid grid dimensions");
    const uint64_t cells = uint64_t(grid.width) * uint64_t(grid.height);
    if (cells > INT32_MAX) throw std::length_error("combat projection: grid exceeds indexed cell limit");
    if (grid.blocked.size() != cells || (!occupied.empty() && occupied.size() != cells))
        throw std::invalid_argument("combat projection: collision/occupancy size mismatch");
    ValidatePosition(start);
    for (size_t i = 0; i < candidates.size(); ++i) {
        const auto& candidate = candidates[i];
        if (candidate.path.size() > MaxPathPoints)
            throw std::length_error("combat projection: path point count exceeds limit");
        if (candidate.key > MaxKey || candidate.commitFrames > MaxHorizonFrames)
            throw std::invalid_argument("combat projection: candidate key/commit out of range");
        for (size_t j = 0; j < i; ++j)
            if (candidates[j].key == candidate.key)
                throw std::invalid_argument("combat projection: candidate keys must be unique");
        for (Position point : candidate.path) ValidatePosition(point);
        if (candidate.poses) {
            if (candidate.poses->size() > MaxCandidatePoseFrames)
                throw std::length_error("combat projection: candidate pose count exceeds limit");
            if (candidate.poses->size() != horizonFrames || !candidate.path.empty() || candidate.commitFrames)
                throw std::invalid_argument("combat projection: candidate requires one pose per frame with no path or commit");
            for (Position pose : *candidate.poses) ValidatePosition(pose);
        }
    }
    for (size_t i = 0; i < attacks.size(); ++i) {
        const auto& attack = attacks[i];
        if (attack.sourcePath.size() > MaxPathPoints)
            throw std::length_error("combat projection: source path point count exceeds limit");
        if (attack.key > MaxKey || attack.frame > horizonFrames || attack.sourceSize < 0 ||
            attack.sourceSize > 127 || attack.resolvedRange < 0 || attack.resolvedRange > 254 ||
            attack.sourceCommitFrames > MaxHorizonFrames || !std::isfinite(attack.sourcePace) ||
            std::signbit(attack.sourcePace) || (!attack.sourcePath.empty() && std::fpclassify(attack.sourcePace) == FP_ZERO))
            throw std::invalid_argument("combat projection: attack metadata out of range");
        for (size_t j = 0; j < i; ++j)
            if (attacks[j].key == attack.key)
                throw std::invalid_argument("combat projection: attack keys must be unique");
        ValidatePosition(attack.source);
        for (Position point : attack.sourcePath) ValidatePosition(point);
    }
    for (size_t i = 0; i < missiles.size(); ++i) {
        const auto& missile = missiles[i];
        if (missile.poses.size() > MaxMissileFrames)
            throw std::length_error("combat projection: missile pose count exceeds limit");
        if (missile.key > MaxKey || missile.poses.empty())
            throw std::invalid_argument("combat projection: invalid missile key or empty prefix");
        for (size_t j = 0; j < i; ++j)
            if (missiles[j].key == missile.key)
                throw std::invalid_argument("combat projection: missile keys must be unique");
        for (Position pose : missile.poses) ValidatePosition(pose);
        if (!missile.crossedCells.empty() && (missile.crossedCells.size() != missile.poses.size() || playerSize != 2))
            throw std::invalid_argument("combat projection: crossed cells require one list per pose and a size-X 2 player");
        for (const auto& step : missile.crossedCells) {
            if (step.size() > MaxMissileCrossedCells)
                throw std::length_error("combat projection: missile crossed cell count exceeds limit");
            for (const auto& cell : step)
                if (cell.x < 0 || cell.x > UINT16_MAX || cell.y < 0 || cell.y > UINT16_MAX)
                    throw std::invalid_argument("combat projection: missile crossed cell coordinates outside uint16 range");
        }
    }

    CheckDeadline(deadline);
    Result result{};
    result.candidates.reserve(candidates.size());
    const bool arithmeticSupported = ArithmeticContext();
    const std::vector<uint8_t> noOccupancy;
    for (const auto& candidate : candidates) {
        if (deadline.expired) CheckDeadline(deadline);
        CandidateResult projection = {candidate.key, false, Reason::WorkLimit, {}, start, 0, 0, {}, 0};
        if (!arithmeticSupported) {
            projection.reason = Reason::NumericalResolution;
            result.candidates.push_back(std::move(projection));
            continue;
        }
        if (result.cellChecks < MaxTotalCellChecks) {
            std::array<Position, MaxHorizonFrames + 1> trajectory;
            CheckContext check = {grid, occupied, result.cellChecks, projection.cellChecks, deadline};
            double distance = 0;
            if (candidate.poses) {
                trajectory[0] = start;
                projection.reason = check.Cell(int64_t(std::floor(start.x)),int64_t(std::floor(start.y)));
                for (uint32_t frame = 1; frame <= horizonFrames && projection.reason == Reason::None; ++frame) {
                    if (deadline.expired) CheckDeadline(deadline);
                    const Position from = trajectory[frame-1], pose = (*candidate.poses)[frame-1];
                    trajectory[frame] = pose;
                    projection.reason = Traverse(from,pose,pose,check);
                    distance += std::hypot(pose.x-from.x,pose.y-from.y);
                }
            } else {
                const Route route(start,candidate.path,deadline);
                const Location endpoint = route.Through(pace,horizonFrames,candidate.commitFrames,deadline,trajectory.data());
                projection.reason = endpoint.resolved ? route.Check(endpoint,check) : Reason::NumericalResolution;
                distance = endpoint.travel;
            }
            if (projection.reason == Reason::None) {
                projection.contacts.reserve(attacks.size());
                try {
                    for (const auto& attack : attacks) {
                        if (deadline.expired) CheckDeadline(deadline);
                        Position source = attack.source;
                        if (!attack.sourcePath.empty()) {
                            const Route sourceRoute(source,attack.sourcePath,deadline);
                            const Location sourceEndpoint = sourceRoute.Through(attack.sourcePace,attack.frame,attack.sourceCommitFrames,deadline);
                            if (!sourceEndpoint.resolved) { projection.reason = Reason::NumericalResolution; break; }
                            CheckContext sourceCheck = {grid,noOccupancy,result.cellChecks,projection.cellChecks,deadline};
                            projection.reason = sourceRoute.Check(sourceEndpoint,sourceCheck);
                            if (projection.reason != Reason::None) break;
                            source = sourceEndpoint.point;
                        }
                        const Position player = trajectory[attack.frame];
                        const bool inRange = MeleeGeometry::BasicGeometryInRange(
                            {static_cast<int32_t>(std::floor(source.x)), static_cast<int32_t>(std::floor(source.y)), attack.sourceSize},
                            {static_cast<int32_t>(std::floor(player.x)), static_cast<int32_t>(std::floor(player.y)), playerSize},
                            attack.resolvedRange, 3);
                        projection.contacts.push_back({attack.key, attack.frame, player, inRange});
                    }
                    if (projection.reason == Reason::None) {
                        projection.supported = true;
                        projection.end = trajectory[horizonFrames];
                        projection.distance = distance;
                        projection.missiles.reserve(missiles.size());
                        for (const auto& missile : missiles) {
                            if (deadline.expired) CheckDeadline(deadline);
                            const auto comparison = CompareMissile(missile,trajectory.data(),horizonFrames,
                                projection.crossedCellTests,deadline);
                            projection.missileComparisons += comparison.observedFrames;
                            projection.missiles.push_back(comparison);
                        }
                        result.missileComparisons += projection.missileComparisons;
                        result.crossedCellTests += projection.crossedCellTests;
                    } else projection.contacts.clear();
                } catch (const std::overflow_error&) {
                    projection.reason = Reason::GeometryOverflow;
                    projection.contacts.clear();
                }
            }
        }
        result.candidates.push_back(std::move(projection));
    }
    CheckDeadline(deadline);
    return result;
} catch (const ProjectionExpired&) {
    Result cancelled{};
    cancelled.budgetExpired = true;
    return cancelled;
}

}
