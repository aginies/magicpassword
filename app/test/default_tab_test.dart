import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:path/path.dart' as p;

import 'package:magicpassword/state/vault_controller.dart';

/// L'écran principal ouvre par défaut sur l'onglet « Favoris », pas « Tout ».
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

  tearDown(() async => tempDir.delete(recursive: true));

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
}
