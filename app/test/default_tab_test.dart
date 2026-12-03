import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:path/path.dart' as p;

import 'package:magicpassword/state/vault_controller.dart';

import 'support/temp_dir.dart';

/// Main screen tabs: opening on "Favorites", and a search that switches back
/// to "All" (otherwise it stayed confined to the current tab).
const _fastConfig = VaultConfig(kdfMemoryKiB: 16 * 1024);

void main() {
  late Directory tempDir;
  late File file;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('mp-default-tab');
    file = File(p.join(tempDir.path, 'vault.mpvault'));
    final created = await VaultFile.create('master', config: _fastConfig);
    created.rootGroup.createEntry()
      ..title = 'Favori'
      ..password = 'pw-fav-1234'
      ..isFavorite = true;
    created.rootGroup.createEntry()
      ..title = 'Ordinaire'
      ..password = 'pw-ord-1234';
    await file.writeAsBytes(await created.save(), flush: true);
  });

  tearDown(() async => deleteTempDir(tempDir));

  test('opens on "Favorites": only favourite entries are visible', () async {
    final ctrl = VaultController(vaultPath: file.path);
    await ctrl.unlock('master');

    expect(ctrl.filter, EntryFilter.favorites);
    expect(ctrl.visibleEntries.map((e) => e.title), ['Favori']);
    // "All" stays reachable and does show both entries.
    ctrl.setFilter(EntryFilter.all);
    expect(ctrl.visibleEntries, hasLength(2));
  });

  test('lock() resets the filter to "Favorites"', () async {
    final ctrl = VaultController(vaultPath: file.path);
    await ctrl.unlock('master');
    ctrl.setFilter(EntryFilter.all);
    expect(ctrl.filter, EntryFilter.all);

    ctrl.lock();
    expect(ctrl.filter, EntryFilter.favorites);
  });

  test('starting a search switches to "All"', () async {
    final ctrl = VaultController(vaultPath: file.path);
    await ctrl.unlock('master');
    expect(ctrl.filter, EntryFilter.favorites);

    ctrl.setSearchQuery('ord');
    expect(ctrl.filter, EntryFilter.all);
    // "Ordinaire" would not show up if the search stayed confined to
    // favourites (only "Favori" belongs to them).
    expect(ctrl.visibleEntries.map((e) => e.title), ['Ordinaire']);
  });

  test('starting a search from "Reused" switches to "All"', () async {
    final ctrl = VaultController(vaultPath: file.path);
    await ctrl.unlock('master');
    ctrl.setFilter(EntryFilter.reused);

    ctrl.setSearchQuery('ord');
    expect(ctrl.filter, EntryFilter.all);
    expect(ctrl.visibleEntries.map((e) => e.title), ['Ordinaire']);
  });

  test('re-picking "Favorites" during a search stays there', () async {
    final ctrl = VaultController(vaultPath: file.path);
    await ctrl.unlock('master');

    ctrl.setSearchQuery('o');
    expect(ctrl.filter, EntryFilter.all);
    // Explicit user choice: search inside their favourites.
    ctrl.setFilter(EntryFilter.favorites);
    ctrl.setSearchQuery('ord');
    expect(ctrl.filter, EntryFilter.favorites);
    expect(ctrl.visibleEntries, isEmpty);
    // Clearing the search does not change tabs.
    ctrl.setSearchQuery('');
    expect(ctrl.filter, EntryFilter.favorites);
  });
}
