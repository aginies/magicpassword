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

/// Tests of the typed vault errors: the controller describes the fact
/// ([VaultErrorKind]) without writing a sentence, the UI translates it.
///
/// Previously the messages were French strings in the controller: an English
/// speaking user got French, and nothing guaranteed the message was displayed
/// (the unlock screen did not show `vault.error` at all: a wrong password
/// produced no message whatsoever).
///
/// Light KDF for fast tests (same logic as the default).
const _fastConfig = VaultConfig(kdfMemoryKiB: 16 * 1024);

void main() {
  late Directory tempDir;
  late String vaultPath;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('mp-vault-error');
    vaultPath = p.join(tempDir.path, 'vault.mpvault');
  });

  tearDown(() async => deleteTempDir(tempDir));

  test('missing vault → VaultErrorKind.missing', () async {
    final ctrl = VaultController(vaultPath: vaultPath);
    await ctrl.unlock('master');

    expect(ctrl.isUnlocked, isFalse);
    expect(ctrl.error?.kind, VaultErrorKind.missing);
    expect(ctrl.error?.detail, isNull);
  });

  test('wrong password → VaultErrorKind.wrongPassword', () async {
    final vault = await VaultFile.create('master', config: _fastConfig);
    await File(vaultPath).writeAsBytes(await vault.save(), flush: true);

    final ctrl = VaultController(vaultPath: vaultPath);
    await ctrl.unlock('mauvais');

    expect(ctrl.isUnlocked, isFalse);
    expect(ctrl.error?.kind, VaultErrorKind.wrongPassword);
  });

  test('unreadable file → VaultErrorKind.corrupt (with a detail)', () async {
    final vault = await VaultFile.create('master', config: _fastConfig);
    final bytes = await vault.save();
    // Valid header, truncated body: decryption fails.
    await File(vaultPath)
        .writeAsBytes(bytes.sublist(0, bytes.length ~/ 2), flush: true);

    final ctrl = VaultController(vaultPath: vaultPath);
    await ctrl.unlock('master');

    expect(ctrl.isUnlocked, isFalse);
    expect(ctrl.error?.kind, VaultErrorKind.corrupt);
    expect(ctrl.error?.detail, isNotNull);
  });

  test('a successful unlock clears the error', () async {
    final vault = await VaultFile.create('master', config: _fastConfig);
    await File(vaultPath).writeAsBytes(await vault.save(), flush: true);

    final ctrl = VaultController(vaultPath: vaultPath);
    await ctrl.unlock('mauvais');
    expect(ctrl.error, isNotNull);

    await ctrl.unlock('master');
    expect(ctrl.isUnlocked, isTrue);
    expect(ctrl.error, isNull);
  });

  test('vaultErrorText translates in the three languages', () {
    const missing = VaultError(VaultErrorKind.missing);
    const wrong = VaultError(VaultErrorKind.wrongPassword);
    const corrupt = VaultError(VaultErrorKind.corrupt, detail: 'bad hmac');

    final fr = lookupAppLocalizations(const Locale('fr'));
    final en = lookupAppLocalizations(const Locale('en'));
    final de = lookupAppLocalizations(const Locale('de'));

    expect(vaultErrorText(fr, missing), 'Aucun coffre trouvé.');
    expect(vaultErrorText(en, missing), 'No vault found.');
    expect(vaultErrorText(de, missing), 'Kein Tresor gefunden.');

    // No French sentence may leak into the other languages.
    for (final l10n in [en, de]) {
      expect(vaultErrorText(l10n, wrong), isNot(contains('Mot de passe')));
      expect(vaultErrorText(l10n, missing), isNot(contains('coffre')));
    }

    // The technical detail is appended in parentheses, in all three languages.
    for (final l10n in [fr, en, de]) {
      final text = vaultErrorText(l10n, corrupt);
      expect(text, contains('bad hmac'));
      expect(
        text,
        startsWith(
          vaultErrorText(l10n, const VaultError(VaultErrorKind.corrupt)),
        ),
      );
    }
  });
}
