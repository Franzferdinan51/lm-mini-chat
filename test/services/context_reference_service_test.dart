import 'package:flutter_test/flutter_test.dart';
import 'package:lm_mini_chat/services/context_reference_service.dart';

void main() {
  group('findContextReferences', () {
    test('finds all four kinds and preserves order and labels', () {
      final refs = findContextReferences(
        'See @url:https://example.com/a and @note:todo plus '
        '@skill:garden and @chat:earlier',
      );
      expect(refs, hasLength(4));
      expect(refs.map((r) => r.kind), ['url', 'note', 'skill', 'chat']);
      expect(refs.map((r) => r.value), [
        'https://example.com/a',
        'todo',
        'garden',
        'earlier',
      ]);
      expect(refs.first.label, '@url:https://example.com/a');
      expect(refs.last.label, '@chat:earlier');
    });

    test('prefix matching is case-insensitive and kind is lowercased', () {
      final refs = findContextReferences(
        'Look at @URL:https://Example.com/Path and @Note:Remember',
      );
      expect(refs, hasLength(2));
      expect(refs[0].kind, 'url');
      expect(refs[0].value, 'https://Example.com/Path');
      expect(refs[1].kind, 'note');
      expect(refs[1].value, 'Remember');
    });

    test('quoted values keep inner spaces with either quote style', () {
      final refs = findContextReferences(
        'Use @note:"my note name" and @url:\'https://example.com/a b\' ok',
      );
      expect(refs, hasLength(2));
      expect(refs[0].kind, 'note');
      expect(refs[0].value, 'my note name');
      expect(refs[1].kind, 'url');
      expect(refs[1].value, 'https://example.com/a b');
    });

    test(
      'unquoted values stop at whitespace and strip trailing punctuation',
      () {
        final refs = findContextReferences(
          'Read @url:https://example.com/page. Also @note:remember, '
          '@skill:plant! @chat:yesterday? and @note:hey...',
        );
        expect(refs.map((r) => r.value), [
          'https://example.com/page',
          'remember',
          'plant',
          'yesterday',
          'hey',
        ]);
      },
    );

    test('deduplicates kind/value pairs preserving first-seen order', () {
      final refs = findContextReferences(
        '@note:a @url:https://x.test @NOTE:a @note:a @skill:a',
      );
      expect(refs.map((r) => '${r.kind}\u0000${r.value}'), [
        'note\u0000a',
        'url\u0000https://x.test',
        'skill\u0000a',
      ]);
    });

    test('caps references at 8 unique values', () {
      final text = List.generate(10, (i) => '@note:n$i').join(' ');
      final refs = findContextReferences(text);
      expect(refs, hasLength(8));
      expect(refs.first.value, 'n0');
      expect(refs.last.value, 'n7');
      expect(refs.map((r) => r.value), isNot(contains('n8')));
    });

    test('skips empty quoted values and ignores unknown syntax', () {
      final refs = findContextReferences(
        '@note: @url:"" @note:"   " @skill:\'\' @unknown:value plain text',
      );
      expect(refs, isEmpty);
      expect(findContextReferences(''), isEmpty);
      expect(findContextReferences('no refs @ here'), isEmpty);
      expect(findContextReferences('@note'), isEmpty);
    });

    test('ContextRef is const with exact label format', () {
      const ref = ContextRef(kind: 'note', value: 'thing');
      expect(ref.kind, 'note');
      expect(ref.value, 'thing');
      expect(ref.label, '@note:thing');
    });
  });

  group('ContextReferenceExpander', () {
    test(
      'no references returns message untouched without invoking callbacks',
      () async {
        var called = false;
        final expander = ContextReferenceExpander(
          fetchUrlText: (url) async {
            called = true;
            return 'body';
          },
          loadNote: (query) async {
            called = true;
            return 'body';
          },
        );
        final result = await expander.expand('Just a normal message.');
        expect(called, isFalse);
        expect(result.expandedMessage, 'Just a normal message.');
        expect(result.refCount, 0);
        expect(result.warnings, isEmpty);
        expect(result.blocked, isFalse);
      },
    );

    test(
      'expands all four kinds sequentially into the attached context block',
      () async {
        final calls = <String>[];
        final expander = ContextReferenceExpander(
          fetchUrlText: (url) async {
            calls.add('url:$url');
            return 'URL body';
          },
          loadNote: (query) async {
            calls.add('note:$query');
            return 'Note body';
          },
          loadSkillBody: (query) async {
            calls.add('skill:$query');
            return 'Skill body';
          },
          searchChatContext: (query) async {
            calls.add('chat:$query');
            return 'Chat body';
          },
        );
        const message =
            'Check @url:https://example.com/a @note:todo @skill:garden '
            '@chat:earlier please';
        final result = await expander.expand(message);
        expect(result.blocked, isFalse);
        expect(result.refCount, 4);
        expect(result.warnings, isEmpty);
        expect(calls, [
          'url:https://example.com/a',
          'note:todo',
          'skill:garden',
          'chat:earlier',
        ]);
        expect(
          result.expandedMessage,
          '$message\n\n--- Attached Context ---\n\n'
          '### @url:https://example.com/a\nURL body\n\n'
          '### @note:todo\nNote body\n\n'
          '### @skill:garden\nSkill body\n\n'
          '### @chat:earlier\nChat body',
        );
      },
    );

    test('passes quoted reference value with spaces to the callback', () async {
      String? seen;
      final expander = ContextReferenceExpander(
        loadNote: (query) async {
          seen = query;
          return 'named note content';
        },
      );
      final result = await expander.expand('Use @note:"my note name" here');
      expect(seen, 'my note name');
      expect(result.refCount, 1);
      expect(
        result.expandedMessage,
        contains('### @note:my note name\nnamed note content'),
      );
    });

    test('missing callbacks add warnings and skip sections', () async {
      final result = await ContextReferenceExpander().expand(
        'Hi @url:https://x.test @note:todo @skill:s @chat:c',
      );
      expect(result.blocked, isFalse);
      expect(result.refCount, 0);
      expect(
        result.expandedMessage,
        'Hi @url:https://x.test @note:todo @skill:s @chat:c',
      );
      expect(result.warnings, [
        '@url: fetching is unavailable.',
        '@note: loading is unavailable.',
        '@skill: loading is unavailable.',
        '@chat: lookup is unavailable.',
      ]);
    });

    test(
      'unavailable refs are skipped while other refs still expand',
      () async {
        final expander = ContextReferenceExpander(
          loadNote: (query) async => 'note content',
        );
        final result = await expander.expand('@url:https://x.test @note:todo');
        expect(result.blocked, isFalse);
        expect(result.refCount, 1);
        expect(result.warnings, ['@url: fetching is unavailable.']);
        expect(result.expandedMessage, contains('--- Attached Context ---'));
        expect(
          result.expandedMessage,
          contains('### @note:todo\nnote content'),
        );
        expect(result.expandedMessage, isNot(contains('### @url:')));
      },
    );

    test(
      'null or whitespace callback results produce not-found warnings',
      () async {
        final expander = ContextReferenceExpander(
          loadNote: (query) async => query == 'missing' ? null : 'content',
          loadSkillBody: (query) async => '   \n',
        );
        final result = await expander.expand(
          '@note:missing @skill:blank @note:found',
        );
        expect(result.refCount, 1);
        expect(result.warnings, [
          'No content found for @note:missing.',
          'No content found for @skill:blank.',
        ]);
        expect(result.expandedMessage, contains('### @note:found\ncontent'));
        expect(result.expandedMessage, isNot(contains('### @note:missing')));
        expect(result.expandedMessage, isNot(contains('### @skill:blank')));
      },
    );

    test('all refs failing returns original message and warnings', () async {
      final expander = ContextReferenceExpander(
        loadNote: (query) async => null,
      );
      const message = 'Only @note:nothing here';
      final result = await expander.expand(message);
      expect(result.expandedMessage, message);
      expect(result.refCount, 0);
      expect(result.blocked, isFalse);
      expect(result.warnings, ['No content found for @note:nothing.']);
    });

    test(
      'callback errors become warnings and do not stop later refs',
      () async {
        final expander = ContextReferenceExpander(
          loadNote: (query) async => throw StateError('boom'),
          loadSkillBody: (query) async => query == 'ok' ? 'good skill' : null,
        );
        final result = await expander.expand('@note:x @skill:ok');
        expect(result.blocked, isFalse);
        expect(result.refCount, 1);
        expect(result.warnings, hasLength(1));
        expect(result.warnings.single, contains('Could not load @note:x:'));
        expect(result.warnings.single, contains('boom'));
        expect(result.expandedMessage, contains('### @skill:ok\ngood skill'));
        expect(result.expandedMessage, isNot(contains('### @note:x')));
      },
    );

    test(
      'clips bodies longer than maxCharsPerRef with truncation marker',
      () async {
        final expander = ContextReferenceExpander(
          maxCharsPerRef: 10,
          softCapChars: 60000,
          hardCapChars: 120000,
          loadNote: (query) async {
            if (query == 'long') return 'abcdefghij12345';
            return 'abcdefghij';
          },
        );
        final long = await expander.expand('@note:long');
        expect(long.refCount, 1);
        expect(
          long.expandedMessage,
          endsWith('### @note:long\nabcdefghij\n… [truncated]'),
        );
        expect(long.expandedMessage, isNot(contains('12345')));
        expect(long.warnings, isEmpty);

        final exact = await expander.expand('@note:exact');
        expect(exact.expandedMessage, endsWith('### @note:exact\nabcdefghij'));
        expect(exact.expandedMessage, isNot(contains('[truncated]')));
      },
    );

    test('soft cap warns once after successful expansion', () async {
      final expander = ContextReferenceExpander(
        softCapChars: 20,
        hardCapChars: 1000,
        loadNote: (query) async => query == 'a' ? '01234567890' : 'abcdefghij',
      );
      final result = await expander.expand('@note:a @note:b');
      expect(result.blocked, isFalse);
      expect(result.refCount, 2);
      expect(result.warnings, ['Expanded context is large (21 chars).']);

      final boundary = ContextReferenceExpander(
        softCapChars: 20,
        hardCapChars: 1000,
        loadNote: (query) async => query == 'a' ? '0123456789' : 'abcdefghij',
      );
      final atLimit = await boundary.expand('@note:a @note:b');
      expect(atLimit.blocked, isFalse);
      expect(atLimit.refCount, 2);
      expect(atLimit.warnings, isEmpty);
    });

    test(
      'hard cap blocks expansion and returns the original message',
      () async {
        var calls = 0;
        final expander = ContextReferenceExpander(
          softCapChars: 5,
          hardCapChars: 15,
          loadNote: (query) async {
            calls++;
            return query == 'a' ? 'aaaaaaaaaa' : 'bbbbbbbbbb';
          },
        );
        const message = '@note:a @note:b';
        final result = await expander.expand(message);
        expect(calls, 2);
        expect(result.blocked, isTrue);
        expect(result.refCount, 0);
        expect(result.expandedMessage, message);
        expect(result.expandedMessage, isNot(contains('Attached Context')));
        expect(result.warnings, [
          'Context references exceeded the hard size cap; sent your message '
              'without inline expansion.',
        ]);
      },
    );

    test('hard cap boundary allows exactly configured size', () async {
      final expander = ContextReferenceExpander(
        softCapChars: 5,
        hardCapChars: 10,
        loadNote: (query) async => '0123456789',
      );
      final result = await expander.expand('@note:exact');
      expect(result.blocked, isFalse);
      expect(result.refCount, 1);
      expect(result.expandedMessage, contains('### @note:exact\n0123456789'));
      expect(result.warnings, ['Expanded context is large (10 chars).']);
    });

    test('hard cap keeps earlier warnings alongside the cap warning', () async {
      final expander = ContextReferenceExpander(
        hardCapChars: 5,
        loadNote: (query) async => '0123456',
      );
      final result = await expander.expand('@url:https://x.test @note:big');
      expect(result.blocked, isTrue);
      expect(result.refCount, 0);
      expect(result.warnings, [
        '@url: fetching is unavailable.',
        'Context references exceeded the hard size cap; sent your message '
            'without inline expansion.',
      ]);
      expect(result.expandedMessage, '@url:https://x.test @note:big');
    });
  });
}
