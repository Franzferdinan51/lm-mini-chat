import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lm_mini_chat/data/chat_db.dart';
import 'package:lm_mini_chat/features/chat/chat_controller.dart';

import '../../helpers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('F18a branch a chat', () {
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

    test('branch copies history up to the branch point and opens it',
        () async {
      final container = testContainer(engine: engine, db: db);
      addTearDown(container.dispose);
      final controller = container.read(chatControllerProvider.notifier);
      ChatState s() => container.read(chatControllerProvider);

      expect(await controller.send('first question'), isTrue);
      engine.emitContent('first answer');
      await engine.finish();
      await pumpEventQueue();
      expect(await controller.send('second question'), isTrue);
      engine.emitContent('second answer');
      await engine.finish();
      await pumpEventQueue();

      final sourceId = s().conversationId!;
      expect(s().messages, hasLength(4));

      // Branch at the first answer (index 1).
      expect(await controller.branchFromMessage(1), isTrue);
      expect(s().conversationId, isNot(sourceId));
      expect(s().messages.map((m) => m.content),
          ['first question', 'first answer']);

      final branch = await db.getConversation(s().conversationId!);
      expect(branch!.title, startsWith('Branch:'));
      expect(branch.tags, contains('branched'));
      final branchRows = await db.getMessages(branch.id);
      expect(branchRows.map((r) => r.content),
          ['first question', 'first answer']);

      // The original conversation is untouched.
      final sourceRows = await db.getMessages(sourceId);
      expect(sourceRows, hasLength(4));
    });

    test('branch is refused while generating and for bad indexes', () async {
      final container = testContainer(engine: engine, db: db);
      addTearDown(container.dispose);
      final controller = container.read(chatControllerProvider.notifier);

      expect(await controller.branchFromMessage(0), isFalse);
      expect(await controller.send('question'), isTrue);
      expect(await controller.branchFromMessage(0), isFalse);
      engine.emitContent('answer');
      await engine.finish();
      await pumpEventQueue();
      expect(await controller.branchFromMessage(99), isFalse);
      expect(await controller.branchFromMessage(-1), isFalse);
    });

    test('incognito branch stays in memory and writes nothing', () async {
      final container = testContainer(engine: engine, db: db);
      addTearDown(container.dispose);
      final controller = container.read(chatControllerProvider.notifier);
      ChatState s() => container.read(chatControllerProvider);

      controller.setIncognito(true);
      expect(await controller.send('secret question'), isTrue);
      engine.emitContent('secret answer');
      await engine.finish();
      await pumpEventQueue();
      expect(await controller.send('follow up'), isTrue);
      engine.emitContent('more');
      await engine.finish();
      await pumpEventQueue();

      expect(await controller.branchFromMessage(1), isTrue);
      expect(s().incognito, isTrue);
      expect(s().messages.map((m) => m.content),
          ['secret question', 'secret answer']);
      expect(await db.getAllConversations(), isEmpty);
    });
  });
}
