import 'dart:convert';
import 'dart:math' as math;

import 'package:http/http.dart' as http;

import 'inference_engine.dart';

/// One text with its embedding vector, produced by [EmbeddingService].
class EmbeddedText {
  const EmbeddedText({required this.key, required this.text, required this.vector});

  /// Caller-defined identity (e.g. "messageId:chunkIndex").
  final String key;
  final String text;
  final List<double> vector;
}

/// A scored match from [rankBySimilarity].
class SimilarityHit {
  const SimilarityHit({required this.item, required this.score});

  final EmbeddedText item;

  /// Cosine similarity in [-1, 1]; higher is closer.
  final double score;
}

/// Cosine similarity of two vectors. Returns 0 for empty, mismatched, or
/// zero-magnitude inputs instead of throwing — ranking should degrade,
/// not crash, on a malformed server reply.
double cosineSimilarity(List<double> a, List<double> b) {
  if (a.isEmpty || a.length != b.length) return 0;
  var dot = 0.0;
  var normA = 0.0;
  var normB = 0.0;
  for (var i = 0; i < a.length; i++) {
    dot += a[i] * b[i];
    normA += a[i] * a[i];
    normB += b[i] * b[i];
  }
  if (normA == 0 || normB == 0) return 0;
  return dot / (math.sqrt(normA) * math.sqrt(normB));
}

/// Rank [items] against [queryVector], best first, keeping at most
/// [limit] hits with a score of at least [minScore].
List<SimilarityHit> rankBySimilarity(
  List<double> queryVector,
  List<EmbeddedText> items, {
  int limit = 30,
  double minScore = 0.15,
}) {
  final hits = <SimilarityHit>[
    for (final item in items)
      SimilarityHit(item: item, score: cosineSimilarity(queryVector, item.vector)),
  ]..sort((a, b) => b.score.compareTo(a.score));
  return hits.where((h) => h.score >= minScore).take(limit).toList();
}

/// F15: semantic search support — talks to the server's embedding models.
///
/// LM Studio serves embeddings through the OpenAI-compatible
/// `POST {baseUrl}/embeddings` and advertises embedding models in the
/// native `GET {origin}/api/v1/models` list with `type: "embedding"`.
/// Everything here is best-effort: when no embedding model is available
/// or the server refuses, callers fall back to keyword search.
class EmbeddingService {
  EmbeddingService({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;

  void dispose() => _client.close();

  Map<String, String> _headers(String? apiKey, {bool json = false}) {
    final headers = <String, String>{
      'Accept': 'application/json',
      if (json) 'Content-Type': 'application/json',
    };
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

  static String _origin(String baseUrl) {
    var u = _normalize(baseUrl);
    if (u.endsWith('/v1')) u = u.substring(0, u.length - '/v1'.length);
    return u;
  }

  /// Find a usable embedding model id on the server, or null when the
  /// server offers none. Prefers the native LM Studio model list
  /// (`type: "embedding"`); falls back to an id heuristic over the
  /// OpenAI-compatible list. Any failure returns null — semantic search
  /// is an enhancement, never a hard dependency.
  Future<String?> findEmbeddingModel({
    required String baseUrl,
    String? apiKey,
    Duration timeout = const Duration(seconds: 10),
  }) async {
    try {
      final uri = Uri.parse('${_origin(baseUrl)}/api/v1/models');
      final response =
          await _client.get(uri, headers: _headers(apiKey)).timeout(timeout);
      if (response.statusCode == 200) {
        final decoded = jsonDecode(response.body);
        final list = decoded is Map ? decoded['models'] ?? decoded['data'] : null;
        if (list is List) {
          for (final entry in list) {
            if (entry is Map && entry['type'] == 'embedding') {
              final key = entry['key'] ?? entry['id'];
              if (key is String && key.isNotEmpty) return key;
            }
          }
        }
      }
    } catch (_) {
      // Fall through to the heuristic pass.
    }
    try {
      final uri = Uri.parse('${_normalize(baseUrl)}/models');
      final response =
          await _client.get(uri, headers: _headers(apiKey)).timeout(timeout);
      if (response.statusCode == 200) {
        final decoded = jsonDecode(response.body);
        final list = decoded is Map ? decoded['data'] : null;
        if (list is List) {
          for (final entry in list) {
            if (entry is Map) {
              final id = entry['id'];
              if (id is String && id.toLowerCase().contains('embed')) {
                return id;
              }
            }
          }
        }
      }
    } catch (_) {
      // No embedding model reachable.
    }
    return null;
  }

  /// Embed [inputs] with [model] via `POST {baseUrl}/embeddings`.
  /// Returns one vector per input, in input order. Throws
  /// [InferenceException] with a readable message on any failure.
  Future<List<List<double>>> embed({
    required String baseUrl,
    String? apiKey,
    required String model,
    required List<String> inputs,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    if (inputs.isEmpty) return const [];
    final http.Response response;
    try {
      final uri = Uri.parse('${_normalize(baseUrl)}/embeddings');
      response = await _client
          .post(
            uri,
            headers: _headers(apiKey, json: true),
            body: jsonEncode({'model': model, 'input': inputs}),
          )
          .timeout(timeout);
    } catch (e) {
      throw InferenceException('Could not reach the embedding endpoint: $e');
    }
    if (response.statusCode != 200) {
      throw InferenceException(
        'The embedding request failed (HTTP ${response.statusCode}).',
      );
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(response.body);
    } on FormatException {
      throw const InferenceException('The server sent an unreadable embedding reply.');
    }
    final data = decoded is Map ? decoded['data'] : null;
    if (data is! List) {
      throw const InferenceException('The server sent an unreadable embedding reply.');
    }
    final byIndex = <int, List<double>>{};
    for (var i = 0; i < data.length; i++) {
      final entry = data[i];
      if (entry is! Map) continue;
      final rawIndex = entry['index'];
      final index = rawIndex is num ? rawIndex.toInt() : i;
      if (index < 0 || index >= inputs.length) continue;
      final vector = entry['embedding'];
      if (vector is List) {
        byIndex[index] = [
          for (final v in vector) v is num ? v.toDouble() : 0.0,
        ];
      }
    }
    if (byIndex.length != inputs.length) {
      throw const InferenceException(
        'The server returned fewer embeddings than requested.',
      );
    }
    return [for (var i = 0; i < inputs.length; i++) byIndex[i]!];
  }
}
