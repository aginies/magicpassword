import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Garde-fous sur la localisation générée et les bibliothèques de design.
///
/// Ces règles ne se voient pas dans les tests de widgets mais cassent la CI :
/// - les fichiers `lib/l10n/app_localizations*.dart` sont générés par
///   `flutter gen-l10n` ; sur un SDK récent, les `Global*Localizations` qu'ils
///   copient de `flutter_localizations` sont dépréciés et `flutter analyze`
///   échoue (`deprecated_member_use`). L'`header:` de `l10n.yaml` ajoute donc
///   `// ignore_for_file: deprecated_member_use` — une régénération avec un
///   outillage plus ancien le ferait disparaître silencieusement ;
/// - les délégués utilisés par l'app viennent de `lib/l10n/delegates.dart`
///   (types `material_ui` / `cupertino_ui`), jamais de la liste générée, dont
///   les types `flutter_localizations` provoquent « No MaterialLocalizations
///   found » avec les widgets `material_ui` ;
/// - `package:flutter/material.dart` / `cupertino.dart` sont dépréciés depuis
///   Flutter 3.47 (paquets autonomes `material_ui` / `cupertino_ui`).
void main() {
  final libDir = Directory('lib');

  /// Fichiers Dart de `lib/` (récursif).
  List<File> dartFiles() => libDir
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart'))
      .toList();

  /// Fichiers produits par `flutter gen-l10n`.
  List<File> generatedL10n() => dartFiles()
      .where((f) => f.uri.pathSegments.last.startsWith('app_localizations'))
      .toList();

  /// Contenu débarrassé des commentaires : les doc-comments citent
  /// volontairement les API dépréciées pour expliquer la migration.
  String code(File file) => file
      .readAsLinesSync()
      .where((l) => !l.trimLeft().startsWith('//'))
      .join('\n');

  test('l10n.yaml déclare l’en-tête qui éteint deprecated_member_use', () {
    final config = File('l10n.yaml');
    expect(config.existsSync(), isTrue);
    final content = config.readAsStringSync();
    expect(content, contains('header:'));
    expect(
      content,
      contains('ignore_for_file: deprecated_member_use'),
      reason: 'le header doit porter l’ignore, sinon la CI échoue',
    );
  });

  test('les fichiers de localisation générés portent l’en-tête', () {
    final files = generatedL10n();
    expect(
      files,
      isNotEmpty,
      reason: 'aucun fichier app_localizations*.dart sous lib/',
    );
    for (final file in files) {
      final head = file.readAsLinesSync().take(4).join('\n');
      expect(
        head,
        contains('ignore_for_file: deprecated_member_use'),
        reason: '${file.path} doit être régénéré (flutter gen-l10n)',
      );
      expect(
        head,
        contains('GÉNÉRÉ'),
        reason: '${file.path} doit annoncer qu’il est généré',
      );
    }
  });

  test('la liste de délégués générée n’est utilisée nulle part', () {
    final offenders = dartFiles()
        .where((f) => !f.uri.pathSegments.last.startsWith('app_localizations'))
        .where(
          (f) => code(f).contains('AppLocalizations.localizationsDelegates'),
        )
        .map((f) => f.path)
        .toList();
    expect(
      offenders,
      isEmpty,
      reason: 'passer par lib/l10n/delegates.dart (types material_ui)',
    );
  });

  test('aucun fichier n’importe les bibliothèques de design intégrées', () {
    final offenders = <String>[];
    for (final file in dartFiles()) {
      if (file.uri.pathSegments.last.startsWith('app_localizations')) continue;
      for (final line in code(file).split('\n')) {
        final trimmed = line.trim();
        if (!trimmed.startsWith('import ')) continue;
        if (trimmed.contains('package:flutter/material.dart') ||
            trimmed.contains('package:flutter/cupertino.dart')) {
          offenders.add('${file.path} → $trimmed');
        }
      }
    }
    expect(
      offenders,
      isEmpty,
      reason: 'utiliser material_ui / cupertino_ui (Flutter ≥ 3.47)',
    );
  });
}
