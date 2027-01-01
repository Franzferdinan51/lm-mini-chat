import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lm_mini_chat/data/chat_db.dart';
import 'package:lm_mini_chat/features/chat/chat_controller.dart';
import 'package:lm_mini_chat/services/builtin_tools.dart';
import 'package:lm_mini_chat/services/fallback_engine.dart';
import 'package:lm_mini_chat/services/inference_engine.dart';
import 'package:lm_mini_chat/services/notebook_service.dart';
import 'package:lm_mini_chat/services/routine_service.dart';
import 'package:lm_mini_chat/state/providers.dart';

import '../../helpers.dart';

/// Engine that keeps one stream controller per `generate()` call so a test
/// can drive multi-request flows (goal judge, subagent, tool continuation)
/// deterministically by request index. [FakeEngine] only keeps the latest
/// controller, which cannot express "reply -> judge -> continuation".
class QueueFakeEngine implements InferenceEngine {
  final List<ChatRequest> requests = [];
  final List<StreamController<EngineEvent>> _controllers = [];
  final List<ModelInfo> loadedModels = [];

  @override
  ModelInfo? currentModel;

  @override
  String get displayName => 'Queue fake engine';

  int get requestCount => requests.length;

  @override
  Future<void> loadModel(ModelInfo model) async {
    currentModel = model;
    loadedModels.add(model);
  }

  @override
  Stream<EngineEvent> generate(ChatRequest request) {
    requests.add(request);
    final controller = StreamController<EngineEvent>();
    _controllers.add(controller);
    return controller.stream;
  }

  void emitContent(int index, String text) {
    final controller = _controllers[index];
    if (!controller.isClosed) controller.add(ContentEvent(text));
  }

  Future<void> finish(int index) async {
    final controller = _controllers[index];
    if (!controller.isClosed) await controller.close();
  }

  @override
  Future<void> unload() async {
    currentModel = null;
  }

  void dispose() {
    for (final controller in _controllers) {
      if (!controller.isClosed) controller.close();
    }
  }
}

/// Engine whose `generate` runs a scripted function (FallbackEngine tests).
class StubScriptEngine implements InferenceEngine {
  StubScriptEngine(this.script, {this.name = 'stub'});

  final Stream<EngineEvent> Function(ChatRequest request) script;
  final String name;
  final List<ChatRequest> requests = [];

  @override
  ModelInfo? currentModel;

  @override
  String get displayName => name;

  @override
  Future<void> loadModel(ModelInfo model) async {
    currentModel = model;
  }

  @override
  Stream<EngineEvent> generate(ChatRequest request) {
    requests.add(request);
    return script(request);
  }

  @override
  Future<void> unload() async {
    currentModel = null;
  }
}

/// Stream that emits one content fragment and then fails (candidate/primary
/// mid-stream failure recipe).
Stream<EngineEvent> partialThenError(String errorMessage) async* {
  yield const ContentEvent('partial');
  throw InferenceException(errorMessage);
}

/// Pumps the event queue until [condition] holds (or [maxIterations] runs).
Future<void> pumpUntil(
  bool Function() condition, {
  int maxIterations = 400,
}) async {
  for (var i = 0; i < maxIterations; i++) {
    if (condition()) return;
    await Future<void>.delayed(
      i % 5 == 4 ? const Duration(milliseconds: 2) : Duration.zero,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late QueueFakeEngine engine;
  late ChatDb db;
  late ProviderContainer container;
  late ChatController controller;

  ChatState s() => container.read(chatControllerProvider);

  void make({List<Override> overrides = const []}) {
    engine = QueueFakeEngine();
    db = memoryDb();
    container = testContainer(
      engine: engine,
      db: db,
      overrides: overrides,
    );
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

  group('/goal slash command', () {
    test('bare /goal with no goal replies locally without calling the model',
        () async {
      expect(await controller.send('/goal'), isTrue);
      expect(engine.requests, isEmpty);
      final reply = s().messages.last;
      expect(reply.role, ChatRole.assistant);
      expect(reply.content, contains('No active goal'));
      expect(reply.content, contains('/goal'));
    });

    test('sets, shows, persists and clears the goal', () async {
      expect(await controller.send('/goal Ship the report'), isTrue);
      expect(engine.requests, isEmpty);
      expect(s().goal, 'Ship the report');
      expect(s().incognito, isFalse);

      final cid = s().conversationId;
      expect(cid, isNotNull);
      expect(cid!, greaterThanOrEqualTo(0));
      expect(s().messages.last.content, contains('Goal set: Ship the report'));

      final conversation = await db.getConversation(cid);
      expect(conversation, isNotNull);
      final stored = await container.read(conversationExtrasProvider).read(cid);
      expect(stored.goal, 'Ship the report');

      // /goal reports the active goal and how many automatic turns were used.
      expect(await controller.send('/goal'), isTrue);
      final summary = s().messages.last.content;
      expect(summary, contains('Active goal: Ship the report'));
      expect(
        summary,
        contains('Automatic turns used: 0 of ${ChatController.maxGoalAutoTurns}'),
      );
      expect(engine.requests, isEmpty);

      // /goal clear clears state and persisted extras.
      expect(await controller.send('/goal clear'), isTrue);
      expect(s().goal, isNull);
      expect(s().messages.last.content, contains('Goal cleared.'));
      final cleared =
          await container.read(conversationExtrasProvider).read(cid);
      expect(cleared.goal, isEmpty);
    });

    test('reopening the conversation restores the goal; new chat resets it',
        () async {
      expect(await controller.send('/goal Ship the report'), isTrue);
      final cid = s().conversationId!;

      controller.newConversation();
      expect(s().conversationId, isNull);
      expect(s().goal, isNull);
      expect(s().messages, isEmpty);

      await controller.loadConversation(cid);
      expect(s().conversationId, cid);
      expect(s().goal, 'Ship the report');
    });

    test('/goal pause and /goal resume toggle goalPaused and persist it',
        () async {
      expect(await controller.send('/goal Ship the report'), isTrue);
      final cid = s().conversationId!;
      final extrasStore = container.read(conversationExtrasProvider);

      expect(await controller.send('/goal pause'), isTrue);
      expect(s().goalPaused, isTrue);
      expect(s().goal, 'Ship the report');
      expect(s().messages.last.content, contains('Goal paused'));
      var stored = await extrasStore.read(cid);
      expect(stored.goalPaused, isTrue);
      expect(stored.goal, 'Ship the report');

      // While paused, /goal reports the paused state.
      expect(await controller.send('/goal'), isTrue);
      expect(s().messages.last.content, contains('Status: paused'));

      expect(await controller.send('/goal resume'), isTrue);
      expect(s().goalPaused, isFalse);
      expect(s().goal, 'Ship the report');
      expect(s().messages.last.content, contains('Goal resumed'));
      stored = await extrasStore.read(cid);
      expect(stored.goalPaused, isFalse);
      expect(stored.goal, 'Ship the report');

      // Resuming schedules a judge pass; let it conclude so nothing is left
      // open when the test finishes.
      await pumpUntil(() => engine.requestCount >= 1, maxIterations: 60);
      expect(engine.requestCount, greaterThanOrEqualTo(1));
      engine.emitContent(0, 'DONE');
      await engine.finish(0);
      await pumpUntil(() => s().goal == null, maxIterations: 120);
      expect(s().goal, isNull);
    });
  });

  group('goal judge loop', () {
    test('CONTINUE continues toward the goal, DONE clears it', () async {
      expect(await controller.send('/goal find x'), isTrue);
      expect(engine.requests, isEmpty);
      final cid = s().conversationId!;
      expect(s().goal, 'find x');

      // Turn 1: the real user prompt.
      expect(await controller.send('work on it'), isTrue);
      expect(engine.requestCount, 1);
      expect(engine.requests[0].messages.last.role, ChatRole.user);
      expect(engine.requests[0].messages.last.content, 'work on it');
      engine.emitContent(0, 'draft 1');
      await engine.finish(0);

      // Judge request #1.
      await pumpUntil(() => engine.requestCount >= 2);
      expect(engine.requestCount, 2,
          reason: 'the judge request should follow the finished reply');
      final judge = engine.requests[1];
      final judgeSystem = judge.messages.first.content.toLowerCase();
      expect(judgeSystem, contains('judge'));
      expect(judgeSystem, contains('done'));
      expect(judgeSystem, contains('continue'));
      expect(judge.params.maxTokens, lessThanOrEqualTo(64));
      expect(judge.messages.last.content, contains('Goal:\nfind x'));

      engine.emitContent(1, 'CONTINUE');
      await engine.finish(1);

      // Continuation turn.
      await pumpUntil(() => engine.requestCount >= 3);
      expect(engine.requestCount, 3,
          reason: 'a CONTINUE verdict should start a continuation turn');
      final continuation = engine.requests[2];
      expect(continuation.messages.last.role, ChatRole.user);
      expect(
        continuation.messages.last.content,
        startsWith('[Continuing toward your goal]'),
      );
      engine.emitContent(2, 'draft 2');
      await engine.finish(2);

      // Judge request #2.
      await pumpUntil(() => engine.requestCount >= 4);
      expect(engine.requestCount, 4);
      engine.emitContent(3, 'DONE');
      await engine.finish(3);

      await pumpUntil(() => s().goal == null && !s().isGenerating);
      expect(s().goal, isNull);
      expect(s().isGenerating, isFalse);
      final extras = await container.read(conversationExtrasProvider).read(cid);
      expect(extras.goal, isEmpty);

      // The loop must stop after DONE instead of spinning further turns.
      await pumpUntil(() => engine.requestCount > 4, maxIterations: 60);
      expect(engine.requestCount, 4);
      expect(s().goal, isNull);
    });
  });

  group('/compact and summary injection', () {
    test('/compact with fewer than 4 messages replies locally', () async {
      expect(await controller.send('/compact'), isTrue);
      expect(engine.requests, isEmpty);
      expect(s().messages.last.content, contains('at least 4'));
    });

    test('/compact summarizes older turns and /compact clear removes it',
        () async {
      final cid = await db.insertConversation(title: 'long chat');
      for (var i = 0; i < 6; i++) {
        await db.insertMessage(
          conversationId: cid,
          role: i.isEven ? 'user' : 'assistant',
          content: 'message number $i with content',
        );
      }
      await controller.loadConversation(cid);
      expect(s().messages, hasLength(6));

      final compacting = controller.send('/compact');
      await pumpUntil(() => engine.requestCount >= 1);
      expect(engine.requestCount, 1);
      final request = engine.requests.single;
      expect(
        request.messages.first.content,
        contains('You compact a long conversation'),
      );
      expect(request.messages.last.content, contains('User: message number 0'));

      engine.emitContent(0, 'Summary of earlier facts here.');
      await engine.finish(0);
      expect(await compacting, isTrue);

      expect(s().contextSummary, 'Summary of earlier facts here.');
      expect(s().summaryMessageCount, 4);
      expect(s().isGenerating, isFalse);
      final extras = await container.read(conversationExtrasProvider).read(cid);
      expect(extras.summary, contains('Summary of earlier facts here.'));
      expect(extras.summaryMessageCount, 4);

      expect(await controller.send('/compact clear'), isTrue);
      expect(s().contextSummary, anyOf(isNull, isEmpty));
      final cleared =
          await container.read(conversationExtrasProvider).read(cid);
      expect(cleared.summary, isEmpty);
    });
  });

  group('delegate_task builtin', () {
    test('is offered only when delegation is enabled (default on)', () {
      final enabled = builtinTools(
        webSearchEnabled: false,
        delegationEnabled: true,
      );
      final disabled = builtinTools(
        webSearchEnabled: false,
        delegationEnabled: false,
      );
      expect(enabled.map((t) => t.name), contains('delegate_task'));
      expect(disabled.map((t) => t.name), isNot(contains('delegate_task')));
      expect(
        enabled.every((t) => t.serverId == builtinServerId || t.name == 'todo'),
        isTrue,
      );
      expect(container.read(settingsProvider).delegationEnabled, isTrue);
    });

    test('runs a child in an isolated context and feeds its report back',
        () async {
      // Prior conversation carries a secret the child must never see.
      final cid = await db.insertConversation(title: 'parent chat');
      await db.insertMessage(
        conversationId: cid,
        role: 'user',
        content: 'Remember SECRET_PARENT_ONLY_TOKEN for later.',
      );
      await db.insertMessage(
        conversationId: cid,
        role: 'assistant',
        content: 'Noted.',
      );
      await controller.loadConversation(cid);
      controller.toolApprovalHandler = (_) async => true;

      expect(await controller.send('Summarize apples'), isTrue);
      expect(engine.requestCount, 1);
      final mainRequest = engine.requests[0];
      expect(
        mainRequest.messages.any(
          (m) => m.content.contains('SECRET_PARENT_ONLY_TOKEN'),
        ),
        isTrue,
      );
      expect(mainRequest.messages.first.content, contains('delegate_task'));

      engine.emitContent(
        0,
        '```mcp\n'
        '{"server":"builtin","tool":"delegate_task","arguments":'
        '{"task":"Summarize apples","context":"Use the apple notes"}}\n'
        '```',
      );
      await engine.finish(0);

      // Child request: a fresh, isolated two-message request.
      await pumpUntil(() => engine.requestCount >= 2);
      expect(engine.requestCount, 2,
          reason: 'the subagent should get its own generate() call');
      final child = engine.requests[1];
      expect(child.messages, hasLength(2));
      final childSystem = child.messages.first.content.toLowerCase();
      expect(childSystem, contains('subagent'));
      expect(childSystem, contains('isolated'));
      expect(childSystem, contains('cannot see'));
      expect(
        child.messages.any(
          (m) => m.content.contains('SECRET_PARENT_ONLY_TOKEN'),
        ),
        isFalse,
      );
      expect(child.params.maxTokens, lessThanOrEqualTo(900));
      expect(child.modelOverride, isNull);
      expect(child.messages.last.content, contains('Summarize apples'));

      engine.emitContent(1, 'Apple report: crisp.');
      await engine.finish(1);

      // Parent continuation carries the subagent report.
      await pumpUntil(() => engine.requestCount >= 3);
      expect(engine.requestCount, 3);
      final followUp = engine.requests[2];
      expect(followUp.messages.last.content, contains('Subagent report:'));
      expect(followUp.messages.last.content, contains('Apple report: crisp.'));

      engine.emitContent(2, 'Done');
      await engine.finish(2);

      await pumpUntil(() => !s().isGenerating && s().messages.last.content == 'Done');
      expect(s().isGenerating, isFalse);
      final last = s().messages.last;
      expect(last.content, 'Done');
      expect(last.toolCalls, isNotEmpty);
      final trace = last.toolCalls.first;
      expect(trace.serverId, builtinServerId);
      expect(trace.toolName, 'delegate_task');
      expect(trace.error, isNull);
      expect(trace.result, contains('Apple report: crisp.'));
      // Only the builtin trace ran; no MCP server tool was executed.
      expect(last.toolCalls.every((t) => t.serverId == builtinServerId), isTrue);
    });

    test('unknown model argument returns a local result, no child spawn',
        () async {
      controller.toolApprovalHandler = (_) async => true;
      expect(await controller.send('Route this to another model'), isTrue);
      engine.emitContent(
        0,
        '```mcp\n'
        '{"server":"builtin","tool":"delegate_task","arguments":'
        '{"task":"Check model routing","model":"nonexistent-model-xyz"}}\n'
        '```',
      );
      await engine.finish(0);

      // Only the parent continuation follows — no isolated child request.
      await pumpUntil(() => engine.requestCount >= 2);
      expect(engine.requestCount, 2);
      final followUp = engine.requests[1];
      expect(
        followUp.messages.length,
        greaterThan(2),
        reason: 'the next request must be the parent continuation',
      );
      expect(
        followUp.messages.first.content.toLowerCase(),
        isNot(contains('focused subagent')),
      );
      final toolResult = followUp.messages.last.content;
      expect(toolResult, contains('MCP tool result'));
      expect(toolResult, contains('nonexistent-model-xyz'));
      expect(toolResult, contains('not on the current server'));

      engine.emitContent(1, 'Done');
      await engine.finish(1);
      await pumpUntil(() => !s().isGenerating && s().messages.last.content == 'Done');
      expect(engine.requestCount, 2);
      final trace = s().messages.last.toolCalls.first;
      expect(trace.serverId, builtinServerId);
      expect(trace.toolName, 'delegate_task');
      expect(trace.result, contains('nonexistent-model-xyz'));
    });

    test('a listed model argument is passed to the child as modelOverride',
        () async {
      // defaultTestModels offers exactly one model: 'test-model'.
      controller.toolApprovalHandler = (_) async => true;
      expect(await controller.send('Use the listed model'), isTrue);
      engine.emitContent(
        0,
        '```mcp\n'
        '{"server":"builtin","tool":"delegate_task","arguments":'
        '{"task":"Run on test-model","model":"test-model"}}\n'
        '```',
      );
      await engine.finish(0);

      await pumpUntil(() => engine.requestCount >= 2);
      expect(engine.requestCount, 2);
      final child = engine.requests[1];
      expect(child.messages, hasLength(2));
      expect(child.modelOverride, 'test-model');
      engine.emitContent(1, 'Child ran on the requested model.');
      await engine.finish(1);

      await pumpUntil(() => engine.requestCount >= 3);
      expect(engine.requestCount, 3);
      expect(
        engine.requests[2].messages.last.content,
        contains('Child ran on the requested model.'),
      );
      engine.emitContent(2, 'Done');
      await engine.finish(2);
      await pumpUntil(() => !s().isGenerating && s().messages.last.content == 'Done');
      expect(s().isGenerating, isFalse);
    });
  });

  group('FallbackEngine', () {
    test('falls over to a candidate when the primary fails before any text',
        () async {
      var factoryCalls = 0;
      final primary = StubScriptEngine(
        (_) => Stream<EngineEvent>.error(const InferenceException('down')),
      );
      final candidate = StubScriptEngine(
        (_) => Stream<EngineEvent>.fromIterable(
          const [ContentEvent('from candidate')],
        ),
      );
      final fallback = FallbackEngine(
        primary: primary,
        candidates: () => const [
          FallbackCandidate(name: 'backup', baseUrl: 'http://backup.test/v1'),
        ],
        engineFactory: (_) {
          factoryCalls++;
          return candidate;
        },
      );

      final events = <String>[];
      await for (final event in fallback.generate(
        const ChatRequest(
          messages: [ChatMessage(role: ChatRole.user, content: 'hi')],
        ),
      )) {
        if (event is ContentEvent) events.add(event.text);
      }

      expect(factoryCalls, 1);
      expect(candidate.requests, hasLength(1));
      expect(events, ['from candidate']);
    });

    test('does not fail over after the primary emitted content', () async {
      var factoryCalls = 0;
      final primary = StubScriptEngine(
        (_) => partialThenError('primary broke mid-stream'),
      );
      final candidate = StubScriptEngine(
        (_) => Stream<EngineEvent>.fromIterable(
          const [ContentEvent('should not happen')],
        ),
      );
      final fallback = FallbackEngine(
        primary: primary,
        candidates: () => const [
          FallbackCandidate(name: 'backup', baseUrl: 'http://backup.test/v1'),
        ],
        engineFactory: (_) {
          factoryCalls++;
          return candidate;
        },
      );

      final events = <String>[];
      Object? error;
      try {
        await for (final event in fallback.generate(
          const ChatRequest(
            messages: [ChatMessage(role: ChatRole.user, content: 'hi')],
          ),
        )) {
          if (event is ContentEvent) events.add(event.text);
        }
      } catch (e) {
        error = e;
      }

      expect(error, isA<InferenceException>());
      expect((error! as InferenceException).message,
          'primary broke mid-stream');
      expect(events, ['partial']);
      expect(factoryCalls, 0, reason: 'no fallback after partial output');
      expect(candidate.requests, isEmpty);
    });

    test('propagates the primary error when no candidates are configured',
        () async {
      var factoryCalls = 0;
      final primary = StubScriptEngine(
        (_) => Stream<EngineEvent>.error(
          const InferenceException('primary down'),
        ),
      );
      final fallback = FallbackEngine(
        primary: primary,
        candidates: () => const [],
        engineFactory: (_) {
          factoryCalls++;
          return StubScriptEngine((_) => const Stream<EngineEvent>.empty());
        },
      );

      final events = <String>[];
      Object? error;
      try {
        await for (final event in fallback.generate(
          const ChatRequest(
            messages: [ChatMessage(role: ChatRole.user, content: 'hi')],
          ),
        )) {
          if (event is ContentEvent) events.add(event.text);
        }
      } catch (e) {
        error = e;
      }

      expect(error, isA<InferenceException>());
      expect((error! as InferenceException).message, 'primary down');
      expect(events, isEmpty);
      expect(factoryCalls, 0);
    });

    test('does not use a second candidate once a candidate emitted text',
        () async {
      var factoryCalls = 0;
      final primary = StubScriptEngine(
        (_) => Stream<EngineEvent>.error(const InferenceException('down')),
      );
      final first = StubScriptEngine(
        (_) => partialThenError('candidate one broke'),
      );
      final second = StubScriptEngine(
        (_) => Stream<EngineEvent>.fromIterable(
          const [ContentEvent('second candidate text')],
        ),
      );
      final fallback = FallbackEngine(
        primary: primary,
        candidates: () => const [
          FallbackCandidate(name: 'one', baseUrl: 'http://one.test/v1'),
          FallbackCandidate(name: 'two', baseUrl: 'http://two.test/v1'),
        ],
        engineFactory: (candidate) {
          factoryCalls++;
          return candidate.name == 'one' ? first : second;
        },
      );

      final events = <String>[];
      Object? error;
      try {
        await for (final event in fallback.generate(
          const ChatRequest(
            messages: [ChatMessage(role: ChatRole.user, content: 'hi')],
          ),
        )) {
          if (event is ContentEvent) events.add(event.text);
        }
      } catch (e) {
        error = e;
      }

      expect(error, isA<InferenceException>());
      expect(events, ['partial']);
      expect(events, isNot(contains('second candidate text')));
      expect(factoryCalls, 1, reason: 'interleaving candidates must be avoided');
      expect(first.requests, hasLength(1));
      expect(second.requests, isEmpty);
    });

    test('setFallbackEnabled(false) persists and survives a storage reload',
        () async {
      final firstContainer = ProviderContainer();
      addTearDown(firstContainer.dispose);
      expect(firstContainer.read(settingsProvider).fallbackEnabled, isTrue);

      await firstContainer
          .read(settingsProvider.notifier)
          .setFallbackEnabled(false);
      expect(firstContainer.read(settingsProvider).fallbackEnabled, isFalse);

      final raw = await const FlutterSecureStorage().read(
        key: 'settings.fallbackEnabled.v1',
      );
      expect(raw, 'false');

      final secondContainer = ProviderContainer();
      addTearDown(secondContainer.dispose);
      secondContainer.read(settingsProvider);
      await pumpUntil(() => secondContainer.read(settingsProvider).loaded);
      expect(secondContainer.read(settingsProvider).loaded, isTrue);
      expect(secondContainer.read(settingsProvider).fallbackEnabled, isFalse);
    });
  });

  group('RoutineService', () {
    test('add/load/due/update/markRun/remove round-trip', () async {
      final now = DateTime.utc(2026, 1, 1, 12, 0);
      final service = RoutineService(inMemory: true, now: () => now);
      expect(await service.load(), isEmpty);

      final created = await service.add(
        title: '  Morning   brief ',
        prompt: 'Summarize overnight news',
        intervalMinutes: 60,
      );
      expect(created.title, 'Morning brief');
      expect(created.intervalMinutes, 60);
      expect(created.enabled, isTrue);
      expect(created.lastRunIso, isNull);

      // Not due before the interval elapses, due at exactly the interval.
      expect(await service.due(now.add(const Duration(minutes: 30))), isEmpty);
      expect(await service.due(now.add(const Duration(minutes: 60))), hasLength(1));

      // Disabled routines are never due.
      await service.update(created.id, enabled: false);
      expect((await service.load()).single.enabled, isFalse);
      expect(await service.due(now.add(const Duration(hours: 5))), isEmpty);

      await service.update(created.id, enabled: true);
      expect((await service.load()).single.enabled, isTrue);

      // markRun pushes the next due time forward from the run stamp.
      await service.markRun(created.id);
      final ran = (await service.load()).single;
      expect(ran.lastRun, isNotNull);
      expect(await service.due(now.add(const Duration(minutes: 30))), isEmpty);
      expect(await service.due(now.add(const Duration(minutes: 60))), hasLength(1));

      await service.remove(created.id);
      expect(await service.load(), isEmpty);
    });

    test('rejects invalid routines', () async {
      final service = RoutineService(inMemory: true);
      await expectLater(
        () => service.add(title: '   ', prompt: 'x', intervalMinutes: 60),
        throwsFormatException,
      );
      await expectLater(
        () => service.add(title: 'ok', prompt: '  ', intervalMinutes: 60),
        throwsFormatException,
      );
      await expectLater(
        () => service.add(title: 'ok', prompt: 'x', intervalMinutes: 4),
        throwsFormatException,
      );
      expect(await service.load(), isEmpty);
    });

    test('persists across instances sharing the mock secure store', () async {
      final writer = RoutineService(now: () => DateTime.utc(2026, 1, 2, 8, 0));
      final routine = await writer.add(
        title: 'Evening check',
        prompt: 'Check the tent',
        intervalMinutes: 30,
      );
      await writer.markRun(routine.id, at: DateTime.utc(2026, 1, 2, 8, 5));

      // A brand new service (default FlutterSecureStorage) reads it back.
      final reader = RoutineService();
      final loaded = await reader.load();
      expect(loaded, hasLength(1));
      expect(loaded.single.id, routine.id);
      expect(loaded.single.title, 'Evening check');
      expect(loaded.single.prompt, 'Check the tent');
      expect(loaded.single.intervalMinutes, 30);
      expect(loaded.single.lastRun, DateTime.utc(2026, 1, 2, 8, 5));
      expect(loaded.single.isDue(DateTime.utc(2026, 1, 2, 8, 34)), isFalse);
      expect(loaded.single.isDue(DateTime.utc(2026, 1, 2, 8, 35)), isTrue);
    });
  });

  group('runRoutineNow', () {
    Routine routine() => Routine(
      id: 'routine-1',
      title: 'Morning brief',
      prompt: 'Summarize overnight news',
      intervalMinutes: 60,
      createdAtIso: DateTime.utc(2026, 1, 1).toIso8601String(),
    );

    test('saves an isolated conversation without disturbing the open chat',
        () async {
      final openId = await db.insertConversation(title: 'Open chat');
      await db.insertMessage(
        conversationId: openId,
        role: 'user',
        content: 'open user message',
      );
      await db.insertMessage(
        conversationId: openId,
        role: 'assistant',
        content: 'open assistant message',
      );
      await controller.loadConversation(openId);
      expect(s().messages, hasLength(2));

      final run = controller.runRoutineNow(routine());
      await pumpUntil(() => engine.requestCount >= 1);
      expect(engine.requestCount, 1);
      final request = engine.requests.single;
      expect(request.messages.first.role, ChatRole.system);
      expect(request.messages.last.role, ChatRole.user);
      expect(request.messages.last.content, 'Summarize overnight news');

      engine.emitContent(0, 'Routine output here.');
      await engine.finish(0);

      final ok = await run.timeout(const Duration(seconds: 10));
      expect(ok, isTrue);

      // The open chat is untouched.
      expect(s().conversationId, openId);
      expect(s().messages, hasLength(2));
      expect(s().messages.first.content, 'open user message');
      expect(s().messages.last.content, 'open assistant message');
      expect(s().isGenerating, isFalse);

      // The routine run landed in its own conversation.
      final conversations = await db.getConversations();
      final saved = conversations.where(
        (c) => c.title == 'Routine: Morning brief',
      );
      expect(saved, hasLength(1));
      expect(saved.single.id, isNot(openId));
      final rows = await db.getMessages(saved.single.id);
      expect(
        rows.map((r) => r.content).toList(),
        containsAllInOrder([
          'Summarize overnight news',
          'Routine output here.',
        ]),
      );
      expect(
        rows.map((r) => r.role).toList(),
        containsAllInOrder(['user', 'assistant']),
      );
    });

    test('refuses while incognito is on', () async {
      controller.setIncognito(true);
      expect(s().incognito, isTrue);
      expect(await controller.runRoutineNow(routine()), isFalse);
      expect(engine.requestCount, 0);
      expect(await db.getConversations(), isEmpty);
    });

    test('refuses while a generation is already running', () async {
      expect(await controller.send('hello'), isTrue);
      expect(s().isGenerating, isTrue);
      expect(await controller.runRoutineNow(routine()), isFalse);
      engine.emitContent(0, 'reply');
      await engine.finish(0);
      await pumpUntil(() => !s().isGenerating);
      expect(s().isGenerating, isFalse);
    });
  });

  group('skill curator', () {
    late Directory tempDir;
    late NotebookService service;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('lm_agent_batch1_');
      service = NotebookService(directoryProvider: () async => tempDir);
    });

    tearDown(() async {
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });

    test('recordSkillUse increments usage; loadSkill alone does not',
        () async {
      await service.saveSkill(
        name: 'Plant Check',
        description: 'Inspect tent conditions before advising',
        body: 'Read the sensors first.',
      );
      expect(await service.skillUsage(), isEmpty);

      final loaded = await service.loadSkill('Plant Check');
      expect(loaded, isNotNull);
      expect(loaded!.slug, 'plant-check');
      expect(loaded.body, contains('Read the sensors first.'));
      expect(
        await service.skillUsage(),
        isEmpty,
        reason: 'loadSkill on its own must not record usage',
      );

      final at = DateTime.utc(2026, 12, 20, 9, 30);
      await service.recordSkillUse(loaded.slug, at: at);
      var usage = await service.skillUsage();
      expect(usage['plant-check']?.uses, 1);
      expect(usage['plant-check']?.lastUsed, at);

      final later = at.add(const Duration(days: 1));
      await service.recordSkillUse('plant-check', at: later);
      usage = await service.skillUsage();
      expect(usage['plant-check']?.uses, 2);
      expect(usage['plant-check']?.lastUsed, later);
    });

    test('curateSkills flags unused, stale and overlapping skills without '
        'touching the files', () async {
      await service.saveSkill(
        name: 'Old Trick',
        description: 'Widget fiddling arcana',
        body: 'Old body stays put.',
      );
      await service.saveSkill(
        name: 'Weekly Review',
        description: 'Reflect on weeknotes',
        body: 'Weekly body stays put.',
      );
      await service.saveSkill(
        name: 'Trip Planner',
        description: 'Plan itinerary routes and lodging',
        body: 'Planner body stays put.',
      );
      await service.saveSkill(
        name: 'Trip Packing',
        description: 'Pack itinerary routes and lodging',
        body: 'Packing body stays put.',
      );

      // Weekly Review was used, but long ago (stale, not unused).
      await service.recordSkillUse(
        'weekly-review',
        at: DateTime.now().subtract(const Duration(days: 120)),
      );

      final before = await service.listSkills();
      expect(before, hasLength(4));
      final beforeBodies = {for (final s in before) s.slug: s.body};
      final beforeDescriptions = {for (final s in before) s.slug: s.description};

      final suggestions = await service.curateSkills(
        now: DateTime.now().add(const Duration(days: 40)),
      );

      final unused = suggestions.where((s) => s.kind == 'unused').toList();
      expect(
        unused.where((s) => s.title == 'Old Trick'),
        hasLength(1),
        reason: 'a never-used skill older than 30 days is flagged unused',
      );
      expect(unused.firstWhere((s) => s.title == 'Old Trick').detail,
          contains('Never loaded'));

      final stale = suggestions.where((s) => s.kind == 'stale').toList();
      expect(stale, hasLength(1));
      expect(stale.single.title, 'Weekly Review');
      expect(stale.single.detail, contains('Last used'));
      expect(stale.single.detail, contains('1 total uses'));

      final overlap = suggestions.where((s) => s.kind == 'overlap').toList();
      expect(overlap, isNotEmpty);
      final tripOverlap = overlap.firstWhere(
        (s) => s.title.contains('Trip Planner') && s.title.contains('Trip Packing'),
      );
      expect(tripOverlap.detail, contains('itinerary'));

      // Curating is advisory only: nothing edited, nothing deleted.
      final after = await service.listSkills();
      expect(after, hasLength(before.length));
      for (final skill in after) {
        expect(skill.body, beforeBodies[skill.slug]);
        expect(skill.description, beforeDescriptions[skill.slug]);
      }
      final oldTrick = File(
        '${tempDir.path}/notebook/skills/old-trick/SKILL.md',
      );
      expect(await oldTrick.exists(), isTrue);
      expect(await oldTrick.readAsString(), contains('Old body stays put.'));
      final usage = await service.skillUsage();
      expect(usage.keys, ['weekly-review']);
    });
  });
}
