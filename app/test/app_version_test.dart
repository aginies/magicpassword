import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword/app_version.dart';

/// Garde-fou : [kAppVersion] doit rester en phase avec la `version` de
/// `pubspec.yaml` — sinon l'écran « À propos » affiche une version fausse.
void main() {
  test('kAppVersion est en phase avec pubspec.yaml', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final match =
        RegExp(r'^version:\s*([0-9]+\.[0-9]+\.[0-9]+)', multiLine: true)
            .firstMatch(pubspec);
    expect(match, isNotNull, reason: 'version introuvable dans pubspec.yaml');
    expect(kAppVersion, match!.group(1));
  });
}
