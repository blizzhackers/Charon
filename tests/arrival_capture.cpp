#include "headers/arrival_capture.h"
#include "headers/navigation_fields.h"
#include <cassert>
#include <cmath>
#include <limits>

#ifdef NDEBUG
#error Build this self-check with assertions enabled.
#endif

namespace {

void CheckFootprints() {
    using namespace ScriptMap;
    // Every player class: native size 2 maps to pattern 1; class is not an input.
    const ActorFootprint own = {102,202,1,0x80};
    assert(ActorCollisionAt(own,102,202) == 0x1080);
    assert(ActorCollisionAt(own,101,202) == 0x80);
    assert(ActorCollisionAt(own,101,201) == 0);
    const ActorFootprint small = {102,202,1,0x100}, big = {102,202,2,0x100};
    assert(ActorCollisionAt(small,102,202) == 0x1100);
    assert(ActorCollisionAt(small,101,202) == 0x100);
    assert(ActorCollisionAt(small,101,201) == 0);
    assert(ActorCollisionAt(big,102,202) == 0x1100);
    assert(ActorCollisionAt(big,101,202) == 0x1100);
    assert(ActorCollisionAt(big,101,201) == 0x100);
    assert(ActorCollisionAt({102,202,3,0x100},102,202) == 0x2100);
    assert(ActorCollisionAt({102,202,4,0x100},101,202) == 0x2100);
    assert(ActorCollisionAt({102,202,5,0x100},102,202) == 0x100);
    assert(ActorCollisionAt({102,202,0,0x80},102,202) == 0);
    assert(ActorCollisionAt({102,202,1,0},102,202) == 0);
    assert(!SupportedFootprint({102,202,6,0x80}));
    assert(StaticCollision(0x1100) == 0 && StaticCollision(0x1080) == 0);
    assert(StaticCollision(0x1101) == 1 && StaticCollision(0x1500) == 0x400);
    assert(LiveOccupancy(0x1080,0x1080,0) == 0);
    assert(LiveOccupancy(0x1080,0x1080,0x80) == 0x80); // Other player's cross at own center.
    assert(LiveOccupancy(0x1080,0x80,0x1080) == 0x1080); // Other center at own cross.
    assert(LiveOccupancy(0x1180,0x1080,0x1100) == 0x1100); // Overlapping monster survives.
    assert(LiveOccupancy(0x1000,0,0) == 0x1000); // Reservation away from self remains.
}

void CheckCapture() {
    Pathing::Grid cached;
    cached.originX = 100;
    cached.originY = 200;
    cached.width = cached.height = 5;
    cached.blocked.assign(25,0);
    cached.level.assign(25,1);
    cached.blocked[0] = 1; // Genuine cached wall cannot be cleared by live data.
    cached.level[24] = 0; // Unknown room remains blocked without a live query.
    const ScriptMap::ActorFootprint own = {102,202,1,0x80};
    int reads = 0;
    auto capture = ScriptMap::CaptureArrivalGrid(cached,{102,202},2,1,own,{},[&](int x,int y) {
        ++reads;
        assert(x != 104 || y != 204);
        if (x == 102 && y == 202) return 0x1080;
        if (x == 100 && y == 201) return 0x1000; // Reservation, never permanent terrain.
        if (x == 101 && y == 201) return 0x0400; // Closed door, cached as open.
        if (x == 103 && y == 203) return 0x0100; // Monster body, not static.
        if (x == 104 && y == 200) return 0x0027; // Unloaded room.
        return 0;
    });
    assert(reads == 24);
    assert(capture.collision.blocked[0]);
    assert(capture.collision.blocked[6]);
    assert(!capture.collision.blocked[5] && capture.occupied[5] && capture.liveBits[5] == 0x1000);
    assert(!capture.collision.blocked[12]);
    assert(!capture.collision.blocked[18] && capture.occupied[18]);
    assert(capture.collision.blocked[4] && capture.collision.blocked[24]);
    assert(capture.liveBits[6] == 0x0400 && capture.liveBits[12] == 0x1080);
    assert(capture.liveBits[18] == 0x0100 && capture.liveBits[4] == 0x0027);
    assert(capture.liveBits[24] == 0); // Unknown cells were never queried.
    const auto withBody = Pathing::PlayerArrivalTimes(capture.collision,{102,202},6,capture.occupied);
    assert(std::isinf(withBody[18]));
    const auto enemy = Pathing::MonsterArrivalTimes(capture.collision,{{103,203,6}});
    assert(enemy[18] == 0);
    capture = ScriptMap::CaptureArrivalGrid(cached,{102,202},1,1,own,{},[](int,int) { return 0x1001; });
    assert(capture.collision.blocked[4]); // Self removal cannot erase a wall.
    capture = ScriptMap::CaptureArrivalGrid(cached,{100,200},1,1,{100,200,1,0x80},{},[](int,int) { return 0; });
    assert(capture.collision.blocked[0] && capture.collision.blocked[1]); // Outside cache.
    capture = ScriptMap::CaptureArrivalGrid(cached,{102,202},1,1,own,{},[](int,int) { return 0x0100; });
    const auto occupiedStart = Pathing::PlayerArrivalTimes(capture.collision,{102,202},6,capture.occupied);
    for (double time : occupiedStart) assert(std::isinf(time));
}

void CheckOverlapsAndDeparture() {
    Pathing::Grid cached;
    cached.originX = 100;
    cached.originY = 200;
    cached.width = cached.height = 5;
    cached.blocked.assign(25,0);
    cached.level.assign(25,1);
    const ScriptMap::ActorFootprint own = {102,202,1,0x80};
    for (const auto& other : {ScriptMap::ActorFootprint{103,202,1,0x80}, {102,202,1,0x80},
        {102,202,1,0x100}, {103,203,2,0x100}}) {
        const auto capture = ScriptMap::CaptureArrivalGrid(cached,{102,202},2,1,own,{other},[&](int x,int y) {
            return ScriptMap::ActorCollisionAt(own,x,y) | ScriptMap::ActorCollisionAt(other,x,y);
        });
        assert(!capture.collision.blocked[12] && capture.occupied[12]);
        const auto player = Pathing::PlayerArrivalTimes(capture.collision,{102,202},6,capture.occupied);
        for (double time : player) assert(std::isinf(time));
    }
    const auto departure = ScriptMap::CaptureArrivalGrid(cached,{102,202},2,1,own,{},[&](int x,int y) {
        return ScriptMap::ActorCollisionAt(own,x,y);
    });
    for (size_t i = 0; i < departure.occupied.size(); ++i) {
        assert(!departure.occupied[i] && !departure.collision.blocked[i]);
    }
    const auto walk = Pathing::PlayerArrivalTimes(departure.collision,{102,202},6,departure.occupied);
    assert(std::isfinite(walk[0]));
    const auto reservation = ScriptMap::CaptureArrivalGrid(cached,{102,202},2,1,own,{},[&](int x,int y) {
        return ScriptMap::ActorCollisionAt(own,x,y) | (x == 101 && y == 202 ? 0x1000 : 0);
    });
    assert(reservation.occupied[11] && !reservation.occupied[12]);
    for (uint16_t fixed : {uint16_t(1),uint16_t(0x400)}) {
        const auto obstruction = ScriptMap::CaptureArrivalGrid(cached,{102,202},2,1,own,{},[&](int x,int y) {
            return ScriptMap::ActorCollisionAt(own,x,y) | (x == 102 && y == 202 ? fixed : 0);
        });
        assert(obstruction.collision.blocked[12] && !obstruction.occupied[12]);
    }
    for (int pattern = 0; pattern <= 5; ++pattern) {
        const ScriptMap::ActorFootprint current = {102,202,pattern,0x80};
        const auto removed = ScriptMap::CaptureArrivalGrid(cached,{102,202},2,1,current,{},[&](int x,int y) {
            return ScriptMap::ActorCollisionAt(current,x,y);
        });
        for (uint8_t cell : removed.occupied) assert(cell == 0);
    }
    bool rejected = false;
    try { ScriptMap::CaptureArrivalGrid(cached,{102,202},2,1,{102,202,6,0x80},{},[](int,int) { return 0; }); }
    catch (const std::invalid_argument&) { rejected = true; }
    assert(rejected);
}

void CheckPlayerCorpseAdmission() {
    using namespace ScriptMap;
    for (uint32_t mode = 1; mode <= 19; ++mode) {
        const auto expected = mode == 17 ? ActorFootprintAdmission::Corpse : ActorFootprintAdmission::Current;
        assert(AdmitActorFootprint(0,mode) == expected);
    }
    assert(AdmitActorFootprint(0,0) == ActorFootprintAdmission::Unavailable);
    assert(AdmitActorFootprint(0,20) == ActorFootprintAdmission::Unavailable);
    assert(AdmitActorFootprint(1,0) == ActorFootprintAdmission::Current);
    assert(AdmitActorFootprint(1,12) == ActorFootprintAdmission::Current);
    assert(AdmitActorFootprint(2,1) == ActorFootprintAdmission::Unavailable);
    Pathing::Grid cached;
    cached.originX = 100;
    cached.originY = 200;
    cached.width = cached.height = 5;
    cached.blocked.assign(25,0);
    cached.level.assign(25,1);
    const ActorFootprint own = {102,202,1,0x80}, staleCorpsePath = {103,202,1,0x80};
    std::vector<ActorFootprint> admitted;
    if (AdmitActorFootprint(0,17) == ActorFootprintAdmission::Current) admitted.push_back(staleCorpsePath);
    assert(admitted.empty());
    const auto capture = CaptureArrivalGrid(cached,{102,202},2,1,own,admitted,[&](int x,int y) {
        const bool corpse = x >= 102 && x <= 104 && y >= 201 && y <= 203;
        return ActorCollisionAt(own,x,y) | (corpse ? 0x8000 : 0);
    });
    assert(!capture.occupied[12] && !capture.collision.blocked[12]);
    const auto travel = Pathing::PlayerArrivalTimes(capture.collision,{102,202},6,capture.occupied);
    assert(travel[12] == 0 && std::isfinite(travel[0]));
}

void CheckContactPhases() {
    using namespace ScriptMap;
    Pathing::Grid grid;
    grid.width = 9; grid.height = 1; grid.blocked.assign(9,0);
    for (bool contact : {false,true}) {
        ArrivalSearches searches;
        searches.capture = {grid,std::vector<uint8_t>(9,0),{}};
        searches.capture.occupied[2] = 1;
        searches.center = {0,0};
        searches.playerSpeed = 4;
        searches.playerSizeX = 2;
        searches.sources = {{8,0,2}};
        searches.contactRequested = contact;
        if (contact) searches.contactSources = {{8,0,2,2,0}};
        searches.ValidateInputs();
        assert(!searches.Advance(0) && !searches.geometry && !searches.player && !searches.monsters && !searches.contacts);
        assert(searches.ContactWork().total == 0);
        assert(!searches.Advance(1) && searches.geometry && !searches.player && !searches.monsters && !searches.contacts);
        while (!searches.monstersDone) {
            assert(!searches.Complete());
            bool rejected = false;
            try { searches.Deadlines(); } catch (const std::logic_error&) { rejected = true; }
            assert(rejected);
            searches.Advance(1);
            assert(!searches.player || searches.geometryDone);
            assert(!searches.monsters || searches.playerDone);
            assert(!searches.contacts && searches.ContactWork().total == 0);
        }
        assert(searches.Complete() == !contact);
        if (contact) {
            assert(!searches.Advance(1) && searches.contacts && searches.ContactWork().total == 1);
            bool rejected = false;
            try { searches.Deadlines(); } catch (const std::logic_error&) { rejected = true; }
            assert(rejected);
            while (!searches.Advance(3)) {}
            Pathing::ContactArrivalSearch eager(grid,searches.contactSources,2);
            while (!eager.Step(64)) {}
            assert(searches.Deadlines() == eager.Result());
        }
        assert(searches.Complete() && searches.monsters->Result()[0] == 4);
        assert(searches.Deadlines()[0] == (contact ? 1.5 : 4));
        assert(&searches.Deadlines() == (contact ? &searches.contacts->Result() : &searches.monsters->Result()));
        const auto expected = Pathing::BuildNavigationFields(grid);
        assert(searches.geometry->Result().component == expected.component);
        assert(searches.geometry->Result().wallClearance == expected.wallClearance);
        assert(searches.player->Result() == Pathing::PlayerArrivalTimes(grid,searches.center,4,searches.capture.occupied));
        assert(searches.monsters->Result() == Pathing::MonsterArrivalTimes(grid,searches.sources));
        searches.failed = true;
        assert(!searches.Complete());
        bool rejected = false;
        try { searches.Deadlines(); } catch (const std::logic_error&) { rejected = true; }
        assert(rejected);
    }
    for (bool contact : {false,true}) {
        ArrivalSearches empty;
        empty.capture = {grid,std::vector<uint8_t>(9,0),{}};
        empty.center = {0,0};
        empty.playerSpeed = 4;
        empty.playerSizeX = 2;
        empty.contactRequested = contact;
        empty.ValidateInputs();
        assert(!empty.Complete() && !empty.geometry && !empty.player && !empty.monsters && !empty.contacts);
        while (!empty.Advance(64)) {}
        for (double value : empty.Deadlines()) assert(value == std::numeric_limits<double>::infinity());
        assert((empty.contacts != nullptr) == contact && empty.ContactWork().total == 0);
    }
    ArrivalSearches invalid;
    invalid.capture = {grid,std::vector<uint8_t>(9,0),{}};
    invalid.center = {0,0};
    const auto rejects = [&] {
        bool rejected = false;
        try { invalid.ValidateInputs(); } catch (const std::invalid_argument&) { rejected = true; }
        assert(rejected && !invalid.geometry && !invalid.player && !invalid.monsters && !invalid.contacts);
    };
    rejects(); // Player speed must still be validated at capture time.
    invalid.playerSpeed = 4;
    invalid.sources = {{9,0,2}};
    rejects(); // Source outside the frozen window.
    invalid.sources = {{8,0,2}};
    invalid.contactRequested = true;
    invalid.playerSizeX = 2;
    invalid.contactSources = {{8,0,2,2,255}};
    rejects(); // Invalid contact metadata is never deferred to step.
}

}

int main() {
    CheckFootprints();
    CheckCapture();
    CheckOverlapsAndDeparture();
    CheckPlayerCorpseAdmission();
    CheckContactPhases();
}
