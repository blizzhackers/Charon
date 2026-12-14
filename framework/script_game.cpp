/**
 * Lua `game` module: read-only inspection of the client's world.
 *
 * Units are returned as snapshot tables keyed by (type, id); scripts never hold
 * pointers, so a unit that disappears simply stops being returned. Only client
 * memory is read (see headers/script_game.h).
 */
#include "headers/common.h"
#include "headers/script_game.h"
#include "headers/script_missile_collision.h"
#include "headers/script_bolt_arrivals.h"
#include "headers/script_missile_scan_trace.h"
#include "headers/script_map_cache.h"
#include "headers/script_motion.h"
#include "headers/script_player_path.h"
#include "headers/script_monster_motion.h"
#include "headers/script_host.h"
#include "headers/script_command_trace.h"
#include "headers/script_inventory.h"
#include "headers/script_monster_value.h"
#include "headers/utilities.h"
#include "headers/player_count.h"
#include "headers/attack_probability.h"
#include "headers/cast_animation.h"
#include "headers/hook.h"
#include <cmath>
#include <cstring>
#include <utility>
#include "headers/script_send_trace.h"

// GameLoop.cpp: the game-paced clock the sender reads at 0x478385.
DWORD __stdcall _senderClock();
extern "C" IMAGE_DOS_HEADER __ImageBase;

namespace Game {

namespace {

// --- The sender trace (headers/script_send_trace.h has the sender's contract) ---
// Three call sites are patched while a trace is armed and restored on close,
// so with no trace the sender runs exactly as it does without this code:
//   0x478350 entry (the 9-byte prologue; nothing branches into it: the only
//            xrefs are the 13 typed wrappers' calls to 0x478350 itself),
//   0x478385 the clock call (Charon's CALL _senderClock; NOP from GameLoop.cpp),
//   0x478525 the call to 0x52AE50 (stack arguments size, 1, bytes; RET 0xC at
//            0x52AE5F/0x52AE9D/0x52AEAC) made only on the send path.
constexpr DWORD SenderEntry = 0x478350, SenderRejoin = 0x478359, SenderClockCall = 0x478385,
    SenderTransportCall = 0x478525, SenderTransport = 0x52AE50;
constexpr BYTE SenderStockEntry[] = {0x55,0x8B,0xEC,0x81,0xEC,0x04,0x02,0x00,0x00};
constexpr BYTE SenderStockTransport[] = {0xE8,0x26,0x29,0x0B,0x00};
const uint8_t* const SenderLastBuffer = reinterpret_cast<const uint8_t*>(0x7BB3B8); // 512 bytes
const uint32_t* const SenderLastTick = reinterpret_cast<const uint32_t*>(0x7BB5B8);
// The client's D2GS totals: bumped after 0x52AE50 accepts (0x47852E, 0x478534) and by
// the direct senders 0x67..0x6D (0x477D94 .. 0x47830E), so not the sender's alone.
const uint32_t* const SenderBytesSent = reinterpret_cast<const uint32_t*>(0x7A6AF8);
const uint32_t* const SenderPacketsSent = reinterpret_cast<const uint32_t*>(0x7A6B00);
DWORD senderRejoin = SenderRejoin;
DWORD senderTransport = SenderTransport;
DWORD senderTraceThread = 0;

struct ClientSendSource {
    static uint32_t Thread() { return GetCurrentThreadId(); }
    static bool Install();
    static void Uninstall();
    static void ReadState(SendTraceState& state) {
        state.lastTick = *SenderLastTick;
        state.packetsSent = *SenderPacketsSent;
        state.bytesSent = *SenderBytesSent;
        state.frame = *ClientFrame;
        state.game = Scripting::CurrentGameId();
        std::memcpy(state.last,SenderLastBuffer,SendBufferSize);
    }
};
using ClientSendTrace = SendTrace<ClientSendSource>;

bool InCharon(uint32_t address) {
    const auto base = reinterpret_cast<uintptr_t>(&__ImageBase);
    const auto* nt = reinterpret_cast<const IMAGE_NT_HEADERS*>(base + __ImageBase.e_lfanew);
    return address >= base && address - base < nt->OptionalHeader.SizeOfImage;
}

// At the sender's entry: the caller's EBP is the first frame of the chain
// (the typed wrappers and Charon's own code keep frame pointers). Each step is
// kept inside this thread's stack and must climb it, or the walk stops.
void __stdcall SendTraceEnter(uint32_t size, const uint8_t* bytes, uint32_t caller, uint32_t frameBase) noexcept {
    const uint32_t thread = GetCurrentThreadId();
    if (thread != senderTraceThread) {
        ClientSendTrace::recorder.Enter(thread,0,0,nullptr,0,nullptr,0,0,nullptr,0,0);
        return;
    }
    const NT_TIB* tib = reinterpret_cast<const NT_TIB*>(NtCurrentTeb());
    const auto low = reinterpret_cast<uintptr_t>(&size), high = reinterpret_cast<uintptr_t>(tib->StackBase);
    uint32_t frames[SendTraceFrames] = {};
    uint32_t count = 0;
    uint32_t mask = InCharon(caller) ? 1u : 0u;
    uintptr_t frame = frameBase;
    while (count < SendTraceFrames && frame >= low && frame + 8 <= high && !(frame & 3)) {
        const uint32_t returned = reinterpret_cast<const uint32_t*>(frame)[1];
        const uintptr_t next = reinterpret_cast<const uint32_t*>(frame)[0];
        if (InCharon(returned)) mask |= 1u << (count + 1);
        frames[count++] = returned;
        if (next <= frame) break;
        frame = next;
    }
    const auto base = uint32_t(reinterpret_cast<uintptr_t>(&__ImageBase));
    for (uint32_t i = 0; i <= count; ++i) {
        if (!((mask >> i) & 1)) continue;
        if (i) frames[i - 1] -= base;
        else caller -= base;
    }
    ClientSendTrace::recorder.Enter(thread,Scripting::CurrentGameId(),*ClientFrame,bytes,size,
        SenderLastBuffer,*SenderLastTick,caller,frames,count,mask);
}

void __stdcall SendTraceExit() noexcept { ClientSendTrace::recorder.Exit(GetCurrentThreadId()); }

// Replaces the call at 0x478385: the same clock, kept for the open row.
// stdcall: EBX, ESI, EDI and EBP are kept, as the sender needs at 0x47838B.
DWORD __stdcall SenderClockTraced() {
    const DWORD clock = _senderClock();
    ClientSendTrace::recorder.Clock(GetCurrentThreadId(),clock);
    return clock;
}

// Replaces the call at 0x478525: reaching it is the send decision.
DWORD __stdcall SenderTransportTraced(uint32_t size, int one, BYTE* bytes) {
    ClientSendTrace::recorder.Reached(GetCurrentThreadId());
    const DWORD accepted = reinterpret_cast<DWORD(__stdcall*)(uint32_t,int,BYTE*)>(senderTransport)(size,one,bytes);
    ClientSendTrace::recorder.Transported(GetCurrentThreadId(),accepted != 0);
    return accepted;
}

// The stock function from its first instruction: the relocated prologue, then
// back at 0x478359. Called with the bytes as its one argument; RET 4 there.
__declspec(naked) void SenderBody() {
    __asm {
        push ebp
        mov ebp, esp
        sub esp, 0x204
        jmp dword ptr [senderRejoin]
    }
}

// 0x478350 while armed: [esp] the caller's return, [esp+4] the bytes, EDI the
// size. Registers and flags are as the stock entry sees them when the body
// runs, and as the body left them when this returns (RET 4, as the stock).
__declspec(naked) void SenderEntryTraced() {
    __asm {
        pushfd
        pushad
        mov eax, esp
        push ebp                    // frame chain
        push dword ptr [eax+36]     // caller's return
        push dword ptr [eax+40]     // bytes
        push edi                    // size
        call SendTraceEnter
        popad
        popfd
        push dword ptr [esp+4]
        call SenderBody
        pushfd
        pushad
        call SendTraceExit
        popad
        popfd
        ret 4
    }
}

bool CallTargets(DWORD site, DWORD target) {
    const auto* slot = reinterpret_cast<const BYTE*>(site);
    DWORD displacement;
    std::memcpy(&displacement,slot+1,sizeof(displacement));
    return *slot == ASM::CALL && site+5+displacement == target;
}

bool StockAt(DWORD site, const BYTE* bytes, DWORD length) {
    if (std::memcmp(reinterpret_cast<const void*>(site),bytes,length)) return false;
    for (DWORD i = 0; i < length; ++i) {
        const auto saved = OriginalBytes.find(site+i);
        if (saved != OriginalBytes.end() && saved->second != bytes[i]) return false;
    }
    return true;
}

bool ClientSendSource::Install() {
    if (!StockAt(SenderEntry,SenderStockEntry,sizeof(SenderStockEntry)) ||
        !StockAt(SenderTransportCall,SenderStockTransport,sizeof(SenderStockTransport)) ||
        !CallTargets(SenderClockCall,reinterpret_cast<DWORD>(&_senderClock)) ||
        reinterpret_cast<const BYTE*>(SenderClockCall)[5] != ASM::NOP)
        return false;
    senderTraceThread = GetCurrentThreadId();
    MemoryPatch(SenderClockCall) << CALL(SenderClockTraced) << BYTES(ASM::NOP, 1);
    MemoryPatch(SenderTransportCall) << CALL(SenderTransportTraced);
    MemoryPatch(SenderEntry) << JUMP(SenderEntryTraced);
    return true;
}

void ClientSendSource::Uninstall() {
    // Entry first: no new call can open a row while the other two are put back.
    if (*reinterpret_cast<const BYTE*>(SenderEntry) == ASM::JUMP) MemoryPatch(SenderEntry) << REVERT(5);
    if (CallTargets(SenderTransportCall,reinterpret_cast<DWORD>(&SenderTransportTraced)))
        MemoryPatch(SenderTransportCall) << REVERT(sizeof(SenderStockTransport));
    if (CallTargets(SenderClockCall,reinterpret_cast<DWORD>(&SenderClockTraced)))
        MemoryPatch(SenderClockCall) << CALL(_senderClock) << BYTES(ASM::NOP, 1);
    senderTraceThread = 0;
}

} // namespace

void StopSendTrace() { ClientSendTrace::Stop(); }

namespace {

constexpr DWORD MissileScanCall = 0x4D32EB;
constexpr BYTE MissileScanStockBytes[] = {0xE8,0xC0,0xE9,0x16,0x00};
DWORD missileScanOriginal = 0x641CB0;
DWORD missileScanThread = 0;

struct ClientMissileScanSource {
    static uint64_t CurrentGame() { return Scripting::CurrentGameId(); }
    static bool Install();
    static void Uninstall();
};
using ClientMissileScanTrace = MissileScanTrace<ClientMissileScanSource>;

// The six caller slots are (post-move room, x, y, filter, context, width).
struct MissileScanArguments {
    const Room1* room;    // 00 native post-move anchor
    int x, y;             // 04/08 zero-extended saved-cell coordinates
    const void* filter;   // 0C native mode-table callback
    const void* context;  // 10 handler's callback context
    int width;            // 14 native GetUnitSizeX result
};
static_assert(sizeof(MissileScanArguments) == 0x18 && offsetof(MissileScanArguments,room) == 0 &&
    offsetof(MissileScanArguments,x) == 4 && offsetof(MissileScanArguments,y) == 8 &&
    offsetof(MissileScanArguments,width) == 0x14,
    "six 0x641CB0 stack words");

void __stdcall FreezeClientMissileScan(void* storage, const Unit* missile, int index, int count,
    const MissileScanArguments* arguments) noexcept {
    auto& event = *new (storage) MissileScanEvent{};
    const auto scope = ClientMissileScanTrace::ring.Scope();
    if (scope.game && GetCurrentThreadId() == missileScanThread && scope.game == Scripting::CurrentGameId())
        FreezeMissileScan(event,*missile,*PlayerUnit,arguments->room,*ClientFrame,index,count,
            arguments->x,arguments->y,arguments->width);
}

void __stdcall RecordClientMissileScan(MissileScanEvent* event, const Unit* returned) noexcept {
    if (!event->captured) return;
    // 0x4D32F8 will dereference this same returned actor. Other pointers
    // were read ahead of the original call and none survive in the record.
    event->returned = FreezeMissileScanActor(returned);
    ClientMissileScanTrace::ring.Append(*event);
}

enum : int { MissileScanEventBytes = sizeof(MissileScanEvent) };
static_assert(LightningUniqueMissile == 195 && offsetof(Unit,classId) == 4,
    "class selector in the scanner thunk");

// 0x4D32EB: caller ESI=missile, EBX=zero-based index, [EBP-0xC]=count.
// 0x641CB0 returns EAX and purges 0x18 at 0x641CC2/0x641ED6/0x641EE1.
// Preserve both register/flag boundaries around the observer. Forward
// non-195 calls by tail jump while the diagnostic is armed.
__declspec(naked) void ClientMissileScanCall() {
    __asm {
        pushfd
        cmp dword ptr [esi+4], 195
        jne stock
        sub esp, MissileScanEventBytes
        pushad
        lea eax, [esp+32] // stack event
        lea ecx, [esp+MissileScanEventBytes+40] // original argument 1
        push ecx
        push dword ptr [ebp-0Ch]
        push ebx
        push esi
        push eax
        call FreezeClientMissileScan
        popad
        push dword ptr [esp+MissileScanEventBytes]
        popfd

        // Duplicate arg6..arg1 in order. Each PUSH shifts the next
        // original argument into the same displacement.
        push dword ptr [esp+MissileScanEventBytes+28]
        push dword ptr [esp+MissileScanEventBytes+28]
        push dword ptr [esp+MissileScanEventBytes+28]
        push dword ptr [esp+MissileScanEventBytes+28]
        push dword ptr [esp+MissileScanEventBytes+28]
        push dword ptr [esp+MissileScanEventBytes+28]
        call dword ptr [missileScanOriginal]
        pushfd
        pushad
        lea ecx, [esp+36]
        push eax
        push ecx
        call RecordClientMissileScan
        popad
        popfd
        lea esp, [esp+MissileScanEventBytes+4]
        ret 18h
    stock:
        popfd
        jmp dword ptr [missileScanOriginal]
    }
}

bool ClientMissileScanSource::Install() {
    if (std::memcmp(reinterpret_cast<const void*>(MissileScanCall),MissileScanStockBytes,sizeof(MissileScanStockBytes)))
        return false;
    for (DWORD i = 0; i < sizeof(MissileScanStockBytes); ++i) {
        const auto saved = OriginalBytes.find(MissileScanCall+i);
        if (saved != OriginalBytes.end() && saved->second != MissileScanStockBytes[i]) return false;
    }
    missileScanThread = GetCurrentThreadId();
    MemoryPatch(MissileScanCall) << CALL(ClientMissileScanCall);
    return true;
}

void ClientMissileScanSource::Uninstall() {
    missileScanThread = 0;
    const auto* slot = reinterpret_cast<const BYTE*>(MissileScanCall);
    DWORD displacement;
    std::memcpy(&displacement,slot+1,sizeof(displacement));
    if (*slot == ASM::CALL && MissileScanCall+5+displacement == reinterpret_cast<DWORD>(ClientMissileScanCall))
        MemoryPatch(MissileScanCall) << REVERT(sizeof(MissileScanStockBytes));
}

} // namespace

void StopMissileScanTrace() { ClientMissileScanTrace::Stop(); }

// Shared client MonStats row lookup; 0x621371..85 validates this same table/stride.
const uint8_t* MonStatsRow(int classId) {
    const uint8_t* data = *reinterpret_cast<uint8_t* const*>(0x744304);
    const int count = data ? *reinterpret_cast<const int*>(data+0xA80) : 0;
    const uint8_t* table = data ? *reinterpret_cast<uint8_t* const*>(data+0xA78) : nullptr;
    return table && classId >= 0 && classId < count ? table+size_t(classId)*0x1A8 : nullptr;
}

int ClientGameType() {
    return reinterpret_cast<int(*)()>(0x44DB30)();
}

BOOL MovePlayerTo(Unit* player, int x, int y, int action) {
    // New ground clicks clear queued interactions in 0x4621D0 before moving;
    // otherwise 0x481030 suppresses location movement while action 0x13 remains.
    // 0x45C470: ECX=player, plain RET; clears only PlayerData 0x150..0x15C.
    CancelQueuedInteraction(player, reinterpret_cast<void(__fastcall*)(Unit*)>(0x45C470));
    // CLIENT_MovePlayerToPosition: EDI=player, CX=x, AX=y, stack(action), RET 4.
    const DWORD function = 0x461840;
    BOOL result;
    __asm {
        push edi
        mov edi, player
        mov ecx, x
        mov eax, y
        push action
        call function
        mov result, eax
        pop edi
    }
    return result;
}

void UseBeltSlot(Unit* player, int slot, bool toMercenary) {
    // ClickBeltRight: ECX=inventory, EDX=player, EAX=to mercenary, stack(slot), RET 4.
    const DWORD function = 0x498A90;
    Inventory* inventory = player->inventory;
    const DWORD merc = toMercenary ? 1 : 0;
    __asm {
        mov ecx, inventory
        mov edx, player
        mov eax, merc
        push slot
        call function
    }
}

void InteractWithUnit(Unit* player, Unit* target) {
    // PLAYER_InteractWithUnitByType: EAX=input context, stack(type, guid), RET 8.
    // The click-on-a-unit path: approaches when out of range, applies the
    // client's range and line-of-sight rules, then interacts.
    const DWORD function = 0x461DC0;
    InputContext context = {};
    context.flags = 0x01 | 0x04 | 0x40; // left button, initial press, run
    context.player = player;
    context.target = target;
    double x = 0, y = 0;
    Position(target, x, y);
    context.x = (int32_t)x;
    context.y = (int32_t)y;
    context.moveAction = 3;     // run to location
    context.unitMoveAction = 4; // run to unit
    context.skill = player->skills ? player->skills->left : nullptr;
    InputContext* pContext = &context;
    const uint32_t targetType = target->type, targetGuid = target->guid;
    __asm {
        mov eax, pContext
        push targetGuid
        push targetType
        call function
    }
}

const wchar_t* LocaleString(uint16_t id) {
    // GetLocaleString reads the id from the full ECX; pass it zero-extended.
    auto getter = reinterpret_cast<const wchar_t*(__fastcall*)(uint32_t)>(0x524A30);
    return getter(id);
}

void SendPacket(const void* bytes, size_t size) {
    clientSendPacket(reinterpret_cast<char*>(const_cast<void*>(bytes)), size);
}

Unit* Player() {
    Unit* player = *PlayerUnit;
    return player && player->path ? player : nullptr;
}

Unit* FindUnit(uint32_t type, uint32_t guid) {
    if (type >= UnitTypeCount) return nullptr;
    Unit* player = Player();
    if (type == UnitType::Player && player && player->guid == guid) return player;
    // D2Client resolves missile IDs in its local-effects table (0x4639D0),
    // and other world IDs in the server-synchronized client table.
    Unit** table = type == UnitType::Missile ? LocalUnits[type] : SyncedUnits[type];
    for (Unit* unit = table[guid & 127]; unit; unit = unit->hashNext) {
        if (unit->guid == guid && unit->type == type) return unit;
    }
    return nullptr;
}

static bool HasDynamicPath(const Unit* unit) {
    return unit->type == UnitType::Player || unit->type == UnitType::Monster || unit->type == UnitType::Missile;
}

bool Position(Unit* unit, double& x, double& y) {
    if (!unit || !unit->path) return false;
    if (HasDynamicPath(unit)) {
        const DynamicPath* path = static_cast<DynamicPath*>(unit->path);
        x = path->x / 65536.0;
        y = path->y / 65536.0;
    }
    else {
        const StaticPath* path = static_cast<StaticPath*>(unit->path);
        x = path->x;
        y = path->y;
    }
    return true;
}

Room1* UnitRoom(Unit* unit) {
    if (!unit || !unit->path) return nullptr;
    return HasDynamicPath(unit) ? static_cast<DynamicPath*>(unit->path)->room : static_cast<StaticPath*>(unit->path)->room;
}

int UnitLevelId(Unit* unit) {
    Room1* room = UnitRoom(unit);
    if (!room || !room->room2 || !room->room2->level) return 0;
    return room->room2->level->id;
}

}

namespace ScriptGame {

using namespace Game;

namespace {

const char* TypeNames[UnitTypeCount] = { "player", "monster", "object", "missile", "item", "warp" };
const char* ClassNames[7] = { "amazon", "sorceress", "necromancer", "paladin", "barbarian", "druid", "assassin" };
const char* UINames[UIFlagCount] = {
    "game", "inventory", "character", "skill_select", "skill_tree", "chat", "new_stats", "new_skills",
    "npc_menu", "escape_menu", "automap", "config", "npc_shop", "hold_alt", "repair", "quests",
    "quest_scroll", "quest_log", "no_draw", "hireables", "waypoint", "mini_panel", "party", "trade",
    "message_log", "stash", "cube", "steeg_stone", "guild_vault", "ui_29", "ui_30", "belt_rows",
    "ui_32", "help", "help_button", "hire_icons", "merc_inventory", "recipe_scroll",
};

enum Stat { StrengthStat = 0, EnergyStat = 1, DexterityStat = 2, VitalityStat = 3, StatPoints = 4, SkillPoints = 5,
    LifeStat = 6, MaxLifeStat = 7, ManaStat = 8, MaxManaStat = 9, StaminaStat = 10, MaxStaminaStat = 11,
    LevelStat = 12, ExperienceStat = 13, GoldStat = 14, StashGoldStat = 15 };

Unit* RequirePlayer() {
    Unit* player = Player();
    if (!player) throw Script::Error("not in game");
    return player;
}

uint32_t ArgType(lua_State* L, int index) {
    if (lua_type(L, index) == LUA_TSTRING) {
        const std::string name = Script::ArgString(L, index);
        for (uint32_t t = 0; t < UnitTypeCount; ++t) {
            if (name == TypeNames[t]) return t;
        }
        throw Script::Error("unknown unit type '" + name + "'");
    }
    const int type = Script::ArgInt(L, index);
    if (type < 0 || type >= UnitTypeCount) throw Script::Error("unit type out of range");
    return (uint32_t)type;
}

Unit* ArgUnit(lua_State* L, int index) {
    const uint32_t type = ArgType(L, index);
    const double guid = Script::ArgNumber(L, index + 1);
    if (!std::isfinite(guid) || guid < 0 || guid > 4294967295.0 || std::floor(guid) != guid)
        throw Script::Error("unit id must be an unsigned 32-bit integer");
    return FindUnit(type, (uint32_t)guid);
}

int GameAnimation(lua_State* L) {
    Unit* unit = ArgUnit(L, 1);
    if (!unit || (unit->type != UnitType::Player && unit->type != UnitType::Monster)) return 0;
    const AnimDataRecord* record = unit->animationData;
    if (!record || record->frames <= 0) return 0;
    // Freeze playback, record and target identity before any allocating Lua call.
    const AnimDataRecord snapshot = *record;
    const bool sequence = unit->animationSequence != nullptr;
    const int phase = unit->animationPhase, speed = unit->animationSpeed, cycle = unit->animationCycle;
    const int action = unit->animationAction;
    const int sequencePhase = unit->sequencePhase, sequenceCycle = unit->sequenceCycle;
    const uint32_t sequenceSpeed = unit->sequenceSpeed, sequenceMode = unit->sequenceMode;
    const bool ordinaryValid = !sequence && snapshot.frames <= 144 &&
        speed > 0 && cycle > 0 && phase >= 0 && phase < cycle;
    const AnimationAttackTarget target = CaptureAnimationAttackTarget(unit, ordinaryValid, FindUnit);
    lua_newtable(L);
    Script::SetField(L, "phase256", phase);
    Script::SetField(L, "speed256", speed);
    Script::SetField(L, "record_frames", snapshot.frames);
    Script::SetField(L, "sequence", sequence);
    Script::SetField(L, "ordinary_valid", ordinaryValid);
    Script::SetField(L, "action_kind", action);
    if (target.eligible) {
        Script::SetField(L, "attack_target_known", target.known);
        if (target.known) {
            Script::SetField(L, "attack_target_type", int(target.type));
            Script::SetField(L, "attack_target_id", double(target.id));
        }
    }
    if (sequence) {
        Script::SetField(L, "sequence_phase256", sequencePhase);
        Script::SetField(L, "sequence_speed256", double(sequenceSpeed));
        Script::SetField(L, "sequence_cycle256", sequenceCycle);
        Script::SetField(L, "sequence_remaining256", cycle);
        Script::SetField(L, "sequence_mode", double(sequenceMode));
        return 1;
    }
    Script::SetField(L, "cycle256", cycle);
    lua_newtable(L);
    int index = 0;
    for (int frame = 0; frame < snapshot.frames && frame < 144; ++frame) {
        const int kind = snapshot.markers[frame];
        if (!kind) continue;
        lua_newtable(L);
        Script::SetField(L, "frame", frame);
        Script::SetField(L, "kind", kind);
        lua_rawseti(L, -2, ++index);
    }
    lua_setfield(L, -2, "markers");
    return 1;
}

int CastAnimationUnavailable(lua_State* L, const char* reason) {
    lua_pushnil(L);
    lua_pushstring(L, reason);
    return 2;
}

int GameCastAnimation(lua_State* L) {
    const int skillId = Script::ArgInt(L, 1);
    const int ownerGuid = Script::OptInt(L, 2, -1);
    if (skillId < 0 || ownerGuid < -1) throw Script::Error("skill id or owner out of range");
    // Only these client rows/handlers have been verified for ordinary SC.
    if (skillId != 36 && skillId != 38 && skillId != 42 && skillId != 44 &&
        skillId != 48 && skillId != 219 && skillId != 220)
        return CastAnimationUnavailable(L, "unsupported_skill");
    Unit* player = Player();
    if (!player || !player->stats) return CastAnimationUnavailable(L, "no_player");
    if (LeavingGame()) return CastAnimationUnavailable(L, "leaving_game");
    if (player->type != UnitType::Player || player->classId != 1)
        return CastAnimationUnavailable(L, "unsupported_class");
    Skill* skill = GetSkillByIdAndOwner(player, skillId, ownerGuid);
    if (!skill || !skill->txt) return CastAnimationUnavailable(L, "skill_not_owned");
    const auto* txt = reinterpret_cast<const SkillAnimationTxt*>(skill->txt);
    if (skill->mode != 10 || txt->mode != 10 || txt->clientStart != 0 ||
        (txt->clientDo != 0 && txt->clientDo != 23 && txt->clientDo != 25))
        return CastAnimationUnavailable(L, "unsupported_animation");
    if (player->flagsEx & 8) return CastAnimationUnavailable(L, "transformed");
    int type = int(player->type), classId = player->classId, mode = skill->mode;
    ResolveAnimationTransform(player, &type, &classId, &mode, __FILE__, __LINE__);
    if (type != 0 || classId != 1 || mode != 10)
        return CastAnimationUnavailable(L, "transformed");
    Inventory* inventory = player->inventory;
    if (!ExistingBodySlots(inventory))
        return CastAnimationUnavailable(L, "inventory_unavailable");
    const auto* root = static_cast<const uint8_t*>(*AnimationTable);
    if (!root) return CastAnimationUnavailable(L, "animation_unavailable");
    const AnimDataRecord* record = GetAnimationRecord(player, classId, mode, type, inventory);
    if (!record || reinterpret_cast<const uint8_t*>(record) == root + 0x404)
        return CastAnimationUnavailable(L, "animation_unavailable");
    // All live reads end before the first Lua allocation; finalizers can act.
    const AnimDataRecord snapshot = *record;
    const int fcr = GetUnitStatRaw(player, 105, 0);
    CastAnimation::Timing timing = {};
    if (!CastAnimation::Calculate(snapshot.frames, snapshot.speed, fcr, timing))
        return CastAnimationUnavailable(L, "unsupported_timing");
    lua_newtable(L);
    Script::SetField(L, "record_frames", snapshot.frames);
    Script::SetField(L, "base_speed256", snapshot.speed);
    Script::SetField(L, "speed256", timing.speed256);
    Script::SetField(L, "cycle256", timing.cycle256);
    Script::SetField(L, "client_passes", timing.clientPasses);
    Script::SetField(L, "fcr", fcr);
    Script::SetField(L, "effective_fcr", timing.effectiveFcr);
    lua_newtable(L);
    int index = 0;
    for (int frame = 0; frame < snapshot.frames; ++frame) {
        const int kind = snapshot.markers[frame];
        if (!kind) continue;
        lua_newtable(L);
        Script::SetField(L, "frame", frame);
        Script::SetField(L, "kind", kind);
        lua_rawseti(L, -2, ++index);
    }
    lua_setfield(L, -2, "markers");
    return 1;
}

int GameMotion(lua_State* L) {
    MotionSnapshot snapshot = {};
    MotionProvenance provenance = {};
    {
        Unit* player = *PlayerUnit;
        const char* reason = LeavingGame() ? "leaving_game" :
            CaptureMotion(player, *ClientFrame, FindUnit, snapshot);
        if (reason) {
            lua_pushnil(L);
            lua_pushstring(L, reason);
            return 2;
        }
        provenance = {Scripting::CurrentGameId(), ScriptMap::CollisionRevision(), UnitLevelId(player)};
    }
    // From here onward only frozen POD is read, including target identity.
    PushMotionSnapshot(L, snapshot, &provenance);
    return 1;
}

int32_t ClientMovementStepScale() {
    // 0x44DB10 loads this signed scale for native movement advances.
    return *reinterpret_cast<const int32_t*>(0x7A04C4);
}

int GameMonsterMotion(lua_State* L) {
    return ReadAndPushMonsterMotion(L,[](uint32_t id, int limit, MonsterMotionSnapshot& snapshot) -> const char* {
        if (LeavingGame()) return "leaving_game";
        Unit* player = Player();
        const uint64_t gameId = Scripting::CurrentGameId();
        if (!player || !gameId) return "not_in_game";
        Unit* unit = FindUnit(UnitType::Monster,id);
        return CaptureMonsterMotion(unit,id,gameId,*ClientFrame,player->act,UnitLevelId(player),ClientMovementStepScale(),limit,
            [unit](int& type,int& classId,int& mode) {
                ResolveAnimationTransform(unit,&type,&classId,&mode,__FILE__,__LINE__);
            },snapshot);
    });
}

int GamePlayerPath(lua_State* L) {
    return ReadAndPushPlayerPath(L, [](PlayerPathCapture& snapshot) -> const char* {
        if (LeavingGame()) return "leaving_game";
        return CapturePlayerPath(Player(),Scripting::CurrentGameId(),*ClientFrame,ClientMovementStepScale(),
            [](const Unit* player) { return GetUnitStatRaw(const_cast<Unit*>(player),StaminaStat,0); },snapshot);
    });
}

std::string WideToUtf8(const wchar_t* text, size_t limit = 256) {
    return text ? Script::Narrow(std::wstring(text, wcsnlen(text, limit))) : std::string();
}

bool IsDead(const Unit* unit) {
    if (unit->flags & 0x10000) return true;
    if (unit->type == UnitType::Monster) return unit->mode == 0 || unit->mode == 12;
    if (unit->type == UnitType::Player) return unit->mode == 0 || unit->mode == 17;
    return false;
}

void PushMonster(lua_State* L, Unit* unit) {
    const MonsterData* data = static_cast<MonsterData*>(unit->data);
    const bool dead = IsDead(unit);
    Script::SetField(L, "alive", !dead);
    const int life = GetUnitStat(unit, LifeStat, 0), maxLife = GetUnitStat(unit, MaxLifeStat, 0);
    Script::SetField(L, "life", life);
    Script::SetField(L, "max_life", maxLife);
    Script::SetField(L, "life_percent", maxLife > 0 ? 100.0 * life / maxLife : 0.0);
    Script::SetField(L, "mercenary", (unit->flags & 0x200) != 0);
    Script::SetField(L, "attackable", !dead && (unit->flags & 4) != 0);
    if (!data) return;
    const uint8_t type = (uint8_t)data->typeFlags;
    Script::SetField(L, "superunique", (type & 0x02) != 0);
    Script::SetField(L, "champion", (type & 0x04) != 0);
    Script::SetField(L, "unique", (type & 0x08) != 0);
    Script::SetField(L, "minion", (type & 0x10) != 0);
    Script::SetField(L, "owner", double(data->ownerGuid));
    if (data->monStats) {
        const uint8_t flags0 = data->monStats[0x0C], flags1 = data->monStats[0x0D];
        Script::SetField(L, "boss", (flags0 & 0x40) != 0);
        Script::SetField(L, "npc", (flags1 & 0x01) != 0);
        Script::SetField(L, "interactable", (flags1 & 0x02) != 0);
        Script::SetField(L, "undead", (flags1 & 0x18) != 0);
        Script::SetField(L, "demon", (flags1 & 0x20) != 0);
        Script::SetField(L, "killable", (flags1 & 0x80) != 0);
        Script::SetField(L, "ranged", (data->monStats[0x0F] & 0x10) != 0);
    }
    lua_newtable(L);
    int count = 0;
    for (uint8_t enchant : data->enchants) {
        if (enchant) {
            lua_pushinteger(L, enchant);
            lua_rawseti(L, -2, ++count);
        }
    }
    lua_setfield(L, -2, "enchants");
}

// Objects.txt row facts. The game bounds class ids below 0x23D and marks waypoints with subclass 0x40.
void PushObjectTxt(lua_State* L, const uint8_t* txt) {
    Script::SetField(L, "code", std::string(reinterpret_cast<const char*>(txt), strnlen(reinterpret_cast<const char*>(txt), 64)));
    Script::SetField(L, "door", txt[0x13A] != 0);
    Script::SetField(L, "shrine", (txt[0x167] & 1) != 0);
    Script::SetField(L, "waypoint", (txt[0x167] & 0x40) != 0);
    Script::SetField(L, "subclass", int(txt[0x167]));
    Script::SetField(L, "operate", int(txt[0x1B3]));
    Script::SetField(L, "open_warp", txt[0x1B8] != 0);
}

void PushObject(lua_State* L, Unit* unit) {
    const uint8_t* data = static_cast<const uint8_t*>(unit->data);
    const uint8_t* txt = data ? *reinterpret_cast<uint8_t* const*>(data) : nullptr;
    const int shrine = ShrineCode(unit);
    if (txt) PushObjectTxt(L, txt);
    if (shrine >= 0) Script::SetField(L, "shrine_code", shrine);
    // Town portals (class 59 blue, 60 red): destination level and owner name.
    if (data && (unit->classId == 59 || unit->classId == 60)) {
        Script::SetField(L, "portal", true);
        Script::SetField(L, "destination", int(data[0x04]));
        const char* owner = reinterpret_cast<const char*>(data + 0x28);
        Script::SetField(L, "owner_name", std::string(owner, strnlen(owner, 16)));
    }
}

auto const ItemMaxStack = reinterpret_cast<int(__stdcall*)(Unit* item)>(0x6295B0);

void PushItem(lua_State* L, Unit* unit) {
    const ItemData* data = static_cast<ItemData*>(unit->data);
    const uint8_t* txt = GetItemsTxt((uint32_t)unit->classId);
    if (txt) {
        SetItemSlotTxt(L, ReadItemSlotTxt(txt));
        // What stacks (javelins, throwing knives, arrows, keys): how many it
        // holds now (ItemStatCost.txt's quantity, stat 70) and at most
        // (ITEM_GetMaxStack, 0x6295B0, __stdcall: the row's figure and any
        // bonus on the item, 511 at most). Absent for what does not stack.
        const int maxStack = ItemMaxStack(unit);
        if (maxStack > 0) {
            Script::SetField(L, "quantity", GetUnitStat(unit, 70, 0));
            Script::SetField(L, "max_stack", maxStack);
        }
        // ItemTypes.txt (0xE4-byte rows at data table +0xBF8, count +0xBFC):
        // staffmods (+0x1F) is the class whose skills the type can roll and
        // class (+0x21) restricts it to one class; 7 or more means none.
        const uint8_t* tables = *reinterpret_cast<uint8_t* const*>(0x744304);
        const uint8_t* types = tables ? *reinterpret_cast<uint8_t* const*>(tables + 0xBF8) : nullptr;
        const int typeCount = tables ? *reinterpret_cast<const int*>(tables + 0xBFC) : 0;
        for (int offset : { 0x11E, 0x120 }) {
            const int16_t type = *reinterpret_cast<const int16_t*>(txt + offset);
            if (!types || type < 0 || type >= typeCount) continue;
            const uint8_t* row = types + size_t(type) * 0xE4;
            if (row[0x1F] < 7) Script::SetField(L, "staff_mods", ClassNames[row[0x1F]]);
            if (row[0x21] < 7) Script::SetField(L, "class_only", ClassNames[row[0x21]]);
        }
    }
    Script::SetField(L, "location", ItemLocation(unit->mode));
    if (!data) return;
    Script::SetField(L, "quality", int(data->quality));
    Script::SetField(L, "item_level", int(data->itemLevel));
    Script::SetField(L, "identified", (data->flags & 0x10) != 0);
    Script::SetField(L, "socketed", (data->flags & 0x800) != 0);
    Script::SetField(L, "ethereal", (data->flags & 0x400000) != 0);
    Script::SetField(L, "runeword", (data->flags & 0x4000000) != 0);
    Script::SetField(L, "page", int(data->page));
    Script::SetField(L, "body_location", int(data->bodyLocation));
    SetItemSlotGrid(L, ReadItemSlotPlacement(*unit, data));
}

void PushUnit(lua_State* L, Unit* unit) {
    // Freeze new geometry scalars before any Lua allocation. These are the
    // read-only class branches of GetUnitSizeX (0x620510), not path footprints.
    int sizeX = -1;
    if (unit->type == UnitType::Player) sizeX = 2; // 0x620528, all player classes
    else if (unit->type == UnitType::Monster) {
        const MonStats2Geometry* geometry = GetMonStats2Geometry(unit->classId);
        if (geometry && geometry->sizeX >= 0) sizeX = geometry->sizeX;
    }
    lua_newtable(L);
    if (sizeX >= 0) Script::SetField(L, "size_x", sizeX);
    Script::SetField(L, "type", TypeNames[unit->type]);
    Script::SetField(L, "type_id", int(unit->type));
    Script::SetField(L, "class_id", int(unit->classId));
    Script::SetField(L, "id", double(unit->guid));
    Script::SetField(L, "mode", int(unit->mode));
    Script::SetField(L, "flags", double(unit->flags));
    double x, y;
    const bool carried = unit->type == UnitType::Item && unit->mode != 3;
    if (!carried && Position(unit, x, y)) {
        Script::SetField(L, "x", x);
        Script::SetField(L, "y", y);
        Script::SetField(L, "area", UnitLevelId(unit)); // shared client path -> room -> level
    }
    switch (unit->type) {
    case UnitType::Player:
        if (unit->data) Script::SetField(L, "name", std::string(static_cast<char*>(unit->data), strnlen(static_cast<char*>(unit->data), 16)));
        if (unit->classId >= 0 && unit->classId < 7) Script::SetField(L, "class", ClassNames[unit->classId]);
        Script::SetField(L, "level", GetUnitStat(unit, LevelStat, 0));
        Script::SetField(L, "alive", !IsDead(unit));
        break;
    case UnitType::Monster:
        Script::SetField(L, "name", WideToUtf8(GetUnitName(unit)));
        PushMonster(L, unit);
        break;
    case UnitType::Object:
        Script::SetField(L, "name", WideToUtf8(GetUnitName(unit)));
        PushObject(L, unit);
        break;
    case UnitType::Item:
        Script::SetField(L, "name", WideToUtf8(GetUnitName(unit)));
        PushItem(L, unit);
        break;
    case UnitType::Missile:
        {
            const uint8_t* tables = *reinterpret_cast<uint8_t* const*>(0x744304);
            const MissilesTxt* rows = tables ? *reinterpret_cast<MissilesTxt* const*>(tables + 0xB64) : nullptr;
            const int count = tables ? *reinterpret_cast<const int*>(tables + 0xB6C) : 0;
            if (rows && unit->classId >= 0 && unit->classId < count) {
                const MissilesTxt& row = rows[unit->classId];
                const int size = GroundFireSize(unit->classId, row.clientDo, row.serverDo, row.collideType, row.size);
                if (size) {
                    Script::SetField(L, "ground_fire", true);
                    Script::SetField(L, "ground_size", size);
                }
            }
        }
        if (unit->flagsEx & 0x400) {
            Script::SetField(L, "owner_type", int(unit->ownerType));
            Script::SetField(L, "owner", double(unit->ownerGuid));
        }
        break;
    default:
        break;
    }
}

int GameReady(lua_State* L) {
    Unit* player = Player();
    lua_pushboolean(L, player && UnitLevelId(player) != 0);
    return 1;
}

int GameMe(lua_State* L) {
    Unit* player = RequirePlayer();
    PushUnit(L, player);
    Script::SetField(L, "area", UnitLevelId(player));
    Script::SetField(L, "act", int(player->act));
    Script::SetField(L, "in_town", IsTown(UnitLevelId(player)));
    Script::SetField(L, "difficulty", int(*Difficulty));
    Script::SetField(L, "expansion", *ExpansionGame != FALSE);
    Script::SetField(L, "life", GetUnitStat(player, LifeStat, 0) / 256.0);
    Script::SetField(L, "max_life", GetUnitStat(player, MaxLifeStat, 0) / 256.0);
    Script::SetField(L, "mana", GetUnitStat(player, ManaStat, 0) / 256.0);
    Script::SetField(L, "max_mana", GetUnitStat(player, MaxManaStat, 0) / 256.0);
    Script::SetField(L, "stamina", GetUnitStat(player, StaminaStat, 0) / 256.0);
    Script::SetField(L, "max_stamina", GetUnitStat(player, MaxStaminaStat, 0) / 256.0);
    Script::SetField(L, "experience", double((uint32_t)GetUnitStat(player, ExperienceStat, 0)));
    Script::SetField(L, "gold", GetUnitStat(player, GoldStat, 0));
    Script::SetField(L, "stash_gold", GetUnitStat(player, StashGoldStat, 0));
    Script::SetField(L, "stat_points", GetUnitStat(player, StatPoints, 0));
    Script::SetField(L, "skill_points", GetUnitStat(player, SkillPoints, 0));
    Script::SetField(L, "strength", GetUnitStat(player, StrengthStat, 0));
    Script::SetField(L, "dexterity", GetUnitStat(player, DexterityStat, 0));
    Script::SetField(L, "vitality", GetUnitStat(player, VitalityStat, 0));
    Script::SetField(L, "energy", GetUnitStat(player, EnergyStat, 0));
    if (player->skills) {
        Script::SetField(L, "left_skill", int(SkillId(player->skills->left)));
        Script::SetField(L, "right_skill", int(SkillId(player->skills->right)));
    }
    const Skill* current = player->skills ? player->skills->right : nullptr;
    Script::SetField(L, "can_act", PlayerCanBeInterrupted(player, const_cast<Skill*>(current)) != FALSE);
    Script::SetField(L, "cursor_item", player->inventory && player->inventory->cursorItem != nullptr);
    if (player->path) {
        const DynamicPath* path = static_cast<DynamicPath*>(player->path);
        Script::SetField(L, "target_x", int(path->targetX));
        Script::SetField(L, "target_y", int(path->targetY));
    }
    return 1;
}

int GameUnits(lua_State* L) {
    Unit* player = RequirePlayer();
    int first = 0, last = UnitTypeCount - 1;
    if (!lua_isnoneornil(L, 1)) first = last = (int)ArgType(L, 1);
    lua_newtable(L);
    int count = 0;
    for (int type = first; type <= last; ++type) {
        Unit** table = type == UnitType::Missile ? LocalUnits[type] : SyncedUnits[type];
        for (int bucket = 0; bucket < 128; ++bucket) {
            for (Unit* unit = table[bucket]; unit && count < 4096; unit = unit->hashNext) {
                if (unit == player || unit->type != (uint32_t)type) continue;
                PushUnit(L, unit);
                lua_rawseti(L, -2, ++count);
            }
        }
    }
    return 1;
}

// game.net_trace([limit]) -> what the server has sent about rooms and the
// units in them, oldest first (the last `limit`, all that is kept by default):
// { frame=, op='room'|'unroom'|'object'|'remove', level= or type=, guid=, class_id=, x=, y= }.
// A room's x and y are its tile position; an object's are subtiles. Second
// result: the client's frame count now, on the clock the events carry.
int GameNetTrace(lua_State* L) {
    RequirePlayer();
    uint32_t limit = NetEventCapacity;
    if (!lua_isnoneornil(L, 1)) {
        const int requested = Script::ArgInt(L, 1);
        if (requested < 0) throw Script::Error("limit must not be negative");
        limit = uint32_t(requested);
    }
    if (limit > NetEventCapacity) limit = NetEventCapacity;
    // Lua owns the buffer even if a later allocation raises an OOM via longjmp.
    auto* snapshot = static_cast<NetEvent*>(lua_newuserdata(L, size_t(limit) * sizeof(NetEvent)));
    RequirePlayer(); // allocation may have run finalizers that changed the game
    const uint32_t count = NetEventCount, frame = *ClientFrame;
    uint32_t held = count < NetEventCapacity ? count : NetEventCapacity;
    if (limit < held) held = limit;
    for (uint32_t i = 0; i < held; ++i)
        memcpy(snapshot + i, &NetEvents[(count - held + i) % NetEventCapacity], sizeof(NetEvent));
    lua_createtable(L, (int)held, 0);
    for (uint32_t i = 0; i < held; ++i) {
        const NetEvent& event = snapshot[i];
        lua_createtable(L, 0, 7);
        Script::SetField(L, "frame", (double)event.frame);
        const bool room = event.op == 0x07 || event.op == 0x08;
        Script::SetField(L, "op", event.op == 0x07 ? "room" : event.op == 0x08 ? "unroom" : event.op == 0x51 ? "object" : "remove");
        Script::SetField(L, room ? "level" : "type", (int)event.type);
        if (!room) Script::SetField(L, "guid", (double)event.guid);
        if (event.op == 0x51) Script::SetField(L, "class_id", (int)event.classId);
        if (event.op != 0x0A) {
            Script::SetField(L, "x", (int)event.x);
            Script::SetField(L, "y", (int)event.y);
        }
        lua_rawseti(L, -2, (int)i + 1);
    }
    lua_pushnumber(L, (double)frame);
    return 2;
}

// Post-suppression requests and typed vendor receipts, oldest first.
int GameTradeTrace(lua_State* L) {
    RequirePlayer();
    uint32_t limit = TradeEventCapacity;
    if (!lua_isnoneornil(L, 1)) {
        const int requested = Script::ArgInt(L, 1);
        if (requested < 0) throw Script::Error("limit must not be negative");
        limit = uint32_t(requested);
    }
    const uint64_t sequence = TradeEventSequence;
    const uint32_t frame = *ClientFrame;
    uint32_t held = sequence < TradeEventCapacity ? (uint32_t)sequence : TradeEventCapacity;
    if (limit < held) held = limit;
    TradeEvent snapshot[TradeEventCapacity];
    for (uint32_t i = 0; i < held; ++i)
        snapshot[i] = TradeEvents[(sequence - held + i) % TradeEventCapacity];
    lua_createtable(L, (int)held, 0);
    for (uint32_t i = 0; i < held; ++i) {
        const TradeEvent& event = snapshot[i];
        lua_createtable(L, 0, 10);
        Script::SetField(L, "sequence", (double)event.sequence);
        Script::SetField(L, "game", (double)event.game);
        Script::SetField(L, "frame", (double)event.frame);
        Script::SetField(L, "direction", event.outgoing ? "out" : "in");
        Script::SetField(L, "opcode", (int)event.opcode);
        Script::SetField(L, "item", (double)event.item);
        if (event.outgoing) {
            Script::SetField(L, "npc", (double)event.npc);
            Script::SetField(L, "flags", (double)event.flags);
            Script::SetField(L, "cost", (double)event.cost);
            Script::SetField(L, "sent", event.sent);
        }
        else {
            Script::SetField(L, "operation", (int)event.operation);
            Script::SetField(L, "result", (int)event.result);
            Script::SetField(L, "gold", (double)event.gold);
        }
        lua_rawseti(L, -2, (int)i + 1);
    }
    lua_pushnumber(L, (double)frame);
    lua_pushnumber(L, (double)sequence);
    return 3;
}

int GameCommandTrace(lua_State* L) {
    RequirePlayer();
    const uint32_t limit = ReadCommandTraceLimit(L);
    // Freeze before allocating Lua calls, including GC finalizers.
    const CommandSnapshot snapshot = SnapshotCommandEvents(*ClientFrame, limit);
    return PushCommandTrace(L, snapshot);
}

int GameVitalTrace(lua_State* L) {
    RequirePlayer();
    uint32_t limit = VitalEventCapacity;
    if (!lua_isnoneornil(L, 1)) {
        const int requested = Script::ArgInt(L, 1);
        if (requested < 0) throw Script::Error("limit must not be negative");
        limit = uint32_t(requested);
    }
    // Lua allocation may run finalizers that produce more receipts.
    const VitalSnapshot snapshot = SnapshotVitalEvents(*ClientFrame, limit);
    lua_createtable(L, (int)snapshot.count, 0);
    for (uint32_t i = 0; i < snapshot.count; ++i) {
        const VitalEvent& event = snapshot.events[i];
        lua_createtable(L, 0, 5);
        Script::SetField(L, "sequence", (double)event.sequence);
        Script::SetField(L, "frame", (double)event.frame);
        Script::SetField(L, "opcode", int(event.opcode));
        Script::SetField(L, "reported_life", int(event.reportedLife));
        if (event.hasPlayer) Script::SetField(L, "player", (double)event.player);
        lua_rawseti(L, -2, (int)i + 1);
    }
    lua_pushnumber(L, (double)snapshot.frame);
    lua_pushnumber(L, (double)snapshot.sequence);
    return 3;
}

int GameCursorTrace(lua_State* L) {
    RequirePlayer();
    uint32_t limit = CursorEventCapacity;
    if (!lua_isnoneornil(L, 1)) {
        const int requested = Script::ArgInt(L, 1);
        if (requested < 0) throw Script::Error("limit must not be negative");
        limit = uint32_t(requested);
    }
    // Freeze the entire ring and metadata before Lua allocations can run GC.
    const CursorSnapshot snapshot = SnapshotCursorEvents(*ClientFrame, limit);
    lua_createtable(L, (int)snapshot.count, 0);
    for (uint32_t i = 0; i < snapshot.count; ++i) {
        const CursorEvent& event = snapshot.events[i];
        lua_createtable(L, 0, 6);
        Script::SetField(L, "sequence", double(event.sequence));
        Script::SetField(L, "game", double(event.game));
        Script::SetField(L, "frame", double(event.frame));
        Script::SetField(L, "player", double(event.player));
        Script::SetField(L, "item", double(event.item));
        Script::SetField(L, "class_id", double(event.classId));
        lua_rawseti(L, -2, (int)i + 1);
    }
    lua_pushnumber(L, double(snapshot.frame));
    lua_pushnumber(L, double(snapshot.sequence));
    return 3;
}

int GameUnit(lua_State* L) {
    RequirePlayer();
    Unit* unit = ArgUnit(L, 1);
    if (!unit) return 0;
    PushUnit(L, unit);
    return 1;
}

int GameStat(lua_State* L) {
    RequirePlayer();
    Unit* unit = ArgUnit(L, 1);
    const int stat = Script::ArgInt(L, 3);
    const int layer = Script::OptInt(L, 4, 0);
    if (!unit) return 0;
    lua_pushinteger(L, GetUnitStat(unit, stat, (uint32_t)layer));
    return 1;
}

int GameBaseStat(lua_State* L) {
    RequirePlayer();
    Unit* unit = ArgUnit(L, 1);
    const int stat = Script::ArgInt(L, 3);
    const int layer = Script::OptInt(L, 4, 0);
    if (!unit || !unit->stats) return 0;
    lua_pushinteger(L, GetBaseStat(unit->stats, stat, (uint32_t)layer));
    return 1;
}

int GameState(lua_State* L) {
    RequirePlayer();
    Unit* unit = ArgUnit(L, 1);
    const int state = Script::ArgInt(L, 3);
    if (!unit || state < 0 || state > 0x1FF) return 0;
    if (unit->type != UnitType::Player && unit->type != UnitType::Monster && unit->type != UnitType::Missile) return 0;
    lua_pushboolean(L, GetUnitState(unit, state) != 0);
    return 1;
}

const uint8_t* SkillsTable(int& count) {
    const uint8_t* data = *reinterpret_cast<uint8_t* const*>(0x744304);
    count = data ? *reinterpret_cast<const int*>(data + 0xBA0) : 0;
    return data ? *reinterpret_cast<uint8_t* const*>(data + 0xB98) : nullptr;
}

std::string SkillName(int id) {
    auto getDescription = reinterpret_cast<const uint8_t*(__fastcall*)(int)>(0x4A89D0);
    const uint8_t* txt = reinterpret_cast<const uint8_t*>(GetSkillsTxtById(id));
    if (!txt || *reinterpret_cast<const int16_t*>(txt + 0x194) < 0) return "";
    const uint8_t* description = getDescription(id);
    return description ? WideToUtf8(LocaleString(*reinterpret_cast<const uint16_t*>(description + 0x08))) : "";
}

// Static Skills.txt facts about a skill; pushes nothing for unknown ids.
bool PushSkillInfo(lua_State* L, int id) {
    int count;
    const uint8_t* table = SkillsTable(count);
    if (!table || id < 0 || id >= count) return false;
    const uint8_t* txt = table + size_t(id) * 0x23C;
    lua_newtable(L);
    Script::SetField(L, "id", id);
    Script::SetField(L, "name", SkillName(id));
    Script::SetField(L, "class_id", int(static_cast<int8_t>(txt[0x0C])));
    // AllocSkill 0x6471E7 sign-extends anim; 0x621728 reads seqtrans;
    // GetSequenceId 0x643D13 zero-extends seqnum. These are table facts, not timing.
    Script::SetField(L, "animation_mode", int(static_cast<int8_t>(txt[0x10])));
    Script::SetField(L, "sequence_transition", int(txt[0x12]));
    Script::SetField(L, "sequence_id", int(txt[0x13]));
    // SKILLS_CastSkillClient 0x4C6140: signed cltstfunc/cltdofunc indices.
    Script::SetField(L, "client_start", int(*reinterpret_cast<const int16_t*>(txt + 0xF2)));
    Script::SetField(L, "client_do", int(*reinterpret_cast<const int16_t*>(txt + 0xF4)));
    Script::SetField(L, "required_level", int(*reinterpret_cast<const int16_t*>(txt + 0x174)));
    Script::SetField(L, "max_level", int(*reinterpret_cast<const int16_t*>(txt + 0x12C)));
    Script::SetField(L, "passive", (txt[0x04] & 0x10) != 0);
    Script::SetField(L, "aura", (txt[0x04] & 0x20) != 0);
    Script::SetField(L, "element", int(txt[0x1DC]));
    // aurastate: the state the skill puts on its caster (armors, shouts); 0 for none.
    Script::SetField(L, "state", int(*reinterpret_cast<const int16_t*>(txt + 0x80)));
    lua_newtable(L);
    int prerequisites = 0;
    for (int i = 0; i < 3; ++i) {
        const int16_t required = *reinterpret_cast<const int16_t*>(txt + 0x17E + i * 2);
        if (required >= 0) {
            lua_pushinteger(L, required);
            lua_rawseti(L, -2, ++prerequisites);
        }
    }
    lua_setfield(L, -2, "prerequisites");
    return true;
}

int GameSkillInfo(lua_State* L) {
    return PushSkillInfo(L, Script::ArgInt(L, 1)) ? 1 : 0;
}

// game.class_skills([classId]) -> skill_info tables for a class (default: the player's).
int GameClassSkills(lua_State* L) {
    const int classId = lua_isnoneornil(L, 1) ? RequirePlayer()->classId : Script::ArgInt(L, 1);
    int count;
    const uint8_t* table = SkillsTable(count);
    lua_newtable(L);
    int index = 0;
    for (int id = 0; table && id < count; ++id) {
        if (static_cast<int8_t>(table[size_t(id) * 0x23C + 0x0C]) != classId) continue;
        if (PushSkillInfo(L, id)) lua_rawseti(L, -2, ++index);
    }
    return 1;
}

int GameSkills(lua_State* L) {
    Unit* player = RequirePlayer();
    struct Row {
        int id, level, baseLevel, owner, charges, quantity, mana;
        bool left, right, usable;
        std::string name;
    };
    std::vector<Row> rows;
    const SkillList* list = player->skills;
    const bool complete = CaptureSkillList(list, [&](Skill* skill) {
        Row row = {};
        row.id = SkillId(skill);
        row.name = SkillName(row.id);
        row.level = GetSkillLevel(player, skill, TRUE);
        row.baseLevel = skill->baseLevel;
        row.owner = skill->ownerGuid;
        row.charges = skill->charges;
        row.quantity = skill->quantity;
        row.left = skill == list->left;
        row.right = skill == list->right;
        row.usable = CanUseSkill(player, skill) == 0;
        row.mana = row.level > 0 ? SkillManaCost(row.id, row.level) : 0;
        rows.push_back(std::move(row));
    });
    // All native fields and owned names are frozen before Lua can run finalizers.
    lua_createtable(L, int(rows.size()), 0);
    int count = 0;
    for (const Row& row : rows) {
        lua_newtable(L);
        Script::SetField(L, "id", row.id);
        Script::SetField(L, "name", row.name);
        Script::SetField(L, "level", row.level);
        Script::SetField(L, "base_level", row.baseLevel);
        Script::SetField(L, "owner", double(row.owner));
        Script::SetField(L, "charges", row.charges);
        Script::SetField(L, "quantity", row.quantity);
        Script::SetField(L, "left", row.left);
        Script::SetField(L, "right", row.right);
        Script::SetField(L, "usable", row.usable);
        Script::SetField(L, "mana", row.mana);
        lua_rawseti(L, -2, ++count);
    }
    lua_pushboolean(L, complete);
    return 2;
}

int GameSkillDamage(lua_State* L) {
    Unit* player = RequirePlayer();
    const int id = Script::ArgInt(L, 1);
    Skill* skill = GetSkillByIdAndOwner(player, id, Script::OptInt(L, 3, -1));
    int level = Script::OptInt(L, 2, 0);
    if (level <= 0) level = skill ? GetSkillLevel(player, skill, TRUE) : 0;
    const uint8_t* txt = reinterpret_cast<const uint8_t*>(GetSkillsTxtById(id));
    if (!txt) throw Script::Error("unknown skill id");
    lua_newtable(L);
    Script::SetField(L, "level", level);
    if (level <= 0) return 1;
    Script::SetField(L, "physical_min", SkillPhysMin(player, id, level, TRUE) / 256.0);
    Script::SetField(L, "physical_max", SkillPhysMax(player, id, level, TRUE) / 256.0);
    Script::SetField(L, "elemental_min", SkillElemMin(player, id, level, TRUE) / 256.0);
    Script::SetField(L, "elemental_max", SkillElemMax(player, id, level, TRUE) / 256.0);
    Script::SetField(L, "element", int(txt[0x1DC]));
    Script::SetField(L, "to_hit_bonus", int(SkillToHit(player, id, level)));
    Script::SetField(L, "mana", SkillManaCost(id, level));
    return 1;
}

int GameAttackDamage(lua_State* L) {
    // Character-screen damage for the equipped weapon (SKILLDESC_CalcWeaponDamageRange
    // then SKILLDESC_CalcElemDamageRange), for the innate Attack skill.
    Unit* player = RequirePlayer();
    Skill* attack = GetSkillByIdAndOwner(player, 0, -1);
    int minDamage = 0, maxDamage = 0, color = 0;
    const DWORD weaponRange = 0x4E86F0;
    int* pMin = &minDamage;
    int* pMax = &maxDamage;
    int* pColor = &color;
    __asm {
        push 0          // separate weapon stats
        push 0          // weapon: equipped
        push 0x80       // full weapon damage
        push attack
        push 0          // flat bonus
        push pColor
        push pMax
        push pMin
        mov ecx, player
        xor eax, eax    // bonus percent
        call weaponRange
    }
    auto elemRange = reinterpret_cast<void(__stdcall*)(Unit*, int*, int*, int*, Skill*)>(0x4E89A0);
    elemRange(player, &minDamage, &maxDamage, &color, attack);
    lua_newtable(L);
    Script::SetField(L, "min", minDamage);
    Script::SetField(L, "max", maxDamage);
    return 1;
}

// game.items([unit]) -> items in the player's inventory (equipped, inventory,
// belt, stash, cube, cursor), or in another unit's, e.g. a vendor's stock.
int GameItems(lua_State* L) {
    Unit* player = RequirePlayer();
    Unit* owner = player;
    if (lua_type(L, 1) == LUA_TTABLE) {
        Script::RawField(L, 1, "type_id");
        Script::RawField(L, 1, "id");
        owner = FindUnit((uint32_t)lua_tonumber(L, -2), (uint32_t)lua_tonumber(L, -1));
        lua_pop(L, 2);
        if (!owner) throw Script::Error("unit not found");
    }
    lua_newtable(L);
    VisitInventoryItems(player, owner, [L](Unit* item, int index) {
        PushUnit(L, item);
        lua_rawseti(L, -2, index + 1);
    });
    return 1;
}

int GameInventorySlots(lua_State* L) {
    return ReadAndPushInventorySlots(L, RequirePlayer, GetItemsTxt);
}

int GameBeltSlot(lua_State* L) {
    Unit* player = RequirePlayer();
    const bool table = lua_type(L, 1) == LUA_TTABLE;
    if (table) {
        Script::RawField(L, 1, "type_id");
        if (Script::ArgInt(L, -1) != UnitType::Item) throw Script::Error("not an item");
        lua_pop(L, 1);
        Script::RawField(L, 1, "id");
    }
    const double id = Script::ArgNumber(L, table ? -1 : 1);
    if (table) lua_pop(L, 1);
    if (!std::isfinite(id) || id < 0 || id > 4294967295.0 || std::floor(id) != id)
        throw Script::Error("item id must be an unsigned 32-bit integer");
    const int slot = AutomaticBeltSlot(player, (uint32_t)id);
    if (slot < 0) return 0;
    lua_pushinteger(L, slot);
    return 1;
}

int GameUI(lua_State* L) {
    if (lua_isnoneornil(L, 1)) {
        lua_newtable(L);
        for (int id = 1; id < UIFlagCount; ++id) {
            if (UIOpen(id)) Script::SetField(L, UINames[id], true);
        }
        return 1;
    }
    int id = -1;
    if (lua_type(L, 1) == LUA_TSTRING) {
        const std::string name = Script::ArgString(L, 1);
        for (int i = 0; i < UIFlagCount; ++i) {
            if (name == UINames[i]) id = i;
        }
        if (id < 0) throw Script::Error("unknown UI panel '" + name + "'");
    }
    else id = Script::ArgInt(L, 1);
    lua_pushboolean(L, UIOpen(id));
    return 1;
}

int GameArea(lua_State* L) {
    lua_pushinteger(L, UnitLevelId(RequirePlayer()));
    return 1;
}

const uint8_t* DataTable() {
    return *reinterpret_cast<uint8_t* const*>(0x744304);
}

template <class T> const T* TxtTable(int pointerOffset, int countOffset, int& count) {
    const uint8_t* data = DataTable();
    count = data ? *reinterpret_cast<const int*>(data + countOffset) : 0;
    return data ? *reinterpret_cast<T* const*>(data + pointerOffset) : nullptr;
}

std::optional<const Room1*> LocateMissileProbeRoom(const Room1* anchor, int x, int y) {
    if (!anchor || anchor->nearCount < 0 || (anchor->nearCount && !anchor->nearRooms)) return std::nullopt;
    return FindNearbyRoom(anchor,x,y);
}

const char* CaptureCurrentMissilePath(uint32_t id, MissilePathSnapshot& snapshot, MissileCollisionEvidence* evidence,
    MissileTerrainPrefix* terrain = nullptr) {
    const uint64_t gameId = LeavingGame() ? 0 : Scripting::CurrentGameId();
    const Unit* unit = gameId ? FindUnit(UnitType::Missile, id) : nullptr;
    const MissilesTxt* row = nullptr;
    int32_t stepScale = 0;
    if (unit && unit->classId == LightningUniqueMissile) {
        int count;
        const auto* rows = TxtTable<MissilesTxt>(0xB64, 0xB6C, count);
        if (rows && count > LightningUniqueMissile) row = rows + LightningUniqueMissile;
        stepScale = ClientMovementStepScale();
    }
    const char* reason = CaptureMissilePath(unit,id,gameId,*ClientFrame,row,stepScale,snapshot);
    if (reason || !evidence) return reason;
    CaptureMissileCollision(snapshot,*static_cast<const DynamicPath*>(unit->path),*row,
        *static_cast<const MissileFrameData*>(unit->data),LocateMissileProbeRoom,ReadMissileWidthCollision,*evidence,terrain);
    if (snapshot.ownerAvailable && snapshot.ownerType == UnitType::Monster) {
        Unit* owner = FindUnit(snapshot.ownerType,snapshot.ownerGuid);
        evidence->ownerChecked = true;
        evidence->ownerLoaded = owner != nullptr;
        if (owner) {
            evidence->ownerHasRoom = UnitRoom(owner) != nullptr;
            evidence->ownerArea = UnitLevelId(owner);
        }
    }
    return nullptr;
}

int GameBoltArrivals(lua_State* L) {
    return BoltArrivals::ReadAndPush(L, [](const BoltArrivals::Request& request, BoltArrivals::Capture& out) -> const char* {
        auto* player = Player();
        if (!player || LeavingGame() || !(out.game = Scripting::CurrentGameId())) return "not_in_game";
        out.frame = *ClientFrame;
        out.player = player->guid;
        out.area = UnitLevelId(player);
        if (out.area <= 0) return "area_unavailable";
        return BoltArrivals::Scan(LocalUnits[UnitType::Missile], ClientMovementStepScale(), request, out);
    });
}

int GameMissilePath(lua_State* L) {
    return ReadAndPushMissilePath(L, [](uint32_t id, MissilePathSnapshot& snapshot) {
        return CaptureCurrentMissilePath(id,snapshot,nullptr);
    });
}

int GameMissileCollision(lua_State* L) {
    return ReadAndPushMissileCollision(L, [](uint32_t id, MissilePathSnapshot& snapshot, MissileCollisionEvidence& evidence,
        MissileTerrainPrefix* terrain) {
        return CaptureCurrentMissilePath(id,snapshot,&evidence,terrain);
    });
}

int GameClassStats(lua_State* L) {
    const double argument = Script::ArgNumber(L, 1);
    if (!std::isfinite(argument) || argument < 0 || argument > 6 || std::floor(argument) != argument)
        throw Script::Error("class_id must be an integer from 0 to 6");
    const int classId = int(argument);
    if (LeavingGame() || !Player()) return 0;
    int count;
    const uint8_t* table = TxtTable<uint8_t>(0xBC4, 0xBC8, count);
    if (!table || classId >= count) return 0;
    const CharStatsInitial* row = GetCharStatsInitial(classId);
    if (!row) return 0;
    // Freeze all four unsigned values before Lua can run a finalizer.
    const uint8_t strength = row->strength, dexterity = row->dexterity;
    const uint8_t energy = row->energy, vitality = row->vitality;
    lua_newtable(L);
    Script::SetField(L, "strength", int(strength));
    Script::SetField(L, "dexterity", int(dexterity));
    Script::SetField(L, "energy", int(energy));
    Script::SetField(L, "vitality", int(vitality));
    return 1;
}

int CurrentDifficulty() {
    return *Game::Difficulty > 2 ? 2 : *Game::Difficulty;
}

const int32_t* MonsterLevelColumn(int level, int difficulty) {
    int count;
    const int32_t* monLvl = TxtTable<int32_t>(0xB70, 0xB74, count);
    return MonLvlColumn(monLvl,count,level,difficulty,monLvl && count > 0 && *Game::ExpansionGame);
}

// game.hit_chance(classId [, monsterLevel]) -> percent, block percent: the
// chance that a blow from a monster of this class lands on the player, as
// the game works it out. The character screen does this for the monster it
// names (UI_BuildStatWindowDescriptions, 0x4A74A0): the class's to-hit
// (MonStats A1TH, else A2TH, else S1TH, at +0xC2/+0xC8/+0xCE by difficulty,
// scaled by MonLvl's TH column at +0x18 unless noRatio) against the
// player's defence (GetDefense plus the stat for defence against melee,
// 33), times twice the monster's level over both levels. The roll itself
// (DAMAGE_RollAttackHit, 0x57D9B0) holds the result between 5 and 95. The
// second value is the player's chance to block (GetBlockRate), a separate roll.
int GameHitChance(lua_State* L) {
    Unit* player = Player();
    if (!player) throw Script::Error("not in game");
    const int classId = Script::ArgInt(L, 1);
    const uint8_t* row = MonStatsRow(classId);
    if (!row) return 0;
    const int difficulty = CurrentDifficulty();
    const int level = Script::OptInt(L, 2, reinterpret_cast<const int16_t*>(row + 0x0AA)[difficulty]);
    int scale = 100;
    if (!(row[0x0C] & 0x04)) {
        int count;
        const int32_t* monLvl = TxtTable<int32_t>(0xB70, 0xB74, count);
        if (monLvl && count > 0) {
            const int index = level < 0 ? 0 : level >= count ? count - 1 : level;
            scale = monLvl[size_t(index) * (0x78 / 4) + 0x18 / 4 + (*Game::ExpansionGame ? 3 : 0) + difficulty];
        }
    }
    int toHit = 0;
    for (int offset : { 0xC2, 0xC8, 0xCE }) {
        toHit = int(int64_t(scale) * reinterpret_cast<const int16_t*>(row + offset)[difficulty] / 100);
        if (toHit != 0) break;
    }
    int defense = GetDefense(player) + GetUnitStat(player, 33, 0);
    if (defense < 0) { toHit -= defense; defense = 0; }
    if (toHit < 0) { defense -= toHit; toHit = 0; }
    const int ratio = toHit + defense == 0 ? 100 : toHit * 100 / (toHit + defense);
    const int own = GetUnitStat(player, 12, 0); // level
    int chance = level + own > 0 ? level * ratio * 2 / (level + own) : 95;
    chance = chance < 5 ? 5 : chance > 95 ? 95 : chance;
    lua_pushinteger(L, chance);
    lua_pushinteger(L, GetBlockRate(player, *Game::ExpansionGame ? TRUE : FALSE));
    return 2;
}

// A class estimate conditional on an eligible attack reaching the player.
int GameAttackChance(lua_State* L) {
    Unit* player = RequirePlayer();
    const int classId = Script::ArgInt(L, 1);
    const int column = AttackProbability::Column(Script::ArgInt(L, 2));
    if (column < 0) throw Script::Error("attack mode must be 4, 5, 7 or 8");
    const std::string kind = Script::ArgString(L, 3);
    const bool melee = kind == "melee";
    if (!melee && kind != "ar_missile") throw Script::Error("kind must be 'melee' or 'ar_missile'");
    const uint8_t* row = MonStatsRow(classId);
    if (!row) return 0;
    const int difficulty = CurrentDifficulty();
    int count;
    const int32_t* monLvl = TxtTable<int32_t>(0xB70, 0xB74, count);
    const int level = Script::OptInt(L, 4, reinterpret_cast<const int16_t*>(row + 0x0AA)[difficulty]);
    if (!monLvl || count <= 0) return 0;
    if (level < 1 || level >= count) throw Script::Error("monster level is outside MonLvl.txt");
    const int ownLevel = GetUnitStat(player, 12, 0);
    if (ownLevel < 1) return 0;
    // MonStats A1TH/A2TH/S1TH: 0xC2/0xC8/0xCE; zero stays zero.
    int64_t attack = reinterpret_cast<const int16_t*>(row + 0xC2 + column * 6)[difficulty];
    if (!(row[0x0C] & 0x04)) {
        const int scale = monLvl[size_t(level) * (0x78 / 4) + 0x18 / 4 +
            (*Game::ExpansionGame ? 3 : 0) + difficulty];
        attack = attack * scale / 100;
    }
    const int64_t defense = int64_t(GetDefense(player)) + GetUnitStat(player, melee ? 33 : 32, 0);
    const bool running = player->mode == 3;
    const bool reducedBlock = IsInMovingMode(player) && player->mode != 2;
    const auto chance = AttackProbability::Calculate(attack, defense, level, ownLevel,
        GetBlockRate(player, *Game::ExpansionGame ? TRUE : FALSE), melee, running, reducedBlock);
    lua_newtable(L);
    Script::SetField(L, "to_hit", chance.toHit);
    Script::SetField(L, "block", chance.block);
    Script::SetField(L, "provenance", "class");
    Script::SetField(L, "includes_avoidance", false);
    return 1;
}

int GameMonsterValue(lua_State* L) {
    const int classId = Script::ArgInt(L, 1);
    MonStatsValue value;
    {
        const uint8_t* row = MonStatsRow(classId);
        if (!row) return 0;
        const int difficulty = CurrentDifficulty();
        const int level = MonStatsClassLevel(row,difficulty);
        const auto* column = MonStatsUsesRatio(row) ? MonsterLevelColumn(level,difficulty) : nullptr;
        value = ReadMonStatsValue(row,level,difficulty,column);
    }
    lua_createtable(L, 0, 6);
    SetMonStatsValueFields(L,value);
    return 1;
}

// game.monster_info(classId [, monsterLevel]) -> MonStats facts for the current
// difficulty, with life and experience scaled to the level (default: the
// monster's class level for this difficulty).
int GameMonsterInfo(lua_State* L) {
    const int classId = Script::ArgInt(L, 1);
    const uint8_t* row = MonStatsRow(classId);
    if (!row) return 0;
    const int difficulty = CurrentDifficulty();
    const int ownLevel = MonStatsClassLevel(row,difficulty);
    const int level = Script::OptInt(L, 2, ownLevel);
    const auto* column = MonsterLevelColumn(level,difficulty);
    const auto value = ReadMonStatsValue(row,level,difficulty,column);
    // DM +0x48 is also the base for an elite's elemental additions (0x5A21D0).
    const bool hasLevelDamage = column != nullptr;
    const int levelDamage = hasLevelDamage ? column[0x48 / 4] : 0;
    const int damageScale = hasLevelDamage && MonStatsUsesRatio(row) ? levelDamage : 100;
    int damage[6]; // A1 min/max, A2 min/max, S1 min/max (short[3] by difficulty).
    for (int i = 0; i < 6; ++i) {
        damage[i] = ScaleMonStats(reinterpret_cast<const int16_t*>(row + 0x0DA + i * 6)[difficulty],damageScale);
    }
    // GetMeleeRange's ordinary monster branch (0x6228B5..BE). Do not invoke
    // its 0xFF weapon/transform fallback or the player inventory resolver.
    const MonStats2Geometry* geometry = GetMonStats2Geometry(classId);
    const int meleeRange = geometry && geometry->meleeRange != 0xFF ? geometry->meleeRange : -1;
    const char* meleeRangeReason = !geometry ? "table_unavailable" : "weapon_fallback";
    const MonStatsAttackFacts attackFacts = DecodeMonStatsAttacks(
        *reinterpret_cast<const MonStatsAttacks*>(row), difficulty, geometry);
    lua_newtable(L);
    Script::SetField(L, "mode_chart", attackFacts.modeChart);
    Script::SetField(L, "target_scan", attackFacts.targetScan);
    Script::SetField(L, "attack_missile", attackFacts.missile[0]);
    Script::SetField(L, "attack2_missile", attackFacts.missile[1]);
    Script::SetField(L, "attack_has_additions", attackFacts.hasAdditions[0]);
    Script::SetField(L, "attack2_has_additions", attackFacts.hasAdditions[1]);
    if (attackFacts.hasMovement) {
        Script::SetField(L, "attack_moves", attackFacts.moves[0]);
        Script::SetField(L, "attack2_moves", attackFacts.moves[1]);
    }
    if (meleeRange >= 0) Script::SetField(L, "melee_range", meleeRange);
    else Script::SetField(L, "melee_range_reason", meleeRangeReason);
    Script::SetField(L, "class_id", classId);
    Script::SetField(L, "name", WideToUtf8(LocaleString(*reinterpret_cast<const uint16_t*>(row + 0x06))));
    // MonStats Crit byte, tested against RNG modulo 100 at 0x5A55E6.
    Script::SetField(L, "critical_chance", int(row[0xA6]));
    SetMonStatsValueFields(L,value);
    Script::SetField(L, "own_level", ownLevel);
    if (hasLevelDamage) Script::SetField(L, "level_damage", levelDamage);
    // Physical damage per hit before the player's defenses: the two attack
    // modes and the first skill (elemental additions are not included).
    static const char* damageNames[6] = { "attack_min", "attack_max", "attack2_min", "attack2_max",
        "skill_min", "skill_max" };
    for (int i = 0; i < 6; ++i) Script::SetField(L, damageNames[i], damage[i]);
    Script::SetField(L, "melee", (row[0x0C] & 0x02) != 0);
    Script::SetField(L, "cold_effect", int(reinterpret_cast<const MonStatsCold*>(row)->coldEffect[difficulty]));
    Script::SetField(L, "boss", (row[0x0C] & 0x40) != 0);
    Script::SetField(L, "npc", (row[0x0D] & 0x01) != 0);
    Script::SetField(L, "undead", (row[0x0D] & 0x18) != 0);
    Script::SetField(L, "demon", (row[0x0D] & 0x20) != 0);
    Script::SetField(L, "killable", (row[0x0D] & 0x80) != 0);
    Script::SetField(L, "speed", int(*reinterpret_cast<const int16_t*>(row + 0x032)));
    // 0x34 Run, beside Velocity at 0x32 (Redivivus D2MonStatsTxt): what it closes in at.
    Script::SetField(L, "run", int(*reinterpret_cast<const int16_t*>(row + 0x034)));
    Script::SetField(L, "threat", int(row[0x4E])); // MonStats.txt threat: what the game's own AI ranks targets by
    // 0x1A0 DamageRegen (Redivivus D2MonStatsTxt). MONSTER_InitStats (0x573CB0)
    // makes hpregen = maxhp * DamageRegen >> 12, and the unit's regeneration
    // event (0x5A6920) adds that to its life every frame: DamageRegen/4096 of
    // its life a frame. A unique or a champion is the exception: its life
    // bonus (0x5A0DC0) sets hpregen to 0; its minions keep theirs.
    Script::SetField(L, "regen", *reinterpret_cast<const int32_t*>(row + 0x1A0));
    // What its blows carry besides the physical damage: MonStats.txt's three
    // elemental slots (Redivivus D2MonStatsTxt): 0xFE aElMode[3] the attack
    // mode a slot goes with, 0x101 aElType[3] its kind (eD2ElementalDamageType:
    // 1 fire, 2 lightning, 3 magic, 4 cold, 5 poison, 6 life drain, 7 mana
    // drain, 8 stamina drain, 9 stun, 10 random, 11 burning, 12 freeze),
    // 0x104 aElPct[3][3] the chance in percent by slot and difficulty, and by
    // difficulty 0x10E/0x114/0x11A El1..3MinD, 0x120/0x126/0x12C El1..3MaxD and
    // 0x132/0x138/0x13E El1..3Dur. MONSTER_RecalculateCombatStats (0x5A4F50)
    // rolls the chance for each slot whose mode is the attack's and adds the
    // amounts as the matching stats (7: manadrainmindam/maxdam);
    // MONSTER_CalculateLevelScaledStats (0x6538A0) scales the amounts by
    // MonLvl's DM column like the blow itself, unless noRatio.
    {
        lua_newtable(L);
        int index = 0;
        for (int slot = 0; slot < 3; ++slot) {
            const int mode = row[0xFE + slot];
            const int type = row[0x101 + slot];
            if (mode == 0 || type == 0) continue;
            lua_newtable(L);
            Script::SetField(L, "mode", mode);
            Script::SetField(L, "type", type);
            Script::SetField(L, "chance", int(row[0x104 + slot * 3 + difficulty]));
            Script::SetField(L, "min", ScaleMonStats(reinterpret_cast<const int16_t*>(row + 0x10E + slot * 6)[difficulty],damageScale));
            Script::SetField(L, "max", ScaleMonStats(reinterpret_cast<const int16_t*>(row + 0x120 + slot * 6)[difficulty],damageScale));
            Script::SetField(L, "duration", int(reinterpret_cast<const int16_t*>(row + 0x132 + slot * 6)[difficulty]));
            lua_rawseti(L, -2, ++index);
        }
        lua_setfield(L, -2, "additions");
    }
    // The missile each of its animations lets fly, if any. The game looks it
    // up by animation mode (MONSTER_GetMissileForAnimEvent, 0x63E6B0, through
    // the table at 0x6EA938): mode 4 the first attack -> 0x3A MissA1, 5 the
    // second -> 0x3C MissA2, 7 cast -> 0x46 MissC, 8 to 11 the skills ->
    // 0x3E/0x40/0x42/0x44 MissS1..4, 14 sequence -> 0x48 MissSQ (Redivivus
    // D2MonStatsTxt). The first attack's damage columns go with mode 4, the
    // second's with 5 and the skill's with 7 and 8 (0x5A4F50).
    {
        static const struct { int mode, offset; } slots[] = {
            { 4, 0x3A }, { 5, 0x3C }, { 7, 0x46 }, { 8, 0x3E }, { 9, 0x40 }, { 10, 0x42 }, { 11, 0x44 }, { 14, 0x48 } };
        lua_newtable(L);
        int index = 0;
        for (const auto& slot : slots) {
            const int id = *reinterpret_cast<const int16_t*>(row + slot.offset);
            if (id < 0) continue; // 0 is valid: 0x5A6D74 / factory 0x59FA52
            lua_newtable(L);
            Script::SetField(L, "mode", slot.mode);
            Script::SetField(L, "id", id);
            lua_rawseti(L, -2, ++index);
        }
        lua_setfield(L, -2, "missiles");
    }
    // How often it can swing. An attack is an animation, and when it is over
    // the monster stands idle until its next thought: MONMODE_StartNeutral
    // (0x5A73E0) sets that 0x4F aidel[difficulty] frames on, 15 when the
    // column is empty (a single-player game reads the Normal column whatever
    // the difficulty, which this does not follow). The animation is its
    // AnimData.d2 record: TXT_AnimTbls_Get (0x611D20) returns the pointer at
    // 0x96C8A4, whose 256 buckets start at +4 (ANIMDATA_GetRecordByNameHash,
    // 0x66A8F0): a count, then records of 0xA0 bytes (Redivivus
    // D2AnimDataRecordStrc): 0x00 the name, 0x08 nFrames, 0x0C nAnimSpeed in
    // 256ths of a frame each game frame, 0x10 a flag for each frame, the first
    // one set being where the blow falls (0x66AA80). The name is the monster's
    // token (0x10 Code), the mode's (A1, A2, SC, S1 to S4) and its weapon
    // class (COMPOSIT_BuildCofPath, 0x64F5B0; MonStats2's BaseW, 0x64F060).
    // The class is not read here: the record with "HTH" is taken for what
    // strikes and another for what shoots, where the token has both.
    // UpdateAnimSpeed (0x623F50) plays an attack at nAnimSpeed times the
    // unit's attackrate, in percent, held between 15 and 175.
    {
        const int delay = row[0x4F + difficulty];
        Script::SetField(L, "ai_delay", delay ? delay : 15);
        static const struct { int mode; const char* token; } modes[] = {
            { 4, "A1" }, { 5, "A2" }, { 7, "SC" }, { 8, "S1" }, { 9, "S2" }, { 10, "S3" }, { 11, "S4" } };
        char prefix[8] = {};
        size_t tokenLength = 0;
        for (; tokenLength < 3; ++tokenLength) {
            const char letter = char(row[0x10 + tokenLength]);
            if (letter == 0 || letter == ' ') break;
            prefix[tokenLength] = letter >= 'a' && letter <= 'z' ? char(letter - 0x20) : letter;
        }
        const bool shoots = (row[0x0F] & 0x10) != 0;
        const uint8_t* animData = *reinterpret_cast<uint8_t* const*>(0x96C8A4);
        lua_newtable(L);
        int index = 0;
        for (const auto& mode : modes) {
            if (!animData || tokenLength == 0) break;
            prefix[tokenLength] = mode.token[0];
            prefix[tokenLength + 1] = mode.token[1];
            const size_t length = tokenLength + 2;
            const uint8_t* found = nullptr;
            bool settled = false;
            for (int bucket = 0; bucket < 256 && !settled; ++bucket) {
                const uint8_t* block = *reinterpret_cast<uint8_t* const*>(animData + 4 + bucket * 4);
                if (!block) continue;
                const int records = *reinterpret_cast<const int*>(block);
                for (int i = 0; i < records && i < 4096 && !settled; ++i) {
                    const uint8_t* record = block + 4 + size_t(i) * 0xA0;
                    if (std::memcmp(record, prefix, length) != 0) continue;
                    const bool hth = std::memcmp(record + length, "HTH", 3) == 0;
                    if (!found) found = record;
                    if (hth != shoots) { found = record; settled = true; }
                }
            }
            if (!found) continue;
            const int frames = *reinterpret_cast<const int32_t*>(found + 0x08);
            const int speed = *reinterpret_cast<const int32_t*>(found + 0x0C);
            if (frames <= 0 || speed <= 0) continue;
            int hit = 0;
            while (hit < frames && hit < 144 && found[0x10 + hit] == 0) ++hit;
            lua_newtable(L);
            Script::SetField(L, "mode", mode.mode);
            Script::SetField(L, "frames", frames);
            Script::SetField(L, "speed", speed);
            Script::SetField(L, "hit", hit);
            lua_rawseti(L, -2, ++index);
        }
        lua_setfield(L, -2, "swings");
    }
    return 1;
}

// game.missile_info(id [, level]) -> what a missile of Missiles.txt does when
// it is not a skill's: its own damage and the share of its owner's blow it
// carries. Redivivus D2MissilesTxt, 0x1A4 bytes a row, the table at +0xB64 of
// the data tables and its count at +0xB6C (GetMaxDamage, 0x64AFF0):
//   0x05 bit 7  MissileSkill: its damage is its skill's, not these columns'
//   0xB0 MinDamage, 0xB4 MaxDamage, 0xB8 MinLevDam1..5, 0xCC MaxLevDam1..5
//   0xE0 DmgSymPerCalc (-1: none), 0xE4 EType, 0xE8 EMin, 0xEC EMax,
//   0xF0 MinELev1..5, 0x104 MaxELev1..5, 0x118 EDmgSymPerCalc, 0x11C ELen
//   0x12D SrcDamage (128ths of the owner's blow), 0x194 Skill, 0x196 HitShift
//   0x96 Range (frames), 0x9A Vel
// EvaluateMissileFormula (0x64B860): physical = (MinDamage + the level's
// breakpoint bonus) << HitShift, plus the owner's blow x 256 x SrcDamage / 128;
// elemental likewise from EMin/EMax, plus the owner's own elemental stats by
// the same share. Everything is in 256ths of a point: given here in points.
// A monster's missile is level DifficultyLevels MonsterSkillBonus (+0x10) + 1
// (MONSTER_FireSpecialMissile, 0x5A6D50): 1 in Normal, the default here.
int GameMissileInfo(lua_State* L) {
    const int id = Script::ArgInt(L, 1);
    int count;
    const uint8_t* table = TxtTable<uint8_t>(0xB64, 0xB6C, count);
    if (!table || id < 0 || id >= count) return 0;
    const uint8_t* row = table + size_t(id) * 0x1A4;
    int level = Script::OptInt(L, 2, 0);
    if (level <= 0) {
        auto getLevels = reinterpret_cast<const uint8_t*(__stdcall*)(int)>(0x611D30);
        const uint8_t* difficulty = getLevels(CurrentDifficulty());
        level = (difficulty ? *reinterpret_cast<const int32_t*>(difficulty + 0x10) : 0) + 1;
    }
    // SKILLS_GetValueByLevelBreakpoints (0x644B70): levels 2-8, 9-16, 17-22, 23-28, 29 on.
    const auto breakpoints = [level](const int32_t* per) {
        if (level < 2) return 0;
        if (level > 28) return (level - 28) * per[4] + (per[3] + per[2]) * 6 + per[1] * 8 + per[0] * 7;
        if (level > 22) return (level - 22) * per[3] + per[2] * 6 + per[1] * 8 + per[0] * 7;
        if (level > 16) return (level - 16) * per[2] + per[1] * 8 + per[0] * 7;
        if (level > 8) return (level - 8) * per[1] + per[0] * 7;
        return (level - 1) * per[0];
    };
    const auto at = [row](int offset) { return reinterpret_cast<const int32_t*>(row + offset); };
    const int shift = row[0x196] & 0x1F;
    const double scale = double(1u << shift) / 256.0;
    const int skill = *reinterpret_cast<const int16_t*>(row + 0x194);
    lua_newtable(L);
    Script::SetField(L, "id", id);
    Script::SetField(L, "level", level);
    Script::SetField(L, "skill", skill > 0 ? skill : 0);
    Script::SetField(L, "of_skill", skill > 0 || (row[0x05] & 0x80) != 0);
    // 0x05 bit 4 NoMultiShot: an elite with Multiple Shots lets two more of
    // any other missile fly, aimed a subtile to each side of its target
    // (the modifier's missile handler, 0x5A3610, from the table at 0x73C0B8).
    Script::SetField(L, "multishot", (row[0x05] & 0x10) == 0);
    Script::SetField(L, "min", (*at(0xB0) + breakpoints(at(0xB8))) * scale);
    Script::SetField(L, "max", (*at(0xB4) + breakpoints(at(0xCC))) * scale);
    Script::SetField(L, "element", int(row[0xE4]));
    Script::SetField(L, "element_min", (*at(0xE8) + breakpoints(at(0xF0))) * scale);
    Script::SetField(L, "element_max", (*at(0xEC) + breakpoints(at(0x104))) * scale);
    Script::SetField(L, "element_length", *at(0x11C));
    Script::SetField(L, "source_damage", int(row[0x12D]));
    // Hits (0x5AE04C) gates the AR roll on Missiles.txt ToHit at +0x18B.
    Script::SetField(L, "checks_to_hit", row[0x18B] != 0);
    // A formula on top of the columns, which is not worked out here.
    Script::SetField(L, "formula", *at(0xE0) != -1 || *at(0x118) != -1);
    Script::SetField(L, "range", int(*reinterpret_cast<const int16_t*>(row + 0x96)));
    Script::SetField(L, "velocity", int(row[0x9A]));
    return 1;
}

void PushClassList(lua_State* L, const int16_t* ids, int length, const char* field) {
    int count;
    TxtTable<uint8_t>(0xA78, 0xA80, count);
    lua_newtable(L);
    int index = 0;
    for (int i = 0; i < length; ++i) {
        if (ids[i] >= 0 && ids[i] < count) {
            lua_pushinteger(L, ids[i]);
            lua_rawseti(L, -2, ++index);
        }
    }
    lua_setfield(L, -2, field);
}

// game.level_info(levelId) -> Levels.txt facts for the current difficulty.
int GameLevelInfo(lua_State* L) {
    const int id = Script::ArgInt(L, 1);
    int count;
    const uint8_t* table = TxtTable<uint8_t>(0xC58, 0xC5C, count);
    if (!table || id <= 0 || id >= count) return 0;
    const uint8_t* row = table + size_t(id) * 0x220;
    const int difficulty = CurrentDifficulty();
    lua_newtable(L);
    Script::SetField(L, "id", id);
    Script::SetField(L, "name", WideToUtf8(reinterpret_cast<const wchar_t*>(row + 0x16E), 40));
    Script::SetField(L, "act", int(row[0x03]));
    const int16_t* levels = reinterpret_cast<const int16_t*>(row + (*Game::ExpansionGame ? 0x16 : 0x10));
    Script::SetField(L, "monster_level", int(levels[difficulty]));
    Script::SetField(L, "density", reinterpret_cast<const int32_t*>(row + 0x1C)[difficulty]);
    Script::SetField(L, "unique_packs_min", int(static_cast<int8_t>(row[0x28 + difficulty])));
    Script::SetField(L, "unique_packs_max", int(static_cast<int8_t>(row[0x2B + difficulty])));
    Script::SetField(L, "waypoint", row[0xE4] != 0xFF);
    Script::SetField(L, "inside", row[0x08] != 0);
    // Normal spawns from mon1..25; Nightmare and Hell from nmon1..25.
    PushClassList(L, reinterpret_cast<const int16_t*>(row + (difficulty ? 0x68 : 0x36)), 25, "monsters");
    PushClassList(L, reinterpret_cast<const int16_t*>(row + 0x9A), 25, "unique_monsters");
    return 1;
}

// The client's copy of the local player's quest record: 48 little-endian WORDs,
// one per quest. Bit 0 completed (reward collected), bit 1 reward waiting,
// bit 13 completed in this game, bit 14 cannot complete in this game.
const uint16_t* QuestWords() {
    const uint8_t* buffer = *reinterpret_cast<uint8_t* const*>(0x7C0D43);
    return buffer ? *reinterpret_cast<uint16_t* const*>(buffer) : nullptr;
}

void PushQuest(lua_State* L, uint16_t bits) {
    lua_newtable(L);
    Script::SetField(L, "bits", int(bits));
    Script::SetField(L, "completed", (bits & 0x0001) != 0);
    Script::SetField(L, "reward_pending", (bits & 0x0002) != 0);
    Script::SetField(L, "completed_this_game", (bits & 0x2000) != 0);
    Script::SetField(L, "blocked_this_game", (bits & 0x4000) != 0);
    Script::SetField(L, "started", (bits & 0x0FFF) != 0);
}

// Counts applied full records, including replies whose quest bits did not change.
int GameQuestRevision(lua_State* L) {
    lua_pushnumber(L, QuestRecordRevision);
    return 1;
}

// game.quest(id) -> quest state table, or nil before the record arrives.
// Act 1: 1 Den of Evil, 2 Sisters' Burial Grounds, 3 Tools of the Trade,
// 4 Search for Cain, 5 Forgotten Tower, 6 Sisters to the Slaughter.
int GameQuest(lua_State* L) {
    const int id = Script::ArgInt(L, 1);
    const uint16_t* words = QuestWords();
    if (!words || id < 0 || id >= 48) return 0;
    PushQuest(L, words[id]);
    return 1;
}

// game.waypoints() -> { [levelId] = true, ... } waypoints activated on this
// difficulty, as of the last waypoint panel opened (nil before any).
int GameWaypoints(lua_State* L) {
    const uint8_t* history = *reinterpret_cast<uint8_t* const*>(0x7BF081);
    if (!history) return 0;
    auto levelToBit = reinterpret_cast<BOOL(__stdcall*)(int levelId, int16_t* out)>(0x660E00);
    auto checkBit = reinterpret_cast<uint32_t(__stdcall*)(const void* history, uint16_t bit)>(0x660E50);
    int count;
    TxtTable<uint8_t>(0xC58, 0xC5C, count);
    lua_newtable(L);
    for (int level = 1; level < count && level < 0x100; ++level) {
        int16_t bit = -1;
        if (levelToBit(level, &bit) && bit >= 0 && bit < 112 && checkBit(history, (uint16_t)bit)) {
            lua_pushboolean(L, 1);
            lua_rawseti(L, -2, level);
        }
    }
    return 1;
}

// game.umod_constant(row) -> the `constants` figure of a MonUMod.txt row, or nil.
// The table is at +0xC50 of the data tables and its count at +0xC54; rows are
// 0x20 bytes with `constants` at +0x1C (ExtraStrong, 0x5A17E0, reads rows 12 to
// 15 this way; D2MonUModTxt in Redivivus).
int GameUmodConstant(lua_State* L) {
    const int row = Script::ArgInt(L, 1);
    int count;
    const uint8_t* table = TxtTable<uint8_t>(0xC50, 0xC54, count);
    if (!table || row < 0 || row >= count) return 0;
    lua_pushinteger(L, *reinterpret_cast<const int32_t*>(table + size_t(row) * 0x20 + 0x1C));
    return 1;
}

// game.difficulty_info() -> facts from DifficultyLevels.txt for the current difficulty.
int GameDifficultyInfo(lua_State* L) {
    auto getLevels = reinterpret_cast<const uint8_t*(__stdcall*)(int)>(0x611D30);
    const uint8_t* row = getLevels(CurrentDifficulty());
    lua_newtable(L);
    Script::SetField(L, "difficulty", CurrentDifficulty());
    if (row) {
        // Classic games ignore the table and let Static Field drain to 0.
        Script::SetField(L, "static_field_min", *Game::ExpansionGame ? *reinterpret_cast<const int32_t*>(row + 0x40) : 0);
        // +0x34: the percentage ExtraStrong (0x5A1897) and the champion bonus
        // (MONUMOD_ApplyChampionStats, 0x5A0E80) scale their damage figures by.
        Script::SetField(L, "elite_damage_scale", *reinterpret_cast<const int32_t*>(row + 0x34));
    }
    return 1;
}

// game.object_info(classId) -> Objects.txt facts for a class id (for presets), or nil.
int GameObjectInfo(lua_State* L) {
    const int classId = Script::ArgInt(L, 1);
    if (classId < 0 || classId >= 0x23D) return 0;
    const uint8_t* txt = GetObjectsTxt(classId);
    if (!txt) return 0;
    lua_newtable(L);
    Script::SetField(L, "class_id", classId);
    PushObjectTxt(L, txt);
    return 1;
}

int GameLevelName(lua_State* L) {
    const int id = Script::ArgInt(L, 1);
    const uint8_t* txt = id > 0 && id < 0x400 ? GetLevelsTxt(id) : nullptr;
    if (!txt) return 0;
    lua_pushstring(L, WideToUtf8(reinterpret_cast<const wchar_t*>(txt + 0x16E), 40).c_str());
    return 1;
}

int GameLocale(lua_State* L) {
    const int id = Script::ArgInt(L, 1);
    if (id < 0 || id > 0xFFFF) throw Script::Error("string id out of range");
    lua_pushstring(L, WideToUtf8(LocaleString((uint16_t)id), 1024).c_str());
    return 1;
}

int GameScreen(lua_State* L) {
    // World subtile -> screen pixel, for drawing or click fallbacks.
    int x = (int)std::floor(Script::ArgNumber(L, 1));
    int y = (int)std::floor(Script::ArgNumber(L, 2));
    CoordsMapToScreen(&x, &y);
    const int cameraX = reinterpret_cast<int(*)()>(0x45AFC0)();
    const int cameraY = reinterpret_cast<int(*)()>(0x45AFB0)();
    lua_pushinteger(L, x - cameraX);
    lua_pushinteger(L, y - cameraY);
    return 2;
}

int GamePlayers(lua_State* L) {
    const CharonPlayers::State state = CharonPlayers::Configured();
    const bool supported = Player() && CharonPlayers::Supported(ClientGameType());
    lua_createtable(L, 0, 3);
    Script::SetField(L, "supported", supported);
    if (supported) Script::SetField(L, "configured", static_cast<double>(state.configured));
    Script::SetField(L, "revision", static_cast<double>(state.revision));
    return 1;
}

const bool registered = (Script::RegisterModule(Script::InGame, [](lua_State* L) {
    static const luaL_Reg functions[] = {
        { "ready", Script::Bind<GameReady> },
        { "players", Script::Bind<GamePlayers> },
        { "me", Script::Bind<GameMe> },
        { "units", Script::Bind<GameUnits> },
        { "unit", Script::Bind<GameUnit> },
        { "animation", Script::Bind<GameAnimation> },
        { "cast_animation", Script::Bind<GameCastAnimation> },
        { "motion", Script::Bind<GameMotion> },
        { "monster_motion", Script::Bind<GameMonsterMotion> },
        { "player_path", Script::Bind<GamePlayerPath> },
        { "net_trace", Script::Bind<GameNetTrace> },
        { "trade_trace", Script::Bind<GameTradeTrace> },
        { "command_trace", Script::Bind<GameCommandTrace> },
        { "vital_trace", Script::Bind<GameVitalTrace> },
        { "cursor_trace", Script::Bind<GameCursorTrace> },
        { "stat", Script::Bind<GameStat> },
        { "base_stat", Script::Bind<GameBaseStat> },
        { "state", Script::Bind<GameState> },
        { "skills", Script::Bind<GameSkills> },
        { "skill_damage", Script::Bind<GameSkillDamage> },
        { "skill_info", Script::Bind<GameSkillInfo> },
        { "class_skills", Script::Bind<GameClassSkills> },
        { "class_stats", Script::Bind<GameClassStats> },
        { "attack_damage", Script::Bind<GameAttackDamage> },
        { "items", Script::Bind<GameItems> },
        { "inventory_slots", Script::Bind<GameInventorySlots> },
        { "belt_slot", Script::Bind<GameBeltSlot> },
        { "ui", Script::Bind<GameUI> },
        { "area", Script::Bind<GameArea> },
        { "level_name", Script::Bind<GameLevelName> },
        { "object_info", Script::Bind<GameObjectInfo> },
        { "monster_info", Script::Bind<GameMonsterInfo> },
        { "monster_value", Script::Bind<GameMonsterValue> },
        { "hit_chance", Script::Bind<GameHitChance> },
        { "attack_chance", Script::Bind<GameAttackChance> },
        { "level_info", Script::Bind<GameLevelInfo> },
        { "quest", Script::Bind<GameQuest> },
        { "quest_revision", Script::Bind<GameQuestRevision> },
        { "waypoints", Script::Bind<GameWaypoints> },
        { "difficulty_info", Script::Bind<GameDifficultyInfo> },
        { "missile_info", Script::Bind<GameMissileInfo> },
        { "missile_path", Script::Bind<GameMissilePath> },
        { "bolt_arrivals", Script::Bind<GameBoltArrivals> },
        { "missile_collision", Script::Bind<GameMissileCollision> },
        { "begin_missile_scan_trace", Script::Bind<Game::ClientMissileScanTrace::Begin> },
        { "begin_send_trace", Script::Bind<Game::ClientSendTrace::Begin> },
        { "umod_constant", Script::Bind<GameUmodConstant> },
        { "locale", Script::Bind<GameLocale> },
        { "to_screen", Script::Bind<GameScreen> },
        { nullptr, nullptr },
    };
    Game::ClientMissileScanTrace::Register(L);
    Game::ClientSendTrace::Register(L);
    lua_newtable(L);
    luaL_setfuncs(L, functions, 0);
    lua_setglobal(L, "game");
}), true);

}

}
