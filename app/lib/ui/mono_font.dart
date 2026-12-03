import 'dart:io';

import 'package:material_ui/material_ui.dart';

/// Chasse fixe réellement *peinte* sur la plateforme courante, choisie une
/// fois pour toutes au premier usage.
///
/// Pourquoi pas simplement `fontFamily: 'monospace'` ? Sur Linux, Flutter
/// résout cet alias via fontconfig — les métriques sont bien celles d'un
/// monospace — mais l'engine ne peint **aucun glyphe** : les secrets révélés
/// (mot de passe, clé API) apparaissaient vides, et ce dans tous les thèmes.
/// Vérifié sur GNOME/X11 avec ce dépôt : `TextPainter` mesure 36 px pour
/// « iiii » comme pour « MMMM » en `'monospace'`, et l'image rendue ne
/// contient pas un seul pixel sombre ; la même mesure avec « DejaVu Sans
/// Mono » peint normalement. Les alias génériques (`monospace`, `sans-serif`…)
/// ne sont donc pas fiables hors Android/iOS.
///
/// D'où la sonde : on mesure « iiii » et « MMMM » dans chaque famille
/// candidate. Largeurs égales et non nulles = famille **installée et** à
/// chasse fixe. Une famille absente rend les métriques de la police par
/// défaut (proportionnelle : « iiii » bien plus étroit que « MMMM ») et se
/// fait donc écarter. Si aucune candidate ne passe, on ne force aucune
/// famille : le texte reste lisible (proportionnel) plutôt que risquer une
/// ligne vide.
class MonoFont {
  MonoFont._();

  /// Familles essayées dans l'ordre, de la plus probable à la plus exotique.
  /// `monospace` n'y figure que sur Android, où l'alias est un vrai fichier de
  /// police et se peint correctement.
  static List<String> get candidates => [
    if (Platform.isAndroid) 'monospace',
    'DejaVu Sans Mono', // Linux (GNOME, KDE, Xfce…)
    'Liberation Mono', // Linux (Red Hat, LibreOffice)
    'Ubuntu Mono',
    'Noto Sans Mono',
    'Menlo', // macOS
    'Monaco',
    'Consolas', // Windows
    'Cascadia Mono',
    'Courier New',
    'FreeMono',
  ];

  /// Famille retenue, ou `null` si aucune chasse fixe n'est disponible (le
  /// style est alors celui de la police par défaut).
  static final String? family = _resolve();

  /// Style à chasse fixe, avec les réglages demandés (corps, interligne,
  /// interlettrage) et la famille résolue.
  static TextStyle style({
    double? fontSize,
    double? height,
    double? letterSpacing,
  }) {
    return TextStyle(
      fontSize: fontSize,
      height: height,
      letterSpacing: letterSpacing,
      fontFamily: family,
      // Repli par glyphe (emoji, CJK dans un mot de passe) : sans effet sur
      // les caractères courants, et les familles absentes y sont inoffensives.
      fontFamilyFallback: family == null ? null : candidates,
    );
  }

  static String? _resolve() {
    for (final candidate in candidates) {
      if (_isInstalledMono(candidate)) return candidate;
    }
    return null;
  }

  static bool _isInstalledMono(String family) {
    final narrow = _width('iiii', family);
    final wide = _width('MMMM', family);
    return narrow > 0 && (narrow - wide).abs() < 0.01;
  }

  static double _width(String text, String family) {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(fontSize: 16, fontFamily: family),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    return painter.width;
  }
}
