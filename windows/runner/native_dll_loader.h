#pragma once

#ifdef CLASSROOMX_USE_EMBEDDED_NATIVE_DLL

#include <Windows.h>
#include <cstdint>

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

  bool IsLoaded() const;

 private:
  using InitializeFn = BOOL(WINAPI*)();
  using ShutdownFn = void(WINAPI*)();
  using AddOverlayFn = BOOL(WINAPI*)(std::uintptr_t);
  using RemoveOverlayFn = void(WINAPI*)(std::uintptr_t);
  using UpdateOverlaysFn = void(WINAPI*)();

  HMODULE module_ = nullptr;
  InitializeFn initialize_ = nullptr;
  ShutdownFn shutdown_ = nullptr;
  AddOverlayFn add_overlay_ = nullptr;
  RemoveOverlayFn remove_overlay_ = nullptr;
  UpdateOverlaysFn update_overlays_ = nullptr;
  wchar_t extracted_path_[MAX_PATH] = {};
};

#endif
