import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:lm_mini_chat/services/inference_engine.dart';
import 'package:lm_mini_chat/services/model_service.dart';

import '../helpers.dart';

void main() {
  group('ServerModel', () {
    test('parses id and optional owned_by', () {
      final withOwner =
          ServerModel.fromJson(const {'id': 'm1', 'owned_by': 'org'});
      expect(withOwner.id, 'm1');
      expect(withOwner.ownedBy, 'org');
      expect(withOwner.toModelInfo().id, 'm1');
      expect(withOwner.toModelInfo().name, 'm1');

      final noOwner = ServerModel.fromJson(const {'id': 'm2'});
      expect(noOwner.ownedBy, isNull);
    });
  });

  group('isUtilityModelId', () {
    test('hides decision models and speculative drafters', () {
      for (final id in [
        'd1-omni-2b',
        'd1_decide',
        'qwen-decision-model',
        'qwen2.5-0.5b-drafter',
        'Qwen3-0.6B-Draft',
        'google/gemma-3-270m-drafters',
        'lfm3-dflash',
        'eagle3-llama',
        'mtp-draft-model',
        'speculative-decoder',
      ]) {
        expect(isUtilityModelId(id), isTrue, reason: id);
      }
    });

    test('keeps chat, embedding, and vision model ids', () {
      for (final id in [
        'qwen4-35b-chat',
        'llama-3.1-8b-instruct',
        'nemo-chonk-95b',
        'muse-glimmer-1.5-30b',
        'text-embedding-nomic',
        'llava-vision-7b',
        'drafty-chat-7b',
      ]) {
        expect(isUtilityModelId(id), isFalse, reason: id);
      }
    });
  });

  group('ModelService.fetchModels', () {
    test('parses the model list and skips malformed entries', () async {
      final stub = StubHttpClient((_) async => http.StreamedResponse(
            Stream.value(utf8.encode(jsonEncode({
              'object': 'list',
              'data': [
                {'id': 'chat-model', 'owned_by': 'org'},
                {'id': 'embed-model'},
                {'owned_by': 'no-id'},
                'not-a-map',
              ],
            }))),
            200,
          ));
      final service = ModelService(client: stub);

      final models = await service.fetchModels(baseUrl: 'http://host:1234/v1/');
      expect(models.map((m) => m.id), ['chat-model', 'embed-model']);
      expect(stub.requests.single.url.toString(), 'http://host:1234/v1/models');
    });

    test('sends bearer auth only when an API key is set', () async {
      var body = jsonEncode({'data': <Object?>[]});
      final stub = StubHttpClient((_) async => http.StreamedResponse(
            Stream.value(utf8.encode(body)),
            200,
          ));
      final service = ModelService(client: stub);

      await service.fetchModels(baseUrl: 'http://host/v1', apiKey: 'token');
      expect((stub.requests.first as http.Request).headers['Authorization'],
          'Bearer token');

      await service.fetchModels(baseUrl: 'http://host/v1', apiKey: '');
      expect((stub.requests.last as http.Request).headers['Authorization'],
          isNull);
    });

    test('rejects non-http endpoints with a clear message', () async {
      final service = ModelService(client: StubHttpClient((_) async {
        throw StateError('should not be called');
      }));
      await expectLater(
        service.fetchModels(baseUrl: 'localhost:1234'),
        throwsA(
          isA<InferenceException>().having(
            (e) => e.message,
            'message',
            contains('http:// or https://'),
          ),
        ),
      );
    });

    test('non-200 status becomes an InferenceException', () async {
      final stub = StubHttpClient((_) async => http.StreamedResponse(
            Stream.value(utf8.encode('denied')),
            403,
          ));
      final service = ModelService(client: stub);
      await expectLater(
        service.fetchModels(baseUrl: 'http://host/v1'),
        throwsA(
          isA<InferenceException>().having(
            (e) => e.message,
            'message',
            contains('HTTP 403'),
          ),
        ),
      );
    });

    test('invalid JSON body is reported as unreadable', () async {
      final stub = StubHttpClient((_) async => http.StreamedResponse(
            Stream.value(utf8.encode('<html>nope</html>')),
            200,
          ));
      final service = ModelService(client: stub);
      await expectLater(
        service.fetchModels(baseUrl: 'http://host/v1'),
        throwsA(
          isA<InferenceException>().having(
            (e) => e.message,
            'message',
            contains('unreadable'),
          ),
        ),
      );
    });

    test('unexpected shapes are rejected', () async {
      final stub = StubHttpClient((_) async => http.StreamedResponse(
            Stream.value(utf8.encode(jsonEncode({'data': 'not-a-list'}))),
            200,
          ));
      final service = ModelService(client: stub);
      await expectLater(
        service.fetchModels(baseUrl: 'http://host/v1'),
        throwsA(isA<InferenceException>()),
      );

      final stub2 = StubHttpClient((_) async => http.StreamedResponse(
            Stream.value(utf8.encode(jsonEncode([1, 2, 3]))),
            200,
          ));
      await expectLater(
        ModelService(client: stub2).fetchModels(baseUrl: 'http://host/v1'),
        throwsA(isA<InferenceException>()),
      );
    });

    test('connection failure becomes an InferenceException', () async {
      final stub = StubHttpClient((_) async => throw StateError('refused'));
      final service = ModelService(client: stub);
      await expectLater(
        service.fetchModels(baseUrl: 'http://host/v1'),
        throwsA(
          isA<InferenceException>().having(
            (e) => e.message,
            'message',
            contains('Could not reach the server'),
          ),
        ),
      );
    });

    test('works with an empty model list', () async {
      final stub = StubHttpClient((_) async => http.StreamedResponse(
            Stream.value(utf8.encode(jsonEncode({'data': <Object?>[]}))),
            200,
          ));
      final models = await ModelService(client: stub)
          .fetchModels(baseUrl: 'http://host/v1');
      expect(models, isEmpty);
    });
  });

  group('ModelService.ping', () {
    test('returns true when /models answers 200 JSON', () async {
      final stub = StubHttpClient((_) async => http.StreamedResponse(
            Stream.value(utf8.encode(jsonEncode({'data': <Object?>[]}))),
            200,
          ));
      expect(
        await ModelService(client: stub).ping(baseUrl: 'http://host/v1'),
        isTrue,
      );
    });

    test('returns false on any failure', () async {
      final failing = StubHttpClient((_) async => http.StreamedResponse(
            Stream.value(utf8.encode('bad')),
            500,
          ));
      expect(
        await ModelService(client: failing).ping(baseUrl: 'http://host/v1'),
        isFalse,
      );
      final throwing = StubHttpClient((_) async => throw StateError('no'));
      expect(
        await ModelService(client: throwing).ping(baseUrl: 'http://host/v1'),
        isFalse,
      );
    });
  });

  group('ModelService.fetchLoadedInstances', () {
    test('parses loaded instances from the management API', () async {
      final stub = StubHttpClient((request) async {
        expect(request.url.toString(), 'http://host:1234/api/v1/models');
        return http.StreamedResponse(
          Stream.value(utf8.encode(jsonEncode({
            'models': <Object?>[
              {
                'key': 'd1-omni-2b',
                'loaded_instances': [
                  {'id': 'd1-omni-2b:2'},
                  {'id': 'd1-omni-2b'},
                ],
              },
              {'key': 'qwen-chat', 'loaded_instances': <Object?>[]},
              {'key': 'broken', 'loaded_instances': 'nope'},
              'not-a-map',
            ]
          }))),
          200,
        );
      });
      final loaded = await ModelService(client: stub)
          .fetchLoadedInstances(baseUrl: 'http://host:1234/v1');
      expect(loaded, {
        'd1-omni-2b': ['d1-omni-2b:2', 'd1-omni-2b'],
      });
    });

    test('returns an empty map when the endpoint is unsupported or down',
        () async {
      final notFound = StubHttpClient((_) async => http.StreamedResponse(
            Stream.value(utf8.encode('nope')),
            404,
          ));
      expect(
        await ModelService(client: notFound)
            .fetchLoadedInstances(baseUrl: 'http://host/v1'),
        isEmpty,
      );
      final throwing = StubHttpClient((_) async => throw StateError('down'));
      expect(
        await ModelService(client: throwing)
            .fetchLoadedInstances(baseUrl: 'http://host/v1'),
        isEmpty,
      );
    });
  });

  group('ModelService.unloadModel', () {
    test('posts the instance id to the unload endpoint', () async {
      final stub = StubHttpClient((_) async => http.StreamedResponse(
            Stream.value(utf8.encode('{}')),
            200,
          ));
      final ok = await ModelService(client: stub).unloadModel(
        baseUrl: 'http://host:1234/v1',
        apiKey: 'k',
        instanceId: 'model:1',
      );
      expect(ok, isTrue);
      final sent = stub.requests.single as http.Request;
      expect(sent.method, 'POST');
      expect(sent.url.toString(), 'http://host:1234/api/v1/models/unload');
      expect(jsonDecode(sent.body), {'instance_id': 'model:1'});
      expect(sent.headers['Authorization'], 'Bearer k');
    });

    test('returns false on errors and network failures', () async {
      final failing = StubHttpClient((_) async => http.StreamedResponse(
            Stream.value(utf8.encode('err')),
            500,
          ));
      expect(
        await ModelService(client: failing)
            .unloadModel(baseUrl: 'http://host/v1', instanceId: 'x'),
        isFalse,
      );
      final throwing = StubHttpClient((_) async => throw StateError('down'));
      expect(
        await ModelService(client: throwing)
            .unloadModel(baseUrl: 'http://host/v1', instanceId: 'x'),
        isFalse,
      );
    });
  });

  group('ModelService.requestLoad', () {
    test('posts to the management API outside /v1 and reports 2xx success',
        () async {
      final stub = StubHttpClient((_) async => http.StreamedResponse(
            Stream.value(utf8.encode('{}')),
            200,
          ));
      final service = ModelService(client: stub);
      final ok = await service.requestLoad(
        baseUrl: 'http://host:1234/v1',
        apiKey: 'k',
        modelId: 'model-x',
      );
      expect(ok, isTrue);
      final sent = stub.requests.single as http.Request;
      expect(sent.method, 'POST');
      expect(sent.url.toString(), 'http://host:1234/api/v1/models/load');
      expect(jsonDecode(sent.body), {'model': 'model-x'});
      expect(sent.headers['Authorization'], 'Bearer k');
    });

    test('keeps a base URL that has no /v1 suffix intact', () async {
      final stub = StubHttpClient((_) async => http.StreamedResponse(
            Stream.value(utf8.encode('{}')),
            200,
          ));
      await ModelService(client: stub).requestLoad(
        baseUrl: 'http://host:1234/',
        modelId: 'm',
      );
      expect(stub.requests.single.url.toString(),
          'http://host:1234/api/v1/models/load');
    });

    test('returns false for unsupported endpoints and network errors',
        () async {
      final notFound = StubHttpClient((_) async => http.StreamedResponse(
            Stream.value(utf8.encode('nope')),
            404,
          ));
      expect(
        await ModelService(client: notFound)
            .requestLoad(baseUrl: 'http://host/v1', modelId: 'm'),
        isFalse,
      );
      final throwing = StubHttpClient((_) async => throw StateError('down'));
      expect(
        await ModelService(client: throwing)
            .requestLoad(baseUrl: 'http://host/v1', modelId: 'm'),
        isFalse,
      );
    });
  });
}
