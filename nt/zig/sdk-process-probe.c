/* SPDX-License-Identifier: GPL-3.0-or-later */
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <dbghelp.h>
#include <stdio.h>
#include <wchar.h>

static void
trace (HANDLE process, DWORD tid)
{
  HANDLE thread = OpenThread (THREAD_GET_CONTEXT | THREAD_QUERY_INFORMATION,
                              FALSE, tid);
  if (!thread)
    return;

  CONTEXT ctx = { .ContextFlags = CONTEXT_FULL };
  if (GetThreadContext (thread, &ctx))
    {
      SymSetOptions (SYMOPT_UNDNAME | SYMOPT_DEFERRED_LOADS);
      SymInitialize (process, NULL, TRUE);
      STACKFRAME64 frame = { 0 };
      frame.AddrPC.Offset = ctx.Rip;
      frame.AddrFrame.Offset = ctx.Rbp;
      frame.AddrStack.Offset = ctx.Rsp;
      frame.AddrPC.Mode = frame.AddrFrame.Mode = frame.AddrStack.Mode = AddrModeFlat;
      for (int i = 0; i < 16 && frame.AddrPC.Offset; ++i)
        {
          union { SYMBOL_INFO info; char space[sizeof (SYMBOL_INFO) + 256]; } sym;
          sym.info.SizeOfStruct = sizeof (SYMBOL_INFO);
          sym.info.MaxNameLen = 256;
          DWORD64 displacement = 0;
          IMAGEHLP_MODULE64 module = { .SizeOfStruct = sizeof (module) };
          SymGetModuleInfo64 (process, frame.AddrPC.Offset, &module);
          const char *name = SymFromAddr (process, frame.AddrPC.Offset,
                                         &displacement, &sym.info)
                             ? sym.info.Name : "?";
          fprintf (stderr, "  %s+0x%llx (%s+0x%llx)\n", module.ModuleName,
                   frame.AddrPC.Offset - module.BaseOfImage, name, displacement);
          if (!StackWalk64 (IMAGE_FILE_MACHINE_AMD64, process, thread, &frame,
                            &ctx, NULL, SymFunctionTableAccess64,
                            SymGetModuleBase64, NULL))
            break;
        }
      SymCleanup (process);
    }
  CloseHandle (thread);
}

int
wmain (int argc, wchar_t **argv)
{
  if (argc != 3)
    return 2;
  wchar_t cmd[4096];
  int len = swprintf (cmd, sizeof cmd / sizeof *cmd,
                      L"\"%ls\" -Q --batch -l \"%ls\"", argv[1], argv[2]);
  if (len < 0 || len >= sizeof cmd / sizeof *cmd)
    return 2;
  STARTUPINFOW si = { .cb = sizeof (si) };
  PROCESS_INFORMATION pi;
  if (!CreateProcessW (argv[1], cmd, NULL, NULL, FALSE,
                       DEBUG_ONLY_THIS_PROCESS, NULL, NULL, &si, &pi))
    {
      fprintf (stderr, "Debug process start failed: %lu\n", GetLastError ());
      return 3;
    }
  DWORD result = 3;
  DEBUG_EVENT event;
  while (WaitForDebugEvent (&event, 30000))
    {
      DWORD disposition = DBG_CONTINUE;
      if (event.dwDebugEventCode == CREATE_PROCESS_DEBUG_EVENT &&
          event.u.CreateProcessInfo.hFile)
        CloseHandle (event.u.CreateProcessInfo.hFile);
      if (event.dwDebugEventCode == LOAD_DLL_DEBUG_EVENT && event.u.LoadDll.hFile)
        CloseHandle (event.u.LoadDll.hFile);
      if (event.dwDebugEventCode == EXCEPTION_DEBUG_EVENT)
        {
          const EXCEPTION_RECORD *e = &event.u.Exception.ExceptionRecord;
          if (e->ExceptionCode != EXCEPTION_BREAKPOINT)
            disposition = DBG_EXCEPTION_NOT_HANDLED;
          if (e->ExceptionCode == 0xc0000409 || !event.u.Exception.dwFirstChance)
            {
              fprintf (stderr, "Process exception 0x%08lx, subcode %llu\n",
                       e->ExceptionCode,
                       e->NumberParameters ? (unsigned long long) e->ExceptionInformation[0] : 0);
              trace (pi.hProcess, event.dwThreadId);
            }
        }
      if (event.dwDebugEventCode == EXIT_PROCESS_DEBUG_EVENT)
        result = event.u.ExitProcess.dwExitCode;
      ContinueDebugEvent (event.dwProcessId, event.dwThreadId, disposition);
      if (event.dwDebugEventCode == EXIT_PROCESS_DEBUG_EVENT)
        break;
    }
  CloseHandle (pi.hThread);
  CloseHandle (pi.hProcess);
  return (int) result;
}
