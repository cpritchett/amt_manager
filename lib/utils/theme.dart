import 'package:material_ui/material_ui.dart';

class AppTheme {
  static const navy = Color(0xFF0B1A32);
  static const mint = Color(0xFF78ECD0);
  static const ice = Color(0xFFC4D6ED);

  static String addressFont(BuildContext context) =>
      switch (Theme.of(context).platform) {
        TargetPlatform.iOS || TargetPlatform.macOS => 'Menlo',
        TargetPlatform.windows => 'Consolas',
        _ => 'monospace',
      };

  static Color online(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark
          ? mint
          : const Color(0xFF00745A);
  static Color unverified(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark
          ? const Color(0xFFFFCF86)
          : const Color(0xFF875008);

  static ThemeData get lightTheme => _create(Brightness.light);
  static ThemeData get darkTheme => _create(Brightness.dark);

  static ThemeData _create(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    final colors = ColorScheme.fromSeed(
      seedColor: const Color(0xFF2052C4),
      brightness: brightness,
    ).copyWith(
      primary: dark ? const Color(0xFFA5C7FF) : const Color(0xFF2052C4),
      surface: dark ? const Color(0xFF16243A) : Colors.white,
      onSurface: dark ? const Color(0xFFE9F0F9) : const Color(0xFF112442),
      onSurfaceVariant:
          dark ? const Color(0xFFB4C4D7) : const Color(0xFF465C77),
      outlineVariant: dark ? const Color(0xFF36485E) : const Color(0xFFD9E1EB),
      surfaceContainerLow:
          dark ? const Color(0xFF213450) : const Color(0xFFE9EFF7),
    );
    final shape =
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(10));
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(10),
      borderSide: BorderSide(color: colors.outlineVariant),
    );
    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: colors,
      scaffoldBackgroundColor:
          dark ? const Color(0xFF0D1727) : const Color(0xFFF4F7FB),
      dividerTheme: DividerThemeData(color: colors.outlineVariant, space: 1),
      appBarTheme: AppBarTheme(
        centerTitle: false,
        elevation: 0,
        scrolledUnderElevation: 0,
        backgroundColor: navy,
        foregroundColor: Colors.white,
        iconTheme: const IconThemeData(color: Colors.white),
        actionsIconTheme: const IconThemeData(color: Colors.white),
        titleTextStyle: Typography.material2021().black.titleLarge!.copyWith(
            fontSize: 19,
            fontWeight: FontWeight.w700,
            color: Colors.white,
            letterSpacing: -0.4),
      ),
      menuTheme: MenuThemeData(
          style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(colors.surface),
        side: WidgetStatePropertyAll(BorderSide(color: colors.outlineVariant)),
        shadowColor:
            WidgetStatePropertyAll(colors.shadow.withValues(alpha: 0.22)),
        shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
      )),
      cardTheme: CardThemeData(
        margin: EdgeInsets.zero,
        color: colors.surface,
        elevation: 0,
        shape: shape.copyWith(side: BorderSide(color: colors.outlineVariant)),
        clipBehavior: Clip.antiAlias,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: colors.surface,
        border: border,
        enabledBorder: border,
        focusedBorder: border.copyWith(
            borderSide: BorderSide(color: colors.primary, width: 2)),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      ),
      filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
              shape: shape, minimumSize: const Size(48, 44))),
      outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(
              shape: shape,
              minimumSize: const Size(48, 44),
              side: BorderSide(color: colors.outlineVariant),
              backgroundColor: colors.surface)),
    );
  }
}
