/**
 * -headless 1 (or CHARON_HEADLESS=1): a game played by a script for training
 * draws nothing. Nobody watches it, and drawing was half of what a frame cost a
 * worker (eight workers used 55% of the GPU between them).
 *
 * The game goes through every frame as it would: its menus, loading screens and
 * play build their scenes and call the renderer, so whatever the game does on
 * the way (a menu's animations, the loading screen's input reset, the panels'
 * text) still happens. Charon's renderer (OpenGL.cpp) takes the calls and draws
 * nothing: a scene begins and ends without a frame, and every draw callback
 * returns at once. Its window starts minimized and inactive, so it shows on the
 * taskbar, where it can be closed.
 */

#include "headers/feature.h"
#include "headers/common.h"
#include "headers/hook.h"

namespace {

class : public Feature {
public:
    void init() override {
        if (!Headless()) return;
        gamelog << COLOR(3) << "Charon: headless, nothing is drawn." << std::endl;
        // And nothing waits for a frame that is not shown. Sampled at the main thread
        // of a headless run (2026-11-22, 5,766 samples over 90 s), 21% of the
        // samples sat in Sleep (ZwDelayExecution) and the game's own code made 8%.
        // These are the game's sleeps on the main thread in play; none paces the
        // game's logic, which Charon paces (GameLoop.cpp) or, deterministically,
        // counts in frames.
        //  - D2GFX_EndScene (0x4F6190) holds each drawn frame to 5 ms: it sleeps
        //    what is left of that, up to 5 ms (`push eax; call [Sleep]` at
        //    0x4F61F7). Its `jle` at 0x4F61F0 is the branch for a frame that took
        //    longer, which sleeps nothing; it becomes `jmp` (0x7E -> 0xEB).
        MemoryPatch(0x4F61F0) << BYTES(0xEB, 1);
        //  - DRAW_AfterDraw ends with `push 0; call [Sleep]` (0x482C61, 8 bytes),
        //    and NET_D2GS_CLIENT_HandleAllNonVariableSizePackets yields after every
        //    packet it handles (`push 0; call edi` at 0x44C711 and 0x44C740, 4
        //    bytes each, EDI holding Sleep). Sleep is stdcall: the push and the
        //    call together leave the stack as they found it.
        MemoryPatch(0x482C61) << BYTES(ASM::NOP, 8);
        MemoryPatch(0x44C711) << BYTES(ASM::NOP, 4);
        MemoryPatch(0x44C740) << BYTES(ASM::NOP, 4);
    }
} feature;

}
