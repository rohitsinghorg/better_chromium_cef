import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:auto_updater/auto_updater.dart';
import 'package:better_chromium_cef/better_chromium_cef.dart';
import 'package:desktop_multi_window/desktop_multi_window.dart' as multi_window;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'widgets/favicon.dart';

/// Arguments a window is created with (desktop_multi_window).
class WindowArgs {
  const WindowArgs({
    this.isMain = false,
    this.incognito = false,
    this.urls = const [],
  });

  factory WindowArgs.parse(String raw) {
    if (raw.isEmpty) return const WindowArgs(isMain: true);
    try {
      final j = jsonDecode(raw) as Map<String, dynamic>;
      return WindowArgs(
        incognito: j['incognito'] == true,
        urls: [for (final u in j['urls'] as List? ?? const []) '$u'],
      );
    } on FormatException {
      return const WindowArgs();
    }
  }

  final bool isMain;
  final bool incognito;
  final List<String> urls;

  String encode() => jsonEncode({'incognito': incognito, 'urls': urls});
}

/// Opens another browser window (each window is its own Flutter engine).
Future<void> openBrowserWindow({
  bool incognito = false,
  List<String> urls = const [],
}) async {
  final controller = await multi_window.WindowController.create(
    multi_window.WindowConfiguration(
      arguments: WindowArgs(incognito: incognito, urls: urls).encode(),
      hiddenAtLaunch: false,
    ),
  );
  await controller.show();
}

/// Downloads started from any tab of this window.
class DownloadsModel extends ChangeNotifier {
  final Map<int, (DownloadItem, ChromiumController)> _items = {};

  List<DownloadItem> get items =>
      _items.values.map((e) => e.$1).toList().reversed.toList();

  int get activeCount => _items.values.where((e) => !e.$1.isDone).length;

  void track(ChromiumController controller) {
    controller.onDownload.listen((item) {
      _items[item.id] = (item, controller);
      notifyListeners();
    });
  }

  Future<void> cancel(DownloadItem item) async =>
      _items[item.id]?.$2.cancelDownload(item.id);

  void clearFinished() {
    _items.removeWhere((_, e) => e.$1.isDone);
    notifyListeners();
  }
}

/// Feed URL for Sparkle (macOS) / WinSparkle (Windows), e.g.
/// `flutter build macos --dart-define=BCEF_UPDATE_FEED=https://example.com/appcast.xml`.
/// macOS also needs SUPublicEDKey in Info.plist (see README).
const String updateFeedUrl = String.fromEnvironment('BCEF_UPDATE_FEED');

class Updates {
  static bool get configured => updateFeedUrl.isNotEmpty;

  static Future<void> start({required bool automatic}) async {
    if (!configured) return;
    await autoUpdater.setFeedURL(updateFeedUrl);
    await autoUpdater.setScheduledCheckInterval(automatic ? 86400 : 0);
  }

  static Future<void> checkNow() async {
    if (!configured) return;
    await autoUpdater.checkForUpdates();
  }
}

/// Everything a window needs, created once per window isolate. History,
/// bookmarks, settings and passwords are shared by all windows (SQLite file +
/// OS credential store); spaces and tabs belong to the window.
class AppServices {
  AppServices._({
    required this.args,
    required this.data,
    required this.prefs,
    required this.passwords,
    required this.spaces,
    required this.agent,
    required this.version,
  });

  static late AppServices instance;

  final WindowArgs args;
  final BrowserData data;
  final BrowserPreferences prefs;
  final PasswordManager passwords;
  final SpaceManager spaces;
  final AgentBrowser agent;
  final ChromiumVersion version;
  final DownloadsModel downloads = DownloadsModel();

  /// Local MCP / CLI endpoint for external agents (main window only).
  AgentServer? agentServer;
  Directory? agentKit;

  bool get agentsEnabled => data.settings.get<bool>('agents.enabled') ?? false;

  /// Lets external agents (Claude Code, Codex, Cursor, OpenCode, local
  /// models, ...) drive this browser through MCP or the `bcef` CLI.
  Future<void> setAgentsEnabled(bool enabled) async {
    data.settings.set('agents.enabled', enabled);
    if (enabled && agentServer == null) {
      final server = await AgentServer.start(AgentTools(agent));
      agentServer = server;
      agentKit = await server.installAgentKit();
    } else if (!enabled && agentServer != null) {
      await agentServer!.close();
      agentServer = null;
      await AgentKit.uninstallConnection();
    }
  }

  bool get incognitoWindow => args.incognito;

  File get sessionFile => File(
    '${BetterChromium.settings.rootCachePath}${Platform.pathSeparator}session.json',
  );

  static Future<AppServices> start(WindowArgs args) async {
    final data = BrowserData.open();
    final prefs = BrowserPreferences(data.settings);
    // BCEF_DEBUG_PORT=9222 exposes the Chrome DevTools Protocol for debugging.
    final debugPort =
        int.tryParse(Platform.environment['BCEF_DEBUG_PORT'] ?? '') ?? 0;
    final version = await BetterChromium.initialize(
      BetterChromiumSettings(
        // Development builds are re-signed on every build, which would make
        // the real keychain prompt for Chromium's cookie key each time.
        useMockKeychain: kDebugMode,
        remoteDebuggingPort: debugPort,
        downloadDirectory: prefs.downloadDirectory,
      ),
    );
    if (args.isMain) data.history.expire();
    final spaces = SpaceManager(data: data);
    final services = AppServices._(
      args: args,
      data: data,
      prefs: prefs,
      passwords: PasswordManager(data: data),
      spaces: spaces,
      agent: AgentBrowser(spaces),
      version: version,
    );
    spaces.onTabCreated = (tab) {
      services.downloads.track(tab.controller);
      tab.controller.addListener(() {
        if (tab.controller.faviconUrls.isNotEmpty) {
          Favicon.remember(tab.controller.url, tab.controller.faviconUrls);
        }
      });
    };
    spaces.onTabOpened = (tab) => tab.space.activateTab(tab);
    await services._restoreOrCreate();
    if (args.isMain) {
      if (services.agentsEnabled) await services.setAgentsEnabled(true);
      await Updates.start(automatic: prefs.checkForUpdatesAutomatically);
    }
    return instance = services;
  }

  Future<void> _restoreOrCreate() async {
    final urls = args.urls;
    if (args.incognito) {
      await spaces.createSpace(
        name: 'Incognito',
        profile: await BrowserProfile.incognito(),
        initialUrl: urls.isNotEmpty ? urls.first : prefs.homepage,
      );
    } else if (args.isMain && prefs.startupMode == StartupMode.restoreSession) {
      await spaces.restoreFrom(sessionFile);
    }
    if (spaces.spaces.isEmpty) {
      await spaces.createSpace(
        name: 'Personal',
        initialUrl: urls.isNotEmpty
            ? urls.first
            : (prefs.startupMode == StartupMode.newTab
                  ? 'about:blank'
                  : prefs.homepage),
      );
    }
    final space = spaces.activeSpace!;
    for (final url in urls.skip(
      spaces.spaces.length == 1 && space.tabs.isNotEmpty && !args.isMain
          ? 1
          : 0,
    )) {
      space.newTab(url: url);
    }
  }

  /// Saves the main window's spaces and tabs (incognito tabs are skipped by
  /// [SpaceManager.toJson]).
  Future<void> saveSession() async {
    if (!args.isMain || args.incognito) return;
    await spaces.saveTo(sessionFile);
  }

  /// Opens [url] in the current space of this window.
  void open(String url, {bool background = false}) {
    final space = spaces.activeSpace;
    if (space == null) return;
    space.newTab(url: url, activate: !background);
  }
}

/// Browser shortcuts take precedence over the page (like in Chrome), so they
/// still work while a web page has keyboard focus.
bool isBrowserShortcut(KeyEvent e) {
  final k = HardwareKeyboard.instance;
  if (e.logicalKey == LogicalKeyboardKey.f12 ||
      e.logicalKey == LogicalKeyboardKey.f5) {
    return true;
  }
  final primary = Platform.isMacOS ? k.isMetaPressed : k.isControlPressed;
  if (!primary) return false;
  const keys = {
    'T',
    'N',
    'W',
    'L',
    'D',
    'F',
    'Y',
    'H',
    ',',
    'E',
    '=',
    '-',
    '0',
    'R',
  };
  return keys.contains(e.logicalKey.keyLabel.toUpperCase());
}
