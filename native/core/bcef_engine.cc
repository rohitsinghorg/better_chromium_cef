#include "bcef_engine.h"

#include <algorithm>
#include <chrono>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <functional>
#include <thread>

#include "include/cef_api_hash.h"
#include "include/cef_cookie.h"
#include "include/cef_preference.h"
#include "include/cef_task.h"
#include "include/cef_version.h"
#include "bcef_json.h"

#if defined(OS_MAC)
#include <crt_externs.h>
#endif
#if defined(OS_WIN)
#include <windows.h>
#endif

namespace bcef {

namespace {

namespace fs = std::filesystem;

constexpr char kPendingDeleteFile[] = ".bcef_pending_delete";

// Chrome-style request contexts must live directly below root_cache_path.
fs::path ProfileDir(const std::string& root, const std::string& id) {
  return PathFromUtf8(root) / ("profile-" + id);
}

// Runs |fn| on the CEF UI thread (the platform thread in this embedding).
class FunctionTask : public CefTask {
 public:
  explicit FunctionTask(std::function<void()> fn) : fn_(std::move(fn)) {}
  void Execute() override { fn_(); }

 private:
  std::function<void()> fn_;
  IMPLEMENT_REFCOUNTING(FunctionTask);
};

void RunOnUi(std::function<void()> fn) {
  if (CefCurrentlyOn(TID_UI)) {
    fn();
  } else {
    CefPostTask(TID_UI, new FunctionTask(std::move(fn)));
  }
}

bool IsValidProfileId(const std::string& id) {
  if (id.empty() || id.size() > 64) return false;
  for (char c : id) {
    const bool ok = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                    (c >= '0' && c <= '9') || c == '_' || c == '-';
    if (!ok) return false;
  }
  return true;
}

cef_log_severity_t ParseSeverity(const std::string& s) {
  if (s == "verbose") return LOGSEVERITY_VERBOSE;
  if (s == "info") return LOGSEVERITY_INFO;
  if (s == "error") return LOGSEVERITY_ERROR;
  if (s == "fatal") return LOGSEVERITY_FATAL;
  if (s == "disable") return LOGSEVERITY_DISABLE;
  return LOGSEVERITY_WARNING;
}

double BaseTimeToEpochSeconds(const cef_basetime_t& t) {
  cef_time_t ct;
  double out = 0;
  if (cef_time_from_basetime(t, &ct) && cef_time_to_doublet(&ct, &out)) {
    return out;
  }
  return 0;
}

const char* SameSiteName(cef_cookie_same_site_t s) {
  switch (s) {
    case CEF_COOKIE_SAME_SITE_NO_RESTRICTION:
      return "none";
    case CEF_COOKIE_SAME_SITE_LAX_MODE:
      return "lax";
    case CEF_COOKIE_SAME_SITE_STRICT_MODE:
      return "strict";
    default:
      return "unspecified";
  }
}

std::string CookieJson(const CefCookie& c) {
  Json j;
  j.Str("name", CefString(&c.name).ToString())
      .Str("value", CefString(&c.value).ToString())
      .Str("domain", CefString(&c.domain).ToString())
      .Str("path", CefString(&c.path).ToString())
      .Bool("secure", c.secure != 0)
      .Bool("httpOnly", c.httponly != 0)
      .Str("sameSite", SameSiteName(c.same_site))
      .Num("creation", BaseTimeToEpochSeconds(c.creation))
      .Num("lastAccess", BaseTimeToEpochSeconds(c.last_access));
  if (c.has_expires) {
    j.Num("expires", BaseTimeToEpochSeconds(c.expires));
  } else {
    j.Null("expires");
  }
  return j.Build();
}

class CookieCollector : public CefCookieVisitor {
 public:
  explicit CookieCollector(std::shared_ptr<Responder> r) : r_(std::move(r)) {}
  ~CookieCollector() override {
    // The visitor is released once visiting is finished (also when there
    // were no cookies at all), which may happen off the UI thread.
    auto r = r_;
    auto body = "[" + items_ + "]";
    RunOnUi([r, body]() { r->Success(body); });
  }
  bool Visit(const CefCookie& cookie, int count, int total,
             bool& delete_cookie) override {
    if (!items_.empty()) items_.push_back(',');
    items_ += CookieJson(cookie);
    return true;
  }

 private:
  std::shared_ptr<Responder> r_;
  std::string items_;
  IMPLEMENT_REFCOUNTING(CookieCollector);
};

class SetCookieDone : public CefSetCookieCallback {
 public:
  explicit SetCookieDone(std::shared_ptr<Responder> r) : r_(std::move(r)) {}
  void OnComplete(bool success) override {
    auto r = r_;
    RunOnUi([r, success]() { r->Success(success ? "true" : "false"); });
  }

 private:
  std::shared_ptr<Responder> r_;
  IMPLEMENT_REFCOUNTING(SetCookieDone);
};

class DeleteCookiesDone : public CefDeleteCookiesCallback {
 public:
  explicit DeleteCookiesDone(std::shared_ptr<Responder> r)
      : r_(std::move(r)) {}
  void OnComplete(int num_deleted) override {
    auto r = r_;
    RunOnUi([r, num_deleted]() { r->Success(std::to_string(num_deleted)); });
  }

 private:
  std::shared_ptr<Responder> r_;
  IMPLEMENT_REFCOUNTING(DeleteCookiesDone);
};

class CompletionDone : public CefCompletionCallback {
 public:
  explicit CompletionDone(std::shared_ptr<Responder> r) : r_(std::move(r)) {}
  void OnComplete() override {
    auto r = r_;
    RunOnUi([r]() { r->Success("null"); });
  }

 private:
  std::shared_ptr<Responder> r_;
  IMPLEMENT_REFCOUNTING(CompletionDone);
};

class PdfDone : public CefPdfPrintCallback {
 public:
  explicit PdfDone(std::shared_ptr<Responder> r) : r_(std::move(r)) {}
  void OnPdfPrintFinished(const CefString& path, bool ok) override {
    auto r = r_;
    auto body = Json().Str("path", path).Bool("ok", ok).Build();
    RunOnUi([r, body]() { r->Success(body); });
  }

 private:
  std::shared_ptr<Responder> r_;
  IMPLEMENT_REFCOUNTING(PdfDone);
};

class BcefApp : public CefApp, public CefBrowserProcessHandler {
 public:
  explicit BcefApp(std::vector<std::pair<std::string, std::string>> switches)
      : switches_(std::move(switches)) {}

  CefRefPtr<CefBrowserProcessHandler> GetBrowserProcessHandler() override {
    return this;
  }

  void OnBeforeCommandLineProcessing(
      const CefString& process_type,
      CefRefPtr<CefCommandLine> command_line) override {
    if (!process_type.empty()) return;
    for (const auto& sw : switches_) {
      if (sw.second.empty()) {
        command_line->AppendSwitch(sw.first);
      } else {
        command_line->AppendSwitchWithValue(sw.first, sw.second);
      }
    }
  }

  void OnScheduleMessagePumpWork(int64_t delay_ms) override {
    if (Platform* p = Engine::Get()->platform()) {
      p->ScheduleMessagePumpWork(delay_ms);
    }
  }

 private:
  std::vector<std::pair<std::string, std::string>> switches_;
  IMPLEMENT_REFCOUNTING(BcefApp);
};

}  // namespace

class ProfileReadyHandler : public CefRequestContextHandler {
 public:
  explicit ProfileReadyHandler(std::string id) : id_(std::move(id)) {}
  void OnRequestContextInitialized(
      CefRefPtr<CefRequestContext> request_context) override {
    auto id = id_;
    RunOnUi([id]() { Engine::Get()->OnProfileReady(id); });
  }

 private:
  std::string id_;
  IMPLEMENT_REFCOUNTING(ProfileReadyHandler);
};

void Engine::EnsureApiVersion() {
  static const bool configured = cef_api_hash(CEF_API_VERSION, 0) != nullptr;
  (void)configured;
}

Engine* Engine::Get() {
  static Engine* instance = new Engine();
  return instance;
}

void Engine::AddPlatform(Platform* platform) {
  platforms_.push_back(platform);
  if (!platform_) platform_ = platform;
  if (platform_ == platform && initialized_) platform->OnBecamePumpOwner();
}

void Engine::RemovePlatform(Platform* platform, bool shutdown_when_last) {
  // Collect first: closing a browser can erase it from |browsers_|.
  std::vector<CefRefPtr<BrowserClient>> owned;
  for (auto& entry : browsers_) {
    if (entry.second->owner() == platform) owned.push_back(entry.second);
  }
  for (auto& client : owned) client->DetachOwner();
  platforms_.erase(std::remove(platforms_.begin(), platforms_.end(), platform),
                   platforms_.end());
  if (platform_ == platform) {
    platform_ = platforms_.empty() ? nullptr : platforms_.front();
    if (platform_ && initialized_) platform_->OnBecamePumpOwner();
  }
  if (platforms_.empty() && shutdown_when_last) Shutdown();
}

void Engine::Broadcast(const std::string& json) {
  for (Platform* p : platforms_) p->EmitEvent(json);
}

void Engine::DoMessageLoopWork() {
  if (!initialized_ || shut_down_ || in_loop_work_) return;
  in_loop_work_ = true;
  CefDoMessageLoopWork();
  in_loop_work_ = false;
}

Engine::Profile* Engine::FindProfile(const std::string& id) {
  auto it = profiles_.find(id);
  return it == profiles_.end() ? nullptr : &it->second;
}

void Engine::HandleMethodCall(Platform* caller, const std::string& method,
                              const std::string& args_json,
                              std::shared_ptr<Responder> r) {
  // CefInitialize() would declare the API version, but the arguments of
  // "initialize" itself are parsed with CefParseJSON first.
  EnsureApiVersion();
  CefRefPtr<CefDictionaryValue> args = ParseObject(args_json);
  if (method == "initialize") {
    Initialize(caller, args, r);
    return;
  }
  if (method == "isInitialized") {
    r->Success(initialized_ && !shut_down_ ? "true" : "false");
    return;
  }
  if (!initialized_ || shut_down_) {
    r->Error("not_initialized",
             shut_down_ ? "CEF was shut down and cannot be restarted in this "
                          "process"
                        : "Call BetterChromium.initialize() first");
    return;
  }
  if (method == "shutdown") {
    Shutdown();
    r->Success("null");
  } else if (method == "createProfile") {
    CreateProfile(args, r);
  } else if (method == "setProxy") {
    Profile* p = FindProfile(GetString(args, "profileId"));
    if (!p) return r->Error("no_profile", "Unknown profile");
    CefRefPtr<CefDictionaryValue> proxy = GetDict(args, "proxy");
    if (!proxy) return r->Error("bad_args", "Missing proxy");
    if (!p->ready) {
      CefRefPtr<CefValue> v = CefValue::Create();
      v->SetDictionary(proxy->Copy(false));
      p->proxy_json = CefWriteJSON(v, JSON_WRITER_DEFAULT).ToString();
      return r->Success("null");
    }
    std::string error;
    if (!ApplyProxy(*p, proxy, &error)) return r->Error("proxy_error", error);
    r->Success("null");
  } else if (method == "setPreference" || method == "getPreference") {
    PreferenceCall(method, args, r);
  } else if (method == "deleteProfile") {
    DeleteProfile(args, r);
  } else if (method == "getCookies" || method == "setCookie" ||
             method == "deleteCookies" || method == "flushCookies") {
    CookieCall(method, args, r);
  } else if (method == "createBrowser") {
    CreateBrowser(caller, args, r);
  } else if (method == "broadcast") {
    Broadcast(Json()
                  .Str("type", "broadcast")
                  .Str("topic", GetString(args, "topic"))
                  .Str("payload", GetString(args, "payload"))
                  .Build());
    r->Success("null");
  } else {
    BrowserCall(method, args, r);
  }
}

void Engine::PurgePendingProfileDeletes() {
  const fs::path root = PathFromUtf8(root_cache_path_);
  const fs::path marker = root / kPendingDeleteFile;
  std::ifstream in(marker);
  if (!in) return;
  std::string id;
  std::error_code ec;
  while (std::getline(in, id)) {
    if (IsValidProfileId(id)) fs::remove_all(ProfileDir(root_cache_path_, id), ec);
  }
  in.close();
  fs::remove(marker, ec);
}

void Engine::Initialize(Platform* caller, CefRefPtr<CefDictionaryValue> args,
                        std::shared_ptr<Responder> r) {
  char chromium[64];
  std::snprintf(chromium, sizeof(chromium), "%d.%d.%d.%d",
                CHROME_VERSION_MAJOR, CHROME_VERSION_MINOR,
                CHROME_VERSION_BUILD, CHROME_VERSION_PATCH);
  const std::string versions = Json()
                                   .Str("cefVersion", CEF_VERSION)
                                   .Str("chromiumVersion", chromium)
                                   .Build();
  if (shut_down_) {
    r->Error("shut_down", "CEF cannot be re-initialized in the same process");
    return;
  }
  if (initialized_) {
    r->Success(versions);
    return;
  }
  if (!platform_ || !caller) {
    r->Error("no_platform", "Native platform not registered");
    return;
  }

  root_cache_path_ = GetString(args, "rootCachePath");
  if (root_cache_path_.empty()) {
    r->Error("bad_args", "rootCachePath is required");
    return;
  }
  std::error_code ec;
  fs::create_directories(PathFromUtf8(root_cache_path_), ec);
  PurgePendingProfileDeletes();

  download_directory_ = GetString(args, "downloadDirectory");
  context_menu_inspect_ = GetBool(args, "contextMenuInspect", true);
  frame_rate_ = GetDouble(args, "frameRate", 60);

  std::vector<std::pair<std::string, std::string>> switches;
  if (CefRefPtr<CefDictionaryValue> sw = GetDict(args, "switches")) {
    CefDictionaryValue::KeyList keys;
    sw->GetKeys(keys);
    for (const auto& key : keys) {
      const std::string k = key.ToString();
      switches.emplace_back(k, GetString(sw, k.c_str()));
    }
  }
  app_ = new BcefApp(std::move(switches));

  CefSettings settings;
  settings.no_sandbox = true;
  settings.windowless_rendering_enabled = true;
  settings.external_message_pump = true;
  settings.multi_threaded_message_loop = false;
  settings.persist_session_cookies = GetBool(args, "persistSessionCookies");
  settings.log_severity = ParseSeverity(GetString(args, "logSeverity"));
  settings.remote_debugging_port =
      static_cast<int>(GetInt(args, "remoteDebuggingPort", 0));
  settings.background_color =
      static_cast<cef_color_t>(GetInt(args, "backgroundColor", 0xFFFFFFFF));
  CefString(&settings.root_cache_path).FromString(root_cache_path_);
  const std::string user_agent = GetString(args, "userAgent");
  if (!user_agent.empty()) {
    CefString(&settings.user_agent).FromString(user_agent);
  }
  const std::string locale = GetString(args, "locale");
  if (!locale.empty()) CefString(&settings.locale).FromString(locale);
  const std::string languages = GetString(args, "acceptLanguages");
  if (!languages.empty()) {
    CefString(&settings.accept_language_list).FromString(languages);
  }
  const std::string log_file = GetString(args, "logFile");
  if (!log_file.empty()) CefString(&settings.log_file).FromString(log_file);
  const std::string subprocess = caller->GetSubprocessPath();
  if (!subprocess.empty()) {
    CefString(&settings.browser_subprocess_path).FromString(subprocess);
  }

#if defined(OS_MAC)
  CefMainArgs main_args(*_NSGetArgc(), *_NSGetArgv());
#elif defined(OS_WIN)
  CefMainArgs main_args(::GetModuleHandle(nullptr));
#else
  CefMainArgs main_args;
#endif

  if (!CefInitialize(main_args, settings, app_, nullptr)) {
    r->Error("init_failed", "CefInitialize failed (exit code " +
                                std::to_string(CefGetExitCode()) +
                                "). Is another instance using the same "
                                "rootCachePath?");
    return;
  }
  initialized_ = true;
  platform_->OnBecamePumpOwner();
  r->Success(versions);
}

void Engine::CreateProfile(CefRefPtr<CefDictionaryValue> args,
                           std::shared_ptr<Responder> r) {
  const std::string id = GetString(args, "profileId");
  if (!IsValidProfileId(id)) {
    r->Error("bad_args", "profileId must match [A-Za-z0-9_-]{1,64}");
    return;
  }
  if (Profile* existing = FindProfile(id)) {
    if (existing->ready) {
      r->Success(Json().Str("profileId", id).Build());
    } else {
      existing->waiters.push_back(r);
    }
    return;
  }
  Profile& profile = profiles_[id];
  profile.persistent = GetBool(args, "persistent", true);
  profile.waiters.push_back(r);
  if (CefRefPtr<CefDictionaryValue> proxy = GetDict(args, "proxy")) {
    CefRefPtr<CefValue> v = CefValue::Create();
    v->SetDictionary(proxy->Copy(false));
    profile.proxy_json = CefWriteJSON(v, JSON_WRITER_DEFAULT).ToString();
  }

  CefRequestContextSettings rs;
  if (profile.persistent) {
    const fs::path dir = ProfileDir(root_cache_path_, id);
    std::error_code ec;
    fs::create_directories(dir, ec);
    CefString(&rs.cache_path).FromString(PathToUtf8(dir));
    rs.persist_session_cookies = GetBool(args, "persistSessionCookies", true);
  }
  const std::string languages = GetString(args, "acceptLanguages");
  if (!languages.empty()) {
    CefString(&rs.accept_language_list).FromString(languages);
  }
  profile.context =
      CefRequestContext::CreateContext(rs, new ProfileReadyHandler(id));
}

void Engine::OnProfileReady(const std::string& profile_id) {
  Profile* p = FindProfile(profile_id);
  if (!p || p->ready) return;
  p->ready = true;
  std::string proxy_error;
  if (!p->proxy_json.empty()) {
    CefRefPtr<CefDictionaryValue> proxy = ParseObject(p->proxy_json);
    p->proxy_json.clear();
    ApplyProxy(*p, proxy, &proxy_error);
  }
  auto waiters = std::move(p->waiters);
  p->waiters.clear();
  const std::string body = Json()
                               .Str("profileId", profile_id)
                               .Str("proxyError", proxy_error)
                               .Build();
  for (auto& w : waiters) w->Success(body);
}

bool Engine::ApplyProxy(Profile& profile, CefRefPtr<CefDictionaryValue> proxy,
                        std::string* error) {
  CefRefPtr<CefValue> value = CefValue::Create();
  value->SetDictionary(proxy->Copy(false));
  CefString err;
  if (!profile.context->SetPreference("proxy", value, err)) {
    *error = err.ToString();
    return false;
  }
  return true;
}

void Engine::PreferenceCall(const std::string& method,
                            CefRefPtr<CefDictionaryValue> args,
                            std::shared_ptr<Responder> r) {
  // No profileId: browser-wide ("local state") preferences, e.g. DNS.
  // With profileId: that profile's preferences, e.g. WebRTC policy.
  CefRefPtr<CefPreferenceManager> manager;
  const std::string profile_id = GetString(args, "profileId");
  if (profile_id.empty()) {
    manager = CefPreferenceManager::GetGlobalPreferenceManager();
  } else if (Profile* p = FindProfile(profile_id)) {
    if (!p->ready) {
      r->Error("no_profile", "Profile is not ready yet");
      return;
    }
    manager = p->context;
  } else {
    r->Error("no_profile", "Unknown profile " + profile_id);
    return;
  }
  const std::string name = GetString(args, "name");
  if (!manager || !manager->HasPreference(name)) {
    r->Error("unknown_preference", "Chromium has no preference named " + name);
    return;
  }
  if (method == "getPreference") {
    CefRefPtr<CefValue> value = manager->GetPreference(name);
    r->Success(value ? CefWriteJSON(value, JSON_WRITER_DEFAULT).ToString()
                     : "null");
    return;
  }
  CefRefPtr<CefValue> value =
      args->HasKey("value") ? args->GetValue("value")->Copy() : nullptr;
  CefString error;
  if (!manager->SetPreference(name, value, error)) {
    r->Error("preference_error", error.ToString());
    return;
  }
  r->Success("null");
}

void Engine::DeleteProfile(CefRefPtr<CefDictionaryValue> args,
                           std::shared_ptr<Responder> r) {
  const std::string id = GetString(args, "profileId");
  Profile* p = FindProfile(id);
  if (!p) {
    r->Error("no_profile", "Unknown profile");
    return;
  }
  for (const auto& entry : browsers_) {
    if (entry.second->profile_id() == id && !entry.second->closing()) {
      r->Error("in_use", "Close every tab that uses this profile first");
      return;
    }
  }
  if (CefRefPtr<CefCookieManager> cm = p->context->GetCookieManager(nullptr)) {
    cm->DeleteCookies("", "", nullptr);
  }
  if (p->persistent) {
    // The on-disk profile is still locked by Chromium; remove it on the next
    // launch before CefInitialize().
    std::ofstream out(PathFromUtf8(root_cache_path_) / kPendingDeleteFile,
                      std::ios::app);
    out << id << "\n";
  }
  profiles_.erase(id);
  r->Success("null");
}

void Engine::CookieCall(const std::string& method,
                        CefRefPtr<CefDictionaryValue> args,
                        std::shared_ptr<Responder> r) {
  Profile* p = FindProfile(GetString(args, "profileId"));
  if (!p || !p->ready) {
    r->Error("no_profile", "Unknown or uninitialized profile");
    return;
  }
  CefRefPtr<CefCookieManager> cm = p->context->GetCookieManager(nullptr);
  if (!cm) {
    r->Error("no_cookie_manager", "Cookie manager unavailable");
    return;
  }
  const std::string url = GetString(args, "url");

  if (method == "getCookies") {
    CefRefPtr<CookieCollector> visitor = new CookieCollector(r);
    const bool ok =
        url.empty()
            ? cm->VisitAllCookies(visitor)
            : cm->VisitUrlCookies(url, GetBool(args, "includeHttpOnly", true),
                                  visitor);
    if (!ok) {
      // The collector still replies (with []) when released.
    }
  } else if (method == "setCookie") {
    CefCookie cookie;
    CefString(&cookie.name).FromString(GetString(args, "name"));
    CefString(&cookie.value).FromString(GetString(args, "value"));
    CefString(&cookie.domain).FromString(GetString(args, "domain"));
    CefString(&cookie.path).FromString(GetString(args, "path", "/"));
    cookie.secure = GetBool(args, "secure");
    cookie.httponly = GetBool(args, "httpOnly");
    const std::string same_site = GetString(args, "sameSite");
    cookie.same_site = same_site == "none"     ? CEF_COOKIE_SAME_SITE_NO_RESTRICTION
                       : same_site == "lax"    ? CEF_COOKIE_SAME_SITE_LAX_MODE
                       : same_site == "strict" ? CEF_COOKIE_SAME_SITE_STRICT_MODE
                                               : CEF_COOKIE_SAME_SITE_UNSPECIFIED;
    if (Has(args, "expires")) {
      cef_time_t t;
      if (cef_time_from_doublet(GetDouble(args, "expires"), &t) &&
          cef_time_to_basetime(&t, &cookie.expires)) {
        cookie.has_expires = 1;
      }
    }
    if (!cm->SetCookie(url, cookie, new SetCookieDone(r))) {
      r->Error("bad_args", "Invalid cookie or URL");
    }
  } else if (method == "deleteCookies") {
    if (!cm->DeleteCookies(url, GetString(args, "name"),
                           new DeleteCookiesDone(r))) {
      r->Error("bad_args", "Invalid URL");
    }
  } else {
    if (!cm->FlushStore(new CompletionDone(r))) r->Success("null");
  }
}

void Engine::CreateBrowser(Platform* caller, CefRefPtr<CefDictionaryValue> args,
                           std::shared_ptr<Responder> r) {
  const std::string profile_id = GetString(args, "profileId");
  Profile* profile = FindProfile(profile_id);
  if (!profile || !profile->ready) {
    r->Error("no_profile", "Create the profile before opening tabs in it");
    return;
  }
  std::unique_ptr<FrameSink> sink = caller->CreateFrameSink();
  if (!sink) {
    r->Error("texture_error", "Could not register a Flutter texture");
    return;
  }
  const int id = next_browser_id_++;
  CefRefPtr<BrowserClient> client = new BrowserClient(
      id, profile_id, caller, std::move(sink), static_cast<int>(GetInt(args, "width", 800)),
      static_cast<int>(GetInt(args, "height", 600)),
      GetDouble(args, "scale", 1.0));
  client->SetCreateResponder(r);
  browsers_[id] = client;

  CefWindowInfo window_info;
  window_info.SetAsWindowless(caller->GetParentWindowHandle());
  const bool accelerated = client->accelerated();
  window_info.shared_texture_enabled = accelerated;
  CefBrowserSettings bs;
  // GPU frames are cheap, so allow 120 fps (ProMotion); the CPU path stays
  // at the configured rate (60 by default).
  const int64_t default_rate = accelerated && frame_rate_ <= 60
                                   ? 120
                                   : static_cast<int64_t>(frame_rate_);
  bs.windowless_frame_rate =
      static_cast<int>(GetInt(args, "frameRate", default_rate));
  bs.background_color =
      static_cast<cef_color_t>(GetInt(args, "backgroundColor", 0xFFFFFFFF));
  const std::string url = GetString(args, "url", "about:blank");
  if (!CefBrowserHost::CreateBrowser(window_info, client, url, bs, nullptr,
                                     profile->context)) {
    browsers_.erase(id);
    r->Error("create_failed", "CefBrowserHost::CreateBrowser failed");
  }
}

void Engine::BrowserCall(const std::string& method,
                         CefRefPtr<CefDictionaryValue> args,
                         std::shared_ptr<Responder> r) {
  const int id = static_cast<int>(GetInt(args, "browserId", -1));
  auto it = browsers_.find(id);
  if (it == browsers_.end()) {
    r->Error("no_browser", "Unknown browser " + std::to_string(id) +
                               " for method " + method);
    return;
  }
  CefRefPtr<BrowserClient> client = it->second;
  if (method == "closeBrowser") {
    client->Close();
    return r->Success("null");
  }
  if (method == "cdp") {
    CefRefPtr<CefDictionaryValue> params = GetDict(args, "params");
    const std::string session_id = GetString(args, "sessionId");
    if (!session_id.empty()) {
      client->SendSessionMessage(session_id, GetString(args, "method"),
                                 params ? params->Copy(false) : nullptr, r);
      return;
    }
    client->ExecuteDevToolsMethod(GetString(args, "method"),
                                  params ? params->Copy(false) : nullptr, r);
    return;
  }
  if (method == "cdpSubscribe") {
    client->SetCdpSubscriptions(GetStringList(args, "events"));
    return r->Success("null");
  }
  if (method == "resize") {
    client->Resize(static_cast<int>(GetInt(args, "width")),
                   static_cast<int>(GetInt(args, "height")),
                   GetDouble(args, "scale", 0));
    return r->Success("null");
  }
  if (method == "mouse") {
    client->SendMouse(GetString(args, "kind"), GetDouble(args, "x"),
                      GetDouble(args, "y"),
                      static_cast<int>(GetInt(args, "button")),
                      static_cast<int>(GetInt(args, "clickCount", 1)),
                      static_cast<uint32_t>(GetInt(args, "modifiers")),
                      GetDouble(args, "dx"), GetDouble(args, "dy"));
    return r->Success("null");
  }
  if (method == "jsDialogReply") {
    client->ReplyJsDialog(static_cast<int>(GetInt(args, "dialogId")),
                          GetBool(args, "accept"), GetString(args, "text"));
    return r->Success("null");
  }
  if (method == "contextMenuReply") {
    client->ReplyContextMenu(static_cast<int>(GetInt(args, "menuId")),
                             static_cast<int>(GetInt(args, "commandId", -1)));
    return r->Success("null");
  }
  if (method == "permissionReply") {
    client->ReplyPermission(static_cast<uint64_t>(GetInt(args, "promptId")),
                            GetString(args, "result"));
    return r->Success("null");
  }
  if (method == "mediaAccessReply") {
    client->ReplyMediaAccess(static_cast<int>(GetInt(args, "requestId")),
                             static_cast<uint32_t>(GetInt(args, "allowed")));
    return r->Success("null");
  }
  if (method == "downloadControl") {
    client->ControlDownload(static_cast<uint32_t>(GetInt(args, "downloadId")),
                            GetString(args, "action"));
    return r->Success("null");
  }
  if (method == "openDevTools") {
    client->ShowDevTools(static_cast<int>(GetInt(args, "x", -1)),
                         static_cast<int>(GetInt(args, "y", -1)));
    return r->Success("null");
  }

  CefRefPtr<CefBrowser> browser = client->browser();
  if (!browser) {
    r->Error("not_ready", "Browser is not ready");
    return;
  }
  CefRefPtr<CefBrowserHost> host = browser->GetHost();
  CefRefPtr<CefFrame> frame = browser->GetMainFrame();

  if (method == "loadUrl") {
    frame->LoadURL(GetString(args, "url"));
  } else if (method == "goBack") {
    browser->GoBack();
  } else if (method == "goForward") {
    browser->GoForward();
  } else if (method == "reload") {
    if (GetBool(args, "ignoreCache")) {
      browser->ReloadIgnoreCache();
    } else {
      browser->Reload();
    }
  } else if (method == "stop") {
    browser->StopLoad();
  } else if (method == "setVisible") {
    host->WasHidden(!GetBool(args, "visible", true));
  } else if (method == "setFocus") {
    host->SetFocus(GetBool(args, "focused", true));
  } else if (method == "executeJavaScript") {
    frame->ExecuteJavaScript(GetString(args, "code"),
                             GetString(args, "scriptUrl", frame->GetURL()), 0);
  } else if (method == "editCommand") {
    const std::string cmd = GetString(args, "command");
    CefRefPtr<CefFrame> target = browser->GetFocusedFrame();
    if (!target) target = frame;
    if (cmd == "copy") target->Copy();
    else if (cmd == "cut") target->Cut();
    else if (cmd == "paste") target->Paste();
    else if (cmd == "selectAll") target->SelectAll();
    else if (cmd == "undo") target->Undo();
    else if (cmd == "redo") target->Redo();
    else if (cmd == "delete") target->Delete();
  } else if (method == "closeDevTools") {
    host->CloseDevTools();
  } else if (method == "hasDevTools") {
    return r->Success(host->HasDevTools() ? "true" : "false");
  } else if (method == "find") {
    host->Find(GetString(args, "text"), GetBool(args, "forward", true),
               GetBool(args, "matchCase"), GetBool(args, "findNext"));
  } else if (method == "stopFinding") {
    host->StopFinding(GetBool(args, "clearSelection", true));
  } else if (method == "setZoomLevel") {
    host->SetZoomLevel(GetDouble(args, "level"));
  } else if (method == "getZoomLevel") {
    return r->Success(Json().Num("level", host->GetZoomLevel()).Build());
  } else if (method == "setAudioMuted") {
    host->SetAudioMuted(GetBool(args, "muted", true));
  } else if (method == "isAudioMuted") {
    return r->Success(host->IsAudioMuted() ? "true" : "false");
  } else if (method == "printToPdf") {
    CefPdfPrintSettings ps;
    ps.landscape = GetBool(args, "landscape");
    ps.print_background = GetBool(args, "printBackground", true);
    host->PrintToPDF(GetString(args, "path"), ps, new PdfDone(r));
    return;
  } else if (method == "startDownload") {
    host->StartDownload(GetString(args, "url"));
  } else if (method == "imeCommitText") {
    host->ImeCommitText(GetString(args, "text"), CefRange::InvalidRange(), 0);
  } else if (method == "imeSetComposition") {
    const std::string text = GetString(args, "text");
    std::vector<CefCompositionUnderline> underlines;
    const uint32_t len = static_cast<uint32_t>(CefString(text).length());
    host->ImeSetComposition(text, underlines, CefRange::InvalidRange(),
                            CefRange(len, len));
  } else if (method == "imeCancelComposition") {
    host->ImeCancelComposition();
  } else {
    r->Error("unknown_method", "Unknown method " + method);
    return;
  }
  r->Success("null");
}

void Engine::OnBrowserClosed(int browser_id) { browsers_.erase(browser_id); }

void Engine::Shutdown() {
  if (!initialized_ || shut_down_) return;
  // Collect first: CloseBrowser(true) can run OnBeforeClose synchronously,
  // which erases the browser from |browsers_| while we iterate.
  std::vector<CefRefPtr<BrowserClient>> open;
  for (auto& entry : browsers_) open.push_back(entry.second);
  for (auto& client : open) client->Close();
  // Pump until every browser reported OnBeforeClose (bounded to ~3s).
  for (int i = 0; i < 300 && !browsers_.empty(); ++i) {
    in_loop_work_ = true;
    CefDoMessageLoopWork();
    in_loop_work_ = false;
    std::this_thread::sleep_for(std::chrono::milliseconds(10));
  }
  browsers_.clear();
  profiles_.clear();
  shut_down_ = true;
  CefShutdown();
}

}  // namespace bcef
