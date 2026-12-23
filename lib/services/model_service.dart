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
///
/// The OpenAI-compatible list only carries [id] and [ownedBy]. The richer
/// capability fields (F6) come from LM Studio's native
/// `GET /api/v1/models` and are merged in via [withDetails] /
/// [ServerModel.fromNativeJson]; every one of them stays null/false when
/// the server does not expose the native API, and the UI degrades to the
/// plain id-only presentation in that case.
class ServerModel {
  const ServerModel({
    required this.id,
    this.ownedBy,
    this.type,
    this.format,
    this.quantName,
    this.paramsLabel,
    this.sizeBytes,
    this.maxContextLength,
    this.loadedContextLength,
    this.vision,
    this.trainedForToolUse,
    this.reasoning,
  });

  /// The model identifier sent as `model` in chat requests.
  final String id;

  /// `owned_by` from the server payload, when present (e.g. 'organization-owner').
  final String? ownedBy;

  /// Native model type: 'llm', 'embedding', or 'vlm' (LM Studio). Null when
  /// the server never reported it.
  final String? type;

  /// On-disk format, e.g. 'gguf' or 'mlx' (native API).
  final String? format;

  /// Quantization label, e.g. 'Q4_K_M' or 'MLX 4bit' (native API).
  final String? quantName;

  /// Parameter-count label as the server reports it, e.g. '7B' (native API).
  final String? paramsLabel;

  /// On-disk size in bytes (native API), when reported.
  final int? sizeBytes;

  /// The model's real maximum context length (native API), when reported.
  final int? maxContextLength;

  /// Context length of the currently loaded instance, when one is loaded
  /// and the server reported its config. Null when not loaded / unknown.
  final int? loadedContextLength;

  /// True/false when the server reported vision capability; null = unknown.
  final bool? vision;

  /// True/false when the server reported tool-use training; null = unknown.
  final bool? trainedForToolUse;

  /// True/false when the server reported reasoning support; null = unknown.
  final bool? reasoning;

  /// Embedding models cannot hold a chat conversation. Known from the
  /// native type when available, otherwise from the id heuristic the app
  /// has always used.
  bool get isEmbedding =>
      type == 'embedding' || id.toLowerCase().contains('embed');

  /// Vision is only *known* false when the server explicitly reported it;
  /// an unknown capability must never disable attachments.
  bool get visionKnownUnsupported => vision == false;

  ModelInfo toModelInfo() => ModelInfo(id: id, name: id);

  ServerModel copyWith({
    String? type,
    String? format,
    String? quantName,
    String? paramsLabel,
    int? sizeBytes,
    int? maxContextLength,
    int? loadedContextLength,
    bool clearLoadedContextLength = false,
    bool? vision,
    bool? trainedForToolUse,
    bool? reasoning,
  }) {
    return ServerModel(
      id: id,
      ownedBy: ownedBy,
      type: type ?? this.type,
      format: format ?? this.format,
      quantName: quantName ?? this.quantName,
      paramsLabel: paramsLabel ?? this.paramsLabel,
      sizeBytes: sizeBytes ?? this.sizeBytes,
      maxContextLength: maxContextLength ?? this.maxContextLength,
      loadedContextLength: clearLoadedContextLength
          ? null
          : (loadedContextLength ?? this.loadedContextLength),
      vision: vision ?? this.vision,
      trainedForToolUse: trainedForToolUse ?? this.trainedForToolUse,
      reasoning: reasoning ?? this.reasoning,
    );
  }

  /// Merge the rich native-API fields of [details] into this model,
  /// keeping this model's id/ownedBy (the OpenAI list is authoritative
  /// for what can be sent in chat requests).
  ServerModel withDetails(ServerModel details) {
    return ServerModel(
      id: id,
      ownedBy: ownedBy,
      type: details.type ?? type,
      format: details.format ?? format,
      quantName: details.quantName ?? quantName,
      paramsLabel: details.paramsLabel ?? paramsLabel,
      sizeBytes: details.sizeBytes ?? sizeBytes,
      maxContextLength: details.maxContextLength ?? maxContextLength,
      loadedContextLength: details.loadedContextLength ?? loadedContextLength,
      vision: details.vision ?? vision,
      trainedForToolUse: details.trainedForToolUse ?? trainedForToolUse,
      reasoning: details.reasoning ?? reasoning,
    );
  }

  factory ServerModel.fromJson(Map<String, dynamic> json) {
    return ServerModel(
      id: json['id'] as String,
      ownedBy: json['owned_by'] as String?,
    );
  }

  /// Parse one entry of LM Studio's native `GET /api/v1/models` reply
  /// (`models[]`, keyed by `key`). Tolerant by design: any field the
  /// server omits or types unexpectedly simply stays unknown.
  factory ServerModel.fromNativeJson(Map<String, dynamic> json) {
    String? str(Object? v) => v is String && v.isNotEmpty ? v : null;
    int? intOf(Object? v) => v is num ? v.toInt() : null;
    bool? boolOf(Object? v) => v is bool ? v : null;

    String? quant;
    final q = json['quantization'];
    if (q is Map) {
      quant = str(q['name']);
      if (quant == null && q['bits'] is num) quant = '${q['bits']}bit';
    }
    String? params;
    final p = json['params'];
    if (p is String && p.isNotEmpty) {
      params = p;
    } else if (p is num) {
      params = p >= 1000000000
          ? '${(p / 1000000000).toStringAsFixed(1)}B'
          : '${(p / 1000000).toStringAsFixed(0)}M';
    }
    bool? vision;
    bool? tools;
    bool? reasoning;
    final caps = json['capabilities'];
    if (caps is Map) {
      vision = boolOf(caps['vision']);
      tools = boolOf(caps['trained_for_tool_use'] ?? caps['tool_use']);
      reasoning = boolOf(caps['reasoning']);
    } else if (caps is List) {
      // Current LM Studio reports capabilities as a list of names, e.g.
      // ['tool_use'] (or ['vision', ...]). Absence stays unknown rather
      // than false so older/minimal servers never wrongly block images.
      bool has(String name) => caps.any((c) => c == name);
      if (has('vision')) vision = true;
      if (has('trained_for_tool_use') || has('tool_use')) tools = true;
      if (has('reasoning')) reasoning = true;
    }
    // A VLM is vision-capable by definition even when the capabilities
    // object is absent.
    if (vision == null && json['type'] == 'vlm') vision = true;
    int? loadedCtx;
    final instances = json['loaded_instances'];
    if (instances is List) {
      for (final inst in instances) {
        if (inst is! Map) continue;
        final config = inst['config'];
        if (config is Map) {
          loadedCtx = intOf(config['context_length']) ?? loadedCtx;
        }
      }
    }
    return ServerModel(
      id: (json['key'] ?? json['id'] ?? '') as String,
      type: str(json['type']),
      format: str(json['format']),
      quantName: quant,
      paramsLabel: params,
      sizeBytes: intOf(json['size_bytes']),
      maxContextLength: intOf(json['max_context_length']),
      loadedContextLength: loadedCtx,
      vision: vision,
      trainedForToolUse: tools,
      reasoning: reasoning,
    );
  }
}

/// User-chosen options for a server-side model load (F5), sent as the
/// `load_config` object of `POST /api/v1/models/load`. Every field is
/// optional; null fields are omitted so the server default applies.
/// There is deliberately NO ttl field — the REST load endpoint has none.
class LoadOptions {
  const LoadOptions({
    this.contextLength,
    this.flashAttention,
    this.evalBatchSize,
    this.numExperts,
    this.offloadKvCacheToGpu,
  });

  final int? contextLength;
  final bool? flashAttention;
  final int? evalBatchSize;
  final int? numExperts;
  final bool? offloadKvCacheToGpu;

  bool get isEmpty =>
      contextLength == null &&
      flashAttention == null &&
      evalBatchSize == null &&
      numExperts == null &&
      offloadKvCacheToGpu == null;

  Map<String, dynamic> toLoadConfigJson() => {
        if (contextLength != null) 'context_length': contextLength,
        if (flashAttention != null) 'flash_attention': flashAttention,
        if (evalBatchSize != null) 'eval_batch_size': evalBatchSize,
        if (numExperts != null) 'num_experts': numExperts,
        if (offloadKvCacheToGpu != null)
          'offload_kv_cache_to_gpu': offloadKvCacheToGpu,
      };

  /// Parse an applied-config object echoed back by the server (same keys
  /// as [toLoadConfigJson]).
  factory LoadOptions.fromLoadConfigJson(Map<String, dynamic> json) {
    int? intOf(String k) => json[k] is num ? (json[k] as num).toInt() : null;
    bool? boolOf(String k) => json[k] is bool ? json[k] as bool : null;
    return LoadOptions(
      contextLength: intOf('context_length'),
      flashAttention: boolOf('flash_attention'),
      evalBatchSize: intOf('eval_batch_size'),
      numExperts: intOf('num_experts'),
      offloadKvCacheToGpu: boolOf('offload_kv_cache_to_gpu'),
    );
  }

  /// Short human summary of the set/applied options, for snackbars.
  String describe() {
    final parts = <String>[
      if (contextLength != null) 'context $contextLength',
      if (flashAttention != null)
        'flash attention ${flashAttention! ? 'on' : 'off'}',
      if (evalBatchSize != null) 'eval batch $evalBatchSize',
      if (numExperts != null) 'experts $numExperts',
      if (offloadKvCacheToGpu != null)
        'KV offload ${offloadKvCacheToGpu! ? 'on' : 'off'}',
    ];
    return parts.join(' · ');
  }
}

/// Outcome of a load request with options (F5).
class LoadResult {
  const LoadResult({required this.accepted, this.appliedConfig});

  /// True when the server accepted the load (HTTP 2xx).
  final bool accepted;

  /// The config the server says it applied (its echo of `load_config`),
  /// when the response carried one.
  final LoadOptions? appliedConfig;
}

/// A remote model download job on the server (F11). Started ONLY from
/// the deliberate user-initiated download flow in the Models screen —
/// nothing in this app ever starts a download on its own.
class DownloadStatus {
  const DownloadStatus({
    required this.jobId,
    required this.status,
    this.fraction,
    this.downloadedBytes,
    this.totalBytes,
    this.bytesPerSecond,
    this.etaSeconds,
    this.errorMessage,
  });

  final String jobId;

  /// Server-reported state, normalized to lowercase ('downloading',
  /// 'completed', 'failed', ...). Unknown values are passed through.
  final String status;

  /// 0..1 completion fraction when the server reported one (directly, as
  /// a percent, or derivable from the byte counts).
  final double? fraction;
  final int? downloadedBytes;
  final int? totalBytes;
  final double? bytesPerSecond;
  final int? etaSeconds;
  final String? errorMessage;

  bool get isComplete =>
      status == 'completed' || status == 'complete' || status == 'done';
  bool get isFailed =>
      status == 'failed' || status == 'error' || status == 'cancelled';

  factory DownloadStatus.fromJson(Map<String, dynamic> json) {
    int? intOf(List<String> keys) {
      for (final k in keys) {
        final v = json[k];
        if (v is num) return v.toInt();
      }
      return null;
    }

    double? doubleOf(List<String> keys) {
      for (final k in keys) {
        final v = json[k];
        if (v is num) return v.toDouble();
      }
      return null;
    }

    final downloaded = intOf(['downloaded_bytes', 'downloadedBytes', 'bytes_downloaded']);
    final total = intOf(['total_bytes', 'totalBytes', 'size_bytes']);
    var fraction = doubleOf(['fraction', 'progress_fraction']);
    if (fraction == null) {
      final pct = doubleOf(['progress', 'percent', 'percentage']);
      if (pct != null) fraction = pct > 1 ? pct / 100 : pct;
    }
    if (fraction == null && downloaded != null && total != null && total > 0) {
      fraction = downloaded / total;
    }
    final rawStatus = json['status'] ?? json['state'] ?? 'unknown';
    return DownloadStatus(
      jobId: (json['job_id'] ?? json['id'] ?? '').toString(),
      status: rawStatus.toString().toLowerCase(),
      fraction: fraction?.clamp(0.0, 1.0),
      downloadedBytes: downloaded,
      totalBytes: total,
      bytesPerSecond: doubleOf(
          ['bytes_per_second', 'speed_bytes_per_second', 'speed', 'download_speed']),
      etaSeconds: intOf(['eta_seconds', 'etaSeconds', 'eta']),
      errorMessage: (json['error'] ?? json['error_message'])?.toString(),
    );
  }

  /// Human progress line: bytes, speed and ETA for whichever the server
  /// reported. Empty when it reported nothing numeric.
  String describe() {
    String fmtBytes(num bytes) {
      if (bytes >= 1073741824) {
        return (bytes / 1073741824).toStringAsFixed(2) + ' GB';
      }
      if (bytes >= 1048576) return (bytes / 1048576).toStringAsFixed(1) + ' MB';
      if (bytes >= 1024) return (bytes / 1024).toStringAsFixed(0) + ' KB';
      return bytes.toInt().toString() + ' B';
    }

    final parts = <String>[
      if (downloadedBytes != null && totalBytes != null)
        fmtBytes(downloadedBytes!) + ' of ' + fmtBytes(totalBytes!),
      if (downloadedBytes != null && totalBytes == null)
        fmtBytes(downloadedBytes!) + ' downloaded',
      if (bytesPerSecond != null && bytesPerSecond! > 0)
        fmtBytes(bytesPerSecond!) + '/s',
      if (etaSeconds != null && etaSeconds! > 0)
        'about ' + etaSeconds.toString() + 's left',
    ];
    return parts.join(' - ');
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
    final result = await requestLoadWithOptions(
      baseUrl: baseUrl,
      apiKey: apiKey,
      modelId: modelId,
    );
    return result.accepted;
  }

  /// Load [modelId] with explicit [options] (F5). The request body is
  /// `{"model": ..., "load_config": {...}}` when options are set. The
  /// result carries the server's echoed applied config when the response
  /// includes one (`load_config` / `echo_load_config`, top-level or on
  /// the created instance), so the UI can show what actually applied.
  Future<LoadResult> requestLoadWithOptions({
    required String baseUrl,
    String? apiKey,
    required String modelId,
    LoadOptions options = const LoadOptions(),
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
            body: jsonEncode({
              'model': modelId,
              if (!options.isEmpty) 'load_config': options.toLoadConfigJson(),
            }),
          )
          .timeout(const Duration(seconds: 120));
      final accepted = response.statusCode >= 200 && response.statusCode < 300;
      LoadOptions? applied;
      if (accepted && response.body.isNotEmpty) {
        try {
          final decoded = jsonDecode(response.body);
          if (decoded is Map) {
            final direct = decoded['load_config'] ?? decoded['echo_load_config'];
            if (direct is Map) {
              applied = LoadOptions.fromLoadConfigJson(
                  Map<String, dynamic>.from(direct));
            } else {
              // Some replies nest the config on the instance object.
              for (final key in ['instance', 'model_instance']) {
                final inst = decoded[key];
                if (inst is Map && inst['config'] is Map) {
                  applied = LoadOptions.fromLoadConfigJson(
                      Map<String, dynamic>.from(inst['config'] as Map));
                }
              }
            }
          }
        } catch (_) {
          // An unreadable echo never fails the load itself.
        }
      }
      return LoadResult(accepted: accepted, appliedConfig: applied);
    } catch (_) {
      return const LoadResult(accepted: false);
    }
  }

  /// Rich per-model details from LM Studio's native
  /// `GET {origin}/api/v1/models` (F6), keyed by model key. Returns an
  /// empty map when the endpoint is unavailable or unreadable — callers
  /// then keep the plain OpenAI-list fields.
  Future<Map<String, ServerModel>> fetchModelDetails({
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
      final details = <String, ServerModel>{};
      for (final entry in list) {
        if (entry is! Map) continue;
        final model =
            ServerModel.fromNativeJson(Map<String, dynamic>.from(entry));
        if (model.id.isNotEmpty) details[model.id] = model;
      }
      return details;
    } catch (_) {
      return const {};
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

  /// Start a remote model download on the server (F11):
  /// `POST {origin}/api/v1/models/download` with the model the user typed
  /// (an LM Studio model key or a Hugging Face repo/link) and an optional
  /// quantization choice. Returns the server's job id, or null when the
  /// server does not support downloads / refused the request. This is
  /// only ever called from the user's explicit Download action.
  Future<String?> startDownload({
    required String baseUrl,
    String? apiKey,
    required String model,
    String? quantization,
  }) async {
    try {
      final uri =
          Uri.parse(_managementBase(baseUrl) + '/api/v1/models/download');
      final response = await _client
          .post(
            uri,
            headers: {
              ..._headers(apiKey),
              'Content-Type': 'application/json',
            },
            body: jsonEncode({
              'model': model,
              if (quantization != null && quantization.isNotEmpty)
                'quantization': quantization,
            }),
          )
          .timeout(const Duration(seconds: 30));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        return null;
      }
      if (response.body.isEmpty) return '';
      final decoded = jsonDecode(response.body);
      if (decoded is Map) {
        final id = decoded['job_id'] ?? decoded['id'] ?? decoded['download_id'];
        return id?.toString() ?? '';
      }
      return '';
    } catch (_) {
      return null;
    }
  }

  /// Poll one download job: `GET {origin}/api/v1/models/download/status/{job_id}`.
  /// Returns null when the status cannot be read (server gone, job
  /// unknown) — the UI treats repeated nulls as a stalled download.
  Future<DownloadStatus?> fetchDownloadStatus({
    required String baseUrl,
    String? apiKey,
    required String jobId,
  }) async {
    try {
      final uri = Uri.parse(_managementBase(baseUrl) +
          '/api/v1/models/download/status/' +
          Uri.encodeComponent(jobId));
      final response =
          await _client.get(uri, headers: _headers(apiKey)).timeout(
                const Duration(seconds: 10),
              );
      if (response.statusCode != 200) return null;
      final decoded = jsonDecode(response.body);
      if (decoded is! Map) return null;
      final map = Map<String, dynamic>.from(decoded);
      // Some servers nest the job object one level down.
      final nested = map['job'] ?? map['download'];
      final effective =
          nested is Map ? Map<String, dynamic>.from(nested) : map;
      final status = DownloadStatus.fromJson(effective);
      return status.jobId.isEmpty
          ? DownloadStatus(
              jobId: jobId,
              status: status.status,
              fraction: status.fraction,
              downloadedBytes: status.downloadedBytes,
              totalBytes: status.totalBytes,
              bytesPerSecond: status.bytesPerSecond,
              etaSeconds: status.etaSeconds,
              errorMessage: status.errorMessage,
            )
          : status;
    } catch (_) {
      return null;
    }
  }

  void dispose() => _client.close();
}
