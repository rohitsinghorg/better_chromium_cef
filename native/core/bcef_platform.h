// The seam between the shared CEF core and each desktop embedder.
//
// The core (engine + browser clients) is written once against these
// interfaces. The macOS plugin (Objective-C++) and the Windows plugin (C++)
// implement them on top of their Flutter texture registrar, method channel
// and native message loop.
//
// One Platform exists per Flutter engine (i.e. per window when the app uses
// several engines). Browsers belong to the platform that created them: their
// texture lives in that engine and their events go to its channel.
//
// Threading: the core runs CEF with `external_message_pump`, and the platform
// calls Engine::DoMessageLoopWork() on the Flutter platform (main) thread.
// Every CEF UI-thread callback therefore runs on the platform thread, which
// makes it safe to touch Flutter channels and textures directly from them.

#ifndef BETTER_CHROMIUM_CEF_CORE_BCEF_PLATFORM_H_
#define BETTER_CHROMIUM_CEF_CORE_BCEF_PLATFORM_H_

#include <cstdint>
#include <memory>
#include <string>

#include "include/cef_base.h"

namespace bcef {

// Receives composed frames for one browser and exposes them to Flutter as an
// external texture.
class FrameSink {
 public:
  virtual ~FrameSink() = default;

  // Flutter texture id registered for this sink.
  virtual int64_t texture_id() const = 0;

  // Copies a BGRA (premultiplied, stride == width * 4) frame and marks the
  // texture dirty. Called on the platform thread.
  virtual void PushFrame(const void* bgra, int width, int height) = 0;

  // GPU path (optional). When supported, browsers are created with shared
  // textures and frames arrive as GPU surfaces (an IOSurfaceRef on macOS)
  // that are only valid for the duration of the call: the sink must copy
  // them on the GPU before returning. Coordinates are physical pixels.
  virtual bool SupportsAccelerated() const { return false; }
  virtual void PushAcceleratedView(void* surface) {}
  virtual void PushAcceleratedPopup(void* surface, int x, int y) {}
  virtual void HideAcceleratedPopup() {}
};

// Completes one Dart method call. Exactly one of Success/Error is invoked.
class Responder {
 public:
  virtual ~Responder() = default;
  // |raw_json| is a complete JSON value ("null", "{...}", "\"str\"", ...).
  virtual void Success(const std::string& raw_json) = 0;
  virtual void Error(const std::string& code, const std::string& message) = 0;
};

class Platform {
 public:
  virtual ~Platform() = default;

  // Asks the embedder to call Engine::DoMessageLoopWork() on the platform
  // thread after |delay_ms| (<= 0 means as soon as possible). May be called
  // from any thread.
  virtual void ScheduleMessagePumpWork(int64_t delay_ms) = 0;

  // Sends an event (a JSON object string) to Dart. Platform thread only.
  virtual void EmitEvent(const std::string& json) = 0;

  // Creates a texture-backed frame sink for a new browser.
  virtual std::unique_ptr<FrameSink> CreateFrameSink() = 0;

  // Native window that owns the Flutter view. Used as the parent for
  // windowless browsers (IME, native dialogs) and DevTools placement.
  virtual CefWindowHandle GetParentWindowHandle() = 0;

  // Absolute path of the bundled helper executable used for CEF
  // sub-processes, or empty to let CEF use its default lookup (macOS uses the
  // "<App> Helper.app" naming convention instead).
  virtual std::string GetSubprocessPath() = 0;

  // Called when this platform becomes responsible for pumping CEF's message
  // loop (the first registered window, or the next one when it goes away).
  virtual void OnBecamePumpOwner() {}
};

}  // namespace bcef

#endif  // BETTER_CHROMIUM_CEF_CORE_BCEF_PLATFORM_H_
