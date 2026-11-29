// macOS embedder for the shared better_chromium_cef core.
//
// - Loads "Chromium Embedded Framework.framework" from the app bundle lazily
//   (on BetterChromium.initialize()) so apps that never open a tab pay nothing.
// - Gives NSApp the CefAppProtocol methods at runtime (isa-swizzled subclass),
//   so the host app does not need to change NSPrincipalClass or AppDelegate.
// - Pumps CEF with `external_message_pump` on the main run loop.
// - Exposes each browser as a CVPixelBuffer-backed FlutterTexture.

#import "BetterChromiumCefPlugin.h"

#import <Cocoa/Cocoa.h>
#import <CoreVideo/CoreVideo.h>
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
#import <objc/runtime.h>

#include <memory>
#include <mutex>
#include <string>

#include "include/cef_application_mac.h"
#include "include/wrapper/cef_library_loader.h"
#include "../../native/core/bcef_engine.h"

// --- NSApplication + CefAppProtocol -----------------------------------------

static BOOL gBcefHandlingSendEvent = NO;
static IMP gBcefOriginalSendEvent = nullptr;

static BOOL BcefIsHandlingSendEvent(id self, SEL _cmd) {
  return gBcefHandlingSendEvent;
}

static void BcefSetHandlingSendEvent(id self, SEL _cmd, BOOL value) {
  gBcefHandlingSendEvent = value;
}

static void BcefSendEvent(id self, SEL _cmd, NSEvent* event) {
  CefScopedSendingEvent sending_event_scoper;
  ((void (*)(id, SEL, NSEvent*))gBcefOriginalSendEvent)(self, _cmd, event);
}

// Chromium requires NSApp to implement CrAppControlProtocol. Instead of asking
// apps to subclass NSApplication, create a subclass of NSApp's current class
// at runtime and re-point NSApp's isa at it (the same technique KVO uses).
static void BcefInstallCefAppProtocol() {
  NSApplication* app = [NSApplication sharedApplication];
  if ([app conformsToProtocol:@protocol(CefAppProtocol)]) return;
  Class base = object_getClass(app);
  NSString* name =
      [NSString stringWithFormat:@"BcefApplication_%s", class_getName(base)];
  Class sub = objc_getClass(name.UTF8String);
  if (sub == nil) {
    sub = objc_allocateClassPair(base, name.UTF8String, 0);
    char bool_getter[8];
    snprintf(bool_getter, sizeof(bool_getter), "%s@:", @encode(BOOL));
    char bool_setter[8];
    snprintf(bool_setter, sizeof(bool_setter), "v@:%s", @encode(BOOL));
    class_addMethod(sub, @selector(isHandlingSendEvent),
                    (IMP)BcefIsHandlingSendEvent, bool_getter);
    class_addMethod(sub, @selector(setHandlingSendEvent:),
                    (IMP)BcefSetHandlingSendEvent, bool_setter);
    gBcefOriginalSendEvent =
        class_getMethodImplementation(base, @selector(sendEvent:));
    class_addMethod(sub, @selector(sendEvent:), (IMP)BcefSendEvent, "v@:@");
    class_addProtocol(sub, @protocol(CrAppProtocol));
    class_addProtocol(sub, @protocol(CrAppControlProtocol));
    class_addProtocol(sub, @protocol(CefAppProtocol));
    objc_registerClassPair(sub);
  }
  object_setClass(app, sub);
}

// --- Texture ------------------------------------------------------------------

@interface BcefTexture : NSObject <FlutterTexture>
- (void)pushBGRA:(const void*)bgra width:(int)width height:(int)height;
// GPU path: copies Chromium's IOSurface (valid only during the call) with
// Metal, composites the <select>/autofill popup, publishes a new buffer.
@property(nonatomic, readonly) BOOL supportsGpu;
- (BOOL)pushViewSurface:(IOSurfaceRef)surface;
- (BOOL)pushPopupSurface:(IOSurfaceRef)surface x:(int)x y:(int)y;
- (BOOL)hidePopup;
@end

@implementation BcefTexture {
  std::mutex _lock;
  CVPixelBufferRef _latest;
  CVPixelBufferPoolRef _pool;
  int _poolWidth;
  int _poolHeight;
  id<MTLDevice> _device;
  id<MTLCommandQueue> _queue;
  CVMetalTextureCacheRef _textureCache;
  id<MTLTexture> _view;   // our copy of the latest view frame
  id<MTLTexture> _popup;  // our copy of the latest popup frame
  int _popupX;
  int _popupY;
  BOOL _popupVisible;
}

- (instancetype)init {
  if ((self = [super init])) {
    _device = MTLCreateSystemDefaultDevice();
    if (_device) {
      _queue = [_device newCommandQueue];
      CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, _device, nil, &_textureCache);
    }
  }
  return self;
}

- (BOOL)supportsGpu {
  return _device != nil && _queue != nil && _textureCache != nullptr;
}

- (BOOL)ensurePoolWidth:(int)width height:(int)height {
  if (_pool && _poolWidth == width && _poolHeight == height) return YES;
  if (_pool) CVPixelBufferPoolRelease(_pool);
  _pool = nullptr;
  NSDictionary* attrs = @{
    (id)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA),
    (id)kCVPixelBufferWidthKey : @(width),
    (id)kCVPixelBufferHeightKey : @(height),
    (id)kCVPixelBufferIOSurfacePropertiesKey : @{},
    (id)kCVPixelBufferMetalCompatibilityKey : @YES,
  };
  if (CVPixelBufferPoolCreate(kCFAllocatorDefault, nullptr, (__bridge CFDictionaryRef)attrs,
                              &_pool) != kCVReturnSuccess) {
    _pool = nullptr;
    return NO;
  }
  _poolWidth = width;
  _poolHeight = height;
  return YES;
}

- (id<MTLTexture>)wrapSurface:(IOSurfaceRef)surface {
  MTLTextureDescriptor* d = [MTLTextureDescriptor
      texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                   width:IOSurfaceGetWidth(surface)
                                  height:IOSurfaceGetHeight(surface)
                               mipmapped:NO];
  d.usage = MTLTextureUsageShaderRead;
  d.storageMode = MTLStorageModeShared;
  return [_device newTextureWithDescriptor:d iosurface:surface plane:0];
}

- (id<MTLTexture>)ownTexture:(id<MTLTexture>)existing like:(id<MTLTexture>)source {
  if (existing && existing.width == source.width && existing.height == source.height) {
    return existing;
  }
  MTLTextureDescriptor* d = [MTLTextureDescriptor
      texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                   width:source.width
                                  height:source.height
                               mipmapped:NO];
  d.storageMode = MTLStorageModePrivate;
  d.usage = MTLTextureUsageShaderRead;
  return [_device newTextureWithDescriptor:d];
}

static void BlitAll(id<MTLBlitCommandEncoder> blit, id<MTLTexture> from, id<MTLTexture> to) {
  [blit copyFromTexture:from sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
             sourceSize:MTLSizeMake(MIN(from.width, to.width), MIN(from.height, to.height), 1)
              toTexture:to destinationSlice:0 destinationLevel:0
      destinationOrigin:MTLOriginMake(0, 0, 0)];
}

// Copies |from| (optional) into our own texture, then composes view + popup
// into a fresh pool buffer and publishes it. Waits for the GPU so CEF can
// reuse its surface as soon as we return.
- (BOOL)compose:(id<MTLTexture>)incoming intoPopup:(BOOL)isPopup {
  id<MTLCommandBuffer> cmd = [_queue commandBuffer];
  id<MTLBlitCommandEncoder> blit = [cmd blitCommandEncoder];
  if (incoming) {
    if (isPopup) {
      _popup = [self ownTexture:_popup like:incoming];
      BlitAll(blit, incoming, _popup);
    } else {
      _view = [self ownTexture:_view like:incoming];
      BlitAll(blit, incoming, _view);
    }
  }
  if (!_view) {
    [blit endEncoding];
    [cmd commit];
    [cmd waitUntilCompleted];
    return YES;
  }
  const int width = (int)_view.width;
  const int height = (int)_view.height;
  CVPixelBufferRef out = nullptr;
  if (![self ensurePoolWidth:width height:height] ||
      CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, _pool, &out) != kCVReturnSuccess) {
    [blit endEncoding];
    [cmd commit];
    [cmd waitUntilCompleted];
    return NO;
  }
  CVMetalTextureRef cvTexture = nullptr;
  CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, _textureCache, out, nil,
                                            MTLPixelFormatBGRA8Unorm, width, height, 0,
                                            &cvTexture);
  id<MTLTexture> target = cvTexture ? CVMetalTextureGetTexture(cvTexture) : nil;
  if (target) {
    BlitAll(blit, _view, target);
    if (_popupVisible && _popup) {
      const int x0 = MAX(0, _popupX), y0 = MAX(0, _popupY);
      const int x1 = MIN(width, _popupX + (int)_popup.width);
      const int y1 = MIN(height, _popupY + (int)_popup.height);
      if (x1 > x0 && y1 > y0) {
        [blit copyFromTexture:_popup sourceSlice:0 sourceLevel:0
                 sourceOrigin:MTLOriginMake(x0 - _popupX, y0 - _popupY, 0)
                   sourceSize:MTLSizeMake(x1 - x0, y1 - y0, 1)
                    toTexture:target destinationSlice:0 destinationLevel:0
            destinationOrigin:MTLOriginMake(x0, y0, 0)];
      }
    }
  }
  [blit endEncoding];
  [cmd commit];
  [cmd waitUntilCompleted];
  if (cvTexture) CFRelease(cvTexture);
  if (!target) {
    CVPixelBufferRelease(out);
    return NO;
  }
  std::lock_guard<std::mutex> guard(_lock);
  if (_latest) CVPixelBufferRelease(_latest);
  _latest = out;
  return YES;
}

- (BOOL)pushViewSurface:(IOSurfaceRef)surface {
  id<MTLTexture> incoming = [self wrapSurface:surface];
  return incoming ? [self compose:incoming intoPopup:NO] : NO;
}

- (BOOL)pushPopupSurface:(IOSurfaceRef)surface x:(int)x y:(int)y {
  id<MTLTexture> incoming = [self wrapSurface:surface];
  if (!incoming) return NO;
  _popupX = x;
  _popupY = y;
  _popupVisible = YES;
  return [self compose:incoming intoPopup:YES];
}

- (BOOL)hidePopup {
  _popupVisible = NO;
  _popup = nil;
  return [self compose:nil intoPopup:NO];
}

- (void)dealloc {
  if (_latest) CVPixelBufferRelease(_latest);
  if (_pool) CVPixelBufferPoolRelease(_pool);
  if (_textureCache) CFRelease(_textureCache);
}

- (CVPixelBufferRef)copyPixelBuffer {
  std::lock_guard<std::mutex> guard(_lock);
  if (_latest) CVPixelBufferRetain(_latest);
  return _latest;
}

- (void)pushBGRA:(const void*)bgra width:(int)width height:(int)height {
  if (![self ensurePoolWidth:width height:height]) return;
  CVPixelBufferRef buffer = nullptr;
  if (CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, _pool,
                                         &buffer) != kCVReturnSuccess) {
    return;
  }
  CVPixelBufferLockBaseAddress(buffer, 0);
  uint8_t* dst = static_cast<uint8_t*>(CVPixelBufferGetBaseAddress(buffer));
  const size_t dst_stride = CVPixelBufferGetBytesPerRow(buffer);
  const size_t src_stride = static_cast<size_t>(width) * 4;
  const uint8_t* src = static_cast<const uint8_t*>(bgra);
  if (dst_stride == src_stride) {
    memcpy(dst, src, src_stride * height);
  } else {
    for (int y = 0; y < height; ++y) {
      memcpy(dst + y * dst_stride, src + y * src_stride, src_stride);
    }
  }
  CVPixelBufferUnlockBaseAddress(buffer, 0);
  std::lock_guard<std::mutex> guard(_lock);
  if (_latest) CVPixelBufferRelease(_latest);
  _latest = buffer;
}
@end

// --- Platform -----------------------------------------------------------------

namespace {

class MacFrameSink : public bcef::FrameSink {
 public:
  MacFrameSink(NSObject<FlutterTextureRegistry>* registry)
      : registry_(registry), texture_([[BcefTexture alloc] init]) {
    texture_id_ = [registry_ registerTexture:texture_];
  }
  ~MacFrameSink() override { [registry_ unregisterTexture:texture_id_]; }

  int64_t texture_id() const override { return texture_id_; }

  void PushFrame(const void* bgra, int width, int height) override {
    [texture_ pushBGRA:bgra width:width height:height];
    [registry_ textureFrameAvailable:texture_id_];
  }

  bool SupportsAccelerated() const override {
    // BETTER_CHROMIUM_CEF_SOFTWARE=1 forces the CPU path (debugging).
    static const bool forced_software = getenv("BETTER_CHROMIUM_CEF_SOFTWARE") != nullptr;
    return !forced_software && texture_.supportsGpu;
  }

  void PushAcceleratedView(void* surface) override {
    if ([texture_ pushViewSurface:(IOSurfaceRef)surface]) {
      [registry_ textureFrameAvailable:texture_id_];
    }
  }

  void PushAcceleratedPopup(void* surface, int x, int y) override {
    if ([texture_ pushPopupSurface:(IOSurfaceRef)surface x:x y:y]) {
      [registry_ textureFrameAvailable:texture_id_];
    }
  }

  void HideAcceleratedPopup() override {
    if ([texture_ hidePopup]) [registry_ textureFrameAvailable:texture_id_];
  }

 private:
  NSObject<FlutterTextureRegistry>* registry_;
  BcefTexture* texture_;
  int64_t texture_id_ = -1;
};

class MacResponder : public bcef::Responder {
 public:
  explicit MacResponder(FlutterResult result) : result_(result) {}
  ~MacResponder() override {
    if (result_) result_([FlutterError errorWithCode:@"dropped"
                                             message:@"No reply"
                                             details:nil]);
  }
  void Success(const std::string& raw_json) override {
    if (!result_) return;
    result_([NSString stringWithUTF8String:raw_json.c_str()] ?: @"null");
    result_ = nil;
  }
  void Error(const std::string& code, const std::string& message) override {
    if (!result_) return;
    result_([FlutterError
        errorWithCode:[NSString stringWithUTF8String:code.c_str()]
              message:[NSString stringWithUTF8String:message.c_str()]
              details:nil]);
    result_ = nil;
  }

 private:
  FlutterResult result_;
};

class MacPlatform : public bcef::Platform {
 public:
  MacPlatform(NSObject<FlutterPluginRegistrar>* registrar,
              FlutterMethodChannel* channel)
      : registrar_(registrar), channel_(channel) {}

  void StartFallbackTimer() {
    if (fallback_timer_) return;
    // CEF asks for work through OnScheduleMessagePumpWork, but a slow
    // heartbeat guarantees progress even if a request is coalesced away.
    fallback_timer_ = [NSTimer timerWithTimeInterval:1.0 / 30.0
                                             repeats:YES
                                               block:^(NSTimer* timer) {
                                                 bcef::Engine::Get()
                                                     ->DoMessageLoopWork();
                                               }];
    [[NSRunLoop mainRunLoop] addTimer:fallback_timer_
                              forMode:NSRunLoopCommonModes];
  }

  void ScheduleMessagePumpWork(int64_t delay_ms) override {
    dispatch_async(dispatch_get_main_queue(), ^{
      ScheduleOnMain(delay_ms);
    });
  }

  void EmitEvent(const std::string& json) override {
    [channel_ invokeMethod:@"event"
                 arguments:[NSString stringWithUTF8String:json.c_str()]];
  }

  std::unique_ptr<bcef::FrameSink> CreateFrameSink() override {
    return std::make_unique<MacFrameSink>([registrar_ textures]);
  }

  CefWindowHandle GetParentWindowHandle() override {
    NSView* view = registrar_.view;
    return (__bridge void*)view;
  }

  std::string GetSubprocessPath() override { return std::string(); }

  void OnBecamePumpOwner() override { StartFallbackTimer(); }

 private:
  void ScheduleOnMain(int64_t delay_ms) {
    [pump_timer_ invalidate];
    pump_timer_ = nil;
    if (delay_ms <= 0) {
      bcef::Engine::Get()->DoMessageLoopWork();
      return;
    }
    pump_timer_ = [NSTimer timerWithTimeInterval:delay_ms / 1000.0
                                         repeats:NO
                                           block:^(NSTimer* timer) {
                                             bcef::Engine::Get()
                                                 ->DoMessageLoopWork();
                                           }];
    [[NSRunLoop mainRunLoop] addTimer:pump_timer_ forMode:NSRunLoopCommonModes];
  }

  __weak NSObject<FlutterPluginRegistrar>* registrar_;
  FlutterMethodChannel* channel_;
  NSTimer* pump_timer_ = nil;
  NSTimer* fallback_timer_ = nil;
};

CefScopedLibraryLoader* gLibraryLoader = nullptr;
bool gLibraryLoaded = false;

// --- JSON helpers for methods handled before CEF is loaded ---------------------

NSDictionary* ParseArgs(id arguments) {
  if (![arguments isKindOfClass:[NSString class]]) return @{};
  NSData* data = [(NSString*)arguments dataUsingEncoding:NSUTF8StringEncoding];
  id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
  return [obj isKindOfClass:[NSDictionary class]] ? obj : @{};
}

NSString* ArgString(NSDictionary* args, NSString* key) {
  id v = args[key];
  return [v isKindOfClass:[NSString class]] ? v : @"";
}

NSString* ToJson(id obj) {
  NSData* data = [NSJSONSerialization dataWithJSONObject:obj
                                                 options:NSJSONWritingFragmentsAllowed
                                                   error:nil];
  return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]
              : @"null";
}

// --- Password store (login keychain) ------------------------------------------
//
// One generic-password item per credential. The account attribute is
// "<origin>\n<username>"; the secret never leaves the keychain except through
// passwordGet, which the Dart side only calls to fill a field the user chose.

NSString* PasswordService() {
  NSString* bundle = NSBundle.mainBundle.bundleIdentifier ?: @"BetterChromium";
  return [bundle stringByAppendingString:@" Saved Passwords"];
}

NSString* PasswordAccount(NSString* origin, NSString* username) {
  return [NSString stringWithFormat:@"%@\n%@", origin, username];
}

NSMutableDictionary* PasswordQuery(NSString* origin, NSString* username) {
  NSMutableDictionary* q = [@{
    (id)kSecClass : (id)kSecClassGenericPassword,
    (id)kSecAttrService : PasswordService(),
  } mutableCopy];
  if (origin) q[(id)kSecAttrAccount] = PasswordAccount(origin, username ?: @"");
  return q;
}

OSStatus PasswordSave(NSString* origin, NSString* username, NSString* password) {
  NSData* secret = [password dataUsingEncoding:NSUTF8StringEncoding];
  NSMutableDictionary* q = PasswordQuery(origin, username);
  OSStatus status = SecItemUpdate((__bridge CFDictionaryRef)q,
                                  (__bridge CFDictionaryRef)@{(id)kSecValueData : secret});
  if (status == errSecItemNotFound) {
    q[(id)kSecValueData] = secret;
    q[(id)kSecAttrLabel] = [NSString stringWithFormat:@"%@ (%@)", origin, username];
    status = SecItemAdd((__bridge CFDictionaryRef)q, nullptr);
  }
  return status;
}

NSArray* PasswordList(NSString* originFilter) {
  NSMutableDictionary* q = PasswordQuery(nil, nil);
  q[(id)kSecMatchLimit] = (id)kSecMatchLimitAll;
  q[(id)kSecReturnAttributes] = @YES;
  CFTypeRef result = nullptr;
  if (SecItemCopyMatching((__bridge CFDictionaryRef)q, &result) != errSecSuccess) {
    return @[];
  }
  NSArray* items = (__bridge_transfer NSArray*)result;
  NSMutableArray* out = [NSMutableArray array];
  for (NSDictionary* item in items) {
    NSString* account = item[(id)kSecAttrAccount];
    NSRange nl = [account rangeOfString:@"\n"];
    if (nl.location == NSNotFound) continue;
    NSString* origin = [account substringToIndex:nl.location];
    if (originFilter.length && ![origin isEqualToString:originFilter]) continue;
    NSDate* modified = item[(id)kSecAttrModificationDate];
    NSDate* created = item[(id)kSecAttrCreationDate];
    [out addObject:@{
      @"origin" : origin,
      @"username" : [account substringFromIndex:nl.location + 1],
      @"created" : @((created ?: NSDate.date).timeIntervalSince1970),
      @"modified" : @((modified ?: NSDate.date).timeIntervalSince1970),
    }];
  }
  return out;
}

NSString* PasswordGet(NSString* origin, NSString* username) {
  NSMutableDictionary* q = PasswordQuery(origin, username);
  q[(id)kSecReturnData] = @YES;
  q[(id)kSecMatchLimit] = (id)kSecMatchLimitOne;
  CFTypeRef result = nullptr;
  if (SecItemCopyMatching((__bridge CFDictionaryRef)q, &result) != errSecSuccess) {
    return nil;
  }
  NSData* data = (__bridge_transfer NSData*)result;
  return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

// --- Incoming URLs (default browser) -------------------------------------------

NSMutableArray<NSString*>* gPendingUrls = [NSMutableArray array];
NSHashTable* gPluginInstances = [NSHashTable weakObjectsHashTable];

}  // namespace

@interface BcefUrlEventHandler : NSObject
@end

@implementation BcefUrlEventHandler
- (void)handleGetURL:(NSAppleEventDescriptor*)event
      withReplyEvent:(NSAppleEventDescriptor*)reply {
  NSString* url = [[event paramDescriptorForKeyword:keyDirectObject] stringValue];
  if (url.length == 0) return;
  [gPendingUrls addObject:url];
  // Ask Dart to collect them (it may not be listening yet; the URLs stay
  // queued until "takePendingUrls" is called).
  for (BetterChromiumCefPlugin* plugin in gPluginInstances) {
    [plugin emitJson:ToJson(@{@"type" : @"openUrlsAvailable"})];
    break;  // the first (main) window handles new URLs
  }
}
@end

// --- Plugin -------------------------------------------------------------------

@implementation BetterChromiumCefPlugin {
  std::unique_ptr<MacPlatform> _platform;
  FlutterMethodChannel* _channel;
}

static BcefUrlEventHandler* gUrlHandler = nil;

+ (void)registerWithRegistrar:(NSObject<FlutterPluginRegistrar>*)registrar {
  FlutterMethodChannel* channel =
      [FlutterMethodChannel methodChannelWithName:@"better_chromium_cef"
                                  binaryMessenger:[registrar messenger]];
  BetterChromiumCefPlugin* instance = [[BetterChromiumCefPlugin alloc] init];
  instance->_channel = channel;
  instance->_platform = std::make_unique<MacPlatform>(registrar, channel);
  bcef::Engine::Get()->AddPlatform(instance->_platform.get());
  [gPluginInstances addObject:instance];
  [registrar addMethodCallDelegate:instance channel:channel];
  [registrar publish:instance];
  [[NSNotificationCenter defaultCenter]
      addObserver:instance
         selector:@selector(applicationWillTerminate:)
             name:NSApplicationWillTerminateNotification
           object:nil];
  if (!gUrlHandler) {
    gUrlHandler = [[BcefUrlEventHandler alloc] init];
    [[NSAppleEventManager sharedAppleEventManager]
        setEventHandler:gUrlHandler
            andSelector:@selector(handleGetURL:withReplyEvent:)
          forEventClass:kInternetEventClass
             andEventID:kAEGetURL];
  }
}

- (void)detachFromEngineForRegistrar:(NSObject<FlutterPluginRegistrar>*)registrar {
  [[NSNotificationCenter defaultCenter] removeObserver:self];
  [gPluginInstances removeObject:self];
  if (_platform) {
    bcef::Engine::Get()->RemovePlatform(_platform.get(), /*shutdown_when_last=*/false);
    _platform.reset();
  }
}

- (void)emitJson:(NSString*)json {
  [_channel invokeMethod:@"event" arguments:json];
}

- (void)applicationWillTerminate:(NSNotification*)notification {
  if (gLibraryLoaded) bcef::Engine::Get()->Shutdown();
}

// Methods that never touch CEF, so they work before initialize().
- (BOOL)handlePlatformCall:(FlutterMethodCall*)call result:(FlutterResult)result {
  NSString* method = call.method;
  NSDictionary* args = ParseArgs(call.arguments);
  if ([method isEqualToString:@"passwordSave"]) {
    OSStatus status = PasswordSave(ArgString(args, @"origin"), ArgString(args, @"username"),
                                   ArgString(args, @"password"));
    if (status == errSecSuccess) {
      result(@"true");
    } else {
      result([FlutterError errorWithCode:@"keychain_error"
                                 message:[NSString stringWithFormat:@"OSStatus %d", (int)status]
                                 details:nil]);
    }
  } else if ([method isEqualToString:@"passwordList"]) {
    result(ToJson(PasswordList(ArgString(args, @"origin"))));
  } else if ([method isEqualToString:@"passwordGet"]) {
    NSString* secret = PasswordGet(ArgString(args, @"origin"), ArgString(args, @"username"));
    result(secret ? ToJson(secret) : @"null");
  } else if ([method isEqualToString:@"passwordDelete"]) {
    SecItemDelete((__bridge CFDictionaryRef)PasswordQuery(ArgString(args, @"origin"),
                                                          ArgString(args, @"username")));
    result(@"null");
  } else if ([method isEqualToString:@"isDefaultBrowser"]) {
    NSURL* handler = [NSWorkspace.sharedWorkspace
        URLForApplicationToOpenURL:[NSURL URLWithString:@"https://example.com"]];
    BOOL isDefault = handler && [handler.URLByStandardizingPath.path
                                    isEqualToString:NSBundle.mainBundle.bundleURL
                                                        .URLByStandardizingPath.path];
    result(isDefault ? @"true" : @"false");
  } else if ([method isEqualToString:@"setAsDefaultBrowser"]) {
    NSURL* app = NSBundle.mainBundle.bundleURL;
    // macOS asks the user to confirm each scheme.
    [NSWorkspace.sharedWorkspace
        setDefaultApplicationAtURL:app
          toOpenURLsWithScheme:@"http"
             completionHandler:^(NSError* httpError) {
               [NSWorkspace.sharedWorkspace
                   setDefaultApplicationAtURL:app
                     toOpenURLsWithScheme:@"https"
                        completionHandler:^(NSError* httpsError) {
                          dispatch_async(dispatch_get_main_queue(), ^{
                            NSError* error = httpError ?: httpsError;
                            if (error) {
                              result([FlutterError errorWithCode:@"default_browser"
                                                         message:error.localizedDescription
                                                         details:nil]);
                            } else {
                              result(@"true");
                            }
                          });
                        }];
             }];
  } else if ([method isEqualToString:@"takePendingUrls"]) {
    NSArray* urls = [gPendingUrls copy];
    [gPendingUrls removeAllObjects];
    result(ToJson(urls));
  } else if ([method isEqualToString:@"broadcast"]) {
    NSString* json = ToJson(@{
      @"type" : @"broadcast",
      @"topic" : ArgString(args, @"topic"),
      @"payload" : ArgString(args, @"payload"),
    });
    for (BetterChromiumCefPlugin* plugin in gPluginInstances) [plugin emitJson:json];
    result(@"null");
  } else {
    return NO;
  }
  return YES;
}

- (void)handleMethodCall:(FlutterMethodCall*)call result:(FlutterResult)result {
  if ([self handlePlatformCall:call result:result]) return;
  const std::string method = call.method.UTF8String;
  std::string args;
  if ([call.arguments isKindOfClass:[NSString class]]) {
    args = [(NSString*)call.arguments UTF8String];
  }

  if (!gLibraryLoaded) {
    if (method == "isInitialized") {
      result(@"false");
      return;
    }
    if (method != "initialize") {
      result([FlutterError errorWithCode:@"not_initialized"
                                 message:@"Call BetterChromium.initialize() first"
                                 details:nil]);
      return;
    }
    gLibraryLoader = new CefScopedLibraryLoader();
    if (!gLibraryLoader->LoadInMain()) {
      delete gLibraryLoader;
      gLibraryLoader = nullptr;
      result([FlutterError
          errorWithCode:@"framework_missing"
                message:@"Chromium Embedded Framework.framework was not found "
                        @"in the app bundle. Add BetterChromiumCef.post_install"
                        @"(installer) to macos/Podfile and rebuild (see README)."
                details:nil]);
      return;
    }
    gLibraryLoaded = true;
    BcefInstallCefAppProtocol();
  }

  auto responder = std::make_shared<MacResponder>(result);
  bcef::Engine::Get()->HandleMethodCall(_platform.get(), method, args, responder);
}

@end
