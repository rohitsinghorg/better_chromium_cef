import 'dart:ui' show Color;

import 'package:flutter/foundation.dart' show debugPrint;

import 'better_chromium.dart';
import 'cookies.dart';
import 'native_bridge.dart';

/// Proxy settings for one [BrowserProfile] (Chromium's `proxy` preference).
class ProxyConfig {
  const ProxyConfig._(this.mode, {this.server, this.pacUrl, this.bypassList});

  /// Connect directly, ignoring system proxy settings.
  const ProxyConfig.direct() : this._('direct');

  /// Use the operating system's proxy settings (the default).
  const ProxyConfig.system() : this._('system');

  /// Use WPAD auto-detection.
  const ProxyConfig.autoDetect() : this._('auto_detect');

  /// Use a PAC script.
  const ProxyConfig.pac(String url) : this._('pac_script', pacUrl: url);

  /// Fixed proxy servers, e.g. `socks5://127.0.0.1:1080`,
  /// `http://proxy:8080` or `http=proxy1:80;https=proxy2:443`.
  const ProxyConfig.fixed(String server, {String? bypassList})
    : this._('fixed_servers', server: server, bypassList: bypassList);

  final String mode;
  final String? server;
  final String? pacUrl;

  /// Comma separated hosts that skip the proxy, e.g. `localhost,*.internal`.
  final String? bypassList;

  Map<String, Object?> toJson() => {
    'mode': mode,
    if (server != null) 'server': server,
    if (pacUrl != null) 'pac_url': pacUrl,
    if (bypassList != null) 'bypass_list': bypassList,
  };

  @override
  bool operator ==(Object other) =>
      other is ProxyConfig &&
      other.mode == mode &&
      other.server == server &&
      other.pacUrl == pacUrl &&
      other.bypassList == bypassList;

  @override
  int get hashCode => Object.hash(mode, server, pacUrl, bypassList);
}

/// An isolated browser identity: its own cookies, cache, local storage,
/// logins and proxy. Equivalent to a Chrome profile.
///
/// Persistent profiles live in `<rootCachePath>/profile-<id>`; incognito
/// profiles keep everything in memory.
///
/// Tabs in different profiles never share session state. Tabs in the same
/// profile always do, even when they belong to different [BrowserSpace]s.
class BrowserProfile {
  BrowserProfile._({
    required this.id,
    required this.persistent,
    required this.createdByAgent,
    this.name,
    this.color,
    this._proxy,
  });

  static final Map<String, BrowserProfile> _profiles = {};
  static final Map<String, Future<BrowserProfile>> _opening = {};
  static int _incognitoCounter = 0;

  static final RegExp _validId = RegExp(r'^[A-Za-z0-9_-]{1,64}$');

  final String id;
  final bool persistent;

  /// Profiles created through [AgentBrowser.createProfile]. Only these can be
  /// deleted by agents.
  final bool createdByAgent;

  /// Display name and accent color (UI only).
  String? name;
  Color? color;

  ProxyConfig? _proxy;
  ProxyConfig? get proxy => _proxy;

  bool _deleted = false;
  bool get isDeleted => _deleted;

  late final CookieManager cookies = CookieManager(this);

  /// Every profile opened in this process.
  static List<BrowserProfile> get all => List.unmodifiable(_profiles.values);

  static BrowserProfile? byId(String id) => _profiles[id];

  /// The profile used when none is given.
  static Future<BrowserProfile> defaultProfile() => open('default');

  /// Opens (creating on first use) the profile with [id]
  /// (`[A-Za-z0-9_-]{1,64}`).
  static Future<BrowserProfile> open(
    String id, {
    bool persistent = true,
    ProxyConfig? proxy,
    String? acceptLanguages,
    String? name,
    Color? color,
    bool createdByAgent = false,
  }) {
    if (!_validId.hasMatch(id)) {
      throw ArgumentError.value(id, 'id', 'must match [A-Za-z0-9_-]{1,64}');
    }
    final existing = _profiles[id];
    if (existing != null) return Future.value(existing);
    return _opening[id] ??= () async {
      try {
        await NativeBridge.instance.invoke('createProfile', {
          'profileId': id,
          'persistent': persistent,
          'proxy': proxy?.toJson(),
          'acceptLanguages': acceptLanguages,
        });
        final profile = _profiles[id] = BrowserProfile._(
          id: id,
          persistent: persistent,
          createdByAgent: createdByAgent,
          name: name,
          color: color,
          proxy: proxy,
        );
        try {
          await profile.setPreference(
            'webrtc.ip_handling_policy',
            BetterChromium.settings.network.webRtcIpPolicy.prefValue,
          );
        } on ChromiumException catch (e) {
          debugPrint(
            'better_chromium_cef: WebRTC policy not applied: ${e.message}',
          );
        }
        return profile;
      } finally {
        _opening.remove(id);
      }
    }();
  }

  /// A new in-memory profile. Nothing is written to disk.
  static Future<BrowserProfile> incognito({ProxyConfig? proxy}) {
    _incognitoCounter++;
    return open(
      'incognito-$_incognitoCounter',
      persistent: false,
      proxy: proxy,
      name: 'Incognito',
    );
  }

  bool get isIncognito => !persistent;

  /// Sets a Chromium preference for this profile only, e.g.
  /// `webrtc.ip_handling_policy`.
  Future<void> setPreference(String name, Object? value) => NativeBridge
      .instance
      .invoke('setPreference', {'profileId': id, 'name': name, 'value': value});

  Future<Object?> getPreference(String name) => NativeBridge.instance.invoke(
    'getPreference',
    {'profileId': id, 'name': name},
  );

  /// Changes the proxy for every tab in this profile. Without a proxy the
  /// profile uses the operating system's proxy settings (and VPN routing).
  Future<void> setProxy(ProxyConfig proxy) async {
    await NativeBridge.instance.invoke('setProxy', {
      'profileId': id,
      'proxy': proxy.toJson(),
    });
    _proxy = proxy;
  }

  /// Clears cookies now and removes the profile directory on next launch.
  /// Every tab using the profile must be closed first.
  Future<void> delete() async {
    await NativeBridge.instance.invoke('deleteProfile', {'profileId': id});
    _deleted = true;
    _profiles.remove(id);
  }

  @override
  String toString() => 'BrowserProfile($id${persistent ? '' : ', incognito'})';
}
