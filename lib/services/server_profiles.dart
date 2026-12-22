import 'dart:convert';

import 'package:uuid/uuid.dart';

/// One saved server endpoint (F4): a name plus the base URL and optional
/// API key the app should use while the profile is active. Profiles hold
/// no credentials beyond what the user typed (or the app's existing
/// dummy-key pattern) — the fleet presets below ship with names and, for
/// the Mac, the app's existing default URL only.
class ServerProfile {
  const ServerProfile({
    required this.id,
    required this.name,
    required this.baseUrl,
    this.apiKey,
  });

  final String id;
  final String name;
  final String baseUrl;
  final String? apiKey;

  ServerProfile copyWith({String? name, String? baseUrl, String? apiKey,
      bool clearApiKey = false}) {
    return ServerProfile(
      id: id,
      name: name ?? this.name,
      baseUrl: baseUrl ?? this.baseUrl,
      apiKey: clearApiKey ? null : (apiKey ?? this.apiKey),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'baseUrl': baseUrl,
        if (apiKey != null && apiKey!.isNotEmpty) 'apiKey': apiKey,
      };

  factory ServerProfile.fromJson(Map<String, dynamic> json) {
    return ServerProfile(
      id: json['id'] as String,
      name: (json['name'] as String?) ?? 'Server',
      baseUrl: (json['baseUrl'] as String?) ?? '',
      apiKey: json['apiKey'] as String?,
    );
  }

  /// True when this profile describes the endpoint currently in use.
  bool matches({required String baseUrl, String? apiKey}) =>
      this.baseUrl == baseUrl && (this.apiKey ?? '') == (apiKey ?? '');
}

/// Preset profiles seeded on first run (F4): Duckets' fleet by name, with
/// URLs left for him to fill in — except the Mac Studio, which uses the
/// app's long-standing default endpoint. No keys are baked in.
List<ServerProfile> defaultServerProfiles(String defaultBaseUrl) => [
      ServerProfile(
        id: 'preset-mac-studio',
        name: 'Mac Studio',
        baseUrl: defaultBaseUrl,
      ),
      const ServerProfile(id: 'preset-grievous', name: 'Grievous', baseUrl: ''),
      const ServerProfile(id: 'preset-batman', name: 'Batman', baseUrl: ''),
    ];

String encodeServerProfiles(List<ServerProfile> profiles) =>
    jsonEncode(profiles.map((p) => p.toJson()).toList());

/// Decode a stored profile list; corrupt entries are skipped, never fatal.
List<ServerProfile> decodeServerProfiles(String? stored) {
  if (stored == null || stored.isEmpty) return const [];
  try {
    final decoded = jsonDecode(stored);
    if (decoded is! List) return const [];
    return decoded
        .whereType<Map<String, dynamic>>()
        .where((m) => m['id'] is String)
        .map(ServerProfile.fromJson)
        .toList();
  } catch (_) {
    return const [];
  }
}

String newServerProfileId() => const Uuid().v4();
