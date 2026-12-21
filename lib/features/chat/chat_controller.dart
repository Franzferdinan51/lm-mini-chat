import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../services/attachment_service.dart';
import '../../services/background_task.dart';
import '../../services/builtin_tools.dart';
import '../../services/inference_engine.dart';
import '../../services/mcp_client.dart';
import '../../services/mcp_tools.dart';
import '../../services/model_service.dart';
import '../../services/pending_generation_store.dart';
import '../../services/system_profiles.dart';
import '../../services/web_search_service.dart';
import '../../state/mcp_provider.dart';
import '../../state/providers.dart';
import '../../utils/ai_tools.dart';
import '../../widgets/rich_message.dart';

/// A message as the UI renders it (mirrors the DB row, plus streaming state).
class UiMessage {
  const UiMessage({
    required this.role,
    required this.content,
    this.reasoning = '',
    this.isStreaming = false,
    this.attachments = const [],
    this.toolCalls = const [],
    this.id,
  });

  /// Database row id for persisted messages (null for the streaming
  /// placeholder and optimistic local messages).
  final int? id;
  final ChatRole role;
  final String content;

  /// Local image/video attachments (user messages only).
  final List<ChatAttachment> attachments;

  /// MCP tool calls made while producing this assistant reply.
  final List<McpToolTrace> toolCalls;

  /// Chain-of-thought streamed alongside the reply. Only reasoning models
  /// produce it; empty for everything else. Rendered separately (collapsed)
  /// and never sent back to the server as part of the history.
  final String reasoning;
  final bool isStreaming;

  UiMessage copyWith({
    int? id,
    String? content,
    String? reasoning,
    bool? isStreaming,
    List<ChatAttachment>? attachments,
    List<McpToolTrace>? toolCalls,
  }) =>
      UiMessage(
        id: id ?? this.id,
        role: role,
        content: content ?? this.content,
        reasoning: reasoning ?? this.reasoning,
        isStreaming: isStreaming ?? this.isStreaming,
        attachments: attachments ?? this.attachments,
        toolCalls: toolCalls ?? this.toolCalls,
      );
}

class ChatState {
  const ChatState({
    this.conversationId,
    this.messages = const [],
    this.systemPrompt = duckBotSystemPrompt,
    this.isGenerating = false,
    this.isSearching = false,
    this.error,
    this.incognito = false,
  });

  final int? conversationId;
  final List<UiMessage> messages;
  final String systemPrompt;
  final bool isGenerating;

  /// True while the configured web-search provider is being queried before
  /// the model starts replying.
  final bool isSearching;
  final String? error;

  /// When true, new messages stay in memory and are never written to the DB.
  final bool incognito;

  ChatState copyWith({
    int? conversationId,
    bool clearConversationId = false,
    List<UiMessage>? messages,
    String? systemPrompt,
    bool? isGenerating,
    bool? isSearching,
    String? error,
    bool clearError = false,
    bool? incognito,
  }) {
    return ChatState(
      conversationId:
          clearConversationId ? null : (conversationId ?? this.conversationId),
      messages: messages ?? this.messages,
      systemPrompt: systemPrompt ?? this.systemPrompt,
      isGenerating: isGenerating ?? this.isGenerating,
      isSearching: isSearching ?? this.isSearching,
      error: error ?? (clearError ? null : this.error),
      incognito: incognito ?? this.incognito,
    );
  }
}

String _toolCallSignature(McpToolCall call) {
  Object? canonical(Object? value) {
    if (value is Map) {
      final keys = value.keys.map((k) => k.toString()).toList()..sort();
      return {
        for (final key in keys) key: canonical(value[key]),
      };
    }
    if (value is List) return value.map(canonical).toList();
    return value;
  }

  return '${call.serverId}/${call.toolName}/'
      '${jsonEncode(canonical(call.arguments))}';
}

/// Drives one open conversation: sends history to the engine, streams the
/// reply into state token by token, and persists every finished message to
/// the drift DB.
class ChatController extends StateNotifier<ChatState> {
  ChatController(this._ref) : super(const ChatState());

  final Ref _ref;
  StreamSubscription<EngineEvent>? _subscription;

  /// Monotonic operation id. Every send / conversation switch / stop bumps
  /// it; async completions captured under an older id are stale and must
  /// not touch current state.
  int _opId = 0;

  /// The operation currently writing its finished reply to the DB. Lets
  /// [stop] avoid persisting the same partial reply twice if the user hits
  /// Stop while the completion is already being saved.
  int? _persistingOp;

  /// True while a parsed tool call is waiting for approval/execution. A stop
  /// during this window must not persist the "Calling ..." placeholder as if
  /// it were a partial assistant reply.
  bool _toolCallInFlight = false;

  Timer? _promptDebounce;

  /// Remembers the conversation currently waiting on a reply so a reply can
  /// resume after the app is backgrounded or killed.
  final PendingGenerationStore _pendingStore = PendingGenerationStore();

  /// Set by the chat screen so tool calls can ask the user for permission.
  /// Tests leave it null, which allows tool execution (existing behavior).
  Future<bool> Function(McpToolApprovalRequest request)? toolApprovalHandler;

  Future<bool> _approveTool(McpToolApprovalRequest request) async {
    if (_ref.read(mcpControllerProvider).isToolApproved(
          request.serverId,
          request.toolName,
        )) {
      return true;
    }
    final handler = toolApprovalHandler;
    if (handler == null) return true;
    return handler(request);
  }

  void setSystemPrompt(String value) {
    if (state.systemPrompt == value) return;
    state = state.copyWith(systemPrompt: value);
    // Persist edits against the open conversation so reopening it later
    // restores the prompt (it is stored per conversation in the DB).
    // Debounced: one DB write per pause in typing instead of one per key,
    // and the captured id means switching conversations mid-typing still
    // saves the edit to the conversation it was typed for.
    final id = state.conversationId;
    _promptDebounce?.cancel();
    if (id != null) {
      _promptDebounce = Timer(const Duration(milliseconds: 350), () {
        if (mounted) unawaited(_persistSystemPrompt(id, value));
      });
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

  /// Delete app-private copies of attachments that no longer belong to any
  /// visible message. Best effort: orphan cleanup must never break a chat.
  void _discardAttachmentsFor(Iterable<UiMessage> messages) {
    final seen = <String>{};
    final service = _ref.read(attachmentServiceProvider);
    for (final message in messages) {
      for (final attachment in message.attachments) {
        if (!seen.add(attachment.path)) continue;
        unawaited(service.deleteFile(attachment));
      }
    }
  }

  /// Cancel any in-flight generation and invalidate its pending
  /// completions, without finalizing the streaming bubble.
  void _abandonInFlight({bool clearPending = true}) {
    _opId++;
    _toolCallInFlight = false;
    _subscription?.cancel();
    _subscription = null;
    if (clearPending) {
      unawaited(_pendingStore.clear());
      unawaited(endBackgroundTask());
    }
  }

  /// Resume a reply that was interrupted by backgrounding or killing the app.
  /// Opens the pending conversation and regenerates its unanswered last user
  /// message. Called on app startup and whenever the app returns to the
  /// foreground.
  Future<bool> resumePending() async {
    if (!mounted || state.isGenerating) return false;
    final pendingId = await _pendingStore.read();
    if (pendingId == null) return false;
    if (!mounted) return false;
    // Make sure the model list has loaded before trying to resume; on a cold
    // start this can race with the Models tab's refresh.
    if (_ref.read(serverModelsProvider).activeModel == null) {
      try {
        await _ref.read(serverModelsProvider.notifier).refresh();
      } catch (_) {
        // Keep going: _requireActiveModel will report a useful error.
      }
    }
    if (!mounted) return false;
    if (state.conversationId != pendingId) {
      await loadConversation(pendingId, clearPending: false);
    }
    if (!mounted) return false;
    // The pending conversation may have been deleted while the app was away;
    // loadConversation swallows that error and leaves the previous state.
    if (state.conversationId != pendingId) {
      await _pendingStore.clear();
      return false;
    }
    if (state.isGenerating || state.messages.isEmpty) return false;
    if (state.messages.last.role != ChatRole.user) {
      await _pendingStore.clear();
      return false;
    }
    return regenerate();
  }

  /// Start a fresh conversation (nothing is written to the DB until the
  /// first message is sent).
  void newConversation() {
    if (state.incognito) _discardAttachmentsFor(state.messages);
    _abandonInFlight();
    state = ChatState(
      incognito: state.incognito,
      systemPrompt: _ref.read(systemProfilesProvider).active.prompt,
    );
  }

  /// Turn incognito on/off. Switching always starts a fresh chat so an
  /// existing saved conversation can never be mixed with so or vice versa.
  void setIncognito(bool value) {
    if (state.isGenerating || state.incognito == value) return;
    if (state.incognito) _discardAttachmentsFor(state.messages);
    _abandonInFlight();
    state = ChatState(
      incognito: value,
      systemPrompt: _ref.read(systemProfilesProvider).active.prompt,
    );
  }

  /// Open an existing conversation from the DB.
  Future<void> loadConversation(int id, {bool clearPending = true}) async {
    final abandonedIncognito =
        state.incognito ? List<UiMessage>.of(state.messages) : null;
    _abandonInFlight(clearPending: clearPending);
    final op = _opId;
    try {
      final db = _ref.read(chatDbProvider);
      final rows = await db.getMessages(id);
      final conversation = await db.getConversation(id);
      if (!mounted || op != _opId) return; // superseded while loading
      if (conversation == null) {
        state = state.copyWith(
          error: 'That conversation no longer exists.',
        );
        return;
      }
      state = ChatState(
        conversationId: id,
        messages: rows
            .map((r) => UiMessage(
                  id: r.id,
                  role: ChatRoleWire.fromWire(r.role),
                  content: r.content,
                  reasoning: r.reasoning ?? '',
                  attachments: ChatAttachment.listFromJson(r.attachments),
                  toolCalls: McpToolTrace.listFromJson(r.toolCalls),
                ))
            .toList(),
        systemPrompt: conversation.systemPrompt ??
            _ref.read(systemProfilesProvider).active.prompt,
      );
      if (abandonedIncognito != null) {
        _discardAttachmentsFor(abandonedIncognito);
      }
      // Each chat remembers the model it was created with; restore it when
      // opening the conversation if that model is still offered by the
      // server (common in Cherry/Chatbox-style clients).
      final modelId = conversation.modelId;
      if (modelId != null && modelId.isNotEmpty) {
        final models = _ref.read(serverModelsProvider);
        final match = models.models.where((m) => m.id == modelId).toList();
        if (match.isNotEmpty && models.activeModelId != modelId) {
          try {
            await _ref.read(serverModelsProvider.notifier).select(match.first);
            if (!mounted || op != _opId) return;
          } catch (_) {
            // Keep the current model if selecting the stored one fails.
          }
        }
      }
    } catch (e) {
      if (mounted && op == _opId) {
        state = state.copyWith(
          isGenerating: false,
          isSearching: false,
          error: 'Could not open the conversation: $e',
        );
      }
    }
  }

  /// Delete a conversation (and, via ON DELETE CASCADE, its messages).
  /// If it is the one currently open, the active conversation is reset so
  /// no stale id is left behind.
  Future<bool> deleteConversation(int id) async {
    final wasCurrent = state.conversationId == id;
    if (wasCurrent) _abandonInFlight();
    try {
      await _ref.read(chatDbProvider).deleteConversation(id);
      if (mounted && wasCurrent) {
        state = ChatState(
          systemPrompt: _ref.read(systemProfilesProvider).active.prompt,
        );
      }
      return true;
    } catch (e) {
      if (mounted) {
        state = state.copyWith(
          isGenerating: false,
          isSearching: false,
          error: 'Could not delete the conversation: $e',
        );
      }
      return false;
    }
  }

  /// Send [rawText]. Returns true when the message was accepted (persisted
  /// and generation started), false when it was rejected up front (empty,
  /// already generating, no model) so callers can keep the user's draft.
  Future<bool> send(
    String rawText, {
    List<ChatAttachment> attachments = const [],
  }) async {
    final text = rawText.trim();
    if ((text.isEmpty && attachments.isEmpty) || state.isGenerating) {
      return false;
    }

    final active = _requireActiveModel();
    if (active == null) return false;

    // Claim the generation slot synchronously, before the first await, so
    // a second send in the same frame cannot start an overlapping request.
    final op = ++_opId;
    state = state.copyWith(isGenerating: true, clearError: true);

    final db = _ref.read(chatDbProvider);

    // Persist the conversation + user message before generating. DB
    // failures are caught here and surfaced, never thrown at the UI.
    final incognito = state.incognito;
    var conversationId = state.conversationId;
    var createdConversation = false;
    int? userMessageId;
    try {
      if (conversationId == null) {
        final fallbackTitle = attachments.isEmpty
            ? 'Attachment'
            : (attachments.first.name.isNotEmpty
                ? attachments.first.name
                : (attachments.first.isVideo ? 'Video' : 'Image'));
        final title = text.isNotEmpty ? text : fallbackTitle;
        conversationId = incognito
            ? -1
            : await db.insertConversation(
                title:
                    title.length <= 60 ? title : '${title.substring(0, 60)}…',
                systemPrompt:
                    state.systemPrompt.isEmpty ? null : state.systemPrompt,
                modelId: active.id,
              );
        createdConversation = !incognito;
      }
      if (!incognito) {
        userMessageId = await db.insertMessage(
          conversationId: conversationId,
          role: ChatRole.user.wireName,
          content: text,
          attachments: attachments.isEmpty
              ? null
              : ChatAttachment.encodeList(attachments),
        );
        // Keep the conversation's updatedAt/modelId fresh from the moment
        // the user message lands, not only when a reply completes.
        await db.touchConversation(conversationId, modelId: active.id);
      }
    } catch (e) {
      if (createdConversation && conversationId != null) {
        // Do not leave an empty conversation behind when saving the first
        // message failed; the caller keeps the draft and may retry.
        try {
          await db.deleteConversation(conversationId);
        } catch (_) {
          // Best effort cleanup.
        }
      }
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

    final userMessage = UiMessage(
      id: userMessageId,
      role: ChatRole.user,
      content: text,
      attachments: attachments,
    );
    state = state.copyWith(
      conversationId: cid,
      messages: [...state.messages, userMessage],
    );

    final engine = _ref.read(engineProvider);
    try {
      await engine.loadModel(active.toModelInfo());
    } catch (e) {
      if (mounted && op == _opId) {
        state = state.copyWith(
          isGenerating: false,
          error: e is InferenceException
              ? e.message
              : 'Could not select the model: $e',
        );
      }
      // The user message was already persisted above, so it was accepted.
      return true;
    }
    if (!mounted || op != _opId) return true;

    final history = _historyFrom(state.messages);
    // Placeholder assistant bubble that tokens stream into.
    state = state.copyWith(
      messages: [
        ...state.messages,
        const UiMessage(
            role: ChatRole.assistant, content: '', isStreaming: true),
      ],
    );

    await _runGeneration(op: op, cid: cid, history: history, query: text);
    return true;
  }

  /// Regenerate the most recent assistant reply (optionally re-running web
  /// search when enabled). The old reply is removed from state and the DB
  /// and replaced by a fresh streamed response, without duplicating the
  /// user's message.
  Future<bool> regenerate() async {
    if (state.isGenerating || state.incognito) return false;
    final active = _requireActiveModel();
    if (active == null) return false;
    final cid = state.conversationId;
    if (cid == null) return false;
    final lastUser =
        state.messages.lastIndexWhere((m) => m.role == ChatRole.user);
    if (lastUser < 0) return false;
    final query = state.messages[lastUser].content;

    final op = ++_opId;
    final kept = state.messages.sublist(0, lastUser + 1);
    final previous = state.messages;
    state = state.copyWith(
      messages: kept,
      isGenerating: true,
      isSearching: false,
      clearError: true,
    );

    final hasAssistantReply = previous.length > lastUser + 1 &&
        previous[lastUser + 1].role == ChatRole.assistant;

    final engine = _ref.read(engineProvider);
    try {
      await engine.loadModel(active.toModelInfo());
    } catch (e) {
      if (mounted && op == _opId) {
        state = state.copyWith(
          messages: previous,
          isGenerating: false,
          error: e is InferenceException
              ? e.message
              : 'Could not select the model: $e',
        );
      }
      return false;
    }
    if (!mounted || op != _opId) return true;

    // Only remove the old reply from the DB once the model is ready, so a
    // failed selection can never leave the UI and DB out of sync.
    try {
      final db = _ref.read(chatDbProvider);
      if (hasAssistantReply) await db.deleteLastAssistantMessage(cid);
      await db.touchConversation(cid, modelId: active.id);
    } catch (_) {
      // Non-fatal: the visible conversation still regenerates; the old row
      // may linger in history if the DB delete failed.
    }

    final history = _historyFrom(kept);
    state = state.copyWith(
      messages: [
        ...kept,
        const UiMessage(
            role: ChatRole.assistant, content: '', isStreaming: true),
      ],
    );

    await _runGeneration(op: op, cid: cid, history: history, query: query);
    return true;
  }

  /// Regenerate from an earlier user message, dropping every later message
  /// first. Reuses the edit/resend path so DB truncation stays consistent.
  Future<bool> regenerateFrom(int index) {
    if (index < 0 || index >= state.messages.length) return Future.value(false);
    final target = state.messages[index];
    if (target.role != ChatRole.user || target.id == null) {
      return Future.value(false);
    }
    return editAndResend(index, target.content);
  }

  /// Edit a previously sent user message and regenerate from that point,
  /// dropping every later message in the conversation (like the edit
  /// affordance in mainstream chat apps). Works even while the edited
  /// message is not the most recent one.
  Future<bool> editAndResend(int index, String rawText) async {
    if (state.isGenerating || state.incognito) return false;
    final text = rawText.trim();
    if (index < 0 || index >= state.messages.length) return false;
    final target = state.messages[index];
    if (target.role != ChatRole.user || target.id == null) return false;
    if (text.isEmpty && target.attachments.isEmpty) return false;
    final cid = state.conversationId;
    if (cid == null) return false;
    final active = _requireActiveModel();
    if (active == null) return false;

    final op = ++_opId;
    final kept = state.messages.sublist(0, index + 1);
    final updated = target.copyWith(content: text);
    kept[kept.length - 1] = updated;
    final previous = state.messages;

    state = state.copyWith(
      isGenerating: true,
      isSearching: false,
      clearError: true,
    );

    final engine = _ref.read(engineProvider);
    try {
      await engine.loadModel(active.toModelInfo());
    } catch (e) {
      if (mounted && op == _opId) {
        state = state.copyWith(
          messages: previous,
          isGenerating: false,
          error: e is InferenceException
              ? e.message
              : 'Could not select the model: $e',
        );
      }
      return false;
    }
    if (!mounted || op != _opId) return true;

    // DB writes happen only after the model is selected, so a load failure
    // can never truncate the stored conversation behind the UI's back.
    try {
      final db = _ref.read(chatDbProvider);
      await db.editMessageAndDeleteAfter(
        conversationId: cid,
        messageId: target.id!,
        content: text,
      );
      await db.touchConversation(cid, modelId: active.id);
    } catch (e) {
      if (mounted && op == _opId) {
        state = state.copyWith(
          messages: previous,
          isGenerating: false,
          error: 'Could not save the edited message: $e',
        );
      }
      return false;
    }
    // Messages after the edited one were removed from the DB above; drop
    // their app-private attachment copies too instead of leaking them.
    _discardAttachmentsFor(previous.skip(index + 1));
    if (!mounted || op != _opId) return true;

    final history = _historyFrom(kept);
    state = state.copyWith(
      messages: [
        ...kept,
        const UiMessage(
            role: ChatRole.assistant, content: '', isStreaming: true),
      ],
    );

    await _runGeneration(
      op: op,
      cid: cid,
      history: history,
      query: text,
    );
    return true;
  }

  ServerModel? _requireActiveModel() {
    final models = _ref.read(serverModelsProvider);
    final active = models.activeModel;
    if (active == null) {
      state = state.copyWith(
        error: 'No server model selected. Open the Models tab, make sure '
            'your server is reachable, and pick a model.',
      );
      return null;
    }
    return active;
  }

  /// Chat history for a request: optional system prompt + visible messages
  /// (never the streaming placeholder or empty assistant rows).
  String _effectiveSystemPrompt() {
    final settings = _ref.read(settingsProvider);
    final typed = state.systemPrompt.trim();
    final activeProfile =
        _ref.read(systemProfilesProvider).active.prompt.trim();
    final custom = typed.isNotEmpty ? typed : activeProfile;
    final hasGenUiBlock = RegExp(r'```genui\b[\s\S]*?```').hasMatch(custom);
    final parts = <String>[
      if (custom.isNotEmpty) custom,
      if (settings.genUiEnabled &&
          !hasGenUiBlock &&
          !custom.contains(genUiSystemPrompt.trim()))
        genUiSystemPrompt.trim(),
      if (settings.timeToolEnabled) formatTimeToolContext(DateTime.now()),
    ];
    return parts.join('\n\n');
  }

  List<ChatMessage> _historyFrom(List<UiMessage> messages) {
    final system = _effectiveSystemPrompt();
    return <ChatMessage>[
      if (system.isNotEmpty)
        ChatMessage(role: ChatRole.system, content: system),
      ...messages
          .where((m) =>
              !m.isStreaming &&
              (m.content.isNotEmpty || m.attachments.isNotEmpty))
          .map((m) => ChatMessage(
                role: m.role,
                content: m.content,
                attachments: m.attachments,
              )),
    ];
  }

  /// Run optional web search, then stream the model's reply into the
  /// placeholder assistant bubble that is already in state.
  Future<void> _runGeneration({
    required int op,
    required int cid,
    required List<ChatMessage> history,
    required String query,
  }) async {
    final settings = _ref.read(settingsProvider);
    var requestHistory = history;

    // Attachment-only messages have no text to search for. In tool mode
    // (the default) the model decides when to call web_search; automatic
    // pre-search is kept as an opt-in legacy mode.
    if (settings.searchProvider != WebSearchProvider.off &&
        !settings.webSearchAsTool &&
        query.trim().isNotEmpty) {
      state = state.copyWith(isSearching: true);
      try {
        final apiKey = switch (settings.searchProvider) {
          WebSearchProvider.tavily => settings.tavilyApiKey,
          WebSearchProvider.brave => settings.braveApiKey,
          _ => null,
        };
        final results = await _ref.read(webSearchServiceProvider).search(
              provider: settings.searchProvider,
              query: query,
              searxngUrl: settings.searxngUrl,
              apiKey: apiKey,
            );
        if (!mounted || op != _opId) return;
        requestHistory = _withSearchContext(
          history: history,
          provider: settings.searchProvider,
          results: results,
        );
      } on WebSearchException catch (e) {
        _failBeforeReply(op, e.message);
        return;
      } catch (e) {
        _failBeforeReply(op, 'Web search failed: $e');
        return;
      }
      if (!mounted || op != _opId) return;
      state = state.copyWith(isSearching: false);
    }

    final mcpTools = [
      ..._ref.read(mcpControllerProvider).enabledTools,
      ...builtinTools(
        webSearchEnabled: settings.searchProvider != WebSearchProvider.off &&
            settings.webSearchAsTool,
      ),
    ];
    if (mcpTools.isNotEmpty) {
      requestHistory = _withMcpTools(requestHistory, mcpTools);
    }
    final toolTraces = <McpToolTrace>[];
    final seenToolCalls = <String>{};
    final toolLimit = settings.toolCallLimit;
    var repeatedToolCalls = 0;

    final engine = _ref.read(engineProvider);
    final params = settings.params;

    // Mark this conversation as waiting on a reply before the first token so
    // a background kill can be recovered on the next launch.
    if (cid >= 0) {
      unawaited(_pendingStore.write(cid));
      unawaited(beginBackgroundTask());
    }
    if (!mounted || op != _opId) return;

    // Stream one generation attempt into the placeholder bubble. A
    // reasoning model can spend its whole token budget thinking and finish
    // with reasoning only; in that case retry once with a doubled budget so
    // the user actually gets an answer instead of a silent empty reply.
    Future<void> startStream(
      GenerationParams params,
      int attempt, {
      int toolDepth = 0,
      bool allowTools = true,
    }) async {
      if (!mounted || op != _opId) return;
      final contentBuffer = StringBuffer();
      final reasoningBuffer = StringBuffer();

      late final StreamSubscription<EngineEvent> subscription;
      try {
        subscription = engine
            .generate(ChatRequest(messages: requestHistory, params: params))
            .listen(
          (event) {
            if (op != _opId) return;
            switch (event) {
              case ContentEvent(:final text):
                contentBuffer.write(text);
              case ReasoningEvent(:final text):
                reasoningBuffer.write(text);
            }
            final messages = [...state.messages];
            if (messages.isNotEmpty && messages.last.isStreaming) {
              messages[messages.length - 1] = messages.last.copyWith(
                content: contentBuffer.toString(),
                reasoning: reasoningBuffer.toString(),
              );
              state = state.copyWith(messages: messages);
            }
          },
          onError: (Object e) {
            unawaited(_finishGeneration(
              op,
              cid,
              contentBuffer.toString(),
              reasoningBuffer.toString(),
              error:
                  e is InferenceException ? e.message : 'Generation failed: $e',
            ));
          },
          onDone: () {
            if (op != _opId) return;
            final content = contentBuffer.toString();
            final reasoning = reasoningBuffer.toString();
            final parsedToolCall =
                mcpTools.isNotEmpty ? parseMcpToolCall(content) : null;
            final toolCall =
                (mcpTools.isNotEmpty && allowTools) ? parsedToolCall : null;
            if (!allowTools && parsedToolCall != null) {
              unawaited(_finishGeneration(
                op,
                cid,
                '',
                '',
                error: 'The model kept trying to call tools after the tool '
                    'call limit (${toolLimit == 0 ? 'Unlimited' : toolLimit}) '
                    'was reached.',
              ));
              return;
            }
            if (toolCall != null) {
              final signature = _toolCallSignature(toolCall);
              if (!seenToolCalls.add(signature)) {
                repeatedToolCalls++;
                if (repeatedToolCalls >= 2) {
                  unawaited(_finishGeneration(
                    op,
                    cid,
                    '',
                    '',
                    error: 'The model kept repeating the same tool call. '
                        'Try rephrasing your request or pick a different model.',
                  ));
                  return;
                }
                unawaited(() async {
                  requestHistory = [
                    ...requestHistory,
                    ChatMessage(role: ChatRole.assistant, content: content),
                    const ChatMessage(
                      role: ChatRole.user,
                      content:
                          'You already called that exact tool with the same '
                          'arguments. Do not call it again. Use the result you '
                          'already received and answer the user now.',
                    ),
                  ];
                  final reset = [...state.messages];
                  if (reset.isNotEmpty && reset.last.isStreaming) {
                    reset[reset.length - 1] = UiMessage(
                      role: ChatRole.assistant,
                      content: '',
                      isStreaming: true,
                      toolCalls: List.of(toolTraces),
                    );
                    state = state.copyWith(messages: reset);
                  }
                  _toolCallInFlight = false;
                  await startStream(
                    params,
                    0,
                    toolDepth: toolDepth + 1,
                    allowTools: allowTools,
                  );
                }());
                return;
              }
              if (toolLimit > 0 && toolDepth >= toolLimit) {
                unawaited(() async {
                  requestHistory = [
                    ...requestHistory,
                    ChatMessage(role: ChatRole.assistant, content: content),
                    ChatMessage(
                      role: ChatRole.user,
                      content: 'The tool call limit of $toolLimit was reached. '
                          'Answer the user now using the tool results you '
                          'already have. Do not call another tool.',
                    ),
                  ];
                  final reset = [...state.messages];
                  if (reset.isNotEmpty && reset.last.isStreaming) {
                    reset[reset.length - 1] = UiMessage(
                      role: ChatRole.assistant,
                      content: '',
                      isStreaming: true,
                      toolCalls: List.of(toolTraces),
                    );
                    state = state.copyWith(messages: reset);
                  }
                  _toolCallInFlight = false;
                  await startStream(
                    params,
                    0,
                    toolDepth: toolDepth,
                    allowTools: false,
                  );
                }());
                return;
              }
              _toolCallInFlight = true;
              unawaited(() async {
                final executing = [...state.messages];
                if (executing.isNotEmpty && executing.last.isStreaming) {
                  executing[executing.length - 1] = executing.last.copyWith(
                    content: 'Calling ${toolCall.serverId} · '
                        '${toolCall.toolName}…',
                  );
                  state = state.copyWith(messages: executing);
                }
                final approvalRequest = McpToolApprovalRequest(
                  serverId: toolCall.serverId,
                  toolName: toolCall.toolName,
                  arguments: toolCall.arguments,
                );
                final approved = await _approveTool(approvalRequest);
                if (!mounted || op != _opId) return;
                if (!approved) {
                  final denied = McpToolTrace(
                    serverId: toolCall.serverId,
                    toolName: toolCall.toolName,
                    arguments: toolCall.arguments,
                    error: 'Denied by user',
                  );
                  toolTraces.add(denied);
                  requestHistory = [
                    ...requestHistory,
                    ChatMessage(role: ChatRole.assistant, content: content),
                    ChatMessage(
                      role: ChatRole.user,
                      content: 'MCP tool call ${toolCall.serverId}/'
                          '${toolCall.toolName} was denied by the user. '
                          'Tell the user you could not run it and answer '
                          'without using that tool.',
                    ),
                  ];
                  final reset = [...state.messages];
                  if (reset.isNotEmpty && reset.last.isStreaming) {
                    reset[reset.length - 1] = UiMessage(
                      role: ChatRole.assistant,
                      content: '',
                      isStreaming: true,
                      toolCalls: List.of(toolTraces),
                    );
                    state = state.copyWith(messages: reset);
                  }
                  _toolCallInFlight = false;
                  await startStream(
                    params,
                    0,
                    toolDepth: toolDepth + 1,
                  );
                  return;
                }
                try {
                  final result = toolCall.serverId == builtinServerId
                      ? (toolCall.toolName == 'search_chat_history'
                          ? await _searchChatHistory(toolCall.arguments)
                          : await _ref
                              .read(builtinToolExecutorProvider)
                              .execute(
                                name: toolCall.toolName,
                                arguments: toolCall.arguments,
                                searchProvider: settings.searchProvider,
                                searxngUrl: settings.searxngUrl,
                                searchApiKey: switch (settings.searchProvider) {
                                  WebSearchProvider.tavily =>
                                    settings.tavilyApiKey,
                                  WebSearchProvider.brave =>
                                    settings.braveApiKey,
                                  _ => null,
                                },
                              ))
                      : await _ref
                          .read(mcpControllerProvider.notifier)
                          .callTool(
                            toolCall.serverId,
                            toolCall.toolName,
                            toolCall.arguments,
                          );
                  if (!mounted || op != _opId) return;
                  toolTraces.add(McpToolTrace(
                    serverId: toolCall.serverId,
                    toolName: toolCall.toolName,
                    arguments: toolCall.arguments,
                    result: result,
                  ));
                  requestHistory = [
                    ...requestHistory,
                    ChatMessage(role: ChatRole.assistant, content: content),
                    ChatMessage(
                      role: ChatRole.user,
                      content: 'MCP tool result for ${toolCall.serverId}/'
                          '${toolCall.toolName}:\n$result\n\n'
                          'Continue answering the user using this result. '
                          'If you still need another tool, call it now in '
                          'a fenced mcp block instead of writing a progress '
                          'message. Do not call the same tool with the same '
                          'arguments again.',
                    ),
                  ];
                  final reset = [...state.messages];
                  if (reset.isNotEmpty && reset.last.isStreaming) {
                    reset[reset.length - 1] = UiMessage(
                      role: ChatRole.assistant,
                      content: '',
                      isStreaming: true,
                      toolCalls: List.of(toolTraces),
                    );
                    state = state.copyWith(messages: reset);
                  }
                  _toolCallInFlight = false;
                  await startStream(
                    params,
                    0,
                    toolDepth: toolDepth + 1,
                  );
                } catch (e) {
                  _toolCallInFlight = false;
                  final message = switch (e) {
                    McpException(:final message) => message,
                    BuiltinToolException(:final message) => message,
                    _ => 'Tool failed: $e',
                  };
                  toolTraces.add(McpToolTrace(
                    serverId: toolCall.serverId,
                    toolName: toolCall.toolName,
                    arguments: toolCall.arguments,
                    error: message,
                  ));
                  // Give the model the error so it can explain the failure or
                  // try another tool instead of abandoning the reply.
                  requestHistory = [
                    ...requestHistory,
                    ChatMessage(role: ChatRole.assistant, content: content),
                    ChatMessage(
                      role: ChatRole.user,
                      content: 'Tool call ${toolCall.serverId}/'
                          '${toolCall.toolName} failed: $message\n\n'
                          'Explain the failure to the user, or try a different '
                          'tool or arguments. Do not repeat the exact same call.',
                    ),
                  ];
                  final reset = [...state.messages];
                  if (reset.isNotEmpty && reset.last.isStreaming) {
                    reset[reset.length - 1] = UiMessage(
                      role: ChatRole.assistant,
                      content: '',
                      isStreaming: true,
                      toolCalls: List.of(toolTraces),
                    );
                    state = state.copyWith(messages: reset);
                  }
                  _toolCallInFlight = false;
                  await startStream(
                    params,
                    0,
                    toolDepth: toolDepth + 1,
                    allowTools: allowTools,
                  );
                }
              }());
              return;
            }
            if (content.isEmpty && reasoning.isNotEmpty && attempt == 0) {
              final doubled = params.maxTokens * 2;
              final nextTokens =
                  doubled > 8192 ? 8192 : (doubled < 2048 ? 2048 : doubled);
              if (nextTokens > params.maxTokens) {
                // Reset the bubble to its "thinking" state for the retry.
                final messages = [...state.messages];
                if (messages.isNotEmpty && messages.last.isStreaming) {
                  messages[messages.length - 1] = UiMessage(
                    role: ChatRole.assistant,
                    content: '',
                    isStreaming: true,
                    toolCalls: List.of(toolTraces),
                  );
                  state = state.copyWith(messages: messages);
                }
                unawaited(
                  startStream(
                    params.copyWith(maxTokens: nextTokens),
                    1,
                    toolDepth: toolDepth,
                  ),
                );
                return;
              }
            }
            unawaited(_finishGeneration(op, cid, content, reasoning));
          },
          cancelOnError: true,
        );
      } catch (e) {
        // A synchronous throw from the engine must not leave the send
        // stuck in generating state.
        await _finishGeneration(
          op,
          cid,
          contentBuffer.toString(),
          reasoningBuffer.toString(),
          error: e is InferenceException ? e.message : 'Generation failed: $e',
        );
        return;
      }
      _subscription = subscription;
    }

    unawaited(startStream(params, 0));
  }

  /// Remove the streaming placeholder and surface [message] when web search
  /// fails before any model tokens were requested.
  void _failBeforeReply(int op, String message) {
    if (!mounted || op != _opId) return;
    final messages = [...state.messages];
    if (messages.isNotEmpty && messages.last.isStreaming) {
      messages.removeLast();
    }
    state = state.copyWith(
      messages: messages,
      isGenerating: false,
      isSearching: false,
      error: message,
    );
  }

  /// Search the local chat database for the built-in search_chat_history
  /// tool. Runs only when the model explicitly asks for it.
  Future<String> _searchChatHistory(Map<String, dynamic> arguments) async {
    final query = (arguments['query'] ?? '').toString().trim();
    if (query.isEmpty) {
      throw const BuiltinToolException(
        'search_chat_history needs a query string.',
      );
    }
    final rawLimit = arguments['limit'];
    final limit = switch (rawLimit) {
      int value => value.clamp(1, 20),
      num value => value.toInt().clamp(1, 20),
      String value => int.tryParse(value.trim())?.clamp(1, 20) ?? 8,
      _ => 8,
    };
    final rows =
        await _ref.read(chatDbProvider).searchMessages(query, limit: limit);
    if (rows.isEmpty) return 'No saved chat messages matched "$query".';
    final buffer = StringBuffer('Saved chat matches for "$query":\n');
    for (final row in rows) {
      final content = row.content.replaceAll(RegExp(r'\s+'), ' ').trim();
      final clipped =
          content.length > 1200 ? '${content.substring(0, 1200)}…' : content;
      buffer
        ..writeln()
        ..writeln('[${row.role}] $clipped');
    }
    return buffer.toString().trim();
  }

  /// Merge MCP tool instructions into the leading system message (or create
  /// one) so the model knows which connectors it can call.
  List<ChatMessage> _withMcpTools(
    List<ChatMessage> history,
    List<McpTool> tools,
  ) {
    final prompt = buildMcpToolsPrompt(tools);
    if (prompt.isEmpty) return history;
    if (history.isNotEmpty && history.first.role == ChatRole.system) {
      return [
        ChatMessage(
          role: ChatRole.system,
          content: '${history.first.content}\n\n$prompt',
        ),
        ...history.skip(1),
      ];
    }
    return [ChatMessage(role: ChatRole.system, content: prompt), ...history];
  }

  /// Insert web results as a system instruction. Existing system prompt (if
  /// any) is merged with it so the request keeps exactly one leading system
  /// message, which every chat template accepts.
  List<ChatMessage> _withSearchContext({
    required List<ChatMessage> history,
    required WebSearchProvider provider,
    required List<SearchResult> results,
  }) {
    final buffer = StringBuffer()
      ..writeln('Web search results (${provider.shortName}) for the '
          "user's latest message. Use them when relevant and cite sources "
          'inline as [1], [2] with their URLs.')
      ..writeln();
    if (results.isEmpty) {
      buffer.writeln('The web search returned no results. If the answer '
          'depends on current information, say the search came up empty.');
    } else {
      for (var i = 0; i < results.length; i++) {
        final r = results[i];
        buffer.writeln('[${i + 1}] ${r.title}');
        buffer.writeln(r.url);
        if (r.snippet.isNotEmpty) buffer.writeln(r.snippet);
        buffer.writeln();
      }
    }
    final context = buffer.toString().trim();
    if (history.isNotEmpty && history.first.role == ChatRole.system) {
      final merged = [
        ChatMessage(
          role: ChatRole.system,
          content: '${history.first.content}\n\n$context',
        ),
        ...history.skip(1),
      ];
      return merged;
    }
    return [ChatMessage(role: ChatRole.system, content: context), ...history];
  }

  /// Finalize a generation: persist the assistant reply first (awaited, so
  /// failures are known), then reconcile state — unless this operation was
  /// superseded by a switch/stop/new send in the meantime.
  Future<void> _finishGeneration(
    int op,
    int conversationId,
    String content,
    String reasoning, {
    String? error,
  }) async {
    // Bail before writing anything if the operation was already superseded
    // (stop / conversation switch), so a stale completion can never append
    // a duplicate reply to history.
    if (!mounted || op != _opId) return;
    _toolCallInFlight = false;
    var persistError = error;
    // A reasoning model that burns its whole token budget thinking produces
    // reasoning but no answer. Surface it as a real error instead of leaving
    // a silent, collapsed "Thinking" tile that looks like a stuck chat.
    if (content.isEmpty &&
        reasoning.isNotEmpty &&
        persistError == null &&
        error == null) {
      persistError =
          'The model used all of its tokens thinking without writing an '
          'answer. Raise "Max tokens" in Settings or ask a shorter question.';
    } else if (content.isEmpty && reasoning.isEmpty && persistError == null) {
      persistError = 'The model returned an empty reply.';
    }
    final pendingToolCalls =
        state.messages.isNotEmpty && state.messages.last.isStreaming
            ? List<McpToolTrace>.of(state.messages.last.toolCalls)
            : const <McpToolTrace>[];
    if (conversationId < 0) {
      // Incognito: keep the reply only in memory.
    } else if (content.isNotEmpty || reasoning.isNotEmpty) {
      // A reasoning-only reply (thinking but no final text — happens when
      // a reasoning model is stopped by its token cap mid-thought) is
      // still a real reply and is persisted as such.
      _persistingOp = op;
      final ok = await _persistAssistant(
        conversationId,
        content,
        reasoning,
        toolCalls: pendingToolCalls,
      );
      if (_persistingOp == op) _persistingOp = null;
      if (!ok && persistError == null) {
        persistError = 'The reply could not be saved to chat history.';
      }
    }
    if (!mounted || op != _opId) return;
    _subscription = null;
    unawaited(_pendingStore.clear());
    unawaited(endBackgroundTask());

    final messages = [...state.messages];
    if (messages.isNotEmpty && messages.last.isStreaming) {
      if (content.isEmpty && reasoning.isEmpty) {
        // Zero output (failed or empty completion) must never leave an
        // empty assistant bubble behind in the visible history.
        messages.removeLast();
      } else {
        messages[messages.length - 1] = messages.last.copyWith(
          content: content,
          reasoning: reasoning,
          isStreaming: false,
        );
      }
    }
    state = state.copyWith(
      messages: messages,
      isGenerating: false,
      isSearching: false,
      error: persistError,
      clearError: persistError == null,
    );
  }

  /// Persist an assistant reply. Returns false (instead of throwing) when
  /// the write fails so callers can reconcile.
  Future<bool> _persistAssistant(
    int conversationId,
    String content,
    String reasoning, {
    List<McpToolTrace> toolCalls = const [],
  }) async {
    if (content.isEmpty && reasoning.isEmpty) return true;
    try {
      final db = _ref.read(chatDbProvider);
      await db.insertMessage(
        conversationId: conversationId,
        role: ChatRole.assistant.wireName,
        content: content,
        reasoning: reasoning.isEmpty ? null : reasoning,
        toolCalls:
            toolCalls.isEmpty ? null : McpToolTrace.encodeList(toolCalls),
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
    // If the completion is already being persisted, let it own the single
    // assistant row; stop only finalizes the visible bubble.
    final finishInFlight = _persistingOp == _opId;
    final toolCallInFlight = _toolCallInFlight;
    _toolCallInFlight = false;
    // Invalidate the pending completion handlers first: cancelling the
    // subscription must not let a late onDone/onError finalize twice.
    // If a reply is already being persisted, let that completion reconcile
    // (and report any save error) instead of orphaning it.
    if (!finishInFlight) _opId++;
    _subscription?.cancel();
    _subscription = null;
    unawaited(_pendingStore.clear());
    unawaited(endBackgroundTask());
    if (!state.isGenerating) return;

    final messages = [...state.messages];
    String? partial;
    var partialReasoning = '';
    var partialToolCalls = const <McpToolTrace>[];
    if (messages.isNotEmpty && messages.last.isStreaming) {
      if (toolCallInFlight) {
        // Stopped while a tool call was awaiting approval/execution: the
        // "Calling ..." placeholder is not a real reply.
        messages.removeLast();
        partial = null;
      } else {
        partial = messages.last.content;
        partialReasoning = messages.last.reasoning;
        partialToolCalls = List<McpToolTrace>.of(messages.last.toolCalls);
        if (partial.isEmpty && partialReasoning.isEmpty) {
          // Zero-output stop: drop the empty placeholder entirely.
          messages.removeLast();
          partial = null;
        } else {
          messages[messages.length - 1] =
              messages.last.copyWith(isStreaming: false);
        }
      }
    }
    state = state.copyWith(
      messages: messages,
      isGenerating: false,
      isSearching: false,
    );
    final id = state.conversationId;
    if (id != null && id >= 0 && partial != null && !finishInFlight) {
      unawaited(
        _persistPartial(
          id,
          partial,
          partialReasoning,
          toolCalls: partialToolCalls,
        ),
      );
    }
  }

  Future<void> _persistPartial(
    int conversationId,
    String content,
    String reasoning, {
    List<McpToolTrace> toolCalls = const [],
  }) async {
    final ok = await _persistAssistant(
      conversationId,
      content,
      reasoning,
      toolCalls: toolCalls,
    );
    if (!ok && mounted && state.conversationId == conversationId) {
      state = state.copyWith(
        error: 'The partial reply could not be saved to chat history.',
      );
    }
  }

  @override
  void dispose() {
    _promptDebounce?.cancel();
    _subscription?.cancel();
    super.dispose();
  }
}

final chatControllerProvider = StateNotifierProvider<ChatController, ChatState>(
  (ref) => ChatController(ref),
);
