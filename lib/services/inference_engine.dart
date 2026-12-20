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
  const ChatMessage({required this.role, required this.content});

  final ChatRole role;
  final String content;

  Map<String, dynamic> toJson() => {
        'role': role.wireName,
        'content': content,
      };

  factory ChatMessage.fromJson(Map<String, dynamic> json) => ChatMessage(
        role: ChatRoleWire.fromWire(json['role'] as String? ?? 'user'),
        content: json['content'] as String? ?? '',
      );

  ChatMessage copyWith({String? content}) =>
      ChatMessage(role: role, content: content ?? this.content);
}

/// Sampling parameters, shared by every engine.
class GenerationParams {
  const GenerationParams({
    this.temperature = 0.7,
    this.topK = 40,
    this.topP = 0.95,
    this.maxTokens = 1024,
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

  Map<String, dynamic> toJson() => {
        'temperature': temperature,
        'topK': topK,
        'topP': topP,
        'maxTokens': maxTokens,
      };

  factory GenerationParams.fromJson(Map<String, dynamic> json) {
    return GenerationParams(
      temperature: (json['temperature'] as num?)?.toDouble() ?? 0.7,
      topK: (json['topK'] as num?)?.toInt() ?? 40,
      topP: (json['topP'] as num?)?.toDouble() ?? 0.95,
      maxTokens: (json['maxTokens'] as num?)?.toInt() ?? 1024,
    );
  }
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
  const ChatRequest({required this.messages, this.params = const GenerationParams()});

  final List<ChatMessage> messages;
  final GenerationParams params;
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

  /// Generate a reply for [request], yielding decoded token fragments as
  /// they arrive. Concatenating every fragment gives the full reply.
  /// Cancelling the subscription must stop generation where the backend
  /// supports it.
  Stream<String> generate(ChatRequest request);

  /// Release the current model. The engine stays usable afterwards.
  Future<void> unload();
}
