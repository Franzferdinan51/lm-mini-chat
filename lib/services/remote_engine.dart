import 'video_thumbnailer.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'attachment_service.dart';
import 'inference_engine.dart';

/// Reference [InferenceEngine] implementation against any OpenAI-compatible
/// chat endpoint: LM Studio, LM Link, LocalAI, llama.cpp server, etc.
///
/// Talks to `POST {baseUrl}/chat/completions` with `stream: true` and parses
/// the Server-Sent Events stream (`data: {...}` events separated by blank
/// lines, terminated by `data: [DONE]`). Both `delta.content` and
/// `delta.reasoning_content` are surfaced, as [ContentEvent] and
/// [ReasoningEvent] respectively, so reasoning models show their thinking
/// instead of appearing silent until the reply starts.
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

  /// Per-generation clients created from scratch (only when this engine owns
  /// its client). Tracked so a cancellation — or [dispose] — can close the
  /// client mid-flight, which aborts the underlying HTTP request.
  final Set<http.Client> _activeClients = <http.Client>{};

  ModelInfo? _currentModel;

  /// How long to wait for the server to accept the connection and send
  /// response headers before giving up.
  static const Duration _connectTimeout = Duration(seconds: 120);

  /// How long a quiet stream may stay open between chunks before the app
  /// gives up. Without this a half-open socket leaves the UI spinning on
  /// "generating" forever.
  static const Duration _streamIdleTimeout = Duration(seconds: 120);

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
  Stream<EngineEvent> generate(ChatRequest request) {
    // A StreamController (rather than async*) so cancellation can actually
    // interrupt the in-flight HTTP request: onCancel closes the
    // per-generation client, which aborts the socket.
    late final StreamController<EngineEvent> controller;
    http.Client? generationClient;
    var cancelled = false;

    Future<void> run() async {
      final model = _currentModel;
      try {
        final overrideId = request.modelOverride?.trim() ?? '';
        if (model == null && overrideId.isEmpty) {
          throw const InferenceException(
            'No model selected. Pick a model in the Models tab first.',
          );
        }

        // When the engine owns its client, give each generation a fresh one
        // so cancelling closes only this request. An injected client (tests)
        // is shared and is never closed by us.
        final client = _ownsClient ? http.Client() : _client;
        if (_ownsClient) {
          generationClient = client;
          _activeClients.add(client);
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
          'model': overrideId.isNotEmpty ? overrideId : model!.id,
          'messages': await _messagesPayload(request.messages),
          'stream': true,
          'temperature': request.params.temperature,
          'top_p': request.params.topP,
          // top_k is not part of the OpenAI spec but is accepted by LM Studio,
          // LocalAI and llama.cpp server; strict servers ignore unknown fields.
          'top_k': request.params.topK,
          'max_tokens': request.params.maxTokens,
          // Ask the server to report real token usage in a final chunk
          // (F1). OpenAI-compatible servers that do not support it ignore
          // the field; those that do send a `usage` object, surfaced as a
          // UsageEvent.
          'stream_options': {'include_usage': true},
        });

        final http.StreamedResponse response;
        try {
          // send() completes when response headers arrive, so this timeout
          // covers connect + first byte.
          response = await client.send(httpRequest).timeout(_connectTimeout);
        } on TimeoutException {
          throw InferenceException(
            'Timed out waiting for the server at $_baseUrl to respond. '
            'Check the endpoint in Settings and that the server is running.',
          );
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

        // SSE framing: an event is one or more `data:` lines terminated by
        // a blank line. Payloads can be split across several `data:` lines,
        // so accumulate them and only parse at the event boundary.
        final lines = response.stream
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .timeout(
          _streamIdleTimeout,
          onTimeout: (sink) {
            sink.addError(const InferenceException(
              'The server stopped responding mid-reply. The partial '
              'reply above may be incomplete.',
            ));
            sink.close();
          },
        );

        var sawCompletion = false;
        final eventData = StringBuffer();

        void handleEvent() {
          if (eventData.isEmpty) return;
          final payload = eventData.toString();
          eventData.clear();
          final event = _parseSsePayload(payload);
          if (event.done || event.finished) sawCompletion = true;
          final usage = event.usage;
          if (usage != null) {
            controller.add(usage);
          }
          final reasoning = event.reasoning;
          if (reasoning is String && reasoning.isNotEmpty) {
            controller.add(ReasoningEvent(reasoning));
          }
          final token = event.token;
          if (token is String && token.isNotEmpty) {
            controller.add(ContentEvent(token));
          }
        }

        await for (final line in lines) {
          if (cancelled) break;
          if (line.isEmpty) {
            handleEvent();
          } else if (line.startsWith('data:')) {
            if (eventData.isNotEmpty) eventData.write('\n');
            // SSE removes at most one optional space after the colon; any
            // further spaces are payload (and significant inside JSON).
            var data = line.substring('data:'.length);
            if (data.startsWith(' ')) data = data.substring(1);
            eventData.write(data);
          }
          // Other SSE fields (event:, id:, retry:) and keep-alive
          // comments (lines starting with ':') carry no content; ignore.
        }
        // Flush a trailing event that had no terminating blank line.
        if (!cancelled) handleEvent();

        if (!sawCompletion && !cancelled) {
          throw const InferenceException(
            'The server closed the stream before the reply finished. '
            'The partial reply above may be incomplete.',
          );
        }
        if (!controller.isClosed) await controller.close();
      } catch (e) {
        if (!cancelled && !controller.isClosed) {
          controller.addError(
            e is InferenceException
                ? e
                : InferenceException('Generation failed: $e', cause: e),
          );
          await controller.close();
        }
      } finally {
        final client = generationClient;
        if (client != null) {
          _activeClients.remove(client);
          client.close();
        }
      }
    }

    controller = StreamController<EngineEvent>(
      onListen: () {
        unawaited(run());
      },
      onCancel: () {
        cancelled = true;
        // Closing the per-generation client aborts the pending HTTP
        // request/response instead of letting it run to completion.
        final client = generationClient;
        if (client != null) {
          _activeClients.remove(client);
          client.close();
        }
      },
    );
    return controller.stream;
  }

  /// Build the OpenAI `messages` array. Plain text messages keep the simple
  /// string content shape; messages with image/video attachments use
  /// multimodal content parts with base64 data URLs.
  Future<List<Map<String, dynamic>>> _messagesPayload(
    List<ChatMessage> messages,
  ) async {
    final payload = <Map<String, dynamic>>[];
    for (final message in messages) {
      if (message.attachments.isEmpty) {
        payload.add(message.toJson());
        continue;
      }
      final parts = <Map<String, dynamic>>[];
      if (message.content.trim().isNotEmpty) {
        parts.add({'type': 'text', 'text': message.content});
      }
      for (final attachment in message.attachments) {
        if (attachment.kind == AttachmentKind.video) {
          // LM Studio and most OpenAI-compatible servers only accept 'text'
          // and 'image_url' content parts; a 'video_url' part is rejected
          // with HTTP 400. Send frames sampled across the video as multiple
          // image_url parts (chronological order) so vision models can
          // actually "watch" it.
          final label = attachment.name.isEmpty ? 'video' : attachment.name;
          final candidateFrames = <String>[
            ...attachment.framePaths,
            if (attachment.thumbnailPath != null &&
                attachment.thumbnailPath!.isNotEmpty &&
                !attachment.framePaths.contains(attachment.thumbnailPath))
              attachment.thumbnailPath!,
          ];
          final frameBytes = <List<int>>[];
          for (final path in candidateFrames) {
            final frame = File(path);
            try {
              if (!await frame.exists()) continue;
              frameBytes.add(await frame.readAsBytes());
            } on FileSystemException {
              continue;
            }
          }
          if (frameBytes.isEmpty) {
            // Saved video messages may have no stored frames, or their frame
            // files may have been cleaned up / moved (e.g. an iOS container
            // path change). Extract them on demand from the video when the
            // source still exists so the model can still see the video.
            try {
              if (await File(attachment.path).exists()) {
                frameBytes.addAll(
                  await deviceVideoFrames(attachment.path, maxFrames: 8),
                );
              }
            } catch (_) {
              // Fall back to the text-only video note below.
            }
          }
          final count = frameBytes.length;
          parts.add({
            'type': 'text',
            'text': count == 0
                ? '[Video attached: $label — video preview frames are '
                    'unavailable on this device; no frames could be sent.]'
                : '[Video attached: $label — $count frames sampled in '
                    'chronological order from the video; treat them as frames '
                    'of one video, not separate images.]',
          });
          for (final bytes in frameBytes) {
            parts.add({
              'type': 'image_url',
              'image_url': {
                'url': 'data:image/jpeg;base64,${base64Encode(bytes)}',
              },
            });
          }
          continue;
        }

        final label = attachment.name.isEmpty ? 'image' : attachment.name;
        final file = File(attachment.path);
        final List<int> bytes;
        try {
          if (!await file.exists()) {
            // A missing local file must not brick every later turn in this
            // conversation: tell the model an image was attached but the
            // file is gone instead of silently pretending there was none.
            parts.add({
              'type': 'text',
              'text': '[Image attached: $label — the local file is missing on '
                  'this device and could not be sent.]',
            });
            continue;
          }
          bytes = await file.readAsBytes();
        } on FileSystemException {
          // File vanished between the existence check and the read (e.g. an
          // iOS container path change or cleanup) — degrade gracefully.
          parts.add({
            'type': 'text',
            'text': '[Image attached: $label — the local file could not be '
                'read and could not be sent.]',
          });
          continue;
        }
        final dataUrl =
            'data:${attachment.mimeType};base64,${base64Encode(bytes)}';
        parts.add({
          'type': 'image_url',
          'image_url': {'url': dataUrl},
        });
      }
      if (parts.isEmpty) {
        // Nothing text- or media-wise survived (e.g. attachment-only message
        // whose files are gone). Skip it rather than sending an empty part
        // that some OpenAI-compatible servers reject.
        continue;
      }
      payload.add({
        'role': message.role.wireName,
        'content': parts,
      });
    }
    return payload;
  }

  /// Parsed result of one SSE event payload: the reply fragment ([token]),
  /// the reasoning fragment ([reasoning]), the completion markers, and
  /// the server-reported token usage ([usage], F1) when present.
  ({
    String? token,
    String? reasoning,
    bool done,
    bool finished,
    UsageEvent? usage
  }) _parseSsePayload(String payload) {
    final trimmed = payload.trim();
    if (trimmed == '[DONE]') {
      return (
        token: null,
        reasoning: null,
        done: true,
        finished: false,
        usage: null
      );
    }
    if (trimmed.isEmpty) {
      return (
        token: null,
        reasoning: null,
        done: false,
        finished: false,
        usage: null
      );
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(trimmed);
    } on FormatException {
      // A malformed chunk should not kill the whole reply; skip it.
      return (
        token: null,
        reasoning: null,
        done: false,
        finished: false,
        usage: null
      );
    }
    if (decoded is! Map<String, dynamic>) {
      return (
        token: null,
        reasoning: null,
        done: false,
        finished: false,
        usage: null
      );
    }

    // Surface server-side stream errors (some servers send them in-band).
    final error = decoded['error'];
    if (error != null) {
      final message = error is Map<String, dynamic>
          ? (error['message'] as String? ?? 'Unknown server error')
          : error.toString();
      throw InferenceException('Server error during streaming: $message');
    }

    // Real token usage (F1), requested via stream_options.include_usage.
    // It normally arrives in its own final chunk whose choices list is
    // empty, so read it BEFORE the choices check below.
    UsageEvent? usage;
    final usageJson = decoded['usage'];
    if (usageJson is Map<String, dynamic>) {
      int? asInt(Object? v) => v is num ? v.toInt() : null;
      usage = UsageEvent(
        promptTokens: asInt(usageJson['prompt_tokens']),
        completionTokens: asInt(usageJson['completion_tokens']),
        totalTokens: asInt(usageJson['total_tokens']),
      );
    }

    final choices = decoded['choices'];
    if (choices is! List || choices.isEmpty) {
      return (
        token: null,
        reasoning: null,
        done: false,
        finished: false,
        usage: usage
      );
    }
    final first = choices.first;
    if (first is! Map<String, dynamic>) {
      return (
        token: null,
        reasoning: null,
        done: false,
        finished: false,
        usage: usage
      );
    }

    // A non-null finish_reason marks the final chunk even when the server
    // omits the [DONE] sentinel afterwards.
    final finished = first['finish_reason'] != null;

    // Chat completions stream `delta.content`; reasoning models also
    // stream `delta.reasoning_content` (LM Studio / llama.cpp style).
    // A single chunk can carry either or both, so read both before
    // returning. Some servers instead stream a plain `text` field
    // (completions-style) — accept that as content.
    final delta = first['delta'];
    if (delta is Map<String, dynamic>) {
      final content = delta['content'];
      // LM Studio / llama.cpp stream `reasoning_content`; several other
      // OpenAI-compatible servers use `reasoning` or `reasoning_text`.
      final reasoning = delta['reasoning_content'] ??
          delta['reasoning'] ??
          delta['reasoning_text'];
      if (content is String || reasoning is String) {
        return (
          token: content is String ? content : null,
          reasoning: reasoning is String ? reasoning : null,
          done: false,
          finished: finished,
          usage: usage,
        );
      }
    }
    final text = first['text'];
    if (text is String) {
      return (
        token: text,
        reasoning: null,
        done: false,
        finished: finished,
        usage: usage
      );
    }
    return (
      token: null,
      reasoning: null,
      done: false,
      finished: finished,
      usage: usage
    );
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
    for (final client in _activeClients) {
      client.close();
    }
    _activeClients.clear();
    if (_ownsClient) _client.close();
  }
}
