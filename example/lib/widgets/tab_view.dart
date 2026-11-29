import 'dart:async';

import 'package:better_chromium_cef/better_chromium_cef.dart';
import 'package:flutter/services.dart';

import '../icons.dart';

import 'package:shadcn_flutter/shadcn_flutter.dart';

import '../services.dart';
import '../theme.dart';

/// One tab's page with everything around it: agent overlay, JS dialogs,
/// context menu, permission prompts and password save/fill.
class BrowserTabView extends StatefulWidget {
  const BrowserTabView({super.key, required this.tab, required this.ui});
  final BrowserTab tab;
  final UiPrefs ui;

  @override
  State<BrowserTabView> createState() => _BrowserTabViewState();
}

class _BrowserTabViewState extends State<BrowserTabView> {
  ChromiumController get c => widget.tab.controller;
  AppServices get services => AppServices.instance;
  PasswordFormWatcher? _passwords;
  PasswordSaveOffer? _saveOffer;

  @override
  void initState() {
    super.initState();
    // Agent pages install their own non-interactive handlers.
    if (widget.tab.owner == TabOwner.user) {
      c.onJavaScriptDialog = _jsDialog;
      c.onContextMenu = _contextMenu;
      c.onPermissionRequest = _permission;
      _attachPasswords();
    }
  }

  Future<void> _attachPasswords() async {
    try {
      _passwords = await services.passwords.attach(
        c,
        canSave: !(c.profile?.isIncognito ?? false),
        onSaveOffer: (offer) {
          if (mounted) setState(() => _saveOffer = offer);
        },
        onFillOffer: _fillOffer,
      );
    } on Object {
      // The tab closed before it was created.
    }
  }

  @override
  void dispose() {
    _passwords?.detach().catchError((_) {});
    super.dispose();
  }

  Future<void> _fillOffer(PasswordFillOffer offer) async {
    if (!mounted) return;
    final box = context.findRenderObject() as RenderBox?;
    final origin = box?.localToGlobal(Offset.zero) ?? Offset.zero;
    final login = await showGlassMenu<SavedLogin>(
      context,
      position: origin + offer.anchor + const Offset(0, 6),
      width: 280,
      entries: [
        for (final l in offer.logins)
          MenuEntry(
            l.username.isEmpty ? '(no username)' : l.username,
            l,
            icon: AppIcons.key,
          ),
      ],
    );
    if (login != null) await offer.fill(login);
  }

  Future<T?> _dialog<T>(Widget Function(BuildContext) builder) =>
      showGeneralDialog<T>(
        context: context,
        barrierDismissible: false,
        barrierColor: const Color(0x80000000),
        pageBuilder: (context, _, _) =>
            Center(child: SizedBox(width: 440, child: builder(context))),
      );

  Future<JsDialogResponse> _jsDialog(JsDialogRequest r) async {
    final input = TextEditingController(text: r.defaultPrompt);
    final host = Uri.tryParse(r.originUrl)?.host ?? '';
    final result = await _dialog<JsDialogResponse>(
      (context) => AlertDialog(
        title: Text(
          r.kind == JsDialogKind.beforeUnload
              ? 'Leave site?'
              : (host.isEmpty ? 'This page says' : '$host says'),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              r.kind == JsDialogKind.beforeUnload
                  ? 'Changes you made may not be saved.'
                  : r.message,
            ),
            if (r.kind == JsDialogKind.prompt) ...[
              const Gap(12),
              TextField(controller: input, autofocus: true),
            ],
          ],
        ),
        actions: [
          if (r.kind != JsDialogKind.alert)
            OutlineButton(
              onPressed: () =>
                  Navigator.of(context).pop(const JsDialogResponse.cancel()),
              child: const Text('Cancel'),
            ),
          PrimaryButton(
            onPressed: () =>
                Navigator.of(context).pop(JsDialogResponse.accept(input.text)),
            child: Text(r.kind == JsDialogKind.beforeUnload ? 'Leave' : 'OK'),
          ),
        ],
      ),
    );
    input.dispose();
    return result ?? const JsDialogResponse.cancel();
  }

  Future<PermissionDecision> _permission(PermissionRequest r) async {
    final result = await _dialog<PermissionDecision>(
      (context) => AlertDialog(
        leading: const Icon(AppIcons.shieldWarning),
        title: Text('${Uri.tryParse(r.origin)?.host ?? r.origin} wants to use'),
        content: Text(r.names.join(', ')),
        actions: [
          OutlineButton(
            onPressed: () => Navigator.of(context).pop(PermissionDecision.deny),
            child: const Text('Block'),
          ),
          PrimaryButton(
            onPressed: () =>
                Navigator.of(context).pop(PermissionDecision.accept),
            child: const Text('Allow'),
          ),
        ],
      ),
    );
    return result ?? PermissionDecision.dismiss;
  }

  Future<int?> _contextMenu(ContextMenuRequest r) async {
    final box = context.findRenderObject() as RenderBox?;
    final origin = box?.localToGlobal(Offset.zero) ?? Offset.zero;
    const openInNewTab = -100,
        copyLink = -101,
        bookmarkLink = -102,
        searchSelection = -103;
    final selection = r.selectionText.trim();
    final entries = <MenuEntry<int>>[
      if (r.linkUrl.isNotEmpty) ...[
        const MenuEntry(
          'Open link in new tab',
          openInNewTab,
          icon: AppIcons.arrowSquareOut,
        ),
        const MenuEntry('Copy link address', copyLink, icon: AppIcons.link),
        const MenuEntry('Bookmark link', bookmarkLink, icon: AppIcons.star),
        const MenuEntry.divider(),
      ],
      if (selection.isNotEmpty) ...[
        MenuEntry(
          'Search for “${selection.length > 24 ? '${selection.substring(0, 24)}…' : selection}”',
          searchSelection,
          icon: AppIcons.magnifyingGlass,
        ),
        const MenuEntry.divider(),
      ],
      for (final item in r.items.where(
        (i) => i.type != ContextMenuItemType.submenu,
      ))
        item.type == ContextMenuItemType.separator
            ? const MenuEntry<int>.divider()
            : MenuEntry(item.label, item.commandId, enabled: item.enabled),
    ];
    final chosen = await showGlassMenu<int>(
      context,
      position: origin + Offset(r.x.toDouble(), r.y.toDouble()),
      entries: entries,
    );
    switch (chosen) {
      case openInNewTab:
        widget.tab.space.newTab(url: r.linkUrl, activate: false);
        return null;
      case copyLink:
        await Clipboard.setData(ClipboardData(text: r.linkUrl));
        return null;
      case bookmarkLink:
        final profile = c.profile;
        if (profile != null && profile.persistent) {
          services.data.bookmarks.add(
            profileId: profile.id,
            url: r.linkUrl,
            title: r.linkUrl,
          );
        }
        return null;
      case searchSelection:
        widget.tab.space.newTab(
          url: services.prefs.searchEngine.searchUrl(selection),
        );
        return null;
    }
    return chosen;
  }

  Widget _savePrompt(PasswordSaveOffer offer) {
    final accent = Theme.of(context).colorScheme.primary;
    return Align(
      alignment: Alignment.topRight,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: SizedBox(
          width: 340,
          child: Glass(
            glow: accent,
            padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
            opacity: 0.86,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(AppIcons.key, size: 16, color: accent),
                    const Gap(8),
                    Expanded(
                      child: Text(
                        offer.isUpdate ? 'Update password?' : 'Save password?',
                      ).semiBold,
                    ),
                    HoverIconButton(
                      icon: const Icon(AppIcons.x, size: 14),
                      size: ButtonSize.xSmall,
                      onPressed: () => setState(() => _saveOffer = null),
                    ),
                  ],
                ),
                const Gap(4),
                Text(
                  '${offer.username.isEmpty ? 'Password' : offer.username} for ${offer.host}',
                ).small.muted,
                const Gap(12),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    GhostButton(
                      size: ButtonSize.small,
                      onPressed: () {
                        offer.never();
                        setState(() => _saveOffer = null);
                      },
                      child: const Text('Never for this site'),
                    ),
                    const Gap(6),
                    PrimaryButton(
                      size: ButtonSize.small,
                      onPressed: () async {
                        setState(() => _saveOffer = null);
                        await offer.save();
                      },
                      child: Text(offer.isUpdate ? 'Update' : 'Save'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return StreamBuilder<String>(
      stream: widget.ui.changes,
      builder: (context, _) => ListenableBuilder(
        listenable: c,
        builder: (context, _) {
          final err = c.lastError;
          return Stack(
            fit: StackFit.expand,
            children: [
              AgentOverlay(
                tab: widget.tab,
                style: widget.ui.overlayStyle(),
                child: ChromiumView(
                  controller: c,
                  autofocus: true,
                  ignoreKey: isBrowserShortcut,
                ),
              ),
              if (c.isCrashed || err != null)
                ColoredBox(
                  color: scheme.background,
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          AppIcons.ghost,
                          size: 40,
                          color: scheme.mutedForeground,
                        ),
                        const Gap(12),
                        Text(
                          c.isCrashed
                              ? 'This page crashed'
                              : 'This site can’t be reached',
                        ).large.semiBold,
                        if (err != null)
                          Text('${err.errorText} (${err.errorCode})').muted,
                        const Gap(16),
                        PrimaryButton(
                          onPressed: () => c.reload(),
                          child: const Text('Reload'),
                        ),
                      ],
                    ),
                  ),
                ),
              if (_saveOffer != null) _savePrompt(_saveOffer!),
            ],
          );
        },
      ),
    );
  }
}
