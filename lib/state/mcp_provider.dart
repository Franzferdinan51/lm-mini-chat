import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../services/mcp_client.dart';
import '../services/mcp_oauth.dart';

final mcpClientProvider = Provider<McpClient>((ref) => McpClient());

final mcpOAuthProvider = Provider<McpOAuthService>((ref) => McpOAuthService());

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
    this.approvedTools = const {},
    this.disabledTools = const {},
  });

  final List<McpServerConfig> servers;

  /// Tools keyed by server id.
  final Map<String, List<McpTool>> tools;
  final Map<String, String> errors;
  final bool isLoading;
  final bool loaded;

  /// Keys are "serverId/toolName". Always-allow approvals and per-tool
  /// disabled switches are persisted in secure storage.
  final Set<String> approvedTools;
  final Set<String> disabledTools;

  static String toolKey(String serverId, String toolName) =>
      '$serverId/$toolName';

  bool isToolApproved(String serverId, String toolName) =>
      approvedTools.contains(toolKey(serverId, toolName));

  bool isToolEnabled(String serverId, String toolName) =>
      !disabledTools.contains(toolKey(serverId, toolName));

  List<McpTool> get enabledTools => [
        for (final server in servers)
          if (server.enabled)
            ...?tools[server.id]
                ?.where((t) => isToolEnabled(server.id, t.name)),
      ];

  McpState copyWith({
    List<McpServerConfig>? servers,
    Map<String, List<McpTool>>? tools,
    Map<String, String>? errors,
    bool? isLoading,
    bool? loaded,
    Set<String>? approvedTools,
    Set<String>? disabledTools,
  }) {
    return McpState(
      servers: servers ?? this.servers,
      tools: tools ?? this.tools,
      errors: errors ?? this.errors,
      isLoading: isLoading ?? this.isLoading,
      loaded: loaded ?? this.loaded,
      approvedTools: approvedTools ?? this.approvedTools,
      disabledTools: disabledTools ?? this.disabledTools,
    );
  }
}

class McpController extends StateNotifier<McpState> {
  McpController(this._ref) : super(const McpState()) {
    _loadFuture = _load();
  }

  final Ref _ref;
  late final Future<void> _loadFuture;
  static const _storage = FlutterSecureStorage();
  static const _key = 'mcp.servers.v1';
  static const _approvedKey = 'mcp.approvedTools.v1';
  static const _disabledKey = 'mcp.disabledTools.v1';

  /// Per-server configuration versions and refresh generations so a stale
  /// tool-list or token-refresh response can never overwrite a newer edit.
  final Map<String, int> _serverVersions = {};
  final Map<String, int> _refreshSequences = {};
  final Map<String, int> _refreshesInFlight = {};
  final Map<String, Future<McpServerConfig>> _tokenRefreshes = {};

  int _versionOf(String id) => _serverVersions[id] ?? 0;

  void _bumpVersion(String id) {
    _serverVersions[id] = _versionOf(id) + 1;
    // Any in-flight token refresh belongs to the old configuration; don't
    // reuse its future for the new one.
    _tokenRefreshes.remove(id);
  }

  Future<void> _load() async {
    try {
      final raw = await _storage.read(key: _key);
      final approvedRaw = await _storage.read(key: _approvedKey);
      final disabledRaw = await _storage.read(key: _disabledKey);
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
      state = state.copyWith(
        servers: servers,
        approvedTools: _decodeSet(approvedRaw),
        disabledTools: _decodeSet(disabledRaw),
        loaded: true,
      );
      if (servers.isNotEmpty) unawaited(refreshAll());
    } catch (_) {
      if (mounted) state = state.copyWith(loaded: true);
    }
  }

  Set<String> _decodeSet(String? raw) {
    if (raw == null || raw.trim().isEmpty) return const {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) return decoded.whereType<String>().toSet();
    } catch (_) {}
    return const {};
  }

  Future<void> _persistToolPrefs() async {
    try {
      await _storage.write(
        key: _approvedKey,
        value: jsonEncode(state.approvedTools.toList()),
      );
      await _storage.write(
        key: _disabledKey,
        value: jsonEncode(state.disabledTools.toList()),
      );
    } catch (_) {}
  }

  /// Remember "Always allow" for a tool.
  Future<void> approveTool(String serverId, String toolName) async {
    await _loadFuture;
    final key = McpState.toolKey(serverId, toolName);
    state = state.copyWith(approvedTools: {...state.approvedTools, key});
    await _persistToolPrefs();
  }

  Future<void> revokeToolApproval(String serverId, String toolName) async {
    await _loadFuture;
    final key = McpState.toolKey(serverId, toolName);
    state =
        state.copyWith(approvedTools: {...state.approvedTools}..remove(key));
    await _persistToolPrefs();
  }

  /// Enable or disable a single tool for the model.
  Future<void> setToolEnabled(
    String serverId,
    String toolName,
    bool enabled,
  ) async {
    await _loadFuture;
    final key = McpState.toolKey(serverId, toolName);
    final next = {...state.disabledTools};
    if (enabled) {
      next.remove(key);
    } else {
      next.add(key);
    }
    state = state.copyWith(disabledTools: next);
    await _persistToolPrefs();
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

  Future<McpServerConfig> addServer(
    McpServerConfig server, {
    bool refresh = true,
  }) async {
    await _loadFuture;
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
      oauthClientId: server.oauthClientId,
      oauthClientSecret: server.oauthClientSecret,
      oauthRefreshToken: server.oauthRefreshToken,
      oauthExpiresAt: server.oauthExpiresAt,
      oauthTokenEndpoint: server.oauthTokenEndpoint,
      oauthScope: server.oauthScope,
      oauthResource: server.oauthResource,
    );
    _bumpVersion(id);
    state = state.copyWith(servers: [...state.servers, created]);
    await _persist();
    if (refresh) unawaited(refreshTools(id));
    return created;
  }

  Future<void> updateServer(
    McpServerConfig server, {
    bool refresh = true,
  }) async {
    await _loadFuture;
    _bumpVersion(server.id);
    state = state.copyWith(
      servers: [
        for (final s in state.servers)
          if (s.id == server.id) server else s,
      ],
    );
    await _persist();
    if (refresh) unawaited(refreshTools(server.id));
  }

  Future<void> removeServer(String id) async {
    await _loadFuture;
    _bumpVersion(id);
    final tools = {...state.tools}..remove(id);
    final errors = {...state.errors}..remove(id);
    final prefix = '$id/';
    final approved =
        state.approvedTools.where((key) => !key.startsWith(prefix)).toSet();
    final disabled =
        state.disabledTools.where((key) => !key.startsWith(prefix)).toSet();
    state = state.copyWith(
      servers: state.servers.where((s) => s.id != id).toList(),
      tools: tools,
      errors: errors,
      approvedTools: approved,
      disabledTools: disabled,
    );
    await _persist();
    await _persistToolPrefs();
  }

  Future<void> toggleServer(String id, bool enabled) async {
    await _loadFuture;
    _bumpVersion(id);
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
    await _loadFuture;
    final initial = state.servers.where((s) => s.id == id).firstOrNull;
    if (initial == null) return;
    final version = _versionOf(id);
    final sequence = (_refreshSequences[id] ?? 0) + 1;
    _refreshSequences[id] = sequence;
    _refreshesInFlight[id] = (_refreshesInFlight[id] ?? 0) + 1;
    state = state.copyWith(
      isLoading: true,
      errors: {...state.errors}..remove(id),
    );
    try {
      var server = await _ensureFreshToken(initial, version);
      if (!mounted ||
          _versionOf(id) != version ||
          _refreshSequences[id] != sequence) {
        return;
      }
      final tools = await _ref.read(mcpClientProvider).listTools(server);
      if (!mounted ||
          _versionOf(id) != version ||
          _refreshSequences[id] != sequence) {
        return;
      }
      state = state.copyWith(
        tools: {...state.tools, id: tools},
        errors: {...state.errors}..remove(id),
      );
    } catch (e) {
      if (!mounted ||
          _versionOf(id) != version ||
          _refreshSequences[id] != sequence) {
        return;
      }
      final message = e is McpException ? e.message : '$e';
      state = state.copyWith(
        tools: {...state.tools, id: const <McpTool>[]},
        errors: {...state.errors, id: message},
      );
    } finally {
      final remaining = (_refreshesInFlight[id] ?? 1) - 1;
      if (remaining <= 0) {
        _refreshesInFlight.remove(id);
      } else {
        _refreshesInFlight[id] = remaining;
      }
      if (mounted && _refreshesInFlight.isEmpty) {
        state = state.copyWith(isLoading: false);
      }
    }
  }

  /// Runs the official browser OAuth flow for [id], persists the tokens in
  /// secure storage, then discovers the connector's tools.
  Future<void> connectOAuth(
    String id, {
    String? clientId,
    String? clientSecret,
  }) async {
    await _loadFuture;
    final server = state.servers.where((s) => s.id == id).firstOrNull;
    if (server == null) {
      throw const McpOAuthException('That connector is no longer configured.');
    }
    _bumpVersion(id);
    final version = _versionOf(id);
    state = state.copyWith(
      isLoading: true,
      errors: {...state.errors}..remove(id),
    );
    try {
      final connected = await _ref.read(mcpOAuthProvider).connect(
            server,
            clientIdOverride: clientId,
            clientSecretOverride: clientSecret,
          );
      if (_versionOf(id) != version) {
        throw const McpOAuthException(
          'The connector changed while signing in. Please try again.',
        );
      }
      await _replaceServer(connected);
      if (!mounted) return;
      state = state.copyWith(isLoading: false);
      await refreshTools(id);
    } catch (e) {
      if (mounted) state = state.copyWith(isLoading: false);
      rethrow;
    }
  }

  Future<void> clearOAuth(String id) async {
    await _loadFuture;
    final server = state.servers.where((s) => s.id == id).firstOrNull;
    if (server == null) return;
    _bumpVersion(id);
    await _replaceServer(
      McpServerConfig(
        id: server.id,
        name: server.name,
        url: server.url,
        enabled: server.enabled,
        presetId: server.presetId,
      ),
    );
    if (mounted) {
      state = state.copyWith(
        tools: {...state.tools, id: const <McpTool>[]},
        errors: {...state.errors}..remove(id),
      );
    }
  }

  Future<McpServerConfig> _ensureFreshToken(
    McpServerConfig server,
    int version,
  ) async {
    if (!server.hasOAuth ||
        !server.isOAuthTokenExpired ||
        server.oauthRefreshToken == null ||
        server.oauthRefreshToken!.isEmpty) {
      return server;
    }
    final existing = _tokenRefreshes[server.id];
    if (existing != null) return existing;
    final future = () async {
      try {
        final refreshed = await _ref.read(mcpOAuthProvider).refresh(server);
        if (!mounted || _versionOf(server.id) != version) return refreshed;
        await _replaceServer(refreshed);
        return refreshed;
      } catch (_) {
        return server;
      }
    }();
    _tokenRefreshes[server.id] = future;
    try {
      return await future;
    } finally {
      if (identical(_tokenRefreshes[server.id], future)) {
        _tokenRefreshes.remove(server.id);
      }
    }
  }

  Future<void> _replaceServer(McpServerConfig server) async {
    state = state.copyWith(
      servers: [
        for (final s in state.servers)
          if (s.id == server.id) server else s,
      ],
    );
    await _persist();
  }

  Future<String> callTool(
    String serverId,
    String toolName,
    Map<String, dynamic> arguments,
  ) async {
    await _loadFuture;
    var server = state.servers.where((s) => s.id == serverId).firstOrNull;
    if (server == null) {
      throw McpException('MCP server "$serverId" is no longer configured.');
    }
    final version = _versionOf(serverId);
    server = await _ensureFreshToken(server, version);
    return _ref.read(mcpClientProvider).callTool(server, toolName, arguments);
  }
}
