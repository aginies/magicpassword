import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Garde-fou de parité entre les ARB de l'app.
///
/// `flutter gen-l10n` ne fait que *signaler* les clés manquantes d'une langue :
/// une traduction oubliée passe donc inaperçue tant que personne ne regarde le
/// log de build, et l'utilisateur germanophone voit du français (le repli est
/// la langue par défaut) sans que la CI bronche.
///
/// Ce test compare les jeux de clés des trois ARB et vérifie que :
///   1. `@@locale` correspond au nom de fichier ;
///   2. chaque langue a exactement les mêmes clés que la référence (`fr`) —
///      ni manquante, ni en trop ;
///   3. aucun message n'est vide ;
///   4. chaque clé à placeholders utilise les mêmes placeholders partout
///      (`{count}` traduit en `{cont}` casse silencieusement le rendu).
///
/// Même modèle que `extension/test/i18n.test.ts` côté extension.
void main() {
  final l10nDir = Directory('lib/l10n');

  /// ARB de l'app, indexés par code de langue (`lib/l10n/app_<code>.arb`).
  Map<String, Map<String, Object?>> loadArbs() {
    final arbs = <String, Map<String, Object?>>{};
    final files = l10nDir
        .listSync()
        .whereType<File>()
        .where((f) => RegExp(r'app_[a-z]{2}\.arb$').hasMatch(f.path))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    for (final file in files) {
      final code = RegExp(r'app_([a-z]{2})\.arb$').firstMatch(file.path)![1]!;
      arbs[code] = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
    }
    return arbs;
  }

  /// Messages d'un ARB (les clés `@…` sont des métadonnées, pas des messages).
  Map<String, String> messages(Map<String, Object?> arb) => {
    for (final e in arb.entries)
      if (!e.key.startsWith('@')) e.key: e.value! as String,
  };

  /// Placeholders d'un message ICU (`{count}`, `{count, plural, …}`…).
  Set<String> placeholders(String message) => RegExp(
    r'\{([A-Za-z][A-Za-z0-9_]*)[,}]',
  ).allMatches(message).map((m) => m[1]!).toSet();

  test('chaque ARB déclare bien sa locale', () {
    final arbs = loadArbs();
    expect(arbs.keys, containsAll(const ['en', 'fr', 'de']));
    for (final e in arbs.entries) {
      expect(e.value['@@locale'], e.key, reason: '${e.key} : @@locale faux');
    }
  });

  test('les trois langues ont exactement les mêmes clés', () {
    final arbs = loadArbs();
    final reference = messages(arbs['fr']!);

    for (final code in arbs.keys.where((c) => c != 'fr')) {
      final other = messages(arbs[code]!);
      final missing = reference.keys.where((k) => !other.containsKey(k));
      final extra = other.keys.where((k) => !reference.containsKey(k));

      expect(
        missing,
        isEmpty,
        reason: '$code : clés absentes de app_$code.arb → ${missing.join(', ')}',
      );
      expect(
        extra,
        isEmpty,
        reason: '$code : clés en trop dans app_$code.arb → ${extra.join(', ')}',
      );
      expect(other.length, reference.length, reason: '$code : compte de clés');
    }
  });

  test('aucun message vide', () {
    for (final e in loadArbs().entries) {
      final empty = messages(
        e.value,
      ).entries.where((m) => m.value.trim().isEmpty).map((m) => m.key);
      expect(
        empty,
        isEmpty,
        reason: '${e.key} : messages vides → ${empty.join(', ')}',
      );
    }
  });

  test('mêmes placeholders dans toutes les langues', () {
    final arbs = loadArbs();
    final reference = messages(arbs['fr']!);

    for (final code in arbs.keys.where((c) => c != 'fr')) {
      final other = messages(arbs[code]!);
      for (final key in reference.keys.where(other.containsKey)) {
        expect(
          placeholders(other[key]!),
          placeholders(reference[key]!),
          reason: '$code : placeholders de « $key »',
        );
      }
    }
  });
}
