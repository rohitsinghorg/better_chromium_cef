import 'dart:async';

import 'package:better_chromium_cef/better_chromium_cef.dart';
import 'package:shadcn_flutter/shadcn_flutter.dart';

/// Colours for the agent overlay (Settings › Customize).
const accentChoices = <String, Color>{
  'Violet': Color(0xFF8B5CF6),
  'Blue': Color(0xFF3B82F6),
  'Green': Color(0xFF22C55E),
  'Rose': Color(0xFFF43F5E),
  'Amber': Color(0xFFF59E0B),
};

/// Inter for UI text (bundled, SIL OFL), Geist Mono for code.
const _typography = Typography.geist(sans: TextStyle(fontFamily: 'Inter'));

/// Dark: shadcn zinc.
ThemeData darkTheme() => const ThemeData(
  colorScheme: ColorSchemes.darkZinc,
  radius: 0.5,
  typography: _typography,
);

/// White: pure white surfaces with neutral greys.
ThemeData lightTheme() => ThemeData(
  colorScheme: ColorSchemes.lightZinc.copyWith(
    background: () => const Color(0xFFFFFFFF),
    card: () => const Color(0xFFFFFFFF),
    popover: () => const Color(0xFFFFFFFF),
    muted: () => const Color(0xFFF4F4F5),
    border: () => const Color(0xFFE4E4E7),
    input: () => const Color(0xFFE4E4E7),
  ),
  radius: 0.5,
  typography: _typography,
);

/// Look of the agent overlay and other UI-only choices, stored with the
/// browser settings so every window shares them.
class UiPrefs {
  UiPrefs(this.store);
  final SettingsStore store;

  Stream<String> get changes => store.changes;

  String get accentName {
    final v = store.get<String>('ui.accent');
    return accentChoices.containsKey(v) ? v! : 'Violet';
  }

  set accentName(String v) => store.set('ui.accent', v);
  Color get accent => accentChoices[accentName]!;

  AgentCursorStyle get cursor => AgentCursorStyle.values.firstWhere(
    (c) => c.name == store.get<String>('ui.agentCursor'),
    orElse: () => AgentCursorStyle.arrow,
  );
  set cursor(AgentCursorStyle v) => store.set('ui.agentCursor', v.name);

  static const positions = <String, Alignment>{
    'Top': Alignment.topCenter,
    'Bottom': Alignment.bottomCenter,
    'Top right': Alignment.topRight,
    'Bottom right': Alignment.bottomRight,
    'Bottom left': Alignment.bottomLeft,
  };

  String get controlPosition {
    final v = store.get<String>('ui.controlPosition');
    return positions.containsKey(v) ? v! : 'Top';
  }

  set controlPosition(String v) => store.set('ui.controlPosition', v);

  bool get showAgentCursor => store.get<bool>('ui.showAgentCursor') ?? true;
  set showAgentCursor(bool v) => store.set('ui.showAgentCursor', v);

  bool get showAgentGlow => store.get<bool>('ui.showAgentGlow') ?? true;
  set showAgentGlow(bool v) => store.set('ui.showAgentGlow', v);

  bool get showControlButton => store.get<bool>('ui.showControlButton') ?? true;
  set showControlButton(bool v) => store.set('ui.showControlButton', v);

  bool get blockInputWhileAgentDrives =>
      store.get<bool>('ui.blockInput') ?? true;
  set blockInputWhileAgentDrives(bool v) => store.set('ui.blockInput', v);

  bool get showStatusBar => store.get<bool>('ui.showStatusBar') ?? true;
  set showStatusBar(bool v) => store.set('ui.showStatusBar', v);

  AgentOverlayStyle overlayStyle() => AgentOverlayStyle(
    accent: accent,
    cursor: cursor,
    buttonAlignment: positions[controlPosition]!,
    showCursor: showAgentCursor,
    showBorder: showAgentGlow,
    showButton: showControlButton,
    blockInputWhileAgentDrives: blockInputWhileAgentDrives,
  );
}

/// Plain bordered surface used for menus, prompts and cards.
class Glass extends StatelessWidget {
  const Glass({
    super.key,
    required this.child,
    this.padding = EdgeInsets.zero,
    this.radius = 10,
    this.glow,
    this.opacity = 1,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;

  /// Optional border colour for emphasis.
  final Color? glow;
  final double opacity;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        color: scheme.popover,
        border: Border.all(color: glow ?? scheme.border),
        boxShadow: const [
          BoxShadow(
            color: Color(0x1A000000),
            blurRadius: 12,
            offset: Offset(0, 4),
          ),
        ],
      ),
      child: child,
    );
  }
}

/// App background.
class Backdrop extends StatelessWidget {
  const Backdrop({super.key, this.accent, required this.child});
  final Color? accent;
  final Widget child;

  @override
  Widget build(BuildContext context) =>
      ColoredBox(color: Theme.of(context).colorScheme.background, child: child);
}

/// Icon button with a clear hover state: a muted background appears and the
/// icon switches to the foreground colour.
class HoverIconButton extends StatefulWidget {
  const HoverIconButton({
    super.key,
    required this.icon,
    required this.onPressed,
    this.size = ButtonSize.normal,
    this.selected = false,
    this.tooltip,
  });

  final Widget icon;
  final VoidCallback? onPressed;
  final ButtonSize size;
  final bool selected;
  final String? tooltip;

  @override
  State<HoverIconButton> createState() => _HoverIconButtonState();
}

class _HoverIconButtonState extends State<HoverIconButton> {
  bool _hover = false;

  double get _box => switch (widget.size) {
    ButtonSize.xSmall => 22,
    ButtonSize.small => 30,
    _ => 36,
  };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = widget.onPressed != null;
    final active = enabled && (_hover || widget.selected);
    final button = MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onPressed,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          width: _box,
          height: _box,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(_box / 4),
            color: !enabled
                ? const Color(0x00000000)
                : widget.selected
                ? scheme.foreground.withValues(alpha: _hover ? 0.14 : 0.10)
                : _hover
                ? scheme.foreground.withValues(alpha: 0.08)
                : const Color(0x00000000),
          ),
          child: Center(
            child: IconTheme.merge(
              data: IconThemeData(
                size: _box * 0.5,
                color: !enabled
                    ? scheme.mutedForeground.withValues(alpha: 0.4)
                    : active
                    ? scheme.accentForeground
                    : scheme.mutedForeground,
              ),
              child: widget.icon,
            ),
          ),
        ),
      ),
    );
    final tip = widget.tooltip;
    if (tip == null) return button;
    return Tooltip(
      tooltip: (context) => TooltipContainer(child: Text(tip)),
      child: button,
    );
  }
}

/// A floating menu (used for the app menu, context menus, bookmark folders
/// and password suggestions). Resolves with the chosen value or null.
class MenuEntry<T> {
  const MenuEntry(
    this.label,
    this.value, {
    this.icon,
    this.enabled = true,
    this.shortcut,
  });
  const MenuEntry.divider()
    : label = '',
      value = null,
      icon = null,
      enabled = false,
      shortcut = null;
  final String label;
  final T? value;
  final IconData? icon;
  final bool enabled;
  final String? shortcut;
  bool get isDivider => label.isEmpty;
}

Future<T?> showGlassMenu<T>(
  BuildContext context, {
  required Offset position,
  required List<MenuEntry<T>> entries,
  double width = 240,
}) {
  final completer = Completer<T?>();
  final overlay = Overlay.of(context);
  final size = MediaQuery.sizeOf(context);
  late OverlayEntry entry;
  void done(T? value) {
    if (!completer.isCompleted) completer.complete(value);
    entry.remove();
  }

  final left = position.dx.clamp(8.0, size.width - width - 8);
  final top = position.dy.clamp(8.0, size.height - 80);
  entry = OverlayEntry(
    builder: (context) => Stack(
      children: [
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => done(null),
            onSecondaryTap: () => done(null),
          ),
        ),
        Positioned(
          left: left,
          top: top,
          width: width,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: size.height - top - 12),
            child: Glass(
              padding: const EdgeInsets.all(5),
              opacity: 0.88,
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final e in entries)
                      if (e.isDivider)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 4),
                          child: Divider(),
                        )
                      else
                        GhostButton(
                          size: ButtonSize.small,
                          alignment: Alignment.centerLeft,
                          enabled: e.enabled,
                          leading: e.icon == null
                              ? null
                              : Icon(e.icon, size: 15),
                          trailing: e.shortcut == null
                              ? null
                              : Text(e.shortcut!).xSmall.muted,
                          onPressed: () => done(e.value),
                          child: Text(e.label, overflow: TextOverflow.ellipsis),
                        ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    ),
  );
  overlay.insert(entry);
  return completer.future;
}

/// A floating panel with arbitrary content, closed by tapping outside it or
/// calling `close`.
Future<void> showGlassMenuBuilder(
  BuildContext context, {
  required Offset position,
  required Widget Function(BuildContext context, VoidCallback close) builder,
  double width = 280,
}) {
  final completer = Completer<void>();
  final overlay = Overlay.of(context);
  final size = MediaQuery.sizeOf(context);
  late OverlayEntry entry;
  void close() {
    if (completer.isCompleted) return;
    completer.complete();
    entry.remove();
  }

  final left = position.dx.clamp(8.0, size.width - width - 8);
  final top = position.dy.clamp(8.0, size.height - 80);
  entry = OverlayEntry(
    builder: (context) => Stack(
      children: [
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: close,
            onSecondaryTap: close,
          ),
        ),
        Positioned(
          left: left,
          top: top,
          width: width,
          child: Glass(child: builder(context, close)),
        ),
      ],
    ),
  );
  overlay.insert(entry);
  return completer.future;
}
