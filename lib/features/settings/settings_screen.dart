import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../services/inference_engine.dart';
import '../../state/providers.dart';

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

  bool _urlTouched = false;
  bool _keyTouched = false;
  bool _obscureKey = true;

  bool _testing = false;
  bool? _testOk;

  Timer? _urlDebounce;
  Timer? _keyDebounce;

  @override
  void initState() {
    super.initState();
    final settings = ref.read(settingsProvider);
    _baseUrl = TextEditingController(text: settings.baseUrl);
    _apiKey = TextEditingController(text: settings.apiKey ?? '');
  }

  @override
  void dispose() {
    // Cancel only: mutating providers during dispose would notify listeners
    // of an element that is already unmounting. The 450 ms debounce lands
    // well before the app closes in practice, and the Settings tab lives in
    // an IndexedStack so tab switches never dispose this state.
    _urlDebounce?.cancel();
    _keyDebounce?.cancel();
    _baseUrl.dispose();
    _apiKey.dispose();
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

  Future<void> _flushUrl() async {
    _urlDebounce?.cancel();
    if (!_isValidUrl(_baseUrl.text)) return;
    await ref.read(settingsProvider.notifier).setBaseUrl(_baseUrl.text);
  }

  Future<void> _flushKey() async {
    _keyDebounce?.cancel();
    await ref.read(settingsProvider.notifier).setApiKey(_apiKey.text);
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
    });
    // Save the field values first: the test and the model refresh that
    // follows must both run against the same configuration — otherwise a
    // successful test of a new endpoint would refresh the model list from
    // the previously saved one.
    await _flushUrl();
    await _flushKey();
    final settings = ref.read(settingsProvider);
    final ok = await ref.read(modelServiceProvider).ping(
          baseUrl: settings.baseUrl,
          apiKey: settings.apiKey,
        );
    if (!mounted) return;
    setState(() {
      _testing = false;
      _testOk = ok;
    });
    if (ok) {
      // A working endpoint deserves a fresh model list.
      ref.read(serverModelsProvider.notifier).refresh();
    }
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
    });

    final params = settings.params;
    final controller = ref.read(settingsProvider.notifier);
    final scheme = Theme.of(context).colorScheme;
    final urlInvalid = _urlTouched && !_isValidUrl(_baseUrl.text);
    final isDefaultParams = params.temperature == 0.7 &&
        params.topP == 0.95 &&
        params.topK == 40 &&
        params.maxTokens == 2048;

    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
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
                    helperText: 'Your LM Studio / LM Link / LocalAI base URL, '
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
                              _testOk! ? 'Reachable' : 'Unreachable',
                              style: Theme.of(context).textTheme.labelMedium,
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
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
                  onChanged: (v) => controller
                      .setParams(params.copyWith(maxTokens: v.round())),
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
                            'is stored only on this phone. Prompts are sent only to '
                            'the endpoint above.',
                            style:
                                Theme.of(context).textTheme.bodySmall?.copyWith(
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
                'LM Mini Chat · 0.1.0',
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
