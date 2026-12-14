#include "headers/navigation_fields.h"
#include "headers/melee_geometry.h"
#include "headers/contact_kernel.h"
#include <algorithm>
#include <cassert>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <limits>
#include <map>
#include <queue>
#include <random>
#include <stdexcept>
#include <string_view>

#ifdef NDEBUG
#error Build this self-check with assertions enabled.
#endif

using namespace Pathing;

namespace {

Grid OpenGrid(int width, int height, int originX = 0, int originY = 0) {
    Grid grid;
    grid.originX = originX;
    grid.originY = originY;
    grid.width = width;
    grid.height = height;
    grid.blocked.assign(size_t(width)*height, 0);
    return grid;
}

bool Near(double a, double b) { return std::abs(a-b) < 1e-10; }

// Independent per-speed reference: full shortest-distance solve, then divide.
std::vector<double> ReferenceMonsters(const Grid& grid, const std::vector<ArrivalSource>& sources) {
    const double infinity = std::numeric_limits<double>::infinity();
    std::vector<double> result(grid.blocked.size(), infinity);
    std::map<double, std::vector<Point>> groups;
    for (const auto& source : sources) groups[source.speed].push_back({source.x,source.y});
    for (const auto& group : groups) {
        std::vector<double> distance(grid.blocked.size(), infinity);
        using Entry = std::pair<double,size_t>;
        std::priority_queue<Entry,std::vector<Entry>,std::greater<Entry>> queue;
        for (const auto& source : group.second) {
            const size_t index = grid.Index(source.x,source.y);
            if (!grid.Passable(source.x,source.y) || distance[index] == 0) continue;
            distance[index] = 0;
            queue.push({0,index});
        }
        while (!queue.empty()) {
            const auto entry = queue.top();
            queue.pop();
            if (entry.first != distance[entry.second]) continue;
            const int x = grid.originX+int(entry.second%grid.width);
            const int y = grid.originY+int(entry.second/grid.width);
            for (int dy = -1; dy <= 1; ++dy) {
                for (int dx = -1; dx <= 1; ++dx) {
                    if ((!dx && !dy) || !grid.Passable(x+dx,y+dy)) continue;
                    if (dx && dy && (!grid.Passable(x+dx,y) || !grid.Passable(x,y+dy))) continue;
                    const size_t next = grid.Index(x+dx,y+dy);
                    const double candidate = entry.first+(dx && dy ? std::sqrt(2.0) : 1.0);
                    if (candidate >= distance[next]) continue;
                    distance[next] = candidate;
                    queue.push({candidate,next});
                }
            }
        }
        for (size_t i = 0; i < result.size(); ++i) result[i] = (std::min)(result[i],distance[i]/group.first);
    }
    return result;
}

void CheckRandomMonsterFields() {
    std::mt19937 random(4242);
    for (int trial = 0; trial < 150; ++trial) {
        Grid grid = OpenGrid(2+random()%15, 2+random()%13, -100, 200);
        for (auto& cell : grid.blocked) cell = random()%100 < unsigned(trial%50);
        std::vector<ArrivalSource> sources;
        const unsigned count = random()%21;
        for (unsigned i = 0; i < count; ++i) {
            const int x = grid.originX+int(random()%grid.width);
            const int y = grid.originY+int(random()%grid.height);
            const double speed = 0.125+double(random()%1000)/137;
            sources.push_back({x,y,speed});
            if (i%4 == 0) sources.push_back({x,y,speed});
        }
        const auto actual = MonsterArrivalTimes(grid,sources);
        const auto expected = ReferenceMonsters(grid,sources);
        for (size_t i = 0; i < actual.size(); ++i)
            assert((std::isinf(actual[i]) && std::isinf(expected[i])) || Near(actual[i],expected[i]));
    }
}

template<class Exception, class F>
void Throws(F fn) {
    bool caught = false;
    try { fn(); } catch (const Exception&) { caught = true; }
    assert(caught);
}

void CheckTopologyAndBodies() {
    Grid grid = OpenGrid(3, 3, 100, 200);
    grid.blocked[1] = grid.blocked[3] = 1;
    const auto fields = BuildNavigationFields(grid);
    assert(fields.component[0] != 0 && fields.component[4] != 0);
    assert(fields.component[0] != fields.component[4]);
    assert(fields.component[1] == 0);
    const auto times = PlayerArrivalTimes(grid, {100,200}, 2);
    assert(times[0] == 0 && std::isinf(times[4]));
    assert(std::isinf(times[1]));
    assert(std::isinf(MonsterArrivalTimes(grid, {{100,200,2}})[4]));
    const auto blocked = PlayerArrivalTimes(grid, {101,200}, 2);
    for (double t : blocked) assert(std::isinf(t));

    grid = OpenGrid(5, 3);
    for (int y = 0; y < 3; ++y) grid.blocked[size_t(y)*5+2] = y != 1;
    std::vector<uint8_t> body(15, 0);
    body[7] = 1;
    assert(std::isfinite(PlayerArrivalTimes(grid, {0,1}, 1)[9]));
    assert(std::isinf(PlayerArrivalTimes(grid, {0,1}, 1, body)[9]));
    assert(Near(MonsterArrivalTimes(grid, {{2,1,2}})[9], 1));
    assert(grid.blocked[7] == 0); // Occupancy never mutates static collision.

    grid = OpenGrid(2, 2);
    body.assign(4, 0);
    body[1] = body[2] = 1;
    assert(std::isinf(PlayerArrivalTimes(grid, {0,0}, 1, body)[3]));
    assert(Near(PlayerArrivalTimes(grid, {0,0}, 2)[3], std::sqrt(2.0)/2));
}

void CheckMonsterSpeeds() {
    const Grid grid = OpenGrid(11, 1);
    // Slow source owns x=2 at time zero, but fast source reaches x=10 first.
    // A single winning label at x=2 would wrongly suppress that fast wave.
    const auto times = MonsterArrivalTimes(grid, {{0,0,10}, {2,0,1}});
    assert(Near(times[2], 0) && Near(times[10], 1));
    const auto equal = MonsterArrivalTimes(grid, {{0,0,2}, {10,0,2}, {0,0,2}});
    for (int x = 0; x < 11; ++x) assert(Near(equal[x], (std::min)(x,10-x)/2.0));
    const auto unquantized = MonsterArrivalTimes(grid, {{0,0,2}, {0,0,2.000001}});
    assert(Near(unquantized[10], 10/2.000001));
    for (double t : MonsterArrivalTimes(grid, {})) assert(std::isinf(t));

    Grid maze = OpenGrid(13, 9, -40, 70);
    for (size_t i = 0; i < maze.blocked.size(); ++i) maze.blocked[i] = i % 11 == 4;
    const std::vector<ArrivalSource> sources = {{-40,70,2}, {-28,78,7}, {-34,74,2}};
    const auto combined = MonsterArrivalTimes(maze, sources);
    std::vector<double> oracle(combined.size(), std::numeric_limits<double>::infinity());
    for (const auto& source : sources) {
        const auto individual = PlayerArrivalTimes(maze, {source.x,source.y}, source.speed);
        for (size_t i = 0; i < oracle.size(); ++i) oracle[i] = (std::min)(oracle[i], individual[i]);
    }
    for (size_t i = 0; i < oracle.size(); ++i)
        assert((std::isinf(oracle[i]) && std::isinf(combined[i])) || Near(oracle[i],combined[i]));
    Grid translated = maze;
    translated.originX += 1000;
    translated.originY -= 2000;
    const auto translatedTimes = MonsterArrivalTimes(translated, {{960,-1930,2}, {972,-1922,7}, {966,-1926,2}});
    assert(translatedTimes == combined);
    assert(BuildNavigationFields(translated).component == BuildNavigationFields(maze).component);
}

void CheckClearance() {
    Grid grid = OpenGrid(9, 9);
    auto fields = BuildNavigationFields(grid);
    assert(Near(fields.wallClearance[0], 1));
    assert(Near(fields.wallClearance[40], 5));
    grid.blocked[30] = 1; // (3,3)
    fields = BuildNavigationFields(grid);
    assert(fields.wallClearance[30] == 0);
    assert(Near(fields.wallClearance[40], std::sqrt(2.0)));
    // Compare the linear transform against exhaustive geometric distances.
    for (size_t i = 0; i < grid.blocked.size(); ++i) grid.blocked[i] = i % 13 == 5;
    fields = BuildNavigationFields(grid);
    for (int y = 0; y < grid.height; ++y) {
        for (int x = 0; x < grid.width; ++x) {
            double expected = double((std::min)({x+1,y+1,grid.width-x,grid.height-y}));
            for (int wy = 0; wy < grid.height; ++wy) {
                for (int wx = 0; wx < grid.width; ++wx) {
                    if (!grid.blocked[size_t(wy)*grid.width+wx]) continue;
                    const int dx = std::abs(x-wx), dy = std::abs(y-wy);
                    expected = (std::min)(expected, double((std::max)(dx,dy)) + (std::sqrt(2.0)-1)*(std::min)(dx,dy));
                }
            }
            assert(Near(fields.wallClearance[size_t(y)*grid.width+x], expected));
        }
    }
}

void CheckValidation() {
    const Grid grid = OpenGrid(2, 2);
    for (double speed : {0.0, -1.0, std::numeric_limits<double>::infinity(), std::numeric_limits<double>::quiet_NaN()}) {
        Throws<std::invalid_argument>([&] { PlayerArrivalTimes(grid, {0,0}, speed); });
        Throws<std::invalid_argument>([&] { MonsterArrivalTimes(grid, {{0,0,speed}}); });
    }
    Throws<std::invalid_argument>([&] { PlayerArrivalTimes(grid, {0,0}, 1, {1}); });
    Throws<std::invalid_argument>([&] { PlayerArrivalTimes(grid, {-1,0}, 1); });
    Throws<std::invalid_argument>([&] { MonsterArrivalTimes(grid, {{2,0,1}}); });
    Throws<std::overflow_error>([&] { PlayerArrivalTimes(grid, {0,0}, std::numeric_limits<double>::denorm_min()); });
    Throws<std::overflow_error>([&] { MonsterArrivalTimes(grid, {{0,0,std::numeric_limits<double>::denorm_min()}}); });
    const double tiny = std::numeric_limits<double>::denorm_min();
    assert(MonsterArrivalTimes(OpenGrid(1,1), {{0,0,tiny}})[0] == 0);
    Grid isolated = grid;
    isolated.blocked = {0,1,1,1};
    const auto isolatedTimes = MonsterArrivalTimes(isolated, {{0,0,tiny}});
    assert(isolatedTimes[0] == 0 && std::isinf(isolatedTimes[3]));
    for (double time : MonsterArrivalTimes(isolated, {{1,1,tiny}})) assert(std::isinf(time));
    Grid bad = grid;
    bad.width = -1;
    Throws<std::invalid_argument>([&] { BuildNavigationFields(bad); });
    bad = grid;
    bad.width = 0;
    bad.blocked.clear();
    Throws<std::invalid_argument>([&] { BuildNavigationFields(bad); });
    bad = grid;
    bad.blocked.pop_back();
    Throws<std::invalid_argument>([&] { MonsterArrivalTimes(bad, {}); });
    bad = grid;
    bad.originX = INT32_MAX;
    Throws<std::invalid_argument>([&] { BuildNavigationFields(bad); });
    bad = grid;
    bad.width = bad.height = INT32_MAX;
    bad.originX = bad.originY = 0;
    Throws<std::length_error>([&] { BuildNavigationFields(bad); });
    assert(BuildNavigationFields(Grid{}).component.empty());
    assert(MonsterArrivalTimes(Grid{}, {}).empty());
}

// Walk every witness forward, independently checking geometry and both endpoint
// deadlines throughout each edge, rather than re-running backward propagation.
void VerifyRetreatWitnesses(const Grid& grid, double speed, const std::vector<double>& deadlines,
    const std::vector<Point>& refuges, double horizon, const std::vector<uint8_t>& bodies,
    const RetreatField& field) {
    const size_t cells = grid.blocked.size();
    const auto open = [&](int x, int y) {
        return grid.Passable(x,y) && (bodies.empty() || !bodies[grid.Index(x,y)]);
    };
    for (size_t start = 0; start < cells; ++start) {
        if (field.next[start] == -1) {
            assert(field.latestDeparture[start] == -std::numeric_limits<double>::infinity());
            continue;
        }
        std::vector<bool> seen(cells, false);
        size_t cell = start;
        double time = field.latestDeparture[start];
        for (;;) {
            assert(cell < cells && !seen[cell]);
            seen[cell] = true;
            const int x = grid.originX + int(cell%grid.width), y = grid.originY + int(cell/grid.width);
            assert(open(x,y) && time <= deadlines[cell] + 1e-10);
            const int32_t next = field.next[cell];
            assert(next >= 0 && size_t(next) < cells);
            if (size_t(next) == cell) {
                assert(std::find(refuges.begin(),refuges.end(),Point{x,y}) != refuges.end());
                assert(time <= horizon + 1e-10);
                break;
            }
            const int nx = grid.originX + next%grid.width, ny = grid.originY + next/grid.width;
            const int dx = std::abs(nx-x), dy = std::abs(ny-y);
            assert(dx <= 1 && dy <= 1 && dx+dy > 0 && open(nx,ny));
            if (dx && dy) assert(open(nx,y) && open(x,ny));
            time += (dx && dy ? std::sqrt(2.0) : 1.0)/speed;
            assert(time <= deadlines[cell] + 1e-10 && time <= deadlines[next] + 1e-10);
            assert(time <= field.latestDeparture[next] + 1e-10);
            cell = size_t(next);
        }
    }
}

void CheckRetreatFields() {
    const double infinity = std::numeric_limits<double>::infinity();
    Grid grid = OpenGrid(4,1,-20,30);
    std::vector<double> deadlines(4,infinity);
    std::vector<Point> refuges = {{-17,30}};
    auto field = LatestRetreatDepartures(grid,1,deadlines,refuges,10);
    assert(field.latestDeparture == std::vector<double>({7,8,9,10}));
    assert(field.next == std::vector<int32_t>({1,2,3,3}));
    VerifyRetreatWitnesses(grid,1,deadlines,refuges,10,{},field);
    deadlines[1] = 2;
    field = LatestRetreatDepartures(grid,1,deadlines,refuges,10);
    assert(field.latestDeparture == std::vector<double>({0,1,9,10}));
    VerifyRetreatWitnesses(grid,1,deadlines,refuges,10,{},field);
    deadlines[0] = 0.5;
    field = LatestRetreatDepartures(grid,1,deadlines,refuges,10);
    assert(field.latestDeparture[0] == -0.5 && field.next[0] == 1);
    VerifyRetreatWitnesses(grid,1,deadlines,refuges,10,{},field);
    deadlines[3] = 0;
    field = LatestRetreatDepartures(grid,1,deadlines,refuges,10);
    assert(field.latestDeparture == std::vector<double>({-3,-2,-1,0}));
    VerifyRetreatWitnesses(grid,1,deadlines,refuges,10,{},field);

    grid = OpenGrid(5,3);
    deadlines.assign(15,infinity);
    refuges = {{4,1}};
    grid.blocked[7] = 1;
    field = LatestRetreatDepartures(grid,1,deadlines,refuges,10);
    const double detour = 2+2*std::sqrt(2.0);
    assert(Near(field.latestDeparture[5],10-detour) && field.next[7] == -1);
    VerifyRetreatWitnesses(grid,1,deadlines,refuges,10,{},field);
    grid.blocked[7] = 0;
    deadlines[7] = 1;
    field = LatestRetreatDepartures(grid,1,deadlines,refuges,10);
    // The four-step shortest route crosses the early deadline. The longer
    // upper route permits departure at 10-(2+2sqrt(2)), not the shortcut's -1.
    assert(PlayerArrivalTimes(grid,{0,1},1)[9] == 4);
    assert(Near(field.latestDeparture[5],10-detour) && field.next[5] == 1);
    VerifyRetreatWitnesses(grid,1,deadlines,refuges,10,{},field);
    assert(grid.blocked[7] == 0 && deadlines[7] == 1);

    deadlines.assign(15,infinity);
    grid.blocked[2] = grid.blocked[12] = 1; // single doorway at (2,1)
    field = LatestRetreatDepartures(grid,1,deadlines,refuges,10);
    assert(field.latestDeparture[5] == 6);
    std::vector<uint8_t> bodies(15,0);
    bodies[7] = 1;
    field = LatestRetreatDepartures(grid,1,deadlines,refuges,10,bodies);
    assert(field.next[5] == -1 && field.next[7] == -1 && field.latestDeparture[5] == -infinity);
    VerifyRetreatWitnesses(grid,1,deadlines,refuges,10,bodies,field);
    bodies[7] = 0;
    bodies[9] = 1;
    field = LatestRetreatDepartures(grid,1,deadlines,refuges,10,bodies);
    for (int32_t next : field.next) assert(next == -1); // occupied sole refuge
    assert(LatestRetreatDepartures(grid,1,deadlines,{},10).next == field.next);

    grid = OpenGrid(2,2);
    deadlines.assign(4,infinity);
    refuges = {{1,1}};
    bodies.assign(4,0);
    bodies[1] = bodies[2] = 1;
    field = LatestRetreatDepartures(grid,1,deadlines,refuges,10,bodies);
    assert(field.next[0] == -1); // no diagonal through bodies
    bodies[2] = 0;
    field = LatestRetreatDepartures(grid,1,deadlines,refuges,10,bodies);
    assert(field.latestDeparture[0] == 8 && field.next[0] == 2);
    VerifyRetreatWitnesses(grid,1,deadlines,refuges,10,bodies,field);
    grid.blocked[1] = grid.blocked[2] = 1;
    assert(LatestRetreatDepartures(grid,1,deadlines,refuges,10).next[0] == -1);
    grid.blocked.assign(4,0);
    field = LatestRetreatDepartures(grid,2,deadlines,refuges,10);
    assert(Near(field.latestDeparture[0],10-std::sqrt(2.0)/2));
    VerifyRetreatWitnesses(grid,2,deadlines,refuges,10,{},field);

    grid = OpenGrid(5,1);
    deadlines.assign(5,infinity);
    refuges = {{4,0},{0,0},{0,0}};
    field = LatestRetreatDepartures(grid,1,deadlines,refuges,10);
    assert(field.latestDeparture[2] == 8 && field.next[2] == 1);
    std::reverse(refuges.begin(),refuges.end());
    const auto reversed = LatestRetreatDepartures(grid,1,deadlines,refuges,10);
    assert(field.next == reversed.next && field.latestDeparture == reversed.latestDeparture);
    VerifyRetreatWitnesses(grid,1,deadlines,refuges,10,{},field);
    // At enormous finite horizons, subtraction can round to the same label.
    // Witnesses must still be acyclic instead of following equal-time revisits.
    field = LatestRetreatDepartures(grid,1,deadlines,{{4,0}},1e300);
    VerifyRetreatWitnesses(grid,1,deadlines,{{4,0}},1e300,{},field);

    for (double invalid : {0.0,-1.0,infinity,std::numeric_limits<double>::quiet_NaN()}) {
        Throws<std::invalid_argument>([&] { LatestRetreatDepartures(grid,invalid,deadlines,refuges,10); });
        Throws<std::invalid_argument>([&] { LatestRetreatDepartures(grid,1,deadlines,refuges,invalid); });
    }
    for (double invalid : {-1.0,-infinity,std::numeric_limits<double>::quiet_NaN()}) {
        auto bad = deadlines;
        bad[0] = invalid;
        Throws<std::invalid_argument>([&] { LatestRetreatDepartures(grid,1,bad,refuges,10); });
    }
    Throws<std::invalid_argument>([&] { LatestRetreatDepartures(grid,1,{},refuges,10); });
    Throws<std::invalid_argument>([&] { LatestRetreatDepartures(grid,1,deadlines,refuges,10,{1}); });
    Throws<std::invalid_argument>([&] { LatestRetreatDepartures(grid,1,deadlines,{{5,0}},10); });
    Grid bad = grid;
    bad.blocked.pop_back();
    Throws<std::invalid_argument>([&] { LatestRetreatDepartures(bad,1,deadlines,refuges,10); });
    Throws<std::overflow_error>([&] {
        LatestRetreatDepartures(grid,std::numeric_limits<double>::denorm_min(),deadlines,refuges,10);
    });
    assert(LatestRetreatDepartures(Grid{},1,{}, {},10).next.empty());
}

// Independent horizon solver: allow one more edge on each pass. Since going
// around a cycle cannot improve a departure, N-1 passes cover the optimum.
std::vector<double> ReferenceRetreat(const Grid& grid, double speed, const std::vector<double>& deadlines,
    const std::vector<Point>& refuges, double horizon, const std::vector<uint8_t>& bodies) {
    const size_t cells = deadlines.size();
    std::vector<double> departure(cells,-std::numeric_limits<double>::infinity());
    const auto open = [&](int x,int y) { return grid.Passable(x,y) && !bodies[grid.Index(x,y)]; };
    for (Point refuge : refuges) if (open(refuge.x,refuge.y)) {
        const size_t i = grid.Index(refuge.x,refuge.y);
        departure[i] = (std::min)(deadlines[i],horizon);
    }
    for (size_t edges = 1; edges < cells; ++edges) {
        const auto prior = departure;
        for (size_t i = 0; i < cells; ++i) {
            const int x = grid.originX + int(i % grid.width), y = grid.originY + int(i / grid.width);
            if (!open(x,y)) continue;
            for (int dx = -1; dx <= 1; ++dx) for (int dy = -1; dy <= 1; ++dy) {
                if ((!dx && !dy) || !open(x+dx,y+dy)) continue;
                if (dx && dy && (!open(x+dx,y) || !open(x,y+dy))) continue;
                const size_t n = grid.Index(x+dx,y+dy);
                const double duration = std::sqrt(double(dx*dx+dy*dy))/speed;
                const double candidate = (std::min)(prior[n]-duration,(std::min)(deadlines[i],deadlines[n])-duration);
                departure[i] = (std::max)(departure[i],candidate);
            }
        }
    }
    return departure;
}

size_t RetreatUnits(RetreatWork work) { return work.cells + work.refuges + work.queuePops; }

void CheckResumableRetreat() {
    using Deadlines = std::vector<double>;
    using Refuges = std::vector<Point>;
    using Occupied = std::vector<uint8_t>;
    const double infinity = std::numeric_limits<double>::infinity();
    auto grid = OpenGrid(3,2);
    Deadlines deadlines(6,infinity);
    deadlines[5] = 9.75;
    const Refuges refuges{{0,0},{2,1},{0,0}};
    auto gridOwner = std::make_shared<const Grid>(grid);
    auto deadlineOwner = std::make_shared<const Deadlines>(deadlines);
    std::weak_ptr<const Grid> gridLifetime = gridOwner;
    std::weak_ptr<const Deadlines> deadlineLifetime = deadlineOwner;
    {
        RetreatSearch search(std::move(gridOwner),1,std::move(deadlineOwner),
            std::make_shared<const Refuges>(refuges),10);
        assert(!gridLifetime.expired() && !deadlineLifetime.expired());
        grid.blocked[0] = 1; deadlines[5] = 0; // Mutable originals are no longer inputs.
        assert(!search.Step(0) && RetreatUnits(search.Work()) == 0);
        Throws<std::logic_error>([&] { search.Result(); });
        for (size_t i = 1; i <= 9; ++i) {
            assert(!search.Step(1) && RetreatUnits(search.Work()) == i && search.Work().queuePops == 0);
        }
        bool done = false;
        while (!done) {
            const auto before = search.Work();
            done = search.Step(1);
            assert(search.Work().queuePops == before.queuePops + 1);
            assert(search.Step(0) == done && search.Work().queuePops == before.queuePops + 1);
            if (!done) Throws<std::logic_error>([&] { search.Result(); });
        }
        assert(search.Work().stalePops > 0 && search.Work().queuePops-search.Work().stalePops == 6);
        assert(search.Result().latestDeparture[4] == 8.75 && search.Result().next[4] == 5);
        const size_t terminal = RetreatUnits(search.Work());
        assert(search.Step(17) && RetreatUnits(search.Work()) == terminal);
    }
    assert(gridLifetime.expired() && deadlineLifetime.expired());

    std::mt19937 random(82054);
    for (int trial = 0; trial < 24; ++trial) {
        grid = OpenGrid(3,3,-5,16);
        deadlines.assign(9,infinity);
        Occupied bodies(9);
        for (size_t i = 0; i < 9; ++i) {
            grid.blocked[i] = random()%5 == 0;
            bodies[i] = random()%7 == 0;
            if (random()%3 != 0) deadlines[i] = (random()%19)*.25;
        }
        const Refuges destinations{{-5,16},{-3,18},{-5,16}};
        const double speed = trial%2 ? 1.5 : 7;
        const double horizon = trial%3 ? 6 : 1e300;
        const auto expected = ReferenceRetreat(grid,speed,deadlines,destinations,horizon,bodies);
        const auto sync = LatestRetreatDepartures(grid,speed,deadlines,destinations,horizon,bodies);
        assert(sync.latestDeparture == expected);
        VerifyRetreatWitnesses(grid,speed,deadlines,destinations,horizon,bodies,sync);
        for (size_t chunk : {1u,3u,128u}) {
            RetreatSearch search(std::make_shared<const Grid>(grid),speed,std::make_shared<const Deadlines>(deadlines),
                std::make_shared<const Refuges>(destinations),horizon,std::make_shared<const Occupied>(bodies));
            bool done = false;
            while (!done) {
                const auto before = RetreatUnits(search.Work());
                done = search.Step(chunk);
                const auto used = RetreatUnits(search.Work()) - before;
                assert(used > 0 && used <= chunk && (done || used == chunk));
            }
            assert(search.Result().latestDeparture == expected && search.Result().next == sync.next);
        }
        const Refuges queries{{-4,17},{-3,18},{-4,17}};
        RetreatSearch limited(std::make_shared<const Grid>(grid),speed,std::make_shared<const Deadlines>(deadlines),
            std::make_shared<const Refuges>(destinations),horizon,std::make_shared<const Occupied>(bodies),queries);
        while (!limited.Step(1)) Throws<std::logic_error>([&] { limited.Sample(4); });
        for (Point p : queries) {
            const auto i = grid.Index(p.x,p.y);
            const auto sample = limited.Sample(i);
            assert(sample.latestDeparture == expected[i] && sample.next == sync.next[i]);
        }
        Throws<std::invalid_argument>([&] { limited.Sample(0); });
        Throws<std::logic_error>([&] { limited.Result(); });
    }

    RetreatSearch empty(std::make_shared<const Grid>(),1,std::make_shared<const Deadlines>(),
        std::make_shared<const Refuges>(),10);
    assert(empty.Step(0) && empty.Result().next.empty());
    Throws<std::invalid_argument>([&] {
        RetreatSearch invalid(std::make_shared<const Grid>(grid),1,
            std::make_shared<const Deadlines>(9,-1),std::make_shared<const Refuges>(),10);
    });
    RetreatSearch failed(std::make_shared<const Grid>(OpenGrid(2,1)),std::numeric_limits<double>::denorm_min(),
        std::make_shared<const Deadlines>(2,infinity),std::make_shared<const Refuges>(Refuges{{0,0}}),10);
    assert(!failed.Step(3));
    Throws<std::overflow_error>([&] { failed.Step(1); });
    Throws<std::logic_error>([&] { failed.Step(0); });
    Throws<std::logic_error>([&] { failed.Result(); });
}

void CheckLimitedRetreat() {
    using Points = std::vector<Point>;
    auto grid = OpenGrid(7,2);
    grid.blocked[5] = grid.blocked[12] = 1;
    const auto owner = std::make_shared<const Grid>(grid);
    const auto deadlines = std::make_shared<const std::vector<double>>(14,std::numeric_limits<double>::infinity());
    const auto refuges = std::make_shared<const Points>(Points{{0,0},{4,0}});
    RetreatSearch full(owner,1,deadlines,refuges,10);
    assert(full.Step(1000));
    RetreatSearch mixed(owner,1,deadlines,refuges,10,{},Points{{2,0},{2,0},{6,0},{5,0}});
    assert(!mixed.Step(0));
    while (!mixed.Step(1)) Throws<std::logic_error>([&] { mixed.Sample(2); });
    assert(mixed.Work().queuePops == full.Work().queuePops); // An open island needs exhaustion.
    assert(mixed.Sample(2).next == 1 && mixed.Sample(2).latestDeparture == 8);
    for (size_t i : {5u,6u}) assert(mixed.Sample(i).next == -1 &&
        mixed.Sample(i).latestDeparture == -std::numeric_limits<double>::infinity());

    RetreatSearch local(owner,1,deadlines,refuges,10,{},Points{{2,0},{2,0}});
    assert(local.Step(1000) && local.Work().queuePops < full.Work().queuePops);
    assert(local.Sample(2).next == mixed.Sample(2).next);
    const size_t charged = RetreatUnits(local.Work());
    assert(local.Step(1000) && RetreatUnits(local.Work()) == charged);
    RetreatSearch blocked(owner,1,deadlines,refuges,10,{},Points{{5,0}});
    assert(blocked.Step(0) && RetreatUnits(blocked.Work()) == 0);
    assert(blocked.Sample(5).next == -1);
    for (const auto& invalid : {Points{},Points{{7,0}},Points(129,{0,0})})
        Throws<std::invalid_argument>([&] { RetreatSearch search(owner,1,deadlines,refuges,10,{},invalid); });
}

// Independent all-pairs oracle: per-source reference Dijkstra, then the exact
// native predicate at absolute world coordinates. No production offset kernel.
std::vector<double> ReferenceContacts(const Grid& grid, const std::vector<ContactArrivalSource>& sources, int playerSize) {
    std::vector<double> expected(grid.blocked.size(),std::numeric_limits<double>::infinity());
    for (const auto& source : sources) {
        const auto centers = ReferenceMonsters(grid,{{source.x,source.y,source.speed}});
        for (size_t p = 0; p < expected.size(); ++p) {
            const MeleeGeometry::Body player = {grid.originX+int(p%grid.width),grid.originY+int(p/grid.width),playerSize};
            for (size_t q = 0; q < centers.size(); ++q) {
                if (!std::isfinite(centers[q])) continue;
                const MeleeGeometry::Body monster = {grid.originX+int(q%grid.width),grid.originY+int(q/grid.width),source.sizeX};
                if (MeleeGeometry::BasicGeometryInRange(monster,player,source.resolvedRange,3))
                    expected[p] = (std::min)(expected[p],source.delay+centers[q]);
            }
        }
    }
    return expected;
}

void SameContacts(const std::vector<double>& actual, const std::vector<double>& expected) {
    assert(actual.size() == expected.size());
    for (size_t i = 0; i < actual.size(); ++i)
        assert(actual[i] == expected[i] || Near(actual[i],expected[i]));
}

ContactArrivalWork FinishContacts(ContactArrivalSearch& search, size_t chunk) {
    assert(chunk > 0);
    while (true) {
        const auto before = search.Work();
        const bool done = search.Step(chunk);
        const auto after = search.Work();
        assert(after.total-before.total <= chunk);
        assert(after.kernelTests-before.kernelTests <= chunk);
        assert(after.contactComparisons-before.contactComparisons <= chunk);
        assert(after.queuePops-before.queuePops <= chunk);
        assert(after.candidateInsertions-before.candidateInsertions <= chunk);
        assert(after.dequePops-before.dequePops <= chunk && after.dequeExpiries-before.dequeExpiries <= chunk);
        assert(after.rowTransitions-before.rowTransitions <= chunk && after.spanTransitions-before.spanTransitions <= chunk);
        assert(after.dequePops+after.dequeExpiries <= after.candidateInsertions);
        assert(after.total == after.kernelTests+after.groupInitializations+after.queuePops+after.candidateInsertions
            +after.dequePops+after.dequeExpiries+after.contactComparisons+after.rowTransitions+after.spanTransitions);
        if (done) break;
        Throws<std::logic_error>([&] { search.Result(); });
        const uint64_t total = search.Work().total;
        assert(!search.Step(0) && search.Work().total == total);
    }
    const auto final = search.Work();
    assert(search.Step(1) && search.Step(0) && search.Work().total == final.total);
    return final;
}

void CheckContactArrival() {
    Grid grid = OpenGrid(7,1);
    grid.blocked[1] = 1;
    const std::vector<ContactArrivalSource> isolated = {{0,0,1,2,0}};
    ContactArrivalSearch wall(grid,isolated,2);
    assert(!wall.Step(0) && wall.Work().total == 0);
    Throws<std::logic_error>([&] { wall.Result(); });
    FinishContacts(wall,1);
    SameContacts(wall.Result(),ReferenceContacts(grid,isolated,2));
    assert(wall.Result()[5] == 0 && std::isinf(wall.Result()[6])); // no LOS; q=0 cannot move past the wall
    std::vector<ArrivalSource> wrongSeeds;
    for (int x = 0; x < 7; ++x)
        if (grid.Passable(x,0) && MeleeGeometry::BasicGeometryInRange({0,0,2},{x,0,2},0,3)) wrongSeeds.push_back({x,0,1});
    assert(MonsterArrivalTimes(grid,wrongSeeds)[6] == 1); // dilate-then-flood wrongly crosses that wall

    grid = OpenGrid(9,7,-30,40);
    for (int y = 0; y < 6; ++y) grid.blocked[grid.Index(-26,40+y)] = 1;
    const std::vector<ContactArrivalSource> sources = {{-30,40,1,2,0},{-22,40,3,1,1},{-28,46,2.25,3,0}};
    const auto expected = ReferenceContacts(grid,sources,2);
    std::vector<double> final;
    ContactArrivalWork first;
    for (size_t chunk : {size_t(1),size_t(2),size_t(7),size_t(4096)}) {
        ContactArrivalSearch search(grid,sources,2);
        const auto work = FinishContacts(search,chunk);
        SameContacts(search.Result(),expected);
        assert(work.kernelTests == 3*(2*9-1)*(2*7-1));
        if (final.empty()) { final = search.Result(); first = work; }
        else {
            assert(search.Result() == final && work.total == first.total
                && work.queuePops == first.queuePops && work.candidateInsertions == first.candidateInsertions
                && work.dequePops == first.dequePops && work.dequeExpiries == first.dequeExpiries
                && work.contactComparisons == first.contactComparisons);
        }
    }
    ContactArrivalSearch duplicateProfile(grid,{{-30,40,1,2,0},{-22,40,4,2,0}},2);
    const auto reused = FinishContacts(duplicateProfile,3);
    assert(reused.kernelTests == (2*9-1)*(2*7-1)); // one kernel reused across different speeds/positions
    SameContacts(duplicateProfile.Result(),ReferenceContacts(grid,{{-30,40,1,2,0},{-22,40,4,2,0}},2));

    grid = OpenGrid(8,8);
    grid.blocked[1] = grid.blocked[8] = 1;
    ContactArrivalSearch corner(grid,{{0,0,1,2,0}},2);
    FinishContacts(corner,31);
    assert(std::isinf(corner.Result().back())); // no diagonal corner cutting by centers
    SameContacts(corner.Result(),ReferenceContacts(grid,{{0,0,1,2,0}},2));
    grid.blocked[1] = 0;
    ContactArrivalSearch around(grid,{{0,0,1,2,0}},2);
    FinishContacts(around,31);
    assert(std::isfinite(around.Result().back()));
    SameContacts(around.Result(),ReferenceContacts(grid,{{0,0,1,2,0}},2));

    grid = OpenGrid(3,3);
    grid.blocked[0] = 1;
    ContactArrivalSearch blocked(grid,{{0,0,1,127,254}},127);
    const auto blockedWork = FinishContacts(blocked,1);
    assert(blockedWork.queuePops == 0 && blockedWork.kernelTests == 0);
    for (double value : blocked.Result()) assert(std::isinf(value));
    ContactArrivalSearch empty(grid,{},2);
    assert(empty.Step(0) && empty.Work().total == 0);
    for (double value : empty.Result()) assert(std::isinf(value));
    ContactArrivalSearch hugeReach(grid,{{2,2,1,127,254}},127);
    FinishContacts(hugeReach,2);
    for (double value : hugeReach.Result()) assert(value == 0); // includes blocked player cells; no LOS filter

    std::mt19937 random(71);
    for (int trial = 0; trial < 35; ++trial) {
        Grid tiny = OpenGrid(2+random()%7,2+random()%6,-100,200);
        for (auto& cell : tiny.blocked) cell = random()%4 == 0;
        std::vector<ContactArrivalSource> actors;
        for (int i = 0; i < 4; ++i) actors.push_back({tiny.originX+int(random()%tiny.width),tiny.originY+int(random()%tiny.height),
            0.5+double(random()%17)/5,int(random()%5),int(random()%4)});
        const int playerSize = random()%5;
        const auto oracle = ReferenceContacts(tiny,actors,playerSize);
        ContactArrivalSearch search(tiny,actors,playerSize);
        tiny.blocked.assign(tiny.blocked.size(),1); actors.clear(); // search owns all its inputs
        FinishContacts(search,17);
        SameContacts(search.Result(),oracle);
    }
    for (int origin : {INT32_MIN,INT32_MAX-9}) {
        grid = OpenGrid(9,2,origin,origin);
        ContactArrivalSearch edge(grid,{{origin,origin,1,2,0}},2);
        FinishContacts(edge,13);
        SameContacts(edge.Result(),ReferenceContacts(grid,{{origin,origin,1,2,0}},2));
    }
    // Large-reach work is still interruptible during exact kernel preparation.
    ContactArrivalSearch large(OpenGrid(81,81),{{0,0,1,127,254}},127);
    assert(!large.Step(2) && large.Work().total == 2 && large.Work().kernelTests == 2);
    Throws<std::logic_error>([&] { large.Result(); });
}

void CheckContactValidation() {
    Grid grid = OpenGrid(2,2);
    grid.blocked.assign(4,1); // invalid metadata must fail even when no source can expand
    for (double speed : {0.0,-1.0,std::numeric_limits<double>::infinity(),std::numeric_limits<double>::quiet_NaN()})
        Throws<std::invalid_argument>([&] { ContactArrivalSearch search(grid,{{0,0,speed,2,0}},2); });
    for (int size : {-1,128}) {
        Throws<std::invalid_argument>([&] { ContactArrivalSearch search(grid,{{0,0,1,size,0}},2); });
        Throws<std::invalid_argument>([&] { ContactArrivalSearch search(grid,{},size); });
    }
    for (int range : {-1,255})
        Throws<std::invalid_argument>([&] { ContactArrivalSearch search(grid,{{0,0,1,2,range}},2); });
    Throws<std::invalid_argument>([&] { ContactArrivalSearch search(grid,{{0,0,1,2,0},{2,0,1,2,0}},2); });
    Throws<std::length_error>([&] { ContactArrivalSearch search(OpenGrid(82,1),{},2); });
    Throws<std::length_error>([&] { ContactArrivalSearch search(OpenGrid(1,82),{},2); });
    Throws<std::length_error>([&] { ContactArrivalSearch search(grid,std::vector<ContactArrivalSource>(129),2); });
    Grid bad = grid; bad.blocked.pop_back();
    Throws<std::invalid_argument>([&] { ContactArrivalSearch search(bad,{},2); });
    ContactArrivalSearch zero(Grid{}, {},2);
    assert(zero.Step(0) && zero.Result().empty());
    ContactArrivalSearch failed(OpenGrid(2,1),{{0,0,std::numeric_limits<double>::denorm_min(),2,0}},2);
    Throws<std::overflow_error>([&] { failed.Step(1000); });
    Throws<std::logic_error>([&] { failed.Result(); });
    Throws<std::logic_error>([&] { failed.Step(1); });
}

void CheckContactGrouping() {
    Grid grid = OpenGrid(7,5);
    const std::vector<ContactArrivalSource> equal = {{0,0,1.25,2,0},{6,4,1.25,2,0},{0,0,1.25,2,0}};
    ContactArrivalSearch grouped(grid,equal,2);
    const auto work = FinishContacts(grouped,3);
    SameContacts(grouped.Result(),ReferenceContacts(grid,equal,2));
    assert(work.groupInitializations == 1 && work.kernelTests == (2*7-1)*(2*5-1));
    ContactArrivalWork separate;
    for (const auto& source : equal) {
        ContactArrivalSearch single(grid,{source},2);
        const auto part = FinishContacts(single,7);
        separate.queuePops += part.queuePops;
        separate.candidateInsertions += part.candidateInsertions;
        separate.contactComparisons += part.contactComparisons;
    }
    assert(work.queuePops < separate.queuePops && work.candidateInsertions < separate.candidateInsertions);
    assert(work.contactComparisons < separate.contactComparisons);
    ContactArrivalSearch withoutCoincidence(grid,{equal[0],equal[1]},2);
    const auto deduplicated = FinishContacts(withoutCoincidence,13);
    assert(grouped.Result() == withoutCoincidence.Result() && work.total == deduplicated.total);

    grid.blocked[grid.Index(3,2)] = 1;
    auto mixed = equal;
    mixed.push_back({6,0,std::nextafter(1.25,2.0),2,0}); // adjacent speeds must not be quantized together
    mixed.push_back({3,4,1.25,1,1}); // same speed but different contact geometry
    mixed.push_back({3,2,5,127,254}); // validated, but no group/kernel for a blocked source
    const auto expected = ReferenceContacts(grid,mixed,2);
    ContactArrivalSearch baseline(grid,mixed,2);
    const auto baselineWork = FinishContacts(baseline,1);
    assert(baselineWork.groupInitializations == 3 && baselineWork.kernelTests == 2*(2*7-1)*(2*5-1));
    SameContacts(baseline.Result(),expected);
    std::mt19937 random(129);
    for (int permutation = 0; permutation < 12; ++permutation) {
        if (permutation == 0) std::reverse(mixed.begin(),mixed.end());
        else std::shuffle(mixed.begin(),mixed.end(),random);
        ContactArrivalSearch search(grid,mixed,2);
        const auto permuted = FinishContacts(search,2+permutation);
        SameContacts(search.Result(),expected);
        assert(search.Result() == baseline.Result());
        assert(permuted.groupInitializations == baselineWork.groupInitializations
            && permuted.kernelTests == baselineWork.kernelTests
            && permuted.candidateInsertions == baselineWork.candidateInsertions
            && permuted.contactComparisons == baselineWork.contactComparisons);
    }
}

void CheckContactSpans() {
    const std::vector<Point> admitted = {{-4,-1},{-3,-1},{0,-1},{2,-1},{3,-1},{-4,0},{-3,0},{-2,0},{2,1}};
    std::vector<Detail::ContactSpan> spans;
    for (const auto& offset : admitted) Detail::AdmitContactOffset(spans,offset.x,offset.y);
    assert(spans.size() == 5 && spans[0].dxMin == -4 && spans[0].dxMax == -3
        && spans[1].dxMin == 0 && spans[1].dxMax == 0 && spans[2].dxMin == 2 && spans[2].dxMax == 3);
    size_t index = 0;
    for (const auto& span : spans) {
        for (int dx = span.dxMin; dx <= span.dxMax; ++dx) {
            assert(index < admitted.size() && admitted[index].x == dx && admitted[index].y == span.dy);
            ++index;
        }
    }
    assert(index == admitted.size()); // asymmetric split rows reconstruct exactly, including holes

    Grid grid = OpenGrid(13,9,-50,60);
    for (int x = 0; x < grid.width; ++x) grid.blocked[grid.Index(-50+x,61)] = 1;
    for (int size : {0,127}) for (int range : {0,254}) for (int playerSize : {0,127}) {
        const std::vector<ContactArrivalSource> sources = {{-50,60,1.5,size,range}};
        const auto expected = ReferenceContacts(grid,sources,playerSize);
        if (size == 0 && range == 0 && playerSize == 0) {
            assert(expected.front() == 0 && expected.back() == std::numeric_limits<double>::infinity());
        }
        std::vector<double> result;
        ContactArrivalWork baseline;
        for (size_t chunk : {size_t(1),size_t(64),size_t(4096)}) {
            ContactArrivalSearch search(grid,sources,playerSize);
            const auto work = FinishContacts(search,chunk);
            SameContacts(search.Result(),expected);
            if (result.empty()) { result = search.Result(); baseline = work; }
            else assert(result == search.Result() && baseline.total == work.total
                && baseline.dequePops == work.dequePops && baseline.dequeExpiries == work.dequeExpiries
                && baseline.candidateInsertions == work.candidateInsertions && baseline.rowTransitions == work.rowTransitions);
        }
    }

    grid = OpenGrid(81,81);
    ContactArrivalSearch representative(grid,{{40,40,5.859914,2,0}},2);
    const auto work = FinishContacts(representative,64);
    const uint64_t cells = grid.blocked.size();
    // Exact prior algorithm count for this fully reachable single-source square.
    const uint64_t prior = work.kernelTests+work.groupInitializations+work.queuePops+cells+cells*work.kernelOffsets;
    assert(work.total < prior && work.dequePops > 0 && work.dequeExpiries > 0);
    std::printf("81x81 sizeX=2 range=0 contact work: prior %llu, sliding %llu, offsets %llu, spans %llu\n",
        static_cast<unsigned long long>(prior),static_cast<unsigned long long>(work.total),
        static_cast<unsigned long long>(work.kernelOffsets),static_cast<unsigned long long>(work.kernelSpans));
}

void CheckResumableSearch() {
    Grid grid = OpenGrid(23,17,-100,200);
    for (size_t i = 0; i < grid.blocked.size(); ++i) grid.blocked[i] = i%19 == 3;
    std::vector<ArrivalSource> sources = {{-100,200,10}, {-98,200,1}, {-78,216,4}, {-89,208,7}, {-100,200,2}};
    const auto expected = MonsterArrivalTimes(grid,sources);
    for (size_t chunk : {size_t(1),size_t(7),size_t(1000000)}) {
        MonsterArrivalSearch search(grid,sources);
        assert(!search.Step(0));
        Throws<std::logic_error>([&] { search.Result(); });
        while (!search.Step(chunk)) {
            Throws<std::logic_error>([&] { search.Result(); });
        }
        assert(search.Result() == expected);
        assert(search.Step(0) && search.Step(chunk));
    }
    MonsterArrivalSearch snapshot(grid,sources);
    std::fill(grid.blocked.begin(),grid.blocked.end(),uint8_t(1));
    grid.width = 1;
    grid.originX = 0;
    sources.clear();
    while (!snapshot.Step(7)) {}
    assert(snapshot.Result() == expected);

    // One valid pop and one dominated/stale pop must consume separate budgets.
    MonsterArrivalSearch stale(OpenGrid(1,1),{{0,0,1},{0,0,2}});
    assert(!stale.Step(1));
    Throws<std::logic_error>([&] { stale.Result(); });
    assert(!stale.Step(0));
    assert(stale.Step(1) && stale.Result()[0] == 0);
    MonsterArrivalSearch empty(OpenGrid(1,1),{});
    assert(empty.Step(0) && std::isinf(empty.Result()[0]));

    MonsterArrivalSearch failed(OpenGrid(2,1),{{0,0,std::numeric_limits<double>::denorm_min()}});
    Throws<std::overflow_error>([&] { failed.Step(1); });
    Throws<std::logic_error>([&] { failed.Result(); });
    Throws<std::logic_error>([&] { failed.Step(1); });

    grid = OpenGrid(23,17,-100,200);
    for (size_t i = 0; i < grid.blocked.size(); ++i) grid.blocked[i] = i%11 == 3;
    const auto expectedStatic = BuildNavigationFields(grid);
    for (size_t chunk : {size_t(1),size_t(7),size_t(1000000)}) {
        NavigationFieldSearch search(grid);
        assert(!search.Step(0));
        Throws<std::logic_error>([&] { search.Result(); });
        while (!search.Step(chunk)) Throws<std::logic_error>([&] { search.Result(); });
        assert(search.Result().component == expectedStatic.component);
        assert(search.Result().wallClearance == expectedStatic.wallClearance);
    }
    NavigationFieldSearch staticSnapshot(grid);
    grid.blocked.assign(grid.blocked.size(),1);
    while (!staticSnapshot.Step(7)) {}
    assert(staticSnapshot.Result().component == expectedStatic.component);
    assert(staticSnapshot.Result().wallClearance == expectedStatic.wallClearance);
    NavigationFieldSearch cell(OpenGrid(1,1));
    for (int i = 0; i < 4; ++i) assert(!cell.Step(1));
    assert(cell.Step(1) && cell.Result().component[0] == 1);
    NavigationFieldSearch noCells(Grid{});
    assert(noCells.Step(0) && noCells.Result().component.empty());
}

void Benchmark() {
    const Grid grid = OpenGrid(61, 61);
    std::vector<ArrivalSource> sources;
    for (int i = 0; i < 20; ++i) sources.push_back({i*17%61, i*29%61, 4.0+i*0.1});
    double checksum = 0;
    const int repeats = 10;
    const auto start = std::chrono::steady_clock::now();
    for (int i = 0; i < repeats; ++i) {
        const auto player = PlayerArrivalTimes(grid, {30,30}, 6);
        const auto monsters = MonsterArrivalTimes(grid, sources);
        checksum += player[0] + monsters.back();
    }
    const double ms = std::chrono::duration<double,std::milli>(std::chrono::steady_clock::now()-start).count()/repeats;
    std::printf("61x61 player + 20 distinct-speed monster sources: %.3f ms/call (10 calls, checksum %.6f)\n", ms, checksum);
    const auto referenceStart = std::chrono::steady_clock::now();
    for (int i = 0; i < repeats; ++i) {
        const auto player = PlayerArrivalTimes(grid, {30,30}, 6);
        const auto monsters = ReferenceMonsters(grid, sources);
        checksum += player[0] + monsters.back();
    }
    const double referenceMs = std::chrono::duration<double,std::milli>(std::chrono::steady_clock::now()-referenceStart).count()/repeats;
    std::printf("61x61 independent per-speed reference + player: %.3f ms/call (10 calls, checksum %.6f)\n", referenceMs, checksum);
    double initTotal = 0, initMax = 0, stepMax = 0, stepTotal = 0;
    size_t steps = 0;
    for (int i = 0; i < repeats; ++i) {
        const auto initStart = std::chrono::steady_clock::now();
        MonsterArrivalSearch search(grid,sources);
        const double initMs = std::chrono::duration<double,std::milli>(std::chrono::steady_clock::now()-initStart).count();
        initTotal += initMs;
        initMax = (std::max)(initMax,initMs);
        bool complete = false;
        while (!complete) {
            const auto stepStart = std::chrono::steady_clock::now();
            complete = search.Step(64);
            const double stepMs = std::chrono::duration<double,std::milli>(std::chrono::steady_clock::now()-stepStart).count();
            stepTotal += stepMs;
            stepMax = (std::max)(stepMax,stepMs);
            ++steps;
        }
        checksum += search.Result().back();
    }
    std::printf("61x61 20-speed resumable: init avg %.3f/max %.3f ms, Step(64) avg %.3f/max %.3f ms (%zu steps, checksum %.6f)\n",
        initTotal/repeats,initMax,stepTotal/steps,stepMax,steps,checksum);
    for (auto& source : sources) source.speed = 6;
    const auto equalStart = std::chrono::steady_clock::now();
    for (int i = 0; i < repeats; ++i) {
        const auto player = PlayerArrivalTimes(grid, {30,30}, 6);
        const auto monsters = MonsterArrivalTimes(grid, sources);
        checksum += player[0] + monsters.back();
    }
    const double equalMs = std::chrono::duration<double,std::milli>(std::chrono::steady_clock::now()-equalStart).count()/repeats;
    std::printf("61x61 player + 20 equal-speed monster sources: %.3f ms/call (10 calls, checksum %.6f)\n", equalMs, checksum);
}

void CheckRetreatWork(bool benchmark) {
    using Clock = std::chrono::steady_clock;
    const auto ms = [](Clock::duration duration) { return std::chrono::duration<double,std::milli>(duration).count(); };
    auto grid = OpenGrid(81,81);
    std::vector<double> deadlines(grid.blocked.size());
    std::vector<uint8_t> bodies(grid.blocked.size());
    for (size_t i = 0; i < deadlines.size(); ++i) {
        grid.blocked[i] = i != 0 && i%31 == 0;
        bodies[i] = i != 0 && i%67 == 0;
        deadlines[i] = i%7 ? 3 + double(i%117)/4 : std::numeric_limits<double>::infinity();
    }
    std::vector<Point> refuges;
    for (int i = 0; i < 128; ++i) refuges.push_back({i%81,i/81});
    const auto gridOwner = std::make_shared<const Grid>(std::move(grid));
    const auto deadlineOwner = std::make_shared<const std::vector<double>>(std::move(deadlines));
    const auto refugeOwner = std::make_shared<const std::vector<Point>>(std::move(refuges));
    const auto occupiedOwner = std::make_shared<const std::vector<uint8_t>>(std::move(bodies));
    const size_t slice = benchmark ? 256 : 1;
    const int repeats = benchmark ? 25 : 1;
    const std::vector<std::vector<Point>> cases{
        {}, {{6,2},{13,2},{20,2}}, {{6,2},{13,2},{20,2},{40,40},{80,80},{0,80}}
    };
    const char* names[] = {"full", "sparse", "dense"};
    RetreatField exact;
    for (size_t scenario = 0; scenario < cases.size(); ++scenario) {
        const auto& queries = cases[scenario];
        const bool limited = !queries.empty();
        double peakSetup = 0, peakStep = 0, peakSolve = 0;
        RetreatWork work;
        size_t steps = 0;
        for (int i = 0; i < repeats; ++i) {
            const auto start = Clock::now();
            RetreatSearch search(gridOwner,9.4,deadlineOwner,refugeOwner,15,occupiedOwner,
                limited ? std::make_optional(queries) : std::nullopt);
            peakSetup = (std::max)(peakSetup,ms(Clock::now()-start));
            assert(!search.Step(0) && RetreatUnits(search.Work()) == 0);
            bool done = false;
            steps = 0;
            while (!done) {
                const size_t before = RetreatUnits(search.Work());
                const auto started = Clock::now();
                done = search.Step(slice);
                peakStep = (std::max)(peakStep,ms(Clock::now()-started));
                const size_t used = RetreatUnits(search.Work())-before;
                assert(used > 0 && used <= slice && (done || used == slice));
                ++steps;
            }
            peakSolve = (std::max)(peakSolve,ms(Clock::now()-start));
            work = search.Work();
            if (!limited) {
                exact = std::move(search).Result();
            } else {
                assert(work.cells == 0);
                for (Point p : queries) {
                    const size_t cell = gridOwner->Index(p.x,p.y);
                    const auto sample = search.Sample(cell);
                    assert(sample.next == exact.next[cell] && sample.latestDeparture == exact.latestDeparture[cell]);
                    assert(sample.next >= 0 && size_t(sample.next) != cell);
                }
            }
        }
        // The previous sparse solver initialized all 6561 cells before seeding.
        if (scenario == 1) assert(RetreatUnits(work) < exact.next.size()/4);
        if (scenario == 2) assert(work.queuePops > exact.next.size()/2);
        if (benchmark)
            std::printf("81x81, %zu refuges, %s (%zu queries), %zu-unit slices, %d repetitions: "
                "peak setup %.3f ms, chunk %.3f ms, solve with setup %.3f ms; "
                "%zu units in %zu steps (%zu initialized cells, %zu pops, %zu stale)\n",refugeOwner->size(),
                names[scenario],queries.size(),slice,repeats,peakSetup,peakStep,peakSolve,RetreatUnits(work),steps,
                work.cells,work.queuePops,work.stalePops);
    }
}

void CheckContactRetreatLeg() {
    using Status = ContactRetreatStatus;
    auto grid = OpenGrid(25,25,-12,-12);
    std::vector<uint8_t> bodies(grid.blocked.size());
    const Point anchor{0,0}, away[] = {{1,0},{2,0},{3,0},{4,0}}, toward[] = {{-1,0}};
    std::vector<ContactArrivalSource> sources{{-7,0,6,2,0}};
    constexpr double Speed = 14.1;
    double horizon = 2;
    ContactRetreatLegResult result{};
    auto& latest = result.latestDeparture;
    const auto query = [&](const Point* leg, size_t count, size_t work = 65536, WorkDeadline::Token deadline = {}) {
        return EvaluateContactRetreatLeg(grid,bodies,sources,2,anchor,Speed,leg,count,horizon,work,deadline,result);
    };
    assert(query(away,4) == Status::Complete);
    const auto deadlines = ReferenceContacts(grid,sources,2);
    const auto full = LatestRetreatDepartures(grid,Speed,deadlines,{away[3]},horizon,bodies);
    assert(Near(latest,full.latestDeparture[grid.Index(0,0)]) && latest > 0);
    ContactArrivalSearch captured(grid,sources,2);
    const size_t contactWork = size_t(FinishContacts(captured,128).total);
    assert(query(away,4,contactWork+4) == Status::Complete);
    assert(query(away,4,contactWork+3) == Status::Budget);
    sources[0].x = -4; // The retreat still gains time, but departure is already late.
    assert(query(away,4) == Status::Complete && latest < 0);
    assert(result.pointCount == 5);
    // Along this row the contact kernel reaches five subtiles. The anchor
    // and first cell are in reach, then every extra subtile costs 1/6 s.
    for (size_t i = 0; i < result.pointCount; ++i) {
        const auto& point = result.contactProfile[i];
        assert(point.cell == (i ? away[i-1] : anchor));
        assert(Near(point.arrivalSeconds,i/Speed));
        assert(Near(point.contactSeconds,i > 1 ? (i-1)/6.0 : 0));
    }
    sources[0].delay = 8.0/25;
    sources.push_back({-9,0,6,2,0});
    ContactArrivalSearch mixed(grid,sources,2);
    assert(FinishContacts(mixed,128).groupInitializations == 1); // distinct start times share the same pace flood
    const auto held = ReferenceContacts(grid,sources,2);
    SameContacts(mixed.Result(),held);
    assert(Near(held[grid.Index(0,0)],8.0/25) && held[grid.Index(-9,0)] == 0);
    assert(query(away,4) == Status::Complete && latest > 0);
    const auto heldRetreat = LatestRetreatDepartures(grid,Speed,held,{away[3]},horizon,bodies);
    assert(Near(latest,heldRetreat.latestDeparture[grid.Index(0,0)]));
    sources.pop_back();
    sources[0].delay = 0;
    sources[0].x = -7;
    // This longer approach reaches the same refuge. The full field selects
    // another first edge; the fixed-leg deadline must pay for this one.
    const Point bend[] = {{1,1},{2,0},{3,0},{4,0}};
    assert(full.next[grid.Index(0,0)] != int32_t(grid.Index(1,1)));
    assert(query(bend,4) == Status::Complete);
    double elapsed = 0, expected = horizon;
    Point last = anchor;
    for (const Point p : bend) {
        elapsed += std::hypot(double(p.x-last.x),double(p.y-last.y))/Speed;
        expected = (std::min)({expected,deadlines[grid.Index(last.x,last.y)]-elapsed,
                              deadlines[grid.Index(p.x,p.y)]-elapsed});
        last = p;
    }
    assert(Near(latest,(std::min)(expected,horizon-elapsed)));
    assert(latest < full.latestDeparture[grid.Index(0,0)]);
    horizon = 0.75;
    assert(query(bend,4) == Status::Complete && result.pointCount == 5);
    const double diagonal = std::sqrt(2.0);
    const double arrival[] = {0,diagonal/Speed,2*diagonal/Speed,(2*diagonal+1)/Speed,(2*diagonal+2)/Speed};
    const double contact[] = {2/6.0,3/6.0,4/6.0,horizon,horizon};
    for (size_t i = 0; i < result.pointCount; ++i) {
        const auto& point = result.contactProfile[i];
        assert(point.cell == (i ? bend[i-1] : anchor));
        assert(Near(point.arrivalSeconds,arrival[i]) && Near(point.contactSeconds,contact[i]));
    }
    horizon = 2;
    const auto unchanged = [&] {
        return latest == 123 && result.pointCount == 1 && result.contactProfile[0].contactSeconds == 456;
    };
    latest = 123;
    result.pointCount = 1;
    result.contactProfile[0].contactSeconds = 456;
    bodies[grid.Index(0,1)] = 1; // diagonal side cell occupied
    assert(query(bend,4) == Status::DifferentLeg && unchanged());
    bodies[grid.Index(0,1)] = 0;
    assert(query(toward,1) == Status::NoRefuge && unchanged());
    assert(query(&anchor,1) == Status::DifferentLeg);
    bodies[grid.Index(1,0)] = 1; // Another path reaches the refuge without the offered leg.
    assert(query(away,4) == Status::DifferentLeg);
    bodies[grid.Index(1,0)] = 0; // budget checks below exercise a legal leg
    assert(query(away,4,128) == Status::Budget && unchanged());
    int checks = 3;
    const WorkDeadline::Token interrupted{&checks,[](const void* p) noexcept {
        return --*static_cast<int*>(const_cast<void*>(p)) <= 0;
    }};
    assert(query(away,4,65536,interrupted) == Status::Budget && unchanged());
    for (int y = -12; y <= 12; ++y) grid.blocked[grid.Index(-1,y)] = 1;
    assert(std::isinf(ReferenceContacts(grid,sources,2)[grid.Index(4,0)]));
    assert(query(away,4) == Status::Complete && result.contactProfile[4].contactSeconds == horizon);
    for (double invalid : {-1.0, std::numeric_limits<double>::infinity(), std::numeric_limits<double>::quiet_NaN()}) {
        sources[0].delay = invalid;
        Throws<std::invalid_argument>([&] { query(away,4); });
    }
}

void CheckContactLegs() {
    using Status = ContactLegStatus;
    auto grid = OpenGrid(25,25,-12,-12);
    std::vector<uint8_t> bodies(grid.blocked.size());
    std::vector<ContactArrivalSource> sources{{5,-3,0.25,2,0}};
    const Point anchor{0,0};
    ContactLegQuery input{};
    input.endpoints[0] = {1,1};
    input.count = 1;
    input.startX = 0.9;
    input.startY = 0.1;
    input.lockSeconds = 2;
    input.horizonSeconds = 3;
    double speed = 1;
    ContactLegBatch result{};
    const auto query = [&](size_t work = 65536, WorkDeadline::Token deadline = {}) {
        return EvaluateContactLegs(grid,bodies,sources,2,anchor,speed,input,work,deadline,result);
    };
    const double ray = std::sqrt(0.6*0.6+1.4*1.4);
    assert(query() == Status::Complete && result.legs[0].legal);
    assert(result.heldContactSeconds == 0 && result.legs[0].contactSeconds == 3);
    // The endpoints are out of range during this lock. The ray enters (1,0)
    // at 1/6 and leaves it at 9/14 of the total trip, in immediate reach.
    assert(Near(result.legs[0].arrivalSeconds,ray));
    assert(Near(result.legs[0].exposedSeconds,ray*(9/14.0-1/6.0)));
    ContactArrivalSearch contact(grid,sources,2);
    const size_t floodWork = size_t(FinishContacts(contact,128).total);
    assert(result.workUsed == floodWork+3); // anchor, side cell, endpoint
    input.lockSeconds = ray/3;
    assert(query(floodWork+3) == Status::Complete);
    assert(Near(result.legs[0].exposedSeconds,ray/6));
    const auto previous = result;
    assert(query(floodWork+2) == Status::Budget && result.workUsed == previous.workUsed &&
        result.legs[0].exposedSeconds == previous.legs[0].exposedSeconds);
    assert(query(0) == Status::Budget);
    size_t untilExpired = (floodWork+127)/128+4;
    const WorkDeadline::Token expired{&untilExpired,[](const void* arg) noexcept {
        return --*static_cast<size_t*>(const_cast<void*>(arg)) == 0;
    }};
    assert(query(65536,expired) == Status::Budget && result.workUsed == previous.workUsed);

    grid.blocked[grid.Index(1,0)] = 1;
    assert(query() == Status::Complete && !result.legs[0].legal);
    grid.blocked[grid.Index(1,0)] = 0;
    bodies[grid.Index(0,1)] = 1;
    assert(query() == Status::Complete && result.legs[0].legal); // This fractional ray never touches (0,1).
    input.startX = input.startY = 0.5;
    assert(query() == Status::Complete && !result.legs[0].legal); // Direct corner, open endpoint.
    bodies[grid.Index(0,1)] = 0;
    input.lockSeconds = 2;
    assert(query() == Status::Complete && result.legs[0].legal);
    assert(Near(result.legs[0].arrivalSeconds,std::sqrt(2.0)) && result.legs[0].exposedSeconds == 0);

    // Walking toward contact is still an evaluable ray. (1,0) is in range
    // from the start, and the player enters its floor cell at 0.25 s.
    sources = {{6,0,1,2,0}};
    speed = 2;
    input.endpoints[0] = {1,0};
    input.lockSeconds = 0.2;
    input.horizonSeconds = 0.75;
    assert(query() == Status::Complete && result.legs[0].legal && result.legs[0].exposedSeconds == 0);
    input.lockSeconds = 0.4;
    assert(query() == Status::Complete && Near(result.legs[0].exposedSeconds,0.15));
    input.lockSeconds = 0.75;
    assert(query() == Status::Complete && result.heldContactSeconds == 0);
    assert(Near(result.legs[0].arrivalSeconds,0.5) && Near(result.legs[0].exposedSeconds,0.5));
    assert(result.legs[0].contactSeconds == 0);
    input.lockSeconds = input.horizonSeconds = 1.25;
    assert(query() == Status::Complete && Near(result.heldContactSeconds,0.25));
    input.endpoints[0] = {2,0};
    input.lockSeconds = 0.4;
    input.horizonSeconds = 0.45;
    assert(query() == Status::Complete && result.legs[0].legal && result.legs[0].arrivalSeconds > input.horizonSeconds);
    assert(Near(result.legs[0].exposedSeconds,0.15));

    input.startX = input.startY = input.lockSeconds = -0.0;
    input.endpoints[0] = {-1,-1};
    assert(query() == Status::Complete && result.legs[0].legal);
    assert(result.heldContactSeconds == 0 && !std::signbit(result.heldContactSeconds));
    assert(result.legs[0].exposedSeconds == 0 && !std::signbit(result.legs[0].exposedSeconds));
    bodies[grid.Index(-1,0)] = 1; // Tie at the start corner, with no side dwell time.
    assert(query() == Status::Complete && !result.legs[0].legal);
    sources.clear();
    assert(query() == Status::NoSources);
    input.startX = -0.1;
    Throws<std::invalid_argument>([&] { query(); });
}

}

int main(int argc, char** argv) {
    CheckTopologyAndBodies();
    CheckMonsterSpeeds();
    CheckRandomMonsterFields();
    CheckClearance();
    CheckValidation();
    CheckRetreatFields();
    CheckResumableRetreat();
    CheckLimitedRetreat();
    CheckContactArrival();
    CheckContactValidation();
    CheckContactGrouping();
    CheckContactSpans();
    CheckContactRetreatLeg();
    CheckContactLegs();
    CheckResumableSearch();
    const bool retreatBench = argc > 1 && std::string_view(argv[1]) == "--retreat-bench";
    CheckRetreatWork(retreatBench);
    if (argc > 1 && !retreatBench) Benchmark();
    std::puts("navigation fields passed");
}
