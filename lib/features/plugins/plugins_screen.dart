import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../services/plugin_market.dart';
import '../../services/plugin_service.dart';
import '../../services/system_profiles.dart';
import '../../state/plugin_provider.dart';
import '../connectors/connectors_screen.dart';

class PluginsScreen extends ConsumerStatefulWidget {
  const PluginsScreen({super.key, this.initialQuery});

  final String? initialQuery;

  @override
  ConsumerState<PluginsScreen> createState() => _PluginsScreenState();
}

class _PluginsScreenState extends ConsumerState<PluginsScreen> {
  final _search = TextEditingController();
  String _category = 'all';

  @override
  void initState() {
    super.initState();
    final query = widget.initialQuery?.trim();
    if (query != null && query.isNotEmpty) _search.text = query;
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  List<String> get _categories {
    final values = <String>{for (final p in hermesMarketPlugins) p.category};
    return ['all', ...values.toList()..sort()];
  }

  List<HermesMarketPlugin> get _visible {
    final q = _search.text.trim().toLowerCase();
    return hermesMarketPlugins
        .where((plugin) {
          if (_category != 'all' && plugin.category != _category) return false;
          if (q.isEmpty) return true;
          return plugin.title.toLowerCase().contains(q) ||
              plugin.description.toLowerCase().contains(q) ||
              plugin.id.contains(q) ||
              plugin.maintainer.toLowerCase().contains(q);
        })
        .toList(growable: false);
  }

  Future<void> _install(HermesMarketPlugin plugin) async {
    final botProfile = ref.read(systemProfilesProvider).active.autoApproveTools;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Install ${plugin.title}?'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(plugin.description),
              const SizedBox(height: 12),
              Text(
                'From the Hermes Marketplace · ${plugin.tier} · '
                '${plugin.maintainer}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 4),
              Text(
                'Pinned commit ${plugin.sha.substring(0, 12)}…',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 12),
              Text(
                plugin.skillPaths.isEmpty
                    ? 'Adds 1 connector and no skills.'
                    : 'Adds ${plugin.skillPaths.length} on-demand '
                          'skill${plugin.skillPaths.length == 1 ? '' : 's'} '
                          'and 1 connector.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 8),
              Text(
                botProfile
                    ? 'The app downloads these files from GitHub at the pinned '
                          'commit. This bot profile runs connector tools '
                          'without asking; other profiles still ask before '
                          'they run.'
                    : 'The app downloads these files from GitHub at the pinned '
                          'commit. Connector tools still ask for approval '
                          'before they run.',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Install'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await ref.read(pluginControllerProvider.notifier).install(plugin);
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              'Installed ${plugin.title}. Connector added — open Connectors '
              'to sign in if it needs OAuth.',
            ),
          ),
        );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  Future<void> _uninstall(HermesMarketPlugin plugin) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Remove ${plugin.title}?'),
        content: const Text(
          'This removes the plugin record, its installed skills, and its '
          'connector from this device.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await ref.read(pluginControllerProvider.notifier).uninstall(plugin);
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('Removed ${plugin.title}.')));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final state = ref.watch(pluginControllerProvider);
    final visible = _visible;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Plugins'),
        actions: [
          IconButton(
            tooltip: 'Open connectors',
            icon: const Icon(Icons.hub_rounded),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const ConnectorsScreen()),
            ),
          ),
        ],
      ),
      body: CustomScrollView(
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
            sliver: SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    padding: const EdgeInsets.all(18),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(22),
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [
                          scheme.primaryContainer.withValues(alpha: 0.8),
                          scheme.tertiaryContainer.withValues(alpha: 0.65),
                        ],
                      ),
                      border: Border.all(
                        color: scheme.primary.withValues(alpha: 0.22),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              width: 44,
                              height: 44,
                              decoration: BoxDecoration(
                                color: scheme.primary,
                                borderRadius: BorderRadius.circular(14),
                              ),
                              child: Icon(
                                Icons.extension_rounded,
                                color: scheme.onPrimary,
                                size: 25,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text(
                                'Hermes Market plugins',
                                style: theme.textTheme.titleLarge?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Text(
                          'One-tap skill and connector bundles from the Hermes '
                          'Marketplace. Installs use a pinned commit; everything stays '
                          'on this device.',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: scheme.onSurfaceVariant,
                            height: 1.35,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'Catalog: hermesagent.com/marketplace · curated snapshot',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: _search,
                    onChanged: (_) => setState(() {}),
                    textInputAction: TextInputAction.search,
                    decoration: InputDecoration(
                      hintText: 'Search plugins',
                      prefixIcon: const Icon(Icons.search_rounded),
                      suffixIcon: _search.text.isEmpty
                          ? null
                          : IconButton(
                              tooltip: 'Clear search',
                              icon: const Icon(Icons.close_rounded),
                              onPressed: () {
                                _search.clear();
                                setState(() {});
                              },
                            ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final category in _categories)
                        ChoiceChip(
                          label: Text(category == 'all' ? 'All' : category),
                          selected: _category == category,
                          onSelected: (_) =>
                              setState(() => _category = category),
                        ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Marketplace picks',
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      if (state.installed.isNotEmpty)
                        Text(
                          '${state.installed.length} installed',
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          if (visible.isEmpty)
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              sliver: SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 24),
                  child: Text(
                    'No plugins match your search.',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              sliver: SliverList.builder(
                itemCount: visible.length,
                itemBuilder: (context, index) {
                  final plugin = visible[index];
                  return _PluginCard(
                    plugin: plugin,
                    installed: state.installedFor(plugin.id),
                    busy: state.busyIds.contains(plugin.id),
                    error: state.errors[plugin.id],
                    onInstall: () => _install(plugin),
                    onUninstall: () => _uninstall(plugin),
                  );
                },
              ),
            ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            sliver: SliverToBoxAdapter(
              child: Text(
                '${hermesMarketPlugins.length} hosted MCP plugins from '
                'the Hermes Marketplace. The full catalog has 3,486 entries; '
                'most are Hermes-native extensions or local stdio MCP servers '
                'that cannot run in this app.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PluginCard extends StatelessWidget {
  const _PluginCard({
    required this.plugin,
    required this.installed,
    required this.busy,
    required this.error,
    required this.onInstall,
    required this.onUninstall,
  });

  final HermesMarketPlugin plugin;
  final InstalledPlugin? installed;
  final bool busy;
  final String? error;
  final VoidCallback onInstall;
  final VoidCallback onUninstall;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isInstalled = installed != null;
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      elevation: 0,
      color: scheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(
          color: (error == null ? scheme.primary : scheme.error).withValues(
            alpha: 0.25,
          ),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: scheme.primary.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(13),
                  ),
                  child: Icon(
                    Icons.extension_rounded,
                    color: scheme.primary,
                    size: 22,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        plugin.title,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        '${plugin.category} · ${plugin.maintainer} · '
                        'v${plugin.version}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                Chip(
                  label: Text(plugin.tier),
                  visualDensity: VisualDensity.compact,
                  labelStyle: theme.textTheme.labelSmall,
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              plugin.description,
              style: theme.textTheme.bodySmall?.copyWith(height: 1.3),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                Chip(
                  avatar: const Icon(Icons.hub_rounded, size: 14),
                  label: const Text('Connector'),
                  visualDensity: VisualDensity.compact,
                  labelStyle: theme.textTheme.labelSmall,
                ),
                if (plugin.skillPaths.isNotEmpty)
                  Chip(
                    avatar: const Icon(Icons.menu_book_rounded, size: 14),
                    label: Text(
                      '${plugin.skillPaths.length} '
                      'skill${plugin.skillPaths.length == 1 ? '' : 's'}',
                    ),
                    visualDensity: VisualDensity.compact,
                    labelStyle: theme.textTheme.labelSmall,
                  ),
                if (isInstalled)
                  Chip(
                    avatar: const Icon(Icons.check_circle_rounded, size: 14),
                    label: const Text('Installed'),
                    visualDensity: VisualDensity.compact,
                    labelStyle: theme.textTheme.labelSmall,
                  ),
              ],
            ),
            if (error != null) ...[
              const SizedBox(height: 8),
              Text(
                error!,
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
              ),
            ],
            const SizedBox(height: 6),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (isInstalled)
                  TextButton(
                    onPressed: busy ? null : onUninstall,
                    child: const Text('Remove'),
                  ),
                const SizedBox(width: 6),
                FilledButton.tonalIcon(
                  onPressed: busy || isInstalled ? null : onInstall,
                  icon: busy
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.download_rounded, size: 18),
                  label: Text(
                    busy
                        ? 'Installing…'
                        : isInstalled
                        ? 'Installed'
                        : 'Install',
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
