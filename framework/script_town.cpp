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

// town.mercenary() -> { id, class_id, area, life_percent, dead, near, hireling, skills } for our hireling, or nil.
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
        // player's room or one in its list of neighbours (SCMD_0x61_MercEquipItem 0x54D430
        // asks AreUnitsInNeighboredRooms 0x65A590 and otherwise ignores the request without
        // an answer). The client holds the same lists (Room1.nearRooms, nearCount).
        bool beside = false;
        if (pet->removed == FALSE) {
            Unit* merc = FindUnit(UnitType::Monster, pet->guid);
            Room1* mine = UnitRoom(player);
            Room1* hers = merc ? UnitRoom(merc) : nullptr;
            if (mine && hers) {
                beside = mine == hers;
                for (int i = 0; !beside && mine->nearRooms && i < mine->nearCount && i < 64; ++i)
                    beside = mine->nearRooms[i] == hers;
            }
        }
        Script::SetField(L, "near", beside);
        HireData data = {};
        const BOOL expansion = *ExpansionGame;
        const int act = GetMercAct(expansion, pet->classId, (uint32_t)pet->nameId & 0xFFFF);
        if (RollMercStats(expansion, player, pet->seed, act, Difficulty(), &data)) SetHirelingKind(L, expansion, act, data.id);
        return 1;
    }
    return 0;
}

// Our living hireling's unit, while the client has her in sight; or null.
Unit* OurHireling(Unit* player) {
    int guard = 0;
    for (const PetRecord* pet = *reinterpret_cast<PetRecord* const*>(0x7BB5BC); pet && guard++ < 64; pet = pet->next) {
        if (pet->type == 7 && pet->owner == player->guid && pet->removed == FALSE) return FindUnit(UnitType::Monster, pet->guid);
    }
    return nullptr;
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
// she may not wear it or is not in sight.
int TownMercenaryEquip(lua_State* L) {
    auto* host = Script::HostFor(L);
    Unit* player = RequirePlayer();
    Unit* held = player->inventory ? player->inventory->cursorItem : nullptr;
    if (!held) throw Script::Error("the cursor holds no item");
    Unit* hireling = OurHireling(player);
    const bool wears = hireling && HirelingCanWear(hireling, held) != 0;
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
            + " item=" + std::to_string(itemId) + " transport=" + transport);
    }
    lua_pushboolean(L, wears);
    return 1;
}

// town.mercenary_drink() -> bool: give the potion on the cursor to our
// hireling, as dropping it on her portrait does. The same request as handing
// her an item (0x61 with a zero): the server uses a healing, thawing or
// antidote potion on her and takes it off the cursor (MERC_CanEquipItem,
// 0x54D230). False, with nothing sent, when the cursor item is none of those
// (Misc.txt codes hp1 to hp5, yps, wms) or she is not in sight.
int TownMercenaryDrink(lua_State* L) {
    Unit* player = RequirePlayer();
    Unit* held = player->inventory ? player->inventory->cursorItem : nullptr;
    if (!held) throw Script::Error("the cursor holds no item");
    const uint8_t* txt = GetItemsTxt((uint32_t)held->classId);
    const bool potion = txt && ((txt[0x80] == 'h' && txt[0x81] == 'p' && txt[0x82] >= '1' && txt[0x82] <= '5')
        || memcmp(txt + 0x80, "yps", 3) == 0 || memcmp(txt + 0x80, "wms", 3) == 0);
    const bool given = potion && OurHireling(player) != nullptr;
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
    if (!OurHireling(player)) throw Script::Error("no hireling in sight");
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
