/// Page outline built from Chromium's accessibility tree (CDP
/// `Accessibility.getFullAXTree`), including cross-origin iframes.
///
/// Roles and names come from the browser itself, so implicit ARIA roles,
/// computed accessible names, `aria-hidden` and closed shadow roots are all
/// handled. Element positions come from one `DOMSnapshot.captureSnapshot`
/// per renderer session; each ref keeps the element's `backendNodeId` and
/// the chain of cross-origin iframes leading to it, so actions can find it
/// again through CDP instead of page JavaScript.
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show Offset, Rect, Size;

/// Sends a CDP command, to the tab ([sessionId] null) or a child session.
typedef CdpSend = Future<Map<String, dynamic>> Function(
  String method,
  Map<String, Object?> params,
  String? sessionId,
);

/// Roles that get an `@ref`.
const Set<String> axInteractiveRoles = {
  'link',
  'button',
  'checkbox',
  'radio',
  'slider',
  'spinbutton',
  'searchbox',
  'textbox',
  'combobox',
  'listbox',
  'option',
  'menuitem',
  'menuitemcheckbox',
  'menuitemradio',
  'tab',
  'switch',
  'treeitem',
  // Chromium-internal role names.
  'DisclosureTriangle',
  'PopUpButton',
  'ToggleButton',
};

/// Chromium-internal role names shown under their ARIA equivalent.
const Map<String, String> _roleAliases = {
  'DisclosureTriangle': 'button',
  'PopUpButton': 'combobox',
  'ToggleButton': 'button',
  'image': 'img',
};

/// Interactive roles whose children are walked too (their options/items).
const Set<String> _walkInto = {'listbox', 'treeitem', 'menuitem'};

/// Containers printed as a header line with their contents indented.
const Set<String> _sectionRoles = {
  'navigation',
  'main',
  'banner',
  'contentinfo',
  'complementary',
  'search',
  'form',
  'region',
  'dialog',
  'alertdialog',
  'list',
  'table',
  'grid',
  'treegrid',
  'menu',
  'menubar',
  'tablist',
  'tabpanel',
  'alert',
  'status',
};

/// Sections that are only worth a line when they have a name.
const Set<String> _namedOnlySections = {'form', 'region', 'status'};

/// Roles that can turn into a `clickable` (pointer cursor, no ARIA role).
const Set<String> _plainRoles = {
  'generic',
  'none',
  'presentation',
  'paragraph',
  'listitem',
  'cell',
  'gridcell',
  'row',
  'group',
  'article',
  'figure',
  'image',
  'img',
  'LabelText',
  'Section',
  'Canvas',
  'SvgRoot',
};

const Set<String> _textRoles = {'StaticText', 'LineBreak'};

const Set<String> _hiddenReasons = {
  'notRendered',
  'notVisible',
  'ariaHiddenElement',
  'ariaHiddenSubtree',
  'inertElement',
  'inertSubtree',
};

String _clean(String? s, [int max = 160]) {
  final t = (s ?? '').replaceAll(RegExp(r'\s+'), ' ').trim();
  return t.length > max ? '${t.substring(0, max - 1)}…' : t;
}

/// A cross-origin iframe on the way to a frame: its `<iframe>` element
/// ([ownerBackendNodeId]) lives in [parentSessionId].
class AxFrameHop {
  const AxFrameHop(this.parentSessionId, this.ownerBackendNodeId);
  final String? parentSessionId;
  final int ownerBackendNodeId;
}

/// Where an `@ref` from an accessibility snapshot points.
class AxRef {
  const AxRef({
    required this.sessionId,
    required this.backendNodeId,
    required this.role,
    required this.name,
    this.hops = const [],
  });

  /// CDP session of the element's frame (null: the tab itself).
  final String? sessionId;
  final int backendNodeId;
  final String role;
  final String name;

  /// Cross-origin iframes from the top page down to the element's frame.
  final List<AxFrameHop> hops;
}

/// Layout and attributes of one DOM node, from `DOMSnapshot`.
class AxDomInfo {
  const AxDomInfo({
    this.rect,
    this.nodeName = '',
    this.attributes = const {},
    this.pointer = false,
  });

  /// Border box in the session's viewport coordinates.
  final Rect? rect;
  final String nodeName;
  final Map<String, String> attributes;

  /// Computed `cursor: pointer`.
  final bool pointer;
}

/// One frame's accessibility tree and the information needed to place it.
class AxFrameData {
  AxFrameData({
    required this.sessionId,
    required this.nodes,
    this.dom = const {},
    this.offset = Offset.zero,
    this.clip,
    this.hops = const [],
    Map<String, AxFrameData>? children,
    this.url,
  }) : children = children ?? {};

  final String? sessionId;

  /// Raw CDP `AXNode` objects.
  final List<Map<String, dynamic>> nodes;

  /// DOM info of the frame's session, by backendNodeId.
  final Map<int, AxDomInfo> dom;

  /// Added to [AxDomInfo.rect] to get top-level viewport coordinates.
  final Offset offset;

  /// Visible area of this frame in top-level coordinates (cross-origin
  /// iframes only; null means not clipped).
  final Rect? clip;
  final List<AxFrameHop> hops;

  /// Child frames, by the AX `nodeId` of their `Iframe` node in [nodes].
  final Map<String, AxFrameData> children;
  final String? url;
}

/// Result of [buildAxOutline].
class AxOutline {
  const AxOutline({
    required this.text,
    required this.nodes,
    required this.refs,
    required this.nextRef,
  });

  /// The outline, in the same format as the JavaScript snapshot.
  final String text;

  /// One JSON-like map per ref (`ref`, `role`, `name`, `value`, ...).
  final List<Map<String, Object?>> nodes;
  final Map<int, AxRef> refs;
  final int nextRef;
}

// --- AXNode accessors -----------------------------------------------------------

String axRole(Map<String, dynamic> n) =>
    ((n['role'] as Map?)?['value'] as String?) ?? '';

String axName(Map<String, dynamic> n) =>
    _clean((n['name'] as Map?)?['value']?.toString());

Object? axProperty(Map<String, dynamic> n, String name) {
  for (final p in n['properties'] as List? ?? const []) {
    if (p is Map && p['name'] == name) return (p['value'] as Map?)?['value'];
  }
  return null;
}

bool _isTrue(Object? v) => v == true || v == 'true';

bool axHidden(Map<String, dynamic> n) {
  if (n['ignored'] != true) return false;
  for (final r in n['ignoredReasons'] as List? ?? const []) {
    if (r is Map && _hiddenReasons.contains(r['name'])) {
      final v = (r['value'] as Map?)?['value'];
      if (v == null || v == true || v == 'true') return true;
    }
  }
  return false;
}

/// Role as shown to the agent (`DisclosureTriangle` → `button`, ...).
String axDisplayRole(String role) => _roleAliases[role] ?? role;

// --- DOMSnapshot ------------------------------------------------------------------

/// Parses `DOMSnapshot.captureSnapshot` (requested with
/// `computedStyles: ['cursor']`) into per-node info.
///
/// [documentDeltas] maps a document index to the amount added to its layout
/// bounds to get viewport coordinates. Without it the document's scroll
/// offset is subtracted, which is right for the top document.
Map<int, AxDomInfo> parseDomSnapshot(
  Map<String, dynamic> snapshot, {
  Map<int, Offset> documentDeltas = const {},
}) {
  final strings = [
    for (final s in snapshot['strings'] as List? ?? const []) '$s',
  ];
  String str(Object? i) =>
      i is num && i >= 0 && i < strings.length ? strings[i.toInt()] : '';
  final out = <int, AxDomInfo>{};
  final documents = snapshot['documents'] as List? ?? const [];
  for (var d = 0; d < documents.length; d++) {
    final doc = documents[d] as Map<String, dynamic>;
    final nodes = doc['nodes'] as Map<String, dynamic>? ?? const {};
    final backendIds = nodes['backendNodeId'] as List? ?? const [];
    final names = nodes['nodeName'] as List? ?? const [];
    final attrs = nodes['attributes'] as List? ?? const [];
    final delta =
        documentDeltas[d] ??
        Offset(
          -((doc['scrollOffsetX'] as num?)?.toDouble() ?? 0),
          -((doc['scrollOffsetY'] as num?)?.toDouble() ?? 0),
        );

    final rects = <int, Rect>{};
    final pointer = <int>{};
    final layout = doc['layout'] as Map<String, dynamic>? ?? const {};
    final nodeIndex = layout['nodeIndex'] as List? ?? const [];
    final bounds = layout['bounds'] as List? ?? const [];
    final styles = layout['styles'] as List? ?? const [];
    for (var i = 0; i < nodeIndex.length; i++) {
      final idx = (nodeIndex[i] as num).toInt();
      if (i < bounds.length) {
        final b = bounds[i] as List;
        if (b.length >= 4) {
          final r = Rect.fromLTWH(
            (b[0] as num).toDouble(),
            (b[1] as num).toDouble(),
            (b[2] as num).toDouble(),
            (b[3] as num).toDouble(),
          ).shift(delta);
          // A node can have several layout boxes (inline continuations).
          rects[idx] = rects[idx]?.expandToInclude(r) ?? r;
        }
      }
      if (i < styles.length) {
        final s = styles[i] as List;
        if (s.isNotEmpty && str(s.first) == 'pointer') pointer.add(idx);
      }
    }

    for (var i = 0; i < backendIds.length; i++) {
      final id = (backendIds[i] as num).toInt();
      final a = <String, String>{};
      if (i < attrs.length) {
        final list = attrs[i] as List? ?? const [];
        for (var k = 0; k + 1 < list.length; k += 2) {
          a[str(list[k]).toLowerCase()] = str(list[k + 1]);
        }
      }
      out[id] = AxDomInfo(
        rect: rects[i],
        nodeName: i < names.length ? str(names[i]) : '',
        attributes: a,
        pointer: pointer.contains(i),
      );
    }
  }
  return out;
}

/// For each document of a DOMSnapshot, the backendNodeId of its `<html>`
/// element and that element's layout origin, used to calibrate
/// [parseDomSnapshot] against `DOM.getContentQuads`.
Map<int, (int, Offset)> domSnapshotAnchors(Map<String, dynamic> snapshot) {
  final strings = [
    for (final s in snapshot['strings'] as List? ?? const []) '$s',
  ];
  final out = <int, (int, Offset)>{};
  final documents = snapshot['documents'] as List? ?? const [];
  for (var d = 0; d < documents.length; d++) {
    final doc = documents[d] as Map<String, dynamic>;
    final nodes = doc['nodes'] as Map<String, dynamic>? ?? const {};
    final backendIds = nodes['backendNodeId'] as List? ?? const [];
    final names = nodes['nodeName'] as List? ?? const [];
    final layout = doc['layout'] as Map<String, dynamic>? ?? const {};
    final nodeIndex = layout['nodeIndex'] as List? ?? const [];
    final bounds = layout['bounds'] as List? ?? const [];
    for (var i = 0; i < nodeIndex.length && i < bounds.length; i++) {
      final idx = (nodeIndex[i] as num).toInt();
      if (idx >= names.length || idx >= backendIds.length) continue;
      final nameIdx = (names[idx] as num).toInt();
      if (nameIdx < 0 || nameIdx >= strings.length) continue;
      if (strings[nameIdx] != 'HTML') continue;
      final b = bounds[i] as List;
      out[d] = (
        (backendIds[idx] as num).toInt(),
        Offset((b[0] as num).toDouble(), (b[1] as num).toDouble()),
      );
      break;
    }
  }
  return out;
}

// --- Outline ----------------------------------------------------------------------

/// Turns collected frames into the agent outline. Pure, so it can be tested
/// with recorded CDP output.
AxOutline buildAxOutline({
  required AxFrameData root,
  required String url,
  required String title,
  required Size viewport,
  bool fullPage = false,
  int maxNodes = 800,
  int firstRef = 1,
}) {
  final lines = <String>[];
  final nodes = <Map<String, Object?>>[];
  final refs = <int, AxRef>{};
  var next = firstRef;
  var hiddenBelow = 0;
  final screen = Offset.zero & viewport;
  final viewportArea = viewport.width * viewport.height;

  bool full() => nodes.length >= maxNodes;

  void walkFrame(AxFrameData frame, int depth) {
    if (frame.nodes.isEmpty) return;
    final byId = <String, Map<String, dynamic>>{
      for (final n in frame.nodes) '${n['nodeId']}': n,
    };
    final rootNode = frame.nodes.firstWhere(
      (n) => n['parentId'] == null,
      orElse: () => frame.nodes.first,
    );

    Rect? rectOf(Map<String, dynamic> n) {
      final id = n['backendDOMNodeId'];
      if (id is! num) return null;
      final r = frame.dom[id.toInt()]?.rect;
      return r?.shift(frame.offset);
    }

    AxDomInfo? domOf(Map<String, dynamic> n) {
      final id = n['backendDOMNodeId'];
      return id is num ? frame.dom[id.toInt()] : null;
    }

    bool visibleRect(Rect r) {
      var area = screen;
      if (frame.clip != null) area = area.intersect(frame.clip!);
      return r.width > 0 &&
          r.height > 0 &&
          r.overlaps(area) &&
          area.width > 0 &&
          area.height > 0;
    }

    List<Map<String, dynamic>> kids(Map<String, dynamic> n) => [
      for (final c in n['childIds'] as List? ?? const [])
        if (byId['$c'] != null) byId['$c']!,
    ];

    String descendantText(Map<String, dynamic> n, [int max = 160]) {
      final buf = StringBuffer();
      void go(Map<String, dynamic> m) {
        if (buf.length > max) return;
        if (axRole(m) == 'StaticText') buf.write('${axName(m)} ');
        for (final c in kids(m)) {
          go(c);
        }
      }

      go(n);
      return _clean(buf.toString(), max);
    }

    List<String> optionNames(Map<String, dynamic> n) {
      final out = <String>[];
      void go(Map<String, dynamic> m) {
        for (final c in kids(m)) {
          if (out.length >= 25) return;
          final r = axRole(c);
          if (r == 'MenuListOption' || r == 'option') {
            out.add(_clean(axName(c), 40));
          } else {
            go(c);
          }
        }
      }

      go(n);
      return out;
    }

    // inClickable: inside a heading or `clickable` whose line already shows
    // the text, so text, images and nested clickables are not repeated.
    late void Function(
      Map<String, dynamic> n,
      int depth, {
      required bool parentInView,
      required bool parentPointer,
      required bool inClickable,
    })
    walk;

    void walkChildren(
      Map<String, dynamic> n,
      int depth, {
      required bool inView,
      required bool pointer,
      required bool inClickable,
    }) {
      final text = StringBuffer();
      var textInView = false;
      void flush() {
        final t = _clean(text.toString(), 300);
        if (t.isNotEmpty && (fullPage || textInView)) {
          lines.add('${'  ' * depth}text "$t"');
        }
        text.clear();
        textInView = false;
      }

      for (final c in kids(n)) {
        if (full()) return;
        final role = axRole(c);
        if (_textRoles.contains(role)) {
          if (inClickable) continue;
          final name = axName(c);
          if (name.isEmpty) continue;
          final r = rectOf(c);
          textInView = textInView || (r == null ? inView : visibleRect(r));
          text.write('$name ');
          continue;
        }
        flush();
        walk(
          c,
          depth,
          parentInView: inView,
          parentPointer: pointer,
          inClickable: inClickable,
        );
      }
      flush();
    }

    walk =
        (
          Map<String, dynamic> n,
          int depth, {
          required bool parentInView,
          required bool parentPointer,
          required bool inClickable,
        }) {
          if (full() || axHidden(n)) return;
          final role = axRole(n);
          final ignored = n['ignored'] == true;
          final dom = domOf(n);
          final rect = rectOf(n);
          final inView = rect == null ? parentInView : visibleRect(rect);
          final show = fullPage || inView;
          final pointer = dom?.pointer ?? parentPointer;
          final pad = '  ' * depth;
          final backendId = (n['backendDOMNodeId'] as num?)?.toInt();

          // Frames: the child document is attached under the Iframe node.
          if (role == 'Iframe' || role == 'IframePresentational') {
            final src = _clean(dom?.attributes['src'], 80);
            final child = frame.children['${n['nodeId']}'];
            if (child != null && child.nodes.isNotEmpty) {
              if (show || fullPage) lines.add('${pad}iframe $src'.trimRight());
              walkFrame(child, depth + 1);
            } else if (kids(n).isNotEmpty) {
              if (show) lines.add('${pad}iframe $src'.trimRight());
              walkChildren(
                n,
                depth + 1,
                inView: inView,
                pointer: false,
                inClickable: false,
              );
            } else if (show) {
              lines.add('${pad}iframe (not loaded) $src'.trimRight());
            }
            return;
          }

          if (!ignored && axInteractiveRoles.contains(role)) {
            if (backendId == null) {
              walkChildren(
                n,
                depth,
                inView: inView,
                pointer: pointer,
                inClickable: inClickable,
              );
              return;
            }
            // Visually hidden (1x1 "sr-only") controls are not actionable.
            final tiny = rect != null && rect.width * rect.height <= 1;
            if (!show || tiny) {
              if (!fullPage &&
                  !tiny &&
                  rect != null &&
                  rect.top >= viewport.height) {
                hiddenBelow++;
              }
              return;
            }
            final shown = axDisplayRole(role);
            final name = axName(n);
            final ref = next++;
            refs[ref] = AxRef(
              sessionId: frame.sessionId,
              backendNodeId: backendId,
              role: shown,
              name: name,
              hops: frame.hops,
            );
            final node = <String, Object?>{
              'ref': ref,
              'role': shown,
              'name': name,
            };
            if (rect != null) {
              node['x'] = rect.center.dx;
              node['y'] = rect.center.dy;
            }
            final line = StringBuffer('$pad@$ref $shown');
            if (name.isNotEmpty) line.write(' "$name"');
            final password =
                dom?.nodeName == 'INPUT' &&
                dom?.attributes['type']?.toLowerCase() == 'password';
            if (const {
              'textbox',
              'searchbox',
              'spinbutton',
              'slider',
              'combobox',
            }.contains(shown)) {
              if (password) {
                line.write(' [password]');
              } else {
                final v = (n['value'] as Map?)?['value'];
                if (v != null || shown != 'combobox') {
                  final value = _clean(v?.toString(), 120);
                  node['value'] = value;
                  line.write(' value="$value"');
                }
              }
            }
            final checked = axProperty(n, 'checked');
            if (_isTrue(checked)) {
              node['checked'] = true;
              line.write(' [checked]');
            } else if (checked == 'mixed') {
              line.write(' [mixed]');
            }
            if (_isTrue(axProperty(n, 'pressed'))) line.write(' [pressed]');
            if (_isTrue(axProperty(n, 'selected'))) line.write(' [selected]');
            if (_isTrue(axProperty(n, 'expanded'))) line.write(' [expanded]');
            if (_isTrue(axProperty(n, 'disabled'))) {
              node['disabled'] = true;
              line.write(' [disabled]');
            }
            if (shown == 'link') {
              final href =
                  dom?.attributes['href'] ?? axProperty(n, 'url')?.toString();
              if (href != null) {
                node['href'] = href;
                line.write(' -> ${_clean(href, 120)}');
              }
            }
            if (shown == 'combobox') {
              final opts = optionNames(n);
              if (opts.isNotEmpty) line.write(' options=[${opts.join(' | ')}]');
            }
            lines.add(line.toString());
            nodes.add(node);
            if (_walkInto.contains(role)) {
              walkChildren(
                n,
                depth + 1,
                inView: inView,
                pointer: true,
                inClickable: false,
              );
            }
            return;
          }

          if (!ignored && role == 'heading') {
            if (show) {
              final level = axProperty(n, 'level');
              final name = axName(n).isNotEmpty ? axName(n) : descendantText(n);
              lines.add('${pad}heading(${level ?? '?'}) "$name"');
            }
            // Links/buttons inside a heading are still actionable; its text is
            // already in the heading line.
            walkChildren(
              n,
              depth + 1,
              inView: inView,
              pointer: pointer,
              inClickable: true,
            );
            return;
          }

          // An element with a pointer cursor that has no interactive role,
          // like a clickable <div> card.
          if (!inClickable &&
              backendId != null &&
              (dom?.pointer ?? false) &&
              !parentPointer &&
              _plainRoles.contains(role) &&
              rect != null &&
              rect.width * rect.height > 1 &&
              rect.width * rect.height < viewportArea / 2) {
            final name = axName(n).isNotEmpty ? axName(n) : descendantText(n);
            if (name.isNotEmpty) {
              if (show) {
                final ref = next++;
                refs[ref] = AxRef(
                  sessionId: frame.sessionId,
                  backendNodeId: backendId,
                  role: 'clickable',
                  name: name,
                  hops: frame.hops,
                );
                nodes.add({
                  'ref': ref,
                  'role': 'clickable',
                  'name': name,
                  'x': rect.center.dx,
                  'y': rect.center.dy,
                });
                lines.add('$pad@$ref clickable "$name"');
              } else if (!fullPage && rect.top >= viewport.height) {
                hiddenBelow++;
              }
              walkChildren(
                n,
                depth + 1,
                inView: inView,
                pointer: pointer,
                inClickable: true,
              );
              return;
            }
          }

          if (!ignored && (role == 'image' || role == 'img')) {
            final name = axName(n);
            if (show && name.isNotEmpty && !inClickable) {
              lines.add('${pad}img "$name"');
            }
            return;
          }

          if (!ignored && _sectionRoles.contains(role)) {
            final name = axName(n);
            final worthALine =
                !_namedOnlySections.contains(role) || name.isNotEmpty;
            if (worthALine && show && !inClickable) {
              final shown = role == 'alertdialog' ? 'dialog' : role;
              lines.add(name.isEmpty ? '$pad$shown' : '$pad$shown "$name"');
              walkChildren(
                n,
                depth + 1,
                inView: inView,
                pointer: pointer,
                inClickable: inClickable,
              );
              return;
            }
          }

          walkChildren(
            n,
            depth,
            inView: inView,
            pointer: pointer,
            inClickable: inClickable,
          );
        };

    walk(
      rootNode,
      depth,
      parentInView: true,
      parentPointer: false,
      inClickable: false,
    );
  }

  walkFrame(root, 0);
  if (!fullPage && hiddenBelow > 0) {
    lines.add(
      '($hiddenBelow more interactive elements below the viewport; scroll or snapshot with fullPage)',
    );
  }
  return AxOutline(
    text: 'page "${_clean(title, 120)}" $url\n${lines.join('\n')}',
    nodes: nodes,
    refs: refs,
    nextRef: next,
  );
}

/// Matches for [findAxNodes].
class AxMatch {
  const AxMatch(this.frame, this.node);
  final AxFrameData frame;
  final Map<String, dynamic> node;
}

/// Nodes with [role] (display role, case-insensitive) whose accessible name
/// equals [name] (case- and space-insensitive). When nothing matches
/// exactly and [exact] is false, names containing [name] are returned.
/// Hidden nodes are skipped; the order is document order, frames included.
List<AxMatch> findAxNodes(
  AxFrameData root, {
  String? role,
  String? name,
  bool exact = false,
}) {
  final wantRole = role?.toLowerCase();
  final wantName = name == null ? null : _clean(name).toLowerCase();
  final equal = <AxMatch>[];
  final partial = <AxMatch>[];

  void visit(AxFrameData frame) {
    // getFullAXTree lists parents before children.
    final hidden = <String>{};
    for (final n in frame.nodes) {
      final parent = '${n['parentId']}';
      if (axHidden(n) || hidden.contains(parent)) {
        hidden.add('${n['nodeId']}');
        continue;
      }
      final child = frame.children['${n['nodeId']}'];
      if (child != null) visit(child);
      if (n['ignored'] == true || n['backendDOMNodeId'] is! num) continue;
      final r = axRole(n);
      if (wantRole != null &&
          axDisplayRole(r).toLowerCase() != wantRole &&
          r.toLowerCase() != wantRole) {
        continue;
      }
      if (wantRole == null && !axInteractiveRoles.contains(r)) continue;
      if (wantName == null) {
        equal.add(AxMatch(frame, n));
        continue;
      }
      final got = axName(n).toLowerCase();
      if (got == wantName) {
        equal.add(AxMatch(frame, n));
      } else if (!exact && wantName.isNotEmpty && got.contains(wantName)) {
        partial.add(AxMatch(frame, n));
      }
    }
  }

  visit(root);
  return equal.isNotEmpty ? equal : partial;
}

// --- Collection over CDP ----------------------------------------------------------

/// Gathers the accessibility trees of a tab and all of its iframes.
class AxCollector {
  AxCollector(
    this.send, {
    this.frameSessions = const {},
    this.withLayout = true,
  });

  final CdpSend send;

  /// Cross-origin iframe sessions, by frame id.
  final Map<String, String> frameSessions;

  /// Also capture layout (positions, cursor, attributes). Not needed for
  /// lookups by role and name.
  final bool withLayout;

  final Map<String?, Future<Map<int, AxDomInfo>>> _dom = {};
  final Set<String?> _enabled = {};

  static const int _maxFrameDepth = 6;

  Future<AxFrameData> collect() => _frame(
    sessionId: null,
    frameId: null,
    offset: Offset.zero,
    clip: null,
    hops: const [],
    depth: 0,
  );

  Future<void> _enable(String? session) async {
    if (!_enabled.add(session)) return;
    try {
      await send('Accessibility.enable', const {}, session);
    } catch (_) {
      // getFullAXTree works without it, only slower.
    }
  }

  Future<Map<int, AxDomInfo>> _domFor(String? session) async {
    if (!withLayout) return const {};
    try {
      final snap = await send('DOMSnapshot.captureSnapshot', const {
        'computedStyles': ['cursor'],
      }, session);
      // Calibrate each document against the live layout: DOM.getContentQuads
      // of its <html> element is in the same coordinates as input events.
      final deltas = <int, Offset>{};
      final anchors = domSnapshotAnchors(snap);
      await Future.wait([
        for (final e in anchors.entries)
          send('DOM.getContentQuads', {
            'backendNodeId': e.value.$1,
          }, session).then((r) {
            final quads = r['quads'] as List?;
            if (quads == null || quads.isEmpty) return;
            final q = quads.first as List;
            final x = [
              for (var i = 0; i < q.length; i += 2) (q[i] as num).toDouble(),
            ];
            final y = [
              for (var i = 1; i < q.length; i += 2) (q[i] as num).toDouble(),
            ];
            deltas[e.key] =
                Offset(x.reduce(math.min), y.reduce(math.min)) - e.value.$2;
          }, onError: (_) {}),
      ]);
      return parseDomSnapshot(snap, documentDeltas: deltas);
    } catch (_) {
      return const {};
    }
  }

  Future<AxFrameData> _frame({
    required String? sessionId,
    required String? frameId,
    required Offset offset,
    required Rect? clip,
    required List<AxFrameHop> hops,
    required int depth,
  }) async {
    await _enable(sessionId);
    final domFuture = _dom[sessionId] ??= _domFor(sessionId);
    final ax = await send('Accessibility.getFullAXTree', {
      'frameId': ?frameId,
    }, sessionId);
    final nodes = [
      for (final n in ax['nodes'] as List? ?? const [])
        if (n is Map<String, dynamic>) n,
    ];
    final dom = await domFuture;
    final frame = AxFrameData(
      sessionId: sessionId,
      nodes: nodes,
      dom: dom,
      offset: offset,
      clip: clip,
      hops: hops,
    );
    if (depth >= _maxFrameDepth) return frame;

    final known = {for (final n in nodes) '${n['nodeId']}'};
    final work = <Future<void>>[];
    for (final n in nodes) {
      final role = axRole(n);
      if (role != 'Iframe' && role != 'IframePresentational') continue;
      if (axHidden(n)) continue;
      final owner = n['backendDOMNodeId'];
      if (owner is! num) continue;
      final childIds = n['childIds'] as List? ?? const [];
      if (childIds.any((c) => known.contains('$c'))) continue;
      work.add(() async {
        try {
          final d = await send('DOM.describeNode', {
            'backendNodeId': owner,
          }, sessionId);
          final childFrameId = (d['node'] as Map?)?['frameId'] as String?;
          if (childFrameId == null) return;
          final childSession = frameSessions[childFrameId];
          AxFrameData child;
          if (childSession != null) {
            final box = await send('DOM.getBoxModel', {
              'backendNodeId': owner,
            }, sessionId);
            final content = ((box['model'] as Map?)?['content'] as List?)
                ?.map((v) => (v as num).toDouble())
                .toList();
            var childOffset = offset;
            Rect? childClip = clip;
            if (content != null && content.length >= 8) {
              final xs = [content[0], content[2], content[4], content[6]];
              final ys = [content[1], content[3], content[5], content[7]];
              final local = Rect.fromLTRB(
                xs.reduce(math.min),
                ys.reduce(math.min),
                xs.reduce(math.max),
                ys.reduce(math.max),
              ).shift(offset);
              childOffset = local.topLeft;
              childClip = clip == null ? local : clip.intersect(local);
            }
            child = await _frame(
              sessionId: childSession,
              frameId: null,
              offset: childOffset,
              clip: childClip,
              hops: [...hops, AxFrameHop(sessionId, owner.toInt())],
              depth: depth + 1,
            );
          } else {
            child = await _frame(
              sessionId: sessionId,
              frameId: childFrameId,
              offset: offset,
              clip: clip,
              hops: hops,
              depth: depth + 1,
            );
          }
          frame.children['${n['nodeId']}'] = child;
        } catch (_) {
          // Not attached yet, detached or blocked: shown as not loaded.
        }
      }());
    }
    await Future.wait(work);
    return frame;
  }
}
