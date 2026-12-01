import 'dart:math' as math;

import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:test/test.dart';

/// Tests du mètre de force (zxcvbn).
void main() {
  final meter = StrengthMeter();

  test('un mot de passe faible score très faible', () {
    final result = meter.evaluate('password');
    expect(result.score, lessThan(1));
    expect(result.level, StrengthLevel.veryWeak);
  });

  test('un bon mot de passe score plus haut que le faible', () {
    final weak = meter.evaluate('password');
    final strong = meter.evaluate('correct horse battery staple');
    expect(strong.score, greaterThan(weak.score));
    expect(strong.level, isNot(StrengthLevel.veryWeak));
  });

  test('le score est toujours entre 0 et 4', () {
    for (final p in ['a', 'password', 'abc123', 'CorrectHorse!Battery9', 'x']) {
      final result = meter.evaluate(p);
      expect(result.score, greaterThanOrEqualTo(0), reason: p);
      expect(result.score, lessThanOrEqualTo(4), reason: p);
      expect(result.guesses, greaterThan(0), reason: p);
    }
  });

  test('le feedback est présent et typé (notre wrapper, pas zxcvbn)', () {
    final result = meter.evaluate('password');
    final feedback = result.feedback;
    expect(feedback, isA<StrengthFeedback>());
    expect(feedback.isEmpty, isFalse);
    expect(feedback.suggestions, isNotEmpty);
    // Suggestions non modifiables : le résultat ne doit pas être altérable.
    expect(
      () => feedback.suggestions.add('x'),
      throwsUnsupportedError,
    );

    // Un mot de passe fort n'a rien à signaler.
    final strong = meter.evaluate('correct horse battery staple').feedback;
    expect(strong.isEmpty, isTrue);
    expect(strong.warning, '');
    expect(strong.suggestions, isEmpty);
  });

  test('les cinq bandes de score sont distinctes et ordonnées', () {
    expect(StrengthLevel.values.length, 5);

    // `index` sert d'indice au mètre visuel : l'ordre de déclaration suit le
    // score, donc index va de 0 (très faible) à 4 (très fort).
    expect(
      StrengthLevel.values.map((l) => l.index).toList(),
      [0, 1, 2, 3, 4],
    );
  });

  test('le niveau suit le score zxcvbn, une bande par valeur entière', () {
    StrengthLevel levelFor(double score) => StrengthResult(
          score: score,
          guesses: 1,
          guessesLog10: 0,
          crackTimesDisplay: null,
          feedback: const StrengthFeedback(),
        ).level;

    // zxcvbn produit un score entier 0..4 (seuils de guesses : <10³, <10⁶,
    // <10⁸, <10¹⁰, ≥ 10¹⁰). Chaque valeur a sa bande, sans en écraser deux.
    expect(levelFor(0), StrengthLevel.veryWeak);
    expect(levelFor(1), StrengthLevel.weak);
    expect(levelFor(2), StrengthLevel.okay);
    expect(levelFor(3), StrengthLevel.strong);
    expect(levelFor(4), StrengthLevel.veryStrong);
  });

  test('score 4 → très fort, et un mot de passe aléatoire long y arrive', () {
    final result = StrengthMeter.shared.evaluate('xk9#mQ2!vLz7\$pB');
    expect(result.score, 4);
    expect(result.level, StrengthLevel.veryStrong);
    expect(result.level.index, 4);
    expect(result.feedback.isEmpty, isTrue);
  });

  test('mot de passe vide : score 0, sans appeler zxcvbn', () {
    // zxcvbn lève une RangeError sur '' ; StrengthMeter le court-circuite.
    final result = StrengthMeter.shared.evaluate('');
    expect(result.score, 0);
    expect(result.level, StrengthLevel.veryWeak);
    expect(result.guesses, 1);
    expect(result.feedback.isEmpty, isTrue);
  });

  test('userInputs fait baisser le score d\'un mot de passe contextuel', () {
    final meter = StrengthMeter.shared;
    final without = meter.evaluate('magicpassword');
    final withInputs =
        meter.evaluate('magicpassword', userInputs: ['magicpassword']);
    expect(withInputs.score, lessThan(without.score));
  });

  test('warmUp et shared : instance partagée, dictionnaires prêts', () {
    final meter = StrengthMeter.shared;
    expect(identical(meter, StrengthMeter.shared), isTrue);
    meter.warmUp(); // idempotent, ne doit rien lever
    meter.warmUp();
    expect(meter.evaluate('password').score, lessThan(1));
  });

  test('guessesLog10 : cohérent avec guesses', () {
    for (final p in ['password', 'tr0ub4dor&3', 'xk9#mQ2!vLz7\$pB']) {
      final r = StrengthMeter.shared.evaluate(p);
      expect(r.guesses, greaterThan(0), reason: p);
      expect(
        r.guessesLog10,
        closeTo(math.log(r.guesses) / math.ln10, 1e-9),
        reason: p,
      );
    }
    // Plus le mot de passe est fort, plus les deux augmentent.
    final weak = StrengthMeter.shared.evaluate('password');
    final strong = StrengthMeter.shared.evaluate('xk9#mQ2!vLz7\$pB');
    expect(strong.guesses, greaterThan(weak.guesses));
    expect(strong.guessesLog10, greaterThan(weak.guessesLog10));
  });

  test('crackTimesDisplay : les quatre scénarios zxcvbn, en anglais', () {
    final times = StrengthMeter.shared.evaluate('password').crackTimesDisplay;
    expect(times, isNotNull);
    // Clés = identifiants de scénario de zxcvbn (documentés sur le champ).
    expect(times!.keys.toSet(), {
      'online_throttling_100_per_hour',
      'online_no_throttling_10_per_second',
      'offline_slow_hashing_1e4_per_second',
      'offline_fast_hashing_1e10_per_second',
    });
    // Valeurs = durées affichables en anglais, non vides. L'app qui veut du
    // français les recalcule à partir de `guesses` (voir strength.dart).
    expect(times.values.every((v) => v.isNotEmpty), isTrue);
    expect(
      times.values.every((v) => RegExp(r'[a-z]').hasMatch(v)),
      isTrue,
    );
    // Le scénario le plus lent donne le temps le plus long : « password » est
    // cassé en secondes hors ligne, mais minutes en ligne à 100/h.
    expect(times['online_throttling_100_per_hour'], contains('minute'));
  });
}
