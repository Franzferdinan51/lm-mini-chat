import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// One step in the agent's live task plan (`todo` builtin).
class AgentTodoItem {
  const AgentTodoItem({required this.content, this.status = 'pending'});

  final String content;
  final String status;

  static const statuses = ['pending', 'in_progress', 'completed', 'cancelled'];

  static String normalizeStatus(Object? raw) {
    final s = raw?.toString().trim().toLowerCase() ?? '';
    return switch (s) {
      'in_progress' || 'in-progress' || 'doing' || 'active' => 'in_progress',
      'completed' || 'complete' || 'done' => 'completed',
      'cancelled' || 'canceled' || 'skip' => 'cancelled',
      _ => 'pending',
    };
  }

  AgentTodoItem copyWith({String? content, String? status}) => AgentTodoItem(
    content: content ?? this.content,
    status: status ?? this.status,
  );

  Map<String, dynamic> toJson() => {'content': content, 'status': status};

  static AgentTodoItem? fromJson(Map<String, dynamic> raw) {
    final text = raw['content']?.toString().trim() ?? '';
    if (text.isEmpty) return null;
    return AgentTodoItem(
      content: text,
      status: normalizeStatus(raw['status']),
    );
  }
}

/// Durable per-conversation extras that do not belong in the chat message
/// table: the active /goal and the compacted context summary.
class ConversationExtras {
  const ConversationExtras({
    this.goal = '',
    this.goalPaused = false,
    this.summary = '',
    this.summaryMessageCount = 0,
    this.loop,
    this.todos = const [],
  });

  final String goal;
  final bool goalPaused;
  final String summary;

  /// Number of visible messages covered by [summary] when it was generated.
  final int summaryMessageCount;

  /// Serialized `/loop` state for this session, or null when none is set.
  final Map<String, dynamic>? loop;

  /// Agent plan items maintained by the `todo` builtin tool.
  final List<Map<String, dynamic>> todos;

  bool get hasGoal => goal.trim().isNotEmpty;
  bool get hasSummary => summary.trim().isNotEmpty;
}

/// Small JSON store keyed by conversation id. Uses the device secure store in
/// the app and an in-memory map in tests.
class ConversationExtrasStore {
  ConversationExtrasStore({
    FlutterSecureStorage? storage,
    bool inMemory = false,
  }) : _storage = inMemory ? null : (storage ?? const FlutterSecureStorage()),
       _memory = inMemory ? <String, dynamic>{} : null;

  final FlutterSecureStorage? _storage;
  Map<String, dynamic>? _memory;
  Map<String, dynamic>? _cache;

  static const _key = 'conversation.extras.v1';

  Future<Map<String, dynamic>> _load() async {
    if (_cache != null) return _cache!;
    dynamic raw;
    try {
      raw = _storage == null
          ? _mirror(_memory!)
          : await _storage.read(key: _key);
    } catch (_) {
      raw = null;
    }
    Map<String, dynamic> map = {};
    if (raw is String && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          map = Map<String, dynamic>.from(decoded);
        }
      } catch (_) {
        map = {};
      }
    }
    _cache = map;
    return map;
  }

  dynamic _mirror(Map<String, dynamic> memory) {
    if (memory['json'] is String) return memory['json'];
    return jsonEncode(memory);
  }

  Future<void> _save(Map<String, dynamic> map) async {
    _cache = map;
    final encoded = jsonEncode(map);
    if (_memory != null) {
      _memory!['json'] = encoded;
      return;
    }
    try {
      await _storage!.write(key: _key, value: encoded);
    } catch (_) {
      // Extras are best-effort; a storage failure must not break chatting.
    }
  }

  Future<ConversationExtras> read(int conversationId) async {
    final map = await _load();
    final entry = map['$conversationId'];
    if (entry is! Map) return const ConversationExtras();
    final raw = Map<String, dynamic>.from(entry);
    final rawLoop = raw['loop'];
    final rawTodos = raw['todos'];
    return ConversationExtras(
      goal: raw['goal']?.toString() ?? '',
      goalPaused: raw['goalPaused'] == true,
      summary: raw['summary']?.toString() ?? '',
      summaryMessageCount: (raw['summaryMessageCount'] is num)
          ? (raw['summaryMessageCount'] as num).toInt()
          : 0,
      loop: rawLoop is Map ? Map<String, dynamic>.from(rawLoop) : null,
      todos: rawTodos is List
          ? [
              for (final item in rawTodos)
                if (item is Map) Map<String, dynamic>.from(item),
            ]
          : const [],
    );
  }

  Future<void> _editEntry(
    int conversationId,
    void Function(Map<String, dynamic> entry) edit,
  ) async {
    final map = Map<String, dynamic>.from(await _load());
    final entry = Map<String, dynamic>.from(
      map['$conversationId'] is Map ? map['$conversationId'] as Map : const {},
    );
    edit(entry);
    _putEntry(map, conversationId, entry);
    await _save(map);
  }

  Future<void> writeGoal(
    int conversationId,
    String? goal, {
    bool paused = false,
  }) async {
    await _editEntry(conversationId, (entry) {
      final clean = goal?.trim() ?? '';
      if (clean.isEmpty) {
        entry.remove('goal');
        entry.remove('goalPaused');
      } else {
        entry['goal'] = clean;
        if (paused) {
          entry['goalPaused'] = true;
        } else {
          entry.remove('goalPaused');
        }
      }
    });
  }

  Future<void> writeLoop(
    int conversationId,
    Map<String, dynamic>? loopJson,
  ) async {
    await _editEntry(conversationId, (entry) {
      if (loopJson == null || loopJson.isEmpty) {
        entry.remove('loop');
      } else {
        entry['loop'] = loopJson;
      }
    });
  }

  Future<void> writeTodos(
    int conversationId,
    List<Map<String, dynamic>> todos,
  ) async {
    await _editEntry(conversationId, (entry) {
      if (todos.isEmpty) {
        entry.remove('todos');
      } else {
        entry['todos'] = todos;
      }
    });
  }

  Future<void> writeSummary(
    int conversationId,
    String? summary, {
    int messageCount = 0,
  }) async {
    final map = Map<String, dynamic>.from(await _load());
    final entry = Map<String, dynamic>.from(
      map['$conversationId'] is Map ? map['$conversationId'] as Map : const {},
    );
    final clean = summary?.trim() ?? '';
    if (clean.isEmpty) {
      entry.remove('summary');
      entry.remove('summaryMessageCount');
    } else {
      entry['summary'] = clean;
      entry['summaryMessageCount'] = messageCount;
    }
    _putEntry(map, conversationId, entry);
    await _save(map);
  }

  void _putEntry(
    Map<String, dynamic> map,
    int conversationId,
    Map<String, dynamic> entry,
  ) {
    if (entry.isEmpty) {
      map.remove('$conversationId');
    } else {
      map['$conversationId'] = entry;
    }
  }

  Future<void> clear(int conversationId) async {
    final map = Map<String, dynamic>.from(await _load());
    map.remove('$conversationId');
    await _save(map);
  }
}
