import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Guard rail for parity between the app's ARBs.
///
/// `flutter gen-l10n` only *warns* about keys missing from a language: a
/// forgotten translation therefore goes unnoticed as long as nobody reads the
/// build log, and the German user sees French (the fallback is the default
/// language) without CI complaining.
///
/// This test compares the key sets of the three ARBs and checks that:
///   1. `@@locale` matches the file name;
///   2. every language has exactly the same keys as the reference (`fr`) —
///      none missing, none extra;
///   3. no message is empty;
///   4. every message with placeholders uses the same placeholders everywhere
///      (`{count}` translated to `{cont}` silently breaks the rendering).
///
/// Same pattern as `extension/test/i18n.test.ts` on the extension side.
void main() {
  final l10nDir = Directory('lib/l10n');

  /// App ARBs, indexed by language code (`lib/l10n/app_<code>.arb`).
  Map<String, Map<String, Object?>> loadArbs() {
    final arbs = <String, Map<String, Object?>>{};
    final files =
        l10nDir
            .listSync()
            .whereType<File>()
            .where((f) => RegExp(r'app_[a-z]{2}\.arb$').hasMatch(f.path))
            .toList()
          ..sort((a, b) => a.path.compareTo(b.path));
    for (final file in files) {
      final code = RegExp(r'app_([a-z]{2})\.arb$').firstMatch(file.path)![1]!;
      arbs[code] = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
    }
    return arbs;
  }

  /// Messages of an ARB (`@…` keys are metadata, not messages).
  Map<String, String> messages(Map<String, Object?> arb) => {
    for (final e in arb.entries)
      if (!e.key.startsWith('@')) e.key: e.value! as String,
  };

  /// Placeholders of an ICU message (`{count}`, `{count, plural, …}`…).
  Set<String> placeholders(String message) =>
      RegExp(r'\{([A-Za-z][A-Za-z0-9_]*)[,}]')
          .allMatches(message)
          .map((m) => m[1]!)
          .toSet();

  test('every ARB declares its locale', () {
    final arbs = loadArbs();
    expect(arbs.keys, containsAll(const ['en', 'fr', 'de']));
    for (final e in arbs.entries) {
      expect(e.value['@@locale'], e.key, reason: '${e.key}: wrong @@locale');
    }
  });

  test('the three languages have exactly the same keys', () {
    final arbs = loadArbs();
    final reference = messages(arbs['fr']!);

    for (final code in arbs.keys.where((c) => c != 'fr')) {
      final other = messages(arbs[code]!);
      final missing = reference.keys.where((k) => !other.containsKey(k));
      final extra = other.keys.where((k) => !reference.containsKey(k));

      expect(
        missing,
        isEmpty,
        reason:
            '$code: keys missing from app_$code.arb → ${missing.join(', ')}',
      );
      expect(
        extra,
        isEmpty,
        reason: '$code: extra keys in app_$code.arb → ${extra.join(', ')}',
      );
      expect(other.length, reference.length, reason: '$code: key count');
    }
  });

  test('no message is empty', () {
    for (final e in loadArbs().entries) {
      final empty = messages(e.value).entries
          .where((m) => m.value.trim().isEmpty)
          .map((m) => m.key);
      expect(
        empty,
        isEmpty,
        reason: '${e.key}: empty messages → ${empty.join(', ')}',
      );
    }
  });

  test('same placeholders in every language', () {
    final arbs = loadArbs();
    final reference = messages(arbs['fr']!);

    for (final code in arbs.keys.where((c) => c != 'fr')) {
      final other = messages(arbs[code]!);
      for (final key in reference.keys.where(other.containsKey)) {
        expect(
          placeholders(other[key]!),
          placeholders(reference[key]!),
          reason: '$code: placeholders of "$key"',
        );
      }
    }
  });
}
