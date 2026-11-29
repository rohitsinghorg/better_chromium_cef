import 'dart:convert';
import 'dart:io';

import 'package:better_chromium_cef/better_chromium_cef.dart';
import 'package:better_chromium_cef/src/native_bridge.dart';
import 'package:flutter_test/flutter_test.dart';

/// Real HTTP inside flutter_test (which otherwise stubs HttpClient).
class _RealHttp extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AgentServer server;
  late SpaceManager spaces;

  setUp(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(NativeBridge.channel, (call) async {
          final a =
              jsonDecode(call.arguments as String) as Map<String, dynamic>;
          return switch (call.method) {
            'initialize' => jsonEncode({
              'cefVersion': 'x',
              'chromiumVersion': '158',
            }),
            'createProfile' => jsonEncode({'profileId': a['profileId']}),
            'createBrowser' => jsonEncode({'browserId': 1, 'textureId': 1}),
            _ => 'null',
          };
        });
    spaces = SpaceManager();
    await spaces.createSpace(
      name: 'Personal',
      initialUrl: 'https://private.example/',
    );
    server = await HttpOverrides.runWithHttpOverrides(
      () =>
          AgentServer.start(AgentTools(AgentBrowser(spaces)), token: 'secret'),
      _RealHttp(),
    );
  });

  tearDown(() => server.close());

  test('tool definitions export to MCP, OpenAI and Anthropic shapes', () {
    final names = AgentTools.definitions.map((d) => d.name).toSet();
    expect(
      names,
      containsAll([
        'page_goto',
        'page_snapshot',
        'page_click',
        'page_fill',
        'task_hand_off',
        'task_finish',
      ]),
    );
    expect(names.length, AgentTools.definitions.length, reason: 'unique names');
    final openai = AgentTools.openAiTools.first;
    expect(openai['type'], 'function');
    expect((openai['function'] as Map)['parameters'], isA<Map>());
    expect(
      AgentTools.anthropicTools.first.keys,
      containsAll(['name', 'description', 'input_schema']),
    );
  });

  test('MCP JSON-RPC: initialize, list, call, errors, notifications', () async {
    final init = jsonDecode(
      (await server.handleMcp(
        jsonEncode({
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'initialize',
          'params': {
            'protocolVersion': '2025-03-26',
            'capabilities': {},
            'clientInfo': {'name': 't', 'version': '1'},
          },
        }),
      ))!,
    ) as Map;
    expect(init['result']['protocolVersion'], '2025-03-26');
    expect(init['result']['serverInfo']['name'], 'better-chromium');
    expect(init['result']['instructions'], contains('page_snapshot'));

    expect(
      await server.handleMcp(
        jsonEncode({'jsonrpc': '2.0', 'method': 'notifications/initialized'}),
      ),
      isNull,
    );

    final list = jsonDecode(
      (await server.handleMcp(
        jsonEncode({'jsonrpc': '2.0', 'id': 2, 'method': 'tools/list'}),
      ))!,
    ) as Map;
    expect(
      (list['result']['tools'] as List).length,
      AgentTools.definitions.length,
    );

    final status = jsonDecode(
      (await server.handleMcp(
        jsonEncode({
          'jsonrpc': '2.0',
          'id': 3,
          'method': 'tools/call',
          'params': {'name': 'browser_status', 'arguments': {}},
        }),
      ))!,
    ) as Map;
    final text = status['result']['content'][0]['text'] as String;
    expect(text, contains('Personal'));
    expect(
      text,
      isNot(contains('private.example')),
      reason: "user tabs' URLs are not disclosed",
    );

    final unknownTool = jsonDecode(
      (await server.handleMcp(
        jsonEncode({
          'jsonrpc': '2.0',
          'id': 4,
          'method': 'tools/call',
          'params': {'name': 'nope', 'arguments': {}},
        }),
      ))!,
    ) as Map;
    expect(unknownTool['result']['isError'], isTrue);

    final unknownMethod = jsonDecode(
      (await server.handleMcp(
        jsonEncode({'jsonrpc': '2.0', 'id': 5, 'method': 'x/y'}),
      ))!,
    ) as Map;
    expect(unknownMethod['error']['code'], -32601);

    final batch = jsonDecode(
      (await server.handleMcp(
        jsonEncode([
          {'jsonrpc': '2.0', 'id': 6, 'method': 'ping'},
          {'jsonrpc': '2.0', 'method': 'notifications/cancelled'},
        ]),
      ))!,
    ) as List;
    expect(batch.single['id'], 6);
  });

  test(
    'HTTP: token required, browser origins refused, MCP and REST work',
    () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final client = HttpClient();
        Future<(int, String)> post(
          String path,
          String body, {
          Map<String, String> headers = const {},
        }) async {
          final req = await client.post('127.0.0.1', server.port, path);
          headers.forEach(req.headers.set);
          req.write(body);
          final res = await req.close();
          return (res.statusCode, await utf8.decodeStream(res));
        }

        final ping = jsonEncode({'jsonrpc': '2.0', 'id': 1, 'method': 'ping'});
        expect((await post('/mcp', ping)).$1, 401);
        expect(
          (await post(
            '/mcp',
            ping,
            headers: {'Authorization': 'Bearer wrong'},
          )).$1,
          401,
        );
        expect(
          (await post(
            '/mcp',
            ping,
            headers: {
              'Authorization': 'Bearer secret',
              'Origin': 'https://evil.example',
            },
          )).$1,
          403,
        );
        final ok = await post(
          '/mcp',
          ping,
          headers: {'Authorization': 'Bearer secret'},
        );
        expect(ok.$1, 200);
        expect(jsonDecode(ok.$2)['id'], 1);

        final rest = await post(
          '/v1/tools/browser_status?format=text',
          '{}',
          headers: {'Authorization': 'Bearer secret'},
        );
        expect(rest.$1, 200);
        expect(rest.$2, contains('Personal'));
        client.close();
      }, _RealHttp());
    },
  );

  test('bcef shell script: CLI and MCP stdio bridge', () async {
    if (Platform.isWindows) return;
    final dir = await Directory.systemTemp.createTemp('bcef-kit');
    await server.installAgentKit(directory: dir);
    expect(
      File('${dir.path}/SKILL.md').readAsStringSync(),
      contains('name: better-chromium'),
    );
    final mode = (await Process.run('stat', [
      '-f',
      '%Lp',
      '${dir.path}/agent.json',
    ])).stdout.toString().trim();
    expect(mode, '600', reason: 'token file is private');

    final status = await Process.run('sh', ['${dir.path}/bcef', 'status']);
    expect(status.exitCode, 0, reason: '${status.stderr}');
    expect(status.stdout, contains('Personal'));

    final bridge = await Process.start('sh', ['${dir.path}/bcef', 'mcp']);
    bridge.stdin.writeln(
      jsonEncode({
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'initialize',
        'params': {'protocolVersion': '2025-06-18'},
      }),
    );
    bridge.stdin.writeln(
      jsonEncode({'jsonrpc': '2.0', 'method': 'notifications/initialized'}),
    );
    bridge.stdin.writeln(
      jsonEncode({'jsonrpc': '2.0', 'id': 2, 'method': 'tools/list'}),
    );
    await bridge.stdin.close();
    final lines = await bridge.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .toList();
    expect(lines, hasLength(2), reason: 'notification gets no reply');
    expect(
      jsonDecode(lines[0])['result']['serverInfo']['name'],
      'better-chromium',
    );
    expect((jsonDecode(lines[1])['result']['tools'] as List), isNotEmpty);

    // When the browser is gone the bridge still answers with an error.
    await AgentKit.uninstallConnection(directory: dir);
    final offline = await Process.start('sh', ['${dir.path}/bcef', 'mcp']);
    offline.stdin.writeln(
      jsonEncode({'jsonrpc': '2.0', 'id': 9, 'method': 'tools/list'}),
    );
    await offline.stdin.close();
    final reply = jsonDecode(
      await offline.stdout.transform(utf8.decoder).join(),
    );
    expect(reply['id'], 9);
    expect(reply['error']['message'], contains('not running'));
    await dir.delete(recursive: true);
  });
}
