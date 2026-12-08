// SPDX-License-Identifier: GPL-3.0-or-later
// Tracy 0.15 normally stops a pre-existing singleton kernel logger and
// restarts it as its own. Leave any other Windows profiler's session alone.
// This affects only the bundled Tracy client's call, not Windows globally.
#define INITGUID
#define NOMINMAX
#include <winsock2.h>
#include <windows.h>
#include <evntrace.h>
#include <dbghelp.h>
#include <atomic>
#include <cstring>

static ULONG WINAPI
emacs_tracy_start_trace(PTRACEHANDLE handle, LPCSTR name, PEVENT_TRACE_PROPERTIES props)
{
    const ULONG status = StartTraceA(handle, name, props);
    return status == ERROR_ALREADY_EXISTS ? ERROR_BUSY : status;
}

// These wrappers run on Tracy's symbol worker, in the existing DbgHelp
// session. Publish only capability bits, never addresses or filenames.
extern "C" void emacs_tracy_init(void);
static std::atomic<unsigned> emacs_symbol_state{0};
enum : unsigned {
    dbghelp_ready = 1, dbghelp_failed = 2, emacs_symbol_found = 4,
    symbol_query_seen = 8, symbol_query_resolved = 16
};

static BOOL WINAPI
emacs_tracy_sym_initialize(HANDLE process, PCSTR path, BOOL invade)
{
    const BOOL ok = SymInitialize(process, path, invade);
    const DWORD error = GetLastError();
    unsigned state = ok ? dbghelp_ready : dbghelp_failed;
    if (ok) {
        alignas(SYMBOL_INFO) char buffer[sizeof(SYMBOL_INFO) + MAX_SYM_NAME] = {};
        auto* info = reinterpret_cast<SYMBOL_INFO*>(buffer);
        info->SizeOfStruct = sizeof(SYMBOL_INFO);
        info->MaxNameLen = MAX_SYM_NAME;
        if (SymFromAddr(process, reinterpret_cast<DWORD64>(&emacs_tracy_init), nullptr, info)
            && std::strcmp(info->Name, "emacs_tracy_init") == 0)
            state |= emacs_symbol_found;
    }
    emacs_symbol_state.fetch_or(state, std::memory_order_release);
    SetLastError(error);
    return ok;
}

static BOOL WINAPI
emacs_tracy_sym_from_addr(HANDLE process, DWORD64 address, PDWORD64 displacement, PSYMBOL_INFO info)
{
    const BOOL ok = SymFromAddr(process, address, displacement, info);
    const unsigned bits = symbol_query_seen | (ok ? symbol_query_resolved : 0u);
    if ((emacs_symbol_state.load(std::memory_order_relaxed) & bits) != bits)
        emacs_symbol_state.fetch_or(bits, std::memory_order_release);
    return ok;
}

#define StartTraceA emacs_tracy_start_trace
#define SymInitialize emacs_tracy_sym_initialize
#define SymFromAddr emacs_tracy_sym_from_addr
#include <TracyClient.cpp>
#undef SymFromAddr
#undef SymInitialize
#undef StartTraceA

extern "C" void emacs_tracy_symbol_reset_queries(void)
{
    emacs_symbol_state.fetch_and(~(symbol_query_seen | symbol_query_resolved),
                                std::memory_order_acq_rel);
}

extern "C" unsigned emacs_tracy_symbol_state(const char** dbghelp, const char** pdb,
                                              const char** query)
{
    const unsigned state = emacs_symbol_state.load(std::memory_order_acquire);
    *dbghelp = state & dbghelp_ready ? "ready" : state & dbghelp_failed ? "failed" : "pending";
    *pdb = state & emacs_symbol_found ? "resolved" : state & dbghelp_ready ? "unresolved" : "pending";
    *query = state & symbol_query_resolved ? "resolved" : state & symbol_query_seen ? "unresolved" : "pending";
    return state;
}

// Read-only: never elevate the process or start ETW from this query.
extern "C" int emacs_tracy_sampling_active(void)
{
    return tracy::s_sysTraceThread.load(std::memory_order_acquire) != nullptr;
}
