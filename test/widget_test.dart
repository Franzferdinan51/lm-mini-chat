// Smoke tests: first-run routes to onboarding, and the app shell renders its
// four destinations once onboarding is complete.

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:lm_mini_chat/app.dart';
import 'package:lm_mini_chat/features/onboarding/onboarding_screen.dart';

import 'widget_helpers.dart';

void main() {
  testWidgets('first run shows the setup wizard', (tester) async {
    enableSecureStorageMock();
    await tester.pumpWidget(
      const ProviderScope(child: LmMiniChatApp()),
    );
    await tester.pumpAndSettle();

    expect(find.byType(OnboardingScreen), findsOneWidget);
    expect(find.text('Welcome to LM Mini Chat'), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
  });

  testWidgets(
      'app shell renders Chat / Models / Connectors / Settings destinations',
      (tester) async {
    enableSecureStorageMock({'settings.onboardingComplete.v1': 'true'});
    await tester.pumpWidget(
      const ProviderScope(child: LmMiniChatApp()),
    );
    await tester.pumpAndSettle();

    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.text('Chat'), findsWidgets);
    expect(find.text('Models'), findsWidgets);
    expect(find.text('Connectors'), findsWidgets);
    expect(find.text('Settings'), findsWidgets);
  });

  testWidgets('existing installs with saved settings skip the wizard',
      (tester) async {
    enableSecureStorageMock(
        {'settings.baseUrl': 'http://192.168.1.20:1234/v1'});
    await tester.pumpWidget(
      const ProviderScope(child: LmMiniChatApp()),
    );
    await tester.pumpAndSettle();

    expect(find.byType(OnboardingScreen), findsNothing);
    expect(find.byType(NavigationBar), findsOneWidget);
  });
}
