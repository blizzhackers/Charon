#pragma once

#include "headers/pathfinding.h"
#include "headers/script_host.h"
#include "headers/level_path.h"
#include <cstdint>
#include <map>
#include <memory>
#include <optional>
#include <utility>
#include <vector>

namespace ScriptMap {

// Read the published collision epoch without refreshing or building a grid.
uint64_t CollisionRevision();

struct RoomInfo {
    int x, y, width, height; // subtiles
};

struct PresetInfo {
    uint32_t type;
    int classId;
    int x, y;
};

struct DoorInfo {
    int classId;
    int x, y;
};

struct ExitInfo {
    int level;
    int x, y;
    bool warp; // tile warp (stairs, cave entrance) rather than an open border
};

struct ExitSnapshot {
    std::vector<ExitInfo> rows;
    bool complete = true;
};

struct LevelInfo {
    int id = 0;
    int x = 0, y = 0, width = 0, height = 0;
    std::vector<RoomInfo> rooms;
    std::vector<PresetInfo> presets;
    std::vector<DoorInfo> doors;
    Pathing::Grid raw; // impassable cells before clearance inflation
    std::vector<uint8_t> doorOnly; // cell blocked only by door/object collision
};

struct GridSnapshot {
    std::shared_ptr<const Pathing::Grid> grid;
    std::vector<int> levels; // sorted, unique key
    uint64_t revision;
    bool exact;
};

struct MapCache {
    void* act = nullptr;
    uint64_t gameId = 0;
    std::map<int, std::unique_ptr<LevelInfo>> levels;
    std::map<int, ExitSnapshot> exitSnapshots;
    std::shared_ptr<const GridSnapshot> grid, tight; // one slot per representation

    std::shared_ptr<const GridSnapshot> CachedGrid(const std::vector<int>& ids, bool exact, uint64_t revision) const {
        const auto& slot = exact ? tight : grid;
        return slot && slot->revision == revision && slot->levels == ids ? slot : nullptr;
    }

    const GridSnapshot* GoalGrid() const { return retainedGoal ? retainedGoal->padded.get() : nullptr; }
    size_t GoalSearchBytes() const {
        return retainedGoal ? sizeof(RetainedGoal) + retainedGoal->search.HeapBytes() : 0;
    }

    void CheckGoalContext(uint64_t game, uint32_t player, int area) {
        if (retainedGoal && !retainedGoal->MatchesActor(game,player,area)) retainedGoal.reset();
    }

    // Only an opt-in job requests this key. Ordinary grid eviction is independent.
    std::shared_ptr<const GridSnapshot> PinnedGoalGrid(const LevelPathAnchor& anchor,
        const std::vector<int>& ids, Pathing::Point requested) {
        CheckGoalContext(anchor.gameId,anchor.playerId,anchor.area);
        if (retainedGoal && (retainedGoal->padded->revision != anchor.revision ||
            retainedGoal->padded->levels != ids || !(retainedGoal->requested == requested)))
            retainedGoal.reset();
        return retainedGoal ? retainedGoal->padded : nullptr;
    }

    std::shared_ptr<Pathing::ReversePathSearch> BorrowGoalSearch(const LevelPathAnchor& anchor,
        const std::shared_ptr<const GridSnapshot>& padded, Pathing::Point requested, bool& reused,
        size_t maxPops = RouteExpansions) {
        reused = false;
        if (padded->exact || padded->revision != anchor.revision) throw std::logic_error("invalid reverse route snapshot");
        const auto pinned = PinnedGoalGrid(anchor,padded->levels,requested);
        if (pinned && pinned != padded) throw std::logic_error("reverse route must use its pinned snapshot");
        if (!padded->grid->Passable(anchor.start.x,anchor.start.y)) return {};
        if (retainedGoal) {
            if (retainedGoal->search.Status() == Pathing::PathSearchStatus::Limit) return {};
            // The active job must be retired before a replacement can change
            // the start or withdraw its borrowed result.
            if (retainedGoal.use_count() != 1) throw std::logic_error("reverse goal search still in use");
            try {
                retainedGoal->search.Retarget(anchor.start);
            } catch (...) {
                retainedGoal.reset();
                throw;
            }
            reused = true;
        } else {
            Pathing::Point goal;
            if (!Pathing::NearestPassable(*padded->grid,requested,PointSnapRadius,goal)) return {};
            retainedGoal = std::make_shared<RetainedGoal>(anchor,padded,requested,goal,maxPops);
        }
        // The alias keeps both the solver and its borrowed grid alive when the
        // cache is invalidated before an active job closes.
        return {retainedGoal,&retainedGoal->search};
    }

    void DropGoalSearch() { retainedGoal.reset(); }

    // IDs are the sorted unique keys of already captured raw levels. A route
    // must validate its anchor and current revision before requesting work.
    std::shared_ptr<const GridSnapshot> BeginGridMerge(const std::vector<int>& ids, bool exact, uint64_t revision) {
        if (MatchesPending(ids,exact,revision)) return nullptr;
        if (auto ready = CachedGrid(ids,exact,revision)) {
            // A replacement route can start from its warm padded grid before resuming exact work.
            if (pending && (pending->revision != revision || pending->levels != ids)) pending.reset();
            return ready;
        }
        pending.reset();
        pending.emplace(ids,exact,revision,RawGrids(ids));
        return nullptr;
    }

    template<class Advance>
    std::shared_ptr<const GridSnapshot> AdvanceGridMerge(const std::vector<int>& ids, bool exact, uint64_t revision,
        Advance advance) {
        if (auto ready = BeginGridMerge(ids,exact,revision)) return ready;
        try {
            advance(pending->merge,RawGrids(ids));
            if (!pending->merge.Done()) return nullptr;
            return PublishGrid(std::move(pending->merge).Result(),ids,exact,revision);
        } catch (...) {
            pending.reset();
            throw;
        }
    }

    std::shared_ptr<const GridSnapshot> CompleteGrid(const std::vector<int>& ids, bool exact, uint64_t revision) {
        if (auto ready = CachedGrid(ids,exact,revision)) return ready;
        const auto drain = [](Pathing::GridMerge& merge, const std::vector<const Pathing::Grid*>& sources) {
            while (!merge.Done()) merge.Step(sources,256);
        };
        if (MatchesPending(ids,exact,revision)) return AdvanceGridMerge(ids,exact,revision,drain);
        const auto sources = RawGrids(ids);
        Pathing::GridMerge merge(sources,exact ? 0 : Clearance);
        drain(merge,sources);
        return PublishGrid(std::move(merge).Result(),ids,exact,revision);
    }

    size_t PendingGridBytes() const {
        return pending ? pending->levels.capacity() * sizeof(int) + pending->merge.HeapBytes() : 0;
    }

    const ExitSnapshot* CachedExits(int id) const {
        const auto found = exitSnapshots.find(id);
        return found == exitSnapshots.end() ? nullptr : &found->second;
    }

    const ExitSnapshot& PublishExits(int id, ExitSnapshot snapshot) {
        return exitSnapshots.try_emplace(id,std::move(snapshot)).first->second;
    }

    const std::vector<ExitInfo>& Exits(int id) const { return exitSnapshots.at(id).rows; }

    LevelInfo& PublishLevel(std::unique_ptr<LevelInfo> info, std::optional<ExitSnapshot> exits = std::nullopt) {
        const int id = info->id;
        const auto slot = levels.try_emplace(id,std::move(info)).first;
        try {
            if (exits) PublishExits(id,std::move(*exits));
        } catch (...) {
            levels.erase(slot);
            throw;
        }
        return *slot->second;
    }

    void InvalidateMergedGrids(uint64_t& revision) {
        ++revision;
        retainedGoal.reset();
        grid.reset();
        tight.reset();
        pending.reset();
    }

    void InvalidateCollision(uint64_t& revision) {
        InvalidateMergedGrids(revision);
        levels.clear();
        for (auto it = exitSnapshots.begin(); it != exitSnapshots.end();) {
            if (it->second.complete) ++it;
            else it = exitSnapshots.erase(it);
        }
    }

    void Reset(uint64_t& revision, void* nextAct = nullptr, uint64_t nextGame = 0) {
        exitSnapshots.clear();
        InvalidateCollision(revision);
        act = nextAct;
        gameId = nextGame;
    }

    void SetContext(uint64_t& revision, void* nextAct, uint64_t nextGame) {
        if (act != nextAct || gameId != nextGame) Reset(revision,nextAct,nextGame);
    }

private:
    static constexpr int Clearance = 1;

    struct RetainedGoal {
        LevelPathAnchor anchor;
        Pathing::Point requested;
        std::shared_ptr<const GridSnapshot> padded;
        Pathing::ReversePathSearch search;

        RetainedGoal(const LevelPathAnchor& anchor, const std::shared_ptr<const GridSnapshot>& padded,
            Pathing::Point requested, Pathing::Point snapped, size_t maxPops)
            : anchor(anchor), requested(requested), padded(padded), search(*padded->grid,anchor.start,snapped,maxPops) {}

        bool MatchesActor(uint64_t game, uint32_t player, int area) const {
            return anchor.gameId == game && anchor.playerId == player && anchor.area == area;
        }
    };
    std::shared_ptr<RetainedGoal> retainedGoal;

    struct PendingGrid {
        std::vector<int> levels;
        bool exact;
        uint64_t revision;
        Pathing::GridMerge merge;

        PendingGrid(const std::vector<int>& ids, bool exact, uint64_t revision,
            const std::vector<const Pathing::Grid*>& sources)
            : levels(ids), exact(exact), revision(revision), merge(sources,exact ? 0 : Clearance) {}
    };
    std::optional<PendingGrid> pending; // owns only merge output and padding scratch

    bool MatchesPending(const std::vector<int>& ids, bool exact, uint64_t revision) const {
        return pending && pending->revision == revision && pending->exact == exact && pending->levels == ids;
    }

    std::vector<const Pathing::Grid*> RawGrids(const std::vector<int>& ids) const {
        std::vector<const Pathing::Grid*> sources;
        sources.reserve(ids.size());
        for (int id : ids) sources.push_back(&levels.at(id)->raw);
        return sources;
    }

    std::shared_ptr<const GridSnapshot> PublishGrid(Pathing::Grid merged, const std::vector<int>& ids,
        bool exact, uint64_t revision) {
        // Drop the matching scratch even if allocating the snapshot fails.
        if (MatchesPending(ids,exact,revision)) pending.reset();
        auto& slot = exact ? tight : grid;
        slot = std::make_shared<const GridSnapshot>(GridSnapshot{
            std::make_shared<const Pathing::Grid>(std::move(merged)), ids, revision, exact});
        return slot;
    }
};

inline void InvalidateMapCache(lua_State* L, MapCache& cache, uint64_t& revision) {
    if (lua_isnoneornil(L,1)) cache.Reset(revision,cache.act,cache.gameId);
    else {
        if (Script::ArgString(L,1) != "collision") throw Script::Error("expected map invalidation scope 'collision'");
        cache.InvalidateCollision(revision);
    }
}

} // namespace ScriptMap
