import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lm_mini_chat/services/reflection_service.dart';
import 'package:lm_mini_chat/widgets/reflection_dialog.dart';

void main() {
  testWidgets('ReflectionDialog lets the user pick facts and cues', (
    tester,
  ) async {
    ReflectionSelection? picked;
    const proposal = ReflectionProposal(
      summary: ['Worked on the release', 'Fixed two tests'],
      memoryFacts: ['Fact A', 'Fact B'],
      profileCues: ['Cue A'],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () async {
                  picked = await showDialog<ReflectionSelection>(
                    context: context,
                    builder: (_) => const ReflectionDialog(proposal: proposal),
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('Reflect & save'), findsOneWidget);
    expect(find.text("Today's note"), findsOneWidget);
    expect(find.text('Fact A'), findsOneWidget);
    expect(find.text('Cue A'), findsOneWidget);

    await tester.tap(find.text('Fact A'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save reflection'));
    await tester.pumpAndSettle();

    expect(picked, isNotNull);
    expect(picked!.memoryFacts, ['Fact B']);
    expect(picked!.profileCues, ['Cue A']);
  });

  testWidgets('ReflectionDialog explains a fallback summary', (tester) async {
    const proposal = ReflectionProposal(
      summary: ['Conversation topic: hello'],
      memoryFacts: [],
      profileCues: [],
      usedFallback: true,
    );
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: ReflectionDialog(proposal: proposal)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Quick local summary'), findsOneWidget);
    expect(find.textContaining('No new memory facts proposed'), findsOneWidget);
  });
}
