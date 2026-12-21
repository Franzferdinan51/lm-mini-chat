import 'package:material_ui/material_ui.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lm_mini_chat/theme/app_theme.dart';
import 'package:lm_mini_chat/widgets/genui_block.dart';
import 'package:lm_mini_chat/widgets/rich_message.dart';

void main() {
  group('splitGenUiSegments', () {
    test('plain markdown stays a single markdown segment', () {
      final segments = splitGenUiSegments('# Title\n\nHello **world**');
      expect(segments, hasLength(1));
      expect(segments.single, isA<MarkdownSegment>());
      expect((segments.single as MarkdownSegment).text, contains('Hello'));
    });

    test('extracts a closed genui fence between markdown text', () {
      const content = 'Here is your dashboard:\n'
          '```genui\n'
          '{"title":"Weather","sections":[]}\n'
          '```\n'
          'Anything else?';
      final segments = splitGenUiSegments(content);
      expect(segments, hasLength(3));
      expect((segments[0] as MarkdownSegment).text, 'Here is your dashboard:');
      expect((segments[1] as GenUiSegment).json,
          '{"title":"Weather","sections":[]}');
      expect((segments[2] as MarkdownSegment).text, 'Anything else?');
    });

    test('supports the genui-json alias and tilde fences', () {
      const content = '~~~genui-json\n{"title":"T"}\n~~~';
      final segments = splitGenUiSegments(content);
      expect(segments, hasLength(1));
      expect((segments.single as GenUiSegment).json, '{"title":"T"}');
    });

    test('leaves an unclosed genui fence as markdown (streaming safe)', () {
      const content = 'Intro\n```genui\n{"title":"Still streaming...';
      final segments = splitGenUiSegments(content);
      expect(segments, hasLength(1));
      expect(segments.single, isA<MarkdownSegment>());
      expect((segments.single as MarkdownSegment).text,
          contains('Still streaming'));
    });

    test('keeps ordinary fenced code blocks as markdown', () {
      const content = 'Code:\n```dart\nvoid main() {}\n```\nDone.';
      final segments = splitGenUiSegments(content);
      expect(segments, hasLength(1));
      expect(segments.single, isA<MarkdownSegment>());
      expect((segments.single as MarkdownSegment).text, contains('```dart'));
    });

    test('handles two genui blocks with text between them', () {
      const content = 'A\n```genui\n{"title":"One"}\n```\nMiddle\n'
          '```genui\n{"title":"Two"}\n```\nEnd';
      final segments = splitGenUiSegments(content);
      expect(segments.whereType<GenUiSegment>().length, 2);
      expect(segments.whereType<MarkdownSegment>().length, 3);
    });
  });

  group('RichMessageContent', () {
    Widget wrap(Widget child) => MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(body: SingleChildScrollView(child: child)),
        );

    testWidgets('renders markdown and a live GenUI block together',
        (tester) async {
      const content = 'Summary:\n'
          '```genui\n'
          '{"title":"Garden","sections":[{"type":"stats","items":['
          '{"label":"Temp","value":"24C"}]}]}\n'
          '```\n'
          'Thanks!';
      await tester.pumpWidget(wrap(const RichMessageContent(content: content)));

      expect(find.textContaining('Summary:'), findsOneWidget);
      expect(find.text('Garden'), findsOneWidget);
      expect(find.text('Temp'), findsOneWidget);
      expect(find.text('24C'), findsOneWidget);
      expect(find.textContaining('Thanks!'), findsOneWidget);
      expect(find.byType(GenUiBlock), findsOneWidget);
    });

    testWidgets('forwards GenUI actions to the caller', (tester) async {
      String? received;
      const content = '```genui\n'
          '{"title":"Actions","actions":['
          '{"label":"Go deeper","prompt":"Tell me more about the results"}]}\n'
          '```';
      await tester.pumpWidget(wrap(RichMessageContent(
        content: content,
        onAction: (prompt) => received = prompt,
      )));

      await tester.tap(find.text('Go deeper'));
      await tester.pump();
      expect(received, 'Tell me more about the results');
    });

    testWidgets('plain replies still render as selectable markdown',
        (tester) async {
      await tester.pumpWidget(wrap(const RichMessageContent(
        content: 'Plain **bold** reply',
      )));
      expect(find.byType(GenUiBlock), findsNothing);
      expect(find.textContaining('Plain'), findsOneWidget);
    });

    testWidgets('markdown links have a tap handler wired', (tester) async {
      await tester.pumpWidget(wrap(const RichMessageContent(
        content: 'See [example](https://example.com)',
      )));
      final body = tester.widget<MarkdownBody>(find.byType(MarkdownBody));
      expect(body.onTapLink, isNotNull);
    });
  });
}
