// Recovery experiment only. No package downloads or modifications to installed apps.
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <objbase.h>
#include <shobjidl.h>
#include <filesystem>
#include <fstream>
#include <string>
#include <stdexcept>
#include <vector>
namespace fs = std::filesystem;
using std::string;

static fs::path root, state;
static HANDLE lease = INVALID_HANDLE_VALUE;
static string fault;
static string read(const fs::path& file) {
    std::ifstream f(file, std::ios::binary);
    return string(std::istreambuf_iterator<char>(f), {});
}
static void logLine(const string& what) {
    std::ofstream(state / L"events.txt", std::ios::app)
        << GetCurrentProcessId() << " " << what << std::endl;
}
static void cut(const string& what) {
    logLine(what);
    // Test harness stops this process externally at the requested boundary.
    if (fault == what) Sleep(60000);
}
static void publish(const fs::path& dst, const string& data) {
    fs::path tmp = dst;
    tmp += L".tmp";
    HANDLE h = CreateFileW(tmp.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS,
                           FILE_ATTRIBUTE_NORMAL | FILE_FLAG_WRITE_THROUGH, nullptr);
    if (h == INVALID_HANDLE_VALUE) throw std::runtime_error("open-state");
    DWORD n = 0;
    bool ok = WriteFile(h, data.data(), DWORD(data.size()), &n, nullptr)
              && n == data.size() && FlushFileBuffers(h);
    CloseHandle(h);
    if (dst.filename() == L"B.confirmed") cut("before-commit");
    if (!ok || !MoveFileExW(tmp.c_str(), dst.c_str(),
                            MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH))
        throw std::runtime_error("publish-state");
}
static void rollback() {
    cut("rollback-begin");
    publish(state / L"trial", "idle");
    cut("rollback-end");
}
static bool run(const wchar_t* slot, bool trial) {
    const auto dir = root / L"versions" / slot;
    const auto exe = dir / L"fqapp.exe";
    GUID id{};
    if (FAILED(CoCreateGuid(&id))) throw std::runtime_error("nonce");
    wchar_t guid[48]{};
    StringFromGUID2(id, guid, 48);
    const auto ready = state / (std::wstring(guid) + L".ready");
    if (!SetEnvironmentVariableW(L"AB_READY", ready.c_str()) ||
        !SetEnvironmentVariableW(L"AB_LAB", root.c_str()))
        throw std::runtime_error("environment");
    // Only the exclusive lock handle is inherited. If this supervisor dies
    // before its child, a second shortcut still cannot start a second writer.
    SIZE_T bytes = 0;
    InitializeProcThreadAttributeList(nullptr, 1, 0, &bytes);
    std::vector<BYTE> buf(bytes);
    STARTUPINFOEXW si{};
    si.StartupInfo.cb = sizeof(si);
    si.lpAttributeList = reinterpret_cast<LPPROC_THREAD_ATTRIBUTE_LIST>(buf.data());
    if (!InitializeProcThreadAttributeList(si.lpAttributeList, 1, 0, &bytes) ||
        !UpdateProcThreadAttribute(si.lpAttributeList, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST,
                                   &lease, sizeof(lease), nullptr, nullptr))
        throw std::runtime_error("lease");
    PROCESS_INFORMATION p{};
    std::wstring cmd = L"\"" + exe.wstring() + L"\"";
    BOOL ok = CreateProcessW(exe.c_str(), cmd.data(), nullptr, nullptr, TRUE,
                            EXTENDED_STARTUPINFO_PRESENT, nullptr, dir.c_str(),
                            &si.StartupInfo, &p);
    DeleteProcThreadAttributeList(si.lpAttributeList);
    if (!ok) {
        logLine("start-error " + std::to_string(GetLastError()));
        return false;
    }
    CloseHandle(p.hThread);
    string label = *slot == L'A' ? "A" : "B";
    string pid = std::to_string(p.dwProcessId);
    logLine("child " + label + " " + pid);
    if (trial) cut("after-spawn");
    bool healthy = false;
    auto begin = GetTickCount64();
    const auto deadline = read(state / L"kind") == "flutter" ? 90000ULL : 1800ULL;
    for (;;) {
        DWORD w = WaitForSingleObject(p.hProcess, 30);
        if (w == WAIT_OBJECT_0) break;
        if (w != WAIT_TIMEOUT) throw std::runtime_error("wait");
        if (read(ready) == pid) {
            if (WaitForSingleObject(p.hProcess, 0) != WAIT_TIMEOUT) break;
            healthy = true;
            logLine("ready " + label);
            if (trial) {
                publish(state / L"B.confirmed", "AB1:verified:B");
                cut("after-commit");
                publish(state / L"trial", "idle");
            }
            break;
        }
        if (GetTickCount64() - begin > deadline) {
            logLine("timeout " + label);
            break;
        }
    }
    // A timeout never authorizes a second instance. Wait until the exact
    // process we launched has exited, even if the harness must release it.
    if (WaitForSingleObject(p.hProcess, INFINITE) != WAIT_OBJECT_0)
        throw std::runtime_error("wait-exit");
    DWORD code = 0;
    if (!GetExitCodeProcess(p.hProcess, &code)) throw std::runtime_error("exit-code");
    CloseHandle(p.hProcess);
    logLine("exit " + label + " " + std::to_string(code));
    return healthy;
}
static int makeShortcut(const wchar_t* path) {
    if (FAILED(CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED))) return 21;
    IShellLinkW* link = nullptr;
    if (FAILED(CoCreateInstance(CLSID_ShellLink, nullptr, CLSCTX_INPROC_SERVER,
                                IID_IShellLinkW, reinterpret_cast<void**>(&link)))) return 22;
    IPersistFile* file = nullptr;
    if (FAILED(link->SetPath(path)) || FAILED(link->SetWorkingDirectory(root.parent_path().c_str())) ||
        FAILED(link->QueryInterface(IID_IPersistFile, reinterpret_cast<void**>(&file)))) return 23;
    HRESULT saved = file->Save((root / L"AB test.lnk").c_str(), TRUE);
    file->Release();
    link->Release();
    CoUninitialize();
    return SUCCEEDED(saved) ? 0 : 24;
}
int WINAPI wWinMain(HINSTANCE, HINSTANCE, PWSTR args, int) {
    SetErrorMode(SEM_FAILCRITICALERRORS | SEM_NOGPFAULTERRORBOX | SEM_NOOPENFILEERRORBOX);
    try {
        wchar_t path[32768]{};
        if (!GetModuleFileNameW(nullptr, path, 32768)) return 10;
        root = fs::path(path).parent_path();
        state = root / L"lab-state";
        if (std::wstring(args) == L"--make-test-shortcut" && fs::is_directory(state))
            return makeShortcut(path);
        if (read(state / L"A.confirmed") != "AB1:verified:A") return 11;
        SECURITY_ATTRIBUTES sa{sizeof(sa), nullptr, TRUE};
        lease = CreateFileW((state/L"exclusive").c_str(), GENERIC_READ|GENERIC_WRITE,
                            0, &sa, OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
        if (lease == INVALID_HANDLE_VALUE) {
            if (GetLastError() != ERROR_SHARING_VIOLATION) return 12;
            std::ofstream(state / L"busy.txt", std::ios::app) << "busy\n";
            return 13;
        }
        fault = read(state / L"fault");
        string phase = read(state / L"trial");
        if (read(state / L"B.confirmed") == "AB1:verified:B") {
            if (phase != "idle") publish(state / L"trial", "idle");
            return run(L"B", false) ? 0 : 14;
        }
        if (phase == "requested") {
            publish(state / L"trial", "pending");
            cut("pending");
            if (run(L"B", true)) return 0;
        }
        if (phase != "idle") rollback();
        return run(L"A", false) ? 0 : 15;
    } catch (const std::exception& e) {
        if (!state.empty()) logLine(string("error ") + e.what());
        return 16;
    }
}
