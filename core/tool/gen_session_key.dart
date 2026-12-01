// Calcule la clé de session (KEM) pour le mot de passe de test, pour
// vérifier l'interop avec l'extension JS.
//
// Usage : dart run tool/gen_session_key.dart
//
// Imprime la clé de session en base64 sur stdout.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:pointycastle/digests/sha256.dart';
import 'package:pointycastle/key_derivators/api.dart';
import 'package:pointycastle/key_derivators/argon2.dart';
import 'package:pqcrypto/pqcrypto.dart';
import 'package:magicpassword_core/magicpassword_core.dart';

Future<void> main() async {
  const password = 'test-master-password';
  final fixture = File('../extension/test/fixture.mpvault').readAsBytesSync();

  // Parse l'enveloppe.
  final env = Envelope.parse(fixture);
  final header = env.$1;
  final kemCt = env.$2;

  // KDF.
  final keyData = SHA256Digest().process(utf8.encode(password));
  final composite = SHA256Digest().process(keyData);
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
  final argon = generator.process(composite);
  stderr.writeln('argon: ${base64Encode(argon)}');

  // KEM key pair (même code que _deriveKemKeyPair).
  final zeros = Uint8List(32);
  final seed64 = Hkdf.derive(
    ikm: argon,
    salt: zeros,
    info: Uint8List.fromList('mpq1-kem-seed'.codeUnits),
    length: 64,
  );
  final kem = KyberKem(KyberLevel.kem768);
  final (ek, dk) = kem.generateKeyPair(seed64);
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

  stderr.writeln('pk match: ${pk == header.kemPublicKey}');

  // Decapsulate.
  final ss = HybridKem.decapsulate(sk, kemCt);
  stderr.writeln('ss: ${base64Encode(ss)}');

  print(base64Encode(ss));
}
