
#include "flutter_window.h"

#include <commdlg.h>
#include <shellapi.h>

#include <optional>
#include <string>
#include <utility>
#include <cstdint>
#include <variant>
#include <vector>

#include "flutter/generated_plugin_registrant.h"
#include "system_tools.h"

namespace {

// Hotkey IDs carried by WM_HOTKEY.
constexpr int kHotkeyIncrease = 1;
constexpr int kHotkeyDecrease = 2;
constexpr int kHotkeyResetOpacity = 3;

// All shortcuts use Ctrl + Alt.
constexpr UINT kHotkeyModifiers = MOD_CONTROL | MOD_ALT;

// Protection overlay refresh interval.
constexpr UINT_PTR kOverlayTimerId = 0xCA11;
constexpr UINT kOverlayRefreshIntervalMs = 100;

// Convert an integer received from Dart.
bool TryGetInt64(const flutter::EncodableValue& value, int64_t* output) {
  if (output == nullptr) {
    return false;
  }

  if (const auto* value32 = std::get_if<int32_t>(&value)) {
    *output = *value32;
    return true;
  }

  if (const auto* value64 = std::get_if<int64_t>(&value)) {
    *output = *value64;
    return true;
  }

  return false;
}

// Convert an integer received from Dart into a native HWND.
bool TryGetWindowHandle(
    const flutter::EncodableValue* value,
    HWND* window) {
  if (value == nullptr || window == nullptr) {
    return false;
  }

  int64_t raw_handle = 0;

  if (!TryGetInt64(*value, &raw_handle) || raw_handle <= 0) {
    return false;
  }

  *window = reinterpret_cast<HWND>(
      static_cast<uintptr_t>(raw_handle));
  return true;
}

// Returns true when the current process is running with an elevated token.
bool IsProcessElevated() {
  HANDLE token = nullptr;

  if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) {
    return false;
  }

  TOKEN_ELEVATION elevation{};
  DWORD returned_size = 0;
  const BOOL success = GetTokenInformation(
      token,
      TokenElevation,
      &elevation,
      sizeof(elevation),
      &returned_size);

  CloseHandle(token);

  return success != FALSE && elevation.TokenIsElevated != 0;
}

// Relaunch this executable through the "runas" verb. Windows shows a UAC
// consent prompt and the user must click "Yes" before the elevated process
// starts. Returns ERROR_SUCCESS when the elevated process was launched.
DWORD RestartAsAdministrator(HWND owner) {
  wchar_t path[MAX_PATH] = {};
  const DWORD length = GetModuleFileNameW(nullptr, path, MAX_PATH);

  if (length == 0) {
    return GetLastError() != ERROR_SUCCESS ? GetLastError() : ERROR_FILE_NOT_FOUND;
  }

  if (length >= MAX_PATH) {
    return ERROR_INSUFFICIENT_BUFFER;
  }

  SetLastError(ERROR_SUCCESS);

  const HINSTANCE result = ShellExecuteW(
      owner,
      L"runas",
      path,
      nullptr,
      nullptr,
      SW_SHOWNORMAL);

  if (reinterpret_cast<INT_PTR>(result) > 32) {
    return ERROR_SUCCESS;
  }

  const DWORD last_error = GetLastError();
  if (last_error != ERROR_SUCCESS) {
    // ERROR_CANCELLED (1223) means the user declined the UAC prompt.
    return last_error;
  }

  return static_cast<DWORD>(reinterpret_cast<INT_PTR>(result));
}

// Returns the full executable path of a running process, or an empty string
// when the process cannot be queried (for example elevated processes).
std::wstring QueryProcessImagePath(DWORD processId) {
  HANDLE process = OpenProcess(
      PROCESS_QUERY_LIMITED_INFORMATION, FALSE, processId);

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

  return std::wstring(buffer.data());
}

// Opens Explorer with the given file selected, or with its parent directory
// when the file no longer exists.
bool RevealInExplorer(HWND owner, const std::wstring& path) {
  if (path.empty()) {
    return false;
  }

  std::wstring target = path;
  for (wchar_t& ch : target) {
    if (ch == L'/') {
      ch = L'\\';
    }
  }

  std::wstring parameters;
  const DWORD attributes = GetFileAttributesW(target.c_str());

  if (attributes != INVALID_FILE_ATTRIBUTES) {
    parameters = L"/select,\"" + target + L"\"";
  } else {
    const std::size_t slash = target.find_last_of(L'\\');
    if (slash == std::wstring::npos || slash == 0) {
      return false;
    }

    target.resize(slash);
    const DWORD directory_attributes =
        GetFileAttributesW(target.c_str());

    if (directory_attributes == INVALID_FILE_ATTRIBUTES ||
        (directory_attributes & FILE_ATTRIBUTE_DIRECTORY) == 0) {
      return false;
    }

    parameters = L"\"" + target + L"\"";
  }

  const HINSTANCE result = ShellExecuteW(
      owner,
      L"open",
      L"explorer.exe",
      parameters.c_str(),
      nullptr,
      SW_SHOWNORMAL);
  return reinterpret_cast<INT_PTR>(result) > 32;
}

// Shows the standard Windows file picker for executable files.
std::wstring BrowseForExecutable(
    HWND owner,
    const std::wstring& initialPath) {
  std::wstring initial_directory;

  if (!initialPath.empty()) {
    std::wstring probe = initialPath;
    for (wchar_t& ch : probe) {
      if (ch == L'/') {
        ch = L'\\';
      }
    }

    const DWORD attributes = GetFileAttributesW(probe.c_str());

    if (attributes != INVALID_FILE_ATTRIBUTES) {
      if ((attributes & FILE_ATTRIBUTE_DIRECTORY) != 0) {
        initial_directory = probe;
      } else {
        const std::size_t slash = probe.find_last_of(L'\\');
        if (slash != std::wstring::npos && slash > 0) {
          probe.resize(slash);
        }
        if (GetFileAttributesW(probe.c_str()) !=
            INVALID_FILE_ATTRIBUTES) {
          initial_directory = probe;
        }
      }
    } else {
      const std::size_t slash = probe.find_last_of(L'\\');
      if (slash != std::wstring::npos && slash > 0) {
        const std::wstring parent = probe.substr(0, slash);
        const DWORD parent_attributes =
            GetFileAttributesW(parent.c_str());
        if (parent_attributes != INVALID_FILE_ATTRIBUTES &&
            (parent_attributes & FILE_ATTRIBUTE_DIRECTORY) != 0) {
          initial_directory = parent;
        }
      }
    }
  }

  std::vector<wchar_t> buffer(32768, L'\0');
  OPENFILENAMEW dialog{};
  dialog.lStructSize = sizeof(dialog);
  dialog.hwndOwner = owner;
  dialog.lpstrFilter =
      L"\u53ef\u6267\u884c\u6587\u4ef6 (*.exe)\0*.exe\0"
      L"\u6240\u6709\u6587\u4ef6 (*.*)\0*.*\0";
  dialog.lpstrFile = buffer.data();
  dialog.nMaxFile = static_cast<DWORD>(buffer.size());
  dialog.lpstrInitialDir =
      initial_directory.empty() ? nullptr : initial_directory.c_str();
  dialog.lpstrTitle = L"\u9009\u62e9\u53ef\u6267\u884c\u6587\u4ef6";
  dialog.Flags = OFN_FILEMUSTEXIST | OFN_PATHMUSTEXIST |
      OFN_HIDEREADONLY | OFN_NOCHANGEDIR | OFN_EXPLORER;

  if (!GetOpenFileNameW(&dialog)) {
    return {};
  }

  return std::wstring(buffer.data());
}

// Convert a Dart UTF-8 string into a wide string for Win32 APIs.
std::wstring Utf8ToWide(const std::string& text) {
  if (text.empty()) {
    return {};
  }

  const int length = MultiByteToWideChar(
      CP_UTF8,
      0,
      text.data(),
      static_cast<int>(text.size()),
      nullptr,
      0);

  if (length <= 0) {
    return {};
  }

  std::wstring result(static_cast<std::size_t>(length), L'\0');
  MultiByteToWideChar(
      CP_UTF8,
      0,
      text.data(),
      static_cast<int>(text.size()),
      result.data(),
      length);
  return result;
}

// Convert a wide Win32 string into UTF-8 for the Dart channel.
std::string WideToUtf8(const wchar_t* text) {
  if (text == nullptr || text[0] == L'\0') {
    return {};
  }

  const int length = WideCharToMultiByte(
      CP_UTF8, 0, text, -1, nullptr, 0, nullptr, nullptr);

  if (length <= 1) {
    return {};
  }

  std::string result(static_cast<std::size_t>(length), '\0');
  WideCharToMultiByte(
      CP_UTF8, 0, text, -1, result.data(), length, nullptr, nullptr);
  result.resize(static_cast<std::size_t>(length - 1));
  return result;
}

// Parse a [processId, windowHandle] list sent from Dart.
bool TryGetProcessAndWindow(
    const flutter::EncodableValue* value,
    DWORD* process_id,
    HWND* window) {
  if (value == nullptr || process_id == nullptr || window == nullptr) {
    return false;
  }

  const auto* list = std::get_if<flutter::EncodableList>(value);
  if (list == nullptr || list->size() != 2) {
    return false;
  }

  int64_t raw_process_id = 0;
  int64_t raw_handle = 0;

  if (!TryGetInt64((*list)[0], &raw_process_id) ||
      !TryGetInt64((*list)[1], &raw_handle) ||
      raw_process_id <= 0 ||
      raw_process_id > 0xFFFFFFFFLL ||
      raw_handle <= 0) {
    return false;
  }

  *process_id = static_cast<DWORD>(raw_process_id);
  *window = reinterpret_cast<HWND>(
      static_cast<uintptr_t>(raw_handle));
  return true;
}

const char* BroadcastKindToString(BroadcastWindowKind kind) {
  switch (kind) {
    case BroadcastWindowKind::kBlackScreen:
      return "blackscreen";
    case BroadcastWindowKind::kFullscreen:
      return "fullscreen";
    case BroadcastWindowKind::kBroadcast:
    default:
      return "broadcast";
  }
}

const char* BroadcastActionToString(BroadcastWindowAction action) {
  return action == BroadcastWindowAction::kHidden ? "hidden" : "windowed";
}

flutter::EncodableValue BuildBroadcastStatusValue(
    const BroadcastStatus& status) {
  flutter::EncodableMap result;

  result.emplace(
      flutter::EncodableValue(std::string("enabled")),
      flutter::EncodableValue(status.enabled));
  result.emplace(
      flutter::EncodableValue(std::string("hideBlackScreen")),
      flutter::EncodableValue(status.options.hideBlackScreen));
  result.emplace(
      flutter::EncodableValue(std::string("keepTopmost")),
      flutter::EncodableValue(status.options.keepTopmost));
  result.emplace(
      flutter::EncodableValue(std::string("widthPercent")),
      flutter::EncodableValue(
          static_cast<int32_t>(status.options.widthPercent)));
  result.emplace(
      flutter::EncodableValue(std::string("heightPercent")),
      flutter::EncodableValue(
          static_cast<int32_t>(status.options.heightPercent)));
  result.emplace(
      flutter::EncodableValue(std::string("windowCount")),
      flutter::EncodableValue(static_cast<int32_t>(status.windowCount)));
  result.emplace(
      flutter::EncodableValue(std::string("windowedCount")),
      flutter::EncodableValue(static_cast<int32_t>(status.windowedCount)));
  result.emplace(
      flutter::EncodableValue(std::string("hiddenCount")),
      flutter::EncodableValue(static_cast<int32_t>(status.hiddenCount)));
  result.emplace(
      flutter::EncodableValue(std::string("lastErrorCode")),
      flutter::EncodableValue(
          static_cast<int32_t>(status.lastErrorCode)));

  flutter::EncodableList processes;
  for (const std::wstring& name : status.options.targetProcesses) {
    processes.emplace_back(
        flutter::EncodableValue(WideToUtf8(name.c_str())));
  }
  result.emplace(
      flutter::EncodableValue(std::string("targetProcesses")),
      flutter::EncodableValue(std::move(processes)));

  flutter::EncodableList windows;
  windows.reserve(status.windows.size());
  for (const BroadcastWindowStatus& window : status.windows) {
    flutter::EncodableMap item;
    item.emplace(
        flutter::EncodableValue(std::string("handle")),
        flutter::EncodableValue(static_cast<int64_t>(window.handle)));
    item.emplace(
        flutter::EncodableValue(std::string("processId")),
        flutter::EncodableValue(static_cast<int64_t>(window.processId)));
    item.emplace(
        flutter::EncodableValue(std::string("processName")),
        flutter::EncodableValue(WideToUtf8(window.processName.c_str())));
    item.emplace(
        flutter::EncodableValue(std::string("title")),
        flutter::EncodableValue(WideToUtf8(window.title.c_str())));
    item.emplace(
        flutter::EncodableValue(std::string("kind")),
        flutter::EncodableValue(std::string(BroadcastKindToString(window.kind))));
    item.emplace(
        flutter::EncodableValue(std::string("action")),
        flutter::EncodableValue(
            std::string(BroadcastActionToString(window.action))));
    item.emplace(
        flutter::EncodableValue(std::string("managed")),
        flutter::EncodableValue(window.managed));
    item.emplace(
        flutter::EncodableValue(std::string("errorCode")),
        flutter::EncodableValue(static_cast<int32_t>(window.errorCode)));
    windows.emplace_back(std::move(item));
  }
  result.emplace(
      flutter::EncodableValue(std::string("windows")),
      flutter::EncodableValue(std::move(windows)));

  return flutter::EncodableValue(std::move(result));
}

// Applies a subset of broadcast options received from Dart to `options`.
// Returns false with a readable message when a value has the wrong type.
bool ApplyBroadcastOptions(
    const flutter::EncodableMap& values,
    BroadcastOptions* options,
    std::string* error_message) {
  if (options == nullptr || error_message == nullptr) {
    return false;
  }

  for (const auto& entry : values) {
    const auto* key = std::get_if<std::string>(&entry.first);
    if (key == nullptr) {
      continue;
    }

    const flutter::EncodableValue& value = entry.second;

    if (*key == "hideBlackScreen" || *key == "keepTopmost") {
      const auto* flag = std::get_if<bool>(&value);
      if (flag == nullptr) {
        *error_message = "Option \"" + *key + "\" must be a boolean.";
        return false;
      }
      if (*key == "hideBlackScreen") {
        options->hideBlackScreen = *flag;
      } else {
        options->keepTopmost = *flag;
      }
      continue;
    }

    if (*key == "widthPercent" || *key == "heightPercent") {
      int64_t number = 0;
      if (!TryGetInt64(value, &number)) {
        *error_message = "Option \"" + *key + "\" must be an integer.";
        return false;
      }
      // The native layer clamps the value to a safe range.
      if (number < -1000000) {
        number = -1000000;
      } else if (number > 1000000) {
        number = 1000000;
      }
      if (*key == "widthPercent") {
        options->widthPercent = static_cast<int>(number);
      } else {
        options->heightPercent = static_cast<int>(number);
      }
      continue;
    }

    if (*key == "targetProcesses") {
      const auto* list = std::get_if<flutter::EncodableList>(&value);
      if (list == nullptr) {
        *error_message =
            "Option \"targetProcesses\" must be a list of process names.";
        return false;
      }

      std::vector<std::wstring> names;
      names.reserve(list->size());
      for (const auto& item : *list) {
        const auto* name = std::get_if<std::string>(&item);
        if (name == nullptr) {
          *error_message =
              "Option \"targetProcesses\" must only contain strings.";
          return false;
        }
        names.push_back(Utf8ToWide(*name));
      }
      options->targetProcesses = std::move(names);
      continue;
    }
  }

  return true;
}

flutter::EncodableValue BuildProcessListValue() {
  const DWORD current_process_id = GetCurrentProcessId();
  flutter::EncodableList processes;

  for (const ProcessEntry& process : EnumerateProcesses()) {
    flutter::EncodableMap item;
    item.emplace(
        flutter::EncodableValue(std::string("pid")),
        flutter::EncodableValue(static_cast<int64_t>(process.pid)));
    item.emplace(
        flutter::EncodableValue(std::string("name")),
        flutter::EncodableValue(WideToUtf8(process.name.c_str())));
    item.emplace(
        flutter::EncodableValue(std::string("path")),
        flutter::EncodableValue(WideToUtf8(process.path.c_str())));
    item.emplace(
        flutter::EncodableValue(std::string("memoryBytes")),
        flutter::EncodableValue(
            static_cast<int64_t>(process.working_set_bytes)));
    item.emplace(
        flutter::EncodableValue(std::string("isCurrent")),
        flutter::EncodableValue(process.pid == current_process_id));
    item.emplace(
        flutter::EncodableValue(std::string("isProtected")),
        flutter::EncodableValue(
            IsProtectedProcess(process.pid, process.name)));
    processes.emplace_back(std::move(item));
  }

  return flutter::EncodableValue(std::move(processes));
}

flutter::EncodableValue BuildSandboxieInfoValue() {
  const SandboxieInfo info = DetectSandboxie();
  flutter::EncodableMap result;

  result.emplace(
      flutter::EncodableValue(std::string("installed")),
      flutter::EncodableValue(info.installed));
  result.emplace(
      flutter::EncodableValue(std::string("directory")),
      flutter::EncodableValue(WideToUtf8(info.directory.c_str())));
  result.emplace(
      flutter::EncodableValue(std::string("startExe")),
      flutter::EncodableValue(WideToUtf8(info.start_exe.c_str())));
  result.emplace(
      flutter::EncodableValue(std::string("version")),
      flutter::EncodableValue(WideToUtf8(info.version.c_str())));
  result.emplace(
      flutter::EncodableValue(std::string("serviceRunning")),
      flutter::EncodableValue(info.service_running));
  result.emplace(
      flutter::EncodableValue(std::string("driverRunning")),
      flutter::EncodableValue(info.driver_running));

  return flutter::EncodableValue(std::move(result));
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);

  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }

  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  // Create the global hotkey channel.
  hotkey_channel_ =
      std::make_unique<
          flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          "classroomx/hotkeys",
          &flutter::StandardMethodCodec::GetInstance());

  hotkey_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<
                 flutter::MethodResult<flutter::EncodableValue>> result) {
        if (call.method_name() == "registerHotkeys") {
          if (RegisterHotkeys()) {
            result->Success(flutter::EncodableValue());
          } else {
            result->Error(
                "HOTKEY_REGISTER_FAILED",
                "Failed to register global hotkeys. A shortcut may already be in use.",
                flutter::EncodableValue(
                    static_cast<int>(last_hotkey_error_)));
          }
          return;
        }

        if (call.method_name() == "unregisterHotkeys") {
          UnregisterHotkeys();
          result->Success(flutter::EncodableValue());
          return;
        }

        result->NotImplemented();
      });

  // Load the native module embedded in the executable.
  native_dll_.Load();

  // Create the protection overlay channel.
  protection_channel_ =
      std::make_unique<
          flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          "classroomx/protection",
          &flutter::StandardMethodCodec::GetInstance());

  protection_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<
                 flutter::MethodResult<flutter::EncodableValue>> result) {
        const std::string& method = call.method_name();

        if (method == "isElevated") {
          result->Success(
              flutter::EncodableValue(IsProcessElevated()));
          return;
        }

        if (method == "restartAsAdmin") {
          const DWORD error_code = RestartAsAdministrator(GetHandle());

          if (error_code != ERROR_SUCCESS) {
            result->Error(
                "ELEVATION_FAILED",
                "Failed to restart as administrator.",
                flutter::EncodableValue(
                    static_cast<int>(error_code)));
            return;
          }

          result->Success(flutter::EncodableValue(true));

          // Close this instance gracefully so CX_Shutdown restores any
          // windows it already protected before the elevated copy takes over.
          PostMessageW(GetHandle(), WM_CLOSE, 0, 0);
          return;
        }

        if (method == "browseExecutable") {
          std::wstring initial_path;
          if (const auto* utf8_path =
                  std::get_if<std::string>(call.arguments())) {
            initial_path = Utf8ToWide(*utf8_path);
          }

          const std::wstring selected =
              BrowseForExecutable(GetHandle(), initial_path);

          if (selected.empty()) {
            result->Success(flutter::EncodableValue());
            return;
          }

          result->Success(
              flutter::EncodableValue(WideToUtf8(selected.c_str())));
          return;
        }

        if (method == "revealExecutable" ||
            method == "revealProcessExecutable") {
          std::wstring path;

          if (method == "revealExecutable") {
            const auto* utf8_path =
                std::get_if<std::string>(call.arguments());
            if (utf8_path == nullptr) {
              result->Error(
                  "INVALID_ARGUMENTS",
                  "Expected an executable path string.");
              return;
            }
            path = Utf8ToWide(*utf8_path);
          } else {
            int64_t process_id = 0;
            const auto* argument = call.arguments();
            if (argument == nullptr ||
                !TryGetInt64(*argument, &process_id) ||
                process_id <= 0 ||
                process_id > 0xFFFFFFFFLL) {
              result->Error(
                  "INVALID_ARGUMENTS",
                  "Expected a process id.");
              return;
            }
            path = QueryProcessImagePath(
                static_cast<DWORD>(process_id));
          }

          result->Success(flutter::EncodableValue(
              RevealInExplorer(GetHandle(), path)));
          return;
        }

        if (method == "getProcessImagePaths") {
          const auto* process_ids =
              std::get_if<flutter::EncodableList>(call.arguments());
          if (process_ids == nullptr) {
            result->Error(
                "INVALID_ARGUMENTS",
                "Expected a list of process ids.");
            return;
          }

          flutter::EncodableList paths;
          paths.reserve(process_ids->size());

          for (const auto& item : *process_ids) {
            int64_t process_id = 0;
            std::wstring path;

            if (TryGetInt64(item, &process_id) &&
                process_id > 0 &&
                process_id <= 0xFFFFFFFFLL) {
              path = QueryProcessImagePath(
                  static_cast<DWORD>(process_id));
            }

            paths.emplace_back(WideToUtf8(path.c_str()));
          }

          result->Success(flutter::EncodableValue(std::move(paths)));
          return;
        }

        if (method == "addExecutableRule" ||
            method == "removeExecutableRule") {
          const auto* utf8Path =
              std::get_if<std::string>(call.arguments());

          if (utf8Path == nullptr) {
            result->Error(
                "INVALID_ARGUMENTS",
                "Expected an executable path string.");
            return;
          }

          const std::wstring path = Utf8ToWide(*utf8Path);

          if (method == "addExecutableRule") {
            if (!native_dll_.AddExecutableRule(path)) {
              result->Error(
                  "RULE_ADD_FAILED",
                  "Executable path is empty or invalid.");
              return;
            }

            result->Success(flutter::EncodableValue(true));
            return;
          }

          native_dll_.RemoveExecutableRule(path);
          result->Success(flutter::EncodableValue(true));
          return;
        }

        if (method == "getExecutableRuleStatus") {
          const int count = native_dll_.GetExecutableRuleCount();
          flutter::EncodableList statusList;

          for (int index = 0; index < count; ++index) {
            wchar_t path[1024] = {};
            int window_count = 0;
            int process_count = 0;
            DWORD error_code = ERROR_SUCCESS;

            if (!native_dll_.GetExecutableRuleStatus(
                    index,
                    path,
                    1024,
                    &window_count,
                    &process_count,
                    &error_code)) {
              continue;
            }

            flutter::EncodableMap entry;
            entry.emplace(
                flutter::EncodableValue(std::string("path")),
                flutter::EncodableValue(WideToUtf8(path)));
            entry.emplace(
                flutter::EncodableValue(std::string("windowCount")),
                flutter::EncodableValue(static_cast<int32_t>(window_count)));
            entry.emplace(
                flutter::EncodableValue(std::string("processCount")),
                flutter::EncodableValue(static_cast<int32_t>(process_count)));
            entry.emplace(
                flutter::EncodableValue(std::string("errorCode")),
                flutter::EncodableValue(static_cast<int32_t>(error_code)));
            statusList.emplace_back(std::move(entry));
          }

          result->Success(flutter::EncodableValue(std::move(statusList)));
          return;
        }

        if (method == "applyDisplayAffinity" ||
            method == "restoreDisplayAffinity") {
          DWORD process_id = 0;
          HWND target = nullptr;

          if (!TryGetProcessAndWindow(
                  call.arguments(), &process_id, &target)) {
            result->Error(
                "INVALID_ARGUMENTS",
                "Expected [processId, windowHandle].");
            return;
          }

          if (method == "applyDisplayAffinity") {
            DWORD error_code = ERROR_SUCCESS;
            const bool applied = native_dll_.ApplyDisplayAffinity(
                process_id, target, &error_code);

            if (!applied) {
              result->Error(
                  "DISPLAY_AFFINITY_FAILED",
                  "Failed to apply WDA_EXCLUDEFROMCAPTURE through DLL injection.",
                  flutter::EncodableValue(
                      static_cast<int>(error_code)));
              return;
            }

            result->Success(flutter::EncodableValue(true));
            return;
          }

          native_dll_.RestoreDisplayAffinity(process_id, target);
          result->Success(flutter::EncodableValue(true));
          return;
        }

        HWND target = nullptr;

        if (!TryGetWindowHandle(call.arguments(), &target)) {
          result->Error(
              "INVALID_WINDOW_HANDLE",
              "Expected a valid native window handle.");
          return;
        }

        if (method == "addOverlay") {
          const bool added = native_dll_.AddOverlay(target);
          result->Success(flutter::EncodableValue(added));
          return;
        }

        if (method == "removeOverlay") {
          native_dll_.RemoveOverlay(target);
          result->Success(flutter::EncodableValue(true));
          return;
        }

        result->NotImplemented();
      });

  // Create the broadcast window management channel. This is pure window-level
  // processing: no DLL injection, no hooks and no drivers.
  broadcast_channel_ =
      std::make_unique<
          flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          "classroomx/broadcast",
          &flutter::StandardMethodCodec::GetInstance());

  broadcast_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<
                 flutter::MethodResult<flutter::EncodableValue>> result) {
        const std::string& method = call.method_name();

        if (method == "getBroadcastStatus") {
          result->Success(BuildBroadcastStatusValue(
              broadcast_manager_.GetStatus()));
          return;
        }

        if (method == "setBroadcastAuto") {
          const auto* enabled = std::get_if<bool>(call.arguments());
          if (enabled == nullptr) {
            result->Error(
                "INVALID_ARGUMENTS",
                "Expected a boolean for automatic broadcast handling.");
            return;
          }

          broadcast_manager_.SetEnabled(*enabled);
          result->Success(BuildBroadcastStatusValue(
              broadcast_manager_.GetStatus()));
          return;
        }

        if (method == "setBroadcastOptions") {
          const auto* values =
              std::get_if<flutter::EncodableMap>(call.arguments());
          if (values == nullptr) {
            result->Error(
                "INVALID_ARGUMENTS",
                "Expected a map of broadcast options.");
            return;
          }

          BroadcastOptions options = broadcast_manager_.GetStatus().options;
          std::string error_message;
          if (!ApplyBroadcastOptions(*values, &options, &error_message)) {
            result->Error("INVALID_ARGUMENTS", error_message);
            return;
          }

          broadcast_manager_.SetOptions(std::move(options));
          result->Success(BuildBroadcastStatusValue(
              broadcast_manager_.GetStatus()));
          return;
        }

        if (method == "restoreBroadcastWindows") {
          broadcast_manager_.RestoreAll();
          result->Success(BuildBroadcastStatusValue(
              broadcast_manager_.GetStatus()));
          return;
        }

        result->NotImplemented();
      });

  // Create the process management and Sandboxie channel.
  process_channel_ =
      std::make_unique<
          flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          "classroomx/process",
          &flutter::StandardMethodCodec::GetInstance());

  process_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<
                 flutter::MethodResult<flutter::EncodableValue>> result) {
        const std::string& method = call.method_name();

        if (method == "listProcesses") {
          result->Success(BuildProcessListValue());
          return;
        }

        if (method == "terminateProcess") {
          int64_t raw_process_id = 0;
          const auto* argument = call.arguments();
          if (argument == nullptr ||
              !TryGetInt64(*argument, &raw_process_id) ||
              raw_process_id <= 0 ||
              raw_process_id > 0xFFFFFFFFLL) {
            result->Error(
                "INVALID_ARGUMENTS",
                "Expected a process id.");
            return;
          }

          std::wstring protected_name;
          const DWORD error = TerminateProcessById(
              static_cast<DWORD>(raw_process_id), &protected_name);
          if (error == ERROR_SUCCESS) {
            result->Success(flutter::EncodableValue(true));
            return;
          }

          if (error == ERROR_ACCESS_DENIED && !protected_name.empty()) {
            result->Error(
                "PROTECTED_PROCESS",
                "Critical system processes cannot be terminated.",
                flutter::EncodableValue(
                    WideToUtf8(protected_name.c_str())));
            return;
          }

          result->Error(
              "TERMINATE_FAILED",
              "Failed to terminate the process.",
              flutter::EncodableValue(static_cast<int>(error)));
          return;
        }

        if (method == "isProcessAlive") {
          int64_t raw_process_id = 0;
          const auto* argument = call.arguments();
          if (argument == nullptr ||
              !TryGetInt64(*argument, &raw_process_id) ||
              raw_process_id <= 0 ||
              raw_process_id > 0xFFFFFFFFLL) {
            result->Error(
                "INVALID_ARGUMENTS",
                "Expected a process id.");
            return;
          }

          result->Success(flutter::EncodableValue(IsProcessAlive(
              static_cast<DWORD>(raw_process_id))));
          return;
        }

        if (method == "detectSandboxie") {
          result->Success(BuildSandboxieInfoValue());
          return;
        }

        if (method == "runAsAdmin") {
          const auto* values =
              std::get_if<flutter::EncodableMap>(call.arguments());
          if (values == nullptr) {
            result->Error(
                "INVALID_ARGUMENTS",
                "Expected a map with path and arguments.");
            return;
          }

          std::wstring file;
          std::wstring parameters;
          for (const auto& entry : *values) {
            const auto* key = std::get_if<std::string>(&entry.first);
            const auto* value = std::get_if<std::string>(&entry.second);
            if (key == nullptr || value == nullptr) {
              continue;
            }
            if (*key == "path") {
              file = Utf8ToWide(*value);
            } else if (*key == "arguments") {
              parameters = Utf8ToWide(*value);
            }
          }

          if (file.empty()) {
            result->Error(
                "INVALID_ARGUMENTS",
                "Expected an executable path.");
            return;
          }

          DWORD process_id = 0;
          const DWORD error = RunAsAdministrator(
              GetHandle(), file, parameters, &process_id);
          if (error != ERROR_SUCCESS) {
            result->Error(
                "ELEVATION_FAILED",
                "Failed to start the elevated process.",
                flutter::EncodableValue(static_cast<int>(error)));
            return;
          }

          result->Success(
              flutter::EncodableValue(static_cast<int64_t>(process_id)));
          return;
        }

        result->NotImplemented();
      });

  // Keep overlays aligned with their target windows.
  SetTimer(
      GetHandle(),
      kOverlayTimerId,
      kOverlayRefreshIntervalMs,
      nullptr);

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  flutter_controller_->ForceRedraw();

  return true;
}

bool FlutterWindow::RegisterHotkeys() {
  // Do not register the same hotkeys twice.
  if (registered_hotkey_ids_.size() == 3) {
    return true;
  }

  // Roll back any partially registered state.
  UnregisterHotkeys();

  struct HotkeyDefinition {
    int id;
    UINT key;
  };

  const HotkeyDefinition hotkeys[] = {
      {kHotkeyIncrease, VK_UP},
      {kHotkeyDecrease, VK_DOWN},
      {kHotkeyResetOpacity, '0'},
  };

  for (const auto& hotkey : hotkeys) {
    if (!RegisterHotKey(
            GetHandle(), hotkey.id, kHotkeyModifiers, hotkey.key)) {
      last_hotkey_error_ = GetLastError();
      UnregisterHotkeys();
      return false;
    }

    registered_hotkey_ids_.push_back(hotkey.id);
  }

  last_hotkey_error_ = ERROR_SUCCESS;
  return true;
}

void FlutterWindow::UnregisterHotkeys() {
  for (const int id : registered_hotkey_ids_) {
    UnregisterHotKey(GetHandle(), id);
  }

  registered_hotkey_ids_.clear();
}

void FlutterWindow::DispatchHotkey(int hotkey_id) {
  if (!hotkey_channel_) {
    return;
  }

  const char* action = nullptr;

  switch (hotkey_id) {
    case kHotkeyIncrease:
      action = "increase";
      break;
    case kHotkeyDecrease:
      action = "decrease";
      break;
    case kHotkeyResetOpacity:
      action = "resetOpacity";
      break;
    default:
      return;
  }

  HWND foreground = GetForegroundWindow();
  if (foreground == nullptr) {
    return;
  }

  flutter::EncodableList arguments;
  arguments.emplace_back(action);
  arguments.emplace_back(
      static_cast<int64_t>(reinterpret_cast<intptr_t>(foreground)));

  hotkey_channel_->InvokeMethod(
      "onHotkey",
      std::make_unique<flutter::EncodableValue>(arguments));
}

void FlutterWindow::OnDestroy() {
  // Stop the overlay timer before destroying overlay windows.
  KillTimer(GetHandle(), kOverlayTimerId);
  // Restore every window touched by the broadcast manager and turn it off.
  broadcast_manager_.Shutdown();
  broadcast_channel_.reset();
  process_channel_.reset();
  // CX_Shutdown restores display affinity for every protected window before
  // the native module is unloaded.
  native_dll_.Unload();
  protection_channel_.reset();

  // Unregister all global hotkeys before destroying the main window.
  UnregisterHotkeys();
  hotkey_channel_.reset();

  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT FlutterWindow::MessageHandler(
    HWND hwnd,
    UINT const message,
    WPARAM const wparam,
    LPARAM const lparam) noexcept {

  if (message == WM_HOTKEY) {
    DispatchHotkey(static_cast<int>(wparam));
    return 0;
  }

  if (message == WM_TIMER &&
      wparam == kOverlayTimerId) {
    native_dll_.UpdateOverlays();
    broadcast_manager_.Tick();
    return 0;
  }

  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(
            hwnd, message, wparam, lparam);

    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      if (flutter_controller_) {
        flutter_controller_->engine()->ReloadSystemFonts();
      }
      break;
  }

  return Win32Window::MessageHandler(
      hwnd, message, wparam, lparam);
}
