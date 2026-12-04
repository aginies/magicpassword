import 'dart:async';
import 'dart:math';
import 'dart:typed_data';


import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:test/test.dart';

/// Garde-fou : le KDF et l'enveloppe ne tournent **pas** sur l'isolate
/// appelant (celui de l'UI dans l'app Flutter).
///
/// Argon2d coûte ≈1 s aux paramètres par défaut et AES-GCM ≈1,3 Mo/s en pur
/// Dart : exécutés sur l'isolate de l'UI, ils gèlent l'interface (aucun spinner
/// ne peut même s'afficher). Ces tests vérifient le contrat, pas la vitesse
/// absolue de la machine.
void main() {
  /// KDF volontairement lent (≈250 ms hors isolate) : s'il tournait sur
  /// l'isolate appelant, le trou d'horloge serait franc.
  const slowConfig = VaultConfig(kdfMemoryKiB: 32 * 1024, kdfIterations: 2);

  /// Mesure le plus grand trou de la boucle d'événements de l'isolate courant
  /// pendant que [body] s'exécute.
  Future<int> maxStallWhile(Future<void> Function() body) async {
    final stalls = <int>[];
    var last = DateTime.now();
    final timer = Timer.periodic(const Duration(milliseconds: 2), (_) {
      final now = DateTime.now();
      stalls.add(now.difference(last).inMilliseconds);
      last = now;
    });
    await body();
    timer.cancel();
    return stalls.isEmpty ? 0 : stalls.reduce(max);
  }

  test('create, open et save délèguent à un isolate de travail', () async {
    final before = VaultFile.debugIsolateSpawns;
    final vault = await VaultFile.create('pw', config: slowConfig);
    final bytes = await vault.save();
    await VaultFile.open(bytes, 'pw');
    // create + save + open : trois étapes coûteuses, trois isolates.
    expect(VaultFile.debugIsolateSpawns - before, 3);
  });

  test('la dérivation de clé ne bloque pas l\'isolate appelant', () async {
    final vault = await VaultFile.create('pw', config: slowConfig);
    final bytes = await vault.save();

    final stall = await maxStallWhile(() async {
      await VaultFile.open(bytes, 'pw');
    });
    // Si Argon2 tournait sur cet isolate, le trou vaudrait ~250 ms (et bien
    // plus sur un runner CI lent) : la marge reste large pour la gigue.
    expect(
      stall,
      lessThan(150),
      reason: 'le KDF a bloqué la boucle d\'événements $stall ms',
    );
  });

  test('les erreurs typées survivent au passage d\'isolate', () async {
    final vault = await VaultFile.create('pw', config: slowConfig);
    final bytes = await vault.save();

    await expectLater(
      VaultFile.open(bytes, 'mauvais'),
      throwsA(isA<WrongPasswordException>()),
    );

    // Enveloppe tronquée : erreur de format, pas un `RemoteError`.
    await expectLater(
      VaultFile.open(Uint8List.sublistView(bytes, 0, 20), 'pw'),
      throwsA(isA<CorruptVaultException>()),
    );

    // Magic inconnu : format non pris en charge.
    final other = Uint8List.fromList(bytes);
    other[0] = 0x00;
    await expectLater(
      VaultFile.open(other, 'pw'),
      throwsA(isA<UnsupportedVaultException>()),
    );
  });

  test('le coffre renvoyé par l\'isolate est intact', () async {
    final vault = await VaultFile.create('pw', config: slowConfig);
    final entry = vault.rootGroup.createEntry()
      ..title = 'Banque'
      ..password = 'secret';
    final opened = await VaultFile.open(await vault.save(), 'pw');
    expect(opened.envelope.outerSalt, vault.envelope.outerSalt);
    expect(opened.envelope.kemPublicKey, vault.envelope.kemPublicKey);
    expect(opened.envelope.kdfMemoryKiB, slowConfig.kdfMemoryKiB);
    expect(opened.envelope.kdfIterations, slowConfig.kdfIterations);
    expect(opened.rootGroup.entries.first.title, entry.title);
    expect(opened.rootGroup.entries.first.password, 'secret');
  });

  test('la clé dérivée hors isolate est celle du KDBX4 interne', () async {
    // Le KDBX4 interne est relu avec la clé dérivée dans l'isolate (pas de
    // second KDF) : l'empreinte KDF en cache doit être celle du fichier
    // interne, sinon la sauvegarde suivante chiffrerait avec une autre clé.
    final vault = await VaultFile.create('pw', config: slowConfig);
    vault.rootGroup.createEntry()
      ..title = 'Entrée'
      ..password = 'initial';
    final opened = await VaultFile.open(await vault.save(), 'pw');
    expect(opened.cachedKey.kdfFingerprint, opened.file.kdfFingerprint);

    // Et cette clé sert bien à réécrire le coffre : un aller-retour de plus
    // doit fonctionner sans jamais redemander le mot de passe.
    opened.rootGroup.entries.first.password = 'rotated';
    final again = await VaultFile.open(await opened.save(), 'pw');
    expect(again.rootGroup.entries.first.password, 'rotated');
  });
}
