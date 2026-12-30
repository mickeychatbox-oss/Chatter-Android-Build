import 'package:flutter/material.dart';

/// Mickey Chatbox's shared black/white system with a restrained blue accent.
/// Proportions use the golden ratio so controls and surfaces stay consistent.
class BrandTheme {
  BrandTheme._();

  static const double phi = 1.618;
  static const Color accent = Color(0xFF2D83D7);
  static const Color black = Color(0xFF080808);
  static const Color white = Color(0xFFFFFFFF);

  static ThemeData light() {
    const scheme = ColorScheme(
      brightness: Brightness.light,
      primary: accent,
      onPrimary: white,
      primaryContainer: Color(0xFFEAF2FA),
      onPrimaryContainer: Color(0xFF101820),
      secondary: Color(0xFF202020),
      onSecondary: white,
      secondaryContainer: Color(0xFFF0F0F0),
      onSecondaryContainer: Color(0xFF171717),
      tertiary: Color(0xFF555555),
      onTertiary: white,
      tertiaryContainer: Color(0xFFE8E8E8),
      onTertiaryContainer: Color(0xFF202020),
      error: Color(0xFFB3261E),
      onError: white,
      errorContainer: Color(0xFFF9DEDC),
      onErrorContainer: Color(0xFF410E0B),
      surface: white,
      onSurface: Color(0xFF111111),
      surfaceContainerHighest: Color(0xFFF1F1F1),
      onSurfaceVariant: Color(0xFF555555),
      outline: Color(0xFFBDBDBD),
      outlineVariant: Color(0xFFE2E2E2),
      shadow: black,
      scrim: black,
      inverseSurface: Color(0xFF242424),
      onInverseSurface: white,
      inversePrimary: Color(0xFFB8D8F7),
    );
    return _build(scheme, Color(0xFFFAFAFA));
  }

  static ThemeData dark() {
    const scheme = ColorScheme(
      brightness: Brightness.dark,
      primary: Color(0xFF66A9EA),
      onPrimary: Color(0xFF07111B),
      primaryContainer: Color(0xFF18314A),
      onPrimaryContainer: Color(0xFFE5F2FF),
      secondary: Color(0xFFE5E5E5),
      onSecondary: Color(0xFF111111),
      secondaryContainer: Color(0xFF292929),
      onSecondaryContainer: Color(0xFFF4F4F4),
      tertiary: Color(0xFFBDBDBD),
      onTertiary: Color(0xFF161616),
      tertiaryContainer: Color(0xFF333333),
      onTertiaryContainer: Color(0xFFECECEC),
      error: Color(0xFFFFB4AB),
      onError: Color(0xFF690005),
      errorContainer: Color(0xFF93000A),
      onErrorContainer: Color(0xFFFFDAD6),
      surface: Color(0xFF151515),
      onSurface: Color(0xFFF7F7F7),
      surfaceContainerHighest: Color(0xFF292929),
      onSurfaceVariant: Color(0xFFBBBBBB),
      outline: Color(0xFF666666),
      outlineVariant: Color(0xFF3B3B3B),
      shadow: black,
      scrim: black,
      inverseSurface: Color(0xFFECECEC),
      onInverseSurface: Color(0xFF1B1B1B),
      inversePrimary: accent,
    );
    return _build(scheme, black);
  }

  static ThemeData _build(ColorScheme scheme, Color scaffold) {
    final text = Typography.material2021().black.apply(
      bodyColor: scheme.onSurface,
      displayColor: scheme.onSurface,
      fontFamily: 'Roboto',
    );
    final radius = 10.0 * phi;
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: scaffold,
      visualDensity: VisualDensity.standard,
      textTheme: text.copyWith(
        headlineLarge: text.headlineLarge?.copyWith(fontWeight: FontWeight.w700, letterSpacing: -0.8),
        headlineMedium: text.headlineMedium?.copyWith(fontWeight: FontWeight.w700, letterSpacing: -0.5),
        titleLarge: text.titleLarge?.copyWith(fontWeight: FontWeight.w600, letterSpacing: -0.2),
        titleMedium: text.titleMedium?.copyWith(fontWeight: FontWeight.w600),
        bodyLarge: text.bodyLarge?.copyWith(height: 1.45),
        bodyMedium: text.bodyMedium?.copyWith(height: 1.4),
      ),
      cardTheme: CardThemeData(
        color: scheme.surface,
        elevation: 0,
        margin: EdgeInsets.all(4 * phi),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radius),
          side: BorderSide(color: scheme.outlineVariant),
        ),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: scheme.primary,
        foregroundColor: scheme.onPrimary,
        elevation: 2,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius)),
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: scaffold,
        foregroundColor: scheme.onSurface,
        surfaceTintColor: Colors.transparent,
        centerTitle: false,
        elevation: 0,
        titleTextStyle: text.titleLarge?.copyWith(color: scheme.onSurface, fontWeight: FontWeight.w600),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: scheme.surface,
        contentPadding: EdgeInsets.symmetric(horizontal: 10 * phi, vertical: 8 * phi),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radius),
          borderSide: BorderSide(color: scheme.outline),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radius),
          borderSide: BorderSide(color: scheme.outlineVariant),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radius),
          borderSide: BorderSide(color: scheme.primary, width: 1.5),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(48, 48),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius)),
          textStyle: const TextStyle(fontWeight: FontWeight.w600),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: scheme.inverseSurface,
        contentTextStyle: TextStyle(color: scheme.onInverseSurface),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius)),
      ),
      dividerTheme: DividerThemeData(color: scheme.outlineVariant, thickness: 1, space: 1),
      popupMenuTheme: PopupMenuThemeData(
        color: scheme.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius)),
      ),
    );
  }
}
