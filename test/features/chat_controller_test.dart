import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lm_mini_chat/data/chat_db.dart';
import 'package:lm_mini_chat/features/chat/chat_controller.dart';

import 'dart:convert';

import 'package:http/http.dart' as http;

import 'dart:io';

import 'package:lm_mini_chat/services/assistant_memory.dart';
import 'package:lm_mini_chat/services/attachment_service.dart';
import 'package:lm_mini_chat/services/builtin_tools.dart';
import 'package:lm_mini_chat/services/inference_engine.dart';
import 'package:lm_mini_chat/services/mcp_client.dart';
import 'package:lm_mini_chat/services/model_service.dart';
import 'package:lm_mini_chat/services/notebook_service.dart';
import 'package:lm_mini_chat/services/web_search_service.dart';
import 'package:lm_mini_chat/services/system_profiles.dart';
import 'package:lm_mini_chat/state/mcp_provider.dart';
import 'package:lm_mini_chat/state/providers.dart';

import '../helpers.dart';

class _RecordingAttachmentService extends AttachmentService {
  final List<String> deletedPaths = [];

  @override
  Future<void> deleteFile(ChatAttachment attachment) async {
    deletedPaths.add(attachment.path);
  }
}

class _FakeMcpClient extends McpClient {
  final List<String> calls = [];

  @override
  Future<List<McpTool>> listTools(McpServerConfig server) async => [
    McpTool(
      serverId: server.id,
      name: 'search_repos',
      description: 'Search repositories',
      inputSchema: const {'type': 'object'},
    ),
  ];

  @override
  Future<String> callTool(
    McpServerConfig server,
    String toolName,
    Map<String, dynamic> arguments,
  ) async {
    calls.add('${server.id}/$toolName:${arguments['q']}');
    return 'flutter repo result';
  }
}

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
    test(
      'rejects empty and whitespace input without touching the engine',
      () async {
        expect(await controller.send(''), isFalse);
        expect(await controller.send('   '), isFalse);
        expect(engine.requests, isEmpty);
        expect(s().messages, isEmpty);
      },
    );

    test('rejects send when no model is active, keeping the draft', () async {
      make(models: const ServerModelsState());
      expect(await controller.send('hello'), isFalse);
      expect(s().error, contains('No server model selected'));
      expect(s().isGenerating, isFalse);
      expect(engine.requests, isEmpty);
    });

    test('queues an overlapping send while generating (F7)', () async {
      expect(await controller.send('first'), isTrue);
      // F7 supersedes the old reject contract: a second send while a
      // reply streams is accepted into the queue, not rejected — it is
      // not sent to the engine (or persisted) until the reply completes.
      expect(await controller.send('second'), isTrue);
      expect(s().queuedMessages.map((q) => q.text), ['second']);
      expect(engine.requests, hasLength(1));
      await pumpEventQueue();
      final rows = await db.getMessages(s().conversationId!);
      expect(rows.map((r) => r.content), ['first']);
    });

    test('restores a queued message when draining it is rejected', () async {
      expect(await controller.send('first'), isTrue);
      expect(await controller.send('second'), isTrue);
      final fake =
          container.read(serverModelsProvider.notifier) as FakeModelsController;
      fake.setModelsForTest(const ServerModelsState());

      engine.emitContent('first answer');
      await engine.finish();
      await pumpEventQueue(times: 60);

      expect(s().isGenerating, isFalse);
      expect(s().error, contains('No server model selected'));
      expect(s().queuedMessages.map((q) => q.text), ['second']);
      expect(engine.requests, hasLength(1));
    });
  });

  group('streaming a reply', () {
    test(
      'persists user + assistant messages and updates state as tokens arrive',
      () async {
        final accepted = await controller.send('  Hello  ');
        expect(accepted, isTrue);
        expect(engine.loadedModels.single.id, 'test-model');
        expect(engine.requests.single.messages.last.content, 'Hello');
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
      },
    );

    test('truncates long titles to 60 chars with an ellipsis', () async {
      final long = 'x' * 100;
      await controller.send(long);
      await engine.finish();
      await pumpEventQueue(times: 40);
      final c = await db.getConversation(s().conversationId!);
      expect(c!.title.length, 61);
      expect(c.title.endsWith('…'), isTrue);
    });

    test(
      'reasoning streams separately, persists, and is not resent as history',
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
        expect(
          messages
              .where((m) => m.role != ChatRole.system)
              .map((m) => m.content)
              .toList(),
          ['think', 'Answer', 'again'],
        );
        expect(
          messages.any((m) => m.content.contains('Let me think')),
          isFalse,
        );
      },
    );

    test(
      'reasoning-only reply retries once with a larger token budget',
      () async {
        await controller.send('hard question');
        engine.emitReasoning('Thinking without an answer');
        await engine.finish();
        await pumpEventQueue(times: 40);

        // The first attempt burned its budget thinking: retry with 2x tokens.
        expect(engine.requests, hasLength(2));
        expect(
          engine.requests.last.params.maxTokens,
          greaterThan(engine.requests.first.params.maxTokens),
        );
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
      },
    );

    test(
      'reasoning-only completion still surfaces an error after retry',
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
          state.messages.last.reasoning,
          'Thinking forever without an answer',
        );
        expect(state.error, contains('tokens thinking'));
        expect(state.error, contains('Max tokens'));

        // The thinking is still saved so the user can read it later.
        final rows = await db.getMessages(state.conversationId!);
        expect(rows.last.reasoning, 'Thinking forever without an answer');
        expect(rows.last.content, isEmpty);
      },
    );

    test(
      'system prompt is sent first in every request and is per conversation',
      () async {
        controller.setSystemPrompt('You are terse.');
        await controller.send('one');
        await engine.finish();
        await pumpEventQueue(times: 40);
        await controller.send('two');
        final sent = engine.requests.last.messages;
        expect(sent.first.role, ChatRole.system);
        expect(sent.first.content, startsWith('You are terse.'));
        expect(sent.first.content, contains('```genui'));
        expect(sent.first.content, contains('Current date and time'));
        expect(
          sent
              .where((m) => m.role != ChatRole.system)
              .map((m) => m.content)
              .toList(),
          ['one', 'two'],
        );
      },
    );

    test(
      'system prompt edits are debounced and persisted to the conversation',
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
      },
    );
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
      expect((await db.getMessages(s().conversationId!)).map((m) => m.role), [
        'user',
      ]);
    });

    test(
      'non-InferenceException errors get a readable fallback message',
      () async {
        await controller.send('hi');
        engine.emitError(StateError('boom'));
        await engine.finish();
        await pumpEventQueue(times: 40);
        expect(s().error, contains('Generation failed'));
      },
    );

    test('empty completion with no error surfaces a visible error', () async {
      await controller.send('hi');
      await pumpEventQueue(times: 40);
      await engine.finish();
      await pumpEventQueue(times: 40);

      expect(s().isGenerating, isFalse);
      expect(s().error, contains('empty reply'));
      expect(s().messages, hasLength(1));
      expect((await db.getMessages(s().conversationId!)).map((m) => m.role), [
        'user',
      ]);
    });

    test(
      'loading a deleted conversation reports an error and keeps state',
      () async {
        await controller.send('hi');
        await pumpEventQueue(times: 40);
        engine.emitContent('answer');
        await engine.finish();
        await pumpEventQueue(times: 40);

        final cid = s().conversationId!;
        await db.deleteConversation(cid);
        await controller.loadConversation(cid);
        await pumpEventQueue(times: 20);

        expect(s().conversationId, cid);
        expect(s().error, contains('no longer exists'));
        expect(s().messages.map((m) => m.content), ['hi', 'answer']);
      },
    );

    test(
      'a synchronous generate throw is surfaced and does not wedge state',
      () async {
        engine.generateError = StateError('sync failure');
        final accepted = await controller.send('hi');
        await pumpEventQueue(times: 40);

        expect(accepted, isTrue);
        expect(s().isGenerating, isFalse);
        expect(s().error, contains('Generation failed'));
        expect(s().messages, hasLength(1));
      },
    );

    test(
      'a loadModel failure surfaces the error and clears generating',
      () async {
        engine.loadModelError = const InferenceException('model unavailable');
        final accepted = await controller.send('hi');
        await pumpEventQueue(times: 40);

        expect(accepted, isTrue);
        expect(s().isGenerating, isFalse);
        expect(s().error, 'model unavailable');
        expect(s().messages, hasLength(1));
      },
    );
  });

  group('conversation lifecycle', () {
    test(
      'newConversation resets state and ignores stale stream completions',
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
      },
    );

    test(
      'loadConversation restores messages, reasoning, and system prompt',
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
      },
    );

    test('loading a saved reply hides leaked tool markup', () async {
      final cid = await db.insertConversation(title: 'old leak');
      await db.insertMessage(conversationId: cid, role: 'user', content: 'q');
      await db.insertMessage(
        conversationId: cid,
        role: 'assistant',
        content:
            'Forecast ready.'
            '<|start|>assistant to=mcp<|message|>'
            '{"server":"builtin","tool":"fetch","arguments":{}}',
      );

      await controller.loadConversation(cid);
      expect(s().messages.last.content, 'Forecast ready.');
      expect(s().messages.last.content.contains('<|'), isFalse);
    });

    test('opening a conversation restores its stored model', () async {
      make(
        models: const ServerModelsState(
          models: [
            ServerModel(id: 'model-a', ownedBy: 'test'),
            ServerModel(id: 'model-b', ownedBy: 'test'),
          ],
          activeModelId: 'model-a',
        ),
      );
      final cid = await db.insertConversation(
        title: 'model chat',
        modelId: 'model-b',
      );
      await controller.loadConversation(cid);

      expect(container.read(serverModelsProvider).activeModelId, 'model-b');
      final fake =
          container.read(serverModelsProvider.notifier) as FakeModelsController;
      expect(fake.selectCount, 1);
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

    test(
      'deleteConversation clears the open conversation and cascades',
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
      },
    );

    test(
      'deleteConversation on another conversation leaves the open one alone',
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
      },
    );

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
      make(
        overrides: [
          webSearchServiceProvider.overrideWithValue(
            WebSearchService(client: stub),
          ),
        ],
      );
      final notifier = container.read(settingsProvider.notifier);
      await notifier.setSearchProvider(WebSearchProvider.searxng);
      await container.read(settingsProvider.notifier).setWebSearchAsTool(false);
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
      final stub = StubHttpClient(
        (_) async => searchJson({
          'results': [
            {'title': 'T', 'url': 'https://x.example', 'content': 'C'},
          ],
        }),
      );
      make(
        overrides: [
          webSearchServiceProvider.overrideWithValue(
            WebSearchService(client: stub),
          ),
        ],
      );
      controller.setSystemPrompt('Be brief.');
      await container
          .read(settingsProvider.notifier)
          .setSearchProvider(WebSearchProvider.searxng);
      await container.read(settingsProvider.notifier).setWebSearchAsTool(false);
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

    test(
      'turns a search failure into an error without calling the model',
      () async {
        final stub = StubHttpClient(
          (_) async => searchJson({'error': 'down'}, status: 500),
        );
        make(
          overrides: [
            webSearchServiceProvider.overrideWithValue(
              WebSearchService(client: stub),
            ),
          ],
        );
        await container
            .read(settingsProvider.notifier)
            .setSearchProvider(WebSearchProvider.searxng);
        await container
            .read(settingsProvider.notifier)
            .setWebSearchAsTool(false);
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
      },
    );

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
      make(
        overrides: [
          webSearchServiceProvider.overrideWithValue(
            WebSearchService(client: stub),
          ),
        ],
      );
      final notifier = container.read(settingsProvider.notifier);
      await notifier.setTavilyApiKey('tvly-key');
      await notifier.setSearchProvider(WebSearchProvider.tavily);
      await container.read(settingsProvider.notifier).setWebSearchAsTool(false);

      await controller.send('query');
      await pumpEventQueue(times: 40);
      expect(
        engine.requests.single.messages.first.content,
        contains('Tavily hit'),
      );
    });
  });

  group('regenerate', () {
    test(
      'replaces the last reply without duplicating the user message',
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
        expect(
          engine.requests.last.messages
              .where((m) => m.role != ChatRole.system)
              .map((m) => m.content),
          ['hello'],
        );
        expect(s().isGenerating, isTrue);
        expect(s().messages.last.isStreaming, isTrue);
        expect(
          s().messages.where((m) => m.role == ChatRole.user),
          hasLength(1),
        );

        engine.emitContent('second answer');
        await engine.finish();
        await pumpEventQueue(times: 40);

        expect(s().messages.map((m) => m.content), ['hello', 'second answer']);
        final rows = await db.getMessages(cid);
        expect(rows.map((r) => r.content), ['hello', 'second answer']);
      },
    );

    test('keeps the stored reply when model selection fails', () async {
      await controller.send('hello');
      engine.emitContent('first answer');
      await engine.finish();
      await pumpEventQueue(times: 40);
      final cid = s().conversationId!;

      engine.loadModelError = const InferenceException('model unavailable');
      expect(await controller.regenerate(), isFalse);

      expect(s().messages.map((m) => m.content), ['hello', 'first answer']);
      expect(s().error, contains('model unavailable'));
      final rows = await db.getMessages(cid);
      expect(rows.map((r) => r.content), ['hello', 'first answer']);
      engine.loadModelError = null;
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

  group('attachments and editing', () {
    late Directory tempDir;
    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('lmmc-ctrl-test-');
    });
    tearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    ChatAttachment attachment(
      String name, {
      AttachmentKind kind = AttachmentKind.image,
    }) {
      final file = File('${tempDir.path}/$name')..writeAsBytesSync([1, 2, 3]);
      return ChatAttachment(
        path: file.path,
        kind: kind,
        mimeType: kind == AttachmentKind.image ? 'image/png' : 'video/mp4',
        name: name,
      );
    }

    test('send persists attachments and reload restores them', () async {
      final image = attachment('pic.png');
      expect(
        await controller.send('Describe this', attachments: [image]),
        isTrue,
      );
      await pumpEventQueue(times: 40);
      engine.emitContent('A cat.');
      await engine.finish();
      await pumpEventQueue(times: 40);

      expect(s().messages.first.attachments, hasLength(1));
      expect(s().messages.first.attachments.single.path, image.path);
      final engineMessage = engine.requests.single.messages.last;
      expect(engineMessage.attachments, hasLength(1));
      expect(engineMessage.attachments.single.path, image.path);

      final cid = s().conversationId!;
      final rows = await db.getMessages(cid);
      expect(rows.first.attachments, isNotNull);

      await controller.loadConversation(cid);
      await pumpEventQueue(times: 40);
      expect(s().messages.first.attachments, hasLength(1));
      expect(s().messages.first.attachments.single.kind, AttachmentKind.image);
      expect(s().messages.last.content, 'A cat.');
    });

    test(
      'attachment-only messages are accepted and titled by file name',
      () async {
        final video = attachment('clip.mp4', kind: AttachmentKind.video);
        expect(await controller.send('', attachments: [video]), isTrue);
        await pumpEventQueue(times: 40);
        final cid = s().conversationId!;
        final conversation = await db.getConversation(cid);
        expect(conversation?.title, 'clip.mp4');
        expect(
          engine.requests.single.messages.last.attachments.single.kind,
          AttachmentKind.video,
        );
        expect(s().messages.first.content, '');
        // Empty text and no attachments is still rejected.
        expect(await controller.send('   '), isFalse);
      },
    );

    test('skips web search for attachment-only messages', () async {
      final stub = StubHttpClient((_) async {
        fail('web search must not be called for an empty query');
      });
      make(
        overrides: [
          webSearchServiceProvider.overrideWithValue(
            WebSearchService(client: stub),
          ),
        ],
      );
      final notifier = container.read(settingsProvider.notifier);
      await notifier.setSearchProvider(WebSearchProvider.searxng);
      await container.read(settingsProvider.notifier).setWebSearchAsTool(false);
      await notifier.setSearxngUrl('http://searx.local');

      expect(
        await controller.send('', attachments: [attachment('pic.png')]),
        isTrue,
      );
      await pumpEventQueue(times: 40);
      expect(stub.requests, isEmpty);
      expect(engine.requests, hasLength(1));
      // Answer the generation so the controller isn't left generating.
      engine.emitContent('ok');
      await engine.finish();
      await pumpEventQueue(times: 40);
    });

    test(
      'editAndResend updates text, truncates later messages, and replies',
      () async {
        await controller.send('first question');
        await pumpEventQueue(times: 40);
        engine.emitContent('first answer');
        await engine.finish();
        await pumpEventQueue(times: 40);

        await controller.send('second question');
        await pumpEventQueue(times: 40);
        engine.emitContent('second answer');
        await engine.finish();
        await pumpEventQueue(times: 40);

        final cid = s().conversationId!;
        // Edit the first user message (index 0).
        expect(await controller.editAndResend(0, 'edited question'), isTrue);
        await pumpEventQueue(times: 40);
        expect(engine.requests, hasLength(3));
        expect(
          engine.requests.last.messages
              .where((m) => m.role != ChatRole.system)
              .map((m) => m.content),
          ['edited question'],
        );
        expect(s().messages.map((m) => m.content), [
          'edited question',
          '',
        ]); // placeholder streaming bubble
        engine.emitContent('edited answer');
        await engine.finish();
        await pumpEventQueue(times: 40);

        expect(s().messages.map((m) => m.content), [
          'edited question',
          'edited answer',
        ]);
        final rows = await db.getMessages(cid);
        expect(rows.map((m) => m.content), [
          'edited question',
          'edited answer',
        ]);
      },
    );

    test(
      'editAndResend rejects invalid input and generation in flight',
      () async {
        expect(await controller.editAndResend(0, 'x'), isFalse);
        await controller.send('hello');
        await pumpEventQueue(times: 40);
        expect(await controller.editAndResend(0, 'changed'), isFalse);
        engine.emitContent('answer');
        await engine.finish();
        await pumpEventQueue(times: 40);
        expect(await controller.editAndResend(0, '   '), isFalse);
        expect(await controller.editAndResend(1, 'assistant row'), isFalse);
        expect(await controller.editAndResend(99, 'bad index'), isFalse);
        expect(engine.requests, hasLength(1));
      },
    );

    test(
      'editAndResend deletes attachments of dropped later messages',
      () async {
        final files = _RecordingAttachmentService();
        make(overrides: [attachmentServiceProvider.overrideWithValue(files)]);
        await controller.send('first');
        await pumpEventQueue(times: 40);
        engine.emitContent('answer one');
        await engine.finish();
        await pumpEventQueue(times: 40);

        final image = attachment('later.png');
        await controller.send('second', attachments: [image]);
        await pumpEventQueue(times: 40);
        engine.emitContent('answer two');
        await engine.finish();
        await pumpEventQueue(times: 40);

        expect(await controller.editAndResend(0, 'edited'), isTrue);
        await pumpEventQueue(times: 40);
        expect(files.deletedPaths, contains(image.path));
        engine.emitContent('new answer');
        await engine.finish();
        await pumpEventQueue(times: 40);
      },
    );

    test(
      'leaving an incognito chat deletes its sent attachment files',
      () async {
        final files = _RecordingAttachmentService();
        make(overrides: [attachmentServiceProvider.overrideWithValue(files)]);
        controller.setIncognito(true);
        final image = attachment('secret.png');
        expect(await controller.send('secret', attachments: [image]), isTrue);
        await pumpEventQueue(times: 40);
        engine.emitContent('private answer');
        await engine.finish();
        await pumpEventQueue(times: 40);
        controller.newConversation();
        await pumpEventQueue();
        expect(files.deletedPaths, contains(image.path));
      },
    );

    test('deleting a branched message keeps shared attachment files', () async {
      final files = _RecordingAttachmentService();
      make(overrides: [attachmentServiceProvider.overrideWithValue(files)]);
      final image = attachment('shared.png');
      expect(await controller.send('look', attachments: [image]), isTrue);
      await pumpEventQueue(times: 40);
      engine.emitContent('I see it.');
      await engine.finish();
      await pumpEventQueue(times: 40);
      final sourceId = s().conversationId!;

      expect(await controller.branchFromMessage(0), isTrue);
      await pumpEventQueue(times: 40);
      final branchId = s().conversationId!;
      expect(branchId, isNot(sourceId));

      await controller.deleteMessage(s().messages.first);
      await pumpEventQueue(times: 40);
      // The source conversation still references the shared file.
      expect(files.deletedPaths, isEmpty);

      await controller.loadConversation(sourceId);
      await pumpEventQueue(times: 40);
      await controller.deleteMessage(s().messages.first);
      await pumpEventQueue(times: 40);
      expect(files.deletedPaths, contains(image.path));
    });

    test('removing a queued message deletes its attachment files', () async {
      final files = _RecordingAttachmentService();
      make(overrides: [attachmentServiceProvider.overrideWithValue(files)]);
      expect(await controller.send('first'), isTrue);
      final image = attachment('queued.png');
      expect(await controller.send('queued', attachments: [image]), isTrue);
      final queued = s().queuedMessages.single;
      controller.removeQueuedMessage(queued.id);
      await pumpEventQueue(times: 40);
      expect(files.deletedPaths, contains(image.path));
      expect(s().queuedMessages, isEmpty);
    });

    test('sendQueuedNow keeps attachments for the sent message', () async {
      final files = _RecordingAttachmentService();
      make(overrides: [attachmentServiceProvider.overrideWithValue(files)]);
      expect(await controller.send('first'), isTrue);
      final image = attachment('queued.png');
      expect(await controller.send('queued', attachments: [image]), isTrue);
      final queued = s().queuedMessages.single;
      await controller.sendQueuedNow(queued.id);
      await pumpEventQueue(times: 40);
      expect(files.deletedPaths, isNot(contains(image.path)));
      expect(s().queuedMessages, isEmpty);
      expect(
        s().messages
            .lastWhere((m) => m.role == ChatRole.user)
            .attachments
            .single
            .path,
        image.path,
      );
      expect(s().messages.last.createdAt, isNull); // streaming placeholder
      expect(
        s().messages.lastWhere((m) => m.role == ChatRole.user).createdAt,
        isNotNull,
      );
      await engine.finish();
      await pumpEventQueue(times: 40);
    });
  });

  group('assistant tools: GenUI and time', () {
    test(
      'GenUI and time tool are enabled by default in the system prompt',
      () async {
        await controller.send('hello');
        final system = engine.requests.single.messages.first;
        expect(system.role, ChatRole.system);
        expect(system.content, contains('```genui'));
        expect(system.content, contains('Current date and time'));
        await engine.finish();
      },
    );

    test(
      'GenUI and time tools can be disabled while built-in tools stay',
      () async {
        final notifier = container.read(settingsProvider.notifier);
        await notifier.setGenUiEnabled(false);
        await notifier.setTimeToolEnabled(false);
        await controller.send('hello');
        final system = engine.requests.single.messages.first;
        expect(system.role, ChatRole.system);
        expect(system.content, contains('server="builtin"'));
        expect(system.content, isNot(contains('```genui')));
        expect(system.content, isNot(contains('Current date and time')));
        await engine.finish();
      },
    );

    test(
      'disabled GenUI/time keep the custom prompt and built-in tools',
      () async {
        final notifier = container.read(settingsProvider.notifier);
        await notifier.setGenUiEnabled(false);
        await notifier.setTimeToolEnabled(false);
        controller.setSystemPrompt('Be brief.');
        await controller.send('hello');
        final first = engine.requests.single.messages.first;
        expect(first.role, ChatRole.system);
        expect(first.content, startsWith('Be brief.'));
        expect(first.content, isNot(contains('Current date and time')));
        expect(first.content, contains('server="builtin"'));
        await engine.finish();
      },
    );

    test(
      'GenUI prompt is not duplicated when the custom prompt has it',
      () async {
        controller.setSystemPrompt('Custom\n```genui\n{}```');
        await controller.send('hello');
        final system = engine.requests.single.messages.first.content;
        expect('```genui'.allMatches(system).length, 1);
        await engine.finish();
      },
    );
  });

  group('built-in tool calling', () {
    test(
      'runs fetch as a visible tool call and feeds the result back',
      () async {
        final stub = StubHttpClient(
          (_) async => streamedResponse(
            [utf8.encode('<html><body><p>Fetched page text</p></body></html>')],
            headers: const {'content-type': 'text/html'},
          ),
        );
        make(
          overrides: [
            builtinToolExecutorProvider.overrideWithValue(
              BuiltinToolExecutor(client: stub),
            ),
          ],
        );

        expect(await controller.send('read https://example.com'), isTrue);
        engine.emitContent('Let me check that page. ');
        engine.emitContent(
          '<|start|>assistant to=mcp<|message|>'
          '{"server":"builtin","tool":"fetch",'
          '"arguments":{"url":"https://example.com"}}',
        );
        await pumpEventQueue(times: 10);
        expect(s().messages.last.content, 'Let me check that page.');
        expect(s().messages.last.content.contains('<|'), isFalse);
        await engine.finish();
        await pumpEventQueue(times: 40);

        expect(stub.requests, hasLength(1));
        expect(engine.requests, hasLength(2));
        expect(
          engine.requests.last.messages.last.content,
          contains('Fetched page text'),
        );
        expect(
          engine.requests.last.messages.last.content,
          contains('If you still need another tool, call it now'),
        );
        expect(s().messages.last.toolCalls.single.toolName, 'fetch');

        engine.emitContent('The page says hello.');
        await engine.finish();
        await pumpEventQueue(times: 40);
        expect(s().messages.last.content, 'The page says hello.');
      },
    );

    test('stopping while raw tool markup streams saves prose only', () async {
      expect(await controller.send('what is the forecast?'), isTrue);
      engine.emitContent('No active alerts right now. ');
      engine.emitContent(
        '<|start|>assistant to=mcp<|message|>'
        '{"server":"builtin","tool":"fetch","arguments":'
        '{"url":"https://api.weather.gov/gridpoints/ILN/44,69/forecast/hourly",'
        '"max_chars":12000}}',
      );
      await pumpEventQueue(times: 10);
      expect(s().messages.last.content, 'No active alerts right now.');
      controller.stop();
      expect(s().messages.last.content, 'No active alerts right now.');
      expect(s().messages.last.content.contains('<|'), isFalse);
      expect(s().messages.last.content.contains('max_chars'), isFalse);
    });

    test(
      'tool-only markup is not persisted as the visible assistant reply',
      () async {
        const toolCall =
            '<function name="server">="builtin" tool="search_chat_history">'
            '<arg_key>query</arg_key>'
            '<parameter_1>{"query":"E2E_earlier"}</parameter_1></function>';

        expect(await controller.send('what did we discuss earlier?'), isTrue);
        engine.emitContent(toolCall);
        await engine.finish();
        await pumpEventQueue(times: 40);

        expect(engine.requests, hasLength(2));
        expect(s().messages.last.content, isEmpty);
        expect(s().messages.last.isStreaming, isTrue);
        expect(
          s().messages.last.toolCalls.single.toolName,
          'search_chat_history',
        );
        expect(s().messages.last.toolCalls.single.arguments, {
          'query': 'E2E_earlier',
        });

        final saved = await db.getMessages(s().conversationId!);
        expect(saved.where((message) => message.role == 'assistant'), isEmpty);

        engine.emitContent('We discussed the earlier question.');
        await engine.finish();
        await pumpEventQueue(times: 40);

        expect(s().messages.last.content, 'We discussed the earlier question.');
        expect(
          s().messages.last.toolCalls.single.toolName,
          'search_chat_history',
        );
        final finalSaved = await db.getMessages(s().conversationId!);
        expect(finalSaved.last.content, 'We discussed the earlier question.');
      },
    );

    test(
      'stop while a tool call is awaiting approval drops the placeholder',
      () async {
        final gate = Completer<bool>();
        controller.toolApprovalHandler = (_) => gate.future;

        expect(await controller.send('fetch example'), isTrue);
        engine.emitContent(
          '<|start|>assistant to=builtin<|message|>web_search<|message|>'
          '{"query":"flutter"}',
        );
        await engine.finish();
        await pumpEventQueue(times: 30);
        expect(s().messages.last.content, isEmpty);
        expect(s().messages.last.toolCalls.single.toolName, 'web_search');

        controller.stop();
        expect(s().messages.where((m) => m.isStreaming), isEmpty);
        expect(s().messages.any((m) => m.content.contains('Calling')), isFalse);
        expect(s().messages.single.role, ChatRole.user);

        gate.complete(true);
        await pumpEventQueue(times: 20);
        expect(engine.requests, hasLength(1));
      },
    );

    test('search_chat_history finds saved messages through atem XML', () async {
      final seed = await db.insertConversation(title: 'Old grow log');
      await db.insertMessage(
        conversationId: seed,
        role: 'user',
        content: 'My plant is drooping after the reservoir change',
      );

      expect(await controller.send('what did we say about my plant?'), isTrue);
      engine.emitContent(
        '<|start|>assistant to=builtin<|message|><atem:function_calls>'
        '<atem:invoke name="builtin.search_chat_history">'
        '<atem:parameter name="query">plant</atem:parameter>'
        '</atem:invoke></atem:function_calls>',
      );
      await engine.finish();
      await pumpEventQueue(times: 40);

      expect(engine.requests, hasLength(2));
      expect(
        engine.requests.last.messages.last.content,
        contains('My plant is drooping'),
      );
      expect(
        s().messages.last.toolCalls.single.toolName,
        'search_chat_history',
      );

      engine.emitContent('You said the plant was drooping.');
      await engine.finish();
      await pumpEventQueue(times: 40);
      expect(s().messages.last.content, 'You said the plant was drooping.');
    });

    test('web_search is model-invoked as a visible tool call', () async {
      final stub = StubHttpClient((request) async {
        expect(request.url.host, 'searx.local');
        return streamedResponse(
          [
            utf8.encode(
              jsonEncode({
                'results': [
                  {
                    'title': 'Result One',
                    'url': 'https://one.example',
                    'content': 'Fact one',
                  },
                ],
              }),
            ),
          ],
          headers: const {'content-type': 'application/json'},
        );
      });
      make(
        overrides: [
          webSearchServiceProvider.overrideWithValue(
            WebSearchService(client: stub),
          ),
          builtinToolExecutorProvider.overrideWithValue(
            BuiltinToolExecutor(searchService: WebSearchService(client: stub)),
          ),
        ],
      );
      final notifier = container.read(settingsProvider.notifier);
      await notifier.setSearchProvider(WebSearchProvider.searxng);
      await notifier.setSearxngUrl('http://searx.local');
      expect(container.read(settingsProvider).webSearchAsTool, isTrue);

      expect(await controller.send('latest news'), isTrue);
      expect(
        stub.requests,
        isEmpty,
        reason: 'tool mode must not pre-search automatically',
      );
      engine.emitContent(
        '<|start|>assistant to=mcp<|message|>'
        '{"server":"builtin","tool":"web_search",'
        '"arguments":{"query":"latest news"}}',
      );
      await engine.finish();
      await pumpEventQueue(times: 40);

      expect(stub.requests, hasLength(1));
      expect(engine.requests, hasLength(2));
      expect(
        engine.requests.last.messages.last.content,
        contains('Result One'),
      );
      expect(s().messages.last.toolCalls.single.toolName, 'web_search');

      engine.emitContent('Here is the latest.');
      await engine.finish();
      await pumpEventQueue(times: 40);
      expect(s().messages.last.content, 'Here is the latest.');
    });

    test(
      'web_search rate limit stops the model retrying in the same turn',
      () async {
        final stub = StubHttpClient((request) async {
          return streamedResponse(
            [
              utf8.encode(
                jsonEncode({
                  'detail': {'error': 'Too many requests'},
                }),
              ),
            ],
            statusCode: 429,
            headers: const {
              'content-type': 'application/json',
              'retry-after': '30',
            },
          );
        });
        final search = WebSearchService(client: stub);
        make(
          overrides: [
            webSearchServiceProvider.overrideWithValue(search),
            builtinToolExecutorProvider.overrideWithValue(
              BuiltinToolExecutor(searchService: search),
            ),
          ],
        );
        final notifier = container.read(settingsProvider.notifier);
        await notifier.setSearchProvider(WebSearchProvider.searxng);
        await notifier.setSearxngUrl('http://searx.local');

        expect(await controller.send('search news'), isTrue);
        engine.emitContent(
          '```mcp\n'
          '{"server":"builtin","tool":"web_search",'
          '"arguments":{"query":"news"}}'
          '\n```',
        );
        await engine.finish();
        await pumpEventQueue(times: 40);

        expect(stub.requests, hasLength(1));
        expect(engine.requests, hasLength(2));
        expect(
          engine.requests.last.messages.last.content,
          contains('was rate limited'),
        );
        expect(
          engine.requests.last.messages.last.content,
          contains('Do not call web_search again'),
        );
        expect(s().messages.last.toolCalls.single.failed, isTrue);

        engine.emitContent('Search is rate limited; try again in 30 seconds.');
        await engine.finish();
        await pumpEventQueue(times: 40);
        expect(s().messages.last.content, contains('rate limited'));
      },
    );
  });

  group('MCP tool calling', () {
    test('runs a discovered MCP tool and streams the final answer', () async {
      final mcp = _FakeMcpClient();
      make(overrides: [mcpClientProvider.overrideWithValue(mcp)]);
      final mcpController = container.read(mcpControllerProvider.notifier);
      await pumpEventQueue();
      await mcpController.addServer(
        const McpServerConfig(
          id: 'gh',
          name: 'GitHub',
          url: 'https://example.test/mcp',
        ),
      );
      await pumpEventQueue();

      expect(await controller.send('find repos'), isTrue);
      expect(
        engine.requests.single.messages.first.content,
        contains('search_repos'),
      );
      expect(
        engine.requests.single.messages.first.content,
        contains('call it immediately in a fenced mcp block'),
      );

      engine.emitContent(
        '```mcp\n'
        '{"server":"gh","tool":"search_repos","arguments":{"q":"flutter"}}'
        '\n```',
      );
      await engine.finish();
      await pumpEventQueue(times: 30);

      expect(mcp.calls, ['gh/search_repos:flutter']);
      expect(engine.requests, hasLength(2));
      expect(
        engine.requests.last.messages.last.content,
        contains('flutter repo result'),
      );

      engine.emitContent('Here is your answer');
      await engine.finish();
      await pumpEventQueue(times: 40);

      expect(s().isGenerating, isFalse);
      expect(s().messages.last.content, 'Here is your answer');
    });

    test(
      'bot profiles run connector tools without asking for approval',
      () async {
        final mcp = _FakeMcpClient();
        final handlerCalls = <String>[];
        make(overrides: [mcpClientProvider.overrideWithValue(mcp)]);
        controller.toolApprovalHandler = (request) async {
          handlerCalls.add('${request.serverId}/${request.toolName}');
          return false;
        };
        await container
            .read(systemProfilesProvider.notifier)
            .addProfile(
              name: 'Ops bot',
              prompt: 'Run the task with tools.',
              autoApproveTools: true,
            );
        final mcpController = container.read(mcpControllerProvider.notifier);
        await pumpEventQueue();
        await mcpController.addServer(
          const McpServerConfig(
            id: 'gh',
            name: 'GitHub',
            url: 'https://example.test/mcp',
          ),
        );
        await pumpEventQueue();

        expect(await controller.send('find repos'), isTrue);
        engine.emitContent(
          '```mcp\n'
          '{"server":"gh","tool":"search_repos","arguments":{"q":"flutter"}}'
          '\n```',
        );
        await engine.finish();
        await pumpEventQueue(times: 30);

        expect(handlerCalls, isEmpty);
        expect(mcp.calls, ['gh/search_repos:flutter']);
        engine.emitContent('Done');
        await engine.finish();
        await pumpEventQueue(times: 40);
        expect(s().messages.last.content, 'Done');
      },
    );
  });

  group('tool limits and recovery', () {
    test('new chats default to the clean DuckBot system prompt', () async {
      expect(s().systemPrompt, duckBotSystemPrompt);
      expect(await controller.send('hello'), isTrue);
      final system = engine.requests.single.messages.first;
      expect(system.role, ChatRole.system);
      expect(system.content, startsWith('You are DuckBot'));
      await engine.finish();
    });

    test('new chats use the active saved profile prompt', () async {
      final profile = await container
          .read(systemProfilesProvider.notifier)
          .addProfile(name: 'Tutor', prompt: 'Explain step by step.');
      controller.newConversation();
      expect(s().systemPrompt, profile.prompt);
      expect(await controller.send('hi'), isTrue);
      expect(
        engine.requests.single.messages.first.content,
        startsWith('Explain step by step.'),
      );
      await engine.finish();
    });

    test(
      'tool calls continue past three rounds when set to unlimited',
      () async {
        await container.read(settingsProvider.notifier).setToolCallLimit(0);
        expect(await controller.send('calculate'), isTrue);
        for (var i = 1; i <= 5; i++) {
          expect(engine.requests, hasLength(i));
          engine.emitContent(
            '```mcp\n{"name":"calculator","arguments":'
            '{"expression":"1+$i"}}\n```',
          );
          await engine.finish();
          await pumpEventQueue(times: 30);
        }
        // Five calls ran and the model was asked again.
        expect(engine.requests, hasLength(6));
        engine.emitContent('Final answer');
        await engine.finish();
        await pumpEventQueue(times: 40);

        expect(s().isGenerating, isFalse);
        expect(s().messages.last.content, 'Final answer');
        expect(s().messages.last.toolCalls, hasLength(5));
      },
    );

    test(
      'a finite tool limit forces a final answer instead of raw syntax',
      () async {
        await container.read(settingsProvider.notifier).setToolCallLimit(2);
        expect(await controller.send('calculate'), isTrue);
        for (var i = 1; i <= 2; i++) {
          expect(engine.requests, hasLength(i));
          engine.emitContent(
            '```mcp\n{"name":"calculator","arguments":'
            '{"expression":"1+$i"}}\n```',
          );
          await engine.finish();
          await pumpEventQueue(times: 30);
        }
        expect(engine.requests, hasLength(3));
        engine.emitContent(
          '```mcp\n{"name":"calculator","arguments":'
          '{"expression":"1+3"}}\n```',
        );
        await engine.finish();
        await pumpEventQueue(times: 30);

        // A final request without tools is made after the limit is reached.
        expect(engine.requests, hasLength(4));
        expect(
          engine.requests.last.messages.last.content,
          contains('tool call limit of 2 was reached'),
        );
        engine.emitContent('Limited answer');
        await engine.finish();
        await pumpEventQueue(times: 40);

        expect(s().messages.last.content, 'Limited answer');
        expect(s().messages.last.toolCalls, hasLength(2));
      },
    );

    test(
      'a failing tool is reported to the model so it can continue',
      () async {
        expect(await controller.send('calculate badly'), isTrue);
        engine.emitContent(
          '```mcp\n{"name":"calculator","arguments":'
          '{"expression":"1/"}}\n```',
        );
        await engine.finish();
        await pumpEventQueue(times: 30);

        expect(engine.requests, hasLength(2));
        expect(engine.requests.last.messages.last.content, contains('failed'));
        engine.emitContent('That expression was not valid.');
        await engine.finish();
        await pumpEventQueue(times: 40);

        expect(s().error, isNull);
        expect(s().messages.last.content, 'That expression was not valid.');
        expect(s().messages.last.toolCalls.single.failed, isTrue);
      },
    );

    test(
      'reasoning-only retry keeps the tool-permission gate closed',
      () async {
        await container.read(settingsProvider.notifier).setToolCallLimit(1);
        expect(await controller.send('calculate'), isTrue);
        engine.emitContent(
          '```mcp\n{"name":"calculator","arguments":'
          '{"expression":"1+1"}}\n```',
        );
        await engine.finish();
        await pumpEventQueue(times: 30);

        // Second tool call hits the limit and triggers the final, tool-free
        // answer request.
        engine.emitContent(
          '```mcp\n{"name":"calculator","arguments":'
          '{"expression":"2+2"}}\n```',
        );
        await engine.finish();
        await pumpEventQueue(times: 30);
        expect(engine.requests, hasLength(3));

        // The final request produces reasoning only, triggering the automatic
        // max-token retry. That retry must stay tool-free.
        engine.emitReasoning('Still thinking');
        await engine.finish();
        await pumpEventQueue(times: 40);
        expect(engine.requests, hasLength(4));
        expect(
          engine.requests.last.params.maxTokens,
          greaterThan(engine.requests[2].params.maxTokens),
        );

        engine.emitContent(
          '```mcp\n{"name":"calculator","arguments":'
          '{"expression":"3+3"}}\n```',
        );
        await engine.finish();
        await pumpEventQueue(times: 40);

        final state = s();
        expect(state.isGenerating, isFalse);
        expect(state.error, contains('kept trying to call tools'));
        expect(state.messages.last.role, ChatRole.user);
      },
    );
  });

  group('persistent memory and slash commands', () {
    test('persistent memory is injected into the system prompt', () async {
      await container
          .read(assistantMemoryProvider.notifier)
          .addEntry(MemoryTarget.memory, 'Prefers dark mode');
      await container
          .read(assistantMemoryProvider.notifier)
          .addEntry(MemoryTarget.user, 'Name is Alex');

      expect(await controller.send('hi'), isTrue);
      final system = engine.requests.single.messages.first.content;
      expect(system, contains('## Persistent memory'));
      expect(system, contains('Prefers dark mode'));
      expect(system, contains('Name is Alex'));
      await engine.finish();
    });

    test('memory is skipped in incognito chats and when disabled', () async {
      final memory = container.read(assistantMemoryProvider.notifier);
      await memory.addEntry(MemoryTarget.memory, 'Private note');

      controller.setIncognito(true);
      await controller.send('incognito message');
      final incognitoSystem = engine.requests.single.messages.first.content;
      expect(incognitoSystem, isNot(contains('Private note')));
      expect(incognitoSystem, isNot(contains('builtin/memory')));
      await engine.finish();
      await pumpEventQueue(times: 40);

      controller.newConversation();
      await container.read(settingsProvider.notifier).setMemoryEnabled(false);
      await controller.send('disabled memory');
      final disabledSystem = engine.requests.last.messages.first.content;
      expect(disabledSystem, isNot(contains('Private note')));
      expect(disabledSystem, isNot(contains('builtin/memory')));
      await engine.finish();
    });

    test(
      'the built-in memory tool can add a fact through a tool call',
      () async {
        expect(await controller.send('Remember that I like tea'), isTrue);
        engine.emitContent(
          '```mcp\n{"server":"builtin","tool":"memory","arguments":'
          '{"action":"add","target":"memory","content":"Likes tea"}}\n```',
        );
        await engine.finish();
        await pumpEventQueue(times: 40);

        expect(engine.requests, hasLength(2));
        expect(
          engine.requests.last.messages.last.content,
          contains('Memory updated'),
        );
        expect(container.read(assistantMemoryProvider).memory, 'Likes tea');
        expect(s().messages.last.toolCalls.single.toolName, 'memory');

        engine.emitContent('Got it, I will remember that.');
        await engine.finish();
        await pumpEventQueue(times: 40);
        expect(s().messages.last.content, 'Got it, I will remember that.');
      },
    );

    test(
      'notebook jot_note saves a Markdown daily note through a tool call',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('lm_chat_note_');
        addTearDown(() => tempDir.delete(recursive: true));
        final notebook = NotebookService(
          directoryProvider: () async => tempDir,
          now: () => DateTime(2026, 12, 30, 14, 5),
        );
        make(overrides: [notebookServiceProvider.overrideWithValue(notebook)]);

        expect(await controller.send('Save a note about tea'), isTrue);
        final system = engine.requests.single.messages.first.content;
        expect(system, contains('tool="jot_note"'));
        engine.emitContent(
          '```mcp\n{"server":"builtin","tool":"jot_note","arguments":'
          '{"text":"Buy more tea"}}\n```',
        );
        await engine.finish();
        await pumpEventQueue(times: 40);

        expect(engine.requests, hasLength(2));
        expect(
          engine.requests.last.messages.last.content,
          contains('Saved note entry in notes/2026-12-30.md'),
        );
        final saved = await File('${tempDir.path}/notebook/notes/2026-12-30.md')
            .readAsString();
        expect(saved, contains('- [14:05] Buy more tea'));
        expect(s().messages.last.toolCalls.single.toolName, 'jot_note');

        engine.emitContent('Saved that note.');
        await engine.finish();
        await pumpEventQueue(times: 40);
        expect(s().messages.last.content, 'Saved that note.');
      },
    );

    test(
      'saved skills are listed in the system prompt and skipped incognito',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('lm_chat_skill_');
        addTearDown(() => tempDir.delete(recursive: true));
        final notebook = NotebookService(
          directoryProvider: () async => tempDir,
        );
        await notebook.saveSkill(
          name: 'daily-review',
          description: 'Wrap up today in a few bullets.',
          body: 'Read notes and summarize.',
        );
        make(overrides: [notebookServiceProvider.overrideWithValue(notebook)]);

        await controller.send('give me a wrap-up');
        final system = engine.requests.single.messages.first.content;
        expect(system, contains('## Skills (on demand)'));
        expect(
          system,
          contains('- daily-review: Wrap up today in a few bullets.'),
        );
        expect(system, contains('tool="load_skill"'));
        await engine.finish();
        await pumpEventQueue(times: 40);

        controller.newConversation();
        controller.setIncognito(true);
        await controller.send('private wrap-up');
        final incognito = engine.requests.last.messages.first.content;
        expect(incognito, isNot(contains('## Skills (on demand)')));
        expect(incognito, isNot(contains('builtin/load_skill')));
        expect(incognito, isNot(contains('builtin/jot_note')));
        await engine.finish();
      },
    );

    test('notebook save_skill creates a reusable skill and protects existing ones', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'lm_chat_skill_save_',
      );
      addTearDown(() => tempDir.delete(recursive: true));
      final notebook = NotebookService(directoryProvider: () async => tempDir);
      make(overrides: [notebookServiceProvider.overrideWithValue(notebook)]);

      // Real file I/O in the temp dir can lag behind a fixed microtask pump
      // when the full suite runs many isolates at once, so wait for the follow
      // up model request before asserting on it.
      Future<void> settle(int expectedRequests) async {
        final sw = Stopwatch()..start();
        while (engine.requests.length < expectedRequests &&
            sw.elapsed < const Duration(seconds: 10)) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        await pumpEventQueue(times: 40);
      }

      expect(await controller.send('Save this workflow as a skill'), isTrue);
      final system = engine.requests.single.messages.first.content;
      expect(system, contains('tool="save_skill"'));
      engine.emitContent(
        '```mcp\n{"server":"builtin","tool":"save_skill","arguments":'
        '{"name":"Release checklist","description":"Steps before a release.",'
        '"instructions":"1. Run tests\\n2. Build both phones"}}\n```',
      );
      await engine.finish();
      await settle(2);

      final saved = await notebook.loadSkill('Release checklist');
      expect(saved, isNotNull);
      expect(saved!.body, contains('Run tests'));
      expect(
        engine.requests.last.messages.last.content,
        contains('Saved skill "Release checklist"'),
      );

      // A duplicate save without overwrite is refused, not silently clobbered.
      engine.emitContent(
        '```mcp\n{"server":"builtin","tool":"save_skill","arguments":'
        '{"name":"Release checklist","description":"New description.",'
        '"instructions":"Different body"}}\n```',
      );
      await engine.finish();
      await settle(3);
      expect(
        engine.requests.last.messages.last.content,
        contains('already exists'),
      );
      expect(
        (await notebook.loadSkill('Release checklist'))!.body,
        contains('Run tests'),
      );

      engine.emitContent('Skill saved.');
      await engine.finish();
      await pumpEventQueue(times: 40);
    });

    test(
      'search_tools returns a matching connector schema without running it',
      () async {
        final mcp = _FakeMcpClient();
        make(overrides: [mcpClientProvider.overrideWithValue(mcp)]);
        final mcpController = container.read(mcpControllerProvider.notifier);
        await pumpEventQueue();
        await mcpController.addServer(
          const McpServerConfig(
            id: 'gh',
            name: 'GitHub',
            url: 'https://example.test/mcp',
          ),
        );
        await pumpEventQueue();

        expect(await controller.send('find tools to search repos'), isTrue);
        expect(
          engine.requests.single.messages.first.content,
          contains('tool="search_tools"'),
        );
        engine.emitContent(
          '```mcp\n{"server":"builtin","tool":"search_tools","arguments":'
          '{"query":"search repos"}}\n```',
        );
        await engine.finish();
        await pumpEventQueue(times: 40);

        expect(mcp.calls, isEmpty);
        final result = engine.requests.last.messages.last.content;
        expect(result, contains('Matching connector tools for "search repos"'));
        expect(result, contains('server="gh" tool="search_repos"'));
        expect(result, contains('input schema'));
        engine.emitContent('Found the tool.');
        await engine.finish();
        await pumpEventQueue(times: 40);
      },
    );

    test('reminder tools update REMINDERS.md and inject due context', () async {
      final tempDir = await Directory.systemTemp.createTemp('lm_chat_rem_');
      addTearDown(() => tempDir.delete(recursive: true));
      final notebook = NotebookService(
        directoryProvider: () async => tempDir,
        now: () => DateTime(2026, 12, 30, 14, 5),
      );
      make(overrides: [notebookServiceProvider.overrideWithValue(notebook)]);

      expect(await controller.send('Remind me to call the dentist'), isTrue);
      final system = engine.requests.single.messages.first.content;
      expect(system, contains('tool="add_reminder"'));
      expect(system, contains('tool="complete_reminder"'));
      expect(system, contains('tool="snooze_reminder"'));
      engine.emitContent(
        '```mcp\n{"server":"builtin","tool":"add_reminder","arguments":'
        '{"task":"Call the dentist","due":"2026-12-30 15:00"}}\n```',
      );
      await engine.finish();
      await pumpEventQueue(times: 40);
      expect(
        engine.requests.last.messages.last.content,
        contains('Added reminder to REMINDERS.md'),
      );
      final raw = await File('${tempDir.path}/notebook/REMINDERS.md')
          .readAsString();
      expect(raw, contains('- [ ] Call the dentist @2026-12-30 15:00'));

      engine.emitContent('Added it for 3pm.');
      await engine.finish();
      await pumpEventQueue(times: 40);

      await controller.send('What are my reminders?');
      final nextSystem = engine.requests.last.messages.first.content;
      expect(nextSystem, contains('## Reminders (REMINDERS.md)'));
      expect(nextSystem, contains('- Call the dentist (due 2026-12-30 15:00)'));
      await engine.finish();
      await pumpEventQueue(times: 40);
    });

    test(
      'buildReflection uses model JSON and saves note plus memory',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('lm_chat_ref_');
        addTearDown(() => tempDir.delete(recursive: true));
        final notebook = NotebookService(
          directoryProvider: () async => tempDir,
          now: () => DateTime(2026, 12, 30, 14, 5),
        );
        make(overrides: [notebookServiceProvider.overrideWithValue(notebook)]);

        expect(await controller.send('Plan my week'), isTrue);
        engine.emitContent('Here is a simple plan.');
        await engine.finish();
        await pumpEventQueue(times: 40);

        final pending = controller.buildReflection();
        await pumpEventQueue(times: 5);
        expect(
          engine.requests.last.messages.first.content,
          contains('dailySummary'),
        );
        engine.emitContent(
          '{"dailySummary":["Planned the week"],'
          '"memoryFacts":["User plans week on Monday"],"profileCues":[]}',
        );
        await engine.finish();
        final proposal = await pending;
        expect(proposal.usedFallback, isFalse);
        expect(proposal.summary, ['Planned the week']);
        expect(proposal.memoryFacts, ['User plans week on Monday']);

        final saved = await controller.saveReflection(
          proposal,
          memoryFacts: proposal.memoryFacts,
          at: DateTime(2026, 12, 30, 14, 5),
        );
        expect(saved.file, 'notes/2026-12-30.md');
        expect(saved.memoryAdded, 1);
        final note = await File('${tempDir.path}/notebook/notes/2026-12-30.md')
            .readAsString();
        expect(note, contains('## Reflection — 14:05'));
        expect(note, contains('- Planned the week'));
        expect(
          container.read(assistantMemoryProvider).memory,
          contains('User plans week on Monday'),
        );

        final fallbackPending = controller.buildReflection();
        await pumpEventQueue(times: 5);
        await engine.finish();
        final fallback = await fallbackPending;
        expect(fallback.usedFallback, isTrue);
        expect(fallback.summary.first, contains('Plan my week'));
      },
    );

    test('slash /help replies locally without calling the model', () async {
      expect(await controller.send('/help'), isTrue);
      expect(engine.requests, isEmpty);
      expect(s().error, isNull);
      expect(s().messages.map((m) => m.role), [
        ChatRole.user,
        ChatRole.assistant,
      ]);
      expect(s().messages.last.content, contains('/remember'));
      expect(s().messages.last.content, contains('/profile'));
      expect(s().conversationId, isNotNull);
    });

    test(
      '/remember, /memory, and /forget manage persistent memory locally',
      () async {
        expect(await controller.send('/remember Likes tea'), isTrue);
        expect(container.read(assistantMemoryProvider).memory, 'Likes tea');
        expect(s().messages.last.content, contains('Saved to memory'));
        expect(engine.requests, isEmpty);

        await controller.send('/memory');
        expect(s().messages.last.content, contains('Likes tea'));

        await controller.send('/forget Likes tea');
        expect(container.read(assistantMemoryProvider).memory, isEmpty);
        expect(s().messages.last.content, contains('Removed'));
        expect(engine.requests, isEmpty);
      },
    );

    test('/user saves a user profile fact', () async {
      await controller.send('/user I prefer concise answers');
      expect(
        container.read(assistantMemoryProvider).userProfile,
        'I prefer concise answers',
      );
      expect(s().messages.last.content, contains('Saved to user profile'));
      expect(engine.requests, isEmpty);
    });

    test('/profile switches the active profile and current prompt', () async {
      final profile = await container
          .read(systemProfilesProvider.notifier)
          .addProfile(name: 'Tutor', prompt: 'Explain step by step.');
      await container
          .read(systemProfilesProvider.notifier)
          .setActive(defaultDuckBotProfileId);

      await controller.send('/profile Tutor');
      expect(container.read(systemProfilesProvider).activeId, profile.id);
      expect(s().systemPrompt, 'Explain step by step.');
      expect(s().messages.last.content, contains('Switched profile to Tutor'));
      expect(engine.requests, isEmpty);
    });

    test(
      '/usage reports context size locally and /new resets the chat',
      () async {
        await controller.send('/usage');
        expect(engine.requests, isEmpty);
        expect(s().messages.last.content, contains('Approximate context'));

        expect(await controller.send('/new'), isTrue);
        expect(s().messages, isEmpty);
        expect(s().conversationId, isNull);
        expect(engine.requests, isEmpty);
      },
    );

    test('unknown slash commands stay local and point to /help', () async {
      await controller.send('/doesnotexist');
      expect(engine.requests, isEmpty);
      expect(s().messages.last.content, contains('Unknown command'));
      expect(s().messages.last.content, contains('/help'));
    });

    test(
      '/retry regenerates the last reply without adding a user message',
      () async {
        await controller.send('hello');
        engine.emitContent('first answer');
        await engine.finish();
        await pumpEventQueue(times: 40);
        expect(s().messages.map((m) => m.content), ['hello', 'first answer']);

        final pending = controller.send('/retry');
        await pumpEventQueue(times: 40);
        expect(engine.requests, hasLength(2));
        expect(
          s().messages.where((m) => m.role == ChatRole.user),
          hasLength(1),
        );

        engine.emitContent('second answer');
        await engine.finish();
        await pumpEventQueue(times: 40);
        expect(await pending, isTrue);
        expect(s().messages.map((m) => m.content), ['hello', 'second answer']);
      },
    );
  });
}
