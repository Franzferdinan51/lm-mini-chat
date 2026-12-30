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
        if (trimmed.isEmpty || trimmed.startsWith('# ')) continue;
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
];
