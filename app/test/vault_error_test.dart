import 'dart:io';
import 'dart:ui' show Locale;

import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:path/path.dart' as p;

import 'package:magicpassword/l10n/app_localizations.dart';
import 'package:magicpassword/state/vault_controller.dart';
import 'package:magicpassword/state/vault_error.dart';
import 'package:magicpassword/ui/vault_error_text.dart';

import 'support/temp_dir.dart';

/// Tests des erreurs typées du coffre : le contrôleur décrit le fait
/// ([VaultErrorKind]) sans écrire de phrase, l'UI traduit.
///
/// Avant, les messages étaient des chaînes françaises dans le contrôleur : un
/// utilisateur anglophone recevait du français, et rien ne garantissait que le
/// message soit affiché (l'écran de déblocage n'affichait pas `vault.error` du
/// tout : un mauvais mot de passe ne produisait aucun message).
///
/// KDF allégé pour des tests rapides (logique identique au défaut).
const _fastConfig = VaultConfig(kdfMemoryKiB: 16 * 1024);

void main() {
  late Directory tempDir;
  late String vaultPath;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('mp-vault-error');
    vaultPath = p.join(tempDir.path, 'vault.mpvault');
  });

  tearDown(() async => deleteTempDir(tempDir));

  test('coffre absent → VaultErrorKind.missing', () async {
    final ctrl = VaultController(vaultPath: vaultPath);
    await ctrl.unlock('master');

    expect(ctrl.isUnlocked, isFalse);
    expect(ctrl.error?.kind, VaultErrorKind.missing);
    expect(ctrl.error?.detail, isNull);
  });

  test('mot de passe erroné → VaultErrorKind.wrongPassword', () async {
    final vault = await VaultFile.create('master', config: _fastConfig);
    await File(vaultPath).writeAsBytes(await vault.save(), flush: true);

    final ctrl = VaultController(vaultPath: vaultPath);
    await ctrl.unlock('mauvais');

    expect(ctrl.isUnlocked, isFalse);
    expect(ctrl.error?.kind, VaultErrorKind.wrongPassword);
  });

  test('fichier illisible → VaultErrorKind.corrupt (avec détail)', () async {
    final vault = await VaultFile.create('master', config: _fastConfig);
    final bytes = await vault.save();
    // En-tête valide, corps tronqué : le déchiffrement échoue.
    await File(vaultPath).writeAsBytes(
      bytes.sublist(0, bytes.length ~/ 2),
      flush: true,
    );

    final ctrl = VaultController(vaultPath: vaultPath);
    await ctrl.unlock('master');

    expect(ctrl.isUnlocked, isFalse);
    expect(ctrl.error?.kind, VaultErrorKind.corrupt);
    expect(ctrl.error?.detail, isNotNull);
  });

  test('un déverrouillage réussi efface l’erreur', () async {
    final vault = await VaultFile.create('master', config: _fastConfig);
    await File(vaultPath).writeAsBytes(await vault.save(), flush: true);

    final ctrl = VaultController(vaultPath: vaultPath);
    await ctrl.unlock('mauvais');
    expect(ctrl.error, isNotNull);

    await ctrl.unlock('master');
    expect(ctrl.isUnlocked, isTrue);
    expect(ctrl.error, isNull);
  });

  test('vaultErrorText traduit dans les trois langues', () {
    const missing = VaultError(VaultErrorKind.missing);
    const wrong = VaultError(VaultErrorKind.wrongPassword);
    const corrupt = VaultError(VaultErrorKind.corrupt, detail: 'bad hmac');

    final fr = lookupAppLocalizations(const Locale('fr'));
    final en = lookupAppLocalizations(const Locale('en'));
    final de = lookupAppLocalizations(const Locale('de'));

    expect(vaultErrorText(fr, missing), 'Aucun coffre trouvé.');
    expect(vaultErrorText(en, missing), 'No vault found.');
    expect(vaultErrorText(de, missing), 'Kein Tresor gefunden.');

    // Aucune phrase française ne doit fuiter dans les autres langues.
    for (final l10n in [en, de]) {
      expect(vaultErrorText(l10n, wrong), isNot(contains('Mot de passe')));
      expect(vaultErrorText(l10n, missing), isNot(contains('coffre')));
    }

    // Le détail technique est ajouté entre parenthèses, dans les trois langues.
    for (final l10n in [fr, en, de]) {
      final text = vaultErrorText(l10n, corrupt);
      expect(text, contains('bad hmac'));
      expect(text, startsWith(vaultErrorText(l10n, const VaultError(VaultErrorKind.corrupt))));
    }
  });
}
