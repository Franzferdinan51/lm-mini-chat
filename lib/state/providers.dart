import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../data/chat_db.dart';
import '../services/inference_engine.dart';
import '../services/model_service.dart';
import '../services/remote_engine.dart';

/// Placeholder default — the user's own LM Studio address on a dev machine.
/// Users replace it in Settings (LM Link URL or LAN address). Not a real
/// service endpoint; the app ships with no cloud backend.
const String kDefaultBaseUrl = 'http://localhost:1234/v1';

// ---------------------------------------------------------------------------
// Settings
// ---------------------------------------------------------------------------

class SettingsState {
  const SettingsState({
    this.baseUrl = kDefaultBaseUrl,
    this.apiKey,
    this.params = const GenerationParams(),
    this.themeMode = ThemeMode.system,
  });

  final String baseUrl;
  final String? apiKey;
  final GenerationParams params;
  final ThemeMode themeMode;

  SettingsState copyWith({
    String? baseUrl,
    String? apiKey,
    bool clearApiKey = false,
    GenerationParams? params,
    ThemeMode? themeMode,
  }) {
    return SettingsState(
      baseUrl: baseUrl ?? this.baseUrl,
      apiKey: clearApiKey ? null : (apiKey ?? this.apiKey),
      params: params ?? this.params,
      themeMode: themeMode ?? this.themeMode,
    );
  }
}

/// Settings persisted in the platform secure store (Keychain / Keystore).
/// Nothing here ever leaves the device except to the configured server.
class SettingsController extends StateNotifier<SettingsState> {
  SettingsController([FlutterSecureStorage? storage])
      : _storage = storage ?? const FlutterSecureStorage(),
        super(const SettingsState()) {
    _load();
  }

  final FlutterSecureStorage _storage;

  static const _kBaseUrl = 'settings.baseUrl';
  static const _kApiKey = 'settings.apiKey';
  static const _kParams = 'settings.params';
  static const _kTheme = 'settings.themeMode';

  Future<void> _load() async {
    // Snapshot the state at load start: any field the user edits while the
    // (async) load is in flight wins over the stored value, field by field.
    final start = state;
    try {
      final baseUrl = await _storage.read(key: _kBaseUrl);
      final apiKey = await _storage.read(key: _kApiKey);
      final paramsJson = await _storage.read(key: _kParams);
      final theme = await _storage.read(key: _kTheme);
      if (!mounted) return;

      var loadedParams = const GenerationParams();
      if (paramsJson != null) {
        try {
          loadedParams = GenerationParams.fromJson(
              jsonDecode(paramsJson) as Map<String, dynamic>);
        } catch (_) {
          // Corrupt stored params: fall back to defaults, keep loading.
          loadedParams = const GenerationParams();
        }
      }
      final loadedTheme = ThemeMode.values.firstWhere(
        (m) => m.name == theme,
        orElse: () => ThemeMode.system,
      );

      final cur = state;
      state = SettingsState(
        baseUrl: cur.baseUrl != start.baseUrl
            ? cur.baseUrl
            : (baseUrl ?? kDefaultBaseUrl),
        apiKey: cur.apiKey != start.apiKey ? cur.apiKey : apiKey,
        params: identical(cur.params, start.params) ? loadedParams : cur.params,
        themeMode:
            cur.themeMode != start.themeMode ? cur.themeMode : loadedTheme,
      );
    } catch (_) {
      // Secure storage unavailable or unreadable: keep the current
      // (default or already-edited) state instead of crashing the app.
    }
  }

  Future<void> setBaseUrl(String value) async {
    state = state.copyWith(baseUrl: value.trim());
    await _storage.write(key: _kBaseUrl, value: state.baseUrl);
  }

  Future<void> setApiKey(String? value) async {
    final trimmed = value?.trim();
    if (trimmed == null || trimmed.isEmpty) {
      state = state.copyWith(clearApiKey: true);
      await _storage.delete(key: _kApiKey);
    } else {
      state = state.copyWith(apiKey: trimmed);
      await _storage.write(key: _kApiKey, value: trimmed);
    }
  }

  Future<void> setParams(GenerationParams params) async {
    state = state.copyWith(params: params);
    await _storage.write(key: _kParams, value: jsonEncode(params.toJson()));
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    state = state.copyWith(themeMode: mode);
    await _storage.write(key: _kTheme, value: mode.name);
  }
}

final settingsProvider =
    StateNotifierProvider<SettingsController, SettingsState>(
  (ref) => SettingsController(),
);

// ---------------------------------------------------------------------------
// Engine + model service
// ---------------------------------------------------------------------------

/// The one engine instance, kept configured from Settings. Only rebuilds
/// when the endpoint or API key changes (not on param/theme edits).
final engineProvider = Provider<InferenceEngine>((ref) {
  final (baseUrl, apiKey) =
      ref.watch(settingsProvider.select((s) => (s.baseUrl, s.apiKey)));
  final engine = RemoteEngine(baseUrl: baseUrl, apiKey: apiKey);
  ref.onDispose(engine.dispose);
  return engine;
});

final modelServiceProvider = Provider<ModelService>((ref) {
  final service = ModelService();
  ref.onDispose(service.dispose);
  return service;
});

// ---------------------------------------------------------------------------
// Server models: browse + active selection
// ---------------------------------------------------------------------------

class ServerModelsState {
  const ServerModelsState({
    this.models = const [],
    this.isLoading = false,
    this.error,
    this.activeModelId,
    this.loadingModelIds = const {},
  });

  final List<ServerModel> models;
  final bool isLoading;
  final String? error;

  /// The model sent as `model` in chat requests.
  final String? activeModelId;

  /// Models the server is currently being asked to load. Tracked per
  /// model: concurrent load requests for different models must not share
  /// a single loading indicator.
  final Set<String> loadingModelIds;

  /// The first in-flight load, if any (kept for callers that only need
  /// "is something loading").
  String? get loadingModelId =>
      loadingModelIds.isEmpty ? null : loadingModelIds.first;

  bool isLoadingModel(String modelId) => loadingModelIds.contains(modelId);

  ServerModel? get activeModel {
    for (final m in models) {
      if (m.id == activeModelId) return m;
    }
    return null;
  }

  ServerModelsState copyWith({
    List<ServerModel>? models,
    bool? isLoading,
    String? error,
    bool clearError = false,
    String? activeModelId,
    bool clearActiveModelId = false,
    Set<String>? loadingModelIds,
  }) {
    return ServerModelsState(
      models: models ?? this.models,
      isLoading: isLoading ?? this.isLoading,
      error: clearError ? null : (error ?? this.error),
      activeModelId:
          clearActiveModelId ? null : (activeModelId ?? this.activeModelId),
      loadingModelIds: loadingModelIds ?? this.loadingModelIds,
    );
  }
}

class ServerModelsController extends StateNotifier<ServerModelsState> {
  ServerModelsController(this._ref) : super(const ServerModelsState()) {
    _restoreActive();
    // The model list belongs to a specific endpoint + key: when either
    // changes, refetch instead of showing the old server's models.
    _settingsSub = _ref.listen(
      settingsProvider.select((s) => (s.baseUrl, s.apiKey)),
      (_, __) {
        // Never leave the previous server's models on screen while the new
        // endpoint is being queried: they belong to a different server and
        // selecting one would send a bogus model id.
        _selectionMade = false;
        state = const ServerModelsState();
        unawaited(refresh());
      },
    );
  }

  final Ref _ref;
  static const _storage = FlutterSecureStorage();
  static const _kActiveModel = 'models.activeModelId';

  late final ProviderSubscription _settingsSub;

  /// Sequence number of the latest refresh; completions from older
  /// refreshes (or from before a settings change) are discarded.
  int _refreshSeq = 0;

  /// Set once the user (or a completed refresh) has chosen an active
  /// model, so the async restore of the saved selection cannot overwrite
  /// a newer choice.
  bool _selectionMade = false;

  Future<void> _restoreActive() async {
    final saved = await _storage.read(key: _kActiveModel);
    if (!mounted || saved == null || _selectionMade) return;
    state = state.copyWith(activeModelId: saved);
  }

  /// (Re)fetch the server's model list from `GET /v1/models`.
  Future<void> refresh() async {
    final settings = _ref.read(settingsProvider);
    final seq = ++_refreshSeq;
    state = state.copyWith(isLoading: true, clearError: true);
    try {
      final fetched = await _ref.read(modelServiceProvider).fetchModels(
            baseUrl: settings.baseUrl,
            apiKey: settings.apiKey,
          );
      if (!mounted || seq != _refreshSeq) return; // stale response
      // Decision models and speculative drafters cannot hold a chat
      // conversation: hide them from the list and the picker.
      final models = fetched.where((m) => !isUtilityModelId(m.id)).toList();
      // Keep the saved selection if the server still offers it; otherwise
      // default to the first chat-capable model so chat is usable
      // immediately (embedding models can't chat, so skip ids that look
      // like embedders when anything else is available).
      final fallback = models.isEmpty
          ? null
          : models
              .firstWhere(
                (m) => !m.id.toLowerCase().contains('embed'),
                orElse: () => models.first,
              )
              .id;
      final active = models.any((m) => m.id == state.activeModelId)
          ? state.activeModelId
          : fallback;
      if (active != null) _selectionMade = true;
      state = state.copyWith(
        models: models,
        isLoading: false,
        activeModelId: active,
      );
    } on InferenceException catch (e) {
      if (!mounted || seq != _refreshSeq) return;
      state = state.copyWith(isLoading: false, error: e.message);
    } catch (e) {
      if (!mounted || seq != _refreshSeq) return;
      state = state.copyWith(isLoading: false, error: 'Refresh failed: $e');
    }
  }

  /// Make [model] the one used for chat. Purely a client-side choice —
  /// the id is sent as the `model` field of each chat request.
  Future<void> select(ServerModel model) async {
    _selectionMade = true;
    state = state.copyWith(activeModelId: model.id);
    await _storage.write(key: _kActiveModel, value: model.id);
    await _ref.read(engineProvider).loadModel(model.toModelInfo());
  }

  /// Ask the server to load [model] into memory now (optional endpoint).
  /// Returns true if the server accepted; false means unsupported — the
  /// server will typically JIT-load on the first chat request instead.
  Future<bool> requestLoad(ServerModel model) async {
    final settings = _ref.read(settingsProvider);
    state = state.copyWith(
      loadingModelIds: {...state.loadingModelIds, model.id},
    );
    try {
      return await _ref.read(modelServiceProvider).requestLoad(
            baseUrl: settings.baseUrl,
            apiKey: settings.apiKey,
            modelId: model.id,
          );
    } finally {
      if (mounted) {
        state = state.copyWith(
          loadingModelIds: {...state.loadingModelIds}..remove(model.id),
        );
      }
    }
  }

  @override
  void dispose() {
    _settingsSub.close();
    super.dispose();
  }
}

final serverModelsProvider =
    StateNotifierProvider<ServerModelsController, ServerModelsState>(
  (ref) => ServerModelsController(ref),
);

// ---------------------------------------------------------------------------
// Database
// ---------------------------------------------------------------------------

final chatDbProvider = Provider<ChatDb>((ref) {
  final db = ChatDb();
  ref.onDispose(db.close);
  return db;
});
