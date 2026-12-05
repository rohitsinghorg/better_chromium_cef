// One windowless (off-screen rendered) Chromium browser, i.e. one tab.

#ifndef BETTER_CHROMIUM_CEF_CORE_BCEF_BROWSER_H_
#define BETTER_CHROMIUM_CEF_CORE_BCEF_BROWSER_H_

#include <cstdint>
#include <map>
#include <memory>
#include <set>
#include <string>
#include <vector>

#include "include/cef_client.h"
#include "include/cef_devtools_message_observer.h"
#include "bcef_platform.h"

namespace bcef {

class BrowserClient : public CefClient,
                      public CefRenderHandler,
                      public CefDisplayHandler,
                      public CefLifeSpanHandler,
                      public CefLoadHandler,
                      public CefDownloadHandler,
                      public CefJSDialogHandler,
                      public CefContextMenuHandler,
                      public CefPermissionHandler,
                      public CefFindHandler,
                      public CefFocusHandler,
                      public CefRequestHandler,
                      public CefDevToolsMessageObserver {
 public:
  BrowserClient(int id, std::string profile_id, Platform* owner,
                std::unique_ptr<FrameSink> sink, int width, int height,
                double scale);
  ~BrowserClient() override;

  int id() const { return id_; }
  const std::string& profile_id() const { return profile_id_; }
  int64_t texture_id() const { return sink_ ? sink_->texture_id() : -1; }
  CefRefPtr<CefBrowser> browser() const { return browser_; }
  bool closing() const { return closing_; }
  Platform* owner() const { return owner_; }
  bool accelerated() const { return sink_ && sink_->SupportsAccelerated(); }

  // The owning Flutter engine is going away: release the texture now (its
  // registrar dies with the engine), stop emitting events and close.
  void DetachOwner();

  // Reply sent once OnAfterCreated() runs.
  void SetCreateResponder(std::shared_ptr<Responder> responder) {
    create_responder_ = std::move(responder);
  }

  // --- Commands from Dart (platform thread) --------------------------------
  void Resize(int width, int height, double scale);
  void SendMouse(const std::string& kind, double x, double y, int button,
                 int click_count, uint32_t modifiers, double dx, double dy);
  void ExecuteDevToolsMethod(const std::string& method,
                             CefRefPtr<CefDictionaryValue> params,
                             std::shared_ptr<Responder> responder);
  // Sends a CDP method to a flattened child session (an out-of-process
  // iframe attached through Target.setAutoAttach).
  void SendSessionMessage(const std::string& session_id,
                          const std::string& method,
                          CefRefPtr<CefDictionaryValue> params,
                          std::shared_ptr<Responder> responder);
  void SetCdpSubscriptions(const std::vector<std::string>& events);
  void ShowDevTools(int x, int y);
  void ReplyJsDialog(int dialog_id, bool accept, const std::string& text);
  void ReplyContextMenu(int menu_id, int command_id);
  void ReplyPermission(uint64_t prompt_id, const std::string& result);
  void ReplyMediaAccess(int request_id, uint32_t allowed);
  void ControlDownload(uint32_t download_id, const std::string& action);
  void Close();

  // --- CefClient -------------------------------------------------------------
  CefRefPtr<CefRenderHandler> GetRenderHandler() override { return this; }
  CefRefPtr<CefDisplayHandler> GetDisplayHandler() override { return this; }
  CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
  CefRefPtr<CefLoadHandler> GetLoadHandler() override { return this; }
  CefRefPtr<CefDownloadHandler> GetDownloadHandler() override { return this; }
  CefRefPtr<CefJSDialogHandler> GetJSDialogHandler() override { return this; }
  CefRefPtr<CefContextMenuHandler> GetContextMenuHandler() override {
    return this;
  }
  CefRefPtr<CefPermissionHandler> GetPermissionHandler() override {
    return this;
  }
  CefRefPtr<CefFindHandler> GetFindHandler() override { return this; }
  CefRefPtr<CefFocusHandler> GetFocusHandler() override { return this; }
  CefRefPtr<CefRequestHandler> GetRequestHandler() override { return this; }

  // --- CefRenderHandler ------------------------------------------------------
  void GetViewRect(CefRefPtr<CefBrowser> browser, CefRect& rect) override;
  bool GetScreenInfo(CefRefPtr<CefBrowser> browser,
                     CefScreenInfo& screen_info) override;
  void OnPopupShow(CefRefPtr<CefBrowser> browser, bool show) override;
  void OnPopupSize(CefRefPtr<CefBrowser> browser, const CefRect& rect) override;
  void OnPaint(CefRefPtr<CefBrowser> browser, PaintElementType type,
               const RectList& dirty_rects, const void* buffer, int width,
               int height) override;
  void OnAcceleratedPaint(CefRefPtr<CefBrowser> browser, PaintElementType type,
                          const RectList& dirty_rects,
                          const CefAcceleratedPaintInfo& info) override;

  // --- CefDisplayHandler -----------------------------------------------------
  void OnAddressChange(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                       const CefString& url) override;
  void OnTitleChange(CefRefPtr<CefBrowser> browser,
                     const CefString& title) override;
  void OnFaviconURLChange(CefRefPtr<CefBrowser> browser,
                          const std::vector<CefString>& icon_urls) override;
  void OnFullscreenModeChange(CefRefPtr<CefBrowser> browser,
                              bool fullscreen) override;
  bool OnTooltip(CefRefPtr<CefBrowser> browser, CefString& text) override;
  void OnStatusMessage(CefRefPtr<CefBrowser> browser,
                       const CefString& value) override;
  bool OnConsoleMessage(CefRefPtr<CefBrowser> browser,
                        cef_log_severity_t level, const CefString& message,
                        const CefString& source, int line) override;
  void OnLoadingProgressChange(CefRefPtr<CefBrowser> browser,
                               double progress) override;
  bool OnCursorChange(CefRefPtr<CefBrowser> browser, CefCursorHandle cursor,
                      cef_cursor_type_t type,
                      const CefCursorInfo& custom_cursor_info) override;

  // --- CefLifeSpanHandler ----------------------------------------------------
  bool OnBeforePopup(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                     int popup_id, const CefString& target_url,
                     const CefString& target_frame_name,
                     cef_window_open_disposition_t target_disposition,
                     bool user_gesture, const CefPopupFeatures& popup_features,
                     CefWindowInfo& window_info, CefRefPtr<CefClient>& client,
                     CefBrowserSettings& settings,
                     CefRefPtr<CefDictionaryValue>& extra_info,
                     bool* no_javascript_access) override;
  void OnAfterCreated(CefRefPtr<CefBrowser> browser) override;
  bool DoClose(CefRefPtr<CefBrowser> browser) override;
  void OnBeforeClose(CefRefPtr<CefBrowser> browser) override;

  // --- CefLoadHandler --------------------------------------------------------
  void OnLoadingStateChange(CefRefPtr<CefBrowser> browser, bool is_loading,
                            bool can_go_back, bool can_go_forward) override;
  void OnLoadStart(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                   TransitionType transition_type) override;
  void OnLoadEnd(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                 int http_status_code) override;
  void OnLoadError(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                   ErrorCode error_code, const CefString& error_text,
                   const CefString& failed_url) override;

  // --- CefDownloadHandler ----------------------------------------------------
  bool CanDownload(CefRefPtr<CefBrowser> browser, const CefString& url,
                   const CefString& request_method) override;
  bool OnBeforeDownload(CefRefPtr<CefBrowser> browser,
                        CefRefPtr<CefDownloadItem> download_item,
                        const CefString& suggested_name,
                        CefRefPtr<CefBeforeDownloadCallback> callback) override;
  void OnDownloadUpdated(CefRefPtr<CefBrowser> browser,
                         CefRefPtr<CefDownloadItem> download_item,
                         CefRefPtr<CefDownloadItemCallback> callback) override;

  // --- CefJSDialogHandler ----------------------------------------------------
  bool OnJSDialog(CefRefPtr<CefBrowser> browser, const CefString& origin_url,
                  JSDialogType dialog_type, const CefString& message_text,
                  const CefString& default_prompt_text,
                  CefRefPtr<CefJSDialogCallback> callback,
                  bool& suppress_message) override;
  bool OnBeforeUnloadDialog(CefRefPtr<CefBrowser> browser,
                            const CefString& message_text, bool is_reload,
                            CefRefPtr<CefJSDialogCallback> callback) override;
  void OnResetDialogState(CefRefPtr<CefBrowser> browser) override;

  // --- CefContextMenuHandler -------------------------------------------------
  void OnBeforeContextMenu(CefRefPtr<CefBrowser> browser,
                           CefRefPtr<CefFrame> frame,
                           CefRefPtr<CefContextMenuParams> params,
                           CefRefPtr<CefMenuModel> model) override;
  bool RunContextMenu(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                      CefRefPtr<CefContextMenuParams> params,
                      CefRefPtr<CefMenuModel> model,
                      CefRefPtr<CefRunContextMenuCallback> callback) override;
  bool OnContextMenuCommand(CefRefPtr<CefBrowser> browser,
                            CefRefPtr<CefFrame> frame,
                            CefRefPtr<CefContextMenuParams> params,
                            int command_id, EventFlags event_flags) override;

  // --- CefPermissionHandler --------------------------------------------------
  bool OnRequestMediaAccessPermission(
      CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
      const CefString& requesting_origin, uint32_t requested_permissions,
      CefRefPtr<CefMediaAccessCallback> callback) override;
  bool OnShowPermissionPrompt(
      CefRefPtr<CefBrowser> browser, uint64_t prompt_id,
      const CefString& requesting_origin, uint32_t requested_permissions,
      CefRefPtr<CefPermissionPromptCallback> callback) override;
  void OnDismissPermissionPrompt(
      CefRefPtr<CefBrowser> browser, uint64_t prompt_id,
      cef_permission_request_result_t result) override;

  // --- CefFindHandler --------------------------------------------------------
  void OnFindResult(CefRefPtr<CefBrowser> browser, int identifier, int count,
                    const CefRect& selection_rect, int active_match_ordinal,
                    bool final_update) override;

  // --- CefFocusHandler -------------------------------------------------------
  void OnTakeFocus(CefRefPtr<CefBrowser> browser, bool next) override;

  // --- CefRequestHandler -----------------------------------------------------
  void OnRenderProcessTerminated(CefRefPtr<CefBrowser> browser,
                                 TerminationStatus status, int error_code,
                                 const CefString& error_string) override;

  // --- CefDevToolsMessageObserver ---------------------------------------------
  bool OnDevToolsMessage(CefRefPtr<CefBrowser> browser, const void* message,
                         size_t message_size) override;
  void OnDevToolsMethodResult(CefRefPtr<CefBrowser> browser, int message_id,
                              bool success, const void* result,
                              size_t result_size) override;
  void OnDevToolsEvent(CefRefPtr<CefBrowser> browser, const CefString& method,
                       const void* params, size_t params_size) override;
  void OnDevToolsAgentDetached(CefRefPtr<CefBrowser> browser) override;

 private:
  void Emit(const char* type, const std::string& extra_fields_json);
  void ComposeAndPush();
  bool WantsCdpEvent(const std::string& name) const;
  CefRefPtr<CefFrame> MainFrame() const;

  const int id_;
  const std::string profile_id_;
  Platform* owner_;
  std::unique_ptr<FrameSink> sink_;
  CefRefPtr<CefBrowser> browser_;
  std::shared_ptr<Responder> create_responder_;
  bool closing_ = false;

  // Logical (DIP) size and device scale factor reported by Flutter.
  int width_;
  int height_;
  double scale_;

  // Off-screen rendering buffers (physical pixels, BGRA).
  std::vector<uint8_t> view_buffer_;
  int view_w_ = 0;
  int view_h_ = 0;
  std::vector<uint8_t> popup_buffer_;
  int popup_w_ = 0;
  int popup_h_ = 0;
  bool popup_visible_ = false;
  CefRect popup_rect_;  // DIP
  std::vector<uint8_t> composed_;

  // DevTools protocol bridge.
  CefRefPtr<CefRegistration> devtools_registration_;
  std::map<int, std::shared_ptr<Responder>> pending_cdp_;
  std::set<std::string> cdp_subscriptions_;  // "Domain.event" or "Domain.*"
  // Ids for SendSessionMessage, far above CEF's own auto-assigned ids.
  int next_session_message_id_ = 1 << 30;

  // Pending asynchronous UI requests answered from Dart.
  int next_request_id_ = 1;
  std::map<int, CefRefPtr<CefJSDialogCallback>> js_dialogs_;
  std::map<int, CefRefPtr<CefRunContextMenuCallback>> context_menus_;
  std::map<uint64_t, CefRefPtr<CefPermissionPromptCallback>> permissions_;
  std::map<int, CefRefPtr<CefMediaAccessCallback>> media_requests_;
  std::map<uint32_t, CefRefPtr<CefDownloadItemCallback>> downloads_;

  IMPLEMENT_REFCOUNTING(BrowserClient);
};

}  // namespace bcef

#endif  // BETTER_CHROMIUM_CEF_CORE_BCEF_BROWSER_H_
