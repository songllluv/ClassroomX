#include "native_api.h"

#include "display_affinity.h"
#include "overlay_manager.h"
#include "process_monitor.h"

#include <cstring>
#include <cwchar>

namespace {
OverlayManager g_overlay_manager;
DisplayAffinityManager g_display_affinity_manager;
ProcessMonitor g_process_monitor(
    &g_overlay_manager,
    &g_display_affinity_manager);
}

BOOL WINAPI CX_Initialize() {
    return TRUE;
}

void WINAPI CX_Shutdown() {
    // Remove rule-driven protections first, then restore anything still left.
    g_process_monitor.Clear();
    g_display_affinity_manager.RestoreAll();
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
    g_process_monitor.Update();
    g_overlay_manager.UpdateAll();
}

BOOL WINAPI CX_ApplyDisplayAffinity(
    DWORD processId,
    std::uintptr_t window,
    DWORD* errorCode
) {
    HWND target = reinterpret_cast<HWND>(window);
    return g_display_affinity_manager.Apply(processId, target, errorCode)
        ? TRUE
        : FALSE;
}

void WINAPI CX_RestoreDisplayAffinity(
    DWORD processId,
    std::uintptr_t window
) {
    HWND target = reinterpret_cast<HWND>(window);
    g_display_affinity_manager.Restore(processId, target);
}

BOOL WINAPI CX_AddExecutableRule(const wchar_t* path) {
    if (path == nullptr || path[0] == L'\0') {
        return FALSE;
    }

    return g_process_monitor.AddRule(path) ? TRUE : FALSE;
}

void WINAPI CX_RemoveExecutableRule(const wchar_t* path) {
    if (path == nullptr) {
        return;
    }

    g_process_monitor.RemoveRule(path);
}

int WINAPI CX_GetExecutableRuleCount() {
    return static_cast<int>(g_process_monitor.GetStatus().size());
}

BOOL WINAPI CX_GetExecutableRuleStatus(
    int index,
    LPWSTR pathBuffer,
    int pathBufferChars,
    int* windowCount,
    int* processCount,
    DWORD* errorCode
) {
    const std::vector<ExecutableRuleStatus> status =
        g_process_monitor.GetStatus();

    if (index < 0 || static_cast<std::size_t>(index) >= status.size()) {
        return FALSE;
    }

    const ExecutableRuleStatus& entry =
        status[static_cast<std::size_t>(index)];

    if (pathBuffer != nullptr && pathBufferChars > 0) {
        if (entry.path.size() + 1 >
            static_cast<std::size_t>(pathBufferChars)) {
            return FALSE;
        }

        std::wmemcpy(pathBuffer, entry.path.c_str(), entry.path.size() + 1);

        if (pathBufferChars > static_cast<int>(entry.path.size() + 1)) {
            std::wmemset(
                pathBuffer + entry.path.size() + 1,
                L'\0',
                static_cast<std::size_t>(pathBufferChars) -
                    entry.path.size() - 1);
        }
    } else if (!entry.path.empty()) {
        return FALSE;
    }

    if (windowCount != nullptr) {
        *windowCount = entry.windowCount;
    }

    if (processCount != nullptr) {
        *processCount = entry.processCount;
    }

    if (errorCode != nullptr) {
        *errorCode = entry.errorCode;
    }

    return TRUE;
}
