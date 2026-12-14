#pragma once

#include "headers/script_host.h"
#include <cstdint>

namespace Game {

struct MonStatsValue {
    int level, minLife, maxLife, experience;
    int resist[6];
    bool ranged;
};

inline int MonStatsClassLevel(const uint8_t* row, int difficulty) {
    return reinterpret_cast<const int16_t*>(row + 0x0AA)[difficulty];
}

inline bool MonStatsUsesRatio(const uint8_t* row) {
    return !(row[0x0C] & 0x04);
}

// MonLvl.txt's 0x78-byte rows put the three expansion columns after classic.
// The returned pointer is valid only during the native capture.
inline const int32_t* MonLvlColumn(const int32_t* table, int count, int level, int difficulty, bool expansion) {
    if (!table || count <= 0) return nullptr;
    const int index = level < 0 ? 0 : level >= count ? count - 1 : level;
    return table + size_t(index) * (0x78 / 4) + (expansion ? 3 : 0) + difficulty;
}

inline int ScaleMonStats(int value, int scale) {
    return int(int64_t(scale) * value / 100);
}

inline MonStatsValue ReadMonStatsValue(const uint8_t* row, int level, int difficulty, const int32_t* column) {
    // MONSTER_CalculateLevelScaledStats (0x6538A0): noRatio rows stay raw.
    const bool scaled = column && MonStatsUsesRatio(row);
    const int hp = scaled ? column[0x30 / 4] : 100;
    const int xp = scaled ? column[0x60 / 4] : 100;
    MonStatsValue value{level,
        ScaleMonStats(reinterpret_cast<const int16_t*>(row + 0x0B0)[difficulty], hp),
        ScaleMonStats(reinterpret_cast<const int16_t*>(row + 0x0B6)[difficulty], hp),
        ScaleMonStats(reinterpret_cast<const int16_t*>(row + 0x0D4)[difficulty], xp),
        {}, (row[0x0F] & 0x10) != 0};
    for (int i = 0; i < 6; ++i) {
        value.resist[i] = reinterpret_cast<const int16_t*>(row + 0x144 + i * 6)[difficulty];
    }
    return value;
}

// Both bindings publish the same frozen scalar fields, including base resists.
inline void SetMonStatsValueFields(lua_State* L, const MonStatsValue& value) {
    Script::SetField(L, "level", value.level);
    Script::SetField(L, "min_life", value.minLife);
    Script::SetField(L, "max_life", value.maxLife);
    Script::SetField(L, "experience", value.experience);
    Script::SetField(L, "ranged", value.ranged);
    static const char* names[] = { "physical", "magic", "fire", "lightning", "cold", "poison" };
    lua_createtable(L, 0, 6);
    for (int i = 0; i < 6; ++i) Script::SetField(L, names[i], value.resist[i]);
    lua_setfield(L, -2, "resist");
}

} // namespace Game
