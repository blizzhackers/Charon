#include "headers/combat_projection.h"

#include <cassert>
#include <cfenv>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <limits>
#include <stdexcept>
#include <string_view>
#if defined(_M_X64) || (defined(_M_IX86_FP) && _M_IX86_FP >= 2) || defined(__SSE2__)
#include <xmmintrin.h>
#endif

#ifdef NDEBUG
#error Build this self-check with assertions enabled.
#endif

using namespace CombatProjection;

namespace {

void Near(double value, double expected) { assert(std::abs(value - expected) < 1e-11); }
void SamePosition(Position a, Position b) { Near(a.x, b.x); Near(a.y, b.y); }

template<class Exception, class F> void Rejects(F function) {
    bool rejected = false;
    try { function(); }
    catch (const Exception&) { rejected = true; }
    assert(rejected);
}

Pathing::Grid Grid(int width, int height, int x = 0, int y = 0) {
    Pathing::Grid grid;
    grid.originX = x; grid.originY = y; grid.width = width; grid.height = height;
    grid.blocked.assign(static_cast<size_t>(width) * height, 0);
    return grid;
}

void MovementAndCommitment() {
    const auto grid = Grid(16, 16);
    const Position start = {1.25, 1.25};
    const std::vector<PendingAttack> attacks = {{20, 0, {0, 0}, 2, 254}, {21, 2, {0, 0}, 2, 254},
        {22, 3, {0, 0}, 2, 254}, {23, 5, {0, 0}, 2, 254}};
    const auto result = Project(grid, {}, start, 2, 25, {{10, {{9.25, 1.25}}, 2}}, attacks, 5);
    const auto& candidate = result.candidates[0];
    assert(candidate.supported && candidate.key == 10 && candidate.reason == Reason::None);
    SamePosition(candidate.end, {4.25, 1.25}); Near(candidate.distance, 3);
    SamePosition(candidate.contacts[0].player, start);
    SamePosition(candidate.contacts[1].player, start);
    SamePosition(candidate.contacts[2].player, {2.25, 1.25});
    SamePosition(candidate.contacts[3].player, candidate.end);
    for (size_t i = 0; i < attacks.size(); ++i) {
        assert(candidate.contacts[i].key == attacks[i].key && candidate.contacts[i].frame == attacks[i].frame);
        assert(candidate.contacts[i].inRange);
    }
    const auto held = Project(grid, {}, start, 2, 25, {{1, {{9, 1}}, 75}}, attacks, 5);
    assert(held.candidates[0].supported);
    SamePosition(held.candidates[0].end, start); Near(held.candidates[0].distance, 0);
    const auto ended = Project(grid, {}, start, 2, 25, {{2, {{2.25, 1.25}}, 0}}, {}, 75);
    SamePosition(ended.candidates[0].end, {2.25, 1.25}); Near(ended.candidates[0].distance, 1);
    const auto hugePace = Project(grid, {}, start, 2, std::numeric_limits<double>::max(),
        {{3, {{9.25, 1.25}}, 0}}, {}, 1);
    assert(hugePace.candidates[0].supported);
    SamePosition(hugePace.candidates[0].end, {9.25, 1.25}); Near(hugePace.candidates[0].distance, 8);
}

void CollisionAndPrefix() {
    auto grid = Grid(8, 8);
    const Position start = {.25, .25};
    grid.blocked[grid.Index(2, 0)] = 1;
    auto result = Project(grid, {}, start, 2, 100, {{1, {{4.25, .25}}, 0}}, {}, 1);
    assert(!result.candidates[0].supported && result.candidates[0].reason == Reason::StaticBlocked);
    assert(result.candidates[0].contacts.empty());
    SamePosition(result.candidates[0].end, start); Near(result.candidates[0].distance, 0);
    assert(result.cellChecks == 3);
    result = Project(grid, {}, start, 2, 25, {{1, {{20.25, .25}}, 0}}, {}, 1);
    assert(result.candidates[0].supported); // Wall/outside in unused tail are not forecast.
    SamePosition(result.candidates[0].end, {1.25, .25});
    result = Project(grid, {}, start, 2, 100, {{1, {{20.25, .25}}, 75}}, {}, 1);
    assert(result.candidates[0].supported); // Commitment means only the start is used.

    grid.blocked.assign(grid.blocked.size(), 0);
    result = Project(grid, {}, start, 2, 100, {{1, {{9.25, .25}}, 0}}, {}, 3);
    assert(result.candidates[0].reason == Reason::OutsideWindow);
    grid.blocked[grid.Index(1, 0)] = 1;
    result = Project(grid, {}, start, 2, 100, {{1, {{1.25, 1.25}}, 0}}, {}, 1);
    assert(result.candidates[0].reason == Reason::StaticBlocked); // Diagonal side, not endpoint.
    grid.blocked.assign(grid.blocked.size(), 0);
    std::vector<uint8_t> occupied(grid.blocked.size(), 0);
    occupied[grid.Index(0, 1)] = 1;
    result = Project(grid, occupied, start, 2, 100, {{1, {{1, 1}}, 0}}, {}, 1);
    assert(result.candidates[0].reason == Reason::Occupied);
    occupied[grid.Index(0, 1)] = 0;
    occupied[grid.Index(0, 0)] = 1;
    result = Project(grid, occupied, start, 2, 25, {{1, {}, 0}}, {}, 1);
    assert(result.candidates[0].reason == Reason::Occupied); // Never open another body at start.

    grid.blocked[grid.Index(1, 1)] = 1;
    result = Project(grid, {}, start, 2, 100, {{1, {{.25, 2.25}, {2.25, 2.25}}, 0}}, {}, 1);
    assert(result.candidates[0].supported); // Follows the turn, not a chord between frames.
    SamePosition(result.candidates[0].end, {2.25, 2.25}); Near(result.candidates[0].distance, 4);
    grid.blocked[grid.Index(0, 1)] = 1;
    result = Project(grid, {}, start, 2, 100, {{1, {{.25, 2.25}, {2.25, 2.25}}, 0}}, {}, 1);
    assert(result.candidates[0].reason == Reason::StaticBlocked);

    auto fractional = Grid(3, 4);
    fractional.blocked[fractional.Index(0, 2)] = 1;
    result = Project(fractional, {}, {.9, .1}, 2, 100, {{1, {{1.1, 2.9}}, 0}}, {}, 1);
    assert(result.candidates[0].supported); // Integer endpoint Bresenham adds the wrong corner cell.
    const auto negative = Project(Grid(8, 8, -4, -4), {}, {-.25, -.25}, 2, 25,
        {{1, {{-2.25, -.25}}, 0}}, {}, 1);
    assert(negative.candidates[0].supported);
    SamePosition(negative.candidates[0].end, {-1.25, -.25});
}

void ParameterizationAndGeometry() {
    auto grid = Grid(16, 16);
    std::vector<PendingAttack> attacks;
    for (uint32_t frame = 0; frame <= 10; ++frame) attacks.push_back({frame, frame, {0, 0}, 2, 0});
    const std::vector<Candidate> paths = {
        {1, {{8.25, .25}}, 0},
        {2, {{.25, .25}, {.25, .25}, {2.25, .25}, {4.25, .25}, {4.25, .25}, {8.25, .25}}, 0}
    };
    auto result = Project(grid, {}, {.25, .25}, 2, 10, paths, attacks, 10);
    for (const auto& candidate : result.candidates) assert(candidate.supported);
    SamePosition(result.candidates[0].end, result.candidates[1].end);
    Near(result.candidates[0].distance, result.candidates[1].distance);
    for (size_t i = 0; i < attacks.size(); ++i) {
        SamePosition(result.candidates[0].contacts[i].player, result.candidates[1].contacts[i].player);
        assert(result.candidates[0].contacts[i].inRange == result.candidates[1].contacts[i].inRange);
    }
    const auto diagonal = Project(grid, {}, {.25, .25}, 2, 25,
        {{1, {{6.25, 8.25}}, 0}, {2, {{1.75, 2.25}, {3.25, 4.25}, {3.25, 4.25}, {6.25, 8.25}}, 0}}, {}, 5);
    assert(diagonal.candidates[0].supported && diagonal.candidates[1].supported);
    SamePosition(diagonal.candidates[0].end, {3.25, 4.25});
    SamePosition(diagonal.candidates[0].end, diagonal.candidates[1].end);
    Near(diagonal.candidates[0].distance, diagonal.candidates[1].distance);

    const std::vector<PendingAttack> boundary = {{30, 2, {.9, .9}, 2, 0},
        {31, 0, {.9, .9}, 2, 0}, {32, 1, {.9, .9}, 2, 0}};
    result = Project(grid, {}, {4.9, .25}, 2, 25, {{1, {{9.9, .25}}, 0}}, boundary, 2);
    assert(result.candidates[0].supported);
    assert(!result.candidates[0].contacts[0].inRange);
    assert(result.candidates[0].contacts[1].inRange && result.candidates[0].contacts[2].inRange);
    assert(result.candidates[0].contacts[0].key == 30); // Unsorted attack frames keep input identity/order.
    grid.blocked[grid.Index(3, 0)] = 1;
    result = Project(grid, {}, {5.25, .25}, 2, 25, {{1, {}, 0}}, {{1, 0, {.25, .25}, 2, 0}}, 0);
    assert(result.candidates[0].supported && result.candidates[0].contacts[0].inRange); // No invented LOS filter.

    const auto far = Project(Grid(4, 1, INT32_MAX - 4, 0), {}, {double(INT32_MAX - 2) + .25, .25}, 2, 25,
        {{1, {}, 0}}, {{1, 0, {double(INT32_MIN), 0}, 2, 254}}, 0);
    assert(far.candidates[0].reason == Reason::GeometryOverflow && far.candidates[0].contacts.empty());
}

void LimitsAndValidation() {
    const auto grid = Grid(8, 8);
    const Position start = {.25, .25};
    const double nan = std::numeric_limits<double>::quiet_NaN();
    const double infinity = std::numeric_limits<double>::infinity();
    for (double value : {0.0, -1.0, nan, infinity})
        Rejects<std::invalid_argument>([&] { Project(grid, {}, start, 2, value, {}, {}, 1); });
    for (double value : {nan, infinity, double(INT32_MIN) - 1, double(INT32_MAX) + 1}) {
        Rejects<std::invalid_argument>([&] { Project(grid, {}, {value, 0}, 2, 25, {}, {}, 1); });
        Rejects<std::invalid_argument>([&] { Project(grid, {}, start, 2, 25, {{1, {{value, 0}}, 75}}, {}, 0); });
        Rejects<std::invalid_argument>([&] { Project(grid, {}, start, 2, 25, {}, {{1, 0, {0, value}, 2, 0}}, 0); });
    }
    for (int size : {-1, 128}) {
        Rejects<std::invalid_argument>([&] { Project(grid, {}, start, size, 25, {}, {}, 1); });
        Rejects<std::invalid_argument>([&] { Project(grid, {}, start, 2, 25, {}, {{1, 0, {0, 0}, size, 0}}, 1); });
    }
    Rejects<std::invalid_argument>([&] { Project(grid, {}, start, 2, 25, {}, {}, 76); });
    Rejects<std::invalid_argument>([&] { Project(grid, {}, start, 2, 25, {{1, {}, 76}}, {}, 1); });
    Rejects<std::invalid_argument>([&] { Project(grid, {}, start, 2, 25, {{MaxKey + 1, {}, 0}}, {}, 1); });
    Rejects<std::invalid_argument>([&] { Project(grid, {}, start, 2, 25, {{1, {}, 0}, {1, {}, 0}}, {}, 1); });
    Rejects<std::invalid_argument>([&] { Project(grid, {}, start, 2, 25, {}, {{1, 0, {0, 0}, 2, 255}}, 1); });
    Rejects<std::invalid_argument>([&] { Project(grid, {}, start, 2, 25, {}, {{1, 2, {0, 0}, 2, 0}}, 1); });
    Rejects<std::invalid_argument>([&] { Project(grid, {}, start, 2, 25, {}, {{MaxKey + 1, 0, {0, 0}, 2, 0}}, 1); });
    Rejects<std::invalid_argument>([&] { Project(grid, {}, start, 2, 25, {}, {{1, 0, {0, 0}, 2, 0}, {1, 1, {0, 0}, 2, 0}}, 1); });
    Rejects<std::invalid_argument>([&] { Project(grid, {0}, start, 2, 25, {}, {}, 1); });
    auto broken = grid;
    broken.blocked.clear();
    Rejects<std::invalid_argument>([&] { Project(broken, {}, start, 2, 25, {}, {}, 1); });
    broken = grid; broken.originX = INT32_MAX;
    Rejects<std::invalid_argument>([&] { Project(broken, {}, start, 2, 25, {}, {}, 1); });
    broken = grid; broken.width = -1;
    Rejects<std::invalid_argument>([&] { Project(broken, {}, start, 2, 25, {}, {}, 1); });
    broken = grid; broken.width = broken.height = 50000;
    Rejects<std::length_error>([&] { Project(broken, {}, start, 2, 25, {}, {}, 1); });
    std::vector<Candidate> candidates;
    for (size_t i = 0; i <= MaxCandidates; ++i) candidates.push_back({i, {}, 0});
    Rejects<std::length_error>([&] { Project(grid, {}, start, 2, 25, candidates, {}, 1); });
    candidates = {{1, std::vector<Position>(MaxPathPoints + 1, start), 0}};
    Rejects<std::length_error>([&] { Project(grid, {}, start, 2, 25, candidates, {}, 1); });
    std::vector<PendingAttack> attacks;
    for (size_t i = 0; i <= MaxAttacks; ++i) attacks.push_back({i, 0, {0, 0}, 2, 0});
    Rejects<std::length_error>([&] { Project(grid, {}, start, 2, 25, {}, attacks, 1); });

    const auto longGrid = Grid(65536, 1);
    candidates.clear();
    for (uint64_t key = 0; key < 5; ++key) candidates.push_back({key, {{65535.25, .25}}, 0});
    const auto cap = Project(longGrid, {}, start, 2, std::numeric_limits<double>::max(), candidates, {}, 1);
    assert(cap.cellChecks == MaxTotalCellChecks);
    for (size_t i = 0; i < 4; ++i) {
        assert(cap.candidates[i].supported && cap.candidates[i].cellChecks == MaxCandidateCellChecks);
    }
    assert(!cap.candidates[4].supported && cap.candidates[4].reason == Reason::WorkLimit && cap.candidates[4].cellChecks == 0);
    const auto over = Project(Grid(65537, 1), {}, start, 2, std::numeric_limits<double>::max(),
        {{1, {{65536.25, .25}}, 0}}, {}, 1);
    assert(over.candidates[0].reason == Reason::WorkLimit && over.candidates[0].cellChecks == MaxCandidateCellChecks);
    assert(Project(Grid(0, 0), {}, start, 2, 25, {{1, {}, 0}}, {}, 1).candidates[0].reason == Reason::OutsideWindow);
}

void NumericalResolution() {
    auto grid = Grid(4, 4);
    grid.blocked[grid.Index(0, 0)] = 1;
    const auto tiny = Project(grid, {}, {1, .5}, 2, 1e-20, {{1, {{0, .5}}, 0}}, {}, 1);
    assert(tiny.candidates[0].reason == Reason::NumericalResolution);
    const auto underflow = Project(grid, {}, {1, .5}, 2, std::numeric_limits<double>::denorm_min(),
        {{1, {{0, .5}}, 0}}, {}, 1);
    assert(underflow.candidates[0].reason == Reason::NumericalResolution);
    const auto ordinary = Project(grid, {}, {1.25, .5}, 2, 6.250000000000002,
        {{1, {{.75, .5}}, 0}}, {}, 1);
    assert(ordinary.candidates[0].reason == Reason::NumericalResolution);
    assert(!ordinary.candidates[0].supported && ordinary.candidates[0].contacts.empty());
    const auto exact = Project(grid, {}, {1.25, .5}, 2, 6.25, {{1, {{.75, .5}}, 0}}, {}, 1);
    assert(exact.candidates[0].supported); // Proven exact boundary, not blanket rejection.
    SamePosition(exact.candidates[0].end, {1, .5});
    const auto stationaryAxis = Project(grid, {}, {1, .5}, 2, 1e-20,
        {{1, {{1, 2.5}}, 0}}, {}, 1);
    assert(stationaryAxis.candidates[0].supported); // x is exact and does not move.

    const auto snapGrid = Grid(8, 4, -6, 0);
    const std::vector<PendingAttack> attack = {{1, 1, {-5, .5}, 2, 0}};
    const auto uncertainArrival = Project(snapGrid, {}, {.3, .5}, 2, 17.5,
        {{1, {{1, .5}}, 0}}, attack, 1);
    assert(uncertainArrival.candidates[0].reason == Reason::NumericalResolution);
    const auto passedArrival = Project(snapGrid, {}, {.3, .5}, 2, 25,
        {{1, {{1, .5}}, 0}}, attack, 1);
    assert(passedArrival.candidates[0].supported);
    SamePosition(passedArrival.candidates[0].end, {1, .5});
    assert(!passedArrival.candidates[0].contacts[0].inRange);
}

void MovingSources() {
    const auto grid = Grid(24,8);
    const Position player = {10.25,1.25};
    const std::vector<PendingAttack> attacks = {
        {100,5,{.25,1.25},2,0,{{20.25,1.25}},25,0},
        {101,4,{.25,1.25},2,0,{{20.25,1.25}},25,0},
        {102,6,{10.25,1.25},2,0,{{20.25,1.25}},25,0},
        {103,5,{10.25,1.25},2,0,{{20.25,1.25}},25,0},
        {104,7,{.25,1.25},2,0,{{20.25,1.25}},25,2},
        {105,6,{.25,1.25},2,0,{{20.25,1.25}},25,2},
        {106,2,{.25,1.25},2,0,{{20.25,1.25}},25,2},
        {107,0,{10.25,1.25},2,0},
    };
    const auto result = Project(grid,{},player,2,25,{{10,{},0},{11,{{15.25,1.25}},2}},attacks,7);
    const bool stationary[] = {true,false,false,true,true,false,false,true};
    const bool walking[] = {false,false,true,true,false,false,false,true};
    for (size_t c = 0; c < result.candidates.size(); ++c) {
        const auto& candidate = result.candidates[c];
        assert(candidate.supported && candidate.key == 10+c && candidate.contacts.size() == attacks.size());
        for (size_t i = 0; i < attacks.size(); ++i) {
            const auto& contact = candidate.contacts[i];
            assert(contact.key == attacks[i].key && contact.frame == attacks[i].frame);
            assert(contact.inRange == (c == 0 ? stationary[i] : walking[i]));
            SamePosition(contact.player,{10.25+(c == 0 || contact.frame <= 2 ? 0 : double(contact.frame-2)),1.25});
        }
    }
    assert(result.cellChecks == result.candidates[0].cellChecks+result.candidates[1].cellChecks);
    assert(attacks[0].source.x == .25 && attacks[0].sourcePath[0].x == 20.25); // inputs stay caller-owned

    const auto ended = Project(grid,{},player,2,25,{{1,{},0}},
        {{1,75,{.25,1.25},2,0,{{.25,1.25},{5.25,1.25},{5.25,1.25}},25,0}},75);
    assert(ended.candidates[0].supported && ended.candidates[0].contacts[0].inRange);
    assert(ended.cellChecks == 7); // one player cell plus six source cells, not 75 repeated traversals

    // Empty path preserves all fixed-source behavior, even with inactive pace/hold metadata.
    const std::vector<PendingAttack> fixed = {{1,0,{-10,.25},2,254},{2,7,{10.25,1.25},2,0}};
    auto inactive = fixed;
    for (auto& attack : inactive) { attack.sourcePace = 100; attack.sourceCommitFrames = 75; }
    const auto old = Project(grid,{},player,2,25,{{1,{{15.25,1.25}},2}},fixed,7);
    const auto same = Project(grid,{},player,2,25,{{1,{{15.25,1.25}},2}},inactive,7);
    assert(old.cellChecks == same.cellChecks && old.candidates[0].supported && same.candidates[0].supported);
    SamePosition(old.candidates[0].end,same.candidates[0].end);
    Near(old.candidates[0].distance,same.candidates[0].distance);
    for (size_t i = 0; i < fixed.size(); ++i) {
        assert(old.candidates[0].contacts[i].inRange == same.candidates[0].contacts[i].inRange);
        assert(old.candidates[0].contacts[i].key == same.candidates[0].contacts[i].key);
    }
}

void SourceCollisionAndPrefix() {
    auto grid = Grid(8,8);
    const Position player = {7.25,7.25};
    auto project = [&](const PendingAttack& attack, uint32_t horizon = 3) {
        return Project(grid,{},player,2,25,{{1,{},0}},{{90,0,player,2,0},attack},horizon);
    };
    PendingAttack source = {91,1,{.25,.25},2,254,{{4.25,.25}},100,0};
    grid.blocked[grid.Index(2,0)] = 1;
    auto result = project(source);
    assert(result.candidates[0].reason == Reason::StaticBlocked && result.candidates[0].contacts.empty());
    assert(!result.candidates[0].supported && result.cellChecks == 4);
    SamePosition(result.candidates[0].end,player); Near(result.candidates[0].distance,0);
    source.sourcePace = 25; source.sourcePath = {{20.25,.25}};
    result = project(source,75);
    assert(result.candidates[0].supported && result.cellChecks == 3); // prefix through event, not horizon/tail
    source.frame = 2;
    assert(project(source).candidates[0].reason == Reason::StaticBlocked);
    source.sourceCommitFrames = 75;
    assert(project(source).candidates[0].supported); // held source checks only its start
    grid.blocked[grid.Index(0,0)] = 1;
    assert(project(source).candidates[0].reason == Reason::StaticBlocked); // never ignore even a held source center

    grid.blocked.assign(grid.blocked.size(),0);
    source = {91,3,{.25,.25},2,254,{{9.25,.25}},100,0};
    result = project(source);
    assert(result.candidates[0].reason == Reason::OutsideWindow && result.candidates[0].contacts.empty());
    source.source = {-1.25,.25}; source.sourceCommitFrames = 75;
    assert(project(source).candidates[0].reason == Reason::OutsideWindow);

    source = {91,1,{.25,.25},2,254,{{1.25,1.25}},100,0};
    grid.blocked[grid.Index(1,0)] = 1;
    assert(project(source).candidates[0].reason == Reason::StaticBlocked); // diagonal side
    grid.blocked.assign(grid.blocked.size(),0);
    std::vector<uint8_t> occupied(grid.blocked.size(),0);
    occupied[grid.Index(0,0)] = occupied[grid.Index(1,0)] = occupied[grid.Index(0,1)] = occupied[grid.Index(1,1)] = 1;
    result = Project(grid,occupied,player,2,25,{{1,{},0}},{source},1);
    assert(result.candidates[0].supported && result.cellChecks == 5); // source ignores player's body mask
    occupied[grid.Index(7,7)] = 1;
    assert(Project(grid,occupied,player,2,25,{{1,{},0}},{source},1).candidates[0].reason == Reason::Occupied);

    grid.blocked[grid.Index(1,1)] = 1;
    source.sourcePath = {{.25,2.25},{2.25,2.25}};
    assert(project(source).candidates[0].supported); // follows source turns, not the between-frame chord
    grid.blocked[grid.Index(0,1)] = 1;
    assert(project(source).candidates[0].reason == Reason::StaticBlocked);
}

void SourceResolutionAndLimits() {
    const auto grid = Grid(8,8);
    const Position player = {7.25,7.25};
    PendingAttack source = {1,1,{1,.5},2,254,{{0,.5}},1e-20,0};
    for (double pace : {1e-20,std::numeric_limits<double>::denorm_min()}) {
        source.sourcePace = pace;
        const auto result = Project(grid,{},player,2,25,{{1,{},0}},{source},1);
        assert(result.candidates[0].reason == Reason::NumericalResolution && result.candidates[0].contacts.empty());
        assert(result.cellChecks == 1); // source ambiguity is explicit before any source collision query
    }
    source.source = {1.25,.5}; source.sourcePath = {{.75,.5}}; source.sourcePace = 6.250000000000002;
    assert(Project(grid,{},player,2,25,{{1,{},0}},{source},1).candidates[0].reason == Reason::NumericalResolution);
    source.sourcePace = 6.25;
    assert(Project(grid,{},player,2,25,{{1,{},0}},{source},1).candidates[0].supported); // proven exact floor boundary
    source = {1,2,{.3,.5},2,254,{{1,.5}},17.5,0};
    assert(Project(grid,{},player,2,25,{{1,{},0}},{source},2).candidates[0].reason == Reason::NumericalResolution);
    source.sourceCommitFrames = 75;
    assert(Project(grid,{},player,2,25,{{1,{},0}},{source},2).candidates[0].supported);

    const auto longGrid = Grid(65536,1);
    source = {1,1,{.25,.25},2,0,{{65535.25,.25}},std::numeric_limits<double>::max(),0};
    auto result = Project(longGrid,{}, {.25,.25},2,25,{{1,{},0}},{source},1);
    assert(!result.candidates[0].supported && result.candidates[0].reason == Reason::WorkLimit
        && result.candidates[0].contacts.empty() && result.cellChecks == MaxCandidateCellChecks);
    source.sourcePath = {{65534.25,.25}};
    std::vector<Candidate> candidates;
    for (uint64_t key = 0; key < 5; ++key) candidates.push_back({key,{},0});
    result = Project(longGrid,{}, {.25,.25},2,25,candidates,{source},1);
    size_t sum = 0;
    for (size_t i = 0; i < result.candidates.size(); ++i) {
        const auto& candidate = result.candidates[i];
        assert(candidate.key == i);
        if (i < 4) assert(candidate.supported && candidate.cellChecks == MaxCandidateCellChecks && candidate.contacts[0].key == source.key);
        else assert(candidate.reason == Reason::WorkLimit && candidate.cellChecks == 0 && candidate.contacts.empty());
        sum += candidate.cellChecks;
    }
    assert(sum == result.cellChecks && sum == MaxTotalCellChecks);
    source.sourcePath = {{32767.25,.25}};
    auto second = source; second.key = 2;
    result = Project(longGrid,{}, {.25,.25},2,25,{{1,{},0}},{source,second},1);
    assert(result.candidates[0].reason == Reason::WorkLimit && result.cellChecks == MaxCandidateCellChecks
        && result.candidates[0].contacts.empty()); // repeated trajectories share, never reset, the candidate budget
}

void SourceValidation() {
    const auto grid = Grid(4,4);
    const Position player = {.25,.25};
    PendingAttack source = {1,0,{0,0},2,0,{{1,0}},25,75};
    for (double pace : {0.0,-0.0,-1.0,std::numeric_limits<double>::infinity(),std::numeric_limits<double>::quiet_NaN()}) {
        source.sourcePace = pace;
        Rejects<std::invalid_argument>([&] { Project(grid,{},player,2,25,{}, {source},0); });
    }
    source.sourcePace = 25;
    for (double coordinate : {std::numeric_limits<double>::infinity(),std::numeric_limits<double>::quiet_NaN(),double(INT32_MAX)+1}) {
        source.sourcePath = {{coordinate,0}};
        Rejects<std::invalid_argument>([&] { Project(grid,{},player,2,25,{}, {source},0); });
    }
    source.sourcePath.assign(MaxPathPoints+1,{0,0});
    Rejects<std::length_error>([&] { Project(grid,{},player,2,25,{}, {source},0); });
    source.sourcePath.resize(MaxPathPoints);
    const auto maximum = Project(grid,{},player,2,25,{{1,{},0}},{source},0);
    assert(maximum.candidates[0].supported && maximum.cellChecks == 2);
    source.sourceCommitFrames = 76;
    Rejects<std::invalid_argument>([&] { Project(grid,{},player,2,25,{}, {source},0); });
    source.sourcePath.clear();
    Rejects<std::invalid_argument>([&] { Project(grid,{},player,2,25,{}, {source},0); }); // unused metadata also validates
}

void MissileTrajectories() {
    auto grid = Grid(12, 4);
    const Position start = {1.25,1.25};
    const std::vector<Candidate> candidates = {{1,{},0},{2,{{6.25,1.25}},0},{3,{{6.25,1.25}},2}};
    const std::vector<PendingAttack> attacks = {{30,3,start,2,0}};
    const std::vector<MissilePrefix> missiles = {
        {30,{{1.75,1.25},{3.25,1.25},{2.25,1.25}}},
        {12,{{3.25,1.25}}},
        {27,{{.25,1.25},{2.25,1.25}}},
        {21,{{6.25,1.25},{6.25,1.25},{6.25,1.25},{6.25,1.25},{1.25,1.25}}},
    };
    const auto original = Project(grid,{},start,2,25,candidates,attacks,4);
    const auto empty = Project(grid,{},start,2,25,candidates,attacks,4,{});
    const auto result = Project(grid,{},start,2,25,candidates,attacks,4,missiles);
    assert(result.missileComparisons == 30 && result.cellChecks == original.cellChecks && empty.cellChecks == original.cellChecks);
    assert(empty.missileComparisons == 0 && original.missileComparisons == 0);
    for (size_t c = 0; c < candidates.size(); ++c) {
        const auto& row = result.candidates[c];
        assert(row.supported && row.missileComparisons == 10 && row.missiles.size() == missiles.size());
        assert(empty.candidates[c].missiles.empty() && empty.candidates[c].missileComparisons == 0);
        const auto& old = original.candidates[c];
        for (const auto* comparison : {&row,&empty.candidates[c]}) {
            assert(comparison->key == old.key && comparison->supported == old.supported && comparison->reason == old.reason);
            assert(comparison->distance == old.distance && comparison->cellChecks == old.cellChecks);
            SamePosition(comparison->end,old.end);
            assert(comparison->contacts.size() == old.contacts.size());
            assert(comparison->contacts[0].inRange == old.contacts[0].inRange);
            assert(comparison->contacts[0].key == old.contacts[0].key && comparison->contacts[0].frame == old.contacts[0].frame);
            SamePosition(comparison->contacts[0].player,old.contacts[0].player);
        }
        for (size_t m = 0; m < missiles.size(); ++m) assert(row.missiles[m].key == missiles[m].key);
        assert(row.missiles[0].observedFrames == 3);
        assert(row.missiles[1].observedFrames == 1 && !row.missiles[1].firstCoincidentFrame);
        assert(row.missiles[3].observedFrames == 4 && !row.missiles[3].firstCoincidentFrame);
    }
    const auto& stay = result.candidates[0].missiles;
    const auto& walk = result.candidates[1].missiles;
    const auto& cast = result.candidates[2].missiles;
    assert(stay[0].firstCoincidentFrame == 1u && stay[0].closest->frame == 1 && stay[0].closest->squaredDistance == .25);
    assert(walk[0].firstCoincidentFrame == 2u && walk[0].closest->frame == 2 && walk[0].closest->squaredDistance == 0);
    assert(cast[0].firstCoincidentFrame == 1u && cast[0].closest->frame == 3 && cast[0].closest->squaredDistance == 0);
    assert(!stay[2].firstCoincidentFrame && stay[2].closest->squaredDistance == 1 && stay[2].closest->frame == 1);
    assert(stay[3].closest->frame == 1 && stay[3].closest->squaredDistance == 25); // Tail beyond horizon isn't compared.
    assert(missiles[0].poses[1].x == 3.25);

    const auto zero = Project(grid,{},start,2,25,{{1,{},0}},{},0,missiles);
    assert(zero.candidates[0].supported && zero.missileComparisons == 0);
    assert(zero.candidates[0].missiles.size() == missiles.size());
    for (const auto& row : zero.candidates[0].missiles)
        assert(row.observedFrames == 0 && !row.firstCoincidentFrame && !row.closest);

    grid.blocked[grid.Index(2,1)] = 1;
    const auto blocked = Project(grid,{},start,2,25,candidates,attacks,4,missiles);
    assert(blocked.missileComparisons == 10);
    assert(blocked.candidates[1].reason == Reason::StaticBlocked && blocked.candidates[1].missiles.empty());
    assert(blocked.candidates[2].reason == Reason::StaticBlocked && blocked.candidates[2].missileComparisons == 0);
    const auto sourceBlocked = Project(grid,{},start,2,25,{{1,{},0}},
        {{7,1,{2.25,1.25},2,0,{{3.25,1.25}},25,1}},1,missiles);
    assert(sourceBlocked.candidates[0].reason == Reason::StaticBlocked && sourceBlocked.candidates[0].missiles.empty());
    assert(sourceBlocked.missileComparisons == 0);
    const auto ambiguous = Project(grid,{}, {1,.5},2,1e-20,{{1,{{0,.5}},0}},{},1,missiles);
    assert(ambiguous.candidates[0].reason == Reason::NumericalResolution && ambiguous.candidates[0].missiles.empty());
    assert(ambiguous.missileComparisons == 0);

    const auto signedWorld = Project(Grid(2,2,-1,-1),{}, {-.25,-.25},2,25,{{1,{},0}},{},2,
        {{1,{{-.75,-.75}}},{2,{{double(INT32_MIN),double(INT32_MAX)+.75}}}});
    assert(signedWorld.candidates[0].supported && signedWorld.candidates[0].missiles[0].firstCoincidentFrame == 1u);
    assert(signedWorld.candidates[0].missiles[0].closest->squaredDistance == .5);
    assert(std::isfinite(signedWorld.candidates[0].missiles[1].closest->squaredDistance));
}

void MissileValidation() {
    const auto grid = Grid(4,4);
    const Position start = {.25,.25};
    const MissilePrefix valid = {42,{{0,0}}};
    auto project = [&](const std::vector<MissilePrefix>& missiles) {
        return Project(grid,{},start,2,25,{{1,{},0}},{},1,missiles);
    };
    Rejects<std::invalid_argument>([&] { project({{1,{}}}); });
    Rejects<std::invalid_argument>([&] { project({{MaxKey+1,{{0,0}}}}); });
    Rejects<std::invalid_argument>([&] { project({valid,valid}); });
    Rejects<std::length_error>([&] { project(std::vector<MissilePrefix>(MaxMissiles+1,valid)); });
    Rejects<std::length_error>([&] { project({{1,std::vector<Position>(MaxMissileFrames+1,start)}}); });
    for (double coordinate : {std::numeric_limits<double>::quiet_NaN(), std::numeric_limits<double>::infinity(),
             double(INT32_MIN)-1, double(INT32_MAX)+1}) {
        const auto bad = std::vector<MissilePrefix>{{1,{{0,0},{coordinate,0}}}};
        Rejects<std::invalid_argument>([&] { project(bad); }); // Invalid unused tail beyond horizon.
        Rejects<std::invalid_argument>([&] { Project(grid,{},start,2,25,{},{},0,bad); });
    }
}

void MissileCrossedCells() {
    auto grid = Grid(8,4);
    const Position start = {1.25,1.25};
    const std::vector<Candidate> candidates = {{1,{},0},{2,{{6.25,1.25}},0},{3,{{6.25,1.25}},2}};
    const std::vector<MissilePrefix> missiles = {
        {90,{{3.25,1.25},{1.25,1.25},{1.5,1.25}},{{{3,1}},{{2,1},{1,1}}, {}}},
        {91,{{2.25,2.25}},{{{2,2}}}},
        {92,{start},{{}}},
        {93,{start}},
    };
    const auto result = Project(grid,{},start,2,25,candidates,{},3,missiles);
    assert(result.missileComparisons == 18 && result.crossedCellTests == 24);
    const auto& stay = result.candidates[0].missiles;
    const auto& move = result.candidates[1].missiles;
    const auto& held = result.candidates[2].missiles;
    assert(result.candidates[1].crossedCellTests == 8);
    assert(!move[0].firstCoincidentFrame && move[0].crossedCellFrames == 3u);
    assert(move[0].firstOverlapBeforePlayerUpdate == 2u && move[0].firstOverlapAfterPlayerUpdate == 1u);
    assert(stay[0].firstOverlapBeforePlayerUpdate == 2u && stay[0].firstOverlapAfterPlayerUpdate == 2u);
    assert(held[0].firstOverlapBeforePlayerUpdate == stay[0].firstOverlapBeforePlayerUpdate);
    assert(held[0].firstOverlapAfterPlayerUpdate == stay[0].firstOverlapAfterPlayerUpdate);
    assert(!stay[1].firstOverlapBeforePlayerUpdate && !stay[1].firstOverlapAfterPlayerUpdate); // diagonal
    assert(!move[1].firstOverlapBeforePlayerUpdate && move[1].firstOverlapAfterPlayerUpdate == 1u);
    assert(stay[2].firstCoincidentFrame == 1u && stay[2].crossedCellFrames == 1u);
    assert(!stay[2].firstOverlapBeforePlayerUpdate && !stay[2].firstOverlapAfterPlayerUpdate); // known empty
    assert(stay[3].firstCoincidentFrame == 1u && !stay[3].crossedCellFrames); // omitted

    const auto zero = Project(grid,{},start,2,25,candidates,{},0,missiles);
    assert(zero.crossedCellTests == 0 && zero.candidates[0].missiles[0].crossedCellFrames == 0u);
    assert(!zero.candidates[0].missiles[3].crossedCellFrames);
    const auto truncated = Project(grid,{},start,2,25,{candidates[1]},{},1,missiles);
    assert(truncated.crossedCellTests == 4 && truncated.candidates[0].missiles[0].crossedCellFrames == 1u);
    assert(!truncated.candidates[0].missiles[0].firstOverlapBeforePlayerUpdate);
    grid.blocked[grid.Index(2,1)] = 1;
    const auto blocked = Project(grid,{},start,2,25,{candidates[1]},{},3,missiles);
    assert(!blocked.candidates[0].supported && blocked.candidates[0].missiles.empty() && blocked.crossedCellTests == 0);

    const auto edge = Project(Grid(2,2,65534,0),{}, {65534.25,.25},2,25,{{1,{},0}},{},1,
        {{1,{{65535.5,.5}},{{{65535,0}}}}});
    assert(edge.candidates[0].missiles[0].firstOverlapAfterPlayerUpdate == 1u);
    const auto signedWorld = Project(Grid(2,2,INT32_MIN,INT32_MIN),{}, {double(INT32_MIN),double(INT32_MIN)},
        2,25,{{1,{},0}},{},1,{{1,{{65535.5,.5}},{{{65535,0}}}}});
    assert(signedWorld.crossedCellTests == 2 && !signedWorld.candidates[0].missiles[0].firstOverlapAfterPlayerUpdate);

    const auto rejectTail = [&](const MissilePrefix& missile) {
        Project(grid,{},start,2,25,{},{},0,{missile});
    };
    Rejects<std::invalid_argument>([&] { rejectTail({1,{start,start},{{}}}); });
    Rejects<std::invalid_argument>([&] { rejectTail({1,{start},{{},{}}}); });
    Rejects<std::length_error>([&] {
        rejectTail({1,{start,start},{{},std::vector<Pathing::Point>(MaxMissileCrossedCells+1)}});
    });
    for (const auto bad : {Pathing::Point{-1,0}, {0,-1}, {65536,0}, {0,65536}})
        Rejects<std::invalid_argument>([&] { rejectTail({1,{start,start},{{}, {bad}}}); });
    Rejects<std::invalid_argument>([&] { Project(grid,{},start,1,25,{},{},0,missiles); });
    assert(Project(grid,{},start,1,25,{candidates[0]},{},1,{missiles.back()}).missileComparisons == 1);
}

void SuppliedPlayerPoses() {
    const auto grid = Grid(8,6);
    const Position start = {1.25,1.25};
    Candidate supplied{11,{},0,std::vector<Position>{{2.125,1.25},{2.125,2.5},{2.625,2.75}}};
    const Candidate held{12,{{6.25,1.25}},2};
    const Candidate staying{13,{},0,std::vector<Position>(3,start)};
    const std::vector<PendingAttack> attacks = {{1,0,start,2,0},{2,1,start,2,0},{3,2,start,2,0},{4,3,start,2,0}};
    const std::vector<MissilePrefix> missiles = {
        {90,{{3.25,1.25},{3.25,2.5}},{{{3,1}},{{2,0}}}},
        {91,{{2.125,1.25},{2.125,2.5}}},
    };
    const auto result = Project(grid,{},start,2,25,{supplied,held,staying},attacks,3,missiles);
    const auto& actual = result.candidates[0];
    assert(actual.key == 11 && actual.supported && actual.contacts.size() == 4 && actual.cellChecks == 3);
    SamePosition(actual.contacts[0].player,start);
    for (size_t i = 0; i < supplied.poses->size(); ++i) {
        assert(actual.contacts[i+1].frame == i+1);
        SamePosition(actual.contacts[i+1].player,(*supplied.poses)[i]);
    }
    SamePosition(actual.end,supplied.poses->back());
    assert(actual.distance == .875+1.25+std::hypot(.5,.25));
    assert(actual.missiles[0].crossedCellFrames == 2u && !actual.missiles[0].firstCoincidentFrame);
    assert(actual.missiles[0].firstOverlapBeforePlayerUpdate == 2u &&
        actual.missiles[0].firstOverlapAfterPlayerUpdate == 1u && actual.crossedCellTests == 4);
    assert(actual.missiles[1].firstCoincidentFrame == 1u && actual.missiles[1].closest->squaredDistance == 0);
    const auto& route = result.candidates[1];
    assert(route.supported && route.key == 12 && route.distance == 1);
    SamePosition(route.contacts[2].player,start);
    SamePosition(route.end,{2.25,1.25});
    assert(result.candidates[2].supported && result.candidates[2].cellChecks == 1 && result.candidates[2].distance == 0);
    SamePosition(result.candidates[2].end,start);

    const Candidate empty{1,{},0,std::vector<Position>{}};
    const auto zero = Project(grid,{},start,2,25,{empty},{{1,0,start,2,0}},0,missiles).candidates[0];
    assert(zero.supported && zero.cellChecks == 1 && zero.distance == 0 && zero.missileComparisons == 0);
    SamePosition(zero.end,start);
    SamePosition(zero.contacts[0].player,start);

    auto blocked = grid;
    blocked.blocked[blocked.Index(2,0)] = 1;
    std::vector<uint8_t> occupied(grid.blocked.size(),0);
    occupied[grid.Index(0,1)] = 1;
    const Position anchor = {.25,.25};
    auto check = [&](const Pathing::Grid& terrain, const std::vector<uint8_t>& bodies, Position endpoint, Reason reason) {
        const Candidate direct{1,{},0,std::vector<Position>{endpoint}};
        const auto result = Project(terrain,bodies,anchor,2,25,{direct},{{1,0,anchor,2,0}},1,missiles);
        const auto& row = result.candidates[0];
        assert(!row.supported && row.reason == reason && row.contacts.empty() && row.missiles.empty());
        assert(row.distance == 0 && row.missileComparisons == 0 && row.crossedCellTests == 0);
        SamePosition(row.end,anchor);
    };
    check(blocked,{}, {3.25,.25},Reason::StaticBlocked); // intermediate cell
    check(grid,occupied,{1.25,1.25},Reason::Occupied); // diagonal side
    check(grid,occupied,{.25,2.25},Reason::Occupied);
    check(grid,{}, {8.25,.25},Reason::OutsideWindow);
    check(Grid(int(MaxCandidateCellChecks)+1,1),{}, {double(MaxCandidateCellChecks)+.25,.25},Reason::WorkLimit);
    occupied[grid.Index(1,1)] = 1;
    assert(Project(grid,occupied,start,2,25,{empty},{},0).candidates[0].reason == Reason::Occupied);

    const auto validate = [&](const Candidate& candidate, uint32_t frames) {
        Project(grid,{},start,2,25,{candidate},{},frames);
    };
    Rejects<std::invalid_argument>([&] { validate(supplied,2); });
    Rejects<std::invalid_argument>([&] { validate(supplied,4); });
    auto conflict = empty;
    conflict.path = {start};
    Rejects<std::invalid_argument>([&] { validate(conflict,0); });
    conflict.poses.reset();
    validate(conflict,0); // Absent poses preserve legacy path at horizon zero.
    conflict = empty;
    conflict.commitFrames = 1;
    Rejects<std::invalid_argument>([&] { validate(conflict,0); });
    auto longest = empty;
    longest.poses->assign(MaxCandidatePoseFrames,start);
    validate(longest,MaxCandidatePoseFrames);
    longest.poses->push_back(start);
    Rejects<std::length_error>([&] { validate(longest,MaxCandidatePoseFrames+1); });
    supplied.poses->back().x = std::numeric_limits<double>::quiet_NaN();
    Rejects<std::invalid_argument>([&] { validate(supplied,3); }); // Last pose is checked regardless of events.
}

struct CheckpointClock {
    mutable size_t calls = 0;
    size_t expireAt = std::numeric_limits<size_t>::max();

    Deadline Read() const noexcept {
        return {this, [](const void* context) noexcept {
            const auto& clock = *static_cast<const CheckpointClock*>(context);
            return ++clock.calls >= clock.expireAt;
        }};
    }
};

void ProjectionBudget() {
    const auto cancelled = [](const Result& result) {
        assert(result.budgetExpired && result.candidates.empty());
        assert(result.cellChecks == 0 && result.missileComparisons == 0 && result.crossedCellTests == 0);
    };
    const Position start{.25,.25};
    const auto grid = Grid(5001,2);
    const Candidate shortStep{1,{},0,std::vector<Position>{{30.25,.25}}};
    const Candidate longStep{2,{},0,std::vector<Position>{{5000.25,.25}}};
    auto gridProject = [&](const std::vector<Candidate>& candidates, const CheckpointClock& clock) {
        return Project(grid,{},start,2,25,candidates,{},1,{},clock.Read());
    };
    CheckpointClock alreadyExpired{0,1};
    cancelled(gridProject({shortStep},alreadyExpired));
    assert(alreadyExpired.calls == 1);
    alreadyExpired.calls = 0;
    Candidate invalid = shortStep;
    invalid.key = 3;
    invalid.commitFrames = 1;
    Rejects<std::invalid_argument>([&] { gridProject({shortStep,invalid},alreadyExpired); });
    assert(alreadyExpired.calls == 0);

    CheckpointClock small;
    const auto completed = gridProject({shortStep},small);
    assert(!completed.budgetExpired && completed.candidates[0].supported && completed.cellChecks == 31);
    CheckpointClock midGrid{0,small.calls+2};
    cancelled(gridProject({longStep},midGrid));
    assert(midGrid.calls == midGrid.expireAt);
    CheckpointClock whole;
    const auto both = gridProject({shortStep,longStep},whole);
    assert(!both.budgetExpired && both.candidates.size() == 2 && both.cellChecks == 5032);
    CheckpointClock afterFirst{0,small.calls+4};
    cancelled(gridProject({shortStep,longStep},afterFirst));

    constexpr uint32_t frames = MaxMissileFrames;
    const Candidate held{1,{},0,std::vector<Position>(frames,start)};
    const auto poses = std::vector<Position>(frames,{1.25,.25});
    const MissilePrefix shortMissile{7,{poses.front()}};
    const MissilePrefix centers{7,poses};
    const MissilePrefix crossed{7,poses,std::vector<std::vector<Pathing::Point>>(frames,{{1,0}})};
    auto missileProject = [&](const MissilePrefix& missile, const CheckpointClock& clock) {
        return Project(grid,{},start,2,25,{held},{},frames,{missile},clock.Read());
    };
    CheckpointClock shortClock;
    const auto shortResult = missileProject(shortMissile,shortClock);
    assert(!shortResult.budgetExpired && shortResult.missileComparisons == 1);
    CheckpointClock midCenters{0,shortClock.calls+1};
    cancelled(missileProject(centers,midCenters));
    CheckpointClock centerClock;
    const auto centerResult = missileProject(centers,centerClock);
    assert(!centerResult.budgetExpired && centerResult.missileComparisons == frames);
    CheckpointClock midCrossed{0,centerClock.calls+1};
    cancelled(missileProject(crossed,midCrossed));
    CheckpointClock available;
    const auto timed = missileProject(crossed,available);
    const auto untimed = Project(grid,{},start,2,25,{held},{},frames,{crossed});
    assert(!timed.budgetExpired && !untimed.budgetExpired && timed.cellChecks == untimed.cellChecks);
    assert(timed.missileComparisons == untimed.missileComparisons && timed.crossedCellTests == untimed.crossedCellTests);
    assert(timed.candidates[0].missiles[0].firstOverlapBeforePlayerUpdate ==
        untimed.candidates[0].missiles[0].firstOverlapBeforePlayerUpdate);
}

void MissileMaximum(bool benchmark = false) {
    const auto grid = Grid(32,4);
    const Position start = {.25,.25};
    std::vector<Candidate> candidates;
    for (uint64_t i = 0; i < MaxCandidates; ++i) candidates.push_back({i,{{20.25,.25}},0});
    std::vector<Position> poses;
    for (size_t i = 1; i <= MaxMissileFrames; ++i) poses.push_back({start.x+double(i),1.25});
    std::vector<MissilePrefix> missiles;
    for (uint64_t i = 0; i < MaxMissiles; ++i) missiles.push_back({i,poses});
    constexpr size_t comparisons = MaxMissiles * MaxCandidates * MaxMissileFrames;
    if (!benchmark)
        for (auto& missile : missiles)
            missile.crossedCells.assign(MaxMissileFrames,std::vector<Pathing::Point>(MaxMissileCrossedCells,{31,3}));
    const int repeats = benchmark ? 160 : 1;
    const auto began = std::chrono::steady_clock::now();
    for (int run = 0; run < repeats; ++run) {
        const auto result = Project(grid,{},start,2,25,candidates,{},MaxMissileFrames,missiles);
        assert(result.missileComparisons == comparisons && result.cellChecks == MaxCandidates*(MaxMissileFrames+1));
        assert(result.crossedCellTests == (benchmark ? 0 : comparisons*MaxMissileCrossedCells*2));
        const auto& resultLast = result.candidates.back();
        assert(resultLast.supported && resultLast.missiles.size() == MaxMissiles);
        assert(resultLast.missileComparisons == MaxMissiles*MaxMissileFrames);
        const auto& last = resultLast.missiles.back();
        assert(last.observedFrames == MaxMissileFrames && !last.firstCoincidentFrame);
        assert(last.closest->frame == 1 && last.closest->squaredDistance == 1);
    }
    if (benchmark) {
        const double elapsed = std::chrono::duration<double,std::milli>(std::chrono::steady_clock::now()-began).count();
        std::printf("%zu pose comparisons per projection, %d runs, %.3f ms mean\n", comparisons, repeats, elapsed/repeats);
    }
}

void FloatingContext() {
#if defined(_M_X64) || (defined(_M_IX86_FP) && _M_IX86_FP >= 2) || defined(__SSE2__)
    struct Restore {
        int rounding = std::fegetround();
        unsigned int csr = _mm_getcsr();
        ~Restore() { std::fesetround(rounding); _mm_setcsr(csr); }
    };
    const auto grid = Grid(4, 4);
    {
        const Restore restore;
        assert(std::fesetround(FE_DOWNWARD) == 0);
        const auto result = Project(grid, {}, {.25, .25}, 2, 25, {{1, {{2.25, .25}}, 0}}, {}, 1, {{1,{{1.25,.25}}}});
        assert(result.candidates[0].reason == Reason::NumericalResolution && result.candidates[0].missiles.empty());
        assert(result.missileComparisons == 0);
        assert(std::fegetround() == FE_DOWNWARD); // Production never changes context.
    }
    {
        const Restore restore;
        assert(std::fesetround(FE_DOWNWARD) == 0);
        _mm_setcsr(restore.csr); // x87 and SSE rounding can disagree.
        assert(Project(grid, {}, {.25, .25}, 2, 25, {{1, {}, 0}}, {}, 1).candidates[0].reason == Reason::NumericalResolution);
    }
    const unsigned int modeMask = _MM_ROUND_MASK | _MM_FLUSH_ZERO_MASK | 0x0040U;
    const unsigned int modes[] = {_MM_ROUND_DOWN, _MM_FLUSH_ZERO_MASK, 0x0040U};
    for (unsigned int mode : modes) {
        const Restore restore;
        const unsigned int changed = (restore.csr & ~modeMask) | mode;
        _mm_setcsr(changed);
        const auto result = Project(grid, {}, {.25, .25}, 2, 25, {{1, {{2.25, .25}}, 0}}, {}, 1);
        assert(result.candidates[0].reason == Reason::NumericalResolution);
        assert((_mm_getcsr() & modeMask) == (changed & modeMask));
        assert(Project(grid, {}, {.25, .25}, 2, std::numeric_limits<double>::denorm_min(),
            {{1, {{2.25, .25}}, 0}}, {}, 1).candidates[0].reason == Reason::NumericalResolution);
        Rejects<std::invalid_argument>([&] {
            Project(grid, {}, {.25, .25}, 2, 25, {{1, {{std::numeric_limits<double>::quiet_NaN(), 0}}, 0}}, {}, 1);
        });
    }
    assert(Project(grid, {}, {.25, .25}, 2, 25, {{1, {{2.25, .25}}, 0}}, {}, 1).candidates[0].supported);
#endif
}

}

int main(int argc, char** argv) {
    if (argc == 2 && std::string_view(argv[1]) == "--bench-missiles") {
        MissileMaximum(true);
        return 0;
    }
    MovementAndCommitment();
    CollisionAndPrefix();
    ParameterizationAndGeometry();
    LimitsAndValidation();
    NumericalResolution();
    MovingSources();
    SourceCollisionAndPrefix();
    SourceResolutionAndLimits();
    SourceValidation();
    MissileTrajectories();
    MissileValidation();
    MissileCrossedCells();
    SuppliedPlayerPoses();
    ProjectionBudget();
    MissileMaximum();
    FloatingContext();
}
