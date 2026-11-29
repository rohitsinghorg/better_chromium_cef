// Golden (screenshot) tests for the example browser's UI pieces.
//
//   flutter test test/golden                    # compare with goldens/
//   flutter test test/golden --update-goldens   # re-record after an intended change
@Tags(['golden'])
library;

import 'package:better_chromium_cef/better_chromium_cef.dart';
import 'package:better_chromium_cef_example/theme.dart';
import 'package:better_chromium_cef_example/widgets/chrome.dart';
import 'package:better_chromium_cef_example/widgets/spaces.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:better_chromium_cef_example/icons.dart';
import 'package:shadcn_flutter/shadcn_flutter.dart';

import 'golden_helpers.dart';

void main() {
  late BrowserData data;
  late BrowserProfile profile;
  late BrowserSpace tabSpace;
  final addressTabs = <String, ChromiumController>{};

  setUpAll(() async {
    await loadAppFonts();
    // Engine init and tab creation run once, outside the per-test fake-async
    // zones (a future created in one test's zone never completes in another).
    installFakeNative();
    profile = await BrowserProfile.open('golden');
    tabSpace = await SpaceManager().createSpace(name: 'Work', profile: profile);
    final a = tabSpace.newTab(url: 'https://flutter.dev');
    final b = tabSpace.newTab(url: 'https://dart.dev', activate: false);
    final c = tabSpace.newTab(
      url: 'https://example.com',
      owner: TabOwner.agent,
      activate: false,
    );
    await fakeLoaded(
      a.controller,
      'Flutter - Build apps for any screen',
      'https://flutter.dev',
    );
    await fakeLoaded(
      b.controller,
      'Dart programming language',
      'https://dart.dev',
    );
    await fakeLoaded(c.controller, 'Example Domain', 'https://example.com');

    // Address-bar states: one controller per security level.
    const longUrl =
        'https://docs.example.com/guides/getting-started/installation/configuration/'
        'advanced-options/very/long/path/that/keeps/going?query=parameters&and=more#section';
    final states = {
      'secure': ('https://flutter.dev/', 'secure'),
      'insecure': ('http://neverssl.com/', 'insecure'),
      'broken': ('https://expired.badssl.com/', 'insecure-broken'),
      'long': (longUrl, 'secure'),
    };
    for (final e in states.entries) {
      final ctrl = ChromiumController(profile: profile, initialUrl: e.value.$1);
      await fakeLoaded(ctrl, 'Page', e.value.$1);
      fakeSecurity(ctrl, e.value.$2);
      addressTabs[e.key] = ctrl;
    }
  });

  setUp(() async {
    installFakeNative();
    data = BrowserData.inMemory();
    profile = await BrowserProfile.open('golden');
  });

  tearDown(() => data.close());

  void addBookmarks() {
    final b = data.bookmarks;
    b.add(profileId: profile.id, url: 'https://flutter.dev', title: 'Flutter');
    b.add(
      profileId: profile.id,
      url: 'https://dart.dev/language',
      title: 'Dart language tour — a very long bookmark title that must be truncated',
    );
    final folder = b.addFolder(profileId: profile.id, title: 'Work');
    b.add(
      profileId: profile.id,
      url: 'https://github.com',
      title: 'GitHub',
      parentId: folder.id,
    );
    b.add(
      profileId: profile.id,
      url: 'https://news.ycombinator.com/',
      title: '',
    );
  }

  Widget bar() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      BookmarksBar(
        profile: profile,
        store: data.bookmarks,
        onOpen: (_, {background = false}) {},
      ),
      const Divider(),
    ],
  );

  for (final dark in [false, true]) {
    final mode = dark ? 'dark' : 'light';

    testWidgets('bookmarks bar ($mode)', (tester) async {
      addBookmarks();
      await pumpGolden(tester, bar(), size: const Size(900, 60), dark: dark);
      await expectLater(
        find.byType(Scaffold),
        matchesGoldenFile('goldens/bookmarks_bar_$mode.png'),
      );
    });

    testWidgets('tab strip ($mode)', (tester) async {
      await pumpGolden(
        tester,
        TabStrip(
          space: tabSpace,
          accent: const Color(0xFF18181B),
          onNewTab: () {},
        ),
        size: const Size(900, 44),
        dark: dark,
      );
      await expectLater(
        find.byType(Scaffold),
        matchesGoldenFile('goldens/tab_strip_$mode.png'),
      );
    });
  }

  testWidgets('bookmarks bar hover', (tester) async {
    addBookmarks();
    await pumpGolden(tester, bar(), size: const Size(900, 60));
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.text('Flutter')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/bookmarks_bar_hover.png'),
    );
  });

  for (final state in ['secure', 'insecure', 'broken', 'long']) {
    testWidgets('address bar ($state)', (tester) async {
      final ctrl = addressTabs[state]!;
      if (state == 'secure') {
        data.bookmarks.add(
          profileId: profile.id,
          url: ctrl.url,
          title: 'Flutter',
        );
      }
      await pumpGolden(
        tester,
        Align(
          alignment: Alignment.topCenter,
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: AddressBar(
              controller: ctrl,
              focusNode: FocusNode(),
              accent: const Color(0xFF18181B),
              onNavigate: (_) {},
              data: data,
              prefs: BrowserPreferences(data.settings),
            ),
          ),
        ),
        size: const Size(560, 56),
      );
      await expectLater(
        find.byType(Scaffold),
        matchesGoldenFile('goldens/address_bar_$state.png'),
      );
    });
  }

  testWidgets('address bar security panel', (tester) async {
    await pumpGolden(
      tester,
      Align(
        alignment: Alignment.topCenter,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: AddressBar(
            controller: addressTabs['secure']!,
            focusNode: FocusNode(),
            accent: const Color(0xFF18181B),
            onNavigate: (_) {},
            data: data,
            prefs: BrowserPreferences(data.settings),
          ),
        ),
      ),
      size: const Size(560, 300),
    );
    await tester.tap(find.byType(SecurityChip));
    await tester.pump(const Duration(milliseconds: 200));
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/address_bar_security_panel.png'),
    );
  });

  testWidgets('bookmarks bar empty state', (tester) async {
    await pumpGolden(tester, bar(), size: const Size(600, 40));
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/bookmarks_bar_empty.png'),
    );
  });

  testWidgets('icon buttons: normal, hover, selected, disabled', (
    tester,
  ) async {
    await pumpGolden(
      tester,
      Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            HoverIconButton(
              key: const Key('hover'),
              icon: const Icon(AppIcons.arrowLeft),
              onPressed: () {},
            ),
            const Gap(12),
            HoverIconButton(
              icon: const Icon(AppIcons.arrowClockwise),
              onPressed: () {},
            ),
            const Gap(12),
            HoverIconButton(
              icon: const Icon(AppIcons.star),
              onPressed: () {},
              selected: true,
            ),
            const Gap(12),
            const HoverIconButton(
              icon: Icon(AppIcons.arrowRight),
              onPressed: null,
            ),
          ],
        ),
      ),
      size: const Size(220, 60),
    );
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.byKey(const Key('hover'))));
    await tester.pump(); // hover state
    await tester.pump(const Duration(milliseconds: 200)); // highlight fade-in
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/icon_buttons.png'),
    );
  });

  testWidgets('spaces rail and overview grid', (tester) async {
    final spaces = SpaceManager();
    final personal = await spaces.createSpace(
      name: 'Personal',
      profile: profile,
    );
    personal.newTab(url: 'https://flutter.dev');
    final agent = await spaces.createSpace(
      name: 'Price check',
      profile: profile,
      createdBy: TabOwner.agent,
      activate: false,
    );
    agent.newTab(url: 'https://example.com', owner: TabOwner.agent);
    final waiting = await spaces.createSpace(
      name: 'Sign-in needed',
      profile: profile,
      createdBy: TabOwner.agent,
      activate: false,
    );
    waiting.newTab(url: 'https://accounts.example.com', owner: TabOwner.agent);
    waiting.handOff('Please sign in');
    final done = await spaces.createSpace(
      name: 'Research',
      profile: profile,
      activate: false,
    );
    done.setStatus(SpaceStatus.done);
    done.setPinned(true);
    final thumbs = Thumbnails();
    await pumpGolden(
      tester,
      Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SpaceRail(
            spaces: spaces,
            accent: const Color(0xFF18181B),
            overviewOpen: true,
            onOverview: () {},
            onNewSpace: () {},
            onSettings: () {},
          ),
          const VerticalDivider(),
          Expanded(
            child: SpacesOverview(
              spaces: spaces,
              thumbnails: thumbs,
              accent: const Color(0xFF18181B),
              onOpen: (_) {},
              onNewSpace: () {},
              onNewIncognito: () {},
            ),
          ),
        ],
      ),
      size: const Size(1100, 560),
    );
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/spaces_overview.png'),
    );
  });

  testWidgets('agent overlay: agent driving and user holding', (tester) async {
    final spaces = SpaceManager();
    final space = await spaces.createSpace(
      name: 'Agent',
      profile: profile,
      createdBy: TabOwner.agent,
    );
    final tab = space.newTab(url: 'https://example.com', owner: TabOwner.agent);
    tab.agentPointer.value = AgentPointer(
      const Offset(220, 150),
      at: DateTime(2026),
    );
    Widget overlay() => Row(
      children: [
        Expanded(
          child: AgentOverlay(
            tab: tab,
            child: const ColoredBox(
              color: Color(0xFFF4F4F5),
              child: Center(child: Text('Page content')),
            ),
          ),
        ),
      ],
    );
    await pumpGolden(tester, overlay(), size: const Size(640, 320));
    await tester.pump(const Duration(milliseconds: 500));
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/agent_overlay_driving.png'),
    );

    space.handOff('Please sign in to continue');
    await tester.pump(const Duration(milliseconds: 300));
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/agent_overlay_handoff.png'),
    );
  });
}
