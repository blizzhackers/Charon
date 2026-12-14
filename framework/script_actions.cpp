/**
 * Lua `act` module: make the local player act through the client's own paths.
 *
 * Movement, casting and interaction use the client dispatcher that starts
 * local prediction and then sends the request (UNITMODE_ExecuteSkillAction), so
 * the player animates exactly as for a mouse click. Requests that the client
 * only forwards (stat/skill points, pickup, waypoint) send the same packets the
 * UI sends. Every call returns immediately; observe results through `game`.
 */
#include "headers/common.h"
#include "headers/remote.h"
#include "headers/script_game.h"
#include "headers/script_motion.h"
#include "headers/script_map_cache.h"
#include "headers/script_host.h"
#include "headers/script_stat_requests.h"
#include "headers/player_count.h"
#include "headers/belt_slots.h"
#include <cmath>

namespace ScriptActions {

using namespace Game;

namespace {

enum Action {
    WalkToLocation = 0x01, WalkToUnit = 0x02, RunToLocation = 0x03, RunToUnit = 0x04,
    LeftOnLocation = 0x05, LeftOnUnit = 0x06, LeftOnUnitShift = 0x07,
    RightOnLocation = 0x0C, RightOnUnit = 0x0D, RightOnUnitShift = 0x0E,
    Interact = 0x13,
};

Unit* RequirePlayer() {
    Unit* player = Player();
    if (!player) throw Script::Error("not in game");
    if (LeavingGame()) throw Script::Error("leaving the game");
    return player;
}

uint32_t ArgType(lua_State* L, int index) {
    static const char* names[UnitTypeCount] = { "player", "monster", "object", "missile", "item", "warp" };
    if (lua_type(L, index) == LUA_TSTRING) {
        const std::string name = Script::ArgString(L, index);
        for (uint32_t t = 0; t < UnitTypeCount; ++t) {
            if (name == names[t]) return t;
        }
        throw Script::Error("unknown unit type '" + name + "'");
    }
    const int type = Script::ArgInt(L, index);
    if (type < 0 || type >= UnitTypeCount) throw Script::Error("unit type out of range");
    return (uint32_t)type;
}

// Accepts (type, id) or a unit snapshot table at `index`; returns the next argument index.
int ArgTarget(lua_State* L, int index, uint32_t& type, uint32_t& guid) {
    if (lua_type(L, index) == LUA_TTABLE) {
        Script::RawField(L, index, "type_id");
        Script::RawField(L, index, "id");
        const bool valid = lua_isnumber(L, -2) && lua_isnumber(L, -1);
        type = (uint32_t)lua_tonumber(L, -2);
        guid = (uint32_t)lua_tonumber(L, -1);
        lua_pop(L, 2);
        if (!valid || type >= UnitTypeCount) throw Script::Error("unit table needs type_id and id");
        return index + 1;
    }
    type = ArgType(L, index);
    guid = (uint32_t)Script::ArgNumber(L, index + 1);
    return index + 2;
}

bool IsRight(lua_State* L, int index) {
    const std::string hand = Script::ArgString(L, index);
    if (hand == "left") return false;
    if (hand == "right") return true;
    throw Script::Error("hand must be 'left' or 'right'");
}

// act.players(count) -> bool: submit only the local /players command and confirm acceptance.
int ActPlayers(lua_State* L) {
    int count;
    if (!CharonPlayers::ScriptCount(Script::ArgNumber(L, 1), count))
        throw Script::Error("players count must be an integer from 1 to 8");
    RequirePlayer();
    if (!CharonPlayers::Supported(ClientGameType()))
        throw Script::Error("players count requires a local game host");
    CharonPlayers::Command command(count);
    const uint32_t before = CharonPlayers::Configured().revision;
    CharonPlayers::InvokeParser(0x47C420, command);
    lua_pushboolean(L, CharonPlayers::Configured().Acknowledges(before, count));
    return 1;
}

struct NativeCoordinateMove {
    static Unit* Actor() { return RequirePlayer(); }
    static Unit* CurrentActor() { return *PlayerUnit; }

    static bool Dispatch(Unit* player, int x, int y, bool walk) {
        return MovePlayerTo(player, x, y, walk ? WalkToLocation : RunToLocation) != FALSE;
    }

    static MoveState Capture(Unit* player) {
        MoveState out{};
        out.frame = *ClientFrame;
        out.gameId = Scripting::CurrentGameId();
        out.mapRevision = ScriptMap::CollisionRevision();
        if (LeavingGame()) { out.reason = "leaving_game"; return out; }
        if (player && player->type == UnitType::Player) {
            out.actor = reinterpret_cast<uintptr_t>(player);
            out.playerId = player->guid;
            const auto* path = static_cast<const DynamicPath*>(player->path);
            if (path && path->owner == player) out.area = UnitLevelId(player);
        }
        out.reason = CaptureMotion(player, out.frame, FindUnit, out.motion);
        return out;
    }
};

// act.move_to(type, id | unit [, walk])
int ActMoveTo(lua_State* L) {
    Unit* player = RequirePlayer();
    uint32_t type, guid;
    const int next = ArgTarget(L, 1, type, guid);
    const bool walk = Script::OptBool(L, next, false);
    if (!FindUnit(type, guid)) throw Script::Error("unit not found");
    ExecuteAction(walk ? WalkToUnit : RunToUnit, player, (int)type, (int)guid, 0);
    return 0;
}

// act.select_skill(hand, skillId [, ownerItemId]) -> bool
int ActSelectSkill(lua_State* L) {
    Unit* player = RequirePlayer();
    const bool right = IsRight(L, 1);
    const int skillId = Script::ArgInt(L, 2);
    const int owner = Script::OptInt(L, 3, -1);
    if (!GetSkillByIdAndOwner(player, skillId, owner)) {
        lua_pushboolean(L, 0);
        return 1;
    }
    // Same order as the skill hotkey path: request, then the local selection.
    uint8_t packet[9];
    packet[0] = 0x3C;
    *reinterpret_cast<uint32_t*>(packet + 1) = (uint32_t)skillId | (right ? 0 : 0x80000000u);
    *reinterpret_cast<int32_t*>(packet + 5) = owner;
    SendPacket(packet, sizeof(packet));
    (right ? SelectSkillRight : SelectSkillLeft)(player, skillId, owner);
    lua_pushboolean(L, 1);
    return 1;
}

int ExecuteCast(lua_State* L, Unit* player, bool right, int action, bool unitTarget,
    uint32_t first, uint32_t second) {
    const uint32_t frame = *ClientFrame;
    const int area = UnitLevelId(player);
    const CastStartSnapshot before = CaptureCastStart(player, right, FindUnit);
    ExecuteAction(action, player, (int)first, (int)second, 0);
    // All live reads finish before allocating the receipt in Lua.
    const CastStartSnapshot after = CaptureCastStart(Player(), right, FindUnit);
    const bool started = CastAnimationStarted(before, after, unitTarget, first, second);
    lua_newtable(L);
    Script::SetField(L, "started", started);
    Script::SetField(L, "frame", double(frame));
    Script::SetField(L, "player_id", double(before.playerId));
    Script::SetField(L, "area", area);
    Script::SetField(L, "action", action);
    Script::SetField(L, "hand", right ? "right" : "left");
    Script::SetField(L, "skill_id", before.selectedId);
    Script::SetField(L, "skill_owner", before.selectedOwner);
    Script::SetField(L, "skill_mode", before.selectedMode);
    Script::SetField(L, "current_skill_id", after.currentId);
    Script::SetField(L, "current_skill_owner", after.currentOwner);
    Script::SetField(L, "before_mode", double(before.mode));
    Script::SetField(L, "after_mode", double(after.mode));
    Script::SetField(L, "phase256", after.phase);
    Script::SetField(L, "cycle256", after.cycle);
    Script::SetField(L, "speed256", after.speed);
    Script::SetField(L, "ordinary_valid", after.ordinaryValid);
    if (unitTarget) {
        Script::SetField(L, "target_type", int(first));
        Script::SetField(L, "target_id", double(second));
    }
    else {
        Script::SetField(L, "x", int(first));
        Script::SetField(L, "y", int(second));
    }
    return 1;
}

// act.cast(hand, x, y): request the skill and observe synchronous animation start.
int ActCast(lua_State* L) {
    Unit* player = RequirePlayer();
    const bool right = IsRight(L, 1);
    const int x = Coord(L, 2), y = Coord(L, 3);
    return ExecuteCast(L, player, right, right ? RightOnLocation : LeftOnLocation, false, x, y);
}

// act.cast_at(hand, type, id | unit [, standStill])
int ActCastAt(lua_State* L) {
    Unit* player = RequirePlayer();
    const bool right = IsRight(L, 1);
    uint32_t type, guid;
    const int next = ArgTarget(L, 2, type, guid);
    const bool standStill = Script::OptBool(L, next, false);
    if (!FindUnit(type, guid)) throw Script::Error("unit not found");
    const int action = right ? (standStill ? RightOnUnitShift : RightOnUnit) : (standStill ? LeftOnUnitShift : LeftOnUnit);
    return ExecuteCast(L, player, right, action, true, type, guid);
}

// act.interact(unit): what clicking on the unit does: walks up if needed, then
// talks, opens, uses a waypoint, portal or stairs, or picks up a corpse.
int ActInteract(lua_State* L) {
    Unit* player = RequirePlayer();
    uint32_t type, guid;
    ArgTarget(L, 1, type, guid);
    Unit* target = FindUnit(type, guid);
    if (!target) throw Script::Error("unit not found");
    InteractWithUnit(player, target);
    return 0;
}

// act.interact_now(unit): interact immediately without approaching (must be in range).
int ActInteractNow(lua_State* L) {
    Unit* player = RequirePlayer();
    uint32_t type, guid;
    ArgTarget(L, 1, type, guid);
    if (!FindUnit(type, guid)) throw Script::Error("unit not found");
    ExecuteAction(Interact, player, (int)type, (int)guid, 0);
    return 0;
}

// Use the stock immediate object-click gate, without its walk fallback.
int ActUseShrine(lua_State* L) {
    Unit* player = RequirePlayer();
    uint32_t type, guid;
    ArgTarget(L, 1, type, guid);
    const int expected = Script::ArgInt(L, 2);
    Unit* object = type == UnitType::Object ? FindUnit(type, guid) : nullptr;
    const bool allowed = expected == 1 || expected == 2 || expected == 3 || expected == 14 || expected == 15;
    const bool onFoot = player->mode == 1 || player->mode == 2 || player->mode == 3;
    const bool ready = allowed && ClientGameType() == 0 && onFoot && player->data &&
        !static_cast<const PlayerData*>(player->data)->pending &&
        !(player->inventory && player->inventory->cursorItem);
    const bool inReach = ready && object && object->mode == 0 && (object->flags & 2) &&
        ShrineCode(object) == expected && UnitRoom(player) && UnitRoom(object) &&
        // Keep room for the next ordinary step before the server handles the click.
        (player->mode == 1 || UnitDistance(player, object) <= 2) &&
        ObjectInInteractRange(player, object) && !InteractingCollision(player, object, 0x804);
    if (inReach) ExecuteAction(Interact, player, int(type), int(guid), 0);
    lua_pushboolean(L, inReach);
    return 1;
}

// A distant or blocked 0x16 request starts a server-side approach. Both the
// read-only query and nearby pickup use the same live client gate.
bool PickupInReach(Unit* player, Unit* item) {
    return item->mode == 3 && UnitRoom(player) && UnitRoom(item)
        && UnitDistance(player, item) <= 4 && !InteractingCollision(player, item, 0x804);
}

// act.pickup_in_reach(itemId | item) -> whether the nearby pickup gate passes
int ActPickupInReach(lua_State* L) {
    if (lua_gettop(L) != 1) throw Script::Error("pickup_in_reach expects one item");
    const bool table = lua_type(L, 1) == LUA_TTABLE;
    if (table) {
        Script::RawField(L, 1, "type_id");
        const bool itemType = lua_type(L, -1) == LUA_TNUMBER && lua_tonumber(L, -1) == UnitType::Item;
        lua_pop(L, 1);
        if (!itemType) throw Script::Error("not an item");
        Script::RawField(L, 1, "id");
    }
    const int index = table ? -1 : 1;
    const double id = lua_type(L, index) == LUA_TNUMBER ? lua_tonumber(L, index) : -1.0;
    if (table) lua_pop(L, 1);
    if (!std::isfinite(id) || id < 0 || id > 4294967295.0 || std::floor(id) != id)
        throw Script::Error("item id must be an unsigned 32-bit integer");
    Unit* player = Player();
    Unit* item = player && !LeavingGame() ? FindUnit(UnitType::Item, static_cast<uint32_t>(id)) : nullptr;
    lua_pushboolean(L, item && PickupInReach(player, item));
    return 1;
}

// act.pickup(itemId | item [, toCursor [, nearbyOnly]]) -> request sent
int ActPickup(lua_State* L) {
    Unit* player = RequirePlayer();
    uint32_t type = UnitType::Item, guid;
    int next = 2;
    if (lua_type(L, 1) == LUA_TTABLE) next = ArgTarget(L, 1, type, guid);
    else guid = (uint32_t)Script::ArgNumber(L, 1);
    const bool toCursor = Script::OptBool(L, next, false);
    const bool nearbyOnly = Script::OptBool(L, next + 1, false);
    Unit* item = type == UnitType::Item ? FindUnit(UnitType::Item, guid) : nullptr;
    if (!item) throw Script::Error("item not found");
    if (nearbyOnly && !PickupInReach(player, item)) {
        lua_pushboolean(L, false);
        return 1;
    }
    uint8_t packet[13] = { 0x16 };
    *reinterpret_cast<uint32_t*>(packet + 1) = UnitType::Item;
    *reinterpret_cast<uint32_t*>(packet + 5) = guid;
    *reinterpret_cast<uint32_t*>(packet + 9) = toCursor ? 1 : 0;
    SendPacket(packet, sizeof(packet));
    lua_pushboolean(L, true);
    return 1;
}

// The belt as the client holds it runs behind the server's for a moment after
// a drink. The server answers the drink (0x26, SERVER_UseItemAtCoords
// 0x562390) with the potion's removal at once, but the potions above it in
// the column slide down in ITEMMODE_SortBeltColumn (0x55EDC0), which only
// queues them (UpsertToUpdateList 0x63CC70) for the end of the server's
// frame, when each goes out as 0x9D action 0x15. A shift-click to the belt
// (0x63, SCMD_0x63_ItemToBeltAuto 0x54D520) is answered at once as well: sent
// behind a drink it lands, for the client, in the cell the sliding potion has
// not left yet. HandleItemPutInBelt (0x4C4130) does not check that
// placement, the potion is left in no inventory, and when it slides in its
// turn HandleItemUpdateStats (0x4C4C70) stops the game at Item.cpp line 3166.
// The game's own shift-click cannot follow a drink within a frame; a script
// can. So nothing is sent to the belt while a potion that was drunk is still
// in it, or while a column has a potion above an empty cell.
uint32_t beltDrinkGuid = 0;  // the potion the last drink was asked of
uint32_t beltDrinkFrame = 0; // and the client frame it was asked on
// A drink the server refused leaves its potion where it was: after this many
// client frames (two seconds) it is no longer waited for.
constexpr uint32_t BeltDrinkFrames = 50;

// The belt potion in a slot, by the client's own item list (mode 2 is the
// belt, and a carried item's path x is its cell: see PushItem).
Unit* BeltItem(Unit* player, int slot) {
    for (Unit* item = player->inventory ? player->inventory->firstItem : nullptr; item;
        item = item->data ? static_cast<ItemData*>(item->data)->nextInInventory : nullptr) {
        if (item->mode == 2 && item->path && static_cast<StaticPath*>(item->path)->x == slot) return item;
    }
    return nullptr;
}

bool BeltSettled(Unit* player) {
    bool cell[16] = {};
    bool drinking = false;
    for (Unit* item = player->inventory ? player->inventory->firstItem : nullptr; item;
        item = item->data ? static_cast<ItemData*>(item->data)->nextInInventory : nullptr) {
        if (item->mode != 2 || !item->path) continue;
        const int32_t x = static_cast<StaticPath*>(item->path)->x;
        if (x >= 0 && x < 16) cell[x] = true;
        if (beltDrinkGuid && item->guid == beltDrinkGuid) drinking = true;
    }
    if (drinking && *ClientFrame - beltDrinkFrame < BeltDrinkFrames) return false;
    beltDrinkGuid = 0;
    for (int slot = 4; slot < 16; ++slot) {
        if (cell[slot] && !cell[slot - 4]) return false;
    }
    return true;
}

// act.use_belt(slot [, mercenary]): slot 0..15; 0..3 is the bottom row.
int ActUseBelt(lua_State* L) {
    Unit* player = RequirePlayer();
    const int slot = Script::ArgInt(L, 1);
    const bool merc = Script::OptBool(L, 2, false);
    if (slot < 0 || slot > 15) throw Script::Error("belt slot must be 0..15");
    if (!player->inventory) throw Script::Error("player has no inventory");
    // ClickBeltRight (0x498AAB..B2) returns without sending when the cursor is occupied.
    if (player->inventory->cursorItem) {
        lua_pushboolean(L, false);
        return 1;
    }
    if (Unit* item = BeltItem(player, slot)) {
        beltDrinkGuid = item->guid;
        beltDrinkFrame = *ClientFrame;
    }
    UseBeltSlot(player, slot, merc);
    return 0;
}

// act.add_stat(stat [, count]): 0 strength, 1 energy, 2 dexterity, 3 vitality.
int ActAddStat(lua_State* L) {
    Unit* player = RequirePlayer();
    const int stat = Script::ArgInt(L, 1);
    int count = Script::OptInt(L, 2, 1);
    if (stat < 0 || stat > 3) throw Script::Error("stat must be 0..3");
    // Stat 4 is the same client unspent-points stat exposed by game.me().
    if (!Script::SendStatPoints(stat, count, GetUnitStat(player, 4, 0),
        [](const uint8_t* packet, size_t size) { SendPacket(packet, (int)size); }))
        throw Script::Error("count must be positive and no greater than unspent stat points");
    return 0;
}

// act.add_skill(skillId)
int ActAddSkill(lua_State* L) {
    RequirePlayer();
    const int skill = Script::ArgInt(L, 1);
    if (skill < 0 || skill > 0xFFFF) throw Script::Error("skill id out of range");
    const uint8_t packet[3] = { 0x3B, (uint8_t)(skill & 0xFF), (uint8_t)(skill >> 8) };
    SendPacket(packet, sizeof(packet));
    return 0;
}

// act.waypoint(levelId): travel from the open waypoint panel (interact with a
// waypoint first). Mirrors the panel's own click: mark the panel closed, clear
// its selection, send the request and drop the panel flag.
int ActWaypoint(lua_State* L) {
    RequirePlayer();
    const int level = Script::ArgInt(L, 1);
    if (level <= 0 || level > 0xFF) throw Script::Error("level id out of range");
    if (!UIOpen(20)) throw Script::Error("no waypoint panel is open");
    const uint32_t waypoint = *reinterpret_cast<uint32_t*>(0x7BF07D);
    *reinterpret_cast<uint8_t*>(0x7BF085) = 1;
    *reinterpret_cast<uint8_t*>(0x7BF06C) = 0;
    *reinterpret_cast<int32_t*>(0x7BF06D) = -1;
    uint8_t packet[9] = { 0x49 };
    *reinterpret_cast<uint32_t*>(packet + 1) = waypoint;
    *reinterpret_cast<uint32_t*>(packet + 5) = (uint32_t)level;
    SendPacket(packet, sizeof(packet));
    auto setUIFlag = reinterpret_cast<DWORD(__fastcall*)(int id, int operation, int arg)>(0x455F20);
    setUIFlag(20, 1, 0);
    return 0;
}

// act.use_item(item): right-click use of an inventory item (town portal
// scroll or tome, potions).
int ActUseItem(lua_State* L) {
    Unit* player = RequirePlayer();
    uint32_t type = UnitType::Item, guid;
    if (lua_type(L, 1) == LUA_TTABLE) ArgTarget(L, 1, type, guid);
    else {
        const double id = Script::ArgNumber(L, 1);
        if (!std::isfinite(id) || id < 0 || id > 4294967295.0 || std::floor(id) != id)
            throw Script::Error("item id must be an unsigned 32-bit integer");
        guid = (uint32_t)id;
    }
    if (type != UnitType::Item) throw Script::Error("not an item");
    double x, y;
    Position(player, x, y);
    uint8_t packet[13] = { 0x20 };
    *reinterpret_cast<uint32_t*>(packet + 1) = guid;
    *reinterpret_cast<uint32_t*>(packet + 5) = (uint32_t)x;
    *reinterpret_cast<uint32_t*>(packet + 9) = (uint32_t)y;
    SendPacket(packet, sizeof(packet));
    return 0;
}

// act.to_belt(item) -> request sent: move a potion from the inventory to the
// belt (shift-click). Rechecks the same client eligibility as game.belt_slot
// immediately before sending, including pending drink/slide and cursor guards.
int ActToBelt(lua_State* L) {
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
    const uint32_t guid = (uint32_t)id;
    if (AutomaticBeltSlot(player, guid) < 0) {
        lua_pushboolean(L, false);
        return 1;
    }
    uint8_t packet[5] = { 0x63 };
    *reinterpret_cast<uint32_t*>(packet + 1) = guid;
    SendPacket(packet, sizeof(packet));
    lua_pushboolean(L, true);
    return 1;
}

uint32_t ArgItemGuid(lua_State* L, int index) {
    uint32_t type = UnitType::Item, guid;
    if (lua_type(L, index) == LUA_TTABLE) ArgTarget(L, index, type, guid);
    else guid = (uint32_t)Script::ArgNumber(L, index);
    if (type != UnitType::Item) throw Script::Error("not an item");
    return guid;
}

// act.pick_item(item): lift an item from the inventory, cube or open stash onto
// the cursor, as a left click on it does.
int ActPickItem(lua_State* L) {
    Unit* player = RequirePlayer();
    if (player->inventory && player->inventory->cursorItem) throw Script::Error("the cursor already holds an item");
    uint8_t packet[5] = { 0x19 };
    *reinterpret_cast<uint32_t*>(packet + 1) = ArgItemGuid(L, 1);
    SendPacket(packet, sizeof(packet));
    return 0;
}

// act.place_item(item, page, x, y): put the cursor item into a grid cell of
// 'inventory', 'cube' or 'stash' (the stash and cube must be open), as a left
// click on that cell does. The server rejects cells that do not fit.
int ActPlaceItem(lua_State* L) {
    Unit* player = RequirePlayer();
    if (!player->inventory || !player->inventory->cursorItem) throw Script::Error("the cursor holds no item");
    const uint32_t guid = ArgItemGuid(L, 1);
    const std::string page = Script::ArgString(L, 2);
    uint32_t buffer;
    if (page == "inventory") buffer = 0;
    else if (page == "cube") buffer = 3;
    else if (page == "stash") buffer = 4;
    else throw Script::Error("page must be 'inventory', 'cube' or 'stash'");
    const int x = Script::ArgInt(L, 3), y = Script::ArgInt(L, 4);
    if (x < 0 || y < 0 || x > 15 || y > 15) throw Script::Error("cell out of range");
    uint8_t packet[17] = { 0x18 };
    *reinterpret_cast<uint32_t*>(packet + 1) = guid;
    *reinterpret_cast<uint32_t*>(packet + 5) = (uint32_t)x;
    *reinterpret_cast<uint32_t*>(packet + 9) = (uint32_t)y;
    *reinterpret_cast<uint32_t*>(packet + 13) = buffer;
    SendPacket(packet, sizeof(packet));
    return 0;
}

// act.identify(item, scroll): read a scroll of identify on an item she
// carries, as a click on the item does once the scroll has been picked
// (the inventory's click handlers, 0x490FC0 and its kin: with the cursor in
// mode 6 they send 0x27 with the item clicked and then the scroll). The
// server wants an empty cursor. Scripts make sure the scroll is one.
int ActIdentify(lua_State* L) {
    Unit* player = RequirePlayer();
    if (player->inventory && player->inventory->cursorItem) throw Script::Error("the cursor holds an item");
    const uint32_t itemGuid = ArgItemGuid(L, 1), scrollGuid = ArgItemGuid(L, 2);
    Unit* item = FindUnit(UnitType::Item, itemGuid);
    Unit* scroll = FindUnit(UnitType::Item, scrollGuid);
    if (!item || !scroll || item == scroll) throw Script::Error("item or scroll not found");
    const ItemData* data = static_cast<const ItemData*>(item->data);
    if (!data || (data->flags & 0x10)) throw Script::Error("the item is already identified");
    uint8_t packet[9] = { 0x27 };
    *reinterpret_cast<uint32_t*>(packet + 1) = itemGuid;
    *reinterpret_cast<uint32_t*>(packet + 5) = scrollGuid;
    SendPacket(packet, sizeof(packet));
    return 0;
}

// Body locations: 1 head, 2 amulet, 3 body, 4 right hand, 5 left hand,
// 6 right ring, 7 left ring, 8 belt, 9 boots, 10 gloves.
int ArgBodySlot(lua_State* L, int index) {
    const int slot = Script::ArgInt(L, index);
    if (slot < 1 || slot > 10) throw Script::Error("body location must be 1 to 10");
    return slot;
}

// act.equip_action(item, slot [, ignore_requirements]) -> number: what
// putting `item` into the body slot would do, by the client's own check: 0
// when it does not go there or she cannot wear it yet, 1 into the empty
// slot, 5 swapping with what is worn, 2 or 7 a two-handed weapon taking the
// place of one or two held items. The item may be anywhere the client knows
// it (pack, ground, a shop). Reads only.
int ActEquipAction(lua_State* L) {
    Unit* player = RequirePlayer();
    Unit* item = FindUnit(UnitType::Item, ArgItemGuid(L, 1));
    if (!item) throw Script::Error("item not found");
    const int slot = ArgBodySlot(L, 2);
    lua_pushinteger(L, EquipActionForBodySlot(player, (uint32_t)slot, item, Script::OptBool(L, 3, false) ? 1 : 0));
    return 1;
}

// act.equip(slot) -> bool, action: put the cursor item into a body slot, as a
// click on that slot of the inventory screen does (the screen's own handler
// is called: it sends the request and clears the cursor). An item worn there
// comes back on the cursor. False with the action when the click would do
// anything but wear the item (0: it does not fit or she cannot wear it), or
// when the client's click throttle refused it: ask again on a later tick.
int ActEquip(lua_State* L) {
    Unit* player = RequirePlayer();
    Unit* held = player->inventory ? player->inventory->cursorItem : nullptr;
    if (!held) throw Script::Error("the cursor holds no item");
    const int slot = ArgBodySlot(L, 1);
    if (*CursorMode == 6 || *CursorMode == 8) throw Script::Error("the cursor is not carrying an item to wear");
    const int32_t action = EquipActionForBodySlot(player, (uint32_t)slot, held, 0);
    const bool hand = slot == 4 || slot == 5;
    const bool wears = action == 1 || action == 5 || (hand && (action == 2 || action == 7));
    const bool sent = wears && BodySlotClick[slot](player, player->inventory, (uint32_t)slot) != 0;
    lua_pushboolean(L, sent);
    lua_pushinteger(L, action);
    return 2;
}

// act.transfer_gold('deposit' | 'withdraw', amount): move gold between the
// inventory and the open stash, as the stash's gold dialogs do (button 0x14
// deposits the inventory's gold, 0x13 withdraws the stash's). Gold in the stash
// is not dropped on death.
int ActTransferGold(lua_State* L) {
    Unit* player = RequirePlayer();
    if (!UIOpen(25)) throw Script::Error("the stash is not open");
    const std::string way = Script::ArgString(L, 1);
    const int amount = Script::ArgInt(L, 2);
    int16_t button;
    int available;
    if (way == "deposit") {
        button = 0x14;
        available = GetUnitStat(player, 14, 0);
    } else if (way == "withdraw") {
        button = 0x13;
        available = GetUnitStat(player, 15, 0);
    } else {
        throw Script::Error("expected 'deposit' or 'withdraw'");
    }
    if (amount < 1 || amount > available) throw Script::Error("amount out of range");
    uint8_t packet[7] = { 0x4F };
    *reinterpret_cast<int16_t*>(packet + 1) = button;
    *reinterpret_cast<int16_t*>(packet + 3) = (int16_t)(amount >> 16);
    *reinterpret_cast<int16_t*>(packet + 5) = (int16_t)amount;
    SendPacket(packet, sizeof(packet));
    return 0;
}

// act.send(bytes): raw client request, for anything without a helper yet.
int ActSend(lua_State* L) {
    RequirePlayer();
    const std::string bytes = Script::ArgString(L, 1);
    if (bytes.empty() || bytes.size() >= 512) throw Script::Error("packet must be 1..511 bytes");
    SendPacket(bytes.data(), bytes.size());
    return 0;
}

// act.leave_game() -> bool: leave the game the way the escape menu's "Save and
// Exit Game" does, back to the menus. The game starts with "quit the application
// after this game" set; the menu clears it, then closes the game window, whose
// WM_CLOSE handler sends the leave request, and marks the leave as intended.
// A bare leave request would end Game.exe instead. Returns false if a leave is
// already under way.
int ActLeaveGame(lua_State* L) {
    RequirePlayer();
    lua_pushboolean(L, SaveAndExit());
    return 1;
}

// act.quest_log(open): use the native quest-panel command independently of key bindings.
int ActQuestLog(lua_State* L) {
    const bool open = Script::ArgBool(L, 1);
    RequirePlayer();
    const int panel = 15; // UI_QUESTSCREEN; opening requests the full quest record.
    if (UIOpen(panel) != open) ToggleQuestLog();
    lua_pushboolean(L, UIOpen(panel) == open);
    return 1;
}

// Both quest-screen open branches (0x4A4052, 0x4A40A4) send just 0x40 via
// 0x478590, which forwards that byte to the same 0x478350 sender as SendPacket.
int ActRequestQuestRefresh(lua_State*) {
    RequirePlayer();
    const uint8_t packet = 0x40;
    SendPacket(&packet, sizeof(packet));
    return 0;
}

// act.close_panel(name): close only a storage panel whose native teardown is known.
int ActClosePanel(lua_State* L) {
    const std::string name = Script::ArgString(L, 1);
    int panel;
    if (name == "stash") panel = 25;
    else if (name == "inventory") panel = 1;
    else if (name == "belt_rows") panel = 31;
    else throw Script::Error("panel must be 'stash', 'inventory' or 'belt_rows'");
    if (LeavingGame()) {
        lua_pushboolean(L, 0);
        return 1;
    }
    RequirePlayer();
    // Reset one known panel synchronously; a queued Escape may arrive after it closes.
    if (UIOpen(panel)) SetUIFlag(panel, 1, 0);
    lua_pushboolean(L, !UIOpen(panel));
    return 1;
}

// act.key(vk): press a key in the game window (UI fallback).
int ActKey(lua_State* L) {
    const int key = Script::ArgInt(L, 1);
    const HWND window = D2::hwndD2GFX_Window;
    if (!window) throw Script::Error("no game window");
    const UINT scan = MapVirtualKeyW((UINT)key, MAPVK_VK_TO_VSC);
    PostMessageW(window, WM_KEYDOWN, (WPARAM)key, 1 | (scan << 16));
    PostMessageW(window, WM_KEYUP, (WPARAM)key, 1 | (scan << 16) | 0xC0000000);
    return 0;
}

// act.ready() -> bool: the player can start a new action now.
int ActReady(lua_State* L) {
    Unit* player = Player();
    const bool ready = player && player->skills && !(player->inventory && player->inventory->cursorItem)
        && PlayerCanBeInterrupted(player, player->skills->right) != FALSE;
    lua_pushboolean(L, ready);
    return 1;
}

const bool registered = (Script::RegisterModule(Script::InGame, [](lua_State* L) {
    static const luaL_Reg functions[] = {
        { "move", Script::Bind<CoordinateMove<NativeCoordinateMove, false>> },
        { "move_observed", Script::Bind<CoordinateMove<NativeCoordinateMove, true>> },
        { "players", Script::Bind<ActPlayers> },
        { "move_to", Script::Bind<ActMoveTo> },
        { "select_skill", Script::Bind<ActSelectSkill> },
        { "cast", Script::Bind<ActCast> },
        { "cast_at", Script::Bind<ActCastAt> },
        { "interact", Script::Bind<ActInteract> },
        { "interact_now", Script::Bind<ActInteractNow> },
        { "use_shrine", Script::Bind<ActUseShrine> },
        { "pickup", Script::Bind<ActPickup> },
        { "pickup_in_reach", Script::Bind<ActPickupInReach> },
        { "use_belt", Script::Bind<ActUseBelt> },
        { "add_stat", Script::Bind<ActAddStat> },
        { "add_skill", Script::Bind<ActAddSkill> },
        { "waypoint", Script::Bind<ActWaypoint> },
        { "use_item", Script::Bind<ActUseItem> },
        { "to_belt", Script::Bind<ActToBelt> },
        { "pick_item", Script::Bind<ActPickItem> },
        { "place_item", Script::Bind<ActPlaceItem> },
        { "identify", Script::Bind<ActIdentify> },
        { "equip_action", Script::Bind<ActEquipAction> },
        { "equip", Script::Bind<ActEquip> },
        { "transfer_gold", Script::Bind<ActTransferGold> },
        { "send", Script::Bind<ActSend> },
        { "leave_game", Script::Bind<ActLeaveGame> },
        { "close_panel", Script::Bind<ActClosePanel> },
        { "key", Script::Bind<ActKey> },
        { "quest_log", Script::Bind<ActQuestLog> },
        { "request_quest_refresh", Script::Bind<ActRequestQuestRefresh> },
        { "ready", Script::Bind<ActReady> },
        { nullptr, nullptr },
    };
    lua_newtable(L);
    luaL_setfuncs(L, functions, 0);
    lua_setglobal(L, "act");
}), true);

}

}

namespace Game {

bool SaveAndExit() {
    if (LeavingGame()) return false;
    if (!Player()) throw Script::Error("not in game");
    // The escape menu owns the temporary panel state while it is open.
    if (UIOpen(9)) throw Script::Error("close the escape menu before leaving");
    const HWND window = D2::hwndD2GFX_Window;
    if (!window) throw Script::Error("no game window");
    *reinterpret_cast<BOOL*>(0x70EE8C) = FALSE; // quit application after leaving
    SendMessageA(window, WM_CLOSE, 0, 0);
    *reinterpret_cast<BOOL*>(0x7A0674) = TRUE; // leave requested
    return true;
}

int AutomaticBeltSlot(Unit* player, uint32_t itemGuid) {
    if (!player || !player->inventory || LeavingGame() || player->inventory->cursorItem
        || !ScriptActions::BeltSettled(player)) return -1;
    Unit* candidate = nullptr;
    Unit* equippedBelt = nullptr;
    std::array<Unit*, 16> cells = {};
    int count = 0;
    for (Unit* item = player->inventory->firstItem; item && count++ < 2048;
        item = item->data ? static_cast<ItemData*>(item->data)->nextInInventory : nullptr) {
        if (!item->data) continue;
        const auto data = static_cast<ItemData*>(item->data);
        if (item->guid == itemGuid && item->type == UnitType::Item && item->mode == 0 && data->page == 0)
            candidate = item;
        if (item->mode == 1 && data->bodyLocation == 8) equippedBelt = item;
        if (item->mode == 2 && item->path) {
            const int slot = static_cast<StaticPath*>(item->path)->x;
            if (slot < 0 || slot >= 16 || cells[slot]) return -1;
            cells[slot] = item;
        }
    }
    if (count > 2048 || !candidate) return -1;
    const auto txt = reinterpret_cast<const ItemsBeltTxt*>(GetItemsTxt(candidate->classId));
    if (!txt || txt->width != 1 || txt->height != 1 || !ItemBeltable(candidate)) return -1;
    const int type = equippedBelt ? GetItemBeltType(equippedBelt) : 2; // native no-belt row, 0x63C69B
    if (type < 0 || type >= 7) return -1;
    BeltsTxt belt = {};
    GetBeltsTxt(type, 0, &belt);
    std::array<bool, 16> occupied = {};
    std::array<bool, 4> compatible = {};
    for (int slot = 0; slot < 16; ++slot) occupied[slot] = cells[slot] != nullptr;
    for (int column = 0; column < 4; ++column)
        compatible[column] = cells[column] && GetItemsTxt(cells[column]->classId)
            && SamePotionKind(candidate, cells[column]);
    return BeltSlots::Find(belt.boxes, occupied, compatible, txt->autoBelt != 0, true);
}

}
