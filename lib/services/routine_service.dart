import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:uuid/uuid.dart';

/// A repeating prompt saved on this device. Routines only run while the app is
/// open (mobile OS limits prevent reliable background execution).
class Routine {
  const Routine({
    required this.id,
    required this.title,
    required this.prompt,
    required this.intervalMinutes,
    this.enabled = true,
    required this.createdAtIso,
    this.lastRunIso,
  });

  final String id;
  final String title;
  final String prompt;
  final int intervalMinutes;
  final bool enabled;
  final String createdAtIso;
  final String? lastRunIso;

  DateTime? get createdAt => DateTime.tryParse(createdAtIso);
  DateTime? get lastRun =>
      lastRunIso == null ? null : DateTime.tryParse(lastRunIso!);

  DateTime? nextDue() {
    final anchor = lastRun ?? createdAt;
    if (anchor == null) return null;
    return anchor.add(Duration(minutes: intervalMinutes));
  }

  bool isDue(DateTime now) {
    if (!enabled) return false;
    final due = nextDue();
    return due != null && !now.isBefore(due);
  }

  Routine copyWith({
    String? title,
    String? prompt,
    int? intervalMinutes,
    bool? enabled,
    String? lastRunIso,
    bool clearLastRun = false,
  }) => Routine(
    id: id,
    title: title ?? this.title,
    prompt: prompt ?? this.prompt,
    intervalMinutes: intervalMinutes ?? this.intervalMinutes,
    enabled: enabled ?? this.enabled,
    createdAtIso: createdAtIso,
    lastRunIso: clearLastRun ? null : (lastRunIso ?? this.lastRunIso),
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'prompt': prompt,
    'intervalMinutes': intervalMinutes,
    'enabled': enabled,
    'createdAtIso': createdAtIso,
    if (lastRunIso != null) 'lastRunIso': lastRunIso,
  };

  static Routine? fromJson(Map<String, dynamic> raw) {
    final id = raw['id']?.toString() ?? '';
    final title = raw['title']?.toString() ?? '';
    final prompt = raw['prompt']?.toString() ?? '';
    final created = raw['createdAtIso']?.toString() ?? '';
    if (id.isEmpty || title.isEmpty || prompt.isEmpty || created.isEmpty) {
      return null;
    }
    final interval = raw['intervalMinutes'] is num
        ? (raw['intervalMinutes'] as num).toInt()
        : int.tryParse(raw['intervalMinutes']?.toString() ?? '') ?? 0;
    if (interval < 1) return null;
    return Routine(
      id: id,
      title: title,
      prompt: prompt,
      intervalMinutes: interval,
      enabled: raw['enabled'] != false,
      createdAtIso: created,
      lastRunIso: raw['lastRunIso']?.toString(),
    );
  }

  String get intervalLabel {
    if (intervalMinutes == 1440) return 'Daily';
    if (intervalMinutes % 60 == 0) {
      final h = intervalMinutes ~/ 60;
      return h == 1 ? 'Every hour' : 'Every $h hours';
    }
    return 'Every $intervalMinutes min';
  }
}

/// Stores routines in the secure store as one small JSON list.
class RoutineService {
  RoutineService({
    FlutterSecureStorage? storage,
    DateTime Function()? now,
    bool inMemory = false,
  }) : _storage = inMemory ? null : (storage ?? const FlutterSecureStorage()),
       _memory = inMemory ? <String, dynamic>{} : null,
       _now = now ?? DateTime.now;

  final FlutterSecureStorage? _storage;
  Map<String, dynamic>? _memory;
  final DateTime Function() _now;

  static const _key = 'routines.v1';

  Future<List<Routine>> load() async {
    dynamic raw;
    try {
      raw = _storage == null
          ? _memory!['json']
          : await _storage.read(key: _key);
    } catch (_) {
      raw = null;
    }
    if (raw is! String || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final result = <Routine>[];
      for (final item in decoded) {
        if (item is! Map) continue;
        final routine = Routine.fromJson(Map<String, dynamic>.from(item));
        if (routine != null) result.add(routine);
      }
      result.sort(
        (a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
      );
      return result;
    } catch (_) {
      return const [];
    }
  }

  Future<void> _save(List<Routine> routines) async {
    final encoded = jsonEncode(routines.map((r) => r.toJson()).toList());
    if (_memory != null) {
      _memory!['json'] = encoded;
      return;
    }
    try {
      await _storage!.write(key: _key, value: encoded);
    } catch (_) {
      // Best effort; a storage failure must not break the app.
    }
  }

  Future<Routine> add({
    required String title,
    required String prompt,
    required int intervalMinutes,
  }) async {
    final cleanTitle = title.trim().replaceAll(RegExp(r'\s+'), ' ');
    final cleanPrompt = prompt.trim();
    if (cleanTitle.isEmpty) {
      throw const FormatException('Routine title is required.');
    }
    if (cleanPrompt.isEmpty) {
      throw const FormatException('Routine prompt is required.');
    }
    if (intervalMinutes < 5) {
      throw const FormatException(
        'Routine interval must be at least 5 minutes.',
      );
    }
    final now = _now().toUtc().toIso8601String();
    final routine = Routine(
      id: const Uuid().v4(),
      title: cleanTitle.length > 60 ? cleanTitle.substring(0, 60) : cleanTitle,
      prompt: cleanPrompt,
      intervalMinutes: intervalMinutes,
      createdAtIso: now,
    );
    final routines = await load();
    await _save([...routines, routine]);
    return routine;
  }

  Future<List<Routine>> update(
    String id, {
    String? title,
    String? prompt,
    int? intervalMinutes,
    bool? enabled,
  }) async {
    final routines = await load();
    final next = [
      for (final routine in routines)
        if (routine.id == id)
          routine.copyWith(
            title: title?.trim().isEmpty == true
                ? routine.title
                : title?.trim(),
            prompt: prompt?.trim().isEmpty == true
                ? routine.prompt
                : prompt?.trim(),
            intervalMinutes: intervalMinutes,
            enabled: enabled,
          )
        else
          routine,
    ];
    await _save(next);
    return next;
  }

  Future<void> remove(String id) async {
    final routines = await load();
    await _save(routines.where((r) => r.id != id).toList());
  }

  Future<void> markRun(String id, {DateTime? at}) async {
    final routines = await load();
    final stamp = (at ?? _now()).toUtc().toIso8601String();
    await _save([
      for (final routine in routines)
        routine.id == id ? routine.copyWith(lastRunIso: stamp) : routine,
    ]);
  }

  Future<List<Routine>> due(DateTime now) async {
    final routines = await load();
    final result = routines.where((r) => r.isDue(now)).toList()
      ..sort((a, b) {
        final aDue = a.nextDue() ?? now;
        final bDue = b.nextDue() ?? now;
        return aDue.compareTo(bDue);
      });
    return result;
  }
}
