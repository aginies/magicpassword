import 'dart:io';

import 'package:magicpassword_server/server.dart';
import 'package:test/test.dart';

/// Guard: [kServerVersion] must stay in sync with the `version` of
/// `pubspec.yaml` — otherwise `--version` prints a wrong version.
void main() {
  test('kServerVersion is in sync with pubspec.yaml', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final match =
        RegExp(r'^version:\s*([0-9]+\.[0-9]+\.[0-9]+)', multiLine: true)
            .firstMatch(pubspec);
    expect(match, isNotNull, reason: 'version not found in pubspec.yaml');
    expect(kServerVersion, match!.group(1));
  });
}
