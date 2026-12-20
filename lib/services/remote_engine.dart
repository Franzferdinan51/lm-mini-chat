import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'inference_engine.dart';

/// Reference [InferenceEngine] implementation against any OpenAI-compatible
/// chat endpoint: LM Studio, LM Link, LocalAI, llama.cpp server, etc.
///
/// Talks to `POST {baseUrl}/chat/completions` with `stream: true` and parses
/// the Server-Sent Events stream (`data: {...}` lines terminated by
/// `data: [DONE]`).
///
/// Privacy note: this engine only ever connects to the base URL the user
/// configured in Settings. There is no default cloud endpoint and no
/// telemetry of any kind.
class RemoteEngine implements InferenceEngine {
  RemoteEngine({
    required String baseUrl,
    String? apiKey,
    http.Client? client,
  })  : _baseUrl = _normalizeBaseUrl(baseUrl),
        _apiKey = apiKey,
        _client = client ?? http.Client(),
        _ownsClient = client == null;

  String _baseUrl;
  String? _apiKey;
  final http.Client _client;
  final bool _ownsClient;

  ModelInfo? _currentModel;

  /// Update connection settings without recreating the engine
  /// (used when the user edits Settings).
  void configure({required String baseUrl, String? apiKey}) {
    _baseUrl = _normalizeBaseUrl(baseUrl);
    _apiKey = apiKey;
  }

  static String _normalizeBaseUrl(String url) {
    var u = url.trim();
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    return u;
  }

  @override
  String get displayName => 'Remote (OpenAI-compatible)';

  @override
  ModelInfo? get currentModel => _currentModel;

  /// For a remote engine "loading" is bookkeeping: the server already hosts
  /// the model; we just remember which id to put in each request body.
  /// If [model] is null-id (never happens via the UI) we fall back to
  /// asking the server for its first model — deliberately NOT done here,
  /// because silently picking a server model hides misconfiguration.
  @override
  Future<void> loadModel(ModelInfo model) async {
    _currentModel = model;
  }

  @override
  Stream<String> generate(ChatRequest request) async* {
    final model = _currentModel;
    if (model == null) {
      throw const InferenceException(
        'No model selected. Pick a model in the Models tab first.',
      );
    }

    final uri = Uri.parse('$_baseUrl/chat/completions');
    final httpRequest = http.Request('POST', uri)
      ..headers['Content-Type'] = 'application/json'
      ..headers['Accept'] = 'text/event-stream';
    final key = _apiKey;
    if (key != null && key.isNotEmpty) {
      httpRequest.headers['Authorization'] = 'Bearer $key';
    }
    httpRequest.body = jsonEncode({
      'model': model.id,
      'messages': request.messages.map((m) => m.toJson()).toList(),
      'stream': true,
      'temperature': request.params.temperature,
      'top_p': request.params.topP,
      // top_k is not part of the OpenAI spec but is accepted by LM Studio,
      // LocalAI and llama.cpp server; strict servers ignore unknown fields.
      'top_k': request.params.topK,
      'max_tokens': request.params.maxTokens,
    });

    final http.StreamedResponse response;
    try {
      response = await _client.send(httpRequest);
    } catch (e) {
      throw InferenceException(
        'Could not reach the server at $_baseUrl. '
        'Check the endpoint in Settings and that the server is running.',
        cause: e,
      );
    }

    if (response.statusCode != 200) {
      final body = await response.stream.bytesToString();
      throw InferenceException(
        'Server returned HTTP ${response.statusCode}: ${_summarize(body)}',
      );
    }

    // SSE framing: events are separated by blank lines; each event's payload
    // sits on one or more `data:` lines. We buffer partial lines across
    // chunks by decoding the byte stream as UTF-8 text lines.
    final lines = response.stream
        .transform(utf8.decoder)
        .transform(const LineSplitter());

    await for (final line in lines) {
      final token = _parseSseLine(line);
      if (token == _doneSentinel) break;
      if (token != null && token.isNotEmpty) yield token;
    }
  }

  static const Object _doneSentinel = Object();

  /// Returns a token string, [_doneSentinel] for `data: [DONE]`, or null
  /// for keep-alive comments / non-content lines.
  Object? _parseSseLine(String line) {
    final trimmed = line.trim();
    if (trimmed.isEmpty || !trimmed.startsWith('data:')) return null;
    final payload = trimmed.substring('data:'.length).trim();
    if (payload == '[DONE]') return _doneSentinel;

    final Object? decoded;
    try {
      decoded = jsonDecode(payload);
    } on FormatException {
      // A malformed chunk should not kill the whole reply; skip it.
      return null;
    }
    if (decoded is! Map<String, dynamic>) return null;

    // Surface server-side stream errors (some servers send them in-band).
    final error = decoded['error'];
    if (error != null) {
      final message = error is Map<String, dynamic>
          ? (error['message'] as String? ?? 'Unknown server error')
          : error.toString();
      throw InferenceException('Server error during streaming: $message');
    }

    final choices = decoded['choices'];
    if (choices is! List || choices.isEmpty) return null;
    final first = choices.first;
    if (first is! Map<String, dynamic>) return null;

    // Chat completions stream `delta.content`; some servers also stream a
    // plain `text` field (completions-style). Accept either.
    final delta = first['delta'];
    if (delta is Map<String, dynamic>) {
      final content = delta['content'];
      if (content is String) return content;
    }
    final text = first['text'];
    if (text is String) return text;
    return null;
  }

  String _summarize(String body) {
    final oneLine = body.replaceAll(RegExp(r'\s+'), ' ').trim();
    return oneLine.length <= 300 ? oneLine : '${oneLine.substring(0, 300)}…';
  }

  @override
  Future<void> unload() async {
    _currentModel = null;
  }

  /// Release the underlying HTTP client if this engine created it.
  void dispose() {
    if (_ownsClient) _client.close();
  }
}
