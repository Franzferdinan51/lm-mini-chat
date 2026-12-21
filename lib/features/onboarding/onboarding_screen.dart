import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../services/model_service.dart';
import '../../services/server_discovery.dart';
import '../../services/system_profiles.dart';
import '../../state/providers.dart';
import '../../widgets/server_discovery_sheet.dart';

/// First-run setup wizard: welcome → discover/choose server → pick a model →
/// pick an assistant profile. Also available from Settings as a replay.
class OnboardingScreen extends ConsumerStatefulWidget {
  const OnboardingScreen({super.key, this.replay = false});

  /// True when opened from Settings (finishing pops back instead of replacing
  /// the app's home screen).
  final bool replay;

  @override
  ConsumerState<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends ConsumerState<OnboardingScreen> {
  static const int _stepCount = 4;

  final _manualUrl = TextEditingController();
  final _apiKey = TextEditingController();
  bool _obscureKey = true;

  int _step = 0;
  bool _finishing = false;

  // Discovery state
  List<DiscoveredServer> _servers = const [];
  bool _scanning = false;
  bool _scanCompleted = false;
  int _scanDone = 0;
  int _scanTotal = 0;
  int _scanToken = 0;

  // Server selection state
  String? _selectedUrl;
  String? _appliedUrl;
  String? _appliedKey;
  String? _serverError;
  bool _applyingServer = false;

  // Model selection state
  String? _selectingModelId;

  @override
  void initState() {
    super.initState();
    final settings = ref.read(settingsProvider);
    _manualUrl.text =
        settings.baseUrl == kDefaultBaseUrl ? '' : settings.baseUrl;
    _apiKey.text = settings.apiKey ?? '';
    _selectedUrl =
        settings.baseUrl == kDefaultBaseUrl ? null : settings.baseUrl;
  }

  @override
  void dispose() {
    _scanToken++;
    _manualUrl.dispose();
    _apiKey.dispose();
    super.dispose();
  }

  void _goTo(int step) {
    if (_finishing) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _step = step.clamp(0, _stepCount - 1));
    if (step == 1 && !_scanCompleted && !_scanning) {
      unawaited(_scan());
    }
  }

  Future<void> _scan() async {
    final token = ++_scanToken;
    final apiKey = _apiKey.text.trim();
    setState(() {
      _scanning = true;
      _scanCompleted = false;
      _servers = const [];
      _scanDone = 0;
      _scanTotal = 0;
      _serverError = null;
    });
    try {
      final found = await ref.read(serverDiscoveryProvider).discover(
            apiKey: apiKey.isEmpty ? null : apiKey,
            onProgress: (done, total) {
              if (!mounted || token != _scanToken) return;
              if (done == total || done % 8 == 0) {
                setState(() {
                  _scanDone = done;
                  _scanTotal = total;
                });
              }
            },
            isCancelled: () => !mounted || token != _scanToken,
          );
      if (!mounted || token != _scanToken) return;
      setState(() {
        _scanning = false;
        _scanCompleted = true;
        _servers = found;
        if (found.length == 1 && _selectedUrl == null) {
          _selectedUrl = found.first.baseUrl;
          _manualUrl.text = found.first.baseUrl;
        }
      });
    } catch (e) {
      if (!mounted || token != _scanToken) return;
      setState(() {
        _scanning = false;
        _scanCompleted = true;
        _servers = const [];
      });
    }
  }

  void _selectDiscovered(DiscoveredServer server) {
    setState(() {
      _selectedUrl = server.baseUrl;
      _manualUrl.text = server.baseUrl;
      _serverError = null;
    });
  }

  Future<bool> _applyServer({bool force = false}) async {
    final normalized = normalizeServerUrl(_selectedUrl ?? _manualUrl.text);
    if (normalized == null) {
      setState(() {
        _serverError =
            'Enter a valid address, for example http://192.168.1.20:1234/v1';
      });
      return false;
    }
    final key = _apiKey.text.trim();
    if (!force && _appliedUrl == normalized && _appliedKey == key) {
      setState(() {
        _selectedUrl = normalized;
        _manualUrl.text = normalized;
        _serverError = null;
      });
      return true;
    }
    setState(() {
      _applyingServer = true;
      _serverError = null;
      _selectedUrl = normalized;
      _manualUrl.text = normalized;
    });
    try {
      await ref.read(settingsProvider.notifier).setServerConfig(
            baseUrl: normalized,
            apiKey: key.isEmpty ? null : key,
          );
      _appliedUrl = normalized;
      _appliedKey = key;
      // Trigger a fetch explicitly too: the settings listener only refetches
      // when the URL/key actually changed.
      unawaited(ref.read(serverModelsProvider.notifier).refresh());
      return true;
    } catch (e) {
      if (mounted) {
        setState(() => _serverError = 'Could not save the server: $e');
      }
      return false;
    } finally {
      if (mounted) setState(() => _applyingServer = false);
    }
  }

  Future<void> _useManualUrl() async {
    FocusManager.instance.primaryFocus?.unfocus();
    final normalized = normalizeServerUrl(_manualUrl.text);
    if (normalized == null) {
      setState(() {
        _serverError =
            'Enter a valid address, for example http://192.168.1.20:1234/v1';
      });
      return;
    }
    _selectedUrl = normalized;
    await _applyServer(force: true);
  }

  Future<void> _continueFromServer() async {
    if (_selectedUrl == null) return;
    final ok = await _applyServer();
    if (!ok || !mounted) return;
    _goTo(2);
  }

  Future<void> _selectModel(ServerModel model) async {
    if (_selectingModelId != null) return;
    setState(() => _selectingModelId = model.id);
    try {
      await ref.read(serverModelsProvider.notifier).select(model);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text('Could not select: $e')));
      }
    } finally {
      if (mounted) setState(() => _selectingModelId = null);
    }
  }

  Future<void> _finish({bool skip = false}) async {
    if (_finishing) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _finishing = true);
    try {
      if (!skip) {
        final models = ref.read(serverModelsProvider);
        final active = models.activeModel;
        if (active != null) {
          try {
            await ref.read(serverModelsProvider.notifier).select(active);
          } catch (_) {
            // Chat will retry loading the active model on send.
          }
        }
      }
      await ref.read(settingsProvider.notifier).setOnboardingComplete(true);
      if (!mounted) return;
      if (widget.replay) Navigator.of(context).maybePop();
    } finally {
      if (mounted) setState(() => _finishing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final settings = ref.watch(settingsProvider);
    final modelsState = ref.watch(serverModelsProvider);
    final profiles = ref.watch(systemProfilesProvider);

    return Scaffold(
      body: SafeArea(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => FocusManager.instance.primaryFocus?.unfocus(),
          child: Column(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: const EdgeInsets.fromLTRB(20, 10, 20, 12),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 620),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _OnboardingTopBar(
                            replay: widget.replay,
                            onClose: () => Navigator.of(context).maybePop(),
                          ),
                          const SizedBox(height: 14),
                          _StepProgress(step: _step, count: _stepCount),
                          const SizedBox(height: 16),
                          AnimatedSwitcher(
                            duration: const Duration(milliseconds: 180),
                            child: KeyedSubtree(
                              key: ValueKey<int>(_step),
                              child: _buildStepBody(
                                theme: theme,
                                scheme: scheme,
                                settings: settings,
                                modelsState: modelsState,
                                profiles: profiles,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              // Keep navigation pinned so long model lists can scroll under it.
              DecoratedBox(
                decoration: BoxDecoration(
                  color: scheme.surface.withValues(alpha: 0.92),
                  border: Border(
                    top: BorderSide(
                      color: scheme.outlineVariant.withValues(alpha: 0.5),
                    ),
                  ),
                ),
                child: SafeArea(
                  top: false,
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 620),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(20, 8, 20, 10),
                        child: _buildActions(),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStepBody({
    required ThemeData theme,
    required ColorScheme scheme,
    required SettingsState settings,
    required ServerModelsState modelsState,
    required SystemProfilesState profiles,
  }) {
    switch (_step) {
      case 0:
        return _buildWelcome(theme, scheme);
      case 1:
        return _buildServerStep(theme, scheme);
      case 2:
        return _buildModelStep(theme, scheme, settings, modelsState);
      default:
        return _buildProfileStep(
            theme, scheme, settings, modelsState, profiles);
    }
  }

  Widget _buildWelcome(ThemeData theme, ColorScheme scheme) {
    final bullets = <(IconData, String, String)>[
      (
        Icons.wifi_find_rounded,
        'Discover your server',
        'Scan this device and local network for LM Studio or another '
            'OpenAI-compatible server — no typing IPs required.',
      ),
      (
        Icons.smart_toy_outlined,
        'Pick a model',
        'Choose from the models the server already has. The app never '
            'downloads model files.',
      ),
      (
        Icons.auto_awesome_rounded,
        'Make it yours',
        'Start with the built-in DuckBot assistant; add profiles, '
            'connectors and memory whenever you like.',
      ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Center(
          child: Container(
            width: 76,
            height: 76,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [scheme.primary, scheme.tertiary],
              ),
              borderRadius: BorderRadius.circular(24),
              boxShadow: [
                BoxShadow(
                  color: scheme.primary.withValues(alpha: 0.3),
                  blurRadius: 22,
                  offset: const Offset(0, 10),
                ),
              ],
            ),
            child: const Icon(
              Icons.chat_bubble_rounded,
              color: Colors.white,
              size: 38,
            ),
          ),
        ),
        const SizedBox(height: 18),
        Text(
          'Welcome to LM Mini Chat',
          textAlign: TextAlign.center,
          style: theme.textTheme.headlineSmall
              ?.copyWith(fontWeight: FontWeight.w800),
        ),
        const SizedBox(height: 6),
        Text(
          'Private chat with the models on your own server. A quick setup '
          'gets you to your first reply in about a minute.',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium
              ?.copyWith(color: scheme.onSurfaceVariant, height: 1.4),
        ),
        const SizedBox(height: 20),
        for (final bullet in bullets)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: scheme.primaryContainer,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    bullet.$1,
                    size: 20,
                    color: scheme.onPrimaryContainer,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        bullet.$2,
                        style: theme.textTheme.titleSmall
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        bullet.$3,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                          height: 1.35,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: 4),
        Text(
          'No cloud account, no telemetry. The only server this app contacts '
          'is the one you choose.',
          style: theme.textTheme.labelSmall
              ?.copyWith(color: scheme.onSurfaceVariant),
        ),
      ],
    );
  }

  Widget _buildServerStep(ThemeData theme, ColorScheme scheme) {
    final keySelected = _selectedUrl != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _StepHeading(
          icon: Icons.dns_rounded,
          title: 'Connect your server',
          subtitle: 'We’ll look for LM Studio on this network. You can scan '
              'again or enter an address manually.',
        ),
        const SizedBox(height: 12),
        if (_scanning)
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerLow,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: scheme.outlineVariant),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.2,
                        color: scheme.primary,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Scanning for servers…',
                        style: theme.textTheme.titleSmall
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                LinearProgressIndicator(
                  value: _scanTotal > 0 ? _scanDone / _scanTotal : null,
                  borderRadius: BorderRadius.circular(4),
                ),
                const SizedBox(height: 8),
                Text(
                  _scanTotal > 0
                      ? 'Probing local addresses… $_scanDone / $_scanTotal'
                      : 'Checking this device, then your Wi-Fi network '
                          '(ports 1234 and 11434).',
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
        if (_servers.isNotEmpty) ...[
          Row(
            children: [
              Expanded(
                child: Text(
                  'Found on your network',
                  style: theme.textTheme.titleSmall
                      ?.copyWith(fontWeight: FontWeight.w700),
                ),
              ),
              TextButton.icon(
                onPressed: _scanning || _applyingServer ? null : _scan,
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('Scan again'),
              ),
            ],
          ),
          const SizedBox(height: 4),
          for (final server in _servers)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: DiscoveredServerTile(
                server: server,
                selected: _selectedUrl == server.baseUrl,
                onTap: () => _selectDiscovered(server),
                trailing: Icon(
                  _selectedUrl == server.baseUrl
                      ? Icons.check_circle_rounded
                      : Icons.chevron_right_rounded,
                  color: _selectedUrl == server.baseUrl
                      ? scheme.primary
                      : scheme.onSurfaceVariant,
                ),
              ),
            ),
          if (_scanning)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                'Still scanning for more…',
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
        ] else if (_scanCompleted && !_scanning) ...[
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerLow,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: scheme.outlineVariant),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.wifi_off_rounded,
                        color: scheme.onSurfaceVariant),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'No server found yet',
                        style: theme.textTheme.titleSmall
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  'Make sure LM Studio is running with “Start Server” enabled, '
                  'and this device is on the same Wi-Fi. On iPhone/iPad, allow '
                  'Local Network access when asked.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                    height: 1.35,
                  ),
                ),
                const SizedBox(height: 10),
                FilledButton.tonalIcon(
                  onPressed: _scan,
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('Scan again'),
                ),
              ],
            ),
          ),
        ] else if (!_scanning && !_scanCompleted) ...[
          OutlinedButton.icon(
            onPressed: _scan,
            icon: const Icon(Icons.wifi_find_rounded),
            label: const Text('Scan network'),
          ),
        ],
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerLow,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: scheme.outlineVariant),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Or enter the address',
                style: theme.textTheme.titleSmall
                    ?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _manualUrl,
                keyboardType: TextInputType.url,
                textInputAction: TextInputAction.done,
                autocorrect: false,
                onChanged: (_) {
                  if (_serverError != null) setState(() => _serverError = null);
                },
                onSubmitted: (_) => _useManualUrl(),
                decoration: InputDecoration(
                  labelText: 'Server URL',
                  hintText: 'http://192.168.1.20:1234/v1',
                  errorText: _serverError,
                  prefixIcon: const Icon(Icons.link_rounded),
                  helperText: 'Missing /v1 is added automatically.',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _apiKey,
                obscureText: _obscureKey,
                autocorrect: false,
                textInputAction: TextInputAction.done,
                decoration: InputDecoration(
                  labelText: 'API key (optional)',
                  prefixIcon: const Icon(Icons.key_rounded),
                  helperText: 'Only if your server requires one.',
                  suffixIcon: IconButton(
                    tooltip: _obscureKey ? 'Show API key' : 'Hide API key',
                    onPressed: () => setState(() => _obscureKey = !_obscureKey),
                    icon: Icon(
                      _obscureKey
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  FilledButton.tonalIcon(
                    onPressed: _applyingServer ? null : _useManualUrl,
                    icon: _applyingServer
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.check_rounded, size: 18),
                    label: const Text('Use this URL'),
                  ),
                  if (keySelected) ...[
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Selected: ${Uri.parse(_selectedUrl!).host}',
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall
                            ?.copyWith(color: scheme.primary),
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildModelStep(
    ThemeData theme,
    ColorScheme scheme,
    SettingsState settings,
    ServerModelsState modelsState,
  ) {
    // Embedding models can't hold a conversation; keep them out of onboarding.
    final models = modelsState.models
        .where((m) => !m.id.toLowerCase().contains('embed'))
        .toList(growable: false);
    final activeId = modelsState.activeModelId;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _StepHeading(
          icon: Icons.smart_toy_rounded,
          title: 'Pick a model',
          subtitle: 'Models already available on ${settings.baseUrl}. '
              'You can switch any time from the chat screen.',
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: Text(
                modelsState.isLoading
                    ? 'Loading models…'
                    : models.isEmpty
                        ? 'Available models'
                        : '${models.length} ${models.length == 1 ? 'model' : 'models'}',
                style: theme.textTheme.titleSmall
                    ?.copyWith(fontWeight: FontWeight.w700),
              ),
            ),
            TextButton.icon(
              onPressed: modelsState.isLoading
                  ? null
                  : () => ref.read(serverModelsProvider.notifier).refresh(),
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('Refresh'),
            ),
          ],
        ),
        const SizedBox(height: 4),
        if (modelsState.isLoading && models.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 18),
            child: Column(
              children: [
                const CircularProgressIndicator(),
                const SizedBox(height: 10),
                Text(
                  'Fetching the model list from the server…',
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ],
            ),
          )
        else ...[
          if (modelsState.error != null && !modelsState.isLoading)
            Container(
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: scheme.errorContainer,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.error_outline_rounded,
                      color: scheme.onErrorContainer),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Could not load models: ${modelsState.error}\n'
                      'Check the server is running, or go back to adjust the '
                      'address. You can also continue and pick a model later.',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onErrorContainer,
                        height: 1.35,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          if (models.isEmpty &&
              !modelsState.isLoading &&
              modelsState.error == null)
            Container(
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerLow,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: scheme.outlineVariant),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'No chat models reported',
                    style: theme.textTheme.titleSmall
                        ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'The server answered but has no chat models yet. Load one '
                    'in LM Studio, then tap Refresh — or continue and choose '
                    'later from the Models tab.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                      height: 1.35,
                    ),
                  ),
                ],
              ),
            ),
          for (final model in models)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: _ModelChoiceTile(
                model: model,
                selected: model.id == activeId,
                busy: _selectingModelId == model.id,
                loaded: modelsState.isModelLoaded(model.id),
                onTap: () => _selectModel(model),
              ),
            ),
        ],
      ],
    );
  }

  Widget _buildProfileStep(
    ThemeData theme,
    ColorScheme scheme,
    SettingsState settings,
    ServerModelsState modelsState,
    SystemProfilesState profiles,
  ) {
    final activeModel = modelsState.activeModel;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _StepHeading(
          icon: Icons.auto_awesome_rounded,
          title: 'Choose your assistant',
          subtitle: 'Profiles are system prompts. DuckBot is the clean '
              'default; add your own later from the chat screen.',
        ),
        const SizedBox(height: 12),
        for (final profile in profiles.profiles)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Material(
              color: profile.id == profiles.activeId
                  ? scheme.primaryContainer.withValues(alpha: 0.55)
                  : scheme.surfaceContainerLow,
              borderRadius: BorderRadius.circular(16),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () async {
                  await ref
                      .read(systemProfilesProvider.notifier)
                      .setActive(profile.id);
                },
                child: Container(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: profile.id == profiles.activeId
                          ? scheme.primary
                          : scheme.outlineVariant,
                      width: profile.id == profiles.activeId ? 2 : 1,
                    ),
                  ),
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      CircleAvatar(
                        backgroundColor: scheme.primary.withValues(alpha: 0.14),
                        foregroundColor: scheme.primary,
                        child: Icon(
                          profile.builtIn
                              ? Icons.smart_toy_rounded
                              : Icons.person_outline_rounded,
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
                                    profile.name,
                                    style: theme.textTheme.titleSmall?.copyWith(
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                                if (profile.builtIn)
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
                                      'Built-in',
                                      style:
                                          theme.textTheme.labelSmall?.copyWith(
                                        color: scheme.onSecondaryContainer,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text(
                              profile.prompt,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                                height: 1.3,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 6),
                      Icon(
                        profile.id == profiles.activeId
                            ? Icons.check_circle_rounded
                            : Icons.radio_button_unchecked_rounded,
                        color: profile.id == profiles.activeId
                            ? scheme.primary
                            : scheme.onSurfaceVariant,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerLow,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: scheme.outlineVariant),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'You’re all set',
                style: theme.textTheme.titleSmall
                    ?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              _SummaryRow(label: 'Server', value: settings.baseUrl),
              _SummaryRow(
                label: 'Model',
                value: activeModel?.id ?? 'None selected yet',
              ),
              _SummaryRow(
                label: 'Assistant',
                value: profiles.active.name,
              ),
              const SizedBox(height: 6),
              Text(
                'You can change any of this later in Settings. Memory, tools '
                'and connectors are ready when you are.',
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant, height: 1.35),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildActions() {
    final busy = _finishing || _applyingServer;
    switch (_step) {
      case 0:
        return Row(
          children: [
            TextButton(
              onPressed: _finishing ? null : () => _finish(skip: true),
              child: const Text('Skip setup'),
            ),
            const Spacer(),
            FilledButton.icon(
              onPressed: () => _goTo(1),
              icon: const Icon(Icons.arrow_forward_rounded),
              label: const Text('Get started'),
            ),
          ],
        );
      case 1:
        return Row(
          children: [
            TextButton(
              onPressed: busy ? null : () => _goTo(0),
              child: const Text('Back'),
            ),
            const Spacer(),
            FilledButton(
              onPressed:
                  _selectedUrl == null || busy ? null : _continueFromServer,
              child: _applyingServer
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Continue'),
            ),
          ],
        );
      case 2:
        return Row(
          children: [
            TextButton(
              onPressed: busy ? null : () => _goTo(1),
              child: const Text('Back'),
            ),
            const Spacer(),
            FilledButton(
              onPressed: busy ? null : () => _goTo(3),
              child: const Text('Continue'),
            ),
          ],
        );
      default:
        return Row(
          children: [
            TextButton(
              onPressed: busy ? null : () => _goTo(2),
              child: const Text('Back'),
            ),
            const Spacer(),
            FilledButton.icon(
              onPressed: busy ? null : () => _finish(),
              icon: _finishing
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.check_rounded),
              label: Text(widget.replay ? 'Done' : 'Start chatting'),
            ),
          ],
        );
    }
  }
}

class _OnboardingTopBar extends StatelessWidget {
  const _OnboardingTopBar({required this.replay, required this.onClose});

  final bool replay;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Row(
      children: [
        Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: scheme.primaryContainer,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(
            Icons.chat_bubble_rounded,
            color: scheme.onPrimaryContainer,
            size: 20,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'LM Mini Chat',
                style: theme.textTheme.titleMedium
                    ?.copyWith(fontWeight: FontWeight.w800),
              ),
              Text(
                replay ? 'Setup wizard' : 'First-time setup',
                style: theme.textTheme.labelSmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
        if (replay)
          IconButton(
            tooltip: 'Close setup',
            onPressed: onClose,
            icon: const Icon(Icons.close_rounded),
          ),
      ],
    );
  }
}

class _StepProgress extends StatelessWidget {
  const _StepProgress({required this.step, required this.count});

  final int step;
  final int count;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        for (var i = 0; i < count; i++)
          Expanded(
            child: Container(
              height: 4,
              margin: EdgeInsets.only(right: i == count - 1 ? 0 : 6),
              decoration: BoxDecoration(
                color: i <= step
                    ? scheme.primary
                    : scheme.outlineVariant.withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(4),
              ),
            ),
          ),
      ],
    );
  }
}

class _StepHeading extends StatelessWidget {
  const _StepHeading({
    required this.icon,
    required this.title,
    required this.subtitle,
  });

  final IconData icon;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: scheme.primaryContainer,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(icon, color: scheme.onPrimaryContainer, size: 21),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: theme.textTheme.titleLarge
                    ?.copyWith(fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 3),
              Text(
                subtitle,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                  height: 1.35,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _ModelChoiceTile extends StatelessWidget {
  const _ModelChoiceTile({
    required this.model,
    required this.selected,
    required this.busy,
    required this.loaded,
    required this.onTap,
  });

  final ServerModel model;
  final bool selected;
  final bool busy;
  final bool loaded;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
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
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          child: Row(
            children: [
              CircleAvatar(
                backgroundColor: scheme.primary.withValues(alpha: 0.14),
                foregroundColor: scheme.primary,
                child: const Icon(Icons.memory_rounded, size: 20),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      model.id,
                      style: theme.textTheme.titleSmall
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      loaded
                          ? 'Loaded on the server'
                          : model.ownedBy?.trim().isNotEmpty == true
                              ? 'by ${model.ownedBy}'
                              : 'Available on the server',
                      style: theme.textTheme.labelSmall
                          ?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (busy)
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else
                Icon(
                  selected
                      ? Icons.check_circle_rounded
                      : Icons.radio_button_unchecked_rounded,
                  color: selected ? scheme.primary : scheme.onSurfaceVariant,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SummaryRow extends StatelessWidget {
  const _SummaryRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 76,
            child: Text(
              label,
              style: theme.textTheme.labelMedium
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: theme.textTheme.bodySmall
                  ?.copyWith(fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }
}
