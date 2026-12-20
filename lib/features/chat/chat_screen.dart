import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/chat_db.dart';
import '../../services/inference_engine.dart';
import '../../state/providers.dart';
import 'chat_controller.dart';

class ChatScreen extends ConsumerStatefulWidget {
  const ChatScreen({super.key});

  @override
  ConsumerState<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends ConsumerState<ChatScreen> {
  final _composer = TextEditingController();
  final _systemPrompt = TextEditingController();
  final _scroll = ScrollController();

  @override
  void dispose() {
    _composer.dispose();
    _systemPrompt.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.animateTo(
          _scroll.position.maxScrollExtent,
          duration: const Duration(milliseconds: 150),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _send() async {
    final text = _composer.text;
    if (text.trim().isEmpty) return;
    final accepted =
        await ref.read(chatControllerProvider.notifier).send(text);
    // Only clear once the send was accepted, and only if the user has not
    // already typed something new in the meantime — never eat a draft.
    if (accepted && _composer.text == text) {
      _composer.clear();
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(chatControllerProvider);
    final models = ref.watch(serverModelsProvider);

    ref.listen(chatControllerProvider, (_, __) => _scrollToBottom());
    // Keep the system-prompt field in sync when a conversation is opened
    // (its stored prompt is loaded into state by the controller).
    ref.listen(
      chatControllerProvider.select((s) => s.systemPrompt),
      (_, next) {
        if (_systemPrompt.text != next) _systemPrompt.text = next;
      },
    );

    return Scaffold(
      appBar: AppBar(
        title: Text(models.activeModel?.id ?? 'LM Mini Chat'),
        actions: [
          IconButton(
            icon: const Icon(Icons.search),
            tooltip: 'Search history',
            onPressed: () => _showSearch(context),
          ),
          IconButton(
            icon: const Icon(Icons.history),
            tooltip: 'Conversations',
            onPressed: () => _showHistory(context),
          ),
          IconButton(
            icon: const Icon(Icons.add_comment_outlined),
            tooltip: 'New chat',
            onPressed: () {
              _systemPrompt.clear();
              ref.read(chatControllerProvider.notifier).newConversation();
            },
          ),
        ],
      ),
      body: Column(
        children: [
          ExpansionTile(
            title: const Text('System prompt'),
            childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            children: [
              TextField(
                controller: _systemPrompt,
                maxLines: 3,
                decoration: const InputDecoration(
                  hintText: 'e.g. You are a concise assistant.',
                  border: OutlineInputBorder(),
                ),
                onChanged: ref
                    .read(chatControllerProvider.notifier)
                    .setSystemPrompt,
              ),
            ],
          ),
          if (state.error != null)
            MaterialBanner(
              content: Text(state.error!),
              actions: [
                TextButton(
                  onPressed: () =>
                      ref.read(chatControllerProvider.notifier).clearError(),
                  child: const Text('Dismiss'),
                ),
              ],
            ),
          Expanded(
            child: state.messages.isEmpty
                ? const Center(
                    child: Padding(
                      padding: EdgeInsets.all(24),
                      child: Text(
                        'Pick a model in the Models tab, then say hello.\n'
                        'Chats are stored only on this phone; prompts go '
                        'only to your own server.',
                        textAlign: TextAlign.center,
                      ),
                    ),
                  )
                : ListView.builder(
                    controller: _scroll,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    itemCount: state.messages.length,
                    itemBuilder: (context, i) =>
                        _MessageBubble(message: state.messages[i]),
                  ),
          ),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: TextField(
                      controller: _composer,
                      minLines: 1,
                      maxLines: 5,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => _send(),
                      decoration: const InputDecoration(
                        hintText: 'Message…',
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (state.isGenerating)
                    IconButton.filled(
                      icon: const Icon(Icons.stop),
                      tooltip: 'Stop generating',
                      onPressed: () =>
                          ref.read(chatControllerProvider.notifier).stop(),
                    )
                  else
                    IconButton.filled(
                      icon: const Icon(Icons.send),
                      tooltip: 'Send',
                      onPressed: _send,
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _showHistory(BuildContext context) async {
    final db = ref.read(chatDbProvider);
    await showModalBottomSheet<void>(
      context: context,
      builder: (sheetContext) {
        return StreamBuilder<List<Conversation>>(
          stream: db.watchConversations(),
          builder: (context, snapshot) {
            final conversations = snapshot.data ?? const <Conversation>[];
            if (conversations.isEmpty) {
              return const Padding(
                padding: EdgeInsets.all(24),
                child: Text('No conversations yet.'),
              );
            }
            return ListView.builder(
              shrinkWrap: true,
              itemCount: conversations.length,
              itemBuilder: (context, i) {
                final c = conversations[i];
                return ListTile(
                  title: Text(c.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text(c.updatedAt.toLocal().toString()),
                  trailing: IconButton(
                    icon: const Icon(Icons.delete_outline),
                    // Route through the controller: if this is the open
                    // conversation, it also resets the active id/state.
                    onPressed: () => ref
                        .read(chatControllerProvider.notifier)
                        .deleteConversation(c.id),
                  ),
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    ref
                        .read(chatControllerProvider.notifier)
                        .loadConversation(c.id);
                  },
                );
              },
            );
          },
        );
      },
    );
  }

  Future<void> _showSearch(BuildContext context) async {
    final db = ref.read(chatDbProvider);
    final queryController = TextEditingController();
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('Search history'),
          content: StatefulBuilder(
            builder: (context, setState) {
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: queryController,
                    autofocus: true,
                    decoration: const InputDecoration(
                      hintText: 'Search message text…',
                    ),
                    onChanged: (_) => setState(() {}),
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    height: 240,
                    width: 320,
                    child: queryController.text.trim().isEmpty
                        ? const Center(child: Text('Type to search.'))
                        : FutureBuilder<List<Message>>(
                            future: db.searchMessages(queryController.text),
                            builder: (context, snapshot) {
                              final results =
                                  snapshot.data ?? const <Message>[];
                              if (results.isEmpty) {
                                return const Center(
                                    child: Text('No matches.'));
                              }
                              return ListView.builder(
                                itemCount: results.length,
                                itemBuilder: (context, i) {
                                  final m = results[i];
                                  return ListTile(
                                    title: Text(
                                      m.content,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    subtitle: Text(m.role),
                                    onTap: () {
                                      Navigator.of(dialogContext).pop();
                                      ref
                                          .read(chatControllerProvider.notifier)
                                          .loadConversation(m.conversationId);
                                    },
                                  );
                                },
                              );
                            },
                          ),
                  ),
                ],
              );
            },
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Close'),
            ),
          ],
        );
      },
    );
    queryController.dispose();
  }
}

/// The chain-of-thought attached to an assistant message.
///
/// While the model is still only thinking (streaming, no reply text yet)
/// the reasoning is shown live under a "Thinking…" label — otherwise a
/// reasoning model looks hung. Once it's a finished artifact (or the
/// reply has started) it collapses into a "Thinking" tile the user can
/// expand.
class _ReasoningView extends StatelessWidget {
  const _ReasoningView({required this.message});

  final UiMessage message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final reasoningText = SelectableText(
      message.reasoning,
      style: theme.textTheme.bodySmall?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
        fontStyle: FontStyle.italic,
      ),
    );
    final showLive = message.isStreaming && message.content.isEmpty;
    if (showLive) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Thinking…',
              style: theme.textTheme.labelMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 2),
            reasoningText,
          ],
        ),
      );
    }
    return ExpansionTile(
      title: Text(
        'Thinking',
        style: theme.textTheme.labelMedium?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
      tilePadding: EdgeInsets.zero,
      childrenPadding: const EdgeInsets.only(bottom: 6),
      shape: const Border(),
      collapsedShape: const Border(),
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: reasoningText,
        ),
      ],
    );
  }
}

class _MessageBubble extends StatelessWidget {
  const _MessageBubble({required this.message});

  final UiMessage message;

  @override
  Widget build(BuildContext context) {
    final isUser = message.role == ChatRole.user;
    final theme = Theme.of(context);
    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width * 0.85,
        ),
        decoration: BoxDecoration(
          color: isUser
              ? theme.colorScheme.primaryContainer
              : theme.colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(12),
        ),
        child: isUser
            ? SelectableText(message.content)
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (message.reasoning.isNotEmpty)
                    _ReasoningView(message: message),
                  if (message.content.isNotEmpty)
                    MarkdownBody(
                      data: message.content,
                      selectable: true,
                    )
                  else if (message.isStreaming && message.reasoning.isEmpty)
                    const Text('…'),
                  if (message.isStreaming)
                    const Padding(
                      padding: EdgeInsets.only(top: 6),
                      child: SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
                ],
              ),
      ),
    );
  }
}
