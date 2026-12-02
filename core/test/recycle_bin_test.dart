import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:test/test.dart';

/// Tests de la corbeille (recycle bin) : liste, restauration, suppression
/// définitive, vidage.
///
/// KDF allégé (16 MiB, 2 itérations) pour des tests rapides.
final _fastConfig = const VaultConfig(kdfMemoryKiB: 16 * 1024);

/// Construit un coffre avec deux groupes et des entrées :
///
/// ```
/// racine
/// ├── A   (entrée « dans A »)
/// └── B   (entrée « dans B »)
/// ```
Future<UnlockedVault> _createVault() async {
  final vault = await VaultFile.create('master password', config: _fastConfig);
  final root = vault.rootGroup;
  final a = root.createGroup('A');
  final b = root.createGroup('B');
  a.createEntry().title = 'dans A';
  b.createEntry().title = 'dans B';
  return vault;
}

void main() {
  test('trashEntries : vide sans corbeille, puis liste les supprimées',
      () async {
    final vault = await _createVault();

    // Pas encore de corbeille.
    expect(vault.recycleBin, isNull);
    expect(vault.trashEntries, isEmpty);

    // On supprime l'entrée « dans A » (vers la corbeille).
    final a = vault.rootGroup.subgroups.firstWhere((g) => g.name == 'A');
    a.removeEntry(a.entries.single);

    expect(vault.recycleBin, isNotNull);
    expect(vault.trashEntries.map((e) => e.title), ['dans A']);
    // La corbeille est exclue de la vue normale.
    expect(vault.entries.map((e) => e.title), ['dans B']);
  });

  test('trashOriginalGroupName : le groupe d\'origine, vide pour la racine',
      () async {
    final vault = await _createVault();
    final root = vault.rootGroup;
    final a = root.subgroups.firstWhere((g) => g.name == 'A');

    // Entrée dans A.
    a.removeEntry(a.entries.single);
    final trashedA = vault.trashEntries.single;
    expect(vault.trashOriginalGroupName(trashedA), 'A');

    // Entrée dans la racine : le groupe d'origine est la racine → vide.
    final rootEntry = root.createEntry();
    rootEntry.title = 'dans racine';
    root.removeEntry(rootEntry);
    final trashedRoot =
        vault.trashEntries.firstWhere((e) => e.title == 'dans racine');
    expect(vault.trashOriginalGroupName(trashedRoot), '');
  });

  test('restoreEntry : retourne l\'entrée dans son groupe d\'origine',
      () async {
    final vault = await _createVault();
    final a = vault.rootGroup.subgroups.firstWhere((g) => g.name == 'A');

    a.removeEntry(a.entries.single);
    expect(vault.trashEntries.map((e) => e.title), ['dans A']);

    vault.restoreEntry(vault.trashEntries.single);

    // De retour dans A, plus dans la corbeille.
    expect(vault.trashEntries, isEmpty);
    expect(
      vault.rootGroup.subgroups.firstWhere((g) => g.name == 'A').entries
          .map((e) => e.title),
      ['dans A'],
    );
  });

  test('restoreEntry : à la racine si le groupe d\'origine a disparu',
      () async {
    final vault = await _createVault();
    final root = vault.rootGroup;
    final a = root.subgroups.firstWhere((g) => g.name == 'A');

    // On supprime l'entrée de A (vers la corbeille), puis on supprime
    // définitivement le groupe A : plus de groupe d'origine.
    a.removeEntry(a.entries.single);
    root.removeGroupPermanently(a);

    expect(vault.trashEntries.map((e) => e.title), ['dans A']);
    vault.restoreEntry(vault.trashEntries.single);

    // L'entrée est restaurée à la racine.
    expect(vault.trashEntries, isEmpty);
    expect(
      root.entries.map((e) => e.title),
      contains('dans A'),
    );
  });

  test('deleteEntryPermanently : efface l\'entrée définitivement', () async {
    final vault = await _createVault();
    final a = vault.rootGroup.subgroups.firstWhere((g) => g.name == 'A');

    a.removeEntry(a.entries.single);
    expect(vault.trashEntries, hasLength(1));

    vault.deleteEntryPermanently(vault.trashEntries.single);

    // Plus dans la corbeille, plus nulle part.
    expect(vault.trashEntries, isEmpty);
    expect(vault.entries.map((e) => e.title), ['dans B']);
  });

  test('emptyTrash : supprime définitivement toutes les entrées', () async {
    final vault = await _createVault();
    final root = vault.rootGroup;
    final a = root.subgroups.firstWhere((g) => g.name == 'A');
    final b = root.subgroups.firstWhere((g) => g.name == 'B');

    a.removeEntry(a.entries.single);
    b.removeEntry(b.entries.single);
    expect(vault.trashEntries, hasLength(2));

    vault.emptyTrash();

    expect(vault.trashEntries, isEmpty);
    expect(vault.entries, isEmpty);
    // La corbeille elle-même est conservée (vide).
    expect(vault.recycleBin, isNotNull);
  });

  test('restoreEntry / deleteEntryPermanently : refusent une entrée non tranchée',
      () async {
    final vault = await _createVault();
    final live = vault.entries.first;

    expect(() => vault.restoreEntry(live), throwsArgumentError);
    expect(() => vault.deleteEntryPermanently(live), throwsArgumentError);
  });

  test('la corbeille survit à save + reopen', () async {
    final vault = await _createVault();
    final a = vault.rootGroup.subgroups.firstWhere((g) => g.name == 'A');
    a.removeEntry(a.entries.single);
    final bytes = await vault.save();

    final vault2 = await VaultFile.open(bytes, 'master password');
    expect(vault2.trashEntries.map((e) => e.title), ['dans A']);
    expect(vault2.trashOriginalGroupName(vault2.trashEntries.single), 'A');

    // La restauration fonctionne après réouverture.
    vault2.restoreEntry(vault2.trashEntries.single);
    expect(
      vault2.rootGroup.subgroups.firstWhere((g) => g.name == 'A').entries
          .map((e) => e.title),
      ['dans A'],
    );
  });
}
