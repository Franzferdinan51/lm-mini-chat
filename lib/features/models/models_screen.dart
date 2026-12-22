import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../services/model_service.dart';
import '../../state/providers.dart';

/// Server model browser: lists what the configured LM Studio / LocalAI
/// server advertises (`GET /v1/models`), lets the user pick the active
/// model for chat, and can ask the server to load a model into memory
/// (optional endpoint). Models are never downloaded to the phone.
class ModelsScreen extends ConsumerStatefulWidget {
  const ModelsScreen({super.key});

  @override
  ConsumerState<ModelsScreen> createState() => _ModelsScreenState();
}

class _ModelsScreenState extends ConsumerState<ModelsScreen> {
  final _filter = TextEditingController();
  String _query = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ref.read(serverModelsProvider.notifier).refresh();
    });
  }

  @override
  void dispose() {
    _filter.dispose();
    super.dispose();
  }

  Future<void> _requestLoad(ServerModel model) async {
    // F5: the load button opens the load-options sheet; the actual load
    // fires from the sheet's Load button with the chosen options.
    final result = await showModalBottomSheet<LoadResult>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => _LoadOptionsSheet(
        model: model,
        onLoad: (options) =>
            ref.read(serverModelsProvider.notifier).requestLoadWithOptions(
                  model,
                  options,
                ),
      ),
    );
    if (!mounted || result == null) return;
    final applied = result.appliedConfig;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            result.accepted
                ? (applied != null && !applied.isEmpty
                    ? 'Server is loading ${model.id} — applied: '
                        '${applied.describe()}.'
                    : 'Server is loading ${model.id}.')
                : 'This server does not support remote load requests — '
                    'it will load the model on your first message instead.',
          ),
        ),
      );
  }

  /// F11: deliberate, user-initiated remote download. The user names the
  /// model (LM Studio key or Hugging Face repo/link) and may pick a
  /// quantization; nothing here ever fires automatically.
  Future<void> _startDownloadFlow() async {
    final modelController = TextEditingController();
    final quantController = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Download a model'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'The server downloads this model from its catalog / '
              'Hugging Face. Nothing downloads until you tap Download.',
            ),
            const SizedBox(height: 12),
            TextField(
              controller: modelController,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: 'Model key or Hugging Face link',
                hintText: 'e.g. lmstudio-community/Meta-Llama-3.1-8B-Instruct-GGUF',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: quantController,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: 'Quantization (optional)',
                hintText: 'e.g. Q4_K_M',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Download'),
          ),
        ],
      ),
    );
    final model = modelController.text.trim();
    final quant = quantController.text.trim();
    if (confirmed != true || model.isEmpty || !mounted) return;
    final settings = ref.read(settingsProvider);
    final dlKey = settings.apiKey;
    final jobId = await ref.read(modelServiceProvider).startDownload(
          baseUrl: settings.baseUrl,
          apiKey: dlKey,
          model: model,
          quantization: quant.isEmpty ? null : quant,
        );
    if (!mounted) return;
    if (jobId == null) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(
            content: Text(
              'This server does not support remote downloads, or refused '
              'the request.',
            ),
          ),
        );
      return;
    }
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _DownloadProgressDialog(jobId: jobId, modelId: model),
    );
    if (!mounted) return;
    await ref.read(serverModelsProvider.notifier).refresh();
  }

  Future<void> _unload(ServerModel model) async {
    final ok = await ref.read(serverModelsProvider.notifier).unload(model);
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            ok
                ? 'Unloaded ${model.id} from memory.'
                : 'Could not unload ${model.id}.',
          ),
        ),
      );
  }

  Future<void> _select(ServerModel model) async {
    await ref.read(serverModelsProvider.notifier).select(model);
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text('Using ${model.id}')));
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(serverModelsProvider);
    final settings = ref.watch(settingsProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Models'),
        actions: [
          IconButton(
            icon: const Icon(Icons.cloud_download_rounded),
            tooltip: 'Download a model',
            onPressed: _startDownloadFlow,
          ),
          IconButton(
            icon: state.isLoading
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.refresh_rounded),
            tooltip: 'Refresh list',
            onPressed: state.isLoading
                ? null
                : () => ref.read(serverModelsProvider.notifier).refresh(),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () => ref.read(serverModelsProvider.notifier).refresh(),
        child: _buildBody(
            context, state, settings.baseUrl, settings.favoriteModels),
      ),
    );
  }

  Widget _buildBody(
    BuildContext context,
    ServerModelsState state,
    String baseUrl,
    Set<String> favorites,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    if (state.isLoading && state.models.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          const SizedBox(height: 160),
          const Center(child: CircularProgressIndicator()),
          const SizedBox(height: 16),
          Center(
            child: Text(
              'Connecting to $baseUrl…',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      );
    }
    if (state.error != null && state.models.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(24),
        children: [
          const SizedBox(height: 48),
          Container(
            width: 72,
            height: 72,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: scheme.errorContainer,
              shape: BoxShape.circle,
            ),
            child: Icon(Icons.cloud_off_rounded,
                size: 34, color: scheme.onErrorContainer),
          ),
          const SizedBox(height: 16),
          Text(
            'Could not list models',
            textAlign: TextAlign.center,
            style: theme.textTheme.titleLarge,
          ),
          const SizedBox(height: 6),
          Text(
            baseUrl,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 10),
          Text(
            state.error!,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 16),
          Center(
            child: FilledButton.icon(
              onPressed: () =>
                  ref.read(serverModelsProvider.notifier).refresh(),
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Retry'),
            ),
          ),
          const SizedBox(height: 12),
          Text(
            'Check the endpoint in Settings and that LM Studio '
            '(with its server enabled) is running.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
      );
    }
    if (state.models.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(24),
        children: [
          const SizedBox(height: 48),
          Icon(Icons.inbox_outlined, size: 56, color: scheme.onSurfaceVariant),
          const SizedBox(height: 12),
          Text(
            'No models reported',
            textAlign: TextAlign.center,
            style: theme.textTheme.titleLarge,
          ),
          const SizedBox(height: 6),
          Text(
            'Load a model in LM Studio on your computer, then pull to refresh.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
      );
    }

    final query = _query.trim().toLowerCase();
    final visible = (query.isEmpty
        ? [...state.models]
        : state.models
            .where((m) => m.id.toLowerCase().contains(query))
            .toList())
      ..sort((a, b) {
        final fa = favorites.contains(a.id) ? 0 : 1;
        final fb = favorites.contains(b.id) ? 0 : 1;
        if (fa != fb) return fa.compareTo(fb);
        return a.id.compareTo(b.id);
      });

    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        _ConnectionCard(
          baseUrl: baseUrl,
          isConnected: state.error == null,
          modelCount: state.models.length,
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _filter,
          onChanged: (v) => setState(() => _query = v),
          decoration: InputDecoration(
            hintText: 'Filter models…',
            prefixIcon: const Icon(Icons.search_rounded),
            suffixIcon: _query.isEmpty
                ? null
                : IconButton(
                    icon: const Icon(Icons.close_rounded),
                    tooltip: 'Clear filter',
                    onPressed: () {
                      _filter.clear();
                      setState(() => _query = '');
                    },
                  ),
          ),
        ),
        const SizedBox(height: 8),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Text(
            'Tap a model to use it for chat. Decision and drafter models are '
            'hidden. The download icon loads a model into memory; models in '
            'memory show an eject button to unload them.',
            style: theme.textTheme.bodySmall
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ),
        const SizedBox(height: 8),
        if (visible.isEmpty)
          Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              'No model matches "$_query".',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
          )
        else ...[
          // F6: embedding models are visually separated — they cannot
          // hold a chat conversation.
          for (final model in visible.where((m) => !m.isEmbedding))
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: _modelCard(context, state, favorites, model),
            ),
          if (visible.any((m) => m.isEmbedding)) ...[
            const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Text(
                'Embedding models',
                style: theme.textTheme.titleSmall
                    ?.copyWith(fontWeight: FontWeight.w700),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 2, 4, 8),
              child: Text(
                'These produce embeddings for search and cannot chat.',
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
            for (final model in visible.where((m) => m.isEmbedding))
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: _modelCard(context, state, favorites, model),
              ),
          ],
        ],
      ],
    );
  }

  Widget _modelCard(
    BuildContext context,
    ServerModelsState state,
    Set<String> favorites,
    ServerModel model,
  ) {
    return _ModelCard(
      model: model,
      isActive: model.id == state.activeModelId,
      isLoading: state.isLoadingModel(model.id),
      isLoaded: state.isModelLoaded(model.id),
      isUnloading: state.isUnloadingModel(model.id),
      isFavorite: favorites.contains(model.id),
      onToggleFavorite: () =>
          ref.read(settingsProvider.notifier).toggleFavoriteModel(model.id),
      onTap: () => _select(model),
      onLoad: () => _requestLoad(model),
      onUnload: () => _unload(model),
    );
  }
}

class _ConnectionCard extends StatelessWidget {
  const _ConnectionCard({
    required this.baseUrl,
    required this.isConnected,
    required this.modelCount,
  });

  final String baseUrl;
  final bool isConnected;
  final int modelCount;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            scheme.primaryContainer.withValues(alpha: 0.55),
            Color.lerp(scheme.primaryContainer, scheme.secondaryContainer, 0.7)
                    ?.withValues(alpha: 0.55) ??
                scheme.secondaryContainer.withValues(alpha: 0.55),
          ],
        ),
        border: Border.all(color: scheme.primary.withValues(alpha: 0.25)),
      ),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [scheme.primary, scheme.secondary],
              ),
              boxShadow: [
                BoxShadow(
                  color: scheme.primary.withValues(alpha: 0.28),
                  blurRadius: 10,
                  offset: const Offset(0, 3),
                ),
              ],
            ),
            child: const Icon(Icons.dns_rounded, size: 20, color: Colors.white),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Server',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  baseUrl,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color:
                  isConnected ? scheme.primaryContainer : scheme.errorContainer,
              borderRadius: BorderRadius.circular(20),
            ),
            child: Text(
              isConnected ? '$modelCount models' : 'Offline',
              style: theme.textTheme.labelSmall?.copyWith(
                color: isConnected
                    ? scheme.onPrimaryContainer
                    : scheme.onErrorContainer,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ModelCard extends StatelessWidget {
  const _ModelCard({
    required this.model,
    required this.isActive,
    required this.isLoading,
    required this.isLoaded,
    required this.isUnloading,
    required this.isFavorite,
    required this.onToggleFavorite,
    required this.onTap,
    required this.onLoad,
    required this.onUnload,
  });

  final ServerModel model;
  final bool isActive;
  final bool isLoading;
  final bool isLoaded;
  final bool isUnloading;
  final bool isFavorite;
  final VoidCallback onToggleFavorite;
  final VoidCallback onTap;
  final VoidCallback onLoad;
  final VoidCallback onUnload;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isEmbedding = model.isEmbedding;

    return Card(
      color: isActive ? scheme.primaryContainer.withValues(alpha: 0.45) : null,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(
          color: isActive
              ? scheme.primary
              : scheme.outlineVariant.withValues(alpha: 0.5),
          width: isActive ? 1.4 : 1,
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
          child: Row(
            children: [
              Container(
                width: 42,
                height: 42,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: isActive ? null : scheme.surfaceContainerHighest,
                  gradient: isActive
                      ? LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [scheme.primary, scheme.secondary],
                        )
                      : null,
                  borderRadius: BorderRadius.circular(13),
                  boxShadow: isActive
                      ? [
                          BoxShadow(
                            color: scheme.primary.withValues(alpha: 0.3),
                            blurRadius: 10,
                            offset: const Offset(0, 4),
                          ),
                        ]
                      : null,
                ),
                child: Icon(
                  isActive ? Icons.check_rounded : Icons.smart_toy_outlined,
                  size: 20,
                  color: isActive ? Colors.white : scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      model.id,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        if (isActive)
                          _Tag(
                            label: 'Active',
                            background: scheme.primary,
                            foreground: scheme.onPrimary,
                          ),
                        if (isEmbedding)
                          _Tag(
                            label: 'embedding',
                            background: scheme.tertiaryContainer,
                            foreground: scheme.onTertiaryContainer,
                          ),
                        if (isLoaded)
                          _Tag(
                            label: 'in memory',
                            background: scheme.secondaryContainer,
                            foreground: scheme.onSecondaryContainer,
                          ),
                        // F6 capability + spec badges, shown only when the
                        // server reported the underlying field.
                        if (model.vision == true)
                          _Tag(
                            label: 'vision',
                            background: scheme.tertiaryContainer,
                            foreground: scheme.onTertiaryContainer,
                          ),
                        if (model.trainedForToolUse == true)
                          _Tag(
                            label: 'tools',
                            background: scheme.tertiaryContainer,
                            foreground: scheme.onTertiaryContainer,
                          ),
                        if (model.reasoning == true)
                          _Tag(
                            label: 'reasoning',
                            background: scheme.tertiaryContainer,
                            foreground: scheme.onTertiaryContainer,
                          ),
                        if (model.paramsLabel != null)
                          _Tag(
                            label: model.paramsLabel!,
                            background: scheme.surfaceContainerHighest,
                            foreground: scheme.onSurfaceVariant,
                          ),
                        if (model.quantName != null)
                          _Tag(
                            label: model.quantName!,
                            background: scheme.surfaceContainerHighest,
                            foreground: scheme.onSurfaceVariant,
                          ),
                        if (model.format != null)
                          _Tag(
                            label: model.format!,
                            background: scheme.surfaceContainerHighest,
                            foreground: scheme.onSurfaceVariant,
                          ),
                        if (model.sizeBytes != null)
                          _Tag(
                            label: formatBytes(model.sizeBytes!),
                            background: scheme.surfaceContainerHighest,
                            foreground: scheme.onSurfaceVariant,
                          ),
                        if (model.loadedContextLength != null && isLoaded)
                          _Tag(
                            label: 'ctx ${model.loadedContextLength}',
                            background: scheme.secondaryContainer,
                            foreground: scheme.onSecondaryContainer,
                          )
                        else if (model.maxContextLength != null)
                          _Tag(
                            label: 'ctx up to ${model.maxContextLength}',
                            background: scheme.surfaceContainerHighest,
                            foreground: scheme.onSurfaceVariant,
                          ),
                        if (model.ownedBy != null && model.ownedBy!.isNotEmpty)
                          _Tag(
                            label: model.ownedBy!,
                            background: scheme.surfaceContainerHighest,
                            foreground: scheme.onSurfaceVariant,
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 4),
              IconButton(
                icon: Icon(
                  isFavorite ? Icons.star_rounded : Icons.star_border_rounded,
                ),
                tooltip:
                    isFavorite ? 'Remove from favorites' : 'Add to favorites',
                color: isFavorite ? scheme.primary : scheme.onSurfaceVariant,
                onPressed: onToggleFavorite,
              ),
              if (isLoading || isUnloading)
                const Padding(
                  padding: EdgeInsets.all(12),
                  child: SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              else if (isLoaded)
                IconButton(
                  icon: const Icon(Icons.eject_rounded),
                  tooltip: 'Unload from memory',
                  color: scheme.primary,
                  onPressed: onUnload,
                )
              else
                IconButton(
                  icon: const Icon(Icons.download_for_offline_outlined),
                  tooltip: 'Ask server to load this model',
                  color: scheme.onSurfaceVariant,
                  onPressed: onLoad,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Human-readable byte size for the model cards and load sheet (F5/F6).
String formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  const units = ['KB', 'MB', 'GB', 'TB'];
  var value = bytes / 1024;
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  return '${value.toStringAsFixed(value >= 100 ? 0 : 1)} ${units[unit]}';
}

/// F5: options offered before a server-side load. Only options the user
/// actually sets are sent; everything else keeps the server default.
/// There is deliberately no TTL control — the REST load endpoint has
/// no ttl field.
class _LoadOptionsSheet extends StatefulWidget {
  const _LoadOptionsSheet({required this.model, required this.onLoad});

  final ServerModel model;
  final Future<LoadResult> Function(LoadOptions options) onLoad;

  @override
  State<_LoadOptionsSheet> createState() => _LoadOptionsSheetState();
}

class _LoadOptionsSheetState extends State<_LoadOptionsSheet> {
  bool _setContext = false;
  double _context = 0;
  bool? _flashAttention;
  bool? _kvOffload;
  int? _evalBatch;
  int? _numExperts;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    final max = widget.model.maxContextLength;
    if (max != null) _context = max.toDouble();
  }

  LoadOptions _options() => LoadOptions(
        contextLength: _setContext ? _context.round() : null,
        flashAttention: _flashAttention,
        evalBatchSize: _evalBatch,
        numExperts: _numExperts,
        offloadKvCacheToGpu: _kvOffload,
      );

  Future<void> _load() async {
    setState(() => _loading = true);
    final result = await widget.onLoad(_options());
    if (!mounted) return;
    Navigator.of(context).pop(result);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final model = widget.model;
    final maxCtx = model.maxContextLength;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        20,
        4,
        20,
        20 + MediaQuery.of(context).viewInsets.bottom,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Load ${model.id}', style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(
              [
                if (model.sizeBytes != null)
                  'On disk: ${formatBytes(model.sizeBytes!)}',
                if (maxCtx != null) 'Max context: $maxCtx tokens',
                if (model.paramsLabel != null) model.paramsLabel!,
                if (model.quantName != null) model.quantName!,
              ].join(' · '),
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 12),
            if (maxCtx != null) ...[
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: const Text('Set context length'),
                subtitle: Text(_setContext
                    ? '${_context.round()} tokens'
                    : 'Server default'),
                value: _setContext,
                onChanged: _loading
                    ? null
                    : (v) => setState(() => _setContext = v),
              ),
              if (_setContext)
                Slider(
                  value: _context.clamp(1024, maxCtx.toDouble()),
                  min: 1024,
                  max: maxCtx.toDouble(),
                  divisions: 48,
                  label: '${_context.round()}',
                  onChanged: _loading
                      ? null
                      : (v) => setState(() => _context = v),
                ),
            ],
            _TriStateRow(
              label: 'Flash attention',
              value: _flashAttention,
              onChanged:
                  _loading ? null : (v) => setState(() => _flashAttention = v),
            ),
            _TriStateRow(
              label: 'Offload KV cache to GPU',
              value: _kvOffload,
              onChanged:
                  _loading ? null : (v) => setState(() => _kvOffload = v),
            ),
            _PresetRow<int>(
              label: 'Eval batch size',
              value: _evalBatch,
              presets: const [512, 1024, 2048, 4096],
              onChanged:
                  _loading ? null : (v) => setState(() => _evalBatch = v),
            ),
            _PresetRow<int>(
              label: 'Experts (MoE)',
              value: _numExperts,
              presets: const [1, 2, 4, 8],
              onChanged:
                  _loading ? null : (v) => setState(() => _numExperts = v),
            ),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _loading ? null : _load,
                icon: _loading
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.download_for_offline_outlined),
                label: const Text('Load model'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TriStateRow extends StatelessWidget {
  const _TriStateRow({
    required this.label,
    required this.value,
    required this.onChanged,
  });

  final String label;
  final bool? value;
  final ValueChanged<bool?>? onChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(child: Text(label)),
          SegmentedButton<bool?>(
            segments: const [
              ButtonSegment(value: null, label: Text('Default')),
              ButtonSegment(value: true, label: Text('On')),
              ButtonSegment(value: false, label: Text('Off')),
            ],
            selected: {value},
            onSelectionChanged: onChanged == null
                ? null
                : (s) => onChanged!(s.first),
            showSelectedIcon: false,
          ),
        ],
      ),
    );
  }
}

class _PresetRow<T> extends StatelessWidget {
  const _PresetRow({
    required this.label,
    required this.value,
    required this.presets,
    required this.onChanged,
  });

  final String label;
  final T? value;
  final List<T> presets;
  final ValueChanged<T?>? onChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            children: [
              ChoiceChip(
                label: const Text('Default'),
                selected: value == null,
                onSelected:
                    onChanged == null ? null : (_) => onChanged!(null),
              ),
              for (final preset in presets)
                ChoiceChip(
                  label: Text('$preset'),
                  selected: value == preset,
                  onSelected: onChanged == null
                      ? null
                      : (sel) => onChanged!(sel ? preset : null),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Tag extends StatelessWidget {
  const _Tag({
    required this.label,
    required this.background,
    required this.foreground,
  });

  final String label;
  final Color background;
  final Color foreground;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: foreground,
              fontWeight: FontWeight.w600,
            ),
      ),
    );
  }
}

/// Polls a server download job (F11) every couple of seconds and shows
/// progress (fraction, bytes, speed, ETA as reported). On completion it
/// offers one-tap load of the freshly downloaded model. Closing the
/// dialog never cancels the server-side download.
class _DownloadProgressDialog extends ConsumerStatefulWidget {
  const _DownloadProgressDialog({required this.jobId, required this.modelId});

  final String jobId;
  final String modelId;

  @override
  ConsumerState<_DownloadProgressDialog> createState() =>
      _DownloadProgressDialogState();
}

class _DownloadProgressDialogState
    extends ConsumerState<_DownloadProgressDialog> {
  Timer? _timer;
  DownloadStatus? _status;
  int _misses = 0;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    unawaited(_poll());
    _timer = Timer.periodic(const Duration(seconds: 2), (_) => _poll());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _poll() async {
    if (!mounted || widget.jobId.isEmpty) return;
    final settings = ref.read(settingsProvider);
    final dlKey = settings.apiKey;
    final status = await ref.read(modelServiceProvider).fetchDownloadStatus(
          baseUrl: settings.baseUrl,
          apiKey: dlKey,
          jobId: widget.jobId,
        );
    if (!mounted) return;
    if (status == null) {
      _misses++;
    } else {
      _misses = 0;
      setState(() => _status = status);
      if (status.isComplete || status.isFailed) _timer?.cancel();
    }
    if (_misses >= 5) _timer?.cancel();
  }

  Future<void> _loadNow() async {
    setState(() => _loading = true);
    final result =
        await ref.read(serverModelsProvider.notifier).requestLoadWithOptions(
              ServerModel(id: widget.modelId),
              const LoadOptions(),
            );
    if (!mounted) return;
    setState(() => _loading = false);
    if (result.accepted) {
      Navigator.of(context).pop();
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text('Server is loading ' + widget.modelId + '.')),
        );
    } else {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(
            content: Text(
              'The server will load it on your first message instead.',
            ),
          ),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final status = _status;
    final complete = status?.isComplete ?? false;
    final failed = status?.isFailed ?? false;
    final stalled = _misses >= 5 && !complete && !failed;
    return AlertDialog(
      title: Text(
        complete
            ? 'Download complete'
            : failed
                ? 'Download failed'
                : 'Downloading model',
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(widget.modelId),
          const SizedBox(height: 12),
          LinearProgressIndicator(value: complete ? 1 : status?.fraction),
          const SizedBox(height: 8),
          Text(
            stalled
                ? 'Lost contact with the download status. The server may '
                    'still be downloading — check the model list later.'
                : failed
                    ? (status?.errorMessage ??
                        'The server reported a failed download.')
                    : complete
                        ? 'Ready to load.'
                        : (status == null
                            ? 'Starting…'
                            : (status.describe().isEmpty
                                ? 'Downloading…'
                                : status.describe())),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(complete || failed || stalled ? 'Close' : 'Hide'),
        ),
        if (complete)
          FilledButton(
            onPressed: _loading ? null : _loadNow,
            child: const Text('Load now'),
          ),
      ],
    );
  }
}
