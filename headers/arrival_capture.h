#pragma once

#include "pathfinding.h"
#include "navigation_fields.h"
#include "script_collision.h"
#include <stdexcept>

namespace ScriptMap {

struct ArrivalCapture {
    Pathing::Grid collision;
    std::vector<uint8_t> occupied;
    std::vector<uint16_t> liveBits; // exact queried bits; zero for unqueried cells
};

// Frozen capture is sufficient for projection alone. Advance starts each search
// in its own phase from these inputs, and never exposes partial deadlines.
struct ArrivalSearches {
    ArrivalCapture capture;
    std::vector<Pathing::ArrivalSource> sources;
    std::vector<Pathing::ContactArrivalSource> contactSources;
    Pathing::Point center;
    double playerSpeed = 0;
    int playerSizeX = 0;
    std::unique_ptr<Pathing::NavigationFieldSearch> geometry;
    std::unique_ptr<Pathing::MonsterArrivalSearch> player, monsters;
    std::unique_ptr<Pathing::ContactArrivalSearch> contacts;
    bool geometryDone = false, playerDone = false, monstersDone = false;
    bool contactRequested = false, contactDone = false, failed = false;
    void ValidateInputs() const {
        const auto& grid = capture.collision;
        const Pathing::ArrivalSource start{center.x,center.y,playerSpeed};
        Pathing::MonsterArrivalSearch::ValidateInputs(grid,&start,1);
        Pathing::MonsterArrivalSearch::ValidateInputs(grid,sources.data(),sources.size());
        if (capture.occupied.size() != grid.blocked.size())
            throw std::invalid_argument("navigation field: occupancy size does not match dimensions");
        if (contactRequested) Pathing::ContactArrivalSearch::ValidateInputs(grid,contactSources,playerSizeX);
    }
    bool Complete() const {
        return !failed && geometryDone && playerDone && monstersDone && (!contactRequested || contactDone);
    }
    bool Advance(size_t work) {
        if (failed) throw std::logic_error("arrival field search failed");
        if (!work) return Complete();
        const auto& grid = capture.collision;
        try {
            if (!geometryDone) {
                if (!geometry) geometry = std::make_unique<Pathing::NavigationFieldSearch>(grid);
                geometryDone = geometry->Step(work);
            } else if (!playerDone) {
                if (!player) {
                    Pathing::Grid playerGrid = grid;
                    for (size_t i = 0; i < playerGrid.blocked.size(); ++i) playerGrid.blocked[i] |= capture.occupied[i];
                    player = std::make_unique<Pathing::MonsterArrivalSearch>(playerGrid,
                        std::vector<Pathing::ArrivalSource>{{center.x,center.y,playerSpeed}});
                }
                playerDone = player->Step(work);
            } else if (!monstersDone) {
                if (!monsters) monsters = std::make_unique<Pathing::MonsterArrivalSearch>(grid,sources);
                monstersDone = monsters->Step(work);
            } else if (contactRequested && !contactDone) {
                if (!contacts) contacts = std::make_unique<Pathing::ContactArrivalSearch>(grid,contactSources,playerSizeX);
                contactDone = contacts->Step(work);
            }
            return Complete();
        } catch (...) { failed = true; throw; }
    }
    Pathing::ContactArrivalWork ContactWork() const {
        return contacts ? contacts->Work() : Pathing::ContactArrivalWork{};
    }
    const std::vector<double>& Deadlines() const {
        if (!Complete()) throw std::logic_error("arrival field is not complete");
        return contactRequested ? contacts->Result() : monsters->Result();
    }
};

// Copies only known cells; the live reader must return collision bits (0x27 for
// unloaded space). Cached static blockers remain, while live doors are restored.
template<class ReadLive>
ArrivalCapture CaptureArrivalGrid(const Pathing::Grid& cached, Pathing::Point center,
    int radius, uint16_t level, const ActorFootprint& own,
    const std::vector<ActorFootprint>& others, ReadLive readLive) {
    if (radius < 1 || radius > 40 || !level ||
        int64_t(center.x)-radius < INT32_MIN || int64_t(center.x)+radius+1 > INT32_MAX ||
        int64_t(center.y)-radius < INT32_MIN || int64_t(center.y)+radius+1 > INT32_MAX)
        throw std::invalid_argument("arrival capture: invalid window");
    if (cached.width <= 0 || cached.height <= 0 ||
        int64_t(cached.originX)+cached.width > INT32_MAX || int64_t(cached.originY)+cached.height > INT32_MAX ||
        uint64_t(cached.width)*cached.height != cached.blocked.size() || cached.level.size() != cached.blocked.size())
        throw std::invalid_argument("arrival capture: invalid cached grid");
    if (!SupportedFootprint(own) || own.x != center.x || own.y != center.y || (own.flags & StaticMask))
        throw std::invalid_argument("arrival capture: unsupported own footprint");
    for (const auto& actor : others)
        if (!SupportedFootprint(actor) || (actor.flags & StaticMask))
            throw std::invalid_argument("arrival capture: unsupported actor footprint");
    ArrivalCapture result;
    auto& grid = result.collision;
    grid.originX = center.x-radius;
    grid.originY = center.y-radius;
    grid.width = grid.height = 2*radius+1;
    grid.blocked.assign(size_t(grid.width)*grid.height,1);
    result.occupied.assign(grid.blocked.size(),0);
    result.liveBits.assign(grid.blocked.size(),0);
    for (int y = grid.originY; y < grid.originY+grid.height; ++y) {
        for (int x = grid.originX; x < grid.originX+grid.width; ++x) {
            if (!cached.Contains(x,y) || cached.LevelAt(x,y) != level) continue;
            const size_t i = grid.Index(x,y);
            const uint16_t live = uint16_t(readLive(x,y));
            result.liveBits[i] = live;
            const uint16_t fixed = StaticCollision(live);
            grid.blocked[i] = cached.blocked[cached.Index(x,y)] || fixed;
            const uint16_t self = ActorCollisionAt(own,x,y);
            uint16_t restored = 0;
            if (self & ActorMask)
                for (const auto& actor : others) restored |= ActorCollisionAt(actor,x,y);
            result.occupied[i] = LiveOccupancy(live,self,restored) != 0;
        }
    }
    return result;
}

}
