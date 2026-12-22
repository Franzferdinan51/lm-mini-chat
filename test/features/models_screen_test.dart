import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lm_mini_chat/services/model_service.dart';
import 'package:lm_mini_chat/state/providers.dart';

import '../helpers.dart';
import '../widget_helpers.dart';

void main() {
  setUp(enableSecureStorageMock);

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  testWidgets('loading state shows a spinner and the endpoint', (tester) async {
    await pumpModelsScreen(
      tester,
      models: const ServerModelsState(isLoading: true),
    );
    expect(find.byType(CircularProgressIndicator), findsWidgets);
    expect(find.textContaining('Connecting to'), findsOneWidget);
  });

  testWidgets('error state explains the failure and Retry calls refresh',
      (tester) async {
    final container = await pumpModelsScreen(
      tester,
      models: const ServerModelsState(error: 'Host is unreachable'),
    );
    expect(find.text('Could not list models'), findsOneWidget);
    expect(find.text('Host is unreachable'), findsOneWidget);
    expect(find.textContaining('LM Studio'), findsOneWidget);

    final fake =
        container.read(serverModelsProvider.notifier) as FakeModelsController;
    final before = fake.refreshCount;
    await tester.tap(find.text('Retry'));
    await tester.pump();
    expect(fake.refreshCount, before + 1);
  });

  testWidgets('empty state tells the user to load a model', (tester) async {
    await pumpModelsScreen(tester, models: const ServerModelsState());
    expect(find.text('No models reported'), findsOneWidget);
    expect(find.textContaining('Load a model in LM Studio'), findsOneWidget);
  });

  testWidgets('list shows connection card, active tag, ownership, and switches',
      (tester) async {
    final container = await pumpModelsScreen(
      tester,
      models: const ServerModelsState(
        models: [
          ServerModel(id: 'qwen-chat', ownedBy: 'local-owner'),
          ServerModel(id: 'nomic-embed-text'),
        ],
        activeModelId: 'qwen-chat',
      ),
    );

    expect(find.text('qwen-chat'), findsOneWidget);
    expect(find.text('nomic-embed-text'), findsOneWidget);
    expect(find.text('2 models'), findsOneWidget);
    expect(find.text('Active'), findsOneWidget);
    expect(find.text('embedding'), findsOneWidget);
    expect(find.text('local-owner'), findsOneWidget);

    await tester.tap(find.text('nomic-embed-text'));
    await settle(tester);
    expect(
        container.read(serverModelsProvider).activeModelId, 'nomic-embed-text');
    expect(find.text('Using nomic-embed-text'), findsOneWidget);
    final fake =
        container.read(serverModelsProvider.notifier) as FakeModelsController;
    expect(fake.selectCount, 1);
    // Let the snackbar's auto-dismiss timer elapse.
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  testWidgets('load request reports server support in a snackbar',
      (tester) async {
    final container = await pumpModelsScreen(
      tester,
      models: const ServerModelsState(
        models: [ServerModel(id: 'big-model')],
        activeModelId: 'big-model',
      ),
    );
    final fake =
        container.read(serverModelsProvider.notifier) as FakeModelsController;
    fake.loadAccepted = false;

    await tester.tap(find.byTooltip('Ask server to load this model'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await settle(tester);
    // F5: the load-options sheet opens first; confirm the load there.
    expect(find.text('Load model'), findsOneWidget);
    await tester.tap(find.text('Load model'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await settle(tester);
    expect(find.textContaining('does not support remote load requests'),
        findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  testWidgets('loaded models show an unload button that calls the controller',
      (tester) async {
    final container = await pumpModelsScreen(
      tester,
      models: const ServerModelsState(
        models: [ServerModel(id: 'big-model')],
        activeModelId: 'big-model',
        loadedInstances: {
          'big-model': ['big-model:1'],
        },
      ),
    );
    final fake =
        container.read(serverModelsProvider.notifier) as FakeModelsController;

    expect(find.text('in memory'), findsOneWidget);
    expect(find.byTooltip('Ask server to load this model'), findsNothing);

    await tester.tap(find.byTooltip('Unload from memory'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(fake.unloadCount, 1);
    expect(find.text('Unloaded big-model from memory.'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  testWidgets('failed unload reports the error in a snackbar', (tester) async {
    final container = await pumpModelsScreen(
      tester,
      models: const ServerModelsState(
        models: [ServerModel(id: 'big-model')],
        activeModelId: 'big-model',
        loadedInstances: {
          'big-model': ['big-model:1'],
        },
      ),
    );
    final fake =
        container.read(serverModelsProvider.notifier) as FakeModelsController;
    fake.unloadAccepted = false;

    await tester.tap(find.byTooltip('Unload from memory'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Could not unload big-model.'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  testWidgets('load request success message is shown', (tester) async {
    final container = await pumpModelsScreen(
      tester,
      models: const ServerModelsState(
        models: [ServerModel(id: 'big-model')],
        activeModelId: 'big-model',
      ),
    );
    final fake =
        container.read(serverModelsProvider.notifier) as FakeModelsController;
    fake.loadAccepted = true;

    await tester.tap(find.byTooltip('Ask server to load this model'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    // F5: confirm in the load-options sheet.
    await tester.tap(find.text('Load model'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Server is loading big-model.'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  testWidgets('filter narrows the list and clearing restores it',
      (tester) async {
    await pumpModelsScreen(
      tester,
      models: const ServerModelsState(
        models: [
          ServerModel(id: 'qwen-chat'),
          ServerModel(id: 'llama-chat'),
        ],
        activeModelId: 'qwen-chat',
      ),
    );

    await tester.enterText(find.byType(TextField), 'llama');
    await tester.pump();
    expect(find.text('llama-chat'), findsOneWidget);
    expect(find.text('qwen-chat'), findsNothing);

    await tester.tap(find.byTooltip('Clear filter'));
    await tester.pump();
    expect(find.text('qwen-chat'), findsOneWidget);
    expect(find.text('llama-chat'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'nomatch');
    await tester.pump();
    expect(find.textContaining('No model matches'), findsOneWidget);
  });

  testWidgets('refresh action calls the controller', (tester) async {
    final container = await pumpModelsScreen(
      tester,
      models: const ServerModelsState(
        models: [ServerModel(id: 'm')],
        activeModelId: 'm',
      ),
    );
    final fake =
        container.read(serverModelsProvider.notifier) as FakeModelsController;
    final before = fake.refreshCount;
    // ModelsScreen itself triggers one refresh on first frame.
    expect(before, greaterThanOrEqualTo(1));
    await tester.tap(find.byTooltip('Refresh list'));
    await tester.pump();
    expect(fake.refreshCount, before + 1);
  });
}
