import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Thème choisi dans les réglages.
///
/// Le mode (clair / sombre) et la variante noire AMOLED vivent dans **une
/// seule liste** : « Sombre AMOLED » est une entrée de la liste des thèmes, et
/// non un réglage séparé à combiner avec « Sombre ».
enum AppThemeMode {
  /// Suit le réglage du système.
  system,
  light,
  dark,

  /// Sombre à surfaces noires pures (écrans OLED).
  amoled,
}

extension AppThemeModeX on AppThemeMode {
  /// Mode Flutter correspondant : [AppThemeMode.amoled] est un mode sombre.
  ThemeMode get themeMode => switch (this) {
    AppThemeMode.system => ThemeMode.system,
    AppThemeMode.light => ThemeMode.light,
    AppThemeMode.dark || AppThemeMode.amoled => ThemeMode.dark,
  };

  /// Vrai pour la variante à surfaces noires (écrans OLED).
  bool get amoled => this == AppThemeMode.amoled;
}

/// Préférences persistées de l'app.
///
/// Thème (système/clair/sombre/AMOLED), langue (fr/en/de ou système), activation
/// de la biométrie et délai d'auto-verrouillage. Persistées via
/// [SharedPreferences].
class Settings extends ChangeNotifier {
  Settings._(this._prefs) {
    _applyPersisted();
  }

  static const _kTheme = 'theme_mode';

  /// Ancien réglage AMOLED (case à cocher séparée) : migré vers [_kTheme] puis
  /// supprimé.
  static const _kAmoled = 'amoled_dark';
  static const _kBiometric = 'biometric_enabled';
  static const _kAutoLockMin = 'auto_lock_minutes';
  static const _kLocale = 'locale';

  final SharedPreferences _prefs;

  /// Charge les préférences depuis le stockage persistant.
  static Future<Settings> load() async {
    final prefs = await SharedPreferences.getInstance();
    return Settings._(prefs);
  }

  AppThemeMode _theme = AppThemeMode.system;
  bool _biometricEnabled = false;
  int _autoLockMinutes = 2;
  Locale? _locale;

  /// Thème sélectionné (liste unique : système / clair / sombre / AMOLED).
  AppThemeMode get theme => _theme;

  /// Mode Flutter dérivé du thème choisi.
  ThemeMode get themeMode => _theme.themeMode;

  /// Thème sombre AMOLED : surfaces noires (écrans OLED).
  bool get amoled => _theme.amoled;
  bool get biometricEnabled => _biometricEnabled;
  int get autoLockMinutes => _autoLockMinutes;

  /// Langue choisie ; `null` = suivre la langue du système.
  Locale? get locale => _locale;

  /// Délai d'auto-verrouillage.
  Duration get autoLockDuration => Duration(minutes: _autoLockMinutes);

  /// Options proposées pour l'auto-verrouillage (minutes).
  static const List<int> autoLockOptions = [1, 2, 5, 10, 0];

  /// 0 = jamais.
  bool get autoLockNever => _autoLockMinutes == 0;

  set theme(AppThemeMode value) {
    if (_theme == value) return;
    _theme = value;
    _prefs.setString(_kTheme, _themeName(value));
    notifyListeners();
  }

  set biometricEnabled(bool value) {
    if (_biometricEnabled == value) return;
    _biometricEnabled = value;
    _prefs.setBool(_kBiometric, value);
    notifyListeners();
  }

  set autoLockMinutes(int value) {
    if (_autoLockMinutes == value) return;
    _autoLockMinutes = value;
    _prefs.setInt(_kAutoLockMin, value);
    notifyListeners();
  }

  set locale(Locale? value) {
    if (_locale == value) return;
    _locale = value;
    if (value == null) {
      _prefs.remove(_kLocale);
    } else {
      _prefs.setString(_kLocale, value.languageCode);
    }
    notifyListeners();
  }

  // -----------------------------------------------------------------
  // Persistance
  // -----------------------------------------------------------------

  static String _themeName(AppThemeMode theme) => switch (theme) {
    AppThemeMode.system => 'system',
    AppThemeMode.light => 'light',
    AppThemeMode.dark => 'dark',
    AppThemeMode.amoled => 'amoled',
  };

  static AppThemeMode _themeFromName(String? name) => switch (name) {
    'light' => AppThemeMode.light,
    'dark' => AppThemeMode.dark,
    'amoled' => AppThemeMode.amoled,
    _ => AppThemeMode.system,
  };

  /// Applique les valeurs persistées. À appeler après [load].
  void _applyPersisted() {
    _theme = _themeFromName(_prefs.getString(_kTheme));
    // Migration : l'AMOLED était une case à cocher séparée de `theme_mode`.
    // Elle devient une entrée de la liste des thèmes (mode sombre).
    if (_prefs.getBool(_kAmoled) ?? false) {
      _theme = AppThemeMode.amoled;
      _prefs.setString(_kTheme, _themeName(_theme));
    }
    _prefs.remove(_kAmoled);
    _biometricEnabled = _prefs.getBool(_kBiometric) ?? false;
    _autoLockMinutes = _prefs.getInt(_kAutoLockMin) ?? 2;
    final lang = _prefs.getString(_kLocale);
    _locale = (lang == null || lang.isEmpty) ? null : Locale(lang);
  }
}
