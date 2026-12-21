import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lm_mini_chat/services/assistant_memory.dart';
import 'package:lm_mini_chat/widgets/memory_sheet.dart';

import '../widget_helpers.dart';

void main() {
  setUp(enableSecureStorageMock);

  testWidgets('memory sheet saves both memory stores', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showModalBottomSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  builder: (_) => const MemorySheet(),
                ),
                child: const Text('Open memory'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open memory'));
    await tester.pumpAndSettle();

    expect(find.text('Memory & user profile'), findsOneWidget);
    await tester.enterText(find.byType(TextField).at(0), 'Likes tests');
    await tester.enterText(find.byType(TextField).at(1), 'Test user');
    await tester.tap(find.text('Save memory'));
    await tester.pumpAndSettle();

    expect(container.read(assistantMemoryProvider).memory, 'Likes tests');
    expect(container.read(assistantMemoryProvider).userProfile, 'Test user');
  });
}
