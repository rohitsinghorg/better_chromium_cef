import 'dart:async';
import 'dart:convert';

import '../spaces/space.dart';
import 'agent.dart';

/// One tool an AI agent can call, described with JSON Schema.
class AgentToolDefinition {
  const AgentToolDefinition(this.name, this.description, this.inputSchema);

  final String name;
  final String description;

  /// JSON Schema (object) for the arguments.
  final Map<String, Object?> inputSchema;

  /// MCP `tools/list` entry.
  Map<String, Object?> toMcp() => {
    'name': name,
    'description': description,
    'inputSchema': inputSchema,
  };

  /// OpenAI / OpenAI-compatible (Ollama, LM Studio, vLLM, DeepSeek, ...)
  /// function-calling entry.
  Map<String, Object?> toOpenAi() => {
    'type': 'function',
    'function': {
      'name': name,
      'description': description,
      'parameters': inputSchema,
    },
  };

  /// Anthropic Messages API tool entry.
  Map<String, Object?> toAnthropic() => {
    'name': name,
    'description': description,
    'input_schema': inputSchema,
  };
}

/// One piece of a tool result: text or a PNG image (base64).
class AgentToolContent {
  const AgentToolContent.text(this.text) : imageBase64 = null, mimeType = null;
  const AgentToolContent.image(this.imageBase64, {this.mimeType = 'image/png'})
    : text = null;

  final String? text;
  final String? imageBase64;
  final String? mimeType;

  Map<String, Object?> toMcp() => text != null
      ? {'type': 'text', 'text': text}
      : {'type': 'image', 'data': imageBase64, 'mimeType': mimeType};
}

class AgentToolResult {
  const AgentToolResult(this.content, {this.isError = false});
  AgentToolResult.text(String text, {bool isError = false})
    : this([AgentToolContent.text(text)], isError: isError);

  final List<AgentToolContent> content;
  final bool isError;

  /// Plain-text form (images summarised), e.g. for OpenAI tool messages.
  String get asText => content
      .map(
        (c) =>
            c.text ??
            '[image ${c.mimeType}, ${c.imageBase64!.length} base64 chars]',
      )
      .join('\n');

  Map<String, Object?> toMcp() => {
    'content': [for (final c in content) c.toMcp()],
    'isError': isError,
  };
}

/// The browser's agent capabilities as model-agnostic tools.
///
/// Used three ways: in-process function calling ([definitions] +
/// [call]), the MCP server ([AgentServer]) and the `bcef` command line.
/// Every tool works in an agent-owned space (`task`, default `agent`) on an
/// agent-owned tab (`page`, default `p1`); the user's own tabs are untouched.
class AgentTools {
  AgentTools(this.browser);

  final AgentBrowser browser;

  static const _taskSchema = {
    'type': 'string',
    'description': 'Task / space name. Reusing a name continues that task. Default "agent".',
  };
  static const _pageSchema = {
    'type': 'string',
    'description': 'Page (tab) label inside the task. Default "p1".',
  };
  static const _targetSchema = {
    'type': 'string',
    'description':
        'Element: an @ref from page_snapshot or page_find (e.g. "@12"), '
        'role=button[name="Sign in"], "text=Sign in", or a CSS selector.',
  };

  static Map<String, Object?> _schema(
    Map<String, Object?> props, [
    List<String> required = const [],
  ]) => {
    'type': 'object',
    'properties': {'task': _taskSchema, 'page': _pageSchema, ...props},
    if (required.isNotEmpty) 'required': required,
    'additionalProperties': false,
  };

  /// Every tool, in a stable order.
  static final List<AgentToolDefinition> definitions = [
    AgentToolDefinition(
      'page_goto',
      'Open a URL in the agent tab (opens the task/tab if needed) and wait for it to load.',
      _schema(
        {
          'url': {'type': 'string'},
          'timeout_ms': {'type': 'integer', 'description': 'Default 30000'},
        },
        ['url'],
      ),
    ),
    AgentToolDefinition(
      'page_snapshot',
      'Text outline of the page. Interactive elements get refs like @12 to use with page_click / page_fill. '
          'Call again after the page changes.',
      _schema({
        'full_page': {
          'type': 'boolean',
          'description': 'Whole document instead of the visible viewport.',
        },
        'source': {
          'type': 'string',
          'enum': ['auto', 'accessibility', 'dom'],
          'description':
              'auto (default): Chromium accessibility tree, including cross-origin iframes; '
              'dom: page-JavaScript outline.',
        },
      }),
    ),
    AgentToolDefinition(
      'page_find',
      'Find elements by accessible role and/or name (page and all iframes) without a full snapshot. '
          'Returns refs like @31 for page_click / page_fill.',
      _schema({
        'role': {
          'type': 'string',
          'description':
              'e.g. button, link, textbox, checkbox, combobox, tab, menuitem',
        },
        'name': {
          'type': 'string',
          'description': 'Accessible name. Exact match first (ignoring case), else names containing it.',
        },
        'exact': {'type': 'boolean'},
      }),
    ),
    AgentToolDefinition(
      'page_click',
      'Click an element (trusted mouse input, scrolls it into view).',
      _schema(
        {
          'target': _targetSchema,
          'double': {'type': 'boolean'},
        },
        ['target'],
      ),
    ),
    AgentToolDefinition(
      'page_fill',
      'Replace the value of a text field.',
      _schema(
        {
          'target': _targetSchema,
          'value': {'type': 'string'},
        },
        ['target', 'value'],
      ),
    ),
    AgentToolDefinition(
      'page_type',
      'Type text into the focused element, key by key.',
      _schema(
        {
          'text': {'type': 'string'},
        },
        ['text'],
      ),
    ),
    AgentToolDefinition(
      'page_press',
      'Press a key or chord, e.g. "Enter", "Tab", "ArrowDown", "Control+A".',
      _schema(
        {
          'keys': {'type': 'string'},
        },
        ['keys'],
      ),
    ),
    AgentToolDefinition(
      'page_select',
      'Choose options of a <select> by value or visible text.',
      _schema(
        {
          'target': _targetSchema,
          'values': {
            'type': 'array',
            'items': {'type': 'string'},
          },
        },
        ['target', 'values'],
      ),
    ),
    AgentToolDefinition(
      'page_hover',
      'Move the mouse over an element.',
      _schema({'target': _targetSchema}, ['target']),
    ),
    AgentToolDefinition(
      'page_scroll',
      'Scroll the page with the mouse wheel (pixels, positive = down).',
      _schema({
        'dy': {'type': 'number'},
        'dx': {'type': 'number'},
      }),
    ),
    AgentToolDefinition(
      'page_wait_for',
      'Wait until an element exists.',
      _schema(
        {
          'selector': _targetSchema,
          'timeout_ms': {'type': 'integer'},
        },
        ['selector'],
      ),
    ),
    AgentToolDefinition(
      'page_evaluate',
      'Run a JavaScript expression in the page and return its JSON value.',
      _schema(
        {
          'expression': {'type': 'string'},
        },
        ['expression'],
      ),
    ),
    AgentToolDefinition(
      'page_screenshot',
      'PNG screenshot of the agent tab.',
      _schema({
        'full_page': {'type': 'boolean'},
      }),
    ),
    AgentToolDefinition(
      'page_fetch',
      'HTTP request from inside the page (its cookies, origin and CORS rules).',
      _schema(
        {
          'url': {'type': 'string'},
          'method': {'type': 'string'},
          'headers': {
            'type': 'object',
            'additionalProperties': {'type': 'string'},
          },
          'body': {'type': 'string'},
        },
        ['url'],
      ),
    ),
    AgentToolDefinition(
      'page_upload',
      'Set files on an <input type=file> (absolute paths).',
      _schema(
        {
          'target': _targetSchema,
          'paths': {
            'type': 'array',
            'items': {'type': 'string'},
          },
        },
        ['target', 'paths'],
      ),
    ),
    AgentToolDefinition(
      'page_back',
      'Go back in the agent tab history.',
      _schema({}),
    ),
    AgentToolDefinition(
      'page_list',
      'List the tabs of a task with their labels, titles and URLs.',
      _schema({}),
    ),
    AgentToolDefinition('page_close', 'Close an agent tab.', _schema({})),
    AgentToolDefinition(
      'task_hand_off',
      'Ask the human to act in the browser (log in, solve a CAPTCHA, confirm a purchase). Returns immediately; '
          'then call task_wait_for_user.',
      _schema(
        {
          'reason': {'type': 'string'},
        },
        ['reason'],
      ),
    ),
    AgentToolDefinition(
      'task_wait_for_user',
      'Wait until the human gives control back (after task_hand_off).',
      _schema({
        'timeout_s': {'type': 'integer', 'description': 'Default 300'},
      }),
    ),
    AgentToolDefinition(
      'task_finish',
      'Finish the task: close its tabs except those listed in keep (they are handed to the user).',
      _schema({
        'keep': {
          'type': 'array',
          'items': {'type': 'string'},
        },
      }),
    ),
    AgentToolDefinition(
      'browser_status',
      'Spaces, tabs and which ones are agent tasks.',
      _schema({}),
    ),
  ];

  /// OpenAI-compatible `tools` array.
  static List<Map<String, Object?>> get openAiTools => [
    for (final d in definitions) d.toOpenAi(),
  ];

  /// Anthropic `tools` array.
  static List<Map<String, Object?>> get anthropicTools => [
    for (final d in definitions) d.toAnthropic(),
  ];

  final Map<String, Completer<void>> _handOffs = {};

  /// Runs [name] with JSON [args]. Never throws: failures come back as an
  /// error result the model can read.
  Future<AgentToolResult> call(String name, Map<String, Object?> args) async {
    try {
      return await _call(name, args);
    } on AgentException catch (e) {
      return AgentToolResult.text('${e.code}: ${e.message}', isError: true);
    } on ArgumentError catch (e) {
      return AgentToolResult.text(
        'Invalid arguments: ${e.message}',
        isError: true,
      );
    } on Object catch (e) {
      return AgentToolResult.text('Error: $e', isError: true);
    }
  }

  String _str(Map<String, Object?> a, String key, [String? fallback]) {
    final v = a[key];
    if (v is String && v.isNotEmpty) return v;
    if (fallback != null) return fallback;
    throw ArgumentError('"$key" is required');
  }

  Future<AgentTask> _task(Map<String, Object?> a) =>
      browser.taskSpace(_str(a, 'task', 'agent'));

  Future<AgentPage> _page(Map<String, Object?> a) async =>
      (await _task(a)).page(_str(a, 'page', 'p1'));

  AgentToolResult _ok(String text) => AgentToolResult.text(text);

  Future<AgentToolResult> _call(String name, Map<String, Object?> a) async {
    switch (name) {
      case 'page_goto':
        final page = await _page(a);
        final ms = (a['timeout_ms'] as num?)?.toInt();
        await page.goto(
          _str(a, 'url'),
          timeout: ms == null ? null : Duration(milliseconds: ms),
        );
        return _ok('Loaded ${page.url}\nTitle: ${page.title}');
      case 'page_snapshot':
        final snap = await (await _page(a)).snapshot(
          fullPage: a['full_page'] == true,
          source: SnapshotSource.values.firstWhere(
            (s) => s.name == a['source'],
            orElse: () => SnapshotSource.auto,
          ),
        );
        return _ok(snap.text);
      case 'page_find':
        final role = a['role'] as String?;
        final name = a['name'] as String?;
        if ((role == null || role.isEmpty) && (name == null || name.isEmpty)) {
          throw ArgumentError('"role" or "name" is required');
        }
        final found = await (await _page(a)).find(
          role: role == null || role.isEmpty ? null : role,
          name: name,
          exact: a['exact'] == true,
        );
        if (found.isEmpty) {
          return AgentToolResult.text(
            '${AgentErrorCode.notFound}: no ${role ?? 'element'}'
            '${name == null ? '' : ' named "$name"'}',
            isError: true,
          );
        }
        return _ok(
          found
              .map(
                (n) =>
                    '$n${n.value == null ? '' : ' value="${n.value}"'}'
                    '${n.checked ? ' [checked]' : ''}${n.disabled ? ' [disabled]' : ''}',
              )
              .join('\n'),
        );
      case 'page_click':
        final page = await _page(a);
        await page.click(
          _str(a, 'target'),
          clickCount: a['double'] == true ? 2 : 1,
        );
        return _ok('Clicked ${a['target']}. Now at ${page.url}');
      case 'page_fill':
        await (await _page(a))
            .fill(_str(a, 'target'), a['value'] as String? ?? '');
        return _ok('Filled ${a['target']}');
      case 'page_type':
        await (await _page(a)).type(_str(a, 'text'));
        return _ok('Typed ${(a['text'] as String).length} characters');
      case 'page_press':
        await (await _page(a)).press(_str(a, 'keys'));
        return _ok('Pressed ${a['keys']}');
      case 'page_select':
        final values = [for (final v in a['values'] as List? ?? const []) '$v'];
        final chosen = await (await _page(a)).select(_str(a, 'target'), values);
        return _ok('Selected ${jsonEncode(chosen)}');
      case 'page_hover':
        await (await _page(a)).hover(_str(a, 'target'));
        return _ok('Hovering ${a['target']}');
      case 'page_scroll':
        await (await _page(a)).scroll(
          dx: (a['dx'] as num?)?.toDouble() ?? 0,
          dy: (a['dy'] as num?)?.toDouble() ?? 600,
        );
        return _ok('Scrolled');
      case 'page_wait_for':
        final ms = (a['timeout_ms'] as num?)?.toInt();
        await (await _page(a)).waitForSelector(
          _str(a, 'selector'),
          timeout: ms == null ? null : Duration(milliseconds: ms),
        );
        return _ok('Found ${a['selector']}');
      case 'page_evaluate':
        final value = await (await _page(a)).evaluate(_str(a, 'expression'));
        return _ok(jsonEncode(value));
      case 'page_screenshot':
        final png = await (await _page(a))
            .screenshot(fullPage: a['full_page'] == true);
        return AgentToolResult([AgentToolContent.image(base64Encode(png))]);
      case 'page_fetch':
        final headers = <String, String>{
          for (final e in ((a['headers'] as Map?) ?? const {}).entries)
            '${e.key}': '${e.value}',
        };
        final r = await (await _page(a)).fetch(
          _str(a, 'url'),
          method: _str(a, 'method', 'GET'),
          headers: headers,
          body: a['body'] as String?,
        );
        final body = r.body.length > 100000
            ? '${r.body.substring(0, 100000)}\n…(truncated)'
            : r.body;
        return _ok('HTTP ${r.status}\n$body');
      case 'page_upload':
        final paths = [for (final p in a['paths'] as List? ?? const []) '$p'];
        await (await _page(a)).setInputFiles(_str(a, 'target'), paths);
        return _ok('Set ${paths.length} file(s)');
      case 'page_back':
        await (await _page(a)).back();
        return _ok('Back');
      case 'page_list':
        final task = await _task(a);
        return _ok(
          const JsonEncoder.withIndent('  ').convert([
            for (final p in task.pages())
              {
                'page': p.label,
                'title': p.title,
                'url': p.url,
                'owner': p.tab.owner.name,
              },
          ]),
        );
      case 'page_close':
        await (await _page(a)).close();
        return _ok('Closed');
      case 'task_hand_off':
        final task = await _task(a);
        final done = Completer<void>();
        _handOffs[task.space.id] = done;
        unawaited(
          task.handOff(_str(a, 'reason')).then((_) {
            if (!done.isCompleted) done.complete();
          }),
        );
        return _ok(
          'Waiting for the user in "${task.space.name}". Call task_wait_for_user next.',
        );
      case 'task_wait_for_user':
        final task = await _task(a);
        final waiting = _handOffs[task.space.id];
        if (waiting == null || task.space.control == SpaceControl.agent) {
          return _ok('The agent has control.');
        }
        final seconds = (a['timeout_s'] as num?)?.toInt() ?? 300;
        try {
          await waiting.future.timeout(Duration(seconds: seconds));
          _handOffs.remove(task.space.id);
          return _ok('The user returned control.');
        } on TimeoutException {
          return _ok(
            'Still waiting for the user after ${seconds}s. Call task_wait_for_user again.',
          );
        }
      case 'task_finish':
        final keep = [for (final k in a['keep'] as List? ?? const []) '$k'];
        await (await _task(a)).finish(keep: keep);
        return _ok('Finished');
      case 'browser_status':
        return _ok(
          const JsonEncoder.withIndent('  ').convert({
            'spaces': [
              for (final s in browser.spaces.spaces)
                {
                  'name': s.name,
                  'agent': s.createdBy == TabOwner.agent,
                  'status': s.status.name,
                  'control': s.control.name,
                  'tabs': [
                    for (final t in s.tabs)
                      {
                        'label': t.label,
                        'owner': t.owner.name,
                        // User tabs are not disclosed beyond their count.
                        if (t.owner == TabOwner.agent) 'title': t.title,
                        if (t.owner == TabOwner.agent) 'url': t.url,
                      },
                  ],
                },
            ],
          }),
        );
      default:
        return AgentToolResult.text('Unknown tool "$name"', isError: true);
    }
  }
}
