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
  static const _kTextScale = 'text_scale';
  static const _kBreachCheck = 'breach_check_enabled';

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
  double _textScale = 1;
  bool _breachCheckEnabled = false;

  /// Bornes et pas du réglage « Taille du texte » (1 = taille normale).
  static const double textScaleMin = 0.8;
  static const double textScaleMax = 1.5;
  static const double textScaleStep = 0.1;

  /// Thème sélectionné (liste unique : système / clair / sombre / AMOLED).
  AppThemeMode get theme => _theme;

  /// Mode Flutter dérivé du thème choisi.
  ThemeMode get themeMode => _theme.themeMode;

  /// Thème sombre AMOLED : surfaces noires (écrans OLED).
  bool get amoled => _theme.amoled;
  bool get biometricEnabled => _biometricEnabled;
  int get autoLockMinutes => _autoLockMinutes;

  /// Vérification des fuites de mots de passe activée (opt-in, défaut : non).
  ///
  /// Quand activée, l'écran du coffre propose le filtre « Compromis » : les
  /// mots de passe sont comparés à la base « Pwned Passwords » (Have I Been
  /// Pwned) en **k-anonymat** — seuls les 5 premiers caractères du hachage
  /// SHA-1 quittent l'appareil, jamais le mot de passe ni son hachage complet
  /// (voir `core/lib/vault/breach.dart`).
  bool get breachCheckEnabled => _breachCheckEnabled;

  /// Langue choisie ; `null` = suivre la langue du système.
  Locale? get locale => _locale;

  /// Facteur de taille du texte appliqué à **toute** l'app (1 = normal).
  ///
  /// Multiplie la mise à l'échelle du système au lieu de la remplacer : un
  /// utilisateur qui a déjà agrandi la police d'Android garde son réglage.
  double get textScale => _textScale;

  /// Pourcentage affiché dans les réglages (`100` pour [textScale] = 1).
  int get textScalePercent => (_textScale * 100).round();

  /// Encore de la marge pour agrandir / réduire ?
  bool get canIncreaseTextScale => _textScale < textScaleMax;
  bool get canDecreaseTextScale => _textScale > textScaleMin;

  /// Pas suivant en agrandissant (borné à [textScaleMax]).
  void increaseTextScale() => textScale = _textScale + textScaleStep;

  /// Pas suivant en réduisant (borné à [textScaleMin]).
  void decreaseTextScale() => textScale = _textScale - textScaleStep;

  /// Délai d'auto-verrouillage.
  Duration get autoLockDuration => Duration(minutes: _autoLockMinutes);

  /// Options proposées pour l'auto-verrouillage (minutes).
  /// Options proposées pour l'auto-verrouillage (minutes). 0 = jamais.
  static const List<int> autoLockOptions = [1, 2, 5, 10, 30, 60, 0];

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

  set breachCheckEnabled(bool value) {
    if (_breachCheckEnabled == value) return;
    _breachCheckEnabled = value;
    _prefs.setBool(_kBreachCheck, value);
    notifyListeners();
  }

  set autoLockMinutes(int value) {
    // Seules les options proposées sont acceptées : une valeur hors liste
    // ferait lever une assertion au `DropdownButton` des réglages (« no item
    // with value »). Les prefs sont nettoyées au chargement de leur côté.
    if (!autoLockOptions.contains(value)) return;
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

  /// Fixe le facteur de taille du texte, borné et arrondi au pas
  /// [textScaleStep] (évite les `1.0000000000000002` après plusieurs pas).
  set textScale(double value) {
    final steps = (value / textScaleStep).round();
    final clamped = (steps * textScaleStep).clamp(textScaleMin, textScaleMax);
    // `clamp` renvoie `num` : on repasse en `double`.
    final scale = (clamped as num).toDouble();
    if (scale == _textScale) return;
    _textScale = scale;
    _prefs.setDouble(_kTextScale, _textScale);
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
    _breachCheckEnabled = _prefs.getBool(_kBreachCheck) ?? false;
    // Valeur hors liste (réglage d'une version future ou prefs corrompues) :
    // le `DropdownButton` du réglage exigerait une entrée existante, on
    // retombe sur le défaut plutôt que de planter à l'ouverture des réglages.
    final autoLock = _prefs.getInt(_kAutoLockMin) ?? 2;
    _autoLockMinutes = autoLockOptions.contains(autoLock) ? autoLock : 2;
    final lang = _prefs.getString(_kLocale);
    _locale = (lang == null || lang.isEmpty) ? null : Locale(lang);
    // Valeur inconnue ou corrompue (réglage d'une version future) : on
    // retombe sur la taille normale plutôt que sur une échelle absurde.
    final scale = _prefs.getDouble(_kTextScale) ?? 1;
    _textScale = scale.isFinite && scale >= textScaleMin && scale <= textScaleMax
        ? scale
        : 1;
  }
}
