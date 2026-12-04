import 'dart:math';
import 'dart:typed_data';

import 'package:kdbx/kdbx.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:test/test.dart';

/// Vault integration tests: creation, save, open, wrong password, tampering.
///
/// The default KDF (128 MiB) is slow in tests: a lighter config is used
/// (16 MiB, 2 iterations) — the logic is identical.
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

  test('the file starts with the MPQ1 magic', () {
    expect(vaultBytes.sublist(0, 4), [0x4D, 0x50, 0x51, 0x31]);
  });

  test('opening with the correct password', () async {
    final vault = await VaultFile.open(vaultBytes, 'correct horse battery staple');
    expect(vault.name, 'Test Vault');
    expect(vault.rootGroup.entries.length, 2);
    expect(firstPassword(vault), 's3cr3t!');
  });

  test('wrong password → WrongPasswordException', () async {
    await expectLater(
      VaultFile.open(vaultBytes, 'wrong password'),
      throwsA(isA<WrongPasswordException>()),
    );
  });

  test('tampered file (ciphertext) → WrongPasswordException (GCM tag)',
      () async {
    final tampered = Uint8List.fromList(vaultBytes);
    tampered[tampered.length - 1] ^= 0xFF;
    await expectLater(
      VaultFile.open(tampered, 'correct horse battery staple'),
      throwsA(isA<WrongPasswordException>()),
    );
  });

  test('tampered file (KEM public key) → WrongPasswordException', () async {
    final tampered = Uint8List.fromList(vaultBytes);
    tampered[48] ^= 0xFF; // first byte of the KEM public key
    await expectLater(
      VaultFile.open(tampered, 'correct horse battery staple'),
      throwsA(isA<WrongPasswordException>()),
    );
  });

  test('invalid magic → UnsupportedVaultException', () async {
    final bad = Uint8List.fromList(vaultBytes);
    bad[0] = 0x00;
    await expectLater(
      VaultFile.open(bad, 'correct horse battery staple'),
      throwsA(isA<UnsupportedVaultException>()),
    );
  });

  test('full cycle: open, modify, save, reopen', () async {
    final vault = await VaultFile.open(vaultBytes, 'correct horse battery staple');
    addEntry(vault, 'carol', 'car0l!');
    final bytes2 = await vault.save();

    // The save rotated the MasterSeed: the file changed.
    expect(bytes2, isNot(vaultBytes));

    final vault2 =
        await VaultFile.open(bytes2, 'correct horse battery staple');
    expect(vault2.rootGroup.entries.length, 3);
    final names = vault2.rootGroup.entries.map((e) => e.username).toSet();
    expect(names, {'alice', 'bob', 'carol'});
  });

  test('several consecutive saves (cached KDF key)', () async {
    final vault = await VaultFile.open(vaultBytes, 'correct horse battery staple');
    final b1 = await vault.save();
    addEntry(vault, 'dave', 'd4ve!');
    final b2 = await vault.save();
    final vault2 =
        await VaultFile.open(b2, 'correct horse battery staple');
    expect(vault2.rootGroup.entries.length, 3);
    expect(b1, isNot(b2));
  });

  test('the inner KDBX4 is spec-compliant (M in bytes, Argon2d)', () async {
    // The envelope stores memory in KiB (MagicPassword format)…
    final (header, kemCt, _, _, _) = Envelope.parse(vaultBytes);
    expect(header.kdfMemoryKiB, 16 * 1024);
    expect(header.kdfIterations, 2);
    expect(header.kdfParallelism, 1);
    expect(header.kdfVersion, 0x13);
    expect(header.outerSalt.length, 32);
    expect(header.kemPublicKey.length, 1216);
    expect(kemCt.length, HybridKem.ciphertextLen);

    // …but the inner KDBX4 header must store M in bytes (KDBX4 spec),
    // otherwise KeePassXC derives with M/1024 bytes and rejects the key.
    final vault = await VaultFile.open(vaultBytes, 'correct horse battery staple');
    final inner = await vault.file.save();
    final innerHeader = KdbxHeader.read(ReaderHelper(inner));
    expect(KdfField.memory.read(innerHeader.readKdfParameters), 16 * 1024 * 1024);
  });

  test('locking the vault (lock/dispose) clears the KDF key', () async {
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

  test('out-of-range KDF parameters in the envelope → CorruptVaultException', () {
    // Memory < 8 MiB
    final badMem = Uint8List.fromList(vaultBytes);
    ByteData.sublistView(badMem).setUint32(6, 1024, Endian.big); // 1 MiB < 8 MiB
    expect(() => Envelope.parse(badMem), throwsA(isA<CorruptVaultException>()));

    // Iterations = 0
    final badIter = Uint8List.fromList(vaultBytes);
    ByteData.sublistView(badIter).setUint16(10, 0, Endian.big);
    expect(() => Envelope.parse(badIter), throwsA(isA<CorruptVaultException>()));

    // Parallelism = 0
    final badPar = Uint8List.fromList(vaultBytes);
    badPar[12] = 0;
    expect(() => Envelope.parse(badPar), throwsA(isA<CorruptVaultException>()));

    // Unknown version
    final badVer = Uint8List.fromList(vaultBytes);
    badVer[13] = 0x99;
    expect(() => Envelope.parse(badVer), throwsA(isA<CorruptVaultException>()));
  });

  group('hostile or damaged file (S7)', () {
    /// Contrat de [VaultFile.open] : une exception typée, jamais un plantage
    /// (`RangeError`, `FormatException`… ne doivent pas traverser l'isolate).
    final typed = throwsA(
      anyOf(
        isA<CorruptVaultException>(),
        isA<WrongPasswordException>(),
        isA<UnsupportedVaultException>(),
      ),
    );

    test('truncated at any header boundary → typed exception', () async {
      // Toutes les frontières de champs de l'enveloppe, plus quelques coupes
      // dans le KDBX4 chiffré (tag GCM incomplet).
      const headerLen = 14 + 32 + 2 + 1216 + 2 + 1120 + 2 + 12;
      final cuts = <int>{
        0, 1, 3, 4, 5, 6, 10, 12, 13, 14, 20, 45, 46, 47, 48, 100,
        headerLen - 1, headerLen, headerLen + 1, headerLen + 8,
        headerLen + 16, vaultBytes.length - 1,
      };
      for (final n in cuts) {
        await expectLater(
          VaultFile.open(vaultBytes.sublist(0, n), 'correct horse battery staple'),
          typed,
          reason: 'coupe à $n octets',
        );
      }
    });

    test('random bytes behind a valid magic and version → typed exception',
        () async {
      final random = Random(1234);
      final forged = Uint8List(4096);
      forged.setAll(0, Envelope.magic);
      forged[4] = Envelope.currentVersion;
      for (var i = 5; i < forged.length; i++) {
        forged[i] = random.nextInt(256);
      }
      await expectLater(VaultFile.open(forged, 'whatever'), typed);
    });

    test('absurd KDF parameters are refused before any KDF work (S8)', () async {
      // Le KDF tourne *avant* l'authentification : un fichier forgé ne doit
      // pas pouvoir réclamer 1 GiB et 100 itérations (déni de service).
      final cases = <String, void Function(Uint8List)>{
        'memory 1 GiB': (b) =>
            ByteData.sublistView(b).setUint32(6, 1024 * 1024, Endian.big),
        'iterations 100': (b) =>
            ByteData.sublistView(b).setUint16(10, 100, Endian.big),
        'parallelism 64': (b) => b[12] = 64,
      };
      for (final entry in cases.entries) {
        final forged = Uint8List.fromList(vaultBytes);
        entry.value(forged);
        await expectLater(
          VaultFile.open(forged, 'correct horse battery staple'),
          throwsA(
            isA<CorruptVaultException>().having(
              (e) => e.message,
              'message',
              contains('allowed'),
            ),
          ),
          reason: entry.key,
        );
      }
    });
  });

  test('truncated ciphertext (< 16-byte tag) → CorruptVaultException', () {
    // Truncates the envelope so that the ciphertext is shorter than 16 bytes
    final headerOnly = vaultBytes.sublist(
      0,
      14 + 32 + 2 + 1216 + 2 + 1120 + 2 + 12 + 8,
    );
    expect(() => Envelope.parse(headerOnly), throwsA(isA<CorruptVaultException>()));
  });

  group('master password change', () {
    test('the vault opens with the new password, not the old one',
        () async {
      final vault = await VaultFile.open(
        vaultBytes,
        'correct horse battery staple',
      );
      await vault.changePassword('nOUVEAU mot de passe 42');
      final bytes = await vault.save();

      // The new password opens the vault…
      final reopened = await VaultFile.open(bytes, 'nOUVEAU mot de passe 42');
      expect(reopened.name, 'Test Vault');
      expect(reopened.rootGroup.entries.length, 2);

      // …and the old one no longer works (KEM check).
      expect(
        () => VaultFile.open(bytes, 'correct horse battery staple'),
        throwsA(isA<WrongPasswordException>()),
      );
    });

    test('the content is preserved after the change', () async {
      final vault = await VaultFile.open(vaultBytes, 'correct horse battery staple');
      await vault.changePassword('nouveau');
      final bytes = await vault.save();
      final reopened = await VaultFile.open(bytes, 'nouveau');
      expect(firstPassword(reopened), firstPassword(vault));
      expect(reopened.rootGroup.entries.length, 2);
    });

    test('without a save, the file on disk keeps the old password',
        () async {
      final vault = await VaultFile.open(vaultBytes, 'correct horse battery staple');
      await vault.changePassword('nouveau');
      // No save: vaultBytes (disk) is unchanged → the old password still
      // opens the vault, the new one does not.
      expect(
        () => VaultFile.open(vaultBytes, 'nouveau'),
        throwsA(isA<WrongPasswordException>()),
      );
      final stillOld = await VaultFile.open(vaultBytes, 'correct horse battery staple');
      expect(stillOld.rootGroup.entries.length, 2);
    });

    test('the KDF salt is renewed on a password change', () async {
      final vault = await VaultFile.open(vaultBytes, 'correct horse battery staple');
      final oldSalt = Uint8List.fromList(vault.envelope.outerSalt);
      await vault.changePassword('nouveau mot de passe');
      expect(vault.envelope.outerSalt, isNot(equals(oldSalt)));

      final bytes = await vault.save();
      final reopened = await VaultFile.open(bytes, 'nouveau mot de passe');
      expect(reopened.envelope.outerSalt, equals(vault.envelope.outerSalt));
      expect(reopened.envelope.outerSalt, isNot(equals(oldSalt)));
    });

    test('a locked vault refuses changePassword', () async {
      final vault = await VaultFile.open(vaultBytes, 'correct horse battery staple');
      vault.lock();
      expect(
        () => vault.changePassword('nouveau'),
        throwsA(isA<StateError>()),
      );
    });
  });
}
