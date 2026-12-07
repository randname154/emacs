/* Optional Windows Tracy client and bounded Lisp call recorder.
   SPDX-License-Identifier: GPL-3.0-or-later */
#include <config.h>
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "lisp.h"
#include "emacs-tracy.h"

#ifndef CREATE_WAITABLE_TIMER_HIGH_RESOLUTION
# define CREATE_WAITABLE_TIMER_HIGH_RESOLUTION 0x00000002
#endif

enum { frames_per_second = 60, ring_size = 65536, depth_limit = 16384,
       symbol_bytes = 64, phase_size = 4096, heartbeat_size = 4096 };
static const uint64_t idle = 0;
static DWORD main_thread_id;
static HANDLE stop_event, heartbeat;
static uint64_t frequency, heartbeat_samples, heartbeat_busy_max;
/* Published by the main OS thread and consumed by the heartbeat. */
static volatile LONG64 active_since;
static wchar_t *trace_path;

bool emacs_tracy_enabled;
bool emacs_tracy_lisp_enabled;

struct call
{
  uint64_t start, end;
  uint32_t depth, length;
  unsigned char name[symbol_bytes];
};
static struct call ring[ring_size];
static uint64_t starts[depth_limit], written, depth_overflow;
static uint32_t depth;
struct phase { uint64_t start, end; const char *label; };
struct pulse { uint64_t at, busy; };
static struct phase phases[phase_size];
static struct pulse pulses[heartbeat_size];
static uint64_t phases_written;

static uint64_t
ticks (void)
{
  LARGE_INTEGER ts;
  QueryPerformanceCounter (&ts);
  return ts.QuadPart;
}

static uint64_t
set_active (uint64_t timestamp)
{
  return (uint64_t) InterlockedExchange64 (&active_since, timestamp);
}

void
emacs_tracy_scope_begin (struct emacs_tracy_scope *s,
                         const struct ___tracy_source_location_data *label,
                         bool active)
{
  if (emacs_tracy_enabled)
    s->zone = ___tracy_emit_zone_begin (label, true);
  s->previous = 0;
  bool main = GetCurrentThreadId () == main_thread_id;
  if (main && emacs_tracy_lisp_enabled)
    {
      s->start = ticks ();
      s->label = label->name;
    }
  if (main && emacs_tracy_enabled)
    {
      uint64_t previous
        = (uint64_t) InterlockedCompareExchange64 (&active_since, 0, 0);
      s->previous = set_active (active ? (previous ? previous : ticks ()) : idle);
    }
}

void
emacs_tracy_scope_end (void *arg)
{
  struct emacs_tracy_scope *s = arg;
  /* grow_specpdl may fail before this scope is entered. */
  if (s->previous == UINT64_MAX)
    return;
  if (s->label)
    phases[phases_written++ & (phase_size - 1)]
      = (struct phase) { s->start, ticks (), s->label };
  if (emacs_tracy_enabled && GetCurrentThreadId () == main_thread_id)
    {
      uint64_t current
        = (uint64_t) InterlockedCompareExchange64 (&active_since, 0, 0);
      set_active (s->previous && !current ? ticks () : s->previous);
    }
  if (emacs_tracy_enabled)
    TracyCZoneEnd (s->zone);
}

uint32_t
emacs_tracy_lisp_enter (void)
{
  if (GetCurrentThreadId () != main_thread_id)
    return 0;
  if (depth == depth_limit)
    {
      ++depth_overflow;
      return 0;
    }
  starts[depth++] = ticks ();
  return depth;
}

void
emacs_tracy_lisp_leave (uint32_t token, Lisp_Object function)
{
  uint64_t end = ticks ();
  struct call *entry = &ring[written++ & (ring_size - 1)];
  eassert (depth == token);
  depth = token - 1;
  entry->depth = depth;
  entry->start = starts[depth];
  entry->end = end;
  if (SYMBOLP (function))
    {
      Lisp_Object name = SYMBOL_NAME (function);
      ptrdiff_t length = SBYTES (name);
      entry->length = min (length, symbol_bytes);
      memcpy (entry->name, SDATA (name), entry->length);
    }
  else
    {
      static const char anonymous[] = "<anonymous>";
      entry->length = sizeof anonymous - 1;
      memcpy (entry->name, anonymous, entry->length);
    }
}

static uint64_t
overwritten (uint64_t total, uint64_t capacity)
{
  return total > capacity ? total - capacity : 0;
}

static void
save_lisp_trace (void)
{
  if (!trace_path || GetCurrentThreadId () != main_thread_id)
    return;
  FILE *out = _wfopen (trace_path, L"wb");
  if (!out)
    {
      fputs ("Emacs Tracy: cannot open Lisp trace file\n", stderr);
      return;
    }
  uint64_t first = overwritten (written, ring_size);
  uint64_t first_phase = overwritten (phases_written, phase_size);
  uint64_t first_pulse = overwritten (heartbeat_samples, heartbeat_size);
  fprintf (out, "emacs-lisp-trace-v3\t%llu\t%llu\t%llu\t%u\t%llu\t%llu\t%llu\t%llu\n",
           (unsigned long long) frequency, (unsigned long long) first,
           (unsigned long long) depth_overflow, (unsigned) depth,
           (unsigned long long) heartbeat_samples,
           (unsigned long long) heartbeat_busy_max,
           (unsigned long long) first_phase, (unsigned long long) first_pulse);
  for (uint64_t i = first; i < written; ++i)
    {
      const struct call *entry = &ring[i & (ring_size - 1)];
      fprintf (out, "L\t%llu\t%llu\t%u\t", (unsigned long long) entry->start,
               (unsigned long long) entry->end, (unsigned) entry->depth);
      for (uint32_t j = 0; j < entry->length; ++j)
        fprintf (out, "%02x", (unsigned) entry->name[j]);
      fputc ('\n', out);
    }
  for (uint64_t i = first_phase; i < phases_written; ++i)
    {
      const struct phase *entry = &phases[i & (phase_size - 1)];
      fprintf (out, "P\t%llu\t%llu\t%s\n", (unsigned long long) entry->start,
               (unsigned long long) entry->end, entry->label);
    }
  for (uint64_t i = first_pulse; i < heartbeat_samples; ++i)
    {
      const struct pulse *entry = &pulses[i & (heartbeat_size - 1)];
      fprintf (out, "H\t%llu\t%llu\n", (unsigned long long) entry->at,
               (unsigned long long) entry->busy);
    }
  if (fclose (out))
    fputs ("Emacs Tracy: could not finish writing the Lisp trace\n", stderr);
  free (trace_path);
  trace_path = NULL;
}

static DWORD WINAPI
mark_frames (void *unused)
{
  (void) unused;
  TracyCSetThreadName ("Emacs 60 Hz heartbeat");
  HANDLE timer = CreateWaitableTimerExW (NULL, NULL, CREATE_WAITABLE_TIMER_HIGH_RESOLUTION,
                                        TIMER_MODIFY_STATE | SYNCHRONIZE);
  HANDLE events[] = { stop_event, timer };
  uint64_t base = ticks (), frame = 1, last_slow = 0;
  for (;;)
    {
      uint64_t deadline = base + frame * frequency / frames_per_second;
      uint64_t now = ticks ();
      uint64_t remaining = deadline > now ? deadline - now : 0;
      LARGE_INTEGER due;
      due.QuadPart = -(LONGLONG) ((10000000 * remaining + frequency - 1)
                                  / frequency);
      if (timer && remaining && SetWaitableTimer (timer, &due, 0, NULL, NULL, FALSE))
        {
          if (WaitForMultipleObjects (2, events, FALSE, INFINITE) != WAIT_OBJECT_0 + 1)
            break;
        }
      else
        {
          DWORD wait_ms = (1000 * remaining + frequency - 1) / frequency;
          if (WaitForSingleObject (stop_event, wait_ms) != WAIT_TIMEOUT)
            break;
        }
      now = ticks ();
      if (now < deadline)
        continue;
      frame = max (frame + 1, (now - base) * frames_per_second / frequency + 1);
      uint64_t since
        = (uint64_t) InterlockedCompareExchange64 (&active_since, 0, 0);
      uint64_t busy = since && since <= now ? now - since : 0;
      if (emacs_tracy_lisp_enabled)
        pulses[heartbeat_samples & (heartbeat_size - 1)]
          = (struct pulse) { now, busy };
      ++heartbeat_samples;
      heartbeat_busy_max = max (heartbeat_busy_max, busy);
      if (!TracyCIsConnected)
        {
          last_slow = 0;
          continue;
        }
      TracyCFrameMarkNamed ("Emacs 60 Hz heartbeat");
      TracyCPlot ("Emacs main busy duration (ms)", busy * 1000.0 / frequency);
      if (busy >= (frequency + frames_per_second - 1) / frames_per_second
          && since != last_slow)
        {
          TracyCMessageL ("Emacs main thread exceeded 16.67 ms outside select");
          last_slow = since;
        }
    }
  if (timer)
    CloseHandle (timer);
  return 0;
}

static void
finish_profiling (void)
{
  if (heartbeat)
    {
      SetEvent (stop_event);
      WaitForSingleObject (heartbeat, INFINITE);
      CloseHandle (heartbeat);
    }
  if (stop_event)
    CloseHandle (stop_event);
  if (emacs_tracy_lisp_enabled)
    save_lisp_trace ();
  if (emacs_tracy_enabled)
    ___tracy_shutdown_profiler ();
}

void
emacs_tracy_init (void)
{
  const char *enable = getenv ("EMACS_TRACY");
  const wchar_t *path = _wgetenv (L"EMACS_TRACY_LISP_TRACE");
  if (path && *path)
    trace_path = _wcsdup (path);
  emacs_tracy_lisp_enabled = trace_path != NULL;
  if (!(enable && !strcmp (enable, "1")) && !emacs_tracy_lisp_enabled)
    return;

  /* Capture the native main thread ID; neither recorder needs Lisp locks. */
  main_thread_id = GetCurrentThreadId ();
  LARGE_INTEGER hz;
  QueryPerformanceFrequency (&hz);
  frequency = hz.QuadPart;

  if (enable && !strcmp (enable, "1"))
    {
      ___tracy_startup_profiler ();
      emacs_tracy_enabled = true;
      TracyCSetThreadName ("Emacs main");
      stop_event = CreateEventW (NULL, TRUE, FALSE, NULL);
      if (stop_event)
        heartbeat = CreateThread (NULL, 0, mark_frames, NULL, 0, NULL);
      if (!heartbeat)
        fputs ("Emacs Tracy: could not start the heartbeat thread\n", stderr);
    }
  atexit (finish_profiling);
}
