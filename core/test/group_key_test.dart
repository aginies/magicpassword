import 'dart:typed_data';

import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:test/test.dart';

/// Group key share code (`MPG1 …` base32) — the only thing that carries `K_g`
/// from one user to another. It must survive a QR scan and a manual retype.
void main() {
  test('encodes to a short base32 code and decodes back', () {
    final code = GroupKeyCode.generate(42, keyVersion: 3);
    final encoded = code.encode();

    // 43 bytes → 69 base32 characters (no padding): a low-density QR.
    expect(encoded, hasLength(69));
    expect(encoded, matches(RegExp(r'^[A-Z2-7]+$')));

    final decoded = GroupKeyCode.decode(encoded);
    expect(decoded.groupId, 42);
    expect(decoded.keyVersion, 3);
    expect(decoded.key, code.key);
    expect(decoded, code);
  });

  test('decoding tolerates spaces, dashes, padding and lower case', () {
    final code = GroupKeyCode.generate(7);
    final encoded = code.encode();
    final typed = ' ${encoded.toLowerCase().replaceAllMapped(
      RegExp(r'.{10}'),
      (m) => '${m[0]}-',
    )}== ';
    final decoded = GroupKeyCode.decode(typed);
    expect(decoded.groupId, 7);
    expect(decoded.key, code.key);
  });

  test('a mistyped code is rejected instead of yielding a wrong key', () {
    final encoded = GroupKeyCode.generate(1).encode();
    // Flip one character (an easy retype error).
    final flipped = encoded.replaceRange(10, 11,
        encoded[10] == 'A' ? 'B' : 'A');
    expect(() => GroupKeyCode.decode(flipped),
        throwsA(isA<FormatException>()));
  });

  test('rejects a foreign or truncated payload', () {
    expect(() => GroupKeyCode.decode(''), throwsA(isA<FormatException>()));
    expect(() => GroupKeyCode.decode('AAAA'), throwsA(isA<FormatException>()));
    expect(() => GroupKeyCode.decode('MPG1!'), throwsA(isA<FormatException>()));
  });

  test('the vault password is hex(K_g)', () {
    final code = GroupKeyCode(
      groupId: 1,
      key: Uint8List.fromList(List.generate(32, (i) => i)),
    );
    expect(code.vaultPassword,
        '000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f');
    expect(code.vaultPassword, hasLength(64));
  });

  test('rotation changes the key and bumps the version', () {
    final code = GroupKeyCode.generate(5, keyVersion: 2);
    final rotated = code.rotated();
    expect(rotated.groupId, 5);
    expect(rotated.keyVersion, 3);
    expect(rotated.key, isNot(code.key));
    expect(rotated.vaultPassword, isNot(code.vaultPassword));
  });

  test('distinct codes are distinct (random keys)', () {
    final a = GroupKeyCode.generate(1);
    final b = GroupKeyCode.generate(1);
    expect(a, isNot(b));
    expect(a.hashCode, isNot(b.hashCode));
  });
}
