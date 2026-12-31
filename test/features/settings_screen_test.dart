import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:lm_mini_chat/services/model_service.dart';
import 'package:lm_mini_chat/services/web_search_service.dart';
import 'package:lm_mini_chat/state/providers.dart';

import '../helpers.dart';
import '../widget_helpers.dart';

void main() {
  setUp(enableSecureStorageMock);

  testWidgets('renders all sections with defaults', (tester) async {
    final container = await pumpSettingsScreen(tester);
    expect(find.text('Server'), findsWidgets);
    await tester.scrollUntilVisible(
      find.text('Generation'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Generation'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Appearance'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Appearance'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Privacy by design'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Privacy by design'), findsOneWidget);
    final settings = container.read(settingsProvider);
    expect(settings.baseUrl, kDefaultBaseUrl);
    expect(find.byType(Slider), findsNWidgets(4));
    await tester.scrollUntilVisible(
      find.text('Test connection'),
      -200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Test connection'), findsOneWidget);
  });

  testWidgets('invalid URL shows validation error and is not saved', (
    tester,
  ) async {
    final container = await pumpSettingsScreen(tester);
    final urlField = find.byType(TextField).first;

    await tester.enterText(urlField, 'not-a-url');
    await tester.pump();
    expect(find.text('Enter a valid http:// or https:// URL'), findsOneWidget);
    expect(container.read(settingsProvider).baseUrl, kDefaultBaseUrl);

    await tester.pump(const Duration(milliseconds: 600));
    expect(container.read(settingsProvider).baseUrl, kDefaultBaseUrl);

    await tester.enterText(urlField, 'http://192.168.1.20:1234/v1');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Enter a valid http:// or https:// URL'), findsNothing);
    await tester.pump(const Duration(milliseconds: 500));
    expect(
      container.read(settingsProvider).baseUrl,
      'http://192.168.1.20:1234/v1',
    );
  });

  testWidgets('API key is obscured and the visibility toggle reveals it', (
    tester,
  ) async {
    final container = await pumpSettingsScreen(tester);
    final keyField = find.byType(TextField).at(1);
    expect(tester.widget<TextField>(keyField).obscureText, isTrue);

    await tester.tap(find.byTooltip('Show API key'));
    await tester.pump();
    expect(tester.widget<TextField>(keyField).obscureText, isFalse);

    await tester.enterText(keyField, 'sk-test');
    await tester.pump(const Duration(milliseconds: 500));
    expect(container.read(settingsProvider).apiKey, 'sk-test');
  });

  testWidgets('test connection reports Reachable for a healthy server', (
    tester,
  ) async {
    final stub = StubHttpClient(
      (_) async => http.StreamedResponse(
        Stream.value(
          utf8.encode(
            jsonEncode({
              'data': [
                {'id': 'model-a'},
              ],
            }),
          ),
        ),
        200,
      ),
    );
    final container = await pumpSettingsScreen(
      tester,
      extra: [
        modelServiceProvider.overrideWithValue(ModelService(client: stub)),
      ],
    );

    await tester.tap(find.text('Test connection'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Reachable'), findsOneWidget);
    expect(stub.requests, hasLength(1));
    expect(
      stub.requests.first.url.toString(),
      'http://localhost:1234/v1/models',
    );
    expect(container.read(settingsProvider).baseUrl, kDefaultBaseUrl);
  });

  testWidgets('test connection reports Unreachable for a failing server', (
    tester,
  ) async {
    final stub = StubHttpClient(
      (_) async =>
          http.StreamedResponse(Stream.value(utf8.encode('down')), 503),
    );
    await pumpSettingsScreen(
      tester,
      extra: [
        modelServiceProvider.overrideWithValue(ModelService(client: stub)),
      ],
    );

    await tester.tap(find.text('Test connection'));
    await tester.pumpAndSettle();
    expect(find.text('Unreachable'), findsOneWidget);
  });

  testWidgets('generation sliders update params and Reset restores defaults', (
    tester,
  ) async {
    final container = await pumpSettingsScreen(tester);
    await tester.scrollUntilVisible(
      find.text('Temperature'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump();
    final temperature = tester.widget<Slider>(find.byType(Slider).first);
    temperature.onChanged!(1.5);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(container.read(settingsProvider).params.temperature, 1.5);
    expect(find.text('Reset'), findsOneWidget);

    await tester.ensureVisible(find.text('Reset'));
    await tester.pump();
    await tester.tap(find.text('Reset'));
    await tester.pump();
    final params = container.read(settingsProvider).params;
    expect(params.temperature, 0.7);
    expect(params.topP, 0.95);
    expect(params.topK, 40);
    expect(params.maxTokens, 2048);
    expect(find.text('Reset'), findsNothing);
  });

  testWidgets('theme segmented button switches theme mode', (tester) async {
    final container = await pumpSettingsScreen(tester);
    await tester.scrollUntilVisible(
      find.text('Appearance'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Dark'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Dark'));
    await tester.pump();
    expect(container.read(settingsProvider).themeMode, ThemeMode.dark);
  });

  group('keyboard dismissal', () {
    testWidgets('scroll drag dismisses the keyboard', (tester) async {
      await pumpSettingsScreen(tester);
      final listView = tester.widget<ListView>(find.byType(ListView));
      expect(
        listView.keyboardDismissBehavior,
        ScrollViewKeyboardDismissBehavior.onDrag,
      );

      // Use a phone-sized viewport so the list can actually scroll.
      await tester.binding.setSurfaceSize(const Size(800, 700));
      await tester.pump();

      await tester.tap(find.byType(TextField).first);
      await tester.pump();
      await tester.enterText(
        find.byType(TextField).first,
        'http://100.101.102.103:1234/v1',
      );
      await tester.pump();
      final node = FocusManager.instance.primaryFocus!;
      expect(node.hasFocus, isTrue);

      await tester.drag(find.byType(ListView), const Offset(0, -200));
      await tester.pumpAndSettle();
      expect(node.hasFocus, isFalse);
    });

    testWidgets('tapping outside the fields dismisses the keyboard', (
      tester,
    ) async {
      await pumpSettingsScreen(tester);

      await tester.tap(find.byType(TextField).first);
      await tester.pump();
      final node = FocusManager.instance.primaryFocus!;
      expect(node.hasFocus, isTrue);

      await tester.tap(find.text('Server').first);
      await tester.pump();
      expect(node.hasFocus, isFalse);
    });

    testWidgets('Done on the URL field saves and dismisses the keyboard', (
      tester,
    ) async {
      final container = await pumpSettingsScreen(tester);

      await tester.tap(find.byType(TextField).first);
      await tester.pump();
      await tester.enterText(
        find.byType(TextField).first,
        'http://100.101.102.103:1234/v1',
      );
      await tester.pump();
      final node = FocusManager.instance.primaryFocus!;
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(node.hasFocus, isFalse);
      expect(
        container.read(settingsProvider).baseUrl,
        'http://100.101.102.103:1234/v1',
      );
    });
  });

  group('web search settings', () {
    testWidgets('provider chips switch fields and persist the selection', (
      tester,
    ) async {
      final container = await pumpSettingsScreen(tester);
      expect(find.text('Web search'), findsOneWidget);
      expect(
        container.read(settingsProvider).searchProvider,
        WebSearchProvider.off,
      );

      await tester.tap(find.widgetWithText(ChoiceChip, 'SearXNG'));
      await tester.pump();
      expect(
        container.read(settingsProvider).searchProvider,
        WebSearchProvider.searxng,
      );

      final searxField = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == 'SearXNG URL',
      );
      expect(searxField, findsOneWidget);
      await tester.enterText(searxField, 'http://192.168.1.60:8080');
      await tester.pump(const Duration(milliseconds: 500));
      expect(
        container.read(settingsProvider).searxngUrl,
        'http://192.168.1.60:8080',
      );

      // Invalid URLs show the validation error and are not saved.
      await tester.enterText(searxField, 'not-a-url');
      await tester.pump();
      expect(
        find.text('Enter a valid http:// or https:// URL'),
        findsOneWidget,
      );
      await tester.pump(const Duration(milliseconds: 500));
      expect(
        container.read(settingsProvider).searxngUrl,
        'http://192.168.1.60:8080',
      );
    });

    testWidgets('Tavily and Brave keys save to the settings state', (
      tester,
    ) async {
      final container = await pumpSettingsScreen(tester);

      await tester.tap(find.widgetWithText(ChoiceChip, 'Tavily'));
      await tester.pump();
      final tavilyField = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == 'Tavily API key',
      );
      expect(tavilyField, findsOneWidget);
      await tester.enterText(tavilyField, 'tvly-secret');
      await tester.pump(const Duration(milliseconds: 500));
      expect(container.read(settingsProvider).tavilyApiKey, 'tvly-secret');

      await tester.ensureVisible(
        find.widgetWithText(ChoiceChip, 'Brave Search'),
      );
      await tester.pump();
      await tester.tap(find.widgetWithText(ChoiceChip, 'Brave Search'));
      await tester.pump();
      final braveField = find.byWidgetPredicate(
        (w) =>
            w is TextField && w.decoration?.labelText == 'Brave Search API key',
      );
      expect(braveField, findsOneWidget);
      await tester.enterText(braveField, 'brave-secret');
      await tester.pump(const Duration(milliseconds: 500));
      expect(container.read(settingsProvider).braveApiKey, 'brave-secret');
      expect(container.read(settingsProvider).tavilyApiKey, 'tvly-secret');

      await tester.tap(find.widgetWithText(ChoiceChip, 'Off'));
      await tester.pump();
      expect(
        container.read(settingsProvider).searchProvider,
        WebSearchProvider.off,
      );
    });
  });

  group('assistant tools and viewports', () {
    testWidgets('GenUI and time tool default on and can be toggled', (
      tester,
    ) async {
      final container = await pumpSettingsScreen(tester);
      final settings = container.read(settingsProvider);
      expect(settings.genUiEnabled, isTrue);
      expect(settings.timeToolEnabled, isTrue);
      expect(find.text('Assistant tools'), findsOneWidget);
      expect(find.text('GenUI cards'), findsOneWidget);
      expect(find.text('Time tool'), findsOneWidget);

      await tester.tap(find.text('GenUI cards'));
      await tester.pump();
      expect(container.read(settingsProvider).genUiEnabled, isFalse);

      await tester.tap(find.text('Time tool'));
      await tester.pump();
      expect(container.read(settingsProvider).timeToolEnabled, isFalse);
    });

    testWidgets('tool call limit defaults to 10 and supports Unlimited', (
      tester,
    ) async {
      final container = await pumpSettingsScreen(tester);
      await tester.scrollUntilVisible(
        find.text('Tool call limit'),
        150,
        scrollable: find.byType(Scrollable).first,
      );
      expect(container.read(settingsProvider).toolCallLimit, 10);

      await tester.tap(find.widgetWithText(ChoiceChip, 'Unlimited'));
      await tester.pump();
      expect(container.read(settingsProvider).toolCallLimit, 0);

      await tester.tap(find.widgetWithText(ChoiceChip, '25'));
      await tester.pump();
      expect(container.read(settingsProvider).toolCallLimit, 25);
    });

    testWidgets('settings links to connectors and Hermes Market plugins', (
      tester,
    ) async {
      await pumpSettingsScreen(tester);
      expect(find.text('Connectors & plugins'), findsOneWidget);
      expect(find.text('Plugins · Hermes Market'), findsOneWidget);

      await tester.tap(find.text('Connectors'));
      await tester.pumpAndSettle();
      expect(find.text('Popular connectors'), findsOneWidget);

      await tester.pageBack();
      await tester.pumpAndSettle();

      await tester.tap(find.text('Plugins · Hermes Market'));
      await tester.pumpAndSettle();
      expect(find.text('Hermes Market plugins'), findsOneWidget);
    });

    testWidgets(
      'settings screen fits portrait and landscape without overflow',
      (tester) async {
        for (final size in const [Size(360, 800), Size(844, 390)]) {
          await pumpSettingsScreen(tester, surfaceSize: size);
          expect(tester.takeException(), isNull);
          await tester.pump();
          await tester.scrollUntilVisible(
            find.text('Privacy by design'),
            500,
            scrollable: find.byType(Scrollable).first,
            maxScrolls: 100,
          );
          await tester.pump();
          expect(find.text('Privacy by design'), findsOneWidget);
          expect(tester.takeException(), isNull);
        }
      },
    );
  });
}
