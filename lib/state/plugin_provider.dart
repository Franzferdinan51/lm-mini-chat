import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/mcp_client.dart';
import '../services/plugin_market.dart';
import '../services/plugin_service.dart';
import '../state/providers.dart';
import 'mcp_provider.dart';

final pluginServiceProvider = Provider<PluginService>((ref) {
  final service = PluginService(
    notebookService: ref.watch(notebookServiceProvider),
  );
  ref.onDispose(service.dispose);
  return service;
});

final pluginControllerProvider =
    StateNotifierProvider<PluginController, PluginState>((ref) {
      return PluginController(ref);
    });

class PluginState {
  const PluginState({
    this.installed = const [],
    this.loaded = false,
    this.busyIds = const {},
    this.errors = const {},
  });

  final List<InstalledPlugin> installed;
  final bool loaded;
  final Set<String> busyIds;
  final Map<String, String> errors;

  InstalledPlugin? installedFor(String pluginId) =>
      installed.where((plugin) => plugin.id == pluginId).firstOrNull;

  PluginState copyWith({
    List<InstalledPlugin>? installed,
    bool? loaded,
    Set<String>? busyIds,
    Map<String, String>? errors,
  }) {
    return PluginState(
      installed: installed ?? this.installed,
      loaded: loaded ?? this.loaded,
      busyIds: busyIds ?? this.busyIds,
      errors: errors ?? this.errors,
    );
  }
}

class PluginController extends StateNotifier<PluginState> {
  PluginController(this._ref) : super(const PluginState()) {
    _loadFuture = _load();
  }

  final Ref _ref;
  late final Future<void> _loadFuture;

  Future<void> _load() async {
    try {
      final installed = await _ref.read(pluginServiceProvider).loadInstalled();
      if (!mounted) return;
      state = state.copyWith(installed: installed, loaded: true);
    } catch (_) {
      if (mounted) state = state.copyWith(loaded: true);
    }
  }

  Future<void> refresh() async {
    await _loadFuture;
    try {
      final installed = await _ref.read(pluginServiceProvider).loadInstalled();
      if (!mounted) return;
      state = state.copyWith(installed: installed, loaded: true);
    } catch (_) {}
  }

  Future<void> install(HermesMarketPlugin plugin) async {
    await _loadFuture;
    if (state.busyIds.contains(plugin.id)) return;
    state = state.copyWith(
      busyIds: {...state.busyIds, plugin.id},
      errors: {...state.errors}..remove(plugin.id),
    );
    try {
      final result = await _ref.read(pluginServiceProvider).install(plugin);
      final mcp = _ref.read(mcpControllerProvider);
      final existing = mcp.servers
          .where((server) => server.id == result.plugin.mcpServerId)
          .firstOrNull;
      if (existing == null) {
        await _ref
            .read(mcpControllerProvider.notifier)
            .addServer(
              McpServerConfig(
                id: result.plugin.mcpServerId,
                name: plugin.title,
                url: result.plugin.connectorUrl,
                presetId: 'plugin:${plugin.id}',
              ),
            );
      }
      if (!mounted) return;
      final next = [
        result.plugin,
        ...state.installed.where((item) => item.id != plugin.id),
      ];
      state = state.copyWith(installed: next);
    } catch (e) {
      if (mounted) {
        var nextInstalled = state.installed;
        try {
          nextInstalled = await _ref
              .read(pluginServiceProvider)
              .loadInstalled();
        } catch (_) {}
        if (!mounted) return;
        state = state.copyWith(
          installed: nextInstalled,
          errors: {
            ...state.errors,
            plugin.id: e is PluginException ? e.message : '$e',
          },
        );
      }
      rethrow;
    } finally {
      if (mounted) {
        state = state.copyWith(busyIds: {...state.busyIds}..remove(plugin.id));
      }
    }
  }

  Future<void> uninstall(HermesMarketPlugin plugin) async {
    await _loadFuture;
    if (state.busyIds.contains(plugin.id)) return;
    state = state.copyWith(
      busyIds: {...state.busyIds, plugin.id},
      errors: {...state.errors}..remove(plugin.id),
    );
    try {
      final installed = state.installedFor(plugin.id);
      await _ref.read(pluginServiceProvider).uninstall(plugin.id);
      final serverId = installed?.mcpServerId ?? 'plugin-${plugin.id}';
      final mcp = _ref.read(mcpControllerProvider);
      if (mcp.servers.any((server) => server.id == serverId)) {
        await _ref.read(mcpControllerProvider.notifier).removeServer(serverId);
      }
      if (!mounted) return;
      state = state.copyWith(
        installed: state.installed
            .where((item) => item.id != plugin.id)
            .toList(),
      );
    } catch (e) {
      if (mounted) {
        state = state.copyWith(
          errors: {
            ...state.errors,
            plugin.id: e is PluginException ? e.message : '$e',
          },
        );
      }
      rethrow;
    } finally {
      if (mounted) {
        state = state.copyWith(busyIds: {...state.busyIds}..remove(plugin.id));
      }
    }
  }
}
