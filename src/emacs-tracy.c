/* Optional Windows Tracy client and bounded Lisp call recorder.
   SPDX-License-Identifier: GPL-3.0-or-later */
#include <config.h>
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "lisp.h"
#include "coding.h"
#include "emacs-tracy.h"

#ifndef CREATE_WAITABLE_TIMER_HIGH_RESOLUTION
# define CREATE_WAITABLE_TIMER_HIGH_RESOLUTION 0x00000002
#endif

enum {
  frames_per_second = 60, zone_depth_limit = 16384,
  symbol_limit = 16384, symbol_bytes = 96,
  manual_limit = 128, manual_bytes = 96
};
static DWORD main_thread_id;
static HANDLE stop_event, ready_event, heartbeat;
static uint64_t frequency;
/* Published by the main OS thread and consumed by the heartbeat. */
static volatile LONG64 active_since;
/* Only the Emacs main thread publishes command state / readiness.  The
   heartbeat owns all FrameMark calls and the deadline.  */
static volatile LONG command_work, ready_serial, frame_pending;

bool emacs_tracy_enabled;
const char *emacs_tracy_openp_detail_filter;
extern uint64_t emacs_tracy_connection (void);
#ifdef EMACS_TRACY_SAMPLING
extern int emacs_tracy_sampling_active (void);
extern unsigned emacs_tracy_symbol_state (const char **, const char **,
                                          const char **);
extern void emacs_tracy_symbol_reset_queries (void);
#endif

static struct symbol_location
{
  struct ___tracy_source_location_data site;
  char name[symbol_bytes];
} symbol_locations[symbol_limit];
static uint32_t locations_used, zone_depth;
static TracyCZoneCtx zones[zone_depth_limit];

static struct manual_range
{
  uint32_t section;
  uint64_t connection;
  EMACS_INT token;
  ptrdiff_t binding_depth;
} manual[manual_limit];
static unsigned manual_used;
static EMACS_INT next_token;
static uint64_t
ticks (void)
{
  LARGE_INTEGER ts;
  QueryPerformanceCounter (&ts);
  return ts.QuadPart;
}

static void
publish_ready (void)
{
  InterlockedIncrement (&ready_serial);
  if (ready_event && InterlockedCompareExchange (&frame_pending, 0, 0))
    SetEvent (ready_event);
}

void
emacs_tracy_command_work (bool busy)
{
  if (GetCurrentThreadId () != main_thread_id)
    return;
  InterlockedExchange (&command_work, busy);
  if (!busy)
    publish_ready ();
}

static uint64_t
set_active (uint64_t timestamp)
{
  uint64_t was = (uint64_t) InterlockedExchange64 (&active_since, timestamp);
  if (was && !timestamp && !InterlockedCompareExchange (&command_work, 0, 0))
    publish_ready ();
  return was;
}

void
emacs_tracy_scope_begin (struct emacs_tracy_scope *s,
                         const struct ___tracy_source_location_data *label,
                         bool active)
{
  if (GetCurrentThreadId () != main_thread_id)
    return;
  s->zone = ___tracy_emit_zone_begin (label, true);
  uint64_t previous
    = (uint64_t) InterlockedCompareExchange64 (&active_since, 0, 0);
  s->previous = set_active (active ? (previous ? previous : ticks ()) : 0);
}

static uint64_t
frame_budget_ticks (void)
{
  return (frequency + frames_per_second - 1) / frames_per_second;
}

void
emacs_tracy_scope_text (struct emacs_tracy_scope *s, Lisp_Object text)
{
  if (!TracyCIsConnected || !STRINGP (text))
    return;
  /* Tracy copies these bytes synchronously. Never retain a GC-owned
     pointer; only filename annotations pay for UTF-8 conversion. */
  Lisp_Object encoded = ENCODE_UTF_8 (text);
  const char *data = SSDATA (encoded);
  size_t len = SBYTES (encoded);
  if (len >= UINT16_MAX)
    {
      len = UINT16_MAX - 1;
      while (((unsigned char) data[len] & 0xc0) == 0x80)
        --len;
    }
  if (len)
    TracyCZoneText (s->zone, data, len);
}

void
emacs_tracy_scope_end (void *arg)
{
  struct emacs_tracy_scope *s = arg;
  /* grow_specpdl may fail before this scope is entered. */
  if (s->previous == UINT64_MAX)
    return;
  uint64_t current
    = (uint64_t) InterlockedCompareExchange64 (&active_since, 0, 0);
  TracyCZoneEnd (s->zone);
  /* Preserve the newer start when a nested intentional wait split the
     segment. Restoring the old timestamp would count that wait as work. */
  set_active (s->previous ? (current ? current : ticks ()) : 0);
}

static const struct ___tracy_source_location_data *
lisp_location (Lisp_Object function)
{
  static const struct ___tracy_source_location_data overflow
    = { "Lisp: source table full", "Emacs Lisp", "Lisp", 0, 0 };

  eassert (SYMBOLP (function));
  struct Lisp_Symbol *symbol = XSYMBOL (function);
  uint32_t slot = symbol->u.s.tracy_location;
  if (slot)
    return &symbol_locations[slot - 1].site;
  if (locations_used == symbol_limit)
    return &overflow;

  /* Static source locations are referenced by address in the Tracy protocol,
     even after GC or a disconnect.  Publish each immutable name only once. */
  struct symbol_location *location = &symbol_locations[locations_used];
  Lisp_Object name = symbol->u.s.name;
  size_t len = min (SBYTES (name), symbol_bytes - 1);
  memcpy (location->name, SDATA (name), len);
  location->name[len] = 0;
  location->site = (struct ___tracy_source_location_data)
    { location->name, "Emacs Lisp", "Lisp", 0, 0x4586aa };
  symbol->u.s.tracy_location = ++locations_used;
  return &location->site;
}

uint32_t
emacs_tracy_lisp_enter (Lisp_Object function)
{
  /* Opaque callable objects do not carry a reliable Lisp name.  Keep
     their named descendants without an unidentifiable wrapper zone.  */
  if (!SYMBOLP (function) || GetCurrentThreadId () != main_thread_id
      || !TracyCIsConnected || zone_depth == zone_depth_limit
      || EQ (function, Qtracy_zone_begin) || EQ (function, Qtracy_zone_end))
    return 0;
  TracyCZoneCtx zone = ___tracy_emit_zone_begin (lisp_location (function), true);
  if (!zone.active)
    return 0;
  zones[zone_depth] = zone;
  return ++zone_depth;
}

void
emacs_tracy_lisp_leave (uint32_t token)
{
  eassert (token == zone_depth);
  TracyCZoneEnd (zones[--zone_depth]);
}

/* Sections have independent IDs: unlike CPU zones, they can overlap
   across Lisp calls without nesting constraints or another frame set. */
static void
end_range (struct manual_range *range, uint64_t connection)
{
  if (!range->token)
    return;
  range->token = 0;
  if (connection && range->connection == connection)
    TracyCSectionLeave (range->section);
}

static uint64_t
manual_connection (void)
{
  if (!emacs_tracy_enabled || GetCurrentThreadId () != main_thread_id)
    return 0;
  return emacs_tracy_connection ();
}

void
emacs_tracy_unwind (specpdl_ref target)
{
  if (!emacs_tracy_enabled || GetCurrentThreadId () != main_thread_id
      || !manual_used)
    return;
  uint64_t connection = manual_connection ();
  ptrdiff_t boundary = unwrap_specpdl_ref (target);
  for (unsigned i = 0; i < manual_used; ++i)
    if (manual[i].binding_depth > boundary)
      end_range (&manual[i], connection);
}

DEFUN ("tracy-zone-begin", Ftracy_zone_begin, Stracy_zone_begin, 1, 1, 0,
       doc: /* Start a manual Tracy range named NAME, a string or symbol.
Return a token for `tracy-zone-end', or nil when Tracy is disconnected,
when not on the main thread, or when the bounded range table is full.  */)
  (Lisp_Object name)
{
  uint64_t connection = manual_connection ();
  if (!connection)
    return Qnil;
  if (SYMBOLP (name))
    name = SYMBOL_NAME (name);
  CHECK_STRING (name);
  char key[manual_bytes] = {0};
  size_t len = min (SBYTES (name), sizeof key - 1);
  memcpy (key, SDATA (name), len);

  struct manual_range *range = NULL;
  for (unsigned i = 0; i < manual_used; ++i)
    if (!manual[i].token || manual[i].connection != connection)
      {
        range = &manual[i];
        break;
      }
  if (!range)
    {
      if (manual_used == manual_limit)
        return Qnil;
      range = &manual[manual_used++];
    }
  if (next_token == MOST_POSITIVE_FIXNUM)
    return Qnil;
  uint32_t section = TracyCSectionEnter ("Lisp range: %s", key);
  if (!section)
    return Qnil;
  range->section = section;
  range->token = ++next_token;
  range->connection = connection;
  range->binding_depth = unwrap_specpdl_ref (SPECPDL_INDEX ());
  return make_fixnum (range->token);
}

DEFUN ("tracy-zone-end", Ftracy_zone_end, Stracy_zone_end, 1, 1, 0,
       doc: /* End the range returned by `tracy-zone-begin'.
Return t if TOKEN closed a range in the current capture; return nil for
nil, stale, or already closed tokens.  */)
  (Lisp_Object token)
{
  uint64_t connection = manual_connection ();
  if (!connection || !FIXNUMP (token) || XFIXNUM (token) <= 0)
    return Qnil;
  for (unsigned i = 0; i < manual_used; ++i)
    if (manual[i].token == XFIXNUM (token))
      {
        bool live = manual[i].connection == connection;
        end_range (&manual[i], connection);
        return live ? Qt : Qnil;
      }
  return Qnil;
}

void
syms_of_emacs_tracy (void)
{
  DEFSYM (Qtracy_zone_begin, "tracy-zone-begin");
  DEFSYM (Qtracy_zone_end, "tracy-zone-end");
  defsubr (&Stracy_zone_begin);
  defsubr (&Stracy_zone_end);
}

static DWORD WINAPI
mark_frames (void *unused)
{
  (void) unused;
  TracyCSetThreadName ("Emacs 60 Hz heartbeat");
  HANDLE timer = CreateWaitableTimerExW (NULL, NULL, CREATE_WAITABLE_TIMER_HIGH_RESOLUTION,
                                        TIMER_MODIFY_STATE | SYNCHRONIZE);
  HANDLE events[] = { stop_event, ready_event, timer };
  const uint64_t period = frame_budget_ticks ();
  uint64_t deadline = ticks (), last_slow = 0, connection = 0;
  bool pending = false;
#ifdef EMACS_TRACY_SAMPLING
  unsigned previous_symbols = UINT_MAX;
#endif
  LONG last_ready = 0;
  for (;;)
    {
      uint64_t epoch = emacs_tracy_connection ();
      uint64_t now = ticks ();
      LONG ready = InterlockedCompareExchange (&ready_serial, 0, 0);
      uint64_t since
        = (uint64_t) InterlockedCompareExchange64 (&active_since, 0, 0);
      bool busy = since || InterlockedCompareExchange (&command_work, 0, 0);
      if (epoch != connection)
        {
          connection = epoch;
          pending = false;
          InterlockedExchange (&frame_pending, 0);
          last_slow = 0;
          deadline = now;
          if (epoch)
            {
              TracyCFrameMark;
              deadline = now + period;
#ifdef EMACS_TRACY_SAMPLING
              previous_symbols = UINT_MAX;
              emacs_tracy_symbol_reset_queries ();
              /* Exercise online symbol replies even without ETW elevation. */
              TracyCZoneNS (symbol_probe, "Tracy symbol probe", 8, true);
              TracyCZoneEnd (symbol_probe);
              if (emacs_tracy_sampling_active ())
                TracyCMessageL ("Emacs CPU stack sampling: Windows ETW active");
              else
                TracyCMessageL ("Emacs CPU stack sampling: Windows ETW unavailable");
#endif
            }
        }
#ifdef EMACS_TRACY_SAMPLING
      if (epoch)
        {
          const char *dbghelp, *pdb, *query;
          unsigned symbols = emacs_tracy_symbol_state (&dbghelp, &pdb, &query);
          if (symbols != previous_symbols)
            {
              previous_symbols = symbols;
              char text[160];
              snprintf (text, sizeof text,
                        "Tracy symbols: DbgHelp %s; Emacs PDB %s; query %s",
                        dbghelp, pdb, query);
              TracyCMessage (text, strlen (text));
            }
        }
#endif
      if (epoch && (pending || now >= deadline))
        {
          if (!busy || (pending && ready != last_ready))
            {
              TracyCFrameMark;
              deadline = now + period;
              if (pending)
                TracyCMessageL ("Emacs frame recovered after missed deadline");
              pending = false;
              InterlockedExchange (&frame_pending, 0);
            }
          else if (!pending)
            {
              last_ready = ready;
              pending = true;
              InterlockedExchange (&frame_pending, 1);
              /* A checkpoint between our snapshot and the request did
                 not see the flag, so it may not have signaled. */
              if (InterlockedCompareExchange (&ready_serial, 0, 0) != ready)
                continue;
            }
        }
      uint64_t duration = since && since <= now ? now - since : 0;
      if (epoch)
        {
          TracyCPlot ("Emacs main busy duration (ms)", duration * 1000.0 / frequency);
          if (duration >= period && since != last_slow)
            {
              TracyCMessageL ("Emacs main thread exceeded 16.67 ms outside select");
              last_slow = since;
            }
        }

      uint64_t target = !epoch || pending ? now + period : deadline;
      uint64_t current = ticks ();
      if (current >= target)
        continue;
      uint64_t remaining = target - current;
      LARGE_INTEGER due;
      due.QuadPart = -(LONGLONG) ((10000000 * remaining + frequency - 1)
                                  / frequency);
      DWORD result;
      if (timer && SetWaitableTimer (timer, &due, 0, NULL, NULL, FALSE))
        result = WaitForMultipleObjects (3, events, FALSE, INFINITE);
      else
        {
          DWORD wait_ms = (1000 * remaining + frequency - 1) / frequency;
          result = WaitForMultipleObjects (2, events, FALSE, wait_ms);
        }
      if (result == WAIT_OBJECT_0 || result == WAIT_FAILED)
        break;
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
  if (ready_event)
    CloseHandle (ready_event);
  uint64_t connection = manual_connection ();
  for (unsigned i = 0; i < manual_used; ++i)
    end_range (&manual[i], connection);
  ___tracy_shutdown_profiler ();
}

void
emacs_tracy_init (void)
{
  const char *enable = getenv ("EMACS_TRACY");
  if (!enable || strcmp (enable, "1"))
    return;

  const char *filter = getenv ("EMACS_TRACY_OPENP_DETAIL");
  if (filter && *filter)
    emacs_tracy_openp_detail_filter = xstrdup (filter);

  /* Capture the native main thread ID; neither recorder needs Lisp locks. */
  main_thread_id = GetCurrentThreadId ();
  LARGE_INTEGER hz;
  QueryPerformanceFrequency (&hz);
  frequency = hz.QuadPart;

  ___tracy_startup_profiler ();
  emacs_tracy_enabled = true;
  TracyCSetThreadName ("Emacs main");
  stop_event = CreateEventW (NULL, TRUE, FALSE, NULL);
  ready_event = CreateEventW (NULL, FALSE, FALSE, NULL);
  if (stop_event && ready_event)
    heartbeat = CreateThread (NULL, 0, mark_frames, NULL, 0, NULL);
  if (!heartbeat)
    fputs ("Emacs Tracy: could not start the heartbeat thread\n", stderr);
  atexit (finish_profiling);

  /* On-demand clients discard events before the handshake.  Allow the
     local viewer to attach before the first startup Lisp (including
     early-init.el), without blocking indefinitely if it never connects.  */
  uint64_t started = ticks ();
  while (!emacs_tracy_connection () && ticks () - started < 5 * frequency)
    Sleep (10);
}
