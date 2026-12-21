import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:lm_mini_chat/app.dart';
import 'package:lm_mini_chat/features/chat/chat_controller.dart';
import 'package:lm_mini_chat/services/inference_engine.dart';
import 'package:lm_mini_chat/services/model_service.dart';
import 'package:lm_mini_chat/services/mcp_tools.dart';
import 'package:lm_mini_chat/state/providers.dart';

Future<void> waitFor(
  bool Function() condition,
  Duration timeout,
  String label,
) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      throw StateError('Timed out waiting for $label');
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const baseUrl = String.fromEnvironment(
    'LMSTUDIO_URL',
    defaultValue: 'http://127.0.0.1:1234/v1',
  );

  testWidgets(
    'real app sends, streams, and restores persisted history after restart',
    (tester) async {
      final service = ModelService();
      addTearDown(service.dispose);
      final models = await service
          .fetchModels(baseUrl: baseUrl)
          .timeout(const Duration(seconds: 30));
      expect(models, isNotEmpty);
      final model = models.firstWhere(
        (m) => m.id == 'minicpm5-2b-base',
        orElse: () => models.firstWhere(
          (m) => !m.id.toLowerCase().contains('embed'),
          orElse: () => models.first,
        ),
      );

      final storage = const FlutterSecureStorage();
      await storage.write(key: 'settings.baseUrl', value: baseUrl);
      await storage.write(key: 'settings.onboardingComplete.v1', value: 'true');
      await storage.write(key: 'models.activeModelId', value: model.id);

      late ProviderContainer container;
      container = ProviderContainer();
      addTearDown(() => container.dispose());
      await waitFor(
        () => container.read(settingsProvider).loaded,
        const Duration(seconds: 15),
        'settings load',
      );

      final settings = container.read(settingsProvider.notifier);
      await settings.setAppLockEnabled(false);
      await settings.setGenUiEnabled(false);
      await settings.setTimeToolEnabled(false);
      await settings.setMemoryEnabled(false);
      await settings.setParams(
        const GenerationParams(maxTokens: 512, temperature: 0),
      );
      await container.read(serverModelsProvider.notifier).refresh();
      await container.read(serverModelsProvider.notifier).select(model);
      container.read(chatControllerProvider.notifier).newConversation();

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const LmMiniChatApp(),
        ),
      );
      await tester.pump();
      final composer = find.byWidgetPredicate(
        (widget) =>
            widget is TextField &&
            widget.decoration?.hintText == 'Message… or /help for commands',
      );
      await waitFor(
        () => composer.evaluate().isNotEmpty,
        const Duration(seconds: 15),
        'chat composer',
      );
      await tester.pump();

      final prompt =
          'E2E_${DateTime.now().microsecondsSinceEpoch}: reply with exactly PHONE OK.';
      await tester.enterText(composer, prompt);
      await tester.pump();
      final send = find.byTooltip('Send');
      await tester.ensureVisible(send);
      await tester.pump();
      debugPrint('E2E send button center=${tester.getCenter(send)}');
      final states = <ChatState>[];
      final subscription = container.listen(
        chatControllerProvider,
        (previous, next) => states.add(next),
        fireImmediately: true,
      );
      await tester.tap(send);
      try {
        await waitFor(
          () {
            final state = container.read(chatControllerProvider);
            return state.conversationId != null &&
                !state.isGenerating &&
                state.messages.any(
                  (message) =>
                      message.role == ChatRole.assistant &&
                      !message.isStreaming &&
                      message.content.trim().isNotEmpty,
                );
          },
          const Duration(seconds: 120),
          'streamed app reply',
        );
      } on StateError {
        final state = container.read(chatControllerProvider);
        final models = container.read(serverModelsProvider);
        final settings = container.read(settingsProvider);
        debugPrint(
          'E2E failure state: conversation=${state.conversationId}, '
          'generating=${state.isGenerating}, error=${state.error}, '
          'messages=${state.messages.length}',
        );
        debugPrint(
          'E2E failure models: active=${models.activeModelId}, '
          'error=${models.error}, baseUrl=${settings.baseUrl}',
        );
        rethrow;
      }
      final state = container.read(chatControllerProvider);
      final conversationId = state.conversationId!;
      final reply = state.messages
          .lastWhere(
            (message) =>
                message.role == ChatRole.assistant &&
                !message.isStreaming &&
                message.content.trim().isNotEmpty,
          )
          .content;
      expect(
        states.any(
          (snapshot) => snapshot.messages.any((message) => message.isStreaming),
        ),
        isTrue,
        reason: 'The app never exposed a streaming assistant message',
      );
      expect(
        parseMcpToolCall(reply),
        isNull,
        reason: 'Raw tool-call markup was saved as the assistant reply',
      );
      expect(
        reply.toLowerCase(),
        contains('phone ok'),
        reason: 'The model did not return the requested response',
      );
      debugPrint('E2E conversation=$conversationId reply=$reply');

      final saved = await container
          .read(chatDbProvider)
          .getMessages(conversationId);
      expect(
        saved.any(
          (message) => message.role == 'user' && message.content == prompt,
        ),
        isTrue,
      );
      expect(
        saved.any(
          (message) =>
              message.role == 'assistant' && message.content.trim().isNotEmpty,
        ),
        isTrue,
      );
      subscription.close();

      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
      container = ProviderContainer();
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const LmMiniChatApp(),
        ),
      );
      await waitFor(
        () => container.read(settingsProvider).loaded,
        const Duration(seconds: 15),
        'settings reload after restart',
      );
      await container
          .read(chatControllerProvider.notifier)
          .loadConversation(conversationId);
      await waitFor(
        () =>
            container.read(chatControllerProvider).conversationId ==
            conversationId,
        const Duration(seconds: 15),
        'persisted conversation reload',
      );
      final restored = container.read(chatControllerProvider);
      expect(
        restored.messages.any(
          (message) =>
              message.role == ChatRole.user && message.content == prompt,
        ),
        isTrue,
      );
      expect(
        restored.messages.any(
          (message) =>
              message.role == ChatRole.assistant && message.content == reply,
        ),
        isTrue,
      );
      debugPrint('E2E restart restored ${restored.messages.length} messages');
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
