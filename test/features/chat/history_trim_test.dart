import 'package:flutter_test/flutter_test.dart';
import 'package:lm_mini_chat/features/chat/chat_controller.dart';
import 'package:lm_mini_chat/services/attachment_service.dart';
import 'package:lm_mini_chat/services/inference_engine.dart';

ChatMessage _msg(ChatRole role, String content) =>
    ChatMessage(role: role, content: content);

/// A message whose estimated cost is exactly [tokens] tokens
/// (4 characters per estimated token).
ChatMessage _sized(ChatRole role, int tokens, String marker) =>
    _msg(role, marker.padRight(tokens * 4, 'x'));

void main() {
  group('ChatController.trimHistoryToBudget', () {
    test('returns history unchanged when under budget', () {
      final history = [
        _msg(ChatRole.system, 'Be helpful.'),
        _msg(ChatRole.user, 'hi'),
        _msg(ChatRole.assistant, 'hello'),
        _msg(ChatRole.user, 'next question'),
      ];
      final trimmed =
          ChatController.trimHistoryToBudget(history, budgetTokens: 1000);
      expect(trimmed, same(history));
    });

    test('drops oldest non-system turns first, keeping system and newest',
        () {
      // Each turn costs 100 tokens; budget 350 fits system (10) + 3 turns.
      final history = [
        _sized(ChatRole.system, 10, 'sys'),
        _sized(ChatRole.user, 100, 'u1'),
        _sized(ChatRole.assistant, 100, 'a1'),
        _sized(ChatRole.user, 100, 'u2'),
        _sized(ChatRole.assistant, 100, 'a2'),
        _sized(ChatRole.user, 100, 'u3'),
      ];
      final trimmed =
          ChatController.trimHistoryToBudget(history, budgetTokens: 350);
      expect(
        trimmed.map((m) => m.content.substring(0, 2)),
        ['sy', 'u2', 'a2', 'u3'],
      );
      expect(trimmed.first.role, ChatRole.system);
      expect(trimmed.last.content, startsWith('u3'));
    });

    test('drops a leading assistant reply orphaned by trimming', () {
      // Budget fits the newest user turn plus the assistant reply before
      // it, but not that reply user turn: the orphan reply must go too.
      final history = [
        _sized(ChatRole.user, 100, 'u1'),
        _sized(ChatRole.assistant, 100, 'a1'),
        _sized(ChatRole.user, 100, 'u2'),
      ];
      final trimmed =
          ChatController.trimHistoryToBudget(history, budgetTokens: 210);
      expect(trimmed.map((m) => m.content.substring(0, 2)), ['u2']);
    });

    test('always keeps the newest message even if it alone exceeds budget',
        () {
      final history = [
        _sized(ChatRole.user, 50, 'u1'),
        _sized(ChatRole.assistant, 50, 'a1'),
        _sized(ChatRole.user, 500, 'u2'),
      ];
      final trimmed =
          ChatController.trimHistoryToBudget(history, budgetTokens: 100);
      expect(trimmed.length, 1);
      expect(trimmed.single.content, startsWith('u2'));
    });

    test('keeps the system prompt even when it alone exceeds the budget',
        () {
      final history = [
        _sized(ChatRole.system, 500, 'sys'),
        _sized(ChatRole.user, 50, 'u1'),
      ];
      final trimmed =
          ChatController.trimHistoryToBudget(history, budgetTokens: 100);
      expect(trimmed.first.role, ChatRole.system);
      expect(trimmed.last.content, startsWith('u1'));
    });

    test('works without a system message', () {
      final history = [
        _sized(ChatRole.user, 100, 'u1'),
        _sized(ChatRole.assistant, 100, 'a1'),
        _sized(ChatRole.user, 100, 'u2'),
      ];
      final trimmed =
          ChatController.trimHistoryToBudget(history, budgetTokens: 150);
      expect(trimmed.map((m) => m.content.substring(0, 2)), ['u2']);
    });

    test('attachments count toward the estimate', () {
      const attachment = ChatAttachment(
        path: '/tmp/a.png',
        kind: AttachmentKind.image,
        mimeType: 'image/png',
      );
      final withImage = ChatMessage(
        role: ChatRole.user,
        content: '',
        attachments: const [attachment],
      );
      expect(
        ChatController.estimateMessageTokens(withImage),
        ChatController.attachmentTokenEstimate,
      );

      // The image-only turn costs 512 estimated tokens, so a budget that
      // covers both text turns but not the image drops the image turn
      // (and the assistant reply orphaned by that drop).
      final history = [
        withImage,
        _sized(ChatRole.assistant, 100, 'a1'),
        _sized(ChatRole.user, 100, 'u2'),
      ];
      final trimmed = ChatController.trimHistoryToBudget(
        history,
        budgetTokens: ChatController.attachmentTokenEstimate + 150,
      );
      expect(trimmed.any((m) => m.attachments.isNotEmpty), isFalse);
      expect(trimmed.last.content, startsWith('u2'));
    });

    test('estimate uses the chars/4 heuristic', () {
      expect(ChatController.estimateMessageTokens(_msg(ChatRole.user, '')),
          0);
      expect(
          ChatController.estimateMessageTokens(_msg(ChatRole.user, 'abcd')),
          1);
      expect(
          ChatController.estimateMessageTokens(_msg(ChatRole.user, 'abcde')),
          2);
    });
  });
}
