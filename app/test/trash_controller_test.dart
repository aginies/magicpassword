import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:path/path.dart' as p;

import 'package:magicpassword/state/vault_controller.dart';

import 'support/temp_dir.dart';

/// Tests de la corbeille côté contrôleur : compteur, liste, restauration,
/// suppression définitive et vidage (chacun sauvegarde le fichier).
const _fastConfig = VaultConfig(kdfMemoryKiB: 16 * 1024);

void main() {
  late Directory tempDir;
  late String vaultPath;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('mp-trash');
    vaultPath = p.join(tempDir.path, 'vault.mpvault');
  });

  tearDown(() async => deleteTempDir(tempDir));

  /// Coffre : groupe « Sites » (entrée « GitHub ») + entrée « Banque » à la
  /// racine.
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

  test('trashCount : 0 sans corbeille, puis 1 après suppression', () async {
    final ctrl = await makeVault();
    expect(ctrl.trashCount, 0);
    expect(ctrl.trashEntries, isEmpty);

    await ctrl.deleteEntry(ctrl.allEntries.firstWhere((e) => e.title == 'GitHub'));
    expect(ctrl.trashCount, 1);
    expect(ctrl.trashEntries.map((e) => e.title), ['GitHub']);
    // La vue normale ne l'affiche plus.
    expect(ctrl.allEntries.map((e) => e.title), ['Banque']);
  });

  test('trashOriginalPath : le groupe d\'origine (vide pour la racine)',
      () async {
    final ctrl = await makeVault();

    await ctrl.deleteEntry(ctrl.allEntries.firstWhere((e) => e.title == 'GitHub'));
    expect(ctrl.trashOriginalPath(ctrl.trashEntries.single), 'Sites');

    await ctrl.deleteEntry(ctrl.allEntries.firstWhere((e) => e.title == 'Banque'));
    final banque = ctrl.trashEntries.firstWhere((e) => e.title == 'Banque');
    expect(ctrl.trashOriginalPath(banque), ''); // racine
  });

  test('restoreEntry : retourne l\'entrée et met à jour le compteur',
      () async {
    final ctrl = await makeVault();

    await ctrl.deleteEntry(ctrl.allEntries.firstWhere((e) => e.title == 'GitHub'));
    expect(ctrl.trashCount, 1);

    await ctrl.restoreEntry(ctrl.trashEntries.single);

    expect(ctrl.trashCount, 0);
    expect(ctrl.trashEntries, isEmpty);
    // De retour dans « Sites ».
    final restored = ctrl.allEntries.firstWhere((e) => e.title == 'GitHub');
    expect(restored.group?.name, 'Sites');
  });

  test('deleteEntryPermanently : efface l\'entrée définitivement', () async {
    final ctrl = await makeVault();

    await ctrl.deleteEntry(ctrl.allEntries.firstWhere((e) => e.title == 'GitHub'));
    await ctrl.deleteEntryPermanently(ctrl.trashEntries.single);

    expect(ctrl.trashCount, 0);
    expect(ctrl.allEntries.map((e) => e.title), ['Banque']);
  });

  test('emptyTrash : vide la corbeille', () async {
    final ctrl = await makeVault();

    await ctrl.deleteEntry(ctrl.allEntries.firstWhere((e) => e.title == 'GitHub'));
    await ctrl.deleteEntry(ctrl.allEntries.firstWhere((e) => e.title == 'Banque'));
    expect(ctrl.trashCount, 2);

    await ctrl.emptyTrash();

    expect(ctrl.trashCount, 0);
    expect(ctrl.allEntries, isEmpty);
  });

  test('verrouillé → compteur et liste vides', () async {
    final ctrl = await makeVault();
    ctrl.lock();
    expect(ctrl.trashCount, 0);
    expect(ctrl.trashEntries, isEmpty);
  });

  test('la corbeille est persistée (reopen)', () async {
    final ctrl = await makeVault();
    await ctrl.deleteEntry(ctrl.allEntries.firstWhere((e) => e.title == 'GitHub'));
    ctrl.lock();

    final ctrl2 = VaultController(vaultPath: vaultPath);
    await ctrl2.unlock('master');
    expect(ctrl2.trashCount, 1);
    expect(ctrl2.trashEntries.map((e) => e.title), ['GitHub']);
    expect(ctrl2.trashOriginalPath(ctrl2.trashEntries.single), 'Sites');
  });
}
