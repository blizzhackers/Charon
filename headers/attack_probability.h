#pragma once

#include <cassert>
#include <cstdint>

namespace AttackProbability {

inline int Column(int mode) {
    return mode == 4 ? 0 : mode == 5 ? 1 : mode == 7 || mode == 8 ? 2 : -1;
}

struct Result { int toHit, block; };

// DAMAGE_RollAttackHit (0x57D9B0), with the melee Run bypass (0x57EC71)
// and the moving block penalty (0x57E002); both integer divisions matter.
inline Result Calculate(int64_t attack, int64_t defense, int attackerLevel,
    int defenderLevel, int block, bool melee, bool running, bool reducedBlock) {
    assert(attackerLevel > 0 && defenderLevel > 0);
    if (defense < 0) { attack -= defense; defense = 0; }
    if (attack < 0) { defense -= attack; attack = 0; }
    const int64_t ratio = attack + defense ? attack * 100 / (attack + defense) : 100;
    const int64_t raw = ratio * attackerLevel * 2 / (int64_t(attackerLevel) + defenderLevel);
    const int chance = raw < 5 ? 5 : raw > 95 ? 95 : int(raw);
    if (block < 0) block = 0;
    return { melee && running ? 100 : chance, reducedBlock ? block / 3 : block };
}

}
