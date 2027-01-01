import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/notebook_service.dart';
import '../state/providers.dart';

/// Phone-friendly editor for the local Markdown notebook and on-demand
/// skills, adapted from My Marimo's local-first data model.
class NotebookSheet extends ConsumerStatefulWidget {
  const NotebookSheet({super.key, this.initialTab = 0});

  /// 0 = Notes, 1 = Reminders, 2 = Skills.
  final int initialTab;

  @override
  ConsumerState<NotebookSheet> createState() => _NotebookSheetState();
}

class _NotebookSheetState extends ConsumerState<NotebookSheet> {
  bool _loading = true;
  late int _tab = widget.initialTab.clamp(0, 2);
  String? _error;
  List<NoteSummary> _notes = const [];
  List<NotebookSkill> _skills = const [];
  Map<String, SkillUsage> _skillUsage = const {};
  List<NotebookReminder> _reminders = const [];

  NotebookService get _service => ref.read(notebookServiceProvider);

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final notes = await _service.listNotes();
      final skills = await _service.listSkills();
      final usage = await _service.skillUsage();
      final reminders = await _service.listReminders();
      if (!mounted) return;
      setState(() {
        _notes = notes;
        _skills = skills;
        _skillUsage = usage;
        _reminders = reminders;
        _error = null;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Could not open the notebook: $e';
        _loading = false;
      });
    }
  }

  void _toast(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _editNote(String? date) async {
    final target = date ?? _service.resolveNoteDate('today');
    NoteDocument doc;
    try {
      doc = await _service.readNote(target);
    } on NotebookException catch (e) {
      _toast(e.message);
      return;
    }
    if (!mounted) return;
    final content = await showDialog<String>(
      context: context,
      builder: (_) =>
          _NoteEditorDialog(date: target, initialContent: doc.content),
    );
    if (content == null || !mounted) return;
    try {
      await _service.writeNote(target, content);
      await _load();
      if (mounted) _toast('Saved notes/$target.md');
    } on NotebookException catch (e) {
      if (mounted) _toast(e.message);
    }
  }

  Future<void> _deleteNote(NoteSummary note) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Delete notes/${note.date}.md?'),
        content: const Text(
          'This removes that local note. It cannot be undone.',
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
    if (confirmed != true || !mounted) return;
    try {
      await _service.deleteNote(note.date);
      await _load();
      if (mounted) _toast('Deleted notes/${note.date}.md');
    } on NotebookException catch (e) {
      if (mounted) _toast(e.message);
    }
  }

  Future<void> _addReminder() async {
    final draft = await showDialog<({String task, String? due})>(
      context: context,
      builder: (_) => const _ReminderEditorDialog(),
    );
    if (draft == null || !mounted) return;
    try {
      await _service.appendReminder(draft.task, due: draft.due);
      await _load();
      if (mounted) _toast('Reminder saved.');
    } on NotebookException catch (e) {
      if (mounted) _toast(e.message);
    }
  }

  Future<void> _toggleReminder(NotebookReminder reminder) async {
    try {
      final result = await _service.setReminderCompleted(
        reminder.task,
        done: !reminder.done,
      );
      if (result.status == ReminderMutationStatus.ambiguous && mounted) {
        _toast('More than one reminder matches. Match it by a unique name.');
        return;
      }
      await _load();
    } on NotebookException catch (e) {
      if (mounted) _toast(e.message);
    }
  }

  Future<void> _snoozeReminder(NotebookReminder reminder) async {
    try {
      final result = await _service.snoozeReminder(reminder.task, minutes: 15);
      if (result.status == ReminderMutationStatus.ambiguous) {
        if (mounted) {
          _toast('More than one reminder matches. Match it by a unique name.');
        }
        return;
      }
      await _load();
      if (mounted && result.dueLabel != null) {
        _toast('Snoozed until ${result.dueLabel}.');
      }
    } on NotebookException catch (e) {
      if (mounted) _toast(e.message);
    }
  }

  Future<void> _deleteReminder(NotebookReminder reminder) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete reminder?'),
        content: Text('Remove "${reminder.task}" from REMINDERS.md?'),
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
    if (confirmed != true || !mounted) return;
    try {
      final result = await _service.removeReminder(reminder.rawLine);
      if (result.status == ReminderMutationStatus.ambiguous) {
        if (mounted) {
          _toast('More than one reminder matches. Match it by a unique name.');
        }
        return;
      }
      await _load();
      if (mounted) _toast('Reminder removed.');
    } on NotebookException catch (e) {
      if (mounted) _toast(e.message);
    }
  }

  Future<void> _clearCompletedReminders() async {
    try {
      final removed = await _service.clearCompletedReminders();
      await _load();
      if (!mounted) return;
      _toast(
        removed == 0
            ? 'No completed reminders to clear.'
            : 'Cleared $removed completed reminder${removed == 1 ? '' : 's'}.',
      );
    } on NotebookException catch (e) {
      if (mounted) _toast(e.message);
    }
  }

  Future<void> _editSkill([NotebookSkill? skill]) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _SkillEditorDialog(service: _service, existing: skill),
    );
    if (saved != true || !mounted) return;
    await _load();
    if (mounted) _toast(skill == null ? 'Skill added.' : 'Skill updated.');
  }

  Future<void> _deleteSkill(NotebookSkill skill) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Delete "${skill.name}"?'),
        content: const Text(
          'This removes the skill and its SKILL.md instructions from this '
          'device. It cannot be undone.',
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
    if (confirmed != true || !mounted) return;
    try {
      await _service.deleteSkill(skill.slug);
      await _load();
      if (mounted) _toast('Deleted skill "${skill.name}".');
    } on NotebookException catch (e) {
      if (mounted) _toast(e.message);
    }
  }

  Future<void> _addStarterSkills() async {
    final existing = _skills.map((skill) => skill.slug).toSet();
    var added = 0;
    try {
      for (final template in starterNotebookSkills) {
        if (existing.contains(template.slug)) continue;
        await _service.saveSkill(
          slug: template.slug,
          name: template.name,
          description: template.description,
          body: template.body,
        );
        added++;
      }
    } on NotebookException catch (e) {
      if (mounted) _toast(e.message);
      return;
    }
    await _load();
    if (!mounted) return;
    _toast(
      added == 0
          ? 'Starter skills are already saved.'
          : 'Added $added starter skill${added == 1 ? '' : 's'}.',
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final height = MediaQuery.sizeOf(context).height * 0.82;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          left: 16,
          right: 16,
          top: 4,
          bottom: 12 + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: SizedBox(
          height: height,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Notebook & skills',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              SegmentedButton<int>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment<int>(
                    value: 0,
                    icon: Icon(Icons.edit_note_rounded),
                    label: Text('Notes'),
                  ),
                  ButtonSegment<int>(
                    value: 1,
                    icon: Icon(Icons.checklist_rounded),
                    label: Text('Reminders'),
                  ),
                  ButtonSegment<int>(
                    value: 2,
                    icon: Icon(Icons.auto_awesome_rounded),
                    label: Text('Skills'),
                  ),
                ],
                selected: {_tab},
                onSelectionChanged: (selection) {
                  setState(() => _tab = selection.first);
                },
              ),
              const SizedBox(height: 10),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(_error!, style: TextStyle(color: scheme.error)),
                ),
              Expanded(
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : switch (_tab) {
                        1 => _buildReminders(context),
                        2 => _buildSkills(context),
                        _ => _buildNotes(context),
                      },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildNotes(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListView(
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Plain Markdown daily notes saved on this device. The model '
                'can add and read them with the notebook tools.',
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton.icon(
              onPressed: () => _editNote(null),
              icon: const Icon(Icons.add_rounded),
              label: const Text('New note'),
            ),
          ],
        ),
        const SizedBox(height: 10),
        if (_notes.isEmpty)
          Card(
            child: ListTile(
              leading: Icon(Icons.edit_note_rounded, color: scheme.primary),
              title: const Text('No daily notes yet'),
              subtitle: const Text(
                'Tap New note to write one, or ask the model to save something '
                'with the jot_note tool.',
              ),
            ),
          )
        else
          for (final note in _notes)
            Card(
              child: ListTile(
                leading: Icon(
                  Icons.description_outlined,
                  color: scheme.primary,
                ),
                title: Text(note.date),
                subtitle: Text(
                  note.preview.isEmpty ? '(empty note)' : note.preview,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: IconButton(
                  tooltip: 'Delete note',
                  onPressed: () => _deleteNote(note),
                  icon: const Icon(Icons.delete_outline_rounded),
                ),
                onTap: () => _editNote(note.date),
              ),
            ),
      ],
    );
  }

  Widget _buildReminders(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final now = DateTime.now();
    final active = _reminders.where((r) => !r.done).toList(growable: false);
    final completed = _reminders.where((r) => r.done).toList(growable: false);
    return ListView(
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Text(
                'A plain Markdown checklist in REMINDERS.md. Due times trigger '
                'a local alert in the app; ask the model to add, finish, '
                'snooze, or remove reminders.',
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton.icon(
              onPressed: _addReminder,
              icon: const Icon(Icons.add_rounded),
              label: const Text('Add reminder'),
            ),
          ],
        ),
        const SizedBox(height: 10),
        if (active.isEmpty && completed.isEmpty)
          Card(
            child: ListTile(
              leading: Icon(Icons.checklist_rounded, color: scheme.primary),
              title: const Text('No reminders yet'),
              subtitle: const Text(
                'Tap Add reminder, or ask the model to remind you with the '
                'add_reminder tool. Include a time to get a due alert.',
              ),
            ),
          )
        else ...[
          if (active.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Text(
                'All caught up.',
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            )
          else
            for (final reminder in active)
              Card(
                child: ListTile(
                  leading: Checkbox(
                    value: false,
                    onChanged: (_) => _toggleReminder(reminder),
                  ),
                  title: Text(reminder.task),
                  subtitle: Text(
                    reminder.dueLabel == null
                        ? 'No due time'
                        : 'Due ${reminder.dueLabel}'
                              '${reminder.isDue(now) ? ' · overdue' : ''}',
                    style: reminder.isDue(now)
                        ? TextStyle(
                            color: scheme.error,
                            fontWeight: FontWeight.w600,
                          )
                        : null,
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: 'Snooze 15 minutes',
                        onPressed: () => _snoozeReminder(reminder),
                        icon: const Icon(Icons.snooze_rounded),
                      ),
                      IconButton(
                        tooltip: 'Delete reminder',
                        onPressed: () => _deleteReminder(reminder),
                        icon: const Icon(Icons.delete_outline_rounded),
                      ),
                    ],
                  ),
                  onTap: () => _toggleReminder(reminder),
                ),
              ),
          if (completed.isNotEmpty) ...[
            const SizedBox(height: 6),
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Completed (${completed.length})',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ),
                TextButton.icon(
                  onPressed: _clearCompletedReminders,
                  icon: const Icon(Icons.clear_all_rounded, size: 18),
                  label: const Text('Clear completed'),
                ),
              ],
            ),
            for (final reminder in completed)
              Card(
                child: ListTile(
                  leading: Checkbox(
                    value: true,
                    onChanged: (_) => _toggleReminder(reminder),
                  ),
                  title: Text(
                    reminder.task,
                    style: const TextStyle(
                      decoration: TextDecoration.lineThrough,
                    ),
                  ),
                  subtitle: reminder.dueLabel == null
                      ? null
                      : Text('Was due ${reminder.dueLabel}'),
                  trailing: IconButton(
                    tooltip: 'Delete reminder',
                    onPressed: () => _deleteReminder(reminder),
                    icon: const Icon(Icons.delete_outline_rounded),
                  ),
                  onTap: () => _toggleReminder(reminder),
                ),
              ),
          ],
        ],
      ],
    );
  }

  Future<void> _showCurator() async {
    final suggestions = await _service.curateSkills();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Skill curator'),
        content: SizedBox(
          width: double.maxFinite,
          child: suggestions.isEmpty
              ? const Text(
                  'No unused, stale, or overlapping skills found. The curator '
                  'only flags suggestions and never edits or deletes a skill.',
                )
              : ListView.separated(
                  shrinkWrap: true,
                  itemCount: suggestions.length,
                  separatorBuilder: (_, __) => const Divider(height: 16),
                  itemBuilder: (context, index) {
                    final item = suggestions[index];
                    final icon = item.kind == 'overlap'
                        ? Icons.merge_type_rounded
                        : item.kind == 'stale'
                        ? Icons.history_toggle_off_rounded
                        : Icons.inbox_outlined;
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(icon, size: 20),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                item.title,
                                style: Theme.of(context).textTheme.titleSmall,
                              ),
                              const SizedBox(height: 2),
                              Text(
                                item.detail,
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ],
                          ),
                        ),
                      ],
                    );
                  },
                ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Done'),
          ),
        ],
      ),
    );
  }

  Widget _buildSkills(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListView(
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Skills are Markdown instructions. Only their name and '
                'description appear in the prompt; the model calls '
                'load_skill when a task matches.',
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton.icon(
              onPressed: () => _editSkill(),
              icon: const Icon(Icons.add_rounded),
              label: const Text('Add skill'),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: _showCurator,
            icon: const Icon(Icons.auto_fix_high_rounded),
            label: const Text('Curator check'),
          ),
        ),
        if (_skills.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'No skills saved yet',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Add your own workflow, or start with the built-in '
                    'examples: daily review, meeting notes, morning brief, '
                    'research brief, trip planner, and more.',
                    style: Theme.of(context).textTheme.bodySmall
                        ?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    onPressed: _addStarterSkills,
                    icon: const Icon(Icons.auto_awesome_rounded),
                    label: const Text('Add starter examples'),
                  ),
                ],
              ),
            ),
          )
        else ...[
          for (final skill in _skills)
            Card(
              child: ListTile(
                leading: Icon(Icons.menu_book_outlined, color: scheme.primary),
                title: Text(skill.name),
                subtitle: Text(
                  '${skill.description}'
                  '${_skillUsage[skill.slug] != null && _skillUsage[skill.slug]!.uses > 0 ? '\n${_skillUsage[skill.slug]!.uses} uses${_skillUsage[skill.slug]!.lastUsed == null ? '' : ' · last used ${_skillUsage[skill.slug]!.lastUsed!.toLocal().month}/${_skillUsage[skill.slug]!.lastUsed!.toLocal().day}'}' : ''}',
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: 'Edit skill',
                      onPressed: () => _editSkill(skill),
                      icon: const Icon(Icons.edit_outlined),
                    ),
                    IconButton(
                      tooltip: 'Delete skill',
                      onPressed: () => _deleteSkill(skill),
                      icon: const Icon(Icons.delete_outline_rounded),
                    ),
                  ],
                ),
                onTap: () => _editSkill(skill),
              ),
            ),
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: TextButton.icon(
              onPressed: _addStarterSkills,
              icon: const Icon(Icons.auto_awesome_rounded),
              label: const Text('Add starter examples'),
            ),
          ),
        ],
      ],
    );
  }
}

class _NoteEditorDialog extends StatefulWidget {
  const _NoteEditorDialog({required this.date, required this.initialContent});

  final String date;
  final String initialContent;

  @override
  State<_NoteEditorDialog> createState() => _NoteEditorDialogState();
}

class _NoteEditorDialogState extends State<_NoteEditorDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialContent);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final canSave = _controller.text.trim().isNotEmpty;
    return AlertDialog(
      title: Text('Notes for ${widget.date}'),
      content: SizedBox(
        width: 520,
        child: TextField(
          controller: _controller,
          minLines: 8,
          maxLines: 16,
          autofocus: true,
          onChanged: (_) => setState(() {}),
          decoration: const InputDecoration(
            hintText: 'Markdown notes for this day…',
            border: OutlineInputBorder(),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: canSave
              ? () => Navigator.of(context).pop(_controller.text)
              : null,
          child: const Text('Save'),
        ),
      ],
    );
  }
}

class _SkillEditorDialog extends StatefulWidget {
  const _SkillEditorDialog({required this.service, this.existing});

  final NotebookService service;
  final NotebookSkill? existing;

  @override
  State<_SkillEditorDialog> createState() => _SkillEditorDialogState();
}

class _SkillEditorDialogState extends State<_SkillEditorDialog> {
  late final TextEditingController _name;
  late final TextEditingController _description;
  late final TextEditingController _body;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    _name = TextEditingController(text: existing?.name ?? '');
    _description = TextEditingController(text: existing?.description ?? '');
    _body = TextEditingController(text: existing?.body ?? '');
  }

  @override
  void dispose() {
    _name.dispose();
    _description.dispose();
    _body.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.service.saveSkill(
        slug: widget.existing?.slug,
        name: _name.text,
        description: _description.text,
        body: _body.text,
      );
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } on NotebookException catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = 'Could not save skill: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.existing == null ? 'Add skill' : 'Edit skill'),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _name,
                autofocus: widget.existing == null,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(
                  labelText: 'Name',
                  hintText: 'e.g. daily-review',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _description,
                maxLength: maxSkillDescriptionChars,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(
                  labelText: 'Description',
                  helperText: 'Shown in the model prompt as the skill trigger.',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 6),
              TextField(
                controller: _body,
                minLines: 6,
                maxLines: 12,
                maxLength: maxSkillBodyChars,
                decoration: const InputDecoration(
                  labelText: 'Instructions (Markdown)',
                  alignLabelWithHint: true,
                  border: OutlineInputBorder(),
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 4),
                Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: Text(_saving ? 'Saving…' : 'Save'),
        ),
      ],
    );
  }
}

String _reminderDueText(DateTime date) {
  final year = date.year.toString().padLeft(4, '0');
  final month = date.month.toString().padLeft(2, '0');
  final day = date.day.toString().padLeft(2, '0');
  final hour = date.hour.toString().padLeft(2, '0');
  final minute = date.minute.toString().padLeft(2, '0');
  return '$year-$month-$day $hour:$minute';
}

class _ReminderEditorDialog extends StatefulWidget {
  const _ReminderEditorDialog();

  @override
  State<_ReminderEditorDialog> createState() => _ReminderEditorDialogState();
}

class _ReminderEditorDialogState extends State<_ReminderEditorDialog> {
  final _task = TextEditingController();
  final _due = TextEditingController();

  @override
  void dispose() {
    _task.dispose();
    _due.dispose();
    super.dispose();
  }

  void _setDue(DateTime date) {
    _due.text = _reminderDueText(date);
    setState(() {});
  }

  void _submit() {
    final task = _task.text.trim();
    if (task.isEmpty) return;
    final due = _due.text.trim();
    Navigator.of(context).pop((task: task, due: due.isEmpty ? null : due));
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final tomorrowMorning = DateTime(now.year, now.month, now.day + 1, 9);
    final evening = DateTime(now.year, now.month, now.day, 18);
    final tonight = evening.isAfter(now)
        ? evening
        : DateTime(now.year, now.month, now.day + 1, 18);
    return AlertDialog(
      title: const Text('Add reminder'),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _task,
                autofocus: true,
                textInputAction: TextInputAction.next,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                  labelText: 'Reminder',
                  hintText: 'e.g. Call the supplier',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _due,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _submit(),
                decoration: const InputDecoration(
                  labelText: 'Due time (optional)',
                  hintText: 'YYYY-MM-DD HH:MM',
                  helperText:
                      'A structured due time triggers a local alert while the '
                      'app is open. Other labels stay as notes.',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  ActionChip(
                    label: const Text('In 1 hour'),
                    onPressed: () => _setDue(now.add(const Duration(hours: 1))),
                  ),
                  ActionChip(
                    label: const Text('Tomorrow 9:00'),
                    onPressed: () => _setDue(tomorrowMorning),
                  ),
                  ActionChip(
                    label: const Text('Evening 18:00'),
                    onPressed: () => _setDue(tonight),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _task.text.trim().isEmpty ? null : _submit,
          child: const Text('Add'),
        ),
      ],
    );
  }
}
