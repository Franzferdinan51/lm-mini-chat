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
}
