import 'package:material_ui/material_ui.dart';

/// Applique le facteur « Taille du texte » des réglages **par-dessus** la mise
/// à l'échelle du système.
///
/// Le `TextScaler` du système ne peut pas être remplacé par
/// `TextScaler.linear(facteur)` : cela écraserait le réglage d'accessibilité de
/// la plateforme (et sa mise à l'échelle non linéaire, sur Android récent). On
/// multiplie donc le facteur demandé par celui déjà en place.
class ScaledTextScaler extends TextScaler {
  const ScaledTextScaler(this.base, this.factor);

  /// Échelle d'origine (celle du système).
  final TextScaler base;

  /// Facteur supplémentaire choisi dans les réglages (1 = inchangé).
  final double factor;

  @override
  double scale(double fontSize) => base.scale(fontSize) * factor;

  /// Estimation pour le code qui lit encore l'ancien `textScaleFactor`
  /// (déprécié) : exact pour une échelle linéaire, approché sinon.
  ///
  /// La redéfinition est obligatoire (membre abstrait de [TextScaler]) : le
  /// seul autre choix serait de laisser le getter lever `UnimplementedError`,
  /// donc on tait l'avertissement de dépréciation ici.
  // ignore: deprecated_member_use
  @override
  double get textScaleFactor => scale(1);

  @override
  bool operator ==(Object other) =>
      other is ScaledTextScaler && other.base == base && other.factor == factor;

  @override
  int get hashCode => Object.hash(base, factor);

  @override
  String toString() => 'ScaledTextScaler($base × $factor)';
}
