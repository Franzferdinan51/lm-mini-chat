import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';

import '../../data/chat_db.dart';
import '../../services/attachment_service.dart';
import '../../services/document_service.dart';
import '../../services/embedding_service.dart';
import '../../services/voice_service.dart';
import '../../services/inference_engine.dart';
import '../../services/mcp_tools.dart';
import '../../services/notebook_service.dart';
import '../../services/prompt_library.dart';
import '../../services/reflection_service.dart';
import '../../services/system_profiles.dart';
import '../../state/mcp_provider.dart';
import '../../state/providers.dart';
import '../../theme/app_theme.dart';
import '../../utils/time_format.dart';
import '../../widgets/reflection_dialog.dart';
import '../../widgets/agent_cards.dart';
import '../../widgets/rich_message.dart';
import '../../widgets/system_profile_sheets.dart';
import 'chat_controller.dart';

class ChatScreen extends ConsumerStatefulWidget {
  const ChatScreen({super.key});

  @override
  ConsumerState<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends ConsumerState<ChatScreen>
    with WidgetsBindingObserver {
  final _composer = TextEditingController();
  final _systemPrompt = TextEditingController();
  final _scroll = ScrollController();

  /// Unsent composer text per conversation for this session, so switching
  /// chats (or starting a new one) never drops what the user typed.
  final Map<String, String> _drafts = {};
  String _draftKey = 'new';
  bool _sending = false;
  bool _reflecting = false;

  String _draftKeyFor(int? conversationId, bool incognito) =>
      conversationId == null
          ? (incognito ? 'new-incognito' : 'new')
          : 'chat-$conversationId';

  void _saveCurrentDraft() {
    final text = _composer.text;
    if (text.isEmpty) {
      _drafts.remove(_draftKey);
    } else {
      _drafts[_draftKey] = text;
    }
  }

  void _setComposerText(String text) {
    if (_composer.text == text) return;
    _composer.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  /// Attachments staged for the next outgoing message.
  final List<ChatAttachment> _attachments = [];

  /// Document staged for the next outgoing message (F14): its extracted
  /// text, pre-chunked. Shown as a "document context" chip above the
  /// composer until the next send carries it (or it is removed).
  ExtractedDocument? _pendingDocument;
  List<String> _pendingChunks = const [];

  /// F12 voice state: dictation is live, the composer text as it was when
  /// dictation started (interim results are appended to it), and the
  /// reply currently being read aloud (by content, for the bubble icon).
  bool _listening = false;
  String _dictationBase = '';
  String? _speakingContent;

  Future<void> _toggleDictation() async {
    final voice = ref.read(voiceServiceProvider);
    if (_listening) {
      await voice.stopDictation();
      if (mounted) setState(() => _listening = false);
      return;
    }
    _dictationBase = _composer.text;
    final started = await voice.startDictation(
      onResult: (words, isFinal) {
        if (!mounted) return;
        final base = _dictationBase;
        final separator =
            base.isEmpty || base.endsWith(' ') || words.isEmpty ? '' : ' ';
        final next = '$base$separator$words';
        _composer.text = next;
        _composer.selection = TextSelection.collapsed(offset: next.length);
        if (isFinal) _dictationBase = next;
      },
      onDone: () {
        if (mounted && _listening) setState(() => _listening = false);
      },
    );
    if (!mounted) return;
    setState(() => _listening = started);
    if (!started) {
      _showAttachmentMessage(
        'Dictation is not available on this device, or microphone '
        'permission was denied.',
      );
    }
  }

  Future<void> _toggleSpeak(UiMessage message) async {
    final voice = ref.read(voiceServiceProvider);
    if (_speakingContent == message.content) {
      await voice.stopSpeaking();
      if (mounted) setState(() => _speakingContent = null);
      return;
    }
    setState(() => _speakingContent = message.content);
    await voice.speak(speechTextFor(message.content));
    // Playback finished (or was stopped by the engine): clear the icon
    // if this reply is still the marked one.
    if (mounted && _speakingContent == message.content) {
      setState(() => _speakingContent = null);
    }
  }

  /// Follow new tokens only while the user is sitting at the bottom of the
  /// list — scrolling up to re-read earlier messages must not be yanked
  /// back down on every streamed token.
  bool _stickToBottom = true;
  bool _showJumpToBottom = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scroll.addListener(_onScroll);
    _systemPrompt.text = ref.read(chatControllerProvider).systemPrompt;
    final initialChat = ref.read(chatControllerProvider);
    _draftKey = _draftKeyFor(initialChat.conversationId, initialChat.incognito);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(chatControllerProvider.notifier).toolApprovalHandler =
          _approveToolCall;
      ref.read(chatControllerProvider.notifier).resumePending();
      unawaited(_syncInitialProfile());
    });
  }

  /// If a saved profile was active, apply it to the blank chat shown on
  /// startup once profiles have loaded from secure storage.
  Future<void> _syncInitialProfile() async {
    await ref.read(systemProfilesProvider.notifier).ready;
    if (!mounted) return;
    final chat = ref.read(chatControllerProvider);
    final active = ref.read(systemProfilesProvider).active;
    if (chat.conversationId != null || chat.messages.isNotEmpty) return;
    if (chat.systemPrompt == duckBotSystemPrompt || chat.systemPrompt.isEmpty) {
      if (active.prompt != chat.systemPrompt) {
        ref
            .read(chatControllerProvider.notifier)
            .setSystemPrompt(active.prompt);
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      // If the stream was killed while suspended in the background, pick the
      // unanswered conversation back up automatically.
      ref.read(chatControllerProvider.notifier).resumePending();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _composer.dispose();
    _systemPrompt.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final pos = _scroll.position;
    _stickToBottom = (pos.maxScrollExtent - pos.pixels) < 160;
    final show = !_stickToBottom;
    if (show != _showJumpToBottom && mounted) {
      setState(() => _showJumpToBottom = show);
    }
  }

  void _scrollToBottom({bool animate = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      final target = _scroll.position.maxScrollExtent;
      if (animate) {
        _scroll.animateTo(
          target,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
        );
      } else {
        _scroll.jumpTo(target);
      }
    });
  }

  /// Ask before an MCP connector performs an action. "Always allow" is
  /// remembered per server/tool in secure storage.
  Future<bool> _approveToolCall(McpToolApprovalRequest request) async {
    if (!mounted) return false;
    final decision = await showDialog<_ToolApproval>(
      context: context,
      builder: (dialogContext) {
        final scheme = Theme.of(dialogContext).colorScheme;
        return AlertDialog(
          title: const Text('Allow tool action?'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${request.serverId} · ${request.toolName}',
                style: Theme.of(dialogContext)
                    .textTheme
                    .titleSmall
                    ?.copyWith(color: scheme.primary),
              ),
              const SizedBox(height: 8),
              const Text('The model wants to run this connector tool with:'),
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                constraints: const BoxConstraints(maxHeight: 180),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: SingleChildScrollView(
                  child: SelectableText(
                    const JsonEncoder.withIndent('  ')
                        .convert(request.arguments),
                    style:
                        const TextStyle(fontFamily: 'monospace', fontSize: 12),
                  ),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () =>
                  Navigator.of(dialogContext).pop(_ToolApproval.deny),
              child: const Text('Deny'),
            ),
            TextButton(
              onPressed: () =>
                  Navigator.of(dialogContext).pop(_ToolApproval.once),
              child: const Text('Allow once'),
            ),
            FilledButton(
              onPressed: () =>
                  Navigator.of(dialogContext).pop(_ToolApproval.always),
              child: const Text('Always allow'),
            ),
          ],
        );
      },
    );
    if (decision == _ToolApproval.always) {
      await ref
          .read(mcpControllerProvider.notifier)
          .approveTool(request.serverId, request.toolName);
      return true;
    }
    return decision == _ToolApproval.once;
  }

  Future<void> _send() async {
    final text = _composer.text;
    final staged = List<ChatAttachment>.from(_attachments);
    final pendingDoc = _pendingDocument;
    final pendingChunks = _pendingChunks;
    if (text.trim().isEmpty && staged.isEmpty && pendingDoc == null) return;
    // F14: a staged document rides at the head of the outgoing message as
    // a structured, chunked context block.
    var outgoing = text;
    if (pendingDoc != null) {
      final context = DocumentService.formatDocumentContext(
        pendingDoc.name,
        pendingChunks,
      );
      outgoing = text.trim().isEmpty
          ? '$context\n\nSummarize this document.'
          : '$context\n\n$text';
      setState(() {
        _pendingDocument = null;
        _pendingChunks = const [];
      });
    }
    _stickToBottom = true;
    // Detach in-flight attachments from the staged list BEFORE calling send:
    // creating a new conversation changes conversationId, which triggers
    // _clearStagedAttachments. If those files were still considered staged
    // they would be deleted right out from under the message being sent.
    if (staged.isNotEmpty) {
      setState(() {
        _attachments.removeWhere(
          (a) => staged.any((s) => s.path == a.path),
        );
      });
    }
    _sending = true;
    final accepted = await ref
        .read(chatControllerProvider.notifier)
        .send(outgoing, attachments: staged);
    _sending = false;
    if (!mounted) return;
    if (accepted) {
      // Only clear the draft once accepted, and only if the user has not
      // already typed/changed something new in the meantime.
      if (_composer.text == text) {
        _composer.clear();
        _drafts.remove(_draftKey);
      }
    } else if (staged.isNotEmpty || pendingDoc != null) {
      // Send was rejected (e.g. no model selected): put the picks back so
      // the user can retry without re-picking them.
      setState(() {
        for (final attachment in staged) {
          if (!_attachments.any((a) => a.path == attachment.path)) {
            _attachments.add(attachment);
          }
        }
        if (pendingDoc != null && _pendingDocument == null) {
          _pendingDocument = pendingDoc;
          _pendingChunks = pendingChunks;
        }
      });
    }
  }

  Future<void> _pickAttachment() async {
    final source = await showModalBottomSheet<_AttachSource>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.photo_library_outlined),
                title: const Text('Photo library'),
                onTap: () =>
                    Navigator.of(sheetContext).pop(_AttachSource.images),
              ),
              ListTile(
                leading: const Icon(Icons.photo_camera_outlined),
                title: const Text('Camera'),
                onTap: () =>
                    Navigator.of(sheetContext).pop(_AttachSource.camera),
              ),
              ListTile(
                leading: const Icon(Icons.description_outlined),
                title: const Text('Document'),
                subtitle:
                    const Text('PDF, DOCX or text — inserts extracted text'),
                onTap: () =>
                    Navigator.of(sheetContext).pop(_AttachSource.document),
              ),
              ListTile(
                leading: const Icon(Icons.videocam_outlined),
                title: const Text('Video'),
                subtitle: const Text(
                    'Sent as a preview frame (LM Studio compatible)'),
                onTap: () =>
                    Navigator.of(sheetContext).pop(_AttachSource.video),
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
    if (source == null || !mounted) return;
    // F6: when the active model is KNOWN to lack vision, say so plainly
    // instead of letting the server reject the image later. Unknown
    // capability never blocks (older servers report nothing).
    if (source != _AttachSource.document) {
      final active = ref.read(serverModelsProvider).activeModel;
      if (active != null && active.visionKnownUnsupported) {
        _showAttachmentMessage(
          '${active.id} can\'t receive images or video — it is not a '
          'vision model. Switch to a vision model to attach pictures.',
        );
        return;
      }
    }
    try {
      final service = ref.read(attachmentServiceProvider);
      List<ChatAttachment> picked = const [];
      switch (source) {
        case _AttachSource.images:
          picked = await service.pickImages();
        case _AttachSource.camera:
          final one = await service.pickCameraImage();
          if (one != null) picked = [one];
        case _AttachSource.video:
          final one = await service.pickVideo();
          if (one != null) picked = [one];
        case _AttachSource.document:
          await _pickDocument();
          return;
      }
      if (!mounted || picked.isEmpty) return;
      final rejected = <ChatAttachment>[];
      String? rejectionMessage;
      setState(() {
        for (final attachment in picked) {
          if (attachment.isVideo) {
            if (_attachments.any((a) => a.isVideo)) {
              rejected.add(attachment);
              rejectionMessage = 'Only one video per message.';
              continue;
            }
            _attachments.add(attachment);
          } else {
            if (_attachments.where((a) => a.isImage).length >=
                AttachmentService.maxImagesPerMessage) {
              rejected.add(attachment);
              rejectionMessage =
                  'Up to ${AttachmentService.maxImagesPerMessage} images per '
                  'message.';
              continue;
            }
            _attachments.add(attachment);
          }
        }
      });
      for (final attachment in rejected) {
        await service.deleteFile(attachment);
      }
      if (rejectionMessage != null && mounted) {
        _showAttachmentMessage(rejectionMessage!);
      }
    } catch (e) {
      if (mounted) _showAttachmentMessage('Could not attach the file: $e');
    }
  }

  Future<void> _pickDocument() async {
    try {
      final doc = await ref.read(documentServiceProvider).pickAndExtract();
      if (doc == null || !mounted) return;
      if (doc.text.trim().isEmpty) {
        _showAttachmentMessage('No readable text found in ${doc.name}.');
        return;
      }
      final chunks = DocumentService.chunkText(doc.text);
      if (chunks.isEmpty) {
        _showAttachmentMessage('No readable text found in ${doc.name}.');
        return;
      }
      setState(() {
        _pendingDocument = doc;
        _pendingChunks = chunks;
      });
      _showAttachmentMessage(
        'Attached ${doc.name} (${chunks.length} chunk(s)) - '
        'it will be sent with your next message',
      );
    } catch (e) {
      if (mounted) _showAttachmentMessage('Could not read the document: $e');
    }
  }

  Future<void> _editMessage(int index, UiMessage message) async {
    final hasLater =
        ref.read(chatControllerProvider).messages.length > index + 1;
    final text = await showDialog<String>(
      context: context,
      builder: (_) => _EditMessageDialog(
        initialText: message.content,
        hasLaterMessages: hasLater,
      ),
    );
    if (!mounted || text == null) return;
    if (text.trim().isEmpty && message.attachments.isEmpty) return;
    _stickToBottom = true;
    await ref.read(chatControllerProvider.notifier).editAndResend(index, text);
  }

  void _showAttachmentMessage(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _removeAttachment(ChatAttachment attachment) async {
    setState(() => _attachments.removeWhere((a) => a.path == attachment.path));
    await ref.read(attachmentServiceProvider).deleteFile(attachment);
  }

  Future<void> _openChatParamsSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => const _ChatParamsSheet(),
    );
  }

  Future<void> _confirmDeleteMessage(UiMessage message) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete this message?'),
        content: const Text(
          'Only this one message is removed. Later messages stay.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await ref.read(chatControllerProvider.notifier).deleteMessage(message);
  }

  Future<void> _openSystemPromptSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => SystemPromptSheet(promptController: _systemPrompt),
    );
  }

  Future<void> _openPromptLibrary() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => _PromptLibrarySheet(
        onSelected: (prompt) {
          Navigator.of(sheetContext).pop();
          _composer.text = prompt;
          _composer.selection = TextSelection.collapsed(offset: prompt.length);
        },
      ),
    );
  }

  Future<void> _openModelPicker() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => const _ModelPickerSheet(),
    );
  }

  Future<void> _openHistory() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => const _HistorySheet(),
    );
    // Titles and the conversation list may have changed while the sheet was
    // open (rename / delete); refresh the recent-chats list behind it.
    if (mounted) setState(() {});
  }

  void _applyGenUiPrompt(String prompt) {
    _composer.text = prompt;
    _composer.selection = TextSelection.collapsed(offset: prompt.length);
  }

  void _startNewChat() {
    _clearStagedAttachments();
    final chat = ref.read(chatControllerProvider);
    if (chat.conversationId == null) {
      // Already in an unsaved chat: tapping New chat starts it blank.
      _drafts.remove(_draftKeyFor(null, chat.incognito));
      _setComposerText('');
    }
    ref.read(chatControllerProvider.notifier).newConversation();
    _systemPrompt.text = ref.read(chatControllerProvider).systemPrompt;
  }

  /// Drop any attachments staged for the next message and remove their
  /// app-private copies. Called when switching conversations so a draft
  /// picked in one chat can never leak into another.
  void _clearStagedAttachments() {
    if (_pendingDocument != null) {
      _pendingDocument = null;
      _pendingChunks = const [];
      if (mounted) setState(() {});
    }
    if (_attachments.isEmpty) return;
    final staged = List<ChatAttachment>.from(_attachments);
    _attachments.clear();
    if (mounted) setState(() {});
    final service = ref.read(attachmentServiceProvider);
    for (final attachment in staged) {
      unawaited(service.deleteFile(attachment));
    }
  }

  Future<void> _reflectAndSave() async {
    if (_reflecting) return;
    setState(() => _reflecting = true);
    _showAttachmentMessage('Reflecting on this chat…');
    try {
      final controller = ref.read(chatControllerProvider.notifier);
      final proposal = await controller.buildReflection();
      if (!mounted) return;
      final selection = await showDialog<ReflectionSelection>(
        context: context,
        builder: (_) => ReflectionDialog(proposal: proposal),
      );
      if (selection == null || !mounted) return;
      final result = await controller.saveReflection(
        proposal,
        memoryFacts: selection.memoryFacts,
        profileCues: selection.profileCues,
      );
      if (!mounted) return;
      final extras = <String>[];
      if (result.memoryAdded > 0) {
        extras.add(
          '${result.memoryAdded} memor${result.memoryAdded == 1 ? 'y' : 'ies'}',
        );
      }
      if (result.profileAdded > 0) {
        extras.add(
          '${result.profileAdded} profile note${result.profileAdded == 1 ? '' : 's'}',
        );
      }
      final message = 'Saved reflection to ${result.file}'
          '${extras.isEmpty ? '' : ' (+${extras.join(', ')})'}.';
      _showAttachmentMessage(
        result.warning == null ? message : '$message ${result.warning}',
      );
    } on ReflectionException catch (e) {
      if (mounted) _showAttachmentMessage(e.message);
    } on NotebookException catch (e) {
      if (mounted) _showAttachmentMessage(e.message);
    } catch (e) {
      if (mounted) _showAttachmentMessage('Could not reflect on this chat: $e');
    } finally {
      if (mounted) setState(() => _reflecting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(chatControllerProvider);
    final settings = ref.watch(settingsProvider);
    final scheme = Theme.of(context).colorScheme;

    ref.listen(chatControllerProvider, (prev, next) {
      final grew = next.messages.length > (prev?.messages.length ?? 0);
      final prevGenerating = prev?.isGenerating ?? false;
      if (next.isGenerating && !prevGenerating) _stickToBottom = true;
      if (!_stickToBottom) return;
      _scrollToBottom(animate: grew);
    });

    // Keep the system-prompt field in sync when a conversation is opened
    // (its stored prompt is loaded into state by the controller).
    ref.listen(
      chatControllerProvider.select((s) => s.systemPrompt),
      (_, next) {
        if (_systemPrompt.text != next) _systemPrompt.text = next;
      },
    );
    ref.listen(
      chatControllerProvider.select(
        (s) => (s.conversationId, s.incognito),
      ),
      (previous, next) {
        if (previous == null || previous == next) return;
        _clearStagedAttachments();
        final nextKey = _draftKeyFor(next.$1, next.$2);
        // A send from a brand-new chat turns the temporary chat into a
        // saved conversation: the text on screen is the outgoing message,
        // not a draft to restore later.
        final createdBySend =
            _sending && previous.$1 == null && next.$1 != null;
        if (createdBySend) {
          _drafts.remove(_draftKey);
        } else {
          _saveCurrentDraft();
          _setComposerText(_drafts[nextKey] ?? '');
        }
        _draftKey = nextKey;
      },
    );

    final media = MediaQuery.of(context);
    // The outer tab shell resizes for the soft keyboard (and consumes the
    // viewInsets), so detect a cramped keyboard layout from the height this
    // screen actually receives. Collapsing the app bar there keeps the body
    // from overflowing behind the keyboard in landscape.
    return LayoutBuilder(
      builder: (context, outerConstraints) {
        final tightLandscape = outerConstraints.maxHeight < 240 &&
            media.size.width > media.size.height;
        // A landscape phone still has the app bar, composer and follow-up
        // suggestions on screen; the quick-action chip row would squeeze the
        // message list to a sliver there, so keep it to portrait.
        final denseLandscape = outerConstraints.maxHeight < 560 &&
            media.size.width > media.size.height;
        // F2: estimated context fill for this chat (same chars/4 heuristic
        // the send budget uses), shown as a slim meter under the app bar.
        final contextTokens = state.messages
                .where((m) => !m.isStreaming)
                .fold<int>(
                  0,
                  (sum, m) =>
                      sum +
                      _estimateTokens(m.content) +
                      _estimateTokens(m.reasoning),
                ) +
            _estimateTokens(state.systemPrompt);
        final contextFraction =
            (contextTokens / ChatController.historyTokenBudget)
                .clamp(0.0, 1.0);

        return Scaffold(
          floatingActionButton: _showJumpToBottom && state.messages.isNotEmpty
              ? Padding(
                  padding: const EdgeInsets.only(bottom: 76),
                  child: FloatingActionButton.small(
                    tooltip: 'Jump to latest',
                    onPressed: () {
                      setState(() => _showJumpToBottom = false);
                      _scrollToBottom(animate: true);
                    },
                    child: const Icon(Icons.keyboard_arrow_down_rounded),
                  ),
                )
              : null,
          appBar: tightLandscape
              ? PreferredSize(
                  preferredSize: Size.zero,
                  child: const SizedBox.shrink(),
                )
              : AppBar(
                  titleSpacing: 8,
                  title: _ModelChip(onTap: _openModelPicker),
                  actions: [
                    IconButton(
                      icon: Icon(
                        state.incognito
                            ? Icons.visibility_off_rounded
                            : Icons.visibility_outlined,
                      ),
                      color: state.incognito ? scheme.primary : null,
                      tooltip: state.incognito
                          ? 'Incognito on — tap to turn off'
                          : 'Incognito chat',
                      onPressed: () => ref
                          .read(chatControllerProvider.notifier)
                          .setIncognito(!state.incognito),
                    ),
                    IconButton(
                      icon: const Icon(Icons.auto_stories_rounded),
                      tooltip: 'Prompt library',
                      onPressed: _openPromptLibrary,
                    ),
                    IconButton(
                      icon: Badge(
                        isLabelVisible: state.paramsOverride != null,
                        smallSize: 8,
                        child: const Icon(Icons.thermostat_rounded),
                      ),
                      tooltip: state.paramsOverride != null
                          ? 'Chat settings — custom sampling on'
                          : 'Chat settings',
                      onPressed: _openChatParamsSheet,
                    ),
                    IconButton(
                      icon: Badge(
                        isLabelVisible: state.systemPrompt.trim().isNotEmpty,
                        smallSize: 8,
                        child: const Icon(Icons.tune_rounded),
                      ),
                      tooltip: 'System prompt',
                      onPressed: _openSystemPromptSheet,
                    ),
                    IconButton(
                      icon: const Icon(Icons.history_rounded),
                      tooltip: 'History & search',
                      onPressed: _openHistory,
                    ),
                    IconButton(
                      icon: const Icon(Icons.add_comment_outlined),
                      tooltip: 'New chat',
                      onPressed: _startNewChat,
                    ),
                    const SizedBox(width: 4),
                  ],
                ),
          body: Column(
            children: [
              if (state.incognito)
                Container(
                  width: double.infinity,
                  margin: const EdgeInsets.fromLTRB(12, 4, 12, 4),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: scheme.tertiaryContainer,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.visibility_off_rounded,
                          size: 16, color: scheme.onTertiaryContainer),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Incognito — new messages are not saved to history.',
                          style: Theme.of(context)
                              .textTheme
                              .labelSmall
                              ?.copyWith(color: scheme.onTertiaryContainer),
                        ),
                      ),
                    ],
                  ),
                ),
              if (state.messages.isNotEmpty && !tightLandscape)
                _ContextMeter(
                  tokens: contextTokens,
                  fraction: contextFraction,
                ),
              if (state.trimmedMessageCount > 0)
                Container(
                  width: double.infinity,
                  margin: const EdgeInsets.fromLTRB(12, 4, 12, 4),
                  padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
                  decoration: BoxDecoration(
                    color: scheme.secondaryContainer,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.content_cut_rounded,
                          size: 16, color: scheme.onSecondaryContainer),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Older messages were trimmed to fit the context '
                          'budget — the full history is still saved here.',
                          style: Theme.of(context)
                              .textTheme
                              .labelSmall
                              ?.copyWith(color: scheme.onSecondaryContainer),
                        ),
                      ),
                      IconButton(
                        icon: Icon(Icons.close_rounded,
                            size: 16, color: scheme.onSecondaryContainer),
                        tooltip: 'Dismiss',
                        visualDensity: VisualDensity.compact,
                        onPressed: () => ref
                            .read(chatControllerProvider.notifier)
                            .clearTrimmedNotice(),
                      ),
                    ],
                  ),
                ),
              if (state.error != null)
                _ErrorBanner(
                  message: state.error!,
                  onDismiss: () =>
                      ref.read(chatControllerProvider.notifier).clearError(),
                  onRetry: state.isGenerating ||
                          !state.messages.any((m) => m.role == ChatRole.user)
                      ? null
                      : () => ref
                          .read(chatControllerProvider.notifier)
                          .regenerate(),
                  onContinue: state.isGenerating ||
                          state.messages.isEmpty ||
                          state.messages.last.role != ChatRole.assistant ||
                          state.messages.last.content.isEmpty
                      ? null
                      : () => ref
                          .read(chatControllerProvider.notifier)
                          .continueFromPartial(),
                ),
              Expanded(
                child: state.messages.isEmpty
                    ? _EmptyState(
                        onChooseModel: _openModelPicker,
                        onSuggestion: (text) {
                          _composer.text = text;
                          _composer.selection =
                              TextSelection.collapsed(offset: text.length);
                        },
                        onOpenConversation: (id) => ref
                            .read(chatControllerProvider.notifier)
                            .loadConversation(id),
                        onOpenHistory: _openHistory,
                      )
                    : ListView.builder(
                        controller: _scroll,
                        keyboardDismissBehavior:
                            ScrollViewKeyboardDismissBehavior.onDrag,
                        padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
                        itemCount: state.messages.length,
                        itemBuilder: (context, i) {
                          final message = state.messages[i];
                          final isLast = i == state.messages.length - 1;
                          return _MessageBubble(
                            message: message,
                            onGenUiAction: _applyGenUiPrompt,
                            onRegenerate: isLast &&
                                    message.role == ChatRole.assistant &&
                                    !state.isGenerating
                                ? () => ref
                                    .read(chatControllerProvider.notifier)
                                    .regenerate()
                                : null,
                            onEdit: message.role == ChatRole.user &&
                                    (message.id != null || state.incognito) &&
                                    !state.isGenerating
                                ? () => _editMessage(i, message)
                                : null,
                            onRegenerateFrom: message.role == ChatRole.user &&
                                    (message.id != null || state.incognito) &&
                                    !state.isGenerating
                                ? () => ref
                                    .read(chatControllerProvider.notifier)
                                    .regenerateFrom(i)
                                : null,
                            onDelete: !state.isGenerating &&
                                    !message.isStreaming &&
                                    (message.id != null || state.incognito)
                                ? () => _confirmDeleteMessage(message)
                                : null,
                            onBranch: !state.isGenerating &&
                                    !message.isStreaming &&
                                    (message.id != null || state.incognito)
                                ? () => ref
                                    .read(chatControllerProvider.notifier)
                                    .branchFromMessage(i)
                                : null,
                            onSpeak: message.role == ChatRole.assistant &&
                                    !message.isStreaming &&
                                    message.content.trim().isNotEmpty
                                ? () => _toggleSpeak(message)
                                : null,
                            onReflect: isLast &&
                                    message.role == ChatRole.assistant &&
                                    !message.isStreaming &&
                                    message.content.trim().isNotEmpty &&
                                    !state.isGenerating &&
                                    !state.incognito &&
                                    settings.notebookEnabled &&
                                    !_reflecting
                                ? _reflectAndSave
                                : null,
                            isSpeaking: _speakingContent != null &&
                                _speakingContent == message.content,
                          );
                        },
                      ),
              ),
              if (state.queuedMessages.isNotEmpty)
                _QueueStrip(
                  queued: state.queuedMessages,
                  onRemove: (id) => ref
                      .read(chatControllerProvider.notifier)
                      .removeQueuedMessage(id),
                  onSendNow: (id) => ref
                      .read(chatControllerProvider.notifier)
                      .sendQueuedNow(id),
                  onEdit: (queued) {
                    // Load the text back into the composer for editing and
                    // drop it from the queue (F7). Hand any queued attachments
                    // back to the composer too, without deleting their files.
                    _composer.text = queued.text;
                    _composer.selection = TextSelection.collapsed(
                        offset: queued.text.length);
                    if (queued.attachments.isNotEmpty) {
                      setState(() {
                        for (final attachment in queued.attachments) {
                          if (!_attachments.any(
                              (a) => a.path == attachment.path)) {
                            _attachments.add(attachment);
                          }
                        }
                      });
                    }
                    ref
                        .read(chatControllerProvider.notifier)
                        .removeQueuedMessage(queued.id,
                            deleteAttachments: false);
                  },
                ),
              if (state.followUpSuggestions.isNotEmpty && !denseLandscape)
                _FollowUpChips(
                  suggestions: state.followUpSuggestions,
                  onPick: (text) {
                    _composer.text = text;
                    _composer.selection =
                        TextSelection.collapsed(offset: text.length);
                    ref
                        .read(chatControllerProvider.notifier)
                        .clearFollowUpSuggestions();
                  },
                  onDismiss: () => ref
                      .read(chatControllerProvider.notifier)
                      .clearFollowUpSuggestions(),
                )
              else if (!denseLandscape &&
                  !state.isGenerating &&
                  state.messages.isNotEmpty &&
                  state.messages.last.role == ChatRole.assistant &&
                  !state.messages.last.isStreaming &&
                  state.messages.last.content.trim().isNotEmpty)
                Align(
                  alignment: Alignment.centerLeft,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(8, 0, 8, 2),
                    child: TextButton.icon(
                      onPressed: () => ref
                          .read(chatControllerProvider.notifier)
                          .requestFollowUpSuggestions(),
                      icon: const Icon(Icons.auto_awesome_rounded, size: 16),
                      label: const Text('Suggest follow-ups'),
                    ),
                  ),
                ),
              if (_pendingDocument != null)
                _DocumentContextChip(
                  name: _pendingDocument!.name,
                  chunkCount: _pendingChunks.length,
                  charCount:
                      _pendingChunks.fold<int>(0, (sum, c) => sum + c.length),
                  onRemove: () => setState(() {
                    _pendingDocument = null;
                    _pendingChunks = const [];
                  }),
                ),
              if (state.pendingReview != null) const AgentReviewBanner(),
              if (state.agentNotice != null && state.agentNotice!.isNotEmpty)
                const AgentNoticeBar(),
              if (!tightLandscape)
                const AgentGoalCard(),
              const AgentLoopCard(),
              const AgentPlanCard(),
              if (!tightLandscape &&
                  !denseLandscape &&
                  !state.isGenerating &&
                  state.messages.isNotEmpty)
                AgentQuickActionsBar(
                  composer: _composer,
                  onInsertToken: (token) => AgentQuickActionsBar.insertIntoComposer(
                    _composer,
                    token,
                  ),
                ),
              _Composer(
                controller: _composer,
                isGenerating: state.isGenerating,
                onSend: _send,
                onStop: () => ref.read(chatControllerProvider.notifier).stop(),
                attachments: _attachments,
                onAttach: _pickAttachment,
                onRemoveAttachment: _removeAttachment,
                onMic: _toggleDictation,
                isListening: _listening,
              ),
              if (state.isGenerating && !tightLandscape)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(
                    state.isSearching
                        ? 'Searching the web…'
                        : 'Generating — new messages queue and send next; '
                            'tap stop to keep the partial reply',
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

// ---------------------------------------------------------------------------
// App bar model chip
// ---------------------------------------------------------------------------

class _ModelChip extends ConsumerWidget {
  const _ModelChip({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final models = ref.watch(serverModelsProvider);
    final active = models.activeModel;
    final scheme = Theme.of(context).colorScheme;
    final connected = models.error == null && models.models.isNotEmpty;

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: active != null
                    ? (connected ? Colors.green : Colors.orange)
                    : scheme.error,
              ),
            ),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                active?.id ?? 'Select model',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            const SizedBox(width: 2),
            Icon(Icons.expand_more_rounded,
                size: 20, color: scheme.onSurfaceVariant),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Error banner
// ---------------------------------------------------------------------------

/// Slim context-fill meter (F2): estimated tokens vs the send budget.
class _ContextMeter extends StatelessWidget {
  const _ContextMeter({required this.tokens, required this.fraction});

  final int tokens;
  final double fraction;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 2),
      child: Row(
        children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: fraction,
                minHeight: 4,
                backgroundColor: scheme.surfaceContainerHighest,
                color: fraction > 0.9 ? scheme.error : scheme.primary,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            '~$tokens / ${ChatController.historyTokenBudget} tokens',
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
          ),
        ],
      ),
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({
    required this.message,
    required this.onDismiss,
    this.onRetry,
    this.onContinue,
  });

  final String message;
  final VoidCallback onDismiss;
  final VoidCallback? onRetry;

  /// F3: continue from the partial reply instead of regenerating.
  final VoidCallback? onContinue;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(12, 4, 12, 4),
      padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
      decoration: BoxDecoration(
        color: scheme.errorContainer,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.error_outline_rounded,
              color: scheme.onErrorContainer, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: scheme.onErrorContainer,
                  ),
            ),
          ),
          if (onContinue != null)
            TextButton(
              onPressed: onContinue,
              style: TextButton.styleFrom(
                foregroundColor: scheme.onErrorContainer,
                visualDensity: VisualDensity.compact,
              ),
              child: const Text('Continue'),
            ),
          if (onRetry != null)
            TextButton(
              onPressed: onRetry,
              style: TextButton.styleFrom(
                foregroundColor: scheme.onErrorContainer,
                visualDensity: VisualDensity.compact,
              ),
              child: const Text('Retry'),
            ),
          IconButton(
            icon: Icon(Icons.close_rounded,
                size: 18, color: scheme.onErrorContainer),
            tooltip: 'Dismiss',
            visualDensity: VisualDensity.compact,
            onPressed: onDismiss,
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Empty state
// ---------------------------------------------------------------------------

class _EmptyState extends ConsumerWidget {
  const _EmptyState({
    required this.onChooseModel,
    required this.onSuggestion,
    required this.onOpenConversation,
    required this.onOpenHistory,
  });

  final VoidCallback onChooseModel;
  final ValueChanged<String> onSuggestion;
  final ValueChanged<int> onOpenConversation;
  final VoidCallback onOpenHistory;

  static const _suggestions = <String>[
    'Explain a tricky concept simply',
    'Help me debug a snippet of code',
    'Draft a short message for my team',
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final models = ref.watch(serverModelsProvider);
    final active = models.activeModel;

    return LayoutBuilder(
      builder: (context, constraints) {
        return SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
          child: ConstrainedBox(
            // With the landscape keyboard open the list can be shorter than
            // 32px; never pass a negative minHeight to BoxConstraints.
            constraints: BoxConstraints(
              minHeight:
                  constraints.maxHeight > 32 ? constraints.maxHeight - 32 : 0,
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Container(
                  width: 72,
                  height: 72,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        scheme.primary,
                        Color.lerp(scheme.primary, scheme.secondary, 0.65) ??
                            scheme.secondary,
                        scheme.tertiary,
                      ],
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: scheme.primary.withValues(alpha: 0.35),
                        blurRadius: 28,
                        spreadRadius: 2,
                        offset: const Offset(0, 10),
                      ),
                      BoxShadow(
                        color: scheme.secondary.withValues(alpha: 0.25),
                        blurRadius: 40,
                        offset: const Offset(0, 16),
                      ),
                    ],
                  ),
                  child: Icon(Icons.auto_awesome_rounded,
                      color: Colors.white, size: 32),
                ),
                const SizedBox(height: 20),
                Text(
                  active != null
                      ? 'How can I help?'
                      : 'Connect to your own model',
                  style: theme.textTheme.headlineSmall,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 8),
                Text(
                  active != null
                      ? 'Chatting with ${active.id} on your server. Everything you send stays between this device and that server.'
                      : 'Pick a model from your LM Studio / OpenAI-compatible server to start chatting.',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 20),
                if (active == null)
                  FilledButton.icon(
                    onPressed: onChooseModel,
                    icon: const Icon(Icons.smart_toy_outlined),
                    label: const Text('Choose a model'),
                  )
                else
                  Wrap(
                    alignment: WrapAlignment.center,
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final s in _suggestions)
                        ActionChip(
                          avatar: Icon(
                            Icons.auto_awesome_outlined,
                            size: 16,
                            color: scheme.primary,
                          ),
                          label: Text(s),
                          backgroundColor: scheme.surfaceContainerLow
                              .withValues(alpha: 0.85),
                          side: BorderSide(
                            color: scheme.primary.withValues(alpha: 0.25),
                          ),
                          onPressed: () => onSuggestion(s),
                        ),
                    ],
                  ),
                const SizedBox(height: 24),
                FutureBuilder<List<Conversation>>(
                  future: ref.watch(chatDbProvider).getConversations(limit: 5),
                  builder: (context, snapshot) {
                    final conversations =
                        snapshot.data ?? const <Conversation>[];
                    if (conversations.isEmpty) {
                      return const SizedBox.shrink();
                    }
                    final recent =
                        conversations.take(5).toList(growable: false);
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                'Recent chats',
                                style: theme.textTheme.titleSmall,
                              ),
                            ),
                            TextButton(
                              onPressed: onOpenHistory,
                              child: const Text('All chats'),
                            ),
                          ],
                        ),
                        for (final conversation in recent)
                          Card(
                            margin: const EdgeInsets.only(bottom: 6),
                            clipBehavior: Clip.antiAlias,
                            child: ListTile(
                              dense: true,
                              leading: const Icon(
                                Icons.chat_bubble_outline_rounded,
                                size: 20,
                              ),
                              title: Text(
                                conversation.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Text(
                                formatRelativeTime(conversation.updatedAt),
                              ),
                              trailing: const Icon(
                                Icons.chevron_right_rounded,
                              ),
                              onTap: () => onOpenConversation(conversation.id),
                            ),
                          ),
                        const SizedBox(height: 8),
                      ],
                    );
                  },
                ),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.lock_outline_rounded,
                        size: 14, color: scheme.onSurfaceVariant),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        'Private by design · chats stay on this device',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

// ---------------------------------------------------------------------------
// Composer
// ---------------------------------------------------------------------------

enum _AttachSource { images, camera, video, document }

/// F7: queued messages waiting for the in-flight reply to finish. Tap a
/// row to pull it back into the composer for editing; the bolt interrupts
/// the current reply and sends it now; the X drops it.
class _QueueStrip extends StatelessWidget {
  const _QueueStrip({
    required this.queued,
    required this.onRemove,
    required this.onSendNow,
    required this.onEdit,
  });

  final List<QueuedMessage> queued;
  final ValueChanged<int> onRemove;
  final ValueChanged<int> onSendNow;
  final ValueChanged<QueuedMessage> onEdit;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 2),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final message in queued)
            Container(
              margin: const EdgeInsets.only(bottom: 4),
              decoration: BoxDecoration(
                color: scheme.secondaryContainer.withValues(alpha: 0.55),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Row(
                children: [
                  const SizedBox(width: 10),
                  Icon(Icons.schedule_rounded,
                      size: 16, color: scheme.onSecondaryContainer),
                  const SizedBox(width: 8),
                  Expanded(
                    child: InkWell(
                      onTap: () => onEdit(message),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Text(
                          message.text.isEmpty
                              ? '(attachment)'
                              : message.text,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSecondaryContainer,
                          ),
                        ),
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.bolt_rounded, size: 18),
                    tooltip: 'Send now (interrupt)',
                    color: scheme.onSecondaryContainer,
                    onPressed: () => onSendNow(message.id),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close_rounded, size: 18),
                    tooltip: 'Remove from queue',
                    color: scheme.onSecondaryContainer,
                    onPressed: () => onRemove(message.id),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _Composer extends StatelessWidget {
  const _Composer({
    required this.controller,
    required this.isGenerating,
    required this.onSend,
    required this.onStop,
    required this.attachments,
    required this.onAttach,
    required this.onRemoveAttachment,
    this.onMic,
    this.isListening = false,
  });

  final TextEditingController controller;
  final bool isGenerating;
  final VoidCallback onSend;
  final VoidCallback onStop;
  final List<ChatAttachment> attachments;
  final VoidCallback onAttach;
  final ValueChanged<ChatAttachment> onRemoveAttachment;

  /// F12: push-to-talk dictation toggle. Null hides the mic button.
  final VoidCallback? onMic;
  final bool isListening;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
        child: Container(
          padding: const EdgeInsets.fromLTRB(6, 4, 6, 4),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerLow,
            borderRadius: BorderRadius.circular(attachments.isEmpty ? 26 : 20),
            border: Border.all(
              color: Color.lerp(
                    scheme.outlineVariant,
                    scheme.primary,
                    0.35,
                  ) ??
                  scheme.outlineVariant,
            ),
            boxShadow: [
              BoxShadow(
                color: scheme.primary.withValues(alpha: 0.12),
                blurRadius: 18,
                offset: const Offset(0, 6),
              ),
              BoxShadow(
                color: scheme.shadow.withValues(alpha: 0.18),
                blurRadius: 8,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (attachments.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(6, 8, 6, 2),
                  child: AttachmentStrip(
                    attachments: attachments,
                    onRemove: onRemoveAttachment,
                    compact: true,
                  ),
                ),
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  IconButton(
                    icon: const Icon(Icons.add_photo_alternate_outlined),
                    tooltip: 'Attach image or video',
                    // F7: attaching stays available while generating —
                    // the message (with its attachments) queues.
                    onPressed: onAttach,
                  ),
                  if (onMic != null)
                    IconButton(
                      icon: Icon(
                        isListening
                            ? Icons.mic_rounded
                            : Icons.mic_none_rounded,
                      ),
                      tooltip:
                          isListening ? 'Stop dictation' : 'Dictate (on-device)',
                      color: isListening ? scheme.primary : null,
                      onPressed: onMic,
                    ),
                  Expanded(
                    child: TextField(
                      controller: controller,
                      minLines: 1,
                      maxLines: 5,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => onSend(),
                      decoration: const InputDecoration(
                        hintText: 'Message… or /help for commands',
                        filled: false,
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        contentPadding:
                            EdgeInsets.symmetric(horizontal: 8, vertical: 12),
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  if (isGenerating) ...[
                    IconButton.filled(
                      icon: const Icon(Icons.stop_rounded),
                      tooltip: 'Stop generating',
                      style: IconButton.styleFrom(
                        backgroundColor: scheme.errorContainer,
                        foregroundColor: scheme.onErrorContainer,
                      ),
                      onPressed: onStop,
                    ),
                    const SizedBox(width: 4),
                    // F7: the composer stays live while streaming — Send
                    // queues the message to fire when the reply completes.
                    ValueListenableBuilder<TextEditingValue>(
                      valueListenable: controller,
                      builder: (context, value, _) {
                        final canSend = value.text.trim().isNotEmpty ||
                            attachments.isNotEmpty;
                        return IconButton.filled(
                          icon: const Icon(Icons.arrow_upward_rounded),
                          tooltip: 'Queue message',
                          onPressed: canSend ? onSend : null,
                        );
                      },
                    ),
                  ] else
                    ValueListenableBuilder<TextEditingValue>(
                      valueListenable: controller,
                      builder: (context, value, _) {
                        final canSend = value.text.trim().isNotEmpty ||
                            attachments.isNotEmpty;
                        return IconButton.filled(
                          icon: const Icon(Icons.arrow_upward_rounded),
                          tooltip: 'Send',
                          onPressed: canSend ? onSend : null,
                        );
                      },
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Row of attachment thumbnails/tiles with an optional remove button.
/// Shared by the composer (staged attachments) and user message bubbles
/// (sent attachments).
class AttachmentStrip extends StatelessWidget {
  const AttachmentStrip({
    super.key,
    required this.attachments,
    this.onRemove,
    this.compact = false,
  });

  final List<ChatAttachment> attachments;
  final ValueChanged<ChatAttachment>? onRemove;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final size = compact ? 58.0 : 96.0;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final attachment in attachments)
          Stack(
            clipBehavior: Clip.none,
            children: [
              _AttachmentThumb(
                attachment: attachment,
                size: size,
                onTap: attachment.isImage
                    ? () => _showImagePreview(context, attachment)
                    : null,
              ),
              if (onRemove != null)
                Positioned(
                  top: -8,
                  right: -8,
                  child: Material(
                    color: scheme.surfaceContainerHighest,
                    shape: const CircleBorder(),
                    elevation: 1,
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: () => onRemove!(attachment),
                      child: Padding(
                        padding: const EdgeInsets.all(3),
                        child: Icon(
                          Icons.close_rounded,
                          size: 14,
                          color: scheme.onSurfaceVariant,
                          semanticLabel:
                              'Remove ${attachment.name.isEmpty ? 'attachment' : attachment.name}',
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
      ],
    );
  }
}

class _AttachmentThumb extends StatelessWidget {
  const _AttachmentThumb({
    required this.attachment,
    required this.size,
    this.onTap,
  });

  final ChatAttachment attachment;
  final double size;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final file = File(attachment.path);
    final previewFile = attachment.isVideo
        ? (attachment.thumbnailPath == null
            ? null
            : File(attachment.thumbnailPath!))
        : file;
    final hasPreview = previewFile != null && previewFile.existsSync();
    Widget child;
    if (hasPreview) {
      final cacheSize =
          (size * MediaQuery.of(context).devicePixelRatio).round();
      child = Image.file(
        previewFile,
        width: size,
        height: size,
        fit: BoxFit.cover,
        cacheWidth: cacheSize,
        cacheHeight: cacheSize,
        errorBuilder: (_, __, ___) => _placeholder(scheme),
      );
      if (attachment.isVideo) {
        child = Stack(
          alignment: Alignment.center,
          children: [
            child,
            Icon(
              Icons.play_circle_fill_rounded,
              size: size * 0.4,
              color: Colors.white70,
            ),
          ],
        );
      }
    } else {
      child = _placeholder(scheme);
    }
    final label = attachment.isVideo ? 'Video attachment' : 'Image attachment';
    return Semantics(
      button: onTap != null,
      label: attachment.name.isEmpty ? label : '$label: ${attachment.name}',
      child: Material(
        clipBehavior: Clip.antiAlias,
        borderRadius: BorderRadius.circular(12),
        color: scheme.surfaceContainerHighest,
        child: InkWell(
          onTap: onTap,
          child: SizedBox(width: size, height: size, child: child),
        ),
      ),
    );
  }

  Widget _placeholder(ColorScheme scheme) {
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(
          attachment.isVideo
              ? Icons.play_circle_outline_rounded
              : Icons.image_outlined,
          size: size * 0.4,
          color: scheme.onSurfaceVariant,
        ),
        if (!attachment.isVideo && attachment.name.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              attachment.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 9, color: scheme.onSurfaceVariant),
            ),
          ),
      ],
    );
  }
}

void _showImagePreview(BuildContext context, ChatAttachment attachment) {
  showDialog<void>(
    context: context,
    builder: (dialogContext) => Dialog(
      insetPadding: const EdgeInsets.all(12),
      backgroundColor: Colors.black,
      child: Stack(
        children: [
          InteractiveViewer(
            child: Image.file(
              File(attachment.path),
              errorBuilder: (_, __, ___) => const Padding(
                padding: EdgeInsets.all(32),
                child: Icon(Icons.broken_image_outlined, color: Colors.white),
              ),
            ),
          ),
          Positioned(
            top: 4,
            right: 4,
            child: IconButton(
              icon: const Icon(Icons.close_rounded, color: Colors.white),
              tooltip: 'Close preview',
              onPressed: () => Navigator.of(dialogContext).pop(),
            ),
          ),
        ],
      ),
    ),
  );
}

// ---------------------------------------------------------------------------
// Messages
// ---------------------------------------------------------------------------

int _estimateTokens(String text) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return 0;
  return (trimmed.length / 4).ceil();
}

/// Stats line under a finished assistant reply (F1): real server-reported
/// numbers when the server sent usage, otherwise the character estimate.
String _statsLabel(UiMessage message) {
  final completion = message.completionTokens;
  final created = message.createdAt;
  final time = created == null ? null : formatMessageTime(created);
  if (completion == null) {
    final estimate = '~${_estimateTokens(message.content)} tokens';
    return time == null ? estimate : '$estimate · $time';
  }
  final parts = <String>['$completion tokens'];
  final prompt = message.promptTokens;
  if (prompt != null) parts.add('$prompt in');
  final tps = message.tokensPerSecond;
  if (tps != null) parts.add('${tps.toStringAsFixed(1)} tok/s');
  final ms = message.elapsedMs;
  if (ms != null && ms >= 1000) {
    parts.add('${(ms / 1000).toStringAsFixed(1)}s');
  }
  if (time != null) parts.add(time);
  return parts.join(' · ');
}

void _copyText(BuildContext context, String text) {
  Clipboard.setData(ClipboardData(text: text));
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(const SnackBar(content: Text('Copied to clipboard')));
}

class _MessageBubble extends StatelessWidget {
  const _MessageBubble({
    required this.message,
    this.onGenUiAction,
    this.onRegenerate,
    this.onEdit,
    this.onRegenerateFrom,
    this.onDelete,
    this.onBranch,
    this.onSpeak,
    this.onReflect,
    this.isSpeaking = false,
  });

  final UiMessage message;
  final ValueChanged<String>? onGenUiAction;
  final VoidCallback? onRegenerate;
  final VoidCallback? onEdit;
  final VoidCallback? onRegenerateFrom;
  final VoidCallback? onDelete;
  final VoidCallback? onBranch;
  final VoidCallback? onSpeak;
  final VoidCallback? onReflect;
  final bool isSpeaking;

  @override
  Widget build(BuildContext context) {
    return message.role == ChatRole.user
        ? _UserBubble(
            message: message,
            onEdit: onEdit,
            onRegenerateFrom: onRegenerateFrom,
            onDelete: onDelete,
            onBranch: onBranch,
          )
        : _AssistantBubble(
            message: message,
            onGenUiAction: onGenUiAction,
            onRegenerate: onRegenerate,
            onDelete: onDelete,
            onBranch: onBranch,
            onSpeak: onSpeak,
            onReflect: onReflect,
            isSpeaking: isSpeaking,
          );
  }
}

class _UserBubble extends StatelessWidget {
  const _UserBubble(
      {required this.message,
      this.onEdit,
      this.onRegenerateFrom,
      this.onDelete,
      this.onBranch});

  final UiMessage message;
  final VoidCallback? onEdit;
  final VoidCallback? onRegenerateFrom;
  final VoidCallback? onDelete;
  final VoidCallback? onBranch;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Align(
      alignment: Alignment.centerRight,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            if (onRegenerateFrom != null ||
                onEdit != null ||
                onDelete != null ||
                onBranch != null)
              Padding(
                padding: const EdgeInsets.only(right: 4, bottom: 4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (onRegenerateFrom != null)
                      IconButton(
                        icon: const Icon(Icons.refresh_rounded, size: 18),
                        tooltip: 'Regenerate from here',
                        visualDensity: VisualDensity.compact,
                        onPressed: onRegenerateFrom,
                      ),
                    if (onEdit != null)
                      IconButton(
                        icon: const Icon(Icons.edit_outlined, size: 18),
                        tooltip: 'Edit message',
                        visualDensity: VisualDensity.compact,
                        onPressed: onEdit,
                      ),
                    if (onBranch != null)
                      IconButton(
                        icon: const Icon(Icons.call_split_rounded, size: 18),
                        tooltip: 'Branch from here',
                        visualDensity: VisualDensity.compact,
                        onPressed: onBranch,
                      ),
                    if (onDelete != null)
                      IconButton(
                        icon: const Icon(Icons.delete_outline_rounded, size: 18),
                        tooltip: 'Delete message',
                        visualDensity: VisualDensity.compact,
                        onPressed: onDelete,
                      ),
                  ],
                ),
              ),
            Flexible(
              child: GestureDetector(
                onLongPress: () => message.content.trim().isEmpty
                    ? null
                    : _copyText(context, message.content),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: MediaQuery.of(context).size.width * 0.82,
                  ),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 10),
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [
                          scheme.primary,
                          Color.lerp(scheme.primary, scheme.secondary, 0.75) ??
                              scheme.primary,
                          Color.lerp(scheme.secondary, scheme.tertiary, 0.45) ??
                              scheme.secondary,
                        ],
                      ),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.14),
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: scheme.primary.withValues(alpha: 0.28),
                          blurRadius: 16,
                          offset: const Offset(0, 6),
                        ),
                      ],
                      borderRadius: const BorderRadius.only(
                        topLeft: Radius.circular(20),
                        topRight: Radius.circular(20),
                        bottomLeft: Radius.circular(20),
                        bottomRight: Radius.circular(6),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (message.attachments.isNotEmpty)
                          AttachmentStrip(attachments: message.attachments),
                        if (message.attachments.isNotEmpty &&
                            message.content.isNotEmpty)
                          const SizedBox(height: 8),
                        if (message.content.isNotEmpty)
                          SelectableText(
                            message.content,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: scheme.onPrimary,
                              height: 1.4,
                            ),
                          ),
                        if (message.createdAt != null) ...[
                          const SizedBox(height: 3),
                          Text(
                            formatMessageTime(message.createdAt!),
                            style: theme.textTheme.labelSmall?.copyWith(
                              fontSize: 10,
                              color: scheme.onPrimary.withValues(alpha: 0.74),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AssistantBubble extends StatelessWidget {
  const _AssistantBubble({
    required this.message,
    this.onGenUiAction,
    this.onRegenerate,
    this.onDelete,
    this.onBranch,
    this.onSpeak,
    this.onReflect,
    this.isSpeaking = false,
  });

  final UiMessage message;
  final ValueChanged<String>? onGenUiAction;
  final VoidCallback? onRegenerate;
  final VoidCallback? onDelete;
  final VoidCallback? onBranch;
  final VoidCallback? onSpeak;
  final VoidCallback? onReflect;
  final bool isSpeaking;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 28,
            height: 28,
            margin: const EdgeInsets.only(top: 2),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [scheme.primaryContainer, scheme.secondaryContainer],
              ),
              border: Border.all(
                color: scheme.primary.withValues(alpha: 0.35),
              ),
            ),
            child: Icon(
              Icons.auto_awesome_rounded,
              size: 15,
              color: scheme.onPrimaryContainer,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (message.reasoning.isNotEmpty)
                  _ReasoningPanel(message: message),
                if (message.toolCalls.isNotEmpty)
                  _ToolCallsCard(toolCalls: message.toolCalls),
                if (message.content.isNotEmpty)
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [
                          scheme.surfaceContainerLow.withValues(alpha: 0.92),
                          Color.lerp(
                                scheme.surfaceContainerLow,
                                scheme.primaryContainer,
                                0.18,
                              )?.withValues(alpha: 0.92) ??
                              scheme.surfaceContainerLow,
                        ],
                      ),
                      borderRadius: const BorderRadius.only(
                        topLeft: Radius.circular(6),
                        topRight: Radius.circular(20),
                        bottomLeft: Radius.circular(20),
                        bottomRight: Radius.circular(20),
                      ),
                      border: Border.all(
                        color: scheme.outlineVariant.withValues(alpha: 0.6),
                      ),
                    ),
                    // While streaming, render plain text: re-parsing the
                    // whole accumulated reply as markdown on every token is
                    // O(n^2) and janks long replies. The rich render swaps
                    // in when the message finalizes (isStreaming flips off).
                    // The style mirrors the markdown sheet's paragraph
                    // style so the swap does not shift the text.
                    child: message.isStreaming
                        ? SelectableText(
                            message.content,
                            style: Theme.of(context)
                                .textTheme
                                .bodyMedium
                                ?.copyWith(height: 1.55),
                          )
                        : RichMessageContent(
                            content: message.content,
                            onAction: onGenUiAction,
                            styleSheet: AppTheme.markdownStyleSheet(context),
                          ),
                  )
                else if (message.isStreaming && message.reasoning.isEmpty)
                  const Padding(
                    padding: EdgeInsets.only(top: 6),
                    child: _TypingDots(),
                  ),
                if (message.isStreaming &&
                    message.content.isNotEmpty &&
                    message.reasoning.isNotEmpty)
                  const Padding(
                    padding: EdgeInsets.only(top: 4),
                    child: _TypingDots(),
                  ),
                if (!message.isStreaming && message.content.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _MiniAction(
                          icon: Icons.copy_rounded,
                          tooltip: 'Copy reply',
                          onPressed: () => _copyText(context, message.content),
                        ),
                        if (onReflect != null)
                          _MiniAction(
                            icon: Icons.auto_awesome_rounded,
                            tooltip: 'Reflect & save to notes',
                            onPressed: onReflect!,
                          ),
                        if (onSpeak != null)
                          _MiniAction(
                            icon: isSpeaking
                                ? Icons.stop_rounded
                                : Icons.volume_up_rounded,
                            tooltip:
                                isSpeaking ? 'Stop reading' : 'Read aloud (on-device)',
                            onPressed: onSpeak!,
                          ),
                        if (onRegenerate != null)
                          _MiniAction(
                            icon: Icons.refresh_rounded,
                            tooltip: 'Regenerate reply',
                            onPressed: onRegenerate!,
                          ),
                        if (onBranch != null)
                          _MiniAction(
                            icon: Icons.call_split_rounded,
                            tooltip: 'Branch from here',
                            onPressed: onBranch!,
                          ),
                        if (onDelete != null)
                          _MiniAction(
                            icon: Icons.delete_outline_rounded,
                            tooltip: 'Delete message',
                            onPressed: onDelete!,
                          ),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            _statsLabel(message),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context)
                                .textTheme
                                .labelSmall
                                ?.copyWith(
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onSurfaceVariant,
                                ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _MiniAction extends StatelessWidget {
  const _MiniAction({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      icon: Icon(icon, size: 16),
      tooltip: tooltip,
      visualDensity: VisualDensity.compact,
      padding: const EdgeInsets.all(6),
      constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
      color: Theme.of(context).colorScheme.onSurfaceVariant,
      onPressed: onPressed,
    );
  }
}

/// The chain-of-thought attached to an assistant message.
///
/// While the model is still only thinking (streaming, no reply text yet)
/// the reasoning is shown live under a "Thinking…" label — otherwise a
/// reasoning model looks hung. Once it's a finished artifact (or the reply
/// has started) it collapses into a "Thinking" tile the user can expand.
class _ReasoningPanel extends StatefulWidget {
  const _ReasoningPanel({required this.message});

  final UiMessage message;

  @override
  State<_ReasoningPanel> createState() => _ReasoningPanelState();
}

class _ReasoningPanelState extends State<_ReasoningPanel> {
  bool _expanded = false;
  bool _autoExpanded = false;

  @override
  void initState() {
    super.initState();
    _autoExpandIfAnswerless();
  }

  @override
  void didUpdateWidget(covariant _ReasoningPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    _autoExpandIfAnswerless();
  }

  /// When a reasoning model finishes without ever writing reply text, keep
  /// the thinking visible — otherwise the bubble looks empty and stuck.
  void _autoExpandIfAnswerless() {
    final message = widget.message;
    if (!_autoExpanded &&
        !message.isStreaming &&
        message.content.isEmpty &&
        message.reasoning.isNotEmpty) {
      _autoExpanded = true;
      _expanded = true;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final message = widget.message;
    final live = message.isStreaming && message.content.isEmpty;
    final reasoningStyle = theme.textTheme.bodySmall?.copyWith(
      color: scheme.onSurfaceVariant,
      fontStyle: FontStyle.italic,
      height: 1.45,
    );

    final body = SelectableText(message.reasoning, style: reasoningStyle);

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            onTap: live ? null : () => setState(() => _expanded = !_expanded),
            child: Row(
              children: [
                Icon(Icons.psychology_outlined,
                    size: 16, color: scheme.onSurfaceVariant),
                const SizedBox(width: 6),
                Text(
                  live ? 'Thinking…' : 'Thinking',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const Spacer(),
                if (live)
                  const SizedBox(
                    width: 12,
                    height: 12,
                    child: CircularProgressIndicator(strokeWidth: 1.6),
                  )
                else
                  Icon(
                    _expanded
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    size: 18,
                    color: scheme.onSurfaceVariant,
                  ),
              ],
            ),
          ),
          if (live || _expanded)
            Padding(
              padding: const EdgeInsets.only(top: 8, left: 2, right: 4),
              child: live
                  ? ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 200),
                      child: SingleChildScrollView(child: body),
                    )
                  : body,
            ),
        ],
      ),
    );
  }
}

class _TypingDots extends StatefulWidget {
  const _TypingDots();

  @override
  State<_TypingDots> createState() => _TypingDotsState();
}

class _TypingDotsState extends State<_TypingDots>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1000),
  )..repeat();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.onSurfaceVariant;
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < 3; i++)
              Padding(
                padding: EdgeInsets.only(right: i == 2 ? 0 : 4),
                child: Opacity(
                  opacity: 0.3 +
                      0.7 *
                          ((math.sin(_controller.value * 2 * math.pi -
                                      i * 0.9) +
                                  1) /
                              2),
                  child: Container(
                    width: 6,
                    height: 6,
                    decoration:
                        BoxDecoration(color: color, shape: BoxShape.circle),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

enum _ToolApproval { deny, once, always }

class _ToolCallsCard extends StatelessWidget {
  const _ToolCallsCard({required this.toolCalls});

  final List<McpToolTrace> toolCalls;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final failed = toolCalls.any((t) => t.failed);
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Container(
        decoration: BoxDecoration(
          color: scheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: failed
                ? scheme.error.withValues(alpha: 0.45)
                : scheme.outlineVariant,
          ),
        ),
        child: ExpansionTile(
          tilePadding: const EdgeInsets.symmetric(horizontal: 12),
          childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
          shape: const Border(),
          collapsedShape: const Border(),
          leading: Icon(
            failed ? Icons.error_outline_rounded : Icons.handyman_outlined,
            size: 18,
            color: failed ? scheme.error : scheme.primary,
          ),
          title: Text(
            toolCalls.length == 1
                ? 'Tool used · ${toolCalls.first.toolName}'
                : 'Tools used · ${toolCalls.length}',
            style: theme.textTheme.labelLarge,
          ),
          subtitle: Text(
            failed ? 'One or more calls had an error' : 'Tap to inspect',
            style: theme.textTheme.labelSmall,
          ),
          children: [
            for (final call in toolCalls)
              Align(
                alignment: Alignment.centerLeft,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SelectableText(
                        '${call.serverId} / ${call.toolName}',
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: scheme.primary,
                        ),
                      ),
                      const SizedBox(height: 2),
                      SelectableText(
                        'Arguments: ${const JsonEncoder.withIndent('  ').convert(call.arguments)}',
                        style: const TextStyle(
                            fontFamily: 'monospace', fontSize: 11),
                      ),
                      if (call.result != null) ...[
                        const SizedBox(height: 4),
                        SelectableText(
                          call.result!.length > 1200
                              ? '${call.result!.substring(0, 1200)}…'
                              : call.result!,
                          style: const TextStyle(
                              fontFamily: 'monospace', fontSize: 11),
                        ),
                      ],
                      if (call.error != null) ...[
                        const SizedBox(height: 4),
                        SelectableText(
                          'Error: ${call.error}',
                          style: TextStyle(
                              fontFamily: 'monospace',
                              fontSize: 11,
                              color: scheme.error),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Model picker sheet
// ---------------------------------------------------------------------------

class _ModelPickerSheet extends ConsumerStatefulWidget {
  const _ModelPickerSheet();

  @override
  ConsumerState<_ModelPickerSheet> createState() => _ModelPickerSheetState();
}

class _ModelPickerSheetState extends ConsumerState<_ModelPickerSheet> {
  @override
  Widget build(BuildContext context) {
    final models = ref.watch(serverModelsProvider);
    final settings = ref.watch(settingsProvider);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.7,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 12, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Select model', style: theme.textTheme.titleLarge),
                        const SizedBox(height: 2),
                        Text(
                          settings.baseUrl,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.refresh_rounded),
                    tooltip: 'Refresh model list',
                    onPressed: models.isLoading
                        ? null
                        : () =>
                            ref.read(serverModelsProvider.notifier).refresh(),
                  ),
                ],
              ),
            ),
            if (models.isLoading && models.models.isEmpty)
              const Padding(
                padding: EdgeInsets.all(32),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (models.error != null && models.models.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Could not reach your server',
                        style: theme.textTheme.titleMedium),
                    const SizedBox(height: 6),
                    Text(
                      models.error!,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 12),
                    FilledButton.tonal(
                      onPressed: () =>
                          ref.read(serverModelsProvider.notifier).refresh(),
                      child: const Text('Retry'),
                    ),
                  ],
                ),
              )
            else if (models.models.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                child: Text(
                  'No models reported by the server. Load a model in LM Studio, '
                  'then refresh.',
                  style: theme.textTheme.bodyMedium
                      ?.copyWith(color: scheme.onSurfaceVariant),
                ),
              )
            else
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
                  itemCount: models.models.length,
                  itemBuilder: (context, i) {
                    final model = models.models[i];
                    final active = model.id == models.activeModelId;
                    return ListTile(
                      leading: Icon(
                        active
                            ? Icons.radio_button_checked_rounded
                            : Icons.radio_button_off_rounded,
                        color:
                            active ? scheme.primary : scheme.onSurfaceVariant,
                      ),
                      title: Text(
                        model.id,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      selected: active,
                      onTap: () async {
                        await ref
                            .read(serverModelsProvider.notifier)
                            .select(model);
                        if (context.mounted) Navigator.of(context).pop();
                      },
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// History & search sheet
// ---------------------------------------------------------------------------

class _HistorySheet extends ConsumerStatefulWidget {
  const _HistorySheet();

  @override
  ConsumerState<_HistorySheet> createState() => _HistorySheetState();
}

class _HistorySheetState extends ConsumerState<_HistorySheet> {
  final _query = TextEditingController();
  Timer? _debounce;
  String _searchTerm = '';
  Future<List<Message>>? _results;

  /// Active folder/tag filter key (`folder:<name>` or `tag:<name>`), or null.
  String? _filter;

  /// F15: when true, searches rank saved messages by embedding
  /// similarity instead of literal keyword matches.
  bool _semantic = false;

  /// Why semantic search fell back to keyword results, when it did.
  String? _semanticNote;

  static List<String> _tagsOf(Conversation c) => (c.tags ?? '')
      .split(',')
      .map((t) => t.trim())
      .where((t) => t.isNotEmpty)
      .toList(growable: false);

  /// Distinct folders and tags present in the saved conversations, in the
  /// order they appear in the history list.
  static List<_HistoryFilter> _filtersFor(
    List<Conversation> conversations,
  ) {
    final seen = <String>{};
    final filters = <_HistoryFilter>[];
    for (final c in conversations) {
      final folder = (c.folder ?? '').trim();
      if (folder.isNotEmpty && seen.add('folder:$folder')) {
        filters.add(_HistoryFilter(
          key: 'folder:$folder',
          value: folder,
          isTag: false,
        ));
      }
    }
    for (final c in conversations) {
      for (final tag in _tagsOf(c)) {
        if (seen.add('tag:$tag')) {
          filters.add(_HistoryFilter(key: 'tag:$tag', value: tag, isTag: true));
        }
      }
    }
    return filters;
  }

  static bool _matchesFilter(Conversation c, _HistoryFilter filter) {
    if (filter.isTag) return _tagsOf(c).contains(filter.value);
    return (c.folder ?? '').trim() == filter.value;
  }

  void _setFilter(String? key) {
    if (_filter == key) return;
    setState(() => _filter = key);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _query.dispose();
    super.dispose();
  }

  void _onQueryChanged(String value) {
    _debounce?.cancel();
    final trimmed = value.trim();
    _debounce = Timer(const Duration(milliseconds: 250), () {
      if (!mounted) return;
      setState(() {
        _searchTerm = trimmed;
        _semanticNote = null;
        _results = trimmed.isEmpty
            ? null
            : (_semantic
                ? _semanticSearch(trimmed)
                : ref.read(chatDbProvider).searchMessages(trimmed));
      });
    });
    if (trimmed.isEmpty && _searchTerm.isNotEmpty) {
      setState(() {
        _searchTerm = '';
        _results = null;
      });
    }
  }

  /// F15: rank saved messages by meaning. Builds the embedding index on
  /// demand from the local history (chunked with the F14 chunker),
  /// embeds the query, and returns the best-matching messages in rank
  /// order. ANY failure — no embedding model on the server, a refused
  /// request, an unreadable reply — degrades to the keyword results and
  /// records why in [_semanticNote]; semantic search never hard-fails.
  Future<List<Message>> _semanticSearch(String query) async {
    final db = ref.read(chatDbProvider);
    try {
      final settings = ref.read(settingsProvider);
      final service = ref.read(embeddingServiceProvider);
      final model = await service.findEmbeddingModel(
        baseUrl: settings.baseUrl,
        apiKey: settings.apiKey,
      );
      if (model == null) {
        if (mounted) {
          setState(() => _semanticNote =
              'No embedding model on the server - showing keyword results.');
        }
        return await db.searchMessages(query);
      }
      // Corpus: every saved message, chunked. Capped so a huge history
      // cannot turn one search into hundreds of embedding calls. Walk the
      // newest conversations and newest messages first so the cap keeps
      // recent history searchable instead of freezing in the oldest chats.
      final embedded = <EmbeddedText>[];
      final byKey = <String, Message>{};
      final conversations = await db.getAllConversationsNewestFirst();
      var capped = false;
      outer:
      for (final conversation in conversations) {
        final rows = (await db.getMessages(conversation.id)).reversed;
        for (final row in rows) {
          if (row.content.trim().isEmpty) continue;
          final chunks =
              DocumentService.chunkText(row.content, maxChars: 800);
          for (var i = 0; i < chunks.length; i++) {
            if (embedded.length >= 400) {
              capped = true;
              break outer;
            }
            final key = '${row.id}:$i';
            embedded.add(EmbeddedText(key: key, text: chunks[i], vector: const []));
            byKey[key] = row;
          }
        }
      }
      if (embedded.isEmpty) return const [];
      final vectors = <List<double>>[];
      for (var start = 0; start < embedded.length; start += 16) {
        final batch = embedded.sublist(
          start,
          start + 16 > embedded.length ? embedded.length : start + 16,
        );
        vectors.addAll(await service.embed(
          baseUrl: settings.baseUrl,
          apiKey: settings.apiKey,
          model: model,
          inputs: [for (final e in batch) e.text],
        ));
      }
      final withVectors = [
        for (var i = 0; i < embedded.length; i++)
          EmbeddedText(
            key: embedded[i].key,
            text: embedded[i].text,
            vector: vectors[i],
          ),
      ];
      final queryVector = (await service.embed(
        baseUrl: settings.baseUrl,
        apiKey: settings.apiKey,
        model: model,
        inputs: [query],
      ))
          .single;
      final hits = rankBySimilarity(queryVector, withVectors, limit: 60);
      final seen = <int>{};
      final results = <Message>[];
      for (final hit in hits) {
        final row = byKey[hit.item.key];
        if (row != null && seen.add(row.id)) results.add(row);
        if (results.length >= 30) break;
      }
      if (mounted && capped) {
        setState(() => _semanticNote =
            'Semantic index capped at the newest 400 chunks of history.');
      }
      return results;
    } catch (e) {
      if (mounted) {
        setState(() => _semanticNote =
            'Semantic search unavailable - showing keyword results.');
      }
      return await db.searchMessages(query);
    }
  }

  void _setSemantic(bool value) {
    if (_semantic == value) return;
    setState(() {
      _semantic = value;
      _semanticNote = null;
      if (_searchTerm.isNotEmpty) {
        _results = value
            ? _semanticSearch(_searchTerm)
            : ref.read(chatDbProvider).searchMessages(_searchTerm);
      }
    });
  }

  Future<void> _confirmDelete(Conversation c) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete conversation?'),
        content: Text(
          '"${c.title}" and all of its messages will be permanently deleted '
          'from this device.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(dialogContext).colorScheme.error,
              foregroundColor: Theme.of(dialogContext).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final messages = await ref.read(chatDbProvider).getMessages(c.id);
    final deleted = await ref
        .read(chatControllerProvider.notifier)
        .deleteConversation(c.id);
    if (!deleted) return;
    // Branched chats share attachment files with their source; delete a file
    // only when no remaining stored message references its path.
    final stillUsed = attachmentPathsFromPayloads(
      await ref.read(chatDbProvider).allAttachmentPayloads(),
    );
    for (final message in messages) {
      final attachments = ChatAttachment.listFromJson(message.attachments);
      for (final attachment in attachments) {
        if (stillUsed.contains(attachment.path)) continue;
        await ref.read(attachmentServiceProvider).deleteFile(attachment);
      }
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('Conversation deleted')));
  }

  void _openConversation(int id) {
    Navigator.of(context).pop();
    ref.read(chatControllerProvider.notifier).loadConversation(id);
  }

  Future<void> _renameConversation(Conversation c) async {
    final title = await showDialog<String>(
      context: context,
      builder: (_) => _RenameConversationDialog(initialTitle: c.title),
    );
    if (!mounted || title == null || title.trim().isEmpty) return;
    try {
      await ref
          .read(chatDbProvider)
          .updateConversationTitle(c.id, title.trim());
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(content: Text('Could not rename the conversation')),
        );
    }
  }

  Future<void> _togglePin(Conversation c) async {
    await ref.read(chatDbProvider).setConversationPinned(c.id, !c.pinned);
  }

  String _markdownFor(Conversation c, List<Message> rows) {
    final buffer = StringBuffer()
      ..writeln('# ${c.title}')
      ..writeln();
    for (final m in rows) {
      final attachments = ChatAttachment.listFromJson(m.attachments);
      if (m.content.trim().isEmpty && attachments.isEmpty) continue;
      buffer.writeln(m.role == 'user' ? '**You:**' : '**Assistant:**');
      for (final attachment in attachments) {
        final label = attachment.isVideo ? 'video' : 'image';
        final name =
            attachment.name.isEmpty ? attachment.path : attachment.name;
        buffer.writeln('[$label: $name]');
      }
      if (m.content.trim().isNotEmpty) buffer.writeln(m.content.trim());
      buffer.writeln();
    }
    return buffer.toString().trim();
  }

  Future<void> _shareConversation(Conversation c) async {
    try {
      final rows = await ref.read(chatDbProvider).getMessages(c.id);
      final text = _markdownFor(c, rows);
      await SharePlus.instance.share(
        ShareParams(text: text, subject: c.title),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
            const SnackBar(content: Text('Could not share the conversation')));
    }
  }

  Future<void> _editMeta(Conversation c) async {
    final result = await showDialog<_ConversationMeta>(
      context: context,
      builder: (_) => _ConversationMetaDialog(
        folder: c.folder ?? '',
        tags: c.tags ?? '',
      ),
    );
    if (result == null || !mounted) return;
    final db = ref.read(chatDbProvider);
    await db.setConversationFolder(c.id, result.folder);
    await db.setConversationTags(
      c.id,
      result.tags
          .split(',')
          .map((t) => t.trim())
          .where((t) => t.isNotEmpty)
          .toList(),
    );
  }

  Future<void> _copyConversation(Conversation c) async {
    try {
      final rows = await ref.read(chatDbProvider).getMessages(c.id);
      await Clipboard.setData(
        ClipboardData(text: _markdownFor(c, rows)),
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(content: Text('Conversation copied as Markdown')),
        );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(content: Text('Could not copy the conversation')),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final db = ref.read(chatDbProvider);
    final activeId = ref.watch(chatControllerProvider).conversationId;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    final media = MediaQuery.of(context);
    final available =
        media.size.height - media.viewInsets.bottom - media.padding.bottom;
    final height = available.clamp(0.0, media.size.height * 0.72);
    return SizedBox(
      height: height,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text('History', style: theme.textTheme.titleLarge),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: TextField(
              controller: _query,
              onChanged: _onQueryChanged,
              decoration: const InputDecoration(
                hintText: 'Search messages…',
                prefixIcon: Icon(Icons.search_rounded),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
            child: Row(
              children: [
                ChoiceChip(
                  label: const Text('Keyword'),
                  selected: !_semantic,
                  onSelected: (_) => _setSemantic(false),
                ),
                const SizedBox(width: 8),
                ChoiceChip(
                  label: const Text('Semantic'),
                  avatar: const Icon(Icons.psychology_outlined, size: 16),
                  selected: _semantic,
                  onSelected: (_) => _setSemantic(true),
                ),
                if (_semanticNote != null) ...[
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      _semanticNote!,
                      style: theme.textTheme.labelSmall
                          ?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ),
                ],
              ],
            ),
          ),
          Expanded(
            child: _searchTerm.isNotEmpty
                ? FutureBuilder<List<Message>>(
                    future: _results,
                    builder: (context, snapshot) {
                      if (snapshot.connectionState != ConnectionState.done) {
                        return const Center(child: CircularProgressIndicator());
                      }
                      final results = snapshot.data ?? const <Message>[];
                      if (results.isEmpty) {
                        return _SheetEmpty(
                          icon: Icons.search_off_rounded,
                          title: 'No matches',
                          subtitle: 'No saved message contains "$_searchTerm".',
                        );
                      }
                      return ListView.builder(
                        padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                        itemCount: results.length,
                        itemBuilder: (context, i) {
                          final m = results[i];
                          final isUser = m.role == 'user';
                          return ListTile(
                            leading: Icon(
                              isUser
                                  ? Icons.person_outline_rounded
                                  : Icons.auto_awesome_rounded,
                              color: scheme.onSurfaceVariant,
                            ),
                            title: Text(
                              m.content,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              '${isUser ? 'You' : 'Assistant'} · '
                              '${formatRelativeTime(m.createdAt)}',
                            ),
                            onTap: () => _openConversation(m.conversationId),
                          );
                        },
                      );
                    },
                  )
                : StreamBuilder<List<Conversation>>(
                    stream: db.watchConversations(),
                    builder: (context, snapshot) {
                      final conversations =
                          snapshot.data ?? const <Conversation>[];
                      if (conversations.isEmpty) {
                        return const _SheetEmpty(
                          icon: Icons.chat_bubble_outline_rounded,
                          title: 'No conversations yet',
                          subtitle:
                              'Send your first message and it will show up here.',
                        );
                      }
                      final filters = _filtersFor(conversations);
                      final activeFilter = filters
                              .where((f) => f.key == _filter)
                              .firstOrNull;
                      final filtered = activeFilter == null
                          ? conversations
                          : conversations
                              .where((c) => _matchesFilter(c, activeFilter))
                              .toList(growable: false);
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (filters.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                              child: SingleChildScrollView(
                                scrollDirection: Axis.horizontal,
                                child: Row(
                                  children: [
                                    ChoiceChip(
                                      key: const ValueKey('history-filter-all'),
                                      label: const Text('All'),
                                      selected: activeFilter == null,
                                      visualDensity: VisualDensity.compact,
                                      materialTapTargetSize:
                                          MaterialTapTargetSize.shrinkWrap,
                                      onSelected: (_) => _setFilter(null),
                                    ),
                                    for (final filter in filters) ...[
                                      const SizedBox(width: 8),
                                      ChoiceChip(
                                        key: ValueKey(
                                          'history-filter-${filter.key}',
                                        ),
                                        label: Text(
                                          filter.isTag
                                              ? '#${filter.value}'
                                              : filter.value,
                                        ),
                                        avatar: Icon(
                                          filter.isTag
                                              ? Icons.tag_rounded
                                              : Icons.folder_rounded,
                                          size: 15,
                                        ),
                                        selected: activeFilter?.key == filter.key,
                                        visualDensity: VisualDensity.compact,
                                        materialTapTargetSize:
                                            MaterialTapTargetSize.shrinkWrap,
                                        onSelected: (_) => _setFilter(
                                          activeFilter?.key == filter.key
                                              ? null
                                              : filter.key,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          Expanded(
                            child: filtered.isEmpty
                                ? const _SheetEmpty(
                                    icon: Icons.filter_alt_off_rounded,
                                    title: 'No chats in this filter',
                                    subtitle:
                                        'Choose All to see every conversation.',
                                  )
                                : ListView.builder(
                        padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                        itemCount: filtered.length,
                        itemBuilder: (context, i) {
                          final c = filtered[i];
                          final isActive = c.id == activeId;
                          return ListTile(
                            leading: Container(
                              width: 40,
                              height: 40,
                              decoration: BoxDecoration(
                                color: isActive
                                    ? scheme.primaryContainer
                                    : scheme.surfaceContainerHighest,
                                shape: BoxShape.circle,
                              ),
                              child: Icon(
                                c.pinned
                                    ? Icons.push_pin_rounded
                                    : Icons.chat_bubble_outline_rounded,
                                size: 18,
                                color: isActive
                                    ? scheme.onPrimaryContainer
                                    : scheme.onSurfaceVariant,
                              ),
                            ),
                            title: Text(
                              c.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              [
                                if (isActive) 'Current',
                                if ((c.folder ?? '').isNotEmpty) c.folder!,
                                if ((c.tags ?? '').isNotEmpty) c.tags!,
                                formatRelativeTime(c.updatedAt),
                              ].join(' · '),
                            ),
                            selected: isActive,
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  icon: Icon(
                                    c.pinned
                                        ? Icons.push_pin_rounded
                                        : Icons.push_pin_outlined,
                                  ),
                                  tooltip: c.pinned ? 'Unpin' : 'Pin',
                                  onPressed: () => _togglePin(c),
                                ),
                                PopupMenuButton<String>(
                                  tooltip: 'Conversation actions',
                                  onSelected: (value) {
                                    if (value == 'rename') {
                                      _renameConversation(c);
                                    } else if (value == 'copy') {
                                      _copyConversation(c);
                                    } else if (value == 'share') {
                                      _shareConversation(c);
                                    } else if (value == 'meta') {
                                      _editMeta(c);
                                    } else if (value == 'delete') {
                                      _confirmDelete(c);
                                    }
                                  },
                                  itemBuilder: (_) => const [
                                    PopupMenuItem(
                                      value: 'rename',
                                      child: Text('Rename'),
                                    ),
                                    PopupMenuItem(
                                      value: 'share',
                                      child: Text('Share as Markdown'),
                                    ),
                                    PopupMenuItem(
                                      value: 'copy',
                                      child: Text('Copy as Markdown'),
                                    ),
                                    PopupMenuItem(
                                      value: 'meta',
                                      child: Text('Folder & tags'),
                                    ),
                                    PopupMenuItem(
                                      value: 'delete',
                                      child: Text('Delete'),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                            onTap: () => _openConversation(c.id),
                          );
                        },
                                ),
                          ),
                        ],
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

class _HistoryFilter {
  const _HistoryFilter({
    required this.key,
    required this.value,
    required this.isTag,
  });

  final String key;
  final String value;
  final bool isTag;
}

class _SheetEmpty extends StatelessWidget {
  const _SheetEmpty({
    required this.icon,
    required this.title,
    required this.subtitle,
  });

  final IconData icon;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 40, color: scheme.onSurfaceVariant),
            const SizedBox(height: 12),
            Text(title, style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(
              subtitle,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PromptLibrarySheet extends ConsumerWidget {
  const _PromptLibrarySheet({required this.onSelected});

  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final prompts = ref.watch(promptLibraryProvider);
    final theme = Theme.of(context);
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.75,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 8, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text('Prompt library',
                        style: theme.textTheme.titleLarge),
                  ),
                  IconButton(
                    tooltip: 'Add prompt',
                    icon: const Icon(Icons.add_rounded),
                    onPressed: () async {
                      final created = await showDialog<PromptTemplate>(
                        context: context,
                        builder: (_) => const _PromptEditorDialog(),
                      );
                      if (created == null) return;
                      await ref
                          .read(promptLibraryProvider.notifier)
                          .add(created);
                    },
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListView.builder(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                itemCount: prompts.length,
                itemBuilder: (context, i) {
                  final prompt = prompts[i];
                  return Card(
                    margin: const EdgeInsets.only(bottom: 8),
                    child: ListTile(
                      title: Text(prompt.title),
                      subtitle: Text(
                        prompt.body,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Chip(
                            label: Text(prompt.category),
                            visualDensity: VisualDensity.compact,
                            labelStyle: theme.textTheme.labelSmall,
                          ),
                          if (!defaultPromptTemplates
                              .any((p) => p.id == prompt.id))
                            IconButton(
                              tooltip: 'Delete prompt',
                              icon: const Icon(Icons.delete_outline_rounded),
                              onPressed: () => ref
                                  .read(promptLibraryProvider.notifier)
                                  .remove(prompt.id),
                            ),
                        ],
                      ),
                      onTap: () => onSelected(prompt.body),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PromptEditorDialog extends StatefulWidget {
  const _PromptEditorDialog();

  @override
  State<_PromptEditorDialog> createState() => _PromptEditorDialogState();
}

class _PromptEditorDialogState extends State<_PromptEditorDialog> {
  final _title = TextEditingController();
  final _body = TextEditingController();
  final _category = TextEditingController(text: 'General');

  @override
  void dispose() {
    _title.dispose();
    _body.dispose();
    _category.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final title = _title.text.trim();
    final body = _body.text.trim();
    return AlertDialog(
      title: const Text('New prompt'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _title,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'Title'),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _body,
              minLines: 3,
              maxLines: 6,
              decoration: const InputDecoration(labelText: 'Prompt'),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _category,
              decoration: const InputDecoration(labelText: 'Category'),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: title.isEmpty || body.isEmpty
              ? null
              : () => Navigator.of(context).pop(
                    PromptTemplate(
                      id: 'custom_${DateTime.now().microsecondsSinceEpoch}',
                      title: title,
                      body: body,
                      category: _category.text.trim().isEmpty
                          ? 'General'
                          : _category.text.trim(),
                    ),
                  ),
          child: const Text('Save'),
        ),
      ],
    );
  }
}

/// Owns its TextEditingController so it is disposed only after the dialog's
/// exit animation has finished (disposing in the caller raced the route).
class _EditMessageDialog extends StatefulWidget {
  const _EditMessageDialog({
    required this.initialText,
    required this.hasLaterMessages,
  });

  final String initialText;
  final bool hasLaterMessages;

  @override
  State<_EditMessageDialog> createState() => _EditMessageDialogState();
}

class _EditMessageDialogState extends State<_EditMessageDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialText);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Edit message'),
      content: TextField(
        controller: _controller,
        autofocus: true,
        minLines: 1,
        maxLines: 6,
        decoration: InputDecoration(
          hintText: 'Message',
          helperText: widget.hasLaterMessages
              ? 'Sending again replaces this reply and everything after it.'
              : null,
          helperMaxLines: 2,
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_controller.text),
          child: const Text('Send'),
        ),
      ],
    );
  }
}

/// Rename dialog that owns its TextEditingController (same lifecycle reason
/// as [_EditMessageDialog]).
class _RenameConversationDialog extends StatefulWidget {
  const _RenameConversationDialog({required this.initialTitle});

  final String initialTitle;

  @override
  State<_RenameConversationDialog> createState() =>
      _RenameConversationDialogState();
}

class _RenameConversationDialogState extends State<_RenameConversationDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialTitle);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() => Navigator.of(context).pop(_controller.text);

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Rename conversation'),
      content: TextField(
        controller: _controller,
        autofocus: true,
        maxLength: 80,
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => _submit(),
        decoration: const InputDecoration(hintText: 'Conversation title'),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _submit,
          child: const Text('Save'),
        ),
      ],
    );
  }
}

class _ConversationMeta {
  const _ConversationMeta({required this.folder, required this.tags});
  final String folder;
  final String tags;
}

class _ConversationMetaDialog extends StatefulWidget {
  const _ConversationMetaDialog({required this.folder, required this.tags});
  final String folder;
  final String tags;

  @override
  State<_ConversationMetaDialog> createState() =>
      _ConversationMetaDialogState();
}

class _ConversationMetaDialogState extends State<_ConversationMetaDialog> {
  late final TextEditingController _folder;
  late final TextEditingController _tags;

  @override
  void initState() {
    super.initState();
    _folder = TextEditingController(text: widget.folder);
    _tags = TextEditingController(text: widget.tags);
  }

  @override
  void dispose() {
    _folder.dispose();
    _tags.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Folder & tags'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _folder,
            decoration: const InputDecoration(
              labelText: 'Folder',
              hintText: 'e.g. Work',
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _tags,
            decoration: const InputDecoration(
              labelText: 'Tags',
              hintText: 'comma,separated,tags',
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(
            _ConversationMeta(
                folder: _folder.text.trim(), tags: _tags.text.trim()),
          ),
          child: const Text('Save'),
        ),
      ],
    );
  }
}

/// Per-conversation sampling overrides (F8). When the switch is off the
/// chat uses the global Settings params; when on, the sliders below are
/// stored on the conversation and win for every generation in it.
class _ChatParamsSheet extends ConsumerStatefulWidget {
  const _ChatParamsSheet();

  @override
  ConsumerState<_ChatParamsSheet> createState() => _ChatParamsSheetState();
}

class _ChatParamsSheetState extends ConsumerState<_ChatParamsSheet> {
  late bool _enabled;
  late GenerationParams _draft;

  @override
  void initState() {
    super.initState();
    final chat = ref.read(chatControllerProvider);
    _enabled = chat.paramsOverride != null;
    _draft = chat.paramsOverride ?? ref.read(settingsProvider).params;
  }

  void _apply() {
    ref
        .read(chatControllerProvider.notifier)
        .setParamsOverride(_enabled ? _draft : null);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        20,
        4,
        20,
        20 + MediaQuery.of(context).viewInsets.bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Chat settings',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 4),
          Text(
            'Sampling for this conversation only. Off = the global '
            'defaults from Settings.',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Custom sampling for this chat'),
            value: _enabled,
            onChanged: (v) {
              setState(() => _enabled = v);
              _apply();
            },
          ),
          _SheetParamSlider(
            label: 'Temperature',
            value: _draft.temperature,
            min: 0,
            max: 2,
            divisions: 40,
            display: _draft.temperature.toStringAsFixed(2),
            enabled: _enabled,
            onChanged: (v) {
              setState(() => _draft = _draft.copyWith(temperature: v));
              _apply();
            },
          ),
          _SheetParamSlider(
            label: 'Top P',
            value: _draft.topP,
            min: 0,
            max: 1,
            divisions: 20,
            display: _draft.topP.toStringAsFixed(2),
            enabled: _enabled,
            onChanged: (v) {
              setState(() => _draft = _draft.copyWith(topP: v));
              _apply();
            },
          ),
          _SheetParamSlider(
            label: 'Top K',
            value: _draft.topK.toDouble(),
            min: 0,
            max: 100,
            divisions: 100,
            display: _draft.topK.toString(),
            enabled: _enabled,
            onChanged: (v) {
              setState(() => _draft = _draft.copyWith(topK: v.round()));
              _apply();
            },
          ),
          _SheetParamSlider(
            label: 'Max tokens',
            value: _draft.maxTokens.toDouble(),
            min: 128,
            max: 8192,
            divisions: 63,
            display: _draft.maxTokens.toString(),
            enabled: _enabled,
            onChanged: (v) {
              setState(() => _draft = _draft.copyWith(maxTokens: v.round()));
              _apply();
            },
          ),
        ],
      ),
    );
  }
}

class _SheetParamSlider extends StatelessWidget {
  const _SheetParamSlider({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.display,
    required this.enabled,
    required this.onChanged,
  });

  final String label;
  final double value;
  final double min;
  final double max;
  final int divisions;
  final String display;
  final bool enabled;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        SizedBox(width: 96, child: Text(label)),
        Expanded(
          child: Slider(
            value: value.clamp(min, max),
            min: min,
            max: max,
            divisions: divisions,
            onChanged: enabled ? onChanged : null,
          ),
        ),
        SizedBox(
          width: 52,
          child: Text(display, textAlign: TextAlign.end),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Follow-up suggestion chips (F13)
// ---------------------------------------------------------------------------

class _FollowUpChips extends StatelessWidget {
  const _FollowUpChips({
    required this.suggestions,
    required this.onPick,
    required this.onDismiss,
  });

  final List<String> suggestions;
  final ValueChanged<String> onPick;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 0, 4, 4),
      child: Row(
        children: [
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final suggestion in suggestions)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ActionChip(
                        avatar: const Icon(Icons.reply_rounded, size: 16),
                        label: Text(suggestion),
                        onPressed: () => onPick(suggestion),
                      ),
                    ),
                ],
              ),
            ),
          ),
          IconButton(
            tooltip: 'Dismiss suggestions',
            icon: const Icon(Icons.close_rounded, size: 18),
            onPressed: onDismiss,
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Document context chip (F14)
// ---------------------------------------------------------------------------

class _DocumentContextChip extends StatelessWidget {
  const _DocumentContextChip({
    required this.name,
    required this.chunkCount,
    required this.charCount,
    required this.onRemove,
  });

  final String name;
  final int chunkCount;
  final int charCount;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
      child: Row(
        children: [
          Icon(Icons.description_outlined, size: 18, color: scheme.primary),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Document context: $name - $chunkCount chunk(s), '
              '$charCount characters',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelMedium,
            ),
          ),
          IconButton(
            tooltip: 'Remove document',
            icon: const Icon(Icons.close_rounded, size: 18),
            onPressed: onRemove,
          ),
        ],
      ),
    );
  }
}
