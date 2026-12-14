/**
 * Lua `town` module: NPC trade, vendor stock, prices and mercenaries.
 *
 * Talking to an NPC (act.interact) runs the client's own handshake; this
 * module then drives the NPC menu through the client's menu callbacks and
 * sends the same transaction requests the shop UI sends. Vendor stock is read
 * from the NPC's client-side inventory. Results arrive as ordinary item and
 * gold updates; scripts confirm by watching `game.items()` and `game.me().gold`.
 */
#include "headers/common.h"
#include "headers/script_game.h"
#include "headers/script_host.h"
#include "headers/script_inventory.h"
#include "headers/mercenary_equip_send.h"
#include <cmath>

namespace ScriptTown {

using namespace Game;

namespace {

const int NpcMenuFlag = 8, ShopFlag = 12;

// NPC menu callbacks (no arguments; they act on the current interaction).
auto const TradeOption = reinterpret_cast<int(*)()>(0x4B42B0);
auto const CloseAllNpcDialogs = reinterpret_cast<void(*)()>(0x4B2110);
auto const CloseNpcMenu = reinterpret_cast<void(*)()>(0x4B3DE0);
auto const CloseShop = reinterpret_cast<void(*)()>(0x4B3ED0);
auto const TransactionPrice = reinterpret_cast<int(__stdcall*)(Unit* buyer, Unit* item, int difficulty, void* quests, int npcClass, int mode)>(0x62FDC0);
auto const RepairAllPrice = reinterpret_cast<int(__stdcall*)(void* game, Unit* player, int npcClass, int difficulty, void* quests, void* callback)>(0x62FE60);
auto const GetMercAct = reinterpret_cast<int(__fastcall*)(BOOL expansion, int classId, uint32_t nameId)>(0x663750);
auto const RollMercStats = reinterpret_cast<BOOL(__fastcall*)(int expansion, Unit* player, int seed, int act, int difficulty, void* out)>(0x6637F0);
// The Hireling.txt rows of an act and difficulty, one after another: the
// first with `previous` null, null after the last (0x656580: four arguments
// on the stack, purged by the callee; it adds one to act and difficulty itself).
struct HirelingRow;
auto const NextHirelingRow = reinterpret_cast<const HirelingRow*(__stdcall*)(int expansion, int act, int difficulty, const HirelingRow* previous)>(0x656580);

void* QuestRecord() {
    return *reinterpret_cast<void**>(0x7C0D43);
}

int Difficulty() {
    return *Game::Difficulty > 2 ? 2 : *Game::Difficulty;
}

Unit* RequirePlayer() {
    Unit* player = Player();
    if (!player) throw Script::Error("not in game");
    return player;
}

uint32_t ArgGuid(lua_State* L, int index) {
    double id;
    if (lua_type(L, index) == LUA_TTABLE) {
        Script::RawField(L, index, "id");
        id = Script::ArgNumber(L, -1);
        lua_pop(L, 1);
    } else {
        id = Script::ArgNumber(L, index);
    }
    if (!std::isfinite(id) || id < 0 || id > 4294967295.0 || std::floor(id) != id)
        throw Script::Error("unit id must be an unsigned 32-bit integer");
    return (uint32_t)id;
}

Unit* ArgNpc(lua_State* L, int index) {
    Unit* npc = FindUnit(UnitType::Monster, ArgGuid(L, index));
    if (!npc) throw Script::Error("NPC not found");
    return npc;
}

// An item in the NPC's (vendor) or player's client inventory.
Unit* FindInInventory(Unit* owner, uint32_t guid) {
    if (!owner || !owner->inventory) return nullptr;
    int guard = 0;
    for (Unit* item = owner->inventory->firstItem; item && guard++ < 2048;
        item = item->data ? static_cast<ItemData*>(item->data)->nextInInventory : nullptr) {
        if (item->guid == guid) return item;
    }
    return nullptr;
}

void SendTransaction(uint8_t opcode, uint32_t a, uint32_t b, uint32_t c, uint32_t d) {
    uint8_t packet[17];
    packet[0] = opcode;
    memcpy(packet + 1, &a, 4);
    memcpy(packet + 5, &b, 4);
    memcpy(packet + 9, &c, 4);
    memcpy(packet + 13, &d, 4);
    SendPacket(packet, sizeof(packet));
}

// NPCs whose menu has a Trade (or Trade/Repair) row. Act 1 only so far:
// Akara (148) and Charsi (154) per the client menu table, Gheed (147) as
// observed in game. Extend per act as vendors are confirmed.
bool Trades(int classId) {
    return classId == 148 || classId == 154 || classId == 147;
}

// Match the client-owned speaker before accepting any underlying menu flag.
int TownDialog(lua_State* L) {
    RequirePlayer();
    const uint32_t guid = ArgGuid(L, 1);
    if (LeavingGame()) return 0;
    if (IsScrollingTextActive()) {
        Unit* speaker = GetTextSpeaker();
        if (speaker && speaker->type == UnitType::Monster && speaker->guid == guid) {
            lua_pushliteral(L, "speech");
            return 1;
        }
        return 0;
    }
    Unit* npc = GetInteractedNpc();
    if (!npc || npc->guid != guid) return 0;
    if (UIOpen(ShopFlag)) lua_pushliteral(L, "shop");
    else if (UIOpen(NpcMenuFlag)) lua_pushliteral(L, "menu");
    else return 0;
    return 1;
}

int TownDismiss(lua_State* L) {
    RequirePlayer();
    const uint32_t guid = ArgGuid(L, 1);
    bool dismissed = false;
    if (!LeavingGame() && IsScrollingTextActive()) {
        Unit* speaker = GetTextSpeaker();
        if (speaker && speaker->type == UnitType::Monster && speaker->guid == guid &&
            GameTickCount() - *TextInputRegisteredAt >= 100) {
            // Dispatch synchronously: a posted Escape can outlive the speech and pause.
            dismissed = DismissScrollingText() != 0;
        }
    }
    lua_pushboolean(L, dismissed);
    return 1;
}

// town.trade(npc) -> bool: choose Trade (or Trade/Repair) in the open menu of a vendor.
int TownTrade(lua_State* L) {
    RequirePlayer();
    Unit* npc = ArgNpc(L, 1);
    if (!UIOpen(NpcMenuFlag)) throw Script::Error("no NPC menu is open");
    if (!Trades(npc->classId)) throw Script::Error("this NPC does not trade");
    TradeOption();
    lua_pushboolean(L, UIOpen(ShopFlag));
    return 1;
}

// town.close(): leave the shop or NPC menu the way the UI does. The hire
// list's own teardown is not called: the hireables UI flag is also set outside
// a real hire list, and tearing down a list that does not exist corrupts
// memory (the sound thread crashed on it). After hiring, scripts leave the game.
int TownClose(lua_State* L) {
    RequirePlayer();
    if (UIOpen(ShopFlag)) {
        CloseAllNpcDialogs();
        CloseShop();
    }
    else if (UIOpen(NpcMenuFlag)) {
        CloseAllNpcDialogs();
        CloseNpcMenu();
    }
    (void)L;
    return 0;
}

// town.respec(akara): Akara's one-time skill and stat reset (granted for the
// Den of Evil), as her menu's confirm button does it: close the menu, then
// C->S 0x38 (action 0, Akara's GUID, 0). The server decides whether a reset
// is still available; scripts see the points come back in game.me().
int TownRespec(lua_State* L) {
    RequirePlayer();
    Unit* npc = ArgNpc(L, 1);
    if (npc->classId != 148) throw Script::Error("only Akara resets points");
    if (!UIOpen(NpcMenuFlag)) throw Script::Error("talk to Akara first");
    CloseAllNpcDialogs();
    CloseNpcMenu();
    uint8_t packet[13] = { 0x38 };
    *reinterpret_cast<uint32_t*>(packet + 1) = 0;
    *reinterpret_cast<uint32_t*>(packet + 5) = npc->guid;
    *reinterpret_cast<uint32_t*>(packet + 9) = 0;
    SendPacket(packet, sizeof(packet));
    return 0;
}

// town.price(item, npc, mode) -> gold: mode 'buy', 'sell' or 'repair'.
int TownPrice(lua_State* L) {
    Unit* player = RequirePlayer();
    const uint32_t itemGuid = ArgGuid(L, 1);
    Unit* npc = ArgNpc(L, 2);
    const std::string mode = Script::ArgString(L, 3);
    const int modeId = mode == "buy" ? 0 : mode == "sell" ? 1 : mode == "repair" ? 3 : -1;
    if (modeId < 0) throw Script::Error("mode must be 'buy', 'sell' or 'repair'");
    Unit* item = FindInInventory(modeId == 0 ? npc : player, itemGuid);
    if (!item) throw Script::Error("item not found");
    if (!QuestRecord()) throw Script::Error("quest record not received yet");
    lua_pushinteger(L, TransactionPrice(player, item, Difficulty(), QuestRecord(), npc->classId, modeId));
    return 1;
}

// The same client price calculation, without requiring an NPC or inventory
// ownership. 0x62FDC0 takes six stack arguments (RET 18); 0x62EFB0 reads item
// stats/quality/quantity and client quest/NPC tables, independent of item mode.
int TownSellValue(lua_State* L) {
    Unit* player = RequirePlayer();
    const uint32_t guid = ArgGuid(L, 1);
    const int npcClass = Script::OptInt(L, 2, 148); // Akara
    if (!Trades(npcClass)) throw Script::Error("unsupported vendor class");
    Unit* item = FindUnit(UnitType::Item, guid);
    if (!item) item = FindInInventory(player, guid);
    if (!item || !item->data || !GetItemsTxt((uint32_t)item->classId) || !QuestRecord()) return 0;
    if (!CanSellItem(item)) {
        lua_pushinteger(L, 0);
        return 1;
    }
    lua_pushinteger(L, TransactionPrice(player, item, Difficulty(), QuestRecord(), npcClass, 1));
    return 1;
}

// town.buy(npc, item [, fill]) -> price: fill uses shift-buy (fills belt or stack when allowed).
int TownBuy(lua_State* L) {
    Unit* player = RequirePlayer();
    Unit* npc = ArgNpc(L, 1);
    const uint32_t itemGuid = ArgGuid(L, 2);
    const bool fill = Script::OptBool(L, 3, false);
    if (!UIOpen(ShopFlag)) throw Script::Error("no shop is open");
    Unit* item = FindInInventory(npc, itemGuid);
    if (!item) throw Script::Error("item is not in the vendor's stock");
    if (!QuestRecord()) throw Script::Error("quest record not received yet");
    const int price = TransactionPrice(player, item, Difficulty(), QuestRecord(), npc->classId, 0);
    SendTransaction(0x32, npc->guid, item->guid, (item->mode << 16) | (fill ? 0x80000000u : 0), (uint32_t)price);
    lua_pushinteger(L, price);
    return 1;
}

// town.sell(npc, item) -> price
int TownSell(lua_State* L) {
    Unit* player = RequirePlayer();
    Unit* npc = ArgNpc(L, 1);
    const uint32_t itemGuid = ArgGuid(L, 2);
    if (!UIOpen(ShopFlag)) throw Script::Error("no shop is open");
    Unit* item = FindInInventory(player, itemGuid);
    if (!item) throw Script::Error("item is not in the player's inventory");
    if (!QuestRecord()) throw Script::Error("quest record not received yet");
    const int price = TransactionPrice(player, item, Difficulty(), QuestRecord(), npc->classId, 1);
    SendTransaction(0x33, npc->guid, item->guid, item->mode, (uint32_t)price);
    lua_pushinteger(L, price);
    return 1;
}

// town.repair_quote() -> Charsi's repair-all price, damaged equipment by GUID.
// 0x62FE60 takes the NPC class, so the client need not have loaded her room.
// A null callback selects the same price-only path as TownRepairAll.
int TownRepairQuote(lua_State* L) {
    if (lua_gettop(L) != 0) throw Script::Error("repair_quote takes no arguments");
    Unit* player = RequirePlayer();
    void* quests = QuestRecord();
    if (!quests) {
        lua_pushnil(L);
        lua_pushliteral(L, "quests_unavailable");
        return 2;
    }
    constexpr int Charsi = 154;
    return ReadAndPushRepairQuote(L, player->inventory, [=] {
        return RepairAllPrice(nullptr, player, Charsi, Difficulty(), quests, nullptr);
    }, CanRepairItem, ItemHasDurability, ItemMaxDurability, GetUnitStat);
}

// town.repair_all(npc) -> price
int TownRepairAll(lua_State* L) {
    Unit* player = RequirePlayer();
    Unit* npc = ArgNpc(L, 1);
    if (!UIOpen(ShopFlag)) throw Script::Error("no shop is open");
    if (!QuestRecord()) throw Script::Error("quest record not received yet");
    const int price = RepairAllPrice(nullptr, player, npc->classId, Difficulty(), QuestRecord(), nullptr);
    SendTransaction(0x35, npc->guid, 0, 0, 0x80000000u);
    lua_pushinteger(L, price);
    return 1;
}

#pragma pack(push, 1)
struct HireOffer {
    uint16_t nameId;
    uint16_t pad;
    int32_t seed;
    BOOL active;
    uint32_t unknown;
};
struct HireData {
    int32_t id, level, life, strength, dexterity, cost, experience, defense, minDamage, maxDamage, share;
    uint8_t rest[0x3A - 0x2C];
};
struct PetRecord {
    int32_t classId;      // 00
    int32_t type;         // 04 7 = mercenary
    uint32_t guid;        // 08
    uint32_t owner;       // 0C
    int32_t area;         // 10 the level she is on (D2RosterPetStrc.eLevelId; read as her character level until 2026-11-15)
    uint8_t pad14[0x1C - 0x14];
    int32_t lifePercent;  // 1C
    BOOL removed;         // 20
    int32_t seed;         // 24 what the hireling was rolled from (AddRosterPetMerc, 0x478BB0)
    int32_t nameId;       // 28 her name's string
    uint8_t pad2C[0x30 - 0x2C];
    PetRecord* next;      // 30
};
// Hireling.txt in memory (D2HirelingTxt, 0x118 bytes a row).
struct HirelingRow {
    uint8_t pad00[0x04];
    int32_t id;           // 04 what RollMercStats reports as the hireling's id
    uint8_t pad08[0x78 - 0x08];
    int32_t skills[6];    // 78 Skills.txt ids; unused entries are negative
    uint8_t pad90[0x118 - 0x90];
};
#pragma pack(pop)
static_assert(sizeof(HireOffer) == 0x10 && sizeof(HireData) == 0x3A, "hire layouts");
static_assert(offsetof(PetRecord, seed) == 0x24 && offsetof(PetRecord, nameId) == 0x28
    && offsetof(PetRecord, next) == 0x30, "pet roster layout");
static_assert(offsetof(HirelingRow, id) == 0x04 && offsetof(HirelingRow, skills) == 0x78
    && sizeof(HirelingRow) == 0x118, "hireling row layout");

// Adds `hireling` (the Hireling.txt row's id) and `skills` (its Skills.txt
// ids) to the table on top of the stack: what kind of hireling the game
// rolls from `seed`, which is how a Fire Arrow Rogue is told from a Cold
// Arrow one. The row is the one RollMercStats (0x6637F0) picked, found again
// among the rows of the act and difficulty by its id.
void SetHirelingKind(lua_State* L, BOOL expansion, int act, int id) {
    Script::SetField(L, "hireling", id);
    lua_newtable(L);
    int count = 0, guard = 0;
    for (const HirelingRow* row = NextHirelingRow(expansion, act, Difficulty(), nullptr); row && guard++ < 64;
        row = NextHirelingRow(expansion, act, Difficulty(), row)) {
        if (row->id != id) continue;
        for (int skill : row->skills) {
            if (skill < 0) continue;
            lua_pushinteger(L, skill);
            lua_rawseti(L, -2, ++count);
        }
        break;
    }
    lua_setfield(L, -2, "skills");
}

// town.hire_offers() -> { {index, name, cost, level, life, hireling, skills}, ... } from the last hire list received.
int TownHireOffers(lua_State* L) {
    Unit* player = RequirePlayer();
    const HireOffer* offers = reinterpret_cast<const HireOffer*>(0x7C0C85);
    const BOOL expansion = *ExpansionGame;
    lua_newtable(L);
    int index = 0;
    for (int i = 0; i < 10; ++i) {
        if (!offers[i].active) continue;
        HireData data = {};
        const int act = GetMercAct(expansion, 0, offers[i].nameId);
        if (!RollMercStats(expansion, player, offers[i].seed, act, Difficulty(), &data)) continue;
        lua_newtable(L);
        Script::SetField(L, "index", i);
        const wchar_t* name = LocaleString(offers[i].nameId);
        Script::SetField(L, "name", name ? Script::Narrow(std::wstring(name, wcsnlen(name, 64))) : std::string());
        Script::SetField(L, "cost", data.cost);
        Script::SetField(L, "level", data.level);
        Script::SetField(L, "life", data.life);
        SetHirelingKind(L, expansion, act, data.id);
        lua_rawseti(L, -2, ++index);
    }
    return 1;
}

// town.hire(npc, offerIndex): hire an offer from town.hire_offers().
int TownHire(lua_State* L) {
    RequirePlayer();
    Unit* npc = ArgNpc(L, 1);
    const int index = Script::ArgInt(L, 2);
    const HireOffer* offers = reinterpret_cast<const HireOffer*>(0x7C0C85);
    if (index < 0 || index >= 10 || !offers[index].active) throw Script::Error("no such hire offer");
    uint8_t packet[9] = { 0x36 };
    const uint32_t nameId = offers[index].nameId;
    memcpy(packet + 1, &npc->guid, 4);
    memcpy(packet + 5, &nameId, 4);
    SendPacket(packet, sizeof(packet));
    return 0;
}

auto const DeadHirelingWord = reinterpret_cast<const uint16_t*>(0x725494); // (also DeadHirelingName below)

// Our living hireling's unit, while the client has her in sight; or null.
Unit* OurHireling(Unit* player) {
    int guard = 0;
    for (const PetRecord* pet = *reinterpret_cast<PetRecord* const*>(0x7BB5BC); pet && guard++ < 64; pet = pet->next) {
        if (pet->type == 7 && pet->owner == player->guid && pet->removed == FALSE) return FindUnit(UnitType::Monster, pet->guid);
    }
    return nullptr;
}

// WHEN THE SERVER IGNORES A REQUEST ABOUT HER. Its handler of request 0x61 (SCMD_0x61_MercEquipItem,
// 0x54D430: handing her gear, a potion, or taking gear off her) returns without any answer when
// (in its order):
//   1. the player has a skill in progress: GetCurrentSkill (0x620250, at 0x54D47B), the skill list's
//      `current` (SkillList+0x10; the client keeps the same field, 0x6439A7, but not in step with
//      the server's: not gated, see HirelingRequestBlock);
//   2. the player is dying or dead (CheckForModeZeroDeath 0x5541B0, at 0x54D490);
//   3. she does not exist for the server (SERVER_GetUnitPetByTypeId 0x574EC0, type 7, at 0x54D4A0);
//   4. she is dying or dead (CheckForModeZeroDeath, at 0x54D4AD);
//   5. she is not in the player's room or one next to it (AreUnitsInNeighboredRooms 0x65A590 at
//      0x54D4B8: the player's room's list of neighbours is searched for hers).
// CheckForModeZeroDeath: the ISDEAD bit (byte 0xC6 bit 0 of the flags at 0xC4, so 0x10000), or
// mode 0, or mode 17 for a player and 12 for a monster (0x5541B8-0x5541EE).
// Past those, MERC_CanEquipItem (0x54D230) is also silent for an unidentified or broken item, which
// the client's own check (INV_CanHirelingEquipItem, HirelingCanWear below) already refuses.
bool DyingOrDead(const Unit* unit) {
    if (!unit) return true;
    if (unit->flags & 0x10000) return true;
    if (unit->mode == 0) return true;
    return unit->type == UnitType::Player ? unit->mode == 17 : unit->mode == 12;
}

// Condition 5 as the client holds it: her room and the player's room's neighbour list (Room1
// nearRooms/nearCount), compared by pointer only.
bool HirelingBeside(Unit* player, Unit* hireling) {
    Room1* mine = UnitRoom(player);
    Room1* hers = hireling ? UnitRoom(hireling) : nullptr;
    if (!mine || !hers) return false;
    if (mine == hers) return true;
    for (int i = 0; mine->nearRooms && i < mine->nearCount && i < 64; ++i)
        if (mine->nearRooms[i] == hers) return true;
    return false;
}

// Condition 3 as the client can see it: the server took her out of the world. When the player has
// gone far enough from her that her room is no longer shown, the server hides the room (packet
// 0x08) and removes her from the client (0x0A) in the same frame; the client's 0x0A handler
// (0x45CC10) ignores a removal of the player's own hireling (roster pet type 7), so her unit stays,
// frozen where she was. Once the room has been idle for ten passes of CleanupIdleRooms (0x52D240,
// every 12 frames; DRLGROOM_GetIdleTicks 0x61A790), her unit is unlinked from it and kept, roomless
// (UNITS_ProcessDeadOrInactiveMonster 0x5431F0: PETS_HandleDeadPet 0x5752B0 keeps a type-7 pet, then
// DRLGROOM_ClearUnitRoomLink), and every request about her is condition 3/5 until the server places
// her again. Seen 2026-11-24 (seed 115483, game 6: removal and hide at f4959, hand-over ignored at
// f6018 with her client unit beside the player). The client's evidence is its record of what the
// server sent (Game::NetEvents, features/PacketsClient.cpp): her removal in this game, at the frame
// the room under her client unit was hidden, and her client unit unchanged (the same unit, position
// and mode) since the first time it was looked at after that removal. A server that sends her again
// moves or remakes that unit.
struct HirelingWatch {
    uint64_t game = 0;
    uint32_t guid = 0, removal = 0, frame = 0; // removal: the event's place in the record (its running count)
    const Unit* unit = nullptr;
    double x = 0, y = 0;
    uint32_t mode = 0;
    bool gone = false;
};
HirelingWatch Watch;

// The latest removal of our hireling in this game, and the room hides of that frame: false if none.
// The record holds several games; one's events end where frame counts rise going back.
bool LatestRemoval(uint32_t guid, uint32_t& at, uint32_t& frame, std::vector<NetEvent>& hides) {
    const uint32_t count = NetEventCount, held = count < NetEventCapacity ? count : NetEventCapacity;
    uint32_t newer = *ClientFrame;
    bool found = false;
    for (uint32_t k = 0; k < held; ++k) {
        const uint32_t index = count - 1 - k;
        const NetEvent& event = NetEvents[index % NetEventCapacity];
        if (event.frame > newer) break; // the game before this one
        newer = event.frame;
        if (!found && event.op == 0x0A && event.type == UnitType::Monster && event.guid == guid) {
            found = true; at = index; frame = event.frame;
        }
        if (found && event.frame < frame) break;
        if (found && event.op == 0x08 && event.frame == frame) hides.push_back(event);
    }
    if (!found) return false;
    for (uint32_t index = at + 1; index < count && index + NetEventCapacity > count; ++index) {
        const NetEvent& event = NetEvents[index % NetEventCapacity];
        if (event.frame != frame) break;
        if (event.op == 0x08) hides.push_back(event);
    }
    return true;
}

// Whether the server has taken her out of the world (see above). Updates the watch.
bool HirelingGone(Unit* player, Unit* hireling, uint32_t& frame) {
    frame = 0;
    if (!hireling) return false;
    uint32_t at = 0;
    std::vector<NetEvent> hides;
    if (!LatestRemoval(hireling->guid, at, frame, hides)) { Watch.game = 0; return false; }
    double x = -1, y = -1;
    Position(hireling, x, y);
    const uint64_t game = Scripting::CurrentGameId();
    if (Watch.game != game || Watch.guid != hireling->guid || Watch.removal != at) {
        // First look since this removal: gone only if the room under her was hidden with it.
        bool hidden = false;
        Room1* room = UnitRoom(player);
        const Level* level = room && room->room2 ? room->room2->level : nullptr;
        for (const Room2* cell = level ? level->firstRoom : nullptr; cell && !hidden; cell = cell->next) {
            if (x < cell->tileX * 5 || x >= (cell->tileX + cell->tileWidth) * 5
                || y < cell->tileY * 5 || y >= (cell->tileY + cell->tileHeight) * 5) continue;
            for (const NetEvent& hide : hides)
                if (hide.type == (uint32_t)level->id && hide.x == cell->tileX && hide.y == cell->tileY) hidden = true;
            break;
        }
        Watch = HirelingWatch{ game, hireling->guid, at, frame, hireling, x, y, hireling->mode, hidden };
    } else if (Watch.gone && (Watch.unit != hireling || Watch.x != x || Watch.y != y || Watch.mode != hireling->mode)) {
        Watch.gone = false; // the server has sent her again
    }
    return Watch.gone;
}

// Why the server would ignore request 0x61 about her now, as far as the client can tell (conditions
// 2 to 5); empty when it would be handled.
std::string HirelingRequestBlock(Unit* player, Unit* hireling) {
    // (Condition 1 is not gated: the client's own `current` skill does not tell it. On seed 594017
    // (game 8, f1041) a potion handed over while the client showed her casting, mode 10 with
    // `current` set, was answered in one frame; the line of a hand-over still logs it.)
    if (DyingOrDead(player)) return "the player is dying or dead";
    if (!hireling) return "no hireling in sight";
    if (DyingOrDead(hireling)) return "the hireling is dying or dead";
    uint32_t frame = 0;
    if (HirelingGone(player, hireling, frame))
        return "the server took the hireling out of the world at frame " + std::to_string(frame) + " and has not sent her since";
    if (!HirelingBeside(player, hireling)) return "the hireling is not in the player's room or one next to it";
    return std::string();
}

// What the client holds of each of those conditions, for the log line of a hand-over.
std::string HirelingConditions(Unit* player, Unit* hireling) {
    char text[640];
    double px = -1, py = -1, hx = -1, hy = -1;
    Position(player, px, py);
    Room1* mine = UnitRoom(player);
    int len = snprintf(text, sizeof(text), " me=[mode=%u flags=%08X skill=%s at=%.1f,%.1f room=%d,%d near=%d]",
        player->mode, player->flags, player->skills && player->skills->current ? "yes" : "no", px, py,
        mine ? mine->x : -1, mine ? mine->y : -1, mine ? mine->nearCount : -1);
    if (hireling) {
        Position(hireling, hx, hy);
        uint32_t frame = 0;
        const bool gone = HirelingGone(player, hireling, frame);
        len += snprintf(text + len, sizeof(text) - len, " merc=[mode=%u flags=%08X life=%d/128 at=%.1f,%.1f beside=%d removed_at=%s gone=%d]",
            hireling->mode, hireling->flags, GetUnitStat(hireling, 6, 0) >> 8, hx, hy, HirelingBeside(player, hireling) ? 1 : 0,
            frame ? std::to_string(frame).c_str() : "none", gone ? 1 : 0);
    } else len += snprintf(text + len, sizeof(text) - len, " merc=[no unit]");
    int guard = 0;
    for (const PetRecord* pet = *reinterpret_cast<PetRecord* const*>(0x7BB5BC); pet && guard++ < 64; pet = pet->next) {
        if (pet->type != 7 || pet->owner != player->guid) continue;
        len += snprintf(text + len, sizeof(text) - len, " roster=[id=%u life=%d%% removed=%d area=%d]",
            pet->guid, pet->lifePercent, pet->removed ? 1 : 0, pet->area);
        break;
    }
    snprintf(text + len, sizeof(text) - len, " dead_word=%04X", *DeadHirelingWord);
    return text;
}

// town.mercenary() -> { id, class_id, area, life_percent, dead, near, gone, gone_frame, mode, blocked, hireling, skills }
// for our hireling, or nil.
// (hireling and skills by the rows of the difficulty she is in now. Her character level and
// the rest of what she is are the unit's: game.unit('monster', id), while she is in sight.)
int TownMercenary(lua_State* L) {
    Unit* player = RequirePlayer();
    int guard = 0;
    for (const PetRecord* pet = *reinterpret_cast<PetRecord* const*>(0x7BB5BC); pet && guard++ < 64; pet = pet->next) {
        if (pet->type != 7 || pet->owner != player->guid) continue;
        lua_newtable(L);
        Script::SetField(L, "id", double(pet->guid));
        Script::SetField(L, "class_id", pet->classId);
        Script::SetField(L, "area", pet->area);
        Script::SetField(L, "life_percent", pet->lifePercent < 0 ? 0 : pet->lifePercent > 100 ? 100 : pet->lifePercent);
        Script::SetField(L, "dead", pet->removed != FALSE);
        // Whether she stands where the server takes gear from the cursor to her: in the
        // player's room or one in its list of neighbours (condition 5 above).
        Unit* merc = pet->removed == FALSE ? FindUnit(UnitType::Monster, pet->guid) : nullptr;
        const bool beside = merc && HirelingBeside(player, merc);
        Script::SetField(L, "near", beside);
        // Whether the server would ignore a request about her now (the conditions above), and why;
        // `gone` when it has taken her out of the world and not sent her since.
        if (pet->removed == FALSE) {
            uint32_t removed = 0;
            const bool gone = HirelingGone(player, merc, removed);
            Script::SetField(L, "gone", gone);
            if (gone) Script::SetField(L, "gone_frame", (double)removed);
            if (merc) Script::SetField(L, "mode", (int)merc->mode);
            const std::string block = HirelingRequestBlock(player, merc);
            if (!block.empty()) Script::SetField(L, "blocked", block);
        }
        HireData data = {};
        const BOOL expansion = *ExpansionGame;
        const int act = GetMercAct(expansion, pet->classId, (uint32_t)pet->nameId & 0xFFFF);
        if (RollMercStats(expansion, player, pet->seed, act, Difficulty(), &data)) SetHirelingKind(L, expansion, act, data.id);
        return 1;
    }
    return 0;
}

// Whether a hireling may wear an item, by the check her own inventory screen
// makes before it lets a click through (INV_CanHirelingEquipItem, 0x48B290:
// the hireling on the stack, the item in EBX, four flags written through EDI,
// RET 4): an expansion game, the item identified and not broken, armour or a
// helm for any of them and a bow for a Rogue, and the item's requirements
// met by her (ITEM_CheckEquipRequirements against the hireling).
int HirelingCanWear(Unit* hireling, Unit* item) {
    const DWORD function = 0x48B290;
    uint32_t flags = 0;
    uint32_t* written = &flags;
    int result = 0;
    __asm {
        push ebx
        push edi
        mov ebx, item
        mov edi, written
        push hireling
        call function
        mov result, eax
        pop edi
        pop ebx
    }
    return result;
}

// town.mercenary_wears(item) -> bool: whether our hireling may wear the item
// (anywhere the client knows it: her pack, a shop, the ground). Reads only.
int TownMercenaryWears(lua_State* L) {
    Unit* player = RequirePlayer();
    Unit* item = FindUnit(UnitType::Item, ArgGuid(L, 1));
    if (!item) throw Script::Error("item not found");
    Unit* hireling = OurHireling(player);
    lua_pushboolean(L, hireling && HirelingCanWear(hireling, item) != 0);
    return 1;
}

// town.mercenary_equip() -> bool: hand the cursor item to our hireling, as a
// click on her inventory screen does once its check has passed (0x48B7C0:
// request 0x61 with a zero; the server puts the item where it goes, and what
// she wore there comes back on the cursor). False, with nothing sent, when
// she may not wear it, is not in sight, or the server would ignore the request
// without an answer (HirelingRequestBlock above; the refusal is logged with why).
int TownMercenaryEquip(lua_State* L) {
    auto* host = Script::HostFor(L);
    Unit* player = RequirePlayer();
    Unit* held = player->inventory ? player->inventory->cursorItem : nullptr;
    if (!held) throw Script::Error("the cursor holds no item");
    Unit* hireling = OurHireling(player);
    bool wears = hireling && HirelingCanWear(hireling, held) != 0;
    const std::string block = wears ? HirelingRequestBlock(player, hireling) : std::string();
    if (!block.empty()) {
        if (host) host->Log("mercenary-equip: not sent, " + block + ": item=" + std::to_string(held->guid)
            + HirelingConditions(player, hireling));
        wears = false;
    }
    if (wears) {
        const uint64_t game = Scripting::CurrentGameId();
        const uint32_t frame = *ClientFrame, playerId = player->guid, hirelingId = hireling->guid, itemId = held->guid;
        const uint8_t packet[3] = { 0x61, 0, 0 };
        const char* transport;
        {
            MercenaryEquipSend submission;
            SendPacket(packet, sizeof(packet));
            transport = submission.Status();
        }
        if (host) host->Log("mercenary-equip: game=" + std::to_string(game) + " frame=" + std::to_string(frame)
            + " player=" + std::to_string(playerId) + " hireling=" + std::to_string(hirelingId)
            + " item=" + std::to_string(itemId) + " transport=" + transport + HirelingConditions(player, hireling));
    }
    lua_pushboolean(L, wears);
    return 1;
}

// town.mercenary_drink() -> bool: give the potion on the cursor to our
// hireling, as dropping it on her portrait does. The same request as handing
// her an item (0x61 with a zero): the server uses a healing, thawing or
// antidote potion on her and takes it off the cursor (MERC_CanEquipItem,
// 0x54D230). False, with nothing sent, when the cursor item is none of those
// (Misc.txt codes hp1 to hp5, yps, wms), she is not in sight, or the server
// would ignore the request (HirelingRequestBlock above).
int TownMercenaryDrink(lua_State* L) {
    Unit* player = RequirePlayer();
    Unit* held = player->inventory ? player->inventory->cursorItem : nullptr;
    if (!held) throw Script::Error("the cursor holds no item");
    const uint8_t* txt = GetItemsTxt((uint32_t)held->classId);
    const bool potion = txt && ((txt[0x80] == 'h' && txt[0x81] == 'p' && txt[0x82] >= '1' && txt[0x82] <= '5')
        || memcmp(txt + 0x80, "yps", 3) == 0 || memcmp(txt + 0x80, "wms", 3) == 0);
    Unit* hireling = potion ? OurHireling(player) : nullptr;
    const std::string block = hireling ? HirelingRequestBlock(player, hireling) : std::string();
    if (!block.empty())
        if (auto* host = Script::HostFor(L)) host->Log("mercenary-drink: not sent, " + block + ":" + HirelingConditions(player, hireling));
    const bool given = hireling && block.empty();
    if (given) {
        const uint8_t packet[3] = { 0x61, 0, 0 };
        SendPacket(packet, sizeof(packet));
    }
    lua_pushboolean(L, given);
    return 1;
}

// town.mercenary_unequip(slot): take what our hireling wears in a body slot
// onto the empty cursor, as a click on that slot of her screen does (request
// 0x61 with the slot: 1 head, 3 body, 4 and 5 her hands).
int TownMercenaryUnequip(lua_State* L) {
    Unit* player = RequirePlayer();
    if (player->inventory && player->inventory->cursorItem) throw Script::Error("the cursor already holds an item");
    const int slot = Script::ArgInt(L, 1);
    if (slot < 1 || slot > 10) throw Script::Error("body location must be 1 to 10");
    Unit* hireling = OurHireling(player);
    if (!hireling) throw Script::Error("no hireling in sight");
    const std::string block = HirelingRequestBlock(player, hireling);
    if (!block.empty()) throw Script::Error("the server would ignore it: " + block);
    const uint8_t packet[3] = { 0x61, (uint8_t)slot, 0 };
    SendPacket(packet, sizeof(packet));
    return 0;
}

// The hireling she has lost, as the server told the client (packet 0x9B,
// handled at 0x45EAC0 by SetPlayersMercInfo, 0x4B6980): her name's string,
// 0xFFFF with none to bring back, and what bringing her back costs. A
// hireling who died in an earlier game is in no roster: this is all the
// client has of her.
auto const DeadHirelingName = reinterpret_cast<const uint16_t*>(0x725494);
auto const DeadHirelingCost = reinterpret_cast<const int32_t*>(0x7C0DD0);

// town.dead_mercenary() -> { cost } when we have a dead hireling to bring back, or nil.
int TownDeadMercenary(lua_State* L) {
    RequirePlayer();
    if (*DeadHirelingName == 0xFFFF) return 0;
    lua_newtable(L);
    Script::SetField(L, "cost", *DeadHirelingCost);
    return 1;
}

// town.resurrect(npc): ask the hireling NPC whose menu is open to bring our
// dead hireling back, for the gold it costs. What the menu's own option
// sends (NPCMENU_RequestMercResurrect, 0x4B1DD0): request 0x62 with the
// NPC's id. The menu's wait dialog is not put up, so the server's answer
// (0x2A) finds the menu in its ordinary state and does nothing with it
// (NPCMENU_HandleTradePacket, 0x4B6390): the script sees the outcome in
// town.mercenary() on a later tick.
int TownResurrect(lua_State* L) {
    RequirePlayer();
    Unit* npc = ArgNpc(L, 1);
    if (!UIOpen(NpcMenuFlag)) throw Script::Error("talk to the hireling NPC first");
    if (*DeadHirelingName == 0xFFFF) throw Script::Error("no dead hireling to bring back");
    uint8_t packet[5] = { 0x62 };
    memcpy(packet + 1, &npc->guid, 4);
    SendPacket(packet, sizeof(packet));
    return 0;
}

const bool registered = (Script::RegisterModule(Script::InGame, [](lua_State* L) {
    static const luaL_Reg functions[] = {
        { "dialog", Script::Bind<TownDialog> },
        { "dismiss", Script::Bind<TownDismiss> },
        { "trade", Script::Bind<TownTrade> },
        { "close", Script::Bind<TownClose> },
        { "respec", Script::Bind<TownRespec> },
        { "price", Script::Bind<TownPrice> },
        { "sell_value", Script::Bind<TownSellValue> },
        { "buy", Script::Bind<TownBuy> },
        { "sell", Script::Bind<TownSell> },
        { "repair_quote", Script::Bind<TownRepairQuote> },
        { "repair_all", Script::Bind<TownRepairAll> },
        { "hire_offers", Script::Bind<TownHireOffers> },
        { "hire", Script::Bind<TownHire> },
        { "mercenary", Script::Bind<TownMercenary> },
        { "dead_mercenary", Script::Bind<TownDeadMercenary> },
        { "mercenary_wears", Script::Bind<TownMercenaryWears> },
        { "mercenary_equip", Script::Bind<TownMercenaryEquip> },
        { "mercenary_drink", Script::Bind<TownMercenaryDrink> },
        { "mercenary_unequip", Script::Bind<TownMercenaryUnequip> },
        { "resurrect", Script::Bind<TownResurrect> },
        { nullptr, nullptr },
    };
    lua_newtable(L);
    luaL_setfuncs(L, functions, 0);
    lua_setglobal(L, "town");
}), true);

}

}
