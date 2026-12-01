import 'dart:math';

/// Générateur de mots de passe aléatoires (source : [Random.secure]).
class PasswordGenerator {
  const PasswordGenerator({
    this.length = 20,
    this.includeLower = true,
    this.includeUpper = true,
    this.includeDigits = true,
    this.includeSymbols = true,
    this.excludeAmbiguous = false,
  }) : assert(length >= 4, 'length must be >= 4');

  static const String lower = 'abcdefghijklmnopqrstuvwxyz';
  static const String upper = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ';
  static const String digits = '0123456789';
  static const String symbols = '!@#\$%^&*()-_=+[]{};:,.<>?/~';
  static const String ambiguous = 'Il1O0oB8S5Z2';

  final int length;
  final bool includeLower;
  final bool includeUpper;
  final bool includeDigits;
  final bool includeSymbols;
  final bool excludeAmbiguous;

  /// Caractères du jeu de génération.
  String get _alphabet {
    final sb = StringBuffer();
    void add(String set) {
      if (excludeAmbiguous) {
        for (final c in set.split('')) {
          if (!ambiguous.contains(c)) sb.write(c);
        }
      } else {
        sb.write(set);
      }
    }

    if (includeLower) add(lower);
    if (includeUpper) add(upper);
    if (includeDigits) add(digits);
    if (includeSymbols) add(symbols);
    return sb.toString();
  }

  /// Génère un mot de passe de [length] caractères.
  ///
  /// Garantit au moins un caractère de chaque famille activée (si
  /// [length] ≥ nombre de familles activées).
  String generate([Random? random]) {
    final rng = random ?? Random.secure();
    final alphabet = _alphabet;
    if (alphabet.isEmpty) {
      throw StateError('empty alphabet: enable at least one character set');
    }
    if (length < 4) {
      throw ArgumentError.value(length, 'length', 'must be >= 4');
    }

    final lists = <String>[
      if (includeLower) lower,
      if (includeUpper) upper,
      if (includeDigits) digits,
      if (includeSymbols) symbols,
    ].map((s) => excludeAmbiguous
            ? s.split('').where((c) => !ambiguous.contains(c)).join()
            : s)
        .where((s) => s.isNotEmpty)
        .toList();

    final chars = <int>[];
    // Un caractère garanti par famille (sans remplacement d'ambigus).
    for (final list in lists) {
      if (chars.length >= length) break;
      chars.add(list.codeUnitAt(rng.nextInt(list.length)));
    }
    while (chars.length < length) {
      chars.add(alphabet.codeUnitAt(rng.nextInt(alphabet.length)));
    }
    // Mélange de Fisher-Yates.
    for (var i = chars.length - 1; i > 0; i--) {
      final j = rng.nextInt(i + 1);
      final tmp = chars[i];
      chars[i] = chars[j];
      chars[j] = tmp;
    }
    return String.fromCharCodes(chars);
  }
}
