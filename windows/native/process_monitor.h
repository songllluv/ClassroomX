#pragma once

#include <Windows.h>
#include <cstdint>
#include <string>
#include <unordered_map>
#include <vector>

class OverlayManager;
class DisplayAffinityManager;

struct ExecutableRuleStatus {
    std::wstring path;
    int windowCount = 0;
    int processCount = 0;
    DWORD errorCode = ERROR_SUCCESS;
};

// Monitors running processes against registered executable rules and
// automatically protects matching top-level windows. All methods run on the
// UI thread, driven by the runner's existing overlay timer, so overlay windows
// are always created on a thread with a message loop.
class ProcessMonitor {
public:
    ProcessMonitor(OverlayManager* overlay, DisplayAffinityManager* affinity);
    ~ProcessMonitor();

    ProcessMonitor(const ProcessMonitor&) = delete;
    ProcessMonitor& operator=(const ProcessMonitor&) = delete;

    bool AddRule(const std::wstring& path);
    void RemoveRule(const std::wstring& path);
    void Clear();
    void Update();
    std::vector<ExecutableRuleStatus> GetStatus() const;

private:
    struct WindowKey {
        DWORD processId = 0;
        HWND window = nullptr;

        bool operator==(const WindowKey& other) const {
            return processId == other.processId && window == other.window;
        }
    };

    struct WindowKeyHash {
        std::size_t operator()(const WindowKey& key) const {
            const std::size_t windowHash = std::hash<std::uintptr_t>{}(
                reinterpret_cast<std::uintptr_t>(key.window));
            const std::size_t processHash =
                std::hash<DWORD>{}(key.processId);
            return windowHash ^
                (processHash + 0x9e3779b9u +
                    (windowHash << 6) + (windowHash >> 2));
        }
    };

    struct Rule {
        // Normalized executable path used for matching.
        std::wstring key;
        // Path as registered (trimmed, backslash-separated) for display and
        // persistence.
        std::wstring path;
    };

    struct TrackedWindow {
        std::wstring ruleKey;
        bool overlayAdded = false;
        bool affinityApplied = false;
        DWORD lastError = ERROR_SUCCESS;
        ULONGLONG lastAttemptTick = 0;
    };

    static std::wstring CleanPath(const std::wstring& path);
    static std::wstring NormalizePath(const std::wstring& path);
    static std::wstring GetRulesFilePath();
    static bool AddRuleInternal(
        std::vector<Rule>& rules,
        const std::wstring& path);

    void LoadRules();
    bool SaveRules() const;
    void Tick();
    void ProtectWindow(const WindowKey& key, const std::wstring& ruleKey);
    void ReleaseTracked(const WindowKey& key, TrackedWindow& tracked);
    void RebuildStatus();
    const Rule* FindRule(const std::wstring& key) const;

    OverlayManager* overlay_ = nullptr;
    DisplayAffinityManager* affinity_ = nullptr;
    ULONGLONG lastTick_ = 0;
    std::vector<Rule> rules_;
    std::vector<ExecutableRuleStatus> status_;
    std::unordered_map<WindowKey, TrackedWindow, WindowKeyHash> tracked_;
};
