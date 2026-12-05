#include "bcef_browser.h"

#include <algorithm>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cmath>
#include <cstring>
#include <filesystem>

#include "include/cef_parser.h"
#include "bcef_engine.h"
#include "bcef_json.h"

namespace bcef {

namespace {

constexpr int kMenuIdInspect = MENU_ID_USER_FIRST + 1;

// BETTER_CHROMIUM_CEF_DEBUG=1 logs the render path and frames per second.
struct FrameStats {
  bool enabled = std::getenv("BETTER_CHROMIUM_CEF_DEBUG") != nullptr;
  int frames = 0;
  double busy_ms = 0;
  std::chrono::steady_clock::time_point since = std::chrono::steady_clock::now();

  // |ms|: time spent handing this frame to the texture.
  void Count(int browser_id, const char* path, double ms) {
    if (!enabled) return;
    ++frames;
    busy_ms += ms;
    const auto now = std::chrono::steady_clock::now();
    const double secs = std::chrono::duration<double>(now - since).count();
    if (secs >= 1.0) {
      std::fprintf(stderr,
                   "better_chromium_cef: browser %d %s %.0f fps, %.2f ms/frame\n",
                   browser_id, path, frames / secs, busy_ms / frames);
      frames = 0;
      busy_ms = 0;
      since = now;
    }
  }
};
FrameStats g_stats;

const char* CursorName(cef_cursor_type_t type) {
  switch (type) {
    case CT_POINTER:
      return "basic";
    case CT_CROSS:
      return "precise";
    case CT_HAND:
      return "click";
    case CT_IBEAM:
      return "text";
    case CT_WAIT:
      return "wait";
    case CT_HELP:
      return "help";
    case CT_EASTWESTRESIZE:
    case CT_COLUMNRESIZE:
      return "resizeLeftRight";
    case CT_NORTHSOUTHRESIZE:
    case CT_ROWRESIZE:
      return "resizeUpDown";
    case CT_NORTHEASTSOUTHWESTRESIZE:
      return "resizeUpRightDownLeft";
    case CT_NORTHWESTSOUTHEASTRESIZE:
      return "resizeUpLeftDownRight";
    case CT_MOVE:
      return "move";
    case CT_VERTICALTEXT:
      return "verticalText";
    case CT_CELL:
      return "cell";
    case CT_CONTEXTMENU:
      return "contextMenu";
    case CT_ALIAS:
      return "alias";
    case CT_PROGRESS:
      return "progress";
    case CT_NODROP:
      return "noDrop";
    case CT_COPY:
      return "copy";
    case CT_NONE:
      return "none";
    case CT_NOTALLOWED:
      return "forbidden";
    case CT_ZOOMIN:
      return "zoomIn";
    case CT_GRAB:
      return "grab";
    case CT_GRABBING:
      return "grabbing";
    default:
      return "basic";
  }
}

const char* DispositionName(cef_window_open_disposition_t d) {
  switch (d) {
    case CEF_WOD_NEW_BACKGROUND_TAB:
      return "backgroundTab";
    case CEF_WOD_NEW_POPUP:
      return "popup";
    case CEF_WOD_NEW_WINDOW:
      return "window";
    case CEF_WOD_CURRENT_TAB:
      return "currentTab";
    default:
      return "foregroundTab";
  }
}

std::string StripMnemonic(const std::string& label) {
  std::string out;
  out.reserve(label.size());
  for (size_t i = 0; i < label.size(); ++i) {
    if (label[i] == '&') {
      if (i + 1 < label.size() && label[i + 1] == '&') {
        out.push_back('&');
        ++i;
      }
      continue;
    }
    out.push_back(label[i]);
  }
  return out;
}

std::string MenuItemsJson(CefRefPtr<CefMenuModel> model) {
  std::string out = "[";
  for (size_t i = 0; i < model->GetCount(); ++i) {
    if (i) out.push_back(',');
    Json item;
    const cef_menu_item_type_t type = model->GetTypeAt(i);
    switch (type) {
      case MENUITEMTYPE_SEPARATOR:
        item.Str("type", "separator");
        break;
      case MENUITEMTYPE_SUBMENU:
        item.Str("type", "submenu");
        item.Raw("items", MenuItemsJson(model->GetSubMenuAt(i)));
        break;
      case MENUITEMTYPE_CHECK:
      case MENUITEMTYPE_RADIO:
        item.Str("type", "check");
        break;
      default:
        item.Str("type", "command");
    }
    item.Int("commandId", model->GetCommandIdAt(i))
        .Str("label", StripMnemonic(model->GetLabelAt(i).ToString()))
        .Bool("enabled", model->IsEnabledAt(i))
        .Bool("checked", model->IsCheckedAt(i));
    out += item.Build();
  }
  out.push_back(']');
  return out;
}

std::string UniquePath(const std::string& dir, const std::string& name) {
  namespace fs = std::filesystem;
  std::string safe = name.empty() ? std::string("download") : name;
  for (char& c : safe) {
    if (c == '/' || c == '\\' || c == ':') c = '_';
  }
  fs::path base = PathFromUtf8(dir);
  fs::path candidate = base / PathFromUtf8(safe);
  std::error_code ec;
  if (!fs::exists(candidate, ec)) return PathToUtf8(candidate);
  const fs::path stem = PathFromUtf8(safe).stem();
  const fs::path ext = PathFromUtf8(safe).extension();
  for (int i = 1; i < 10000; ++i) {
    fs::path p = base / (PathToUtf8(stem) + " (" + std::to_string(i) + ")" +
                         PathToUtf8(ext));
    if (!fs::exists(p, ec)) return PathToUtf8(p);
  }
  return PathToUtf8(candidate);
}

}  // namespace

BrowserClient::BrowserClient(int id, std::string profile_id, Platform* owner,
                             std::unique_ptr<FrameSink> sink, int width,
                             int height, double scale)
    : id_(id),
      profile_id_(std::move(profile_id)),
      owner_(owner),
      sink_(std::move(sink)),
      width_(std::max(1, width)),
      height_(std::max(1, height)),
      scale_(scale > 0 ? scale : 1.0) {}

BrowserClient::~BrowserClient() = default;

void BrowserClient::Emit(const char* type, const std::string& fields) {
  std::string json = "{\"type\":" + JsonQuote(type) +
                     ",\"browserId\":" + std::to_string(id_);
  if (fields.size() > 2) {  // "{...}" -> splice the body in.
    json += "," + fields.substr(1, fields.size() - 2);
  }
  json += "}";
  if (owner_) owner_->EmitEvent(json);
}

void BrowserClient::DetachOwner() {
  sink_.reset();
  owner_ = nullptr;
  if (create_responder_) {
    create_responder_->Error("closed", "Window closed");
    create_responder_.reset();
  }
  for (auto& entry : pending_cdp_) entry.second->Error("closed", "Window closed");
  pending_cdp_.clear();
  Close();
}

CefRefPtr<CefFrame> BrowserClient::MainFrame() const {
  return browser_ ? browser_->GetMainFrame() : nullptr;
}

// --- Commands -----------------------------------------------------------------

void BrowserClient::Resize(int width, int height, double scale) {
  width = std::max(1, width);
  height = std::max(1, height);
  if (scale <= 0) scale = scale_;
  const bool scale_changed = std::fabs(scale - scale_) > 0.001;
  const bool size_changed = width != width_ || height != height_;
  width_ = width;
  height_ = height;
  scale_ = scale;
  if (!browser_) return;
  if (scale_changed) browser_->GetHost()->NotifyScreenInfoChanged();
  if (size_changed || scale_changed) browser_->GetHost()->WasResized();
}

void BrowserClient::SendMouse(const std::string& kind, double x, double y,
                              int button, int click_count, uint32_t modifiers,
                              double dx, double dy) {
  if (!browser_) return;
  CefMouseEvent event;
  event.x = static_cast<int>(std::lround(x));
  event.y = static_cast<int>(std::lround(y));
  event.modifiers = modifiers;
  CefRefPtr<CefBrowserHost> host = browser_->GetHost();
  CefBrowserHost::MouseButtonType type = MBT_LEFT;
  if (button == 1) type = MBT_MIDDLE;
  if (button == 2) type = MBT_RIGHT;
  if (kind == "move") {
    host->SendMouseMoveEvent(event, false);
  } else if (kind == "leave") {
    host->SendMouseMoveEvent(event, true);
  } else if (kind == "down" || kind == "up") {
    host->SendMouseClickEvent(event, type, kind == "up",
                              std::max(1, click_count));
  } else if (kind == "wheel") {
    host->SendMouseWheelEvent(event, static_cast<int>(std::lround(dx)),
                              static_cast<int>(std::lround(dy)));
  }
}

void BrowserClient::ExecuteDevToolsMethod(const std::string& method,
                                          CefRefPtr<CefDictionaryValue> params,
                                          std::shared_ptr<Responder> responder) {
  if (!browser_) {
    responder->Error("not_ready", "Browser has not been created yet");
    return;
  }
  const int message_id =
      browser_->GetHost()->ExecuteDevToolsMethod(0, method, params);
  if (message_id == 0) {
    responder->Error("cdp_error", "Failed to send DevTools method " + method);
    return;
  }
  pending_cdp_[message_id] = std::move(responder);
}

void BrowserClient::SendSessionMessage(const std::string& session_id,
                                       const std::string& method,
                                       CefRefPtr<CefDictionaryValue> params,
                                       std::shared_ptr<Responder> responder) {
  if (!browser_) {
    responder->Error("not_ready", "Browser has not been created yet");
    return;
  }
  std::string params_json = "{}";
  if (params) {
    CefRefPtr<CefValue> value = CefValue::Create();
    value->SetDictionary(params);
    params_json = CefWriteJSON(value, JSON_WRITER_DEFAULT).ToString();
    if (params_json.empty()) params_json = "{}";
  }
  const int message_id = next_session_message_id_++;
  const std::string message = Json()
                                  .Int("id", message_id)
                                  .Str("sessionId", session_id)
                                  .Str("method", method)
                                  .Raw("params", params_json)
                                  .Build();
  if (!browser_->GetHost()->SendDevToolsMessage(message.data(),
                                                message.size())) {
    responder->Error("cdp_error", "Failed to send DevTools method " + method +
                                      " to session " + session_id);
    return;
  }
  pending_cdp_[message_id] = std::move(responder);
}

void BrowserClient::SetCdpSubscriptions(const std::vector<std::string>& events) {
  cdp_subscriptions_ = std::set<std::string>(events.begin(), events.end());
}

void BrowserClient::ShowDevTools(int x, int y) {
  if (!browser_) return;
  CefWindowInfo window_info;
#if defined(OS_WIN)
  window_info.SetAsPopup(nullptr, "DevTools");
#else
  window_info.bounds = CefRect(120, 120, 1100, 760);
#endif
  CefBrowserSettings settings;
  const CefPoint point = (x >= 0 && y >= 0) ? CefPoint(x, y) : CefPoint();
  browser_->GetHost()->ShowDevTools(window_info, nullptr, settings, point);
}

void BrowserClient::ReplyJsDialog(int dialog_id, bool accept,
                                  const std::string& text) {
  auto it = js_dialogs_.find(dialog_id);
  if (it == js_dialogs_.end()) return;
  CefRefPtr<CefJSDialogCallback> callback = it->second;
  js_dialogs_.erase(it);
  callback->Continue(accept, text);
}

void BrowserClient::ReplyContextMenu(int menu_id, int command_id) {
  auto it = context_menus_.find(menu_id);
  if (it == context_menus_.end()) return;
  CefRefPtr<CefRunContextMenuCallback> callback = it->second;
  context_menus_.erase(it);
  if (command_id < 0) {
    callback->Cancel();
  } else {
    callback->Continue(command_id, EVENTFLAG_NONE);
  }
}

void BrowserClient::ReplyPermission(uint64_t prompt_id,
                                    const std::string& result) {
  auto it = permissions_.find(prompt_id);
  if (it == permissions_.end()) return;
  CefRefPtr<CefPermissionPromptCallback> callback = it->second;
  permissions_.erase(it);
  cef_permission_request_result_t value = CEF_PERMISSION_RESULT_DISMISS;
  if (result == "accept") value = CEF_PERMISSION_RESULT_ACCEPT;
  if (result == "deny") value = CEF_PERMISSION_RESULT_DENY;
  callback->Continue(value);
}

void BrowserClient::ReplyMediaAccess(int request_id, uint32_t allowed) {
  auto it = media_requests_.find(request_id);
  if (it == media_requests_.end()) return;
  CefRefPtr<CefMediaAccessCallback> callback = it->second;
  media_requests_.erase(it);
  if (allowed == 0) {
    callback->Cancel();
  } else {
    callback->Continue(allowed);
  }
}

void BrowserClient::ControlDownload(uint32_t download_id,
                                    const std::string& action) {
  auto it = downloads_.find(download_id);
  if (it == downloads_.end()) return;
  if (action == "cancel") {
    it->second->Cancel();
  } else if (action == "pause") {
    it->second->Pause();
  } else if (action == "resume") {
    it->second->Resume();
  }
}

void BrowserClient::Close() {
  if (closing_) return;
  closing_ = true;
  if (browser_) browser_->GetHost()->CloseBrowser(true);
  // Otherwise OnAfterCreated() sees |closing_| and closes immediately.
}

// --- CefRenderHandler -------------------------------------------------------

void BrowserClient::GetViewRect(CefRefPtr<CefBrowser> browser, CefRect& rect) {
  rect = CefRect(0, 0, width_, height_);
}

bool BrowserClient::GetScreenInfo(CefRefPtr<CefBrowser> browser,
                                  CefScreenInfo& screen_info) {
  screen_info.device_scale_factor = static_cast<float>(scale_);
  screen_info.rect = CefRect(0, 0, width_, height_);
  screen_info.available_rect = screen_info.rect;
  return true;
}

void BrowserClient::OnPopupShow(CefRefPtr<CefBrowser> browser, bool show) {
  popup_visible_ = show;
  if (sink_ && sink_->SupportsAccelerated()) {
    if (!show) sink_->HideAcceleratedPopup();
    return;
  }
  if (show) {
    // The software path only keeps a copy of the view while a popup is
    // open; ask for a fresh view paint to compose the popup onto.
    browser->GetHost()->Invalidate(PET_VIEW);
  } else {
    popup_buffer_.clear();
    popup_w_ = popup_h_ = 0;
    popup_rect_ = CefRect();
    ComposeAndPush();
  }
}

void BrowserClient::OnPopupSize(CefRefPtr<CefBrowser> browser,
                                const CefRect& rect) {
  popup_rect_ = rect;
}

void BrowserClient::OnPaint(CefRefPtr<CefBrowser> browser,
                            PaintElementType type, const RectList& dirty_rects,
                            const void* buffer, int width, int height) {
  if (!sink_ || width <= 0 || height <= 0) return;
  const auto start = std::chrono::steady_clock::now();
  struct CountOnExit {
    int id;
    PaintElementType type;
    std::chrono::steady_clock::time_point start;
    ~CountOnExit() {
      if (type == PET_VIEW) {
        g_stats.Count(id, "software",
                      std::chrono::duration<double, std::milli>(
                          std::chrono::steady_clock::now() - start)
                          .count());
      }
    }
  } count_on_exit{id_, type, start};
  const size_t bytes = static_cast<size_t>(width) * height * 4;
  if (type == PET_VIEW && !popup_visible_) {
    // Common case: hand Chromium's buffer straight to the sink (it copies
    // once into the texture). No intermediate copy.
    view_buffer_.clear();
    sink_->PushFrame(buffer, width, height);
    return;
  }
  if (type == PET_VIEW) {
    view_buffer_.resize(bytes);
    std::memcpy(view_buffer_.data(), buffer, bytes);
    view_w_ = width;
    view_h_ = height;
  } else {
    popup_buffer_.resize(bytes);
    std::memcpy(popup_buffer_.data(), buffer, bytes);
    popup_w_ = width;
    popup_h_ = height;
  }
  ComposeAndPush();
}

void BrowserClient::OnAcceleratedPaint(CefRefPtr<CefBrowser> browser,
                                       PaintElementType type,
                                       const RectList& dirty_rects,
                                       const CefAcceleratedPaintInfo& info) {
  if (!sink_ || !sink_->SupportsAccelerated()) return;
#if defined(OS_MAC)
  void* surface = info.shared_texture_io_surface;
#else
  void* surface = info.shared_texture_handle;
#endif
  if (!surface) return;
  if (type == PET_VIEW) {
    const auto start = std::chrono::steady_clock::now();
    sink_->PushAcceleratedView(surface);
    g_stats.Count(id_, "gpu",
                  std::chrono::duration<double, std::milli>(
                      std::chrono::steady_clock::now() - start)
                      .count());
  } else {
    sink_->PushAcceleratedPopup(
        surface, static_cast<int>(std::lround(popup_rect_.x * scale_)),
        static_cast<int>(std::lround(popup_rect_.y * scale_)));
  }
}

void BrowserClient::ComposeAndPush() {
  if (!sink_ || view_buffer_.empty()) return;
  if (!popup_visible_ || popup_buffer_.empty()) {
    sink_->PushFrame(view_buffer_.data(), view_w_, view_h_);
    return;
  }
  // Blit the <select>/autofill popup over the view at its pixel position.
  composed_ = view_buffer_;
  const int px = static_cast<int>(std::lround(popup_rect_.x * scale_));
  const int py = static_cast<int>(std::lround(popup_rect_.y * scale_));
  const int x0 = std::max(0, px);
  const int x1 = std::min(view_w_, px + popup_w_);
  if (x1 > x0) {
    for (int row = 0; row < popup_h_; ++row) {
      const int dy = py + row;
      if (dy < 0 || dy >= view_h_) continue;
      const uint8_t* src =
          popup_buffer_.data() + (static_cast<size_t>(row) * popup_w_ +
                                  (x0 - px)) * 4;
      uint8_t* dst =
          composed_.data() + (static_cast<size_t>(dy) * view_w_ + x0) * 4;
      std::memcpy(dst, src, static_cast<size_t>(x1 - x0) * 4);
    }
  }
  sink_->PushFrame(composed_.data(), view_w_, view_h_);
}

// --- CefDisplayHandler --------------------------------------------------------

void BrowserClient::OnAddressChange(CefRefPtr<CefBrowser> browser,
                                    CefRefPtr<CefFrame> frame,
                                    const CefString& url) {
  if (frame->IsMain()) Emit("addressChange", Json().Str("url", url).Build());
}

void BrowserClient::OnTitleChange(CefRefPtr<CefBrowser> browser,
                                  const CefString& title) {
  Emit("titleChange", Json().Str("title", title).Build());
}

void BrowserClient::OnFaviconURLChange(CefRefPtr<CefBrowser> browser,
                                       const std::vector<CefString>& icon_urls) {
  std::vector<std::string> urls;
  for (const auto& u : icon_urls) urls.push_back(u.ToString());
  Emit("faviconChange", Json().StrList("urls", urls).Build());
}

void BrowserClient::OnFullscreenModeChange(CefRefPtr<CefBrowser> browser,
                                           bool fullscreen) {
  Emit("fullscreenChange", Json().Bool("fullscreen", fullscreen).Build());
}

bool BrowserClient::OnTooltip(CefRefPtr<CefBrowser> browser, CefString& text) {
  Emit("tooltip", Json().Str("text", text).Build());
  return true;
}

void BrowserClient::OnStatusMessage(CefRefPtr<CefBrowser> browser,
                                    const CefString& value) {
  Emit("statusMessage", Json().Str("text", value).Build());
}

bool BrowserClient::OnConsoleMessage(CefRefPtr<CefBrowser> browser,
                                     cef_log_severity_t level,
                                     const CefString& message,
                                     const CefString& source, int line) {
  Emit("console", Json()
                      .Int("level", static_cast<int>(level))
                      .Str("message", message)
                      .Str("source", source)
                      .Int("line", line)
                      .Build());
  return false;
}

void BrowserClient::OnLoadingProgressChange(CefRefPtr<CefBrowser> browser,
                                            double progress) {
  Emit("loadingProgress", Json().Num("progress", progress).Build());
}

bool BrowserClient::OnCursorChange(CefRefPtr<CefBrowser> browser,
                                   CefCursorHandle cursor,
                                   cef_cursor_type_t type,
                                   const CefCursorInfo& custom_cursor_info) {
  Emit("cursor", Json().Str("cursor", CursorName(type)).Build());
  return true;
}

// --- CefLifeSpanHandler -------------------------------------------------------

bool BrowserClient::OnBeforePopup(
    CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, int popup_id,
    const CefString& target_url, const CefString& target_frame_name,
    cef_window_open_disposition_t target_disposition, bool user_gesture,
    const CefPopupFeatures& popup_features, CefWindowInfo& window_info,
    CefRefPtr<CefClient>& client, CefBrowserSettings& settings,
    CefRefPtr<CefDictionaryValue>& extra_info, bool* no_javascript_access) {
  // Popups never get their own native window: Dart decides whether to open
  // the URL in a new tab, the same tab, or not at all.
  Emit("newWindow", Json()
                        .Str("url", target_url)
                        .Str("frameName", target_frame_name)
                        .Str("disposition", DispositionName(target_disposition))
                        .Bool("userGesture", user_gesture)
                        .Build());
  return true;
}

void BrowserClient::OnAfterCreated(CefRefPtr<CefBrowser> browser) {
  browser_ = browser;
  devtools_registration_ = browser->GetHost()->AddDevToolsMessageObserver(this);
  if (create_responder_) {
    create_responder_->Success(Json()
                                   .Int("browserId", id_)
                                   .Int("textureId", texture_id())
                                   .Build());
    create_responder_.reset();
  }
  if (closing_) browser->GetHost()->CloseBrowser(true);
}

bool BrowserClient::DoClose(CefRefPtr<CefBrowser> browser) { return false; }

void BrowserClient::OnBeforeClose(CefRefPtr<CefBrowser> browser) {
  closing_ = true;
  devtools_registration_ = nullptr;
  for (auto& entry : pending_cdp_) {
    entry.second->Error("closed", "Browser closed");
  }
  pending_cdp_.clear();
  js_dialogs_.clear();
  context_menus_.clear();
  permissions_.clear();
  media_requests_.clear();
  downloads_.clear();
  Emit("closed", "{}");
  browser_ = nullptr;
  sink_.reset();  // Unregisters the Flutter texture.
  Engine::Get()->OnBrowserClosed(id_);  // May release |this|.
}

// --- CefLoadHandler -----------------------------------------------------------

void BrowserClient::OnLoadingStateChange(CefRefPtr<CefBrowser> browser,
                                         bool is_loading, bool can_go_back,
                                         bool can_go_forward) {
  Emit("loadingState", Json()
                           .Bool("isLoading", is_loading)
                           .Bool("canGoBack", can_go_back)
                           .Bool("canGoForward", can_go_forward)
                           .Build());
}

void BrowserClient::OnLoadStart(CefRefPtr<CefBrowser> browser,
                                CefRefPtr<CefFrame> frame,
                                TransitionType transition_type) {
  if (!frame->IsMain()) return;
  Emit("loadStart", Json().Str("url", frame->GetURL()).Build());
}

void BrowserClient::OnLoadEnd(CefRefPtr<CefBrowser> browser,
                              CefRefPtr<CefFrame> frame, int http_status_code) {
  if (!frame->IsMain()) return;
  Emit("loadEnd", Json()
                      .Str("url", frame->GetURL())
                      .Int("httpStatusCode", http_status_code)
                      .Build());
}

void BrowserClient::OnLoadError(CefRefPtr<CefBrowser> browser,
                                CefRefPtr<CefFrame> frame, ErrorCode error_code,
                                const CefString& error_text,
                                const CefString& failed_url) {
  if (error_code == ERR_ABORTED || !frame->IsMain()) return;
  Emit("loadError", Json()
                        .Str("url", failed_url)
                        .Int("errorCode", static_cast<int>(error_code))
                        .Str("errorText", error_text)
                        .Build());
}

// --- CefDownloadHandler -------------------------------------------------------

bool BrowserClient::CanDownload(CefRefPtr<CefBrowser> browser,
                                const CefString& url,
                                const CefString& request_method) {
  return true;
}

bool BrowserClient::OnBeforeDownload(
    CefRefPtr<CefBrowser> browser, CefRefPtr<CefDownloadItem> download_item,
    const CefString& suggested_name,
    CefRefPtr<CefBeforeDownloadCallback> callback) {
  const std::string& dir = Engine::Get()->download_directory();
  std::string path;
  if (!dir.empty()) {
    std::error_code ec;
    std::filesystem::create_directories(PathFromUtf8(dir), ec);
    path = UniquePath(dir, suggested_name.ToString());
  }
  Emit("downloadStarted",
       Json()
           .Int("downloadId", download_item->GetId())
           .Str("url", download_item->GetURL())
           .Str("suggestedName", suggested_name)
           .Str("mimeType", download_item->GetMimeType())
           .Int("totalBytes", download_item->GetTotalBytes())
           .Str("path", path)
           .Build());
  // With no download directory configured, fall back to the native dialog.
  callback->Continue(path, path.empty());
  return true;
}

void BrowserClient::OnDownloadUpdated(CefRefPtr<CefBrowser> browser,
                                      CefRefPtr<CefDownloadItem> item,
                                      CefRefPtr<CefDownloadItemCallback> callback) {
  const uint32_t id = item->GetId();
  const bool done = item->IsComplete() || item->IsCanceled();
  if (done) {
    downloads_.erase(id);
  } else {
    downloads_[id] = callback;
  }
  Emit("downloadUpdated", Json()
                              .Int("downloadId", id)
                              .Str("url", item->GetURL())
                              .Str("fullPath", item->GetFullPath())
                              .Int("receivedBytes", item->GetReceivedBytes())
                              .Int("totalBytes", item->GetTotalBytes())
                              .Int("percent", item->GetPercentComplete())
                              .Int("currentSpeed", item->GetCurrentSpeed())
                              .Bool("isInProgress", item->IsInProgress())
                              .Bool("isComplete", item->IsComplete())
                              .Bool("isCanceled", item->IsCanceled())
                              .Bool("isInterrupted", item->IsInterrupted())
                              .Build());
}

// --- CefJSDialogHandler -------------------------------------------------------

bool BrowserClient::OnJSDialog(CefRefPtr<CefBrowser> browser,
                               const CefString& origin_url,
                               JSDialogType dialog_type,
                               const CefString& message_text,
                               const CefString& default_prompt_text,
                               CefRefPtr<CefJSDialogCallback> callback,
                               bool& suppress_message) {
  const int dialog_id = next_request_id_++;
  js_dialogs_[dialog_id] = callback;
  const char* kind = dialog_type == JSDIALOGTYPE_CONFIRM  ? "confirm"
                     : dialog_type == JSDIALOGTYPE_PROMPT ? "prompt"
                                                          : "alert";
  Emit("jsDialog", Json()
                       .Int("dialogId", dialog_id)
                       .Str("kind", kind)
                       .Str("message", message_text)
                       .Str("defaultPrompt", default_prompt_text)
                       .Str("originUrl", origin_url)
                       .Build());
  return true;
}

bool BrowserClient::OnBeforeUnloadDialog(
    CefRefPtr<CefBrowser> browser, const CefString& message_text,
    bool is_reload, CefRefPtr<CefJSDialogCallback> callback) {
  const int dialog_id = next_request_id_++;
  js_dialogs_[dialog_id] = callback;
  Emit("jsDialog", Json()
                       .Int("dialogId", dialog_id)
                       .Str("kind", "beforeUnload")
                       .Str("message", message_text)
                       .Bool("isReload", is_reload)
                       .Build());
  return true;
}

void BrowserClient::OnResetDialogState(CefRefPtr<CefBrowser> browser) {
  if (js_dialogs_.empty()) return;
  js_dialogs_.clear();
  Emit("jsDialogReset", "{}");
}

// --- CefContextMenuHandler -----------------------------------------------------

void BrowserClient::OnBeforeContextMenu(CefRefPtr<CefBrowser> browser,
                                        CefRefPtr<CefFrame> frame,
                                        CefRefPtr<CefContextMenuParams> params,
                                        CefRefPtr<CefMenuModel> model) {
  if (!Engine::Get()->context_menu_inspect()) return;
  if (model->GetCount() > 0) model->AddSeparator();
  model->AddItem(kMenuIdInspect, "Inspect");
}

bool BrowserClient::RunContextMenu(CefRefPtr<CefBrowser> browser,
                                   CefRefPtr<CefFrame> frame,
                                   CefRefPtr<CefContextMenuParams> params,
                                   CefRefPtr<CefMenuModel> model,
                                   CefRefPtr<CefRunContextMenuCallback> callback) {
  const int menu_id = next_request_id_++;
  context_menus_[menu_id] = callback;
  Emit("contextMenu", Json()
                          .Int("menuId", menu_id)
                          .Int("x", params->GetXCoord())
                          .Int("y", params->GetYCoord())
                          .Str("linkUrl", params->GetLinkUrl())
                          .Str("sourceUrl", params->GetSourceUrl())
                          .Str("selectionText", params->GetSelectionText())
                          .Str("pageUrl", params->GetPageUrl())
                          .Str("frameUrl", params->GetFrameUrl())
                          .Bool("isEditable", params->IsEditable())
                          .Int("mediaType", params->GetMediaType())
                          .Raw("items", MenuItemsJson(model))
                          .Build());
  return true;
}

bool BrowserClient::OnContextMenuCommand(CefRefPtr<CefBrowser> browser,
                                         CefRefPtr<CefFrame> frame,
                                         CefRefPtr<CefContextMenuParams> params,
                                         int command_id,
                                         EventFlags event_flags) {
  if (command_id == kMenuIdInspect) {
    ShowDevTools(params->GetXCoord(), params->GetYCoord());
    return true;
  }
  return false;
}

// --- CefPermissionHandler -------------------------------------------------------

bool BrowserClient::OnRequestMediaAccessPermission(
    CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
    const CefString& requesting_origin, uint32_t requested_permissions,
    CefRefPtr<CefMediaAccessCallback> callback) {
  const int request_id = next_request_id_++;
  media_requests_[request_id] = callback;
  Emit("mediaAccessRequest", Json()
                                 .Int("requestId", request_id)
                                 .Str("origin", requesting_origin)
                                 .Int("permissions", requested_permissions)
                                 .Build());
  return true;
}

bool BrowserClient::OnShowPermissionPrompt(
    CefRefPtr<CefBrowser> browser, uint64_t prompt_id,
    const CefString& requesting_origin, uint32_t requested_permissions,
    CefRefPtr<CefPermissionPromptCallback> callback) {
  permissions_[prompt_id] = callback;
  Emit("permissionPrompt", Json()
                               .Int("promptId", static_cast<int64_t>(prompt_id))
                               .Str("origin", requesting_origin)
                               .Int("permissions", requested_permissions)
                               .Build());
  return true;
}

void BrowserClient::OnDismissPermissionPrompt(
    CefRefPtr<CefBrowser> browser, uint64_t prompt_id,
    cef_permission_request_result_t result) {
  if (permissions_.erase(prompt_id) == 0) return;
  Emit("permissionPromptDismissed",
       Json().Int("promptId", static_cast<int64_t>(prompt_id)).Build());
}

// --- CefFindHandler ---------------------------------------------------------------

void BrowserClient::OnFindResult(CefRefPtr<CefBrowser> browser, int identifier,
                                 int count, const CefRect& selection_rect,
                                 int active_match_ordinal, bool final_update) {
  Emit("findResult", Json()
                         .Int("identifier", identifier)
                         .Int("count", count)
                         .Int("activeMatchOrdinal", active_match_ordinal)
                         .Bool("finalUpdate", final_update)
                         .Build());
}

// --- CefFocusHandler --------------------------------------------------------------

void BrowserClient::OnTakeFocus(CefRefPtr<CefBrowser> browser, bool next) {
  Emit("takeFocus", Json().Bool("next", next).Build());
}

// --- CefRequestHandler ------------------------------------------------------------

void BrowserClient::OnRenderProcessTerminated(CefRefPtr<CefBrowser> browser,
                                              TerminationStatus status,
                                              int error_code,
                                              const CefString& error_string) {
  const char* reason = "abnormal";
  switch (status) {
    case TS_PROCESS_WAS_KILLED:
      reason = "killed";
      break;
    case TS_PROCESS_CRASHED:
      reason = "crashed";
      break;
    case TS_PROCESS_OOM:
      reason = "oom";
      break;
    default:
      break;
  }
  Emit("renderProcessTerminated", Json()
                                      .Str("reason", reason)
                                      .Int("errorCode", error_code)
                                      .Str("errorString", error_string)
                                      .Build());
}

// --- CefDevToolsMessageObserver ---------------------------------------------------

bool BrowserClient::OnDevToolsMessage(CefRefPtr<CefBrowser> browser,
                                      const void* message,
                                      size_t message_size) {
  // Only messages from flattened child sessions (out-of-process iframes)
  // are handled here; CEF's own parsing drops their "sessionId". Everything
  // else goes on to OnDevToolsMethodResult / OnDevToolsEvent.
  static constexpr char kSessionKey[] = "\"sessionId\"";
  const char* begin = static_cast<const char*>(message);
  if (std::search(begin, begin + message_size, kSessionKey,
                  kSessionKey + sizeof(kSessionKey) - 1) ==
      begin + message_size) {
    return false;
  }
  CefRefPtr<CefDictionaryValue> msg =
      ParseObject(std::string(begin, message_size));
  const std::string session_id = GetString(msg, "sessionId");
  if (session_id.empty()) return false;  // "sessionId" was inside params.

  auto write = [&](const char* key) -> std::string {
    if (!msg->HasKey(key)) return "{}";
    const std::string json =
        CefWriteJSON(msg->GetValue(key), JSON_WRITER_DEFAULT).ToString();
    return json.empty() ? "{}" : json;
  };

  if (Has(msg, "id")) {
    auto it = pending_cdp_.find(static_cast<int>(GetInt(msg, "id")));
    if (it == pending_cdp_.end()) return true;
    std::shared_ptr<Responder> responder = std::move(it->second);
    pending_cdp_.erase(it);
    if (Has(msg, "error")) {
      responder->Error("cdp_error", write("error"));
    } else {
      responder->Success(write("result"));
    }
    return true;
  }

  const std::string name = GetString(msg, "method");
  if (!name.empty() && WantsCdpEvent(name)) {
    Emit("cdpEvent", Json()
                         .Str("method", name)
                         .Raw("params", write("params"))
                         .Str("sessionId", session_id)
                         .Build());
  }
  return true;
}

bool BrowserClient::WantsCdpEvent(const std::string& name) const {
  if (cdp_subscriptions_.empty()) return false;
  if (cdp_subscriptions_.count(name) > 0 || cdp_subscriptions_.count("*") > 0) {
    return true;
  }
  const size_t dot = name.find('.');
  return dot != std::string::npos &&
         cdp_subscriptions_.count(name.substr(0, dot) + ".*") > 0;
}

void BrowserClient::OnDevToolsMethodResult(CefRefPtr<CefBrowser> browser,
                                           int message_id, bool success,
                                           const void* result,
                                           size_t result_size) {
  auto it = pending_cdp_.find(message_id);
  if (it == pending_cdp_.end()) return;
  std::shared_ptr<Responder> responder = std::move(it->second);
  pending_cdp_.erase(it);
  std::string raw(static_cast<const char*>(result), result_size);
  if (success) {
    responder->Success(raw.empty() ? "{}" : raw);
  } else {
    responder->Error("cdp_error", raw);
  }
}

void BrowserClient::OnDevToolsEvent(CefRefPtr<CefBrowser> browser,
                                    const CefString& method,
                                    const void* params, size_t params_size) {
  const std::string name = method.ToString();
  if (!WantsCdpEvent(name)) return;
  std::string raw(static_cast<const char*>(params), params_size);
  Emit("cdpEvent", Json().Str("method", name).Raw("params", raw).Build());
}

void BrowserClient::OnDevToolsAgentDetached(CefRefPtr<CefBrowser> browser) {
  for (auto& entry : pending_cdp_) {
    entry.second->Error("cdp_detached", "DevTools agent detached");
  }
  pending_cdp_.clear();
}

}  // namespace bcef
