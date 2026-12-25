#include "broadcast_manager.h"

#include <algorithm>
#include <cwctype>
#include <utility>

namespace {

constexpr ULONGLONG kScanIntervalMs = 400;
constexpr int kLargeWindowPercent = 40;
constexpr std::size_t kMaxProcessNameLength = 128;
constexpr std::size_t kMaxTargetProcesses = 32;
constexpr std::size_t kMaxCandidates = 64;

const wchar_t* const kDefaultProcessNames[] = {
    L"StudentMain.exe",
    L"MasterHelper.exe",
};

// Title keywords copied from JiYuTrainer's broadcast-window heuristic:
// 广播, 演示, 提示 (and the exact title 屏幕广播, which already contains 广播).
const wchar_t* const kBroadcastKeywords[] = {
    L"\u5E7F\u64AD",  // 广播
    L"\u6F14\u793A",  // 演示
    L"\u63D0\u793A",  // 提示
};

bool EqualsIgnoreCase(const std::wstring& left, const std::wstring& right) {
    if (left.size() > 0x7FFFFFFF || right.size() > 0x7FFFFFFF) {
        return false;
    }
    return CompareStringOrdinal(
               left.c_str(),
               static_cast<int>(left.size()),
               right.c_str(),
               static_cast<int>(right.size()),
               TRUE) == CSTR_EQUAL;
}

bool EqualsIgnoreCaseLiteral(const std::wstring& left, const wchar_t* right) {
    if (left.size() > 0x7FFFFFFF) {
        return false;
    }
    return CompareStringOrdinal(
               left.c_str(),
               static_cast<int>(left.size()),
               right,
               -1,
               TRUE) == CSTR_EQUAL;
}

std::vector<std::wstring> DefaultTargetProcesses() {
    std::vector<std::wstring> names;
    for (const wchar_t* name : kDefaultProcessNames) {
        names.emplace_back(name);
    }
    return names;
}

std::wstring TrimWhitespace(const std::wstring& input) {
    std::size_t begin = 0;
    while (begin < input.size() &&
           std::iswspace(static_cast<wint_t>(input[begin])) != 0) {
        ++begin;
    }
    std::size_t end = input.size();
    while (end > begin &&
           std::iswspace(static_cast<wint_t>(input[end - 1])) != 0) {
        --end;
    }
    return input.substr(begin, end - begin);
}

// Accepts only a bare executable file name such as "StudentMain.exe".
// Directories, wildcards and other invalid characters are rejected.
std::wstring NormalizeProcessName(const std::wstring& raw) {
    std::wstring name = TrimWhitespace(raw);

    const std::size_t slash = name.find_last_of(L"\\/");
    if (slash != std::wstring::npos) {
        name = name.substr(slash + 1);
    }

    name = TrimWhitespace(name);
    if (name.empty() || name.size() > kMaxProcessNameLength) {
        return {};
    }

    for (const wchar_t ch : name) {
        if (ch < 0x20 || ch == L'<' || ch == L'>' || ch == L':' ||
            ch == L'"' || ch == L'|' || ch == L'?' || ch == L'*') {
            return {};
        }
    }

    if (name.size() <= 4) {
        return {};
    }

    const std::wstring extension = name.substr(name.size() - 4);
    if (!EqualsIgnoreCaseLiteral(extension, L".exe")) {
        return {};
    }

    return name;
}

std::vector<std::wstring> SanitizeProcessList(
    const std::vector<std::wstring>& input) {
    std::vector<std::wstring> result;

    for (const std::wstring& raw : input) {
        const std::wstring name = NormalizeProcessName(raw);
        if (name.empty() || result.size() >= kMaxTargetProcesses) {
            continue;
        }

        bool duplicate = false;
        for (const std::wstring& existing : result) {
            if (EqualsIgnoreCase(existing, name)) {
                duplicate = true;
                break;
            }
        }

        if (!duplicate) {
            result.push_back(name);
        }
    }

    if (result.empty()) {
        return DefaultTargetProcesses();
    }

    return result;
}

int ClampPercent(int value) {
    if (value < BroadcastManager::kMinPercent) {
        return BroadcastManager::kMinPercent;
    }
    if (value > BroadcastManager::kMaxPercent) {
        return BroadcastManager::kMaxPercent;
    }
    return value;
}

std::wstring ReadWindowTitle(HWND window) {
    const int length = GetWindowTextLengthW(window);
    if (length <= 0) {
        return {};
    }

    std::wstring title(static_cast<std::size_t>(length) + 1, L'\0');
    const int copied =
        GetWindowTextW(window, title.data(), static_cast<int>(title.size()));
    if (copied <= 0) {
        return {};
    }

    title.resize(static_cast<std::size_t>(copied));
    return title;
}

// Returns the base executable name of a process, for example "StudentMain.exe".
// QueryFullProcessImageNameW with PROCESS_QUERY_LIMITED_INFORMATION is
// normally allowed even when the process runs elevated.
bool QueryProcessBaseName(DWORD processId, std::wstring* name) {
    if (processId == 0 || name == nullptr ||
        processId == GetCurrentProcessId()) {
        return false;
    }

    HANDLE process = OpenProcess(
        PROCESS_QUERY_LIMITED_INFORMATION, FALSE, processId);
    if (process == nullptr) {
        return false;
    }

    wchar_t buffer[1024] = {};
    DWORD size = static_cast<DWORD>(std::size(buffer));
    const BOOL success =
        QueryFullProcessImageNameW(process, 0, buffer, &size);
    CloseHandle(process);

    if (!success || size == 0) {
        return false;
    }

    const std::wstring full_path(buffer, size);
    const std::size_t slash = full_path.find_last_of(L"\\/");
    *name = slash == std::wstring::npos
                ? full_path
                : full_path.substr(slash + 1);
    return !name->empty();
}

bool IsBlackScreenTitle(const std::wstring& title) {
    return EqualsIgnoreCaseLiteral(title, L"BlackScreen Window");
}

bool HasBroadcastKeyword(const std::wstring& title) {
    for (const wchar_t* keyword : kBroadcastKeywords) {
        if (title.find(keyword) != std::wstring::npos) {
            return true;
        }
    }
    return false;
}

void GetPrimaryScreenSize(int* width, int* height) {
    *width = GetSystemMetrics(SM_CXSCREEN);
    *height = GetSystemMetrics(SM_CYSCREEN);
    if (*width <= 0) {
        *width = 1;
    }
    if (*height <= 0) {
        *height = 1;
    }
}

bool IsPrimaryFullScreen(const RECT& rect) {
    int screenWidth = 0;
    int screenHeight = 0;
    GetPrimaryScreenSize(&screenWidth, &screenHeight);
    return rect.left == 0 && rect.top == 0 &&
           rect.right == screenWidth && rect.bottom == screenHeight;
}

// Broadcast-looking titles (which may include generic words such as "提示")
// are only treated as broadcast windows when the window is large enough to be
// a presentation window. This keeps small dialogs from being resized.
bool IsLargeWindow(const RECT& rect) {
    int screenWidth = 0;
    int screenHeight = 0;
    GetPrimaryScreenSize(&screenWidth, &screenHeight);

    const long long width =
        static_cast<long long>(rect.right) - static_cast<long long>(rect.left);
    const long long height =
        static_cast<long long>(rect.bottom) - static_cast<long long>(rect.top);
    if (width <= 0 || height <= 0) {
        return false;
    }

    return width * 100 >=
               static_cast<long long>(screenWidth) * kLargeWindowPercent &&
           height * 100 >=
               static_cast<long long>(screenHeight) * kLargeWindowPercent;
}

RECT ComputeWindowedRect(HWND window, int widthPercent, int heightPercent) {
    RECT work{};
    const HMONITOR monitor =
        MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST);
    MONITORINFO info{};
    info.cbSize = sizeof(info);

    if (monitor == nullptr || !GetMonitorInfoW(monitor, &info)) {
        if (!SystemParametersInfoW(SPI_GETWORKAREA, 0, &work, 0)) {
            work.left = 0;
            work.top = 0;
            work.right = GetSystemMetrics(SM_CXSCREEN);
            work.bottom = GetSystemMetrics(SM_CYSCREEN);
        }
    } else {
        work = info.rcWork;
    }

    const long long workWidth =
        static_cast<long long>(work.right) - static_cast<long long>(work.left);
    const long long workHeight =
        static_cast<long long>(work.bottom) - static_cast<long long>(work.top);

    long long width = workWidth * widthPercent / 100;
    long long height = workHeight * heightPercent / 100;
    if (width < 200) {
        width = workWidth < 200 ? workWidth : 200;
    }
    if (height < 150) {
        height = workHeight < 150 ? workHeight : 150;
    }

    RECT result{};
    result.left =
        work.left + static_cast<LONG>((workWidth - width) / 2);
    result.top =
        work.top + static_cast<LONG>((workHeight - height) / 2);
    result.right = result.left + static_cast<LONG>(width);
    result.bottom = result.top + static_cast<LONG>(height);
    return result;
}

}  // namespace

BroadcastOptions::BroadcastOptions()
    : targetProcesses(DefaultTargetProcesses()) {}

BroadcastManager::~BroadcastManager() {
    Shutdown();
}

void BroadcastManager::SetEnabled(bool enabled) {
    if (!enabled) {
        RestoreAll();
        return;
    }

    if (enabled_) {
        return;
    }

    enabled_ = true;
    lastTickTick_ = 0;
    Process();
}

void BroadcastManager::SetOptions(BroadcastOptions options) {
    options.widthPercent = ClampPercent(options.widthPercent);
    options.heightPercent = ClampPercent(options.heightPercent);
    options.targetProcesses = SanitizeProcessList(options.targetProcesses);

    const bool layoutChanged =
        options.widthPercent != options_.widthPercent ||
        options.heightPercent != options_.heightPercent;

    options_ = std::move(options);

    if (layoutChanged) {
        ++layoutVersion_;
    }

    if (enabled_) {
        lastTickTick_ = 0;
        Process();
    }
}

void BroadcastManager::RestoreAll() {
    RestoreAllInternal(true);
    enabled_ = false;
    lastTickTick_ = 0;
}

void BroadcastManager::Shutdown() {
    RestoreAllInternal(true);
    enabled_ = false;
    lastTickTick_ = 0;
    failures_.clear();
    lastErrorCode_ = ERROR_SUCCESS;
}

void BroadcastManager::Tick() {
    if (!enabled_) {
        return;
    }

    const ULONGLONG now = GetTickCount64();
    if (lastTickTick_ != 0 && now - lastTickTick_ < kScanIntervalMs) {
        return;
    }

    lastTickTick_ = now;
    Process();
}

BroadcastStatus BroadcastManager::GetStatus() const {
    BroadcastStatus status;
    status.enabled = enabled_;
    status.options = options_;
    status.lastErrorCode = lastErrorCode_;
    status.windowCount = static_cast<int>(managed_.size());
    status.windows.reserve(managed_.size() + failures_.size());

    for (const auto& item : managed_) {
        const ManagedWindow& entry = item.second;
        BroadcastWindowStatus window;
        window.handle = item.first;
        window.processId = entry.processId;
        window.processName = entry.processName;
        window.title = entry.title;
        window.errorCode = entry.errorCode;
        window.managed = true;

        switch (entry.reason) {
            case ManagedReason::kBlackScreen:
                window.kind = BroadcastWindowKind::kBlackScreen;
                window.action = BroadcastWindowAction::kHidden;
                ++status.hiddenCount;
                break;
            case ManagedReason::kFullscreen:
                window.kind = BroadcastWindowKind::kFullscreen;
                window.action = BroadcastWindowAction::kWindowed;
                ++status.windowedCount;
                break;
            case ManagedReason::kBroadcast:
            default:
                window.kind = BroadcastWindowKind::kBroadcast;
                window.action = BroadcastWindowAction::kWindowed;
                ++status.windowedCount;
                break;
        }

        status.windows.push_back(std::move(window));
    }

    for (const BroadcastWindowStatus& failure : failures_) {
        status.windows.push_back(failure);
    }

    std::sort(status.windows.begin(), status.windows.end(),
              [](const BroadcastWindowStatus& left,
                 const BroadcastWindowStatus& right) {
                  if (left.errorCode != right.errorCode) {
                      return left.errorCode != ERROR_SUCCESS;
                  }
                  if (left.processName != right.processName) {
                      return left.processName < right.processName;
                  }
                  return left.handle < right.handle;
              });

    return status;
}

bool BroadcastManager::IsTargetProcessName(
    const std::wstring& processName) const {
    for (const std::wstring& target : options_.targetProcesses) {
        if (EqualsIgnoreCase(processName, target)) {
            return true;
        }
    }
    return false;
}

bool BroadcastManager::IsHung(HWND window) const {
    return IsHungAppWindow(window) != FALSE;
}

BOOL CALLBACK BroadcastManager::EnumCandidateProc(HWND window, LPARAM lParam) {
    auto* context = reinterpret_cast<EnumContext*>(lParam);
    if (context == nullptr || context->self == nullptr ||
        context->candidates == nullptr) {
        return TRUE;
    }

    BroadcastManager& self = *context->self;

    if (context->candidates->size() >= kMaxCandidates) {
        return FALSE;
    }

    if (!IsWindowVisible(window)) {
        return TRUE;
    }

    const std::uintptr_t raw = reinterpret_cast<std::uintptr_t>(window);
    if (self.managed_.find(raw) != self.managed_.end()) {
        return TRUE;
    }

    DWORD processId = 0;
    GetWindowThreadProcessId(window, &processId);
    if (processId == 0 || processId == GetCurrentProcessId()) {
        return TRUE;
    }

    const std::wstring title = ReadWindowTitle(window);
    if (title.empty()) {
        return TRUE;
    }

    RECT rect{};
    if (!GetWindowRect(window, &rect)) {
        return TRUE;
    }

    Candidate candidate;
    candidate.window = window;
    candidate.title = title;

    if (IsBlackScreenTitle(title)) {
        if (!self.options_.hideBlackScreen) {
            return TRUE;
        }
        candidate.reason = ManagedReason::kBlackScreen;
    } else {
        const bool fullscreen = IsPrimaryFullScreen(rect);
        if (HasBroadcastKeyword(title) &&
            (fullscreen || IsLargeWindow(rect))) {
            candidate.reason = ManagedReason::kBroadcast;
        } else if (fullscreen) {
            candidate.reason = ManagedReason::kFullscreen;
        } else {
            return TRUE;
        }
    }

    context->candidates->push_back(std::move(candidate));
    return TRUE;
}

void BroadcastManager::Process() {
    if (!enabled_) {
        return;
    }

    lastErrorCode_ = ERROR_SUCCESS;
    failures_.clear();

    const auto recordFailure = [this](std::uintptr_t raw,
                                      const BroadcastWindowStatus& failure) {
        BroadcastWindowStatus entry = failure;
        entry.handle = raw;
        entry.managed = false;
        failures_.push_back(std::move(entry));
        if (lastErrorCode_ == ERROR_SUCCESS &&
            entry.errorCode != ERROR_SUCCESS) {
            lastErrorCode_ = entry.errorCode;
        }
    };

    // Re-check windows that are already managed. Anything that no longer
    // qualifies is restored; otherwise the desired state is re-asserted so a
    // target program cannot silently return to fullscreen or topmost.
    for (auto it = managed_.begin(); it != managed_.end();) {
        const std::uintptr_t raw = it->first;
        ManagedWindow& entry = it->second;
        HWND window = reinterpret_cast<HWND>(raw);

        if (!IsWindow(window)) {
            it = managed_.erase(it);
            continue;
        }

        DWORD processId = 0;
        GetWindowThreadProcessId(window, &processId);
        if (processId != entry.processId) {
            it = managed_.erase(it);
            continue;
        }

        if (entry.reason == ManagedReason::kBlackScreen) {
            if (!options_.hideBlackScreen ||
                !IsTargetProcessName(entry.processName)) {
                RestoreWindow(raw, entry, true);
                it = managed_.erase(it);
                continue;
            }

            const std::wstring title = ReadWindowTitle(window);
            if (!title.empty()) {
                entry.title = title;
            }

            entry.errorCode = ERROR_SUCCESS;
            if (IsWindowVisible(window) && !IsHung(window)) {
                ShowWindow(window, SW_HIDE);
                if (IsWindowVisible(window)) {
                    const DWORD error = GetLastError();
                    entry.errorCode =
                        error != ERROR_SUCCESS ? error : ERROR_GEN_FAILURE;
                    if (lastErrorCode_ == ERROR_SUCCESS) {
                        lastErrorCode_ = entry.errorCode;
                    }
                }
            }
            ++it;
            continue;
        }

        if (!IsTargetProcessName(entry.processName)) {
            RestoreWindow(raw, entry, true);
            it = managed_.erase(it);
            continue;
        }

        if (!IsWindowVisible(window)) {
            // The target program ended or hid the window on its own. Put its
            // attributes back quietly without forcing it visible again.
            RestoreWindow(raw, entry, false);
            it = managed_.erase(it);
            continue;
        }

        const std::wstring title = ReadWindowTitle(window);
        if (!title.empty()) {
            entry.title = title;
        }

        if (IsHung(window)) {
            ++it;
            continue;
        }

        entry.errorCode = ERROR_SUCCESS;
        const DWORD result = ApplyManaged(window, entry);
        if (result != ERROR_SUCCESS) {
            entry.errorCode = result;
            if (lastErrorCode_ == ERROR_SUCCESS) {
                lastErrorCode_ = result;
            }
        }
        ++it;
    }

    // Look for new candidate windows.
    std::vector<Candidate> candidates;
    candidates.reserve(8);
    EnumContext context;
    context.self = this;
    context.candidates = &candidates;
    EnumWindows(&BroadcastManager::EnumCandidateProc,
                reinterpret_cast<LPARAM>(&context));

    for (const Candidate& candidate : candidates) {
        HWND window = candidate.window;
        const std::uintptr_t raw = reinterpret_cast<std::uintptr_t>(window);

        if (!IsWindow(window) || !IsWindowVisible(window) ||
            managed_.find(raw) != managed_.end()) {
            continue;
        }

        DWORD processId = 0;
        GetWindowThreadProcessId(window, &processId);
        if (processId == 0 || processId == GetCurrentProcessId()) {
            continue;
        }

        if (IsHung(window)) {
            continue;
        }

        std::wstring processName;
        if (!QueryProcessBaseName(processId, &processName) ||
            !IsTargetProcessName(processName)) {
            continue;
        }

        if (candidate.reason == ManagedReason::kBlackScreen &&
            !options_.hideBlackScreen) {
            continue;
        }

        ManagedWindow entry;
        entry.processId = processId;
        entry.processName = processName;
        entry.title = candidate.title;
        entry.reason = candidate.reason;
        entry.backup.style = GetWindowLongPtrW(window, GWL_STYLE);
        entry.backup.exStyle = GetWindowLongPtrW(window, GWL_EXSTYLE);
        entry.backup.visible = IsWindowVisible(window) != FALSE;
        if (!GetWindowRect(window, &entry.backup.rect)) {
            continue;
        }

        if (candidate.reason == ManagedReason::kBlackScreen) {
            ShowWindow(window, SW_HIDE);
            if (IsWindowVisible(window)) {
                DWORD error = GetLastError();
                if (error == ERROR_SUCCESS) {
                    error = ERROR_GEN_FAILURE;
                }
                BroadcastWindowStatus failure;
                failure.processId = processId;
                failure.processName = processName;
                failure.title = candidate.title;
                failure.kind = BroadcastWindowKind::kBlackScreen;
                failure.action = BroadcastWindowAction::kHidden;
                failure.errorCode = error;
                recordFailure(raw, failure);
                continue;
            }

            entry.hidden = true;
            entry.modified = false;
            managed_.emplace(raw, std::move(entry));
            continue;
        }

        entry.modified = true;
        const DWORD result = ApplyManaged(window, entry);
        if (result != ERROR_SUCCESS) {
            BroadcastWindowStatus failure;
            failure.processId = processId;
            failure.processName = processName;
            failure.title = candidate.title;
            failure.kind = candidate.reason == ManagedReason::kFullscreen
                                ? BroadcastWindowKind::kFullscreen
                                : BroadcastWindowKind::kBroadcast;
            failure.action = BroadcastWindowAction::kWindowed;
            failure.errorCode = result;
            recordFailure(raw, failure);
            continue;
        }

        managed_.emplace(raw, std::move(entry));
    }
}

DWORD BroadcastManager::ApplyManaged(HWND window, ManagedWindow& entry) {
    const LONG_PTR desiredStyle =
        entry.backup.style | WS_OVERLAPPEDWINDOW | WS_VISIBLE;
    const LONG_PTR desiredExStyle =
        options_.keepTopmost
            ? (entry.backup.exStyle | WS_EX_TOPMOST)
            : (entry.backup.exStyle &
               ~static_cast<LONG_PTR>(WS_EX_TOPMOST));

    const LONG_PTR currentStyle = GetWindowLongPtrW(window, GWL_STYLE);
    const LONG_PTR currentExStyle = GetWindowLongPtrW(window, GWL_EXSTYLE);

    bool styleChanged = false;
    bool exStyleChanged = false;

    if (currentStyle != desiredStyle) {
        SetLastError(ERROR_SUCCESS);
        const LONG_PTR previous =
            SetWindowLongPtrW(window, GWL_STYLE, desiredStyle);
        if (previous == 0) {
            const DWORD error = GetLastError();
            if (error != ERROR_SUCCESS) {
                return error;
            }
        }
        styleChanged = true;
    }

    if (currentExStyle != desiredExStyle) {
        SetLastError(ERROR_SUCCESS);
        const LONG_PTR previous =
            SetWindowLongPtrW(window, GWL_EXSTYLE, desiredExStyle);
        if (previous == 0) {
            const DWORD error = GetLastError();
            if (error != ERROR_SUCCESS) {
                return error;
            }
        }
        exStyleChanged = true;
    }

    RECT targetRect{};
    bool rectChanged = false;

    if (entry.layoutVersion != layoutVersion_) {
        targetRect = ComputeWindowedRect(
            window, options_.widthPercent, options_.heightPercent);
        rectChanged = true;
    } else {
        RECT currentRect{};
        if (!GetWindowRect(window, &currentRect)) {
            const DWORD error = GetLastError();
            return error != ERROR_SUCCESS ? error : ERROR_GEN_FAILURE;
        }

        // If the target went back to fullscreen (or never left it), bring it
        // back to the configured windowed size. Ordinary moves and resizes
        // inside the windowed state are left alone.
        if (IsPrimaryFullScreen(currentRect)) {
            targetRect = ComputeWindowedRect(
                window, options_.widthPercent, options_.heightPercent);
            rectChanged = true;
        }
    }

    if (!rectChanged && !styleChanged && !exStyleChanged) {
        entry.layoutVersion = layoutVersion_;
        return ERROR_SUCCESS;
    }

    HWND insertAfter = nullptr;
    UINT flags = SWP_NOACTIVATE;
    int x = 0;
    int y = 0;
    int width = 0;
    int height = 0;

    if (rectChanged) {
        insertAfter = options_.keepTopmost ? HWND_TOPMOST : HWND_NOTOPMOST;
        x = targetRect.left;
        y = targetRect.top;
        width = targetRect.right - targetRect.left;
        height = targetRect.bottom - targetRect.top;
        flags |= SWP_FRAMECHANGED;
    } else {
        insertAfter = options_.keepTopmost ? HWND_TOPMOST : HWND_NOTOPMOST;
        flags |= SWP_NOMOVE | SWP_NOSIZE | SWP_FRAMECHANGED;
    }

    if (!SetWindowPos(window, insertAfter, x, y, width, height, flags)) {
        const DWORD error = GetLastError();
        return error != ERROR_SUCCESS ? error : ERROR_GEN_FAILURE;
    }

    entry.layoutVersion = layoutVersion_;
    entry.modified = true;
    return ERROR_SUCCESS;
}

void BroadcastManager::RestoreWindow(std::uintptr_t raw, ManagedWindow& entry,
                                     bool showHidden) {
    HWND window = reinterpret_cast<HWND>(raw);
    if (!IsWindow(window)) {
        return;
    }

    DWORD processId = 0;
    GetWindowThreadProcessId(window, &processId);
    if (processId != entry.processId) {
        return;
    }

    if (IsHung(window)) {
        return;
    }

    if (entry.hidden) {
        if (showHidden && entry.backup.visible) {
            ShowWindow(window, SW_SHOWNA);
        }
        return;
    }

    if (!entry.modified) {
        return;
    }

    const bool visible = IsWindowVisible(window) != FALSE;
    const HWND insertAfter =
        (entry.backup.exStyle & WS_EX_TOPMOST) != 0 ? HWND_TOPMOST
                                                    : HWND_NOTOPMOST;

    // Keep an app-hidden window hidden: WS_VISIBLE lives in GWL_STYLE, so the
    // backed-up style must not re-show a window the target hid itself.
    const LONG_PTR restoreStyle =
        visible ? entry.backup.style
                : (entry.backup.style & ~static_cast<LONG_PTR>(WS_VISIBLE));

    SetLastError(ERROR_SUCCESS);
    SetWindowLongPtrW(window, GWL_STYLE, restoreStyle);
    SetWindowLongPtrW(window, GWL_EXSTYLE, entry.backup.exStyle);

    UINT flags = SWP_NOACTIVATE | SWP_FRAMECHANGED;
    if (visible) {
        flags |= SWP_SHOWWINDOW;
    }

    SetWindowPos(window, insertAfter, entry.backup.rect.left,
                 entry.backup.rect.top,
                 entry.backup.rect.right - entry.backup.rect.left,
                 entry.backup.rect.bottom - entry.backup.rect.top, flags);
}

void BroadcastManager::RestoreAllInternal(bool showHidden) {
    for (auto& item : managed_) {
        RestoreWindow(item.first, item.second, showHidden);
    }
    managed_.clear();
    failures_.clear();
    lastErrorCode_ = ERROR_SUCCESS;
}
