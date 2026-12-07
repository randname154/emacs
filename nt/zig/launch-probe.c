/* Test surrogate for emacs.exe. Not installed or distributed as Emacs.  */
#include <string.h>

int
main (int argc, char **argv)
{
  return argc == 2 && strcmp (argv[1], "hello windows") == 0 ? 42 : 43;
}
