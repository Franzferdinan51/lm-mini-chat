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
  bool _fieldsSeeded = false;

  bool _testing = false;
  bool? _testOk;

  @override
  void initState() {
    super.initState();
    final settings = ref.read(settingsProvider);
    _baseUrl = TextEditingController(text: settings.baseUrl);
    _apiKey = TextEditingController(text: settings.apiKey ?? '');
  }

  @override
  void dispose() {
    _baseUrl.dispose();
    _apiKey.dispose();
    super.dispose();
  }

  /// Settings load from secure storage asynchronously; seed the text
  /// fields once the stored values arrive (if they differ from defaults).
  void _seedFields(SettingsState settings) {
    if (_fieldsSeeded) return;
    if (settings.baseUrl != kDefaultBaseUrl || settings.apiKey != null) {
      _baseUrl.text = settings.baseUrl;
      _apiKey.text = settings.apiKey ?? '';
      _fieldsSeeded = true;
    }
  }

  Future<void> _testConnection() async {
    setState(() {
      _testing = true;
      _testOk = null;
    });
    // Save the field values first: the test and the model refresh that
    // follows must both run against the same configuration — otherwise a
    // successful test of a new endpoint would refresh the model list from
    // the previously saved one.
    final settingsController = ref.read(settingsProvider.notifier);
    await settingsController.setBaseUrl(_baseUrl.text);
    await settingsController.setApiKey(_apiKey.text);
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
    _seedFields(settings);
    final params = settings.params;
    final controller = ref.read(settingsProvider.notifier);

    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text('Server', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          TextField(
            controller: _baseUrl,
            keyboardType: TextInputType.url,
            autocorrect: false,
            decoration: const InputDecoration(
              labelText: 'Endpoint URL',
              hintText: kDefaultBaseUrl,
              border: OutlineInputBorder(),
              helperText: 'Your LM Studio / LM Link / LocalAI base URL, '
                  'including /v1.',
            ),
            onSubmitted: controller.setBaseUrl,
            onEditingComplete: () => controller.setBaseUrl(_baseUrl.text),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _apiKey,
            obscureText: true,
            autocorrect: false,
            decoration: const InputDecoration(
              labelText: 'API key (optional)',
              border: OutlineInputBorder(),
              helperText: 'Only if your server requires one. Stored in the '
                  'device secure store, never sent anywhere else.',
            ),
            onSubmitted: controller.setApiKey,
            onEditingComplete: () => controller.setApiKey(_apiKey.text),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              FilledButton.icon(
                onPressed: _testing ? null : _testConnection,
                icon: _testing
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.network_check),
                label: const Text('Test connection'),
              ),
              const SizedBox(width: 12),
              if (_testOk != null)
                Row(
                  children: [
                    Icon(
                      _testOk! ? Icons.check_circle : Icons.error,
                      color: _testOk! ? Colors.green : Colors.red,
                      size: 20,
                    ),
                    const SizedBox(width: 6),
                    Text(_testOk! ? 'Reachable' : 'Unreachable'),
                  ],
                ),
            ],
          ),
          const Divider(height: 32),
          const Text(
            'Generation',
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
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
            onChanged: (v) => controller.setParams(params.copyWith(topP: v)),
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
            onChanged: (v) =>
                controller.setParams(params.copyWith(maxTokens: v.round())),
          ),
          const Divider(height: 32),
          const Text('Appearance', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          SegmentedButton<ThemeMode>(
            segments: const [
              ButtonSegment(
                value: ThemeMode.system,
                label: Text('System'),
                icon: Icon(Icons.brightness_auto),
              ),
              ButtonSegment(
                value: ThemeMode.light,
                label: Text('Light'),
                icon: Icon(Icons.light_mode),
              ),
              ButtonSegment(
                value: ThemeMode.dark,
                label: Text('Dark'),
                icon: Icon(Icons.dark_mode),
              ),
            ],
            selected: {settings.themeMode},
            onSelectionChanged: (selection) =>
                controller.setThemeMode(selection.first),
          ),
          const SizedBox(height: 24),
          const Text(
            'Privacy: this app has no account, no analytics and no '
            'telemetry. Chat history is stored only on this phone. Prompts '
            'are sent only to the endpoint above.',
            style: TextStyle(fontSize: 12),
          ),
        ],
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
    return Row(
      children: [
        SizedBox(width: 96, child: Text(label)),
        Expanded(
          child: Slider(
            value: value.clamp(min, max),
            min: min,
            max: max,
            divisions: divisions,
            label: display,
            onChanged: onChanged,
          ),
        ),
        SizedBox(
          width: 48,
          child: Text(display, textAlign: TextAlign.right),
        ),
      ],
    );
  }
}
