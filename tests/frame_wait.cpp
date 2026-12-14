// Runs FrameWait against a model of the single player frame gate
// (SrvProcessAllGames, 0x52fc20) on a simulated clock and checks the frame rate
// reached and the share of the time spent asleep.
#include "headers/frame_wait.h"
#include <cassert>
#include <cstdio>

namespace {
struct Result { int frames; double asleep; int idlePasses; };

// period: the gate's milliseconds per frame. work: what a frame costs, in
// microseconds. late: how far a sleep overshoots, in microseconds.
Result Run(int period, int work, int late, bool stepping = true, bool singlePlayer = true, int seconds = 20) {
    const long long end = 1000000LL * seconds;
    long long clock = 5000000; // microseconds; the game's clock is this in milliseconds
    long long slept = 0;
    int last = 0, seen = 0, frames = 0, idle = 0;
    while (clock - 5000000 < end) {
        const int now = int(clock / 1000);
        bool ran = false;
        if (stepping) {
            if (!last) last = now;
            if (now - last >= period) {
                // The gate carries what it overshot into the next frame, a frame at most.
                int over = now - last - period;
                if (over >= period) over = period;
                last = now - over;
                clock += work; ++frames; ran = true;
            }
        }
        const unsigned wait = FrameWait::Milliseconds(singlePlayer, period, last, int(clock / 1000), last != seen);
        seen = last;
        if (wait) { clock += 1000LL * wait + late; slept += 1000LL * wait + late; }
        else clock += 20; // a pass of the loop that neither ran a frame nor slept
        if (!ran) ++idle;
    }
    return {frames, double(slept) / double(end), idle};
}

// The client's duplicate sender (NET_D2GS_CLIENT_Send, 0x478350), as the disassembly has
// it: opcodes 0x05-0x11 but 0x0B (skills and attacks on units and points) are dropped when
// byte-identical to the last packet sent and `now - last` is 49 ms or less; every other
// opcode but 0x3A when identical within 199 ms; 0x3A always goes. `last` is the tick of
// the last packet sent, of any opcode, and identity is against that packet. The clock is
// the hooked GetTickCount, which reads FrameWait::SenderClock (features/GameLoop.cpp).
struct Sender {
    unsigned char lastPacket[8] = {};
    unsigned lastSize = 0, lastTick = 0;
    bool any = false;
    bool Send(const unsigned char* bytes, unsigned size, unsigned now) {
        const unsigned char op = bytes[0];
        const bool skill = op >= 0x05 && op <= 0x11 && op != 0x0B;
        if (op != 0x3A && any) {
            const unsigned window = skill ? 0x31u : 199u;
            bool same = size == lastSize;
            for (unsigned i = 0; same && i < size; ++i) same = bytes[i] == lastPacket[i];
            if (now - lastTick <= window && same) return false;
        }
        for (unsigned i = 0; i < size; ++i) lastPacket[i] = bytes[i];
        lastSize = size; lastTick = now; any = true;
        return true;
    }
};

void Near(double value, double want, double tolerance, const char* what) {
    if (value < want - tolerance || value > want + tolerance) {
        std::printf("%s: got %.3f, want %.3f +- %.3f\n", what, value, want, tolerance);
        assert(false);
    }
}
}

int main() {
    FrameWait::ViewerClock viewer;
    assert(viewer.Wait(false, 0, 22, 40) == 0);
    assert(viewer.Wait(true, 1, 100, 40) == 40);
    assert(viewer.Wait(true, 1, 140, 40) == 0); // one deadline per distinct frame
    assert(viewer.Wait(true, 2, 145, 40) == 35);
    assert(viewer.Wait(true, 3, 189, 40) == 31); // no accumulated drift
    assert(viewer.Wait(true, 4, 700, 40) == 40); // stalled renderer
    assert(viewer.Wait(false, 4, 900, 40) == 0);
    assert(viewer.Wait(true, 5, 905, 40) == 40);
    assert(viewer.Wait(true, 1, 970, 40) == 40); // new game
    assert(viewer.Wait(true, 2, 1014, 10) == 10); // changed rate
    assert(viewer.Wait(true, 3, 1024, 0) == 0);
    assert(viewer.Wait(true, ~0u, ~0u - 15, 40) == 40);
    assert(viewer.Wait(true, 0, 27, 40) == 37);

    // With a 5029.7325 ms menu at seed 1136286746, the four updates from
    // f282 to f286 straddle 2^14 ms. Subtracting the unaligned times gave
    // 159.99999999999818 ms and delayed a movement request by one update.
    const double menuTimes[] = { 0.0, 5000.0, 5029.7325, 0.0001, 5394.3449, 94239108.9123 };
    for (double menu : menuTimes) {
        const double start = FrameWait::GameClockEntryMs(menu);
        assert(start >= menu && start - menu < 0.001);
        assert(FrameWait::GameClockEntryMs(start) == start);
        double prior = start;
        for (int frame = 1; frame <= 50000; ++frame) {
            const double next = prior + 40.0;
            assert(next - prior == 40.0);
            assert(next - start == frame * 40.0);
            if (frame >= 4) assert(next - (start + (frame-4) * 40.0) == 160.0);
            prior = next;
        }
    }

    // The stock rate: 25 frames a second, asleep for all but the work, and one sleep a frame.
    Result r = Run(40, 5000, 300);
    Near(r.frames / 20.0, 25.0, 0.3, "stock rate");
    Near(r.asleep, 0.875, 0.02, "stock rate asleep");
    assert(r.idlePasses <= r.frames / 50 + 1);

    // A sleep that ends a millisecond late does not slow the game: the gate carries the overshoot.
    r = Run(40, 5000, 1500);
    Near(r.frames / 20.0, 25.0, 0.3, "stock rate, late sleeps");

    // 60 a second (a 16 ms frame), which the game's own sleep could not hold.
    r = Run(16, 4000, 300);
    Near(r.frames / 20.0, 62.5, 1.0, "16 ms frame");
    Near(r.asleep, 0.75, 0.03, "16 ms frame asleep");

    // A target the machine cannot reach: no waiting at all, every pass a frame.
    r = Run(5, 8000, 300);
    Near(r.frames / 20.0, 125.0, 1.5, "frame slower than the target");
    assert(r.asleep < 0.001 && r.idlePasses <= 1); // the one wait is for the first frame

    // A fast target the machine can reach: the rate holds and the rest is sleep.
    r = Run(5, 2000, 100);
    Near(r.frames / 20.0, 200.0, 4.0, "5 ms frame");
    Near(r.asleep, 0.6, 0.05, "5 ms frame asleep");

    // Before the first frame (loading): idle as the game did, never spin.
    r = Run(40, 5000, 300, false);
    assert(r.frames == 0); Near(r.asleep, 1.0, 0.01, "before the first frame");
    // The frame is due and none ran (the pause menu): the same, a frame at most.
    assert(FrameWait::Milliseconds(true, 40, 1000, 5000, false) == 10);
    assert(FrameWait::Milliseconds(true, 5, 1000, 5000, false) == 5);
    assert(FrameWait::Milliseconds(true, 40, 0, 5000, false) == 10);

    // Multiplayer is not ours to pace.
    assert(FrameWait::Milliseconds(false, 5, 1000, 1001, true) == 10);
    // A clock that ran backwards waits a frame at most.
    assert(FrameWait::Milliseconds(true, 40, 5000, 1000, true) == 40);
    // The frame is due and the loop is keeping up: go straight on.
    assert(FrameWait::Milliseconds(true, 40, 1000, 1040, true) == 0);
    assert(FrameWait::Milliseconds(true, 40, 1000, 1039, true) == 1);

    // Six client frames always advance the sender by 240 ms, even if the
    // wall clock has not ticked or the target speed changes between frames.
    FrameWait::SenderClock fast, slow;
    assert(fast.Read(1000, true, 100) == 1000);
    assert(slow.Read(1000, true, 100) == 1000);
    for (unsigned frame = 101; frame <= 106; ++frame) {
        assert(fast.Read(1000 + (frame < 104 ? 0 : 16), true, frame) == 1000 + (frame - 100) * 40);
        assert(slow.Read(1000 + (frame - 100) * 100, true, frame) == 1000 + (frame - 100) * 40);
    }
    assert(fast.Read(5000, true, 106) == 1240); // pause/stall: wall time does not expire the window
    assert(fast.Read(5001, true, 107) == 1280);
    assert(fast.Read(5100, true, 100107) == 4001280); // no arbitrary frame-gap cutoff

    // Observe menus even without sends: the next game starts with a fresh
    // frame baseline and mode changes charge the intervening real time once.
    FrameWait::SenderClock transition;
    assert(transition.Read(1000, false, 0) == 1000);
    assert(transition.Read(1100, true, 500) == 1100);
    assert(transition.Read(1110, true, 501) == 1140);
    assert(transition.Read(1160, false, 501) == 1190);
    assert(transition.Read(1260, false, 0) == 1290);
    assert(transition.Read(1360, true, 1) == 1390);
    assert(transition.Read(1365, true, 2) == 1430);
    assert(transition.Read(1400, true, 0) == 1465); // defensive reset if no menu was observed
    assert(transition.Read(1405, true, 1) == 1505);
    assert(transition.Read(1505, false, 1) == 1605); // multiplayer uses real time
    assert(transition.Read(1705, false, 900) == 1805);

    FrameWait::SenderClock realWrap;
    const unsigned before = realWrap.Read(0xfffffff0u, false, 0);
    assert(realWrap.Read(0x00000010u, false, 0) - before == 0x20);
    FrameWait::SenderClock frameWrap;
    assert(frameWrap.Read(0xfffffff0u, true, 0xfffffffeu) == 0xfffffff0u);
    assert(frameWrap.Read(0xfffffff0u, true, 1) == 104); // three frames across both DWORD wraps
    assert(frameWrap.Read(0x10, true, 2) == 144);

    // The sender's windows on the game-paced clock (fact 7, the native side). In play a frame
    // is 40 ms whatever the wall clock does, so an identical skill request is dropped on the
    // next frame (40 <= 49) and goes on the one after (80); an identical general request is
    // dropped for four frames (160) and goes on the fifth (200 > 199). A distinct request
    // goes at once. Wall time does not open a window: a stall of seconds between two frames
    // is one frame of 40 ms. Each assertion fails for a 50/200 boundary moved by a frame,
    // or for the sender read on the wall clock.
    {
        const unsigned char cast[5] = {0x0C, 1, 0, 2, 0}, other_cast[5] = {0x0C, 1, 0, 3, 0};
        const unsigned char move[5] = {0x03, 10, 0, 20, 0}, chat[1] = {0x3A};
        FrameWait::SenderClock clock;
        Sender sender;
        unsigned frame = 1000, real = 50000;
        auto step = [&](unsigned frames, unsigned wall) { frame += frames; real += wall; return clock.Read(real, true, frame); };
        assert(sender.Send(cast, 5, clock.Read(real, true, frame)));
        assert(!sender.Send(cast, 5, step(1, 3)));           // the next frame: 40 ms, dropped
        assert(sender.Send(other_cast, 5, step(0, 0)));      // distinct: at once
        assert(!sender.Send(other_cast, 5, step(1, 2000)));  // a 2 s stall is still one frame: dropped
        assert(sender.Send(other_cast, 5, step(1, 1)));      // 80 ms after the last send: goes
        assert(sender.Send(move, 5, step(1, 0)));
        for (int i = 1; i <= 4; ++i) assert(!sender.Send(move, 5, step(1, 500))); // 40..160 ms: dropped
        assert(sender.Send(move, 5, step(1, 0)));            // 200 ms: goes
        assert(sender.Send(chat, 1, step(0, 0)) && sender.Send(chat, 1, step(0, 0))); // 0x3A always
        // Menus and multiplayer read the wall clock: there 50 real ms open the skill window.
        FrameWait::SenderClock wall;
        Sender menu;
        assert(menu.Send(cast, 5, wall.Read(1000, false, 0)));
        assert(!menu.Send(cast, 5, wall.Read(1049, false, 0)) && menu.Send(cast, 5, wall.Read(1099, false, 0)));
    }

    std::puts("frame wait checks passed");
    return 0;
}
