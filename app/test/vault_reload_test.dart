import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:path/path.dart' as p;

import 'package:magicpassword/state/vault_controller.dart';

import 'support/temp_dir.dart';

/// Tests of [VaultController.reloadFromDisk]: reloading the vault after an
/// external replacement of the file (sync pull). This is the heart of the fix
/// for "the second device does not see the updates": without a reload the UI
/// stays on the old content and the next save overwrites the pull.
///
/// Light KDF for fast tests (same logic as the default).
const _fastConfig = VaultConfig(kdfMemoryKiB: 16 * 1024);

void main() {
  late Directory tempDir;
  late String vaultPath;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('mp-reload');
    vaultPath = p.join(tempDir.path, 'vault.mpvault');
  });

  tearDown(() async => deleteTempDir(tempDir));

  Future<void> writeVault(String entryTitle, String password) async {
    final vault = await VaultFile.create(password, config: _fastConfig);
    final entry = vault.rootGroup.createEntry();
    entry.title = entryTitle;
    await File(vaultPath).writeAsBytes(await vault.save(), flush: true);
  }

  test('reloadFromDisk replaces the in-memory vault (file changed)', () async {
    await writeVault('Locale', 'master');
    final ctrl = VaultController(vaultPath: vaultPath);
    await ctrl.unlock('master');
    expect(ctrl.isUnlocked, isTrue);
    expect(ctrl.allEntries.map((e) => e.title), contains('Locale'));

    // External replacement of the file (pull of a newer server version, same
    // master password).
    await writeVault('Distante', 'master');

    await ctrl.reloadFromDisk('master');
    expect(ctrl.isUnlocked, isTrue);
    expect(ctrl.allEntries.map((e) => e.title), contains('Distante'));
    expect(ctrl.allEntries.map((e) => e.title), isNot(contains('Locale')));
    // The screen opens on "Favorites" by default: switch to "All" to check that
    // the visible list does reflect the reloaded vault.
    ctrl.setFilter(EntryFilter.all);
    expect(ctrl.visibleEntries.map((e) => e.title), contains('Distante'));
  });

  test('reloadFromDisk while locked → no effect', () async {
    await writeVault('Locale', 'master');
    final ctrl = VaultController(vaultPath: vaultPath);
    // Never unlocked: the reload must do nothing (no error, no KDF).
    await ctrl.reloadFromDisk('master');
    expect(ctrl.isUnlocked, isFalse);
  });

  test('reloadAfterExternalChange: transparent with the retained password', () async {
    await writeVault('Locale', 'master');
    final ctrl = VaultController(vaultPath: vaultPath);
    await ctrl.unlock('master');

    // Sync pull: the file is replaced (same master password).
    await writeVault('Distante', 'master');
    final ok = await ctrl.reloadAfterExternalChange();
    // Transparent reload: no re-lock, new data.
    expect(ok, isTrue);
    expect(ctrl.isUnlocked, isTrue);
    expect(ctrl.allEntries.map((e) => e.title), contains('Distante'));

    // Once locked there is nothing left to do (the next unlock reads the file)
    // — and the password is no longer retained.
    ctrl.lock();
    expect(await ctrl.reloadAfterExternalChange(), isTrue);
    expect(ctrl.isUnlocked, isFalse);
  });

  test('reloadFromDisk with a wrong password → throws, old vault intact', () async {
    await writeVault('Locale', 'master');
    final ctrl = VaultController(vaultPath: vaultPath);
    await ctrl.unlock('master');

    // The file pulled from the server is encrypted with ANOTHER master password
    // (twisted case): the reload fails, the caller locks again.
    await writeVault('Distante', 'autre');
    await expectLater(
      ctrl.reloadFromDisk('master'),
      throwsA(isA<WrongPasswordException>()),
    );
    // The old in-memory vault is still usable.
    expect(ctrl.isUnlocked, isTrue);
    expect(ctrl.allEntries.map((e) => e.title), contains('Locale'));
  });
}
