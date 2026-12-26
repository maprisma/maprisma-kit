#include "windows_tray.h"

#include <flutter/standard_method_codec.h>
#include <shellapi.h>

#include <algorithm>
#include <cwctype>
#include <vector>

namespace {

constexpr UINT kTrayIconId = 1;
constexpr UINT kTrayCallbackMsg = WM_APP + 0x510;
constexpr UINT kMenuOpenId = 1001;
constexpr UINT kMenuQuitId = 1002;
constexpr int IDI_APP_ICON_FALLBACK = 101;
constexpr const wchar_t kRunSubkey[] =
    L"Software\\Microsoft\\Windows\\CurrentVersion\\Run";
constexpr const wchar_t kStateRootSubkey[] = L"Software\\Maprisma";

HANDLE g_instance_mutex = nullptr;
HANDLE g_show_event = nullptr;

std::wstring BuildShowEventName(const std::wstring& app_id) {
  return L"Local\\Maprisma.Show." + app_id;
}

std::wstring ToLower(std::wstring s) {
  std::transform(s.begin(), s.end(), s.begin(), [](wchar_t c) {
    return static_cast<wchar_t>(std::towlower(c));
  });
  return s;
}

std::wstring CurrentExePath() {
  std::vector<wchar_t> buf(32768, L'\0');
  DWORD len = ::GetModuleFileNameW(nullptr, buf.data(),
                                   static_cast<DWORD>(buf.size()));
  if (len == 0 || len >= buf.size()) return L"";
  return std::wstring(buf.data(), len);
}

std::wstring ProcessExePath(DWORD pid) {
  HANDLE proc =
      ::OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
  if (!proc) return L"";
  std::vector<wchar_t> buf(32768, L'\0');
  DWORD size = static_cast<DWORD>(buf.size());
  BOOL ok = ::QueryFullProcessImageNameW(proc, 0, buf.data(), &size);
  ::CloseHandle(proc);
  if (!ok || size == 0) return L"";
  return std::wstring(buf.data(), size);
}

std::wstring Utf8ToWide(const std::string& utf8) {
  if (utf8.empty()) return L"";
  int len = ::MultiByteToWideChar(CP_UTF8, 0, utf8.c_str(),
                                  static_cast<int>(utf8.size()), nullptr, 0);
  if (len <= 0) return L"";
  std::wstring wide(static_cast<size_t>(len), L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, utf8.c_str(),
                        static_cast<int>(utf8.size()), &wide[0], len);
  return wide;
}

bool IsDarkMode() {
  DWORD value = 1;
  DWORD size = sizeof(value);
  LONG rc = ::RegGetValueW(
      HKEY_CURRENT_USER,
      L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
      L"AppsUseLightTheme", RRF_RT_REG_DWORD, nullptr, &value, &size);
  if (rc != ERROR_SUCCESS) return false;
  return value == 0;
}

void ApplyMenuTheme(bool dark) {
  HMODULE uxtheme = ::LoadLibraryExW(L"uxtheme.dll", nullptr,
                                     LOAD_LIBRARY_SEARCH_SYSTEM32);
  if (!uxtheme) return;
  using SetPreferredAppModeFn = int(WINAPI*)(int);
  using FlushMenuThemesFn = void(WINAPI*)();
  auto set_mode = reinterpret_cast<SetPreferredAppModeFn>(
      ::GetProcAddress(uxtheme, MAKEINTRESOURCEA(135)));
  auto flush = reinterpret_cast<FlushMenuThemesFn>(
      ::GetProcAddress(uxtheme, MAKEINTRESOURCEA(136)));
  // 2 = ForceDark, 3 = ForceLight
  if (set_mode) set_mode(dark ? 2 : 3);
  if (flush) flush();
  ::FreeLibrary(uxtheme);
}

bool IsGermanUi() {
  LANGID lang = ::GetUserDefaultUILanguage();
  return PRIMARYLANGID(lang) == LANG_GERMAN;
}

struct EnumContext {
  std::wstring target_exe;
  DWORD self_pid = 0;
  HWND found = nullptr;
};

BOOL CALLBACK FindAppWindowProc(HWND hwnd, LPARAM lparam) {
  auto* ctx = reinterpret_cast<EnumContext*>(lparam);
  if (!ctx) return TRUE;
  DWORD pid = 0;
  ::GetWindowThreadProcessId(hwnd, &pid);
  if (pid == 0 || pid == ctx->self_pid) return TRUE;
  if (::GetWindow(hwnd, GW_OWNER) != nullptr) return TRUE;
  wchar_t cls[128] = {};
  if (::GetClassNameW(hwnd, cls, 128) == 0) return TRUE;
  if (std::wstring(cls) != L"FLUTTER_RUNNER_WIN32_WINDOW") return TRUE;
  const std::wstring exe = ToLower(ProcessExePath(pid));
  if (!exe.empty() && exe == ctx->target_exe) {
    ctx->found = hwnd;
    return FALSE;
  }
  return TRUE;
}

std::wstring BuildRestoreMessageName(const std::wstring& app_id) {
  return L"Maprisma.Restore." + app_id;
}

}  // namespace

WindowsTrayHost::WindowsTrayHost() = default;

WindowsTrayHost::~WindowsTrayHost() { Shutdown(); }

bool WindowsTrayHost::HasTrayArg() {
  int argc = 0;
  LPWSTR* argv = ::CommandLineToArgvW(::GetCommandLineW(), &argc);
  if (!argv) return false;
  bool found = false;
  for (int i = 1; i < argc; ++i) {
    if (std::wstring(argv[i]) == L"--tray") {
      found = true;
      break;
    }
  }
  ::LocalFree(argv);
  return found;
}

bool WindowsTrayHost::ActivateExistingInstance(const std::wstring& app_id,
                                               bool start_in_tray) {
  if (app_id.empty()) return false;
  HANDLE show_evt = ::CreateEventW(nullptr, FALSE, FALSE,
                                   BuildShowEventName(app_id).c_str());
  const std::wstring mutex_name = L"Local\\Maprisma.WinApp." + app_id;
  HANDLE mutex = ::CreateMutexW(nullptr, FALSE, mutex_name.c_str());
  if (!mutex) {
    if (show_evt) ::CloseHandle(show_evt);
    return false;
  }
  if (::GetLastError() != ERROR_ALREADY_EXISTS) {
    g_instance_mutex = mutex;
    g_show_event = show_evt;
    return false;
  }
  ::CloseHandle(mutex);

  if (start_in_tray) {
    if (show_evt) ::CloseHandle(show_evt);
    return true;
  }

  if (show_evt) {
    ::SetEvent(show_evt);
    ::CloseHandle(show_evt);
  }

  const std::wstring self_exe = ToLower(CurrentExePath());
  if (!self_exe.empty()) {
    EnumContext ctx;
    ctx.target_exe = self_exe;
    ctx.self_pid = ::GetCurrentProcessId();
    ::EnumWindows(FindAppWindowProc, reinterpret_cast<LPARAM>(&ctx));
    for (int i = 0; i < 40 && !ctx.found; ++i) {
      ::Sleep(50);
      ::EnumWindows(FindAppWindowProc, reinterpret_cast<LPARAM>(&ctx));
    }
    if (ctx.found) {
      const UINT restore_msg =
          ::RegisterWindowMessageW(BuildRestoreMessageName(app_id).c_str());
      DWORD_PTR result = 0;
      ::SendMessageTimeoutW(ctx.found, restore_msg, 0, 0, SMTO_ABORTIFHUNG,
                            1000, &result);
    }
  }
  return true;
}

void WindowsTrayHost::Initialize(flutter::BinaryMessenger* messenger,
                                 HWND hwnd,
                                 WindowsTrayConfig config,
                                 std::function<void()> on_quit_requested) {
  config_ = std::move(config);
  hwnd_ = hwnd;
  on_quit_requested_ = std::move(on_quit_requested);
  start_hidden_ = HasTrayArg();
  if (g_show_event && ::WaitForSingleObject(g_show_event, 0) == WAIT_OBJECT_0) {
    start_hidden_ = false;
  }
  taskbar_created_msg_ = ::RegisterWindowMessageW(L"TaskbarCreated");
  restore_msg_ =
      ::RegisterWindowMessageW(BuildRestoreMessageName(config_.app_id).c_str());

  const bool de = IsGermanUi();
  open_label_ = (de ? L"\u00D6ffnen \u2013 " : L"Open ") + config_.app_title;
  quit_label_ = de ? L"Beenden" : L"Quit";

  tray_enabled_ = ReadPersistedTrayEnabled() || ReadAutostartEnabled();
  if (start_hidden_ && !tray_enabled_) {
    tray_enabled_ = true;
    WritePersistedTrayEnabled(true);
  }
  if (tray_enabled_) {
    EnsureTrayIcon();
  }

  channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, "maprisma/tray",
      &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        const auto& method = call.method_name();
        const auto* args = call.arguments();
        if (method == "getState") {
          result->Success(flutter::EncodableValue(CurrentStateMap()));
        } else if (method == "setTrayEnabled") {
          bool enabled = false;
          if (args && std::holds_alternative<bool>(*args)) {
            enabled = std::get<bool>(*args);
          }
          if (enabled) {
            if (!WritePersistedTrayEnabled(true)) {
              result->Error("registry_error",
                            "Could not persist tray setting.");
              return;
            }
            tray_enabled_ = true;
            EnsureTrayIcon();
          } else {
            const bool prev_persisted = ReadPersistedTrayEnabled();
            if (!WritePersistedTrayEnabled(false)) {
              result->Error("registry_error",
                            "Could not persist tray setting.");
              return;
            }
            if (!WriteAutostartEnabled(false)) {
              WritePersistedTrayEnabled(prev_persisted);
              result->Error("registry_error",
                            "Could not disable autostart setting.");
              return;
            }
            tray_enabled_ = false;
            RemoveTrayIcon();
          }
          result->Success(flutter::EncodableValue(CurrentStateMap()));
        } else if (method == "setAutostartEnabled") {
          bool enabled = false;
          if (args && std::holds_alternative<bool>(*args)) {
            enabled = std::get<bool>(*args);
          }
          if (enabled) {
            if (!WriteAutostartEnabled(true)) {
              result->Error("registry_error",
                            "Could not enable autostart setting.");
              return;
            }
            if (!WritePersistedTrayEnabled(true)) {
              WriteAutostartEnabled(false);
              result->Error("registry_error",
                            "Could not persist tray setting.");
              return;
            }
            tray_enabled_ = true;
            EnsureTrayIcon();
          } else {
            if (!WriteAutostartEnabled(false)) {
              result->Error("registry_error",
                            "Could not disable autostart setting.");
              return;
            }
          }
          result->Success(flutter::EncodableValue(CurrentStateMap()));
        } else if (method == "setLabels") {
          if (args && std::holds_alternative<flutter::EncodableMap>(*args)) {
            const auto& m = std::get<flutter::EncodableMap>(*args);
            auto open_it = m.find(flutter::EncodableValue("open"));
            if (open_it != m.end() &&
                std::holds_alternative<std::string>(open_it->second)) {
              auto w = Utf8ToWide(std::get<std::string>(open_it->second));
              if (!w.empty()) open_label_ = w;
            }
            auto quit_it = m.find(flutter::EncodableValue("quit"));
            if (quit_it != m.end() &&
                std::holds_alternative<std::string>(quit_it->second)) {
              auto w = Utf8ToWide(std::get<std::string>(quit_it->second));
              if (!w.empty()) quit_label_ = w;
            }
          }
          result->Success();
        } else if (method == "show") {
          ShowWindowFromTray();
          result->Success();
        } else if (method == "hide") {
          HideWindowToTray();
          result->Success();
        } else if (method == "quit") {
          RequestQuit();
          result->Success();
        } else if (method == "shouldHideOnClose") {
          const bool hide = ShouldHideOnClose();
          if (force_quit_) force_quit_ = false;
          result->Success(flutter::EncodableValue(hide));
        } else {
          result->NotImplemented();
        }
      });
}

void WindowsTrayHost::Shutdown() {
  if (channel_) {
    channel_->SetMethodCallHandler(nullptr);
    channel_.reset();
  }
  RemoveTrayIcon();
  if (g_show_event) {
    ::CloseHandle(g_show_event);
    g_show_event = nullptr;
  }
  if (g_instance_mutex) {
    ::CloseHandle(g_instance_mutex);
    g_instance_mutex = nullptr;
  }
  hwnd_ = nullptr;
}

void WindowsTrayHost::RequestQuit() {
  force_quit_ = true;
  if (on_quit_requested_) {
    on_quit_requested_();
  } else if (hwnd_) {
    ::PostMessageW(hwnd_, WM_CLOSE, 0, 0);
  }
}

void WindowsTrayHost::ShowWindowFromTray() {
  if (!hwnd_) return;
  ::ShowWindow(hwnd_, ::IsIconic(hwnd_) ? SW_RESTORE : SW_SHOW);
  ::SetForegroundWindow(hwnd_);
}

void WindowsTrayHost::HideWindowToTray() {
  if (!hwnd_ || !tray_enabled_ || !icon_added_) return;
  ::ShowWindow(hwnd_, SW_HIDE);
}

std::optional<LRESULT> WindowsTrayHost::HandleMessage(HWND hwnd,
                                                      UINT message,
                                                      WPARAM wparam,
                                                      LPARAM lparam) {
  if (restore_msg_ != 0 && message == restore_msg_) {
    ShowWindowFromTray();
    return 0;
  }
  if (taskbar_created_msg_ != 0 && message == taskbar_created_msg_) {
    icon_added_ = false;
    if (tray_enabled_) {
      EnsureTrayIcon();
      if (!icon_added_) {
        ShowWindowFromTray();
      }
    }
    return 0;
  }
  if (message == kTrayCallbackMsg) {
    const UINT evt = LOWORD(static_cast<DWORD>(lparam));
    if (evt == WM_LBUTTONUP || evt == WM_LBUTTONDBLCLK) {
      ShowWindowFromTray();
      return 0;
    }
    if (evt == WM_RBUTTONUP || evt == WM_CONTEXTMENU) {
      ShowContextMenu(hwnd);
      return 0;
    }
    return 0;
  }
  if (message == WM_CLOSE && config_.handle_wm_close && ShouldHideOnClose()) {
    HideWindowToTray();
    return 0;
  }
  return std::nullopt;
}

void WindowsTrayHost::EnsureTrayIcon() {
  if (!hwnd_ || icon_added_) return;
  NOTIFYICONDATAW nid{};
  nid.cbSize = sizeof(NOTIFYICONDATAW);
  nid.hWnd = hwnd_;
  nid.uID = kTrayIconId;
  nid.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
  nid.uCallbackMessage = kTrayCallbackMsg;
  HICON loaded = static_cast<HICON>(::LoadImageW(
      ::GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON_FALLBACK),
      IMAGE_ICON, ::GetSystemMetrics(SM_CXSMICON),
      ::GetSystemMetrics(SM_CYSMICON), LR_DEFAULTCOLOR));
  const bool owns_icon = (loaded != nullptr);
  nid.hIcon = owns_icon ? loaded : ::LoadIconW(nullptr, IDI_APPLICATION);
  const size_t max_chars = (sizeof(nid.szTip) / sizeof(wchar_t)) - 1;
  const std::wstring tip = config_.app_title.substr(0, max_chars);
  wcsncpy_s(nid.szTip, tip.c_str(), _TRUNCATE);

  if (::Shell_NotifyIconW(NIM_ADD, &nid)) {
    icon_added_ = true;
  }
  if (owns_icon) {
    ::DestroyIcon(loaded);
  }
}

void WindowsTrayHost::RemoveTrayIcon() {
  if (!hwnd_ || !icon_added_) return;
  NOTIFYICONDATAW nid{};
  nid.cbSize = sizeof(NOTIFYICONDATAW);
  nid.hWnd = hwnd_;
  nid.uID = kTrayIconId;
  ::Shell_NotifyIconW(NIM_DELETE, &nid);
  icon_added_ = false;
}

void WindowsTrayHost::ShowContextMenu(HWND hwnd) {
  ApplyMenuTheme(IsDarkMode());
  HMENU menu = ::CreatePopupMenu();
  if (!menu) return;
  ::AppendMenuW(menu, MF_STRING, kMenuOpenId, open_label_.c_str());
  ::AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  ::AppendMenuW(menu, MF_STRING, kMenuQuitId, quit_label_.c_str());

  POINT pt{};
  ::GetCursorPos(&pt);
  ::SetForegroundWindow(hwnd);
  const BOOL cmd = ::TrackPopupMenuEx(
      menu, TPM_RIGHTBUTTON | TPM_BOTTOMALIGN | TPM_RETURNCMD | TPM_NONOTIFY,
      pt.x, pt.y, hwnd, nullptr);
  ::PostMessageW(hwnd, WM_NULL, 0, 0);
  ::DestroyMenu(menu);
  if (cmd == static_cast<BOOL>(kMenuOpenId)) {
    ShowWindowFromTray();
  } else if (cmd == static_cast<BOOL>(kMenuQuitId)) {
    RequestQuit();
  }
}

bool WindowsTrayHost::ReadPersistedTrayEnabled() const {
  const std::wstring subkey =
      std::wstring(kStateRootSubkey) + L"\\" + config_.app_id;
  DWORD value = 0;
  DWORD size = sizeof(value);
  LONG rc = ::RegGetValueW(HKEY_CURRENT_USER, subkey.c_str(), L"TrayIcon",
                           RRF_RT_REG_DWORD, nullptr, &value, &size);
  return rc == ERROR_SUCCESS && value != 0;
}

bool WindowsTrayHost::WritePersistedTrayEnabled(bool enabled) const {
  const std::wstring subkey =
      std::wstring(kStateRootSubkey) + L"\\" + config_.app_id;
  HKEY key = nullptr;
  if (::RegCreateKeyExW(HKEY_CURRENT_USER, subkey.c_str(), 0, nullptr,
                        REG_OPTION_NON_VOLATILE, KEY_SET_VALUE, nullptr, &key,
                        nullptr) != ERROR_SUCCESS) {
    return false;
  }
  DWORD value = enabled ? 1 : 0;
  LONG rc = ::RegSetValueExW(key, L"TrayIcon", 0, REG_DWORD,
                             reinterpret_cast<const BYTE*>(&value),
                             sizeof(value));
  ::RegCloseKey(key);
  return rc == ERROR_SUCCESS;
}

bool WindowsTrayHost::ReadAutostartEnabled() const {
  wchar_t buf[32768] = {};
  DWORD size = sizeof(buf);
  LONG rc = ::RegGetValueW(HKEY_CURRENT_USER, kRunSubkey,
                           config_.run_value.c_str(), RRF_RT_REG_SZ, nullptr,
                           buf, &size);
  if (rc != ERROR_SUCCESS) return false;
  int argc = 0;
  LPWSTR* argv = ::CommandLineToArgvW(buf, &argc);
  if (!argv) return false;
  bool found = false;
  for (int i = 1; i < argc; ++i) {
    if (std::wstring(argv[i]) == L"--tray") {
      found = true;
      break;
    }
  }
  ::LocalFree(argv);
  return found;
}

bool WindowsTrayHost::WriteAutostartEnabled(bool enabled) const {
  HKEY key = nullptr;
  if (::RegCreateKeyExW(HKEY_CURRENT_USER, kRunSubkey, 0, nullptr,
                        REG_OPTION_NON_VOLATILE, KEY_SET_VALUE, nullptr, &key,
                        nullptr) != ERROR_SUCCESS) {
    return false;
  }
  bool ok = false;
  if (enabled) {
    const std::wstring exe = CurrentExePath();
    if (!exe.empty()) {
      const std::wstring cmd = L"\"" + exe + L"\" --tray";
      const DWORD bytes =
          static_cast<DWORD>((cmd.size() + 1) * sizeof(wchar_t));
      ok = ::RegSetValueExW(key, config_.run_value.c_str(), 0, REG_SZ,
                            reinterpret_cast<const BYTE*>(cmd.c_str()),
                            bytes) == ERROR_SUCCESS;
    }
  } else {
    LONG rc = ::RegDeleteValueW(key, config_.run_value.c_str());
    ok = (rc == ERROR_SUCCESS || rc == ERROR_FILE_NOT_FOUND);
  }
  ::RegCloseKey(key);
  return ok;
}

flutter::EncodableMap WindowsTrayHost::CurrentStateMap() const {
  return flutter::EncodableMap{
      {flutter::EncodableValue("trayEnabled"),
       flutter::EncodableValue(tray_enabled_)},
      {flutter::EncodableValue("autostartEnabled"),
       flutter::EncodableValue(ReadAutostartEnabled())},
      {flutter::EncodableValue("supported"), flutter::EncodableValue(true)},
  };
}
