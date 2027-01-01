import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../state/providers.dart';
import 'notebook_sheet.dart';

/// Announces due reminders once each while the app is open (on launch and
/// whenever the app returns to the foreground). Local-only; no background OS
/// notification service is used.
class ReminderWatcher extends ConsumerStatefulWidget {
  const ReminderWatcher({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<ReminderWatcher> createState() => _ReminderWatcherState();
}

class _ReminderWatcherState extends ConsumerState<ReminderWatcher>
    with WidgetsBindingObserver {
  Timer? _bannerTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => _checkDue());
  }

  @override
  void dispose() {
    _bannerTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _checkDue();
  }

  Future<void> _checkDue() async {
    if (!mounted) return;
    if (!ref.read(settingsProvider).notebookEnabled) return;
    try {
      final fresh = await ref
          .read(notebookServiceProvider)
          .takeNewlyDueReminders(DateTime.now());
      if (!mounted || fresh.isEmpty) return;
      final first = fresh.first;
      final dueText = first.dueLabel == null ? '' : ' · due ${first.dueLabel}';
      final message = fresh.length == 1
          ? 'Reminder: ${first.task}$dueText'
          : '${fresh.length} reminders are due — ${first.task}…';
      final messenger = ScaffoldMessenger.maybeOf(context);
      if (messenger == null) return;
      // A SnackBar floats over the bottom of the body and hides the composer
      // in short landscape windows, so announce reminders in a top banner
      // that pushes content down instead of covering the input field.
      _bannerTimer?.cancel();
      messenger
        ..hideCurrentMaterialBanner()
        ..showMaterialBanner(
          MaterialBanner(
            leading: const Icon(Icons.notifications_active_outlined),
            content: Text(message),
            actions: [
              TextButton(
                onPressed: () {
                  messenger.hideCurrentMaterialBanner();
                  if (!mounted) return;
                  showModalBottomSheet<void>(
                    context: context,
                    isScrollControlled: true,
                    showDragHandle: true,
                    builder: (_) => const NotebookSheet(initialTab: 1),
                  );
                },
                child: const Text('View'),
              ),
              TextButton(
                onPressed: messenger.hideCurrentMaterialBanner,
                child: const Text('Dismiss'),
              ),
            ],
          ),
        );
      _bannerTimer = Timer(const Duration(seconds: 12), () {
        if (!mounted) return;
        ScaffoldMessenger.maybeOf(context)?.hideCurrentMaterialBanner();
      });
    } catch (_) {
      // A reminder read failure must never interrupt the app.
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
