// Ordinary client locomotion and explicit pursuit assumptions for map.arrival_field.
#pragma once
#include "navigation_fields.h"
#include "script_game.h"
#include "script_host.h"
#include <cmath>
#include <cstring>
#include <limits>

namespace ScriptMap {
// Client monster mode 3 in both 0x725220/0x7252E0 tables (stride 12).
constexpr uint32_t MonsterGetHitMode = 3;

inline int ArrivalSourceCount(lua_State* L, int table, const char* name = "monsters") {
    if (lua_isnil(L,table)) return 0;
    if (lua_type(L,table) != LUA_TTABLE) throw Script::Error(std::string(name)+" must be a dense array");
    if (table < 0) table += lua_gettop(L)+1;
    int count = 0;
    lua_pushnil(L);
    while (lua_next(L,table)) {
        const int key = Script::ArgInt(L,-2);
        if (key < 1 || key > 128 || ++count > 128) throw Script::Error(std::string(name)+" supports at most 128 entries");
        lua_pop(L,1);
    }
    for (int i = 1; i <= count; ++i) {
        lua_rawgeti(L,table,i);
        const bool missing = lua_isnil(L,-1);
        lua_pop(L,1);
        if (missing) throw Script::Error(std::string(name)+" must be a dense array");
    }
    return count;
}


struct ArrivalSourceDetails {
    Pathing::ArrivalSource source;
    bool fromId = false, assumedPace = false, identityAvailable = false, positionAvailable = false;
    uint32_t id = 0, mode = 0;
    int classId = 0, raw96 = 0, current67 = 0, baseVelocity = 0;
    int stepScale = 0, effectiveScale = 0, storedVelocity = 0, recomputedVelocity = 0, scaledVelocity = 0;
    double nominalSpeed = 0;
    bool geometryAvailable = false;
    int sizeX = -1, resolvedRange = -1;
    int recoveryPhase = 0, recoveryCycle = 0, recoverySpeed = 0, recoveryPasses = 0;
};

inline const char* ArrivalScope(bool contact, bool assumedPace, bool recovery = false) {
    if (!contact) return "conditional_center_arrival";
    if (assumedPace) return "hypothetical_melee_contact";
    return recovery ? "conditional_melee_contact_with_recovery" : "conditional_melee_contact";
}

inline bool ReadArrivalFlag(lua_State* L, int table, const char* key) {
    Script::RawField(L,table,key);
    if (!lua_isnil(L,-1) && lua_type(L,-1) != LUA_TBOOLEAN)
        throw Script::Error(std::string("arrival ")+key+" must be a boolean");
    const bool value = lua_toboolean(L,-1) != 0;
    lua_pop(L,1);
    return value;
}

inline bool ReadArrivalContact(lua_State* L, int table) { return ReadArrivalFlag(L,table,"contact"); }

inline ArrivalSourceDetails ReadArrivalSource(lua_State* L, int table, bool contact = false) {
    if (lua_type(L,table) != LUA_TTABLE) throw Script::Error("monster source must be a table");
    if (table < 0) table += lua_gettop(L)+1;
    ArrivalSourceDetails result;
    Script::RawField(L,table,"id");
    result.fromId = !lua_isnil(L,-1);
    if (result.fromId) {
        const double id = Script::ArgNumber(L,-1);
        if (!std::isfinite(id) || id < 0 || id > UINT32_MAX || id != std::floor(id))
            throw Script::Error("monster id must be an unsigned 32-bit integer");
        result.id = uint32_t(id);
    }
    lua_pop(L,1);
    Script::RawField(L,table,"assumed_speed");
    if (!lua_isnil(L,-1)) {
        if (!contact || !result.fromId) throw Script::Error("assumed_speed requires contact=true and a monster id");
        const double speed = Script::ArgNumber(L,-1);
        if (!std::isfinite(speed) || speed <= 0) throw Script::Error("assumed_speed must be finite and positive");
        result.assumedPace = true;
        result.source.speed = speed;
    }
    lua_pop(L,1);
    if (contact) {
        if (!result.fromId) throw Script::Error("contact arrival requires monster id sources");
        lua_pushnil(L);
        while (lua_next(L,table)) {
            size_t length = 0;
            const char* key = lua_type(L,-2) == LUA_TSTRING ? lua_tolstring(L,-2,&length) : nullptr;
            if (!key || !((length == 2 && std::memcmp(key,"id",2) == 0) ||
                (length == 13 && std::memcmp(key,"assumed_speed",13) == 0)))
                throw Script::Error("contact arrival source accepts only id and optional assumed_speed");
            lua_pop(L,1);
        }
    }
    const char* fields[] = {"x","y","speed"};
    double values[3] = {};
    for (int i = 0; i < 3; ++i) {
        Script::RawField(L,table,fields[i]);
        if (result.fromId) {
            if (!lua_isnil(L,-1)) throw Script::Error("monster source id and x/y/speed are mutually exclusive");
        } else {
            values[i] = i < 2 ? double(Script::ArgInt(L,-1)) : Script::ArgNumber(L,-1);
            if (!std::isfinite(values[i])) throw Script::Error("monster source must be finite");
        }
        lua_pop(L,1);
    }
    if (!result.fromId) {
        if (values[2] <= 0) throw Script::Error("monster speed must be > 0");
        result.source = {int(values[0]),int(values[1]),values[2]};
        result.nominalSpeed = values[2];
        result.positionAvailable = true;
    }
    return result;
}

inline const char* CaptureOrdinaryGeometry(const Game::MonStats2Geometry* geometry, ArrivalSourceDetails& out) {
    out.geometryAvailable = false;
    if (!geometry) return "ordinary_melee_geometry_unavailable";
    out.sizeX = geometry->sizeX;
    out.resolvedRange = geometry->meleeRange;
    if (out.sizeX < 0 || out.sizeX > 127 || out.resolvedRange == 0xFF)
        return "ordinary_melee_geometry_unavailable";
    out.geometryAvailable = true;
    return nullptr;
}

// Transform resolves only output locals. Validation precedes it; no Lua/native lookup here.
template<class Transform>
const char* CaptureOrdinaryIdentity(const Game::Unit* unit, uint8_t act, int area, int sourceArea,
    ArrivalSourceDetails& out, Transform transform, bool recovery = false) {
    if (!unit || unit->type != Game::UnitType::Monster || unit->guid != out.id)
        return "monster_identity_unavailable";
    out.identityAvailable = true;
    out.classId = unit->classId;
    out.mode = unit->mode;
    if (unit->classId < 0 || unit->act != act || !area || sourceArea != area)
        return "monster_area_or_class_unavailable";
    const bool recovering = recovery && unit->mode == MonsterGetHitMode && !out.assumedPace;
    const bool allowedMode = unit->mode == 2 || unit->mode == 15 || recovering ||
        (out.assumedPace && (unit->mode == 1 || unit->mode == 4 || unit->mode == 5));
    const char* unsupported = recovering ? "ordinary_recovery_unavailable" :
        out.assumedPace ? "ordinary_pursuit_unavailable" : "ordinary_locomotion_unavailable";
    if ((unit->flags & 0x10000) || !allowedMode || unit->animationSequence || (unit->flagsEx & 8)) return unsupported;
    if (!unit->stats || !unit->path) return "monster_path_or_stats_unavailable";
    const auto* path = static_cast<const Game::DynamicPath*>(unit->path);
    if (path->owner != unit) return "monster_path_owner_unavailable";
    if (path->acceleration != 0) return unsupported;
    int type = int(unit->type), classId = unit->classId, mode = int(unit->mode);
    transform(type,classId,mode);
    if (type != int(unit->type) || classId != unit->classId || mode != int(unit->mode))
        return unsupported;
    out.source.x = int(path->x >> 16);
    out.source.y = int(path->y >> 16);
    out.positionAvailable = true;
    if (!out.assumedPace) out.storedVelocity = path->velocity;
    return nullptr;
}

inline bool CaptureRecoveryTiming(const Game::Unit& unit, const Game::AnimDataRecord* record,
    int baseClass, bool frozen, ArrivalSourceDetails& out) {
    // Mode 3 entries in both client tables are {0,1,2}: no path step, pre-advance
    // completion (0x4B1327/0x6217FC), then dispatch the completion result (0x4B1516..156E).
    // A skill can step the path first (0x4AF4C0); freeze can skip this tick (0x4B13BC).
    // Exclude special get-hit endings and the flag branch that retains the mode (0x4AF7D6..846).
    if (unit.type != Game::UnitType::Monster || unit.mode != MonsterGetHitMode || frozen ||
        unit.animationSequence || (unit.skills && unit.skills->current) ||
        baseClass < 0 || baseClass == 0x193 || baseClass == 0x194 || baseClass == 0x1F1 ||
        (!(unit.flags & 0x200000) && (unit.flagsEx & 0x2000)) ||
        !record || unit.animationData != record || record->frames <= 0 || record->frames > 144) return false;
    const int phase = unit.animationPhase, cycle = unit.animationCycle, speed = unit.animationSpeed;
    if (cycle != record->frames * 256 || phase < 0 || phase >= cycle || speed <= 0) return false;
    out.recoveryPhase = phase;
    out.recoveryCycle = cycle;
    out.recoverySpeed = speed;
    out.recoveryPasses = (cycle - phase + speed - 1) / speed;
    return true;
}

inline bool PaceInt32(int64_t value) { return value >= INT32_MIN && value <= INT32_MAX; }
inline const char* CalculateOrdinaryPace(ArrivalSourceDetails& out) {
    // 0x621740: signed IMUL/IDIV; reject overflow rather than emulate wrapped arithmetic.
    const int64_t numerator = int64_t(out.raw96)*150, denominator = int64_t(out.raw96)+150;
    if (!PaceInt32(numerator) || !PaceInt32(denominator) || denominator == 0)
        return "ordinary_pace_arithmetic_unavailable";
    const int64_t diminished = out.raw96 ? numerator/denominator : 0;
    int64_t percent = int64_t(out.current67)+diminished;
    if (!PaceInt32(percent) || out.baseVelocity <= 0 || out.baseVelocity > INT16_MAX)
        return "ordinary_pace_arithmetic_unavailable";
    if (percent < 25) percent = 25;
    // 0x62138B..8F, 0x6241B0..C9, 0x650330..33. Signed positive product => >>6 is exact floor.
    const int64_t product = (int64_t(out.baseVelocity)*256)*percent;
    if (!PaceInt32(product)) return "ordinary_pace_arithmetic_unavailable";
    out.recomputedVelocity = int(product/100);
    out.effectiveScale = out.stepScale > 0 ? out.stepScale : 1024;
    const int64_t scaled = int64_t(out.recomputedVelocity)*out.effectiveScale;
    if (!PaceInt32(scaled)) return "ordinary_pace_arithmetic_unavailable";
    out.scaledVelocity = int(scaled >> 6);
    if (out.scaledVelocity <= 0 || !PaceInt32(int64_t(out.scaledVelocity)*4096))
        return "ordinary_pace_arithmetic_unavailable";
    out.nominalSpeed = out.scaledVelocity*25.0/65536;
    // Direction norm <=4096 (0x6EB7E0); two signed component floors add at most sqrt(2).
    out.source.speed = (out.scaledVelocity+std::sqrt(2.0))*25.0/65536;
    return nullptr;
}

// Called on frozen scalar copies only; allocating Lua calls may close the source field.
inline void PushArrivalSource(lua_State* L, const ArrivalSourceDetails& source) {
    lua_createtable(L,0,20);
    Script::SetField(L,"x",source.source.x);
    Script::SetField(L,"y",source.source.y);
    Script::SetField(L,"speed",source.source.speed);
    Script::SetField(L,"conditional",source.fromId && !source.assumedPace);
    if (source.geometryAvailable) {
        Script::SetField(L,"size_x",source.sizeX);
        Script::SetField(L,"resolved_range",source.resolvedRange);
    }
    if (!source.fromId) return;
    Script::SetField(L,"id",source.id);
    Script::SetField(L,"class_id",source.classId);
    Script::SetField(L,"mode",source.mode);
    if (source.assumedPace) {
        Script::SetField(L,"assumed_speed",source.source.speed);
        return;
    }
    Script::SetField(L,"raw96",source.raw96);
    Script::SetField(L,"current67",source.current67);
    Script::SetField(L,"base_velocity",source.baseVelocity);
    Script::SetField(L,"step_scale",source.stepScale);
    Script::SetField(L,"effective_scale",source.effectiveScale);
    Script::SetField(L,"stored_velocity",source.storedVelocity);
    Script::SetField(L,"recomputed_velocity",source.recomputedVelocity);
    Script::SetField(L,"scaled_velocity",source.scaledVelocity);
    Script::SetField(L,"nominal_speed",source.nominalSpeed);
    Script::SetField(L,"used_speed",source.source.speed);
    if (source.recoveryPasses) {
        Script::SetField(L,"recovery_phase256",source.recoveryPhase);
        Script::SetField(L,"recovery_cycle256",source.recoveryCycle);
        Script::SetField(L,"recovery_speed256",source.recoverySpeed);
        Script::SetField(L,"recovery_passes",source.recoveryPasses);
        Script::SetField(L,"pursuit_pace_basis","held_stats_walk_estimate");
    }
}

inline void PushContactWork(lua_State* L, const Pathing::ContactArrivalWork& work) {
    lua_createtable(L,0,12);
    Script::SetField(L,"total",double(work.total));
    Script::SetField(L,"kernel_tests",double(work.kernelTests));
    Script::SetField(L,"queue_pops",double(work.queuePops));
    Script::SetField(L,"group_initializations",double(work.groupInitializations));
    Script::SetField(L,"candidate_insertions",double(work.candidateInsertions));
    Script::SetField(L,"deque_pops",double(work.dequePops));
    Script::SetField(L,"deque_expiries",double(work.dequeExpiries));
    Script::SetField(L,"contact_comparisons",double(work.contactComparisons));
    Script::SetField(L,"row_transitions",double(work.rowTransitions));
    Script::SetField(L,"span_transitions",double(work.spanTransitions));
    Script::SetField(L,"kernel_offsets",double(work.kernelOffsets));
    Script::SetField(L,"kernel_spans",double(work.kernelSpans));
}
}
