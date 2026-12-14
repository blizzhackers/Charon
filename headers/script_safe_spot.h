#pragma once

#include "headers/pathfinding.h"
#include "headers/script_host.h"
#include <climits>
#include <cmath>
#include <type_traits>

namespace ScriptMap {

inline double RawNumber(lua_State* L, int index, const char* key, double fallback, bool strict = false) {
    Script::RawField(L, index, key);
    if (strict && !lua_isnil(L,-1) && lua_type(L,-1) != LUA_TNUMBER)
        throw Script::Error(std::string(key) + " must be a number");
    const double value = lua_isnumber(L, -1) ? lua_tonumber(L, -1) : fallback;
    lua_pop(L, 1);
    return value;
}

inline bool SafeSpotWorldNumber(double n) { return std::isfinite(n) && std::abs(n) <= 65535; }

inline size_t SafeSpotArrayCount(lua_State* L, int index, size_t limit, bool strict) {
    const size_t length = lua_objlen(L,index);
    if (!strict || length > limit) return length;
    const int table = index < 0 ? lua_gettop(L) + index + 1 : index;
    size_t count = 0;
    lua_pushnil(L);
    while (lua_next(L,table)) {
        const int key = Script::ArgInt(L,-2);
        if (key < 1 || size_t(key) > length || ++count > length)
            throw Script::Error("safe spot array must be dense");
        lua_pop(L,1);
    }
    if (count != length) throw Script::Error("safe spot array must be dense");
    return length;
}

template<class Add>
void ReadGroundHazards(lua_State* L, int index, const Add& add, bool strict = false) {
    if (lua_type(L, index) != LUA_TTABLE) throw Script::Error("hazards must be a table");
    const size_t count = SafeSpotArrayCount(L,index,128,strict);
    if (count > 128) throw Script::Error("at most 128 ground hazards are supported");
    for (size_t i = 1; i <= count; ++i) {
        lua_rawgeti(L, index, (int)i);
        if (lua_type(L, -1) != LUA_TTABLE) throw Script::Error("ground hazard must be a table");
        const double x = RawNumber(L,-1,"x",NAN,strict), y = RawNumber(L,-1,"y",NAN,strict);
        const double size = RawNumber(L,-1,"size",NAN,strict);
        if (!SafeSpotWorldNumber(x) || !SafeSpotWorldNumber(y))
            throw Script::Error("ground hazard coordinates must be finite world coordinates");
        if (!std::isfinite(size) || size < 1 || size > 3 || size != std::floor(size))
            throw Script::Error("ground hazard size must be 1, 2 or 3");
        const double rate = RawNumber(L,-1,"rate",0,strict);
        if (!std::isfinite(rate) || rate < 0) throw Script::Error("ground hazard rate must be finite and not negative");
        add(Pathing::GroundHazard{x,y,(int)size,rate});
        lua_pop(L, 1);
    }
}

constexpr int MaxSafeSpotRadius = 64, MaxSafeSpotSide = 2*MaxSafeSpotRadius+1;
constexpr size_t MaxMissileLanes = 64;
static_assert(MaxSafeSpotSide*MaxSafeSpotSide <= UINT16_MAX+1);

inline size_t ReadMissileLanes(lua_State* L, int index, Pathing::Missile (&lanes)[MaxMissileLanes],
    bool strict = false, double* releases = nullptr, bool* aimAtRelease = nullptr) {
    if (lua_type(L,index) != LUA_TTABLE) throw Script::Error("missiles must be a table");
    const size_t count = SafeSpotArrayCount(L,index,MaxMissileLanes,strict);
    if (count > MaxMissileLanes) throw Script::Error("at most 64 missile lanes are supported");
    for (size_t i = 0; i < count; ++i) {
        lua_rawgeti(L,index,int(i+1));
        if (lua_type(L,-1) != LUA_TTABLE) throw Script::Error("missile lane must be a table");
        Pathing::Missile missile = { RawNumber(L,-1,"x",NAN,strict), RawNumber(L,-1,"y",NAN,strict),
            RawNumber(L,-1,"to_x",NAN,strict), RawNumber(L,-1,"to_y",NAN,strict) };
        missile.hit = RawNumber(L,-1,"share",missile.hit,strict);
        if (!std::isfinite(missile.hit) || missile.hit < 0 || missile.hit > 1)
            throw Script::Error("missile share must be 0..1");
        if (!SafeSpotWorldNumber(missile.x) || !SafeSpotWorldNumber(missile.y) ||
            !SafeSpotWorldNumber(missile.toX) || !SafeSpotWorldNumber(missile.toY))
            throw Script::Error("missile coordinates must be finite world coordinates");
        if (releases) {
            releases[i] = RawNumber(L,-1,"release_fraction",0,true);
            if (!(releases[i] >= 0 && releases[i] < 1))
                throw Script::Error("missile release_fraction must be in [0,1)");
        }
        if (aimAtRelease) {
            Script::RawField(L,-1,"aim_at_release");
            if (!lua_isnil(L,-1) && !lua_isboolean(L,-1))
                throw Script::Error("missile aim_at_release must be a boolean");
            aimAtRelease[i] = lua_toboolean(L,-1) != 0;
            lua_pop(L,1);
        }
        lanes[i] = missile;
        lua_pop(L,1);
    }
    return count;
}

inline int MissileLeg(lua_State* L, Pathing::MissileWeight weight) {
    const double x = Script::ArgNumber(L,2), y = Script::ArgNumber(L,3);
    if (!SafeSpotWorldNumber(x) || !SafeSpotWorldNumber(y))
        throw Script::Error("missile exposure point must have finite world coordinates");
    Pathing::Missile lanes[MaxMissileLanes];
    const size_t count = ReadMissileLanes(L,1,lanes);
    double tx = x, ty = y, travel = 0;
    if (lua_gettop(L) > 3) {
        tx = Script::ArgNumber(L,4);
        ty = Script::ArgNumber(L,5);
        travel = Script::ArgNumber(L,6);
        if (!SafeSpotWorldNumber(tx) || !SafeSpotWorldNumber(ty) || !std::isfinite(travel)
            || travel < 0 || travel > 65535)
            throw Script::Error("missile exposure leg requires world coordinates and travel in 0..65535");
    }
    const double danger = Pathing::MissileDangerOnLeg(lanes,count,x,y,tx,ty,travel,weight);
    lua_pushnumber(L,danger);
    return 1;
}

inline int MapMissileExposure(lua_State* L) {
    return MissileLeg(L,Pathing::MissileWeight::Raw);
}

inline int MapMissileLoss(lua_State* L) {
    return MissileLeg(L,Pathing::MissileWeight::LifeShare);
}

// Compare bounded alternatives against one set of flights, without
// re-reading the missile list at every candidate endpoint.
inline int MapMissileLosses(lua_State* L) {
    const double x = Script::ArgNumber(L,2), y = Script::ArgNumber(L,3), travel = Script::ArgNumber(L,4);
    if (!SafeSpotWorldNumber(x) || !SafeSpotWorldNumber(y) || !(travel >= 0 && travel <= 65535))
        throw Script::Error("missile losses require world coordinates and travel in 0..65535");
    Pathing::Missile lanes[MaxMissileLanes];
    double releases[MaxMissileLanes];
    bool aimAtRelease[MaxMissileLanes];
    const size_t count = ReadMissileLanes(L,1,lanes,true,releases,aimAtRelease);
    if (lua_type(L,5) != LUA_TTABLE) throw Script::Error("missile endpoints must be an array");
    constexpr size_t limit = 64;
    const size_t n = SafeSpotArrayCount(L,5,limit,true);
    if (n > limit) throw Script::Error("at most 64 missile endpoints are supported");
    double losses[limit];
    for (size_t i = 0; i < n; ++i) {
        lua_rawgeti(L,5,int(i+1));
        if (lua_type(L,-1) != LUA_TTABLE) throw Script::Error("missile endpoint must be a table");
        const double tx = RawNumber(L,-1,"x",NAN,true), ty = RawNumber(L,-1,"y",NAN,true);
        lua_pop(L,1);
        if (!SafeSpotWorldNumber(tx) || !SafeSpotWorldNumber(ty))
            throw Script::Error("missile endpoint must have finite world coordinates");
        losses[i] = Pathing::MissileDangerOnLeg(lanes,count,x,y,tx,ty,travel,
            Pathing::MissileWeight::LifeShare,releases,aimAtRelease);
    }
    lua_createtable(L,int(n),0);
    for (size_t i = 0; i < n; ++i) {
        lua_pushnumber(L,losses[i]);
        lua_rawseti(L,-2,int(i+1));
    }
    return 1;
}

// Argument parsing and result allocation can run Lua finalizers. Only scalar
// values and bounded arrays live across those operations.
struct SafeSpotInput : Pathing::SafeSpotSettings {
    bool coordinateFootprint = false;
    Pathing::Threat threats[256];
    Pathing::Missile missiles[MaxMissileLanes];
    Pathing::GroundHazard hazards[128];
    Pathing::Target targets[64];
    size_t threatCount = 0, missileCount = 0, hazardCount = 0, targetCount = 0;
};

struct FrozenSafeSpot {
    Pathing::SafeSpotValues spot;
    bool risk;
    Pathing::Point origin;
    int side;
    size_t count;
    // All path cells belong to the scoring window, whose largest index fits a WORD.
    uint16_t path[MaxSafeSpotSide*MaxSafeSpotSide];
};

static_assert(std::is_trivially_copyable_v<SafeSpotInput> && std::is_trivially_copyable_v<FrozenSafeSpot>);

inline Pathing::SafeSpotOptions MakeSafeSpotOptions(const SafeSpotInput& input) {
    Pathing::SafeSpotOptions options;
    static_cast<Pathing::SafeSpotSettings&>(options) = input;
    options.coordinateFootprint = input.coordinateFootprint;
    options.missiles.assign(input.missiles,input.missiles+input.missileCount);
    options.hazards.assign(input.hazards,input.hazards+input.hazardCount);
    options.targets.assign(input.targets,input.targets+input.targetCount);
    return options;
}

inline std::vector<Pathing::Threat> MakeSafeSpotThreats(const SafeSpotInput& input) {
    return {input.threats,input.threats+input.threatCount};
}

inline SafeSpotInput ReadSafeSpotInput(lua_State* L, bool deferred = false) {
    if (lua_type(L, 1) != LUA_TTABLE) throw Script::Error("bad argument #1 (table expected)");
    const auto number = [L,deferred](int index, const char* key, double fallback) {
        return RawNumber(L,index,key,fallback,deferred);
    };
    const auto integer = [&number](const char* key, int fallback) {
        const double n = std::trunc(number(1,key,fallback));
        if (!(n >= INT_MIN && n <= INT_MAX)) throw Script::Error(std::string(key) + " is outside integer bounds");
        return int(n);
    };
    const auto table = [L,deferred](const char* key) {
        Script::RawField(L,1,key);
        const bool present = lua_type(L,-1) == LUA_TTABLE;
        if (deferred && !present && !lua_isnil(L,-1)) throw Script::Error(std::string(key) + " must be a table");
        return present;
    };
    SafeSpotInput options;
    options.radius = integer("radius",options.radius);
    options.occupied = number(1, "occupied", options.occupied);
    options.reach = number(1, "reach", options.reach);
    options.range = number(1, "range", options.range);
    options.rangeWeight = number(1, "range_weight", options.rangeWeight);
    options.lead = number(1, "lead", options.lead);
    options.clearance = integer("clearance",options.clearance);
    if (options.clearance == INT_MAX || (deferred && options.clearance > 254))
        throw Script::Error("safe spot clearance exceeds its supported range");
    Script::RawField(L, 1, "risk");
    if (deferred && !lua_isnil(L,-1) && lua_type(L,-1) != LUA_TBOOLEAN) throw Script::Error("risk must be a boolean");
    options.risk = lua_toboolean(L, -1) != 0;
    lua_pop(L, 1);
    Script::RawField(L,1,"coordinate_footprint");
    if (!lua_isnil(L,-1) && lua_type(L,-1) != LUA_TBOOLEAN)
        throw Script::Error("coordinate_footprint must be a boolean");
    options.coordinateFootprint = lua_toboolean(L,-1) != 0;
    lua_pop(L,1);
    options.pace = number(1, "pace", options.pace);
    options.horizon = number(1, "horizon", options.horizon);
    options.lifeWeight = number(1, "life_weight", options.lifeWeight);
    if (!std::isfinite(options.pace) || options.pace < 1 || options.pace > 100) throw Script::Error("pace must be 1..100");
    if (!std::isfinite(options.horizon) || options.horizon < 0 || options.horizon > 60) throw Script::Error("horizon must be 0..60");
    if (!std::isfinite(options.lifeWeight) || options.lifeWeight < 0 || options.lifeWeight > 1000)
        throw Script::Error("life_weight must be 0..1000");
    // (Up to 64: a window of twenty-four tiles and more, which is every monster the client holds.)
    if (options.radius < 2 || options.radius > MaxSafeSpotRadius) throw Script::Error("radius must be 2..64");
    if (!std::isfinite(options.rangeWeight) || options.rangeWeight < 0 || options.rangeWeight > 4)
        throw Script::Error("range_weight must be finite and 0..4");
    Script::RawField(L, 1, "heading");
    const bool hasHeading = !lua_isnil(L,-1);
    if (hasHeading) {
        if (lua_type(L, -1) != LUA_TTABLE) throw Script::Error("heading must be a table with finite numeric x and y");
        auto component = [&](const char* key) {
            Script::RawField(L, -1, key);
            if (lua_type(L, -1) != LUA_TNUMBER || !std::isfinite(lua_tonumber(L, -1)))
                throw Script::Error("heading must be a table with finite numeric x and y");
            const double value = lua_tonumber(L, -1);
            lua_pop(L, 1);
            return value;
        };
        options.headingX = component("x");
        options.headingY = component("y");
    }
    lua_pop(L, 1);
    Script::RawField(L,1,"progress_goal");
    if (!lua_isnil(L,-1)) {
        if (hasHeading) throw Script::Error("heading and progress_goal are mutually exclusive");
        if (lua_type(L,-1) != LUA_TTABLE) throw Script::Error("progress_goal must be a table with finite world coordinates");
        options.progressGoalX = RawNumber(L,-1,"x",NAN,true);
        options.progressGoalY = RawNumber(L,-1,"y",NAN,true);
        if (!SafeSpotWorldNumber(options.progressGoalX) || !SafeSpotWorldNumber(options.progressGoalY))
            throw Script::Error("progress_goal must contain finite world coordinates");
        options.hasProgressGoal = true;
    }
    lua_pop(L,1);
    options.headingWeight = number(1, "heading_weight", options.headingWeight);
    if (!std::isfinite(options.headingWeight) || options.headingWeight < 0 || options.headingWeight > 1)
        throw Script::Error("heading_weight must be finite and 0..1");
    if (table("target")) {
        options.hasTarget = true;
        options.targetX = number(-1, "x", 0);
        options.targetY = number(-1, "y", 0);
        if (deferred && (!SafeSpotWorldNumber(options.targetX) || !SafeSpotWorldNumber(options.targetY)))
            throw Script::Error("safe spot target must have finite world coordinates");
    }
    lua_pop(L, 1);
    if (table("threats")) {
        const size_t count = SafeSpotArrayCount(L,-1,256,deferred);
        if (deferred && count > 256) throw Script::Error("at most 256 threats are supported");
        for (size_t i = 1; i <= count && i <= 256; ++i) {
            lua_rawgeti(L,-1,int(i));
            if (lua_type(L, -1) == LUA_TTABLE) {
                Pathing::Threat threat = { number(-1, "x", 0), number(-1, "y", 0), number(-1, "weight", 1) };
                if (deferred && (!SafeSpotWorldNumber(threat.x) || !SafeSpotWorldNumber(threat.y) ||
                    !std::isfinite(threat.weight) || threat.weight < 0))
                    throw Script::Error("threat needs finite world coordinates and a nonnegative finite weight");
                threat.rate = number(-1, "rate", threat.rate);
                threat.full = number(-1, "full", threat.full);
                threat.reach = number(-1, "reach", threat.reach);
                if (!std::isfinite(threat.rate) || threat.rate < 0 || !std::isfinite(threat.full) || threat.full < 0
                    || !std::isfinite(threat.reach) || threat.reach < threat.full || threat.reach > 100)
                    throw Script::Error("threat rate, full and reach must be finite, with reach from full to 100");
                options.threats[options.threatCount++] = threat;
            } else if (deferred) throw Script::Error("threat must be a table");
            lua_pop(L, 1);
        }
    }
    lua_pop(L, 1);
    if (table("missiles")) options.missileCount = ReadMissileLanes(L,-1,options.missiles,deferred);
    lua_pop(L, 1);
    Script::RawField(L, 1, "hazards");
    if (!lua_isnil(L, -1)) ReadGroundHazards(L,-1,[&](const auto& hazard) {
        options.hazards[options.hazardCount++] = hazard;
    },deferred);
    lua_pop(L, 1);
    // The trade: what she fights, one cast of her spell, and what she may spend.
    if (table("volley")) {
        Pathing::Volley& volley = options.volley;
        volley.damage = number(-1, "damage", volley.damage);
        volley.seconds = number(-1, "seconds", volley.seconds);
        volley.range = number(-1, "range", volley.range);
        volley.spread = number(-1, "spread", volley.spread);
        volley.close = number(-1, "near", volley.close);
        volley.from = number(-1, "from", volley.from);
        volley.fall = number(-1, "fall", volley.fall);
        volley.least = number(-1, "least", volley.least);
        volley.packShare = number(-1, "pack_share", volley.packShare);
        volley.packReach = number(-1, "pack_reach", volley.packReach);
        volley.fanCos = number(-1, "fan_cos", volley.fanCos);
        for (double value : { volley.damage, volley.seconds, volley.range, volley.spread, volley.close, volley.from,
            volley.fall, volley.least, volley.packShare, volley.packReach }) {
            if (!std::isfinite(value) || value < 0 || value > 1e6) throw Script::Error("volley figures must be finite and not negative");
        }
        if (!std::isfinite(volley.fanCos) || volley.fanCos < -1 || volley.fanCos > 1) throw Script::Error("fan_cos must be -1..1");
    }
    lua_pop(L, 1);
    if (table("targets")) {
        const size_t count = SafeSpotArrayCount(L,-1,64,deferred);
        if (count > 64) throw Script::Error("at most 64 targets are supported");
        for (size_t i = 1; i <= count; ++i) {
            lua_rawgeti(L,-1,int(i));
            if (lua_type(L, -1) != LUA_TTABLE) throw Script::Error("target must be a table");
            const Pathing::Target target = { number(-1, "x", NAN), number(-1, "y", NAN), number(-1, "life", 0) };
            if (!std::isfinite(target.x) || !std::isfinite(target.y) || std::abs(target.x) > 65535 || std::abs(target.y) > 65535
                || !std::isfinite(target.life) || target.life < 0)
                throw Script::Error("target needs finite world coordinates and a life that is not negative");
            options.targets[options.targetCount++] = target;
            lua_pop(L, 1);
        }
    }
    lua_pop(L, 1);
    if (options.hasProgressGoal && options.risk && options.volley.damage > 0 && options.targetCount)
        throw Script::Error("progress_goal is unavailable with active volley scoring");
    options.life = number(1, "life", options.life);
    options.casts = number(1, "casts", options.casts);
    options.safety = number(1, "safety", options.safety);
    options.band = number(1, "band", options.band);
    options.stride = integer("stride",options.stride);
    if (!std::isfinite(options.life) || options.life < 0 || !std::isfinite(options.casts) || options.casts < 0
        || !std::isfinite(options.safety) || options.safety < 0 || options.safety > 100
        || !std::isfinite(options.band) || options.band < 0 || options.band > 1 || options.stride < 1 || options.stride > 8)
        throw Script::Error("life, casts and safety must not be negative, band 0..1 and stride 1..8");
    if (deferred) {
        for (double n : {options.occupied,options.reach,options.lead,options.range})
            if (!SafeSpotWorldNumber(n)) throw Script::Error("safe spot distances must be finite world values");
        if (options.risk && options.volley.damage > 0 && options.targetCount)
            throw Script::Error("active volleys require map.safe_spot");
    }
    return options;
}

struct SafeLegInput {
    Pathing::Point cells[Pathing::MaxSafeLegCells];
    size_t count;
};

inline SafeLegInput ReadSafeLegPath(lua_State* L) {
    if (lua_type(L,2) != LUA_TTABLE) throw Script::Error("safe leg path must be a dense array");
    SafeLegInput path{};
    path.count = SafeSpotArrayCount(L,2,Pathing::MaxSafeLegCells,true);
    if (!path.count || path.count > Pathing::MaxSafeLegCells) throw Script::Error("safe leg path must contain 1..4 cells");
    for (size_t i = 0; i < path.count; ++i) {
        lua_rawgeti(L,2,int(i+1));
        if (lua_type(L,-1) != LUA_TTABLE) throw Script::Error("safe leg cell must be a table");
        Script::RawField(L,-1,"x");
        const int x = Script::ArgInt(L,-1);
        lua_pop(L,1);
        Script::RawField(L,-1,"y");
        const int y = Script::ArgInt(L,-1);
        lua_pop(L,2);
        if (!SafeSpotWorldNumber(x) || !SafeSpotWorldNumber(y))
            throw Script::Error("safe leg cell must have finite world coordinates");
        path.cells[i] = {x,y};
    }
    return path;
}

inline void FreezeSafeSpot(const Pathing::SafeSpot& spot, Pathing::Point center, int radius, bool risk,
    FrozenSafeSpot& output) {
    output.risk = risk;
    output.spot = spot;
    output.origin = {center.x-radius,center.y-radius};
    output.side = 2*radius+1;
    output.count = spot.path.size();
    if (output.count > size_t(output.side)*output.side) throw Script::Error("safe spot path exceeds its window");
    for (size_t i = 0; i < output.count; ++i) {
        const auto& cell = spot.path[i];
        output.path[i] = uint16_t((cell.y-output.origin.y)*output.side + cell.x-output.origin.x);
    }
}

inline int PushSafeSpot(lua_State* L, const FrozenSafeSpot& result, bool sectors = true) {
    const auto& spot = result.spot;
    lua_createtable(L, 0, 7);
    Script::SetField(L, "found", spot.found);
    Script::SetField(L, "danger_here", spot.dangerHere);
    Script::SetField(L, "missile_here", spot.missileHere);
    Script::SetField(L, "hazard_here", spot.hazardHere);
    if (sectors) Script::SetField(L, "open_sectors", spot.openSectors);
    if (result.risk) {
        Script::SetField(L, "risk_here", spot.riskHere);
        Script::SetField(L, "risk_there", spot.riskThere);
        Script::SetField(L, "loss_there", spot.lossThere);
    }
    if (spot.traded) {
        Script::SetField(L, "traded", true);
        Script::SetField(L, "won", spot.won);
        Script::SetField(L, "dealt_here", spot.dealtHere);
        Script::SetField(L, "dealt_there", spot.dealtThere);
        Script::SetField(L, "cost_here", spot.costHere);
        Script::SetField(L, "cost_there", spot.costThere);
        Script::SetField(L, "trade_here", spot.tradeHere);
        Script::SetField(L, "trade_there", spot.tradeThere);
    }
    if (spot.found) {
        Script::SetField(L, "x", spot.spot.x);
        Script::SetField(L, "y", spot.spot.y);
        Script::SetField(L, "danger_there", spot.dangerThere);
        Script::SetField(L, "missile_there", spot.missileThere);
        Script::SetField(L, "hazard_there", spot.hazardThere);
    }
    lua_createtable(L, (int)result.count, 0);
    for (size_t i = 1; i < result.count; ++i) {
        const int cell = result.path[i];
        lua_createtable(L, 0, 2);
        Script::SetField(L, "x", result.origin.x + cell % result.side);
        Script::SetField(L, "y", result.origin.y + cell / result.side);
        lua_rawseti(L, -2, (int)i);
    }
    lua_setfield(L, -2, "path");
    return 1;
}

} // namespace ScriptMap
