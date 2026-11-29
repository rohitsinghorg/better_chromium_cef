import 'dart:async';
import 'dart:io';

import 'package:better_chromium_cef/better_chromium_cef.dart';
import 'package:flutter/services.dart';

import 'icons.dart';

import 'package:shadcn_flutter/shadcn_flutter.dart';

import 'services.dart';
import 'theme.dart';

Future<void> openPage(BuildContext context, Widget page) =>
    Navigator.of(context).push(
      PageRouteBuilder<void>(
        transitionDuration: const Duration(milliseconds: 180),
        pageBuilder: (_, _, _) => page,
        transitionsBuilder: (_, a, _, child) => FadeTransition(
          opacity: a,
          child: SlideTransition(
            position: Tween(
              begin: const Offset(0, 0.015),
              end: Offset.zero,
            ).animate(a),
            child: child,
          ),
        ),
      ),
    );

class _PageShell extends StatelessWidget {
  const _PageShell({
    required this.title,
    required this.accent,
    required this.child,
    this.actions = const [],
  });
  final String title;
  final Color accent;
  final Widget child;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      child: Backdrop(
        accent: accent,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 24, 8),
              child: Row(
                children: [
                  HoverIconButton(
                    icon: const Icon(AppIcons.arrowLeft),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                  const Gap(8),
                  Text(title).h3,
                  const Spacer(),
                  ...actions,
                ],
              ),
            ),
            Expanded(child: child),
          ],
        ),
      ),
    );
  }
}

// --- History -----------------------------------------------------------------

class HistoryPage extends StatefulWidget {
  const HistoryPage({
    super.key,
    required this.profile,
    required this.accent,
    required this.onOpen,
  });
  final BrowserProfile profile;
  final Color accent;
  final void Function(String url) onOpen;

  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> {
  String query = '';
  HistoryStore get store => AppServices.instance.data.history;

  String _day(DateTime t) {
    final now = DateTime.now();
    final d = DateTime(t.year, t.month, t.day);
    final today = DateTime(now.year, now.month, now.day);
    if (d == today) return 'Today';
    if (d == today.subtract(const Duration(days: 1))) return 'Yesterday';
    return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    return _PageShell(
      title: 'History',
      accent: widget.accent,
      actions: [
        SizedBox(
          width: 280,
          child: TextField(
            placeholder: const Text('Search history'),
            features: const [
              InputFeature.leading(Icon(AppIcons.magnifyingGlass, size: 14)),
            ],
            onChanged: (v) => setState(() => query = v),
          ),
        ),
        const Gap(8),
        OutlineButton(
          size: ButtonSize.small,
          onPressed: () => store.clear(profileId: widget.profile.id),
          child: const Text('Clear all'),
        ),
      ],
      child: StreamBuilder<String>(
        stream: store.changes,
        builder: (context, _) {
          final entries = store.query(
            profileId: widget.profile.id,
            text: query,
            limit: 500,
          );
          if (entries.isEmpty) {
            return Center(
              child: Text(
                widget.profile.persistent
                    ? 'No history yet'
                    : 'Incognito keeps no history',
              ).muted,
            );
          }
          final rows = <Widget>[];
          String? lastDay;
          for (final e in entries) {
            final day = _day(e.visitedAt);
            if (day != lastDay) {
              rows.add(
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 18, 0, 6),
                  child: Text(day).small.semiBold,
                ),
              );
              lastDay = day;
            }
            final time =
                '${e.visitedAt.hour.toString().padLeft(2, '0')}:${e.visitedAt.minute.toString().padLeft(2, '0')}';
            rows.add(
              GhostButton(
                alignment: Alignment.centerLeft,
                onPressed: () {
                  widget.onOpen(e.url);
                  Navigator.of(context).pop();
                },
                leading: SizedBox(width: 44, child: Text(time).xSmall.muted),
                trailing: HoverIconButton(
                  icon: const Icon(AppIcons.x, size: 13),
                  size: ButtonSize.xSmall,
                  onPressed: () => store.delete(e.id),
                ),
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        e.displayTitle,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const Gap(10),
                    Flexible(
                      child: Text(
                        Uri.tryParse(e.url)?.host ?? e.url,
                        overflow: TextOverflow.ellipsis,
                      ).xSmall.muted,
                    ),
                  ],
                ),
              ),
            );
          }
          return ListView(
            padding: const EdgeInsets.fromLTRB(40, 0, 40, 40),
            children: rows,
          );
        },
      ),
    );
  }
}

// --- Downloads -----------------------------------------------------------------

class DownloadsPage extends StatelessWidget {
  const DownloadsPage({super.key, required this.accent});
  final Color accent;

  String _size(int bytes) {
    if (bytes <= 0) return '';
    const units = ['B', 'KB', 'MB', 'GB'];
    var v = bytes.toDouble();
    var i = 0;
    while (v >= 1024 && i < units.length - 1) {
      v /= 1024;
      i++;
    }
    return '${v.toStringAsFixed(i == 0 ? 0 : 1)} ${units[i]}';
  }

  Future<void> _reveal(String path) async {
    if (path.isEmpty) return;
    if (Platform.isMacOS) {
      await Process.run('open', ['-R', path]);
    } else if (Platform.isWindows) {
      await Process.run('explorer', ['/select,', path]);
    }
  }

  @override
  Widget build(BuildContext context) {
    final downloads = AppServices.instance.downloads;
    return _PageShell(
      title: 'Downloads',
      accent: accent,
      actions: [
        OutlineButton(
          size: ButtonSize.small,
          onPressed: downloads.clearFinished,
          child: const Text('Clear finished'),
        ),
      ],
      child: ListenableBuilder(
        listenable: downloads,
        builder: (context, _) {
          final items = downloads.items;
          if (items.isEmpty) {
            return Center(
              child: const Text('No downloads in this window').muted,
            );
          }
          return ListView(
            padding: const EdgeInsets.fromLTRB(40, 8, 40, 40),
            children: [
              for (final d in items)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Glass(
                    padding: const EdgeInsets.all(14),
                    child: Row(
                      children: [
                        Icon(
                          d.state == DownloadState.complete
                              ? AppIcons.fileArrowDown
                              : AppIcons.fileArrowDown,
                          color: accent,
                        ),
                        const Gap(12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                d.suggestedName.isEmpty
                                    ? d.url
                                    : d.suggestedName,
                                overflow: TextOverflow.ellipsis,
                              ).semiBold,
                              const Gap(4),
                              if (!d.isDone)
                                Progress(
                                  progress: d.percent < 0
                                      ? null
                                      : d.percent / 100,
                                ),
                              Text(
                                '${d.state.name} · ${_size(d.receivedBytes)}${d.totalBytes > 0 ? ' of ${_size(d.totalBytes)}' : ''}',
                              ).xSmall.muted,
                            ],
                          ),
                        ),
                        const Gap(12),
                        if (!d.isDone)
                          OutlineButton(
                            size: ButtonSize.small,
                            onPressed: () => downloads.cancel(d),
                            child: const Text('Cancel'),
                          )
                        else if (d.state == DownloadState.complete)
                          OutlineButton(
                            size: ButtonSize.small,
                            onPressed: () => _reveal(d.path),
                            child: const Text('Show in folder'),
                          ),
                      ],
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

// --- Settings ------------------------------------------------------------------

class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.ui,
    required this.profile,
    required this.activeController,
  });
  final UiPrefs ui;
  final BrowserProfile profile;
  final ChromiumController? activeController;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  AppServices get s => AppServices.instance;
  BrowserPreferences get prefs => s.prefs;
  UiPrefs get ui => widget.ui;
  final homepage = TextEditingController();
  final downloadDir = TextEditingController();
  bool? isDefault;
  List<SavedLogin> logins = const [];
  final revealed = <SavedLogin, String>{};
  String section = 'General';
  StreamSubscription<String>? _sub;

  @override
  void initState() {
    super.initState();
    homepage.text = prefs.homepage;
    downloadDir.text = prefs.downloadDirectory ?? '';
    _sub = prefs.changes.listen((_) => setState(() {}));
    _loadLogins();
    DefaultBrowser.isDefault()
        .then((v) => mounted ? setState(() => isDefault = v) : null)
        .catchError((_) {});
  }

  @override
  void dispose() {
    _sub?.cancel();
    homepage.dispose();
    downloadDir.dispose();
    super.dispose();
  }

  Future<void> _loadLogins() async {
    try {
      final list = await s.passwords.list();
      if (mounted) setState(() => logins = list);
    } on Object {
      // Credential store unavailable.
    }
  }

  static const sections = {
    'General': AppIcons.slidersHorizontal,
    'Customize': AppIcons.palette,
    'Passwords': AppIcons.key,
    'Privacy': AppIcons.shieldCheck,
    'Default browser': AppIcons.globe,
    'Agents': AppIcons.robot,
    'Updates': AppIcons.arrowsClockwise,
    'About': AppIcons.info,
  };

  @override
  Widget build(BuildContext context) {
    return _PageShell(
      title: 'Settings',
      accent: ui.accent,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 220,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 8, 16),
              children: [
                for (final e in sections.entries)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 2),
                    child: section == e.key
                        ? SecondaryButton(
                            alignment: Alignment.centerLeft,
                            leading: Icon(e.value, size: 15),
                            onPressed: () {},
                            child: Text(e.key),
                          )
                        : GhostButton(
                            alignment: Alignment.centerLeft,
                            leading: Icon(e.value, size: 15),
                            onPressed: () => setState(() => section = e.key),
                            child: Text(e.key),
                          ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(24, 8, 40, 40),
              children: [
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 760),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: _section(),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _section() => switch (section) {
    'General' => _general(),
    'Customize' => _customize(),
    'Passwords' => _passwords(),
    'Privacy' => _privacy(),
    'Default browser' => _defaultBrowser(),
    'Agents' => _agents(),
    'Updates' => _updates(),
    _ => _about(),
  };

  Widget _card(
    String title,
    List<Widget> children, {
    String? subtitle,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: Glass(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(title).semiBold,
          if (subtitle != null) ...[const Gap(2), Text(subtitle).xSmall.muted],
          const Gap(12),
          ...children,
        ],
      ),
    ),
  );

  Widget _toggle(
    String label,
    bool value,
    ValueChanged<bool> onChanged, {
    String? hint,
  }) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label).small,
              if (hint != null) Text(hint).xSmall.muted,
            ],
          ),
        ),
        Switch(value: value, onChanged: (v) => setState(() => onChanged(v))),
      ],
    ),
  );

  Widget _choices<T>(
    String label,
    List<(String, T)> options,
    T selected,
    ValueChanged<T> onSelect,
  ) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label).small,
        const Gap(8),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final (name, value) in options)
              value == selected
                  ? PrimaryButton(
                      size: ButtonSize.small,
                      onPressed: () {},
                      child: Text(name),
                    )
                  : OutlineButton(
                      size: ButtonSize.small,
                      onPressed: () => setState(() => onSelect(value)),
                      child: Text(name),
                    ),
          ],
        ),
      ],
    ),
  );

  List<Widget> _general() => [
    _card('On startup', [
      _choices(
        'Open',
        [
          ('Previous session', StartupMode.restoreSession),
          ('Homepage', StartupMode.homepage),
          ('New tab', StartupMode.newTab),
        ],
        prefs.startupMode,
        (v) => prefs.startupMode = v,
      ),
      const Gap(8),
      const Text('Homepage').small,
      const Gap(6),
      TextField(
        controller: homepage,
        onSubmitted: (v) => prefs.homepage = prefs.resolveInput(v),
      ),
    ]),
    _card('Search engine', [
      _choices(
        'Used in the address bar',
        [for (final e in SearchEngine.builtIn) (e.name, e.id)],
        prefs.searchEngine.id,
        (id) => prefs.searchEngine = SearchEngine.builtIn.firstWhere(
          (e) => e.id == id,
        ),
      ),
    ]),
    _card('Downloads', [
      _toggle('Ask where to save each file', prefs.downloadDirectory == '', (
        v,
      ) {
        prefs.downloadDirectory = v ? '' : null;
        downloadDir.text = '';
      }),
      if (prefs.downloadDirectory != '') ...[
        const Text('Save to (empty = Downloads folder)').small,
        const Gap(6),
        TextField(
          controller: downloadDir,
          placeholder: Text(BetterChromium.defaultDownloadDirectory()),
          onSubmitted: (v) =>
              prefs.downloadDirectory = v.trim().isEmpty ? null : v.trim(),
        ),
      ],
      const Gap(6),
      const Text('Applies after restarting the app.').xSmall.muted,
    ]),
  ];

  List<Widget> _customize() => [
    _card('Appearance', [
      _choices(
        'Theme',
        [
          ('System', ThemePreference.system),
          ('Dark', ThemePreference.dark),
          ('White', ThemePreference.light),
        ],
        prefs.theme,
        (v) => prefs.theme = v,
      ),
      _choices(
        'Agent overlay colour',
        [for (final name in accentChoices.keys) (name, name)],
        ui.accentName,
        (v) => ui.accentName = v,
      ),
    ]),
    _card('Layout', [
      _toggle(
        'Show bookmarks bar',
        prefs.showBookmarksBar,
        (v) => prefs.showBookmarksBar = v,
      ),
      _toggle(
        'Vertical tabs',
        prefs.verticalTabs,
        (v) => prefs.verticalTabs = v,
      ),
      _toggle(
        'Show status (link previews, download progress)',
        ui.showStatusBar,
        (v) => ui.showStatusBar = v,
      ),
    ]),
    _card(
      'Agent overlay',
      subtitle: 'Shown on top of the page while an agent works — the layout never moves.',
      [
        const Text('Cursor icon').small,
        const Gap(8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final c in AgentCursorStyle.values)
              GestureDetector(
                onTap: () => setState(() => ui.cursor = c),
                child: MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 150),
                    width: 64,
                    height: 56,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: ui.cursor == c
                            ? ui.accent
                            : Theme.of(context).colorScheme.border,
                        width: ui.cursor == c ? 1.5 : 1,
                      ),
                      color: ui.cursor == c
                          ? ui.accent.withValues(alpha: 0.12)
                          : null,
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        AgentCursorGlyph(
                          style: c,
                          color: ui.accent,
                          outline: const Color(0xFFFFFFFF),
                          size: 20,
                        ),
                        const Gap(4),
                        Text(c.name).xSmall.muted,
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
        const Gap(10),
        _choices(
          'Take-control button position',
          [for (final p in UiPrefs.positions.keys) (p, p)],
          ui.controlPosition,
          (v) => ui.controlPosition = v,
        ),
        _toggle(
          'Show take-control button',
          ui.showControlButton,
          (v) => ui.showControlButton = v,
        ),
        _toggle(
          'Show agent cursor',
          ui.showAgentCursor,
          (v) => ui.showAgentCursor = v,
        ),
        _toggle(
          'Glow around the page while the agent works',
          ui.showAgentGlow,
          (v) => ui.showAgentGlow = v,
        ),
        _toggle(
          'Block my input while the agent works',
          ui.blockInputWhileAgentDrives,
          (v) => ui.blockInputWhileAgentDrives = v,
          hint: 'Use the take-control button to step in',
        ),
      ],
    ),
  ];

  List<Widget> _passwords() => [
    _card(
      'Passwords',
      subtitle: Platform.isMacOS
          ? 'Stored in your macOS login Keychain.'
          : 'Stored in Windows Credential Manager.',
      [
        _toggle(
          'Offer to save passwords',
          prefs.offerToSavePasswords,
          (v) => prefs.offerToSavePasswords = v,
        ),
      ],
    ),
    _card('Saved logins', [
      if (logins.isEmpty) const Text('No saved passwords yet').small.muted,
      for (final l in logins)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            children: [
              const Icon(AppIcons.key, size: 14),
              const Gap(10),
              Expanded(
                flex: 3,
                child: Text(l.host, overflow: TextOverflow.ellipsis).small,
              ),
              Expanded(
                flex: 3,
                child: Text(
                  l.username,
                  overflow: TextOverflow.ellipsis,
                ).small.muted,
              ),
              Expanded(
                flex: 3,
                child: Text(
                  revealed[l] ?? '••••••••',
                  overflow: TextOverflow.ellipsis,
                ).small.mono,
              ),
              HoverIconButton(
                icon: Icon(
                  revealed.containsKey(l) ? AppIcons.eyeSlash : AppIcons.eye,
                  size: 14,
                ),
                size: ButtonSize.xSmall,
                onPressed: () async {
                  if (revealed.containsKey(l)) {
                    setState(() => revealed.remove(l));
                    return;
                  }
                  final p = await s.passwords.reveal(l);
                  if (p != null && mounted) setState(() => revealed[l] = p);
                },
              ),
              HoverIconButton(
                icon: const Icon(AppIcons.copy, size: 14),
                size: ButtonSize.xSmall,
                onPressed: () async {
                  final p = await s.passwords.reveal(l);
                  if (p != null) {
                    await Clipboard.setData(ClipboardData(text: p));
                  }
                },
              ),
              HoverIconButton(
                icon: const Icon(AppIcons.trash, size: 14),
                size: ButtonSize.xSmall,
                onPressed: () async {
                  await s.passwords.delete(l);
                  revealed.remove(l);
                  await _loadLogins();
                },
              ),
            ],
          ),
        ),
    ]),
    if (s.passwords.neverSaveOrigins.isNotEmpty)
      _card('Never saved', [
        for (final o in s.passwords.neverSaveOrigins)
          Row(
            children: [
              Expanded(child: Text(o).small),
              GhostButton(
                size: ButtonSize.xSmall,
                onPressed: () =>
                    setState(() => s.passwords.setNeverSave(o, false)),
                child: const Text('Remove'),
              ),
            ],
          ),
      ]),
  ];

  bool clearHistory = true, clearCookies = false, clearCache = true;
  String clearRange = 'Last hour';

  List<Widget> _privacy() => [
    _card('Clear browsing data', subtitle: 'Profile: ${widget.profile.id}', [
      _choices(
        'Time range',
        [
          ('Last hour', 'Last hour'),
          ('Last 24 hours', 'Last 24 hours'),
          ('Last 7 days', 'Last 7 days'),
          ('All time', 'All time'),
        ],
        clearRange,
        (v) => clearRange = v,
      ),
      _toggle('Browsing history', clearHistory, (v) => clearHistory = v),
      _toggle(
        'Cookies and site data (signs you out)',
        clearCookies,
        (v) => clearCookies = v,
        hint: 'Always clears all time',
      ),
      _toggle('Cached images and files', clearCache, (v) => clearCache = v),
      const Gap(8),
      Align(
        alignment: Alignment.centerRight,
        child: DestructiveButton(
          onPressed: () async {
            final from = switch (clearRange) {
              'Last hour' => DateTime.now().subtract(const Duration(hours: 1)),
              'Last 24 hours' => DateTime.now().subtract(
                const Duration(days: 1),
              ),
              'Last 7 days' => DateTime.now().subtract(const Duration(days: 7)),
              _ => null,
            };
            if (clearHistory) {
              s.data.history.clear(profileId: widget.profile.id, from: from);
            }
            if (clearCookies) await widget.profile.cookies.deleteCookies();
            if (clearCache) {
              await widget.activeController
                  ?.callCdp('Network.clearBrowserCache')
                  .catchError((_) => <String, dynamic>{});
            }
            if (!mounted) return;
            showToast(
              context: context,
              builder: (context, overlay) =>
                  const SurfaceCard(child: Text('Browsing data cleared')),
              location: ToastLocation.bottomRight,
            );
          },
          child: const Text('Clear data'),
        ),
      ),
    ]),
  ];

  List<Widget> _defaultBrowser() => [
    _card('Default browser', [
      Row(
        children: [
          Icon(
            isDefault == true ? AppIcons.checkCircle : AppIcons.circleDashed,
            color: isDefault == true ? ui.accent : null,
          ),
          const Gap(10),
          Expanded(
            child: Text(
              isDefault == null
                  ? 'Checking…'
                  : isDefault!
                  ? 'This is your default browser'
                  : 'This is not your default browser',
            ),
          ),
          if (isDefault == false)
            PrimaryButton(
              onPressed: () async {
                try {
                  await DefaultBrowser.request();
                } on ChromiumException catch (e) {
                  if (!mounted) return;
                  showToast(
                    context: context,
                    builder: (c, o) => SurfaceCard(child: Text(e.message)),
                  );
                }
                final v = await DefaultBrowser.isDefault();
                if (mounted) setState(() => isDefault = v);
              },
              child: const Text('Make default'),
            ),
        ],
      ),
      const Gap(8),
      Text(
        Platform.isWindows
            ? 'Windows opens Settings › Default apps, where you confirm the choice.'
            : 'macOS asks you to confirm the change.',
      ).xSmall.muted,
    ]),
  ];

  Widget _snippet(String title, String code, {String? note}) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: Text(title).small.semiBold),
            GhostButton(
              size: ButtonSize.xSmall,
              leading: const Icon(AppIcons.copy, size: 13),
              onPressed: () => Clipboard.setData(ClipboardData(text: code)),
              child: const Text('Copy'),
            ),
          ],
        ),
        if (note != null) Text(note).xSmall.muted,
        const Gap(6),
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.muted,
            borderRadius: BorderRadius.circular(8),
          ),
          child: SelectableText(
            code,
            style: const TextStyle(
              fontFamily: 'GeistMono',
              package: 'shadcn_flutter',
              fontSize: 12,
            ),
          ),
        ),
      ],
    ),
  );

  List<Widget> _agents() {
    final server = s.agentServer;
    final kit = s.agentKit?.path ?? AgentKit.defaultDirectory.path;
    final win = Platform.isWindows;
    final cli = win ? '$kit\\bcef.ps1' : '$kit/bcef';
    final command = win ? 'powershell' : cli;
    final args = win
        ? ['-ExecutionPolicy', 'Bypass', '-File', cli, 'mcp']
        : ['mcp'];
    final argsJson = args
        .map((a) => '"${a.replaceAll(r'\', r'\\')}"')
        .join(', ');
    final commandJson = command.replaceAll(r'\', r'\\');
    return [
      _card(
        'AI agents',
        subtitle: 'Agents work in their own space and tabs. You can take control at any time.',
        [
          _toggle(
            'Allow AI agents to use this browser',
            s.agentsEnabled,
            (v) async {
              await s.setAgentsEnabled(v);
              if (mounted) setState(() {});
            },
            hint: 'Starts a local MCP server (127.0.0.1, token protected) and installs the bcef command.',
          ),
          if (server != null) ...[
            const Gap(6),
            Text('MCP endpoint: ${server.mcpUrl}').xSmall.muted,
            Text('CLI and skill: $kit').xSmall.muted,
          ],
        ],
      ),
      if (server != null)
        _card(
          'Connect your agent',
          subtitle: 'The bcef bridge reads the token itself, so no secrets go into agent configs.',
          [
            _snippet(
              'Claude Code',
              win
                  ? 'claude mcp add better-chromium -- powershell -ExecutionPolicy Bypass -File "$cli" mcp'
                  : 'claude mcp add better-chromium -- "$cli" mcp',
            ),
            _snippet(
              'Codex (~/.codex/config.toml)',
              '[mcp_servers.better-chromium]\ncommand = "$commandJson"\nargs = [$argsJson]',
            ),
            _snippet(
              'Cursor, Windsurf, LM Studio, Claude Desktop and other "mcpServers" clients',
              '{\n  "mcpServers": {\n    "better-chromium": { "command": "$commandJson", "args": [$argsJson] }\n  }\n}',
            ),
            _snippet(
              'OpenCode (opencode.json)',
              '{\n  "mcp": {\n    "better-chromium": { "type": "local", "command": ["$commandJson", $argsJson] }\n  }\n}',
            ),
            _snippet(
              'Any other agent or harness (Hermes Agent, OpenClaw, WorkBuddy, DeepSeek harnesses, scripts)',
              'Add a stdio MCP server:  $command ${args.join(' ')}\nor let the agent run the CLI:  $cli help\nUsage guide for the agent:  $kit${win ? '\\' : '/'}SKILL.md',
              note: 'Anything that can run a shell command or speak MCP can drive the browser.',
            ),
            _snippet(
              'Your own app or a local model (Ollama, LM Studio, vLLM, DeepSeek API)',
              'final tools = AgentTools(agentBrowser);\n// Send AgentTools.openAiTools (or anthropicTools) with your chat request,\n// then run each tool call the model makes:\nfinal result = await tools.call(name, jsonDecode(arguments));\n// Reply with result.asText.',
            ),
          ],
        ),
    ];
  }

  List<Widget> _updates() => [
    _card('Updates', [
      _toggle(
        'Check for updates automatically',
        prefs.checkForUpdatesAutomatically,
        (v) {
          prefs.checkForUpdatesAutomatically = v;
          Updates.start(automatic: v);
        },
      ),
      const Gap(6),
      Row(
        children: [
          Expanded(
            child: Text(
              Updates.configured ? 'Feed: $updateFeedUrl' : 'No update feed configured (build with --dart-define=BCEF_UPDATE_FEED=…).',
            ).xSmall.muted,
          ),
          OutlineButton(
            onPressed: Updates.configured ? Updates.checkNow : null,
            child: const Text('Check now'),
          ),
        ],
      ),
    ]),
  ];

  List<Widget> _about() => [
    _card('About', [
      Text('Engine: ${s.version}').small,
      const Gap(4),
      Text('Data: ${s.data.path}').xSmall.muted,
    ]),
  ];
}
