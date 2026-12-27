#include "system_tools.h"

#include <psapi.h>
#include <shellapi.h>
#include <tlhelp32.h>
#include <winver.h>

#include <algorithm>
#include <cwctype>

namespace {

std::wstring ToLower(std::wstring text) {
  std::transform(text.begin(), text.end(), text.begin(),
                 [](wchar_t ch) {
                   return static_cast<wchar_t>(std::towlower(ch));
                 });
  return text;
}

std::wstring QueryProcessImagePath(DWORD process_id) {
  HANDLE process =
      OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, process_id);
  if (process == nullptr) {
    return {};
  }

  std::vector<wchar_t> buffer(32768, L'\0');
  DWORD size = static_cast<DWORD>(buffer.size());
  const BOOL success =
      QueryFullProcessImageNameW(process, 0, buffer.data(), &size);
  CloseHandle(process);

  if (!success || size == 0) {
    return {};
  }
  return std::wstring(buffer.data(), size);
}

std::uint64_t QueryProcessWorkingSet(DWORD process_id) {
  HANDLE process = OpenProcess(
      PROCESS_QUERY_LIMITED_INFORMATION | PROCESS_VM_READ, FALSE, process_id);

  if (process == nullptr) {
    process =
        OpenProcess(PROCESS_QUERY_INFORMATION | PROCESS_VM_READ, FALSE,
                    process_id);
  }
  if (process == nullptr) {
    return 0;
  }

  PROCESS_MEMORY_COUNTERS counters{};
  counters.cb = static_cast<DWORD>(sizeof(counters));
  std::uint64_t working_set = 0;
  if (GetProcessMemoryInfo(process, &counters,
                           static_cast<DWORD>(sizeof(counters)))) {
    working_set = static_cast<std::uint64_t>(counters.WorkingSetSize);
  }

  CloseHandle(process);
  return working_set;
}

bool FileExists(const std::wstring& path) {
  const DWORD attributes = GetFileAttributesW(path.c_str());
  return attributes != INVALID_FILE_ATTRIBUTES &&
         (attributes & FILE_ATTRIBUTE_DIRECTORY) == 0;
}

bool DirectoryExists(const std::wstring& path) {
  const DWORD attributes = GetFileAttributesW(path.c_str());
  return attributes != INVALID_FILE_ATTRIBUTES &&
         (attributes & FILE_ATTRIBUTE_DIRECTORY) != 0;
}

std::wstring TrimTrailingSeparators(std::wstring path) {
  while (path.size() > 3 &&
         (path.back() == L'\\' || path.back() == L'/')) {
    path.pop_back();
  }
  return path;
}

std::wstring ParentDirectory(const std::wstring& path) {
  const std::size_t slash = path.find_last_of(L"\\/");
  if (slash == std::wstring::npos || slash == 0) {
    return {};
  }
  return TrimTrailingSeparators(path.substr(0, slash));
}

std::wstring JoinPath(const std::wstring& directory,
                      const std::wstring& name) {
  if (directory.empty()) {
    return {};
  }
  std::wstring result = TrimTrailingSeparators(directory);
  if (!result.empty() && result.back() != L'\\') {
    result += L'\\';
  }
  result += name;
  return result;
}

bool ReadRegistryString(HKEY root, const wchar_t* subkey,
                        const wchar_t* value_name, std::wstring* output) {
  if (output == nullptr) {
    return false;
  }

  DWORD type = 0;
  DWORD size = 0;
  LSTATUS status = RegGetValueW(
      root, subkey, value_name, RRF_RT_REG_SZ | RRF_RT_REG_EXPAND_SZ, &type,
      nullptr, &size);
  if (status != ERROR_SUCCESS || size == 0) {
    return false;
  }

  std::wstring buffer(static_cast<std::size_t>(size) / sizeof(wchar_t), L'\0');
  status = RegGetValueW(root, subkey, value_name,
                        RRF_RT_REG_SZ | RRF_RT_REG_EXPAND_SZ, &type,
                        buffer.data(), &size);
  if (status != ERROR_SUCCESS) {
    return false;
  }

  while (!buffer.empty() && buffer.back() == L'\0') {
    buffer.pop_back();
  }
  if (buffer.empty()) {
    return false;
  }

  *output = std::move(buffer);
  return true;
}

std::wstring GetEnvironmentString(const wchar_t* name) {
  wchar_t buffer[32768] = {};
  const DWORD length = GetEnvironmentVariableW(
      name, buffer, static_cast<DWORD>(std::size(buffer)));
  if (length == 0 || length >= static_cast<DWORD>(std::size(buffer))) {
    return {};
  }
  return std::wstring(buffer, length);
}

bool IsServiceRunning(const wchar_t* service_name) {
  SC_HANDLE manager =
      OpenSCManagerW(nullptr, nullptr, SC_MANAGER_CONNECT);
  if (manager == nullptr) {
    return false;
  }

  bool running = false;
  SC_HANDLE service =
      OpenServiceW(manager, service_name, SERVICE_QUERY_STATUS);
  if (service != nullptr) {
    SERVICE_STATUS_PROCESS status{};
    DWORD needed = 0;
    if (QueryServiceStatusEx(service, SC_STATUS_PROCESS_INFO,
                             reinterpret_cast<LPBYTE>(&status),
                             sizeof(status), &needed)) {
      running = status.dwCurrentState == SERVICE_RUNNING;
    }
    CloseServiceHandle(service);
  }

  CloseServiceHandle(manager);
  return running;
}

std::wstring GetFileVersionString(const std::wstring& path) {
  DWORD handle = 0;
  const DWORD size = GetFileVersionInfoSizeW(path.c_str(), &handle);
  if (size == 0) {
    return {};
  }

  std::vector<BYTE> data(size);
  if (!GetFileVersionInfoW(path.c_str(), 0, size, data.data())) {
    return {};
  }

  VS_FIXEDFILEINFO* info = nullptr;
  UINT info_size = 0;
  if (!VerQueryValueW(data.data(), L"\\",
                      reinterpret_cast<LPVOID*>(&info), &info_size) ||
      info == nullptr) {
    return {};
  }

  const DWORD major = HIWORD(info->dwFileVersionMS);
  const DWORD minor = LOWORD(info->dwFileVersionMS);
  const DWORD build = HIWORD(info->dwFileVersionLS);
  const DWORD revision = LOWORD(info->dwFileVersionLS);
  return std::to_wstring(major) + L"." + std::to_wstring(minor) + L"." +
         std::to_wstring(build) + L"." + std::to_wstring(revision);
}

bool IsSameOrInside(const std::wstring& candidate,
                    const std::wstring& prefix) {
  if (candidate.empty() || prefix.empty()) {
    return false;
  }
  const std::wstring left = ToLower(candidate);
  const std::wstring right = ToLower(prefix);
  if (left.compare(0, right.size(), right) != 0) {
    return false;
  }
  return left.size() == right.size() || left[right.size()] == L'\\' ||
         right.back() == L'\\';
}

}  // namespace

std::vector<ProcessEntry> EnumerateProcesses() {
  std::vector<ProcessEntry> processes;

  HANDLE snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  if (snapshot == INVALID_HANDLE_VALUE) {
    return processes;
  }

  PROCESSENTRY32W entry{};
  entry.dwSize = static_cast<DWORD>(sizeof(entry));

  if (Process32FirstW(snapshot, &entry)) {
    do {
      if (entry.th32ProcessID == 0) {
        continue;
      }

      ProcessEntry item;
      item.pid = entry.th32ProcessID;
      item.name = entry.szExeFile;
      item.path = QueryProcessImagePath(entry.th32ProcessID);
      item.working_set_bytes = QueryProcessWorkingSet(entry.th32ProcessID);
      processes.push_back(std::move(item));
    } while (Process32NextW(snapshot, &entry));
  }

  CloseHandle(snapshot);
  return processes;
}

bool IsProtectedProcess(DWORD pid, const std::wstring& name) {
  if (pid == 0 || pid <= 4 || pid == GetCurrentProcessId()) {
    return true;
  }

  const std::wstring lower = ToLower(name);
  static const wchar_t* const kProtectedNames[] = {
      L"system",
      L"registry",
      L"memory compression",
      L"secure system",
      L"smss.exe",
      L"csrss.exe",
      L"wininit.exe",
      L"winlogon.exe",
      L"services.exe",
      L"lsass.exe",
      L"lsaiso.exe",
      L"fontdrvhost.exe",
      L"dwm.exe",
      L"explorer.exe",
      L"sihost.exe",
      L"classroomx.exe",
  };

  for (const wchar_t* protected_name : kProtectedNames) {
    if (lower == protected_name) {
      return true;
    }
  }
  return false;
}

DWORD TerminateProcessById(DWORD pid, std::wstring* protected_name) {
  if (pid == 0 || pid == GetCurrentProcessId()) {
    return ERROR_ACCESS_DENIED;
  }

  // Resolve the image name so a protected process cannot be killed just
  // because its pid changed since the UI last refreshed.
  std::wstring name;
  HANDLE probe =
      OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
  if (probe == nullptr) {
    const DWORD error = GetLastError();
    return error != ERROR_SUCCESS ? error : ERROR_INVALID_PARAMETER;
  }
  {
    std::vector<wchar_t> buffer(32768, L'\0');
    DWORD size = static_cast<DWORD>(buffer.size());
    if (QueryFullProcessImageNameW(probe, 0, buffer.data(), &size) &&
        size > 0) {
      std::wstring full_path(buffer.data(), size);
      const std::size_t slash = full_path.find_last_of(L"\\/");
      name = slash == std::wstring::npos ? full_path
                                         : full_path.substr(slash + 1);
    }
  }
  CloseHandle(probe);

  if (IsProtectedProcess(pid, name)) {
    if (protected_name != nullptr) {
      *protected_name = name;
    }
    return ERROR_ACCESS_DENIED;
  }

  HANDLE process = OpenProcess(PROCESS_TERMINATE, FALSE, pid);
  if (process == nullptr) {
    return GetLastError();
  }

  const BOOL terminated = TerminateProcess(process, 1);
  const DWORD error = terminated ? ERROR_SUCCESS : GetLastError();
  CloseHandle(process);
  return error;
}

bool IsProcessAlive(DWORD pid) {
  if (pid == 0) {
    return false;
  }

  HANDLE snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  if (snapshot == INVALID_HANDLE_VALUE) {
    return false;
  }

  bool alive = false;
  PROCESSENTRY32W entry{};
  entry.dwSize = static_cast<DWORD>(sizeof(entry));
  if (Process32FirstW(snapshot, &entry)) {
    do {
      if (entry.th32ProcessID == pid) {
        alive = true;
        break;
      }
    } while (Process32NextW(snapshot, &entry));
  }

  CloseHandle(snapshot);
  return alive;
}

SandboxieInfo DetectSandboxie() {
  SandboxieInfo info;

  const wchar_t* const kUninstallKey =
      L"Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\"
      L"Sandboxie-Plus_is1";

  std::wstring version;
  std::wstring registry_dir;
  for (HKEY root : {HKEY_LOCAL_MACHINE, HKEY_CURRENT_USER}) {
    std::wstring value;
    if (ReadRegistryString(root, kUninstallKey, L"Inno Setup: App Path",
                           &value)) {
      registry_dir = TrimTrailingSeparators(value);
    }
    if (ReadRegistryString(root, kUninstallKey, L"DisplayVersion", &value)) {
      version = value;
    }
  }

  std::vector<std::wstring> candidates;

  // The kernel driver's ImagePath points at <dir>\SbieDrv.sys.
  std::wstring driver_image;
  if (ReadRegistryString(HKEY_LOCAL_MACHINE,
                         L"SYSTEM\\CurrentControlSet\\Services\\SbieDrv",
                         L"ImagePath", &driver_image)) {
    std::wstring path = driver_image;
    if (path.rfind(L"\\??\\", 0) == 0) {
      path.erase(0, 4);
    } else if (path.rfind(L"\\\\?\\", 0) == 0) {
      path.erase(0, 4);
    } else if (path.rfind(L"\\SystemRoot\\", 0) == 0) {
      path = GetEnvironmentString(L"SystemRoot") + path.substr(11);
    }
    const std::wstring parent = ParentDirectory(path);
    if (!parent.empty()) {
      candidates.push_back(parent);
    }
  }

  if (!registry_dir.empty()) {
    candidates.push_back(registry_dir);
  }

  for (const wchar_t* variable :
       {L"ProgramW6432", L"ProgramFiles", L"ProgramFiles(x86)"}) {
    const std::wstring base = GetEnvironmentString(variable);
    if (!base.empty()) {
      candidates.push_back(JoinPath(base, L"Sandboxie-Plus"));
    }
  }
  const std::wstring local_app_data = GetEnvironmentString(L"LOCALAPPDATA");
  if (!local_app_data.empty()) {
    candidates.push_back(
        JoinPath(JoinPath(local_app_data, L"Programs"), L"Sandboxie-Plus"));
  }

  std::vector<std::wstring> seen;
  for (const std::wstring& candidate : candidates) {
    if (candidate.empty() || !DirectoryExists(candidate)) {
      continue;
    }
    const std::wstring key = ToLower(candidate);
    if (std::find(seen.begin(), seen.end(), key) != seen.end()) {
      continue;
    }
    seen.push_back(key);

    const std::wstring start_exe = JoinPath(candidate, L"Start.exe");
    if (!FileExists(start_exe)) {
      continue;
    }

    info.installed = true;
    info.directory = TrimTrailingSeparators(candidate);
    info.start_exe = start_exe;
    break;
  }

  if (!info.installed) {
    // Fall back to a portable copy sitting next to the executable.
    wchar_t module_path[MAX_PATH] = {};
    const DWORD length =
        GetModuleFileNameW(nullptr, module_path, MAX_PATH);
    if (length > 0 && length < MAX_PATH) {
      const std::wstring portable =
          JoinPath(ParentDirectory(module_path), L"Sandboxie-Plus");
      const std::wstring start_exe = JoinPath(portable, L"Start.exe");
      if (DirectoryExists(portable) && FileExists(start_exe)) {
        info.installed = true;
        info.directory = TrimTrailingSeparators(portable);
        info.start_exe = start_exe;
      }
    }
  }

  if (info.installed) {
    if (version.empty() ||
        !IsSameOrInside(info.directory, registry_dir)) {
      const std::wstring file_version =
          GetFileVersionString(info.start_exe);
      if (!file_version.empty()) {
        version = file_version;
      }
    }
    info.version = version;
    info.service_running = IsServiceRunning(L"SbieSvc");
    info.driver_running = IsServiceRunning(L"SbieDrv");
  }

  return info;
}

DWORD RunAsAdministrator(HWND owner, const std::wstring& file,
                         const std::wstring& parameters, DWORD* process_id) {
  if (process_id != nullptr) {
    *process_id = 0;
  }
  if (file.empty()) {
    return ERROR_FILE_NOT_FOUND;
  }

  SHELLEXECUTEINFOW info{};
  info.cbSize = sizeof(info);
  info.hwnd = owner;
  info.lpVerb = L"runas";
  info.lpFile = file.c_str();
  info.lpParameters = parameters.empty() ? nullptr : parameters.c_str();
  info.nShow = SW_SHOWNORMAL;
  info.fMask = SEE_MASK_NOCLOSEPROCESS | SEE_MASK_NOASYNC;

  SetLastError(ERROR_SUCCESS);
  if (!ShellExecuteExW(&info)) {
    const DWORD error = GetLastError();
    return error != ERROR_SUCCESS ? error : ERROR_GEN_FAILURE;
  }

  if (process_id != nullptr && info.hProcess != nullptr) {
    *process_id = GetProcessId(info.hProcess);
  }
  if (info.hProcess != nullptr) {
    CloseHandle(info.hProcess);
  }
  return ERROR_SUCCESS;
}
