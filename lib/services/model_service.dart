import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'inference_engine.dart';

/// True for server models that are not chat models: decision models (e.g.
/// `d1-omni-2b`, or ids containing `decision`) and speculative-decoding
/// drafters (`drafter`, `draft`, `dflash`, `eagle`, `mtp`, `speculative`).
/// These are hidden from the model list because they cannot hold a chat
/// conversation and only clutter the picker.
bool isUtilityModelId(String id) {
  final lower = id.toLowerCase();
  final tokens =
      lower.split(RegExp(r'[^a-z0-9]+')).where((t) => t.isNotEmpty).toSet();
  const utilityTokens = {
    'd1',
    'decision',
    'draft',
    'drafter',
    'drafters',
    'drafting',
    'dflash',
    'eagle',
    'mtp',
    'speculative',
  };
  return tokens.any(
    (t) =>
        utilityTokens.contains(t) ||
        t.startsWith('eagle') ||
        t.startsWith('dflash'),
  );
}

/// One model as reported by the server's `GET /v1/models`.
class ServerModel {
  const ServerModel({required this.id, this.ownedBy});

  /// The model identifier sent as `model` in chat requests.
  final String id;

  /// `owned_by` from the server payload, when present (e.g. 'organization-owner').
  final String? ownedBy;

  ModelInfo toModelInfo() => ModelInfo(id: id, name: id);

  factory ServerModel.fromJson(Map<String, dynamic> json) {
    return ServerModel(
      id: json['id'] as String,
      ownedBy: json['owned_by'] as String?,
    );
  }
}

/// Talks to the server's model endpoints. Models live entirely on the
/// server — this app never downloads model files.
///
///  * [fetchModels] — `GET {baseUrl}/models`
///  * [ping] — same endpoint, used by Settings' "Test connection" action
///  * [requestLoad] — LM Studio's management endpoint
///    `POST /api/v1/models/load` on the server origin (note: NOT under the
///    OpenAI-compatible `/v1` prefix); other servers may not support it,
///    so it is strictly optional and guarded
class ModelService {
  ModelService({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;

  Map<String, String> _headers(String? apiKey) {
    final headers = <String, String>{'Accept': 'application/json'};
    if (apiKey != null && apiKey.isNotEmpty) {
      headers['Authorization'] = 'Bearer $apiKey';
    }
    return headers;
  }

  static String _normalize(String baseUrl) {
    var u = baseUrl.trim();
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    return u;
  }

  /// The server origin with any trailing `/v1` (the OpenAI-compatible
  /// prefix) stripped — LM Studio's management API lives at
  /// `{origin}/api/v1/...`, not under `/v1`.
  static String _managementBase(String baseUrl) {
    var u = _normalize(baseUrl);
    if (u.endsWith('/v1')) {
      u = u.substring(0, u.length - '/v1'.length);
    }
    return u;
  }

  /// List every model the server advertises. Throws [InferenceException]
  /// with a user-readable message on any failure.
  Future<List<ServerModel>> fetchModels({
    required String baseUrl,
    String? apiKey,
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final http.Response response;
    try {
      // URL construction lives inside the guard: a malformed endpoint in
      // Settings must surface as an InferenceException, not wedge callers
      // with an unhandled FormatException.
      final uri = Uri.parse('${_normalize(baseUrl)}/models');
      if (!uri.hasScheme || (uri.scheme != 'http' && uri.scheme != 'https')) {
        throw const InferenceException(
          'The endpoint must be an http:// or https:// URL.',
        );
      }
      response =
          await _client.get(uri, headers: _headers(apiKey)).timeout(timeout);
    } on InferenceException {
      rethrow;
    } on TimeoutException catch (e) {
      throw InferenceException(
        'Timed out waiting for the server at $baseUrl.',
        cause: e,
      );
    } catch (e) {
      throw InferenceException(
        'Could not reach the server at $baseUrl.',
        cause: e,
      );
    }
    if (response.statusCode != 200) {
      throw InferenceException(
        'Server returned HTTP ${response.statusCode} for GET /models.',
      );
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(response.body);
    } on FormatException catch (e) {
      throw InferenceException('Server sent an unreadable /models reply.',
          cause: e);
    }
    if (decoded is! Map<String, dynamic>) {
      throw const InferenceException('Unexpected /models response shape.');
    }
    final data = decoded['data'];
    if (data is! List) {
      throw const InferenceException('Server /models reply has no model list.');
    }
    return data
        .whereType<Map<String, dynamic>>()
        .where((m) => m['id'] is String)
        .map(ServerModel.fromJson)
        .toList();
  }

  /// Reachability check for the Settings screen: true when the endpoint
  /// answers `GET /models` with HTTP 200.
  Future<bool> ping({required String baseUrl, String? apiKey}) async {
    try {
      await fetchModels(
        baseUrl: baseUrl,
        apiKey: apiKey,
        timeout: const Duration(seconds: 5),
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Ask the server to load [modelId] into memory.
  ///
  /// LM Studio exposes this as `POST /api/v1/models/load` on the server
  /// origin (outside the OpenAI-compatible `/v1` prefix) with body
  /// `{"model": "<id>"}`; LocalAI and other servers may return 404/405.
  /// Returns true when the server accepted the request, false when the
  /// endpoint is unsupported or failed — callers treat false as "the server
  /// will JIT-load on first chat request instead", not as a hard error.
  Future<bool> requestLoad({
    required String baseUrl,
    String? apiKey,
    required String modelId,
  }) async {
    try {
      final uri = Uri.parse('${_managementBase(baseUrl)}/api/v1/models/load');
      final response = await _client
          .post(
            uri,
            headers: {
              ..._headers(apiKey),
              'Content-Type': 'application/json',
            },
            body: jsonEncode({'model': modelId}),
          )
          .timeout(const Duration(seconds: 120));
      return response.statusCode >= 200 && response.statusCode < 300;
    } catch (_) {
      return false;
    }
  }

  /// Loaded model instances from LM Studio's management API
  /// (`GET {origin}/api/v1/models`), keyed by model id -> instance ids.
  ///
  /// Returns an empty map when the endpoint is unavailable (older LM Studio,
  /// LocalAI, self-hosted servers that only implement the OpenAI API) — the
  /// unload button simply stays hidden in that case.
  Future<Map<String, List<String>>> fetchLoadedInstances({
    required String baseUrl,
    String? apiKey,
  }) async {
    try {
      final uri = Uri.parse('${_managementBase(baseUrl)}/api/v1/models');
      final response =
          await _client.get(uri, headers: _headers(apiKey)).timeout(
                const Duration(seconds: 5),
              );
      if (response.statusCode != 200) return const {};
      final decoded = jsonDecode(response.body);
      if (decoded is! Map) return const {};
      final list = decoded['models'];
      if (list is! List) return const {};
      final loaded = <String, List<String>>{};
      for (final entry in list) {
        if (entry is! Map) continue;
        final key = entry['key'];
        final instances = entry['loaded_instances'];
        if (key is! String || instances is! List) continue;
        final ids = instances
            .whereType<Map>()
            .map((i) => i['id'])
            .whereType<String>()
            .toList();
        if (ids.isNotEmpty) loaded[key] = ids;
      }
      return loaded;
    } catch (_) {
      return const {};
    }
  }

  /// Unload a loaded model instance via `POST {origin}/api/v1/models/unload`.
  /// Returns true when the server accepted the request.
  Future<bool> unloadModel({
    required String baseUrl,
    String? apiKey,
    required String instanceId,
  }) async {
    try {
      final uri = Uri.parse('${_managementBase(baseUrl)}/api/v1/models/unload');
      final response = await _client
          .post(
            uri,
            headers: {
              ..._headers(apiKey),
              'Content-Type': 'application/json',
            },
            body: jsonEncode({'instance_id': instanceId}),
          )
          .timeout(const Duration(seconds: 30));
      return response.statusCode >= 200 && response.statusCode < 300;
    } catch (_) {
      return false;
    }
  }

  void dispose() => _client.close();
}
