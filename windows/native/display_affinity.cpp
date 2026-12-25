#include "display_affinity.h"

#include "native_api.h"

#include <TlHelp32.h>
#include <algorithm>
#include <cstring>

#ifndef WDA_EXCLUDEFROMCAPTURE
#define WDA_EXCLUDEFROMCAPTURE 0x00000011
#endif

namespace {

constexpr DWORD kRemoteThreadTimeoutMs = 5000;
constexpr DWORD kLoadLibraryTimeoutMs = 10000;

// Open the target process with the access rights required for remote thread
// injection and memory operations.
HANDLE OpenTargetProcess(DWORD processId, DWORD* errorCode) {
    HANDLE process = OpenProcess(
        PROCESS_CREATE_THREAD |
            PROCESS_QUERY_INFORMATION |
            PROCESS_QUERY_LIMITED_INFORMATION |
            PROCESS_VM_OPERATION |
            PROCESS_VM_WRITE |
            PROCESS_VM_READ |
            SYNCHRONIZE,
        FALSE,
        processId);

    if (process == nullptr && errorCode != nullptr) {
        *errorCode = GetLastError();
    }

    return process;
}

// Find a module in the target process by its full path.
bool FindRemoteModule(
    DWORD processId,
    const wchar_t* fullPath,
    std::uintptr_t* moduleBase
) {
    HANDLE snapshot = CreateToolhelp32Snapshot(
        TH32CS_SNAPMODULE | TH32CS_SNAPMODULE32,
        processId);

    if (snapshot == INVALID_HANDLE_VALUE) {
        return false;
    }

    MODULEENTRY32W entry{};
    entry.dwSize = sizeof(entry);

    bool found = false;

    if (Module32FirstW(snapshot, &entry)) {
        do {
            if (_wcsicmp(entry.szExePath, fullPath) == 0) {
                *moduleBase =
                    reinterpret_cast<std::uintptr_t>(entry.modBaseAddr);
                found = true;
                break;
            }
        } while (Module32NextW(snapshot, &entry));
    }

    CloseHandle(snapshot);
    return found;
}

// Fetch the full path of the DLL that contains this code.
bool GetSelfModulePath(wchar_t (&path)[MAX_PATH]) {
    HMODULE module = nullptr;

    if (!GetModuleHandleExW(
            GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS |
                GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
            reinterpret_cast<LPCWSTR>(&CX_DisplayAffinityThreadProc),
            &module) ||
        module == nullptr) {
        return false;
    }

    const DWORD length = GetModuleFileNameW(module, path, MAX_PATH);
    return length > 0 && length < MAX_PATH;
}

// Locate the module that contains this function in our own process.
HMODULE GetSelfModule() {
    HMODULE module = nullptr;

    if (!GetModuleHandleExW(
            GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS |
                GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
            reinterpret_cast<LPCWSTR>(&CX_DisplayAffinityThreadProc),
            &module)) {
        return nullptr;
    }

    return module;
}

// Ensure our DLL is loaded in the target process. loadedByUs is only set when
// this call actually performs the load, so the matching unload can be done.
bool EnsureInjected(
    HANDLE process,
    DWORD processId,
    std::uintptr_t* moduleBase,
    bool* loadedByUs,
    DWORD* errorCode
) {
    wchar_t selfPath[MAX_PATH] = {};
    HMODULE selfModule = GetSelfModule();

    if (selfModule == nullptr || !GetSelfModulePath(selfPath)) {
        *errorCode = GetLastError();
        return false;
    }

    const size_t length = wcslen(selfPath);

    // Already injected by an earlier call.
    if (FindRemoteModule(processId, selfPath, moduleBase)) {
        return true;
    }

    // A 64-bit host cannot inject a 64-bit DLL into a 32-bit (WOW64) process.
    BOOL isWow64 = FALSE;
    if (!IsWow64Process(process, &isWow64)) {
        *errorCode = GetLastError();
        return false;
    }

    if (isWow64) {
        *errorCode = ERROR_NOT_SUPPORTED;
        return false;
    }

    const SIZE_T pathBytes = (length + 1) * sizeof(wchar_t);

    void* remotePath = VirtualAllocEx(
        process,
        nullptr,
        pathBytes,
        MEM_COMMIT | MEM_RESERVE,
        PAGE_READWRITE);

    if (remotePath == nullptr) {
        *errorCode = GetLastError();
        return false;
    }

    SIZE_T written = 0;
    if (!WriteProcessMemory(
            process,
            remotePath,
            selfPath,
            pathBytes,
            &written) ||
        written != pathBytes) {
        *errorCode = GetLastError();
        if (*errorCode == ERROR_SUCCESS) {
            *errorCode = ERROR_GEN_FAILURE;
        }
        VirtualFreeEx(process, remotePath, 0, MEM_RELEASE);
        return false;
    }

    HMODULE kernel32 = GetModuleHandleW(L"kernel32.dll");
    LPTHREAD_START_ROUTINE loadLibrary = nullptr;

    if (kernel32 != nullptr) {
        loadLibrary = reinterpret_cast<LPTHREAD_START_ROUTINE>(
            GetProcAddress(kernel32, "LoadLibraryW"));
    }

    if (loadLibrary == nullptr) {
        *errorCode = ERROR_PROC_NOT_FOUND;
        VirtualFreeEx(process, remotePath, 0, MEM_RELEASE);
        return false;
    }

    HANDLE thread = CreateRemoteThread(
        process,
        nullptr,
        0,
        loadLibrary,
        remotePath,
        0,
        nullptr);

    if (thread == nullptr) {
        *errorCode = GetLastError();
        VirtualFreeEx(process, remotePath, 0, MEM_RELEASE);
        return false;
    }

    const DWORD waitResult =
        WaitForSingleObject(thread, kLoadLibraryTimeoutMs);

    DWORD exitCode = 0;
    if (waitResult == WAIT_OBJECT_0) {
        GetExitCodeThread(thread, &exitCode);
    }

    CloseHandle(thread);
    VirtualFreeEx(process, remotePath, 0, MEM_RELEASE);

    if (waitResult != WAIT_OBJECT_0) {
        *errorCode = waitResult == WAIT_TIMEOUT
            ? ERROR_TIMEOUT
            : ERROR_GEN_FAILURE;
        return false;
    }

    if (exitCode == 0) {
        *errorCode = ERROR_DLL_INIT_FAILED;
        return false;
    }

    // The module list can take a moment to reflect the newly loaded module.
    for (int attempt = 0; attempt < 50; ++attempt) {
        if (FindRemoteModule(processId, selfPath, moduleBase)) {
            *loadedByUs = true;
            return true;
        }
        Sleep(10);
    }

    *errorCode = ERROR_MOD_NOT_FOUND;
    return false;
}

// Run CX_DisplayAffinityThreadProc in the target process and wait for the
// result written back into the shared request block.
bool RunRemoteRequest(
    HANDLE process,
    std::uintptr_t remoteModuleBase,
    HWND target,
    std::uint32_t affinity,
    DWORD* errorCode
) {
    HMODULE selfModule = GetSelfModule();
    if (selfModule == nullptr) {
        *errorCode = GetLastError();
        return false;
    }

    const std::uintptr_t localProcedure =
        reinterpret_cast<std::uintptr_t>(&CX_DisplayAffinityThreadProc);
    const std::uintptr_t localModule =
        reinterpret_cast<std::uintptr_t>(selfModule);

    if (remoteModuleBase == 0 || localProcedure < localModule) {
        *errorCode = ERROR_INVALID_ADDRESS;
        return false;
    }

    const std::uintptr_t remoteProcedure =
        remoteModuleBase + (localProcedure - localModule);

    DisplayAffinityRequest request{};
    request.window = reinterpret_cast<std::uintptr_t>(target);
    request.affinity = affinity;

    void* remoteRequest = VirtualAllocEx(
        process,
        nullptr,
        sizeof(request),
        MEM_COMMIT | MEM_RESERVE,
        PAGE_READWRITE);

    if (remoteRequest == nullptr) {
        *errorCode = GetLastError();
        return false;
    }

    SIZE_T written = 0;
    if (!WriteProcessMemory(
            process,
            remoteRequest,
            &request,
            sizeof(request),
            &written) ||
        written != sizeof(request)) {
        *errorCode = GetLastError();
        if (*errorCode == ERROR_SUCCESS) {
            *errorCode = ERROR_GEN_FAILURE;
        }
        VirtualFreeEx(process, remoteRequest, 0, MEM_RELEASE);
        return false;
    }

    HANDLE thread = CreateRemoteThread(
        process,
        nullptr,
        0,
        reinterpret_cast<LPTHREAD_START_ROUTINE>(remoteProcedure),
        remoteRequest,
        0,
        nullptr);

    if (thread == nullptr) {
        *errorCode = GetLastError();
        VirtualFreeEx(process, remoteRequest, 0, MEM_RELEASE);
        return false;
    }

    const DWORD waitResult =
        WaitForSingleObject(thread, kRemoteThreadTimeoutMs);

    CloseHandle(thread);

    if (waitResult != WAIT_OBJECT_0) {
        *errorCode = waitResult == WAIT_TIMEOUT
            ? ERROR_TIMEOUT
            : ERROR_GEN_FAILURE;
        VirtualFreeEx(process, remoteRequest, 0, MEM_RELEASE);
        return false;
    }

    DisplayAffinityRequest response{};
    SIZE_T bytesRead = 0;
    const BOOL readOk = ReadProcessMemory(
        process,
        remoteRequest,
        &response,
        sizeof(response),
        &bytesRead);

    VirtualFreeEx(process, remoteRequest, 0, MEM_RELEASE);

    if (!readOk || bytesRead != sizeof(response)) {
        *errorCode = GetLastError();
        if (*errorCode == ERROR_SUCCESS) {
            *errorCode = ERROR_GEN_FAILURE;
        }
        return false;
    }

    if (response.result == 0) {
        *errorCode = response.lastError != ERROR_SUCCESS
            ? response.lastError
            : ERROR_GEN_FAILURE;
        return false;
    }

    return true;
}

// Unload our DLL from the target process via a remote FreeLibrary call.
void ReleaseRemoteModule(HANDLE process, std::uintptr_t remoteModuleBase) {
    if (remoteModuleBase == 0) {
        return;
    }

    HMODULE kernel32 = GetModuleHandleW(L"kernel32.dll");
    if (kernel32 == nullptr) {
        return;
    }

    auto freeLibrary = reinterpret_cast<LPTHREAD_START_ROUTINE>(
        GetProcAddress(kernel32, "FreeLibrary"));

    if (freeLibrary == nullptr) {
        return;
    }

    HANDLE thread = CreateRemoteThread(
        process,
        nullptr,
        0,
        freeLibrary,
        reinterpret_cast<LPVOID>(remoteModuleBase),
        0,
        nullptr);

    if (thread == nullptr) {
        return;
    }

    WaitForSingleObject(thread, kRemoteThreadTimeoutMs);
    CloseHandle(thread);
}

}  // namespace

// Exported and executed inside the target process by the remote thread. The
// parameter points to the caller's DisplayAffinityRequest in that process.
extern "C" __declspec(dllexport) DWORD WINAPI
CX_DisplayAffinityThreadProc(LPVOID parameter) {
    if (parameter == nullptr) {
        return 0;
    }

    auto* request =
        static_cast<DisplayAffinityRequest*>(parameter);

    request->result = 0;
    request->lastError = ERROR_SUCCESS;
    SetLastError(ERROR_SUCCESS);

    const HWND window =
        reinterpret_cast<HWND>(static_cast<std::uintptr_t>(request->window));

    if (SetWindowDisplayAffinity(window, request->affinity)) {
        request->result = 1;
    } else {
        request->lastError = GetLastError();
    }

    return 1;
}

DisplayAffinityManager::~DisplayAffinityManager() {
    RestoreAll();
}

bool DisplayAffinityManager::Apply(
    DWORD processId,
    HWND target,
    DWORD* errorCode
) {
    DWORD localError = ERROR_SUCCESS;
    if (errorCode == nullptr) {
        errorCode = &localError;
    }

    *errorCode = ERROR_SUCCESS;

    if (processId == 0 || !IsWindow(target)) {
        *errorCode = ERROR_INVALID_PARAMETER;
        return false;
    }

    DWORD windowProcessId = 0;
    GetWindowThreadProcessId(target, &windowProcessId);

    if (windowProcessId != processId) {
        *errorCode = ERROR_INVALID_PARAMETER;
        return false;
    }

    // Already tracked: add one owner reference without another injection.
    auto existing = entries_.find(processId);
    if (existing != entries_.end()) {
        for (auto& binding : existing->second.windows) {
            if (binding.window == target) {
                ++binding.references;
                return true;
            }
        }
    }

    const bool isNewEntry = existing == entries_.end();

    HANDLE process = OpenTargetProcess(processId, errorCode);
    if (process == nullptr) {
        return false;
    }

    Entry& entry = entries_[processId];

    if (!EnsureInjected(
            process,
            processId,
            &entry.moduleBase,
            &entry.loadedByUs,
            errorCode)) {
        if (isNewEntry) {
            entries_.erase(processId);
        }
        CloseHandle(process);
        return false;
    }

    const bool applied = RunRemoteRequest(
        process,
        entry.moduleBase,
        target,
        WDA_EXCLUDEFROMCAPTURE,
        errorCode);

    if (!applied) {
        if (entry.windows.empty()) {
            if (entry.loadedByUs) {
                ReleaseRemoteModule(process, entry.moduleBase);
            }
            entries_.erase(processId);
        }
        CloseHandle(process);
        return false;
    }

    entry.windows.push_back({target, 1});

    CloseHandle(process);
    return true;
}

bool DisplayAffinityManager::Reapply(
    DWORD processId,
    HWND target,
    DWORD* errorCode
) {
    DWORD localError = ERROR_SUCCESS;
    if (errorCode == nullptr) {
        errorCode = &localError;
    }

    *errorCode = ERROR_SUCCESS;

    if (processId == 0 || !IsWindow(target)) {
        *errorCode = ERROR_INVALID_PARAMETER;
        return false;
    }

    auto it = entries_.find(processId);

    if (it == entries_.end()) {
        return Apply(processId, target, errorCode);
    }

    Entry& entry = it->second;
    bool tracked = false;

    for (const WindowBinding& binding : entry.windows) {
        if (binding.window == target) {
            tracked = true;
            break;
        }
    }

    if (!tracked) {
        return Apply(processId, target, errorCode);
    }

    DWORD windowProcessId = 0;
    GetWindowThreadProcessId(target, &windowProcessId);

    if (windowProcessId != processId) {
        *errorCode = ERROR_INVALID_PARAMETER;
        return false;
    }

    HANDLE process = OpenTargetProcess(processId, errorCode);
    if (process == nullptr) {
        return false;
    }

    if (!EnsureInjected(
            process,
            processId,
            &entry.moduleBase,
            &entry.loadedByUs,
            errorCode)) {
        CloseHandle(process);
        return false;
    }

    const bool applied = RunRemoteRequest(
        process,
        entry.moduleBase,
        target,
        WDA_EXCLUDEFROMCAPTURE,
        errorCode);

    CloseHandle(process);
    return applied;
}

void DisplayAffinityManager::Restore(DWORD processId, HWND target) {
    auto it = entries_.find(processId);
    if (it == entries_.end()) {
        return;
    }

    Entry& entry = it->second;

    auto bindingIt = std::find_if(
        entry.windows.begin(),
        entry.windows.end(),
        [target](const WindowBinding& binding) {
            return binding.window == target;
        });

    if (bindingIt == entry.windows.end()) {
        return;
    }

    // Another owner (for example a manual target plus an EXE rule) still
    // needs this window protected.
    if (bindingIt->references > 1) {
        --bindingIt->references;
        return;
    }

    DWORD error = ERROR_SUCCESS;
    HANDLE process = OpenTargetProcess(processId, &error);

    // Only call into the remote module when the same module base we injected
    // is still mapped in that process. This avoids using a stale base after
    // the target process exited and its PID was reused.
    bool moduleVerified = false;

    if (process != nullptr && entry.moduleBase != 0) {
        wchar_t selfPath[MAX_PATH] = {};
        std::uintptr_t currentBase = 0;

        moduleVerified =
            GetSelfModulePath(selfPath) &&
            FindRemoteModule(processId, selfPath, &currentBase) &&
            currentBase == entry.moduleBase;

        if (moduleVerified) {
            DWORD requestError = ERROR_SUCCESS;
            RunRemoteRequest(
                process,
                entry.moduleBase,
                target,
                WDA_NONE,
                &requestError);
        } else {
            // The module is gone or the process changed. Never re-inject
            // during cleanup; just forget the stale tracking entry.
            entry.moduleBase = 0;
            entry.loadedByUs = false;
        }
    }

    entry.windows.erase(
        std::remove_if(
            entry.windows.begin(),
            entry.windows.end(),
            [target](const WindowBinding& binding) {
                return binding.window == target;
            }),
        entry.windows.end());

    if (entry.windows.empty()) {
        if (process != nullptr && moduleVerified && entry.loadedByUs) {
            ReleaseRemoteModule(process, entry.moduleBase);
        }
        entries_.erase(it);
    }

    if (process != nullptr) {
        CloseHandle(process);
    }
}

void DisplayAffinityManager::RestoreAll() {
    for (auto& item : entries_) {
        const DWORD processId = item.first;
        Entry& entry = item.second;

        DWORD error = ERROR_SUCCESS;
        HANDLE process = OpenTargetProcess(processId, &error);

        if (process == nullptr) {
            continue;
        }

        DWORD requestError = ERROR_SUCCESS;

        if (entry.moduleBase != 0) {
            wchar_t selfPath[MAX_PATH] = {};
            std::uintptr_t currentBase = 0;

            const bool moduleVerified =
                GetSelfModulePath(selfPath) &&
                FindRemoteModule(processId, selfPath, &currentBase) &&
                currentBase == entry.moduleBase;

            if (moduleVerified) {
                for (const WindowBinding& binding : entry.windows) {
                    RunRemoteRequest(
                        process,
                        entry.moduleBase,
                        binding.window,
                        WDA_NONE,
                        &requestError);
                }

                if (entry.loadedByUs) {
                    ReleaseRemoteModule(process, entry.moduleBase);
                }
            }
        }

        CloseHandle(process);
    }

    entries_.clear();
}
