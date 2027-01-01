import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'features/chat/chat_screen.dart';
import 'features/connectors/connectors_screen.dart';
import 'features/models/models_screen.dart';
import 'features/onboarding/onboarding_screen.dart';
import 'features/settings/settings_screen.dart';
import 'state/providers.dart';
import 'theme/app_theme.dart';
import 'widgets/app_lock.dart';
import 'widgets/reminder_watcher.dart';
import 'widgets/routine_watcher.dart';

/// Root widget: theme from [settingsProvider], four-tab shell
/// (Chat / Models / Connectors / Settings) with an [IndexedStack] so each tab
/// keeps state.
class LmMiniChatApp extends ConsumerWidget {
  const LmMiniChatApp({super.key, this.initialIndex = 0});

  /// Which tab opens first (0 = Chat, 1 = Models, 2 = Settings).
  final int initialIndex;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);

    return MaterialApp(
      title: 'LM Mini Chat',
      debugShowCheckedModeBanner: false,
      themeMode: settings.themeMode,
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      builder: (context, child) =>
          AppBackdrop(child: child ?? const SizedBox.shrink()),
      home: AppLockGate(
        child: !settings.loaded
            ? const _BootSplash()
            : settings.onboardingComplete
            ? _HomeShell(initialIndex: initialIndex)
            : const OnboardingScreen(),
      ),
    );
  }
}

/// Shown for the moment secure storage takes to load settings on launch.
class _BootSplash extends StatelessWidget {
  const _BootSplash();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                color: scheme.primaryContainer,
                borderRadius: BorderRadius.circular(20),
              ),
              child: Icon(
                Icons.chat_bubble_rounded,
                color: scheme.onPrimaryContainer,
                size: 32,
              ),
            ),
            const SizedBox(height: 14),
            Text(
              'LM Mini Chat',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 16),
            const SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(strokeWidth: 2.4),
            ),
          ],
        ),
      ),
    );
  }
}

class _HomeShell extends StatefulWidget {
  const _HomeShell({this.initialIndex = 0});

  final int initialIndex;

  @override
  State<_HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<_HomeShell> {
  late int _index = widget.initialIndex.clamp(0, _pages.length - 1);

  static const _pages = <Widget>[
    ChatScreen(),
    ModelsScreen(),
    ConnectorsScreen(),
    SettingsScreen(),
  ];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: ReminderWatcher(
        child: RoutineWatcher(
          child: IndexedStack(index: _index, children: _pages),
        ),
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: (i) => setState(() => _index = i),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.chat_bubble_outline),
            selectedIcon: Icon(Icons.chat_bubble),
            label: 'Chat',
          ),
          NavigationDestination(
            icon: Icon(Icons.smart_toy_outlined),
            selectedIcon: Icon(Icons.smart_toy),
            label: 'Models',
          ),
          NavigationDestination(
            icon: Icon(Icons.hub_outlined),
            selectedIcon: Icon(Icons.hub),
            label: 'Connectors',
          ),
          NavigationDestination(
            icon: Icon(Icons.settings_outlined),
            selectedIcon: Icon(Icons.settings),
            label: 'Settings',
          ),
        ],
      ),
    );
  }
}
