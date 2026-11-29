import 'native_bridge.dart';
import 'profile.dart';

/// Cookie `SameSite` attribute.
enum CookieSameSite { unspecified, none, lax, strict }

/// A browser cookie.
class Cookie {
  const Cookie({
    required this.name,
    required this.value,
    this.domain = '',
    this.path = '/',
    this.secure = false,
    this.httpOnly = false,
    this.sameSite = CookieSameSite.unspecified,
    this.expires,
    this.creation,
    this.lastAccess,
  });

  factory Cookie.fromJson(Map<String, dynamic> json) {
    DateTime? time(Object? seconds) => seconds is num && seconds > 0
        ? DateTime.fromMillisecondsSinceEpoch(
            (seconds * 1000).round(),
            isUtc: true,
          )
        : null;
    return Cookie(
      name: json['name'] as String? ?? '',
      value: json['value'] as String? ?? '',
      domain: json['domain'] as String? ?? '',
      path: json['path'] as String? ?? '/',
      secure: json['secure'] as bool? ?? false,
      httpOnly: json['httpOnly'] as bool? ?? false,
      sameSite: CookieSameSite.values.firstWhere(
        (s) => s.name == json['sameSite'],
        orElse: () => CookieSameSite.unspecified,
      ),
      expires: time(json['expires']),
      creation: time(json['creation']),
      lastAccess: time(json['lastAccess']),
    );
  }

  final String name;
  final String value;

  /// Empty for host-only cookies.
  final String domain;
  final String path;
  final bool secure;
  final bool httpOnly;
  final CookieSameSite sameSite;

  /// `null` for session cookies.
  final DateTime? expires;
  final DateTime? creation;
  final DateTime? lastAccess;

  bool get isSession => expires == null;

  @override
  String toString() => 'Cookie($name=$value; domain=$domain; path=$path)';
}

/// Reads and writes the cookie jar of one [BrowserProfile].
class CookieManager {
  CookieManager(this.profile);

  final BrowserProfile profile;

  NativeBridge get _bridge => NativeBridge.instance;

  /// Every cookie in the profile, or only those sent to [url].
  Future<List<Cookie>> getCookies({
    String? url,
    bool includeHttpOnly = true,
  }) async {
    final list = await _bridge.invoke('getCookies', {
      'profileId': profile.id,
      'url': url ?? '',
      'includeHttpOnly': includeHttpOnly,
    }) as List<dynamic>;
    return [for (final c in list) Cookie.fromJson(c as Map<String, dynamic>)];
  }

  /// Sets a cookie as if [url] had set it. Returns false if Chromium rejected
  /// it (invalid domain for [url], `secure` on http, ...).
  Future<bool> setCookie(String url, Cookie cookie) async {
    final ok = await _bridge.invoke('setCookie', {
      'profileId': profile.id,
      'url': url,
      'name': cookie.name,
      'value': cookie.value,
      'domain': cookie.domain,
      'path': cookie.path,
      'secure': cookie.secure,
      'httpOnly': cookie.httpOnly,
      'sameSite': cookie.sameSite.name,
      if (cookie.expires != null)
        'expires': cookie.expires!.millisecondsSinceEpoch / 1000.0,
    });
    return ok == true;
  }

  /// Deletes cookies. With no arguments every cookie in the profile is
  /// removed; with [url] only that host's cookies; with [name] only that one.
  /// Returns the number of cookies deleted.
  Future<int> deleteCookies({String? url, String? name}) async {
    final n = await _bridge.invoke('deleteCookies', {
      'profileId': profile.id,
      'url': url ?? '',
      'name': name ?? '',
    });
    return (n as num?)?.toInt() ?? 0;
  }

  /// Writes pending cookie changes to disk.
  Future<void> flush() =>
      _bridge.invoke('flushCookies', {'profileId': profile.id});
}
