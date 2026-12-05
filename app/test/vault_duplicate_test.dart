import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:path/path.dart' as p;

import 'package:magicpassword/state/vault_controller.dart';

import 'support/fast_config.dart';
import 'support/temp_dir.dart';

/// `VaultController.duplicateEntry` : copie complète des champs (le brouillon
/// [EntryDraft] est la source de vérité unique), suffixe de titre, objets
/// indépendants, persistance.
void main() {
  late Directory tempDir;
  late String vaultPath;
  late VaultController vault;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('vault-duplicate');
    final file = File(p.join(tempDir.path, 'test.mpvault'));
    vaultPath = file.path;
    final created = await VaultFile.create('master', config: fastConfig);
    created.rootGroup.createEntry()
      ..title = 'GitHub'
      ..url = 'https://github.com'
      ..username = 'alice'
      ..entryType = 'web'
      ..password = 'pw-1234'
      ..tags = 'dev,perso'
      ..isFavorite = true
      ..setCustomField('source', 'import');
    await file.writeAsBytes(await created.save(), flush: true);
    vault = VaultController(vaultPath: vaultPath);
    await vault.unlock('master');
  });

  tearDown(() async => deleteTempDir(tempDir));

  test('duplicateEntry copie tous les champs, le favori et les champs perso', () async {
    final original = vault.visibleEntries.first;
    final copy = await vault.duplicateEntry(original, titleSuffix: '(copie)');

    expect(copy, isNotNull);
    expect(copy!.title, 'GitHub (copie)');
    expect(copy.url, 'https://github.com');
    expect(copy.username, 'alice');
    expect(copy.password, 'pw-1234');
    expect(copy.tags, 'dev,perso');
    expect(copy.isFavorite, isTrue);
    expect(copy.customFields['source'], 'import');
    expect(copy.resolvedType, EntryType.web);

    // Objets indépendants : modifier la copie n'atteint pas l'originale.
    copy.username = 'bob';
    expect(original.username, 'alice');

    // La duplication est persistée : le coffre rechargé contient les deux.
    final reloaded = VaultController(vaultPath: vaultPath);
    await reloaded.unlock('master');
    expect(reloaded.allEntries.length, 2);
    expect(
      reloaded.visibleEntries.map((e) => e.title),
      containsAll(<String>['GitHub', 'GitHub (copie)']),
    );
  });

  test('duplicateEntry sans suffixe garde le titre', () async {
    final original = vault.visibleEntries.first;
    final copy = await vault.duplicateEntry(original);
    expect(copy!.title, 'GitHub');
  });

  test('duplicateEntry laisse un titre vide vide', () async {
    final original = vault.visibleEntries.first;
    original.title = '';
    final copy = await vault.duplicateEntry(original, titleSuffix: '(copie)');
    expect(copy!.title, '');
  });

  test('duplicateEntry sur un coffre verrouillé renvoie null', () async {
    final entry = vault.visibleEntries.first;
    vault.lock();
    expect(await vault.duplicateEntry(entry), isNull);
  });
}