/* Optional Tracy instrumentation.  SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef EMACS_TRACY_H
#define EMACS_TRACY_H

#ifdef EMACS_TRACY
#include <tracy/TracyC.h>

struct emacs_tracy_scope
{
  uint64_t previous;
  TracyCZoneCtx zone;
};

void emacs_tracy_init (void);
extern bool emacs_tracy_enabled;
extern const char *emacs_tracy_openp_detail_filter;
void syms_of_emacs_tracy (void);
void emacs_tracy_unwind (specpdl_ref);
void emacs_tracy_scope_begin (struct emacs_tracy_scope *,
                              const struct ___tracy_source_location_data *,
                              bool);
void emacs_tracy_scope_end (void *);
void emacs_tracy_command_work (bool);
void emacs_tracy_scope_text (struct emacs_tracy_scope *, Lisp_Object);

#define EMACS_TRACY_BEGIN(name, label, active)                           \
  specpdl_ref name = SPECPDL_INDEX ();                                    \
  struct emacs_tracy_scope name##_scope = { .previous = UINT64_MAX };      \
  do                                                                     \
    {                                                                    \
      static const struct ___tracy_source_location_data location         \
        = { label, __func__, __FILE__, __LINE__, 0 };                      \
      if (emacs_tracy_enabled)                                           \
        {                                                                \
          record_unwind_protect_ptr (emacs_tracy_scope_end, &name##_scope);\
          emacs_tracy_scope_begin (&name##_scope, &location, active);      \
        }                                                                \
    }                                                                    \
  while (0)
#define EMACS_TRACY_COMMAND_WORK(busy)                                    \
  do { if (emacs_tracy_enabled) emacs_tracy_command_work (busy); } while (0)
#define EMACS_TRACY_TEXT(name, text)                                      \
  do { if (name##_scope.zone.active)                                      \
         emacs_tracy_scope_text (&name##_scope, text); } while (0)
#define EMACS_TRACY_END(name)                                             \
  do { if (emacs_tracy_enabled) unbind_to (name, Qnil); } while (0)
#else
#define EMACS_TRACY_COMMAND_WORK(busy) ((void) (busy))
#define EMACS_TRACY_BEGIN(name, label, active) ((void) 0)
#define EMACS_TRACY_TEXT(name, text) ((void) 0)
#define EMACS_TRACY_END(name) ((void) 0)
#endif

#endif
