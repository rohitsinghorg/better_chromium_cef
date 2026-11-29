import 'dart:convert';

import 'package:better_chromium_cef/better_chromium_cef.dart';
import 'package:better_chromium_cef/src/native_bridge.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Native side for data tests: an in-memory credential store and a recorder.
class FakeNative {
  final calls = <(String, Map<String, dynamic>)>[];
  final passwords = <String, String>{};
  final pendingUrls = <String>[];
  int _browsers = 1;

  Future<Object?> handle(MethodCall call) async {
    final a = jsonDecode(call.arguments as String) as Map<String, dynamic>;
    calls.add((call.method, a));
    String key() => '${a['origin']}\n${a['username']}';
    switch (call.method) {
      case 'initialize':
        return jsonEncode({'cefVersion': 'x', 'chromiumVersion': 'y'});
      case 'createProfile':
        return jsonEncode({'profileId': a['profileId']});
      case 'createBrowser':
        final id = _browsers++;
        return jsonEncode({'browserId': id, 'textureId': id});
      case 'cdp':
        return jsonEncode(
          a['method'] == 'Runtime.evaluate'
              ? {
                  'result': {'value': true},
                }
              : {'identifier': 's1'},
        );
      case 'passwordSave':
        passwords[key()] = a['password'] as String;
        return 'true';
      case 'passwordList':
        return jsonEncode([
          for (final k in passwords.keys)
            if (a['origin'] == '' || k.startsWith('${a['origin']}\n'))
              {
                'origin': k.split('\n')[0],
                'username': k.split('\n')[1],
                'created': 1700000000,
                'modified': 1700000000,
              },
        ]);
      case 'passwordGet':
        final p = passwords[key()];
        return p == null ? 'null' : jsonEncode(p);
      case 'passwordDelete':
        passwords.remove(key());
        return 'null';
      case 'takePendingUrls':
        final urls = List.of(pendingUrls);
        pendingUrls.clear();
        return jsonEncode(urls);
      default:
        return 'null';
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FakeNative native;
  late BrowserData data;

  setUp(() {
    native = FakeNative();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(NativeBridge.channel, native.handle);
    data = BrowserData.inMemory();
  });

  tearDown(() => data.close());

  group('history', () {
    test('records, de-duplicates reloads, updates titles and searches', () {
      final h = data.history;
      h.recordVisit(profileId: 'p', url: 'https://a.test/', title: 'A');
      h.recordVisit(profileId: 'p', url: 'https://a.test/'); // reload
      h.recordVisit(profileId: 'p', url: 'https://b.test/docs');
      h.updateTitle(
        profileId: 'p',
        url: 'https://b.test/docs',
        title: 'B docs',
      );
      h.recordVisit(profileId: 'p', url: 'about:blank'); // never recorded
      h.recordVisit(profileId: 'other', url: 'https://c.test/');

      final all = h.query(profileId: 'p');
      expect(all.map((e) => e.url), ['https://b.test/docs', 'https://a.test/']);
      expect(all.first.title, 'B docs');
      expect(all.last.title, 'A', reason: 'empty title keeps the old one');
      expect(
        h.query(profileId: 'p', text: 'docs').single.url,
        'https://b.test/docs',
      );
      expect(
        h.query(profileId: 'p', text: '100%'),
        isEmpty,
        reason: 'LIKE is escaped',
      );
      expect(
        h.suggest(profileId: 'p', input: 'a.te').single.url,
        'https://a.test/',
      );

      h.clear(profileId: 'p');
      expect(h.query(profileId: 'p'), isEmpty);
      expect(h.query(profileId: 'other'), hasLength(1));
    });

    test('changes stream fires on writes', () async {
      final events = <String>[];
      final sub = data.history.changes.listen(events.add);
      data.history.recordVisit(profileId: 'p', url: 'https://a.test/');
      await pumpEventQueue();
      expect(events, hasLength(1));
      expect(native.calls.where((c) => c.$1 == 'broadcast'), isNotEmpty);
      await sub.cancel();
    });

    test(
      'broadcasts from other windows are relayed, own ones ignored',
      () async {
        final events = <String>[];
        final sub = data.bookmarks.changes.listen(events.add);
        NativeBridge.instance.dispatch({
          'type': 'broadcast',
          'topic': 'bcef.data.bookmarks',
          'payload': jsonEncode({'sender': 'another-window', 'detail': ''}),
        });
        await pumpEventQueue();
        expect(events, hasLength(1));
        await sub.cancel();
      },
    );
  });

  group('bookmarks', () {
    test('bar, folders, move, delete and lookup', () {
      final b = data.bookmarks;
      final one = b.add(profileId: 'p', url: 'https://one.test', title: 'One');
      final folder = b.addFolder(profileId: 'p', title: 'Work');
      final two = b.add(
        profileId: 'p',
        url: 'https://two.test',
        title: '',
        parentId: folder.id,
      );
      expect(b.bar('p').map((x) => x.title), ['One', 'Work']);
      expect(two.title, 'https://two.test', reason: 'falls back to URL');
      expect(b.findByUrl('p', 'https://one.test')!.id, one.id);

      b.move(one.id, parentId: folder.id, index: 0);
      expect(b.children(folder.id).map((x) => x.id), [one.id, two.id]);
      expect(() => b.move(folder.id, parentId: folder.id), throwsArgumentError);

      b.delete(folder.id);
      expect(b.bar('p'), isEmpty);
      expect(b.findByUrl('p', 'https://one.test'), isNull, reason: 'cascade');
      b.delete(b.rootFolder('p', BookmarkRoot.bar).id);
      expect(
        b.rootFolder('p', BookmarkRoot.bar),
        isNotNull,
        reason: 'roots stay',
      );
    });

    test('imports Chrome bookmarks', () {
      final n = data.bookmarks.importChromeBookmarks(
        'p',
        jsonEncode({
          'roots': {
            'bookmark_bar': {
              'children': [
                {
                  'type': 'url',
                  'name': 'Flutter',
                  'url': 'https://flutter.dev',
                },
                {
                  'type': 'folder',
                  'name': 'Dev',
                  'children': [
                    {'type': 'url', 'name': 'Dart', 'url': 'https://dart.dev'},
                  ],
                },
              ],
            },
            'other': {
              'children': [
                {'type': 'url', 'name': 'News', 'url': 'https://news.test'},
              ],
            },
          },
        }),
      );
      expect(n, 3);
      expect(data.bookmarks.bar('p').map((b) => b.title), ['Flutter', 'Dev']);
      expect(data.bookmarks.search('p', 'dart').single.url, 'https://dart.dev');
    });
  });

  group('preferences', () {
    test('defaults, persistence and address-bar resolution', () {
      final prefs = BrowserPreferences(data.settings);
      expect(prefs.startupMode, StartupMode.restoreSession);
      expect(prefs.showBookmarksBar, isTrue);
      prefs.searchEngine = SearchEngine.duckDuckGo;
      prefs.showBookmarksBar = false;
      expect(BrowserPreferences(data.settings).searchEngine.id, 'duckduckgo');
      expect(BrowserPreferences(data.settings).showBookmarksBar, isFalse);

      expect(prefs.resolveInput('flutter.dev'), 'https://flutter.dev');
      expect(prefs.resolveInput('localhost:3000/x'), 'http://localhost:3000/x');
      expect(prefs.resolveInput('192.168.1.1'), 'http://192.168.1.1');
      expect(prefs.resolveInput('https://a.test/?q=1'), 'https://a.test/?q=1');
      expect(prefs.resolveInput('about:blank'), 'about:blank');
      expect(
        prefs.resolveInput('how to bake bread'),
        'https://duckduckgo.com/?q=how+to+bake+bread',
      );

      prefs.searchEngine = const SearchEngine(
        'custom',
        'Mine',
        'https://s.test/?k={query}',
      );
      expect(prefs.resolveInput('x y'), 'https://s.test/?k=x+y');
    });
  });

  group('passwords', () {
    test('save, list, reveal, delete and never-save', () async {
      final pm = PasswordManager(data: data);
      await pm.save('https://a.test', 'ann', 's3cret');
      await pm.save('https://b.test', 'bob', 'pw');
      expect((await pm.list()).map((l) => l.username), ['ann', 'bob']);
      final ann = (await pm.list(origin: 'https://a.test')).single;
      expect(await pm.reveal(ann), 's3cret');
      await pm.delete(ann);
      expect(await pm.list(origin: 'https://a.test'), isEmpty);

      pm.setNeverSave('https://c.test', true);
      expect(pm.isNeverSave('https://c.test'), isTrue);
      pm.setNeverSave('https://c.test', false);
      expect(pm.neverSaveOrigins, isEmpty);
    });

    test('form submit offers save/update; focus offers fill', () async {
      final pm = PasswordManager(data: data);
      final profile = await BrowserProfile.open('pw');
      final c = ChromiumController(profile: profile);
      await c.ensureCreated();
      final saves = <PasswordSaveOffer>[];
      final fills = <PasswordFillOffer>[];
      await pm.attach(c, onSaveOffer: saves.add, onFillOffer: fills.add);

      void page(Map<String, Object?> msg, {String origin = 'https://a.test'}) {
        NativeBridge.instance.dispatch({
          'browserId': c.browserId,
          'type': 'cdpEvent',
          'method': 'Runtime.bindingCalled',
          'params': {
            'name': '__bcef_channel___bcefPasswords',
            'payload': jsonEncode({'o': origin, 'm': jsonEncode(msg)}),
          },
        });
      }

      page({'type': 'submit', 'username': 'ann', 'password': 'one'});
      await pumpEventQueue();
      expect(saves.single.isUpdate, isFalse);
      await saves.single.save();

      page({'type': 'submit', 'username': 'ann', 'password': 'one'});
      await pumpEventQueue();
      expect(saves, hasLength(1), reason: 'same password is not offered again');

      page({'type': 'submit', 'username': 'ann', 'password': 'two'});
      await pumpEventQueue();
      expect(saves.last.isUpdate, isTrue);

      page({
        'type': 'submit',
        'username': 'x',
        'password': 'y',
      }, origin: 'chrome://settings');
      await pumpEventQueue();
      expect(saves, hasLength(2), reason: 'non-http origins are ignored');

      page({'type': 'focus', 'field': 'password', 'x': 10, 'y': 40});
      await pumpEventQueue();
      expect(fills.single.logins.single.username, 'ann');
      expect(fills.single.anchor, const Offset(10, 40));
      expect(await fills.single.fill(fills.single.logins.single), isTrue);
      final evaluated = native.calls.lastWhere(
        (c) => c.$1 == 'cdp' && (c.$2['method'] == 'Runtime.evaluate'),
      );
      final expr = (evaluated.$2['params'] as Map)['expression'] as String;
      expect(expr, contains('"https://a.test"'));
      expect(expr, contains('location.origin !== origin'));
    });
  });

  group('history recording via SpaceManager', () {
    test('records persistent profiles, skips incognito and agents', () async {
      final spaces = SpaceManager(data: data);
      final normal = await spaces.createSpace(
        profile: await BrowserProfile.open('rec'),
      );
      final private = await spaces.createSpace(
        profile: await BrowserProfile.incognito(),
      );
      final t1 = normal.newTab(url: 'https://a.test/');
      final t2 = private.newTab(url: 'https://secret.test/');
      final t3 = normal.newTab(
        url: 'https://agent.test/',
        owner: TabOwner.agent,
      );
      for (final t in [t1, t2, t3]) {
        await t.controller.ensureCreated();
      }
      void loaded(BrowserTab t, String url, String title) {
        NativeBridge.instance.dispatch({
          'browserId': t.controller.browserId,
          'type': 'titleChange',
          'title': title,
        });
        NativeBridge.instance.dispatch({
          'browserId': t.controller.browserId,
          'type': 'loadEnd',
          'url': url,
          'httpStatusCode': 200,
        });
      }

      loaded(t1, 'https://a.test/', 'A');
      loaded(t2, 'https://secret.test/', 'S');
      loaded(t3, 'https://agent.test/', 'G');
      await pumpEventQueue();
      expect(data.history.query(profileId: 'rec').map((e) => e.url), [
        'https://a.test/',
      ]);
      expect(data.history.query(profileId: private.profile.id), isEmpty);
    });
  });

  test('default browser: pending URLs are delivered to listeners', () async {
    native.pendingUrls.add('https://from-os.test/');
    final got = <List<String>>[];
    final sub = DefaultBrowser.openUrls.listen(got.add);
    await pumpEventQueue();
    expect(got.single, ['https://from-os.test/']);
    native.pendingUrls.add('https://second.test/');
    NativeBridge.instance.dispatch({'type': 'openUrlsAvailable'});
    await pumpEventQueue();
    expect(got.last, ['https://second.test/']);
    await sub.cancel();
  });
}
