import 'package:kdbx/kdbx.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:test/test.dart';

/// Tests of the group tree: traversal, ordering, and the raw escape hatch.
///
/// Light KDF (16 MiB, 2 iterations) for fast tests.
final _fastConfig = const VaultConfig(kdfMemoryKiB: 16 * 1024);

/// Builds the tree:
///
/// ```
/// root
/// ├── A          (entry "in A")
/// │   └── A1     (entry "in A1")
/// └── B          (entry "in B")
/// ```
Future<UnlockedVault> _createTree() async {
  final vault = await VaultFile.create('master password', config: _fastConfig);
  final root = vault.rootGroup;

  final a = root.createGroup('A');
  final a1 = a.createGroup('A1');
  final b = root.createGroup('B');

  a.createEntry().title = 'in A';
  a1.createEntry().title = 'in A1';
  b.createEntry().title = 'in B';
  root.createEntry().title = 'in root';

  return vault;
}

void main() {
  test('subgroups/entries: direct content only', () async {
    final vault = await _createTree();
    final root = vault.rootGroup;

    expect(root.subgroups.map((g) => g.name), ['A', 'B']);
    expect(root.entries.map((e) => e.title), ['in root']);

    final a = root.subgroups.first;
    expect(a.subgroups.map((g) => g.name), ['A1']);
    expect(a.entries.map((e) => e.title), ['in A']);
  });

  test('allGroups: every descendant, in post-order', () async {
    final vault = await _createTree();
    final root = vault.rootGroup;

    // Order imposed by the kdbx package: `getAllGroups()` concatenates the
    // descendants then the group itself (`kdbx_group.dart`), so children come
    // BEFORE their parents. `allGroups` excludes the group itself. A tree UI
    // must therefore rebuild the hierarchy (through `parent`) instead of
    // relying on this order.
    expect(root.allGroups.map((g) => g.name), ['A1', 'A', 'B']);

    final a = root.subgroups.first;
    expect(a.allGroups.map((g) => g.name), ['A1']);
    expect(a.allGroups, isNot(contains(a)));

    // Leaf: no descendant.
    final a1 = a.subgroups.first;
    expect(a1.allGroups, <Group>[]);
    expect(a1.allEntries.map((e) => e.title), ['in A1']);
  });

  test('allEntries: the group and all its subgroups, same order', () async {
    final vault = await _createTree();
    final root = vault.rootGroup;

    // Post-order: A1, then A, then B, then the root itself.
    expect(
      root.allEntries.map((e) => e.title),
      ['in A1', 'in A', 'in B', 'in root'],
    );

    final a = root.subgroups.first;
    expect(a.allEntries.map((e) => e.title), ['in A1', 'in A']);
  });

  test('UnlockedVault.groups/entries: same tree, root excluded', () async {
    final vault = await _createTree();

    expect(vault.groups.map((g) => g.name), ['A1', 'A', 'B']);
    expect(
      vault.entries.map((e) => e.title),
      ['in A1', 'in A', 'in B', 'in root'],
    );
    // `groups` and `rootGroup.allGroups` describe the same set.
    expect(
      vault.groups.map((g) => g.name).toSet(),
      vault.rootGroup.allGroups.map((g) => g.name).toSet(),
    );
  });

  test('parent: chain up to the root, root without a parent', () async {
    final vault = await _createTree();
    final a1 = vault.groups.firstWhere((g) => g.name == 'A1');

    expect(a1.parent?.name, 'A');
    expect(a1.parent?.parent?.name, vault.rootGroup.name);
    expect(a1.parent?.parent?.parent, isNull);
    expect(vault.rootGroup.parent, isNull);
  });

  test('kdbxGroup: escape hatch to the raw kdbx package object', () async {
    final vault = await _createTree();
    final a = vault.rootGroup.subgroups.first;

    expect(a.kdbxGroup, isA<KdbxGroup>());
    expect(a.kdbxGroup.name.get(), 'A');
    // It really is the same object as in the underlying KDBX tree.
    expect(a.kdbxGroup, vault.file.body.rootGroup.groups.first);
    expect(a.kdbxGroup.entries.single.getString(KdbxKeyCommon.TITLE)!.getText(),
        'in A');
  });

  test('wrappers: == compares the KDBX object, Dart identity is not stable',
      () async {
    final vault = await _createTree();
    final root = vault.rootGroup;

    // Two successive accesses allocate new wrappers…
    expect(identical(root, vault.rootGroup), isFalse);
    expect(identical(root.subgroups.first, vault.rootGroup.subgroups.first),
        isFalse);
    // …but they are equal (compared by KDBX uuid), so usable as Set/Map keys or
    // with contains().
    expect(root, vault.rootGroup);
    expect(root.hashCode, vault.rootGroup.hashCode);
    expect(root.subgroups.first, vault.rootGroup.subgroups.first);
    expect(root.subgroups, vault.rootGroup.subgroups);

    final a = root.subgroups.first;
    expect(a.allGroups.contains(vault.groups.firstWhere((g) => g.name == 'A1')),
        isTrue);

    // Same for entries.
    final entry = a.entries.first;
    expect(entry, vault.entries.firstWhere((e) => e.title == 'in A'));
    expect(entry.hashCode,
        vault.entries.firstWhere((e) => e.title == 'in A').hashCode);
    expect(identical(entry, vault.entries.firstWhere((e) => e.title == 'in A')),
        isFalse);
  });

  test('groups and entries survive save + reopen', () async {
    final vault = await _createTree();
    final bytes = await vault.save();

    final vault2 = await VaultFile.open(bytes, 'master password');
    expect(vault2.groups.map((g) => g.name).toSet(), {'A', 'A1', 'B'});
    expect(
      vault2.entries.map((e) => e.title).toSet(),
      {'in A', 'in A1', 'in B', 'in root'},
    );
    final a = vault2.rootGroup.subgroups.firstWhere((g) => g.name == 'A');
    expect(a.entries.map((e) => e.title), ['in A']);
    expect(a.subgroups.map((g) => g.name), ['A1']);
  });
}
