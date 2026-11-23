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

void Validation() {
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
    Validation();
}
