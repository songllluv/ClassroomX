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
