import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Raised when a notebook note or skill operation is invalid.
class NotebookException implements Exception {
  const NotebookException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Directory provider seam so tests can use a temporary folder instead of
/// path_provider's platform channel.
typedef NotebookDirectoryProvider = Future<Directory> Function();

const int maxSkillDescriptionChars = 200;
const int maxSkillBodyChars = 8000;
const int maxNotebookSearchResults = 50;

final _datePattern = RegExp(r'^\d{4}-\d{2}-\d{2}$');
final _slugPattern = RegExp(r'^[a-z0-9][a-z0-9-]*$');
final _reminderDuePattern = RegExp(
  r'\s+@(\d{4})-(\d{2})-(\d{2})\s+(\d{2}):(\d{2})\b',
);
final _reminderChecklistPattern = RegExp(r'^\s*-\s*\[([ xX])\]\s+(.*)$');
final _reminderPrefixPattern = RegExp(r'^(\s*-\s*\[[ xX]\]\s+)');
final _reminderLabelPattern = RegExp(
  r'\s+\(due:\s*([^)]*)\)\s*$',
  caseSensitive: false,
);
const int maxReminderSnoozeMinutes = 10080;

String notebookDateString(DateTime date) {
  final year = date.year.toString().padLeft(4, '0');
  final month = date.month.toString().padLeft(2, '0');
  final day = date.day.toString().padLeft(2, '0');
  return '$year-$month-$day';
}

String _timeString(DateTime date) =>
    '${date.hour.toString().padLeft(2, '0')}:'
    '${date.minute.toString().padLeft(2, '0')}';

bool _isValidDate(String value) {
  if (!_datePattern.hasMatch(value)) return false;
  final parts = value.split('-').map(int.tryParse).toList(growable: false);
  if (parts.any((part) => part == null)) return false;
  final year = parts[0]!, month = parts[1]!, day = parts[2]!;
  if (month < 1 || month > 12 || day < 1 || day > 31) return false;
  final parsed = DateTime(year, month, day);
  return parsed.year == year && parsed.month == month && parsed.day == day;
}

String? normalizeNotebookSlug(String raw) {
  final slug = raw
      .trim()
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');
  if (slug.isEmpty || slug.length > 64 || !_slugPattern.hasMatch(slug)) {
    return null;
  }
  return slug;
}

class NoteWriteResult {
  const NoteWriteResult({
    required this.date,
    required this.file,
    required this.entry,
  });

  final String date;
  final String file;
  final String entry;
}

class NoteDocument {
  const NoteDocument({
    required this.date,
    required this.file,
    required this.content,
  });

  final String date;
  final String file;
  final String content;

  bool get isEmpty => content.trim().isEmpty;
}

class NoteSummary {
  const NoteSummary({
    required this.date,
    required this.file,
    required this.preview,
    required this.charCount,
  });

  final String date;
  final String file;
  final String preview;
  final int charCount;
}

class NotebookSkill {
  const NotebookSkill({
    required this.slug,
    required this.name,
    required this.description,
    required this.body,
  });

  final String slug;
  final String name;
  final String description;
  final String body;

  NotebookSkill copyWith({String? body}) => NotebookSkill(
    slug: slug,
    name: name,
    description: description,
    body: body ?? this.body,
  );
}

class SkillUsage {
  const SkillUsage({this.uses = 0, this.lastUsed});

  final int uses;
  final DateTime? lastUsed;

  Map<String, dynamic> toJson() => {
    'uses': uses,
    if (lastUsed != null) 'lastUsed': lastUsed!.toUtc().toIso8601String(),
  };
}

class SkillCuratorSuggestion {
  const SkillCuratorSuggestion({
    required this.kind,
    required this.title,
    required this.detail,
  });

  /// `unused`, `stale`, or `overlap`.
  final String kind;
  final String title;
  final String detail;
}

class NotebookSearchMatch {
  const NotebookSearchMatch({
    required this.file,
    required this.line,
    required this.text,
  });

  final String file;
  final int line;
  final String text;
}

class ReminderWriteResult {
  const ReminderWriteResult({required this.file, required this.entry});

  final String file;
  final String entry;
}

class NotebookReminder {
  const NotebookReminder({
    required this.lineIndex,
    required this.rawLine,
    required this.task,
    required this.done,
    this.dueAt,
    this.dueLabel,
  });

  final int lineIndex;
  final String rawLine;
  final String task;
  final bool done;
  final DateTime? dueAt;

  /// Formatted as `YYYY-MM-DD HH:MM` when a structured due time is present.
  final String? dueLabel;

  bool isDue(DateTime now) => !done && dueAt != null && !dueAt!.isAfter(now);

  String get notifiedKey =>
      '${dueAt?.toIso8601String() ?? 'none'}|${task.toLowerCase()}';
}

enum ReminderMutationStatus {
  updated,
  unchanged,
  snoozed,
  removed,
  notFound,
  ambiguous,
}

class ReminderMutationResult {
  const ReminderMutationResult({
    required this.status,
    required this.file,
    this.entry = '',
    this.matches = const [],
    this.dueLabel,
  });

  final ReminderMutationStatus status;
  final String file;
  final String entry;
  final List<String> matches;
  final String? dueLabel;
}

/// Parse checklist lines in REMINDERS.md. Plain bullets are ignored here but
/// remain editable through the tool matching helpers.
List<NotebookReminder> parseNotebookReminders(String rawContent) {
  final result = <NotebookReminder>[];
  final lines = rawContent.replaceAll('\r\n', '\n').split('\n');
  for (var i = 0; i < lines.length; i++) {
    final match = _reminderChecklistPattern.firstMatch(lines[i]);
    if (match == null) continue;
    final body = match.group(2)!.trim();
    if (body.isEmpty) continue;
    final dueMatch = _reminderDuePattern.firstMatch(body);
    final labelMatch = _reminderLabelPattern.firstMatch(body);
    DateTime? dueAt;
    String? dueLabel;
    if (labelMatch != null) {
      final label = labelMatch.group(1)!.trim();
      if (label.isNotEmpty) dueLabel = label;
    }
    if (dueMatch != null) {
      final year = int.parse(dueMatch.group(1)!);
      final month = int.parse(dueMatch.group(2)!);
      final day = int.parse(dueMatch.group(3)!);
      final hour = int.parse(dueMatch.group(4)!);
      final minute = int.parse(dueMatch.group(5)!);
      if (month >= 1 &&
          month <= 12 &&
          day >= 1 &&
          day <= 31 &&
          hour >= 0 &&
          hour <= 23 &&
          minute >= 0 &&
          minute <= 59) {
        final parsed = DateTime(year, month, day, hour, minute);
        if (parsed.year == year && parsed.month == month && parsed.day == day) {
          dueAt = parsed;
          dueLabel = _formatReminderDue(parsed);
        }
      }
    }
    final task = _stripReminderDueSuffix(body);
    result.add(
      NotebookReminder(
        lineIndex: i,
        rawLine: lines[i],
        task: task,
        done: match.group(1)!.toLowerCase() == 'x',
        dueAt: dueAt,
        dueLabel: dueLabel,
      ),
    );
  }
  return result;
}

String _formatReminderDue(DateTime date) =>
    '${notebookDateString(date)} ${_timeString(date)}';

DateTime? _parseReminderTimestamp(String value) {
  final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})\s+(\d{2}):(\d{2})$')
      .firstMatch(value.trim());
  if (match == null) return null;
  final year = int.parse(match.group(1)!);
  final month = int.parse(match.group(2)!);
  final day = int.parse(match.group(3)!);
  final hour = int.parse(match.group(4)!);
  final minute = int.parse(match.group(5)!);
  if (month < 1 || month > 12 || day < 1 || day > 31) return null;
  if (hour < 0 || hour > 23 || minute < 0 || minute > 59) return null;
  final parsed = DateTime(year, month, day, hour, minute);
  if (parsed.year != year || parsed.month != month || parsed.day != day) {
    return null;
  }
  return parsed;
}

class _ReminderLineCandidate {
  const _ReminderLineCandidate({
    required this.index,
    required this.rawLine,
    required this.body,
    this.checked,
  });

  final int index;
  final String rawLine;
  final String body;
  final bool? checked;
}

_ReminderLineCandidate? _parseReminderCandidate(String line, int index) {
  final checklist = _reminderChecklistPattern.firstMatch(line);
  if (checklist != null) {
    return _ReminderLineCandidate(
      index: index,
      rawLine: line,
      body: checklist.group(2)!.trim(),
      checked: checklist.group(1)!.toLowerCase() == 'x',
    );
  }
  final bullet = RegExp(r'^\s*-\s+(.+)$').firstMatch(line);
  if (bullet != null) {
    return _ReminderLineCandidate(
      index: index,
      rawLine: line,
      body: bullet.group(1)!.trim(),
    );
  }
  return null;
}

String _stripReminderEntryPrefix(String query) =>
    query.trim().replaceFirst(RegExp(r'^(?:-\s*\[[ xX]\]\s*|-\s+)'), '').trim();

String _stripReminderDueSuffix(String text) => text
    .replaceAll(_reminderDuePattern, '')
    .replaceFirst(RegExp(r'\s+\(due:\s*[^)]+\)$', caseSensitive: false), '')
    .trim();

class _ReminderResolution {
  const _ReminderResolution._({
    required this.kind,
    this.match,
    this.matches = const [],
  });

  final int kind; // 0 none, 1 found, 2 ambiguous
  final _ReminderLineCandidate? match;
  final List<_ReminderLineCandidate> matches;
}

_ReminderResolution _resolveReminderLine(
  List<String> lines,
  String query, {
  required bool checklistOnly,
  bool activeOnly = false,
  bool? preferredDone,
}) {
  final rawNeedle = query.trim().toLowerCase();
  final strippedNeedle = _stripReminderEntryPrefix(query).toLowerCase();
  if (rawNeedle.isEmpty && strippedNeedle.isEmpty) {
    return const _ReminderResolution._(kind: 0);
  }
  final entries = <_ReminderLineCandidate>[];
  for (var i = 0; i < lines.length; i++) {
    final parsed = _parseReminderCandidate(lines[i], i);
    if (parsed == null) continue;
    if (checklistOnly && parsed.checked == null) continue;
    if (activeOnly && parsed.checked != false) continue;
    entries.add(parsed);
  }
  final matches = entries.where((entry) {
    final bodyLower = entry.body.toLowerCase();
    return bodyLower.contains(rawNeedle) ||
        (strippedNeedle.isNotEmpty && bodyLower.contains(strippedNeedle));
  }).toList();
  if (matches.isEmpty) return const _ReminderResolution._(kind: 0);

  var candidates = matches;
  if (candidates.length > 1 && preferredDone != null) {
    final stateMatches = candidates
        .where((entry) => entry.checked == preferredDone)
        .toList();
    if (stateMatches.isNotEmpty) candidates = stateMatches;
  }
  final exactMatches = candidates.where((entry) {
    final bodyLower = entry.body.toLowerCase();
    final withoutDueLower = _stripReminderDueSuffix(entry.body).toLowerCase();
    return bodyLower == rawNeedle ||
        bodyLower == strippedNeedle ||
        withoutDueLower == rawNeedle ||
        withoutDueLower == strippedNeedle;
  }).toList();
  if (exactMatches.isNotEmpty) candidates = exactMatches;
  if (candidates.length > 1) {
    return _ReminderResolution._(kind: 2, matches: candidates);
  }
  return _ReminderResolution._(kind: 1, match: candidates.single);
}

String _serializeReminderLines(List<String> lines) {
  final joined = lines
      .join('\n')
      .replaceAll(RegExp(r'\n{3,}'), '\n\n')
      .trimRight();
  return joined.isEmpty ? '' : '$joined\n';
}

/// Plain Markdown notebook stored under `<app documents>/notebook/`:
///
///   notes/YYYY-MM-DD.md
///   skills/<slug>/SKILL.md
///
/// Mirrors My Marimo's local-first Markdown model without a server or cloud.
class NotebookService {
  NotebookService({
    NotebookDirectoryProvider? directoryProvider,
    DateTime Function()? now,
  }) : _directoryProvider =
           directoryProvider ?? getApplicationDocumentsDirectory,
       _now = now ?? DateTime.now;

  final NotebookDirectoryProvider _directoryProvider;
  final DateTime Function() _now;

  Future<Directory> _root() async {
    final base = await _directoryProvider();
    final root = Directory(p.join(base.path, 'notebook'));
    if (!await root.exists()) {
      await root.create(recursive: true);
    }
    return root;
  }

  Future<Directory> _notesDirectory(Directory root) async {
    final dir = Directory(p.join(root.path, 'notes'));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  Future<Directory> _skillsDirectory(Directory root) async {
    final dir = Directory(p.join(root.path, 'skills'));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  String _checkedDate(String raw, {required String hint}) {
    final value = raw.trim();
    if (!_isValidDate(value)) {
      throw NotebookException('Invalid date "$raw". $hint');
    }
    return value;
  }

  /// Resolve "today", "today.md", or a concrete YYYY-MM-DD date.
  String resolveNoteDate(String target) {
    final raw = target.trim();
    final lower = raw.toLowerCase();
    if (raw.isEmpty || lower == 'today' || lower == 'today.md') {
      return notebookDateString(_now());
    }
    return _checkedDate(raw, hint: 'Use "today" or YYYY-MM-DD.');
  }

  Future<NoteWriteResult> appendNote(
    String text, {
    String? date,
    DateTime? at,
  }) async {
    final clean = text.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (clean.isEmpty) {
      throw const NotebookException('Note text is empty.');
    }
    final targetDate = date == null || date.trim().isEmpty
        ? notebookDateString(_now())
        : _checkedDate(date, hint: 'Use YYYY-MM-DD.');
    final root = await _root();
    final notesDir = await _notesDirectory(root);
    final file = File(p.join(notesDir.path, '$targetDate.md'));
    final existing = await file.exists() ? await file.readAsString() : '';
    final line = '- [${_timeString(at ?? _now())}] $clean';
    final prefix = existing.trim().isEmpty
        ? '# Notes for $targetDate\n\n'
        : (existing.endsWith('\n') ? existing : '$existing\n');
    await file.writeAsString('$prefix$line\n', flush: true);
    return NoteWriteResult(
      date: targetDate,
      file: 'notes/$targetDate.md',
      entry: line,
    );
  }

  /// Append a titled Markdown section (with a local time stamp) to a daily
  /// note. Used by Reflect & Save so reflections keep their structure instead
  /// of being flattened into one-line entries.
  Future<NoteWriteResult> appendNoteSection(
    String heading, {
    required List<String> lines,
    String? date,
    DateTime? at,
  }) async {
    final cleanHeading = heading.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (cleanHeading.isEmpty) {
      throw const NotebookException('Section heading is empty.');
    }
    final entries = lines
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList(growable: false);
    if (entries.isEmpty) {
      throw const NotebookException('Section has no content.');
    }
    final targetDate = date == null || date.trim().isEmpty
        ? notebookDateString(_now())
        : _checkedDate(date, hint: 'Use YYYY-MM-DD.');
    final root = await _root();
    final notesDir = await _notesDirectory(root);
    final file = File(p.join(notesDir.path, '$targetDate.md'));
    final existing = await file.exists() ? await file.readAsString() : '';
    final stamp = _timeString(at ?? _now());
    final section = '## $cleanHeading — $stamp\n\n${entries.join('\n')}\n';
    String prefix;
    if (existing.trim().isEmpty) {
      prefix = '# Notes for $targetDate\n\n';
    } else if (existing.endsWith('\n\n')) {
      prefix = existing;
    } else if (existing.endsWith('\n')) {
      prefix = '$existing\n';
    } else {
      prefix = '$existing\n\n';
    }
    await file.writeAsString('$prefix$section', flush: true);
    return NoteWriteResult(
      date: targetDate,
      file: 'notes/$targetDate.md',
      entry: '## $cleanHeading — $stamp',
    );
  }

  Future<NoteDocument> readNote(String target) async {
    final date = resolveNoteDate(target);
    final root = await _root();
    final notesDir = await _notesDirectory(root);
    final file = File(p.join(notesDir.path, '$date.md'));
    final content = await file.exists() ? await file.readAsString() : '';
    return NoteDocument(date: date, file: 'notes/$date.md', content: content);
  }

  Future<void> writeNote(String date, String content) async {
    final targetDate = _checkedDate(date, hint: 'Use YYYY-MM-DD.');
    final root = await _root();
    final notesDir = await _notesDirectory(root);
    final file = File(p.join(notesDir.path, '$targetDate.md'));
    final normalized = content.replaceAll('\r\n', '\n').trim();
    if (normalized.isEmpty) {
      if (await file.exists()) await file.delete();
      return;
    }
    final temp = File(p.join(notesDir.path, '.$targetDate.md.tmp'));
    await temp.writeAsString(
      normalized.endsWith('\n') ? normalized : '$normalized\n',
      flush: true,
    );
    await temp.rename(file.path);
  }

  Future<void> deleteNote(String date) async {
    final targetDate = _checkedDate(date, hint: 'Use YYYY-MM-DD.');
    final root = await _root();
    final notesDir = await _notesDirectory(root);
    final file = File(p.join(notesDir.path, '$targetDate.md'));
    if (await file.exists()) await file.delete();
  }

  Future<List<NoteSummary>> listNotes({int limit = 14}) async {
    final max = limit.clamp(1, 60);
    final root = await _root();
    final notesDir = await _notesDirectory(root);
    if (!await notesDir.exists()) return const [];
    final files = <String>[];
    await for (final entity in notesDir.list(followLinks: false)) {
      if (entity is! File) continue;
      final name = p.basename(entity.path);
      if (!name.endsWith('.md')) continue;
      final date = name.substring(0, name.length - 3);
      if (_isValidDate(date)) files.add(date);
    }
    files.sort((a, b) => b.compareTo(a));
    final result = <NoteSummary>[];
    for (final date in files.take(max)) {
      final file = File(p.join(notesDir.path, '$date.md'));
      String raw = '';
      try {
        raw = await file.readAsString();
      } catch (_) {
        continue;
      }
      var preview = '';
      for (final line in raw.split('\n')) {
        final trimmed = line.trim();
        if (trimmed.isEmpty || trimmed.startsWith('#')) continue;
        preview = trimmed.replaceFirst(RegExp(r'^- \[[0-9:]+\]\s*'), '');
        break;
      }
      if (preview.length > 140) preview = '${preview.substring(0, 140)}…';
      result.add(
        NoteSummary(
          date: date,
          file: 'notes/$date.md',
          preview: preview,
          charCount: raw.length,
        ),
      );
    }
    return result;
  }

  /// Append a Markdown checklist reminder to REMINDERS.md. A structured due
  /// value (`YYYY-MM-DD HH:MM`, optional leading @) gets a due suffix that
  /// drives due alerts; any other label is kept as `(due: ...)`.
  Future<ReminderWriteResult> appendReminder(String task, {String? due}) async {
    final cleanTask = task.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (cleanTask.isEmpty) {
      throw const NotebookException('Reminder text is empty.');
    }
    var dueSuffix = '';
    final trimmedDue = due?.trim() ?? '';
    if (trimmedDue.isNotEmpty) {
      final cleanDue = trimmedDue.replaceFirst(RegExp(r'^@'), '').trim();
      if (RegExp(r'^\d{4}-\d{2}-\d{2}\s+\d{2}:\d{2}$').hasMatch(cleanDue)) {
        final parsed = _parseReminderTimestamp(cleanDue);
        if (parsed == null) {
          throw NotebookException(
            'Invalid due time "$trimmedDue". Use YYYY-MM-DD HH:MM.',
          );
        }
        dueSuffix = ' @${_formatReminderDue(parsed)}';
      } else {
        dueSuffix = ' (due: $trimmedDue)';
      }
    }
    final line = '- [ ] $cleanTask$dueSuffix';
    final root = await _root();
    final file = File(p.join(root.path, 'REMINDERS.md'));
    final existing = await file.exists() ? await file.readAsString() : '';
    final prefix = existing.trim().isEmpty
        ? '# Reminders\n\n'
        : (existing.endsWith('\n') ? existing : '$existing\n');
    await file.writeAsString('$prefix$line\n', flush: true);
    return ReminderWriteResult(file: 'REMINDERS.md', entry: line);
  }

  Future<String> _readRemindersText() async {
    final root = await _root();
    final file = File(p.join(root.path, 'REMINDERS.md'));
    return await file.exists() ? await file.readAsString() : '';
  }

  /// Raw REMINDERS.md content (empty when the file does not exist yet).
  Future<String> readRemindersDocument() => _readRemindersText();

  Future<void> _writeRemindersLines(List<String> lines) async {
    final root = await _root();
    final file = File(p.join(root.path, 'REMINDERS.md'));
    final content = _serializeReminderLines(lines);
    if (content.isEmpty) {
      if (await file.exists()) await file.delete();
      return;
    }
    final temp = File(p.join(root.path, '.REMINDERS.md.tmp'));
    await temp.writeAsString(content, flush: true);
    await temp.rename(file.path);
  }

  /// All checklist reminders, active first and soonest due first.
  Future<List<NotebookReminder>> listReminders() async {
    final reminders = parseNotebookReminders(await _readRemindersText());
    reminders.sort((a, b) {
      if (a.done != b.done) return a.done ? 1 : -1;
      final aDue = a.dueAt;
      final bDue = b.dueAt;
      if (aDue != null && bDue != null) {
        final byDue = aDue.compareTo(bDue);
        if (byDue != 0) return byDue;
      } else if (aDue != null) {
        return -1;
      } else if (bDue != null) {
        return 1;
      }
      return a.lineIndex.compareTo(b.lineIndex);
    });
    return reminders;
  }

  /// Mark a uniquely matched reminder done or not done.
  Future<ReminderMutationResult> setReminderCompleted(
    String query, {
    bool done = true,
  }) async {
    final lines = (await _readRemindersText()).split('\n');
    final resolution = _resolveReminderLine(
      lines,
      query,
      checklistOnly: true,
      preferredDone: !done,
    );
    if (resolution.kind == 0) {
      return const ReminderMutationResult(
        status: ReminderMutationStatus.notFound,
        file: 'REMINDERS.md',
      );
    }
    if (resolution.kind == 2) {
      return ReminderMutationResult(
        status: ReminderMutationStatus.ambiguous,
        file: 'REMINDERS.md',
        matches: resolution.matches
            .map((entry) => entry.rawLine.trim())
            .toList(growable: false),
      );
    }
    final target = resolution.match!;
    if (target.checked == done) {
      return ReminderMutationResult(
        status: ReminderMutationStatus.unchanged,
        file: 'REMINDERS.md',
        entry: target.rawLine.trim(),
      );
    }
    final updated = target.rawLine.replaceFirstMapped(
      RegExp(r'^(\s*-\s*\[)[ xX](\]\s+)'),
      (match) => '${match.group(1)}${done ? 'x' : ' '}${match.group(2)}',
    );
    lines[target.index] = updated;
    await _writeRemindersLines(lines);
    return ReminderMutationResult(
      status: ReminderMutationStatus.updated,
      file: 'REMINDERS.md',
      entry: updated.trim(),
    );
  }

  /// Push one active reminder forward by [minutes] from max(now, due time).
  Future<ReminderMutationResult> snoozeReminder(
    String query, {
    int minutes = 15,
    DateTime? now,
  }) async {
    final refNow = now ?? _now();
    final clamped = minutes.clamp(1, maxReminderSnoozeMinutes).toInt();
    final lines = (await _readRemindersText()).split('\n');
    final resolution = _resolveReminderLine(
      lines,
      query,
      checklistOnly: true,
      activeOnly: true,
    );
    if (resolution.kind == 0) {
      return const ReminderMutationResult(
        status: ReminderMutationStatus.notFound,
        file: 'REMINDERS.md',
      );
    }
    if (resolution.kind == 2) {
      return ReminderMutationResult(
        status: ReminderMutationStatus.ambiguous,
        file: 'REMINDERS.md',
        matches: resolution.matches
            .map((entry) => entry.rawLine.trim())
            .toList(growable: false),
      );
    }
    final target = resolution.match!;
    final prefixMatch = _reminderPrefixPattern.firstMatch(target.rawLine);
    final prefix = prefixMatch?.group(0) ?? '- [ ] ';
    final body = target.rawLine.substring(prefix.length);
    final parsedList = parseNotebookReminders(target.rawLine);
    final existingDue = parsedList.isNotEmpty ? parsedList.first.dueAt : null;
    final base = existingDue != null && existingDue.isAfter(refNow)
        ? existingDue
        : refNow;
    final next = base.add(Duration(minutes: clamped));
    final newBody = _stripReminderDueSuffix(body);
    final updated = '$prefix$newBody @${_formatReminderDue(next)}';
    lines[target.index] = updated;
    await _writeRemindersLines(lines);
    return ReminderMutationResult(
      status: ReminderMutationStatus.snoozed,
      file: 'REMINDERS.md',
      entry: updated.trim(),
      dueLabel: _formatReminderDue(next),
    );
  }

  /// Remove a uniquely matched reminder line. Ambiguous matches are reported
  /// without changing the file.
  Future<ReminderMutationResult> removeReminder(String query) async {
    final lines = (await _readRemindersText()).split('\n');
    final resolution = _resolveReminderLine(lines, query, checklistOnly: false);
    if (resolution.kind == 0) {
      return const ReminderMutationResult(
        status: ReminderMutationStatus.notFound,
        file: 'REMINDERS.md',
      );
    }
    if (resolution.kind == 2) {
      return ReminderMutationResult(
        status: ReminderMutationStatus.ambiguous,
        file: 'REMINDERS.md',
        matches: resolution.matches
            .map((entry) => entry.rawLine.trim())
            .toList(growable: false),
      );
    }
    final target = resolution.match!;
    final removed = target.rawLine.trim();
    lines.removeAt(target.index);
    await _writeRemindersLines(lines);
    return ReminderMutationResult(
      status: ReminderMutationStatus.removed,
      file: 'REMINDERS.md',
      entry: removed,
    );
  }

  Future<int> clearCompletedReminders() async {
    final lines = (await _readRemindersText()).split('\n');
    final remaining = <String>[];
    var removed = 0;
    for (final line in lines) {
      if (RegExp(r'^\s*-\s*\[[xX]\](?:\s+.*)?$').hasMatch(line)) {
        removed++;
      } else {
        remaining.add(line);
      }
    }
    if (removed > 0) await _writeRemindersLines(remaining);
    return removed;
  }

  Future<List<NotebookReminder>> dueReminders([DateTime? now]) async {
    final refNow = now ?? _now();
    return (await listReminders())
        .where((reminder) => reminder.isDue(refNow))
        .toList(growable: false);
  }

  /// Return due reminders that have not been announced yet, and remember
  /// them in `.reminder-state.json` so the same due alert fires once.
  Future<List<NotebookReminder>> takeNewlyDueReminders(DateTime now) async {
    final root = await _root();
    final stateFile = File(p.join(root.path, '.reminder-state.json'));
    final state = <String, dynamic>{};
    if (await stateFile.exists()) {
      try {
        final decoded = jsonDecode(await stateFile.readAsString());
        if (decoded is Map<String, dynamic>) {
          for (final entry in decoded.entries) {
            if (entry.value is String) state[entry.key] = entry.value;
          }
        }
      } catch (_) {
        // A corrupt notification state should not suppress reminders.
      }
    }
    final due = await dueReminders(now);
    final fresh = <NotebookReminder>[];
    final nextState = <String, dynamic>{};
    for (final reminder in due) {
      final key = reminder.notifiedKey;
      if (!state.containsKey(key)) fresh.add(reminder);
      nextState[key] = state[key] ?? now.toIso8601String();
    }
    final encoded = jsonEncode(nextState);
    final previous = await stateFile.exists()
        ? await stateFile.readAsString()
        : '';
    if (encoded != previous) {
      if (nextState.isEmpty) {
        if (await stateFile.exists()) await stateFile.delete();
      } else {
        await stateFile.writeAsString(encoded, flush: true);
      }
    }
    return fresh;
  }

  /// Open reminders block for the chat system prompt.
  Future<String> remindersPrompt({DateTime? now}) async {
    final refNow = now ?? _now();
    final active = (await listReminders())
        .where((reminder) => !reminder.done)
        .toList(growable: false);
    if (active.isEmpty) return '';
    final buffer = StringBuffer()
      ..writeln('## Reminders (REMINDERS.md)')
      ..writeln(
        'Use add_reminder (with a due time when the user gives one), '
        'complete_reminder, snooze_reminder, or remove_reminder to manage '
        'these. If a tool reports an ambiguous match, ask which reminder the '
        'user means instead of guessing.',
      );
    for (final reminder in active.take(20)) {
      final dueText = reminder.dueAt == null
          ? ''
          : ' (due ${reminder.dueLabel}'
                '${reminder.isDue(refNow) ? ', overdue' : ''})';
      buffer.writeln('- ${reminder.task}$dueText');
    }
    if (active.length > 20) {
      buffer.writeln('...and ${active.length - 20} more open reminders.');
    }
    return buffer.toString().trim();
  }

  Future<List<NotebookSkill>> listSkills() async {
    final root = await _root();
    final skillsDir = await _skillsDirectory(root);
    final result = <NotebookSkill>[];
    await for (final entity in skillsDir.list(followLinks: false)) {
      if (entity is! Directory) continue;
      final slug = p.basename(entity.path);
      if (!_slugPattern.hasMatch(slug) || slug.length > 64) continue;
      final file = File(p.join(entity.path, 'SKILL.md'));
      if (!await file.exists()) continue;
      try {
        final parsed = parseNotebookSkill(
          await file.readAsString(),
          fallbackName: slug,
        );
        if (parsed != null) result.add(parsed);
      } catch (_) {
        // Ignore unreadable or malformed skill files.
      }
    }
    result.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return result;
  }

  Future<NotebookSkill?> loadSkill(String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty ||
        trimmed.contains('/') ||
        trimmed.contains(r'\') ||
        trimmed.contains('..')) {
      return null;
    }
    final needle = trimmed.toLowerCase();
    final skills = await listSkills();
    for (final skill in skills) {
      if (skill.name.toLowerCase() == needle ||
          skill.slug.toLowerCase() == needle) {
        return skill.copyWith(body: _capSkillBody(skill.body));
      }
    }
    return null;
  }

  Future<NotebookSkill> saveSkill({
    String? slug,
    required String name,
    required String description,
    required String body,
  }) async {
    final cleanName = name.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (cleanName.isEmpty) {
      throw const NotebookException('Skill name is required.');
    }
    final cleanDescription = description.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (cleanDescription.isEmpty) {
      throw const NotebookException('Skill description is required.');
    }
    if (cleanDescription.length > maxSkillDescriptionChars) {
      throw const NotebookException(
        'Skill description must be $maxSkillDescriptionChars characters or fewer.',
      );
    }
    final cleanBody = body.replaceAll('\r\n', '\n').trim();
    if (cleanBody.isEmpty) {
      throw const NotebookException('Skill instructions are required.');
    }
    if (cleanBody.length > maxSkillBodyChars) {
      throw const NotebookException(
        'Skill instructions must be $maxSkillBodyChars characters or fewer.',
      );
    }

    String targetSlug;
    if (slug != null && slug.trim().isNotEmpty) {
      final requested = slug.trim();
      if (!_slugPattern.hasMatch(requested) || requested.length > 64) {
        throw const NotebookException('Invalid skill folder name.');
      }
      targetSlug = requested;
    } else {
      final normalized = normalizeNotebookSlug(cleanName);
      if (normalized == null) {
        throw const NotebookException(
          'Skill name must contain at least one letter or number.',
        );
      }
      targetSlug = normalized;
    }

    final root = await _root();
    final skillsDir = await _skillsDirectory(root);
    final dir = Directory(p.join(skillsDir.path, targetSlug));
    if (!await dir.exists()) await dir.create(recursive: true);
    final file = File(p.join(dir.path, 'SKILL.md'));
    final frontmatter =
        '---\n'
        'name: ${cleanName.replaceAll(RegExp(r'\s+'), ' ')}\n'
        'description: $cleanDescription\n'
        '---\n\n';
    final temp = File(p.join(dir.path, '.SKILL.md.tmp'));
    await temp.writeAsString('$frontmatter$cleanBody\n', flush: true);
    await temp.rename(file.path);
    return NotebookSkill(
      slug: targetSlug,
      name: cleanName,
      description: cleanDescription,
      body: cleanBody,
    );
  }

  /// Replace one unique occurrence of [oldText] in an existing skill's body.
  /// Throws [NotebookException] when the skill is missing or [oldText] does
  /// not occur exactly once, so a model never silently patches the wrong line.
  Future<NotebookSkill> patchSkill({
    required String name,
    required String oldText,
    required String newText,
    String? description,
  }) async {
    final existing = await loadSkill(name);
    if (existing == null) {
      throw const NotebookException(
        'That skill does not exist yet. Use create or save_skill first.',
      );
    }
    if (oldText.isEmpty) {
      throw const NotebookException(
        'old_text must not be empty for a skill patch.',
      );
    }
    final first = existing.body.indexOf(oldText);
    if (first < 0) {
      throw const NotebookException(
        'old_text was not found in the skill. Call load_skill to read the '
        'exact current text, then retry with an exact quote.',
      );
    }
    if (existing.body.indexOf(oldText, first + oldText.length) >= 0) {
      throw const NotebookException(
        'old_text matches more than one place in the skill. Include more '
        'surrounding context so it is unique.',
      );
    }
    final updated =
        existing.body.substring(0, first) +
        newText +
        existing.body.substring(first + oldText.length);
    return saveSkill(
      slug: existing.slug,
      name: existing.name,
      description: (description == null || description.trim().isEmpty)
          ? existing.description
          : description,
      body: updated,
    );
  }

  Future<void> deleteSkill(String slug) async {
    final clean = slug.trim();
    if (!_slugPattern.hasMatch(clean) || clean.length > 64) {
      throw const NotebookException('Invalid skill folder name.');
    }
    final root = await _root();
    final dir = Directory(p.join(root.path, 'skills', clean));
    if (await dir.exists()) await dir.delete(recursive: true);
  }

  /// Ranked keyword search across daily notes and skills. Chat history has
  /// its own search_chat_history built-in tool.
  Future<List<NotebookSearchMatch>> searchNotes(
    String query, {
    int limit = 30,
  }) async {
    final needle = query.trim().toLowerCase();
    if (needle.isEmpty) {
      throw const NotebookException('Search query is empty.');
    }
    final max = limit.clamp(1, maxNotebookSearchResults);
    final matches = <NotebookSearchMatch>[];
    final root = await _root();
    final notesDir = await _notesDirectory(root);
    final noteFiles = <File>[];
    await for (final entity in notesDir.list(followLinks: false)) {
      if (entity is! File) continue;
      final name = p.basename(entity.path);
      if (!name.endsWith('.md')) continue;
      if (!_isValidDate(name.substring(0, name.length - 3))) continue;
      noteFiles.add(entity);
    }
    noteFiles.sort((a, b) => b.path.compareTo(a.path));
    for (final file in noteFiles) {
      if (matches.length >= max) break;
      final lines = (await file.readAsString()).split('\n');
      for (var i = 0; i < lines.length; i++) {
        if (!lines[i].toLowerCase().contains(needle)) continue;
        matches.add(
          NotebookSearchMatch(
            file: 'notes/${p.basename(file.path)}',
            line: i + 1,
            text: lines[i].trim(),
          ),
        );
        if (matches.length >= max) break;
      }
    }
    final remindersFile = File(p.join(root.path, 'REMINDERS.md'));
    if (matches.length < max && await remindersFile.exists()) {
      final reminderLines = (await remindersFile.readAsString()).split('\n');
      for (var i = 0; i < reminderLines.length; i++) {
        if (!reminderLines[i].toLowerCase().contains(needle)) continue;
        matches.add(
          NotebookSearchMatch(
            file: 'REMINDERS.md',
            line: i + 1,
            text: reminderLines[i].trim(),
          ),
        );
        if (matches.length >= max) break;
      }
    }
    for (final skill in await listSkills()) {
      if (matches.length >= max) break;
      final haystack = '${skill.name} ${skill.description}'.toLowerCase();
      if (!haystack.contains(needle)) continue;
      matches.add(
        NotebookSearchMatch(
          file: 'skill/${skill.name}',
          line: 0,
          text: skill.description,
        ),
      );
    }
    return matches;
  }

  /// Catalog appended to the chat system prompt when skills exist.
  Future<String> skillCatalogPrompt() async {
    final skills = await listSkills();
    if (skills.isEmpty) return '';
    final buffer = StringBuffer()
      ..writeln('## Skills (on demand)')
      ..writeln(
        'Call `load_skill` with a skill name only when the task matches:',
      );
    for (final skill in skills) {
      final description = skill.description.length > maxSkillDescriptionChars
          ? '${skill.description.substring(0, maxSkillDescriptionChars - 3).trimRight()}…'
          : skill.description;
      buffer.writeln('- ${skill.name}: $description');
    }
    return buffer.toString().trim();
  }

  Future<Map<String, SkillUsage>> skillUsage() async {
    try {
      final root = await _root();
      final file = File(p.join(root.path, 'skills', '.skill_usage.json'));
      if (!await file.exists()) return const {};
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return const {};
      final result = <String, SkillUsage>{};
      for (final entry in decoded.entries) {
        final key = entry.key.toString();
        final raw = entry.value;
        if (raw is! Map) continue;
        final uses = raw['uses'] is num
            ? (raw['uses'] as num).toInt()
            : int.tryParse(raw['uses']?.toString() ?? '') ?? 0;
        final last = raw['lastUsed'] == null
            ? null
            : DateTime.tryParse(raw['lastUsed'].toString());
        result[key] = SkillUsage(uses: uses, lastUsed: last);
      }
      return result;
    } catch (_) {
      return const {};
    }
  }

  /// Record that the model loaded a skill. Powers the skill curator.
  Future<void> recordSkillUse(String slug, {DateTime? at}) async {
    final clean = slug.trim();
    if (clean.isEmpty) return;
    final usage = Map<String, SkillUsage>.from(await skillUsage());
    final previous = usage[clean];
    usage[clean] = SkillUsage(
      uses: (previous?.uses ?? 0) + 1,
      lastUsed: at ?? _now(),
    );
    try {
      final root = await _root();
      final dir = await _skillsDirectory(root);
      final file = File(p.join(dir.path, '.skill_usage.json'));
      final temp = File(p.join(dir.path, '.skill_usage.json.tmp'));
      await temp.writeAsString(
        jsonEncode({for (final e in usage.entries) e.key: e.value.toJson()}),
        flush: true,
      );
      await temp.rename(file.path);
    } catch (_) {
      // Usage stats are advisory; never fail a skill load over them.
    }
  }

  /// Flag skills that have gone unused/stale and pairs with near-duplicate
  /// names or descriptions. Advisory only — nothing is changed or deleted.
  Future<List<SkillCuratorSuggestion>> curateSkills({DateTime? now}) async {
    final skills = await listSkills();
    if (skills.isEmpty) return const [];
    final usage = await skillUsage();
    final at = now ?? _now();
    final root = await _root();
    final result = <SkillCuratorSuggestion>[];
    for (final skill in skills) {
      final stats = usage[skill.slug];
      DateTime? modified;
      try {
        final file = File(p.join(root.path, 'skills', skill.slug, 'SKILL.md'));
        if (await file.exists()) modified = (await file.stat()).modified;
      } catch (_) {}
      final last = stats?.lastUsed ?? modified;
      final days = last == null ? 0 : at.difference(last).inDays;
      if ((stats == null || stats.uses == 0) && days >= 30) {
        result.add(
          SkillCuratorSuggestion(
            kind: 'unused',
            title: skill.name,
            detail:
                'Never loaded in $days days. Consider deleting or updating it.',
          ),
        );
      } else if (stats != null && stats.uses > 0 && days >= 90) {
        result.add(
          SkillCuratorSuggestion(
            kind: 'stale',
            title: skill.name,
            detail: 'Last used $days days ago (${stats.uses} total uses).',
          ),
        );
      }
    }

    const stop = {
      'this',
      'that',
      'with',
      'from',
      'into',
      'when',
      'then',
      'they',
      'them',
      'have',
      'will',
      'your',
      'about',
      'using',
      'make',
      'more',
      'over',
      'and',
      'the',
      'for',
      'you',
      'are',
      'not',
      'can',
      'all',
      'any',
      'use',
      'uses',
      'how',
      'what',
      'skill',
      'skills',
      'steps',
      'task',
      'tasks',
      'should',
      'each',
      'their',
      'before',
      'after',
      'every',
      'daily',
    };
    Set<String> tokens(NotebookSkill skill) =>
        '${skill.name} ${skill.description}'
            .toLowerCase()
            .split(RegExp(r'[^a-z0-9]+'))
            .where((word) => word.length >= 4 && !stop.contains(word))
            .toSet();
    for (var i = 0; i < skills.length; i++) {
      final a = tokens(skills[i]);
      if (a.isEmpty) continue;
      for (var j = i + 1; j < skills.length; j++) {
        final b = tokens(skills[j]);
        if (b.isEmpty) continue;
        final shared = a.intersection(b);
        if (shared.length < 2) continue;
        final union = a.union(b).length;
        final score = shared.length / union;
        if (score >= 0.4) {
          result.add(
            SkillCuratorSuggestion(
              kind: 'overlap',
              title: '${skills[i].name} ↔ ${skills[j].name}',
              detail:
                  'Descriptions share ${shared.take(5).join(', ')}. Consider '
                  'merging or sharpening when each applies.',
            ),
          );
        }
      }
    }
    return result;
  }

  static String _capSkillBody(String body) {
    if (body.length <= maxSkillBodyChars) return body;
    return '${body.substring(0, maxSkillBodyChars).trimRight()}\n\n'
        '[Truncated: skill body exceeded $maxSkillBodyChars character limit.]';
  }
}

/// Parse a SKILL.md file with simple YAML frontmatter (name + description).
NotebookSkill? parseNotebookSkill(
  String rawContent, {
  required String fallbackName,
}) {
  final normalized = rawContent.replaceAll('\r\n', '\n');
  if (!normalized.startsWith('---\n')) return null;
  final endIdx = normalized.indexOf('\n---', 4);
  if (endIdx == -1) return null;
  final afterClose = normalized.substring(endIdx + 4);
  if (afterClose.isNotEmpty && !afterClose.startsWith('\n')) return null;
  final frontmatter = normalized.substring(4, endIdx);
  final body = afterClose.replaceFirst(RegExp(r'^\n+'), '').trim();

  var name = '';
  var description = '';
  final lines = frontmatter.split('\n');
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    final match = RegExp(r'^([a-zA-Z0-9_-]+)\s*:\s*(.*)$').firstMatch(line);
    if (match == null) continue;
    final key = match.group(1)!.toLowerCase();
    final rawValue = match.group(2)!.trim();
    if (rawValue == '|' || rawValue == '>') {
      final block = <String>[];
      while (i + 1 < lines.length &&
          RegExp(r'^[ \t]+').hasMatch(lines[i + 1])) {
        i++;
        block.add(lines[i].trim());
      }
      final joined = block.join(' ').trim();
      if (key == 'name' && name.isEmpty) name = joined;
      if (key == 'description' && description.isEmpty) description = joined;
      continue;
    }
    final value = _unquoteYamlValue(rawValue);
    if (key == 'name' && name.isEmpty) name = value;
    if (key == 'description' && description.isEmpty) description = value;
  }
  final resolvedName = name.isNotEmpty ? name : fallbackName.trim();
  if (resolvedName.isEmpty || description.isEmpty) return null;
  return NotebookSkill(
    slug: fallbackName.trim().toLowerCase(),
    name: resolvedName,
    description: description,
    body: body,
  );
}

String _unquoteYamlValue(String raw) {
  final trimmed = raw.trim();
  if (trimmed.length >= 2) {
    final first = trimmed[0];
    final last = trimmed[trimmed.length - 1];
    if ((first == '"' && last == '"') || (first == "'" && last == "'")) {
      return trimmed.substring(1, trimmed.length - 1).trim();
    }
  }
  return trimmed;
}

/// Starter skills adapted from My Marimo's skills.example templates.
const starterNotebookSkills = <NotebookSkill>[
  NotebookSkill(
    slug: 'daily-review',
    name: 'daily-review',
    description: 'Guide a short end-of-day wrap-up across today\'s notes.',
    body: '''# Daily Review

1. Read today's daily note with `read_notes` (`target: "today"`).
2. Summarize what was finished today in 2-4 plain bullets.
3. List open loose ends from the note.
4. Ask if any unfinished item should be captured for tomorrow, and offer to save a concise wrap-up with `jot_note`.''',
  ),
  NotebookSkill(
    slug: 'meeting-notes',
    name: 'meeting-notes',
    description:
        'Turn raw meeting scratchpad text into decisions and action items.',
    body: '''# Meeting Notes

When the user pastes rough meeting notes or asks to structure a meeting:
1. Extract 3 concise sections: **Summary**, **Decisions**, and **Action items** (with owner and date if mentioned).
2. Ask before saving the summary to today's note with `jot_note`.
3. Keep the tone direct and avoid inventing owners or deadlines that were not stated.''',
  ),
  NotebookSkill(
    slug: 'morning-brief',
    name: 'morning-brief',
    description: 'Build a short morning brief from today\'s note, open reminders, and recent notes.',
    body: '''# Morning Brief

1. Read today's note with `read_notes` (`target: "today"`) and list open reminders with `read_notes` (`target: "reminders"`).
2. If the note is empty, check yesterday's note with `read_notes` and `list_notes` for open loops.
3. Give a brief with three headings: **Top priorities** (up to 3), **Open reminders** (due ones first), and **One thing to remember**.
4. Be concise, do not invent events, and offer to add a reminder when something clearly needs a due time.''',
  ),
  NotebookSkill(
    slug: 'weekly-review',
    name: 'weekly-review',
    description: 'Review the week from recent daily notes: wins, blockers, and next week\'s focus.',
    body: '''# Weekly Review

1. Call `list_notes` and read the last seven daily notes with `read_notes`.
2. Summarize under **Wins**, **What slipped**, and **Patterns or blockers**.
3. Pick up to three priorities for next week and turn each into a concrete first action.
4. Offer to save the review to today's note with `jot_note` and to add reminders for dated commitments with `add_reminder`.''',
  ),
  NotebookSkill(
    slug: 'research-brief',
    name: 'research-brief',
    description: 'Research a question with current sources and return a cited, decision-ready brief.',
    body: '''# Research Brief

When the user asks you to research a topic:
1. Clarify the decision or question in one sentence and note the constraints.
2. Use `web_search` and open the strongest sources; prefer primary sources and current dates.
3. Return: **Bottom line**, **Key evidence** (with inline source URLs), **Tradeoffs or uncertainty**, and **Recommended next step**.
4. Do not fill gaps with guesses. If sources disagree, say so plainly.
5. Offer to save the brief with `jot_note` and to add a follow-up reminder.''',
  ),
  NotebookSkill(
    slug: 'trip-planner',
    name: 'trip-planner',
    description: 'Plan a trip day by day with logistics, open questions, and reminder hooks.',
    body: '''# Trip Planner

1. Collect destination, dates, travelers, budget, pace, and must-do items before planning.
2. Ask only for missing details that block a plan; otherwise state assumptions clearly.
3. Use `web_search` when hours, transport, or current conditions matter, and cite the source.
4. Return a day-by-day outline with a morning, afternoon, and evening anchor, plus a **Before you go** checklist.
5. Never invent exact prices or opening hours. Offer to add reminders for bookings and departure tasks with `add_reminder`.''',
  ),
  NotebookSkill(
    slug: 'decision-log',
    name: 'decision-log',
    description: 'Record an important decision, the options weighed, and when to revisit it.',
    body: '''# Decision Log

When the user makes or debates an important choice:
1. Capture: **Decision**, **Options considered**, **Why this one**, **Risks to watch**, and **When to review**.
2. Separate facts from assumptions and flag anything still unknown.
3. Save the entry to today's note with `jot_note` only after confirming the wording.
4. If the user names a review date, offer to add a reminder with `add_reminder` and a due time.''',
  ),
  NotebookSkill(
    slug: 'study-plan',
    name: 'study-plan',
    description: 'Turn a topic into a realistic study plan with active recall and review reminders.',
    body: '''# Study Plan

1. Ask for the goal, deadline, current level, and daily time available.
2. Break the topic into 4-8 checkpoints from fundamentals to application.
3. For each session include: focus, a short learning activity, and a recall check (questions or flashcards).
4. Keep sessions realistic and schedule review points; use `add_reminder` only if the user wants timed check-ins.
5. Offer to save the plan with `jot_note`. Adjust if the user misses a session instead of shaming them.''',
  ),
];
