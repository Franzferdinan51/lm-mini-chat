import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../services/mcp_catalog.dart';
import '../../services/mcp_client.dart';
import '../../state/mcp_provider.dart';

class ConnectorsScreen extends ConsumerWidget {
  const ConnectorsScreen({super.key});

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

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(mcpControllerProvider);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final connectedPresets =
        state.servers.map((s) => s.presetId).whereType<String>().toSet();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Connectors'),
        actions: [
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
                  onEdit: () => _openEditor(context, ref, existing: server),
                  onDelete: () => _confirmDelete(context, ref, server),
                ),
              const SizedBox(height: 20),
            ],
            _SectionTitle(
              title: 'Popular connectors',
              subtitle: 'Tap to add — then paste an access token if asked',
            ),
            const SizedBox(height: 10),
            for (final preset in mcpPresets)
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
          ],
        ),
      ),
    );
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
        leading: _ConnectorIcon(
          iconKey: preset.icon,
          color: scheme.primary,
        ),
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
            : FilledButton.tonal(
                onPressed: onAdd,
                child: const Text('Add'),
              ),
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
    required this.onEdit,
    required this.onDelete,
  });

  final McpServerConfig server;
  final List<McpTool> tools;
  final String? error;
  final ValueChanged<bool> onToggle;
  final VoidCallback onRefresh;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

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
          color: (error == null ? scheme.primary : scheme.error)
              .withValues(alpha: 0.25),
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
                      Text(
                        server.name,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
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
                    if (value == 'delete') onDelete();
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'edit', child: Text('Edit')),
                    PopupMenuItem(value: 'delete', child: Text('Remove')),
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
  late bool _enabled;
  bool _showToken = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    final preset = widget.preset;
    _name = TextEditingController(text: existing?.name ?? preset?.name ?? '');
    _url = TextEditingController(text: existing?.url ?? preset?.url ?? '');
    _token = TextEditingController(text: existing?.token ?? '');
    _enabled = existing?.enabled ?? true;
  }

  @override
  void dispose() {
    _name.dispose();
    _url.dispose();
    _token.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    final url = _url.text.trim();
    final uri = Uri.tryParse(url);
    if (name.isEmpty) {
      setState(() => _error = 'Give this connector a name.');
      return;
    }
    if (uri == null ||
        !uri.hasScheme ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      setState(() => _error = 'Enter a full http(s) MCP server URL.');
      return;
    }
    final controller = ref.read(mcpControllerProvider.notifier);
    final existing = widget.existing;
    final token = _token.text.trim();
    if (existing != null) {
      await controller.updateServer(
        existing.copyWith(
          name: name,
          url: url,
          token: token.isEmpty ? null : token,
          clearToken: token.isEmpty,
          enabled: _enabled,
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
        ),
      );
    }
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final preset = widget.preset;
    final existing = widget.existing;
    final theme = Theme.of(context);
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
              Text(
                preset.description,
                style: theme.textTheme.bodySmall,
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
              decoration: InputDecoration(
                labelText: 'Access token / API key (optional)',
                helperText: preset?.tokenHint,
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
              'The token is stored in the device keychain and sent only to '
              'this MCP server. OAuth-only services may need an access token '
              'from their developer settings.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _save,
          child: Text(existing != null ? 'Save' : 'Connect'),
        ),
      ],
    );
  }
}
