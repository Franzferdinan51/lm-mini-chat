import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/assistant_memory.dart';

/// Editor for the two persistent memory stores. Opened from Settings and
/// small enough to stay phone-friendly.
class MemorySheet extends ConsumerStatefulWidget {
  const MemorySheet({super.key});

  @override
  ConsumerState<MemorySheet> createState() => _MemorySheetState();
}

class _MemorySheetState extends ConsumerState<MemorySheet> {
  final _memory = TextEditingController();
  final _user = TextEditingController();
  bool _loaded = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    await ref.read(assistantMemoryProvider.notifier).ready;
    if (!mounted) return;
    final memory = ref.read(assistantMemoryProvider);
    _memory.text = memory.memory;
    _user.text = memory.userProfile;
    setState(() => _loaded = true);
  }

  @override
  void dispose() {
    _memory.dispose();
    _user.dispose();
    super.dispose();
  }

  void _toast(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _save() async {
    if (_saving) return;
    final memory = _memory.text.trim();
    final user = _user.text.trim();
    if (memory.length > memoryCharLimit) {
      _toast('Memory is ${memory.length} characters; the limit is '
          '$memoryCharLimit.');
      return;
    }
    if (user.length > userProfileCharLimit) {
      _toast('User profile is ${user.length} characters; the limit is '
          '$userProfileCharLimit.');
      return;
    }
    setState(() => _saving = true);
    try {
      final controller = ref.read(assistantMemoryProvider.notifier);
      await controller.setValue(MemoryTarget.memory, memory);
      await controller.setValue(MemoryTarget.user, user);
      if (!mounted) return;
      Navigator.of(context).pop();
    } on MemoryException catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        _toast(e.message);
      }
    }
  }

  Future<void> _clearAll() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Clear all memory?'),
        content: const Text(
          'This removes both your memory notes and your user profile. '
          'It cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Clear'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await ref.read(assistantMemoryProvider.notifier).clearAll();
    if (!mounted) return;
    _memory.clear();
    _user.clear();
    setState(() {});
    _toast('Memory cleared.');
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    if (!_loaded) {
      return const SafeArea(
        child: Padding(
          padding: EdgeInsets.all(32),
          child: Center(child: CircularProgressIndicator()),
        ),
      );
    }
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          left: 20,
          right: 20,
          top: 4,
          bottom: MediaQuery.of(context).viewInsets.bottom + 16,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Memory & user profile',
                      style: textTheme.titleLarge,
                    ),
                  ),
                  TextButton(
                    onPressed: _saving ? null : _clearAll,
                    child: const Text('Clear all'),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                'DuckBot carries these facts into future chats. Stored only on '
                'this device; incognito chats never read or write them. '
                'Do not store passwords or API keys.',
                style: textTheme.bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _memory,
                minLines: 4,
                maxLines: 8,
                decoration: InputDecoration(
                  labelText: 'Memory notes',
                  alignLabelWithHint: true,
                  hintText:
                      'Facts DuckBot should remember: projects, preferences, '
                      'environment details…',
                  helperText:
                      '${_memory.text.trim().length}/$memoryCharLimit characters',
                ),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _user,
                minLines: 3,
                maxLines: 6,
                decoration: InputDecoration(
                  labelText: 'User profile',
                  alignLabelWithHint: true,
                  hintText: 'Who you are: name, role, preferences, style…',
                  helperText:
                      '${_user.text.trim().length}/$userProfileCharLimit characters',
                ),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed:
                        _saving ? null : () => Navigator.of(context).pop(),
                    child: const Text('Cancel'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: _saving ? null : _save,
                    child: const Text('Save memory'),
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
