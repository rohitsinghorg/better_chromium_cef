// Windows embedder for the shared better_chromium_cef core.
//
// - CEF sub-processes run better_chromium_cef_helper.exe (bundled next to the
//   app), so the host app's wWinMain needs no changes.
// - CEF is pumped with `external_message_pump` through a hidden message-only
//   window owned by the platform thread.
// - Frames are converted BGRA -> RGBA into a FlutterDesktopPixelBuffer.
// - One WinPlatform per Flutter engine (window); the first one pumps CEF.
// - A second launch of the app forwards its URLs to the running instance
//   (WM_COPYDATA) and exits, because Chromium's profile directory can only be
//   used by one process.
// - Saved passwords live in Windows Credential Manager.

#include "include/better_chromium_cef/better_chromium_cef_plugin_c_api.h"

#include <flutter/method_channel.h>
#include <flutter/plugin_registrar_windows.h>
#include <flutter/standard_method_codec.h>
#include <flutter/texture_registrar.h>
#include <windows.h>
#include <shellapi.h>
#include <shlobj.h>
#include <wincred.h>

#include <algorithm>
#include <cwctype>
#include <functional>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

#include "bcef_engine.h"
#include "bcef_json.h"

namespace {

using flutter::EncodableValue;

constexpr UINT kScheduleWorkMessage = WM_APP + 0x42;
constexpr UINT_PTR kPumpTimerId = 1;
constexpr UINT_PTR kFallbackTimerId = 2;
constexpr wchar_t kPumpWindowClass[] = L"BetterChromiumCefPumpWindow";
constexpr ULONG_PTR kCopyDataOpenUrls = 0xBCEF0001;

// --- String / path helpers ----------------------------------------------------

std::wstring Utf8ToWide(const std::string& s) {
  if (s.empty()) return std::wstring();
  const int size = ::MultiByteToWideChar(CP_UTF8, 0, s.data(),
                                         static_cast<int>(s.size()), nullptr, 0);
  std::wstring out(size, L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()),
                        out.data(), size);
  return out;
}

std::string WideToUtf8(const std::wstring& w) {
  if (w.empty()) return std::string();
  const int size = ::WideCharToMultiByte(CP_UTF8, 0, w.data(),
                                         static_cast<int>(w.size()), nullptr, 0,
                                         nullptr, nullptr);
  std::string out(size, '\0');
  ::WideCharToMultiByte(CP_UTF8, 0, w.data(), static_cast<int>(w.size()),
                        out.data(), size, nullptr, nullptr);
  return out;
}

std::wstring ExePath() {
  wchar_t path[MAX_PATH];
  const DWORD len = ::GetModuleFileNameW(nullptr, path, MAX_PATH);
  return std::wstring(path, len);
}

std::wstring ModuleDirectory() {
  std::wstring dir = ExePath();
  const size_t slash = dir.find_last_of(L"\\/");
  return slash == std::wstring::npos ? dir : dir.substr(0, slash);
}

std::wstring AppName() {
  std::wstring name = ExePath();
  const size_t slash = name.find_last_of(L"\\/");
  if (slash != std::wstring::npos) name = name.substr(slash + 1);
  const size_t dot = name.find_last_of(L'.');
  if (dot != std::wstring::npos) name = name.substr(0, dot);
  return name.empty() ? L"BetterChromium" : name;
}

// Unique per installed executable, so two different apps never collide.
std::wstring InstanceName() {
  const std::wstring exe = ExePath();
  const size_t hash = std::hash<std::wstring>{}(exe);
  return L"BetterChromiumCef-" + AppName() + L"-" + std::to_wstring(hash);
}

std::string ArgsListJson(const std::vector<std::string>& items) {
  std::string out = "[";
  for (size_t i = 0; i < items.size(); ++i) {
    if (i) out += ",";
    out += bcef::JsonQuote(items[i]);
  }
  return out + "]";
}

// URLs (and .html files) passed on the command line, e.g. by Windows when the
// app is the default browser.
std::vector<std::string> UrlsFromCommandLine() {
  std::vector<std::string> urls;
  int argc = 0;
  LPWSTR* argv = ::CommandLineToArgvW(::GetCommandLineW(), &argc);
  if (!argv) return urls;
  for (int i = 1; i < argc; ++i) {
    std::wstring arg = argv[i];
    std::wstring lower = arg;
    std::transform(lower.begin(), lower.end(), lower.begin(), ::towlower);
    if (lower.rfind(L"http://", 0) == 0 || lower.rfind(L"https://", 0) == 0 ||
        lower.rfind(L"file:", 0) == 0) {
      urls.push_back(WideToUtf8(arg));
    } else if ((lower.size() > 5 && lower.substr(lower.size() - 5) == L".html") ||
               (lower.size() > 4 && lower.substr(lower.size() - 4) == L".htm")) {
      std::wstring path = arg;
      std::replace(path.begin(), path.end(), L'\\', L'/');
      urls.push_back("file:///" + WideToUtf8(path));
    }
  }
  ::LocalFree(argv);
  return urls;
}

std::vector<std::string> g_pending_urls;

// --- Passwords (Windows Credential Manager) -----------------------------------
//
// One generic credential per login: target "BetterChromium:<app>:<origin>|<user>".
// Credential Manager encrypts the secret with the user's logon credentials.

std::wstring PasswordPrefix() { return L"BetterChromium:" + AppName() + L":"; }

std::wstring PasswordTarget(const std::string& origin, const std::string& user) {
  return PasswordPrefix() + Utf8ToWide(origin) + L"|" + Utf8ToWide(user);
}

bool PasswordSave(const std::string& origin, const std::string& user,
                  const std::string& password) {
  std::wstring target = PasswordTarget(origin, user);
  std::wstring wuser = Utf8ToWide(user);
  CREDENTIALW cred{};
  cred.Type = CRED_TYPE_GENERIC;
  cred.TargetName = target.data();
  cred.UserName = wuser.data();
  cred.CredentialBlobSize = static_cast<DWORD>(password.size());
  cred.CredentialBlob =
      reinterpret_cast<LPBYTE>(const_cast<char*>(password.data()));
  cred.Persist = CRED_PERSIST_LOCAL_MACHINE;
  return ::CredWriteW(&cred, 0) == TRUE;
}

double FileTimeToEpoch(const FILETIME& ft) {
  ULARGE_INTEGER v;
  v.LowPart = ft.dwLowDateTime;
  v.HighPart = ft.dwHighDateTime;
  // 100ns ticks since 1601-01-01 -> seconds since 1970-01-01.
  return (static_cast<double>(v.QuadPart) - 116444736000000000.0) / 1e7;
}

std::string PasswordList(const std::string& origin_filter) {
  DWORD count = 0;
  PCREDENTIALW* creds = nullptr;
  const std::wstring filter = PasswordPrefix() + L"*";
  std::string out = "[";
  bool first = true;
  if (::CredEnumerateW(filter.c_str(), 0, &count, &creds)) {
    const std::wstring prefix = PasswordPrefix();
    for (DWORD i = 0; i < count; ++i) {
      std::wstring rest = std::wstring(creds[i]->TargetName).substr(prefix.size());
      const size_t bar = rest.find(L'|');
      if (bar == std::wstring::npos) continue;
      const std::string origin = WideToUtf8(rest.substr(0, bar));
      if (!origin_filter.empty() && origin != origin_filter) continue;
      const double modified = FileTimeToEpoch(creds[i]->LastWritten);
      if (!first) out += ",";
      first = false;
      out += bcef::Json()
                 .Str("origin", origin)
                 .Str("username", WideToUtf8(rest.substr(bar + 1)))
                 .Num("created", modified)
                 .Num("modified", modified)
                 .Build();
    }
    ::CredFree(creds);
  }
  return out + "]";
}

bool PasswordGet(const std::string& origin, const std::string& user,
                 std::string* password) {
  PCREDENTIALW cred = nullptr;
  if (!::CredReadW(PasswordTarget(origin, user).c_str(), CRED_TYPE_GENERIC, 0,
                   &cred)) {
    return false;
  }
  password->assign(reinterpret_cast<const char*>(cred->CredentialBlob),
                   cred->CredentialBlobSize);
  ::CredFree(cred);
  return true;
}

void PasswordDelete(const std::string& origin, const std::string& user) {
  ::CredDeleteW(PasswordTarget(origin, user).c_str(), CRED_TYPE_GENERIC, 0);
}

// --- Default browser registration ---------------------------------------------

std::wstring ProgId() {
  std::wstring id = AppName() + L"URL";
  if (id.size() > 39) id = id.substr(0, 39);
  return id;
}

bool SetRegString(HKEY root, const std::wstring& key, const wchar_t* name,
                  const std::wstring& value) {
  return ::RegSetKeyValueW(root, key.c_str(), name, REG_SZ, value.c_str(),
                           static_cast<DWORD>((value.size() + 1) *
                                              sizeof(wchar_t))) == ERROR_SUCCESS;
}

// Registers the app as a browser candidate (per user) and opens the Default
// apps settings page. Windows 10+ only lets the user make the final choice.
bool RegisterAsBrowserAndOpenSettings() {
  const std::wstring app = AppName();
  const std::wstring exe = ExePath();
  const std::wstring prog = ProgId();
  const std::wstring open_cmd = L"\"" + exe + L"\" \"%1\"";
  const std::wstring icon = exe + L",0";
  const std::wstring classes = L"Software\\Classes\\" + prog;
  const std::wstring client = L"Software\\Clients\\StartMenuInternet\\" + app;
  const std::wstring caps = client + L"\\Capabilities";
  bool ok = true;
  ok &= SetRegString(HKEY_CURRENT_USER, classes, nullptr, app + L" Document");
  ok &= SetRegString(HKEY_CURRENT_USER, classes, L"URL Protocol", L"");
  ok &= SetRegString(HKEY_CURRENT_USER, classes + L"\\DefaultIcon", nullptr, icon);
  ok &= SetRegString(HKEY_CURRENT_USER, classes + L"\\shell\\open\\command",
                     nullptr, open_cmd);
  ok &= SetRegString(HKEY_CURRENT_USER, client, nullptr, app);
  ok &= SetRegString(HKEY_CURRENT_USER, client + L"\\DefaultIcon", nullptr, icon);
  ok &= SetRegString(HKEY_CURRENT_USER, client + L"\\shell\\open\\command",
                     nullptr, L"\"" + exe + L"\"");
  ok &= SetRegString(HKEY_CURRENT_USER, caps, L"ApplicationName", app);
  ok &= SetRegString(HKEY_CURRENT_USER, caps, L"ApplicationDescription",
                     app + L" web browser");
  ok &= SetRegString(HKEY_CURRENT_USER, caps, L"ApplicationIcon", icon);
  for (const wchar_t* scheme : {L"http", L"https"}) {
    ok &= SetRegString(HKEY_CURRENT_USER, caps + L"\\URLAssociations", scheme, prog);
  }
  for (const wchar_t* ext : {L".html", L".htm", L".xhtml"}) {
    ok &= SetRegString(HKEY_CURRENT_USER, caps + L"\\FileAssociations", ext, prog);
  }
  ok &= SetRegString(HKEY_CURRENT_USER, L"Software\\RegisteredApplications",
                     app.c_str(), caps);
  ::SHChangeNotify(SHCNE_ASSOCCHANGED, SHCNF_IDLIST, nullptr, nullptr);
  const std::wstring settings =
      L"ms-settings:defaultapps?registeredAppUser=" + app;
  ::ShellExecuteW(nullptr, L"open", settings.c_str(), nullptr, nullptr,
                  SW_SHOWNORMAL);
  return ok;
}

bool IsDefaultBrowser() {
  wchar_t value[256];
  DWORD size = sizeof(value);
  if (::RegGetValueW(HKEY_CURRENT_USER,
                     L"Software\\Microsoft\\Windows\\Shell\\Associations\\"
                     L"UrlAssociations\\https\\UserChoice",
                     L"ProgId", RRF_RT_REG_SZ, nullptr, value,
                     &size) != ERROR_SUCCESS) {
    return false;
  }
  return ProgId() == value;
}

// --- Texture ------------------------------------------------------------------

struct PixelBufferState {
  std::mutex mutex;
  std::vector<uint8_t> rgba;
  FlutterDesktopPixelBuffer buffer{};
};

class WinFrameSink : public bcef::FrameSink {
 public:
  explicit WinFrameSink(flutter::TextureRegistrar* registrar)
      : registrar_(registrar), state_(std::make_shared<PixelBufferState>()) {
    std::weak_ptr<PixelBufferState> weak = state_;
    texture_ = std::make_unique<flutter::TextureVariant>(
        flutter::PixelBufferTexture([weak](size_t, size_t)
                                        -> const FlutterDesktopPixelBuffer* {
          auto state = weak.lock();
          if (!state) return nullptr;
          state->mutex.lock();
          if (state->rgba.empty()) {
            state->mutex.unlock();
            return nullptr;
          }
          state->buffer.buffer = state->rgba.data();
          // Unlocked by Flutter once the frame has been uploaded.
          state->buffer.release_context = state.get();
          state->buffer.release_callback = [](void* ctx) {
            static_cast<PixelBufferState*>(ctx)->mutex.unlock();
          };
          return &state->buffer;
        }));
    texture_id_ = registrar_->RegisterTexture(texture_.get());
  }

  ~WinFrameSink() override {
    // Keep the texture object and its state alive until Flutter confirms the
    // unregistration on the raster thread.
    auto texture = std::shared_ptr<flutter::TextureVariant>(std::move(texture_));
    auto state = state_;
    registrar_->UnregisterTexture(texture_id_, [texture, state]() {});
  }

  int64_t texture_id() const override { return texture_id_; }

  void PushFrame(const void* bgra, int width, int height) override {
    {
      std::lock_guard<std::mutex> guard(state_->mutex);
      const size_t count = static_cast<size_t>(width) * height;
      state_->rgba.resize(count * 4);
      const uint8_t* src = static_cast<const uint8_t*>(bgra);
      uint8_t* dst = state_->rgba.data();
      for (size_t i = 0; i < count; ++i) {
        dst[0] = src[2];
        dst[1] = src[1];
        dst[2] = src[0];
        dst[3] = src[3];
        src += 4;
        dst += 4;
      }
      state_->buffer.width = static_cast<size_t>(width);
      state_->buffer.height = static_cast<size_t>(height);
    }
    registrar_->MarkTextureFrameAvailable(texture_id_);
  }

 private:
  flutter::TextureRegistrar* registrar_;
  std::shared_ptr<PixelBufferState> state_;
  std::unique_ptr<flutter::TextureVariant> texture_;
  int64_t texture_id_ = -1;
};

// --- Responder ---------------------------------------------------------------

class WinResponder : public bcef::Responder {
 public:
  explicit WinResponder(
      std::unique_ptr<flutter::MethodResult<EncodableValue>> result)
      : result_(std::move(result)) {}
  ~WinResponder() override {
    if (result_) result_->Error("dropped", "No reply");
  }
  void Success(const std::string& raw_json) override {
    if (!result_) return;
    result_->Success(EncodableValue(raw_json));
    result_.reset();
  }
  void Error(const std::string& code, const std::string& message) override {
    if (!result_) return;
    result_->Error(code, message);
    result_.reset();
  }

 private:
  std::unique_ptr<flutter::MethodResult<EncodableValue>> result_;
};

// --- Platform ----------------------------------------------------------------

class WinPlatform;
std::vector<WinPlatform*> g_platforms;
bool g_instance_window_named = false;

class WinPlatform : public bcef::Platform {
 public:
  WinPlatform(flutter::PluginRegistrarWindows* registrar,
              flutter::MethodChannel<EncodableValue>* channel)
      : registrar_(registrar), channel_(channel) {
    WNDCLASSEXW wc{};
    wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = &WinPlatform::WndProc;
    wc.hInstance = ::GetModuleHandleW(nullptr);
    wc.lpszClassName = kPumpWindowClass;
    ::RegisterClassExW(&wc);
    // The first window's pump window is named so a second app instance can
    // find it and forward its URLs.
    const std::wstring title = g_instance_window_named ? L"" : InstanceName();
    g_instance_window_named = true;
    pump_window_ = ::CreateWindowExW(0, kPumpWindowClass, title.c_str(), 0, 0,
                                     0, 0, 0, HWND_MESSAGE, nullptr,
                                     wc.hInstance, nullptr);
    g_platforms.push_back(this);
  }

  ~WinPlatform() override {
    g_platforms.erase(std::remove(g_platforms.begin(), g_platforms.end(), this),
                      g_platforms.end());
    if (pump_window_) ::DestroyWindow(pump_window_);
  }

  void OnBecamePumpOwner() override {
    if (pump_window_) ::SetTimer(pump_window_, kFallbackTimerId, 33, nullptr);
  }

  void ScheduleMessagePumpWork(int64_t delay_ms) override {
    // Thread-safe: only posts a message to the platform thread.
    if (pump_window_) {
      ::PostMessageW(pump_window_, kScheduleWorkMessage, 0,
                     static_cast<LPARAM>(delay_ms));
    }
  }

  void EmitEvent(const std::string& json) override {
    channel_->InvokeMethod("event", std::make_unique<EncodableValue>(json));
  }

  std::unique_ptr<bcef::FrameSink> CreateFrameSink() override {
    return std::make_unique<WinFrameSink>(registrar_->texture_registrar());
  }

  CefWindowHandle GetParentWindowHandle() override {
    HWND root = TopLevelWindow();
    return root;
  }

  std::string GetSubprocessPath() override {
    return WideToUtf8(ModuleDirectory() + L"\\better_chromium_cef_helper.exe");
  }

  HWND TopLevelWindow() {
    flutter::FlutterView* view = registrar_->GetView();
    if (!view) return nullptr;
    HWND child = view->GetNativeWindow();
    HWND root = ::GetAncestor(child, GA_ROOT);
    return root ? root : child;
  }

 private:
  static LRESULT CALLBACK WndProc(HWND hwnd, UINT message, WPARAM wparam,
                                  LPARAM lparam) {
    switch (message) {
      case kScheduleWorkMessage: {
        const int64_t delay_ms = static_cast<int64_t>(lparam);
        ::KillTimer(hwnd, kPumpTimerId);
        if (delay_ms <= 0) {
          bcef::Engine::Get()->DoMessageLoopWork();
        } else {
          ::SetTimer(hwnd, kPumpTimerId,
                     static_cast<UINT>(delay_ms > 0x7fffffff ? 0x7fffffff
                                                             : delay_ms),
                     nullptr);
        }
        return 0;
      }
      case WM_TIMER:
        if (wparam == kPumpTimerId) ::KillTimer(hwnd, kPumpTimerId);
        bcef::Engine::Get()->DoMessageLoopWork();
        return 0;
      case WM_COPYDATA: {
        // Another launch of this app forwarded its command-line URLs.
        const auto* data = reinterpret_cast<const COPYDATASTRUCT*>(lparam);
        if (!data || data->dwData != kCopyDataOpenUrls || g_platforms.empty()) {
          return FALSE;
        }
        bcef::Engine::EnsureApiVersion();
        const std::string payload(static_cast<const char*>(data->lpData),
                                  data->cbData);
        CefRefPtr<CefValue> parsed = CefParseJSON(payload, JSON_PARSER_RFC);
        bool any = false;
        if (parsed && parsed->GetType() == VTYPE_LIST) {
          CefRefPtr<CefListValue> list = parsed->GetList();
          for (size_t i = 0; i < list->GetSize(); ++i) {
            g_pending_urls.push_back(list->GetString(i).ToString());
            any = true;
          }
        }
        WinPlatform* main = g_platforms.front();
        main->EmitEvent(any ? "{\"type\":\"openUrlsAvailable\"}"
                            : "{\"type\":\"newWindowRequested\"}");
        if (HWND top = main->TopLevelWindow()) {
          if (::IsIconic(top)) ::ShowWindow(top, SW_RESTORE);
          ::SetForegroundWindow(top);
        }
        return TRUE;
      }
    }
    return ::DefWindowProcW(hwnd, message, wparam, lparam);
  }

  flutter::PluginRegistrarWindows* registrar_;
  flutter::MethodChannel<EncodableValue>* channel_;
  HWND pump_window_ = nullptr;
};

// If another instance of this exact executable is running, hand it our URLs
// and exit. Chromium's profile lock would make this process fail anyway.
void ForwardToRunningInstanceOrClaim() {
  static HANDLE mutex = nullptr;
  if (mutex) return;
  const std::wstring name = L"Local\\" + InstanceName();
  mutex = ::CreateMutexW(nullptr, TRUE, name.c_str());
  if (::GetLastError() != ERROR_ALREADY_EXISTS) return;
  HWND target = nullptr;
  for (int attempt = 0; attempt < 50 && !target; ++attempt) {
    target = ::FindWindowExW(HWND_MESSAGE, nullptr, kPumpWindowClass,
                             InstanceName().c_str());
    if (!target) ::Sleep(100);
  }
  if (!target) return;  // The other instance is still starting; carry on.
  const std::string payload = ArgsListJson(UrlsFromCommandLine());
  COPYDATASTRUCT data{};
  data.dwData = kCopyDataOpenUrls;
  data.cbData = static_cast<DWORD>(payload.size());
  data.lpData = const_cast<char*>(payload.data());
  ::AllowSetForegroundWindow(ASFW_ANY);
  DWORD_PTR ignored = 0;
  ::SendMessageTimeoutW(target, WM_COPYDATA, 0, reinterpret_cast<LPARAM>(&data),
                        SMTO_ABORTIFHUNG, 5000, &ignored);
  ::ExitProcess(0);
}

// --- Plugin ------------------------------------------------------------------

class BetterChromiumCefPlugin : public flutter::Plugin {
 public:
  explicit BetterChromiumCefPlugin(flutter::PluginRegistrarWindows* registrar) {
    channel_ = std::make_unique<flutter::MethodChannel<EncodableValue>>(
        registrar->messenger(), "better_chromium_cef",
        &flutter::StandardMethodCodec::GetInstance());
    platform_ = std::make_unique<WinPlatform>(registrar, channel_.get());
    bcef::Engine::Get()->AddPlatform(platform_.get());
    channel_->SetMethodCallHandler([this](const auto& call, auto result) {
      HandleMethodCall(call, std::move(result));
    });
  }

  ~BetterChromiumCefPlugin() override {
    bcef::Engine::Get()->RemovePlatform(platform_.get(),
                                        /*shutdown_when_last=*/true);
  }

 private:
  // Methods that never touch Chromium itself, so they work before initialize.
  bool HandlePlatformCall(const std::string& method, const std::string& args_json,
                          bcef::Responder& r) {
    if (method != "passwordSave" && method != "passwordList" &&
        method != "passwordGet" && method != "passwordDelete" &&
        method != "isDefaultBrowser" && method != "setAsDefaultBrowser" &&
        method != "takePendingUrls" && method != "broadcast") {
      return false;
    }
    bcef::Engine::EnsureApiVersion();
    CefRefPtr<CefDictionaryValue> args = bcef::ParseObject(args_json);
    const std::string origin = bcef::GetString(args, "origin");
    const std::string user = bcef::GetString(args, "username");
    if (method == "passwordSave") {
      if (PasswordSave(origin, user, bcef::GetString(args, "password"))) {
        r.Success("true");
      } else {
        r.Error("credential_error",
                "CredWrite failed (" + std::to_string(::GetLastError()) + ")");
      }
    } else if (method == "passwordList") {
      r.Success(PasswordList(origin));
    } else if (method == "passwordGet") {
      std::string secret;
      r.Success(PasswordGet(origin, user, &secret) ? bcef::JsonQuote(secret)
                                                   : "null");
    } else if (method == "passwordDelete") {
      PasswordDelete(origin, user);
      r.Success("null");
    } else if (method == "isDefaultBrowser") {
      r.Success(IsDefaultBrowser() ? "true" : "false");
    } else if (method == "setAsDefaultBrowser") {
      if (RegisterAsBrowserAndOpenSettings()) {
        r.Success("true");
      } else {
        r.Error("default_browser", "Could not write registry keys");
      }
    } else if (method == "takePendingUrls") {
      const std::string json = ArgsListJson(g_pending_urls);
      g_pending_urls.clear();
      r.Success(json);
    } else {  // broadcast
      const std::string event = bcef::Json()
                                    .Str("type", "broadcast")
                                    .Str("topic", bcef::GetString(args, "topic"))
                                    .Str("payload", bcef::GetString(args, "payload"))
                                    .Build();
      for (WinPlatform* p : g_platforms) p->EmitEvent(event);
      r.Success("null");
    }
    return true;
  }

  void HandleMethodCall(
      const flutter::MethodCall<EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
    std::string args;
    if (const auto* s = std::get_if<std::string>(call.arguments())) args = *s;
    const std::string& method = call.method_name();
    auto responder = std::make_shared<WinResponder>(std::move(result));
    if (HandlePlatformCall(method, args, *responder)) return;
    bcef::Engine::Get()->HandleMethodCall(platform_.get(), method, args,
                                          responder);
  }

  std::unique_ptr<flutter::MethodChannel<EncodableValue>> channel_;
  std::unique_ptr<WinPlatform> platform_;
};

}  // namespace

void BetterChromiumCefPluginCApiRegisterWithRegistrar(
    FlutterDesktopPluginRegistrarRef registrar) {
  if (g_platforms.empty()) {
    ForwardToRunningInstanceOrClaim();
    g_pending_urls = UrlsFromCommandLine();
  }
  flutter::PluginRegistrarWindows* cpp_registrar =
      flutter::PluginRegistrarManager::GetInstance()
          ->GetRegistrar<flutter::PluginRegistrarWindows>(registrar);
  cpp_registrar->AddPlugin(
      std::make_unique<BetterChromiumCefPlugin>(cpp_registrar));
}
