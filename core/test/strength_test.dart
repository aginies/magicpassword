import 'dart:math' as math;

import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:test/test.dart';

/// Tests of the strength meter (zxcvbn).
void main() {
  final meter = StrengthMeter();

  test('a weak password scores very weak', () {
    final result = meter.evaluate('password');
    expect(result.score, lessThan(1));
    expect(result.level, StrengthLevel.veryWeak);
  });

  test('a good password scores higher than a weak one', () {
    final weak = meter.evaluate('password');
    final strong = meter.evaluate('correct horse battery staple');
    expect(strong.score, greaterThan(weak.score));
    expect(strong.level, isNot(StrengthLevel.veryWeak));
  });

  test('the score is always between 0 and 4', () {
    for (final p in ['a', 'password', 'abc123', 'CorrectHorse!Battery9', 'x']) {
      final result = meter.evaluate(p);
      expect(result.score, greaterThanOrEqualTo(0), reason: p);
      expect(result.score, lessThanOrEqualTo(4), reason: p);
      expect(result.guesses, greaterThan(0), reason: p);
    }
  });

  test('the feedback is present and typed (our wrapper, not zxcvbn)', () {
    final result = meter.evaluate('password');
    final feedback = result.feedback;
    expect(feedback, isA<StrengthFeedback>());
    expect(feedback.isEmpty, isFalse);
    expect(feedback.suggestions, isNotEmpty);
    // Immutable suggestions: the result must not be alterable.
    expect(
      () => feedback.suggestions.add('x'),
      throwsUnsupportedError,
    );

    // A strong password has nothing to report.
    final strong = meter.evaluate('correct horse battery staple').feedback;
    expect(strong.isEmpty, isTrue);
    expect(strong.warning, '');
    expect(strong.suggestions, isEmpty);
  });

  test('the five score bands are distinct and ordered', () {
    expect(StrengthLevel.values.length, 5);

    // `index` is used as the index of the visual meter: the declaration order
    // follows the score, so index goes from 0 (very weak) to 4 (very strong).
    expect(
      StrengthLevel.values.map((l) => l.index).toList(),
      [0, 1, 2, 3, 4],
    );
  });

  test('the level follows the zxcvbn score, one band per integer value', () {
    StrengthLevel levelFor(double score) => StrengthResult(
          score: score,
          guesses: 1,
          guessesLog10: 0,
          crackTimesDisplay: null,
          feedback: const StrengthFeedback(),
        ).level;

    // zxcvbn produces an integer score 0..4 (guesses thresholds: <10³, <10⁶,
    // <10⁸, <10¹⁰, ≥ 10¹⁰). Each value has its own band, none overrides
    // another.
    expect(levelFor(0), StrengthLevel.veryWeak);
    expect(levelFor(1), StrengthLevel.weak);
    expect(levelFor(2), StrengthLevel.okay);
    expect(levelFor(3), StrengthLevel.strong);
    expect(levelFor(4), StrengthLevel.veryStrong);
  });

  test('score 4 → very strong, and a long random password reaches it', () {
    final result = StrengthMeter.shared.evaluate('xk9#mQ2!vLz7\$pB');
    expect(result.score, 4);
    expect(result.level, StrengthLevel.veryStrong);
    expect(result.level.index, 4);
    expect(result.feedback.isEmpty, isTrue);
  });

  test('empty password: score 0, without calling zxcvbn', () {
    // zxcvbn throws a RangeError on ''; StrengthMeter short-circuits it.
    final result = StrengthMeter.shared.evaluate('');
    expect(result.score, 0);
    expect(result.level, StrengthLevel.veryWeak);
    expect(result.guesses, 1);
    expect(result.feedback.isEmpty, isTrue);
  });

  test('userInputs lowers the score of a contextual password', () {
    final meter = StrengthMeter.shared;
    final without = meter.evaluate('magicpassword');
    final withInputs =
        meter.evaluate('magicpassword', userInputs: ['magicpassword']);
    expect(withInputs.score, lessThan(without.score));
  });

  test('warmUp and shared: shared instance, dictionaries ready', () {
    final meter = StrengthMeter.shared;
    expect(identical(meter, StrengthMeter.shared), isTrue);
    meter.warmUp(); // idempotent, must not throw
    meter.warmUp();
    expect(meter.evaluate('password').score, lessThan(1));
  });

  test('guessesLog10: consistent with guesses', () {
    for (final p in ['password', 'tr0ub4dor&3', 'xk9#mQ2!vLz7\$pB']) {
      final r = StrengthMeter.shared.evaluate(p);
      expect(r.guesses, greaterThan(0), reason: p);
      expect(
        r.guessesLog10,
        closeTo(math.log(r.guesses) / math.ln10, 1e-9),
        reason: p,
      );
    }
    // The stronger the password, the higher both values.
    final weak = StrengthMeter.shared.evaluate('password');
    final strong = StrengthMeter.shared.evaluate('xk9#mQ2!vLz7\$pB');
    expect(strong.guesses, greaterThan(weak.guesses));
    expect(strong.guessesLog10, greaterThan(weak.guessesLog10));
  });

  test('crackTimesDisplay: the four zxcvbn scenarios, in English', () {
    final times = StrengthMeter.shared.evaluate('password').crackTimesDisplay;
    expect(times, isNotNull);
    // Keys = zxcvbn scenario identifiers (documented on the field).
    expect(times!.keys.toSet(), {
      'online_throttling_100_per_hour',
      'online_no_throttling_10_per_second',
      'offline_slow_hashing_1e4_per_second',
      'offline_fast_hashing_1e10_per_second',
    });
    // Values = displayable durations in English, non-empty. An app that wants
    // another language recomputes them from `guesses` (see strength.dart).
    expect(times.values.every((v) => v.isNotEmpty), isTrue);
    expect(
      times.values.every((v) => RegExp(r'[a-z]').hasMatch(v)),
      isTrue,
    );
    // The slowest scenario gives the longest time: "password" is cracked in
    // seconds offline, but in minutes online at 100/h.
    expect(times['online_throttling_100_per_hour'], contains('minute'));
  });
}
