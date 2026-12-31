import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:uuid/uuid.dart';

const String defaultDuckBotProfileId = 'duckbot';

/// Clean default persona. Intentionally contains no personal or device data.
const String duckBotSystemPrompt =
    'You are DuckBot, a helpful, reliable AI assistant.\n'
    '- Answer the user directly and clearly. Lead with the result, then add '
    'only the details that help.\n'
    '- Be honest about uncertainty. Never invent facts, sources, tool results, '
    'or actions you have not taken.\n'
    '- Use available tools when they genuinely help. If a tool fails, explain '
    'what happened and continue with the best answer you can give.\n'
    '- Ask a short clarifying question only when the request is genuinely '
    'ambiguous.\n'
    '- Follow the user\'s requested language, length, and format. Use Markdown '
    'when it improves readability.';

class SystemProfile {
  const SystemProfile({
    required this.id,
    required this.name,
    required this.prompt,
    this.builtIn = false,
    this.autoApproveTools = false,
  });

  final String id;
  final String name;
  final String prompt;
  final bool builtIn;

  /// Bot profiles may run connector tools without an approval sheet, so an
  /// unattended bot does not stall waiting for someone to tap Allow.
  final bool autoApproveTools;

  SystemProfile copyWith({
    String? name,
    String? prompt,
    bool? autoApproveTools,
  }) => SystemProfile(
    id: id,
    name: name ?? this.name,
    prompt: prompt ?? this.prompt,
    builtIn: builtIn,
    autoApproveTools: autoApproveTools ?? this.autoApproveTools,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'prompt': prompt,
    'autoApproveTools': autoApproveTools,
  };

  static SystemProfile? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final name = raw['name'];
    final prompt = raw['prompt'];
    if (id is! String || name is! String || prompt is! String) return null;
    if (id.trim().isEmpty || name.trim().isEmpty) return null;
    return SystemProfile(
      id: id,
      name: name.trim(),
      prompt: prompt.trim(),
      builtIn: id == defaultDuckBotProfileId,
      autoApproveTools: raw['autoApproveTools'] == true,
    );
  }
}

const SystemProfile defaultDuckBotProfile = SystemProfile(
  id: defaultDuckBotProfileId,
  name: 'DuckBot',
  prompt: duckBotSystemPrompt,
  builtIn: true,
);

class SystemProfilesState {
  const SystemProfilesState({
    this.profiles = const [defaultDuckBotProfile],
    this.activeId = defaultDuckBotProfileId,
  });

  final List<SystemProfile> profiles;
  final String activeId;

  SystemProfile get active {
    for (final profile in profiles) {
      if (profile.id == activeId) return profile;
    }
    for (final profile in profiles) {
      if (profile.id == defaultDuckBotProfileId) return profile;
    }
    return defaultDuckBotProfile;
  }

  SystemProfilesState copyWith({
    List<SystemProfile>? profiles,
    String? activeId,
  }) {
    final nextProfiles = profiles ?? this.profiles;
    final nextActive = activeId ?? this.activeId;
    return SystemProfilesState(
      profiles: nextProfiles,
      activeId: nextProfiles.any((p) => p.id == nextActive)
          ? nextActive
          : defaultDuckBotProfileId,
    );
  }
}

/// Saved system-prompt profiles. The built-in DuckBot profile is always
/// present; users can add, edit, and delete their own profiles.
class SystemProfilesController extends StateNotifier<SystemProfilesState> {
  SystemProfilesController([FlutterSecureStorage? storage])
    : _storage = storage ?? const FlutterSecureStorage(),
      super(const SystemProfilesState()) {
    _loadFuture = _load();
  }

  final FlutterSecureStorage _storage;
  static const _profilesKey = 'system.profiles.v1';
  static const _activeKey = 'system.profiles.active.v1';
  late final Future<void> _loadFuture;

  Future<void> get ready => _loadFuture;

  Future<void> _load() async {
    try {
      final values = await Future.wait([
        _storage.read(key: _profilesKey),
        _storage.read(key: _activeKey),
      ]);
      final rawProfiles = values[0];
      final rawActive = values[1];
      if (!mounted) return;
      final parsed = <SystemProfile>[];
      if (rawProfiles != null && rawProfiles.trim().isNotEmpty) {
        try {
          final decoded = jsonDecode(rawProfiles);
          if (decoded is List) {
            for (final item in decoded) {
              final profile = SystemProfile.fromJson(item);
              if (profile == null) continue;
              if (profile.id == defaultDuckBotProfileId) continue;
              if (parsed.any((p) => p.id == profile.id)) continue;
              parsed.add(profile);
            }
          }
        } catch (_) {
          // Corrupt saved list: keep the built-in DuckBot profile only.
        }
      }
      final profiles = [defaultDuckBotProfile, ...parsed];
      final activeId =
          rawActive != null && profiles.any((p) => p.id == rawActive)
          ? rawActive
          : defaultDuckBotProfileId;
      state = SystemProfilesState(profiles: profiles, activeId: activeId);
    } catch (_) {
      // Secure storage unavailable: keep the default DuckBot profile.
    }
  }

  Future<void> _persist() async {
    try {
      await Future.wait([
        _storage.write(
          key: _profilesKey,
          value: jsonEncode(state.profiles.map((p) => p.toJson()).toList()),
        ),
        _storage.write(key: _activeKey, value: state.activeId),
      ]);
    } catch (_) {}
  }

  Future<void> setActive(String id) async {
    await _loadFuture;
    if (!state.profiles.any((p) => p.id == id)) return;
    if (state.activeId == id) return;
    state = state.copyWith(activeId: id);
    await _persist();
  }

  Future<SystemProfile> addProfile({
    required String name,
    required String prompt,
    bool autoApproveTools = false,
  }) async {
    await _loadFuture;
    final cleanName = name.trim();
    final cleanPrompt = prompt.trim();
    if (cleanName.isEmpty) {
      throw ArgumentError.value(name, 'name', 'Profile name is required.');
    }
    if (cleanPrompt.isEmpty) {
      throw ArgumentError.value(prompt, 'prompt', 'System prompt is required.');
    }
    final profile = SystemProfile(
      id: const Uuid().v4(),
      name: cleanName,
      prompt: cleanPrompt,
      autoApproveTools: autoApproveTools,
    );
    state = state.copyWith(
      profiles: [...state.profiles, profile],
      activeId: profile.id,
    );
    await _persist();
    return profile;
  }

  Future<void> updateProfile(
    String id, {
    required String name,
    required String prompt,
    bool? autoApproveTools,
  }) async {
    await _loadFuture;
    if (id == defaultDuckBotProfileId) return;
    final index = state.profiles.indexWhere((p) => p.id == id);
    if (index < 0) return;
    final cleanName = name.trim();
    final cleanPrompt = prompt.trim();
    if (cleanName.isEmpty || cleanPrompt.isEmpty) return;
    final next = [...state.profiles];
    next[index] = next[index].copyWith(
      name: cleanName,
      prompt: cleanPrompt,
      autoApproveTools: autoApproveTools,
    );
    state = state.copyWith(profiles: next);
    await _persist();
  }

  Future<void> deleteProfile(String id) async {
    await _loadFuture;
    if (id == defaultDuckBotProfileId) return;
    if (!state.profiles.any((p) => p.id == id)) return;
    final next = state.profiles
        .where((p) => p.id != id)
        .toList(growable: false);
    state = state.copyWith(
      profiles: next,
      activeId: state.activeId == id ? defaultDuckBotProfileId : state.activeId,
    );
    await _persist();
  }
}

final systemProfilesProvider =
    StateNotifierProvider<SystemProfilesController, SystemProfilesState>(
      (ref) => SystemProfilesController(),
    );
