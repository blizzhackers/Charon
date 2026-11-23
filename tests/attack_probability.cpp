#include "headers/attack_probability.h"
#include <cassert>

#ifdef NDEBUG
#error Build this self-check with assertions enabled.
#endif

int main() {
    using AttackProbability::Calculate;
    assert(Calculate(100, 100, 1, 1, 75, true, false, false).toHit == 50);
    assert(Calculate(1, 2, 4, 1, 0, true, false, false).toHit == 52);
    assert(Calculate(-50, 100, 1, 1, 0, true, false, false).toHit == 5);
    assert(Calculate(100, -50, 1, 1, 0, true, false, false).toHit == 95);
    assert(Calculate(0, 100, 1, 1, 0, true, false, false).toHit == 5);
    assert(Calculate(0, 0, 1, 1, 0, true, false, false).toHit == 95);
    assert(Calculate(2147483647, 1, 99, 1, 0, true, false, false).toHit == 95);
    const auto run = Calculate(100, 100, 1, 1, 75, true, true, true);
    assert(run.toHit == 100 && run.block == 25);
    const auto missile = Calculate(100, 100, 1, 1, 74, false, true, true);
    assert(missile.toHit == 50 && missile.block == 24);
    assert(Calculate(100, 100, 1, 1, 75, true, false, false).block == 75);
    assert(Calculate(100, 100, 1, 1, -1, true, false, false).block == 0);
    const int attackRatings[] = { 0, 50, 100 };
    assert(attackRatings[AttackProbability::Column(4)] == 0);
    assert(attackRatings[AttackProbability::Column(5)] == 50);
    assert(attackRatings[AttackProbability::Column(7)] == 100);
    assert(attackRatings[AttackProbability::Column(8)] == 100);
    assert(AttackProbability::Column(3) == -1);
}
