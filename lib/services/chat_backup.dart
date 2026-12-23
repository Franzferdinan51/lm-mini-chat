import 'dart:convert';

import '../data/chat_db.dart';

/// Whole-history backup (F10): every conversation and message encoded as
/// one JSON document the user can share out of the app, and later import
/// back. Attachments are carried as their on-device descriptors (paths
/// only) — the media files themselves are not embedded, so a backup
/// restored on another device keeps the text history and shows the
/// attachment placeholders without the local files.
class BackupMessage {
  const BackupMessage({
    required this.role,
    required this.content,
    this.reasoning,
    this.attachments,
    this.toolCalls,
    this.promptTokens,
    this.completionTokens,
    this.elapsedMs,
    this.createdAt,
  });

  final String role;
  final String content;
  final String? reasoning;
  final String? attachments;
  final String? toolCalls;
  final int? promptTokens;
  final int? completionTokens;
  final int? elapsedMs;
  final DateTime? createdAt;

  Map<String, dynamic> toJson() => {
        'role': role,
        'content': content,
        if (reasoning != null) 'reasoning': reasoning,
        if (attachments != null) 'attachments': attachments,
        if (toolCalls != null) 'toolCalls': toolCalls,
        if (promptTokens != null) 'promptTokens': promptTokens,
        if (completionTokens != null) 'completionTokens': completionTokens,
        if (elapsedMs != null) 'elapsedMs': elapsedMs,
        if (createdAt != null) 'createdAt': createdAt!.toIso8601String(),
      };

  factory BackupMessage.fromJson(Map<String, dynamic> json) {
    int? intOf(String k) => json[k] is num ? (json[k] as num).toInt() : null;
    return BackupMessage(
      role: json['role'] as String? ?? 'user',
      content: json['content'] as String? ?? '',
      reasoning: json['reasoning'] as String?,
      attachments: json['attachments'] as String?,
      toolCalls: json['toolCalls'] as String?,
      promptTokens: intOf('promptTokens'),
      completionTokens: intOf('completionTokens'),
      elapsedMs: intOf('elapsedMs'),
      createdAt: json['createdAt'] is String
          ? DateTime.tryParse(json['createdAt'] as String)
          : null,
    );
  }

  factory BackupMessage.fromRow(Message row) => BackupMessage(
        role: row.role,
        content: row.content,
        reasoning: row.reasoning,
        attachments: row.attachments,
        toolCalls: row.toolCalls,
        promptTokens: row.promptTokens,
        completionTokens: row.completionTokens,
        elapsedMs: row.elapsedMs,
        createdAt: row.createdAt,
      );
}

class BackupConversation {
  const BackupConversation({
    required this.title,
    this.systemPrompt,
    this.modelId,
    this.pinned = false,
    this.folder,
    this.tags,
    this.paramsOverride,
    this.createdAt,
    this.updatedAt,
    this.messages = const [],
  });

  final String title;
  final String? systemPrompt;
  final String? modelId;
  final bool pinned;
  final String? folder;
  final String? tags;
  final String? paramsOverride;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final List<BackupMessage> messages;

  Map<String, dynamic> toJson() => {
        'title': title,
        if (systemPrompt != null) 'systemPrompt': systemPrompt,
        if (modelId != null) 'modelId': modelId,
        'pinned': pinned,
        if (folder != null) 'folder': folder,
        if (tags != null) 'tags': tags,
        if (paramsOverride != null) 'paramsOverride': paramsOverride,
        if (createdAt != null) 'createdAt': createdAt!.toIso8601String(),
        if (updatedAt != null) 'updatedAt': updatedAt!.toIso8601String(),
        'messages': messages.map((m) => m.toJson()).toList(),
      };

  factory BackupConversation.fromJson(Map<String, dynamic> json) {
    final rawMessages = json['messages'];
    return BackupConversation(
      title: json['title'] as String? ?? 'Imported chat',
      systemPrompt: json['systemPrompt'] as String?,
      modelId: json['modelId'] as String?,
      pinned: json['pinned'] == true,
      folder: json['folder'] as String?,
      tags: json['tags'] as String?,
      paramsOverride: json['paramsOverride'] as String?,
      createdAt: json['createdAt'] is String
          ? DateTime.tryParse(json['createdAt'] as String)
          : null,
      updatedAt: json['updatedAt'] is String
          ? DateTime.tryParse(json['updatedAt'] as String)
          : null,
      messages: rawMessages is List
          ? rawMessages
              .whereType<Map>()
              .map((m) =>
                  BackupMessage.fromJson(Map<String, dynamic>.from(m)))
              .toList()
          : const [],
    );
  }

  factory BackupConversation.fromRows(
    Conversation row,
    List<Message> messages,
  ) =>
      BackupConversation(
        title: row.title,
        systemPrompt: row.systemPrompt,
        modelId: row.modelId,
        pinned: row.pinned,
        folder: row.folder,
        tags: row.tags,
        paramsOverride: row.paramsOverride,
        createdAt: row.createdAt,
        updatedAt: row.updatedAt,
        messages: messages.map(BackupMessage.fromRow).toList(),
      );
}

/// The backup document. [version] gates imports: unknown future versions
/// are refused instead of being half-read.
class ChatBackup {
  const ChatBackup({required this.exportedAt, required this.conversations});

  static const int currentVersion = 1;
  static const String formatTag = 'lm-mini-chat-backup';

  final DateTime exportedAt;
  final List<BackupConversation> conversations;

  int get messageCount =>
      conversations.fold(0, (sum, c) => sum + c.messages.length);

  Map<String, dynamic> toJson() => {
        'format': formatTag,
        'version': currentVersion,
        'exportedAt': exportedAt.toIso8601String(),
        'conversations': conversations.map((c) => c.toJson()).toList(),
      };

  String encode() => const JsonEncoder.withIndent('  ').convert(toJson());

  /// Parse a backup document. Throws [FormatException] with a
  /// user-readable message when the text is not a backup this app wrote.
  factory ChatBackup.parse(String text) {
    final Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException {
      throw const FormatException('That text is not valid JSON.');
    }
    if (decoded is! Map) {
      throw const FormatException('That is not an LM Mini Chat backup.');
    }
    final map = Map<String, dynamic>.from(decoded);
    if (map['format'] != formatTag) {
      throw const FormatException('That is not an LM Mini Chat backup.');
    }
    final version = map['version'];
    if (version is! num || version.toInt() != currentVersion) {
      throw const FormatException(
        'This backup version is not supported by this app version.',
      );
    }
    final raw = map['conversations'];
    if (raw is! List) {
      throw const FormatException('The backup has no conversation list.');
    }
    return ChatBackup(
      exportedAt: map['exportedAt'] is String
          ? DateTime.tryParse(map['exportedAt'] as String) ?? DateTime.now()
          : DateTime.now(),
      conversations: raw
          .whereType<Map>()
          .map((c) => BackupConversation.fromJson(
              Map<String, dynamic>.from(c)))
          .toList(),
    );
  }
}

/// Read every conversation + its messages out of [db] as a backup.
Future<ChatBackup> buildChatBackup(ChatDb db) async {
  final conversations = await db.getAllConversations();
  final result = <BackupConversation>[];
  for (final conversation in conversations) {
    final messages = await db.getMessages(conversation.id);
    result.add(BackupConversation.fromRows(conversation, messages));
  }
  return ChatBackup(exportedAt: DateTime.now(), conversations: result);
}

/// Insert every conversation in [backup] as a NEW conversation (existing
/// history is never touched or merged into). Returns how many
/// conversations were imported.
Future<int> importChatBackup(ChatDb db, ChatBackup backup) async {
  var imported = 0;
  for (final conversation in backup.conversations) {
    final id = await db.insertConversation(
      title: conversation.title,
      systemPrompt: conversation.systemPrompt,
      modelId: conversation.modelId,
      paramsOverride: conversation.paramsOverride,
      createdAt: conversation.createdAt,
      updatedAt: conversation.updatedAt,
    );
    if (conversation.pinned) {
      await db.setConversationPinned(id, true);
    }
    if (conversation.folder != null) {
      await db.setConversationFolder(id, conversation.folder);
    }
    if (conversation.tags != null && conversation.tags!.trim().isNotEmpty) {
      await db.setConversationTags(
        id,
        conversation.tags!
            .split(',')
            .map((t) => t.trim())
            .where((t) => t.isNotEmpty)
            .toList(),
      );
    }
    for (final message in conversation.messages) {
      await db.insertMessage(
        conversationId: id,
        role: message.role,
        content: message.content,
        reasoning: message.reasoning,
        attachments: message.attachments,
        toolCalls: message.toolCalls,
        promptTokens: message.promptTokens,
        completionTokens: message.completionTokens,
        elapsedMs: message.elapsedMs,
        createdAt: message.createdAt,
      );
    }
    imported++;
  }
  return imported;
}
