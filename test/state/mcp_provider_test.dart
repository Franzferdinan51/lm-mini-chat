import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lm_mini_chat/services/mcp_client.dart';
import 'package:lm_mini_chat/state/mcp_provider.dart';

class _ScriptedMcpClient extends McpClient {
  final Map<String, Completer<List<McpTool>>> pending = {};

  @override
  Future<List<McpTool>> listTools(McpServerConfig server) {
    if (server.url == 'https://one.example/mcp') {
      final completer = Completer<List<McpTool>>();
      pending['one'] = completer;
      return completer.future;
    }
    return Future.value([
      McpTool(
        serverId: server.id,
        name: 'from_new_server',
        description: 'new',
        inputSchema: const {'type': 'object'},
      ),
    ]);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
  });

  test('a stale tool refresh cannot overwrite a newer server config', () async {
    final client = _ScriptedMcpClient();
    final container = ProviderContainer(
      overrides: [mcpClientProvider.overrideWithValue(client)],
    );
    addTearDown(container.dispose);
    final controller = container.read(mcpControllerProvider.notifier);

    final added = await controller.addServer(
      const McpServerConfig(
        id: 'srv',
        name: 'Server',
        url: 'https://one.example/mcp',
      ),
      refresh: false,
    );

    final staleRefresh = controller.refreshTools('srv');
    await pumpEventQueue();
    expect(client.pending['one'], isNotNull);

    await controller.updateServer(
      added.copyWith(url: 'https://two.example/mcp'),
      refresh: false,
    );
    await controller.refreshTools('srv');

    expect(
      container.read(mcpControllerProvider).tools['srv']!.single.name,
      'from_new_server',
    );

    client.pending['one']!.complete([
      const McpTool(
        serverId: 'srv',
        name: 'from_old_server',
        description: 'old',
        inputSchema: {'type': 'object'},
      ),
    ]);
    await staleRefresh;
    await pumpEventQueue();

    final state = container.read(mcpControllerProvider);
    expect(state.tools['srv']!.single.name, 'from_new_server');
    expect(state.isLoading, isFalse);
  });
}
