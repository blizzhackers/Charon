// The client sender's decisions, for driver parity (game.begin_send_trace).
//
// NET_D2GS_CLIENT_Send (0x478350) is the one client function that sends a game
// request with a duplicate check. Read in the 1.14d disassembly:
//   - the size is in EDI and the bytes are the one stack argument; it purges
//     4 bytes (RET 4 at 0x478540), keeps EBX, ESI, EDI and EBP, and returns
//     nothing its callers read; sizes over 0x1FF halt (0x478359..0x478380);
//   - it reads its clock once, at 0x478385 (Charon's game-paced clock,
//     GameLoop.cpp), and keeps it in EBX;
//   - by the first byte: 0x3A always sends; 0x05..0x0A and 0x0C..0x11 are
//     dropped when fewer than 50 ms have passed since the last send (0x4783B5)
//     and the bytes equal; every other opcode when fewer than 200 (0x47845E);
//   - "equal" compares the new packet's own length against the start of the
//     last sent buffer (0x7BB3B8, 512 bytes), not the old packet's length;
//   - on sending it copies the bytes into that buffer (0x4784FF), stores the
//     tick at 0x7BB5B8 (0x47850D), then calls 0x52AE50 at 0x478525. Only the
//     sender reads or writes either global (xrefs). A suppressed packet
//     returns at 0x47853B without reaching 0x478525.
// So the trace observes "sent" as the call at 0x478525 being made, and records
// the clock the sender actually read and the buffer and tick it compared with.
#pragma once

#include "script_host.h"
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <new>

namespace Game {

constexpr uint32_t SendTraceCapacity = 4096;  // rows kept; a reader drains every tick
constexpr uint32_t SendTraceReadLimit = 512;  // rows per read
constexpr uint32_t SendTraceBytes = 64;       // bytes of each packet and of the compared buffer kept
constexpr uint32_t SendTraceFrames = 8;       // return addresses kept past the caller
constexpr uint32_t SendTraceDepth = 4;        // nested sender calls followed (none seen)
constexpr uint32_t SendBufferSize = 512;      // 0x7BB3B8 .. 0x7BB5B8
constexpr uint64_t SendTraceMaxSequence = 9007199254740991ULL; // exact Lua number

// The sender's duplicate window for an opcode, in ms; 0 when it never suppresses.
inline uint32_t SendWindowMs(uint8_t opcode) noexcept {
    if (opcode == 0x3A) return 0;
    if ((opcode >= 0x05 && opcode <= 0x0A) || (opcode >= 0x0C && opcode <= 0x11)) return 50;
    return 200;
}

// What 0x478350 decides from its three inputs: the new bytes, the last sent
// buffer and tick, and the clock. Ticks are unsigned, as the sender subtracts them.
inline bool SendWouldSuppress(const uint8_t* bytes, uint32_t size, const uint8_t* last,
    uint32_t now, uint32_t lastTick) noexcept {
    const uint32_t window = SendWindowMs(size ? bytes[0] : 0);
    if (!window || now - lastTick >= window) return false;
    return size <= SendBufferSize && std::memcmp(last, bytes, size) == 0;
}

// FNV-1a, 32 bits: the whole of a packet longer than the bytes kept.
inline uint32_t SendTraceHash(const uint8_t* bytes, uint32_t size) noexcept {
    uint32_t hash = 2166136261u;
    for (uint32_t i = 0; i < size; ++i) hash = (hash ^ bytes[i]) * 16777619u;
    return hash;
}

struct SendTraceRow {
    uint64_t game;                    // Scripting::CurrentGameId() at entry, 0 outside a game
    uint32_t frame;                   // client frame at entry
    uint32_t attempt;                 // entry order in the session
    uint32_t clock;                   // the tick read at 0x478385
    uint32_t lastTick;                // 0x7BB5B8 at entry
    uint32_t size;                    // EDI at entry
    uint32_t bytesHash, lastHash;     // over `size` bytes of the packet / of the old buffer
    uint32_t caller;                  // return address at entry
    uint32_t frames[SendTraceFrames]; // EBP-chain return addresses beyond it
    uint32_t charonMask;              // bit i: address i (0 = caller) is in Charon's image, as an offset
    uint8_t frameCount, depth;
    bool clocked, predicted, reached, transported;
    uint8_t bytes[SendTraceBytes], last[SendTraceBytes];
};

struct SendTraceScope {
    uint64_t session, start;
};

struct SendTraceCounters {
    uint64_t attempts, offThread, overflow;
};

struct SendTraceBatch {
    SendTraceRow rows[SendTraceReadLimit];
    SendTraceScope scope;
    uint64_t cursor, latest, lost;
    uint32_t count;
};

// Rows are completed when the sender returns (the decision is known then);
// a nested call would complete first, so `attempt` keeps the entry order.
class SendTraceRecorder {
public:
    SendTraceScope Scope() const noexcept { return scope; }
    SendTraceCounters Counters() const noexcept { return counters; }
    bool CanOpen() const noexcept { return !scope.session && sessions < SendTraceMaxSequence; }
    SendTraceScope Open(uint32_t thread) noexcept {
        if (!CanOpen()) return scope;
        scope = {++sessions,latest};
        owner = thread;
        depth = 0;
        counters = {};
        return scope;
    }
    void Close() noexcept { scope = {}; owner = 0; depth = 0; }

    // At entry: everything but the clock and the decision. `last` is the
    // sender's buffer (SendBufferSize bytes) and `lastTick` its tick.
    void Enter(uint32_t thread, uint64_t game, uint32_t frame, const uint8_t* bytes, uint32_t size,
        const uint8_t* last, uint32_t lastTick, uint32_t caller, const uint32_t* frames,
        uint32_t frameCount, uint32_t charonMask) noexcept {
        if (!scope.session) return;
        if (thread != owner) { ++counters.offThread; return; }
        ++counters.attempts;
        if (depth >= SendTraceDepth) { ++depth; ++counters.overflow; return; }
        SendTraceRow& row = pending[depth];
        row = {};
        row.game = game;
        row.frame = frame;
        row.attempt = uint32_t(counters.attempts);
        row.lastTick = lastTick;
        row.size = size;
        const uint32_t compared = (std::min)(size,SendBufferSize);
        row.bytesHash = SendTraceHash(bytes,compared);
        row.lastHash = SendTraceHash(last,compared);
        std::memcpy(row.bytes,bytes,(std::min)(compared,SendTraceBytes));
        std::memcpy(row.last,last,(std::min)(compared,SendTraceBytes));
        row.caller = caller;
        row.frameCount = uint8_t((std::min)(frameCount,SendTraceFrames));
        for (uint32_t i = 0; i < row.frameCount; ++i) row.frames[i] = frames[i];
        row.charonMask = charonMask;
        row.depth = uint8_t(depth);
        // Whole copies, for the decision the code would make once the clock is read.
        std::memcpy(compareBytes[depth],bytes,compared);
        std::memcpy(compareLast[depth],last,compared);
        compareSize[depth] = compared;
        ++depth;
    }
    void Clock(uint32_t thread, uint32_t clock) noexcept {
        SendTraceRow* row = Top(thread);
        if (!row || row->clocked) return;
        const uint32_t slot = depth - 1;
        row->clocked = true;
        row->clock = clock;
        row->predicted = SendWouldSuppress(compareBytes[slot],compareSize[slot],compareLast[slot],clock,row->lastTick);
    }
    void Reached(uint32_t thread) noexcept {
        if (SendTraceRow* row = Top(thread)) row->reached = true;
    }
    void Transported(uint32_t thread, bool accepted) noexcept {
        if (SendTraceRow* row = Top(thread)) row->transported = accepted;
    }
    void Exit(uint32_t thread) noexcept {
        if (!scope.session || thread != owner || !depth) return;
        --depth;
        if (depth >= SendTraceDepth || latest == SendTraceMaxSequence) return;
        rows[latest++ % SendTraceCapacity] = pending[depth];
    }

    bool Read(uint64_t after, uint32_t limit, SendTraceBatch& out) const noexcept {
        if (!scope.session || after < scope.start || after > latest || limit > SendTraceReadLimit) return false;
        const uint64_t oldest = latest - (std::min)(latest - scope.start, uint64_t(SendTraceCapacity));
        const uint64_t first = (std::max)(after,oldest);
        out.scope = scope;
        out.lost = first - after;
        out.latest = latest;
        out.count = uint32_t((std::min)(latest - first,uint64_t(limit)));
        out.cursor = first + out.count;
        for (uint32_t i = 0; i < out.count; ++i) out.rows[i] = rows[(first + i) % SendTraceCapacity];
        return true;
    }

private:
    SendTraceRow* Top(uint32_t thread) noexcept {
        if (!scope.session || thread != owner || !depth || depth > SendTraceDepth) return nullptr;
        return &pending[depth - 1];
    }

    SendTraceRow rows[SendTraceCapacity];
    SendTraceRow pending[SendTraceDepth];
    uint8_t compareBytes[SendTraceDepth][SendBufferSize], compareLast[SendTraceDepth][SendBufferSize];
    uint32_t compareSize[SendTraceDepth] = {};
    uint64_t latest = 0, sessions = 0;
    uint32_t depth = 0, owner = 0;
    SendTraceScope scope{};
    SendTraceCounters counters{};
};

// The sender's remembered state, read without calling it.
struct SendTraceState {
    uint32_t lastTick, packetsSent, bytesSent, frame;
    uint64_t game;
    uint8_t last[SendBufferSize];
};

inline void SendTraceHex(char* out, const uint8_t* bytes, uint32_t count) noexcept {
    static const char digits[] = "0123456789abcdef";
    for (uint32_t i = 0; i < count; ++i) {
        out[2 * i] = digits[bytes[i] >> 4];
        out[2 * i + 1] = digits[bytes[i] & 15];
    }
    out[2 * count] = 0;
}

// A Game.exe address as it is ("0x4785a6"); one in Charon's image as an
// offset ("C+0x1a2b"), which Charon.map resolves and which does not move with
// the DLL's load address.
inline void SendTraceAddress(char* out, size_t size, uint32_t address, bool charon) noexcept {
    std::snprintf(out,size,charon ? "C+0x%x" : "0x%x",address);
}

inline int PushSendTraceBatch(lua_State* L, const SendTraceBatch& batch) {
    lua_createtable(L,int(batch.count),0);
    char hex[2 * SendTraceBytes + 1];
    char stack[(SendTraceFrames + 1) * 16];
    for (uint32_t i = 0; i < batch.count; ++i) {
        const SendTraceRow& row = batch.rows[i];
        lua_createtable(L,0,24);
        Script::SetField(L,"sequence",double(batch.cursor - batch.count + i + 1));
        Script::SetField(L,"session",double(batch.scope.session));
        Script::SetField(L,"attempt",double(row.attempt));
        Script::SetField(L,"depth",int(row.depth));
        Script::SetField(L,"game",double(row.game));
        Script::SetField(L,"frame",double(row.frame));
        Script::SetField(L,"size",double(row.size));
        const uint32_t kept = (std::min)(row.size,SendTraceBytes);
        Script::SetField(L,"opcode",int(row.size ? row.bytes[0] : 0));
        SendTraceHex(hex,row.bytes,kept);
        Script::SetField(L,"bytes",hex);
        SendTraceHex(hex,row.last,kept);
        Script::SetField(L,"last_bytes",hex);
        Script::SetField(L,"truncated",row.size > SendTraceBytes);
        Script::SetField(L,"bytes_hash",double(row.bytesHash));
        Script::SetField(L,"last_hash",double(row.lastHash));
        Script::SetField(L,"last_tick",double(row.lastTick));
        if (row.clocked) {
            Script::SetField(L,"clock",double(row.clock));
            Script::SetField(L,"since_last",double(uint32_t(row.clock - row.lastTick)));
        }
        Script::SetField(L,"window",double(SendWindowMs(row.size ? row.bytes[0] : 0)));
        Script::SetField(L,"predicted",row.predicted ? "suppress" : "send");
        Script::SetField(L,"decision",row.reached ? "sent" : "suppressed");
        if (row.reached) Script::SetField(L,"transported",row.transported);
        size_t used = 0;
        stack[0] = 0;
        for (uint32_t k = 0; k <= row.frameCount && used + 16 < sizeof(stack); ++k) {
            const uint32_t address = k ? row.frames[k - 1] : row.caller;
            char one[16];
            SendTraceAddress(one,sizeof(one),address,(row.charonMask >> k) & 1);
            if (!k) Script::SetField(L,"caller",one);
            else {
                const int n = std::snprintf(stack + used,sizeof(stack) - used,used ? " %s" : "%s",one);
                if (n > 0) used += size_t(n);
            }
        }
        Script::SetField(L,"stack",stack);
        lua_rawseti(L,-2,int(i)+1);
    }
    lua_pushnumber(L,double(batch.cursor));
    lua_pushnumber(L,double(batch.latest));
    lua_pushnumber(L,double(batch.lost));
    return 4;
}

// Source owns the client patches and reads the sender's globals. The
// standalone host uses these exact Lua methods with a synthetic source.
template<class Source>
struct SendTrace {
    inline static SendTraceRecorder recorder;

    static int Begin(lua_State* L) {
        if (lua_gettop(L) != 0) throw Script::Error("send trace takes no arguments");
        if (recorder.Scope().session) return Unavailable(L,"busy");
        auto* handle = new (lua_newuserdata(L,sizeof(Handle))) Handle{};
        handle->identity = reinterpret_cast<uintptr_t>(handle);
        luaL_getmetatable(L,Metatable);
        lua_setmetatable(L,-2);
        // Arm only after allocating and rooting the Lua owner.
        if (recorder.Scope().session) return Unavailable(L,"busy");
        if (!recorder.CanOpen()) return Unavailable(L,"session_limit");
        if (!Source::Install()) return Unavailable(L,"unexpected_sender_bytes");
        handle->scope = recorder.Open(Source::Thread());
        return 1;
    }

    static int Read(lua_State* L) {
        if (lua_gettop(L) > 3) throw Script::Error("send trace read takes cursor and limit");
        const bool defaultAfter = lua_isnoneornil(L,2);
        const double after = defaultAfter ? 0 : Script::ArgNumber(L,2);
        const int limit = Script::OptInt(L,3,SendTraceReadLimit);
        if (!(after >= 0 && after <= double(SendTraceMaxSequence)) || std::floor(after) != after)
            throw Script::Error("send trace cursor must be a nonnegative exact integer");
        if (limit < 0 || uint32_t(limit) > SendTraceReadLimit)
            throw Script::Error("send trace limit must be 0..512");
        const auto scope = Require(L).scope;
        if (!scope.session || scope.session != recorder.Scope().session) return Unavailable(L,"closed");
        // Lua owns the batch; freeze it before any allocation can run a finalizer.
        auto* batch = static_cast<SendTraceBatch*>(lua_newuserdata(L,sizeof(SendTraceBatch)));
        if (scope.session != recorder.Scope().session) return Unavailable(L,"closed");
        if (!recorder.Read(defaultAfter ? scope.start : uint64_t(after),uint32_t(limit),*batch))
            throw Script::Error("send trace cursor outside this session");
        return PushSendTraceBatch(L,*batch);
    }

    // The sender's remembered packet and tick now, its send counters, and the
    // session's own: what a comparison needs at a window's start.
    static int State(lua_State* L) {
        if (lua_gettop(L) != 1) throw Script::Error("send trace state takes no arguments");
        const auto scope = Require(L).scope;
        if (!scope.session || scope.session != recorder.Scope().session) return Unavailable(L,"closed");
        SendTraceState state{};
        Source::ReadState(state);
        const SendTraceCounters counters = recorder.Counters();
        char hex[2 * SendBufferSize + 1];
        lua_createtable(L,0,10);
        Script::SetField(L,"session",double(scope.session));
        Script::SetField(L,"game",double(state.game));
        Script::SetField(L,"frame",double(state.frame));
        Script::SetField(L,"last_tick",double(state.lastTick));
        SendTraceHex(hex,state.last,SendBufferSize);
        Script::SetField(L,"last_buffer",hex);
        Script::SetField(L,"packets_sent",double(state.packetsSent));
        Script::SetField(L,"bytes_sent",double(state.bytesSent));
        Script::SetField(L,"attempts",double(counters.attempts));
        Script::SetField(L,"off_thread",double(counters.offThread));
        Script::SetField(L,"overflow",double(counters.overflow));
        return 1;
    }

    static void Stop() {
        if (!recorder.Scope().session) return;
        recorder.Close();
        Source::Uninstall();
    }

    static int Close(lua_State* L) {
        if (lua_gettop(L) != 1) throw Script::Error("send trace close takes no arguments");
        auto& handle = Require(L);
        if (handle.scope.session && handle.scope.session == recorder.Scope().session) Stop();
        handle.scope = {};
        return 0;
    }

    static void Register(lua_State* L) {
        luaL_newmetatable(L,Metatable);
        lua_pushliteral(L,"send trace");
        lua_setfield(L,-2,"__metatable");
        lua_pushcfunction(L,Script::Bind<Close>);
        lua_setfield(L,-2,"__gc");
        static const luaL_Reg methods[] = {
            { "read", Script::Bind<Read> },
            { "state", Script::Bind<State> },
            { "close", Script::Bind<Close> },
            { nullptr, nullptr },
        };
        lua_newtable(L);
        luaL_setfuncs(L,methods,0);
        lua_setfield(L,-2,"__index");
        lua_pop(L,1);
    }

private:
    static constexpr const char* Metatable = "charon.game.send_trace";
    struct Handle { uintptr_t identity; SendTraceScope scope; };

    static Handle& Require(lua_State* L) {
        if (lua_type(L,1) != LUA_TUSERDATA || lua_objlen(L,1) != sizeof(Handle) || !lua_getmetatable(L,1))
            throw Script::Error("invalid send trace");
        luaL_getmetatable(L,Metatable);
        const bool matches = lua_rawequal(L,-1,-2) != 0;
        lua_pop(L,2);
        void* memory = lua_touserdata(L,1);
        uintptr_t identity;
        std::memcpy(&identity,memory,sizeof(identity));
        if (!matches || identity != reinterpret_cast<uintptr_t>(memory))
            throw Script::Error("invalid send trace");
        return *static_cast<Handle*>(memory);
    }

    static int Unavailable(lua_State* L, const char* reason) {
        lua_pushnil(L);
        lua_pushstring(L,reason);
        return 2;
    }
};

} // namespace Game
