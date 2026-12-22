import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:lm_mini_chat/services/model_service.dart';
import 'package:lm_mini_chat/state/providers.dart';

import '../helpers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FlutterSecureStorage.setMockInitialValues({});

  ProviderContainer containerWithModelIds(List<String> ids) {
    final stub = StubHttpClient((_) async => http.StreamedResponse(
          Stream.value(utf8.encode(jsonEncode({
            'data': [
              for (final id in ids) {'id': id}
            ]
          }))),
          200,
        ));
    final container = ProviderContainer(
      overrides: [
        modelServiceProvider.overrideWithValue(ModelService(client: stub)),
      ],
    );
    addTearDown(container.dispose);
    return container;
  }

  test('refresh hides decision models and drafters from the model list',
      () async {
    final container = containerWithModelIds([
      'd1-omni-2b',
      'qwen-drafter',
      'Qwen3-0.6B-Draft',
      'qwen4-35b-chat',
      'text-embedding-nomic',
      'llama-3-8b',
    ]);

    await container.read(serverModelsProvider.notifier).refresh();
    final state = container.read(serverModelsProvider);

    expect(state.models.map((m) => m.id), [
      'qwen4-35b-chat',
      'text-embedding-nomic',
      'llama-3-8b',
    ]);
    expect(state.error, isNull);
    // First chat-capable model is auto-selected, skipping the embedder.
    expect(state.activeModelId, 'qwen4-35b-chat');
  });

  test('refresh with only utility models leaves an empty list and no error',
      () async {
    final container = containerWithModelIds(['d1-omni-2b', 'draft-eagle']);

    await container.read(serverModelsProvider.notifier).refresh();
    final state = container.read(serverModelsProvider);

    expect(state.models, isEmpty);
    expect(state.activeModelId, isNull);
    expect(state.error, isNull);
    expect(state.isLoading, isFalse);
  });

  group('loaded instances and unload', () {
    ProviderContainer containerWithServer({
      List<String> models = const ['qwen-chat'],
      Map<String, List<String>> loaded = const {
        'qwen-chat': ['qwen-chat:1'],
      },
      bool unloadOk = true,
    }) {
      final unloadBodies = <String>[];
      final stub = StubHttpClient((request) async {
        final body = jsonEncode({
          'object': 'list',
          'data': [
            for (final id in models) {'id': id}
          ],
        });
        if (request.url.path == '/api/v1/models') {
          return http.StreamedResponse(
            Stream.value(utf8.encode(jsonEncode({
              'models': [
                for (final entry in loaded.entries)
                  {
                    'key': entry.key,
                    'loaded_instances': [
                      for (final id in entry.value) {'id': id}
                    ],
                  }
              ]
            }))),
            200,
          );
        }
        if (request.url.path == '/api/v1/models/unload') {
          unloadBodies.add((request as http.Request).body);
          return http.StreamedResponse(
            Stream.value(utf8.encode('{}')),
            unloadOk ? 200 : 500,
          );
        }
        return http.StreamedResponse(Stream.value(utf8.encode(body)), 200);
      });
      final container = ProviderContainer(
        overrides: [
          modelServiceProvider.overrideWithValue(ModelService(client: stub)),
        ],
      );
      addTearDown(container.dispose);
      return container;
    }

    test('refresh reports loaded models from the management API', () async {
      final container = containerWithServer();
      await container.read(serverModelsProvider.notifier).refresh();
      final state = container.read(serverModelsProvider);

      expect(state.loadedInstances, {
        'qwen-chat': ['qwen-chat:1'],
      });
      expect(state.isModelLoaded('qwen-chat'), isTrue);
      expect(state.isModelLoaded('other'), isFalse);
    });

    test('unload posts every loaded instance and clears the loaded state',
        () async {
      final container = containerWithServer(
        loaded: const {
          'qwen-chat': ['qwen-chat', 'qwen-chat:2'],
        },
      );
      await container.read(serverModelsProvider.notifier).refresh();
      final state = container.read(serverModelsProvider);
      final model = state.models.single;

      final ok =
          await container.read(serverModelsProvider.notifier).unload(model);

      expect(ok, isTrue);
      final after = container.read(serverModelsProvider);
      expect(after.isModelLoaded('qwen-chat'), isFalse);
      expect(after.models, hasLength(1));
      expect(after.activeModelId, 'qwen-chat');
    });

    test('unload returns false when the server rejects it', () async {
      final container = containerWithServer(unloadOk: false);
      await container.read(serverModelsProvider.notifier).refresh();
      final model = container.read(serverModelsProvider).models.single;

      expect(
        await container.read(serverModelsProvider.notifier).unload(model),
        isFalse,
      );
    });

    test('unload returns false when the model is not loaded', () async {
      final container = containerWithServer(loaded: const {});
      await container.read(serverModelsProvider.notifier).refresh();
      final model = container.read(serverModelsProvider).models.single;

      expect(
        await container.read(serverModelsProvider.notifier).unload(model),
        isFalse,
      );
    });
  });

  group('engineProvider', () {
    test(
        'keeps the same engine instance when server settings change, so an '
        'in-flight generation is not disposed mid-stream', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final before = container.read(engineProvider);
      await container
          .read(settingsProvider.notifier)
          .setBaseUrl('http://other-host.local:1234/v1');
      await container.read(settingsProvider.notifier).setApiKey('new-key');

      expect(identical(container.read(engineProvider), before), isTrue);
    });
  });
}
