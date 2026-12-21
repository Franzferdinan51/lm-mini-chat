import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../services/mcp_client.dart';

final mcpClientProvider = Provider<McpClient>((ref) => McpClient());

final mcpControllerProvider =
    StateNotifierProvider<McpController, McpState>((ref) {
  return McpController(ref);
});

class McpState {
  const McpState({
    this.servers = const [],
    this.tools = const {},
    this.errors = const {},
    this.isLoading = false,
    this.loaded = false,
  });

  final List<McpServerConfig> servers;

  /// Tools keyed by server id.
  final Map<String, List<McpTool>> tools;
  final Map<String, String> errors;
  final bool isLoading;
  final bool loaded;

  List<McpTool> get enabledTools => [
        for (final server in servers)
          if (server.enabled) ...?tools[server.id],
      ];

  McpState copyWith({
    List<McpServerConfig>? servers,
    Map<String, List<McpTool>>? tools,
    Map<String, String>? errors,
    bool? isLoading,
    bool? loaded,
  }) {
    return McpState(
      servers: servers ?? this.servers,
      tools: tools ?? this.tools,
      errors: errors ?? this.errors,
      isLoading: isLoading ?? this.isLoading,
      loaded: loaded ?? this.loaded,
    );
  }
}

class McpController extends StateNotifier<McpState> {
  McpController(this._ref) : super(const McpState()) {
    unawaited(_load());
  }

  final Ref _ref;
  static const _storage = FlutterSecureStorage();
  static const _key = 'mcp.servers.v1';

  Future<void> _load() async {
    try {
      final raw = await _storage.read(key: _key);
      final servers = <McpServerConfig>[];
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          for (final item in decoded) {
            if (item is Map) {
              final server = McpServerConfig.fromJson(
                Map<String, dynamic>.from(item),
              );
              if (server.id.isNotEmpty && server.url.isNotEmpty) {
                servers.add(server);
              }
            }
          }
        }
      }
      if (!mounted) return;
      state = state.copyWith(servers: servers, loaded: true);
      if (servers.isNotEmpty) unawaited(refreshAll());
    } catch (_) {
      if (mounted) state = state.copyWith(loaded: true);
    }
  }

  Future<void> _persist() async {
    try {
      await _storage.write(
        key: _key,
        value: jsonEncode(state.servers.map((s) => s.toJson()).toList()),
      );
    } catch (_) {
      // Secure storage unavailable: the session still works in memory.
    }
  }

  Future<void> addServer(McpServerConfig server) async {
    final presetId = server.presetId;
    final id = server.id.isNotEmpty
        ? server.id
        : (presetId != null && presetId.isNotEmpty
            ? presetId
            : 'mcp_${DateTime.now().microsecondsSinceEpoch}');
    final created = McpServerConfig(
      id: id,
      name: server.name,
      url: server.url,
      token: server.token,
      enabled: server.enabled,
      presetId: server.presetId,
    );
    state = state.copyWith(servers: [...state.servers, created]);
    await _persist();
    unawaited(refreshTools(id));
  }

  Future<void> updateServer(McpServerConfig server) async {
    state = state.copyWith(
      servers: [
        for (final s in state.servers)
          if (s.id == server.id) server else s,
      ],
    );
    await _persist();
    unawaited(refreshTools(server.id));
  }

  Future<void> removeServer(String id) async {
    final tools = {...state.tools}..remove(id);
    final errors = {...state.errors}..remove(id);
    state = state.copyWith(
      servers: state.servers.where((s) => s.id != id).toList(),
      tools: tools,
      errors: errors,
    );
    await _persist();
  }

  Future<void> toggleServer(String id, bool enabled) async {
    McpServerConfig? updated;
    final servers = [
      for (final s in state.servers)
        if (s.id == id) (updated = s.copyWith(enabled: enabled)) else s,
    ];
    state = state.copyWith(servers: servers);
    await _persist();
    if (enabled && updated != null && (state.tools[id] ?? const []).isEmpty) {
      unawaited(refreshTools(id));
    }
  }

  Future<void> refreshAll() async {
    for (final server in state.servers) {
      if (server.enabled) await refreshTools(server.id);
    }
  }

  Future<void> refreshTools(String id) async {
    final server = state.servers.where((s) => s.id == id).firstOrNull;
    if (server == null) return;
    state = state.copyWith(
      isLoading: true,
      errors: {...state.errors}..remove(id),
    );
    try {
      final tools = await _ref.read(mcpClientProvider).listTools(server);
      if (!mounted) return;
      state = state.copyWith(
        tools: {...state.tools, id: tools},
        isLoading: false,
      );
    } catch (e) {
      if (!mounted) return;
      final message = e is McpException ? e.message : '$e';
      state = state.copyWith(
        tools: {...state.tools, id: const <McpTool>[]},
        errors: {...state.errors, id: message},
        isLoading: false,
      );
    }
  }

  Future<String> callTool(
    String serverId,
    String toolName,
    Map<String, dynamic> arguments,
  ) async {
    final server = state.servers.where((s) => s.id == serverId).firstOrNull;
    if (server == null) {
      throw McpException('MCP server "$serverId" is no longer configured.');
    }
    return _ref.read(mcpClientProvider).callTool(server, toolName, arguments);
  }
}
