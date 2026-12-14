#pragma once

#include <windows.h>
#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <cwchar>
#include <string_view>

namespace ScriptLogPipe {

constexpr DWORD MessageBytes = 4096;
constexpr size_t HeaderBytes = sizeof(int64_t) + 1; // sequence, then truncation flag
constexpr wchar_t PipePrefix[] = L"\\\\.\\pipe\\charon-yarb-";
constexpr wchar_t WatermarkPrefix[] = L"Local\\charon-yarb-";

// A harness-owned pagefile mapping outlives the writer, including forced exits.
struct alignas(8) Watermark {
    volatile LONG64 attempted;
    volatile LONG pid;
    volatile LONG mode; // 0 awaiting writer, 1 pipe, 2 startup fallback
    volatile LONG error; // startup failure or first runtime write error
    volatile LONG stop; // +20, set once by the launcher on request
    volatile LONG polled; // +24, launcher's GetTickCount at its last stop-file poll, zero if unsupported
    volatile LONG grid; // +28, 0 unsupported, 1 no dumpgrid file, 2 file present
};
static_assert(offsetof(Watermark, attempted) == 0 && offsetof(Watermark, pid) == 8 &&
    offsetof(Watermark, mode) == 12 && offsetof(Watermark, error) == 16 &&
    offsetof(Watermark, stop) == 20 && offsetof(Watermark, polled) == 24 &&
    offsetof(Watermark, grid) == 28, "YARB log watermark layout");

// The harness polls on its own process. Revert to the file if the launcher
// stopped updating. Unsigned milliseconds also cover a tick counter wrap.
enum class StopState { Unavailable, Running, Requested };
inline StopState ReadStop(LONG requested, DWORD polled, DWORD now) {
    if (requested) return StopState::Requested;
    if (!polled || now - polled > 2000) return StopState::Unavailable;
    return StopState::Running;
}

class Writer {
    HANDLE pipe = INVALID_HANDLE_VALUE;
    Watermark* watermark = nullptr;
    bool failed = false;

public:
    bool Active() const { return pipe != INVALID_HANDLE_VALUE; }
    bool CanWrite() const { return Active() && !failed; }
    StopState Stop(LONG* grid = nullptr) const {
        if (grid) *grid = 0;
        if (!watermark || !Active()) return StopState::Unavailable;
        const auto polled = DWORD(InterlockedCompareExchange(&watermark->polled,0,0));
        const auto requested = InterlockedCompareExchange(&watermark->stop,0,0);
        const auto state = ReadStop(requested,polled,GetTickCount());
        if (grid && state == StopState::Running) *grid = InterlockedCompareExchange(&watermark->grid,0,0);
        return state;
    }

    // Call once at scripting startup. The harness has already created both endpoints.
    DWORD Start(const wchar_t* token) {
        if (wcslen(token) != 32 || wcsspn(token,L"0123456789abcdef") != 32) return ERROR_INVALID_NAME;
        wchar_t name[80];
        swprintf_s(name,L"%ls%ls",WatermarkPrefix,token);
        const HANDLE mapping = OpenFileMappingW(FILE_MAP_WRITE,FALSE,name);
        if (!mapping) return GetLastError();
        watermark = static_cast<Watermark*>(MapViewOfFile(mapping,FILE_MAP_WRITE,0,0,sizeof(Watermark)));
        DWORD error = watermark ? ERROR_SUCCESS : GetLastError();
        CloseHandle(mapping);
        if (error) return error;
        InterlockedExchange(&watermark->pid,LONG(GetCurrentProcessId()));

        swprintf_s(name,L"%ls%ls",PipePrefix,token);
        pipe = CreateFileW(name,GENERIC_WRITE,0,nullptr,OPEN_EXISTING,
            SECURITY_SQOS_PRESENT | SECURITY_IDENTIFICATION,nullptr);
        if (!Active()) error = GetLastError();
        else {
            DWORD mode = PIPE_READMODE_MESSAGE | PIPE_NOWAIT;
            if (!SetNamedPipeHandleState(pipe,&mode,nullptr,nullptr)) {
                error = GetLastError();
                CloseHandle(pipe);
                pipe = INVALID_HANDLE_VALUE;
            }
        }
        if (error) InterlockedExchange(&watermark->error,LONG(error));
        InterlockedExchange(&watermark->mode,error ? 2 : 1);
        if (error) {
            UnmapViewOfFile(watermark);
            watermark = nullptr;
        }
        return error;
    }

    void Write(std::string_view line, const SYSTEMTIME& time, DWORD pid) {
        const int64_t sequence = InterlockedIncrement64(&watermark->attempted);
        if (failed) return; // Continue counting through a disconnect without touching disk or the pipe.

        char message[MessageBytes];
        std::memcpy(message,&sequence,sizeof(sequence));
        const int prefix = sprintf_s(message+HeaderBytes,MessageBytes-HeaderBytes,
            "%02d:%02d:%02d.%03d [%lu] ",time.wHour,time.wMinute,time.wSecond,time.wMilliseconds,pid);
        size_t length = HeaderBytes + size_t(prefix), at = 0;
        for (; at < line.size() && line[at] != '\0'; ++at) {
            const char ch = line[at];
            if (length + (ch == '\n' ? 2 : 1) > MessageBytes-2) break;
            if (ch == '\n') message[length++] = '\r'; // Preserve Windows stdio text-mode output.
            message[length++] = ch;
        }
        message[sizeof(sequence)] = at < line.size() && line[at] != '\0' ? 1 : 0;
        message[length++] = '\r';
        message[length++] = '\n';

        DWORD written = 0;
        const BOOL ok = WriteFile(pipe,message,DWORD(length),&written,nullptr);
        // Message-type PIPE_NOWAIT writes are whole messages or successful zero-byte writes.
        if (!ok || (written != 0 && written != length)) {
            InterlockedExchange(&watermark->error,LONG(ok ? ERROR_WRITE_FAULT : GetLastError()));
            failed = true;
        }
    }
};

}
