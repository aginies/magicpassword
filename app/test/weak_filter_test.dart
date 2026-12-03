import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:path/path.dart' as p;

import 'package:magicpassword/state/vault_controller.dart';

import 'support/temp_dir.dart';

/// Tests of the controller filter computations: the "Weak" filter runs its
/// zxcvbn computation in a background isolate (a large vault used to freeze the
/// UI thread — zxcvbn costs 0.2–0.8 ms per password, much more for long ones),
/// with the result memoised in a password → weak map; plus the "Reused" counter
/// of the filter chip.
const _fastConfig = VaultConfig(kdfMemoryKiB: 16 * 1024);

/// Waits for the background zxcvbn computation, polling
/// [VaultController.isFiltering].
///
/// The computation is triggered by mutations (`setFilter`, data change), not by
/// reading [VaultController.visibleEntries]: that getter is pure.
Future<void> waitForWeakMap(VaultController ctrl) async {
  for (var i = 0; i < 500; i++) {
    if (!ctrl.isFiltering) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail('the background zxcvbn computation did not finish');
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
      ..password = 'password'; // common top-10 → very weak
    vault.rootGroup.createEntry()
      ..title = 'Fort'
      ..entryType = 'web'
      ..password = 'Tr0ub4dour&Gr33n!9552'; // random → strong
    vault.rootGroup.createEntry()
      ..title = 'Sans mdp'
      ..entryType = 'identity'
      ..fullName = 'Jane Doe';
    await File(vaultPath).writeAsBytes(await vault.save(), flush: true);
    final ctrl = VaultController(vaultPath: vaultPath);
    await ctrl.unlock('master');
    return ctrl;
  }

  test(
    '"weak" filter: computed in the background, then only weak passwords',
    () async {
      final ctrl = await makeVault();

      ctrl.setFilter(EntryFilter.weak);
      // While the isolate is working: empty list + isFiltering true.
      expect(ctrl.isFiltering, isTrue);
      expect(ctrl.visibleEntries, isEmpty);

      await waitForWeakMap(ctrl);
      expect(ctrl.visibleEntries.map((e) => e.title), ['Faible']);
    },
  );

  test('switching the filter back does not recompute (memoised map)', () async {
    final ctrl = await makeVault();
    ctrl.setFilter(EntryFilter.weak);
    await waitForWeakMap(ctrl);
    expect(ctrl.visibleEntries.map((e) => e.title), ['Faible']);

    // Back to "all" then "weak": the data did not change, the map is still
    // valid → no new computation, immediate list.
    ctrl.setFilter(EntryFilter.all);
    expect(ctrl.visibleEntries, hasLength(3));
    ctrl.setFilter(EntryFilter.weak);
    expect(ctrl.isFiltering, isFalse);
    expect(ctrl.visibleEntries.map((e) => e.title), ['Faible']);
  });

  test('a mutation invalidates the map and restarts the computation', () async {
    final ctrl = await makeVault();
    ctrl.setFilter(EntryFilter.weak);
    await waitForWeakMap(ctrl);
    expect(ctrl.visibleEntries.map((e) => e.title), ['Faible']);

    // Deleting the weak entry: the map is stale, the filter must empty out
    // after the recomputation (not keep the previous list).
    final weak = ctrl.allEntries.firstWhere((e) => e.title == 'Faible');
    await ctrl.deleteEntry(weak);
    await waitForWeakMap(ctrl);
    expect(ctrl.visibleEntries, isEmpty);
  });

  test('the list getters trigger no computation and no notification', () async {
    final ctrl = await makeVault();
    ctrl.setFilter(EntryFilter.weak);
    await waitForWeakMap(ctrl);

    var notifications = 0;
    ctrl.addListener(() => notifications++);

    // Repeated reads: none must start an isolate nor notify (a getter read
    // during `build` must not produce a side effect).
    for (var i = 0; i < 10; i++) {
      ctrl.visibleEntries;
      ctrl.reusedGroups;
      ctrl.reusedCount;
      ctrl.isFiltering;
    }
    expect(notifications, 0);
    expect(ctrl.isFiltering, isFalse);
  });

  group('"reused" counter (filter chip)', () {
    test('counts the entries with a shared password', () async {
      final vault = await VaultFile.create('master', config: _fastConfig);
      vault.rootGroup.createEntry()
        ..title = 'A'
        ..password = 'shared-123456';
      vault.rootGroup.createEntry()
        ..title = 'B'
        ..password = 'shared-123456';
      vault.rootGroup.createEntry()
        ..title = 'C'
        ..password = 'unique-654321';
      await File(vaultPath).writeAsBytes(await vault.save(), flush: true);
      final ctrl = VaultController(vaultPath: vaultPath);
      await ctrl.unlock('master');

      // A and B share their password; C is unique.
      expect(ctrl.reusedCount, 2);

      // Deleting one of the two: no shared password left.
      await ctrl.deleteEntry(ctrl.allEntries.firstWhere((e) => e.title == 'A'));
      expect(ctrl.reusedCount, 0);
    });

    test('locked → 0', () async {
      final vault = await VaultFile.create('master', config: _fastConfig);
      vault.rootGroup.createEntry()
        ..title = 'A'
        ..password = 'x';
      await File(vaultPath).writeAsBytes(await vault.save(), flush: true);
      final ctrl = VaultController(vaultPath: vaultPath);
      expect(ctrl.reusedCount, 0);
    });
  });

  group('"filtered" counter ("All" chip during a search)', () {
    test('without a search: the total; with one: the matches', () async {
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

      expect(ctrl.searchMatchCount, 3); // no search = total

      ctrl.setSearchQuery('git'); // GitHub + GitLab
      expect(ctrl.searchMatchCount, 2);

      ctrl.setSearchQuery('banque fr'); // Banque (title + URL)
      expect(ctrl.searchMatchCount, 1);

      ctrl.setSearchQuery('inexistant');
      expect(ctrl.searchMatchCount, 0);

      ctrl.setSearchQuery(''); // back to the total
      expect(ctrl.searchMatchCount, 3);
    });

    test('locked → 0', () async {
      final vault = await VaultFile.create('master', config: _fastConfig);
      await File(vaultPath).writeAsBytes(await vault.save(), flush: true);
      final ctrl = VaultController(vaultPath: vaultPath);
      expect(ctrl.searchMatchCount, 0);
    });
  });
}
