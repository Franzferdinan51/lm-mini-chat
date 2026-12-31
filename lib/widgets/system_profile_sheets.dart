import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/chat/chat_controller.dart';
import '../services/system_profiles.dart';

/// The system-prompt editor sheet. Shows the active profile, lets the user
/// switch profiles or manage them, and still allows a per-chat edit.
class SystemPromptSheet extends ConsumerWidget {
  const SystemPromptSheet({super.key, required this.promptController});

  final TextEditingController promptController;

  void _applyProfile(WidgetRef ref, SystemProfile profile) {
    ref.read(chatControllerProvider.notifier).setSystemPrompt(profile.prompt);
  }

  Future<void> _selectProfile(
    BuildContext context,
    WidgetRef ref,
    SystemProfile profile,
  ) async {
    await ref.read(systemProfilesProvider.notifier).setActive(profile.id);
    if (!context.mounted) return;
    _applyProfile(ref, profile);
  }

  Future<void> _manageProfiles(BuildContext context, WidgetRef ref) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => ProfileManagerSheet(
        onProfileApplied: (profile) => _applyProfile(ref, profile),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profiles = ref.watch(systemProfilesProvider);
    final active = profiles.active;
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 12,
        bottom: MediaQuery.of(context).viewInsets.bottom + 20,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'System prompt',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 6),
            Text(
              'Pick a saved profile or edit this conversation only. '
              'New chats use the active profile (${active.name}).',
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
            if (active.autoApproveTools) ...[
              const SizedBox(height: 6),
              Row(
                children: [
                  Icon(
                    Icons.smart_toy_outlined,
                    size: 16,
                    color: scheme.primary,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Bot profile: connector tools run without asking for '
                      'approval.',
                      style: Theme.of(context).textTheme.bodySmall
                          ?.copyWith(color: scheme.primary),
                    ),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final profile in profiles.profiles)
                  ChoiceChip(
                    avatar: profile.autoApproveTools
                        ? const Icon(Icons.smart_toy_outlined, size: 16)
                        : null,
                    label: Text(profile.name),
                    selected: profile.id == active.id,
                    onSelected: (_) => _selectProfile(context, ref, profile),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                icon: const Icon(Icons.manage_accounts_outlined),
                label: const Text('Manage profiles'),
                onPressed: () => _manageProfiles(context, ref),
              ),
            ),
            const SizedBox(height: 4),
            TextField(
              controller: promptController,
              minLines: 3,
              maxLines: 6,
              decoration: const InputDecoration(
                hintText: 'Describe how the assistant should behave.',
              ),
              onChanged: ref
                  .read(chatControllerProvider.notifier)
                  .setSystemPrompt,
            ),
            const SizedBox(height: 12),
            Wrap(
              alignment: WrapAlignment.end,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 8,
              children: [
                TextButton.icon(
                  icon: const Icon(Icons.restart_alt),
                  label: const Text('Reset to profile'),
                  onPressed: () {
                    promptController.text = active.prompt;
                    promptController.selection = TextSelection.collapsed(
                      offset: active.prompt.length,
                    );
                    _applyProfile(ref, active);
                  },
                ),
                FilledButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Done'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Saved prompt profiles: select, create, edit, and delete custom profiles.
/// The built-in DuckBot profile is always available and cannot be deleted.
class ProfileManagerSheet extends ConsumerWidget {
  const ProfileManagerSheet({super.key, this.onProfileApplied});

  final ValueChanged<SystemProfile>? onProfileApplied;

  Future<void> _apply(
    WidgetRef ref,
    SystemProfile profile, {
    bool select = true,
  }) async {
    if (select) {
      await ref.read(systemProfilesProvider.notifier).setActive(profile.id);
    }
    onProfileApplied?.call(profile);
  }

  Future<void> _addProfile(BuildContext context, WidgetRef ref) async {
    final result =
        await showDialog<({String name, String prompt, bool autoApproveTools})>(
          context: context,
          builder: (_) => const _ProfileEditorDialog(),
        );
    if (result == null || !context.mounted) return;
    final profile = await ref
        .read(systemProfilesProvider.notifier)
        .addProfile(
          name: result.name,
          prompt: result.prompt,
          autoApproveTools: result.autoApproveTools,
        );
    if (!context.mounted) return;
    await _apply(ref, profile);
  }

  Future<void> _editProfile(
    BuildContext context,
    WidgetRef ref,
    SystemProfile profile,
  ) async {
    final result =
        await showDialog<({String name, String prompt, bool autoApproveTools})>(
          context: context,
          builder: (_) => _ProfileEditorDialog(profile: profile),
        );
    if (result == null || !context.mounted) return;
    await ref
        .read(systemProfilesProvider.notifier)
        .updateProfile(
          profile.id,
          name: result.name,
          prompt: result.prompt,
          autoApproveTools: result.autoApproveTools,
        );
    if (!context.mounted) return;
    final updated = ref
        .read(systemProfilesProvider)
        .profiles
        .where((p) => p.id == profile.id)
        .firstOrNull;
    if (updated == null) return;
    // Editing a profile that is not active must not change this chat.
    if (ref.read(systemProfilesProvider).activeId == updated.id) {
      onProfileApplied?.call(updated);
    }
  }

  Future<void> _deleteProfile(
    BuildContext context,
    WidgetRef ref,
    SystemProfile profile,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete profile?'),
        content: Text('Delete "${profile.name}"? This cannot be undone.'),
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
    if (confirmed != true || !context.mounted) return;
    final wasActive = ref.read(systemProfilesProvider).activeId == profile.id;
    await ref.read(systemProfilesProvider.notifier).deleteProfile(profile.id);
    if (!context.mounted || !wasActive) return;
    await _apply(ref, ref.read(systemProfilesProvider).active, select: false);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profiles = ref.watch(systemProfilesProvider);
    final activeId = profiles.activeId;
    final scheme = Theme.of(context).colorScheme;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          left: 20,
          right: 20,
          top: 4,
          bottom: MediaQuery.of(context).viewInsets.bottom + 20,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Prompt profiles',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                FilledButton.icon(
                  onPressed: () => _addProfile(context, ref),
                  icon: const Icon(Icons.add),
                  label: const Text('New'),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              'Each profile is a saved system prompt. Tap one to make it the '
              'active profile for new chats and this chat.',
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 10),
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.of(context).size.height * 0.45,
              ),
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: profiles.profiles.length,
                separatorBuilder: (_, __) => const SizedBox(height: 6),
                itemBuilder: (context, index) {
                  final profile = profiles.profiles[index];
                  final isActive = profile.id == activeId;
                  return ListTile(
                    key: ValueKey('profile-${profile.id}'),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                      side: BorderSide(
                        color: isActive
                            ? scheme.primary
                            : scheme.outlineVariant.withValues(alpha: 0.5),
                      ),
                    ),
                    onTap: () => _apply(ref, profile),
                    leading: Icon(
                      isActive
                          ? Icons.radio_button_checked
                          : Icons.radio_button_unchecked,
                      color: isActive
                          ? scheme.primary
                          : scheme.onSurfaceVariant,
                    ),
                    title: Row(
                      children: [
                        Flexible(
                          child: Text(
                            profile.name,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                        ),
                        if (profile.autoApproveTools) ...[
                          const SizedBox(width: 6),
                          Icon(
                            Icons.smart_toy_outlined,
                            size: 16,
                            color: scheme.primary,
                          ),
                        ],
                        if (profile.builtIn) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: scheme.secondaryContainer,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              'Built-in',
                              style: Theme.of(context).textTheme.labelSmall
                                  ?.copyWith(
                                    color: scheme.onSecondaryContainer,
                                  ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    subtitle: Text(
                      profile.prompt.replaceAll(RegExp(r'\s+'), ' ').trim(),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: profile.builtIn
                        ? null
                        : Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                tooltip: 'Edit profile',
                                icon: const Icon(Icons.edit_outlined),
                                onPressed: () =>
                                    _editProfile(context, ref, profile),
                              ),
                              IconButton(
                                tooltip: 'Delete profile',
                                icon: const Icon(Icons.delete_outline),
                                onPressed: () =>
                                    _deleteProfile(context, ref, profile),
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

class _ProfileEditorDialog extends StatefulWidget {
  const _ProfileEditorDialog({this.profile});

  final SystemProfile? profile;

  @override
  State<_ProfileEditorDialog> createState() => _ProfileEditorDialogState();
}

class _ProfileEditorDialogState extends State<_ProfileEditorDialog> {
  late final TextEditingController _name;
  late final TextEditingController _prompt;
  bool _autoApproveTools = false;

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: widget.profile?.name ?? '');
    _prompt = TextEditingController(text: widget.profile?.prompt ?? '');
    _autoApproveTools = widget.profile?.autoApproveTools ?? false;
  }

  @override
  void dispose() {
    _name.dispose();
    _prompt.dispose();
    super.dispose();
  }

  void _save() {
    final name = _name.text.trim();
    final prompt = _prompt.text.trim();
    if (name.isEmpty || prompt.isEmpty) return;
    Navigator.of(context)
        .pop((name: name, prompt: prompt, autoApproveTools: _autoApproveTools));
  }

  @override
  Widget build(BuildContext context) {
    final editing = widget.profile != null;
    return AlertDialog(
      title: Text(editing ? 'Edit profile' : 'New profile'),
      content: SizedBox(
        width: double.maxFinite,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: _name,
                autofocus: !editing,
                textInputAction: TextInputAction.next,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                  labelText: 'Profile name',
                  hintText: 'e.g. Code reviewer',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _prompt,
                minLines: 4,
                maxLines: 8,
                decoration: const InputDecoration(
                  labelText: 'System prompt',
                  hintText: 'Describe how the assistant should behave.',
                  alignLabelWithHint: true,
                ),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 12),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: _autoApproveTools,
                onChanged: (value) => setState(() => _autoApproveTools = value),
                secondary: const Icon(Icons.smart_toy_outlined),
                title: const Text('Bot profile'),
                subtitle: const Text(
                  'Run connector tools without asking for approval, so an '
                  'unattended bot does not stall.',
                ),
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
          onPressed: _name.text.trim().isEmpty || _prompt.text.trim().isEmpty
              ? null
              : _save,
          child: const Text('Save'),
        ),
      ],
    );
  }
}
