## Unreleased

* **Accessibility-tree snapshots.** `AgentPage.snapshot()` now reads
  Chromium's accessibility tree: browser-computed roles and names, implicit
  ARIA roles, closed shadow roots, `aria-hidden` content left out, landmarks
  and lists in the outline, pointer-cursor elements as `clickable`.
  `SnapshotSource` picks the source; `auto` falls back to the JavaScript
  outline on pages with no accessible controls.
* **Cross-origin iframes.** Out-of-process iframes (nested ones too) are
  attached through flattened CDP sessions, included in snapshots, and can
  be clicked, filled and uploaded to. `ChromiumController.callCdp` takes a
  `sessionId`, and `CdpEvent.sessionId` says which iframe sent an event.
* **Fast lookup.** `AgentPage.find(role:, name:)`, the `page_find` tool and
  `bcef find <role> [name]` return refs without a full snapshot; targets
  also accept `role=button[name="Sign in"]`.
* The JavaScript outline (`SnapshotSource.dom`) knows landmark, list and
  table roles and skips `aria-hidden` and `inert` content.

## 0.3.0

* **Works with any agent.** `AgentTools` exposes the agent API as JSON-Schema
  tools; `AgentServer` serves them over MCP (Streamable HTTP) and plain REST
  on 127.0.0.1 with a bearer token and browser-origin rejection;
  `AgentKit` installs `bcef` (POSIX `sh` CLI + MCP stdio bridge),
  `bcef.ps1` and an Agent Skills `SKILL.md`. Function-calling definitions
  for OpenAI-compatible and Anthropic APIs.
* **Smoother rendering.** macOS uses Chromium's GPU path (IOSurface + Metal
  blit, up to 120 fps). The CPU path no longer copies every frame twice.
  Trackpad scrolling uses pixel-precise deltas.
  `BETTER_CHROMIUM_CEF_DEBUG=1` logs render path and fps.
* **Security state:** `ChromiumController.security` (secure / insecure /
  broken / neutral) with certificate details, from Chromium.
* **Network follows the OS:** `NetworkSettings` (system DNS resolver,
  Secure DNS off, WebRTC on the default route) so desktop VPNs and system
  proxies apply. `BetterChromium.setGlobalPreference` /
  `BrowserProfile.setPreference` for any Chromium preference.
* Fixed: crash when quitting the app with tabs open; history ordering ties;
  resumed agent spaces regain control after a restart.
* Example: Phosphor icons, Inter font, white/dark/system theme toggle,
  favicons everywhere, security panel, Settings › Agents with per-agent
  setup, golden tests and pub.dev screenshots.

## 0.2.0

* **Agent overlay** (`AgentOverlay`, `AgentOverlayStyle`, `AgentCursorGlyph`):
  floating Take control / Return to agent button drawn on top of the page, a
  live agent cursor with click ripples, and a pulsing frame. Five built-in
  cursor glyphs; icon, position, labels and colours are configurable, or
  replace any part with your own widget. `BrowserTab.agentPointer` tracks agent
  pointer actions.
* **History** (`BrowserData.history`): automatic recording through
  `SpaceManager(data: …)` (never incognito, agents optional), search, day
  grouping, address-bar suggestions, range clearing, 90-day expiry.
* **Bookmarks** (`BrowserData.bookmarks`): bookmarks bar, folders,
  move/rename/delete, URL lookup, search, Chrome `Bookmarks` import.
* **Settings** (`BrowserPreferences`): homepage, search engine (built-in or
  custom), startup mode, bookmarks bar, vertical tabs, theme, download folder,
  password offers, update checks, address-bar input resolution.
* **Passwords** (`PasswordManager`): save/update prompts on login submit,
  autofill suggestions on focus, never-save list. Stored in the macOS Keychain
  and Windows Credential Manager.
* **Multiple windows**: one Chromium instance serves every Flutter engine.
  Browsers belong to their window, and closing a window releases its
  textures. Cross-window change notifications.
* **Default browser** (`DefaultBrowser`): status, registration (macOS prompt /
  Windows Default apps), URLs opened by the OS, Windows single-instance
  forwarding.
* **Codecs**: `tool/cef_codecs` + `.github/workflows/cef-codecs.yml` build the
  pinned CEF with H.264/AAC. `better_chromium_cef.env` points an app at a
  custom build (URL + SHA-1, cached separately).
* `ChromiumView.ignoreKey` lets app shortcuts win over the page;
  `SpaceManager.onTabCreated`.
* Example rebuilt with shadcn_flutter: spaces rail and overview grid with live
  thumbnails, glass toolbar, bookmarks bar, history/downloads/settings pages,
  Customize panel for the agent overlay, password prompts, multi-window and
  auto-update (Sparkle/WinSparkle).

## 0.1.0

Initial release.

* Chromium 158.0.8127.89 (CEF 158.0.6) embedded through off-screen rendering
  into Flutter textures on macOS (arm64/x86_64, 13+) and Windows (x64, 10+).
* `ChromiumController` / `ChromiumView`: navigation, JavaScript evaluation,
  origin-restricted JavaScript channels, user scripts, raw CDP, DevTools,
  find in page, zoom, mute, print to PDF, screenshots, downloads, JS dialogs,
  context menus, permission prompts, popups, crash reporting.
* `BrowserProfile`: isolated persistent or incognito profiles, per-profile
  proxy, cookie manager.
* `SpaceManager` / `BrowserSpace` / `BrowserTab`: user and agent spaces,
  pinning, ordering, tab ownership, moving tabs, hand-off/take-over,
  save/restore.
* `AgentBrowser` / `AgentTask` / `AgentPage`: page snapshots with `@ref`s,
  trusted clicks/typing via CDP, fill/select/upload, fetch in page context,
  waits, downloads, idle timeout, cookie-read guard.
