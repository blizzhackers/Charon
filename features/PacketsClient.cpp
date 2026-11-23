#include "headers/feature.h"
#include "headers/common.h"
#include "headers/hook.h"
#include "headers/remote.h"
#include "headers/script_game.h"
#include "headers/script_host.h"
#include "headers/mercenary_equip_send.h"

// SID (SERVER -> CLIENT)
ASMPTR NET_SID_CLIENT_IncomingPacketHandler_Call = 0x51c7af;
REMOTEFUNC(void __fastcall, NET_SID_CLIENT_IncomingPacketHandler, (BYTE nPacketId, BYTE* pBytes, size_t nSize), 0x521b00);

void __fastcall NET_SID_CLIENT_IncomingPacketHandler_Replacement(BYTE nPacketId, BYTE* pBytes, size_t nSize)
{
    NET_SID_CLIENT_IncomingPacketHandler(nPacketId, pBytes, nSize);

    if (Settings["debugPackets"]) {
        gamelog << COLOR(2) << "SID " << COLOR(4) << "(SERVER -> CLIENT)" << COLOR(0) << " 0x" << std::hex << nPacketId << std::dec << " size of " << nSize << std::endl;
    }
}

// SID (CLIENT -> SERVER)
ASMPTR NET_SID_CLIENT_Send_Original = 0x51c5c0, NET_SID_CLIENT_Send_Rejoin = 0x51c5c8;

__declspec(naked) void __fastcall NET_SID_CLIENT_Send_Relocated(INT nPacketId, BYTE* pBytes, size_t nSizeNoHeader) {
    __asm {
        push ebp
        mov ebp, esp
        mov eax, 0x200C
        jmp NET_SID_CLIENT_Send_Rejoin
    }
}

void __fastcall NET_SID_CLIENT_Send_Hook(INT nPacketId, BYTE* pBytes, size_t nSizeNoHeader)
{
    NET_SID_CLIENT_Send_Relocated(nPacketId, pBytes, nSizeNoHeader);

    if (Settings["debugPackets"]) {
        void** puEBP = NULL;
        __asm { mov puEBP, ebp };
        void* pvReturn = puEBP[1];

        puEBP = (void**)puEBP[0];
        void* pvReturn2 = puEBP[1];

        printf("SID  (CLIENT -> SERVER) Packet ID: 0x%02x -> Caller: 0x%08x, Caller's Caller 0x%08x \n", (BYTE)nPacketId, (int)pvReturn, (int)pvReturn2);

        gamelog << COLOR(1) << "SID " << COLOR(4) << "(CLIENT -> SERVER)" << COLOR(0) << " 0x" << std::hex << (BYTE)nPacketId << std::dec << " size of " << nSizeNoHeader << std::endl;
    }
}

// MCP (SERVER -> CLIENT)
ASMPTR NET_MCP_CLIENT_IncomingPacketsHandler_Call = 0x449ba9;
REMOTEFUNC(void __fastcall, HandleIncomingPacket, (BYTE* pBytes, size_t nSize), 0x44b190);

void __fastcall NET_MCP_CLIENT_IncomingPacketsHandler_Replacement(BYTE* pBytes, size_t nSize)
{
    HandleIncomingPacket(pBytes, nSize);

    if (Settings["debugPackets"]) {
        gamelog << COLOR(2) << "MCP " << COLOR(4) << "(SERVER -> CLIENT)" << COLOR(0) << " 0x" << std::hex << pBytes[0] << std::dec << " size of " << nSize << std::endl;
    }
}

// MCP (CLIENT -> SERVER)
ASMPTR NET_MCP_CLIENT_Send_Original = 0x6bc8a0, NET_MCP_CLIENT_Send_Rejoin = 0x6bc8a8;

__declspec(naked) void __stdcall  NET_MCP_CLIENT_Send_Relocated(void* pQSocket, BYTE* szData, short nDataSizeNoHeader) {
    __asm {
        push ebp
        mov ebp, esp
        mov eax, 0x2070
        jmp NET_MCP_CLIENT_Send_Rejoin
    }
}

void __stdcall NET_MCP_CLIENT_Send_Hook(void* pQSocket, BYTE* pBytes, short nDataSizeNoHeader)
{
    NET_MCP_CLIENT_Send_Relocated(pQSocket, pBytes, nDataSizeNoHeader);

    if (Settings["debugPackets"]) {
        void** puEBP = NULL;
        __asm { mov puEBP, ebp };
        void* pvReturn = puEBP[1];

        puEBP = (void**)puEBP[0];
        void* pvReturn2 = puEBP[1];

        printf("MCP  (CLIENT -> SERVER) Packet ID: 0x%02x -> Caller: 0x%08x, Caller's Caller 0x%08x \n", pBytes[0], (int)pvReturn, (int)pvReturn2);

        gamelog << COLOR(1) << "MCP " << COLOR(4) << "(CLIENT -> SERVER)" << COLOR(0) << " 0x" << std::hex << pBytes[0] << std::dec << " size of " << nDataSizeNoHeader << std::endl;
    }
}

// D2GS (SERVER -> CLIENT)
ASMPTR NET_D2GS_CLIENT_PacketHandle_to0xAF_Call = 0x44c73b;
REMOTEFUNC(void __fastcall, NET_D2GS_CLIENT_PacketHandle_to0xAF, (BYTE* pBytes, size_t nSize), 0x45f7b0);

ASMPTR NET_D2GS_CLIENT_PacketHandle_from0xAF_Call1 = 0x44c70c;
ASMPTR NET_D2GS_CLIENT_PacketHandle_from0xAF_Call2 = 0x44bb4e;
ASMPTR NET_D2GS_CLIENT_PacketHandle_from0xAF_Call3 = 0x44bd5a;
REMOTEFUNC(void __fastcall, NET_D2GS_CLIENT_PacketHandle_from0xAF, (BYTE* pBytes, size_t nSize), 0x45c850);

namespace {

struct ClientPacketEntry {
    void(__fastcall* handler)(BYTE*); // 00 per-packet callback, packet in ECX
    uint32_t size;                   // 04 validated by the native dispatcher
    void* unitHandler;               // 08 optional unit callback
};
static_assert(sizeof(ClientPacketEntry) == 12 && offsetof(ClientPacketEntry, handler) == 0
    && offsetof(ClientPacketEntry, size) == 4 && offsetof(ClientPacketEntry, unitHandler) == 8,
    "1.14d incoming client packet table layout");

// 0x45D370 reads type@1, GUID@2, action@6, and 96 quest bytes@7; ECX input, plain RET.
// Type 6 calls 0x4B6DD0, which applies the record to client buffer [0x7C0D43] before RET 8.
void __fastcall QuestRecordPacket(BYTE* packet) {
    const bool refreshed = packet[1] == 6;
    reinterpret_cast<void(__fastcall*)(BYTE*)>(0x45D370)(packet);
    if (refreshed) ++Game::QuestRecordRevision;
}

// Rooms shown and hidden, objects made and units removed, as the server sends
// them (Game::NetEvent has the packet layouts and where they were read). The
// dispatcher (0x45F7B0) is handed several packets at a time and calls each
// one's table entry with it in ECX, so the entries are what is wrapped: all
// four read ECX alone and end in a plain RET (0x45CAB0, 0x45CB20, 0x45CBD0,
// 0x45CC10), and the table has already checked the packet's size.
void RecordRoomTraffic(const BYTE* packet) {
    // A frame count lower than the last one seen: another game has begun.
    static uint32_t lastFrame = 0;
    const uint32_t frame = *Game::ClientFrame;
    if (frame < lastFrame) Game::ShownRooms.clear();
    lastFrame = frame;
    Game::NetEvent event = {};
    event.op = packet[0];
    if (event.op == 0x07 || event.op == 0x08) {
        memcpy(&event.x, packet + 1, 2);
        memcpy(&event.y, packet + 3, 2);
        event.type = packet[5];
        if (event.op == 0x07) Game::ShownRooms.insert(Game::RoomKey(event.type, event.x, event.y));
    }
    else {
        event.type = packet[1];
        memcpy(&event.guid, packet + 2, 4);
        if (event.op == 0x51) {
            memcpy(&event.classId, packet + 6, 2);
            memcpy(&event.x, packet + 8, 2);
            memcpy(&event.y, packet + 10, 2);
        }
    }
    event.frame = frame;
    Game::NetEvents[Game::NetEventCount++ % Game::NetEventCapacity] = event;
}

template <DWORD Native> void __fastcall RoomTrafficPacket(BYTE* packet) {
    RecordRoomTraffic(packet);
    reinterpret_cast<void(__fastcall*)(BYTE*)>(Native)(packet);
}

// 0x45E0D0 copies 15 bytes from ECX, calls 0x4B6390 and ends in plain RET.
// The packet table preserves native size validation, including within batches.
void __fastcall TradeReceiptPacket(BYTE* packet) {
    Game::TradeEvent event;
    if (Game::DecodeTradeEvent(packet, 15, false, event))
        Game::RecordTradeEvent(event, *Game::ClientFrame);
    reinterpret_cast<void(__fastcall*)(BYTE*)>(0x45E0D0)(packet);
}

// 0x45E270 copies six bytes from ECX, calls 0x4C2050, plain RET at 0x45E28E.
// Native 0x42 clears the local cursor and deletes its exact item at 0x4C2099.
void __fastcall CursorRemovalPacket(BYTE* packet) {
    const auto capture = Game::CaptureCursorRemoval(packet, 6, *Game::PlayerUnit,
        Scripting::CurrentGameId(), Game::FindUnit);
    reinterpret_cast<void(__fastcall*)(BYTE*)>(0x45E270)(packet);
    if (Game::ConfirmCursorRemoval(capture, *Game::PlayerUnit,
        Scripting::CurrentGameId(), Game::FindUnit))
        Game::RecordCursorEvent(capture.event, *Game::ClientFrame);
}

// The dispatcher queues loaded-unit commands first (0x45F884), then calls
// .handler even for missing units (0x45F8DE..E9). Native receipt handler is RET.
// Unit callbacks run later at 0x45FAE0: this snapshot is not their effect.
template <size_t Size> void __fastcall MonsterCommandReceipt(BYTE* packet) {
    Game::CommandEvent event;
    if (Game::DecodeMonsterCommand(packet, Size, event)) {
        Game::CaptureCommandAnimation(event, Game::FindUnit(Game::UnitType::Monster, event.monster));
        Game::RecordCommandEvent(event, *Game::ClientFrame, Scripting::CurrentGameId());
    }
    reinterpret_cast<void(__fastcall*)(BYTE*)>(0x45C900)(packet);
}

// 0x45D9B0 / 0x45DB20 take packet in ECX and end in plain RET (0x45DA87 /
// 0x45DBD9). Native table sizes 15 / 13 are checked at 0x45F82D..0x45F84A.
template <DWORD Native, size_t Size> void __fastcall VitalReceiptPacket(BYTE* packet) {
    Game::VitalEvent event;
    const bool decoded = Game::DecodeVitalEvent(packet, Size, event);
    if (decoded) {
        Game::Unit* player = *Game::PlayerUnit;
        if (player && player->type == Game::UnitType::Player) {
            event.hasPlayer = true;
            event.player = player->guid;
        }
        Game::RecordCommandEvent(Game::CaptureVitalCommand(event), *Game::ClientFrame, Scripting::CurrentGameId());
        // Preserve vital_trace's existing post-handler player observation below.
        event.hasPlayer = false;
        event.player = 0;
    }
    reinterpret_cast<void(__fastcall*)(BYTE*)>(Native)(packet);
    if (decoded) {
        // GetPlayerUnit_Net (0x463DE0) reads this same client pointer.
        Game::Unit* player = *Game::PlayerUnit;
        if (player && player->type == Game::UnitType::Player) {
            event.hasPlayer = true;
            event.player = player->guid;
        }
        Game::RecordVitalEvent(event, *Game::ClientFrame);
    }
}

}

void __fastcall NET_D2GS_CLIENT_PacketHandler_Replacement(BYTE* pBytes, size_t nSize)
{
    // The native low-opcode dispatcher treats -1 as a no-op, without reading pBytes.
    if (nSize == 0xffffffff || !pBytes || nSize == 0) {
        NET_D2GS_CLIENT_PacketHandle_to0xAF(pBytes, nSize);
        return;
    }
    if (Settings["debugPackets"])
        gamelog << COLOR(2) << "D2GS " << COLOR(4) << "(SERVER -> CLIENT)" << COLOR(0) << " 0x" << std::hex << pBytes[0] << std::dec << " size of " << nSize << std::endl;

    if (CustomPackets::DispatchClientPacket(reinterpret_cast<char*>(pBytes), nSize)) return;

    if (pBytes[0] >= 0xAF) {
        NET_D2GS_CLIENT_PacketHandle_from0xAF(pBytes, nSize);
    }
    else
    {
        NET_D2GS_CLIENT_PacketHandle_to0xAF(pBytes, nSize);
    }
}

// D2GS (CLIENT -> SERVER)
ASMPTR NET_D2GS_CLIENT_SendPacketAfterChecks_Original = 0x52ae50, NET_D2GS_CLIENT_Send_Rejoin = 0x52ae62;
REMOTEREF(void*, pD2PacketsClientBuffer, 0x882b34);

__declspec(naked) void* __stdcall NET_D2GS_CLIENT_Send_Relocated(size_t nSize, int Unused, BYTE* pBytes) {
    // The reference stores the game's address; compare the game-owned pointer there.
    __asm {
        push ebp
        mov ebp, esp
        mov eax, pD2PacketsClientBuffer
        cmp dword ptr[eax], 0x0
        jnz back
        xor eax, eax
        pop ebp
        ret 0xc

        back:
        jmp NET_D2GS_CLIENT_Send_Rejoin
    }
}

void* __stdcall NET_D2GS_CLIENT_Send_Hook(size_t nSize, int Unused, BYTE* pBytes)
{
    // This hook is reached only after 0x478350's duplicate suppression.
    // Snapshot before transport runs; local delivery may synchronously produce replies.
    Game::TradeEvent event;
    const bool trade = Game::DecodeTradeEvent(pBytes, nSize, true, event);
    uint64_t sequence = 0;
    if (trade) {
        Game::RecordTradeEvent(event, *Game::ClientFrame);
        sequence = Game::TradeEventSequence;
    }
    auto* equip = Game::MercenaryEquipSend::Match(pBytes,nSize);
    void* ret = NET_D2GS_CLIENT_Send_Relocated(nSize, Unused, pBytes);
    if (equip) equip->Complete(ret != nullptr);
    if (trade) {
        auto& recorded = Game::TradeEvents[(sequence - 1) % Game::TradeEventCapacity];
        if (recorded.sequence == sequence) recorded.sent = ret != nullptr;
    }

    if (Settings["debugPackets"]) {
        void** puEBP = NULL;
        __asm { mov puEBP, ebp };
        void* pvReturn = puEBP[1];

        puEBP = (void**)puEBP[0];
        void* pvReturn2 = puEBP[1];

        printf("D2GS (CLIENT -> SERVER) Packet ID: 0x%02x -> Caller: 0x%08x, Caller's Caller 0x%08x \n", pBytes[0], (int)pvReturn, (int)pvReturn2);

        gamelog << COLOR(1) << "D2GS " << COLOR(4) << "(CLIENT -> SERVER)" << COLOR(0) << " 0x" << std::hex << pBytes[0] << std::dec << " size of " << nSize << std::endl;
    }

    return ret;
}

namespace Template {

    class : public Feature {
    public:
        void gameLoop() { Game::ObserveTradeFrame(*Game::ClientFrame); }
        void init() {
            // SERVER -> CLIENT
                // SID
                MemoryPatch(NET_SID_CLIENT_IncomingPacketHandler_Call) << CALL(NET_SID_CLIENT_IncomingPacketHandler_Replacement);

                // MCP
                MemoryPatch(NET_MCP_CLIENT_IncomingPacketsHandler_Call) << CALL(NET_MCP_CLIENT_IncomingPacketsHandler_Replacement);

                // D2GS
                // Own the shared call site: logging and custom delivery use one dispatcher.
                MemoryPatch(NET_D2GS_CLIENT_PacketHandle_to0xAF_Call) << CALL(NET_D2GS_CLIENT_PacketHandler_Replacement);
                MemoryPatch(NET_D2GS_CLIENT_PacketHandle_from0xAF_Call1) << CALL(NET_D2GS_CLIENT_PacketHandler_Replacement);
                MemoryPatch(NET_D2GS_CLIENT_PacketHandle_from0xAF_Call2) << CALL(NET_D2GS_CLIENT_PacketHandler_Replacement);
                MemoryPatch(NET_D2GS_CLIENT_PacketHandle_from0xAF_Call3) << CALL(NET_D2GS_CLIENT_PacketHandler_Replacement);
                // 0x7116B0 is table[0x28].handler; preserve native 0x67-byte validation and batch dispatch.
                auto* incoming = reinterpret_cast<ClientPacketEntry*>(0x7114D0);
                MemoryPatch(reinterpret_cast<DWORD>(&incoming[0x28].handler)) << DATA(&QuestRecordPacket);
                MemoryPatch(reinterpret_cast<DWORD>(&incoming[0x2A].handler)) << DATA(&TradeReceiptPacket);
                MemoryPatch(reinterpret_cast<DWORD>(&incoming[0x42].handler)) << DATA(&CursorRemovalPacket);
                MemoryPatch(reinterpret_cast<DWORD>(&incoming[0x18].handler)) << DATA(&VitalReceiptPacket<0x45D9B0, 15>);
                MemoryPatch(reinterpret_cast<DWORD>(&incoming[0x95].handler)) << DATA(&VitalReceiptPacket<0x45DB20, 13>);
                MemoryPatch(reinterpret_cast<DWORD>(&incoming[0x6B].handler)) << DATA(&MonsterCommandReceipt<16>);
                MemoryPatch(reinterpret_cast<DWORD>(&incoming[0x6C].handler)) << DATA(&MonsterCommandReceipt<16>);
                MemoryPatch(reinterpret_cast<DWORD>(&incoming[0x6D].handler)) << DATA(&MonsterCommandReceipt<10>);
                // Room and object traffic is recorded on its way to the native handlers.
                MemoryPatch(reinterpret_cast<DWORD>(&incoming[0x07].handler)) << DATA(&RoomTrafficPacket<0x45CAB0>);
                MemoryPatch(reinterpret_cast<DWORD>(&incoming[0x08].handler)) << DATA(&RoomTrafficPacket<0x45CB20>);
                MemoryPatch(reinterpret_cast<DWORD>(&incoming[0x51].handler)) << DATA(&RoomTrafficPacket<0x45CBD0>);
                MemoryPatch(reinterpret_cast<DWORD>(&incoming[0x0A].handler)) << DATA(&RoomTrafficPacket<0x45CC10>);

            // CLIENT -> SERVER
                // SID
                MemoryPatch(NET_SID_CLIENT_Send_Original) << JUMP(NET_SID_CLIENT_Send_Hook);

                // MCP
                MemoryPatch(NET_MCP_CLIENT_Send_Original) << JUMP(NET_MCP_CLIENT_Send_Hook);

                // D2GS
                MemoryPatch(NET_D2GS_CLIENT_SendPacketAfterChecks_Original) << JUMP(NET_D2GS_CLIENT_Send_Hook);
        }
    } feature;

}
