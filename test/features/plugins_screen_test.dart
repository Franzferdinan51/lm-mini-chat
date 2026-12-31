import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lm_mini_chat/features/plugins/plugins_screen.dart';
import 'package:lm_mini_chat/services/mcp_client.dart';
import 'package:lm_mini_chat/services/notebook_service.dart';
import 'package:lm_mini_chat/services/plugin_market.dart';
import 'package:lm_mini_chat/services/plugin_service.dart';
import 'package:lm_mini_chat/services/system_profiles.dart';
import 'package:lm_mini_chat/state/mcp_provider.dart';
import 'package:lm_mini_chat/state/plugin_provider.dart';
import 'package:lm_mini_chat/theme/app_theme.dart';

class _FakeMcpClient extends McpClient {
  @override
  Future<List<McpTool>> listTools(McpServerConfig server) async => [
    McpTool(
      serverId: server.id,
      name: 'search_projects',
      description: 'Search projects',
      inputSchema: const {'type': 'object'},
    ),
  ];
}

class _FakePluginService extends PluginService {
  _FakePluginService() : super();

  final List<InstalledPlugin> installed = [];
  final List<String> installCalls = [];

  @override
  Future<List<InstalledPlugin>> loadInstalled() async => List.of(installed);

  @override
  Future<PluginInstallResult> install(HermesMarketPlugin plugin) async {
    installCalls.add(plugin.id);
    final record = InstalledPlugin(
      id: plugin.id,
      title: plugin.title,
      version: plugin.version,
      sha: plugin.sha,
      maintainer: plugin.maintainer,
      skillSlugs: const ['plugin-github-locker-github-locker'],
      mcpServerId: 'plugin-${plugin.id}',
      connectorName: 'github-locker',
      connectorUrl: 'https://github.locker/mcp',
      installedAt: DateTime.utc(2026, 12, 31),
    );
    installed.add(record);
    return PluginInstallResult(
      plugin: record,
      skills: const [
        NotebookSkill(
          slug: 'plugin-github-locker-github-locker',
          name: 'github-locker',
          description: 'Find open-source GitHub projects.',
          body: 'Use the connector.',
        ),
      ],
    );
  }

  @override
  Future<void> uninstall(String pluginId) async {
    installed.removeWhere((plugin) => plugin.id == pluginId);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FlutterSecureStorage.setMockInitialValues({});

  testWidgets('installs and removes a Hermes Market plugin', (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final service = _FakePluginService();
    final container = ProviderContainer(
      overrides: [
        pluginServiceProvider.overrideWithValue(service),
        mcpClientProvider.overrideWithValue(_FakeMcpClient()),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const PluginsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Hermes Market plugins'), findsOneWidget);
    expect(find.text('GitHub.Locker'), findsOneWidget);
    expect(find.text('Parallel Search'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'zzzz-no-match');
    await tester.pump();
    expect(find.text('No plugins match your search.'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'podcast');
    await tester.pump();
    expect(find.text('Listen Notes'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'github');
    await tester.pump();
    expect(find.text('GitHub.Locker'), findsOneWidget);
    expect(find.text('Parallel Search'), findsNothing);

    final card = find.ancestor(
      of: find.text('GitHub.Locker'),
      matching: find.byType(Card),
    );
    await tester.tap(find.descendant(of: card, matching: find.text('Install')));
    await tester.pumpAndSettle();
    expect(find.text('Install GitHub.Locker?'), findsOneWidget);
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(FilledButton),
      ),
    );
    await tester.pumpAndSettle();

    expect(service.installCalls, ['github-locker']);
    expect(find.text('Installed'), findsWidgets);
    final mcp = container.read(mcpControllerProvider);
    expect(mcp.servers, hasLength(1));
    expect(mcp.servers.single.id, 'plugin-github-locker');
    expect(mcp.servers.single.url, 'https://github.locker/mcp');

    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(find.text('Remove GitHub.Locker?'), findsOneWidget);
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(FilledButton),
      ),
    );
    await tester.pumpAndSettle();

    expect(service.installed, isEmpty);
    expect(container.read(mcpControllerProvider).servers, isEmpty);
    expect(find.text('Installed'), findsNothing);
  });

  testWidgets('pre-filters the catalog from an initial query', (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final container = ProviderContainer(
      overrides: [
        pluginServiceProvider.overrideWithValue(_FakePluginService()),
        mcpClientProvider.overrideWithValue(_FakeMcpClient()),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const PluginsScreen(initialQuery: 'Bot Shelf'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Bot Shelf'), findsWidgets);
    expect(find.text('GitHub.Locker'), findsNothing);
  });

  testWidgets('bot profile install dialog notes tools run without approval', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(800, 1800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final container = ProviderContainer(
      overrides: [
        pluginServiceProvider.overrideWithValue(_FakePluginService()),
        mcpClientProvider.overrideWithValue(_FakeMcpClient()),
      ],
    );
    addTearDown(container.dispose);
    await container
        .read(systemProfilesProvider.notifier)
        .addProfile(
          name: 'Ops bot',
          prompt: 'Run tasks with tools.',
          autoApproveTools: true,
        );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const PluginsScreen(initialQuery: 'Bot Shelf'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Install'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('This bot profile runs connector tools'),
      findsOneWidget,
    );
  });
}
