import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/chat/chat_controller.dart';
import '../state/providers.dart';
import 'moa_presets_sheet.dart';

/// Compact horizontal strip of agent quick actions above the composer.
/// Keeps narrow portrait widths overflow-free via horizontal scrolling.
class AgentQuickActionsBar extends ConsumerWidget {
  const AgentQuickActionsBar({
    super.key,
    required this.composer,
    required this.onInsertToken,
  });

  final TextEditingController composer;
  final void Function(String token) onInsertToken;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final moaActive = ref.watch(settingsProvider).moaActivePresetId != null;
    final goal = ref.watch(chatControllerProvider.select((s) => s.goal ?? ''));
    final goalPaused =
        ref.watch(chatControllerProvider.select((s) => s.goalPaused));
    final notifier = ref.read(chatControllerProvider.notifier);

    Widget chip(String label, IconData icon, VoidCallback onTap,
        {bool selected = false}) {
      return Padding(
        padding: const EdgeInsets.only(right: 6),
        child: ActionChip(
          visualDensity: VisualDensity.compact,
          padding: const EdgeInsets.symmetric(horizontal: 4),
          avatar: Icon(icon, size: 15),
          label: Text(label, style: const TextStyle(fontSize: 12)),
          color: selected
              ? WidgetStatePropertyAll(
                  Theme.of(context).colorScheme.secondaryContainer,
                )
              : null,
          onPressed: onTap,
        ),
      );
    }

    return SizedBox(
      height: 36,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 1),
        children: [
          chip('MoA', Icons.groups_rounded, () {
            MoaPresetsSheet.show(context, pickerMode: true);
          }, selected: moaActive),
          chip('Goal', Icons.flag_outlined,
              () => _showGoalDialog(context, goal: goal, goalPaused: goalPaused)),
          chip('Loop', Icons.loop_rounded, () => _showLoopDialog(context)),
          chip('@note', Icons.sticky_note_2_outlined,
              () => onInsertToken('@note:')),
          chip('@skill', Icons.bolt_outlined,
              () => onInsertToken('@skill:')),
          chip('@url', Icons.link_rounded, () => onInsertToken('@url:')),
          chip('@chat', Icons.history_rounded,
              () => onInsertToken('@chat:')),
          chip('Review', Icons.fact_check_outlined, () {
            notifier.requestLearningReview();
          }),
        ],
      ),
    );
  }

  static void insertIntoComposer(TextEditingController c, String token) {
    final sel = c.selection;
    final start = sel.isValid && sel.start >= 0 ? sel.start : c.text.length;
    final end = sel.isValid && sel.end >= start ? sel.end : start;
    final needsSpace = start > 0 && !c.text[start - 1].trim().isEmpty;
    final insert = '${needsSpace ? ' ' : ''}$token';
    c.value = TextEditingValue(
      text: c.text.replaceRange(start, end, insert),
      selection: TextSelection.collapsed(offset: start + insert.length),
    );
  }

  static Future<void> _showGoalDialog(
    BuildContext context, {
    required String goal,
    required bool goalPaused,
  }) {
    final controller = ProviderScope.containerOf(context, listen: false)
        .read(chatControllerProvider.notifier);
    final existing = goal;
    final field = TextEditingController(text: existing);
    return showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Standing goal'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'The model keeps working toward this goal after each reply until '
              'a small judge marks it done or hits the turn budget.',
            ),
            const SizedBox(height: 12),
            TextField(
              controller: field,
              autofocus: true,
              maxLines: 3,
              minLines: 1,
              decoration: const InputDecoration(
                labelText: 'Goal',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          if (existing.isNotEmpty) ...[
            TextButton(
              onPressed: () {
                Navigator.of(ctx).pop();
                controller.send(goalPaused ? '/goal resume' : '/goal pause');
              },
              child: Text(goalPaused ? 'Resume' : 'Pause'),
            ),
            TextButton(
              onPressed: () {
                Navigator.of(ctx).pop();
                controller.send('/goal clear');
              },
              child: const Text('Clear'),
            ),
          ],
          FilledButton(
            onPressed: () {
              final v = field.text.trim();
              Navigator.of(ctx).pop();
              if (v.isNotEmpty) controller.send('/goal $v');
            },
            child: const Text('Set goal'),
          ),
        ],
      ),
    );
  }

  static Future<void> _showLoopDialog(BuildContext context) {
    final container = ProviderScope.containerOf(context, listen: false);
    final intervalField = TextEditingController(text: '5m');
    final promptField = TextEditingController();
    return showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Session loop'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Runs a prompt on an interval (like 5m, 30s, 1.5h) or self-paced '
                '(leave blank). Stops with LOOP_COMPLETE, /loop stop, or caps.',
              ),
              const SizedBox(height: 12),
              TextField(
                controller: intervalField,
                decoration: const InputDecoration(
                  labelText: 'Interval (blank = self-paced)',
                  hintText: '5m',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: promptField,
                maxLines: 3,
                minLines: 2,
                decoration: const InputDecoration(
                  labelText: 'What to do on each wakeup',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.of(ctx).pop();
              container.read(chatControllerProvider.notifier).send('/loop');
            },
            child: const Text('Status'),
          ),
          FilledButton(
            onPressed: () {
              final iv = intervalField.text.trim();
              final prompt = promptField.text.trim();
              Navigator.of(ctx).pop();
              if (prompt.isEmpty) return;
              final args = iv.isEmpty ? prompt : '$iv $prompt';
              container
                  .read(chatControllerProvider.notifier)
                  .send('/loop $args --later');
            },
            child: const Text('Start loop'),
          ),
        ],
      ),
    );
  }
}

/// Compact card showing the active `/goal` with Pause/Resume and Clear.
class AgentGoalCard extends ConsumerWidget {
  const AgentGoalCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final goal = ref.watch(chatControllerProvider.select((s) => s.goal));
    final paused =
        ref.watch(chatControllerProvider.select((s) => s.goalPaused));
    if (goal == null || goal.trim().isEmpty) return const SizedBox.shrink();
    final notifier = ref.read(chatControllerProvider.notifier);
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 2, 12, 4),
      child: Card(
        margin: EdgeInsets.zero,
        color: scheme.tertiaryContainer.withValues(alpha: 0.45),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
          child: Row(
            children: [
              Icon(Icons.flag_rounded, size: 18, color: scheme.tertiary),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      paused ? 'Goal (paused)' : 'Goal (auto-continue)',
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                    ),
                    Text(
                      goal,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              TextButton(
                onPressed: () =>
                    notifier.send(paused ? '/goal resume' : '/goal pause'),
                child: Text(paused ? 'Resume' : 'Pause'),
              ),
              IconButton(
                tooltip: 'Clear goal',
                onPressed: () => notifier.send('/goal clear'),
                icon: const Icon(Icons.close_rounded, size: 18),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Live session loop card above the composer (Hermes loop status bar port).
class AgentLoopCard extends ConsumerWidget {
  const AgentLoopCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final loop = ref.watch(chatControllerProvider.select((s) => s.loop));
    if (loop == null) return const SizedBox.shrink();
    final notifier = ref.read(chatControllerProvider.notifier);
    final scheme = Theme.of(context).colorScheme;

    final next = loop.nextRunAt;
    String timing = loop.cadenceLabel;
    if (!loop.paused && next != null) {
      final diff = next.difference(DateTime.now());
      timing = diff.isNegative
          ? '${loop.cadenceLabel} · due'
          : '${loop.cadenceLabel} · next in ${_shortDiff(diff)}';
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 2, 12, 4),
      child: Card(
        margin: EdgeInsets.zero,
        color: loop.paused
            ? scheme.surfaceContainerHighest
            : scheme.primaryContainer.withValues(alpha: 0.35),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
          child: Row(
            children: [
              Icon(Icons.loop_rounded, size: 18, color: scheme.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Loop ${loop.paused ? 'paused' : 'active'} · '
                      '$timing · ${loop.ticksFired} run(s)'
                      '${loop.maxRuns != null ? ' of ${loop.maxRuns}' : ''}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelSmall,
                    ),
                    Text(
                      loop.prompt,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              TextButton(
                onPressed: () =>
                    loop.paused ? notifier.resumeLoop() : notifier.pauseLoop(),
                child: Text(loop.paused ? 'Resume' : 'Pause'),
              ),
              IconButton(
                tooltip: 'Stop loop',
                onPressed: () => notifier.stopLoop(),
                icon: const Icon(Icons.stop_circle_outlined, size: 20),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static String _shortDiff(Duration d) {
    final s = d.inSeconds;
    if (s < 60) return '${s}s';
    if (s < 3600) return '${s ~/ 60}m ${s % 60}s';
    return '${s ~/ 3600}h ${(s % 3600) ~/ 60}m';
  }
}

/// Collapsible live plan checklist maintained by the `todo` tool.
class AgentPlanCard extends ConsumerStatefulWidget {
  const AgentPlanCard({super.key});

  @override
  ConsumerState<AgentPlanCard> createState() => _AgentPlanCardState();
}

class _AgentPlanCardState extends ConsumerState<AgentPlanCard> {
  bool _expanded = true;

  @override
  Widget build(BuildContext context) {
    final todos = ref.watch(chatControllerProvider.select((s) => s.todos));
    if (todos.isEmpty) return const SizedBox.shrink();
    final notifier = ref.read(chatControllerProvider.notifier);
    final scheme = Theme.of(context).colorScheme;
    final done = todos.where((t) => t.status == 'completed').length;

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 2, 12, 4),
      child: Card(
        margin: EdgeInsets.zero,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () => setState(() => _expanded = !_expanded),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
                child: Row(
                  children: [
                    Icon(Icons.checklist_rounded, size: 18, color: scheme.primary),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Agent plan · $done/${todos.length} done',
                        style: Theme.of(context).textTheme.labelLarge,
                      ),
                    ),
                    IconButton(
                      tooltip: 'Clear plan',
                      onPressed: () => notifier.clearTodos(),
                      icon: const Icon(Icons.clear_all_rounded, size: 18),
                    ),
                    Icon(
                      _expanded
                          ? Icons.expand_more_rounded
                          : Icons.chevron_right_rounded,
                      size: 20,
                    ),
                    const SizedBox(width: 4),
                  ],
                ),
              ),
            ),
            if (_expanded)
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 190),
                child: ListView.builder(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(4, 0, 8, 6),
                  itemCount: todos.length,
                  itemBuilder: (context, i) {
                    final item = todos[i];
                    return InkWell(
                      onTap: () => notifier.cycleTodoItem(i),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              _statusIcon(item.status),
                              size: 17,
                              color: item.status == 'completed'
                                  ? scheme.primary
                                  : scheme.onSurfaceVariant,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                item.content,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context)
                                    .textTheme
                                    .bodySmall
                                    ?.copyWith(
                                      decoration:
                                          item.status == 'completed'
                                              ? TextDecoration.lineThrough
                                              : null,
                                    ),
                              ),
                            ),
                          ],
                        ),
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

  static IconData _statusIcon(String status) => switch (status) {
        'completed' => Icons.check_circle_rounded,
        'in_progress' => Icons.timelapse_rounded,
        'cancelled' => Icons.remove_circle_outline_rounded,
        _ => Icons.radio_button_unchecked_rounded,
      };
}

/// Banner for background or `/refine` learning review awaiting user choice.
class AgentReviewBanner extends ConsumerWidget {
  const AgentReviewBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final review =
        ref.watch(chatControllerProvider.select((s) => s.pendingReview));
    if (review == null) return const SizedBox.shrink();
    final notifier = ref.read(chatControllerProvider.notifier);
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 2, 12, 4),
      child: Card(
        margin: EdgeInsets.zero,
        color: scheme.primaryContainer.withValues(alpha: 0.45),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
          child: Row(
            children: [
              Icon(Icons.fact_check_outlined, size: 20, color: scheme.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Review suggestions (${review.itemCount} updates)',
                  style: Theme.of(context).textTheme.labelLarge,
                ),
              ),
              FilledButton.tonal(
                onPressed: () => LearningReviewSheet.show(context, review),
                child: const Text('Review'),
              ),
              IconButton(
                tooltip: 'Dismiss review',
                onPressed: notifier.dismissPendingReview,
                icon: const Icon(Icons.close_rounded, size: 18),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Non-error status banner for loop/goal completion or context warnings.
class AgentNoticeBar extends ConsumerWidget {
  const AgentNoticeBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notice =
        ref.watch(chatControllerProvider.select((s) => s.agentNotice));
    if (notice == null || notice.isEmpty) return const SizedBox.shrink();
    final notifier = ref.read(chatControllerProvider.notifier);
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
      child: Container(
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest.withValues(alpha: 0.6),
          borderRadius: BorderRadius.circular(10),
        ),
        padding: const EdgeInsets.fromLTRB(10, 4, 2, 4),
        child: Row(
          children: [
            Icon(Icons.auto_awesome_rounded, size: 15, color: scheme.primary),
            const SizedBox(width: 8),
            Expanded(
              child: Text(notice, style: Theme.of(context).textTheme.bodySmall),
            ),
            IconButton(
              tooltip: 'Dismiss',
              onPressed: notifier.dismissAgentNotice,
              icon: const Icon(Icons.close_rounded, size: 16),
            ),
          ],
        ),
      ),
    );
  }
}

/// Checkbox review sheet for Hermes closed-loop learning proposals.
/// Nothing touches memory or skills until the user explicitly taps Apply.
class LearningReviewSheet extends ConsumerStatefulWidget {
  const LearningReviewSheet({super.key, required this.proposal});

  final LearningReviewProposal proposal;

  static Future<void> show(
    BuildContext context,
    LearningReviewProposal proposal,
  ) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.of(context).viewInsets.bottom,
        ),
        child: SizedBox(
          height: MediaQuery.of(context).size.height * 0.82,
          child: LearningReviewSheet(proposal: proposal),
        ),
      ),
    );
  }

  @override
  ConsumerState<LearningReviewSheet> createState() =>
      _LearningReviewSheetState();
}

class _LearningReviewSheetState extends ConsumerState<LearningReviewSheet> {
  late final Set<String> _checked;
  bool _applying = false;

  @override
  void initState() {
    super.initState();
    _checked = <String>{
      for (var i = 0; i < widget.proposal.memoryFacts.length; i++) 'm:$i',
      for (var i = 0; i < widget.proposal.userFacts.length; i++) 'u:$i',
      for (var i = 0; i < widget.proposal.skillCreates.length; i++) 'c:$i',
      for (var i = 0; i < widget.proposal.skillPatches.length; i++) 'p:$i',
    };
  }

  Widget _itemRow(
    String key,
    String title,
    String body, {
    bool expandable = false,
  }) {
    final checked = _checked.contains(key);
    return CheckboxListTile(
      value: checked,
      onChanged: (v) => setState(() {
        if (v == true) {
          _checked.add(key);
        } else {
          _checked.remove(key);
        }
      }),
      title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Text(
        body,
        maxLines: expandable ? 4 : 3,
        overflow: TextOverflow.ellipsis,
      ),
      controlAffinity: ListTileControlAffinity.leading,
      contentPadding: EdgeInsets.zero,
    );
  }

  Future<void> _apply() async {
    if (_applying) return;
    setState(() => _applying = true);
    final p = widget.proposal;
    final result =
        await ref.read(chatControllerProvider.notifier).applyLearningReviewSelection(
      memoryFacts: [
        for (var i = 0; i < p.memoryFacts.length; i++)
          if (_checked.contains('m:$i')) p.memoryFacts[i],
      ],
      userFacts: [
        for (var i = 0; i < p.userFacts.length; i++)
          if (_checked.contains('u:$i')) p.userFacts[i],
      ],
      skillCreates: [
        for (var i = 0; i < p.skillCreates.length; i++)
          if (_checked.contains('c:$i')) p.skillCreates[i],
      ],
      skillPatches: [
        for (var i = 0; i < p.skillPatches.length; i++)
          if (_checked.contains('p:$i')) p.skillPatches[i],
      ],
    );
    if (!mounted) return;
    Navigator.of(context).pop();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(result)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.proposal;
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
          child: Row(
            children: [
              Expanded(
                child: Text('Learning review',
                    style: Theme.of(context).textTheme.titleLarge),
              ),
              Text('${_checked.length} selected',
                  style: Theme.of(context).textTheme.labelMedium),
            ],
          ),
        ),
        if (p.summary.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text(p.summary,
                style: Theme.of(context)
                    .textTheme
                    .bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant)),
          ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            children: [
              if (p.memoryFacts.isNotEmpty) ...[
                Text('Memory notes', style: Theme.of(context).textTheme.titleSmall),
                for (var i = 0; i < p.memoryFacts.length; i++)
                  _itemRow('m:$i', 'Save to memory', p.memoryFacts[i]),
              ],
              if (p.userFacts.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text('User profile', style: Theme.of(context).textTheme.titleSmall),
                for (var i = 0; i < p.userFacts.length; i++)
                  _itemRow('u:$i', 'Save to profile', p.userFacts[i]),
              ],
              if (p.skillCreates.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text('New skills', style: Theme.of(context).textTheme.titleSmall),
                for (var i = 0; i < p.skillCreates.length; i++)
                  _itemRow(
                    'c:$i',
                    p.skillCreates[i].name,
                    '${p.skillCreates[i].description}\n${p.skillCreates[i].instructions}',
                    expandable: true,
                  ),
              ],
              if (p.skillPatches.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text('Skill updates', style: Theme.of(context).textTheme.titleSmall),
                for (var i = 0; i < p.skillPatches.length; i++)
                  _itemRow(
                    'p:$i',
                    'Update ${p.skillPatches[i].name}',
                    p.skillPatches[i].oldText.isEmpty
                        ? 'Add lesson: ${p.skillPatches[i].newText}'
                        : 'Replace "${p.skillPatches[i].oldText}" with "${p.skillPatches[i].newText}"',
                    expandable: true,
                  ),
              ],
            ],
          ),
        ),
        SafeArea(
          minimum: const EdgeInsets.fromLTRB(20, 8, 20, 12),
          child: Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: _applying ? null : () => Navigator.of(context).pop(),
                  child: const Text('Cancel'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                flex: 2,
                child: FilledButton.icon(
                  onPressed: _applying ? null : _apply,
                  icon: const Icon(Icons.check_rounded),
                  label: Text(_applying ? 'Saving…' : 'Save selected'),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
