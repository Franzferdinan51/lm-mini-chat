import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../services/mcp_catalog.dart';
import '../../services/mcp_client.dart';
import '../../services/mcp_oauth.dart';
import '../../services/plugin_market.dart';
import '../../state/mcp_provider.dart';
import '../plugins/plugins_screen.dart';

class ConnectorsScreen extends ConsumerStatefulWidget {
  const ConnectorsScreen({super.key});

  @override
  ConsumerState<ConnectorsScreen> createState() => _ConnectorsScreenState();
}

class _ConnectorsScreenState extends ConsumerState<ConnectorsScreen> {
  final _search = TextEditingController();
  String _category = 'all';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  List<String> get _categories {
    final values = <String>{for (final preset in mcpPresets) preset.category};
    return ['all', ...values.toList()..sort()];
  }

  List<McpPreset> get _visiblePresets {
    final q = _search.text.trim().toLowerCase();
    return mcpPresets
        .where((preset) {
          if (_category != 'all' && preset.category != _category) return false;
          if (q.isEmpty) return true;
          return preset.name.toLowerCase().contains(q) ||
              preset.description.toLowerCase().contains(q) ||
              preset.category.toLowerCase().contains(q) ||
              preset.id.contains(q);
        })
        .toList(growable: false);
  }

  List<HermesMarketPlugin> get _matchingMarketplacePlugins {
    final q = _search.text.trim().toLowerCase();
    if (q.isEmpty) return const [];
    return hermesMarketPlugins
        .where(
          (plugin) =>
              plugin.title.toLowerCase().contains(q) ||
              plugin.description.toLowerCase().contains(q) ||
              plugin.maintainer.toLowerCase().contains(q) ||
              plugin.id.contains(q),
        )
        .toList(growable: false);
  }

  void _openPluginSearch(BuildContext context, String query) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PluginsScreen(
          initialQuery: query.trim().isEmpty ? null : query.trim(),
        ),
      ),
    );
  }

  Future<void> _refreshAll(BuildContext context, WidgetRef ref) async {
    await ref.read(mcpControllerProvider.notifier).refreshAll();
    if (!context.mounted) return;
    final errors = ref.read(mcpControllerProvider).errors;
    if (errors.isEmpty) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('Connectors refreshed.')));
    }
  }

  Future<void> _openEditor(
    BuildContext context,
    WidgetRef ref, {
    McpPreset? preset,
    McpServerConfig? existing,
  }) async {
    await showDialog<void>(
      context: context,
      builder: (_) => _ServerEditDialog(preset: preset, existing: existing),
    );
  }

  Future<void> _reconnect(
    BuildContext context,
    WidgetRef ref,
    McpServerConfig server,
  ) async {
    try {
      await ref.read(mcpControllerProvider.notifier).connectOAuth(server.id);
    } catch (e) {
      if (!context.mounted) return;
      final message = e is McpOAuthException ? e.message : '$e';
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(mcpControllerProvider);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final connectedPresets = state.servers
        .map((s) => s.presetId)
        .whereType<String>()
        .toSet();
    final visiblePresets = _visiblePresets;
    final visibleMarketplace = _matchingMarketplacePlugins;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Connectors'),
        actions: [
          IconButton(
            tooltip: 'Open plugins',
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const PluginsScreen()),
            ),
            icon: const Icon(Icons.extension_rounded),
          ),
          IconButton(
            tooltip: 'Refresh all connectors',
            onPressed: state.isLoading ? null : () => _refreshAll(context, ref),
            icon: state.isLoading
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.sync_rounded),
          ),
          PopupMenuButton<String>(
            tooltip: 'Connector settings',
            onSelected: (value) {
              if (value == 'export') _exportConfig(context, ref);
              if (value == 'import') _importConfig(context, ref);
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'export', child: Text('Export config')),
              PopupMenuItem(value: 'import', child: Text('Import config')),
            ],
          ),
          IconButton(
            tooltip: 'Add custom MCP server',
            onPressed: () => _openEditor(context, ref),
            icon: const Icon(Icons.add_rounded),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () => ref.read(mcpControllerProvider.notifier).refreshAll(),
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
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
                          Icons.hub_rounded,
                          color: scheme.onPrimary,
                          size: 25,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          'Give your model tools',
                          style: theme.textTheme.titleLarge?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'Connect hosted MCP servers so the model can search, read '
                    'and act in apps you already use. Tools are called only '
                    'when you send a message and only against servers you add.',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                      height: 1.35,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Requires an MCP-capable model. Tokens stay in the device '
                    'keychain and are sent only to that connector.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 20),
            if (state.servers.isNotEmpty) ...[
              _SectionTitle(
                title: 'Your connectors',
                subtitle: '${state.servers.length} configured',
              ),
              const SizedBox(height: 10),
              for (final server in state.servers)
                _ConnectedServerCard(
                  server: server,
                  tools: state.tools[server.id] ?? const [],
                  error: state.errors[server.id],
                  onToggle: (v) => ref
                      .read(mcpControllerProvider.notifier)
                      .toggleServer(server.id, v),
                  onRefresh: () => ref
                      .read(mcpControllerProvider.notifier)
                      .refreshTools(server.id),
                  onReconnect: server.hasOAuth
                      ? () => _reconnect(context, ref, server)
                      : null,
                  onEdit: () => _openEditor(context, ref, existing: server),
                  onDelete: () => _confirmDelete(context, ref, server),
                  onManageTools: () => _openToolsSheet(context, ref, server),
                ),
              const SizedBox(height: 20),
            ],
            _SectionTitle(
              title: 'Popular connectors',
              subtitle: 'Search and connect — OAuth where available',
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _search,
              onChanged: (_) => setState(() {}),
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: 'Search connectors (GitHub, Notion, Slack…)',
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
                    onSelected: (_) => setState(() => _category = category),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            if (visibleMarketplace.isNotEmpty) ...[
              _SectionTitle(
                title: 'Hermes Marketplace',
                subtitle:
                    '${visibleMarketplace.length} matching hosted '
                    'plugin${visibleMarketplace.length == 1 ? '' : 's'}',
              ),
              const SizedBox(height: 8),
              for (final plugin in visibleMarketplace.take(4))
                Card(
                  margin: const EdgeInsets.only(bottom: 8),
                  child: ListTile(
                    leading: const Icon(Icons.extension_rounded),
                    title: Text(plugin.title),
                    subtitle: Text(
                      plugin.description,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: TextButton(
                      onPressed: () => _openPluginSearch(context, _search.text),
                      child: const Text('View'),
                    ),
                    onTap: () => _openPluginSearch(context, _search.text),
                  ),
                ),
              if (visibleMarketplace.length > 4)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    onPressed: () => _openPluginSearch(context, _search.text),
                    child: Text(
                      'See all ${visibleMarketplace.length} in Hermes Marketplace',
                    ),
                  ),
                ),
              const SizedBox(height: 8),
            ],
            if (visiblePresets.isEmpty && visibleMarketplace.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 18),
                child: Text(
                  'No connectors match your search.',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              )
            else
              for (final preset in visiblePresets)
                _PresetCard(
                  preset: preset,
                  connected: connectedPresets.contains(preset.id),
                  onAdd: () => _openEditor(context, ref, preset: preset),
                ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: () => _openEditor(context, ref),
              icon: const Icon(Icons.add_link_rounded),
              label: const Text('Add custom MCP server'),
            ),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: () => _openPluginSearch(context, ''),
              icon: const Icon(Icons.storefront_rounded),
              label: Text(
                'Browse ${hermesMarketPlugins.length} marketplace plugins',
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _openToolsSheet(
    BuildContext context,
    WidgetRef ref,
    McpServerConfig server,
  ) async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => Consumer(
        builder: (context, ref, _) {
          final state = ref.watch(mcpControllerProvider);
          final tools = state.tools[server.id] ?? const <McpTool>[];
          return SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.of(context).size.height * 0.7,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ListTile(
                    title: Text(
                      '${server.name} tools',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    subtitle: const Text(
                      'Disabled tools are not offered to the model.',
                    ),
                  ),
                  if (tools.isEmpty)
                    const Padding(
                      padding: EdgeInsets.all(24),
                      child: Text(
                        'No tools discovered yet. Tap Refresh first.',
                      ),
                    )
                  else
                    Expanded(
                      child: ListView(
                        shrinkWrap: true,
                        children: [
                          for (final tool in tools)
                            SwitchListTile(
                              title: Text(tool.name),
                              subtitle: tool.description.isEmpty
                                  ? null
                                  : Text(
                                      tool.description,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                              value: state.isToolEnabled(server.id, tool.name),
                              onChanged: (v) => ref
                                  .read(mcpControllerProvider.notifier)
                                  .setToolEnabled(server.id, tool.name, v),
                            ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _exportConfig(BuildContext context, WidgetRef ref) async {
    final servers = ref.read(mcpControllerProvider).servers;
    final safe = [
      for (final s in servers)
        {
          'id': s.id,
          'name': s.name,
          'url': s.url,
          'enabled': s.enabled,
          if (s.presetId != null) 'presetId': s.presetId,
        },
    ];
    await Clipboard.setData(
      ClipboardData(text: const JsonEncoder.withIndent('  ').convert(safe)),
    );
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(
          content: Text('Copied connector config (no tokens or secrets)'),
        ),
      );
  }

  Future<void> _importConfig(BuildContext context, WidgetRef ref) async {
    final text = await showDialog<String>(
      context: context,
      builder: (_) => const _ImportConnectorsDialog(),
    );
    if (text == null || text.trim().isEmpty) return;
    try {
      final decoded = jsonDecode(text);
      if (decoded is! List) throw const FormatException('Expected a JSON list');
      var imported = 0;
      for (final item in decoded) {
        if (item is! Map) continue;
        final map = Map<String, dynamic>.from(item);
        final name = map['name'] as String? ?? 'Imported connector';
        final url = map['url'] as String? ?? '';
        if (url.trim().isEmpty) continue;
        await ref
            .read(mcpControllerProvider.notifier)
            .addServer(
              McpServerConfig(
                id: '',
                name: name,
                url: url,
                enabled: map['enabled'] as bool? ?? true,
                presetId: map['presetId'] as String?,
              ),
            );
        imported++;
      }
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              'Imported $imported connector(s). Add tokens or OAuth where needed.',
            ),
          ),
        );
    } catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('Import failed: $e')));
    }
  }

  Future<void> _confirmDelete(
    BuildContext context,
    WidgetRef ref,
    McpServerConfig server,
  ) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remove connector?'),
        content: Text(
          'Remove ${server.name} and its discovered tools from this device?',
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
    if (ok == true) {
      await ref.read(mcpControllerProvider.notifier).removeServer(server.id);
    }
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle({required this.title, this.subtitle});

  final String title;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        if (subtitle != null)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              subtitle!,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
      ],
    );
  }
}

class _PresetCard extends StatelessWidget {
  const _PresetCard({
    required this.preset,
    required this.connected,
    required this.onAdd,
  });

  final McpPreset preset;
  final bool connected;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      elevation: 0,
      color: scheme.surfaceContainerLow.withValues(alpha: 0.9),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.5)),
      ),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
        leading: _ConnectorIcon(iconKey: preset.icon, color: scheme.primary),
        title: Text(
          preset.name,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        subtitle: Text(
          '${preset.category} · ${preset.description}',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: connected
            ? Chip(
                label: const Text('Added'),
                visualDensity: VisualDensity.compact,
                side: BorderSide(color: scheme.primary.withValues(alpha: 0.35)),
              )
            : FilledButton.tonal(onPressed: onAdd, child: const Text('Add')),
        onTap: connected ? null : onAdd,
      ),
    );
  }
}

class _ConnectedServerCard extends StatelessWidget {
  const _ConnectedServerCard({
    required this.server,
    required this.tools,
    required this.error,
    required this.onToggle,
    required this.onRefresh,
    required this.onReconnect,
    required this.onEdit,
    required this.onDelete,
    required this.onManageTools,
  });

  final McpServerConfig server;
  final List<McpTool> tools;
  final String? error;
  final ValueChanged<bool> onToggle;
  final VoidCallback onRefresh;
  final VoidCallback? onReconnect;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  final VoidCallback onManageTools;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final presetIcon = mcpPresets
        .where((p) => p.id == server.presetId)
        .map((p) => p.icon)
        .firstOrNull;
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
        padding: const EdgeInsets.fromLTRB(14, 10, 8, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                _ConnectorIcon(
                  iconKey: presetIcon ?? 'hub',
                  color: server.enabled ? scheme.primary : scheme.outline,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              server.name,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          if (server.hasOAuth) ...[
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: scheme.primaryContainer,
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                'OAuth',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: scheme.onPrimaryContainer,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      Text(
                        server.url,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                Switch(value: server.enabled, onChanged: onToggle),
                PopupMenuButton<String>(
                  tooltip: 'Connector actions',
                  onSelected: (value) {
                    if (value == 'edit') onEdit();
                    if (value == 'reconnect') onReconnect?.call();
                    if (value == 'delete') onDelete();
                  },
                  itemBuilder: (_) => [
                    const PopupMenuItem(value: 'edit', child: Text('Edit')),
                    if (onReconnect != null)
                      const PopupMenuItem(
                        value: 'reconnect',
                        child: Text('Reconnect OAuth'),
                      ),
                    const PopupMenuItem(value: 'delete', child: Text('Remove')),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Icon(
                  error == null
                      ? Icons.check_circle_rounded
                      : Icons.error_outline,
                  size: 16,
                  color: error == null ? scheme.primary : scheme.error,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    error ?? '${tools.length} tools discovered',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: error == null
                          ? scheme.onSurfaceVariant
                          : scheme.error,
                    ),
                  ),
                ),
                if (onReconnect != null)
                  TextButton.icon(
                    onPressed: onReconnect,
                    icon: const Icon(Icons.login_rounded, size: 16),
                    label: const Text('Reconnect'),
                  ),
                if (tools.isNotEmpty)
                  TextButton.icon(
                    onPressed: onManageTools,
                    icon: const Icon(Icons.tune_rounded, size: 16),
                    label: const Text('Tools'),
                  ),
                TextButton.icon(
                  onPressed: onRefresh,
                  icon: const Icon(Icons.refresh_rounded, size: 16),
                  label: const Text('Refresh'),
                ),
              ],
            ),
            if (tools.isNotEmpty) ...[
              const SizedBox(height: 4),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final tool in tools.take(8))
                    Tooltip(
                      message: tool.description,
                      child: Chip(
                        label: Text(tool.name),
                        visualDensity: VisualDensity.compact,
                        labelStyle: theme.textTheme.labelSmall,
                      ),
                    ),
                  if (tools.length > 8)
                    Chip(
                      label: Text('+${tools.length - 8} more'),
                      visualDensity: VisualDensity.compact,
                      labelStyle: theme.textTheme.labelSmall,
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ConnectorIcon extends StatelessWidget {
  const _ConnectorIcon({required this.iconKey, required this.color});

  final String iconKey;
  final Color color;

  static IconData _iconFor(String key) {
    return switch (key) {
      'code' => Icons.code_rounded,
      'model_training' => Icons.model_training_rounded,
      'notes' => Icons.sticky_note_2_rounded,
      'task' => Icons.task_alt_rounded,
      'chat' => Icons.chat_bubble_rounded,
      'mail' => Icons.mail_rounded,
      'view_kanban' => Icons.view_kanban_rounded,
      'brush' => Icons.brush_rounded,
      'payments' => Icons.payments_rounded,
      'bug_report' => Icons.bug_report_rounded,
      'storage' => Icons.storage_rounded,
      'handshake' => Icons.handshake_rounded,
      'checklist' => Icons.checklist_rounded,
      'palette' => Icons.palette_rounded,
      'folder' => Icons.folder_rounded,
      _ => Icons.hub_rounded,
    };
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(13),
      ),
      child: Icon(_iconFor(iconKey), color: color, size: 22),
    );
  }
}

class _ServerEditDialog extends ConsumerStatefulWidget {
  const _ServerEditDialog({this.preset, this.existing});

  final McpPreset? preset;
  final McpServerConfig? existing;

  @override
  ConsumerState<_ServerEditDialog> createState() => _ServerEditDialogState();
}

class _ServerEditDialogState extends ConsumerState<_ServerEditDialog> {
  late final TextEditingController _name;
  late final TextEditingController _url;
  late final TextEditingController _token;
  late final TextEditingController _clientId;
  late final TextEditingController _clientSecret;
  late bool _enabled;
  bool _showToken = false;
  bool _showSecret = false;
  bool _connecting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    final preset = widget.preset;
    _name = TextEditingController(text: existing?.name ?? preset?.name ?? '');
    _url = TextEditingController(text: existing?.url ?? preset?.url ?? '');
    _token = TextEditingController(text: existing?.token ?? '');
    _clientId = TextEditingController(text: existing?.oauthClientId ?? '');
    _clientSecret = TextEditingController(
      text: existing?.oauthClientSecret ?? '',
    );
    _enabled = existing?.enabled ?? true;
  }

  @override
  void dispose() {
    _name.dispose();
    _url.dispose();
    _token.dispose();
    _clientId.dispose();
    _clientSecret.dispose();
    super.dispose();
  }

  bool get _autoOAuth =>
      widget.preset?.supportsOAuth ?? widget.existing?.hasOAuth ?? true;

  bool get _canOAuth => _autoOAuth || _clientId.text.trim().isNotEmpty;

  bool _validate() {
    final name = _name.text.trim();
    final url = _url.text.trim();
    final uri = Uri.tryParse(url);
    if (name.isEmpty) {
      setState(() => _error = 'Give this connector a name.');
      return false;
    }
    if (uri == null ||
        !uri.hasScheme ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      setState(() => _error = 'Enter a full http(s) MCP server URL.');
      return false;
    }
    return true;
  }

  Future<void> _save() async {
    if (!_validate()) return;
    final controller = ref.read(mcpControllerProvider.notifier);
    final existing = widget.existing;
    final name = _name.text.trim();
    final url = _url.text.trim();
    final token = _token.text.trim();
    final clientId = _clientId.text.trim();
    final clientSecret = _clientSecret.text.trim();
    if (existing != null) {
      final tokenChanged = token.isNotEmpty && token != (existing.token ?? '');
      await controller.updateServer(
        existing.copyWith(
          name: name,
          url: url,
          token: token.isEmpty ? null : token,
          clearToken: token.isEmpty && !existing.hasOAuth,
          enabled: _enabled,
          oauthClientId: clientId.isEmpty ? null : clientId,
          oauthClientSecret: clientSecret.isEmpty ? null : clientSecret,
          clearOAuth: tokenChanged,
        ),
      );
    } else {
      await controller.addServer(
        McpServerConfig(
          id: '',
          name: name,
          url: url,
          token: token.isEmpty ? null : token,
          enabled: _enabled,
          presetId: widget.preset?.id,
          oauthClientId: clientId.isEmpty ? null : clientId,
          oauthClientSecret: clientSecret.isEmpty ? null : clientSecret,
        ),
      );
    }
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _connectOAuth() async {
    if (!_validate()) return;
    setState(() {
      _connecting = true;
      _error = null;
    });
    final controller = ref.read(mcpControllerProvider.notifier);
    final existing = widget.existing;
    final name = _name.text.trim();
    final url = _url.text.trim();
    final token = _token.text.trim();
    final clientId = _clientId.text.trim();
    final clientSecret = _clientSecret.text.trim();
    McpServerConfig target;
    try {
      if (existing != null) {
        final tokenChanged =
            token.isNotEmpty && token != (existing.token ?? '');
        target = existing.copyWith(
          name: name,
          url: url,
          enabled: _enabled,
          token: token.isEmpty ? null : token,
          clearToken: token.isEmpty && !existing.hasOAuth,
          oauthClientId: clientId.isEmpty ? null : clientId,
          oauthClientSecret: clientSecret.isEmpty ? null : clientSecret,
          clearOAuth: tokenChanged,
        );
        await controller.updateServer(target, refresh: false);
      } else {
        target = await controller.addServer(
          McpServerConfig(
            id: '',
            name: name,
            url: url,
            token: token.isEmpty ? null : token,
            enabled: _enabled,
            presetId: widget.preset?.id,
            oauthClientId: clientId.isEmpty ? null : clientId,
            oauthClientSecret: clientSecret.isEmpty ? null : clientSecret,
          ),
          refresh: false,
        );
      }
      await controller.connectOAuth(
        target.id,
        clientId: clientId.isEmpty ? null : clientId,
        clientSecret: clientSecret.isEmpty ? null : clientSecret,
      );
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _connecting = false;
        _error = e is McpOAuthException ? e.message : '$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final preset = widget.preset;
    final existing = widget.existing;
    final theme = Theme.of(context);
    final canOAuth = _canOAuth && !_connecting;
    final isReconnect = existing?.hasOAuth ?? false;
    return AlertDialog(
      title: Text(
        existing != null
            ? 'Edit ${existing.name}'
            : preset != null
            ? 'Connect ${preset.name}'
            : 'Add MCP server',
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (preset != null) ...[
              Text(preset.description, style: theme.textTheme.bodySmall),
              const SizedBox(height: 12),
            ],
            if (_autoOAuth) ...[
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: theme.colorScheme.primaryContainer.withValues(
                    alpha: 0.55,
                  ),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.verified_user_rounded,
                      size: 20,
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Official OAuth: sign in on '
                        '${preset?.name ?? 'the service'}\'s website in '
                        'your browser. This app never sees your password.',
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
            ] else ...[
              Text(
                'Automatic OAuth isn\'t available for this connector. Use a '
                'personal access token, or add your own OAuth client ID under '
                'Advanced.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
            ],
            TextField(
              controller: _name,
              textInputAction: TextInputAction.next,
              decoration: const InputDecoration(
                labelText: 'Name',
                prefixIcon: Icon(Icons.badge_outlined),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _url,
              keyboardType: TextInputType.url,
              autocorrect: false,
              textInputAction: TextInputAction.next,
              decoration: const InputDecoration(
                labelText: 'MCP server URL',
                hintText: 'https://example.com/mcp',
                prefixIcon: Icon(Icons.link_rounded),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _token,
              obscureText: !_showToken,
              autocorrect: false,
              enableSuggestions: false,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: _autoOAuth
                    ? 'Personal access token (optional)'
                    : 'Access token / API key',
                helperText: _autoOAuth
                    ? 'Only needed if you prefer a token instead of browser sign-in.'
                    : preset?.tokenHint,
                helperMaxLines: 3,
                prefixIcon: const Icon(Icons.key_rounded),
                suffixIcon: IconButton(
                  tooltip: _showToken ? 'Hide token' : 'Show token',
                  onPressed: () => setState(() => _showToken = !_showToken),
                  icon: Icon(
                    _showToken
                        ? Icons.visibility_off_rounded
                        : Icons.visibility_rounded,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 4),
            Theme(
              data: theme.copyWith(dividerColor: Colors.transparent),
              child: ExpansionTile(
                tilePadding: EdgeInsets.zero,
                childrenPadding: const EdgeInsets.only(top: 8),
                title: const Text('Advanced OAuth client'),
                subtitle: const Text(
                  'Only if you registered your own OAuth app with this service.',
                  style: TextStyle(fontSize: 12),
                ),
                children: [
                  TextField(
                    controller: _clientId,
                    autocorrect: false,
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(
                      labelText: 'OAuth client ID (optional)',
                      prefixIcon: Icon(Icons.app_registration_rounded),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _clientSecret,
                    obscureText: !_showSecret,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: InputDecoration(
                      labelText: 'OAuth client secret (optional)',
                      prefixIcon: const Icon(Icons.lock_outline_rounded),
                      suffixIcon: IconButton(
                        tooltip: _showSecret ? 'Hide secret' : 'Show secret',
                        onPressed: () =>
                            setState(() => _showSecret = !_showSecret),
                        icon: Icon(
                          _showSecret
                              ? Icons.visibility_off_rounded
                              : Icons.visibility_rounded,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      'Redirect URI to register: '
                      '${McpOAuthService.redirectUri}\n'
                      'Supports MCP OAuth discovery, dynamic client '
                      'registration, PKCE, and refresh tokens.',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (existing != null) ...[
              const SizedBox(height: 4),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Enabled'),
                value: _enabled,
                onChanged: (v) => setState(() => _enabled = v),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(
                _error!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ],
            const SizedBox(height: 8),
            Text(
              'Credentials are stored in the device keychain. OAuth tokens stay '
              'on this device and are refreshed automatically.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _connecting ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        if (_autoOAuth || _canOAuth)
          FilledButton.icon(
            onPressed: canOAuth ? _connectOAuth : null,
            icon: _connecting
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.login_rounded, size: 18),
            label: Text(
              _connecting
                  ? 'Connecting…'
                  : isReconnect
                  ? 'Reconnect with OAuth'
                  : 'Connect with OAuth',
            ),
          ),
        if (_canOAuth || !_autoOAuth)
          TextButton(
            onPressed: _connecting ? null : _save,
            child: Text(_autoOAuth ? 'Save token' : 'Save'),
          ),
      ],
    );
  }
}

class _ImportConnectorsDialog extends StatefulWidget {
  const _ImportConnectorsDialog();

  @override
  State<_ImportConnectorsDialog> createState() =>
      _ImportConnectorsDialogState();
}

class _ImportConnectorsDialogState extends State<_ImportConnectorsDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Import connectors'),
      content: TextField(
        controller: _controller,
        autofocus: true,
        minLines: 5,
        maxLines: 10,
        decoration: const InputDecoration(
          hintText: 'Paste exported connector JSON…',
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_controller.text),
          child: const Text('Import'),
        ),
      ],
    );
  }
}
