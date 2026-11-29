// Captures the pub.dev screenshots from the real app (real Chromium pages).
//
//   flutter test integration_test/screenshots_test.dart -d macos \
//     --dart-define=SCREENSHOT_DIR=$PWD/../screenshots
import 'dart:io';
import 'dart:ui' as ui;

import 'package:better_chromium_cef/better_chromium_cef.dart';
import 'package:better_chromium_cef_example/icons.dart';
import 'package:better_chromium_cef_example/main.dart';
import 'package:better_chromium_cef_example/services.dart';
import 'package:better_chromium_cef_example/theme.dart';
import 'package:better_chromium_cef_example/widgets/chrome.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart' show NavigatorState, Navigator;
import 'package:shadcn_flutter/shadcn_flutter.dart' show TextField;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

const outDir = String.fromEnvironment('SCREENSHOT_DIR');

Future<void> pumpFor(WidgetTester tester, Duration d) async {
  final end = DateTime.now().add(d);
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> pumpUntil(
  WidgetTester tester,
  bool Function() done, {
  Duration timeout = const Duration(seconds: 40),
}) async {
  final end = DateTime.now().add(timeout);
  while (!done() && DateTime.now().isBefore(end)) {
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
  await pumpUntil(tester, () => done, timeout: const Duration(seconds: 90));
  if (error != null) throw error!;
  return value;
}

/// Rasterises the whole window, including Chromium's external textures.
Future<void> capture(WidgetTester tester, String name) async {
  await pumpFor(tester, const Duration(milliseconds: 600));
  final view = tester.binding.renderViews.first;
  final layer = view.debugLayer! as OffsetLayer;
  // The root layer is already in physical pixels (it applies the DPR).
  final physical = view.size * tester.view.devicePixelRatio;
  final ui.Image image = await pumpWhile(
    tester,
    layer.toImage(Offset.zero & physical, pixelRatio: 1),
  );
  final bytes = await pumpWhile(
    tester,
    image.toByteData(format: ui.ImageByteFormat.png),
  );
  final file = File('$outDir/$name.png');
  await file.parent.create(recursive: true);
  await file.writeAsBytes(bytes!.buffer.asUint8List());
  debugPrint('SCREENSHOT ${file.path} ${image.width}x${image.height}');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('capture screenshots', (tester) async {
    final session = File(
      '${BetterChromium.defaultRootCachePath()}/session.json',
    );
    if (session.existsSync()) session.deleteSync();
    await tester.pumpWidget(const BrowserApp(args: WindowArgs(isMain: true)));
    await pumpUntil(tester, () {
      try {
        return AppServices.instance.spaces.activeSpace?.activeTab != null;
      } on Error {
        return false;
      }
    });
    final s = AppServices.instance;
    final space = s.spaces.activeSpace!;
    s.prefs.theme = ThemePreference.light;

    // --- Browser with tabs, favicons and bookmarks ---------------------------
    final profileId = space.profile.id;
    for (final (url, title) in [
      ('https://flutter.dev/', 'Flutter'),
      ('https://dart.dev/', 'Dart'),
      ('https://pub.dev/', 'pub.dev'),
      ('https://github.com/', 'GitHub'),
      ('https://news.ycombinator.com/', 'Hacker News'),
    ]) {
      if (s.data.bookmarks.findByUrl(profileId, url) == null) {
        s.data.bookmarks.add(profileId: profileId, url: url, title: title);
      }
    }
    final first = space.activeTab!;
    await pumpWhile(tester, first.controller.loadUrl('https://flutter.dev/'));
    for (final url in [
      'https://dart.dev/',
      'https://pub.dev/',
      'https://github.com/',
    ]) {
      space.newTab(url: url, activate: false);
    }
    for (final t in space.tabs) {
      await pumpWhile(
        tester,
        t.controller.ensureCreated(size: const Size(1300, 760)),
      );
    }
    space.activateTab(first);
    await pumpUntil(
      tester,
      () => space.tabs.every(
        (t) => !t.controller.isLoading && t.controller.title.isNotEmpty,
      ),
    );
    await pumpFor(tester, const Duration(seconds: 3)); // favicons + paint
    await capture(tester, 'browser_white');

    // --- Security panel ------------------------------------------------------
    await tester.tap(find.byType(SecurityChip));
    await pumpFor(tester, const Duration(milliseconds: 500));
    await capture(tester, 'security_panel');
    await tester.tapAt(const Offset(700, 600));
    await pumpFor(tester, const Duration(milliseconds: 300));

    // --- Agent at work: overlay, agent cursor, panel ------------------------
    await tester.tap(
      find.byWidgetPredicate(
        (w) => w is HoverIconButton && w.icon is AgentCursorGlyph,
      ),
    );
    await pumpFor(tester, const Duration(milliseconds: 400));
    await tester.enterText(
      find.widgetWithText(TextField, 'https://example.com'),
      'https://news.ycombinator.com/',
    );
    await tester.tap(find.text('Run demo'));
    await pumpUntil(
      tester,
      () => find.textContaining('now at').evaluate().isNotEmpty,
      timeout: const Duration(seconds: 60),
    );
    await pumpFor(tester, const Duration(seconds: 3));
    await capture(tester, 'agent_at_work');

    // --- Spaces overview grid ------------------------------------------------
    await tester.tap(find.byIcon(AppIcons.squaresFour));
    await pumpFor(tester, const Duration(seconds: 4)); // thumbnails
    await capture(tester, 'spaces_overview');
    await tester.tap(find.byIcon(AppIcons.squaresFour));
    await pumpFor(tester, const Duration(milliseconds: 400));

    // --- Dark theme (agent panel closed, personal space) ---------------------
    await tester.tap(find.byIcon(AppIcons.x).last);
    await pumpFor(tester, const Duration(milliseconds: 400));
    s.spaces.activate(space);
    s.prefs.theme = ThemePreference.dark;
    await pumpFor(tester, const Duration(seconds: 2));
    await capture(tester, 'browser_dark');
    s.prefs.theme = ThemePreference.light;
    await pumpFor(tester, const Duration(seconds: 1));

    // --- Settings › Customize (last: it opens a new route) ---------------------
    await tester.tap(find.byIcon(AppIcons.gearSix));
    await pumpFor(tester, const Duration(milliseconds: 600));
    await tester.tap(find.text('Customize'));
    await pumpFor(tester, const Duration(milliseconds: 600));
    await capture(tester, 'customize');
    s.prefs.theme = ThemePreference.system;

    // Leave nothing running (agent glow animation, settings route).
    for (final task in s.agent.tasks) {
      await pumpWhile(tester, task.finish());
    }
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await pumpFor(tester, const Duration(milliseconds: 500));
  });
}
