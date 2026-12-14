/**
 * Just some common stuff.
 */
#pragma once

#define WIN32_LEAN_AND_MEAN             // Exclude rarely-used stuff from Windows headers

#include <windows.h>
#include <string>
#include <sstream>

extern HINSTANCE hInst;
extern HWND hwndSettings;
extern wchar_t saveDir[512];
// A launch option from the command line or, failing that, the environment (dllmain.cpp).
std::wstring CharonOption(const wchar_t* flag, const wchar_t* variable);
// A script drives this game (-oogscript): nobody plays it with mouse or keyboard.
// It then starts without focus, never moves the cursor and takes no mouse input,
// so it cannot disturb what the user is doing in other windows (dllmain.cpp).
bool ScriptDriven();
// An explicitly watched scripted game accepts focus on click for keyboard
// controls. The click itself is still consumed, including in menus.
bool WatchScript();
// A game nobody watches (-headless 1 or CHARON_HEADLESS): the renderer draws nothing,
// and the window starts minimized and inactive, on the taskbar to be closed
// (Headless.cpp, OpenGL.cpp).
bool Headless();
// A training run that must replay exactly (-deterministic 1 or CHARON_DETERMINISTIC):
// planning is cut short by work done, not time taken, and the game's own frame
// clocks count frames, not milliseconds (Scripting.cpp, GameLoop.cpp; dllmain.cpp).
bool Deterministic();
// Replay the same sequence of single-player maps from -seed with either clock mode.
// Defaults to Deterministic(). Explicit zero preserves the original seed on re-entry.
bool FixedSeedSequence();
// Server frames run so far in a deterministic run (GameLoop.cpp), for checking replay.
unsigned DeterministicServerFrames();
// How many times play has begun on the game-paced clock (GameLoop.cpp, ReadSenderClock).
unsigned DeterministicClockEntries();
// The seed the latest single player game was made with (GameLoop.cpp, _seedNextGame).
DWORD CurrentSinglePlayerSeed();
// The clock the game itself reads: GetTickCount, or in a deterministic run the
// game-paced clock its own reads are given (GameLoop.cpp). Charon's timers that act on
// the game (NPC speech dismissal, the map reveal) use it.
DWORD GameTickCount();
extern wchar_t settingsPath[512];
// A script drives the menus (-oogscript): nobody is watching the startup
// videos, so they are not played.
extern bool unattendedSession;

class GameOutput : public std::wostream {
    class GameOutputBuffer : public std::wstringbuf {
    public:
        virtual int sync();
    } buf;
public:
    GameOutput();
};

std::wstring COLOR(BYTE color);

const DWORD DEFAULT_FONT = 1;
const std::wstring version = L"Charon v2.2.0";
extern GameOutput gamelog;

namespace D2 {
    extern int ScreenWidth, ScreenHeight;
}

#pragma warning(disable : 4100)
