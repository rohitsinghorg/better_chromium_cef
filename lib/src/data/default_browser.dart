import 'dart:async';

import '../native_bridge.dart';

/// Default-browser registration and URLs opened by the operating system.
///
/// macOS: the app's `Info.plist` must declare the `http`/`https` URL schemes
/// (see README). [request] shows the system confirmation dialog.
///
/// Windows: [request] registers the app as a browser for the current user and
/// opens Settings › Default apps, where the user confirms the choice (Windows
/// does not allow apps to switch it themselves).
abstract final class DefaultBrowser {
  static NativeBridge get _bridge => NativeBridge.instance;

  static Future<bool> isDefault() async =>
      await _bridge.invoke('isDefaultBrowser') == true;

  static Future<bool> request() async =>
      await _bridge.invoke('setAsDefaultBrowser') == true;

  /// URLs the OS asked the app to open (clicked links in other apps, a second
  /// launch with a URL argument, ...). Includes URLs received before the
  /// first listener subscribed.
  static Stream<List<String>> get openUrls {
    late StreamController<List<String>> controller;
    StreamSubscription<Map<String, dynamic>>? sub;
    Future<void> drain() async {
      final urls = await takePendingUrls();
      if (urls.isNotEmpty && !controller.isClosed) controller.add(urls);
    }

    controller = StreamController<List<String>>(
      onListen: () {
        sub = _bridge.globalEvents
            .where((e) => e['type'] == 'openUrlsAvailable')
            .listen((_) => drain());
        drain();
      },
      onCancel: () => sub?.cancel(),
    );
    return controller.stream;
  }

  /// The app was launched again without a URL (Windows): open a new window.
  static Stream<void> get newWindowRequests => _bridge.globalEvents
      .where((e) => e['type'] == 'newWindowRequested')
      .map((_) {});

  static Future<List<String>> takePendingUrls() async {
    try {
      final r = await _bridge.invoke('takePendingUrls');
      return [for (final u in (r as List<dynamic>? ?? const [])) '$u'];
    } on ChromiumException {
      return const [];
    }
  }
}
