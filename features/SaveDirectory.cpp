/**
 * -savedir <folder>: this process keeps its characters in <folder>\Diablo II\
 * instead of the user's save folder. For several games played at once (the
 * training harness's workers), each with characters of its own.
 *
 * Every use of the save folder goes through GetAndCreateSavePath (0x407050;
 * __fastcall, ECX the buffer, EDX its size, plain RET at 0x40723D and
 * 0x407250, EBX/ESI/EDI saved by its own prologue; 16 callers, the character
 * list, loading, saving and deleting among them). It reads the folder from
 * the registry ("Diablo II\NewSavePath", 0x40706C) and writes one back when
 * there is none (0x4071D1). This answers the call in its place with the
 * folder given, ending in a backslash and created as it does, and never
 * reads or writes the registry, so the user's own setting is left as it is.
 * Without the option nothing is patched.
 */

#include "headers/feature.h"
#include "headers/common.h"
#include "headers/hook.h"
#include <shellapi.h>
#include <string>

namespace SaveDirectory {

std::string folder; // <folder>\Diablo II\

void __fastcall SavePath(char* buffer, size_t size) {
    if (!buffer || !size) return;
    if (folder.size() + 1 > size) { buffer[0] = 0; return; }
    memcpy(buffer, folder.c_str(), folder.size() + 1);
}

class : public Feature {
public:
    void init() override {
        // -savedir <folder>, or CHARON_SAVEDIR (see CharonOption: the game's argument limit).
        const std::wstring given = CharonOption(L"-savedir", L"CHARON_SAVEDIR");
        if (given.empty()) return;
        // The game's paths are narrow; refuse a folder the code page cannot hold.
        char narrow[MAX_PATH] = {};
        BOOL lossy = FALSE;
        const int written = WideCharToMultiByte(CP_ACP, WC_NO_BEST_FIT_CHARS, given.c_str(), -1,
            narrow, MAX_PATH, nullptr, &lossy);
        std::string root = written && !lossy ? narrow : "";
        while (!root.empty() && (root.back() == '\\' || root.back() == '/')) root.pop_back();
        if (root.empty() || root.size() + 12 >= MAX_PATH) {
            gamelog << COLOR(1) << "-savedir: the folder cannot be used; ignored" << std::endl;
            return;
        }
        CreateDirectoryA(root.c_str(), nullptr);
        folder = root + "\\Diablo II\\";
        CreateDirectoryA(folder.c_str(), nullptr);
        MemoryPatch(0x407050) << JUMP(SavePath);
    }
} feature;

}
