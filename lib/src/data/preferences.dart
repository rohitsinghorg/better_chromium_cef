import 'browser_data.dart';

/// A search provider. `{query}` in [urlTemplate] is replaced by the
/// URL-encoded search terms.
class SearchEngine {
  const SearchEngine(this.id, this.name, this.urlTemplate);

  final String id;
  final String name;
  final String urlTemplate;

  String searchUrl(String query) =>
      urlTemplate.replaceAll('{query}', Uri.encodeQueryComponent(query));

  static const google = SearchEngine(
    'google',
    'Google',
    'https://www.google.com/search?q={query}',
  );
  static const duckDuckGo = SearchEngine(
    'duckduckgo',
    'DuckDuckGo',
    'https://duckduckgo.com/?q={query}',
  );
  static const bing = SearchEngine(
    'bing',
    'Bing',
    'https://www.bing.com/search?q={query}',
  );
  static const brave = SearchEngine(
    'brave',
    'Brave Search',
    'https://search.brave.com/search?q={query}',
  );
  static const ecosia = SearchEngine(
    'ecosia',
    'Ecosia',
    'https://www.ecosia.org/search?q={query}',
  );

  static const builtIn = [google, duckDuckGo, bing, brave, ecosia];
}

/// What opens when the app starts.
enum StartupMode { restoreSession, homepage, newTab }

enum ThemePreference { system, light, dark }

/// Typed browser preferences stored in [SettingsStore] (global, shared by
/// every window). Reading is synchronous; writes notify other windows.
class BrowserPreferences {
  BrowserPreferences(this.store);

  final SettingsStore store;

  /// Emits the changed key whenever any window changes a preference.
  Stream<String> get changes => store.changes;

  String get homepage =>
      store.get<String>('homepage') ?? 'https://www.google.com';
  set homepage(String value) => store.set('homepage', value);

  SearchEngine get searchEngine {
    final id = store.get<String>('searchEngine');
    final custom = store.get<String>('searchEngineCustomTemplate');
    if (id == 'custom' && custom != null && custom.contains('{query}')) {
      return SearchEngine('custom', 'Custom', custom);
    }
    return SearchEngine.builtIn.firstWhere(
      (e) => e.id == id,
      orElse: () => SearchEngine.google,
    );
  }

  set searchEngine(SearchEngine engine) {
    store.set('searchEngine', engine.id);
    if (engine.id == 'custom') {
      store.set('searchEngineCustomTemplate', engine.urlTemplate);
    }
  }

  StartupMode get startupMode => StartupMode.values.firstWhere(
    (m) => m.name == store.get<String>('startupMode'),
    orElse: () => StartupMode.restoreSession,
  );
  set startupMode(StartupMode value) => store.set('startupMode', value.name);

  bool get showBookmarksBar => store.get<bool>('showBookmarksBar') ?? true;
  set showBookmarksBar(bool value) => store.set('showBookmarksBar', value);

  bool get offerToSavePasswords =>
      store.get<bool>('offerToSavePasswords') ?? true;
  set offerToSavePasswords(bool value) =>
      store.set('offerToSavePasswords', value);

  bool get verticalTabs => store.get<bool>('verticalTabs') ?? false;
  set verticalTabs(bool value) => store.set('verticalTabs', value);

  ThemePreference get theme => ThemePreference.values.firstWhere(
    (t) => t.name == store.get<String>('theme'),
    orElse: () => ThemePreference.system,
  );
  set theme(ThemePreference value) => store.set('theme', value.name);

  /// Where downloads go. `null` = the user's Downloads folder; empty = ask
  /// every time. Applied the next time the engine starts.
  String? get downloadDirectory => store.get<String>('downloadDirectory');
  set downloadDirectory(String? value) => store.set('downloadDirectory', value);

  /// Chromium zoom level for new tabs (0 = 100%).
  double get defaultZoomLevel =>
      (store.get<num>('defaultZoomLevel') ?? 0).toDouble();
  set defaultZoomLevel(double value) => store.set('defaultZoomLevel', value);

  bool get checkForUpdatesAutomatically =>
      store.get<bool>('checkForUpdatesAutomatically') ?? true;
  set checkForUpdatesAutomatically(bool value) =>
      store.set('checkForUpdatesAutomatically', value);

  /// Turns address-bar input into a URL: keeps URLs, adds `https://` to
  /// host-like input and searches everything else.
  String resolveInput(String input) {
    final text = input.trim();
    if (text.isEmpty) return homepage;
    final hasScheme = RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*:').hasMatch(text);
    if (hasScheme && !text.contains(' ')) {
      final scheme = text.substring(0, text.indexOf(':')).toLowerCase();
      const known = {
        'http',
        'https',
        'file',
        'about',
        'data',
        'chrome',
        'view-source',
        'blob',
      };
      // "localhost:3000" parses as scheme "localhost".
      if (known.contains(scheme)) return text;
    }
    final hostLike = RegExp(
      r'^(localhost|(\d{1,3}\.){3}\d{1,3}|\[[0-9a-fA-F:]+\]|([a-zA-Z0-9-]+\.)+[a-zA-Z]{2,})(:\d+)?([/?#].*)?$',
    );
    if (!text.contains(' ') && hostLike.hasMatch(text)) {
      final local =
          text.startsWith('localhost') ||
          RegExp(r'^(\d{1,3}\.){3}\d{1,3}').hasMatch(text);
      return '${local ? 'http' : 'https'}://$text';
    }
    return searchEngine.searchUrl(text);
  }
}
