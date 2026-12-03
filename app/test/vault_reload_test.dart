import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:path/path.dart' as p;

import 'package:magicpassword/state/vault_controller.dart';

import 'support/temp_dir.dart';

/// Tests de [VaultController.reloadFromDisk] : le rechargement du coffre
/// après remplacement externe du fichier (pull de synchro). C'est le cœur du
/// correctif « le 2e appareil ne voit pas les mises à jour » : sans reload,
/// l'UI reste sur l'ancien contenu et le prochain save écrase le pull.
///
/// KDF allégé pour des tests rapides (logique identique au défaut).
const _fastConfig = VaultConfig(kdfMemoryKiB: 16 * 1024);

void main() {
  late Directory tempDir;
  late String vaultPath;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('mp-reload');
    vaultPath = p.join(tempDir.path, 'vault.mpvault');
  });

  tearDown(() async => deleteTempDir(tempDir));

  Future<void> writeVault(String entryTitle, String password) async {
    final vault = await VaultFile.create(password, config: _fastConfig);
    final entry = vault.rootGroup.createEntry();
    entry.title = entryTitle;
    await File(vaultPath).writeAsBytes(await vault.save(), flush: true);
  }

  test('reloadFromDisk remplace le coffre en mémoire (fichier changé)',
      () async {
    await writeVault('Locale', 'master');
    final ctrl = VaultController(vaultPath: vaultPath);
    await ctrl.unlock('master');
    expect(ctrl.isUnlocked, isTrue);
    expect(ctrl.allEntries.map((e) => e.title), contains('Locale'));

    // Remplacement externe du fichier (pull d'une version serveur plus
    // récente, même mot de passe maître).
    await writeVault('Distante', 'master');

    await ctrl.reloadFromDisk('master');
    expect(ctrl.isUnlocked, isTrue);
    expect(ctrl.allEntries.map((e) => e.title), contains('Distante'));
    expect(ctrl.allEntries.map((e) => e.title), isNot(contains('Locale')));
    // L'écran ouvre par défaut sur « Favoris » : on se place sur « Tout » pour
    // vérifier que la liste visible reflète bien le coffre rechargé.
    ctrl.setFilter(EntryFilter.all);
    expect(ctrl.visibleEntries.map((e) => e.title), contains('Distante'));
  });

  test('reloadFromDisk verrouillé → sans effet', () async {
    await writeVault('Locale', 'master');
    final ctrl = VaultController(vaultPath: vaultPath);
    // Jamais déverrouillé : le reload ne doit rien faire (ni erreur, ni KDF).
    await ctrl.reloadFromDisk('master');
    expect(ctrl.isUnlocked, isFalse);
  });

  test('reloadAfterExternalChange : transparent avec le mot de passe retenu',
      () async {
    await writeVault('Locale', 'master');
    final ctrl = VaultController(vaultPath: vaultPath);
    await ctrl.unlock('master');

    // Pull de synchro : le fichier est remplacé (même mot de passe maître).
    await writeVault('Distante', 'master');
    final ok = await ctrl.reloadAfterExternalChange();
    // Rechargement transparent : pas de re-verrouillage, nouvelles données.
    expect(ok, isTrue);
    expect(ctrl.isUnlocked, isTrue);
    expect(ctrl.allEntries.map((e) => e.title), contains('Distante'));

    // Après verrouillage, plus rien à faire (le prochain unlock lira le
    // fichier) — et le mot de passe n'est plus retenu.
    ctrl.lock();
    expect(await ctrl.reloadAfterExternalChange(), isTrue);
    expect(ctrl.isUnlocked, isFalse);
  });

  test('reloadFromDisk mauvais mot de passe → lève, ancien coffre intact',
      () async {
    await writeVault('Locale', 'master');
    final ctrl = VaultController(vaultPath: vaultPath);
    await ctrl.unlock('master');

    // Le fichier tiré du serveur est chiffré avec un AUTRE mot de passe maître
    // (cas tordu) : le reload échoue, l'appelant reverrouille.
    await writeVault('Distante', 'autre');
    await expectLater(
      ctrl.reloadFromDisk('master'),
      throwsA(isA<WrongPasswordException>()),
    );
    // L'ancien coffre en mémoire est toujours utilisable.
    expect(ctrl.isUnlocked, isTrue);
    expect(ctrl.allEntries.map((e) => e.title), contains('Locale'));
  });
}
