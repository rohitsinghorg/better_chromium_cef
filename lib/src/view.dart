import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

import 'controller.dart';
import 'keys.dart';

/// Displays a [ChromiumController]'s tab and forwards mouse, trackpad and
/// keyboard input to it.
///
/// Creates the native browser on first layout, sized to the widget.
class ChromiumView extends StatefulWidget {
  const ChromiumView({
    super.key,
    required this.controller,
    this.focusNode,
    this.autofocus = false,
    this.placeholder,
    this.filterQuality = FilterQuality.low,
    this.ignoreKey,
  });

  final ChromiumController controller;
  final FocusNode? focusNode;
  final bool autofocus;

  /// Shown until the first frame is available.
  final Widget? placeholder;
  final FilterQuality filterQuality;

  /// Return true for key events the page must not receive (e.g. the app's
  /// own shortcuts); they continue up the focus tree instead.
  final bool Function(KeyEvent event)? ignoreKey;

  @override
  State<ChromiumView> createState() => _ChromiumViewState();
}

class _ChromiumViewState extends State<ChromiumView> {
  FocusNode? _ownFocusNode;
  FocusNode get _focusNode =>
      widget.focusNode ??
      (_ownFocusNode ??= FocusNode(debugLabel: 'ChromiumView'));

  int _buttons = 0;
  Duration _lastDownTime = Duration.zero;
  Offset _lastDownPosition = Offset.zero;
  int _clickCount = 0;
  Offset _lastPan = Offset.zero;

  ChromiumController get _c => widget.controller;

  @override
  void initState() {
    super.initState();
    _c.addListener(_onChanged);
    _c.setVisible(true);
  }

  @override
  void didUpdateWidget(ChromiumView old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.removeListener(_onChanged);
      if (!old.controller.isClosed) old.controller.setVisible(false);
      widget.controller.addListener(_onChanged);
      widget.controller.setVisible(true);
    }
  }

  @override
  void dispose() {
    _c.removeListener(_onChanged);
    if (!_c.isClosed) _c.setVisible(false);
    _ownFocusNode?.dispose();
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  int _buttonIndex(int buttons) {
    if (buttons & kSecondaryMouseButton != 0) return 2;
    if (buttons & kMiddleMouseButton != 0) return 1;
    return 0;
  }

  int _buttonFlags(int buttons) =>
      (buttons & kPrimaryMouseButton != 0 ? CefEventFlags.leftButton : 0) |
      (buttons & kMiddleMouseButton != 0 ? CefEventFlags.middleButton : 0) |
      (buttons & kSecondaryMouseButton != 0 ? CefEventFlags.rightButton : 0);

  void _onDown(PointerDownEvent e) {
    _focusNode.requestFocus();
    final sameSpot = (e.localPosition - _lastDownPosition).distance < 5;
    final quick =
        e.timeStamp - _lastDownTime < const Duration(milliseconds: 500);
    _clickCount = sameSpot && quick ? (_clickCount % 3) + 1 : 1;
    _lastDownTime = e.timeStamp;
    _lastDownPosition = e.localPosition;
    _buttons = e.buttons;
    _c.sendMouseEvent(
      kind: 'down',
      position: e.localPosition,
      button: _buttonIndex(e.buttons),
      clickCount: _clickCount,
      modifiers: currentCefModifiers() | _buttonFlags(e.buttons),
    );
  }

  void _onUp(PointerUpEvent e) {
    _c.sendMouseEvent(
      kind: 'up',
      position: e.localPosition,
      button: _buttonIndex(_buttons),
      clickCount: _clickCount,
      modifiers: currentCefModifiers(),
    );
    _buttons = 0;
  }

  void _onMove(PointerEvent e) {
    _c.sendMouseEvent(
      kind: 'move',
      position: e.localPosition,
      modifiers: currentCefModifiers() | _buttonFlags(e.buttons),
    );
  }

  void _onSignal(PointerSignalEvent e) {
    if (e is PointerScrollEvent) {
      // Flutter: positive dy scrolls down. Chromium: positive delta scrolls up.
      _c.sendMouseEvent(
        kind: 'wheel',
        position: e.localPosition,
        modifiers: currentCefModifiers(),
        delta: -e.scrollDelta,
      );
    }
  }

  void _onPanZoomStart(PointerPanZoomStartEvent e) => _lastPan = Offset.zero;

  void _onPanZoomUpdate(PointerPanZoomUpdateEvent e) {
    // Trackpad two-finger scroll.
    final delta = e.pan - _lastPan;
    _lastPan = e.pan;
    if (delta == Offset.zero) return;
    _c.sendMouseEvent(
      kind: 'wheel',
      position: e.localPosition,
      modifiers: currentCefModifiers() | CefEventFlags.precisionScrollingDelta,
      delta: delta,
    );
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) =>
      widget.ignoreKey?.call(event) == true
      ? KeyEventResult.ignored
      : _c.handleKeyEvent(event)
      ? KeyEventResult.handled
      : KeyEventResult.ignored;

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        if (size.isFinite && !size.isEmpty) {
          if (!_c.isCreated) {
            _c
                .ensureCreated(size: size, devicePixelRatio: dpr)
                .catchError((_) {});
          } else {
            _c.resize(size, dpr);
          }
        }
        final textureId = _c.textureId;
        final content = textureId == null
            ? (widget.placeholder ?? const SizedBox.expand())
            : Texture(
                textureId: textureId,
                filterQuality: widget.filterQuality,
              );
        return Focus(
          focusNode: _focusNode,
          autofocus: widget.autofocus,
          onFocusChange: _c.setFocused,
          onKeyEvent: _onKey,
          child: MouseRegion(
            cursor: _c.cursor,
            onExit: (e) => _c.sendMouseEvent(
              kind: 'leave',
              position: e.localPosition,
              modifiers: currentCefModifiers(),
            ),
            child: Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: _onDown,
              onPointerUp: _onUp,
              onPointerMove: _onMove,
              onPointerHover: _onMove,
              onPointerSignal: _onSignal,
              onPointerPanZoomStart: _onPanZoomStart,
              onPointerPanZoomUpdate: _onPanZoomUpdate,
              child: SizedBox.expand(child: content),
            ),
          ),
        );
      },
    );
  }
}
