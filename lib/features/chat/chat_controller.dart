import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../services/inference_engine.dart';
import '../../state/providers.dart';

/// A message as the UI renders it (mirrors the DB row, plus streaming state).
class UiMessage {
  const UiMessage({
    required this.role,
    required this.content,
    this.isStreaming = false,
  });

  final ChatRole role;
  final String content;
  final bool isStreaming;

  UiMessage copyWith({String? content, bool? isStreaming}) => UiMessage(
        role: role,
        content: content ?? this.content,
        isStreaming: isStreaming ?? this.isStreaming,
      );
}

class ChatState {
  const ChatState({
    this.conversationId,
    this.messages = const [],
    this.systemPrompt = '',
    this.isGenerating = false,
    this.error,
  });

  final int? conversationId;
  final List<UiMessage> messages;
  final String systemPrompt;
  final bool isGenerating;
  final String? error;

  ChatState copyWith({
    int? conversationId,
    bool clearConversationId = false,
    List<UiMessage>? messages,
    String? systemPrompt,
    bool? isGenerating,
    String? error,
    bool clearError = false,
  }) {
    return ChatState(
      conversationId:
          clearConversationId ? null : (conversationId ?? this.conversationId),
      messages: messages ?? this.messages,
      systemPrompt: systemPrompt ?? this.systemPrompt,
      isGenerating: isGenerating ?? this.isGenerating,
      error: clearError ? null : (error ?? this.error),
    );
  }
}

/// Drives one open conversation: sends history to the engine, streams the
/// reply into state token by token, and persists every finished message to
/// the drift DB.
class ChatController extends StateNotifier<ChatState> {
  ChatController(this._ref) : super(const ChatState());

  final Ref _ref;
  StreamSubscription<String>? _subscription;

  void setSystemPrompt(String value) {
    state = state.copyWith(systemPrompt: value);
  }

  void clearError() {
    state = state.copyWith(clearError: true);
  }

  /// Start a fresh conversation (nothing is written to the DB until the
  /// first message is sent).
  void newConversation() {
    stop();
    state = const ChatState();
  }

  /// Open an existing conversation from the DB.
  Future<void> loadConversation(int id) async {
    stop();
    final rows = await _ref.read(chatDbProvider).getMessages(id);
    state = ChatState(
      conversationId: id,
      messages: rows
          .map((r) => UiMessage(
                role: ChatRoleWire.fromWire(r.role),
                content: r.content,
              ))
          .toList(),
    );
  }

  Future<void> send(String rawText) async {
    final text = rawText.trim();
    if (text.isEmpty || state.isGenerating) return;

    final models = _ref.read(serverModelsProvider);
    final active = models.activeModel;
    if (active == null) {
      state = state.copyWith(
        error: 'No server model selected. Open the Models tab, make sure '
            'your server is reachable, and pick a model.',
      );
      return;
    }

    final db = _ref.read(chatDbProvider);
    state = state.copyWith(clearError: true);

    // Create the conversation lazily on first send.
    var conversationId = state.conversationId;
    if (conversationId == null) {
      conversationId = await db.insertConversation(
        title: text.length <= 60 ? text : '${text.substring(0, 60)}…',
        systemPrompt: state.systemPrompt.isEmpty ? null : state.systemPrompt,
        modelId: active.id,
      );
      state = state.copyWith(conversationId: conversationId);
    }

    final userMessage = UiMessage(role: ChatRole.user, content: text);
    state = state.copyWith(messages: [...state.messages, userMessage]);
    await db.insertMessage(
      conversationId: conversationId,
      role: ChatRole.user.wireName,
      content: text,
    );

    // Build the request: system prompt (if set) + full history.
    final history = <ChatMessage>[
      if (state.systemPrompt.trim().isNotEmpty)
        ChatMessage(role: ChatRole.system, content: state.systemPrompt.trim()),
      ...state.messages.map(
        (m) => ChatMessage(role: m.role, content: m.content),
      ),
    ];

    final engine = _ref.read(engineProvider);
    await engine.loadModel(active.toModelInfo());

    // Placeholder assistant bubble that tokens stream into.
    state = state.copyWith(
      isGenerating: true,
      messages: [
        ...state.messages,
        const UiMessage(role: ChatRole.assistant, content: '', isStreaming: true),
      ],
    );

    final settings = _ref.read(settingsProvider);
    final request = ChatRequest(messages: history, params: settings.params);
    final buffer = StringBuffer();

    void finish({String? error}) {
      final messages = [...state.messages];
      if (messages.isNotEmpty && messages.last.isStreaming) {
        messages[messages.length - 1] = messages.last.copyWith(
          content: buffer.toString(),
          isStreaming: false,
        );
      }
      state = state.copyWith(
        messages: messages,
        isGenerating: false,
        error: error,
      );
      _subscription = null;
    }

    _subscription = engine.generate(request).listen(
      (token) {
        buffer.write(token);
        final messages = [...state.messages];
        if (messages.isNotEmpty && messages.last.isStreaming) {
          messages[messages.length - 1] =
              messages.last.copyWith(content: buffer.toString());
          state = state.copyWith(messages: messages);
        }
      },
      onError: (Object e) {
        finish(
          error: e is InferenceException ? e.message : 'Generation failed: $e',
        );
        _persistAssistant(conversationId!, buffer.toString());
      },
      onDone: () {
        finish();
        _persistAssistant(conversationId!, buffer.toString());
      },
      cancelOnError: true,
    );
  }

  Future<void> _persistAssistant(int conversationId, String content) async {
    if (content.isEmpty) return;
    final db = _ref.read(chatDbProvider);
    await db.insertMessage(
      conversationId: conversationId,
      role: ChatRole.assistant.wireName,
      content: content,
    );
    await db.touchConversation(conversationId);
  }

  /// Stop the in-flight generation. For the remote engine, cancelling the
  /// stream subscription closes the HTTP request, which is what tells the
  /// server to stop. Partial output is kept and persisted.
  void stop() {
    _subscription?.cancel();
    _subscription = null;
    if (state.isGenerating) {
      final messages = [...state.messages];
      if (messages.isNotEmpty && messages.last.isStreaming) {
        final partial = messages.last.content;
        messages[messages.length - 1] =
            messages.last.copyWith(isStreaming: false);
        state = state.copyWith(messages: messages, isGenerating: false);
        final id = state.conversationId;
        if (id != null) _persistAssistant(id, partial);
      } else {
        state = state.copyWith(isGenerating: false);
      }
    }
  }

  @override
  void dispose() {
    _subscription?.cancel();
    super.dispose();
  }
}

final chatControllerProvider =
    StateNotifierProvider<ChatController, ChatState>(
  (ref) => ChatController(ref),
);
