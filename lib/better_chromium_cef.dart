/// Chromium (CEF) browser engine for Flutter desktop (macOS and Windows).
///
/// - [BetterChromium]: engine lifecycle and settings.
/// - [BrowserProfile]: isolated cookies, storage, logins and proxy.
/// - [ChromiumController] + [ChromiumView]: one off-screen rendered tab.
/// - [SpaceManager] / [BrowserSpace] / [BrowserTab]: user and agent spaces.
/// - [AgentBrowser] / [AgentTask] / [AgentPage]: automation with page
///   snapshots, trusted input and human hand-off.
library;

export 'src/agent/agent.dart';
export 'src/agent/agent_kit.dart';
export 'src/agent/agent_server.dart';
export 'src/agent/agent_tools.dart';
export 'src/better_chromium.dart';
export 'src/controller.dart';
export 'src/cookies.dart';
export 'src/data/browser_data.dart';
export 'src/data/default_browser.dart';
export 'src/data/passwords.dart';
export 'src/data/preferences.dart';
export 'src/events.dart';
export 'src/keys.dart' show DomKey, CdpModifiers, CefEventFlags, domKeyForName;
export 'src/native_bridge.dart' show ChromiumException;
export 'src/profile.dart';
export 'src/spaces/space.dart';
export 'src/view.dart';
export 'src/widgets/agent_overlay.dart';
