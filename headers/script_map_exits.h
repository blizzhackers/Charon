#pragma once

#include "headers/script_game.h"
#include "headers/script_map_cache.h"
#include <algorithm>

namespace ScriptMap {

// Both capture paths visit rooms in native list order, after attempting activation.
// The collector owns only copied rows and destination IDs.
class LevelExitCapture {
public:
    explicit LevelExitCapture(int id) : id(id) {}

    void AddRoom(const Game::Room2& room) {
        for (const auto* preset = room.presets; preset; preset = preset->next) {
            // Coordinates and completeness come from warp presets. Other preset
            // fields, including door data, are outside the topology capture.
            if (preset->type != Game::UnitType::Warp) continue;
            bool matched = false;
            for (const auto* tile = room.tiles; tile; tile = tile->next) {
                if (!tile->lvlWarp || *tile->lvlWarp != preset->classId) continue;
                if (!tile->destination || !tile->destination->level) {
                    snapshot.complete = false;
                    continue;
                }
                matched = true;
                snapshot.rows.push_back({tile->destination->level->id, room.tileX * 5 + preset->localX,
                    room.tileY * 5 + preset->localY, true});
            }
            if (!matched) snapshot.complete = false;
        }
        if (!room.room1 || (room.nearCount > 0 && !room.nearRooms)) snapshot.complete = false;
        for (int i = 0; i < room.nearCount && room.nearRooms; ++i) {
            const auto* neighbour = room.nearRooms[i];
            if (!neighbour || !neighbour->level) snapshot.complete = false;
            else if (neighbour->level->id != id) adjacent.push_back(neighbour->level->id);
        }
    }

    ExitSnapshot Finish() && {
        std::sort(adjacent.begin(),adjacent.end());
        adjacent.erase(std::unique(adjacent.begin(),adjacent.end()),adjacent.end());
        for (int other : adjacent) {
            const bool known = std::any_of(snapshot.rows.begin(),snapshot.rows.end(),
                [other](const ExitInfo& e) { return e.level == other; });
            if (!known) snapshot.rows.push_back({other,0,0,false});
        }
        return std::move(snapshot);
    }

private:
    const int id;
    ExitSnapshot snapshot;
    std::vector<int> adjacent;
};

} // namespace ScriptMap
