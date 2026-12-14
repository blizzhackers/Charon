/**
 * Enables chat command and hotkey hooks.
 *
 * Thanks to Jaenster for the hotkey stuff!
 */
#include "headers/feature.h"
#include "headers/common.h"
#include "headers/hook.h"
#include "headers/remote.h"
#include "headers/opengl_game.h"
#include <iostream>

const ASMPTR SoundChaosCheckStart = 0x47c53d;
const ASMPTR SoundChaosCheckEnd = 0x47c559;
const DWORD SuccessfulCommandAddress = 0x47ca4f;
WNDPROC OldWndProc;

BOOL keyPressEvent(WPARAM wparam, LPARAM lparam) {
    BOOL chatBox = D2::GetUIFlag(0x05);
    BOOL escMenu = D2::GetUIFlag(0x09);

    //gamelog << COLOR(4) << "chatbox: " << chatBox << "\t" << "escMenu: " << escMenu << "\t" << wparam <<"\t" << lparam << std::endl;

    if (!State["inGame"] || !chatBox && !escMenu) {

        char keycode = static_cast<char>(wparam);

        HotkeyMapIterator it = HotkeyCallbacks.find(keycode);
        if (it != HotkeyCallbacks.end()) {
            HotkeyCallback cb = it->second;
            return cb(lparam);
        }
    }

    return true;
}

LRESULT CALLBACK WindowProc(_In_ HWND hwnd, _In_ UINT uMsg, _In_ WPARAM wParam, _In_ LPARAM lParam) {
    // A scripted game takes no mouse input: its script works through the game's own
    // controls and requests, and a click meant for another window must not reach it
    // (one that did is the likely way a sorceress's run came up a necromancer), nor
    // focus it. In a watched run allow the user to focus the window for
    // keyboard shortcuts, consuming the activation click either way.
    if (ScriptDriven()) {
        if (uMsg == WM_MOUSEACTIVATE) return WatchScript() ? MA_ACTIVATEANDEAT : MA_NOACTIVATEANDEAT;
        if ((uMsg >= WM_MOUSEFIRST && uMsg <= WM_MOUSELAST) || uMsg == WM_MOUSELEAVE || uMsg == WM_MOUSEHOVER) return 0;
    }
    lParam = CharonGL::MapMouseMessage(hwnd, uMsg, lParam);
    bool allowDefault = true;
    for (Feature* f = Features; f; f = f->next) {
        if (!f->windowMessage(hwnd, uMsg, wParam, lParam)) {
            allowDefault = false;
        }
    }

    switch (uMsg) {
    case WM_KEYDOWN:
        if (!(lParam & 0x40000000)) {
            for (Feature* f = Features; f; f = f->next) {
                if (!f->keyEvent(wParam, true, lParam)) {
                    allowDefault = false;
                }
            }

            if (!keyPressEvent(wParam, lParam)) {
                allowDefault = false;
            }
        }
        break;
    case WM_SYSKEYDOWN:
        if (!(lParam & 0x40000000)) {
            for (Feature* f = Features; f; f = f->next) {
                if (!f->keyEvent(wParam, false, lParam)) {
                    allowDefault = false;
                }
            }

            if (!keyPressEvent(wParam, lParam)) {
                allowDefault = false;
            }
        }
        break;
    }

    return allowDefault ? OldWndProc(hwnd, uMsg, wParam, lParam) : false;
}
ATOM __stdcall RegisterClassAHook(WNDCLASSA* lpWndClass) {
    OldWndProc = lpWndClass->lpfnWndProc;
    lpWndClass->lpfnWndProc = WindowProc;
    return RegisterClassA(lpWndClass);
}

REMOTEFUNC(void, SoundChaosDebug, (), 0x4BABC0);

// Replaces the 'soundchaosdebug' command
bool __fastcall ChatCommandProcessor(char* msg) {
    std::string tmp(msg);
    std::wstring wMsg(tmp.begin(), tmp.end());

    for (Feature* f = Features; f; f = f->next) {
        std::wstringstream wsMsg(wMsg);

        if (!f->chatInput(wsMsg)) {
            return false;
        }
    }

    try {
        std::wstringstream wsMsg(wMsg);
        std::wstring cmd;
        wsMsg >> cmd;

        return ChatInputCallbacks.at(cmd)(cmd, wsMsg); // Find the callback, and then call it.
    }
    catch (...) {
        return true; // Ignore the exception. Command not found.
    }
}

// This feature class registers itself.
class : public Feature {
public:
    void init() {
        MemoryPatch(SoundChaosCheckStart)
            << ASM::MOV_ECX_EDI
            << CALL(ChatCommandProcessor)
            << ASM::TEST_AL
            << JUMP_ZERO(SuccessfulCommandAddress)
            << NOP_TO(SoundChaosCheckEnd);

        MemoryPatch(0x4f5379) << CALL(RegisterClassAHook) << ASM::NOP;
    }

    bool chatInput(InputStream msg) {
        std::wstring cmd;
        msg >> cmd;

        // Since we patched this out we should probably reimplement it.
        if (cmd == L"soundchaosdebug") {
            SoundChaosDebug();
            return false;
        }

        return true;
    }
} feature;
