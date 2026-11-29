import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Error raised by the native Chromium layer.
class ChromiumException implements Exception {
  ChromiumException(this.code, this.message);

  /// Machine-readable code, e.g. `not_initialized`, `no_browser`,
  /// `cdp_error`, `no_profile`.
  final String code;
  final String message;

  @override
  String toString() => 'ChromiumException($code): $message';
}

/// Raw JSON transport over the `better_chromium_cef` method channel.
///
/// Every call sends one JSON string and receives one JSON string. Events from
/// native arrive as `event` calls carrying a JSON object with a `type` and,
/// for per-tab events, a `browserId`.
class NativeBridge {
  NativeBridge._() {
    _channel.setMethodCallHandler(_handle);
  }

  static NativeBridge? _instance;

  /// Lazily created so pure-Dart code (and tests) can run without a binding.
  static NativeBridge get instance => _instance ??= NativeBridge._();

  static const MethodChannel channel = MethodChannel('better_chromium_cef');
  MethodChannel get _channel => channel;

  final Map<int, void Function(Map<String, dynamic>)> _browserListeners = {};
  final Map<int, List<Map<String, dynamic>>> _early = {};
  final StreamController<Map<String, dynamic>> _globalEvents =
      StreamController.broadcast();

  /// Events that are not addressed to a specific browser.
  Stream<Map<String, dynamic>> get globalEvents => _globalEvents.stream;

  Future<dynamic> invoke(String method, [Map<String, Object?>? args]) async {
    try {
      final raw = await _channel.invokeMethod<String>(
        method,
        jsonEncode(args ?? const <String, Object?>{}),
      );
      if (raw == null || raw.isEmpty) return null;
      return jsonDecode(raw);
    } on PlatformException catch (e) {
      throw ChromiumException(e.code, e.message ?? '');
    } on MissingPluginException {
      throw ChromiumException(
        'unsupported',
        'better_chromium_cef is only available on macOS and Windows',
      );
    }
  }

  void addBrowserListener(
    int browserId,
    void Function(Map<String, dynamic>) listener,
  ) {
    _browserListeners[browserId] = listener;
    final early = _early.remove(browserId);
    if (early != null) {
      for (final event in early) {
        listener(event);
      }
    }
  }

  void removeBrowserListener(int browserId) {
    _browserListeners.remove(browserId);
    _early.remove(browserId);
  }

  Future<dynamic> _handle(MethodCall call) async {
    if (call.method != 'event') return null;
    final decoded = jsonDecode(call.arguments as String);
    if (decoded is! Map<String, dynamic>) return null;
    dispatch(decoded);
    return null;
  }

  /// Routes one decoded event. Visible for tests.
  @visibleForTesting
  void dispatch(Map<String, dynamic> event) {
    final id = event['browserId'];
    if (id is int) {
      final listener = _browserListeners[id];
      if (listener != null) {
        listener(event);
      } else {
        // Events can race the createBrowser reply; keep them briefly.
        final list = _early.putIfAbsent(id, () => []);
        if (list.length < 256) list.add(event);
      }
    } else {
      _globalEvents.add(event);
    }
  }
}
