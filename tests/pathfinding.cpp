#include "headers/pathfinding.h"
#include "headers/script_collision.h"
#include "headers/script_missile_line.h"
#include "headers/script_missiles.h"
#include <cassert>
#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <limits>
#include <stdexcept>
#include <tuple>
#include <utility>

#ifdef NDEBUG
#error Build this self-check with assertions enabled.
#endif

using namespace Pathing;

// The production raster, without adding it to the public pathfinding header.
namespace Pathing::Detail {
void StampSafeSpotHazards(Point origin, int side, const SafeSpotOptions& options,
    std::vector<double>& ground, std::vector<double>& rate, std::vector<double>& lanes);
}

namespace {

auto SafeSpotFields(const SafeSpot& s) {
    return std::tie(s.found,s.spot,s.dangerHere,s.dangerThere,s.missileHere,s.missileThere,s.hazardHere,
        s.hazardThere,s.openSectors,s.riskHere,s.riskThere,s.lossThere,s.traded,s.won,s.dealtHere,
        s.dealtThere,s.costHere,s.costThere,s.tradeHere,s.tradeThere,s.path);
}

// '#' blocked, '.' open; origin offset proves world coordinates are honoured.
Grid FromRows(const char* const* rows, int height, int originX = 100, int originY = 200) {
    Grid grid;
    const int width = (int)strlen(rows[0]);
    grid.Reset(originX, originY, width, height);
    for (int y = 0; y < height; ++y) {
        for (int x = 0; x < width; ++x) {
            grid.blocked[grid.Index(originX + x, originY + y)] = rows[y][x] == '#';
            grid.level[grid.Index(originX + x, originY + y)] = rows[y][x] == '2' ? 2 : 1;
        }
    }
    return grid;
}

bool Adjacent(Point a, Point b) {
    return std::abs(a.x - b.x) <= 1 && std::abs(a.y - b.y) <= 1 && !(a == b);
}

template<class Search>
void CheckPendingPath(const Search& search) {
    bool withheld = false;
    try { search.Result(); } catch (const std::logic_error&) { withheld = true; }
    assert(withheld);
}

PassageResult BrutePassage(const PassageOptions& options, const std::vector<Point>& walls) {
    using XY = std::pair<double, double>;
    const XY start{options.startX, options.startY};
    const auto center = [](Point cell) -> XY { return {cell.x + 0.5, cell.y + 0.5}; };
    const XY goal = center(options.goal);
    const Point floor{int(std::floor(start.first)), int(std::floor(start.second))};
    const auto clear = [&](XY a, XY b, double lo, double hi) {
        // The cell-clipping oracle enumerates the blocked cells and clips in
        // normalized line parameters. It does not use the search's raster.
        for (Point wall : walls) {
            if (wall == floor) continue;
            double enter = 0, leave = 1;
            const auto clip = [&](double from, double to, int c) {
                if (from == to) return from >= c && from <= c + 1;
                const double x = (c - from) / (to - from), y = (c + 1 - from) / (to - from);
                enter = std::max(enter, std::min(x, y));
                leave = std::min(leave, std::max(x, y));
                return enter <= leave;
            };
            if (clip(a.first, b.first, wall.x) && clip(a.second, b.second, wall.y)) return false;
        }
        // Solve the physical-time quadratic together with the two interval
        // ends. This oracle evaluates the position at the vertex directly.
        const double vx = hi == lo ? 0 : (b.first - a.first) / (hi - lo);
        const double vy = hi == lo ? 0 : (b.second - a.second) / (hi - lo);
        for (size_t i = 0; i < options.diskCount; ++i) {
            const auto& disk = options.disks[i];
            const double ax = a.first - disk.x - lo * disk.vx, ay = a.second - disk.y - lo * disk.vy;
            const auto safe = [&](double t) {
                return std::hypot(a.first + vx * (t - lo) - (disk.x + disk.vx * t),
                                  a.second + vy * (t - lo) - (disk.y + disk.vy * t))
                    > disk.radius + disk.pace * std::min(t, options.horizon);
            };
            if (!safe(lo) || !safe(hi)) return false;
            const double cut = std::clamp(options.horizon, lo, hi);
            if (!safe(cut)) return false;
            const double ux = vx - disk.vx, uy = vy - disk.vy;
            const double rate2 = ux * ux + uy * uy;
            const double projection = ax * ux + ay * uy;
            if (rate2 > 0 && hi > cut) {
                const double t = lo - projection / rate2;
                if (t > cut && t < hi && !safe(t)) return false;
            }
            const double coefficient = rate2 - disk.pace * disk.pace;
            if (coefficient > 0 && cut > lo) {
                const double t = lo + ((disk.radius + disk.pace * lo) * disk.pace - projection) / coefficient;
                if (t > lo && t < cut && !safe(t)) return false;
            }
        }
        return true;
    };

    const double gx = goal.first - start.first, gy = goal.second - start.second;
    const double direct = std::hypot(gx, gy);
    if (clear(start, goal, 0, direct / options.pace)) return {PassageStatus::Direct, {}, direct / options.pace};
    PassageResult best{PassageStatus::Blocked};
    double shortest = direct + options.detourSeconds * options.pace;
    for (int y = floor.y - 20; y <= floor.y + 20; ++y) {
        for (int x = floor.x - 20; x <= floor.x + 20; ++x) {
            const XY via = center({x, y});
            const double dx = via.first - start.first, dy = via.second - start.second;
            if (dx * gx + dy * gy <= 0 || (goal.first - via.first) * gx + (goal.second - via.second) * gy <= 0)
                continue;
            if (dx * gy == dy * gx) continue;
            const double a = std::hypot(dx, dy), b = std::hypot(goal.first - via.first, goal.second - via.second);
            if (a < 2.5 || b < 2.5 || a + b > shortest || (best.status == PassageStatus::Via && a + b == shortest))
                continue;
            const double t = a / options.pace;
            if (!clear(start, via, 0, t) || !clear(via, goal, t, t + b / options.pace)) continue;
            shortest = a + b;
            best = {PassageStatus::Via, {x, y}, shortest / options.pace, (shortest - direct) / options.pace};
        }
    }
    return best;
}

void CheckPassage() {
    using Status = PassageStatus;
    const GoalTest open = [](int, int) { return false; };
    const PassageOptions straight{100.5, 200.5, {110, 200}, 5, 0, 2};
    auto options = straight;
    options.startX = 100.25;
    size_t selfReads = 0;
    auto result = FindPassage(options, [&](int x, int y) {
        if (Point{x,y} == Point{100,200}) { ++selfReads; return true; }
        return false;
    });
    assert(result.status == Status::Direct && result.seconds == 2.05 && result.extraSeconds == 0);
    assert(selfReads == 0 && result.reads == 10 && result.work == 11);
    options.goal = {100, 200};
    options.startX = 100.5;
    result = FindPassage(options, open);
    assert(result.status == Status::Direct && result.seconds == 0 && result.reads == 0);

    // At five subtiles per second the diameter takes 0.8 seconds.
    // Mean price along a diameter is two thirds of the peak.
    PassageExposure risk{105.5, 200.5, 2, 3};
    options = straight;
    options.exposureCount = 1;
    assert(FindPassage(options, open).status == Status::Invalid);
    options.exposures = &risk;
    result = FindPassage(options, open);
    assert(result.status == Status::Direct && std::abs(result.exposureSeconds - 1.6) < 1e-10);
    assert(result.directExposureSeconds == result.exposureSeconds);
    options.detourSeconds = 0.5;
    result = FindPassage(options, open);
    assert(result.status == Status::Via && result.via.y != 200 && result.extraSeconds <= 0.5);
    assert(result.extraSeconds + result.exposureSeconds < *result.directExposureSeconds);
    assert(std::abs(*result.directExposureSeconds - 1.6) < 1e-10);
    const auto narrow = [](int, int y) { return y != 200; };
    result = FindPassage(options, narrow);
    assert(result.status == Status::Direct && std::abs(result.exposureSeconds - 1.6) < 1e-10);
    size_t checked = 0;
    result = FindPassage(options, [&](int, int) { ++checked; return false; }, [&] { return checked > 10; });
    assert(result.status == Status::Budget && result.reads == checked && result.seconds == 0);
    assert(result.exposureSeconds == 0 && !result.directExposureSeconds);
    // A grazing or expired hazard costs nothing. A co-moving hazard has
    // constant separation. Add two windows and cross one on the second leg.
    risk.y += 2;
    assert(FindPassage(options, open).exposureSeconds == 0);
    risk = {105.5, 200.5, 2, 3, 0, 0, 0, 0.5};
    assert(FindPassage(options, open).exposureSeconds == 0);
    options.detourSeconds = 0;
    risk = {100.5, 201.5, 2, 3, 5, 0, 0.3, 1.5};
    assert(std::abs(FindPassage(options, open).exposureSeconds - 2.7) < 1e-10);
    risk = {105.5, 205.5, 2, 3, 0, -5, 1, 2};
    assert(std::abs(FindPassage(options, open).exposureSeconds - 0.8 / std::sqrt(2.)) < 1e-10);
    PassageExposure windows[]{{100.5, 200.5, 100, 2, 0, 0, 0, .1},
                              {110.5, 200.5, 100, 3, 0, 0, 1.8, 1.9}};
    options.exposures = windows;
    options.exposureCount = 2;
    options.detourSeconds = 0.5;
    result = FindPassage(options, [](int x, int y) { return x == 105 && y == 200; });
    assert(result.status == Status::Via && !result.directExposureSeconds);
    assert(result.exposureSeconds > .499 && result.exposureSeconds <= .5);
    windows[1].end = windows[1].begin;
    assert(FindPassage(options, open).status == Status::Invalid);
    windows[1].end = 1.9;
    windows[0].cost = NAN;
    assert(FindPassage(options, open).status == Status::Invalid);
    options.exposureCount = MaxPassageDisks + 1;
    assert(FindPassage(options, open).status == Status::Invalid);

    options = straight;
    options.detourSeconds = 2;
    std::array<int, 41 * 41> reads{};
    const auto wall = [](int x, int y) { return x == 105 && y == 200; };
    result = FindPassage(options, [&](int x, int y) {
        assert(x >= 80 && x <= 120 && y >= 180 && y <= 220);
        assert(++reads[(y - 180) * 41 + x - 80] == 1);
        return wall(x, y);
    });
    assert(result.status == Status::Via && result.via == (Point{105,199}));
    assert(std::abs(result.seconds - 2 * std::sqrt(26.) / 5) < 1e-12);
    assert(std::abs(result.extraSeconds - (result.seconds - 2)) < 1e-12);
    assert(result.reads == size_t(std::count(reads.begin(), reads.end(), 1)) && result.reads < result.work);
    options.detourSeconds = 0.03;
    assert(FindPassage(options, wall).status == Status::Blocked);
    options.goal = {104,200};
    options.detourSeconds = 0.14;
    assert(FindPassage(options, [](int x, int y) { return x == 101 && y == 200; }).status == Status::Blocked);

    options = straight;
    options.startX = 100.25;
    options.startY = 200.25;
    options.goal = {104,204};
    const auto corner = [](int x, int y) { return x == 101 && y == 200; };
    assert(FindPassage(options, corner).status == Status::Blocked);
    options.startY += 1. / 65536;
    assert(FindPassage(options, corner).status == Status::Direct);
    options.startX = 101;
    options.startY = 201;
    assert(FindPassage(options, [](int x, int y) { return x == 100 && y == 200; }).status == Status::Blocked);

    PassageDisk disk{105.5,201.5,1,0};
    options = straight;
    options.disks = &disk;
    options.diskCount = 1;
    assert(FindPassage(options, open).status == Status::Blocked); // static interior tangency
    disk = {100.5,200.5,0,0};
    assert(FindPassage(options, open).status == Status::Blocked); // initial disk contact is unsafe
    disk = {102.5,204.5,2,3};
    assert(FindPassage(options, open).status == Status::Blocked); // growing disk tangent at one second
    options.horizon = 1;
    assert(FindPassage(options, open).status == Status::Blocked); // tangency at the exact split
    options.horizon = 0.99;
    assert(FindPassage(options, open).status == Status::Direct);
    options.horizon = 2;
    disk.radius = 1.99;
    assert(FindPassage(options, open).status == Status::Direct);
    disk = {105.5,202.5,0.5,2};
    assert(FindPassage(options, open).status == Status::Blocked);
    options.horizon = 0.5;
    assert(FindPassage(options, open).status == Status::Direct);

    // The detour budget allows the shortest bend on the positive side only.
    // Its second leg is safe with a fresh clock but intersects the disk once
    // the first leg's time is included. Freezing growth early makes it safe.
    const auto oneSide = [&](int x, int y) { return y < 200 || wall(x,y); };
    options.detourSeconds = 0.04;
    options.horizon = 2;
    disk = {108.5,202,0.2,0};
    result = FindPassage(options, oneSide);
    assert(result.status == Status::Via && result.via == (Point{105,201}));
    disk.pace = 0.6;
    assert(FindPassage(options, oneSide).status == Status::Blocked);
    options.horizon = 1.1;
    assert(FindPassage(options, oneSide).status == Status::Via);

    // A crossing from outside the local window, after radial growth ends.
    options = straight;
    options.horizon = .5;
    options.disks = &disk;
    options.diskCount = 1;
    disk = {105.5,230.5,.5,.5,0,-30};
    assert(FindPassage(options, open).status == Status::Blocked);
    disk.vy = 30;
    assert(FindPassage(options, open).status == Status::Direct);
    // Same velocity and a tangent after expansion. No relative movement.
    disk = {100.5,202,1,1,5,0};
    assert(FindPassage(options, open).status == Status::Blocked);
    disk.radius = .99;
    assert(FindPassage(options, open).status == Status::Direct);
    // The goal is hit at direct arrival but open at a later arrival.
    disk = {110.5,220.5,.4,0,0,-10};
    assert(FindPassage(options, open).status == Status::Blocked);
    options.detourSeconds = .8;
    assert(FindPassage(options, open).status == Status::Via);
    disk.vx = std::numeric_limits<double>::quiet_NaN();
    assert(FindPassage(options, open).status == Status::Invalid);
    disk.vx = 0;
    disk.vy = 1001;
    assert(FindPassage(options, open).status == Status::Invalid);
    disk = {};

    options = straight;
    options.pace = std::numeric_limits<double>::quiet_NaN();
    assert(FindPassage(options, open).status == Status::Invalid);
    options = straight;
    options.goal.x = std::numeric_limits<int>::max();
    assert(FindPassage(options, open).status == Status::Invalid);
    options = straight;
    options.startY = std::numeric_limits<double>::infinity();
    assert(FindPassage(options, open).status == Status::Invalid);
    options = straight;
    options.diskCount = 1;
    assert(FindPassage(options, open).status == Status::Invalid);
    options.disks = &disk;
    disk.pace = -1;
    assert(FindPassage(options, open).status == Status::Invalid);
    options.diskCount = MaxPassageDisks + 1;
    assert(FindPassage(options, open).status == Status::Invalid);

    options = straight;
    size_t callbacks = 0;
    result = FindPassage(options, [&](int, int) { ++callbacks; return false; }, [&] { return callbacks == 4; });
    assert(result.status == Status::Budget && result.reads == 4 && result.seconds == 0 && result.via == Point{});
    assert(FindPassage(options, open, [] { return true; }).work == 0);
    std::array<PassageDisk, MaxPassageDisks> disks;
    disks.fill({120.75,220.75,0,0});
    options.disks = disks.data();
    options.diskCount = disks.size();
    size_t polls = 0;
    result = FindPassage(options, open, [&] { return ++polls == 2; });
    assert(result.status == Status::Budget && result.work == 32 && result.reads == 0);
    options.goal = {116,216};
    options.detourSeconds = 60;
    result = FindPassage(options, [](int x, int y) { return std::max(std::abs(x - 116), std::abs(y - 216)) == 1; });
    assert(result.status == Status::Budget && result.work == MaxPassageWork && result.reads <= 41 * 41);
    assert(result.seconds == 0 && result.extraSeconds == 0 && result.via == Point{});
}

void CheckPassageBruteForce() {
    uint32_t random = 959901;
    const auto draw = [&](int limit) {
        random = random * 1664525u + 1013904223u;
        return int((random >> 16) % limit);
    };
    size_t routes = 0, bends = 0, blocked = 0;
    // Compare the analytic moving-disk integral with an independent
    // midpoint quadrature. Sample in absolute time, clipping only to
    // when the zone is active, on routes with and without a turn.
    for (int sample = 0; sample < 80; ++sample) {
        PassageOptions route{100.25, 200.75, {111,202}, 12, 0.42, .6};
        PassageExposure z{102. + draw(80)/10., 198. + draw(60)/10., .5 + draw(40)/10.,
            1. + draw(40)/10., draw(90)/10. - 4, draw(90)/10. - 4, draw(35)/100., .6 + draw(90)/100.};
        route.exposures = &z;
        route.exposureCount = 1;
        const auto r = FindPassage(route, [](int, int) { return false; });
        assert(r.directExposureSeconds);
        const auto integrate = [&](double ax, double ay, Point b, double t) {
            const double dx = b.x + .5 - ax, dy = b.y + .5 - ay;
            const double travel = std::hypot(dx, dy) / route.pace;
            const double start = std::max(t, z.begin), end = std::min(t + travel, z.end);
            if (start >= end) return 0.;
            const double dt = (end - start) / 4096;
            double sum = 0;
            for (int k = 0; k < 4096; ++k) {
                const double s = start + (k + .5) * dt;
                const double x = ax + dx * (s - t) / travel - (z.x + s * z.vx);
                const double y = ay + dy * (s - t) / travel - (z.y + s * z.vy);
                sum += z.cost * std::max(0., 1 - (x*x + y*y) / (z.radius * z.radius));
            }
            return sum * dt;
        };
        const double direct = integrate(route.startX, route.startY, route.goal, 0);
        assert(std::abs(direct - *r.directExposureSeconds) < 1e-5);
        if (r.status == PassageStatus::Via) {
            const double x = r.via.x + .5, y = r.via.y + .5;
            const double t = std::hypot(x - route.startX, y - route.startY) / route.pace;
            const double cost = integrate(route.startX, route.startY, r.via, 0) + integrate(x, y, route.goal, t);
            assert(std::abs(cost - r.exposureSeconds) < 1e-5);
            assert(r.extraSeconds + cost < direct + 1e-5);
        } else {
            assert(r.status == PassageStatus::Direct && r.exposureSeconds == *r.directExposureSeconds);
        }
    }
    random = 959901; // retain the original collision fixtures
    for (int sample = 0; sample < 300; ++sample) {
        auto options = PassageOptions{100.25 + draw(3) * 0.25, 200.25 + draw(3) * 0.25,
            {100 + draw(27) - 13, 200 + draw(27) - 13}, 4.5 + draw(10), draw(8) * 0.15, draw(6) * 0.3};
        std::vector<Point> walls;
        for (int i = 0; i < 15; ++i) walls.push_back({100 + draw(23) - 11, 200 + draw(23) - 11});
        std::array<PassageDisk, 4> disks;
        for (auto& disk : disks) {
            disk = {100.125 + draw(17) - 8, 200.125 + draw(17) - 8,
                0.625 + draw(6) * 0.25, draw(6) * 0.3};
            if (sample >= 100) {
                disk.vx = (draw(81) - 40) * 0.25;
                disk.vy = (draw(81) - 40) * 0.25;
            }
        }
        options.disks = disks.data();
        options.diskCount = disks.size();
        const auto expected = BrutePassage(options, walls);
        const auto actual = FindPassage(options, [&](int x, int y) {
            return std::find(walls.begin(), walls.end(), Point{x,y}) != walls.end();
        });
        assert(actual.status == expected.status && actual.via == expected.via);
        assert(std::abs(actual.seconds - expected.seconds) < 1e-12);
        assert(std::abs(actual.extraSeconds - expected.extraSeconds) < 1e-12);
        routes += actual.status == PassageStatus::Direct;
        bends += actual.status == PassageStatus::Via;
        blocked += actual.status == PassageStatus::Blocked;
    }
    assert(routes > 10 && bends > 10 && blocked > 10);
}

template<class Search>
void FinishPath(Search& search, size_t chunk, PathSearchStatus expected, const std::vector<Point>& path) {
    while (search.Status() == PathSearchStatus::Running) {
        CheckPendingPath(search);
        const uint64_t before = search.WorkDone();
        assert(search.Step(0) == PathSearchStatus::Running && search.WorkDone() == before);
        search.Step(chunk);
        assert(search.WorkDone() > before && search.WorkDone() - before <= chunk);
    }
    const uint64_t work = search.WorkDone();
    assert(search.Status() == expected && search.Result() == path);
    assert(search.Step(chunk) == expected && search.Step(0) == expected && search.WorkDone() == work);
}

void CheckResumablePath() {
    using Status = PathSearchStatus;
    const char* tieRows[] = {"...", ".#.", "..."};
    const Grid tie = FromRows(tieRows, 3);
    const Point from{100, 201}, to{102, 201};
    const GoalTest atTo = [to](int x, int y) { return Point{x, y} == to; };
    const std::vector<Point> tiedPath = {{100,201}, {100,200}, {101,200}, {102,200}, to};
    assert(FindPath(tie, from, to) == tiedPath); // equal estimates favor the smaller cell index

    const char* regionRows[] = {"...##", "..#..", ".....", "#..22"};
    const Grid region = FromRows(regionRows, 4, 0, 0);
    const Point regionHint{4, 0}; // blocked, not an admissibility test for region searches
    const GoalTest regionGoal = [&](int x, int y) { return region.LevelAt(x, y) == 2; };
    const char* cornerRows[] = {".#", "#."};
    const Grid corner = FromRows(cornerRows, 2, 0, 0);

    // The hint draws the search above the wall first. A better route to (0,2)
    // leaves an older heap entry, which is popped before the final goal.
    const GoalTest beyond = [](int x, int y) { return x == 4 && y == 3; };
    const std::vector<Point> beyondPath = {{0,0}, {1,1}, {1,2}, {2,2}, {3,2}, {4,3}};
    for (size_t chunk : {size_t(1), size_t(2), size_t(7), size_t(4096)}) {
        PathSearch tied(tie, from, atTo, to);
        FinishPath(tied, chunk, Status::Found, tiedPath);
        PathSearch regionSearch(region, {0, 0}, regionGoal, regionHint);
        const auto regionPath = FindPath(region, {0, 0}, regionGoal, regionHint);
        assert(!regionPath.empty() && region.LevelAt(regionPath.back().x, regionPath.back().y) == 2);
        FinishPath(regionSearch, chunk, Status::Found, regionPath);

        PathSearch found(region, {0, 0}, beyond, regionHint, 17);
        FinishPath(found, chunk, Status::Found, beyondPath);
        PathSearch limited(region, {0, 0}, beyond, regionHint, 16);
        FinishPath(limited, chunk, Status::Limit, {});
        assert(limited.WorkDone() == 17); // one init unit and all 16 pops, including the stale one
        assert(found.WorkDone() == 18 + 2 * beyondPath.size());

        PathSearch isolated(corner, {0, 0}, [](int x, int y) { return x == 1 && y == 1; }, {1, 1}, 1);
        FinishPath(isolated, chunk, Status::Exhausted, {}); // empty queue at the cap, no corner cut
        PathSearch atGoal(tie, to, atTo, to, 1);
        FinishPath(atGoal, chunk, Status::Found, {to});
    }
    assert(FindPath(region, {0, 0}, beyond, regionHint, 17) == beyondPath);
    assert(FindPath(region, {0, 0}, beyond, regionHint, 16).empty());
    PathSearch blocked(tie, {101, 201}, atTo, to);
    assert(blocked.Step(1) == Status::Exhausted && blocked.WorkDone() == 0 && blocked.Result().empty());
    PathSearch zero(tie, to, atTo, to, 0);
    assert(zero.Step(1) == Status::Limit && zero.WorkDone() == 0 && zero.Result().empty());
    assert(FindPath(tie, to, to, 0).empty());

    Grid line;
    line.Reset(-10, 20, 1025, 1);
    std::fill(line.blocked.begin(), line.blocked.end(), uint8_t(0));
    const Point lineStart{-10,20}, lineEnd{1014,20};
    const GoalTest end = [lineEnd](int x, int y) { return Point{x,y} == lineEnd; };
    PathSearch longRoute(line, lineStart, end, lineEnd, 1025);
    assert(longRoute.WorkDone() == 0 && longRoute.Step(5) == Status::Running && longRoute.WorkDone() == 5);
    assert(longRoute.Step(1025) == Status::Running); // goal popped at the limit, reconstruction is still pending
    CheckPendingPath(longRoute);
    assert(longRoute.Step(1025) == Status::Running); // traced, no cells emitted
    CheckPendingPath(longRoute);
    assert(longRoute.Step(1024) == Status::Running); // all but the last emitted; still not a published path
    CheckPendingPath(longRoute);
    assert(longRoute.Step(1) == Status::Found);
    const auto longPath = std::move(longRoute).Result();
    assert(longPath.size() == 1025 && longPath.front() == lineStart && longPath.back() == lineEnd);
    for (size_t i = 1; i < longPath.size(); ++i) assert(longPath[i].x == longPath[i-1].x + 1 && longPath[i].y == 20);
}

int64_t GridPathCost(const Grid& grid, Point start, Point goal, const std::vector<Point>& path) {
    if (path.empty()) return -1;
    assert(path.front() == start && path.back() == goal && grid.Passable(start.x,start.y));
    int64_t cost = 0;
    for (size_t i = 1; i < path.size(); ++i) {
        const auto from = path[i-1], to = path[i];
        assert(grid.Passable(to.x,to.y) && Adjacent(from,to));
        const bool diagonal = from.x != to.x && from.y != to.y;
        if (diagonal) assert(grid.Passable(from.x,to.y) && grid.Passable(to.x,from.y));
        cost += diagonal ? 14 : 10;
    }
    return cost;
}

void CheckReversePathSearch() {
    using Status = PathSearchStatus;
    const char* rows[] = {"...........", "..###......", "....#..##..", ".#..#......", "....#####..", "..........."};
    const Grid grid = FromRows(rows,6);
    const Point goal{110,205};
    for (size_t chunk : {size_t(1),size_t(7),size_t(256)}) {
        ReversePathSearch search(grid,{100,200},goal);
        assert(search.Step(0) == Status::Running && search.WorkDone() == 0);
        assert(search.Step(4) == Status::Running);
        CheckPendingPath(search);
        for (Point bad : {Point{102,201},Point{99,200},Point{INT32_MIN,INT32_MAX}}) {
            const uint64_t work = search.WorkDone();
            assert(search.Retarget(bad) == Status::Exhausted);
            FinishPath(search,chunk,Status::Exhausted,{});
            assert(search.WorkDone() == work);
        }
        std::vector<Point> first;
        const Point shifted{100,205};
        for (Point start : {shifted,Point{109,200},Point{100,200},goal,shifted}) {
            assert(search.Retarget(start) == Status::Running);
            while (search.Status() == Status::Running) {
                CheckPendingPath(search);
                const uint64_t before = search.WorkDone();
                search.Step(chunk);
                assert(search.WorkDone() > before && search.WorkDone()-before <= chunk);
            }
            assert(search.Status() == Status::Found);
            assert(GridPathCost(grid,start,goal,search.Result()) ==
                GridPathCost(grid,start,goal,FindPath(grid,start,goal)));
            if (start == shifted) {
                if (first.empty()) first = search.Result();
                else assert(search.Result() == first);
            }
        }
    }

    const char* cornerRows[] = {".#", "#."};
    const Grid corner = FromRows(cornerRows,2,INT32_MIN,-5);
    ReversePathSearch isolated(corner,{INT32_MIN,-5},{INT32_MIN+1,-4},1);
    FinishPath(isolated,1,Status::Exhausted,{}); // empty frontier at the cap proves the corner blocks
    assert(isolated.WorkDone() == 2);
    assert(isolated.Retarget({INT32_MIN+1,-4}) == Status::Running);
    FinishPath(isolated,1,Status::Found,{{INT32_MIN+1,-4}});
    bool rejected = false;
    try { ReversePathSearch bad(corner,{INT32_MIN,-5},{INT32_MIN+1,-5}); }
    catch (const std::invalid_argument&) { rejected = true; }
    assert(rejected);
    auto malformed = corner;
    malformed.blocked.pop_back();
    rejected = false;
    try { ReversePathSearch bad(malformed,{INT32_MIN,-5},{INT32_MIN,-5}); }
    catch (const std::invalid_argument&) { rejected = true; }
    assert(rejected);

    // The disconnected start forces all 24 pops, including three obsolete offers.
    const char* staleRows[] = {"...#.#.", "....##.", "..#..#.", ".....#.", ".....#."};
    const Grid split = FromRows(staleRows,5,0,0);
    ReversePathSearch drained(split,{6,0},{0,0},24);
    FinishPath(drained,1,Status::Exhausted,{});
    assert(drained.WorkDone() == 25);
    ReversePathSearch limited(split,{6,0},{0,0},23);
    FinishPath(limited,1,Status::Limit,{});
    assert(limited.WorkDone() == 24 && limited.Retarget({0,0}) == Status::Limit);
    assert(limited.Retarget({-1,0}) == Status::Limit && limited.Result().empty());
    ReversePathSearch zero(split,{0,0},{0,0},0);
    assert(zero.WorkDone() == 0);
    FinishPath(zero,1,Status::Limit,{});

    Grid line;
    line.Reset(-10,20,1025,1);
    std::fill(line.blocked.begin(),line.blocked.end(),uint8_t(0));
    // Moving the focus away makes the next live offer's key increase. The
    // lazy pop-and-reinsert uses the last pop, even with no cell settled.
    ReversePathSearch rekey(line,{-9,20},{-10,20},2);
    assert(rekey.Step(6) == Status::Running && rekey.WorkDone() == 6);
    assert(rekey.Retarget({-7,20}) == Status::Running);
    assert(rekey.Step(1) == Status::Limit && rekey.WorkDone() == 7);

    const Point left{-10,20}, right{1014,20};
    ReversePathSearch reused(line,left,right,1025);
    assert(reused.Step(2) == Status::Running);
    assert(reused.Retarget(left) == Status::Running && reused.WorkDone() == 2);
    assert(reused.Retarget(right) == Status::Running && reused.Retarget(left) == Status::Running);
    assert(reused.Step(3) == Status::Running && reused.WorkDone() == 5);
    assert(reused.Step(1025) == Status::Running); // settled at the cap, still awaiting trace
    assert(reused.Step(7) == Status::Running);
    CheckPendingPath(reused);
    assert(reused.Retarget(right) == Status::Running);
    const auto before = reused.WorkDone();
    FinishPath(reused,1,Status::Found,{right});
    assert(reused.WorkDone() == before+2);
    assert(reused.Retarget(left) == Status::Running);
    assert(reused.Step(1030) == Status::Running); // during the emitting pass
    CheckPendingPath(reused);
    assert(reused.Retarget(left) == Status::Running);
    const auto expected = FindPath(line,left,right);
    const auto trace = reused.WorkDone();
    FinishPath(reused,7,Status::Found,expected);
    assert(reused.WorkDone() == trace+2*expected.size());
}

void CheckPathLength() {
    assert(PathLength({}) == 0);
    assert(PathLength({{12, -9}}) == 0);
    assert(PathLength({{-4, 7}, {9, 7}}) == 13);
    assert(PathLength({{9, 7}, {9, -5}}) == 12);
    assert(std::abs(PathLength({{0, 0}, {1, 1}}) - std::sqrt(2.0)) < 1e-12);
    assert(PathLength({{-3, -4}, {0, 0}, {0, 12}, {8, 18}}) == 27);
    assert(PathLength({{2, 3}, {2, 3}, {5, 7}}) == 5);
    const int low = std::numeric_limits<int>::min(), high = std::numeric_limits<int>::max();
    const double span = double(high) - double(low);
    assert(PathLength({{low, 0}, {high, 0}}) == span);
    assert(std::abs(PathLength({{low, high}, {high, low}}) - span * std::sqrt(2.0)) < 1e-5);
}

void CheckGridMerge() {
    Grid first, later;
    first.Reset(-9,24,19,19);
    later.Reset(3,28,17,18);
    auto fill = [](Grid& grid, uint16_t label) {
        for (size_t i = 0; i < grid.blocked.size(); ++i) {
            grid.level[i] = i % 7 ? label : 0;
            grid.blocked[i] = i % 29 ? 0 : 2;
        }
    };
    fill(first,1);
    fill(later,2);
    const auto sources = [&] { return std::vector<const Grid*>{&first,&later}; };
    Grid exact;
    exact.Reset(-9,24,29,22);
    for (int y = 24; y < 46; ++y) {
        for (int x = -9; x < 20; ++x) {
            const Grid& source = later.LevelAt(x,y) ? later : first;
            const auto label = source.LevelAt(x,y);
            if (label) {
                exact.level[exact.Index(x,y)] = label;
                exact.blocked[exact.Index(x,y)] = source.blocked[source.Index(x,y)];
            }
        }
    }
    const auto batches = [](size_t cells) { return (cells+255)/256; };
    const size_t cells = exact.blocked.size();
    for (int padding : {0,1,2}) {
        GridMerge merge(sources(),padding);
        const size_t initialBytes = merge.HeapBytes();
        size_t peakBytes = initialBytes;
        assert(!merge.Done() && merge.Step(sources(),0)==0);
        bool withheld = false;
        try { std::move(merge).Result(); } catch (const std::logic_error&) { withheld = true; }
        assert(withheld);
        size_t work = 0;
        while (!merge.Done()) {
            const size_t used = merge.Step(sources(),1);
            assert(used==1);
            work += used;
            peakBytes = std::max(peakBytes,merge.HeapBytes());
        }
        assert(work==batches(cells)+batches(first.level.size())+batches(later.level.size())
            +(padding ? batches(4*cells) : 0));
        assert(merge.HeapBytes() >= initialBytes + 3*cells);
        assert(padding ? peakBytes >= merge.HeapBytes()+cells : peakBytes == merge.HeapBytes());
        auto merged = std::move(merge).Result();
        assert(merged.originX==exact.originX && merged.originY==exact.originY &&
            merged.width==exact.width && merged.height==exact.height && merged.level==exact.level);
        Grid inflated = exact;
        inflated.Inflate(padding);
        assert(merged.blocked==inflated.blocked);
        // Independent clipped Chebyshev dilation oracle, including map edges.
        for (int y = 24; y < 46; ++y) {
            for (int x = -9; x < 20; ++x) {
                bool blocked = false;
                for (int dy = -padding; dy <= padding; ++dy)
                    for (int dx = -padding; dx <= padding; ++dx)
                        if (exact.Contains(x+dx,y+dy) && !exact.Passable(x+dx,y+dy)) blocked = true;
                const uint8_t expected = padding ? uint8_t(blocked) : exact.blocked[exact.Index(x,y)];
                assert(merged.blocked[merged.Index(x,y)]==expected);
            }
        }
    }
}

void CheckGroundHazards() {
    // Exact installed 1.14d handler/type/size fixtures: blood, impact/death FX
    // must stay harmless even when they have a stationary client position.
    assert(Game::GroundFireSize(18, 2, 0, 0, 1) == 0); // blood18/19
    assert(Game::GroundFireSize(29, 1, 0, 0, 1) == 0); // fireexplode29
    assert(Game::GroundFireSize(309, 5, 1, 0, 1) == 0); // andyfirewall309
    assert(Game::GroundFireSize(653, 6, 6, 8, 1) == 0); // maker653
    for (int id : {67,69,131,230,331}) assert(Game::GroundFireSize(id, 5, 5, 3, 1) == 1);
    for (int id : {240,423,681}) assert(Game::GroundFireSize(id, 5, 5, 3, 2) == 2);
    for (int id : {104,105}) {
        assert(Game::GroundFireSize(id, 5, 1, 3, 1) == 1); // real fire's client substitutes
        assert(Game::GroundFireSize(id, 5, 1, 0, 1) == 0);
        assert(Game::GroundFireSize(id, 5, 1, 3, 2) == 0);
    }
    for (int id : {180,457,521}) assert(Game::GroundFireSize(id, 5, 1, 3, 1) == 0);
    assert(Game::GroundFireSize(69, 5, 5, 3, 0) == 0);
    assert(Game::GroundFireSize(69, 5, 5, 3, 4) == 0);
    for (int size = 1; size <= 3; ++size) {
        const std::vector<GroundHazard> hazards = {{15.8, 15.2, size}};
        for (int y = -3; y <= 3; ++y) {
            for (int x = -3; x <= 3; ++x) {
                const bool overlap = size == 1 ? std::abs(x) + std::abs(y) <= 1
                    : size == 2 ? std::abs(x) + std::abs(y) <= 2
                    : std::max(std::abs(x), std::abs(y)) <= 2 && std::abs(x) + std::abs(y) <= 3;
                assert((GroundDanger(hazards, 15.5+x, 15.5+y) > 0) == overlap);
                assert(GroundHazardClear(hazards, 15.5+x, 15.5+y, 15.5+x, 15.5+y) == !overlap);
            }
        }
    }
    assert(GroundDanger({{-0.1, -0.1, 1}}, -1.5, -0.5) > 0); // floor, not truncation
    const std::vector<GroundHazard> patch = {{15.5,15.5,1}};
    assert(!GroundHazardClear(patch, 10.5,15.5,20.5,15.5)); // safe endpoints, fire between
    assert(!GroundHazardClear(patch, 20.5,15.5,10.5,15.5));
    assert(!GroundHazardClear(patch, 14.5,14.5,15.5,13.5)); // corner touch
    assert(GroundHazardClear(patch, 14.4,14.4,15.4,13.4)); // just outside that corner
    assert(!GroundHazardClear(patch, 15.5,15.5,20.5,15.5)); // start overlap
    assert(!GroundHazardClear(patch, 10.5,15.5,15.5,15.5)); // endpoint overlap
    assert(GroundHazardClear(patch, -65535,10.5,65535,10.5)); // bounded work for long queries
    assert(!GroundHazardClear(patch, -65535,15.5,65535,15.5));
    Grid field;
    field.Reset(0, 0, 32, 32);
    std::fill(field.blocked.begin(), field.blocked.end(), uint8_t(0));
    std::fill(field.level.begin(), field.level.end(), uint16_t(1));
    SafeSpotOptions options;
    options.radius = 10;
    options.clearance = 1;
    options.hazards = {{15.5, 15.5, 2}};
    const auto escape = FindSafeSpot(field, {15,15}, {}, options);
    assert(escape.found && escape.hazardHere == 100 && escape.hazardThere == 0);
    bool clear = false;
    for (const Point& point : escape.path) {
        const bool burning = GroundDanger(options.hazards, point.x+0.5, point.y+0.5) > 0;
        assert(!clear || !burning);
        clear = !burning;
    }
    options.hazards = {{13.5,15.5,1}};
    options.hasTarget = true;
    options.targetX = 20.5;
    options.targetY = 15.5;
    options.range = 0;
    options.rangeWeight = 4;
    options.occupied = 1;
    options.lead = 0;
    const auto detour = FindSafeSpot(field, {10,15}, {{9.5,15.5,20}}, options);
    assert(detour.found && detour.spot.x > 14 && detour.hazardThere == 0);
    for (size_t i = 1; i < detour.path.size(); ++i) {
        const Point a = detour.path[i-1], b = detour.path[i];
        assert(Adjacent(a,b) && GroundDanger(options.hazards,b.x+0.5,b.y+0.5) == 0);
        if (a.x != b.x && a.y != b.y) {
            assert(GroundDanger(options.hazards,a.x+0.5,b.y+0.5) == 0);
            assert(GroundDanger(options.hazards,b.x+0.5,a.y+0.5) == 0);
        }
    }
    // Fire cannot turn a wall or a blocked diagonal into an escape route.
    std::fill(field.blocked.begin(), field.blocked.end(), uint8_t(1));
    field.blocked[field.Index(15,15)] = field.blocked[field.Index(16,16)] = 0;
    options.hasTarget = false;
    options.hazards = {{15.5,15.5,1}};
    assert(!FindSafeSpot(field,{15,15},{},options).found);
}

void CheckSafeSpotRaster() {
    const auto check = [](Point origin, int side, const SafeSpotOptions& options, bool measure = false) {
        const size_t cells = size_t(side) * side;
        std::vector<double> ground(cells), rate(options.risk ? cells : 0), lane(cells);
        std::vector<double> stampedGround(cells), stampedRate(rate.size()), stampedLane(cells);
        const auto beforeScalar = std::chrono::steady_clock::now();
        for (int y = 0; y < side; ++y) {
            for (int x = 0; x < side; ++x) {
                const size_t i = size_t(y) * side + x;
                const double cx = origin.x + x + 0.5, cy = origin.y + y + 0.5;
                ground[i] = GroundDanger(options.hazards,cx,cy);
                if (options.risk) {
                    rate[i] = GroundRate(options.hazards,cx,cy);
                    lane[i] = MissileShare(options.missiles,cx,cy);
                } else lane[i] = MissileDanger(options.missiles,cx,cy);
            }
        }
        const auto beforeStamp = std::chrono::steady_clock::now();
        Detail::StampSafeSpotHazards(origin,side,options,stampedGround,stampedRate,stampedLane);
        const auto afterStamp = std::chrono::steady_clock::now();
        assert(stampedGround == ground && stampedRate == rate && stampedLane == lane);
        if (measure) {
            const double scalarMs = std::chrono::duration<double,std::milli>(beforeStamp-beforeScalar).count();
            const double stampMs = std::chrono::duration<double,std::milli>(afterStamp-beforeStamp).count();
            std::printf("safe spot raster %dx%d: scalar %.2f ms, stamped %.2f ms\n",side,side,scalarMs,stampMs);
        }
    };
    SafeSpotOptions mixed;
    mixed.hazards = {
        {-5.2,-1.1,3,0.1}, {-0.1,-0.1,3,1e16}, {-0.1,-0.1,1,1}, {-0.1,-0.1,2,1},
        {5.9,5.9,2,0}, {65535,65535,3,0.25}, {-65535,-65535,3,0.125},
    };
    mixed.missiles = {
        {-6.5,1.5,1.5,1.5,1}, {5.5,1.5,-5.5,1.5,0.4},
        {-6.5,1.5,1.5,1.5,0x1p-53}, {-6.5,1.5,1.5,1.5,0x1p-53},
        {-1.5,-1.5,-1.45,-1.46,0.9}, {-1.5,-1.5,-1.389,-1.5,0.5},
        {0.51,5.49,2.5,5.49,0.3}, {5.3,-2.5,6.499999999,-2.5,0.2},
        {65529.5,65533.01,65535,65533.01,0.25}, {-65529.5,-65533.01,-65535,-65533.01,0.125},
    };
    for (bool risk : {false,true}) {
        mixed.risk = risk;
        check({-5,-5},11,mixed);
        check({65529,65529},11,mixed);
        check({-65539,-65539},11,mixed);
        SafeSpotOptions empty;
        empty.risk = risk;
        check({-2,-2},5,empty);
    }

    // Maximum Lua window and source counts, with short lanes in different
    // directions and a long diagonal whose box covers the entire window.
    SafeSpotOptions dense;
    dense.risk = true;
    const Point origin{12000,5000};
    constexpr int side = 129;
    for (int i = 0; i < 128; ++i)
        dense.hazards.push_back({origin.x + (i % 16) * 8 - 0.25,origin.y + (i / 16) * 17 + 0.75,
            1 + i % 3,0.015 * (i % 11)});
    for (int i = 0; i < 63; ++i) {
        const double x = origin.x + (i % 9) * 14 + 0.125, y = origin.y + (i / 9) * 17 + 0.875;
        dense.missiles.push_back({x,y,x + (i % 2 == 0 ? 12 : -12),y + (i % 3 - 1) * 8,0.125});
    }
    dense.missiles.push_back({origin.x - 0.5,origin.y - 0.5,origin.x + side + 0.5,origin.y + side + 0.5,0.25});
    check(origin,side,dense,true);
    const size_t scalarChecks = size_t(side) * side * (2 * dense.hazards.size() + dense.missiles.size());
    const size_t maxStampedChecks = 25 * dense.hazards.size() + 63 * 17 * 13 + size_t(side) * side;
    std::printf("safe spot raster source/cell checks: scalar %zu, stamped at most %zu\n",scalarChecks,maxStampedChecks);
}

void CheckMissileSightCache() {
    using ScriptMap::MissileCellCache;
    using ScriptMap::MissileLine;
    std::vector<Point> cells;
    auto clear = [&](int x, int y) { cells.push_back({x,y}); return false; };
    assert(MissileLine({-3,-1},{1,1},clear));
    assert(cells==std::vector<Point>({{-2,-1},{-1,0},{0,0}}));
    cells.clear();
    assert(MissileLine({1,1},{-3,-1},clear));
    assert(cells==std::vector<Point>({{0,1},{-1,0},{-2,0}}));
    int cap = 0;
    assert(MissileLine({-140,0},{250,0},[&](int x, int) { ++cap; return x==117; }) && cap==256);
    assert(!MissileLine({-140,0},{250,0},[](int x, int) { return x==116; }));

    // Model the original room seed and an adjacent room, with a missing
    // grid cell and an actor bit that blocks motion but not missiles.
    const auto checkMissile = [](int x, int y) {
        if (x < -7 || x > 2 || y < -2 || y > 2 || (x == 2 && y == 1)) return uint32_t(0x27);
        const uint32_t bits = x == -1 && y == 0 ? 4 : x == -3 && y == 1 ? 0x1080 : 0;
        return bits & 4;
    };
    const struct { Point from, to; bool clear; } rays[] = {
        {{-7,0},{-1,0},true}, {{-1,0},{-7,0},true}, {{-7,0},{2,0},false},
        {{-6,-3},{1,-3},false}, {{-7,1},{3,1},false}, {{-7,2},{3,2},true},
        {{-7,2},{4,2},false}, {{-1,0},{-1,0},true},
    };
    MissileCellCache cache({-3,0},3);
    std::vector<Point> raw, cached;
    for (int repeat = 0; repeat < 3; ++repeat) {
        for (const auto& ray : rays) {
            assert(MissileLine(ray.from,ray.to,[&](int x,int y) {
                raw.push_back({x,y}); return checkMissile(x,y)!=0;
            })==ray.clear);
            assert(MissileLine(ray.from,ray.to,[&](int x,int y) {
                return cache.BlockedAt(x,y,[&](int cx,int cy) {
                    cached.push_back({cx,cy}); return checkMissile(cx,cy)!=0;
                });
            })==ray.clear);
        }
    }
    std::vector<Point> expected;
    for (const auto& p : raw) {
        const bool inWindow = p.x>=-6 && p.x<=0 && p.y>=-3 && p.y<=3;
        if (!inWindow || std::find(expected.begin(),expected.end(),p)==expected.end()) expected.push_back(p);
    }
    assert(cached==expected && cached.size()<raw.size());
    std::printf("missile rays: %zu -> %zu collision queries\n",raw.size(),cached.size());

    const Point player{-20,-16};
    Grid grid;
    grid.Reset(-40,-36,41,41);
    std::fill(grid.blocked.begin(),grid.blocked.end(),uint8_t(0));
    SafeSpotOptions options;
    options.risk=true;
    options.radius=16;
    options.stride=1;
    options.clearance=1;
    options.volley={34,0.55,22,4,0.78,5.5,0.22,0.15,0.5,3.5,0.8};
    options.casts=9;
    options.hazards={{-19.5,-15.5,2,0.1}};
    for (int i=0;i<24;++i)
        options.targets.push_back({player.x+2.25+(i%6)*3.05,player.y-5.75+(i/6)*2.45,13.0+i%5});
    struct Trace {
        size_t calls=0;
        std::vector<Point> movement;
        std::vector<std::tuple<Point,Point,bool>> rays;
    } scalar, memoized;
    auto search = [&](Trace& trace, bool memoize) {
        MissileCellCache window(player,options.radius);
        options.liveBlocked = [&](int x,int y) {
            trace.movement.push_back({x,y}); return x==-12 && y==-14;
        };
        const auto blocked = [&](int x,int y) {
            ++trace.calls;
            return x>0 || x<-39 || y<-33 || y>3 || (x==-10 && y<-13);
        };
        options.sight = [&](Point a,Point b) {
            const bool sees = MissileLine(a,b,[&](int x,int y) {
                return memoize ? window.BlockedAt(x,y,blocked) : blocked(x,y);
            });
            trace.rays.emplace_back(a,b,sees);
            return sees;
        };
        auto result = FindSafeSpot(grid,player,{},options);
        options.sight = nullptr;
        options.liveBlocked = nullptr;
        return result;
    };
    const auto before = search(scalar,false), after = search(memoized,true);
    assert(before.found && before.traded && SafeSpotFields(before)==SafeSpotFields(after));
    assert(scalar.movement==memoized.movement && scalar.rays==memoized.rays);
    assert(scalar.rays.size()>1000 && memoized.calls<scalar.calls);
    std::printf("dense volley sight: %zu rays, %zu -> %zu collision queries\n",
        scalar.rays.size(),scalar.calls,memoized.calls);
}

void CheckSafeSpotContinuation() {
    auto grid = std::make_shared<Grid>();
    grid->Reset(-2,-2,5,5);
    for (int x = 0; x <= 2; ++x) grid->blocked[grid->Index(x,0)] = 0;
    assert(!LineClear(*grid,{0,0},{INT32_MIN,INT32_MAX}));
    SafeSpotOptions options;
    options.radius = 2;
    options.risk = true;
    options.clearance = 1;
    options.headingX = options.headingWeight = 1;
    options.travelWeight = 0;
    options.hasTarget = true;
    options.targetX = 2.25;
    options.targetY = 0.5;
    const auto expected = FindSafeSpot(*grid,{0,0},{},options);
    assert(expected.found && (expected.path==std::vector<Point>{{0,0},{1,0},{2,0}}));
    size_t occupancyReads = 0;
    options.liveBlocked = [&](int,int) { ++occupancyReads; return false; };
    options.sight = [](Point,Point) -> bool { throw std::logic_error("unexpected volley sight"); };
    std::weak_ptr<const Grid> weak = grid;
    {
        SafeSpotSearch search(grid,{0,0},{},options);
        assert(occupancyReads==3);
        grid.reset();
        assert(!weak.expired() && search.Step(0)==0 && !search.Done());
        bool withheld = false;
        try { (void)search.Result(); } catch (const std::logic_error&) { withheld = true; }
        assert(withheld);
        options.targetX = -2;
        size_t work = 0;
        while (!search.Done()) {
            assert(search.Step(1)==1);
            ++work;
        }
        // 3 pops, 24 neighbours, 25 candidates, stay, 9 LOS probes, result, 6 path cells.
        assert(work==69 && occupancyReads==3 && search.Step(17)==0);
        assert(SafeSpotFields(search.Result())==SafeSpotFields(expected));
        const auto taken = std::move(search).Result();
        assert(SafeSpotFields(taken)==SafeSpotFields(expected));
    }
    assert(weak.expired());

    auto open = std::make_shared<Grid>();
    open->Reset(-60,-60,121,121);
    std::fill(open->blocked.begin(),open->blocked.end(),uint8_t(0));
    options = {};
    options.radius = 60;
    options.risk = true;
    options.headingX = 2;
    options.headingY = -1;
    options.headingWeight = 0.6;
    options.missiles = {{0.5,0.5,40.5,5.5,0.15},{7.25,-2.5,-19.5,-6.25,0.09}};
    const auto broad = FindSafeSpot(*open,{0,0},{},options);
    assert(broad.found);
    size_t stableWork = 0;
    for (size_t budget : {1u,127u,4096u}) {
        SafeSpotSearch search(open,{0,0},{},options);
        size_t total = 0;
        while (!search.Done()) {
            const size_t used = search.Step(budget);
            assert(used > 0 && used <= budget);
            total += used;
        }
        assert(SafeSpotFields(search.Result())==SafeSpotFields(broad));
        if (stableWork) assert(total==stableWork);
        else stableWork = total;
    }
    // Every unblocked cell is reached and expanded once. Any additional pop
    // after accounting for the other work is a stale heap entry.
    const size_t noStale = 10*open->blocked.size() + 2 + options.missiles.size() + 2*broad.path.size();
    assert(stableWork>noStale);

    options.volley.damage = 1;
    options.targets = {{0.5,0.5,1}};
    bool rejected = false;
    try { SafeSpotSearch volley(open,{0,0},{},options); } catch (const std::invalid_argument&) { rejected = true; }
    assert(rejected);
}

void CheckSafeSpotProgressGoal() {
    auto grid = std::make_shared<Grid>();
    grid->Reset(-4,-4,9,9);
    for (int x = -4; x <= 4; ++x) grid->blocked[grid->Index(x,0)] = 0;
    const Point start{0,0};
    SafeSpotOptions options;
    options.radius = 4;
    options.clearance = 1;
    options.headingWeight = 0.5;
    const auto original = FindSafeSpot(*grid,start,{},options);
    assert(!original.found);
    auto heading = options;
    heading.headingX = 1;
    assert(FindSafeSpot(*grid,start,{},heading).spot == (Point{4,0}));

    options.hasProgressGoal = true;
    options.progressGoalX = 1.5;
    options.progressGoalY = 0.5;
    const auto goal = FindSafeSpot(*grid,start,{},options);
    assert(goal.found && (goal.path == std::vector<Point>{{0,0},{1,0}}));
    SafeSpotSearch search(grid,start,{},options);
    options.progressGoalX = -3.5;
    while (!search.Done()) assert(search.Step(1) == 1);
    assert(SafeSpotFields(search.Result()) == SafeSpotFields(goal));

    options.progressGoalX = 1.0; // Equidistant from the start and next cell centers.
    assert(SafeSpotFields(FindSafeSpot(*grid,start,{},options)) == SafeSpotFields(original));
    options.progressGoalX = 1.1;
    options.progressGoalY = 3.5; // Euclidean progress is too small to pay for the walk.
    assert(!FindSafeSpot(*grid,start,{},options).found);

    options.progressGoalX = 1.5;
    options.progressGoalY = 0.5;
    options.hasTarget = true;
    options.targetX = -2.5;
    options.targetY = 0.5;
    options.range = 0;
    options.rangeWeight = 4;
    const auto pair = FindSafeSpotPair(*grid,start,{},options);
    assert(SafeSpotFields(pair.targetless) == SafeSpotFields(goal));
    assert(pair.aimed.found && pair.aimed.spot == (Point{-3,0}));
    assert(SafeSpotFields(pair.aimed) == SafeSpotFields(FindSafeSpot(*grid,start,{},options)));

    options.hasTarget = false;
    options.headingWeight = 0;
    options.missiles = {{0.5,4.5,0.5,-4.5}};
    const auto east = FindSafeSpot(*grid,start,{},options);
    options.progressGoalX = -1.5;
    const auto west = FindSafeSpot(*grid,start,{},options);
    assert(east.found && west.found && east.spot.x > 0 && east.spot.x == -west.spot.x);
    assert(east.dangerThere == west.dangerThere && east.path.size() == west.path.size());

    const auto rejects = [&](const SafeSpotOptions& invalid) {
        try { FindSafeSpot(*grid,start,{},invalid); } catch (const std::invalid_argument&) { return true; }
        return false;
    };
    options.headingX = 1;
    assert(rejects(options));
    options.headingX = 0;
    for (double invalid : {65536.0,-65536.0,std::numeric_limits<double>::infinity(),std::numeric_limits<double>::quiet_NaN()}) {
        options.progressGoalX = invalid;
        assert(rejects(options));
    }
    options.progressGoalX = 1.5;
    options.risk = true;
    options.volley.damage = 1;
    options.targets = {{0.5,0.5,1}};
    assert(rejects(options));
}

void CheckSafeSpotProgressWork(bool benchmark) {
    using Clock = std::chrono::steady_clock;
    for (int radius : {12,24}) {
        auto grid = std::make_shared<Grid>();
        grid->Reset(-radius,-radius,2*radius+1,2*radius+1);
        std::fill(grid->blocked.begin(),grid->blocked.end(),uint8_t(0));
        SafeSpotOptions options;
        options.radius = radius;
        options.clearance = 1;
        options.risk = true;
        options.headingWeight = 0.5;
        options.progressGoalX = options.progressGoalY = 0.5;
        std::vector<double> timings[2];
        size_t workExpected = 0;
        const int trials = benchmark ? 65 : 1;
        for (int i = 0; i < trials; ++i) {
            for (int goal : {i%2,1-i%2}) {
                options.hasProgressGoal = goal != 0;
                const auto began = Clock::now();
                SafeSpotSearch search(grid,{0,0},{},options);
                size_t work = 0;
                while (!search.Done()) work += search.Step(256);
                const double ms = std::chrono::duration<double,std::milli>(Clock::now()-began).count();
                assert(!search.Result().found);
                if (workExpected) assert(work == workExpected);
                else workExpected = work;
                if (i) timings[goal].push_back(ms);
            }
        }
        if (benchmark) {
            for (auto& series : timings) std::sort(series.begin(),series.end());
            std::printf("safe spot progress radius %d, %zu units both ways: default %.3f ms, goal %.3f ms (64 trials, medians)\n",
                radius,workExpected,timings[0][32],timings[1][32]);
        }
    }
}

void CheckSafeSpotPair(bool benchmark = false) {
    Grid grid;
    grid.Reset(-24,-24,49,49);
    std::fill(grid.blocked.begin(),grid.blocked.end(),uint8_t(0));
    const Point start{0,0};
    std::vector<Threat> threats;
    for (int i = 0; i < 28; ++i)
        threats.push_back({3.5 + (i % 7) * 2, -8.5 + (i / 7) * 5, 1, 0.006 + i * 0.001, 2, 9});
    SafeSpotOptions aimed;
    aimed.radius = 24;
    aimed.risk = aimed.hasTarget = true;
    aimed.occupied = aimed.clearance = 1;
    aimed.lead = 0.5;
    aimed.pace = 14.1;
    aimed.targetX = 11.5;
    aimed.targetY = 1.5;
    aimed.range = 7.1447383766745;
    aimed.rangeWeight = 4;
    aimed.missiles = {{-0.5,0.5,-21.5,2.5,0.15},{4.5,8.5,-21.5,-6.5,0.12},
        {-5.5,3.5,7.5,-6.5,0.09},{-9.5,-5.5,-2.5,19.5,0.11}};
    const auto blocked = [](int x, int y) { return x == -2 && y >= 1 && y <= 3; };
    if (benchmark) {
        aimed.liveBlocked = blocked;
        auto free = aimed; free.hasTarget = false;
        using Clock = std::chrono::steady_clock;
        std::vector<double> separate, paired;
        for (int i = 0; i < 65; ++i) {
            const auto run = [&](bool together) {
                const auto began = Clock::now();
                const SafeSpotPair result = together ? FindSafeSpotPair(grid,start,threats,aimed)
                    : SafeSpotPair{FindSafeSpot(grid,start,threats,free),FindSafeSpot(grid,start,threats,aimed)};
                const double ms = std::chrono::duration<double,std::milli>(Clock::now()-began).count();
                assert(result.targetless.found && result.aimed.found);
                if (i) (together ? paired : separate).push_back(ms);
            };
            run(i % 2 == 0);
            run(i % 2 != 0);
        }
        for (auto* row : {&separate,&paired}) std::sort(row->begin(),row->end());
        std::printf("safe spot pair radius 24 (64 trials): separate %.3f ms, paired %.3f ms (median)\n",
            separate[separate.size()/2],paired[paired.size()/2]);
        return;
    }

    const auto compare = [&](const std::vector<Threat>& scene, SafeSpotOptions options) {
        std::vector<Point> reads;
        options.liveBlocked = [&](int x, int y) { reads.push_back({x,y}); return blocked(x,y); };
        options.sight = [](Point,Point) -> bool { throw std::logic_error("non-volley aim uses the grid"); };
        auto free = options; free.hasTarget = false;
        const auto escape = FindSafeSpot(grid,start,scene,free);
        const auto standaloneReads = std::move(reads);
        reads.clear();
        const auto target = FindSafeSpot(grid,start,scene,options);
        assert(reads == standaloneReads && !reads.empty());
        reads.clear();
        auto pair = FindSafeSpotPair(grid,start,scene,options);
        assert(reads == standaloneReads); // one sweep, with the same cells in the same order
        assert(SafeSpotFields(pair.targetless) == SafeSpotFields(escape));
        assert(SafeSpotFields(pair.aimed) == SafeSpotFields(target));
        return pair;
    };
    const auto broad = compare(threats,aimed);
    assert(broad.targetless.found && broad.aimed.found && !(broad.targetless.spot == broad.aimed.spot));
    auto stayAimed = aimed;
    stayAimed.targetX = stayAimed.targetY = 0.5;
    stayAimed.range = 0;
    stayAimed.rangeWeight = 100;
    const auto onlyEscape = compare(threats,stayAimed);
    assert(onlyEscape.targetless.found && !onlyEscape.aimed.found && onlyEscape.aimed.path.empty());
    for (int y = -24; y <= 24; ++y) if (y < 4 || y > 9) grid.blocked[grid.Index(7,y)] = 1;
    aimed.hazards = {{0.5,0.5,2,0.14},{-6.25,-3.5,3,0.10}};
    aimed.headingX = -2;
    aimed.headingY = 1;
    aimed.headingWeight = 0.04;
    for (bool risk : {false,true}) {
        aimed.risk = risk;
        const auto mixed = compare(threats,aimed);
        assert(mixed.targetless.found && mixed.aimed.found && mixed.aimed.hazardHere > 0);
    }

    Grid open;
    open.Reset(-5,-5,11,11);
    std::fill(open.blocked.begin(),open.blocked.end(),uint8_t(0));
    grid = std::move(open);
    aimed = {};
    aimed.risk = aimed.hasTarget = true;
    aimed.clearance = 1;
    aimed.radius = 5;
    aimed.targetX = 4.5;
    aimed.targetY = 0.5;
    aimed.rangeWeight = 0;
    const auto still = compare({},aimed);
    assert(!still.targetless.found && !still.aimed.found);
    grid.blocked[grid.Index(2,0)] = 1;
    const auto occluded = compare({},aimed);
    assert(!occluded.targetless.found && occluded.aimed.found &&
        !LineClear(grid,start,{4,0}) && LineClear(grid,occluded.aimed.spot,{4,0}));

    const auto rejects = [&](const Grid& snapshot, Point origin, const SafeSpotOptions& options) {
        try { FindSafeSpotPair(snapshot,origin,{},options); } catch (const std::invalid_argument&) { return true; }
        return false;
    };
    aimed.liveBlocked = [](int,int) -> bool { throw std::logic_error("invalid input ran the sweep"); };
    assert(rejects(grid,{INT32_MAX,0},aimed));
    auto malformed = grid; malformed.blocked.pop_back();
    assert(rejects(malformed,start,aimed));
    aimed.hasTarget = false;
    assert(rejects(grid,start,aimed));
    aimed.hasTarget = true;
    aimed.targetX = std::numeric_limits<double>::quiet_NaN();
    assert(rejects(grid,start,aimed));
    aimed.targetX = 4.5;
    aimed.radius = 65;
    assert(rejects(grid,start,aimed));
    aimed.radius = 5;
    aimed.volley.damage = 1;
    aimed.targets = {{4.5,0.5,1}};
    assert(rejects(grid,start,aimed));
}

void CheckSafeLeg() {
    Grid grid;
    grid.Reset(-4,-4,9,9);
    for (int x = 0; x <= 4; ++x) grid.blocked[grid.Index(x,0)] = 0;
    const Point player{0,0};
    const Point straight[] = {{1,0},{2,0},{3,0},{4,0}};
    SafeSpotOptions options;
    options.risk = true;
    options.clearance = 1;
    options.radius = 4;
    options.occupied = 0.5;
    options.lead = 0.25;
    options.pace = 12.5;
    options.headingX = options.headingWeight = 1;
    options.missiles = {{-0.5,0.75,4.25,0.75,0.01},{5.25,-1.5,1.25,0.5,0.02}};
    options.hazards = {{-2.75,3.5,3,0.1}};
    const std::vector<Threat> threats = {{0.5,-2,1,0.01,1,5},{4.75,-1.75,1,0.02,1,6}};
    const auto expected = FindSafeSpot(grid,player,threats,options);
    assert(expected.found && expected.path.size()==5 && expected.path.back()==straight[3]);
    SafeLeg leg;
    assert(EvaluateSafeLeg(grid,player,threats,options,straight,4,leg)==SafeLegStatus::Legal);
    assert(SafeSpotFields(leg.spot)==SafeSpotFields(expected));
    assert(leg.distance==4 && leg.travelSeconds==4/options.pace);
    assert(EvaluateSafeLeg(grid,player,threats,options,straight,2,leg)==SafeLegStatus::Legal);
    assert(leg.spot.path.size()==3 && leg.spot.spot==straight[1] && leg.spot.lossThere<expected.lossThere);

    grid.blocked[grid.Index(2,0)] = 1;
    assert(EvaluateSafeLeg(grid,player,threats,options,straight,4,leg)==SafeLegStatus::Blocked);
    assert(!leg.spot.found && leg.spot.path.empty());
    grid.blocked[grid.Index(2,0)] = 0;

    // One hand-computable cell. Risk at the endpoint prices only the supplied walk
    // plus standing there for the remaining horizon, with no route tail.
    options.pace = 10;
    options.horizon = 2;
    options.occupied = options.lead = 0;
    options.headingWeight = 0;
    options.missiles = {{-1.5,0.5,4.5,0.5,0.2}};
    options.hazards.clear();
    const std::vector<Threat> fixed = {{2.5,0.5,1,0.25,10,20}};
    assert(EvaluateSafeLeg(grid,player,fixed,options,straight,1,leg)==SafeLegStatus::Legal);
    assert(leg.spot.lossThere==0.25/10 + 0.5*0.2);
    assert(leg.spot.riskHere==0.25*2 + 0.2);
    assert(leg.spot.riskThere==leg.spot.lossThere + 0.25*(2-1.0/10) + 0.2);
    options.missiles.clear();
    assert(EvaluateSafeLeg(grid,player,{},options,straight,1,leg)==SafeLegStatus::Legal);
    assert(leg.spot.found && leg.spot.lossThere==0 && leg.spot.riskThere==0);
    const Point gap[] = {{1,0},{3,0}};
    const Point back[] = {{1,0},{0,0}};
    assert(EvaluateSafeLeg(grid,player,{},options,gap,2,leg)==SafeLegStatus::NotAdjacent);
    assert(EvaluateSafeLeg(grid,player,{},options,back,2,leg)==SafeLegStatus::AnchorInPath);

    options.occupied = 0.5;
    const std::vector<Threat> approaching = {{2.2,0.5}};
    assert(EvaluateSafeLeg(grid,player,approaching,options,straight,1,leg)==SafeLegStatus::Legal);
    options.lead = 0.65;
    assert(EvaluateSafeLeg(grid,player,approaching,options,straight,1,leg)==SafeLegStatus::Blocked);
    assert(EvaluateSafeLeg(grid,player,{{1.5,0.5}},options,straight,1,leg)==SafeLegStatus::Blocked);

    grid.Reset(-4,-4,9,9);
    for (int y = 0; y <= 1; ++y) for (int x = 0; x <= 1; ++x) grid.blocked[grid.Index(x,y)] = 0;
    const Point diagonal[] = {{1,1}};
    options.headingX = options.headingY = options.headingWeight = 1;
    const auto diagonalSpot = FindSafeSpot(grid,player,threats,options);
    assert(diagonalSpot.found && diagonalSpot.path.size()==2 && diagonalSpot.spot==diagonal[0]);
    assert(EvaluateSafeLeg(grid,player,threats,options,diagonal,1,leg)==SafeLegStatus::Legal);
    assert(SafeSpotFields(leg.spot)==SafeSpotFields(diagonalSpot) && leg.distance==1.414);
    grid.blocked[grid.Index(0,1)] = 1;
    assert(EvaluateSafeLeg(grid,player,{},options,diagonal,1,leg)==SafeLegStatus::Blocked);
    grid.blocked[grid.Index(0,1)] = 0;
    size_t reads = 0;
    options.liveBlocked = [&](int x,int y) { ++reads; return x==0 && y==1; };
    assert(EvaluateSafeLeg(grid,player,{},options,diagonal,1,leg)==SafeLegStatus::Blocked && reads==3);
    options.liveBlocked = {};
    assert(EvaluateSafeLeg(grid,player,{{0.5,1.5}},options,diagonal,1,leg)==SafeLegStatus::Blocked);
    options.hazards = {{2.5,0.5,1,0.1}};
    assert(GroundDanger(options.hazards,0.5,0.5)==0 && GroundDanger(options.hazards,1.5,1.5)==0);
    assert(EvaluateSafeLeg(grid,player,{},options,diagonal,1,leg)==SafeLegStatus::Hazard); // corner only
    options.hazards = {{0.5,0.5,1,0.1}};
    assert(EvaluateSafeLeg(grid,player,{},options,diagonal,1,leg)==SafeLegStatus::Hazard);
}

void CheckShortenLocalLine() {
    const Point start{0,0};
    const auto clearPrefix = [&](Point goal, Point firstBlock, Point secondBlock) {
        return ShortenLocalLine(start,goal,[&](int x, int y) {
            return !(Point{x,y} == firstBlock) && !(Point{x,y} == secondBlock);
        });
    };
    assert(clearPrefix({0,5},{0,2},{0,5}) == (Point{0,1})); // two obstructions, with clear cells in between
    assert(clearPrefix({4,4},{0,1},{4,4}) == std::nullopt); // corner blocks the first diagonal
    assert(clearPrefix({4,4},{1,2},{4,4}) == (Point{1,1})); // later corner blocks the second diagonal
    assert(clearPrefix({3,2},{2,0},{3,2}) == (Point{1,1})); // aiming at (2,1) crosses a different corner
    assert(clearPrefix({1,0},{1,0},{1,0}) == std::nullopt);
    assert(clearPrefix({13,0},{13,0},{13,0}) == std::nullopt);

    const ScriptMap::ActorFootprint own{0,0,1,0x80};
    const auto blocked = [&](int x, int y) {
        return ScriptMap::KnownCoordinateFootprintBlocked(x,y,own,0,
            [&](int cx, int cy) -> std::optional<uint16_t> {
                if (cx == 1 && cy == 2) return {}; // one missing flank of a center along the line
                return uint16_t(ScriptMap::ActorCollisionAt(own,cx,cy) | (cy == 4 ? 1 : 0));
            });
    };
    assert(blocked(0,2) == std::nullopt && blocked(0,3) == true);
    assert(ShortenLocalLine(start,{0,4},[&](int x, int y) { return blocked(x,y) == false; }) == (Point{0,1}));
}

void CheckCoordinateFootprint() {
    using ScriptMap::ActorCollisionAt;
    using ScriptMap::CoordinateFootprintBlocked;
    const Point player{7646,8159}, refused{7646,8160}, west{7645,8159};
    const ScriptMap::ActorFootprint own{player.x,player.y,1,0x80};
    const ScriptMap::ActorFootprint monster{7646,8162,2,0x100};
    Grid grid;
    grid.Reset(7640,8153,13,13);
    std::fill(grid.blocked.begin(),grid.blocked.end(),uint8_t(0));
    bool overlap = false, terrain = false, occupied = true;
    const auto raw = [&](int x, int y) {
        return uint16_t(ActorCollisionAt(own,x,y) | (occupied ? ActorCollisionAt(monster,x,y) : 0) |
            (terrain && Point{x,y} == player ? 1 : 0));
    };
    SafeSpotOptions options;
    options.risk = true;
    options.clearance = 1;
    options.lead = 0.5;
    options.occupied = 1;
    options.radius = 5;
    options.hasTarget = true;
    options.targetX = refused.x + 0.5;
    options.targetY = refused.y + 0.5;
    options.range = 0;
    options.rangeWeight = 1;
    const std::vector<Threat> threats{{7646.5,8162.5},{7646.5,8157.5,1,0.2,0,3.1}};
    options.liveBlocked = [&](int x, int y) { return (raw(x,y) & (ScriptMap::BlockMask | 0x100)) != 0; };
    SafeLeg leg;
    assert(EvaluateSafeLeg(grid,player,threats,options,&refused,1,leg) == SafeLegStatus::Legal);
    const auto ordinary = FindSafeSpot(grid,player,threats,options);
    assert(ordinary.found && ordinary.path[1] == refused);

    options.liveBlocked = [&](int x, int y) {
        return CoordinateFootprintBlocked(x,y,own,overlap ? 0x1000 : 0,raw);
    };
    assert(EvaluateSafeLeg(grid,player,threats,options,&refused,1,leg) == SafeLegStatus::Blocked);
    assert(EvaluateSafeLeg(grid,player,threats,options,&west,1,leg) == SafeLegStatus::Legal);
    const auto alternate = FindSafeSpot(grid,player,threats,options);
    assert(alternate.found && alternate.path.size() > 1 && !(alternate.path[1] == refused));
    assert(EvaluateSafeLeg(grid,player,threats,options,&alternate.path[1],1,leg) == SafeLegStatus::Legal);

    occupied = false; // The same cell can be offered again as soon as the footprint moves.
    assert(EvaluateSafeLeg(grid,player,threats,options,&refused,1,leg) == SafeLegStatus::Legal);
    overlap = true; // Preserve another actor's presence sharing the current cell's bit.
    assert(EvaluateSafeLeg(grid,player,threats,options,&west,1,leg) == SafeLegStatus::Blocked);
    overlap = false;
    terrain = true;
    assert(EvaluateSafeLeg(grid,player,threats,options,&west,1,leg) == SafeLegStatus::Blocked);
}

void CheckMovementStart() {
    // Neither player's nor monster's actor presence belongs in cached terrain;
    // otherwise inflation leaves permanent halos after those actors move away.
    Grid ownSnapshot;
    ownSnapshot.Reset(0, 0, 12, 9);
    std::fill(ownSnapshot.blocked.begin(), ownSnapshot.blocked.end(), uint8_t(0));
    std::fill(ownSnapshot.level.begin(), ownSnapshot.level.end(), uint16_t(1));
    ownSnapshot.blocked[ownSnapshot.Index(4, 4)] = ScriptMap::StaticCollision(0x1080) != 0;
    ownSnapshot.blocked[ownSnapshot.Index(9, 4)] = ScriptMap::StaticCollision(0x1100) != 0;
    ownSnapshot.blocked[ownSnapshot.Index(4, 1)] = ScriptMap::StaticCollision(0x1081) != 0;
    ownSnapshot.Inflate(1);
    assert(ownSnapshot.Passable(4, 4) && ownSnapshot.Passable(5, 4));
    assert(!FindPath(ownSnapshot, {4, 4}, {6, 4}).empty());
    assert(ownSnapshot.Passable(9, 4) && ownSnapshot.Passable(8, 4));
    assert(!ownSnapshot.Passable(4, 1) && !ownSnapshot.Passable(4, 2));
    for (uint16_t blocker : {uint16_t(1), uint16_t(8), uint16_t(0x400), uint16_t(0x800)}) {
        assert(ScriptMap::StaticCollision(0x1080 | blocker) == blocker);
        assert(ScriptMap::StaticCollision(0x1100 | blocker) == blocker);
    }

    const char* rows[] = {
        "############",
        "#.#........#",
        "#.#........#",
        "#.#........#",
        "#.#........#",
        "#.#........#",
        "############",
    };
    const Grid exact = FromRows(rows, 7, 0, 0);
    Grid padded = exact;
    padded.Inflate(1);
    const Point actual{1, 3}, otherSide{8, 3};
    Point snapped, start;
    // The old nearest-cell policy selects the disconnected room across the
    // wall and produces a plausible route there, skipping the crossing.
    assert(NearestPassable(padded, actual, 4, snapped) && snapped.x > 2);
    assert(!FindPath(padded, snapped, otherSide).empty());
    assert(!MovementStart(padded, actual, start));
    assert(MovementStart(exact, actual, start) && start == actual);
    assert(FindPath(exact, start, otherSide).empty());

    // The wall-adjacent one-cell corridor still permits real movement after
    // falling back to exact collision. This covers point and goal-set routes.
    const Point goal{1, 5};
    const auto pointPath = FindPath(exact, start, goal);
    const auto levelPath = FindPath(exact, start, [goal](int x, int y) {
        return x == goal.x && y == goal.y;
    }, goal);
    for (const auto& cells : {pointPath, levelPath}) {
        assert(!cells.empty() && cells.front() == actual);
        const auto waypoints = Simplify(exact, cells, 15);
        assert(waypoints.size() > 1 && LineClear(exact, actual, waypoints[1]));
    }
    const Point open{8, 3};
    assert(MovementStart(padded, open, start) && start == open);
    assert(!MovementStart(exact, {2, 3}, start));
    assert(!MovementStart(exact, {-1, 3}, start));

    Grid occupied = exact;
    occupied.blocked[occupied.Index(actual.x, actual.y)] = 1;
    const Grid snapshot = occupied;
    assert(!MovementStart(occupied, actual, start));
    assert(OpenMovementStart(occupied, actual));
    assert(MovementStart(occupied, actual, start) && start == actual);
    for (size_t i = 0; i < occupied.blocked.size(); ++i) {
        if (i != occupied.Index(actual.x, actual.y)) assert(occupied.blocked[i] == snapshot.blocked[i]);
    }
    const auto departure = Simplify(occupied, FindPath(occupied, actual, goal), 15);
    assert(departure.size() > 1 && departure.front() == actual);
    assert(LineClear(occupied, actual, departure[1]));
    assert(FindPath(occupied, actual, otherSide).empty());
    assert(!snapshot.Passable(actual.x, actual.y));

    Grid enclosed;
    enclosed.Reset(0, 0, 3, 3);
    std::fill(enclosed.level.begin(), enclosed.level.end(), uint16_t(1));
    enclosed.blocked[enclosed.Index(0, 0)] = 0; // diagonal-only exit cannot cut its two blocked corners
    const auto blocked = enclosed.blocked;
    assert(!OpenMovementStart(enclosed, {1, 1}) && enclosed.blocked == blocked);
    enclosed.blocked[enclosed.Index(1, 0)] = 0;
    enclosed.level[enclosed.Index(1, 1)] = 0;
    assert(!OpenMovementStart(enclosed, {1, 1}));
    assert(!OpenMovementStart(enclosed, {-1, 1}));
}

void AssertExploreChoice(const ExploreChoice& a, const ExploreChoice& b) {
    assert(a.found == b.found && a.monster == b.monster && a.id == b.id &&
        a.steps == b.steps && a.gain == b.gain && a.unseen == b.unseen &&
        a.total == b.total && a.point == b.point);
}

size_t DrainExplore(ExploreSearch& search, size_t budget) {
    assert(search.Advance(0) == 0);
    if (!search.Done()) {
        try { search.Result(); assert(false && "exploration published unfinished choice"); }
        catch (const std::logic_error&) {}
    }
    size_t total = 0;
    while (!search.Done()) {
        const size_t used = search.Advance(budget);
        assert(used && used <= budget);
        total += used;
    }
    assert(search.Advance(budget) == 0);
    return total;
}

void CheckExploration() {
    Grid grid;
    grid.Reset(100, 200, 48, 24);
    std::fill(grid.blocked.begin(), grid.blocked.end(), uint8_t(0));
    std::fill(grid.level.begin(), grid.level.end(), uint16_t(1));
    // A one-cell door remains reachable; a solid enclosure and an adjoining
    // level do not contribute monsters or coverage.
    for (int y = 200; y < 224; ++y) if (y != 220) grid.blocked[grid.Index(112, y)] = 1;
    for (int y = 202; y <= 206; ++y) {
        for (int x = 102; x <= 106; ++x)
            if (x == 102 || x == 106 || y == 202 || y == 206) grid.blocked[grid.Index(x, y)] = 1;
    }
    for (int y = 200; y < 224; ++y) grid.level[grid.Index(147, y)] = 2;
    std::vector<uint8_t> seen(grid.blocked.size(), 0);
    ExploreOptions options;
    const Point start{110, 204};
    options.targets = {{1, {104, 204}}, {2, {147, 204}}, {3, {114, 204}}, {5, {-1, -1}}};
    options.exclude = {{114, 204}}; // failed exploration blocks do not hide monsters
    auto choice = ChooseExploration(grid, start, 1, seen, options);
    assert(choice.found && choice.monster && choice.id == 3 && choice.steps > 30);
    assert(choice.point == Point({114, 204}) && choice.gain == 0);
    options.exclude.clear();
    const int reachable = choice.total;
    assert(choice.unseen == reachable && reachable < 48 * 24 - 24 - 9);
    // The target two cells west wins over the target just across the wall:
    // distance is walking distance, and input order cannot change the result.
    options.targets.push_back({4, {108, 204}});
    choice = ChooseExploration(grid, start, 1, seen, options);
    assert(choice.id == 4 && choice.steps == 2);
    std::reverse(options.targets.begin(), options.targets.end());
    assert(ChooseExploration(grid, start, 1, seen, options).id == 4);
    options.targets = {{1, {104, 204}}, {2, {147, 204}}};
    choice = ChooseExploration(grid, start, 1, seen, options);
    assert(choice.found && !choice.monster && !seen[grid.Index(choice.point.x, choice.point.y)]);
    assert(choice.total == reachable);

    const char* cornerRows[] = {".#", "#."};
    Grid corner = FromRows(cornerRows, 2, 0, 0);
    options.minimum = 1;
    options.targets = {{1, {1, 1}}};
    choice = ChooseExploration(corner, {0, 0}, 1, std::vector<uint8_t>(4, 0), options);
    assert(choice.found && !choice.monster && choice.total == 1 && choice.gain == 1);
    ExploreSearch single(std::make_shared<const Grid>(corner), {0, 0}, 1, std::vector<uint8_t>(4), options);
    assert(DrainExplore(single, 1) == 15);
    AssertExploreChoice(single.Result(), choice);

    Grid open;
    open.Reset(0, 0, 72, 24);
    std::fill(open.blocked.begin(), open.blocked.end(), uint8_t(0));
    std::fill(open.level.begin(), open.level.end(), uint16_t(1));
    seen.assign(open.blocked.size(), 1);
    seen[open.Index(60, 8)] = 0;
    options = ExploreOptions();
    assert(!ChooseExploration(open, {2, 8}, 1, seen, options).found);
    options.minimum = 1;
    choice = ChooseExploration(open, {2, 8}, 1, seen, options);
    assert(choice.found && choice.point == Point({60, 8}) && choice.gain == 1 && choice.steps == 58);
    // A substantial nearby patch beats a long trip for a crumb, even when
    // exhaustive coverage is requested. Its representative is still unseen.
    for (int y = 1; y <= 10; ++y) for (int x = 12; x <= 21; ++x) seen[open.Index(x, y)] = 0;
    choice = ChooseExploration(open, {2, 8}, 1, seen, options);
    assert(choice.gain == 100 && choice.point.x >= 12 && choice.point.x <= 21);
    const auto savedSeen = seen;
    options.exclude = {choice.point};
    choice = ChooseExploration(open, {2, 8}, 1, seen, options);
    assert(choice.point == Point({60, 8}) && choice.gain == 1 && seen == savedSeen);
    options.exclude.push_back(choice.point);
    assert(!ChooseExploration(open, {2, 8}, 1, seen, options).found && seen == savedSeen);

    // Two unseen pockets in one block are separated by a wall but connected
    // outside that block. Their gains must never be summed to pass minimum.
    Grid pockets;
    pockets.Reset(0, 0, 12, 16);
    std::fill(pockets.blocked.begin(), pockets.blocked.end(), uint8_t(0));
    std::fill(pockets.level.begin(), pockets.level.end(), uint16_t(1));
    for (int y = 0; y < 12; ++y) pockets.blocked[pockets.Index(6, y)] = 1;
    seen.assign(pockets.blocked.size(), 1);
    for (int y = 2; y < 6; ++y) {
        for (int x = 2; x < 5; ++x) seen[pockets.Index(x, y)] = 0;
        for (int x = 8; x < 11; ++x) seen[pockets.Index(x, y)] = 0;
    }
    options = ExploreOptions();
    choice = ChooseExploration(pockets, {3, 8}, 1, seen, options);
    assert(!choice.found && choice.unseen == 24 && choice.total == 180);
    options.minimum = 1;
    choice = ChooseExploration(pockets, {3, 8}, 1, seen, options);
    assert(choice.found && choice.gain == 12 && choice.point.x < 6);

    // Symmetric ties are stable; a small heading bias can break them.
    Grid symmetric;
    symmetric.Reset(0, 0, 36, 12);
    std::fill(symmetric.blocked.begin(), symmetric.blocked.end(), uint8_t(0));
    std::fill(symmetric.level.begin(), symmetric.level.end(), uint16_t(1));
    seen.assign(symmetric.blocked.size(), 1);
    seen[symmetric.Index(5, 6)] = seen[symmetric.Index(29, 6)] = 0;
    choice = ChooseExploration(symmetric, {17, 6}, 1, seen, options);
    assert(choice.point.x == 5);
    ExploreSearch tie(std::make_shared<const Grid>(symmetric), {17, 6}, 1, seen, options);
    assert(DrainExplore(tie, 1) > seen.size());
    AssertExploreChoice(tie.Result(), choice);
    options.headingX = 1;
    assert(ChooseExploration(symmetric, {17, 6}, 1, seen, options).point.x == 29);
    options.targets = {{12, {29, 6}}, {10, {5, 6}}};
    assert(ChooseExploration(symmetric, {17, 6}, 1, seen, options).id == 10);
    options.minimum = 0;
    assert(!ChooseExploration(symmetric, {17, 6}, 1, seen, options).found);
    options.minimum = 1;
    options.headingX = NAN;
    assert(!ChooseExploration(symmetric, {17, 6}, 1, seen, options).found);
    options.headingX = 0;
    options.cell = 3;
    assert(!ChooseExploration(symmetric, {17, 6}, 1, seen, options).found);
    options.cell = 12;
    options.targets.resize(513);
    assert(!ChooseExploration(symmetric, {17, 6}, 1, seen, options).found);
    options.targets.clear();
    options.exclude.resize(65);
    assert(!ChooseExploration(symmetric, {17, 6}, 1, seen, options).found);
    options.exclude.clear();
    assert(!ChooseExploration(symmetric, {17, 6}, 1, {}, options).found);

    Grid large;
    large.Reset(0, 0, 480, 280);
    std::fill(large.blocked.begin(), large.blocked.end(), uint8_t(0));
    std::fill(large.level.begin(), large.level.end(), uint16_t(1));
    seen.assign(large.blocked.size(), 0);
    options = ExploreOptions();
    const auto began = std::chrono::steady_clock::now();
    Work = 0;
    choice = ChooseExploration(large, {5, 5}, 1, seen, options);
    const int64_t explored = Work;
    const double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - began).count();
    std::printf("adaptive exploration for 480x280: %d cells in %.1f ms\n", choice.total, ms);
    assert(choice.found && choice.gain == 144 && choice.steps == 0 && choice.total == 480 * 280);
    const auto again = ChooseExploration(large, {5, 5}, 1, seen, options);
    assert(again.point == choice.point && again.gain == choice.gain);
    // What it may cost is held as work, not as time (see Work): the walkable
    // mask, the flood, the regions and two passes over each block's unseen
    // ground, each once over the grid at most. The time is printed above for
    // whoever reads it; what a search costs the game is the tick time the
    // game itself measures (features/Scripting.cpp warns over 8 ms).
    std::printf("adaptive exploration for 480x280: %lld cell visits, %.1f a cell\n", (long long)explored, double(explored) / (480 * 280));
    std::fflush(stdout);
    assert(explored > 0 && explored <= int64_t(5) * 480 * 280);
}

void CheckExploreContinuation() {
    auto grid = std::make_shared<Grid>();
    constexpr int width = 216, height = 132;
    grid->Reset(-16, -20, width, height);
    std::fill(grid->blocked.begin(), grid->blocked.end(), uint8_t(0));
    std::fill(grid->level.begin(), grid->level.end(), uint16_t(1));
    std::vector<uint8_t> seen(grid->blocked.size());
    for (int y = -20; y < height - 20; ++y) {
        grid->blocked[grid->Index(104, y)] = 1; // Disconnected eastern ground.
        seen[grid->Index(48, y)] = 1; // Separates two unseen regions in reachable ground.
    }
    const Point start{5, 5};
    ExploreOptions options;
    options.exclude = {start, {112, 16}, {-600, 9}, {5, -14}};
    options.headingX = -7.5;
    options.headingY = 0.25;
    options.targets = {{12, {120, 7}}, {11, {-100, 7}}};
    for (bool organized : {false, true}) {
        options.organized = organized;
        const int64_t before = Work;
        const auto old = ChooseExploration(*grid, start, 1, seen, options);
        const int64_t legacy = Work - before;
        assert(old.found && !old.monster && old.total == 120 * height && old.unseen == 119 * height);
        size_t expectedWork = 0;
        for (size_t budget : {1, 7, 1024, 65536}) {
            ExploreSearch search(grid, start, 1, seen, options);
            const int64_t beforeSearch = Work;
            const size_t work = DrainExplore(search, budget);
            AssertExploreChoice(search.Result(), old);
            assert(Work - beforeSearch == legacy && work > size_t(legacy) && work <= 9 * seen.size());
            if (expectedWork) assert(work == expectedWork);
            expectedWork = work;
        }
    }
    std::fill(seen.begin(), seen.end(), uint8_t(1));
    const std::weak_ptr<const Grid> weakGrid = grid;
    ExploreSearch exhausted(grid, start, 1, std::move(seen), std::move(options));
    grid.reset();
    assert(!weakGrid.expired() && !exhausted.Done());
    assert(DrainExplore(exhausted, 97) > size_t(width) * height);
    const auto noChoice = exhausted.Result();
    assert(!noChoice.found && noChoice.unseen == 0 && noChoice.total == 120 * height);
    ExploreSearch rejected(weakGrid.lock(), {-17, -20}, 1, std::vector<uint8_t>(width * height), {});
    assert(rejected.Done() && rejected.Advance(512) == 0);
    AssertExploreChoice(rejected.Result(), {});
}

}

int main(int argc, char** argv) {
    if (argc == 2 && std::strcmp(argv[1],"--safe-spot-progress-bench") == 0) {
        CheckSafeSpotProgressWork(true);
        return 0;
    }
    if (argc == 2 && std::strcmp(argv[1],"--safe-spot-pair-bench") == 0) {
        CheckSafeSpotPair(true);
        return 0;
    }
    CheckResumablePath();
    CheckReversePathSearch();
    CheckPathLength();
    CheckPassage();
    CheckPassageBruteForce();
    const char* maze[] = {
        "..........",
        ".########.",
        ".#......#.",
        ".#.#..#.#.",
        ".#.#..#.#.",
        "...#..#...",
        "####..####",
    };
    Grid grid = FromRows(maze, 7);

    // Shortest route around the wall, every step adjacent and passable, no corner cuts.
    const std::vector<Point> path = FindPath(grid, { 100, 200 }, { 104, 205 });
    assert(!path.empty());
    assert(path.front() == Point({ 100, 200 }) && path.back() == Point({ 104, 205 }));
    for (size_t i = 1; i < path.size(); ++i) {
        assert(Adjacent(path[i - 1], path[i]));
        assert(grid.Passable(path[i].x, path[i].y));
        const int dx = path[i].x - path[i - 1].x, dy = path[i].y - path[i - 1].y;
        if (dx && dy) assert(grid.Passable(path[i - 1].x + dx, path[i - 1].y) && grid.Passable(path[i - 1].x, path[i - 1].y + dy));
    }

    // Unreachable and blocked goals give empty paths.
    assert(FindPath(grid, { 100, 200 }, { 101, 201 }).empty());
    assert(FindPath(grid, { 104, 204 }, { 120, 220 }).empty());

    // Simplified waypoints keep clear lines and the step limit.
    const std::vector<Point> waypoints = Simplify(grid, path, 4);
    assert(waypoints.front() == path.front() && waypoints.back() == path.back());
    assert(waypoints.size() < path.size());
    for (size_t i = 1; i < waypoints.size(); ++i) {
        assert(LineClear(grid, waypoints[i - 1], waypoints[i]));
        assert(std::hypot(waypoints[i].x - waypoints[i - 1].x, waypoints[i].y - waypoints[i - 1].y) <= 4.0001);
    }
    assert(!LineClear(grid, { 100, 200 }, { 104, 205 }));

    // Goal sets: reach the first cell of level 2.
    const char* border[] = {
        "1111#2222",
        "1111.2222",
        "1111#2222",
    };
    Grid levels = FromRows(border, 3, 0, 0);
    const std::vector<Point> toLevel = FindPath(levels, { 0, 0 },
        [&](int x, int y) { return levels.LevelAt(x, y) == 2; }, { 6, 1 });
    assert(!toLevel.empty() && levels.LevelAt(toLevel.back().x, toLevel.back().y) == 2);
    assert(toLevel.back() == Point({ 5, 1 }));

    // Inflation closes the one-cell gap; nearest passable search finds open cells.
    Grid inflated = levels;
    inflated.Inflate(1);
    assert(!inflated.Passable(4, 1) && !inflated.Passable(3, 0) && inflated.Passable(2, 1));
    Point found;
    assert(NearestPassable(inflated, { 4, 1 }, 3, found) && inflated.Passable(found.x, found.y));
    assert(std::abs(found.x - 4) <= 2);

    // Safe spot, open ground: step away from a threat to the east.
    Grid field;
    field.Reset(0, 0, 40, 40);
    std::fill(field.blocked.begin(), field.blocked.end(), uint8_t(0));
    std::fill(field.level.begin(), field.level.end(), uint16_t(1));
    std::vector<Threat> east = { { 22.5, 20.5, 1 } };
    SafeSpotOptions options;
    SafeSpot spot = FindSafeSpot(field, { 20, 20 }, east, options);
    assert(spot.found && spot.spot.x < 20 && spot.dangerThere < spot.dangerHere);
    assert(spot.path.front() == Point({ 20, 20 }) && spot.path.back() == spot.spot);
    for (size_t i = 1; i < spot.path.size(); ++i) {
        assert(Adjacent(spot.path[i - 1], spot.path[i]));
        assert(std::hypot(spot.path[i].x + 0.5 - 22.5, spot.path[i].y + 0.5 - 20.5) >= options.occupied);
    }

    // An adjacent monster's safety margin can trap us despite open ground behind.
    std::vector<Threat> adjacent = { { 21.5, 20.5, 1 } };
    SafeSpotOptions retreat;
    retreat.lead = 1.5;
    spot = FindSafeSpot(field, { 20, 20 }, adjacent, retreat);
    assert(!spot.found && spot.path.empty());

    // Emergency retreat reduces margins, while still respecting real collision.
    retreat.occupied = 1;
    retreat.clearance = 1;
    retreat.lead = 0.5;
    retreat.liveBlocked = [](int x, int y) { return x == 21 && y == 20; };
    spot = FindSafeSpot(field, { 20, 20 }, adjacent, retreat);
    assert(spot.found && spot.spot.x < 20 && spot.dangerThere < spot.dangerHere);
    assert(spot.path.front() == Point({ 20, 20 }) && spot.path.back() == spot.spot);

    Grid retreatWalls = field;
    for (int x = 0; x < retreatWalls.width; ++x)
        retreatWalls.blocked[retreatWalls.Index(x, 18)] = 1;
    retreat.liveBlocked = [](int x, int y) { return x == 18 || (x == 21 && y == 20); };
    spot = FindSafeSpot(retreatWalls, { 20, 20 }, adjacent, retreat);
    assert(spot.found && spot.dangerThere < spot.dangerHere);
    for (size_t i = 1; i < spot.path.size(); ++i) {
        const Point a = spot.path[i - 1], b = spot.path[i];
        assert(Adjacent(a, b));
        assert(retreatWalls.Passable(b.x, b.y) && !retreat.liveBlocked(b.x, b.y));
        assert(b.x > 18 && b.y > 18);
        assert(std::hypot(b.x + 0.5 - adjacent[0].x, b.y + 0.5 - adjacent[0].y) >= retreat.occupied);
        if (a.x != b.x && a.y != b.y) {
            assert(retreatWalls.Passable(b.x, a.y) && retreatWalls.Passable(a.x, b.y));
            assert(!retreat.liveBlocked(b.x, a.y) && !retreat.liveBlocked(a.x, b.y));
        }
    }

    // Open diagonal cells do not permit squeezing between blocked cardinal cells.
    Grid retreatCorner = field;
    retreatCorner.blocked[retreatCorner.Index(19, 20)] = 1;
    retreatCorner.blocked[retreatCorner.Index(20, 19)] = 1;
    retreat.liveBlocked = [](int x, int y) {
        return (x == 21 && y == 20) || (x == 20 && y == 21);
    };
    spot = FindSafeSpot(retreatCorner, { 20, 20 }, adjacent, retreat);
    assert(!spot.found && spot.path.empty());

    // Live collision (monster footprints, closed doors) is never entered.
    options.liveBlocked = [](int x, int) { return x < 14; };
    spot = FindSafeSpot(field, { 20, 20 }, east, options);
    assert(spot.found);
    for (const Point& p : spot.path) assert(p.x >= 14);
    options.liveBlocked = nullptr;

    // With a target to keep in range, the spot stays within range of it.
    options.hasTarget = true;
    options.targetX = 20.5;
    options.targetY = 12.5;
    options.range = 7;
    spot = FindSafeSpot(field, { 20, 20 }, east, options);
    assert(spot.found && std::hypot(spot.spot.x + 0.5 - 20.5, spot.spot.y + 0.5 - 12.5) <= 9);
    options.hasTarget = false;

    // Melee flanks a crowd while staying close enough to resume striking after
    // a short approach. Range is a soft preference, including diagonal cells.
    std::vector<Threat> crowd = {
        { 22.5, 20.5, 1 }, { 17.5, 20.5, 1 }, { 20.5, 17.5, 1 }, { 18.5, 23.5, 1 }
    };
    SafeSpotOptions melee;
    melee.radius = 8;
    melee.occupied = 1.5;
    melee.clearance = 1;
    melee.lead = 0.5;
    melee.hasTarget = true;
    melee.targetX = crowd[0].x;
    melee.targetY = crowd[0].y;
    melee.range = 2.8;
    melee.rangeWeight = 1.5;
    spot = FindSafeSpot(field, { 20, 20 }, crowd, melee);
    assert(spot.found && spot.dangerThere < spot.dangerHere);
    const double meleeDistance = std::hypot(spot.spot.x + 0.5 - melee.targetX, spot.spot.y + 0.5 - melee.targetY);
    assert(meleeDistance <= 3);
    assert(spot.spot.x > 20); // flank toward the selected enemy, away from the crowd
    for (size_t i = 1; i < spot.path.size(); ++i) {
        const Point& p = spot.path[i];
        assert(Adjacent(spot.path[i - 1], p) && field.Passable(p.x, p.y));
        for (const Threat& threat : crowd)
            assert(std::hypot(p.x + 0.5 - threat.x, p.y + 0.5 - threat.y) >= melee.occupied);
    }

    // The original range weight still gives ranged combat room to retreat.
    SafeSpotOptions ranged = melee;
    ranged.rangeWeight = SafeSpotOptions().rangeWeight;
    spot = FindSafeSpot(field, { 20, 20 }, crowd, ranged);
    assert(spot.found && spot.dangerThere < spot.dangerHere);
    assert(std::hypot(spot.spot.x + 0.5 - ranged.targetX, spot.spot.y + 0.5 - ranged.targetY) > meleeDistance + 1);

    // Fully occupied neighbours leave no safe route, even with melee clearance.
    std::vector<Threat> surround = {
        { 22.5, 20.5, 1 }, { 18.5, 20.5, 1 }, { 20.5, 18.5, 1 }, { 20.5, 22.5, 1 }
    };
    spot = FindSafeSpot(field, { 20, 20 }, surround, melee);
    assert(!spot.found && spot.path.empty());

    // Dead-end pocket with the monster at its mouth: no way out but through it.
    const char* pocket[] = {
        "#######",
        "#.....#",
        "###.###",
        "###.###",
        "###.###",
    };
    Grid trap = FromRows(pocket, 5, 0, 0);
    std::vector<Threat> mouth = { { 3.5, 3.5, 1 } };
    SafeSpotOptions near;
    near.radius = 6;
    spot = FindSafeSpot(trap, { 3, 1 }, mouth, near);
    assert(!spot.found || spot.spot.y <= 1);
    for (const Point& p : spot.path) assert(p.y <= 2);

    // Open ground leaves many ways out.
    spot = FindSafeSpot(field, { 20, 20 }, east, SafeSpotOptions());
    assert(spot.openSectors >= 4);

    // A wall with a one-subtile gap beside the player and a wide gap further
    // away: the escape must use the wide gap, never the slim one.
    Grid wall;
    wall.Reset(0, 0, 30, 24);
    std::fill(wall.blocked.begin(), wall.blocked.end(), uint8_t(0));
    std::fill(wall.level.begin(), wall.level.end(), uint16_t(1));
    for (int x = 0; x < 30; ++x) {
        if (x != 5 && (x < 14 || x > 19)) wall.blocked[wall.Index(x, 10)] = 1;
    }
    std::vector<Threat> south = { { 5.5, 16.5, 1 }, { 3.5, 15.5, 1 }, { 7.5, 15.5, 1 } };
    SafeSpotOptions narrow;
    narrow.radius = 16;
    spot = FindSafeSpot(wall, { 5, 13 }, south, narrow);
    for (const Point& p : spot.path) {
        assert(wall.Passable(p.x, p.y));
        assert(!(p.x == 5 && p.y == 10));
    }

    // Rated by risk, nothing about a monster is a rule but its own body. A
    // corridor with one monster to the west and two to the east, three
    // subtiles apart: by the head-count rules their margins close the gap
    // between them whoever they are.
    Grid corridor = field;
    for (int x = 0; x < corridor.width; ++x) {
        for (int y = 0; y < corridor.height; ++y) {
            if (y <= 17 || y >= 23) corridor.blocked[corridor.Index(x, y)] = 1;
        }
    }
    SafeSpotOptions counted;
    counted.radius = 12;
    counted.occupied = 1.5;
    counted.clearance = 1;
    counted.lead = 0.5;
    std::vector<Threat> strongWest = { { 17.5, 20.5, 3 }, { 23.5, 19.0, 1 }, { 23.5, 22.0, 1 } };
    spot = FindSafeSpot(corridor, { 20, 20 }, strongWest, counted);
    for (const Point& p : spot.path) assert(p.x < 23);

    // By risk the gap costs what the two beside it take from her in passing:
    // next to nothing from two that hit lightly, with what hits hard behind her.
    SafeSpotOptions rated = counted;
    rated.risk = true;
    rated.occupied = 1;
    strongWest[0].rate = 0.3;
    strongWest[1].rate = strongWest[2].rate = 0.01;
    spot = FindSafeSpot(corridor, { 20, 20 }, strongWest, rated);
    assert(spot.found && spot.spot.x > 24);
    assert(spot.riskThere < spot.riskHere && spot.lossThere > 0 && spot.lossThere <= spot.riskThere);
    bool through = false;
    for (size_t i = 1; i < spot.path.size(); ++i) {
        const Point& p = spot.path[i];
        assert(Adjacent(spot.path[i - 1], p) && corridor.Passable(p.x, p.y));
        for (const Threat& threat : strongWest)
            assert(std::hypot(p.x + 0.5 - threat.x, p.y + 0.5 - threat.y) >= rated.occupied);
        through = through || p.x == 23;
    }
    assert(through);

    // The same ground with the hard hitters at the gap and the light one
    // behind her: now the way out is past the one.
    std::vector<Threat> strongEast = strongWest;
    strongEast[0].rate = 0.01;
    strongEast[1].rate = strongEast[2].rate = 0.3;
    spot = FindSafeSpot(corridor, { 20, 20 }, strongEast, rated);
    assert(spot.found && spot.spot.x < 17 && spot.riskThere < spot.riskHere);
    for (const Point& p : spot.path) assert(p.x < 23);

    // An adjacent monster no longer closes the open ground behind her (the
    // head-count case above), and what cannot hurt her is not stepped away from.
    SafeSpotOptions ratedRetreat;
    ratedRetreat.risk = true;
    ratedRetreat.occupied = 1;
    ratedRetreat.lead = 1.5;
    std::vector<Threat> beside = { { 21.5, 20.5, 1 } };
    beside[0].rate = 0.1;
    spot = FindSafeSpot(field, { 20, 20 }, beside, ratedRetreat);
    assert(spot.found && spot.spot.x < 20 && spot.riskThere < spot.riskHere);
    beside[0].rate = 0;
    assert(!FindSafeSpot(field, { 20, 20 }, beside, ratedRetreat).found);

    // Fire is ground that costs. With what hits hard behind her and a band of
    // it across the corridor, the way out is through the fire and beyond it;
    // from what hits lightly it is not worth crossing.
    rated.hazards = { { 25.5, 18.5, 3, 0.25 }, { 25.5, 20.5, 3, 0.25 }, { 25.5, 22.5, 3, 0.25 } };
    assert(GroundRate(rated.hazards, 25.5, 20.5) >= 0.25 && GroundRate(rated.hazards, 21.5, 20.5) == 0);
    Grid walledBehind = corridor; // walled off behind the monster: no way past it
    for (int y = 0; y < walledBehind.height; ++y) {
        for (int x = 0; x <= 15; ++x) walledBehind.blocked[walledBehind.Index(x, y)] = 1;
    }
    std::vector<Threat> behind = { { 17.5, 20.5, 3 } };
    behind[0].rate = 0.3;
    spot = FindSafeSpot(walledBehind, { 20, 20 }, behind, rated);
    bool crossed = false;
    for (const Point& p : spot.path) crossed = crossed || GroundDanger(rated.hazards, p.x + 0.5, p.y + 0.5) > 0;
    assert(spot.found && crossed && spot.spot.x > 26 && spot.hazardThere == 0 && spot.riskThere < spot.riskHere);
    behind[0].rate = 0.01;
    spot = FindSafeSpot(walledBehind, { 20, 20 }, behind, rated);
    for (const Point& p : spot.path) assert(GroundDanger(rated.hazards, p.x + 0.5, p.y + 0.5) == 0);
    rated.hazards.clear();

    // A missile's lane costs what the missile takes, whole on its line.
    std::vector<Missile> bolt = { { 28.5, 20.5, 12.5, 20.5 } };
    bolt[0].hit = 0.5;
    assert(MissileShare(bolt, 20.5, 20.5) == 0.5 && MissileShare(bolt, 20.5, 23.5) == 0);
    SafeSpotOptions lane;
    lane.risk = true;
    lane.radius = 4;
    lane.occupied = 1;
    lane.missiles = bolt;
    spot = FindSafeSpot(field, { 20, 20 }, {}, lane);
    assert(spot.found && spot.spot.y != 20 && MissileShare(bolt, spot.spot.x + 0.5, spot.spot.y + 0.5) == 0);
    assert(spot.riskHere == 0.5 && spot.riskThere < 0.5);

    // The trade: where to cast from is where one cast's damage, as many
    // times as her life and her mana pay for between them, comes to most. One slow monster
    // (it reaches 5.9 subtiles while she casts) and a fanned volley that
    // lands best from four subtiles and little from eight.
    SafeSpotOptions cast;
    cast.risk = true;
    cast.radius = 12;
    cast.occupied = 1;
    cast.lead = 0;
    cast.volley.damage = 14;
    cast.volley.range = 12;
    cast.volley.spread = 4;
    cast.volley.close = 0.78;
    cast.volley.from = 5.5;
    cast.volley.fall = 0.22;
    cast.volley.least = 0.15;
    cast.targets = { { 26.5, 20.5, 50 } };
    cast.life = 0.8;
    cast.casts = 10;
    cast.safety = 2;
    std::vector<Threat> slow = { { 26.5, 20.5, 1 } };
    slow[0].rate = 0.2;
    slow[0].full = 3.5;
    slow[0].reach = 5.9;
    // Six subtiles off she is out of its reach and the volley lands: she stays.
    spot = FindSafeSpot(field, { 20, 20 }, slow, cast);
    assert(spot.traded && !spot.found && spot.dealtHere > 6 && spot.costHere == 0 && spot.won);
    // From fourteen off nothing lands: she comes to where it does and no nearer
    // than its reach, though a nearer cast would land more.
    spot = FindSafeSpot(field, { 12, 20 }, slow, cast);
    assert(spot.traded && spot.found && spot.dealtHere == 0 && spot.tradeThere > spot.tradeHere);
    assert(spot.spot.x == 20 && spot.costThere == 0 && spot.dealtThere > 6);
    // With mana for one cast only, that cast is made from where it lands most.
    cast.casts = 1;
    spot = FindSafeSpot(field, { 12, 20 }, slow, cast);
    assert(spot.found && spot.spot.x >= 22 && spot.costThere > 0);
    cast.casts = 10;
    // What keeps up with her leaves no ring to stand in: every cast is a
    // trade. With life to spend she takes the cast that lands; with little
    // left she stands farther off.
    slow[0].reach = 12;
    spot = FindSafeSpot(field, { 12, 20 }, slow, cast);
    assert(spot.found && spot.costThere > 0);
    const double bold = std::hypot(spot.spot.x + 0.5 - 26.5, spot.spot.y + 0.5 - 20.5);
    cast.life = 0.05;
    spot = FindSafeSpot(field, { 12, 20 }, slow, cast);
    const Point timid = spot.found ? spot.spot : Point({ 12, 20 });
    assert(std::hypot(timid.x + 0.5 - 26.5, timid.y + 0.5 - 20.5) > bold);
    cast.life = 0.8;
    slow[0].reach = 5.9;
    // Out of sight nothing lands and nothing is worth walking to.
    cast.sight = [](Point, Point) { return false; };
    spot = FindSafeSpot(field, { 12, 20 }, slow, cast);
    assert(spot.traded && !spot.found && spot.tradeThere == 0);
    cast.sight = nullptr;
    // A pack is worth more of a volley than one monster: what misses the
    // target meets its company.
    spot = FindSafeSpot(field, { 20, 20 }, slow, cast);
    const double alone = spot.dealtHere;
    cast.targets = { { 26.5, 20.5, 50 }, { 27.5, 21.5, 50 }, { 27.5, 19.5, 50 } };
    spot = FindSafeSpot(field, { 20, 20 }, slow, cast);
    assert(spot.dealtHere > alone && spot.dealtHere <= cast.volley.damage);

    // Incoming arrows need a lateral sidestep, not a retreat down their lane.
    SafeSpotOptions dodge;
    dodge.radius = 4;
    dodge.clearance = 1;
    dodge.missiles = { { 28.5, 20.5, 12.5, 20.5 } };
    assert(MissileDanger(dodge.missiles, 20.5, 20.5) == 2);
    assert(MissileDanger(dodge.missiles, 20.5, 22.5) == 0);
    const Missile* arrow = dodge.missiles.data();
    // Both endpoints miss, but the two trajectories meet halfway.
    assert(MissileDangerOnLeg(arrow,1,20.5,16.5,20.5,24.5,8) == 2);
    assert(MissileDangerOnLeg(arrow,1,20.5,16.5,20.5,24.5,16) == 0);
    // An expensive parallel shot must not change the price of crossing
    // the lighter shot. Both become relevant when standing on their lane.
    const std::vector<Missile> pair = {{28.5,20.5,12.5,20.5,.125}, {28.5,20.5,26.5,20.5,.75}};
    const auto weighted = MissileWeight::LifeShare;
    // Compare each delayed shot with starting the same straight leg at
    // the player's actual release pose with only the remaining time.
    for (int step = 0; step < 16; ++step) {
        const double release = step / 16.;
        for (double travel : {0., 2., 5., 8., 11., 16., 22.}) {
            const double pose = 16.5 + std::min(travel * release,8.);
            const double actual = MissileDangerOnLeg(arrow,1,20.5,16.5,20.5,24.5,travel,weighted,&release);
            const double expected = MissileDangerOnLeg(arrow,1,20.5,pose,20.5,24.5,travel*(1-release),weighted);
            assert(std::abs(actual - expected) < 1.e-12);
            // Check a launch at the player's then-current cell against
            // the equivalent fixed ray from that moment onward.
            const bool track = true;
            const double direction = std::floor(pose) + .5 - 20.5;
            const double factor = 16. / std::hypot(8., direction);
            const Missile aimed{28.5,20.5,28.5-8.*factor,20.5+direction*factor,.125};
            const double tracked = MissileDangerOnLeg(pair.data(),1,20.5,16.5,20.5,24.5,travel,
                                                       weighted,&release,&track);
            const double equivalent = MissileDangerOnLeg(&aimed,1,20.5,pose,20.5,24.5,travel*(1-release),weighted);
            assert(std::abs(tracked - equivalent) < 1.e-12);
        }
    }
    assert(MissileDangerOnLeg(pair.data(),2,20.5,16.5,20.5,24.5,8,weighted) == .125);
    const bool aimHere = true;
    assert(MissileDangerOnLeg(pair.data(),1,28.5,20.5,28.5,20.5,0,weighted,nullptr,&aimHere)==.125);
    assert(MissileDangerOnLeg(pair.data(),2,20.5,16.5,20.5,24.5,16,weighted) == 0);
    assert(MissileDangerOnLeg(pair.data(),2,20.5,16.5,20.5,20.5,16,weighted) == .125);
    assert(MissileDangerOnLeg(pair.data(),2,27.5,20.5,27.5,20.5,0,weighted) == .875);
    assert(MissileDangerOnLeg(pair.data(),2,27.5,20.75,27.5,20.75,8,weighted) == MissileShare(pair,27.5,20.75));
    // Stop on the arrow's path before it arrives, or stop too late.
    assert(MissileDangerOnLeg(arrow,1,20.5,16.5,20.5,20.5,16) == 2);
    assert(MissileDangerOnLeg(arrow,1,20.5,16.5,20.5,20.5,2) == 0);
    // Matched velocity, outgoing arrow, and zero-length leg.
    assert(MissileDangerOnLeg(arrow,1,28.5,20.5,12.5,20.5,16) == 2);
    assert(MissileDangerOnLeg(arrow,1,29,20.5,34,20.5,4) == 0);
    assert(MissileDangerOnLeg(arrow,1,20.5,20.5,20.5,20.5,8) == 2);
    spot = FindSafeSpot(field, {20, 20}, {}, dodge);
    assert(spot.found && spot.missileHere == 2 && spot.missileThere == 0);
    assert(std::abs(spot.spot.y - 20) >= 2 && spot.path.size() <= 4);
    // A vertical arrow offers symmetric east/west escapes. Heading only breaks ties.
    SafeSpotOptions passage = dodge;
    passage.missiles = {{20.5, 28.5, 20.5, 12.5}};
    const SafeSpot unbiased = FindSafeSpot(field, {20, 20}, {}, passage);
    passage.headingX = 1;
    const SafeSpot eastward = FindSafeSpot(field, {20, 20}, {}, passage);
    passage.headingX = -1;
    const SafeSpot westward = FindSafeSpot(field, {20, 20}, {}, passage);
    assert(eastward.found && westward.found && eastward.spot.x > 20 && westward.spot.x < 20);
    assert(eastward.missileThere == 0 && westward.missileThere == 0);
    assert(eastward.dangerThere == westward.dangerThere && eastward.path.size() == westward.path.size());
    passage.headingX = 0;
    const SafeSpot zeroHeading = FindSafeSpot(field, {20, 20}, {}, passage);
    assert(zeroHeading.spot == unbiased.spot && zeroHeading.path == unbiased.path
        && zeroHeading.dangerThere == unbiased.dangerThere);
    passage.headingX = 1e300;
    assert(FindSafeSpot(field, {20, 20}, {}, passage).spot == eastward.spot);
    // Even a small superior safety score wins over the preferred direction.
    passage.lead = 0;
    const std::vector<Threat> slightEastDanger = {{30.5, 20.5, 0.01}};
    const SafeSpot saferWest = FindSafeSpot(field, {20, 20}, slightEastDanger, passage);
    assert(saferWest.found && saferWest.spot.x < 20);
    // On the way somewhere, onward counts for more than that: the dodge goes
    // on out of the lane, and no farther back than it must.
    passage.headingWeight = 0.08;
    const SafeSpot onward = FindSafeSpot(field, {20, 20}, slightEastDanger, passage);
    assert(onward.found && onward.spot.x > 20 && onward.missileThere == 0);
    assert(onward.spot.x >= eastward.spot.x);
    passage.headingX = 0; passage.headingY = 1; // along the arrow's own line there is no way out of it: aside still
    const SafeSpot along = FindSafeSpot(field, {20, 20}, {}, passage);
    assert(along.found && along.missileThere == 0 && along.spot.x != 20);
    passage.headingX = 1e300; passage.headingY = 0;
    passage.headingWeight = 0;
    passage.liveBlocked = [](int x, int) { return x > 20; };
    const SafeSpot blockedEast = FindSafeSpot(field, {20, 20}, {}, passage);
    assert(blockedEast.found && blockedEast.spot.x < 20);
    for (size_t i = 1; i < blockedEast.path.size(); ++i) {
        const Point a = blockedEast.path[i-1], b = blockedEast.path[i];
        assert(field.Passable(b.x,b.y) && !passage.liveBlocked(b.x,b.y) && Adjacent(a,b));
        if (a.x != b.x && a.y != b.y)
            assert(!passage.liveBlocked(a.x,b.y) && !passage.liveBlocked(b.x,a.y));
    }
    SafeSpotOptions headedRetreat = retreat;
    headedRetreat.headingX = -1;
    const SafeSpot occupiedEscape = FindSafeSpot(retreatWalls, {20,20}, adjacent, headedRetreat);
    assert(occupiedEscape.found);
    for (const Point& p : occupiedEscape.path) {
        assert(retreatWalls.Passable(p.x,p.y) && !headedRetreat.liveBlocked(p.x,p.y));
        assert(std::hypot(p.x+0.5-adjacent[0].x,p.y+0.5-adjacent[0].y) >= headedRetreat.occupied);
    }
    assert(!FindSafeSpot(retreatCorner, {20,20}, adjacent, headedRetreat).found);
    passage.liveBlocked = nullptr;
    passage.missiles.clear();
    passage.travelWeight = 0;
    assert(!FindSafeSpot(field, {20,20}, {}, passage).found); // equal to staying cannot initiate movement
    // Footprints and walls still constrain the side chosen for the dodge.
    dodge.liveBlocked = [](int, int y) { return y < 20; };
    spot = FindSafeSpot(field, {20, 20}, {{23.5, 20.5, 1}}, dodge);
    assert(spot.found && spot.spot.y >= 22 && spot.missileThere == 0);
    for (size_t i = 1; i < spot.path.size(); ++i) {
        const auto p = spot.path[i];
        assert(p.y >= 20 && field.Passable(p.x, p.y) && Adjacent(spot.path[i-1], p));
        assert(std::hypot(p.x + 0.5 - 23.5, p.y + 0.5 - 20.5) >= dodge.occupied);
    }
    dodge.liveBlocked = nullptr;
    dodge.missiles = {{23.5, 20.5, 30.5, 20.5}};
    assert(!FindSafeSpot(field, {20, 20}, {}, dodge).found); // receding arrow
    dodge.missiles = {{21, 20.5, 30, 20.5}};
    assert(!FindSafeSpot(field, {20, 20}, {}, dodge).found); // just passed, still within one subtile
    dodge.missiles = {{20.5, 20.5, 20.5, 20.5}};
    assert(!FindSafeSpot(field, {20, 20}, {}, dodge).found); // stationary effect

    // Coverage plan: every reachable block appears once; walls split nothing reachable.
    Grid rooms;
    rooms.Reset(0, 0, 60, 36);
    std::fill(rooms.blocked.begin(), rooms.blocked.end(), uint8_t(0));
    std::fill(rooms.level.begin(), rooms.level.end(), uint16_t(1));
    for (int y = 0; y < 36; ++y) {
        if (y != 18) rooms.blocked[rooms.Index(30, y)] = 1; // wall with one door
    }
    for (int y = 0; y < 36; ++y) {
        for (int x = 50; x < 60; ++x) rooms.blocked[rooms.Index(x, y)] = (x == 50 && y < 30) ? 1 : rooms.blocked[rooms.Index(x, y)];
    }
    const std::vector<Point> tour = PlanCoverage(rooms, { 2, 2 }, 12);
    assert(!tour.empty() && tour.size() <= size_t(5 * 3));
    for (const Point& p : tour) assert(rooms.Passable(p.x, p.y));
    for (size_t i = 0; i < tour.size(); ++i) {
        for (size_t j = i + 1; j < tour.size(); ++j) assert(!(tour[i] == tour[j]));
    }
    // Every reachable cell is within reach of some tour point (block size bound).
    for (int y = 0; y < 36; ++y) {
        for (int x = 0; x < 60; ++x) {
            if (!rooms.Passable(x, y)) continue;
            double nearest = 1e9;
            for (const Point& p : tour) nearest = std::min(nearest, std::hypot(double(p.x - x), double(p.y - y)));
            assert(nearest <= 12 * 1.5);
        }
    }
    // The tour starts in the start block and does not jump back and forth across
    // the wall more than needed: crossings of x = 30 are at most 2.
    assert(tour.front().x < 12 && tour.front().y < 12);
    int crossings = 0;
    for (size_t i = 1; i < tour.size(); ++i) crossings += (tour[i - 1].x < 30) != (tour[i].x < 30) ? 1 : 0;
    assert(crossings <= 2);

    {
        Pathing::Grid raw;
        raw.Reset(0, 0, 60, 30);
        std::fill(raw.blocked.begin(), raw.blocked.end(), uint8_t(0));
        std::fill(raw.level.begin(), raw.level.end(), uint16_t(1));
        // Two rooms with a two-subtile doorway, closed by the one-cell margin.
        for (int y = 0; y < 30; ++y)
            if (y != 14 && y != 15) raw.blocked[raw.Index(30, y)] = 1;
        auto doorInflated = raw;
        doorInflated.Inflate(1);
        const Pathing::Point start{5, 15}, goal{50, 15};
        const auto exactPath = Pathing::FindPath(raw, start, goal);
        const auto paddedPath = Pathing::FindPath(doorInflated, start, goal);
        const auto doorTour = Pathing::PlanCoverage(raw, start, 12, 1);
        const auto rightPoints = std::count_if(doorTour.begin(), doorTour.end(), [](auto p){return p.x > 30;});
        assert(!exactPath.empty() && paddedPath.empty() && rightPoints > 0);
        Point frontier;
        int steps = 0;
        assert(FindNearest(raw, start, 1, [](int x, int) { return x > 30; }, frontier, steps));
        assert(frontier.x > 30 && steps > 0);
        Grid corner;
        corner.Reset(0, 0, 3, 3);
        std::fill(corner.level.begin(), corner.level.end(), uint16_t(1));
        corner.blocked[corner.Index(0, 0)] = corner.blocked[corner.Index(1, 1)] = 0;
        assert(!FindNearest(corner, {0, 0}, 1, [](int x, int y) { return x == 1 && y == 1; }, frontier, steps));
        assert(FindPath(corner, {0, 0}, {1, 1}).empty());
        assert(PlanCoverage(corner, {0, 0}, 2, 1).size() == 1);

    }

    // Compute budget: planning a large open level (Blood Moor is 480 x 280) must
    // stay a few passes over the grid, so that it fits in a game frame.
    Grid large;
    large.Reset(0, 0, 480, 280);
    std::fill(large.blocked.begin(), large.blocked.end(), uint8_t(0));
    std::fill(large.level.begin(), large.level.end(), uint16_t(1));
    const auto began = std::chrono::steady_clock::now();
    Work = 0;
    const std::vector<Point> sweep = PlanCoverage(large, { 5, 5 }, 12);
    const int64_t planned = Work;
    const double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - began).count();
    std::printf("coverage plan for 480x280: %zu points in %.1f ms\n", sweep.size(), ms);
    std::fflush(stdout);
    assert(sweep.size() == size_t(40 * 24));
    // Held as work, not as time (see Work): the mask, the flood, one pass over
    // what it reached, the block edges and the order.
    std::printf("coverage plan for 480x280: %lld cell visits, %.1f a cell\n", (long long)planned, double(planned) / (480 * 280));
    std::fflush(stdout);
    assert(planned > 0 && planned <= int64_t(4) * 480 * 280);

    CheckMovementStart();
    CheckExploration();
    CheckExploreContinuation();
    CheckGroundHazards();
    CheckGridMerge();
    CheckSafeSpotRaster();
    CheckMissileSightCache();
    CheckSafeSpotContinuation();
    CheckSafeSpotProgressGoal();
    CheckSafeSpotProgressWork(false);
    CheckSafeSpotPair();
    CheckSafeLeg();
    CheckShortenLocalLine();
    CheckCoordinateFootprint();
    {
        // Ground to keep off: the way goes around a zone, and a zone that
        // holds the start or the goal is not marked at all.
        Grid open;
        open.Reset(0, 0, 60, 30);
        for (auto& cell : open.level) cell = 1;
        for (auto& cell : open.blocked) cell = 0;
        const Point from{ 5, 15 }, to{ 55, 15 };
        const std::vector<Zone> pack{ { 30.0, 15.0, 8.0 } };
        Grid around = open;
        assert(BlockZones(around, pack, from, &to) == 1);
        const auto direct = FindPath(open, from, to), detour = FindPath(around, from, to);
        assert(!direct.empty() && !detour.empty()); // diagonal steps make the way round no longer in cells
        for (const Point& p : detour) {
            const double dx = p.x + 0.5 - 30.0, dy = p.y + 0.5 - 15.0;
            assert(dx * dx + dy * dy > 8.0 * 8.0);
        }
        for (const Point& p : Simplify(around, detour, 15)) assert(around.Passable(p.x, p.y));
        Grid here = open;
        assert(BlockZones(here, { { 6.0, 15.0, 8.0 } }, from, &to) == 0 && here.Passable(8, 15));
        Grid there = open;
        assert(BlockZones(there, { { 54.0, 15.0, 8.0 } }, from, &to) == 0 && there.Passable(52, 15));
        // A zone across the whole passage leaves no way round within the search bound.
        Grid closed = open;
        assert(BlockZones(closed, { { 30.0, 15.0, 20.0 } }, from, &to) == 1);
        assert(FindPath(closed, from, to, 150000).empty());

        // The only passage crosses the entire profile. At unit pace the three
        // exposed centers add 1.5 + 2 + 1.5 steps to the 50 straight steps.
        Grid priceLane = open;
        for (int y = 0; y < priceLane.height; ++y) if (y != 15)
            for (int x = 0; x < priceLane.width; ++x) priceLane.blocked[priceLane.Index(x,y)] = 1;
        const Zone hot{30.5,15.5,2,2}, flat{30.5,15.5,0.5}, high{30.5,15.5,2,25.5};
        auto goal = [to](int x, int y) { return x == to.x && y == to.y; };
        for (size_t chunk : {size_t(1),size_t(7),size_t(4096)}) {
            Grid mask = priceLane;
            std::vector<uint8_t> price;
            BlockZones(mask,{hot},from,&to,false,&price);
            assert(mask.Passable(28,15) && price[mask.Index(29,15)] == 15 && price[mask.Index(30,15)] == 20);
            PathSearch priced(priceLane,mask,from,goal,to,8,2000000,std::move(price));
            while (priced.Step(chunk) == PathSearchStatus::Running) {}
            assert(priced.CostTenths() == 550 && priced.Result() == direct);
        }
        for (bool reverse : {false,true}) {
            auto zones = std::vector<Zone>{hot,flat,hot};
            if (reverse) std::swap(zones[0],zones[1]);
            Grid mask = priceLane;
            std::vector<uint8_t> price;
            BlockZones(mask,zones,from,&to,false,&price);
            assert(price[mask.Index(30,15)] == 0 && price[mask.Index(29,15)] == 30);
            PathSearch priced(priceLane,mask,from,goal,to,8,2000000,std::move(price));
            while (priced.Step(127) == PathSearchStatus::Running) {}
            assert(priced.CostTenths() == 630); // two doubled shoulders and one flat 8x cell
        }
        std::vector<uint8_t> price;
        Grid mask = open;
        BlockZones(mask,{high,high},from,&to,false,&price);
        assert(price[mask.Index(29,15)] == 255);
        BlockZones(mask,{flat},from,&to,false,&price);
        assert(price.empty()); // legacy binary mask needs no extra grid
        bool invalid = false;
        try { PathSearch bad(open,mask,from,goal,to,3,100,{1}); }
        catch (const std::invalid_argument&) { invalid = true; }
        assert(invalid);
    }

    {
        // A doorway the margin closes: the route keeps to open ground and
        // squeezes only at the door, where the plain shortest path on the
        // exact grid runs along the wall's foot on both sides.
        Grid exact;
        exact.Reset(0, 0, 40, 16);
        for (auto& cell : exact.level) cell = 1;
        for (auto& cell : exact.blocked) cell = 0;
        for (int x = 0; x < 40; ++x) if (x != 30) exact.blocked[exact.Index(x, 8)] = 1;
        Grid padded = exact;
        padded.Inflate(1);
        const Point from{ 3, 12 }, to{ 3, 4 };
        const GoalTest there = [to](int x, int y) { return x == to.x && y == to.y; };
        assert(FindPath(padded, from, to).empty());
        auto inMargin = [&padded](const std::vector<Point>& cells) {
            int count = 0;
            for (const Point& p : cells) if (!padded.Passable(p.x, p.y)) ++count;
            return count;
        };
        const auto hugging = FindPath(exact, from, to);
        const auto squeezing = FindPathSqueezing(exact, padded, from, there, to);
        assert(!hugging.empty() && !squeezing.empty());
        assert(inMargin(hugging) > 20 && inMargin(squeezing) == 3);
        for (size_t chunk : {size_t(1), size_t(9), size_t(4096)}) {
            PathSearch resumable(exact, padded, from, there, to);
            FinishPath(resumable, chunk, PathSearchStatus::Found, squeezing);
            PathSearch limited(exact, padded, from, there, to, 12, 1);
            FinishPath(limited, chunk, PathSearchStatus::Limit, {});
        }
        assert(FindPathSqueezing(exact, padded, from, there, to, 12, 1).empty());
        assert(FindPathSqueezing(exact, padded, from, there, to, 0) == hugging);
        const auto legs = SimplifySqueezing(exact, padded, squeezing, 15);
        assert(legs.front() == from && legs.back() == to);
        for (size_t i = 1; i < legs.size(); ++i) {
            const Point a = legs[i - 1], b = legs[i];
            const int cells = std::max(std::abs(b.x - a.x), std::abs(b.y - a.y));
            assert(LineClear(padded, a, b) || (cells <= 3 && LineClear(exact, a, b)));
        }
        // With open ground everywhere it is the ordinary shortest path.
        Grid open = exact;
        for (auto& cell : open.blocked) cell = 0;
        assert(FindPathSqueezing(open, open, from, there, to).size() == FindPath(open, from, to).size());
    }

    {
        // The sweep of a level, walked on paper: how many steps until nothing
        // worth searching is left, with sight as the game marks it.
        auto mark = [](const Grid& grid, std::vector<uint8_t>& seen, Point from, int radius) {
            for (int y = from.y - radius; y <= from.y + radius; ++y) {
                for (int x = from.x - radius; x <= from.x + radius; ++x) {
                    if (!grid.Contains(x, y) || (x - from.x) * (x - from.x) + (y - from.y) * (y - from.y) > radius * radius) continue;
                    const size_t index = grid.Index(x, y);
                    if (!seen[index] && (grid.blocked[index] || LineClear(grid, from, { x, y }))) seen[index] = 1;
                }
            }
        };
        auto walk = [&mark](const Grid& grid, Point start, bool organized) {
            std::vector<uint8_t> seen(grid.blocked.size(), 0);
            ExploreOptions options;
            options.organized = organized;
            Point at = start;
            int walked = 0;
            mark(grid, seen, at, 24);
            for (int legs = 0; legs < 2000; ++legs) {
                const ExploreChoice choice = ChooseExploration(grid, at, 1, seen, options);
                if (!choice.found) return walked;
                const auto path = FindPath(grid, at, choice.point);
                assert(!path.empty());
                options.headingX = choice.point.x - at.x; options.headingY = choice.point.y - at.y;
                for (size_t i = 1; i < path.size(); ++i) {
                    at = path[i]; ++walked;
                    if (i % 2 == 0 || i + 1 == path.size()) mark(grid, seen, at, 24);
                    const int dx = choice.point.x - at.x, dy = choice.point.y - at.y;
                    if (seen[grid.Index(choice.point.x, choice.point.y)] && dx * dx + dy * dy <= 144) break;
                }
            }
            assert(false && "sweep did not finish");
            return walked;
        };
        auto carve = [](Grid& grid, int left, int top, int right, int bottom) {
            for (int y = top; y <= bottom; ++y) for (int x = left; x <= right; ++x) grid.blocked[grid.Index(x, y)] = 0;
        };
        // A long passage with rooms off both sides, entered at one end.
        Grid hall;
        hall.Reset(0, 0, 420, 120);
        for (auto& cell : hall.level) cell = 1;
        carve(hall, 2, 54, 417, 65);
        for (int i = 0; i < 8; ++i) {
            const int x = 30 + i * 48;
            if (i % 2 == 0) { carve(hall, x, 8, x + 34, 44); carve(hall, x + 14, 45, x + 19, 53); }
            else { carve(hall, x, 75, x + 34, 111); carve(hall, x + 14, 66, x + 19, 74); }
        }
        // A cave: a trunk with branches of different lengths, some forked.
        Grid cave;
        cave.Reset(0, 0, 360, 260);
        for (auto& cell : cave.level) cell = 1;
        carve(cave, 4, 124, 355, 135);
        for (int i = 0; i < 6; ++i) {
            const int x = 40 + i * 52, reach = 40 + (i * 37) % 70;
            if (i % 2 == 0) {
                carve(cave, x, 124 - reach, x + 9, 123);
                if (i % 4 == 0) carve(cave, x - 30, 124 - reach, x + 40, 133 - reach);
            } else {
                carve(cave, x, 136, x + 9, 135 + reach);
                carve(cave, x, 126 + reach, x + 45, 135 + reach);
            }
        }
        // Open ground with a few walls.
        Grid meadow;
        meadow.Reset(0, 0, 300, 220);
        for (auto& cell : meadow.level) cell = 1;
        carve(meadow, 2, 2, 297, 217);
        for (int i = 0; i < 5; ++i) for (int y = 30 + i * 30; y < 60 + i * 30; ++y) meadow.blocked[meadow.Index(50 + i * 45, y)] = 1;
        const struct { const char* name; const Grid* grid; Point start; double bound; } maps[] = {
            { "hall with side rooms", &hall, { 6, 60 }, 1.05 }, { "branching cave", &cave, { 8, 130 }, 0.8 },
            { "open field", &meadow, { 10, 110 }, 0.85 } };
        for (const auto& map : maps) {
            const int before = walk(*map.grid, map.start, false), after = walk(*map.grid, map.start, true);
            // Never much worse than the earlier ranking, and a quarter better where there are branches to miss.
            assert(after <= before * map.bound);
            std::printf("sweep of %s: %d steps organized, %d by ground gained per step\n", map.name, after, before);
        }
    }

    std::puts("pathfinding checks passed");
    return 0;
}
