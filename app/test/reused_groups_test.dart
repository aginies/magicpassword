import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword/state/vault_controller.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:path/path.dart' as p;

import 'support/temp_dir.dart';

/// Tests du regroupement de l'onglet « Réutilisés » : les entrées qui
/// partagent le même mot de passe doivent former un groupe (rendu sous un
/// en-tête dans l'UI), et non rester dispersées dans la liste.
const _fastConfig = VaultConfig(kdfMemoryKiB: 16 * 1024);

void main() {
  late Directory tempDir;
  late String vaultPath;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('mp-reused');
    vaultPath = p.join(tempDir.path, 'vault.mpvault');
  });

  tearDown(() async => deleteTempDir(tempDir));

  /// Coffre : deux entrées partageant « partagé-1 », trois partageant
  /// « partagé-2 », une unique, et une sans mot de passe.
  Future<VaultController> makeVault() async {
    final vault = await VaultFile.create('master', config: _fastConfig);
    void add(String title, String? password, {String user = ''}) {
      vault.rootGroup.createEntry()
        ..title = title
        ..entryType = 'web'
        ..username = user
        ..password = password;
    }

    add('Delta', 'partagé-1');
    add('Alpha', 'partagé-1');
    add('Zulu', 'partagé-2');
    add('Bravo', 'partagé-2', user: 'shared@example.com');
    add('Mike', 'partagé-2', user: 'shared@example.com');
    add('Unique', 'unique-654321');
    add('SansMdp', null);
    await File(vaultPath).writeAsBytes(await vault.save(), flush: true);
    final ctrl = VaultController(vaultPath: vaultPath);
    await ctrl.unlock('master');
    return ctrl;
  }

  test('hors filtre « réutilisés » : aucun groupe', () async {
    final ctrl = await makeVault();
    expect(ctrl.reusedGroups, isEmpty);
    ctrl.setFilter(EntryFilter.favorites);
    expect(ctrl.reusedGroups, isEmpty);
  });

  test('groupes triés par taille décroissante, membres par titre', () async {
    final ctrl = await makeVault();
    ctrl.setFilter(EntryFilter.reused);

    final groups = ctrl.reusedGroups;
    expect(groups, hasLength(2), reason: 'seuls les mots de passe partagés');
    // Groupe de 3 d'abord, membres triés par titre (casse ignorée).
    expect(groups[0].map((e) => e.title), ['Bravo', 'Mike', 'Zulu']);
    expect(groups[1].map((e) => e.title), ['Alpha', 'Delta']);
    // L'entrée au mot de passe unique et celle sans mot de passe sont exclues.
    final titles = groups.expand((g) => g).map((e) => e.title).toList();
    expect(titles, isNot(contains('Unique')));
    expect(titles, isNot(contains('SansMdp')));
  });

  test('un groupe couvre exactement la liste visible', () async {
    final ctrl = await makeVault();
    ctrl.setFilter(EntryFilter.reused);

    final grouped = ctrl.reusedGroups.expand((g) => g).toSet();
    expect(grouped, ctrl.visibleEntries.toSet());
  });

  test('une recherche qui isole une entrée la laisse sans groupe', () async {
    final ctrl = await makeVault();
    // Une recherche bascule sur « Tous » (cf. default_tab_test) : on la saisit
    // d'abord, puis on revient sur l'onglet « Réutilisés » pour la filtrer.
    ctrl.setSearchQuery('zulu'); // seul membre visible de son groupe
    ctrl.setFilter(EntryFilter.reused);

    final groups = ctrl.reusedGroups;
    expect(groups, hasLength(1));
    expect(groups.single.map((e) => e.title), ['Zulu']);
    // Un seul membre : l'UI n'affiche pas d'en-tête (« partagé par 1 »).
    expect(groups.single.length, 1);
  });

  test('une recherche sur deux membres garde un vrai groupe', () async {
    final ctrl = await makeVault();
    // Les deux membres du groupe de 3 partagent cet utilisateur : le
    // troisième (Zulu) est écarté par la recherche.
    ctrl.setSearchQuery('shared');
    ctrl.setFilter(EntryFilter.reused);

    final groups = ctrl.reusedGroups;
    expect(groups, hasLength(1));
    expect(groups.single.map((e) => e.title), ['Bravo', 'Mike']);
  });

  test('une mutation recompose les groupes (cache invalidé)', () async {
    final ctrl = await makeVault();
    ctrl.setFilter(EntryFilter.reused);
    expect(ctrl.reusedGroups, hasLength(2));

    // Supprimer un membre du groupe de 2 : le mot de passe n'est plus partagé.
    await ctrl.deleteEntry(
      ctrl.allEntries.firstWhere((e) => e.title == 'Alpha'),
    );
    expect(ctrl.reusedGroups, hasLength(1));
    expect(ctrl.reusedGroups.single.map((e) => e.title), [
      'Bravo',
      'Mike',
      'Zulu',
    ]);
  });

  test('verrouillé : aucun groupe', () async {
    final ctrl = await makeVault();
    ctrl.setFilter(EntryFilter.reused);
    ctrl.lock();
    expect(ctrl.reusedGroups, isEmpty);
  });
}
