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
      overrides: [mcpClientProvider.overrideWithValue(_FakeMcpClient())],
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
    await tester.scrollUntilVisible(
      find.text('Notion'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Notion'), findsOneWidget);

    final notionCard = find.ancestor(
      of: find.text('Notion'),
      matching: find.byType(Card),
    );
    await tester.tap(
      find.descendant(of: notionCard, matching: find.text('Add')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Connect Notion'), findsOneWidget);

    await tester.tap(find.text('Save token'));
    await tester.pumpAndSettle();

    final state = container.read(mcpControllerProvider);
    expect(state.servers, hasLength(1));
    expect(state.servers.single.name, 'Notion');
    expect(state.servers.single.url, contains('mcp.notion.com'));
  });

  testWidgets('connector search surfaces Hermes Marketplace plugins', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(800, 1800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final container = ProviderContainer(
      overrides: [mcpClientProvider.overrideWithValue(_FakeMcpClient())],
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

    await tester.enterText(find.byType(TextField), 'Bot Shelf');
    await tester.pump();

    expect(find.text('Hermes Marketplace'), findsOneWidget);
    expect(find.text('Bot Shelf'), findsWidgets);
  });
}
