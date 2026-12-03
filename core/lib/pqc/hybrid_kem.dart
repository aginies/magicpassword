import 'dart:typed_data';

import 'package:pqcrypto/pqcrypto.dart';

import 'hkdf.dart';
import 'x25519.dart';

/// KEM hybride ML-KEM-768 + X25519 (composant classique du plan MagicPassword).
///
/// - Paire de clés : `(ek, dk)` ML-KEM-768 + `(xpk, xsk)` X25519,
///   concaténées : `PK = ek || xpk` (1216 o), `SK = dk || xsk` (2432 o).
/// - Encapsulation : clé éphémère X25519 + ML-KEM.Encaps ;
///   `ct = epk || ct_kem` (1120 o),
///   `ss = HKDF-SHA256(ikm = k1 || k2, salt = epk, info = INFO)`.
/// - Décapsulation : ML-KEM.Decaps (transformée de Fujisaki-Okamoto,
///   rejet implicite) + X25519, même HKDF.
///
/// Les tailles correspondent à ML-KEM-768 (FIPS 203) :
/// ek = 1184, dk = 2400, ct = 1088.
class HybridKem {
  HybridKem._();

  static final KyberKem _kem = KyberKem(KyberLevel.kem768);

  /// Contexte HKDF (doit rester stable pour l'interopérabilité).
  static final Uint8List info =
      Uint8List.fromList('magicpassword-hybrid-kem-v1'.codeUnits);

  static const int ekLen = 1184;
  static const int dkLen = 2400;
  static const int kemCtLen = 1088;
  static const int x25519Len = 32;

  static const int publicKeyLen = ekLen + x25519Len; // 1216
  static const int secretKeyLen = dkLen + x25519Len; // 2432
  static const int ciphertextLen = x25519Len + kemCtLen; // 1120
  static const int sharedKeyLen = 32;

  /// Génère une paire de clés hybride (aléatoire).
  static (Uint8List pk, Uint8List sk) generateKeyPair() {
    final (ek, dk) = _kem.generateKeyPair();
    final (xsk, xpk) = X25519.generateKeyPair();
    final pk = Uint8List(publicKeyLen)
      ..setRange(0, ekLen, ek)
      ..setRange(ekLen, publicKeyLen, xpk);
    final sk = Uint8List(secretKeyLen)
      ..setRange(0, dkLen, dk)
      ..setRange(dkLen, secretKeyLen, xsk);
    return (pk, sk);
  }

  /// Encapsule sur [pk] : renvoie `(ciphertext, sharedSecret)`.
  static (Uint8List ct, Uint8List ss) encapsulate(Uint8List pk) {
    _checkLength(pk, publicKeyLen, 'pk');
    final ek = Uint8List.sublistView(pk, 0, ekLen);
    final xpk = Uint8List.sublistView(pk, ekLen, publicKeyLen);

    final (ctKem, k1) = _kem.encapsulate(ek);
    final (xsk, epk) = X25519.generateKeyPair();
    final k2 = X25519.scalarMult(xsk, xpk);
    if (X25519.isAllZero(k2)) {
      throw ArgumentError('invalid X25519 public key: all-zero shared secret (RFC 7748)');
    }
    final ss = _derive(k1, k2, epk);

    final ct = Uint8List(ciphertextLen)
      ..setRange(0, x25519Len, epk)
      ..setRange(x25519Len, ciphertextLen, ctKem);
    return (ct, ss);
  }

  /// Décapsule [ct] avec [sk] : renvoie le `sharedSecret`.
  ///
  /// Ciphertext altéré → secret différent (rejet implicite FO) ou
  /// [FormatException] si le point éphémère X25519 est de petit ordre
  /// (secret partagé nul, RFC 7748 §6).
  static Uint8List decapsulate(Uint8List sk, Uint8List ct) {
    _checkLength(sk, secretKeyLen, 'sk');
    _checkLength(ct, ciphertextLen, 'ct');
    final dk = Uint8List.sublistView(sk, 0, dkLen);
    final xsk = Uint8List.sublistView(sk, dkLen, secretKeyLen);
    final epk = Uint8List.sublistView(ct, 0, x25519Len);
    final ctKem = Uint8List.sublistView(ct, x25519Len, ciphertextLen);

    final k1 = _kem.decapsulate(dk, ctKem);
    final k2 = X25519.scalarMult(xsk, epk);
    if (X25519.isAllZero(k2)) {
      throw FormatException('invalid X25519 ephemeral point: all-zero shared secret (RFC 7748)');
    }
    return _derive(k1, k2, epk);
  }

  static Uint8List _derive(Uint8List k1, Uint8List k2, Uint8List epk) {
    final ikm = Uint8List(64)
      ..setRange(0, 32, k1)
      ..setRange(32, 64, k2);
    return Hkdf.derive(ikm: ikm, salt: epk, info: info, length: sharedKeyLen);
  }

  static void _checkLength(Uint8List b, int len, String name) {
    if (b.length != len) {
      throw ArgumentError.value(b.length, name, 'must be $len bytes');
    }
  }
}
