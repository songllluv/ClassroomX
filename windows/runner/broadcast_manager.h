#pragma once

#include <Windows.h>

#include <cstdint>
#include <string>
#include <unordered_map>
#include <vector>

// Window-level "broadcast assistant" modeled after the safe subset of
// JiYuTrainer. It never injects code, installs drivers, hooks APIs, sends
// network packets, cracks passwords or terminates processes. It only backs up
// and adjusts top-level windows that belong to configured target processes:
//
//   * broadcast-looking windows (title contains a broadcast keyword) and
//     non-black windows covering the primary screen are made resizable
//     windowed windows (optional topmost) and kept that way;
//   * "BlackScreen Window" windows (calm/screen-off overlay) can be hidden;
//   * everything is restored when automatic mode is turned off, when windows
//     are no longer eligible, or when the application exits.
//
// All methods must be called on the UI thread. Tick() is driven by the
// runner's existing WM_TIMER and throttles itself internally.
struct BroadcastOptions {
    bool hideBlackScreen = true;
    bool keepTopmost = false;
    int widthPercent = 72;
    int heightPercent = 78;
    std::vector<std::wstring> targetProcesses;

    BroadcastOptions();
};

enum class BroadcastWindowKind {
    kBroadcast,
    kFullscreen,
    kBlackScreen,
};

enum class BroadcastWindowAction {
    kWindowed,
    kHidden,
};

struct BroadcastWindowStatus {
    std::uintptr_t handle = 0;
    DWORD processId = 0;
    std::wstring processName;
    std::wstring title;
    BroadcastWindowKind kind = BroadcastWindowKind::kBroadcast;
    BroadcastWindowAction action = BroadcastWindowAction::kWindowed;
    bool managed = false;
    DWORD errorCode = ERROR_SUCCESS;
};

struct BroadcastStatus {
    bool enabled = false;
    BroadcastOptions options;
    int windowCount = 0;
    int windowedCount = 0;
    int hiddenCount = 0;
    DWORD lastErrorCode = ERROR_SUCCESS;
    std::vector<BroadcastWindowStatus> windows;
};

class BroadcastManager {
 public:
    static constexpr int kMinPercent = 30;
    static constexpr int kMaxPercent = 100;
    static constexpr int kDefaultWidthPercent = 72;
    static constexpr int kDefaultHeightPercent = 78;

    BroadcastManager() = default;
    ~BroadcastManager();

    BroadcastManager(const BroadcastManager&) = delete;
    BroadcastManager& operator=(const BroadcastManager&) = delete;

    // Enables or disables automatic processing. Enabling only arms the
    // manager (the caller's timer drives Tick()); disabling restores every
    // managed window immediately. Automatic mode always starts disabled.
    void SetEnabled(bool enabled);

    // Replaces the options, sanitizing percentages and the process list.
    // When automatic mode is active the new options are applied immediately.
    void SetOptions(BroadcastOptions options);

    // Restores every managed window (including hidden black-screen windows)
    // and turns automatic mode off.
    void RestoreAll();

    // Called while the runner window is being destroyed. Restores every
    // managed window without scheduling further work.
    void Shutdown();

    // Called from the runner's WM_TIMER (about every 100 ms). Throttled to
    // roughly 400 ms between actual window scans.
    void Tick();

    BroadcastStatus GetStatus() const;

 private:
    enum class ManagedReason {
        kBroadcast,
        kFullscreen,
        kBlackScreen,
    };

    struct Backup {
        LONG_PTR style = 0;
        LONG_PTR exStyle = 0;
        RECT rect{};
        bool visible = false;
    };

    struct ManagedWindow {
        DWORD processId = 0;
        std::wstring processName;
        std::wstring title;
        ManagedReason reason = ManagedReason::kBroadcast;
        Backup backup;
        bool hidden = false;
        bool modified = false;
        DWORD errorCode = ERROR_SUCCESS;
        std::uint64_t layoutVersion = 0;
    };

    struct Candidate {
        HWND window = nullptr;
        std::wstring title;
        ManagedReason reason = ManagedReason::kBroadcast;
    };

    struct EnumContext {
        BroadcastManager* self = nullptr;
        std::vector<Candidate>* candidates = nullptr;
    };

    BroadcastOptions options_;
    bool enabled_ = false;
    std::uint64_t layoutVersion_ = 1;
    ULONGLONG lastTickTick_ = 0;
    DWORD lastErrorCode_ = ERROR_SUCCESS;
    std::unordered_map<std::uintptr_t, ManagedWindow> managed_;
    std::vector<BroadcastWindowStatus> failures_;

    static BOOL CALLBACK EnumCandidateProc(HWND window, LPARAM lParam);

    void Process();
    DWORD ApplyManaged(HWND window, ManagedWindow& entry);
    void RestoreWindow(std::uintptr_t raw, ManagedWindow& entry,
                       bool showHidden);
    void RestoreAllInternal(bool showHidden);
    bool IsTargetProcessName(const std::wstring& processName) const;
    bool IsHung(HWND window) const;
};
