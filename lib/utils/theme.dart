import 'package:material_ui/material_ui.dart';

class AppTheme {
  static ThemeData get lightTheme => _create(Brightness.light);
  static ThemeData get darkTheme => _create(Brightness.dark);

  static ThemeData _create(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    final colors = ColorScheme.fromSeed(
      seedColor: const Color(0xFF2255B5),
      brightness: brightness,
    ).copyWith(
      primary: dark ? const Color(0xFFA5C7FF) : const Color(0xFF2255B5),
      surface: dark ? const Color(0xFF192739) : Colors.white,
      onSurface: dark ? const Color(0xFFE9F0F9) : const Color(0xFF162639),
      onSurfaceVariant:
          dark ? const Color(0xFFB4C4D7) : const Color(0xFF50627B),
      outlineVariant: dark ? const Color(0xFF36485E) : const Color(0xFFD9E1EB),
      surfaceContainerLow:
          dark ? const Color(0xFF203147) : const Color(0xFFF5F8FC),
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
          dark ? const Color(0xFF101A28) : const Color(0xFFF3F6FA),
      dividerTheme: DividerThemeData(color: colors.outlineVariant, space: 1),
      appBarTheme: AppBarTheme(
        centerTitle: false,
        elevation: 0,
        scrolledUnderElevation: 0,
        backgroundColor: colors.surface,
        foregroundColor: colors.onSurface,
        titleTextStyle: Typography.material2021().black.titleLarge!.copyWith(
            fontSize: 19,
            fontWeight: FontWeight.w700,
            color: colors.onSurface,
            letterSpacing: -0.4),
        shape: Border(bottom: BorderSide(color: colors.outlineVariant)),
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
