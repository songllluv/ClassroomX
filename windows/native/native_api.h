#pragma once

#include <Windows.h>
#include <cstdint>

#ifdef CLASSROOMX_NATIVE_EXPORTS
#define CLASSROOMX_NATIVE_API extern "C" __declspec(dllexport)
#else
#define CLASSROOMX_NATIVE_API extern "C" __declspec(dllimport)
#endif

CLASSROOMX_NATIVE_API BOOL WINAPI CX_Initialize();
CLASSROOMX_NATIVE_API void WINAPI CX_Shutdown();
CLASSROOMX_NATIVE_API BOOL WINAPI CX_AddOverlay(std::uintptr_t window);
CLASSROOMX_NATIVE_API void WINAPI CX_RemoveOverlay(std::uintptr_t window);
CLASSROOMX_NATIVE_API void WINAPI CX_UpdateOverlays();

// Applies WDA_EXCLUDEFROMCAPTURE to a window in another process by injecting
// this DLL into the target process. On failure, errorCode receives the Win32
// error. Each successful call adds one reference to the window.
CLASSROOMX_NATIVE_API BOOL WINAPI CX_ApplyDisplayAffinity(
    DWORD processId,
    std::uintptr_t window,
    DWORD* errorCode);

// Releases one reference and restores WDA_NONE when the last reference for a
// window is gone. The injected DLL is unloaded once the process has no more
// protected windows.
CLASSROOMX_NATIVE_API void WINAPI CX_RestoreDisplayAffinity(
    DWORD processId,
    std::uintptr_t window);

// Entry point executed by the remote thread inside the target process.
CLASSROOMX_NATIVE_API DWORD WINAPI CX_DisplayAffinityThreadProc(
    LPVOID parameter);

// Registers / unregisters an executable path rule. Matching windows of a
// running process receive a border and WDA_EXCLUDEFROMCAPTURE automatically.
CLASSROOMX_NATIVE_API BOOL WINAPI CX_AddExecutableRule(const wchar_t* path);
CLASSROOMX_NATIVE_API void WINAPI CX_RemoveExecutableRule(
    const wchar_t* path);

// Snapshot access for executable rule status (used by the UI).
CLASSROOMX_NATIVE_API int WINAPI CX_GetExecutableRuleCount();
CLASSROOMX_NATIVE_API BOOL WINAPI CX_GetExecutableRuleStatus(
    int index,
    LPWSTR pathBuffer,
    int pathBufferChars,
    int* windowCount,
    int* processCount,
    DWORD* errorCode);
