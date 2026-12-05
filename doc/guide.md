# better_chromium_cef — setup and API guide

The [README](../README.md) gives the overview. This guide covers setup per platform and every API in detail.

A real Chromium browser engine for Flutter desktop, built directly on the
[Chromium Embedded Framework](https://bitbucket.org/chromiumembedded/cef)
(CEF 158.0.6 / Chromium 158.0.8127.89). Pages render off-screen into Flutter
textures, so tabs are ordinary widgets you can lay out, clip and overlay.

It covers the building blocks of an agent-ready browser:

| Area | What you get |
| --- | --- |
| Tabs | `ChromiumController` + `ChromiumView`: navigation, JS evaluate, JS channels, user scripts, raw CDP, DevTools, find, zoom, mute, PDF, screenshots, downloads, dialogs, context menus, permissions, popups, crash recovery |
| Profiles | `BrowserProfile`: isolated cookies/storage/logins, incognito, per-profile proxy, cookie manager |
| Spaces | `SpaceManager` / `BrowserSpace` / `BrowserTab`: user and agent spaces, status (idle / running / needs attention / done), pin, reorder, move tabs, save and restore |
| Agents | `AgentBrowser` / `AgentTask` / `AgentPage`: page snapshots with `@refs`, trusted clicks and typing, fill/select/upload, in-page `fetch`, waits, downloads, hand-off to the human, idle timeout, cookie-read guard |
| Agent overlay | `AgentOverlay`: glowing frame, live agent cursor, floating Take control / Return to agent button drawn *on top of* the page (no layout shift); icons, position and every part customizable |
| Browser data | `BrowserData`: history (auto-recorded, searchable, address-bar suggestions), bookmarks (bar, folders, Chrome import), settings; SQLite shared by all windows |
| Passwords | `PasswordManager`: save/update prompts on login, autofill on focus, stored in the macOS Keychain / Windows Credential Manager |
| Desktop | multiple windows, `DefaultBrowser` registration + OS-opened URLs, single instance on Windows, optional H.264/AAC build pipeline |

Platforms: **macOS 13+** (Apple Silicon and Intel) and **Windows 10+ (x64)**.

## Install

```yaml
dependencies:
  better_chromium_cef: ^0.3.0
```

The first native build downloads the pinned CEF "minimal" distribution
(~150 MB), verifies its SHA-1 and caches it:
`~/Library/Caches/better_chromium_cef` on macOS,
`%LOCALAPPDATA%\better_chromium_cef` on Windows. Set
`BETTER_CHROMIUM_CEF_CACHE` to move the cache, or
`BETTER_CHROMIUM_CEF_DIST_arm64` / `_x86_64` / `_x64` to use an
already-extracted distribution.

### macOS

Requires Xcode, CocoaPods and CMake (`brew install cmake`).

1. **Podfile** (`macos/Podfile`): set the platform and add the hook.

   ```ruby
   platform :osx, '13.0'

   post_install do |installer|
     installer.pods_project.targets.each do |target|
       flutter_additional_macos_build_settings(target)
     end
     require File.expand_path(
       'Flutter/ephemeral/.symlinks/plugins/better_chromium_cef/macos/better_chromium_cef.rb',
       __dir__)
     BetterChromiumCef.post_install(installer)
   end
   ```

   The hook adds a build phase that embeds `Chromium Embedded Framework.framework`
   and the five `<App> Helper*.app` sub-process bundles, signs them with your
   signing identity, and raises the Runner deployment target to 13.0.

2. **Entitlements** (`DebugProfile.entitlements` and `Release.entitlements`):
   CEF cannot run inside the App Sandbox.

   ```xml
   <key>com.apple.security.app-sandbox</key>
   <false/>
   <key>com.apple.security.network.client</key>
   <true/>
   ```

No changes to `AppDelegate.swift`, `MainFlutterWindow.swift` or `Info.plist`
are needed: the plugin installs CEF's `NSApplication` protocol at runtime.

Release builds are universal by default and fetch both architectures. Set
`ARCHS = arm64` on the Runner target for a smaller single-architecture app.
With the hardened runtime enabled, helpers are signed with JIT entitlements
(`macos/scripts/helper.entitlements`).

3. **Default browser** (optional): declare the web URL schemes in
   `macos/Runner/Info.plist` so `DefaultBrowser.request()` can register the app:

   ```xml
   <key>CFBundleURLTypes</key>
   <array><dict>
     <key>CFBundleURLName</key><string>Web site URL</string>
     <key>CFBundleURLSchemes</key><array><string>http</string><string>https</string></array>
   </dict></array>
   ```

### Windows

Requires Visual Studio 2022 with the C++ desktop workload (CMake 3.18+).
**No runner changes are needed.** CEF sub-processes run
`better_chromium_cef_helper.exe`, which is built and bundled next to your
`.exe` together with `libcef.dll`, resources and locales.

## Quick start

```dart
import 'package:better_chromium_cef/better_chromium_cef.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await BetterChromium.initialize();
  runApp(const MyApp());
}

class _BrowserPageState extends State<BrowserPage> {
  late final controller = ChromiumController(initialUrl: 'https://flutter.dev');

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ChromiumView(controller: controller);
}
```

### Profiles, proxies and cookies

```dart
final work = await BrowserProfile.open('work',
    proxy: const ProxyConfig.fixed('socks5://127.0.0.1:1080'));
final private = await BrowserProfile.incognito();

final tab = ChromiumController(profile: work, initialUrl: 'https://example.com');

await work.cookies.setCookie('https://example.com',
    Cookie(name: 'theme', value: 'dark', expires: DateTime.utc(2027)));
final cookies = await work.cookies.getCookies(url: 'https://example.com');
```

Profiles live in `<rootCachePath>/profile-<id>`. A profile is the isolation
boundary. Spaces on the same profile share logins.

### VPNs and the system network

The browser uses the operating system's network as-is, so a desktop VPN
applies to every tab without any configuration:

* **No proxy override.** Profiles use the OS proxy settings, including a
  VPN's PAC file, unless you pass a `ProxyConfig`.
* **OS DNS resolver.** Chromium's built-in DNS client is turned off, so VPN
  split DNS and internal host names resolve exactly as in other apps.
* **Secure DNS off.** Lookups go to the system's (VPN's) DNS servers instead
  of a third-party DNS-over-HTTPS resolver.
* **WebRTC on the default route only.** With a VPN, that is the tunnel, so
  calls don't reveal the real network's addresses.

```dart
await BetterChromium.initialize(const BetterChromiumSettings(
  network: NetworkSettings(
    useSystemResolver: true,                    // defaults shown
    secureDns: SecureDnsMode.off,
    webRtcIpPolicy: WebRtcIpPolicy.defaultRouteOnly,
  ),
));
```

`BetterChromium.setGlobalPreference` / `BrowserProfile.setPreference` set any
other Chromium preference.

### JavaScript

```dart
final title = await controller.evaluateJavaScript('document.title');

await controller.addJavaScriptChannel(JavaScriptChannel(
  name: 'AppBridge',
  allowedOrigins: {'https://example.com'},
  onMessageReceived: (m) => print('${m.origin}: ${m.message}'),
));
// In the page: AppBridge.postMessage('hello');

await controller.addUserScript('console.log("runs before page scripts")');
final metrics = await controller.callCdp('Performance.getMetrics');
```

### Spaces

```dart
final spaces = SpaceManager();
final research = await spaces.createSpace(name: 'Research', initialUrl: 'https://arxiv.org');
research.newTab(url: 'https://scholar.google.com');
research.setPinned(true);
await spaces.saveTo(File('session.json'));   // restoreFrom() later
```

### Agents

An agent works in its own space while the user keeps browsing.

```dart
final agent = AgentBrowser(spaces);
final task = await agent.taskSpace('price-check');
final page = await task.page('p1', url: 'https://www.google.com');

final snap = await page.snapshot();
print(snap);
// page "Google" https://www.google.com/
// @1 link "About" -> https://about.google/...
// @5 button "Google apps"
// @8 combobox "Search" value=""
// @12 button "Google Search"

await page.fill('@8', 'flutter chromium');   // or 'text=...' or a CSS selector
await page.press('Enter');
await page.waitForLoad();

// Find one element without a full snapshot (page and all iframes):
final buy = await page.find(role: 'button', name: 'Buy now');
await page.click(buy.first.ref);
await page.click('role=link[name="Next page"]');   // or act on it directly

await task.handOff('Please sign in, then press "Return to agent".');
await task.finish(keep: ['p1']);   // closes other agent tabs, hands p1 to the user
```

Snapshots come from Chromium's accessibility tree, so roles and names are
the ones the browser computes: implicit ARIA roles, `aria-labelledby`
names, closed shadow roots and `aria-hidden` content are all handled.
Cross-origin iframes (payment forms, embeds) are included and can be
clicked and filled like the rest of the page. Elements with only a pointer
cursor (clickable `<div>` cards) show up as `clickable`. If the tree has
no interactive elements (canvas apps), the snapshot falls back to the
page-JavaScript outline; `snapshot(source: SnapshotSource.dom)` asks for it
directly.

Rules that hold for agents:

* Input goes through CDP `Input.*`, so pages receive trusted events.
* Agent tabs are muted. Their dialogs are auto-answered and permissions denied.
* Agents can close only tabs they opened, and delete only profiles they created.
* `page.cdp('Network.getCookies' | 'Network.getAllCookies' | 'Storage.getCookies')`
  is blocked unless `BetterChromiumSettings.allowAgentCookieReads` is true.
* When the user takes over (`space.takeOver()`), agent commands wait until
  `space.returnToAgent()`.
* Agent spaces idle for 30 minutes are closed, unless they are pinned, user
  created, or the user was involved.

### Agent overlay

Wrap a tab's view to show agent activity on top of the page. The layout
never changes: everything is drawn in an overlay.

```dart
AgentOverlay(
  tab: tab,
  style: const AgentOverlayStyle(
    accent: Color(0xFF22D3EE),
    cursor: AgentCursorStyle.sparkle,          // arrow, pointer, crosshair, dot, sparkle
    buttonAlignment: Alignment.bottomRight,
    takeControlLabel: 'Take control',
    showBorder: true,                          // pulsing glow while the agent drives
    showCursor: true,                          // agent cursor + click ripples
    blockInputWhileAgentDrives: true,
  ),
  child: ChromiumView(controller: tab.controller),
)
```

`buttonIcon`, `cursorBuilder` and `buttonBuilder` replace the icon, the agent
cursor or the whole button with your own widgets. `AgentCursorGlyph` draws the
built-in glyphs anywhere, for example in a settings picker.

### External agents (MCP, CLI, function calling)

One tool set (`AgentTools`: `page_goto`, `page_snapshot`, `page_find`, `page_click`,
`page_fill`, `page_press`, `page_screenshot`, `task_hand_off`,
`task_finish` and more) is available three ways:

```dart
final tools = AgentTools(AgentBrowser(spaces));

// 1. MCP + REST on 127.0.0.1 (token protected, web pages refused)
final server = await AgentServer.start(tools);
await server.installAgentKit();   // ~/.better_chromium_cef: agent.json, bcef, bcef.ps1, SKILL.md

// 2. In-process function calling (local or hosted models)
final openAiTools = AgentTools.openAiTools;        // or AgentTools.anthropicTools
final result = await tools.call('page_snapshot', {}); // result.asText / result.toMcp()
```

Connecting an agent (the `bcef` bridge reads the token itself, so configs
contain no secrets):

| Agent | Setup |
| --- | --- |
| Claude Code | `claude mcp add better-chromium -- ~/.better_chromium_cef/bcef mcp` |
| Codex | `~/.codex/config.toml`: `[mcp_servers.better-chromium]` with `command = "~/.better_chromium_cef/bcef"`, `args = ["mcp"]` |
| Cursor, Windsurf, LM Studio, Claude Desktop | `"mcpServers": { "better-chromium": { "command": "…/bcef", "args": ["mcp"] } }` |
| OpenCode | `"mcp": { "better-chromium": { "type": "local", "command": ["…/bcef", "mcp"] } }` |
| Hermes Agent, OpenClaw, WorkBuddy, DeepSeek harnesses, custom harnesses | add a stdio MCP server `…/bcef mcp`, or let the agent run `…/bcef help` (any shell) |
| Your own app / local models (Ollama, LM Studio, vLLM, DeepSeek API) | send `AgentTools.openAiTools`, run tool calls with `tools.call(name, args)` |

On Windows use `powershell -ExecutionPolicy Bypass -File %USERPROFILE%\.better_chromium_cef\bcef.ps1 mcp`.
MCP clients that support HTTP servers can also use `AgentServer.mcpUrl`
with the header `Authorization: Bearer <token>` from `agent.json`.

The CLI for shell-based agents:

```sh
bcef goto https://news.ycombinator.com
bcef snapshot              # outline with @refs
bcef find button "Sign in" # one element's ref, without a full snapshot
bcef click @12
bcef click 'role=button[name="Sign in"]'
bcef fill @4 "hello" && bcef press Enter
bcef handoff "Please sign in" && bcef wait-user
bcef finish
```

### Rendering performance

On macOS, pages arrive as GPU surfaces (IOSurface) and are copied with
Metal into the Flutter texture, up to 120 fps on ProMotion displays.
Trackpad scrolling sends pixel-precise deltas. Windows uses the CPU path
(one copy per frame, 60 fps).

* `BETTER_CHROMIUM_CEF_SOFTWARE=1` forces the CPU path (debugging).
* `BETTER_CHROMIUM_CEF_DEBUG=1` logs the render path, fps and per-frame cost.

### History, bookmarks and settings

```dart
final data = BrowserData.open();                 // <rootCachePath>/browser-data.sqlite
final spaces = SpaceManager(data: data);         // records visits (never incognito)

data.history.query(profileId: 'default', text: 'flutter');
data.history.suggest(profileId: 'default', input: 'flu');   // address-bar completions
data.history.clear(profileId: 'default', from: DateTime.now().subtract(const Duration(hours: 1)));

data.bookmarks.add(profileId: 'default', url: 'https://dart.dev', title: 'Dart');
data.bookmarks.bar('default');                   // bookmarks-bar items
data.bookmarks.importChromeBookmarks('default', File('Bookmarks').readAsStringSync());

final prefs = BrowserPreferences(data.settings);
prefs.searchEngine = SearchEngine.duckDuckGo;
prefs.showBookmarksBar = false;
prefs.resolveInput('flutter.dev');               // https://flutter.dev
```

Every window opens the same database. Changes made in one window fire the
`changes` streams in the others.

### Passwords

```dart
final passwords = PasswordManager(data: data);
await passwords.attach(
  tab.controller,
  canSave: !tab.controller.profile!.isIncognito,
  onSaveOffer: (offer) => showSavePrompt(offer),          // offer.save() / offer.never()
  onFillOffer: (offer) => showLogins(offer.logins, at: offer.anchor),  // offer.fill(login)
);
```

Secrets live in the OS credential store and only reach a page when the user
picks a login. The fill script checks the page origin first. Agent tabs are
never attached.

### Multiple windows

Each window is its own Flutter engine (for example with
[desktop_multi_window](https://pub.dev/packages/desktop_multi_window)). The
plugin serves all of them from one Chromium instance. Register plugins for new
windows in the runner:

```swift
// macos/Runner/MainFlutterWindow.swift
FlutterMultiWindowPlugin.setOnWindowCreatedCallback { controller in
  RegisterGeneratedPlugins(registry: controller)
}
```

```cpp
// windows/runner/flutter_window.cpp
DesktopMultiWindowSetWindowCreatedCallback([](void* controller) {
  RegisterPlugins(reinterpret_cast<flutter::FlutterViewController*>(controller)->engine());
});
```

Closing a window closes its tabs. Profiles, cookies, history, bookmarks and
passwords are shared.

### Default browser and opened links

```dart
if (!await DefaultBrowser.isDefault()) await DefaultBrowser.request();
DefaultBrowser.openUrls.listen((urls) => urls.forEach(openInNewTab));
DefaultBrowser.newWindowRequests.listen((_) => openWindow());   // Windows re-launch
```

On Windows, a second launch forwards its URL to the running instance and
exits, because Chromium's profile can only be used by one process.

### H.264 / AAC video

Stock CEF has no proprietary codecs. `tool/cef_codecs/` builds the pinned CEF
version from source with H.264/AAC (no DRM), locally or in
`.github/workflows/cef-codecs.yml`. Point your app at the result with a
`macos/better_chromium_cef.env` / `windows/better_chromium_cef.env` file:

```
CEF_URL_macosarm64=https://your.cdn/cef_binary_…_macosarm64_minimal_codecs.tar.bz2
CEF_SHA1_macosarm64=…
```

See [tool/cef_codecs/README.md](../tool/cef_codecs/README.md). You are responsible
for codec patent licensing when you distribute.

## Architecture

```
Dart (lib/)                      JSON over MethodChannel "better_chromium_cef"
  ChromiumController ───────────►  native/core  (shared C++, one codebase)
  ChromiumView (Texture)             Engine: CefInitialize, profiles, cookies
                                     BrowserClient: OSR paint, popups, CDP,
                                       dialogs, downloads, menus, permissions
                                   macos/Classes (Obj-C++)  windows/ (C++)
                                     CVPixelBuffer texture    RGBA pixel buffer
                                     run-loop pump            message-window pump
```

* CEF runs with `external_message_pump` on the platform thread, so every CEF
  callback can talk to Flutter directly.
* JavaScript channels, evaluation, screenshots and agent input all go through
  the DevTools protocol (`Runtime.addBinding`, `Runtime.evaluate`, `Input.*`).
  No renderer-process code is needed, so the helper is just `CefExecuteProcess`.
* `<select>` dropdowns and autofill popups are composited into the frame.

## Limitations

* No macOS App Sandbox, so the app cannot ship on the Mac App Store. Direct
  distribution (Developer ID + notarization) works.
* Windows copies frames on the CPU (one copy per frame plus a BGRA→RGBA
  pass, 60 fps). macOS uses the GPU path (see Rendering performance).
  Zero-copy GPU textures are planned.
* IME composition (CJK input) is basic: committed text works, but there is no
  inline candidate window yet.
* Snapshots descend into same-origin iframes and open shadow roots.
  Cross-origin iframes are listed but not expanded.
* Stock CEF has no proprietary codecs. Use the codec build pipeline above.
  Widevine DRM (Netflix, Spotify) is not supported.
* No Chrome extensions. Chrome import is limited to bookmarks
  (`importChromeBookmarks`).
* CEF cannot be restarted in the same process after `BetterChromium.shutdown()`.
* Windows on Arm and Linux are not supported yet.
* The plugin uses CocoaPods on macOS (Flutter prints a Swift Package Manager
  notice). CEF needs build-time download and embed steps that SPM cannot run.

## License

MIT for this package. CEF and Chromium are BSD-licensed. Ship
`CREDITS.html` / `LICENSE.txt` from the CEF distribution with your app.
