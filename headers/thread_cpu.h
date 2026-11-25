#pragma once

// Processor time used by the calling thread, in milliseconds: the time it ran, user and kernel
// mode, and not the time it waited while another thread had its processor. A tick whose wall
// time is far above its CPU time waited (preempted, or blocked in the kernel). Kept free of
// game dependencies so it can be tested on its own (tests/thread_cpu.cpp).
//
// QueryThreadCycleTime counts the cycles charged to the thread at every context switch and
// interrupt, so it has none of the 15.6 ms granularity of GetThreadTimes. On a processor with
// an invariant time-stamp counter (every one Charon runs on) those cycles are counter ticks at
// a fixed rate, which is calibrated here against QueryPerformanceCounter over everything since
// the first call: the longer the process runs, the closer the rate. The test checks the result
// against GetThreadTimes over a long spin, and against wall time on an idle stretch.
#include <windows.h>
#include <intrin.h>
#include <cstdint>

namespace ThreadCpu {
    struct Origin {
        uint64_t tsc;
        LARGE_INTEGER qpc;
        LARGE_INTEGER frequency;
    };

    // Taken at the first call; Charon makes that call when it starts.
    inline const Origin& Start() {
        static const Origin origin = [] {
            Origin o{};
            QueryPerformanceFrequency(&o.frequency);
            QueryPerformanceCounter(&o.qpc);
            o.tsc = __rdtsc();
            return o;
        }();
        return origin;
    }

    // Counter ticks per millisecond, from the counter and QueryPerformanceCounter since Start.
    inline double TicksPerMs() {
        const Origin& o = Start();
        LARGE_INTEGER now;
        QueryPerformanceCounter(&now);
        const uint64_t tsc = __rdtsc();
        const double ms = double(now.QuadPart - o.qpc.QuadPart) * 1000.0 / double(o.frequency.QuadPart);
        // Under a millisecond the two reads' skew would show; a typical rate stands in until then.
        if (ms < 1.0) return 3.0e6;
        return double(tsc - o.tsc) / ms;
    }

    // Cycles charged to the calling thread since it started.
    inline uint64_t Cycles() {
        ULONG64 cycles = 0;
        QueryThreadCycleTime(GetCurrentThread(), &cycles);
        return cycles;
    }

    inline double CyclesToMs(uint64_t cycles) { return double(cycles) / TicksPerMs(); }

    // Milliseconds of processor time the calling thread has used since it started.
    inline double Ms() { return CyclesToMs(Cycles()); }
}
