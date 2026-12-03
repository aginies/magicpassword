import 'dart:typed_data';

import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:test/test.dart';

Uint8List hex(String s) {
  final out = Uint8List(s.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(s.substring(2 * i, 2 * i + 2), radix: 16);
  }
  return out;
}

String hexOf(Uint8List b) =>
    b.map((e) => e.toRadixString(16).padLeft(2, '0')).join();

void main() {
  group('X25519 (RFC 7748)', () {
    test('vecteur RFC 7748 §5.2 (1)', () {
      final k = hex(
        'a546e36bf0527c9d3b16154b82465edd62144c0ac1fc5a18506a2244ba449ac4',
      );
      final u = hex(
        'e6db6867583030db3594c1a424b15f7c726624ec26b3353b10a903a6d0ab1c4c',
      );
      final expected = hex(
        'c3da55379de9c6908e94ea4df28d084f32eccf03491c71f754b4075577a28552',
      );
      expect(hexOf(X25519.scalarMult(k, u)), hexOf(expected));
    });

    test('vecteur RFC 7748 §5.2 (2) — bit supérieur de u posé', () {
      final k = hex(
        '4b66e9d4d1b4673c5ad22691957d6af5c11b6421e0ea01d42ca4169e7918ba0d',
      );
      final u = hex(
        'e5210f12786811d3f4b7959d0538ae2c31dbe7106fc03c3efc4cd549c715a493',
      );
      final expected = hex(
        '95cbde9476e8907d7aade45cb4b873f88b595a68799fa152e6f8f7647aac7957',
      );
      expect(hexOf(X25519.scalarMult(k, u)), hexOf(expected));
    });

    test('ECDH : Alice × Bob (valeurs OpenSSL)', () {
      final aliceSecret = hex(
        'a546e36bf0527c9d3b16154b82465edd62144c0ac1fc5a18506a2244ba449ac4',
      );
      final alicePublic = hex(
        '1c9fd88f45606d932a80c71824ae151d15d73e77de38e8e000852e614fae7019',
      );
      final bobSecret = hex(
        '4b63285f0aa973465a155b0880fa92b31990d93a524950c8e50265ae0fc656b2',
      );
      final bobPublic = hex(
        '1acca99cd9f7d48b336445a9f8e001e8188aac2b256763ffb2f23f282971760a',
      );
      final shared = hex(
        'fd0426c9dc30430757dfd5f7b03600fa1e20eb0cf49f9344d53fce313bbfe062',
      );

      // Clé publique d'Alice.
      expect(hexOf(X25519.publicKeyFromSecret(aliceSecret)),
          hexOf(alicePublic));
      // Clé publique de Bob.
      expect(hexOf(X25519.publicKeyFromSecret(bobSecret)), hexOf(bobPublic));
      // Secret partagé (les deux sens).
      expect(hexOf(X25519.scalarMult(aliceSecret, bobPublic)), hexOf(shared));
      expect(hexOf(X25519.scalarMult(bobSecret, alicePublic)), hexOf(shared));
    });

    test('génération de paire : round-trip ECDH', () {
      final (s1, p1) = X25519.generateKeyPair();
      final (s2, p2) = X25519.generateKeyPair();
      final k1 = X25519.scalarMult(s1, p2);
      final k2 = X25519.scalarMult(s2, p1);
      expect(k1, k2);
      expect(k1.length, 32);
    });

    test('point à l infini (u = 0) → 0 sans crash', () {
      final scalar = Uint8List(32)..[0] = 42;
      final zeroPoint = Uint8List(32);
      final res = X25519.scalarMult(scalar, zeroPoint);
      expect(res.length, 32);
      expect(res.every((b) => b == 0), isTrue);
    });
  });

  group('HKDF (RFC 5869, SHA-256)', () {
    test('Test Case 1', () {
      final ikm = Uint8List(22)..fillRange(0, 22, 0x0b);
      final salt = hex('000102030405060708090a0b0c');
      final info = hex('f0f1f2f3f4f5f6f7f8f9');
      final prk = Hkdf.extract(ikm, salt);
      expect(
        hexOf(prk),
        '077709362c2e32df0ddc3f0dc47bba6390b6c73bb50f9c3122ec844ad7c2b3e5',
      );
      final okm = Hkdf.expand(prk, info, 42);
      expect(
        hexOf(okm),
        '3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf'
        '34007208d5b887185865',
      );
    });

    test('Test Case 2 (chaînage multi-bloc)', () {
      final ikm = hex(
        '000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d'
            '1e1f202122232425262728292a2b2c2d2e2f303132333435363738393a3b'
            '3c3d3e3f404142434445464748494a4b4c4d4e4f',
      );
      final salt = hex(
        '606162636465666768696a6b6c6d6e6f707172737475767778797a7b7c7d7e7f'
        '808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f'
        'a0a1a2a3a4a5a6a7a8a9aaabacadaeaf',
      );
      final info = hex(
        'b0b1b2b3b4b5b6b7b8b9babbbcbdbebfc0c1c2c3c4c5c6c7c8c9cacbcccdcecf'
        'd0d1d2d3d4d5d6d7d8d9dadbdcdddedfe0e1e2e3e4e5e6e7e8e9eaebecedeeef'
        'f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff',
      );
      final okm = Hkdf.derive(ikm: ikm, salt: salt, info: info, length: 82);
      expect(
        hexOf(okm),
        'b11e398dc80327a1c8e7f78c596a49344f012eda2d4efad8a050cc4c19afa97c'
        '59045a99cac7827271cb41c65e590e09da3275600c2f09b8367793a9aca3db71'
        'cc30c58179ec3e87c14c01d5c1f3434f1d87',
      );
    });

    test('Test Case 3 (salt et info vides)', () {
      final ikm = hex('0b' * 22);
      final okm = Hkdf.derive(ikm: ikm, info: Uint8List(0), length: 42);
      expect(
        hexOf(okm),
        '8da4e775a563c18f715f802a063c5a31b8a11f5c5ee1879ec3454e5f3c738d2d'
        '9d201395faa4b61a96c8',
      );
    });
  });

  group('HybridKem (ML-KEM-768 + X25519)', () {
    test('tailles des clés', () {
      expect(HybridKem.publicKeyLen, 1216);
      expect(HybridKem.secretKeyLen, 2432);
      expect(HybridKem.ciphertextLen, 1120);
      expect(HybridKem.sharedKeyLen, 32);
    });

    test('encapsulate/decapsulate : même secret des deux côtés', () {
      final (pk, sk) = HybridKem.generateKeyPair();
      final (ct, ssEnc) = HybridKem.encapsulate(pk);
      final ssDec = HybridKem.decapsulate(sk, ct);
      expect(ssEnc, ssDec);
      expect(ssEnc.length, 32);
    });

    test('ciphertext altéré → secret différent (rejet implicite FO)', () {
      final (pk, sk) = HybridKem.generateKeyPair();
      final (ct, ssEnc) = HybridKem.encapsulate(pk);
      final tampered = Uint8List.fromList(ct)..[0] ^= 0x01;
      final ssTampered = HybridKem.decapsulate(sk, tampered);
      expect(ssTampered, isNot(ssEnc));
    });

    test('encapsulation répétée : ciphertexts différents', () {
      final (pk, _) = HybridKem.generateKeyPair();
      final (ct1, ss1) = HybridKem.encapsulate(pk);
      final (ct2, ss2) = HybridKem.encapsulate(pk);
      expect(ct1, isNot(ct2));
      expect(ss1, isNot(ss2));
    });

    test('point de petit ordre X25519 rejeté (RFC 7748 §6)', () {
      final (pk, sk) = HybridKem.generateKeyPair();
      final (ct, _) = HybridKem.encapsulate(pk);
      // Remplace epk (premiers 32 octets) par un point nul (petit ordre)
      final zeroEpk = Uint8List.fromList(ct);
      zeroEpk.fillRange(0, 32, 0);
      expect(() => HybridKem.decapsulate(sk, zeroEpk), throwsFormatException);
    });
  });

  group('AesGcm', () {
    test('round-trip', () {
      final key = Uint8List.fromList(List.generate(32, (i) => i));
      final nonce = Uint8List.fromList(List.generate(12, (i) => i + 100));
      final plaintext = Uint8List.fromList('hello magicpassword'.codeUnits);
      final ct = AesGcm.encrypt(key, nonce, plaintext);
      expect(ct.length, plaintext.length + 16);
      expect(AesGcm.decrypt(key, nonce, ct), plaintext);
    });

    test('mauvais tag → InvalidCipherTextException', () {
      final key = Uint8List.fromList(List.generate(32, (i) => i));
      final nonce = Uint8List.fromList(List.generate(12, (i) => i + 100));
      final ct = AesGcm.encrypt(key, nonce, Uint8List.fromList([1, 2, 3]));
      ct[ct.length - 1] ^= 0xFF;
      expect(
        () => AesGcm.decrypt(key, nonce, ct),
        throwsA(isA<Object>()),
      );
    });

    test('mauvaise clé → échec', () {
      final key = Uint8List(32);
      final other = Uint8List(32)..[0] = 1;
      final nonce = Uint8List(12);
      final ct = AesGcm.encrypt(key, nonce, Uint8List.fromList([9, 9]));
      expect(() => AesGcm.decrypt(other, nonce, ct), throwsA(isA<Object>()));
    });

    test('round-trip avec AAD', () {
      final key = Uint8List.fromList(List.generate(32, (i) => i));
      final nonce = Uint8List.fromList(List.generate(12, (i) => i + 100));
      final aad = Uint8List.fromList('magic-aad-context'.codeUnits);
      final plaintext = Uint8List.fromList('hello magicpassword with aad'.codeUnits);
      final ct = AesGcm.encrypt(key, nonce, plaintext, aad: aad);
      expect(ct.length, plaintext.length + 16);
      expect(AesGcm.decrypt(key, nonce, ct, aad: aad), plaintext);
    });

    test('altération de l AAD → échec du déchiffrement', () {
      final key = Uint8List.fromList(List.generate(32, (i) => i));
      final nonce = Uint8List.fromList(List.generate(12, (i) => i + 100));
      final aad = Uint8List.fromList('magic-aad-context'.codeUnits);
      final badAad = Uint8List.fromList('magic-bad-context'.codeUnits);
      final plaintext = Uint8List.fromList('hello magicpassword with aad'.codeUnits);
      final ct = AesGcm.encrypt(key, nonce, plaintext, aad: aad);
      expect(
        () => AesGcm.decrypt(key, nonce, ct, aad: badAad),
        throwsA(isA<Object>()),
      );
    });

    test('longueur de nonce invalide → ArgumentError', () {
      final key = Uint8List(32);
      final badNonce = Uint8List(16); // 16 != 12
      expect(
        () => AesGcm.encrypt(key, badNonce, Uint8List(10)),
        throwsArgumentError,
      );
      expect(
        () => AesGcm.decrypt(key, badNonce, Uint8List(26)),
        throwsArgumentError,
      );
    });
  });
}
