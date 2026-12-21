import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:lm_mini_chat/features/onboarding/onboarding_screen.dart';
import 'package:lm_mini_chat/services/model_service.dart';
import 'package:lm_mini_chat/services/server_discovery.dart';
import 'package:lm_mini_chat/state/providers.dart';

import '../helpers.dart';
import '../widget_helpers.dart';

class _SheetDiscovery extends ServerDiscoveryService {
  _SheetDiscovery(this.results)
      : super(client: StubHttpClient((_) async => throw UnimplementedError()));

  final List<DiscoveredServer> results;

  @override
  Future<List<DiscoveredServer>> discover({
    String? apiKey,
    void Function(int done, int total)? onProgress,
    bool Function()? isCancelled,
  }) async {
    onProgress?.call(1, 1);
    return results;
  }
}

http.StreamedResponse _modelsResponse() => http.StreamedResponse(
      Stream.value(utf8.encode(jsonEncode({
        'data': [
          {'id': 'muse-test'},
        ],
      }))),
      200,
      headers: const {'content-type': 'application/json'},
    );

void main() {
  setUp(enableSecureStorageMock);

  testWidgets('Discover server fills the endpoint and tests the connection',
      (tester) async {
    final discovery = _SheetDiscovery(const [
      DiscoveredServer(
        baseUrl: 'http://192.168.1.50:1234/v1',
        models: [ServerModel(id: 'muse-test')],
        latencyMs: 9,
        source: 'lan',
      ),
    ]);
    addTearDown(discovery.dispose);
    final stub = StubHttpClient((_) async => _modelsResponse());
    final container = await pumpSettingsScreen(
      tester,
      extra: [
        serverDiscoveryProvider.overrideWithValue(discovery),
        modelServiceProvider.overrideWithValue(ModelService(client: stub)),
      ],
    );

    await tester.tap(find.text('Discover server'));
    await tester.pumpAndSettle();
    expect(find.text('Find server'), findsOneWidget);
    expect(find.text('192.168.1.50:1234'), findsOneWidget);

    await tester.tap(find.text('192.168.1.50:1234'));
    await tester.pumpAndSettle();

    expect(container.read(settingsProvider).baseUrl,
        'http://192.168.1.50:1234/v1');
    expect(find.textContaining('Reachable'), findsOneWidget);
    expect(find.text('http://192.168.1.50:1234/v1'), findsOneWidget);
  });

  testWidgets('Setup wizard tile opens the replay wizard and closes back',
      (tester) async {
    final discovery = _SheetDiscovery(const []);
    addTearDown(discovery.dispose);
    final container = await pumpSettingsScreen(
      tester,
      extra: [serverDiscoveryProvider.overrideWithValue(discovery)],
    );
    expect(container.read(settingsProvider).baseUrl, kDefaultBaseUrl);

    await tester.tap(find.text('Setup wizard'));
    await tester.pumpAndSettle();
    expect(find.byType(OnboardingScreen), findsOneWidget);
    expect(find.text('Welcome to LM Mini Chat'), findsOneWidget);

    await tester.tap(find.byTooltip('Close setup'));
    await tester.pumpAndSettle();
    expect(find.byType(OnboardingScreen), findsNothing);
    expect(find.text('Settings'), findsWidgets);
  });
}
