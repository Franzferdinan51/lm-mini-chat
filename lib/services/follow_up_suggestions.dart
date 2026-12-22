import 'inference_engine.dart';

/// F13: follow-up suggestion chips.
///
/// After a reply completes, a cheap second pass over the tail of the
/// conversation asks the active model for 2-3 short follow-up messages the
/// user might want to send next. The pass is deliberately user-initiated
/// (a "Suggest follow-ups" affordance in the chat screen): it costs a
/// second generation, so it never fires silently on every reply.
///
/// This file holds the pure pieces — prompt building and reply parsing —
/// so they are testable without an engine. [parseFollowUpSuggestions] is
/// intentionally forgiving: small local models answer in bullets, numbered
/// lists, quoted lines, or with a preamble line, and all of those should
/// still yield clean chips.

/// Build the messages for the suggestion pass from the conversation tail.
///
/// Only the last user/assistant exchange is included (plus the system
/// instruction), which keeps the pass cheap regardless of history length.
List<ChatMessage> buildFollowUpMessages(List<ChatMessage> history) {
  final tail = <ChatMessage>[];
  // Walk backwards collecting the most recent exchange (one user message
  // and the assistant reply to it), then restore reading order.
  var sawAssistant = false;
  for (var i = history.length - 1; i >= 0 && tail.length < 2; i--) {
    final message = history[i];
    if (message.content.trim().isEmpty) continue;
    if (message.role == ChatRole.assistant && !sawAssistant) {
      sawAssistant = true;
      tail.add(message);
    } else if (message.role == ChatRole.user && sawAssistant) {
      tail.add(message);
    }
  }
  final ordered = tail.reversed.toList();
  final buffer = StringBuffer()
    ..writeln(
      'Below is the end of a chat conversation. Suggest exactly 3 short '
      'follow-up messages the USER could send next. Each suggestion must '
      'be one line, under 12 words, written as the user would type it. '
      'Reply with only the 3 suggestions, one per line, no numbering, '
      'no bullets, no explanations.',
    );
  for (final message in ordered) {
    final role = message.role == ChatRole.user ? 'User' : 'Assistant';
    var content = message.content.trim();
    if (content.length > 1200) content = content.substring(0, 1200);
    buffer.writeln('$role: $content');
  }
  return [ChatMessage(role: ChatRole.user, content: buffer.toString())];
}

/// Parse a suggestion-pass reply into at most [max] chip labels.
///
/// Strips list markers (bullets, numbers, dashes), surrounding quotes,
/// and preamble lines (ending in ':' or mentioning "suggestion"), drops
/// blanks, duplicates (case-insensitive), and anything implausibly long
/// for a chip.
List<String> parseFollowUpSuggestions(String raw, {int max = 3}) {
  final out = <String>[];
  final seen = <String>{};
  for (final line in raw.split('\n')) {
    if (out.length >= max) break;
    var text = line.trim();
    if (text.isEmpty) continue;
    // Strip a leading list marker: "- ", "* ", "• ", "1. ", "2) ".
    text = text.replaceFirst(
      RegExp(r'^(?:[-*•·]|\d{1,2}[.)])\s+'),
      '',
    );
    // Strip wrapping quotes.
    if (text.length >= 2 &&
        ((text.startsWith('"') && text.endsWith('"')) ||
            (text.startsWith("'") && text.endsWith("'")))) {
      text = text.substring(1, text.length - 1).trim();
    }
    if (text.isEmpty) continue;
    // Preamble / sign-off lines are not suggestions.
    if (text.endsWith(':')) continue;
    final lower = text.toLowerCase();
    if (lower.startsWith('here are') ||
        lower.startsWith('here is') ||
        lower.contains('follow-up suggestion') ||
        lower.contains('follow up suggestion')) {
      continue;
    }
    // A chip is a short typed message, not a paragraph.
    if (text.length < 3 || text.length > 120) continue;
    if (!seen.add(lower)) continue;
    out.add(text);
  }
  return out;
}
