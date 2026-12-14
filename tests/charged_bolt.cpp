#include "headers/charged_bolt.h"
#include <cassert>
#include <cmath>
#include <cstdint>
#include <limits>
#include <stdexcept>

#ifdef NDEBUG
#error Build this self-check with assertions enabled.
#endif

namespace {
using ChargedBolt::Hit;
using ChargedBolt::Position;
using ChargedBolt::TraceVolley;

void Check(Position caster, const std::vector<Position>& targets, const std::vector<Hit>& expected) {
    const auto actual = TraceVolley(caster, targets, expected.size());
    assert(actual.size() == expected.size());
    for (size_t i = 0; i < actual.size(); ++i) {
        assert(actual[i].victim == expected[i].victim);
        if (actual[i].victim < 0) assert(std::isinf(actual[i].distance) && actual[i].distance > 0);
        else assert(std::abs(actual[i].distance - expected[i].distance) < 1e-12);
    }
}

void LuaFixtures() {
    // Generated with OUR unmodified scripts/lib/bolts.lua (LuaJIT), using its
    // public paths and volley closure's meets helper to retain per-bolt data.
    // Literal values make these checks independent of the C++ LCG/contact code.
    Check({7520,5060}, {{7524,5060},{7522,5062},{7522,5058}},
        {{1,1.8284271247461903},{0,3},{2,1.8284271247461903},{1,1.8284271247461903}});
    Check({100,100}, {{97,94},{100,96},{102,98}},
        {{2,1.8284271247461903},{1,3},{0,6.8284271247461898},{2,1.8284271247461903},{0,6.8284271247461898}});
    Check({-3.1,-7.2}, {{-0.1,-3.2},{-2,-7},{-6,-8}},
        {{1,2},{-1,0},{0,4.8284271247461898},{1,1.4142135623730951},{1,2},{-1,0}});
    Check({0,0}, {{4,0}},
        {{-1,0},{0,3},{0,4.6568542494923806},{-1,0},{-1,0},{-1,0},{-1,0},{-1,0}});
    const std::vector<Hit> vertical = {{-1,0},{0,4.6568542494923806},{-1,0},{0,4.6568542494923806},
        {-1,0},{0,3},{0,4.6568542494923806},{-1,0}};
    Check({0,0}, {{0,4}}, vertical);
    Check({0,0}, {{0,-4}}, vertical);
    Check({0,0}, {{-4,0}},
        {{0,4.6568542494923806},{-1,0},{-1,0},{-1,0},{-1,0},{-1,0},{-1,0},{0,4.6568542494923806}});
    const std::vector<Hit> positiveDiagonal = {{0,5},{-1,0},{0,3.2426406871192852},{0,5},
        {0,5.8284271247461898},{-1,0},{0,3.8284271247461903},{0,7}};
    Check({0,0}, {{3,3}}, positiveDiagonal);
    Check({0,0}, {{3,-3}}, positiveDiagonal);
    const std::vector<Hit> negativeDiagonal = {{0,5.8284271247461898},{0,3.8284271247461903},{-1,0},{-1,0},
        {0,5.8284271247461898},{0,3.8284271247461903},{0,4.4142135623730949},{-1,0}};
    Check({0,0}, {{-3,3}}, negativeDiagonal);
    Check({0,0}, {{-3,-3}}, negativeDiagonal);
    Check({0,0}, {{8,0},{7,0}},
        {{-1,0},{-1,0},{-1,0},{-1,0},{-1,0},{-1,0},{-1,0},{-1,0},{-1,0},{-1,0},{-1,0},{1,6}});
}

void IndependentCases() {
    // Existing Lua path fixture: bolt 1 (zero-based) runs east from 7520,5060
    // through 7522,5060 and 7524,5060 before turning. Circle entry is one
    // subtile before the center; tangent contact is at the center's x.
    auto hits = TraceVolley({7520,5060}, {{7524,5060},{7522,5060}}, 4);
    assert(hits[1].victim == 1 && hits[1].distance == 1);
    hits = TraceVolley({7520,5060}, {{7524,5060},{7522,5061}}, 4);
    assert(hits[1].victim == 1 && hits[1].distance == 2);
    // Every path starts at the caster, so coincident disks tie at distance0.
    hits = TraceVolley({0,0}, {{0,0},{0,0},{0,0}}, ChargedBolt::MaxBolts);
    for (const auto& hit : hits) assert(hit.victim == 0 && hit.distance == 0);
    hits = TraceVolley({7520,5060}, {{7524,5060},{7522,5060},{7522,5060}}, 4);
    assert(hits[1].victim == 1); // earlier other wins a nonzero-distance tie
    hits = TraceVolley({7520,5060}, {{7524,5060},{7524,5060}}, 4);
    assert(hits[1].victim == 0 && hits[1].distance == 3); // aimed target wins
    for (const auto& hit : TraceVolley({7520,5060}, {{7529,5060}}, 128)) assert(hit.victim == -1);
    assert(TraceVolley({0,0}, {{3,3}}, 8)[7].distance == ChargedBolt::Travel); // inclusive cutoff
    // Flooring, including negative values, and translation by a seed period.
    const auto original = TraceVolley({-3.1,-7.2}, {{-0.1,-3.2},{-2,-7},{-6,-8}}, 128);
    const auto floored = TraceVolley({-4,-8}, {{-1,-4},{-2,-7},{-6,-8}}, 128);
    const auto shifted = TraceVolley({65532,65528}, {{65535,65532},{65534,65529},{65530,65528}}, 128);
    for (size_t i = 0; i < original.size(); ++i) {
        assert(original[i].victim == floored[i].victim && original[i].distance == floored[i].distance);
        assert(original[i].victim == shifted[i].victim && original[i].distance == shifted[i].distance);
    }
    // Native-model work remains bounded at both public limits.
    std::vector<Position> targets(ChargedBolt::MaxTargets, {0,0});
    hits = TraceVolley({0,0}, targets, ChargedBolt::MaxBolts);
    assert(hits.size() == ChargedBolt::MaxBolts);
    assert(TraceVolley({0,0}, targets, 0).empty());
    // Path construction can step beyond an int32 endpoint; intermediates must
    // still be valid, and zero-distance contacts retain the exact result.
    const double high = std::numeric_limits<int32_t>::max(), low = std::numeric_limits<int32_t>::min();
    hits = TraceVolley({high,low}, {{high,low}}, 128);
    for (const auto& hit : hits) assert(hit.victim == 0 && hit.distance == 0);
}

template<class F> void Invalid(F fn) {
    bool caught = false;
    try { fn(); } catch (const std::invalid_argument&) { caught = true; }
    assert(caught);
}

void CellAiming() {
    using ChargedBolt::AimCellVolley;
    // Independent replay of individual 9/16 steps, snapping to each path
    // point and testing each change in floor cell against the prior pose.
    const auto cross = AimCellVolley({100.5,100.5}, {{103.2,101.8}}, {2}, 7, false);
    assert(cross.improved && cross.point.x == 106 && cross.point.y == 104);
    assert(cross.directPrimary == 4 && cross.primary == 5);
    const auto box = AimCellVolley({100.5,100.5}, {{103.2,101.8}}, {3}, 7, false);
    assert(!box.improved && box.directPrimary == 7);
    const auto longShot = AimCellVolley({100,100}, {{109,100}}, {2}, 7, true);
    assert(longShot.improved && longShot.directPrimary == 2.5 && longShot.primary == 4);
    assert(longShot.point.x == 112 && longShot.point.y == 100);
    const auto border = AimCellVolley({65535,65535}, {{65527,65534},{65533,65535}}, {3,2}, 24, true);
    assert(border.improved && border.point.x == 65526 && border.point.y == 65534);
    assert(border.directPrimary == 5 && border.directOthers == 8 && border.primary == 6 && border.others == 8);
    const auto tied = AimCellVolley({100,100}, {{103,101},{103,101}}, {2,2}, 7, false);
    assert(tied.primary == cross.primary && tied.others == 0 && tied.directOthers == 0);
    const auto far = AimCellVolley({0,0}, {{4,0},{2147483647,-2147483648.0}}, {2,3}, 1, false);
    assert(far.improved && far.primary == 1 && far.point.x == 5 && far.point.y == 0);
}

void InterceptAiming() {
    using ChargedBolt::AimIntercept;
    using ChargedBolt::Course;
    const Position caster{100.5, 100.5};
    const Course hold{7};
    // Reference enumeration uses the individual fixed-speed updates, with
    // no direction or seed cache. A unit cast seeds at each release cell.
    const auto held = AimIntercept(caster, {{103.2,101.8}}, {2}, 7, hold);
    assert(held.improved && held.primary == 5 && held.directPrimary == 4);
    assert(held.point.x == 106 && held.point.y == 104);
    // Independent enumeration of all world clicks in the radius-20 disk.
    // The only three-contact seed is on the far edge of the last column.
    Course wide{7};
    wide.clickRadius = 20;
    const auto edge = AimIntercept(caster, {{106.5,100.5}}, {2}, 7, wide);
    assert(edge.improved && edge.primary == 3 && edge.directPrimary == 0);
    assert(edge.point.x == 120 && edge.point.y == 100);
    const auto clipped = AimIntercept({65535,65535}, {{65530,65535}}, {2}, 24, wide);
    assert(clipped.improved && clipped.primary == 14 && clipped.directPrimary == 13);
    assert(clipped.point.x == 65528 && clipped.point.y == 65535);
    assert(!AimIntercept({0,0}, {{6,1}}, {2}, 24, wide).improved);
    assert(!AimIntercept(caster, {{106.5,100.5},caster}, {2,3}, 24, wide).improved);
    for (int radius : {-1, 21}) {
        auto invalid = wide;
        invalid.clickRadius = radius;
        Invalid([&] { AimIntercept(caster, {caster}, {2}, 7, invalid); });
    }
    const Course closing{7, {-0.25,0}, 1, {{101,101}}};
    const auto approach = AimIntercept(caster, {{106.5,101.5}}, {2}, 7, closing);
    assert(approach.improved && approach.primary == 14.0/3 && approach.directPrimary == 11.0/3);
    assert(approach.point.x == 110 && approach.point.y == 106);
    const Course turn{7, {-0.5,0}, 2, {{104,102},{104,106}}};
    const auto corner = AimIntercept(caster, {{108.5,102.5}}, {2}, 8, turn);
    assert(corner.improved && corner.directPrimary == 4.0/3 && corner.primary == 14.0/3);
    assert(corner.point.x == 102 && corner.point.y == 102);
    // A size-3 blocker centered on the launcher intercepts every outgoing ray.
    assert(!AimIntercept(caster, {{108.5,102.5},caster}, {2,3}, 8, turn).improved);
    assert(!AimIntercept({0,0}, {{1,0}}, {2}, 24, Course{7, {-1,0}}).improved);
    assert(!AimIntercept({65535,65535}, {{65535,65535}}, {2}, 24, Course{16,{1,1}}).improved);
    struct Limit { mutable int checks; };
    const auto expired = [](const void* c) noexcept { return --static_cast<const Limit*>(c)->checks <= 0; };
    {
        Limit limit{43}; // opening, 41 columns, final guard before publication
        bool caught = false;
        try { AimIntercept(caster, {{106.5,100.5}}, {2}, 7, wide, {&limit, expired}); }
        catch (const WorkDeadline::Exhausted&) { caught = true; }
        assert(caught && limit.checks == 0);
    }
    for (int i : {1, 5, 15}) {
        Limit limit{i};
        bool caught = false;
        try { AimIntercept(caster, {{108.5,102.5}}, {2}, 8, turn, {&limit, expired}); }
        catch (const WorkDeadline::Exhausted&) { caught = true; }
        assert(caught && limit.checks == 0);
    }
    Invalid([&] { AimIntercept(caster, {caster}, {2}, 0, hold); });
    Invalid([&] { AimIntercept(caster, {caster}, {1}, 1, hold); });
    Invalid([&] { AimIntercept(caster, {caster}, {}, 1, hold); });
    Invalid([&] { AimIntercept(caster, {caster}, {2}, 1, Course{0}); });
    Invalid([&] { AimIntercept(caster, {caster}, {2}, 1, Course{17}); });
    Invalid([&] { AimIntercept(caster, {caster}, {2}, 1, Course{7,{},4}); });
    Invalid([&] { AimIntercept(caster, {caster}, {2}, 1, Course{7,{},1,{{1.25,1}}}); });
    Invalid([&] { AimIntercept(caster, {caster}, {2}, 1, Course{7,{0,std::numeric_limits<double>::quiet_NaN()}}); });
}

void PositionAiming() {
    using namespace ChargedBolt;
    const Position caster{100.5,100.5};
    const Position moving{108.5,102.5};
    Course turn{7, {-0.5,0}, 2, {{104,102},{104,106}}};
    CastOrigin origins[] = {{caster,0}, {caster,4}, {{101.5,102.5},4}};
    const auto batch = AimPositions(origins, 3, {moving}, {2}, 8, turn);
    assert(batch.supported);
    for (size_t i = 0; i < 3; ++i) {
        Course course = turn;
        course.release += origins[i].delay;
        const auto legacy = AimIntercept(origins[i].point, {moving}, {2}, 8, course);
        const auto& row = batch.rows[i];
        assert(row.improved == legacy.improved);
        if (legacy.improved) {
            assert(row.x == legacy.point.x && row.y == legacy.point.y);
            assert(row.primary == legacy.primary && row.others == legacy.others);
            assert(row.directPrimary == legacy.directPrimary && row.directOthers == legacy.directOthers);
        } else {
            assert(row.primary == row.directPrimary && row.others == row.directOthers);
        }
    }
    assert(batch.rows[0].improved);
    assert(batch.rows[0].directPrimary != batch.rows[1].directPrimary);

    const CastOrigin last{caster,MaxCastDelay};
    const auto direct = AimPositions(&last, 1, {moving,caster}, {2,3}, 8, Course{16});
    assert(direct.supported && !direct.rows[0].improved);
    assert(direct.rows[0].primary == 0 && direct.rows[0].directPrimary == 0);
    assert(direct.rows[0].others == 8 && direct.rows[0].directOthers == 8);

    // End of the first row's flight stays within the world. Delay on the
    // second row moves the projected full-speed target past the border.
    const Course escaping{7, {-1,0}};
    origins[1].delay = MaxCastDelay;
    assert(AimPositions(origins, 1, {{25,0}}, {2}, 8, escaping).supported);
    assert(!AimPositions(origins, 2, {{25,0}}, {2}, 8, escaping).supported);

    struct Limit { mutable int checks; };
    const auto expired = [](const void* c) noexcept { return --static_cast<const Limit*>(c)->checks <= 0; };
    for (int i : {1, 5, 16, 30}) {
        Limit limit{i};
        bool caught = false;
        try { AimPositions(origins, 2, {moving}, {2}, 8, turn, {&limit, expired}); }
        catch (const WorkDeadline::Exhausted&) { caught = true; }
        assert(caught && limit.checks == 0);
    }
    Invalid([&] { AimPositions(origins, 0, {moving}, {2}, 8, turn); });
    Invalid([&] { AimPositions(origins, MaxCastOrigins + 1, {moving}, {2}, 8, turn); });
    origins[1].delay = MaxCastDelay + 1;
    Invalid([&] { AimPositions(origins, 2, {moving}, {2}, 8, turn); });
    origins[1] = {{65536,0},0};
    Invalid([&] { AimPositions(origins, 2, {moving}, {2}, 8, turn); });
}

void Validation() {
    using ChargedBolt::AimVolley;
    using ChargedBolt::AimCellVolley;
    Invalid([] { AimCellVolley({0,0}, {{4,0}}, {}, 2, false); });
    Invalid([] { AimCellVolley({0,0}, {{4,0}}, {1}, 2, false); });
    Invalid([] { AimCellVolley({0,0}, {{4,0},{2,0}}, {3,4}, 2, false); });
    Invalid([] { AimCellVolley({0,0}, {{4,0}}, {3}, 25, false); });
    const auto better = AimVolley({0,0}, {{4,0}}, 1, false);
    assert(better.improved && better.primary == 1 && better.directPrimary == 0);
    assert(better.point.x == 5 && better.point.y == 0);
    assert(!AimVolley({0,0}, {{1,0}}, 24, true).improved);
    assert(!AimVolley({0,0}, {{4,0},{1,0}}, 6, true).improved);
    const auto far = AimVolley({65535,65535}, {{65531,65535}}, 24, true);
    assert(!far.improved || (far.point.x <= 65535 && far.point.y <= 65535));
    Invalid([] { AimVolley({0,0}, {}, 1, false); });
    Invalid([] { AimVolley({0,0}, {{0,0}}, 0, false); });
    Invalid([] { AimVolley({0,0}, {{0,0}}, 25, false); });
    Invalid([] { AimVolley({0,0}, {{-1,0}}, 1, true); });
    Invalid([] { AimVolley({0,0}, std::vector<Position>(17), 1, false); });
    Invalid([] { TraceVolley({0,0}, {}, 1); });
    Invalid([] { TraceVolley({0,0}, {{0,0}}, ChargedBolt::MaxBolts + 1); });
    Invalid([] { TraceVolley({0,0}, std::vector<Position>(ChargedBolt::MaxTargets + 1), 1); });
    for (double bad : {std::numeric_limits<double>::infinity(), -std::numeric_limits<double>::infinity(),
            std::numeric_limits<double>::quiet_NaN(), 2147483648.0, -2147483649.0}) {
        Invalid([=] { TraceVolley({bad,0}, {{0,0}}, 0); });
        Invalid([=] { TraceVolley({0,bad}, {{0,0}}, 0); });
        Invalid([=] { TraceVolley({0,0}, {{0,0},{bad,0}}, 0); });
        Invalid([=] { TraceVolley({0,0}, {{0,bad}}, 0); });
    }
}
}

int main() {
    LuaFixtures();
    IndependentCases();
    CellAiming();
    InterceptAiming();
    PositionAiming();
    Validation();
}
