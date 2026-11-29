import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Color, Offset;

import 'package:flutter/foundation.dart';

import '../controller.dart';
import '../data/browser_data.dart';
import '../events.dart';
import '../profile.dart';

/// Who opened (and may close) a tab or space.
enum TabOwner { user, agent }

/// Lifecycle of a space, used to group spaces in UI
/// ("Needs attention", "Running", "Done").
enum SpaceStatus { idle, running, needsAttention, done }

/// Who is currently driving a space.
enum SpaceControl { user, agent }

/// What happens when the last tab of a space closes.
enum LastTabClosedBehavior { keepEmptySpace, closeSpace }

/// Where an agent last moved or clicked in a tab, in view coordinates.
class AgentPointer {
  const AgentPointer(this.position, {this.pressed = false, required this.at});
  final Offset position;

  /// True for the duration of a click.
  final bool pressed;
  final DateTime at;
}

/// One tab inside a [BrowserSpace].
class BrowserTab extends ChangeNotifier {
  BrowserTab._({
    required this.id,
    required this.controller,
    required this._space,
    required this._owner,
    this.label,
  }) : _pinned = false {
    controller.addListener(notifyListeners);
  }

  final String id;
  final ChromiumController controller;

  /// Updated by [AgentPage] on every agent mouse action; drives the agent
  /// cursor drawn by `AgentOverlay`.
  final ValueNotifier<AgentPointer?> agentPointer = ValueNotifier(null);

  /// Stable name an agent uses to address the tab (`task.page('p1')`).
  String? label;

  BrowserSpace _space;
  BrowserSpace get space => _space;

  TabOwner _owner;
  TabOwner get owner => _owner;

  bool _pinned;
  bool get pinned => _pinned;
  set pinned(bool value) {
    _pinned = value;
    notifyListeners();
    _space._changed();
  }

  String get title =>
      controller.title.isNotEmpty ? controller.title : controller.url;
  String get url => controller.url;

  /// Hands an agent tab to the user without closing it.
  void releaseToUser() {
    _owner = TabOwner.user;
    controller.setAudioMuted(false);
    notifyListeners();
    _space._changed();
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'url': controller.url,
    'title': controller.title,
    'owner': _owner.name,
    'label': label,
    'pinned': _pinned,
  };

  @override
  void dispose() {
    controller.removeListener(notifyListeners);
    super.dispose();
  }
}

/// A named group of tabs sharing one [BrowserProfile], owned by the user or
/// by an agent. An agent works in its own space while the user keeps
/// browsing elsewhere.
///
/// A space is **not** a security boundary: two spaces on the same profile
/// share cookies and logins. Use separate profiles for isolation.
class BrowserSpace extends ChangeNotifier {
  BrowserSpace._({
    required this.manager,
    required this.id,
    required this.name,
    required this.profile,
    required this.createdBy,
    this.color,
  }) : _pinned = false,
       _control = createdBy == TabOwner.agent
           ? SpaceControl.agent
           : SpaceControl.user,
       _status = createdBy == TabOwner.agent
           ? SpaceStatus.running
           : SpaceStatus.idle,
       _lastActivity = DateTime.now();

  final SpaceManager manager;
  final String id;
  String name;
  final BrowserProfile profile;
  final TabOwner createdBy;
  Color? color;

  final List<BrowserTab> _tabs = [];
  List<BrowserTab> get tabs => List.unmodifiable(_tabs);

  BrowserTab? _activeTab;
  BrowserTab? get activeTab => _activeTab;

  bool _pinned;
  bool get pinned => _pinned;

  SpaceStatus _status;
  SpaceStatus get status => _status;

  SpaceControl _control;
  SpaceControl get control => _control;

  String? _attentionReason;

  /// Why the agent handed control to the user.
  String? get attentionReason => _attentionReason;

  /// True once the user took over or the agent handed off at least once.
  /// Such spaces are never auto-closed for inactivity.
  bool _userInvolved = false;
  bool get userInvolved => _userInvolved;

  DateTime _lastActivity;
  DateTime get lastActivity => _lastActivity;

  bool _closed = false;
  bool get isClosed => _closed;

  Completer<void>? _controlReturned;

  void _changed() {
    if (_closed) return;
    notifyListeners();
    manager._spaceChanged(this);
  }

  void touch() {
    _lastActivity = DateTime.now();
  }

  /// Opens a tab. Agent tabs start muted.
  BrowserTab newTab({
    String url = 'about:blank',
    TabOwner owner = TabOwner.user,
    String? label,
    bool activate = true,
    bool? muted,
    int? index,
  }) {
    if (_closed) throw StateError('Space $name is closed');
    final controller = ChromiumController(
      profile: profile,
      initialUrl: url,
      muted: muted ?? owner == TabOwner.agent,
    );
    final tab = BrowserTab._(
      id: manager._nextId('tab'),
      controller: controller,
      space: this,
      owner: owner,
      label: label,
    );
    controller.onNewWindow = (request) {
      final opened = newTab(
        url: request.url,
        owner: tab.owner,
        activate: request.disposition != NewWindowDisposition.backgroundTab,
        index: _tabs.indexOf(tab) + 1,
      );
      manager.onTabOpened?.call(opened);
    };
    controller.onClosed.listen((_) => _removeTab(tab));
    manager._recordHistory(tab);
    manager.onTabCreated?.call(tab);
    final at = index == null ? _tabs.length : index.clamp(0, _tabs.length);
    _tabs.insert(at, tab);
    if (activate || _activeTab == null) _activeTab = tab;
    touch();
    _changed();
    return tab;
  }

  void activateTab(BrowserTab tab) {
    if (!_tabs.contains(tab)) return;
    _activeTab = tab;
    _changed();
  }

  BrowserTab? tabByLabel(String label) {
    for (final t in _tabs) {
      if (t.label == label) return t;
    }
    return null;
  }

  /// Closes [tab]. Agents may only close agent-owned tabs; pass
  /// [byAgent] so the rule is enforced.
  Future<void> closeTab(BrowserTab tab, {bool byAgent = false}) async {
    if (!_tabs.contains(tab)) return;
    if (byAgent && tab.owner != TabOwner.agent) {
      throw StateError('Agents cannot close tabs owned by the user');
    }
    _removeTab(tab);
    await tab.controller.close();
  }

  void _removeTab(BrowserTab tab) {
    final index = _tabs.indexOf(tab);
    if (index < 0) return;
    _tabs.removeAt(index);
    if (_activeTab == tab) {
      _activeTab = _tabs.isEmpty
          ? null
          : _tabs[index.clamp(0, _tabs.length - 1)];
    }
    tab.dispose();
    if (_tabs.isEmpty &&
        manager.lastTabClosedBehavior == LastTabClosedBehavior.closeSpace &&
        !_pinned) {
      manager.removeSpace(this);
      return;
    }
    _changed();
  }

  /// Moves a tab to [target]. Within the same profile the live tab moves.
  /// Across profiles the URL is re-opened in [target] (session state cannot
  /// cross profiles) and the original tab closes.
  Future<BrowserTab> moveTab(BrowserTab tab, BrowserSpace target) async {
    if (target == this || !_tabs.contains(tab)) return tab;
    if (target.profile.id == profile.id) {
      _tabs.remove(tab);
      if (_activeTab == tab) _activeTab = _tabs.isEmpty ? null : _tabs.last;
      tab._space = target;
      target._tabs.add(tab);
      target._activeTab = tab;
      _changed();
      target._changed();
      return tab;
    }
    final moved = target.newTab(
      url: tab.url,
      owner: tab.owner,
      label: tab.label,
    );
    await closeTab(tab);
    return moved;
  }

  void reorderTab(int oldIndex, int newIndex) {
    if (oldIndex < 0 || oldIndex >= _tabs.length) return;
    final tab = _tabs.removeAt(oldIndex);
    _tabs.insert(newIndex.clamp(0, _tabs.length), tab);
    _changed();
  }

  void setPinned(bool pinned) {
    _pinned = pinned;
    _changed();
  }

  void rename(String newName) {
    name = newName;
    _changed();
  }

  void setStatus(SpaceStatus status) {
    _status = status;
    if (status != SpaceStatus.needsAttention) _attentionReason = null;
    _changed();
  }

  /// Agent asks the user to act (log in, solve a CAPTCHA, confirm a
  /// purchase). Completes when the user calls [returnToAgent].
  Future<void> handOff(String reason) {
    _attentionReason = reason;
    _status = SpaceStatus.needsAttention;
    _control = SpaceControl.user;
    _userInvolved = true;
    _controlReturned ??= Completer<void>();
    _changed();
    return _controlReturned!.future;
  }

  /// The user takes control from a running agent. Agent commands wait
  /// until [returnToAgent].
  void takeOver() {
    if (_control == SpaceControl.user) return;
    _control = SpaceControl.user;
    _userInvolved = true;
    _controlReturned ??= Completer<void>();
    _changed();
  }

  /// Gives control back to the agent.
  void returnToAgent() {
    _control = SpaceControl.agent;
    _attentionReason = null;
    if (_status == SpaceStatus.needsAttention) _status = SpaceStatus.running;
    final c = _controlReturned;
    _controlReturned = null;
    c?.complete();
    _changed();
  }

  /// Resolves immediately when the agent is in control.
  Future<void> whenAgentHasControl() =>
      _control == SpaceControl.agent || _controlReturned == null
      ? Future.value()
      : _controlReturned!.future;

  /// Closes every tab.
  Future<void> close() async {
    if (_closed) return;
    final tabs = List.of(_tabs);
    _tabs.clear();
    _activeTab = null;
    _closed = true;
    _controlReturned?.complete();
    for (final t in tabs) {
      await t.controller.close();
      t.dispose();
    }
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'profile': profile.id,
    'profilePersistent': profile.persistent,
    'createdBy': createdBy.name,
    'pinned': _pinned,
    'status': _status.name,
    'color': color?.toARGB32(),
    'activeTab': _activeTab == null ? null : _tabs.indexOf(_activeTab!),
    'tabs': [for (final t in _tabs) t.toJson()],
  };
}

/// Owns every [BrowserSpace] in a window, their order and the active one.
class SpaceManager extends ChangeNotifier {
  SpaceManager({
    this.lastTabClosedBehavior = LastTabClosedBehavior.keepEmptySpace,
    this.data,
    this.recordAgentHistory = false,
  });

  LastTabClosedBehavior lastTabClosedBehavior;

  /// When set, visits in persistent profiles are recorded into
  /// [BrowserData.history]. Incognito tabs are never recorded.
  final BrowserData? data;

  /// Whether pages opened by agents are recorded too.
  final bool recordAgentHistory;

  void _recordHistory(BrowserTab tab) {
    final store = data?.history;
    final profile = tab.space.profile;
    if (store == null || !profile.persistent) return;
    final c = tab.controller;
    var lastTitle = '';
    c.onLoadEnd.listen((load) {
      if (tab.owner == TabOwner.agent && !recordAgentHistory) return;
      if (load.httpStatusCode >= 400) return;
      store.recordVisit(profileId: profile.id, url: load.url, title: c.title);
      lastTitle = c.title;
    });
    c.addListener(() {
      if (tab.owner == TabOwner.agent && !recordAgentHistory) return;
      if (c.title.isEmpty || c.title == lastTitle || c.isLoading) return;
      lastTitle = c.title;
      store.updateTitle(profileId: profile.id, url: c.url, title: c.title);
    });
  }

  /// Called for every tab created in any space (restored, opened by the
  /// user, by a page or by an agent).
  void Function(BrowserTab tab)? onTabCreated;

  /// Called when a page opens a new tab (window.open, target=_blank...).
  void Function(BrowserTab tab)? onTabOpened;

  final List<BrowserSpace> _spaces = [];
  BrowserSpace? _active;
  int _ids = 0;

  String _nextId(String prefix) =>
      '$prefix-${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}-${_ids++}';

  /// Pinned spaces first, then in user order.
  List<BrowserSpace> get spaces => [
    ..._spaces.where((s) => s.pinned),
    ..._spaces.where((s) => !s.pinned),
  ];

  BrowserSpace? get activeSpace => _active;

  List<BrowserSpace> spacesWithStatus(SpaceStatus status) =>
      spaces.where((s) => s.status == status).toList();

  BrowserSpace? byId(String id) {
    for (final s in _spaces) {
      if (s.id == id) return s;
    }
    return null;
  }

  BrowserSpace? byName(String name) {
    for (final s in _spaces) {
      if (s.name == name) return s;
    }
    return null;
  }

  /// Creates a space. With [initialUrl] it starts with one tab.
  Future<BrowserSpace> createSpace({
    String? name,
    BrowserProfile? profile,
    TabOwner createdBy = TabOwner.user,
    String? initialUrl,
    bool activate = true,
    Color? color,
    String? id,
  }) async {
    final p = profile ?? await BrowserProfile.defaultProfile();
    final space = BrowserSpace._(
      manager: this,
      id: id ?? _nextId('space'),
      name: name ?? 'Space ${_spaces.length + 1}',
      profile: p,
      createdBy: createdBy,
      color: color,
    );
    _spaces.add(space);
    if (initialUrl != null) {
      space.newTab(url: initialUrl, owner: createdBy);
    }
    if (activate || _active == null) _active = space;
    notifyListeners();
    return space;
  }

  void activate(BrowserSpace space) {
    if (!_spaces.contains(space)) return;
    _active = space;
    notifyListeners();
  }

  Future<void> removeSpace(BrowserSpace space) async {
    final index = _spaces.indexOf(space);
    if (index < 0) return;
    _spaces.removeAt(index);
    if (_active == space) {
      _active = _spaces.isEmpty
          ? null
          : _spaces[index.clamp(0, _spaces.length - 1)];
    }
    notifyListeners();
    await space.close();
    space.dispose();
  }

  /// Reorders unpinned/pinned spaces in [spaces] order.
  void reorder(int oldIndex, int newIndex) {
    final ordered = spaces;
    if (oldIndex < 0 || oldIndex >= ordered.length) return;
    final moved = ordered.removeAt(oldIndex);
    ordered.insert(newIndex.clamp(0, ordered.length), moved);
    _spaces
      ..clear()
      ..addAll(ordered);
    notifyListeners();
  }

  void _spaceChanged(BrowserSpace space) => notifyListeners();

  // --- Persistence -----------------------------------------------------------

  Map<String, Object?> toJson() => {
    'version': 1,
    'active': _active?.id,
    'spaces': [
      for (final s in _spaces)
        if (s.profile.persistent) s.toJson(),
    ],
  };

  Future<void> saveTo(File file) async {
    await file.parent.create(recursive: true);
    await file.writeAsString(
      const JsonEncoder.withIndent('  ').convert(toJson()),
    );
  }

  /// Restores spaces saved by [saveTo]. Tabs are recreated lazily: no page
  /// loads until a tab is shown or used by an agent.
  Future<void> restoreFrom(File file) async {
    if (!await file.exists()) return;
    final Map<String, dynamic> data;
    try {
      data = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    } on FormatException {
      return;
    }
    for (final raw in data['spaces'] as List<dynamic>? ?? const []) {
      final s = raw as Map<String, dynamic>;
      final profile = await BrowserProfile.open(s['profile'] as String);
      final colorValue = s['color'];
      final space = await createSpace(
        id: s['id'] as String?,
        name: s['name'] as String?,
        profile: profile,
        createdBy: TabOwner.values.byName(s['createdBy'] as String? ?? 'user'),
        activate: false,
        color: colorValue is int ? Color(colorValue) : null,
      );
      space._pinned = s['pinned'] == true;
      final status = s['status'] as String?;
      if (status == SpaceStatus.done.name) space._status = SpaceStatus.done;
      // An agent that was running is gone after a restart.
      if (space.createdBy == TabOwner.agent) {
        space._control = SpaceControl.user;
        if (space._status == SpaceStatus.running) {
          space._status = SpaceStatus.idle;
        }
      }
      for (final t in s['tabs'] as List<dynamic>? ?? const []) {
        final tab = t as Map<String, dynamic>;
        final created = space.newTab(
          url: tab['url'] as String? ?? 'about:blank',
          owner: TabOwner.values.byName(tab['owner'] as String? ?? 'user'),
          label: tab['label'] as String?,
          activate: false,
        );
        created._pinned = tab['pinned'] == true;
      }
      final active = s['activeTab'];
      if (active is int && active >= 0 && active < space._tabs.length) {
        space._activeTab = space._tabs[active];
      }
    }
    final activeId = data['active'];
    if (activeId is String) _active = byId(activeId) ?? _active;
    notifyListeners();
  }
}
