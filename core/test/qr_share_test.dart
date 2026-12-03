import 'dart:typed_data';

import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:test/test.dart';

void main() {
  group('QrShare — protocole de partage par QR', () {
    test('round-trip : secret chiffré → déchiffré à l’identique', () {
      final (pk, sk) = QrShare.newIdentity();
      final keyPayload = QrShare.keyPayload(pk);
      final decodedPk = QrShare.decodeKey(keyPayload);
      expect(decodedPk, equals(pk));

      const secret = 'mot de passe maître — à partager 🚀';
      final sealed = QrShare.seal(pk, secret);
      expect(QrShare.open(sk, sealed), equals(secret));
    });

    test('secret vide et long', () {
      final (pk, sk) = QrShare.newIdentity();
      expect(QrShare.open(sk, QrShare.seal(pk, '')), equals(''));

      final long = 'x' * 500;
      expect(QrShare.open(sk, QrShare.seal(pk, long)), equals(long));
    });

    test('mauvaise clé : déchiffrement impossible (pas de secret partiel)', () {
      final (pkA, _) = QrShare.newIdentity();
      final (_, skB) = QrShare.newIdentity();
      final sealed = QrShare.seal(pkA, 'secret');
      expect(() => QrShare.open(skB, sealed), throwsFormatException);
    });

    test('payload altéré : rejet (tag AES-GCM)', () {
      final (pk, sk) = QrShare.newIdentity();
      final sealed = Uint8List.fromList(QrShare.seal(pk, 'secret'));
      sealed[sealed.length - 1] ^= 0xFF; // corrompt le tag
      expect(() => QrShare.open(sk, sealed), throwsFormatException);
    });

    test('en-tête/nonce altéré : rejet par vérification AAD', () {
      final (pk, sk) = QrShare.newIdentity();
      final sealed = Uint8List.fromList(QrShare.seal(pk, 'secret'));
      // Altère le nonce dans l'en-tête (authentifié via AAD)
      sealed[1128] ^= 0xFF;
      expect(() => QrShare.open(sk, sealed), throwsFormatException);
    });

    test('magic invalide : rejet', () {
      final (pk, sk) = QrShare.newIdentity();
      final sealed = Uint8List.fromList(QrShare.seal(pk, 'secret'));
      sealed[0] ^= 0xFF; // corrompt le magic
      expect(() => QrShare.open(sk, sealed), throwsFormatException);
    });

    test('clé et secret : magics distincts, pas de confusion', () {
      final (pk, sk) = QrShare.newIdentity();
      final keyPayload = QrShare.keyPayload(pk);
      final sealed = QrShare.seal(pk, 'secret');
      // Le payload de clé n’est pas un payload de secret, et inversement.
      expect(() => QrShare.open(sk, keyPayload), throwsFormatException);
      expect(() => QrShare.decodeKey(sealed), throwsFormatException);
    });

    test('payload tronqué : rejet', () {
      final (pk, sk) = QrShare.newIdentity();
      final sealed = QrShare.seal(pk, 'secret');
      expect(
        () => QrShare.open(sk, Uint8List.fromList(sealed.sublist(0, 100))),
        throwsFormatException,
      );
    });

    test('tailles des payloads (QR lisibles)', () {
      final (pk, _) = QrShare.newIdentity();
      expect(QrShare.keyPayload(pk).length, 5 + 1216); // 1221
      // secret de 20 octets → 5 + 1120 + 12 + 2 + (20+16) = 1175
      expect(QrShare.seal(pk, '01234567890123456789').length, 1175);
    });
  });
}
