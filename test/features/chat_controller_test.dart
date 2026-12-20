import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lm_mini_chat/data/chat_db.dart';
import 'package:lm_mini_chat/features/chat/chat_controller.dart';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:lm_mini_chat/services/inference_engine.dart';
import 'package:lm_mini_chat/services/web_search_service.dart';
import 'package:lm_mini_chat/state/providers.dart';

import '../helpers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FlutterSecureStorage.setMockInitialValues({});

  late FakeEngine engine;
  late ChatDb db;
  late ProviderContainer container;
  late ChatController controller;

  ChatState s() => container.read(chatControllerProvider);

  void make({
    ServerModelsState models = defaultTestModels,
    List<Override> overrides = const [],
  }) {
    engine = FakeEngine();
    db = memoryDb();
    container = testContainer(
      engine: engine,
      db: db,
      models: models,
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
    // Isolate persisted settings (web-search provider, keys) between tests.
    FlutterSecureStorage.setMockInitialValues({});
    make();
  });

  group('send validation', () {
    test('rejects empty and whitespace input without touching the engine',
        () async {
      expect(await controller.send(''), isFalse);
      expect(await controller.send('   '), isFalse);
      expect(engine.requests, isEmpty);
      expect(s().messages, isEmpty);
    });

    test('rejects send when no model is active, keeping the draft', () async {
      make(models: const ServerModelsState());
      expect(await controller.send('hello'), isFalse);
      expect(s().error, contains('No server model selected'));
      expect(s().isGenerating, isFalse);
      expect(engine.requests, isEmpty);
    });

    test('rejects a overlapping send while generating', () async {
      expect(await controller.send('first'), isTrue);
      expect(await controller.send('second'), isFalse);
      expect(engine.requests, hasLength(1));
      await pumpEventQueue();
      final rows = await db.getMessages(s().conversationId!);
      expect(rows.map((r) => r.content), ['first']);
    });
  });

  group('streaming a reply', () {
    test(
        'persists user + assistant messages and updates state as tokens arrive',
        () async {
      final accepted = await controller.send('  Hello  ');
      expect(accepted, isTrue);
      expect(engine.loadedModels.single.id, 'test-model');
      expect(engine.requests.single.messages.single.content, 'Hello');
      expect(engine.requests.single.params.maxTokens, 2048);

      expect(s().isGenerating, isTrue);
      expect(s().messages, hasLength(2));
      expect(s().messages.first.role, ChatRole.user);
      expect(s().messages.last.isStreaming, isTrue);

      engine.emitContent('Hi');
      await pumpEventQueue();
      expect(s().messages.last.content, 'Hi');
      expect(s().messages.last.isStreaming, isTrue);

      engine.emitContent(' there');
      await engine.finish();
      await pumpEventQueue(times: 40);

      expect(s().isGenerating, isFalse);
      expect(s().messages.last.content, 'Hi there');
      expect(s().messages.last.isStreaming, isFalse);
      expect(s().error, isNull);

      final cid = s().conversationId!;
      final conversation = await db.getConversation(cid);
      expect(conversation!.title, 'Hello');
      expect(conversation.modelId, 'test-model');
      final rows = await db.getMessages(cid);
      expect(rows.map((r) => r.role), ['user', 'assistant']);
      expect(rows.last.content, 'Hi there');
    });

    test('truncates long titles to 60 chars with an ellipsis', () async {
      final long = 'x' * 100;
      await controller.send(long);
      await engine.finish();
      await pumpEventQueue(times: 40);
      final c = await db.getConversation(s().conversationId!);
      expect(c!.title.length, 61);
      expect(c.title.endsWith('…'), isTrue);
    });

    test('reasoning streams separately, persists, and is not resent as history',
        () async {
      await controller.send('think');
      engine.emitReasoning('Let me think');
      engine.emitContent('Answer');
      await pumpEventQueue();
      expect(s().messages.last.reasoning, 'Let me think');
      expect(s().messages.last.content, 'Answer');
      await engine.finish();
      await pumpEventQueue(times: 40);

      final cid = s().conversationId!;
      final rows = await db.getMessages(cid);
      expect(rows.last.reasoning, 'Let me think');
      expect(rows.last.content, 'Answer');

      // Next turn: reasoning is not sent back to the server.
      await controller.send('again');
      final messages = engine.requests.last.messages;
      expect(messages.map((m) => m.content).toList(),
          ['think', 'Answer', 'again']);
      expect(messages.any((m) => m.content.contains('Let me think')), isFalse);
    });

    test('reasoning-only reply retries once with a larger token budget',
        () async {
      await controller.send('hard question');
      engine.emitReasoning('Thinking without an answer');
      await engine.finish();
      await pumpEventQueue(times: 40);

      // The first attempt burned its budget thinking: retry with 2x tokens.
      expect(engine.requests, hasLength(2));
      expect(engine.requests.last.params.maxTokens,
          greaterThan(engine.requests.first.params.maxTokens));
      expect(s().isGenerating, isTrue);
      expect(s().messages.last.isStreaming, isTrue);

      engine.emitContent('Real answer');
      await engine.finish();
      await pumpEventQueue(times: 40);

      final state = s();
      expect(state.isGenerating, isFalse);
      expect(state.error, isNull);
      expect(state.messages.last.content, 'Real answer');
      final rows = await db.getMessages(state.conversationId!);
      expect(rows.last.content, 'Real answer');
    });

    test('reasoning-only completion still surfaces an error after retry',
        () async {
      await controller.send('hard question');
      engine.emitReasoning('Thinking forever without an answer');
      await engine.finish();
      await pumpEventQueue(times: 40);

      // Second attempt is also reasoning-only: give up and explain why.
      engine.emitReasoning('Thinking forever without an answer');
      await engine.finish();
      await pumpEventQueue(times: 40);

      final state = s();
      expect(engine.requests, hasLength(2));
      expect(state.isGenerating, isFalse);
      expect(state.messages.last.content, isEmpty);
      expect(
          state.messages.last.reasoning, 'Thinking forever without an answer');
      expect(state.error, contains('tokens thinking'));
      expect(state.error, contains('Max tokens'));

      // The thinking is still saved so the user can read it later.
      final rows = await db.getMessages(state.conversationId!);
      expect(rows.last.reasoning, 'Thinking forever without an answer');
      expect(rows.last.content, isEmpty);
    });

    test('system prompt is sent first in every request and is per conversation',
        () async {
      controller.setSystemPrompt('You are terse.');
      await controller.send('one');
      await engine.finish();
      await pumpEventQueue(times: 40);
      await controller.send('two');
      final sent = engine.requests.last.messages;
      expect(sent.first.role, ChatRole.system);
      expect(sent.first.content, 'You are terse.');
      expect(sent.map((m) => m.content).toList(),
          ['You are terse.', 'one', '', 'two'].where((c) => c != '').toList());
    });

    test('system prompt edits are debounced and persisted to the conversation',
        () async {
      await controller.send('hi');
      engine.emitContent('ok');
      await engine.finish();
      await pumpEventQueue(times: 40);
      final cid = s().conversationId!;

      controller.setSystemPrompt('v1');
      controller.setSystemPrompt('v2');
      await Future<void>.delayed(const Duration(milliseconds: 450));

      expect((await db.getConversation(cid))!.systemPrompt, 'v2');
    });
  });

  group('stop', () {
    test('cancels the engine, keeps partial output, and persists it', () async {
      await controller.send('hi');
      engine.emitContent('Partial');
      await pumpEventQueue();

      controller.stop();
      await pumpEventQueue(times: 40);

      expect(engine.cancelCount, greaterThanOrEqualTo(1));
      expect(s().isGenerating, isFalse);
      expect(s().messages.last.isStreaming, isFalse);
      expect(s().messages.last.content, 'Partial');

      final rows = await db.getMessages(s().conversationId!);
      expect(rows.last.content, 'Partial');
    });

    test('a zero-output stop drops the empty assistant bubble', () async {
      await controller.send('hi');
      controller.stop();
      await pumpEventQueue(times: 40);

      expect(s().isGenerating, isFalse);
      expect(s().messages, hasLength(1));
      expect(s().messages.single.role, ChatRole.user);
      final rows = await db.getMessages(s().conversationId!);
      expect(rows, hasLength(1));
    });

    test('stop when idle is a no-op', () async {
      controller.stop();
      expect(s().isGenerating, isFalse);
      expect(s().messages, isEmpty);
    });
  });

  group('errors', () {
    test('stream error with partial output keeps the partial reply', () async {
      await controller.send('hi');
      engine.emitContent('Half');
      engine.emitError(const InferenceException('connection dropped'));
      await engine.finish();
      await pumpEventQueue(times: 40);

      expect(s().isGenerating, isFalse);
      expect(s().error, 'connection dropped');
      expect(s().messages.last.content, 'Half');
      expect(s().messages.last.isStreaming, isFalse);
      final rows = await db.getMessages(s().conversationId!);
      expect(rows.last.content, 'Half');
    });

    test('error with no output removes the placeholder bubble', () async {
      await controller.send('hi');
      engine.emitError(const InferenceException('server exploded'));
      await engine.finish();
      await pumpEventQueue(times: 40);

      expect(s().isGenerating, isFalse);
      expect(s().error, 'server exploded');
      expect(s().messages, hasLength(1));
      expect(
        (await db.getMessages(s().conversationId!)).map((m) => m.role),
        ['user'],
      );
    });

    test('non-InferenceException errors get a readable fallback message',
        () async {
      await controller.send('hi');
      engine.emitError(StateError('boom'));
      await engine.finish();
      await pumpEventQueue(times: 40);
      expect(s().error, contains('Generation failed'));
    });

    test('a synchronous generate throw is surfaced and does not wedge state',
        () async {
      engine.generateError = StateError('sync failure');
      final accepted = await controller.send('hi');
      await pumpEventQueue(times: 40);

      expect(accepted, isTrue);
      expect(s().isGenerating, isFalse);
      expect(s().error, contains('Generation failed'));
      expect(s().messages, hasLength(1));
    });

    test('a loadModel failure surfaces the error and clears generating',
        () async {
      engine.loadModelError = const InferenceException('model unavailable');
      final accepted = await controller.send('hi');
      await pumpEventQueue(times: 40);

      expect(accepted, isTrue);
      expect(s().isGenerating, isFalse);
      expect(s().error, 'model unavailable');
      expect(s().messages, hasLength(1));
    });
  });

  group('conversation lifecycle', () {
    test('newConversation resets state and ignores stale stream completions',
        () async {
      await controller.send('hi');
      engine.emitContent('a');
      await pumpEventQueue();
      final oldCid = s().conversationId!;

      controller.newConversation();
      expect(s().conversationId, isNull);
      expect(s().messages, isEmpty);
      expect(s().isGenerating, isFalse);

      engine.emitContent('b');
      await engine.finish();
      await pumpEventQueue(times: 40);

      // Only the user message from the abandoned send was persisted.
      final rows = await db.getMessages(oldCid);
      expect(rows.map((r) => r.role), ['user']);
      expect(s().messages, isEmpty);
    });

    test('loadConversation restores messages, reasoning, and system prompt',
        () async {
      final cid = await db.insertConversation(
        title: 'saved',
        systemPrompt: 'stored prompt',
      );
      await db.insertMessage(conversationId: cid, role: 'user', content: 'q');
      await db.insertMessage(
        conversationId: cid,
        role: 'assistant',
        content: 'a',
        reasoning: 'why',
      );

      await controller.loadConversation(cid);
      expect(s().conversationId, cid);
      expect(s().systemPrompt, 'stored prompt');
      expect(s().messages.map((m) => m.content), ['q', 'a']);
      expect(s().messages.last.reasoning, 'why');
      expect(s().isGenerating, isFalse);
    });

    test('loading a superseded conversation is ignored', () async {
      final a = await db.insertConversation(title: 'a');
      await db.insertMessage(conversationId: a, role: 'user', content: 'A');
      final b = await db.insertConversation(title: 'b');
      await db.insertMessage(conversationId: b, role: 'user', content: 'B');

      final first = controller.loadConversation(a);
      final second = controller.loadConversation(b);
      await Future.wait([first, second]);
      expect(s().conversationId, b);
      expect(s().messages.single.content, 'B');
    });

    test('deleteConversation clears the open conversation and cascades',
        () async {
      await controller.send('hi');
      engine.emitContent('reply');
      await engine.finish();
      await pumpEventQueue(times: 40);
      final cid = s().conversationId!;
      expect(await db.getMessages(cid), hasLength(2));

      await controller.deleteConversation(cid);
      expect(s().conversationId, isNull);
      expect(s().messages, isEmpty);
      expect(await db.getConversation(cid), isNull);
      expect(await db.getMessages(cid), isEmpty);
    });

    test('deleteConversation on another conversation leaves the open one alone',
        () async {
      await controller.send('hi');
      engine.emitContent('ok');
      await engine.finish();
      await pumpEventQueue(times: 40);
      final openId = s().conversationId!;
      final other = await db.insertConversation(title: 'other');

      await controller.deleteConversation(other);
      expect(s().conversationId, openId);
      expect(s().messages, hasLength(2));
    });

    test('clearError clears the banner error', () async {
      make(models: const ServerModelsState());
      await controller.send('hi');
      expect(s().error, isNotNull);
      controller.clearError();
      expect(s().error, isNull);
    });
  });

  group('web search', () {
    http.StreamedResponse searchJson(Object body, {int status = 200}) =>
        streamedResponse(
          [utf8.encode(jsonEncode(body))],
          statusCode: status,
          headers: const {'content-type': 'application/json'},
        );

    test('injects results as a system message before generating', () async {
      final stub = StubHttpClient((request) async {
        expect(request.url.host, 'searx.local');
        return searchJson({
          'results': [
            {
              'title': 'Result One',
              'url': 'https://one.example',
              'content': 'Fact one',
            },
          ],
        });
      });
      make(overrides: [
        webSearchServiceProvider.overrideWithValue(
          WebSearchService(client: stub),
        ),
      ]);
      final notifier = container.read(settingsProvider.notifier);
      await notifier.setSearchProvider(WebSearchProvider.searxng);
      await notifier.setSearxngUrl('http://searx.local');

      expect(await controller.send('what happened today'), isTrue);
      await pumpEventQueue(times: 40);

      final messages = engine.requests.single.messages;
      expect(messages.first.role, ChatRole.system);
      expect(messages.first.content, contains('Result One'));
      expect(messages.first.content, contains('https://one.example'));
      expect(messages.first.content, contains('Fact one'));
      expect(messages.first.content, contains('SearXNG'));
      // The user's question is still in the request.
      expect(messages.last.content, 'what happened today');
      expect(s().isSearching, isFalse);

      engine.emitContent('Answer');
      await engine.finish();
      await pumpEventQueue(times: 40);
      expect(s().messages.last.content, 'Answer');
    });

    test('merges results into the existing system prompt', () async {
      final stub = StubHttpClient((_) async => searchJson({
            'results': [
              {
                'title': 'T',
                'url': 'https://x.example',
                'content': 'C',
              },
            ],
          }));
      make(overrides: [
        webSearchServiceProvider.overrideWithValue(
          WebSearchService(client: stub),
        ),
      ]);
      controller.setSystemPrompt('Be brief.');
      await container
          .read(settingsProvider.notifier)
          .setSearchProvider(WebSearchProvider.searxng);
      await container
          .read(settingsProvider.notifier)
          .setSearxngUrl('http://searx.local');

      await controller.send('query');
      await pumpEventQueue(times: 40);
      final messages = engine.requests.single.messages;
      final system = messages.where((m) => m.role == ChatRole.system);
      expect(system, hasLength(1));
      expect(system.single.content, startsWith('Be brief.'));
      expect(system.single.content, contains('https://x.example'));
    });

    test('turns a search failure into an error without calling the model',
        () async {
      final stub = StubHttpClient(
          (_) async => searchJson({'error': 'down'}, status: 500));
      make(overrides: [
        webSearchServiceProvider.overrideWithValue(
          WebSearchService(client: stub),
        ),
      ]);
      await container
          .read(settingsProvider.notifier)
          .setSearchProvider(WebSearchProvider.searxng);
      await container
          .read(settingsProvider.notifier)
          .setSearxngUrl('http://searx.local');

      expect(await controller.send('query'), isTrue);
      await pumpEventQueue(times: 40);

      final state = s();
      expect(state.isGenerating, isFalse);
      expect(state.isSearching, isFalse);
      expect(state.error, contains('HTTP 500'));
      // User message kept, no assistant placeholder, no model request.
      expect(state.messages.map((m) => m.content), ['query']);
      expect(engine.requests, isEmpty);
    });

    test('uses the configured Tavily key and provider', () async {
      final stub = StubHttpClient((request) async {
        expect(request.url.toString(), WebSearchService.tavilyEndpoint);
        expect(request.headers['Authorization'], 'Bearer tvly-key');
        return searchJson({
          'results': [
            {
              'title': 'Tavily hit',
              'url': 'https://tav.example',
              'content': 'Snippet',
            },
          ],
        });
      });
      make(overrides: [
        webSearchServiceProvider.overrideWithValue(
          WebSearchService(client: stub),
        ),
      ]);
      final notifier = container.read(settingsProvider.notifier);
      await notifier.setTavilyApiKey('tvly-key');
      await notifier.setSearchProvider(WebSearchProvider.tavily);

      await controller.send('query');
      await pumpEventQueue(times: 40);
      expect(engine.requests.single.messages.first.content,
          contains('Tavily hit'));
    });
  });

  group('regenerate', () {
    test('replaces the last reply without duplicating the user message',
        () async {
      await controller.send('hello');
      engine.emitContent('first answer');
      await engine.finish();
      await pumpEventQueue(times: 40);
      final cid = s().conversationId!;
      expect(s().messages.map((m) => m.content), ['hello', 'first answer']);

      expect(await controller.regenerate(), isTrue);
      await pumpEventQueue(times: 40);
      expect(engine.requests, hasLength(2));
      expect(engine.requests.last.messages.map((m) => m.content), ['hello']);
      expect(s().isGenerating, isTrue);
      expect(s().messages.last.isStreaming, isTrue);
      expect(s().messages.where((m) => m.role == ChatRole.user), hasLength(1));

      engine.emitContent('second answer');
      await engine.finish();
      await pumpEventQueue(times: 40);

      expect(s().messages.map((m) => m.content), ['hello', 'second answer']);
      final rows = await db.getMessages(cid);
      expect(rows.map((r) => r.content), ['hello', 'second answer']);
    });

    test('is rejected with no conversation or a user message', () async {
      expect(await controller.regenerate(), isFalse);
      expect(engine.requests, isEmpty);
    });

    test('is rejected while a reply is still streaming', () async {
      await controller.send('hello');
      await pumpEventQueue(times: 20);
      expect(await controller.regenerate(), isFalse);
      expect(engine.requests, hasLength(1));
    });
  });
}
