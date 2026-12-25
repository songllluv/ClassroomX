#pragma once

#ifdef CLASSROOMX_USE_EMBEDDED_NATIVE_DLL

#include <Windows.h>
#include <cstdint>
#include <string>

class NativeDllLoader {
 public:
  NativeDllLoader() = default;
  ~NativeDllLoader();

  NativeDllLoader(const NativeDllLoader&) = delete;
  NativeDllLoader& operator=(const NativeDllLoader&) = delete;

  bool Load();
  void Unload();

  bool AddOverlay(HWND target) const;
  void RemoveOverlay(HWND target) const;
  void UpdateOverlays() const;

  // Applies WDA_EXCLUDEFROMCAPTURE to a window in another process via DLL
  // injection.
  bool ApplyDisplayAffinity(
      DWORD processId, HWND target, DWORD* errorCode) const;
  void RestoreDisplayAffinity(DWORD processId, HWND target) const;

  bool AddExecutableRule(const std::wstring& path) const;
  void RemoveExecutableRule(const std::wstring& path) const;
  int GetExecutableRuleCount() const;
  bool GetExecutableRuleStatus(
      int index,
      wchar_t* pathBuffer,
      int pathBufferChars,
      int* windowCount,
      int* processCount,
      DWORD* errorCode) const;

  bool IsLoaded() const;

 private:
  using InitializeFn = BOOL(WINAPI*)();
  using ShutdownFn = void(WINAPI*)();
  using AddOverlayFn = BOOL(WINAPI*)(std::uintptr_t);
  using RemoveOverlayFn = void(WINAPI*)(std::uintptr_t);
  using UpdateOverlaysFn = void(WINAPI*)();
  using ApplyDisplayAffinityFn = BOOL(WINAPI*)(DWORD, std::uintptr_t, DWORD*);
  using RestoreDisplayAffinityFn = void(WINAPI*)(DWORD, std::uintptr_t);
  using AddExecutableRuleFn = BOOL(WINAPI*)(const wchar_t*);
  using RemoveExecutableRuleFn = void(WINAPI*)(const wchar_t*);
  using GetExecutableRuleCountFn = int(WINAPI*)();
  using GetExecutableRuleStatusFn = BOOL(WINAPI*)(
      int, LPWSTR, int, int*, int*, DWORD*);

  HMODULE module_ = nullptr;
  InitializeFn initialize_ = nullptr;
  ShutdownFn shutdown_ = nullptr;
  AddOverlayFn add_overlay_ = nullptr;
  RemoveOverlayFn remove_overlay_ = nullptr;
  UpdateOverlaysFn update_overlays_ = nullptr;
  ApplyDisplayAffinityFn apply_display_affinity_ = nullptr;
  RestoreDisplayAffinityFn restore_display_affinity_ = nullptr;
  AddExecutableRuleFn add_executable_rule_ = nullptr;
  RemoveExecutableRuleFn remove_executable_rule_ = nullptr;
  GetExecutableRuleCountFn get_executable_rule_count_ = nullptr;
  GetExecutableRuleStatusFn get_executable_rule_status_ = nullptr;
  wchar_t extracted_path_[MAX_PATH] = {};
};

#endif
