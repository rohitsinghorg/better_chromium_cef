/// Data classes for events raised by a [ChromiumController].
library;

/// Console severity (maps Chromium's `LOGSEVERITY_*`).
enum ConsoleLevel { verbose, info, warning, error }

class ConsoleMessage {
  const ConsoleMessage({
    required this.level,
    required this.message,
    required this.source,
    required this.line,
  });

  factory ConsoleMessage.fromEvent(Map<String, dynamic> e) {
    final raw = (e['level'] as num?)?.toInt() ?? 2;
    // LOGSEVERITY_DEFAULT=0, VERBOSE=1, INFO=2, WARNING=3, ERROR=4, FATAL=5.
    final level = switch (raw) {
      <= 1 => ConsoleLevel.verbose,
      2 => ConsoleLevel.info,
      3 => ConsoleLevel.warning,
      _ => ConsoleLevel.error,
    };
    return ConsoleMessage(
      level: level,
      message: e['message'] as String? ?? '',
      source: e['source'] as String? ?? '',
      line: (e['line'] as num?)?.toInt() ?? 0,
    );
  }

  final ConsoleLevel level;
  final String message;
  final String source;
  final int line;

  @override
  String toString() => '[${level.name}] $message ($source:$line)';
}

class LoadError {
  const LoadError({
    required this.url,
    required this.errorCode,
    required this.errorText,
  });
  final String url;

  /// Chromium net error code (negative), e.g. -105 NAME_NOT_RESOLVED.
  final int errorCode;
  final String errorText;

  @override
  String toString() => 'LoadError($errorCode $errorText, $url)';
}

/// Kinds of `window.alert/confirm/prompt` and `beforeunload` dialogs.
enum JsDialogKind { alert, confirm, prompt, beforeUnload }

class JsDialogRequest {
  const JsDialogRequest({
    required this.kind,
    required this.message,
    this.defaultPrompt = '',
    this.originUrl = '',
    this.isReload = false,
  });
  final JsDialogKind kind;
  final String message;
  final String defaultPrompt;
  final String originUrl;
  final bool isReload;
}

class JsDialogResponse {
  const JsDialogResponse({required this.accept, this.text = ''});
  const JsDialogResponse.accept([String text = ''])
    : this(accept: true, text: text);
  const JsDialogResponse.cancel() : this(accept: false);
  final bool accept;
  final String text;
}

/// Where the page asked a new window to open.
enum NewWindowDisposition {
  foregroundTab,
  backgroundTab,
  popup,
  window,
  currentTab,
}

class NewWindowRequest {
  const NewWindowRequest({
    required this.url,
    required this.disposition,
    required this.userGesture,
    this.frameName = '',
  });
  final String url;
  final NewWindowDisposition disposition;
  final bool userGesture;
  final String frameName;
}

enum ContextMenuItemType { command, separator, check, submenu }

class ContextMenuItem {
  const ContextMenuItem({
    required this.type,
    required this.commandId,
    required this.label,
    required this.enabled,
    required this.checked,
    this.children = const [],
  });

  factory ContextMenuItem.fromJson(Map<String, dynamic> j) => ContextMenuItem(
    type: ContextMenuItemType.values.firstWhere(
      (t) => t.name == j['type'],
      orElse: () => ContextMenuItemType.command,
    ),
    commandId: (j['commandId'] as num?)?.toInt() ?? -1,
    label: j['label'] as String? ?? '',
    enabled: j['enabled'] as bool? ?? true,
    checked: j['checked'] as bool? ?? false,
    children: [
      for (final c in (j['items'] as List<dynamic>? ?? const []))
        ContextMenuItem.fromJson(c as Map<String, dynamic>),
    ],
  );

  final ContextMenuItemType type;
  final int commandId;
  final String label;
  final bool enabled;
  final bool checked;
  final List<ContextMenuItem> children;
}

/// A right-click inside the page. Coordinates are logical pixels relative to
/// the [ChromiumView].
class ContextMenuRequest {
  const ContextMenuRequest({
    required this.x,
    required this.y,
    required this.items,
    this.linkUrl = '',
    this.sourceUrl = '',
    this.selectionText = '',
    this.pageUrl = '',
    this.frameUrl = '',
    this.isEditable = false,
  });
  final int x;
  final int y;

  /// Chromium's default menu for this location (Back, Reload, Copy, ...,
  /// plus "Inspect" when enabled). Reply with one of their [ContextMenuItem.commandId]s.
  final List<ContextMenuItem> items;
  final String linkUrl;
  final String sourceUrl;
  final String selectionText;
  final String pageUrl;
  final String frameUrl;
  final bool isEditable;
}

/// Permissions a site may request (bit values match CEF).
abstract final class ChromiumPermission {
  static const arSession = 1 << 0;
  static const cameraPanTiltZoom = 1 << 1;
  static const cameraStream = 1 << 2;
  static const capturedSurfaceControl = 1 << 3;
  static const clipboard = 1 << 4;
  static const topLevelStorageAccess = 1 << 5;
  static const diskQuota = 1 << 6;
  static const localFonts = 1 << 7;
  static const geolocation = 1 << 8;
  static const handTracking = 1 << 9;
  static const identityProvider = 1 << 10;
  static const idleDetection = 1 << 11;
  static const micStream = 1 << 12;
  static const midiSysex = 1 << 13;
  static const multipleDownloads = 1 << 14;
  static const notifications = 1 << 15;
  static const keyboardLock = 1 << 16;
  static const pointerLock = 1 << 17;
  static const protectedMediaIdentifier = 1 << 18;
  static const registerProtocolHandler = 1 << 19;
  static const storageAccess = 1 << 20;
  static const vrSession = 1 << 21;
  static const webAppInstallation = 1 << 22;
  static const windowManagement = 1 << 23;
  static const fileSystemAccess = 1 << 24;
  static const localNetworkAccess = 1 << 25;

  static const Map<int, String> names = {
    arSession: 'AR session',
    cameraPanTiltZoom: 'Camera pan/tilt/zoom',
    cameraStream: 'Camera',
    capturedSurfaceControl: 'Captured surface control',
    clipboard: 'Clipboard',
    topLevelStorageAccess: 'Top-level storage access',
    diskQuota: 'Disk quota',
    localFonts: 'Local fonts',
    geolocation: 'Location',
    handTracking: 'Hand tracking',
    identityProvider: 'Identity provider',
    idleDetection: 'Idle detection',
    micStream: 'Microphone',
    midiSysex: 'MIDI',
    multipleDownloads: 'Multiple downloads',
    notifications: 'Notifications',
    keyboardLock: 'Keyboard lock',
    pointerLock: 'Pointer lock',
    protectedMediaIdentifier: 'Protected content',
    registerProtocolHandler: 'Protocol handler',
    storageAccess: 'Storage access',
    vrSession: 'VR session',
    webAppInstallation: 'App installation',
    windowManagement: 'Window management',
    fileSystemAccess: 'File system',
    localNetworkAccess: 'Local network',
  };

  /// Human readable names of every bit set in [mask].
  static List<String> describe(int mask) => [
    for (final entry in names.entries)
      if (mask & entry.key != 0) entry.value,
  ];
}

/// Media capture bits for [MediaAccessRequest] (match CEF).
abstract final class MediaPermission {
  static const audioCapture = 1 << 0;
  static const videoCapture = 1 << 1;
  static const desktopAudioCapture = 1 << 2;
  static const desktopVideoCapture = 1 << 3;
}

enum PermissionDecision { accept, deny, dismiss }

class PermissionRequest {
  const PermissionRequest({required this.origin, required this.permissions});
  final String origin;

  /// Bit mask of [ChromiumPermission] values.
  final int permissions;
  List<String> get names => ChromiumPermission.describe(permissions);
}

class MediaAccessRequest {
  const MediaAccessRequest({required this.origin, required this.permissions});
  final String origin;

  /// Bit mask of [MediaPermission] values.
  final int permissions;
}

class FindResult {
  const FindResult({
    required this.count,
    required this.activeMatchOrdinal,
    required this.finalUpdate,
  });
  final int count;
  final int activeMatchOrdinal;
  final bool finalUpdate;
}

enum DownloadState { inProgress, complete, canceled, interrupted }

class DownloadItem {
  const DownloadItem({
    required this.id,
    required this.url,
    required this.path,
    required this.suggestedName,
    required this.receivedBytes,
    required this.totalBytes,
    required this.percent,
    required this.currentSpeed,
    required this.state,
  });

  final int id;
  final String url;

  /// Final path on disk (empty until Chromium picked one).
  final String path;
  final String suggestedName;
  final int receivedBytes;

  /// -1 / 0 when unknown.
  final int totalBytes;

  /// 0-100, or -1 when unknown.
  final int percent;

  /// Bytes per second.
  final int currentSpeed;
  final DownloadState state;

  bool get isDone => state != DownloadState.inProgress;

  DownloadItem copyWith({
    String? path,
    int? receivedBytes,
    int? totalBytes,
    int? percent,
    int? currentSpeed,
    DownloadState? state,
  }) => DownloadItem(
    id: id,
    url: url,
    path: path ?? this.path,
    suggestedName: suggestedName,
    receivedBytes: receivedBytes ?? this.receivedBytes,
    totalBytes: totalBytes ?? this.totalBytes,
    percent: percent ?? this.percent,
    currentSpeed: currentSpeed ?? this.currentSpeed,
    state: state ?? this.state,
  );

  @override
  String toString() =>
      'DownloadItem($id, $suggestedName, ${state.name}, '
      '$receivedBytes/$totalBytes)';
}

/// The renderer for a tab died. Reload to recover.
class RenderProcessTerminated {
  const RenderProcessTerminated({
    required this.reason,
    required this.errorCode,
    required this.errorString,
  });

  /// `crashed`, `killed`, `oom` or `abnormal`.
  final String reason;
  final int errorCode;
  final String errorString;
}

/// A Chrome DevTools Protocol event the controller subscribed to.
class CdpEvent {
  const CdpEvent(this.method, this.params, {this.sessionId});
  final String method;
  final Map<String, dynamic> params;

  /// Set when the event comes from a child session, such as a cross-origin
  /// iframe attached with `Target.setAutoAttach` (flatten mode). Null for
  /// the tab itself.
  final String? sessionId;
}

/// A message posted from page JavaScript to a [JavaScriptChannel].
class JavaScriptMessage {
  const JavaScriptMessage({required this.message, required this.origin});
  final String message;

  /// `location.origin` of the frame that posted it.
  final String origin;
}

/// How safe the connection to the current page is.
enum SecurityLevel {
  /// Valid HTTPS: show a lock.
  secure,

  /// Plain HTTP or mixed content: "Not secure".
  insecure,

  /// HTTPS with certificate or other errors: "Dangerous / Not secure".
  broken,

  /// Local or internal pages (file:, data:, about:).
  neutral,

  /// Not known yet (page still loading, or no security info).
  unknown,
}

/// TLS details for a secure connection.
class CertificateInfo {
  const CertificateInfo({
    required this.subject,
    required this.issuer,
    this.validFrom,
    this.validTo,
    this.protocol = '',
    this.cipher = '',
    this.keyExchange = '',
  });

  final String subject;
  final String issuer;
  final DateTime? validFrom;
  final DateTime? validTo;
  final String protocol;
  final String cipher;
  final String keyExchange;
}

/// Security of the visible page (from CDP `Security.visibleSecurityStateChanged`).
class SecurityState {
  const SecurityState(this.level, {this.certificate, this.issues = const []});

  static const unknown = SecurityState(SecurityLevel.unknown);

  factory SecurityState.fromCdp(Map<String, dynamic> params) {
    final visible = params['visibleSecurityState'];
    if (visible is! Map<String, dynamic>) return unknown;
    final level = switch (visible['securityState']) {
      'secure' => SecurityLevel.secure,
      'insecure' => SecurityLevel.insecure,
      'insecure-broken' => SecurityLevel.broken,
      'neutral' || 'info' => SecurityLevel.neutral,
      _ => SecurityLevel.unknown,
    };
    DateTime? time(Object? seconds) => seconds is num && seconds > 0
        ? DateTime.fromMillisecondsSinceEpoch((seconds * 1000).round())
        : null;
    final cert = visible['certificateSecurityState'];
    return SecurityState(
      level,
      certificate: cert is Map<String, dynamic>
          ? CertificateInfo(
              subject: cert['subjectName'] as String? ?? '',
              issuer: cert['issuer'] as String? ?? '',
              validFrom: time(cert['validFrom']),
              validTo: time(cert['validTo']),
              protocol: cert['protocol'] as String? ?? '',
              cipher: cert['cipher'] as String? ?? '',
              keyExchange: cert['keyExchange'] as String? ?? '',
            )
          : null,
      issues: [
        for (final s in visible['securityStateIssueIds'] as List? ?? const [])
          '$s',
      ],
    );
  }

  final SecurityLevel level;
  final CertificateInfo? certificate;

  /// Chromium's reasons when the page is not fully secure (e.g.
  /// `scheme-is-not-cryptographic`, `cert-missing-subject-alt-name`).
  final List<String> issues;
}
