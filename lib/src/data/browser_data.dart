import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:sqlite3/sqlite3.dart';

import '../better_chromium.dart';
import '../native_bridge.dart';

/// History, bookmarks and settings stored in one SQLite database (WAL mode)
/// under the Chromium root cache path.
///
/// Every window of the app (each Flutter engine has its own Dart isolate)
/// opens the same file; SQLite handles concurrent access and changes are
/// announced to the other windows through a native broadcast, so their
/// [HistoryStore.changes] / [BookmarkStore.changes] streams fire too.
///
/// Incognito profiles must not be recorded; [SpaceManager] takes care of that
/// when it is given a [BrowserData].
class BrowserData {
  BrowserData._(this.path, this._db) {
    history = HistoryStore._(this);
    bookmarks = BookmarkStore._(this);
    settings = SettingsStore._(this);
    _broadcasts = NativeBridge.instance.globalEvents
        .where((e) => e['type'] == 'broadcast')
        .listen(_onBroadcast);
  }

  static BrowserData? _instance;
  static final String _sender =
      '$pid-${DateTime.now().microsecondsSinceEpoch}-${identityHashCode(Object())}';

  /// Opens (once per isolate) the database at [path], defaulting to
  /// `<rootCachePath>/browser-data.sqlite`.
  static BrowserData open({String? path}) {
    final existing = _instance;
    if (existing != null) return existing;
    final root =
        BetterChromium.settings.rootCachePath ??
        BetterChromium.defaultRootCachePath();
    final file = path ?? '$root${Platform.pathSeparator}browser-data.sqlite';
    File(file).parent.createSync(recursive: true);
    final db = sqlite3.open(file);
    db.execute('PRAGMA journal_mode = WAL');
    db.execute('PRAGMA busy_timeout = 5000');
    _migrate(db);
    return _instance = BrowserData._(file, db);
  }

  /// An in-memory database (tests, or apps that persist nothing).
  static BrowserData inMemory() {
    final db = sqlite3.openInMemory();
    _migrate(db);
    return BrowserData._(':memory:', db);
  }

  final String path;
  final Database _db;
  late final HistoryStore history;
  late final BookmarkStore bookmarks;
  late final SettingsStore settings;
  late final StreamSubscription<Map<String, dynamic>> _broadcasts;

  static void _migrate(Database db) {
    // Per-connection setting: required for ON DELETE CASCADE.
    db.execute('PRAGMA foreign_keys = ON');
    final version = db.select('PRAGMA user_version').first.columnAt(0) as int;
    if (version < 1) {
      db.execute('''
        CREATE TABLE IF NOT EXISTS history (
          id INTEGER PRIMARY KEY,
          profile TEXT NOT NULL,
          url TEXT NOT NULL,
          title TEXT NOT NULL DEFAULT '',
          visited_at INTEGER NOT NULL
        );
        CREATE INDEX IF NOT EXISTS history_profile_time ON history(profile, visited_at DESC);
        CREATE INDEX IF NOT EXISTS history_url ON history(profile, url);

        CREATE TABLE IF NOT EXISTS bookmarks (
          id INTEGER PRIMARY KEY,
          profile TEXT NOT NULL,
          parent_id INTEGER REFERENCES bookmarks(id) ON DELETE CASCADE,
          root TEXT,
          is_folder INTEGER NOT NULL DEFAULT 0,
          title TEXT NOT NULL DEFAULT '',
          url TEXT,
          position REAL NOT NULL DEFAULT 0,
          created_at INTEGER NOT NULL
        );
        CREATE INDEX IF NOT EXISTS bookmarks_parent ON bookmarks(parent_id, position);
        CREATE INDEX IF NOT EXISTS bookmarks_url ON bookmarks(profile, url);
        CREATE UNIQUE INDEX IF NOT EXISTS bookmarks_root ON bookmarks(profile, root);

        CREATE TABLE IF NOT EXISTS settings (
          profile TEXT NOT NULL,
          key TEXT NOT NULL,
          value TEXT NOT NULL,
          PRIMARY KEY (profile, key)
        );
        PRAGMA user_version = 1;
      ''');
    }
  }

  final Map<String, StreamController<String>> _topics = {};

  Stream<String> _topic(String name) =>
      _topics.putIfAbsent(name, () => StreamController.broadcast()).stream;

  /// Notifies this isolate and every other window.
  void _changed(String topic, [String detail = '']) {
    _topics[topic]?.add(detail);
    NativeBridge.instance
        .invoke('broadcast', {
          'topic': 'bcef.data.$topic',
          'payload': jsonEncode({'sender': _sender, 'detail': detail}),
        })
        .catchError((_) => null);
  }

  void _onBroadcast(Map<String, dynamic> event) {
    final topic = event['topic'] as String? ?? '';
    if (!topic.startsWith('bcef.data.')) return;
    try {
      final payload = jsonDecode(event['payload'] as String? ?? '{}') as Map;
      if (payload['sender'] == _sender) return;
      _topics[topic.substring('bcef.data.'.length)]?.add(
        payload['detail'] as String? ?? '',
      );
    } on FormatException {
      // Ignore malformed broadcasts.
    }
  }

  void close() {
    _broadcasts.cancel();
    for (final c in _topics.values) {
      c.close();
    }
    _db.close();
    if (identical(_instance, this)) _instance = null;
  }
}

int _now() => DateTime.now().millisecondsSinceEpoch;

// --- History -----------------------------------------------------------------

class HistoryEntry {
  const HistoryEntry({
    required this.id,
    required this.profileId,
    required this.url,
    required this.title,
    required this.visitedAt,
  });

  factory HistoryEntry._fromRow(Row r) => HistoryEntry(
    id: r['id'] as int,
    profileId: r['profile'] as String,
    url: r['url'] as String,
    title: r['title'] as String,
    visitedAt: DateTime.fromMillisecondsSinceEpoch(r['visited_at'] as int),
  );

  final int id;
  final String profileId;
  final String url;
  final String title;
  final DateTime visitedAt;

  String get displayTitle => title.isEmpty ? url : title;
}

/// An address-bar suggestion built from history.
class HistorySuggestion {
  const HistorySuggestion(this.url, this.title, this.visits);
  final String url;
  final String title;
  final int visits;
}

class HistoryStore {
  HistoryStore._(this._data);
  final BrowserData _data;
  Database get _db => _data._db;

  /// Fires whenever history changes in any window.
  Stream<String> get changes => _data._topic('history');

  /// URLs that are never recorded.
  static bool isRecordable(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) return false;
    return uri.scheme == 'http' ||
        uri.scheme == 'https' ||
        uri.scheme == 'file';
  }

  /// Records a visit. Reloads of the same URL within a minute update the
  /// last entry instead of adding a new one.
  void recordVisit({
    required String profileId,
    required String url,
    String title = '',
  }) {
    if (!isRecordable(url)) return;
    final now = _now();
    final last = _db.select(
      'SELECT id, visited_at FROM history WHERE profile = ? AND url = ? '
      'ORDER BY visited_at DESC LIMIT 1',
      [profileId, url],
    );
    if (last.isNotEmpty && now - (last.first['visited_at'] as int) < 60000) {
      _db.execute(
        "UPDATE history SET visited_at = ?, title = CASE WHEN ? = '' THEN title ELSE ? END WHERE id = ?",
        [now, title, title, last.first['id']],
      );
    } else {
      _db.execute(
        'INSERT INTO history(profile, url, title, visited_at) VALUES (?, ?, ?, ?)',
        [profileId, url, title, now],
      );
    }
    _data._changed('history');
  }

  /// Sets the title of the latest visit to [url] (titles arrive after load).
  void updateTitle({
    required String profileId,
    required String url,
    required String title,
  }) {
    if (title.isEmpty || !isRecordable(url)) return;
    _db.execute(
      'UPDATE history SET title = ? WHERE id = (SELECT id FROM history '
      'WHERE profile = ? AND url = ? ORDER BY visited_at DESC LIMIT 1)',
      [title, profileId, url],
    );
    if (_db.updatedRows > 0) _data._changed('history');
  }

  /// Newest first, optionally filtered by text in the URL or title.
  List<HistoryEntry> query({
    required String profileId,
    String? text,
    DateTime? before,
    int limit = 200,
  }) {
    final where = <String>['profile = ?'];
    final args = <Object?>[profileId];
    if (text != null && text.trim().isNotEmpty) {
      where.add("(url LIKE ? ESCAPE '\\' OR title LIKE ? ESCAPE '\\')");
      final like = '%${_escapeLike(text.trim())}%';
      args.addAll([like, like]);
    }
    if (before != null) {
      where.add('visited_at < ?');
      args.add(before.millisecondsSinceEpoch);
    }
    args.add(limit);
    return [
      for (final r in _db.select(
        'SELECT * FROM history WHERE ${where.join(' AND ')} '
        'ORDER BY visited_at DESC, id DESC LIMIT ?',
        args,
      ))
        HistoryEntry._fromRow(r),
    ];
  }

  /// Address-bar completions: most visited, then most recent.
  List<HistorySuggestion> suggest({
    required String profileId,
    required String input,
    int limit = 6,
  }) {
    final text = input.trim();
    if (text.isEmpty) return const [];
    final like = '%${_escapeLike(text)}%';
    final rows = _db.select(
      "SELECT url, MAX(title) AS title, COUNT(*) AS visits, MAX(visited_at) AS last "
      "FROM history WHERE profile = ? AND (url LIKE ? ESCAPE '\\' OR title LIKE ? ESCAPE '\\') "
      'GROUP BY url ORDER BY visits DESC, last DESC LIMIT ?',
      [profileId, like, like, limit],
    );
    return [
      for (final r in rows)
        HistorySuggestion(
          r['url'] as String,
          r['title'] as String? ?? '',
          r['visits'] as int,
        ),
    ];
  }

  void delete(int id) {
    _db.execute('DELETE FROM history WHERE id = ?', [id]);
    _data._changed('history');
  }

  void deleteUrl({required String profileId, required String url}) {
    _db.execute('DELETE FROM history WHERE profile = ? AND url = ?', [
      profileId,
      url,
    ]);
    _data._changed('history');
  }

  /// Deletes visits in [from, to). With no bounds, all history of the profile.
  void clear({required String profileId, DateTime? from, DateTime? to}) {
    _db.execute(
      'DELETE FROM history WHERE profile = ? AND visited_at >= ? AND visited_at < ?',
      [
        profileId,
        from?.millisecondsSinceEpoch ?? 0,
        to?.millisecondsSinceEpoch ?? 1 << 62,
      ],
    );
    _data._changed('history');
  }

  /// Drops visits older than [maxAge] (default 90 days, like Chrome).
  void expire({Duration maxAge = const Duration(days: 90)}) {
    _db.execute('DELETE FROM history WHERE visited_at < ?', [
      DateTime.now().subtract(maxAge).millisecondsSinceEpoch,
    ]);
  }
}

String _escapeLike(String s) =>
    s.replaceAll(r'\', r'\\').replaceAll('%', r'\%').replaceAll('_', r'\_');

// --- Bookmarks -----------------------------------------------------------------

/// Top-level folders every profile has.
enum BookmarkRoot { bar, other }

class Bookmark {
  const Bookmark({
    required this.id,
    required this.profileId,
    required this.parentId,
    required this.isFolder,
    required this.title,
    required this.url,
    required this.position,
    required this.createdAt,
    this.root,
  });

  factory Bookmark._fromRow(Row r) => Bookmark(
    id: r['id'] as int,
    profileId: r['profile'] as String,
    parentId: r['parent_id'] as int?,
    isFolder: (r['is_folder'] as int) == 1,
    title: r['title'] as String,
    url: r['url'] as String?,
    position: (r['position'] as num).toDouble(),
    createdAt: DateTime.fromMillisecondsSinceEpoch(r['created_at'] as int),
    root: switch (r['root']) {
      'bar' => BookmarkRoot.bar,
      'other' => BookmarkRoot.other,
      _ => null,
    },
  );

  final int id;
  final String profileId;
  final int? parentId;
  final bool isFolder;
  final String title;
  final String? url;
  final double position;
  final DateTime createdAt;

  /// Set for the built-in "Bookmarks bar" / "Other bookmarks" folders.
  final BookmarkRoot? root;
}

class BookmarkStore {
  BookmarkStore._(this._data);
  final BrowserData _data;
  Database get _db => _data._db;

  /// Fires whenever bookmarks change in any window.
  Stream<String> get changes => _data._topic('bookmarks');

  /// The built-in root folder, created on first use.
  Bookmark rootFolder(String profileId, BookmarkRoot root) {
    final rows = _db.select(
      'SELECT * FROM bookmarks WHERE profile = ? AND root = ?',
      [profileId, root.name],
    );
    if (rows.isNotEmpty) return Bookmark._fromRow(rows.first);
    _db.execute(
      'INSERT OR IGNORE INTO bookmarks(profile, root, is_folder, title, position, created_at) '
      'VALUES (?, ?, 1, ?, ?, ?)',
      [
        profileId,
        root.name,
        root == BookmarkRoot.bar ? 'Bookmarks bar' : 'Other bookmarks',
        root.index.toDouble(),
        _now(),
      ],
    );
    return rootFolder(profileId, root);
  }

  Bookmark? byId(int id) {
    final rows = _db.select('SELECT * FROM bookmarks WHERE id = ?', [id]);
    return rows.isEmpty ? null : Bookmark._fromRow(rows.first);
  }

  List<Bookmark> children(int folderId) => [
    for (final r in _db.select(
      'SELECT * FROM bookmarks WHERE parent_id = ? ORDER BY position, id',
      [folderId],
    ))
      Bookmark._fromRow(r),
  ];

  /// Items on the bookmarks bar.
  List<Bookmark> bar(String profileId) =>
      children(rootFolder(profileId, BookmarkRoot.bar).id);

  /// The first bookmark for [url] in the profile, if any.
  Bookmark? findByUrl(String profileId, String url) {
    final rows = _db.select(
      'SELECT * FROM bookmarks WHERE profile = ? AND url = ? AND is_folder = 0 LIMIT 1',
      [profileId, url],
    );
    return rows.isEmpty ? null : Bookmark._fromRow(rows.first);
  }

  List<Bookmark> search(String profileId, String text, {int limit = 50}) {
    final like = '%${_escapeLike(text.trim())}%';
    return [
      for (final r in _db.select(
        "SELECT * FROM bookmarks WHERE profile = ? AND is_folder = 0 AND "
        "(title LIKE ? ESCAPE '\\' OR url LIKE ? ESCAPE '\\') ORDER BY title LIMIT ?",
        [profileId, like, like, limit],
      ))
        Bookmark._fromRow(r),
    ];
  }

  double _nextPosition(int parentId) {
    final r = _db.select(
      'SELECT COALESCE(MAX(position), -1) + 1 AS p FROM bookmarks WHERE parent_id = ?',
      [parentId],
    );
    return (r.first['p'] as num).toDouble();
  }

  Bookmark _insert({
    required String profileId,
    required int parentId,
    required bool folder,
    required String title,
    String? url,
  }) {
    _db.execute(
      'INSERT INTO bookmarks(profile, parent_id, is_folder, title, url, position, created_at) '
      'VALUES (?, ?, ?, ?, ?, ?, ?)',
      [
        profileId,
        parentId,
        folder ? 1 : 0,
        title,
        url,
        _nextPosition(parentId),
        _now(),
      ],
    );
    final b = byId(_db.lastInsertRowId)!;
    _data._changed('bookmarks');
    return b;
  }

  /// Adds a bookmark (to the bookmarks bar unless [parentId] is given).
  Bookmark add({
    required String profileId,
    required String url,
    required String title,
    int? parentId,
  }) => _insert(
    profileId: profileId,
    parentId: parentId ?? rootFolder(profileId, BookmarkRoot.bar).id,
    folder: false,
    title: title.isEmpty ? url : title,
    url: url,
  );

  Bookmark addFolder({
    required String profileId,
    required String title,
    int? parentId,
  }) => _insert(
    profileId: profileId,
    parentId: parentId ?? rootFolder(profileId, BookmarkRoot.bar).id,
    folder: true,
    title: title,
  );

  void update(int id, {String? title, String? url}) {
    if (title != null) {
      _db.execute('UPDATE bookmarks SET title = ? WHERE id = ?', [title, id]);
    }
    if (url != null) {
      _db.execute(
        'UPDATE bookmarks SET url = ? WHERE id = ? AND is_folder = 0',
        [url, id],
      );
    }
    _data._changed('bookmarks');
  }

  /// Moves [id] into [parentId] at [index] (end when null).
  void move(int id, {required int parentId, int? index}) {
    if (id == parentId || _isAncestor(id, parentId)) {
      throw ArgumentError('Cannot move a folder into itself');
    }
    final siblings = children(parentId).where((b) => b.id != id).toList();
    final at = (index ?? siblings.length).clamp(0, siblings.length);
    _db.execute('BEGIN');
    try {
      _db.execute('UPDATE bookmarks SET parent_id = ? WHERE id = ?', [
        parentId,
        id,
      ]);
      final ordered = [...siblings.map((b) => b.id)]..insert(at, id);
      for (var i = 0; i < ordered.length; i++) {
        _db.execute('UPDATE bookmarks SET position = ? WHERE id = ?', [
          i.toDouble(),
          ordered[i],
        ]);
      }
      _db.execute('COMMIT');
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
    _data._changed('bookmarks');
  }

  bool _isAncestor(int ancestor, int node) {
    int? current = node;
    while (current != null) {
      if (current == ancestor) return true;
      current = byId(current)?.parentId;
    }
    return false;
  }

  /// Deletes a bookmark or a folder with everything inside it. Root folders
  /// cannot be deleted.
  void delete(int id) {
    final b = byId(id);
    if (b == null || b.root != null) return;
    _db.execute('DELETE FROM bookmarks WHERE id = ?', [id]);
    _data._changed('bookmarks');
  }

  /// Imports a Chrome/Edge/Brave `Bookmarks` JSON file into [profileId].
  /// Returns the number of bookmarks added.
  int importChromeBookmarks(String profileId, String json) {
    final data = jsonDecode(json) as Map<String, dynamic>;
    final roots = data['roots'] as Map<String, dynamic>? ?? const {};
    var count = 0;
    void walk(Map<String, dynamic> node, int parent) {
      for (final child in node['children'] as List<dynamic>? ?? const []) {
        final c = child as Map<String, dynamic>;
        if (c['type'] == 'folder') {
          final folder = addFolder(
            profileId: profileId,
            title: c['name'] as String? ?? 'Folder',
            parentId: parent,
          );
          walk(c, folder.id);
        } else if (c['type'] == 'url') {
          add(
            profileId: profileId,
            url: c['url'] as String? ?? '',
            title: c['name'] as String? ?? '',
            parentId: parent,
          );
          count++;
        }
      }
    }

    final bar = roots['bookmark_bar'];
    if (bar is Map<String, dynamic>) {
      walk(bar, rootFolder(profileId, BookmarkRoot.bar).id);
    }
    for (final key in ['other', 'synced']) {
      final node = roots[key];
      if (node is Map<String, dynamic>) {
        walk(node, rootFolder(profileId, BookmarkRoot.other).id);
      }
    }
    return count;
  }
}

// --- Settings ------------------------------------------------------------------

/// JSON key/value settings, global (`profileId: null`) or per profile.
class SettingsStore {
  SettingsStore._(this._data);
  final BrowserData _data;
  Database get _db => _data._db;

  /// Emits the key that changed (in any window).
  Stream<String> get changes => _data._topic('settings');

  T? get<T>(String key, {String? profileId}) {
    final rows = _db.select(
      'SELECT value FROM settings WHERE profile = ? AND key = ?',
      [profileId ?? '', key],
    );
    if (rows.isEmpty) return null;
    final value = jsonDecode(rows.first['value'] as String);
    return value is T ? value : null;
  }

  void set(String key, Object? value, {String? profileId}) {
    if (value == null) {
      _db.execute('DELETE FROM settings WHERE profile = ? AND key = ?', [
        profileId ?? '',
        key,
      ]);
    } else {
      _db.execute(
        'INSERT INTO settings(profile, key, value) VALUES (?, ?, ?) '
        'ON CONFLICT(profile, key) DO UPDATE SET value = excluded.value',
        [profileId ?? '', key, jsonEncode(value)],
      );
    }
    _data._changed('settings', key);
  }
}
