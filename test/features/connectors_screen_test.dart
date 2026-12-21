import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lm_mini_chat/features/connectors/connectors_screen.dart';
import 'package:lm_mini_chat/services/mcp_client.dart';
import 'package:lm_mini_chat/state/mcp_provider.dart';
import 'package:lm_mini_chat/theme/app_theme.dart';

class _FakeMcpClient extends McpClient {
  @override
  Future<List<McpTool>> listTools(McpServerConfig server) async => [
        McpTool(
          serverId: server.id,
          name: 'list_items',
          description: 'List items',
          inputSchema: const {'type': 'object'},
        ),
      ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FlutterSecureStorage.setMockInitialValues({});

  testWidgets('shows popular connectors and can add one', (tester) async {
    final container = ProviderContainer(
      overrides: [
        mcpClientProvider.overrideWithValue(_FakeMcpClient()),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const ConnectorsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Popular connectors'), findsOneWidget);
    expect(find.text('GitHub'), findsOneWidget);
    expect(find.text('Notion'), findsOneWidget);

    await tester.tap(find.text('Add').first);
    await tester.pumpAndSettle();
    expect(find.text('Connect GitHub'), findsOneWidget);

    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    final state = container.read(mcpControllerProvider);
    expect(state.servers, hasLength(1));
    expect(state.servers.single.name, 'GitHub');
    expect(state.servers.single.url, contains('githubcopilot.com'));
  });
}
