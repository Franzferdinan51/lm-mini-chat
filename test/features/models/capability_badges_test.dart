import 'package:flutter_test/flutter_test.dart';
import 'package:lm_mini_chat/services/model_service.dart';
import 'package:lm_mini_chat/state/providers.dart';

import '../../helpers.dart';
import '../../widget_helpers.dart';

void main() {
  setUp(enableSecureStorageMock);

  testWidgets('F6: capability badges render and embeddings are separated',
      (tester) async {
    await pumpModelsScreen(
      tester,
      models: const ServerModelsState(
        models: [
          ServerModel(
            id: 'vision-chat',
            type: 'vlm',
            vision: true,
            trainedForToolUse: true,
            reasoning: true,
            format: 'gguf',
            quantName: 'Q4_K_M',
            paramsLabel: '35B',
            sizeBytes: 21474836480,
            maxContextLength: 262144,
          ),
          ServerModel(id: 'nomic-embed', type: 'embedding'),
        ],
        activeModelId: 'vision-chat',
      ),
    );

    expect(find.text('vision'), findsOneWidget);
    expect(find.text('tools'), findsOneWidget);
    expect(find.text('reasoning'), findsOneWidget);
    expect(find.text('Q4_K_M'), findsOneWidget);
    expect(find.text('35B'), findsOneWidget);
    expect(find.text('gguf'), findsOneWidget);
    expect(find.text('20.0 GB'), findsOneWidget);
    expect(find.text('ctx up to 262144'), findsOneWidget);
    expect(find.text('Embedding models'), findsOneWidget);
    expect(find.text('embedding'), findsOneWidget);
  });

  testWidgets('F5: load sheet shows size and sends chosen options',
      (tester) async {
    final container = await pumpModelsScreen(
      tester,
      models: const ServerModelsState(
        models: [
          ServerModel(
            id: 'big-model',
            sizeBytes: 5368709120,
            maxContextLength: 32768,
          ),
        ],
        activeModelId: 'big-model',
      ),
    );
    final fake =
        container.read(serverModelsProvider.notifier) as FakeModelsController;
    fake.loadAccepted = true;

    await tester.tap(find.byTooltip('Ask server to load this model'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('On disk: 5.0 GB'), findsOneWidget);
    expect(find.textContaining('Max context: 32768'), findsOneWidget);

    await tester.tap(find.text('Load model'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(fake.lastLoadOptions, isNotNull);
    expect(find.text('Server is loading big-model.'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });
}
