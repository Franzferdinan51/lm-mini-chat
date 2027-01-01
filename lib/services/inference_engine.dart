/// The inference abstraction the app talks to.
///
/// The single implementation is [RemoteEngine] (remote_engine.dart): the app
/// is a client for an OpenAI-compatible server — LM Studio (including via
/// LM Link) or LocalAI — running on the user's own machine/network.
/// On-device inference is out of scope for this project (see SETUP.md).
///
/// The UI layer only ever sees this interface, so a future backend could be
/// added without touching the screens.
library;

import 'attachment_service.dart';

/// Who said a message. Mirrors the OpenAI chat roles.
enum ChatRole { system, user, assistant }

extension ChatRoleWire on ChatRole {
  String get wireName => name; // 'system' | 'user' | 'assistant'

  static ChatRole fromWire(String value) => ChatRole.values.firstWhere(
        (r) => r.name == value,
        orElse: () => ChatRole.user,
      );
}

/// One message in a conversation.
class ChatMessage {
  const ChatMessage({
    required this.role,
    required this.content,
    this.attachments = const [],
  });

  final ChatRole role;
  final String content;

  /// Local image/video attachments for this message. [RemoteEngine] expands
  /// these into OpenAI-compatible multimodal content parts (base64 data
  /// URLs) when building the request body.
  final List<ChatAttachment> attachments;

  Map<String, dynamic> toJson() => {
        'role': role.wireName,
        'content': content,
      };

  factory ChatMessage.fromJson(Map<String, dynamic> json) => ChatMessage(
        role: ChatRoleWire.fromWire(json['role'] as String? ?? 'user'),
        content: json['content'] as String? ?? '',
      );

  ChatMessage copyWith({String? content, List<ChatAttachment>? attachments}) =>
      ChatMessage(
        role: role,
        content: content ?? this.content,
        attachments: attachments ?? this.attachments,
      );
}

/// Sampling parameters, shared by every engine.
class GenerationParams {
  const GenerationParams({
    this.temperature = 0.7,
    this.topK = 40,
    this.topP = 0.95,
    this.maxTokens = 2048,
  });

  final double temperature;
  final int topK;
  final double topP;
  final int maxTokens;

  GenerationParams copyWith({
    double? temperature,
    int? topK,
    double? topP,
    int? maxTokens,
  }) {
    return GenerationParams(
      temperature: temperature ?? this.temperature,
      topK: topK ?? this.topK,
      topP: topP ?? this.topP,
      maxTokens: maxTokens ?? this.maxTokens,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is GenerationParams &&
      other.temperature == temperature &&
      other.topK == topK &&
      other.topP == topP &&
      other.maxTokens == maxTokens;

  @override
  int get hashCode => Object.hash(temperature, topK, topP, maxTokens);

  Map<String, dynamic> toJson() => {
        'temperature': temperature,
        'topK': topK,
        'topP': topP,
        'maxTokens': maxTokens,
      };

  factory GenerationParams.fromJson(Map<String, dynamic> json) {
    return GenerationParams(
      temperature: _double(json['temperature'], 0.7),
      topK: _int(json['topK'], 40),
      topP: _double(json['topP'], 0.95),
      maxTokens: _int(json['maxTokens'], 2048),
    );
  }

  static double _double(Object? value, double fallback) =>
      value is num ? value.toDouble() : fallback;

  static int _int(Object? value, int fallback) =>
      value is num ? value.toInt() : fallback;
}

/// Minimal descriptor of a model hosted by the server. Mirrors one entry of
/// the server's `GET /v1/models` response; [id] is what gets sent as the
/// `model` field of every chat request.
class ModelInfo {
  const ModelInfo({required this.id, required this.name});

  /// Server-side model id, e.g. the identifier LM Studio shows for the model.
  final String id;

  /// Display name (defaults to [id] when the server gives nothing nicer).
  final String name;
}

/// One generation request: full history (including any system message the
/// caller wants applied) plus sampling parameters.
class ChatRequest {
  const ChatRequest(
      {required this.messages,
      this.params = const GenerationParams(),
      this.modelOverride});

  final List<ChatMessage> messages;
  final GenerationParams params;

  /// Optional per-request server model id (e.g. Mixture of Agents reference
  /// models or a subagent model). Sent as `model` without changing the
  /// engine's active model for later normal turns. Null uses currentModel.
  final String? modelOverride;
}

/// One piece of a streamed generation, as emitted by
/// [InferenceEngine.generate].
///
/// Reasoning models stream their chain-of-thought separately from the
/// actual reply: [ReasoningEvent] carries thinking fragments,
/// [ContentEvent] carries reply fragments. Concatenating every
/// [ContentEvent.text] gives the full reply; concatenating every
/// [ReasoningEvent.text] gives the full thinking. Keeping the two apart
/// lets the UI render thinking collapsed instead of mixing it into the
/// reply.
sealed class EngineEvent {
  const EngineEvent();
}

/// A fragment of the model's actual reply.
final class ContentEvent extends EngineEvent {
  const ContentEvent(this.text);

  final String text;
}

/// A fragment of the model's reasoning / chain-of-thought. Only reasoning
/// models produce these; other models emit [ContentEvent]s only.
final class ReasoningEvent extends EngineEvent {
  const ReasoningEvent(this.text);

  final String text;
}

/// Server-reported token usage for a generation (F1: real per-message
/// stats). Emitted at most once per generation, normally in the final
/// streamed chunk, when the server was asked for it
/// (`stream_options.include_usage`) and reports a `usage` object. Any
/// field may be null when the server reports only part of the counts;
/// servers that never send usage simply never emit this event, and the
/// UI falls back to its estimate.
final class UsageEvent extends EngineEvent {
  const UsageEvent({
    this.promptTokens,
    this.completionTokens,
    this.totalTokens,
  });

  final int? promptTokens;
  final int? completionTokens;
  final int? totalTokens;
}

/// Raised for any engine-level failure (network, server, native, parse).
/// UI code catches this and shows [message] verbatim.
class InferenceException implements Exception {
  const InferenceException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => 'InferenceException: $message';
}

/// A pluggable text-generation backend.
abstract class InferenceEngine {
  /// Human-readable engine name for UI display, e.g. 'LM Studio (remote)'.
  String get displayName;

  /// The model most recently passed to [loadModel], if any.
  ModelInfo? get currentModel;

  /// Select [model] for generation. For the remote engine this records the
  /// model id to send with each request; actually loading weights on the
  /// server is the server's business (see the optional load call in
  /// model_service.dart).
  Future<void> loadModel(ModelInfo model);

  /// Generate a reply for [request], yielding [EngineEvent]s as they
  /// arrive: [ContentEvent]s for the reply itself and [ReasoningEvent]s
  /// for any chain-of-thought the model streams ahead of (or alongside)
  /// it. Cancelling the subscription must stop generation where the
  /// backend supports it.
  Stream<EngineEvent> generate(ChatRequest request);

  /// Release the current model. The engine stays usable afterwards.
  Future<void> unload();
}
