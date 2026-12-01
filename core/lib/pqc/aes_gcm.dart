import 'dart:typed_data';

import 'package:pointycastle/api.dart';
import 'package:pointycastle/block/aes.dart';
import 'package:pointycastle/block/modes/gcm.dart';

/// AES-256-GCM (pointycastle) — wrapper minimal avec support AAD.
///
/// Le tag (16 octets) est concaténé à la fin du ciphertext.
/// La déchiffrement lève [InvalidCipherTextException] si le tag ne passe pas.
class AesGcm {
  AesGcm._();

  static const int tagLength = 16;
  static const int nonceLength = 12;

  /// Chiffre [plaintext] avec [key] (32 o) et [nonce] (12 o), et [aad] optionnel.
  /// Renvoie `ciphertext || tag` (plaintext.length + 16).
  static Uint8List encrypt(
    Uint8List key,
    Uint8List nonce,
    Uint8List plaintext, {
    Uint8List? aad,
  }) {
    _checkKey(key);
    _checkNonce(nonce);
    return _initCipher(true, key, nonce, aad).process(plaintext);
  }

  /// Déchiffre `ciphertext || tag` avec [key], [nonce] et [aad] optionnel.
  /// Lève [InvalidCipherTextException] si le tag ne correspond pas.
  static Uint8List decrypt(
    Uint8List key,
    Uint8List nonce,
    Uint8List data, {
    Uint8List? aad,
  }) {
    _checkKey(key);
    _checkNonce(nonce);
    if (data.length < tagLength) {
      throw InvalidCipherTextException('ciphertext too short');
    }
    return _initCipher(false, key, nonce, aad).process(data);
  }

  /// Construit et initialise le chiffreur GCM (chiffrer si [forEncryption],
  /// déchiffrer sinon), avec AAD si fourni. Partagé par [encrypt]/[decrypt] :
  /// une seule source pour la construction des paramètres.
  static GCMBlockCipher _initCipher(
    bool forEncryption,
    Uint8List key,
    Uint8List nonce,
    Uint8List? aad,
  ) {
    final cipher = GCMBlockCipher(AESEngine());
    final CipherParameters params = aad != null && aad.isNotEmpty
        ? AEADParameters(KeyParameter(key), tagLength * 8, nonce, aad)
        : ParametersWithIV<KeyParameter>(KeyParameter(key), nonce);
    cipher.init(forEncryption, params);
    return cipher;
  }

  static void _checkKey(Uint8List key) {
    if (key.length != 32) {
      throw ArgumentError.value(key.length, 'key', 'must be 32 bytes');
    }
  }

  static void _checkNonce(Uint8List nonce) {
    if (nonce.length != nonceLength) {
      throw ArgumentError.value(
        nonce.length,
        'nonce',
        'must be $nonceLength bytes',
      );
    }
  }
}
