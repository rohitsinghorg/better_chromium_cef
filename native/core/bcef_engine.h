// Process-wide CEF engine: initialization, profiles (request contexts),
// cookies, browsers and the Dart method-call dispatcher.

#ifndef BETTER_CHROMIUM_CEF_CORE_BCEF_ENGINE_H_
#define BETTER_CHROMIUM_CEF_CORE_BCEF_ENGINE_H_

#include <map>
#include <memory>
#include <string>
#include <vector>

#include "include/cef_app.h"
#include "include/cef_request_context.h"
#include "bcef_browser.h"
#include "bcef_platform.h"

namespace bcef {

class Engine {
 public:
  static Engine* Get();

  // Declares the CEF API version this code was compiled against. libcef
  // rejects every API call (including CefParseJSON) until this happens.
  static void EnsureApiVersion();

  // Each Flutter engine registers its platform. The first one pumps CEF.
  void AddPlatform(Platform* platform);
  // Closes the platform's browsers (releasing their textures immediately) and
  // hands pumping to another platform. Shuts CEF down when none are left and
  // |shutdown_when_last| is set.
  void RemovePlatform(Platform* platform, bool shutdown_when_last);
  Platform* platform() const { return platform_; }
  bool initialized() const { return initialized_; }

  // Entry point for every Dart call on channel "better_chromium_cef".
  void HandleMethodCall(Platform* caller, const std::string& method,
                        const std::string& args_json,
                        std::shared_ptr<Responder> responder);

  // Sends |json| to every registered platform (all windows).
  void Broadcast(const std::string& json);

  // Runs one iteration of CEF's message loop. Platform thread only.
  void DoMessageLoopWork();

  // Force-closes every browser, drains the loop and calls CefShutdown().
  // Safe to call more than once. Called when the host app terminates.
  void Shutdown();

  // Called by BrowserClient.
  void OnBrowserClosed(int browser_id);
  const std::string& download_directory() const { return download_directory_; }
  bool context_menu_inspect() const { return context_menu_inspect_; }
  double frame_rate() const { return frame_rate_; }

 private:
  Engine() = default;

  struct Profile {
    CefRefPtr<CefRequestContext> context;
    bool persistent = true;
    bool ready = false;
    std::string proxy_json;  // pending proxy config until context is ready
    std::vector<std::shared_ptr<Responder>> waiters;
  };

  void Initialize(Platform* caller, CefRefPtr<CefDictionaryValue> args,
                  std::shared_ptr<Responder> r);
  void CreateProfile(CefRefPtr<CefDictionaryValue> args,
                     std::shared_ptr<Responder> r);
  void OnProfileReady(const std::string& profile_id);
  bool ApplyProxy(Profile& profile, CefRefPtr<CefDictionaryValue> proxy,
                  std::string* error);
  void DeleteProfile(CefRefPtr<CefDictionaryValue> args,
                     std::shared_ptr<Responder> r);
  void PreferenceCall(const std::string& method,
                      CefRefPtr<CefDictionaryValue> args,
                      std::shared_ptr<Responder> r);
  void CookieCall(const std::string& method, CefRefPtr<CefDictionaryValue> args,
                  std::shared_ptr<Responder> r);
  void CreateBrowser(Platform* caller, CefRefPtr<CefDictionaryValue> args,
                     std::shared_ptr<Responder> r);
  void BrowserCall(const std::string& method,
                   CefRefPtr<CefDictionaryValue> args,
                   std::shared_ptr<Responder> r);
  void PurgePendingProfileDeletes();

  Profile* FindProfile(const std::string& id);

  Platform* platform_ = nullptr;  // pump owner
  std::vector<Platform*> platforms_;
  bool initialized_ = false;
  bool shut_down_ = false;
  bool in_loop_work_ = false;
  int next_browser_id_ = 1;
  std::string root_cache_path_;
  std::string download_directory_;
  bool context_menu_inspect_ = true;
  double frame_rate_ = 60;
  std::map<std::string, Profile> profiles_;
  std::map<int, CefRefPtr<BrowserClient>> browsers_;
  CefRefPtr<CefApp> app_;

  friend class ProfileReadyHandler;
};

}  // namespace bcef

#endif  // BETTER_CHROMIUM_CEF_CORE_BCEF_ENGINE_H_
