import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lm_mini_chat/data/chat_db.dart';
import 'package:lm_mini_chat/features/chat/chat_controller.dart';

import '../../helpers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeEngine engine;
  late ChatDb db;
  late ProviderContainer container;
  late ChatController controller;

  ChatState s() => container.read(chatControllerProvider);

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    engine = FakeEngine();
    db = memoryDb();
    container = testContainer(engine: engine, db: db);
    controller = container.read(chatControllerProvider.notifier);
    addTearDown(() async {
      container.dispose();
      engine.dispose();
      await db.close();
    });
  });

  group('F7 message queue while streaming', () {
    test('send while generating queues instead of rejecting', () async {
      expect(await controller.send('first'), isTrue);
      expect(s().isGenerating, isTrue);

      expect(await controller.send('second'), isTrue);
      expect(await controller.send('third'), isTrue);
      expect(s().queuedMessages.map((q) => q.text), ['second', 'third']);
      // Nothing extra reached the engine yet.
      expect(engine.requests, hasLength(1));
    });

    test('queued messages fire in order as replies complete', () async {
      expect(await controller.send('first'), isTrue);
      expect(await controller.send('second'), isTrue);
      expect(await controller.send('third'), isTrue);

      engine.emitContent('reply one');
      await engine.finish();
      await pumpEventQueue();

      // The second message was sent automatically; third still queued.
      expect(engine.requests, hasLength(2));
      expect(engine.requests.last.messages.last.content, 'second');
      expect(s().queuedMessages.map((q) => q.text), ['third']);
      expect(s().isGenerating, isTrue);

      engine.emitContent('reply two');
      await engine.finish();
      await pumpEventQueue();

      expect(engine.requests, hasLength(3));
      expect(engine.requests.last.messages.last.content, 'third');
      expect(s().queuedMessages, isEmpty);

      engine.emitContent('reply three');
      await engine.finish();
      await pumpEventQueue();
      expect(s().isGenerating, isFalse);
      expect(
        s().messages.where((m) => m.role.name == 'user').map((m) => m.content),
        ['first', 'second', 'third'],
      );
    });

    test('remove and edit queued messages', () async {
      expect(await controller.send('first'), isTrue);
      await controller.send('second');
      await controller.send('third');
      final second = s().queuedMessages.first;
      final third = s().queuedMessages.last;

      controller.updateQueuedMessage(second.id, 'second (edited)');
      expect(s().queuedMessages.first.text, 'second (edited)');

      controller.removeQueuedMessage(third.id);
      expect(s().queuedMessages.map((q) => q.text), ['second (edited)']);

      engine.emitContent('reply');
      await engine.finish();
      await pumpEventQueue();
      expect(engine.requests.last.messages.last.content, 'second (edited)');
    });

    test('sendQueuedNow interrupts the stream and sends immediately',
        () async {
      expect(await controller.send('first'), isTrue);
      await controller.send('urgent');
      final queuedId = s().queuedMessages.single.id;
      engine.emitContent('partial');
      await pumpEventQueue();
      expect(s().messages.last.content, 'partial');

      await controller.sendQueuedNow(queuedId);
      await pumpEventQueue();

      expect(s().queuedMessages, isEmpty);
      expect(engine.requests, hasLength(2));
      expect(engine.requests.last.messages.last.content, 'urgent');
      // The partial reply from the interrupted stream is kept.
      expect(
        s().messages.map((m) => m.content),
        contains('partial'),
      );
    });

    test('slash commands are not queued while generating', () async {
      expect(await controller.send('first'), isTrue);
      expect(await controller.send('/help'), isFalse);
      expect(s().queuedMessages, isEmpty);
    });

    test('a failed generation leaves the queue in place', () async {
      expect(await controller.send('first'), isTrue);
      await controller.send('second');
      engine.emitError(Exception('boom'));
      await pumpEventQueue();
      expect(s().isGenerating, isFalse);
      expect(s().queuedMessages.map((q) => q.text), ['second']);
    });
  });
}
