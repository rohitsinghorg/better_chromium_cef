# better_chromium_cef

A real Chromium browser engine for Flutter desktop apps, with built-in
support for AI agents. Build your own browser, or give your app live web
pages that both people and agents can use.

![Browser with tabs, favicons and bookmarks](screenshots/browser_white.png)

It runs Chromium 158 through the Chromium Embedded Framework (CEF). Pages
are drawn into ordinary Flutter widgets, so you control the whole UI.

| Platform | Status |
| --- | --- |
| macOS 13+ (Apple Silicon, Intel) | Supported and tested |
| Windows 10+ (x64) | Supported and tested |

## Features

### Tabs that are just widgets

`ChromiumView` shows a page; `ChromiumController` drives it: navigation,
JavaScript, find in page, zoom, mute, downloads, printing to PDF,
screenshots, DevTools, dialogs, right-click menus and permission prompts.

```dart
final tab = ChromiumController(initialUrl: 'https://flutter.dev');
// in build():
ChromiumView(controller: tab)
```

### Spaces and profiles

Group tabs into **spaces** and keep logins apart with **profiles** (each has
its own cookies, storage and proxy). Incognito profiles keep nothing on
disk. Spaces can be pinned, reordered, saved and restored.

![Spaces overview with live thumbnails](screenshots/spaces_overview.png)

### AI agents built in

An agent gets its own space and tabs, reads pages as a compact outline with
references (`@12`), and clicks and types with real input events. The outline
comes from Chromium's accessibility tree and includes cross-origin iframes;
`page.find(role: 'button', name: 'Sign in')` finds one element without a
full snapshot. It can
hand control to the person (log in, solve a CAPTCHA) and get it back.

```dart
final task = await AgentBrowser(spaces).taskSpace('research');
final page = await task.page('p1', url: 'https://news.ycombinator.com');
final outline = await page.snapshot();   // "@12 link "Show HN: ..." ..."
await page.click('@12');
await task.finish();
```

While an agent works, an overlay draws a glowing frame, the agent's
cursor, and a **Take control** button on top of the page. The layout never
shifts, and colours, cursor icons and position are all customizable.

![Agent at work with its cursor and Take control button](screenshots/agent_at_work.png)

### Works with any agent

The same tools are available to every kind of agent:

- **MCP:** Claude Code, Codex, Cursor, OpenCode, Hermes Agent, OpenClaw, WorkBuddy and other MCP clients.
- **`bcef` command line:** any agent or harness that can run a shell command.
- **Function-calling definitions:** your own app talking to local models (Ollama, LM Studio, vLLM) or to APIs such as DeepSeek, OpenAI or Anthropic.

```sh
claude mcp add better-chromium -- ~/.better_chromium_cef/bcef mcp
```

The local server only listens on your machine, needs a secret token, and
refuses requests from web pages.

### Browser data

- **History:** recorded automatically (never in incognito), searchable, and
  used for address-bar suggestions.
- **Bookmarks:** a bookmarks bar, folders, and import from Chrome.
- **Settings:** homepage, search engine, startup behaviour, theme and more.
- **Passwords:** offers to save on login and fills on request. Passwords
  live in the macOS Keychain or Windows Credential Manager, never in app
  files, and agents never see them.

Everything is shared across all windows of the app.

### Security and privacy

The address bar shows Chromium's real connection state: a lock, "Not
secure", or a certificate warning. Clicking it shows the certificate
details.

![Certificate details](screenshots/security_panel.png)

The browser follows the computer's network, so **desktop VPNs and system
proxies apply automatically**: it uses the system DNS (VPN split DNS
works), sends no lookups to a third-party DNS service, and WebRTC only
uses the default (VPN) route.

### Desktop integration

Multiple windows, register as the default browser, links opened from
other apps, single instance on Windows, and smooth GPU rendering (up to
120 fps on Mac) with precise trackpad scrolling.

### Customizable

![Settings with agent overlay options](screenshots/customize.png)

The example app (built with [shadcn_flutter](https://pub.dev/packages/shadcn_flutter))
is a complete browser: white and dark themes, a spaces grid, bookmarks bar,
history, downloads, passwords, settings and an agent panel.

![Dark theme](screenshots/browser_dark.png)

## Getting started

```yaml
dependencies:
  better_chromium_cef: ^0.3.0
```

```dart
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await BetterChromium.initialize();
  runApp(const MyApp());
}
```

The first native build downloads Chromium (~150 MB, once). On macOS add
two lines to the `Podfile` and turn off the App Sandbox. Windows needs no
setup. See the [setup and API guide](doc/guide.md) for details.

## Good to know

- Chromium can't run inside Apple's App Sandbox, so Mac apps ship outside
  the Mac App Store (direct download with notarization works).
- Stock Chromium can't play H.264/AAC video or DRM content (Netflix). A
  script in `tool/cef_codecs` builds Chromium with H.264/AAC; DRM is not
  supported.
- No Chrome extensions.

## License

MIT. Chromium and CEF are BSD-licensed; include their notices when you
ship your app.
