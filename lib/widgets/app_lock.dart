import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:local_auth/local_auth.dart';

import '../state/providers.dart';

/// Wraps the app shell. When the user has enabled App Lock, the app shows a
/// lock screen and asks for biometrics/device credential before revealing it.
class AppLockGate extends ConsumerStatefulWidget {
  const AppLockGate({super.key, required this.child, this.auth});

  final Widget child;

  /// Test seam; production uses the platform [LocalAuthentication].
  final LocalAuthentication? auth;

  @override
  ConsumerState<AppLockGate> createState() => _AppLockGateState();
}

class _AppLockGateState extends ConsumerState<AppLockGate>
    with WidgetsBindingObserver {
  late final LocalAuthentication _auth;
  bool _unlocked = false;
  bool _checking = false;

  @override
  void initState() {
    super.initState();
    _auth = widget.auth ?? LocalAuthentication();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused && mounted) {
      setState(() => _unlocked = false);
    }
  }

  Future<void> _unlock() async {
    if (_checking) return;
    setState(() => _checking = true);
    try {
      final ok = await _auth.authenticate(
        localizedReason: 'Unlock LM Mini Chat',
        biometricOnly: false,
        persistAcrossBackgrounding: true,
      );
      if (mounted) setState(() => _unlocked = ok);
    } catch (_) {
      if (mounted) setState(() => _unlocked = false);
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final enabled = ref.watch(settingsProvider).appLockEnabled;
    // Changing the setting must also reset the transient unlocked state:
    // otherwise disabling and re-enabling lock while the app is open would
    // leave the shell readable without a fresh authentication.
    ref.listen<bool>(
      settingsProvider.select((SettingsState s) => s.appLockEnabled),
      (bool? previous, bool next) {
        if (previous != next && _unlocked && mounted) {
          setState(() => _unlocked = false);
        }
      },
    );
    if (!enabled || _unlocked) return widget.child;
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.lock_rounded, size: 56, color: scheme.primary),
              const SizedBox(height: 16),
              Text('LM Mini Chat is locked',
                  style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 8),
              Text(
                'Authenticate to view your conversations.',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
              ),
              const SizedBox(height: 20),
              FilledButton.icon(
                onPressed: _checking ? null : _unlock,
                icon: const Icon(Icons.fingerprint_rounded),
                label: const Text('Unlock'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
