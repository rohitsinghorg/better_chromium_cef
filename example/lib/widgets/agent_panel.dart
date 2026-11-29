import 'package:better_chromium_cef/better_chromium_cef.dart';

import '../icons.dart';

import 'package:shadcn_flutter/shadcn_flutter.dart';

import '../theme.dart';

/// Demonstrates the agent API: its own space, snapshot refs, trusted clicks
/// (shown with the agent cursor), hand-off to the human and finish.
class AgentPanel extends StatefulWidget {
  const AgentPanel({
    super.key,
    required this.agent,
    required this.accent,
    required this.onClose,
  });
  final AgentBrowser agent;
  final Color accent;
  final VoidCallback onClose;

  @override
  State<AgentPanel> createState() => _AgentPanelState();
}

class _AgentPanelState extends State<AgentPanel> {
  final url = TextEditingController(text: 'https://example.com');
  final log = <String>[];
  String snapshot = '';
  bool running = false;
  AgentTask? task;

  void _log(String line) {
    if (mounted) setState(() => log.add(line));
  }

  Future<void> _run(Future<void> Function(AgentTask task) body) async {
    setState(() => running = true);
    try {
      final t = task ??= await widget.agent.taskSpace(
        'Agent demo',
        activate: true,
      );
      widget.agent.spaces.activate(t.space);
      await body(t);
    } catch (e) {
      _log('✗ $e');
    } finally {
      if (mounted) setState(() => running = false);
    }
  }

  Future<void> _demo() => _run((t) async {
    final page = await t.page('p1');
    _log('→ goto ${url.text}');
    await page.goto(url.text);
    final snap = await page.snapshot(fullPage: true);
    setState(() => snapshot = snap.text);
    _log('✓ snapshot · ${snap.nodes.length} interactive elements');
    await Future<void>.delayed(const Duration(milliseconds: 600));
    final link = snap.nodes
        .where((n) => n.role == 'link' && n.name.trim().length > 3)
        .firstOrNull;
    if (link != null) {
      _log('→ hover + click $link');
      await page.hover(link.ref);
      await Future<void>.delayed(const Duration(milliseconds: 700));
      await page.click(link.ref);
      await page.waitForLoad();
      _log('✓ now at ${page.url}');
    }
  });

  Future<void> _handOff() => _run((t) async {
    _log('→ handOff · waiting for you');
    await t.handOff('Check the page, then return control');
    _log('✓ control returned');
  });

  Future<void> _snapshot() => _run((t) async {
    final page = await t.page('p1');
    final snap = await page.snapshot(fullPage: true);
    setState(() => snapshot = snap.text);
  });

  Future<void> _finish() => _run((t) async {
    await t.finish(keep: ['p1']);
    task = null;
    _log('✓ finished · p1 handed to you');
  });

  @override
  void dispose() {
    url.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final accent = widget.accent;
    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 8, 8, 8),
      child: Glass(
        radius: 16,
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                AgentCursorGlyph(
                  style: AgentCursorStyle.sparkle,
                  color: accent,
                  size: 16,
                ),
                const Gap(8),
                const Text('Agent').semiBold,
                const Gap(8),
                if (running)
                  SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(size: 14, color: accent),
                  ),
                const Spacer(),
                HoverIconButton(
                  icon: const Icon(AppIcons.x, size: 14),
                  size: ButtonSize.xSmall,
                  onPressed: widget.onClose,
                ),
              ],
            ),
            const Gap(4),
            const Text('Works in its own space. Take control any time.')
                .xSmall
                .muted,
            const Gap(12),
            TextField(controller: url, placeholder: const Text('Start URL')),
            const Gap(8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                PrimaryButton(
                  size: ButtonSize.small,
                  onPressed: running ? null : _demo,
                  leading: const Icon(AppIcons.play, size: 13),
                  child: const Text('Run demo'),
                ),
                OutlineButton(
                  size: ButtonSize.small,
                  onPressed: running ? null : _snapshot,
                  child: const Text('Snapshot'),
                ),
                OutlineButton(
                  size: ButtonSize.small,
                  onPressed: running ? null : _handOff,
                  child: const Text('Hand off'),
                ),
                OutlineButton(
                  size: ButtonSize.small,
                  onPressed: running || task == null ? null : _finish,
                  child: const Text('Finish'),
                ),
              ],
            ),
            const Gap(14),
            const Text('Log').xSmall.muted,
            const Gap(4),
            SizedBox(
              height: 110,
              child: ListView(
                reverse: true,
                children: [for (final l in log.reversed) Text(l).xSmall.mono],
              ),
            ),
            const Gap(10),
            const Text('Snapshot').xSmall.muted,
            const Gap(4),
            Expanded(
              child: SingleChildScrollView(
                child: SelectableText(
                  snapshot.isEmpty
                      ? 'Run the demo to see the page outline.'
                      : snapshot,
                  style: const TextStyle(
                    fontSize: 11,
                    fontFamily: 'monospace',
                    height: 1.45,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
