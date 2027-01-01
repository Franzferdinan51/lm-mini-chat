import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../features/chat/chat_controller.dart';
import '../state/providers.dart';

/// Runs due scheduled routines while the app is open. Routines run in an
/// isolated text-only generation and land in History; the user's open chat is
/// never switched or disturbed.
class RoutineWatcher extends ConsumerStatefulWidget {
  const RoutineWatcher({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<RoutineWatcher> createState() => _RoutineWatcherState();
}

class _RoutineWatcherState extends ConsumerState<RoutineWatcher>
    with WidgetsBindingObserver {
  Timer? _timer;
  bool _checking = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => _checkDue());
    _timer = Timer.periodic(const Duration(seconds: 30), (_) => _checkDue());
  }

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _checkDue();
  }

  Future<void> _checkDue() async {
    if (!mounted || _checking) return;
    final chat = ref.read(chatControllerProvider);
    if (chat.isGenerating || chat.incognito) return;
    final service = ref.read(routineServiceProvider);
    try {
      final due = await service.due(DateTime.now());
      if (!mounted || due.isEmpty) return;
      _checking = true;
      final routine = due.first;
      final ok = await ref
          .read(chatControllerProvider.notifier)
          .runRoutineNow(routine);
      await service.markRun(routine.id);
      if (!mounted) return;
      final messenger = ScaffoldMessenger.maybeOf(context);
      if (messenger != null) {
        messenger
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(
                ok
                    ? 'Routine finished: ${routine.title}. Saved to History.'
                    : 'Routine failed: ${routine.title}. Will retry next cycle.',
              ),
              duration: const Duration(seconds: 6),
            ),
          );
      }
    } catch (_) {
      // A routine read/run failure must never interrupt the app.
    } finally {
      _checking = false;
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
