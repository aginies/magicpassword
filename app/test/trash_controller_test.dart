import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:path/path.dart' as p;

import 'package:magicpassword/state/vault_controller.dart';

import 'support/temp_dir.dart';

/// Controller-side recycle-bin tests: counter, list, restore, permanent delete
/// and emptying (each one saves the file).
const _fastConfig = VaultConfig(kdfMemoryKiB: 16 * 1024);

void main() {
  late Directory tempDir;
  late String vaultPath;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('mp-trash');
    vaultPath = p.join(tempDir.path, 'vault.mpvault');
  });

  tearDown(() async => deleteTempDir(tempDir));

  /// Vault: a "Sites" group (entry "GitHub") + a "Banque" entry at the root.
  Future<VaultController> makeVault() async {
    final vault = await VaultFile.create('master', config: _fastConfig);
    final sites = vault.rootGroup.createGroup('Sites');
    sites.createEntry()
      ..title = 'GitHub'
      ..password = 'pw-1';
    vault.rootGroup.createEntry()
      ..title = 'Banque'
      ..password = 'pw-2';
    await File(vaultPath).writeAsBytes(await vault.save(), flush: true);
    final ctrl = VaultController(vaultPath: vaultPath);
    await ctrl.unlock('master');
    return ctrl;
  }

  test('trashCount: 0 without a bin, then 1 after a deletion', () async {
    final ctrl = await makeVault();
    expect(ctrl.trashCount, 0);
    expect(ctrl.trashEntries, isEmpty);

    await ctrl.deleteEntry(
      ctrl.allEntries.firstWhere((e) => e.title == 'GitHub'),
    );
    expect(ctrl.trashCount, 1);
    expect(ctrl.trashEntries.map((e) => e.title), ['GitHub']);
    // The normal view no longer shows it.
    expect(ctrl.allEntries.map((e) => e.title), ['Banque']);
  });

  test('trashOriginalPath: the original group (empty for the root)', () async {
    final ctrl = await makeVault();

    await ctrl.deleteEntry(
      ctrl.allEntries.firstWhere((e) => e.title == 'GitHub'),
    );
    expect(ctrl.trashOriginalPath(ctrl.trashEntries.single), 'Sites');

    await ctrl.deleteEntry(
      ctrl.allEntries.firstWhere((e) => e.title == 'Banque'),
    );
    final banque = ctrl.trashEntries.firstWhere((e) => e.title == 'Banque');
    expect(ctrl.trashOriginalPath(banque), ''); // root
  });

  test('restoreEntry: brings the entry back and updates the counter', () async {
    final ctrl = await makeVault();

    await ctrl.deleteEntry(
      ctrl.allEntries.firstWhere((e) => e.title == 'GitHub'),
    );
    expect(ctrl.trashCount, 1);

    await ctrl.restoreEntry(ctrl.trashEntries.single);

    expect(ctrl.trashCount, 0);
    expect(ctrl.trashEntries, isEmpty);
    // Back into "Sites".
    final restored = ctrl.allEntries.firstWhere((e) => e.title == 'GitHub');
    expect(restored.group?.name, 'Sites');
  });

  test('deleteEntryPermanently: erases the entry for good', () async {
    final ctrl = await makeVault();

    await ctrl.deleteEntry(
      ctrl.allEntries.firstWhere((e) => e.title == 'GitHub'),
    );
    await ctrl.deleteEntryPermanently(ctrl.trashEntries.single);

    expect(ctrl.trashCount, 0);
    expect(ctrl.allEntries.map((e) => e.title), ['Banque']);
  });

  test('emptyTrash: empties the bin', () async {
    final ctrl = await makeVault();

    await ctrl.deleteEntry(
      ctrl.allEntries.firstWhere((e) => e.title == 'GitHub'),
    );
    await ctrl.deleteEntry(
      ctrl.allEntries.firstWhere((e) => e.title == 'Banque'),
    );
    expect(ctrl.trashCount, 2);

    await ctrl.emptyTrash();

    expect(ctrl.trashCount, 0);
    expect(ctrl.allEntries, isEmpty);
  });

  test('locked → empty counter and list', () async {
    final ctrl = await makeVault();
    ctrl.lock();
    expect(ctrl.trashCount, 0);
    expect(ctrl.trashEntries, isEmpty);
  });

  test('the bin is persisted (reopen)', () async {
    final ctrl = await makeVault();
    await ctrl.deleteEntry(
      ctrl.allEntries.firstWhere((e) => e.title == 'GitHub'),
    );
    ctrl.lock();

    final ctrl2 = VaultController(vaultPath: vaultPath);
    await ctrl2.unlock('master');
    expect(ctrl2.trashCount, 1);
    expect(ctrl2.trashEntries.map((e) => e.title), ['GitHub']);
    expect(ctrl2.trashOriginalPath(ctrl2.trashEntries.single), 'Sites');
  });
}
