import 'package:kdbx/kdbx.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:test/test.dart';

/// Tests de l'arbre des groupes : parcours, ordre, et échappatoire brute.
///
/// KDF allégé (16 MiB, 2 itérations) pour des tests rapides.
final _fastConfig = const VaultConfig(kdfMemoryKiB: 16 * 1024);

/// Construit l'arbre :
///
/// ```
/// racine
/// ├── A          (entrée « dans A »)
/// │   └── A1     (entrée « dans A1 »)
/// └── B          (entrée « dans B »)
/// ```
Future<UnlockedVault> _createTree() async {
  final vault = await VaultFile.create('master password', config: _fastConfig);
  final root = vault.rootGroup;

  final a = root.createGroup('A');
  final a1 = a.createGroup('A1');
  final b = root.createGroup('B');

  a.createEntry().title = 'dans A';
  a1.createEntry().title = 'dans A1';
  b.createEntry().title = 'dans B';
  root.createEntry().title = 'dans racine';

  return vault;
}

void main() {
  test('subgroups/entries : contenu direct seulement', () async {
    final vault = await _createTree();
    final root = vault.rootGroup;

    expect(root.subgroups.map((g) => g.name), ['A', 'B']);
    expect(root.entries.map((e) => e.title), ['dans racine']);

    final a = root.subgroups.first;
    expect(a.subgroups.map((g) => g.name), ['A1']);
    expect(a.entries.map((e) => e.title), ['dans A']);
  });

  test('allGroups : tous les descendants, dans l\'ordre post-fixe', () async {
    final vault = await _createTree();
    final root = vault.rootGroup;

    // Ordre imposé par le package kdbx : `getAllGroups()` concatène les
    // descendants puis le groupe lui-même (`kdbx_group.dart`), donc les
    // enfants arrivent AVANT leurs parents. `allGroups` exclut le groupe
    // lui-même. Un UI en arbre doit donc reconstituer la hiérarchie (via
    // `parent`) plutôt que compter sur cet ordre.
    expect(root.allGroups.map((g) => g.name), ['A1', 'A', 'B']);

    final a = root.subgroups.first;
    expect(a.allGroups.map((g) => g.name), ['A1']);
    expect(a.allGroups, isNot(contains(a)));

    // Feuille : aucun descendant.
    final a1 = a.subgroups.first;
    expect(a1.allGroups, <Group>[]);
    expect(a1.allEntries.map((e) => e.title), ['dans A1']);
  });

  test('allEntries : le groupe et tous ses sous-groupes, même ordre', () async {
    final vault = await _createTree();
    final root = vault.rootGroup;

    // Post-fixe : A1, puis A, puis B, puis la racine elle-même.
    expect(
      root.allEntries.map((e) => e.title),
      ['dans A1', 'dans A', 'dans B', 'dans racine'],
    );

    final a = root.subgroups.first;
    expect(a.allEntries.map((e) => e.title), ['dans A1', 'dans A']);
  });

  test('UnlockedVault.groups/entries : même arbre, racine exclue', () async {
    final vault = await _createTree();

    expect(vault.groups.map((g) => g.name), ['A1', 'A', 'B']);
    expect(
      vault.entries.map((e) => e.title),
      ['dans A1', 'dans A', 'dans B', 'dans racine'],
    );
    // `groups` et `rootGroup.allGroups` décrivent le même ensemble.
    expect(
      vault.groups.map((g) => g.name).toSet(),
      vault.rootGroup.allGroups.map((g) => g.name).toSet(),
    );
  });

  test('parent : chaîne jusqu\'à la racine, racine sans parent', () async {
    final vault = await _createTree();
    final a1 = vault.groups.firstWhere((g) => g.name == 'A1');

    expect(a1.parent?.name, 'A');
    expect(a1.parent?.parent?.name, vault.rootGroup.name);
    expect(a1.parent?.parent?.parent, isNull);
    expect(vault.rootGroup.parent, isNull);
  });

  test('kdbxGroup : échappatoire vers l\'objet brut du package kdbx', () async {
    final vault = await _createTree();
    final a = vault.rootGroup.subgroups.first;

    expect(a.kdbxGroup, isA<KdbxGroup>());
    expect(a.kdbxGroup.name.get(), 'A');
    // C'est bien le même objet que celui de l'arbre KDBX sous-jacent.
    expect(a.kdbxGroup, vault.file.body.rootGroup.groups.first);
    expect(a.kdbxGroup.entries.single.getString(KdbxKeyCommon.TITLE)!.getText(),
        'dans A');
  });

  test('wrappers : == compare l\'objet KDBX, l\'identité Dart n\'est pas stable',
      () async {
    final vault = await _createTree();
    final root = vault.rootGroup;

    // Deux accès successifs allouent de nouveaux wrappers…
    expect(identical(root, vault.rootGroup), isFalse);
    expect(identical(root.subgroups.first, vault.rootGroup.subgroups.first),
        isFalse);
    // …mais ils sont égaux (comparaison par uuid KDBX), donc utilisables
    // comme clés de Set/Map ou avec contains().
    expect(root, vault.rootGroup);
    expect(root.hashCode, vault.rootGroup.hashCode);
    expect(root.subgroups.first, vault.rootGroup.subgroups.first);
    expect(root.subgroups, vault.rootGroup.subgroups);

    final a = root.subgroups.first;
    expect(a.allGroups.contains(vault.groups.firstWhere((g) => g.name == 'A1')),
        isTrue);

    // Idem pour les entrées.
    final entry = a.entries.first;
    expect(entry, vault.entries.firstWhere((e) => e.title == 'dans A'));
    expect(entry.hashCode,
        vault.entries.firstWhere((e) => e.title == 'dans A').hashCode);
    expect(identical(entry, vault.entries.firstWhere((e) => e.title == 'dans A')),
        isFalse);
  });

  test('les groupes et entrées survivent à save + reopen', () async {
    final vault = await _createTree();
    final bytes = await vault.save();

    final vault2 = await VaultFile.open(bytes, 'master password');
    expect(vault2.groups.map((g) => g.name).toSet(), {'A', 'A1', 'B'});
    expect(
      vault2.entries.map((e) => e.title).toSet(),
      {'dans A', 'dans A1', 'dans B', 'dans racine'},
    );
    final a = vault2.rootGroup.subgroups.firstWhere((g) => g.name == 'A');
    expect(a.entries.map((e) => e.title), ['dans A']);
    expect(a.subgroups.map((g) => g.name), ['A1']);
  });
}
