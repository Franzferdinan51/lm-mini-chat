import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/moa_service.dart';
import '../state/providers.dart';

/// Mixture of Agents preset picker (chat chip) and preset manager (Settings).
class MoaPresetsSheet extends ConsumerStatefulWidget {
  const MoaPresetsSheet({super.key, this.pickerMode = false});

  final bool pickerMode;

  static Future<void> show(BuildContext context, {bool pickerMode = false}) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.of(context).viewInsets.bottom,
        ),
        child: SizedBox(
          height: MediaQuery.of(context).size.height * 0.78,
          child: MoaPresetsSheet(pickerMode: pickerMode),
        ),
      ),
    );
  }

  @override
  ConsumerState<MoaPresetsSheet> createState() => _MoaPresetsSheetState();
}

class _MoaPresetsSheetState extends ConsumerState<MoaPresetsSheet> {
  late Future<List<MoaPreset>> _presetsFuture;
  late bool _pickerMode;

  @override
  void initState() {
    super.initState();
    _pickerMode = widget.pickerMode;
    _presetsFuture = _load();
  }

  Future<List<MoaPreset>> _load() =>
      ref.read(moaPresetStoreProvider).list();

  void _reload() {
    setState(() {
      _presetsFuture = _load();
    });
  }

  String _activeName(SettingsState settings, List<MoaPreset> presets) {
    final id = settings.moaActivePresetId;
    if (id == null) return 'Off';
    for (final p in presets) {
      if (p.id == id) return p.name;
    }
    return 'Off';
  }

  Future<void> _select(String? id) async {
    await ref.read(settingsProvider.notifier).setMoaActivePresetId(id);
    if (mounted) setState(() {});
  }

  Future<void> _editDialog({MoaPreset? existing}) async {
    final saved = await showDialog<MoaPreset>(
      context: context,
      builder: (context) => _MoaPresetEditDialog(
        existing: existing,
        availableModelIds: ref.read(serverModelsProvider).models.map((m) => m.id).toList(),
      ),
    );
    if (saved == null || !mounted) return;
    await ref.read(moaPresetStoreProvider).save(saved);
    _reload();
  }

  Future<void> _confirmDelete(MoaPreset preset) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Delete preset "${preset.name}"?'),
        content: const Text('Your chat models and settings are not affected.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton.tonal(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final store = ref.read(moaPresetStoreProvider);
    await store.delete(preset.id);
    if (ref.read(settingsProvider).moaActivePresetId == preset.id) {
      await ref.read(settingsProvider.notifier).setMoaActivePresetId(null);
    }
    _reload();
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    final scheme = Theme.of(context).colorScheme;
    final serverModels = ref.watch(serverModelsProvider).models;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 12, 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  _pickerMode ? 'Mixture of Agents' : 'Mixture of Agents presets',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              if (_pickerMode)
                TextButton.icon(
                  onPressed: () => setState(() => _pickerMode = false),
                  icon: const Icon(Icons.tune_rounded, size: 18),
                  label: const Text('Manage'),
                )
              else if (_pickerMode != widget.pickerMode)
                TextButton(
                  onPressed: () => setState(() => _pickerMode = true),
                  child: const Text('Done'),
                ),
              IconButton(
                tooltip: 'Close',
                onPressed: () => Navigator.of(context).pop(),
                icon: const Icon(Icons.close_rounded),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
          child: Text(
            _pickerMode
                ? 'When on, every normal message asks 1–4 reference models '
                    'in parallel first, then your active model synthesizes '
                    'their answers with full tool access.'
                : 'Reference models answer independently (no tools, isolated '
                    'from other advisors). Only your aggregator sees the chat.',
            style: Theme.of(context)
                .textTheme
                .bodySmall
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ),
        Expanded(
          child: FutureBuilder<List<MoaPreset>>(
            future: _presetsFuture,
            builder: (context, snapshot) {
              final presets = snapshot.data ?? const <MoaPreset>[];
              if (snapshot.connectionState != ConnectionState.done) {
                return const Center(child: CircularProgressIndicator());
              }
              return ListView(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                children: [
                  Card(
                    color: _pickerMode
                        ? (settings.moaActivePresetId == null
                            ? scheme.secondaryContainer
                            : null)
                        : null,
                    child: ListTile(
                      leading: Icon(
                        _pickerMode && settings.moaActivePresetId == null
                            ? Icons.radio_button_checked_rounded
                            : Icons.radio_button_unchecked_rounded,
                        color: scheme.primary,
                      ),
                      title: const Text('Off (single model)'),
                      subtitle: const Text('Use the active chat model directly.'),
                      onTap: () async {
                        await _select(null);
                        if (_pickerMode && context.mounted) {
                          Navigator.of(context).pop();
                        }
                      },
                    ),
                  ),
                  for (final preset in presets)
                    Card(
                      color: _pickerMode &&
                              settings.moaActivePresetId == preset.id
                          ? scheme.secondaryContainer
                          : null,
                      child: ListTile(
                        leading: Icon(
                          _pickerMode && settings.moaActivePresetId == preset.id
                              ? Icons.radio_button_checked_rounded
                              : Icons.radio_button_unchecked_rounded,
                          color: scheme.primary,
                        ),
                        title: Text(preset.name),
                        subtitle: Text(
                          '${preset.referenceModelIds.length} advisor(s): '
                          '${preset.referenceModelIds.join(', ')}\n'
                          'Synthesizer: '
                          '${preset.aggregatorModelId ?? 'active chat model'}',
                        ),
                        isThreeLine: true,
                        trailing: _pickerMode
                            ? IconButton(
                                tooltip: 'Edit preset',
                                onPressed: () => _editDialog(existing: preset),
                                icon: const Icon(Icons.edit_outlined),
                              )
                            : Wrap(
                                spacing: 0,
                                children: [
                                  IconButton(
                                    tooltip: 'Edit',
                                    onPressed: () => _editDialog(existing: preset),
                                    icon: const Icon(Icons.edit_outlined),
                                  ),
                                  IconButton(
                                    tooltip: 'Delete',
                                    onPressed: () => _confirmDelete(preset),
                                    icon: const Icon(Icons.delete_outline),
                                  ),
                                ],
                              ),
                        onTap: () async {
                          await _select(preset.id);
                          if (_pickerMode) {
                            if (context.mounted) Navigator.of(context).pop();
                          } else {
                            setState(() {});
                          }
                        },
                      ),
                    ),
                  if (!_pickerMode)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 12, 8, 0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          FilledButton.tonalIcon(
                            onPressed: () => _editDialog(),
                            icon: const Icon(Icons.add_rounded),
                            label: const Text('New preset'),
                          ),
                          if (serverModels.isEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 10),
                              child: Text(
                                'Tip: server model list is currently empty. You '
                                'can still type exact LM Studio model ids by hand.',
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ),
                        ],
                      ),
                    ),
                  if (!_pickerMode && presets.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
                      child: Text(
                        'Active for all turns: '
                        '${_activeName(settings, presets)}\n'
                        'Tip: run `/moa <prompt>` for a one-shot MoA answer '
                        'without changing your default mode.',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }
}

class _MoaPresetEditDialog extends StatefulWidget {
  const _MoaPresetEditDialog({this.existing, this.availableModelIds = const []});

  final MoaPreset? existing;
  final List<String> availableModelIds;

  @override
  State<_MoaPresetEditDialog> createState() => _MoaPresetEditDialogState();
}

class _MoaPresetEditDialogState extends State<_MoaPresetEditDialog> {
  late final TextEditingController _name;
  late final TextEditingController _manualId;
  late final Set<String> _refs;
  late String _aggregator; // '' = active model
  String? _error;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _name = TextEditingController(text: e?.name ?? '');
    _manualId = TextEditingController();
    _refs = {...(e?.referenceModelIds ?? const <String>[])};
    _aggregator = e?.aggregatorModelId ?? '';
  }

  @override
  void dispose() {
    _name.dispose();
    _manualId.dispose();
    super.dispose();
  }

  void _toggleRef(String id) {
    setState(() {
      if (_refs.contains(id)) {
        _refs.remove(id);
      } else {
        if (_refs.length >= 4) {
          _error = 'Up to 4 reference models per preset.';
          return;
        }
        _refs.add(id);
      }
      _error = null;
    });
  }

  void _save() {
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _error = 'Give the preset a name.');
      return;
    }
    if (_refs.isEmpty) {
      setState(() => _error = 'Pick at least 1 reference model (up to 4).');
      return;
    }
    Navigator.of(context).pop(
      MoaPreset(
        id: widget.existing?.id ??
            'moa-${DateTime.now().microsecondsSinceEpoch}',
        name: name,
        referenceModelIds: _refs.toList(growable: false),
        aggregatorModelId: _aggregator.isEmpty ? null : _aggregator,
        referenceTemperature: widget.existing?.referenceTemperature,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final serverModels = widget.availableModelIds;
    final allIds = <String>{...serverModels, ..._refs};
    final aggOptions = <String>{'', ...serverModels, if (_aggregator.isNotEmpty) _aggregator};

    return AlertDialog(
      title: Text(widget.existing == null ? 'New MoA preset' : 'Edit preset'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: _name,
                decoration: const InputDecoration(
                  labelText: 'Preset name',
                  hintText: 'e.g. Review panel',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              Text('Reference models (${_refs.length}/4)',
                  style: Theme.of(context).textTheme.labelLarge),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final id in allIds)
                    FilterChip(
                      label: Text(id),
                      selected: _refs.contains(id),
                      onSelected: (_) => _toggleRef(id),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _manualId,
                      decoration: const InputDecoration(
                        labelText: 'Add model id manually',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filledTonal(
                    tooltip: 'Add model',
                    onPressed: () {
                      final v = _manualId.text.trim();
                      if (v.isEmpty) return;
                      setState(() {
                        if (!_refs.contains(v) && _refs.length >= 4) {
                          _error = 'Up to 4 reference models per preset.';
                          return;
                        }
                        _refs.add(v);
                        _manualId.clear();
                        _error = null;
                      });
                    },
                    icon: const Icon(Icons.add_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: _aggregator,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Synthesizer (aggregator)',
                  border: OutlineInputBorder(),
                ),
                items: [
                  for (final id in aggOptions)
                    DropdownMenuItem(
                      value: id,
                      child: Text(id.isEmpty ? 'Active chat model' : id),
                    ),
                ],
                onChanged: (v) => setState(() => _aggregator = v ?? ''),
              ),
              if (_error != null) ...[
                const SizedBox(height: 10),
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
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _save,
          child: const Text('Save preset'),
        ),
      ],
    );
  }
}
