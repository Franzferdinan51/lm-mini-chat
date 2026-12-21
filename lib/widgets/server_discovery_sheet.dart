import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/server_discovery.dart';
import '../state/providers.dart';

/// Modal sheet that scans the local network for LM Studio / OpenAI-compatible
/// servers and returns the one the user picks.
Future<DiscoveredServer?> showServerDiscoverySheet(
  BuildContext context, {
  String? apiKey,
}) {
  return showModalBottomSheet<DiscoveredServer>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (_) => ServerDiscoverySheet(apiKey: apiKey),
  );
}

class ServerDiscoverySheet extends ConsumerStatefulWidget {
  const ServerDiscoverySheet({super.key, this.apiKey});

  final String? apiKey;

  @override
  ConsumerState<ServerDiscoverySheet> createState() =>
      _ServerDiscoverySheetState();
}

class _ServerDiscoverySheetState extends ConsumerState<ServerDiscoverySheet> {
  List<DiscoveredServer> _servers = const [];
  bool _scanning = false;
  bool _completed = false;
  int _done = 0;
  int _total = 0;
  String? _error;
  int _scanToken = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _scan();
    });
  }

  Future<void> _scan() async {
    final token = ++_scanToken;
    setState(() {
      _scanning = true;
      _completed = false;
      _servers = const [];
      _done = 0;
      _total = 0;
      _error = null;
    });
    try {
      final found = await ref.read(serverDiscoveryProvider).discover(
            apiKey: widget.apiKey,
            onProgress: (done, total) {
              if (!mounted || token != _scanToken) return;
              if (done == total || done % 8 == 0) {
                setState(() {
                  _done = done;
                  _total = total;
                });
              }
            },
            isCancelled: () => !mounted || token != _scanToken,
          );
      if (!mounted || token != _scanToken) return;
      setState(() {
        _servers = found;
        _scanning = false;
        _completed = true;
      });
    } catch (e) {
      if (!mounted || token != _scanToken) return;
      setState(() {
        _scanning = false;
        _completed = true;
        _error = 'Scan failed: $e';
      });
    }
  }

  @override
  void dispose() {
    _scanToken++;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final height = MediaQuery.sizeOf(context).height;
    return SizedBox(
      height: height * 0.78,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.wifi_find_rounded, color: scheme.primary),
                const SizedBox(width: 10),
                Expanded(
                  child: Text('Find server', style: theme.textTheme.titleLarge),
                ),
                IconButton(
                  tooltip: 'Close',
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
            Text(
              'Scanning this network for LM Studio / OpenAI-compatible servers. '
              'Nothing is sent except a read-only request for the model list.',
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 12),
            if (_scanning) ...[
              LinearProgressIndicator(
                value: _total > 0 ? _done / _total : null,
                borderRadius: BorderRadius.circular(4),
              ),
              const SizedBox(height: 8),
              Text(
                _total > 0
                    ? 'Probing local addresses… $_done / $_total'
                    : 'Looking on this device and the local network…',
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 12),
            ],
            Expanded(
              child: _completed && _servers.isEmpty && !_scanning
                  ? _EmptyScan(error: _error, onRescan: _scan)
                  : ListView(
                      children: [
                        for (final server in _servers)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: DiscoveredServerTile(
                              server: server,
                              onTap: () => Navigator.of(context).pop(server),
                              trailing: const Icon(Icons.chevron_right_rounded),
                            ),
                          ),
                        if (_servers.isNotEmpty && _scanning)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text(
                              'Still scanning for more…',
                              style: theme.textTheme.bodySmall
                                  ?.copyWith(color: scheme.onSurfaceVariant),
                            ),
                          ),
                      ],
                    ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 10,
              runSpacing: 6,
              children: [
                OutlinedButton.icon(
                  onPressed: _scanning ? null : _scan,
                  icon: const Icon(Icons.refresh_rounded),
                  label: Text(_scanning ? 'Scanning…' : 'Scan again'),
                ),
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Enter URL manually'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyScan extends StatelessWidget {
  const _EmptyScan({this.error, required this.onRescan});

  final String? error;
  final VoidCallback onRescan;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return SingleChildScrollView(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.wifi_off_rounded, color: scheme.onSurfaceVariant),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    error ?? 'No server found',
                    style: theme.textTheme.titleMedium,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              'Make sure LM Studio is running with “Start Server” enabled, '
              'this device is on the same Wi-Fi, and Local Network access is '
              'allowed. You can also enter the address manually.',
              style: theme.textTheme.bodyMedium
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 12),
            FilledButton.tonalIcon(
              onPressed: onRescan,
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Scan again'),
            ),
          ],
        ),
      ),
    );
  }
}

/// Shared result card used by both the discovery sheet and onboarding.
class DiscoveredServerTile extends StatelessWidget {
  const DiscoveredServerTile({
    super.key,
    required this.server,
    this.onTap,
    this.selected = false,
    this.trailing,
  });

  final DiscoveredServer server;
  final VoidCallback? onTap;
  final bool selected;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final chatModels = server.chatModels;
    return Material(
      color: selected
          ? scheme.primaryContainer.withValues(alpha: 0.55)
          : scheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: selected ? scheme.primary : scheme.outlineVariant,
              width: selected ? 2 : 1,
            ),
          ),
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              CircleAvatar(
                backgroundColor:
                    scheme.primary.withValues(alpha: selected ? 0.22 : 0.12),
                foregroundColor: scheme.primary,
                child: Icon(
                  server.source == 'local' || server.source == 'emulator'
                      ? Icons.devices_rounded
                      : Icons.dns_rounded,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            server.hostLabel,
                            style: theme.textTheme.titleSmall
                                ?.copyWith(fontWeight: FontWeight.w700),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: scheme.secondaryContainer,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            server.source == 'lan'
                                ? 'LAN'
                                : server.source == 'emulator'
                                    ? 'Emulator'
                                    : 'This device',
                            style: theme.textTheme.labelSmall
                                ?.copyWith(color: scheme.onSecondaryContainer),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      server.baseUrl,
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: scheme.onSurfaceVariant),
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 10,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (server.requiresAuth)
                          _MetaPill(
                            icon: Icons.lock_outline_rounded,
                            label: 'API key required',
                            color: scheme.tertiary,
                          )
                        else
                          _MetaPill(
                            icon: Icons.smart_toy_outlined,
                            label: chatModels.isEmpty
                                ? 'No chat models'
                                : '${chatModels.length} chat '
                                    '${chatModels.length == 1 ? 'model' : 'models'}',
                            color: scheme.primary,
                          ),
                        _MetaPill(
                          icon: Icons.bolt_rounded,
                          label: '${server.latencyMs} ms',
                          color: scheme.onSurfaceVariant,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              if (trailing != null) ...[
                const SizedBox(width: 4),
                trailing!,
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _MetaPill extends StatelessWidget {
  const _MetaPill({
    required this.icon,
    required this.label,
    required this.color,
  });

  final IconData icon;
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: color),
        const SizedBox(width: 3),
        Text(
          label,
          style: theme.textTheme.labelSmall?.copyWith(color: color),
        ),
      ],
    );
  }
}
