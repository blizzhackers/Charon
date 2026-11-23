#pragma once

#include <array>
#include <cstddef>
#include <cstdint>

namespace DamageMitigation {

enum Component : size_t { Physical, Fire, Lightning, Cold, Magic, Count };

struct Defense {
    int32_t flatReduction = 0; // Integer HP, subtracted before resistance.
    int32_t resistance = 0;    // Current stat; difficulty is supplied separately.
    int32_t maxResistBonus = 0;
    int32_t absorbPercent = 0;
    int32_t flatAbsorb = 0;    // Integer HP.
    int32_t attackerPierce = 0;
};

struct Result {
    int32_t damage;
    int32_t healingBeforeDamage;
};

// Ordinary direct components, in signed 1/256 HP units; raw damage must be
// nonnegative. Critical scaling precedes this primitive; block gates the whole
// event. Poison, burning, drains, Energy Shield and other redirections are absent.
// Difficulty penalty must be <= 0 and applies only to fire/lightning/cold.
// Absorb healing and damage belong to one event: cap healing at maximum life
// before applying damage, never turn this pair into independent outcomes.
// Percentage operands support |value| <= 0x100000 and multiplier 0..200 only,
// the verified non-overflowing ordinary branch of D2ApplyPercent (0x483360).
// Unsupported percentage ranges throw range_error; native int32 overflow throws
// overflow_error; negative raw damage or a positive penalty throws invalid_argument.
Result Evaluate(const std::array<int32_t, Count>& raw,
    const std::array<Defense, Count>& defense, int32_t difficultyPenalty = 0);

}
