#pragma once

#include "headers/missile_path_collision.h"
#include "headers/script_missile_projection.h"

namespace Game {

struct MissileRoomEvidence {
    int x, y, width, height, area;
};

inline MissileRoomEvidence CaptureMissileRoom(const Room1& room) {
    return {room.x,room.y,room.width,room.height,room.room2 && room.room2->level ? room.room2->level->id : 0};
}

struct MissileCollisionEvidence {
    const char* status = "no_modeled_step";
    MissilePrefixEnd kinematicEnd = MissilePrefixEnd::InvalidInput;
    int width, activateFrame, clientCol, collideKill, clientSourceTown;
    uint32_t moveMask, presenceFlag;
    uint16_t priorFlags;
    bool townAllowed, ownerChecked, ownerLoaded, ownerHasRoom;
    int ownerArea;
    MissileRoomEvidence anchor, destinationRoom;
    bool modeled, checked, destinationChecked, destinationKnown, destinationResolved;
    uint32_t toX, toY;
    int destinationX, destinationY;
    uint16_t flags;
    int savedCells, sampleCount;
    struct Sample { int x, y; bool available; uint16_t flags; } samples[Class195CellLimit];
};

constexpr int MaxMissileTerrainFrames = 16;

struct MissileTerrainPrefix {
    int requestedFrames, count, stopOffset;
    const char* status = "horizon";
    uint16_t stopFlags;
    struct Step {
        uint32_t x, y;
        int area;
        uint16_t flags;
        int crossedCellCount = -1; // -1 unavailable, 0 known empty
        PathPoint crossedCells[Class195CellLimit];
    } steps[MaxMissileTerrainFrames];
};

enum class MissileWidthSource { Unknown, Grid, MissingRoom, MissingGrid };

struct MissileWidthReading {
    std::optional<uint16_t> flags;
    MissileWidthSource source = MissileWidthSource::Unknown;
};

inline bool MissileGridContains(const CollisionGrid& grid, int x, int y) {
    const int64_t dx = int64_t(x)-grid.x, dy = int64_t(y)-grid.y;
    return dx >= 0 && dx < grid.width && dy >= 0 && dy < grid.height && int64_t(grid.width)*grid.height <= INT32_MAX;
}

template<class Locate, class ReadWidth>
MissileWidthReading ReadMissileProbeWidth(const Room1* anchor, int x, int y, int width, uint16_t mask,
    Locate locate, ReadWidth readWidth) {
    const int edge = width == 3 ? 1 : 0;
    const auto resolved = locate(anchor,x-edge,y-edge);
    if (!resolved) return {};
    const auto* room = *resolved;
    const auto* grid = room ? room->collision : nullptr;
    if (grid && width == 3 && (!grid->cells || !MissileGridContains(*grid,x-1,y-1) || !MissileGridContains(*grid,x+1,y+1))) {
        // 0x64CEB0 recurses on split boxes, and 0x64CC30 dereferences cells without a null guard.
        return {};
    }
    if (grid && grid->cells && !MissileGridContains(*grid,x-edge,y-edge)) return {};
    if (grid && grid->cells && width == 2) {
        // 0x64D100 re-anchors out-of-grid cross arms on the chosen center room.
        constexpr int arms[4][2] = {{-1,0},{1,0},{0,-1},{0,1}};
        for (const auto& arm : arms) {
            const int ax = x+arm[0], ay = y+arm[1];
            if (MissileGridContains(*grid,ax,ay)) continue;
            const auto adjacent = locate(room,ax,ay);
            if (!adjacent) return {};
            const auto* adjacentGrid = *adjacent ? (*adjacent)->collision : nullptr;
            if (adjacentGrid && adjacentGrid->cells && !MissileGridContains(*adjacentGrid,ax,ay)) return {};
        }
    }
    // Missing rooms/grids here reach the native query's guarded failure return.
    const auto source = !room ? MissileWidthSource::MissingRoom
        : grid && grid->cells ? MissileWidthSource::Grid : MissileWidthSource::MissingGrid;
    return {readWidth(anchor,x,y,width,mask),source};
}

inline const char* MissileCollisionStatus(MissileStepCollisionStatus status) {
    switch (status) {
    case MissileStepCollisionStatus::GeometryAllows: return "geometry_allows";
    case MissileStepCollisionStatus::GridBlocked: return "grid_blocked";
    case MissileStepCollisionStatus::RoomRejected: return "room_rejected";
    case MissileStepCollisionStatus::EvidenceUnavailable: return "evidence_unavailable";
    case MissileStepCollisionStatus::UnsupportedStep: return "unsupported_step";
    }
    return "evidence_unavailable";
}

// The room pointer is local to capture. Neither result table retains it.
struct MissileCheckedStep {
    MissileStepCollision collision;
    MissileWidthSource lastSample = MissileWidthSource::Unknown;
    const Room1* destination = nullptr;
    bool checkedDestination = false, knownDestination = false;
    int destinationX = 0, destinationY = 0;
};

template<class Locate, class ReadWidth, class Sample>
MissileCheckedStep CheckMissileProbeStep(uint32_t fromX, uint32_t fromY, uint32_t toX, uint32_t toY,
    const Room1* anchor, int width, Locate locate, ReadWidth readWidth, Sample sample) {
    MissileCheckedStep out;
    out.collision = CheckClass195StepCollision(fromX,fromY,toX,toY,
        [&](int x,int y,uint16_t mask) {
            const auto reading = ReadMissileProbeWidth(anchor,x,y,width,mask,locate,readWidth);
            out.lastSample = reading.source;
            sample(x,y,reading.flags);
            return reading.flags;
        },
        [&](int x,int y) -> std::optional<bool> {
            out.checkedDestination = true;
            out.destinationX = x;
            out.destinationY = y;
            const auto resolved = locate(anchor,x,y);
            out.knownDestination = resolved.has_value();
            if (!resolved) return std::nullopt;
            out.destination = *resolved;
            return out.destination != nullptr;
        });
    return out;
}

template<class Locate, class ReadWidth>
void CaptureMissileTerrainPrefix(const MissilePathSnapshot& snapshot, const DynamicPath& path,
    const MissilePrefix& firstPose, const MissileCheckedStep& firstCheck, const MissileCollisionEvidence& firstEvidence, bool supported,
    Locate locate, ReadWidth readWidth, MissileTerrainPrefix& out) {
    if (!out.requestedFrames) return;
    if (!supported || path.unitSize != 1) {
        out.status = "unsupported_collision_state";
        out.stopOffset = 1;
        return;
    }
    const auto prefix = out.requestedFrames == 1 ? firstPose : ProjectMissilePath(snapshot,out.requestedFrames);
    const bool saveCells = (snapshot.pathFlags & Class195SaveCells) != 0; // 0x648F46, 0x65021D
    const auto* anchor = path.room;
    uint32_t x = snapshot.x, y = snapshot.y;
    for (int i = 0; i < prefix.count; ++i) {
        const auto& pose = prefix.steps[i];
        auto& frozen = out.steps[out.count];
        int sampled = 0;
        const auto step = i == 0 ? firstCheck : CheckMissileProbeStep(x,y,pose.x,pose.y,anchor,1,locate,readWidth,
            [&](int cx,int cy,std::optional<uint16_t>) {
                if (saveCells) frozen.crossedCells[sampled++] = {uint16_t(cx),uint16_t(cy)};
            });
        // Native width 1 returns 0x27 for either missing input. Keep the raw
        // stop bits but distinguish room rejection and missing grid evidence.
        auto status = step.collision.status;
        if (step.lastSample == MissileWidthSource::MissingRoom) status = MissileStepCollisionStatus::RoomRejected;
        if (step.lastSample == MissileWidthSource::MissingGrid) status = MissileStepCollisionStatus::EvidenceUnavailable;
        if (status != MissileStepCollisionStatus::GeometryAllows) {
            out.status = MissileCollisionStatus(status);
            out.stopOffset = i+1;
            out.stopFlags = step.collision.flags;
            return;
        }
        const int area = CaptureMissileRoom(*step.destination).area;
        frozen.x = pose.x;
        frozen.y = pose.y;
        frozen.area = area;
        frozen.flags = step.collision.flags;
        frozen.crossedCellCount = saveCells ? step.collision.savedCells : -1;
        if (saveCells && i == 0) {
            for (int j = 0; j < frozen.crossedCellCount; ++j) {
                const auto& cell = firstEvidence.samples[j];
                frozen.crossedCells[j] = {uint16_t(cell.x),uint16_t(cell.y)};
            }
        }
        ++out.count;
        if (i+1 == prefix.count) break;
        // 0x64FBFB gates the 0x64FAD0 room update on path flag 1. Placement
        // alone proves the crossing pose. Without that flag the path still
        // uses its original anchor, so a prefix using the new room stops here.
        if (step.destination != anchor && !(snapshot.pathFlags & 1)) {
            out.status = "unsupported_room_transition";
            out.stopOffset = i+2;
            return;
        }
        if (area <= 0) {
            out.status = "evidence_unavailable";
            out.stopOffset = i+2;
            return;
        }
        anchor = step.destination;
        x = pose.x;
        y = pose.y;
    }
    out.status = MissileProjectionStatus(prefix.end);
    if (prefix.end != MissilePrefixEnd::Horizon) {
        const bool terminal = prefix.end == MissilePrefixEnd::LifetimeEnd || prefix.end == MissilePrefixEnd::PathEnd;
        out.stopOffset = terminal && out.count ? out.count : out.count+1;
    }
}

template<class Locate, class ReadWidth>
void CaptureMissileCollision(const MissilePathSnapshot& snapshot, const DynamicPath& path, const MissilesTxt& row,
    const MissileFrameData& timer, Locate locate, ReadWidth readWidth, MissileCollisionEvidence& out,
    MissileTerrainPrefix* terrain = nullptr) {
    out.anchor = CaptureMissileRoom(*path.room); // CaptureMissilePath already proved this room and owner.
    out.width = path.unitSize;
    out.moveMask = path.moveCollisionMask;
    out.presenceFlag = path.collisionFlag;
    out.priorFlags = path.collisionResult;
    out.activateFrame = timer.activateFrame;
    out.clientCol = row.clientCol;
    out.collideKill = row.collideKill;
    out.clientSourceTown = row.clientSourceTown;
    out.townAllowed = (row.flags2 & 4) != 0;
    const auto prefix = ProjectMissilePath(snapshot,1);
    out.kinematicEnd = prefix.end;
    const bool supported = out.width >= 0 && out.width <= 3 && out.moveMask == Class195MoveMask &&
        (out.presenceFlag == 0 || out.presenceFlag == 0x40);
    MissileCheckedStep first;
    if (prefix.count) {
        out.modeled = true;
        out.toX = prefix.steps[0].x;
        out.toY = prefix.steps[0].y;
        if (supported) {
            first = CheckMissileProbeStep(snapshot.x,snapshot.y,out.toX,out.toY,path.room,out.width,locate,readWidth,
                [&](int x,int y,std::optional<uint16_t> bits) {
                    out.samples[out.sampleCount++] = {x,y,bits.has_value(),bits.value_or(0)};
                });
            out.status = MissileCollisionStatus(first.collision.status);
            out.checked = true;
            out.flags = first.collision.flags;
            out.savedCells = first.collision.savedCells;
            out.destinationChecked = first.checkedDestination;
            out.destinationKnown = first.knownDestination;
            out.destinationResolved = first.destination != nullptr;
            out.destinationX = first.destinationX;
            out.destinationY = first.destinationY;
            if (first.destination) out.destinationRoom = CaptureMissileRoom(*first.destination);
        } else out.status = "unsupported_collision_state";
    }
    if (terrain) CaptureMissileTerrainPrefix(snapshot,path,prefix,first,out,supported,locate,readWidth,*terrain);
}

inline void PushMissileRoom(lua_State* L, const MissileRoomEvidence& room) {
    lua_createtable(L,0,5);
    Script::SetField(L,"x",room.x);
    Script::SetField(L,"y",room.y);
    Script::SetField(L,"width",room.width);
    Script::SetField(L,"height",room.height);
    if (room.area > 0) Script::SetField(L,"area",room.area);
}

inline void PushMissileCollision(lua_State* L, const MissileCollisionEvidence& out) {
    lua_createtable(L,0,20);
    Script::SetField(L,"status",out.status);
    Script::SetField(L,"kinematic_status",MissileProjectionStatus(out.kinematicEnd));
    Script::SetField(L,"width",out.width);
    Script::SetField(L,"move_mask",out.moveMask);
    Script::SetField(L,"presence_flag",out.presenceFlag);
    Script::SetField(L,"prior_collision_flags",int(out.priorFlags));
    Script::SetField(L,"activate_frame",out.activateFrame);
    Script::SetField(L,"client_col",out.clientCol);
    Script::SetField(L,"collide_kill",out.collideKill);
    Script::SetField(L,"clt_src_town",out.clientSourceTown);
    Script::SetField(L,"town_allowed",out.townAllowed);
    if (out.ownerChecked) Script::SetField(L,"owner_loaded",out.ownerLoaded);
    if (out.ownerLoaded) Script::SetField(L,"owner_room_present",out.ownerHasRoom);
    if (out.ownerArea > 0) Script::SetField(L,"owner_area",out.ownerArea);
    PushMissileRoom(L,out.anchor);
    lua_setfield(L,-2,"anchor_room");
    if (out.modeled) {
        Script::SetField(L,"to_x",out.toX/65536.0);
        Script::SetField(L,"to_y",out.toY/65536.0);
    }
    if (out.checked) {
        Script::SetField(L,"accumulated_flags",int(out.flags));
        Script::SetField(L,"saved_cells",out.savedCells);
    }
    lua_createtable(L,out.sampleCount,0);
    for (int i = 0; i < out.sampleCount; ++i) {
        const auto& sample = out.samples[i];
        lua_createtable(L,0,3);
        Script::SetField(L,"x",sample.x);
        Script::SetField(L,"y",sample.y);
        if (sample.available) Script::SetField(L,"flags",int(sample.flags));
        lua_rawseti(L,-2,i+1);
    }
    lua_setfield(L,-2,"samples");
    if (out.destinationChecked) {
        lua_createtable(L,0,4);
        Script::SetField(L,"x",out.destinationX);
        Script::SetField(L,"y",out.destinationY);
        if (out.destinationKnown) Script::SetField(L,"resolved",out.destinationResolved);
        if (out.destinationResolved) {
            PushMissileRoom(L,out.destinationRoom);
            lua_setfield(L,-2,"room");
        }
        lua_setfield(L,-2,"destination");
    }
}

inline void PushMissileTerrainPrefix(lua_State* L, const MissileTerrainPrefix& terrain) {
    lua_createtable(L,0,6);
    Script::SetField(L,"conditional",true);
    Script::SetField(L,"requested_frames",terrain.requestedFrames);
    Script::SetField(L,"status",terrain.status);
    if (terrain.stopOffset) Script::SetField(L,"stop_offset",terrain.stopOffset);
    if (terrain.stopFlags) Script::SetField(L,"stop_flags",int(terrain.stopFlags));
    lua_createtable(L,terrain.count,0);
    for (int i = 0; i < terrain.count; ++i) {
        const auto& step = terrain.steps[i];
        lua_createtable(L,0,6);
        Script::SetField(L,"frame_offset",i+1);
        Script::SetField(L,"x",step.x/65536.0);
        Script::SetField(L,"y",step.y/65536.0);
        Script::SetField(L,"accumulated_flags",int(step.flags));
        if (step.area > 0) Script::SetField(L,"area",step.area);
        if (step.crossedCellCount >= 0) {
            lua_createtable(L,step.crossedCellCount,0);
            for (int j = 0; j < step.crossedCellCount; ++j) {
                const auto& cell = step.crossedCells[j];
                lua_createtable(L,0,2);
                Script::SetField(L,"x",int(cell.x));
                Script::SetField(L,"y",int(cell.y));
                lua_rawseti(L,-2,j+1);
            }
            lua_setfield(L,-2,"crossed_cells");
        }
        lua_rawseti(L,-2,i+1);
    }
    lua_setfield(L,-2,"steps");
}

template<class Capture>
int ReadAndPushMissileCollision(lua_State* L, Capture capture) {
    const uint32_t id = ReadMissilePathId(L);
    const bool wantsPrefix = !lua_isnoneornil(L,2);
    const int frames = wantsPrefix ? Script::ArgInt(L,2) : 0;
    if (frames < 0 || frames > MaxMissileTerrainFrames) throw Script::Error("missile collision frames must be 0..16");
    MissilePathSnapshot snapshot{};
    MissileCollisionEvidence evidence{};
    MissileTerrainPrefix terrain{};
    terrain.requestedFrames = frames;
    const char* reason = capture(id,snapshot,evidence,wantsPrefix ? &terrain : nullptr);
    const int results = PushMissilePath(L,snapshot,reason);
    if (reason) return results;
    PushMissileCollision(L,evidence);
    if (!wantsPrefix) return 2;
    PushMissileTerrainPrefix(L,terrain);
    return 3;
}

} // namespace Game
