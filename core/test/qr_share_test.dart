import 'dart:typed_data';

import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:test/test.dart';

void main() {
  group('QrShare — QR sharing protocol', () {
    test('round-trip: encrypted secret → decrypted identically', () {
      final (pk, sk) = QrShare.newIdentity();
      final keyPayload = QrShare.keyPayload(pk);
      final decodedPk = QrShare.decodeKey(keyPayload);
      expect(decodedPk, equals(pk));

      const secret = 'master password — to be shared 🚀';
      final sealed = QrShare.seal(pk, secret);
      expect(QrShare.open(sk, sealed), equals(secret));
    });

    test('empty and long secret', () {
      final (pk, sk) = QrShare.newIdentity();
      expect(QrShare.open(sk, QrShare.seal(pk, '')), equals(''));

      final long = 'x' * 500;
      expect(QrShare.open(sk, QrShare.seal(pk, long)), equals(long));
    });

    test('wrong key: decryption impossible (no partial secret)', () {
      final (pkA, _) = QrShare.newIdentity();
      final (_, skB) = QrShare.newIdentity();
      final sealed = QrShare.seal(pkA, 'secret');
      expect(() => QrShare.open(skB, sealed), throwsFormatException);
    });

    test('tampered payload: rejected (AES-GCM tag)', () {
      final (pk, sk) = QrShare.newIdentity();
      final sealed = Uint8List.fromList(QrShare.seal(pk, 'secret'));
      sealed[sealed.length - 1] ^= 0xFF; // corrupts the tag
      expect(() => QrShare.open(sk, sealed), throwsFormatException);
    });

    test('tampered header/nonce: rejected by the AAD check', () {
      final (pk, sk) = QrShare.newIdentity();
      final sealed = Uint8List.fromList(QrShare.seal(pk, 'secret'));
      // Corrupts the nonce in the header (authenticated through the AAD)
      sealed[1128] ^= 0xFF;
      expect(() => QrShare.open(sk, sealed), throwsFormatException);
    });

    test('invalid magic: rejected', () {
      final (pk, sk) = QrShare.newIdentity();
      final sealed = Uint8List.fromList(QrShare.seal(pk, 'secret'));
      sealed[0] ^= 0xFF; // corrupts the magic
      expect(() => QrShare.open(sk, sealed), throwsFormatException);
    });

    test('key and secret: distinct magics, no confusion', () {
      final (pk, sk) = QrShare.newIdentity();
      final keyPayload = QrShare.keyPayload(pk);
      final sealed = QrShare.seal(pk, 'secret');
      // A key payload is not a secret payload, and vice versa.
      expect(() => QrShare.open(sk, keyPayload), throwsFormatException);
      expect(() => QrShare.decodeKey(sealed), throwsFormatException);
    });

    test('truncated payload: rejected', () {
      final (pk, sk) = QrShare.newIdentity();
      final sealed = QrShare.seal(pk, 'secret');
      expect(
        () => QrShare.open(sk, Uint8List.fromList(sealed.sublist(0, 100))),
        throwsFormatException,
      );
    });

    test('payload sizes (readable QR codes)', () {
      final (pk, _) = QrShare.newIdentity();
      expect(QrShare.keyPayload(pk).length, 5 + 1216); // 1221
      // 20-byte secret → 5 + 1120 + 12 + 2 + (20+16) = 1175
      expect(QrShare.seal(pk, '01234567890123456789').length, 1175);
    });
  });
}
