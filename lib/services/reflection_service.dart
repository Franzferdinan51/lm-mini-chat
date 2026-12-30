import 'dart:convert';

class ReflectionException implements Exception {
  const ReflectionException(this.message);

  final String message;

  @override
  String toString() => message;
}

class ReflectionSaveResult {
  const ReflectionSaveResult({
    required this.file,
    required this.memoryAdded,
    required this.profileAdded,
    this.warning,
  });

  final String file;
  final int memoryAdded;
  final int profileAdded;
  final String? warning;
}

/// One visible chat turn supplied to the reflector.
class ReflectionMessage {
  const ReflectionMessage({required this.role, required this.content});

  final String role;
  final String content;
}

/// What Reflect & Save proposes: daily-note summary bullets plus optional
/// durable memory facts and user-profile cues to add after the user confirms.
class ReflectionProposal {
  const ReflectionProposal({
    required this.summary,
    required this.memoryFacts,
    required this.profileCues,
    this.usedFallback = false,
  });

  final List<String> summary;
  final List<String> memoryFacts;
  final List<String> profileCues;
  final bool usedFallback;

  bool get isEmpty =>
      summary.isEmpty && memoryFacts.isEmpty && profileCues.isEmpty;
}

const int maxReflectionSummaryItems = 4;
const int maxReflectionMemoryItems = 3;
const int maxReflectionProfileItems = 2;
const int maxReflectionTranscriptChars = 12000;

/// System prompt for the reflection pass. Mirrors My Marimo's `turn_based`
/// reflection extraction: one compact JSON object, no prose around it.
const String reflectionSystemPrompt =
    'You write a short, honest end-of-chat reflection. Return ONLY a JSON '
    'object with exactly these keys:\n'
    '{"dailySummary":["..."],"memoryFacts":["..."],"voiceCues":["..."]}\n'
    'Rules:\n'
    '- dailySummary: 1-4 plain bullets summarizing what was discussed, '
    'decided, or finished. No fluff.\n'
    '- memoryFacts: 0-3 durable facts about the user, projects, preferences, '
    'or decisions worth remembering across chats. Empty list if none.\n'
    '- voiceCues: 0-2 durable notes about how the user likes to communicate '
    '(tone, length, language). Empty list if none.\n'
    '- Never invent details. Skip anything already in the existing memory '
    'or profile. Keep each item under 200 characters. No markdown fences.';

/// Build the single user message containing the transcript and existing
/// durable notes so the model can avoid duplicates.
String buildReflectionUserPrompt({
  required List<ReflectionMessage> messages,
  String existingMemory = '',
  String existingProfile = '',
}) {
  final transcript = StringBuffer();
  final recent = messages.length > 30
      ? messages.sublist(messages.length - 30)
      : messages;
  for (final message in recent) {
    final role = message.role.trim().toLowerCase() == 'assistant'
        ? 'ASSISTANT'
        : 'USER';
    var content = message.content.trim();
    if (content.isEmpty) continue;
    if (content.length > 900) content = '${content.substring(0, 900)}…';
    transcript
      ..writeln('$role: $content')
      ..writeln();
  }
  var body = transcript.toString().trim();
  if (body.length > maxReflectionTranscriptChars) {
    body = body.substring(body.length - maxReflectionTranscriptChars);
    final firstNewline = body.indexOf('\n');
    if (firstNewline > 0) body = body.substring(firstNewline + 1);
  }
  final buffer = StringBuffer()
    ..writeln('Existing memory (do not repeat):')
    ..writeln(existingMemory.trim().isEmpty ? '(empty)' : existingMemory.trim())
    ..writeln()
    ..writeln('Existing user profile (do not repeat):')
    ..writeln(
      existingProfile.trim().isEmpty ? '(empty)' : existingProfile.trim(),
    )
    ..writeln()
    ..writeln('Chat transcript:')
    ..write(body);
  return buffer.toString();
}

/// Parse the model's JSON reflection. Returns null when the reply is not a
/// usable JSON object with at least one summary item.
ReflectionProposal? parseReflectionResponse(
  String raw, {
  String existingMemory = '',
  String existingProfile = '',
}) {
  var cleaned = raw.replaceAll(RegExp(r'<think>[\s\S]*?</think>'), '').trim();
  cleaned = cleaned
      .replaceFirst(RegExp(r'^```(?:json)?\s*', caseSensitive: false), '')
      .replaceFirst(RegExp(r'\s*```$'), '')
      .trim();
  final first = cleaned.indexOf('{');
  final last = cleaned.lastIndexOf('}');
  if (first == -1 || last <= first) return null;
  Object? decoded;
  try {
    decoded = jsonDecode(cleaned.substring(first, last + 1));
  } catch (_) {
    return null;
  }
  if (decoded is! Map) return null;

  List<String> readList(Object? value) {
    if (value is List) {
      return value
          .map((item) => item?.toString() ?? '')
          .map(_cleanReflectionItem)
          .where((item) => item.isNotEmpty && !_isPlaceholder(item))
          .toList(growable: false);
    }
    if (value is String) {
      final item = _cleanReflectionItem(value);
      return item.isEmpty || _isPlaceholder(item) ? const [] : [item];
    }
    return const [];
  }

  final summary = _takeUnique(
    readList(decoded['dailySummary'] ?? decoded['summary']),
    maxReflectionSummaryItems,
  );
  if (summary.isEmpty) return null;
  final memoryFacts = _takeUnique(
    readList(decoded['memoryFacts'] ?? decoded['memory']),
    maxReflectionMemoryItems,
  ).where((item) => !_alreadyPresent(item, existingMemory)).toList();
  final profileCues = _takeUnique(
    readList(decoded['voiceCues'] ?? decoded['profileCues']),
    maxReflectionProfileItems,
  ).where((item) => !_alreadyPresent(item, existingProfile)).toList();
  return ReflectionProposal(
    summary: summary,
    memoryFacts: List.unmodifiable(memoryFacts),
    profileCues: List.unmodifiable(profileCues),
  );
}

String _cleanReflectionItem(String value) {
  var text = value
      .replaceAll(RegExp(r'\s+'), ' ')
      .replaceFirst(RegExp(r'^\s*[-*•]\s*'), '')
      .trim();
  if (text.length > 240) text = '${text.substring(0, 240).trimRight()}…';
  return text;
}

bool _isPlaceholder(String value) {
  final lower = value.toLowerCase();
  return lower == 'none' ||
      lower == 'n/a' ||
      lower == '(none)' ||
      lower == 'no new facts' ||
      lower == 'nothing';
}

List<String> _takeUnique(List<String> items, int max) {
  final seen = <String>{};
  final result = <String>[];
  for (final item in items) {
    final key = item.toLowerCase();
    if (!seen.add(key)) continue;
    result.add(item);
    if (result.length >= max) break;
  }
  return result;
}

bool _alreadyPresent(String item, String existing) {
  final haystack = existing.toLowerCase();
  if (haystack.trim().isEmpty) return false;
  final needle = item.toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();
  if (needle.isEmpty) return true;
  return haystack.contains(needle);
}

/// Local, deterministic wrap-up used when the model is offline, times out, or
/// returns something unparseable. Never invents memory facts.
ReflectionProposal buildDeterministicReflection(
  List<ReflectionMessage> messages,
) {
  final userMessages = messages
      .where(
        (message) =>
            message.role.toLowerCase() == 'user' &&
            message.content.trim().isNotEmpty,
      )
      .map((message) => message.content.trim())
      .toList(growable: false);
  final assistantMessages = messages
      .where(
        (message) =>
            message.role.toLowerCase() == 'assistant' &&
            message.content.trim().isNotEmpty,
      )
      .map((message) => message.content.trim())
      .toList(growable: false);
  if (userMessages.isEmpty && assistantMessages.isEmpty) {
    return const ReflectionProposal(
      summary: [],
      memoryFacts: [],
      profileCues: [],
      usedFallback: true,
    );
  }
  String clip(String value, int max) {
    final clean = value.replaceAll(RegExp(r'\s+'), ' ').trim();
    return clean.length <= max ? clean : '${clean.substring(0, max)}…';
  }

  final summary = <String>[];
  final topic = userMessages.isNotEmpty
      ? clip(userMessages.first, 160)
      : clip(assistantMessages.first, 160);
  summary.add('Conversation topic: $topic');
  final total = messages.length;
  summary.add('Exchanged $total message${total == 1 ? '' : 's'} in this chat.');
  if (assistantMessages.isNotEmpty) {
    final lastReply = clip(assistantMessages.last, 180);
    summary.add('Latest reply: $lastReply');
  }
  return ReflectionProposal(
    summary: summary,
    memoryFacts: const [],
    profileCues: const [],
    usedFallback: true,
  );
}
