import 'dart:io';

import 'package:magicpassword_server/server.dart';
import 'package:test/test.dart';

/// Garde-fou : [kServerVersion] doit rester en phase avec la `version` de
/// `pubspec.yaml` — sinon `--version` affiche une version fausse.
void main() {
  test('kServerVersion est en phase avec pubspec.yaml', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final match =
        RegExp(r'^version:\s*([0-9]+\.[0-9]+\.[0-9]+)', multiLine: true)
            .firstMatch(pubspec);
    expect(match, isNotNull, reason: 'version introuvable dans pubspec.yaml');
    expect(kServerVersion, match!.group(1));
  });
}
