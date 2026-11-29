import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import '../spaces/space.dart';

/// Built-in glyphs for the agent cursor and the take-control button.
enum AgentCursorStyle { arrow, pointer, crosshair, dot, sparkle }

/// State passed to [AgentOverlayStyle.buttonBuilder].
class AgentControlState {
  const AgentControlState({
    required this.space,
    required this.agentInControl,
    required this.needsAttention,
    required this.onTakeControl,
    required this.onReturnToAgent,
  });

  final BrowserSpace space;

  /// The agent is driving; the user can take control.
  final bool agentInControl;

  /// The agent handed off ([BrowserSpace.attentionReason] says why).
  final bool needsAttention;
  final VoidCallback onTakeControl;
  final VoidCallback onReturnToAgent;
}

/// Look and behaviour of [AgentOverlay]. Every part can be turned off or
/// replaced.
class AgentOverlayStyle {
  const AgentOverlayStyle({
    this.accent = const Color(0xFF8B5CF6),
    this.foreground = const Color(0xFFFFFFFF),
    this.cursor = AgentCursorStyle.arrow,
    this.buttonIcon,
    this.cursorBuilder,
    this.buttonBuilder,
    this.buttonAlignment = Alignment.topCenter,
    this.buttonPadding = const EdgeInsets.all(14),
    this.takeControlLabel = 'Take control',
    this.returnLabel = 'Return to agent',
    this.agentName = 'Agent',
    this.showBorder = true,
    this.showCursor = true,
    this.showButton = true,
    this.blockInputWhileAgentDrives = true,
  });

  /// Glow, cursor and button colour.
  final Color accent;
  final Color foreground;

  /// Default glyph for the agent cursor and the button icon.
  final AgentCursorStyle cursor;

  /// Replaces the button icon (defaults to the [cursor] glyph).
  final Widget? buttonIcon;

  /// Replaces the agent cursor entirely.
  final Widget Function(BuildContext context, AgentPointer pointer)?
  cursorBuilder;

  /// Replaces the floating button entirely.
  final Widget Function(BuildContext context, AgentControlState state)?
  buttonBuilder;

  /// Where the floating button sits on top of the page.
  final Alignment buttonAlignment;
  final EdgeInsets buttonPadding;
  final String takeControlLabel;
  final String returnLabel;
  final String agentName;

  /// Animated glow around the page while the agent drives.
  final bool showBorder;

  /// The agent's virtual mouse pointer, moving to every click/hover.
  final bool showCursor;
  final bool showButton;

  /// Swallow the user's clicks/keys on the page while the agent drives, so
  /// the two don't fight. The floating button stays usable.
  final bool blockInputWhileAgentDrives;

  AgentOverlayStyle copyWith({
    Color? accent,
    AgentCursorStyle? cursor,
    Alignment? buttonAlignment,
    bool? showBorder,
    bool? showCursor,
    bool? showButton,
    bool? blockInputWhileAgentDrives,
  }) => AgentOverlayStyle(
    accent: accent ?? this.accent,
    foreground: foreground,
    cursor: cursor ?? this.cursor,
    buttonIcon: buttonIcon,
    cursorBuilder: cursorBuilder,
    buttonBuilder: buttonBuilder,
    buttonAlignment: buttonAlignment ?? this.buttonAlignment,
    buttonPadding: buttonPadding,
    takeControlLabel: takeControlLabel,
    returnLabel: returnLabel,
    agentName: agentName,
    showBorder: showBorder ?? this.showBorder,
    showCursor: showCursor ?? this.showCursor,
    showButton: showButton ?? this.showButton,
    blockInputWhileAgentDrives:
        blockInputWhileAgentDrives ?? this.blockInputWhileAgentDrives,
  );
}

/// Draws agent activity on top of a tab without changing its layout: a
/// glowing frame, the agent's cursor, and a floating "Take control" /
/// "Return to agent" button.
///
/// ```dart
/// AgentOverlay(
///   tab: tab,
///   style: const AgentOverlayStyle(cursor: AgentCursorStyle.sparkle),
///   child: ChromiumView(controller: tab.controller),
/// )
/// ```
class AgentOverlay extends StatefulWidget {
  const AgentOverlay({
    super.key,
    required this.tab,
    required this.child,
    this.style = const AgentOverlayStyle(),
  });

  final BrowserTab tab;
  final Widget child;
  final AgentOverlayStyle style;

  @override
  State<AgentOverlay> createState() => _AgentOverlayState();
}

class _AgentOverlayState extends State<AgentOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1800),
  );

  BrowserSpace get _space => widget.tab.space;

  @override
  void initState() {
    super.initState();
    _space.addListener(_changed);
    _syncPulse();
  }

  @override
  void didUpdateWidget(AgentOverlay old) {
    super.didUpdateWidget(old);
    if (old.tab.space != widget.tab.space) {
      old.tab.space.removeListener(_changed);
      widget.tab.space.addListener(_changed);
    }
    _syncPulse();
  }

  @override
  void dispose() {
    _space.removeListener(_changed);
    _pulse.dispose();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    setState(_syncPulse);
  }

  bool get _agentDriving =>
      _space.control == SpaceControl.agent &&
      _space.status == SpaceStatus.running &&
      (_space.createdBy == TabOwner.agent ||
          widget.tab.owner == TabOwner.agent);

  bool get _userHolding =>
      _space.control == SpaceControl.user &&
      (_space.status == SpaceStatus.needsAttention ||
          (_space.userInvolved && _space.status == SpaceStatus.running));

  void _syncPulse() {
    final animate = _agentDriving && widget.style.showBorder;
    if (animate && !_pulse.isAnimating) {
      _pulse.repeat(reverse: true);
    } else if (!animate && _pulse.isAnimating) {
      _pulse.stop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final style = widget.style;
    final driving = _agentDriving;
    final holding = _userHolding;
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        if (driving && style.blockInputWhileAgentDrives)
          const Positioned.fill(child: AbsorbPointer()),
        if (driving && style.showBorder)
          Positioned.fill(
            child: IgnorePointer(
              child: AnimatedBuilder(
                animation: _pulse,
                builder: (context, _) => CustomPaint(
                  painter: _GlowFramePainter(style.accent, _pulse.value),
                ),
              ),
            ),
          ),
        if (driving && style.showCursor)
          Positioned.fill(
            child: IgnorePointer(
              child: ValueListenableBuilder<AgentPointer?>(
                valueListenable: widget.tab.agentPointer,
                builder: (context, pointer, _) => pointer == null
                    ? const SizedBox.shrink()
                    : _AgentCursorLayer(pointer: pointer, style: style),
              ),
            ),
          ),
        if (style.showButton && (driving || holding))
          Align(
            alignment: style.buttonAlignment,
            child: Padding(
              padding: style.buttonPadding,
              child: _button(context, driving, holding),
            ),
          ),
      ],
    );
  }

  Widget _button(BuildContext context, bool driving, bool holding) {
    final style = widget.style;
    final state = AgentControlState(
      space: _space,
      agentInControl: driving,
      needsAttention: _space.status == SpaceStatus.needsAttention,
      onTakeControl: _space.takeOver,
      onReturnToAgent: _space.returnToAgent,
    );
    final custom = style.buttonBuilder;
    if (custom != null) return custom(context, state);
    final icon =
        style.buttonIcon ??
        AgentCursorGlyph(
          style: style.cursor,
          color: style.foreground,
          size: 16,
        );
    final reason = _space.attentionReason;
    return _GlassPill(
      accent: style.accent,
      onTap: driving ? _space.takeOver : _space.returnToAgent,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (driving)
            AnimatedBuilder(
              animation: _pulse,
              builder: (context, child) =>
                  Opacity(opacity: 0.55 + 0.45 * _pulse.value, child: child),
              child: _Dot(color: style.accent),
            ),
          if (driving) const SizedBox(width: 8),
          icon,
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              driving
                  ? '${style.agentName} is browsing · ${style.takeControlLabel}'
                  : (state.needsAttention && reason != null && reason.isNotEmpty
                        ? '$reason · ${style.returnLabel}'
                        : style.returnLabel),
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: style.foreground,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.2,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _AgentCursorLayer extends StatelessWidget {
  const _AgentCursorLayer({required this.pointer, required this.style});
  final AgentPointer pointer;
  final AgentOverlayStyle style;

  @override
  Widget build(BuildContext context) {
    final custom = style.cursorBuilder;
    return Stack(
      children: [
        AnimatedPositioned(
          duration: const Duration(milliseconds: 380),
          curve: Curves.easeOutCubic,
          left: pointer.position.dx - 4,
          top: pointer.position.dy - 2,
          child: custom != null
              ? custom(context, pointer)
              : _DefaultAgentCursor(pointer: pointer, style: style),
        ),
      ],
    );
  }
}

class _DefaultAgentCursor extends StatelessWidget {
  const _DefaultAgentCursor({required this.pointer, required this.style});
  final AgentPointer pointer;
  final AgentOverlayStyle style;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 120,
      height: 48,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          // Click ripple, restarted on every press.
          if (pointer.pressed)
            Positioned(
              left: -14,
              top: -16,
              child: TweenAnimationBuilder<double>(
                key: ValueKey(pointer.at),
                tween: Tween(begin: 0, end: 1),
                duration: const Duration(milliseconds: 600),
                builder: (context, t, _) => Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: style.accent.withValues(alpha: 1 - t),
                      width: 2,
                    ),
                  ),
                  transform: Matrix4.diagonal3Values(0.4 + t, 0.4 + t, 1),
                  transformAlignment: Alignment.center,
                ),
              ),
            ),
          AgentCursorGlyph(
            style: style.cursor,
            color: style.accent,
            outline: style.foreground,
            size: 22,
          ),
          Positioned(
            left: 20,
            top: 18,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: style.accent,
                borderRadius: BorderRadius.circular(8),
                boxShadow: [
                  BoxShadow(
                    color: style.accent.withValues(alpha: 0.5),
                    blurRadius: 10,
                  ),
                ],
              ),
              child: Text(
                style.agentName,
                style: TextStyle(
                  color: style.foreground,
                  fontSize: 10.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A cursor glyph, usable as an icon anywhere.
class AgentCursorGlyph extends StatelessWidget {
  const AgentCursorGlyph({
    super.key,
    required this.style,
    required this.color,
    this.outline,
    this.size = 18,
  });

  final AgentCursorStyle style;
  final Color color;
  final Color? outline;
  final double size;

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: Size.square(size),
    painter: _CursorPainter(style, color, outline),
  );
}

class _CursorPainter extends CustomPainter {
  _CursorPainter(this.style, this.color, this.outline);
  final AgentCursorStyle style;
  final Color color;
  final Color? outline;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width;
    final fill = Paint()..color = color;
    final stroke = Paint()
      ..color = outline ?? const Color(0x00000000)
      ..style = PaintingStyle.stroke
      ..strokeWidth = s * 0.07
      ..strokeJoin = StrokeJoin.round;
    switch (style) {
      case AgentCursorStyle.arrow:
        final path = Path()
          ..moveTo(s * 0.12, s * 0.05)
          ..lineTo(s * 0.12, s * 0.82)
          ..lineTo(s * 0.33, s * 0.62)
          ..lineTo(s * 0.48, s * 0.95)
          ..lineTo(s * 0.62, s * 0.88)
          ..lineTo(s * 0.47, s * 0.56)
          ..lineTo(s * 0.78, s * 0.56)
          ..close();
        canvas.drawPath(path, fill);
        if (outline != null) canvas.drawPath(path, stroke);
      case AgentCursorStyle.pointer:
        final path = Path()
          ..addRRect(
            RRect.fromLTRBR(
              s * 0.36,
              s * 0.04,
              s * 0.54,
              s * 0.6,
              Radius.circular(s * 0.09),
            ),
          )
          ..addRRect(
            RRect.fromLTRBR(
              s * 0.2,
              s * 0.42,
              s * 0.86,
              s * 0.96,
              Radius.circular(s * 0.2),
            ),
          );
        canvas.drawPath(path, fill);
        if (outline != null) canvas.drawPath(path, stroke);
      case AgentCursorStyle.crosshair:
        final line = Paint()
          ..color = color
          ..strokeWidth = s * 0.1
          ..strokeCap = StrokeCap.round;
        final c = Offset(s / 2, s / 2);
        canvas.drawLine(
          Offset(s * 0.5, s * 0.05),
          Offset(s * 0.5, s * 0.35),
          line,
        );
        canvas.drawLine(
          Offset(s * 0.5, s * 0.65),
          Offset(s * 0.5, s * 0.95),
          line,
        );
        canvas.drawLine(
          Offset(s * 0.05, s * 0.5),
          Offset(s * 0.35, s * 0.5),
          line,
        );
        canvas.drawLine(
          Offset(s * 0.65, s * 0.5),
          Offset(s * 0.95, s * 0.5),
          line,
        );
        canvas.drawCircle(c, s * 0.06, fill);
      case AgentCursorStyle.dot:
        final c = Offset(s / 2, s / 2);
        canvas.drawCircle(
          c,
          s * 0.48,
          Paint()..color = color.withValues(alpha: 0.25),
        );
        canvas.drawCircle(c, s * 0.24, fill);
        if (outline != null) canvas.drawCircle(c, s * 0.24, stroke);
      case AgentCursorStyle.sparkle:
        final path = Path();
        const points = 4;
        for (var i = 0; i < points * 2; i++) {
          final r = i.isEven ? s * 0.5 : s * 0.14;
          final a = -math.pi / 2 + i * math.pi / points;
          final p = Offset(s / 2 + r * math.cos(a), s / 2 + r * math.sin(a));
          i == 0 ? path.moveTo(p.dx, p.dy) : path.lineTo(p.dx, p.dy);
        }
        path.close();
        canvas.drawPath(path, fill);
        if (outline != null) canvas.drawPath(path, stroke);
    }
  }

  @override
  bool shouldRepaint(_CursorPainter old) =>
      old.style != style || old.color != color || old.outline != outline;
}

class _GlowFramePainter extends CustomPainter {
  _GlowFramePainter(this.color, this.t);
  final Color color;
  final double t;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final glow = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 10
      ..maskFilter = MaskFilter.blur(BlurStyle.normal, 10 + 6 * t)
      ..color = color.withValues(alpha: 0.35 + 0.35 * t);
    canvas.drawRect(rect.deflate(2), glow);
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..shader = ui.Gradient.linear(
        rect.topLeft,
        rect.bottomRight,
        [color, color.withValues(alpha: 0.4), color],
        [0, 0.5 + 0.3 * (t - 0.5), 1],
      );
    canvas.drawRect(rect.deflate(1), line);
  }

  @override
  bool shouldRepaint(_GlowFramePainter old) => old.t != t || old.color != color;
}

class _GlassPill extends StatefulWidget {
  const _GlassPill({
    required this.accent,
    required this.onTap,
    required this.child,
  });
  final Color accent;
  final VoidCallback onTap;
  final Widget child;

  @override
  State<_GlassPill> createState() => _GlassPillState();
}

class _GlassPillState extends State<_GlassPill> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(999);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedScale(
          scale: _hover ? 1.04 : 1,
          duration: const Duration(milliseconds: 140),
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: radius,
              boxShadow: [
                BoxShadow(
                  color: widget.accent.withValues(alpha: _hover ? 0.55 : 0.35),
                  blurRadius: _hover ? 28 : 18,
                ),
              ],
            ),
            child: ClipRRect(
              borderRadius: radius,
              child: BackdropFilter(
                filter: ui.ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                child: Container(
                  constraints: const BoxConstraints(maxWidth: 520),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: radius,
                    color: const Color(0xFF0B0B12).withValues(alpha: 0.62),
                    border: Border.all(
                      color: widget.accent.withValues(alpha: 0.7),
                    ),
                  ),
                  child: widget.child,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Dot extends StatelessWidget {
  const _Dot({required this.color});
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    width: 8,
    height: 8,
    decoration: BoxDecoration(
      color: color,
      shape: BoxShape.circle,
      boxShadow: [BoxShadow(color: color, blurRadius: 8)],
    ),
  );
}
