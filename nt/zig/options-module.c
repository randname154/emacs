/* SPDX-License-Identifier: GPL-3.0-or-later */
#include <emacs-module.h>

__declspec(dllexport) int plugin_is_GPL_compatible;

static emacs_value
probe (emacs_env *env, ptrdiff_t nargs, emacs_value *args, void *data)
{
  return env->intern (env, "zig-options-ok");
}

__declspec(dllexport) int
emacs_module_init (struct emacs_runtime *runtime)
{
  emacs_env *env = runtime->get_environment (runtime);
  emacs_value args[] = {
    env->intern (env, "zig-options-module"),
    env->make_function (env, 0, 0, probe, "Run the Windows module probe.", 0)
  };
  env->funcall (env, env->intern (env, "fset"), 2, args);
  return 0;
}
