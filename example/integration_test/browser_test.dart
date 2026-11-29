// End-to-end test of the example browser against real Chromium.
//
//   cd example && flutter test integration_test -d macos
//
// Uses the network (example.com) and the real login keychain (one test item
// is created and deleted again).
import 'dart:convert';
import 'dart:io';

import 'package:better_chromium_cef/better_chromium_cef.dart';
import 'package:better_chromium_cef_example/main.dart';
import 'package:better_chromium_cef_example/services.dart';
import 'package:desktop_multi_window/desktop_multi_window.dart' as multi_window;
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:better_chromium_cef_example/icons.dart';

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

/// Runs [future] while pumping frames so timers, animations and channel
/// replies keep flowing.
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

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('browser end to end', (tester) async {
    // Start from a clean session so earlier runs' spaces don't interfere.
    final session = File(
      '${BetterChromium.defaultRootCachePath()}${Platform.pathSeparator}session.json',
    );
    if (session.existsSync()) session.deleteSync();
    await tester.pumpWidget(const BrowserApp(args: WindowArgs(isMain: true)));
    await pumpUntil(tester, () {
      try {
        return AppServices.instance.spaces.activeSpace?.activeTab != null;
      } on Error {
        return false; // AppServices.instance not set yet.
      }
    }, reason: 'app start');
    final s = AppServices.instance;
    final agentSpaceName = 'itest-${DateTime.now().millisecondsSinceEpoch}';
    expect(s.version.chromium, startsWith('158.'));

    // --- A user tab loads and is recorded in history
    debugPrint(
      'STEP ${DateTime.now().toIso8601String()} A user tab loads and is recorded in history',
    );
    final tab = s.spaces.activeSpace!.activeTab!;
    await pumpWhile(tester, tab.controller.loadUrl('https://example.com/'));
    await pumpUntil(
      tester,
      () => tab.controller.title == 'Example Domain',
      reason: 'page title',
    );
    await pumpUntil(
      tester,
      () => s.data.history
          .query(profileId: 'default', text: 'example.com')
          .isNotEmpty,
      reason: 'history entry',
    );
    expect(find.byType(ChromiumView), findsOneWidget);

    // --- Security state and favicons come from real Chromium ----------------
    await pumpUntil(
      tester,
      () => tab.controller.security.level == SecurityLevel.secure,
      reason: 'example.com is reported as secure',
    );
    expect(tab.controller.security.certificate?.issuer, isNotEmpty);
    await pumpWhile(tester, tab.controller.loadUrl('https://dart.dev/'));
    await pumpUntil(
      tester,
      () => tab.controller.faviconUrls.isNotEmpty,
      reason: 'dart.dev favicon URLs',
    );

    // --- Network follows the OS (desktop VPN / system proxy apply) -----------
    debugPrint(
      'STEP ${DateTime.now().toIso8601String()} Network follows the OS',
    );
    expect(
      await pumpWhile(
        tester,
        BetterChromium.getGlobalPreference('async_dns.enabled'),
      ),
      isFalse,
      reason: 'OS resolver (VPN split DNS) is used',
    );
    expect(
      await pumpWhile(
        tester,
        BetterChromium.getGlobalPreference('dns_over_https.mode'),
      ),
      'off',
      reason: 'DNS goes to the system/VPN DNS servers',
    );
    expect(
      await pumpWhile(
        tester,
        tab.controller.profile!.getPreference('webrtc.ip_handling_policy'),
      ),
      'default_public_interface_only',
    );
    // The page's public IP must equal the OS's (same route, VPN included).
    final client = HttpClient();
    final req = await pumpWhile(
      tester,
      client.getUrl(Uri.parse('https://api.ipify.org')),
    );
    final res = await pumpWhile(tester, req.close());
    final systemIp = await pumpWhile(
      tester,
      res.transform(const Utf8Decoder()).join(),
    );
    client.close();
    final browserIp = await pumpWhile(
      tester,
      tab.controller.evaluateJavaScript(
        "fetch('https://api.ipify.org').then((r) => r.text())",
      ),
    );
    debugPrint('egress ip: system=$systemIp browser=$browserIp');
    expect(
      browserIp,
      systemIp,
      reason: 'browser traffic takes the same route as the OS',
    );

    // --- Bookmarks bar shows a new bookmark
    debugPrint(
      'STEP ${DateTime.now().toIso8601String()} Bookmarks bar shows a new bookmark',
    );
    final bookmark = s.data.bookmarks.add(
      profileId: 'default',
      url: 'https://example.com/',
      title: 'Itest bookmark',
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Itest bookmark'), findsOneWidget);
    s.data.bookmarks.delete(bookmark.id);

    // --- Passwords round-trip through the real keychain
    debugPrint(
      'STEP ${DateTime.now().toIso8601String()} Passwords round-trip through the real keychain',
    );
    const origin = 'https://bcef-itest.invalid';
    await pumpWhile(tester, s.passwords.save(origin, 'itest-user', 'p@ss-123'));
    final logins = await pumpWhile(tester, s.passwords.list(origin: origin));
    expect(logins.single.username, 'itest-user');
    expect(
      await pumpWhile(tester, s.passwords.reveal(logins.single)),
      'p@ss-123',
    );
    await pumpWhile(tester, s.passwords.delete(logins.single));
    expect(await pumpWhile(tester, s.passwords.list(origin: origin)), isEmpty);

    // --- Agent: own space, snapshot, trusted click, overlay, take control
    debugPrint(
      'STEP ${DateTime.now().toIso8601String()} Agent: own space, snapshot, trusted click, overlay, take control',
    );
    final task = await pumpWhile(
      tester,
      s.agent.taskSpace(agentSpaceName, activate: true),
    );
    s.spaces.activate(task.space);
    final page = await pumpWhile(tester, task.page('p1'));
    // A page we control, so the test doesn't depend on a third-party site.
    const testPage =
        '<title>Agent test</title><h1>Agent test page</h1>'
        '<p>Hello agent.</p><a href="https://example.org/">Next page</a>';
    await pumpWhile(
      tester,
      page.goto('data:text/html,${Uri.encodeComponent(testPage)}'),
    );
    final snap = await pumpWhile(tester, page.snapshot());
    expect(snap.text, contains('Agent test page'));
    final link = snap.nodes.where((n) => n.role == 'link').firstOrNull;
    expect(
      link,
      isNotNull,
      reason: 'snapshot had no link:\n${snap.text}\nurl=${page.url}',
    );
    await pumpWhile(tester, page.hover(link!.ref));
    expect(
      page.tab.agentPointer.value,
      isNotNull,
      reason: 'agent cursor position',
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(AgentOverlay), findsOneWidget);
    final pill = find.textContaining('Take control');
    expect(pill, findsOneWidget, reason: 'floating take-control button');
    await tester.tap(pill);
    await tester.pump(const Duration(milliseconds: 300));
    expect(task.space.control, SpaceControl.user);
    expect(find.textContaining('Return to agent'), findsOneWidget);
    await tester.tap(find.textContaining('Return to agent'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(task.space.control, SpaceControl.agent);
    await pumpWhile(tester, task.finish(keep: ['p1']));
    expect(task.space.status, SpaceStatus.done);
    addTearDown(() => s.spaces.removeSpace(task.space));

    // --- External agents: bcef CLI and MCP stdio bridge on the real browser ---
    debugPrint(
      'STEP ${DateTime.now().toIso8601String()} External agents (CLI + MCP)',
    );
    await pumpWhile(tester, s.setAgentsEnabled(true));
    final bcef = '${s.agentKit!.path}/bcef';
    Future<String> cli(List<String> args) async {
      final r = await pumpWhile(
        tester,
        Process.run(
          'sh',
          [bcef, ...args],
          environment: {'BCEF_TASK': 'cli-test'},
        ),
      );
      expect(
        r.exitCode,
        0,
        reason: 'bcef ${args.join(' ')}: ${r.stdout}${r.stderr}',
      );
      return r.stdout as String;
    }

    const formPage =
        '<title>CLI test</title><h1>Agent form</h1>'
        '<input aria-label="Name" id="n"><button onclick="document.title=\'Hi \'+document.getElementById(\'n\').value">Greet</button>';
    await cli(['goto', 'data:text/html,${Uri.encodeComponent(formPage)}']);
    final outline = await cli(['snapshot']);
    expect(outline, contains('Agent form'));
    final nameRef = RegExp(r'(@\d+) textbox "Name"')
        .firstMatch(outline)!
        .group(1)!;
    final buttonRef = RegExp(r'(@\d+) button "Greet"')
        .firstMatch(outline)!
        .group(1)!;
    await cli(['fill', nameRef, 'Rohit']);
    await cli(['click', buttonRef]);
    expect(await cli(['eval', 'document.title']), contains('Hi Rohit'));

    final bridge = await pumpWhile(tester, Process.start('sh', [bcef, 'mcp']));
    bridge.stdin.writeln(
      jsonEncode({
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'initialize',
        'params': {'protocolVersion': '2025-06-18'},
      }),
    );
    bridge.stdin.writeln(
      jsonEncode({
        'jsonrpc': '2.0',
        'id': 2,
        'method': 'tools/call',
        'params': {
          'name': 'page_snapshot',
          'arguments': {'task': 'cli-test'},
        },
      }),
    );
    await pumpWhile(tester, bridge.stdin.close());
    final replies = await pumpWhile(
      tester,
      bridge.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .toList(),
    );
    expect(
      jsonDecode(replies.last)['result']['content'][0]['text'],
      contains('Agent form'),
    );
    await cli(['finish']);
    await pumpWhile(tester, s.setAgentsEnabled(false));

    // --- Spaces overview grid
    debugPrint('STEP ${DateTime.now().toIso8601String()} Spaces overview grid');
    await tester.tap(find.byIcon(AppIcons.squaresFour));
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('Spaces'), findsWidgets);
    expect(find.text(agentSpaceName), findsWidgets);
    await tester.tap(find.byIcon(AppIcons.squaresFour));
    await tester.pump(const Duration(milliseconds: 300));

    // --- Settings › Customize changes the overlay cursor
    debugPrint(
      'STEP ${DateTime.now().toIso8601String()} Settings › Customize changes the overlay cursor',
    );
    await tester.tap(find.byIcon(AppIcons.gearSix));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.text('Customize'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Agent overlay'), findsOneWidget);
    await tester.tap(find.text('sparkle'));
    await tester.pump(const Duration(milliseconds: 200));
    expect(s.data.settings.get<String>('ui.agentCursor'), 'sparkle');
    s.data.settings.set('ui.agentCursor', null);

    // --- A second window gets its own engine and Chromium textures
    debugPrint(
      'STEP ${DateTime.now().toIso8601String()} A second window gets its own engine and Chromium textures',
    );
    await pumpWhile(tester, openBrowserWindow(urls: ['https://example.org/']));
    await pumpUntil(tester, () => true);
    final windows = await pumpWhile(
      tester,
      multi_window.WindowController.getAll(),
    );
    expect(windows.length, greaterThanOrEqualTo(2));
    await tester.pump(const Duration(seconds: 3));
    debugPrint('STEP ${DateTime.now().toIso8601String()} body done');
  });
}
