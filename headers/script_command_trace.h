// Lua boundary for the receipt stream, shared with the standalone host checks.
#pragma once
#include "script_game.h"
#include "script_host.h"

namespace Game {
inline uint32_t ReadCommandTraceLimit(lua_State* L) {
    uint32_t limit = CommandEventCapacity;
    if (!lua_isnoneornil(L, 1)) {
        const int requested = Script::ArgInt(L, 1);
        if (requested < 0) throw Script::Error("limit must not be negative");
        limit = uint32_t(requested);
    }
    return limit;
}
inline int PushCommandTrace(lua_State* L, const CommandSnapshot& snapshot) {
    lua_createtable(L, int(snapshot.count), 0);
    for (uint32_t i = 0; i < snapshot.count; ++i) {
        const CommandEvent& event = snapshot.events[i];
        lua_createtable(L, 0, 24);
        Script::SetField(L, "sequence", double(event.sequence));
        Script::SetField(L, "game", double(event.game));
        Script::SetField(L, "frame", double(event.frame));
        Script::SetField(L, "opcode", int(event.opcode));
        if (event.opcode == 0x18 || event.opcode == 0x95) {
            Script::SetField(L, "reported_life", int(event.reportedLife));
            if (event.hasPlayer) Script::SetField(L, "player", double(event.player));
        } else {
            Script::SetField(L, "monster", double(event.monster));
            Script::SetField(L, "x", int(event.x));
            Script::SetField(L, "y", int(event.y));
            if (event.opcode == 0x6D) {
                Script::SetField(L, "hp_percent128", int(event.hpPercent));
            } else {
                Script::SetField(L, "action", int(event.action));
                Script::SetField(L, "param", int(event.param));
                Script::SetField(L, event.opcode == 0x6C ? "target_type" : "param2", int(event.targetType));
                if (event.opcode == 0x6C) Script::SetField(L, "target", double(event.target));
                else {
                    Script::SetField(L, "target_x", int(event.targetX));
                    Script::SetField(L, "target_y", int(event.targetY));
                }
            }
            Script::SetField(L, "observed_available", event.observedAvailable);
            if (event.observedAvailable) {
                Script::SetField(L, "observed_class_id", double(event.observedClassId));
                Script::SetField(L, "observed_mode", double(event.observedMode));
                Script::SetField(L, "observed_phase256", int(event.observedPhase));
                Script::SetField(L, "observed_speed256", int(event.observedSpeed));
                Script::SetField(L, "observed_cycle256", int(event.observedCycle));
                Script::SetField(L, "observed_record_frames", int(event.observedRecordFrames));
                Script::SetField(L, "observed_sequence", event.observedSequence);
                Script::SetField(L, "observed_ordinary_valid", event.observedOrdinaryValid);
            }
        }
        lua_rawseti(L, -2, int(i) + 1);
    }
    lua_pushnumber(L, double(snapshot.frame));
    lua_pushnumber(L, double(snapshot.sequence));
    return 3;
}
}
