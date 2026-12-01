import 'dart:convert' show utf8;
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:kdbx/kdbx.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:pqcrypto/pqcrypto.dart' hide sha256;
import 'package:pointycastle/key_derivators/api.dart';
import 'package:pointycastle/key_derivators/argon2.dart';
import 'package:test/test.dart';

/// Test d'interopérabilité : le KDBX4 interne d'un coffre MagicPassword doit
/// être un fichier KDBX4 standard, ouvrable avec le mot de passe maître par
/// n'importe quel lecteur KDBX4 (KeePassXC, KeeWeb, …).
///
/// On extrait le KDBX4 interne en rejouant la dérivation avec les primitives
/// publiques (HKDF, ML-KEM-768, X25519, AES-GCM), puis on l'ouvre avec
/// `KdbxFormat.read` + `PasswordCredentials` — le chemin KDF standard du
/// fork, identique à ce qu'un logiciel tiers exécuterait.
void main() {
  const password = 'interop master password';
  const config = VaultConfig(kdfMemoryKiB: 16 * 1024);
  late Uint8List vaultBytes;

  // Reproduction de la dérivation documentée (VaultFile._deriveKemKeyPair).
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

  /// Argon2d(clé composite KDBX4, sel, m, t, p, v) — recalculé ici avec
  /// pointycastle, indépendamment de l'implémentation interne de VaultFile.
  ///
  /// L'entrée du KDF est la clé composite KDBX4 : `SHA-256(SHA-256(pw))`
  /// (KeyData = SHA-256 du mot de passe, composite = SHA-256(KeyData)).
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
    // La clé publique dérivée doit correspondre (sinon mauvais mot de passe).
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
    // Écriture volontairement via l'API brute du package kdbx (échappatoire
    // documentée : Group.kdbxGroup) — ce test vérifie le chemin qu'un logiciel
    // tiers parcourt, pas notre modèle typé.
    final root = vault.rootGroup.kdbxGroup;
    final entry = KdbxEntry.create(vault.file, root);
    root.addEntry(entry);
    entry.setString(KdbxKeyCommon.USER_NAME, PlainValue('interop'));
    entry.setString(KdbxKeyCommon.PASSWORD, ProtectedValue.fromString('pw!'));
    vaultBytes = await vault.save();
  });

  test('le KDBX4 interne est un KDBX4 standard (signature + version)', () {
    final inner = extractInnerKdbx4(vaultBytes);
    // En-tête KDBX4 : sig1 = 0x9AA2D903, sig2 = 0xB54BFB67 (LE), puis
    // minor (u16) et major (u16) — disposition KeePass 2.x `KdbxFile`.
    // Le fork écrit du KDBX 4.0 (pas 4.1) : aucune donnée 4.1 n'est produite.
    expect(inner.sublist(0, 4), [0x03, 0xD9, 0xA2, 0x9A]);
    expect(inner.sublist(4, 8), [0x67, 0xFB, 0x4B, 0xB5]);
    expect(inner[8], 0); // minor = 0 → KDBX 4.0
    expect(inner[9], 0);
    expect(inner[10], 4); // major
    expect(inner[11], 0);
  });

  test('le KDBX4 interne s ouvre avec le mot de passe (KDF standard)', () async {
    final inner = extractInnerKdbx4(vaultBytes);
    // Chemin standard : KdbxFormat.read + PasswordCredentials (Argon2d
    // exécuté par le fork à partir des paramètres du header).
    final file = await KdbxFormat().read(
      inner,
      Credentials(ProtectedValue.fromString(password)),
    );
    final pwd = file.body.rootGroup.entries.first
        .getString(KdbxKeyCommon.PASSWORD)!
        .getText();
    expect(pwd, 'pw!');
  });

  test('les paramètres KDF de l enveloppe sont spec-compliant (M en KiB)', () {
    // Les paramètres du KDF du KDBX4 interne sont ceux de l'enveloppe
    // (sel et valeurs partagés) : M en KiB selon la spec KDBX4.
    final (envHeader, kemCt, _, _, _) = Envelope.parse(vaultBytes);
    expect(envHeader.kdfMemoryKiB, 16 * 1024); // 16 MiB, en KiB
    expect(envHeader.kdfIterations, 2);
    expect(envHeader.kdfParallelism, 1);
    expect(envHeader.kdfVersion, 0x13);
    expect(envHeader.outerSalt.length, 32);
    expect(envHeader.kemPublicKey.length, 1216);
    expect(kemCt.length, HybridKem.ciphertextLen);
  });

  test('les champs carte/identité sont des champs KDBX4 aux clés exactes',
      () async {
    // Les blocs carte bancaire / identité / favori ne sont pas normalisés par
    // le format KDBX4 : ce sont de simples champs `String`. Ce test épingle
    // leurs clés exactes telles que les verra un lecteur tiers (KeePassXC,
    // KeeWeb, pykeepass) en relisant le KDBX4 interne par le chemin standard,
    // sans passer par l'API typée. Voir la note de provenance dans
    // lib/vault/entry.dart : ces noms sont une convention MagicPassword, pas un
    // template vérifié — un renommage casserait ce test, volontairement.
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

    // Vue « tiers » : les champs String bruts, clé → valeur.
    final fields = <String, String?>{
      for (final e in raw.stringEntries) e.key.key: e.value?.getText(),
    };

    expect(fields['Title'], 'Ma banque');
    expect(fields['CardName'], 'Agnes Dupont');
    expect(fields['CardNumber'], '4111111111111111');
    // Asymétrie documentée : getter `cardExpirationDate` → clé `ExpirationDate`.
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

    // Rien d'autre : aucune clé parasite, et le jeu de clés est exactement
    // celui documenté (un ajout/retrait non assumé fait échouer le test).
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
}
