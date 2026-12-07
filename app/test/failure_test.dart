import 'dart:io';
import 'dart:ui' show Locale;

import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:path/path.dart' as p;

import 'package:magicpassword/l10n/app_localizations.dart';
import 'package:magicpassword/state/vault_controller.dart';
import 'package:magicpassword/state/failure.dart';
import 'package:magicpassword/ui/failure_text.dart';

import 'support/fast_config.dart';
import 'support/temp_dir.dart';

/// Tests of the typed vault errors: the controller describes the fact
/// ([FailureKind]) without writing a sentence, the UI translates it.
///
/// Previously the messages were French strings in the controller: an English
/// speaking user got French, and nothing guaranteed the message was displayed
/// (the unlock screen did not show `vault.error` at all: a wrong password
/// produced no message whatsoever).
void main() {
  late Directory tempDir;
  late String vaultPath;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('mp-vault-error');
    vaultPath = p.join(tempDir.path, 'vault.mpvault');
  });

  tearDown(() async => deleteTempDir(tempDir));

  test('missing vault → FailureKind.vaultMissing', () async {
    final ctrl = VaultController(vaultPath: vaultPath);
    await ctrl.unlock('master');

    expect(ctrl.isUnlocked, isFalse);
    expect(ctrl.error?.kind, FailureKind.vaultMissing);
    expect(ctrl.error?.detail, isEmpty);
  });

  test('wrong password → FailureKind.vaultWrongPassword', () async {
    final vault = await VaultFile.create('master', config: fastConfig);
    await File(vaultPath).writeAsBytes(await vault.save(), flush: true);

    final ctrl = VaultController(vaultPath: vaultPath);
    await ctrl.unlock('mauvais');

    expect(ctrl.isUnlocked, isFalse);
    expect(ctrl.error?.kind, FailureKind.vaultWrongPassword);
  });

  test('unreadable file → FailureKind.vaultCorrupt (with a detail)', () async {
    final vault = await VaultFile.create('master', config: fastConfig);
    final bytes = await vault.save();
    // Valid header, truncated body: decryption fails.
    await File(vaultPath)
        .writeAsBytes(bytes.sublist(0, bytes.length ~/ 2), flush: true);

    final ctrl = VaultController(vaultPath: vaultPath);
    await ctrl.unlock('master');

    expect(ctrl.isUnlocked, isFalse);
    expect(ctrl.error?.kind, FailureKind.vaultCorrupt);
    expect(ctrl.error?.detail, isNotNull);
  });

  test('a successful unlock clears the error', () async {
    final vault = await VaultFile.create('master', config: fastConfig);
    await File(vaultPath).writeAsBytes(await vault.save(), flush: true);

    final ctrl = VaultController(vaultPath: vaultPath);
    await ctrl.unlock('mauvais');
    expect(ctrl.error, isNotNull);

    await ctrl.unlock('master');
    expect(ctrl.isUnlocked, isTrue);
    expect(ctrl.error, isNull);
  });

  test('failureText traduit dans les trois langues', () {
    final missing = Failure(FailureKind.vaultMissing);
    final wrong = Failure(FailureKind.vaultWrongPassword);
    final corrupt = Failure(FailureKind.vaultCorrupt, 'bad hmac');

    final fr = lookupAppLocalizations(const Locale('fr'));
    final en = lookupAppLocalizations(const Locale('en'));
    final de = lookupAppLocalizations(const Locale('de'));

    expect(failureText(fr, missing), 'Aucun coffre trouvé.');
    expect(failureText(en, missing), 'No vault found.');
    expect(failureText(de, missing), 'Kein Tresor gefunden.');

    // No French sentence may leak into the other languages.
    for (final l10n in [en, de]) {
      expect(failureText(l10n, wrong), isNot(contains('Mot de passe')));
      expect(failureText(l10n, missing), isNot(contains('coffre')));
    }

    // The technical detail is appended in parentheses, in all three languages.
    for (final l10n in [fr, en, de]) {
      final text = failureText(l10n, corrupt);
      expect(text, contains('bad hmac'));
      expect(
        text,
        startsWith(
          failureText(l10n, Failure(FailureKind.vaultCorrupt)),
        ),
      );
    }
  });
}
