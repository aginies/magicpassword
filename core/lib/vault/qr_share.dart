import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import '../pqc/aes_gcm.dart';
import '../pqc/hybrid_kem.dart';

/// Protocole de partage de secret par QR, sans serveur.
///
/// Deux temps, deux QR :
/// 1. Le **destinataire** génère une identité à usage unique (hybride
///    ML-KEM-768 + X25519) et affiche sa clé publique ([keyPayload]) en QR.
/// 2. L'**émetteur** scanne cette clé, chiffre le secret (encapsulation
///    hybride → clé de session → AES-256-GCM) et affiche [seal] en QR.
///    Le destinataire scanne ce QR et récupère le secret via [open].
///
/// Formats (big-endian, version 1) :
/// ```
/// clé    : magic 'MPKE'(4) || version(1) || pk(1216)
/// secret : magic 'MPQS'(4) || version(1) || ct(1120) || nonce(12)
///          || sealedLen(2) || sealed(n)
/// ```
///
/// Le payload « secret » fait ~1,2 Ko (dominé par le ciphertext ML-KEM-768) :
/// c'est le coût inhérent au PQC. Le QR est dense mais lisible.
class QrShare {
  QrShare._();

  static const List<int> _magicKey = [0x4D, 0x50, 0x4B, 0x45]; // 'MPKE'
  static const List<int> _magicSeal = [0x4D, 0x50, 0x51, 0x53]; // 'MPQS'
  static const int _version = 1;
  static const int _headerLen = 5; // magic(4) + version(1)

  static final _rng = Random.secure();

  /// Génère une identité de réception : `(pk à afficher, sk à garder)`.
  /// À usage unique — à jeter après l'échange.
  static (Uint8List pk, Uint8List sk) newIdentity() =>
      HybridKem.generateKeyPair();

  /// Encode la clé publique [pk] en payload de QR (étape 1, destinataire).
  static Uint8List keyPayload(Uint8List pk) {
    _checkLen(pk, HybridKem.publicKeyLen, 'pk');
    final out = BytesBuilder()
      ..add(_magicKey)
      ..addByte(_version)
      ..add(pk);
    return out.toBytes();
  }

  /// Décode un payload de clé publique (étape 1, émetteur).
  static Uint8List decodeKey(Uint8List payload) {
    _checkHeader(payload, _magicKey, 'clé');
    final pk = Uint8List.sublistView(payload, _headerLen, payload.length);
    _checkLen(pk, HybridKem.publicKeyLen, 'pk');
    return pk;
  }

  /// Chiffre [secret] pour la clé publique [recipientPk] (étape 2, émetteur).
  static Uint8List seal(Uint8List recipientPk, String secret) {
    final (ct, ss) = HybridKem.encapsulate(recipientPk);
    final nonce = _randomNonce();
    final plaintext = Uint8List.fromList(utf8.encode(secret));
    final expectedSealedLen = plaintext.length + AesGcm.tagLength;
    if (expectedSealedLen > 0xFFFF) {
      throw ArgumentError('secret trop long pour le payload QR');
    }
    final prefix = BytesBuilder()
      ..add(_magicSeal)
      ..addByte(_version)
      ..add(ct)
      ..add(nonce)
      ..addByte((expectedSealedLen >> 8) & 0xFF)
      ..addByte(expectedSealedLen & 0xFF);
    final aad = prefix.toBytes();
    final sealed = AesGcm.encrypt(
      ss,
      nonce,
      plaintext,
      aad: aad,
    );
    final out = BytesBuilder()
      ..add(aad)
      ..add(sealed);
    return out.toBytes();
  }

  /// Déchiffre un payload [payload] avec la clé secrète [sk] (étape 2,
  /// destinataire). Lève [FormatException] si le payload est invalide, la
  /// version non supportée, ou le déchiffrement échoue (mauvaise clé /
  /// altération) — jamais de secret partiel.
  static String open(Uint8List sk, Uint8List payload) {
    _checkHeader(payload, _magicSeal, 'secret');
    final off = _headerLen;
    final ctEnd = off + HybridKem.ciphertextLen;
    final nonceOff = ctEnd;
    final nonceEnd = nonceOff + AesGcm.nonceLength;
    final lenOff = nonceEnd;
    if (payload.length < lenOff + 2) {
      throw FormatException('payload secret tronqué');
    }
    final sealedLen = (payload[lenOff] << 8) | payload[lenOff + 1];
    final sealedOff = lenOff + 2;
    if (payload.length < sealedOff + sealedLen) {
      throw FormatException('payload secret tronqué');
    }

    final ct = Uint8List.sublistView(payload, off, ctEnd);
    final nonce = Uint8List.sublistView(payload, nonceOff, nonceEnd);
    final sealed = Uint8List.sublistView(
      payload,
      sealedOff,
      sealedOff + sealedLen,
    );
    final aad = Uint8List.sublistView(payload, 0, sealedOff);

    try {
      final ss = HybridKem.decapsulate(sk, ct);
      return utf8.decode(AesGcm.decrypt(ss, nonce, sealed, aad: aad));
    } on Exception {
      throw FormatException(
        'déchiffrement échoué (mauvaise clé ou payload altéré)',
      );
    }
  }

  static Uint8List _randomNonce() {
    final nonce = Uint8List(AesGcm.nonceLength);
    for (var i = 0; i < nonce.length; i++) {
      nonce[i] = _rng.nextInt(256);
    }
    return nonce;
  }

  static void _checkLen(Uint8List b, int len, String name) {
    if (b.length != len) {
      throw FormatException('$name : ${b.length} octets (attendu $len)');
    }
  }

  static void _checkHeader(Uint8List payload, List<int> magic, String what) {
    if (payload.length < _headerLen) {
      throw FormatException('payload $what trop court');
    }
    for (var i = 0; i < magic.length; i++) {
      if (payload[i] != magic[i]) {
        throw FormatException('magic $what invalide');
      }
    }
    if (payload[4] != _version) {
      throw FormatException('version non supportée : ${payload[4]}');
    }
  }
}
