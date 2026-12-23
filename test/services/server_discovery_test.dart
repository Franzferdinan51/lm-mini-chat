import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:lm_mini_chat/services/server_discovery.dart';

import '../helpers.dart';

http.StreamedResponse jsonResponse(
  Object body, {
  int statusCode = 200,
}) {
  return http.StreamedResponse(
    Stream.value(utf8.encode(jsonEncode(body))),
    statusCode,
    headers: const {'content-type': 'application/json'},
  );
}

void main() {
  test('normalizeServerUrl adds scheme and /v1 and strips slashes', () {
    expect(
        normalizeServerUrl('192.168.1.20:1234'), 'http://192.168.1.20:1234/v1');
    expect(normalizeServerUrl('http://192.168.1.20:1234/'),
        'http://192.168.1.20:1234/v1');
    expect(normalizeServerUrl('http://192.168.1.20:1234/v1/'),
        'http://192.168.1.20:1234/v1');
    expect(normalizeServerUrl('https://proxy.example.com/openai/v1'),
        'https://proxy.example.com/openai/v1');
    expect(normalizeServerUrl('not a url'), isNull);
    expect(normalizeServerUrl(''), isNull);
    expect(normalizeServerUrl('ftp://host/v1'), isNull);
  });

  test('discovers loopback and still scans LAN for network instances', () async {
    var lanCalled = false;
    final client = StubHttpClient((request) async {
      if (request.url.host == '127.0.0.1' && request.url.path == '/v1/models') {
        return jsonResponse({
          'data': [
            {'id': 'muse-glimmer', 'owned_by': 'organization-owner'},
            {'id': 'text-embedding-nomic', 'owned_by': 'organization-owner'},
          ],
        });
      }
      if (request.url.host == '192.168.1.96' && request.url.port == 1234) {
        return jsonResponse({
          'data': [
            {'id': 'lan-chat'},
          ],
        });
      }
      return jsonResponse({'error': 'nope'}, statusCode: 404);
    });
    final discovery = ServerDiscoveryService(
      client: client,
      localAddresses: () async {
        lanCalled = true;
        return const ['192.168.1.5'];
      },
    );
    addTearDown(discovery.dispose);

    final results = await discovery.discover();
    expect(lanCalled, isTrue);
    // 127.0.0.1 wins over localhost, so the local server appears once.
    expect(results, hasLength(2));
    final server = results.first;
    expect(server.baseUrl, 'http://127.0.0.1:1234/v1');
    expect(server.source, 'local');
    expect(server.requiresAuth, isFalse);
    expect(server.models.map((m) => m.id),
        containsAll(['muse-glimmer', 'text-embedding-nomic']));
    // Embedding models are not offered as chat models.
    expect(server.chatModels.map((m) => m.id), ['muse-glimmer']);
    final lan = results.last;
    expect(lan.baseUrl, 'http://192.168.1.96:1234/v1');
    expect(lan.source, 'lan');
  });

  test('reports a server that requires an API key', () async {
    final client = StubHttpClient((request) async {
      if (request.url.host == '127.0.0.1') {
        return jsonResponse({'error': 'unauthorized'}, statusCode: 401);
      }
      return jsonResponse({'error': 'nope'}, statusCode: 404);
    });
    final discovery = ServerDiscoveryService(
      client: client,
      localAddresses: () async => const [],
    );
    addTearDown(discovery.dispose);

    final results = await discovery.discover();
    expect(results, hasLength(1));
    expect(results.single.requiresAuth, isTrue);
    expect(results.single.baseUrl, 'http://127.0.0.1:1234/v1');
  });

  test('scans the private LAN subnet and finds LM Studio on port 1234',
      () async {
    final client = StubHttpClient((request) async {
      if (request.url.host == '192.168.50.9' && request.url.port == 1234) {
        return jsonResponse({
          'data': [
            {'id': 'local-chat'},
          ],
        });
      }
      return jsonResponse({'error': 'nope'}, statusCode: 404);
    });
    final discovery = ServerDiscoveryService(
      client: client,
      localAddresses: () async => const ['192.168.50.7'],
    );
    addTearDown(discovery.dispose);

    final progress = <int>[];
    final results = await discovery.discover(
      onProgress: (done, total) {
        if (done == total) progress.add(done);
      },
    );
    expect(results, hasLength(1));
    expect(results.single.baseUrl, 'http://192.168.50.9:1234/v1');
    expect(results.single.source, 'lan');
    expect(results.single.chatModels.single.id, 'local-chat');
    // 254 hosts minus our own, two ports (1234, 11434).
    expect(progress, [253 * 2]);
  });

  test('returns empty when nothing answers', () async {
    final client = StubHttpClient(
      (request) async => jsonResponse({'error': 'nope'}, statusCode: 404),
    );
    final discovery = ServerDiscoveryService(
      client: client,
      localAddresses: () async => const [],
    );
    addTearDown(discovery.dispose);
    expect(await discovery.discover(), isEmpty);
  });

  test('skips non-private addresses', () async {
    final client = StubHttpClient(
      (request) async => jsonResponse({'error': 'nope'}, statusCode: 404),
    );
    final discovery = ServerDiscoveryService(
      client: client,
      localAddresses: () async => const ['8.8.8.8', '100.64.1.2'],
    );
    addTearDown(discovery.dispose);
    // Only the three loopback candidates are probed; no LAN sweep runs.
    expect(await discovery.discover(), isEmpty);
    expect(client.requests, hasLength(3));
  });

  test('an empty model list still counts as a valid server', () async {
    final client = StubHttpClient((request) async {
      if (request.url.host == '127.0.0.1') {
        return jsonResponse({'data': <String>[]});
      }
      return jsonResponse({'error': 'nope'}, statusCode: 404);
    });
    final discovery = ServerDiscoveryService(
      client: client,
      localAddresses: () async => const [],
    );
    addTearDown(discovery.dispose);
    final results = await discovery.discover();
    expect(results.single.baseUrl, 'http://127.0.0.1:1234/v1');
    expect(results.single.models, isEmpty);
  });
}
