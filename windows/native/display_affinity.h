#pragma once

#include <Windows.h>
#include <cstdint>
#include <unordered_map>
#include <vector>

// Data block shared with the injected DLL's remote thread.
struct DisplayAffinityRequest {
    std::uintptr_t window;
    std::uint32_t affinity;
    std::uint32_t reserved;
    std::int32_t result;
    std::uint32_t lastError;
};

// Host-side manager that tracks which windows have display affinity applied
// through DLL injection into target processes.
class DisplayAffinityManager {
public:
    DisplayAffinityManager() = default;
    ~DisplayAffinityManager();

    DisplayAffinityManager(const DisplayAffinityManager&) = delete;
    DisplayAffinityManager& operator=(const DisplayAffinityManager&) = delete;

    // Inject the native DLL if necessary and apply WDA_EXCLUDEFROMCAPTURE to
    // the window. Each successful call must be balanced by Restore.
    // Returns false and fills errorCode on failure.
    bool Apply(DWORD processId, HWND target, DWORD* errorCode);

    // Re-applies WDA_EXCLUDEFROMCAPTURE to a tracked window without changing
    // its reference count. Falls back to Apply when the window is not tracked.
    bool Reapply(DWORD processId, HWND target, DWORD* errorCode);

    // Release one reference for the window. When the last reference is gone,
    // restore WDA_NONE and release the injected DLL if no other protected
    // windows remain in the process.
    void Restore(DWORD processId, HWND target);

    // Restore every tracked window. Called when the host module shuts down.
    void RestoreAll();

private:
    struct WindowBinding {
        HWND window = nullptr;
        // Number of active owners keeping display affinity applied.
        int references = 1;
    };

    struct Entry {
        std::vector<WindowBinding> windows;
        std::uintptr_t moduleBase = 0;
        bool loadedByUs = false;
    };

    std::unordered_map<DWORD, Entry> entries_;
};
