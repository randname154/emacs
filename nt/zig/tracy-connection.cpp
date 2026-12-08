// SPDX-License-Identifier: GPL-3.0-or-later
#include <client/TracyProfiler.hpp>

// The C API has no connection ID for discontinuous frame marks.
extern "C" uint64_t emacs_tracy_connection()
{
    auto& profiler = tracy::GetProfiler();
    return profiler.IsConnected() ? profiler.ConnectionId() : 0;
}
