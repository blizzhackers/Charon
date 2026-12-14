#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include "headers/script_host.h"
#include "headers/script_log_pipe.h"
#include "headers/script_game.h"
#include "headers/script_collision.h"
#include "headers/script_missile_collision.h"
#include "headers/script_bolt_arrivals.h"
#include "headers/script_missile_scan_trace.h"
#include "headers/script_send_trace.h"
#include "headers/script_player_path.h"
#include "headers/script_monster_motion.h"
#include "headers/script_motion.h"
#include "headers/arrival_source.h"
#include "headers/arrival_retreat.h"
#include "headers/arrival_retreat_job.h"
#include "headers/arrival_capture.h"
#include "headers/arrival_projection.h"
#include "headers/level_path.h"
#include "headers/level_path_observation.h"
#include "headers/safe_spot_job.h"
#include "headers/script_map_cache.h"
#include "headers/script_detour_job.h"
#include "headers/script_explore_job.h"
#include "headers/script_map_exits.h"
#include "headers/script_command_trace.h"
#include "headers/script_inventory.h"
#include "headers/script_monster_value.h"
#include "headers/script_stat_requests.h"
#include "headers/belt_slots.h"
#include "headers/mercenary_equip_send.h"
#include <chrono>
#include <climits>
#include <cmath>
extern "C" {
#include <lualib.h>
}
#include <cassert>
#include <cstdio>
#include <string>
#include <vector>

#ifdef NDEBUG
#error Build this self-check with assertions enabled.
#endif

namespace {

std::vector<std::string> logLines;
int liveGuards = 0;
int clearedInteractions = 0;

struct CoordinateMoveFixture {
    inline static Game::Unit player{}, replacement{}, target{};
    inline static Game::DynamicPath path{};
    inline static Game::PlayerData pending{};
    inline static Game::Unit* current = nullptr;
    inline static unsigned captures = 0, sends = 0;
    inline static uint64_t gameId = 8, revision = 12;
    inline static uint32_t frame = 100;
    inline static int area = 2;
    inline static std::string kind;

    static Game::Unit* Actor() { return &player; }
    static Game::Unit* CurrentActor() { return current; }

    static void Reset(std::string next) {
        kind = std::move(next);
        captures = sends = 0;
        gameId = 8; revision = 12; frame = 100; area = 2;
        player = {}; path = {}; pending = {};
        player.guid = 77;
        player.mode = 3;
        player.path = &path;
        player.data = &pending;
        path.owner = current = &player;
        if (kind == "preexisting" || kind == "preexisting_target" || kind == "refused") SetPath(42,99);
        if (kind == "preexisting_target") {
            path.targetToken = &target;
            path.targetType = Game::UnitType::Monster;
            path.targetGuid = 88;
        }
        if (kind == "unknown_before") path.pointCount = -1;
    }

    static void SetPath(int x, int y) {
        path.flags = 0x20;
        path.velocity = 1024;
        path.pointCount = 2;
        path.targetX = path.goalX = uint16_t(x);
        path.targetY = path.goalY = uint16_t(y);
        path.points[0] = {41,99};
        path.points[1] = {uint16_t(x),uint16_t(y)};
    }

    static bool Dispatch(Game::Unit* actor, int x, int y, bool walk) {
        assert(actor==&player && x==42 && y==99 && walk==(kind=="walk"));
        ++sends;
        if (kind == "refused") return false;
        SetPath(x,y);
        path.targetToken = nullptr;
        if (kind == "walk") player.mode = 2;
        if (kind == "inactive") path.pointIndex = path.pointCount;
        if (kind == "animation") player.mode = 10;
        if (kind == "short") { path.targetX = 41; path.points[1].x = 41; }
        if (kind == "end_only") path.points[1].x = 41;
        if (kind == "other_goal") path.goalX = 41;
        if (kind == "target" || kind == "unresolved") {
            path.targetToken = kind == "target" ? &target : &replacement;
            path.targetType = Game::UnitType::Monster;
            path.targetGuid = 88;
        }
        if (kind == "pending") pending.pending = 1;
        if (kind == "queued") pending.queuedAction = 0x13;
        if (kind == "no_pending_data") player.data = nullptr;
        if (kind == "actor") { replacement = player; path.owner = current = &replacement; }
        if (kind == "guid") ++player.guid;
        if (kind == "area") ++area;
        if (kind == "game") ++gameId;
        if (kind == "frame") ++frame;
        if (kind == "revision") ++revision;
        if (kind == "no_player") current = nullptr;
        if (kind == "no_path") player.path = nullptr;
        return true;
    }

    static ScriptActions::MoveState Capture(Game::Unit* actor) {
        ++captures;
        ScriptActions::MoveState out{gameId,revision,reinterpret_cast<uintptr_t>(actor),frame,
            actor ? actor->guid : 0, actor && actor->path ? area : 0, {}, nullptr};
        out.reason = Game::CaptureMotion(actor, frame, [](uint32_t type, uint32_t id) {
            return type==Game::UnitType::Monster && id==88 ? &target : nullptr;
        }, out.motion);
        return out;
    }
};

int ResetCoordinateMoveFixture(lua_State* L) {
    CoordinateMoveFixture::Reset(Script::ArgString(L,1));
    return 0;
}

int CoordinateMoveFixtureCounts(lua_State* L) {
    lua_pushinteger(L,CoordinateMoveFixture::sends);
    lua_pushinteger(L,CoordinateMoveFixture::captures);
    return 2;
}

int CoordinateMotionFixture(lua_State* L) {
    const auto state = CoordinateMoveFixture::Capture(CoordinateMoveFixture::CurrentActor());
    assert(!state.reason);
    const Game::MotionProvenance provenance{state.gameId,state.mapRevision,state.area};
    Game::PushMotionSnapshot(L,state.motion,&provenance);
    return 1;
}

void CheckCoordinateMove() {
    using ScriptActions::CoordinateMove;
    lua_State* L = luaL_newstate();
    luaL_openlibs(L);
    lua_register(L,"move",(Script::Bind<CoordinateMove<CoordinateMoveFixture,false>>));
    lua_register(L,"observed",(Script::Bind<CoordinateMove<CoordinateMoveFixture,true>>));
    lua_register(L,"reset",Script::Bind<ResetCoordinateMoveFixture>);
    lua_register(L,"counts",CoordinateMoveFixtureCounts);
    lua_register(L,"motion",CoordinateMotionFixture);
    if (luaL_dostring(L,R"lua(
        reset('walk')
        local function once(...) assert(select('#',...) == 1 and (...) == true) end
        once(move(42.5,99.5,true))
        local sends,captures=counts()
        assert(sends==1 and captures==0)
        reset('refused')
        local function rejected(...) assert(select('#',...) == 1 and (...) == false) end
        rejected(move(42,99))
        sends,captures=counts()
        assert(sends==1 and captures==0)
        local function check(kind,status)
            reset(kind)
            local accepted,row=observed(42.5,99.5,kind=='walk' and true or nil)
            local sent,shots=counts()
            assert(accepted==(kind~='refused') and sent==1 and shots==2)
            assert(row.status==status,kind..' got '..row.status)
            assert(row.game_id==8 and row.map_revision==12 and row.frame==100 and row.player_id==77 and row.area==2)
            assert(row.x==42 and row.y==99 and row.walk==(kind=='walk'))
            return row
        end
        local exact=check('walk','active_exact')
        local m=exact.motion
        assert(exact.same_context and exact.matched_before==false and m.mode==2 and m.active)
        assert(m.target_token_present==false)
        assert(m.goal_x==42 and m.target_x==42 and m.end_x==42 and m.waypoint_x==41 and m.pending_action==0)
        assert(check('preexisting','ambiguous').matched_before)
        local repeated=check('preexisting_target','ambiguous')
        assert(repeated.matched_before and not repeated.motion.target_token_present)
        assert(check('refused','refused').matched_before)
        assert(check('unknown_before','ambiguous').before_reason=='invalid_path')
        local inactive=check('inactive','inactive').motion
        assert(inactive.goal_x==42 and inactive.end_x==42 and not inactive.active and not inactive.waypoint_x)
        assert(check('animation','inactive').motion.active)
        local short=check('short','adjusted_path').motion
        assert(short.goal_x==42 and short.target_x==41 and short.end_x==41)
        assert(check('end_only','adjusted_path').motion.target_x==42)
        assert(check('other_goal','other_goal').motion.goal_x==41)
        local target=check('target','retained_target').motion
        assert(target.target_token_present and target.path_target.type_id==1 and target.path_target.id==88)
        m=check('unresolved','ambiguous').motion
        assert(m.active and m.target_token_present and not m.path_target)
        local unresolved=motion()
        assert(unresolved.game_id==8 and unresolved.frame==100 and unresolved.area==2
            and unresolved.player_id==77 and unresolved.map_revision==12)
        assert(unresolved.target_token_present and not unresolved.path_target)
        check('walk','active_exact')
        assert(motion().target_token_present==false and unresolved.target_token_present)
        assert(check('pending','retained_target').motion.pending_action==1)
        m=check('queued','retained_target').motion
        assert(m.pending_action==0 and m.queued_action==0x13)
        assert(check('no_pending_data','ambiguous').motion.pending_action==nil)
        for _,kind in ipairs{'actor','guid','area','game','frame','revision'} do
            local row=check(kind,'state_changed')
            assert(not row.same_context and not row.motion)
        end
        for _,kind in ipairs{'no_player','no_path'} do
            local row=check(kind,'state_missing')
            assert(not row.same_context and not row.motion and row.motion_reason==kind)
        end
        assert(exact.motion.target_x==42 and exact.motion.mode==2 and exact.motion.end_x==42)
        reset('walk')
        for _,request in ipairs{{-1,99,true},{42,65536,true},{'42',99,true},{42,99,1}} do
            assert(not pcall(observed,unpack(request)))
            local sent,shots=counts()
            assert(sent==0 and shots==0)
        end
    )lua")) {
        std::fprintf(stderr,"%s\n",lua_tostring(L,-1));
        assert(false && "coordinate movement observation contract");
    }
    lua_close(L);
}

void __fastcall ClearInteractionStub(Game::Unit* player) {
    ++clearedInteractions;
    Game::PlayerData* data = static_cast<Game::PlayerData*>(player->data);
    data->pending = data->queuedAction = data->targetType = data->targetGuid = 0;
}

struct Guard {
    Guard() { ++liveGuards; }
    ~Guard() { --liveGuards; }
};

int RetreatFixtureBinding(lua_State* L) {
    using namespace ScriptMap;
    auto* input = new (lua_newuserdata(L,sizeof(ArrivalRetreatInput))) ArrivalRetreatInput;
    ReadArrivalRetreat(L,1,*input);
    auto* output = new (lua_newuserdata(L,sizeof(ArrivalRetreatOutput))) ArrivalRetreatOutput;
    {
        Pathing::Grid grid;
        grid.originX = 100; grid.originY = 200; grid.width = 4; grid.height = 1;
        grid.blocked.assign(4,0);
        const std::vector<double> deadlines(4,std::numeric_limits<double>::infinity());
        ComputeArrivalRetreat(grid,{},deadlines,1,{100,200},*input,*output);
        output->frame = 42; output->playerId = 7; output->level = 2;
    }
    // The entire source graph is destroyed, and GC runs, before serialization.
    lua_gc(L,LUA_GCCOLLECT,0);
    return PushArrivalRetreat(L,*output);
}

int ArrivalSourceBinding(lua_State* L) {
    const auto source = ScriptMap::ReadArrivalSource(L,1);
    ScriptMap::PushArrivalSource(L,source);
    return 1;
}

int ArrivalContactOptionsBinding(lua_State* L) {
    using namespace ScriptMap;
    const bool contact = ReadArrivalContact(L,1);
    Script::RawField(L,1,"monsters");
    const int count = ArrivalSourceCount(L,-1);
    for (int i = 1; i <= count; ++i) {
        lua_rawgeti(L,-1,i);
        ReadArrivalSource(L,-1,contact);
        lua_pop(L,1);
    }
    lua_pop(L,1);
    lua_pushboolean(L,contact);
    return 1;
}

int ContactRetreatFixtureBinding(lua_State* L) {
    using namespace ScriptMap;
    const bool contact = ReadArrivalContact(L,1);
    auto* input = new (lua_newuserdata(L,sizeof(ArrivalRetreatInput))) ArrivalRetreatInput;
    ReadArrivalRetreat(L,1,*input);
    auto* output = new (lua_newuserdata(L,sizeof(ArrivalRetreatOutput))) ArrivalRetreatOutput;
    ArrivalSourceDetails frozen;
    Script::RawField(L,1,"source");
    if (!lua_isnil(L,-1)) frozen = ReadArrivalSource(L,-1,contact);
    lua_pop(L,1);
    Pathing::ContactArrivalWork work;
    double centerSeconds, contactSeconds = 0;
    {
        ArrivalSearches searches;
        auto& grid = searches.capture.collision;
        grid.originX = 100; grid.originY = 200; grid.width = 9; grid.height = 1; grid.blocked.assign(9,0);
        searches.capture.occupied.assign(grid.blocked.size(),0);
        auto source = frozen;
        source.fromId = source.identityAvailable = source.positionAvailable = true;
        source.id = 10; source.classId = 5; source.mode = source.assumedPace ? 4 : 2;
        source.source = {108,200,source.assumedPace ? source.source.speed : 2};
        Game::MonStats2Geometry geometry = {};
        geometry.sizeX = 2;
        assert(!CaptureOrdinaryGeometry(&geometry,source));
        searches.center = {100,200};
        searches.playerSpeed = 1;
        searches.playerSizeX = 2;
        searches.sources = {source.source};
        searches.contactRequested = contact;
        if (contact) searches.contactSources = {{108,200,source.source.speed,source.sizeX,source.resolvedRange}};
        searches.ValidateInputs();
        while (!searches.Advance(64)) {}
        ComputeArrivalRetreat(grid,{},searches.Deadlines(),1,{100,200},*input,*output,contact,source.assumedPace);
        output->frame = 42; output->playerId = 7; output->level = 2;
        centerSeconds = searches.monsters->Result()[0];
        if (contact) { work = searches.ContactWork(); contactSeconds = searches.contacts->Result()[0]; }
        frozen = source;
    }
    // The native snapshot/searches and geometry row are gone before GC/allocation.
    lua_gc(L,LUA_GCCOLLECT,0);
    PushArrivalRetreat(L,*output);
    PushArrivalSource(L,frozen);
    lua_setfield(L,-2,"source");
    Script::SetField(L,"monster_seconds",centerSeconds);
    if (contact) {
        Script::SetField(L,"contact_seconds",contactSeconds);
        PushContactWork(L,work);
        lua_setfield(L,-2,"contact_work");
    }
    return 1;
}

struct ProjectionFixtureClock {
    using time_point = std::chrono::time_point<std::chrono::steady_clock,std::chrono::microseconds>;
    static time_point now() noexcept {
        static time_point time{};
        return time += std::chrono::microseconds(1);
    }
};

int ProjectionFixtureBinding(lua_State* L) {
    using namespace ScriptMap;
    const auto began = ProjectionFixtureClock::now();
    if (!lua_checkstack(L,16)) throw Script::Error("projection fixture: insufficient Lua stack");
    auto* input = new (lua_newuserdata(L,sizeof(ProjectionInput))) ProjectionInput;
    ReadProjection(L,*input);
    const ProjectionWallBudget<ProjectionFixtureClock> budget{began,input->maxMs};
    const auto deadline = budget.Native();
    auto* output = deadline.Expired() ? nullptr : NewProjectionOutput(L,*input);
    if (output) {
        Pathing::Grid grid;
        grid.width = 24; grid.height = 8; grid.blocked.assign(24*8,0);
        grid.blocked[grid.Index(2,0)] = 1;
        std::vector<uint8_t> occupied(grid.blocked.size(),0);
        occupied[grid.Index(0,1)] = 1;
        if (ComputeArrivalProjection(grid,occupied,*input,*output,deadline)) {
            output->frame = 42; output->playerId = 7; output->level = 2;
        } else output = nullptr;
    }
    // Shared conversion froze all output; the native snapshot has been destroyed.
    lua_gc(L,LUA_GCCOLLECT,0);
    return PublishProjection(L,output,deadline);
}

template<bool PointGoal>
int RouteFixtureBinding(lua_State* L) {
    using namespace ScriptMap;
    const auto target = PointGoal ? RouteGoal{ReadPathPoint(L),std::nullopt}
        : RouteGoal{LevelPathHint(107,200,7,7),Script::ArgInt(L,1)};
    RejectSyncGoalReuse(L,PointGoal ? 3 : 2);
    const auto options = ReadLevelPathOptions(L,15,PointGoal ? RouteOptionsKind::Point : RouteOptionsKind::Level);
    constexpr size_t capacity = 14*7;
    auto* points = static_cast<Pathing::Point*>(lua_newuserdata(L,capacity*sizeof(Pathing::Point)));
    if (options.levelCount) {
        lua_gc(L,LUA_GCCOLLECT,0);
        assert(PointGoal && options.levelCount==2 && options.levels[0]==1 && options.levels[1]==2);
    }
    RouteValues values;
    bool detour;
    {
        Pathing::Grid grid;
        grid.Reset(100,200,14,7);
        std::fill(grid.blocked.begin(),grid.blocked.end(),uint8_t(0));
        for (int y = 200; y < 207; ++y) for (int x = 100; x < 114; ++x)
            grid.level[grid.Index(x,y)] = x < 107 ? 1 : 2;
        auto slot = std::make_shared<const Pathing::Grid>(std::move(grid));
        auto snapshot = slot;
        const auto goal = [frozen = snapshot.get(),target](int x, int y) {
            return target.level ? InsideLevel(*frozen,*target.level,x,y) : Pathing::Point{x,y} == target.hint;
        };
        if (!PointGoal) assert(goal(110,203) && !goal(109,203) && !goal(110,202));
        const Pathing::Point start{101,203};
        LevelRoute route(snapshot,start,target,{options.zones.begin(),options.zones.begin()+options.count},
            RouteExpansions,DetourExpansions,{},options.avoidCost);
        assert(route.Advance(1) == 1 && route.State() == LevelRouteStatus::Running);
        slot = std::make_shared<const Pathing::Grid>();
        slot.reset();
        while (route.State() == LevelRouteStatus::Running) assert(route.Advance(1) <= 1);
        detour = route.Detour();
        if (!detour) assert(route.Cells() == Pathing::FindPath(*snapshot,start,goal,target.hint));
        values = FreezeLevelRoute(route.ResultGrid(),route.Cells(),options.spacing,points,capacity,route.SqueezeMargin());
    }
    lua_gc(L,LUA_GCCOLLECT,0);
    PushRoute(L,values,points);
    lua_pushboolean(L,detour);
    return 2;
}

int LevelPathWorkFixtureBinding(lua_State* L) {
    const int work = ScriptMap::ReadLevelPathWork(L);
    const double maxMs = ScriptMap::ReadLevelPathMaxMs(L);
    lua_pushinteger(L,work);
    if (maxMs >= 0) lua_pushnumber(L,maxMs);
    else lua_pushnil(L);
    return 2;
}

template<ScriptMap::RouteOptionsKind Kind>
int GoalReuseOptionsFixtureBinding(lua_State* L) {
    const auto options = ScriptMap::ReadLevelPathOptions(L,15,Kind);
    lua_pushboolean(L,options.reuseGoal);
    lua_pushinteger(L,options.count);
    lua_pushinteger(L,options.followSteps);
    return 3;
}

struct RouteObservationFixture {
    ScriptMap::LevelPathAnchor anchor{8,19,77,2,{101,203}};
    ScriptMap::RouteGoal target{};
    std::vector<int> levels{2,4,9};
    std::vector<Pathing::Zone> avoid;
    std::optional<ScriptMap::LevelRoute> route;
    int avoidCount = 0, closeOnLookup = 0;
    bool open = true, reverseSelected = false, goalReused = false;

    static RouteObservationFixture& Self(lua_State* L) {
        return *static_cast<RouteObservationFixture*>(lua_touserdata(L,lua_upvalueindex(1)));
    }

    static int Configure(lua_State* L) {
        auto& self = Self(L);
        self.target = {ScriptMap::ReadPathPoint(L),std::nullopt};
        const auto options = ScriptMap::ReadLevelPathOptions(L,15,ScriptMap::RouteOptionsKind::AsyncPoint);
        self.avoidCount = options.avoidCount;
        self.avoid.assign(options.zones.begin(),options.zones.begin()+options.count);
        return 0;
    }

    static int Observe(lua_State* L) {
        auto& self = Self(L);
        using namespace ScriptMap;
        return ObserveLevelPath(L,[&](lua_State*) -> std::optional<LevelPathObservationView> {
            // Simulate the native owner being released by a finalizer between lookups.
            if (self.closeOnLookup && --self.closeOnLookup == 0) {
                self.route.reset();
                self.open = false;
            }
            if (!self.open) return std::nullopt;
            return LevelPathObservationView{self.anchor,self.target,402,self.avoidCount,self.levels,
                self.route ? &self.route->PaddedGrid() : nullptr,self.reverseSelected,self.goalReused};
        });
    }
};

void CheckRouteObservation() {
    using namespace ScriptMap;
    RouteObservationFixture fixture;
    lua_State* L = luaL_newstate();
    luaL_openlibs(L);
    const auto bind = [&](const char* name, lua_CFunction fn) {
        lua_pushlightuserdata(L,&fixture);
        lua_pushcclosure(L,fn,1);
        lua_setglobal(L,name);
    };
    bind("configure",Script::Bind<RouteObservationFixture::Configure>);
    bind("observe",Script::Bind<RouteObservationFixture::Observe>);
    const auto check = [&](const char* code) {
        if (luaL_dostring(L,code)) {
            std::fprintf(stderr,"%s\n",lua_tostring(L,-1));
            assert(false && "level path observation contract");
        }
    };
    check(R"lua(
        configure(111.5,203.25,{avoid={{x=105.5,y=203.5,radius=1},{x=110,y=204,radius=0}}})
        for _,arg in ipairs{1,'true',{}} do assert(not pcall(observe,nil,arg)) end
        assert(select('#',observe(nil))==1 and select('#',observe(nil,false))==1)
        local m,bytes,why=observe(nil,true)
        assert(m.game_id==8 and m.player_id==77 and m.area==2 and m.capture_frame==402 and m.map_revision==19)
        assert(m.start_x==101 and m.start_y==203 and m.kind=='point' and m.goal_x==111 and m.goal_y==203)
        assert(m.goal_level==nil and m.avoid_count==2 and table.concat(m.levels,',')=='2,4,9')
        assert(not m.padded_ready and m.origin_x==nil and m.width==nil and not bytes and why=='padded_unavailable')
        assert(m.reverse_selected==false and m.goal_reused==false)
        m.levels[1]=99
        assert(observe(nil).levels[1]==2)
    )lua");
    auto grid = std::make_shared<Pathing::Grid>();
    grid->Reset(100,200,14,7);
    std::fill(grid->blocked.begin(),grid->blocked.end(),uint8_t(0));
    grid->blocked.front() = 1;
    std::weak_ptr<const Pathing::Grid> retained = grid;
    assert(fixture.avoid.size() == 1);
    fixture.route.emplace(std::move(grid),fixture.anchor.start,fixture.target,std::move(fixture.avoid));
    while (fixture.route->State() == LevelRouteStatus::Running) fixture.route->Advance(256);
    assert(fixture.route->Detour() && &fixture.route->ResultGrid() != &fixture.route->PaddedGrid());
    auto revised = fixture.anchor;
    ++revised.revision;
    bool stale = false;
    assert(!CheckLevelPathAnchor(fixture.anchor,revised,stale) && stale && !retained.expired());
    check(R"lua(
        saved,payload=observe(nil,true)
        assert(saved.map_revision==19 and saved.capture_frame==402 and saved.avoid_count==2)
        assert(saved.padded_ready and saved.origin_x==100 and saved.origin_y==200
            and saved.width==14 and saved.height==7)
        assert(payload==string.char(1)..string.rep(string.char(0),97))
    )lua");
    fixture.closeOnLookup = 3;
    check(R"lua(
        local m,why=observe(nil,true)
        assert(m==nil and why=='closed' and payload:byte(1)==1 and saved.levels[3]==9)
        m,why=observe(nil); assert(m==nil and why=='closed')
    )lua");
    assert(retained.expired());
    fixture.open = true;
    fixture.reverseSelected = fixture.goalReused = true;
    fixture.target = {{},9};
    check(R"lua(
        local m=observe(nil)
        assert(m.kind=='level' and m.goal_level==9 and m.goal_x==nil and m.goal_y==nil)
    )lua");
    fixture.closeOnLookup = 2;
    check(R"lua(local m,why=observe(nil,true); assert(m==nil and why=='closed'))lua");

    // Keeping the start outside these grids avoids unrelated A* allocations.
    fixture.open = true;
    for (int width : {2048,2049}) {
        auto big = std::make_shared<Pathing::Grid>();
        big->width = width;
        big->height = 2048;
        big->blocked.assign(size_t(width)*big->height,uint8_t(1));
        fixture.route.emplace(std::move(big),Pathing::Point{-1,-1},fixture.target);
        if (width == 2048) check(R"lua(
            local m,b=observe(nil,true)
            assert(m.padded_ready and #b==4194304 and b:byte(#b)==1)
            assert(m.reverse_selected and m.goal_reused)
        )lua");
        else check(R"lua(
            assert(select('#',observe(nil))==1)
            local m,b,why=observe(nil,true)
            assert(m.padded_ready and m.width==2049 and b==nil and why=='collision_too_large')
        )lua");
    }
    lua_close(L);
}

int MapInvalidationFixtureBinding(lua_State* L) {
    auto& cache = *static_cast<ScriptMap::MapCache*>(lua_touserdata(L,lua_upvalueindex(1)));
    auto& revision = *static_cast<uint64_t*>(lua_touserdata(L,lua_upvalueindex(2)));
    ScriptMap::InvalidateMapCache(L,cache,revision);
    return 0;
}

struct SafeSpotFixtureClock {
    using time_point = std::chrono::time_point<SafeSpotFixtureClock,std::chrono::microseconds>;
    inline static time_point ticks{};
    inline static std::chrono::microseconds readDelay{}, validationDelay{};

    static time_point now() {
        const auto read = ticks;
        ticks += readDelay;
        return read;
    }
};

struct SafeSpotFixtureSource {
    inline static ScriptMap::SafeSpotContext live{8,12,77,100,2};
    inline static Pathing::Point anchor{0,0};
    inline static bool leaving = false;
    inline static size_t captures = 0, occupiedReads = 0;
    inline static int checksUntilInvalidated = 0;
    inline static std::shared_ptr<const ScriptMap::GridSnapshot> slot;
    inline static std::weak_ptr<const ScriptMap::GridSnapshot> lastGrid;

    static const char* CapturePassage(ScriptMap::SafeSpotProvenance& capture, Pathing::PassageOptions& input,
        Pathing::GoalTest& blocked) {
        if (leaving || !live.gameId) return "not_in_game";
        if (!live.area) return "identity_unavailable";
        capture = {live,anchor};
        input.startX = anchor.x + 0.75;
        input.startY = anchor.y + 0.5;
        blocked = [](int x,int y) { ++occupiedReads; return x == 12 && y == 11; };
        return nullptr;
    }

    static bool PassageCurrent(const ScriptMap::SafeSpotProvenance& capture, const Pathing::PassageOptions&) {
        return LegCurrent(capture);
    }

    static ScriptMap::CoordinateEndpointResult CoordinateEndpoint(Pathing::Point goal, bool wantPrefix) {
        if (!live.gameId || !live.area || leaving) return {};
        using Pathing::Point;
        const bool original = anchor == Point{};
        const Point start = original ? Point{7841,8040} : anchor;
        const Point wall = original ? Point{7839,8040} : start.x == 7834 ? Point{7834,8175} : Point{4883,4997};
        const ScriptMap::ActorFootprint own{start.x,start.y,1,0x80};
        return ScriptMap::InspectCoordinateEndpoint(start,goal,wantPrefix,[&](int x, int y) {
            return ScriptMap::KnownCoordinateFootprintBlocked(x,y,own,0,
                [&](int cx, int cy) -> std::optional<uint16_t> {
                    if (original ? cx < 7838 || cx > 7843 || cy < 8038 || cy > 8042
                        : std::abs(cx-start.x) > 12 || std::abs(cy-start.y) > 12) return {};
                    return uint16_t(ScriptMap::ActorCollisionAt(own,cx,cy) | (Point{cx,cy} == wall ? 1 : 0));
                });
        });
    }

    static void ReadOccupancy(Pathing::SafeSpotOptions& options) {
        options.liveBlocked = [](int x, int y) { ++occupiedReads; return x == 1 && y == 0; };
    }
    static std::shared_ptr<const Pathing::Grid> Capture(ScriptMap::SafeSpotProvenance& capture,
        Pathing::SafeSpotOptions& options) {
        ++captures;
        auto grid = ScriptMap::WarmSafeSpotGrid(slot,live);
        if (grid) {
            capture = {live,anchor};
            ReadOccupancy(options);
        }
        return grid;
    }
    static ScriptMap::SafeSpotContext Current(const ScriptMap::SafeSpotContext&) {
        SafeSpotFixtureClock::ticks += SafeSpotFixtureClock::validationDelay;
        if (checksUntilInvalidated && --checksUntilInvalidated == 0) ++live.revision;
        return leaving ? ScriptMap::SafeSpotContext{} : live;
    }
    static const char* CaptureLeg(ScriptMap::SafeSpotProvenance& capture, Pathing::SafeSpotOptions& options,
        std::shared_ptr<const Pathing::Grid>& grid) {
        if (!live.gameId || leaving) return "not_in_game";
        if (!live.area) return "identity_unavailable";
        grid = Capture(capture,options);
        return grid ? nullptr : "grid_cold";
    }
    static bool LegCurrent(const ScriptMap::SafeSpotProvenance& capture) {
        const auto current = Current(capture.context);
        return current.gameId == capture.context.gameId && current.playerId == capture.context.playerId &&
            current.area == capture.context.area && current.revision == capture.context.revision &&
            current.frame == capture.context.frame && anchor == capture.anchor;
    }
};

int SafeSpotFixtureState(lua_State* L) {
    const auto read = [L](int i) { return Script::ArgInt(L,i); };
    SafeSpotFixtureSource::live = {uint64_t(read(1)),uint64_t(read(2)),uint32_t(read(3)),uint32_t(read(4)),read(5)};
    SafeSpotFixtureSource::anchor = {read(6),read(7)};
    SafeSpotFixtureSource::leaving = Script::OptBool(L,8,false);
    return 0;
}

int SafeSpotFixtureGrid(lua_State* L) {
    using namespace ScriptMap;
    using Fixture = SafeSpotFixtureSource;
    const auto kind = Script::ArgString(L,1);
    if (kind == "cold") {
        Fixture::slot.reset();
        return 0;
    }
    auto grid = std::make_shared<Pathing::Grid>();
    grid->Reset(-12,-12,25,25);
    std::fill(grid->blocked.begin(),grid->blocked.end(),uint8_t(0));
    std::fill(grid->level.begin(),grid->level.end(),uint16_t(Fixture::live.area));
    if (kind == "trapped") std::fill(grid->blocked.begin(),grid->blocked.end(),uint8_t(1));
    std::vector<int> levels{Fixture::live.area};
    if (kind == "merged") levels.push_back(Fixture::live.area + 1);
    if (kind == "other") ++levels.front();
    Fixture::slot = std::make_shared<const GridSnapshot>(GridSnapshot{
        grid,std::move(levels),Fixture::live.revision + (kind == "old"),kind == "exact"});
    Fixture::lastGrid = Fixture::slot;
    return 0;
}

int SafeSpotFixtureCounts(lua_State* L) {
    lua_pushinteger(L,int(SafeSpotFixtureSource::captures));
    lua_pushinteger(L,int(SafeSpotFixtureSource::occupiedReads));
    lua_pushboolean(L,!SafeSpotFixtureSource::lastGrid.expired());
    return 3;
}

int SafeSpotFixtureInvalidateOnCheck(lua_State* L) {
    SafeSpotFixtureSource::checksUntilInvalidated = Script::ArgInt(L,1);
    return 0;
}

int SafeSpotFixtureSetClock(lua_State* L) {
    SafeSpotFixtureClock::readDelay = std::chrono::microseconds(Script::ArgInt(L,1));
    SafeSpotFixtureClock::validationDelay = std::chrono::microseconds(Script::ArgInt(L,2));
    return 0;
}

int SafeSpotFixtureSync(lua_State* L) {
    using namespace ScriptMap;
    using Fixture = SafeSpotFixtureSource;
    const auto input = ReadSafeSpotInput(L);
    FrozenSafeSpot frozen;
    {
        auto options = MakeSafeSpotOptions(input);
        Fixture::ReadOccupancy(options);
        const auto result = Pathing::FindSafeSpot(*Fixture::slot->grid,Fixture::anchor,MakeSafeSpotThreats(input),options);
        FreezeSafeSpot(result,Fixture::anchor,input.radius,input.risk,frozen);
    }
    return PushSafeSpot(L,frozen);
}

struct ExploreFixtureSource {
    inline static ScriptMap::ExploreContext live{{1,12,77,2,{0,0}},0,100};
    inline static ScriptMap::ExploreCoverage coverage;
    inline static int act = 0;
    inline static bool staleCapture = false;
    inline static int staleOnCheck = 0;
    inline static std::shared_ptr<const ScriptMap::GridSnapshot> slot;
    inline static std::weak_ptr<const ScriptMap::GridSnapshot> last;
    static constexpr size_t Cells = 32 * 24;

    static const char* Capture(ScriptMap::ExploreCapture& capture) {
        if (!live.anchor.gameId) return "not_in_game";
        if (!slot) return "identity_unavailable";
        const auto& level = coverage.For(live.anchor.area,Cells);
        capture = {live,slot,level.seen};
        capture.context.coverageRevision = level.revision;
        if (staleCapture) ++capture.context.coverageRevision;
        return nullptr;
    }

    static ScriptMap::ExploreContext Current(const ScriptMap::LevelPathAnchor&) {
        SafeSpotFixtureClock::ticks += SafeSpotFixtureClock::validationDelay;
        if (staleOnCheck && --staleOnCheck == 0) coverage.Changed(coverage.For(live.anchor.area,Cells));
        auto context = live;
        context.coverageRevision = coverage.Revision(live.anchor.area);
        return context;
    }
};

int ExploreFixtureState(lua_State* L) {
    using F = ExploreFixtureSource;
    const auto arg = [L](int i) { return Script::ArgInt(L,i); };
    F::live = {{uint64_t(arg(1)),uint64_t(arg(2)),uint32_t(arg(3)),arg(4),{arg(5),arg(6)}},0,uint32_t(arg(7))};
    F::coverage.SetContext(&F::act,F::live.anchor.gameId);
    return 0;
}

int ExploreFixtureGrid(lua_State* L) {
    using namespace ScriptMap;
    using F = ExploreFixtureSource;
    const auto kind = Script::ArgString(L,1);
    F::staleCapture = kind == "stale";
    if (kind == "drop") {
        F::slot.reset();
        return 0;
    }
    auto grid = std::make_shared<Pathing::Grid>();
    grid->Reset(-8,-8,32,24);
    std::fill(grid->blocked.begin(),grid->blocked.end(),uint8_t(kind == "blocked"));
    std::fill(grid->level.begin(),grid->level.end(),uint16_t(F::live.anchor.area));
    if (kind == "snapped") grid->blocked[grid->Index(0,0)] = 1;
    F::slot = std::make_shared<const GridSnapshot>(GridSnapshot{
        grid,{F::live.anchor.area},F::live.anchor.revision,true});
    F::last = F::slot;
    return 0;
}

int ExploreFixtureCoverage(lua_State* L) {
    using F = ExploreFixtureSource;
    const auto op = Script::ArgString(L,1);
    const int area = Script::OptInt(L,2,F::live.anchor.area);
    auto& level = F::coverage.For(area,F::Cells);
    if (op=="mark" && !level.seen[0]) { level.seen[0] = 1; F::coverage.Changed(level); }
    else if (op=="reset") F::coverage.Reset(level);
    else if (op=="invalidate") F::coverage.Invalidate();
    lua_pushinteger(L,int(level.revision));
    lua_pushboolean(L,level.seen[0]!=0);
    return 2;
}

int ExploreFixtureSync(lua_State* L) {
    using namespace ScriptMap;
    using F = ExploreFixtureSource;
    const auto input = ReadExploreInput(L);
    Pathing::ExploreChoice choice;
    {
        const auto& grid = *F::slot->grid;
        const auto& anchor = F::live.anchor;
        Pathing::Point start;
        if (Pathing::NearestPassable(grid,anchor.start,4,start))
            choice = Pathing::ChooseExploration(grid,start,uint16_t(anchor.area),
                F::coverage.For(anchor.area,F::Cells).seen,MakeExploreOptions(input));
    }
    return PushExploreChoice(L,choice,0);
}

int ExploreFixtureStaleOnCheck(lua_State* L) {
    ExploreFixtureSource::staleOnCheck = Script::ArgInt(L,1);
    return 0;
}

void CheckExploreJobs() {
    using F = ExploreFixtureSource;
    using Jobs = ScriptMap::ExploreJobs<F,SafeSpotFixtureClock>;
    lua_State* L = luaL_newstate();
    luaL_openlibs(L);
    Jobs::Register(L);
    lua_register(L,"begin",Script::Bind<Jobs::Begin>);
    lua_register(L,"sync",Script::Bind<ExploreFixtureSync>);
    lua_register(L,"context",Script::Bind<ExploreFixtureState>);
    lua_register(L,"grid",Script::Bind<ExploreFixtureGrid>);
    lua_register(L,"coverage",Script::Bind<ExploreFixtureCoverage>);
    lua_register(L,"set_clock",Script::Bind<SafeSpotFixtureSetClock>);
    lua_register(L,"held",[](lua_State* state) { lua_pushboolean(state,!F::last.expired()); return 1; });
    lua_register(L,"stale_on_check",Script::Bind<ExploreFixtureStaleOnCheck>);
    if (luaL_dostring(L,R"lua(
        local function unavailable(reason, got, status) assert(got==nil and status==reason, tostring(status)) end
        local function same(a,b)
            for k,v in pairs(a) do if k~='elapsed_ms' then assert(b[k]==v,k) end end
            for k,v in pairs(b) do if k~='elapsed_ms' then assert(a[k]==v,k) end end
            assert(a.elapsed_ms>=0 and b.elapsed_ms>=0)
        end
        context(0,12,77,2,0,0,100); unavailable('not_in_game',begin{})
        context(1,12,77,2,0,0,100); unavailable('identity_unavailable',begin{})
        grid('stale'); unavailable('stale',begin{})
        grid('snapped')
        for _,bad in ipairs{false,{cell=3},{minimum=1.5},{heading_x=0/0},
            {targets=0},{targets={{x=0,y=0}}},{exclude={{x=math.huge,y=1}}}} do
            assert(not pcall(begin,bad))
        end
        local many={}; for i=1,513 do many[i]={id=i,x=0,y=0} end
        assert(not pcall(begin,{targets=many}) and not pcall(begin,{exclude=many}))
        local options={minimum=1,targets={{id=4294967295,x=2.8,y=0}}}
        local expected=sync(options)
        local job,capture,setup=begin(options)
        assert(job and capture>=0 and setup>=0)
        unavailable('busy',begin{})
        unavailable('running',job:result())
        options.targets[1].x=9
        local r=coverage('read')
        local other=coverage('mark',3)
        assert(coverage('mark',3)==other and coverage('read')==r)
        for _,args in ipairs{{-1},{65537},{1.5},{1,-1},{1,16.1},{1,0/0},{1,'0'}} do
            assert(not pcall(job.step,job,unpack(args)))
        end
        local s,n,t=job:step(0); assert(s=='running' and n==0 and t>=0)
        s,n=job:step(100,0); assert(s=='running' and n==0)
        set_clock(0,1000)
        s,n=job:step(100,0.5); assert(s=='running' and n==0)
        set_clock(1000,0)
        s,n=job:step(2048,2.5); assert(s=='running' and n==256)
        set_clock(0,0)
        s,n=job:step(); assert(s=='running' and n==0)
        grid('drop'); assert(held())
        context(1,12,77,2,0,0,101)
        assert(job:step()=='complete')
        same(job:result(),expected)
        job:close(); job:close(); assert(not held())
        s,n=job:step(); assert(s=='closed' and n==0)
        unavailable('closed',job:result())

        -- Complete with no walkable start, a valid empty choice.
        grid('blocked'); job=assert(begin{}); same(job:result(),sync{})
        assert(not job:result().found and job:step()=='complete')
        job=nil; collectgarbage('collect'); grid('drop'); assert(not held())

        grid('open'); r=coverage('mark')
        job=assert(begin{}); assert(coverage('mark')==r)
        context(1,12,77,2,0,0,102)
        assert(job:step()=='complete')
        same(job:result(),sync{})
        stale_on_check(2); unavailable('stale',job:result()); job:close()
        job=assert(begin{}); coverage('reset')
        assert(job:step(0)=='stale'); unavailable('stale',job:result()); job:close()
        job=assert(begin{}); r=coverage('mark')
        assert(job:step(0,0)=='stale'); job:close()
        job=assert(begin{})
        context(1,13,77,2,0,0,103)
        assert(select(2,coverage('read')) and coverage('read')==r)
        unavailable('stale',job:result()); job:close()
        unavailable('stale',begin{}) -- Previous collision snapshot.
        local invalidated=coverage('invalidate')
        assert(invalidated>r and select(2,coverage('read')) and invalidated==coverage('read'))

        for _,changed in ipairs{{1,13,78,2,0,0,104},{1,13,77,3,0,0,104},
            {1,13,77,2,1,0,104},{2,13,77,2,0,0,104}} do
            context(1,13,77,2,0,0,104); grid('open'); job=assert(begin{})
            context(unpack(changed)); s,n=job:step(1); assert(s=='stale' and n==0)
            context(1,13,77,2,0,0,104)
            unavailable('stale',job:result()); job:close()
        end
        assert(not select(2,coverage('read'))) -- New game, same act pointer.
        grid('open'); job=assert(begin{})
        assert(job:step(1)=='running')
        job:close(); job=assert(begin{})
        s,n=job:step(1); assert(s=='running' and n==0) -- Gate survives job replacement.
        job=nil; collectgarbage('collect')
        assert(begin{})
    )lua")) {
        std::fprintf(stderr,"%s\n",lua_tostring(L,-1));
        assert(false && "exploration Lua job contract");
    }
    lua_close(L);
    F::slot.reset();
    assert(F::last.expired());
}

struct DetourFixture {
    inline static ScriptMap::DetourContext live{{1,12,77,2,{0,0}},100};
    inline static std::shared_ptr<Pathing::Grid> raw;
    inline static std::shared_ptr<const ScriptMap::GridSnapshot> warm;
    inline static std::weak_ptr<const ScriptMap::GridSnapshot> last;
    inline static int staleOnCheck = 0;
    inline static bool lowLimit = false;

    static const char* Capture(ScriptMap::DetourCapture& capture) {
        if (!live.anchor.gameId) return "not_in_game";
        if (!live.anchor.area || (!warm && !raw)) return "identity_unavailable";
        capture = {live,warm,lowLimit ? 1u : ScriptMap::RouteExpansions};
        lowLimit = false;
        return nullptr;
    }

    static ScriptMap::DetourContext Current(const ScriptMap::LevelPathAnchor&) {
        SafeSpotFixtureClock::ticks += SafeSpotFixtureClock::validationDelay;
        if (staleOnCheck && --staleOnCheck == 0) ++live.anchor.revision;
        return live;
    }

    static const Pathing::Grid* Raw(const ScriptMap::LevelPathAnchor&) { return raw.get(); }
};

void CheckDetourJobs() {
    using F = DetourFixture;
    using Jobs = ScriptMap::DetourJobs<F,SafeSpotFixtureClock>;
    lua_State* L = luaL_newstate();
    luaL_openlibs(L);
    Jobs::Register(L);
    lua_register(L,"begin",Script::Bind<Jobs::Begin>);
    lua_register(L,"limit_next",[](lua_State*) { F::lowLimit = true; return 0; });
    lua_register(L,"clock",Script::Bind<SafeSpotFixtureSetClock>);
    lua_register(L,"context",(+[](lua_State* state) {
        const auto arg = [state](int i) { return Script::ArgInt(state,i); };
        F::live = {{uint64_t(arg(1)),uint64_t(arg(2)),uint32_t(arg(3)),arg(4),{arg(5),arg(6)}},uint32_t(arg(7))};
        return 0;
    }));
    lua_register(L,"frame",[](lua_State*) { ++F::live.frame; return 0; });
    lua_register(L,"stale_on_result",[](lua_State*) { F::staleOnCheck = 2; return 0; });
    lua_register(L,"held",[](lua_State* state) { lua_pushboolean(state,!F::last.expired()); return 1; });
    lua_register(L,"grid",(+[](lua_State* state) {
        using ScriptMap::GridSnapshot;
        const auto kind = Script::ArgString(state,1);
        F::warm.reset();
        if (kind == "evict") {
            F::raw.reset();
            return 0;
        }
        F::raw = std::make_shared<Pathing::Grid>();
        auto& grid = *F::raw;
        grid.Reset(-12,-12,96,96);
        std::fill(grid.level.begin(),grid.level.end(),uint16_t(F::live.anchor.area));
        if (kind == "open") {
            std::fill(grid.blocked.begin(),grid.blocked.end(),uint8_t(0));
        } else if (kind != "blocked") {
            for (int x = 0; x <= 12; ++x) grid.blocked[grid.Index(x,0)] = 0;
            for (int y = 1; y <= 8; ++y) grid.blocked[grid.Index(6,y)] = 0;
            grid.blocked[grid.Index(12,9)] = 0; // isolated even though it can be snapped
        }
        if (kind != "cold") {
            F::warm = std::make_shared<const GridSnapshot>(GridSnapshot{
                F::raw,{F::live.anchor.area},F::live.anchor.revision,true});
            F::last = F::warm;
        }
        return 0;
    }));
    if (luaL_dostring(L,R"lua(
        local function unavailable(reason, got, status)
            assert(got==nil and status==reason, tostring(status))
        end
        local function finish(job, budget, expected)
            local charged = 0
            for _=1,1000 do
                frame()
                local status,n,ms=job:step(budget)
                assert(n>=0 and n<=budget and ms>=0)
                charged=charged+n
                if status~='running' then
                    assert(status==(expected or 'found'),status)
                    return charged
                end
            end
            error('detour job did not finish')
        end
        local function costs(result, a,b,c,extra)
            assert(result.to_via==a and result.via_to_goal==b and result.direct==c and result.extra==extra)
        end
        context(0,12,77,2,0,0,100); unavailable('not_in_game',begin(0,0,0,0))
        context(1,12,77,2,0,0,100); unavailable('identity_unavailable',begin(0,0,0,0))
        assert(not pcall(begin,6,8.5,12,0) and not pcall(begin,6,8,12,0/0))
        grid('cold')
        local job,ms=begin(6,8,12,0)
        assert(job and ms>=0)
        unavailable('busy',begin(6,8,12,0))
        unavailable('running',job:result())
        assert(not pcall(job.step,job) and not pcall(job.step,job,65537) and
            not pcall(job.step,job,1.5) and not pcall(job.step,job,1,16.1))
        local s,n=job:step(0); assert(s=='running' and n==0)
        s,n=job:step(100,0); assert(s=='running' and n==0)
        clock(0,1000)
        s,n=job:step(100,0.5); assert(s=='running' and n==0)
        clock(0,0)
        s,n=job:step(1); assert(s=='running' and n==1)
        s,n=job:step(1); assert(s=='running' and n==0)
        local tiny=1+finish(job,1)
        local result=assert(job:result())
        costs(result,14,14,12,16)
        assert(result.game==1 and result.player==77 and result.area==2 and result.frame==100
            and result.start_x==0 and result.start_y==0)
        job:close(); job:close(); unavailable('closed',job:result())
        job=assert(begin(6,8,12,0))
        s,n=job:step(1); assert(s=='running' and n==0)
        assert(finish(job,2048)==tiny)
        costs(assert(job:result()),14,14,12,16)
        stale_on_result(); unavailable('stale',job:result())
        job:close()

        grid('warm'); job=assert(begin(0,1,0,0))
        grid('evict'); assert(held())
        assert(finish(job,2048)==6) -- three snaps and three zero-distance pairs
        costs(assert(job:result()),0,0,0,0)
        job=nil; collectgarbage('collect'); assert(not held())
        grid('warm'); job=assert(begin(12,9,12,0))
        finish(job,2048,'unreachable'); unavailable('unreachable',job:result()); job:close()
        grid('blocked'); job=assert(begin(0,0,0,0))
        assert(finish(job,2048,'unreachable')==1); job:close()
        grid('open'); job=assert(begin(1,1,2,2))
        frame(); s,n=job:step(4); assert(s=='running' and n==4)
        frame(); clock(1000,0)
        s,n=job:step(2048,2.5); assert(s=='running' and n==32,n)
        clock(0,0)
        finish(job,2048); costs(assert(job:result()),1.4,1.4,2.8,0)
        job:close()
        limit_next(); job=assert(begin(1,1,2,2))
        finish(job,2048,'limit'); unavailable('limit',job:result()); job:close()
        for _,changed in ipairs{{2,13,77,2,0,0,500},{1,14,77,2,0,0,500},
            {1,13,78,2,0,0,500},{1,13,77,3,0,0,500},{1,13,77,2,1,0,500}} do
            context(1,13,77,2,0,0,499); grid('cold'); job=assert(begin(6,8,12,0))
            job:step(1)
            context(unpack(changed)); s,n=job:step(10); assert(s=='stale' and n==0)
            context(1,13,77,2,0,0,500); unavailable('stale',job:result()); job:close()
        end
        assert(not pcall(begin,6,8,12,0,1))
        context(1,13,77,2,0,0,510); grid('cold')
        job=assert(begin(6,8,12,0,true))
        job:step(1)
        context(1,13,77,2,4,0,511)
        finish(job,256)
        context(1,13,77,2,6,6,520)
        result=assert(job:result())
        assert(result.frame==510 and result.start_x==0 and result.start_y==0)
        costs(result,14,14,12,16)
        context(1,14,77,2,6,6,521)
        unavailable('stale',job:result()); job:close()
        assert(begin(6,8,12,0)) -- lua_close releases the final process slot.
    )lua")) {
        std::fprintf(stderr,"%s\n",lua_tostring(L,-1));
        assert(false && "detour Lua job contract");
    }
    lua_close(L);
    F::warm.reset();
    F::raw.reset();
}

void CheckSafeSpotJobs() {
    using Jobs = ScriptMap::SafeSpotJobs<SafeSpotFixtureSource,SafeSpotFixtureClock>;
    lua_State* L = luaL_newstate();
    luaL_openlibs(L);
    Jobs::Register(L);
    lua_register(L,"begin_safe_spot",Script::Bind<Jobs::Begin>);
    lua_register(L,"coordinate_endpoint_clear",Script::Bind<Jobs::CoordinateEndpoint>);
    lua_register(L,"passage",Script::Bind<Jobs::Passage>);
    lua_register(L,"evaluate_safe_leg",Script::Bind<Jobs::EvaluateLeg>);
    lua_register(L,"safe_spot",Script::Bind<SafeSpotFixtureSync>);
    lua_register(L,"missile_exposure",Script::Bind<ScriptMap::MapMissileExposure>);
    lua_register(L,"missile_loss",Script::Bind<ScriptMap::MapMissileLoss>);
    lua_register(L,"missile_losses",Script::Bind<ScriptMap::MapMissileLosses>);
    lua_register(L,"set_context",Script::Bind<SafeSpotFixtureState>);
    lua_register(L,"set_grid",Script::Bind<SafeSpotFixtureGrid>);
    lua_register(L,"counts",Script::Bind<SafeSpotFixtureCounts>);
    lua_register(L,"invalidate_on_check",Script::Bind<SafeSpotFixtureInvalidateOnCheck>);
    lua_register(L,"set_clock",Script::Bind<SafeSpotFixtureSetClock>);
    if (luaL_dofile(L,CHARON_SOURCE_DIR "/tests/script_safe_spot.lua")) {
        std::fprintf(stderr,"%s\n",lua_tostring(L,-1));
        assert(false && "safe spot Lua job contract");
    }
    lua_close(L);
    assert(SafeSpotFixtureSource::lastGrid.expired());
}

struct RetreatFixtureSource : SafeSpotFixtureSource {
    struct Snapshot {
        Pathing::Grid grid;
        std::vector<uint8_t> occupied;
        std::vector<double> deadlines;
        ScriptMap::SafeSpotProvenance capture;
        bool complete, failed, assumedPace;
    };
    struct Handle { Snapshot* snapshot; };
    inline static int liveFields = 0;

    static int CloseField(lua_State* L) {
        auto* handle = static_cast<Handle*>(luaL_checkudata(L,1,"retreat_fixture_field"));
        if (handle->snapshot) {
            delete handle->snapshot;
            handle->snapshot = nullptr;
            --liveFields;
        }
        return 0;
    }

    static int NewField(lua_State* L) {
        const int state = Script::OptInt(L,1,0);
        auto* handle = new (lua_newuserdata(L,sizeof(Handle))) Handle{};
        luaL_getmetatable(L,"retreat_fixture_field");
        lua_setmetatable(L,-2);
        handle->snapshot = new Snapshot;
        ++liveFields;
        auto& field = *handle->snapshot;
        field.capture = {live,anchor};
        field.complete = state != 1;
        field.failed = state == 2;
        field.assumedPace = state == 3;
        field.grid.Reset(100,200,21,21);
        std::fill_n(field.grid.blocked.begin(),21,uint8_t(0));
        field.occupied.assign(441,0);
        field.occupied[6] = 1;
        field.deadlines.assign(441,std::numeric_limits<double>::infinity());
        field.deadlines[0] = 0;
        return 1;
    }

    static ScriptMap::ArrivalRetreatView Field(lua_State* L) {
        auto* snapshot = static_cast<Handle*>(luaL_checkudata(L,1,"retreat_fixture_field"))->snapshot;
        if (!snapshot || !snapshot->complete || snapshot->failed) throw Script::Error("retreat fixture field unavailable");
        return {snapshot->grid,snapshot->occupied,snapshot->deadlines,snapshot->capture,1,
            ScriptMap::ArrivalScope(true,snapshot->assumedPace)};
    }
};

void CheckRetreatJobs() {
    using Jobs = ScriptMap::ArrivalRetreatJobs<RetreatFixtureSource,SafeSpotFixtureClock>;
    lua_State* L = luaL_newstate();
    luaL_openlibs(L);
    Jobs::Register(L);
    luaL_newmetatable(L,"retreat_fixture_field");
    lua_pushcfunction(L,RetreatFixtureSource::CloseField);
    lua_setfield(L,-2,"__gc");
    lua_newtable(L);
    lua_pushcfunction(L,Script::Bind<Jobs::Begin>);
    lua_setfield(L,-2,"begin_retreat");
    lua_pushcfunction(L,RetreatFixtureSource::CloseField);
    lua_setfield(L,-2,"close");
    lua_setfield(L,-2,"__index");
    lua_pop(L,1);
    lua_register(L,"field",Script::Bind<RetreatFixtureSource::NewField>);
    lua_register(L,"set_context",Script::Bind<SafeSpotFixtureState>);
    lua_register(L,"set_clock",Script::Bind<SafeSpotFixtureSetClock>);
    lua_register(L,"invalidate",Script::Bind<SafeSpotFixtureInvalidateOnCheck>);
    if (luaL_dostring(L,R"lua(
        local function context(frame, game, revision, player, area, x)
            set_context(game or 8,revision or 12,player or 77,frame,area or 2,x or 100,200)
        end
        local function unavailable(reason, value, actual) assert(value==nil and actual==reason, tostring(actual)) end
        local function step(job, status, used, ...)
            local actual, work, ms=job:step(...)
            assert(actual==status and (not used or work==used) and ms>=0)
        end
        context(1)
        local opts={refuges={{x=102,y=200}},horizon=4}
        local f=field()
        for _, input in ipairs{false,{refuges={},horizon=0},{refuges={{x=124,y=200}},horizon=1},
            {refuges={[2]={x=100,y=200}},horizon=1},{refuges={},horizon=1,start={x=100,y=200}}} do
            assert(not pcall(f.begin_retreat,f,input))
        end
        for state=1,2 do assert(not pcall(f.begin_retreat,field(state),opts)) end
        local job,copy,setup=f:begin_retreat(opts)
        assert(job and copy>=0 and setup>=0)
        unavailable('busy',f:begin_retreat(opts))
        f:close(); assert(not pcall(f.begin_retreat,f,opts))
        f=nil; collectgarbage('collect')
        unavailable('running',job:sample(100,200))
        for _,args in ipairs{{-1},{1.5},{65537},{1,16.1},{1,-1},{1,0/0},{1,'1'}} do
            assert(not pcall(job.step,job,unpack(args)))
        end
        step(job,'running',0,65536,0)
        set_clock(0,125)
        step(job,'running',0,65536,0.125)
        set_clock(125,0)
        step(job,'running',256,65536,0.25)
        set_clock(0,0)
        step(job,'running',0,65536)
        context(2,nil,nil,nil,nil,101)
        step(job,'complete',192,65536)
        local a=assert(job:sample(100,200))
        assert(a.latest_departure==-1 and a.reachable and not a.terminal and a.successor.x==101 and a.successor.y==200)
        assert(a.game_id==8 and a.player_id==77 and a.area==2 and a.capture_frame==1 and a.map_revision==12
            and a.anchor_x==100 and a.anchor_y==200 and a.scope=='conditional_melee_contact')
        local middle=assert(job:sample(101,200))
        assert(middle.latest_departure==3 and middle.reachable and not middle.terminal
            and middle.successor.x==102 and middle.successor.y==200)
        local b=assert(job:sample(102,200))
        assert(b.terminal and b.reachable and b.latest_departure==4 and b.successor.x==102 and b.successor.y==200)
        local c=assert(job:sample(107,200))
        assert(not c.reachable and not c.terminal and c.latest_departure==-math.huge and c.successor==nil)
        assert(not pcall(job.sample,job,100.5,200) and not pcall(job.sample,job,121,200))
        job:close(); job:close(); unavailable('closed',job:sample(100,200))
        local fresh=assert(field():begin_retreat(opts)) -- Source collected without explicit close.
        collectgarbage('collect')
        step(fresh,'running',0,1)
        fresh=nil; collectgarbage('collect')

        context(3); f=field(); context(4,nil,13)
        unavailable('stale',f:begin_retreat(opts))
        for _, change in ipairs{{9,12,77,2},{8,13,77,2},{8,12,78,2},{8,12,77,3},{0,12,77,2}} do
            context(5); job=assert(field():begin_retreat(opts))
            context(6,unpack(change)); step(job,'stale',0,1,0)
            context(7); unavailable('stale',job:sample(100,200)); job:close()
        end
        context(8); job=assert(field():begin_retreat(opts)); step(job,'complete',448,65536)
        invalidate(2); unavailable('stale',job:sample(102,200)) -- Recheck after creating the sample table.
        job:close()

        context(9)
        f=field()
        local many={}
        for i=1,129 do many[i]={x=102,y=200} end
        for _, queries in ipairs{false,{},{{x=102}},{{x=102.5,y=200}},{{x=121,y=200}},
            {[2]={x=102,y=200}},many} do
            assert(not pcall(f.begin_retreat,f,{refuges=opts.refuges,horizon=4,query_cells=queries}))
        end
        opts.query_cells={{x=102,y=200},{x=103,y=200},{x=106,y=200},{x=102,y=200}}
        job=assert(f:begin_retreat(opts)); f:close()
        step(job,'running',2,2) -- The seed and terminal pop touch only the labels they need.
        unavailable('running',job:sample(102,200))
        context(10); step(job,'complete',2,65536)
        local target=assert(job:sample(103,200))
        assert(target.latest_departure==3 and target.successor.x==102 and not target.terminal)
        assert(job:sample(102,200).terminal and not job:sample(106,200).reachable)
        assert(not pcall(job.sample,job,101,200))
        context(11,nil,13); unavailable('stale',job:sample(103,200))
        context(12); step(job,'stale',0,1)
        job:close()
        job=assert(field(3):begin_retreat(opts))
        step(job,'complete',4,65536)
        assert(job:sample(103,200).scope=='hypothetical_melee_contact')
    )lua")) {
        std::fprintf(stderr,"%s\n",lua_tostring(L,-1));
        assert(false && "retreat job contract");
    }
    lua_close(L);
    assert(RetreatFixtureSource::liveFields == 0);
}

struct RetreatLegFixtureSource : SafeSpotFixtureSource {
    inline static ScriptMap::ArrivalSearches field;
    inline static ScriptMap::SafeSpotProvenance capture;
    inline static std::vector<ScriptMap::ArrivalSourceDetails> sources;
    inline static int assumed, recovery;

    static int Set(lua_State* L) {
        const int kind = Script::ArgInt(L,1);
        assumed = kind >= 1 && kind <= 3;
        recovery = kind == 2 || kind == 3 || kind == 4;
        capture = {live,anchor};
        field.capture.collision.Reset(88,188,25,25);
        std::fill(field.capture.collision.blocked.begin(),field.capture.collision.blocked.end(),uint8_t{});
        field.capture.occupied.assign(625,0);
        field.capture.occupied[field.capture.collision.Index(100,201)] = 1;
        field.center = anchor;
        field.contactRequested = kind != 5;
        field.failed = kind == 6;
        field.playerSizeX = 2;
        field.playerSpeed = 14.1;
        field.contactSources = {{kind == 7 ? 96 : 93,200,assumed ? 8.0 : 6.0,2,0}};
        if (kind == 8) field.contactSources = {{105,197,0.25,2,0}};
        if (kind == 9) field.contactSources.clear();
        sources.assign(1,{});
        sources[0].id = 10;
        if (recovery) {
            field.contactSources.push_back({96,200,6.0,2,0,3.0/25});
            sources.emplace_back().id = kind == 3 ? 10 : 11;
        }
        return 0;
    }

    static ScriptMap::ArrivalRetreatLegView LegField(lua_State*) {
        return {field,sources,capture,assumed,recovery};
    }
};

void CheckRetreatLeg() {
    lua_State* L = luaL_newstate();
    luaL_openlibs(L);
    lua_register(L,"retreat_leg",(Script::Bind<ScriptMap::QueryArrivalRetreatLeg<RetreatLegFixtureSource,SafeSpotFixtureClock>>));
    lua_register(L,"set_field",Script::Bind<RetreatLegFixtureSource::Set>);
    lua_register(L,"set_context",Script::Bind<SafeSpotFixtureState>);
    lua_register(L,"set_clock",Script::Bind<SafeSpotFixtureSetClock>);
    lua_register(L,"invalidate",Script::Bind<SafeSpotFixtureInvalidateOnCheck>);
    if (luaL_dostring(L,R"lua(
        local path={{x=101,y=200},{x=102,y=200}}
        local function query(...) return retreat_leg(nil,path,2,65536,16,...) end
        local function unavailable(reason, ...)
            local value, actual = ...
            assert(select('#',...)==2 and value==nil and actual==reason, tostring(actual))
        end
        set_context(8,12,77,24,2,100,200)
        set_clock(0,0)
        set_field(0)
        local strict=assert(query())
        assert(strict.scope=='conditional_melee_contact' and strict.assumed_sources==0 and strict.recovery_sources==0)
        assert(query(true).latest_departure==strict.latest_departure)
        set_field(7)
        local bend={{x=101,y=199},{x=102,y=199},{x=103,y=199}}
        local witness=assert(retreat_leg(nil,bend,0.25,65536,16))
        local profile=witness.contact_profile
        local function near(a,b) return math.abs(a-b)<1e-10 end
        assert(#profile==4 and profile[1].x==100 and profile[1].y==200)
        assert(profile[1].arrival_s==0 and profile[1].contact_s==0)
        local arrivals={math.sqrt(2)/14.1,(math.sqrt(2)+1)/14.1,(math.sqrt(2)+2)/14.1}
        local contacts={0,1/6,0.25}
        for i=1,#bend do
            local point=profile[i+1]
            assert(point.x==bend[i].x and point.y==bend[i].y)
            assert(near(point.arrival_s,arrivals[i]) and near(point.contact_s,contacts[i]))
        end
        assert(near(witness.latest_departure,-arrivals[2]))
        unavailable('no_refuge',retreat_leg(nil,{bend[1]},2,65536,16))
        set_field(4)
        local held=assert(query())
        assert(held.scope=='conditional_melee_contact_with_recovery' and held.recovery_sources==1 and held.assumed_sources==0)
        local assumed_departure
        for kind=1,2 do
            set_field(kind)
            unavailable('unsupported',query())
            unavailable('unsupported',query(false))
            local h=assert(query(true))
            assert(h.scope=='hypothetical_melee_contact' and h.assumed_sources==1 and h.recovery_sources==kind-1)
            assert(h.latest_departure<strict.latest_departure and h.safe==nil)
            if assumed_departure then assert(h.latest_departure<assumed_departure) end
            assumed_departure=h.latest_departure
            assert(h.game_id==8 and h.player_id==77 and h.area==2 and h.capture_frame==24
                and h.map_revision==12 and h.anchor_x==100 and h.anchor_y==200)
        end
        for _,kind in ipairs{3,5,6} do set_field(kind); unavailable('unsupported',query(true)) end
        set_field(2)
        assert(not pcall(query,1) and not pcall(query,'true'))
        for _,args in ipairs{{{},2,65536,16},{path,0/0,65536,16},{path,0,65536,16},
            {path,2,65537,16},{path,2,1.5,16},{path,2,65536,16.1},{path,2,65536,0/0}} do
            assert(not pcall(retreat_leg,nil,args[1],args[2],args[3],args[4],true))
        end
        unavailable('different_leg',retreat_leg(nil,{{x=101,y=201}},2,65536,16,true))
        unavailable('budget',retreat_leg(nil,path,2,0,16,true))
        unavailable('budget',retreat_leg(nil,path,2,1,16,true))
        unavailable('budget',retreat_leg(nil,path,2,65536,0,true))
        set_clock(0,9000)
        unavailable('budget',query(true)) -- time expires after the witness is built
        set_clock(0,0)
        invalidate(2)
        unavailable('stale',query(true)) -- map revision changes at publication
        unavailable('stale',query(true)) -- the capture is stale before solving
    )lua")) {
        std::fprintf(stderr,"%s\n",lua_tostring(L,-1));
        assert(false && "retreat leg contract");
    }
    lua_close(L);
}

struct ContactLegFixtureSource : RetreatLegFixtureSource {
    struct Snapshot {
        ScriptMap::ArrivalSearches field;
        std::vector<ScriptMap::ArrivalSourceDetails> sources;
        ScriptMap::SafeSpotProvenance capture;
        int assumed, recovery;
    };
    static Snapshot*& Handle(lua_State* L) {
        return *static_cast<Snapshot**>(luaL_checkudata(L,1,"contact_leg_fixture"));
    }
    static int New(lua_State* L) {
        auto** handle = static_cast<Snapshot**>(lua_newuserdata(L,sizeof(Snapshot*)));
        *handle = nullptr;
        luaL_getmetatable(L,"contact_leg_fixture");
        lua_setmetatable(L,-2);
        Set(L);
        *handle = new Snapshot{std::move(field),std::move(sources),capture,assumed,recovery};
        return 1;
    }
    static int Close(lua_State* L) {
        auto*& snapshot = Handle(L);
        delete snapshot;
        snapshot = nullptr;
        return 0;
    }
    static ScriptMap::ArrivalRetreatLegView LegField(lua_State* L) {
        const auto* snapshot = Handle(L);
        if (!snapshot) throw Script::Error("contact leg fixture field is closed");
        return {snapshot->field,snapshot->sources,snapshot->capture,snapshot->assumed,snapshot->recovery};
    }
};

void CheckArrivalContactLegs() {
    using Source = ContactLegFixtureSource;
    lua_State* L = luaL_newstate();
    luaL_openlibs(L);
    luaL_newmetatable(L,"contact_leg_fixture");
    lua_pushcfunction(L,Source::Close);
    lua_setfield(L,-2,"__gc");
    lua_newtable(L);
    lua_pushcfunction(L,Source::Close);
    lua_setfield(L,-2,"close");
    lua_pushcfunction(L,(Script::Bind<ScriptMap::QueryArrivalContactLegs<Source,SafeSpotFixtureClock>>));
    lua_setfield(L,-2,"contact_legs");
    lua_setfield(L,-2,"__index");
    lua_pop(L,1);
    lua_register(L,"field",Script::Bind<Source::New>);
    lua_register(L,"set_context",Script::Bind<SafeSpotFixtureState>);
    lua_register(L,"set_clock",Script::Bind<SafeSpotFixtureSetClock>);
    lua_register(L,"invalidate",Script::Bind<SafeSpotFixtureInvalidateOnCheck>);
    if (luaL_dostring(L,R"lua(
        local endpoints={{x=100,y=201},{x=101,y=201},{x=99,y=200}}
        local function context(frame,game,revision,player,area,x)
            set_context(game or 8,revision or 12,player or 77,frame,area or 2,x or 100,200)
        end
        local function unavailable(reason,...)
            local result, actual = ...
            assert(select('#',...)==2 and result==nil and actual==reason,tostring(actual))
        end
        local function near(a,b) return math.abs(a-b)<1e-10 end
        context(24)
        set_clock(0,0)
        local f=field(8)
        local function query(handle,points,x,y,lock,horizon,work,ms)
            return handle:contact_legs(points or endpoints,x or 100.9,y or 200.1,lock or 2,horizon or 3,work or 65536,ms or 16)
        end
        local batch=assert(query(f))
        assert(batch.frame==24 and batch.capture_frame==24 and batch.game_id==8 and batch.player_id==77 and batch.area==2)
        assert(batch.anchor_x==100 and batch.anchor_y==200 and batch.map_revision==12)
        assert(batch.start_x==100.9 and batch.start_y==200.1 and batch.lock_s==2 and batch.horizon_s==3)
        assert(batch.scope=='conditional_melee_contact' and batch.held_contact_s==0 and batch.monster_count==1
            and batch.assumed_sources==0 and batch.recovery_sources==0 and batch.work_used>0)
        local legs=batch.legs
        assert(#legs==3 and legs[1].legal==false and legs[2].legal and legs[3].legal)
        for i=1,#endpoints do assert(legs[i].x==endpoints[i].x and legs[i].y==endpoints[i].y) end
        assert(legs[1].arrival_s==nil and legs[1].exposed_s==nil and legs[1].contact_s==nil)
        local arrival=math.sqrt(0.6^2+1.4^2)/14.1
        assert(near(legs[2].arrival_s,arrival) and near(legs[2].exposed_s,arrival*(9/14-1/6)) and legs[2].contact_s==3)
        assert(not query(f,endpoints,100.5,200.5).legs[2].legal)
        unavailable('budget',query(f,nil,nil,nil,nil,nil,batch.work_used-1))
        unavailable('budget',query(f,nil,nil,nil,nil,nil,0))
        unavailable('budget',query(f,nil,nil,nil,nil,nil,nil,0))
        for _,args in ipairs{{{},100.9,200.1,2,3},{endpoints,101,200.1,2,3},{endpoints,0/0,200.1,2,3},
            {endpoints,100.9,200.1,4,3},{endpoints,100.9,200.1,2,math.huge},{endpoints,100.9,200.1,-1,3}} do
            assert(not pcall(query,f,unpack(args)))
        end
        local too_many={}
        for i=1,33 do too_many[i]=endpoints[2] end
        for _,points in ipairs{too_many,{[2]=endpoints[2]},{endpoints[2],extra=true},
            {endpoints[2],endpoints[2]},{{x=105,y=200}},{{x=102,y=201}},{{x=100,y=200}},
            {{x=101.5,y=200}},{{x='101',y=200}}} do
            assert(not pcall(query,f,points))
        end
        local held=assert(query(field(4)))
        assert(held.scope=='conditional_melee_contact_with_recovery' and held.recovery_sources==1 and held.monster_count==2)
        assert(query(field(7)).held_contact_s==2)
        for _,kind in ipairs{1,5,6} do unavailable('unsupported',query(field(kind))) end
        unavailable('no_sources',query(field(9)))
        for _,args in ipairs{{25},{24,9},{24,8,19},{24,8,12,78},{24,8,12,77,3},{24,8,12,77,2,101}} do
            context(unpack(args))
            unavailable('stale',query(f))
        end
        context(24)
        set_clock(0,9000)
        unavailable('budget',query(f)) -- Deadline crosses during publication checks.
        set_clock(0,0)
        invalidate(2)
        unavailable('stale',query(f)) -- Capture is invalidated during publication.
        f:close(); assert(not pcall(query,f))
        f=nil; collectgarbage('collect')
        assert(near(legs[2].exposed_s,arrival*(9/14-1/6)) and batch.map_revision==12)
    )lua")) {
        std::fprintf(stderr,"%s\n",lua_tostring(L,-1));
        assert(false && "arrival contact legs contract");
    }
    lua_close(L);
}

void CheckLevelExitCapture() {
    using namespace ScriptMap;
    using namespace Game;
    Level current{}, low{}, middle{}, warp{}, high{};
    current.id = 2;
    low.id = 3;
    middle.id = 6;
    warp.id = 8;
    high.id = 11;
    Room1 active{};
    Room2 first{}, second{}, lowRoom{}, middleRoom{}, warpRoom{}, highRoom{};
    first.level = second.level = &current;
    first.room1 = second.room1 = &active;
    first.tileX = 4;
    first.tileY = -5;
    lowRoom.level = &low;
    middleRoom.level = &middle;
    warpRoom.level = &warp;
    highRoom.level = &high;
    Room2* neighbours[] = {&highRoom,&middleRoom,&warpRoom,&lowRoom,&middleRoom,&second};
    first.nearRooms = neighbours;
    first.nearCount = 6;

    int32_t warpId = 17;
    RoomTile toWarp{&warpRoom,nullptr,FALSE,nullptr,&warpId};
    RoomTile toHigh{&highRoom,&toWarp,TRUE,nullptr,&warpId};
    first.tiles = &toHigh;
    second.tiles = &toWarp;
    PresetUnit firstWarp{0,17,1,nullptr,nullptr,UnitType::Warp,2};
    PresetUnit object{0,17,99,nullptr,nullptr,UnitType::Object,99};
    PresetUnit secondWarp{0,17,3,nullptr,nullptr,UnitType::Warp,4};
    firstWarp.next = &object;
    first.presets = &firstWarp;
    second.presets = &secondWarp;

    LevelExitCapture capture(current.id);
    capture.AddRoom(first);
    capture.AddRoom(second);
    const auto exits = std::move(capture).Finish();
    assert(exits.complete && exits.rows.size()==5);
    firstWarp.localX = 99;
    high.id = 99;
    const auto check = [&](int i, int level, int x, int y, bool isWarp) {
        const auto& row = exits.rows[i];
        assert(row.level==level && row.x==x && row.y==y && row.warp==isWarp);
    };
    check(0,11,21,-23,true);
    check(1,8,21,-23,true);
    check(2,8,3,4,true);
    check(3,3,0,0,false);
    check(4,6,0,0,false);

    toHigh.destination = nullptr; // Matching but unresolved tile, followed by a valid warp.
    secondWarp.classId = 18; // No tile for this preset.
    for (auto* room : {&first,&second}) {
        LevelExitCapture partial(current.id);
        partial.AddRoom(*room);
        const auto view = std::move(partial).Finish();
        assert(!view.complete && view.rows.size()==(room==&first ? 4u : 0u));
    }
    Room2 empty{};
    empty.room1 = &active;
    LevelExitCapture noExits(current.id);
    noExits.AddRoom(empty);
    const auto view = std::move(noExits).Finish();
    assert(view.complete && view.rows.empty());
}

void CheckMapCache() {
    using namespace ScriptMap;
    MapCache cache;
    uint64_t revision = 0;
    int firstAct = 0, nextAct = 0;
    cache.SetContext(revision,&firstAct,1);
    const auto publish = [&](int id, std::optional<ExitSnapshot> exits = std::nullopt) -> LevelInfo& {
        auto info = std::make_unique<LevelInfo>();
        info->id = id;
        info->raw.Reset(0,0,2,2);
        return cache.PublishLevel(std::move(info),std::move(exits));
    };
    const auto& level = publish(2,ExitSnapshot{{{8,7,9,true},{3,0,0,false},{8,4,5,true}}});
    const auto& empty = cache.PublishExits(3,{});
    publish(4,ExitSnapshot{{{2,0,0,false}},false});
    const auto& partial = cache.PublishExits(5,ExitSnapshot{{{2,0,0,false}},false});
    assert(cache.levels.size()==2 && empty.complete && empty.rows.empty());
    const auto* exits = cache.CachedExits(2);
    assert(exits && exits->complete && &exits->rows==&cache.Exits(level.id) && exits->rows.size()==3);
    assert(!cache.CachedExits(4)->complete && cache.Exits(4).size()==1);
    publish(5); // A later raw capture preserves the first incomplete view for this epoch.
    assert(cache.CachedExits(5)==&partial && !partial.complete && cache.Exits(5).size()==1);
    cache.PublishExits(6,ExitSnapshot{{},false}); // No later raw capture.

    const auto oldGrid = std::make_shared<const Pathing::Grid>(level.raw);
    cache.grid = std::make_shared<const GridSnapshot>(GridSnapshot{oldGrid,{2},revision,false});
    cache.tight = std::make_shared<const GridSnapshot>(GridSnapshot{oldGrid,{2},revision,true});
    const auto oldRoute = cache.grid;
    const LevelPathAnchor anchor{1,revision,20,2,{0,0}};
    assert(!cache.BeginGridMerge({4},false,revision) && cache.PendingGridBytes());

    lua_State* L = luaL_newstate();
    luaL_openlibs(L);
    lua_pushlightuserdata(L,&cache);
    lua_pushlightuserdata(L,&revision);
    lua_pushcclosure(L,Script::Bind<MapInvalidationFixtureBinding>,2);
    lua_setglobal(L,"invalidate");
    assert(!luaL_dostring(L,R"lua(
        for _, invalid in ipairs{false, 2, {}, 'topology', 'collision\0extra'} do
            assert(not pcall(invalidate,invalid))
        end
    )lua"));
    assert(revision==anchor.revision && cache.grid && cache.tight && cache.levels.size()==3 && cache.PendingGridBytes());
    assert(!luaL_dostring(L,"assert(select('#',invalidate('collision')) == 0)"));
    assert(revision==anchor.revision+1 && cache.gameId==1 && cache.act==&firstAct);
    assert(cache.levels.empty() && !cache.grid && !cache.tight && !cache.PendingGridBytes());
    assert(!cache.CachedExits(4) && !cache.CachedExits(5) && !cache.CachedExits(6));
    assert(cache.CachedExits(2)==exits && cache.CachedExits(3)==&empty);
    assert(exits->rows[0].warp && exits->rows[0].level==8 && exits->rows[0].x==7 && exits->rows[0].y==9);
    assert(!exits->rows[1].warp && exits->rows[1].level==3 && exits->rows[2].x==4 && exits->rows[2].y==5);
    assert(oldRoute->revision==anchor.revision && oldRoute->grid->blocked.size()==4);
    auto current = anchor;
    current.revision = revision;
    bool stale = false;
    assert(!CheckLevelPathAnchor(anchor,current,stale) && stale);
    publish(2);
    publish(3);
    assert(&cache.Exits(2)==&exits->rows && &cache.Exits(3)==&empty.rows);
    assert(cache.PublishExits(5,{}).complete);
    cache.SetContext(revision,&firstAct,1);
    assert(revision==current.revision && cache.CachedExits(2)==exits);

    assert(!cache.BeginGridMerge({2},false,revision) && cache.PendingGridBytes());
    assert(!luaL_dostring(L,"invalidate()"));
    assert(revision==current.revision+1 && cache.levels.empty() && cache.exitSnapshots.empty() && !cache.PendingGridBytes());
    publish(2,ExitSnapshot{{{8,0,0,false}}});
    assert(!cache.BeginGridMerge({2},false,revision) && cache.PendingGridBytes());
    cache.SetContext(revision,&firstAct,2);
    assert(revision==current.revision+2 && cache.levels.empty() && cache.exitSnapshots.empty() && !cache.PendingGridBytes());
    publish(2,ExitSnapshot{});
    assert(!cache.BeginGridMerge({2},false,revision) && cache.PendingGridBytes());
    cache.SetContext(revision,&nextAct,2);
    assert(revision==current.revision+3 && cache.levels.empty() && cache.exitSnapshots.empty() && !cache.PendingGridBytes());
    lua_close(L);
}

void CheckPendingGridMerge() {
    using namespace ScriptMap;
    using namespace Pathing;
    MapCache cache;
    uint64_t revision = 1;
    const auto publish = [&](int id, int x, int width, int height) -> Grid& {
        auto info = std::make_unique<LevelInfo>();
        info->id = id;
        info->raw.Reset(x,0,width,height);
        std::fill(info->raw.blocked.begin(),info->raw.blocked.end(),uint8_t(0));
        std::fill(info->raw.level.begin(),info->raw.level.end(),uint16_t(id));
        return cache.PublishLevel(std::move(info)).raw;
    };
    auto& left = publish(2,0,320,500);
    auto& right = publish(3,260,240,500);
    publish(4,0,14,14);
    left.blocked[left.Index(250,241)] = 1;
    right.blocked[right.Index(266,260)] = 1;
    right.level[right.Index(263,250)] = 0;
    const std::vector<int> ids{2,3};
    const std::vector<const Grid*> sources{&left,&right};
    size_t freshWork = 0;
    for (size_t budget : {1024,3072,1024}) {
        GridMerge abandoned(sources,1);
        freshWork += abandoned.Step(sources,budget);
        assert(!abandoned.Done());
    }
    GridMerge fresh(sources,1);
    freshWork += fresh.Step(sources,65536);
    const Grid expected = std::move(fresh).Result();

    size_t reusedWork = 0;
    const auto advance = [&](const std::vector<int>& key, bool exact, size_t budget) {
        return cache.AdvanceGridMerge(key,exact,revision,[&](auto& merge, const auto& grids) {
            reusedWork += AdvanceLevelPathMerge(merge,grids,budget,{});
        });
    };
    LevelPathAnchor current{1,revision,20,2,{246,250}};
    LevelPathFrameGate gate;
    uint32_t frame = 1;
    for (size_t budget : {1024,3072,1024}) {
        // Each replacement has a new anchor; the old receipt is sticky stale.
        const LevelPathAnchor old = current;
        assert(!cache.BeginGridMerge(ids,false,current.revision));
        assert(gate.Take(current.gameId,frame++,budget));
        assert(!advance(ids,false,budget) && !cache.CachedGrid(ids,false,revision));
        const auto bytes = cache.PendingGridBytes();
        assert(bytes >= 3*expected.blocked.size());
        assert(cache.CompleteGrid({4},false,revision) && cache.PendingGridBytes()==bytes);
        ++current.start.x;
        bool stale = false;
        assert(!CheckLevelPathAnchor(old,current,stale) && stale && !CheckLevelPathAnchor(old,old,stale));
    }
    assert(!cache.BeginGridMerge(ids,false,current.revision));
    assert(gate.Take(current.gameId,frame,1024) && !gate.Take(current.gameId,frame,1024));
    const auto result = advance(ids,false,1024);
    assert(result && cache.CachedGrid(ids,false,revision)==result && !cache.PendingGridBytes());
    assert(result->revision==revision && result->levels==ids && !result->exact);
    assert(result->grid->originX==expected.originX && result->grid->originY==expected.originY &&
        result->grid->width==expected.width && result->grid->height==expected.height &&
        result->grid->blocked==expected.blocked && result->grid->level==expected.level);
    for (const RouteGoal goal : {RouteGoal{{270,250},std::nullopt},RouteGoal{{270,250},3}}) {
        LevelRoute resumed(result->grid,current.start,goal,{}),
            clean(std::make_shared<const Grid>(expected),current.start,goal,{});
        for (auto* route : {&resumed,&clean}) {
            while (route->State()==LevelRouteStatus::Running && route->NextPhase()!=LevelRoutePhase::PrepareExact)
                route->Advance(1024);
            assert(route->State()==LevelRouteStatus::Found);
        }
        assert(resumed.Cells()==clean.Cells());
    }
    assert(reusedWork==5978 && freshWork==11098);
    std::printf("replacement grid merge work: cold=%zu retained=%zu\n",freshWork,reusedWork);

    cache.InvalidateMergedGrids(revision);
    const std::vector<int> small{4};
    assert(!advance(small,false,1));
    assert(!advance(small,true,1) && !cache.CachedGrid(small,false,revision)); // Representation switch.
    const size_t before = reusedWork;
    const auto padded = advance(small,false,6);
    assert(padded && reusedWork-before==6); // Padded progress was evicted.
    assert(!advance(small,true,1));
    assert(cache.BeginGridMerge(small,false,revision)==padded && cache.PendingGridBytes());
    const auto exactBefore = reusedWork;
    assert(advance(small,true,1) && reusedWork-exactBefore==1); // Warm padded lookup preserves the unfinished exact union.
    assert(!advance(ids,false,1));
    assert(cache.BeginGridMerge(small,false,revision) && !cache.PendingGridBytes()); // Warm level-key switch.
    assert(!advance(ids,true,1));
    assert(cache.CompleteGrid(ids,true,revision) && !cache.PendingGridBytes()); // Matching sync publish.
    assert(!advance(ids,false,1));
    cache.InvalidateMergedGrids(revision);
    assert(!cache.PendingGridBytes() && !cache.CachedGrid(ids,false,revision));
    assert(!advance(small,false,1));
    try {
        cache.AdvanceGridMerge(small,false,revision,[](auto& merge, const auto& grids) {
            merge.Step(grids,6);
            assert(merge.Done());
            throw std::runtime_error("merge failed before publication");
        });
        assert(false && "merge failure must propagate");
    } catch (const std::runtime_error&) {}
    assert(!cache.PendingGridBytes() && !cache.CachedGrid(small,false,revision));
    assert(!advance(small,false,1));
    try {
        cache.BeginGridMerge({5},false,revision);
        assert(false && "missing raw level must propagate");
    } catch (const std::out_of_range&) {}
    assert(!cache.PendingGridBytes());
}

void CheckLevelRoutePhases() {
    using namespace ScriptMap;
    using namespace Pathing;
    using Phase = LevelRoutePhase;
    using Status = LevelRouteStatus;
    const Point start{2,6}, hint{20,6};
    const RouteGoal levelGoal{hint,2}, pointGoal{hint,std::nullopt};
    const auto makeGrid = [] {
        Grid grid;
        grid.Reset(0,0,24,90);
        std::fill(grid.blocked.begin(),grid.blocked.end(),uint8_t(0));
        std::fill(grid.level.begin(),grid.level.end(),uint16_t(1));
        for (int y=3; y<10; ++y) for (int x=17; x<24; ++x) grid.level[grid.Index(x,y)] = 2;
        return grid;
    };
    const auto finish = [](LevelRoute& route, const std::shared_ptr<const Grid>& exact, bool allow, size_t chunk) {
        std::vector<Phase> phases;
        while (route.State() == Status::Running) {
            const auto phase = route.NextPhase();
            if (phases.empty() || phases.back() != phase) phases.push_back(phase);
            if (phase == Phase::PrepareExact) {
                assert(exact);
                route.PrepareExact(exact,allow);
            } else {
                assert(route.Advance(0) == 0 && route.NextPhase() == phase);
                const size_t used = route.Advance(chunk);
                assert(used <= chunk);
                if (phase == Phase::PrepareAvoid || phase == Phase::PrepareOpened) assert(used == 0);
                if (route.State() == Status::Running) {
                    bool withheld = false;
                    try { route.Cells(); } catch (const std::logic_error&) { withheld = true; }
                    assert(withheld);
                }
            }
        }
        return phases;
    };

    const auto open = std::make_shared<const Grid>(makeGrid());
    const std::vector<Zone> avoid{{12.5,6.5,2}};
    const auto goal = [](const Grid& grid) {
        return [tiles=&grid](int x, int y) { return InsideLevel(*tiles,2,x,y); };
    };
    const auto direct = FindPath(*open,start,goal(*open),hint);
    Grid around = *open;
    assert(BlockZones(around,avoid,start,&direct.back()) == 1);
    const auto acceptable = FindPath(around,start,goal(*open),hint);
    assert(!acceptable.empty() && acceptable != direct && WorthDetour(acceptable.size(),direct.size()));
    assert(WorthDetour(98,19) && !WorthDetour(99,19));
    // An unavoidable first zone must not erase a useful detour around the next pack.
    const std::vector<Zone> crossing{{2.5,6.5,2}, {12.5,6.5,2}, {20.5,6.5,2}};
    Grid cost = *open;
    assert(BlockZones(cost,crossing,start,&hint,false) == 3);
    const auto weighted = FindPathSqueezing(*open,cost,start,goal(*open),hint,8);
    assert(weighted != direct && !weighted.empty());
    for (size_t chunk : {size_t(1),size_t(7),size_t(4096)}) {
        LevelRoute partial(open,start,levelGoal,crossing,RouteExpansions,DetourExpansions,{},8);
        finish(partial,{},false,chunk);
        assert(!partial.Detour() && partial.Cells()==weighted && &partial.ResultGrid()==open.get());
        assert(partial.SqueezeMargin() && partial.SqueezeMargin()->blocked==cost.blocked);
        LevelRoute safe(open,start,pointGoal,avoid,RouteExpansions,DetourExpansions,{},8);
        finish(safe,{},false,chunk);
        assert(safe.Detour() && safe.Cells().back()==hint);
        LevelRoute sparse(open,start,levelGoal,{{12.5,6.5,1,0.1}},RouteExpansions,DetourExpansions,{},8);
        finish(sparse,{},false,chunk);
        assert(!sparse.Detour() && sparse.Cells() == direct);
        LevelRoute dense(open,start,levelGoal,{{12.5,6.5,1,4}},RouteExpansions,DetourExpansions,{},8);
        finish(dense,{},false,chunk);
        assert(dense.Detour() && dense.Cells() != direct);
        LevelRoute detour(open,start,levelGoal,avoid);
        assert(finish(detour,{},false,chunk) == std::vector<Phase>({Phase::Direct,Phase::PrepareAvoid,Phase::Avoid}));
        assert(detour.State() == Status::Found && detour.Detour() && detour.Cells() == acceptable);
        assert(detour.ResultGrid().blocked == around.blocked && open->Passable(12,6));
    }
    LevelRoute cappedDetour(open,start,levelGoal,avoid,2000000,1);
    finish(cappedDetour,{},false,1);
    assert(cappedDetour.State() == Status::Found && !cappedDetour.Detour() && cappedDetour.Cells() == direct);
    LevelRoute exempt(open,start,levelGoal,{{2.5,6.5,3},{20.5,6.5,3}});
    assert(finish(exempt,{},false,1) == std::vector<Phase>({Phase::Direct,Phase::PrepareAvoid}));
    assert(!exempt.Detour() && exempt.Cells() == direct);

    Grid twoGaps = *open;
    for (int y=0; y<90; ++y) if (y != 6 && y != 82) twoGaps.blocked[twoGaps.Index(12,y)] = 1;
    const auto farGrid = std::make_shared<const Grid>(twoGaps);
    const auto shortRoute = FindPath(twoGaps,start,goal(twoGaps),hint);
    Grid farDetour = twoGaps;
    assert(BlockZones(farDetour,avoid,start,&shortRoute.back()) == 1);
    const auto longRoute = FindPath(farDetour,start,goal(twoGaps),hint);
    assert(!longRoute.empty() && !WorthDetour(longRoute.size(),shortRoute.size()));
    for (const auto& target : {levelGoal,pointGoal}) {
        LevelRoute rejected(farGrid,start,target,avoid);
        finish(rejected,{},false,7);
        assert(rejected.State() == Status::Found && !rejected.Detour() && rejected.Cells() == shortRoute);
    }

    Grid blocked = *open;
    blocked.blocked[blocked.Index(start.x,start.y)] = 1;
    const auto blockedGrid = std::make_shared<const Grid>(blocked);
    for (const auto& target : {levelGoal,pointGoal}) {
        LevelRoute opened(blockedGrid,start,target,avoid);
        assert(finish(opened,{},false,1) == std::vector<Phase>({Phase::PrepareOpened,Phase::Opened}));
        assert(opened.State() == Status::Found && !opened.Detour() && opened.Cells() == direct);
        assert(opened.ResultGrid().blocked == open->blocked && !blockedGrid->Passable(start.x,start.y));
    }

    twoGaps.blocked[twoGaps.Index(12,82)] = 1;
    auto exact = std::make_shared<const Grid>(twoGaps);
    Grid padded = twoGaps;
    padded.Inflate(1);
    auto paddedGrid = std::make_shared<const Grid>(padded);
    LevelRoute squeeze(paddedGrid,start,levelGoal);
    assert(finish(squeeze,exact,false,1) == std::vector<Phase>({Phase::Direct,Phase::PrepareExact,Phase::Exact}));
    assert(squeeze.State() == Status::Found && squeeze.SqueezeMargin() == paddedGrid.get() && !squeeze.Detour());
    assert(squeeze.Cells() == FindPathSqueezing(*exact,*paddedGrid,start,goal(*exact),hint));

    twoGaps.blocked[twoGaps.Index(start.x,start.y)] = 1;
    auto exactBlocked = std::make_shared<const Grid>(twoGaps);
    for (const auto& target : {levelGoal,pointGoal}) {
        LevelRoute checked(paddedGrid,start,target);
        finish(checked,exactBlocked,true,1);
        assert(checked.State() == Status::Found && checked.ResultGrid().Passable(start.x,start.y));
        assert(!exactBlocked->Passable(start.x,start.y) && checked.SqueezeMargin() == paddedGrid.get());
        LevelRoute illegal(paddedGrid,start,target);
        finish(illegal,exactBlocked,false,1);
        assert(illegal.State() == Status::BlockedStart && illegal.BlockedStart());
    }
    Grid surrounded = *exactBlocked;
    for (Point side : {Point{1,6},Point{3,6},Point{2,5},Point{2,7}})
        surrounded.blocked[surrounded.Index(side.x,side.y)] = 1;
    LevelRoute enclosed(paddedGrid,start,levelGoal);
    finish(enclosed,std::make_shared<const Grid>(std::move(surrounded)),true,1);
    assert(enclosed.State() == Status::BlockedStart);

    twoGaps.blocked[twoGaps.Index(12,6)] = 1;
    auto closed = std::make_shared<const Grid>(twoGaps);
    LevelRoute exhausted(paddedGrid,start,levelGoal);
    finish(exhausted,closed,true,7);
    assert(exhausted.State() == Status::Exhausted && !exhausted.BlockedStart());
    LevelRoute capped(paddedGrid,start,levelGoal,{},1);
    assert(capped.Advance(1) <= 1 && capped.State() == Status::Running);
    finish(capped,exact,false,1);
    assert(capped.State() == Status::Limit);

    // The first populated ring wins. Radius 6 includes this endpoint; radius
    // 7 does not. Avoid exempts the snapped cell, even outside the original zone.
    const Point edge{0,6};
    LevelRoute snapped(open,start,{{-6,6},std::nullopt},{{0.5,6.5,1}});
    assert(finish(snapped,{},false,1) == std::vector<Phase>({Phase::Direct,Phase::PrepareAvoid}));
    assert(!snapped.Detour() && snapped.Cells() == FindPath(*open,start,edge));
    LevelRoute tooFar(open,start,{{-7,6},std::nullopt});
    assert(finish(tooFar,open,false,1) == std::vector<Phase>({Phase::PrepareExact}));
    assert(tooFar.State()==Status::Exhausted && tooFar.UnwalkableTarget() && !tooFar.BlockedStart());

    // Padded A* snaps a block inflated around the goal. Exact retry through
    // the single-cell gate must snap again on raw collision.
    Grid tightPoint = *exact;
    tightPoint.blocked[tightPoint.Index(hint.x,hint.y)] = 1;
    Grid paddedPoint = tightPoint;
    paddedPoint.Inflate(1);
    const auto paddedPointGrid = std::make_shared<const Grid>(std::move(paddedPoint));
    const auto tightPointGrid = std::make_shared<const Grid>(std::move(tightPoint));
    const Point exactGoal{20,5};
    for (size_t chunk : {size_t(1),size_t(256)}) {
        LevelRoute rawSnap(paddedPointGrid,start,pointGoal);
        assert(finish(rawSnap,tightPointGrid,false,chunk) == std::vector<Phase>({Phase::Direct,Phase::PrepareExact,Phase::Exact}));
        assert(rawSnap.Cells() == FindPathSqueezing(*tightPointGrid,*paddedPointGrid,start,
            [exactGoal](int x, int y) { return Point{x,y} == exactGoal; },exactGoal));
        assert(rawSnap.Cells().back()==exactGoal && !rawSnap.Detour());
    }

    // Opening the padded start makes it eligible as the point goal.
    LevelRoute openedGoal(blockedGrid,start,{start,std::nullopt});
    finish(openedGoal,{},false,1);
    assert(openedGoal.Cells() == std::vector<Point>{start});
}

void CheckRetainedGoalRoute() {
    using namespace ScriptMap;
    using namespace Pathing;
    using Phase = LevelRoutePhase;
    using Status = LevelRouteStatus;
    Grid open;
    open.Reset(100,200,16,7);
    std::fill(open.blocked.begin(),open.blocked.end(),uint8_t(0));
    const auto makeSnapshot = [](const Grid& tiles, std::vector<int> ids, uint64_t revision) {
        return std::make_shared<const GridSnapshot>(GridSnapshot{
            std::make_shared<const Grid>(tiles),std::move(ids),revision,false});
    };
    uint64_t revision = 19;
    const LevelPathAnchor original{8,revision,77,2,{101,203}};
    const RouteGoal target{{121,203},std::nullopt}; // snapped six cells left
    const Point snapped{115,203};
    MapCache cache;
    auto padded = makeSnapshot(open,{2,4},revision);
    const std::weak_ptr<const GridSnapshot> retained = padded;
    cache.grid = padded;
    bool reused = true;
    {
        auto search = cache.BorrowGoalSearch(original,padded,target.hint,reused);
        assert(search && !reused);
        assert(cache.GoalSearchBytes() >= open.blocked.size()*sizeof(int32_t)*2);
        LevelRoute first(padded->grid,original.start,target,{},RouteExpansions,DetourExpansions,std::move(search));
        assert(first.NextPhase() == Phase::Reverse && first.Advance(1) == 1);
        assert(first.State() == Status::Running && first.Advance(1) == 1);
        auto moved = original;
        ++moved.start.x;
        bool stale = false;
        assert(!CheckLevelPathAnchor(original,moved,stale));
        bool held = false;
        try { cache.BorrowGoalSearch(moved,padded,target.hint,reused); }
        catch (const std::logic_error&) { held = true; }
        assert(held); // cannot retarget while a job can still borrow the old result
    }
    const auto other = makeSnapshot(open,{9},revision);
    cache.grid = other;
    assert(cache.BeginGridMerge({9},false,revision) == other); // ordinary route between opt-in jobs
    padded.reset();
    auto moved = original;
    ++moved.start.x;
    padded = cache.PinnedGoalGrid(moved,{2,4},target.hint);
    assert(padded && padded == retained.lock() && cache.grid == other);
    {
        auto search = cache.BorrowGoalSearch(moved,padded,target.hint,reused);
        assert(search && reused && search->WorkDone() == 2);
        const auto* solver = search.get();
        LevelRoute next(padded->grid,moved.start,target,{},RouteExpansions,DetourExpansions,std::move(search));
        while (next.State() == Status::Running) assert(next.AdvanceWithin(1,{}) == 1);
        assert(next.State() == Status::Found && !next.Detour());
        assert(&next.Cells() == &solver->Result()); // the route borrows the only raw path
        assert(next.Cells() == FindPath(open,moved.start,snapped));
        std::vector<Point> points(next.Cells().size());
        const auto frozen = FreezeLevelRoute(next.ResultGrid(),next.Cells(),15,points.data(),points.size());
        assert(frozen.first == moved.start && frozen.last == snapped);
        padded.reset();
        cache.InvalidateMergedGrids(revision);
        assert(revision != moved.revision && !cache.GoalGrid() && !cache.GoalSearchBytes() && !retained.expired());
    }
    assert(retained.expired()); // the active alias kept the padded snapshot through invalidation

    auto current = original;
    current.revision = revision;
    padded = makeSnapshot(open,{2,4},revision);
    for (int change = 0; change < 5; ++change) {
        assert(cache.BorrowGoalSearch(current,padded,target.hint,reused) && !reused);
        auto key = current;
        auto ids = padded->levels;
        auto requested = target.hint;
        if (change == 0) ++key.gameId;
        if (change == 1) ++key.playerId;
        if (change == 2) ++key.area;
        if (change == 3) ids.pop_back();
        if (change == 4) --requested.x; // even a different request snapping to the same cell
        assert(!cache.PinnedGoalGrid(key,ids,requested) && !cache.GoalGrid());
    }
    assert(cache.BorrowGoalSearch(current,padded,target.hint,reused));
    cache.CheckGoalContext(current.gameId,current.playerId,current.area+1);
    assert(!cache.GoalGrid());
    assert(!cache.BorrowGoalSearch(current,padded,{122,203},reused) && !cache.GoalGrid());

    Grid split = open;
    for (int y = 200; y < 207; ++y) split.blocked[split.Index(108,y)] = 1;
    const auto divided = makeSnapshot(split,{2,4},revision);
    auto blocked = current;
    blocked.start.x = 108;
    assert(!cache.BorrowGoalSearch(blocked,divided,target.hint,reused));
    LevelRoute opened(divided->grid,blocked.start,target);
    assert(opened.NextPhase() == Phase::PrepareOpened);
    {
        auto search = cache.BorrowGoalSearch(current,divided,target.hint,reused);
        assert(search && !reused);
        LevelRoute route(divided->grid,current.start,target,{},RouteExpansions,DetourExpansions,std::move(search));
        while (route.NextPhase() == Phase::Reverse) assert(route.AdvanceWithin(256,{}) <= 256);
        assert(route.State() == Status::Running && route.NextPhase() == Phase::PrepareExact);
        route.PrepareExact(padded->grid,false);
        while (route.State() == Status::Running) route.AdvanceWithin(256,{});
        assert(route.State() == Status::Found && route.SqueezeMargin() == divided->grid.get());
        assert(route.Cells().front() == current.start && route.Cells().back() == snapped);
    }
    cache.DropGoalSearch();
    {
        auto search = cache.BorrowGoalSearch(current,padded,target.hint,reused,1);
        LevelRoute route(padded->grid,current.start,target,{},RouteExpansions,DetourExpansions,std::move(search));
        assert(route.AdvanceWithin(1024,{}) == 2 && route.NextPhase() == Phase::PrepareDirect);
        assert(route.State() == Status::Running);
        assert(route.AdvanceWithin(1024,{}) == 0 && route.NextPhase() == Phase::Direct);
        while (route.State() == Status::Running) route.AdvanceWithin(256,{});
        assert(route.State() == Status::Found && route.Cells() == FindPath(open,current.start,snapped));
    }
    assert(!cache.BorrowGoalSearch(current,padded,target.hint,reused) && !reused); // sticky reverse cap
    assert(cache.PinnedGoalGrid(current,{2,4},target.hint) == padded);
    cache.DropGoalSearch();
    auto limited = cache.BorrowGoalSearch(current,padded,target.hint,reused,1);
    LevelRoute legacyCapped(padded->grid,current.start,target,{},1,DetourExpansions,std::move(limited));
    while (legacyCapped.NextPhase() != Phase::PrepareExact) legacyCapped.Advance(256);
    legacyCapped.PrepareExact(padded->grid,false);
    while (legacyCapped.State() == Status::Running) legacyCapped.Advance(256);
    assert(legacyCapped.State() == Status::Limit);
    cache.SetContext(revision,&cache,9);
    assert(!cache.GoalGrid());
}

void CheckTimedLevelRouteWork() {
    using namespace ScriptMap;
    using namespace Pathing;
    using Clock = ProjectionFixtureClock;
    using Allowance = WorkDeadline::WallBudget<Clock>;
    using Phase = LevelRoutePhase;
    using Status = LevelRouteStatus;

    LevelPathFrameGate gate;
    const Allowance zero{Clock::now(),0}, expired{Clock::now(),0.0005}, available{Clock::now(),16};
    assert(!gate.Take(1,1,1024,zero.Native()) && !gate.Take(1,1,1024,expired.Native()));
    assert(!gate.Take(1,1,0,available.Native()) && gate.Take(1,1,1024,available.Native()));
    assert(!gate.Take(1,1,1024,available.Native()));
    const LevelPathAnchor anchor{1,7,10,2,{6,20}};
    {
        // A moving search may finish only on an actual, bounded prefix cell.
        // A lateral displacement in the same window still requires a new path.
        const std::vector<Pathing::Point> cells{{6,20},{7,20},{8,21},{9,21},{10,21}};
        auto moving=anchor;
        moving.start=cells[2];
        bool invalid=false;
        assert(CheckLevelPathAnchor(anchor,moving,invalid,2));
        assert(LevelPathSuffix(cells,moving.start,2)==2);
        assert(!LevelPathSuffix(cells,moving.start,1));
        assert(!LevelPathSuffix(cells,{7,21},2));
        assert(!LevelPathSuffix({},moving.start,2));
        assert(!LevelPathSuffix(cells,moving.start,-1));
        assert(!LevelPathSuffix(cells,moving.start,MaxFollowSteps+1));
        assert(LevelPathSuffix(cells,anchor.start,0)==0);
        assert(LevelPathSuffix(cells,cells.back(),4)==4);
        Pathing::Grid grid;
        grid.originX=5; grid.originY=19; grid.width=7; grid.height=4;
        grid.blocked.resize(28);
        Pathing::Point points[5];
        const auto suffix=FreezeLevelRoute(grid,cells,15,points,5,nullptr,2);
        assert(suffix.length==3 && suffix.count==2 && suffix.distance==2);
        assert(suffix.first==moving.start && suffix.last==cells.back());
        const auto arrived=FreezeLevelRoute(grid,cells,15,points,5,nullptr,4);
        assert(arrived.length==1 && arrived.count==1 && arrived.distance==0);
        assert(arrived.first==cells.back() && arrived.last==cells.back());
        // On the next bend the original route used a point we already passed.
        // The new first segment must still respect both collision and margins.
        const std::vector<Pathing::Point> elbow{{6,20},{7,20},{8,20},{9,20},{9,21},{9,22}};
        auto wall=grid;
        wall.blocked[grid.Index(8,21)]=1;
        assert(!Pathing::LineClear(wall,elbow[1],elbow.back()));
        const auto bend=FreezeLevelRoute(wall,elbow,15,points,5,nullptr,1);
        assert(bend.first==elbow[1] && bend.last==elbow.back() && bend.count>2);
        for (int i=1;i<bend.count;++i) assert(Pathing::LineClear(wall,points[i-1],points[i]));
        const auto margin=FreezeLevelRoute(grid,elbow,15,points,5,&wall,1);
        assert(margin.first==elbow[1] && margin.last==elbow.back() && margin.count>2);
        for (int change=0;change<6;++change) {
            auto other=moving;
            switch (change) {
            case 0: ++other.area; break;
            case 1: ++other.revision; break;
            case 2: ++other.playerId; break;
            case 3: ++other.gameId; break;
            case 4: other.start.x-=5; break;
            case 5: other.start.y+=2; break;
            }
            invalid=false;
            assert(!CheckLevelPathAnchor(anchor,other,invalid,2));
            assert(invalid && !CheckLevelPathAnchor(anchor,anchor,invalid,2));
        }
    }
    auto changed = anchor;
    ++changed.revision;
    bool stale = false;
    const auto admit = [&](const LevelPathAnchor& current, WorkDeadline::Token deadline) {
        return CheckLevelPathAnchor(anchor,current,stale) && gate.Take(1,2,1024,deadline);
    };
    assert(!admit(changed,zero.Native()) && stale && !admit(anchor,available.Native()));
    assert(gate.Take(1,2,1024,available.Native()));

    Grid left, right;
    left.Reset(0,0,320,64);
    right.Reset(288,0,64,64);
    std::fill(left.level.begin(),left.level.end(),uint16_t(1));
    std::fill(right.level.begin(),right.level.end(),uint16_t(2));
    std::fill(left.blocked.begin(),left.blocked.end(),uint8_t(0));
    std::fill(right.blocked.begin(),right.blocked.end(),uint8_t(0));
    left.blocked[left.Index(10,10)] = 1;
    const std::vector<const Grid*> grids{&left,&right};
    for (int padding : {0,1}) {
        GridMerge plain(grids,padding), timed(grids,padding);
        const auto expected = AdvanceLevelPathMerge(plain,grids,1024,{});
        assert(plain.Done());
        const Allowance slice{Clock::now(),0.0025};
        assert(gate.Take(1,3+padding,1024,slice.Native()));
        size_t used = AdvanceLevelPathMerge(timed,grids,1024,slice.Native());
        assert(used == 16 && !timed.Done());
        while (!timed.Done()) {
            const Allowance next{Clock::now(),0.0025};
            const size_t charge = AdvanceLevelPathMerge(timed,grids,5,next.Native());
            assert(charge > 0 && charge <= 5);
            used += charge;
        }
        assert(used == expected);
        Grid old = std::move(plain).Result(), current = std::move(timed).Result();
        assert(old.originX == current.originX && old.originY == current.originY &&
            old.width == current.width && old.height == current.height &&
            old.blocked == current.blocked && old.level == current.level);
    }

    GridMerge merge(grids,1);
    AdvanceLevelPathMerge(merge,grids,1024,{});
    const auto snapshot = std::make_shared<const Grid>(std::move(merge).Result());
    {
        const RouteGoal goal{{338,20},std::nullopt};
        MapCache cache;
        auto padded = std::make_shared<const GridSnapshot>(GridSnapshot{snapshot,{1,2},anchor.revision,false});
        bool reused = false;
        auto search = cache.BorrowGoalSearch(anchor,padded,goal.hint,reused);
        assert(search && !reused);
        LevelRoute reverse(snapshot,anchor.start,goal,{},RouteExpansions,DetourExpansions,std::move(search));
        const Allowance slice{Clock::now(),0.0025};
        assert(gate.Take(3,1,1024,slice.Native()));
        assert(reverse.AdvanceWithin(1024,slice.Native()) == 512 && reverse.NextPhase() == Phase::Reverse);
        assert(reverse.State() == Status::Running && !gate.Take(3,1,1024));
        while (reverse.State() == Status::Running) reverse.AdvanceWithin(256,{});
        assert(reverse.State() == Status::Found && reverse.Cells() == FindPath(*snapshot,anchor.start,goal.hint));
    }
    for (const RouteGoal goal : {RouteGoal{{338,20},std::nullopt},RouteGoal{{320,20},2}}) {
        const std::vector<Zone> zones{{24.5,21.5,3}};
        LevelRoute plain(snapshot,anchor.start,goal,zones), timed(snapshot,anchor.start,goal,zones);
        size_t expected = 0;
        while (plain.State() == Status::Running) expected += plain.Advance(1024);
        const Allowance slice{Clock::now(),0.0025};
        assert(gate.Take(2,goal.level ? 2 : 1,1024,slice.Native()));
        size_t used = timed.AdvanceWithin(1024,slice.Native());
        assert(used == 512 && timed.State() == Status::Running && timed.NextPhase() == Phase::Direct);
        bool withheld = false;
        try { timed.Cells(); } catch (const std::logic_error&) { withheld = true; }
        assert(withheld);
        bool sawSetup = false;
        while (timed.State() == Status::Running) {
            const Allowance next{Clock::now(),16};
            const Phase entered = timed.NextPhase();
            const size_t charge = timed.AdvanceWithin(1024,next.Native());
            assert(charge <= 1024);
            if (entered == Phase::PrepareAvoid) {
                assert(charge == 0 && timed.NextPhase() == Phase::Avoid);
                sawSetup = true;
            }
            used += charge;
        }
        assert(sawSetup && used == expected && timed.State() == Status::Found &&
            timed.Detour() == plain.Detour() && timed.Cells() == plain.Cells());
        std::vector<Point> first(plain.Cells().size()), second(timed.Cells().size());
        const auto a = FreezeLevelRoute(plain.ResultGrid(),plain.Cells(),15,first.data(),first.size());
        const auto b = FreezeLevelRoute(timed.ResultGrid(),timed.Cells(),15,second.data(),second.size());
        assert(first == second && a.count == b.count && a.length == b.length &&
            a.first == b.first && a.last == b.last && a.distance == b.distance);
    }
}

int CommandLimitBinding(lua_State* L) {
    lua_pushnumber(L, double(Game::ReadCommandTraceLimit(L)));
    return 1;
}

int ThrowingBinding(lua_State* L) {
    Guard guard;
    const int value = Script::ArgInt(L, 1);
    if (value < 0) throw Script::Error("negative value");
    lua_pushinteger(L, value * 2);
    return 1;
}

void WriteFile(const std::wstring& path, const char* text) {
    FILE* fp = nullptr;
    assert(!_wfopen_s(&fp, path.c_str(), L"wb") && fp);
    fputs(text, fp);
    fclose(fp);
}

bool Logged(const char* fragment) {
    for (const std::string& line : logLines) {
        if (line.find(fragment) != std::string::npos) return true;
    }
    return false;
}

Script::ScriptHost MakeHost(const std::wstring& path) {
    return Script::ScriptHost("test", path, [](const std::string& line) {
        logLines.push_back(line);
    });
}

}

static void CheckBoltArrivals() {
    using namespace Game;
    namespace B = BoltArrivals;
    Level level{};
    level.id = 21;
    Room2 room2{};
    room2.level = &level;
    Room1 room{};
    room.room2 = &room2;
    MissileFrameData data{};
    data.currentFrame = 20;
    data.totalFrames = 30;
    Unit bolt{};
    DynamicPath path{};
    bolt.type = UnitType::Missile;
    bolt.guid = UINT32_MAX;
    bolt.classId = B::ClassId;
    bolt.mode = 3;
    bolt.data = &data;
    bolt.path = &path;
    bolt.flagsEx = 0x400;
    bolt.ownerType = UnitType::Player;
    bolt.ownerGuid = 1;
    path.owner = &bolt;
    path.room = &room;
    path.flags = 0x60030;
    path.pathType = 10;
    path.x = path.y = (100u << 16) + 32768;
    path.pointCount = 2;
    path.points[0] = {102,100};
    path.points[1] = {102,102};
    path.directionX = 4096;
    path.velocity = 2304;
    struct Fixture {
        Unit* buckets[128]{};
        int captures = 0;
        const char* failure = nullptr;
    } fixture;
    fixture.buckets[127] = &bolt;
    lua_State* L = luaL_newstate();
    luaL_openlibs(L);
    lua_pushlightuserdata(L, &fixture);
    lua_pushcclosure(L, +[](lua_State* L) {
        static constexpr auto capture = +[](lua_State* L) {
            auto* f = static_cast<Fixture*>(lua_touserdata(L,lua_upvalueindex(1)));
            return B::ReadAndPush(L, [f](const B::Request& request, B::Capture& out) -> const char* {
                ++f->captures;
                out.area = 21; out.game = 19; out.player = 1; out.frame = 456;
                return f->failure ? f->failure : B::Scan(f->buckets,1024,request,out);
            });
        };
        return Script::Bind<capture>(L);
    }, 1);
    lua_setglobal(L,"arrive");
    assert(!luaL_dostring(L,R"lua(
        t = {x=102.5,y=102.5,size_x=2}
        for _,r in ipairs{{}, {[2]=t}, {t,k=t}, {[17]=t}, {{x=1,y=1,size_x=1}},
                            {{x=0/0,y=1,size_x=3}}, {{x=0,y=65536,size_x=2}}} do
            assert(not pcall(arrive,r,7))
        end
        for _,n in ipairs{0,1.5,17} do assert(not pcall(arrive,{t},n)) end
    )lua"));
    assert(fixture.captures == 0);
    assert(!luaL_dostring(L,R"lua(
        saved = arrive({t,t},5)
        assert(saved.game_id==19 and saved.frame==456 and saved.area==21 and saved.player_id==1)
        assert(saved.seen==1 and saved.unsupported==0 and #saved==1)
        assert(saved[1].target==1 and saved[1].offset==5 and saved[1].id==4294967295)
        assert(#arrive({t},4)==0)
        assert(#arrive({{x=99,y=100,size_x=2}},16)==0)
        near = {x=102,y=101,size_x=2}
        local a = arrive({t,near},16)
        assert(a[1].offset==3 and a[1].target==2)
        near.size_x=3
        assert(arrive({near},1)[1].offset==1)
    )lua"));
    data.currentFrame = 4;
    assert(!luaL_dostring(L,"assert(#arrive({t},7)==0)"));
    data.currentFrame = data.totalFrames;
    assert(!luaL_dostring(L,"assert(arrive({t},7).first_reason=='initial')"));
    data.currentFrame = 20;
    level.id = 1;
    assert(!luaL_dostring(L,"assert(arrive({t},7).first_reason=='area')"));
    level.id = 21;
    path.pointCount = 0;
    assert(!luaL_dostring(L,"assert(arrive({t},7).unsupported==1)"));
    bolt.hashNext = &bolt;
    assert(!luaL_dostring(L,"local a,b=arrive({t},7); assert(a==nil and b=='busy')"));
    bolt.ownerGuid = 2;
    assert(!luaL_dostring(L,"local a,b=arrive({t},7); assert(a==nil and b=='busy')"));
    bolt.hashNext = nullptr;
    assert(!luaL_dostring(L,"assert(arrive({t},7).seen==0)"));
    fixture.failure = "not_in_game";
    assert(!luaL_dostring(L,"local a,b=arrive({t},7); assert(a==nil and b=='not_in_game')"));
    assert(!luaL_dostring(L,"collectgarbage(); assert(saved[1].offset==5 and saved[1].target==1)"));
    lua_close(L);
}

static void CheckMissilePath() {
    using namespace Game;
    Level level{};
    level.id = 21;
    Room2 room2{};
    room2.level = &level;
    Room1 room{};
    room.room2 = &room2;
    MissileFrameData data{};
    data.currentFrame = 29;
    MissilesTxt row{};
    row.clientDo = 1;
    Unit unit{};
    DynamicPath path{};
    unit.type = UnitType::Missile;
    unit.guid = UINT32_MAX;
    unit.classId = 195;
    unit.mode = 3;
    unit.data = &data;
    unit.path = &path;
    unit.flagsEx = 0x400;
    unit.ownerType = UnitType::Monster;
    unit.ownerGuid = 115;
    path.owner = &unit;
    path.room = &room;
    path.flags = 0x40020;
    path.pathType = 10;
    path.x = (12561u << 16) + 32768;
    path.y = (5071u << 16) + 16384;
    path.pointIndex = 1;
    path.pointCount = 3;
    path.points[0] = {12560,5072};
    path.points[1] = {12562,5070};
    path.points[2] = {12564,5070};
    path.directionX = 2896;
    path.directionY = -2896;
    path.velocity = 2048;
    path.acceleration = -16;
    path.maxVelocity = 3072;
    path.accelerationCounter = 4;
    path.targetToken = reinterpret_cast<Unit*>(1); // token presence only

    struct Fixture {
        Unit* unit;
        const MissilesTxt* row;
        int captures = 0;
        DynamicPath* clearAfterCapture = nullptr;
    } fixture{&unit,&row};
    lua_State* L = luaL_newstate();
    luaL_openlibs(L);
    lua_pushlightuserdata(L, &fixture);
    lua_pushcclosure(L, +[](lua_State* L) {
        static constexpr auto capture = +[](lua_State* L) {
            auto* fixture = static_cast<Fixture*>(lua_touserdata(L,lua_upvalueindex(1)));
            return ReadAndPushMissilePath(L, [fixture](uint32_t id, MissilePathSnapshot& snapshot) {
                ++fixture->captures;
                const char* reason = CaptureMissilePath(fixture->unit,id,7,1947,fixture->row,1024,snapshot);
                if (!reason && fixture->clearAfterCapture) *fixture->clearAfterCapture = {};
                return reason;
            });
        };
        return Script::Bind<capture>(L);
    }, 1);
    lua_setglobal(L,"missile_path");
    assert(!luaL_dostring(L,R"lua(
        for _, id in ipairs{-1,4294967296,1.5,0/0,math.huge,'3',false,{}} do
            assert(not pcall(missile_path, id))
        end
        assert(not pcall(missile_path))
        for _, frames in ipairs{-1,78,1.5,0/0,math.huge,-math.huge,'1',false,{}} do
            assert(not pcall(missile_path, 0, frames))
        end
    )lua"));
    assert(fixture.captures == 0);
    assert(!luaL_dostring(L,R"lua(
        local missing, why = missile_path(0)
        assert(missing == nil and why == 'missile_unavailable')
        missing, why = missile_path(0, 15)
        assert(missing == nil and why == 'missile_unavailable')
        assert(select('#',missile_path(4294967295)) == 1)
        assert(select('#',missile_path(4294967295, nil)) == 1)
        saved = assert(missile_path(4294967295))
        assert(saved.id == 4294967295 and saved.class_id == 195 and saved.mode == 3)
        assert(saved.game_id == 7 and saved.frame == 1947 and saved.area == 21)
        assert(saved.x == 12561.5 and saved.y == 5071.25 and saved.owner_type == 1 and saved.owner == 115)
        assert(saved.path_type == 10 and saved.path_index == 1 and saved.path_count == 3)
        assert(saved.path_flags == 0x40020 and saved.path_target_present and saved.client_do == 1)
        assert(saved.missile_frame == 29 and saved.velocity == 2048 and saved.step_scale == 1024)
        assert(saved.direction_x4096 == 2896 and saved.direction_y4096 == -2896)
        assert(saved.acceleration == -16 and saved.max_velocity == 3072 and saved.acceleration_counter == 4)
        assert(#saved.points == 2 and saved.points[1].x == 12562 and saved.points[1].y == 5070)
        assert(saved.points[2].x == 12564 and saved.points[2].y == 5070)
        local same, unsupported = missile_path(4294967295, 77)
        assert(same.x == saved.x and same.path_target_present and same.acceleration == -16)
        assert(unsupported.conditional == true and unsupported.requested_frames == 77)
        assert(unsupported.status == 'unsupported_state' and #unsupported.steps == 0)
    )lua"));
    assert(fixture.captures == 6);

    MissilePathSnapshot frozen{};
    assert(!CaptureMissilePath(&unit,unit.guid,9,12,&row,0,frozen));
    MissilePathSnapshot scratch{};
    auto problem = [&] { return CaptureMissilePath(&unit,unit.guid,7,1948,&row,1024,scratch); };
    path.pointCount = 79; assert(std::string(problem()) == "invalid_path"); path.pointCount = 3;
    path.pointIndex = -1; assert(std::string(problem()) == "invalid_path");
    path.pointIndex = 4; assert(std::string(problem()) == "invalid_path");
    path.pointIndex = 3; assert(std::string(problem()) == "inactive_path"); path.pointIndex = 1;
    path.flags = 0; assert(std::string(problem()) == "inactive_path"); path.flags = 0x40020;
    path.pathType = 4; assert(std::string(problem()) == "unsupported_path_type"); path.pathType = 10;
    path.owner = nullptr; assert(std::string(problem()) == "path_owner_mismatch"); path.owner = &unit;
    path.room = nullptr; assert(std::string(problem()) == "area_unavailable"); path.room = &room;
    unit.classId = 194; assert(std::string(problem()) == "unsupported_missile_class"); unit.classId = 195;
    unit.flagsEx = 0;
    path.acceleration = 0;
    assert(!luaL_dostring(L,R"lua(
        local t = assert(missile_path(4294967295))
        assert(t.owner == nil and t.owner_type == nil and t.max_velocity == nil and t.acceleration_counter == nil)
    )lua"));

    path.flags = 0x60030;
    path.targetToken = nullptr;
    path.y = (5070u << 16) + 32768;
    path.directionX = 4096;
    path.directionY = 0;
    unit.flagsEx = 0x400;
    assert(!luaL_dostring(L,R"lua(
        local s, p = missile_path(4294967295, 0)
        assert(s.game_id == 7 and s.frame == 1947 and s.owner == 115)
        assert(p.status == 'horizon' and p.conditional and p.requested_frames == 0 and #p.steps == 0)
        s, p = missile_path(4294967295, 1)
        assert(s.x == 12561.5 and s.y == 5070.5 and s.step_scale == 1024 and s.path_index == 1)
        assert(p.status == 'horizon' and p.requested_frames == 1 and #p.steps == 1)
        local first = p.steps[1]
        assert(first.frame_offset == 1 and first.x == 12562 and first.y == 5070.5)
        assert(first.path_index == 1 and first.consumed == 0)
        assert(first.direction_x4096 == 4096 and first.direction_y4096 == 0)
        s, p = missile_path(4294967295, 77)
        assert(p.status == 'path_end' and #p.steps == 6)
        local final = p.steps[6]
        assert(final.frame_offset == 6 and final.x == 12564.5 and final.consumed == 2)
        assert(final.path_index == s.path_count and final.direction_x4096 == 0 and final.direction_y4096 == 0)
    )lua"));
    data.currentFrame = 2;
    fixture.clearAfterCapture = &path;
    const int capturesBefore = fixture.captures;
    assert(!luaL_dostring(L,R"lua(
        projected_source, projected = missile_path(4294967295, 15)
        assert(projected_source.path_index == 1 and projected_source.points[2].x == 12564)
        assert(projected.status == 'lifetime_end' and #projected.steps == 2)
        assert(projected.steps[2].x == 12562.5 and projected.steps[2].path_index == 2)
    )lua"));
    assert(fixture.captures == capturesBefore + 1 && !path.owner);

    // Discard all source data before serializing the older capture.
    unit = {}; path = {}; data = {}; row = {}; level = {};
    fixture.unit = nullptr;
    lua_gc(L,LUA_GCCOLLECT,0);
    assert(PushMissilePath(L,frozen,nullptr) == 1);
    lua_setglobal(L,"frozen");
    assert(!luaL_dostring(L,R"lua(
        assert(missile_path(4294967295) == nil)
        assert(frozen.game_id == 9 and frozen.frame == 12 and frozen.step_scale == 0)
        assert(frozen.owner == 115 and frozen.points[2].x == 12564 and frozen.missile_frame == 29)
        assert(saved.game_id == 7 and saved.points[1].x == 12562)
        assert(projected_source.points[2].x == 12564 and projected.steps[2].x == 12562.5)
    )lua"));
    lua_close(L);
}

static void CheckMissileKinematics() {
    using namespace Game;
    using End = MissilePrefixEnd;
    constexpr auto fixed = [](uint32_t cell, uint32_t fraction = 32768) { return (cell << 16) + fraction; };
    MissilePathSnapshot path{};
    path.x = fixed(101,8192); path.y = fixed(100);
    path.pathFlags = 0x6003B;
    path.pathIndex = 3; path.pathCount = 5;
    path.mode = 3; path.clientDo = 1; path.missileFrame = 20;
    path.ownerAvailable = true; path.ownerType = UnitType::Monster;
    path.stepScale = 1024;
    path.velocity = 2304; path.directionX = 4096;
    path.points[0] = {101,100}; path.points[1] = {99,102};
    auto result = ProjectMissilePath(path,0);
    assert(result.end == End::Horizon && result.count == 0);
    result = ProjectMissilePath(path,20);
    assert(result.end == End::PathEnd && result.count == 7);
    const auto& turn = result.steps[0];
    assert(turn.x == fixed(101) && turn.y == fixed(100) && turn.consumed == 1);
    assert(turn.nextDirectionX == -2896 && turn.nextDirectionY == 2896);
    assert(result.steps[1].x == fixed(101)-26064 && result.steps[1].y == fixed(100)+26064);
    const auto& terminal = result.steps[6];
    assert(terminal.x == fixed(99) && terminal.y == fixed(102) && terminal.consumed == 2);
    assert(terminal.nextDirectionX == 0 && terminal.nextDirectionY == 0);
    assert(path.x == fixed(101,8192) && path.directionX == 4096 && path.pathIndex == 3);

    auto ending = path;
    ending.missileFrame = 2;
    result = ProjectMissilePath(ending,20);
    assert(result.end == End::LifetimeEnd && result.count == 2 && result.steps[1].consumed == 1);
    assert(result.steps[1].x == fixed(101)-26064 && result.steps[1].y == fixed(100)+26064);
    ending.missileFrame = 1; ending.pathCount = 4;
    result = ProjectMissilePath(ending,2);
    assert(result.end == End::LifetimeEnd && result.count == 1 && result.steps[0].x == fixed(101));
    ending.missileFrame = 0;
    result = ProjectMissilePath(ending,2);
    assert(result.end == End::LifetimeEnd && result.count == 0);

    auto diagonal = path;
    diagonal.pathFlags = 0x60030;
    diagonal.x = fixed(110); diagonal.y = fixed(110);
    diagonal.pathIndex = 0; diagonal.pathCount = 1; diagonal.points[0] = {112,108};
    diagonal.velocity = 2048; diagonal.stepScale = 1025;
    diagonal.directionX = 2896; diagonal.directionY = -2896;
    result = ProjectMissilePath(diagonal,2);
    assert(result.end == End::Horizon && result.count == 2);
    assert(result.steps[0].x == fixed(110)+23190 && result.steps[0].y == fixed(110)-23191);
    // Rounding leaves unequal remaining deltas. Native recomputes table row 126
    // before step two, even though the waypoint has not been consumed.
    assert(result.steps[0].nextDirectionX == 2907 && result.steps[0].nextDirectionY == -2884);
    assert(result.steps[1].x == fixed(110)+46468 && result.steps[1].y == fixed(110)-46286);
    diagonal.stepScale = -1;
    result = ProjectMissilePath(diagonal,1);
    assert(result.steps[0].x == fixed(110)+23168 && result.steps[0].y == fixed(110)-23168);

    auto centered = path;
    centered.x = fixed(101);
    centered.pathIndex = 0; centered.pathCount = 3;
    centered.points[1] = centered.points[0]; centered.points[2] = {101,102};
    result = ProjectMissilePath(centered,1);
    assert(result.end == End::Horizon && result.count == 1 && result.steps[0].consumed == 2);
    assert(result.steps[0].x == fixed(101) && result.steps[0].y == fixed(100));
    assert(result.steps[0].nextDirectionX == 0 && result.steps[0].nextDirectionY == 4096);
    auto slow = path;
    slow.velocity = 1; slow.stepScale = 1;
    result = ProjectMissilePath(slow,8);
    assert(result.end == End::PathEnd && result.count == 1 && result.steps[0].consumed == 0);
    assert(result.steps[0].x == fixed(101) && result.steps[0].y == fixed(100));

    assert(ProjectMissilePath(path,-1).end == End::InvalidInput);
    assert(ProjectMissilePath(path,78).end == End::InvalidInput);
    auto rejected = path;
    rejected.pathCount = 40; assert(ProjectMissilePath(rejected,1).end == End::InvalidInput);
    rejected = path; rejected.pathIndex = -1; assert(ProjectMissilePath(rejected,1).end == End::InvalidInput);
    rejected = path; rejected.missileFrame = 78; assert(ProjectMissilePath(rejected,1).end == End::InvalidInput);
    rejected = path; rejected.directionY = 4096; assert(ProjectMissilePath(rejected,1).end == End::InvalidInput);
    rejected = path; rejected.clientDo = 2; assert(ProjectMissilePath(rejected,1).end == End::UnsupportedState);
    rejected = path; rejected.mode = 6; assert(ProjectMissilePath(rejected,1).end == End::UnsupportedState);
    rejected = path; rejected.ownerType = UnitType::Player; assert(ProjectMissilePath(rejected,1).end == End::UnsupportedState);
    rejected = path; rejected.pathFlags |= 0x40; assert(ProjectMissilePath(rejected,1).end == End::UnsupportedState);
    rejected = path; rejected.pathFlags &= ~0x10; assert(ProjectMissilePath(rejected,1).end == End::UnsupportedState);
    rejected = path; rejected.pathFlags &= ~0x20; assert(ProjectMissilePath(rejected,1).end == End::UnsupportedState);
    rejected = path; rejected.pathTargetPresent = true; assert(ProjectMissilePath(rejected,1).end == End::UnsupportedState);
    rejected = path; rejected.acceleration = 1; assert(ProjectMissilePath(rejected,1).end == End::UnsupportedState);
    rejected = path; rejected.stepScale = INT32_MAX;
    result = ProjectMissilePath(rejected,2);
    assert(result.end == End::ArithmeticLimit && result.count == 0);
    rejected = path; rejected.x = UINT32_MAX; rejected.points[0] = {65533,100};
    result = ProjectMissilePath(rejected,2);
    assert(result.end == End::ArithmeticLimit && result.count == 0);
}

static int MonsterMotionFixture(lua_State* L) {
    using namespace Game;
    lua_getglobal(L,"monster_motion_case");
    const char* kind = lua_tostring(L,-1);
    lua_pop(L,1);
    return ReadAndPushMonsterMotion(L,[kind](uint32_t id, int limit, MonsterMotionSnapshot& snapshot) -> const char* {
        Level level{}; level.id = 2;
        Room2 room2{}; room2.level = &level;
        Room1 room{}; room.room2 = &room2;
        Unit unit{}; unit.type = UnitType::Monster; unit.mode = 2; unit.guid = id; unit.classId = 5; unit.act = 1;
        DynamicPath path{}; unit.path = &path; unit.stats = &unit; path.owner = &unit; path.room = &room;
        path.x = 100*65536+32768; path.y = 110*65536+12345;
        path.pathType = 1; path.flags = 0x21931; path.pointIndex = 2; path.pointCount = 12;
        path.velocity = 2304; path.directionX = 4096; path.directionY = -2896;
        path.maxVelocity = 4096; path.accelerationCounter = 7;
        path.targetToken = reinterpret_cast<Unit*>(uintptr_t(1)); // never dereferenced
        path.targetX = int16_t(50000); path.targetY = 110; path.goalX = 50001; path.goalY = 111;
        for (int i = 0; i < 78; ++i) path.points[i] = {uint16_t(100+i),uint16_t(110+i)};
        uint64_t gameId = 9;
        int area = 2, scale = 1024;
        const auto is = [kind](const char* value) { return kind && !std::strcmp(kind,value); };
        if (is("no_game")) gameId = 0;
        if (is("no_monster")) ++unit.guid;
        if (is("wrong_type")) unit.type = UnitType::Player;
        if (is("run")) unit.mode = 15;
        if (is("dead")) unit.flags |= 0x10000;
        if (is("mode")) unit.mode = 4;
        if (is("sequence")) unit.animationSequence = &unit;
        if (is("transform")) unit.flagsEx |= 8;
        if (is("no_stats")) unit.stats = nullptr;
        if (is("no_path")) unit.path = nullptr;
        if (is("owner")) path.owner = nullptr;
        if (is("room")) path.room = nullptr;
        if (is("area")) area = 3;
        if (is("act")) unit.act = 2;
        if (is("count")) path.pointCount = 79;
        if (is("negative_count")) path.pointCount = -1;
        if (is("index")) path.pointIndex = 13;
        if (is("negative_index")) path.pointIndex = -1;
        if (is("inactive")) path.flags &= ~0x20;
        if (is("end")) path.pointIndex = path.pointCount;
        if (is("velocity")) path.velocity = 0;
        if (is("negative_velocity")) path.velocity = -1;
        if (is("acceleration")) path.acceleration = 1;
        if (is("long")) path.pointCount = 78;
        if (is("single")) path.pointIndex = 11;
        if (is("raw_scale")) scale = -17;
        const char* reason = CaptureMonsterMotion(&unit,id,gameId,42,1,area,scale,limit,
            [&](int&,int&,int& mode) { if (is("resolved_transform")) ++mode; },snapshot);
        // End all source ownership before Lua allocation, including the point array.
        unit = {}; path = {}; room = {}; room2 = {}; level = {};
        return reason;
    });
}

static void CheckMonsterMotion() {
    lua_State* L = luaL_newstate();
    luaL_openlibs(L);
    lua_register(L,"monster_motion",Script::Bind<MonsterMotionFixture>);
    const char* script = R"lua(
        local saved=assert(monster_motion(0))
        assert(saved.game_id==9 and saved.frame==42 and saved.id==0 and saved.class_id==5 and saved.area==2)
        assert(saved.mode==2 and saved.active and saved.x16==6586368 and saved.y16==7221305)
        assert(saved.x==100.5 and saved.y==saved.y16/65536 and saved.velocity==2304)
        assert(saved.direction_x4096==4096 and saved.direction_y4096==-2896 and saved.step_scale==1024)
        assert(saved.acceleration==0 and saved.max_velocity==4096 and saved.acceleration_counter==7)
        assert(saved.path_type==1 and saved.path_flags==0x21931 and saved.path_index==2 and saved.path_count==12)
        assert(saved.path_target_present and saved.target_x==50000 and saved.goal_x==50001)
        assert(#saved.points==8 and not saved.points_complete and saved.points[1].x==102 and saved.points[8].y==119)
        local all=assert(monster_motion(4294967295,78))
        assert(all.id==4294967295 and #all.points==10 and all.points_complete and all.points[10].x==111)
        monster_motion_case='long'
        local long=assert(monster_motion(7,8))
        assert(long.path_count==78 and #long.points==8 and not long.points_complete)
        local full=assert(monster_motion(7,78))
        assert(#full.points==76 and full.points_complete and full.points[76].x==177)
        monster_motion_case='single'
        local ending=assert(monster_motion(7,1))
        assert(#ending.points==1 and ending.points_complete and ending.path_index==11)
        monster_motion_case='run';assert(monster_motion(7).mode==15)
        monster_motion_case='raw_scale';assert(monster_motion(7).step_scale==-17)
        for kind,reason in pairs{
            no_game='not_in_game', no_monster='no_monster', wrong_type='no_monster',
            dead='ordinary_locomotion_unavailable', mode='ordinary_locomotion_unavailable',
            sequence='ordinary_locomotion_unavailable', transform='ordinary_locomotion_unavailable',
            resolved_transform='ordinary_locomotion_unavailable', no_stats='monster_path_or_stats_unavailable',
            no_path='monster_path_or_stats_unavailable', owner='monster_path_owner_unavailable',
            room='monster_area_or_class_unavailable', area='monster_area_or_class_unavailable',
            act='monster_area_or_class_unavailable', count='invalid_path', negative_count='invalid_path',
            index='invalid_path', negative_index='invalid_path', inactive='inactive_path',
            ['end']='inactive_path', velocity='inactive_path', negative_velocity='inactive_path',
            acceleration='ordinary_locomotion_unavailable',
        } do
            monster_motion_case=kind
            local row,why=monster_motion(7)
            assert(row==nil and why==reason,kind..': '..tostring(why))
        end
        for _,id in ipairs{-1,4294967296,.5,math.huge,0/0,'7'} do assert(not pcall(monster_motion,id)) end
        for _,limit in ipairs{0,79,1.5,math.huge,'8'} do assert(not pcall(monster_motion,7,limit)) end
        assert(not pcall(monster_motion) and not pcall(monster_motion,7,8,9))
        monster_motion_case=nil;collectgarbage()
        assert(saved.mode==2 and saved.points[1].x==102 and saved.points[8].y==119 and saved.frame==42)
    )lua";
    const int status = luaL_dostring(L,script);
    if (status) std::fprintf(stderr,"monster motion: %s\n",lua_tostring(L,-1));
    assert(status == 0);
    lua_close(L);
}

static int PlayerPathFixture(lua_State* L) {
    using namespace Game;
    return ReadAndPushPlayerPath(L,[](PlayerPathCapture& snapshot) {
        Level level{}; level.id = 2;
        Room2 room2{}; room2.level = &level;
        Room1 room{}; room.room2 = &room2;
        Unit player{}; player.mode = 3; player.guid = 7; player.classId = 1;
        PlayerData actions{}; player.data = &actions; player.stats = &player;
        DynamicPath path{};
        path.owner = &player; path.room = &room; player.path = &path;
        path.x = 100*65536+32768; path.y = 110*65536+32768;
        path.pathType = 7; path.flags = 0x21931; path.pointIndex = 1; path.pointCount = 2;
        path.velocity = 2304; path.directionX = 4096; path.points[1] = {101,110};
        path.goalX = 101; path.goalY = 110;
        return CapturePlayerPath(&player,9,42,1024,[](const Unit*) { return 200; },snapshot);
    });
}

static void CheckPlayerPathKinematics() {
    using namespace Game;
    using End = PlayerPathEnd;
    static_assert(MaxPlayerPathPoints == sizeof(DynamicPath::points)/sizeof(PathPoint));
    constexpr auto fixed = [](uint32_t cell, uint32_t fraction = 32768) { return (cell << 16) + fraction; };
    PlayerPathSnapshot run{};
    run.x = fixed(100); run.y = fixed(110);
    run.mode = 3; run.pathType = 7; run.pathFlags = 0x21939; run.ordinaryLocalPlayer = true;
    run.pathIndex = 2; run.pathCount = 3; run.points[0] = {120,110};
    run.velocity = 2304; run.directionX = 4096; run.stepScale = 1024; run.runStamina = 1;
    auto result = ProjectPlayerPath(run,0);
    assert(result.end == End::Horizon && result.count == 0);
    result = ProjectPlayerPath(run,16);
    assert(result.end == End::Horizon && result.count == 16);
    assert(result.steps[0].x == run.x+36864 && result.steps[15].x == run.x+16*36864);
    assert(result.steps[15].y == run.y && result.steps[15].nextPathIndex == 2);
    assert(result.steps[15].nextDirectionX == 4096 && result.steps[15].consumed == 0);

    auto walk = run;
    walk.mode = 2; walk.runStamina = 0; walk.velocity = 1536;
    walk.directionX = -4096; walk.points[0] = {90,110}; walk.stepScale = -1;
    result = ProjectPlayerPath(walk,1);
    assert(result.count == 1 && result.steps[0].x == walk.x-24576 && result.steps[0].y == walk.y);
    auto slowed = run;
    slowed.velocity = 1843;
    result = ProjectPlayerPath(slowed,1);
    assert(result.count == 1 && result.steps[0].x == run.x+29488);

    auto diagonal = run;
    diagonal.velocity = 2048; diagonal.stepScale = 1025;
    diagonal.directionX = 2896; diagonal.directionY = -2896; diagonal.points[0] = {102,108};
    result = ProjectPlayerPath(diagonal,2);
    assert(result.end == End::Horizon && result.count == 2);
    assert(result.steps[0].x == run.x+23190 && result.steps[0].y == run.y-23191);
    assert(result.steps[0].nextDirectionX == 2907 && result.steps[0].nextDirectionY == -2884);
    assert(result.steps[1].x == run.x+46468 && result.steps[1].y == run.y-46286);

    auto corner = run;
    corner.x = fixed(101,8192); corner.y = fixed(100); corner.pathIndex = 4; corner.pathCount = 7;
    corner.points[0] = corner.points[1] = {101,100}; corner.points[2] = {99,102};
    result = ProjectPlayerPath(corner,16);
    assert(result.end == End::PathEnd && result.count == 7);
    assert(result.steps[0].x == fixed(101) && result.steps[0].y == fixed(100));
    assert(result.steps[0].consumed == 2 && result.steps[0].nextPathIndex == 6);
    assert(result.steps[0].nextDirectionX == -2896 && result.steps[0].nextDirectionY == 2896);
    assert(result.steps[1].x == fixed(101)-26064 && result.steps[1].y == fixed(100)+26064);
    assert(result.steps[6].x == fixed(99) && result.steps[6].y == fixed(102));
    assert(result.steps[6].nextPathIndex == 0 && result.steps[6].consumed == 3);
    assert(corner.x == fixed(101,8192) && corner.pathIndex == 4 && corner.directionX == 4096);

    auto stalled = corner;
    stalled.velocity = stalled.stepScale = 1;
    result = ProjectPlayerPath(stalled,16);
    assert(result.end == End::PathEnd && result.count == 1);
    assert(result.steps[0].x == fixed(101) && result.steps[0].y == fixed(100));
    assert(result.steps[0].nextPathIndex == 0 && result.steps[0].consumed == 0);

    const auto reject = [](const PlayerPathSnapshot& snapshot, End reason, int frames = 1) {
        const auto result = ProjectPlayerPath(snapshot,frames);
        assert(result.end == reason && result.count == 0);
    };
    reject(run,End::InvalidInput,-1);
    reject(run,End::InvalidInput,17);
    auto changed = run;
    changed.pathIndex = changed.pathCount; reject(changed,End::InvalidInput);
    changed = run; changed.pathCount = MaxPlayerPathPoints+1; reject(changed,End::InvalidInput);
    changed = run; changed.directionY = 4096; reject(changed,End::InvalidInput);
    changed = run; changed.ordinaryLocalPlayer = false; reject(changed,End::UnsupportedState);
    changed = run; changed.mode = 6; reject(changed,End::UnsupportedState);
    changed = run; changed.pathType = 4; reject(changed,End::UnsupportedState);
    changed = run; changed.pathFlags &= ~0x20; reject(changed,End::UnsupportedState);
    changed = run; changed.pathFlags |= 0x40000; reject(changed,End::UnsupportedState);
    changed = run; changed.pathTargetPresent = true; reject(changed,End::TargetOrAction);
    changed = run; changed.queuedOrPendingAction = true; reject(changed,End::TargetOrAction);
    changed = run; changed.velocity = 0; reject(changed,End::PaceUnavailable);
    changed = run; changed.runStamina = 0; reject(changed,End::PaceUnavailable);
    changed = run; changed.acceleration = 1; reject(changed,End::PaceUnavailable);
    changed = run; changed.stepScale = INT32_MAX; reject(changed,End::ArithmeticLimit);
    changed = run; changed.x = UINT32_MAX; changed.points[0] = {65533,110};
    reject(changed,End::ArithmeticLimit);

    lua_State* L = luaL_newstate();
    luaL_openlibs(L);
    lua_register(L,"player_path_fixture",Script::Bind<PlayerPathFixture>);
    const int status = luaL_dostring(L,R"lua(
        local capture,prefix=player_path_fixture(16)
        assert(capture.player_id==7 and capture.area==2 and capture.game_id==9 and capture.frame==42)
        assert(capture.path_index==1 and capture.path_count==2 and #capture.points==1 and capture.points[1].x==101)
        assert(capture.x==100.5 and capture.goal_x==101 and capture.run_stamina_raw==200)
        assert(prefix.conditional and prefix.status=='path_end' and prefix.requested_frames==16 and #prefix.steps==2)
        assert(prefix.steps[1].x==101.0625 and prefix.steps[1].path_index==1 and prefix.steps[1].consumed==0)
        assert(prefix.steps[2].x==101.5 and prefix.steps[2].path_index==0 and prefix.steps[2].consumed==1)
        local _,zero=player_path_fixture(0)
        assert(zero.status=='horizon' and #zero.steps==0)
        collectgarbage('collect')
        assert(prefix.steps[2].direction_x4096==0 and capture.points[1].y==110)
        for _,bad in ipairs({-1,17,1.5,math.huge,false,'1'}) do assert(not pcall(player_path_fixture,bad)) end
        assert(not pcall(player_path_fixture) and not pcall(player_path_fixture,1,2))
    )lua");
    if (status) std::fprintf(stderr,"player path binding checks: %s\n",lua_tostring(L,-1));
    assert(!status);
    lua_close(L);
}

static void CheckMissileStepCollision() {
    using namespace Game;
    using Status = MissileStepCollisionStatus;
    using Cell = std::pair<int,int>;
    constexpr auto fixed = [](uint32_t cell, uint32_t fraction = 32768) { return (cell << 16) + fraction; };
    std::vector<Cell> samples, placements;
    uint16_t gridFlags = 0;
    int missingGridAt = -1, missingEvidenceAt = -1;
    std::optional<bool> resolved = true;
    auto step = [&](uint32_t x, uint32_t y, uint32_t toX, uint32_t toY) {
        samples.clear();
        placements.clear();
        return CheckClass195StepCollision(x,y,toX,toY,
            [&](int cx, int cy, uint16_t mask) -> std::optional<uint16_t> {
                assert(mask == 0x0184);
                samples.emplace_back(cx,cy);
                if (cx == missingEvidenceAt) return std::nullopt;
                // Width 1 on a known cell masks valid data, but a missing grid returns 0x27.
                return uint16_t(cx == missingGridAt ? 0x27 : gridFlags & mask);
            },
            [&](int cx, int cy) { placements.emplace_back(cx,cy); return resolved; });
    };

    gridFlags = 0x0004;
    auto result = step(fixed(10),fixed(20),fixed(10,40000),fixed(20));
    assert(result.status == Status::GeometryAllows && samples.empty() && result.flags == 0);
    assert((placements == std::vector<Cell>{{10,20}}));
    result = step(fixed(10),fixed(20),fixed(11),fixed(20));
    assert(result.status == Status::GridBlocked && placements.empty() && result.flags == 0x04);
    assert((samples == std::vector<Cell>{{11,20}}));

    gridFlags = 0x01C1; // actor bits survive the move mask, plain wall/presence bits don't
    result = step(fixed(10,49152),fixed(20,49152),fixed(11,16384),fixed(21,16384));
    assert(result.status == Status::GeometryAllows && result.flags == 0x0180 && result.savedCells == 1);
    assert((samples == std::vector<Cell>{{11,21}}));
    assert((placements == samples));

    const uint32_t x = fixed(10), y = fixed(20);
    result = step(x,y,x-65537,y-65536);
    assert(result.status == Status::GeometryAllows);
    assert((samples == std::vector<Cell>{{9,20},{9,19}})); // SAR, first Y lands exactly on its old edge
    assert((placements == std::vector<Cell>{{9,19}}));

    gridFlags = 0x80;
    missingGridAt = 12;
    result = step(fixed(10,49152),fixed(20,16384),fixed(13,49152),fixed(21,16384));
    assert(result.status == Status::GridBlocked && result.savedCells == 1 && result.flags == 0xA7);
    assert((samples == std::vector<Cell>{{11,20},{12,20}} && placements.empty()));
    missingGridAt = -1;
    missingEvidenceAt = 11;
    result = step(x,y,fixed(11),y);
    assert(result.status == Status::EvidenceUnavailable && result.flags == 0 && placements.empty());
    missingEvidenceAt = -1;
    resolved = false; // collision grid results and placement room evidence are separate.
    result = step(x,y,fixed(11),y);
    assert(result.status == Status::RoomRejected && result.savedCells == 1 && result.flags == 0x80);
    assert((placements == std::vector<Cell>{{11,20}}));
    assert(step(x,y,x+1,y).status == Status::RoomRejected && samples.empty());
    resolved = std::nullopt;
    assert(step(x,y,x+1,y).status == Status::EvidenceUnavailable && samples.empty());

    resolved = true;
    gridFlags = 0;
    result = step(x,fixed(20,65535),x+131073,fixed(21,0));
    assert(result.status == Status::GeometryAllows && result.savedCells == 10 && samples.size() == 10);
    // The normalized Y increment is zero. Native still places at the original target after its cap.
    for (int i = 0; i < 10; ++i) assert(samples[i] == Cell(11+i,20));
    assert((placements == std::vector<Cell>{{12,21}}));
    assert(step(x,y,x+524288,y).status == Status::UnsupportedStep && samples.empty() && placements.empty());
}

static void CheckMissilePlayerScan() {
    using namespace Game;
    using Status = Class195PlayerScanStatus;
    constexpr auto fixed = [](uint32_t cell) { return (cell << 16) + 32768; };
    Class195PlayerScan scan;
    scan.ordinaryMovingPass = scan.stablePlayerPhase = scan.clientCol = scan.assumeNoEarlierActorReturn = true;
    scan.missileFrame = scan.activateFrame = 95;
    scan.player = Class195ScanPlayer{{11,20},1,0xC,true,false,false,true};
    Class195ScanCell cells[Class195CellLimit]{};
    std::optional<bool> roomResolves = true;
    bool gridAvailable = true, playerStamped = true;
    auto query = [&](int fromX, int fromY, int toX, int toY, uint16_t otherFlags = 0) {
        int samples = 0;
        const auto step = CheckClass195StepCollision(fixed(fromX),fixed(fromY),
            fixed(toX)+(fromX == toX && fromY == toY),fixed(toY),
            [&](int x, int y, uint16_t mask) -> std::optional<uint16_t> {
                assert(samples < Class195CellLimit);
                cells[samples++] = {uint16_t(x),uint16_t(y)};
                if (!gridAvailable) return std::nullopt;
                const auto cell = scan.player->cell;
                const auto presence = playerStamped ? ScriptMap::ActorCollisionAt({cell.x,cell.y,1,0x80},x,y) : 0;
                // Actor bit on only the last sample. The handler gates all saved cells by their combined flags.
                return uint16_t((presence | ((x == toX && y == toY) ? otherFlags : 0)) & mask);
            }, [&](int,int) { return roomResolves; });
        return CheckClass195PlayerScan(step,cells,scan);
    };

    assert(query(10,20,11,20) == Status::Selected); // activation equality and a newly sampled center
    scan.player->cell = {11,21};
    assert(query(10,20,11,20) == Status::Selected); // orthogonal footprint reaches the sample
    scan.player->cell = {12,21};
    assert(query(10,20,11,20,0x100) == Status::RuledOut); // diagonal distance is two, even with grid flags
    scan.player->cell = {11,18};
    assert(query(10,19,11,20,0x100) == Status::RuledOut); // diagonal step does not scan either side cell
    scan.player->cell = {11,20};
    assert(query(11,20,11,20,0x100) == Status::RuledOut); // same-cell move never reads grid or reuses old samples
    scan.player->cell = {9,20};
    assert(query(10,20,11,20,0x100) == Status::RuledOut); // previous cell's overlap is excluded
    scan.player->cell = {11,21};
    playerStamped = false;
    assert(query(10,20,12,20) == Status::RuledOut); // footprint overlap cannot open the grid gate
    assert(query(10,20,12,20,0x100) == Status::Selected); // a later monster bit opens it for an earlier cell

    const Class195PlayerScan complete = scan;
    scan.missileFrame = 96;
    assert(query(10,20,12,20,0x100) == Status::RuledOut); // decrement does not activate this pass
    scan.missileFrame = 1;
    assert(query(10,20,12,20,0x100) == Status::RuledOut); // expiry before scan
    scan = complete; scan.clientCol = false;
    assert(query(10,20,12,20,0x100) == Status::RuledOut);
    scan = complete;
    assert(query(10,20,12,20,0x104) == Status::RuledOut); // wall suppresses even earlier candidate cells
    scan.stablePlayerPhase = false;
    assert(query(10,20,12,20,0x100) == Status::Unavailable);
    scan = complete; scan.ordinaryMovingPass = false;
    assert(query(10,20,12,20,0x100) == Status::Unavailable);
    scan = complete; scan.assumeNoEarlierActorReturn = false;
    assert(query(10,20,12,20,0x100) == Status::Unavailable);

    auto playerGate = [&](std::optional<bool> Class195ScanPlayer::*field, bool rejecting) {
        scan = complete; (*scan.player).*field = rejecting;
        assert(query(10,20,12,20,0x100) == Status::RuledOut);
        (*scan.player).*field = std::nullopt;
        assert(query(10,20,12,20,0x100) == Status::Unavailable);
    };
    playerGate(&Class195ScanPlayer::listedInScanRooms,false);
    playerGate(&Class195ScanPlayer::internalOwnerMatches,true);
    playerGate(&Class195ScanPlayer::nextHitBlocks,true);
    playerGate(&Class195ScanPlayer::ownerInteractionAllows,false);
    scan = complete;
    for (uint32_t mode : {0u,17u}) {
        scan.player->mode = mode;
        assert(query(10,20,12,20,0x100) == Status::RuledOut);
    }
    scan = complete;
    for (uint32_t flags : {4u,8u,0x1000Cu}) {
        scan.player->flags = flags;
        assert(query(10,20,12,20,0x100) == Status::RuledOut);
    }
    scan = complete;
    roomResolves = false;
    assert(query(10,20,12,20,0x100) == Status::Unavailable);
    roomResolves = std::nullopt;
    assert(query(10,20,12,20,0x100) == Status::Unavailable);
    roomResolves = true;
    gridAvailable = false;
    assert(query(10,20,12,20,0x100) == Status::Unavailable);
    using Collision = MissileStepCollisionStatus;
    scan.player.reset();
    assert(CheckClass195PlayerScan({Collision::GeometryAllows,0x100,2},cells,scan) == Status::Unavailable);
    assert(CheckClass195PlayerScan({Collision::GridBlocked,0x27,0},cells,complete) == Status::Unavailable);
    assert(CheckClass195PlayerScan({Collision::GeometryAllows,0x100,11},cells,complete) == Status::Unavailable);
}

struct MissileScanTestSource {
    inline static uint64_t game = 0;
    inline static bool stock = true, installed = false;
    inline static int installs = 0, uninstalls = 0;
    static uint64_t CurrentGame() { return game; }
    static bool Install() {
        if (!stock) return false;
        assert(!installed);
        installed = true;
        ++installs;
        return true;
    }
    static void Uninstall() {
        assert(installed);
        installed = false;
        ++uninstalls;
    }
};

static void CheckMissileScanTrace() {
    using namespace Game;
    using Proof = MissileScanProof;
    using Source = MissileScanTestSource;
    using Trace = MissileScanTrace<Source>;
    Room1 anchor{}, playerRoom{};
    Room1* nearby[MissileScanRoomLimit+1]{&anchor,&playerRoom};
    anchor.nearRooms = nearby; anchor.nearCount = 2;
    anchor.x = 10; anchor.y = 20;
    Unit missile{}, player{}, actor{};
    DynamicPath missilePath{}, playerPath{};
    missile.type = UnitType::Missile; missile.classId = 195; missile.guid = 99; missile.mode = 3;
    missile.path = &missilePath; missilePath.owner = &missile;
    missilePath.x = 100u*65536 + 16384; missilePath.y = 101u*65536 + 49152;
    missilePath.unitSize = 1; missilePath.collisionResult = 0x180;
    player.type = UnitType::Player; player.guid = 42; player.mode = 2; player.flags = 12;
    player.path = &playerPath; playerPath.owner = &player; playerPath.room = &playerRoom;
    playerPath.x = 100u*65536 + 32768; playerPath.y = 99u*65536;
    playerPath.collisionPattern = 1; playerPath.collisionFlag = 0x80;
    playerRoom.firstUnit = &actor; actor.roomNext = &player;
    actor.type = UnitType::Monster; actor.guid = UINT32_MAX; actor.mode = 2; actor.flags = 12;

    MissileScanEvent event{};
    const auto freeze = [&](const Unit* local, int width) {
        FreezeMissileScan(event,missile,local,&anchor,8,1,3,100,101,width);
    };
    freeze(&player,1);
    assert(event.playerRoomIndex == 1 && event.playerRoomInScanList == Proof::Yes &&
        event.playerLinkedInPathRoom == Proof::Yes);
    actor.roomNext = nullptr;
    freeze(&player,1);
    assert(event.playerLinkedInPathRoom == Proof::No);
    actor.roomNext = &actor;
    freeze(&player,1);
    assert(event.playerLinkedInPathRoom == Proof::Unknown);
    actor.roomNext = &player;
    nearby[1] = nullptr; anchor.nearCount = MissileScanRoomLimit+1; nearby[MissileScanRoomLimit] = &playerRoom;
    freeze(&player,1);
    assert(event.playerRoomInScanList == Proof::Unknown);
    anchor.nearCount = 2;
    freeze(&player,1);
    assert(event.playerRoomInScanList == Proof::No);
    nearby[1] = &playerRoom;
    freeze(&player,0);
    assert(event.playerRoomInScanList == Proof::Unknown);
    playerPath.owner = &actor;
    freeze(&player,1);
    assert(event.player.present && !event.playerPath);
    playerPath.owner = &player;
    freeze(nullptr,1);
    assert(!event.player.present && !event.playerPath);
    freeze(&player,1);

    assert(!MissileScanResolverWouldFollow(FreezeMissileScanActor(nullptr)));
    actor.mode = 12;
    assert(!MissileScanResolverWouldFollow(FreezeMissileScanActor(&actor)));
    actor.mode = 2; actor.flags |= 0x10000;
    assert(!MissileScanResolverWouldFollow(FreezeMissileScanActor(&actor)));
    actor.flags = 12;
    assert(MissileScanResolverWouldFollow(FreezeMissileScanActor(&actor)));
    player.mode = 17;
    assert(!MissileScanResolverWouldFollow(FreezeMissileScanActor(&player)));

    lua_State* L = luaL_newstate();
    luaL_openlibs(L);
    Trace::Register(L);
    lua_register(L,"begin",Script::Bind<Trace::Begin>);
    const auto run = [&](const char* code) {
        const int error = luaL_dostring(L,code);
        if (error) std::fprintf(stderr,"%s\n",lua_tostring(L,-1));
        assert(!error);
    };
    run("local t,e=begin(); assert(t==nil and e=='not_in_game'); assert(not pcall(begin,false))");
    Source::game = 22; Source::stock = false;
    run("local t,e=begin(); assert(t==nil and e=='unexpected_scanner_slot')");
    Source::stock = true;
    run("trace=assert(begin()); local t,e=begin(); assert(t==nil and e=='busy')");
    for (uint32_t i = 1; i <= MissileScanTraceCapacity+2; ++i) {
        event.frame = i;
        event.returned = FreezeMissileScanActor(i == 3 ? nullptr : &actor);
        Trace::ring.Append(event);
    }
    missilePath.x = 0; playerPath.x = 0; actor.guid = 0;
    run(R"(
        local rows, cursor, latest, lost = trace:read(0,0)
        assert(#rows==0 and cursor==2 and latest==258 and lost==2)
        rows, cursor, latest, lost = trace:read(0,2)
        assert(#rows==2 and cursor==4 and latest==258 and lost==2)
        local a,b=rows[1],rows[2]
        assert(a.sequence==3 and a.frame==3 and a.game==22 and a.session==1)
        assert(a.missile==99 and a.missile_mode==3 and a.missile_x==100.25 and a.missile_y==101.75)
        assert(a.cell_index==1 and a.cell_count==3 and a.cell_x==100 and a.cell_y==101)
        assert(a.width==1 and a.path_width==1 and a.collision_flags==384)
        assert(a.scan_room_x==10 and a.scan_room_y==20 and a.player_path_room_index==1)
        assert(a.player_path_room_in_scan_list and a.player_linked_in_path_room)
        assert(a.player==42 and a.player_mode==2 and a.player_flags==12 and a.player_x==100.5 and a.player_y==99)
        assert(a.player_collision_pattern==1 and a.player_collision_flag==128)
        assert(a.target_id==nil and a.target_type==nil and a.resolver_would_follow==false)
        assert(b.sequence==4 and b.target_id==4294967295 and b.target_type==1 and b.target_mode==2)
        assert(b.target_flags==12 and b.resolver_would_follow)
        rows,cursor,latest,lost=trace:read(cursor)
        assert(#rows==254 and rows[1].sequence==5 and cursor==latest and latest==258 and lost==0)
        for _,v in ipairs({-1,0.5,0/0,math.huge,"4",259,9007199254740992}) do
            assert(not pcall(trace.read,trace,v))
        end
        for _,v in ipairs({-1,1.5,257,"4"}) do assert(not pcall(trace.read,trace,0,v)) end
        assert(not pcall(trace.read,{},0))
        trace:close(); trace:close()
        local gone,err=trace:read()
        assert(gone==nil and err=='closed')
        old, trace = trace, assert(begin())
        assert(not pcall(trace.read,trace,0))
        rows,cursor,latest,lost = trace:read()
        assert(#rows==0 and cursor==258 and latest==258 and lost==0)
        old=nil
        collectgarbage("collect")
        local t,e=begin()
        assert(t==nil and e=='busy')
    )");
    Source::game = 23;
    run("local t,e=trace:read(); assert(t==nil and e=='stale'); trace=nil; trace=assert(begin())");
    Trace::ring.Append(event);
    run("local rows=trace:read(); assert(#rows==1 and rows[1].game==23 and rows[1].session==3 and rows[1].sequence==259)");
    lua_close(L);
    assert(!Source::installed && Source::installs == 3 && Source::uninstalls == 3);
}

struct SendTraceTestSource {
    inline static uint32_t thread = 7;
    inline static bool stock = true, installed = false;
    inline static int installs = 0, uninstalls = 0;
    inline static Game::SendTraceState state{};
    static uint32_t Thread() { return thread; }
    static bool Install() {
        if (!stock) return false;
        assert(!installed);
        installed = true;
        ++installs;
        return true;
    }
    static void Uninstall() {
        assert(installed);
        installed = false;
        ++uninstalls;
    }
    static void ReadState(Game::SendTraceState& out) { out = state; }
};

static void CheckSendTrace() {
    using namespace Game;
    // The sender's rule (0x478350): 0x3A always goes; skill opcodes within 50 ms,
    // others within 200, are dropped when the new packet's bytes equal the start
    // of the last sent buffer, whatever that packet's own length was.
    uint8_t last[SendBufferSize] = {0x13,1,0,0,0,9,0,0,0};
    const uint8_t interact[] = {0x13,1,0,0,0,9,0,0,0};
    const uint8_t refresh[] = {0x40};
    const uint8_t cast[] = {0x0C,10,0,20,0};
    const uint8_t stat[] = {0x3A,0,0};
    assert(SendWindowMs(0x05) == 50 && SendWindowMs(0x0A) == 50 && SendWindowMs(0x0B) == 200);
    assert(SendWindowMs(0x0C) == 50 && SendWindowMs(0x11) == 50 && SendWindowMs(0x12) == 200);
    assert(SendWindowMs(0x3A) == 0 && SendWindowMs(0x01) == 200);
    assert(SendWouldSuppress(interact,9,last,1199,1000));
    assert(!SendWouldSuppress(interact,9,last,1200,1000));
    last[5] = 8;
    assert(!SendWouldSuppress(interact,9,last,1001,1000));
    std::memcpy(last,cast,sizeof(cast));
    assert(SendWouldSuppress(cast,5,last,1049,1000) && !SendWouldSuppress(cast,5,last,1050,1000));
    last[0] = 0x40; last[1] = 0x77;
    assert(SendWouldSuppress(refresh,1,last,1000,1000));
    last[0] = 0x3A;
    assert(!SendWouldSuppress(stat,1,last,1000,1000));
    // A clock behind the last tick wraps: far outside any window.
    std::memcpy(last,interact,sizeof(interact));
    assert(!SendWouldSuppress(interact,9,last,999,1000));
    assert(SendTraceHash(nullptr,0) == 2166136261u);

    using Source = SendTraceTestSource;
    using Trace = SendTrace<Source>;
    auto& recorder = Trace::recorder;
    lua_State* L = luaL_newstate();
    luaL_openlibs(L);
    Trace::Register(L);
    lua_register(L,"begin",Script::Bind<Trace::Begin>);
    const auto run = [&](const char* code) {
        const int error = luaL_dostring(L,code);
        if (error) std::fprintf(stderr,"%s\n",lua_tostring(L,-1));
        assert(!error);
    };
    // Nothing is recorded unarmed.
    recorder.Enter(7,1,1,interact,9,last,0,0x4785A6,nullptr,0,0);
    recorder.Exit(7);
    Source::stock = false;
    run("local t,e=begin(); assert(t==nil and e=='unexpected_sender_bytes'); assert(not pcall(begin,false))");
    assert(!recorder.Scope().session && !Source::installed);
    Source::stock = true;
    run("trace=assert(begin()); local t,e=begin(); assert(t==nil and e=='busy')");
    const uint32_t frames[] = {0x1000,0x478600,0x2000};
    std::memset(last,0,sizeof(last));
    // A send: reached 0x52AE50, accepted.
    recorder.Enter(7,4,100,interact,9,last,0,0x10,frames,3,0b1011);
    recorder.Clock(7,4000);
    recorder.Reached(7);
    recorder.Transported(7,true);
    recorder.Exit(7);
    // The same bytes three frames later: dropped, never reached.
    std::memcpy(last,interact,sizeof(interact));
    recorder.Enter(7,4,103,interact,9,last,4000,0x4785A6,frames + 1,1,0);
    recorder.Clock(7,4120);
    recorder.Exit(7);
    // Another thread: counted, not recorded; a nested call completes first.
    recorder.Enter(8,4,103,interact,9,last,4000,0x4785A6,nullptr,0,0);
    recorder.Clock(8,1);
    recorder.Exit(8);
    recorder.Enter(7,4,104,refresh,1,last,4000,0x4785A6,nullptr,0,0);
    recorder.Clock(7,4160);
    recorder.Enter(7,4,104,stat,3,last,4000,0x4786BC,nullptr,0,0);
    recorder.Clock(7,4160);
    recorder.Reached(7);
    recorder.Transported(7,false);
    recorder.Exit(7);
    recorder.Reached(7);
    recorder.Exit(7);
    // A packet longer than the bytes kept: hashed whole.
    uint8_t chat[100];
    for (int i = 0; i < 100; ++i) chat[i] = uint8_t(i + 0x15);
    recorder.Enter(7,4,105,chat,100,last,4160,0x478823,nullptr,0,0);
    recorder.Clock(7,4200);
    recorder.Reached(7);
    recorder.Transported(7,true);
    recorder.Exit(7);
    assert(recorder.Counters().attempts == 5 && recorder.Counters().offThread == 1);
    lua_pushnumber(L,double(SendTraceHash(chat,100)));
    lua_setglobal(L,"chat_hash");
    run(R"(
        local rows, cursor, latest, lost = trace:read(0,0)
        assert(#rows==0 and cursor==0 and latest==5 and lost==0)
        rows, cursor, latest, lost = trace:read()
        assert(#rows==5 and cursor==5 and latest==5 and lost==0)
        local a,b,c,d,e=rows[1],rows[2],rows[3],rows[4],rows[5]
        assert(a.sequence==1 and a.session==1 and a.attempt==1 and a.depth==0 and a.game==4 and a.frame==100)
        assert(a.size==9 and a.opcode==0x13 and a.bytes=='130100000009000000' and a.last_bytes=='000000000000000000')
        assert(a.clock==4000 and a.last_tick==0 and a.since_last==4000 and a.window==200)
        assert(a.predicted=='send' and a.decision=='sent' and a.transported==true and not a.truncated)
        assert(a.caller=='C+0x10' and a.stack=='C+0x1000 0x478600 C+0x2000')
        assert(b.predicted=='suppress' and b.decision=='suppressed' and b.transported==nil)
        assert(b.last_bytes==b.bytes and b.since_last==120 and b.stack=='0x478600' and b.caller=='0x4785a6')
        assert(c.attempt==4 and c.depth==1 and c.opcode==0x3A and c.window==0 and c.predicted=='send')
        assert(c.decision=='sent' and c.transported==false and c.bytes=='3a0000' and c.last_bytes=='130100')
        assert(d.attempt==3 and d.depth==0 and d.bytes=='40' and d.last_bytes=='13' and d.decision=='sent')
        assert(d.predicted=='send' and d.transported==false)
        assert(e.truncated and #e.bytes==128 and e.size==100 and e.bytes_hash==chat_hash and e.decision=='sent')
        assert(e.stack=='' and e.caller=='0x478823')
        for _,v in ipairs({-1,0.5,0/0,math.huge,"4",6,9007199254740992}) do
            assert(not pcall(trace.read,trace,v))
        end
        for _,v in ipairs({-1,1.5,513,"4"}) do assert(not pcall(trace.read,trace,0,v)) end
        assert(not pcall(trace.read,{},0))
        assert(not pcall(trace.state,trace,1))
    )");
    Source::state.lastTick = 4200; Source::state.packetsSent = 17; Source::state.bytesSent = 300;
    Source::state.frame = 106; Source::state.game = 4; Source::state.last[0] = 0xAB;
    run(R"(
        local s = assert(trace:state())
        assert(s.session==1 and s.game==4 and s.frame==106 and s.last_tick==4200)
        assert(s.packets_sent==17 and s.bytes_sent==300 and s.attempts==5 and s.off_thread==1 and s.overflow==0)
        assert(#s.last_buffer==1024 and s.last_buffer:sub(1,4)=='ab00')
    )");
    // Deeper nesting than is followed: counted, and the stack unwinds whole.
    for (uint32_t i = 0; i < SendTraceDepth + 2; ++i) recorder.Enter(7,4,107,refresh,1,last,0,1,nullptr,0,0);
    for (uint32_t i = 0; i < SendTraceDepth + 2; ++i) recorder.Exit(7);
    recorder.Exit(7);
    assert(recorder.Counters().overflow == 2);
    // The ring keeps the last SendTraceCapacity rows; older ones are counted lost.
    for (uint32_t i = 0; i < SendTraceCapacity; ++i) {
        recorder.Enter(7,4,200 + i,refresh,1,last,0,1,nullptr,0,0);
        recorder.Exit(7);
    }
    run(R"(
        local rows, cursor, latest, lost = trace:read(5)
        assert(latest==4105 and lost==4 and #rows==512 and rows[1].sequence==10 and cursor==521)
        rows, cursor, latest, lost = trace:read(4100)
        assert(#rows==5 and cursor==4105 and lost==0 and rows[5].frame==4295)
        assert(rows[5].clock==nil and rows[5].since_last==nil)
        trace:close(); trace:close()
        local gone,err=trace:read()
        assert(gone==nil and err=='closed')
        gone,err=trace:state()
        assert(gone==nil and err=='closed')
        old, trace = trace, assert(begin())
        assert(not pcall(trace.read,trace,0))
        rows,cursor,latest,lost = trace:read()
        assert(#rows==0 and cursor==4105 and latest==4105 and lost==0)
        old=nil
        collectgarbage("collect")
        local t,e=begin()
        assert(t==nil and e=='busy')
    )");
    // A new session starts its own counters; a dropped handle disarms it.
    assert(recorder.Counters().attempts == 0);
    run("trace=nil; collectgarbage('collect'); trace=assert(begin()); trace=nil; collectgarbage('collect')");
    assert(!recorder.Scope().session);
    lua_close(L);
    assert(!Source::installed && Source::installs == 3 && Source::uninstalls == 3);
}

static void CheckMissileCollisionProbe() {
    using namespace Game;
    struct Fixture {
        MissilePathSnapshot path{};
        DynamicPath native{};
        MissileFrameData timer{};
        MissilesTxt row{};
        Level level{};
        Room2 room2{};
        Room1 anchor{}, east{};
        CollisionGrid westGrid{}, eastGrid{};
        uint16_t cell{};
        uint16_t widthFlags = 0x180;
        int captures = 0, widthReads = 0, crossEdgeReads = 0, eastWidthReads = 0;
        bool clearOnCapture = false, noRoom = false, blockEast = false, crossTwoCells = false;
    } fixture;
    fixture.path.gameId = 7; fixture.path.frame = 1947; fixture.path.id = 1950; fixture.path.area = 21;
    fixture.path.x = (15u << 16) + 49152; fixture.path.y = (20u << 16) + 32768;
    fixture.path.missileFrame = 7; fixture.path.mode = 3; fixture.path.clientDo = 1;
    fixture.path.pathFlags = 0x60030; fixture.path.pathCount = 1; fixture.path.points[0] = {17,20};
    fixture.path.ownerAvailable = true; fixture.path.ownerType = UnitType::Monster; fixture.path.ownerGuid = 115;
    fixture.path.directionX = 4096; fixture.path.velocity = 2048; fixture.path.stepScale = 1024;
    fixture.anchor.x = 10; fixture.anchor.y = 18; fixture.anchor.width = 6; fixture.anchor.height = 5;
    fixture.level.id = 21; fixture.room2.level = &fixture.level; fixture.anchor.room2 = &fixture.room2;
    fixture.east = fixture.anchor; fixture.east.x = 16;
    fixture.westGrid = {10,18,6,5,{},&fixture.cell}; fixture.eastGrid = fixture.westGrid; fixture.eastGrid.x = 16;
    fixture.anchor.collision = &fixture.westGrid; fixture.east.collision = &fixture.eastGrid;
    fixture.native.room = &fixture.anchor;
    fixture.native.unitSize = 1; fixture.native.moveCollisionMask = 0x184;
    fixture.native.collisionFlag = 0x40; fixture.native.collisionResult = 0x100;
    fixture.timer.activateFrame = 8;
    fixture.row.clientCol = 1; fixture.row.collideKill = 1; fixture.row.clientSourceTown = 4;

    lua_State* L = luaL_newstate();
    luaL_openlibs(L);
    lua_pushlightuserdata(L,&fixture);
    lua_pushcclosure(L,+[](lua_State* L) {
        static constexpr auto binding = +[](lua_State* L) {
            auto* f = static_cast<Fixture*>(lua_touserdata(L,lua_upvalueindex(1)));
            return ReadAndPushMissileCollision(L,[f](uint32_t id,MissilePathSnapshot& snapshot,MissileCollisionEvidence& out,
                MissileTerrainPrefix* terrain) -> const char* {
                ++f->captures;
                if (id != f->path.id) return "missile_unavailable";
                snapshot = f->path;
                CaptureMissileCollision(snapshot,f->native,f->row,f->timer,
                    [f](const Room1* anchor,int x,int) -> std::optional<const Room1*> {
                        assert(anchor == &f->anchor || anchor == &f->east);
                        if (anchor == &f->east && x == 15) ++f->crossEdgeReads;
                        if (f->noRoom) return static_cast<const Room1*>(nullptr);
                        return x < 16 ? &f->anchor : &f->east;
                    },[f](const Room1* anchor,int x,int y,int width,uint16_t mask) {
                        assert((x == 16 && anchor == &f->anchor) ||
                            (x == 17 && anchor == (f->crossTwoCells ? &f->anchor : &f->east)));
                        assert((y == 20 || y == 21) && width == f->native.unitSize && mask == 0x184);
                        ++f->widthReads;
                        if (anchor == &f->east) ++f->eastWidthReads;
                        if (x == 17 && f->blockEast) return uint16_t(4);
                        return f->widthFlags;
                    },out,terrain);
                out.ownerChecked = true;
                if (f->clearOnCapture) {
                    f->path = {}; f->native = {}; f->anchor = {}; f->east = {}; f->row = {}; f->timer = {};
                }
                return nullptr;
            });
        };
        return Script::Bind<binding>(L);
    },1);
    lua_setglobal(L,"missile_collision");
    assert(!luaL_dostring(L,R"lua(
        assert(not pcall(missile_collision,'1950') and not pcall(missile_collision,1950.5))
        for _,v in ipairs{-1,17,1.5,'1',false,math.huge,0/0,{}} do
            assert(not pcall(missile_collision,1950,v))
        end
    )lua"));
    assert(fixture.captures == 0);
    assert(!luaL_dostring(L,R"lua(
        local missing, why = missile_collision(1951)
        assert(missing == nil and why == 'missile_unavailable')
        local s, e = missile_collision(1950)
        assert(s.game_id == 7 and s.frame == 1947 and s.owner == 115 and s.x == 15.75 and s.y == 20.5)
        assert(e.width == 1 and e.move_mask == 0x184 and e.presence_flag == 0x40 and e.prior_collision_flags == 0x100)
        assert(e.activate_frame == 8 and e.client_col == 1 and e.collide_kill == 1 and e.clt_src_town == 4)
        assert(e.town_allowed == false and e.owner_loaded == false and e.owner_room_present == nil)
        assert(e.status == 'geometry_allows' and e.kinematic_status == 'horizon' and e.to_x == 16.25 and e.to_y == 20.5)
        assert(e.anchor_room.x == 10 and e.destination.resolved and e.destination.room.x == 16)
        assert(#e.samples == 1 and e.samples[1].x == 16 and e.samples[1].y == 20 and e.samples[1].flags == 0x180)
        assert(e.accumulated_flags == 0x180 and e.saved_cells == 1)
    )lua"));
    fixture.native.unitSize = 2;
    assert(!luaL_dostring(L,"local _,e=missile_collision(1950); assert(e.status=='geometry_allows')"));
    assert(fixture.crossEdgeReads == 1);
    fixture.native.unitSize = 3;
    assert(!luaL_dostring(L,R"lua(
        local _,e=missile_collision(1950)
        assert(e.status=='evidence_unavailable' and #e.samples==1 and e.samples[1].flags==nil and e.destination==nil)
    )lua"));
    assert(fixture.widthReads == 2);
    fixture.native.unitSize = 1;
    fixture.native.moveCollisionMask = 0x80;
    assert(!luaL_dostring(L,"local _,e=missile_collision(1950); assert(e.status=='unsupported_collision_state' and #e.samples==0)"));
    fixture.native.moveCollisionMask = 0x184;
    const int parityReads = fixture.widthReads;
    assert(!luaL_dostring(L,R"lua(
        local function same(a,b)
            if type(a)~='table' or type(b)~='table' then return a==b end
            for k,v in pairs(a) do if not same(v,b[k]) then return false end end
            for k in pairs(b) do if a[k]==nil then return false end end
            return true
        end
        assert(select('#',missile_collision(1950))==2 and select('#',missile_collision(1950,nil))==2)
        assert(select('#',missile_collision(1951,16))==2)
        local missing, why = missile_collision(1951,16)
        assert(missing==nil and why=='missile_unavailable')
        local raw,legacy=missile_collision(1950)
        local s,e,p=missile_collision(1950,0)
        assert(same(raw,s) and same(legacy,e) and p.status=='horizon' and #p.steps==0 and p.stop_offset==nil)
        s,e,p=missile_collision(1950,1)
        assert(same(raw,s) and same(legacy,e) and p.conditional and p.requested_frames==1)
        assert(p.status=='horizon' and #p.steps==1 and p.steps[1].frame_offset==1)
        assert(p.steps[1].x==e.to_x and p.steps[1].y==e.to_y and p.steps[1].accumulated_flags==e.accumulated_flags)
        local cells=p.steps[1].crossed_cells
        assert(#cells==1 and cells[1].x==e.samples[1].x and cells[1].y==e.samples[1].y)
        s,e,p=missile_collision(1950,16)
        assert(same(legacy,e) and p.status=='unsupported_room_transition' and p.stop_offset==2 and #p.steps==1)
    )lua"));
    assert(fixture.widthReads == parityReads+6 && fixture.eastWidthReads == 0);

    fixture.path.pathFlags |= 1;
    assert(!luaL_dostring(L,R"lua(
        local _,e,p=missile_collision(1950,16)
        assert(e.anchor_room.x==10 and e.destination.room.x==16)
        assert(p.status=='path_end' and p.stop_offset==4 and #p.steps==4)
        assert(p.steps[2].x==16.75 and p.steps[2].accumulated_flags==0 and p.steps[2].area==21)
        assert(p.steps[3].x==17.25 and p.steps[4].x==17.5)
        assert(#p.steps[1].crossed_cells==1 and #p.steps[2].crossed_cells==0)
        local cells=p.steps[3].crossed_cells
        assert(#cells==1 and cells[1].x==17 and cells[1].y==20 and #p.steps[4].crossed_cells==0)
    )lua"));
    assert(fixture.eastWidthReads == 1);
    const int readsBeforeTwo = fixture.widthReads;
    fixture.crossTwoCells = true;
    fixture.path.velocity = 8192;
    assert(!luaL_dostring(L,R"lua(
        local _,e,p=missile_collision(1950,1)
        local cells=p.steps[1].crossed_cells
        assert(#cells==2 and #e.samples==2)
        assert(cells[1].x==16 and cells[1].y==20 and cells[2].x==17 and cells[2].y==20)
    )lua"));
    assert(fixture.widthReads == readsBeforeTwo+2);
    fixture.path.velocity = 2048;
    fixture.crossTwoCells = false;
    fixture.blockEast = true;
    assert(!luaL_dostring(L,R"lua(
        local _,e,p=missile_collision(1950,16)
        assert(e.status=='geometry_allows' and p.status=='grid_blocked' and p.stop_offset==3 and p.stop_flags==4)
        assert(#p.steps==2 and p.steps[2].x==16.75)
    )lua"));
    fixture.blockEast = false;
    fixture.native.unitSize = 2;
    assert(!luaL_dostring(L,R"lua(
        local _,e,p=missile_collision(1950,3)
        assert(e.status=='geometry_allows' and p.status=='unsupported_collision_state' and p.stop_offset==1 and #p.steps==0)
    )lua"));
    fixture.native.unitSize = 1;
    fixture.path.y += 16384;
    fixture.path.directionX = fixture.path.directionY = 2896;
    fixture.path.points[0] = {17,22};
    assert(!luaL_dostring(L,R"lua(
        local _,e,p=missile_collision(1950,1)
        assert(#e.samples==1 and e.samples[1].x==16 and e.samples[1].y==21)
        assert(p.status=='horizon' and #p.steps==1 and p.steps[1].x==e.to_x and p.steps[1].y==e.to_y)
        local cells=p.steps[1].crossed_cells
        assert(#cells==1 and cells[1].x==16 and cells[1].y==21)
    )lua"));
    fixture.path.y -= 16384;
    fixture.path.directionX = 4096; fixture.path.directionY = 0;
    fixture.path.points[0] = {17,20};
    const int readsBeforeMissingFlag = fixture.widthReads;
    fixture.path.pathFlags &= ~Class195SaveCells;
    assert(!luaL_dostring(L,R"lua(
        local _,e,p=missile_collision(1950,2)
        assert(e.kinematic_status=='unsupported_state' and p.status=='unsupported_state' and #p.steps==0)
    )lua"));
    assert(fixture.widthReads == readsBeforeMissingFlag);
    fixture.path.pathFlags |= Class195SaveCells;
    fixture.path.missileFrame = 2;
    assert(!luaL_dostring(L,"local _,e,p=missile_collision(1950,16); assert(p.status=='lifetime_end' and p.stop_offset==2 and #p.steps==2)"));
    fixture.path.missileFrame = 0;
    assert(!luaL_dostring(L,"local _,e=missile_collision(1950); assert(e.status=='no_modeled_step' and e.kinematic_status=='lifetime_end' and e.to_x==nil)"));
    fixture.path.missileFrame = 7;
    fixture.path.x = 15u << 16;
    fixture.noRoom = true;
    assert(!luaL_dostring(L,R"lua(
        local _,e,p=missile_collision(1950,3)
        assert(e.status=='room_rejected' and e.destination.resolved==false and #e.samples==0)
        assert(p.status=='room_rejected' and p.stop_offset==1 and #p.steps==0)
    )lua"));
    fixture.path.x += 49152;
    fixture.widthFlags = 0x27;
    assert(!luaL_dostring(L,R"lua(
        local _,e,p=missile_collision(1950,3)
        assert(e.status=='grid_blocked' and p.status=='room_rejected' and p.stop_offset==1 and p.stop_flags==0x27)
    )lua"));
    fixture.noRoom = false;
    fixture.east.collision = nullptr;
    assert(!luaL_dostring(L,R"lua(
        local _,e,p=missile_collision(1950,3)
        assert(e.status=='grid_blocked' and p.status=='evidence_unavailable' and p.stop_offset==1 and p.stop_flags==0x27)
    )lua"));
    fixture.east.collision = &fixture.eastGrid;
    fixture.widthFlags = 0x180;
    fixture.clearOnCapture = true;
    assert(!luaL_dostring(L,R"lua(
        local s,e,p=missile_collision(1950,2)
        collectgarbage('collect')
        assert(s.frame==1947 and s.points[1].x==17 and e.to_x==16.25 and e.anchor_room.x==10)
        assert(e.status=='geometry_allows' and p.status=='horizon' and p.steps[2].x==16.75 and p.steps[2].area==21)
        assert(p.steps[1].crossed_cells[1].x==16 and #p.steps[2].crossed_cells==0)
    )lua"));
    assert(fixture.native.room == nullptr);
    // Stock kinematics requires the save bit. Verify the serializer's
    // missing-vs-empty contract without admitting a new live path state.
    MissileTerrainPrefix shape{};
    shape.requestedFrames = shape.count = 2;
    shape.steps[1].crossedCellCount = 0;
    PushMissileTerrainPrefix(L,shape);
    lua_setglobal(L,"crossed_shape");
    assert(!luaL_dostring(L,R"lua(
        assert(crossed_shape.steps[1].crossed_cells==nil)
        assert(type(crossed_shape.steps[2].crossed_cells)=='table' and #crossed_shape.steps[2].crossed_cells==0)
    )lua"));
    lua_close(L);
}

static void CheckRepairQuote() {
    using namespace Game;
    Inventory inventory{};
    InventoryGrid grid{};
    Unit boots{}, bow{}, ring{}, full{}, gloves{};
    Unit* cells[13]{};
    cells[0] = &boots;
    cells[4] = &bow;
    cells[6] = &ring;
    cells[9] = &full;
    cells[12] = &gloves;
    boots.guid = UINT32_MAX;
    bow.guid = 79;
    ring.guid = 19;
    full.guid = 11;
    gloves.guid = 14;
    inventory.signature = 0x01020304;
    inventory.grids = &grid;
    inventory.gridCount = 1;
    grid.width = 13;
    grid.height = 1;
    lua_State* L = luaL_newstate();
    luaL_openlibs(L);
    int calls = 0;
    auto quote = [&] {
        return ReadAndPushRepairQuote(L, &inventory,
            [&] { ++calls; return 72; },
            [&](Unit* item) { return item != &ring; },
            [&](Unit* item) { assert(item != &ring); return item != &bow; },
            [&](Unit* item) { assert(item != &bow); return item == &gloves ? 8 : 20; },
            [&](Unit* item, int stat, uint32_t layer) {
                assert(stat == 72 && layer == 0);
                return item == &full ? 20 : 1;
            });
    };
    assert(quote() == 2 && lua_isnil(L, -2) && calls == 0);
    lua_pop(L, 2);
    grid.cells = cells;
    grid.width = 12;
    assert(quote() == 2 && lua_isnil(L, -2) && calls == 0);
    lua_pop(L, 2);
    grid.width = 13;
    assert(quote() == 2 && lua_tointeger(L, -2) == 72 && calls == 1);
    boots.guid = 0;
    grid.cells = nullptr;
    lua_setglobal(L, "worn");
    assert(!luaL_dostring(L, R"lua(
        assert(worn[4294967295] == 20 and worn[14] == 8)
        assert(worn[11] == nil and worn[19] == nil and worn[79] == nil)
    )lua"));
    lua_close(L);
}

static void CheckInventorySlots() {
    using namespace Game;
    Inventory inventory{};
    Unit player{}, vendor{}, belt{}, ground{}, cursor{};
    ItemData beltData{}, groundData{};
    StaticPath path{};
    uint8_t txt[0x111]{};
    std::memcpy(txt + 0x80, "hp1 ", 4);
    txt[0x10F] = 1;
    txt[0x110] = 2;
    player.inventory = vendor.inventory = &inventory;
    inventory.firstItem = &belt;
    inventory.cursorItem = &cursor;
    belt.type = ground.type = cursor.type = UnitType::Item;
    belt.guid = UINT32_MAX;
    belt.classId = 50;
    belt.mode = 2;
    belt.data = &beltData;
    belt.path = &path;
    beltData.nextInInventory = &ground;
    beltData.page = 255;
    path.x = 7;
    ground.guid = 42;
    ground.mode = 3;
    ground.data = &groundData;
    ground.path = &path;
    cursor.guid = 43;
    cursor.classId = 50;
    cursor.mode = 4;
    cursor.path = &path; // Data is required even when a path is present.

    lua_State* L = luaL_newstate();
    luaL_openlibs(L);
    const auto readPlayer = [&] { return &player; };
    const auto readTxt = [&](uint32_t id) -> const uint8_t* { return id == 50 ? txt : nullptr; };
    assert(ReadAndPushInventorySlots(L, readPlayer, readTxt) == 1);
    lua_setglobal(L, "before");
    path.x = 8;
    inventory.cursorItem = nullptr;
    assert(ReadAndPushInventorySlots(L, readPlayer, readTxt) == 1);
    lua_setglobal(L, "after");
    assert(!luaL_dostring(L, R"lua(
        assert(#before == 3 and #after == 2 and after[1].grid_x == 8)
        local expected = {
            {id=4294967295, type_id=4, class_id=50, mode=2, location='belt',
             page=255, grid_x=7, grid_y=0, code='hp1', width=1, height=2},
            {id=42, type_id=4, class_id=0, mode=3, location='ground', page=0},
            {id=43, type_id=4, class_id=50, mode=4, location='cursor', code='hp1', width=1, height=2},
        }
        for i, row in ipairs(before) do
            for k, v in pairs(expected[i]) do assert(row[k] == v) end
            for k, v in pairs(row) do assert(expected[i][k] == v) end
        end
    )lua"));

    groundData.nextInInventory = &belt;
    inventory.cursorItem = &cursor;
    assert(VisitInventoryItems(&player, &vendor, [&](const Unit* item, int index) {
        assert(item == (index % 2 == 0 ? &belt : &ground));
    }) == 1024); // A vendor has no player cursor row, even after a capped list.
    assert(VisitInventoryItems(&player, &player, [&](const Unit* item, int index) {
        if (index == 1024) assert(item == &cursor);
    }) == 1025);
    player.inventory = nullptr;
    assert(ReadAndPushInventorySlots(L, readPlayer, readTxt) == 1 && lua_objlen(L, -1) == 0);
    lua_close(L);
}

int main() {
    {
        using namespace ScriptLogPipe;
        LONG grid = 2;
        assert(Writer().Stop(&grid) == StopState::Unavailable && grid == 0);
        assert(ReadStop(0,0,50) == StopState::Unavailable);
        assert(ReadStop(0,100,2100) == StopState::Running);
        assert(ReadStop(0,100,2101) == StopState::Unavailable);
        assert(ReadStop(0,0xfffffff0u,15) == StopState::Running);
        assert(ReadStop(1,100,2101) == StopState::Requested);
    }
    {
        uint8_t txt[0x1B4]{};
        Game::ShrineTxtPrefix effect{15};
        Game::ShrineDataPrefix data{txt, {}, &effect};
        Game::Unit object{};
        object.type = Game::UnitType::Object;
        object.data = &data;
        assert(Game::ShrineCode(&object) == -1);
        txt[0x167] = 1;
        txt[0x1B3] = 2;
        assert(Game::ShrineCode(&object) == 15);
        data.shrine = nullptr;
        assert(Game::ShrineCode(&object) == -1);
    }
    CheckInventorySlots();
    CheckRepairQuote();
    CheckCoordinateMove();
    CheckBoltArrivals();
    CheckMissilePath();
    CheckMissileKinematics();
    CheckPlayerPathKinematics();
    CheckMonsterMotion();
    CheckMissileStepCollision();
    CheckMissilePlayerScan();
    CheckMissileScanTrace();
    CheckSendTrace();
    CheckMissileCollisionProbe();
    {
        int16_t raw[0x1A8 / 2]{};
        auto* bytes = reinterpret_cast<uint8_t*>(raw);
        int32_t levels[3 * (0x78 / 4)]{};
        bytes[0x0F] = 0x11;
        const int scales[] = {151,202,353,404,555,606};
        for (int d = 0; d < 3; ++d) {
            raw[0x0AA / 2 + d] = d == 0 ? -5 : d == 1 ? 1 : 99;
            raw[0x0B0 / 2 + d] = int16_t(3 + d);
            raw[0x0B6 / 2 + d] = int16_t(7 + d);
            raw[0x0D4 / 2 + d] = int16_t(11 + d);
            for (int i = 0; i < 6; ++i) raw[(0x144 + i * 6) / 2 + d] = int16_t((i - 2) * 40 + d);
            for (int i : {d,d + 3}) {
                levels[d * (0x78 / 4) + 0x30 / 4 + i] = scales[i];
                levels[d * (0x78 / 4) + 0x60 / 4 + i] = scales[5 - i];
            }
        }
        const int classic[][3] = {{4,10,66},{8,16,66},{17,31,52}};
        const int expansion[][3] = {{12,28,38},{22,44,24},{30,54,19}};
        for (int d = 0; d < 3; ++d) {
            const int level = Game::MonStatsClassLevel(bytes,d);
            assert(level==(d == 0 ? -5 : d == 1 ? 1 : 99));
            for (bool expanded : {false,true}) {
                const auto* column = Game::MonLvlColumn(levels,3,level,d,expanded);
                const auto value = Game::ReadMonStatsValue(bytes,level,d,column);
                const auto& expected = expanded ? expansion[d] : classic[d];
                assert(value.level==level && value.ranged);
                assert(value.minLife==expected[0] && value.maxLife==expected[1] && value.experience==expected[2]);
                for (int i = 0; i < 6; ++i) assert(value.resist[i]==(i - 2) * 40 + d);
            }
        }
        bytes[0x0C] = 0x04; // noRatio: ignore the nonzero column.
        bytes[0x0F] = 0x01;
        const auto value = Game::ReadMonStatsValue(bytes,1,1,Game::MonLvlColumn(levels,3,1,1,true));
        assert(value.minLife==4 && value.maxLife==8 && value.experience==12 && !value.ranged);
        bytes[0x0C] = 0;
        const auto unavailable = Game::ReadMonStatsValue(bytes,1,1,Game::MonLvlColumn(nullptr,0,1,1,true));
        assert(unavailable.minLife==4 && unavailable.maxLife==8 && unavailable.experience==12);

        lua_State* L = luaL_newstate();
        luaL_openlibs(L);
        lua_newtable(L);
        Game::SetMonStatsValueFields(L,value);
        lua_setglobal(L,"record");
        assert(!luaL_dostring(L,R"lua(
            assert(record.level == 1 and record.min_life == 4 and record.max_life == 8 and record.experience == 12)
            assert(record.ranged == false and record.threat == nil and record.swings == nil)
            local count = 0
            for _ in pairs(record) do count = count + 1 end
            assert(count == 6)
            for i, key in ipairs{'physical','magic','fire','lightning','cold','poison'} do
                assert(record.resist[key] == (i - 3) * 40 + 1)
            end
        )lua"));
        lua_close(L);
    }
    CheckSafeSpotJobs();
    CheckExploreJobs();
    CheckDetourJobs();
    CheckRetreatJobs();
    CheckRetreatLeg();
    CheckArrivalContactLegs();
    CheckLevelExitCapture();
    CheckMapCache();
    CheckPendingGridMerge();
    CheckLevelRoutePhases();
    CheckRetainedGoalRoute();
    CheckTimedLevelRouteWork();
    CheckRouteObservation();
    {
        using namespace ScriptMap;
        LevelPathFrameGate gate;
        assert(gate.Take(1,0) && !gate.Take(1,0) && gate.Take(1,1) && !gate.Take(1,1) && gate.Take(2,1));
        const LevelPathAnchor original{1,7,10,2,{101,203}};
        assert(original == LevelPathAnchor({1,7,10,2,{101,203}}));
        for (auto stale : {LevelPathAnchor{2,7,10,2,{101,203}}, LevelPathAnchor{1,8,10,2,{101,203}},
            LevelPathAnchor{1,7,11,2,{101,203}}, LevelPathAnchor{1,7,10,3,{101,203}}, LevelPathAnchor{1,7,10,2,{102,203}}})
            assert(!(original == stale));
        bool stale = false;
        assert(CheckLevelPathAnchor(original,original,stale));
        auto revised = original; ++revised.revision;
        assert(!CheckLevelPathAnchor(original,revised,stale) && stale);
        assert(!CheckLevelPathAnchor(original,original,stale)); // a stale job cannot resume
        assert(std::string(LevelPathStatus(LevelRouteStatus::Exhausted)) == "exhausted");
        assert(std::string(LevelPathStatus(LevelRouteStatus::Limit)) == "limit");
        lua_State* L = luaL_newstate();
        luaL_openlibs(L);
        lua_register(L,"level_route",Script::Bind<RouteFixtureBinding<false>>);
        lua_register(L,"point_route",Script::Bind<RouteFixtureBinding<true>>);
        lua_register(L,"async_point_options",Script::Bind<GoalReuseOptionsFixtureBinding<RouteOptionsKind::AsyncPoint>>);
        lua_register(L,"async_level_options",Script::Bind<GoalReuseOptionsFixtureBinding<RouteOptionsKind::AsyncLevel>>);
        lua_register(L,"level_options",Script::Bind<GoalReuseOptionsFixtureBinding<RouteOptionsKind::Level>>);
        lua_register(L,"level_work",Script::Bind<LevelPathWorkFixtureBinding>);
        assert(!luaL_dostring(L,R"lua(
            local path=level_route(2)
            assert(#path==1 and path[1].x==110 and path[1].y==203)
            assert(path.length==10 and path.distance==9 and path.start_x==101 and path.start_y==203)
            assert(path.end_x==110 and path.end_y==203)
            local short=level_route(2,{step=2})
            assert(#short==5 and short[1].x==103 and short[4].x==109 and short[5].x==110 and short.distance==9)
            local point=point_route(110.75,203.25,{levels={1,2}, step=2})
            assert(#point==#short and point.end_x==110 and point.end_y==203 and point.length==short.length)
            assert(point.start_x==101 and point.start_y==203 and point.distance==9)
            for i=1,#short do assert(point[i].x==short[i].x and point[i].y==short[i].y) end
            local in_place=point_route(101.75,203.25)
            assert(#in_place==0 and in_place.length==1 and in_place.distance==0 and in_place.end_x==101)
            local around_point,point_detour=point_route(110,203,{avoid={{x=105.5,y=203.5,radius=1}}})
            assert(point_detour and around_point.end_x==110 and around_point.distance>9)
            local soft, escaped=point_route(110,203,{avoid_cost=8,avoid={{x=105,y=203,radius=1}}})
            assert(escaped and soft.end_x==110 and soft.distance>9)
            local graded={avoid_cost=8,avoid={{x=105.5,y=203.5,radius=1,exposure=0.1}}}
            local inside,avoided=point_route(110,203,graded)
            assert(not avoided and inside.distance==9)
            graded.avoid[1].exposure=3
            local outside,clear=point_route(110,203,graded)
            assert(clear and outside.distance>9)
            for _,v in ipairs{false,0,-1,25.6,'3',math.huge,0/0} do
                graded.avoid[1].exposure=v
                assert(not pcall(async_point_options,110,203,graded))
                assert(not pcall(level_route,2,graded))
            end
            graded.avoid[1].exposure,graded.avoid_cost=1,nil
            assert(not pcall(point_route,110,203,graded))
            for _,cost in ipairs{true,1,0,-1,2.5,'3',math.huge} do
                assert(not pcall(async_point_options,110,203,{avoid_cost=cost}))
                assert(not pcall(level_route,2,{avoid_cost=cost}))
            end
            for _,opts in ipairs({{levels=false},{levels={[2]=2}},{levels={'1',2}},{levels={1,2.5}},
                {levels={1,2,extra=3}},{avoid=false},{step=1}}) do
                assert(not pcall(point_route,110,203,opts))
            end
            assert(not pcall(level_route,2,{levels={1,2}}))
            assert(async_point_options(110,203,{reuse_goal=true}))
            assert(select(3,async_point_options(110,203))==0)
            assert(select(3,async_point_options(110,203,{follow_steps=64}))==64)
            assert(select(3,async_level_options(2,{follow_steps=12}))==12)
            assert(not pcall(async_level_options,2,{reuse_goal=true}))
            assert(not pcall(level_options,2,{follow_steps=1}))
            assert(not pcall(point_route,110,203,{follow_steps=1}))
            for _,v in ipairs({-1,65,true,0.5,'1'}) do
                assert(not pcall(async_point_options,110,203,{follow_steps=v}))
                assert(not pcall(async_level_options,2,{follow_steps=v}))
            end
            assert(not async_point_options(110,203,{reuse_goal=false}) and not async_point_options(110,203))
            local reuse, zones=async_point_options(110,203,{reuse_goal=true,avoid={{x=102,y=203,radius=0}}})
            assert(reuse and zones==0)
            for _,value in ipairs{1,'true',{}} do
                assert(not pcall(async_point_options,110,203,{reuse_goal=value}))
            end
            for _,value in ipairs{true,false} do
                assert(not pcall(point_route,110,203,{reuse_goal=value}))
                assert(not pcall(level_route,2,{reuse_goal=value}))
                assert(not pcall(level_options,2,{reuse_goal=value}))
            end
            for _,x in ipairs({math.huge,0/0,2147483647,-2147483648,'110'}) do
                assert(not pcall(point_route,x,203))
            end
            assert(level_route(2,{avoid={}}).end_x==110)
            assert(level_route(2,{avoid={{x=101.5,y=203.5,radius=50}}}).end_x==110)
            local around,detour=level_route(2,{avoid={{x=105.5,y=203.5,radius=1}}})
            assert(detour and around.start_x==101 and around.end_x==110 and around.distance>9)
            for _,opts in ipairs({false,{avoid=false},{avoid={[2]={x=1,y=2,radius=3}}},
                {avoid={{x='1',y=2,radius=3}}},{avoid={{x=math.huge,y=2,radius=3}}},
                {avoid={{x=1,y=2,radius=0/0}}},{avoid={{x=1,y=2,radius=-1}}},
                {step=1},{step=2.5},{step='15'},{step=math.huge}}) do
                assert(not pcall(level_route,2,opts))
            end
            local many={}; for i=1,64 do many[i]={x=101.5,y=203.5,radius=0} end
            assert(level_route(2,{avoid=many}).end_x==110)
            many[65]=many[1]; assert(not pcall(level_route,2,{avoid=many}))
            assert(level_work({})==256 and level_work({},0)==0 and level_work({},1024)==1024)
            for _,work in ipairs({-1,65537,0.5,false,'256',math.huge}) do
                assert(not pcall(level_work,{},work))
            end
            local work,ms=level_work({},nil,1.25)
            assert(work==256 and ms==1.25)
            work,ms=level_work({},1024,nil); assert(work==1024 and ms==nil)
            work,ms=level_work({},0,0); assert(work==0 and ms==0)
            work,ms=level_work({},256,16); assert(work==256 and ms==16)
            for _,bad in ipairs({-1,16.01,0/0,math.huge,-math.huge,false,'1',{}}) do
                assert(not pcall(level_work,{},0,bad))
            end
            assert(level_work({},65536)==65536)
            assert(not pcall(level_work,{},65537,0))
        )lua"));
        lua_close(L);
    }
    {
        lua_State* L = luaL_newstate();
        luaL_openlibs(L);
        lua_register(L,"projection_fixture",Script::Bind<ProjectionFixtureBinding>);
        if (luaL_dofile(L,CHARON_SOURCE_DIR "/tests/script_projection.lua")) {
            std::fprintf(stderr,"projection binding checks: %s\n",lua_tostring(L,-1));
            assert(false);
        }
        lua_close(L);
    }
    {
        using namespace ScriptMap;
        ArrivalSourceDetails source;
        assert(CaptureOrdinaryGeometry(nullptr,source) && !source.geometryAvailable);
        Game::MonStats2Geometry geometry = {};
        for (int size : {-128,-1,0,127}) {
            geometry.sizeX = int8_t(size); geometry.meleeRange = 254;
            assert(bool(CaptureOrdinaryGeometry(&geometry,source)) == (size < 0));
            assert(source.sizeX == size && source.resolvedRange == 254 && source.geometryAvailable == (size >= 0));
        }
        geometry.meleeRange = 0xFF;
        assert(CaptureOrdinaryGeometry(&geometry,source) && !source.geometryAvailable && source.resolvedRange == 255);
        geometry.sizeX = 2; geometry.meleeRange = 0;
        assert(!CaptureOrdinaryGeometry(&geometry,source));
        geometry.sizeX = -1; geometry.meleeRange = 255;
        assert(source.geometryAvailable && source.sizeX == 2 && source.resolvedRange == 0);

        lua_State* L = luaL_newstate();
        luaL_openlibs(L);
        lua_register(L,"contact_options",Script::Bind<ArrivalContactOptionsBinding>);
        lua_register(L,"contact_retreat",Script::Bind<ContactRetreatFixtureBinding>);
        assert(!luaL_dostring(L,
            "assert(contact_options{}==false and contact_options{contact=false,monsters={{x=1,y=2,speed=3}}}==false) "
            "assert(contact_options{contact=true,monsters={{id=0},{id=4294967295}}} and contact_options{contact=true}) "
            "assert(contact_options{contact=true,monsters={{id=0},{id=4294967295,assumed_speed=2.5}}}) "
            "assert(not pcall(contact_options,{monsters={{id=0,assumed_speed=2}}})) "
            "for _,v in ipairs({0,1,'true',{},function() end}) do assert(not pcall(contact_options,{contact=v})) end "
            "for _,s in ipairs({{x=1,y=2,speed=3},{id=1,x=1},{id=1,y=2},{id=1,speed=3}, "
            "{assumed_speed=1},{id=1,assumed_speed='2'},{id=1,assumed_speed=false},{id=1,assumed_speed=0}, "
            "{id=1,assumed_speed=-1},{id=1,assumed_speed=0/0},{id=1,assumed_speed=math.huge},{id=1,assumed_speed=2,x=3}, "
            "{id=1,size_x=2},{id=1,resolved_range=0},{id=1,melee_range=0},{id=1,[1]=1}, "
            "{id=1,['id'..string.char(0)..'bad']=2}}) do "
            "assert(not pcall(contact_options,{contact=true,monsters={{id=2},s}})) end "
            "local a=contact_retreat{refuges={{x=100,y=200}},horizon=10}; "
            "local b=contact_retreat{contact=true,refuges={{x=100,y=200}},horizon=10}; "
            "assert(a.scope=='conditional_center_arrival' and a.latest_departure==4 and a.contact_seconds==nil and a.contact_work==nil) "
            "assert(b.scope=='conditional_melee_contact' and b.latest_departure==1.5 and b.contact_seconds==1.5 and b.monster_seconds==4) "
            "local h=contact_retreat{contact=true,source={id=10,assumed_speed=4},refuges={{x=100,y=200}},horizon=10}; "
            "assert(h.scope=='hypothetical_melee_contact' and h.latest_departure==0.75 and h.contact_seconds==0.75 and h.monster_seconds==2) "
            "local row=h.source; assert(row.mode==4 and row.id==10 and row.speed==4 and row.assumed_speed==4 and row.conditional==false) "
            "for _,key in ipairs{'nominal_speed','used_speed','raw96','current67','base_velocity','step_scale','effective_scale', "
            "'stored_velocity','recomputed_velocity','scaled_velocity'} do assert(row[key]==nil,key) end "
            "assert(b.frame==42 and b.player_id==7 and b.level==2 and b.bounded and b.reachable and #b.path==1) "
            "assert(b.source.id==10 and b.source.class_id==5 and b.source.size_x==2 and b.source.resolved_range==0) "
            "local w=b.contact_work; assert(w.group_initializations==1 and w.kernel_tests==17 and w.queue_pops>0 and w.contact_comparisons>0) "
            "assert(w.total==w.kernel_tests+w.group_initializations+w.queue_pops+w.candidate_insertions+w.deque_pops+w.deque_expiries+w.contact_comparisons+w.row_transitions+w.span_transitions) "
            "collectgarbage('collect'); assert(b.source.mode==2 and b.contact_seconds==1.5 and b.contact_work.total==w.total)"));
        lua_close(L);
    }
    {
        using namespace ScriptMap;
        Pathing::Grid grid;
        grid.originX = 100; grid.originY = 200; grid.width = 4; grid.height = 1;
        grid.blocked.assign(4,0);
        std::vector<double> deadlines(4,std::numeric_limits<double>::infinity());
        std::vector<uint8_t> occupied(4,0);
        ArrivalRetreatInput input = {};
        input.horizon = 10; input.refugeCount = 1; input.refuges[0] = {103,200};
        // Output is large POD, as in the binding's Lua-owned scratch allocation.
        auto output = std::make_unique<ArrivalRetreatOutput>();
        ComputeArrivalRetreat(grid,occupied,deadlines,1,{100,200},input,*output);
        assert(output->reachable && output->latestDeparture == 7 && output->pathCount == 4
            && output->path[0].x == 100 && output->path[3].x == 103 && output->start.y == 200);
        double at = output->latestDeparture;
        for (int i = 1; i < output->pathCount; ++i) {
            assert(output->path[i].x == output->path[i-1].x+1 && output->path[i].y == 200);
            at += 1;
            assert(at <= deadlines[i-1] && at <= deadlines[i]);
        }
        assert(at == input.horizon);
        const auto frozen = *output;
        deadlines[0] = 0.5;
        ComputeArrivalRetreat(grid,occupied,deadlines,1,{100,200},input,*output);
        assert(output->reachable && output->latestDeparture == -0.5 && output->pathCount == 4);
        deadlines[0] = 1;
        ComputeArrivalRetreat(grid,occupied,deadlines,1,{100,200},input,*output);
        assert(output->reachable && output->latestDeparture == 0); // caller chooses strict comparison
        occupied[1] = 1;
        ComputeArrivalRetreat(grid,occupied,deadlines,1,{100,200},input,*output);
        assert(!output->reachable && output->latestDeparture == -std::numeric_limits<double>::infinity() && output->pathCount == 0);
        occupied[1] = 0; occupied[3] = 1;
        ComputeArrivalRetreat(grid,occupied,deadlines,1,{100,200},input,*output);
        assert(!output->reachable); // occupied terminal is never inferred open
        occupied[3] = 0;
        input.refugeCount = 0;
        ComputeArrivalRetreat(grid,occupied,deadlines,1,{100,200},input,*output);
        assert(!output->reachable && output->pathCount == 0);
        input.refugeCount = 1; input.hasStart = true; input.start = {103,200};
        ComputeArrivalRetreat(grid,occupied,deadlines,2,{100,200},input,*output);
        assert(output->reachable && output->pathCount == 1 && output->latestDeparture == 10 && output->start.x == 103);
        input.hasStart = false;
        deadlines.assign(4,std::numeric_limits<double>::infinity());
        ComputeArrivalRetreat(grid,occupied,deadlines,2,{100,200},input,*output);
        assert(output->latestDeparture == 8.5); // frozen player speed affects traversal
        assert(frozen.latestDeparture == 7 && frozen.path[3].x == 103);

        // Both supported arrival source forms feed the same immutable deadline interface.
        ArrivalSourceDetails fromId;
        fromId.fromId = true; fromId.id = 10; fromId.source.x = 103; fromId.source.y = 200;
        fromId.baseVelocity = 5; fromId.current67 = 75;
        assert(!CalculateOrdinaryPace(fromId));
        const Pathing::ArrivalSource explicitSource = {103,200,fromId.source.speed};
        const auto idDeadlines = Pathing::MonsterArrivalTimes(grid,{fromId.source});
        const auto explicitDeadlines = Pathing::MonsterArrivalTimes(grid,{explicitSource});
        assert(idDeadlines == explicitDeadlines);
        ComputeArrivalRetreat(grid,occupied,idDeadlines,1,{100,200},input,*output);
        const double idDeparture = output->latestDeparture;
        const int idPathCount = output->pathCount;
        ComputeArrivalRetreat(grid,occupied,explicitDeadlines,1,{100,200},input,*output);
        assert(output->latestDeparture == idDeparture && output->pathCount == idPathCount);

        lua_State* L = luaL_newstate();
        luaL_openlibs(L);
        lua_register(L,"retreat_fixture",Script::Bind<RetreatFixtureBinding>);
        assert(!luaL_dostring(L,
            "local r=retreat_fixture{refuges={{x=103,y=200}},horizon=10}; "
            "assert(r.frame==42 and r.player_id==7 and r.level==2 and r.horizon==10) "
            "assert(r.scope=='conditional_center_arrival' and r.bounded and r.reachable and r.latest_departure==7) "
            "assert(r.start.x==100 and r.start.y==200 and #r.path==4 and r.path[1].x==100 and r.path[4].x==103) "
            "r=retreat_fixture{refuges={},horizon=10}; assert(not r.reachable and r.latest_departure==-math.huge and #r.path==0) "
            "r=retreat_fixture{start={x=103,y=200},refuges={{x=103,y=200}},horizon=10}; assert(#r.path==1 and r.latest_departure==10) "
            "local a={}; for i=1,128 do a[i]={x=103,y=200} end; assert(retreat_fixture{refuges=a,horizon=10}.reachable) "
            "a[129]={x=103,y=200}; assert(not pcall(retreat_fixture,{refuges=a,horizon=10})) "
            "for _,h in ipairs({0,-1,math.huge,0/0,false,'10'}) do assert(not pcall(retreat_fixture,{refuges={},horizon=h})) end "
            "for _,r in ipairs({false,{horizon=10},{refuges={}},{refuges=false,horizon=10}, "
            "{refuges={[2]={x=103,y=200}},horizon=10},{refuges={foo={x=103,y=200}},horizon=10}, "
            "{refuges={{x=0.5,y=200}},horizon=10},{refuges={{x=104,y=200}},horizon=10}, "
            "{refuges={{x='103',y=200}},horizon=10},{refuges={{x=math.huge,y=200}},horizon=10}, "
            "{refuges={},horizon=10,start={x=99,y=200}},{refuges={},horizon=10,start=false}, "
            "{refuges={},horizon=10,start={x=100.5,y=200}}, "
            "{refuges={},horizon=10,speed=2},{refuges={},horizon=10,pace=2}}) do assert(not pcall(retreat_fixture,r)) end"));
        lua_close(L);
    }

    {
        using namespace ScriptMap;
        ArrivalSourceDetails pace;
        pace.baseVelocity = 6;
        pace.current67 = 100;
        pace.storedVelocity = 7;
        assert(!CalculateOrdinaryPace(pace));
        assert(pace.recomputedVelocity == 1536 && pace.scaledVelocity == 24576
            && pace.effectiveScale == 1024 && pace.nominalSpeed == 9.375 && pace.storedVelocity == 7);
        assert(std::abs(pace.source.speed-(24576+std::sqrt(2.0))*25/65536) < 1e-12);
        pace.raw96 = 150;
        assert(!CalculateOrdinaryPace(pace) && pace.recomputedVelocity == 2688 && pace.nominalSpeed == 16.40625);
        pace.raw96 = -1;
        assert(!CalculateOrdinaryPace(pace) && pace.recomputedVelocity == 1520); // signed truncation toward zero
        pace.raw96 = 0; pace.current67 = 50;
        assert(!CalculateOrdinaryPace(pace) && pace.nominalSpeed == 4.6875);
        pace.current67 = -200;
        assert(!CalculateOrdinaryPace(pace) && pace.nominalSpeed == 2.34375); // 25 percent movement floor
        pace.current67 = 100; pace.stepScale = 768;
        assert(!CalculateOrdinaryPace(pace) && pace.effectiveScale == 768 && pace.nominalSpeed == 7.03125);
        pace.stepScale = INT_MIN;
        assert(!CalculateOrdinaryPace(pace) && pace.effectiveScale == 1024 && pace.nominalSpeed == 9.375);
        for (int raw : {-150,INT_MAX,INT_MIN}) {
            auto bad = pace; bad.raw96 = raw;
            assert(CalculateOrdinaryPace(bad));
        }
        for (int base : {-1,0,int(INT16_MAX)+1,int(INT16_MAX)}) {
            auto bad = pace; bad.baseVelocity = base;
            assert(CalculateOrdinaryPace(bad)); // includes downstream multiplication overflow
        }
        auto bad = pace; bad.current67 = INT_MAX;
        assert(CalculateOrdinaryPace(bad));
        bad = pace; bad.stepScale = INT_MAX;
        assert(CalculateOrdinaryPace(bad));
        bad = pace; bad.baseVelocity = 128; // Q fits, but a direction component product can overflow
        assert(CalculateOrdinaryPace(bad));
        for (int q : {1,17,24576,524287}) {
            for (const auto& d : {Pathing::Point{-4096,0},Pathing::Point{0,4096},Pathing::Point{-2896,-2896}}) {
                const double dx = std::floor(double(d.x)*q/4096), dy = std::floor(double(d.y)*q/4096);
                assert(std::hypot(dx,dy) <= q+std::sqrt(2.0));
            }
        }

        Game::Unit unit = {};
        Game::DynamicPath path = {};
        unit.type = Game::UnitType::Monster; unit.guid = 0; unit.classId = 5;
        unit.mode = 2; unit.act = 1; unit.stats = &pace; unit.path = &path;
        path.owner = &unit; path.velocity = 123; path.x = 100*65536+32768; path.y = 200*65536;
        ArrivalSourceDetails identity;
        identity.fromId = true; identity.id = 0;
        int transforms = 0;
        auto same = [&](int&,int&,int&) { ++transforms; };
        assert(!CaptureOrdinaryIdentity(&unit,1,2,2,identity,same));
        assert(identity.identityAvailable && identity.positionAvailable && identity.classId == 5
            && identity.mode == 2 && identity.source.x == 100 && identity.source.y == 200
            && identity.storedVelocity == 123 && transforms == 1);
        const auto frozen = identity;
        unit.mode = MonsterGetHitMode;
        assert(!CaptureOrdinaryIdentity(&unit,1,2,2,identity,same,true));
        Game::AnimDataRecord getHit{};
        getHit.frames = 8;
        unit.animationData = &getHit;
        unit.animationCycle = 2048;
        unit.animationPhase = 1024;
        unit.animationSpeed = 256;
        assert(CaptureRecoveryTiming(unit,&getHit,5,false,identity) && identity.recoveryPasses == 4);
        unit.animationPhase = 1023;
        assert(CaptureRecoveryTiming(unit,&getHit,5,false,identity) && identity.recoveryPasses == 5);
        unit.animationPhase = 1792;
        assert(CaptureRecoveryTiming(unit,&getHit,5,false,identity) && identity.recoveryPasses == 1);
        unit.animationSpeed = 2300;
        assert(CaptureRecoveryTiming(unit,&getHit,5,false,identity) && identity.recoveryPasses == 1);
        unit.animationSpeed = 256;
        assert(!CaptureRecoveryTiming(unit,nullptr,5,false,identity));
        assert(!CaptureRecoveryTiming(unit,&getHit,5,true,identity));
        for (int base : {-1,0x193,0x194,0x1F1}) assert(!CaptureRecoveryTiming(unit,&getHit,base,false,identity));
        unit.flagsEx = 0x2000;
        assert(!CaptureRecoveryTiming(unit,&getHit,5,false,identity));
        unit.flags = 0x200000;
        assert(CaptureRecoveryTiming(unit,&getHit,5,false,identity));
        unit.flags = unit.flagsEx = 0;
        Game::SkillList skillList{};
        Game::Skill skill{};
        unit.skills = &skillList;
        skillList.current = &skill;
        assert(!CaptureRecoveryTiming(unit,&getHit,5,false,identity));
        unit.skills = nullptr;
        unit.animationSpeed = 0;
        assert(!CaptureRecoveryTiming(unit,&getHit,5,false,identity));
        unit.animationSpeed = 256;
        unit.animationCycle = 4096;
        assert(!CaptureRecoveryTiming(unit,&getHit,5,false,identity));
        unit.mode = 4; // Player GetHit does not admit monster Attack1.
        assert(CaptureOrdinaryIdentity(&unit,1,2,2,identity,same,true));
        assert(!CaptureRecoveryTiming(unit,&getHit,5,false,identity));
        unit.mode = 15;
        assert(!CaptureOrdinaryIdentity(&unit,1,2,2,identity,same));
        for (uint32_t mode : {0u,1u,3u,4u,5u,8u,13u,14u,16u}) {
            unit.mode = mode;
            const int before = transforms;
            assert(std::string(CaptureOrdinaryIdentity(&unit,1,2,2,identity,same)) == "ordinary_locomotion_unavailable");
            assert(identity.mode == mode && transforms == before);
        }
        unit.mode = 2;
        assert(CaptureOrdinaryIdentity(nullptr,1,2,2,identity,same));
        unit.guid = 1; assert(CaptureOrdinaryIdentity(&unit,1,2,2,identity,same)); unit.guid = 0;
        unit.type = Game::UnitType::Player; assert(CaptureOrdinaryIdentity(&unit,1,2,2,identity,same)); unit.type = Game::UnitType::Monster;
        assert(CaptureOrdinaryIdentity(&unit,2,2,2,identity,same));
        assert(CaptureOrdinaryIdentity(&unit,1,2,3,identity,same));
        unit.classId = -1; assert(CaptureOrdinaryIdentity(&unit,1,2,2,identity,same)); unit.classId = 5;
        unit.animationSequence = &pace; assert(CaptureOrdinaryIdentity(&unit,1,2,2,identity,same)); unit.animationSequence = nullptr;
        unit.flagsEx = 8; assert(CaptureOrdinaryIdentity(&unit,1,2,2,identity,same)); unit.flagsEx = 0;
        unit.flags = 0x10000; assert(CaptureOrdinaryIdentity(&unit,1,2,2,identity,same)); unit.flags = 0;
        path.owner = nullptr; assert(CaptureOrdinaryIdentity(&unit,1,2,2,identity,same)); path.owner = &unit;
        path.acceleration = 1; assert(CaptureOrdinaryIdentity(&unit,1,2,2,identity,same)); path.acceleration = 0;
        unit.stats = nullptr; assert(CaptureOrdinaryIdentity(&unit,1,2,2,identity,same)); unit.stats = &pace;
        unit.path = nullptr; assert(CaptureOrdinaryIdentity(&unit,1,2,2,identity,same)); unit.path = &path;
        for (int changed = 0; changed < 3; ++changed)
            assert(CaptureOrdinaryIdentity(&unit,1,2,2,identity,[&](int& type,int& cls,int& mode) {
                if (changed == 0) ++type;
                if (changed == 1) ++cls;
                if (changed == 2) ++mode;
            }));
        ArrivalSourceDetails hypothetical;
        hypothetical.fromId = hypothetical.assumedPace = true;
        hypothetical.source.speed = 6.25;
        for (uint32_t mode : {1u,2u,4u,5u,15u}) {
            unit.mode = mode;
            assert(!CaptureOrdinaryIdentity(&unit,1,2,2,hypothetical,same));
            assert(hypothetical.source.x == 100 && hypothetical.source.speed == 6.25 && hypothetical.storedVelocity == 0);
        }
        for (uint32_t mode : {0u,3u,7u,8u,12u,13u,14u,16u}) {
            unit.mode = mode;
            assert(std::string(CaptureOrdinaryIdentity(&unit,1,2,2,hypothetical,same)) == "ordinary_pursuit_unavailable");
        }
        unit.mode = 4;
        unit.animationSequence = &pace;
        assert(CaptureOrdinaryIdentity(&unit,1,2,2,hypothetical,same));
        unit.animationSequence = nullptr;
        assert(CaptureOrdinaryIdentity(&unit,1,2,2,hypothetical,[](int&,int& cls,int&) { ++cls; }));
        path.x = 0; path.velocity = 0; unit.classId = 99;
        assert(frozen.source.x == 100 && frozen.storedVelocity == 123 && frozen.classId == 5);

        lua_State* L = luaL_newstate();
        luaL_openlibs(L);
        lua_register(L,"arrival_source",Script::Bind<ArrivalSourceBinding>);
        assert(!luaL_dostring(L,
            "local s=arrival_source{x=-3,y=4,speed=2.5}; assert(s.x==-3 and s.speed==2.5 and s.conditional==false and s.id==nil) "
            "assert(arrival_source{id=0}.id==0 and arrival_source{id=4294967295}.conditional==true) "
            "for _,s in ipairs({{id=-1},{id=4294967296},{id=0.5},{id='1'},{id=false},{id=0,x=1}, "
            "{id=1,y=false},{id=1,speed=0},{x=1,y=2},{x=0.5,y=2,speed=1},{x=1,y=2,speed=0}, "
            "{x=1,y=2,speed=math.huge},{id=math.huge},{id=0/0}}) do assert(not pcall(arrival_source,s)) end "
            "assert(not pcall(arrival_source,false))"));
        auto provenance = frozen;
        provenance.baseVelocity = 6; provenance.current67 = 100;
        assert(!CalculateOrdinaryPace(provenance));
        PushArrivalSource(L,provenance);
        lua_setglobal(L,"frozen_source");
        provenance.mode = 99; provenance.source.speed = 0;
        assert(!luaL_dostring(L,
            "assert(frozen_source.id==0 and frozen_source.class_id==5 and frozen_source.mode==2) "
            "assert(frozen_source.stored_velocity==123 and frozen_source.recomputed_velocity==1536) "
            "assert(frozen_source.nominal_speed==9.375 and frozen_source.used_speed>9.375 and frozen_source.conditional)"));
        lua_close(L);
    }

    {
        Game::SkillList list = {};
        Game::Skill skills[513] = {};
        std::vector<int> frozen;
        auto capture = [&](Game::Skill* skill) { frozen.push_back(skill->baseLevel); };
        assert(!Game::CaptureSkillList(nullptr, capture) && frozen.empty());
        assert(Game::CaptureSkillList(&list, capture) && frozen.empty());
        list.first = skills;
        skills[0].baseLevel = 3;
        skills[0].next = &skills[1];
        skills[1].baseLevel = 7;
        assert(Game::CaptureSkillList(&list, capture));
        skills[0].baseLevel = skills[1].baseLevel = 0;
        list.first = nullptr;
        assert(frozen.size() == 2 && frozen[0] == 3 && frozen[1] == 7);
        list.first = skills;
        for (int i = 0; i < 512; ++i) skills[i].next = &skills[i + 1];
        frozen.clear();
        assert(!Game::CaptureSkillList(&list, capture) && frozen.size() == 512);
        skills[511].next = nullptr;
        frozen.clear();
        assert(Game::CaptureSkillList(&list, capture) && frozen.size() == 512);
        skills[0].next = &skills[0];
        frozen.clear();
        assert(!Game::CaptureSkillList(&list, capture) && frozen.size() == 512);
    }
    {
        Game::Unit player = {}, target = {}, other = {};
        Game::DynamicPath path = {};
        Game::SkillList skills = {};
        Game::Skill skill = {};
        Game::AnimDataRecord record = {};
        uint16_t skillId = 38;
        player.guid = 42;
        player.mode = 1;
        player.path = &path;
        player.skills = &skills;
        player.animationData = &record;
        player.animationCycle = 12 * 256;
        player.animationSpeed = 256;
        path.owner = &player;
        skills.right = &skill;
        skill.txt = reinterpret_cast<Game::SkillsTxt*>(&skillId);
        skill.mode = 10;
        skill.ownerGuid = -1;
        record.frames = 12;
        auto resolve = [&](uint32_t type, uint32_t id) -> Game::Unit* {
            return type == Game::UnitType::Monster && id == 0xFFFFFFFFu ? &target : nullptr;
        };
        const auto before = Game::CaptureCastStart(&player, true, resolve);
        skills.current = &skill;
        // CurrentSkill is assigned before failures and cannot prove a start alone.
        auto after = Game::CaptureCastStart(&player, true, resolve);
        assert(!Game::CastAnimationStarted(before, after, false, 60000, 65535));
        player.mode = 10;
        path.targetX = int16_t(60000);
        path.targetY = int16_t(65535);
        after = Game::CaptureCastStart(&player, true, resolve);
        assert(Game::CastAnimationStarted(before, after, false, 60000, 65535));
        assert(!Game::CastAnimationStarted(after, after, false, 60000, 65535));
        assert(!Game::CastAnimationStarted(before, after, false, 59999, 65535));
        auto changed = after;
        changed.currentOwner = 9;
        assert(!Game::CastAnimationStarted(before, changed, false, 60000, 65535));
        changed = after;
        changed.currentId = 42;
        assert(!Game::CastAnimationStarted(before, changed, false, 60000, 65535));
        changed = after;
        changed.player = &other;
        assert(!Game::CastAnimationStarted(before, changed, false, 60000, 65535));
        player.animationSequence = &record;
        changed = Game::CaptureCastStart(&player, true, resolve);
        assert(!Game::CastAnimationStarted(before, changed, false, 60000, 65535));
        player.animationSequence = nullptr;
        player.flagsEx = 8;
        changed = Game::CaptureCastStart(&player, true, resolve);
        assert(!Game::CastAnimationStarted(before, changed, false, 60000, 65535));
        player.flagsEx = 0;
        path.owner = &other;
        changed = Game::CaptureCastStart(&player, true, resolve);
        assert(!Game::CastAnimationStarted(before, changed, false, 60000, 65535));
        path.owner = &player;
        path.targetToken = &target;
        path.targetType = Game::UnitType::Monster;
        path.targetGuid = 0xFFFFFFFFu;
        after = Game::CaptureCastStart(&player, true, resolve);
        assert(Game::CastAnimationStarted(before, after, true, 1, 0xFFFFFFFFu));
        assert(!Game::CastAnimationStarted(before, after, true, 1, 9));
        assert(!Game::CastAnimationStarted(before, after, false, 60000, 65535));
        path.targetToken = reinterpret_cast<Game::Unit*>(uintptr_t(1));
        changed = Game::CaptureCastStart(&player, true, resolve);
        assert(!Game::CastAnimationStarted(before, changed, true, 1, 0xFFFFFFFFu));
        // The frozen evidence survives later mutation; never dereference cached tokens.
        assert(Game::CastAnimationStarted(before, after, true, 1, 0xFFFFFFFFu));
        auto attack = before;
        attack.selectedId = 0;
        attack.selectedMode = 7;
        after.currentId = 0;
        after.mode = 8;
        assert(Game::CastAnimationStarted(attack, after, true, 1, 0xFFFFFFFFu));
        attack.selectedId = after.currentId = 38;
        assert(!Game::CastAnimationStarted(attack, after, true, 1, 0xFFFFFFFFu));
        skill.txt = nullptr;
        changed = Game::CaptureCastStart(&player, true, resolve);
        assert(changed.currentId == -1 && changed.selectedId == -1);
    }
    {
        // Raw table bytes check field order and unsigned widening independently
        // of the class table's ordinary (small) vanilla values.
        uint8_t bytes[0x34] = {};
        bytes[0x30] = 128; bytes[0x31] = 255;
        bytes[0x32] = 129; bytes[0x33] = 254;
        Game::CharStatsInitial row;
        std::memcpy(&row, bytes, sizeof(row));
        assert(int(row.strength) == 128 && int(row.dexterity) == 255);
        assert(int(row.energy) == 129 && int(row.vitality) == 254);
    }
    {
        Game::MonStatsAttacks row = {};
        Game::MonStats2Geometry secondary = {};
        row.modeChart = 7;
        row.aiDistance[1] = 26;
        row.aiDistance[2] = 200;
        row.missile[0] = -1;
        row.missile[1] = 0;
        row.elementMode[0] = 4;
        row.elementType[0] = 0; // native chance/mode gates do not inspect type
        row.elementChance[0][1] = 40;
        row.elementMode[1] = 5;
        row.elementChance[1][2] = 100;
        row.elementMode[2] = 8;
        row.elementChance[2][0] = 100; // another mode does not count
        secondary.movingModes = 0x10;
        auto facts = Game::DecodeMonStatsAttacks(row, 0, &secondary);
        assert(facts.targetScan == 35);
        assert(facts.modeChart == 7 && facts.missile[0] == -1 && facts.missile[1] == 0);
        assert(!facts.hasAdditions[0] && !facts.hasAdditions[1]);
        assert(facts.hasMovement && facts.moves[0] && !facts.moves[1]);
        row.missile[0] = 58;
        secondary.movingModes = 0x20;
        facts = Game::DecodeMonStatsAttacks(row, 1, &secondary);
        assert(facts.targetScan == 26);
        assert(facts.missile[0] == 58 && facts.hasAdditions[0] && !facts.hasAdditions[1]);
        assert(!facts.moves[0] && facts.moves[1]);
        facts = Game::DecodeMonStatsAttacks(row, 2, nullptr);
        assert(facts.targetScan == 200);
        assert(!facts.hasAdditions[0] && facts.hasAdditions[1] && !facts.hasMovement);
    }
    {
        Game::Unit monster = {}, player = {}, mercenary = {};
        Game::DynamicPath path = {};
        Game::SkillList skills = {};
        Game::Skill skill = {};
        monster.type = Game::UnitType::Monster;
        monster.mode = 4;
        monster.path = &path;
        monster.skills = &skills;
        path.owner = &monster;
        path.targetToken = &player;
        path.targetType = Game::UnitType::Player;
        path.targetGuid = 42;
        int resolves = 0;
        auto resolve = [&](uint32_t type, uint32_t id) -> Game::Unit* {
            ++resolves;
            if (type == Game::UnitType::Player && id == 42) return &player;
            if (type == Game::UnitType::Monster && id == 0xFFFFFFFFu) return &mercenary;
            return nullptr;
        };
        auto target = Game::CaptureAnimationAttackTarget(&monster, true, resolve);
        assert(target.eligible && target.known && target.type == 0 && target.id == 42);
        const auto frozen = target;
        monster.mode = 5;
        path.targetToken = &mercenary;
        path.targetType = Game::UnitType::Monster;
        path.targetGuid = 0xFFFFFFFFu;
        target = Game::CaptureAnimationAttackTarget(&monster, true, resolve);
        assert(target.eligible && target.known && target.type == 1 && target.id == 0xFFFFFFFFu);
        assert(frozen.known && frozen.type == 0 && frozen.id == 42);
        // Invalid/sequence playback and skill-driven attack modes are outside scope.
        assert(!Game::CaptureAnimationAttackTarget(&monster, false, resolve).eligible);
        skills.current = &skill;
        assert(!Game::CaptureAnimationAttackTarget(&monster, true, resolve).eligible);
        skills.current = nullptr;
        monster.mode = 1;
        assert(!Game::CaptureAnimationAttackTarget(&monster, true, resolve).eligible);
        monster.mode = 4;
        monster.type = Game::UnitType::Player;
        assert(!Game::CaptureAnimationAttackTarget(&monster, true, resolve).eligible);
        monster.type = Game::UnitType::Monster;
        path.targetToken = reinterpret_cast<Game::Unit*>(uintptr_t(1));
        target = Game::CaptureAnimationAttackTarget(&monster, true, resolve);
        assert(target.eligible && !target.known); // Stale token is never dereferenced.
        const int before = resolves;
        path.targetType = Game::UnitTypeCount;
        target = Game::CaptureAnimationAttackTarget(&monster, true, resolve);
        assert(target.eligible && !target.known && resolves == before);
        path.targetType = Game::UnitType::Monster;
        path.targetToken = nullptr;
        assert(!Game::CaptureAnimationAttackTarget(&monster, true, resolve).known && resolves == before);
        path.targetToken = &mercenary;
        path.owner = &player;
        assert(!Game::CaptureAnimationAttackTarget(&monster, true, resolve).known && resolves == before);
        monster.path = nullptr;
        target = Game::CaptureAnimationAttackTarget(&monster, true, resolve);
        assert(target.eligible && !target.known);
    }
    {
        Game::Unit player = {}, target = {};
        Game::DynamicPath path = {};
        Game::PlayerData pending = {};
        player.path = &path;
        player.data = &pending;
        player.guid = 42;
        player.mode = 3;
        path.owner = &player;
        path.flags = 0x20;
        path.velocity = 2048;
        path.pointCount = 78;
        path.pointIndex = 77;
        path.points[77] = { 65535, 40000 };
        path.targetX = static_cast<int16_t>(60000);
        path.goalX = 60001;
        path.targetToken = &target;
        path.targetType = Game::UnitType::Monster;
        path.targetGuid = 0xFFFFFFFFu;
        pending.pending = 1;
        pending.queuedAction = 0x13;
        pending.targetType = Game::UnitType::Object;
        pending.targetGuid = 9;
        int resolves = 0;
        auto resolve = [&](uint32_t type, uint32_t id) -> Game::Unit* {
            ++resolves;
            return type == Game::UnitType::Monster && id == 0xFFFFFFFFu ? &target : nullptr;
        };
        Game::MotionSnapshot snapshot = {};
        assert(!Game::CaptureMotion(&player, 123, resolve, snapshot));
        assert(snapshot.active && snapshot.frame == 123 && snapshot.playerId == 42);
        assert(snapshot.hasWaypoint && snapshot.waypoint.x == 65535 && snapshot.end.y == 40000);
        assert(snapshot.targetX == 60000 && snapshot.goalX == 60001);
        assert(snapshot.hasTarget && snapshot.targetId == 0xFFFFFFFFu);
        assert(snapshot.pendingAction == 1 && snapshot.queuedAction == 0x13
            && snapshot.pendingType == Game::UnitType::Object && snapshot.pendingId == 9);
        const Game::MotionSnapshot frozen = snapshot;
        path.flags = 0;
        assert(!Game::CaptureMotion(&player, 123, resolve, snapshot) && !snapshot.active);
        path.flags = 0x20;
        player.data = nullptr;
        assert(!Game::CaptureMotion(&player, 123, resolve, snapshot) && !snapshot.hasPendingData);
        player.data = &pending;
        player.type = Game::UnitType::Monster;
        assert(Game::CaptureMotion(&player, 123, resolve, snapshot));
        player.type = Game::UnitType::Player;
        path.points[77] = { 1, 2 };
        pending = {};
        path.pointIndex = 78;
        assert(!Game::CaptureMotion(&player, 124, resolve, snapshot));
        assert(!snapshot.active && !snapshot.hasWaypoint && snapshot.hasEnd);
        assert(frozen.waypoint.x == 65535 && frozen.pendingId == 9 && frozen.frame == 123);
        path.pointCount = path.pointIndex = 0;
        assert(!Game::CaptureMotion(&player, 125, resolve, snapshot));
        assert(!snapshot.active && !snapshot.hasEnd && snapshot.goalX == 60001);
        path.pointCount = 1;
        path.velocity = 0;
        assert(!Game::CaptureMotion(&player, 125, resolve, snapshot) && !snapshot.active);
        // A stale pointer is a token only: no dereference, even for absent units.
        path.targetToken = reinterpret_cast<Game::Unit*>(uintptr_t(1));
        assert(!Game::CaptureMotion(&player, 125, resolve, snapshot) && !snapshot.hasTarget);
        const int beforeInvalidType = resolves;
        path.targetType = Game::UnitTypeCount;
        assert(!Game::CaptureMotion(&player, 125, resolve, snapshot) && !snapshot.hasTarget);
        assert(resolves == beforeInvalidType);
        path.targetType = Game::UnitType::Monster;
        path.targetToken = nullptr;
        assert(!Game::CaptureMotion(&player, 125, resolve, snapshot) && !snapshot.hasTarget);
        assert(resolves == beforeInvalidType); // Cached IDs alone are not a target.
        path.pointCount = 79;
        assert(Game::CaptureMotion(&player, 125, resolve, snapshot));
        path.pointCount = -1;
        assert(Game::CaptureMotion(&player, 125, resolve, snapshot));
        path.pointCount = 1;
        path.pointIndex = -1;
        assert(Game::CaptureMotion(&player, 125, resolve, snapshot));
        path.pointIndex = 2;
        assert(Game::CaptureMotion(&player, 125, resolve, snapshot));
        path.pointIndex = 0;
        path.owner = &target;
        assert(Game::CaptureMotion(&player, 125, resolve, snapshot));
        player.path = nullptr;
        assert(Game::CaptureMotion(&player, 125, resolve, snapshot));
        assert(Game::CaptureMotion(nullptr, 125, resolve, snapshot));
    }
    {
        Game::Unit player = {};
        Game::PlayerData data = {};
        player.type = Game::UnitType::Player;
        player.data = &data;
        data.pending = 1;
        data.queuedAction = 0x13;
        data.targetType = Game::UnitType::Object;
        data.targetGuid = 42;
        Game::CancelQueuedInteraction(&player, ClearInteractionStub);
        assert(clearedInteractions == 1 && data.pending == 0 && data.queuedAction == 0
            && data.targetType == 0 && data.targetGuid == 0);
        // The dispatcher tests the opcode even if the pending flag is already clear.
        data.queuedAction = 0x13;
        Game::CancelQueuedInteraction(&player, ClearInteractionStub);
        assert(clearedInteractions == 2 && data.queuedAction == 0);
        data.pending = 1;
        data.queuedAction = 5;
        data.targetType = Game::UnitType::Monster;
        data.targetGuid = 43;
        Game::CancelQueuedInteraction(&player, ClearInteractionStub);
        assert(clearedInteractions == 2 && data.pending == 1 && data.queuedAction == 5
            && data.targetType == Game::UnitType::Monster && data.targetGuid == 43);
        data.queuedAction = 0x13;
        player.type = Game::UnitType::Monster;
        Game::CancelQueuedInteraction(&player, ClearInteractionStub);
        player.type = Game::UnitType::Player;
        player.data = nullptr;
        Game::CancelQueuedInteraction(&player, ClearInteractionStub);
        Game::CancelQueuedInteraction(nullptr, ClearInteractionStub);
        assert(clearedInteractions == 2 && data.queuedAction == 0x13);
    }
    {
        using Game::MercenaryEquipSend;
        const uint8_t equip[] = {0x61,0,0};
        const uint8_t unequip[] = {0x61,1,0};
        const uint8_t other[] = {0x19,0,0};
        assert(!MercenaryEquipSend::Match(equip,sizeof(equip))); // potion/UI send outside the binding
        {
            MercenaryEquipSend submission;
            assert(!MercenaryEquipSend::Match(nullptr,3));
            assert(!MercenaryEquipSend::Match(equip,2));
            assert(!MercenaryEquipSend::Match(unequip,sizeof(unequip)));
            assert(!MercenaryEquipSend::Match(other,sizeof(other)));
            assert(std::string(submission.Status()) == "not_seen");
            auto* outer = MercenaryEquipSend::Match(equip,sizeof(equip));
            assert(outer == &submission);
            {
                MercenaryEquipSend nested;
                assert(MercenaryEquipSend::Match(equip,sizeof(equip)) == &nested);
                nested.Complete(false);
                assert(std::string(nested.Status()) == "rejected");
            }
            outer->Complete(true);
            assert(std::string(submission.Status()) == "accepted");
            auto* another = MercenaryEquipSend::Match(equip,sizeof(equip));
            assert(another == &submission);
            another->Complete(false);
            assert(std::string(submission.Status()) == "ambiguous");
        }
        assert(!MercenaryEquipSend::Match(equip,sizeof(equip)));
    }
    {
        uint8_t outgoing[17] = { 0x32, 0x78, 0x56, 0x34, 0x12, 0xef, 0xcd, 0xab, 0x90,
            0, 0, 4, 0x80, 60, 0, 0, 0 };
        Game::TradeEvent event = {};
        assert(Game::DecodeTradeEvent(outgoing, sizeof(outgoing), true, event));
        assert(event.opcode == 0x32 && event.outgoing && event.npc == 0x12345678u
            && event.item == 0x90abcdefu && event.flags == 0x80040000u && event.cost == 60);
        outgoing[0] = 0x33;
        assert(Game::DecodeTradeEvent(outgoing, sizeof(outgoing), true, event) && event.opcode == 0x33);
        assert(!Game::DecodeTradeEvent(outgoing, 16, true, event));
        assert(!Game::DecodeTradeEvent(nullptr, 17, true, event));
        outgoing[0] = 0x35;
        assert(!Game::DecodeTradeEvent(outgoing, 17, true, event));
        uint8_t receipt[15] = {0x2a, 1, 2, 0xa1, 0xb2, 0xc3, 0xd4,
            0xff, 0xff, 0xff, 0xff, 59, 0, 0, 0};
        assert(Game::DecodeTradeEvent(receipt, sizeof(receipt), false, event));
        assert(!event.outgoing && event.operation == 1 && event.result == 2
            && event.item == 0xffffffffu && event.gold == 59 && event.npc == 0 && event.flags == 0 && event.cost == 0);
        receipt[3] = receipt[4] = receipt[5] = receipt[6] = 0;
        Game::TradeEvent same = {};
        assert(Game::DecodeTradeEvent(receipt, sizeof(receipt), false, same)
            && same.item == event.item && same.gold == event.gold && same.operation == event.operation
            && same.result == event.result); // opaque bytes do not enter the snapshot
        assert(!Game::DecodeTradeEvent(receipt, 14, false, event));
        assert(!Game::DecodeTradeEvent(receipt, 15, true, event));
        for (uint32_t i = 0; i < Game::TradeEventCapacity + 5; ++i) Game::RecordTradeEvent(same, 100 + i);
        assert(Game::TradeEventSequence == Game::TradeEventCapacity + 5);
        const auto& oldest = Game::TradeEvents[(Game::TradeEventSequence - Game::TradeEventCapacity) % Game::TradeEventCapacity];
        assert(oldest.sequence == 6 && oldest.frame == 105);
        const uint32_t epoch = Game::TradeEpoch;
        Game::RecordTradeEvent(same, 1);
        const auto& reset = Game::TradeEvents[(Game::TradeEventSequence - 1) % Game::TradeEventCapacity];
        assert(reset.game == epoch + 1 && reset.frame == 1 && reset.sequence == Game::TradeEventCapacity + 6);
        Game::ObserveTradeFrame(2);
        assert(Game::TradeEpoch == epoch + 1 && Game::TradeEventSequence == reset.sequence);
    }
    {
        uint8_t packet[16] = { 0x6C, 0x78, 0x56, 0x34, 0x12, 10, 3,
            0xFF, 0xFF, 0xFF, 0xFF, 0, 0x34, 0x12, 0x78, 0x56 };
        Game::CommandEvent event = {};
        assert(!Game::DecodeMonsterCommand(nullptr, 16, event));
        for (size_t size = 0; size < 16; ++size) assert(!Game::DecodeMonsterCommand(packet, size, event));
        assert(!Game::DecodeMonsterCommand(packet, 17, event));
        assert(Game::DecodeMonsterCommand(packet, 16, event));
        assert(event.monster == 0x12345678 && event.target == 0xFFFFFFFF && event.targetType == 0
            && event.param == 3 && event.x == 0x1234 && event.y == 0x5678 && !event.observedAvailable);
        packet[5] = 16;
        assert(Game::DecodeMonsterCommand(packet, 16, event));
        packet[5] = 11;
        assert(!Game::DecodeMonsterCommand(packet, 16, event));
        packet[0] = 0x6B;
        assert(Game::DecodeMonsterCommand(packet, 16, event));
        assert(event.targetX == 0xFF03 && event.targetY == 0xFFFF && event.param == 0xFF);
        packet[5] = 17;
        assert(Game::DecodeMonsterCommand(packet, 16, event));
        packet[5] = 10;
        assert(!Game::DecodeMonsterCommand(packet, 16, event));
        packet[0] = 0x6D;
        assert(!Game::DecodeMonsterCommand(packet, 9, event));
        assert(!Game::DecodeMonsterCommand(packet, 16, event));
        assert(Game::DecodeMonsterCommand(packet, 10, event));
        assert(event.x == 0x030A && event.y == 0xFFFF && event.hpPercent == 0xFF && event.action == 0);
        packet[0] = 0x6A;
        assert(!Game::DecodeMonsterCommand(packet, 16, event));

        Game::Unit unit = {};
        Game::AnimDataRecord record = {};
        unit.type = Game::UnitType::Monster;
        unit.guid = event.monster;
        unit.classId = 22;
        unit.mode = 4;
        unit.animationPhase = 128;
        unit.animationCycle = 2560;
        unit.animationSpeed = 256;
        record.frames = 10;
        unit.animationData = &record;
        Game::CaptureCommandAnimation(event, nullptr);
        assert(!event.observedAvailable);
        unit.guid++;
        Game::CaptureCommandAnimation(event, &unit);
        assert(!event.observedAvailable);
        unit.guid--;
        Game::CaptureCommandAnimation(event, &unit);
        assert(event.observedAvailable && event.observedOrdinaryValid && event.observedMode == 4
            && event.observedPhase == 128 && event.observedCycle == 2560 && event.observedSpeed == 256);
        unit.animationSequence = &record;
        Game::CommandEvent sequenceEvent = event;
        Game::CaptureCommandAnimation(sequenceEvent, &unit);
        assert(sequenceEvent.observedSequence && !sequenceEvent.observedOrdinaryValid);
        unit.animationData = nullptr;
        Game::CaptureCommandAnimation(sequenceEvent, &unit);
        assert(sequenceEvent.observedAvailable && !sequenceEvent.observedOrdinaryValid);
        unit.animationPhase = 0;
        record.frames = 0;
        Game::RecordCommandEvent(event, 80, 7);
        Game::RecordCommandEvent(event, 80, 7); // repeats are separate commands
        Game::VitalEvent vital = {};
        vital.opcode = 0x95;
        vital.hasPlayer = true;
        vital.player = 0;
        vital.reportedLife = 30;
        Game::RecordCommandEvent(Game::CaptureVitalCommand(vital), 80, 7);
        Game::RecordCommandEvent(event, 1, 8);
        const auto frozen = Game::SnapshotCommandEvents(2, 128);
        assert(frozen.count == 4 && frozen.sequence == 4 && frozen.events[0].sequence == 1
            && frozen.events[1].sequence == 2 && frozen.events[2].opcode == 0x95
            && frozen.events[2].hasPlayer && frozen.events[2].player == 0
            && frozen.events[2].reportedLife == 30 && frozen.events[3].game == 8
            && frozen.events[3].frame == 1 && frozen.events[0].observedPhase == 128);
        assert(Game::SnapshotCommandEvents(2, 0).count == 0);
        assert(Game::SnapshotCommandEvents(2, 1).events[0].sequence == 4);
        for (uint32_t i = 0; i < Game::CommandEventCapacity; ++i)
            Game::RecordCommandEvent(event, 10 + i, 0); // inactive game identity stays zero
        const auto overwritten = Game::SnapshotCommandEvents(150, UINT32_MAX);
        assert(overwritten.count == 128 && overwritten.events[0].sequence == 5
            && overwritten.events[127].sequence == 132 && overwritten.events[127].game == 0);
        assert(frozen.sequence == 4 && frozen.events[0].observedRecordFrames == 10);
        lua_State* L = luaL_newstate();
        luaL_openlibs(L);
        lua_pushcfunction(L, Script::Bind<CommandLimitBinding>);
        lua_setglobal(L, "command_limit");
        assert(!luaL_dostring(L,
            "assert(command_limit()==128 and command_limit(nil)==128) "
            "assert(command_limit(0)==0 and command_limit(2147483647)==2147483647) "
            "for _,v in ipairs({-1,0.5,'1',false,{},math.huge,0/0,2147483648}) do "
            "assert(not pcall(command_limit,v)) end"));
        assert(Game::PushCommandTrace(L, frozen) == 3);
        lua_setglobal(L, "command_latest");
        lua_setglobal(L, "command_frame");
        lua_setglobal(L, "command_rows");
        assert(!luaL_dostring(L,
            "assert(command_latest==4 and command_frame==2 and #command_rows==4) "
            "assert(command_rows[1].observed_phase256==128 and command_rows[1].observed_record_frames==10) "
            "assert(command_rows[3].reported_life==30 and command_rows[3].player==0) "
            "assert(command_rows[3].monster==nil and command_rows[4].game==8)"));
        lua_close(L);
    }
    {
        Game::VitalEvent event = {};
        uint8_t medium[13] = { 0x95 };
        uint8_t big[15] = { 0x18 };
        assert(!Game::DecodeVitalEvent(nullptr, 13, event));
        assert(!Game::DecodeVitalEvent(medium, 12, event));
        assert(!Game::DecodeVitalEvent(medium, 15, event));
        assert(!Game::DecodeVitalEvent(big, 13, event));
        medium[0] = 0x96;
        assert(!Game::DecodeVitalEvent(medium, sizeof(medium), event));
        medium[0] = 0x95;
        for (uint16_t life : { 0, 127, 128, 32767 }) {
            medium[1] = big[1] = uint8_t(life);
            medium[2] = big[2] = uint8_t((life >> 8) | 0x80); // adjacent mana bit is excluded
            assert(Game::DecodeVitalEvent(medium, sizeof(medium), event));
            assert(event.opcode == 0x95 && event.reportedLife == life && !event.hasPlayer);
            assert(Game::DecodeVitalEvent(big, sizeof(big), event));
            assert(event.opcode == 0x18 && event.reportedLife == life && !event.hasPlayer);
        }
        event.hasPlayer = true;
        event.player = 0; // zero is a valid id, distinct from an absent player
        for (uint32_t i = 0; i < Game::VitalEventCapacity + 5; ++i)
            Game::RecordVitalEvent(event, 100 + i);
        assert(Game::VitalEventSequence == Game::VitalEventCapacity + 5);
        const auto oldest = Game::VitalEvents[(Game::VitalEventSequence - Game::VitalEventCapacity) % Game::VitalEventCapacity];
        assert(oldest.sequence == 6 && oldest.frame == 105 && oldest.hasPlayer && oldest.player == 0);
        Game::RecordVitalEvent(event, 1);
        const auto latest = Game::VitalEvents[(Game::VitalEventSequence - 1) % Game::VitalEventCapacity];
        assert(latest.sequence == Game::VitalEventCapacity + 6 && latest.frame == 1);
        assert(latest.reportedLife == oldest.reportedLife); // repeated HP still advances receipt identity
        const auto snapshot = Game::SnapshotVitalEvents(2, 3);
        const auto freshness = Game::SnapshotVitalEvents(3, 0);
        assert(snapshot.count == 3 && snapshot.sequence == latest.sequence && snapshot.frame == 2);
        assert(freshness.count == 0 && freshness.sequence == snapshot.sequence && freshness.frame == 3);
        Game::VitalEvent replacement = {};
        replacement.opcode = 0x95;
        replacement.reportedLife = 1;
        for (uint32_t i = 0; i < Game::VitalEventCapacity; ++i)
            Game::RecordVitalEvent(replacement, 500 + i);
        assert(Game::VitalEventSequence == snapshot.sequence + Game::VitalEventCapacity);
        for (uint32_t i = 0; i < snapshot.count; ++i) {
            const auto& frozen = snapshot.events[i];
            assert(frozen.sequence == snapshot.sequence - snapshot.count + i + 1);
            assert(frozen.frame == (i == 2 ? 1 : 231 + i));
            assert(frozen.opcode == 0x18 && frozen.reportedLife == 32767);
            assert(frozen.hasPlayer && frozen.player == 0);
        }
        assert(snapshot.frame == 2 && snapshot.sequence == latest.sequence);
    }
    {
        Game::Unit player = {}, item = {}, other = {};
        Game::Inventory inventory = {};
        player.type = Game::UnitType::Player;
        player.guid = 0xF1234567;
        player.mode = 1;
        player.inventory = &inventory;
        inventory.signature = 0x01020304;
        inventory.cursorItem = &item;
        item.type = Game::UnitType::Item;
        item.guid = 0xFFFFFFFF;
        item.classId = 0x123;
        Game::Unit* foundItem = &item;
        auto lookup = [&](uint32_t type, uint32_t guid) -> Game::Unit* {
            if (type == Game::UnitType::Player && guid == player.guid) return &player;
            if (type == Game::UnitType::Item && guid == 0xFFFFFFFF) return foundItem;
            return nullptr;
        };
        uint8_t packet[6] = { 0x42, 0 };
        memcpy(packet + 2, &player.guid, 4);
        auto capture = [&]() { return Game::CaptureCursorRemoval(packet, sizeof(packet), &player, 9, lookup); };
        assert(!Game::CaptureCursorRemoval(nullptr, 6, &player, 9, lookup).playerToken);
        assert(!Game::CaptureCursorRemoval(packet, 5, &player, 9, lookup).playerToken);
        assert(!Game::CaptureCursorRemoval(packet, 6, &player, 0, lookup).playerToken);
        packet[0] = 0x43;
        assert(!capture().playerToken);
        packet[0] = 0x42;
        packet[1] = Game::UnitType::Monster;
        assert(!capture().playerToken);
        packet[1] = 0;
        packet[2] ^= 1;
        assert(!capture().playerToken);
        packet[2] ^= 1;
        item.type = Game::UnitType::Monster;
        assert(!capture().playerToken);
        item.type = Game::UnitType::Item;
        inventory.signature = 0;
        assert(!capture().playerToken);
        inventory.signature = 0x01020304;
        inventory.cursorItem = nullptr;
        assert(!capture().playerToken);
        inventory.cursorItem = &item;
        foundItem = &other;
        assert(!capture().playerToken);
        foundItem = &item;
        for (uint32_t mode : { 0U, 17U }) {
            player.mode = mode;
            assert(!capture().playerToken);
        }
        player.mode = 1;
        player.flags = 0x10000;
        assert(!capture().playerToken);
        player.flags = 0;
        const auto before = capture();
        assert(before.playerToken == &player && before.event.game == 9
            && before.event.player == 0xF1234567 && before.event.item == 0xFFFFFFFF
            && before.event.classId == 0x123);
        assert(!Game::ConfirmCursorRemoval(before, &player, 9, lookup)); // unchanged cursor
        inventory.cursorItem = nullptr;
        assert(!Game::ConfirmCursorRemoval(before, &player, 9, lookup)); // item still findable
        foundItem = nullptr;
        assert(!Game::ConfirmCursorRemoval(before, &player, 0, lookup));
        assert(!Game::ConfirmCursorRemoval(before, &player, 10, lookup));
        assert(!Game::ConfirmCursorRemoval(before, &other, 9, lookup));
        assert(!Game::ConfirmCursorRemoval(before, nullptr, 9, lookup));
        player.guid ^= 1;
        assert(!Game::ConfirmCursorRemoval(before, &player, 9, lookup));
        player.guid ^= 1;
        player.inventory = nullptr;
        assert(!Game::ConfirmCursorRemoval(before, &player, 9, lookup));
        player.inventory = &inventory;
        auto stale = before;
        stale.playerToken = reinterpret_cast<Game::Unit*>(1);
        assert(!Game::ConfirmCursorRemoval(stale, &player, 9, lookup)); // compare stale token only
        player.mode = 17;
        assert(!Game::ConfirmCursorRemoval(before, &player, 9, lookup));
        player.mode = 1;
        player.flags = 0x10000;
        assert(!Game::ConfirmCursorRemoval(before, &player, 9, lookup));
        player.flags = 0;
        item = {}; // old item fields are never consulted after native deletion
        assert(Game::ConfirmCursorRemoval(before, &player, 9, lookup));
        for (uint32_t i = 0; i < Game::CursorEventCapacity + 5; ++i)
            Game::RecordCursorEvent(before.event, 100 + i);
        Game::RecordCursorEvent(before.event, 1); // frame rollback never resets sequence
        const auto all = Game::SnapshotCursorEvents(2, 999);
        const auto snapshot = Game::SnapshotCursorEvents(2, 3);
        const auto watermark = Game::SnapshotCursorEvents(3, 0);
        assert(all.count == Game::CursorEventCapacity && all.events[0].sequence == 7);
        assert(snapshot.count == 3 && snapshot.sequence == Game::CursorEventCapacity + 6);
        assert(watermark.count == 0 && watermark.sequence == snapshot.sequence && watermark.frame == 3);
        // Simulate receipts produced by a finalizer after the binding freezes its POD.
        for (uint32_t i = 0; i < Game::CursorEventCapacity; ++i)
            Game::RecordCursorEvent({}, 500 + i);
        for (uint32_t i = 0; i < snapshot.count; ++i) {
            const auto& frozen = snapshot.events[i];
            assert(frozen.sequence == snapshot.sequence - snapshot.count + i + 1);
            assert(frozen.frame == (i == 2 ? 1 : 231 + i));
            assert(frozen.game == 9 && frozen.player == 0xF1234567
                && frozen.item == 0xFFFFFFFF && frozen.classId == 0x123);
        }
        assert(snapshot.frame == 2 && snapshot.sequence == watermark.sequence);
    }
    {
        std::array<bool, 16> occupied = {};
        std::array<bool, 4> same = {};
        assert(BeltSlots::Find(4, occupied, same, true, true) == 0); // slot zero is valid
        assert(BeltSlots::Find(4, occupied, same, false, true) == -1);
        for (int capacity : {4, 8, 12, 16}) {
            occupied.fill(false); same.fill(true);
            for (int slot = 0; slot < capacity; ++slot) occupied[slot] = true;
            assert(BeltSlots::Find(capacity, occupied, same, true, true) == -1);
            occupied[capacity - 1] = false;
            assert(BeltSlots::Find(capacity, occupied, same, true, true) == capacity - 1);
        }
        occupied.fill(false); same.fill(false);
        occupied[0] = true; occupied[1] = true;
        same[1] = true; // native SamePotionKind supplies compatibility across potion tiers
        assert(BeltSlots::Find(8, occupied, same, true, true) == 5); // matching column before empty bottom
        same[1] = false;
        assert(BeltSlots::Find(8, occupied, same, true, true) == 2);
        assert(BeltSlots::Find(8, occupied, same, false, true) == -1); // incompatible columns
        occupied[4] = true; occupied[0] = false;
        assert(BeltSlots::Find(8, occupied, same, true, true) == -1); // pending downward slide
        occupied.fill(false);
        assert(BeltSlots::Find(8, occupied, same, true, false) == -1); // pending drink/cursor guard
        assert(BeltSlots::Find(7, occupied, same, true, true) == -1);
        assert(BeltSlots::Find(20, occupied, same, true, true) == -1);
    }
    wchar_t temp[MAX_PATH];
    assert(GetTempPathW(MAX_PATH, temp));
    const std::wstring root = std::wstring(temp) + L"charon_script_host_test";
    CreateDirectoryW(root.c_str(), nullptr);
    CreateDirectoryW((root + L"\\lib").c_str(), nullptr);
    CreateDirectoryW((root + L"\\game").c_str(), nullptr);

    WriteFile(root + L"\\lib\\counter.lua", "return { step = 1 }\n");
    WriteFile(root + L"\\game\\main.lua",
        "local counter = require 'lib.counter'\n"
        "ticks, seen = 0, {}\n"
        "function on_hello(a, b) seen[#seen + 1] = a .. ':' .. tostring(b) end\n"
        "function tick(frame, ms)\n"
        "  ticks = ticks + counter.step\n"
        "  if ticks == 2 then\n"
        "    assert(seen[1] == 'x:true' and seen[2] == 'y:3', 'events out of order')\n"
        "    assert(twice(21) == 42)\n"
        "    local ok, err = pcall(twice, -1)\n"
        "    assert(not ok and err:find('negative value'), tostring(err))\n"
        "    ok, err = pcall(twice, 'text')\n"
        "    assert(not ok and err:find('number expected'), tostring(err))\n"
        "    assert(not pcall(require, 'ffi'), 'ffi must be disabled by default')\n"
        "    store.set('handoff', 'Alice')\n"
        "    print('tick', frame)\n"
        "  end\n"
        "  if ticks == 3 then error('boom') end\n"
        "end\n");

    {
        Script::ScriptHost host = MakeHost(root + L"\\game\\main.lua");
        host.AddModule([](lua_State* L) {
            lua_register(L, "twice", Script::Bind<ThrowingBinding>);
        });
        assert(host.Load());
        host.Tick(1, 0);
        host.Queue({ "hello", { Script::Value(std::string("x")), Script::Value(true) } });
        host.Queue({ "hello", { Script::Value(std::string("y")), Script::Value(3.0) } });
        host.Tick(2, 16);
        assert(host.Running());
        assert(liveGuards == 0 && "C++ destructors must run before a Lua error unwinds");
        assert(Logged("[test] tick\t2"));
        assert(std::get<std::string>(Script::SharedStore()["handoff"]) == "Alice");

        host.Tick(3, 32);
        assert(host.Failed() && !host.Running());
        assert(Logged("boom") && Logged("stack traceback"));
        host.Tick(4, 48); // Stopped scripts must not run or throw.

        assert(!host.SourcesChanged());
        Sleep(20);
        WriteFile(root + L"\\lib\\counter.lua", "return { step = 10 }\n");
        assert(host.SourcesChanged() && "required modules are tracked for reload");
        assert(host.Load() && host.Running());
    }

    {
        WriteFile(root + L"\\game\\ending.lua",
            "function on_game_end() store.set('ended', (store.get('ended') or 0) + 1) end\n");
        Script::SharedStore().erase("ended");
        Script::ScriptHost host = MakeHost(root + L"\\game\\ending.lua");
        assert(host.Load());
        host.Unload(); // reload/stop must not imply that the game ended
        assert(Script::SharedStore().count("ended") == 0);
        assert(host.Load());
        assert(host.CallGlobal("on_game_end"));
        host.Unload();
        assert(std::get<double>(Script::SharedStore()["ended"]) == 1);
        assert(!host.CallGlobal("on_game_end"));
    }
    {
        Script::TickTiming timing;
        assert(timing.P99UpperBin() == -1);
        assert(timing.Record(1, 0.0) && timing.P99UpperBin() == 0 && timing.maxFrame == 1);
        assert(timing.Record(2, 8.0) && timing.P99UpperBin() == 80 && timing.over8Ms == 0);
        assert(timing.Record(3, 8.0001) && timing.P99UpperBin() == 81 && timing.over8Ms == 1);
        assert(timing.Record(4, 16.0) && timing.P99UpperBin() == 160 && timing.over16Ms == 0);
        assert(timing.Record(5, 16.0001) && timing.P99UpperBin() == 161);
        assert(!timing.Record(6, 16.0001));
        assert(timing.count == 6 && timing.over8Ms == 4 && timing.over16Ms == 2);
        assert(timing.maxMs == 16.0001 && timing.maxFrame == 5);

        timing = {};
        for (uint32_t frame = 1; frame <= 99; ++frame) timing.Record(frame, 64.0);
        timing.Record(100, 64.0001);
        assert(timing.P99UpperBin() == Script::TickTiming::LastBin);
        timing.Record(101, 64.0001);
        assert(timing.P99UpperBin() == Script::TickTiming::LastBin + 1);
    }
    {
        WriteFile(root + L"\\game\\timing.lua",
            "function on_bad_event() error('event failed') end\n"
            "function tick(frame) if frame == 98 then error('tick failed') end end\n");
        std::vector<std::string> summaries;
        Script::ScriptHost host("game", root + L"\\game\\timing.lua", [&](const std::string& line) {
            if (line.find("[game] tick_timing ") == 0) summaries.push_back(line);
        });
        assert(host.Load());
        host.Tick(1, 0); // a tick outside the game lifecycle
        host.BeginGameTickTiming(9007199254740991ULL);
        host.Tick(21, 40);
        host.BeginGameTickTiming(9007199254740991ULL);
        assert(host.Load()); // hot reload
        host.Tick(22, 80);
        host.Queue({ "bad_event", {} });
        host.Tick(97, 120);
        assert(host.Failed());
        host.Unload(); // /lua stop
        host.Tick(23, 160);
        assert(host.Load()); // /lua reload after stop
        host.Tick(98, 200);
        assert(host.Failed());
        host.Unload();
        assert(summaries.empty());
        host.FinishGameTickTiming();
        host.FinishGameTickTiming();
        assert(summaries.size() == 1);
        assert(summaries[0].find("[game] tick_timing game_id=9007199254740991 count=4 ") == 0);
        assert(summaries[0].find(" failed=2") != std::string::npos);

        host.BeginGameTickTiming(2);
        assert(host.Load());
        host.Tick(31, 0);
        host.Unload();
        host.FinishGameTickTiming();
        assert(summaries.size() == 2);
        assert(summaries[1].find("[game] tick_timing game_id=2 count=1 ") == 0);
        assert(summaries[1].find(" max_frame=31 ") != std::string::npos);
        assert(summaries[1].find(" failed=0") != std::string::npos);

        host.BeginGameTickTiming(3);
        host.FinishGameTickTiming();
        assert(summaries.size() == 3);
        assert(summaries[2] == "[game] tick_timing game_id=3 count=0 max_ms=na max_frame=na "
            "max_cpu_ms=na over_8ms=0 over_16ms=0 p99_upper_ms=na p99_saturated=0 failed=0");
    }
    {
        // A native job left pending across a script reload, through the host's own lifecycle
        // (m0-sol-3, "job or receipt teardown"): Load() closes the old Lua state, which collects
        // the job's handle and releases its native work and the one-job gate, and the new state
        // starts with no handle through which the old job could publish. Only the store crosses.
        using F = ExploreFixtureSource;
        using Jobs = ScriptMap::ExploreJobs<F,SafeSpotFixtureClock>;
        WriteFile(root + L"\\game\\job.lua",
            "assert(job_kept == nil, 'a global survived the reload')\n"
            "context(1,12,77,2,0,0,100); grid('open')\n"
            "function tick(frame)\n"
            "  if frame == 1 then\n"
            "    job_kept = assert(begin{})\n"
            "    assert(job_kept:step(0) == 'running')\n"
            "    local again, why = begin{}\n"
            "    assert(again == nil and why == 'busy', 'one job at a time')\n"
            "    store.set('reload.pending', true)\n"
            "  elseif frame == 2 then\n"
            "    assert(store.get('reload.pending') and job_kept == nil, 'the new state holds no handle of the old job')\n"
            "    local fresh, why = begin{}\n"
            "    assert(fresh, 'the gate was released with the old job: ' .. tostring(why))\n"
            "    store.set('reload.fresh', (fresh:step(0)))\n"
            "    fresh:close()\n"
            "  end\n"
            "end\n");
        Script::SharedStore().erase("reload.pending");
        Script::SharedStore().erase("reload.fresh");
        Script::ScriptHost host = MakeHost(root + L"\\game\\job.lua");
        host.AddModule([](lua_State* L) {
            Jobs::Register(L);
            lua_register(L,"begin",Script::Bind<Jobs::Begin>);
            lua_register(L,"context",Script::Bind<ExploreFixtureState>);
            lua_register(L,"grid",Script::Bind<ExploreFixtureGrid>);
        });
        assert(host.Load());
        host.Tick(1, 0);
        assert(host.Running());
        const std::weak_ptr<const ScriptMap::GridSnapshot> pending = F::last;
        F::slot.reset();
        assert(!pending.expired() && "the pending job holds its capture");
        assert(host.Load() && host.Running()); // the reload: a new Lua state
        assert(pending.expired() && "the reload released the old job's native work");
        host.Tick(2, 16);
        assert(host.Running() && "the new state ran its tick");
        assert(std::get<std::string>(Script::SharedStore()["reload.fresh"]) == "running");
        host.Unload();
        F::slot.reset();
    }
    {
        WriteFile(root + L"\\game\\ffi.lua", "local ffi = require 'ffi'\nassert(ffi.sizeof('int') == 4)\n");
        Script::ScriptHost host = MakeHost(root + L"\\game\\ffi.lua");
        host.SetAllowFFI(true);
        assert(host.Load());
    }

    {
        WriteFile(root + L"\\game\\syntax.lua", "function tick(\n");
        Script::ScriptHost host = MakeHost(root + L"\\game\\syntax.lua");
        assert(!host.Load() && host.Failed());
    }

    {
        int packets = 0, points = 0;
        auto send = [&](const uint8_t* packet, size_t size) {
            assert(size == 3 && packet[0] == 0x3A && packet[1] == 3);
            ++packets;
            points += packet[2] + 1;
        };
        for (int count : { INT_MIN, -1, 0, 6, INT_MAX })
            assert(!Script::SendStatPoints(3, count, 5, send));
        assert(!Script::SendStatPoints(4, 1, 5, send));
        assert(!Script::SendStatPoints(3, 1, 0, send));
        assert(packets == 0);
        assert(Script::SendStatPoints(3, 33, 33, send));
        assert(packets == 2 && points == 33);
    }
    {
        lua_State* L = luaL_newstate();
        luaL_openlibs(L);
        for (const auto& install : Script::ModulesFor(Script::InGame)) install(L);
        if (luaL_dofile(L, CHARON_SOURCE_DIR "/tests/script_pilot_fixtures.lua")) {
            std::fprintf(stderr, "%s\n", lua_tostring(L, -1));
            assert(false && "pilot M0 fixture regressions");
        }
        lua_close(L);
    }
    // The pilot's modules, and the pilot against the incumbent (scripts/pilot/ADAPTER.md
    // section 5), each suite in a Lua state of its own.
    for (const char* suite : { CHARON_SOURCE_DIR "/tests/script_pilot_units.lua",
                               CHARON_SOURCE_DIR "/tests/script_pilot_p8floor.lua",
                               CHARON_SOURCE_DIR "/tests/script_pilot_volley_yield.lua",
                               CHARON_SOURCE_DIR "/tests/script_pilot_closefirst.lua",
                               CHARON_SOURCE_DIR "/tests/script_pilot_evasion.lua",
                               CHARON_SOURCE_DIR "/tests/script_pilot_passage.lua",
                               CHARON_SOURCE_DIR "/tests/script_pilot_yield_trace.lua",
                               CHARON_SOURCE_DIR "/tests/script_pilot_flowcombat.lua",
                               CHARON_SOURCE_DIR "/tests/script_pilot_diff.lua",
                               CHARON_SOURCE_DIR "/tests/script_autopilot_oog.lua",
                               CHARON_SOURCE_DIR "/tests/script_pilot_andyfinish.lua",
                               CHARON_SOURCE_DIR "/tests/script_pilot_duel.lua",
                               CHARON_SOURCE_DIR "/tests/script_pilot_salvage.lua",
                               CHARON_SOURCE_DIR "/tests/script_pilot_circuit.lua",
                               CHARON_SOURCE_DIR "/tests/script_pilot_facehold.lua",
                               CHARON_SOURCE_DIR "/tests/script_pilot_retreatowner.lua",
                               CHARON_SOURCE_DIR "/tests/script_pilot_potionkite.lua",
                               CHARON_SOURCE_DIR "/tests/script_pilot_kiterestock.lua",
                               CHARON_SOURCE_DIR "/tests/script_pilot_mercgate.lua",
                               CHARON_SOURCE_DIR "/tests/script_pilot_through.lua",
                               CHARON_SOURCE_DIR "/tests/script_pilot_portal_wait.lua" }) {
        lua_State* L = luaL_newstate();
        luaL_openlibs(L);
        for (const auto& install : Script::ModulesFor(Script::InGame)) install(L);
        if (luaL_dofile(L, suite)) {
            std::fprintf(stderr, "%s\n", lua_tostring(L, -1));
            assert(false && "pilot regressions");
        }
        lua_close(L);
    }
    // The economy module and macro network v0 through the native scorer (scripts/pilot/ECONOMY.md).
    {
        lua_State* L = luaL_newstate();
        luaL_openlibs(L);
        for (const auto& install : Script::ModulesFor(Script::InGame)) install(L);
        if (luaL_dofile(L, CHARON_SOURCE_DIR "/tests/script_pilot_economy.lua")) {
            std::fprintf(stderr, "%s\n", lua_tostring(L, -1));
            assert(false && "pilot economy regressions");
        }
        lua_close(L);
    }
    {
        lua_State* L = luaL_newstate();
        luaL_openlibs(L);
        for (const auto& install : Script::ModulesFor(Script::InGame)) install(L);
        if (luaL_dofile(L, CHARON_SOURCE_DIR "/tests/script_libraries.lua")) {
            std::fprintf(stderr, "%s\n", lua_tostring(L, -1));
            assert(false && "shared Lua library regressions");
        }
        if (luaL_dofile(L, CHARON_SOURCE_DIR "/tests/script_action.lua")) {
            std::fprintf(stderr, "%s\n", lua_tostring(L, -1));
            assert(false && "action execution regressions");
        }
        if (luaL_dofile(L, CHARON_SOURCE_DIR "/tests/script_observations.lua")) {
            std::fprintf(stderr, "%s\n", lua_tostring(L, -1));
            assert(false && "client observation regressions");
        }
        if (luaL_dofile(L, CHARON_SOURCE_DIR "/tests/script_leveling.lua")) {
            std::fprintf(stderr, "%s\n", lua_tostring(L, -1));
            assert(false && "leveling measurement regressions");
        }
        lua_close(L);
    }

    std::puts("script host checks passed");
    return 0;
}
