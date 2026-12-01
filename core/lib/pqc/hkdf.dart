import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// HKDF — RFC 5869 (SHA-256), pure Dart.
class Hkdf {
  Hkdf._();

  static const int _hashLen = 32;

  /// HKDF-SHA256 : extract puis expand.
  ///
  /// [ikm] : matériel de clé d'entrée.
  /// [salt] : sel optionnel (défaut : 32 octets à zéro).
  /// [info] : contexte (chaîne ASCII ou octets).
  /// [length] : longueur de la clé dérivée (≤ 255 × 32).
  static Uint8List derive({
    required Uint8List ikm,
    Uint8List? salt,
    required Uint8List info,
    int length = 32,
  }) {
    if (length <= 0 || length > 255 * _hashLen) {
      throw ArgumentError.value(length, 'length', 'must be in 1..8160');
    }
    final prk = extract(ikm, salt ?? Uint8List(_hashLen));
    return expand(prk, info, length);
  }

  /// HKDF-Extract : PRK = HMAC-SHA256(salt, IKM).
  static Uint8List extract(Uint8List ikm, Uint8List salt) =>
      Uint8List.fromList(Hmac(sha256, salt).convert(ikm).bytes);

  /// HKDF-Expand : OKM = T(1) || T(2) || ... tronqué à [length].
  static Uint8List expand(Uint8List prk, Uint8List info, int length) {
    final okm = BytesBuilder(copy: false);
    var t = Uint8List(0);
    var counter = 1;
    while (okm.length < length) {
      final msg = BytesBuilder()
        ..add(t)
        ..add(info)
        ..add([counter]);
      t = Uint8List.fromList(
        Hmac(sha256, prk).convert(msg.toBytes()).bytes,
      );
      okm.add(t);
      counter++;
    }
    final all = okm.toBytes();
    return Uint8List.sublistView(all, 0, length);
  }
}
