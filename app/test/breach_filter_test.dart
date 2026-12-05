import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:path/path.dart' as p;

import 'package:magicpassword/state/vault_controller.dart';

import 'support/fast_config.dart';
import 'support/temp_dir.dart';

/// Tests of the opt-in "Breached" filter: the password → occurrence map is
/// produced by an injected scanner (the real one queries the "Pwned
/// Passwords" API in k-anonymity — see `core/lib/vault/breach.dart`), with
/// fail-closed behaviour on network errors and full invalidation when the
/// setting is toggled or the data changes.
void main() {
  late Directory tempDir;
  late String vaultPath;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('mp-breach');
    vaultPath = p.join(tempDir.path, 'vault.mpvault');
  });

  tearDown(() async => deleteTempDir(tempDir));

  Future<VaultController> makeVault() async {
    final vault = await VaultFile.create('master', config: fastConfig);
    vault.rootGroup.createEntry()
      ..title = 'Fuité'
      ..entryType = 'web'
      ..password = 'password123';
    vault.rootGroup.createEntry()
      ..title = 'Saine'
      ..entryType = 'web'
      ..password = 'Tr0ub4dour&Gr33n!9552';
    await File(vaultPath).writeAsBytes(await vault.save(), flush: true);
    final ctrl = VaultController(vaultPath: vaultPath);
    await ctrl.unlock('master');
    return ctrl;
  }

  /// Scanner factice : uniquement « password123 » est considéré fuité.
  BreachScan fakeScanner({Map<String, int>? result, bool fail = false}) =>
      (passwords, {onProgress}) async {
        if (fail) throw Exception('network down');
        final found = result ?? {'password123': 42};
        onProgress?.call(found, 1, 1);
        return found;
      };

  /// Attend la fin du scan (polling de [VaultController.breachScanning],
  /// vrai tant que des lots sont en vol — le scan étant incrémental).
  Future<void> waitForScan(VaultController ctrl) async {
    for (var i = 0; i < 500; i++) {
      if (!ctrl.breachScanning && !ctrl.isFiltering) return;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    fail('the breach scan did not finish');
  }

  test('filter off by default: the chip state is inert, no scan is run',
      () async {
    final ctrl = await makeVault();
    expect(ctrl.breachCheckEnabled, isFalse);
    var calls = 0;
    ctrl.breachScanner = (passwords, {onProgress}) async {
      calls++;
      return {'password123': 42};
    };
    // Même demandé explicitement, le scan ne part pas tant que le réglage
    // est éteint (opt-in) : échec fermé, carte vide.
    ctrl.setFilter(EntryFilter.breached);
    await waitForScan(ctrl);
    expect(calls, 0);
    expect(ctrl.visibleEntries, isEmpty);
    expect(ctrl.breachScanFailed, isFalse);
  });

  test('"breached" filter: only breached passwords are listed', () async {
    final ctrl = await makeVault();
    ctrl.breachCheckEnabled = true;
    // Scanner qui tard : tant que le tout premier lot n'est pas rendu, la
    // carte est vide et [isFiltering] vrai (indicateur, pas « aucun
    // résultat »). Les lots suivants sont couverts par le test
    // « incremental scan » ci-dessous.
    ctrl.breachScanner = (passwords, {onProgress}) async {
      await Future<void>.delayed(const Duration(milliseconds: 40));
      onProgress?.call({'password123': 42}, 1, 1);
      return {'password123': 42};
    };

    ctrl.setFilter(EntryFilter.breached);
    // Pendant le scan : liste vide + indicateur.
    expect(ctrl.isFiltering, isTrue);
    expect(ctrl.visibleEntries, isEmpty);

    await waitForScan(ctrl);
    expect(ctrl.isFiltering, isFalse);
    expect(ctrl.visibleEntries.map((e) => e.title), ['Fuité']);
  });

  test('network failure: fail closed (nothing listed), failure flagged',
      () async {
    final ctrl = await makeVault();
    ctrl.breachCheckEnabled = true;
    ctrl.breachScanner = fakeScanner(fail: true);

    ctrl.setFilter(EntryFilter.breached);
    await waitForScan(ctrl);
    // Échec fermé : aucune entrée présentée comme compromise…
    expect(ctrl.visibleEntries, isEmpty);
    // …mais l'UI peut le signaler (pas un « aucun résultat » trompeur).
    expect(ctrl.breachScanFailed, isTrue);
  });

  test('data change re-runs the scan while the filter is active', () async {
    final ctrl = await makeVault();
    ctrl.breachCheckEnabled = true;
    var calls = 0;
    ctrl.breachScanner = (passwords, {onProgress}) async {
      calls++;
      return {'password123': 42};
    };

    ctrl.setFilter(EntryFilter.breached);
    await waitForScan(ctrl);
    expect(calls, 1);
    expect(ctrl.visibleEntries.map((e) => e.title), ['Fuité']);

    // Modification d'une entrée : les caches sont invalidés, le scan
    // (filtre toujours actif) est relancé.
    final entry =
        ctrl.allEntries.firstWhere((e) => e.title == 'Saine');
    final draft = EntryDraft.fromEntry(entry)
      ..[EntryField.password] = 'password123';
    await ctrl.updateEntry(entry, draft);
    await waitForScan(ctrl);
    expect(calls, 2);
    // Les deux entrées partagent maintenant le mot de passe fuité.
    expect(
        ctrl.visibleEntries.map((e) => e.title),
        containsAll(['Fuité', 'Saine']));
  });

  test('disabling the setting clears results and leaves the filter', () async {
    final ctrl = await makeVault();
    ctrl.breachCheckEnabled = true;
    ctrl.breachScanner = fakeScanner();
    ctrl.setFilter(EntryFilter.breached);
    await waitForScan(ctrl);
    expect(ctrl.visibleEntries, isNotEmpty);

    ctrl.breachCheckEnabled = false;
    // Le filtre « Compromis » disparaît (retour à « Tous ») et la carte est
    // effacée : aucune donnée de scan ne subsiste après désactivation.
    expect(ctrl.filter, EntryFilter.all);
    expect(ctrl.visibleEntries, isNotEmpty); // liste « Tous » intacte

    // Réactivation : un nouveau scan est lancé à la prochaine sélection.
    var calls = 0;
    ctrl.breachScanner = (passwords, {onProgress}) async {
      calls++;
      return {'password123': 42};
    };
    ctrl.breachCheckEnabled = true;
    ctrl.setFilter(EntryFilter.breached);
    await waitForScan(ctrl);
    expect(calls, 1);
  });

  test('incremental scan: partial results are listed while it runs',
      () async {
    final ctrl = await makeVault();
    ctrl.breachCheckEnabled = true;
    // Deux lots : le premier confirme « Fuité », le second n'apporte rien.
    // Le scan ne se termine que quand le test relâche [gate].
    final gate = Completer<void>();
    ctrl.breachScanner = (passwords, {onProgress}) async {
      onProgress?.call({'password123': 42}, 1, 2);
      await gate.future;
      onProgress?.call({'password123': 42}, 2, 2);
      return {'password123': 42};
    };

    ctrl.setFilter(EntryFilter.breached);
    await Future<void>.delayed(Duration.zero);
    // Premier lot publié : la liste montre déjà le résultat partiel, le
    // scan continue en arrière-plan (aucun gel jusqu'au dernier lot).
    expect(ctrl.breachScanning, isTrue);
    expect(ctrl.breachScanProgress, 0.5);
    expect(ctrl.visibleEntries.map((e) => e.title), ['Fuité']);

    gate.complete();
    await waitForScan(ctrl);
    expect(ctrl.breachScanning, isFalse);
    expect(ctrl.breachScanProgress, 1.0);
    expect(ctrl.visibleEntries.map((e) => e.title), ['Fuité']);
  });

  test('mid-scan failure keeps the batches already confirmed', () async {
    final ctrl = await makeVault();
    ctrl.breachCheckEnabled = true;
    ctrl.breachScanner = (passwords, {onProgress}) async {
      onProgress?.call({'password123': 42}, 1, 2);
      throw Exception('network down');
    };

    ctrl.setFilter(EntryFilter.breached);
    await waitForScan(ctrl);
    // Panne en cours de scan : le lot déjà confirmé reste listé (résultat
    // vrai), la panne est signalée — échec fermé pour le reste.
    expect(ctrl.breachScanFailed, isTrue);
    expect(ctrl.visibleEntries.map((e) => e.title), ['Fuité']);
  });

  test('lock clears the scan map (privacy)', () async {
    final ctrl = await makeVault();
    ctrl.breachCheckEnabled = true;
    ctrl.breachScanner = fakeScanner();
    ctrl.setFilter(EntryFilter.breached);
    await waitForScan(ctrl);
    expect(ctrl.visibleEntries, isNotEmpty);

    // Hygiène mémoire : le verrouillage notifie le vidage du cache réseau
    // des réponses k-anonymat (branché dans `main` via
    // `VaultController.onBreachCacheClear`).
    var cacheCleared = 0;
    ctrl.onBreachCacheClear = () => cacheCleared++;

    ctrl.lock();
    // Verrouillé : plus rien du scan (carte effacée, filtre réinitialisé).
    expect(ctrl.visibleEntries, isEmpty);
    expect(ctrl.filter, EntryFilter.favorites);
    expect(cacheCleared, 1);
  });
}