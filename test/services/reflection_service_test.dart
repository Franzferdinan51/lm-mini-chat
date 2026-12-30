import 'package:flutter_test/flutter_test.dart';
import 'package:lm_mini_chat/services/reflection_service.dart';

void main() {
  group('parseReflectionResponse', () {
    test('parses fenced JSON with reasoning wrapper and trims bullets', () {
      final parsed = parseReflectionResponse(
        ' thinkingI should summarize.</think>\n```json\n'
        '{"dailySummary":["- Fixed the login bug","- Decided to ship Friday"],'
        '"memoryFacts":["Prefers small releases","Prefers small releases"],'
        '"voiceCues":["Likes direct answers"]}\n```',
      );
      expect(parsed, isNotNull);
      expect(parsed!.summary, [
        'Fixed the login bug',
        'Decided to ship Friday',
      ]);
      expect(parsed.memoryFacts, ['Prefers small releases']);
      expect(parsed.profileCues, ['Likes direct answers']);
      expect(parsed.usedFallback, isFalse);
    });

    test('caps list lengths and skips nothing placeholders', () {
      final parsed = parseReflectionResponse(
        '{"dailySummary":["a","b","c","d","e"],'
        '"memoryFacts":["None","fact 1","fact 2","fact 3","fact 4"],'
        '"voiceCues":["cue 1","cue 2","cue 3"]}',
      );
      expect(parsed, isNotNull);
      expect(parsed!.summary.length, maxReflectionSummaryItems);
      expect(parsed.memoryFacts, ['fact 1', 'fact 2', 'fact 3']);
      expect(parsed.profileCues, ['cue 1', 'cue 2']);
    });

    test('drops facts already in memory or profile', () {
      final parsed = parseReflectionResponse(
        '{"dailySummary":["Talked about the garden"],'
        '"memoryFacts":["User has a greenhouse","New fact about tomatoes"],'
        '"voiceCues":["Prefers short replies","Uses metric units"]}',
        existingMemory: '- User has a greenhouse and peppers',
        existingProfile: 'Prefers short replies.',
      );
      expect(parsed, isNotNull);
      expect(parsed!.memoryFacts, ['New fact about tomatoes']);
      expect(parsed.profileCues, ['Uses metric units']);
    });

    test('returns null for missing, malformed, or empty summaries', () {
      expect(parseReflectionResponse(''), isNull);
      expect(parseReflectionResponse('No JSON here'), isNull);
      expect(parseReflectionResponse('{"dailySummary": [}'), isNull);
      expect(parseReflectionResponse('{"dailySummary":["None"]}'), isNull);
      expect(
        parseReflectionResponse('```json\n{"memoryFacts":["x"]}\n```'),
        isNull,
      );
    });
  });

  group('buildDeterministicReflection', () {
    test('summarizes topic, message count, and latest reply', () {
      final proposal = buildDeterministicReflection(const [
        ReflectionMessage(role: 'user', content: 'Help me plan a garden bed'),
        ReflectionMessage(
          role: 'assistant',
          content: 'Measure the light first.',
        ),
        ReflectionMessage(role: 'user', content: 'It gets morning sun.'),
        ReflectionMessage(
          role: 'assistant',
          content: 'Start with lettuce and herbs this season.',
        ),
      ]);
      expect(proposal.usedFallback, isTrue);
      expect(proposal.summary.first, contains('plan a garden bed'));
      expect(proposal.summary, contains('Exchanged 4 messages in this chat.'));
      expect(proposal.summary.last, contains('lettuce and herbs'));
      expect(proposal.memoryFacts, isEmpty);
      expect(proposal.profileCues, isEmpty);
    });

    test('handles empty conversation without inventing content', () {
      final proposal = buildDeterministicReflection(const []);
      expect(proposal.isEmpty, isTrue);
    });
  });

  group('buildReflectionUserPrompt', () {
    test(
      'includes existing notes and clips long transcripts from the front',
      () {
        final messages = [
          for (var i = 0; i < 40; i++)
            ReflectionMessage(role: 'user', content: 'message number $i ' * 20),
        ];
        final prompt = buildReflectionUserPrompt(
          messages: messages,
          existingMemory: '- Lives in Ohio',
          existingProfile: '- Likes plain language',
        );
        expect(prompt, contains('Existing memory (do not repeat):'));
        expect(prompt, contains('Lives in Ohio'));
        expect(prompt, contains('Likes plain language'));
        expect(prompt, contains('USER: message number 39'));
        expect(prompt.length, lessThan(15000));
      },
    );
  });
}
