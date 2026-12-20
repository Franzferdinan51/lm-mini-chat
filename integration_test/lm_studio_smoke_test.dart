// End-to-end smoke test against a REAL LM Studio server.
//
// Run on a device/simulator that can reach the server, e.g. the iOS
// simulator on the same Mac that hosts LM Studio:
//
//   flutter test integration_test/lm_studio_smoke_test.dart -d <device>
//
// The server URL defaults to http://localhost:1234/v1 and can be
// overridden: --dart-define=LMSTUDIO_URL=http://<host>:1234/v1

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'package:lm_mini_chat/services/inference_engine.dart';
import 'package:lm_mini_chat/services/model_service.dart';
import 'package:lm_mini_chat/services/remote_engine.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const baseUrl = String.fromEnvironment(
    'LMSTUDIO_URL',
    defaultValue: 'http://localhost:1234/v1',
  );

  testWidgets('lists models and streams a real completion',
      (tester) async {
    final service = ModelService();

    final models = await service.fetchModels(baseUrl: baseUrl);
    expect(models, isNotEmpty, reason: 'server returned no models');

    final chatModel = models.firstWhere(
      (m) => !m.id.toLowerCase().contains('embed'),
      orElse: () => models.first,
    );

    final engine = RemoteEngine(baseUrl: baseUrl);
    await engine.loadModel(chatModel.toModelInfo());

    final events = await engine
        .generate(
          const ChatRequest(
            messages: [
              ChatMessage(
                role: ChatRole.user,
                content: 'Say the word hello and nothing else.',
              ),
            ],
            // Reasoning models spend their first tokens on
            // reasoning_content deltas; the cap must leave room for the
            // actual content that follows.
            params: GenerationParams(maxTokens: 512, temperature: 0),
          ),
        )
        .timeout(const Duration(seconds: 120))
        .toList();

    expect(events, isNotEmpty, reason: 'stream produced no events');

    final text = events
        .whereType<ContentEvent>()
        .map((e) => e.text)
        .join()
        .trim();
    final reasoning = events
        .whereType<ReasoningEvent>()
        .map((e) => e.text)
        .join()
        .trim();

    // Reasoning is model-dependent — a non-reasoning model emits none —
    // so its arrival is a bonus signal, never a hard requirement.
    expect(
      reasoning.isNotEmpty || text.isNotEmpty,
      isTrue,
      reason: 'stream produced neither reasoning nor content',
    );
    expect(text, isNotEmpty, reason: 'stream produced no content tokens');
  });
}
