import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:path/path.dart' as p;

import 'package:magicpassword/state/vault_controller.dart';

import 'support/fast_config.dart';
import 'support/temp_dir.dart';

/// Garde-fous de la sauvegarde : une écriture ne doit avoir lieu que si le
/// coffre a réellement changé.
///
/// Ces tests verrouillent le comportement du dirty check, du regroupement
/// (`scheduleSave`) et du vidage au verrouillage — c'est-à-dire ce qui évite
/// une sérialisation KDBX4 + un chiffrement complet (≈0,6 s pour 250 Ko) sur
/// chaque clic d'étoile. Une régression ici ne se voit pas à l'œil : elle se
/// sent comme un à-coup dans l'UI.
void main() {
  late Directory tempDir;
  late String vaultPath;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('mp-save');
    vaultPath = p.join(tempDir.path, 'vault.mpvault');
  });

  tearDown(() async => deleteTempDir(tempDir));

  Future<void> writeVault() async {
    final vault = await VaultFile.create('master', config: fastConfig);
    vault.rootGroup.createEntry()
      ..title = 'GitHub'
      ..username = 'alice'
      ..password = 's3cr3t!';
    await File(vaultPath).writeAsBytes(await vault.save(), flush: true);
  }

  /// Contrôleur ouvert avec un compteur d'écritures (le callback `onSaved` du
  /// service de sync est appelé après chaque blob écrit).
  Future<(VaultController, int Function())> openController() async {
    final ctrl = VaultController(vaultPath: vaultPath);
    var writes = 0;
    ctrl.onSaved = (_) async => writes++;
    await ctrl.unlock('master');
    return (ctrl, () => writes);
  }

  /// Sondage : attend que [condition] devienne vraie, au plus [timeout].
  ///
  /// Remplace un `Future.delayed` à durée figée. L'écriture déclenchée par
  /// [VaultController.scheduleSave] (ou par `lock`) est **asynchrone** : le
  /// minuteur parte, puis `save()` sérialise le KDBX4, chiffre et écrit le
  /// fichier — et `onSaved` n'est appelé qu'après. Une marge de 200 ou 300 ms
  /// passe sur une machine de développement et expire sur un runner CI chargé :
  /// le test devenait alors un tirage au sort. L'attente est ici liée à un
  /// événement observable, plus à une horloge.
  Future<void> waitUntil(
    bool Function() condition, {
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (!condition() && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  test('save() sans modification n\'écrit pas', () async {
    await writeVault();
    final (ctrl, writes) = await openController();

    await ctrl.save();
    expect(writes(), 0, reason: 'coffre intact : aucune écriture attendue');

    // Une mutation rend le coffre sale : l'écriture a bien lieu.
    ctrl.allEntries.first.title = 'GitHub (renommé)';
    await ctrl.save();
    expect(writes(), 1);
    // Et la suivante, sans mutation, ne réécrit rien.
    await ctrl.save();
    expect(writes(), 1);
  });

  test('save(force: true) écrit même sans modification', () async {
    await writeVault();
    final (ctrl, writes) = await openController();
    await ctrl.save(force: true);
    expect(writes(), 1);
  });

  test('scheduleSave() regroupe une rafale de mutations', () async {
    await writeVault();
    final (ctrl, writes) = await openController();

    final entry = ctrl.allEntries.first;
    await ctrl.toggleFavorite(entry);
    await ctrl.toggleFavorite(entry);
    await ctrl.toggleFavorite(entry);
    expect(writes(), 0, reason: 'la sauvegarde est différée');
    expect(entry.isFavorite, isTrue, reason: 'l\'UI est notifiée tout de suite');

    // On sonde jusqu'à ce que l'écriture déclenchée par le minuteur soit
    // comptabilisée, plutôt que de dormir une marge fixe (voir [waitUntil]).
    await waitUntil(() => writes() > 0);
    expect(writes(), 1, reason: 'trois clics = une écriture');
    ctrl.dispose();
  });

  test('save() vide la sauvegarde différée (pas de doublon)', () async {
    await writeVault();
    final (ctrl, writes) = await openController();

    await ctrl.toggleFavorite(ctrl.allEntries.first);
    await ctrl.save();
    expect(writes(), 1);
    // Le minuteur différé a été annulé : rien de plus après l'échéance.
    await Future<void>.delayed(
      VaultController.saveDebounce + const Duration(milliseconds: 200),
    );
    expect(writes(), 1);
    ctrl.dispose();
  });

  test('lock() écrit un coffre modifié avant d\'effacer la clé', () async {
    await writeVault();
    final (ctrl, writes) = await openController();

    ctrl.allEntries.first.title = 'Renommé';
    ctrl.lock();
    expect(ctrl.isUnlocked, isFalse);

    // L'écriture est asynchrone (le verrouillage, lui, est synchrone) : on
    // sonde jusqu'à ce qu'elle soit terminée, puis on relit le fichier avec le
    // mot de passe — la modification doit y être.
    await waitUntil(() => writes() > 0);
    expect(writes(), 1);

    final bytes = await File(vaultPath).readAsBytes();
    final reopened = await VaultFile.open(bytes, 'master');
    expect(reopened.entries.map((e) => e.title), contains('Renommé'));
  });

  test('lock() d\'un coffre intact n\'écrit pas', () async {
    await writeVault();
    final (ctrl, writes) = await openController();
    ctrl.lock();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(writes(), 0);
  });
}
