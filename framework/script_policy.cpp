#include "headers/neural_policy.h"
#include "headers/melee_distribution.h"
#include "headers/melee_geometry.h"
#include "headers/charged_bolt.h"
#include "headers/combat_rollout.h"
#include "headers/script_host.h"
#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <limits>
#include <memory>
#include <new>
#include <type_traits>
#include <utility>

namespace {

const char* ModelMetatable = "charon.policy.model";
const char* MeleeMetatable = "charon.policy.melee";
constexpr int MaxMeleeAttacks = 32;
constexpr int MaxMeleeEvents = 128;
constexpr size_t MaxMeleeStates = 4096;
constexpr size_t MaxMeleeBuildWork = 16384;

struct CompiledModel {
    uintptr_t identity;
    NeuralPolicy::Model model;
};

struct CompiledMelee {
    uintptr_t identity;
    DamageDistribution::ReportedLifeModel* model;
    int attacks;
};

int CollectMelee(lua_State* L);

void PushRegistryMetatable(lua_State* L, const char* name) {
    lua_pushstring(L, name);
    lua_rawget(L, LUA_REGISTRYINDEX);
    if (!lua_istable(L, -1)) throw Script::Error("policy: model metatable is unavailable");
}

// Count keys as well as values: Lua's length is ambiguous for sparse arrays.
int DenseLength(lua_State* L, int index, int maximum) {
    if (lua_type(L, index) != LUA_TTABLE) throw Script::Error("policy: expected a dense array");
    if (index < 0) index = lua_gettop(L) + index + 1;
    int count = 0;
    lua_pushnil(L);
    while (lua_next(L, index)) {
        if (lua_type(L, -2) != LUA_TNUMBER) throw Script::Error("policy: array keys must be integers");
        const double key = lua_tonumber(L, -2);
        if (!std::isfinite(key) || key < 1 || key > maximum || key != std::floor(key))
            throw Script::Error("policy: array key out of range");
        if (++count > maximum) throw Script::Error("policy: array too long");
        lua_pop(L, 1);
    }
    for (int i = 1; i <= count; ++i) {
        lua_rawgeti(L, index, i);
        const bool missing = lua_isnil(L, -1);
        lua_pop(L, 1);
        if (missing) throw Script::Error("policy: array has a hole");
    }
    return count;
}

double Number(lua_State* L, int index, double minimum, double maximum) {
    if (lua_type(L, index) != LUA_TNUMBER) throw Script::Error("policy: expected a number");
    const double value = lua_tonumber(L, index);
    if (!std::isfinite(value) || value < minimum || value > maximum)
        throw Script::Error("policy: number out of range or nonfinite");
    return value;
}

int32_t Integer(lua_State* L, int index, int32_t minimum, int32_t maximum) {
    const double value = Number(L, index, minimum, maximum);
    if (value != std::floor(value)) throw Script::Error("policy: expected an integer");
    return static_cast<int32_t>(value);
}

double FieldNumber(lua_State* L, int table, const char* key, double minimum, double maximum) {
    Script::RawField(L, table, key);
    const double result = Number(L, -1, minimum, maximum);
    lua_pop(L, 1);
    return result;
}

int32_t FieldInteger(lua_State* L, int table, const char* key, bool optional = false) {
    Script::RawField(L, table, key);
    const int32_t result = optional && lua_isnil(L, -1) ? 0 : Integer(L, -1,
        std::numeric_limits<int32_t>::min(), std::numeric_limits<int32_t>::max());
    lua_pop(L, 1);
    return result;
}

template<bool FixedLeg>
int MeleeSteps(lua_State* L) {
    if (lua_gettop(L) != (FixedLeg ? 5 : 3) || !lua_istable(L, 1))
        throw Script::Error(FixedLeg ? "policy.melee_leg: expected player, strikes, speed, x and y"
            : "policy.melee_steps: expected player, strikes and speed");
    const int n = DenseLength(L, 2, MeleeGeometry::MaxStrikes);
    const double x = FieldNumber(L, 1, "x", 0, 65536);
    const double y = FieldNumber(L, 1, "y", 0, 65536);
    const int size = FieldInteger(L, 1, "size_x");
    const double speed = Number(L, 3, 0, 100);
    MeleeGeometry::Strike strikes[MeleeGeometry::MaxStrikes];
    for (int i = 0; i < n; ++i) {
        lua_rawgeti(L, 2, i+1);
        const int row = lua_gettop(L);
        if (!lua_istable(L, row)) throw Script::Error("policy: expected a melee strike");
        strikes[i] = {{FieldInteger(L, row, "x"), FieldInteger(L, row, "y"), FieldInteger(L, row, "size_x")},
            FieldInteger(L, row, "range"), FieldInteger(L, row, "frames"), FieldNumber(L, row, "seconds", 0, 3600)};
        lua_pop(L, 1);
    }
    if constexpr (FixedLeg) {
        const int tx = Integer(L, 4, 0, 65535);
        const int ty = Integer(L, 5, 0, 65535);
        const auto result = MeleeGeometry::CompareLeg(x, y, size, speed, strikes, n, tx, ty);
        lua_pushnumber(L, result.holding);
        lua_pushnumber(L, result.moving);
        lua_pushboolean(L, result.introduced);
        return 3;
    } else {
        const auto result = MeleeGeometry::Evade(x, y, size, speed, strikes, n);
        lua_createtable(L, result.count, 0);
        for (int i = 0; i < result.count; ++i) {
            const auto& s = result.steps[i];
            lua_createtable(L, 0, 5);
            lua_pushinteger(L, s.x); lua_setfield(L, -2, "x");
            lua_pushinteger(L, s.y); lua_setfield(L, -2, "y");
            lua_pushinteger(L, s.frames); lua_setfield(L, -2, "frames");
            lua_pushnumber(L, s.exposure); lua_setfield(L, -2, "exposure");
            lua_pushnumber(L, s.gain); lua_setfield(L, -2, "gain");
            lua_rawseti(L, -2, i+1);
        }
        lua_pushnumber(L, result.holding);
        return 2;
    }
}

ChargedBolt::Position BoltPosition(lua_State* L, int index) {
    if (lua_type(L, index) != LUA_TTABLE) throw Script::Error("policy: expected bolt position");
    const double limit = std::numeric_limits<double>::max();
    return {FieldNumber(L,index,"x",-limit,limit), FieldNumber(L,index,"y",-limit,limit)};
}

template<bool Cells>
void ReadBoltTargets(lua_State* L, int count, ChargedBolt::Position* targets, int* sizes) {
    for (int i = 0; i < count; ++i) {
        lua_rawgeti(L, 2, i + 1);
        targets[i] = BoltPosition(L, lua_gettop(L));
        if constexpr (Cells) {
            Script::RawField(L, lua_gettop(L), "size_x");
            sizes[i] = Integer(L, -1, 2, 3);
            lua_pop(L, 1);
        }
        lua_pop(L, 1);
    }
}

ChargedBolt::Course ReadBoltCourse(lua_State* L, const char* error, WorkDeadline::WallBudget<>& budget) {
    if (lua_gettop(L) != 4 || !lua_istable(L, 4)) throw Script::Error(error);
    ChargedBolt::Course course;
    course.release = FieldInteger(L, 4, "release");
    course.step = {FieldNumber(L, 4, "dx", -2, 2), FieldNumber(L, 4, "dy", -2, 2)};
    Script::RawField(L, 4, "click_radius");
    if (!lua_isnil(L, -1)) course.clickRadius = Integer(L, -1, 1, ChargedBolt::MaxClickRadius);
    lua_pop(L, 1);
    Script::RawField(L, 4, "max_ms");
    if (!lua_isnil(L, -1)) budget.maxMs = Number(L, -1, 0, 16);
    lua_pop(L, 1);
    Script::RawField(L, 4, "points");
    if (!lua_isnil(L, -1)) {
        course.count = DenseLength(L, -1, ChargedBolt::MaxCoursePoints);
        for (int i = 0; i < course.count; ++i) {
            lua_rawgeti(L, -1, i + 1);
            course.points[i] = BoltPosition(L, lua_gettop(L));
            lua_pop(L, 1);
        }
    }
    lua_pop(L, 1);
    return course;
}

template<bool Aim, bool Cells = false, bool Intercept = false>
int BoltVolley(lua_State* L) {
    WorkDeadline::WallBudget<> budget{{}, -1};
    if constexpr (Intercept) budget.began = std::chrono::steady_clock::now();
    if (!lua_checkstack(L, 8)) throw Script::Error("policy: insufficient Lua stack");
    const auto caster = BoltPosition(L, 1);
    const int count = DenseLength(L, 2, int(Aim ? ChargedBolt::MaxAimTargets : ChargedBolt::MaxTargets));
    if (!count) throw Script::Error("policy: aimed target required");
    const int bolts = Integer(L, 3, Aim ? 1 : 0, int(Aim ? ChargedBolt::MaxAimBolts : ChargedBolt::MaxBolts));
    ChargedBolt::Position targets[ChargedBolt::MaxTargets];
    int sizes[ChargedBolt::MaxAimTargets];
    ChargedBolt::Hit hits[ChargedBolt::MaxBolts];
    ReadBoltTargets<Cells>(L, count, targets, sizes);
    if (Aim) {
        ChargedBolt::Aim best;
        if constexpr (Intercept) {
            const auto course = ReadBoltCourse(L, "policy.bolt_intercept: course required", budget);
            bool expired = false;
            try {
                best = ChargedBolt::AimIntercept(caster, {targets, targets + count},
                    {sizes, sizes + count}, size_t(bolts), course, budget.Native());
            } catch (const WorkDeadline::Exhausted&) {
                expired = true;
            }
            if (expired) { lua_pushnil(L); lua_pushliteral(L, "budget"); return 2; }
        } else if constexpr (Cells) {
            const bool closing = Script::OptBool(L, 4, false);
            best = ChargedBolt::AimCellVolley(caster, {targets, targets + count},
                {sizes, sizes + count}, size_t(bolts), closing);
        } else {
            const bool closing = Script::OptBool(L, 4, false);
            best = ChargedBolt::AimVolley(caster, {targets, targets + count}, size_t(bolts), closing);
        }
        if (!best.improved) { lua_pushnil(L); return 1; }
        lua_createtable(L, 0, 6);
        lua_pushnumber(L, best.point.x); lua_setfield(L, -2, "x");
        lua_pushnumber(L, best.point.y); lua_setfield(L, -2, "y");
        lua_pushnumber(L, best.primary); lua_setfield(L, -2, "primary");
        lua_pushnumber(L, best.others); lua_setfield(L, -2, "others");
        lua_pushnumber(L, best.directPrimary); lua_setfield(L, -2, "direct_primary");
        lua_pushnumber(L, best.directOthers); lua_setfield(L, -2, "direct_others");
        return 1;
    }
    { // Native containers must be gone before Lua allocation can longjmp.
        const auto traced = ChargedBolt::TraceVolley(caster, {targets, targets + count}, size_t(bolts));
        std::copy(traced.begin(), traced.end(), hits);
    }
    lua_createtable(L, bolts, 0);
    for (int i = 0; i < bolts; ++i) {
        lua_createtable(L, 0, hits[i].victim >= 0 ? 2 : 0);
        if (hits[i].victim >= 0) {
            lua_pushinteger(L, hits[i].victim + 1); lua_setfield(L, -2, "victim");
            lua_pushnumber(L, hits[i].distance); lua_setfield(L, -2, "distance");
        }
        lua_rawseti(L, -2, i + 1);
    }
    return 1;
}

int BoltPositions(lua_State* L) {
    WorkDeadline::WallBudget<> budget{std::chrono::steady_clock::now(), -1};
    if (!lua_checkstack(L, 8)) throw Script::Error("policy: insufficient Lua stack");
    const int count = DenseLength(L, 1, int(ChargedBolt::MaxCastOrigins));
    if (!count) throw Script::Error("policy.bolt_positions: origin required");
    ChargedBolt::CastOrigin origins[ChargedBolt::MaxCastOrigins];
    for (int i = 0; i < count; ++i) {
        lua_rawgeti(L, 1, i + 1);
        const int row = lua_gettop(L);
        origins[i].point = BoltPosition(L, row);
        Script::RawField(L, row, "delay");
        origins[i].delay = Integer(L, -1, 0, ChargedBolt::MaxCastDelay);
        lua_pop(L, 2);
    }
    const int targetCount = DenseLength(L, 2, int(ChargedBolt::MaxAimTargets));
    if (!targetCount) throw Script::Error("policy: aimed target required");
    const int bolts = Integer(L, 3, 1, int(ChargedBolt::MaxAimBolts));
    ChargedBolt::Position targets[ChargedBolt::MaxAimTargets];
    int sizes[ChargedBolt::MaxAimTargets];
    ReadBoltTargets<true>(L, targetCount, targets, sizes);
    const auto course = ReadBoltCourse(L, "policy.bolt_positions: course required", budget);
    const auto deadline = budget.Native();
    static_assert(std::is_trivial_v<ChargedBolt::PositionAims> &&
        std::is_standard_layout_v<ChargedBolt::PositionAims>);
    ChargedBolt::PositionAims result{};
    bool expired = false;
    try {
        result = ChargedBolt::AimPositions(origins, size_t(count), {targets, targets + targetCount},
            {sizes, sizes + targetCount}, size_t(bolts), course, deadline);
    } catch (const WorkDeadline::Exhausted&) {
        expired = true;
    }
    if (expired || deadline.Expired()) { lua_pushnil(L); lua_pushliteral(L, "budget"); return 2; }
    if (!result.supported) { lua_pushnil(L); lua_pushliteral(L, "unsupported"); return 2; }
    lua_createtable(L, count, 0);
    for (int i = 0; i < count; ++i) {
        const auto& aim = result.rows[i];
        lua_createtable(L, 0, aim.improved ? 6 : 4);
        if (aim.improved) {
            lua_pushnumber(L, aim.x); lua_setfield(L, -2, "x");
            lua_pushnumber(L, aim.y); lua_setfield(L, -2, "y");
        }
        lua_pushnumber(L, aim.primary); lua_setfield(L, -2, "primary");
        lua_pushnumber(L, aim.others); lua_setfield(L, -2, "others");
        lua_pushnumber(L, aim.directPrimary); lua_setfield(L, -2, "direct_primary");
        lua_pushnumber(L, aim.directOthers); lua_setfield(L, -2, "direct_others");
        lua_rawseti(L, -2, i + 1);
    }
    if (deadline.Expired()) {
        lua_pop(L, 1);
        lua_pushnil(L);
        lua_pushliteral(L, "budget");
        return 2;
    }
    return 1;
}

void ReserveMeleeStack(lua_State* L) {
    if (!lua_checkstack(L, 16)) throw Script::Error("policy: insufficient Lua stack");
}

CompiledMelee* AuthenticMelee(lua_State* L, int index = 1) {
    if (lua_type(L, index) != LUA_TUSERDATA || lua_objlen(L, index) != sizeof(CompiledMelee)) return nullptr;
    void* memory = lua_touserdata(L, index);
    uintptr_t identity = 0;
    std::memcpy(&identity, memory, sizeof(identity));
    return identity == reinterpret_cast<uintptr_t>(memory) ? static_cast<CompiledMelee*>(memory) : nullptr;
}

bool HasMeleeCollector(lua_State* L) {
    Script::RawField(L, -1, "__gc");
    const bool matches = lua_tocfunction(L, -1) == CollectMelee;
    lua_pop(L, 1);
    return matches;
}

CompiledMelee* FindMelee(lua_State* L, int index = 1) {
    if (!AuthenticMelee(L, index) || !lua_getmetatable(L, index)) return nullptr;
    lua_pushstring(L, MeleeMetatable);
    lua_rawget(L, LUA_REGISTRYINDEX);
    const bool matches = lua_istable(L, -1) && lua_rawequal(L, -1, -2) && HasMeleeCollector(L);
    lua_pop(L, 2);
    // Registry lookup can run GC; an explicit finalizer may have invalidated it.
    return matches ? AuthenticMelee(L, index) : nullptr;
}

CompiledMelee* RequireMelee(lua_State* L) {
    CompiledMelee* compiled = FindMelee(L);
    if (!compiled || !compiled->model) throw Script::Error("policy.melee_risk: expected live melee model");
    return compiled;
}

int CollectMelee(lua_State* L) {
    // Collection cannot depend on the mutable debug registry or metatable.
    CompiledMelee* compiled = AuthenticMelee(L);
    if (compiled) {
        auto* model = compiled->model;
        compiled->model = nullptr;
        compiled->identity = 0;
        delete model;
    }
    return 0;
}

struct MeleeAttack {
    int32_t minimum, maximum;
    double toHit, block, critical;
};

size_t MeleeWork(const MeleeAttack& attack) {
    const int64_t minimum = int64_t(std::max(attack.minimum, 1)) * 256;
    int64_t maximum = int64_t(std::max(attack.maximum, 2)) * 256;
    if (maximum <= minimum) maximum = minimum + 256;
    if (minimum > std::numeric_limits<int32_t>::max() || maximum > std::numeric_limits<int32_t>::max())
        throw Script::Error("policy.compile_melee: damage exceeds native fixed range");
    // Match Physical's support and active-branch guard, across the entire bank.
    const uint64_t support = static_cast<uint64_t>(maximum - minimum);
    const long double hit = static_cast<long double>(attack.toHit) * (1.0L - attack.block);
    const long double zero = (1.0L - attack.toHit) + static_cast<long double>(attack.toHit) * attack.block;
    const unsigned branches = (hit * (1.0L - attack.critical) > 0 ? 1u : 0u) +
        (hit * attack.critical > 0 ? 1u : 0u);
    const uint64_t work = std::max(support, support * branches + (zero > 0 ? 1u : 0u));
    if (work > MaxMeleeBuildWork)
        throw Script::Error("policy.compile_melee: outcome work budget exceeded");
    return static_cast<size_t>(work);
}

struct RolloutDistributionRow {
    uint32_t first, count;
    bool physical;
    MeleeAttack attack;
    size_t victim;
    int32_t flatReduction, resistance;
};

struct RolloutOutcomeRow {
    double probability;
    uint32_t first, count;
};

struct RolloutEffectRow {
    size_t victim;
    int32_t loss256, healingBeforeLoss256;
};

struct RolloutScratch {
    CombatRollout::Actor actors[CombatRollout::MaxActors];
    RolloutDistributionRow distributions[CombatRollout::MaxDistributions];
    RolloutOutcomeRow outcomes[CombatRollout::MaxOutcomes];
    RolloutEffectRow effects[CombatRollout::MaxEffects];
    CombatRollout::Event events[CombatRollout::MaxEvents];
};
static_assert(std::is_trivial<RolloutScratch>::value, "Rollout scratch must own no C++ resources");

uint64_t UnsignedField(lua_State* L, int table, const char* key, double maximum = 9007199254740991.0) {
    const double value = FieldNumber(L, table, key, 0, maximum);
    if (value != std::floor(value)) throw Script::Error("policy.rollout: expected an exact unsigned integer");
    return static_cast<uint64_t>(value);
}

size_t RolloutIndex(lua_State* L, int table, const char* key, int count, bool environment = false) {
    Script::RawField(L, table, key);
    const size_t index = environment && lua_isnil(L, -1) ? CombatRollout::Environment :
        static_cast<size_t>(Integer(L, -1, 1, count) - 1);
    lua_pop(L, 1);
    return index;
}

int Rollout(lua_State* L) {
    if (!lua_checkstack(L, 16)) throw Script::Error("policy.rollout: insufficient Lua stack");
    if (lua_type(L, 1) != LUA_TTABLE) throw Script::Error("policy.rollout: expected spec table");
    // Rooted POD owns only copied input. Lua parse/push can longjmp without leaking C++ resources.
    auto* input = new (lua_newuserdata(L, sizeof(RolloutScratch))) RolloutScratch;
    Script::RawField(L, 1, "actors");
    const int actorCount = DenseLength(L, -1, int(CombatRollout::MaxActors));
    for (int i = 0; i < actorCount; ++i) {
        lua_rawgeti(L, -1, i + 1);
        if (lua_type(L, -1) != LUA_TTABLE) throw Script::Error("policy.rollout: expected actor table");
        input->actors[i] = {UnsignedField(L, -1, "id"), FieldInteger(L, -1, "life256"),
            FieldInteger(L, -1, "max_life256")};
        lua_pop(L, 1);
    }
    lua_pop(L, 1);
    const size_t player = RolloutIndex(L, 1, "player", actorCount);
    const uint32_t horizon = static_cast<uint32_t>(UnsignedField(L, 1, "horizon", double(UINT32_MAX)));
    const uint64_t seed = UnsignedField(L, 1, "seed");
    Script::RawField(L, 1, "samples");
    const int sampleCount = Integer(L, -1, 1, int(CombatRollout::MaxSamples));
    lua_pop(L, 1);

    size_t outcomeCount = 0, effectCount = 0;
    Script::RawField(L, 1, "distributions");
    const int distributionCount = DenseLength(L, -1, int(CombatRollout::MaxDistributions));
    for (int i = 0; i < distributionCount; ++i) {
        lua_rawgeti(L, -1, i + 1);
        if (lua_type(L, -1) != LUA_TTABLE) throw Script::Error("policy.rollout: expected distribution table");
        const int row = lua_gettop(L);
        auto& distribution = input->distributions[i];
        distribution.first = uint32_t(outcomeCount);
        Script::RawField(L, row, "physical");
        distribution.physical = !lua_isnil(L, -1);
        if (distribution.physical) {
            if (lua_type(L, -1) != LUA_TTABLE) throw Script::Error("policy.rollout: expected physical attack table");
            const int physical = lua_gettop(L);
            distribution.victim = RolloutIndex(L, physical, "victim", actorCount);
            distribution.attack = {FieldInteger(L, physical, "min"), FieldInteger(L, physical, "max"),
                FieldNumber(L, physical, "to_hit", 0, 1), FieldNumber(L, physical, "block", 0, 1),
                FieldNumber(L, physical, "critical", 0, 1)};
            distribution.flatReduction = FieldInteger(L, physical, "flat_reduction", true);
            distribution.resistance = FieldInteger(L, physical, "resistance", true);
            lua_pushnil(L);
            while (lua_next(L, row)) {
                if (lua_type(L, -2) != LUA_TSTRING || std::strcmp(lua_tostring(L, -2), "physical") != 0)
                    throw Script::Error("policy.rollout: physical and explicit outcomes are mutually exclusive");
                lua_pop(L, 1);
            }
            distribution.count = 0;
            lua_pop(L, 2); // physical, distribution
            continue;
        }
        lua_pop(L, 1);
        distribution.count = uint32_t(DenseLength(L, row, int(CombatRollout::MaxOutcomes - outcomeCount)));
        for (uint32_t j = 0; j < distribution.count; ++j) {
            lua_rawgeti(L, row, int(j + 1));
            if (lua_type(L, -1) != LUA_TTABLE) throw Script::Error("policy.rollout: expected outcome table");
            auto& outcome = input->outcomes[outcomeCount++];
            outcome.probability = FieldNumber(L, -1, "probability", 0, std::numeric_limits<double>::max());
            outcome.first = uint32_t(effectCount);
            Script::RawField(L, -1, "effects");
            outcome.count = uint32_t(DenseLength(L, -1, int(CombatRollout::MaxEffects - effectCount)));
            for (uint32_t k = 0; k < outcome.count; ++k) {
                lua_rawgeti(L, -1, int(k + 1));
                if (lua_type(L, -1) != LUA_TTABLE) throw Script::Error("policy.rollout: expected effect table");
                input->effects[effectCount++] = {RolloutIndex(L, -1, "victim", actorCount),
                    FieldInteger(L, -1, "loss256"), FieldInteger(L, -1, "healing_before_loss256", true)};
                lua_pop(L, 1);
            }
            lua_pop(L, 2); // effects, outcome
        }
        lua_pop(L, 1);
    }
    lua_pop(L, 1);
    Script::RawField(L, 1, "events");
    const int eventCount = DenseLength(L, -1, int(CombatRollout::MaxEvents));
    for (int i = 0; i < eventCount; ++i) {
        lua_rawgeti(L, -1, i + 1);
        if (lua_type(L, -1) != LUA_TTABLE) throw Script::Error("policy.rollout: expected event table");
        auto& event = input->events[i];
        event.frame = static_cast<uint32_t>(UnsignedField(L, -1, "frame", double(UINT32_MAX)));
        event.key = UnsignedField(L, -1, "key");
        event.source = RolloutIndex(L, -1, "source", actorCount, true);
        event.distributionIndex = RolloutIndex(L, -1, "distribution", distributionCount);
        Script::RawField(L, -1, "survives_source_death");
        if (lua_type(L, -1) != LUA_TBOOLEAN) throw Script::Error("policy.rollout: survives_source_death must be boolean");
        event.survivesSourceDeath = lua_toboolean(L, -1) != 0;
        lua_pop(L, 2);
    }
    lua_pop(L, 1);

    struct Output {
        int32_t life256[CombatRollout::MaxSamples][CombatRollout::MaxActors];
        uint32_t terminalFrame[CombatRollout::MaxSamples];
        CombatRollout::WorkCounts work;
    } output;
    { // No Lua calls while any native container owns memory.
        const std::vector<CombatRollout::Actor> actors(input->actors, input->actors + actorCount);
        const std::vector<CombatRollout::Event> events(input->events, input->events + eventCount);
        std::vector<CombatRollout::Distribution> bank(distributionCount);
        size_t meleeWork = 0, expandedOutcomes = 0, expandedEffects = 0;
        for (int i = 0; i < distributionCount; ++i) {
            const auto& row = input->distributions[i];
            auto& distribution = bank[i];
            if (row.physical) {
                meleeWork += MeleeWork(row.attack);
                if (meleeWork > MaxMeleeBuildWork) throw Script::Error("policy.rollout: physical bank work budget exceeded");
                DamageMitigation::Defense defense;
                defense.flatReduction = row.flatReduction;
                defense.resistance = row.resistance;
                const auto physical = MeleeDistribution::Physical(row.attack.minimum, row.attack.maximum,
                    row.attack.toHit, row.attack.block, row.attack.critical, defense, MaxMeleeBuildWork);
                if (physical.size() > CombatRollout::MaxOutcomes - expandedOutcomes ||
                    physical.size() > CombatRollout::MaxEffects - expandedEffects)
                    throw Script::Error("policy.rollout: expanded distribution bank exceeds limits");
                for (const auto& outcome : physical) {
                    const double loss = outcome.loss * 256;
                    if (!std::isfinite(loss) || loss != std::floor(loss) || loss < INT32_MIN || loss > INT32_MAX)
                        throw Script::Error("policy.rollout: physical loss exceeds native fixed range");
                    distribution.push_back({outcome.probability, {{row.victim, int32_t(loss), 0}}});
                }
                expandedOutcomes += physical.size();
                expandedEffects += physical.size();
            } else {
                if (row.count > CombatRollout::MaxOutcomes - expandedOutcomes)
                    throw Script::Error("policy.rollout: expanded distribution bank exceeds limits");
                for (uint32_t j = 0; j < row.count; ++j) {
                    const auto& outcome = input->outcomes[row.first + j];
                    if (outcome.count > CombatRollout::MaxEffects - expandedEffects)
                        throw Script::Error("policy.rollout: expanded distribution bank exceeds limits");
                    CombatRollout::Outcome converted{outcome.probability, {}};
                    converted.effects.reserve(outcome.count);
                    for (uint32_t k = 0; k < outcome.count; ++k) {
                        const auto& effect = input->effects[outcome.first + k];
                        converted.effects.push_back({effect.victim, effect.loss256, effect.healingBeforeLoss256});
                    }
                    distribution.push_back(std::move(converted));
                    expandedEffects += outcome.count;
                }
                expandedOutcomes += row.count;
            }
        }
        const auto result = CombatRollout::Simulate(actors, bank, events, player, horizon, seed, sampleCount);
        output.work = result.work;
        for (int i = 0; i < sampleCount; ++i) {
            std::copy(result.samples[i].life256.begin(), result.samples[i].life256.end(), output.life256[i]);
            output.terminalFrame[i] = result.samples[i].terminalFrame;
        }
    }
    lua_createtable(L, 0, 2);
    lua_createtable(L, sampleCount, 0);
    for (int i = 0; i < sampleCount; ++i) {
        lua_createtable(L, 0, 2);
        lua_createtable(L, actorCount, 0);
        for (int j = 0; j < actorCount; ++j) {
            lua_pushinteger(L, output.life256[i][j]);
            lua_rawseti(L, -2, j + 1);
        }
        lua_setfield(L, -2, "life256");
        Script::SetField(L, "terminal_frame", double(output.terminalFrame[i]));
        lua_rawseti(L, -2, i + 1);
    }
    lua_setfield(L, -2, "samples");
    lua_createtable(L, 0, 8);
    Script::SetField(L, "actors", double(output.work.actors));
    Script::SetField(L, "distributions", double(output.work.distributions));
    Script::SetField(L, "events", double(output.work.events));
    Script::SetField(L, "outcomes", double(output.work.outcomes));
    Script::SetField(L, "effects", double(output.work.effects));
    Script::SetField(L, "estimated_sample_work", double(output.work.estimatedSampleWork));
    Script::SetField(L, "event_visits", double(output.work.eventVisits));
    Script::SetField(L, "effect_applications", double(output.work.effectApplications));
    lua_setfield(L, -2, "work");
    return 1;
}

double MeleeAllowance(lua_State* L, int index) {
    return lua_isnoneornil(L, index) ? -1.0 : Number(L, index, 0, 16);
}

int MeleeBudgetExpired(lua_State* L) {
    lua_pushnil(L);
    lua_pushliteral(L, "budget");
    return 2;
}

int CompileMelee(lua_State* L) {
    WorkDeadline::WallBudget<> budget{std::chrono::steady_clock::now(), -1};
    ReserveMeleeStack(L);
    if (lua_type(L, 1) != LUA_TTABLE) throw Script::Error("policy.compile_melee: expected spec table");
    Script::RawField(L, 1, "max_ms");
    budget.maxMs = MeleeAllowance(L, -1);
    lua_pop(L, 1);
    const int32_t maximum = FieldInteger(L, 1, "max_life256");
    if (maximum < 256 || maximum >= 32768 * 256)
        throw Script::Error("policy.compile_melee: maximum life exceeds native packet limits");
    const double width = FieldNumber(L, 1, "bin_width", 0, std::numeric_limits<double>::max());
    const double scaledWidth = width * 256;
    if (!std::isfinite(scaledWidth) || scaledWidth < 1 ||
        scaledWidth > std::numeric_limits<int32_t>::max() || scaledWidth != std::floor(scaledWidth))
        throw Script::Error("policy.compile_melee: bin width must be a native power of two");
    const int32_t fixedWidth = static_cast<int32_t>(scaledWidth);
    if ((fixedWidth & (fixedWidth - 1)) != 0)
        throw Script::Error("policy.compile_melee: bin width must be a native power of two");
    const double states = 1 + std::ceil((maximum / 256.0 - 255 / 256.0) / width);
    if (states > MaxMeleeStates) throw Script::Error("policy.compile_melee: state budget exceeded");
    const int32_t flat = FieldInteger(L, 1, "flat_reduction", true);
    const int32_t resistance = FieldInteger(L, 1, "resistance", true);
    MeleeAttack attacks[MaxMeleeAttacks] = {};
    Script::RawField(L, 1, "attacks");
    const int count = DenseLength(L, -1, MaxMeleeAttacks);
    if (!count) throw Script::Error("policy.compile_melee: expected at least one attack");
    for (int i = 0; i < count; ++i) {
        lua_rawgeti(L, -1, i + 1);
        if (lua_type(L, -1) != LUA_TTABLE) throw Script::Error("policy.compile_melee: expected attack table");
        attacks[i].minimum = FieldInteger(L, -1, "min");
        attacks[i].maximum = FieldInteger(L, -1, "max");
        attacks[i].toHit = FieldNumber(L, -1, "to_hit", 0, 1);
        attacks[i].block = FieldNumber(L, -1, "block", 0, 1);
        attacks[i].critical = FieldNumber(L, -1, "critical", 0, 1);
        lua_pop(L, 1);
    }
    lua_pop(L, 1);
    size_t work = 0;
    for (int i = 0; i < count; ++i) {
        work += MeleeWork(attacks[i]);
        if (work > MaxMeleeBuildWork)
            throw Script::Error("policy.compile_melee: outcome work budget exceeded");
    }

    void* memory = lua_newuserdata(L, sizeof(CompiledMelee));
    auto* compiled = new (memory) CompiledMelee{reinterpret_cast<uintptr_t>(memory), nullptr, count};
    PushRegistryMetatable(L, MeleeMetatable);
    if (!HasMeleeCollector(L)) throw Script::Error("policy.compile_melee: model collector is unavailable");
    lua_setmetatable(L, -2);
    // Recheck after Lua operations that may collect or tamper with the registry.
    if (FindMelee(L, lua_gettop(L)) != compiled)
        throw Script::Error("policy.compile_melee: model finalized during construction");
    DamageMitigation::Defense defense;
    defense.flatReduction = flat;
    defense.resistance = resistance;
    const auto deadline = budget.Native();
    try {
        if (deadline.expired) {
            for (int i = 0; i < count; ++i) {
                const auto& attack = attacks[i];
                MeleeDistribution::ValidatePhysical(attack.minimum, attack.maximum, attack.toHit,
                    attack.block, attack.critical, defense, MaxMeleeBuildWork);
            }
            deadline.Check();
        }
        std::unique_ptr<DamageDistribution::ReportedLifeModel> model;
        { // All bank ownership unwinds before entering Lua again.
            std::vector<std::vector<DamageDistribution::LifeOutcome>> bank;
            bank.reserve(count);
            for (int i = 0; i < count; ++i) {
                const auto& attack = attacks[i];
                bank.push_back(MeleeDistribution::Physical(attack.minimum, attack.maximum,
                    attack.toHit, attack.block, attack.critical, defense, MaxMeleeBuildWork, deadline));
            }
            model = std::make_unique<DamageDistribution::ReportedLifeModel>(bank, maximum, width,
                MaxMeleeStates, deadline);
        }
        deadline.Check();
        compiled->model = model.release();
    } catch (const WorkDeadline::Exhausted&) {}
    if (!compiled->model) return MeleeBudgetExpired(L);
    return 1;
}

template<bool Exact>
int MeleeRisk(lua_State* L) {
    WorkDeadline::WallBudget<> budget{
        Exact ? std::chrono::steady_clock::now() : std::chrono::steady_clock::time_point{}, -1};
    ReserveMeleeStack(L);
    const int attacks = RequireMelee(L)->attacks;
    const int32_t initial = Exact ? Integer(L, 2, 256, 32768 * 256 - 1) : Integer(L, 2, 1, 32767);
    DamageDistribution::ReportedLifeEvent schedule[MaxMeleeEvents] = {};
    const int count = DenseLength(L, 3, MaxMeleeEvents);
    double previousTime = 0;
    for (int i = 0; i < count; ++i) {
        lua_rawgeti(L, 3, i + 1);
        if (lua_type(L, -1) != LUA_TTABLE) throw Script::Error("policy.melee_risk: expected event table");
        schedule[i].seconds = FieldNumber(L, -1, "seconds", 0, std::numeric_limits<double>::max());
        Script::RawField(L, -1, "attack");
        schedule[i].distributionIndex = static_cast<size_t>(Integer(L, -1, 1, attacks) - 1);
        lua_pop(L, 2);
        if (schedule[i].seconds < previousTime) throw Script::Error("policy.melee_risk: event times must be ordered");
        previousTime = schedule[i].seconds;
    }
    if constexpr (Exact) budget.maxMs = MeleeAllowance(L, 4);
    const auto* model = RequireMelee(L)->model;
    const auto deadline = budget.Native();
    double result[4] = {};
    bool expired = false;
    try {
        {
            const std::vector<DamageDistribution::ReportedLifeEvent> events(schedule, schedule + count);
            const auto risk = Exact ? model->EvaluateExact(events, initial, deadline) : model->Evaluate(events, initial);
            if (!risk.death.empty()) {
                result[0] = risk.death.back().lower;
                result[1] = risk.death.back().upper;
            }
            result[2] = risk.expectedRemainingLifeLower;
            result[3] = risk.expectedRemainingLifeUpper;
        }
        if constexpr (Exact) deadline.Check();
    } catch (const WorkDeadline::Exhausted&) {
        expired = true;
    }
    if (expired) return MeleeBudgetExpired(L);
    for (double value : result) lua_pushnumber(L, value);
    return 4;
}

// Reads a dense array of 1..maximum numbers and returns its length.
size_t ReadNumbers(lua_State* L, int index, double* values, size_t maximum, double minimum, double limit) {
    const int count = DenseLength(L, index, int(maximum));
    if (index < 0) index = lua_gettop(L) + index + 1;
    for (int i = 0; i < count; ++i) {
        lua_rawgeti(L, index, i + 1);
        values[i] = Number(L, -1, minimum, limit);
        lua_pop(L, 1);
    }
    return size_t(count);
}

// The shape comes from the tensors: hidden = #b1 = #w2, inputs = #w1 / hidden.
int Compile(lua_State* L) {
    if (lua_type(L, 1) != LUA_TTABLE) throw Script::Error("policy.compile: expected weights table");
    // Build in place; the metatable that makes it a model is attached last.
    void* memory = lua_newuserdata(L, sizeof(CompiledModel));
    CompiledModel* compiled = new (memory) CompiledModel{};
    NeuralPolicy::Model& model = compiled->model;
    const double limit = NeuralPolicy::MaxWeight;
    Script::RawField(L, 1, "b1");
    model.hidden = ReadNumbers(L, -1, model.b1.data(), NeuralPolicy::MaxHidden, -limit, limit);
    lua_pop(L, 1);
    if (!model.hidden) throw Script::Error("policy.compile: b1 is empty");
    Script::RawField(L, 1, "w2");
    if (ReadNumbers(L, -1, model.w2.data(), NeuralPolicy::MaxHidden, -limit, limit) != model.hidden)
        throw Script::Error("policy.compile: w2 must have one weight per hidden unit");
    lua_pop(L, 1);
    Script::RawField(L, 1, "w1");
    const size_t weights = ReadNumbers(L, -1, model.w1.data(), model.w1.size(), -limit, limit);
    lua_pop(L, 1);
    model.inputs = weights / model.hidden;
    if (!weights || weights % model.hidden || model.inputs > NeuralPolicy::MaxInputs)
        throw Script::Error("policy.compile: w1 must hold hidden x inputs weights");
    Script::RawField(L, 1, "b2");
    model.b2 = Number(L, -1, -limit, limit);
    lua_pop(L, 1);
    // An artifact that names its inputs must name exactly as many as it has.
    Script::RawField(L, 1, "features");
    if (!lua_isnil(L, -1) && size_t(DenseLength(L, -1, int(NeuralPolicy::MaxInputs))) != model.inputs)
        throw Script::Error("policy.compile: features must name every input");
    lua_pop(L, 1);
    compiled->identity = reinterpret_cast<uintptr_t>(memory);
    PushRegistryMetatable(L, ModelMetatable);
    lua_setmetatable(L, -2);
    lua_pushinteger(L, lua_Integer(model.inputs));
    lua_pushinteger(L, lua_Integer(model.hidden));
    return 3;
}

const NeuralPolicy::Model& RequireModel(lua_State* L) {
    if (lua_type(L, 1) != LUA_TUSERDATA || lua_objlen(L, 1) != sizeof(CompiledModel))
        throw Script::Error("policy.rank: expected compiled model");
    if (!lua_getmetatable(L, 1)) throw Script::Error("policy.rank: expected compiled model");
    luaL_getmetatable(L, ModelMetatable);
    const bool matches = lua_rawequal(L, -1, -2) != 0;
    lua_pop(L, 2);
    void* memory = lua_touserdata(L, 1);
    uintptr_t identity = 0;
    std::memcpy(&identity, memory, sizeof(identity));
    if (!matches || identity != reinterpret_cast<uintptr_t>(memory))
        throw Script::Error("policy.rank: invalid compiled model");
    return static_cast<const CompiledModel*>(memory)->model;
}

int Rank(lua_State* L) {
    const NeuralPolicy::Model& model = RequireModel(L);
    const int count = DenseLength(L, 2, int(NeuralPolicy::MaxCandidates));
    if (!count) throw Script::Error("policy.rank: expected at least one candidate");
    std::array<double, NeuralPolicy::MaxCandidates> scores = {};
    int best = 0;
    for (int i = 0; i < count; ++i) {
        NeuralPolicy::Features features = {};
        lua_rawgeti(L, 2, i + 1);
        if (ReadNumbers(L, -1, features.data(), features.size(), 0.0, 1.0) != model.inputs)
            throw Script::Error("policy.rank: each candidate needs one value per model input");
        lua_pop(L, 1);
        scores[i] = NeuralPolicy::Evaluate(model, features.data());
        if (scores[i] > scores[best]) best = i;
    }
    lua_pushinteger(L, best + 1);
    lua_createtable(L, count, 0);
    for (int i = 0; i < count; ++i) {
        lua_pushnumber(L, scores[i]);
        lua_rawseti(L, -2, i + 1);
    }
    return 2;
}

const bool registered = (Script::RegisterModule(Script::InGame, [](lua_State* L) {
    luaL_newmetatable(L, ModelMetatable);
    lua_pushliteral(L, "immutable policy model");
    lua_setfield(L, -2, "__metatable");
    lua_pop(L, 1);
    luaL_newmetatable(L, MeleeMetatable);
    lua_pushliteral(L, "immutable physical melee model");
    lua_setfield(L, -2, "__metatable");
    lua_pushcfunction(L, CollectMelee);
    lua_setfield(L, -2, "__gc");
    lua_pop(L, 1);
    static const luaL_Reg functions[] = {
        { "compile", Script::Bind<Compile> },
        { "rank", Script::Bind<Rank> },
        { "compile_melee", Script::Bind<CompileMelee> },
        { "melee_risk", Script::Bind<MeleeRisk<false>> },
        { "melee_risk_exact", Script::Bind<MeleeRisk<true>> },
        { "melee_steps", Script::Bind<MeleeSteps<false>> },
        { "melee_leg", Script::Bind<MeleeSteps<true>> },
        { "bolt_contacts", Script::Bind<BoltVolley<false>> },
        { "bolt_aim", Script::Bind<BoltVolley<true>> },
        { "bolt_aim_cells", Script::Bind<BoltVolley<true, true>> },
        { "bolt_intercept", Script::Bind<BoltVolley<true, true, true>> },
        { "bolt_positions", Script::Bind<BoltPositions> },
        { "rollout", Script::Bind<Rollout> },
        { nullptr, nullptr },
    };
    lua_newtable(L);
    luaL_setfuncs(L, functions, 0);
    lua_setglobal(L, "policy");
}), true);

}
