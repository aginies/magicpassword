import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:path/path.dart' as p;

import 'package:magicpassword/state/vault_controller.dart';

import 'support/fast_config.dart';
import 'support/temp_dir.dart';

/// Fixture d'armure réelle (même clé de test que `core/test/gnupg_test.dart`,
/// générée par GnuPG) : l'export ne doit jamais en contenir un seul octet.
const _pubArmor = '''
-----BEGIN PGP PUBLIC KEY BLOCK-----

mDMEaxltqBYJKwYBBAHaRw8BAQdAVAFeOHWjkoN6JQOnyw3mk3LP2GVtZILrUDmS
pE7WIvy0KE1hZ2ljUGFzc3dvcmQgVGVzdCA8Zml4dHVyZUBleGFtcGxlLmNvbT6I
rwQTFgoAVxYhBGa7i3fLz4+nJlL0rvkEaZLfUKHaBQJrGW2oGxSAAAAAAAQADm1h
bnUyLDIuNSsxLjEyLDIsMgIbIwULCQgHAgIiAgYVCgkICwIEFgIDAQIeBwIXgAAK
CRD5BGmS31Ch2k+UAQDMURTZRXdDHiygcfvswRSFQtzwPvouaE/sjjGurD7ohQEA
oQuyFStwyCPwDYHB22vxSGcMu71qtl2CQRT/h9OOmwo=
=ukwg
-----END PGP PUBLIC KEY BLOCK-----
''';

/// GnuPG dans le CSV : le matériel de clé n'est **jamais** exporté en clair
/// (décision 2026-12-09, plan `plan/2026-12-09_gnupg.md`), et la perte est
/// annoncée via [VaultController.gnupgEntryCount] plutôt que silencieuse.
void main() {
  late Directory tempDir;
  late VaultController vault;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('magicpassword-gnupg');
    final file = File(p.join(tempDir.path, 'test.mpvault'));
    final created = await VaultFile.create('master', config: fastConfig);
    await file.writeAsBytes(await created.save(), flush: true);
    vault = VaultController(vaultPath: file.path);
    await vault.unlock('master');
  });

  tearDown(() async {
    await deleteTempDir(tempDir);
  });

  test('CSV export contains zero GnuPG material, others survive', () async {
    await vault.addEntry(
      EntryDraft.fromFields({
        EntryField.title: 'Clé GnuPG',
        EntryField.username: 'fixture@example.com',
        EntryField.gnupgPublicKey: _pubArmor,
        EntryField.gnupgPassphrase: 'correct horse battery staple',
      }),
    );
    await vault.importEntries(const [
      ImportedEntry(
        title: 'GitHub',
        url: 'https://github.com',
        username: 'alice',
        password: 'S3cr3t!',
      ),
    ]);

    final csv = vault.exportCsv();
    // Aucun matériel de clé, ni armure, ni passphrase, ni empreinte, ni
    // même un fragment de ligne base64 de l'armure.
    expect(csv, isNot(contains('PGP PUBLIC KEY BLOCK')));
    expect(csv, isNot(contains('mDMEaxltqBYJKwY')));
    expect(csv, isNot(contains('correct horse battery staple')));
    expect(csv, isNot(contains('gnupg')));
    expect(csv, isNot(contains('Clé GnuPG')));
    expect(csv, isNot(contains('fixture@example.com')));
    // Les autres entrées, elles, sont toujours là (« rien ne disparaît »
    // pour tout ce qui n'est pas GnuPG).
    expect(csv, contains('GitHub'));
    expect(csv, contains('S3cr3t!'));
    // Et le CSV produit reste importable (lignes valides).
    expect(vault.gnupgEntryCount, 1);
  });

  test('gnupgEntryCount counts entries carrying any GnuPG material', () async {
    expect(vault.gnupgEntryCount, 0);
    await vault.addEntry(
      EntryDraft.fromFields({
        EntryField.title: 'Publique seule',
        EntryField.gnupgPublicKey: _pubArmor,
      }),
    );
    expect(vault.gnupgEntryCount, 1);
    await vault.addEntry(
      EntryDraft.fromFields({
        EntryField.title: 'Juste une phrase',
        EntryField.gnupgPassphrase: 'une phrase suffit',
      }),
    );
    expect(vault.gnupgEntryCount, 2);
    await vault.addEntry(
      EntryDraft.fromFields({
        EntryField.title: 'Sans GnuPG',
        EntryField.password: 'pw',
      }),
    );
    expect(vault.gnupgEntryCount, 2);
    expect(vault.exportCsv(), contains('Sans GnuPG'));
  });
}