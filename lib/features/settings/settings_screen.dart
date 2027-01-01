import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:share_plus/share_plus.dart';

import '../../services/assistant_memory.dart';
import '../../services/chat_backup.dart';
import '../../services/inference_engine.dart';
import '../../services/server_profiles.dart';
import '../../services/web_search_service.dart';
import '../../state/providers.dart';
import '../../widgets/memory_sheet.dart';
import '../../widgets/moa_presets_sheet.dart';
import '../../widgets/notebook_sheet.dart';
import '../../widgets/routine_sheet.dart';
import '../../widgets/server_discovery_sheet.dart';
import '../connectors/connectors_screen.dart';
import '../onboarding/onboarding_screen.dart';
import '../plugins/plugins_screen.dart';

/// Settings: server endpoint + API key, a connection test, generation
/// parameters, and theme. Everything is stored on-device (secure storage);
/// the only network traffic these values ever cause is to the endpoint
/// itself.
class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  late final TextEditingController _baseUrl;
  late final TextEditingController _apiKey;
  late final TextEditingController _searxngUrl;
  late final TextEditingController _tavilyKey;
  late final TextEditingController _braveKey;

  bool _urlTouched = false;
  bool _keyTouched = false;
  bool _searxngTouched = false;
  bool _tavilyTouched = false;
  bool _braveTouched = false;
  bool _obscureKey = true;
  bool _obscureTavily = true;
  bool _obscureBrave = true;

  bool _testing = false;
  bool? _testOk;
  int? _testLatencyMs;
  int? _testModelCount;

  Timer? _urlDebounce;
  Timer? _keyDebounce;
  Timer? _searxngDebounce;
  Timer? _tavilyDebounce;
  Timer? _braveDebounce;

  @override
  void initState() {
    super.initState();
    final settings = ref.read(settingsProvider);
    _baseUrl = TextEditingController(text: settings.baseUrl);
    _apiKey = TextEditingController(text: settings.apiKey ?? '');
    _searxngUrl = TextEditingController(text: settings.searxngUrl);
    _tavilyKey = TextEditingController(text: settings.tavilyApiKey ?? '');
    _braveKey = TextEditingController(text: settings.braveApiKey ?? '');
  }

  @override
  void dispose() {
    // Cancel only: mutating providers during dispose would notify listeners
    // of an element that is already unmounting. The 450 ms debounce lands
    // well before the app closes in practice, and the Settings tab lives in
    // an IndexedStack so tab switches never dispose this state.
    _urlDebounce?.cancel();
    _keyDebounce?.cancel();
    _searxngDebounce?.cancel();
    _tavilyDebounce?.cancel();
    _braveDebounce?.cancel();
    _baseUrl.dispose();
    _apiKey.dispose();
    _searxngUrl.dispose();
    _tavilyKey.dispose();
    _braveKey.dispose();
    super.dispose();
  }

  static bool _isValidUrl(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return false;
    final uri = Uri.tryParse(trimmed);
    return uri != null &&
        uri.hasScheme &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty;
  }

  void _onUrlChanged(String value) {
    _urlTouched = true;
    setState(() {});
    _urlDebounce?.cancel();
    final valid = _isValidUrl(value);
    if (!valid) return;
    final save = value.trim();
    _urlDebounce = Timer(const Duration(milliseconds: 450), () {
      ref.read(settingsProvider.notifier).setBaseUrl(save);
    });
  }

  void _onKeyChanged(String value) {
    _keyTouched = true;
    _keyDebounce?.cancel();
    _keyDebounce = Timer(const Duration(milliseconds: 450), () {
      ref.read(settingsProvider.notifier).setApiKey(value.trim());
    });
  }

  Future<void> _openMemory() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => const MemorySheet(),
    );
  }

  Future<void> _openNotebook({int initialTab = 0}) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => NotebookSheet(initialTab: initialTab),
    );
  }

  Future<void> _openRoutines() async {
    _dismissKeyboard();
    await showRoutineSheet(context);
  }

  Future<void> _openConnectors() async {
    _dismissKeyboard();
    await Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => const ConnectorsScreen()));
  }

  Future<void> _openPlugins() async {
    _dismissKeyboard();
    await Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => const PluginsScreen()));
  }

  Future<void> _openOnboarding() async {
    _dismissKeyboard();
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => const OnboardingScreen(replay: true),
      ),
    );
    if (!mounted) return;
    final settings = ref.read(settingsProvider);
    setState(() {
      _urlTouched = false;
      _keyTouched = false;
      _baseUrl.text = settings.baseUrl;
      _apiKey.text = settings.apiKey ?? '';
      _testOk = null;
      _testLatencyMs = null;
      _testModelCount = null;
    });
  }

  Future<void> _discoverServers() async {
    _dismissKeyboard();
    final typedKey = _apiKey.text.trim();
    final picked = await showServerDiscoverySheet(
      context,
      apiKey: typedKey.isEmpty ? null : typedKey,
    );
    if (picked == null || !mounted) return;
    _baseUrl.text = picked.baseUrl;
    _urlTouched = true;
    setState(() {
      _testOk = null;
      _testLatencyMs = null;
      _testModelCount = null;
    });
    await _flushUrl();
    if (!mounted) return;
    if (picked.requiresAuth && _apiKey.text.trim().isEmpty) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(
            content: Text(
              'Server found, but it needs an API key. Enter it below, then '
              'tap Test connection.',
            ),
          ),
        );
      return;
    }
    await _testConnection();
  }

  /// F10: open the whole-history backup sheet (export / import).
  Future<void> _showBackup() async {
    _dismissKeyboard();
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => const _BackupSheet(),
    );
  }

  /// F4: open the saved-servers management sheet.
  Future<void> _showServerProfiles() async {
    _dismissKeyboard();
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => const _ServerProfilesSheet(),
    );
    if (!mounted) return;
    // Switching profiles in the sheet changes the endpoint fields.
    setState(() {
      _urlTouched = false;
      _keyTouched = false;
    });
  }

  Future<void> _flushUrl() async {
    _urlDebounce?.cancel();
    if (!_isValidUrl(_baseUrl.text)) return;
    await ref.read(settingsProvider.notifier).setBaseUrl(_baseUrl.text);
  }

  Future<void> _flushKey() async {
    _keyDebounce?.cancel();
    await ref.read(settingsProvider.notifier).setApiKey(_apiKey.text);
  }

  void _onSearxngChanged(String value) {
    _searxngTouched = true;
    setState(() {});
    _searxngDebounce?.cancel();
    if (value.trim().isNotEmpty && !_isValidUrl(value)) return;
    _searxngDebounce = Timer(const Duration(milliseconds: 450), () {
      ref.read(settingsProvider.notifier).setSearxngUrl(value);
    });
  }

  void _onTavilyChanged(String value) {
    _tavilyTouched = true;
    _tavilyDebounce?.cancel();
    _tavilyDebounce = Timer(const Duration(milliseconds: 450), () {
      ref.read(settingsProvider.notifier).setTavilyApiKey(value);
    });
  }

  void _onBraveChanged(String value) {
    _braveTouched = true;
    _braveDebounce?.cancel();
    _braveDebounce = Timer(const Duration(milliseconds: 450), () {
      ref.read(settingsProvider.notifier).setBraveApiKey(value);
    });
  }

  Future<void> _flushSearchKeys() async {
    _searxngDebounce?.cancel();
    _tavilyDebounce?.cancel();
    _braveDebounce?.cancel();
    final controller = ref.read(settingsProvider.notifier);
    if (_searxngTouched &&
        (_searxngUrl.text.trim().isEmpty || _isValidUrl(_searxngUrl.text))) {
      await controller.setSearxngUrl(_searxngUrl.text);
    }
    if (_tavilyTouched) await controller.setTavilyApiKey(_tavilyKey.text);
    if (_braveTouched) await controller.setBraveApiKey(_braveKey.text);
  }

  void _dismissKeyboard() {
    FocusManager.instance.primaryFocus?.unfocus();
  }

  Future<void> _testConnection() async {
    _dismissKeyboard();
    if (!_isValidUrl(_baseUrl.text)) {
      setState(() => _testOk = false);
      return;
    }
    setState(() {
      _testing = true;
      _testOk = null;
      _testLatencyMs = null;
      _testModelCount = null;
    });
    // Save the field values first: the test and the model refresh that
    // follows must both run against the same configuration — otherwise a
    // successful test of a new endpoint would refresh the model list from
    // the previously saved one.
    await _flushUrl();
    await _flushKey();
    final settings = ref.read(settingsProvider);
    final stopwatch = Stopwatch()..start();
    final ok = await ref
        .read(modelServiceProvider)
        .ping(baseUrl: settings.baseUrl, apiKey: settings.apiKey);
    stopwatch.stop();
    if (!mounted) return;
    var modelCount = 0;
    if (ok) {
      // A working endpoint deserves a fresh model list.
      await ref.read(serverModelsProvider.notifier).refresh();
      if (!mounted) return;
      modelCount = ref.read(serverModelsProvider).models.length;
    }
    setState(() {
      _testing = false;
      _testOk = ok;
      _testLatencyMs = stopwatch.elapsedMilliseconds;
      _testModelCount = ok ? modelCount : null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);

    // Seed the text fields once stored values arrive, without clobbering
    // anything the user is already typing.
    ref.listen(settingsProvider, (_, next) {
      if (!_urlTouched && _baseUrl.text != next.baseUrl) {
        _baseUrl.text = next.baseUrl;
      }
      final key = next.apiKey ?? '';
      if (!_keyTouched && _apiKey.text != key) _apiKey.text = key;
      if (!_searxngTouched && _searxngUrl.text != next.searxngUrl) {
        _searxngUrl.text = next.searxngUrl;
      }
      final tavily = next.tavilyApiKey ?? '';
      if (!_tavilyTouched && _tavilyKey.text != tavily) {
        _tavilyKey.text = tavily;
      }
      final brave = next.braveApiKey ?? '';
      if (!_braveTouched && _braveKey.text != brave) {
        _braveKey.text = brave;
      }
    });

    final params = settings.params;
    final controller = ref.read(settingsProvider.notifier);
    final scheme = Theme.of(context).colorScheme;
    final urlInvalid = _urlTouched && !_isValidUrl(_baseUrl.text);
    final isDefaultParams =
        params.temperature == 0.7 &&
        params.topP == 0.95 &&
        params.topK == 40 &&
        params.maxTokens == 2048;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Settings'),
        actions: [
          // F4: saved server profiles live behind this app-bar action so
          // the settings list layout stays exactly as it was.
          IconButton(
            icon: const Icon(Icons.bookmark_rounded),
            tooltip: 'Saved servers',
            onPressed: _showServerProfiles,
          ),
          IconButton(
            icon: const Icon(Icons.import_export_rounded),
            tooltip: 'Backup & restore',
            onPressed: _showBackup,
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _dismissKeyboard,
        child: ListView(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
          children: [
            _SettingsHero(scheme: scheme),
            const SizedBox(height: 16),
            _SectionCard(
              accent: scheme.primary,
              icon: Icons.dns_rounded,
              title: 'Server',
              subtitle: 'The only server this app ever contacts.',
              children: [
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    Icons.auto_awesome_rounded,
                    color: scheme.primary,
                  ),
                  title: const Text('Setup wizard'),
                  subtitle: const Text(
                    'Find a server, pick a model and choose your assistant',
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: _openOnboarding,
                ),
                Divider(height: 18, color: scheme.outlineVariant),
                TextField(
                  controller: _baseUrl,
                  keyboardType: TextInputType.url,
                  textInputAction: TextInputAction.done,
                  autocorrect: false,
                  onChanged: _onUrlChanged,
                  onSubmitted: (_) {
                    _flushUrl();
                    _dismissKeyboard();
                  },
                  onEditingComplete: _flushUrl,
                  decoration: InputDecoration(
                    labelText: 'Endpoint URL',
                    floatingLabelBehavior: FloatingLabelBehavior.always,
                    contentPadding: const EdgeInsets.fromLTRB(16, 22, 16, 12),
                    hintText: kDefaultBaseUrl,
                    errorText: urlInvalid
                        ? 'Enter a valid http:// or https:// URL'
                        : null,
                    helperText:
                        'Your LM Studio / LM Link / LocalAI base URL, '
                        'including /v1.',
                    helperMaxLines: 2,
                    prefixIcon: const Icon(Icons.link_rounded),
                  ),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: _apiKey,
                  obscureText: _obscureKey,
                  textInputAction: TextInputAction.done,
                  autocorrect: false,
                  onChanged: _onKeyChanged,
                  onSubmitted: (_) {
                    _flushKey();
                    _dismissKeyboard();
                  },
                  onEditingComplete: _flushKey,
                  decoration: InputDecoration(
                    labelText: 'API key (optional)',
                    floatingLabelBehavior: FloatingLabelBehavior.always,
                    contentPadding: const EdgeInsets.fromLTRB(16, 22, 16, 12),
                    helperText:
                        'Only if your server requires one. Stored in the '
                        'device secure store, never sent anywhere else.',
                    helperMaxLines: 2,
                    prefixIcon: const Icon(Icons.key_rounded),
                    suffixIcon: IconButton(
                      icon: Icon(
                        _obscureKey
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                      ),
                      tooltip: _obscureKey ? 'Show API key' : 'Hide API key',
                      onPressed: () =>
                          setState(() => _obscureKey = !_obscureKey),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 12,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
                      onPressed: _testing ? null : _discoverServers,
                      icon: const Icon(Icons.wifi_find_rounded),
                      label: const Text('Discover server'),
                    ),
                    FilledButton.icon(
                      onPressed: _testing ? null : _testConnection,
                      icon: _testing
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.network_check_rounded),
                      label: const Text('Test connection'),
                    ),
                    if (_testOk != null)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: _testOk!
                              ? Theme.of(context).colorScheme.primaryContainer
                              : Theme.of(context).colorScheme.errorContainer,
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              _testOk!
                                  ? Icons.check_circle_rounded
                                  : Icons.error_rounded,
                              size: 16,
                              color: _testOk!
                                  ? Theme.of(context)
                                        .colorScheme
                                        .onPrimaryContainer
                                  : Theme.of(context)
                                        .colorScheme
                                        .onErrorContainer,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              _testOk!
                                  ? 'Reachable${_testLatencyMs != null ? ' · ${_testLatencyMs} ms' : ''}${_testModelCount != null ? ' · $_testModelCount models' : ''}'
                                  : 'Unreachable',
                              style: Theme.of(context).textTheme.labelMedium,
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  value: settings.fallbackEnabled,
                  onChanged: (value) => controller.setFallbackEnabled(value),
                  title: const Text('Fallback servers'),
                  subtitle: const Text(
                    'If the active server fails before replying, retry the same '
                    'model on your other saved servers in order.',
                  ),
                ),
                Text(
                  'Changes are saved automatically on this device.',
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            _SectionCard(
              accent: scheme.primary,
              icon: Icons.extension_rounded,
              title: 'Connectors & plugins',
              subtitle: 'Give your model tools and app integrations.',
              children: [
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.hub_rounded, color: scheme.primary),
                  title: const Text('Connectors'),
                  subtitle: const Text(
                    'Browse popular MCP connectors, sign in with OAuth, or add '
                    'a custom server.',
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: _openConnectors,
                ),
                Divider(height: 18, color: scheme.outlineVariant),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.extension_rounded, color: scheme.primary),
                  title: const Text('Plugins · Hermes Market'),
                  subtitle: const Text(
                    'Install pinned skill and connector bundles from the '
                    'Hermes plugin catalog.',
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: _openPlugins,
                ),
              ],
            ),
            const SizedBox(height: 16),
            _SectionCard(
              accent: scheme.secondary,
              icon: Icons.auto_awesome_rounded,
              title: 'Assistant tools',
              subtitle: 'Built-in helpers added to every chat automatically.',
              children: [
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  value: settings.genUiEnabled,
                  onChanged: (value) => controller.setGenUiEnabled(value),
                  title: const Text('GenUI cards'),
                  subtitle: const Text(
                    'Let the model render interactive cards and dashboards '
                    'in its replies. On by default.',
                  ),
                ),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  value: settings.timeToolEnabled,
                  onChanged: (value) => controller.setTimeToolEnabled(value),
                  title: const Text('Time tool'),
                  subtitle: const Text(
                    'Give the model the device current date and time. '
                    'On by default.',
                  ),
                ),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  value: settings.memoryEnabled,
                  onChanged: (value) => controller.setMemoryEnabled(value),
                  title: const Text('Persistent memory'),
                  subtitle: const Text(
                    'Remember durable facts across chats and let the model '
                    'update them. Incognito chats always skip memory.',
                  ),
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.psychology_alt_outlined),
                  title: const Text('Memory & user profile'),
                  subtitle: Text(
                    '${ref.watch(assistantMemoryProvider).memory.trim().length}/$memoryCharLimit '
                    'memory · '
                    '${ref.watch(assistantMemoryProvider).userProfile.trim().length}/$userProfileCharLimit '
                    'profile',
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: _openMemory,
                ),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  value: settings.notebookEnabled,
                  onChanged: (value) => controller.setNotebookEnabled(value),
                  title: const Text('Notes, reminders & skills'),
                  subtitle: const Text(
                    'Let the model save daily notes, keep reminders, and load '
                    'personal skills from this device. Incognito chats always '
                    'skip them.',
                  ),
                ),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  value: settings.delegationEnabled,
                  onChanged: (value) => controller.setDelegationEnabled(value),
                  title: const Text('Subagent delegation'),
                  subtitle: const Text(
                    'Let the model hand a focused subtask to a fresh isolated '
                    'model and use its report. The child cannot see this chat '
                    'or run connector tools.',
                  ),
                ),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  value: settings.contextCompaction,
                  onChanged: (value) => controller.setContextCompaction(value),
                  title: const Text('Automatic context compaction'),
                  subtitle: const Text(
                    'Near the context budget, summarize older turns with the '
                    'model instead of only dropping them. /compact still works '
                    'anytime.',
                  ),
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.schedule_rounded),
                  title: const Text('Scheduled routines'),
                  subtitle: const Text(
                    'Run repeating prompts while the app is open; results are '
                    'saved to History.',
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: _openRoutines,
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.groups_rounded),
                  title: const Text('Mixture of Agents'),
                  subtitle: Text(
                    settings.moaActivePresetId == null
                        ? 'Off — create presets that consult 1–4 models in '
                            'parallel, then synthesize. /moa runs once.'
                        : 'Active preset for all turns (tap to change or '
                            'turn off). /moa runs once.',
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => MoaPresetsSheet.show(context),
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.psychology_outlined),
                  title: const Text('Learning review nudges'),
                  subtitle: const Text(
                    'After tool-heavy work, propose memory and skill updates '
                    'you approve. /refine runs a review right now.',
                  ),
                  trailing: DropdownButton<int>(
                    value: settings.learningReviewInterval,
                    underline: const SizedBox.shrink(),
                    items: const [
                      DropdownMenuItem(value: 0, child: Text('Off')),
                      DropdownMenuItem(value: 5, child: Text('5 turns')),
                      DropdownMenuItem(value: 8, child: Text('8 turns')),
                      DropdownMenuItem(value: 15, child: Text('15 turns')),
                    ],
                    onChanged: (v) {
                      if (v != null) {
                        controller.setLearningReviewInterval(v);
                      }
                    },
                  ),
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.edit_note_rounded),
                  title: const Text('Notebook, reminders & skills'),
                  subtitle: const Text(
                    'Write Markdown daily notes, manage reminders, and edit '
                    'on-demand skills.',
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => _openNotebook(),
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.checklist_rounded),
                  title: const Text('Reminders'),
                  subtitle: const Text(
                    'Check off tasks, snooze 15 minutes, and see due reminders.',
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => _openNotebook(initialTab: 1),
                ),
                const SizedBox(height: 8),
                Text(
                  'Tool call limit',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                const SizedBox(height: 4),
                Text(
                  'How many tool rounds one reply may run before it must '
                  'answer. 0 means Unlimited.',
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(color: scheme.onSurfaceVariant),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final limit in const [3, 10, 25, 0])
                      ChoiceChip(
                        label: Text(limit == 0 ? 'Unlimited' : '$limit'),
                        selected: settings.toolCallLimit == limit,
                        onSelected: (_) => controller.setToolCallLimit(limit),
                      ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 16),
            _SectionCard(
              accent: scheme.tertiary,
              icon: Icons.lock_rounded,
              title: 'Privacy',
              subtitle: 'Keep the app behind Face ID, fingerprint or PIN.',
              children: [
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  value: settings.appLockEnabled,
                  onChanged: (value) => controller.setAppLockEnabled(value),
                  title: const Text('App lock'),
                  subtitle: const Text(
                    'Ask for biometrics or device passcode when opening the app.',
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            _SectionCard(
              accent: scheme.primary,
              icon: Icons.travel_explore_rounded,
              title: 'Web search',
              subtitle:
                  'Optional tool: let the model search the web when it '
                  'needs current information.',
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final provider in WebSearchProvider.values)
                      ChoiceChip(
                        label: Text(provider.label),
                        selected: settings.searchProvider == provider,
                        onSelected: (_) =>
                            controller.setSearchProvider(provider),
                      ),
                  ],
                ),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  value: settings.webSearchAsTool,
                  onChanged: (value) => controller.setWebSearchAsTool(value),
                  title: const Text('Call web_search as a tool'),
                  subtitle: const Text(
                    'The model decides when to search and the call appears '
                    'in the Tool used card. Turn off to run a search '
                    'automatically before every reply.',
                  ),
                ),
                const SizedBox(height: 12),
                if (settings.searchProvider == WebSearchProvider.off)
                  Text(
                    'Off — the model answers from its own knowledge. Pick a '
                    'provider to give it fresh web results with each message.',
                    style: Theme.of(context).textTheme.bodySmall
                        ?.copyWith(color: scheme.onSurfaceVariant),
                  )
                else if (settings.searchProvider == WebSearchProvider.searxng)
                  TextField(
                    controller: _searxngUrl,
                    keyboardType: TextInputType.url,
                    textInputAction: TextInputAction.done,
                    autocorrect: false,
                    onChanged: _onSearxngChanged,
                    onSubmitted: (_) {
                      _flushSearchKeys();
                      _dismissKeyboard();
                    },
                    decoration: InputDecoration(
                      labelText: 'SearXNG URL',
                      floatingLabelBehavior: FloatingLabelBehavior.always,
                      contentPadding: const EdgeInsets.fromLTRB(16, 22, 16, 12),
                      hintText: 'http://192.168.1.50:8080',
                      errorText:
                          _searxngTouched &&
                              _searxngUrl.text.trim().isNotEmpty &&
                              !_isValidUrl(_searxngUrl.text)
                          ? 'Enter a valid http:// or https:// URL'
                          : null,
                      helperText:
                          'Your own SearXNG instance. The app calls '
                          '{url}/search?q=…&format=json, so JSON must be '
                          'enabled on the instance (search.formats: '
                          '[html, json]).',
                      helperMaxLines: 3,
                      prefixIcon: const Icon(Icons.link_rounded),
                    ),
                  )
                else if (settings.searchProvider == WebSearchProvider.tavily)
                  TextField(
                    controller: _tavilyKey,
                    obscureText: _obscureTavily,
                    textInputAction: TextInputAction.done,
                    autocorrect: false,
                    onChanged: _onTavilyChanged,
                    onSubmitted: (_) {
                      _flushSearchKeys();
                      _dismissKeyboard();
                    },
                    decoration: InputDecoration(
                      labelText: 'Tavily API key',
                      floatingLabelBehavior: FloatingLabelBehavior.always,
                      contentPadding: const EdgeInsets.fromLTRB(16, 22, 16, 12),
                      helperText:
                          'Sent only to api.tavily.com. Stored in the '
                          'device secure store.',
                      helperMaxLines: 2,
                      prefixIcon: const Icon(Icons.key_rounded),
                      suffixIcon: IconButton(
                        icon: Icon(
                          _obscureTavily
                              ? Icons.visibility_outlined
                              : Icons.visibility_off_outlined,
                        ),
                        tooltip: _obscureTavily
                            ? 'Show API key'
                            : 'Hide API key',
                        onPressed: () =>
                            setState(() => _obscureTavily = !_obscureTavily),
                      ),
                    ),
                  )
                else
                  TextField(
                    controller: _braveKey,
                    obscureText: _obscureBrave,
                    textInputAction: TextInputAction.done,
                    autocorrect: false,
                    onChanged: _onBraveChanged,
                    onSubmitted: (_) {
                      _flushSearchKeys();
                      _dismissKeyboard();
                    },
                    decoration: InputDecoration(
                      labelText: 'Brave Search API key',
                      floatingLabelBehavior: FloatingLabelBehavior.always,
                      contentPadding: const EdgeInsets.fromLTRB(16, 22, 16, 12),
                      helperText:
                          'Sent only to api.search.brave.com. Stored '
                          'in the device secure store.',
                      helperMaxLines: 2,
                      prefixIcon: const Icon(Icons.key_rounded),
                      suffixIcon: IconButton(
                        icon: Icon(
                          _obscureBrave
                              ? Icons.visibility_outlined
                              : Icons.visibility_off_outlined,
                        ),
                        tooltip: _obscureBrave
                            ? 'Show API key'
                            : 'Hide API key',
                        onPressed: () =>
                            setState(() => _obscureBrave = !_obscureBrave),
                      ),
                    ),
                  ),
                const SizedBox(height: 8),
                Text(
                  'Queries go only to the provider you pick — never to this '
                  'app or anyone else.',
                  style: Theme.of(context).textTheme.labelSmall
                      ?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ],
            ),
            const SizedBox(height: 16),
            _SectionCard(
              accent: scheme.tertiary,
              icon: Icons.tune_rounded,
              title: 'Generation',
              subtitle: 'Defaults for every new message.',
              action: isDefaultParams
                  ? null
                  : TextButton(
                      onPressed: () =>
                          controller.setParams(const GenerationParams()),
                      child: const Text('Reset'),
                    ),
              children: [
                _ParamSlider(
                  label: 'Temperature',
                  value: params.temperature,
                  min: 0,
                  max: 2,
                  divisions: 40,
                  display: params.temperature.toStringAsFixed(2),
                  onChanged: (v) =>
                      controller.setParams(params.copyWith(temperature: v)),
                ),
                _ParamSlider(
                  label: 'Top P',
                  value: params.topP,
                  min: 0,
                  max: 1,
                  divisions: 20,
                  display: params.topP.toStringAsFixed(2),
                  onChanged: (v) =>
                      controller.setParams(params.copyWith(topP: v)),
                ),
                _ParamSlider(
                  label: 'Top K',
                  value: params.topK.toDouble(),
                  min: 0,
                  max: 100,
                  divisions: 100,
                  display: '${params.topK}',
                  onChanged: (v) =>
                      controller.setParams(params.copyWith(topK: v.round())),
                ),
                _ParamSlider(
                  label: 'Max tokens',
                  value: params.maxTokens.toDouble(),
                  min: 128,
                  max: 8192,
                  divisions: 63,
                  display: '${params.maxTokens}',
                  onChanged: (v) => controller.setParams(
                    params.copyWith(maxTokens: v.round()),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            _SectionCard(
              accent: scheme.secondary,
              icon: Icons.palette_outlined,
              title: 'Appearance',
              children: [
                SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<ThemeMode>(
                    segments: const [
                      ButtonSegment(
                        value: ThemeMode.system,
                        label: Text('System'),
                        icon: Icon(Icons.brightness_auto_rounded),
                      ),
                      ButtonSegment(
                        value: ThemeMode.light,
                        label: Text('Light'),
                        icon: Icon(Icons.light_mode_rounded),
                      ),
                      ButtonSegment(
                        value: ThemeMode.dark,
                        label: Text('Dark'),
                        icon: Icon(Icons.dark_mode_rounded),
                      ),
                    ],
                    selected: {settings.themeMode},
                    onSelectionChanged: (selection) =>
                        controller.setThemeMode(selection.first),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [
                            scheme.primary,
                            Color.lerp(scheme.primary, scheme.secondary, 0.8) ??
                                scheme.secondary,
                          ],
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: scheme.primary.withValues(alpha: 0.28),
                            blurRadius: 12,
                            offset: const Offset(0, 4),
                          ),
                        ],
                      ),
                      child: const Icon(
                        Icons.lock_outline_rounded,
                        size: 18,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Privacy by design',
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'No account, no analytics, no telemetry. Chat history '
                            'is stored only on this phone. Prompts go only to the '
                            'endpoint above; web-search queries go only to the '
                            'search provider you select.',
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onSurfaceVariant,
                                ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            Center(
              child: Text(
                'LM Mini Chat · 0.3.0',
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SettingsHero extends StatelessWidget {
  const _SettingsHero({required this.scheme});

  final ColorScheme scheme;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(24),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.lerp(scheme.primary, scheme.surface, 0.35) ?? scheme.primary,
            Color.lerp(scheme.secondary, scheme.surface, 0.4) ??
                scheme.secondary,
            Color.lerp(scheme.tertiary, scheme.surface, 0.5) ?? scheme.tertiary,
          ],
        ),
        border: Border.all(color: Colors.white.withValues(alpha: 0.18)),
        boxShadow: [
          BoxShadow(
            color: scheme.primary.withValues(alpha: 0.22),
            blurRadius: 24,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: Row(
        children: [
          Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: Colors.white.withValues(alpha: 0.25)),
            ),
            child: const Icon(
              Icons.tune_rounded,
              color: Colors.white,
              size: 26,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Your private AI workspace',
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: Colors.white,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Endpoint, generation defaults and look — stored on this '
                  'device, nowhere else.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: Colors.white.withValues(alpha: 0.88),
                    height: 1.35,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SectionCard extends StatelessWidget {
  const _SectionCard({
    required this.icon,
    required this.title,
    required this.children,
    this.subtitle,
    this.action,
    this.accent,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? action;
  final Color? accent;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final accent = this.accent ?? scheme.primary;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: accent.withValues(alpha: 0.35)),
                  ),
                  child: Icon(icon, size: 19, color: accent),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: theme.textTheme.titleMedium),
                      if (subtitle != null)
                        Text(
                          subtitle!,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
                if (action != null) action!,
              ],
            ),
            const SizedBox(height: 14),
            ...children,
          ],
        ),
      ),
    );
  }
}

class _ParamSlider extends StatelessWidget {
  const _ParamSlider({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.display,
    required this.onChanged,
  });

  final String label;
  final double value;
  final double min;
  final double max;
  final int divisions;
  final String display;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text(label, style: theme.textTheme.bodyMedium)),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  display,
                  style: theme.textTheme.labelMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          Slider(
            value: value.clamp(min, max),
            min: min,
            max: max,
            divisions: divisions,
            label: display,
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }
}

/// F4: name prompt for "Save current as profile".
class _ProfileNameDialog extends StatefulWidget {
  const _ProfileNameDialog();

  @override
  State<_ProfileNameDialog> createState() => _ProfileNameDialogState();
}

class _ProfileNameDialogState extends State<_ProfileNameDialog> {
  final _name = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Save current server'),
      content: TextField(
        controller: _name,
        autofocus: true,
        decoration: const InputDecoration(labelText: 'Profile name'),
        onSubmitted: (v) => Navigator.of(context).pop(v),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_name.text),
          child: const Text('Save'),
        ),
      ],
    );
  }
}

/// F4: create/edit dialog for one saved server profile.
class _ProfileEditDialog extends StatefulWidget {
  const _ProfileEditDialog({this.existing});

  final ServerProfile? existing;

  @override
  State<_ProfileEditDialog> createState() => _ProfileEditDialogState();
}

class _ProfileEditDialogState extends State<_ProfileEditDialog> {
  late final TextEditingController _name;
  late final TextEditingController _url;
  late final TextEditingController _key;

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: widget.existing?.name ?? '');
    _url = TextEditingController(text: widget.existing?.baseUrl ?? '');
    _key = TextEditingController(text: widget.existing?.apiKey ?? '');
  }

  @override
  void dispose() {
    _name.dispose();
    _url.dispose();
    _key.dispose();
    super.dispose();
  }

  void _save() {
    final name = _name.text.trim();
    final key = _key.text.trim();
    Navigator.of(context).pop(
      ServerProfile(
        id: widget.existing?.id ?? newServerProfileId(),
        name: name.isEmpty ? 'Server' : name,
        baseUrl: _url.text.trim(),
        apiKey: key.isEmpty ? null : key,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.existing == null ? 'Add server' : 'Edit server'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _name,
              autofocus: widget.existing == null,
              decoration: const InputDecoration(labelText: 'Name'),
            ),
            TextField(
              controller: _url,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: 'Endpoint URL',
                hintText: 'http://host:1234/v1',
              ),
            ),
            TextField(
              controller: _key,
              autocorrect: false,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'API key (optional)',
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
        FilledButton(onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}

/// F4: saved-server management sheet — tap switches, popup edits/deletes,
/// plus save-current and add-server actions. Opened from the Server card.
class _ServerProfilesSheet extends ConsumerWidget {
  const _ServerProfilesSheet();

  Future<void> _editProfile(
    BuildContext context,
    WidgetRef ref,
    ServerProfile? existing,
  ) async {
    final result = await showDialog<ServerProfile>(
      context: context,
      builder: (context) => _ProfileEditDialog(existing: existing),
    );
    if (result == null) return;
    await ref.read(settingsProvider.notifier).upsertServerProfile(result);
  }

  Future<void> _saveCurrent(BuildContext context, WidgetRef ref) async {
    final name = await showDialog<String>(
      context: context,
      builder: (context) => const _ProfileNameDialog(),
    );
    if (name == null) return;
    await ref.read(settingsProvider.notifier).saveCurrentAsProfile(name);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final scheme = Theme.of(context).colorScheme;
    final activeId = settings.activeServerProfile?.id;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Saved servers',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 4),
            Text(
              'Tap a profile to switch servers. The fleet presets start '
              'empty — edit one to add its address.',
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 8),
            for (final profile in settings.serverProfiles)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  profile.id == activeId
                      ? Icons.check_circle_rounded
                      : Icons.dns_outlined,
                  color: profile.id == activeId
                      ? scheme.primary
                      : scheme.onSurfaceVariant,
                ),
                title: Text(profile.name),
                subtitle: Text(
                  profile.baseUrl.isEmpty
                      ? 'No address set yet'
                      : profile.baseUrl,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: PopupMenuButton<String>(
                  tooltip: 'Profile actions',
                  onSelected: (action) async {
                    if (action == 'edit') {
                      await _editProfile(context, ref, profile);
                    } else if (action == 'delete') {
                      await ref
                          .read(settingsProvider.notifier)
                          .deleteServerProfile(profile.id);
                    }
                  },
                  itemBuilder: (context) => const [
                    PopupMenuItem(value: 'edit', child: Text('Edit')),
                    PopupMenuItem(value: 'delete', child: Text('Delete')),
                  ],
                ),
                onTap: profile.baseUrl.isEmpty
                    ? () => _editProfile(context, ref, profile)
                    : () async {
                        await ref
                            .read(settingsProvider.notifier)
                            .applyServerProfile(profile);
                        if (context.mounted) Navigator.of(context).pop();
                      },
              ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 12,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: () => _saveCurrent(context, ref),
                  icon: const Icon(Icons.bookmark_add_outlined),
                  label: const Text('Save current as profile'),
                ),
                OutlinedButton.icon(
                  onPressed: () => _editProfile(context, ref, null),
                  icon: const Icon(Icons.add_rounded),
                  label: const Text('Add server'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Whole-history backup (F10): export every chat as one JSON document via
/// the share sheet, or import a backup by pasting its JSON. Import always
/// creates new conversations — existing history is never overwritten.
class _BackupSheet extends ConsumerStatefulWidget {
  const _BackupSheet();

  @override
  ConsumerState<_BackupSheet> createState() => _BackupSheetState();
}

class _BackupSheetState extends ConsumerState<_BackupSheet> {
  bool _busy = false;
  String? _status;

  Future<void> _export() async {
    setState(() {
      _busy = true;
      _status = null;
    });
    try {
      final backup = await buildChatBackup(ref.read(chatDbProvider));
      await SharePlus.instance.share(
        ShareParams(text: backup.encode(), subject: 'LM Mini Chat backup'),
      );
      if (!mounted) return;
      setState(() {
        _status =
            'Exported ' +
            backup.conversations.length.toString() +
            ' chats (' +
            backup.messageCount.toString() +
            ' messages).';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _status = 'Export failed. Please try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _import() async {
    final controller = TextEditingController();
    final text = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Import backup'),
        content: TextField(
          controller: controller,
          maxLines: 10,
          minLines: 4,
          autocorrect: false,
          decoration: const InputDecoration(
            hintText: 'Paste the backup JSON here',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(controller.text),
            child: const Text('Import'),
          ),
        ],
      ),
    );
    if (text == null || text.trim().isEmpty || !mounted) return;
    setState(() {
      _busy = true;
      _status = null;
    });
    try {
      final backup = ChatBackup.parse(text);
      final count = await importChatBackup(ref.read(chatDbProvider), backup);
      if (!mounted) return;
      setState(() {
        _status =
            'Imported ' +
            count.toString() +
            ' chats (' +
            backup.messageCount.toString() +
            ' messages) as new conversations.';
      });
    } on FormatException catch (e) {
      if (!mounted) return;
      setState(() => _status = e.message);
    } catch (_) {
      if (!mounted) return;
      setState(() => _status = 'Import failed. Nothing was changed.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Backup & restore',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 4),
          const Text(
            'Export every conversation as one JSON file, or import a '
            'backup you exported earlier. Imports are added as new '
            'conversations — nothing is overwritten. Attachment files '
            'themselves are not included, only the messages.',
          ),
          const SizedBox(height: 16),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.upload_rounded),
            title: const Text('Export all chats'),
            subtitle: const Text('Share one JSON backup of all history'),
            onTap: _busy ? null : _export,
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.download_rounded),
            title: const Text('Import backup'),
            subtitle: const Text('Paste a backup JSON to restore it'),
            onTap: _busy ? null : _import,
          ),
          if (_busy) const LinearProgressIndicator(),
          if (_status != null) ...[const SizedBox(height: 8), Text(_status!)],
        ],
      ),
    );
  }
}
