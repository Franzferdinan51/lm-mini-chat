import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/routine_service.dart';
import '../state/providers.dart';

Future<void> showRoutineSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => const RoutineSheet(),
  );
}

class RoutineSheet extends ConsumerStatefulWidget {
  const RoutineSheet({super.key});

  @override
  ConsumerState<RoutineSheet> createState() => _RoutineSheetState();
}

class _RoutineSheetState extends ConsumerState<RoutineSheet> {
  List<Routine> _routines = const [];
  bool _loading = true;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final routines = await ref.read(routineServiceProvider).load();
    if (!mounted) return;
    setState(() {
      _routines = routines;
      _loading = false;
    });
  }

  Future<void> _add() async {
    final title = TextEditingController();
    final prompt = TextEditingController();
    var interval = 60;
    final created = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: const Text('New routine'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: title,
                  autofocus: true,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(
                    labelText: 'Title',
                    hintText: 'Morning brief',
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: prompt,
                  minLines: 3,
                  maxLines: 6,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(
                    labelText: 'Prompt',
                    hintText: 'Summarize what changed since yesterday.',
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  'Repeat',
                  style: Theme.of(dialogContext).textTheme.titleSmall,
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    for (final minutes in const [30, 60, 360, 1440])
                      ChoiceChip(
                        label: Text(
                          minutes == 1440
                              ? 'Daily'
                              : minutes == 60
                              ? 'Hourly'
                              : minutes == 360
                              ? 'Every 6h'
                              : 'Every 30m',
                        ),
                        selected: interval == minutes,
                        onSelected: (_) =>
                            setDialogState(() => interval = minutes),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                Text(
                  'Runs while LM Mini Chat is open and idle, using the active '
                  'model. Each result is saved as a new chat titled '
                  '"Routine: …".',
                  style: Theme.of(dialogContext).textTheme.bodySmall,
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Save routine'),
            ),
          ],
        ),
      ),
    );
    if (created != true) return;
    setState(() => _busy = true);
    try {
      await ref
          .read(routineServiceProvider)
          .add(
            title: title.text,
            prompt: prompt.text,
            intervalMinutes: interval,
          );
      await _load();
    } on FormatException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _toggle(Routine routine, bool value) async {
    await ref.read(routineServiceProvider).update(routine.id, enabled: value);
    await _load();
  }

  Future<void> _delete(Routine routine) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete routine?'),
        content: Text('Remove "${routine.title}" from this device.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await ref.read(routineServiceProvider).remove(routine.id);
    await _load();
  }

  String _nextLabel(Routine routine) {
    if (!routine.enabled) return 'Paused';
    final next = routine.nextDue()?.toLocal();
    if (next == null) return routine.intervalLabel;
    final now = DateTime.now();
    final diff = next.difference(now);
    if (diff.inMinutes <= 0) return 'Due now';
    if (diff.inMinutes < 60) return 'Next in ${diff.inMinutes} min';
    if (diff.inHours < 24) return 'Next in ${diff.inHours}h';
    return 'Next ${next.month}/${next.day} ${next.hour.toString().padLeft(2, '0')}:${next.minute.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 0, 18, 18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Scheduled routines',
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Repeating prompts that run while the app is open.',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
                FilledButton.icon(
                  onPressed: _busy ? null : _add,
                  icon: const Icon(Icons.add_rounded),
                  label: const Text('Add'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (_loading)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_routines.isEmpty)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Text(
                  'No routines yet. Add one to get a recurring summary, check, '
                  'or reminder in its own chat.',
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              )
            else
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(context).size.height * 0.55,
                ),
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: _routines.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (context, index) {
                    final routine = _routines[index];
                    return Container(
                      padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  routine.title,
                                  style: Theme.of(context)
                                      .textTheme
                                      .titleMedium,
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  routine.prompt,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  '${routine.intervalLabel} · ${_nextLabel(routine)}',
                                  style: Theme.of(context).textTheme.labelSmall
                                      ?.copyWith(color: scheme.primary),
                                ),
                              ],
                            ),
                          ),
                          Switch.adaptive(
                            value: routine.enabled,
                            onChanged: (value) => _toggle(routine, value),
                          ),
                          IconButton(
                            tooltip: 'Delete routine',
                            icon: const Icon(Icons.delete_outline_rounded),
                            onPressed: () => _delete(routine),
                          ),
                        ],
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
