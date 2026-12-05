import 'dart:async';

import '../controller.dart';
import '../events.dart';

/// Tracks the CDP sessions of a tab's cross-origin (out-of-process) iframes.
///
/// Chromium runs cross-origin iframes as separate targets that the tab's own
/// DevTools session cannot see into. `Target.setAutoAttach` in flatten mode
/// attaches to each of them, nested ones included, and every command can
/// then be sent to an iframe with its session id.
class FrameSessions {
  FrameSessions(this.controller);

  final ChromiumController controller;

  static const _events = [
    'Target.attachedToTarget',
    'Target.detachedFromTarget',
  ];

  final Map<String, String> _sessionByFrame = {};
  final Map<String, String> _frameBySession = {};
  StreamSubscription<CdpEvent>? _sub;
  Future<void>? _started;

  /// Session id for each attached cross-origin iframe, by frame id.
  Map<String, String> get sessions => Map.unmodifiable(_sessionByFrame);

  /// Starts auto-attaching. Safe to call repeatedly.
  Future<void> start() => _started ??= _start().catchError((Object e) {
    // Let a later call try again.
    _started = null;
    _sub?.cancel();
    _sub = null;
    throw e;
  });

  Future<void> _start() async {
    _sub = controller.onCdpEvent.listen(_onEvent);
    await controller.subscribeCdpEvents(_events);
    await _autoAttach(null);
  }

  Future<void> _autoAttach(String? sessionId) => controller.callCdp(
    'Target.setAutoAttach',
    {'autoAttach': true, 'waitForDebuggerOnStart': false, 'flatten': true},
    sessionId,
  );

  void _onEvent(CdpEvent e) {
    switch (e.method) {
      case 'Target.attachedToTarget':
        final session = e.params['sessionId'] as String?;
        final info = e.params['targetInfo'] as Map<String, dynamic>?;
        if (session == null || info == null || info['type'] != 'iframe') {
          return;
        }
        // For iframe targets the target id is the frame id.
        final frameId = info['targetId'] as String;
        _sessionByFrame[frameId] = session;
        _frameBySession[session] = frameId;
        // Nested cross-origin iframes are attached through their parent.
        _autoAttach(session).catchError((_) => null);
      case 'Target.detachedFromTarget':
        final session = e.params['sessionId'] as String?;
        final frameId = _frameBySession.remove(session);
        if (frameId != null && _sessionByFrame[frameId] == session) {
          _sessionByFrame.remove(frameId);
        }
    }
  }

  Future<void> dispose() async {
    await _sub?.cancel();
    _sub = null;
    if (_started != null && !controller.isClosed) {
      await controller.unsubscribeCdpEvents(_events).catchError((_) {});
    }
    _started = null;
  }
}
