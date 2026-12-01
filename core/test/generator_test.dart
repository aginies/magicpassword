import 'dart:math';

import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:test/test.dart';

void main() {
  group('PasswordGenerator', () {
    test('longueur exacte', () {
      final gen = const PasswordGenerator();
      for (var i = 0; i < 20; i++) {
        expect(gen.generate().length, 20);
      }
    });

    test('longueur personnalisée', () {
      final gen = const PasswordGenerator(length: 12);
      expect(gen.generate().length, 12);
    });

    test('jeu de caractères respecté (chiffres uniquement)', () {
      final gen = const PasswordGenerator(
        length: 16,
        includeLower: false,
        includeUpper: false,
        includeSymbols: false,
      );
      final pwd = gen.generate();
      expect(pwd, matches(RegExp(r'^[0-9]{16}$')));
    });

    test('au moins un caractère par famille active', () {
      final gen = const PasswordGenerator(length: 12);
      for (var i = 0; i < 50; i++) {
        final pwd = gen.generate();
        expect(pwd.contains(RegExp(r'[a-z]')), isTrue, reason: 'minuscule');
        expect(pwd.contains(RegExp(r'[A-Z]')), isTrue, reason: 'majuscule');
        expect(pwd.contains(RegExp(r'[0-9]')), isTrue, reason: 'chiffre');
        expect(
          pwd.contains(RegExp(r'[!@#$%^&*()\-=+[\]{};:,.<>?/~_]')),
          isTrue,
          reason: 'symbole',
        );
      }
    });

    test('excludeAmbiguous retire I l 1 O 0 o B 8 S 5 Z 2', () {
      final gen = const PasswordGenerator(
        length: 64,
        excludeAmbiguous: true,
      );
      final pwd = gen.generate();
      for (final c in 'Il1O0oB8S5Z2'.split('')) {
        expect(pwd.contains(c), isFalse, reason: 'ambigu $c');
      }
    });

    test('déterministe avec Random seedée', () {
      final gen = const PasswordGenerator();
      expect(
        gen.generate(Random(42)),
        gen.generate(Random(42)),
      );
    });

    test('alphabet vide → StateError', () {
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
