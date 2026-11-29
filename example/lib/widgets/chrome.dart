import 'dart:async';

import 'package:better_chromium_cef/better_chromium_cef.dart';
import 'package:flutter/services.dart';

import '../icons.dart';

import 'package:shadcn_flutter/shadcn_flutter.dart';

import '../services.dart';
import '../theme.dart';
import 'favicon.dart';

// --- Tabs ---------------------------------------------------------------------

class TabStrip extends StatelessWidget {
  const TabStrip({
    super.key,
    required this.space,
    required this.accent,
    required this.onNewTab,
    this.vertical = false,
  });

  final BrowserSpace space;
  final Color accent;
  final VoidCallback onNewTab;
  final bool vertical;

  @override
  Widget build(BuildContext context) {
    final tabs = [
      for (final t in space.tabs)
        _TabChip(
          tab: t,
          active: space.activeTab == t,
          vertical: vertical,
          accent: accent,
        ),
    ];
    final add = HoverIconButton(
      icon: const Icon(AppIcons.plus, size: 15),
      size: ButtonSize.small,
      onPressed: onNewTab,
    );
    if (vertical) {
      return ListView(
        padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
        children: [...tabs, add],
      );
    }
    return SizedBox(
      height: 40,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(6, 6, 6, 0),
        children: [...tabs, add],
      ),
    );
  }
}

class _TabChip extends StatefulWidget {
  const _TabChip({
    required this.tab,
    required this.active,
    required this.vertical,
    required this.accent,
  });
  final BrowserTab tab;
  final bool active;
  final bool vertical;
  final Color accent;

  @override
  State<_TabChip> createState() => _TabChipState();
}

class _TabChipState extends State<_TabChip> {
  bool hover = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tab = widget.tab;
    return ListenableBuilder(
      listenable: tab,
      builder: (context, _) {
        final title = tab.title.isEmpty || tab.title == 'about:blank'
            ? 'New tab'
            : tab.title;
        final active = widget.active;
        final loading = tab.controller.isLoading;
        return Padding(
          padding: const EdgeInsets.only(right: 4, bottom: 4),
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            onEnter: (_) => setState(() => hover = true),
            onExit: (_) => setState(() => hover = false),
            child: GestureDetector(
              onTap: () => tab.space.activateTab(tab),
              onTertiaryTapUp: (_) => tab.space.closeTab(tab),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 140),
                width: widget.vertical ? null : 210,
                height: 32,
                padding: const EdgeInsets.only(left: 10, right: 2),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(10),
                  color: active
                      ? scheme.card
                      : (hover
                            ? scheme.muted.withValues(alpha: 0.6)
                            : const Color(0x00000000)),
                  border: Border.all(
                    color: active
                        ? widget.accent.withValues(alpha: 0.45)
                        : const Color(0x00000000),
                  ),
                ),
                child: Row(
                  children: [
                    if (loading)
                      SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          size: 14,
                          color: widget.accent,
                        ),
                      )
                    else if (tab.owner == TabOwner.agent)
                      Icon(AppIcons.robot, size: 14, color: widget.accent)
                    else
                      Favicon(
                        faviconUrls: tab.controller.faviconUrls,
                        pageUrl: tab.url,
                        size: 14,
                      ),
                    if (tab.controller.isMuted &&
                        tab.owner != TabOwner.agent) ...[
                      const Gap(4),
                      Icon(
                        AppIcons.speakerSlash,
                        size: 12,
                        color: scheme.mutedForeground,
                      ),
                    ],
                    const Gap(8),
                    Expanded(
                      child: Text(
                        title,
                        overflow: TextOverflow.ellipsis,
                        maxLines: 1,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: active
                              ? scheme.foreground
                              : scheme.mutedForeground,
                        ),
                      ),
                    ),
                    if (hover || active)
                      HoverIconButton(
                        icon: const Icon(AppIcons.x, size: 12),
                        size: ButtonSize.xSmall,
                        onPressed: () => tab.space.closeTab(tab),
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

// --- Address bar -----------------------------------------------------------------

class _Suggestion {
  const _Suggestion(this.url, this.title, this.icon);
  final String url;
  final String title;
  final IconData? icon;
}

/// URL / search field: dynamic security chip, history + bookmark
/// suggestions, and a bookmark star that long URLs can never cover.
class AddressBar extends StatefulWidget {
  const AddressBar({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.accent,
    required this.onNavigate,
    this.data,
    this.prefs,
  });

  final ChromiumController? controller;
  final FocusNode focusNode;
  final Color accent;
  final void Function(String url) onNavigate;

  /// Default to the app's shared stores (injectable for tests).
  final BrowserData? data;
  final BrowserPreferences? prefs;

  @override
  State<AddressBar> createState() => _AddressBarState();
}

class _AddressBarState extends State<AddressBar> {
  final text = TextEditingController();
  final _link = LayerLink();
  OverlayEntry? _overlay;
  List<_Suggestion> _suggestions = const [];
  int _selected = -1;
  StreamSubscription<String>? _bookmarkSub;
  String? _syncedText;

  BrowserData get _data => widget.data ?? AppServices.instance.data;
  BrowserPreferences get _prefs => widget.prefs ?? AppServices.instance.prefs;
  BrowserProfile? get profile => widget.controller?.profile;

  @override
  void initState() {
    super.initState();
    widget.focusNode.addListener(_focusChanged);
    widget.controller?.addListener(_sync);
    _bookmarkSub = _data.bookmarks.changes.listen((_) {
      if (mounted) setState(() {});
    });
    _sync();
  }

  @override
  void didUpdateWidget(AddressBar old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller?.removeListener(_sync);
      widget.controller?.addListener(_sync);
      _sync();
    }
  }

  @override
  void dispose() {
    widget.focusNode.removeListener(_focusChanged);
    widget.controller?.removeListener(_sync);
    _bookmarkSub?.cancel();
    _hide();
    text.dispose();
    super.dispose();
  }

  void _sync() {
    if (widget.focusNode.hasFocus) return;
    final url = widget.controller?.url ?? '';
    final shown = url == 'about:blank' ? '' : url;
    if (text.text != shown) {
      _syncedText = shown;
      text.text = shown;
    }
    if (mounted) setState(() {});
  }

  void _focusChanged() {
    if (widget.focusNode.hasFocus) {
      text.selection = TextSelection(
        baseOffset: 0,
        extentOffset: text.text.length,
      );
    } else {
      Future.delayed(const Duration(milliseconds: 150), _hide);
      _sync();
    }
    if (mounted) setState(() {});
  }

  void _changed(String value) {
    // Only typing shows suggestions (programmatic URL updates also fire
    // onChanged in this TextField).
    if (!widget.focusNode.hasFocus || value == _syncedText) return;
    final p = profile;
    final items = <_Suggestion>[];
    if (value.trim().isNotEmpty) {
      items.add(_Suggestion(_prefs.resolveInput(value), value, null));
      if (p != null && p.persistent) {
        for (final b in _data.bookmarks.search(p.id, value, limit: 3)) {
          items.add(_Suggestion(b.url!, b.title, AppIcons.starFill));
        }
        for (final h in _data.history.suggest(
          profileId: p.id,
          input: value,
          limit: 6,
        )) {
          if (items.any((i) => i.url == h.url)) continue;
          items.add(
            _Suggestion(
              h.url,
              h.title.isEmpty ? h.url : h.title,
              AppIcons.clockCounterClockwise,
            ),
          );
        }
      }
    }
    _suggestions = items.take(8).toList();
    _selected = -1;
    _suggestions.isEmpty ? _hide() : _show();
  }

  void _show() {
    _overlay?.remove();
    final width = (context.findRenderObject() as RenderBox?)?.size.width ?? 560;
    _overlay = OverlayEntry(
      builder: (context) {
        final scheme = Theme.of(context).colorScheme;
        return Positioned(
          left: 0,
          top: 0,
          width: width,
          child: CompositedTransformFollower(
            link: _link,
            showWhenUnlinked: false,
            offset: const Offset(0, 42),
            child: Glass(
              padding: const EdgeInsets.all(5),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < _suggestions.length; i++)
                    GestureDetector(
                      onTap: () => _go(_suggestions[i].url),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(6),
                          color: i == _selected
                              ? scheme.foreground.withValues(alpha: 0.08)
                              : const Color(0x00000000),
                        ),
                        child: Row(
                          children: [
                            if (i == 0)
                              Icon(
                                AppIcons.magnifyingGlass,
                                size: 15,
                                color: scheme.mutedForeground,
                              )
                            else
                              Favicon(
                                pageUrl: _suggestions[i].url,
                                size: 15,
                                fallback: _suggestions[i].icon,
                              ),
                            const Gap(10),
                            Expanded(
                              child: Text(
                                _suggestions[i].title,
                                overflow: TextOverflow.ellipsis,
                              ).small,
                            ),
                            const Gap(10),
                            Flexible(
                              child: Text(
                                _suggestions[i].url,
                                overflow: TextOverflow.ellipsis,
                              ).xSmall.muted,
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
    Overlay.of(context).insert(_overlay!);
  }

  void _hide() {
    _overlay?.remove();
    _overlay = null;
  }

  void _go(String url) {
    _hide();
    widget.onNavigate(url);
    widget.focusNode.unfocus();
  }

  KeyEventResult _key(FocusNode node, KeyEvent e) {
    if (_overlay == null || e is KeyUpEvent) return KeyEventResult.ignored;
    if (e.logicalKey == LogicalKeyboardKey.arrowDown) {
      _selected = (_selected + 1) % _suggestions.length;
    } else if (e.logicalKey == LogicalKeyboardKey.arrowUp) {
      _selected = _selected <= 0 ? _suggestions.length - 1 : _selected - 1;
    } else if (e.logicalKey == LogicalKeyboardKey.escape) {
      _hide();
      return KeyEventResult.handled;
    } else {
      return KeyEventResult.ignored;
    }
    _overlay?.markNeedsBuild();
    return KeyEventResult.handled;
  }

  void _toggleBookmark() {
    final c = widget.controller;
    final p = profile;
    if (c == null || p == null || !p.persistent) return;
    final existing = _data.bookmarks.findByUrl(p.id, c.url);
    if (existing != null) {
      _data.bookmarks.delete(existing.id);
    } else {
      _data.bookmarks.add(profileId: p.id, url: c.url, title: c.title);
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final c = widget.controller;
    final p = profile;
    final canBookmark =
        c != null &&
        p != null &&
        p.persistent &&
        HistoryStore.isRecordable(c.url);
    final starred =
        canBookmark && _data.bookmarks.findByUrl(p.id, c.url) != null;
    final focused = widget.focusNode.hasFocus;
    return CompositedTransformTarget(
      link: _link,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        height: 36,
        padding: const EdgeInsets.symmetric(horizontal: 3),
        decoration: BoxDecoration(
          color: focused
              ? scheme.background
              : scheme.muted.withValues(alpha: 0.6),
          borderRadius: BorderRadius.circular(9),
          border: Border.all(color: focused ? scheme.ring : scheme.border),
        ),
        child: Row(
          children: [
            if (c != null && !focused)
              SecurityChip(controller: c)
            else
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 7),
                child: Icon(
                  AppIcons.magnifyingGlass,
                  size: 15,
                  color: scheme.mutedForeground,
                ),
              ),
            Expanded(
              child: Focus(
                onKeyEvent: _key,
                skipTraversal: true,
                child: TextField(
                  controller: text,
                  focusNode: widget.focusNode,
                  border: const Border(),
                  filled: false,
                  // The surrounding field draws the background and border.
                  decoration: const BoxDecoration(),
                  style: const TextStyle(fontSize: 13.5),
                  placeholder: Text(
                    p?.isIncognito == true
                        ? 'Search privately or enter address'
                        : 'Search or enter address',
                  ),
                  onChanged: _changed,
                  onSubmitted: (v) => _go(
                    _selected >= 0
                        ? _suggestions[_selected].url
                        : _prefs.resolveInput(v),
                  ),
                ),
              ),
            ),
            if (canBookmark)
              HoverIconButton(
                icon: Icon(
                  starred ? AppIcons.starFill : AppIcons.star,
                  color: starred ? const Color(0xFFF5B301) : null,
                ),
                size: ButtonSize.small,
                tooltip: starred ? 'Remove bookmark' : 'Bookmark this page',
                onPressed: _toggleBookmark,
              ),
          ],
        ),
      ),
    );
  }
}

/// The address bar's leading indicator, driven by Chromium's security state:
/// lock for valid HTTPS, "Not secure" for HTTP, red warning for certificate
/// errors, a page icon for local pages. Click for connection details.
class SecurityChip extends StatefulWidget {
  const SecurityChip({super.key, required this.controller});
  final ChromiumController controller;

  @override
  State<SecurityChip> createState() => _SecurityChipState();
}

class _SecurityChipState extends State<SecurityChip> {
  bool _hover = false;

  static const _danger = Color(0xFFDC2626);

  (IconData, String?, Color?) _look(ChromiumController c, ColorScheme scheme) {
    final uri = Uri.tryParse(c.url);
    if (c.profile?.isIncognito == true && c.url == 'about:blank') {
      return (AppIcons.eyeSlash, null, null);
    }
    switch (c.security.level) {
      case SecurityLevel.secure:
        return (AppIcons.lockSimple, null, null);
      case SecurityLevel.insecure:
        return (AppIcons.warningCircle, 'Not secure', null);
      case SecurityLevel.broken:
        return (AppIcons.warningFill, 'Not secure', _danger);
      case SecurityLevel.neutral:
        return (
          uri?.scheme == 'file' ? AppIcons.fileText : AppIcons.info,
          null,
          null,
        );
      case SecurityLevel.unknown:
        if (uri?.scheme == 'http') {
          return (AppIcons.warningCircle, 'Not secure', null);
        }
        return (AppIcons.globe, null, null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final (icon, label, color) = _look(widget.controller, scheme);
        final fg =
            color ?? (_hover ? scheme.foreground : scheme.mutedForeground);
        return MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hover = true),
          onExit: (_) => setState(() => _hover = false),
          child: GestureDetector(
            onTap: () {
              final box = context.findRenderObject() as RenderBox;
              showSecurityPanel(
                context,
                widget.controller,
                box.localToGlobal(Offset(0, box.size.height + 6)),
              );
            },
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              height: 28,
              padding: EdgeInsets.symmetric(horizontal: label == null ? 7 : 8),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(7),
                color: _hover
                    ? scheme.foreground.withValues(alpha: 0.08)
                    : const Color(0x00000000),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 15, color: fg),
                  if (label != null) ...[
                    const Gap(5),
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                        color: fg,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Connection details for the current page (like Chrome's page info).
Future<void> showSecurityPanel(
  BuildContext context,
  ChromiumController c,
  Offset at,
) async {
  final level = c.security.level;
  final cert = c.security.certificate;
  final host = Uri.tryParse(c.url)?.host ?? c.url;
  final (icon, title, body, color) = switch (level) {
    SecurityLevel.secure => (
      AppIcons.lockSimple,
      'Connection is secure',
      'Your information (for example, passwords or card numbers) is private when it is sent to this site.',
      null,
    ),
    SecurityLevel.insecure => (
      AppIcons.warningCircle,
      'Connection is not secure',
      'Don’t enter sensitive information on this site (for example, passwords or credit cards), because it could be stolen by attackers.',
      null,
    ),
    SecurityLevel.broken => (
      AppIcons.warningFill,
      'Your connection is not private',
      'Attackers might be trying to steal your information from $host. The site’s certificate is not trusted.',
      const Color(0xFFDC2626),
    ),
    SecurityLevel.neutral => (
      AppIcons.info,
      'This is a local or internal page',
      'It was not loaded over the network.',
      null,
    ),
    SecurityLevel.unknown => (
      AppIcons.globe,
      'Security information unavailable',
      'The page has not reported its connection details yet.',
      null,
    ),
  };
  String date(DateTime? d) => d == null
      ? '—'
      : '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  await showGlassMenuBuilder(
    context,
    position: at,
    width: 340,
    builder: (context, close) {
      final scheme = Theme.of(context).colorScheme;
      return Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 16, color: color ?? scheme.foreground),
                const Gap(8),
                Expanded(
                  child: Text(
                    title,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: color,
                    ),
                  ),
                ),
              ],
            ),
            const Gap(4),
            Text(host).xSmall.muted,
            const Gap(10),
            Text(body, style: const TextStyle(fontSize: 12.5, height: 1.45)),
            if (cert != null && level != SecurityLevel.neutral) ...[
              const Gap(12),
              const Divider(),
              const Gap(10),
              _detail('Issued to', cert.subject),
              _detail('Issued by', cert.issuer),
              _detail(
                'Valid',
                '${date(cert.validFrom)} → ${date(cert.validTo)}',
              ),
              if (cert.protocol.isNotEmpty)
                _detail(
                  'Protocol',
                  [
                    cert.protocol,
                    cert.cipher,
                  ].where((s) => s.isNotEmpty).join(' · '),
                ),
            ],
          ],
        ),
      );
    },
  );
}

Widget _detail(String label, String value) => Padding(
  padding: const EdgeInsets.only(bottom: 6),
  child: Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      SizedBox(width: 74, child: Text(label).xSmall.muted),
      Expanded(child: Text(value.isEmpty ? '—' : value).xSmall),
    ],
  ),
);

// --- Bookmarks bar -----------------------------------------------------------------

class BookmarksBar extends StatelessWidget {
  const BookmarksBar({
    super.key,
    required this.profile,
    required this.onOpen,
    this.store,
  });
  final BrowserProfile profile;
  final void Function(String url, {bool background}) onOpen;

  /// Defaults to the app's shared bookmark store.
  final BookmarkStore? store;

  @override
  Widget build(BuildContext context) {
    final store = this.store ?? AppServices.instance.data.bookmarks;
    return StreamBuilder<String>(
      stream: store.changes,
      builder: (context, _) {
        final items = profile.persistent
            ? store.bar(profile.id)
            : const <Bookmark>[];
        return SizedBox(
          height: 34,
          child: items.isEmpty
              ? Padding(
                  padding: const EdgeInsets.only(left: 14),
                  child: Row(
                    children: profile.persistent
                        ? [
                            const Text('Bookmark pages with').xSmall.muted,
                            const Gap(4),
                            Icon(
                              AppIcons.star,
                              size: 12,
                              color: Theme.of(context)
                                  .colorScheme
                                  .mutedForeground,
                            ),
                            const Gap(4),
                            const Text('in the address bar').xSmall.muted,
                          ]
                        : [
                            const Text('Bookmarks are hidden in incognito')
                                .xSmall
                                .muted,
                          ],
                  ),
                )
              : ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  children: [
                    for (final b in items)
                      _BookmarkChip(bookmark: b, onOpen: onOpen, store: store),
                  ],
                ),
        );
      },
    );
  }
}

class _BookmarkChip extends StatelessWidget {
  const _BookmarkChip({
    required this.bookmark,
    required this.onOpen,
    required this.store,
  });
  final Bookmark bookmark;
  final void Function(String url, {bool background}) onOpen;
  final BookmarkStore store;

  Future<void> _folderMenu(BuildContext context, Offset at) async {
    final children = store
        .children(bookmark.id)
        .where((b) => !b.isFolder)
        .toList();
    final url = await showGlassMenu<String>(
      context,
      position: at,
      entries: children.isEmpty
          ? [const MenuEntry('Empty folder', null, enabled: false)]
          : [
              for (final b in children)
                MenuEntry(b.title, b.url, icon: AppIcons.globe),
            ],
    );
    if (url != null) onOpen(url);
  }

  Future<void> _contextMenu(BuildContext context, Offset at) async {
    final action = await showGlassMenu<String>(
      context,
      position: at,
      width: 200,
      entries: [
        if (!bookmark.isFolder)
          const MenuEntry(
            'Open in new tab',
            'open',
            icon: AppIcons.arrowSquareOut,
          ),
        const MenuEntry('Delete', 'delete', icon: AppIcons.trash),
      ],
    );
    if (action == 'open') onOpen(bookmark.url!, background: true);
    if (action == 'delete') store.delete(bookmark.id);
  }

  /// Title, or the site name when the bookmark has no real title.
  String get label {
    final title = bookmark.title.trim();
    if (title.isNotEmpty && title != bookmark.url) return title;
    final uri = Uri.tryParse(bookmark.url ?? '');
    final host = uri?.host ?? '';
    return host.startsWith('www.')
        ? host.substring(4)
        : (host.isEmpty ? title : host);
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onSecondaryTapUp: (d) => _contextMenu(context, d.globalPosition),
      child: Builder(
        builder: (context) => _HoverChip(
          onTap: () {
            if (bookmark.isFolder) {
              final box = context.findRenderObject() as RenderBox;
              _folderMenu(
                context,
                box.localToGlobal(Offset(0, box.size.height + 4)),
              );
            } else {
              onOpen(bookmark.url!);
            }
          },
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              bookmark.isFolder
                  ? const Icon(AppIcons.folderSimple, size: 14)
                  : Favicon(pageUrl: bookmark.url, size: 14),
              const Gap(6),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 180),
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12.5, height: 1.2),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Compact pill with a hover highlight (bookmarks bar items).
class _HoverChip extends StatefulWidget {
  const _HoverChip({required this.child, required this.onTap});
  final Widget child;
  final VoidCallback onTap;

  @override
  State<_HoverChip> createState() => _HoverChipState();
}

class _HoverChipState extends State<_HoverChip> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          margin: const EdgeInsets.only(right: 2),
          padding: const EdgeInsets.symmetric(horizontal: 8),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(6),
            color: _hover
                ? scheme.foreground.withValues(alpha: 0.08)
                : const Color(0x00000000),
          ),
          child: IconTheme.merge(
            data: IconThemeData(
              color: _hover ? scheme.foreground : scheme.mutedForeground,
            ),
            child: DefaultTextStyle.merge(
              style: TextStyle(color: scheme.foreground),
              child: widget.child,
            ),
          ),
        ),
      ),
    );
  }
}

// --- Find bar ------------------------------------------------------------------------

class FindBar extends StatefulWidget {
  const FindBar({super.key, required this.controller, required this.onClose});
  final ChromiumController controller;
  final VoidCallback onClose;

  @override
  State<FindBar> createState() => _FindBarState();
}

class _FindBarState extends State<FindBar> {
  final text = TextEditingController();
  StreamSubscription<FindResult>? sub;
  FindResult? result;

  @override
  void initState() {
    super.initState();
    sub = widget.controller.onFindResult.listen(
      (r) => setState(() => result = r),
    );
  }

  @override
  void dispose() {
    sub?.cancel();
    if (!widget.controller.isClosed) widget.controller.stopFinding();
    text.dispose();
    super.dispose();
  }

  void _find({bool forward = true, bool next = false}) {
    if (text.text.isEmpty) return;
    widget.controller.find(text.text, forward: forward, findNext: next);
  }

  @override
  Widget build(BuildContext context) {
    final r = result;
    return Glass(
      padding: const EdgeInsets.all(6),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 240,
            child: TextField(
              controller: text,
              autofocus: true,
              placeholder: const Text('Find in page'),
              onChanged: (_) => _find(),
              onSubmitted: (_) => _find(next: true),
            ),
          ),
          const Gap(8),
          SizedBox(
            width: 44,
            child: Text(r == null ? '' : '${r.activeMatchOrdinal}/${r.count}')
                .small
                .muted,
          ),
          HoverIconButton(
            icon: const Icon(AppIcons.caretUp),
            size: ButtonSize.small,
            onPressed: () => _find(forward: false, next: true),
          ),
          HoverIconButton(
            icon: const Icon(AppIcons.caretDown),
            size: ButtonSize.small,
            onPressed: () => _find(next: true),
          ),
          HoverIconButton(
            icon: const Icon(AppIcons.x),
            size: ButtonSize.small,
            onPressed: widget.onClose,
          ),
        ],
      ),
    );
  }
}

/// Link-hover URL and download progress, floating bottom-left.
class StatusChip extends StatelessWidget {
  const StatusChip({
    super.key,
    required this.controller,
    required this.downloads,
  });
  final ChromiumController controller;
  final DownloadsModel downloads;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([controller, downloads]),
      builder: (context, _) {
        final active = downloads.items.where((d) => !d.isDone).toList();
        final text = controller.statusMessage.isNotEmpty
            ? controller.statusMessage
            : active.isNotEmpty
            ? 'Downloading ${active.first.suggestedName} · ${active.first.percent < 0 ? '…' : '${active.first.percent}%'}'
            : '';
        if (text.isEmpty) return const SizedBox.shrink();
        return Align(
          alignment: Alignment.bottomLeft,
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Glass(
                radius: 8,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                child: Text(text, overflow: TextOverflow.ellipsis).xSmall,
              ),
            ),
          ),
        );
      },
    );
  }
}
