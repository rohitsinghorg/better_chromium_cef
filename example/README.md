# better_chromium_cef example

A small multi-space browser built with [shadcn_flutter](https://pub.dev/packages/shadcn_flutter):
spaces sidebar (needs attention / running / done), tab strip (horizontal or
vertical), address bar, find in page, DevTools (F12), incognito spaces,
JavaScript dialogs, context menus, permission prompts, downloads in the status
bar, and an agent panel that drives its own space (goto → snapshot → click →
hand off → finish).

```sh
flutter run -d macos      # or -d windows
BCEF_DEBUG_PORT=9222 flutter run -d macos   # also expose CDP on :9222
```
