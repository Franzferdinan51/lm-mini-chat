import 'package:material_ui/material_ui.dart';
import 'package:flutter_markdown/flutter_markdown.dart';

/// LM Mini Chat's visual identity: rounded Material 3 surfaces over a soft
/// aurora backdrop. Light mode is airy mint/paper; dark mode is a deep
/// midnight navy lit by teal, violet, and warm peach — colorful yet calm
/// enough for long chats.
class AppTheme {
  const AppTheme._();

  static const Color seed = Color(0xFF0F8A7E);

  static ThemeData light() => _build(Brightness.light);
  static ThemeData dark() => _build(Brightness.dark);

  static ColorScheme _scheme(Brightness brightness) {
    final generated = ColorScheme.fromSeed(
      seedColor: seed,
      brightness: brightness,
    );
    if (brightness == Brightness.light) {
      return generated.copyWith(
        primary: const Color(0xFF0B7D72),
        onPrimary: Colors.white,
        primaryContainer: const Color(0xFFC8F3EC),
        onPrimaryContainer: const Color(0xFF06342F),
        secondary: const Color(0xFF5A54C8),
        secondaryContainer: const Color(0xFFE5E1FF),
        onSecondaryContainer: const Color(0xFF1D185C),
        tertiary: const Color(0xFFC0662B),
        tertiaryContainer: const Color(0xFFFFE0C7),
        onTertiaryContainer: const Color(0xFF3E1D05),
        surface: const Color(0xFFF6FBFA),
        onSurface: const Color(0xFF10211F),
        onSurfaceVariant: const Color(0xFF4E615F),
        surfaceContainerLowest: Colors.white,
        surfaceContainerLow: Colors.white,
        surfaceContainer: const Color(0xFFECF6F4),
        surfaceContainerHigh: const Color(0xFFE2F1EE),
        surfaceContainerHighest: const Color(0xFFD6EBE7),
        outlineVariant: const Color(0xFFC3D8D5),
      );
    }
    return generated.copyWith(
      primary: const Color(0xFF5FE3D0),
      onPrimary: const Color(0xFF00332D),
      primaryContainer: const Color(0xFF134E48),
      onPrimaryContainer: const Color(0xFFA9F5E9),
      secondary: const Color(0xFFBCAAFF),
      onSecondary: const Color(0xFF2A1B5C),
      secondaryContainer: const Color(0xFF3A2F73),
      onSecondaryContainer: const Color(0xFFE9E2FF),
      tertiary: const Color(0xFFFFB580),
      onTertiary: const Color(0xFF4C2300),
      tertiaryContainer: const Color(0xFF6B3A17),
      onTertiaryContainer: const Color(0xFFFFDDC4),
      error: const Color(0xFFFFB4AB),
      onError: const Color(0xFF690005),
      errorContainer: const Color(0xFF5C1A16),
      onErrorContainer: const Color(0xFFFFDAD6),
      surface: const Color(0xFF0A1018),
      onSurface: const Color(0xFFE7EEF6),
      onSurfaceVariant: const Color(0xFF9FB0C4),
      surfaceContainerLowest: const Color(0xFF060A10),
      surfaceContainerLow: const Color(0xFF101A25),
      surfaceContainer: const Color(0xFF152230),
      surfaceContainerHigh: const Color(0xFF1C2C3D),
      surfaceContainerHighest: const Color(0xFF243749),
      outline: const Color(0xFF7C8FA6),
      outlineVariant: const Color(0xFF33465C),
    );
  }

  static ThemeData _build(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    final scheme = _scheme(brightness);
    final base = ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      // The AppBackdrop supplies the background gradient behind every screen.
      scaffoldBackgroundColor: Colors.transparent,
    );
    final textTheme = base.textTheme.copyWith(
      headlineSmall: base.textTheme.headlineSmall
          ?.copyWith(fontWeight: FontWeight.w700, letterSpacing: -0.3),
      titleLarge: base.textTheme.titleLarge
          ?.copyWith(fontWeight: FontWeight.w700, letterSpacing: -0.2),
      titleMedium:
          base.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
      bodyLarge: base.textTheme.bodyLarge?.copyWith(height: 1.45),
      bodyMedium: base.textTheme.bodyMedium?.copyWith(height: 1.45),
      labelLarge:
          base.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w600),
    );

    final rounded =
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(16));

    return base.copyWith(
      textTheme: textTheme,
      appBarTheme: AppBarTheme(
        backgroundColor: Colors.transparent,
        foregroundColor: scheme.onSurface,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        surfaceTintColor: Colors.transparent,
        titleTextStyle: textTheme.titleLarge?.copyWith(color: scheme.onSurface),
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        margin: EdgeInsets.zero,
        color: dark
            ? scheme.surfaceContainerLow.withValues(alpha: 0.86)
            : scheme.surfaceContainerLowest,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(
            color: scheme.outlineVariant.withValues(alpha: dark ? 0.7 : 0.6),
          ),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide.none,
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: scheme.primary, width: 1.5),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: scheme.error, width: 1.2),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: scheme.error, width: 1.5),
        ),
        hintStyle:
            TextStyle(color: scheme.onSurfaceVariant.withValues(alpha: 0.7)),
      ),
      filledButtonTheme:
          FilledButtonThemeData(style: FilledButton.styleFrom(shape: rounded)),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          shape: rounded,
          side: BorderSide(color: scheme.outlineVariant),
        ),
      ),
      textButtonTheme:
          TextButtonThemeData(style: TextButton.styleFrom(shape: rounded)),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12))),
      ),
      chipTheme: base.chipTheme.copyWith(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.6)),
        labelStyle: textTheme.labelMedium,
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        insetPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        backgroundColor: scheme.inverseSurface,
        contentTextStyle: TextStyle(color: scheme.onInverseSurface),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: scheme.surfaceContainerLow,
        showDragHandle: true,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: scheme.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      ),
      navigationBarTheme: NavigationBarThemeData(
        height: 68,
        backgroundColor: dark
            ? scheme.surfaceContainerLow.withValues(alpha: 0.82)
            : scheme.surfaceContainerLowest,
        indicatorColor:
            dark ? scheme.primaryContainer : scheme.primaryContainer,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
        labelTextStyle: WidgetStatePropertyAll(
          textTheme.labelSmall?.copyWith(fontWeight: FontWeight.w600),
        ),
        iconTheme: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return IconThemeData(
              color:
                  dark ? scheme.onPrimaryContainer : scheme.onPrimaryContainer,
            );
          }
          return IconThemeData(color: scheme.onSurfaceVariant);
        }),
      ),
      dividerTheme: DividerThemeData(
        color: scheme.outlineVariant.withValues(alpha: 0.45),
        space: 1,
        thickness: 1,
      ),
      listTileTheme: const ListTileThemeData(
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(14))),
        contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 2),
      ),
      popupMenuTheme: PopupMenuThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: scheme.primary,
      ),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(
          color: scheme.inverseSurface,
          borderRadius: BorderRadius.circular(10),
        ),
        textStyle: TextStyle(color: scheme.onInverseSurface, fontSize: 12),
      ),
    );
  }

  // flutter_markdown still accepts the legacy ThemeData type. Build the same
  // base styles from the standalone Material theme instead of crossing types.
  static MarkdownStyleSheet _markdownBase(ThemeData theme) {
    final body = theme.textTheme.bodyMedium!;
    return MarkdownStyleSheet(
      a: const TextStyle(color: Colors.blue),
      p: body,
      pPadding: EdgeInsets.zero,
      code: body.copyWith(
        backgroundColor: theme.cardTheme.color,
        fontFamily: 'monospace',
        fontSize: body.fontSize! * 0.85,
      ),
      h1: theme.textTheme.headlineSmall,
      h1Padding: EdgeInsets.zero,
      h2: theme.textTheme.titleLarge,
      h2Padding: EdgeInsets.zero,
      h3: theme.textTheme.titleMedium,
      h3Padding: EdgeInsets.zero,
      h4: theme.textTheme.bodyLarge,
      h4Padding: EdgeInsets.zero,
      h5: theme.textTheme.bodyLarge,
      h5Padding: EdgeInsets.zero,
      h6: theme.textTheme.bodyLarge,
      h6Padding: EdgeInsets.zero,
      em: const TextStyle(fontStyle: FontStyle.italic),
      strong: const TextStyle(fontWeight: FontWeight.bold),
      del: const TextStyle(decoration: TextDecoration.lineThrough),
      blockquote: body,
      img: body,
      checkbox: body.copyWith(color: theme.primaryColor),
      blockSpacing: 8.0,
      listIndent: 24.0,
      listBullet: body,
      listBulletPadding: const EdgeInsets.only(right: 4),
      tableHead: const TextStyle(fontWeight: FontWeight.w600),
      tableBody: body,
      tableHeadAlign: TextAlign.center,
      tablePadding: const EdgeInsets.only(bottom: 4.0),
      tableBorder: TableBorder.all(color: theme.dividerColor),
      tableColumnWidth: const FlexColumnWidth(),
      tableCellsPadding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      tableCellsDecoration: const BoxDecoration(),
      blockquotePadding: const EdgeInsets.all(8.0),
      blockquoteDecoration: BoxDecoration(
        color: Colors.blue.shade100,
        borderRadius: BorderRadius.circular(2.0),
      ),
      codeblockPadding: const EdgeInsets.all(8.0),
      codeblockDecoration: BoxDecoration(
        color: theme.cardTheme.color ?? theme.cardColor,
        borderRadius: BorderRadius.circular(2.0),
      ),
      horizontalRuleDecoration: BoxDecoration(
        border: Border(
          top: BorderSide(width: 5.0, color: theme.dividerColor),
        ),
      ),
    );
  }

  /// Markdown styling that follows the app theme: generous line height,
  /// accent-colored links and bullets, tinted inline code, and code blocks
  /// that sit on a gently outlined, rounded surface.
  static MarkdownStyleSheet markdownStyleSheet(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final base = _markdownBase(theme);
    final codeBackground = scheme.surfaceContainerHighest;
    final codeForeground = dark ? scheme.primary : scheme.onSurface;

    return base.copyWith(
      p: theme.textTheme.bodyMedium?.copyWith(height: 1.55),
      h1: theme.textTheme.titleLarge?.copyWith(
        fontWeight: FontWeight.w800,
        letterSpacing: -0.3,
      ),
      h2: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
      h3: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
      strong: const TextStyle(fontWeight: FontWeight.w700),
      em: const TextStyle(fontStyle: FontStyle.italic),
      a: TextStyle(
        color: scheme.primary,
        fontWeight: FontWeight.w600,
        decoration: TextDecoration.underline,
        decorationColor: scheme.primary.withValues(alpha: 0.5),
      ),
      del: const TextStyle(decoration: TextDecoration.lineThrough),
      code: TextStyle(
        fontFamily: 'monospace',
        fontSize: 13,
        backgroundColor: scheme.primaryContainer.withValues(
          alpha: dark ? 0.32 : 0.55,
        ),
        color: codeForeground,
        fontWeight: FontWeight.w500,
      ),
      codeblockDecoration: BoxDecoration(
        color: codeBackground,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: dark ? 0.8 : 0.6),
        ),
      ),
      codeblockPadding: const EdgeInsets.all(12),
      codeblockAlign: WrapAlignment.start,
      blockquote: theme.textTheme.bodyMedium?.copyWith(
        color: scheme.onSurfaceVariant,
        fontStyle: FontStyle.italic,
      ),
      blockquoteDecoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
        border: Border(left: BorderSide(color: scheme.primary, width: 3)),
      ),
      blockquotePadding:
          const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      listBullet: theme.textTheme.bodyMedium?.copyWith(
        color: scheme.primary,
        fontWeight: FontWeight.w700,
      ),
      listIndent: 20,
      tableHead: theme.textTheme.labelLarge?.copyWith(
        color: scheme.onSurface,
        fontWeight: FontWeight.w700,
      ),
      tableBody: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurface),
      tableBorder: TableBorder.all(
        color: scheme.outlineVariant.withValues(alpha: 0.6),
        width: 1,
        borderRadius: BorderRadius.circular(10),
      ),
      tableCellsPadding:
          const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      tableColumnWidth: const IntrinsicColumnWidth(),
      horizontalRuleDecoration: BoxDecoration(
        border: Border(
          top: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.7)),
        ),
      ),
    );
  }
}

/// Soft aurora gradient + drifting color glows that sit behind every screen.
///
/// Wrapping at the [MaterialApp.builder] level means all screens share the
/// same living canvas while their own `Scaffold`s stay transparent.
class AppBackdrop extends StatelessWidget {
  const AppBackdrop({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final colors = dark
        ? const [
            Color(0xFF070C14),
            Color(0xFF0B1620),
            Color(0xFF151131),
          ]
        : const [
            Color(0xFFF2FBF9),
            Color(0xFFECF6FB),
            Color(0xFFF6F0FE),
          ];
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: colors,
        ),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned(
            top: -130,
            right: -90,
            child: _Glow(
              color: dark ? const Color(0xFF14B8A6) : const Color(0xFF7FE0D3),
              size: 340,
              alpha: dark ? 0.30 : 0.42,
            ),
          ),
          Positioned(
            top: 260,
            left: -150,
            child: _Glow(
              color: dark ? const Color(0xFF7C5CFF) : const Color(0xFFC9B8FF),
              size: 320,
              alpha: dark ? 0.22 : 0.38,
            ),
          ),
          Positioned(
            bottom: -170,
            right: -70,
            child: _Glow(
              color: dark ? const Color(0xFFFF9A62) : const Color(0xFFFFD3B5),
              size: 300,
              alpha: dark ? 0.16 : 0.34,
            ),
          ),
          child,
        ],
      ),
    );
  }
}

class _Glow extends StatelessWidget {
  const _Glow({required this.color, required this.size, required this.alpha});

  final Color color;
  final double size;
  final double alpha;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: RadialGradient(
            colors: [
              color.withValues(alpha: alpha),
              color.withValues(alpha: 0),
            ],
            stops: const [0.0, 1.0],
          ),
        ),
      ),
    );
  }
}
