#pragma once

#include <cmath>

// How long the game's message loop may sleep after an idle pass. Kept free of
// game dependencies so the arithmetic can be tested against a model of the
// single player frame gate (tests/frame_wait.cpp).
//
// The gate (SrvProcessAllGames, 0x52fc20) runs a frame once `now - last`
// reaches `period`, where `last` is the tick it recorded for the frame before.
namespace FrameWait {
    // A binary fraction gives the script clock an exact origin for 40 ms
    // increments. Round forward by less than one microsecond on game entry.
    inline double GameClockEntryMs(double ms) {
        return std::ceil(ms * 1024.0) / 1024.0;
    }

    // What the game itself slept after every pass (MessageGameLoop, 0x451c42).
    const unsigned IdleMs = 10;

    // singlePlayer: the server steps in this loop, at the rate the setting asks for.
    // period:  milliseconds per frame. last: tick of the last frame, 0 before the first.
    // now:     the gate's clock. stepped: a frame ran since the previous call.
    inline unsigned Milliseconds(bool singlePlayer, int period, int last, int now, bool stepped) {
        // Multiplayer keeps its own pace; idle as the game did.
        if (!singlePlayer || period <= 0 || !last) return IdleMs;
        const int left = period - (now - last);
        // Until the gate opens, and never longer than a frame if the clocks disagree.
        if (left > 0) return unsigned(left < period ? left : period);
        // The frame is due. Either the loop is behind and must not wait, or
        // nothing is stepping (the pause menu, loading) and it idles as before.
        if (stepped) return 0;
        return unsigned(period) < IdleMs ? unsigned(period) : IdleMs;
    }

    // A viewer may slow a deterministic game without changing the time
    // seen by the simulation. Pace distinct playable frames on a real
    // deadline. Never make up a loading screen or a pause by fast-forwarding.
    struct ViewerClock {
        unsigned due = 0, lastFrame = 0;
        int lastPeriod = 0;

        unsigned Wait(bool playing, unsigned frame, unsigned now, int period) {
            if (!playing || period <= 0 || period > 1000) {
                lastPeriod = 0;
                return 0;
            }
            if (lastPeriod == period && frame == lastFrame) return 0;
            // Unsigned differences also cover a tick or frame counter wrap.
            if (lastPeriod != period || frame - lastFrame != 1 || now - due >= unsigned(period)) due = now;
            due += unsigned(period);
            lastPeriod = period;
            lastFrame = frame;
            return due - now;
        }
    };

    // The duplicate sender (0x478350) uses 200 ms, or 50 ms for skills.
    // Active single player uses exactly 40 ms per client frame, as scripts do:
    // scaling coarse GetTickCount by the target rate can suppress a request
    // even after six script frames. Menus, loading and multiplayer use real time.
    // Observe on every game/menu loop too, so transitions do not need a packet.
    struct SenderClock {
        unsigned value = 0, lastReal = 0, lastFrame = 0;
        bool started = false, lastMode = false;
        unsigned Read(unsigned real, bool activeSinglePlayer, unsigned frame) {
            if (!started) {
                started = true;
                value = real;
            }
            else {
                const unsigned elapsed = real - lastReal;
                const unsigned frames = frame - lastFrame;
                // Small unsigned deltas include frame wrap; a backward reset
                // rebases on real time, without treating it as billions of frames.
                value += activeSinglePlayer && lastMode && frames < 0x80000000u
                    ? frames * 40u : elapsed;
            }
            lastReal = real;
            lastFrame = frame;
            lastMode = activeSinglePlayer;
            return value; // DWORD arithmetic wraps like GetTickCount
        }
    };
}
