#include "headers/damage_mitigation.h"

#include <algorithm>
#include <limits>
#include <stdexcept>

namespace DamageMitigation {
namespace {

int32_t NativeValue(int64_t value) {
    if (value < std::numeric_limits<int32_t>::min() || value > std::numeric_limits<int32_t>::max())
        throw std::overflow_error("damage mitigation exceeds native int32 range");
    return static_cast<int32_t>(value);
}

int64_t Percent(int64_t value, int64_t multiplier) {
    // 0x483360: ordinary signed IMUL/CDQ/IDIV truncates toward zero; larger
    // operands take other rounding branches (or wrap), which are unsupported.
    if (value < -0x100000 || value > 0x100000 || multiplier < 0 || multiplier > 200)
        throw std::range_error("damage percentage exceeds supported ordinary branch");
    const int32_t product = NativeValue(value * multiplier);
    return product / 100;
}

}

Result Evaluate(const std::array<int32_t, Count>& raw,
    const std::array<Defense, Count>& defense, int32_t difficultyPenalty) {
    if (difficultyPenalty > 0)
        throw std::invalid_argument("difficulty resistance penalty must not be positive");
    int64_t total = 0, healing = 0;
    for (size_t i = 0; i < Count; ++i) {
        if (raw[i] < 0) throw std::invalid_argument("raw damage must not be negative");
        if (raw[i] == 0) continue; // Absent components do not receive flat reduction.
        const Defense& d = defense[i];
        const bool elemental = i == Fire || i == Lightning || i == Cold;
        // 0x57BE00/0x732980: pierce precedes difficulty, each in native int32.
        int32_t resistance = d.resistance;
        if (elemental) {
            resistance = NativeValue(int64_t(resistance) - d.attackerPierce);
            resistance = NativeValue(int64_t(resistance) + difficultyPenalty);
        }
        // 0x57BE75/77 applies the upper cap only to positive resistance.
        if (resistance > 0) {
            const int32_t cap = i == Physical ? 50 : std::min(95,
                NativeValue(int64_t(d.maxResistBonus) + 75));
            resistance = std::min(resistance, cap);
        }
        else {
            resistance = std::max(-100, resistance);
        }
        const int32_t reduction = NativeValue(int64_t(d.flatReduction) * 256);
        int64_t damage = NativeValue(int64_t(raw[i]) - reduction);
        if (damage > 0 && resistance != 0) damage = Percent(damage, 100 - std::min<int64_t>(resistance, 100));
        // 0x57BF80 preserves negative MDR overflow across components and feeds
        // it through absorb too; clamping here changes the joint hit and heal.
        if (i != Physical) {
            if (d.absorbPercent > 0) {
                const int64_t absorbed = Percent(damage, std::min(d.absorbPercent, 40));
                healing = NativeValue(healing + absorbed);
                damage -= absorbed;
            }
            const int32_t flatAbsorb = NativeValue(int64_t(d.flatAbsorb) * 256);
            if (flatAbsorb > 0) {
                const int64_t absorbed = std::min<int64_t>(damage, flatAbsorb);
                healing = NativeValue(healing + absorbed);
                damage -= absorbed;
            }
        }
        total = NativeValue(total + damage);
    }
    // ApplyDamage (0x57C6C0) heals first, capped by missing life, then loses
    // the combined hit. Negative healing/damage pools each clamp only here.
    return {NativeValue(std::max<int64_t>(total, 0)), NativeValue(std::max<int64_t>(healing, 0))};
}

}
