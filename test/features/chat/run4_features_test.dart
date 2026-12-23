import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lm_mini_chat/data/chat_db.dart';
import 'package:lm_mini_chat/features/chat/chat_controller.dart';
import 'package:lm_mini_chat/services/chat_backup.dart';
import 'package:lm_mini_chat/services/inference_engine.dart';
import 'package:lm_mini_chat/services/model_service.dart';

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

  group('F8 per-conversation sampling overrides', () {
    test('override set before first send is persisted and used', () async {
      controller.setParamsOverride(
        const GenerationParams(temperature: 0.2, maxTokens: 512),
      );
      expect(s().paramsOverride?.temperature, 0.2);

      expect(await controller.send('Hello'), isTrue);
      // The engine saw the override, not the global defaults.
      expect(engine.requests.single.params.temperature, 0.2);
      expect(engine.requests.single.params.maxTokens, 512);
      engine.emitContent('hi');
      await engine.finish();
      await pumpEventQueue();

      final row = await db.getConversation(s().conversationId!);
      expect(row?.paramsOverride, isNotNull);
      final decoded = GenerationParams.fromJson(
          (jsonDecode(row!.paramsOverride!) as Map).cast<String, dynamic>());
      expect(decoded.temperature, 0.2);
      expect(decoded.maxTokens, 512);
    });

    test('override survives reload and clearing restores globals', () async {
      expect(await controller.send('Hello'), isTrue);
      engine.emitContent('hi');
      await engine.finish();
      await pumpEventQueue();
      final cid = s().conversationId!;

      controller.setParamsOverride(
        const GenerationParams(topP: 0.5),
      );
      await pumpEventQueue();
      await controller.loadConversation(cid);
      expect(s().paramsOverride?.topP, 0.5);

      controller.setParamsOverride(null);
      expect(s().paramsOverride, isNull);
      await pumpEventQueue();
      final row = await db.getConversation(cid);
      expect(row?.paramsOverride, isNull);
    });

    test('GenerationParams round-trips JSON and compares by value', () {
      const p = GenerationParams(
          temperature: 1.1, topK: 7, topP: 0.3, maxTokens: 999);
      expect(GenerationParams.fromJson(p.toJson()), p);
      expect(p == const GenerationParams(), isFalse);
    });
  });

  group('F9 single-message delete', () {
    test('deleting one message removes only it, in state and DB', () async {
      expect(await controller.send('First question'), isTrue);
      engine.emitContent('first answer');
      await engine.finish();
      await pumpEventQueue();
      expect(s().messages.length, 2);

      final userMessage = s().messages.first;
      await controller.deleteMessage(userMessage);
      expect(s().messages.length, 1);
      expect(s().messages.single.role, ChatRole.assistant);

      final rows = await db.getMessages(s().conversationId!);
      expect(rows.length, 1);
      expect(rows.single.role, 'assistant');
    });

    test('delete is refused while generating', () async {
      expect(await controller.send('Question'), isTrue);
      final userMessage = s().messages.first;
      await controller.deleteMessage(userMessage);
      expect(s().messages.length, 2); // user + streaming placeholder
      engine.emitContent('answer');
      await engine.finish();
      await pumpEventQueue();
    });
  });

  group('F10 whole-history backup', () {
    test('export then import restores chats as new conversations', () async {
      final created = DateTime(2026, 1, 2, 3, 4, 5);
      final updated = DateTime(2026, 1, 2, 3, 5, 6);
      final asked = DateTime(2026, 1, 2, 3, 4, 10);
      final answered = DateTime(2026, 1, 2, 3, 4, 40);
      final cid = await db.insertConversation(
        title: 'Grow log',
        systemPrompt: 'be brief',
        paramsOverride: jsonEncode(
          const GenerationParams(temperature: 0.4).toJson(),
        ),
        createdAt: created,
        updatedAt: updated,
      );
      await db.insertMessage(
          conversationId: cid,
          role: 'user',
          content: 'how are the plants',
          createdAt: asked);
      await db.insertMessage(
        conversationId: cid,
        role: 'assistant',
        content: 'perky',
        promptTokens: 9,
        completionTokens: 3,
        elapsedMs: 1200,
        createdAt: answered,
      );

      final backup = await buildChatBackup(db);
      expect(backup.conversations.length, 1);
      expect(backup.messageCount, 2);

      final encoded = backup.encode();
      final parsed = ChatBackup.parse(encoded);
      expect(parsed.conversations.single.title, 'Grow log');
      expect(parsed.conversations.single.paramsOverride, isNotNull);

      final other = memoryDb();
      addTearDown(() => other.close());
      final imported = await importChatBackup(other, parsed);
      expect(imported, 1);
      final restored = await other.getAllConversations();
      expect(restored.length, 1);
      expect(restored.single.title, 'Grow log');
      expect(restored.single.systemPrompt, 'be brief');
      expect(restored.single.createdAt, created);
      expect(restored.single.updatedAt, updated);
      final messages = await other.getMessages(restored.single.id);
      expect(messages.map((m) => m.content), ['how are the plants', 'perky']);
      expect(messages.first.createdAt, asked);
      expect(messages.last.createdAt, answered);
      expect(messages.last.promptTokens, 9);
    });

    test('parse rejects foreign or wrong-version documents', () {
      expect(() => ChatBackup.parse('not json'),
          throwsA(isA<FormatException>()));
      expect(() => ChatBackup.parse('{"format":"other","version":1}'),
          throwsA(isA<FormatException>()));
      expect(
        () => ChatBackup.parse(
            '{"format":"lm-mini-chat-backup","version":99,"conversations":[]}'),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('F11 remote downloads (service layer)', () {
    test('startDownload posts the model + quant and returns the job id',
        () async {
      late http.Request captured;
      final service = ModelService(
        client: MockClient((request) async {
          captured = request;
          return http.Response(jsonEncode({'job_id': 'job-7'}), 200);
        }),
      );
      final jobId = await service.startDownload(
        baseUrl: 'http://host:1234/v1',
        model: 'owner/repo-GGUF',
        quantization: 'Q4_K_M',
      );
      expect(jobId, 'job-7');
      expect(captured.url.path, '/api/v1/models/download');
      final body = jsonDecode(captured.body) as Map<String, dynamic>;
      expect(body['model'], 'owner/repo-GGUF');
      expect(body['quantization'], 'Q4_K_M');
    });

    test('startDownload returns null when the server refuses', () async {
      final service = ModelService(
        client: MockClient((_) async => http.Response('nope', 404)),
      );
      expect(
        await service.startDownload(
            baseUrl: 'http://host:1234/v1', model: 'x'),
        isNull,
      );
    });

    test('status parsing tolerates percent, bytes and nested job objects',
        () async {
      final status = DownloadStatus.fromJson(const {
        'job_id': 'j1',
        'status': 'Downloading',
        'progress': 25,
        'downloaded_bytes': 250,
        'total_bytes': 1000,
        'speed': 50,
        'eta_seconds': 15,
      });
      expect(status.fraction, 0.25);
      expect(status.isComplete, isFalse);
      expect(status.describe(), contains('250 B of 1000 B'));

      final service = ModelService(
        client: MockClient((request) async {
          expect(request.url.path, '/api/v1/models/download/status/j1');
          return http.Response(
            jsonEncode({
              'job': {'status': 'completed', 'progress': 1.0},
            }),
            200,
          );
        }),
      );
      final polled = await service.fetchDownloadStatus(
        baseUrl: 'http://host:1234/v1',
        jobId: 'j1',
      );
      expect(polled?.isComplete, isTrue);
      expect(polled?.jobId, 'j1');
    });
  });
}
