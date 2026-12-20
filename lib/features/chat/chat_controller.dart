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

  /// Monotonic operation id. Every send / conversation switch / stop bumps
  /// it; async completions captured under an older id are stale and must
  /// not touch current state.
  int _opId = 0;

  void setSystemPrompt(String value) {
    state = state.copyWith(systemPrompt: value);
    // Persist edits against the open conversation so reopening it later
    // restores the prompt (it is stored per conversation in the DB).
    final id = state.conversationId;
    if (id != null) {
      unawaited(_persistSystemPrompt(id, value));
    }
  }

  Future<void> _persistSystemPrompt(int id, String value) async {
    try {
      await _ref
          .read(chatDbProvider)
          .setConversationSystemPrompt(id, value.isEmpty ? null : value);
    } catch (e) {
      if (mounted && state.conversationId == id) {
        state = state.copyWith(error: 'Could not save the system prompt: $e');
      }
    }
  }

  void clearError() {
    state = state.copyWith(clearError: true);
  }

  /// Cancel any in-flight generation and invalidate its pending
  /// completions, without finalizing the streaming bubble.
  void _abandonInFlight() {
    _opId++;
    _subscription?.cancel();
    _subscription = null;
  }

  /// Start a fresh conversation (nothing is written to the DB until the
  /// first message is sent).
  void newConversation() {
    _abandonInFlight();
    state = const ChatState();
  }

  /// Open an existing conversation from the DB.
  Future<void> loadConversation(int id) async {
    _abandonInFlight();
    final op = _opId;
    final db = _ref.read(chatDbProvider);
    final rows = await db.getMessages(id);
    final conversation = await db.getConversation(id);
    if (!mounted || op != _opId) return; // superseded while loading
    state = ChatState(
      conversationId: id,
      messages: rows
          .map((r) => UiMessage(
                role: ChatRoleWire.fromWire(r.role),
                content: r.content,
              ))
          .toList(),
      systemPrompt: conversation?.systemPrompt ?? '',
    );
  }

  /// Delete a conversation (and, via ON DELETE CASCADE, its messages).
  /// If it is the one currently open, the active conversation is reset so
  /// no stale id is left behind.
  Future<void> deleteConversation(int id) async {
    if (state.conversationId == id) {
      _abandonInFlight();
      state = const ChatState();
    }
    await _ref.read(chatDbProvider).deleteConversation(id);
  }

  /// Send [rawText]. Returns true when the message was accepted (persisted
  /// and generation started), false when it was rejected up front (empty,
  /// already generating, no model) so callers can keep the user's draft.
  Future<bool> send(String rawText) async {
    final text = rawText.trim();
    if (text.isEmpty || state.isGenerating) return false;

    final models = _ref.read(serverModelsProvider);
    final active = models.activeModel;
    if (active == null) {
      state = state.copyWith(
        error: 'No server model selected. Open the Models tab, make sure '
            'your server is reachable, and pick a model.',
      );
      return false;
    }

    // Claim the generation slot synchronously, before the first await, so
    // a second send in the same frame cannot start an overlapping request.
    final op = ++_opId;
    state = state.copyWith(isGenerating: true, clearError: true);

    final db = _ref.read(chatDbProvider);

    // Persist the conversation + user message before generating. DB
    // failures are caught here and surfaced, never thrown at the UI.
    var conversationId = state.conversationId;
    try {
      if (conversationId == null) {
        conversationId = await db.insertConversation(
          title: text.length <= 60 ? text : '${text.substring(0, 60)}…',
          systemPrompt: state.systemPrompt.isEmpty ? null : state.systemPrompt,
          modelId: active.id,
        );
      }
      await db.insertMessage(
        conversationId: conversationId,
        role: ChatRole.user.wireName,
        content: text,
      );
      // Keep the conversation's updatedAt/modelId fresh from the moment
      // the user message lands, not only when a reply completes.
      await db.touchConversation(conversationId, modelId: active.id);
    } catch (e) {
      if (mounted && op == _opId) {
        state = state.copyWith(
          isGenerating: false,
          error: 'Could not save the message: $e',
        );
      }
      return false;
    }
    final cid = conversationId;

    if (!mounted || op != _opId) return true; // switched away mid-save

    final userMessage = UiMessage(role: ChatRole.user, content: text);
    state = state.copyWith(
      conversationId: cid,
      messages: [...state.messages, userMessage],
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
    if (!mounted || op != _opId) return true;

    // Placeholder assistant bubble that tokens stream into.
    state = state.copyWith(
      messages: [
        ...state.messages,
        const UiMessage(role: ChatRole.assistant, content: '', isStreaming: true),
      ],
    );

    final settings = _ref.read(settingsProvider);
    final request = ChatRequest(messages: history, params: settings.params);
    final buffer = StringBuffer();

    _subscription = engine.generate(request).listen(
      (token) {
        if (op != _opId) return;
        buffer.write(token);
        final messages = [...state.messages];
        if (messages.isNotEmpty && messages.last.isStreaming) {
          messages[messages.length - 1] =
              messages.last.copyWith(content: buffer.toString());
          state = state.copyWith(messages: messages);
        }
      },
      onError: (Object e) {
        unawaited(_finishGeneration(
          op,
          cid,
          buffer.toString(),
          error: e is InferenceException ? e.message : 'Generation failed: $e',
        ));
      },
      onDone: () {
        unawaited(_finishGeneration(op, cid, buffer.toString()));
      },
      cancelOnError: true,
    );
    return true;
  }

  /// Finalize a generation: persist the assistant reply first (awaited, so
  /// failures are known), then reconcile state — unless this operation was
  /// superseded by a switch/stop/new send in the meantime.
  Future<void> _finishGeneration(
    int op,
    int conversationId,
    String content, {
    String? error,
  }) async {
    var persistError = error;
    if (content.isNotEmpty) {
      final ok = await _persistAssistant(conversationId, content);
      if (!ok && persistError == null) {
        persistError = 'The reply could not be saved to chat history.';
      }
    }
    if (!mounted || op != _opId) return;
    _subscription = null;

    final messages = [...state.messages];
    if (messages.isNotEmpty && messages.last.isStreaming) {
      if (content.isEmpty && error != null) {
        // A failed generation with zero tokens must not leave an empty
        // assistant bubble behind in the visible history.
        messages.removeLast();
      } else {
        messages[messages.length - 1] = messages.last.copyWith(
          content: content,
          isStreaming: false,
        );
      }
    }
    state = state.copyWith(
      messages: messages,
      isGenerating: false,
      error: persistError,
    );
  }

  /// Persist an assistant reply. Returns false (instead of throwing) when
  /// the write fails so callers can reconcile.
  Future<bool> _persistAssistant(int conversationId, String content) async {
    if (content.isEmpty) return true;
    try {
      final db = _ref.read(chatDbProvider);
      await db.insertMessage(
        conversationId: conversationId,
        role: ChatRole.assistant.wireName,
        content: content,
      );
      await db.touchConversation(conversationId);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Stop the in-flight generation. For the remote engine, cancelling the
  /// stream subscription closes the HTTP request, which is what tells the
  /// server to stop. Partial output is kept and persisted.
  void stop() {
    // Invalidate the pending completion handlers first: cancelling the
    // subscription must not let a late onDone/onError finalize twice.
    _opId++;
    _subscription?.cancel();
    _subscription = null;
    if (!state.isGenerating) return;

    final messages = [...state.messages];
    String? partial;
    if (messages.isNotEmpty && messages.last.isStreaming) {
      partial = messages.last.content;
      if (partial.isEmpty) {
        // Zero-token stop: drop the empty placeholder entirely.
        messages.removeLast();
        partial = null;
      } else {
        messages[messages.length - 1] =
            messages.last.copyWith(isStreaming: false);
      }
    }
    state = state.copyWith(messages: messages, isGenerating: false);
    final id = state.conversationId;
    if (id != null && partial != null) {
      unawaited(_persistPartial(id, partial));
    }
  }

  Future<void> _persistPartial(int conversationId, String content) async {
    final ok = await _persistAssistant(conversationId, content);
    if (!ok && mounted && state.conversationId == conversationId) {
      state = state.copyWith(
        error: 'The partial reply could not be saved to chat history.',
      );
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
