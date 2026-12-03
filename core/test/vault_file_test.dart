import 'dart:typed_data';

import 'package:kdbx/kdbx.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:test/test.dart';

/// Tests d'intégration du coffre : création, sauvegarde, ouverture,
/// mot de passe erroné, altération.
///
/// Le KDF par défaut (128 MiB) est lent en test : on utilise une config
/// allégée (16 MiB, 2 itérations) — la logique est identique.
final _fastConfig = const VaultConfig(kdfMemoryKiB: 16 * 1024);

void main() {
  late Uint8List vaultBytes;

  Entry addEntry(UnlockedVault vault, String user, String pwd) {
    final entry = vault.rootGroup.createEntry();
    entry.username = user;
    entry.password = pwd;
    return entry;
  }

  String firstPassword(UnlockedVault vault) =>
      vault.rootGroup.entries.first.password!;

  setUpAll(() async {
    final vault = await VaultFile.create(
      'correct horse battery staple',
      name: 'Test Vault',
      config: _fastConfig,
    );
    addEntry(vault, 'alice', 's3cr3t!');
    addEntry(vault, 'bob', 'p@ssw0rd42');
    vaultBytes = await vault.save();
  });

  test('le fichier commence par le magic MPQ1', () {
    expect(vaultBytes.sublist(0, 4), [0x4D, 0x50, 0x51, 0x31]);
  });

  test('ouverture avec le bon mot de passe', () async {
    final vault = await VaultFile.open(vaultBytes, 'correct horse battery staple');
    expect(vault.name, 'Test Vault');
    expect(vault.rootGroup.entries.length, 2);
    expect(firstPassword(vault), 's3cr3t!');
  });

  test('mot de passe erroné → WrongPasswordException', () async {
    await expectLater(
      VaultFile.open(vaultBytes, 'wrong password'),
      throwsA(isA<WrongPasswordException>()),
    );
  });

  test('fichier altéré (ciphertext) → WrongPasswordException (tag GCM)',
      () async {
    final tampered = Uint8List.fromList(vaultBytes);
    tampered[tampered.length - 1] ^= 0xFF;
    await expectLater(
      VaultFile.open(tampered, 'correct horse battery staple'),
      throwsA(isA<WrongPasswordException>()),
    );
  });

  test('fichier altéré (clé publique KEM) → WrongPasswordException', () async {
    final tampered = Uint8List.fromList(vaultBytes);
    tampered[48] ^= 0xFF; // premier octet de la clé publique KEM
    await expectLater(
      VaultFile.open(tampered, 'correct horse battery staple'),
      throwsA(isA<WrongPasswordException>()),
    );
  });

  test('magic invalide → UnsupportedVaultException', () async {
    final bad = Uint8List.fromList(vaultBytes);
    bad[0] = 0x00;
    await expectLater(
      VaultFile.open(bad, 'correct horse battery staple'),
      throwsA(isA<UnsupportedVaultException>()),
    );
  });

  test('cycle complet : ouvrir, modifier, sauvegarder, rouvrir', () async {
    final vault = await VaultFile.open(vaultBytes, 'correct horse battery staple');
    addEntry(vault, 'carol', 'car0l!');
    final bytes2 = await vault.save();

    // La sauvegarde a tourné le MasterSeed : le fichier a changé.
    expect(bytes2, isNot(vaultBytes));

    final vault2 =
        await VaultFile.open(bytes2, 'correct horse battery staple');
    expect(vault2.rootGroup.entries.length, 3);
    final names = vault2.rootGroup.entries.map((e) => e.username).toSet();
    expect(names, {'alice', 'bob', 'carol'});
  });

  test('plusieurs sauvegardes consécutives (clé KDF en cache)', () async {
    final vault = await VaultFile.open(vaultBytes, 'correct horse battery staple');
    final b1 = await vault.save();
    addEntry(vault, 'dave', 'd4ve!');
    final b2 = await vault.save();
    final vault2 =
        await VaultFile.open(b2, 'correct horse battery staple');
    expect(vault2.rootGroup.entries.length, 3);
    expect(b1, isNot(b2));
  });

  test('le KDBX4 interne est spec-compliant (M en octets, Argon2d)', () async {
    // L'enveloppe stocke la mémoire en KiB (format MagicPassword)…
    final (header, kemCt, _, _, _) = Envelope.parse(vaultBytes);
    expect(header.kdfMemoryKiB, 16 * 1024);
    expect(header.kdfIterations, 2);
    expect(header.kdfParallelism, 1);
    expect(header.kdfVersion, 0x13);
    expect(header.outerSalt.length, 32);
    expect(header.kemPublicKey.length, 1216);
    expect(kemCt.length, HybridKem.ciphertextLen);

    // …mais le header KDBX4 interne, lui, doit stocker M en octets (spec
    // KDBX4) sinon KeePassXC dérive avec M/1024 octets et rejette la clé.
    final vault = await VaultFile.open(vaultBytes, 'correct horse battery staple');
    final inner = await vault.file.save();
    final innerHeader = KdbxHeader.read(ReaderHelper(inner));
    expect(KdfField.memory.read(innerHeader.readKdfParameters), 16 * 1024 * 1024);
  });

  test('verrouillage du coffre (lock/dispose) efface la clé KDF', () async {
    final vault = await VaultFile.open(vaultBytes, 'correct horse battery staple');
    expect(vault.isLocked, isFalse);
    expect(vault.cachedKey.transformedKey.any((b) => b != 0), isTrue);

    vault.lock();
    expect(vault.isLocked, isTrue);
    expect(vault.cachedKey.transformedKey.every((b) => b == 0), isTrue);
    expect(() => vault.file, throwsStateError);
    expect(() => vault.rootGroup, throwsStateError);
    expect(() => vault.save(), throwsStateError);
  });

  test('paramètres KDF hors bornes dans l enveloppe → CorruptVaultException', () {
    // Mémoire < 8 MiB
    final badMem = Uint8List.fromList(vaultBytes);
    ByteData.sublistView(badMem).setUint32(6, 1024, Endian.big); // 1 MiB < 8 MiB
    expect(() => Envelope.parse(badMem), throwsA(isA<CorruptVaultException>()));

    // Itérations = 0
    final badIter = Uint8List.fromList(vaultBytes);
    ByteData.sublistView(badIter).setUint16(10, 0, Endian.big);
    expect(() => Envelope.parse(badIter), throwsA(isA<CorruptVaultException>()));

    // Parallélisme = 0
    final badPar = Uint8List.fromList(vaultBytes);
    badPar[12] = 0;
    expect(() => Envelope.parse(badPar), throwsA(isA<CorruptVaultException>()));

    // Version inconnue
    final badVer = Uint8List.fromList(vaultBytes);
    badVer[13] = 0x99;
    expect(() => Envelope.parse(badVer), throwsA(isA<CorruptVaultException>()));
  });

  test('ciphertext tronqué (< 16 octets de tag) → CorruptVaultException', () {
    // Tronquer l'enveloppe pour que le ciphertext soit inférieur à 16 octets
    final headerOnly = vaultBytes.sublist(
      0,
      14 + 32 + 2 + 1216 + 2 + 1120 + 2 + 12 + 8,
    );
    expect(() => Envelope.parse(headerOnly), throwsA(isA<CorruptVaultException>()));
  });

  group('changement de mot de passe maître', () {
    test('le coffre s\'ouvre avec le nouveau mot de passe, plus l\'ancien',
        () async {
      final vault = await VaultFile.open(
        vaultBytes,
        'correct horse battery staple',
      );
      await vault.changePassword('nOUVEAU mot de passe 42');
      final bytes = await vault.save();

      // Le nouveau mot de passe ouvre le coffre…
      final reopened = await VaultFile.open(bytes, 'nOUVEAU mot de passe 42');
      expect(reopened.name, 'Test Vault');
      expect(reopened.rootGroup.entries.length, 2);

      // …et l\'ancien ne passe plus (vérification KEM).
      expect(
        () => VaultFile.open(bytes, 'correct horse battery staple'),
        throwsA(isA<WrongPasswordException>()),
      );
    });

    test('le contenu est préservé après le changement', () async {
      final vault = await VaultFile.open(vaultBytes, 'correct horse battery staple');
      await vault.changePassword('nouveau');
      final bytes = await vault.save();
      final reopened = await VaultFile.open(bytes, 'nouveau');
      expect(firstPassword(reopened), firstPassword(vault));
      expect(reopened.rootGroup.entries.length, 2);
    });

    test('sans sauvegarde, le fichier sur disque garde l\'ancien mot de passe',
        () async {
      final vault = await VaultFile.open(vaultBytes, 'correct horse battery staple');
      await vault.changePassword('nouveau');
      // Pas de save : vaultBytes (disque) est inchangé → l\'ancien mot de passe
      // ouvre toujours, le nouveau non.
      expect(
        () => VaultFile.open(vaultBytes, 'nouveau'),
        throwsA(isA<WrongPasswordException>()),
      );
      final stillOld = await VaultFile.open(vaultBytes, 'correct horse battery staple');
      expect(stillOld.rootGroup.entries.length, 2);
    });

    test('le sel KDF est renouvelé lors du changement de mot de passe', () async {
      final vault = await VaultFile.open(vaultBytes, 'correct horse battery staple');
      final oldSalt = Uint8List.fromList(vault.envelope.outerSalt);
      await vault.changePassword('nouveau mot de passe');
      expect(vault.envelope.outerSalt, isNot(equals(oldSalt)));

      final bytes = await vault.save();
      final reopened = await VaultFile.open(bytes, 'nouveau mot de passe');
      expect(reopened.envelope.outerSalt, equals(vault.envelope.outerSalt));
      expect(reopened.envelope.outerSalt, isNot(equals(oldSalt)));
    });

    test('le coffre verrouillé refuse changePassword', () async {
      final vault = await VaultFile.open(vaultBytes, 'correct horse battery staple');
      vault.lock();
      expect(
        () => vault.changePassword('nouveau'),
        throwsA(isA<StateError>()),
      );
    });
  });
}
