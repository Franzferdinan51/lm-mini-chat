import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:lm_mini_chat/widgets/genui_block.dart';

Future<void> pumpBlock(
  WidgetTester tester,
  String json, {
  ValueChanged<String>? onAction,
  ThemeData? theme,
  Future<bool> Function(String? url)? onOpenUrl,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme:
          theme ?? ThemeData(useMaterial3: true, brightness: Brightness.light),
      home: Scaffold(
        body: SingleChildScrollView(
          child: GenUiBlock(
            json: json,
            onAction: onAction,
            onOpenUrl: onOpenUrl,
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  test('parseGenUiSpec returns null for invalid or non-object JSON', () {
    expect(parseGenUiSpec('not json'), isNull);
    expect(parseGenUiSpec('[1, 2, 3]'), isNull);
    expect(parseGenUiSpec('"hello"'), isNull);
    expect(parseGenUiSpec('{"title": "Hi"}'), <String, dynamic>{'title': 'Hi'});
  });

  testWidgets(
      'renders title, subtitle, stats, list, chips, table, '
      'keyvalue, callout and progress', (WidgetTester tester) async {
    final String json = jsonEncode(<String, dynamic>{
      'title': 'Grow summary',
      'subtitle': 'Tent A · today',
      'sections': <dynamic>[
        <String, dynamic>{
          'type': 'stats',
          'items': <dynamic>[
            <String, dynamic>{
              'label': 'Temp',
              'value': '24.5°C',
              'delta': '+1.2',
              'icon': 'thermostat',
            },
            <String, dynamic>{
              'label': 'Humidity',
              'value': '62%',
              'delta': '-2',
              'icon': 'water',
            },
          ],
        },
        <String, dynamic>{
          'type': 'progress',
          'items': <dynamic>[
            <String, dynamic>{
              'label': 'Watering',
              'value': 72,
              'max': 100,
              'unit': '%',
            },
          ],
        },
        <String, dynamic>{
          'type': 'list',
          'title': 'Tasks',
          'items': <String>['Check reservoir', 'Prune leaves'],
        },
        <String, dynamic>{
          'type': 'chips',
          'items': <String>['Healthy', 'Flowering'],
        },
        <String, dynamic>{
          'type': 'callout',
          'tone': 'success',
          'title': 'All good',
          'text': 'Plants look healthy.',
        },
        <String, dynamic>{
          'type': 'keyvalue',
          'items': <dynamic>[
            <String, dynamic>{'key': 'Strain', 'value': 'Blue Dream'},
          ],
        },
        <String, dynamic>{
          'type': 'table',
          'headers': <String>['Plant', 'Stage'],
          'rows': <dynamic>[
            <String>['A1', 'Veg'],
            <String>['A2', 'Flower'],
          ],
        },
      ],
      'actions': <dynamic>[
        <String, dynamic>{
          'label': 'Water now',
          'prompt': 'Water the plants now',
        },
      ],
    });

    await pumpBlock(tester, json);

    expect(find.text('Grow summary'), findsOneWidget);
    expect(find.text('Tent A · today'), findsOneWidget);
    expect(find.text('Temp'), findsOneWidget);
    expect(find.text('24.5°C'), findsOneWidget);
    expect(find.text('+1.2'), findsOneWidget);
    expect(find.text('Humidity'), findsOneWidget);
    expect(find.text('62%'), findsOneWidget);
    expect(find.text('-2'), findsOneWidget);
    expect(find.text('Watering'), findsOneWidget);
    expect(find.text('72/100 %'), findsOneWidget);
    expect(find.text('Tasks'), findsOneWidget);
    expect(find.text('Check reservoir'), findsOneWidget);
    expect(find.text('Prune leaves'), findsOneWidget);
    expect(find.text('Healthy'), findsOneWidget);
    expect(find.text('Flowering'), findsOneWidget);
    expect(find.text('All good'), findsOneWidget);
    expect(find.text('Plants look healthy.'), findsOneWidget);
    expect(find.text('Strain'), findsOneWidget);
    expect(find.text('Blue Dream'), findsOneWidget);
    expect(find.text('Plant'), findsOneWidget);
    expect(find.text('Stage'), findsOneWidget);
    expect(find.text('A1'), findsOneWidget);
    expect(find.text('Veg'), findsOneWidget);
    expect(find.text('A2'), findsOneWidget);
    expect(find.text('Flower'), findsOneWidget);
    expect(find.text('Water now'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('invalid JSON shows fallback text', (WidgetTester tester) async {
    await pumpBlock(tester, 'not json');
    expect(find.text('Couldn\'t render this GenUI block'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('non-object JSON shows fallback text',
      (WidgetTester tester) async {
    await pumpBlock(tester, '[1, 2, 3]');
    expect(find.text('Couldn\'t render this GenUI block'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('unknown section types are ignored', (WidgetTester tester) async {
    final String json = jsonEncode(<String, dynamic>{
      'sections': <dynamic>[
        <String, dynamic>{
          'type': 'mystery',
          'items': <String>['Should not show'],
        },
        <String, dynamic>{
          'type': 'list',
          'items': <String>['Visible item'],
        },
      ],
    });
    await pumpBlock(tester, json);
    expect(find.text('Visible item'), findsOneWidget);
    expect(find.text('Should not show'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('actions call onAction with prompt and fall back to label',
      (WidgetTester tester) async {
    final List<String> calls = <String>[];
    final String json = jsonEncode(<String, dynamic>{
      'actions': <dynamic>[
        <String, dynamic>{
          'label': 'Water now',
          'prompt': 'Water the plants now',
        },
        <String, dynamic>{'label': 'Inspect'},
      ],
    });
    await pumpBlock(tester, json, onAction: calls.add);

    await tester.tap(find.text('Water now'));
    await tester.pump();
    expect(calls, <String>['Water the plants now']);

    await tester.tap(find.text('Inspect'));
    await tester.pump();
    expect(calls, <String>['Water the plants now', 'Inspect']);
  });

  testWidgets('url actions open the link instead of sending a prompt',
      (WidgetTester tester) async {
    final List<String> opened = <String>[];
    final List<String> actions = <String>[];
    final String json = jsonEncode(<String, dynamic>{
      'title': 'Profile',
      'actions': <dynamic>[
        <String, dynamic>{
          'label': 'View X profile',
          'url': 'https://x.com/duckets',
          'prompt': 'View X profile',
        },
        <String, dynamic>{
          'label': 'Open site',
          'prompt': 'https://example.com/page',
        },
        <String, dynamic>{
          'label': 'Tell me more',
          'prompt': 'Tell me more about this profile',
        },
      ],
    });
    await pumpBlock(
      tester,
      json,
      onAction: actions.add,
      onOpenUrl: (url) async {
        opened.add(url ?? '');
        return true;
      },
    );

    await tester.tap(find.text('View X profile'));
    await tester.pump();
    expect(opened, <String>['https://x.com/duckets']);
    expect(actions, isEmpty);

    await tester.tap(find.text('Open site'));
    await tester.pump();
    expect(opened.last, 'https://example.com/page');
    expect(actions, isEmpty);

    await tester.tap(find.text('Tell me more'));
    await tester.pump();
    expect(actions, <String>['Tell me more about this profile']);
  });

  testWidgets('empty spec shows Nothing to show', (WidgetTester tester) async {
    await pumpBlock(tester, jsonEncode(<String, dynamic>{}));
    expect(find.text('Nothing to show'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('callout tones render', (WidgetTester tester) async {
    final String json = jsonEncode(<String, dynamic>{
      'sections': <dynamic>[
        <String, dynamic>{
          'type': 'callout',
          'tone': 'info',
          'text': 'Info message',
        },
        <String, dynamic>{
          'type': 'callout',
          'tone': 'warning',
          'text': 'Warning message',
        },
        <String, dynamic>{
          'type': 'callout',
          'tone': 'error',
          'text': 'Error message',
        },
      ],
    });
    await pumpBlock(tester, json);
    expect(find.text('Info message'), findsOneWidget);
    expect(find.text('Warning message'), findsOneWidget);
    expect(find.text('Error message'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('dark theme renders without exceptions',
      (WidgetTester tester) async {
    final String json = jsonEncode(<String, dynamic>{
      'title': 'Dark mode',
      'subtitle': 'Night shift',
      'sections': <dynamic>[
        <String, dynamic>{
          'type': 'stats',
          'items': <dynamic>[
            <String, dynamic>{
              'label': 'Temp',
              'value': '22°C',
              'delta': '+0.5',
              'icon': 'unknown-icon',
            },
          ],
        },
        <String, dynamic>{
          'type': 'progress',
          'items': <dynamic>[
            <String, dynamic>{'label': 'Growth', 'value': 150, 'max': 100},
          ],
        },
      ],
    });
    await pumpBlock(
      tester,
      json,
      theme: ThemeData(useMaterial3: true, brightness: Brightness.dark),
    );
    expect(find.text('Dark mode'), findsOneWidget);
    expect(find.text('22°C'), findsOneWidget);
    expect(find.text('150/100'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('renders without overflow at 320px width',
      (WidgetTester tester) async {
    final String json = jsonEncode(<String, dynamic>{
      'title': 'Narrow',
      'sections': <dynamic>[
        <String, dynamic>{
          'type': 'stats',
          'items': <dynamic>[
            <String, dynamic>{
              'label': 'A very long label here',
              'value': '12345.67',
              'delta': '+12.34',
            },
          ],
        },
        <String, dynamic>{
          'type': 'table',
          'headers': <String>['Column One', 'Column Two', 'Column Three'],
          'rows': <dynamic>[
            <String>['one', 'two', 'three'],
          ],
        },
      ],
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(useMaterial3: true, brightness: Brightness.light),
        home: Scaffold(
          body: SingleChildScrollView(
            child: SizedBox(
              width: 320,
              child: GenUiBlock(json: json),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Narrow'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
