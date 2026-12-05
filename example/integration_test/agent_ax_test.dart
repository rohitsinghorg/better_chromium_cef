// Accessibility-tree snapshots against real Chromium, including
// cross-origin (out-of-process) iframes.
//
//   cd example && flutter test integration_test/agent_ax_test.dart -d macos
//
// Serves pages from a local server on two sites (127.0.0.1 and [::1]),
// so the payment iframe runs in its own renderer process.
import 'dart:io';

import 'package:better_chromium_cef/better_chromium_cef.dart';
import 'package:better_chromium_cef_example/main.dart';
import 'package:better_chromium_cef_example/services.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

Future<void> pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 30),
  Object reason = '',
}) async {
  final end = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(end)) {
      fail(
        'Timed out waiting: ${reason is String Function() ? reason() : reason}',
      );
    }
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<T> pumpWhile<T>(WidgetTester tester, Future<T> future) async {
  var done = false;
  late T value;
  Object? error;
  future.then(
    (v) {
      value = v;
      done = true;
    },
    onError: (Object e) {
      error = e;
      done = true;
    },
  );
  await pumpUntil(
    tester,
    () => done,
    timeout: const Duration(seconds: 60),
    reason: 'future',
  );
  if (error != null) throw error!;
  return value;
}

String _mainPage(int port) =>
    '''<!doctype html><title>AX test</title>
<script>addEventListener('message', (e) => { document.title = String(e.data); });</script>
<nav aria-label="Main"><ul><li><a href="#home">Home</a></li></ul></nav>
<h1>Checkout</h1>
<button aria-labelledby="lbl" onclick="document.title='labelled'">x</button><span id="lbl">Labelled button</span>
<div aria-hidden="true"><button>Decoy</button></div>
<div id="host"></div>
<script>
  const root = document.getElementById('host').attachShadow({mode: 'closed'});
  root.innerHTML = '<button>Shadow button</button>';
  root.querySelector('button').onclick = () => { document.title = 'shadow'; };
</script>
<iframe src="/same" style="height:80px"></iframe>
<div style="height:1500px"></div>
<iframe src="http://[::1]:$port/pay" width="420" height="320"></iframe>
''';

String _payPage(int port) =>
    '''<!doctype html><title>Pay</title>
<input aria-label="Card number">
<button onclick="top.postMessage('paid:' + document.querySelector('input').value, '*')">Pay now</button>
<iframe src="http://127.0.0.1:$port/inner" width="300" height="120"></iframe>
''';

const _samePage =
    '<!doctype html><button onclick="top.document.title=\'same\'">Same frame button</button>';
const _innerPage =
    '<!doctype html><button onclick="top.postMessage(\'inner\', \'*\')">Inner button</button>';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('accessibility snapshot, find and cross-origin iframes', (
    tester,
  ) async {
    // 127.0.0.1 and [::1] on one port:
    // two sites, so the payment iframe gets its own renderer process.
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final port = server.port;
    final server6 = await HttpServer.bind(InternetAddress.loopbackIPv6, port);
    void handle(HttpRequest req) {
      final body = switch (req.uri.path) {
        '/main' => _mainPage(port),
        '/pay' => _payPage(port),
        '/same' => _samePage,
        '/inner' => _innerPage,
        _ => null,
      };
      req.response.statusCode = body == null ? 404 : 200;
      req.response.headers.contentType = ContentType.html;
      req.response.write(body ?? '');
      req.response.close();
    }

    for (final srv in [server, server6]) {
      // Dart sends X-Frame-Options: SAMEORIGIN by default, which would
      // block the cross-origin iframe.
      srv.defaultResponseHeaders.clear();
      srv.listen(handle);
    }
    addTearDown(() async {
      await server.close(force: true);
      await server6.close(force: true);
    });

    final session = File(
      '${BetterChromium.defaultRootCachePath()}${Platform.pathSeparator}session.json',
    );
    if (session.existsSync()) session.deleteSync();
    await tester.pumpWidget(const BrowserApp(args: WindowArgs(isMain: true)));
    await pumpUntil(tester, () {
      try {
        return AppServices.instance.spaces.activeSpace?.activeTab != null;
      } on Error {
        return false;
      }
    }, reason: 'app start');
    final s = AppServices.instance;
    final task = await pumpWhile(
      tester,
      s.agent.taskSpace('ax-${DateTime.now().millisecondsSinceEpoch}'),
    );
    addTearDown(() => s.spaces.removeSpace(task.space));
    final page = await pumpWhile(tester, task.page('p1'));
    await pumpWhile(tester, page.goto('http://127.0.0.1:$port/main'));

    // The cross-origin iframes attach while the page loads.
    late PageSnapshot full;
    final end = DateTime.now().add(const Duration(seconds: 15));
    do {
      full = await pumpWhile(tester, page.snapshot(fullPage: true));
      if (full.text.contains('Inner button')) break;
      await tester.pump(const Duration(milliseconds: 300));
    } while (DateTime.now().isBefore(end));
    final text = full.text;
    debugPrint(text);
    expect(text, contains('navigation "Main"'));
    expect(text, contains('heading(1) "Checkout"'));
    expect(text, contains('button "Labelled button"'));
    expect(text, contains('button "Shadow button"'));
    expect(text, isNot(contains('Decoy')));
    expect(text, contains('button "Same frame button"'));
    expect(text, contains('textbox "Card number"'));
    expect(text, contains('button "Pay now"'));
    expect(text, contains('button "Inner button"'));

    // The viewport outline stops at the fold.
    final top = await pumpWhile(tester, page.snapshot());
    expect(top.text, contains('Shadow button'));
    expect(top.text, isNot(contains('Pay now')));
    expect(top.text, contains('more interactive elements below the viewport'));

    Future<void> titleIs(String title) => pumpUntil(
      tester,
      () => page.title == title,
      timeout: const Duration(seconds: 10),
      reason: () => 'title "$title", got "${page.title}"',
    );

    // Closed shadow root.
    await pumpWhile(tester, page.click(top.find('Shadow button')!.ref));
    await titleIs('shadow');

    // Same-origin iframe.
    final same = await pumpWhile(tester, page.snapshot(fullPage: true));
    await pumpWhile(tester, page.click(same.find('Same frame button')!.ref));
    await titleIs('same');

    // Cross-origin iframe below the fold: fill, then click by role + name.
    final card = await pumpWhile(
      tester,
      page.find(role: 'textbox', name: 'Card number'),
    );
    await pumpWhile(tester, page.fill(card.single.ref, '4242'));
    await pumpWhile(tester, page.click('role=button[name="Pay now"]'));
    await titleIs('paid:4242');

    // Nested cross-origin iframe (127.0.0.1 inside [::1] inside
    // 127.0.0.1).
    final inner = await pumpWhile(
      tester,
      page.find(role: 'button', name: 'inner'),
    );
    await pumpWhile(tester, page.click(inner.first.ref));
    await titleIs('inner');

    // The DOM outline is still available.
    final dom = await pumpWhile(
      tester,
      page.snapshot(source: SnapshotSource.dom, fullPage: true),
    );
    expect(dom.text, contains('Labelled button'));

    // Refs from before a navigation are stale.
    final before = await pumpWhile(tester, page.snapshot(fullPage: true));
    final ref = before.find('Labelled button')!.ref;
    await pumpWhile(tester, page.goto('http://127.0.0.1:$port/main?again'));
    String? code;
    try {
      await pumpWhile(tester, page.click(ref));
    } on AgentException catch (e) {
      code = e.code;
    }
    expect(code, AgentErrorCode.staleRef);

    await pumpWhile(tester, task.finish());
  });
}
