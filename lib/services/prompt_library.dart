import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class PromptTemplate {
  const PromptTemplate({
    required this.id,
    required this.title,
    required this.body,
    this.category = 'General',
  });

  final String id;
  final String title;
  final String body;
  final String category;

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'body': body,
        'category': category,
      };

  static PromptTemplate? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final title = raw['title'];
    final body = raw['body'];
    if (id is! String || title is! String || body is! String) return null;
    return PromptTemplate(
      id: id,
      title: title,
      body: body,
      category:
          raw['category'] is String ? raw['category'] as String : 'General',
    );
  }

  PromptTemplate copyWith({String? title, String? body, String? category}) =>
      PromptTemplate(
        id: id,
        title: title ?? this.title,
        body: body ?? this.body,
        category: category ?? this.category,
      );
}

const defaultPromptTemplates = <PromptTemplate>[
  PromptTemplate(
    id: 'concise',
    title: 'Concise answer',
    category: 'Writing',
    body:
        'Answer in the fewest words that still fully answer the question. Use bullets when helpful.',
  ),
  PromptTemplate(
    id: 'code-review',
    title: 'Code review',
    category: 'Coding',
    body:
        'Review the following code for bugs, edge cases, security issues and readability. Give specific, minimal fixes.\n\n```\n<code>\n```',
  ),
  PromptTemplate(
    id: 'debug',
    title: 'Debug an error',
    category: 'Coding',
    body:
        'Help me debug this error. List the likely cause first, then the smallest fix to try.\n\nError:\n```\n<error>\n```',
  ),
  PromptTemplate(
    id: 'explain',
    title: 'Explain simply',
    category: 'Learning',
    body:
        'Explain this in plain language, as if I am new to the topic. Start with the big picture, then give one concrete example.',
  ),
  PromptTemplate(
    id: 'research',
    title: 'Research brief',
    category: 'Research',
    body:
        'Give me a concise brief on this topic: key facts, what is uncertain, and the best next question to ask.',
  ),
  PromptTemplate(
    id: 'plant-check',
    title: 'Plant health check',
    category: 'Garden',
    body:
        'Review these grow-tent readings and plant photos. Identify the most likely issue, rate severity, and suggest the next check or adjustment.',
  ),
];

class PromptLibraryController extends StateNotifier<List<PromptTemplate>> {
  PromptLibraryController([FlutterSecureStorage? storage])
      : _storage = storage ?? const FlutterSecureStorage(),
        super(defaultPromptTemplates) {
    _loadFuture = _load();
  }

  final FlutterSecureStorage _storage;
  static const _key = 'prompt.library.v1';
  late final Future<void> _loadFuture;

  Future<void> _load() async {
    try {
      final raw = await _storage.read(key: _key);
      if (raw == null || raw.trim().isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! List) return;
      final parsed = decoded
          .map(PromptTemplate.fromJson)
          .whereType<PromptTemplate>()
          .toList(growable: false);
      if (mounted && (decoded.isEmpty || parsed.isNotEmpty)) state = parsed;
    } catch (_) {}
  }

  Future<void> _persist() async {
    try {
      await _storage.write(
        key: _key,
        value: jsonEncode(state.map((p) => p.toJson()).toList()),
      );
    } catch (_) {}
  }

  Future<void> add(PromptTemplate template) async {
    await _loadFuture;
    state = [...state, template];
    await _persist();
  }

  Future<void> remove(String id) async {
    await _loadFuture;
    state = state.where((p) => p.id != id).toList(growable: false);
    await _persist();
  }

  Future<void> reset() async {
    await _loadFuture;
    state = defaultPromptTemplates;
    await _persist();
  }
}

final promptLibraryProvider =
    StateNotifierProvider<PromptLibraryController, List<PromptTemplate>>(
  (ref) => PromptLibraryController(),
);
