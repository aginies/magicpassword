import 'dart:typed_data';

/// Exceptions du cœur MagicPassword.

/// Mot de passe maître incorrect (vérification KEM ou tag AES-GCM).
class WrongPasswordException implements Exception {
  const WrongPasswordException([this.message = 'wrong master password']);

  final String message;

  @override
  String toString() => 'WrongPasswordException($message)';
}

/// Fichier de coffre illisible ou corrompu.
class CorruptVaultException implements Exception {
  CorruptVaultException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => 'CorruptVaultException($message)';
}

/// Le format d'enveloppe est inconnu (magic/version).
class UnsupportedVaultException implements Exception {
  UnsupportedVaultException(this.message);

  final String message;

  @override
  String toString() => 'UnsupportedVaultException($message)';
}

/// Paramètres de durcissement du KDF (Argon2d, comme KDBX4) du coffre.
///
/// Valeurs par défaut : 128 MiB, 2 itérations, parallélisme 1 —
/// équilibré pour desktop et mobile.
class VaultConfig {
  const VaultConfig({
    this.kdfMemoryKiB = 128 * 1024, // 128 MiB
    this.kdfIterations = 2,
    this.kdfParallelism = 1,
    this.kdfVersion = 0x13, // Argon2 version 1.3
  });

  /// Mémoire du KDF en kibioctets (puissance de 2).
  final int kdfMemoryKiB;

  /// Itérations du KDF.
  final int kdfIterations;

  /// Parallélisme du KDF.
  final int kdfParallelism;

  /// Version d'Argon2 (0x13 = 1.3).
  final int kdfVersion;
}

/// En-tête de l'enveloppe PQC (partie déchiffrable sans mot de passe).
class EnvelopeHeader {
  const EnvelopeHeader({
    required this.version,
    required this.kdfMemoryKiB,
    required this.kdfIterations,
    required this.kdfParallelism,
    required this.kdfVersion,
    required this.outerSalt,
    required this.kemPublicKey,
  });

  final int version;
  final int kdfMemoryKiB;
  final int kdfIterations;
  final int kdfParallelism;
  final int kdfVersion;

  /// Sel du KDF externe (32 o) — même sel que le header KDBX4 interne.
  final Uint8List outerSalt;

  /// Clé publique hybride ML-KEM-768 + X25519 (1216 o : ek || xpk).
  final Uint8List kemPublicKey;
}

/// Format binaire de l'enveloppe MagicPassword (v1).
///
/// ```
/// offset  taille  champ
/// 0       4       magic "MPQ1"
/// 4       1       version (1)
/// 5       1       réservé (0)
/// 6       4       kdfMemoryKiB (u32 BE)
/// 10      2       kdfIterations (u16 BE)
/// 12      1       kdfParallelism (u8)
/// 13      1       kdfVersion (u8)
/// 14      32      outerSalt
/// 46      2       kemPkLen (u16 BE)
/// 48      kemPkLen  kemPublicKey (ek || xpk)
/// 48+kemPkLen  2  kemCtLen (u16 BE)
/// ...     kemCtLen  kemCiphertext (epk || ct_kem — capsule KEM hybride)
/// ...      2       nonceLen (u16 BE)
/// ...     nonceLen nonce
/// ...      reste   ciphertext (AES-256-GCM du KDBX4 interne, tag en fin)
/// ```
class Envelope {
  Envelope._();

  static const List<int> magic = [0x4D, 0x50, 0x51, 0x31]; // "MPQ1"
  static const int currentVersion = 1;
  static const int saltLength = 32;

  // Bornes des paramètres KDF **acceptés à l'ouverture**.
  //
  // Le KDF est dérivé *avant* toute authentification (il produit la clé qui
  // vérifie le mot de passe) : un fichier hostile peut donc choisir la facture.
  // Avec les plafonds d'origine (1 GiB, 100 itérations, 64 fils) un coffre
  // forgé coûtait des minutes de CPU et 1 GiB de RAM — un déni de service
  // gratuit — alors que l'app crée ses coffres à 128 MiB / 2 / 1. On plafonne
  // donc à ~2× les valeurs les plus dures qu'un utilisateur peut vouloir
  // (512 MiB, 10 itérations, 4 fils) : au-delà, c'est un fichier corrompu ou
  // malveillant, pas un coffre.
  static const int minKdfMemoryKiB = 8 * 1024; // 8 MiB minimum
  static const int maxKdfMemoryKiB = 512 * 1024; // 512 MiB maximum
  static const int minKdfIterations = 1;
  static const int maxKdfIterations = 10;
  static const int minKdfParallelism = 1;
  static const int maxKdfParallelism = 4;

  static const int expectedKemPkLen = 1216; // HybridKem.publicKeyLen
  static const int expectedKemCtLen = 1120; // HybridKem.ciphertextLen
  static const int expectedNonceLen = 12; // AES-GCM 96-bit nonce
  static const int minCiphertextLen = 16; // AES-GCM tag length

  /// Décompose [bytes] en `(header, kemCt, nonce, ciphertext, aad)`.
  ///
  /// - `kemCt` : capsule KEM hybride (1120 o) — à décapsuler avec la clé
  ///   privée dérivée pour obtenir la clé de session ;
  /// - `ciphertext` : KDBX4 interne chiffré AES-256-GCM (tag en fin) ;
  /// - `aad` : préfixe complet de l'enveloppe authentifié par AES-GCM.
  static (EnvelopeHeader, Uint8List, Uint8List, Uint8List, Uint8List) parse(
    Uint8List bytes,
  ) {
    if (bytes.length < 14 + saltLength + 2) {
      throw CorruptVaultException('envelope too short');
    }
    for (var i = 0; i < magic.length; i++) {
      if (bytes[i] != magic[i]) {
        throw UnsupportedVaultException(
          'bad magic (expected "MPQ1") — is this a MagicPassword vault?',
        );
      }
    }
    final version = bytes[4];
    if (version != currentVersion) {
      throw UnsupportedVaultException('envelope version $version');
    }
    final view = ByteData.sublistView(bytes);
    final kdfMemoryKiB = view.getUint32(6, Endian.big);
    if (kdfMemoryKiB < minKdfMemoryKiB || kdfMemoryKiB > maxKdfMemoryKiB) {
      throw CorruptVaultException(
        'invalid kdfMemoryKiB: $kdfMemoryKiB (allowed: $minKdfMemoryKiB..$maxKdfMemoryKiB)',
      );
    }
    final kdfIterations = view.getUint16(10, Endian.big);
    if (kdfIterations < minKdfIterations || kdfIterations > maxKdfIterations) {
      throw CorruptVaultException(
        'invalid kdfIterations: $kdfIterations (allowed: $minKdfIterations..$maxKdfIterations)',
      );
    }
    final kdfParallelism = bytes[12];
    if (kdfParallelism < minKdfParallelism ||
        kdfParallelism > maxKdfParallelism) {
      throw CorruptVaultException(
        'invalid kdfParallelism: $kdfParallelism (allowed: $minKdfParallelism..$maxKdfParallelism)',
      );
    }
    final kdfVersion = bytes[13];
    if (kdfVersion != 0x10 && kdfVersion != 0x13) {
      throw CorruptVaultException(
        'invalid kdfVersion: 0x${kdfVersion.toRadixString(16)}',
      );
    }

    var off = 14 + saltLength;
    final kemPkLen = view.getUint16(off, Endian.big);
    off += 2;
    if (kemPkLen != expectedKemPkLen) {
      throw CorruptVaultException(
        'invalid kemPkLen: expected $expectedKemPkLen, got $kemPkLen',
      );
    }
    if (bytes.length < off + kemPkLen + 2) {
      throw CorruptVaultException('envelope kem public key truncated');
    }
    final kemPk = Uint8List.sublistView(bytes, off, off + kemPkLen);
    off += kemPkLen;

    final kemCtLen = view.getUint16(off, Endian.big);
    off += 2;
    if (kemCtLen != expectedKemCtLen) {
      throw CorruptVaultException(
        'invalid kemCtLen: expected $expectedKemCtLen, got $kemCtLen',
      );
    }
    if (bytes.length < off + kemCtLen + 2) {
      throw CorruptVaultException('envelope kem ciphertext truncated');
    }
    final kemCt = Uint8List.sublistView(bytes, off, off + kemCtLen);
    off += kemCtLen;

    final nonceLen = view.getUint16(off, Endian.big);
    off += 2;
    if (nonceLen != expectedNonceLen) {
      throw CorruptVaultException(
        'invalid nonceLen: expected $expectedNonceLen, got $nonceLen',
      );
    }
    if (bytes.length < off + nonceLen + minCiphertextLen) {
      throw CorruptVaultException('envelope nonce or ciphertext truncated');
    }
    final nonce = Uint8List.sublistView(bytes, off, off + nonceLen);
    off += nonceLen;

    final aad = Uint8List.sublistView(bytes, 0, off);
    final ciphertext = Uint8List.sublistView(bytes, off);
    if (ciphertext.length < minCiphertextLen) {
      throw CorruptVaultException('envelope ciphertext too short');
    }

    final header = EnvelopeHeader(
      version: version,
      kdfMemoryKiB: kdfMemoryKiB,
      kdfIterations: kdfIterations,
      kdfParallelism: kdfParallelism,
      kdfVersion: kdfVersion,
      outerSalt: Uint8List.sublistView(bytes, 14, 14 + saltLength),
      kemPublicKey: kemPk,
    );
    return (header, kemCt, nonce, ciphertext, aad);
  }

  /// Encode les métadonnées de l'en-tête (préfixe authentifié AAD).
  static Uint8List encodeHeader(
    EnvelopeHeader header,
    Uint8List kemCt,
    Uint8List nonce,
  ) {
    final out = BytesBuilder(copy: false);
    out.add(magic);
    out.addByte(header.version);
    out.addByte(0); // réservé
    final view = ByteData(4)..setUint32(0, header.kdfMemoryKiB, Endian.big);
    out.add(view.buffer.asUint8List());
    final it = ByteData(2)..setUint16(0, header.kdfIterations, Endian.big);
    out.add(it.buffer.asUint8List());
    out.addByte(header.kdfParallelism);
    out.addByte(header.kdfVersion);
    out.add(header.outerSalt);
    final pkLen =
        ByteData(2)..setUint16(0, header.kemPublicKey.length, Endian.big);
    out.add(pkLen.buffer.asUint8List());
    out.add(header.kemPublicKey);
    final ctLen = ByteData(2)..setUint16(0, kemCt.length, Endian.big);
    out.add(ctLen.buffer.asUint8List());
    out.add(kemCt);
    final nonceLen = ByteData(2)..setUint16(0, nonce.length, Endian.big);
    out.add(nonceLen.buffer.asUint8List());
    out.add(nonce);
    return out.toBytes();
  }

  /// Assemble l'enveloppe complète (header + kemCt + nonce + ciphertext).
  static Uint8List encode(
    EnvelopeHeader header,
    Uint8List kemCt,
    Uint8List nonce,
    Uint8List ciphertext,
  ) {
    final headerBytes = encodeHeader(header, kemCt, nonce);
    final out = BytesBuilder(copy: false);
    out.add(headerBytes);
    out.add(ciphertext);
    return out.toBytes();
  }
}
