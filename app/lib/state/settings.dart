import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Préférences persistées de l'app.
///
/// Thème (clair/sombre/système), langue (fr/en/de ou système), activation de la
/// biométrie et délai d'auto-verrouillage. Persistées via [SharedPreferences].
class Settings extends ChangeNotifier {
  Settings._(this._prefs) {
    _applyPersisted();
  }

  static const _kTheme = 'theme_mode';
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

  ThemeMode _themeMode = ThemeMode.system;
  bool _amoled = false;
  bool _biometricEnabled = false;
  int _autoLockMinutes = 2;
  Locale? _locale;

  ThemeMode get themeMode => _themeMode;

  /// Thème sombre AMOLED : surfaces noires (écrans OLED). Sans effet en mode
  /// clair.
  bool get amoled => _amoled;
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

  set themeMode(ThemeMode value) {
    if (_themeMode == value) return;
    _themeMode = value;
    _prefs.setString(_kTheme, _themeName(value));
    notifyListeners();
  }

  set amoled(bool value) {
    if (_amoled == value) return;
    _amoled = value;
    _prefs.setBool(_kAmoled, value);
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

  static String _themeName(ThemeMode mode) => switch (mode) {
    ThemeMode.system => 'system',
    ThemeMode.light => 'light',
    ThemeMode.dark => 'dark',
  };

  static ThemeMode _themeFromName(String? name) => switch (name) {
    'light' => ThemeMode.light,
    'dark' => ThemeMode.dark,
    _ => ThemeMode.system,
  };

  /// Applique les valeurs persistées. À appeler après [load].
  void _applyPersisted() {
    _themeMode = _themeFromName(_prefs.getString(_kTheme));
    _amoled = _prefs.getBool(_kAmoled) ?? false;
    _biometricEnabled = _prefs.getBool(_kBiometric) ?? false;
    _autoLockMinutes = _prefs.getInt(_kAutoLockMin) ?? 2;
    final lang = _prefs.getString(_kLocale);
    _locale = (lang == null || lang.isEmpty) ? null : Locale(lang);
  }
}
