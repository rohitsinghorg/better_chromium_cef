import 'dart:async';
import 'dart:convert';
import 'dart:ui' show Offset;

import '../controller.dart';
import '../events.dart';
import '../native_bridge.dart';
import 'browser_data.dart';

/// A saved login (the password itself stays in the OS credential store).
class SavedLogin {
  const SavedLogin({
    required this.origin,
    required this.username,
    required this.created,
    required this.modified,
  });

  factory SavedLogin._fromJson(Map<String, dynamic> j) => SavedLogin(
    origin: j['origin'] as String? ?? '',
    username: j['username'] as String? ?? '',
    created: _time(j['created']),
    modified: _time(j['modified']),
  );

  static DateTime _time(Object? seconds) => DateTime.fromMillisecondsSinceEpoch(
    ((seconds as num?) ?? 0).toDouble() * 1000 ~/ 1,
  );

  /// `https://accounts.example.com` — logins are only offered to this exact
  /// origin.
  final String origin;
  final String username;
  final DateTime created;
  final DateTime modified;

  String get host => Uri.tryParse(origin)?.host ?? origin;

  @override
  bool operator ==(Object other) =>
      other is SavedLogin &&
      other.origin == origin &&
      other.username == username;

  @override
  int get hashCode => Object.hash(origin, username);
}

/// The page submitted a login form; ask the user whether to save it.
class PasswordSaveOffer {
  PasswordSaveOffer._(
    this._manager,
    this.origin,
    this.username,
    this._password,
    this.isUpdate,
  );

  final PasswordManager _manager;
  final String origin;
  final String username;
  final String _password;

  /// True when a login for [username] exists with a different password.
  final bool isUpdate;

  String get host => Uri.tryParse(origin)?.host ?? origin;

  Future<void> save() => _manager.save(origin, username, _password);

  /// Never offer to save passwords for this site again.
  void never() => _manager.setNeverSave(origin, true);
}

/// The user focused a login field on a site with saved logins.
class PasswordFillOffer {
  PasswordFillOffer._(
    this._manager,
    this._controller,
    this.origin,
    this.logins,
    this.anchor,
  );

  final PasswordManager _manager;
  final ChromiumController _controller;
  final String origin;
  final List<SavedLogin> logins;

  /// Bottom-left of the focused field, in view coordinates.
  final Offset anchor;

  /// Fills [login] into the focused form. Returns false if the page navigated
  /// to another origin or no password field was found.
  Future<bool> fill(SavedLogin login) async {
    if (login.origin != origin) return false;
    final secret = await _manager.reveal(login);
    if (secret == null) return false;
    final result = await _controller.evaluateJavaScript(
      '($_fillScript)(${jsonEncode(origin)}, ${jsonEncode(login.username)}, ${jsonEncode(secret)})',
    );
    return result == true;
  }
}

/// Keeps track of what [PasswordManager.attach] installed on a tab.
class PasswordFormWatcher {
  PasswordFormWatcher._(this.controller, this._scriptId);
  final ChromiumController controller;
  final String _scriptId;

  Future<void> detach() async {
    if (controller.isClosed) return;
    await controller.removeJavaScriptChannel(PasswordManager._channel);
    await controller.removeUserScript(_scriptId);
  }
}

/// Saved passwords and login autofill.
///
/// Secrets are stored in the macOS login Keychain or Windows Credential
/// Manager (encrypted by the OS) and shared by every window of the app. They
/// are only read when the user picks a login to fill or reveals it in
/// settings, and are never handed to agent tabs.
class PasswordManager {
  PasswordManager({this.data});

  static PasswordManager? _instance;
  static PasswordManager get instance => _instance ??= PasswordManager();

  /// Used for the "never save for this site" list and the
  /// `offerToSavePasswords` preference. Optional.
  final BrowserData? data;

  static const _channel = '__bcefPasswords';
  static const _neverKey = 'passwords.neverSave';

  NativeBridge get _bridge => NativeBridge.instance;

  final _changes = StreamController<void>.broadcast();

  /// Fires after this isolate saves or deletes a login.
  Stream<void> get changes => _changes.stream;

  Future<List<SavedLogin>> list({String? origin}) async {
    final r = await _bridge.invoke('passwordList', {'origin': origin ?? ''});
    final list =
        [
          for (final j in (r as List<dynamic>? ?? const []))
            SavedLogin._fromJson(j as Map<String, dynamic>),
        ]..sort((a, b) {
          final byHost = a.host.compareTo(b.host);
          return byHost != 0 ? byHost : a.username.compareTo(b.username);
        });
    return list;
  }

  Future<void> save(String origin, String username, String password) async {
    await _bridge.invoke('passwordSave', {
      'origin': origin,
      'username': username,
      'password': password,
    });
    _changes.add(null);
  }

  /// Returns the stored password. Only call this on a user action.
  Future<String?> reveal(SavedLogin login) async {
    final r = await _bridge.invoke('passwordGet', {
      'origin': login.origin,
      'username': login.username,
    });
    return r as String?;
  }

  Future<void> delete(SavedLogin login) async {
    await _bridge.invoke('passwordDelete', {
      'origin': login.origin,
      'username': login.username,
    });
    _changes.add(null);
  }

  List<String> get neverSaveOrigins =>
      (data?.settings.get<List<dynamic>>(_neverKey) ?? const [])
          .whereType<String>()
          .toList();

  bool isNeverSave(String origin) => neverSaveOrigins.contains(origin);

  void setNeverSave(String origin, bool never) {
    final store = data?.settings;
    if (store == null) return;
    final set = {...neverSaveOrigins};
    never ? set.add(origin) : set.remove(origin);
    store.set(_neverKey, set.toList()..sort());
  }

  bool get _offerToSave =>
      data?.settings.get<bool>('offerToSavePasswords') ?? true;

  /// Watches login forms in [controller]'s pages.
  ///
  /// [onSaveOffer] fires after a login form is submitted with a new or changed
  /// password (not when [canSave] is false, e.g. incognito). [onFillOffer]
  /// fires when the user focuses a username/password field on a site with
  /// saved logins.
  Future<PasswordFormWatcher> attach(
    ChromiumController controller, {
    bool canSave = true,
    void Function(PasswordSaveOffer offer)? onSaveOffer,
    void Function(PasswordFillOffer offer)? onFillOffer,
  }) async {
    await controller.ensureCreated();
    String? lastSubmit;
    DateTime lastSubmitAt = DateTime(0);
    await controller.addJavaScriptChannel(
      JavaScriptChannel(
        name: _channel,
        onMessageReceived: (JavaScriptMessage message) async {
          final origin = message.origin;
          if (!origin.startsWith('https://') && !origin.startsWith('http://')) {
            return;
          }
          final Map<String, dynamic> m;
          try {
            m = jsonDecode(message.message) as Map<String, dynamic>;
          } on FormatException {
            return;
          }
          switch (m['type']) {
            case 'submit':
              final username = (m['username'] as String? ?? '').trim();
              final password = m['password'] as String? ?? '';
              if (password.isEmpty || !canSave || onSaveOffer == null) return;
              if (!_offerToSave || isNeverSave(origin)) return;
              final key = '$origin\n$username\n${password.hashCode}';
              final now = DateTime.now();
              if (key == lastSubmit &&
                  now.difference(lastSubmitAt).inSeconds < 5) {
                return;
              }
              lastSubmit = key;
              lastSubmitAt = now;
              final existing = (await list(origin: origin))
                  .where((l) => l.username == username)
                  .firstOrNull;
              if (existing != null && await reveal(existing) == password) {
                return;
              }
              onSaveOffer(
                PasswordSaveOffer._(
                  this,
                  origin,
                  username,
                  password,
                  existing != null,
                ),
              );
            case 'focus':
              if (onFillOffer == null) return;
              final logins = await list(origin: origin);
              if (logins.isEmpty) return;
              onFillOffer(
                PasswordFillOffer._(
                  this,
                  controller,
                  origin,
                  logins,
                  Offset(
                    (m['x'] as num? ?? 0).toDouble(),
                    (m['y'] as num? ?? 0).toDouble(),
                  ),
                ),
              );
          }
        },
      ),
    );
    final scriptId = await controller.addUserScript(
      _captureScript,
      runImmediately: true,
    );
    return PasswordFormWatcher._(controller, scriptId);
  }
}

/// Reports login submissions and login-field focus from the top frame.
const String _captureScript = r'''
(() => {
  if (window !== window.top || window.__bcefPwInstalled) return;
  window.__bcefPwInstalled = true;
  const post = (m) => {
    try { window.__bcefPasswords && window.__bcefPasswords.postMessage(JSON.stringify(m)); } catch (_) {}
  };
  const TEXTY = new Set(['text', 'email', 'tel', '']);
  const scopeOf = (el) => (el && (el.form || el.closest('form'))) || document;
  const visible = (el) => !!(el && (el.offsetWidth || el.offsetHeight || el.getClientRects().length));
  const userFieldFor = (pw) => {
    const inputs = Array.from(scopeOf(pw).querySelectorAll('input'))
      .filter((i) => visible(i) && (TEXTY.has((i.type || '').toLowerCase()) || /username|email/.test(i.autocomplete || '')));
    let best = null;
    for (const i of inputs) if (i.compareDocumentPosition(pw) & Node.DOCUMENT_POSITION_FOLLOWING) best = i;
    return best || inputs[0] || null;
  };
  const filledPassword = (scope) =>
    Array.from(scope.querySelectorAll('input[type=password]')).find((p) => p.value && visible(p));
  const capture = (pw) => {
    if (!pw || !pw.value) return;
    const u = userFieldFor(pw);
    post({ type: 'submit', username: u ? u.value : '', password: pw.value });
  };
  document.addEventListener('submit', (e) => capture(filledPassword(e.target)), true);
  document.addEventListener('keydown', (e) => {
    const t = e.target;
    if (e.key === 'Enter' && t && t.tagName === 'INPUT') capture(filledPassword(scopeOf(t)));
  }, true);
  document.addEventListener('click', (e) => {
    const b = e.target && e.target.closest && e.target.closest('button, input[type=submit], [role=button]');
    if (b) capture(filledPassword(scopeOf(b)));
  }, true);
  document.addEventListener('focusin', (e) => {
    const t = e.target;
    if (!(t instanceof HTMLInputElement)) return;
    const type = (t.type || '').toLowerCase();
    const isPassword = type === 'password';
    const isUser = !isPassword && TEXTY.has(type) &&
      (/username|email/.test(t.autocomplete || '') || !!scopeOf(t).querySelector('input[type=password]'));
    if (!isPassword && !isUser) return;
    const r = t.getBoundingClientRect();
    post({ type: 'focus', field: isPassword ? 'password' : 'username', x: r.left, y: r.bottom });
  }, true);
})();
''';

/// Fills the focused login form, but only if the page is still on [origin].
const String _fillScript = r'''
(origin, username, password) => {
  if (location.origin !== origin) return false;
  const visible = (el) => !!(el && (el.offsetWidth || el.offsetHeight || el.getClientRects().length));
  const active = document.activeElement;
  const scope = (active && (active.form || active.closest && active.closest('form'))) || document;
  const pw = Array.from(scope.querySelectorAll('input[type=password]')).find(visible)
    || Array.from(document.querySelectorAll('input[type=password]')).find(visible);
  const inputs = Array.from(((pw && (pw.form || pw.closest('form'))) || scope).querySelectorAll('input'))
    .filter((i) => visible(i) && (['text', 'email', 'tel', ''].includes((i.type || '').toLowerCase()) || /username|email/.test(i.autocomplete || '')));
  let user = null;
  if (pw) { for (const i of inputs) if (i.compareDocumentPosition(pw) & Node.DOCUMENT_POSITION_FOLLOWING) user = i; }
  user = user || inputs[0] || null;
  const setValue = (el, v) => {
    const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set;
    setter.call(el, v);
    el.dispatchEvent(new Event('input', { bubbles: true }));
    el.dispatchEvent(new Event('change', { bubbles: true }));
  };
  if (user && username) setValue(user, username);
  if (pw) setValue(pw, password);
  return !!(pw || user);
}
''';
