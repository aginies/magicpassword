import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword/state/vault_controller.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:path/path.dart' as p;

import 'support/temp_dir.dart';

/// Tests of the grouping in the "Reused" tab: entries sharing the same password
/// must form one group (rendered under a header in the UI) instead of staying
/// scattered across the list.
const _fastConfig = VaultConfig(kdfMemoryKiB: 16 * 1024);

void main() {
  late Directory tempDir;
  late String vaultPath;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('mp-reused');
    vaultPath = p.join(tempDir.path, 'vault.mpvault');
  });

  tearDown(() async => deleteTempDir(tempDir));

  /// Vault: two entries sharing "shared-1", three sharing "shared-2", one
  /// unique, and one without a password.
  Future<VaultController> makeVault() async {
    final vault = await VaultFile.create('master', config: _fastConfig);
    void add(String title, String? password, {String user = ''}) {
      vault.rootGroup.createEntry()
        ..title = title
        ..entryType = 'web'
        ..username = user
        ..password = password;
    }

    add('Delta', 'shared-1');
    add('Alpha', 'shared-1');
    add('Zulu', 'shared-2');
    add('Bravo', 'shared-2', user: 'shared@example.com');
    add('Mike', 'shared-2', user: 'shared@example.com');
    add('Unique', 'unique-654321');
    add('NoPassword', null);
    await File(vaultPath).writeAsBytes(await vault.save(), flush: true);
    final ctrl = VaultController(vaultPath: vaultPath);
    await ctrl.unlock('master');
    return ctrl;
  }

  test('outside the "reused" filter: no group', () async {
    final ctrl = await makeVault();
    expect(ctrl.reusedGroups, isEmpty);
    ctrl.setFilter(EntryFilter.favorites);
    expect(ctrl.reusedGroups, isEmpty);
  });

  test('groups sorted by decreasing size, members by title', () async {
    final ctrl = await makeVault();
    ctrl.setFilter(EntryFilter.reused);

    final groups = ctrl.reusedGroups;
    expect(groups, hasLength(2), reason: 'only the shared passwords');
    // Group of 3 first, members sorted by title (case ignored).
    expect(groups[0].map((e) => e.title), ['Bravo', 'Mike', 'Zulu']);
    expect(groups[1].map((e) => e.title), ['Alpha', 'Delta']);
    // The entry with a unique password and the one without a password are
    // excluded.
    final titles = groups.expand((g) => g).map((e) => e.title).toList();
    expect(titles, isNot(contains('Unique')));
    expect(titles, isNot(contains('NoPassword')));
  });

  test('a group covers exactly the visible list', () async {
    final ctrl = await makeVault();
    ctrl.setFilter(EntryFilter.reused);

    final grouped = ctrl.reusedGroups.expand((g) => g).toSet();
    expect(grouped, ctrl.visibleEntries.toSet());
  });

  test('a search isolating one entry leaves it without a group', () async {
    final ctrl = await makeVault();
    // A search switches to "All" (see default_tab_test): type it first, then
    // go back to the "Reused" tab to filter with it.
    ctrl.setSearchQuery('zulu'); // only visible member of its group
    ctrl.setFilter(EntryFilter.reused);

    final groups = ctrl.reusedGroups;
    expect(groups, hasLength(1));
    expect(groups.single.map((e) => e.title), ['Zulu']);
    // A single member: the UI shows no header ("shared by 1").
    expect(groups.single.length, 1);
  });

  test('a search on two members keeps a real group', () async {
    final ctrl = await makeVault();
    // Both members of the group of 3 share this username: the third one (Zulu)
    // is filtered out by the search.
    ctrl.setSearchQuery('shared');
    ctrl.setFilter(EntryFilter.reused);

    final groups = ctrl.reusedGroups;
    expect(groups, hasLength(1));
    expect(groups.single.map((e) => e.title), ['Bravo', 'Mike']);
  });

  test('a mutation rebuilds the groups (cache invalidated)', () async {
    final ctrl = await makeVault();
    ctrl.setFilter(EntryFilter.reused);
    expect(ctrl.reusedGroups, hasLength(2));

    // Deleting one member of the group of 2: the password is no longer shared.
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

  test('locked: no group', () async {
    final ctrl = await makeVault();
    ctrl.setFilter(EntryFilter.reused);
    ctrl.lock();
    expect(ctrl.reusedGroups, isEmpty);
  });
}
