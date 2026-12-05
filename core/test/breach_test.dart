import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:test/test.dart';

/// Tests of the k-anonymity breach check (Pwned Passwords range API).
///
/// The fetcher is faked: no network. The SHA-1 vectors below are the real
/// ones, and the range bodies are built from their real suffixes, so the
/// prefix/suffix split is checked against reality, not a mock of itself.
void main() {
  // Real SHA-1s (lowercase hex, 40 chars).
  const passwordHex = '5baa61e4c9b93f3f0682250b6cf8331b7ee68fd8'; // "password"
  const abcHex = 'a9993e364706816aba3e25717850c26c9cd0d89d'; // "abc"

  /// Suffix (chars after the 5-char prefix) of a full hash, uppercased.
  String suffixOf(String hex) => hex.substring(kBreachPrefixLength).toUpperCase();

  group('k-anonymity primitives', () {
    test('SHA-1 of known vectors', () {
      expect(sha1Hex('password'), passwordHex);
      expect(sha1Hex(''),
          'da39a3ee5e6b4b0d3255bfef95601890afd80709');
      expect(sha1Hex('abc'), abcHex);
    });

    test('prefix: first 5 hex chars, uppercased', () {
      expect(breachPrefix(passwordHex), '5BAA6');
      expect(breachPrefix(abcHex), 'A9993');
      expect(suffixOf(passwordHex).length, 40 - kBreachPrefixLength);
    });

    test('count lookup in a range body', () {
      // A body for the "abc" prefix: its real suffix present, plus noise.
      final body = '0018A45C4D1DEF81644B54AB7F96918DA95F1659:7\r\n'
          '${suffixOf(abcHex)}:3187023\r\n'
          'garbage-line\r\n';
      expect(breachCountIn(body, abcHex), 3187023);
      // A different suffix under the same prefix is absent.
      expect(breachCountIn(body, passwordHex), 0);
      // Malformed / empty bodies are not fatal.
      expect(breachCountIn('', abcHex), 0);
      expect(breachCountIn('no-colon-here', abcHex), 0);
    });
  });

  group('BreachChecker', () {
    /// Range body faking HIBP for the prefix of `password`: the full hash is
    /// present with 3 occurrences.
    final passwordBody =
        '0018A45C4D1DEF81644B54AB7F96918DA95F1659:7\r\n'
        '${suffixOf(passwordHex)}:3187023\r\n';

    BreachChecker checkerWith(Map<String, String> bodies,
        {List<String>? calls}) {
      return BreachChecker((prefix) async {
        calls?.add(prefix);
        final body = bodies[prefix];
        if (body == null) {
          throw Exception('HTTP 404 for $prefix');
        }
        return body;
      });
    }

    test('check: breached password reports the count', () async {
      final c = checkerWith({'5BAA6': passwordBody});
      final r = await c.check('password');
      expect(r.breached, isTrue);
      expect(r.count, 3187023);
    });

    test('check: clean password → breached=false, count=0', () async {
      final c = checkerWith({
        'A9993': 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA:1\r\n',
      });
      final r = await c.check('abc');
      expect(r.breached, isFalse);
      expect(r.count, 0);
    });

    test('checkMany: one fetch per distinct prefix, deduplicated', () async {
      final calls = <String>[];
      final c = checkerWith({
        '5BAA6': passwordBody,
        'A9993': 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA:2\r\n',
      }, calls: calls);
      // 'password' twice + 'abc': two distinct prefixes → two fetches.
      final counts = await c.checkMany(['password', 'password', 'abc']);
      expect(calls.toSet(), {'5BAA6', 'A9993'});
      expect(calls.length, 2);
      expect(counts, {'password': 3187023});
    });

    test('checkMany: empty passwords are skipped, empty in → empty out',
        () async {
      final calls = <String>[];
      final c = checkerWith({'5BAA6': passwordBody}, calls: calls);
      expect(await c.checkMany(const []), isEmpty);
      expect(await c.checkMany(['', '']), isEmpty);
      expect(calls, isEmpty);
    });

    test('responses are cached per prefix', () async {
      final calls = <String>[];
      final c = checkerWith({'5BAA6': passwordBody}, calls: calls);
      await c.check('password');
      await c.check('password');
      expect(calls, ['5BAA6']);
      c.clearCache();
      await c.check('password');
      expect(calls, ['5BAA6', '5BAA6']);
    });

    test('failed fetches are evicted: the next scan retries the prefix',
        () async {
      var attempt = 0;
      final c = BreachChecker((prefix) async {
        attempt++;
        if (attempt == 1) throw Exception('HTTP 429');
        return passwordBody;
      });
      await expectLater(c.check('password'), throwsA(isA<Exception>()));
      // Panne passagère : le préfixe ne doit pas rester empoisonné — le
      // contrôle suivant le retélécharge et aboutit.
      final result = await c.check('password');
      expect(result.breached, isTrue);
      expect(result.count, 3187023);
      expect(attempt, 2);
    });

    test('transport error propagates (caller applies fail-closed)', () async {
      final c = checkerWith(const {});
      await expectLater(c.check('password'), throwsA(isA<Exception>()));
    });

    group('checkMany batching (progressive results)', () {
      /// Checker whose unknown prefixes return an **empty** body (no leak)
      /// instead of throwing, so batch tests can run over many prefixes.
      /// The prefix of `password` ('5BAA6') still returns [passwordBody].
      BreachChecker emptyChecker({List<String>? calls}) {
        return BreachChecker((prefix) async {
          calls?.add(prefix);
          return prefix == breachPrefix(passwordHex) ? passwordBody : '';
        });
      }

      /// [n] passwords with **guaranteed distinct** SHA-1 prefixes, so a
      /// batch of 10 over 26 of them makes exactly 3 batches (10 + 10 + 6).
      List<String> manyPasswords(int n) {
        final out = <String>[];
        final seen = <String>{};
        for (var i = 0; i < n * 100 && out.length < n; i++) {
          final pw = 'pw-$i';
          if (seen.add(breachPrefix(sha1Hex(pw)))) out.add(pw);
        }
        return out;
      }

      test('onProgress fires once per batch with cumulative results',
          () async {
        final calls = <String>[];
        final c = emptyChecker(calls: calls);
        final progresses = <(int, int)>[];
        final foundSnapshots = <Map<String, int>>[];
        await c.checkMany(
          manyPasswords(26),
          batchSize: 10,
          onProgress: (found, done, total) {
            progresses.add((done, total));
            foundSnapshots.add(Map.of(found));
          },
        );
        // 26 distinct prefixes → 3 batches of 10/10/6.
        expect(progresses, [(10, 26), (20, 26), (26, 26)]);
        expect(calls.length, 26);
        // Every snapshot is a copy: mutating it later must not corrupt the
        // scanner's state (the app replaces its map with each snapshot).
        foundSnapshots.first['x'] = 1;
        expect(foundSnapshots[1].containsKey('x'), isFalse);
      });

      test('batchSize 1 (default) reports one progress per prefix', () async {
        final c = emptyChecker();
        final progresses = <int>[];
        await c.checkMany(
          manyPasswords(3),
          onProgress: (_, done, _) => progresses.add(done),
        );
        expect(progresses, [1, 2, 3]);
      });

      test('a breached password found in an early batch is reported in the '
          'snapshots of the batches that follow', () async {
        final c = emptyChecker();
        final snapshots = <Map<String, int>>[];
        await c.checkMany(
          ['password', ...manyPasswords(12)],
          batchSize: 5,
          onProgress: (found, _, _) => snapshots.add(Map.of(found)),
        );
        // 'password' is first, so it lands in the first batch: from that
        // snapshot on, it must appear in every one.
        expect(snapshots.first.containsKey('password'), isTrue);
        expect(snapshots.last['password'], 3187023);
      });

      test('an error mid-scan propagates, earlier snapshots were delivered',
          () async {
        var seen = 0;
        final c = BreachChecker((prefix) async {
          if (++seen > 12) throw Exception('network down');
          return '';
        });
        final snapshots = <Map<String, int>>[];
        await expectLater(
          c.checkMany(manyPasswords(30),
              batchSize: 10, onProgress: (f, _, _) => snapshots.add(f)),
          throwsA(isA<Exception>()),
        );
        // The first batch (10 fetches) completed and was delivered before
        // the failure inside the second one.
        expect(snapshots, hasLength(1));
      });
    });
  });
}