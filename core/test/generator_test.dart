import 'dart:math';

import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:test/test.dart';

void main() {
  group('PasswordGenerator', () {
    test('exact length', () {
      final gen = const PasswordGenerator();
      for (var i = 0; i < 20; i++) {
        expect(gen.generate().length, 20);
      }
    });

    test('custom length', () {
      final gen = const PasswordGenerator(length: 12);
      expect(gen.generate().length, 12);
    });

    test('character set respected (digits only)', () {
      final gen = const PasswordGenerator(
        length: 16,
        includeLower: false,
        includeUpper: false,
        includeSymbols: false,
      );
      final pwd = gen.generate();
      expect(pwd, matches(RegExp(r'^[0-9]{16}$')));
    });

    test('at least one character per enabled family', () {
      final gen = const PasswordGenerator(length: 12);
      for (var i = 0; i < 50; i++) {
        final pwd = gen.generate();
        expect(pwd.contains(RegExp(r'[a-z]')), isTrue, reason: 'lowercase');
        expect(pwd.contains(RegExp(r'[A-Z]')), isTrue, reason: 'uppercase');
        expect(pwd.contains(RegExp(r'[0-9]')), isTrue, reason: 'digit');
        expect(
          pwd.contains(RegExp(r'[!@#$%^&*()\-=+[\]{};:,.<>?/~_]')),
          isTrue,
          reason: 'symbol',
        );
      }
    });

    test('excludeAmbiguous removes I l 1 O 0 o B 8 S 5 Z 2', () {
      final gen = const PasswordGenerator(
        length: 64,
        excludeAmbiguous: true,
      );
      final pwd = gen.generate();
      for (final c in 'Il1O0oB8S5Z2'.split('')) {
        expect(pwd.contains(c), isFalse, reason: 'ambiguous $c');
      }
    });

    test('deterministic with a seeded Random', () {
      final gen = const PasswordGenerator();
      expect(
        gen.generate(Random(42)),
        gen.generate(Random(42)),
      );
    });

    test('empty alphabet → StateError', () {
      final gen = const PasswordGenerator(
        includeLower: false,
        includeUpper: false,
        includeDigits: false,
        includeSymbols: false,
      );
      expect(() => gen.generate(), throwsStateError);
    });
  });
}
