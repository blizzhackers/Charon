#pragma once

#include "damage_distribution.h"
#include "damage_mitigation.h"

namespace MeleeDistribution {

// Normal, unarmed monster physical melee only. min/max are level-scaled integer
// HP stats, clamped natively to min>=1/max>=2 even for negative metadata. After
// conversion to 1/256 HP, max<=min becomes max=min+256; support is [min,max).
// toHit gates block, and critical is one roll on the unblocked hit, doubling raw
// damage before defense. block/critical are conditional probabilities in [0,1].
// Uniform raw rolls and independent gates are a modeling assumption: the native
// modulo-LCG stream is not an IID oracle. These are not real-game risk bounds.
// No player-count damage/AR scaling, elemental components, skills or affixes.
// maxOutcomeWork bounds raw support AND pre-merge candidate outcomes (one per
// active raw/critical branch plus a miss/block outcome when nonzero).
// Invalid probabilities throw invalid_argument; budget excess throws length_error;
// native fixed-point overflow throws overflow_error. Defense errors propagate
// from DamageMitigation when a damaging branch is evaluated. Output is sorted by
// loss, merged after mitigation, in HP units, with no absorb healing for physical.
// Optional deadlines throw WorkDeadline::Exhausted after full validation.
std::vector<DamageDistribution::LifeOutcome> Physical(int32_t minDamage,
    int32_t maxDamage, double toHit, double block, double critical,
    const DamageMitigation::Defense& physicalDefense, size_t maxOutcomeWork, WorkDeadline::Token deadline = {});

// Preflight the entire active physical range before compiling any row of a bank.
void ValidatePhysical(int32_t minDamage, int32_t maxDamage, double toHit, double block, double critical,
    const DamageMitigation::Defense& physicalDefense, size_t maxOutcomeWork);

}
