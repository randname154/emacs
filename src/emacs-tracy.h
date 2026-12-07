/* Optional Tracy instrumentation.  SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef EMACS_TRACY_H
#define EMACS_TRACY_H

#ifdef EMACS_TRACY
#include <tracy/TracyC.h>

struct emacs_tracy_scope
{
  uint64_t previous, start;
  const char *label;
  TracyCZoneCtx zone;
};

void emacs_tracy_init (void);
extern bool emacs_tracy_enabled;
extern bool emacs_tracy_lisp_enabled;
uint32_t emacs_tracy_lisp_enter (void);
void emacs_tracy_lisp_leave (uint32_t, Lisp_Object);
void emacs_tracy_scope_begin (struct emacs_tracy_scope *,
                              const struct ___tracy_source_location_data *,
                              bool);
void emacs_tracy_scope_end (void *);

#define EMACS_TRACY_BEGIN(name, label, active)                           \
  specpdl_ref name = SPECPDL_INDEX ();                                    \
  struct emacs_tracy_scope name##_scope = { .previous = UINT64_MAX };      \
  do                                                                     \
    {                                                                    \
      static const struct ___tracy_source_location_data location         \
        = { label, __func__, __FILE__, __LINE__, 0 };                      \
      if (emacs_tracy_enabled || emacs_tracy_lisp_enabled)                                           \
        {                                                                \
          record_unwind_protect_ptr (emacs_tracy_scope_end, &name##_scope);\
          emacs_tracy_scope_begin (&name##_scope, &location, active);      \
        }                                                                \
    }                                                                    \
  while (0)
#define EMACS_TRACY_END(name)                                             \
  do { if (emacs_tracy_enabled || emacs_tracy_lisp_enabled) unbind_to (name, Qnil); } while (0)
#else
#define EMACS_TRACY_BEGIN(name, label, active) ((void) 0)
#define EMACS_TRACY_END(name) ((void) 0)
#endif

#endif
