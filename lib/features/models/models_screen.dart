import 'package:flutter/material.dart';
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
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(serverModelsProvider.notifier).refresh();
    });
  }

  Future<void> _requestLoad(ServerModel model) async {
    final ok =
        await ref.read(serverModelsProvider.notifier).requestLoad(model);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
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

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(serverModelsProvider);
    final settings = ref.watch(settingsProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Server models'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'Refresh list',
            onPressed: state.isLoading
                ? null
                : () => ref.read(serverModelsProvider.notifier).refresh(),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () => ref.read(serverModelsProvider.notifier).refresh(),
        child: _buildBody(context, state, settings.baseUrl),
      ),
    );
  }

  Widget _buildBody(
    BuildContext context,
    ServerModelsState state,
    String baseUrl,
  ) {
    if (state.isLoading && state.models.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (state.error != null && state.models.isEmpty) {
      return ListView(
        children: [
          Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              children: [
                const Icon(Icons.cloud_off, size: 48),
                const SizedBox(height: 12),
                Text(
                  'Could not list models from\n$baseUrl',
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 8),
                Text(state.error!, textAlign: TextAlign.center),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: () =>
                      ref.read(serverModelsProvider.notifier).refresh(),
                  child: const Text('Retry'),
                ),
                const SizedBox(height: 8),
                const Text(
                  'Check the endpoint in Settings and that LM Studio '
                  '(with its server enabled) is running.',
                  textAlign: TextAlign.center,
                ),
              ],
            ),
          ),
        ],
      );
    }
    if (state.models.isEmpty) {
      return ListView(
        children: const [
          Padding(
            padding: EdgeInsets.all(24),
            child: Text(
              'The server reported no models. Load a model in LM Studio '
              'on your computer, then pull to refresh.',
              textAlign: TextAlign.center,
            ),
          ),
        ],
      );
    }
    return ListView.builder(
      itemCount: state.models.length + 1,
      itemBuilder: (context, i) {
        if (i == 0) {
          return ListTile(
            dense: true,
            title: Text('Server: $baseUrl'),
            subtitle: const Text(
              'Tap a model to use it for chat. The download icon asks the '
              'server to load it into memory now (optional).',
            ),
          );
        }
        final model = state.models[i - 1];
        final isActive = model.id == state.activeModelId;
        final isLoading = model.id == state.loadingModelId;
        return ListTile(
          leading: Icon(
            isActive ? Icons.radio_button_checked : Icons.radio_button_off,
          ),
          title: Text(model.id),
          subtitle: model.ownedBy == null ? null : Text(model.ownedBy!),
          selected: isActive,
          trailing: isLoading
              ? const SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : IconButton(
                  icon: const Icon(Icons.download_for_offline_outlined),
                  tooltip: 'Ask server to load this model',
                  onPressed: () => _requestLoad(model),
                ),
          onTap: () =>
              ref.read(serverModelsProvider.notifier).select(model),
        );
      },
    );
  }
}
