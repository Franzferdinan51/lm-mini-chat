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

  /// Chain-of-thought streamed alongside an assistant reply (reasoning
  /// models only). Null for user/system messages and non-reasoning models.
  /// Added in schema v2.
  TextColumn get reasoning => text().nullable()();

  /// JSON array of local attachment descriptors (images/videos) added in
  /// schema v3. Null/empty for plain text messages.
  TextColumn get attachments => text().nullable()();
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
  int get schemaVersion => 3;

  @override
  MigrationStrategy get migration => MigrationStrategy(
        onCreate: (m) async {
          await m.createAll();
        },
        onUpgrade: (m, from, to) async {
          if (from < 2) {
            // v2: assistant messages gain a nullable reasoning column.
            await m.addColumn(messages, messages.reasoning);
          }
          if (from < 3) {
            // v3: messages gain a nullable attachments JSON column.
            await m.addColumn(messages, messages.attachments);
          }
        },
        beforeOpen: (details) async {
          // SQLite does not enforce foreign keys unless asked, per
          // connection — without this, the ON DELETE CASCADE on
          // Messages.conversationId silently never fires.
          await customStatement('PRAGMA foreign_keys = ON');
          // Remove any messages orphaned by deletes that happened before
          // FK enforcement was enabled.
          await customStatement(
            'DELETE FROM messages WHERE conversation_id NOT IN '
            '(SELECT id FROM conversations)',
          );
        },
      );

  // --- Conversations -------------------------------------------------------

  /// All conversations, most recently updated first (chat list UI).
  /// id breaks ties: timestamps have second resolution, so rows written in
  /// the same second would otherwise order nondeterministically.
  Stream<List<Conversation>> watchConversations() {
    return (select(conversations)
          ..orderBy([
            (t) => OrderingTerm.desc(t.updatedAt),
            (t) => OrderingTerm.desc(t.id),
          ]))
        .watch();
  }

  Future<List<Conversation>> getConversations({int limit = 20}) {
    return (select(conversations)
          ..orderBy([
            (t) => OrderingTerm.desc(t.updatedAt),
            (t) => OrderingTerm.desc(t.id),
          ])
          ..limit(limit))
        .get();
  }

  Future<Conversation?> getConversation(int id) {
    return (select(conversations)..where((t) => t.id.equals(id)))
        .getSingleOrNull();
  }

  Future<void> setConversationSystemPrompt(int id, String? systemPrompt) {
    return (update(conversations)..where((t) => t.id.equals(id))).write(
      ConversationsCompanion(systemPrompt: Value(systemPrompt)),
    );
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
          ..orderBy([
            (t) => OrderingTerm.asc(t.createdAt),
            (t) => OrderingTerm.asc(t.id),
          ]))
        .watch();
  }

  Future<List<Message>> getMessages(int conversationId) {
    return (select(messages)
          ..where((m) => m.conversationId.equals(conversationId))
          ..orderBy([
            (t) => OrderingTerm.asc(t.createdAt),
            (t) => OrderingTerm.asc(t.id),
          ]))
        .get();
  }

  Future<int> insertMessage({
    required int conversationId,
    required String role,
    required String content,
    String? reasoning,
    String? attachments,
  }) {
    return into(messages).insert(
      MessagesCompanion.insert(
        conversationId: conversationId,
        role: role,
        content: content,
        reasoning: Value(reasoning),
        attachments: Value(attachments),
        createdAt: DateTime.now(),
      ),
    );
  }

  /// Remove the most recent assistant reply in [conversationId] (used by
  /// Regenerate, so the replaced reply is not left behind in history).
  /// Rename a conversation (used from the history sheet).
  Future<void> updateConversationTitle(int id, String title) async {
    await (update(conversations)..where((c) => c.id.equals(id)))
        .write(ConversationsCompanion(title: Value(title)));
  }

  /// Replace the text of an existing message (used when editing a sent
  /// user message and resending).
  Future<void> updateMessageContent(int messageId, String content) async {
    await (update(messages)..where((m) => m.id.equals(messageId)))
        .write(MessagesCompanion(content: Value(content)));
  }

  /// Delete every message in [conversationId] newer than [messageId].
  Future<void> deleteMessagesAfter(int conversationId, int messageId) async {
    await (delete(messages)
          ..where(
            (m) =>
                m.conversationId.equals(conversationId) &
                m.id.isBiggerThanValue(messageId),
          ))
        .go();
  }

  Future<void> deleteLastAssistantMessage(int conversationId) async {
    final last = await (select(messages)
          ..where((m) =>
              m.conversationId.equals(conversationId) &
              m.role.equals('assistant'))
          ..orderBy([(t) => OrderingTerm.desc(t.id)])
          ..limit(1))
        .getSingleOrNull();
    if (last == null) return;
    await (delete(messages)..where((m) => m.id.equals(last.id))).go();
  }

  /// Full-text-ish search across all message bodies (chat history search).
  /// Uses LIKE for the scaffold; swap for an FTS5 virtual table if history
  /// grows large. An empty query matches nothing (never the whole history).
  Future<List<Message>> searchMessages(String query, {int limit = 200}) {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return Future.value(const <Message>[]);
    // Escape LIKE wildcards so user text is matched literally, not as a
    // pattern ('%' and '_' in the query would otherwise match anything).
    final escaped = trimmed
        .replaceAll(r'\', r'\\')
        .replaceAll('%', r'\%')
        .replaceAll('_', r'\_');
    final pattern = '%$escaped%';
    return (select(messages)
          ..where((m) => m.content.like(pattern, escapeChar: r'\'))
          ..orderBy([
            (t) => OrderingTerm.desc(t.createdAt),
            (t) => OrderingTerm.desc(t.id),
          ])
          ..limit(limit))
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
