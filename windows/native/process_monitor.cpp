#include "process_monitor.h"

#include "display_affinity.h"
#include "overlay_manager.h"

#include <algorithm>
#include <cwctype>
#include <iterator>
#include <unordered_set>

#ifndef WDA_EXCLUDEFROMCAPTURE
#define WDA_EXCLUDEFROMCAPTURE 0x00000011
#endif

namespace {

constexpr ULONGLONG kPollIntervalMs = 500;
constexpr ULONGLONG kRetryIntervalMs = 2000;

struct WindowCandidate {
    DWORD processId = 0;
    HWND window = nullptr;
};

// Only visible top-level windows with a title are considered. This avoids
// drawing borders on hidden helper windows or splash windows without titles.
BOOL CALLBACK EnumCandidateWindows(HWND window, LPARAM lParam) {
    auto* candidates =
        reinterpret_cast<std::vector<WindowCandidate>*>(lParam);

    if (!IsWindowVisible(window)) {
        return TRUE;
    }

    if (GetWindowTextLengthW(window) <= 0) {
        return TRUE;
    }

    DWORD processId = 0;
    GetWindowThreadProcessId(window, &processId);

    if (processId == 0 || processId == GetCurrentProcessId()) {
        return TRUE;
    }

    candidates->push_back({processId, window});
    return TRUE;
}

std::wstring QueryProcessImagePath(DWORD processId) {
    HANDLE process = OpenProcess(
        PROCESS_QUERY_LIMITED_INFORMATION,
        FALSE,
        processId);

    if (process == nullptr) {
        return {};
    }

    std::wstring buffer(32768, L'\0');
    DWORD size = static_cast<DWORD>(buffer.size());
    const BOOL success = QueryFullProcessImageNameW(
        process,
        0,
        buffer.data(),
        &size);

    CloseHandle(process);

    if (!success || size == 0) {
        return {};
    }

    buffer.resize(size);
    return buffer;
}

}  // namespace

ProcessMonitor::ProcessMonitor(
    OverlayManager* overlay,
    DisplayAffinityManager* affinity
)
    : overlay_(overlay), affinity_(affinity) {
    LoadRules();
}

ProcessMonitor::~ProcessMonitor() {
    Clear();
}

std::wstring ProcessMonitor::CleanPath(const std::wstring& path) {
    std::size_t start = 0;
    while (start < path.size() && std::iswspace(path[start])) {
        ++start;
    }

    std::size_t end = path.size();
    while (end > start && std::iswspace(path[end - 1])) {
        --end;
    }

    std::wstring cleaned;
    cleaned.reserve(end - start);

    for (std::size_t i = start; i < end; ++i) {
        wchar_t ch = path[i];
        if (ch == L'/') {
            ch = L'\\';
        }
        cleaned.push_back(ch);
    }

    return cleaned;
}

std::wstring ProcessMonitor::NormalizePath(const std::wstring& path) {
    std::wstring normalized = CleanPath(path);

    for (wchar_t& ch : normalized) {
        ch = static_cast<wchar_t>(std::towlower(ch));
    }

    return normalized;
}

std::wstring ProcessMonitor::GetRulesFilePath() {
    // The override exists so tests can isolate their rule store.
    wchar_t overridePath[32768] = {};
    DWORD length = GetEnvironmentVariableW(
        L"CLASSROOMX_RULES_FILE",
        overridePath,
        static_cast<DWORD>(std::size(overridePath)));

    if (length > 0 &&
        length < static_cast<DWORD>(std::size(overridePath))) {
        return std::wstring(overridePath, length);
    }

    wchar_t basePath[32768] = {};
    length = GetEnvironmentVariableW(
        L"LOCALAPPDATA",
        basePath,
        static_cast<DWORD>(std::size(basePath)));

    if (length == 0 ||
        length >= static_cast<DWORD>(std::size(basePath))) {
        return {};
    }

    std::wstring directory(basePath, length);

    while (!directory.empty() &&
           (directory.back() == L'\\' || directory.back() == L'/')) {
        directory.pop_back();
    }

    if (directory.empty()) {
        return {};
    }

    directory += L"\\ClassroomX";
    CreateDirectoryW(directory.c_str(), nullptr);
    return directory + L"\\executable_rules.txt";
}

bool ProcessMonitor::AddRuleInternal(
    std::vector<Rule>& rules,
    const std::wstring& path
) {
    const std::wstring cleaned = CleanPath(path);
    const std::wstring key = NormalizePath(cleaned);

    if (key.empty()) {
        return false;
    }

    for (const Rule& rule : rules) {
        if (rule.key == key) {
            return true;
        }
    }

    rules.push_back({key, cleaned});
    return true;
}

void ProcessMonitor::LoadRules() {
    const std::wstring filePath = GetRulesFilePath();

    if (filePath.empty()) {
        return;
    }

    HANDLE file = CreateFileW(
        filePath.c_str(),
        GENERIC_READ,
        FILE_SHARE_READ | FILE_SHARE_WRITE,
        nullptr,
        OPEN_EXISTING,
        FILE_ATTRIBUTE_NORMAL,
        nullptr);

    if (file == INVALID_HANDLE_VALUE) {
        return;
    }

    LARGE_INTEGER size{};
    if (!GetFileSizeEx(file, &size) ||
        size.QuadPart <= 0 ||
        size.QuadPart > 4 * 1024 * 1024) {
        CloseHandle(file);
        return;
    }

    std::string bytes(static_cast<std::size_t>(size.QuadPart), '\0');
    DWORD read = 0;
    const BOOL success = ReadFile(
        file,
        bytes.data(),
        static_cast<DWORD>(bytes.size()),
        &read,
        nullptr);
    CloseHandle(file);

    if (!success) {
        return;
    }

    bytes.resize(read);

    if (bytes.size() >= 3 &&
        static_cast<unsigned char>(bytes[0]) == 0xEF &&
        static_cast<unsigned char>(bytes[1]) == 0xBB &&
        static_cast<unsigned char>(bytes[2]) == 0xBF) {
        bytes.erase(0, 3);
    }

    std::size_t start = 0;

    while (start < bytes.size()) {
        std::size_t end = bytes.find_first_of("\r\n", start);

        if (end == std::string::npos) {
            end = bytes.size();
        }

        if (end > start) {
            const int wideLength = MultiByteToWideChar(
                CP_UTF8,
                0,
                bytes.data() + start,
                static_cast<int>(end - start),
                nullptr,
                0);

            if (wideLength > 0) {
                std::wstring line(
                    static_cast<std::size_t>(wideLength),
                    L'\0');
                MultiByteToWideChar(
                    CP_UTF8,
                    0,
                    bytes.data() + start,
                    static_cast<int>(end - start),
                    line.data(),
                    wideLength);
                AddRuleInternal(rules_, line);
            }
        }

        start = end + 1;
    }

    RebuildStatus();
}

bool ProcessMonitor::SaveRules() const {
    const std::wstring filePath = GetRulesFilePath();

    if (filePath.empty()) {
        return false;
    }

    std::string content;

    for (const Rule& rule : rules_) {
        if (rule.path.empty()) {
            continue;
        }

        const int length = WideCharToMultiByte(
            CP_UTF8,
            0,
            rule.path.data(),
            static_cast<int>(rule.path.size()),
            nullptr,
            0,
            nullptr,
            nullptr);

        if (length <= 0) {
            continue;
        }

        std::string line(static_cast<std::size_t>(length), '\0');
        WideCharToMultiByte(
            CP_UTF8,
            0,
            rule.path.data(),
            static_cast<int>(rule.path.size()),
            line.data(),
            length,
            nullptr,
            nullptr);
        content += line;
        content += "\r\n";
    }

    HANDLE file = CreateFileW(
        filePath.c_str(),
        GENERIC_WRITE,
        0,
        nullptr,
        CREATE_ALWAYS,
        FILE_ATTRIBUTE_NORMAL,
        nullptr);

    if (file == INVALID_HANDLE_VALUE) {
        return false;
    }

    DWORD written = 0;
    const BOOL success = content.empty()
        ? TRUE
        : WriteFile(
              file,
              content.data(),
              static_cast<DWORD>(content.size()),
              &written,
              nullptr);
    CloseHandle(file);

    return success != FALSE &&
        (content.empty() ||
         static_cast<std::size_t>(written) == content.size());
}

const ProcessMonitor::Rule* ProcessMonitor::FindRule(
    const std::wstring& key
) const {
    for (const Rule& rule : rules_) {
        if (rule.key == key) {
            return &rule;
        }
    }

    return nullptr;
}

bool ProcessMonitor::AddRule(const std::wstring& path) {
    const std::wstring before = NormalizePath(path);

    if (before.empty()) {
        return false;
    }

    if (!AddRuleInternal(rules_, path)) {
        return false;
    }

    // Persist the rule list so registered executables keep being protected
    // after ClassroomX restarts.
    SaveRules();

    // Match already running processes immediately.
    Tick();
    return true;
}

void ProcessMonitor::RemoveRule(const std::wstring& path) {
    const std::wstring key = NormalizePath(path);

    const auto ruleIt = std::find_if(
        rules_.begin(),
        rules_.end(),
        [&key](const Rule& rule) {
            return rule.key == key;
        });

    if (ruleIt == rules_.end()) {
        return;
    }

    for (auto it = tracked_.begin(); it != tracked_.end();) {
        if (it->second.ruleKey == key) {
            ReleaseTracked(it->first, it->second);
            it = tracked_.erase(it);
        } else {
            ++it;
        }
    }

    rules_.erase(ruleIt);
    SaveRules();
    RebuildStatus();
}

void ProcessMonitor::Clear() {
    for (auto& item : tracked_) {
        ReleaseTracked(item.first, item.second);
    }

    tracked_.clear();
    rules_.clear();
    status_.clear();
    lastTick_ = 0;
}

void ProcessMonitor::Update() {
    if (rules_.empty()) {
        return;
    }

    const ULONGLONG now = GetTickCount64();

    if (lastTick_ != 0 && now - lastTick_ < kPollIntervalMs) {
        return;
    }

    lastTick_ = now;
    Tick();
}

std::vector<ExecutableRuleStatus> ProcessMonitor::GetStatus() const {
    return status_;
}

void ProcessMonitor::ProtectWindow(
    const WindowKey& key,
    const std::wstring& ruleKey
) {
    TrackedWindow tracked;
    tracked.ruleKey = ruleKey;
    tracked.lastAttemptTick = GetTickCount64();

    if (overlay_ != nullptr) {
        tracked.overlayAdded = overlay_->Add(key.window);
    }

    DWORD error = ERROR_SUCCESS;

    if (affinity_ != nullptr &&
        affinity_->Apply(key.processId, key.window, &error)) {
        tracked.affinityApplied = true;
        tracked.lastError = ERROR_SUCCESS;
    } else {
        tracked.lastError =
            error != ERROR_SUCCESS ? error : ERROR_GEN_FAILURE;
    }

    tracked_.emplace(key, std::move(tracked));
}

void ProcessMonitor::ReleaseTracked(
    const WindowKey& key,
    TrackedWindow& tracked
) {
    if (tracked.overlayAdded && overlay_ != nullptr) {
        overlay_->Remove(key.window);
    }

    if (tracked.affinityApplied && affinity_ != nullptr) {
        affinity_->Restore(key.processId, key.window);
    }

    tracked.overlayAdded = false;
    tracked.affinityApplied = false;
}

void ProcessMonitor::RebuildStatus() {
    status_.clear();
    status_.reserve(rules_.size());

    for (const Rule& rule : rules_) {
        ExecutableRuleStatus status;
        status.path = rule.path;

        std::unordered_set<DWORD> processes;

        for (const auto& item : tracked_) {
            const TrackedWindow& tracked = item.second;

            if (tracked.ruleKey != rule.key) {
                continue;
            }

            ++status.windowCount;
            processes.insert(item.first.processId);

            if (tracked.lastError != ERROR_SUCCESS &&
                status.errorCode == ERROR_SUCCESS) {
                status.errorCode = tracked.lastError;
            }
        }

        status.processCount = static_cast<int>(processes.size());
        status_.push_back(std::move(status));
    }
}

void ProcessMonitor::Tick() {
    // Drop windows that are gone and protections for removed rules.
    for (auto it = tracked_.begin(); it != tracked_.end();) {
        const WindowKey& key = it->first;
        TrackedWindow& tracked = it->second;

        bool valid = IsWindow(key.window) != FALSE;

        if (valid) {
            DWORD processId = 0;
            GetWindowThreadProcessId(key.window, &processId);
            valid = processId == key.processId;
        }

        if (!valid || FindRule(tracked.ruleKey) == nullptr) {
            ReleaseTracked(key, tracked);
            it = tracked_.erase(it);
        } else {
            ++it;
        }
    }

    // Find newly opened windows belonging to registered executables.
    std::vector<WindowCandidate> candidates;
    EnumWindows(
        EnumCandidateWindows,
        reinterpret_cast<LPARAM>(&candidates));

    std::unordered_map<DWORD, std::wstring> matchCache;

    for (const WindowCandidate& candidate : candidates) {
        auto cached = matchCache.find(candidate.processId);

        if (cached == matchCache.end()) {
            std::wstring ruleKey;
            const std::wstring imagePath =
                QueryProcessImagePath(candidate.processId);

            if (!imagePath.empty()) {
                const Rule* rule = FindRule(NormalizePath(imagePath));

                if (rule != nullptr) {
                    ruleKey = rule->key;
                }
            }

            cached = matchCache
                .emplace(candidate.processId, std::move(ruleKey))
                .first;
        }

        if (cached->second.empty()) {
            continue;
        }

        const WindowKey key{candidate.processId, candidate.window};

        if (tracked_.find(key) == tracked_.end()) {
            ProtectWindow(key, cached->second);
        }
    }

    // Another instance may have restored the affinity while exiting (for
    // example the old instance after an administrator restart). Verify the
    // tracked windows and re-apply when the setting was cleared externally.
    for (auto& item : tracked_) {
        TrackedWindow& tracked = item.second;

        if (!tracked.affinityApplied) {
            continue;
        }

        DWORD affinity = 0;
        if (!GetWindowDisplayAffinity(item.first.window, &affinity) ||
            affinity != WDA_EXCLUDEFROMCAPTURE) {
            tracked.affinityApplied = false;
            tracked.lastAttemptTick = 0;
        }
    }

    // Retry injections that previously failed (for example while the target
    // had higher privileges). Stop retrying once a call succeeds.
    const ULONGLONG now = GetTickCount64();

    for (auto& item : tracked_) {
        const WindowKey& key = item.first;
        TrackedWindow& tracked = item.second;

        if (tracked.affinityApplied) {
            continue;
        }

        if (tracked.lastAttemptTick != 0 &&
            now - tracked.lastAttemptTick < kRetryIntervalMs) {
            continue;
        }

        if (!IsWindow(key.window)) {
            continue;
        }

        if (!tracked.overlayAdded && overlay_ != nullptr) {
            tracked.overlayAdded = overlay_->Add(key.window);
        }

        DWORD error = ERROR_SUCCESS;

        if (affinity_ != nullptr &&
            affinity_->Reapply(key.processId, key.window, &error)) {
            tracked.affinityApplied = true;
            tracked.lastError = ERROR_SUCCESS;
        } else {
            tracked.lastError =
                error != ERROR_SUCCESS ? error : ERROR_GEN_FAILURE;
        }

        tracked.lastAttemptTick = GetTickCount64();
    }

    RebuildStatus();
}
