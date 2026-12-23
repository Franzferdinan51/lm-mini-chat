import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:lm_mini_chat/services/embedding_service.dart';
import 'package:lm_mini_chat/services/inference_engine.dart';

import '../helpers.dart';

http.StreamedResponse jsonResponse(Object body, {int statusCode = 200}) {
  return streamedResponse(
    [utf8.encode(jsonEncode(body))],
    statusCode: statusCode,
    headers: const {'content-type': 'application/json'},
  );
}

void main() {
  group('F15 cosineSimilarity + rankBySimilarity', () {
    test('identical vectors score 1, orthogonal score 0', () {
      expect(cosineSimilarity([1, 0], [1, 0]), closeTo(1, 1e-9));
      expect(cosineSimilarity([1, 0], [0, 1]), closeTo(0, 1e-9));
      expect(cosineSimilarity([], []), 0);
      expect(cosineSimilarity([0, 0], [1, 1]), 0);
      expect(cosineSimilarity([1, 2], [1]), 0);
    });

    test('ranking is best-first, thresholded and capped', () {
      final items = [
        const EmbeddedText(key: 'a', text: 'a', vector: [0, 1]),
        const EmbeddedText(key: 'b', text: 'b', vector: [1, 0.2]),
        const EmbeddedText(key: 'c', text: 'c', vector: [1, 0]),
      ];
      final hits = rankBySimilarity([1, 0], items, limit: 2);
      expect(hits.map((h) => h.item.key), ['c', 'b']);
    });
  });

  group('F15 EmbeddingService.findEmbeddingModel', () {
    test('prefers a native type:embedding entry', () async {
      final client = StubHttpClient((request) async {
        expect(request.url.path, '/api/v1/models');
        return jsonResponse({
          'models': [
            {'key': 'chat-model', 'type': 'llm'},
            {'key': 'text-embedding-nomic', 'type': 'embedding'},
          ],
        });
      });
      final service = EmbeddingService(client: client);
      final found = await service.findEmbeddingModel(
        baseUrl: 'http://host:1234/v1',
      );
      expect(found, 'text-embedding-nomic');
    });

    test('falls back to the embed-id heuristic, then to null', () async {
      final heuristic = EmbeddingService(
        client: StubHttpClient((request) async {
          if (request.url.path == '/api/v1/models') {
            return jsonResponse({'models': <Map<String, dynamic>>[]});
          }
          return jsonResponse({
            'data': [
              {'id': 'chat-model'},
              {'id': 'nomic-embed-text'},
            ],
          });
        }),
      );
      expect(
        await heuristic.findEmbeddingModel(baseUrl: 'http://host:1234/v1'),
        'nomic-embed-text',
      );

      final none = EmbeddingService(
        client: StubHttpClient((request) async {
          if (request.url.path == '/api/v1/models') {
            return jsonResponse({'models': <Map<String, dynamic>>[]});
          }
          return jsonResponse({
            'data': [
              {'id': 'chat-model'},
            ],
          });
        }),
      );
      expect(
        await none.findEmbeddingModel(baseUrl: 'http://host:1234/v1'),
        isNull,
      );
    });

    test('a dead server yields null, not a throw', () async {
      final service = EmbeddingService(
        client: StubHttpClient((request) async {
          throw Exception('connection refused');
        }),
      );
      expect(
        await service.findEmbeddingModel(baseUrl: 'http://host:1234/v1'),
        isNull,
      );
    });
  });

  group('F15 EmbeddingService.embed', () {
    test('posts inputs and returns vectors in index order', () async {
      late Map<String, dynamic> sentBody;
      final client = StubHttpClient((request) async {
        expect(request.url.path, '/v1/embeddings');
        sentBody =
            jsonDecode(await request.finalize().bytesToString()) as Map<String, dynamic>;
        // Reply deliberately out of order; index must win.
        return jsonResponse({
          'data': [
            {'index': 1, 'embedding': [0.0, 1.0]},
            {'index': 0, 'embedding': [1.0, 0.0]},
          ],
        });
      });
      final service = EmbeddingService(client: client);
      final vectors = await service.embed(
        baseUrl: 'http://host:1234/v1',
        model: 'nomic-embed-text',
        inputs: ['first', 'second'],
      );
      expect(sentBody['model'], 'nomic-embed-text');
      expect(sentBody['input'], ['first', 'second']);
      expect(vectors, [
        [1.0, 0.0],
        [0.0, 1.0],
      ]);
    });

    test('HTTP failure and short replies throw InferenceException', () async {
      final failing = EmbeddingService(
        client: StubHttpClient(
          (request) async => jsonResponse({}, statusCode: 500),
        ),
      );
      await expectLater(
        failing.embed(
          baseUrl: 'http://host:1234/v1',
          model: 'm',
          inputs: ['x'],
        ),
        throwsA(isA<InferenceException>()),
      );

      final short = EmbeddingService(
        client: StubHttpClient((request) async {
          return jsonResponse({
            'data': [
              {'index': 0, 'embedding': [1.0]},
            ],
          });
        }),
      );
      await expectLater(
        short.embed(
          baseUrl: 'http://host:1234/v1',
          model: 'm',
          inputs: ['x', 'y'],
        ),
        throwsA(isA<InferenceException>()),
      );
    });

    test('malformed JSON and out-of-range indices fail safely', () async {
      final malformed = EmbeddingService(
        client: StubHttpClient(
          (request) async => streamedResponse(
            [utf8.encode('not json')],
            headers: const {'content-type': 'application/json'},
          ),
        ),
      );
      await expectLater(
        malformed.embed(
          baseUrl: 'http://host:1234/v1',
          model: 'm',
          inputs: ['x'],
        ),
        throwsA(isA<InferenceException>()),
      );

      final badIndex = EmbeddingService(
        client: StubHttpClient((request) async {
          return jsonResponse({
            'data': [
              {'index': 5, 'embedding': [1.0]},
            ],
          });
        }),
      );
      await expectLater(
        badIndex.embed(
          baseUrl: 'http://host:1234/v1',
          model: 'm',
          inputs: ['x'],
        ),
        throwsA(isA<InferenceException>()),
      );
    });
  });
}
