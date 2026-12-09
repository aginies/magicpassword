import 'dart:convert' show utf8;
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:kdbx/kdbx.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:pqcrypto/pqcrypto.dart' hide sha256;
import 'package:pointycastle/key_derivators/api.dart';
import 'package:pointycastle/key_derivators/argon2.dart';
import 'package:test/test.dart';

/// Interoperability test: the inner KDBX4 of a MagicPassword vault must be a
/// standard KDBX4 file, openable with the master password by any KDBX4 reader
/// (KeePassXC, KeeWeb, …).
///
/// The inner KDBX4 is extracted by replaying the derivation with the public
/// primitives (HKDF, ML-KEM-768, X25519, AES-GCM), then opened with
/// `KdbxFormat.read` + `PasswordCredentials` — the fork's standard KDF path,
/// identical to what third-party software would run.
void main() {
  const password = 'interop master password';
  const config = VaultConfig(kdfMemoryKiB: 16 * 1024);
  late Uint8List vaultBytes;

  // Replays the documented derivation (VaultFile._deriveKemKeyPair).
  (Uint8List, Uint8List) deriveKemKeyPair(Uint8List argon) {
    final zeros = Uint8List(32);
    final seed64 = Hkdf.derive(
      ikm: argon,
      salt: zeros,
      info: Uint8List.fromList('mpq1-kem-seed'.codeUnits),
      length: 64,
    );
    final (ek, dk) = KyberKem(KyberLevel.kem768).generateKeyPair(seed64);
    final xsk = Hkdf.derive(
      ikm: argon,
      salt: zeros,
      info: Uint8List.fromList('mpq1-x25519'.codeUnits),
      length: 32,
    );
    final xpk = X25519.publicKeyFromSecret(xsk);
    final pk = Uint8List(HybridKem.publicKeyLen)
      ..setRange(0, HybridKem.ekLen, ek)
      ..setRange(HybridKem.ekLen, HybridKem.publicKeyLen, xpk);
    final sk = Uint8List(HybridKem.secretKeyLen)
      ..setRange(0, HybridKem.dkLen, dk)
      ..setRange(HybridKem.dkLen, HybridKem.secretKeyLen, xsk);
    return (pk, sk);
  }

  /// Argon2d(composite KDBX4 key, salt, m, t, p, v) — recomputed here with
  /// pointycastle, independently of VaultFile's internal implementation.
  ///
  /// The KDF input is the composite KDBX4 key: `SHA-256(SHA-256(pw))`
  /// (KeyData = SHA-256 of the password, composite = SHA-256(KeyData)).
  Uint8List argonOf(EnvelopeHeader header) {
    final keyData = crypto.sha256.convert(utf8.encode(password)).bytes;
    final input =
        crypto.sha256.convert(keyData).bytes as Uint8List;
    final generator = Argon2BytesGenerator()
      ..init(
        Argon2Parameters(
          Argon2Parameters.ARGON2_d,
          header.outerSalt,
          desiredKeyLength: 32,
          iterations: header.kdfIterations,
          memory: header.kdfMemoryKiB,
          lanes: header.kdfParallelism,
          version: header.kdfVersion,
        ),
      );
    return generator.process(input);
  }

  Uint8List extractInnerKdbx4(Uint8List bytes) {
    final (header, kemCt, nonce, ciphertext, aad) = Envelope.parse(bytes);
    final (pk, sk) = deriveKemKeyPair(argonOf(header));
    // The derived public key must match (otherwise wrong password).
    expect(pk, header.kemPublicKey);
    final ss = HybridKem.decapsulate(sk, kemCt);
    return AesGcm.decrypt(ss, nonce, ciphertext, aad: aad);
  }

  setUpAll(() async {
    final vault = await VaultFile.create(
      password,
      name: 'Interop Vault',
      config: config,
    );
    // Deliberately written through the raw kdbx package API (documented
    // escape hatch: Group.kdbxGroup) — this test checks the path third-party
    // software walks, not our typed model.
    final root = vault.rootGroup.kdbxGroup;
    final entry = KdbxEntry.create(vault.file, root);
    root.addEntry(entry);
    entry.setString(KdbxKeyCommon.USER_NAME, PlainValue('interop'));
    entry.setString(KdbxKeyCommon.PASSWORD, ProtectedValue.fromString('pw!'));
    vaultBytes = await vault.save();
  });

  test('the inner KDBX4 is a standard KDBX4 (signature + version)', () {
    final inner = extractInnerKdbx4(vaultBytes);
    // KDBX4 header: sig1 = 0x9AA2D903, sig2 = 0xB54BFB67 (LE), then minor
    // (u16) and major (u16) — the KeePass 2.x `KdbxFile` layout.
    // The fork writes KDBX 4.0 (not 4.1): no 4.1 data is produced.
    expect(inner.sublist(0, 4), [0x03, 0xD9, 0xA2, 0x9A]);
    expect(inner.sublist(4, 8), [0x67, 0xFB, 0x4B, 0xB5]);
    expect(inner[8], 0); // minor = 0 → KDBX 4.0
    expect(inner[9], 0);
    expect(inner[10], 4); // major
    expect(inner[11], 0);
  });

  test('the inner KDBX4 opens with the password (standard KDF)', () async {
    final inner = extractInnerKdbx4(vaultBytes);
    // Standard path: KdbxFormat.read + PasswordCredentials (Argon2d run by the
    // fork from the header parameters).
    final file = await KdbxFormat().read(
      inner,
      Credentials(ProtectedValue.fromString(password)),
    );
    final pwd = file.body.rootGroup.entries.first
        .getString(KdbxKeyCommon.PASSWORD)!
        .getText();
    expect(pwd, 'pw!');
  });

  test('the envelope KDF parameters are spec-compliant (M in KiB)', () {
    // The inner KDBX4 KDF parameters are the envelope ones (shared salt and
    // values): M in KiB per the KDBX4 spec.
    final (envHeader, kemCt, _, _, _) = Envelope.parse(vaultBytes);
    expect(envHeader.kdfMemoryKiB, 16 * 1024); // 16 MiB, in KiB
    expect(envHeader.kdfIterations, 2);
    expect(envHeader.kdfParallelism, 1);
    expect(envHeader.kdfVersion, 0x13);
    expect(envHeader.outerSalt.length, 32);
    expect(envHeader.kemPublicKey.length, 1216);
    expect(kemCt.length, HybridKem.ciphertextLen);
  });

  test('card/identity fields are KDBX4 fields with exact keys', () async {
    // The bank card / identity / favorite blocks are not standardised by the
    // KDBX4 format: they are plain `String` fields. This test pins their exact
    // keys as a third-party reader (KeePassXC, KeeWeb, pykeepass) will see them
    // when re-reading the inner KDBX4 through the standard path, without going
    // through the typed API. See the provenance note in lib/vault/entry.dart:
    // these names are a MagicPassword convention, not a verified template — a
    // rename would break this test, deliberately.
    final vault = await VaultFile.create(password, config: config);
    final entry = vault.rootGroup.createEntry();
    entry.title = 'Ma banque';
    entry.cardName = 'Agnes Dupont';
    entry.cardNumber = '4111111111111111';
    entry.cardExpirationDate = '2030-12';
    entry.cardCVV = '123';
    entry.cardBank = 'BNP';
    entry.cardType = 'Visa';
    entry.cardCompany = 'ACME';
    entry.fullName = 'Agnes Dupont';
    entry.firstName = 'Agnes';
    entry.lastName = 'Dupont';
    entry.jobTitle = 'Ingenieure';
    entry.job = 'Dev';
    entry.organization = 'SUSE';
    entry.email = 'a@b.c';
    entry.cellPhone = '+33600000000';
    entry.street = '1 rue de la Paix';
    entry.city = 'Paris';
    entry.state = 'IDF';
    entry.zipCode = '75001';
    entry.country = 'France';
    entry.passportNumber = 'P1234567';
    entry.nationalIdNumber = '123456789';
    entry.tags = 'banque,perso';
    entry.isFavorite = true;
    entry.setCustomField('Company', 'Acme');

    final inner = extractInnerKdbx4(await vault.save());
    final file = await KdbxFormat().read(
      inner,
      Credentials(ProtectedValue.fromString(password)),
    );
    final raw = file.body.rootGroup.entries.single;

    // "Third-party" view: the raw String fields, key → value.
    final fields = <String, String?>{
      for (final e in raw.stringEntries) e.key.key: e.value?.getText(),
    };

    expect(fields['Title'], 'Ma banque');
    expect(fields['CardName'], 'Agnes Dupont');
    expect(fields['CardNumber'], '4111111111111111');
    // Documented asymmetry: getter `cardExpirationDate` → key `ExpirationDate`.
    expect(fields['ExpirationDate'], '2030-12');
    expect(fields['CardCVV'], '123');
    expect(fields['CardBank'], 'BNP');
    expect(fields['CardType'], 'Visa');
    expect(fields['CardCompany'], 'ACME');
    expect(fields['FullName'], 'Agnes Dupont');
    expect(fields['FirstName'], 'Agnes');
    expect(fields['LastName'], 'Dupont');
    expect(fields['JobTitle'], 'Ingenieure');
    expect(fields['Job'], 'Dev');
    expect(fields['Organization'], 'SUSE');
    expect(fields['Email'], 'a@b.c');
    expect(fields['CellPhone'], '+33600000000');
    expect(fields['Street'], '1 rue de la Paix');
    expect(fields['City'], 'Paris');
    expect(fields['State'], 'IDF');
    expect(fields['ZipCode'], '75001');
    expect(fields['Country'], 'France');
    expect(fields['PassportNumber'], 'P1234567');
    expect(fields['NationalIdNumber'], '123456789');
    expect(fields['Tags'], 'banque,perso');
    expect(fields['Favorite'], 'true');
    expect(fields['Company'], 'Acme');

    // Nothing else: no stray key, and the key set is exactly the documented
    // one (an unplanned addition/removal makes the test fail).
    expect(fields.keys.toSet(), {
      'Title',
      'CardName',
      'CardNumber',
      'ExpirationDate',
      'CardCVV',
      'CardBank',
      'CardType',
      'CardCompany',
      'FullName',
      'FirstName',
      'LastName',
      'JobTitle',
      'Job',
      'Organization',
      'Email',
      'CellPhone',
      'Street',
      'City',
      'State',
      'ZipCode',
      'Country',
      'PassportNumber',
      'NationalIdNumber',
      'Tags',
      'Favorite',
      'Company',
    });
  });

  test('gnupg fields are KDBX4 fields with exact keys', () async {
    // Same provenance rule as the card/identity fields above: the GnuPG keys
    // are a MagicPassword convention, pinned here so a rename breaks the
    // test deliberately. The passphrase and the private key are stored as
    // protected values (encrypted at rest inside the vault), the fingerprint
    // and the public key as plain strings — third-party readers see the same
    // key names either way.
    final vault = await VaultFile.create(password, config: config);
    final entry = vault.rootGroup.createEntry();
    entry.title = 'Clé GnuPG';
    entry.gnupgFingerprint = 'E6BC8B77CBAF87';
    entry.gnupgPublicKey = '-----BEGIN PGP PUBLIC KEY BLOCK-----\n\nabc\n';
    entry.gnupgPassphrase = 'phrase secrète';
    entry.gnupgPrivateKey = '-----BEGIN PGP PRIVATE KEY BLOCK-----\n\ndef\n';

    final inner = extractInnerKdbx4(await vault.save());
    final file = await KdbxFormat().read(
      inner,
      Credentials(ProtectedValue.fromString(password)),
    );
    final raw = file.body.rootGroup.entries.single;
    final fields = <String, String?>{
      for (final e in raw.stringEntries) e.key.key: e.value?.getText(),
    };

    expect(fields['Title'], 'Clé GnuPG');
    expect(fields['GnuPGFingerprint'], 'E6BC8B77CBAF87');
    expect(fields['GnuPGPublicKey'], contains('PUBLIC KEY BLOCK'));
    expect(fields['GnuGPPassphrase'], 'phrase secrète');
    expect(fields['GnuPGPrivateKey'], contains('PRIVATE KEY BLOCK'));
    expect(
      fields.keys.toSet(),
      {'Title', 'GnuPGFingerprint', 'GnuPGPublicKey', 'GnuGPPassphrase', 'GnuPGPrivateKey'},
    );
  });
}
