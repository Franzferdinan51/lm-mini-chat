import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lm_mini_chat/data/chat_db.dart';
import 'package:lm_mini_chat/features/chat/chat_screen.dart';
import 'package:lm_mini_chat/features/models/models_screen.dart';
import 'package:lm_mini_chat/features/settings/settings_screen.dart';
import 'package:lm_mini_chat/state/providers.dart';
import 'package:lm_mini_chat/services/conversation_extras.dart';
import 'package:lm_mini_chat/services/moa_service.dart';
import 'package:lm_mini_chat/services/routine_service.dart';
import 'package:lm_mini_chat/theme/app_theme.dart';

import 'helpers.dart';

/// Common app-level overrides (in-memory DB, fake engine, fake models).
List<Override> screenOverrides({
  required FakeEngine engine,
  required ChatDb db,
  ServerModelsState models = defaultTestModels,
  List<Override> extra = const [],
}) => [
  chatDbProvider.overrideWithValue(db),
  engineProvider.overrideWithValue(engine),
  serverModelsProvider.overrideWith(
    (ref) => FakeModelsController(ref, initial: models),
  ),
  notebookServiceProvider.overrideWithValue(testNotebookService()),
  conversationExtrasProvider.overrideWithValue(
    ConversationExtrasStore(inMemory: true),
  ),
  routineServiceProvider.overrideWithValue(RoutineService(inMemory: true)),
  moaPresetStoreProvider.overrideWithValue(MoaPresetStore(inMemory: true)),
  ...extra,
];

void enableSecureStorageMock([Map<String, String> initial = const {}]) {
  TestWidgetsFlutterBinding.ensureInitialized();
  FlutterSecureStorage.setMockInitialValues(Map<String, String>.of(initial));
}

Future<ProviderContainer> pumpChatScreen(
  WidgetTester tester, {
  FakeEngine? engine,
  ChatDb? db,
  ServerModelsState models = defaultTestModels,
  List<Override> extra = const [],
}) async {
  final e = engine ?? FakeEngine();
  final d = db ?? memoryDb();
  final container = ProviderContainer(
    overrides: screenOverrides(engine: e, db: d, models: models, extra: extra),
  );
  addTearDown(() async {
    container.dispose();
    e.dispose();
    await d.close();
  });
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(theme: AppTheme.light(), home: const ChatScreen()),
    ),
  );
  await tester.pump();
  return container;
}

Future<ProviderContainer> pumpModelsScreen(
  WidgetTester tester, {
  FakeEngine? engine,
  ChatDb? db,
  ServerModelsState models = defaultTestModels,
}) async {
  final e = engine ?? FakeEngine();
  final d = db ?? memoryDb();
  final container = ProviderContainer(
    overrides: screenOverrides(engine: e, db: d, models: models),
  );
  addTearDown(() async {
    container.dispose();
    e.dispose();
    await d.close();
  });
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(theme: AppTheme.light(), home: const ModelsScreen()),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  return container;
}

Future<ProviderContainer> pumpSettingsScreen(
  WidgetTester tester, {
  FakeEngine? engine,
  ChatDb? db,
  ServerModelsState models = defaultTestModels,
  List<Override> extra = const [],
  Size surfaceSize = const Size(800, 2800),
}) async {
  final e = engine ?? FakeEngine();
  final d = db ?? memoryDb();
  final container = ProviderContainer(
    overrides: screenOverrides(engine: e, db: d, models: models, extra: extra),
  );
  addTearDown(() async {
    container.dispose();
    e.dispose();
    await d.close();
    await tester.binding.setSurfaceSize(null);
  });
  // The settings page is long; give it a tall viewport so every section is
  // laid out in the test.
  await tester.binding.setSurfaceSize(surfaceSize);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(theme: AppTheme.light(), home: const SettingsScreen()),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  return container;
}
