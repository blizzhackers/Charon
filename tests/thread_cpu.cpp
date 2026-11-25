// Checks headers/thread_cpu.h: the calling thread's processor time in milliseconds.
// 1. A thread that sleeps uses next to none.
// 2. A spinning thread uses about its wall time: of several spins, the least disturbed one
//    (the machine may be busy) is within a few percent of it, and none exceeds it.
// 3. Over a long spin it agrees with GetThreadTimes, the kernel's own account (whose 15.6 ms
//    granularity is allowed for).
// 4. The cost of one reading, reported and bounded.
#include "headers/thread_cpu.h"
#include <cassert>
#include <cstdio>

namespace {
double WallMs() {
    LARGE_INTEGER now, frequency;
    QueryPerformanceCounter(&now);
    QueryPerformanceFrequency(&frequency);
    return double(now.QuadPart) * 1000.0 / double(frequency.QuadPart);
}

void Spin(double ms) {
    const double until = WallMs() + ms;
    volatile unsigned sink = 0;
    while (WallMs() < until) sink = sink + 1;
}

double KernelMs() {
    FILETIME created, exited, kernel, user;
    GetThreadTimes(GetCurrentThread(), &created, &exited, &kernel, &user);
    auto ms = [](FILETIME t) { return double((uint64_t(t.dwHighDateTime) << 32) | t.dwLowDateTime) / 10000.0; };
    return ms(kernel) + ms(user);
}
}

int main() {
    ThreadCpu::Start();
    Spin(200); // the rate's calibration has something to go on

    // 1.
    double cpu = ThreadCpu::Ms();
    Sleep(100);
    const double slept = ThreadCpu::Ms() - cpu;
    std::printf("sleep 100 ms: cpu %.3f ms\n", slept);
    assert(slept >= 0 && slept < 2.0);

    // 2.
    double best = 0, worst = 1e9;
    for (int i = 0; i < 8; ++i) {
        const double wall = WallMs();
        cpu = ThreadCpu::Ms();
        Spin(30);
        const double ratio = (ThreadCpu::Ms() - cpu) / (WallMs() - wall);
        if (ratio > best) best = ratio;
        if (ratio < worst) worst = ratio;
    }
    std::printf("spin 30 ms x8: cpu/wall best %.4f, worst %.4f\n", best, worst);
    assert(best > 0.95 && best < 1.02);

    // 3.
    const double kernel = KernelMs();
    cpu = ThreadCpu::Ms();
    Spin(600);
    const double ours = ThreadCpu::Ms() - cpu, theirs = KernelMs() - kernel;
    std::printf("spin 600 ms: cycles %.1f ms, GetThreadTimes %.1f ms\n", ours, theirs);
    assert(ours > theirs - 32.0 - theirs * 0.03 && ours < theirs + 32.0 + theirs * 0.03);

    // 4.
    const int calls = 100000;
    const double wall = WallMs();
    double sum = 0;
    for (int i = 0; i < calls; ++i) sum += ThreadCpu::Ms();
    const double each = (WallMs() - wall) * 1e6 / calls;
    std::printf("one reading: %.0f ns (%d readings, checksum %.0f)\n", each, calls, sum > 0 ? 1.0 : 0.0);
    assert(each < 5000);

    std::printf("thread_cpu: all cases passed\n");
    return 0;
}
