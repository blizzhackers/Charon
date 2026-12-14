/**
 * Charon - For the finer life in Diablo 2.
 */
#define DEFINE_REMOTE_REFERENCES true
#include <windows.h>
#include "headers/common.h"
#include "headers/feature.h"
#include "headers/remote.h"
#include "headers/hook.h"
#include <shlobj.h>
#include <shellapi.h>
#include <string>
#include <iostream>

HINSTANCE hInst = nullptr;
wchar_t saveDir[512] = { 0 };
bool unattendedSession = false;

// A launch option: the value after `flag` on the command line, else the environment
// variable `variable`, else empty. Both, because the game halts on an argument string
// longer than 255 characters (INI_ParseCommandLineArg, 0x405745, line 0x103): a harness
// that launches with long script paths passes its options in the environment instead.
std::wstring CharonOption(const wchar_t* flag, const wchar_t* variable) {
    std::wstring value;
    int argc = 0;
    LPWSTR* argv = CommandLineToArgvW(GetCommandLineW(), &argc);
    for (int c = 0; argv && c + 1 < argc; c++) {
        if (!_wcsicmp(argv[c], flag)) { value = argv[c + 1]; break; }
    }
    if (argv) LocalFree(argv);
    if (value.empty() && variable) {
        // Any length (a folder can be longer than MAX_PATH): the size first, then the value.
        const DWORD size = GetEnvironmentVariableW(variable, nullptr, 0);
        if (size) {
            std::wstring buffer(size, L'\0');
            const DWORD length = GetEnvironmentVariableW(variable, &buffer[0], size);
            if (length && length < size) value = buffer.substr(0, length);
        }
    }
    return value;
}

namespace {
// An on/off option: on when given a value other than 0 (`-headless 1`, CHARON_HEADLESS=1).
bool SwitchOption(const wchar_t* flag, const wchar_t* variable) {
    const std::wstring value = CharonOption(flag, variable);
    return !value.empty() && value != L"0";
}
}

bool Deterministic() {
    static const bool on = SwitchOption(L"-deterministic", L"CHARON_DETERMINISTIC");
    return on;
}

bool FixedSeedSequence() {
    // Preserve the historical training default. An explicit zero leaves -seed
    // alone on every game even when replaying with deterministic clocks.
    static const bool on = [] {
        const std::wstring choice = CharonOption(L"-fixedseedsequence", L"CHARON_FIXED_SEED_SEQUENCE");
        return choice.empty() ? Deterministic() : choice != L"0";
    }();
    return on;
}

bool Headless() {
    static const bool on = SwitchOption(L"-headless", L"CHARON_HEADLESS");
    return on;
}

bool ScriptDriven() {
    static const bool driven = !CharonOption(L"-oogscript", nullptr).empty();
    return driven;
}

bool WatchScript() {
    static const bool watch = ScriptDriven() && !Headless() && SwitchOption(L"-watch", L"CHARON_WATCH");
    return watch;
}

namespace {
bool initialized = false;
REMOTEFUNC(void, ApplicationMainContinue, (), 0x405c36);

void InitializeCharon() {
    if (initialized) return;
    // Hooks retain Charon code pointers for the game lifetime; live unload is unsupported.
    HMODULE pinned = nullptr;
    if (!GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_PIN,
        reinterpret_cast<LPCWSTR>(&InitializeCharon), &pinned)) {
        TerminateProcess(GetCurrentProcess(), GetLastError());
        return;
    }
    initialized = true;
    // -charondir <folder> (or CHARON_DIR): this process's settings and lua.log live
    // there, not in %APPDATA%\Charon (for several games at once, each with its own).
    const std::wstring charonDir = CharonOption(L"-charondir", L"CHARON_DIR");
    PWSTR roamingAppDataPath = nullptr;
    if (!charonDir.empty() && charonDir.size() < _countof(saveDir)) {
        wcscpy_s(saveDir, charonDir.c_str());
    } else if (SUCCEEDED(SHGetKnownFolderPath(FOLDERID_RoamingAppData, 0, nullptr, &roamingAppDataPath))) {
        swprintf_s(saveDir, L"%ws\\Charon", roamingAppDataPath);
    } else {
        const DWORD length = GetModuleFileNameW(hInst, saveDir, _countof(saveDir));
        if (!length || length >= _countof(saveDir)) {
            TerminateProcess(GetCurrentProcess(), ERROR_INSUFFICIENT_BUFFER);
            return;
        }
        wchar_t* separator = wcsrchr(saveDir, L'\\');
        if (!separator) {
            TerminateProcess(GetCurrentProcess(), ERROR_BAD_PATHNAME);
            return;
        }
        *separator = 0;
    }
    CoTaskMemFree(roamingAppDataPath);
    swprintf_s(settingsPath, L"%ws\\settings.txt", saveDir);
    CreateDirectoryW(saveDir, nullptr);
    LoadSettings();
    for (Feature* f = Features; f; f = f->next) f->init();
    gamelog << COLOR(2) << "Charon loaded." << std::endl
        << COLOR(3) << "Press F11 to edit settings." << std::endl;
}

__declspec(naked) void InitializeCharonHook() {
    __asm {
        pushfd
        pushad
        call InitializeCharon
        popad
        popfd
        // Replay ApplicationMain's complete overwritten prologue.
        push ebp
        mov ebp, esp
        sub esp, 0x10
        jmp ApplicationMainContinue
    }
}
}

BOOL APIENTRY DllMain(HMODULE module, DWORD reason, LPVOID reserved) {
    if (reason == DLL_PROCESS_ATTACH) {
        hInst = module;
        // Run on the main thread after DLL loading, before MPQs and renderer selection.
        MemoryPatch(0x405c30) << JUMP(InitializeCharonHook) << ASM::NOP;
    } else if (reason == DLL_PROCESS_DETACH && !reserved && !initialized) {
        // An explicit unload before startup must not leave the bootstrap pointing here.
        RevertBytes(0x405c30, 6);
    }
    // Process termination must not acquire feature/GL locks under the loader lock.
    // Static CRT needs thread notifications; do not call DisableThreadLibraryCalls.
    return TRUE;
}
