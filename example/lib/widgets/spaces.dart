import 'dart:typed_data';

import 'package:better_chromium_cef/better_chromium_cef.dart';

import '../icons.dart';

import 'package:shadcn_flutter/shadcn_flutter.dart';

import '../theme.dart';

/// Screenshots of each space's active tab, for the overview grid.
class Thumbnails extends ChangeNotifier {
  final Map<String, Uint8List> _byTab = {};
  Uint8List? of(BrowserTab? tab) => tab == null ? null : _byTab[tab.id];

  Future<void> capture(BrowserTab tab) async {
    final c = tab.controller;
    if (!c.isCreated || c.isClosed) return;
    try {
      _byTab[tab.id] = await c
          .screenshot(jpegQuality: 55)
          .timeout(const Duration(seconds: 3));
      notifyListeners();
    } on Object {
      // Page busy or closed; keep the previous thumbnail.
    }
  }

  Future<void> captureAll(SpaceManager spaces) async {
    for (final s in spaces.spaces) {
      final t = s.activeTab;
      if (t != null) await capture(t);
    }
  }
}

String _statusLabel(BrowserSpace s) => switch (s.status) {
  SpaceStatus.needsAttention => 'Needs you',
  SpaceStatus.running =>
    s.createdBy == TabOwner.agent ? 'Agent running' : 'Active',
  SpaceStatus.done => 'Done',
  SpaceStatus.idle => '${s.tabs.length} tab${s.tabs.length == 1 ? '' : 's'}',
};

IconData _spaceIcon(BrowserSpace s) => s.createdBy == TabOwner.agent
    ? AppIcons.robot
    : s.profile.isIncognito
    ? AppIcons.eyeSlash
    : AppIcons.planet;

/// Thin vertical rail: one glowing dot per space, plus overview/new buttons.
class SpaceRail extends StatelessWidget {
  const SpaceRail({
    super.key,
    required this.spaces,
    required this.accent,
    required this.overviewOpen,
    required this.onOverview,
    required this.onNewSpace,
    required this.onSettings,
    this.theme = ThemePreference.system,
    this.onCycleTheme,
  });

  final SpaceManager spaces;
  final Color accent;
  final bool overviewOpen;
  final VoidCallback onOverview;
  final VoidCallback onNewSpace;
  final VoidCallback onSettings;

  /// Current theme and the action that cycles System → White → Dark.
  final ThemePreference theme;
  final VoidCallback? onCycleTheme;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      width: 58,
      child: Column(
        children: [
          const Gap(12),
          _RailButton(
            icon: AppIcons.squaresFour,
            active: overviewOpen,
            accent: accent,
            tooltip: 'Spaces overview',
            onTap: onOverview,
          ),
          const Gap(10),
          Container(width: 22, height: 1, color: scheme.border),
          const Gap(10),
          Expanded(
            child: ListView(
              padding: EdgeInsets.zero,
              children: [
                for (final s in spaces.spaces)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: _RailButton(
                      icon: _spaceIcon(s),
                      label: s.name.isEmpty
                          ? '?'
                          : s.name.characters.first.toUpperCase(),
                      active: !overviewOpen && spaces.activeSpace == s,
                      accent: accent,
                      badge: s.status == SpaceStatus.needsAttention
                          ? const Color(0xFFFB7185)
                          : s.status == SpaceStatus.running &&
                                s.createdBy == TabOwner.agent
                          ? accent
                          : null,
                      tooltip: '${s.name} · ${_statusLabel(s)}',
                      onTap: () {
                        spaces.activate(s);
                        if (overviewOpen) onOverview();
                      },
                    ),
                  ),
                _RailButton(
                  icon: AppIcons.plus,
                  accent: accent,
                  tooltip: 'New space',
                  onTap: onNewSpace,
                ),
              ],
            ),
          ),
          if (onCycleTheme != null) ...[
            _RailButton(
              icon: switch (theme) {
                ThemePreference.light => AppIcons.sun,
                ThemePreference.dark => AppIcons.moon,
                ThemePreference.system => AppIcons.circleHalf,
              },
              accent: accent,
              tooltip: switch (theme) {
                ThemePreference.light => 'Theme: White (click for Dark)',
                ThemePreference.dark => 'Theme: Dark (click for System)',
                ThemePreference.system => 'Theme: System (click for White)',
              },
              onTap: onCycleTheme!,
            ),
            const Gap(6),
          ],
          _RailButton(
            icon: AppIcons.gearSix,
            accent: accent,
            tooltip: 'Settings',
            onTap: onSettings,
          ),
          const Gap(12),
        ],
      ),
    );
  }
}

class _RailButton extends StatefulWidget {
  const _RailButton({
    required this.icon,
    required this.accent,
    required this.tooltip,
    required this.onTap,
    this.label,
    this.active = false,
    this.badge,
  });
  final IconData icon;
  final String? label;
  final bool active;
  final Color accent;
  final Color? badge;
  final String tooltip;
  final VoidCallback onTap;

  @override
  State<_RailButton> createState() => _RailButtonState();
}

class _RailButtonState extends State<_RailButton> {
  bool hover = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final on = widget.active;
    return Tooltip(
      tooltip: (context) => TooltipContainer(child: Text(widget.tooltip)),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => hover = true),
        onExit: (_) => setState(() => hover = false),
        child: GestureDetector(
          onTap: widget.onTap,
          child: Stack(
            clipBehavior: Clip.none,
            alignment: Alignment.center,
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 160),
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  color: on
                      ? widget.accent.withValues(alpha: 0.16)
                      : hover
                      ? scheme.muted
                      : const Color(0x00000000),
                  border: Border.all(
                    color: on
                        ? widget.accent.withValues(alpha: 0.7)
                        : const Color(0x00000000),
                  ),
                ),
                child: Center(
                  child: widget.label != null
                      ? Text(
                          widget.label!,
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            color: on ? widget.accent : scheme.foreground,
                          ),
                        )
                      : Icon(
                          widget.icon,
                          size: 17,
                          color: on ? widget.accent : scheme.mutedForeground,
                        ),
                ),
              ),
              if (widget.badge != null)
                Positioned(
                  right: 6,
                  top: 4,
                  child: Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: widget.badge,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Grid of spaces with live thumbnails. Drag a card onto another to reorder.
class SpacesOverview extends StatefulWidget {
  const SpacesOverview({
    super.key,
    required this.spaces,
    required this.thumbnails,
    required this.accent,
    required this.onOpen,
    required this.onNewSpace,
    required this.onNewIncognito,
  });

  final SpaceManager spaces;
  final Thumbnails thumbnails;
  final Color accent;
  final void Function(BrowserSpace space) onOpen;
  final VoidCallback onNewSpace;
  final VoidCallback onNewIncognito;

  @override
  State<SpacesOverview> createState() => _SpacesOverviewState();
}

class _SpacesOverviewState extends State<SpacesOverview> {
  @override
  void initState() {
    super.initState();
    widget.thumbnails.captureAll(widget.spaces);
  }

  @override
  Widget build(BuildContext context) {
    final list = widget.spaces.spaces;
    return ListenableBuilder(
      listenable: Listenable.merge([widget.spaces, widget.thumbnails]),
      builder: (context, _) => Padding(
        padding: const EdgeInsets.fromLTRB(28, 24, 28, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Text('Spaces').h3,
                const Gap(12),
                Text('${list.length} spaces · drag to reorder').small.muted,
                const Spacer(),
                OutlineButton(
                  size: ButtonSize.small,
                  leading: const Icon(AppIcons.eyeSlash, size: 14),
                  onPressed: widget.onNewIncognito,
                  child: const Text('Incognito'),
                ),
                const Gap(8),
                PrimaryButton(
                  size: ButtonSize.small,
                  leading: const Icon(AppIcons.plus, size: 14),
                  onPressed: widget.onNewSpace,
                  child: const Text('New space'),
                ),
              ],
            ),
            const Gap(20),
            Expanded(
              child: LayoutBuilder(
                builder: (context, c) {
                  final columns = (c.maxWidth / 300).floor().clamp(1, 6);
                  return GridView.builder(
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: columns,
                      mainAxisSpacing: 18,
                      crossAxisSpacing: 18,
                      childAspectRatio: 1.25,
                    ),
                    itemCount: list.length,
                    itemBuilder: (context, i) => _draggableCard(list, i),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _draggableCard(List<BrowserSpace> list, int index) {
    final space = list[index];
    final card = _SpaceCard(
      space: space,
      thumbnail: widget.thumbnails.of(space.activeTab),
      accent: widget.accent,
      active: widget.spaces.activeSpace == space,
      onOpen: () => widget.onOpen(space),
      onPin: () => space.setPinned(!space.pinned),
      onClose: () => widget.spaces.removeSpace(space),
    );
    return DragTarget<int>(
      onWillAcceptWithDetails: (d) => d.data != index,
      onAcceptWithDetails: (d) => widget.spaces.reorder(d.data, index),
      builder: (context, candidates, _) => AnimatedScale(
        scale: candidates.isNotEmpty ? 0.96 : 1,
        duration: const Duration(milliseconds: 120),
        child: LongPressDraggable<int>(
          data: index,
          delay: const Duration(milliseconds: 180),
          feedback: SizedBox(
            width: 260,
            height: 208,
            child: Opacity(opacity: 0.85, child: card),
          ),
          childWhenDragging: Opacity(opacity: 0.3, child: card),
          child: card,
        ),
      ),
    );
  }
}

class _SpaceCard extends StatefulWidget {
  const _SpaceCard({
    required this.space,
    required this.thumbnail,
    required this.accent,
    required this.active,
    required this.onOpen,
    required this.onPin,
    required this.onClose,
  });

  final BrowserSpace space;
  final Uint8List? thumbnail;
  final Color accent;
  final bool active;
  final VoidCallback onOpen;
  final VoidCallback onPin;
  final VoidCallback onClose;

  @override
  State<_SpaceCard> createState() => _SpaceCardState();
}

class _SpaceCardState extends State<_SpaceCard> {
  bool hover = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final s = widget.space;
    final attention = s.status == SpaceStatus.needsAttention;
    final glow = attention
        ? const Color(0xFFFB7185)
        : (widget.active || hover)
        ? widget.accent
        : null;
    final tab = s.activeTab;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => hover = true),
      onExit: (_) => setState(() => hover = false),
      child: GestureDetector(
        onTap: widget.onOpen,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            color: scheme.card,
            border: Border.all(
              color: glow?.withValues(alpha: 0.8) ?? scheme.border,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (widget.thumbnail != null)
                      Image.memory(
                        widget.thumbnail!,
                        fit: BoxFit.cover,
                        alignment: Alignment.topCenter,
                        gaplessPlayback: true,
                      )
                    else
                      ColoredBox(
                        color: scheme.muted,
                        child: Center(
                          child: Icon(
                            _spaceIcon(s),
                            size: 34,
                            color: scheme.mutedForeground,
                          ),
                        ),
                      ),
                    // Fade into the footer.
                    if (widget.thumbnail != null)
                      DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.center,
                            end: Alignment.bottomCenter,
                            colors: [
                              const Color(0x00000000),
                              scheme.card.withValues(alpha: 0.9),
                            ],
                          ),
                        ),
                      ),
                    if (hover || s.pinned)
                      Positioned(
                        top: 8,
                        right: 8,
                        child: Glass(
                          radius: 10,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              HoverIconButton(
                                icon: Icon(
                                  s.pinned
                                      ? AppIcons.pushPinSlash
                                      : AppIcons.pushPin,
                                  size: 14,
                                ),
                                size: ButtonSize.xSmall,
                                onPressed: widget.onPin,
                              ),
                              if (hover)
                                HoverIconButton(
                                  icon: const Icon(AppIcons.x, size: 14),
                                  size: ButtonSize.xSmall,
                                  onPressed: widget.onClose,
                                ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
                child: Row(
                  children: [
                    Icon(
                      _spaceIcon(s),
                      size: 15,
                      color: glow ?? scheme.mutedForeground,
                    ),
                    const Gap(8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            s.name,
                            overflow: TextOverflow.ellipsis,
                          ).semiBold,
                          Text(
                            tab?.title ?? 'Empty',
                            overflow: TextOverflow.ellipsis,
                          ).xSmall.muted,
                        ],
                      ),
                    ),
                    const Gap(8),
                    _StatusChip(
                      text: _statusLabel(s),
                      color: attention
                          ? const Color(0xFFFB7185)
                          : (s.status == SpaceStatus.running &&
                                    s.createdBy == TabOwner.agent
                                ? widget.accent
                                : null),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.text, this.color});
  final String text;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final c = color ?? scheme.mutedForeground;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(99),
        color: c.withValues(alpha: 0.12),
        border: Border.all(color: c.withValues(alpha: 0.35)),
      ),
      child: Text(
        text,
        style: TextStyle(fontSize: 10.5, color: c, fontWeight: FontWeight.w600),
      ),
    );
  }
}
