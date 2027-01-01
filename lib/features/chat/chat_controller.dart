import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../services/assistant_memory.dart';
import '../../services/attachment_service.dart';
import '../../services/background_task.dart';
import '../../services/builtin_tools.dart';
import '../../services/follow_up_suggestions.dart';
import '../../services/inference_engine.dart';
import '../../services/mcp_client.dart';
import '../../services/mcp_tools.dart';
import '../../services/model_service.dart';
import '../../services/notebook_service.dart';
import '../../services/pending_generation_store.dart';
import '../../services/reflection_service.dart';
import '../../services/routine_service.dart';
import '../../services/loop_service.dart';
import '../../services/moa_service.dart';
import '../../services/context_reference_service.dart';
import '../../services/conversation_extras.dart';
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
    this.promptTokens,
    this.completionTokens,
    this.elapsedMs,
    this.createdAt,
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

  /// Real server-reported usage for this reply (F1), when the server sent
  /// a `usage` object. Null for user messages and for servers that never
  /// report usage — the UI falls back to its character estimate then.
  final int? promptTokens;
  final int? completionTokens;

  /// Wall-clock time the generation took, in milliseconds (F1).
  final int? elapsedMs;

  /// When this message was created. Null for the in-flight assistant
  /// placeholder until it finishes and is stamped; stored rows always carry
  /// their original timestamp, so it survives reopening and backup restore.
  final DateTime? createdAt;

  /// Completion speed in tokens per second, when both real completion
  /// tokens and a positive elapsed time are known.
  double? get tokensPerSecond {
    final tokens = completionTokens;
    final ms = elapsedMs;
    if (tokens == null || ms == null || ms <= 0) return null;
    return tokens / (ms / 1000);
  }

  UiMessage copyWith({
    int? id,
    String? content,
    String? reasoning,
    bool? isStreaming,
    List<ChatAttachment>? attachments,
    List<McpToolTrace>? toolCalls,
    int? promptTokens,
    int? completionTokens,
    int? elapsedMs,
    DateTime? createdAt,
  }) => UiMessage(
    id: id ?? this.id,
    role: role,
    content: content ?? this.content,
    reasoning: reasoning ?? this.reasoning,
    isStreaming: isStreaming ?? this.isStreaming,
    attachments: attachments ?? this.attachments,
    toolCalls: toolCalls ?? this.toolCalls,
    promptTokens: promptTokens ?? this.promptTokens,
    completionTokens: completionTokens ?? this.completionTokens,
    elapsedMs: elapsedMs ?? this.elapsedMs,
    createdAt: createdAt ?? this.createdAt,
  );
}

/// A message the user composed while a reply was still streaming (F7).
/// Queued messages fire in order when the in-flight reply completes;
/// the user can edit, delete, or interrupt-send them meanwhile.
class QueuedMessage {
  const QueuedMessage({
    required this.id,
    required this.text,
    this.attachments = const [],
  });

  /// Controller-local sequence id (stable for the queue's lifetime).
  final int id;
  final String text;
  final List<ChatAttachment> attachments;

  QueuedMessage copyWith({String? text}) =>
      QueuedMessage(id: id, text: text ?? this.text, attachments: attachments);
}

/// Proposed skill create from a background or `/refine` learning review.
class LearningSkillCreate {
  const LearningSkillCreate({
    required this.name,
    required this.description,
    required this.instructions,
  });

  final String name;
  final String description;
  final String instructions;
}

/// Proposed skill update from a learning review. [oldText] is optional: when
/// empty (or no longer unique) [newText] is appended as a lessons section.
class LearningSkillPatch {
  const LearningSkillPatch({
    required this.name,
    this.oldText = '',
    required this.newText,
  });

  final String name;
  final String oldText;
  final String newText;
}

/// Reviewed output from the closed learning loop (`/refine` and periodic
/// tool-turn nudges). Nothing is written until the user approves items.
class LearningReviewProposal {
  const LearningReviewProposal({
    this.summary = '',
    this.memoryFacts = const [],
    this.userFacts = const [],
    this.skillCreates = const [],
    this.skillPatches = const [],
  });

  final String summary;
  final List<String> memoryFacts;
  final List<String> userFacts;
  final List<LearningSkillCreate> skillCreates;
  final List<LearningSkillPatch> skillPatches;

  int get itemCount =>
      memoryFacts.length +
      userFacts.length +
      skillCreates.length +
      skillPatches.length;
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
    this.trimmedMessageCount = 0,
    this.queuedMessages = const [],
    this.paramsOverride,
    this.followUpSuggestions = const [],
    this.goal,
    this.goalPaused = false,
    this.loop,
    this.todos = const [],
    this.agentNotice,
    this.moaStatusNote,
    this.pendingReview,
    this.contextSummary,
    this.summaryMessageCount = 0,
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

  /// How many older messages the most recent request dropped to fit the
  /// context budget (F2). Zero when nothing was trimmed. Surfaced in the
  /// UI so trimming never happens silently.
  final int trimmedMessageCount;

  /// Messages composed while a reply is streaming (F7), in send order.
  final List<QueuedMessage> queuedMessages;

  /// Per-conversation sampling override (F8). Null means this chat uses
  /// the global Settings params; when set, it wins for every generation
  /// in this conversation and is persisted on the conversation row.
  final GenerationParams? paramsOverride;

  /// Follow-up suggestion chips for the latest reply (F13), produced by
  /// [ChatController.requestFollowUpSuggestions]. Empty until requested;
  /// cleared whenever a new send starts or the conversation changes.
  final List<String> followUpSuggestions;

  /// Active persistent goal for this conversation (/goal). When set, the
  /// controller auto-continues after a clean reply until a small judge says the
  /// goal is complete or the turn cap is reached.
  final String? goal;
  final bool goalPaused;

  /// Active `/loop` session loop (null when none).
  final SessionLoop? loop;

  /// Live agent plan maintained by the `todo` tool.
  final List<AgentTodoItem> todos;

  /// Non-error status note for agent automation (loop/goal completion, context warnings).
  final String? agentNotice;

  /// Last Mixture of Agents fan-out summary for the status pill.
  final String? moaStatusNote;

  /// Unapplied learning review awaiting user confirmation.
  final LearningReviewProposal? pendingReview;

  /// Compact summary of older turns, injected into future requests so trimming
  /// does not silently lose context.
  final String? contextSummary;

  /// Number of visible messages covered by [contextSummary] when generated.
  final int summaryMessageCount;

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
    int? trimmedMessageCount,
    List<QueuedMessage>? queuedMessages,
    GenerationParams? paramsOverride,
    bool clearParamsOverride = false,
    List<String>? followUpSuggestions,
    String? goal,
    bool clearGoal = false,
    bool? goalPaused,
    SessionLoop? loop,
    bool clearLoop = false,
    List<AgentTodoItem>? todos,
    String? agentNotice,
    bool clearAgentNotice = false,
    String? moaStatusNote,
    bool clearMoaStatusNote = false,
    LearningReviewProposal? pendingReview,
    bool clearPendingReview = false,
    String? contextSummary,
    bool clearContextSummary = false,
    int? summaryMessageCount,
  }) {
    return ChatState(
      conversationId: clearConversationId
          ? null
          : (conversationId ?? this.conversationId),
      messages: messages ?? this.messages,
      systemPrompt: systemPrompt ?? this.systemPrompt,
      isGenerating: isGenerating ?? this.isGenerating,
      isSearching: isSearching ?? this.isSearching,
      error: error ?? (clearError ? null : this.error),
      incognito: incognito ?? this.incognito,
      trimmedMessageCount: trimmedMessageCount ?? this.trimmedMessageCount,
      queuedMessages: queuedMessages ?? this.queuedMessages,
      paramsOverride: clearParamsOverride
          ? null
          : (paramsOverride ?? this.paramsOverride),
      followUpSuggestions: followUpSuggestions ?? this.followUpSuggestions,
      goal: clearGoal ? null : (goal ?? this.goal),
      goalPaused: clearGoal ? false : (goalPaused ?? this.goalPaused),
      loop: clearLoop ? null : (loop ?? this.loop),
      todos: todos ?? this.todos,
      agentNotice: clearAgentNotice ? null : (agentNotice ?? this.agentNotice),
      moaStatusNote: clearMoaStatusNote
          ? null
          : (moaStatusNote ?? this.moaStatusNote),
      pendingReview: clearPendingReview
          ? null
          : (pendingReview ?? this.pendingReview),
      contextSummary: clearContextSummary
          ? null
          : (contextSummary ?? this.contextSummary),
      summaryMessageCount: clearContextSummary
          ? 0
          : (summaryMessageCount ?? this.summaryMessageCount),
    );
  }
}

String _toolCallSignature(McpToolCall call) {
  Object? canonical(Object? value) {
    if (value is Map) {
      final keys = value.keys.map((k) => k.toString()).toList()..sort();
      return {for (final key in keys) key: canonical(value[key])};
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

  /// Consecutive automatic continuation turns for the active goal. Reset by a
  /// real user message, /goal set, /goal clear, or a new conversation.
  int _goalAutoTurns = 0;
  Timer? _loopTimer;
  bool _runningLoopWakeup = false;
  int _loopUnchangedStreak = 0;
  int _toolTurnsSinceReview = 0;

  /// Backstop run cap for session loops unless `--forever` (Hermes max_ticks).
  static const int maxLoopBackstopTicks = 50;

  /// Hard cap so a misbehaving model cannot keep a goal loop forever.
  static const int maxGoalAutoTurns = 6;

  /// Real usage reported by the server for the in-flight generation (F1),
  /// plus when that generation started (for elapsed / tok/s). Reset at the
  /// start of every [_runGeneration].
  UsageEvent? _activeUsage;
  DateTime? _activeStartedAt;

  /// Messages dropped by the most recent history trim (F2), computed by
  /// [_historyFrom] and published into state by [_runGeneration].
  int _lastTrimmedCount = 0;

  /// Remembers the conversation currently waiting on a reply so a reply can
  /// resume after the app is backgrounded or killed.
  final PendingGenerationStore _pendingStore = PendingGenerationStore();

  /// Set by the chat screen so tool calls can ask the user for permission.
  /// Tests leave it null, which allows tool execution (existing behavior).
  Future<bool> Function(McpToolApprovalRequest request)? toolApprovalHandler;

  Future<bool> _approveTool(McpToolApprovalRequest request) async {
    if (_ref.read(systemProfilesProvider).active.autoApproveTools) {
      return true;
    }
    if (_ref
        .read(mcpControllerProvider)
        .isToolApproved(request.serverId, request.toolName)) {
      return true;
    }
    if (request.serverId == builtinServerId &&
        (request.toolName == 'todo' || request.toolName == 'delegate_task')) {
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

  /// Set or clear (null) this conversation's sampling override (F8).
  /// Applies immediately to state; persisted on the conversation row when
  /// one exists and the chat is not incognito. A not-yet-saved chat keeps
  /// the override in state and writes it when the conversation is created.
  void setParamsOverride(GenerationParams? value) {
    if (state.paramsOverride == value) return;
    state = value == null
        ? state.copyWith(clearParamsOverride: true)
        : state.copyWith(paramsOverride: value);
    final id = state.conversationId;
    if (id != null && !state.incognito) {
      unawaited(_persistParamsOverride(id, value));
    }
  }

  Future<void> _persistParamsOverride(int id, GenerationParams? value) async {
    try {
      await _ref
          .read(chatDbProvider)
          .setConversationParamsOverride(
            id,
            value == null ? null : jsonEncode(value.toJson()),
          );
    } catch (e) {
      if (mounted && state.conversationId == id) {
        state = state.copyWith(
          error: 'Could not save chat settings: ' + e.toString(),
        );
      }
    }
  }

  /// Delete a single persisted message from the open conversation (F9).
  /// State and DB are updated together; incognito messages exist only in
  /// state. Streaming placeholders (no id, still generating) are refused.
  Future<void> deleteMessage(UiMessage message) async {
    if (state.isGenerating || message.isStreaming) return;
    final id = message.id;
    state = state.copyWith(
      messages: state.messages.where((m) => m != message).toList(),
    );
    if (id == null || state.incognito) return;
    try {
      await _ref.read(chatDbProvider).deleteMessage(id);
      await _deleteUnreferencedAttachments(message.attachments);
    } catch (e) {
      if (mounted) {
        state = state.copyWith(error: 'Could not delete the message: $e');
      }
    }
  }

  /// Delete app-private copies only when no stored message still references
  /// their path. Branched chats intentionally share attachment paths.
  Future<void> _deleteUnreferencedAttachments(
    Iterable<ChatAttachment> attachments,
  ) async {
    if (attachments.isEmpty) return;
    final payloads = await _ref.read(chatDbProvider).allAttachmentPayloads();
    final stillUsed = attachmentPathsFromPayloads(payloads);
    final service = _ref.read(attachmentServiceProvider);
    for (final attachment in attachments) {
      if (!stillUsed.contains(attachment.path)) {
        await service.deleteFile(attachment);
      }
    }
  }

  void clearError() {
    state = state.copyWith(clearError: true);
  }

  /// F18a: branch the conversation at message [index] — a NEW conversation
  /// seeded with the messages up to and including that one; the original
  /// is left untouched. The branch is titled "Branch: <title>", carries
  /// the source's tags plus a "branched" tag, and becomes the open
  /// conversation. Incognito branches stay in memory only.
  Future<bool> branchFromMessage(int index) async {
    if (state.isGenerating) return false;
    final messages = state.messages;
    if (index < 0 || index >= messages.length) return false;
    final seed = messages.sublist(0, index + 1);
    if (seed.every((m) => m.content.trim().isEmpty)) return false;

    if (state.incognito) {
      state = ChatState(
        incognito: true,
        systemPrompt: state.systemPrompt,
        paramsOverride: state.paramsOverride,
        messages: [
          for (final m in seed)
            UiMessage(
              role: m.role,
              content: m.content,
              reasoning: m.reasoning,
              attachments: m.attachments,
              toolCalls: m.toolCalls,
              promptTokens: m.promptTokens,
              completionTokens: m.completionTokens,
              elapsedMs: m.elapsedMs,
              createdAt: m.createdAt,
            ),
        ],
      );
      return true;
    }

    final sourceId = state.conversationId;
    if (sourceId == null) return false;
    final db = _ref.read(chatDbProvider);
    try {
      final source = await db.getConversation(sourceId);
      final baseTitle = source?.title ?? 'Chat';
      var title = 'Branch: ' + baseTitle;
      if (title.length > 60) title = title.substring(0, 60) + '…';
      final newId = await db.insertConversation(
        title: title,
        systemPrompt: state.systemPrompt.isEmpty ? null : state.systemPrompt,
        modelId: source?.modelId,
        paramsOverride: state.paramsOverride == null
            ? null
            : jsonEncode(state.paramsOverride!.toJson()),
      );
      for (final m in seed) {
        await db.insertMessage(
          conversationId: newId,
          role: m.role.wireName,
          content: m.content,
          reasoning: m.reasoning.isEmpty ? null : m.reasoning,
          attachments: m.attachments.isEmpty
              ? null
              : ChatAttachment.encodeList(m.attachments),
          toolCalls: m.toolCalls.isEmpty
              ? null
              : McpToolTrace.encodeList(m.toolCalls),
          promptTokens: m.promptTokens,
          completionTokens: m.completionTokens,
          elapsedMs: m.elapsedMs,
          createdAt: m.createdAt,
        );
      }
      final existingTags = (source?.tags ?? '')
          .split(',')
          .map((t) => t.trim())
          .where((t) => t.isNotEmpty)
          .toList();
      await db.setConversationTags(newId, [...existingTags, 'branched']);
      await loadConversation(newId);
      return state.conversationId == newId;
    } catch (e) {
      if (mounted) {
        state = state.copyWith(
          error: 'Could not branch the chat: ' + e.toString(),
        );
      }
      return false;
    }
  }

  /// Dismiss the "older messages trimmed" notice (F2) without touching the
  /// conversation.
  void clearTrimmedNotice() {
    if (state.trimmedMessageCount == 0) return;
    state = state.copyWith(trimmedMessageCount: 0);
  }

  bool _suggestingFollowUps = false;

  /// F13: run the cheap second pass that produces follow-up suggestion
  /// chips for the latest reply. User-initiated (it costs a generation):
  /// the chat screen offers it after a reply completes. Failures are
  /// silent — suggestions are a nicety, never an error banner.
  Future<void> requestFollowUpSuggestions() async {
    if (_suggestingFollowUps || state.isGenerating) return;
    final messages = state.messages;
    if (messages.isEmpty) return;
    final last = messages.last;
    if (last.role != ChatRole.assistant ||
        last.isStreaming ||
        last.content.trim().isEmpty) {
      return;
    }
    if (_ref.read(serverModelsProvider).activeModel == null) return;
    _suggestingFollowUps = true;
    final cid = state.conversationId;
    final lastContent = last.content;
    try {
      final engine = _ref.read(engineProvider);
      final buffer = StringBuffer();
      final history = messages
          .map((m) => ChatMessage(role: m.role, content: m.content))
          .toList();
      await for (final event in engine.generate(
        ChatRequest(
          messages: buildFollowUpMessages(history),
          params: const GenerationParams(temperature: 0.5, maxTokens: 160),
        ),
      )) {
        if (event is ContentEvent) buffer.write(event.text);
      }
      if (!mounted ||
          state.conversationId != cid ||
          state.messages.isEmpty ||
          state.messages.last.content != lastContent) {
        return; // the conversation moved on while we were asking
      }
      state = state.copyWith(
        followUpSuggestions: parseFollowUpSuggestions(buffer.toString()),
      );
    } catch (_) {
      // Silent by design.
    } finally {
      _suggestingFollowUps = false;
    }
  }

  /// Drop the current follow-up suggestion chips (F13).
  void clearFollowUpSuggestions() {
    if (state.followUpSuggestions.isEmpty) return;
    state = state.copyWith(followUpSuggestions: const []);
  }

  /// Elapsed milliseconds for the in-flight generation, or null when no
  /// generation clock is running.
  int? _activeElapsedMs() {
    final started = _activeStartedAt;
    if (started == null) return null;
    final ms = DateTime.now().difference(started).inMilliseconds;
    return ms < 0 ? 0 : ms;
  }

  /// Backoff before the single automatic transient-error retry (F3).
  static const Duration transientRetryDelay = Duration(milliseconds: 800);

  /// Whether [error] looks like a transient transport failure worth one
  /// automatic retry (F3): the server could not be reached, timed out, or
  /// the stream dropped mid-reply. HTTP status errors and local
  /// configuration errors are not retried — they would fail identically.
  static bool isTransientGenerationError(Object error) {
    final message = error is InferenceException
        ? error.message
        : error.toString();
    return message.contains('Could not reach the server') ||
        message.contains('Timed out waiting for the server') ||
        message.contains('closed the stream before the reply finished') ||
        message.contains('stopped responding mid-reply');
  }

  /// Delete app-private copies of attachments that no longer belong to any
  /// visible message. Best effort: orphan cleanup must never break a chat.
  void _discardAttachmentsFor(Iterable<UiMessage> messages) {
    _discardAttachmentList([
      for (final message in messages) ...message.attachments,
    ]);
  }

  void _discardQueuedAttachments(Iterable<QueuedMessage> queued) {
    _discardAttachmentList([
      for (final message in queued) ...message.attachments,
    ]);
  }

  void _discardAttachmentList(Iterable<ChatAttachment> attachments) {
    final seen = <String>{};
    final service = _ref.read(attachmentServiceProvider);
    for (final attachment in attachments) {
      if (!seen.add(attachment.path)) continue;
      unawaited(service.deleteFile(attachment));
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
    if (state.queuedMessages.isNotEmpty) {
      _discardQueuedAttachments(state.queuedMessages);
    }
    _abandonInFlight();
    _stopLoopTimer();
    _loopUnchangedStreak = 0;
    _toolTurnsSinceReview = 0;
    _goalAutoTurns = 0;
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
    if (state.queuedMessages.isNotEmpty) {
      _discardQueuedAttachments(state.queuedMessages);
    }
    _abandonInFlight();
    _stopLoopTimer();
    _loopUnchangedStreak = 0;
    _toolTurnsSinceReview = 0;
    _goalAutoTurns = 0;
    state = ChatState(
      incognito: value,
      systemPrompt: _ref.read(systemProfilesProvider).active.prompt,
    );
  }

  /// Open an existing conversation from the DB.
  Future<void> loadConversation(int id, {bool clearPending = true}) async {
    final abandonedIncognito = state.incognito
        ? List<UiMessage>.of(state.messages)
        : null;
    final abandonedQueued = List<QueuedMessage>.of(state.queuedMessages);
    _abandonInFlight(clearPending: clearPending);
    final op = _opId;
    try {
      final db = _ref.read(chatDbProvider);
      final rows = await db.getMessages(id);
      final conversation = await db.getConversation(id);
      if (!mounted || op != _opId) return; // superseded while loading
      if (conversation == null) {
        state = state.copyWith(error: 'That conversation no longer exists.');
        return;
      }
      GenerationParams? loadedOverride;
      final rawOverride = conversation.paramsOverride;
      if (rawOverride != null && rawOverride.isNotEmpty) {
        try {
          final decoded = jsonDecode(rawOverride);
          if (decoded is Map) {
            loadedOverride = GenerationParams.fromJson(
              Map<String, dynamic>.from(decoded),
            );
          }
        } catch (_) {
          loadedOverride = null; // a corrupt override never blocks opening
        }
      }
      final service = _ref.read(attachmentServiceProvider);
      final loadedMessages = <UiMessage>[];
      for (final r in rows) {
        final role = ChatRoleWire.fromWire(r.role);
        loadedMessages.add(
          UiMessage(
            id: r.id,
            role: role,
            // Older builds could persist raw tool-call token markup after a
            // stopped/malformed generation; hide it when reopening a chat.
            content: role == ChatRole.assistant
                ? stripToolCallMarkup(r.content)
                : r.content,
            reasoning: r.reasoning ?? '',
            attachments: await service.resolveAttachments(
              ChatAttachment.listFromJson(r.attachments),
            ),
            toolCalls: McpToolTrace.listFromJson(r.toolCalls),
            promptTokens: r.promptTokens,
            completionTokens: r.completionTokens,
            elapsedMs: r.elapsedMs,
            createdAt: r.createdAt,
          ),
        );
      }
      final extras = await _ref.read(conversationExtrasProvider).read(id);
      if (!mounted || op != _opId) return;
      _goalAutoTurns = 0;
      state = ChatState(
        paramsOverride: loadedOverride,
        conversationId: id,
        messages: loadedMessages,
        goal: extras.hasGoal ? extras.goal : null,
        goalPaused: extras.goalPaused,
        loop: extras.loop != null ? SessionLoop.fromJson(extras.loop!) : null,
        todos: [
          for (final raw in extras.todos)
            if (AgentTodoItem.fromJson(raw) != null) AgentTodoItem.fromJson(raw)!,
        ],
        contextSummary: extras.hasSummary ? extras.summary : null,
        summaryMessageCount: extras.summaryMessageCount,
        systemPrompt:
            conversation.systemPrompt ??
            _ref.read(systemProfilesProvider).active.prompt,
      );
      _loopUnchangedStreak = 0;
      _toolTurnsSinceReview = 0;
      _ensureLoopTimer();
      if (abandonedIncognito != null) {
        _discardAttachmentsFor(abandonedIncognito);
      }
      if (abandonedQueued.isNotEmpty) {
        _discardQueuedAttachments(abandonedQueued);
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
    if (wasCurrent) {
      _abandonInFlight();
      if (state.queuedMessages.isNotEmpty) {
        _discardQueuedAttachments(state.queuedMessages);
      }
    }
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
  int _nextQueuedId = 1;

  Future<bool> send(
    String rawText, {
    List<ChatAttachment> attachments = const [],
    bool goalContinuation = false,
    MoaPreset? moaPresetOverride,
  }) async {
    final text = rawText.trim();
    if (text.isEmpty && attachments.isEmpty) {
      return false;
    }
    if (!goalContinuation) _goalAutoTurns = 0;

    // F7: while a reply is streaming, plain messages join the queue and
    // fire in order when the reply completes. Slash commands are NOT
    // queued — they act on the current conversation, so they are
    // rejected while generating and the caller keeps the draft.
    if (state.isGenerating) {
      if (attachments.isEmpty && text.startsWith('/')) {
        if (_isControlSlashCommand(text)) return _handleSlashCommand(text);
        return false;
      }
      state = state.copyWith(
        queuedMessages: [
          ...state.queuedMessages,
          QueuedMessage(
            id: _nextQueuedId++,
            text: text,
            attachments: attachments,
          ),
        ],
      );
      return true;
    }

    // Slash commands run locally and never reach the model or the HTTP API.
    if (attachments.isEmpty && text.startsWith('/')) {
      return _handleSlashCommand(text);
    }

    final active = _requireActiveModel();
    if (active == null) return false;

    // Claim the generation slot synchronously, before the first await, so
    // a second send in the same frame cannot start an overlapping request.
    final op = ++_opId;
    state = state.copyWith(
      isGenerating: true,
      clearError: true,
      followUpSuggestions: const [],
    );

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
                title: title.length <= 60
                    ? title
                    : '${title.substring(0, 60)}…',
                systemPrompt: state.systemPrompt.isEmpty
                    ? null
                    : state.systemPrompt,
                modelId: active.id,
                paramsOverride: state.paramsOverride == null
                    ? null
                    : jsonEncode(state.paramsOverride!.toJson()),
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
      createdAt: DateTime.now(),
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

    // Memory loads from secure storage asynchronously; wait for it before
    // building the system prompt so the first reply already sees saved facts.
    await _ref.read(assistantMemoryProvider.notifier).ready;
    if (!mounted || op != _opId) return true;

    // Near the context budget, summarize older turns with the model before
    // trimming so decisions/facts are not silently dropped.
    await _autoCompactIfNeeded(op);
    if (!mounted || op != _opId) return true;

    // Resolve MoA preset for this turn (one-shot override or active setting).
    final settings = _ref.read(settingsProvider);
    MoaPreset? moaPreset = moaPresetOverride;
    if (moaPreset == null) {
      final activeMoaId = settings.moaActivePresetId;
      if (activeMoaId != null && activeMoaId.isNotEmpty) {
        try {
          final presets = await _ref.read(moaPresetStoreProvider).list();
          for (final p in presets) {
            if (p.id == activeMoaId) moaPreset = p;
          }
        } catch (_) {}
      }
    }
    if (!mounted || op != _opId) return true;
    state = state.copyWith(clearMoaStatusNote: true);

    var history = _historyFrom(state.messages);

    // Hermes `@` context references (@url:, @note:, @skill:, @chat:). The
    // visible chat bubble keeps the original text; only the model request
    // gets the expanded `--- Attached Context ---` payload.
    String? contextWarning;
    final lastUserIdx = _lastUserMessageIndex(history);
    if (lastUserIdx >= 0 && attachments.isEmpty) {
      try {
        final expander = _buildContextExpander();
        final expansion = await expander.expand(history[lastUserIdx].content);
        if (!mounted || op != _opId) return true;
        if (expansion.refCount > 0 &&
            expansion.expandedMessage != history[lastUserIdx].content) {
          final next = [...history];
          next[lastUserIdx] = next[lastUserIdx].copyWith(
            content: expansion.expandedMessage,
          );
          history = next;
        }
        if (expansion.warnings.isNotEmpty) {
          contextWarning = expansion.warnings.first;
        }
      } catch (_) {}
    }

    // Mixture of Agents: fan out independent reference model calls in
    // parallel (no tools), then feed their perspectives to the aggregator.
    String? aggregatorModelOverride;
    if (moaPreset != null && moaPreset.referenceModelIds.isNotEmpty) {
      final moaResult = await _runMoaAdvisorFanOut(
        moaPreset,
        history: history,
        userPrompt: text,
        op: op,
      );
      if (!mounted || op != _opId) return true;
      if (moaResult.contextBlock.isNotEmpty) {
        final anchorIdx = _lastUserMessageIndex(history);
        if (anchorIdx >= 0) {
          final next = [...history];
          next[anchorIdx] = next[anchorIdx].copyWith(
            content: '${moaResult.contextBlock}\n\n---\n\nUser request:\n'
                '${next[anchorIdx].content}',
          );
          history = next;
        }
      }
      aggregatorModelOverride = moaPreset.aggregatorModelId;
      state = state.copyWith(moaStatusNote: moaResult.summaryNote);
    }
    if (contextWarning != null && mounted) {
      state = state.copyWith(agentNotice: 'Context note: $contextWarning');
    }
    // Placeholder assistant bubble that tokens stream into.
    state = state.copyWith(
      messages: [
        ...state.messages,
        const UiMessage(
          role: ChatRole.assistant,
          content: '',
          isStreaming: true,
        ),
      ],
    );

    await _runGeneration(
      op: op,
      cid: cid,
      history: history,
      query: text,
      modelOverride: aggregatorModelOverride,
    );
    return true;
  }

  /// Remove a queued message without sending it (F7). Its app-private
  /// attachment copies are deleted by default; callers that keep the
  /// attachments (editing the queue item back into the composer) pass
  /// [deleteAttachments] false.
  void removeQueuedMessage(int id, {bool deleteAttachments = true}) {
    final target = state.queuedMessages.where((q) => q.id == id).toList();
    if (target.isEmpty) return;
    if (deleteAttachments) {
      _discardAttachmentList(target.first.attachments);
    }
    state = state.copyWith(
      queuedMessages: state.queuedMessages.where((q) => q.id != id).toList(),
    );
  }

  /// Replace a queued message's text in place (F7).
  void updateQueuedMessage(int id, String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      removeQueuedMessage(id);
      return;
    }
    state = state.copyWith(
      queuedMessages: [
        for (final q in state.queuedMessages)
          q.id == id ? q.copyWith(text: trimmed) : q,
      ],
    );
  }

  /// Interrupt the in-flight reply and send a queued message now (F7):
  /// the partial reply is kept (normal stop semantics), the queued
  /// message leaves the queue and sends immediately.
  Future<void> sendQueuedNow(int id) async {
    final queued = state.queuedMessages.where((q) => q.id == id).toList();
    if (queued.isEmpty) return;
    final message = queued.first;
    removeQueuedMessage(id, deleteAttachments: false);
    if (state.isGenerating) stop();
    final accepted = await send(message.text, attachments: message.attachments);
    if (!accepted && mounted) _restoreQueuedMessage(message);
  }

  /// Fire the next queued message, if any (F7). Called when a generation
  /// finishes cleanly; a failed or stopped generation leaves the queue
  /// untouched so nothing fires into a broken state unnoticed.
  void _drainQueue() {
    if (!mounted || state.isGenerating || state.queuedMessages.isEmpty) {
      return;
    }
    final next = state.queuedMessages.first;
    state = state.copyWith(
      queuedMessages: state.queuedMessages.skip(1).toList(),
    );
    unawaited(() async {
      final accepted = await send(next.text, attachments: next.attachments);
      // A send can still be rejected (no active model, DB failure). Put the
      // message back at the head instead of silently dropping the user's text.
      if (!accepted && mounted) _restoreQueuedMessage(next);
    }());
  }

  void _restoreQueuedMessage(QueuedMessage message) {
    if (state.queuedMessages.any((q) => q.id == message.id)) return;
    state = state.copyWith(queuedMessages: [message, ...state.queuedMessages]);
  }

  /// Regenerate the most recent assistant reply (optionally re-running web
  /// search when enabled). The old reply is removed from state and the DB
  /// and replaced by a fresh streamed response, without duplicating the
  /// user's message.
  Future<bool> regenerate() async {
    if (state.isGenerating) return false;
    final active = _requireActiveModel();
    if (active == null) return false;
    final cid = state.conversationId;
    if (cid == null) return false;
    final lastUser = state.messages.lastIndexWhere(
      (m) => m.role == ChatRole.user,
    );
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

    final hasAssistantReply =
        previous.length > lastUser + 1 &&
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
    // Incognito conversations live only in memory (cid -1): nothing to delete.
    if (!state.incognito) {
      try {
        final db = _ref.read(chatDbProvider);
        if (hasAssistantReply) await db.deleteLastAssistantMessage(cid);
        await db.touchConversation(cid, modelId: active.id);
      } catch (_) {
        // Non-fatal: the visible conversation still regenerates; the old row
        // may linger in history if the DB delete failed.
      }
    }

    await _ref.read(assistantMemoryProvider.notifier).ready;
    if (!mounted || op != _opId) return true;
    final history = _historyFrom(kept);
    state = state.copyWith(
      messages: [
        ...kept,
        const UiMessage(
          role: ChatRole.assistant,
          content: '',
          isStreaming: true,
        ),
      ],
    );

    await _runGeneration(op: op, cid: cid, history: history, query: query);
    return true;
  }

  /// Continue from a partial reply left behind by a dropped stream or a
  /// stop (F3). The partial is sent back as an assistant prefill and the
  /// new tokens append to it; the combined reply replaces the partial's
  /// DB row, so history ends up with one whole message, not two halves.
  Future<bool> continueFromPartial() async {
    if (state.isGenerating) return false;
    if (state.messages.isEmpty) return false;
    final last = state.messages.last;
    if (last.role != ChatRole.assistant ||
        last.content.isEmpty ||
        last.isStreaming) {
      return false;
    }
    final active = _requireActiveModel();
    if (active == null) return false;
    final cid = state.conversationId;
    if (cid == null) return false;
    final partial = last.content;

    final op = ++_opId;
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

    // Remove the partial's row now; the combined reply is persisted when
    // the continuation finishes (same pattern as regenerate). Incognito
    // conversations (cid -1) live only in memory: nothing to delete.
    if (!state.incognito) {
      try {
        final db = _ref.read(chatDbProvider);
        await db.deleteLastAssistantMessage(cid);
        await db.touchConversation(cid, modelId: active.id);
      } catch (_) {
        // Non-fatal: the continuation still runs; a failed delete may
        // leave the partial row behind in history.
      }
    }

    await _ref.read(assistantMemoryProvider.notifier).ready;
    if (!mounted || op != _opId) return true;
    final base = _historyFrom(previous.sublist(0, previous.length - 1));
    final history = <ChatMessage>[
      ...base,
      ChatMessage(role: ChatRole.assistant, content: partial),
    ];
    state = state.copyWith(
      messages: [
        ...previous.sublist(0, previous.length - 1),
        UiMessage(
          role: ChatRole.assistant,
          content: partial,
          reasoning: last.reasoning,
          isStreaming: true,
          toolCalls: last.toolCalls,
          createdAt: last.createdAt,
        ),
      ],
    );

    await _runGeneration(
      op: op,
      cid: cid,
      history: history,
      query: '',
      prefix: partial,
    );
    return true;
  }

  /// Regenerate from an earlier user message, dropping every later message
  /// first. Reuses the edit/resend path so DB truncation stays consistent.
  Future<bool> regenerateFrom(int index) {
    if (index < 0 || index >= state.messages.length) return Future.value(false);
    final target = state.messages[index];
    if (target.role != ChatRole.user ||
        (target.id == null && !state.incognito)) {
      return Future.value(false);
    }
    return editAndResend(index, target.content);
  }

  /// Edit a previously sent user message and regenerate from that point,
  /// dropping every later message in the conversation (like the edit
  /// affordance in mainstream chat apps). Works even while the edited
  /// message is not the most recent one.
  Future<bool> editAndResend(int index, String rawText) async {
    if (state.isGenerating) return false;
    final text = rawText.trim();
    if (index < 0 || index >= state.messages.length) return false;
    final target = state.messages[index];
    // Persisted messages carry a DB id; incognito messages exist only in
    // memory (id == null) and are edited purely in state.
    if (target.role != ChatRole.user) return false;
    if (target.id == null && !state.incognito) return false;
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
    // Incognito skips them entirely: the truncation is state-only there.
    if (!state.incognito) {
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
    }
    // Messages after the edited one were removed above; drop their
    // app-private attachment copies too instead of leaking them.
    _discardAttachmentsFor(previous.skip(index + 1));
    if (!mounted || op != _opId) return true;

    await _ref.read(assistantMemoryProvider.notifier).ready;
    if (!mounted || op != _opId) return true;
    final history = _historyFrom(kept);
    state = state.copyWith(
      messages: [
        ...kept,
        const UiMessage(
          role: ChatRole.assistant,
          content: '',
          isStreaming: true,
        ),
      ],
    );

    await _runGeneration(op: op, cid: cid, history: history, query: text);
    return true;
  }

  // -------------------------------------------------------------------------
  // Slash commands (handled locally, never sent to the model)
  // -------------------------------------------------------------------------

  static const String _slashHelp = '''Available commands:

- /help — show this list
- /new — start a fresh chat (also /reset)
- /retry — regenerate the last reply
- /model [name] — show the active model or switch to a matching one
- /profile [name] — show profiles or switch the active system prompt
- /usage — show this chat's approximate context size
- /goal [text | clear] — set, show, or clear a persistent goal; the model auto-continues until a judge marks it done
- /compact [clear] — summarize older turns into durable context; /compact clear removes the summary
- /memory — show persistent memory and user profile
- /remember <fact> — save a durable fact to memory
- /forget <text> — remove the memory entry containing that text
- /user <fact> — save a fact about you to the user profile

Commands run on this device only./loop <interval> <prompt> — run a prompt on a timer or self-paced loop in this chat
/loop pause|resume|stop — control the active session loop
/moa <prompt> — one-shot Mixture of Agents fan-out using your default preset
/refine — review this session for memory facts and skill updates to save
''';

  Future<bool> _handleSlashCommand(String text) async {
    final match = RegExp(r'^/([A-Za-z][A-Za-z0-9_-]*)(?:\s+([\s\S]*))?$')
        .firstMatch(text);
    if (match == null) {
      return _replyLocally(
        text,
        'Commands look like /help. Type /help to see what is available.',
      );
    }
    final command = match.group(1)!.toLowerCase();
    final args = (match.group(2) ?? '').trim();
    switch (command) {
      case 'help':
        return _replyLocally(text, _slashHelp);
      case 'new':
      case 'reset':
        newConversation();
        return true;
      case 'retry':
        if (state.conversationId == null || state.messages.isEmpty) {
          return _replyLocally(text, 'Nothing to retry yet.');
        }
        await regenerate();
        return true;
      case 'model':
        return _modelCommand(text, args);
      case 'profile':
      case 'personality':
        return _profileCommand(text, args);
      case 'usage':
        return _usageCommand(text);
      case 'loop':
        return _loopCommand(text, args);
      case 'heartbeat':
        return _loopCommand(text, args, fromHeartbeat: true);
      case 'moa':
        return _moaCommand(text, args);
      case 'refine':
        return requestLearningReview(
          focus: args,
          commandText: text,
        );
      case 'goal':
        return _goalCommand(text, args);
      case 'compact':
        return _compactCommand(text, args);
      case 'memory':
        return _memoryCommand(text);
      case 'remember':
        return _rememberCommand(text, args);
      case 'forget':
        return _forgetCommand(text, args);
      case 'user':
        return _userCommand(text, args);
      default:
        return _replyLocally(
          text,
          'Unknown command /$command. Type /help to see available commands.',
        );
    }
  }

  Future<bool> _modelCommand(String command, String args) async {
    final models = _ref.read(serverModelsProvider);
    final active = models.activeModel;
    if (args.isEmpty) {
      if (models.models.isEmpty) {
        return _replyLocally(
          command,
          'No server models are listed yet. Open the Models tab to refresh.',
        );
      }
      final lines = models.models
          .take(25)
          .map((m) => '- ${m.id}${m.id == active?.id ? ' (active)' : ''}')
          .join('\n');
      final more = models.models.length > 25
          ? '\n\n…and ${models.models.length - 25} more.'
          : '';
      return _replyLocally(
        command,
        'Active model: ${active?.id ?? 'none'}\n\nAvailable models:\n\n'
        '$lines$more\n\nUse /model <name> to switch.',
      );
    }
    if (active?.id.toLowerCase() == args.toLowerCase()) {
      return _replyLocally(command, 'Already using ${active!.id}.');
    }
    final needle = args.toLowerCase();
    var matches = models.models
        .where((m) => m.id.toLowerCase() == needle)
        .toList(growable: false);
    if (matches.isEmpty) {
      matches = models.models
          .where((m) => m.id.toLowerCase().contains(needle))
          .toList(growable: false);
    }
    if (matches.isEmpty) {
      return _replyLocally(
        command,
        'No model matched "$args". Tap the model chip or run /model to see '
        'the available models.',
      );
    }
    try {
      await _ref.read(serverModelsProvider.notifier).select(matches.first);
    } catch (e) {
      return _replyLocally(
        command,
        'Could not switch to ${matches.first.id}: $e',
      );
    }
    return _replyLocally(command, 'Switched model to ${matches.first.id}.');
  }

  Future<bool> _profileCommand(String command, String args) async {
    final profiles = _ref.read(systemProfilesProvider);
    if (args.isEmpty) {
      final lines = profiles.profiles
          .map(
            (p) => '- ${p.name}${p.id == profiles.activeId ? ' (active)' : ''}',
          )
          .join('\n');
      return _replyLocally(
        command,
        'Active profile: ${profiles.active.name}\n\n$lines\n\n'
        'Use /profile <name> to switch.',
      );
    }
    final needle = args.toLowerCase();
    var matches = profiles.profiles
        .where(
          (p) => p.id.toLowerCase() == needle || p.name.toLowerCase() == needle,
        )
        .toList(growable: false);
    if (matches.isEmpty) {
      matches = profiles.profiles
          .where((p) => p.name.toLowerCase().contains(needle))
          .toList(growable: false);
    }
    if (matches.isEmpty) {
      final names = profiles.profiles.map((p) => p.name).join(', ');
      return _replyLocally(
        command,
        'No profile matched "$args". Available profiles: $names.',
      );
    }
    final profile = matches.first;
    await _ref.read(systemProfilesProvider.notifier).setActive(profile.id);
    setSystemPrompt(profile.prompt);
    return _replyLocally(command, 'Switched profile to ${profile.name}.');
  }

  Future<bool> _goalCommand(String command, String args) async {
    final text = args.trim();
    if (text.isEmpty) {
      return _goalStatusReply(command);
    }
    if (text.startsWith('-- ')) {
      final literal = text.substring(3).trim();
      if (literal.isEmpty) {
        return _replyLocally(command, 'Goal text cannot be empty after `--`.');
      }
      return _setGoalText(command, literal);
    }
    final lower = text.toLowerCase();
    if (lower == 'status' || lower == 'show') {
      return _goalStatusReply(command);
    }
    if (lower == 'pause') {
      if ((state.goal ?? '').trim().isEmpty) {
        return _replyLocally(
          command,
          'No active goal to pause. Use /goal <text> to set one.',
        );
      }
      state = state.copyWith(goalPaused: true);
      await _persistGoalNow();
      return _replyLocally(
        command,
        'Goal paused. Auto turns stop until /goal resume.',
      );
    }
    if (lower == 'resume' || lower == 'unpause') {
      if ((state.goal ?? '').trim().isEmpty) {
        return _replyLocally(
          command,
          'No paused goal to resume. Use /goal <text> to set one.',
        );
      }
      _goalAutoTurns = 0;
      state = state.copyWith(goalPaused: false, clearAgentNotice: true);
      await _persistGoalNow();
      final goalCopy = state.goal;
      final ok = await _replyLocally(command, 'Goal resumed: $goalCopy');
      if (mounted) {
        Future.microtask(() => _maybeContinueGoal(_opId));
      }
      return ok;
    }
    if (lower == 'clear' ||
        lower == 'stop' ||
        lower == 'off' ||
        lower == 'done') {
      _goalAutoTurns = 0;
      state = state.copyWith(clearGoal: true, clearAgentNotice: true);
      await _persistGoalNow();
      return _replyLocally(command, 'Goal cleared.');
    }
    return _setGoalText(command, text);
  }

  Future<void> _persistGoalNow() async {
    final cid = state.conversationId;
    if (cid != null && cid >= 0 && !state.incognito) {
      await _ref
          .read(conversationExtrasProvider)
          .writeGoal(cid, state.goal, paused: state.goalPaused);
    }
  }

  bool _isControlSlashCommand(String text) {
    final words = text.trim().toLowerCase().split(RegExp(r'\s+'));
    if (words.isEmpty) return false;
    if (words.first == '/loop' || words.first == '/heartbeat') {
      return words.length > 1 &&
          (words[1] == 'stop' || words[1] == 'off' || words[1] == 'pause');
    }
    if (words.first == '/goal') {
      return words.length > 1 &&
          (words[1] == 'pause' || words[1] == 'clear' || words[1] == 'stop');
    }
    return false;
  }

  Future<bool> _compactCommand(String command, String args) async {
    final lower = args.trim().toLowerCase();
    final cid = state.conversationId;
    if (lower == 'clear') {
      state = state.copyWith(clearContextSummary: true);
      if (cid != null && cid >= 0) {
        await _ref.read(conversationExtrasProvider).writeSummary(cid, null);
      }
      return _replyLocally(command, 'Compacted context summary cleared.');
    }
    final messages = state.messages
        .where((m) => !m.isStreaming && m.content.trim().isNotEmpty)
        .toList(growable: false);
    if (messages.length < 4) {
      return _replyLocally(
        command,
        'Need at least 4 non-empty messages before compacting. Keep chatting '
        'first, then run /compact again.',
      );
    }
    final active = _requireActiveModel();
    if (active == null) return true;
    final older = messages.sublist(0, messages.length - 2);
    final op = ++_opId;
    state = state.copyWith(isGenerating: true, clearError: true);
    try {
      final summary = await _summarizeConversation(older);
      if (!mounted || op != _opId) return true;
      state = state.copyWith(
        contextSummary: summary,
        summaryMessageCount: older.length,
        isGenerating: false,
      );
      final convId = state.conversationId;
      if (convId != null && convId >= 0) {
        await _ref
            .read(conversationExtrasProvider)
            .writeSummary(convId, summary, messageCount: older.length);
      }
      if (!mounted) return true;
      return await _replyLocally(
        command,
        'Compacted ${older.length} older messages into a ${summary.length}-'
        'character context summary. Future prompts carry the summary while '
        'the full transcript stays saved. Use /compact clear to remove it.',
      );
    } catch (e) {
      if (mounted && op == _opId) {
        state = state.copyWith(
          isGenerating: false,
          error: 'Could not compact the conversation: $e',
        );
      }
      return true;
    }
  }

  Future<String> _summarizeConversation(List<UiMessage> messages) async {
    final buffer = StringBuffer();
    final prior = state.contextSummary?.trim();
    if (prior != null && prior.isNotEmpty) {
      buffer.writeln(
        'Previous summary:\n${prior.length > 2000 ? prior.substring(0, 2000) : prior}\n',
      );
    }
    var used = 0;
    for (final message in messages) {
      final role = message.role == ChatRole.user ? 'User' : 'Assistant';
      final raw = message.content.trim();
      if (raw.isEmpty) continue;
      final clipped = raw.length > 1200 ? '${raw.substring(0, 1200)}…' : raw;
      final line = '$role: $clipped';
      if (used + line.length > 12000) break;
      buffer.writeln(line);
      used += line.length;
    }
    final engine = _ref.read(engineProvider);
    final raw = await _collectReflection(
      engine,
      ChatRequest(
        messages: [
          const ChatMessage(
            role: ChatRole.system,
            content:
                'You compact a long conversation into a durable summary for '
                'future context. Preserve the user goals, decisions, facts, '
                'constraints, names, file paths, numbers, and open tasks. '
                'Drop small talk. Write concise bullet points in at most 220 '
                'words. Do not answer the conversation; only summarize it.',
          ),
          ChatMessage(role: ChatRole.user, content: buffer.toString().trim()),
        ],
        params: const GenerationParams(temperature: 0.2, maxTokens: 450),
      ),
      const Duration(seconds: 60),
    );
    final summary = raw.trim();
    if (summary.isEmpty) {
      throw const InferenceException('The model returned an empty summary.');
    }
    return summary.length > 4000 ? summary.substring(0, 4000) : summary;
  }

  Future<void> _autoCompactIfNeeded(int op) async {
    final settings = _ref.read(settingsProvider);
    if (!settings.contextCompaction) return;
    final messages = state.messages
        .where((m) => !m.isStreaming && m.content.trim().isNotEmpty)
        .toList(growable: false);
    if (messages.length < 10) return;
    if (state.contextSummary != null &&
        messages.length - state.summaryMessageCount < 8) {
      return;
    }
    var estimated = 0;
    for (final message in messages) {
      estimated += estimateMessageTokens(
        ChatMessage(role: message.role, content: message.content),
      );
    }
    if (estimated <= (historyTokenBudget * 0.75).round()) return;
    final older = messages.sublist(0, messages.length - 4);
    if (older.length < 4) return;
    try {
      final summary = await _summarizeConversation(older);
      if (!mounted || op != _opId) return;
      state = state.copyWith(
        contextSummary: summary,
        summaryMessageCount: older.length,
      );
      final convId = state.conversationId;
      if (convId != null && convId >= 0) {
        await _ref
            .read(conversationExtrasProvider)
            .writeSummary(convId, summary, messageCount: older.length);
      }
    } catch (_) {
      // Auto-compaction is best effort; trimming still keeps the request valid.
    }
  }

  Future<String> _judgeGoal(String goal) async {
    final turns = state.messages
        .where((m) => !m.isStreaming && m.content.trim().isNotEmpty)
        .toList(growable: false);
    final recent = turns.length > 10 ? turns.sublist(turns.length - 10) : turns;
    final transcript = recent
        .map((m) {
          final role = m.role == ChatRole.user ? 'User' : 'Assistant';
          final text = m.content.trim();
          return '$role: ${text.length > 1200 ? '${text.substring(0, 1200)}…' : text}';
        })
        .join('\n\n');
    final engine = _ref.read(engineProvider);
    final raw = await _collectReflection(
      engine,
      ChatRequest(
        messages: [
          const ChatMessage(
            role: ChatRole.system,
            content:
                'You are a strict completion judge for an autonomous goal. '
                'Based only on the recent conversation, decide whether the '
                'goal is fully achieved. Reply with exactly one word: DONE if '
                'the goal is complete, or CONTINUE if meaningful work remains. '
                'If unsure, reply CONTINUE.',
          ),
          ChatMessage(
            role: ChatRole.user,
            content: 'Goal:\n$goal\n\nRecent conversation:\n$transcript',
          ),
        ],
        params: const GenerationParams(temperature: 0, maxTokens: 16),
      ),
      const Duration(seconds: 20),
    );
    final upper = raw.toUpperCase();
    if (RegExp(r'\bDONE\b').hasMatch(upper)) return 'done';
    if (RegExp(r'\bCONTINUE\b').hasMatch(upper)) return 'continue';
    return 'stop';
  }

  Future<void> _maybeContinueGoal(int op) async {
    if (!mounted || op != _opId || state.isGenerating) return;
    if (state.goalPaused) return;
    if (state.loop != null && !state.loop!.paused) return;
    final goal = state.goal?.trim();
    if (goal == null || goal.isEmpty) return;
    if (state.queuedMessages.isNotEmpty) return;
    if (_goalAutoTurns >= maxGoalAutoTurns) {
      state = state.copyWith(
        goalPaused: true,
        error:
            'Goal paused after $maxGoalAutoTurns automatic turns. Send a '
            'message or run /goal resume to continue.',
      );
      await _persistGoalNow();
      return;
    }
    String verdict;
    try {
      verdict = await _judgeGoal(goal);
    } catch (_) {
      return;
    }
    if (!mounted || op != _opId) return;
    if (verdict == 'done') {
      _goalAutoTurns = 0;
      state = state.copyWith(
        clearGoal: true,
        agentNotice: 'Goal achieved — automatic loop cleared.',
      );
      final cid = state.conversationId;
      if (cid != null && cid >= 0) {
        await _ref.read(conversationExtrasProvider).writeGoal(cid, null);
      }
      return;
    }
    if (verdict != 'continue') return;
    _goalAutoTurns++;
    await send(
      '[Continuing toward your goal]\nGoal: $goal\nContinue working toward '
      'this goal. Use tools when useful, then report progress.',
      goalContinuation: true,
    );
  }

  static const Set<String> _notebookToolNames = {
    'jot_note',
    'read_notes',
    'list_notes',
    'search_notes',
    'load_skill',
    'save_skill',
    'skill_manage',
    'add_reminder',
    'complete_reminder',
    'snooze_reminder',
    'remove_reminder',
  };

  Future<bool> runRoutineNow(Routine routine) async {
    if (state.isGenerating || state.incognito) return false;
    final active = _ref.read(serverModelsProvider).activeModel;
    if (active == null) return false;
    final settings = _ref.read(settingsProvider);
    await _ref.read(assistantMemoryProvider.notifier).ready;
    final profile = _ref.read(systemProfilesProvider).active.prompt.trim();
    final memoryPrompt = settings.memoryEnabled
        ? buildAssistantMemoryPrompt(_ref.read(assistantMemoryProvider))
        : '';
    final system = [
      if (profile.isNotEmpty) profile,
      if (memoryPrompt.isNotEmpty) memoryPrompt,
      if (settings.timeToolEnabled) formatTimeToolContext(DateTime.now()),
      'This is a scheduled routine run. Complete the prompt directly and '
          'return the useful result for the user.',
    ].join('\n\n');
    final engine = _ref.read(engineProvider);
    try {
      await engine.loadModel(active.toModelInfo());
      final reply = (await _collectReflection(
        engine,
        ChatRequest(
          messages: [
            ChatMessage(role: ChatRole.system, content: system),
            ChatMessage(role: ChatRole.user, content: routine.prompt),
          ],
          params: const GenerationParams(temperature: 0.4, maxTokens: 1200),
        ),
        const Duration(seconds: 150),
      )).trim();
      if (reply.isEmpty) return false;
      final db = _ref.read(chatDbProvider);
      final cid = await db.insertConversation(
        title: 'Routine: ${routine.title}',
        systemPrompt: profile.isEmpty ? null : profile,
        modelId: active.id,
      );
      await db.insertMessage(
        conversationId: cid,
        role: ChatRole.user.wireName,
        content: routine.prompt,
      );
      await db.insertMessage(
        conversationId: cid,
        role: ChatRole.assistant.wireName,
        content: reply,
      );
      await db.touchConversation(cid);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> _usageCommand(String command) async {
    final messages = state.messages
        .where((m) => !m.isStreaming && m.content.trim().isNotEmpty)
        .toList(growable: false);
    final textChars = messages.fold<int>(0, (sum, m) => sum + m.content.length);
    final systemChars = _effectiveSystemPrompt().length;
    final totalChars = textChars + systemChars;
    final approxTokens = (totalChars / 4).ceil();
    final active = _ref.read(serverModelsProvider).activeModel;
    final fillPercent = (approxTokens / historyTokenBudget * 100).round().clamp(
      0,
      999,
    );
    final trimmedNote = state.trimmedMessageCount > 0
        ? '\n- Older messages trimmed to fit: ${state.trimmedMessageCount} '
              '(the full history is still saved on this device)'
        : '';
    return _replyLocally(
      command,
      '- Model: ${active?.id ?? 'none'}\n'
      '- Messages: ${messages.length}\n'
      '- Approximate context: $totalChars characters (~$approxTokens tokens, '
      '~$fillPercent% of the $historyTokenBudget-token send budget)'
      '$trimmedNote\n\n'
      'System prompt, photos and attachments are estimated separately by the '
      'server. This is an estimate, not the server tokenizer.',
    );
  }

  Future<bool> _memoryCommand(String command) async {
    await _ref.read(assistantMemoryProvider.notifier).ready;
    final settings = _ref.read(settingsProvider);
    final memory = _ref.read(assistantMemoryProvider);
    final prefix = settings.memoryEnabled
        ? ''
        : 'Persistent memory is off in Settings → Assistant tools.\n\n';
    return _replyLocally(command, '$prefix${formatMemoryBlock(memory)}');
  }

  Future<bool> _rememberCommand(String command, String args) async {
    if (args.isEmpty) {
      return _replyLocally(
        command,
        'Usage: /remember <fact to keep across chats>\n\n'
        'Use /user <fact> to save something about yourself.',
      );
    }
    if (!_ref.read(settingsProvider).memoryEnabled) {
      return _replyLocally(
        command,
        'Persistent memory is off. Turn it on in Settings → Assistant tools.',
      );
    }
    try {
      await _ref
          .read(assistantMemoryProvider.notifier)
          .addEntry(MemoryTarget.memory, args);
    } on MemoryException catch (e) {
      return _replyLocally(command, e.message);
    }
    final used = _ref.read(assistantMemoryProvider).memory.length;
    return _replyLocally(
      command,
      'Saved to memory ($used/$memoryCharLimit characters).',
    );
  }

  Future<bool> _forgetCommand(String command, String args) async {
    if (args.isEmpty) {
      return _replyLocally(
        command,
        'Usage: /forget <text in a memory entry to remove>\n\n'
        'Use /memory to see what is saved.',
      );
    }
    try {
      await _ref
          .read(assistantMemoryProvider.notifier)
          .removeEntry(MemoryTarget.memory, args);
    } on MemoryException catch (e) {
      return _replyLocally(command, e.message);
    }
    return _replyLocally(command, 'Removed matching text from memory.');
  }

  Future<bool> _userCommand(String command, String args) async {
    if (args.isEmpty) {
      return _replyLocally(
        command,
        'Usage: /user <fact about you to keep across chats>',
      );
    }
    if (!_ref.read(settingsProvider).memoryEnabled) {
      return _replyLocally(
        command,
        'Persistent memory is off. Turn it on in Settings → Assistant tools.',
      );
    }
    try {
      await _ref
          .read(assistantMemoryProvider.notifier)
          .addEntry(MemoryTarget.user, args);
    } on MemoryException catch (e) {
      return _replyLocally(command, e.message);
    }
    final used = _ref.read(assistantMemoryProvider).userProfile.length;
    return _replyLocally(
      command,
      'Saved to user profile ($used/$userProfileCharLimit characters).',
    );
  }

  Future<bool> _replyLocally(String command, String reply) async {
    if (!mounted) return false;
    final op = ++_opId;
    final incognito = state.incognito;
    final db = _ref.read(chatDbProvider);
    var conversationId = state.conversationId;
    int? userMessageId;
    int? replyId;
    try {
      if (conversationId == null) {
        if (incognito) {
          conversationId = -1;
        } else {
          final clean = command.replaceAll(RegExp(r'\s+'), ' ').trim();
          final title =
              clean.length <= 60 ? clean : '${clean.substring(0, 60)}…';
          conversationId = await db.insertConversation(
            title: title.isEmpty ? 'Command' : title,
            systemPrompt:
                state.systemPrompt.isEmpty ? null : state.systemPrompt,
          );
        }
      }
      if (!incognito) {
        userMessageId = await db.insertMessage(
          conversationId: conversationId,
          role: ChatRole.user.wireName,
          content: command,
        );
        replyId = await db.insertMessage(
          conversationId: conversationId,
          role: ChatRole.assistant.wireName,
          content: reply,
        );
        await db.touchConversation(conversationId);
      }
    } catch (e) {
      if (mounted && op == _opId) {
        state = state.copyWith(error: 'Could not save the command: $e');
      }
      return true;
    }
    if (!mounted || op != _opId) return true;
    state = state.copyWith(
      conversationId: conversationId,
      messages: [
        ...state.messages,
        UiMessage(
          id: userMessageId,
          role: ChatRole.user,
          content: command,
        ),
        UiMessage(
          id: replyId,
          role: ChatRole.assistant,
          content: reply,
        ),
      ],
    );
    return true;
  }

  Future<String> _executeMemoryTool(Map<String, dynamic> arguments) async {
    final settings = _ref.read(settingsProvider);
    if (!settings.memoryEnabled || state.incognito) {
      throw const BuiltinToolException(
        'Persistent memory is turned off for this chat.',
      );
    }
    final controller = _ref.read(assistantMemoryProvider.notifier);
    await controller.ready;
    final action = (arguments['action'] ?? '').toString().trim().toLowerCase();
    final targetRaw =
        (arguments['target'] ?? 'memory').toString().trim().toLowerCase();
    final MemoryTarget target;
    if (targetRaw == 'memory') {
      target = MemoryTarget.memory;
    } else if (targetRaw == 'user') {
      target = MemoryTarget.user;
    } else {
      throw BuiltinToolException(
        'Unknown memory target "$targetRaw". Use "memory" or "user".',
      );
    }
    final content = (arguments['content'] ?? '').toString();
    final oldText = (arguments['old_text'] ?? '').toString();
    try {
      switch (action) {
        case 'view':
          return formatMemoryBlock(controller.state);
        case 'add':
          await controller.addEntry(target, content);
          break;
        case 'patch':
          await controller.patchEntry(target, oldText, content);
          break;
        case 'remove':
          await controller.removeEntry(target, oldText);
          break;
        default:
          throw BuiltinToolException(
            'Unknown memory action "$action". Use view, add, patch, or remove.',
          );
      }
    } on MemoryException catch (e) {
      throw BuiltinToolException(e.message);
    }
    final memory = controller.state;
    final isUser = target == MemoryTarget.user;
    final used = isUser ? memory.userProfile.length : memory.memory.length;
    final limit = isUser ? userProfileCharLimit : memoryCharLimit;
    return 'Memory updated (${isUser ? 'user profile' : 'memory'}: '
        '$used/$limit characters).';
  }

  bool _isNotebookToolName(String name) => _notebookToolNames.contains(name);

  /// Runs the local Markdown notebook + on-demand skill tools.
  Future<String> _executeNotebookTool(
    String name,
    Map<String, dynamic> arguments,
  ) async {
    final settings = _ref.read(settingsProvider);
    if (!settings.notebookEnabled || state.incognito) {
      throw const BuiltinToolException(
        'Notes and skills are turned off for this chat.',
      );
    }
    final service = _ref.read(notebookServiceProvider);
    try {
      switch (name) {
        case 'jot_note':
          final result = await service.appendNote(
            (arguments['text'] ?? '').toString(),
            date: arguments['date']?.toString(),
          );
          return 'Saved note entry in ${result.file}: ${result.entry}';
        case 'read_notes':
          final target = (arguments['target'] ?? 'today').toString().trim();
          final targetLower = target.toLowerCase();
          if (targetLower == 'reminders' || targetLower == 'reminders.md') {
            final content = await service.readRemindersDocument();
            if (content.trim().isEmpty) {
              return 'REMINDERS.md does not exist yet or is empty.';
            }
            return 'Contents of REMINDERS.md:\n\n${content.trim()}';
          }
          final doc = await service.readNote(target);
          if (doc.isEmpty) {
            return '${doc.file} does not exist yet or is empty.';
          }
          return 'Contents of ${doc.file}:\n\n${doc.content.trim()}';
        case 'list_notes':
          final rawLimit = arguments['limit'];
          final limit = rawLimit is num
              ? rawLimit.toInt()
              : int.tryParse(rawLimit?.toString() ?? '') ?? 14;
          final notes = await service.listNotes(limit: limit);
          if (notes.isEmpty) return 'No saved daily notes yet.';
          final buffer = StringBuffer('Recent daily notes (newest first):\n');
          for (final note in notes) {
            final preview = note.preview.isEmpty ? '(empty)' : note.preview;
            buffer.writeln('- ${note.file}: $preview');
          }
          return buffer.toString().trim();
        case 'search_notes':
          final query = (arguments['query'] ?? '').toString();
          if (query.trim().isEmpty) {
            throw const BuiltinToolException(
              'search_notes needs a query string.',
            );
          }
          final rawLimit = arguments['limit'];
          final limit = rawLimit is num
              ? rawLimit.toInt()
              : int.tryParse(rawLimit?.toString() ?? '') ?? 30;
          final matches = await service.searchNotes(query, limit: limit);
          if (matches.isEmpty) {
            return 'No notebook notes or skills matched "$query".';
          }
          final buffer = StringBuffer('Notebook matches for "$query":\n');
          for (final match in matches) {
            if (match.line > 0) {
              buffer.writeln('- ${match.file}:${match.line}: ${match.text}');
            } else {
              buffer.writeln('- ${match.file}: ${match.text}');
            }
          }
          return buffer.toString().trim();
        case 'load_skill':
          final requested = (arguments['name'] ?? '').toString().trim();
          if (requested.isEmpty) {
            throw const BuiltinToolException('load_skill needs a skill name.');
          }
          final skill = await service.loadSkill(requested);
          if (skill == null) {
            final skills = await service.listSkills();
            final names = skills.map((skill) => skill.name).join(', ');
            return names.isEmpty
                ? 'No skills are saved yet.'
                : 'Skill "$requested" was not found. Available skills: $names.';
          }
          await service.recordSkillUse(skill.slug);
          return '# Skill: ${skill.name}\n\n${skill.body}';
        case 'save_skill':
          final name = (arguments['name'] ?? '').toString().trim();
          final description = (arguments['description'] ?? '')
              .toString()
              .trim();
          final instructions = (arguments['instructions'] ?? '')
              .toString()
              .trim();
          if (name.isEmpty || description.isEmpty || instructions.isEmpty) {
            throw const BuiltinToolException(
              'save_skill needs a name, description, and instructions.',
            );
          }
          final overwrite = arguments['overwrite'] == true;
          final existing = await service.loadSkill(name);
          if (existing != null && !overwrite) {
            return 'Skill "${existing.name}" already exists. Pass '
                'overwrite=true to replace it with the updated instructions.';
          }
          final saved = await service.saveSkill(
            slug: existing?.slug,
            name: name,
            description: description,
            body: instructions,
          );
          return 'Saved skill "${saved.name}" (${saved.slug}) with '
              '${saved.body.length} characters of instructions. It is '
              'available in the Skills catalog from the next request.';
        case 'add_reminder':
          final task = (arguments['task'] ?? '').toString().trim();
          if (task.isEmpty) {
            throw const BuiltinToolException('add_reminder needs a task.');
          }
          final saved = await service.appendReminder(
            task,
            due: arguments['due']?.toString(),
          );
          return 'Added reminder to ${saved.file}: ${saved.entry}';
        case 'complete_reminder':
          final query = (arguments['query'] ?? '').toString().trim();
          if (query.isEmpty) {
            throw const BuiltinToolException(
              'complete_reminder needs a reminder query.',
            );
          }
          final rawDone = arguments['done'];
          final done = rawDone is bool
              ? rawDone
              : rawDone?.toString().toLowerCase() != 'false';
          final result = await service.setReminderCompleted(query, done: done);
          switch (result.status) {
            case ReminderMutationStatus.notFound:
              return 'No reminder matching "$query" found in ${result.file}.';
            case ReminderMutationStatus.ambiguous:
              return 'Ambiguous reminder match: ${result.matches.length} '
                  'reminders match "$query". No changes were made. Do not call '
                  'complete_reminder again in this turn; ask the user which '
                  'specific reminder to update:\n${result.matches.join('\n')}';
            case ReminderMutationStatus.unchanged:
              return 'Reminder in ${result.file} is already marked '
                  '${done ? 'done' : 'not done'}: ${result.entry}';
            case ReminderMutationStatus.updated:
              return 'Marked reminder as ${done ? 'done' : 'not done'} in '
                  '${result.file}: ${result.entry}';
            case ReminderMutationStatus.snoozed:
            case ReminderMutationStatus.removed:
              return 'Unexpected reminder result in ${result.file}.';
          }
        case 'snooze_reminder':
          final query = (arguments['query'] ?? '').toString().trim();
          if (query.isEmpty) {
            throw const BuiltinToolException(
              'snooze_reminder needs a reminder query.',
            );
          }
          final rawMinutes = arguments['minutes'];
          final minutes = rawMinutes is num
              ? rawMinutes.round()
              : int.tryParse(rawMinutes?.toString() ?? '') ?? 15;
          final result = await service.snoozeReminder(query, minutes: minutes);
          switch (result.status) {
            case ReminderMutationStatus.notFound:
              return 'No active reminder matching "$query" found in '
                  '${result.file}.';
            case ReminderMutationStatus.ambiguous:
              return 'Ambiguous reminder match: ${result.matches.length} '
                  'reminders match "$query". No changes were made. Do not call '
                  'snooze_reminder again in this turn; ask the user which '
                  'specific reminder to snooze:\n${result.matches.join('\n')}';
            case ReminderMutationStatus.snoozed:
              return 'Snoozed reminder in ${result.file} to @${result.dueLabel}: '
                  '${result.entry}';
            case ReminderMutationStatus.updated:
            case ReminderMutationStatus.unchanged:
            case ReminderMutationStatus.removed:
              return 'Unexpected reminder result in ${result.file}.';
          }
        case 'remove_reminder':
          final query = (arguments['query'] ?? '').toString().trim();
          if (query.isEmpty) {
            throw const BuiltinToolException(
              'remove_reminder needs a reminder query.',
            );
          }
          final result = await service.removeReminder(query);
          switch (result.status) {
            case ReminderMutationStatus.notFound:
              return 'No reminder matching "$query" found in ${result.file}.';
            case ReminderMutationStatus.ambiguous:
              return 'Ambiguous reminder match: ${result.matches.length} '
                  'reminders match "$query". No changes were made. Do not call '
                  'remove_reminder again in this turn; ask the user which '
                  'specific reminder to remove:\n${result.matches.join('\n')}';
            case ReminderMutationStatus.removed:
              return 'Removed reminder from ${result.file}: ${result.entry}';
            case ReminderMutationStatus.updated:
            case ReminderMutationStatus.unchanged:
            case ReminderMutationStatus.snoozed:
              return 'Unexpected reminder result in ${result.file}.';
          }
        case 'skill_manage':
          return await _executeSkillManageTool(arguments, service);
        default:
          throw BuiltinToolException('Unknown notebook tool "$name".');
      }
    } on NotebookException catch (e) {
      throw BuiltinToolException(e.message);
    }
  }

  /// Build a reflection proposal for the current conversation. Uses the
  /// active model when available and falls back to a deterministic local
  /// summary if the model is offline, errors, times out, or returns bad JSON.
  Future<ReflectionProposal> buildReflection({
    Duration timeout = const Duration(seconds: 35),
  }) async {
    final settings = _ref.read(settingsProvider);
    if (!settings.notebookEnabled || state.incognito) {
      throw const ReflectionException(
        'Notes are turned off for this chat (or it is incognito).',
      );
    }
    final turns = state.messages
        .where(
          (message) =>
              !message.isStreaming && message.content.trim().isNotEmpty,
        )
        .map(
          (message) => ReflectionMessage(
            role: message.role == ChatRole.user ? 'user' : 'assistant',
            content: message.content,
          ),
        )
        .toList(growable: false);
    if (turns.isEmpty) {
      throw const ReflectionException(
        'There is no conversation to reflect on yet.',
      );
    }
    final memory = _ref.read(assistantMemoryProvider);
    final activeModel = _ref.read(serverModelsProvider).activeModel;
    if (activeModel != null) {
      try {
        final engine = _ref.read(engineProvider);
        final request = ChatRequest(
          messages: [
            const ChatMessage(
              role: ChatRole.system,
              content: reflectionSystemPrompt,
            ),
            ChatMessage(
              role: ChatRole.user,
              content: buildReflectionUserPrompt(
                messages: turns,
                existingMemory: memory.memory,
                existingProfile: memory.userProfile,
              ),
            ),
          ],
          params: const GenerationParams(temperature: 0.2, maxTokens: 700),
        );
        final raw = await _collectReflection(engine, request, timeout);
        final parsed = parseReflectionResponse(
          raw,
          existingMemory: memory.memory,
          existingProfile: memory.userProfile,
        );
        if (parsed != null) return parsed;
      } catch (_) {
        // Offline, slow, or malformed model output falls back locally.
      }
    }
    return buildDeterministicReflection(turns);
  }

  Future<String> _collectReflection(
    InferenceEngine engine,
    ChatRequest request,
    Duration timeout,
  ) async {
    final buffer = StringBuffer();
    final completer = Completer<void>();
    late final StreamSubscription<EngineEvent> subscription;
    subscription = engine
        .generate(request)
        .listen(
          (event) {
            if (event is ContentEvent) buffer.write(event.text);
          },
          onError: (Object error, StackTrace stackTrace) {
            if (!completer.isCompleted)
              completer.completeError(error, stackTrace);
          },
          onDone: () {
            if (!completer.isCompleted) completer.complete();
          },
          cancelOnError: true,
        );
    try {
      await completer.future.timeout(timeout);
    } finally {
      await subscription.cancel();
    }
    return buffer.toString();
  }

  /// Append a confirmed reflection to today's daily note and apply the
  /// selected memory facts / profile cues. The note is saved even if a
  /// memory limit blocks some entries; the warning reports what was skipped.
  Future<ReflectionSaveResult> saveReflection(
    ReflectionProposal proposal, {
    List<String> memoryFacts = const [],
    List<String> profileCues = const [],
    DateTime? at,
  }) async {
    final settings = _ref.read(settingsProvider);
    if (!settings.notebookEnabled || state.incognito) {
      throw const ReflectionException(
        'Notes are turned off for this chat (or it is incognito).',
      );
    }
    if (proposal.summary.isEmpty) {
      throw const ReflectionException('The reflection has nothing to save.');
    }
    final entries = proposal.summary
        .map((line) => '- ${line.trim()}')
        .where((line) => line.trim().length > 2)
        .toList(growable: false);
    final saved = await _ref
        .read(notebookServiceProvider)
        .appendNoteSection('Reflection', lines: entries, at: at);
    final memoryController = _ref.read(assistantMemoryProvider.notifier);
    var memoryAdded = 0;
    var profileAdded = 0;
    String? warning;
    for (final fact in memoryFacts) {
      try {
        await memoryController.addEntry(MemoryTarget.memory, fact);
        memoryAdded++;
      } on MemoryException catch (e) {
        warning ??= e.message;
      } catch (e) {
        warning ??= 'Could not save a memory fact: $e';
      }
    }
    for (final cue in profileCues) {
      try {
        await memoryController.addEntry(MemoryTarget.user, cue);
        profileAdded++;
      } on MemoryException catch (e) {
        warning ??= e.message;
      } catch (e) {
        warning ??= 'Could not save a profile note: $e';
      }
    }
    return ReflectionSaveResult(
      file: saved.file,
      memoryAdded: memoryAdded,
      profileAdded: profileAdded,
      warning: warning,
    );
  }

  ServerModel? _requireActiveModel() {
    final models = _ref.read(serverModelsProvider);
    final active = models.activeModel;
    if (active == null) {
      state = state.copyWith(
        error:
            'No server model selected. Open the Models tab, make sure '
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
    final activeProfile = _ref
        .read(systemProfilesProvider)
        .active
        .prompt
        .trim();
    final custom = typed.isNotEmpty ? typed : activeProfile;
    final hasGenUiBlock = RegExp(r'```genui\b[\s\S]*?```').hasMatch(custom);
    final memory = _ref.read(assistantMemoryProvider);
    final memoryPrompt = settings.memoryEnabled && !state.incognito
        ? buildAssistantMemoryPrompt(memory)
        : '';
    final contextSummary = state.contextSummary?.trim() ?? '';
    final parts = <String>[
      if (custom.isNotEmpty) custom,
      if (memoryPrompt.isNotEmpty) memoryPrompt,
      if (contextSummary.isNotEmpty)
        '## Summary of earlier conversation\n$contextSummary\nUse this summary '
            'for facts from earlier turns; newer messages are more recent and '
            'take precedence.',
      if (state.loop != null && !state.loop!.paused)
        '## Active session loop\nA /loop is active (${state.loop!.cadenceLabel}, '
            'run ${state.loop!.ticksFired}). When a user message starts with '
            '[Loop wakeup, do the loop task against current state. When the loop '
            'is finished or no longer needed, end your reply with '
            '$loopCompleteToken on its own line to stop the loop.',
      if (settings.genUiEnabled &&
          !hasGenUiBlock &&
          !custom.contains(genUiSystemPrompt.trim()))
        genUiSystemPrompt.trim(),
      if (settings.timeToolEnabled) formatTimeToolContext(DateTime.now()),
    ];
    return parts.join('\n\n');
  }

  /// Token budget for the history sent with each request, in estimated
  /// tokens (see [estimateMessageTokens]). The app never learns the loaded
  /// model context length — ModelInfo carries only id/name and the server
  /// chooses the load context — so this is a fixed default: large enough
  /// for the big-context local loads this app is used with, small enough
  /// that an ever-growing chat can no longer run into the server context
  /// wall and fail with a raw HTTP 400. If a real context length ever
  /// becomes available, derive the budget from it here.
  static const int historyTokenBudget = 16384;

  /// Flat per-attachment token allowance used when estimating history
  /// size. The chars/4 heuristic cannot see image tokens at all; without
  /// an allowance an image-heavy chat would never trim.
  static const int attachmentTokenEstimate = 512;

  /// Estimated token cost of one history message: content at ~4
  /// characters per token (the same heuristic /usage reports), plus a
  /// flat allowance per attachment.
  static int estimateMessageTokens(ChatMessage message) =>
      (message.content.length / 4).ceil() +
      message.attachments.length * attachmentTokenEstimate;

  /// Trim [history] (system message first, when present) to
  /// [budgetTokens] estimated tokens by dropping the oldest non-system
  /// turns. The system prompt and the newest message are always kept —
  /// the newest is the turn being answered, and dropping it would break
  /// the request outright. If trimming would leave an assistant reply
  /// first (its user turn was dropped), that orphan is dropped too.
  /// Only the request payload is trimmed; the visible conversation and
  /// the DB keep the full history.
  static List<ChatMessage> trimHistoryToBudget(
    List<ChatMessage> history, {
    int budgetTokens = historyTokenBudget,
  }) {
    var total = 0;
    for (final message in history) {
      total += estimateMessageTokens(message);
    }
    if (total <= budgetTokens) return history;

    final system = history.isNotEmpty && history.first.role == ChatRole.system
        ? history.first
        : null;
    final rest = system == null ? history : history.sublist(1);
    var restBudget =
        budgetTokens - (system == null ? 0 : estimateMessageTokens(system));
    if (restBudget < 0) restBudget = 0;

    final keptReversed = <ChatMessage>[];
    var used = 0;
    for (var i = rest.length - 1; i >= 0; i--) {
      final cost = estimateMessageTokens(rest[i]);
      // The newest message is kept even if it alone exceeds the budget.
      if (keptReversed.isNotEmpty && used + cost > restBudget) break;
      keptReversed.add(rest[i]);
      used += cost;
    }
    final kept = keptReversed.reversed.toList();
    // Drop a leading assistant reply whose user turn was trimmed away.
    while (kept.length > 1 && kept.first.role == ChatRole.assistant) {
      kept.removeAt(0);
    }
    return <ChatMessage>[if (system != null) system, ...kept];
  }

  List<ChatMessage> _historyFrom(List<UiMessage> messages) {
    final system = _effectiveSystemPrompt();
    final full = <ChatMessage>[
      if (system.isNotEmpty)
        ChatMessage(role: ChatRole.system, content: system),
      ...messages
          .where(
            (m) =>
                !m.isStreaming &&
                (m.content.isNotEmpty || m.attachments.isNotEmpty),
          )
          .map(
            (m) => ChatMessage(
              role: m.role,
              content: m.content,
              attachments: m.attachments,
            ),
          ),
    ];
    final trimmed = trimHistoryToBudget(full);
    // F2: remember how much was dropped so the UI can surface it. The
    // system message is never dropped, so the difference is user/assistant
    // turns only.
    _lastTrimmedCount = full.length - trimmed.length;
    return trimmed;
  }

  /// Run optional web search, then stream the model's reply into the
  /// placeholder assistant bubble that is already in state.
  Future<void> _runGeneration({
    required int op,
    required int cid,
    required List<ChatMessage> history,
    required String query,
    String prefix = '',
    String? modelOverride,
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
        final results = await _ref
            .read(webSearchServiceProvider)
            .search(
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

    if (settings.notebookEnabled && !state.incognito) {
      final notebookService = _ref.read(notebookServiceProvider);
      final contextParts = <String>[];
      try {
        final catalog = await notebookService.skillCatalogPrompt();
        if (catalog.trim().isNotEmpty) contextParts.add(catalog.trim());
      } catch (_) {
        // A missing or unreadable notebook must never block chatting.
      }
      try {
        final reminders = await notebookService.remindersPrompt();
        if (reminders.trim().isNotEmpty) contextParts.add(reminders.trim());
      } catch (_) {
        // Reminder context is optional too.
      }
      final notebookContext = contextParts.join('\n\n').trim();
      if (notebookContext.isNotEmpty) {
        requestHistory = _withSkillCatalog(requestHistory, notebookContext);
      }
      if (!mounted || op != _opId) return;
    }

    final connectorTools = _ref.read(mcpControllerProvider).enabledTools;
    final mcpTools = [
      ...connectorTools,
      ...builtinTools(
        webSearchEnabled:
            settings.searchProvider != WebSearchProvider.off &&
            settings.webSearchAsTool,
        memoryEnabled: settings.memoryEnabled && !state.incognito,
        notebookEnabled: settings.notebookEnabled && !state.incognito,
        searchToolsEnabled: connectorTools.isNotEmpty,
        delegationEnabled: settings.delegationEnabled,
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
    // F8: a per-conversation override wins over the global defaults.
    final params = state.paramsOverride ?? settings.params;

    // F1/F2 bookkeeping for this generation: fresh usage clock, and the
    // trim count computed when the history was built.
    _activeUsage = null;
    _activeStartedAt = DateTime.now();
    state = state.copyWith(trimmedMessageCount: _lastTrimmedCount);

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
      // F3: a continuation seeds the buffer with the partial reply so the
      // new tokens append to it instead of starting a second reply.
      final contentBuffer = StringBuffer(prefix);
      final reasoningBuffer = StringBuffer();

      late final StreamSubscription<EngineEvent> subscription;
      try {
        subscription = engine
            .generate(
              ChatRequest(
                messages: requestHistory,
                params: params,
                modelOverride: modelOverride,
              ),
            )
            .listen(
              (event) {
                if (op != _opId) return;
                switch (event) {
                  case ContentEvent(:final text):
                    contentBuffer.write(text);
                  case ReasoningEvent(:final text):
                    reasoningBuffer.write(text);
                  case UsageEvent():
                    // F1: capture the real server usage for this generation;
                    // it is persisted with the reply in _finishGeneration and
                    // shown on the bubble instead of the character estimate.
                    _activeUsage = event;
                }
                final messages = [...state.messages];
                if (messages.isNotEmpty && messages.last.isStreaming) {
                  // Never flash raw tool-call token markup while streaming; the
                  // call is parsed and hidden when the assistant turn ends.
                  final visibleContent = stripToolCallMarkup(
                    contentBuffer.toString(),
                    streaming: true,
                  );
                  messages[messages.length - 1] = messages.last.copyWith(
                    content: visibleContent,
                    reasoning: reasoningBuffer.toString(),
                    promptTokens: _activeUsage?.promptTokens,
                    completionTokens: _activeUsage?.completionTokens,
                  );
                  state = state.copyWith(messages: messages);
                }
              },
              onError: (Object e) {
                // F3: one automatic retry with backoff on a transient
                // transport failure — but only when nothing was streamed yet,
                // so a retry can never duplicate partial text.
                if (attempt == 0 &&
                    contentBuffer.toString() == prefix &&
                    reasoningBuffer.isEmpty &&
                    isTransientGenerationError(e)) {
                  unawaited(() async {
                    await Future<void>.delayed(transientRetryDelay);
                    if (!mounted || op != _opId) return;
                    await startStream(
                      params,
                      1,
                      toolDepth: toolDepth,
                      allowTools: allowTools,
                    );
                  }());
                  return;
                }
                unawaited(
                  _finishGeneration(
                    op,
                    cid,
                    stripToolCallMarkup(contentBuffer.toString()),
                    reasoningBuffer.toString(),
                    error: e is InferenceException
                        ? e.message
                        : 'Generation failed: $e',
                  ),
                );
              },
              onDone: () {
                if (op != _opId) return;
                final content = contentBuffer.toString();
                final reasoning = reasoningBuffer.toString();
                final parsedToolCall = mcpTools.isNotEmpty
                    ? parseMcpToolCall(content)
                    : null;
                final toolCall = (mcpTools.isNotEmpty && allowTools)
                    ? parsedToolCall
                    : null;
                if (!allowTools && parsedToolCall != null) {
                  unawaited(
                    _finishGeneration(
                      op,
                      cid,
                      '',
                      '',
                      error:
                          'The model kept trying to call tools after the tool '
                          'call limit (${toolLimit == 0 ? 'Unlimited' : toolLimit}) '
                          'was reached.',
                    ),
                  );
                  return;
                }
                if (toolCall != null) {
                  final signature = _toolCallSignature(toolCall);
                  if (!seenToolCalls.add(signature)) {
                    repeatedToolCalls++;
                    if (repeatedToolCalls >= 2) {
                      unawaited(
                        _finishGeneration(
                          op,
                          cid,
                          '',
                          '',
                          error:
                              'The model kept repeating the same tool call. '
                              'Try rephrasing your request or pick a different model.',
                        ),
                      );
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
                          createdAt: reset.last.createdAt,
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
                          content:
                              'The tool call limit of $toolLimit was reached. '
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
                          createdAt: reset.last.createdAt,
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
                        content: '',
                        toolCalls: [
                          ...executing.last.toolCalls,
                          McpToolTrace(
                            serverId: toolCall.serverId,
                            toolName: toolCall.toolName,
                            arguments: toolCall.arguments,
                          ),
                        ],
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
                          content:
                              'MCP tool call ${toolCall.serverId}/'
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
                          createdAt: reset.last.createdAt,
                        );
                        state = state.copyWith(messages: reset);
                      }
                      _toolCallInFlight = false;
                      await startStream(params, 0, toolDepth: toolDepth + 1);
                      return;
                    }
                    _toolTurnsSinceReview++;
                    try {
                      final String result = (toolCall.serverId == builtinServerId
                          ? (toolCall.toolName == 'search_chat_history'
                                ? await _searchChatHistory(toolCall.arguments)
                                : toolCall.toolName == 'search_tools'
                                ? _searchConnectorTools(toolCall.arguments)
                                : toolCall.toolName == 'todo'
                                ? await _executeTodoTool(toolCall.arguments)
                                : toolCall.toolName == 'delegate_task'
                                ? await _runDelegatedTask(toolCall.arguments)
                                : toolCall.toolName == 'memory'
                                ? await _executeMemoryTool(toolCall.arguments)
                                : _isNotebookToolName(toolCall.toolName)
                                ? await _executeNotebookTool(
                                    toolCall.toolName,
                                    toolCall.arguments,
                                  )
                                : await _ref
                                      .read(builtinToolExecutorProvider)
                                      .execute(
                                        name: toolCall.toolName,
                                        arguments: toolCall.arguments,
                                        searchProvider: settings.searchProvider,
                                        searxngUrl: settings.searxngUrl,
                                        searchApiKey:
                                            switch (settings.searchProvider) {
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
                                )).toString();
                      if (!mounted || op != _opId) return;
                      toolTraces.add(
                        McpToolTrace(
                          serverId: toolCall.serverId,
                          toolName: toolCall.toolName,
                          arguments: toolCall.arguments,
                          result: result,
                        ),
                      );
                      requestHistory = [
                        ...requestHistory,
                        ChatMessage(role: ChatRole.assistant, content: content),
                        ChatMessage(
                          role: ChatRole.user,
                          content:
                              'MCP tool result for ${toolCall.serverId}/'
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
                          createdAt: reset.last.createdAt,
                        );
                        state = state.copyWith(messages: reset);
                      }
                      _toolCallInFlight = false;
                      await startStream(params, 0, toolDepth: toolDepth + 1);
                    } catch (e) {
                      _toolCallInFlight = false;
                      final message = switch (e) {
                        McpException(:final message) => message,
                        BuiltinToolException(:final message) => message,
                        _ => 'Tool failed: $e',
                      };
                      final rateLimited =
                          e is BuiltinToolException && e.rateLimited;
                      toolTraces.add(
                        McpToolTrace(
                          serverId: toolCall.serverId,
                          toolName: toolCall.toolName,
                          arguments: toolCall.arguments,
                          error: message,
                        ),
                      );
                      // Give the model the error so it can explain the failure or
                      // try another tool instead of abandoning the reply. A rate
                      // limit is terminal for this turn: retrying just burns more
                      // requests and produces more failed tool cards.
                      requestHistory = [
                        ...requestHistory,
                        ChatMessage(role: ChatRole.assistant, content: content),
                        ChatMessage(
                          role: ChatRole.user,
                          content: rateLimited
                              ? 'Tool call ${toolCall.serverId}/'
                                    '${toolCall.toolName} was rate limited: '
                                    '$message\n\n'
                                    'The provider is temporarily refusing requests. '
                                    'Do not call web_search again in this turn. '
                                    'Answer using the information and results you '
                                    'already have, or tell the user the search limit '
                                    'was reached and when to try again.'
                              : 'Tool call ${toolCall.serverId}/'
                                    '${toolCall.toolName} failed: $message\n\n'
                                    'Explain the failure to the user, or try a '
                                    'different tool or arguments. Do not repeat the '
                                    'exact same call.',
                        ),
                      ];
                      final reset = [...state.messages];
                      if (reset.isNotEmpty && reset.last.isStreaming) {
                        reset[reset.length - 1] = UiMessage(
                          role: ChatRole.assistant,
                          content: '',
                          isStreaming: true,
                          toolCalls: List.of(toolTraces),
                          createdAt: reset.last.createdAt,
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
                  final nextTokens = doubled > 8192
                      ? 8192
                      : (doubled < 2048 ? 2048 : doubled);
                  if (nextTokens > params.maxTokens) {
                    // Reset the bubble to its "thinking" state for the retry.
                    final messages = [...state.messages];
                    if (messages.isNotEmpty && messages.last.isStreaming) {
                      messages[messages.length - 1] = UiMessage(
                        role: ChatRole.assistant,
                        content: '',
                        isStreaming: true,
                        toolCalls: List.of(toolTraces),
                        createdAt: messages.last.createdAt,
                      );
                      state = state.copyWith(messages: messages);
                    }
                    unawaited(
                      startStream(
                        params.copyWith(maxTokens: nextTokens),
                        1,
                        toolDepth: toolDepth,
                        allowTools: allowTools,
                      ),
                    );
                    return;
                  }
                }
                unawaited(
                  _finishGeneration(
                    op,
                    cid,
                    stripToolCallMarkup(content),
                    reasoning,
                  ),
                );
              },
              cancelOnError: true,
            );
      } catch (e) {
        // F3: a synchronous transient failure gets the same one-retry
        // treatment as a streamed one (see onError above).
        if (attempt == 0 &&
            contentBuffer.toString() == prefix &&
            reasoningBuffer.isEmpty &&
            isTransientGenerationError(e)) {
          await Future<void>.delayed(transientRetryDelay);
          if (!mounted || op != _opId) return;
          await startStream(
            params,
            1,
            toolDepth: toolDepth,
            allowTools: allowTools,
          );
          return;
        }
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

  /// Run a focused child generation without this conversation's history.
  /// The report comes back as a tool result for the parent model.
  Future<String> _runDelegatedTask(Map<String, dynamic> arguments) async {
    final task = (arguments['task'] ?? '').toString().trim();
    if (task.isEmpty) {
      throw const BuiltinToolException('delegate_task needs a task.');
    }
    final context = (arguments['context'] ?? '').toString().trim();

    String? modelOverride;
    final requestedModel = (arguments['model'] ?? '').toString().trim();
    if (requestedModel.isNotEmpty) {
      final serverModels = _ref.read(serverModelsProvider).models;
      final match = serverModels.where((m) => m.id == requestedModel).toList();
      if (match.isEmpty) {
        final available = serverModels.map((m) => m.id).take(12).join(', ');
        return 'Subagent model "$requestedModel" is not on the current server. '
            'Omit model to use the active model'
            '${available.isEmpty ? '' : ', or pick one of: $available'}.';
      }
      modelOverride = requestedModel;
    }
    final engine = _ref.read(engineProvider);
    final request = ChatRequest(
      messages: [
        const ChatMessage(
          role: ChatRole.system,
          content:
              'You are a focused subagent working in an isolated context. You '
              'cannot see the main conversation or use tools. Complete the '
              'delegated task from the task and context provided. Be concise, '
              'concrete, show your reasoning where useful, and clearly mark '
              'anything uncertain. Return a complete report the parent can use.',
        ),
        ChatMessage(
          role: ChatRole.user,
          content: [
            'Task:\n$task',
            if (context.isNotEmpty) 'Context:\n$context',
          ].join('\n\n'),
        ),
      ],
      params: const GenerationParams(temperature: 0.2, maxTokens: 900),
      modelOverride: modelOverride,
    );
    try {
      final report = (await _collectReflection(
        engine,
        request,
        const Duration(seconds: 90),
      )).trim();
      if (report.isEmpty) {
        return 'The subagent returned an empty report.';
      }
      final capped = report.length > 8000
          ? '${report.substring(0, 8000).trimRight()}…'
          : report;
      return 'Subagent report:\n$capped';
    } on InferenceException catch (e) {
      throw BuiltinToolException('Subagent failed: ${e.message}');
    } catch (e) {
      throw BuiltinToolException('Subagent failed: $e');
    }
  }

  /// Search enabled connector tool schemas without running any connector tool.
  String _searchConnectorTools(Map<String, dynamic> arguments) {
    final query = (arguments['query'] ?? '').toString().trim();
    if (query.isEmpty) {
      throw const BuiltinToolException('search_tools needs a query.');
    }
    final tools = _ref
        .read(mcpControllerProvider)
        .enabledTools
        .where((tool) => tool.serverId != builtinServerId)
        .toList(growable: false);
    if (tools.isEmpty) {
      return 'No connector tools are enabled. Add or connect an MCP server first.';
    }
    final rawLimit = arguments['limit'];
    final limit =
        (rawLimit is num
                ? rawLimit.toInt()
                : int.tryParse(rawLimit?.toString() ?? '') ?? 6)
            .clamp(1, 10);
    final needle = query.toLowerCase();
    final tokens = needle
        .split(RegExp(r'[^a-z0-9_]+'))
        .where((token) => token.length > 1)
        .toList(growable: false);
    final scored = <({McpTool tool, int score})>[];
    for (final tool in tools) {
      final name = tool.name.toLowerCase();
      final server = tool.serverId.toLowerCase();
      final description = tool.description.toLowerCase();
      var score = 0;
      if (name == needle || server == needle) score += 12;
      if (name.contains(needle) || description.contains(needle)) score += 6;
      for (final token in tokens) {
        if (name.contains(token)) {
          score += 4;
        } else if (description.contains(token)) {
          score += 2;
        } else if (server.contains(token)) {
          score += 1;
        }
      }
      if (score > 0) scored.add((tool: tool, score: score));
    }
    if (scored.isEmpty) {
      final servers = tools.map((tool) => tool.serverId).toSet().toList()
        ..sort();
      return 'No connector tools matched "$query". Connected servers: '
          '${servers.join(', ')}. Try a broader query, such as a tool or '
          'server name.';
    }
    scored.sort((a, b) {
      final byScore = b.score.compareTo(a.score);
      return byScore != 0 ? byScore : a.tool.name.compareTo(b.tool.name);
    });
    final top = scored.take(limit).toList(growable: false);
    final buffer = StringBuffer()
      ..writeln('Matching connector tools for "$query":')
      ..writeln();
    for (final entry in top) {
      final tool = entry.tool;
      final description = tool.description
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      final schema = jsonEncode(tool.inputSchema);
      buffer.writeln(
        '- server="${tool.serverId}" tool="${tool.name}": '
        '${description.isEmpty ? 'No description.' : description}',
      );
      buffer.writeln(
        '  input schema: ${schema.length > 2400 ? '${schema.substring(0, 2400)}…' : schema}',
      );
      buffer.writeln();
    }
    buffer.writeln(
      'To call one, reply with a fenced mcp block like '
      '{"server":"<server id>","tool":"<tool name>","arguments":{...}}. '
      'This search only reads schemas; it did not run any connector tool.',
    );
    return buffer.toString().trim();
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
    final rows = await _ref
        .read(chatDbProvider)
        .searchMessages(query, limit: limit);
    if (rows.isEmpty) return 'No saved chat messages matched "$query".';
    final buffer = StringBuffer('Saved chat matches for "$query":\n');
    for (final row in rows) {
      final content = row.content.replaceAll(RegExp(r'\s+'), ' ').trim();
      final clipped = content.length > 1200
          ? '${content.substring(0, 1200)}…'
          : content;
      buffer
        ..writeln()
        ..writeln('[${row.role}] $clipped');
    }
    return buffer.toString().trim();
  }

  /// Merge the on-demand skill catalog into the leading system message.
  List<ChatMessage> _withSkillCatalog(
    List<ChatMessage> history,
    String catalog,
  ) {
    if (catalog.isEmpty) return history;
    if (history.isNotEmpty && history.first.role == ChatRole.system) {
      return [
        ChatMessage(
          role: ChatRole.system,
          content: '${history.first.content}\n\n$catalog',
        ),
        ...history.skip(1),
      ];
    }
    return [ChatMessage(role: ChatRole.system, content: catalog), ...history];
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
      ..writeln(
        'Web search results (${provider.shortName}) for the '
        "user's latest message. Use them when relevant and cite sources "
        'inline as [1], [2] with their URLs.',
      )
      ..writeln();
    if (results.isEmpty) {
      buffer.writeln(
        'The web search returned no results. If the answer '
        'depends on current information, say the search came up empty.',
      );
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
    // F1: the real usage + elapsed captured for this generation.
    final usage = _activeUsage;
    final elapsedMs = _activeElapsedMs();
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
        promptTokens: usage?.promptTokens,
        completionTokens: usage?.completionTokens,
        elapsedMs: elapsedMs,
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
          promptTokens: usage?.promptTokens,
          completionTokens: usage?.completionTokens,
          elapsedMs: elapsedMs,
          createdAt: DateTime.now(),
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
    // F7: a cleanly finished reply releases the next queued message.
    if (persistError == null) {
      _drainQueue();
      unawaited(_postTurnAutomation(op, content));
    }
  }

  /// Persist an assistant reply. Returns false (instead of throwing) when
  /// the write fails so callers can reconcile.
  Future<bool> _persistAssistant(
    int conversationId,
    String content,
    String reasoning, {
    List<McpToolTrace> toolCalls = const [],
    int? promptTokens,
    int? completionTokens,
    int? elapsedMs,
  }) async {
    if (content.isEmpty && reasoning.isEmpty) return true;
    try {
      final db = _ref.read(chatDbProvider);
      await db.insertMessage(
        conversationId: conversationId,
        role: ChatRole.assistant.wireName,
        content: content,
        reasoning: reasoning.isEmpty ? null : reasoning,
        toolCalls: toolCalls.isEmpty
            ? null
            : McpToolTrace.encodeList(toolCalls),
        promptTokens: promptTokens,
        completionTokens: completionTokens,
        elapsedMs: elapsedMs,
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
        partial = stripToolCallMarkup(messages.last.content);
        partialReasoning = messages.last.reasoning;
        partialToolCalls = List<McpToolTrace>.of(messages.last.toolCalls);
        if (partial.isEmpty && partialReasoning.isEmpty) {
          // Zero-output stop: drop the empty placeholder entirely.
          messages.removeLast();
          partial = null;
        } else {
          messages[messages.length - 1] = messages.last.copyWith(
            content: partial,
            isStreaming: false,
            promptTokens: _activeUsage?.promptTokens,
            completionTokens: _activeUsage?.completionTokens,
            elapsedMs: _activeElapsedMs(),
            createdAt: DateTime.now(),
          );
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
          promptTokens: _activeUsage?.promptTokens,
          completionTokens: _activeUsage?.completionTokens,
          elapsedMs: _activeElapsedMs(),
        ),
      );
    }
  }

  Future<void> _persistPartial(
    int conversationId,
    String content,
    String reasoning, {
    List<McpToolTrace> toolCalls = const [],
    int? promptTokens,
    int? completionTokens,
    int? elapsedMs,
  }) async {
    final ok = await _persistAssistant(
      conversationId,
      content,
      reasoning,
      toolCalls: toolCalls,
      promptTokens: promptTokens,
      completionTokens: completionTokens,
      elapsedMs: elapsedMs,
    );
    if (!ok && mounted && state.conversationId == conversationId) {
      state = state.copyWith(
        error: 'The partial reply could not be saved to chat history.',
      );
    }
  }

  // ---------------------------------------------------------------------
  // Session loops (/loop — Hermes loops.md port)
  // ---------------------------------------------------------------------

  void _stopLoopTimer() {
    _loopTimer?.cancel();
    _loopTimer = null;
  }

  void _ensureLoopTimer() {
    final loop = state.loop;
    final shouldRun =
        mounted && loop != null && !loop.paused && !state.incognito;
    if (!shouldRun) {
      _stopLoopTimer();
      return;
    }
    _loopTimer ??= Timer.periodic(const Duration(seconds: 2), (_) {
      unawaited(_checkLoopTick());
    });
  }

  Future<void> _persistLoop(SessionLoop? loop) async {
    final cid = state.conversationId;
    if (cid != null && cid >= 0 && !state.incognito) {
      await _ref
          .read(conversationExtrasProvider)
          .writeLoop(cid, loop?.toJson());
    }
  }

  String _loopStatusText() {
    final loop = state.loop;
    if (loop == null) {
      return 'No active session loop.\n\n'
          '- `/loop 5m <prompt>` — fixed interval\n'
          '- `/loop <prompt>` — self-paced (1m–15m backoff, or LOOP_COMPLETE)\n'
          '- Flags: `--times N`, `--until <condition>`, `--later`, `--forever`';
    }
    final next = loop.nextRunAt;
    String nextLabel = 'not scheduled';
    if (!loop.paused && next != null) {
      final diff = next.difference(DateTime.now());
      nextLabel = diff.isNegative
          ? 'due (waits for current reply)'
          : 'in ${_formatLoopDuration(diff)}';
    }
    final prompt = loop.prompt;
    final until = loop.untilCondition;
    final maxRuns = loop.maxRuns;
    return [
      'Session loop ${loop.paused ? 'paused' : 'active'} — ${loop.cadenceLabel}',
      '- Prompt: $prompt',
      '- Runs so far: ${loop.ticksFired}'
          '${maxRuns != null ? ' of $maxRuns' : ''}'
          '${loop.forever ? ' (--forever)' : ''}',
      if (until != null) '- Stops when: $until (or LOOP_COMPLETE)',
      '- Next wakeup: $nextLabel',
      '- Use /loop pause, /loop resume, or /loop stop.',
    ].join('\n');
  }

  static String _formatLoopDuration(Duration d) {
    final secs = d.inSeconds;
    if (secs < 60) return '${secs}s';
    final mins = secs ~/ 60;
    if (mins < 60) return '${mins}m ${secs % 60}s';
    final hours = mins ~/ 60;
    return '${hours}h ${mins % 60}m';
  }

  Future<bool> _loopCommand(
    String command,
    String args, {
    bool fromHeartbeat = false,
  }) async {
    final trimmed = args.trim();
    final firstWord = trimmed.isEmpty
        ? null
        : trimmed.split(RegExp(r'\s+')).first.toLowerCase();
    final immediateStop = firstWord == 'stop' || firstWord == 'off';
    final immediatePause = firstWord == 'pause';
    if (immediateStop) {
      if (state.loop == null) {
        if (state.isGenerating) {
          state = state.copyWith(agentNotice: 'No active loop to stop.');
          return true;
        }
        return _replyLocally(command, 'No active session loop to stop.');
      }
      state = state.copyWith(
        clearLoop: true,
        agentNotice: state.isGenerating
            ? 'Loop stopped — current reply will finish, no further wakeups.'
            : 'Session loop stopped.',
      );
      await _persistLoop(null);
      _ensureLoopTimer();
      if (state.isGenerating) return true;
      return _replyLocally(command, 'Session loop stopped.');
    }
    if (immediatePause && state.loop != null && !state.loop!.paused) {
      final pausedLoop = state.loop!.copyWith(paused: true, clearNextRun: true);
      state = state.copyWith(
        loop: pausedLoop,
        agentNotice: state.isGenerating ? 'Loop paused after this reply.' : null,
      );
      await _persistLoop(pausedLoop);
      _ensureLoopTimer();
      if (state.isGenerating) return true;
      return _replyLocally(
        command,
        'Session loop paused. /loop resume restarts it.',
      );
    }

    final parsed = parseLoopCommand(
      args,
      fromHeartbeat: fromHeartbeat,
      now: DateTime.now(),
    );
    switch (parsed.action) {
      case 'start':
        final candidate = parsed.loop;
        if (candidate == null) {
          return _replyLocally(command, 'Could not start loop: ${parsed.message}');
        }
        if (state.incognito) {
          return _replyLocally(
            command,
            'Session loops run in saved chats, not incognito. Turn off incognito '
            'to start a loop.',
          );
        }
        final baseDelay = candidate.interval ?? const Duration(minutes: 1);
        final firstAt = candidate.runLater
            ? DateTime.now().add(baseDelay)
            : DateTime.now();
        final loop = SessionLoop(
          prompt: candidate.prompt,
          interval: candidate.interval,
          maxRuns: candidate.maxRuns,
          runLater: candidate.runLater,
          untilCondition: candidate.untilCondition,
          forever: candidate.forever,
          paused: false,
          ticksFired: 0,
          nextRunAtIso: firstAt.toIso8601String(),
        );
        _loopUnchangedStreak = 0;
        final ok = await _replyLocally(command, parsed.message);
        if (!mounted) return ok;
        state = state.copyWith(loop: loop, clearAgentNotice: true);
        await _persistLoop(loop);
        if (!mounted) return ok;
        _ensureLoopTimer();
        if (!candidate.runLater) {
          Future.microtask(() => _checkLoopTick());
        }
        return ok;
      case 'pause':
        if (state.loop == null) {
          return _replyLocally(command, 'No active session loop to pause.');
        }
        final paused = state.loop!.copyWith(paused: true, clearNextRun: true);
        state = state.copyWith(loop: paused);
        await _persistLoop(paused);
        _ensureLoopTimer();
        return _replyLocally(
          command,
          'Session loop paused. /loop resume restarts it.',
        );
      case 'resume':
        if (state.loop == null) {
          return _replyLocally(
            command,
            'No session loop to resume. Start one with /loop.',
          );
        }
        final resumed = state.loop!.copyWith(
          paused: false,
          nextRunAtIso: DateTime.now()
              .add(state.loop!.interval ?? const Duration(minutes: 1))
              .toIso8601String(),
        );
        _loopUnchangedStreak = 0;
        state = state.copyWith(loop: resumed, clearAgentNotice: true);
        await _persistLoop(resumed);
        _ensureLoopTimer();
        return _replyLocally(command, _loopStatusText());
      case 'stop':
        state = state.copyWith(clearLoop: true, clearAgentNotice: true);
        await _persistLoop(null);
        _ensureLoopTimer();
        return _replyLocally(command, 'Session loop stopped.');
      default:
        final msg = parsed.action == 'status' ? _loopStatusText() : parsed.message;
        return _replyLocally(command, msg);
    }
  }

  /// Public controls for the live loop card above the composer.
  void pauseLoop() {
    final loop = state.loop;
    if (loop == null || loop.paused) return;
    final paused = loop.copyWith(paused: true, clearNextRun: true);
    state = state.copyWith(loop: paused);
    unawaited(_persistLoop(paused));
    _ensureLoopTimer();
  }

  void resumeLoop() {
    final loop = state.loop;
    if (loop == null) return;
    final resumed = loop.copyWith(
      paused: false,
      nextRunAtIso: DateTime.now()
          .add(loop.interval ?? const Duration(minutes: 1))
          .toIso8601String(),
    );
    _loopUnchangedStreak = 0;
    state = state.copyWith(loop: resumed, clearAgentNotice: true);
    unawaited(_persistLoop(resumed));
    _ensureLoopTimer();
  }

  Future<void> stopLoop() async {
    if (state.loop == null) return;
    state = state.copyWith(
      clearLoop: true,
      agentNotice: 'Session loop stopped.',
    );
    await _persistLoop(null);
    _ensureLoopTimer();
  }

  Future<void> _checkLoopTick() async {
    if (!mounted) return;
    final loop = state.loop;
    if (loop == null || loop.paused || state.incognito) {
      _stopLoopTimer();
      return;
    }
    if (state.isGenerating ||
        state.queuedMessages.isNotEmpty ||
        _toolCallInFlight) {
      return;
    }
    if (!loop.isDueAt(DateTime.now())) return;
    await _fireLoopWakeup(loop);
  }

  Future<void> _fireLoopWakeup(SessionLoop loop) async {
    if (!mounted || state.isGenerating || state.loop == null) return;
    if (!loop.forever && loop.ticksFired >= maxLoopBackstopTicks) {
      final paused = loop.copyWith(paused: true, clearNextRun: true);
      state = state.copyWith(
        loop: paused,
        agentNotice: 'Loop paused after $maxLoopBackstopTicks runs (backstop limit). '
            'Resume with /loop resume or start with --forever.',
      );
      await _persistLoop(paused);
      _ensureLoopTimer();
      return;
    }
    if (loop.maxRuns != null && loop.ticksFired >= loop.maxRuns!) {
      state = state.copyWith(
        clearLoop: true,
        agentNotice:
            'Loop finished after ${loop.ticksFired} runs (--times ${loop.maxRuns}).',
      );
      await _persistLoop(null);
      _ensureLoopTimer();
      return;
    }

    final now = DateTime.now();
    final nextRun = loop.interval != null
        ? now.add(loop.interval!)
        : now.add(const Duration(minutes: 1));
    final nextTick = loop.ticksFired + 1;
    final updated = loop.copyWith(
      ticksFired: nextTick,
      nextRunAtIso: nextRun.toIso8601String(),
      runLater: true,
    );
    state = state.copyWith(loop: updated, clearAgentNotice: true);
    await _persistLoop(updated);
    if (!mounted || state.isGenerating) return;

    _runningLoopWakeup = true;
    await send(
      '[Loop wakeup #$nextTick] ${loop.prompt}',
      goalContinuation: true,
    );
    if (mounted && !state.isGenerating && _runningLoopWakeup) {
      _runningLoopWakeup = false;
    }
  }

  Future<void> _postTurnAutomation(int op, String content) async {
    if (!mounted || op != _opId) return;
    final loop = state.loop;
    final wasLoopWakeup = _runningLoopWakeup;
    _runningLoopWakeup = false;

    if (loop != null) {
      if (loopReplyIsComplete(content)) {
        state = state.copyWith(
          clearLoop: true,
          agentNotice: 'Loop complete — model reported $loopCompleteToken.',
        );
        await _persistLoop(null);
        _ensureLoopTimer();
        if (!mounted || op != _opId) return;
      } else {
        if (loop.interval == null && wasLoopWakeup) {
          final digest = digestLoopReply(content);
          _loopUnchangedStreak = digest == loop.lastDigest
              ? (_loopUnchangedStreak + 1).clamp(0, 5)
              : 0;
          final delaySecs = (60 * (1 << _loopUnchangedStreak)).clamp(60, 900);
          final updated = loop.copyWith(
            lastDigest: digest,
            nextRunAtIso: DateTime.now()
                .add(Duration(seconds: delaySecs))
                .toIso8601String(),
          );
          state = state.copyWith(loop: updated);
          await _persistLoop(updated);
          if (!mounted || op != _opId) return;
        }
        final currentLoop = state.loop;
        final until = currentLoop?.untilCondition;
        if (until != null && until.isNotEmpty && wasLoopWakeup) {
          final met = await _judgeLoopCondition(until, content);
          if (!mounted || op != _opId) return;
          if (met) {
            state = state.copyWith(
              clearLoop: true,
              agentNotice: 'Loop stopped — condition met: $until',
            );
            await _persistLoop(null);
            _ensureLoopTimer();
            return;
          }
        }
      }
      _ensureLoopTimer();
    }

    // Periodic learning nudge (Hermes memory/skills nudge interval), after
    // tool-using turns, surfacing a review banner instead of silent writes.
    final interval = _ref.read(settingsProvider).learningReviewInterval;
    if (interval > 0 && _toolTurnsSinceReview >= interval) {
      _toolTurnsSinceReview = 0;
      final st = _ref.read(settingsProvider);
      if (st.memoryEnabled || st.notebookEnabled) {
        unawaited(_runBackgroundLearningReview(op));
      }
    }

    await _maybeContinueGoal(op);
  }

  Future<bool> _judgeLoopCondition(String condition, String reply) async {
    try {
      final verdict = await _collectReflection(
        _ref.read(engineProvider),
        ChatRequest(
          messages: [
            const ChatMessage(
              role: ChatRole.system,
              content:
                  'You are a strict loop stop-condition judge. Reply with '
                  'exactly MET if the condition has been met by the latest '
                  'result, or NOT_MET if not. Never reply with anything else.',
            ),
            ChatMessage(
              role: ChatRole.user,
              content: 'Stop condition: $condition\n\nLatest result:\n$reply',
            ),
          ],
          params: const GenerationParams(temperature: 0, maxTokens: 12),
        ),
        const Duration(seconds: 60),
      );
      final v = verdict.trim().toUpperCase();
      return v.contains('NOT_MET') ? false : v.contains('MET');
    } catch (_) {
      // Fail-open on judge errors so a transient blip never stops a loop.
      return false;
    }
  }

  // ---------------------------------------------------------------------
  // Mixture of Agents (/moa — Hermes mixture-of-agents.md port)
  // ---------------------------------------------------------------------

  Future<bool> _moaCommand(String command, String args) async {
    final store = _ref.read(moaPresetStoreProvider);
    List<MoaPreset> presets = const [];
    try {
      presets = await store.list();
    } catch (_) {}
    if (!mounted) return false;

    final trimmed = args.trim();
    final lower = trimmed.toLowerCase();
    if (lower == 'list') {
      if (presets.isEmpty) {
        return _replyLocally(
          command,
          'No Mixture of Agents presets saved yet. Open Settings → Mixture of '
          'Agents to add 1–4 reference models from your LM Studio server.',
        );
      }
      final activeId = _ref.read(settingsProvider).moaActivePresetId;
      String activeName = 'off';
      if (activeId != null) {
        for (final p in presets) {
          if (p.id == activeId) activeName = p.name;
        }
      }
      final lines = [
        'Mixture of Agents presets (active mode: $activeName):',
        for (final p in presets)
          '- ${p.name}: ${p.referenceModelIds.length} advisors → '
              '${p.aggregatorModelId ?? 'active chat model'}',
        '',
        'Use `/moa <prompt>` with the active preset or `/moa <preset name>: <prompt>` to choose one.',
      ];
      return _replyLocally(command, lines.join('\n'));
    }
    if (trimmed.isEmpty) {
      return _replyLocally(
        command,
        'Mixture of Agents consults several models in parallel, then your '
        'chat model synthesizes their answers and keeps full tool access.\n\n'
        '- `/moa <prompt>` — run once with your active/default preset\n'
        '- `/moa <preset name>: <prompt>` — pick a preset for this prompt\n'
        '- `/moa list` — list saved presets\n'
        '- Settings → Mixture of Agents creates presets and toggles MoA for '
        'every turn.',
      );
    }

    MoaPreset? preset;
    var prompt = trimmed;
    for (final p in presets) {
      final pName = p.name.toLowerCase();
      if (lower.startsWith('$pName: ')) {
        preset = p;
        prompt = trimmed.substring(p.name.length + 2).trim();
        break;
      }
    }
    if (preset == null) {
      final activeId = _ref.read(settingsProvider).moaActivePresetId;
      if (activeId != null) {
        for (final p in presets) {
          if (p.id == activeId) preset = p;
        }
      }
      preset ??= presets.isNotEmpty ? presets.first : null;
    }

    if (preset == null) {
      return _replyLocally(
        command,
        'No Mixture of Agents presets configured yet. Open Settings → Mixture '
        'of Agents, create a preset with 1–4 reference models, then run /moa <prompt>.',
      );
    }
    if (preset.referenceModelIds.isEmpty) {
      return _replyLocally(
        command,
        'Preset "${preset.name}" has no reference models. Add reference models '
        'in Settings → Mixture of Agents first.',
      );
    }
    if (prompt.isEmpty) {
      return _replyLocally(command, 'Add a prompt after /moa.');
    }
    return send(prompt, moaPresetOverride: preset);
  }

  int _lastUserMessageIndex(List<ChatMessage> history) {
    for (var i = history.length - 1; i >= 0; i--) {
      if (history[i].role == ChatRole.user) return i;
    }
    return -1;
  }

  Future<({String contextBlock, String summaryNote})> _runMoaAdvisorFanOut(
    MoaPreset preset, {
    required List<ChatMessage> history,
    required String userPrompt,
    required int op,
  }) async {
    final anchorIdx = _lastUserMessageIndex(history);
    final prior = anchorIdx >= 0 ? history.sublist(0, anchorIdx) : history;
    final refMessages = buildMoaReferenceMessages(
      conversation: filterConversationForMoa(prior),
      userPrompt: userPrompt,
    );
    final refIds = preset.referenceModelIds
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toSet()
        .take(4)
        .toList(growable: false);
    final engine = _ref.read(engineProvider);
    const timeout = Duration(seconds: 120);
    final results = await Future.wait([
      for (final id in refIds) () async {
        try {
          final text = await _collectReflection(
            engine,
            ChatRequest(
              messages: refMessages,
              params: GenerationParams(
                temperature: preset.referenceTemperature ?? 0.5,
                maxTokens: 700,
              ),
              modelOverride: id,
            ),
            timeout,
          );
          final clean = text.trim();
          return MapEntry(id, clean.isEmpty ? null : clean);
        } catch (_) {
          return MapEntry(id, null);
        }
      }(),
    ]);
    if (!mounted || op != _opId) {
      return (contextBlock: '', summaryNote: 'MoA cancelled');
    }
    final outputs = <String, String>{};
    for (final e in results) {
      final v = e.value;
      if (v != null) outputs[e.key] = v;
    }
    final agg = preset.aggregatorModelId;
    final note = 'MoA ${preset.name}: ${outputs.length}/${refIds.length} '
        'advisor perspectives used${agg == null ? '' : ' → $agg'}';
    return (
      contextBlock: buildMoaAdvisorContext(
        userPrompt: userPrompt,
        referenceOutputs: outputs,
      ),
      summaryNote: note,
    );
  }

  // ---------------------------------------------------------------------
  // `todo` agent plan tool
  // ---------------------------------------------------------------------

  Future<void> _persistTodos() async {
    final cid = state.conversationId;
    if (cid != null && cid >= 0 && !state.incognito) {
      await _ref
          .read(conversationExtrasProvider)
          .writeTodos(cid, [for (final t in state.todos) t.toJson()]);
    }
  }

  static String _formatTodos(List<AgentTodoItem> items) {
    final buffer = StringBuffer();
    for (var i = 0; i < items.length; i++) {
      final t = items[i];
      final mark = switch (t.status) {
        'completed' => 'x',
        'in_progress' => '>',
        'cancelled' => '-',
        _ => ' ',
      };
      buffer.writeln('${i + 1}. [$mark] ${t.content}');
    }
    return buffer.toString().trim();
  }

  Future<String> _executeTodoTool(Map<String, dynamic> arguments) async {
    final rawItems = arguments['items'];
    var action = (arguments['action'] ?? '').toString().trim().toLowerCase();
    if (action.isEmpty) action = rawItems is List ? 'set' : 'view';

    switch (action) {
      case 'view':
        return state.todos.isEmpty
            ? 'Agent plan is empty. Use action "set" with items to create a plan.'
            : 'Current agent plan (${state.todos.length} steps):\n${_formatTodos(state.todos)}';
      case 'clear':
        state = state.copyWith(todos: const []);
        await _persistTodos();
        return 'Agent plan cleared.';
      case 'set':
        if (rawItems is! List || rawItems.isEmpty) {
          throw const BuiltinToolException(
            'todo set needs a non-empty items array of steps.',
          );
        }
        final parsed = <AgentTodoItem>[];
        for (final raw in rawItems) {
          if (raw is String) {
            if (raw.trim().isNotEmpty) {
              parsed.add(AgentTodoItem(content: raw.trim()));
            }
          } else if (raw is Map) {
            final text = (raw['content'] ?? raw['text'] ?? raw['title'] ?? '')
                .toString()
                .trim();
            if (text.isNotEmpty) {
              parsed.add(
                AgentTodoItem(
                  content: text,
                  status: AgentTodoItem.normalizeStatus(raw['status']),
                ),
              );
            }
          }
          if (parsed.length >= 30) break;
        }
        if (parsed.isEmpty) {
          throw const BuiltinToolException('todo set steps cannot all be empty.');
        }
        state = state.copyWith(todos: parsed);
        await _persistTodos();
        return 'Agent plan set (${parsed.length} steps):\n${_formatTodos(parsed)}';
      case 'update':
        final list = [...state.todos];
        if (list.isEmpty) {
          throw const BuiltinToolException(
            'Agent plan is empty — create one with todo action "set" first.',
          );
        }
        void updateOne(Map<String, dynamic> argsMap) {
          final rawIndex = argsMap['index'] ?? argsMap['id'];
          int? idx;
          if (rawIndex is num) {
            idx = rawIndex.toInt() - 1;
          } else if (rawIndex != null) {
            final parsedIdx = int.tryParse(rawIndex.toString());
            if (parsedIdx != null) idx = parsedIdx - 1;
          }
          if (idx == null || idx < 0 || idx >= list.length) {
            throw BuiltinToolException(
              'No plan step at index $rawIndex. Valid 1-based range is 1..${list.length}.',
            );
          }
          final current = list[idx];
          final newText = argsMap['content']?.toString().trim() ?? '';
          final newStatus = argsMap['status'] != null
              ? AgentTodoItem.normalizeStatus(argsMap['status'])
              : current.status;
          list[idx] = current.copyWith(
            content: newText.isEmpty ? null : newText,
            status: newStatus,
          );
        }

        if (rawItems is List && rawItems.isNotEmpty) {
          for (final raw in rawItems) {
            if (raw is Map) {
              updateOne(Map<String, dynamic>.from(raw));
            }
          }
        } else {
          updateOne(arguments);
        }
        state = state.copyWith(todos: list);
        await _persistTodos();
        return 'Agent plan updated:\n${_formatTodos(list)}';
      default:
        throw BuiltinToolException('Unknown todo action "$action".');
    }
  }

  void cycleTodoItem(int index) {
    if (index < 0 || index >= state.todos.length) return;
    final list = [...state.todos];
    final nextStatus = switch (list[index].status) {
      'pending' => 'in_progress',
      'in_progress' => 'completed',
      _ => 'pending',
    };
    list[index] = list[index].copyWith(status: nextStatus);
    state = state.copyWith(todos: list);
    unawaited(_persistTodos());
  }

  Future<void> clearTodos() async {
    state = state.copyWith(todos: const []);
    await _persistTodos();
  }

  // ---------------------------------------------------------------------
  // `skill_manage` (Hermes skill self-management) and `/refine` review loop
  // ---------------------------------------------------------------------

  Future<String> _executeSkillManageTool(
    Map<String, dynamic> arguments,
    NotebookService service,
  ) async {
    final action = (arguments['action'] ?? '').toString().trim().toLowerCase();
    final name = (arguments['name'] ?? '').toString().trim();
    if (name.isEmpty) {
      throw const BuiltinToolException('skill_manage needs a skill name.');
    }
    final desc = (arguments['description'] ?? '').toString().trim();
    final instructions = (arguments['instructions'] ?? arguments['content'] ?? '')
        .toString();
    final overwrite = arguments['overwrite'] == true;
    final existing = await service.loadSkill(name);

    switch (action) {
      case 'view':
        if (existing == null) return 'Skill "$name" was not found.';
        await service.recordSkillUse(existing.slug);
        return 'Skill: ${existing.name} (${existing.slug})\n'
            '${existing.description}\n\n${existing.body}';
      case 'create':
        if (desc.isEmpty || instructions.trim().isEmpty) {
          throw const BuiltinToolException(
            'skill_manage create needs description and instructions.',
          );
        }
        if (existing != null && !overwrite) {
          return 'A skill named "${existing.slug}" already exists. Use action '
              '"patch" to improve it, or pass overwrite=true to replace it.';
        }
        final saved = await service.saveSkill(
          slug: existing?.slug,
          name: name,
          description: desc,
          body: instructions,
        );
        return 'Created skill "${saved.name}" (${saved.slug}). Keep it focused '
            'on reusable steps and pitfalls.';
      case 'patch':
        if (existing == null) {
          return 'Skill "$name" does not exist — cannot patch. Use action "create" first.';
        }
        final oldText = (arguments['old_text'] ?? '').toString();
        final newText = (arguments['new_text'] ?? '').toString();
        if (oldText.isEmpty) {
          if (instructions.trim().isEmpty || !overwrite) {
            throw const BuiltinToolException(
              'skill_manage patch needs old_text and new_text, or '
              'overwrite=true with full instructions.',
            );
          }
          await service.saveSkill(
            slug: existing.slug,
            name: existing.name,
            description: desc.isEmpty ? existing.description : desc,
            body: instructions,
          );
          return 'Replaced instructions of skill "${existing.name}" '
              '(${existing.slug}).';
        }
        await service.patchSkill(
          name: name,
          oldText: oldText,
          newText: newText,
          description: desc.isEmpty ? null : desc,
        );
        return 'Patched skill "${existing.name}" (${existing.slug}). Future '
            'load_skill calls get the updated steps.';
      case 'delete':
        if (existing == null) return 'Skill "$name" was not found.';
        await service.deleteSkill(existing.slug);
        return 'Deleted skill "${existing.name}" (${existing.slug}).';
      default:
        throw BuiltinToolException(
          'Unknown skill_manage action "$action". Use create, patch, delete, or view.',
        );
    }
  }

  void dismissAgentNotice() {
    state = state.copyWith(clearAgentNotice: true);
  }

  void dismissPendingReview() {
    state = state.copyWith(clearPendingReview: true);
  }

  Future<bool> _setGoalText(String command, String text) async {
    _goalAutoTurns = 0;
    final accepted = await _replyLocally(
      command,
      'Goal set: $text\n\nAfter each clean reply a small judge decides whether '
      'the goal is done. If not, the model automatically continues (up to '
      '$maxGoalAutoTurns turns). Pause with /goal pause or stop with /goal clear.',
    );
    if (!mounted) return accepted;
    state = state.copyWith(
      goal: text,
      goalPaused: false,
      clearAgentNotice: true,
    );
    await _persistGoalNow();
    return accepted;
  }

  Future<bool> _goalStatusReply(String command) {
    final active = state.goal?.trim() ?? '';
    return _replyLocally(
      command,
      active.isEmpty
          ? 'No active goal. Use /goal <what to accomplish> to set one.'
          : 'Active goal: $active\n\n'
              '- Automatic turns used: $_goalAutoTurns of $maxGoalAutoTurns\n'
              '- Status: ${state.goalPaused ? 'paused' : 'running'}\n'
              '- Use /goal pause, /goal resume, or /goal clear.',
    );
  }

  ContextReferenceExpander _buildContextExpander() {
    final settings = _ref.read(settingsProvider);
    final executor = _ref.read(builtinToolExecutorProvider);
    return ContextReferenceExpander(
      fetchUrlText: (url) => executor.execute(
        name: 'fetch',
        arguments: {'url': url, 'max_chars': 20000},
        searchProvider: settings.searchProvider,
        searxngUrl: settings.searxngUrl,
        searchApiKey: switch (settings.searchProvider) {
          WebSearchProvider.tavily => settings.tavilyApiKey,
          WebSearchProvider.brave => settings.braveApiKey,
          _ => null,
        },
      ),
      loadNote: _loadNoteForReference,
      loadSkillBody: _loadSkillForReference,
      searchChatContext: (q) => _searchChatHistory({'query': q, 'limit': 8}),
    );
  }

  Future<String?> _loadNoteForReference(String query) async {
    final settings = _ref.read(settingsProvider);
    if (!settings.notebookEnabled) return null;
    try {
      final service = _ref.read(notebookServiceProvider);
      final lower = query.trim().toLowerCase();
      if (lower == 'reminders' || lower == 'reminders.md') {
        final text = await service.readRemindersDocument();
        return text.trim().isEmpty ? null : text;
      }
      final doc = await service.readNote(query.trim());
      if (!doc.isEmpty) return '${doc.file}\n\n${doc.content}';
      final hits = await service.searchNotes(query.trim(), limit: 5);
      if (hits.isEmpty) return null;
      return [
        'Notebook search matches for "$query":',
        for (final h in hits) '- ${h.file} (line ${h.line}): ${h.text}',
      ].join('\n');
    } catch (_) {
      return null;
    }
  }

  Future<String?> _loadSkillForReference(String query) async {
    final settings = _ref.read(settingsProvider);
    if (!settings.notebookEnabled) return null;
    try {
      final service = _ref.read(notebookServiceProvider);
      final skill = await service.loadSkill(query.trim());
      if (skill == null) return null;
      await service.recordSkillUse(skill.slug);
      return '# Skill: ${skill.name}\n${skill.description}\n\n${skill.body}';
    } catch (_) {
      return null;
    }
  }

  Future<bool> requestLearningReview({
    String focus = '',
    String commandText = '',
  }) async {
    if (state.isGenerating) return false;
    if (state.incognito) {
      return _replyLocally(
        commandText.isEmpty ? '/refine' : commandText,
        'Session review saves memory facts and skills, which are off in '
        'incognito chats. Turn off incognito to use /refine.',
      );
    }
    final active = _requireActiveModel();
    if (active == null) return true;
    final fromSlash = commandText.trim().isNotEmpty;
    final op = ++_opId;
    state = state.copyWith(isGenerating: true, clearError: true);
    try {
      await _ref.read(engineProvider).loadModel(active.toModelInfo());
      if (!mounted || op != _opId) return true;
      final proposal = await buildLearningReview(
        focus: focus.trim().isEmpty ? null : focus.trim(),
      );
      if (!mounted || op != _opId) return true;
      _toolTurnsSinceReview = 0;
      if (!fromSlash) {
        state = state.copyWith(
          isGenerating: false,
          pendingReview: proposal.itemCount > 0 ? proposal : null,
          clearPendingReview: proposal.itemCount == 0,
          agentNotice: proposal.itemCount > 0
              ? 'Learning review found ${proposal.itemCount} suggestion(s).'
              : 'Learning review found nothing new to save yet.',
        );
        return true;
      }
      final summary = proposal.itemCount == 0
          ? 'Reviewed this session — nothing durable enough to save right now. '
              'Memory, profile, and skills were left unchanged.'
          : 'Session review found ${proposal.itemCount} candidate update(s) '
              '(summary: ${proposal.summary.isEmpty ? 'review complete' : proposal.summary}).\n\n'
              '- Memory facts: ${proposal.memoryFacts.length}\n'
              '- Profile facts: ${proposal.userFacts.length}\n'
              '- Skill creates: ${proposal.skillCreates.length}\n'
              '- Skill patches: ${proposal.skillPatches.length}\n\n'
              'Tap "Review suggestions" above the composer to choose what to save. '
              'Nothing has been written yet.';
      final ok = await _replyLocally(commandText, summary);
      if (mounted) {
        state = state.copyWith(
          pendingReview: proposal.itemCount > 0 ? proposal : null,
          clearPendingReview: proposal.itemCount == 0,
        );
      }
      return ok;
    } catch (e) {
      if (mounted && op == _opId) {
        state = state.copyWith(
          isGenerating: false,
          error: 'Could not run session review: $e',
        );
      }
      return true;
    }
  }

  Future<void> _runBackgroundLearningReview(int op) async {
    if (!mounted || op != _opId || state.isGenerating || state.incognito) {
      return;
    }
    try {
      final proposal = await buildLearningReview(focus: null);
      if (!mounted || op != _opId || state.isGenerating) return;
      if (proposal.itemCount > 0) {
        state = state.copyWith(
          pendingReview: proposal,
          agentNotice: 'Background review found ${proposal.itemCount} memory/skill '
              'suggestion(s) — tap Review to inspect.',
        );
      }
    } catch (_) {
      // Background nudges are best-effort and silent on failure.
    }
  }

  Future<LearningReviewProposal> buildLearningReview({String? focus}) async {
    final engine = _ref.read(engineProvider);
    final settings = _ref.read(settingsProvider);
    final recent = state.messages
        .where((m) => !m.isStreaming && m.content.trim().isNotEmpty)
        .toList();
    final tail = recent.length > 14 ? recent.sublist(recent.length - 14) : recent;
    final transcript = StringBuffer();
    var totalChars = 0;
    for (final m in tail) {
      var text = m.content.trim();
      if (text.length > 1500) text = '${text.substring(0, 1500)}…';
      if (totalChars + text.length > 18000) break;
      totalChars += text.length;
      transcript.writeln('${m.role.name.toUpperCase()}: $text\n');
    }

    var skillsSection = '';
    if (settings.notebookEnabled) {
      try {
        final skills = await _ref.read(notebookServiceProvider).listSkills();
        if (skills.isNotEmpty) {
          final b = StringBuffer(
            '\n\nExisting skills (prefer patching over creating near-duplicates):',
          );
          for (final s in skills.take(30)) {
            b.writeln('- ${s.name} (${s.slug}): ${s.description}');
            final snippet = s.body.length > 600
                ? s.body.substring(0, 600)
                : s.body;
            b.writeln('  Current steps excerpt: $snippet');
          }
          skillsSection = b.toString();
        }
      } catch (_) {}
    }

    final raw = await _collectReflection(
      engine,
      ChatRequest(
        messages: [
          const ChatMessage(
            role: ChatRole.system,
            content: 'You are Hermes\'s background self-improvement reviewer. '
                'Review the session for DURABLE, cross-session lessons worth saving. '
                'Rules:\n'
                '- Lessons, not logs: generalizable rules with the why, never '
                'PR/issue numbers, dates, or one-off task narration.\n'
                '- userFacts: stable facts about the user (preferences, setup, '
                'hardware, working style).\n'
                '- memoryFacts: project/environment facts (servers, ports, '
                'conventions, recurring pitfalls).\n'
                '- skillCreates: only for a non-trivial multi-step procedure '
                'that worked well or a pitfall that cost several attempts.\n'
                '- skillPatches: improve an EXISTING skill when a new pitfall '
                'or user correction applies to it; old_text may be an exact '
                'substring from its excerpt or empty to append a lesson.\n'
                '- Only propose items with clear evidence in the transcript. '
                'Empty arrays are a good answer when nothing durable happened.\n'
                'Reply with ONLY a JSON object with keys: summary (string), '
                'userFacts (string array), memoryFacts (string array), '
                'skillCreates (array of {name, description, instructions}), '
                'skillPatches (array of {name, old_text, new_text}).',
          ),
          ChatMessage(
            role: ChatRole.user,
            content: '${focus != null ? 'Review focus from user: $focus\n\n' : ''}'
                'Recent transcript:\n$transcript$skillsSection',
          ),
        ],
        params: const GenerationParams(temperature: 0.1, maxTokens: 1800),
      ),
      const Duration(seconds: 120),
    );

    Map<String, dynamic>? obj;
    final start = raw.indexOf('{');
    final stop = raw.lastIndexOf('}');
    if (start >= 0 && stop > start) {
      try {
        final decoded = jsonDecode(raw.substring(start, stop + 1));
        if (decoded is Map<String, dynamic>) obj = decoded;
      } catch (_) {}
    }
    if (obj == null) {
      return const LearningReviewProposal(
        summary: 'Model did not return structured review JSON',
      );
    }

    List<String> strList(Object? v, {int max = 6}) {
      if (v is! List) return const [];
      final out = <String>[];
      for (final e in v) {
        final t = e?.toString().trim() ?? '';
        if (t.isEmpty) continue;
        out.add(t.length > 220 ? '${t.substring(0, 220)}…' : t);
        if (out.length >= max) break;
      }
      return out;
    }

    final creates = <LearningSkillCreate>[];
    final rawCreates = obj['skillCreates'];
    if (rawCreates is List && settings.notebookEnabled) {
      for (final c in rawCreates) {
        if (c is! Map || creates.length >= 3) continue;
        final n = c['name']?.toString().trim() ?? '';
        final d = c['description']?.toString().trim() ?? '';
        final inst = c['instructions']?.toString().trim() ?? '';
        if (n.isEmpty || d.isEmpty || inst.isEmpty) continue;
        creates.add(
          LearningSkillCreate(
            name: n,
            description: d.length > 200 ? d.substring(0, 200) : d,
            instructions: inst.length > 7500 ? inst.substring(0, 7500) : inst,
          ),
        );
      }
    }

    final patches = <LearningSkillPatch>[];
    final rawPatches = obj['skillPatches'];
    if (rawPatches is List && settings.notebookEnabled) {
      for (final p in rawPatches) {
        if (p is! Map || patches.length >= 3) continue;
        final n = p['name']?.toString().trim() ?? '';
        final nt = (p['new_text'] ?? p['instructions'] ?? '').toString().trim();
        if (n.isEmpty || nt.isEmpty) continue;
        patches.add(
          LearningSkillPatch(
            name: n,
            oldText: (p['old_text'] ?? '').toString(),
            newText: nt.length > 4000 ? nt.substring(0, 4000) : nt,
          ),
        );
      }
    }

    return LearningReviewProposal(
      summary: obj['summary']?.toString().trim() ?? '',
      userFacts: strList(obj['userFacts']),
      memoryFacts: strList(obj['memoryFacts']),
      skillCreates: creates,
      skillPatches: patches,
    );
  }

  Future<String> applyLearningReviewSelection({
    List<String> memoryFacts = const [],
    List<String> userFacts = const [],
    List<LearningSkillCreate> skillCreates = const [],
    List<LearningSkillPatch> skillPatches = const [],
  }) async {
    final memoryController = _ref.read(assistantMemoryProvider.notifier);
    final notebook = _ref.read(notebookServiceProvider);
    var saved = 0;
    final warnings = <String>[];

    for (final fact in memoryFacts) {
      try {
        await memoryController.addEntry(MemoryTarget.memory, fact);
        saved++;
      } catch (e) {
        warnings.add('memory fact skipped: $e');
      }
    }
    for (final fact in userFacts) {
      try {
        await memoryController.addEntry(MemoryTarget.user, fact);
        saved++;
      } catch (e) {
        warnings.add('profile fact skipped: $e');
      }
    }
    for (final create in skillCreates) {
      try {
        final existing = await notebook.loadSkill(create.name);
        await notebook.saveSkill(
          slug: existing?.slug,
          name: create.name,
          description: create.description,
          body: create.instructions,
        );
        saved++;
      } on NotebookException catch (e) {
        warnings.add('skill "${create.name}" skipped: ${e.message}');
      }
    }
    for (final patch in skillPatches) {
      try {
        final existing = await notebook.loadSkill(patch.name);
        if (existing == null) {
          warnings.add('skill "${patch.name}" no longer exists');
          continue;
        }
        final String nextBody;
        final oldT = patch.oldText;
        if (oldT.isNotEmpty &&
            existing.body.contains(oldT) &&
            existing.body.indexOf(oldT) == existing.body.lastIndexOf(oldT)) {
          nextBody = existing.body.replaceFirst(oldT, patch.newText);
        } else if (existing.body.contains(patch.newText)) {
          nextBody = existing.body;
        } else {
          nextBody =
              '${existing.body}\n\n## Lessons from review\n- ${patch.newText}';
        }
        await notebook.saveSkill(
          slug: existing.slug,
          name: existing.name,
          description: existing.description,
          body: nextBody,
        );
        saved++;
      } on NotebookException catch (e) {
        warnings.add('skill patch "${patch.name}" skipped: ${e.message}');
      }
    }

    dismissPendingReview();
    _toolTurnsSinceReview = 0;
    final base = 'Applied $saved selected update(s) (reviewed by you).';
    return warnings.isEmpty
        ? base
        : '$base\n\nSkipped:\n${warnings.map((w) => '- $w').join('\n')}';
  }

  @override
  void dispose() {
    _stopLoopTimer();
    _promptDebounce?.cancel();
    _subscription?.cancel();
    super.dispose();
  }
}

final chatControllerProvider = StateNotifierProvider<ChatController, ChatState>(
  (ref) => ChatController(ref),
);
