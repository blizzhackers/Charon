#include "headers/damage_mitigation.h"

#include <cassert>
#include <cstdio>
#include <limits>
#include <stdexcept>

#ifdef NDEBUG
#error Build this self-check with assertions enabled.
#endif

using namespace DamageMitigation;

namespace {
template<class Exception, class F> void Rejects(F function) {
    bool rejected = false;
    try { function(); }
    catch (const Exception&) { rejected = true; }
    assert(rejected);
}
}

int main() {
    std::array<int32_t, Count> raw = {};
    std::array<Defense, Count> defense = {};
    raw[Physical] = 10 * 256;
    defense[Physical].flatReduction = 3;
    defense[Physical].resistance = 50;
    assert(Evaluate(raw, defense).damage == 7 * 128); // flat before resistance

    raw = {}; defense = {};
    raw[Physical] = 10 * 256; raw[Fire] = 256;
    defense[Fire].flatReduction = 3;
    assert(Evaluate(raw, defense).damage == 8 * 256); // negative fire offsets physical
    raw[Fire] = 0;
    assert(Evaluate(raw, defense).damage == 10 * 256); // absent fire has no MDR

    struct Case { Component component; int32_t resist, bonus, pierce, penalty, expected; };
    const Case cases[] = {
        {Physical, 100, 100, 100, -100, 1280},
        {Fire, 100, 0, 0, 0, 640},
        {Lightning, 100, 50, 0, 0, 128},
        {Cold, -200, 0, 0, 0, 5120},
        {Fire, 50, 0, 0, -40, 2304},
        {Physical, 50, 0, 25, -40, 1280},
        {Magic, 50, 0, 25, -40, 1280},
        {Fire, 50, 0, 25, 0, 1920},
        {Fire, 50, 0, -25, 0, 640},
        {Magic, 100, 50, 0, 0, 128},
        {Fire, 0, -80, 0, 0, 2560},
        {Fire, -10, -100, 0, 0, 2816},
        {Fire, 10, -80, 0, 0, 2688},
        {Fire, 50, -80, 50, 0, 2560},
        {Fire, 40, -100, 0, -50, 2816},
        {Magic, 0, -80, 0, 0, 2560},
    };
    for (const Case& c : cases) {
        raw = {}; defense = {}; raw[c.component] = 2560;
        Defense& d = defense[c.component];
        d.resistance = c.resist; d.maxResistBonus = c.bonus; d.attackerPierce = c.pierce;
        const Result result = Evaluate(raw, defense, c.penalty);
        assert(result.damage == c.expected && result.healingBeforeDamage == 0);
    }

    raw = {}; defense = {}; raw[Fire] = 10 * 256;
    defense[Fire].absorbPercent = 90; defense[Fire].flatAbsorb = 2;
    Result result = Evaluate(raw, defense);
    assert(result.damage == 4 * 256 && result.healingBeforeDamage == 6 * 256); // 40% cap, then flat
    raw[Fire] = 256; defense[Fire].absorbPercent = 0;
    result = Evaluate(raw, defense);
    assert(result.damage == 0 && result.healingBeforeDamage == 256); // flat never exceeds positive damage
    raw = {}; defense = {}; raw[Physical] = 1000; raw[Fire] = 1000;
    defense[Fire].absorbPercent = 40; defense[Fire].flatAbsorb = 1;
    raw[Cold] = 512; defense[Cold].flatReduction = 3;
    defense[Cold].absorbPercent = 40; defense[Cold].flatAbsorb = 1;
    result = Evaluate(raw, defense);
    assert(result.damage == 1344 && result.healingBeforeDamage == 400); // negative absorb reduces joint healing

    raw = {}; defense = {}; raw[Fire] = 255;
    defense[Fire].flatReduction = 2; defense[Fire].absorbPercent = 40;
    assert(Evaluate(raw, defense).damage == 0); // -257 * 40 / 100 = -102, signed truncation
    raw[Physical] = 300;
    assert(Evaluate(raw, defense).damage == 145); // 300 + (-257 - (-102))
    raw[Fire] = 255; defense[Fire].flatReduction = 1;
    assert(Evaluate(raw, defense).damage == 299); // -1 * 40 / 100 = 0

    raw = {}; defense = {}; raw[Physical] = 1000;
    defense[Physical].absorbPercent = 40; defense[Physical].flatAbsorb = 10;
    result = Evaluate(raw, defense);
    assert(result.damage == 1000 && result.healingBeforeDamage == 0); // physical has no absorb row
    raw[Physical] = -1;
    Rejects<std::invalid_argument>([&] { Evaluate(raw, defense); });
    raw = {};
    Rejects<std::invalid_argument>([&] { Evaluate(raw, defense, 1); });
    raw[Fire] = 0x100001; defense[Fire].resistance = 50;
    Rejects<std::range_error>([&] { Evaluate(raw, defense); });
    raw[Fire] = 1; defense[Fire].resistance = 0;
    defense[Fire].flatReduction = 4097; defense[Fire].absorbPercent = 40;
    Rejects<std::range_error>([&] { Evaluate(raw, defense); });
    raw[Fire] = 1; defense[Fire].flatReduction = std::numeric_limits<int32_t>::max();
    Rejects<std::overflow_error>([&] { Evaluate(raw, defense); });
    raw = {}; defense = {}; raw[Physical] = std::numeric_limits<int32_t>::max(); raw[Fire] = 1;
    Rejects<std::overflow_error>([&] { Evaluate(raw, defense); });
    raw = {}; defense = {}; raw[Fire] = 0x100000; defense[Fire].resistance = -100;
    assert(Evaluate(raw, defense).damage == 0x200000); // supported endpoint and 200% multiplier

    raw = {}; defense = {}; raw[Fire] = 1;
    defense[Fire].flatAbsorb = std::numeric_limits<int32_t>::max();
    Rejects<std::overflow_error>([&] { Evaluate(raw, defense); });
    raw = {}; defense = {}; raw[Fire] = raw[Lightning] = std::numeric_limits<int32_t>::max();
    defense[Fire].flatAbsorb = defense[Lightning].flatAbsorb = 8388607;
    Rejects<std::overflow_error>([&] { Evaluate(raw, defense); }); // joint healing pool cannot wrap

    raw = {}; defense = {}; raw[Fire] = 2560;
    defense[Fire].resistance = 100; defense[Fire].maxResistBonus = std::numeric_limits<int32_t>::max();
    Rejects<std::overflow_error>([&] { Evaluate(raw, defense); }); // cap addition must not wrap
    defense[Fire].resistance = 0;
    assert(Evaluate(raw, defense).damage == 2560); // unused cap addition is not evaluated
    defense[Fire].maxResistBonus = 0; defense[Fire].attackerPierce = std::numeric_limits<int32_t>::min();
    Rejects<std::overflow_error>([&] { Evaluate(raw, defense, -1); }); // subtract overflows before penalty cancels it
    defense[Fire].resistance = std::numeric_limits<int32_t>::min(); defense[Fire].attackerPierce = 1;
    Rejects<std::overflow_error>([&] { Evaluate(raw, defense); });
    defense[Fire].attackerPierce = 0;
    Rejects<std::overflow_error>([&] { Evaluate(raw, defense, -1); }); // difficulty addition before lower clamp
    defense[Fire].resistance = -1; defense[Fire].attackerPierce = std::numeric_limits<int32_t>::min();
    assert(Evaluate(raw, defense, -std::numeric_limits<int32_t>::max()).damage == 2560);

    raw = {}; defense = {}; raw[Fire] = 2560;
    defense[Fire].resistance = 10; defense[Fire].maxResistBonus = -200;
    Rejects<std::range_error>([&] { Evaluate(raw, defense); }); // positive branch cap -125 yields unsupported 225%
    defense[Fire].resistance = 0;
    assert(Evaluate(raw, defense).damage == 2560); // nonpositive branch skips that cap
    defense[Fire].resistance = -125;
    assert(Evaluate(raw, defense).damage == 5120); // its own lower bound remains -100

    raw = {}; defense = {}; raw[Fire] = 256;
    defense[Fire].flatAbsorb = -8388609;
    Rejects<std::overflow_error>([&] { Evaluate(raw, defense); }); // native shifts before testing positivity
    defense[Fire].flatAbsorb = -1;
    result = Evaluate(raw, defense);
    assert(result.damage == 256 && result.healingBeforeDamage == 0);
    raw = {}; raw[Physical] = 256;
    defense[Physical].flatAbsorb = -8388609;
    assert(Evaluate(raw, defense).damage == 256); // physical never evaluates absorb fields

    std::puts("direct damage mitigation checks passed");
}
