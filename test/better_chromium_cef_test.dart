import 'dart:convert';
import 'dart:io';

import 'package:better_chromium_cef/better_chromium_cef.dart';
import 'package:better_chromium_cef/src/native_bridge.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Fake native side: records calls and answers like the C++ engine would.
class FakeNative {
  final List<(String, Map<String, dynamic>)> calls = [];
  int _nextBrowser = 1;
  final Map<String, Object? Function(Map<String, dynamic>)> overrides = {};

  List<Map<String, dynamic>> callsTo(String method) => [
    for (final c in calls)
      if (c.$1 == method) c.$2,
  ];

  Future<Object?> handle(MethodCall call) async {
    final args = jsonDecode(call.arguments as String) as Map<String, dynamic>;
    calls.add((call.method, args));
    final override = overrides[call.method];
    if (override != null) return jsonEncode(override(args));
    switch (call.method) {
      case 'initialize':
        return jsonEncode({
          'cefVersion': '158.0.6',
          'chromiumVersion': '158.0.8127.89',
        });
      case 'createProfile':
        return jsonEncode({'profileId': args['profileId']});
      case 'createBrowser':
        final id = _nextBrowser++;
        return jsonEncode({'browserId': id, 'textureId': 100 + id});
      case 'cdp':
        return jsonEncode(<String, Object?>{});
      default:
        return 'null';
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FakeNative native;

  setUp(() {
    native = FakeNative();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(NativeBridge.channel, native.handle);
  });

  Future<ChromiumController> createdController({
    String url = 'https://example.com',
  }) async {
    final profile = await BrowserProfile.open('test');
    final c = ChromiumController(profile: profile, initialUrl: url);
    await c.ensureCreated(size: const Size(800, 600), devicePixelRatio: 2);
    return c;
  }

  void emit(ChromiumController c, Map<String, Object?> event) {
    NativeBridge.instance.dispatch({'browserId': c.browserId, ...event});
  }

  group('keys', () {
    test('letters, digits, punctuation and named keys', () {
      final a = domKeyForName('a');
      expect([a.key, a.code, a.keyCode, a.text], ['a', 'KeyA', 65, 'a']);
      final seven = domKeyForName('7');
      expect([seven.code, seven.keyCode], ['Digit7', 55]);
      expect(domKeyForName('?').code, 'Slash');
      final enter = domKeyForName('Enter');
      expect([enter.keyCode, enter.text], [13, '\r']);
      expect(domKeyForName('ArrowDown').keyCode, 40);
      expect(domKeyForName('F5').keyCode, 116);
      expect(domKeyForName('Tab').text, isNull);
    });
  });

  group('profiles & cookies', () {
    test('proxy configs serialise to Chromium preference shape', () {
      expect(
        const ProxyConfig.fixed(
          'socks5://127.0.0.1:1080',
          bypassList: 'localhost',
        ).toJson(),
        {
          'mode': 'fixed_servers',
          'server': 'socks5://127.0.0.1:1080',
          'bypass_list': 'localhost',
        },
      );
      expect(const ProxyConfig.pac('http://x/proxy.pac').toJson(), {
        'mode': 'pac_script',
        'pac_url': 'http://x/proxy.pac',
      });
      expect(const ProxyConfig.direct().toJson(), {'mode': 'direct'});
    });

    test('profile ids are validated and profiles are cached', () async {
      expect(() => BrowserProfile.open('bad id!'), throwsArgumentError);
      final p1 = await BrowserProfile.open(
        'work',
        proxy: const ProxyConfig.direct(),
      );
      final p2 = await BrowserProfile.open('work');
      expect(identical(p1, p2), isTrue);
      expect(
        native.callsTo('createProfile').where((a) => a['profileId'] == 'work'),
        hasLength(1),
      );
      expect(native.callsTo('createProfile').last['proxy'], {'mode': 'direct'});
    });

    test('incognito profiles are not persistent', () async {
      final p = await BrowserProfile.incognito();
      expect(p.persistent, isFalse);
      expect(native.callsTo('createProfile').last['persistent'], isFalse);
    });

    test('cookie round trip', () async {
      native.overrides['getCookies'] = (_) => [
        {
          'name': 'sid',
          'value': 'abc',
          'domain': '.example.com',
          'path': '/',
          'secure': true,
          'httpOnly': true,
          'sameSite': 'lax',
          'expires': 1893456000.0,
          'creation': 1700000000.0,
          'lastAccess': 1700000000.0,
        },
      ];
      final profile = await BrowserProfile.open('cookies');
      final cookies = await profile.cookies.getCookies(
        url: 'https://example.com',
      );
      expect(cookies.single.name, 'sid');
      expect(cookies.single.sameSite, CookieSameSite.lax);
      expect(cookies.single.expires!.toUtc().year, 2030);
      expect(cookies.single.isSession, isFalse);

      native.overrides['setCookie'] = (_) => true;
      final ok = await profile.cookies.setCookie(
        'https://example.com',
        Cookie(name: 'a', value: 'b', expires: DateTime.utc(2030)),
      );
      expect(ok, isTrue);
      expect(native.callsTo('setCookie').last['expires'], 1893456000.0);
    });
  });

  group('network follows the system (VPN friendly)', () {
    test('engine start applies system DNS and secure-DNS off', () async {
      await createdController();
      final prefs = {
        for (final c in native.callsTo('setPreference'))
          if (c['profileId'] == null) c['name']: c['value'],
      };
      expect(prefs['async_dns.enabled'], isFalse);
      expect(prefs['dns_over_https.mode'], 'off');
      expect(
        native.callsTo('initialize').every((c) => !c.containsKey('proxy')),
        isTrue,
      );
    });

    test('profiles get the WebRTC policy and no proxy unless asked', () async {
      await BrowserProfile.open('vpn-check');
      final webrtc = native
          .callsTo('setPreference')
          .where(
            (c) =>
                c['profileId'] == 'vpn-check' &&
                c['name'] == 'webrtc.ip_handling_policy',
          );
      expect(webrtc.single['value'], 'default_public_interface_only');
      final created = native
          .callsTo('createProfile')
          .lastWhere((c) => c['profileId'] == 'vpn-check');
      expect(created['proxy'], isNull, reason: 'system proxy / VPN must apply');
    });
  });

  group('controller', () {
    test('creates the browser lazily with view size and scale', () async {
      final c = await createdController();
      final args = native.callsTo('createBrowser').last;
      expect(args['width'], 800);
      expect(args['height'], 600);
      expect(args['scale'], 2.0);
      expect(args['url'], 'https://example.com');
      expect(c.textureId, 100 + c.browserId!);
      expect(BetterChromium.isInitialized, isTrue);
    });

    test('navigation state follows native events', () async {
      final c = await createdController();
      var notified = 0;
      c.addListener(() => notified++);
      emit(c, {'type': 'addressChange', 'url': 'https://example.com/a'});
      emit(c, {'type': 'titleChange', 'title': 'A'});
      emit(c, {
        'type': 'loadingState',
        'isLoading': true,
        'canGoBack': true,
        'canGoForward': false,
      });
      emit(c, {'type': 'cursor', 'cursor': 'click'});
      expect(c.url, 'https://example.com/a');
      expect(c.title, 'A');
      expect(c.isLoading, isTrue);
      expect(c.canGoBack, isTrue);
      expect(c.cursor, SystemMouseCursors.click);
      expect(notified, 4);
    });

    test('security state follows CDP security events', () async {
      final c = await createdController();
      expect(c.security.level, SecurityLevel.unknown);
      expect(
        native.callsTo('cdpSubscribe').last['events'],
        contains('Security.visibleSecurityStateChanged'),
      );
      emit(c, {
        'type': 'cdpEvent',
        'method': 'Security.visibleSecurityStateChanged',
        'params': {
          'visibleSecurityState': {
            'securityState': 'secure',
            'securityStateIssueIds': [],
            'certificateSecurityState': {
              'subjectName': 'example.com',
              'issuer': 'DigiCert Global G3',
              'protocol': 'TLS 1.3',
              'cipher': 'AES_128_GCM',
              'keyExchange': '',
              'validFrom': 1700000000,
              'validTo': 1900000000,
            },
          },
        },
      });
      expect(c.security.level, SecurityLevel.secure);
      expect(c.security.certificate!.issuer, 'DigiCert Global G3');
      emit(c, {
        'type': 'cdpEvent',
        'method': 'Security.visibleSecurityStateChanged',
        'params': {
          'visibleSecurityState': {
            'securityState': 'insecure',
            'securityStateIssueIds': ['scheme-is-not-cryptographic'],
          },
        },
      });
      expect(c.security.level, SecurityLevel.insecure);
      expect(c.security.issues, ['scheme-is-not-cryptographic']);
    });

    test('events that race the create reply are not lost', () async {
      final bridge = NativeBridge.instance;
      bridge.dispatch({
        'browserId': 1000,
        'type': 'titleChange',
        'title': 'early',
      });
      final seen = <String>[];
      bridge.addBrowserListener(1000, (e) => seen.add(e['title'] as String));
      expect(seen, ['early']);
      bridge.removeBrowserListener(1000);
    });

    test('evaluateJavaScript returns values and surfaces exceptions', () async {
      final c = await createdController();
      native.overrides['cdp'] = (a) => {
        'result': {'type': 'number', 'value': 42},
      };
      expect(await c.evaluateJavaScript('6 * 7'), 42);
      final params = native.callsTo('cdp').last['params'] as Map;
      expect(params['returnByValue'], isTrue);
      expect(params['awaitPromise'], isTrue);

      native.overrides['cdp'] = (a) => {
        'result': {'type': 'object'},
        'exceptionDetails': {
          'text': 'Uncaught',
          'exception': {'description': 'ReferenceError: nope is not defined'},
        },
      };
      expect(
        () => c.evaluateJavaScript('nope'),
        throwsA(
          isA<JavaScriptException>().having(
            (e) => e.message,
            'message',
            contains('ReferenceError'),
          ),
        ),
      );
    });

    test('JavaScript channels use bindings and enforce origins', () async {
      final c = await createdController();
      final received = <JavaScriptMessage>[];
      native.overrides['cdp'] = (a) =>
          a['method'] == 'Page.addScriptToEvaluateOnNewDocument'
          ? {'identifier': 's1'}
          : {};
      await c.addJavaScriptChannel(
        JavaScriptChannel(
          name: 'Bridge',
          allowedOrigins: {'https://example.com'},
          onMessageReceived: received.add,
        ),
      );
      final methods = [for (final a in native.callsTo('cdp')) a['method']];
      expect(
        methods,
        containsAll([
          'Runtime.addBinding',
          'Page.addScriptToEvaluateOnNewDocument',
        ]),
      );
      expect(
        native.callsTo('cdpSubscribe').last['events'],
        contains('Runtime.bindingCalled'),
      );

      emit(c, {
        'type': 'cdpEvent',
        'method': 'Runtime.bindingCalled',
        'params': {
          'name': '__bcef_channel_Bridge',
          'payload': jsonEncode({'o': 'https://example.com', 'm': 'hello'}),
        },
      });
      emit(c, {
        'type': 'cdpEvent',
        'method': 'Runtime.bindingCalled',
        'params': {
          'name': '__bcef_channel_Bridge',
          'payload': jsonEncode({'o': 'https://evil.test', 'm': 'nope'}),
        },
      });
      expect(received.map((m) => m.message), ['hello']);
      expect(received.single.origin, 'https://example.com');
    });

    test(
      'JS dialogs default to safe answers and use the handler when set',
      () async {
        final c = await createdController();
        emit(c, {
          'type': 'jsDialog',
          'dialogId': 7,
          'kind': 'confirm',
          'message': 'Sure?',
        });
        await pumpEventQueue();
        expect(
          native.callsTo('jsDialogReply').last,
          containsPair('accept', false),
        );

        c.onJavaScriptDialog = (r) =>
            JsDialogResponse.accept('typed ${r.message}');
        emit(c, {
          'type': 'jsDialog',
          'dialogId': 8,
          'kind': 'prompt',
          'message': 'Name',
        });
        await pumpEventQueue();
        final reply = native.callsTo('jsDialogReply').last;
        expect(reply['dialogId'], 8);
        expect(reply['accept'], isTrue);
        expect(reply['text'], 'typed Name');
      },
    );

    test('permissions are denied without a handler', () async {
      final c = await createdController();
      emit(c, {
        'type': 'permissionPrompt',
        'promptId': 3,
        'origin': 'https://x',
        'permissions': ChromiumPermission.geolocation,
      });
      await pumpEventQueue();
      expect(native.callsTo('permissionReply').last['result'], 'deny');
      expect(
        ChromiumPermission.describe(
          ChromiumPermission.geolocation | ChromiumPermission.notifications,
        ),
        ['Location', 'Notifications'],
      );
    });

    test('downloads are tracked from start to completion', () async {
      final c = await createdController();
      final updates = <DownloadItem>[];
      c.onDownload.listen(updates.add);
      emit(c, {
        'type': 'downloadStarted',
        'downloadId': 5,
        'url': 'https://x/f.zip',
        'suggestedName': 'f.zip',
        'totalBytes': 100,
        'path': '/tmp/f.zip',
      });
      emit(c, {
        'type': 'downloadUpdated',
        'downloadId': 5,
        'receivedBytes': 100,
        'totalBytes': 100,
        'percent': 100,
        'isComplete': true,
        'fullPath': '/tmp/f.zip',
      });
      await pumpEventQueue();
      expect(updates.last.state, DownloadState.complete);
      expect(updates.last.path, '/tmp/f.zip');
      expect(c.downloads.single.isDone, isTrue);
    });

    test('new windows open in the same tab by default', () async {
      final c = await createdController();
      emit(c, {
        'type': 'newWindow',
        'url': 'https://example.com/popup',
        'disposition': 'popup',
        'userGesture': true,
      });
      await pumpEventQueue();
      expect(
        native.callsTo('loadUrl').last['url'],
        'https://example.com/popup',
      );
    });
  });

  group('spaces', () {
    test('tabs, ownership, moving and status', () async {
      final manager = SpaceManager();
      final profile = await BrowserProfile.open('spaces');
      final work = await manager.createSpace(
        name: 'Work',
        profile: profile,
        initialUrl: 'https://a.test',
      );
      final other = await manager.createSpace(
        name: 'Other',
        profile: profile,
        activate: false,
      );
      expect(manager.activeSpace, work);
      expect(work.tabs.single.url, 'https://a.test');
      expect(native.callsTo('createBrowser'), isEmpty, reason: 'tabs are lazy');

      final agentTab = work.newTab(
        url: 'https://b.test',
        owner: TabOwner.agent,
        label: 'p1',
      );
      expect(agentTab.controller.isMuted, isTrue);
      expect(work.tabByLabel('p1'), agentTab);

      await expectLater(
        work.closeTab(work.tabs.first, byAgent: true),
        throwsStateError,
      );

      final moved = await work.moveTab(agentTab, other);
      expect(
        identical(moved, agentTab),
        isTrue,
        reason: 'same profile moves the live tab',
      );
      expect(other.tabs, [agentTab]);
      expect(agentTab.space, other);

      other.setPinned(true);
      expect(manager.spaces.first, other);
    });

    test('hand-off blocks agent commands until control returns', () async {
      final manager = SpaceManager();
      final space = await manager.createSpace(
        name: 'agent',
        createdBy: TabOwner.agent,
      );
      expect(space.control, SpaceControl.agent);
      expect(space.status, SpaceStatus.running);

      var returned = false;
      space.handOff('Please log in').then((_) => returned = true);
      expect(space.status, SpaceStatus.needsAttention);
      expect(space.attentionReason, 'Please log in');
      var agentResumed = false;
      space.whenAgentHasControl().then((_) => agentResumed = true);
      await pumpEventQueue();
      expect(agentResumed, isFalse);

      space.returnToAgent();
      await pumpEventQueue();
      expect(returned, isTrue);
      expect(agentResumed, isTrue);
      expect(space.status, SpaceStatus.running);
      expect(space.userInvolved, isTrue);
    });

    test('save and restore', () async {
      final dir = await Directory.systemTemp.createTemp('bcef');
      final file = File('${dir.path}/spaces.json');
      final manager = SpaceManager();
      final profile = await BrowserProfile.open('persist');
      final space = await manager.createSpace(
        name: 'Research',
        profile: profile,
        initialUrl: 'https://a.test',
      );
      space.newTab(url: 'https://b.test', label: 'docs');
      space.setPinned(true);
      await manager.saveTo(file);

      final restored = SpaceManager();
      await restored.restoreFrom(file);
      final r = restored.spaces.single;
      expect(r.name, 'Research');
      expect(r.pinned, isTrue);
      expect(r.tabs.map((t) => t.url), ['https://a.test', 'https://b.test']);
      expect(r.tabByLabel('docs'), isNotNull);
      await dir.delete(recursive: true);
    });
  });

  group('agent', () {
    test(
      'task spaces are reused by name and finish releases kept pages',
      () async {
        final manager = SpaceManager();
        final agent = AgentBrowser(manager);
        final task = await agent.taskSpace('research');
        final again = await agent.taskSpace('research');
        expect(identical(task, again), isTrue);
        expect(task.space.createdBy, TabOwner.agent);

        final p1 = await task.page('p1');
        final p2 = await task.newPage();
        expect(p1.label, 'p1');
        expect(p2.label, isNot('p1'));
        expect(
          native.callsTo('createBrowser'),
          hasLength(2),
          reason: 'agent pages are created eagerly',
        );

        await task.finish(keep: ['p1']);
        expect(task.space.status, SpaceStatus.done);
        expect(task.space.tabs.single.label, 'p1');
        expect(task.space.tabs.single.owner, TabOwner.user);
      },
    );

    test('resuming a restored agent space gives the agent control', () async {
      final manager = SpaceManager();
      final dir = await Directory.systemTemp.createTemp('bcef');
      final file = File('${dir.path}/s.json');
      await manager.createSpace(name: 'bot', createdBy: TabOwner.agent);
      await manager.saveTo(file);
      final restored = SpaceManager();
      await restored.restoreFrom(file);
      expect(restored.spaces.single.control, SpaceControl.user);
      final task = await AgentBrowser(restored).taskSpace('bot');
      expect(task.space.control, SpaceControl.agent);

      // A space the user took over stays with the user.
      task.space.takeOver();
      final again = await AgentBrowser(restored).taskSpace('bot');
      expect(again.space.control, SpaceControl.user);
      await dir.delete(recursive: true);
    });

    test('raw CDP cookie reads are blocked for agents', () async {
      final agent = AgentBrowser(SpaceManager());
      final task = await agent.taskSpace('guard');
      final page = await task.page('p1');
      await expectLater(
        page.cdp('Network.getAllCookies'),
        throwsA(
          isA<AgentException>().having(
            (e) => e.code,
            'code',
            AgentErrorCode.forbidden,
          ),
        ),
      );
      await page.cdp('Page.reload');
      expect(native.callsTo('cdp').last['method'], 'Page.reload');
    });

    test('only agent-created profiles can be deleted by agents', () async {
      final agent = AgentBrowser(SpaceManager());
      await BrowserProfile.open('human');
      await expectLater(
        agent.deleteProfile('human'),
        throwsA(
          isA<AgentException>().having(
            (e) => e.code,
            'code',
            AgentErrorCode.forbidden,
          ),
        ),
      );
      final mine = await agent.createProfile('bot');
      await agent.deleteProfile(mine.id);
      expect(native.callsTo('deleteProfile').single['profileId'], mine.id);
    });

    test('snapshot parsing and lookup', () {
      final snap = PageSnapshot.fromJson({
        'url': 'https://example.com',
        'title': 'Example',
        'text': 'page "Example" https://example.com\n@1 link "More information" -> https://iana.org',
        'nodes': [
          {
            'ref': 1,
            'role': 'link',
            'name': 'More information',
            'href': 'https://iana.org',
          },
        ],
      });
      expect(snap.find('more info')!.ref, '@1');
      expect(snap.find('more', role: 'button'), isNull);
    });
  });
}
