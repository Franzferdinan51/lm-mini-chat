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
    final ok = await ref.read(serverModelsProvider.notifier).requestLoad(model);
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            ok
                ? 'Server is loading ${model.id}.'
                : 'This server does not support remote load requests — '
                    'it will load the model on your first message instead.',
          ),
        ),
      );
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
        else
          for (final model in visible)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: _ModelCard(
                model: model,
                isActive: model.id == state.activeModelId,
                isLoading: state.isLoadingModel(model.id),
                isLoaded: state.isModelLoaded(model.id),
                isUnloading: state.isUnloadingModel(model.id),
                isFavorite: favorites.contains(model.id),
                onToggleFavorite: () => ref
                    .read(settingsProvider.notifier)
                    .toggleFavoriteModel(model.id),
                onTap: () => _select(model),
                onLoad: () => _requestLoad(model),
                onUnload: () => _unload(model),
              ),
            ),
      ],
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
    final isEmbedding = model.id.toLowerCase().contains('embed');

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
