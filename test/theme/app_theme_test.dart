import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lm_mini_chat/app.dart';
import 'package:lm_mini_chat/theme/app_theme.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FlutterSecureStorage.setMockInitialValues({});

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

  testWidgets('app shell renders Chat / Models / Settings destinations',
      (tester) async {
    await tester.pumpWidget(const ProviderScope(child: LmMiniChatApp()));
    await tester.pump();

    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.text('Chat'), findsWidgets);
    expect(find.text('Models'), findsWidgets);
    expect(find.text('Settings'), findsWidgets);
  });

  testWidgets('tapping a destination switches the visible tab', (tester) async {
    await tester.pumpWidget(const ProviderScope(child: LmMiniChatApp()));
    await tester.pump();

    var bar = tester.widget<NavigationBar>(find.byType(NavigationBar));
    expect(bar.selectedIndex, 0);

    await tester.tap(find.byIcon(Icons.settings_outlined));
    await tester.pump();
    bar = tester.widget<NavigationBar>(find.byType(NavigationBar));
    expect(bar.selectedIndex, 2);

    await tester.tap(find.byIcon(Icons.smart_toy_outlined));
    await tester.pump();
    bar = tester.widget<NavigationBar>(find.byType(NavigationBar));
    expect(bar.selectedIndex, 1);
  });
}
