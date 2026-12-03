import 'package:material_ui/material_ui.dart';

/// Thème Material 3 de MagicPassword : clair et sombre, seed color indigo.
class AppTheme {
  AppTheme._();

  static const _seed = Color(0xFF3949AB); // indigo 600

  static ThemeData light() => _build(Brightness.light);

  /// Thème sombre. [amoled] pousse les surfaces vers le noir pur (écrans
  /// OLED : pixels noirs éteints, meilleur contraste et économie d'énergie).
  static ThemeData dark({bool amoled = false}) =>
      _build(Brightness.dark, amoled: amoled);

  static ThemeData _build(Brightness brightness, {bool amoled = false}) {
    var scheme = ColorScheme.fromSeed(
      seedColor: _seed,
      brightness: brightness,
    );
    final pureBlack = amoled && brightness == Brightness.dark;
    if (pureBlack) {
      // Surfaces OLED : noir pur pour le fond, gris très sombres pour les
      // conteneurs (cartes, feuilles) afin de garder la hiérarchie visible.
      scheme = scheme.copyWith(
        surface: const Color(0xFF000000),
        surfaceContainerLowest: const Color(0xFF000000),
        surfaceContainerLow: const Color(0xFF0A0A0A),
        surfaceContainer: const Color(0xFF101010),
        surfaceContainerHigh: const Color(0xFF161616),
        surfaceContainerHighest: const Color(0xFF1C1C1C),
      );
    }
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: pureBlack ? const Color(0xFF000000) : null,
      visualDensity: VisualDensity.adaptivePlatformDensity,
      appBarTheme: AppBarTheme(
        centerTitle: false,
        backgroundColor: scheme.surface,
        foregroundColor: scheme.onSurface,
        elevation: 0,
        scrolledUnderElevation: 2,
      ),
      inputDecorationTheme: InputDecorationTheme(
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
        filled: true,
        fillColor: scheme.surfaceContainerLow,
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: scheme.outlineVariant),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      listTileTheme: ListTileThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    );
  }
}
