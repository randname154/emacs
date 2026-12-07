/* SPDX-License-Identifier: GPL-3.0-or-later */
#include <libgccjit.h>
#include <stdio.h>

int
main (void)
{
  gcc_jit_context *ctxt = gcc_jit_context_acquire ();
  if (!ctxt)
    return 1;
  gcc_jit_type *type = gcc_jit_context_get_type (ctxt, GCC_JIT_TYPE_INT);
  gcc_jit_function *fn
    = gcc_jit_context_new_function (ctxt, NULL, GCC_JIT_FUNCTION_EXPORTED,
                                    type, "answer", 0, NULL, 0);
  gcc_jit_block_end_with_return (gcc_jit_function_new_block (fn, "entry"),
                                 NULL,
                                 gcc_jit_context_new_rvalue_from_int (ctxt, type, 42));
  gcc_jit_result *result = gcc_jit_context_compile (ctxt);
  if (!result)
    {
      fprintf (stderr, "libgccjit SDK probe: %s\n",
               gcc_jit_context_get_first_error (ctxt));
      gcc_jit_context_release (ctxt);
      return 2;
    }
  int (*answer) (void) = (int (*) (void)) gcc_jit_result_get_code (result, "answer");
  int status = !answer || answer () != 42;
  gcc_jit_result_release (result);
  gcc_jit_context_release (ctxt);
  if (status == 0)
    puts ("libgccjit SDK generated and executed native code");
  return status;
}
