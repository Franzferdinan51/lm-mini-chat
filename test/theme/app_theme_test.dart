import 'package:material_ui/material_ui.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lm_mini_chat/app.dart';
import 'package:lm_mini_chat/theme/app_theme.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FlutterSecureStorage.setMockInitialValues(
    {'settings.onboardingComplete.v1': 'true'},
  );

  test('light and dark themes build with matching brightness', () {
    expect(AppTheme.light().colorScheme.brightness, Brightness.light);
    expect(AppTheme.dark().colorScheme.brightness, Brightness.dark);
    expect(AppTheme.light().useMaterial3, isTrue);
    expect(AppTheme.dark().useMaterial3, isTrue);
    expect(
        AppTheme.light().textTheme.headlineSmall?.fontWeight, FontWeight.w700);
  });

  testWidgets('markdown stylesheet builds for both themes', (tester) async {
    for (final theme in [AppTheme.light(), AppTheme.dark()]) {
      late MarkdownStyleSheet styles;
      await tester.pumpWidget(MaterialApp(
        theme: theme,
        home: Builder(builder: (context) {
          styles = AppTheme.markdownStyleSheet(context);
          return const SizedBox();
        }),
      ));
      expect(styles.code?.fontFamily, 'monospace');
      expect(styles.codeblockDecoration, isNotNull);
    }
  });

  test('dark theme is a colorful midnight scheme, not plain grey', () {
    final dark = AppTheme.dark().colorScheme;
    final light = AppTheme.light().colorScheme;
    // Deep navy surface, distinct from the airy light surface.
    expect(dark.surface, isNot(light.surface));
    expect(dark.surface.computeLuminance(), lessThan(0.05));
    // Vibrant accents: bright teal primary, violet secondary, peach tertiary.
    expect(dark.primary.computeLuminance(), greaterThan(0.5));
    expect(dark.secondary, isNot(dark.primary));
    expect(dark.tertiary, isNot(dark.secondary));
    // Transparent scaffolds let the AppBackdrop gradient show through.
    expect(AppTheme.dark().scaffoldBackgroundColor, Colors.transparent);
    expect(AppTheme.light().scaffoldBackgroundColor, Colors.transparent);
  });

  testWidgets('AppBackdrop paints a gradient behind its child', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.dark(),
      home: const AppBackdrop(child: Scaffold(body: Text('content'))),
    ));
    expect(find.text('content'), findsOneWidget);
    final decorated =
        tester.widgetList<DecoratedBox>(find.byType(DecoratedBox));
    final hasGradient = decorated.any(
      (box) =>
          box.decoration is BoxDecoration &&
          (box.decoration as BoxDecoration).gradient is LinearGradient,
    );
    expect(hasGradient, isTrue);
  });

  testWidgets(
      'app shell renders Chat / Models / Connectors / Settings destinations',
      (tester) async {
    await tester.pumpWidget(const ProviderScope(child: LmMiniChatApp()));
    await tester.pumpAndSettle();

    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.text('Chat'), findsWidgets);
    expect(find.text('Models'), findsWidgets);
    expect(find.text('Connectors'), findsWidgets);
    expect(find.text('Settings'), findsWidgets);
  });

  testWidgets('tapping a destination switches the visible tab', (tester) async {
    await tester.pumpWidget(const ProviderScope(child: LmMiniChatApp()));
    await tester.pumpAndSettle();

    var bar = tester.widget<NavigationBar>(find.byType(NavigationBar));
    expect(bar.selectedIndex, 0);

    await tester.tap(find.byIcon(Icons.settings_outlined));
    await tester.pump();
    bar = tester.widget<NavigationBar>(find.byType(NavigationBar));
    expect(bar.selectedIndex, 3);

    await tester.tap(find.byIcon(Icons.smart_toy_outlined));
    await tester.pump();
    bar = tester.widget<NavigationBar>(find.byType(NavigationBar));
    expect(bar.selectedIndex, 1);
  });
}
