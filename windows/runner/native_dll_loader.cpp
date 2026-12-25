#include "native_dll_loader.h"

#ifdef CLASSROOMX_USE_EMBEDDED_NATIVE_DLL

#include <Windows.h>
#include <cstdint>
#include <stdio.h>
#include <string>

namespace {
constexpr int kNativeDllResourceId = 102;

bool WriteResourceToFile(const wchar_t* path) {
  HMODULE executable = GetModuleHandleW(nullptr);
  HRSRC resource = FindResourceW(
      executable,
      MAKEINTRESOURCEW(kNativeDllResourceId),
      RT_RCDATA);

  if (resource == nullptr) {
    return false;
  }

  HGLOBAL loaded = LoadResource(executable, resource);
  if (loaded == nullptr) {
    return false;
  }

  const DWORD size = SizeofResource(executable, resource);
  const void* data = LockResource(loaded);
  if (size == 0 || data == nullptr) {
    return false;
  }

  HANDLE file = CreateFileW(
      path,
      GENERIC_WRITE,
      0,
      nullptr,
      CREATE_ALWAYS,
      FILE_ATTRIBUTE_TEMPORARY,
      nullptr);

  if (file == INVALID_HANDLE_VALUE) {
    return false;
  }

  DWORD written = 0;
  const BOOL success = WriteFile(file, data, size, &written, nullptr);
  CloseHandle(file);
  return success && written == size;
}
}  // namespace

NativeDllLoader::~NativeDllLoader() {
  Unload();
}

bool NativeDllLoader::Load() {
  if (module_ != nullptr) {
    return true;
  }

  wchar_t temp_path[MAX_PATH] = {};
  const DWORD length = GetTempPathW(MAX_PATH, temp_path);
  if (length == 0 || length >= MAX_PATH) {
    return false;
  }

  wchar_t directory[MAX_PATH] = {};
  if (swprintf_s(
          directory,
          MAX_PATH,
          L"%sClassroomX\\%lu",
          temp_path,
          GetCurrentProcessId()) < 0) {
    return false;
  }

  const std::wstring root_directory =
      std::wstring(temp_path) + L"ClassroomX";
  if (!CreateDirectoryW(root_directory.c_str(), nullptr) &&
      GetLastError() != ERROR_ALREADY_EXISTS) {
    return false;
  }

  if (!CreateDirectoryW(directory, nullptr) &&
      GetLastError() != ERROR_ALREADY_EXISTS) {
    return false;
  }

  if (swprintf_s(
          extracted_path_,
          MAX_PATH,
          L"%s\\ClassroomX.Native.dll",
          directory) < 0) {
    return false;
  }

  if (!WriteResourceToFile(extracted_path_)) {
    DeleteFileW(extracted_path_);
    extracted_path_[0] = L'\0';
    return false;
  }

  module_ = LoadLibraryW(extracted_path_);
  if (module_ == nullptr) {
    DeleteFileW(extracted_path_);
    extracted_path_[0] = L'\0';
    return false;
  }

  initialize_ = reinterpret_cast<InitializeFn>(
      GetProcAddress(module_, "CX_Initialize"));
  shutdown_ = reinterpret_cast<ShutdownFn>(
      GetProcAddress(module_, "CX_Shutdown"));
  add_overlay_ = reinterpret_cast<AddOverlayFn>(
      GetProcAddress(module_, "CX_AddOverlay"));
  remove_overlay_ = reinterpret_cast<RemoveOverlayFn>(
      GetProcAddress(module_, "CX_RemoveOverlay"));
  update_overlays_ = reinterpret_cast<UpdateOverlaysFn>(
      GetProcAddress(module_, "CX_UpdateOverlays"));
  apply_display_affinity_ = reinterpret_cast<ApplyDisplayAffinityFn>(
      GetProcAddress(module_, "CX_ApplyDisplayAffinity"));
  restore_display_affinity_ =
      reinterpret_cast<RestoreDisplayAffinityFn>(
          GetProcAddress(module_, "CX_RestoreDisplayAffinity"));
  add_executable_rule_ = reinterpret_cast<AddExecutableRuleFn>(
      GetProcAddress(module_, "CX_AddExecutableRule"));
  remove_executable_rule_ = reinterpret_cast<RemoveExecutableRuleFn>(
      GetProcAddress(module_, "CX_RemoveExecutableRule"));
  get_executable_rule_count_ =
      reinterpret_cast<GetExecutableRuleCountFn>(
          GetProcAddress(module_, "CX_GetExecutableRuleCount"));
  get_executable_rule_status_ =
      reinterpret_cast<GetExecutableRuleStatusFn>(
          GetProcAddress(module_, "CX_GetExecutableRuleStatus"));

  if (initialize_ == nullptr || shutdown_ == nullptr ||
      add_overlay_ == nullptr || remove_overlay_ == nullptr ||
      update_overlays_ == nullptr ||
      apply_display_affinity_ == nullptr ||
      restore_display_affinity_ == nullptr ||
      add_executable_rule_ == nullptr ||
      remove_executable_rule_ == nullptr ||
      get_executable_rule_count_ == nullptr ||
      get_executable_rule_status_ == nullptr ||
      !initialize_()) {
    Unload();
    return false;
  }

  return true;
}

void NativeDllLoader::Unload() {
  if (module_ != nullptr) {
    if (shutdown_ != nullptr) {
      shutdown_();
    }
    FreeLibrary(module_);
    module_ = nullptr;
  }

  initialize_ = nullptr;
  shutdown_ = nullptr;
  add_overlay_ = nullptr;
  remove_overlay_ = nullptr;
  update_overlays_ = nullptr;
  apply_display_affinity_ = nullptr;
  restore_display_affinity_ = nullptr;
  add_executable_rule_ = nullptr;
  remove_executable_rule_ = nullptr;
  get_executable_rule_count_ = nullptr;
  get_executable_rule_status_ = nullptr;

  if (extracted_path_[0] != L'\0') {
    DeleteFileW(extracted_path_);
    extracted_path_[0] = L'\0';
  }
}

bool NativeDllLoader::AddOverlay(HWND target) const {
  return add_overlay_ != nullptr &&
      add_overlay_(reinterpret_cast<std::uintptr_t>(target)) != FALSE;
}

void NativeDllLoader::RemoveOverlay(HWND target) const {
  if (remove_overlay_ != nullptr) {
    remove_overlay_(reinterpret_cast<std::uintptr_t>(target));
  }
}

void NativeDllLoader::UpdateOverlays() const {
  if (update_overlays_ != nullptr) {
    update_overlays_();
  }
}

bool NativeDllLoader::ApplyDisplayAffinity(
    DWORD processId, HWND target, DWORD* errorCode) const {
  if (apply_display_affinity_ == nullptr) {
    if (errorCode != nullptr) {
      *errorCode = ERROR_CALL_NOT_IMPLEMENTED;
    }
    return false;
  }

  return apply_display_affinity_(
      processId,
      reinterpret_cast<std::uintptr_t>(target),
      errorCode) != FALSE;
}

void NativeDllLoader::RestoreDisplayAffinity(
    DWORD processId, HWND target) const {
  if (restore_display_affinity_ != nullptr) {
    restore_display_affinity_(
        processId, reinterpret_cast<std::uintptr_t>(target));
  }
}

bool NativeDllLoader::AddExecutableRule(
    const std::wstring& path) const {
  return add_executable_rule_ != nullptr &&
      add_executable_rule_(path.c_str()) != FALSE;
}

void NativeDllLoader::RemoveExecutableRule(
    const std::wstring& path) const {
  if (remove_executable_rule_ != nullptr) {
    remove_executable_rule_(path.c_str());
  }
}

int NativeDllLoader::GetExecutableRuleCount() const {
  return get_executable_rule_count_ != nullptr
      ? get_executable_rule_count_()
      : 0;
}

bool NativeDllLoader::GetExecutableRuleStatus(
    int index,
    wchar_t* pathBuffer,
    int pathBufferChars,
    int* windowCount,
    int* processCount,
    DWORD* errorCode) const {
  if (get_executable_rule_status_ == nullptr) {
    return false;
  }

  return get_executable_rule_status_(
      index,
      pathBuffer,
      pathBufferChars,
      windowCount,
      processCount,
      errorCode) != FALSE;
}

bool NativeDllLoader::IsLoaded() const {
  return module_ != nullptr;
}

#endif
