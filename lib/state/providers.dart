import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../data/chat_db.dart';
import '../services/inference_engine.dart';
import '../services/attachment_service.dart';
import '../services/document_service.dart';
import '../services/embedding_service.dart';
import '../services/voice_service.dart';
import '../services/builtin_tools.dart';
import '../services/video_thumbnailer.dart';
import '../services/model_service.dart';
import '../services/remote_engine.dart';
import '../services/server_discovery.dart';
import '../services/server_profiles.dart';
import '../services/web_search_service.dart';
import '../services/notebook_service.dart';
import '../services/conversation_extras.dart';
import '../services/fallback_engine.dart';
import '../services/routine_service.dart';
import '../services/moa_service.dart';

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
    this.searchProvider = WebSearchProvider.off,
    this.webSearchAsTool = true,
    this.searxngUrl = '',
    this.tavilyApiKey,
    this.braveApiKey,
    this.genUiEnabled = true,
    this.timeToolEnabled = true,
    this.memoryEnabled = true,
    this.notebookEnabled = true,
    this.delegationEnabled = true,
    this.contextCompaction = true,
    this.fallbackEnabled = true,
    this.learningReviewInterval = 8,
    this.moaActivePresetId,
    this.toolCallLimit = 10,
    this.favoriteModels = const {},
    this.appLockEnabled = false,
    this.onboardingComplete = false,
    this.loaded = false,
    this.serverProfiles = const [],
  });

  final String baseUrl;
  final String? apiKey;
  final GenerationParams params;
  final ThemeMode themeMode;

  /// Which optional web-search tool runs before chat replies. Off by default.
  final WebSearchProvider searchProvider;

  /// When true, the model invokes web_search as a tool call; when false the
  /// app runs the legacy automatic pre-search before replying.
  final bool webSearchAsTool;

  /// Base URL of the user's SearXNG instance (e.g. http://192.168.1.5:8080).
  final String searxngUrl;
  final String? tavilyApiKey;
  final String? braveApiKey;

  /// Append GenUI block instructions to every chat by default.
  final bool genUiEnabled;

  /// Give the model the current device date/time as context by default.
  final bool timeToolEnabled;

  /// Inject persistent memory and offer the memory tool. On by default;
  /// incognito chats always skip it.
  final bool memoryEnabled;

  /// Offer the local Markdown notebook and on-demand skills tools. On by
  /// default; incognito chats always skip them.
  final bool notebookEnabled;

  /// Offer the `delegate_task` builtin so a focused subagent can work in an
  /// isolated context and return a report.
  final bool delegationEnabled;

  /// Summarize older turns into a compact durable context when history nears
  /// the send budget, instead of only dropping the oldest messages.
  final bool contextCompaction;

  /// Retry a failed request on another saved server (same model id) before
  /// surfacing the error.
  final bool fallbackEnabled;

  /// After this many tool-calling turns, run a background review proposing
  /// memory/skill updates for user confirmation (0 = off, Hermes nudge loop).
  final int learningReviewInterval;

  /// Active Mixture of Agents preset id for normal sends (null = off).
  final String? moaActivePresetId;

  /// Maximum tool-call rounds per reply. 0 means unlimited.
  final int toolCallLimit;

  /// Model ids the user pinned/favorited in the Models tab.
  final Set<String> favoriteModels;

  /// Require biometric/device auth before showing the app.
  final bool appLockEnabled;

  /// Whether the first-run setup wizard has been completed (or skipped).
  final bool onboardingComplete;

  /// True once persisted settings have finished loading from secure storage.
  /// The app waits for this before deciding whether to show onboarding.
  final bool loaded;

  /// Saved server endpoint profiles (F4). Seeded with the fleet presets
  /// on first load; the active profile is whichever one matches the
  /// current baseUrl/apiKey (see [activeServerProfile]).
  final List<ServerProfile> serverProfiles;

  /// The profile matching the current endpoint, if any.
  ServerProfile? get activeServerProfile {
    for (final p in serverProfiles) {
      if (p.matches(baseUrl: baseUrl, apiKey: apiKey)) return p;
    }
    return null;
  }

  SettingsState copyWith({
    String? baseUrl,
    String? apiKey,
    bool clearApiKey = false,
    GenerationParams? params,
    ThemeMode? themeMode,
    WebSearchProvider? searchProvider,
    bool? webSearchAsTool,
    String? searxngUrl,
    String? tavilyApiKey,
    bool clearTavilyApiKey = false,
    String? braveApiKey,
    bool clearBraveApiKey = false,
    bool? genUiEnabled,
    bool? timeToolEnabled,
    bool? memoryEnabled,
    bool? notebookEnabled,
    bool? delegationEnabled,
    bool? contextCompaction,
    bool? fallbackEnabled,
    int? learningReviewInterval,
    String? moaActivePresetId,
    bool clearMoaActivePresetId = false,
    int? toolCallLimit,
    Set<String>? favoriteModels,
    bool? appLockEnabled,
    bool? onboardingComplete,
    bool? loaded,
    List<ServerProfile>? serverProfiles,
  }) {
    return SettingsState(
      baseUrl: baseUrl ?? this.baseUrl,
      apiKey: clearApiKey ? null : (apiKey ?? this.apiKey),
      params: params ?? this.params,
      themeMode: themeMode ?? this.themeMode,
      searchProvider: searchProvider ?? this.searchProvider,
      webSearchAsTool: webSearchAsTool ?? this.webSearchAsTool,
      searxngUrl: searxngUrl ?? this.searxngUrl,
      tavilyApiKey: clearTavilyApiKey
          ? null
          : (tavilyApiKey ?? this.tavilyApiKey),
      braveApiKey: clearBraveApiKey ? null : (braveApiKey ?? this.braveApiKey),
      genUiEnabled: genUiEnabled ?? this.genUiEnabled,
      timeToolEnabled: timeToolEnabled ?? this.timeToolEnabled,
      memoryEnabled: memoryEnabled ?? this.memoryEnabled,
      notebookEnabled: notebookEnabled ?? this.notebookEnabled,
      delegationEnabled: delegationEnabled ?? this.delegationEnabled,
      contextCompaction: contextCompaction ?? this.contextCompaction,
      fallbackEnabled: fallbackEnabled ?? this.fallbackEnabled,
      learningReviewInterval: learningReviewInterval ?? this.learningReviewInterval,
      moaActivePresetId: clearMoaActivePresetId
          ? null
          : (moaActivePresetId ?? this.moaActivePresetId),
      toolCallLimit: toolCallLimit ?? this.toolCallLimit,
      favoriteModels: favoriteModels ?? this.favoriteModels,
      appLockEnabled: appLockEnabled ?? this.appLockEnabled,
      onboardingComplete: onboardingComplete ?? this.onboardingComplete,
      loaded: loaded ?? this.loaded,
      serverProfiles: serverProfiles ?? this.serverProfiles,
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
  static const _kSearchProvider = 'settings.searchProvider';
  static const _kWebSearchAsTool = 'settings.webSearchAsTool.v1';
  static const _kSearxngUrl = 'settings.searxngUrl';
  static const _kTavilyKey = 'settings.tavilyApiKey';
  static const _kBraveKey = 'settings.braveApiKey';
  static const _kGenUi = 'settings.genUiEnabled';
  static const _kTimeTool = 'settings.timeToolEnabled';
  static const _kMemory = 'settings.memoryEnabled.v1';
  static const _kNotebook = 'settings.notebookEnabled.v1';
  static const _kDelegation = 'settings.delegationEnabled.v1';
  static const _kContextCompaction = 'settings.contextCompaction.v1';
  static const _kFallback = 'settings.fallbackEnabled.v1';
  static const _kLearningReviewInterval = 'settings.learningReviewInterval.v1';
  static const _kMoaActivePreset = 'settings.moaActivePreset.v1';
  static const _kToolCallLimit = 'settings.toolCallLimit.v1';
  static const _kFavorites = 'settings.favoriteModels.v1';
  static const _kAppLock = 'settings.appLock.v1';
  static const _kOnboarding = 'settings.onboardingComplete.v1';
  static const _kServerProfiles = 'settings.serverProfiles.v1';

  Future<void> _load() async {
    // Snapshot the state at load start: any field the user edits while the
    // (async) load is in flight wins over the stored value, field by field.
    final start = state;
    try {
      final baseUrl = await _storage.read(key: _kBaseUrl);
      final apiKey = await _storage.read(key: _kApiKey);
      final paramsJson = await _storage.read(key: _kParams);
      final theme = await _storage.read(key: _kTheme);
      final searchProvider = await _storage.read(key: _kSearchProvider);
      final webSearchAsToolStored = await _storage.read(key: _kWebSearchAsTool);
      final searxngUrl = await _storage.read(key: _kSearxngUrl);
      final tavilyKey = await _storage.read(key: _kTavilyKey);
      final braveKey = await _storage.read(key: _kBraveKey);
      final genUiStored = await _storage.read(key: _kGenUi);
      final timeToolStored = await _storage.read(key: _kTimeTool);
      final memoryStored = await _storage.read(key: _kMemory);
      final notebookStored = await _storage.read(key: _kNotebook);
      final delegationStored = await _storage.read(key: _kDelegation);
      final compactionStored = await _storage.read(key: _kContextCompaction);
      final fallbackStored = await _storage.read(key: _kFallback);
      final learningIntervalStored = await _storage.read(key: _kLearningReviewInterval);
      final moaActiveStored = await _storage.read(key: _kMoaActivePreset);
      final toolCallLimitStored = await _storage.read(key: _kToolCallLimit);
      final favoritesStored = await _storage.read(key: _kFavorites);
      final appLockStored = await _storage.read(key: _kAppLock);
      final onboardingStored = await _storage.read(key: _kOnboarding);
      final profilesStored = await _storage.read(key: _kServerProfiles);
      final savedActiveModel = await _storage.read(key: 'models.activeModelId');
      // Existing installs (anything already saved) skip the first-run wizard.
      final hasPriorSettings = [
        baseUrl,
        paramsJson,
        theme,
        searchProvider,
        searxngUrl,
        memoryStored,
        favoritesStored,
        appLockStored,
        savedActiveModel,
      ].any((value) => value != null && value.isNotEmpty);
      final onboardingComplete =
          onboardingStored == 'true' ||
          (onboardingStored == null && hasPriorSettings);
      var loadedFavorites = <String>{};
      if (favoritesStored != null && favoritesStored.isNotEmpty) {
        try {
          final decoded = jsonDecode(favoritesStored);
          if (decoded is List)
            loadedFavorites = decoded.whereType<String>().toSet();
        } catch (_) {}
      }
      if (!mounted) return;

      var loadedParams = const GenerationParams();
      if (paramsJson != null) {
        try {
          loadedParams = GenerationParams.fromJson(
            jsonDecode(paramsJson) as Map<String, dynamic>,
          );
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
        themeMode: cur.themeMode != start.themeMode
            ? cur.themeMode
            : loadedTheme,
        searchProvider: cur.searchProvider != start.searchProvider
            ? cur.searchProvider
            : WebSearchProvider.fromStorage(searchProvider),
        searxngUrl: cur.searxngUrl != start.searxngUrl
            ? cur.searxngUrl
            : (searxngUrl ?? ''),
        tavilyApiKey: cur.tavilyApiKey != start.tavilyApiKey
            ? cur.tavilyApiKey
            : tavilyKey,
        braveApiKey: cur.braveApiKey != start.braveApiKey
            ? cur.braveApiKey
            : braveKey,
      );
      final genUi = cur.genUiEnabled != start.genUiEnabled
          ? cur.genUiEnabled
          : (genUiStored != 'false');
      final timeTool = cur.timeToolEnabled != start.timeToolEnabled
          ? cur.timeToolEnabled
          : (timeToolStored != 'false');
      final memory = cur.memoryEnabled != start.memoryEnabled
          ? cur.memoryEnabled
          : (memoryStored != 'false');
      final notebook = cur.notebookEnabled != start.notebookEnabled
          ? cur.notebookEnabled
          : (notebookStored != 'false');
      final delegation = cur.delegationEnabled != start.delegationEnabled
          ? cur.delegationEnabled
          : (delegationStored != 'false');
      final contextCompaction = cur.contextCompaction != start.contextCompaction
          ? cur.contextCompaction
          : (compactionStored != 'false');
      final fallbackEnabled = cur.fallbackEnabled != start.fallbackEnabled
          ? cur.fallbackEnabled
          : (fallbackStored != 'false');
      final webSearchAsTool = cur.webSearchAsTool != start.webSearchAsTool
          ? cur.webSearchAsTool
          : (webSearchAsToolStored != 'false');
      final parsedLimit = int.tryParse(toolCallLimitStored ?? '');
      final toolCallLimit = cur.toolCallLimit != start.toolCallLimit
          ? cur.toolCallLimit
          : (parsedLimit == null || parsedLimit < 0 ? 10 : parsedLimit);
      // F4: stored profiles win; a fresh install (nothing stored) is
      // seeded with the fleet presets so the switcher is useful at once.
      final loadedProfiles = profilesStored == null
          ? defaultServerProfiles(kDefaultBaseUrl)
          : decodeServerProfiles(profilesStored);
      state = state.copyWith(
        genUiEnabled: genUi,
        timeToolEnabled: timeTool,
        memoryEnabled: memory,
        notebookEnabled: notebook,
        delegationEnabled: delegation,
        contextCompaction: contextCompaction,
        fallbackEnabled: fallbackEnabled,
        learningReviewInterval: cur.learningReviewInterval != start.learningReviewInterval
            ? cur.learningReviewInterval
            : (int.tryParse(learningIntervalStored ?? '') ?? 8).clamp(0, 100),
        moaActivePresetId: cur.moaActivePresetId != start.moaActivePresetId
            ? cur.moaActivePresetId
            : (moaActiveStored == null || moaActiveStored.isEmpty ? null : moaActiveStored),
        toolCallLimit: toolCallLimit,
        webSearchAsTool: webSearchAsTool,
        serverProfiles: cur.serverProfiles.isNotEmpty
            ? cur.serverProfiles
            : loadedProfiles,
        favoriteModels: cur.favoriteModels.isEmpty
            ? loadedFavorites
            : cur.favoriteModels,
        appLockEnabled: cur.appLockEnabled != start.appLockEnabled
            ? cur.appLockEnabled
            : appLockStored == 'true',
        onboardingComplete: cur.onboardingComplete != start.onboardingComplete
            ? cur.onboardingComplete
            : onboardingComplete,
        loaded: true,
      );
      // Persist the first-run decision once. Without this, a fresh install that
      // quits midway through onboarding (after saving a server URL) would look
      // like an existing install on the next launch and skip the rest. Use the
      // merged state so a completion during loading is not overwritten.
      if (onboardingStored == null) {
        try {
          await _storage.write(
            key: _kOnboarding,
            value: state.onboardingComplete ? 'true' : 'false',
          );
        } catch (_) {}
      }
    } catch (_) {
      // Secure storage unavailable or unreadable: keep the current
      // (default or already-edited) state instead of crashing the app, and
      // don't strand the user in onboarding when storage cannot be read.
      if (!mounted) return;
      state = state.copyWith(loaded: true, onboardingComplete: true);
    }
  }

  Future<void> setBaseUrl(String value) async {
    state = state.copyWith(baseUrl: value.trim());
    await _storage.write(key: _kBaseUrl, value: state.baseUrl);
  }

  /// Apply the server endpoint and optional API key together, so listeners
  /// (model refresh, engine config) fire once instead of twice.
  Future<void> setServerConfig({
    required String baseUrl,
    String? apiKey,
  }) async {
    final url = baseUrl.trim();
    final key = apiKey?.trim();
    final hasKey = key != null && key.isNotEmpty;
    state = state.copyWith(
      baseUrl: url,
      apiKey: hasKey ? key : null,
      clearApiKey: !hasKey,
    );
    await _storage.write(key: _kBaseUrl, value: url);
    if (hasKey) {
      await _storage.write(key: _kApiKey, value: key);
    } else {
      await _storage.delete(key: _kApiKey);
    }
  }

  Future<void> _persistProfiles() async {
    try {
      await _storage.write(
        key: _kServerProfiles,
        value: encodeServerProfiles(state.serverProfiles),
      );
    } catch (_) {
      // Keep the in-memory list even if secure storage is unavailable.
    }
  }

  /// Switch to a saved profile (F4): applies its URL + key atomically via
  /// [setServerConfig], so the engine reconfigures once, in place.
  Future<void> applyServerProfile(ServerProfile profile) async {
    await setServerConfig(baseUrl: profile.baseUrl, apiKey: profile.apiKey);
  }

  /// Insert or replace a profile (matched by id) and persist the list.
  Future<void> upsertServerProfile(ServerProfile profile) async {
    final next = [...state.serverProfiles];
    final idx = next.indexWhere((p) => p.id == profile.id);
    if (idx >= 0) {
      next[idx] = profile;
    } else {
      next.add(profile);
    }
    state = state.copyWith(serverProfiles: next);
    await _persistProfiles();
  }

  Future<void> deleteServerProfile(String id) async {
    state = state.copyWith(
      serverProfiles: state.serverProfiles.where((p) => p.id != id).toList(),
    );
    await _persistProfiles();
  }

  /// Save the endpoint currently in use as a new named profile.
  Future<ServerProfile> saveCurrentAsProfile(String name) async {
    final profile = ServerProfile(
      id: newServerProfileId(),
      name: name.trim().isEmpty ? 'Server' : name.trim(),
      baseUrl: state.baseUrl,
      apiKey: state.apiKey,
    );
    await upsertServerProfile(profile);
    return profile;
  }

  Future<void> setOnboardingComplete(bool complete) async {
    state = state.copyWith(onboardingComplete: complete);
    try {
      await _storage.write(
        key: _kOnboarding,
        value: complete ? 'true' : 'false',
      );
    } catch (_) {
      // Keep the in-memory state so the wizard can still be dismissed.
    }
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

  Future<void> setSearchProvider(WebSearchProvider provider) async {
    state = state.copyWith(searchProvider: provider);
    await _storage.write(key: _kSearchProvider, value: provider.name);
  }

  Future<void> setWebSearchAsTool(bool enabled) async {
    state = state.copyWith(webSearchAsTool: enabled);
    await _storage.write(
      key: _kWebSearchAsTool,
      value: enabled ? 'true' : 'false',
    );
  }

  Future<void> setSearxngUrl(String value) async {
    state = state.copyWith(searxngUrl: value.trim());
    await _storage.write(key: _kSearxngUrl, value: state.searxngUrl);
  }

  Future<void> setTavilyApiKey(String? value) async {
    final trimmed = value?.trim();
    if (trimmed == null || trimmed.isEmpty) {
      state = state.copyWith(clearTavilyApiKey: true);
      await _storage.delete(key: _kTavilyKey);
    } else {
      state = state.copyWith(tavilyApiKey: trimmed);
      await _storage.write(key: _kTavilyKey, value: trimmed);
    }
  }

  Future<void> setBraveApiKey(String? value) async {
    final trimmed = value?.trim();
    if (trimmed == null || trimmed.isEmpty) {
      state = state.copyWith(clearBraveApiKey: true);
      await _storage.delete(key: _kBraveKey);
    } else {
      state = state.copyWith(braveApiKey: trimmed);
      await _storage.write(key: _kBraveKey, value: trimmed);
    }
  }

  Future<void> setGenUiEnabled(bool enabled) async {
    state = state.copyWith(genUiEnabled: enabled);
    await _storage.write(key: _kGenUi, value: enabled ? 'true' : 'false');
  }

  Future<void> setTimeToolEnabled(bool enabled) async {
    state = state.copyWith(timeToolEnabled: enabled);
    await _storage.write(key: _kTimeTool, value: enabled ? 'true' : 'false');
  }

  Future<void> setMemoryEnabled(bool enabled) async {
    state = state.copyWith(memoryEnabled: enabled);
    try {
      await _storage.write(key: _kMemory, value: enabled ? 'true' : 'false');
    } catch (_) {}
  }

  Future<void> setNotebookEnabled(bool enabled) async {
    state = state.copyWith(notebookEnabled: enabled);
    try {
      await _storage.write(key: _kNotebook, value: enabled ? 'true' : 'false');
    } catch (_) {}
  }

  Future<void> setLearningReviewInterval(int turns) async {
    final clean = turns.clamp(0, 100);
    state = state.copyWith(learningReviewInterval: clean);
    try {
      await _storage.write(key: _kLearningReviewInterval, value: '$clean');
    } catch (_) {}
  }

  Future<void> setMoaActivePresetId(String? id) async {
    final clean = id?.trim() ?? '';
    if (clean.isEmpty) {
      state = state.copyWith(clearMoaActivePresetId: true);
    } else {
      state = state.copyWith(moaActivePresetId: clean);
    }
    try {
      await _storage.write(key: _kMoaActivePreset, value: clean);
    } catch (_) {}
  }

  Future<void> setDelegationEnabled(bool enabled) async {
    state = state.copyWith(delegationEnabled: enabled);
    try {
      await _storage.write(
        key: _kDelegation,
        value: enabled ? 'true' : 'false',
      );
    } catch (_) {}
  }

  Future<void> setContextCompaction(bool enabled) async {
    state = state.copyWith(contextCompaction: enabled);
    try {
      await _storage.write(
        key: _kContextCompaction,
        value: enabled ? 'true' : 'false',
      );
    } catch (_) {}
  }

  Future<void> setFallbackEnabled(bool enabled) async {
    state = state.copyWith(fallbackEnabled: enabled);
    try {
      await _storage.write(key: _kFallback, value: enabled ? 'true' : 'false');
    } catch (_) {}
  }

  Future<void> setToolCallLimit(int limit) async {
    final normalized = limit < 0 ? 0 : limit;
    state = state.copyWith(toolCallLimit: normalized);
    await _storage.write(key: _kToolCallLimit, value: '$normalized');
  }

  Future<void> toggleFavoriteModel(String modelId) async {
    final next = {...state.favoriteModels};
    if (next.contains(modelId)) {
      next.remove(modelId);
    } else {
      next.add(modelId);
    }
    state = state.copyWith(favoriteModels: next);
    try {
      await _storage.write(key: _kFavorites, value: jsonEncode(next.toList()));
    } catch (_) {}
  }

  Future<void> setAppLockEnabled(bool enabled) async {
    state = state.copyWith(appLockEnabled: enabled);
    try {
      await _storage.write(key: _kAppLock, value: enabled ? 'true' : 'false');
    } catch (_) {}
  }
}

final settingsProvider =
    StateNotifierProvider<SettingsController, SettingsState>(
      (ref) => SettingsController(),
    );

// ---------------------------------------------------------------------------
// Engine + model service
// ---------------------------------------------------------------------------

/// The one engine instance, kept configured from Settings. Created once
/// and reconfigured in place when the endpoint or API key changes:
/// rebuilding the provider would dispose the old engine, and dispose()
/// closes the per-generation HTTP clients — which killed any in-flight
/// reply (its partial was persisted with a generic failure) when the user
/// edited server settings mid-generation. RemoteEngine.configure only
/// swaps the fields the NEXT request reads, so an in-flight stream
/// finishes against the server it started with.
final engineProvider = Provider<InferenceEngine>((ref) {
  final settings = ref.read(settingsProvider);
  final engine = RemoteEngine(
    baseUrl: settings.baseUrl,
    apiKey: settings.apiKey,
  );
  ref.listen(
    settingsProvider.select((s) => (s.baseUrl, s.apiKey)),
    (_, next) => engine.configure(baseUrl: next.$1, apiKey: next.$2),
  );
  final fallbackEngine = FallbackEngine(
    primary: engine,
    candidates: () {
      final current = ref.read(settingsProvider);
      if (!current.fallbackEnabled) return const [];
      return [
        for (final profile in current.serverProfiles)
          if (profile.baseUrl.trim().isNotEmpty &&
              !profile.matches(
                baseUrl: current.baseUrl,
                apiKey: current.apiKey,
              ))
            FallbackCandidate(
              name: profile.name,
              baseUrl: profile.baseUrl,
              apiKey: profile.apiKey,
            ),
      ];
    },
  );
  ref.onDispose(engine.dispose);
  return fallbackEngine;
});

final modelServiceProvider = Provider<ModelService>((ref) {
  final service = ModelService();
  ref.onDispose(service.dispose);
  return service;
});

final serverDiscoveryProvider = Provider<ServerDiscoveryService>((ref) {
  final discovery = ServerDiscoveryService();
  ref.onDispose(discovery.dispose);
  return discovery;
});

final notebookServiceProvider = Provider<NotebookService>((ref) {
  return NotebookService();
});

final conversationExtrasProvider = Provider<ConversationExtrasStore>((ref) {
  return ConversationExtrasStore();
});

final routineServiceProvider = Provider<RoutineService>((ref) {
  return RoutineService();
});

final moaPresetStoreProvider = Provider<MoaPresetStore>((ref) {
  return MoaPresetStore();
});

final webSearchServiceProvider = Provider<WebSearchService>((ref) {
  final service = WebSearchService();
  ref.onDispose(service.dispose);
  return service;
});

final builtinToolExecutorProvider = Provider<BuiltinToolExecutor>((ref) {
  final executor = BuiltinToolExecutor(
    searchService: ref.watch(webSearchServiceProvider),
  );
  ref.onDispose(executor.dispose);
  return executor;
});

final documentServiceProvider = Provider<DocumentService>((ref) {
  return DocumentService();
});

final voiceServiceProvider = Provider<VoiceService>((ref) {
  return DeviceVoiceService();
});

final embeddingServiceProvider = Provider<EmbeddingService>((ref) {
  final service = EmbeddingService();
  ref.onDispose(service.dispose);
  return service;
});

final attachmentServiceProvider = Provider<AttachmentService>((ref) {
  return AttachmentService(videoFrameExtractor: deviceVideoFrames);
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
    this.loadedInstances = const {},
    this.unloadingModelIds = const {},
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

  /// Loaded instances per model id (from LM Studio's management API).
  /// Empty when the server does not expose loaded-instance state.
  final Map<String, List<String>> loadedInstances;

  /// Models with an in-flight unload request.
  final Set<String> unloadingModelIds;

  /// True when [modelId] currently has at least one loaded instance.
  bool isModelLoaded(String modelId) =>
      loadedInstances[modelId]?.isNotEmpty ?? false;

  bool isUnloadingModel(String modelId) => unloadingModelIds.contains(modelId);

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
    Map<String, List<String>>? loadedInstances,
    Set<String>? unloadingModelIds,
  }) {
    return ServerModelsState(
      models: models ?? this.models,
      isLoading: isLoading ?? this.isLoading,
      error: clearError ? null : (error ?? this.error),
      activeModelId: clearActiveModelId
          ? null
          : (activeModelId ?? this.activeModelId),
      loadingModelIds: loadingModelIds ?? this.loadingModelIds,
      loadedInstances: loadedInstances ?? this.loadedInstances,
      unloadingModelIds: unloadingModelIds ?? this.unloadingModelIds,
    );
  }
}

class ServerModelsController extends StateNotifier<ServerModelsState> {
  ServerModelsController(this._ref) : super(const ServerModelsState()) {
    _restoreFuture = _restoreActive();
    // The model list belongs to a specific endpoint + key: when either
    // changes, refetch instead of showing the old server's models.
    _settingsSub = _ref.listen(
      settingsProvider.select((s) => (s.baseUrl, s.apiKey)),
      (_, __) {
        // Never leave the previous server's models on screen while the new
        // endpoint is being queried: they belong to a different server and
        // selecting one would send a bogus model id.
        _settingsEpoch++;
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
  late final Future<void> _restoreFuture;

  /// Sequence number of the latest refresh; completions from older
  /// refreshes (or from before a settings change) are discarded.
  int _refreshSeq = 0;

  /// Incremented whenever the configured endpoint/key changes so background
  /// load/unload refreshes from the old server cannot touch the new state.
  int _settingsEpoch = 0;

  /// Set once the user (or a completed refresh) has chosen an active
  /// model, so the async restore of the saved selection cannot overwrite
  /// a newer choice.
  bool _selectionMade = false;

  Future<void> _restoreActive() async {
    try {
      final saved = await _storage.read(key: _kActiveModel);
      if (!mounted || saved == null || _selectionMade) return;
      state = state.copyWith(activeModelId: saved);
    } catch (_) {
      // Secure storage unavailable: the server selection still works in memory.
    }
  }

  /// (Re)fetch the server's model list from `GET /v1/models`.
  Future<void> refresh() async {
    final settings = _ref.read(settingsProvider);
    final seq = ++_refreshSeq;
    state = state.copyWith(isLoading: true, clearError: true);
    try {
      final fetched = await _ref
          .read(modelServiceProvider)
          .fetchModels(baseUrl: settings.baseUrl, apiKey: settings.apiKey);
      if (!mounted || seq != _refreshSeq) return; // stale response
      // Decision models and speculative drafters cannot hold a chat
      // conversation: hide them from the list and the picker.
      final models = fetched.where((m) => !isUtilityModelId(m.id)).toList();
      // Loaded-instance state powers the Unload button; optional servers
      // return an empty map and simply never show it.
      final loaded = await _ref
          .read(modelServiceProvider)
          .fetchLoadedInstances(
            baseUrl: settings.baseUrl,
            apiKey: settings.apiKey,
          );
      if (!mounted || seq != _refreshSeq) return;
      // F6: merge the native API's capability details (vision, tool use,
      // context limits, size…) when the server exposes them. Empty on
      // servers without the native API — models keep their plain fields.
      final details = await _ref
          .read(modelServiceProvider)
          .fetchModelDetails(
            baseUrl: settings.baseUrl,
            apiKey: settings.apiKey,
          );
      if (!mounted || seq != _refreshSeq) return;
      final merged = details.isEmpty
          ? models
          : [
              for (final m in models)
                details[m.id] != null ? m.withDetails(details[m.id]!) : m,
            ];
      // Wait for the saved selection read before choosing a fallback, so a
      // fast local /models response cannot overwrite the user's saved model.
      await _restoreFuture;
      if (!mounted || seq != _refreshSeq) return;
      // Keep the saved selection if the server still offers it; otherwise
      // default to the first chat-capable model so chat is usable
      // immediately (embedding models can't chat, so skip ids that look
      // like embedders when anything else is available).
      final fallback = merged.isEmpty
          ? null
          : merged
                .firstWhere((m) => !m.isEmbedding, orElse: () => merged.first)
                .id;
      final active = merged.any((m) => m.id == state.activeModelId)
          ? state.activeModelId
          : fallback;
      if (active != null) _selectionMade = true;
      state = state.copyWith(
        models: merged,
        isLoading: false,
        activeModelId: active,
        clearActiveModelId: active == null,
        loadedInstances: loaded,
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
    // Load into the engine first: if the model cannot be selected, the
    // active model and persisted preference must stay untouched.
    await _ref.read(engineProvider).loadModel(model.toModelInfo());
    if (!mounted) return;
    _selectionMade = true;
    state = state.copyWith(activeModelId: model.id);
    try {
      await _storage.write(key: _kActiveModel, value: model.id);
    } catch (_) {
      // Keep the in-memory selection even if secure storage is unavailable.
    }
  }

  /// Re-read which model instances are currently loaded. Safe to call when
  /// the server does not implement the management API (yields an empty map).
  Future<void> refreshLoaded() async {
    final epoch = _settingsEpoch;
    final settings = _ref.read(settingsProvider);
    final loaded = await _ref
        .read(modelServiceProvider)
        .fetchLoadedInstances(
          baseUrl: settings.baseUrl,
          apiKey: settings.apiKey,
        );
    if (!mounted || epoch != _settingsEpoch) return;
    state = state.copyWith(loadedInstances: loaded);
  }

  /// Ask the server to load [model] into memory now (optional endpoint).
  /// Returns true if the server accepted; false means unsupported — the
  /// server will typically JIT-load on the first chat request instead.
  Future<bool> requestLoad(ServerModel model) async {
    final epoch = _settingsEpoch;
    final settings = _ref.read(settingsProvider);
    state = state.copyWith(
      loadingModelIds: {...state.loadingModelIds, model.id},
    );
    try {
      final ok = await _ref
          .read(modelServiceProvider)
          .requestLoad(
            baseUrl: settings.baseUrl,
            apiKey: settings.apiKey,
            modelId: model.id,
          );
      if (ok && mounted && epoch == _settingsEpoch) await refreshLoaded();
      return ok;
    } finally {
      if (mounted && epoch == _settingsEpoch) {
        state = state.copyWith(
          loadingModelIds: {...state.loadingModelIds}..remove(model.id),
        );
      }
    }
  }

  /// Load [model] with explicit [options] (F5). Returns the service
  /// result so the UI can show the server's echoed applied config.
  Future<LoadResult> requestLoadWithOptions(
    ServerModel model,
    LoadOptions options,
  ) async {
    final epoch = _settingsEpoch;
    final settings = _ref.read(settingsProvider);
    state = state.copyWith(
      loadingModelIds: {...state.loadingModelIds, model.id},
    );
    try {
      final result = await _ref
          .read(modelServiceProvider)
          .requestLoadWithOptions(
            baseUrl: settings.baseUrl,
            apiKey: settings.apiKey,
            modelId: model.id,
            options: options,
          );
      if (result.accepted && mounted && epoch == _settingsEpoch) {
        await refreshLoaded();
      }
      return result;
    } finally {
      if (mounted && epoch == _settingsEpoch) {
        state = state.copyWith(
          loadingModelIds: {...state.loadingModelIds}..remove(model.id),
        );
      }
    }
  }

  /// Unload every loaded instance of [model] from server memory. Returns
  /// true when at least one instance was unloaded and none failed.
  Future<bool> unload(ServerModel model) async {
    final epoch = _settingsEpoch;
    state = state.copyWith(
      unloadingModelIds: {...state.unloadingModelIds, model.id},
    );
    try {
      var instances = state.loadedInstances[model.id];
      if (instances == null || instances.isEmpty) {
        await refreshLoaded();
        if (epoch != _settingsEpoch) return false;
        instances = state.loadedInstances[model.id];
      }
      if (instances == null || instances.isEmpty) return false;
      final service = _ref.read(modelServiceProvider);
      final settings = _ref.read(settingsProvider);
      var ok = true;
      for (final instanceId in instances) {
        if (epoch != _settingsEpoch) return false;
        final loaded = await service.unloadModel(
          baseUrl: settings.baseUrl,
          apiKey: settings.apiKey,
          instanceId: instanceId,
        );
        if (!loaded) ok = false;
      }
      if (mounted && epoch == _settingsEpoch) {
        final next = Map<String, List<String>>.from(state.loadedInstances)
          ..remove(model.id);
        if (ok) {
          state = state.copyWith(loadedInstances: next);
        } else {
          await refreshLoaded();
        }
      }
      return ok;
    } finally {
      if (mounted && epoch == _settingsEpoch) {
        state = state.copyWith(
          unloadingModelIds: {...state.unloadingModelIds}..remove(model.id),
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
