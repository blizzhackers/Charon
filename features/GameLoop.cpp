/**
 * Enables throttle and game loop hooks.
 */

#include "headers/feature.h"
#include "headers/common.h"
#include "headers/hook.h"
#include "headers/remote.h"
#include "headers/frame_wait.h"
#include "headers/script_game.h"
#include <iostream>
#include <mmsystem.h>

#pragma comment(lib, "winmm.lib")

void _postInit() {
    for (Feature* f = Features; f; f = f->next) {
        f->postInit();
    }
}

ASMPTR _init_rejoin = 0x405e36, SOUND_Initialize = 0x514530;

// A visible scripted window starts inactive (SW_SHOWNOACTIVATE, and WS_EX_NOACTIVATE
// unless -watch 1), so DirectSound would stay muted without DSBCAPS_GLOBALFOCUS
// (bSoundBackground, 0x8816DC -> 0x881804 -> 0x5153F5). Enable background sound for
// visible scripted sessions; an explicit -ns still skips SOUND_Initialize above.
int __stdcall _soundBackground(int configured) {
    return (configured || (ScriptDriven() && !Headless())) ? 1 : 0;
}

__declspec(naked) void _postInitHook() {
    __asm {
        cmp byte ptr[esi + 0x220], 0x0
        mov eax, [0x74c704]
        jnz skip
        cmp eax, 2
        jz skip
        movzx edx, byte ptr[esi + 0x224]
        push edx
        call _soundBackground
        mov edx, eax
        mov ecx, dword ptr[esi]
        call SOUND_Initialize
        mov eax, [0x74c704]
        mov dword ptr[ebp + -0x4], 0x1
        skip:
        pushad
        call _postInit
        popad
        jmp _init_rejoin
    }
}


namespace {
// The game-paced clock: 40 ms a client frame while single player is in play, real
// time otherwise. Read on the main thread at every pass of the game and menu loops,
// which decide the mode; a deterministic run gives it to the whole game
// (_gameTickCount), whose other threads read it without advancing it.
FrameWait::SenderClock senderClock;
SRWLOCK senderLock = SRWLOCK_INIT;
DWORD mainThread = 0;
bool senderActive = false;
// A deterministic run's game loop while the game is not in play (a game or a level
// loading, a save and exit): each pass of the loop is a frame, 40 ms, and reads within
// a pass do not move the clock. On real time there the client's own tick gate
// (0x44F051) stepped at 25 frames a real second, and a save and exit took up to 16 s
// of the machine's time where it had taken 0.2 s.
bool senderHeld = false;
unsigned clockEntries = 0;
DWORD ReadSenderClock(bool inGameLoop, bool pass) {
    const int type = D2::eD2GSGameType_007a0610;
    Game::Unit* player = inGameLoop ? Game::Player() : nullptr;
    const bool active = (type == 0 || type == 1) && player
        && Game::UnitLevelId(player) && !Game::LeavingGame();
    AcquireSRWLockExclusive(&senderLock);
    mainThread = GetCurrentThreadId();
    const bool entering = active && !senderActive;
    senderActive = active;
    const DWORD real = GetTickCount();
    senderHeld = Deterministic() && inGameLoop && !active;
    DWORD value;
    if (senderHeld) {
        if (pass) senderClock.value += 40u;
        senderClock.lastReal = real;
        senderClock.lastFrame = *Game::ClientFrame;
        senderClock.lastMode = true;
        value = senderClock.value;
    }
    else value = senderClock.Read(real, active, *Game::ClientFrame);
    // A deterministic run's clock starts at zero (init) and enters play at the next
    // multiple of 2^24 ms (4.7 hours): from there on it is a count of frames, and
    // whatever the menus and the loading screen stamped on real time lies the same
    // whole stretch in the past in every replay. The cursor's idle animation rolls
    // the player's seed until 5 s after the cursor was set up in the menus
    // (UI_UpdateCursorAnimation 0x468310, UI_AnimateCursorForward 0x4681C0), and that
    // seed also picks attack 1 or 2 (PLAYER_ChooseAttackAnimation 0x4C5710): with the
    // real time carried in, it stopped at a different frame in every run.
    // Only a new game (its client frames start again near one), not a level or act
    // that loads under a game already in play. The 2^24 steps wrap after 255 games
    // in one process; the campaign gives a process fifty.
    if (entering && Deterministic() && *Game::ClientFrame < 50) {
        senderClock.value = value = (value | 0xffffffu) + 1;
        ++clockEntries;
    }
    ReleaseSRWLockExclusive(&senderLock);
    return value;
}
}

// Deterministic runs: the game's GetTickCount (its import, 0x6CC260). Some 270 sites
// read it; those in play decide things a replay must repeat: how long an NPC's speech
// holds before it can be dismissed (TEXT_ShowNpcDialog 0x4A12EA, INPUT_TextDismiss
// 0x4A177C: 100 ms, which on real time was 200 to 280 frames at a millisecond a
// frame and different in every run), the shop's and inventory's throttles, and on
// the server waypoints, doors, portals and the walk block (SCMD_0x49_TakeWaypoint
// 0x54C609, OBJOP_ToggleDoor 0x581D7B, Objects_OperateFn15_Portal 0x5848C7,
// PLRMODES_ModeCallback_WalkRunBlock 0x580C76). On the game-paced clock they last
// the same number of frames at any machine load. The main thread advances the clock
// in the mode its loops last saw; another thread (sound, file reads, the log writer)
// reads it as it stands, plus real time when not in play.
DWORD WINAPI _gameTickCount() {
    AcquireSRWLockExclusive(&senderLock);
    // Read under the lock: a thread that read the real time and then waited for the
    // lock while the main thread left play would add a negative interval.
    const DWORD real = GetTickCount();
    // Another thread sees the clock as the main thread last set it plus the real time
    // since: in play a fraction of a millisecond, and it does not stand still while the
    // main thread is blocked.
    // It never runs back: a slow frame advances the main clock 40 ms where more real
    // time passed, so another thread keeps the largest value it has been given.
    static DWORD otherLast = 0;
    const bool main = GetCurrentThreadId() == mainThread;
    DWORD value;
    if (main) value = senderHeld ? senderClock.value : senderClock.Read(real, senderActive, *Game::ClientFrame);
    else {
        value = senderClock.value + (real - senderClock.lastReal);
        if (int(value - otherLast) < 0) value = otherLast;
        otherLast = value;
    }
    ReleaseSRWLockExclusive(&senderLock);
    return value;
}

void _gameLoop() {
    ReadSenderClock(true, true);
    for (Feature* f = Features; f; f = f->next) {
        f->gameLoop();
    }
}

// The single player frame gate in SrvProcessAllGames (0x52fc20): a server
// frame runs once (timeGetTime() & 0x7fffffff) - LastUpdateTick reaches
// Frames_TimeBetweenFrames (signed compare at 0x52fc62).
// Frames_TimeBetweenFrames: milliseconds per frame, written by
// GAME_SetFrameRate (0x52df94) from the "Target Single Player FPS" setting.
// LastUpdateTick: read at 0x52fc3e, written at 0x52fc83 when a frame runs.
REMOTEREF(int, Frames_TimeBetweenFrames, 0x883d60);
REMOTEREF(int, LastUpdateTick, 0x883d58);

// Replaces the game's Sleep(10) after every idle pass of MessageGameLoop
// (0x451c42). The game does not raise the timer resolution, so that sleep took
// about 16 ms: with the server stepping in this same loop (CLIENT_GameLoopFrame,
// 0x44efa0), single player stayed under some 45 frames a second whatever the
// target, and frames at the stock rate ran up to 16 ms late. In single player
// the wait now ends when the gate opens (headers/frame_wait.h).
void _idle() {
    // _serverGateClock always admits a deterministic step. For explicit
    // playback, pace presentation here outside the game and script clocks.
    if (Deterministic()) {
        if (WatchScript()) {
            static FrameWait::ViewerClock viewer;
            const unsigned delay = viewer.Wait(senderActive, *Game::ClientFrame, timeGetTime(), Frames_TimeBetweenFrames);
            if (delay) Sleep(delay);
        }
        return;
    }
    static int seen = 0;
    const int type = D2::eD2GSGameType_007a0610; // 0 single player, 1 the same uncapped (0x44efb7)
    const int last = LastUpdateTick;
    const unsigned wait = FrameWait::Milliseconds(type == 0 || type == 1, Frames_TimeBetweenFrames, last,
        int(timeGetTime() & 0x7fffffff), last != seen);
    seen = last;
    if (wait) Sleep(wait);
}

// Deterministic runs (Deterministic(), for training): the game's own frame gates
// count frames instead of reading the clock, so the same seed and the same inputs
// play the same at any machine load.
//  - The server's gate (SrvProcessAllGames 0x52FC20) reads timeGetTime at
//    0x52FC38 and runs a frame once Frames_TimeBetweenFrames has passed. Here
//    every call has passed exactly that much: one server frame per pass of the
//    loop, while the game loads as well as in play. Real time decided how many
//    frames the server ran while a game loaded, and with them how far its
//    random numbers had gone when the player was placed: one sorceress came in
//    at x 4019.5, another at 4017.5, on the same seed.
//  - Everything in the game that reads GetTickCount reads the game-paced clock
//    (_gameTickCount, above), the client's own frame loop included: it loads the
//    import into EDI (0x44F051) and runs its tick, the deferred player action among
//    it (0x44F0B8..0x44F12B against uGlobalTickCountB, 40 ms), once 40 ms have
//    passed, and it keeps its frame-skip account (0x7A0490) on the same reads. On
//    one clock every pass is a frame. With EDI on a separate count of frames, the
//    account mixed two clocks, and the stamina a run showed changed a frame or two
//    apart in replays played at eight workers.
static unsigned serverGateCalls = 0;
unsigned DeterministicServerFrames() { return serverGateCalls; }
unsigned DeterministicClockEntries() { return clockEntries; }
DWORD WINAPI _serverGateClock() {
    // From a fixed start, not the machine's uptime; LastUpdateTick, the gate's only
    // other state, is written by the gate alone (0x52FC52, 0x52FC83). Nonzero: zero
    // is its "not started" mark.
    static DWORD clock = 0;
    ++serverGateCalls;
    clock = (clock + DWORD(Frames_TimeBetweenFrames)) & 0x7fffffff;
    return clock;
}
//  - With -seed every game the game makes uses that seed (RollSeed 0x52C280 reads
//    GameSeed, 0x731004, for each one): the same map and, with everything above, the
//    same random rolls. A run that left a game broke entered the next one the same
//    and played it out the same, fifty times, until the campaign gave up. Here the
//    first single player game of a run takes the seed itself, as a checkpoint was
//    saved on, and each later one a seed made from it and its number, so a run sees a
//    new map each game, as a player does, and the same sequence of maps each replay.
REMOTEREF(DWORD, GameSeed, 0x731004);
DWORD seedOfRun = 0xffffffff;
unsigned seededGames = 0;
void __stdcall _seedNextGame() {
    if (!seededGames) seedOfRun = GameSeed;
    if (seedOfRun != 0xffffffff && seededGames) {
        // A 32-bit mix (Murmur3's finalizer) of the run's seed and the game's number.
        DWORD h = seedOfRun ^ (0x9e3779b9u * seededGames);
        h ^= h >> 16; h *= 0x85ebca6bu; h ^= h >> 13; h *= 0xc2b2ae35u; h ^= h >> 16;
        GameSeed = h == 0xffffffff ? 0x7fffffff : h; // 0xFFFFFFFF asks RollSeed for a random seed
    }
    ++seededGames;
}
DWORD CurrentSinglePlayerSeed() { return GameSeed; }
ASMPTR RollSeed = 0x52c280;
// GAME_CreateSingleplayerGame calls RollSeed at 0x530D5C with the game in EDI and
// nothing on the stack: every register goes on to it as it came.
__declspec(naked) void _rollSeedForGame() {
    __asm {
        pushad
        call _seedNextGame
        popad
        jmp RollSeed
    }
}
// A scripted run (ScriptDriven()) wakes Storm's file thread when a game's teardown
// cancels a sprite load. ASYNCDATA_Free (0x40AB00) cancels each load still pending
// (SFILE_CancelAsyncRequestNoReturn, called at 0x40AB69) and waits for the file thread
// to signal it, which the thread does at the top of its loop (SFILE_CdThreadProc
// 0x41A550); the cancel does not wake it (SFILE_CancelRequest 0x41A300), so each waited
// out the thread's 250 ms sleep. A game played at forty times real speed asks for
// sprites faster than they load, and a save and exit among a pack waited 5 to 16 s on
// the backlog. Only the wait is cut: the same requests are cancelled the same way.
REMOTEFUNC(void __stdcall, SFILE_CancelAsyncRequestNoReturn, (void*), 0x41a930);
REMOTEREF(HANDLE, ghAsyncIOEvent, 0x779054);
void __stdcall _cancelLoadAndWake(void* request) {
    SFILE_CancelAsyncRequestNoReturn(request);
    if (ghAsyncIOEvent) SetEvent(ghAsyncIOEvent);
}
DWORD GameTickCount() {
    return Deterministic() ? _gameTickCount() : GetTickCount();
}

// Stands in for GetTickCount in the client's sender (headers/frame_wait.h).
DWORD __stdcall _senderClock() {
    return ReadSenderClock(true, false); // within a pass
}

void _oogLoop() {
    ReadSenderClock(false, true);
    // Out of game logic goes here.
    for (Feature* f = Features; f; f = f->next) {
        f->oogLoop();
    }
}

void __stdcall _serverLoop(D2::Types::IncompleteGameData* pGame) {
    // to test it ups by one every loop, every tick this function is called for ever hosted game the client does
    //int gameFrame = pGame->unk5[46];

    for (Feature* f = Features; f; f = f->next) {
        f->gameServerLoop(pGame);
    }
}

REMOTEFUNC(int, FreeUnusedItems,(void), 0x52d310)
__declspec(naked) void _serverLoopIntercept() {
    __asm {
        // safety, we dont know what the function/gameloops messup in terms of ptrs
        pushad

        push edi // pGame
        call _serverLoop

        popad
        // since we jump to this intercept as a call, the return value is set
        JMP FreeUnusedItems
    }
}


// This feature class registers itself.
class : public Feature {
public:
    void init() {
        MemoryPatch(0x405e09) << JUMP(_postInitHook);
        // The game imports timeGetTime but never timeBeginPeriod: without this
        // a sleep ends on a 15.6 ms boundary and _idle cannot hit a frame.
        timeBeginPeriod(1);
        // Patch MessageGameLoop @ 0x451C2A:
        //   call _gameLoop                       (5 bytes)
        //   call _idle                           (5 bytes)
        //   NOP out the other 22 bytes: the conditional (skip-Sleep-when-mouse-evt-or-host)
        //   and the original `push 0xA; call ds:[Sleep]` at 0x451C42
        // so the sleep after the feature callbacks is _idle's to give or withhold.
        // The section ends at `test edi, edi` (0x451C4A); the loop keeps its
        // state in EBX, ESI and EDI, which both calls preserve.
        MemoryPatch(0x451C2A)
            << CALL(_gameLoop)
            << CALL(_idle)
            << BYTES(ASM::NOP, 22);

        // NET_D2GS_CLIENT_Send @ 0x478385: `call ds:[GetTickCount]` (6 bytes),
        // the clock of its duplicate-request window. Same contract: no
        // arguments, the tick in EAX.
        MemoryPatch(0x478385)
            << CALL(_senderClock)
            << BYTES(ASM::NOP, 1);

        // override the entire sleepy section - 23 bytes long
        MemoryPatch(0x4FA663)
            << CALL(_oogLoop)
            << BYTES(ASM::NOP, 18);

        // overriding FreeUnusedItems function call
        MemoryPatch(0x52d96c) << CALL(_serverLoopIntercept);

        // `call SFILE_CancelAsyncRequestNoReturn` (5 bytes) in ASYNCDATA_Free.
        if (ScriptDriven()) MemoryPatch(0x40ab69) << CALL(_cancelLoadAndWake);

        if (Deterministic()) {
            // `call dword ptr [timeGetTime]` (6 bytes) in the server's frame gate.
            MemoryPatch(0x52fc38) << CALL(_serverGateClock) << ASM::NOP;
            // The import slot itself: every `call dword ptr [GetTickCount]`, and the
            // jump thunk at 0x4112B0, then reach the game-paced clock.
            // The clock starts at zero (see ReadSenderClock): real time since startup,
            // not since the machine booted, before the first game enters play. Set up
            // before the import slot leads to it; init runs on the main thread.
            AcquireSRWLockExclusive(&senderLock);
            senderClock.started = true;
            senderClock.value = 0;
            senderClock.lastReal = GetTickCount();
            mainThread = GetCurrentThreadId();
            ReleaseSRWLockExclusive(&senderLock);
            MemoryPatch(0x6cc260) << DATA(DWORD(&_gameTickCount));
        }

        if (FixedSeedSequence()) {
            // `call RollSeed` (5 bytes) in GAME_CreateSingleplayerGame.
            MemoryPatch(0x530d5c) << CALL(_rollSeedForGame);
        }

    }
} feature;
