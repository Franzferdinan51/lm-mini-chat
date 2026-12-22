import 'package:flutter_test/flutter_test.dart';
import 'package:lm_mini_chat/services/server_profiles.dart';
import 'package:lm_mini_chat/state/providers.dart';

import '../widget_helpers.dart';

void main() {
  setUp(enableSecureStorageMock);

  testWidgets('F4: saved servers sheet lists profiles and switches on tap',
      (tester) async {
    final container = await pumpSettingsScreen(tester);
    // Let the settings load (which seeds the fleet presets) complete.
    await tester.pump(const Duration(milliseconds: 100));

    await tester.tap(find.byTooltip('Saved servers'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('Mac Studio'), findsOneWidget);
    expect(find.text('Grievous'), findsOneWidget);
    expect(find.text('Batman'), findsOneWidget);
    expect(find.text('Save current as profile'), findsOneWidget);
    expect(find.text('Add server'), findsOneWidget);

    // Add a reachable profile through the controller; the open sheet
    // reflects it, and tapping it switches the live endpoint.
    await container.read(settingsProvider.notifier).upsertServerProfile(
          const ServerProfile(
            id: 'test-lan',
            name: 'LAN box',
            baseUrl: 'http://lan-box:1234/v1',
          ),
        );
    await tester.pump();
    await tester.tap(find.text('LAN box'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(container.read(settingsProvider).baseUrl, 'http://lan-box:1234/v1');
    expect(container.read(settingsProvider).activeServerProfile?.id,
        'test-lan');
  });
}
