#include "native_api.h"

#include "overlay_manager.h"

namespace {
OverlayManager g_overlay_manager;
}

BOOL WINAPI CX_Initialize() {
    return TRUE;
}

void WINAPI CX_Shutdown() {
    g_overlay_manager.Clear();
}

BOOL WINAPI CX_AddOverlay(std::uintptr_t window) {
    HWND target = reinterpret_cast<HWND>(window);
    return g_overlay_manager.Add(target) ? TRUE : FALSE;
}

void WINAPI CX_RemoveOverlay(std::uintptr_t window) {
    HWND target = reinterpret_cast<HWND>(window);
    g_overlay_manager.Remove(target);
}

void WINAPI CX_UpdateOverlays() {
    g_overlay_manager.UpdateAll();
}
