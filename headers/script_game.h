/**
 * Client-side game layouts and entry points used by the Lua game API.
 *
 * Diablo II 1.14d, from redivivus (address-keyed). Only client memory is used:
 * the API must work in TCP/IP games hosted elsewhere, so nothing here touches
 * D2Game or a pGame. Offsets carry static_asserts; ABIs were checked against
 * the disassembly (stack purge / register use) unless noted.
 */
#pragma once

#include <windows.h>
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <set>
#include "script_missiles.h"

namespace Game {

#pragma pack(push, 1)

struct Unit;
struct Room1;
struct Room2;
struct Level;

// Client table: *0x744304 + B64 pointer / B6C count; 0x4D3553..0x4D3567.
struct MissilesTxt {
    uint8_t pad00[0x05];
    uint8_t flags2;          // 05 bit 0x04 permits town (0x4D2D26)
    uint8_t pad06[2];
    int16_t clientDo;        // 08 client frame handler
    uint8_t pad0A[0x0C - 0x0A];
    int16_t serverDo;        // 0C server handler index in the shared client table
    uint8_t pad0E[0x12C - 0x0E];
    uint8_t clientSourceTown; // 12C client countdown limit (0x4D31EB)
    uint8_t pad12D[0x183 - 0x12D];
    uint8_t collideType;     // 183 player/monster collision mode
    uint8_t pad184;
    uint8_t clientCol;       // 185 actor scan gate (0x4D3292)
    uint8_t collideKill;     // 186 actor-contact removal gate in 0x4D2D70
    uint8_t pad187[0x18A - 0x187];
    uint8_t size;            // 18A point / cross / 3x3; 0x620569
    uint8_t pad18B[0x1A4 - 0x18B];
};
static_assert(offsetof(MissilesTxt, clientDo) == 0x08, "MissilesTxt client handler");
static_assert(offsetof(MissilesTxt, flags2) == 0x05 && offsetof(MissilesTxt, clientSourceTown) == 0x12C &&
    offsetof(MissilesTxt, clientCol) == 0x185 && offsetof(MissilesTxt, collideKill) == 0x186, "MissilesTxt client gates");
static_assert(offsetof(MissilesTxt, serverDo) == 0x0C, "MissilesTxt server handler");
static_assert(offsetof(MissilesTxt, collideType) == 0x183, "MissilesTxt collision mode");
static_assert(offsetof(MissilesTxt, size) == 0x18A, "MissilesTxt footprint");
static_assert(sizeof(MissilesTxt) == 0x1A4, "MissilesTxt stride");

struct MissileFrameData {
    uint8_t pad00[8];
    int16_t activateFrame;  // 08 signed compare against current frame (0x64A656, 0x4D3151)
    uint8_t pad0A[4];
    int16_t totalFrames;   // 0E total minus current at 0x64A3C6..0x64A3CE, tested at 0x4D3320
    int16_t currentFrame;   // 10 signed read from missile unit data at 0x64A396
};
static_assert(offsetof(MissileFrameData, activateFrame) == 0x08 && offsetof(MissileFrameData, totalFrames) == 0x0E &&
    offsetof(MissileFrameData, currentFrame) == 0x10,
    "Missile frame counters");

namespace UnitType {
enum : uint32_t { Player = 0, Monster = 1, Object = 2, Missile = 3, Item = 4, Warp = 5 };
}
const uint32_t UnitTypeCount = 6;

struct PathPoint {
    uint16_t x;             // 00 zero-extended by 0x64FE56
    uint16_t y;             // 02 zero-extended by 0x64FE4D
};
static_assert(sizeof(PathPoint) == 4 && offsetof(PathPoint, y) == 2, "Dynamic path point stride");

struct DynamicPath {
    uint32_t x;              // 00 16.16 fixed point world subtiles
    uint32_t y;              // 04
    uint32_t screenX, screenY; // 08
    int16_t targetX, targetY; // 10 raw WORDs; motion zero-extends as 0x648A06/16
    uint8_t pad14[4];
    uint16_t goalX, goalY;   // 18 saved calculation goal (0x649B6B/76)
    Room1* room;             // 1C
    uint8_t pad20[4];
    int32_t pointIndex;      // 24 (0x64FE4A)
    int32_t pointCount;      // 28 (0x648A46)
    uint8_t pad2C[4];        // 2C server-path pointer, never read by YARB
    Unit* owner;            // 30 AllocDynamicPath (0x649D39)
    uint32_t flags;          // 34 active bit 0x20 (0x650869)
    uint8_t pad38[4];
    int32_t pathType;        // 3C (0x649763)
    uint8_t pad40[4];
    int32_t unitSize;       // 44 AllocDynamicPath (0x649D43)
    int32_t collisionPattern; // 48 PATH_GetUnitCollisionPattern (0x649189)
    uint32_t collisionFlag; // 4C GetCollisionType (0x648C23)
    uint32_t moveCollisionMask; // 50 (0x650003)
    uint16_t collisionResult;  // 54 accumulated width flags (0x65005F)
    uint8_t pad56[2];
    Unit* targetToken;       // 58 potentially stale: compare only, never dereference (0x48047E)
    uint32_t targetType;     // 5C cached identity (0x648BA2)
    uint32_t targetGuid;     // 60 cached identity (0x648BA8)
    uint8_t pad64[0x6A - 0x64];
    int32_t directionX, directionY; // 6A, 6E signed 4096-scale (0x64FEE2/5, 0x65032D/3F)
    uint8_t pad72[0x7C - 0x72];
    int32_t velocity;        // 7C movement gate (0x65087B)
    uint8_t pad80[4];
    int32_t maxVelocity;     // 84 acceleration clamp (0x6502FC)
    int32_t acceleration;    // 88 PATH_UpdateVelocityWithAcceleration (0x6502DC)
    int32_t accelerationCounter; // 8C (0x6502E6/ED)
    uint8_t pad90[0x9C - 0x90];
    PathPoint points[78];    // 9C (0x64FE4D/56), stride4, ends at 0x1D4
};
static_assert(offsetof(DynamicPath, targetX) == 0x10 && offsetof(DynamicPath, targetY) == 0x12, "Dynamic path resolved target");
static_assert(offsetof(DynamicPath, goalX) == 0x18 && offsetof(DynamicPath, goalY) == 0x1A, "Dynamic path saved goal");
static_assert(offsetof(DynamicPath, pointIndex) == 0x24 && offsetof(DynamicPath, pointCount) == 0x28, "Dynamic path progress");
static_assert(offsetof(DynamicPath, flags) == 0x34 && offsetof(DynamicPath, velocity) == 0x7C, "Dynamic path active inputs");
static_assert(offsetof(DynamicPath, targetToken) == 0x58 && offsetof(DynamicPath, targetType) == 0x5C && offsetof(DynamicPath, targetGuid) == 0x60, "Dynamic path cached identity");
static_assert(offsetof(DynamicPath, points) == 0x9C && sizeof(DynamicPath::points) == 78 * 4 && sizeof(DynamicPath) == 0x1D4, "Dynamic path point array projection");
static_assert(offsetof(DynamicPath, pathType) == 0x3C, "DynamicPath type");
static_assert(offsetof(DynamicPath, directionX) == 0x6A && offsetof(DynamicPath, directionY) == 0x6E, "DynamicPath step direction");
static_assert(offsetof(DynamicPath, maxVelocity) == 0x84 && offsetof(DynamicPath, acceleration) == 0x88
    && offsetof(DynamicPath, accelerationCounter) == 0x8C, "DynamicPath acceleration");
static_assert(offsetof(DynamicPath, room) == 0x1C, "DynamicPath room");
static_assert(offsetof(DynamicPath, owner) == 0x30 && offsetof(DynamicPath, unitSize) == 0x44, "DynamicPath collision owner/size");
static_assert(offsetof(DynamicPath, collisionPattern) == 0x48 && offsetof(DynamicPath, collisionFlag) == 0x4C, "DynamicPath collision footprint");
static_assert(offsetof(DynamicPath, moveCollisionMask) == 0x50 && offsetof(DynamicPath, collisionResult) == 0x54,
    "DynamicPath collision query mask/result");

struct StaticPath {
    Room1* room;             // 00
    uint32_t screenX, screenY; // 04
    int32_t x, y;            // 0C world subtiles, or grid cell for carried items
};
static_assert(offsetof(StaticPath, x) == 0x0C, "StaticPath position");

struct InventoryGrid {
    Unit* firstItem;         // 00
    Unit* lastItem;          // 04
    uint8_t width;          // 08 (0x63AE50)
    uint8_t height;         // 09 (0x63AE57)
    uint8_t pad0A[2];
    Unit** cells;           // 0C (0x63ADFE)
};
static_assert(offsetof(InventoryGrid, width) == 0x08 && offsetof(InventoryGrid, height) == 0x09, "Inventory grid dimensions");
static_assert(offsetof(InventoryGrid, cells) == 0x0C && sizeof(InventoryGrid) == 0x10, "Inventory grid stride (0x63ADE3)");

struct Inventory {
    uint32_t signature;      // 00 0x01020304 (0x63D351)
    uint8_t pad04[0x0C - 0x04];
    Unit* firstItem;         // 0C
    uint8_t pad10[4];
    InventoryGrid* grids;   // 14 (0x63ADE6)
    int32_t gridCount;      // 18 (0x63ADD7)
    uint8_t pad1C[4];
    Unit* cursorItem;        // 20
};
static_assert(offsetof(Inventory, signature) == 0 && offsetof(Inventory, grids) == 0x14 && offsetof(Inventory, gridCount) == 0x18, "Inventory body grid");
static_assert(offsetof(Inventory, cursorItem) == 0x20, "Inventory cursor");

// GetItemByGridOffset (0x63BDE0) reads these 13 cells. ReinitializeInventoryGrid
// (0x63ADD0) can allocate if the body grid does not already have this shape.
inline Unit* const* ExistingBodySlots(const Inventory* inventory) {
    if (!inventory || inventory->signature != 0x01020304 || !inventory->grids ||
        inventory->gridCount <= 0 || inventory->grids[0].width != 13 ||
        inventory->grids[0].height != 1) return nullptr;
    return inventory->grids[0].cells;
}

struct SkillsTxt;
struct Skill {
    SkillsTxt* txt;          // 00 (skill id is the first WORD)
    Skill* next;             // 04
    int32_t mode;            // 08 GetSkillMode (0x643870); initialized at 0x6471EB
    uint8_t pad0C[0x28 - 0x0C];
    int32_t baseLevel;       // 28
    int32_t bonusLevel;      // 2C
    int32_t quantity;        // 30
    int32_t ownerGuid;       // 34 item granting the skill, -1 innate
    int32_t charges;         // 38
};
static_assert(offsetof(Skill, charges) == 0x38, "Skill layout");
static_assert(offsetof(Skill, mode) == 0x08, "Skill animation mode");
static_assert(offsetof(Skill, txt) == 0 && offsetof(Skill, ownerGuid) == 0x34, "Skill identity");

// Read-only projection of the client Skills.txt record, stride 0x23C.
struct SkillAnimationTxt {
    uint8_t pad00[0x10];
    int8_t mode;             // 10 MOVSX at 0x6471E7
    uint8_t pad11[0xF2 - 0x11];
    int16_t clientStart;     // F2 signed validation at 0x4C6441..4D
    int16_t clientDo;        // F4 MOVSX at 0x4C67A6
};
static_assert(offsetof(SkillAnimationTxt, mode) == 0x10 && offsetof(SkillAnimationTxt, clientStart) == 0xF2 && offsetof(SkillAnimationTxt, clientDo) == 0xF4, "Skills animation projection");

struct SkillList {
    void* pool;              // 00
    Skill* first;            // 04
    Skill* left;             // 08
    Skill* right;            // 0C
    Skill* current;          // 10 GetCurrentSkill -> 0x6439A7
};
static_assert(offsetof(SkillList, current) == 0x10, "Current client skill");

// A missing list and a partial/cyclic list cannot prove an absent innate skill.
template <typename Capture>
inline bool CaptureSkillList(const SkillList* list, Capture capture) {
    if (!list) return false;
    Skill* skill = list->first;
    for (uint32_t count = 0; skill && count < 512; ++count) {
        Skill* next = skill->next;
        capture(skill);
        skill = next;
    }
    return skill == nullptr;
}

// Unit::animationData (0x620F40), scanned by AdvanceAnimFrame (0x623E9C).
struct AnimDataRecord {
    char name[8];           // 00 composite animation key
    int32_t frames;         // 08 number of graphical frames
    int32_t speed;          // 0C base speed, before unit modifiers
    uint8_t markers[144];   // 10 action kinds per graphical frame
};
static_assert(offsetof(AnimDataRecord, frames) == 0x08 && offsetof(AnimDataRecord, speed) == 0x0C, "Animation record metrics");
static_assert(offsetof(AnimDataRecord, markers) == 0x10 && sizeof(AnimDataRecord) == 0xA0, "Animation record markers");

struct Unit {
    uint32_t type;           // 00
    int32_t classId;         // 04
    void* pool;              // 08
    uint32_t guid;           // 0C
    uint32_t mode;           // 10
    void* data;              // 14
    uint8_t act;             // 18
    uint8_t pad19[3];
    void* drlgAct;           // 1C
    uint32_t seed[3];        // 20
    void* path;              // 2C DynamicPath (player, monster, missile) or StaticPath
    void* animationSequence; // 30 nonnull selects sequence advancement (0x623E07)
    int32_t sequenceCycle;   // 34 cycle length in 256ths (0x62127F)
    int32_t sequencePhase;   // 38 current sequence phase in 256ths
    uint32_t sequenceSpeed;  // 3C sequence advance per game frame in 256ths
    uint32_t sequenceMode;   // 40 decoded component mode (0x621251)
    int32_t animationPhase;  // 44 graphical phase in 256ths (0x623E55)
    int32_t animationCycle;  // 48 cycle length; remaining duration for a sequence
    int16_t animationSpeed;  // 4C actual signed speed in 256ths/game frame (0x623E58..70)
    uint8_t animationAction; // 4E current action marker (0x623E0C)
    uint8_t pad4F;
    AnimDataRecord* animationData; // 50 actual transformed/equipped animation record
    uint8_t pad54[0x5C - 0x54];
    void* stats;             // 5C
    Inventory* inventory;    // 60
    uint8_t pad64[0x94 - 0x64];
    uint32_t ownerType;      // 94 valid for missiles when flagsEx & 0x400
    uint32_t ownerGuid;      // 98
    uint8_t pad9C[0xA8 - 0x9C];
    SkillList* skills;       // A8
    uint8_t padAC[0xC4 - 0xAC];
    uint32_t flags;          // C4
    uint32_t flagsEx;        // C8
    uint8_t padCC[0xE4 - 0xCC];
    Unit* hashNext;          // E4
    Unit* roomNext;          // E8
};
static_assert(offsetof(Unit, path) == 0x2C && offsetof(Unit, stats) == 0x5C, "Unit layout");
static_assert(offsetof(Unit, skills) == 0xA8 && offsetof(Unit, hashNext) == 0xE4, "Unit layout");
static_assert(offsetof(Unit, data) == 0x14, "Unit data");
static_assert(offsetof(Unit, ownerType) == 0x94 && offsetof(Unit, ownerGuid) == 0x98, "Missile owner identity (0x463A05/0B)");
static_assert(offsetof(Unit, type) == 0 && offsetof(Unit, classId) == 4
    && offsetof(Unit, guid) == 0x0C && offsetof(Unit, mode) == 0x10
    && offsetof(Unit, flags) == 0xC4, "Unit cursor receipt identity/life");
static_assert(offsetof(Unit, inventory) == 0x60 && offsetof(Unit, flagsEx) == 0xC8, "Unit cast prediction inputs");
static_assert(offsetof(Unit, animationSequence) == 0x30 && offsetof(Unit, sequenceCycle) == 0x34, "Unit sequence");
static_assert(offsetof(Unit, sequencePhase) == 0x38 && offsetof(Unit, sequenceSpeed) == 0x3C && offsetof(Unit, sequenceMode) == 0x40, "Unit sequence phase");
static_assert(offsetof(Unit, animationPhase) == 0x44 && offsetof(Unit, animationCycle) == 0x48, "Unit animation phase");
static_assert(offsetof(Unit, animationSpeed) == 0x4C && offsetof(Unit, animationAction) == 0x4E && offsetof(Unit, animationData) == 0x50, "Unit animation data");

struct ShrineTxtPrefix {
    uint8_t code;                    // 00 effect (client 0x4BD679)
};
struct ShrineDataPrefix {
    const uint8_t* objectTxt;        // 00 Objects.txt row
    uint8_t pad04[4];                // 04 client interaction id and padding
    const ShrineTxtPrefix* shrine;   // 08 cached Shrines.txt row (0x621BA1)
};
static_assert(offsetof(ShrineTxtPrefix, code) == 0 && offsetof(ShrineDataPrefix, shrine) == 8, "Client shrine effect");

inline int ShrineCode(const Unit* object) {
    if (!object || object->type != UnitType::Object || !object->data) return -1;
    const auto* data = static_cast<const ShrineDataPrefix*>(object->data);
    if (!data->objectTxt || !(data->objectTxt[0x167] & 1) || data->objectTxt[0x1B3] != 2 || !data->shrine)
        return -1;
    return data->shrine->code;
}

struct PlayerData {
    uint8_t pad00[0x150];
    uint32_t pending;        // 150 deferred action present (0x460780 / 0x48162C)
    uint32_t queuedAction;   // 154 client action opcode, not a skill id (0x4810A0)
    uint32_t targetType;     // 158 deferred target unit type (0x48164B)
    uint32_t targetGuid;     // 15C deferred target guid (0x48165D)
};
static_assert(offsetof(PlayerData, pending) == 0x150 && offsetof(PlayerData, queuedAction) == 0x154, "PlayerData action");
static_assert(offsetof(PlayerData, targetType) == 0x158 && offsetof(PlayerData, targetGuid) == 0x15C, "PlayerData target");

struct MotionSnapshot {
    uint32_t frame, playerId, mode, pathFlags;
    int32_t pathIndex, pathCount, velocity;
    uint16_t targetX, targetY, goalX, goalY;
    PathPoint waypoint, end;
    uint32_t targetType, targetId, pendingAction, queuedAction, pendingType, pendingId;
    bool active, hasWaypoint, hasEnd, hasTarget, hasPendingData, hasTargetToken;
};

// Cached pointers are tokens only. ConfirmTarget (0x480420) compares this
// client lookup before using a target; clearing +58 does not clear +5C/+60.
template<class Resolve>
inline bool CapturePathTarget(const DynamicPath* path, Resolve resolve, uint32_t& typeOut, uint32_t& idOut) {
    Unit* const token = path->targetToken;
    const uint32_t type = path->targetType, id = path->targetGuid;
    if (!token || type >= UnitTypeCount || resolve(type, id) != token) return false;
    typeOut = type;
    idOut = id;
    return true;
}

struct CastStartSnapshot {
    const Unit* player;
    uint32_t playerId, mode, targetType, targetId;
    int selectedId, selectedOwner, selectedMode, currentId, currentOwner;
    int phase, cycle, speed;
    uint16_t x, y;
    bool validPlayer, ordinaryValid, hasTarget, targetCleared;
};

template<class Resolve>
inline CastStartSnapshot CaptureCastStart(const Unit* player, bool right, Resolve resolve) {
    CastStartSnapshot out = {};
    out.selectedId = out.currentId = out.selectedMode = -1;
    out.selectedOwner = out.currentOwner = -1;
    if (!player || player->type != UnitType::Player) return out;
    out.player = player;
    out.playerId = player->guid;
    out.mode = player->mode;
    const auto* path = static_cast<const DynamicPath*>(player->path);
    // SKILLS_GetStateTransformGfx (0x64527F..28B) skips transforms without bit8.
    out.validPlayer = player->classId >= 0 && player->classId < 7 &&
        !(player->flagsEx & 8) && path && path->owner == player;
    const SkillList* skills = player->skills;
    const Skill* selected = skills ? (right ? skills->right : skills->left) : nullptr;
    if (selected && selected->txt) {
        out.selectedId = *reinterpret_cast<const uint16_t*>(selected->txt);
        out.selectedOwner = selected->ownerGuid;
        out.selectedMode = selected->mode;
    }
    const Skill* current = skills ? skills->current : nullptr;
    if (current && current->txt) {
        out.currentId = *reinterpret_cast<const uint16_t*>(current->txt);
        out.currentOwner = current->ownerGuid;
    }
    out.phase = player->animationPhase;
    out.cycle = player->animationCycle;
    out.speed = player->animationSpeed;
    const AnimDataRecord* record = player->animationData;
    out.ordinaryValid = !player->animationSequence && record && record->frames > 0 &&
        record->frames <= 144 && out.speed > 0 && out.cycle > 0 &&
        out.phase >= 0 && out.phase < out.cycle;
    if (path && path->owner == player) {
        out.x = uint16_t(path->targetX);
        out.y = uint16_t(path->targetY);
        out.targetCleared = path->targetToken == nullptr;
        out.hasTarget = CapturePathTarget(path, resolve, out.targetType, out.targetId);
    }
    return out;
}

inline bool CastAnimationStarted(const CastStartSnapshot& before, const CastStartSnapshot& after,
    bool unitTarget, uint32_t first, uint32_t second) {
    // 0x4C6432 sets mode before cltstart; failure 0x4C6474..91 clears skill/mode.
    // ChangeAnimMode (0x624690) initializes only when the mode changes.
    if (!before.validPlayer || !after.validPlayer || before.player != after.player ||
        before.playerId != after.playerId || before.mode == after.mode || !after.ordinaryValid ||
        before.selectedId < 0 || before.selectedId != after.currentId ||
        before.selectedOwner != after.currentOwner) return false;
    if (after.mode != 7 && after.mode != 8 && after.mode != 10) return false;
    // Basic Attack can choose A1 or A2; other skills use their captured Skill.mode.
    if (before.selectedId == 0 ? (after.mode != 7 && after.mode != 8) :
        (before.selectedMode != int(after.mode))) return false;
    // Unit target: 0x4C6EE0; point: 0x4C6F6D -> 0x648AE2/6 (+10/+12 WORDs), clears +58.
    return unitTarget ? after.hasTarget && after.targetType == first && after.targetId == second :
        after.targetCleared && after.x == first && after.y == second;
}

struct AnimationAttackTarget {
    bool eligible, known;
    uint32_t type, id;
};

template<class Resolve>
inline AnimationAttackTarget CaptureAnimationAttackTarget(const Unit* unit, bool ordinaryValid, Resolve resolve) {
    AnimationAttackTarget out = {};
    if (!ordinaryValid || unit->type != UnitType::Monster ||
        (unit->mode != 4 && unit->mode != 5) || (unit->skills && unit->skills->current)) return out;
    out.eligible = true;
    const auto* path = static_cast<const DynamicPath*>(unit->path);
    if (path && path->owner == unit)
        out.known = CapturePathTarget(path, resolve, out.type, out.id);
    return out;
}

// Capture only the client's local path. Resolve cached identity exactly as
// ConfirmTarget (0x480420) does, without its mutation or a stale-pointer read.
template<class Resolve>
inline const char* CaptureMotion(const Unit* player, uint32_t frame, Resolve resolve, MotionSnapshot& out) {
    if (!player || player->type != UnitType::Player) return "no_player";
    const auto* path = static_cast<const DynamicPath*>(player->path);
    if (!path) return "no_path";
    if (path->owner != player) return "path_owner_mismatch";
    const int count = path->pointCount, index = path->pointIndex;
    if (count < 0 || count > 78 || index < 0 || index > count) return "invalid_path";
    out = {};
    out.frame = frame;
    out.playerId = player->guid;
    out.mode = player->mode;
    out.pathFlags = path->flags;
    out.pathIndex = index;
    out.pathCount = count;
    out.velocity = path->velocity;
    out.active = (out.pathFlags & 0x20) && count > 0 && out.velocity != 0 && index < count;
    out.targetX = uint16_t(path->targetX);
    out.targetY = uint16_t(path->targetY);
    out.goalX = path->goalX;
    out.goalY = path->goalY;
    out.hasWaypoint = index < count;
    out.hasEnd = count > 0;
    if (out.hasWaypoint) out.waypoint = path->points[index];
    if (out.hasEnd) out.end = path->points[count - 1];
    out.hasTargetToken = path->targetToken != nullptr;
    out.hasTarget = CapturePathTarget(path, resolve, out.targetType, out.targetId);
    const auto* pending = static_cast<const PlayerData*>(player->data);
    out.hasPendingData = pending != nullptr;
    if (pending) {
        out.pendingAction = pending->pending;
        out.queuedAction = pending->queuedAction;
        out.pendingType = pending->targetType;
        out.pendingId = pending->targetGuid;
    }
    return nullptr;
}

inline void CancelQueuedInteraction(Unit* player, void (__fastcall* clear)(Unit*)) {
    if (player && player->type == UnitType::Player && player->data
        && static_cast<PlayerData*>(player->data)->queuedAction == 0x13)
        clear(player);
}

// Partial CharStats row (full stride 0xC4): ClearStats reads these with MOVZX
// at 0x570CD1/0x570D1A/0x570D03/0x570D4C, respectively.
struct CharStatsInitial {
    uint8_t pad00[0x30]; // 00
    uint8_t strength;    // 30
    uint8_t dexterity;   // 31
    uint8_t energy;      // 32
    uint8_t vitality;    // 33
};
static_assert(offsetof(CharStatsInitial, strength) == 0x30, "CharStats strength");
static_assert(offsetof(CharStatsInitial, dexterity) == 0x31, "CharStats dexterity");
static_assert(offsetof(CharStatsInitial, energy) == 0x32, "CharStats energy");
static_assert(offsetof(CharStatsInitial, vitality) == 0x33, "CharStats vitality");

struct MonStatsMovement {
    uint8_t pad00[2];
    int16_t baseClass; // 02 TXT_MonStats_GetBaseId, 0x463891
    uint8_t pad04[0x32 - 0x04];
    int16_t velocity; // 32 native base velocity, before <<8 and percentage
};
static_assert(offsetof(MonStatsMovement, baseClass) == 0x02, "MonStats base class");
static_assert(offsetof(MonStatsMovement, velocity) == 0x32, "MonStats base movement velocity");
const uint8_t* MonStatsRow(int classId);

// Partial MonStats.txt row: DAMAGE_ApplyCold 0x57AFE6 sign-extends aColdEffect[difficulty].
struct MonStatsCold {
    uint8_t pad00[0x168];   // 00
    int8_t coldEffect[3];   // 168 signed cold slow percentage, indexed by difficulty
};
static_assert(offsetof(MonStatsCold, coldEffect) == 0x168, "MonStats cold effect");

// Partial MonStats row: signed missiles read at 0x63E766 via mode offsets;
// mode/chance gates at 0x5A5200..521D; special mode chart at 0x5A78EF.
struct MonStatsAttacks {
    uint8_t pad00[0x3A];   // 00
    int16_t missile[2];    // 3A A1/A2; negative absent, zero is valid
    uint8_t pad3E[0x52 - 0x3E]; // 3E
    uint8_t aiDistance[3]; // 52 MonStats AiDist by difficulty (0x5DD8B0)
    uint8_t pad55[0xFE - 0x55]; // 55
    uint8_t elementMode[3]; // FE
    uint8_t elementType[3]; // 101
    uint8_t elementChance[3][3]; // 104 slot, difficulty
    uint8_t pad10D[0x1A5 - 0x10D]; // 10D
    uint8_t modeChart;     // 1A5
};
static_assert(offsetof(MonStatsAttacks, missile) == 0x3A, "MonStats attack missiles");
static_assert(offsetof(MonStatsAttacks, missile) + sizeof(int16_t) == 0x3C, "MonStats A2 missile");
static_assert(offsetof(MonStatsAttacks, aiDistance) == 0x52, "MonStats target scan distances");
static_assert(offsetof(MonStatsAttacks, elementMode) == 0xFE, "MonStats element modes");
static_assert(offsetof(MonStatsAttacks, elementType) == 0x101, "MonStats element types");
static_assert(offsetof(MonStatsAttacks, elementChance) == 0x104, "MonStats element chances");
static_assert(offsetof(MonStatsAttacks, modeChart) == 0x1A5, "MonStats mode chart");

// Partial MonStats2.txt row, NOT its full 0x134-byte table stride. GetUnitSizeX
// 0x620531..42 reads signed SizeX; GetMeleeRange 0x6228AC..BE reads MeleeRng.
struct MonStats2Geometry {
    uint8_t pad00[0x08];   // 00
    int8_t sizeX;          // 08 signed native GetUnitSizeX result
    uint8_t pad09[0x0E - 0x09]; // 09
    uint8_t meleeRange;    // 0E ordinary range; 0xFF requires weapon/transform fallback
    uint8_t pad0F[0x104 - 0x0F]; // 0F
    uint8_t movingModes;   // 104 0x5A6B54/5F: mode 4 bit4, mode 5 bit5
};
static_assert(offsetof(MonStats2Geometry, sizeX) == 0x08, "MonStats2 SizeX");
static_assert(offsetof(MonStats2Geometry, meleeRange) == 0x0E, "MonStats2 MeleeRng");
static_assert(offsetof(MonStats2Geometry, movingModes) == 0x104, "MonStats2 moving attack modes");

struct MonStatsAttackFacts {
    int modeChart, missile[2], targetScan;
    bool hasAdditions[2], hasMovement, moves[2];
};
// Caller supplies a valid table difficulty (0..2); no Lua allocations or live refs.
inline MonStatsAttackFacts DecodeMonStatsAttacks(const MonStatsAttacks& row,
    int difficulty, const MonStats2Geometry* secondary) {
    MonStatsAttackFacts out = {};
    out.modeChart = row.modeChart;
    // FindBestTarget starts at 35 (0x5DD88E) and substitutes the unsigned
    // AiDist byte only if nonzero (0x5DD8AC..BB). Other targeting rules
    // can still prevent detection or select a different target.
    out.targetScan = row.aiDistance[difficulty] ? row.aiDistance[difficulty] : 35;
    out.hasMovement = secondary != nullptr;
    for (int attack = 0; attack < 2; ++attack) {
        out.missile[attack] = row.missile[attack];
        out.moves[attack] = secondary && (secondary->movingModes & (0x10 << attack));
        for (int slot = 0; slot < 3; ++slot)
            if (row.elementMode[slot] == 4 + attack && row.elementChance[slot][difficulty] != 0)
                out.hasAdditions[attack] = true; // type is deliberately not a gate
    }
    return out;
}

struct MonsterData {
    uint8_t* monStats;       // 00 MonStatsTxt*
    uint8_t pad04[0x16 - 0x04];
    uint16_t typeFlags;      // 16 low byte: 2 superunique, 4 champion, 8 unique, 0x10 minion
    uint8_t pad18[0x1C - 0x18];
    uint8_t enchants[9];     // 1C
    uint8_t pad25;
    uint16_t superUniqueId;  // 26
    uint16_t nameMask;       // 28
    uint8_t pad2A[2];
    const wchar_t* name;     // 2C
    uint8_t pad30[0x3C - 0x30];
    int32_t ownerGuid;       // 3C
};
static_assert(offsetof(MonsterData, name) == 0x2C && offsetof(MonsterData, ownerGuid) == 0x3C, "MonsterData layout");
// MonUModList: what the client's GetMonUModList (0x4AC740) returns, the list DRAW_UnitUModsUnderCursor names.
static_assert(offsetof(MonsterData, enchants) == 0x1C, "MonsterData modifier list");

struct ItemData {
    uint32_t quality;        // 00 1 inferior .. 8 crafted
    uint8_t pad04[0x18 - 0x04];
    uint32_t flags;          // 18 0x10 identified, 0x800 socketed, 0x400000 ethereal, 0x4000000 runeword
    uint8_t pad1C[0x2C - 0x1C];
    uint32_t itemLevel;      // 2C
    uint8_t pad30[0x44 - 0x30];
    uint8_t bodyLocation;    // 44
    uint8_t page;            // 45 0 inventory, 3 cube, 4 stash
    uint8_t pad46[0x64 - 0x46];
    Unit* nextInInventory;   // 64
};
static_assert(offsetof(ItemData, bodyLocation) == 0x44 && offsetof(ItemData, page) == 0x45 && offsetof(ItemData, nextInInventory) == 0x64, "ItemData layout");

struct CollisionGrid {
    int32_t x, y, width, height; // 00 subtiles
    int32_t tileRect[4];     // 10
    uint16_t* cells;         // 20 row-major, width * height
};
static_assert(offsetof(CollisionGrid, cells) == 0x20, "CollisionGrid layout");

struct Room1 {
    Room1** nearRooms;       // 00
    uint8_t pad04[0x10 - 0x04];
    Room2* room2;            // 10
    uint8_t pad14[0x20 - 0x14];
    CollisionGrid* collision; // 20
    int32_t nearCount;       // 24
    uint8_t pad28[0x4C - 0x28];
    int32_t x, y, width, height; // 4C subtiles
    uint8_t pad5C[0x74 - 0x5C];
    Unit* firstUnit;         // 74
    uint8_t pad78[0x7C - 0x78];
    Room1* next;             // 7C
};
static_assert(offsetof(Room1, collision) == 0x20 && offsetof(Room1, firstUnit) == 0x74, "Room1 layout");
static_assert(offsetof(Room1, nearRooms) == 0 && offsetof(Room1, nearCount) == 0x24 &&
    offsetof(Room1, x) == 0x4C && offsetof(Room1, height) == 0x58, "Client room lookup bounds");

struct PresetUnit {
    uint32_t mode;           // 00
    int32_t classId;         // 04
    int32_t localX;          // 08
    PresetUnit* next;        // 0C
    void* mapAi;             // 10
    uint32_t type;           // 14
    int32_t localY;          // 18
};
static_assert(offsetof(PresetUnit, localY) == 0x18, "PresetUnit layout");

struct RoomTile {
    Room2* destination;      // 00
    RoomTile* next;          // 04
    BOOL enabled;            // 08
    void* tiles;             // 0C
    int32_t* lvlWarp;        // 10 LvlWarpTxt*, first field is the warp id
};

struct Room2 {
    void* orth;              // 00
    uint8_t pad04[0x08 - 0x04];
    Room2** nearRooms;       // 08
    uint16_t refs[4];        // 0C who holds the room, by distance: [1] shown by the server (0x61B640, 0x61B690),
                             //    [2] and [3] next to such a room and one further (0x61B390, 0x61B5B0)
    uint8_t pad14[0x24 - 0x14];
    Room2* next;             // 24 next in level
    uint32_t flags;          // 28
    int32_t nearCount;       // 2C
    Room1* room1;            // 30
    int32_t tileX, tileY, tileWidth, tileHeight; // 34
    uint8_t status;          // 44 the first of refs that is not zero, 4 with none (0x61B4F0)
    uint8_t pad45[0x4C - 0x45];
    RoomTile* tiles;         // 4C
    uint8_t pad50[0x58 - 0x50];
    Level* level;            // 58
    PresetUnit* presets;     // 5C
};
static_assert(offsetof(Room2, room1) == 0x30 && offsetof(Room2, level) == 0x58, "Room2 layout");
static_assert(offsetof(Room2, refs) == 0x0C && offsetof(Room2, status) == 0x44, "Room2 activation");

struct Level {
    uint32_t drlgType;       // 00 1 maze, 2 preset, 3 wilderness
    uint8_t pad04[0x10 - 0x04];
    Room2* firstRoom;        // 10
    uint8_t pad14[0x1C - 0x14];
    int32_t tileX, tileY, tileWidth, tileHeight; // 1C
    uint8_t pad2C[0x1AC - 0x2C];
    Level* next;             // 1AC
    uint8_t pad1B0[0x1D0 - 0x1B0];
    int32_t id;              // 1D0
};
static_assert(offsetof(Level, next) == 0x1AC && offsetof(Level, id) == 0x1D0, "Level layout");

struct ControlMsgOwner;

// UnderMouse context consumed by the client's input-command helpers.
struct InputContext {
    uint32_t flags;          // 1 left, 2 right, 4 initial, 8 repeat, 0x20 shift, 0x40 run
    Unit* player;
    Unit* target;
    int32_t x, y;
    int32_t moveAction;
    int32_t unitMoveAction;
    Skill* skill;
};
static_assert(sizeof(InputContext) == 0x20, "D2UnderMouseStrc is 0x20 bytes");

#pragma pack(pop)

// Globals.
// Main-thread count of full quest records applied by the client (S2C 0x28/type 6).
inline uint32_t QuestRecordRevision = 0;
// What the server has told the client about rooms and the units in them, the
// latest last: the evidence when the client "holds no such object" (never
// sent, sent and taken back, or sent and lost here). Written where every
// D2GS packet is dispatched (features/PacketsClient.cpp), read by
// game.net_trace. Layouts: 0x07 and 0x08 are x@1 y@3 (words, room tiles) and
// level@5 (0x45CAB0, 0x45CB20); 0x51 is type@1 guid@2 class@6 x@8 y@10
// (0x45CBD0); 0x0A is type@1 guid@2 (0x45CC10).
struct NetEvent {
    uint32_t frame;          // the client's frame count when it arrived
    uint32_t guid;           // unit id (0x51, 0x0A)
    uint16_t x, y;           // subtile of the object (0x51), tile of the room (0x07, 0x08)
    uint16_t classId;        // object class (0x51)
    uint8_t op;              // 0x07 room shown, 0x08 room hidden, 0x51 object, 0x0A unit removed
    uint8_t type;            // unit type (0x51, 0x0A), level id (0x07, 0x08)
};
const uint32_t NetEventCapacity = 8192;
inline NetEvent NetEvents[NetEventCapacity];
inline uint32_t NetEventCount = 0; // all ever recorded; the newest is at (count - 1) % capacity
// Bounded client-only trade telemetry; these are decoded events, not game layouts.
// Outgoing 0x32/0x33: NPC@1 item@5 flags@9 cost@13 (17 bytes, 0x54BAC0/0x54BB20).
// Incoming 0x2A: operation@1 result@2 item@7 gold@11 (15 bytes, 0x53D740).
// Receipt bytes 3..6 are undefined and must not be read.
struct TradeEvent {
    uint64_t sequence;       // monotonic within this process, including across games
    uint32_t game;           // observation epoch: increments when client frames roll back
    uint32_t frame;          // client's game-frame counter
    uint32_t npc, item, flags, cost;
    int32_t gold;            // receipt's carried gold, not stash/combined gold
    uint8_t opcode, operation, result;
    bool outgoing, sent;    // sent: transport accepted it; only meaningful for outgoing events
};
const uint32_t TradeEventCapacity = 128;
inline TradeEvent TradeEvents[TradeEventCapacity];
inline uint64_t TradeEventSequence = 0;
inline uint32_t TradeEpoch = 0, TradeFrame = 0;
inline bool TradeFrameSeen = false;
inline void ObserveTradeFrame(uint32_t frame) {
    if (!TradeFrameSeen || frame < TradeFrame) ++TradeEpoch;
    TradeFrameSeen = true;
    TradeFrame = frame;
}
inline void RecordTradeEvent(TradeEvent event, uint32_t frame) {
    ObserveTradeFrame(frame);
    event.sequence = ++TradeEventSequence;
    event.game = TradeEpoch;
    event.frame = frame;
    TradeEvents[(event.sequence - 1) % TradeEventCapacity] = event;
}
inline bool DecodeTradeEvent(const uint8_t* packet, size_t size, bool outgoing, TradeEvent& event) {
    if (!packet || (outgoing ? size != 17 || (packet[0] != 0x32 && packet[0] != 0x33)
        : size != 15 || packet[0] != 0x2A)) return false;
    event = {};
    event.opcode = packet[0];
    event.outgoing = outgoing;
    if (outgoing) {
        memcpy(&event.npc, packet + 1, 4);
        memcpy(&event.item, packet + 5, 4);
        memcpy(&event.flags, packet + 9, 4);
        memcpy(&event.cost, packet + 13, 4);
    }
    else {
        event.operation = packet[1];
        event.result = packet[2];
        memcpy(&event.item, packet + 7, 4);
        memcpy(&event.gold, packet + 11, 4);
    }
    return true;
}
// Local-player vital receipts: table[0x18] is 15 bytes, table[0x95] 13 bytes.
// DecodeIncoming0x95 (0x45DAAF..0x45DAC0) reads 15 HP bits after the opcode;
// both handlers replace client stat 6 with that integer shifted left eight.
struct VitalEvent {
    uint64_t sequence;       // monotonic process receipt sequence, not an attack id
    uint32_t frame;          // client frame when the native handler returned
    uint32_t player;
    uint16_t reportedLife;   // raw integer wire HP, not a per-hit damage amount
    uint8_t opcode;
    bool hasPlayer;
};
const uint32_t VitalEventCapacity = 128;
inline VitalEvent VitalEvents[VitalEventCapacity];
inline uint64_t VitalEventSequence = 0;
inline bool DecodeVitalEvent(const uint8_t* packet, size_t size, VitalEvent& event) {
    if (!packet || !((size == 15 && packet[0] == 0x18) ||
        (size == 13 && packet[0] == 0x95))) return false;
    event = {};
    event.opcode = packet[0];
    event.reportedLife = uint16_t(packet[1] | ((packet[2] & 0x7F) << 8));
    return true;
}
inline void RecordVitalEvent(VitalEvent event, uint32_t frame) {
    event.sequence = ++VitalEventSequence;
    event.frame = frame;
    VitalEvents[(event.sequence - 1) % VitalEventCapacity] = event;
}
struct VitalSnapshot {
    VitalEvent events[VitalEventCapacity];
    uint64_t sequence;
    uint32_t frame, count;
};
inline VitalSnapshot SnapshotVitalEvents(uint32_t frame, uint32_t limit) {
    VitalSnapshot snapshot = {};
    snapshot.sequence = VitalEventSequence;
    snapshot.frame = frame;
    snapshot.count = snapshot.sequence < VitalEventCapacity ? uint32_t(snapshot.sequence) : VitalEventCapacity;
    if (limit < snapshot.count) snapshot.count = limit;
    for (uint32_t i = 0; i < snapshot.count; ++i)
        snapshot.events[i] = VitalEvents[(snapshot.sequence - snapshot.count + i) % VitalEventCapacity];
    return snapshot;
}
// Receipt-only ordinary monster commands and HP, in one client dispatch order.
// 0x45CF40/0x45CFB0 read action@5, args@6..11, position@12/14;
// 0x45D010 reads position@5/7 and HP percent@9. Table sizes: 16/16/10.
struct CommandEvent {
    uint64_t sequence, game;
    uint32_t frame, monster, target, player;
    uint16_t x, y, targetX, targetY, reportedLife;
    uint8_t opcode, action, param, targetType, hpPercent;
    bool hasPlayer, observedAvailable, observedSequence, observedOrdinaryValid;
    uint32_t observedClassId, observedMode;
    int32_t observedPhase, observedCycle, observedRecordFrames;
    int16_t observedSpeed;
};
inline bool DecodeMonsterCommand(const uint8_t* packet, size_t size, CommandEvent& event) {
    if (!packet || !size) return false;
    const uint8_t op = packet[0];
    if (!((op == 0x6B || op == 0x6C) && size == 16) && !(op == 0x6D && size == 10)) return false;
    if ((op == 0x6B && packet[5] != 11 && packet[5] != 17)
        || (op == 0x6C && packet[5] != 10 && packet[5] != 16)) return false;
    event = {};
    event.opcode = op;
    memcpy(&event.monster, packet + 1, 4);
    if (op == 0x6D) {
        memcpy(&event.x, packet + 5, 2);
        memcpy(&event.y, packet + 7, 2);
        event.hpPercent = packet[9];
    } else {
        event.action = packet[5];
        memcpy(&event.x, packet + 12, 2);
        memcpy(&event.y, packet + 14, 2);
        if (op == 0x6B) {
            memcpy(&event.targetX, packet + 6, 2);
            memcpy(&event.targetY, packet + 8, 2);
            event.param = packet[10];
        } else {
            event.param = packet[6];
            memcpy(&event.target, packet + 7, 4);
        }
        event.targetType = packet[11];
    }
    return true;
}
inline void CaptureCommandAnimation(CommandEvent& event, const Unit* unit) {
    if (!unit || unit->type != UnitType::Monster || unit->guid != event.monster) return;
    event.observedAvailable = true;
    event.observedClassId = uint32_t(unit->classId);
    event.observedMode = unit->mode;
    event.observedPhase = unit->animationPhase;
    event.observedCycle = unit->animationCycle;
    event.observedSpeed = unit->animationSpeed;
    event.observedSequence = unit->animationSequence != nullptr;
    const AnimDataRecord* record = unit->animationData;
    event.observedRecordFrames = record ? record->frames : 0;
    event.observedOrdinaryValid = !event.observedSequence && record
        && record->frames > 0 && record->frames <= 144 && event.observedSpeed > 0
        && event.observedCycle > 0 && event.observedPhase >= 0 && event.observedPhase < event.observedCycle;
}
inline CommandEvent CaptureVitalCommand(const VitalEvent& vital) {
    CommandEvent event = {};
    event.opcode = vital.opcode;
    event.reportedLife = vital.reportedLife;
    event.hasPlayer = vital.hasPlayer;
    event.player = vital.player;
    return event;
}
const uint32_t CommandEventCapacity = 128;
inline CommandEvent CommandEvents[CommandEventCapacity];
inline uint64_t CommandEventSequence = 0;
inline void RecordCommandEvent(CommandEvent event, uint32_t frame, uint64_t game) {
    event.sequence = ++CommandEventSequence;
    event.frame = frame;
    event.game = game;
    CommandEvents[(event.sequence - 1) % CommandEventCapacity] = event;
}
struct CommandSnapshot {
    CommandEvent events[CommandEventCapacity];
    uint64_t sequence;
    uint32_t frame, count;
};
inline CommandSnapshot SnapshotCommandEvents(uint32_t frame, uint32_t limit) {
    CommandSnapshot snapshot = {};
    snapshot.sequence = CommandEventSequence;
    snapshot.frame = frame;
    snapshot.count = snapshot.sequence < CommandEventCapacity ? uint32_t(snapshot.sequence) : CommandEventCapacity;
    if (limit < snapshot.count) snapshot.count = limit;
    for (uint32_t i = 0; i < snapshot.count; ++i)
        snapshot.events[i] = CommandEvents[(snapshot.sequence - snapshot.count + i) % CommandEventCapacity];
    return snapshot;
}
// 0x42 destroys the current local cursor item (0x4C2050), independently of
// any potion effect. Only an exact, living-player before/after proof is kept.
struct CursorEvent {
    uint64_t sequence, game;
    uint32_t frame, player, item, classId;
};
struct CursorRemovalCapture {
    const Unit* playerToken;
    const Inventory* inventoryToken;
    CursorEvent event;
};
inline bool LivingCursorPlayer(const Unit* player) {
    // Same player death semantics as game.player().alive / IsDead.
    return player && player->type == UnitType::Player && !(player->flags & 0x10000)
        && player->mode != 0 && player->mode != 17;
}
template <typename Lookup>
inline CursorRemovalCapture CaptureCursorRemoval(const uint8_t* packet, size_t size,
    const Unit* player, uint64_t game, Lookup lookup) {
    CursorRemovalCapture capture = {};
    if (!game || !packet || size != 6 || packet[0] != 0x42
        || packet[1] != UnitType::Player || !LivingCursorPlayer(player)) return capture;
    uint32_t guid;
    memcpy(&guid, packet + 2, 4);
    if (guid != player->guid || lookup(UnitType::Player, guid) != player
        || !player->inventory || player->inventory->signature != 0x01020304) return capture;
    const Unit* item = player->inventory->cursorItem;
    if (!item || item->type != UnitType::Item || lookup(UnitType::Item, item->guid) != item) return capture;
    capture.playerToken = player;
    capture.inventoryToken = player->inventory;
    capture.event.game = game;
    capture.event.player = guid;
    capture.event.item = item->guid;
    capture.event.classId = uint32_t(item->classId);
    return capture;
}
template <typename Lookup>
inline bool ConfirmCursorRemoval(const CursorRemovalCapture& capture, const Unit* player,
    uint64_t game, Lookup lookup) {
    // The item has been freed: never retain or dereference its old pointer.
    return capture.playerToken && game && game == capture.event.game
        && player == capture.playerToken && LivingCursorPlayer(player)
        && player->guid == capture.event.player
        && lookup(UnitType::Player, capture.event.player) == player
        && player->inventory == capture.inventoryToken
        && player->inventory->signature == 0x01020304 && !player->inventory->cursorItem
        && !lookup(UnitType::Item, capture.event.item);
}
const uint32_t CursorEventCapacity = 128;
inline CursorEvent CursorEvents[CursorEventCapacity];
inline uint64_t CursorEventSequence = 0;
inline void RecordCursorEvent(CursorEvent event, uint32_t frame) {
    event.sequence = ++CursorEventSequence;
    event.frame = frame;
    CursorEvents[(event.sequence - 1) % CursorEventCapacity] = event;
}
struct CursorSnapshot {
    CursorEvent events[CursorEventCapacity];
    uint64_t sequence;
    uint32_t frame, count;
};
inline CursorSnapshot SnapshotCursorEvents(uint32_t frame, uint32_t limit) {
    CursorSnapshot snapshot = {};
    snapshot.sequence = CursorEventSequence;
    snapshot.frame = frame;
    snapshot.count = snapshot.sequence < CursorEventCapacity ? uint32_t(snapshot.sequence) : CursorEventCapacity;
    if (limit < snapshot.count) snapshot.count = limit;
    for (uint32_t i = 0; i < snapshot.count; ++i)
        snapshot.events[i] = CursorEvents[(snapshot.sequence - snapshot.count + i) % CursorEventCapacity];
    return snapshot;
}
// Every room the server has shown the client in this game, by level and tile
// position (RoomKey). The server makes a room when it first comes next to a
// player's, which is when it is shown: a room not in here has not been made
// that way yet. Emptied when the client's frame count starts again.
inline std::set<uint64_t> ShownRooms;
inline uint64_t RoomKey(int level, int tileX, int tileY) {
    return (uint64_t(uint8_t(level)) << 32) | (uint64_t(uint16_t(tileX)) << 16) | uint16_t(tileY);
}
inline Unit** const PlayerUnit = reinterpret_cast<Unit**>(0x7A6A70);
// D2Client's count of client frames: ClientSideGameLoop (0x44C790) adds one
// per frame at 0x44C7F0..0x44C806. A frame is one step of the game's logic,
// 25 a second at the stock rate; in single player the server steps in
// lockstep with it at whatever rate the game is set to run.
inline const uint32_t* const ClientFrame = reinterpret_cast<const uint32_t*>(0x7A0498);
// D2Client's tables of units announced by the game server. The redivivus name
// "ServerSide" means server-synchronized: this is client memory, present in
// TCP/IP games. Index [type][guid & 127], chained through Unit::hashNext.
inline Unit* (*const SyncedUnits)[128] = reinterpret_cast<Unit* (*)[128]>(0x7A5E70);
// Client-only units (local effects); same layout.
inline Unit* (*const LocalUnits)[128] = reinterpret_cast<Unit* (*)[128]>(0x7A5270);
inline uint8_t* const Difficulty = reinterpret_cast<uint8_t*>(0x7A060C);
inline BOOL* const ExpansionGame = reinterpret_cast<BOOL*>(0x7A04F4);
inline uint32_t* const UIFlags = reinterpret_cast<uint32_t*>(0x7A27C0);
const int UIFlagCount = 0x26;

// D2Common / D2Client functions (client copies of shared game logic).
// 0x455F20: ECX=panel, EDX=0 set / 1 reset / 2 toggle, stack(adjustMouse), RET 4.
// Reset skips the cross-panel dismiss scan (0x45393F..0x453946); it unregisters
// only the requested panel. Stash teardown (0x455DA8 -> 0x489EE0) also sends
// its close request and frees its images; inventory/belt rows have own handlers.
inline auto const SetUIFlag = reinterpret_cast<DWORD(__fastcall*)(int panel, int mode, DWORD adjustMouse)>(0x455F20);
// No arguments, EAX result, plain RET (or tail-call client unit lookup):
// 0x4B1620 checks interaction flag 0x7C0D29 and NPC GUID 0x7C0D25;
// 0x49E8B0 checks speech flag 0x7BF20A / GUID 0x7BF202, else an object speaker.
inline auto const GetInteractedNpc = reinterpret_cast<Unit*(__stdcall*)()>(0x4B1620);
inline auto const GetTextSpeaker = reinterpret_cast<Unit*(__stdcall*)()>(0x49E8B0);
// 0x4A0000 tests scrolling textbox pointer 0x7BF0A4, plain RET.
inline auto const IsScrollingTextActive = reinterpret_cast<BOOL(__stdcall*)()>(0x4A0000);
// 0x4A08C0: no arguments, preserves ESI/EDI, plain RET; invokes the native
// completion callback after freeing scrolling text, without opening Escape UI.
inline auto const DismissScrollingText = reinterpret_cast<int(__stdcall*)()>(0x4A08C0);
// 0x4A12EA..0x4A12F2 records GetTickCount; INPUT_TextDismiss (0x4A1782)
// requires 100 milliseconds since registration before dismissing text (wall time,
// or the game-paced clock of a deterministic run: GameTickCount).
inline const DWORD* const TextInputRegisteredAt = reinterpret_cast<const DWORD*>(0x7BF22C);
// 0x468990: no arguments, plain RET; checks leaving/death, then ECX=1 and tail-jumps
// to QUESTLOG_ToggleQuestScreen (0x4A3FE0), which preserves ESI and returns without stack arguments.
inline auto const ToggleQuestLog = reinterpret_cast<void(__stdcall*)()>(0x468990);
inline auto const GetCoords = reinterpret_cast<void(__stdcall*)(Unit*, POINT*)>(0x620870);
// Client shop eligibility: rejects quest/hammer items and vendor-owned stock.
// 0x62A130 reads one stack Unit* and returns with RET 4; no UI or server state.
inline auto const CanSellItem = reinterpret_cast<BOOL(__stdcall*)(Unit*)>(0x62A130);
// CalcRepairAllCost (0x62FE90..0x62FECF) checks durability in this order.
// All three functions take one Unit* on the stack and return with RET 4.
inline auto const CanRepairItem = reinterpret_cast<BOOL(__stdcall*)(Unit*)>(0x62E660);
inline auto const ItemHasDurability = reinterpret_cast<BOOL(__stdcall*)(Unit*)>(0x629930);
inline auto const ItemMaxDurability = reinterpret_cast<int(__stdcall*)(Unit*)>(0x625E00);
inline auto const GetUnitStat = reinterpret_cast<int32_t(__stdcall*)(Unit*, int stat, uint32_t layer)>(0x625480);
// Same raw accessor used by GetDiminishedStat (0x621740); stack args, RET 0xC.
inline auto const GetUnitStatRaw = reinterpret_cast<int32_t(__stdcall*)(Unit*, int stat, uint32_t layer)>(0x625500);
// Only output locals are written; RET 0x18 at 0x64537E.
inline auto const ResolveAnimationTransform = reinterpret_cast<void(__stdcall*)(Unit*, int* type, int* classId, int* mode, const char*, int)>(0x645270);
// ECX=unit, EDX=class; stack(mode,type,inventory), RET 0xC (0x620F2A..40).
// Inventory grid0 MUST already exist: the equipment resolver can allocate it.
inline auto const GetAnimationRecord = reinterpret_cast<AnimDataRecord*(__fastcall*)(Unit*, int classId, int mode, int type, Inventory*)>(0x66A9B0);
// TXT_AnimTbls_Get (0x611D20); missing-name fallback is root+0x404 (0x66AA02).
inline void* const* const AnimationTable = reinterpret_cast<void* const*>(0x96C8A4);
inline auto const GetBaseStat = reinterpret_cast<int32_t(__stdcall*)(void* statsEx, int stat, uint32_t layer)>(0x625350);
inline auto const GetUnitState = reinterpret_cast<uint32_t(__stdcall*)(Unit*, int state)>(0x639DF0);
inline auto const GetUnitName = reinterpret_cast<const wchar_t*(__fastcall*)(Unit*)>(0x464A60);
inline auto const GetLevelIdFromRoom = reinterpret_cast<int(__stdcall*)(Room1*)>(0x61A1B0);
inline auto const GetLevelsTxt = reinterpret_cast<uint8_t*(__stdcall*)(int levelId)>(0x61DB70);
inline auto const GetMonStatsTxt = reinterpret_cast<uint8_t*(__fastcall*)(int classId)>(0x451F80);
// 0x4833E0: ECX=class, EAX=row, plain RET; rejects class<0 or >=count.
// Native assumes *0x744304 and table+BC4 exist; caller must guard both first.
// Row = table+class*0xC4; count at data+BC8 (0x4833EC..0x4833FA).
inline auto const GetCharStatsInitial = reinterpret_cast<const CharStatsInitial*(__fastcall*)(int classId)>(0x4833E0);
// 0x451FE0..45201E: ECX=classId, EAX=row/null, plain RET; read-only lookup.
// Validates MonStats class index, signed MonStats+0x18 secondary index, then
// MonStats2 count; row = table+index*0x134. No unit/inventory resolution.
inline auto const GetMonStats2Geometry = reinterpret_cast<const MonStats2Geometry*(__fastcall*)(int classId)>(0x451FE0);
inline auto const GetSkillsTxtById = reinterpret_cast<SkillsTxt*(__fastcall*)(int skillId)>(0x45C4B0);
inline auto const GetItemsTxt = reinterpret_cast<uint8_t*(__stdcall*)(uint32_t classId)>(0x6335F0);
inline auto const GetObjectsTxt = reinterpret_cast<uint8_t*(__stdcall*)(int classId)>(0x640E90);
inline auto const GetSkillLevel = reinterpret_cast<int(__stdcall*)(Unit*, Skill*, BOOL applyBonus)>(0x6442A0);
inline auto const GetSkillByIdAndOwner = reinterpret_cast<Skill*(__fastcall*)(Unit*, int skillId, int ownerGuid)>(0x6439B0);
inline auto const CanUseSkill = reinterpret_cast<int(__fastcall*)(Unit*, Skill*)>(0x4D9FC0);
inline auto const PlayerCanBeInterrupted = reinterpret_cast<BOOL(__fastcall*)(Unit*, Skill*)>(0x464600);
// INVENTORY_GetEquipActionForBodySlot: what a click on a body slot would do
// with `item` on the cursor. 0 nothing (ITEMS_CheckBodyLocationFit says the
// item does not go there, or, unless skipRequirements, ITEM_CheckEquipRequirements
// says the unit cannot wear it); 1 into the empty slot; 5 swap with what is
// there; in the weapon hands also 2 and 7, a two-handed weapon against one or
// two held items, and 6, onto a stack. All four arguments on the stack (RET 0x10).
inline auto const EquipActionForBodySlot = reinterpret_cast<int32_t(__stdcall*)(Unit* unit, uint32_t bodyLoc, Unit* item, int skipRequirements)>(0x63DE60);
// The inventory screen's handlers for a click on a body slot, by body
// location 1..10 (ClickItemHandler reads the table at 0x49157A: player in
// ECX, inventory in EDX, the body location pushed, and the handler pops it).
// With an item on the cursor they ask the function above, send the request
// for its answer (0x1A, 0x1D, 0x1B, 0x1E) and take the item off the cursor.
inline auto const BodySlotClick = reinterpret_cast<uint32_t(__fastcall* const*)(Unit* player, Inventory* inventory, uint32_t bodyLoc)>(0x721E58);
// The cursor's mode, as GetItemType (0x468830) returns it: in 6 and 8 a click
// on a body slot uses the cursor on the item worn there instead (0x27, 0x4C).
inline auto const CursorMode = reinterpret_cast<const int32_t*>(0x7A6AF0);
// What the character screen shows as Defense, and what the hit roll
// (DAMAGE_RollAttackHit, 0x57D9B0) starts from. One stack argument, RET 4.
inline auto const GetDefense = reinterpret_cast<int32_t(__stdcall*)(Unit*)>(0x6223F0);
// Chance to block in percent, capped at 75, as the character screen shows it
// and DAMAGE_CheckBlockAndEvasion rolls it. Two stack arguments, RET 8.
inline auto const GetBlockRate = reinterpret_cast<int32_t(__stdcall*)(Unit*, BOOL expansion)>(0x622720);
// IsInMovingMode, 0x622D00: Unit* on stack, RET 4; used by the real block
// check (0x57E002). Reads player effective animation mode; no game-state mutation.
inline auto const IsInMovingMode = reinterpret_cast<BOOL(__stdcall*)(Unit*)>(0x622D00);
inline auto const SelectSkillLeft = reinterpret_cast<void(__stdcall*)(Unit*, int skillId, int ownerGuid)>(0x643BC0);
inline auto const SelectSkillRight = reinterpret_cast<void(__stdcall*)(Unit*, int skillId, int ownerGuid)>(0x643C50);
inline auto const ExecuteAction = reinterpret_cast<void(__fastcall*)(int action, Unit*, int a, int b, uint32_t unused)>(0x481030);
inline auto const SkillElemMin = reinterpret_cast<int(__stdcall*)(Unit*, int skillId, int level, BOOL mastery)>(0x644D50);
inline auto const SkillElemMax = reinterpret_cast<int(__stdcall*)(Unit*, int skillId, int level, BOOL mastery)>(0x644E40);
inline auto const SkillPhysMin = reinterpret_cast<int(__stdcall*)(Unit*, int skillId, int level, BOOL weapon)>(0x647BC0);
inline auto const SkillPhysMax = reinterpret_cast<int(__stdcall*)(Unit*, int skillId, int level, BOOL weapon)>(0x647D00);
inline auto const SkillManaCost = reinterpret_cast<int(__stdcall*)(int skillId, int level)>(0x6459F0);
inline auto const SkillToHit = reinterpret_cast<uint32_t(__stdcall*)(Unit*, int skillId, int level)>(0x6449F0);
inline auto const SkillCalc = reinterpret_cast<int(__stdcall*)(Unit*, int calcOffset, int skillId, int level)>(0x646CA0);
inline auto const AddRoomData = reinterpret_cast<void(__stdcall*)(void* act, int levelId, int tileX, int tileY, Room1* hint)>(0x61A070);
inline auto const GetLevelAndAlloc = reinterpret_cast<Level*(__stdcall*)(void* drlg, int levelId)>(0x642BB0);
inline auto const InitLevel = reinterpret_cast<void(__stdcall*)(Level*)>(0x6424A0);
// Collision bits at a world subtile, resolved through the room's loaded neighbours.
inline auto const CheckCollision = reinterpret_cast<uint32_t(__stdcall*)(Room1* room, int x, int y, uint32_t mask)>(0x64CB30);
// 0x64ED48..4D pushes mask, width, y, x, room. 0x64D9D7 purges 20 bytes, caller reads AX.
inline auto const ReadMissileWidthCollision = reinterpret_cast<uint16_t(__stdcall*)(const Room1*, int, int, int, uint32_t)>(0x64D9B0);
// 0x64FBA8..B6 passes room in ECX, x in EDX, y on the stack. 0x463759 purges 4 bytes, EAX is the room.
inline auto const FindNearbyRoom = reinterpret_cast<const Room1*(__fastcall*)(const Room1*, int, int)>(0x463740);
// Game.exe 1.14d: pickup branch 0x548C69 uses these with distance <= 4 and mask 0x804.
// Disassembly confirms stack arguments and RET 8 / RET 12, respectively.
inline auto const UnitDistance = reinterpret_cast<int(__stdcall*)(Unit*, Unit*)>(0x641530);
inline auto const InteractingCollision = reinterpret_cast<BOOL(__stdcall*)(Unit*, Unit*, int mask)>(0x622B50);
// 0x461906 pushes object then player, callee returns BOOL in EAX and RET 8.
inline auto const ObjectInInteractRange = reinterpret_cast<BOOL(__stdcall*)(Unit*, Unit*)>(0x623660);
inline auto const CoordsMapToScreen = reinterpret_cast<void(__stdcall*)(int* x, int* y)>(0x643260);

// Entry points with custom register contracts (assembly adapters in script_game.cpp).
BOOL MovePlayerTo(Unit* player, int x, int y, int action);
// Client-only game type getter 0x44DB30: no args, EAX result, plain RET.
int ClientGameType();
void UseBeltSlot(Unit* player, int slot, bool toMercenary);
void InteractWithUnit(Unit* player, Unit* target);
const wchar_t* LocaleString(uint16_t id);
void SendPacket(const void* bytes, size_t size);

// Read-only belt metadata and potion compatibility, used by native 0x63C600.
// Disassembly: 0x621F1A RET 4, 0x660D0C RET 12, 0x628A6B RET 8,
// and 0x62BB0C RET 4; all arguments are on the stack.
struct BeltsTxt {
    uint8_t index;           // 00
    uint8_t pad01[3];        // 01
    int32_t boxes;          // 04
    uint8_t slotRects[256]; // 08 sixteen 16-byte rectangles
};
static_assert(offsetof(BeltsTxt, boxes) == 4 && sizeof(BeltsTxt) == 264, "Belts.txt layout");
struct ItemsBeltTxt {
    uint8_t pad00[0x10F];    // 00
    uint8_t width;          // 10F
    uint8_t height;         // 110
    uint8_t pad111[0x131 - 0x111]; // 111
    uint8_t autoBelt;       // 131
};
static_assert(offsetof(ItemsBeltTxt, width) == 0x10F && offsetof(ItemsBeltTxt, height) == 0x110
    && offsetof(ItemsBeltTxt, autoBelt) == 0x131, "Items.txt belt fields");
inline auto const GetItemBeltType = reinterpret_cast<int32_t(__stdcall*)(Unit*)>(0x621ED0);
inline auto const GetBeltsTxt = reinterpret_cast<void(__stdcall*)(int32_t, int32_t, BeltsTxt*)>(0x660CB0);
inline auto const SamePotionKind = reinterpret_cast<BOOL(__stdcall*)(Unit*, Unit*)>(0x628A40);
inline auto const ItemBeltable = reinterpret_cast<int32_t(__stdcall*)(Unit*)>(0x62BAD0);
// Returns a legal automatic destination in the current client snapshot, or -1.
// Includes owned inventory, cursor, pending drink/column slide and leave guards.
int AutomaticBeltSlot(Unit* player, uint32_t itemGuid);

// Helpers.
void StopMissileScanTrace();
// Disarms game.begin_send_trace (script_game.cpp).
void StopSendTrace();
Unit* Player();
Unit* FindUnit(uint32_t type, uint32_t guid);
bool Position(Unit* unit, double& x, double& y);
bool SaveAndExit();
Room1* UnitRoom(Unit* unit);
int UnitLevelId(Unit* unit);
inline uint16_t SkillId(const Skill* skill) { return skill && skill->txt ? *reinterpret_cast<const uint16_t*>(skill->txt) : 0xFFFF; }
inline bool IsTown(int levelId) { return levelId == 1 || levelId == 40 || levelId == 75 || levelId == 103 || levelId == 109; }
inline bool UIOpen(int id) { return id >= 0 && id < UIFlagCount && UIFlags[id] != 0; }
// A leave was requested (D2CLIENT_ExitVar2) or the game loop is stopping (ExitVar3).
inline bool LeavingGame() { return *reinterpret_cast<BOOL*>(0x7A0674) || *reinterpret_cast<BOOL*>(0x7A0620); }

}
