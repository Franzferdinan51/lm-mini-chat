import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lm_mini_chat/data/chat_db.dart';

import '../helpers.dart';

void main() {
  late ChatDb db;

  setUp(() {
    db = memoryDb();
  });

  tearDown(() async {
    await db.close();
  });

  group('Conversations', () {
    test('insert + get round-trips all fields', () async {
      final id = await db.insertConversation(
        title: 'First chat',
        systemPrompt: 'be concise',
        modelId: 'model-a',
      );
      final c = await db.getConversation(id);
      expect(c, isNotNull);
      expect(c!.title, 'First chat');
      expect(c.systemPrompt, 'be concise');
      expect(c.modelId, 'model-a');
      expect(await db.getConversation(999), isNull);
    });

    test(
        'watchConversations orders most recently updated first, id breaks ties',
        () async {
      final a = await db.insertConversation(title: 'a');
      final b = await db.insertConversation(title: 'b');
      // Same-second timestamps tie → higher id first.
      final tie = await db.watchConversations().first;
      expect(tie.map((c) => c.id).take(2).toList(), [b, a]);

      // Once `a` is touched in a later second it moves to the top.
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      await db.touchConversation(a, modelId: 'm');
      final list = await db.watchConversations().first;
      expect(list.map((c) => c.id).take(2).toList(), [a, b]);
      expect(list.first.modelId, 'm');
    });

    test('touchConversation advances updatedAt and optionally modelId',
        () async {
      final id = await db.insertConversation(title: 't', modelId: 'old');
      final before = (await db.getConversation(id))!.updatedAt;
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      await db.touchConversation(id);
      final afterNoModel = (await db.getConversation(id))!;
      expect(afterNoModel.updatedAt.isAfter(before), isTrue);
      expect(afterNoModel.modelId, 'old');

      await db.touchConversation(id, modelId: 'new');
      expect((await db.getConversation(id))!.modelId, 'new');
    });

    test('setConversationSystemPrompt stores and clears', () async {
      final id = await db.insertConversation(title: 't');
      await db.setConversationSystemPrompt(id, 'You are helpful.');
      expect((await db.getConversation(id))!.systemPrompt, 'You are helpful.');
      await db.setConversationSystemPrompt(id, null);
      expect((await db.getConversation(id))!.systemPrompt, isNull);
    });

    test('deleting a conversation cascades to its messages', () async {
      final keep = await db.insertConversation(title: 'keep');
      final drop = await db.insertConversation(title: 'drop');
      await db.insertMessage(
          conversationId: keep, role: 'user', content: 'kept');
      await db.insertMessage(
          conversationId: drop, role: 'user', content: 'gone');

      await db.deleteConversation(drop);

      expect(await db.getConversation(drop), isNull);
      expect(await db.getMessages(drop), isEmpty);
      expect((await db.getMessages(keep)).single.content, 'kept');
    });
  });

  group('Messages', () {
    test('insert + get keep chronological order with id tiebreak', () async {
      final id = await db.insertConversation(title: 't');
      await db.insertMessage(conversationId: id, role: 'user', content: 'one');
      await db.insertMessage(
          conversationId: id, role: 'assistant', content: 'two');
      await db.insertMessage(
        conversationId: id,
        role: 'assistant',
        content: 'three',
        reasoning: 'thinking',
      );

      final messages = await db.getMessages(id);
      expect(messages.map((m) => m.content), ['one', 'two', 'three']);
      expect(messages.map((m) => m.role), ['user', 'assistant', 'assistant']);
      expect(messages.last.reasoning, 'thinking');
      expect(messages.first.reasoning, isNull);
    });

    test('messages are scoped to their conversation', () async {
      final a = await db.insertConversation(title: 'a');
      final b = await db.insertConversation(title: 'b');
      await db.insertMessage(conversationId: a, role: 'user', content: 'A');
      await db.insertMessage(conversationId: b, role: 'user', content: 'B');

      expect((await db.getMessages(a)).single.content, 'A');
      expect((await db.getMessages(b)).single.content, 'B');
    });

    test('watchMessages emits when a message is added', () async {
      final id = await db.insertConversation(title: 't');
      final first = await db.watchMessages(id).first;
      expect(first, isEmpty);
      await db.insertMessage(conversationId: id, role: 'user', content: 'hi');
      final next = await db.watchMessages(id).first;
      expect(next, hasLength(1));
    });

    test('deleteLastAssistantMessage removes only the latest reply', () async {
      final id = await db.insertConversation(title: 'regen');
      await db.insertMessage(conversationId: id, role: 'user', content: 'q1');
      await db.insertMessage(
          conversationId: id, role: 'assistant', content: 'a1');
      await db.insertMessage(conversationId: id, role: 'user', content: 'q2');
      await db.insertMessage(
          conversationId: id, role: 'assistant', content: 'a2');

      await db.deleteLastAssistantMessage(id);
      expect(
          (await db.getMessages(id)).map((m) => m.content), ['q1', 'a1', 'q2']);

      await db.deleteLastAssistantMessage(id);
      expect((await db.getMessages(id)).map((m) => m.content), ['q1', 'q2']);
      // No assistant rows left: a further call is a no-op.
      await db.deleteLastAssistantMessage(id);
      expect((await db.getMessages(id)).map((m) => m.content), ['q1', 'q2']);
    });
  });

  group('searchMessages', () {
    late int conv;

    setUp(() async {
      conv = await db.insertConversation(title: 'search');
      await db.insertMessage(
        conversationId: conv,
        role: 'user',
        content: 'Hello Flutter World',
      );
      await db.insertMessage(
        conversationId: conv,
        role: 'assistant',
        content: '100% done with 50_50 split and C:\\path',
      );
      await db.insertMessage(
        conversationId: conv,
        role: 'user',
        content: 'another hello',
      );
    });

    test('matches case-insensitively', () async {
      final results = await db.searchMessages('flutter');
      expect(results, hasLength(1));
      expect(results.single.content, 'Hello Flutter World');
    });

    test('empty / whitespace query matches nothing', () async {
      expect(await db.searchMessages(''), isEmpty);
      expect(await db.searchMessages('   '), isEmpty);
    });

    test('escapes LIKE wildcards so they match literally', () async {
      final percent = await db.searchMessages('%');
      expect(percent, hasLength(1));
      expect(percent.single.content, contains('100%'));

      final underscore = await db.searchMessages('_');
      expect(underscore, hasLength(1));
      expect(underscore.single.content, contains('50_50'));

      final literal = await db.searchMessages('C:\\path');
      expect(literal, hasLength(1));
    });

    test('respects the limit and returns newest first', () async {
      final limited = await db.searchMessages('hello', limit: 1);
      expect(limited, hasLength(1));
      expect(limited.single.content, 'another hello');
    });
  });

  group('schema migration', () {
    test('v1 database is upgraded to v2 with the reasoning column', () async {
      final dir = await Directory.systemTemp.createTemp('lm_mini_chat_test_');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/v1.sqlite');

      final executor = NativeDatabase(
        file,
        setup: (raw) {
          raw.execute('''
            CREATE TABLE conversations (
              id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
              title TEXT NOT NULL,
              system_prompt TEXT NULL,
              model_id TEXT NULL,
              created_at INTEGER NOT NULL,
              updated_at INTEGER NOT NULL
            );
          ''');
          raw.execute('''
            CREATE TABLE messages (
              id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
              conversation_id INTEGER NOT NULL
                REFERENCES conversations (id) ON DELETE CASCADE,
              role TEXT NOT NULL,
              content TEXT NOT NULL,
              created_at INTEGER NOT NULL
            );
          ''');
          raw.execute('PRAGMA user_version = 1');
        },
      );
      final migrated = ChatDb.forTesting(executor);
      addTearDown(migrated.close);

      // Opening the db runs the v1 → v2 migration.
      final conv = await migrated.insertConversation(title: 'old chat');
      await migrated.insertMessage(
        conversationId: conv,
        role: 'assistant',
        content: 'reply',
        reasoning: 'old reasoning',
      );
      final rows = await migrated.getMessages(conv);
      expect(rows.single.reasoning, 'old reasoning');
      expect(rows.single.attachments, isNull);

      // The v3 attachments column also works after migration.
      await migrated.insertMessage(
        conversationId: conv,
        role: 'user',
        content: 'with image',
        attachments:
            '[{"path":"/tmp/a.png","kind":"image","mime":"image/png"}]',
      );
      final updated = await migrated.getMessages(conv);
      expect(updated.last.attachments, contains('/tmp/a.png'));
    });
  });

  group('conversation rename', () {
    test('updateConversationTitle updates only the target title', () async {
      final a = await db.insertConversation(title: 'First');
      final b = await db.insertConversation(title: 'Second');
      await db.updateConversationTitle(a, 'Renamed');
      expect((await db.getConversation(a))?.title, 'Renamed');
      expect((await db.getConversation(b))?.title, 'Second');
    });
  });

  group('message editing helpers', () {
    test('updateMessageContent changes only the target row', () async {
      final id = await db.insertConversation(title: 'edit');
      final first = await db.insertMessage(
        conversationId: id,
        role: 'user',
        content: 'original',
      );
      await db.insertMessage(
        conversationId: id,
        role: 'assistant',
        content: 'answer',
      );
      await db.updateMessageContent(first, 'edited');
      expect((await db.getMessages(id)).map((m) => m.content),
          ['edited', 'answer']);
    });

    test('deleteMessagesAfter removes newer rows in the same conversation',
        () async {
      final id = await db.insertConversation(title: 'truncate');
      final other = await db.insertConversation(title: 'other');
      final first = await db.insertMessage(
        conversationId: id,
        role: 'user',
        content: 'q1',
      );
      await db.insertMessage(
        conversationId: id,
        role: 'assistant',
        content: 'a1',
      );
      await db.insertMessage(
        conversationId: id,
        role: 'user',
        content: 'q2',
      );
      await db.insertMessage(
        conversationId: other,
        role: 'user',
        content: 'unrelated',
      );

      await db.deleteMessagesAfter(id, first);
      expect((await db.getMessages(id)).map((m) => m.content), ['q1']);
      expect(
          (await db.getMessages(other)).map((m) => m.content), ['unrelated']);
    });
  });

  group('Chat organization', () {
    test('pinned, folder and tags persist and pinned sorts first', () async {
      final a = await db.insertConversation(title: 'a');
      final b = await db.insertConversation(title: 'b');
      await db.setConversationPinned(a, true);
      await db.setConversationFolder(a, 'Work');
      await db.setConversationTags(a, ['x', 'y', 'x', ' ']);

      final row = (await db.getConversation(a))!;
      expect(row.pinned, isTrue);
      expect(row.folder, 'Work');
      expect(row.tags, 'x,y');
      expect((await db.watchConversations().first).first.id, a);

      await db.setConversationFolder(a, '  ');
      await db.setConversationTags(a, [' ', '']);
      await db.setConversationPinned(a, false);
      final cleared = (await db.getConversation(a))!;
      expect(cleared.pinned, isFalse);
      expect(cleared.folder, isNull);
      expect(cleared.tags, isNull);
      expect((await db.watchConversations().first).first.id, b);
    });
  });

  group('Timeline helpers', () {
    test('newest-first index order ignores pinned chats and old history',
        () async {
      final old = await db.insertConversation(
        title: 'Old',
        createdAt: DateTime(2026, 1, 1),
        updatedAt: DateTime(2026, 1, 1),
      );
      final middle = await db.insertConversation(
        title: 'Middle',
        createdAt: DateTime(2026, 2, 1),
        updatedAt: DateTime(2026, 2, 1),
      );
      final recent = await db.insertConversation(
        title: 'Recent',
        createdAt: DateTime(2026, 3, 1),
        updatedAt: DateTime(2026, 3, 1),
      );
      await db.setConversationPinned(old, true);

      final newestFirst = await db.getAllConversationsNewestFirst();
      expect(newestFirst.map((c) => c.id), [recent, middle, old]);
      final exportOrder = await db.getAllConversations();
      expect(exportOrder.map((c) => c.id), [old, middle, recent]);
    });
  });
}
