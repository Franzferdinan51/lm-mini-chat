import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/notebook_service.dart';
import '../state/providers.dart';

/// Phone-friendly editor for the local Markdown notebook and on-demand
/// skills, adapted from My Marimo's local-first data model.
class NotebookSheet extends ConsumerStatefulWidget {
  const NotebookSheet({super.key});

  @override
  ConsumerState<NotebookSheet> createState() => _NotebookSheetState();
}

class _NotebookSheetState extends ConsumerState<NotebookSheet> {
  bool _loading = true;
  bool _showSkills = false;
  String? _error;
  List<NoteSummary> _notes = const [];
  List<NotebookSkill> _skills = const [];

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
      if (!mounted) return;
      setState(() {
        _notes = notes;
        _skills = skills;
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
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment<bool>(
                    value: false,
                    icon: Icon(Icons.edit_note_rounded),
                    label: Text('Notes'),
                  ),
                  ButtonSegment<bool>(
                    value: true,
                    icon: Icon(Icons.auto_awesome_rounded),
                    label: Text('Skills'),
                  ),
                ],
                selected: {_showSkills},
                onSelectionChanged: (selection) {
                  setState(() => _showSkills = selection.first);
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
                    : (_showSkills
                          ? _buildSkills(context)
                          : _buildNotes(context)),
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
                    'Add your own workflow, or start with the daily-review '
                    'and meeting-notes examples from My Marimo.',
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
                  skill.description,
                  maxLines: 2,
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
