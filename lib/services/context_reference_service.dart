import 'dart:async';

/// One `@kind:value` reference found in an outgoing message.
class ContextRef {
  const ContextRef({required this.kind, required this.value});

  /// `url`, `note`, `skill`, or `chat`.
  final String kind;
  final String value;

  String get label => '@$kind:$value';
}

final RegExp _contextRefPattern = RegExp(
  r'''@(url|note|skill|chat):(?:"([^"]*)"|'([^']*)'|([^\s]+))''',
  caseSensitive: false,
);

const int _maxContextRefs = 8;

String _stripTrailingPunctuation(String value) {
  var end = value.length;
  while (end > 0) {
    final ch = value[end - 1];
    if (ch == ',' || ch == ';' || ch == '!' || ch == '?' || ch == '.') {
      end--;
    } else {
      break;
    }
  }
  return value.substring(0, end);
}

/// Find `@url:`, `@note:`, `@skill:`, and `@chat:` references in [text].
///
/// Quoted values keep inner spaces; unquoted values stop at whitespace.
/// Duplicates are removed preserving first-seen order, capped at 8 refs.
List<ContextRef> findContextReferences(String text) {
  final refs = <ContextRef>[];
  final seen = <String>{};
  for (final match in _contextRefPattern.allMatches(text)) {
    final kind = match.group(1)!.toLowerCase();
    final raw = (match.group(2) ?? match.group(3) ?? match.group(4) ?? '')
        .trim();
    final cleaned = _stripTrailingPunctuation(raw).trim();
    if (cleaned.isEmpty) continue;
    final key = '$kind\u0000$cleaned';
    if (!seen.add(key)) continue;
    refs.add(ContextRef(kind: kind, value: cleaned));
    if (refs.length >= _maxContextRefs) break;
  }
  return refs;
}

/// Outcome of [ContextReferenceExpander.expand].
class ContextExpansionResult {
  const ContextExpansionResult({
    required this.expandedMessage,
    required this.refCount,
    required this.warnings,
    required this.blocked,
  });

  final String expandedMessage;
  final int refCount;
  final List<String> warnings;
  final bool blocked;
}

String _describeError(Object error) {
  final text = error.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
  if (text.length <= 160) return text;
  return '${text.substring(0, 160)}…';
}

/// Expands `@kind:value` references into an appended Markdown context block.
class ContextReferenceExpander {
  ContextReferenceExpander({
    this.fetchUrlText,
    this.loadNote,
    this.loadSkillBody,
    this.searchChatContext,
    this.maxCharsPerRef = 24000,
    this.softCapChars = 60000,
    this.hardCapChars = 120000,
  });

  final Future<String> Function(String url)? fetchUrlText;
  final Future<String?> Function(String query)? loadNote;
  final Future<String?> Function(String query)? loadSkillBody;
  final Future<String> Function(String query)? searchChatContext;
  final int maxCharsPerRef;
  final int softCapChars;
  final int hardCapChars;

  static const Duration _timeout = Duration(seconds: 15);

  Future<String?> _loadBody(ContextRef ref, List<String> warnings) async {
    try {
      String? value;
      switch (ref.kind) {
        case 'url':
          final fetch = fetchUrlText;
          if (fetch == null) {
            warnings.add('@url: fetching is unavailable.');
            return null;
          }
          value = await fetch(ref.value).timeout(_timeout);
        case 'note':
          final load = loadNote;
          if (load == null) {
            warnings.add('@note: loading is unavailable.');
            return null;
          }
          value = await load(ref.value).timeout(_timeout);
        case 'skill':
          final load = loadSkillBody;
          if (load == null) {
            warnings.add('@skill: loading is unavailable.');
            return null;
          }
          value = await load(ref.value).timeout(_timeout);
        case 'chat':
          final search = searchChatContext;
          if (search == null) {
            warnings.add('@chat: lookup is unavailable.');
            return null;
          }
          value = await search(ref.value).timeout(_timeout);
        default:
          warnings.add('${ref.label} is unavailable.');
          return null;
      }
      final body = value?.trim() ?? '';
      if (body.isEmpty) {
        warnings.add('No content found for ${ref.label}.');
        return null;
      }
      return body;
    } on TimeoutException {
      warnings.add('Could not load ${ref.label}: timed out.');
      return null;
    } catch (error) {
      warnings.add('Could not load ${ref.label}: ${_describeError(error)}');
      return null;
    }
  }

  Future<ContextExpansionResult> expand(String message) async {
    final refs = findContextReferences(message);
    if (refs.isEmpty) {
      return ContextExpansionResult(
        expandedMessage: message,
        refCount: 0,
        warnings: const [],
        blocked: false,
      );
    }

    final warnings = <String>[];
    final sections = <String>[];
    var usedBodyChars = 0;

    for (final ref in refs) {
      final body = await _loadBody(ref, warnings);
      if (body == null) continue;

      var clipped = body;
      if (clipped.length > maxCharsPerRef) {
        clipped = '${clipped.substring(0, maxCharsPerRef)}\n… [truncated]';
      }

      if (usedBodyChars + clipped.length > hardCapChars) {
        warnings.add(
          'Context references exceeded the hard size cap; sent your message without inline expansion.',
        );
        return ContextExpansionResult(
          expandedMessage: message,
          refCount: 0,
          warnings: warnings,
          blocked: true,
        );
      }

      usedBodyChars += clipped.length;
      sections.add('### ${ref.label}\n$clipped');
    }

    if (sections.isEmpty) {
      return ContextExpansionResult(
        expandedMessage: message,
        refCount: 0,
        warnings: warnings,
        blocked: false,
      );
    }

    if (usedBodyChars > softCapChars) {
      warnings.add('Expanded context is large ($usedBodyChars chars).');
    }

    final expanded =
        '$message\n\n--- Attached Context ---\n\n${sections.join('\n\n')}';
    return ContextExpansionResult(
      expandedMessage: expanded,
      refCount: sections.length,
      warnings: warnings,
      blocked: false,
    );
  }
}
