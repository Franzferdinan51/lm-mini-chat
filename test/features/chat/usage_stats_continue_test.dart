import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lm_mini_chat/data/chat_db.dart';
import 'package:lm_mini_chat/features/chat/chat_controller.dart';
import 'package:lm_mini_chat/services/inference_engine.dart';

import '../../helpers.dart';

/// Engine whose first generate() throws a transient error synchronously
/// and behaves normally afterwards (F3 retry test).
class _FailOnceEngine extends FakeEngine {
  int calls = 0;

  @override
  Stream<EngineEvent> generate(ChatRequest request) {
    calls++;
    if (calls == 1) {
      throw const InferenceException(
        'Could not reach the server at http://test. '
        'Check the endpoint in Settings and that the server is running.',
      );
    }
    return super.generate(request);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeEngine engine;
  late ChatDb db;
  late ProviderContainer container;
  late ChatController controller;

  ChatState s() => container.read(chatControllerProvider);

  void make({FakeEngine? useEngine}) {
    engine = useEngine ?? FakeEngine();
    db = memoryDb();
    container = testContainer(engine: engine, db: db);
    controller = container.read(chatControllerProvider.notifier);
    addTearDown(() async {
      container.dispose();
      engine.dispose();
      await db.close();
    });
  }

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    make();
  });

  group('F1 real per-message usage stats', () {
    test('usage + elapsed are captured in state and persisted', () async {
      expect(await controller.send('Hello'), isTrue);
      engine.emitContent('Hi there');
      engine.emitUsage(promptTokens: 11, completionTokens: 42, totalTokens: 53);
      await engine.finish();
      await pumpEventQueue();

      final last = s().messages.last;
      expect(last.isStreaming, isFalse);
      expect(last.promptTokens, 11);
      expect(last.completionTokens, 42);
      expect(last.elapsedMs, isNotNull);
      expect(last.elapsedMs, greaterThanOrEqualTo(0));

      final rows = await db.getMessages(s().conversationId!);
      final assistant = rows.last;
      expect(assistant.role, 'assistant');
      expect(assistant.promptTokens, 11);
      expect(assistant.completionTokens, 42);
      expect(assistant.elapsedMs, isNotNull);
    });

    test('tokensPerSecond needs both completion tokens and elapsed', () async {
      const bare = UiMessage(role: ChatRole.assistant, content: 'x');
      expect(bare.tokensPerSecond, isNull);
      const timed = UiMessage(
        role: ChatRole.assistant,
        content: 'x',
        completionTokens: 100,
        elapsedMs: 2000,
      );
      expect(timed.tokensPerSecond, 50.0);
    });

    test(
      'no usage from the server leaves stats null (estimate fallback)',
      () async {
        expect(await controller.send('Hello'), isTrue);
        engine.emitContent('plain reply');
        await engine.finish();
        await pumpEventQueue();
        expect(s().messages.last.completionTokens, isNull);
        final rows = await db.getMessages(s().conversationId!);
        expect(rows.last.completionTokens, isNull);
      },
    );
  });

  group('F3 continue from partial', () {
    test(
      'a dropped stream keeps the partial, continue appends to it',
      () async {
        expect(await controller.send('Tell me a story'), isTrue);
        engine.emitContent('Partial ans');
        engine.emitError(
          const InferenceException(
            'The server closed the stream before the reply finished. '
            'The partial reply above may be incomplete.',
          ),
        );
        await pumpEventQueue();

        expect(s().isGenerating, isFalse);
        expect(s().error, isNotNull);
        expect(s().messages.last.content, 'Partial ans');

        expect(await controller.continueFromPartial(), isTrue);
        // The continuation request ends with the partial as an assistant
        // prefill, not with a new user turn.
        expect(engine.requests, hasLength(2));
        final continuation = engine.requests.last.messages;
        expect(continuation.last.role, ChatRole.assistant);
        expect(continuation.last.content, 'Partial ans');
        expect(s().messages.last.isStreaming, isTrue);
        expect(s().messages.last.content, 'Partial ans');

        engine.emitContent('wer');
        await engine.finish();
        await pumpEventQueue();

        expect(s().messages.last.content, 'Partial answer');
        expect(s().error, isNull);
        // One combined assistant row in the DB, not two halves.
        final rows = await db.getMessages(s().conversationId!);
        expect(rows.map((r) => r.content), [
          'Tell me a story',
          'Partial answer',
        ]);
      },
    );

    test('continue is rejected when there is no partial reply', () async {
      expect(await controller.continueFromPartial(), isFalse);
      expect(await controller.send('hi'), isTrue);
      engine.emitContent('done');
      await engine.finish();
      await pumpEventQueue();
      // A complete reply can still be continued (it is the last assistant
      // message), but a user-last conversation cannot.
      expect(s().messages.last.role, ChatRole.assistant);
    });

    test(
      'one automatic retry on a transient error before any content',
      () async {
        make(useEngine: _FailOnceEngine());
        expect(await controller.send('Hello'), isTrue);
        // Backoff is 800ms; give the retry time to fire.
        await Future<void>.delayed(const Duration(milliseconds: 1200));
        await pumpEventQueue();
        expect((engine as _FailOnceEngine).calls, 2);
        expect(engine.requests, hasLength(1));
        expect(s().isGenerating, isTrue);
        expect(s().error, isNull);

        engine.emitContent('recovered');
        await engine.finish();
        await pumpEventQueue();
        expect(s().messages.last.content, 'recovered');
        expect(s().error, isNull);
      },
    );

    test('isTransientGenerationError classification', () {
      expect(
        ChatController.isTransientGenerationError(
          const InferenceException('Could not reach the server at http://x.'),
        ),
        isTrue,
      );
      expect(
        ChatController.isTransientGenerationError(
          const InferenceException(
            'The server closed the stream before the reply finished.',
          ),
        ),
        isTrue,
      );
      expect(
        ChatController.isTransientGenerationError(
          const InferenceException('Server returned HTTP 500: boom'),
        ),
        isFalse,
      );
      expect(
        ChatController.isTransientGenerationError(
          const InferenceException('No model selected. Pick a model first.'),
        ),
        isFalse,
      );
    });
  });

  group('F2 trim surfacing', () {
    test(
      'trimmedMessageCount is published when history exceeds budget',
      () async {
        final cid = await db.insertConversation(title: 'long chat');
        // 15 messages x ~1500 estimated tokens each >> the 16384 budget.
        for (var i = 0; i < 15; i++) {
          await db.insertMessage(
            conversationId: cid,
            role: i.isEven ? 'user' : 'assistant',
            content: 'x' * 6000,
          );
        }
        await controller.loadConversation(cid);
        expect(s().messages, hasLength(15));

        final sending = controller.send('one more');
        await pumpEventQueue();
        // Auto-compaction asks the model for a summary before the main request.
        expect(engine.requests, hasLength(1));
        expect(
          engine.requests.first.messages.first.content,
          contains('You compact a long conversation'),
        );
        engine.emitContent('- condensed history');
        await engine.finish();
        await pumpEventQueue();
        expect(await sending, isTrue);
        expect(s().contextSummary, contains('condensed history'));
        expect(s().trimmedMessageCount, greaterThan(0));

        engine.emitContent('ok');
        await engine.finish();
        await pumpEventQueue();
        expect(s().isGenerating, isFalse);
        // The visible conversation keeps the full history; only the request
        // payload was trimmed.
        expect(s().messages.length, greaterThan(15));

        controller.clearTrimmedNotice();
        expect(s().trimmedMessageCount, 0);
      },
    );
  });
}
