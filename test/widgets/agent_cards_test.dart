import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lm_mini_chat/features/chat/chat_controller.dart';
import 'package:lm_mini_chat/services/conversation_extras.dart';
import 'package:lm_mini_chat/services/loop_service.dart';
import 'package:lm_mini_chat/theme/app_theme.dart';
import 'package:lm_mini_chat/widgets/agent_cards.dart';
import 'package:lm_mini_chat/widgets/moa_presets_sheet.dart';

import '../helpers.dart';
import '../widget_helpers.dart';

class SeededChatController extends ChatController {
  SeededChatController(super.ref, ChatState seed) {
    state = seed;
  }

  @override
  void cycleTodoItem(int index) {
    final list = [...state.todos];
    if (index < 0 || index >= list.length) return;
    final cur = list[index];
    list[index] = cur.copyWith(
      status: cur.status == 'completed' ? 'pending' : 'completed',
    );
    state = state.copyWith(todos: list);
  }

  @override
  Future<void> clearTodos() async {
    state = state.copyWith(todos: const []);
  }

  @override
  void pauseLoop() {
    final l = state.loop;
    if (l == null) return;
    state = state.copyWith(loop: l.copyWith(paused: true));
  }

  @override
  void resumeLoop() {
    final l = state.loop;
    if (l == null) return;
    state = state.copyWith(loop: l.copyWith(paused: false));
  }

  @override
  Future<void> stopLoop() async {
    state = state.copyWith(clearLoop: true);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
  });

  testWidgets('AgentPlanCard renders and cycles and clears steps in portrait', (tester) async {
    await _pumpCardTree(tester, const ChatState(todos: [
      AgentTodoItem(content: 'Inspect repo'),
      AgentTodoItem(content: 'Write tests', status: 'in_progress'),
    ]), const [
      AgentPlanCard(),
    ]);
    expect(find.text('Agent plan · 0/2 done'), findsOneWidget);
    await tester.tap(find.text('Inspect repo'));
    await tester.pump();
    expect(find.text('Agent plan · 1/2 done'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byIcon(Icons.clear_all_rounded));
    await tester.pump();
    expect(find.text('Inspect repo'), findsNothing);
  });

  testWidgets('AgentGoalCard and AgentLoopCard fit landscape without overflow', (tester) async {
    final nextIso = DateTime.now()
        .add(const Duration(minutes: 4))
        .toIso8601String();
    await _pumpCardTree(
      tester,
      ChatState(
        goal: 'Finish shipping release with all tests green',
        goalPaused: true,
        loop: SessionLoop(
          prompt: 'Check CI build status every few minutes',
          interval: const Duration(minutes: 5),
          nextRunAtIso: nextIso,
        ),
      ),
      const [
        AgentGoalCard(),
        AgentLoopCard(),
        AgentQuickActionsPlaceholder(),
      ],
      size: const Size(844, 390),
    );

    expect(find.text('Goal (paused)'), findsOneWidget);
    expect(find.text('Resume'), findsOneWidget);
    expect(find.text('Loop paused'), findsNothing);
    expect(find.textContaining('Loop active'), findsOneWidget);

    // Tap Pause on loop card -> card switches to paused.
    await tester.tap(find.widgetWithText(TextButton, 'Pause'));
    await tester.pump();
    expect(find.textContaining('Loop paused'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byTooltip('Stop loop'));
    await tester.pump();
    expect(find.textContaining('Loop active'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AgentReviewBanner opens sheet and toggles selections', (tester) async {
    await _pumpCardTree(
      tester,
      const ChatState(
        pendingReview: LearningReviewProposal(
          summary: 'Review summary',
          memoryFacts: ['Fact A', 'Fact B'],
          userFacts: ['Profile fact'],
        ),
      ),
      const [AgentReviewBanner()],
    );

    expect(find.text('Review suggestions (3 updates)'), findsOneWidget);
    await tester.tap(find.text('Review'));
    await tester.pumpAndSettle();

    expect(find.text('Learning review'), findsOneWidget);
    expect(find.text('3 selected'), findsOneWidget);

    // Uncheck one memory item.
    await tester.tap(find.text('Save to memory').first);
    await tester.pumpAndSettle();
    expect(find.text('2 selected'), findsOneWidget);

    // Cancel closes sheet without applying.
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Learning review'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AgentNoticeBar renders notice and dismisses', (tester) async {
    await _pumpCardTree(
      tester,
      const ChatState(agentNotice: 'Goal achieved — automatic loop cleared.'),
      const [AgentNoticeBar()],
    );
    expect(find.textContaining('Goal achieved'), findsOneWidget);
    await tester.tap(find.byTooltip('Dismiss'));
    await tester.pump();
    expect(find.textContaining('Goal achieved'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('MoaPresetsSheet renders picker without overflow', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final db = memoryDb();
    addTearDown(db.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: screenOverrides(engine: FakeEngine(), db: db),
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: MoaPresetsSheet(pickerMode: true)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Off (single model)'), findsOneWidget);
    expect(find.text('Manage'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

class AgentQuickActionsPlaceholder extends StatelessWidget {
  const AgentQuickActionsPlaceholder({super.key});
  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

Future<void> _pumpCardTree(
  WidgetTester tester,
  ChatState seed,
  List<Widget> cards, {
  Size size = const Size(390, 844),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final db = memoryDb();
  addTearDown(db.close);
  final engine = FakeEngine();

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        ...screenOverrides(engine: engine, db: db),
        chatControllerProvider.overrideWith((ref) => SeededChatController(ref, seed)),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: cards,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}
