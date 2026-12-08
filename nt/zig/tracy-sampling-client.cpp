// SPDX-License-Identifier: GPL-3.0-or-later
// Tracy 0.15 normally stops a pre-existing singleton kernel logger and
// restarts it as its own. Leave any other Windows profiler's session alone.
// This affects only the bundled Tracy client's call, not Windows globally.
#define INITGUID
#define NOMINMAX
#include <winsock2.h>
#include <windows.h>
#include <evntrace.h>

static ULONG WINAPI
emacs_tracy_start_trace(PTRACEHANDLE handle, LPCSTR name, PEVENT_TRACE_PROPERTIES props)
{
    const ULONG status = StartTraceA(handle, name, props);
    return status == ERROR_ALREADY_EXISTS ? ERROR_BUSY : status;
}

#define StartTraceA emacs_tracy_start_trace
#include <TracyClient.cpp>
#undef StartTraceA

// Read-only: never elevate the process or start ETW from this query.
extern "C" int emacs_tracy_sampling_active(void)
{
    return tracy::s_sysTraceThread.load(std::memory_order_acquire) != nullptr;
}
