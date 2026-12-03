import 'package:material_ui/material_ui.dart';

import '../mono_font.dart';

/// Affichage d'un secret (mot de passe, clé API).
///
/// Masqué : des pastilles sur **une** ligne (la fin coupée par « … » : leur
/// nombre n'informe de rien et la carte ne doit pas grandir pour rien).
///
/// Révélé : le vrai texte, en chasse fixe et **avec retour à la ligne**.
/// Sur un téléphone, un mot de passe de 40 caractères ne tient pas sur une
/// ligne : avec `maxLines: 1` il finissait en « … » et restait donc illisible
/// au moment précis où on demandait à le voir. Le texte passe maintenant à la
/// ligne (coupure caractère par caractère, un mot de passe n'ayant pas
/// d'espaces) et tient dans la largeur disponible, quelle qu'elle soit.
class SecretText extends StatelessWidget {
  const SecretText({
    super.key,
    required this.value,
    required this.visible,
    this.hiddenStyle = const TextStyle(fontSize: 16),
  });

  /// Valeur du secret (non vide).
  final String value;

  /// `true` = secret révélé, `false` = pastilles.
  final bool visible;

  /// Style des pastilles (le texte révélé a toujours [revealedStyle]).
  final TextStyle hiddenStyle;

  /// Style du secret révélé : chasse fixe (caractères ambigus distinguables,
  /// l/I/1 et O/0), interligne ouvert et corps légèrement réduit pour limiter
  /// le nombre de lignes sur un écran étroit.
  ///
  /// La famille vient de [MonoFont] (sonde au démarrage) : `'monospace'` en
  /// dur laissait le texte **invisible** sur Linux — voir [MonoFont].
  static TextStyle get revealedStyle =>
      MonoFont.style(fontSize: 15, height: 1.4, letterSpacing: 0.5);

  @override
  Widget build(BuildContext context) {
    if (!visible) {
      return Text(
        '•' * value.length,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: hiddenStyle,
      );
    }
    return Text(value, style: revealedStyle, softWrap: true);
  }
}
