import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:better_chromium_cef/better_chromium_cef.dart';
import 'package:flutter/services.dart';

import 'icons.dart';

import 'package:shadcn_flutter/shadcn_flutter.dart';

import 'pages.dart';
import 'services.dart';
import 'theme.dart';
import 'widgets/agent_panel.dart';
import 'widgets/chrome.dart';
import 'widgets/spaces.dart';
import 'widgets/tab_view.dart';

class BrowserWindow extends StatefulWidget {
  const BrowserWindow({super.key, required this.services, required this.ui});
  final AppServices services;
  final UiPrefs ui;

  @override
  State<BrowserWindow> createState() => _BrowserWindowState();
}

class _BrowserWindowState extends State<BrowserWindow> {
  AppServices get s => widget.services;
  SpaceManager get spaces => s.spaces;
  UiPrefs get ui => widget.ui;
  final addressFocus = FocusNode();
  final thumbnails = Thumbnails();
  bool overview = false;
  bool agentPanel = false;
  bool find = false;
  Timer? _save;
  final _subs = <StreamSubscription<Object?>>[];

  BrowserSpace? get space => spaces.activeSpace;
  BrowserTab? get tab => space?.activeTab;
  ChromiumController? get controller => tab?.controller;

  @override
  void initState() {
    super.initState();
    spaces.addListener(_spacesChanged);
    _subs.add(s.prefs.changes.listen((_) => setState(() {})));
    if (s.args.isMain) {
      _subs.add(
        DefaultBrowser.openUrls.listen((urls) {
          for (final u in urls) {
            s.open(u);
          }
          setState(() => overview = false);
        }),
      );
      _subs.add(
        DefaultBrowser.newWindowRequests.listen((_) => openBrowserWindow()),
      );
    }
  }

  @override
  void dispose() {
    spaces.removeListener(_spacesChanged);
    for (final sub in _subs) {
      sub.cancel();
    }
    _save?.cancel();
    addressFocus.dispose();
    super.dispose();
  }

  void _spacesChanged() {
    if (!mounted) return;
    setState(() {});
    _save?.cancel();
    _save = Timer(const Duration(seconds: 2), s.saveSession);
  }

  void _newTab() {
    final sp = space;
    if (sp == null) return;
    sp.newTab(
      url: s.prefs.startupMode == StartupMode.newTab
          ? 'about:blank'
          : s.prefs.homepage,
    );
    setState(() => overview = false);
    addressFocus.requestFocus();
  }

  Future<void> _newSpace({bool incognito = false}) async {
    await spaces.createSpace(
      name: incognito ? 'Incognito' : 'Space ${spaces.spaces.length + 1}',
      profile: incognito || s.incognitoWindow
          ? await BrowserProfile.incognito()
          : null,
      initialUrl: s.prefs.homepage,
    );
    setState(() => overview = false);
  }

  void _closeTab() {
    final t = tab;
    if (t != null) t.space.closeTab(t);
  }

  void _toggleBookmark() {
    final c = controller;
    final p = c?.profile;
    if (c == null ||
        p == null ||
        !p.persistent ||
        !HistoryStore.isRecordable(c.url)) {
      return;
    }
    final store = s.data.bookmarks;
    final existing = store.findByUrl(p.id, c.url);
    existing == null
        ? store.add(profileId: p.id, url: c.url, title: c.title)
        : store.delete(existing.id);
  }

  void _openHistory() {
    final p = controller?.profile ?? space?.profile;
    if (p == null) return;
    openPage(
      context,
      HistoryPage(
        profile: p,
        accent: Theme.of(context).colorScheme.primary,
        onOpen: s.open,
      ),
    );
  }

  void _openSettings() {
    final p = controller?.profile ?? space?.profile;
    if (p == null) return;
    openPage(
      context,
      SettingsPage(ui: ui, profile: p, activeController: controller),
    );
  }

  Future<void> _zoom(double delta) async {
    final c = controller;
    if (c == null) return;
    await c.setZoomLevel(delta == 0 ? 0 : (c.zoomLevel + delta).clamp(-7.5, 9));
  }

  Future<void> _menu(Offset at) async {
    final mod = Platform.isMacOS ? '⌘' : 'Ctrl+';
    final action = await showGlassMenu<String>(
      context,
      position: at - const Offset(230, 0),
      width: 250,
      entries: [
        MenuEntry('New tab', 'tab', icon: AppIcons.plus, shortcut: '${mod}T'),
        MenuEntry(
          'New window',
          'window',
          icon: AppIcons.appWindow,
          shortcut: '${mod}N',
        ),
        MenuEntry(
          'New incognito window',
          'incognito',
          icon: AppIcons.eyeSlash,
          shortcut: Platform.isMacOS ? '⇧⌘N' : 'Ctrl+Shift+N',
        ),
        const MenuEntry.divider(),
        MenuEntry(
          'History',
          'history',
          icon: AppIcons.clockCounterClockwise,
          shortcut: Platform.isMacOS ? '⌘Y' : 'Ctrl+H',
        ),
        const MenuEntry(
          'Downloads',
          'downloads',
          icon: AppIcons.downloadSimple,
        ),
        MenuEntry(
          'Bookmark this page',
          'bookmark',
          icon: AppIcons.star,
          shortcut: '${mod}D',
        ),
        MenuEntry(
          'Find in page',
          'find',
          icon: AppIcons.magnifyingGlass,
          shortcut: '${mod}F',
        ),
        const MenuEntry.divider(),
        MenuEntry(
          'Zoom in',
          'zoomIn',
          icon: AppIcons.magnifyingGlassPlus,
          shortcut: '$mod+',
        ),
        MenuEntry(
          'Zoom out',
          'zoomOut',
          icon: AppIcons.magnifyingGlassMinus,
          shortcut: '$mod-',
        ),
        MenuEntry(
          'Actual size',
          'zoomReset',
          icon: AppIcons.frameCorners,
          shortcut: '${mod}0',
        ),
        const MenuEntry(
          'Developer tools',
          'devtools',
          icon: AppIcons.terminalWindow,
          shortcut: 'F12',
        ),
        const MenuEntry.divider(),
        MenuEntry(
          'Settings',
          'settings',
          icon: AppIcons.gearSix,
          shortcut: '$mod,',
        ),
      ],
    );
    switch (action) {
      case 'tab':
        _newTab();
      case 'window':
        await openBrowserWindow();
      case 'incognito':
        await openBrowserWindow(incognito: true);
      case 'history':
        _openHistory();
      case 'downloads':
        if (mounted) {
          openPage(
            context,
            DownloadsPage(accent: Theme.of(context).colorScheme.primary),
          );
        }
      case 'bookmark':
        _toggleBookmark();
      case 'find':
        setState(() => find = true);
      case 'zoomIn':
        await _zoom(0.5);
      case 'zoomOut':
        await _zoom(-0.5);
      case 'zoomReset':
        await _zoom(0);
      case 'devtools':
        await controller?.openDevTools();
      case 'settings':
        _openSettings();
    }
  }

  Map<ShortcutActivator, VoidCallback> get _shortcuts {
    final mac = Platform.isMacOS;
    SingleActivator key(LogicalKeyboardKey k, {bool shift = false}) =>
        SingleActivator(k, meta: mac, control: !mac, shift: shift);
    return {
      key(LogicalKeyboardKey.keyT): _newTab,
      key(LogicalKeyboardKey.keyN): () => openBrowserWindow(),
      key(LogicalKeyboardKey.keyN, shift: true): () =>
          openBrowserWindow(incognito: true),
      key(LogicalKeyboardKey.keyW): _closeTab,
      key(LogicalKeyboardKey.keyL): () => addressFocus.requestFocus(),
      key(LogicalKeyboardKey.keyD): _toggleBookmark,
      key(LogicalKeyboardKey.keyF): () => setState(() => find = true),
      key(mac ? LogicalKeyboardKey.keyY : LogicalKeyboardKey.keyH):
          _openHistory,
      key(LogicalKeyboardKey.comma): _openSettings,
      key(LogicalKeyboardKey.keyE): () => setState(() => overview = !overview),
      key(LogicalKeyboardKey.equal): () => _zoom(0.5),
      key(LogicalKeyboardKey.minus): () => _zoom(-0.5),
      key(LogicalKeyboardKey.digit0): () => _zoom(0),
      key(LogicalKeyboardKey.keyR): () => controller?.reload(),
      const SingleActivator(LogicalKeyboardKey.f12): () =>
          controller?.openDevTools(),
      const SingleActivator(LogicalKeyboardKey.f5): () => controller?.reload(),
      const SingleActivator(LogicalKeyboardKey.escape): () => setState(() {
        find = false;
        overview = false;
      }),
    };
  }

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final vertical = s.prefs.verticalTabs;
    return CallbackShortcuts(
      bindings: _shortcuts,
      child: Focus(
        autofocus: true,
        child: Scaffold(
          child: Backdrop(
            accent: accent,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SpaceRail(
                  spaces: spaces,
                  accent: accent,
                  overviewOpen: overview,
                  onOverview: () => setState(() => overview = !overview),
                  onNewSpace: () => _newSpace(),
                  onSettings: _openSettings,
                  theme: s.prefs.theme,
                  onCycleTheme: () => s.prefs.theme = switch (s.prefs.theme) {
                    ThemePreference.system => ThemePreference.light,
                    ThemePreference.light => ThemePreference.dark,
                    ThemePreference.dark => ThemePreference.system,
                  },
                ),
                Expanded(child: _main(context, accent, vertical)),
                if (agentPanel)
                  SizedBox(
                    width: 340,
                    child: AgentPanel(
                      agent: s.agent,
                      accent: accent,
                      onClose: () => setState(() => agentPanel = false),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _main(BuildContext context, Color accent, bool vertical) {
    final sp = space;
    final c = controller;
    final profile = c?.profile ?? sp?.profile;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (sp != null && !vertical && !overview)
          TabStrip(space: sp, accent: accent, onNewTab: _newTab),
        Padding(
          padding: EdgeInsets.fromLTRB(6, (vertical || overview) ? 8 : 2, 8, 4),
          child: _toolbar(context, accent, c),
        ),
        if (s.prefs.showBookmarksBar && profile != null && !overview)
          BookmarksBar(
            profile: profile,
            onOpen: (url, {background = false}) => background
                ? s.open(url, background: true)
                : c?.loadUrl(url) ?? s.open(url),
          ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(4, 4, 8, 8),
            child: overview
                ? SpacesOverview(
                    spaces: spaces,
                    thumbnails: thumbnails,
                    accent: accent,
                    onOpen: (space) {
                      spaces.activate(space);
                      setState(() => overview = false);
                    },
                    onNewSpace: () => _newSpace(),
                    onNewIncognito: () => _newSpace(incognito: true),
                  )
                : _content(context, accent, vertical),
          ),
        ),
      ],
    );
  }

  Widget _toolbar(BuildContext context, Color accent, ChromiumController? c) {
    return ListenableBuilder(
      listenable: Listenable.merge([?c, s.downloads]),
      builder: (context, _) => Row(
        children: [
          HoverIconButton(
            icon: const Icon(AppIcons.arrowLeft, size: 16),
            size: ButtonSize.small,
            onPressed: c != null && c.canGoBack ? c.goBack : null,
          ),
          HoverIconButton(
            icon: const Icon(AppIcons.arrowRight, size: 16),
            size: ButtonSize.small,
            onPressed: c != null && c.canGoForward ? c.goForward : null,
          ),
          HoverIconButton(
            icon: Icon(
              c?.isLoading == true ? AppIcons.x : AppIcons.arrowClockwise,
              size: 15,
            ),
            size: ButtonSize.small,
            onPressed: c == null
                ? null
                : (c.isLoading ? c.stopLoading : () => c.reload()),
          ),
          const Gap(6),
          Expanded(
            child: AddressBar(
              controller: c,
              focusNode: addressFocus,
              accent: accent,
              onNavigate: (url) {
                setState(() => overview = false);
                c == null ? s.open(url) : c.loadUrl(url);
              },
            ),
          ),
          const Gap(6),
          if (c != null && c.zoomLevel != 0)
            GhostButton(
              size: ButtonSize.xSmall,
              onPressed: () => _zoom(0),
              child: Text('${(100 * _zoomFactor(c.zoomLevel)).round()}%'),
            ),
          Stack(
            clipBehavior: Clip.none,
            children: [
              HoverIconButton(
                icon: const Icon(AppIcons.downloadSimple, size: 16),
                size: ButtonSize.small,
                onPressed: () =>
                    openPage(context, DownloadsPage(accent: accent)),
              ),
              if (s.downloads.activeCount > 0)
                Positioned(
                  right: 4,
                  top: 4,
                  child: Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: accent,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
            ],
          ),
          HoverIconButton(
            icon: AgentCursorGlyph(
              style: AgentCursorStyle.sparkle,
              color: agentPanel
                  ? accent
                  : Theme.of(context).colorScheme.mutedForeground,
              size: 15,
            ),
            size: ButtonSize.small,
            onPressed: () => setState(() => agentPanel = !agentPanel),
          ),
          Builder(
            builder: (context) => HoverIconButton(
              icon: const Icon(AppIcons.dotsThreeVertical, size: 16),
              size: ButtonSize.small,
              onPressed: () {
                final box = context.findRenderObject() as RenderBox;
                _menu(
                  box.localToGlobal(
                    Offset(box.size.width, box.size.height + 4),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  static double _zoomFactor(double level) => math.pow(1.2, level).toDouble();

  Widget _content(BuildContext context, Color accent, bool vertical) {
    final sp = space;
    final t = tab;
    final scheme = Theme.of(context).colorScheme;
    final page = (sp == null || t == null)
        ? Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(AppIcons.planet, size: 36, color: accent),
                const Gap(12),
                const Text('Empty space').muted,
                const Gap(12),
                PrimaryButton(onPressed: _newTab, child: const Text('New tab')),
              ],
            ),
          )
        : Stack(
            fit: StackFit.expand,
            children: [
              BrowserTabView(key: ValueKey(t.id), tab: t, ui: ui),
              if (find)
                Align(
                  alignment: Alignment.topRight,
                  child: Padding(
                    padding: const EdgeInsets.all(10),
                    child: FindBar(
                      key: ValueKey('find-${t.id}'),
                      controller: t.controller,
                      onClose: () => setState(() => find = false),
                    ),
                  ),
                ),
              if (ui.showStatusBar)
                StatusChip(controller: t.controller, downloads: s.downloads),
            ],
          );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (sp != null && vertical)
          SizedBox(
            width: 220,
            child: TabStrip(
              space: sp,
              accent: accent,
              onNewTab: _newTab,
              vertical: true,
            ),
          ),
        Expanded(
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: scheme.border),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: page,
            ),
          ),
        ),
      ],
    );
  }
}
