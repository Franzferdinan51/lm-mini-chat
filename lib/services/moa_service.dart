import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:uuid/uuid.dart';

import 'inference_engine.dart';

/// A saved Mixture of Agents configuration.
class MoaPreset {
  MoaPreset({
    required this.id,
    required this.name,
    required List<String> referenceModelIds,
    this.aggregatorModelId,
    this.referenceTemperature,
  }) : referenceModelIds = List<String>.unmodifiable(
         <String>{
           for (final modelId in referenceModelIds)
             if (modelId.trim().isNotEmpty) modelId.trim(),
         }.take(4),
       );

  final String id;
  final String name;
  final List<String> referenceModelIds;
  final String? aggregatorModelId;
  final double? referenceTemperature;

  MoaPreset copyWith({
    String? id,
    String? name,
    List<String>? referenceModelIds,
    String? aggregatorModelId,
    bool clearAggregator = false,
    double? referenceTemperature,
    bool clearReferenceTemperature = false,
  }) {
    return MoaPreset(
      id: id ?? this.id,
      name: name ?? this.name,
      referenceModelIds: referenceModelIds ?? this.referenceModelIds,
      aggregatorModelId: clearAggregator
          ? null
          : (aggregatorModelId ?? this.aggregatorModelId),
      referenceTemperature: clearReferenceTemperature
          ? null
          : (referenceTemperature ?? this.referenceTemperature),
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'referenceModelIds': referenceModelIds,
    'aggregatorModelId': aggregatorModelId,
    'referenceTemperature': referenceTemperature,
  };

  static MoaPreset? fromJson(Map<String, dynamic> raw) {
    final id = raw['id']?.toString().trim() ?? '';
    final name = raw['name']?.toString().trim() ?? '';
    if (id.isEmpty || name.isEmpty) return null;

    final models = <String>[];
    final rawModels = raw['referenceModelIds'];
    if (rawModels is List) {
      for (final item in rawModels) {
        if (item is String) models.add(item);
      }
    }

    final rawAggregator = raw['aggregatorModelId'];
    final aggregator =
        rawAggregator is String && rawAggregator.trim().isNotEmpty
        ? rawAggregator.trim()
        : null;
    final rawTemperature = raw['referenceTemperature'];
    final temperature = rawTemperature is num
        ? rawTemperature.toDouble()
        : null;

    return MoaPreset(
      id: id,
      name: name,
      referenceModelIds: models,
      aggregatorModelId: aggregator,
      referenceTemperature: temperature,
    );
  }
}

/// Persists named MoA presets and the active preset id.
///
/// Uses the device secure store in the app and an instance-local in-memory
/// map in tests. Storage failures are swallowed so settings stay usable.
class MoaPresetStore {
  MoaPresetStore({FlutterSecureStorage? storage, bool inMemory = false})
    : _storage = inMemory ? null : (storage ?? const FlutterSecureStorage()),
      _mem = inMemory ? <String, String>{} : null;

  final FlutterSecureStorage? _storage;
  final Map<String, String>? _mem;

  static const String presetsKey = 'settings.moaPresets.v1';
  static const String activePresetKey = 'settings.moaActivePreset.v1';

  Future<String?> _read(String key) async {
    final mem = _mem;
    if (mem != null) return mem[key];
    try {
      return await _storage!.read(key: key);
    } catch (_) {
      return null;
    }
  }

  Future<void> _write(String key, String? value) async {
    final mem = _mem;
    if (mem != null) {
      if (value == null) {
        mem.remove(key);
      } else {
        mem[key] = value;
      }
      return;
    }
    try {
      if (value == null) {
        await _storage!.delete(key: key);
      } else {
        await _storage!.write(key: key, value: value);
      }
    } catch (_) {
      // Presets are best-effort; a storage failure must not break chats.
    }
  }

  Future<List<MoaPreset>> list() async {
    final raw = await _read(presetsKey);
    if (raw == null || raw.isEmpty) return <MoaPreset>[];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return <MoaPreset>[];
      final result = <MoaPreset>[];
      for (final item in decoded) {
        if (item is! Map) continue;
        final preset = MoaPreset.fromJson(Map<String, dynamic>.from(item));
        if (preset != null) result.add(preset);
      }
      return result;
    } catch (_) {
      return <MoaPreset>[];
    }
  }

  Future<void> save(MoaPreset preset) async {
    final cleanId = preset.id.trim();
    final toSave = cleanId.isEmpty
        ? preset.copyWith(id: const Uuid().v4())
        : preset;
    final existing = await list();
    final index = existing.indexWhere((item) => item.id == toSave.id);
    if (index >= 0) {
      existing[index] = toSave;
    } else {
      existing.add(toSave);
    }
    await _write(
      presetsKey,
      jsonEncode(existing.map((item) => item.toJson()).toList()),
    );
  }

  Future<void> delete(String id) async {
    final cleanId = id.trim();
    final existing = await list();
    final next = existing.where((item) => item.id != cleanId).toList();
    if (next.length != existing.length) {
      await _write(
        presetsKey,
        jsonEncode(next.map((item) => item.toJson()).toList()),
      );
    }
    final active = await readActivePresetId();
    if (active != null && active == cleanId) {
      await writeActivePresetId(null);
    }
  }

  Future<String?> readActivePresetId() async {
    final raw = await _read(activePresetKey);
    if (raw == null) return null;
    final trimmed = raw.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  Future<void> writeActivePresetId(String? id) async {
    final clean = id?.trim() ?? '';
    if (clean.isEmpty) {
      await _write(activePresetKey, null);
    } else {
      await _write(activePresetKey, clean);
    }
  }
}

/// Keep only user/assistant turns and strip pseudo-tool notes plus attachments.
List<ChatMessage> filterConversationForMoa(List<ChatMessage> messages) {
  final result = <ChatMessage>[];
  for (final message in messages) {
    if (message.role != ChatRole.user && message.role != ChatRole.assistant) {
      continue;
    }
    final normalized = message.content.trimLeft().toLowerCase();
    if (normalized.startsWith('mcp tool result for ') ||
        normalized.startsWith('mcp tool call ')) {
      continue;
    }
    result.add(ChatMessage(role: message.role, content: message.content));
  }
  return result;
}

/// Build the shared history + advisor pass prompt for each reference model.
List<ChatMessage> buildMoaReferenceMessages({
  required List<ChatMessage> conversation,
  required String userPrompt,
}) {
  final filtered = filterConversationForMoa(conversation);
  return [
    ...filtered,
    ChatMessage(
      role: ChatRole.user,
      content:
          '$userPrompt\n\n(Independent advisor pass: give your own careful analysis, surface pitfalls and concrete recommendations. Do not ask clarifying questions; provide your best direct analysis.)',
    ),
  ];
}

/// Build the Markdown block handed to the aggregator model.
String buildMoaAdvisorContext({
  required String userPrompt,
  required Map<String, String> referenceOutputs,
}) {
  final entries = referenceOutputs.entries
      .where((entry) => entry.value.trim().isNotEmpty)
      .toList();
  if (entries.isEmpty) return '';

  final sections = <String>[
    '## Independent advisor perspectives',
    '',
    'Advisor models were consulted in parallel about this request: '
        '"$userPrompt". Weigh their perspectives critically, reconcile '
        'disagreements, and synthesize one strong answer for the user. Do not '
        'merely list the advisor outputs verbatim.',
  ];
  for (final entry in entries) {
    sections.add('');
    sections.add('### Advisor: ${entry.key}');
    sections.add(entry.value);
  }
  return sections.join('\n');
}
