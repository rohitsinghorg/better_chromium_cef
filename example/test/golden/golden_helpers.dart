import 'dart:convert';

import 'package:better_chromium_cef/better_chromium_cef.dart';
import 'package:better_chromium_cef/src/native_bridge.dart';
import 'package:better_chromium_cef_example/theme.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shadcn_flutter/shadcn_flutter.dart';

/// Loads every font declared by the app and its packages (Geist, Lucide
/// icons, ...) so goldens show real text and icons instead of Ahem boxes.
Future<void> loadAppFonts() async {
  final manifest =
      jsonDecode(await rootBundle.loadString('FontManifest.json')) as List;
  for (final family in manifest.cast<Map<String, dynamic>>()) {
    final loader = FontLoader(family['family'] as String);
    for (final font in (family['fonts'] as List).cast<Map<String, dynamic>>()) {
      loader.addFont(rootBundle.load(font['asset'] as String));
    }
    await loader.load();
  }
}

/// Answers the plugin's method channel like the native side would, so
/// profiles and tabs can be created without Chromium.
void installFakeNative() {
  var browsers = 1;
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(NativeBridge.channel, (call) async {
        final args =
            jsonDecode(call.arguments as String) as Map<String, dynamic>;
        switch (call.method) {
          case 'initialize':
            return jsonEncode({'cefVersion': 'x', 'chromiumVersion': '158'});
          case 'createProfile':
            return jsonEncode({'profileId': args['profileId']});
          case 'createBrowser':
            final id = browsers++;
            return jsonEncode({'browserId': id, 'textureId': id});
          default:
            return 'null';
        }
      });
}

/// Gives [controller] a title/URL as if the page had loaded.
Future<void> fakeLoaded(
  ChromiumController controller,
  String title,
  String url,
) async {
  await controller.ensureCreated();
  final id = controller.browserId;
  NativeBridge.instance.dispatch({
    'browserId': id,
    'type': 'addressChange',
    'url': url,
  });
  NativeBridge.instance.dispatch({
    'browserId': id,
    'type': 'titleChange',
    'title': title,
  });
}

/// Renders [child] inside the app's theme on a fixed-size surface.
Future<void> pumpGolden(
  WidgetTester tester,
  Widget child, {
  required Size size,
  bool dark = false,
}) async {
  tester.view.physicalSize = size * 2;
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ShadcnApp(
      debugShowCheckedModeBanner: false,
      theme: lightTheme(),
      darkTheme: darkTheme(),
      themeMode: dark ? ThemeMode.dark : ThemeMode.light,
      home: Scaffold(child: child),
    ),
  );
  await tester.pump(const Duration(milliseconds: 300));
}

/// Reports a CDP security state for [controller] ("secure", "insecure",
/// "insecure-broken", "neutral").
void fakeSecurity(ChromiumController controller, String state) {
  NativeBridge.instance.dispatch({
    'browserId': controller.browserId,
    'type': 'cdpEvent',
    'method': 'Security.visibleSecurityStateChanged',
    'params': {
      'visibleSecurityState': {
        'securityState': state,
        'securityStateIssueIds': const <String>[],
        if (state == 'secure')
          'certificateSecurityState': {
            'subjectName': 'flutter.dev',
            'issuer': 'WR3',
            'protocol': 'TLS 1.3',
            'cipher': 'AES_128_GCM',
            'keyExchange': '',
            'validFrom': 1767225600,
            'validTo': 1774915200,
          },
      },
    },
  });
}
