import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:path/path.dart' as p;

import 'package:magicpassword/state/vault_controller.dart';

import 'support/temp_dir.dart';

/// Onglets de l'écran principal : ouverture sur « Favoris », et une recherche
/// qui repasse sur « Tous » (sinon elle restait bornée à l'onglet courant).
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

  test('ouvre sur « Favoris » : seules les entrées favorites sont visibles',
      () async {
    final ctrl = VaultController(vaultPath: file.path);
    await ctrl.unlock('master');

    expect(ctrl.filter, EntryFilter.favorites);
    expect(ctrl.visibleEntries.map((e) => e.title), ['Favori']);
    // « Tout » reste accessible et montre bien les deux entrées.
    ctrl.setFilter(EntryFilter.all);
    expect(ctrl.visibleEntries, hasLength(2));
  });

  test('lock() réinitialise le filtre sur « Favoris »', () async {
    final ctrl = VaultController(vaultPath: file.path);
    await ctrl.unlock('master');
    ctrl.setFilter(EntryFilter.all);
    expect(ctrl.filter, EntryFilter.all);

    ctrl.lock();
    expect(ctrl.filter, EntryFilter.favorites);
  });

  test('démarrer une recherche bascule sur « Tous »', () async {
    final ctrl = VaultController(vaultPath: file.path);
    await ctrl.unlock('master');
    expect(ctrl.filter, EntryFilter.favorites);

    ctrl.setSearchQuery('ord');
    expect(ctrl.filter, EntryFilter.all);
    // « Ordinaire » n'apparaîtrait pas si la recherche restait bornée aux
    // favoris (seul « Favori » en fait partie).
    expect(ctrl.visibleEntries.map((e) => e.title), ['Ordinaire']);
  });

  test('démarrer une recherche depuis « Réutilisés » bascule sur « Tous »',
      () async {
    final ctrl = VaultController(vaultPath: file.path);
    await ctrl.unlock('master');
    ctrl.setFilter(EntryFilter.reused);

    ctrl.setSearchQuery('ord');
    expect(ctrl.filter, EntryFilter.all);
    expect(ctrl.visibleEntries.map((e) => e.title), ['Ordinaire']);
  });

  test('re-choisir « Favoris » pendant une recherche y reste', () async {
    final ctrl = VaultController(vaultPath: file.path);
    await ctrl.unlock('master');

    ctrl.setSearchQuery('o');
    expect(ctrl.filter, EntryFilter.all);
    // Choix explicite de l'utilisateur : chercher dans ses favoris.
    ctrl.setFilter(EntryFilter.favorites);
    ctrl.setSearchQuery('ord');
    expect(ctrl.filter, EntryFilter.favorites);
    expect(ctrl.visibleEntries, isEmpty);
    // Effacer la recherche ne change pas d'onglet.
    ctrl.setSearchQuery('');
    expect(ctrl.filter, EntryFilter.favorites);
  });
}
