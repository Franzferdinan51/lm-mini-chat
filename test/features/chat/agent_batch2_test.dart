import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lm_mini_chat/data/chat_db.dart';
import 'package:lm_mini_chat/features/chat/chat_controller.dart';
import 'package:lm_mini_chat/services/assistant_memory.dart';
import 'package:lm_mini_chat/services/conversation_extras.dart';
import 'package:lm_mini_chat/services/fallback_engine.dart';
import 'package:lm_mini_chat/services/inference_engine.dart';
import 'package:lm_mini_chat/services/moa_service.dart';
import 'package:lm_mini_chat/services/notebook_service.dart';
import 'package:lm_mini_chat/services/loop_service.dart';
import 'package:lm_mini_chat/state/providers.dart';

import '../../helpers.dart';

/// Multi-stream fake engine: keeps one StreamController per generate() call
/// so parallel MoA fan-outs and sequential tool-loop requests can be driven
/// independently without overwriting each other.
class MultiFakeEngine implements InferenceEngine {
  final List<ChatRequest> requests = [];
  final List<StreamController<EngineEvent>> controllers = [];
  final List<ModelInfo> loadedModels = [];
  ModelInfo? _current;

  @override
  String get displayName => 'MultiFakeEngine';

  @override
  ModelInfo? get currentModel => _current;

  @override
  Future<void> loadModel(ModelInfo model) async {
    _current = model;
    loadedModels.add(model);
  }

  @override
  Future<void> unload() async {}

  @override
  Stream<EngineEvent> generate(ChatRequest request) {
    requests.add(request);
    final controller = StreamController<EngineEvent>();
    controllers.add(controller);
    return controller.stream;
  }

  Future<void> replyAt(int index, String text) async {
    final c = controllers[index];
    if (!c.isClosed) {
      c.add(ContentEvent(text));
      await c.close();
    }
  }
}

Future<void> pumpUntil(
  bool Function() condition, {
  int maxRounds = 120,
}) async {
  for (var i = 0; i < maxRounds; i++) {
    if (condition()) return;
    await pumpEventQueue(times: 5);
  }
}

class ScriptedPrimaryEngine extends FakeEngine {
  ScriptedPrimaryEngine({this.eventsBeforeError = const []});

  final List<EngineEvent> eventsBeforeError;

  @override
  Stream<EngineEvent> generate(ChatRequest request) async* {
    for (final e in eventsBeforeError) {
      yield e;
    }
    throw Exception('primary unreachable');
  }
}

class StaticCandidateEngine extends FakeEngine {
  @override
  Stream<EngineEvent> generate(ChatRequest request) async* {
    yield const ContentEvent('candidate reply');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late NotebookService notebook;
  late ChatDb db;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('agent_batch2_nb');
    notebook = NotebookService(directoryProvider: () async => tempDir);
    db = memoryDb();
  });

  tearDown(() async {
    await db.close();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  ProviderContainer buildContainer(
    MultiFakeEngine engine, {
    List<Override> extra = const [],
  }) {
    final container = testContainer(
      engine: engine,
      db: db,
      overrides: [
        notebookServiceProvider.overrideWithValue(notebook),
        ...extra,
      ],
    );
    return container;
  }

  test('ConversationExtras persists goalPaused, loop, and todos independently', () async {
    final store = ConversationExtrasStore(inMemory: true);
    await store.writeGoal(7, 'Finish build');
    await store.writeGoal(7, 'Finish build', paused: true);
    final loopJson = SessionLoop(
      prompt: 'Check CI',
      interval: const Duration(minutes: 5),
      nextRunAtIso: DateTime.now().toIso8601String(),
    ).toJson();
    await store.writeLoop(7, loopJson);
    await store.writeTodos(7, [
      const AgentTodoItem(content: 'Step A', status: 'in_progress').toJson(),
    ]);

    final loaded = await store.read(7);
    expect(loaded.goal, 'Finish build');
    expect(loaded.goalPaused, isTrue);
    expect(loaded.loop, isNotNull);
    expect(loaded.loop!['prompt'], 'Check CI');
    expect(loaded.todos, hasLength(1));
    expect(loaded.todos.first['content'], 'Step A');

    await store.writeGoal(7, null);
    final afterClear = await store.read(7);
    expect(afterClear.goal, isEmpty);
    expect(afterClear.goalPaused, isFalse);
    // Unrelated fields survive goal clear.
    expect(afterClear.loop, isNotNull);
    expect(afterClear.todos, hasLength(1));
  });

  test('FallbackEngine without candidates rethrows after leading UsageEvent without text', () async {
    final primary = ScriptedPrimaryEngine(
      eventsBeforeError: [
        UsageEvent(
          promptTokens: 5,
          completionTokens: 0,
          totalTokens: 5,
        ),
      ],
    );
    final fb = FallbackEngine(
      primary: primary,
      candidates: () => const [],
      engineFactory: (_) => StaticCandidateEngine(),
    );
    final seen = <EngineEvent>[];
    Object? caught;
    try {
      await for (final e in fb.generate(const ChatRequest(messages: []))) {
        seen.add(e);
      }
    } catch (e) {
      caught = e;
    }
    expect(caught, isA<Exception>());
    expect(seen.whereType<ContentEvent>(), isEmpty);
  });

  test('FallbackEngine retries candidate after leading UsageEvent', () async {
    final primary = ScriptedPrimaryEngine(
      eventsBeforeError: [
        UsageEvent(promptTokens: 5, completionTokens: 0, totalTokens: 5),
      ],
    );
    var candidateBuilt = 0;
    final candidateEngine = StaticCandidateEngine();
    final fb = FallbackEngine(
      primary: primary,
            candidates: () {
        final list = [FallbackCandidate(name: 'Backup', baseUrl: 'http://b.local')];
        return list;
      },
      engineFactory: (_) {
        candidateBuilt++;
        return candidateEngine;
      },
    );
    final emitted = <String>[];
    await for (final e in fb.generate(const ChatRequest(messages: []))) {
      if (e is ContentEvent) emitted.add(e.text);
    }
    expect(emitted, contains('candidate reply'));
    expect(candidateBuilt, 1);
  });

  test('todo tool maintains persistent plan without approval prompt', () async {
    final engine = MultiFakeEngine();
    final container = buildContainer(engine);
    addTearDown(container.dispose);
    final controller = container.read(chatControllerProvider.notifier);
    final stateFn = () => container.read(chatControllerProvider);

    final sendFuture = controller.send('Plan my refactor in steps');
    await pumpUntil(() => engine.requests.length == 1);
    final toolBlock = '```mcp\n'
        '{"server":"builtin","tool":"todo","arguments":{'
        '"action":"set","items":["Read code",'
        '{"content":"Patch controller","status":"in_progress"}]}}\n'
        '```';
    await engine.replyAt(0, toolBlock);
    await pumpUntil(() => engine.requests.length >= 2);

    expect(stateFn().todos, hasLength(2));
    expect(stateFn().todos[0].content, 'Read code');
    expect(stateFn().todos[1].status, 'in_progress');
    final toolResultMsg = engine.requests[1].messages.last.content;
    expect(toolResultMsg, contains('Agent plan set'));

    // Plan is persisted into conversation extras for reopen.
    final cid = stateFn().conversationId;
    expect(cid, isNotNull);
    final extras = await container.read(conversationExtrasProvider).read(cid!);
    expect(extras.todos, hasLength(2));

    // Tool continuation streams next request; finish it.
    await engine.replyAt(1, 'I set up a two-step plan.');
    await sendFuture;
    await pumpUntil(() => !stateFn().isGenerating);
    expect(stateFn().isGenerating, isFalse);

    controller.cycleTodoItem(0);
    expect(stateFn().todos.first.status, 'in_progress');
    await controller.clearTodos();
    expect(stateFn().todos, isEmpty);
    final cleared = await container.read(conversationExtrasProvider).read(cid);
    expect(cleared.todos, isEmpty);
  });

  test('todo in incognito stays in memory only and never persists', () async {
    final engine = MultiFakeEngine();
    final container = buildContainer(engine);
    addTearDown(container.dispose);
    final controller = container.read(chatControllerProvider.notifier);
    controller.setIncognito(true);

    final f = controller.send('Plan incognito task');
    await pumpUntil(() => engine.requests.length == 1);
    await engine.replyAt(
      0,
      '```mcp\n{"server":"builtin","tool":"todo","arguments":'
      '{"action":"set","items":["Secret step"]}}\n```',
    );
    await pumpUntil(() => engine.requests.length >= 2);
    expect(container.read(chatControllerProvider).todos, hasLength(1));
    final extras = await container.read(conversationExtrasProvider).read(-1);
    expect(extras.todos, isEmpty);
    await engine.replyAt(1, 'Done.');
    await f;
  });

  test('NotebookService.patchSkill enforces unique exact substring', () async {
    await notebook.saveSkill(
      name: 'git-rules',
      description: 'Git safety rules',
      body: 'Step one: fetch.\nStep two: commit.\nRepeat line.\nRepeat line.',
    );

    final patched = await notebook.patchSkill(
      name: 'git-rules',
      oldText: 'Step two: commit.',
      newText: 'Step two: commit signed.',
    );
    expect(patched.body, contains('Step two: commit signed.'));

    expect(
      () => notebook.patchSkill(
        name: 'git-rules',
        oldText: 'Does not exist',
        newText: 'x',
      ),
      throwsA(isA<NotebookException>()),
    );
    expect(
      () => notebook.patchSkill(
        name: 'git-rules',
        oldText: 'Repeat line.',
        newText: 'x',
      ),
      throwsA(isA<NotebookException>()),
    );
    expect(
      () => notebook.patchSkill(
        name: 'missing-skill',
        oldText: 'a',
        newText: 'b',
      ),
      throwsA(isA<NotebookException>()),
    );

    final onDisk = await notebook.loadSkill('git-rules');
    expect(onDisk, isNotNull);
    expect(onDisk!.body, contains('commit signed.'));
  });

  test('skill_manage create and patch work through tool loop', () async {
    final engine = MultiFakeEngine();
    final container = buildContainer(engine);
    addTearDown(container.dispose);
    final controller = container.read(chatControllerProvider.notifier);

    final createFuture = controller.send('Save a skill');
    await pumpUntil(() => engine.requests.length == 1);
    final createFence = '```mcp\n'
        '{"server":"builtin","tool":"skill_manage","arguments":{'
        '"action":"create","name":"test-skill",'
        '"description":"Test workflow skill",'
        '"instructions":"Run analyze. Then run tests."}}\n```';
    await engine.replyAt(0, createFence);
    await pumpUntil(() => engine.requests.length >= 2);
    await engine.replyAt(1, 'Saved it.');
    await createFuture;

    var saved = await notebook.loadSkill('test-skill');
    expect(saved, isNotNull);
    expect(saved!.body, contains('Run analyze.'));

    final patchFuture = controller.send('Patch that skill');
    await pumpUntil(() => engine.requests.length == 3);
    final patchFence = '```mcp\n'
        '{"server":"builtin","tool":"skill_manage","arguments":{'
        '"action":"patch","name":"test-skill",'
        '"old_text":"Then run tests.",'
        '"new_text":"Then run targeted tests with --timeout 45s."}}\n```';
    await engine.replyAt(2, patchFence);
    await pumpUntil(() => engine.requests.length >= 4);
    await engine.replyAt(3, 'Patched.');
    await patchFuture;

    saved = await notebook.loadSkill('test-skill');
    expect(saved!.body, contains('Then run targeted tests with --timeout 45s.'));
  });

  test('/moa fans out to reference modelOverrides then synthesizes', () async {
    final store = MoaPresetStore(inMemory: true);
    await store.save(
      MoaPreset(
        id: 'panel-1',
        name: 'ReviewPanel',
        referenceModelIds: ['ref-alpha', 'ref-beta'],
        aggregatorModelId: 'agg-model',
      ),
    );
    final engine = MultiFakeEngine();
    final container = buildContainer(
      engine,
      extra: [moaPresetStoreProvider.overrideWithValue(store)],
    );
    addTearDown(container.dispose);
    final controller = container.read(chatControllerProvider.notifier);
    final stateFn = () => container.read(chatControllerProvider);

    final future = controller.send('/moa Review this architecture');
    await pumpUntil(() => engine.requests.length == 2);

    final advisorReqs = engine.requests.sublist(0, 2);
    final overrideIds = advisorReqs.map((r) => r.modelOverride).toSet();
    expect(overrideIds, {'ref-alpha', 'ref-beta'});
    // Advisor prompts contain only user messages (no system or tool loops).
    for (final r in advisorReqs) {
      expect(r.messages.every((m) => m.role == ChatRole.user), isTrue);
    }

    await engine.replyAt(0, 'Alpha says modularize.');
    await engine.replyAt(1, 'Beta says test boundaries.');
    await pumpUntil(() => engine.requests.length == 3);

    final aggReq = engine.requests[2];
    expect(aggReq.modelOverride, 'agg-model');
    final aggUserText = aggReq.messages.last.content;
    expect(aggUserText, contains('Alpha says modularize.'));
    expect(aggUserText, contains('Beta says test boundaries.'));
    expect(aggUserText, contains('Review this architecture'));

    await engine.replyAt(2, 'Combined answer here.');
    await future;
    await pumpUntil(() => !stateFn().isGenerating);

    expect(stateFn().isGenerating, isFalse);
    final userBubbles =
        stateFn().messages.where((m) => m.role == ChatRole.user).toList();
    expect(userBubbles.single.content, 'Review this architecture');
    expect(userBubbles.single.content.contains('Alpha says'), isFalse);
    expect(stateFn().moaStatusNote, contains('2/2'));
    // Active chat model stays the selected model, not an advisor id.
    expect(engine.currentModel?.id, 'test-model');

    // Cleanup any review banner state if none was generated.
    expect(stateFn().pendingReview, isNull);
  });

  test('@chat and @skill expand into model request, not visible bubble', () async {
    await notebook.saveSkill(
      name: 'release-check',
      description: 'Release verification',
      body: 'Always verify remote SHA after push.',
    );
    final cid = await db.insertConversation(title: 'Prior facts');
    await db.insertMessage(
      conversationId: cid,
      role: 'user',
      content: 'Our codename is Starlight-99.',
    );
    await db.insertMessage(
      conversationId: cid,
      role: 'assistant',
      content: 'Noted Starlight-99.',
    );

    final engine = MultiFakeEngine();
    final container = buildContainer(engine);
    addTearDown(container.dispose);
    final controller = container.read(chatControllerProvider.notifier);
    await controller.loadConversation(cid);

    final typed = 'Summarize using @skill:release-check and @chat:Starlight-99';
    final future = controller.send(typed);
    await pumpUntil(() => engine.requests.isNotEmpty);

    final req = engine.requests.first;
    final lastUser = req.messages.last.content;
    expect(lastUser, contains('--- Attached Context ---'));
    expect(lastUser, contains('Always verify remote SHA after push.'));
    expect(lastUser, contains('Starlight-99'));

    final visibleUsers = container
        .read(chatControllerProvider)
        .messages
        .where((m) => m.role == ChatRole.user)
        .map((m) => m.content);
    expect(visibleUsers.last, typed);
    expect(visibleUsers.last.contains('--- Attached Context ---'), isFalse);

    // Skill usage recorded by @skill load.
    final usage = await notebook.skillUsage();
    expect(usage['release-check']?.uses, greaterThanOrEqualTo(1));

    await engine.replyAt(0, 'Summary ready.');
    await future;
  });

  test('/loop --later persists without firing, pause/resume/stop work', () async {
    final engine = MultiFakeEngine();
    final container = buildContainer(engine);
    addTearDown(container.dispose);
    final controller = container.read(chatControllerProvider.notifier);
    final stateFn = () => container.read(chatControllerProvider);

    final ok = await controller.send('/loop 5m Check server health --later');
    expect(ok, isTrue);
    await pumpEventQueue(times: 20);
    expect(engine.requests, isEmpty, reason: '--later defers first wakeup');
    expect(stateFn().loop, isNotNull);
    expect(stateFn().loop!.paused, isFalse);
    expect(stateFn().loop!.ticksFired, 0);

    final cid = stateFn().conversationId;
    expect(cid, isNotNull);
    var extras = await container.read(conversationExtrasProvider).read(cid!);
    expect(extras.loop, isNotNull);

    await controller.send('/loop pause');
    expect(stateFn().loop!.paused, isTrue);

    await controller.send('/loop resume');
    expect(stateFn().loop!.paused, isFalse);

    await controller.send('/loop stop');
    expect(stateFn().loop, isNull);
    extras = await container.read(conversationExtrasProvider).read(cid);
    expect(extras.loop, isNull);
  });

  test('self-paced /loop fires wakeup and stops on LOOP_COMPLETE', () async {
    final engine = MultiFakeEngine();
    final container = buildContainer(engine);
    addTearDown(container.dispose);
    final controller = container.read(chatControllerProvider.notifier);
    final stateFn = () => container.read(chatControllerProvider);

    await controller.send('/loop Watch build status');
    await pumpUntil(() => engine.requests.isNotEmpty);
    expect(engine.requests, isNotEmpty);
    final wakeupReq = engine.requests.first;
    final userText = wakeupReq.messages.last.content;
    expect(userText, startsWith('[Loop wakeup #1]'));
    final sysText = wakeupReq.messages.first.content;
    expect(sysText, contains('## Active session loop'));

    await engine.replyAt(0, 'Build is green.\nLOOP_COMPLETE');
    await pumpUntil(() => stateFn().loop == null);
    expect(stateFn().loop, isNull);
    expect(stateFn().agentNotice, contains('Loop complete'));
    final cid = stateFn().conversationId!;
    final extras = await container.read(conversationExtrasProvider).read(cid);
    expect(extras.loop, isNull);
    await controller.stopLoop();
  });

  test('loop can be stopped while a wakeup reply is streaming', () async {
    final engine = MultiFakeEngine();
    final container = buildContainer(engine);
    addTearDown(container.dispose);
    final controller = container.read(chatControllerProvider.notifier);
    final stateFn = () => container.read(chatControllerProvider);

    await controller.send('/loop 1m Poll logs --later');
    expect(stateFn().loop, isNotNull);
    // Force a manual wakeup send via the control command path:
    // send('/loop stop') while generating must not crash and clears loop.
    final running = controller.send('Normal user turn');
    await pumpUntil(() => engine.requests.length == 1);
    final stopOk = await controller.send('/loop stop');
    expect(stopOk, isTrue);
    expect(stateFn().loop, isNull);
    // Let original turn finish cleanly to avoid pending stream at teardown.
    await engine.replyAt(0, 'Finished normal reply.');
    await running;
    await pumpUntil(() => !stateFn().isGenerating);
    expect(stateFn().isGenerating, isFalse);
  });

  test('/refine proposes review without writing until user approves', () async {
    final engine = MultiFakeEngine();
    final container = buildContainer(engine);
    addTearDown(container.dispose);
    final controller = container.read(chatControllerProvider.notifier);
    await container.read(assistantMemoryProvider.notifier).ready;

    // Seed some conversation history so /refine has material.
    final cid = await db.insertConversation(title: 'Work log');
    await db.insertMessage(
      conversationId: cid,
      role: 'user',
      content: 'Please remember our LM Studio runs on port 1234 on Mac Studio.',
    );
    await db.insertMessage(
      conversationId: cid,
      role: 'assistant',
      content: 'Got it.',
    );
    await controller.loadConversation(cid);

    final future = controller.send('/refine');
    await pumpUntil(() => engine.requests.isNotEmpty);
    await engine.replyAt(
      0,
      '{"summary":"Server port lesson","userFacts":["User likes concise answers"],'
      '"memoryFacts":["LM Studio runs on port 1234"],'
      '"skillCreates":[{"name":"server-port-note","description":"How to verify port",'
      '"instructions":"1. Check port 1234."}]}',
    );
    await future;

    final st = container.read(chatControllerProvider);
    expect(st.pendingReview, isNotNull);
    expect(st.pendingReview!.itemCount, 3);
    // Nothing silently written!
    expect(container.read(assistantMemoryProvider).memory, isEmpty);
    expect(container.read(assistantMemoryProvider).userProfile, isEmpty);
    expect(await notebook.loadSkill('server-port-note'), isNull);

    // Approve ONLY memoryFact (skip profile + skip skill create).
    final msg = await controller.applyLearningReviewSelection(
      memoryFacts: st.pendingReview!.memoryFacts,
      userFacts: const [],
      skillCreates: const [],
    );
    expect(msg, contains('Applied 1 selected update(s)'));
    expect(container.read(assistantMemoryProvider).memory, contains('port 1234'));
    expect(container.read(assistantMemoryProvider).userProfile, isEmpty);
    expect(await notebook.loadSkill('server-port-note'), isNull);
    expect(container.read(chatControllerProvider).pendingReview, isNull);
  });
}
