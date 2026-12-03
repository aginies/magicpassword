import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:test/test.dart';

/// Recycle bin tests: listing, restoring, permanent deletion, emptying.
///
/// Light KDF (16 MiB, 2 iterations) for fast tests.
final _fastConfig = const VaultConfig(kdfMemoryKiB: 16 * 1024);

/// Builds a vault with two groups and some entries:
///
/// ```
/// root
/// ├── A   (entry "in A")
/// └── B   (entry "in B")
/// ```
Future<UnlockedVault> _createVault() async {
  final vault = await VaultFile.create('master password', config: _fastConfig);
  final root = vault.rootGroup;
  final a = root.createGroup('A');
  final b = root.createGroup('B');
  a.createEntry().title = 'in A';
  b.createEntry().title = 'in B';
  return vault;
}

void main() {
  test('trashEntries: empty without a recycle bin, then lists the deleted ones',
      () async {
    final vault = await _createVault();

    // No recycle bin yet.
    expect(vault.recycleBin, isNull);
    expect(vault.trashEntries, isEmpty);

    // Delete the "in A" entry (to the recycle bin).
    final a = vault.rootGroup.subgroups.firstWhere((g) => g.name == 'A');
    a.removeEntry(a.entries.single);

    expect(vault.recycleBin, isNotNull);
    expect(vault.trashEntries.map((e) => e.title), ['in A']);
    // The recycle bin is excluded from the normal view.
    expect(vault.entries.map((e) => e.title), ['in B']);
  });

  test('trashOriginalGroupName: the original group, empty for the root',
      () async {
    final vault = await _createVault();
    final root = vault.rootGroup;
    final a = root.subgroups.firstWhere((g) => g.name == 'A');

    // Entry in A.
    a.removeEntry(a.entries.single);
    final trashedA = vault.trashEntries.single;
    expect(vault.trashOriginalGroupName(trashedA), 'A');

    // Entry in the root: the original group is the root → empty.
    final rootEntry = root.createEntry();
    rootEntry.title = 'in root';
    root.removeEntry(rootEntry);
    final trashedRoot =
        vault.trashEntries.firstWhere((e) => e.title == 'in root');
    expect(vault.trashOriginalGroupName(trashedRoot), '');
  });

  test('restoreEntry: puts the entry back into its original group', () async {
    final vault = await _createVault();
    final a = vault.rootGroup.subgroups.firstWhere((g) => g.name == 'A');

    a.removeEntry(a.entries.single);
    expect(vault.trashEntries.map((e) => e.title), ['in A']);

    vault.restoreEntry(vault.trashEntries.single);

    // Back in A, no longer in the recycle bin.
    expect(vault.trashEntries, isEmpty);
    expect(
      vault.rootGroup.subgroups.firstWhere((g) => g.name == 'A').entries
          .map((e) => e.title),
      ['in A'],
    );
  });

  test('restoreEntry: to the root when the original group is gone', () async {
    final vault = await _createVault();
    final root = vault.rootGroup;
    final a = root.subgroups.firstWhere((g) => g.name == 'A');

    // Delete the entry of A (to the recycle bin), then permanently delete the
    // group A: no original group left.
    a.removeEntry(a.entries.single);
    root.removeGroupPermanently(a);

    expect(vault.trashEntries.map((e) => e.title), ['in A']);
    vault.restoreEntry(vault.trashEntries.single);

    // The entry is restored at the root.
    expect(vault.trashEntries, isEmpty);
    expect(
      root.entries.map((e) => e.title),
      contains('in A'),
    );
  });

  test('deleteEntryPermanently: erases the entry for good', () async {
    final vault = await _createVault();
    final a = vault.rootGroup.subgroups.firstWhere((g) => g.name == 'A');

    a.removeEntry(a.entries.single);
    expect(vault.trashEntries, hasLength(1));

    vault.deleteEntryPermanently(vault.trashEntries.single);

    // No longer in the recycle bin, no longer anywhere.
    expect(vault.trashEntries, isEmpty);
    expect(vault.entries.map((e) => e.title), ['in B']);
  });

  test('emptyTrash: permanently deletes every entry', () async {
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
    // The recycle bin itself is kept (empty).
    expect(vault.recycleBin, isNotNull);
  });

  test('restoreEntry / deleteEntryPermanently: refuse a non-trashed entry',
      () async {
    final vault = await _createVault();
    final live = vault.entries.first;

    expect(() => vault.restoreEntry(live), throwsArgumentError);
    expect(() => vault.deleteEntryPermanently(live), throwsArgumentError);
  });

  test('the recycle bin survives save + reopen', () async {
    final vault = await _createVault();
    final a = vault.rootGroup.subgroups.firstWhere((g) => g.name == 'A');
    a.removeEntry(a.entries.single);
    final bytes = await vault.save();

    final vault2 = await VaultFile.open(bytes, 'master password');
    expect(vault2.trashEntries.map((e) => e.title), ['in A']);
    expect(vault2.trashOriginalGroupName(vault2.trashEntries.single), 'A');

    // Restoring works after reopening.
    vault2.restoreEntry(vault2.trashEntries.single);
    expect(
      vault2.rootGroup.subgroups.firstWhere((g) => g.name == 'A').entries
          .map((e) => e.title),
      ['in A'],
    );
  });
}
