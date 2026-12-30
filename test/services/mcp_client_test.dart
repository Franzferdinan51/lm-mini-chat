import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lm_mini_chat/services/mcp_client.dart';

void main() {
  const server = McpServerConfig(
    id: 'github',
    name: 'GitHub',
    url: 'https://mcp.example.test/mcp',
    token: 'secret-token',
  );

  test('initializes, fetches tools and reuses the MCP session', () async {
    final requests = <Map<String, dynamic>>[];
    final client = MockClient((request) async {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      requests.add({
        'method': body['method'],
        'auth': request.headers['Authorization'],
        'session': request.headers['Mcp-Session-Id'],
      });
      switch (body['method']) {
        case 'initialize':
          return http.Response(
            jsonEncode({
              'jsonrpc': '2.0',
              'id': body['id'],
              'result': {'protocolVersion': '2024-11-05'},
            }),
            200,
            headers: {
              'content-type': 'application/json',
              'mcp-session-id': 'sess-1',
            },
          );
        case 'notifications/initialized':
          return http.Response('', 202);
        case 'tools/list':
          return http.Response(
            jsonEncode({
              'jsonrpc': '2.0',
              'id': body['id'],
              'result': {
                'tools': [
                  {
                    'name': 'search_repos',
                    'description': 'Search repositories',
                    'inputSchema': {
                      'type': 'object',
                      'properties': {
                        'q': {'type': 'string'}
                      }
                    },
                  }
                ]
              },
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        default:
          return http.Response('not found', 404);
      }
    });

    final tools = await McpClient(client: client).listTools(server);

    expect(tools, hasLength(1));
    expect(tools.single.serverId, 'github');
    expect(tools.single.name, 'search_repos');
    expect(tools.single.inputSchema['type'], 'object');
    final listRequest = requests.firstWhere((r) => r['method'] == 'tools/list');
    expect(listRequest['auth'], 'Bearer secret-token');
    expect(listRequest['session'], 'sess-1');
  });

  test('callTool parses SSE responses and flattens text content', () async {
    final client = MockClient((request) async {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      if (body['method'] == 'initialize') {
        final event = jsonEncode({
          'jsonrpc': '2.0',
          'id': body['id'],
          'result': <String, dynamic>{},
        });
        return http.Response(
          'data: $event\n\n',
          200,
          headers: {
            'content-type': 'text/event-stream',
            'mcp-session-id': 'sess-2',
          },
        );
      }
      if (body['method'] == 'notifications/initialized') {
        return http.Response('', 202);
      }
      if (body['method'] == 'tools/call') {
        final event = jsonEncode({
          'jsonrpc': '2.0',
          'id': body['id'],
          'result': {
            'content': [
              {'type': 'text', 'text': '42 results'}
            ]
          },
        });
        return http.Response(
          'data: $event\n\n',
          200,
          headers: {'content-type': 'text/event-stream'},
        );
      }
      return http.Response('bad', 500);
    });

    final result = await McpClient(client: client)
        .callTool(server, 'search_repos', {'q': 'flutter'});
    expect(result, '42 results');
  });

  test('surfaces HTTP errors with the server name', () async {
    final client = MockClient((_) async => http.Response('unauthorized', 401));
    await expectLater(
      McpClient(client: client).listTools(server),
      throwsA(
        isA<McpException>().having(
          (e) => e.message,
          'message',
          contains('GitHub returned HTTP 401'),
        ),
      ),
    );
  });

  test('callTool treats an isError result as a failed tool call', () async {
    final client = MockClient((request) async {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      switch (body['method']) {
        case 'initialize':
          return http.Response(
            jsonEncode({
              'jsonrpc': '2.0',
              'id': body['id'],
              'result': <String, dynamic>{},
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        case 'notifications/initialized':
          return http.Response('', 202);
        case 'tools/call':
          return http.Response(
            jsonEncode({
              'jsonrpc': '2.0',
              'id': body['id'],
              'result': {
                'isError': true,
                'content': [
                  {'type': 'text', 'text': 'Repository not found'}
                ],
              },
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        default:
          return http.Response('bad', 500);
      }
    });
    await expectLater(
      McpClient(client: client).callTool(server, 'search_repos', {'q': 'x'}),
      throwsA(
        isA<McpException>().having(
          (e) => e.message,
          'message',
          contains('Repository not found'),
        ),
      ),
    );
  });
}
