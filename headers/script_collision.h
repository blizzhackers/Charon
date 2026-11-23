#pragma once

#include <cstdint>

namespace ScriptMap {

// Native PLAYER_COLLISION_DEFAULT includes actor presence; retain it for movement.
constexpr uint16_t BlockMask = 0x1C09;
constexpr uint16_t StaticMask = 0x0C09;
constexpr uint16_t ActorMask = 0x1180; // unit presence/reservations, monster and player footprints

// DT1 flags are bytes (0x64C553); object masks (0x6209D0) do not contain 0x1000.
// AddCollision_Type (0x64EA90) adds 0x1000 as actor presence, not terrain.
inline uint16_t StaticCollision(uint16_t collision) { return collision & StaticMask; }

struct ActorFootprint {
    int x = 0, y = 0;
    int pattern = 0; // actual DynamicPath+0x48, native patterns 0..5
    uint16_t flags = 0; // actual DynamicPath+0x4C
};

enum class ActorFootprintAdmission { Current, Corpse, Unavailable };

inline ActorFootprintAdmission AdmitActorFootprint(uint32_t unitType, uint32_t mode) {
    if (unitType == 1) return ActorFootprintAdmission::Current; // Monsters may retain deadCol collision.
    if (unitType != 0 || mode == 0 || mode > 19) return ActorFootprintAdmission::Unavailable;
    // CLIENT_HandlePlayerDeath (0x461010 -> 0x649F70) stamps 0x8000, leaving
    // player path flags/pattern stale. Mode 0 is an ambiguous death transition.
    return mode == 17 ? ActorFootprintAdmission::Corpse : ActorFootprintAdmission::Current;
}

inline bool SupportedFootprint(const ActorFootprint& actor) {
    return actor.pattern >= 0 && actor.pattern <= 5;
}

// AddCollision_Type / RemoveCollision_Type (0x64EA90 / 0x64EC10): patterns 1/2
// add the base cross/3x3 plus presence center/cross; 3/4 use pet presence instead.
inline uint16_t ActorCollisionAt(const ActorFootprint& actor, int x, int y) {
    const int64_t dx = int64_t(x)-actor.x, dy = int64_t(y)-actor.y;
    if (!SupportedFootprint(actor) || !actor.pattern || dx < -1 || dx > 1 || dy < -1 || dy > 1) return 0;
    const bool center = dx == 0 && dy == 0;
    const bool cross = dx == 0 || dy == 0;
    const bool big = actor.pattern == 2 || actor.pattern == 4;
    uint16_t bits = big || cross ? actor.flags : 0;
    if (actor.flags && ((actor.pattern == 1 && center) || (actor.pattern == 2 && cross))) bits |= 0x1000;
    if (actor.flags && ((actor.pattern == 3 && center) || (actor.pattern == 4 && cross))) bits |= 0x2000;
    return bits;
}

inline uint16_t LiveOccupancy(uint16_t collision, uint16_t own, uint16_t others) {
    // Mirror native AND-NOT departure, restoring observed shared contributors.
    // Unobserved overlapping ownership cannot be recovered from an OR-ed grid.
    return ((collision & ~own) | (others & own)) & ActorMask;
}

}
