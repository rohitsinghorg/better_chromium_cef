import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'agent_tools.dart';
import 'agent_kit.dart';

/// Exposes [AgentTools] to external agents on `127.0.0.1`:
///
/// * `POST /mcp`: Model Context Protocol (Streamable HTTP, JSON responses).
///   Works with Claude Code, Codex, Cursor, OpenCode and any MCP client
///   that supports HTTP servers. Clients that only launch stdio servers use
///   the `bcef mcp` bridge written by [installAgentKit].
/// * `GET /v1/tools`, `POST /v1/tools/<name>`: plain JSON for scripts and
///   the `bcef` command line.
///
/// Every request needs `Authorization: Bearer <token>`. Requests carrying a
/// browser `Origin` header are refused, so web pages (including pages open
/// in this browser) cannot drive the agent.
class AgentServer {
  AgentServer._(this.tools, this._server, this.token);

  final AgentTools tools;
  final HttpServer _server;

  /// Secret clients must send as a bearer token.
  final String token;

  static const protocolVersions = ['2025-06-18', '2025-03-26', '2024-11-05'];
  static const serverName = 'better-chromium';

  int get port => _server.port;
  Uri get baseUrl => Uri.parse('http://127.0.0.1:$port');
  Uri get mcpUrl => baseUrl.replace(path: '/mcp');

  /// Starts the server. [port] 0 picks a free port; pass a fixed port if
  /// your agents are configured with a static URL.
  static Future<AgentServer> start(
    AgentTools tools, {
    int port = 0,
    String? token,
  }) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    final t = token ?? _randomToken();
    final s = AgentServer._(tools, server, t);
    server.listen(s._handle);
    return s;
  }

  static String _randomToken() {
    final r = Random.secure();
    return List.generate(
      32,
      (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  Future<void> close() => _server.close(force: true);

  /// Writes the connection file and the `bcef` CLI / MCP bridge (see
  /// [AgentKit]). Returns the directory.
  Future<Directory> installAgentKit({Directory? directory}) =>
      AgentKit.install(this, directory: directory);

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    try {
      // DNS-rebinding / web page protection.
      final host = req.headers.host ?? '';
      if (host != '127.0.0.1' && host != 'localhost') {
        return await _send(res, 403, {'error': 'forbidden host'});
      }
      if (req.headers.value('origin') != null) {
        return await _send(res, 403, {
          'error': 'browser requests are not allowed',
        });
      }
      if (req.uri.path == '/health') {
        return await _send(res, 200, {'ok': true, 'server': serverName});
      }
      final auth = req.headers.value(HttpHeaders.authorizationHeader) ?? '';
      if (auth != 'Bearer $token') {
        return await _send(res, 401, {
          'error': 'missing or invalid bearer token',
        });
      }

      if (req.uri.path == '/mcp') {
        if (req.method != 'POST') {
          res.headers.set(HttpHeaders.allowHeader, 'POST');
          return await _send(res, 405, {'error': 'use POST'});
        }
        final body = await utf8.decodeStream(req);
        final reply = await handleMcp(body);
        if (reply == null) {
          res.statusCode = 202;
          await res.close();
          return;
        }
        return await _sendRaw(res, 200, reply);
      }

      if (req.uri.path == '/v1/tools' && req.method == 'GET') {
        return await _send(res, 200, [
          for (final d in AgentTools.definitions) d.toMcp(),
        ]);
      }
      if (req.uri.pathSegments.length == 3 &&
          req.uri.pathSegments[0] == 'v1' &&
          req.uri.pathSegments[1] == 'tools' &&
          req.method == 'POST') {
        final body = await utf8.decodeStream(req);
        final args = body.trim().isEmpty
            ? <String, Object?>{}
            : jsonDecode(body);
        if (args is! Map<String, Object?>) {
          return await _send(res, 400, {
            'error': 'arguments must be a JSON object',
          });
        }
        final result = await tools.call(req.uri.pathSegments[2], args);
        final status = result.isError ? 422 : 200;
        if (req.uri.queryParameters['format'] == 'text') {
          // CLI-friendly: text as-is, images saved to a temp PNG.
          final parts = <String>[];
          for (final c in result.content) {
            if (c.text != null) {
              parts.add(c.text!);
            } else {
              final file = File(
                '${Directory.systemTemp.path}${Platform.pathSeparator}'
                'bcef-${DateTime.now().millisecondsSinceEpoch}.png',
              );
              await file.writeAsBytes(base64Decode(c.imageBase64!));
              parts.add('Screenshot saved to ${file.path}');
            }
          }
          res.statusCode = status;
          res.headers.contentType = ContentType.text;
          res.write(parts.join('\n'));
          await res.close();
          return;
        }
        return await _send(res, status, result.toMcp());
      }
      return await _send(res, 404, {'error': 'not found'});
    } on FormatException catch (e) {
      return await _send(res, 400, {'error': 'invalid JSON: ${e.message}'});
    } on Object catch (e) {
      return await _send(res, 500, {'error': '$e'});
    }
  }

  Future<void> _send(HttpResponse res, int status, Object body) =>
      _sendRaw(res, status, jsonEncode(body));

  Future<void> _sendRaw(HttpResponse res, int status, String body) async {
    res.statusCode = status;
    res.headers.contentType = ContentType.json;
    res.write(body);
    await res.close();
  }

  /// Handles one MCP JSON-RPC message (or batch). Returns the JSON reply, or
  /// null for notifications. Exposed for tests and custom transports.
  Future<String?> handleMcp(String body) async {
    final decoded = jsonDecode(body);
    if (decoded is List) {
      final replies = <Object?>[];
      for (final m in decoded) {
        final r = await _rpc(m);
        if (r != null) replies.add(r);
      }
      return replies.isEmpty ? null : jsonEncode(replies);
    }
    final r = await _rpc(decoded);
    return r == null ? null : jsonEncode(r);
  }

  Future<Map<String, Object?>?> _rpc(Object? message) async {
    if (message is! Map<String, Object?>) {
      return _error(null, -32600, 'Invalid request');
    }
    final id = message['id'];
    final method = message['method'];
    final params = message['params'] is Map<String, Object?>
        ? message['params'] as Map<String, Object?>
        : const <String, Object?>{};
    if (method is! String) {
      return id == null ? null : _error(id, -32600, 'Invalid request');
    }
    // Notifications (no id) never get a reply.
    if (id == null) return null;
    switch (method) {
      case 'initialize':
        final requested = params['protocolVersion'];
        return _result(id, {
          'protocolVersion': protocolVersions.contains(requested)
              ? requested
              : protocolVersions.first,
          'capabilities': {
            'tools': {'listChanged': false},
          },
          'serverInfo': {'name': serverName, 'version': '0.2.0'},
          'instructions': agentInstructions,
        });
      case 'ping':
        return _result(id, {});
      case 'tools/list':
        return _result(id, {
          'tools': [for (final d in AgentTools.definitions) d.toMcp()],
        });
      case 'tools/call':
        final name = params['name'];
        if (name is! String) return _error(id, -32602, 'Missing tool name');
        final args = params['arguments'] is Map<String, Object?>
            ? params['arguments'] as Map<String, Object?>
            : const <String, Object?>{};
        final result = await tools.call(name, args);
        return _result(id, result.toMcp());
      default:
        return _error(id, -32601, 'Method not found: $method');
    }
  }

  Map<String, Object?> _result(Object? id, Object? result) => {
    'jsonrpc': '2.0',
    'id': id,
    'result': result,
  };

  Map<String, Object?> _error(Object? id, int code, String message) => {
    'jsonrpc': '2.0',
    'id': id,
    'error': {'code': code, 'message': message},
  };

  /// Usage guidance sent to MCP clients on initialize.
  static const agentInstructions = '''
You control a real Chromium browser that a person is also using.
- Work in your own task/tab (tool args "task" and "page"; defaults "agent"/"p1"). Never assume access to the user's tabs.
- Typical loop: page_goto -> page_snapshot -> page_click / page_fill (using @refs from the snapshot) -> page_snapshot again.
- @refs are only valid until the next snapshot or navigation.
- For logins, CAPTCHAs, 2FA or final purchase confirmation call task_hand_off with a reason, then task_wait_for_user.
- Call task_finish when done (pass "keep" to leave tabs open for the user).''';
}
