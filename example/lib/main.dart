import 'package:better_chromium_cef/better_chromium_cef.dart';
import 'package:desktop_multi_window/desktop_multi_window.dart' as multi_window;

import 'icons.dart';

import 'package:shadcn_flutter/shadcn_flutter.dart';

import 'browser_window.dart';
import 'services.dart';
import 'theme.dart';

/// Every window (the first one and those opened with ⌘N) runs this entry
/// point in its own Flutter engine; its arguments say what to show.
Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  var windowArgs = const WindowArgs(isMain: true);
  try {
    final controller = await multi_window.WindowController.fromCurrentEngine();
    windowArgs = WindowArgs.parse(controller.arguments);
  } on Object {
    // Single-window embedding (e.g. tests): treat as the main window.
  }
  runApp(BrowserApp(args: windowArgs));
}

class BrowserApp extends StatefulWidget {
  const BrowserApp({super.key, required this.args});
  final WindowArgs args;

  @override
  State<BrowserApp> createState() => _BrowserAppState();
}

class _BrowserAppState extends State<BrowserApp> {
  AppServices? services;
  UiPrefs? ui;
  Object? error;

  @override
  void initState() {
    super.initState();
    AppServices.start(widget.args)
        .then((s) {
          final prefs = UiPrefs(s.data.settings);
          // Theme/accent changes made in any window apply everywhere.
          s.data.settings.changes.listen((key) {
            if (key == 'theme' || key == 'ui.accent') setState(() {});
          });
          setState(() {
            services = s;
            ui = prefs;
          });
        })
        .catchError((Object e) => setState(() => error = e));
  }

  @override
  Widget build(BuildContext context) {
    final s = services;
    final accent = ui?.accent ?? accentChoices['Violet']!;
    final mode = switch (s?.prefs.theme) {
      ThemePreference.light => ThemeMode.light,
      ThemePreference.dark => ThemeMode.dark,
      _ => ThemeMode.system,
    };
    return ShadcnApp(
      title: widget.args.incognito
          ? 'Better Chromium · Incognito'
          : 'Better Chromium',
      debugShowCheckedModeBanner: false,
      theme: lightTheme(),
      darkTheme: darkTheme(),
      // Incognito windows are always dark.
      themeMode: widget.args.incognito ? ThemeMode.dark : mode,
      home: error != null
          ? Scaffold(
              child: Center(
                child: SizedBox(
                  width: 520,
                  child: Alert.destructive(
                    leading: const Icon(AppIcons.warning),
                    title: const Text('Chromium failed to start'),
                    content: Text('$error'),
                  ),
                ),
              ),
            )
          : s == null
          ? Scaffold(
              child: Backdrop(
                accent: accent,
                child: Center(child: CircularProgressIndicator(color: accent)),
              ),
            )
          : BrowserWindow(services: s, ui: ui!),
    );
  }
}
