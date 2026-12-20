import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

part 'chat_db.g.dart';

/// A chat thread. The system prompt is stored per conversation so different
/// chats can run with different instructions.
class Conversations extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get title => text().withLength(min: 1, max: 200)();
  TextColumn get systemPrompt => text().nullable()();

  /// Server model id this conversation was last used with (informational —
  /// the active model can be switched at any time).
  TextColumn get modelId => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
}

/// A single message inside a [Conversations] row.
class Messages extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get conversationId =>
      integer().references(Conversations, #id, onDelete: KeyAction.cascade)();
  TextColumn get role => text()(); // 'system' | 'user' | 'assistant'
  TextColumn get content => text()();
  DateTimeColumn get createdAt => dateTime()();
}

/// On-device SQLite store for chat history. Everything stays on the phone;
/// nothing is synced anywhere. Run `dart run build_runner build` after
/// changing the tables to regenerate `chat_db.g.dart`.
@DriftDatabase(tables: [Conversations, Messages])
class ChatDb extends _$ChatDb {
  ChatDb() : super(_openConnection());

  /// For tests.
  ChatDb.forTesting(super.executor);

  @override
  int get schemaVersion => 1;

  // --- Conversations -------------------------------------------------------

  /// All conversations, most recently updated first (chat list UI).
  Stream<List<Conversation>> watchConversations() {
    return (select(conversations)
          ..orderBy([(t) => OrderingTerm.desc(t.updatedAt)]))
        .watch();
  }

  Future<int> insertConversation({
    required String title,
    String? systemPrompt,
    String? modelId,
  }) {
    final now = DateTime.now();
    return into(conversations).insert(
      ConversationsCompanion.insert(
        title: title,
        systemPrompt: Value(systemPrompt),
        modelId: Value(modelId),
        createdAt: now,
        updatedAt: now,
      ),
    );
  }

  Future<void> touchConversation(int id, {String? modelId}) {
    return (update(conversations)..where((t) => t.id.equals(id))).write(
      ConversationsCompanion(
        updatedAt: Value(DateTime.now()),
        modelId: modelId == null ? const Value.absent() : Value(modelId),
      ),
    );
  }

  Future<void> deleteConversation(int id) {
    return (delete(conversations)..where((t) => t.id.equals(id))).go();
  }

  // --- Messages ------------------------------------------------------------

  Stream<List<Message>> watchMessages(int conversationId) {
    return (select(messages)
          ..where((m) => m.conversationId.equals(conversationId))
          ..orderBy([(t) => OrderingTerm.asc(t.createdAt)]))
        .watch();
  }

  Future<List<Message>> getMessages(int conversationId) {
    return (select(messages)
          ..where((m) => m.conversationId.equals(conversationId))
          ..orderBy([(t) => OrderingTerm.asc(t.createdAt)]))
        .get();
  }

  Future<int> insertMessage({
    required int conversationId,
    required String role,
    required String content,
  }) {
    return into(messages).insert(
      MessagesCompanion.insert(
        conversationId: conversationId,
        role: role,
        content: content,
        createdAt: DateTime.now(),
      ),
    );
  }

  /// Full-text-ish search across all message bodies (chat history search).
  /// Uses LIKE for the scaffold; swap for an FTS5 virtual table if history
  /// grows large.
  Future<List<Message>> searchMessages(String query) {
    final pattern = '%${query.trim()}%';
    return (select(messages)
          ..where((m) => m.content.like(pattern))
          ..orderBy([(t) => OrderingTerm.desc(t.createdAt)]))
        .get();
  }
}

LazyDatabase _openConnection() {
  return LazyDatabase(() async {
    final dir = await getApplicationDocumentsDirectory();
    final file = File(p.join(dir.path, 'lm_mini_chat.sqlite'));
    return NativeDatabase.createInBackground(file);
  });
}
