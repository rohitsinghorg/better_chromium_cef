import 'dart:async';
import 'dart:convert';
import 'dart:ui' show Offset, Size;

import 'package:flutter/foundation.dart';

import '../better_chromium.dart';
import '../controller.dart';
import '../events.dart';
import '../keys.dart';
import '../native_bridge.dart';
import '../profile.dart';
import '../spaces/space.dart';
import 'page_script.dart';

/// Error codes raised by agent operations.
abstract final class AgentErrorCode {
  static const timeout = 'BCEF_TIMEOUT';
  static const navigationTimeout = 'BCEF_NAVIGATION_TIMEOUT';
  static const evaluationTimedOut = 'BCEF_PAGE_EVALUATION_TIMED_OUT';
  static const pageUnresponsive = 'BCEF_PAGE_UNRESPONSIVE';
  static const notFound = 'BCEF_ELEMENT_NOT_FOUND';
  static const staleRef = 'BCEF_STALE_REF';
  static const forbidden = 'BCEF_FORBIDDEN';
  static const closed = 'BCEF_CLOSED';
  static const navigationFailed = 'BCEF_NAVIGATION_FAILED';
}

class AgentException implements Exception {
  AgentException(this.code, this.message);
  final String code;
  final String message;
  @override
  String toString() => '$code: $message';
}

/// An interactive element from a [PageSnapshot].
class SnapshotNode {
  const SnapshotNode({
    required this.ref,
    required this.role,
    required this.name,
    this.value,
    this.href,
    this.checked = false,
    this.disabled = false,
  });

  factory SnapshotNode.fromJson(Map<String, dynamic> j) => SnapshotNode(
    ref: '@${j['ref']}',
    role: j['role'] as String? ?? '',
    name: j['name'] as String? ?? '',
    value: j['value'] as String?,
    href: j['href'] as String?,
    checked: j['checked'] == true,
    disabled: j['disabled'] == true,
  );

  /// Target for [AgentPage.click]/[AgentPage.fill], e.g. `@12`.
  final String ref;
  final String role;
  final String name;
  final String? value;
  final String? href;
  final bool checked;
  final bool disabled;

  @override
  String toString() => '$ref $role "$name"';
}

/// Compact text outline of a page for an LLM, plus its interactive elements.
///
/// ```text
/// page "Sign in – Example" https://example.com/login
/// heading(1) "Welcome back"
/// @1 textbox "Email" value=""
/// @2 textbox "Password" value="" [password]
/// @3 button "Sign in"
/// @4 link "Forgot password?" -> /reset
/// ```
class PageSnapshot {
  const PageSnapshot({
    required this.url,
    required this.title,
    required this.text,
    required this.nodes,
  });

  factory PageSnapshot.fromJson(Map<String, dynamic> j) => PageSnapshot(
    url: j['url'] as String? ?? '',
    title: j['title'] as String? ?? '',
    text: j['text'] as String? ?? '',
    nodes: [
      for (final n in j['nodes'] as List<dynamic>? ?? const [])
        SnapshotNode.fromJson(n as Map<String, dynamic>),
    ],
  );

  final String url;
  final String title;
  final String text;
  final List<SnapshotNode> nodes;

  /// First node whose accessible name contains [text] (case-insensitive).
  SnapshotNode? find(String text, {String? role}) {
    final want = text.toLowerCase();
    for (final n in nodes) {
      if (role != null && n.role != role) continue;
      if (n.name.toLowerCase().contains(want)) return n;
    }
    return null;
  }

  @override
  String toString() => text;
}

/// Response of [AgentPage.fetch].
class AgentFetchResponse {
  const AgentFetchResponse(this.status, this.headers, this.body);
  final int status;
  final Map<String, String> headers;
  final String body;
  bool get ok => status >= 200 && status < 300;
  Object? json() => jsonDecode(body);
}

/// How agent pages answer JavaScript dialogs (agents never see native UI).
enum AgentDialogPolicy { accept, dismiss }

/// Entry point for automation, in the spirit of "agent works in its own
/// space while the user keeps browsing".
///
/// ```dart
/// final agent = AgentBrowser(spaces);
/// final task = await agent.taskSpace('price-check');
/// final page = await task.page('p1');
/// await page.goto('https://example.com');
/// final snap = await page.snapshot();
/// await page.click(snap.find('More information')!.ref);
/// await task.finish();
/// ```
class AgentBrowser {
  AgentBrowser(
    this.spaces, {
    this.idleTimeout = const Duration(minutes: 30),
    this.defaultTimeout = const Duration(seconds: 30),
    this.viewportSize = const Size(1280, 800),
    this.dialogPolicy = AgentDialogPolicy.accept,
  });

  final SpaceManager spaces;

  /// Agent spaces with no command for this long are closed, unless pinned,
  /// created by the user, or the user was involved (hand-off/take-over).
  final Duration idleTimeout;

  final Duration defaultTimeout;

  /// Size used for agent tabs that are not on screen.
  final Size viewportSize;
  final AgentDialogPolicy dialogPolicy;

  final Map<String, AgentTask> _tasks = {};

  /// Returns the task for the agent space with this id or name, creating the
  /// space if needed. Reusing a name continues the same task across turns.
  Future<AgentTask> taskSpace(
    String nameOrId, {
    BrowserProfile? profile,
    bool activate = false,
  }) async {
    final existing = spaces.byId(nameOrId) ?? spaces.byName(nameOrId);
    if (existing != null && !existing.isClosed) {
      // Resuming an agent space restored from a previous session: the agent
      // gets control back unless a person took over or was asked to act.
      if (existing.createdBy == TabOwner.agent &&
          existing.control == SpaceControl.user &&
          !existing.userInvolved &&
          existing.status != SpaceStatus.needsAttention) {
        existing.returnToAgent();
      }
      return _tasks[existing.id] ??= AgentTask._(this, existing);
    }
    final space = await spaces.createSpace(
      name: nameOrId,
      profile: profile,
      createdBy: TabOwner.agent,
      activate: activate,
    );
    return _tasks[space.id] = AgentTask._(this, space);
  }

  /// Lets an agent act in a space the user created. The user's tabs stay
  /// user-owned; the agent only closes tabs it opens itself.
  AgentTask takeOverSpace(BrowserSpace space) {
    space.setStatus(SpaceStatus.running);
    if (space.control == SpaceControl.user) space.returnToAgent();
    return _tasks[space.id] ??= AgentTask._(this, space);
  }

  List<AgentTask> get tasks => List.unmodifiable(_tasks.values);

  /// Creates a persistent profile owned by the agent.
  Future<BrowserProfile> createProfile([String? name]) {
    final id =
        'agent-${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}';
    return BrowserProfile.open(id, name: name ?? id, createdByAgent: true);
  }

  /// Deletes a profile. Only agent-created profiles may be deleted.
  Future<void> deleteProfile(String id) async {
    final profile = BrowserProfile.byId(id);
    if (profile == null) {
      throw AgentException(AgentErrorCode.notFound, 'No profile $id');
    }
    if (!profile.createdByAgent) {
      throw AgentException(
        AgentErrorCode.forbidden,
        'Agents can only delete profiles they created',
      );
    }
    await profile.delete();
  }

  void _forget(AgentTask task) => _tasks.remove(task.space.id);
}

/// An agent's handle on one [BrowserSpace].
class AgentTask {
  AgentTask._(this.browser, this.space) {
    _armIdleTimer();
  }

  final AgentBrowser browser;
  final BrowserSpace space;
  final Map<BrowserTab, AgentPage> _pages = {};
  Timer? _idle;
  int _pageCounter = 0;
  bool _finished = false;

  bool get isFinished => _finished || space.isClosed;

  void _armIdleTimer() {
    _idle?.cancel();
    _idle = Timer(browser.idleTimeout, () {
      if (space.pinned ||
          space.createdBy == TabOwner.user ||
          space.userInvolved ||
          space.isClosed) {
        return;
      }
      _finished = true;
      browser._forget(this);
      browser.spaces.removeSpace(space);
    });
  }

  /// Runs an agent command: waits while the user is in control, marks the
  /// space as running and resets the idle timer.
  Future<T> _command<T>(Future<T> Function() body) async {
    if (isFinished) {
      throw AgentException(
        AgentErrorCode.closed,
        'Task ${space.name} is finished',
      );
    }
    await space.whenAgentHasControl();
    if (space.isClosed) {
      throw AgentException(
        AgentErrorCode.closed,
        'Space ${space.name} was closed',
      );
    }
    space.touch();
    _armIdleTimer();
    if (space.status != SpaceStatus.running) {
      space.setStatus(SpaceStatus.running);
    }
    return body();
  }

  AgentPage _wrap(BrowserTab tab) => _pages[tab] ??= AgentPage._(this, tab);

  /// The agent tab named [label], opened (at [url]) if it does not exist.
  Future<AgentPage> page(String label, {String? url}) => _command(() async {
    final existing = space.tabByLabel(label);
    if (existing != null) {
      final page = _wrap(existing);
      if (url != null) await page.goto(url);
      return page;
    }
    return _open(label: label, url: url);
  });

  /// Opens a new agent tab with an automatic label (`p1`, `p2`, ...).
  Future<AgentPage> newPage({String? url}) =>
      _command(() => _open(label: null, url: url));

  Future<AgentPage> _open({String? label, String? url}) async {
    String name = label ?? 'p${++_pageCounter}';
    while (label == null && space.tabByLabel(name) != null) {
      name = 'p${++_pageCounter}';
    }
    final tab = space.newTab(
      url: 'about:blank',
      owner: TabOwner.agent,
      label: name,
      activate: space.activeTab == null,
    );
    final page = _wrap(tab);
    await page._prepare();
    if (url != null) await page.goto(url);
    return page;
  }

  /// Every tab in the space, as agent pages.
  List<AgentPage> pages() => [for (final t in space.tabs) _wrap(t)];

  /// The tab the user is looking at in this space, if any.
  AgentPage? userPage() {
    final tab = space.activeTab;
    return tab == null ? null : _wrap(tab);
  }

  /// Asks the user to take over (login, CAPTCHA, 2FA, final confirmation).
  /// Completes when the user returns control to the agent.
  Future<void> handOff(String reason) {
    space.touch();
    return space.handOff(reason);
  }

  /// Hands a tab to the user without closing it.
  void release(String label) {
    final tab = space.tabByLabel(label);
    if (tab == null) {
      throw AgentException(AgentErrorCode.notFound, 'No page $label');
    }
    tab.releaseToUser();
  }

  /// Ends the task: closes agent tabs except [keep] (labels), releases the
  /// kept ones to the user and marks the space done.
  Future<void> finish({List<String> keep = const []}) async {
    if (_finished) return;
    _finished = true;
    _idle?.cancel();
    for (final tab in List.of(space.tabs)) {
      if (tab.owner != TabOwner.agent) continue;
      if (tab.label != null && keep.contains(tab.label)) {
        tab.releaseToUser();
      } else {
        await space.closeTab(tab, byAgent: true);
      }
    }
    space.setStatus(SpaceStatus.done);
    browser._forget(this);
  }
}

/// One tab driven by an agent. Input is dispatched as trusted events through
/// the DevTools protocol, so pages see real clicks and key presses.
class AgentPage {
  AgentPage._(this.task, this.tab) {
    final policy = task.browser.dialogPolicy;
    controller.onJavaScriptDialog ??= (request) {
      _dialogs.add(request);
      return switch (request.kind) {
        JsDialogKind.prompt =>
          policy == AgentDialogPolicy.accept
              ? JsDialogResponse.accept(request.defaultPrompt)
              : const JsDialogResponse.cancel(),
        _ => JsDialogResponse(accept: policy == AgentDialogPolicy.accept),
      };
    };
    controller.onPermissionRequest ??= (_) => PermissionDecision.deny;
    controller.onMediaAccessRequest ??= (_) => 0;
    _consoleSub = controller.onConsoleMessage.listen((m) {
      _console.add(m);
      if (_console.length > 200) _console.removeAt(0);
    });
  }

  final AgentTask task;
  final BrowserTab tab;
  final List<JsDialogRequest> _dialogs = [];
  final List<ConsoleMessage> _console = [];
  // ignore: unused_field
  StreamSubscription<ConsoleMessage>? _consoleSub;

  ChromiumController get controller => tab.controller;
  String? get label => tab.label;
  String get url => controller.url;
  String get title => controller.title;

  /// Dialogs auto-answered on this page.
  List<JsDialogRequest> get dialogs => List.unmodifiable(_dialogs);

  /// The last 200 console messages.
  List<ConsoleMessage> get consoleMessages => List.unmodifiable(_console);

  Duration get _timeout => task.browser.defaultTimeout;

  Future<void> _prepare() async {
    if (!controller.isCreated) {
      await controller.ensureCreated(size: task.browser.viewportSize);
    }
  }

  Future<T> _run<T>(Future<T> Function() body) => task._command(() async {
    if (controller.isClosed) {
      throw AgentException(AgentErrorCode.closed, 'Page $label was closed');
    }
    await _prepare();
    return body();
  });

  // --- Navigation ------------------------------------------------------------

  /// Navigates and waits for the load to finish. Navigations that do not
  /// complete within [timeout] are stopped.
  Future<void> goto(String url, {Duration? timeout}) => _run(() async {
    final done = _waitForLoad(timeout ?? _timeout, url);
    await controller.loadUrl(url);
    await done;
  });

  Future<void> _waitForLoad(Duration timeout, String target) async {
    final completer = Completer<void>();
    var started = false;
    late final StreamSubscription<LoadError> errors;
    void listener() {
      if (controller.isLoading) started = true;
      if (started && !controller.isLoading && !completer.isCompleted) {
        completer.complete();
      }
    }

    controller.addListener(listener);
    errors = controller.onLoadError.listen((e) {
      if (!completer.isCompleted) {
        completer.completeError(
          AgentException(
            AgentErrorCode.navigationFailed,
            '${e.errorText} (${e.errorCode}) loading ${e.url}',
          ),
        );
      }
    });
    try {
      await completer.future.timeout(timeout);
    } on TimeoutException {
      await controller.stopLoading();
      throw AgentException(
        AgentErrorCode.navigationTimeout,
        'Navigation to $target did not finish within ${timeout.inSeconds}s',
      );
    } finally {
      controller.removeListener(listener);
      await errors.cancel();
    }
  }

  /// Waits until the current navigation (e.g. after a click) finishes.
  Future<void> waitForLoad({Duration? timeout}) => _run(() async {
    if (!controller.isLoading) {
      // Give a click-triggered navigation a moment to start.
      await Future<void>.delayed(const Duration(milliseconds: 150));
      if (!controller.isLoading) return;
    }
    final completer = Completer<void>();
    void listener() {
      if (!controller.isLoading && !completer.isCompleted) completer.complete();
    }

    controller.addListener(listener);
    try {
      await completer.future.timeout(timeout ?? _timeout);
    } on TimeoutException {
      throw AgentException(
        AgentErrorCode.navigationTimeout,
        'Page did not finish loading',
      );
    } finally {
      controller.removeListener(listener);
    }
  });

  Future<void> back() => _run(() async {
    final done = _waitForLoad(_timeout, 'history back');
    await controller.goBack();
    await done;
  });

  Future<void> reload() => _run(() async {
    final done = _waitForLoad(_timeout, url);
    await controller.reload();
    await done;
  });

  // --- Reading ------------------------------------------------------------------

  /// Outline of the visible page (or the whole document with [fullPage]).
  /// Refs (`@N`) stay valid until the next snapshot or navigation.
  Future<PageSnapshot> snapshot({
    bool fullPage = false,
    int maxNodes = 800,
  }) => _run(() async {
    final r = await _eval(
      'window.__bcef.snapshot(${jsonEncode({'fullPage': fullPage, 'maxNodes': maxNodes})})',
    );
    return PageSnapshot.fromJson(r as Map<String, dynamic>);
  });

  /// Evaluates [expression] in the page (promises are awaited).
  Future<Object?> evaluate(String expression, {Duration? timeout}) =>
      _run(() => _evalRaw(expression, timeout: timeout));

  Future<Object?> _evalRaw(String expression, {Duration? timeout}) async {
    final t = timeout ?? _timeout;
    try {
      return await controller
          .evaluateJavaScript(expression, timeout: t)
          .timeout(t + const Duration(seconds: 2));
    } on TimeoutException {
      throw AgentException(
        AgentErrorCode.evaluationTimedOut,
        'evaluate() did not finish within ${t.inSeconds}s',
      );
    } on JavaScriptException catch (e) {
      if (e.message.contains('BCEF_STALE_REF')) {
        throw AgentException(AgentErrorCode.staleRef, e.message);
      }
      rethrow;
    }
  }

  Future<Object?> _eval(String expression) =>
      _evalRaw('$agentPageScript\n;($expression)');

  /// Fetches [url] from inside the page: same cookies, origin and CORS rules
  /// as the page itself.
  Future<AgentFetchResponse> fetch(
    String url, {
    String method = 'GET',
    Map<String, String> headers = const {},
    String? body,
  }) => _run(() async {
    final r = await _evalRaw(
      '''
fetch(${jsonEncode(url)}, ${jsonEncode({'method': method, 'headers': headers, 'body': ?body, 'credentials': 'include'})})
  .then(async (r) => ({status: r.status, headers: Object.fromEntries(r.headers.entries()), body: await r.text()}))''',
    ) as Map<String, dynamic>;
    return AgentFetchResponse(
      (r['status'] as num).toInt(),
      (r['headers'] as Map).map((k, v) => MapEntry('$k', '$v')),
      r['body'] as String? ?? '',
    );
  });

  /// PNG screenshot. Fails with `BCEF_PAGE_UNRESPONSIVE` if the renderer
  /// does not answer.
  Future<Uint8List> screenshot({bool fullPage = false}) => _run(() async {
    try {
      return await controller.screenshot(fullPage: fullPage).timeout(_timeout);
    } on TimeoutException {
      throw AgentException(
        AgentErrorCode.pageUnresponsive,
        'screenshot() timed out; the page may be hung',
      );
    }
  });

  Future<bool> pdf(String path) => _run(() => controller.printToPdf(path));

  // --- Acting -------------------------------------------------------------------

  Future<Map<String, dynamic>> _point(String target) async {
    final p = await _eval('window.__bcef.point(${jsonEncode(target)})');
    if (p is! Map<String, dynamic>) {
      throw AgentException(
        AgentErrorCode.notFound,
        'No element matches $target',
      );
    }
    return p;
  }

  Future<void> _mouse(
    String type,
    num x,
    num y, {
    String button = 'left',
    int clickCount = 1,
    int buttons = 0,
  }) {
    if (type != 'mouseWheel') {
      tab.agentPointer.value = AgentPointer(
        Offset(x.toDouble(), y.toDouble()),
        pressed: type == 'mousePressed',
        at: DateTime.now(),
      );
    }
    return controller.callCdp('Input.dispatchMouseEvent', {
      'type': type,
      'x': x,
      'y': y,
      'button': button,
      'buttons': buttons,
      'clickCount': clickCount,
    });
  }

  /// Clicks the center of [target] (`@ref`, `text=...` or CSS selector)
  /// after scrolling it into view.
  Future<void> click(
    String target, {
    String button = 'left',
    int clickCount = 1,
  }) => _run(() async {
    final p = await _point(target);
    final x = p['x'] as num, y = p['y'] as num;
    final mask = switch (button) {
      'right' => 2,
      'middle' => 4,
      _ => 1,
    };
    await _mouse('mouseMoved', x, y, button: 'none');
    for (var i = 1; i <= clickCount; i++) {
      await _mouse(
        'mousePressed',
        x,
        y,
        button: button,
        clickCount: i,
        buttons: mask,
      );
      await _mouse('mouseReleased', x, y, button: button, clickCount: i);
    }
  });

  Future<void> hover(String target) => _run(() async {
    final p = await _point(target);
    await _mouse('mouseMoved', p['x'] as num, p['y'] as num, button: 'none');
  });

  /// Replaces the content of a text field with [value].
  Future<void> fill(String target, String value) => _run(() async {
    // Show the agent cursor on the field being filled.
    final p = await _point(target);
    tab.agentPointer.value = AgentPointer(
      Offset((p['x'] as num).toDouble(), (p['y'] as num).toDouble()),
      at: DateTime.now(),
    );
    final tag = await _eval(
      'window.__bcef.focusForFill(${jsonEncode(target)})',
    );
    if (tag == null) {
      throw AgentException(
        AgentErrorCode.notFound,
        'No element matches $target',
      );
    }
    if (value.isEmpty) {
      await _key('Delete');
    } else {
      await controller.insertText(value);
    }
  });

  /// Types [text] key by key into the focused element.
  Future<void> type(String text, {Duration delay = Duration.zero}) =>
      _run(() async {
        for (final char in text.runes.map(String.fromCharCode)) {
          final key = char == '\n'
              ? domKeyForName('Enter')
              : domKeyForCharacter(char);
          await controller.dispatchKey(type: 'keyDown', key: key);
          await controller.dispatchKey(type: 'keyUp', key: key);
          if (delay > Duration.zero) await Future<void>.delayed(delay);
        }
      });

  /// Presses a key or chord: `Enter`, `Tab`, `ArrowDown`, `Control+A`,
  /// `Meta+Shift+K`.
  Future<void> press(String keys) => _run(() => _key(keys));

  Future<void> _key(String keys) async {
    final parts = keys.split('+');
    final main = domKeyForName(parts.last);
    var modifiers = 0;
    final held = <DomKey>[];
    for (final m in parts.sublist(0, parts.length - 1)) {
      final bit = switch (m) {
        'Alt' => CdpModifiers.alt,
        'Control' || 'Ctrl' => CdpModifiers.control,
        'Meta' || 'Command' || 'Cmd' => CdpModifiers.meta,
        'Shift' => CdpModifiers.shift,
        _ => throw ArgumentError('Unknown modifier $m in $keys'),
      };
      modifiers |= bit;
      final key = domKeyForName(
        m == 'Ctrl'
            ? 'Control'
            : (m == 'Cmd' || m == 'Command')
            ? 'Meta'
            : m,
      );
      held.add(key);
      await controller.dispatchKey(
        type: 'keyDown',
        key: key,
        modifiers: modifiers,
      );
    }
    await controller.dispatchKey(
      type: 'keyDown',
      key: main,
      modifiers: modifiers,
    );
    await controller.dispatchKey(
      type: 'keyUp',
      key: main,
      modifiers: modifiers,
    );
    for (final key in held.reversed) {
      await controller.dispatchKey(
        type: 'keyUp',
        key: key,
        modifiers: modifiers,
      );
    }
  }

  /// Selects options of a `<select>` by value or visible text. Returns the
  /// selected values.
  Future<List<String>> select(
    String target,
    List<String> values,
  ) => _run(() async {
    final r = await _eval(
      'window.__bcef.selectOptions(${jsonEncode(target)}, ${jsonEncode(values)})',
    );
    if (r is! List) {
      throw AgentException(
        AgentErrorCode.notFound,
        '$target is not a <select>',
      );
    }
    return [for (final v in r) '$v'];
  });

  /// Scrolls the page by ([dx], [dy]) CSS pixels with a real wheel event.
  Future<void> scroll({double dx = 0, double dy = 600}) => _run(() async {
    final size = controller.size;
    await controller.callCdp('Input.dispatchMouseEvent', {
      'type': 'mouseWheel',
      'x': size.width / 2,
      'y': size.height / 2,
      'deltaX': dx,
      'deltaY': dy,
    });
  });

  /// Waits until [selector] (`@ref`, `text=` or CSS) matches an element.
  Future<void> waitForSelector(String selector, {Duration? timeout}) =>
      _run(() async {
        final deadline = DateTime.now().add(timeout ?? _timeout);
        while (DateTime.now().isBefore(deadline)) {
          final found = await _eval(
            '!!window.__bcef.resolve(${jsonEncode(selector)})',
          );
          if (found == true) return;
          await Future<void>.delayed(const Duration(milliseconds: 150));
        }
        throw AgentException(
          AgentErrorCode.timeout,
          'Timed out waiting for $selector',
        );
      });

  /// Sets files on an `<input type=file>` without opening a file picker.
  Future<void> setInputFiles(String target, List<String> absolutePaths) => _run(
    () async {
      final r = await controller.callCdp('Runtime.evaluate', {
        'expression':
            '$agentPageScript\n;(window.__bcef.resolve(${jsonEncode(target)}))',
        'returnByValue': false,
      });
      final objectId = (r['result'] as Map<String, dynamic>?)?['objectId'];
      if (objectId == null) {
        throw AgentException(
          AgentErrorCode.notFound,
          'No element matches $target',
        );
      }
      await controller.callCdp('DOM.setFileInputFiles', {
        'files': absolutePaths,
        'objectId': objectId,
      });
    },
  );

  /// Waits for the next download started from this page to finish.
  Future<DownloadItem> waitForDownload({Duration? timeout}) => _run(() async {
    final done = controller.onDownload.firstWhere((d) => d.isDone);
    try {
      return await done.timeout(timeout ?? const Duration(minutes: 5));
    } on TimeoutException {
      throw AgentException(
        AgentErrorCode.timeout,
        'No download finished in time',
      );
    }
  });

  static const Set<String> _cookieReadMethods = {
    'Network.getCookies',
    'Network.getAllCookies',
    'Storage.getCookies',
  };

  /// Raw DevTools protocol access. Cookie-reading methods are blocked unless
  /// [BetterChromiumSettings.allowAgentCookieReads] is set.
  Future<Map<String, dynamic>> cdp(
    String method, [
    Map<String, Object?> params = const {},
  ]) => _run(() async {
    if (_cookieReadMethods.contains(method) &&
        !BetterChromium.settings.allowAgentCookieReads) {
      throw AgentException(
        AgentErrorCode.forbidden,
        '$method is blocked for agents (BetterChromiumSettings.allowAgentCookieReads)',
      );
    }
    return controller.callCdp(method, params);
  });

  /// Closes this page. Only agent-owned pages can be closed by the agent.
  Future<void> close() async {
    try {
      await task.space.closeTab(tab, byAgent: true);
    } on StateError catch (e) {
      throw AgentException(AgentErrorCode.forbidden, e.message);
    } on ChromiumException catch (e) {
      throw AgentException(AgentErrorCode.closed, e.message);
    }
    await _consoleSub?.cancel();
  }
}
