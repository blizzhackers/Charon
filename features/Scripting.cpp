/**
 * Runs the Lua automation scripts given on the command line:
 *   -oogscript <file>   ticks out of game for the whole session
 *   -gamescript <file>  loads fresh for each game and ticks while in game
 *   -luaffi             lets scripts require LuaJIT's FFI (unchecked memory access)
 *   -yarb-log-pipe <id> sends diagnostics to an opt-in local harness collector
 * In game, `/lua reload` and `/lua stop` control the game script and `/lua mem`
 * reports the Lua heaps, the bindings' caches and Game.exe's private bytes.
 * In a game, ticks follow the game's own frames (25 a second at the stock rate) and
 * the script clock counts 40 ms for each, so scripts see game time at any frame rate. Relative paths resolve from Game.exe's
 * folder. Scripts reload when their files change.
 */
#include "headers/feature.h"
#include "headers/frame_wait.h"
#include "headers/common.h"
#include "headers/remote.h"
#include "headers/script_game.h"
#include "headers/script_host.h"
#include "headers/script_log_pipe.h"
#include <psapi.h>
#include <shellapi.h>
#include <share.h>
#include <cstdio>
#include <memory>
#include "headers/work_deadline.h"
#include "headers/thread_cpu.h"

namespace Scripting {

namespace {

std::wstring oogPath, gamePath;
bool allowFFI = false, gameActive = false, gameStopped = false;
bool autopilotFailureExitAttempted = false;
// Exact Lua numbers through 2^53-1; process-local like Script::SharedStore.
// Script unload/reload and area changes never advance this game sequence.
const uint64_t MaxGameId = 9007199254740991ULL;
uint64_t gameSequence = 0, gameId = 0;
// Chat commands are applied from the guarded loop, never inside a Lua call.
enum class ChatRequest { None, Reload, Stop } chatRequest = ChatRequest::None;
std::unique_ptr<Script::ScriptHost> oogHost, gameHost;
uint32_t oogFrame = 0, gameFrame = 0;
double oogNextTick = 0, oogReloadCheck = 0, gameReloadCheck = 0;
// One step of the game's logic is 40 ms of game time. Menus have no frames of
// their own: there the same interval is measured on the wall clock.
const double TickIntervalMs = 40.0;
// A longer gap in the frame count is a new game or a reset counter, not time that passed.
const uint32_t FrameGapLimit = 250;
// The script clock: game time while a game runs, wall time otherwise.
double scriptClockMs = 0, clockWallMs = 0;
uint32_t clockFrame = 0;
// A deterministic run budgets this much between games. Longer menus retain
// their actual cost. Both clock modes align each entry so that subtracting
// in-game timestamps gives an exact number of frame milliseconds, even if
// the menu used more than its allowance. The menus between games took 1.0 s at the
// median and 2.1 s at most over 857 games at twelve workers; a player's save and
// exit and new game takes some seconds.
const double MenuAllowanceMs = 5000.0;
double gameClockEndMs = 0;
bool clockInGame = false;
FILE* logFile = nullptr;
ScriptLogPipe::Writer logPipe;
LARGE_INTEGER clockStart, clockFrequency;
const char* currentContext = "oog";
// Some menu handlers run nested message pumps that call the loops again.
bool inTick = false;

struct TickScope {
    TickScope() { inTick = true; }
    ~TickScope() { inTick = false; }
};

double NowMs() {
    LARGE_INTEGER now;
    QueryPerformanceCounter(&now);
    return double(now.QuadPart - clockStart.QuadPart) * 1000.0 / double(clockFrequency.QuadPart);
}

std::wstring ResolvePath(const std::wstring& path) {
    std::wstring joined = path;
    const bool absolute = path.size() > 1 && (path[1] == L':' || (path[0] == L'\\' && path[1] == L'\\'));
    if (!absolute) {
        wchar_t exe[MAX_PATH];
        const DWORD length = GetModuleFileNameW(nullptr, exe, MAX_PATH);
        if (length && length < MAX_PATH) {
            std::wstring dir(exe, length);
            joined = dir.substr(0, dir.find_last_of(L"\\/") + 1) + path;
        }
    }
    wchar_t full[MAX_PATH];
    const DWORD length = GetFullPathNameW(joined.c_str(), MAX_PATH, full, nullptr);
    return length && length < MAX_PATH ? std::wstring(full, length) : joined;
}

void WriteLog(const std::string& text) {
    // Script diagnostics stay in the file instead of flooding the game screen.
    if (!logFile && !logPipe.Active()) return;
    // A deterministic run stamps each line with the client frame, so that two
    // replays can be compared for when things happened, not only what.
    const std::string line = ::Deterministic() ? "f" + std::to_string(*Game::ClientFrame) + " " + text : text;
    SYSTEMTIME time;
    GetLocalTime(&time);
    if (logPipe.Active()) {
        logPipe.Write(line,time,GetCurrentProcessId());
        return;
    }
    fprintf(logFile, "%02d:%02d:%02d.%03d [%lu] %s\n", time.wHour, time.wMinute, time.wSecond,
        time.wMilliseconds, GetCurrentProcessId(), line.c_str());
    fflush(logFile);
}

// Logs hardware faults with enough context to find them: faulting address as
// module+offset, data address, and the last script binding entered (resolve
// Charon offsets with Charon.map). Only logs; the game's handlers still run.
LONG CALLBACK CrashTracer(EXCEPTION_POINTERS* info) {
    const DWORD code = info->ExceptionRecord->ExceptionCode;
    const bool fault = code == EXCEPTION_ACCESS_VIOLATION || code == EXCEPTION_ILLEGAL_INSTRUCTION
        || code == EXCEPTION_INT_DIVIDE_BY_ZERO || code == EXCEPTION_STACK_OVERFLOW
        || code == EXCEPTION_PRIV_INSTRUCTION || code == EXCEPTION_ARRAY_BOUNDS_EXCEEDED
        || code == 0xC0000409;
    static LONG reports = 0;
    if (!fault || !logFile || InterlockedIncrement(&reports) > 8) return EXCEPTION_CONTINUE_SEARCH;
    auto describe = [](void* address, char* out, size_t size) {
        HMODULE module = nullptr;
        char name[MAX_PATH] = "?";
        if (GetModuleHandleExA(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
            static_cast<LPCSTR>(address), &module) && module) {
            GetModuleFileNameA(module, name, MAX_PATH);
            const char* base = strrchr(name, '\\');
            sprintf_s(out, size, "%s+0x%X", base ? base + 1 : name, unsigned(uintptr_t(address) - uintptr_t(module)));
        }
        else sprintf_s(out, size, "0x%p", address);
    };
    char where[MAX_PATH + 32], binding[MAX_PATH + 32];
    describe(info->ExceptionRecord->ExceptionAddress, where, sizeof(where));
    if (Script::LastBinding) describe(Script::LastBinding, binding, sizeof(binding));
    else strcpy_s(binding, "none");
    const ULONG_PTR* params = info->ExceptionRecord->ExceptionInformation;
    fprintf(logFile, "[%lu] fault 0x%08lX at %s (Game.exe VA 0x%08lX), %s 0x%08lX; in tick: %s; last binding %s\n",
        GetCurrentProcessId(), code, where, (unsigned long)info->ContextRecord->Eip,
        info->ExceptionRecord->NumberParameters > 1 ? (params[0] ? "writing" : "reading") : "data",
        info->ExceptionRecord->NumberParameters > 1 ? (unsigned long)params[1] : 0ul,
        inTick ? currentContext : "no", binding);
    // Thread, registers and code addresses found on the stack (likely return
    // addresses): enough to tell the game's worker threads apart and to see
    // who called into the faulting function.
    const CONTEXT* c = info->ContextRecord;
    fprintf(logFile, "[%lu]   thread %lu, eax %08lX ebx %08lX ecx %08lX edx %08lX esi %08lX edi %08lX ebp %08lX esp %08lX\n",
        GetCurrentProcessId(), GetCurrentThreadId(), c->Eax, c->Ebx, c->Ecx, c->Edx, c->Esi, c->Edi, c->Ebp, c->Esp);
    // Which thread this is: where it was started (ThreadQuerySetWin32StartAddress).
    {
        using Query = LONG(NTAPI*)(HANDLE, int, void*, ULONG, ULONG*);
        HMODULE ntdll = GetModuleHandleA("ntdll.dll");
        Query query = ntdll ? reinterpret_cast<Query>(GetProcAddress(ntdll, "NtQueryInformationThread")) : nullptr;
        void* start = nullptr;
        if (query && query(GetCurrentThread(), 9, &start, sizeof(start), nullptr) >= 0 && start) {
            char begun[MAX_PATH + 32];
            describe(start, begun, sizeof(begun));
            fprintf(logFile, "[%lu]   thread started at %s\n", GetCurrentProcessId(), begun);
        }
    }
    // What edi and esi point at, when they point into a loaded module's data
    // (a lock the fault is about, for one): 32 bytes of each.
    for (const DWORD pointer : { c->Edi, c->Esi }) {
        HMODULE module = nullptr;
        MEMORY_BASIC_INFORMATION memory;
        if (pointer > 0x10000 && GetModuleHandleExA(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                reinterpret_cast<LPCSTR>(uintptr_t(pointer)), &module) && module
            && VirtualQuery(reinterpret_cast<void*>(uintptr_t(pointer)), &memory, sizeof(memory))
            && memory.State == MEM_COMMIT && (memory.Protect & (PAGE_READWRITE | PAGE_READONLY | PAGE_WRITECOPY))
            && uintptr_t(memory.BaseAddress) + memory.RegionSize >= uintptr_t(pointer) + 32) {
            const DWORD* words = reinterpret_cast<const DWORD*>(uintptr_t(pointer));
            fprintf(logFile, "[%lu]   at %08lX: %08lX %08lX %08lX %08lX %08lX %08lX %08lX %08lX\n", GetCurrentProcessId(), pointer,
                words[0], words[1], words[2], words[3], words[4], words[5], words[6], words[7]);
        }
    }
    const NT_TIB* tib = reinterpret_cast<const NT_TIB*>(NtCurrentTeb());
    const uintptr_t* slot = reinterpret_cast<const uintptr_t*>(c->Esp);
    const uintptr_t* top = reinterpret_cast<const uintptr_t*>(tib->StackBase);
    int found = 0;
    // (Forty of them: with twelve, a fault inside ntdll listed ntdll's own
    // frames and data pointers and stopped short of the game code that called.)
    for (int i = 0; i < 1024 && slot + i < top && found < 40; ++i) {
        const uintptr_t value = slot[i];
        HMODULE module = nullptr;
        if (value > 0x10000 && GetModuleHandleExA(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
            reinterpret_cast<LPCSTR>(value), &module) && module) {
            char frame[MAX_PATH + 32];
            describe(reinterpret_cast<void*>(value), frame, sizeof(frame));
            fprintf(logFile, "[%lu]   stack +0x%03X: %s\n", GetCurrentProcessId(), unsigned(i * 4), frame);
            ++found;
        }
    }
    fflush(logFile);
    return EXCEPTION_CONTINUE_SEARCH;
}

std::unique_ptr<Script::ScriptHost> CreateHost(const char* name, const std::wstring& path, int context) {
    auto host = std::make_unique<Script::ScriptHost>(name, path, WriteLog);
    host->SetAllowFFI(allowFFI);
    for (const Script::ModuleInstaller& installer : Script::ModulesFor(context)) host->AddModule(installer);
    return host;
}

bool InGame() {
    return Game::Player() && Game::UnitLevelId(Game::Player()) && !Game::LeavingGame();
}

// Advances the script clock and returns how many game frames passed (0 out of
// game). Scripts time everything with this clock, so a game that runs faster
// or slower than 25 frames a second plays the same.
// A deterministic run counts the frames of a game from the moment the client holds a
// player until the menus take over again (gameActive), leaving and loading levels
// included, and wall time only when there is no game at all. InGame() is false through
// a save and exit and while a level loads; counted on the wall clock there, one leave
// added 15 s of machine time to the clock (seed 1001, game 3). Ticks still follow
// InGame().
bool clockInSession = false;
uint32_t sessionFrame = 0;
uint32_t AdvanceDeterministicClock(double wall, bool inGame) {
    uint32_t frames = 0;
    const bool session = Game::Player() != nullptr || gameActive;
    const uint32_t frame = *Game::ClientFrame;
    if (session && clockInSession) {
        uint32_t passed = frame - sessionFrame;
        if (passed > FrameGapLimit) passed = 1;
        sessionFrame = frame;
        scriptClockMs += passed * TickIntervalMs;
        if (inGame && clockInGame) frames = passed;
    }
    else if (session) {
        // A game begins: at the last one's end plus the menus' allowance.
        scriptClockMs += wall - clockWallMs;
        const double entry = gameClockEndMs + MenuAllowanceMs;
        if (entry >= scriptClockMs) scriptClockMs = entry;
        else WriteLog("deterministic: the menus took longer than their allowance; this replay may differ (clock "
            + std::to_string(scriptClockMs) + ", last game ended at " + std::to_string(gameClockEndMs) + ")");
        scriptClockMs = FrameWait::GameClockEntryMs(scriptClockMs);
        sessionFrame = frame;
    }
    else {
        if (clockInSession) gameClockEndMs = scriptClockMs;
        scriptClockMs += wall - clockWallMs;
    }
    clockInSession = session;
    clockInGame = inGame;
    clockFrame = frame;
    clockWallMs = wall;
    return frames;
}

uint32_t AdvanceClock() {
    const double wall = NowMs();
    const bool inGame = InGame();
    if (::Deterministic()) return AdvanceDeterministicClock(wall, inGame);
    uint32_t frames = 0;
    if (inGame && clockInGame) {
        const uint32_t frame = *Game::ClientFrame;
        frames = frame - clockFrame;
        if (frames > FrameGapLimit) frames = 1;
        clockFrame = frame;
        scriptClockMs += frames * TickIntervalMs;
    }
    else {
        scriptClockMs += wall - clockWallMs;
        if (inGame) {
            scriptClockMs = FrameWait::GameClockEntryMs(scriptClockMs);
            clockFrame = *Game::ClientFrame;
        }
    }
    clockInGame = inGame;
    clockWallMs = wall;
    return frames;
}

bool TickDue(double& next) {
    const double now = NowMs();
    if (now < next) return false;
    // After a stall, resume the cadence instead of replaying missed ticks.
    next = now - next > TickIntervalMs ? now + TickIntervalMs : next + TickIntervalMs;
    return true;
}

// Reloads a changed script, checking about twice a second of wall time.
void ReloadIfChanged(Script::ScriptHost& host, double& nextCheck) {
    const double now = NowMs();
    if (now < nextCheck) return;
    nextCheck = now + 480;
    if (host.SourcesChanged()) {
        host.Log("source changed, reloading");
        host.Load();
    }
}

int CharonContext(lua_State* L) {
    lua_pushstring(L, currentContext);
    return 1;
}

int CharonFrame(lua_State* L) {
    lua_pushnumber(L, strcmp(currentContext, "game") == 0 ? gameFrame : oogFrame);
    return 1;
}

int CharonClientFrame(lua_State* L) {
    if (CurrentGameId()) lua_pushnumber(L, *Game::ClientFrame);
    else lua_pushnil(L);
    return 1;
}

int CharonGameId(lua_State* L) {
    // A leave can begin before oogLoop tears down the host. Never expose the
    // previous instance while the client is loading/leaving or outside a game.
    const uint64_t id = CurrentGameId();
    if (id) lua_pushnumber(L, double(id));
    else lua_pushnil(L);
    return 1;
}

int CharonNow(lua_State* L) {
    lua_pushnumber(L, scriptClockMs);
    return 1;
}

// Deterministic budgets (-deterministic or CHARON_DETERMINISTIC, for training): the
// scripts' planning windows are measured on this clock, so under it they read the
// script clock instead, which stands still within a frame. Every frame then plans
// the same whatever the load, and a run replays exactly (with -seed, the game's own
// RNG is fixed too: RollSeed 0x52C280). Native allowances stop binding as well
// (WorkDeadline::IgnoreWallTime). Live play keeps real time.
bool DeterministicBudgets() { return ::Deterministic(); }

int CharonWall(lua_State* L) {
    lua_pushnumber(L, DeterministicBudgets() ? scriptClockMs : NowMs());
    return 1;
}

// charon.cpu() -> milliseconds of processor time the calling thread (the game's main thread, where
// every script runs) has used since it started, user and kernel mode (headers/thread_cpu.h). The
// difference across a span is the time the thread ran in it; wall time above that is time it
// waited. Real time on every clock setting, so for measuring only, never for deciding: under
// -deterministic its value differs from run to run.
int CharonCpu(lua_State* L) {
    lua_pushnumber(L, ThreadCpu::Ms());
    return 1;
}

// Game.exe's private bytes: everything it has committed for itself, game and Charon alike.
size_t ProcessBytes() {
    PROCESS_MEMORY_COUNTERS_EX counters = {};
    counters.cb = sizeof(counters);
    if (!K32GetProcessMemoryInfo(GetCurrentProcess(), reinterpret_cast<PROCESS_MEMORY_COUNTERS*>(&counters), sizeof(counters))) return 0;
    return counters.PrivateUsage;
}

// charon.memory() -> { oog, game (Lua heap bytes, absent without that script), map, ..., process }
int CharonMemory(lua_State* L) {
    lua_newtable(L);
    if (oogHost && oogHost->HeapBytes()) Script::SetField(L, "oog", double(oogHost->HeapBytes()));
    if (gameHost && gameHost->HeapBytes()) Script::SetField(L, "game", double(gameHost->HeapBytes()));
    for (const auto& [name, bytes] : Script::MemoryUse()) Script::SetField(L, name.c_str(), double(bytes));
    Script::SetField(L, "process", double(ProcessBytes()));
    return 1;
}

std::string Megabytes(size_t bytes) {
    char text[32];
    sprintf_s(text, "%.1f MB", double(bytes) / (1024.0 * 1024.0));
    return text;
}

void ReportMemory() {
    std::string line = "memory: Lua";
    line += " oog " + (oogHost && oogHost->HeapBytes() ? Megabytes(oogHost->HeapBytes()) : std::string("-"));
    line += ", game " + (gameHost && gameHost->HeapBytes() ? Megabytes(gameHost->HeapBytes()) : std::string("-"));
    for (const auto& [name, bytes] : Script::MemoryUse()) line += "; " + name + " " + Megabytes(bytes);
    line += "; Game.exe private " + Megabytes(ProcessBytes());
    gamelog << COLOR(0) << Script::Widen(line) << std::endl;
    WriteLog(line);
}

// charon.overlay(lines | nil): lines of text kept in the upper right corner
// of the game screen while the automap is not shown; nil or an empty table
// takes them away. They stay until replaced, across games: a script that
// wants them gone says so. At most OverlayLines of OverlayChars characters.
const size_t OverlayLines = 12, OverlayChars = 64;
std::vector<std::wstring> overlay;
int CharonOverlay(lua_State* L) {
    std::vector<std::wstring> lines;
    if (!lua_isnoneornil(L, 1)) {
        if (lua_type(L, 1) != LUA_TTABLE) throw Script::Error("bad argument #1 (table or nil expected)");
        const size_t count = lua_objlen(L, 1);
        if (count > OverlayLines) throw Script::Error("too many overlay lines");
        for (size_t i = 1; i <= count; ++i) {
            lua_rawgeti(L, 1, (int)i);
            const char* text = lua_type(L, -1) == LUA_TSTRING ? lua_tostring(L, -1) : nullptr;
            std::string line = text ? text : "";
            lua_pop(L, 1);
            if (!text) throw Script::Error("overlay lines must be strings");
            if (line.size() > OverlayChars) line.resize(OverlayChars);
            lines.push_back(Script::Widen(line));
        }
    }
    overlay.swap(lines);
    return 0;
}

int CharonLog(lua_State* L) {
    const std::string text = Script::ArgString(L, 1);
    if (Script::ScriptHost* host = Script::HostFor(L)) host->Log(text);
    return 0;
}

int CharonLogPipeActive(lua_State* L) {
    lua_pushboolean(L, logPipe.CanWrite());
    return 1;
}

int CharonLogPipeStop(lua_State* L) {
    LONG grid;
    const auto state = logPipe.Stop(&grid);
    if (state == ScriptLogPipe::StopState::Unavailable) lua_pushnil(L);
    else lua_pushboolean(L, state == ScriptLogPipe::StopState::Requested);
    if (grid == 1 || grid == 2) {
        lua_pushboolean(L, grid == 2);
        return 2;
    }
    return 1;
}

const bool registered = (Script::RegisterModule(Script::AnyContext, [](lua_State* L) {
    static const luaL_Reg functions[] = {
        { "context", Script::Bind<CharonContext> },
        { "frame", Script::Bind<CharonFrame> },
        { "client_frame", Script::Bind<CharonClientFrame> },
        { "game_id", Script::Bind<CharonGameId> },
        { "now", Script::Bind<CharonNow> },
        { "wall", Script::Bind<CharonWall> },
        { "cpu", Script::Bind<CharonCpu> },
        { "log", Script::Bind<CharonLog> },
        { "log_pipe_active", Script::Bind<CharonLogPipeActive> },
        { "log_pipe_stop", Script::Bind<CharonLogPipeStop> },
        { "overlay", Script::Bind<CharonOverlay> },
        { "memory", Script::Bind<CharonMemory> },
        { nullptr, nullptr },
    };
    lua_newtable(L);
    luaL_setfuncs(L, functions, 0);
    Script::SetField(L, "version", Script::Narrow(version));
    lua_setglobal(L, "charon");
}), true);

}

uint64_t CurrentGameId() {
    return gameActive && gameId && InGame() ? gameId : 0;
}

class : public Feature {
public:
    void init() {
        WorkDeadline::IgnoreWallTime = DeterministicBudgets();
        QueryPerformanceCounter(&clockStart);
        QueryPerformanceFrequency(&clockFrequency);
        clockWallMs = NowMs();
        ThreadCpu::Start(); // the cycle rate's calibration runs from here

        int argc = 0;
        std::wstring logToken;
        bool logPipeRequested = false;
        LPWSTR* argv = CommandLineToArgvW(GetCommandLineW(), &argc);
        for (int c = 0; argv && c < argc; c++) {
            if (!_wcsicmp(argv[c], L"-oogscript") && c + 1 < argc) oogPath = ResolvePath(argv[++c]);
            else if (!_wcsicmp(argv[c], L"-gamescript") && c + 1 < argc) gamePath = ResolvePath(argv[++c]);
            else if (!_wcsicmp(argv[c], L"-luaffi")) allowFFI = true;
            else if (!_wcsicmp(argv[c], L"-yarb-log-pipe")) {
                logPipeRequested = true;
                if (c + 1 < argc && argv[c+1][0] != L'-') logToken = argv[++c];
            }
        }
        LocalFree(argv);

        if (oogPath.empty() && gamePath.empty()) return;
        const std::wstring logPath = std::wstring(saveDir) + L"\\lua.log";
        logFile = _wfsopen(logPath.c_str(), L"a", _SH_DENYNO);
        if (logPipeRequested) {
            const DWORD error = logPipe.Start(logToken.c_str());
            if (error) WriteLog("log transport: pipe startup failed (Win32 " + std::to_string(error) + "); using lua.log");
        }
        AddVectoredExceptionHandler(1, CrashTracer);
        // Where charon.wall's zero lies on the machine's performance counter, so that a record kept
        // outside the process on that counter (the harness's load sampler) lines up with this one.
        {
            char line[96];
            sprintf_s(line, "clock: charon.wall 0 at performance counter %.3f ms",
                double(clockStart.QuadPart) * 1000.0 / double(clockFrequency.QuadPart));
            WriteLog(line);
        }
        // Where each loaded module sits, once: an address seen from outside the
        // process (a sampling profiler, a debugger) resolves against this list
        // and Charon.map. Modules loaded later (a driver on first draw) are not in it.
        HMODULE modules[256];
        DWORD needed = 0;
        if (EnumProcessModules(GetCurrentProcess(), modules, sizeof(modules), &needed)) {
            for (DWORD i = 0; i < needed / sizeof(HMODULE) && i < 256; i++) {
                char name[MAX_PATH] = {};
                MODULEINFO info = {};
                if (GetModuleBaseNameA(GetCurrentProcess(), modules[i], name, MAX_PATH)
                    && GetModuleInformation(GetCurrentProcess(), modules[i], &info, sizeof(info))) {
                    char line[MAX_PATH + 64];
                    snprintf(line, sizeof(line), "module: %s at 0x%08X, 0x%X bytes", name,
                        (unsigned)(uintptr_t)info.lpBaseOfDll, (unsigned)info.SizeOfImage);
                    WriteLog(line);
                }
            }
        }
        unattendedSession = !oogPath.empty();
        if (!oogPath.empty()) oogHost = CreateHost("oog", oogPath, Script::OutOfGame);
        if (!gamePath.empty()) gameHost = CreateHost("game", gamePath, Script::InGame);
    }

    // The script's overlay lines, right-aligned under the top edge, unless the
    // automap is up (its own text is drawn there).
    void gamePostDraw() {
        const int AutomapFlag = 0x0A;
        if (overlay.empty() || D2::GetUIFlag(AutomapFlag)) return;
        const DWORD font = 13, previous = D2::SetAndReturnLastFont(font);
        int top = 8;
        for (const std::wstring& line : overlay) {
            int width = 0, height = 0;
            D2::TEXT_CalcTextDimensions(line.c_str(), &width, &height);
            top += height - 6;
            D2::DRAW_text(line.c_str(), D2::ScreenWidth - 12 - width, top, 0, 0);
        }
        D2::SetAndReturnLastFont(previous);
    }

    void oogLoop() {
        if (inTick) return;
        AdvanceClock();
        TickScope scope;
        currentContext = "oog";
        if (gameActive) {
            Game::StopMissileScanTrace();
            gameActive = false;
            gameId = 0;
            if (gameHost) {
                gameHost->Log("game ended");
                if (::Deterministic()) WriteLog("deterministic: game ended, clock entries " + std::to_string(DeterministicClockEntries()));
                // Teardown proves leaving; callbacks must not read the vanished world.
                gameHost->CallGlobal("on_game_end");
                gameHost->Unload();
                gameHost->FinishGameTickTiming();
            }
        }
        if (!oogHost || !TickDue(oogNextTick)) return;
        if (!oogFrame++) oogHost->Load();
        else ReloadIfChanged(*oogHost, oogReloadCheck);
        oogHost->Tick(oogFrame, scriptClockMs);
    }

    void gameLoop() {
        if (inTick) return;
        // The message loop spins faster than the game steps, and also runs while
        // a game loads and shuts down: tick once per game frame, only once the
        // player stands in a level, and stop once a leave is under way.
        const uint32_t frames = AdvanceClock();
        if (!InGame()) return;
        const bool entering = !gameActive;
        if (entering) {
            // Actual game lifecycle, even without a game-script host. Allocate
            // before ANY Load, including a queued first-entry chat reload.
            gameActive = true;
            gameStopped = false;
            autopilotFailureExitAttempted = false;
            gameFrame = 0;
            if (gameSequence == MaxGameId) {
                gameId = 0;
                gameStopped = true;
                WriteLog("game instance token exhausted; game script disabled");
            }
            else gameId = ++gameSequence;
        }
        if (!gameHost || !gameId) return;
        if (entering) gameHost->BeginGameTickTiming(gameId);
        // The escape menu pauses single player: no frames, so no ticks, and a
        // script cannot close a menu that a stray Escape of its own opened.
        // One run sat in it for twelve minutes, twice. Left open this long
        // under a running script, it is closed the way the key closes it.
        static double escapeSince = 0;
        const int EscapeMenuFlag = 9; // UI_ESCMENU, as act.leave_game checks it
        if (gameActive && !gameStopped && Game::UIOpen(EscapeMenuFlag)) {
            const double wall = NowMs();
            if (!escapeSince) escapeSince = wall;
            else if (wall - escapeSince >= 20000 && D2::hwndD2GFX_Window) {
                gameHost->Log("escape menu open for 20 s under a running script; closing it");
                const UINT scan = MapVirtualKeyW(VK_ESCAPE, MAPVK_VK_TO_VSC);
                PostMessageW(D2::hwndD2GFX_Window, WM_KEYDOWN, VK_ESCAPE, 1 | (scan << 16));
                PostMessageW(D2::hwndD2GFX_Window, WM_KEYUP, VK_ESCAPE, 1 | (scan << 16) | 0xC0000000);
                escapeSince = 0;
            }
        }
        else escapeSince = 0;
        if (!entering && !frames) return;
        TickScope scope;
        currentContext = "game";
        const ChatRequest request = chatRequest;
        chatRequest = ChatRequest::None;
        if (request == ChatRequest::Stop) {
            gameStopped = true;
            gameHost->Unload();
            gameHost->Log("stopped; '/lua reload' starts it again");
        }
        else if (request == ChatRequest::Reload) {
            gameStopped = false;
            gameHost->Load();
        }
        else if (entering) {
            // How far the server had run when she stood in the level: a replay
            // must enter at the same server frame for the same client frame.
            if (::Deterministic())
                WriteLog("deterministic: entered at server gate " + std::to_string(DeterministicServerFrames())
                    + ", client frame " + std::to_string(*Game::ClientFrame)
                    + ", clock entries " + std::to_string(DeterministicClockEntries())
                    + ", game seed " + std::to_string(CurrentSinglePlayerSeed()));
            else if (FixedSeedSequence() && Game::ClientGameType() == 0)
                WriteLog("fixed seed sequence: game seed " + std::to_string(CurrentSinglePlayerSeed()));
            else if (Game::ClientGameType() == 0 && !CharonOption(L"-seed", nullptr).empty())
                WriteLog("single player: game seed " + std::to_string(CurrentSinglePlayerSeed()));
            gameHost->Load();
        }
        else if (!gameStopped) ReloadIfChanged(*gameHost, gameReloadCheck);
        gameHost->Tick(++gameFrame, scriptClockMs);
        if (gameHost->Failed()) {
            Game::StopMissileScanTrace();
            Game::StopSendTrace();
            auto& store = Script::SharedStore();
            const auto autonomous = store.find("pilot.autonomous");
            if (autonomous == store.end() || autonomous->second != Script::Value(true)) return;
            if (store.find("campaign.result") == store.end()) {
                store["campaign.detail"] = std::string("pilot script failed; see lua.log");
                store["campaign.result"] = std::string("failed");
            }
            const auto owner = store.find("campaign.game_id");
            if (!autopilotFailureExitAttempted && !Game::UIOpen(EscapeMenuFlag) && owner != store.end()
                && owner->second == Script::Value(static_cast<double>(gameId))) {
                // Only an admitted world belongs to this campaign.
                autopilotFailureExitAttempted = true;
                try {
                    Game::SaveAndExit();
                } catch (const Script::Error& error) {
                    gameHost->Log(std::string("autopilot: save and exit after script failure: ") + error.what());
                }
            }
        }
    }

    bool chatInput(InputStream msg) {
        std::wstring command, action;
        msg >> command >> action;
        if (command != L"lua") return true;
        if (action == L"mem") {
            ReportMemory();
        }
        else if (!gameHost) {
            gamelog << COLOR(1) << L"No -gamescript given." << std::endl;
        }
        else if (action == L"reload") {
            chatRequest = ChatRequest::Reload;
        }
        else if (action == L"stop") {
            chatRequest = ChatRequest::Stop;
        }
        else {
            gamelog << COLOR(4) << L"Usage: /lua reload | /lua stop | /lua mem" << std::endl;
        }
        return false;
    }
} feature;

}

