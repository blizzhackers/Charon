#pragma once

#include <array>

namespace BeltSlots {

// Same-column compatibility is supplied by the native potion-kind predicate
// (0x628A40: same class or the same healing/mana/rejuvenation code group).
// Slot order matches 0x63C600; automatic fallback considers bottom slots only.
inline int Find(int capacity, const std::array<bool, 16>& occupied,
    const std::array<bool, 4>& compatible, bool autoBelt, bool settled) {
    if (!settled || capacity < 4 || capacity > 16 || capacity % 4) return -1;
    // A column still sliding after a drink is not a stable placement snapshot.
    for (int slot = 4; slot < 16; ++slot)
        if (occupied[slot] && !occupied[slot - 4]) return -1;
    for (int column = 0; column < 4; ++column) {
        if (!occupied[column] || !compatible[column]) continue;
        for (int slot = column; slot < capacity; slot += 4)
            if (!occupied[slot]) return slot;
    }
    if (autoBelt)
        for (int slot = 0; slot < 4; ++slot)
            if (!occupied[slot]) return slot;
    return -1;
}

}
