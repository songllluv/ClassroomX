#ifndef RUNNER_SYSTEM_TOOLS_H_
#define RUNNER_SYSTEM_TOOLS_H_

#include <Windows.h>

#include <cstdint>
#include <string>
#include <vector>

// Snapshot of a running process used by the process manager page.
struct ProcessEntry {
  DWORD pid = 0;
  std::wstring name;
  std::wstring path;
  std::uint64_t working_set_bytes = 0;
};

// Installation state of the third-party Sandboxie-Plus package.
struct SandboxieInfo {
  bool installed = false;
  std::wstring directory;
  std::wstring start_exe;
  std::wstring version;
  bool service_running = false;
  bool driver_running = false;
};

// Enumerates running processes (pid > 0) with their image path and working set.
std::vector<ProcessEntry> EnumerateProcesses();

// True for ClassroomX itself and critical Windows processes that must never be
// terminated from the process manager.
bool IsProtectedProcess(DWORD pid, const std::wstring& name);

// Terminates the process. Returns ERROR_SUCCESS on success, ERROR_ACCESS_DENIED
// with `protected_name` filled for protected processes, or the Win32 error.
DWORD TerminateProcessById(DWORD pid, std::wstring* protected_name);

// True while a process with the given pid exists (works for elevated processes
// too because it only reads a Toolhelp snapshot).
bool IsProcessAlive(DWORD pid);

// Reads the Sandboxie-Plus installation from the registry, the service
// database and the default install directories.
SandboxieInfo DetectSandboxie();

// Starts `file` with `parameters` through the "runas" verb so Windows shows a
// UAC prompt. Returns ERROR_SUCCESS (with the new pid when available) or the
// Win32 error, for example ERROR_CANCELLED when the user declines UAC.
DWORD RunAsAdministrator(HWND owner, const std::wstring& file,
                         const std::wstring& parameters, DWORD* process_id);

#endif  // RUNNER_SYSTEM_TOOLS_H_
