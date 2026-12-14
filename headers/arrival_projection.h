// Shared field:project rooted parser, native conversion and frozen serializer.
#pragma once
#include "combat_projection.h"
#include "script_host.h"
#include <cmath>
#include <limits>
#include <new>
#include <type_traits>
#include <utility>

namespace ScriptMap {
// Rooted trivial scratch only: Lua parsing/allocation may longjmp or run a
// finalizer which closes the field. Acquire the native snapshot only afterwards.
struct ProjectionPoint { double x, y; };
struct ProjectionCandidateInput {
    uint64_t key;
    uint32_t commitFrames;
    int pointCount;
    bool suppliedPoses;
    ProjectionPoint points[CombatProjection::MaxPathPoints];
};
struct ProjectionAttackInput {
    uint64_t key;
    uint32_t frame;
    ProjectionPoint source;
    int size, range;
    int sourcePointCount;
    ProjectionPoint sourcePoints[CombatProjection::MaxPathPoints];
    double sourcePace;
    uint32_t sourceCommitFrames;
};
struct ProjectionMissileInput {
    uint64_t key;
    int poseCount;
    struct Pose {
        ProjectionPoint center;
        int crossedCount; // -1 means the caller supplied no crossing evidence.
        struct Cell { uint16_t x, y; } crossed[CombatProjection::MaxMissileCrossedCells];
    } poses[CombatProjection::MaxMissileFrames];
};
struct ProjectionInput {
    ProjectionPoint start;
    int size, candidateCount, attackCount;
    double pace;
    double maxMs; // -1 when omitted
    uint32_t horizon;
    int missileCount;
    bool hasCrossedCells;
    const ProjectionMissileInput* missiles; // Optional Lua-rooted scratch.
    ProjectionCandidateInput candidates[CombatProjection::MaxCandidates];
    ProjectionAttackInput attacks[CombatProjection::MaxAttacks];
};
static_assert(std::is_trivial<ProjectionInput>::value, "Projection inputs must own no resources");

template<class Clock = std::chrono::steady_clock>
using ProjectionWallBudget = WorkDeadline::WallBudget<Clock>;

inline double ProjectionNumber(lua_State* L, int table, const char* key, double minimum, double maximum, bool optional = false) {
    Script::RawField(L,table,key);
    if (optional && lua_isnil(L,-1)) { lua_pop(L,1); return 0; }
    if (lua_type(L,-1) != LUA_TNUMBER) throw Script::Error(std::string("projection ")+key+" must be a number");
    const double value = lua_tonumber(L,-1);
    lua_pop(L,1);
    if (!std::isfinite(value) || value < minimum || value > maximum)
        throw Script::Error(std::string("projection ")+key+" is outside bounds");
    return value;
}

inline uint64_t ProjectionInteger(lua_State* L, int table, const char* key, uint64_t maximum, bool optional = false) {
    const double value = ProjectionNumber(L,table,key,0,double(maximum),optional);
    if (value != std::floor(value)) throw Script::Error(std::string("projection ")+key+" must be an integer");
    return uint64_t(value);
}

inline ProjectionPoint ProjectionPosition(lua_State* L, int table) {
    if (lua_type(L,table) != LUA_TTABLE) throw Script::Error("projection position must be a table");
    const double limit = (std::numeric_limits<double>::max)();
    const ProjectionPoint point = {ProjectionNumber(L,table,"x",-limit,limit),ProjectionNumber(L,table,"y",-limit,limit)};
    for (double value : {point.x,point.y}) {
        const double cell = std::floor(value);
        if (cell < INT32_MIN || cell > INT32_MAX) throw Script::Error("projection coordinate must floor to int32");
    }
    return point;
}

inline int ProjectionCount(lua_State* L, int table, int maximum) {
    if (lua_type(L,table) != LUA_TTABLE) throw Script::Error("projection requires dense arrays");
    if (table < 0) table += lua_gettop(L)+1;
    int count = 0;
    lua_pushnil(L);
    while (lua_next(L,table)) {
        if (lua_type(L,-2) != LUA_TNUMBER) throw Script::Error("projection array keys must be integers");
        const double key = lua_tonumber(L,-2);
        if (!std::isfinite(key) || key < 1 || key > maximum || key != std::floor(key) || ++count > maximum)
            throw Script::Error("projection array exceeds bounds");
        lua_pop(L,1);
    }
    for (int i = 1; i <= count; ++i) {
        lua_rawgeti(L,table,i);
        const bool missing = lua_isnil(L,-1);
        lua_pop(L,1);
        if (missing) throw Script::Error("projection requires dense arrays");
    }
    return count;
}

inline void ReadProjection(lua_State* L, ProjectionInput& input) {
    if (lua_type(L,2) != LUA_TTABLE) throw Script::Error("arrival projection expects spec table");
    Script::RawField(L,2,"max_ms");
    input.maxMs = -1;
    if (!lua_isnil(L,-1)) {
        input.maxMs = Script::ArgNumber(L,-1);
        if (!(input.maxMs >= 0 && input.maxMs <= 16)) throw Script::Error("projection max_ms must be finite and 0..16");
    }
    lua_pop(L,1);
    Script::RawField(L,2,"start");
    input.start = ProjectionPosition(L,-1);
    input.size = int(ProjectionInteger(L,-1,"size_x",127));
    lua_pop(L,1);
    input.pace = ProjectionNumber(L,2,"pace",0,(std::numeric_limits<double>::max)());
    if (input.pace <= 0) throw Script::Error("projection pace must be positive");
    input.horizon = uint32_t(ProjectionInteger(L,2,"horizon_frames",CombatProjection::MaxHorizonFrames));
    Script::RawField(L,2,"candidates");
    input.candidateCount = ProjectionCount(L,-1,int(CombatProjection::MaxCandidates));
    if (!input.candidateCount) throw Script::Error("projection requires candidates");
    for (int i = 0; i < input.candidateCount; ++i) {
        lua_rawgeti(L,-1,i+1);
        if (lua_type(L,-1) != LUA_TTABLE) throw Script::Error("projection candidate must be a table");
        const int row = lua_gettop(L);
        auto& candidate = input.candidates[i];
        candidate.key = ProjectionInteger(L,row,"key",CombatProjection::MaxKey);
        for (int j = 0; j < i; ++j)
            if (input.candidates[j].key == candidate.key) throw Script::Error("projection candidate keys must be unique");
        Script::RawField(L,row,"poses");
        candidate.suppliedPoses = !lua_isnil(L,-1);
        if (!candidate.suppliedPoses) lua_pop(L,1);
        candidate.commitFrames = uint32_t(ProjectionInteger(L,row,"commit_frames",CombatProjection::MaxHorizonFrames,candidate.suppliedPoses));
        Script::RawField(L,row,"path");
        if (candidate.suppliedPoses) {
            if (candidate.commitFrames || (!lua_isnil(L,-1) && ProjectionCount(L,-1,int(CombatProjection::MaxPathPoints))))
                throw Script::Error("projection candidate poses require empty path and zero commit_frames");
            lua_pop(L,1); // Parse poses in the same scratch as path.
        }
        candidate.pointCount = ProjectionCount(L,-1,int(candidate.suppliedPoses
            ? CombatProjection::MaxCandidatePoseFrames : CombatProjection::MaxPathPoints));
        if (candidate.suppliedPoses && uint32_t(candidate.pointCount) != input.horizon)
            throw Script::Error("projection candidate requires one pose per horizon frame");
        for (int j = 0; j < candidate.pointCount; ++j) {
            lua_rawgeti(L,-1,j+1);
            candidate.points[j] = ProjectionPosition(L,-1);
            lua_pop(L,1);
        }
        lua_pop(L,2);
    }
    lua_pop(L,1);
    Script::RawField(L,2,"attacks");
    input.attackCount = ProjectionCount(L,-1,int(CombatProjection::MaxAttacks));
    for (int i = 0; i < input.attackCount; ++i) {
        lua_rawgeti(L,-1,i+1);
        auto& attack = input.attacks[i];
        attack.source = ProjectionPosition(L,-1);
        attack.key = ProjectionInteger(L,-1,"key",CombatProjection::MaxKey);
        for (int j = 0; j < i; ++j)
            if (input.attacks[j].key == attack.key) throw Script::Error("projection attack keys must be unique");
        attack.frame = uint32_t(ProjectionInteger(L,-1,"frame",input.horizon));
        attack.size = int(ProjectionInteger(L,-1,"size_x",127));
        attack.range = int(ProjectionInteger(L,-1,"melee_range",254));
        Script::RawField(L,-1,"source_path");
        attack.sourcePointCount = lua_isnil(L,-1) ? 0 : ProjectionCount(L,-1,int(CombatProjection::MaxPathPoints));
        for (int j = 0; j < attack.sourcePointCount; ++j) {
            lua_rawgeti(L,-1,j+1);
            attack.sourcePoints[j] = ProjectionPosition(L,-1);
            lua_pop(L,1);
        }
        lua_pop(L,1);
        attack.sourcePace = ProjectionNumber(L,-1,"source_pace",0,(std::numeric_limits<double>::max)(),true);
        attack.sourceCommitFrames = uint32_t(ProjectionInteger(L,-1,"source_commit_frames",CombatProjection::MaxHorizonFrames,true));
        if (std::signbit(attack.sourcePace) || (attack.sourcePointCount && attack.sourcePace <= 0))
            throw Script::Error("projection moving source pace must be positive; fixed source pace must be nonnegative");
        lua_pop(L,1);
    }
    lua_pop(L,1);
    Script::RawField(L,2,"missiles");
    input.missileCount = lua_isnil(L,-1) ? 0 : ProjectionCount(L,-1,int(CombatProjection::MaxMissiles));
    input.missiles = nullptr;
    input.hasCrossedCells = false;
    if (input.missileCount) {
        const int rows = lua_gettop(L);
        auto* missiles = static_cast<ProjectionMissileInput*>(lua_newuserdata(L,input.missileCount*sizeof(ProjectionMissileInput)));
        input.missiles = missiles;
        for (int i = 0; i < input.missileCount; ++i) {
            lua_rawgeti(L,rows,i+1);
            if (lua_type(L,-1) != LUA_TTABLE) throw Script::Error("projection missile must be a table");
            auto& missile = *new (missiles+i) ProjectionMissileInput;
            missile.key = ProjectionInteger(L,-1,"key",CombatProjection::MaxKey);
            for (int j = 0; j < i; ++j)
                if (missiles[j].key == missile.key) throw Script::Error("projection missile keys must be unique");
            Script::RawField(L,-1,"poses");
            missile.poseCount = ProjectionCount(L,-1,int(CombatProjection::MaxMissileFrames));
            if (!missile.poseCount) throw Script::Error("projection missile requires poses");
            for (int j = 0; j < missile.poseCount; ++j) {
                lua_rawgeti(L,-1,j+1);
                auto& pose = missile.poses[j];
                pose.center = ProjectionPosition(L,-1);
                Script::RawField(L,-1,"crossed_cells");
                pose.crossedCount = lua_isnil(L,-1) ? -1 : ProjectionCount(L,-1,int(CombatProjection::MaxMissileCrossedCells));
                if (j && (pose.crossedCount < 0) != (missile.poses[0].crossedCount < 0))
                    throw Script::Error("projection crossed cells must cover every missile pose or be omitted");
                if (pose.crossedCount >= 0) input.hasCrossedCells = true;
                for (int k = 0; k < pose.crossedCount; ++k) {
                    lua_rawgeti(L,-1,k+1);
                    if (lua_type(L,-1) != LUA_TTABLE) throw Script::Error("projection crossed cell must be a table");
                    pose.crossed[k] = {uint16_t(ProjectionInteger(L,-1,"x",UINT16_MAX)),
                        uint16_t(ProjectionInteger(L,-1,"y",UINT16_MAX))};
                    lua_pop(L,1);
                }
                lua_pop(L,2);
            }
            lua_pop(L,2);
        }
        lua_remove(L,rows); // Keep the pose scratch rooted through computation.
    } else lua_pop(L,1);
}

struct ProjectionContactOutput {
    uint64_t key;
    uint32_t frame;
    ProjectionPoint player;
    bool inRange;
};
struct ProjectionMissileOutput {
    uint64_t key;
    uint32_t observedFrames, firstCoincidentFrame, closestFrame;
    double closestDistanceSquared;
    int crossedCellFrames;
    uint32_t firstOverlapBeforePlayerUpdate, firstOverlapAfterPlayerUpdate;
};
struct ProjectionCandidateOutput {
    uint64_t key;
    bool supported;
    const char* reason; // Core's static literal; never a snapshot-owned string.
    ProjectionPoint end;
    double distance;
    size_t cellChecks;
    int contactCount;
    int missileCount;
    size_t missileComparisons, crossedCellTests;
    ProjectionContactOutput contacts[CombatProjection::MaxAttacks];
};
struct ProjectionOutput {
    uint32_t frame, playerId;
    int level, candidateCount;
    size_t cellChecks;
    int missileStride;
    bool hasCrossedCells;
    size_t missileComparisons, crossedCellTests;
    ProjectionMissileOutput* missiles; // Optional Lua-rooted scratch.
    ProjectionCandidateOutput candidates[CombatProjection::MaxCandidates];
};
static_assert(std::is_trivial<ProjectionOutput>::value, "Projection outputs must own no resources");

inline ProjectionOutput* NewProjectionOutput(lua_State* L, const ProjectionInput& input) {
    auto* output = new (lua_newuserdata(L,sizeof(ProjectionOutput))) ProjectionOutput;
    output->missileStride = input.missileCount;
    output->hasCrossedCells = input.hasCrossedCells;
    output->missiles = nullptr;
    const int slots = input.missileCount*input.candidateCount;
    if (slots) output->missiles = static_cast<ProjectionMissileOutput*>(lua_newuserdata(L,slots*sizeof(ProjectionMissileOutput)));
    return output;
}

// Parsed POD only; no Lua calls while native result/route owners exist.
inline bool ComputeArrivalProjection(const Pathing::Grid& grid, const std::vector<uint8_t>& occupied,
    const ProjectionInput& input, ProjectionOutput& output, CombatProjection::Deadline deadline) {
    if (deadline.Expired()) return false;
    std::vector<CombatProjection::Candidate> candidates;
    candidates.reserve(input.candidateCount);
    for (int i = 0; i < input.candidateCount; ++i) {
        if (deadline.Expired()) return false;
        const auto& row = input.candidates[i];
        CombatProjection::Candidate candidate = {row.key,{},row.commitFrames};
        auto& points = row.suppliedPoses ? candidate.poses.emplace() : candidate.path;
        points.reserve(row.pointCount);
        for (int j = 0; j < row.pointCount; ++j) points.push_back({row.points[j].x,row.points[j].y});
        candidates.push_back(std::move(candidate));
    }
    std::vector<CombatProjection::PendingAttack> attacks;
    attacks.reserve(input.attackCount);
    for (int i = 0; i < input.attackCount; ++i) {
        if (deadline.Expired()) return false;
        const auto& row = input.attacks[i];
        CombatProjection::PendingAttack attack = {row.key,row.frame,{row.source.x,row.source.y},row.size,row.range,
            {},row.sourcePace,row.sourceCommitFrames};
        attack.sourcePath.reserve(row.sourcePointCount);
        for (int j = 0; j < row.sourcePointCount; ++j) attack.sourcePath.push_back({row.sourcePoints[j].x,row.sourcePoints[j].y});
        attacks.push_back(std::move(attack));
    }
    std::vector<CombatProjection::MissilePrefix> missiles;
    missiles.reserve(input.missileCount);
    for (int i = 0; i < input.missileCount; ++i) {
        if (deadline.Expired()) return false;
        const auto& row = input.missiles[i];
        CombatProjection::MissilePrefix missile = {row.key,{}};
        missile.poses.reserve(row.poseCount);
        if (row.poses[0].crossedCount >= 0) missile.crossedCells.reserve(row.poseCount);
        for (int j = 0; j < row.poseCount; ++j) {
            const auto& pose = row.poses[j];
            missile.poses.push_back({pose.center.x,pose.center.y});
            if (pose.crossedCount < 0) continue;
            auto& cells = missile.crossedCells.emplace_back();
            cells.reserve(pose.crossedCount);
            for (int k = 0; k < pose.crossedCount; ++k) cells.push_back({pose.crossed[k].x,pose.crossed[k].y});
        }
        missiles.push_back(std::move(missile));
    }
    const auto result = CombatProjection::Project(grid,occupied,
        {input.start.x,input.start.y},input.size,input.pace,candidates,attacks,input.horizon,missiles,deadline);
    if (result.budgetExpired) return false;
    if (result.candidates.size() != size_t(input.candidateCount)) throw Script::Error("projection result count mismatch");
    output.cellChecks = result.cellChecks;
    output.missileComparisons = result.missileComparisons;
    output.crossedCellTests = result.crossedCellTests;
    output.candidateCount = int(result.candidates.size());
    for (int i = 0; i < output.candidateCount; ++i) {
        if (deadline.Expired()) return false;
        const auto& row = result.candidates[i];
        if (row.contacts.size() > CombatProjection::MaxAttacks) throw Script::Error("projection contact count exceeds bound");
        auto& copied = output.candidates[i];
        copied.key = row.key;
        copied.supported = row.supported;
        copied.reason = CombatProjection::ReasonName(row.reason);
        copied.end = {row.end.x,row.end.y};
        copied.distance = row.distance;
        copied.cellChecks = row.cellChecks;
        copied.contactCount = int(row.contacts.size());
        for (int j = 0; j < copied.contactCount; ++j) {
            const auto& contact = row.contacts[j];
            copied.contacts[j] = {contact.key,contact.frame,{contact.player.x,contact.player.y},contact.inRange};
        }
        if (row.missiles.size() > size_t(output.missileStride)) throw Script::Error("projection missile count exceeds bound");
        copied.missileCount = int(row.missiles.size());
        copied.missileComparisons = row.missileComparisons;
        copied.crossedCellTests = row.crossedCellTests;
        for (int j = 0; j < copied.missileCount; ++j) {
            const auto& missile = row.missiles[j];
            new (output.missiles+i*output.missileStride+j) ProjectionMissileOutput{
                missile.key,missile.observedFrames,missile.firstCoincidentFrame.value_or(0),
                missile.closest ? missile.closest->frame : 0,missile.closest ? missile.closest->squaredDistance : 0,
                missile.crossedCellFrames ? int(*missile.crossedCellFrames) : -1,
                missile.firstOverlapBeforePlayerUpdate.value_or(0),missile.firstOverlapAfterPlayerUpdate.value_or(0)};
        }
    }
    return true;
}

// Rooted POD only: serialization may run finalizers that destroy the snapshot.
inline int PushProjection(lua_State* L, const ProjectionOutput& output) {
    lua_createtable(L,0,5);
    Script::SetField(L,"frame",output.frame);
    Script::SetField(L,"player_id",output.playerId);
    Script::SetField(L,"level",output.level);
    Script::SetField(L,"cell_checks",double(output.cellChecks));
    if (output.missileStride) Script::SetField(L,"missile_comparisons",double(output.missileComparisons));
    if (output.hasCrossedCells) Script::SetField(L,"crossed_cell_tests",double(output.crossedCellTests));
    lua_createtable(L,output.candidateCount,0);
    for (int i = 0; i < output.candidateCount; ++i) {
        const auto& row = output.candidates[i];
        lua_createtable(L,0,8);
        Script::SetField(L,"key",double(row.key));
        Script::SetField(L,"supported",row.supported);
        Script::SetField(L,"reason",row.reason);
        Script::SetField(L,"end_x",row.end.x);
        Script::SetField(L,"end_y",row.end.y);
        Script::SetField(L,"distance",row.distance);
        Script::SetField(L,"cell_checks",double(row.cellChecks));
        lua_createtable(L,row.contactCount,0);
        for (int j = 0; j < row.contactCount; ++j) {
            const auto& contact = row.contacts[j];
            lua_createtable(L,0,5);
            Script::SetField(L,"key",double(contact.key));
            Script::SetField(L,"frame",contact.frame);
            Script::SetField(L,"x",contact.player.x);
            Script::SetField(L,"y",contact.player.y);
            Script::SetField(L,"in_range",contact.inRange);
            lua_rawseti(L,-2,j+1);
        }
        lua_setfield(L,-2,"contacts");
        if (output.missileStride) {
            Script::SetField(L,"missile_comparisons",double(row.missileComparisons));
            if (output.hasCrossedCells) Script::SetField(L,"crossed_cell_tests",double(row.crossedCellTests));
            lua_createtable(L,row.missileCount,0);
            for (int j = 0; j < row.missileCount; ++j) {
                const auto& missile = output.missiles[i*output.missileStride+j];
                lua_createtable(L,0,missile.crossedCellFrames >= 0 ? 8 : 5);
                Script::SetField(L,"key",double(missile.key));
                Script::SetField(L,"observed_frames",missile.observedFrames);
                if (missile.firstCoincidentFrame) Script::SetField(L,"first_coincident_frame",missile.firstCoincidentFrame);
                if (missile.closestFrame) {
                    Script::SetField(L,"closest_frame",missile.closestFrame);
                    Script::SetField(L,"closest_distance_squared",missile.closestDistanceSquared);
                }
                if (missile.crossedCellFrames >= 0) {
                    Script::SetField(L,"crossed_cell_frames",missile.crossedCellFrames);
                    if (missile.firstOverlapBeforePlayerUpdate)
                        Script::SetField(L,"first_overlap_before_player_update",missile.firstOverlapBeforePlayerUpdate);
                    if (missile.firstOverlapAfterPlayerUpdate)
                        Script::SetField(L,"first_overlap_after_player_update",missile.firstOverlapAfterPlayerUpdate);
                }
                lua_rawseti(L,-2,j+1);
            }
            lua_setfield(L,-2,"missiles");
        }
        lua_rawseti(L,-2,i+1);
    }
    lua_setfield(L,-2,"candidates");
    return 1;
}

inline int PublishProjection(lua_State* L, const ProjectionOutput* output, CombatProjection::Deadline deadline) {
    if (output && !deadline.Expired()) {
        const int results = PushProjection(L,*output);
        if (!deadline.Expired()) return results;
        lua_pop(L,results);
    }
    lua_pushnil(L);
    lua_pushliteral(L,"budget");
    return 2;
}
}
