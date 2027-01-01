import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lm_mini_chat/services/notebook_service.dart';
import 'package:lm_mini_chat/services/routine_service.dart';
import 'package:lm_mini_chat/state/providers.dart';
import 'package:lm_mini_chat/theme/app_theme.dart';
import 'package:lm_mini_chat/widgets/notebook_sheet.dart';
import 'package:lm_mini_chat/widgets/routine_sheet.dart';
import 'package:material_ui/material_ui.dart';

import '../widget_helpers.dart';

/// In-memory [NotebookService] so the Skills tab never touches the filesystem.
class _MemoryNotebookService extends NotebookService {
  _MemoryNotebookService({
    required this.skills,
    required this.usage,
    required this.suggestions,
  }) : super(
         directoryProvider: () async =>
             throw StateError('no notebook directory in widget tests'),
       );

  final List<NotebookSkill> skills;
  final Map<String, SkillUsage> usage;
  final List<SkillCuratorSuggestion> suggestions;

  int listSkillsCalls = 0;
  int curatorCalls = 0;

  @override
  Future<List<NoteSummary>> listNotes({int limit = 14}) async => const [];

  @override
  Future<List<NotebookReminder>> listReminders() async => const [];

  @override
  Future<List<NotebookSkill>> listSkills() async {
    listSkillsCalls++;
    return skills;
  }

  @override
  Future<Map<String, SkillUsage>> skillUsage() async => usage;

  @override
  Future<List<SkillCuratorSuggestion>> curateSkills({DateTime? now}) async {
    curatorCalls++;
    return suggestions;
  }
}

Future<ProviderContainer> _pumpNotebookSheet(
  WidgetTester tester, {
  required _MemoryNotebookService service,
  required Size size,
}) async {
  final container = ProviderContainer(
    overrides: [notebookServiceProvider.overrideWithValue(service)],
  );
  addTearDown(container.dispose);
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(body: NotebookSheet(initialTab: 2)),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

Future<RoutineService> _seededRoutines() async {
  final service = RoutineService(
    inMemory: true,
    now: () => DateTime(2026, 1, 1, 8, 0),
  );
  await service.add(
    title: 'Morning brief',
    prompt: 'Summarize what changed overnight.',
    intervalMinutes: 60,
  );
  await service.add(
    title: 'Tent check',
    prompt: 'Check the tent sensors and report.',
    intervalMinutes: 30,
  );
  return service;
}

Future<void> _pumpRoutineSheet(
  WidgetTester tester, {
  required RoutineService service,
  required Size size,
}) async {
  final container = ProviderContainer(
    overrides: [routineServiceProvider.overrideWithValue(service)],
  );
  addTearDown(container.dispose);
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () => showRoutineSheet(context),
                child: const Text('Open routines'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.tap(find.text('Open routines'));
  await tester.pumpAndSettle();
}

void main() {
  setUp(enableSecureStorageMock);

  group('NotebookSheet skills tab', () {
    testWidgets('renders skills and usage, then runs the curator check',
        (tester) async {
      final service = _MemoryNotebookService(
        skills: const [
          NotebookSkill(
            slug: 'plant-check',
            name: 'Plant Check',
            description: 'Inspect tent conditions before advising',
            body: 'Read the sensors first.',
          ),
          NotebookSkill(
            slug: 'trip-plan',
            name: 'Trip Plan',
            description: 'Plan a route before driving',
            body: 'Pack light.',
          ),
        ],
        usage: {
          'plant-check': SkillUsage(uses: 3, lastUsed: DateTime(2026, 12, 20)),
        },
        suggestions: const [
          SkillCuratorSuggestion(
            kind: 'unused',
            title: 'Trip Plan',
            detail: 'Never loaded in 45 days. Consider deleting or updating it.',
          ),
        ],
      );

      await _pumpNotebookSheet(
        tester,
        service: service,
        size: const Size(390, 844),
      );

      expect(tester.takeException(), isNull);
      expect(service.listSkillsCalls, greaterThanOrEqualTo(1));
      expect(find.text('Curator check'), findsOneWidget);
      expect(find.text('Plant Check'), findsOneWidget);
      expect(find.textContaining('3 uses'), findsOneWidget);
      expect(find.textContaining('last used 12/20'), findsOneWidget);

      await tester.tap(find.text('Curator check'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(service.curatorCalls, 1);
      expect(find.text('Skill curator'), findsOneWidget);
      expect(
        find.textContaining('Never loaded in 45 days'),
        findsOneWidget,
      );
      expect(find.text('Done'), findsOneWidget);

      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('Skill curator'), findsNothing);
      // Curating is advisory: the skills list is unchanged afterwards.
      expect(find.text('Plant Check'), findsOneWidget);
      expect(service.skills, hasLength(2));
      expect(find.textContaining('3 uses'), findsOneWidget);

      // The second skill card sits below the fold; scroll the sheet list.
      await tester.drag(find.byType(ListView).first, const Offset(0, -260));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Trip Plan'), findsOneWidget);
    });

    testWidgets('lays out in landscape without overflow', (tester) async {
      final service = _MemoryNotebookService(
        skills: const [
          NotebookSkill(
            slug: 'plant-check',
            name: 'Plant Check',
            description: 'Inspect tent conditions before advising',
            body: 'Read the sensors first.',
          ),
        ],
        usage: {
          'plant-check': SkillUsage(uses: 2, lastUsed: DateTime(2026, 12, 21)),
        },
        suggestions: const [],
      );

      await _pumpNotebookSheet(
        tester,
        service: service,
        size: const Size(844, 390),
      );

      expect(tester.takeException(), isNull);
      expect(find.text('Curator check'), findsOneWidget);
      expect(find.text('Plant Check'), findsOneWidget);

      await tester.tap(find.text('Curator check'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Skill curator'), findsOneWidget);
      expect(
        find.textContaining('never edits or deletes a skill'),
        findsOneWidget,
      );

      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      expect(find.text('Skill curator'), findsNothing);
    });
  });

  group('RoutineSheet', () {
    testWidgets('lists routines in portrait and opens the add dialog',
        (tester) async {
      final service = await _seededRoutines();
      await _pumpRoutineSheet(
        tester,
        service: service,
        size: const Size(390, 844),
      );

      expect(tester.takeException(), isNull);
      expect(find.text('Scheduled routines'), findsOneWidget);
      expect(find.text('Morning brief'), findsOneWidget);
      expect(find.text('Tent check'), findsOneWidget);
      expect(find.textContaining('Every hour'), findsOneWidget);
      expect(find.textContaining('Every 30 min'), findsOneWidget);

      await tester.tap(find.text('Add'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('New routine'), findsOneWidget);
      expect(find.byType(TextField), findsNWidgets(2));
      expect(find.text('Title'), findsOneWidget);
      expect(find.text('Prompt'), findsOneWidget);
      expect(find.text('Save routine'), findsOneWidget);

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('New routine'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('lays out in landscape and its dialog scrolls', (tester) async {
      final service = await _seededRoutines();
      await _pumpRoutineSheet(
        tester,
        service: service,
        size: const Size(844, 390),
      );

      expect(tester.takeException(), isNull);
      expect(find.text('Scheduled routines'), findsOneWidget);
      expect(find.text('Morning brief'), findsOneWidget);

      await tester.tap(find.text('Add'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('New routine'), findsOneWidget);
      expect(find.byType(TextField), findsNWidgets(2));
      // The dialog body is scrollable, so the repeat choices stay reachable.
      expect(find.text('Daily'), findsOneWidget);
      await tester.drag(
        find.byType(SingleChildScrollView).last,
        const Offset(0, -160),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('New routine'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}
