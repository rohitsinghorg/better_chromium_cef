import 'dart:ui';

import 'package:better_chromium_cef/src/agent/ax_snapshot.dart';
import 'package:flutter_test/flutter_test.dart';

/// Builds CDP AXNode maps tersely.
class _Tree {
  final List<Map<String, dynamic>> nodes = [];
  int _id = 0;

  String add(
    String role, {
    String? parent,
    String? name,
    int? backend,
    Object? value,
    Map<String, Object?> props = const {},
    bool ignored = false,
    String? hiddenReason,
  }) {
    final id = '${++_id}';
    nodes.add({
      'nodeId': id,
      'parentId': ?parent,
      'role': {'type': 'role', 'value': role},
      if (name != null) 'name': {'type': 'computedString', 'value': name},
      if (value != null) 'value': {'type': 'string', 'value': value},
      'backendDOMNodeId': ?backend,
      'ignored': ignored,
      if (hiddenReason != null)
        'ignoredReasons': [
          {
            'name': hiddenReason,
            'value': {'type': 'boolean', 'value': true},
          },
        ],
      'properties': [
        for (final e in props.entries)
          {
            'name': e.key,
            'value': {'type': 'boolean', 'value': e.value},
          },
      ],
      'childIds': <String>[],
    });
    if (parent != null) {
      (nodes.firstWhere((n) => n['nodeId'] == parent)['childIds'] as List).add(
        id,
      );
    }
    return id;
  }
}

AxDomInfo _at(
  double x,
  double y, {
  double w = 100,
  double h = 20,
  String tag = 'DIV',
  Map<String, String> attrs = const {},
  bool pointer = false,
}) => AxDomInfo(
  rect: Rect.fromLTWH(x, y, w, h),
  nodeName: tag,
  attributes: attrs,
  pointer: pointer,
);

const _viewport = Size(800, 600);

void main() {
  group('buildAxOutline', () {
    late _Tree t;
    late Map<int, AxDomInfo> dom;

    setUp(() {
      t = _Tree();
      dom = {};
      final root = t.add('RootWebArea', name: 'Shop', backend: 1);
      dom[1] = _at(0, 0, w: 800, h: 2000);
      final nav = t.add('navigation', parent: root, name: 'Main', backend: 2);
      dom[2] = _at(0, 0, w: 800, h: 40);
      final list = t.add('list', parent: nav, backend: 3);
      final item = t.add('listitem', parent: list, backend: 4);
      t.add('link', parent: item, name: 'Home', backend: 5);
      dom[5] = _at(10, 10, tag: 'A', attrs: {'href': '/home'});
      t.add(
        'heading',
        parent: root,
        name: 'Welcome',
        backend: 6,
        props: {'level': 1},
      );
      dom[6] = _at(0, 50, w: 800, h: 30);
      final p = t.add('paragraph', parent: root, backend: 7);
      dom[7] = _at(0, 90, w: 800, h: 20);
      t.add('StaticText', parent: p, name: 'Hello');
      t.add('StaticText', parent: p, name: 'there.');
      t.add('textbox', parent: root, name: 'Email', backend: 8, value: 'a@b.c');
      dom[8] = _at(0, 120, tag: 'INPUT');
      t.add(
        'textbox',
        parent: root,
        name: 'Password',
        backend: 9,
        value: '•••',
      );
      dom[9] = _at(0, 150, tag: 'INPUT', attrs: {'type': 'password'});
      t.add(
        'button',
        parent: root,
        name: 'Pay',
        backend: 10,
        props: {'disabled': true},
      );
      dom[10] = _at(0, 180);
      t.add(
        'checkbox',
        parent: root,
        name: 'Remember me',
        backend: 11,
        props: {'checked': 'true'},
      );
      dom[11] = _at(0, 210);
      final select = t.add(
        'combobox',
        parent: root,
        name: 'Size',
        backend: 12,
        value: 'M',
      );
      dom[12] = _at(0, 240, tag: 'SELECT');
      final popup = t.add('MenuListPopup', parent: select, ignored: true);
      t.add('MenuListOption', parent: popup, name: 'S', backend: 13);
      t.add('MenuListOption', parent: popup, name: 'M', backend: 14);
      // aria-hidden decoy
      final hidden = t.add(
        'generic',
        parent: root,
        backend: 15,
        ignored: true,
        hiddenReason: 'ariaHiddenElement',
      );
      t.add('button', parent: hidden, name: 'Decoy', backend: 16);
      dom[16] = _at(0, 270);
      // A clickable card: pointer cursor, no role.
      final card = t.add('generic', parent: root, backend: 17);
      dom[17] = _at(0, 300, w: 300, h: 80, pointer: true);
      final cardText = t.add('StaticText', parent: card, name: 'Blue shirt');
      dom[18] = _at(0, 300, pointer: true);
      t.nodes.last['backendDOMNodeId'] = 18;
      expect(cardText, isNotEmpty);
      // Visually hidden "sr-only" link.
      t.add('link', parent: root, name: 'Skip', backend: 19);
      dom[19] = _at(0, 0, w: 1, h: 1, tag: 'A');
      // Below the fold.
      t.add('link', parent: root, name: 'Footer link', backend: 20);
      dom[20] = _at(0, 1500, tag: 'A');
      // Closed shadow root button (AX sees through it).
      final host = t.add('generic', parent: root, backend: 21);
      t.add('button', parent: host, name: 'Shadow', backend: 22);
      dom[22] = _at(0, 400);
      // Disclosure triangle shows as button.
      t.add('DisclosureTriangle', parent: root, name: 'More', backend: 23);
      dom[23] = _at(0, 430);
    });

    AxOutline build({bool fullPage = false}) => buildAxOutline(
      root: AxFrameData(sessionId: null, nodes: t.nodes, dom: dom),
      url: 'https://shop.test/',
      title: 'Shop',
      viewport: _viewport,
      fullPage: fullPage,
    );

    test('prints roles, names, states and structure', () {
      final o = build();
      final text = o.text;
      expect(text, startsWith('page "Shop" https://shop.test/'));
      expect(
        text,
        contains('navigation "Main"\n  list\n    @1 link "Home" -> /home'),
      );
      expect(text, contains('heading(1) "Welcome"'));
      expect(text, contains('text "Hello there."'));
      expect(text, contains('@2 textbox "Email" value="a@b.c"'));
      expect(text, contains('@3 textbox "Password" [password]'));
      expect(text, isNot(contains('•')));
      expect(text, contains('@4 button "Pay" [disabled]'));
      expect(text, contains('@5 checkbox "Remember me" [checked]'));
      expect(text, contains('@6 combobox "Size" value="M" options=[S | M]'));
      expect(text, isNot(contains('Decoy')));
      expect(text, contains('@7 clickable "Blue shirt"'));
      expect(
        RegExp('Blue shirt').allMatches(text).length,
        1,
        reason: 'card text is not repeated',
      );
      expect(text, isNot(contains('Skip')));
      expect(text, contains('@8 button "Shadow"'));
      expect(text, contains('@9 button "More"'));
      expect(text, isNot(contains('Footer link')));
      expect(text, contains('(1 more interactive elements below the viewport'));
    });

    test('refs keep the backend node and session', () {
      final o = build();
      expect(o.refs[1]!.backendNodeId, 5);
      expect(o.refs[1]!.sessionId, isNull);
      expect(o.refs[7]!.role, 'clickable');
      expect(o.nodes.first['href'], '/home');
      expect(o.nodes[3]['disabled'], true);
      expect(o.nextRef, o.refs.length + 1);
    });

    test('full page includes content below the fold', () {
      final o = build(fullPage: true);
      expect(o.text, contains('link "Footer link"'));
      expect(o.text, isNot(contains('more interactive elements')));
    });
  });

  group('frames', () {
    AxFrameData page({required AxFrameData child, Rect? childClip}) {
      final t = _Tree();
      final root = t.add('RootWebArea', backend: 1);
      t.add('button', parent: root, name: 'Top', backend: 2);
      final frame = t.add('Iframe', parent: root, backend: 3);
      return AxFrameData(
        sessionId: null,
        nodes: t.nodes,
        dom: {
          1: _at(0, 0, w: 800, h: 600),
          2: _at(0, 0),
          3: _at(0, 100, w: 400, h: 300, attrs: {'src': 'https://pay.test/'}),
        },
        children: {frame: child},
      );
    }

    AxFrameData payFrame(Rect buttonRect) {
      final t = _Tree();
      final root = t.add('RootWebArea', backend: 1);
      t.add(
        'textbox',
        parent: root,
        name: 'Card number',
        backend: 7,
        value: '',
      );
      t.add('button', parent: root, name: 'Pay now', backend: 8);
      return AxFrameData(
        sessionId: 'S1',
        nodes: t.nodes,
        dom: {
          1: _at(0, 0, w: 400, h: 300),
          7: _at(10, 10),
          8: AxDomInfo(rect: buttonRect),
        },
        offset: const Offset(0, 100),
        clip: const Rect.fromLTWH(0, 100, 400, 300),
        hops: const [AxFrameHop(null, 3)],
      );
    }

    test('cross-origin iframe content is spliced in with its session', () {
      final o = buildAxOutline(
        root: page(child: payFrame(const Rect.fromLTWH(10, 50, 80, 20))),
        url: 'https://shop.test/',
        title: 'Shop',
        viewport: _viewport,
      );
      expect(
        o.text,
        contains(
          '@1 button "Top"\niframe https://pay.test/\n'
          '  @2 textbox "Card number" value=""\n  @3 button "Pay now"',
        ),
      );
      expect(o.refs[3]!.sessionId, 'S1');
      expect(o.refs[3]!.backendNodeId, 8);
      expect(o.refs[3]!.hops.single.ownerBackendNodeId, 3);
      // Node position is in top-level coordinates.
      expect(o.nodes[2]['y'], 160);
    });

    test('iframe content scrolled out of the iframe is not in view', () {
      final o = buildAxOutline(
        root: page(child: payFrame(const Rect.fromLTWH(10, 900, 80, 20))),
        url: 'https://shop.test/',
        title: 'Shop',
        viewport: _viewport,
      );
      expect(o.text, isNot(contains('Pay now')));
    });

    test('an iframe without a reachable document says so', () {
      final t = _Tree();
      final root = t.add('RootWebArea', backend: 1);
      t.add('Iframe', parent: root, backend: 3);
      final o = buildAxOutline(
        root: AxFrameData(
          sessionId: null,
          nodes: t.nodes,
          dom: {
            3: _at(0, 0, attrs: {'src': 'https://x.test/'}),
          },
        ),
        url: 'u',
        title: 't',
        viewport: _viewport,
      );
      expect(o.text, contains('iframe (not loaded) https://x.test/'));
    });
  });

  group('findAxNodes', () {
    late AxFrameData root;

    setUp(() {
      final t = _Tree();
      final r = t.add('RootWebArea', backend: 1);
      t.add('button', parent: r, name: 'Sign in with Google', backend: 2);
      t.add('button', parent: r, name: 'Sign in', backend: 3);
      t.add('link', parent: r, name: 'Sign in help', backend: 4);
      final hidden = t.add(
        'generic',
        parent: r,
        backend: 5,
        ignored: true,
        hiddenReason: 'ariaHiddenSubtree',
      );
      t.add('button', parent: hidden, name: 'Sign in', backend: 6);
      final frame = t.add('Iframe', parent: r, backend: 7);
      final c = _Tree();
      final cr = c.add('RootWebArea', backend: 1);
      c.add('DisclosureTriangle', parent: cr, name: 'Details', backend: 9);
      root = AxFrameData(
        sessionId: null,
        nodes: t.nodes,
        children: {
          frame: AxFrameData(
            sessionId: 'S2',
            nodes: c.nodes,
            hops: const [AxFrameHop(null, 7)],
          ),
        },
      );
    });

    test('exact name wins over partial matches', () {
      final m = findAxNodes(root, role: 'button', name: 'sign  IN');
      expect([for (final x in m) x.node['backendDOMNodeId']], [3]);
    });

    test('partial match when nothing is exact', () {
      final m = findAxNodes(root, role: 'button', name: 'google');
      expect(m.single.node['backendDOMNodeId'], 2);
      expect(findAxNodes(root, name: 'google', exact: true), isEmpty);
    });

    test('name only searches interactive roles', () {
      final m = findAxNodes(root, name: 'sign in help');
      expect(m.single.node['backendDOMNodeId'], 4);
    });

    test('searches iframes and maps internal role names', () {
      final m = findAxNodes(root, role: 'button', name: 'Details');
      expect(m.single.frame.sessionId, 'S2');
      expect(m.single.node['backendDOMNodeId'], 9);
    });
  });

  group('parseDomSnapshot', () {
    // strings: 0 HTML, 1 A, 2 href, 3 /x, 4 pointer, 5 auto, 6 #text
    final snapshot = <String, dynamic>{
      'strings': ['HTML', 'A', 'href', '/x', 'pointer', 'auto', '#text'],
      'documents': [
        {
          'scrollOffsetX': 0,
          'scrollOffsetY': 100,
          'nodes': {
            'backendNodeId': [10, 11, 12],
            'nodeName': [0, 1, 6],
            'attributes': [
              <int>[],
              [2, 3],
              <int>[],
            ],
          },
          'layout': {
            'nodeIndex': [0, 1, 2, 2],
            'bounds': [
              [0, 0, 800, 3000],
              [10, 500, 50, 20],
              [10, 500, 30, 10],
              [10, 510, 40, 10],
            ],
            'styles': [
              [5],
              [4],
              [4],
              [4],
            ],
          },
        },
      ],
    };

    test('reads tags, attributes, cursor and scroll-adjusted rects', () {
      final dom = parseDomSnapshot(snapshot);
      expect(dom[11]!.nodeName, 'A');
      expect(dom[11]!.attributes, {'href': '/x'});
      expect(dom[11]!.pointer, isTrue);
      expect(dom[10]!.pointer, isFalse);
      expect(dom[11]!.rect, const Rect.fromLTWH(10, 400, 50, 20));
      // Text with two line boxes covers both.
      expect(dom[12]!.rect, const Rect.fromLTRB(10, 400, 50, 420));
    });

    test('calibration deltas replace the scroll offset', () {
      final anchors = domSnapshotAnchors(snapshot);
      expect(anchors[0]!.$1, 10);
      final dom = parseDomSnapshot(
        snapshot,
        documentDeltas: {0: const Offset(0, -90)},
      );
      expect(dom[11]!.rect!.top, 410);
    });
  });
}
