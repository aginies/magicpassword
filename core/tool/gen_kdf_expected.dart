// Calcule la clé KDF (Argon2d) pour le mot de passe de test, pour
// vérifier l'interop avec l'extension JS.
//
// Usage : dart run tool/gen_kdf_expected.dart
//
// Imprime la clé KDF en base64 sur stdout (et la clé composite sur stderr).

import 'dart:convert';
import 'dart:io';

import 'package:pointycastle/digests/sha256.dart';
import 'package:pointycastle/key_derivators/api.dart';
import 'package:pointycastle/key_derivators/argon2.dart';

Future<void> main() async {
  const password = 'test-master-password';
  // Sel externe (32 o) — lu depuis le fixture.
  final fixture = File('../extension/test/fixture.mpvault').readAsBytesSync();
  final outerSalt = fixture.sublist(14, 46); // offset 14, 32 o
  final kdfMemoryKiB =
      (fixture[6] << 24) | (fixture[7] << 16) | (fixture[8] << 8) | fixture[9];
  final kdfIterations = (fixture[10] << 8) | fixture[11];
  final kdfParallelism = fixture[12];

  stderr.writeln('mémoire : $kdfMemoryKiB KiB');
  stderr.writeln('itérations : $kdfIterations');
  stderr.writeln('parallélisme : $kdfParallelism');

  // Clé composite = SHA-256(SHA-256(utf8(mot de passe))).
  final keyData = SHA256Digest().process(utf8.encode(password));
  final composite = SHA256Digest().process(keyData);
  stderr.writeln('clé composite : ${base64Encode(composite)}');

  // Argon2d.
  final generator = Argon2BytesGenerator()
    ..init(
      Argon2Parameters(
        Argon2Parameters.ARGON2_d,
        outerSalt,
        desiredKeyLength: 32,
        iterations: kdfIterations,
        memory: kdfMemoryKiB,
        lanes: kdfParallelism,
        version: 0x13,
      ),
    );
  final kdf = generator.process(composite);
  stderr.writeln('clé KDF : ${base64Encode(kdf)}');
  print(base64Encode(kdf));
}
