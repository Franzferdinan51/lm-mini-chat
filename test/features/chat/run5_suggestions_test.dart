import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lm_mini_chat/data/chat_db.dart';
import 'package:lm_mini_chat/features/chat/chat_controller.dart';
import 'package:lm_mini_chat/services/follow_up_suggestions.dart';
import 'package:lm_mini_chat/services/inference_engine.dart';

import '../../helpers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('F13 parseFollowUpSuggestions', () {
    test('plain lines pass through, capped at 3', () {
      final out = parseFollowUpSuggestions(
        'Tell me more about that\nGive me an example\nSummarize it\nA fourth one',
      );
      expect(out, [
        'Tell me more about that',
        'Give me an example',
        'Summarize it',
      ]);
    });

    test('bullets, numbering and quotes are stripped', () {
      final out = parseFollowUpSuggestions(
        'Here are some follow-up suggestions:\n'
        '1. "Explain it simply"\n'
        '- Show the code\n'
        '2) What are the risks?',
      );
      expect(out, ['Explain it simply', 'Show the code', 'What are the risks?']);
    });

    test('preamble, duplicates and overlong lines are dropped', () {
      final out = parseFollowUpSuggestions(
        'Here are three ideas:\n'
        'Same thing\n'
        'same thing\n'
        '${'x' * 200}\n'
        'Another one',
      );
      expect(out, ['Same thing', 'Another one']);
    });

    test('empty reply yields no chips', () {
      expect(parseFollowUpSuggestions('  \n\n'), isEmpty);
    });
  });

  group('F13 buildFollowUpMessages', () {
    test('uses only the last exchange and asks for 3 one-liners', () {
      final messages = buildFollowUpMessages(const [
        ChatMessage(role: ChatRole.user, content: 'old question'),
        ChatMessage(role: ChatRole.assistant, content: 'old answer'),
        ChatMessage(role: ChatRole.user, content: 'latest question'),
        ChatMessage(role: ChatRole.assistant, content: 'latest answer'),
      ]);
      expect(messages, hasLength(1));
      final prompt = messages.single.content;
      expect(prompt, contains('latest question'));
      expect(prompt, contains('latest answer'));
      expect(prompt, isNot(contains('old question')));
      expect(prompt, contains('exactly 3'));
    });
  });

  group('F13 controller second pass', () {
    late FakeEngine engine;
    late ChatDb db;

    setUp(() {
      FlutterSecureStorage.setMockInitialValues({});
      engine = FakeEngine();
      db = memoryDb();
    });

    tearDown(() async {
      engine.dispose();
      await db.close();
    });

    test('requestFollowUpSuggestions fills state from the engine reply',
        () async {
      final container = testContainer(engine: engine, db: db);
      addTearDown(container.dispose);
      final controller = container.read(chatControllerProvider.notifier);

      expect(await controller.send('Hello'), isTrue);
      engine.emitContent('Hi there');
      await engine.finish();
      await pumpEventQueue();
      expect(container.read(chatControllerProvider).followUpSuggestions,
          isEmpty);

      final pending = controller.requestFollowUpSuggestions();
      // The second pass is a separate request carrying the exchange.
      expect(engine.requests, hasLength(2));
      expect(engine.requests.last.messages.single.content,
          contains('Hi there'));
      engine.emitContent('- Tell me a joke\n- Explain yourself\n');
      await engine.finish();
      await pending;
      expect(container.read(chatControllerProvider).followUpSuggestions,
          ['Tell me a joke', 'Explain yourself']);

      // A fresh send clears the chips.
      expect(await controller.send('Tell me a joke'), isTrue);
      expect(container.read(chatControllerProvider).followUpSuggestions,
          isEmpty);
      engine.emitContent('Ha');
      await engine.finish();
      await pumpEventQueue();
    });

    test('no suggestions pass while generating or without a reply',
        () async {
      final container = testContainer(engine: engine, db: db);
      addTearDown(container.dispose);
      final controller = container.read(chatControllerProvider.notifier);

      await controller.requestFollowUpSuggestions();
      expect(engine.requests, isEmpty);

      expect(await controller.send('Hello'), isTrue);
      await controller.requestFollowUpSuggestions();
      expect(engine.requests, hasLength(1)); // still only the real send
      engine.emitContent('done');
      await engine.finish();
      await pumpEventQueue();
    });
  });
}
