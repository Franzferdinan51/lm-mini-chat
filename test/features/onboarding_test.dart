import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lm_mini_chat/features/onboarding/onboarding_screen.dart';
import 'package:lm_mini_chat/services/model_service.dart';
import 'package:lm_mini_chat/services/server_discovery.dart';
import 'package:lm_mini_chat/state/providers.dart';
import 'package:lm_mini_chat/theme/app_theme.dart';

import '../helpers.dart';
import '../widget_helpers.dart';

class _FakeDiscovery extends ServerDiscoveryService {
  _FakeDiscovery(this.results)
      : super(client: StubHttpClient((_) async => throw UnimplementedError()));

  final List<DiscoveredServer> results;
  int calls = 0;

  @override
  Future<List<DiscoveredServer>> discover({
    String? apiKey,
    void Function(int done, int total)? onProgress,
    bool Function()? isCancelled,
  }) async {
    calls++;
    onProgress?.call(1, 1);
    return results;
  }
}

class _OnboardingModels extends FakeModelsController {
  _OnboardingModels(Ref ref)
      : super(
          ref,
          initial: const ServerModelsState(models: [
            ServerModel(id: 'qwen-test'),
            ServerModel(id: 'muse-test'),
            ServerModel(id: 'text-embedding-test'),
          ]),
        );

  @override
  Future<void> refresh() async {
    refreshCount++;
    state = state.copyWith(
      models: const [
        ServerModel(id: 'qwen-test'),
        ServerModel(id: 'muse-test'),
        ServerModel(id: 'text-embedding-test'),
      ],
      activeModelId: 'qwen-test',
      isLoading: false,
      clearError: true,
    );
  }
}

Future<ProviderContainer> pumpWizard(
  WidgetTester tester, {
  required _FakeDiscovery discovery,
  Size size = const Size(800, 1200),
  bool replay = false,
}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final container = ProviderContainer(
    overrides: [
      serverDiscoveryProvider.overrideWithValue(discovery),
      serverModelsProvider.overrideWith((ref) => _OnboardingModels(ref)),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: AppTheme.light(),
        home: OnboardingScreen(replay: replay),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

void main() {
  setUp(enableSecureStorageMock);

  DiscoveredServer sampleServer() => const DiscoveredServer(
        baseUrl: 'http://192.168.1.50:1234/v1',
        models: [
          ServerModel(id: 'qwen-test'),
          ServerModel(id: 'muse-test'),
        ],
        latencyMs: 12,
        source: 'lan',
      );

  testWidgets('first-run wizard discovers a server, picks a model and starts',
      (tester) async {
    final discovery = _FakeDiscovery([sampleServer()]);
    addTearDown(discovery.dispose);
    final container = await pumpWizard(tester, discovery: discovery);

    expect(find.text('Welcome to LM Mini Chat'), findsOneWidget);
    await tester.tap(find.text('Get started'));
    await tester.pumpAndSettle();

    expect(discovery.calls, 1);
    expect(find.text('Found on your network'), findsOneWidget);
    expect(find.text('192.168.1.50:1234'), findsOneWidget);
    expect(find.text('2 chat models'), findsOneWidget);

    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(find.text('Pick a model'), findsOneWidget);
    expect(find.text('qwen-test'), findsOneWidget);
    expect(find.text('muse-test'), findsOneWidget);
    // Embedding models are not offered as chat choices in onboarding.
    expect(find.text('text-embedding-test'), findsNothing);

    await tester.tap(find.text('muse-test'));
    await tester.pumpAndSettle();
    expect(container.read(serverModelsProvider).activeModelId, 'muse-test');

    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(find.text('Choose your assistant'), findsOneWidget);
    expect(find.text('DuckBot'), findsWidgets);
    expect(find.text('Start chatting'), findsOneWidget);

    await tester.tap(find.text('Start chatting'));
    await tester.pumpAndSettle();
    final settings = container.read(settingsProvider);
    expect(settings.onboardingComplete, isTrue);
    expect(settings.baseUrl, 'http://192.168.1.50:1234/v1');
    expect(settings.apiKey, isNull);
    expect(
      await const FlutterSecureStorage()
          .read(key: 'settings.onboardingComplete.v1'),
      'true',
    );
  });

  testWidgets('manual URL is normalized and saved', (tester) async {
    final discovery = _FakeDiscovery(const []);
    addTearDown(discovery.dispose);
    final container = await pumpWizard(tester, discovery: discovery);

    await tester.tap(find.text('Get started'));
    await tester.pumpAndSettle();
    expect(find.text('No server found yet'), findsOneWidget);

    final urlField = find.byType(TextField).first;
    await tester.ensureVisible(urlField);
    await tester.enterText(urlField, '192.168.9.12:1234');
    final useButton = find.text('Use this URL');
    await tester.ensureVisible(useButton);
    await tester.tap(useButton);
    await tester.pumpAndSettle();

    expect(container.read(settingsProvider).baseUrl,
        'http://192.168.9.12:1234/v1');
    expect(find.textContaining('Selected: 192.168.9.12'), findsOneWidget);
  });

  testWidgets('invalid manual URL shows an error and is not saved',
      (tester) async {
    final discovery = _FakeDiscovery(const []);
    addTearDown(discovery.dispose);
    final container = await pumpWizard(tester, discovery: discovery);

    await tester.tap(find.text('Get started'));
    await tester.pumpAndSettle();
    final urlField = find.byType(TextField).first;
    await tester.ensureVisible(urlField);
    await tester.enterText(urlField, '://nope');
    final useButton = find.text('Use this URL');
    await tester.ensureVisible(useButton);
    await tester.tap(useButton);
    await tester.pumpAndSettle();

    expect(find.textContaining('Enter a valid address'), findsOneWidget);
    expect(container.read(settingsProvider).baseUrl, kDefaultBaseUrl);
  });

  testWidgets('Skip setup completes onboarding with defaults', (tester) async {
    final discovery = _FakeDiscovery([sampleServer()]);
    addTearDown(discovery.dispose);
    final container = await pumpWizard(tester, discovery: discovery);

    await tester.tap(find.text('Skip setup'));
    await tester.pumpAndSettle();
    expect(container.read(settingsProvider).onboardingComplete, isTrue);
    expect(container.read(settingsProvider).baseUrl, kDefaultBaseUrl);
  });

  testWidgets('Android-style multi-host scan lets the user choose a server',
      (tester) async {
    final discovery = _FakeDiscovery([
      sampleServer(),
      const DiscoveredServer(
        baseUrl: 'http://192.168.1.77:11434/v1',
        models: [],
        latencyMs: 20,
        source: 'lan',
        requiresAuth: true,
      ),
    ]);
    addTearDown(discovery.dispose);
    final container = await pumpWizard(tester, discovery: discovery);

    await tester.tap(find.text('Get started'));
    await tester.pumpAndSettle();
    expect(find.text('Found on your network'), findsOneWidget);
    expect(find.text('192.168.1.77:11434'), findsOneWidget);
    expect(find.text('API key required'), findsOneWidget);

    // Nothing selected yet on a multi-result scan: Continue stays disabled.
    final continueButton = tester
        .widget<FilledButton>(find.widgetWithText(FilledButton, 'Continue'));
    expect(continueButton.onPressed, isNull);

    await tester.tap(find.text('192.168.1.77:11434'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(container.read(settingsProvider).baseUrl,
        'http://192.168.1.77:11434/v1');
    expect(find.text('Pick a model'), findsOneWidget);
  });

  testWidgets('wizard fits a short landscape viewport without overflow',
      (tester) async {
    final discovery = _FakeDiscovery([sampleServer()]);
    addTearDown(discovery.dispose);
    await pumpWizard(tester, discovery: discovery, size: const Size(844, 390));
    expect(tester.takeException(), isNull);

    await tester.ensureVisible(find.text('Get started'));
    await tester.tap(find.text('Get started'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Found on your network'), findsOneWidget);
  });

  testWidgets('replay mode closes back to the previous screen', (tester) async {
    final discovery = _FakeDiscovery([sampleServer()]);
    addTearDown(discovery.dispose);
    await tester.binding.setSurfaceSize(const Size(800, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final container = ProviderContainer(
      overrides: [
        serverDiscoveryProvider.overrideWithValue(discovery),
        serverModelsProvider.overrideWith((ref) => _OnboardingModels(ref)),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const OnboardingScreen(replay: true),
                    ),
                  ),
                  child: const Text('Open setup'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open setup'));
    await tester.pumpAndSettle();
    expect(find.byType(OnboardingScreen), findsOneWidget);
    expect(find.byTooltip('Close setup'), findsOneWidget);

    await tester.tap(find.text('Skip setup'));
    await tester.pumpAndSettle();
    expect(find.byType(OnboardingScreen), findsNothing);
    expect(find.text('Open setup'), findsOneWidget);
  });
}
