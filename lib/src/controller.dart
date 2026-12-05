import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'better_chromium.dart';
import 'events.dart';
import 'keys.dart';
import 'native_bridge.dart';
import 'profile.dart';

/// Receives messages posted by page JavaScript through
/// `window.<name>.postMessage(...)`.
class JavaScriptChannel {
  JavaScriptChannel({
    required this.name,
    required this.onMessageReceived,
    this.allowedOrigins = const {},
  }) : assert(RegExp(r'^[A-Za-z_$][A-Za-z0-9_$]*$').hasMatch(name));

  /// Global name exposed to pages (`window.<name>`).
  final String name;

  /// Only frames whose `location.origin` is listed can see the channel.
  /// Empty means every origin, which lets any site you load call into Dart.
  final Set<String> allowedOrigins;

  final void Function(JavaScriptMessage message) onMessageReceived;
}

/// Result of [ChromiumController.evaluateJavaScript] when the page threw.
class JavaScriptException implements Exception {
  JavaScriptException(this.message, {this.details});
  final String message;
  final Map<String, dynamic>? details;
  @override
  String toString() => 'JavaScriptException: $message';
}

/// Controls one Chromium tab.
///
/// The native browser is created lazily, the first time a [ChromiumView]
/// lays it out or when [ensureCreated] is awaited (e.g. by automation that
/// never shows the tab). All navigation/state getters update through
/// [ChangeNotifier].
class ChromiumController extends ChangeNotifier {
  ChromiumController({
    this._profile,
    this.initialUrl = 'about:blank',
    this.backgroundColor,
    this.frameRate,
    this.onJavaScriptDialog,
    this.onContextMenu,
    this.onNewWindow,
    this.onPermissionRequest,
    this.onMediaAccessRequest,
    this._muted = false,
  }) : _url = initialUrl;

  final BrowserProfile? _profile;

  /// URL loaded when the native browser is created.
  final String initialUrl;
  final Color? backgroundColor;
  final int? frameRate;

  /// Answers `alert/confirm/prompt/beforeunload`. Without a handler alerts
  /// are acknowledged, `confirm`/`prompt` are cancelled and `beforeunload`
  /// is allowed to leave.
  FutureOr<JsDialogResponse> Function(JsDialogRequest request)?
  onJavaScriptDialog;

  /// Shows a context menu and returns the chosen command id (or null to
  /// cancel). Without a handler no menu is shown.
  FutureOr<int?> Function(ContextMenuRequest request)? onContextMenu;

  /// `window.open`, `target=_blank`, middle clicks... Without a handler the
  /// URL opens in this tab.
  void Function(NewWindowRequest request)? onNewWindow;

  /// Site permission prompts (geolocation, notifications, ...). Denied
  /// without a handler.
  FutureOr<PermissionDecision> Function(PermissionRequest request)?
  onPermissionRequest;

  /// Camera/microphone/screen capture. Returns the granted
  /// [MediaPermission] bits; denied without a handler.
  FutureOr<int> Function(MediaAccessRequest request)? onMediaAccessRequest;

  NativeBridge get _bridge => NativeBridge.instance;

  // --- State -----------------------------------------------------------------

  int? _browserId;
  int? _textureId;
  Future<void>? _creating;
  bool _disposed = false;
  bool _closed = false;
  BrowserProfile? _resolvedProfile;
  Size _size = const Size(1280, 800);
  double _scale = 1;

  String _url;
  String _title = '';
  bool _isLoading = false;
  bool _canGoBack = false;
  bool _canGoForward = false;
  double _progress = 0;
  List<String> _faviconUrls = const [];
  MouseCursor _cursor = SystemMouseCursors.basic;
  String _statusMessage = '';
  String _tooltip = '';
  bool _fullscreen = false;
  bool _muted;
  double _zoomLevel = 0;
  LoadError? _lastError;
  bool _crashed = false;
  SecurityState _security = SecurityState.unknown;

  int? get browserId => _browserId;
  int? get textureId => _textureId;
  bool get isCreated => _browserId != null;
  bool get isClosed => _closed;
  BrowserProfile? get profile => _resolvedProfile ?? _profile;
  Size get size => _size;

  String get url => _url;
  String get title => _title;
  bool get isLoading => _isLoading;
  bool get canGoBack => _canGoBack;
  bool get canGoForward => _canGoForward;

  /// 0.0-1.0 while loading.
  double get progress => _progress;
  List<String> get faviconUrls => _faviconUrls;
  MouseCursor get cursor => _cursor;

  /// Link hover target, as shown in a browser's status bubble.
  String get statusMessage => _statusMessage;
  String get tooltip => _tooltip;
  bool get isFullscreen => _fullscreen;
  bool get isMuted => _muted;
  double get zoomLevel => _zoomLevel;

  /// Last main-frame load error, cleared when the next load starts.
  LoadError? get lastError => _lastError;

  /// True after the renderer crashed until the next successful load.
  bool get isCrashed => _crashed;

  /// Connection security of the current page, as Chromium's address bar
  /// would show it (lock, "Not secure", certificate errors).
  SecurityState get security => _security;

  // --- Streams -----------------------------------------------------------------

  final _console = StreamController<ConsoleMessage>.broadcast();
  final _loadStart = StreamController<String>.broadcast();
  final _loadEnd =
      StreamController<({String url, int httpStatusCode})>.broadcast();
  final _loadError = StreamController<LoadError>.broadcast();
  final _downloads = StreamController<DownloadItem>.broadcast();
  final _find = StreamController<FindResult>.broadcast();
  final _cdp = StreamController<CdpEvent>.broadcast();
  final _crash = StreamController<RenderProcessTerminated>.broadcast();
  final _closedEvents = StreamController<void>.broadcast();
  final _jsDialogs = StreamController<JsDialogRequest>.broadcast();

  Stream<ConsoleMessage> get onConsoleMessage => _console.stream;
  Stream<String> get onLoadStart => _loadStart.stream;
  Stream<({String url, int httpStatusCode})> get onLoadEnd => _loadEnd.stream;
  Stream<LoadError> get onLoadError => _loadError.stream;

  /// Every update of every download started from this tab.
  Stream<DownloadItem> get onDownload => _downloads.stream;
  Stream<FindResult> get onFindResult => _find.stream;

  /// CDP events for methods passed to [subscribeCdpEvents].
  Stream<CdpEvent> get onCdpEvent => _cdp.stream;
  Stream<RenderProcessTerminated> get onRenderProcessTerminated =>
      _crash.stream;
  Stream<void> get onClosed => _closedEvents.stream;

  /// Every JavaScript dialog the page opened (also those auto-answered).
  Stream<JsDialogRequest> get onJavaScriptDialogShown => _jsDialogs.stream;

  final Map<int, DownloadItem> _downloadItems = {};
  List<DownloadItem> get downloads => List.unmodifiable(_downloadItems.values);

  // --- Lifecycle -----------------------------------------------------------

  /// Creates the native browser if needed. [size] is in logical pixels.
  Future<void> ensureCreated({Size? size, double? devicePixelRatio}) {
    if (_closed) {
      return Future.error(StateError('ChromiumController was closed'));
    }
    if (size != null && !size.isEmpty) _size = size;
    if (devicePixelRatio != null && devicePixelRatio > 0) {
      _scale = devicePixelRatio;
    }
    return _creating ??= _create();
  }

  Future<void> _create() async {
    await BetterChromium.initialize();
    final profile = _resolvedProfile =
        _profile ?? await BrowserProfile.defaultProfile();
    final result = await _bridge.invoke('createBrowser', {
      'profileId': profile.id,
      'url': initialUrl,
      'width': _size.width.round(),
      'height': _size.height.round(),
      'scale': _scale,
      if (frameRate != null) 'frameRate': frameRate,
      if (backgroundColor != null)
        'backgroundColor': backgroundColor!.toARGB32(),
    }) as Map<String, dynamic>;
    final id = result['browserId'] as int;
    _browserId = id;
    _textureId = (result['textureId'] as num).toInt();
    _bridge.addBrowserListener(id, _onEvent);
    if (_disposed) {
      await _invoke('closeBrowser');
      return;
    }
    if (_muted) await _invoke('setAudioMuted', {'muted': true});
    // Security state for the address bar lock. Failure is not fatal.
    callCdp('Security.enable').catchError((_) => <String, dynamic>{});
    await _resubscribeCdp();
    notifyListeners();
  }

  Future<dynamic> _invoke(String method, [Map<String, Object?>? args]) {
    final id = _browserId;
    if (id == null) {
      return Future.error(
        StateError(
          'ChromiumController.$method called before the browser was created; '
          'await ensureCreated() first',
        ),
      );
    }
    return _bridge.invoke(method, {'browserId': id, ...?args});
  }

  Future<dynamic> _invokeWhenReady(
    String method, [
    Map<String, Object?>? args,
  ]) async {
    await ensureCreated();
    return _invoke(method, args);
  }

  /// Closes the tab. The controller cannot be reused afterwards.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    final id = _browserId;
    if (id != null) {
      try {
        await _bridge.invoke('closeBrowser', {'browserId': id});
      } on ChromiumException {
        // Already gone.
      }
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    close();
    super.dispose();
  }

  // --- Navigation ----------------------------------------------------------

  Future<void> loadUrl(String url) async {
    _url = url;
    await _invokeWhenReady('loadUrl', {'url': url});
  }

  /// Loads [html] as a `data:` URL. Relative URLs inside it cannot resolve;
  /// use absolute URLs or serve the page from a local server instead.
  Future<void> loadHtmlString(String html) => loadUrl(
    'data:text/html;charset=utf-8;base64,${base64Encode(utf8.encode(html))}',
  );

  Future<void> goBack() => _invokeWhenReady('goBack');
  Future<void> goForward() => _invokeWhenReady('goForward');
  Future<void> reload({bool ignoreCache = false}) =>
      _invokeWhenReady('reload', {'ignoreCache': ignoreCache});
  Future<void> stopLoading() => _invokeWhenReady('stop');

  // --- JavaScript ----------------------------------------------------------

  /// Runs [code] in the main frame without waiting for a result.
  Future<void> executeJavaScript(String code) =>
      _invokeWhenReady('executeJavaScript', {'code': code});

  /// Evaluates [expression] in the main frame and returns its JSON value.
  /// Promises are awaited. Throws [JavaScriptException] if the page throws.
  Future<Object?> evaluateJavaScript(
    String expression, {
    Duration? timeout,
    bool userGesture = true,
  }) async {
    final result = await callCdp('Runtime.evaluate', {
      'expression': expression,
      'returnByValue': true,
      'awaitPromise': true,
      'userGesture': userGesture,
      if (timeout != null) 'timeout': timeout.inMilliseconds,
    });
    final exception = result['exceptionDetails'];
    if (exception is Map<String, dynamic>) {
      final ex = exception['exception'];
      final description = ex is Map ? ex['description'] ?? ex['value'] : null;
      throw JavaScriptException(
        '${description ?? exception['text'] ?? 'Uncaught exception'}',
        details: exception,
      );
    }
    final value = result['result'];
    return value is Map<String, dynamic> ? value['value'] : null;
  }

  /// Sends a raw Chrome DevTools Protocol command to this tab, or to the
  /// child session [sessionId] (for example a cross-origin iframe attached
  /// with `Target.setAutoAttach` in flatten mode).
  Future<Map<String, dynamic>> callCdp(
    String method, [
    Map<String, Object?> params = const {},
    String? sessionId,
  ]) async {
    try {
      final r = await _invokeWhenReady('cdp', {
        'method': method,
        'params': params,
        'sessionId': ?sessionId,
      });
      return r is Map<String, dynamic> ? r : <String, dynamic>{};
    } on ChromiumException catch (e) {
      if (e.code == 'cdp_error') {
        String message = e.message;
        try {
          final decoded = jsonDecode(e.message);
          if (decoded is Map && decoded['message'] != null) {
            message = '${decoded['message']}';
          }
        } on FormatException {
          // Keep the raw message.
        }
        throw ChromiumException('cdp_error', '$method: $message');
      }
      rethrow;
    }
  }

  final Map<String, int> _cdpSubscriptions = {};

  /// Starts forwarding CDP events to [onCdpEvent]. Accepts exact names
  /// (`Network.requestWillBeSent`), whole domains (`Network.*`) or `*`.
  /// Enabling a domain (e.g. `Network.enable`) is up to you.
  Future<void> subscribeCdpEvents(Iterable<String> events) async {
    for (final e in events) {
      _cdpSubscriptions[e] = (_cdpSubscriptions[e] ?? 0) + 1;
    }
    if (isCreated) await _resubscribeCdp();
  }

  Future<void> unsubscribeCdpEvents(Iterable<String> events) async {
    for (final e in events) {
      final n = (_cdpSubscriptions[e] ?? 0) - 1;
      if (n <= 0) {
        _cdpSubscriptions.remove(e);
      } else {
        _cdpSubscriptions[e] = n;
      }
    }
    if (isCreated) await _resubscribeCdp();
  }

  Future<void> _resubscribeCdp() => _invoke('cdpSubscribe', {
    'events': [
      ..._cdpSubscriptions.keys,
      if (_channels.isNotEmpty) 'Runtime.bindingCalled',
      'Security.visibleSecurityStateChanged',
    ],
  });

  final Map<String, JavaScriptChannel> _channels = {};
  final Map<String, String> _channelScripts = {};

  static String _bindingName(String channel) => '__bcef_channel_$channel';

  /// Exposes `window.<name>.postMessage(string)` to pages (current page and
  /// every future navigation). Uses the DevTools `Runtime.addBinding`
  /// mechanism, so it works in every frame without a renderer extension.
  Future<void> addJavaScriptChannel(JavaScriptChannel channel) async {
    await ensureCreated();
    if (_channels.containsKey(channel.name)) {
      await removeJavaScriptChannel(channel.name);
    }
    _channels[channel.name] = channel;
    final binding = _bindingName(channel.name);
    await callCdp('Runtime.addBinding', {'name': binding});
    final source =
        '''
(() => {
  const binding = globalThis[${jsonEncode(binding)}];
  if (typeof binding !== 'function') return;
  try { delete globalThis[${jsonEncode(binding)}]; } catch (_) {}
  const allowed = ${jsonEncode(channel.allowedOrigins.toList())};
  if (allowed.length && !allowed.includes(location.origin)) return;
  const api = Object.freeze({
    postMessage(message) {
      const m = typeof message === 'string' ? message : JSON.stringify(message);
      binding(JSON.stringify({o: location.origin, m}));
    },
  });
  Object.defineProperty(globalThis, ${jsonEncode(channel.name)}, {value: api, configurable: true});
})();''';
    final added = await callCdp('Page.addScriptToEvaluateOnNewDocument', {
      'source': source,
      'runImmediately': true,
    });
    _channelScripts[channel.name] = added['identifier'] as String? ?? '';
    await _resubscribeCdp();
  }

  Future<void> removeJavaScriptChannel(String name) async {
    if (_channels.remove(name) == null) return;
    final script = _channelScripts.remove(name);
    if (script != null && script.isNotEmpty) {
      await callCdp('Page.removeScriptToEvaluateOnNewDocument', {
        'identifier': script,
      });
    }
    await callCdp('Runtime.removeBinding', {'name': _bindingName(name)});
    await executeJavaScript(
      'try { delete window[${jsonEncode(name)}]; } catch (_) {}',
    );
    await _resubscribeCdp();
  }

  /// Runs [source] at document start in every frame of every future page.
  /// Returns an id for [removeUserScript].
  Future<String> addUserScript(
    String source, {
    bool runImmediately = false,
  }) async {
    final r = await callCdp('Page.addScriptToEvaluateOnNewDocument', {
      'source': source,
      'runImmediately': runImmediately,
    });
    return r['identifier'] as String? ?? '';
  }

  Future<void> removeUserScript(String id) =>
      callCdp('Page.removeScriptToEvaluateOnNewDocument', {'identifier': id});

  /// Overrides the user agent for this tab only.
  Future<void> setUserAgent(String userAgent, {String? acceptLanguage}) =>
      callCdp('Emulation.setUserAgentOverride', {
        'userAgent': userAgent,
        'acceptLanguage': ?acceptLanguage,
      });

  // --- Tools ---------------------------------------------------------------

  /// Opens Chromium DevTools in a separate native window. [inspectAt] (view
  /// coordinates) selects the element under that point.
  Future<void> openDevTools({Offset? inspectAt}) => _invokeWhenReady(
    'openDevTools',
    {'x': inspectAt?.dx.round() ?? -1, 'y': inspectAt?.dy.round() ?? -1},
  );
  Future<void> closeDevTools() => _invokeWhenReady('closeDevTools');
  Future<bool> hasDevTools() async =>
      await _invokeWhenReady('hasDevTools') == true;

  /// Highlights matches of [text]; results arrive on [onFindResult].
  Future<void> find(
    String text, {
    bool forward = true,
    bool matchCase = false,
    bool findNext = false,
  }) => _invokeWhenReady('find', {
    'text': text,
    'forward': forward,
    'matchCase': matchCase,
    'findNext': findNext,
  });

  Future<void> stopFinding({bool clearSelection = true}) =>
      _invokeWhenReady('stopFinding', {'clearSelection': clearSelection});

  /// Chromium zoom level: 0 is 100%, each step is ×1.2.
  Future<void> setZoomLevel(double level) async {
    await _invokeWhenReady('setZoomLevel', {'level': level});
    _zoomLevel = level;
    notifyListeners();
  }

  Future<void> setAudioMuted(bool muted) async {
    _muted = muted;
    notifyListeners();
    if (isCreated) await _invoke('setAudioMuted', {'muted': muted});
  }

  /// Saves the page as a PDF at [path]. Returns true on success.
  Future<bool> printToPdf(
    String path, {
    bool landscape = false,
    bool printBackground = true,
  }) async {
    final r = await _invokeWhenReady('printToPdf', {
      'path': path,
      'landscape': landscape,
      'printBackground': printBackground,
    });
    return r is Map && r['ok'] == true;
  }

  /// Captures the page as PNG (or JPEG with [jpegQuality]).
  Future<Uint8List> screenshot({
    bool fullPage = false,
    int? jpegQuality,
  }) async {
    Map<String, Object?>? clip;
    if (fullPage) {
      final metrics = await callCdp('Page.getLayoutMetrics');
      final content =
          (metrics['cssContentSize'] ?? metrics['contentSize'])
              as Map<String, dynamic>;
      clip = {
        'x': 0,
        'y': 0,
        'width': content['width'],
        'height': content['height'],
        'scale': 1,
      };
    }
    final r = await callCdp('Page.captureScreenshot', {
      'format': jpegQuality == null ? 'png' : 'jpeg',
      'quality': ?jpegQuality,
      'clip': ?clip,
      'captureBeyondViewport': fullPage,
    });
    return base64Decode(r['data'] as String);
  }

  /// Starts downloading [url] in this tab's profile.
  Future<void> startDownload(String url) =>
      _invokeWhenReady('startDownload', {'url': url});

  Future<void> cancelDownload(int id) => _invokeWhenReady('downloadControl', {
    'downloadId': id,
    'action': 'cancel',
  });
  Future<void> pauseDownload(int id) => _invokeWhenReady('downloadControl', {
    'downloadId': id,
    'action': 'pause',
  });
  Future<void> resumeDownload(int id) => _invokeWhenReady('downloadControl', {
    'downloadId': id,
    'action': 'resume',
  });

  /// Clipboard/editing commands on the focused frame.
  Future<void> editCommand(String command) =>
      _invokeWhenReady('editCommand', {'command': command});

  // --- Input & view (used by ChromiumView) -----------------------------------

  /// Updates the view size in logical pixels.
  void resize(Size size, double devicePixelRatio) {
    if (size.isEmpty) return;
    final changed = size != _size || devicePixelRatio != _scale;
    _size = size;
    _scale = devicePixelRatio;
    if (changed && isCreated && !_closed) {
      _invoke('resize', {
        'width': size.width.round(),
        'height': size.height.round(),
        'scale': devicePixelRatio,
      });
    }
  }

  /// Hidden tabs stop painting and throttle timers.
  Future<void> setVisible(bool visible) async {
    if (isCreated && !_closed) {
      await _invoke('setVisible', {'visible': visible});
    }
  }

  Future<void> setFocused(bool focused) async {
    if (isCreated && !_closed) {
      await _invoke('setFocus', {'focused': focused});
    }
  }

  /// Native mouse event. [position] is in logical view coordinates.
  void sendMouseEvent({
    required String kind,
    required Offset position,
    int button = 0,
    int clickCount = 1,
    int modifiers = 0,
    Offset delta = Offset.zero,
  }) {
    if (!isCreated || _closed) return;
    _invoke('mouse', {
      'kind': kind,
      'x': position.dx,
      'y': position.dy,
      'button': button,
      'clickCount': clickCount,
      'modifiers': modifiers,
      'dx': delta.dx,
      'dy': delta.dy,
    });
  }

  /// Dispatches a key through CDP `Input.dispatchKeyEvent`.
  Future<void> dispatchKey({
    required String type,
    required DomKey key,
    int modifiers = 0,
    bool autoRepeat = false,
    List<String> commands = const [],
  }) async {
    final hasText =
        key.text != null &&
        type == 'keyDown' &&
        (modifiers & (CdpModifiers.control | CdpModifiers.meta)) == 0;
    await callCdp('Input.dispatchKeyEvent', {
      'type': hasText ? 'keyDown' : (type == 'keyDown' ? 'rawKeyDown' : type),
      'modifiers': modifiers,
      'key': key.key,
      'code': key.code,
      'windowsVirtualKeyCode': key.keyCode,
      'nativeVirtualKeyCode': key.keyCode,
      'autoRepeat': autoRepeat,
      if (hasText) 'text': key.text,
      if (hasText) 'unmodifiedText': key.text,
      if (commands.isNotEmpty) 'commands': commands,
    });
  }

  /// Inserts text as if typed through an IME.
  Future<void> insertText(String text) =>
      callCdp('Input.insertText', {'text': text});

  static const Map<String, String> _macEditShortcuts = {
    'a': 'selectAll',
    'c': 'copy',
    'x': 'cut',
    'v': 'paste',
    'z': 'undo',
  };

  /// Forwards a Flutter key event. Returns true if the page consumed it.
  bool handleKeyEvent(KeyEvent event) {
    if (!isCreated || _closed) return false;
    final key = domKeyForEvent(event);
    if (key == null) return false;
    final modifiers = currentCdpModifiers();
    // macOS editing shortcuts are menu commands in Chrome, not key events.
    if (defaultTargetPlatform == TargetPlatform.macOS &&
        event is KeyDownEvent &&
        modifiers & CdpModifiers.meta != 0) {
      final letter = key.key.toLowerCase();
      if (letter == 'z' && modifiers & CdpModifiers.shift != 0) {
        editCommand('redo');
        return true;
      }
      final command = _macEditShortcuts[letter];
      if (command != null && modifiers & ~CdpModifiers.meta == 0) {
        editCommand(command);
        return true;
      }
    }
    switch (event) {
      case KeyDownEvent():
        dispatchKey(type: 'keyDown', key: key, modifiers: modifiers);
      case KeyRepeatEvent():
        dispatchKey(
          type: 'keyDown',
          key: key,
          modifiers: modifiers,
          autoRepeat: true,
        );
      case KeyUpEvent():
        dispatchKey(type: 'keyUp', key: key, modifiers: modifiers);
    }
    return true;
  }

  // --- Events ----------------------------------------------------------------

  void _onEvent(Map<String, dynamic> e) {
    switch (e['type']) {
      case 'addressChange':
        _url = e['url'] as String? ?? _url;
        notifyListeners();
      case 'titleChange':
        _title = e['title'] as String? ?? '';
        notifyListeners();
      case 'faviconChange':
        _faviconUrls = [for (final u in e['urls'] as List) u as String];
        notifyListeners();
      case 'loadingState':
        _isLoading = e['isLoading'] == true;
        _canGoBack = e['canGoBack'] == true;
        _canGoForward = e['canGoForward'] == true;
        if (!_isLoading) _progress = 1;
        notifyListeners();
      case 'loadingProgress':
        _progress = (e['progress'] as num?)?.toDouble() ?? 0;
        notifyListeners();
      case 'loadStart':
        _lastError = null;
        _loadStart.add(e['url'] as String? ?? '');
      case 'loadEnd':
        _crashed = false;
        _loadEnd.add((
          url: e['url'] as String? ?? '',
          httpStatusCode: (e['httpStatusCode'] as num?)?.toInt() ?? 0,
        ));
      case 'loadError':
        final err = LoadError(
          url: e['url'] as String? ?? '',
          errorCode: (e['errorCode'] as num?)?.toInt() ?? 0,
          errorText: e['errorText'] as String? ?? '',
        );
        _lastError = err;
        _loadError.add(err);
        notifyListeners();
      case 'cursor':
        _cursor = _cursorFor(e['cursor'] as String? ?? 'basic');
        notifyListeners();
      case 'statusMessage':
        _statusMessage = e['text'] as String? ?? '';
        notifyListeners();
      case 'tooltip':
        _tooltip = e['text'] as String? ?? '';
        notifyListeners();
      case 'fullscreenChange':
        _fullscreen = e['fullscreen'] == true;
        notifyListeners();
      case 'console':
        _console.add(ConsoleMessage.fromEvent(e));
      case 'newWindow':
        _handleNewWindow(e);
      case 'jsDialog':
        _handleJsDialog(e);
      case 'contextMenu':
        _handleContextMenu(e);
      case 'permissionPrompt':
        _handlePermission(e);
      case 'mediaAccessRequest':
        _handleMediaAccess(e);
      case 'downloadStarted':
        final item = DownloadItem(
          id: (e['downloadId'] as num).toInt(),
          url: e['url'] as String? ?? '',
          path: e['path'] as String? ?? '',
          suggestedName: e['suggestedName'] as String? ?? '',
          receivedBytes: 0,
          totalBytes: (e['totalBytes'] as num?)?.toInt() ?? -1,
          percent: 0,
          currentSpeed: 0,
          state: DownloadState.inProgress,
        );
        _downloadItems[item.id] = item;
        _downloads.add(item);
        notifyListeners();
      case 'downloadUpdated':
        final id = (e['downloadId'] as num).toInt();
        final previous =
            _downloadItems[id] ??
            DownloadItem(
              id: id,
              url: e['url'] as String? ?? '',
              path: '',
              suggestedName: '',
              receivedBytes: 0,
              totalBytes: -1,
              percent: 0,
              currentSpeed: 0,
              state: DownloadState.inProgress,
            );
        final state = e['isComplete'] == true
            ? DownloadState.complete
            : e['isCanceled'] == true
            ? DownloadState.canceled
            : e['isInterrupted'] == true
            ? DownloadState.interrupted
            : DownloadState.inProgress;
        final fullPath = e['fullPath'] as String? ?? '';
        final item = previous.copyWith(
          path: fullPath.isEmpty ? null : fullPath,
          receivedBytes: (e['receivedBytes'] as num?)?.toInt(),
          totalBytes: (e['totalBytes'] as num?)?.toInt(),
          percent: (e['percent'] as num?)?.toInt(),
          currentSpeed: (e['currentSpeed'] as num?)?.toInt(),
          state: state,
        );
        _downloadItems[id] = item;
        _downloads.add(item);
        notifyListeners();
      case 'findResult':
        _find.add(
          FindResult(
            count: (e['count'] as num?)?.toInt() ?? 0,
            activeMatchOrdinal: (e['activeMatchOrdinal'] as num?)?.toInt() ?? 0,
            finalUpdate: e['finalUpdate'] == true,
          ),
        );
      case 'renderProcessTerminated':
        _crashed = true;
        _crash.add(
          RenderProcessTerminated(
            reason: e['reason'] as String? ?? 'abnormal',
            errorCode: (e['errorCode'] as num?)?.toInt() ?? 0,
            errorString: e['errorString'] as String? ?? '',
          ),
        );
        notifyListeners();
      case 'cdpEvent':
        final method = e['method'] as String? ?? '';
        final params = e['params'] is Map<String, dynamic>
            ? e['params'] as Map<String, dynamic>
            : <String, dynamic>{};
        final sessionId = e['sessionId'] as String?;
        if (sessionId == null) {
          if (method == 'Runtime.bindingCalled') _handleBinding(params);
          if (method == 'Security.visibleSecurityStateChanged') {
            _security = SecurityState.fromCdp(params);
            notifyListeners();
          }
        }
        if (_cdpWanted(method)) {
          _cdp.add(CdpEvent(method, params, sessionId: sessionId));
        }
      case 'closed':
        _closed = true;
        final id = _browserId;
        if (id != null) _bridge.removeBrowserListener(id);
        _closedEvents.add(null);
        if (!_disposed) notifyListeners();
    }
  }

  bool _cdpWanted(String method) {
    if (_cdpSubscriptions.containsKey(method) ||
        _cdpSubscriptions.containsKey('*')) {
      return true;
    }
    final dot = method.indexOf('.');
    return dot > 0 &&
        _cdpSubscriptions.containsKey('${method.substring(0, dot)}.*');
  }

  void _handleBinding(Map<String, dynamic> params) {
    final name = params['name'] as String? ?? '';
    const prefix = '__bcef_channel_';
    if (!name.startsWith(prefix)) return;
    final channel = _channels[name.substring(prefix.length)];
    if (channel == null) return;
    try {
      final payload = jsonDecode(params['payload'] as String? ?? '{}');
      final origin = payload['o'] as String? ?? '';
      if (channel.allowedOrigins.isNotEmpty &&
          !channel.allowedOrigins.contains(origin)) {
        return;
      }
      channel.onMessageReceived(
        JavaScriptMessage(
          message: payload['m'] as String? ?? '',
          origin: origin,
        ),
      );
    } on FormatException {
      // Malformed payload from the page; ignore.
    }
  }

  void _handleNewWindow(Map<String, dynamic> e) {
    final request = NewWindowRequest(
      url: e['url'] as String? ?? '',
      frameName: e['frameName'] as String? ?? '',
      userGesture: e['userGesture'] == true,
      disposition: NewWindowDisposition.values.firstWhere(
        (d) => d.name == e['disposition'],
        orElse: () => NewWindowDisposition.foregroundTab,
      ),
    );
    final handler = onNewWindow;
    if (handler != null) {
      handler(request);
    } else if (request.url.isNotEmpty) {
      loadUrl(request.url);
    }
  }

  Future<void> _handleJsDialog(Map<String, dynamic> e) async {
    final kind = JsDialogKind.values.firstWhere(
      (k) => k.name == e['kind'],
      orElse: () => JsDialogKind.alert,
    );
    final request = JsDialogRequest(
      kind: kind,
      message: e['message'] as String? ?? '',
      defaultPrompt: e['defaultPrompt'] as String? ?? '',
      originUrl: e['originUrl'] as String? ?? '',
      isReload: e['isReload'] == true,
    );
    _jsDialogs.add(request);
    JsDialogResponse response;
    final handler = onJavaScriptDialog;
    try {
      response = handler != null
          ? await handler(request)
          : JsDialogResponse(
              accept:
                  kind == JsDialogKind.alert ||
                  kind == JsDialogKind.beforeUnload,
            );
    } catch (_) {
      response = const JsDialogResponse.cancel();
    }
    if (_closed) return;
    await _invoke('jsDialogReply', {
      'dialogId': e['dialogId'],
      'accept': response.accept,
      'text': response.text,
    });
  }

  Future<void> _handleContextMenu(Map<String, dynamic> e) async {
    int? command;
    final handler = onContextMenu;
    if (handler != null) {
      final request = ContextMenuRequest(
        x: (e['x'] as num?)?.toInt() ?? 0,
        y: (e['y'] as num?)?.toInt() ?? 0,
        linkUrl: e['linkUrl'] as String? ?? '',
        sourceUrl: e['sourceUrl'] as String? ?? '',
        selectionText: e['selectionText'] as String? ?? '',
        pageUrl: e['pageUrl'] as String? ?? '',
        frameUrl: e['frameUrl'] as String? ?? '',
        isEditable: e['isEditable'] == true,
        items: [
          for (final i in e['items'] as List<dynamic>? ?? const [])
            ContextMenuItem.fromJson(i as Map<String, dynamic>),
        ],
      );
      try {
        command = await handler(request);
      } catch (_) {
        command = null;
      }
    }
    if (_closed) return;
    await _invoke('contextMenuReply', {
      'menuId': e['menuId'],
      'commandId': command ?? -1,
    });
  }

  Future<void> _handlePermission(Map<String, dynamic> e) async {
    PermissionDecision decision = PermissionDecision.deny;
    final handler = onPermissionRequest;
    if (handler != null) {
      try {
        decision = await handler(
          PermissionRequest(
            origin: e['origin'] as String? ?? '',
            permissions: (e['permissions'] as num?)?.toInt() ?? 0,
          ),
        );
      } catch (_) {
        decision = PermissionDecision.deny;
      }
    }
    if (_closed) return;
    await _invoke('permissionReply', {
      'promptId': e['promptId'],
      'result': decision.name,
    });
  }

  Future<void> _handleMediaAccess(Map<String, dynamic> e) async {
    int allowed = 0;
    final handler = onMediaAccessRequest;
    if (handler != null) {
      try {
        allowed = await handler(
          MediaAccessRequest(
            origin: e['origin'] as String? ?? '',
            permissions: (e['permissions'] as num?)?.toInt() ?? 0,
          ),
        );
      } catch (_) {
        allowed = 0;
      }
    }
    if (_closed) return;
    await _invoke('mediaAccessReply', {
      'requestId': e['requestId'],
      'allowed': allowed,
    });
  }

  static MouseCursor _cursorFor(String name) => switch (name) {
    'click' => SystemMouseCursors.click,
    'text' => SystemMouseCursors.text,
    'precise' => SystemMouseCursors.precise,
    'wait' => SystemMouseCursors.wait,
    'help' => SystemMouseCursors.help,
    'progress' => SystemMouseCursors.progress,
    'move' => SystemMouseCursors.move,
    'resizeLeftRight' => SystemMouseCursors.resizeLeftRight,
    'resizeUpDown' => SystemMouseCursors.resizeUpDown,
    'resizeUpRightDownLeft' => SystemMouseCursors.resizeUpRightDownLeft,
    'resizeUpLeftDownRight' => SystemMouseCursors.resizeUpLeftDownRight,
    'verticalText' => SystemMouseCursors.verticalText,
    'cell' => SystemMouseCursors.cell,
    'contextMenu' => SystemMouseCursors.contextMenu,
    'alias' => SystemMouseCursors.alias,
    'copy' => SystemMouseCursors.copy,
    'noDrop' => SystemMouseCursors.noDrop,
    'forbidden' => SystemMouseCursors.forbidden,
    'none' => SystemMouseCursors.none,
    'zoomIn' => SystemMouseCursors.zoomIn,
    'grab' => SystemMouseCursors.grab,
    'grabbing' => SystemMouseCursors.grabbing,
    _ => SystemMouseCursors.basic,
  };
}
