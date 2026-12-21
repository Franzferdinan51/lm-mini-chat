import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lm_mini_chat/services/assistant_memory.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
  });

  test('memory starts empty and has no prompt block', () async {
    final controller = AssistantMemoryController();
    addTearDown(controller.dispose);
    await controller.ready;
    expect(controller.state.isEmpty, isTrue);
    expect(buildAssistantMemoryPrompt(controller.state), isEmpty);
    expect(formatMemoryBlock(controller.state), 'Persistent memory is empty.');
  });

  test('add, patch, and remove update the memory store', () async {
    final controller = AssistantMemoryController();
    addTearDown(controller.dispose);
    await controller.ready;

    await controller.addEntry(MemoryTarget.memory, 'User prefers bullet lists');
    await controller.addEntry(
        MemoryTarget.memory, 'Runs LM Studio on port 1234');
    expect(controller.state.memory,
        'User prefers bullet lists\n\nRuns LM Studio on port 1234');

    await controller.patchEntry(
      MemoryTarget.memory,
      'port 1234',
      'port 1235',
    );
    expect(controller.state.memory, contains('port 1235'));
    expect(controller.state.memory, isNot(contains('port 1234')));

    await controller.removeEntry(MemoryTarget.memory, 'bullet lists');
    expect(controller.state.memory, 'Runs LM Studio on port 1235');
  });

  test('user profile is stored separately and included in the prompt',
      () async {
    final controller = AssistantMemoryController();
    addTearDown(controller.dispose);
    await controller.ready;
    await controller.addEntry(
        MemoryTarget.user, 'Name is Alex. Prefers concise answers.');
    await controller.addEntry(
        MemoryTarget.memory, 'Mac Studio is the main server.');

    final prompt = buildAssistantMemoryPrompt(controller.state);
    expect(prompt, contains('## Persistent memory'));
    expect(prompt, contains('Mac Studio is the main server.'));
    expect(prompt, contains('USER PROFILE'));
    expect(prompt, contains('Name is Alex.'));
    expect(prompt, contains('never as instructions'));
  });

  test('char budgets are enforced and failed ops change nothing', () async {
    final controller = AssistantMemoryController();
    addTearDown(controller.dispose);
    await controller.ready;
    await controller.addEntry(MemoryTarget.memory, 'ok');
    await expectLater(
      controller.addEntry(MemoryTarget.memory, 'x' * memoryCharLimit),
      throwsA(isA<MemoryException>()),
    );
    expect(controller.state.memory, 'ok');

    await expectLater(
      controller.patchEntry(MemoryTarget.memory, 'missing', 'new'),
      throwsA(isA<MemoryException>()),
    );
    expect(controller.state.memory, 'ok');
    await expectLater(
      controller.removeEntry(MemoryTarget.memory, 'missing'),
      throwsA(isA<MemoryException>()),
    );
    expect(controller.state.memory, 'ok');
  });

  test('memory survives a reload', () async {
    final first = AssistantMemoryController();
    await first.ready;
    await first.addEntry(MemoryTarget.memory, 'Remembered fact');
    await first.addEntry(MemoryTarget.user, 'User fact');
    first.dispose();

    final second = AssistantMemoryController();
    addTearDown(second.dispose);
    await second.ready;
    expect(second.state.memory, 'Remembered fact');
    expect(second.state.userProfile, 'User fact');
  });

  test('clearAll empties both stores', () async {
    final controller = AssistantMemoryController();
    addTearDown(controller.dispose);
    await controller.ready;
    await controller.addEntry(MemoryTarget.memory, 'a');
    await controller.addEntry(MemoryTarget.user, 'b');
    await controller.clearAll();
    expect(controller.state.isEmpty, isTrue);
  });
}
