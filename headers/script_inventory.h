#pragma once

#include "headers/script_game.h"
#include "headers/script_host.h"
#include <cstring>

namespace Game {

inline const char* ItemLocation(uint32_t mode) {
    static const char* locations[] = { "container", "equipped", "belt", "ground", "cursor", "dropping", "socketed" };
    return mode < 7 ? locations[mode] : "unknown";
}

struct ItemSlotTxt {
    char code[5];
    uint8_t width, height;
    bool present;
};

inline ItemSlotTxt ReadItemSlotTxt(const uint8_t* txt) {
    if (!txt) return {};
    ItemSlotTxt slot{{}, txt[0x10F], txt[0x110], true};
    std::memcpy(slot.code, txt + 0x80, 4);
    for (int i = 3; i >= 0 && slot.code[i] == ' '; --i) slot.code[i] = 0;
    return slot;
}

inline void SetItemSlotTxt(lua_State* L, const ItemSlotTxt& slot) {
    if (!slot.present) return;
    Script::SetField(L, "code", slot.code);
    Script::SetField(L, "width", int(slot.width));
    Script::SetField(L, "height", int(slot.height));
}

struct ItemSlotPlacement {
    int page, x, y;
    bool hasGrid;
};

inline ItemSlotPlacement ReadItemSlotPlacement(const Unit& unit, const ItemData* data) {
    if (!data) return {-1, 0, 0, false};
    if (unit.mode == 3 || !unit.path) return {data->page, 0, 0, false};
    const auto& path = *static_cast<const StaticPath*>(unit.path);
    return {data->page, path.x, path.y, true};
}

inline void SetItemSlotGrid(lua_State* L, const ItemSlotPlacement& slot) {
    if (slot.hasGrid) {
        Script::SetField(L, "grid_x", slot.x);
        Script::SetField(L, "grid_y", slot.y);
    }
}

constexpr int InventoryListLimit = 1024;

template<class Visit>
int VisitInventoryItems(const Unit* player, const Unit* owner, Visit visit) {
    if (!owner->inventory) return 0;
    int count = 0;
    for (Unit* item = owner->inventory->firstItem; item && count < InventoryListLimit;
        item = item->data ? static_cast<ItemData*>(item->data)->nextInInventory : nullptr) {
        visit(item, count++);
    }
    if (Unit* cursor = owner == player ? player->inventory->cursorItem : nullptr)
        visit(cursor, count++);
    return count;
}

template<class ReadPlayer, class ReadTxt>
int ReadAndPushInventorySlots(lua_State* L, ReadPlayer readPlayer, ReadTxt readTxt) {
    if (lua_gettop(L) != 0) throw Script::Error("inventory_slots takes no arguments");
    struct Slot {
        uint32_t id, mode, type;
        int classId;
        ItemSlotTxt txt;
        ItemSlotPlacement placement;
    };
    // Only populated rows are written. Lua allocations may run finalizers after capture.
    Slot slots[InventoryListLimit + 1];
    const Unit* player = readPlayer();
    const int count = VisitInventoryItems(player, player, [&](const Unit* item, int index) {
        slots[index] = {item->guid, item->mode, item->type, item->classId,
            ReadItemSlotTxt(readTxt(uint32_t(item->classId))),
            ReadItemSlotPlacement(*item, static_cast<const ItemData*>(item->data))};
    });
    lua_createtable(L, count, 0);
    for (int i = 0; i < count; ++i) {
        const Slot& slot = slots[i];
        lua_createtable(L, 0, 5 + (slot.txt.present ? 3 : 0) +
            (slot.placement.page >= 0 ? 1 : 0) + (slot.placement.hasGrid ? 2 : 0));
        Script::SetField(L, "id", double(slot.id));
        Script::SetField(L, "type_id", int(slot.type));
        Script::SetField(L, "class_id", slot.classId);
        Script::SetField(L, "mode", int(slot.mode));
        Script::SetField(L, "location", ItemLocation(slot.mode));
        SetItemSlotTxt(L, slot.txt);
        if (slot.placement.page >= 0) Script::SetField(L, "page", slot.placement.page);
        SetItemSlotGrid(L, slot.placement);
        lua_rawseti(L, -2, i + 1);
    }
    return 1;
}

// The native total also prices charges and replenishment. Only items in
// the durability branch of 0x62FE60 can supply durability receipts.
template<class Price, class CanRepair, class HasDurability, class Maximum, class Stat>
int ReadAndPushRepairQuote(lua_State* L, const Inventory* inventory, Price price,
    CanRepair canRepair, HasDurability hasDurability, Maximum maximum, Stat stat) {
    Unit* const* cells = ExistingBodySlots(inventory);
    if (!cells) {
        lua_pushnil(L);
        lua_pushliteral(L, "inventory_unavailable");
        return 2;
    }
    struct Target { uint32_t id; int durability; };
    Target targets[13];
    int count = 0;
    for (int i = 0; i < 13; ++i) {
        Unit* item = cells[i];
        if (!item || !canRepair(item) || !hasDurability(item)) continue;
        const int most = maximum(item);
        if (most > 0 && stat(item, 72, 0) != most)
            targets[count++] = {item->guid, most};
    }
    const int bill = price();
    // Lua allocations can run finalizers. Publish only the frozen values.
    lua_pushinteger(L, bill);
    lua_createtable(L, 0, count);
    for (int i = 0; i < count; ++i) {
        lua_pushnumber(L, double(targets[i].id));
        lua_pushinteger(L, targets[i].durability);
        lua_rawset(L, -3);
    }
    return 2;
}

} // namespace Game
