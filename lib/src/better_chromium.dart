import 'dart:io';
import 'dart:ui' show Color;

import 'package:flutter/foundation.dart' show debugPrint;

import 'native_bridge.dart';

/// Secure DNS (DNS-over-HTTPS) mode.
enum SecureDnsMode {
  /// Use the operating system's DNS servers (VPN DNS included).
  off,

  /// Upgrade to DoH only when the system resolver supports it.
  automatic,

  /// Always use DoH (bypasses VPN DNS).
  secure,
}

/// Which network interfaces WebRTC may use and reveal.
enum WebRtcIpPolicy {
  /// Chromium default: may reveal local interface addresses.
  chromeDefault('default'),

  /// Public and private addresses of the default route only.
  publicAndPrivateOfDefaultRoute('default_public_and_private_interfaces'),

  /// Only the default route's public address. With a VPN the default route
  /// is the tunnel, so WebRTC does not reveal the real network.
  defaultRouteOnly('default_public_interface_only'),

  /// Only proxied (TCP) connections; breaks most peer-to-peer calls.
  disableNonProxiedUdp('disable_non_proxied_udp');

  const WebRtcIpPolicy(this.prefValue);
  final String prefValue;
}

/// How the browser uses the network. The defaults follow the operating
/// system so desktop VPNs (and system proxies/PAC files) apply to every tab
/// without being overridden.
class NetworkSettings {
  const NetworkSettings({
    this.useSystemResolver = true,
    this.secureDns = SecureDnsMode.off,
    this.webRtcIpPolicy = WebRtcIpPolicy.defaultRouteOnly,
  });

  /// Resolve host names with the OS resolver instead of Chromium's built-in
  /// DNS client, so VPN split DNS and scoped resolvers behave exactly like
  /// other apps.
  final bool useSystemResolver;

  /// Off by default so DNS queries go to the VPN's/system's DNS servers.
  final SecureDnsMode secureDns;
  final WebRtcIpPolicy webRtcIpPolicy;
}

/// Chromium log verbosity.
enum ChromiumLogSeverity { verbose, info, warning, error, fatal, disable }

/// Process-wide engine configuration, passed to [BetterChromium.initialize].
class BetterChromiumSettings {
  const BetterChromiumSettings({
    this.rootCachePath,
    this.downloadDirectory,
    this.userAgent,
    this.locale,
    this.acceptLanguages,
    this.logSeverity = ChromiumLogSeverity.warning,
    this.logFile,
    this.remoteDebuggingPort = 0,
    this.frameRate = 60,
    this.backgroundColor = const Color(0xFFFFFFFF),
    this.persistSessionCookies = false,
    this.contextMenuInspect = true,
    this.useMockKeychain = false,
    this.allowAgentCookieReads = false,
    this.switches = const {},
    this.network = const NetworkSettings(),
  });

  /// Parent directory of every persistent profile. Defaults to
  /// `~/Library/Application Support/<app>/BetterChromium` on macOS and
  /// `%LOCALAPPDATA%\<app>\BetterChromium` on Windows.
  ///
  /// Two running processes must not share the same path.
  final String? rootCachePath;

  /// Where downloads are saved without asking. Defaults to the user's
  /// Downloads folder. Set to an empty string to show a native save dialog.
  final String? downloadDirectory;

  /// Overrides the default Chromium user agent for every tab.
  final String? userAgent;

  /// UI locale, e.g. `en-US`.
  final String? locale;

  /// Comma separated `Accept-Language` list, e.g. `en-US,en`.
  final String? acceptLanguages;

  final ChromiumLogSeverity logSeverity;
  final String? logFile;

  /// Exposes Chrome DevTools Protocol on `127.0.0.1:<port>` when non-zero.
  /// Anything on the machine can then drive every tab; keep it 0 in release.
  final int remoteDebuggingPort;

  /// Maximum off-screen paint rate (1-60, higher values are clamped by CEF).
  final int frameRate;

  /// Shown before a page paints.
  final Color backgroundColor;

  /// Keep session cookies across restarts (like "continue where you left off").
  final bool persistSessionCookies;

  /// Adds an "Inspect" entry to the page context menu.
  final bool contextMenuInspect;

  /// macOS: store cookie encryption keys in a mock keychain instead of the
  /// login keychain. Avoids the "Chromium Safe Storage" keychain prompt during
  /// development; do not use for real user data.
  final bool useMockKeychain;

  /// Whether [AgentPage.cdp] may call `Network.getCookies`,
  /// `Network.getAllCookies` and `Storage.getCookies`. Off by default so an
  /// automation script cannot read session cookies through raw CDP.
  final bool allowAgentCookieReads;

  /// Extra Chromium command-line switches (`{'disable-gpu': ''}`).
  final Map<String, String> switches;

  /// DNS / WebRTC behaviour. Defaults follow the OS network (VPN-friendly).
  /// Proxies are never set unless you pass a [ProxyConfig] to a profile, so
  /// the system proxy configuration (including a VPN's PAC file) applies.
  final NetworkSettings network;

  BetterChromiumSettings copyWith({
    String? rootCachePath,
    String? downloadDirectory,
    bool? allowAgentCookieReads,
  }) {
    return BetterChromiumSettings(
      rootCachePath: rootCachePath ?? this.rootCachePath,
      downloadDirectory: downloadDirectory ?? this.downloadDirectory,
      userAgent: userAgent,
      locale: locale,
      acceptLanguages: acceptLanguages,
      logSeverity: logSeverity,
      logFile: logFile,
      remoteDebuggingPort: remoteDebuggingPort,
      frameRate: frameRate,
      backgroundColor: backgroundColor,
      persistSessionCookies: persistSessionCookies,
      contextMenuInspect: contextMenuInspect,
      useMockKeychain: useMockKeychain,
      allowAgentCookieReads:
          allowAgentCookieReads ?? this.allowAgentCookieReads,
      switches: switches,
      network: network,
    );
  }
}

/// Versions of the embedded engine.
class ChromiumVersion {
  const ChromiumVersion({required this.cef, required this.chromium});
  final String cef;
  final String chromium;

  @override
  String toString() => 'Chromium $chromium (CEF $cef)';
}

/// Engine lifecycle. Call [initialize] once, before creating any tab.
///
/// ```dart
/// await BetterChromium.initialize();
/// final profile = await BrowserProfile.defaultProfile();
/// final controller = ChromiumController(profile: profile, initialUrl: 'https://flutter.dev');
/// ```
abstract final class BetterChromium {
  static BetterChromiumSettings _settings = const BetterChromiumSettings();
  static ChromiumVersion? _version;
  static Future<ChromiumVersion>? _initializing;

  /// Whether this platform has a native implementation.
  static bool get isSupported => Platform.isMacOS || Platform.isWindows;

  static bool get isInitialized => _version != null;
  static ChromiumVersion? get version => _version;
  static BetterChromiumSettings get settings => _settings;

  /// Starts Chromium. Safe to call repeatedly; later calls return the same
  /// version and ignore [settings].
  static Future<ChromiumVersion> initialize([
    BetterChromiumSettings settings = const BetterChromiumSettings(),
  ]) {
    return _initializing ??= _initialize(settings).catchError((Object e) {
      _initializing = null;
      throw e;
    });
  }

  static Future<ChromiumVersion> _initialize(
    BetterChromiumSettings settings,
  ) async {
    if (!isSupported) {
      throw ChromiumException(
        'unsupported',
        'better_chromium_cef supports macOS and Windows only',
      );
    }
    final root = settings.rootCachePath ?? defaultRootCachePath();
    final downloads = settings.downloadDirectory ?? defaultDownloadDirectory();
    _settings = settings.copyWith(
      rootCachePath: root,
      downloadDirectory: downloads,
    );
    final switches = <String, String>{...settings.switches};
    if (settings.useMockKeychain && Platform.isMacOS) {
      switches['use-mock-keychain'] = '';
    }
    final result = await NativeBridge.instance.invoke('initialize', {
      'rootCachePath': root,
      'downloadDirectory': downloads,
      'userAgent': settings.userAgent,
      'locale': settings.locale,
      'acceptLanguages': settings.acceptLanguages,
      'logSeverity': settings.logSeverity.name,
      'logFile': settings.logFile,
      'remoteDebuggingPort': settings.remoteDebuggingPort,
      'frameRate': settings.frameRate,
      'backgroundColor': settings.backgroundColor.toARGB32(),
      'persistSessionCookies': settings.persistSessionCookies,
      'contextMenuInspect': settings.contextMenuInspect,
      'switches': switches,
    }) as Map<String, dynamic>;
    _version = ChromiumVersion(
      cef: result['cefVersion'] as String,
      chromium: result['chromiumVersion'] as String,
    );
    await _applyNetworkSettings(settings.network);
    return _version!;
  }

  static Future<void> _applyNetworkSettings(NetworkSettings network) async {
    final prefs = <String, Object?>{
      'async_dns.enabled': !network.useSystemResolver,
      'dns_over_https.mode': network.secureDns.name,
    };
    for (final entry in prefs.entries) {
      try {
        await setGlobalPreference(entry.key, entry.value);
      } on ChromiumException catch (e) {
        // Older/newer Chromium builds may not register every preference.
        debugPrint(
          'better_chromium_cef: could not set ${entry.key}: ${e.message}',
        );
      }
    }
  }

  /// Sets a browser-wide Chromium preference ("local state"), e.g.
  /// `dns_over_https.mode`.
  static Future<void> setGlobalPreference(String name, Object? value) =>
      NativeBridge.instance.invoke('setPreference', {
        'name': name,
        'value': value,
      });

  /// Reads a browser-wide Chromium preference.
  static Future<Object?> getGlobalPreference(String name) =>
      NativeBridge.instance.invoke('getPreference', {'name': name});

  /// Closes every tab and shuts Chromium down. Chromium cannot be started
  /// again in the same process. Apps normally never call this: the plugin
  /// shuts down automatically when the app exits.
  static Future<void> shutdown() async {
    if (!isInitialized) return;
    await NativeBridge.instance.invoke('shutdown');
  }

  static String _appName() {
    final exe = Platform.resolvedExecutable.split(RegExp(r'[\\/]')).last;
    final name = exe.replaceAll(RegExp(r'\.exe$', caseSensitive: false), '');
    return name.isEmpty ? 'BetterChromiumApp' : name;
  }

  /// Default [BetterChromiumSettings.rootCachePath] for this app.
  static String defaultRootCachePath() {
    final app = _appName();
    if (Platform.isWindows) {
      final base =
          Platform.environment['LOCALAPPDATA'] ??
          '${Platform.environment['USERPROFILE']}\\AppData\\Local';
      return '$base\\$app\\BetterChromium';
    }
    final home = Platform.environment['HOME'] ?? '.';
    return '$home/Library/Application Support/$app/BetterChromium';
  }

  /// Default [BetterChromiumSettings.downloadDirectory].
  static String defaultDownloadDirectory() {
    if (Platform.isWindows) {
      return '${Platform.environment['USERPROFILE']}\\Downloads';
    }
    return '${Platform.environment['HOME']}/Downloads';
  }
}
