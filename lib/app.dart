import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'features/chat/chat_screen.dart';
import 'features/connectors/connectors_screen.dart';
import 'features/models/models_screen.dart';
import 'features/settings/settings_screen.dart';
import 'state/providers.dart';
import 'theme/app_theme.dart';
import 'widgets/app_lock.dart';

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
      home: AppLockGate(child: _HomeShell(initialIndex: initialIndex)),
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
      body: IndexedStack(index: _index, children: _pages),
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
