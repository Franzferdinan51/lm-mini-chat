import 'package:material_ui/material_ui.dart';

import '../services/reflection_service.dart';

typedef ReflectionSelection = ({
  List<String> memoryFacts,
  List<String> profileCues,
});

/// Preview a reflection before saving. The user picks which proposed memory
/// facts and profile cues to apply; the daily note summary is always saved.
class ReflectionDialog extends StatefulWidget {
  const ReflectionDialog({super.key, required this.proposal});

  final ReflectionProposal proposal;

  @override
  State<ReflectionDialog> createState() => _ReflectionDialogState();
}

class _ReflectionDialogState extends State<ReflectionDialog> {
  late final Set<int> _facts = {
    for (var i = 0; i < widget.proposal.memoryFacts.length; i++) i,
  };
  late final Set<int> _cues = {
    for (var i = 0; i < widget.proposal.profileCues.length; i++) i,
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final proposal = widget.proposal;
    return AlertDialog(
      title: const Text('Reflect & save'),
      content: SizedBox(
        width: 520,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 460),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (proposal.usedFallback) ...[
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      'Quick local summary — the model was unavailable, slow, '
                      'or replied without usable JSON. Only the note summary '
                      'will be saved.',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                ],
                Text("Today's note", style: theme.textTheme.titleSmall),
                const SizedBox(height: 6),
                for (final line in proposal.summary)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('•  '),
                        Expanded(child: Text(line)),
                      ],
                    ),
                  ),
                if (proposal.memoryFacts.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text('Add to memory?', style: theme.textTheme.titleSmall),
                  for (var i = 0; i < proposal.memoryFacts.length; i++)
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      controlAffinity: ListTileControlAffinity.leading,
                      value: _facts.contains(i),
                      onChanged: (selected) {
                        setState(() {
                          if (selected == true) {
                            _facts.add(i);
                          } else {
                            _facts.remove(i);
                          }
                        });
                      },
                      title: Text(proposal.memoryFacts[i]),
                    ),
                ],
                if (proposal.profileCues.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    'Add to user profile?',
                    style: theme.textTheme.titleSmall,
                  ),
                  for (var i = 0; i < proposal.profileCues.length; i++)
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      controlAffinity: ListTileControlAffinity.leading,
                      value: _cues.contains(i),
                      onChanged: (selected) {
                        setState(() {
                          if (selected == true) {
                            _cues.add(i);
                          } else {
                            _cues.remove(i);
                          }
                        });
                      },
                      title: Text(proposal.profileCues[i]),
                    ),
                ],
                if (proposal.memoryFacts.isEmpty &&
                    proposal.profileCues.isEmpty) ...[
                  const SizedBox(height: 10),
                  Text(
                    'No new memory facts proposed. You can still save the '
                    "reflection to today's note.",
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop<ReflectionSelection>((
            memoryFacts: [
              for (var i = 0; i < proposal.memoryFacts.length; i++)
                if (_facts.contains(i)) proposal.memoryFacts[i],
            ],
            profileCues: [
              for (var i = 0; i < proposal.profileCues.length; i++)
                if (_cues.contains(i)) proposal.profileCues[i],
            ],
          )),
          child: const Text('Save reflection'),
        ),
      ],
    );
  }
}
