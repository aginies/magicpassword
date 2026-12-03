import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:path/path.dart' as p;

import 'package:magicpassword/state/vault_controller.dart';

import 'support/temp_dir.dart';

/// Tests des calculs de filtres du contrôleur : le filtre « Faibles » fait
/// son calcul zxcvbn dans un isolate de fond (un gros coffre gelait le
/// thread UI — zxcvbn coûte 0,2–0,8 ms par mot de passe, bien plus pour les
/// longs), résultat mémoïsé dans une carte mot de passe → faible ; et le
/// compteur « Réutilisés » de la puce de filtre.
const _fastConfig = VaultConfig(kdfMemoryKiB: 16 * 1024);

/// Attend la fin du calcul zxcvbn en fond, en interrogeant
/// [VaultController.isFiltering].
///
/// Le calcul est déclenché par les mutations (`setFilter`, changement de
/// données), plus par la lecture de [VaultController.visibleEntries] : le
/// getter est pur.
Future<void> waitForWeakMap(VaultController ctrl) async {
  for (var i = 0; i < 500; i++) {
    if (!ctrl.isFiltering) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail('le calcul zxcvbn en fond n’a pas terminé');
}

void main() {
  late Directory tempDir;
  late String vaultPath;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('mp-weak');
    vaultPath = p.join(tempDir.path, 'vault.mpvault');
  });

  tearDown(() async => deleteTempDir(tempDir));

  Future<VaultController> makeVault() async {
    final vault = await VaultFile.create('master', config: _fastConfig);
    vault.rootGroup.createEntry()
      ..title = 'Faible'
      ..entryType = 'web'
      ..password = 'password'; // top-10 commun → très faible
    vault.rootGroup.createEntry()
      ..title = 'Fort'
      ..entryType = 'web'
      ..password = 'Tr0ub4dour&Gr33n!9552'; // aléatoire → fort
    vault.rootGroup.createEntry()
      ..title = 'Sans mdp'
      ..entryType = 'identity'
      ..fullName = 'Jane Doe';
    await File(vaultPath).writeAsBytes(await vault.save(), flush: true);
    final ctrl = VaultController(vaultPath: vaultPath);
    await ctrl.unlock('master');
    return ctrl;
  }

  test('filtre « faibles » : calcul en fond, puis seuls les mdp faibles',
      () async {
    final ctrl = await makeVault();

    ctrl.setFilter(EntryFilter.weak);
    // Pendant que l'isolate travaille : liste vide + isFiltering vrai.
    expect(ctrl.isFiltering, isTrue);
    expect(ctrl.visibleEntries, isEmpty);

    await waitForWeakMap(ctrl);
    expect(ctrl.visibleEntries.map((e) => e.title), ['Faible']);
  });

  test('re-basculer le filtre ne recalcule pas (carte mémoïsée)', () async {
    final ctrl = await makeVault();
    ctrl.setFilter(EntryFilter.weak);
    await waitForWeakMap(ctrl);
    expect(ctrl.visibleEntries.map((e) => e.title), ['Faible']);

    // Retour à « tous » puis « faibles » : les données n'ont pas changé,
    // la carte est encore valide → pas de nouveau calcul, liste immédiate.
    ctrl.setFilter(EntryFilter.all);
    expect(ctrl.visibleEntries, hasLength(3));
    ctrl.setFilter(EntryFilter.weak);
    expect(ctrl.isFiltering, isFalse);
    expect(ctrl.visibleEntries.map((e) => e.title), ['Faible']);
  });

  test('une mutation invalide la carte et relance le calcul', () async {
    final ctrl = await makeVault();
    ctrl.setFilter(EntryFilter.weak);
    await waitForWeakMap(ctrl);
    expect(ctrl.visibleEntries.map((e) => e.title), ['Faible']);

    // Suppression de l'entrée faible : la carte est obsolète, le filtre
    // doit se vider après le recalcul (et non garder l'ancienne liste).
    final weak = ctrl.allEntries.firstWhere((e) => e.title == 'Faible');
    await ctrl.deleteEntry(weak);
    await waitForWeakMap(ctrl);
    expect(ctrl.visibleEntries, isEmpty);
  });

  test('les getters de liste ne déclenchent aucun calcul ni notification',
      () async {
    final ctrl = await makeVault();
    ctrl.setFilter(EntryFilter.weak);
    await waitForWeakMap(ctrl);

    var notifications = 0;
    ctrl.addListener(() => notifications++);

    // Lectures répétées : aucune ne doit lancer d'isolate ni notifier (un
    // getter lu pendant `build` ne doit pas produire d'effet de bord).
    for (var i = 0; i < 10; i++) {
      ctrl.visibleEntries;
      ctrl.reusedGroups;
      ctrl.reusedCount;
      ctrl.isFiltering;
    }
    expect(notifications, 0);
    expect(ctrl.isFiltering, isFalse);
  });

  group('compteur « réutilisés » (puce de filtre)', () {
    test('compte les entrées au mot de passe partagé', () async {
      final vault = await VaultFile.create('master', config: _fastConfig);
      vault.rootGroup.createEntry()
        ..title = 'A'
        ..password = 'partagé-123456';
      vault.rootGroup.createEntry()
        ..title = 'B'
        ..password = 'partagé-123456';
      vault.rootGroup.createEntry()
        ..title = 'C'
        ..password = 'unique-654321';
      await File(vaultPath).writeAsBytes(await vault.save(), flush: true);
      final ctrl = VaultController(vaultPath: vaultPath);
      await ctrl.unlock('master');

      // A et B partagent leur mot de passe ; C est unique.
      expect(ctrl.reusedCount, 2);

      // Supprimer l'une des deux : plus aucun mot de passe partagé.
      await ctrl.deleteEntry(
        ctrl.allEntries.firstWhere((e) => e.title == 'A'),
      );
      expect(ctrl.reusedCount, 0);
    });

    test('verrouillé → 0', () async {
      final vault = await VaultFile.create('master', config: _fastConfig);
      vault.rootGroup.createEntry()
        ..title = 'A'
        ..password = 'x';
      await File(vaultPath).writeAsBytes(await vault.save(), flush: true);
      final ctrl = VaultController(vaultPath: vaultPath);
      expect(ctrl.reusedCount, 0);
    });
  });

  group('compteur « filtrés » (puce « Tous » pendant une recherche)', () {
    test('sans recherche : le total ; avec : les correspondances', () async {
      final vault = await VaultFile.create('master', config: _fastConfig);
      vault.rootGroup.createEntry()
        ..title = 'GitHub'
        ..url = 'https://github.com'
        ..password = 'pw-1234';
      vault.rootGroup.createEntry()
        ..title = 'GitLab'
        ..url = 'https://gitlab.com'
        ..password = 'pw-5678';
      vault.rootGroup.createEntry()
        ..title = 'Banque'
        ..url = 'https://banque.fr'
        ..password = 'pw-9012';
      await File(vaultPath).writeAsBytes(await vault.save(), flush: true);
      final ctrl = VaultController(vaultPath: vaultPath);
      await ctrl.unlock('master');

      expect(ctrl.searchMatchCount, 3); // sans recherche = total

      ctrl.setSearchQuery('git'); // GitHub + GitLab
      expect(ctrl.searchMatchCount, 2);

      ctrl.setSearchQuery('banque fr'); // Banque (titre + URL)
      expect(ctrl.searchMatchCount, 1);

      ctrl.setSearchQuery('inexistant');
      expect(ctrl.searchMatchCount, 0);

      ctrl.setSearchQuery(''); // retour au total
      expect(ctrl.searchMatchCount, 3);
    });

    test('verrouillé → 0', () async {
      final vault = await VaultFile.create('master', config: _fastConfig);
      await File(vaultPath).writeAsBytes(await vault.save(), flush: true);
      final ctrl = VaultController(vaultPath: vaultPath);
      expect(ctrl.searchMatchCount, 0);
    });
  });
}
