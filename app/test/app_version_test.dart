import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword/app_version.dart';

/// Guard rail: [kAppVersion] must stay in step with `pubspec.yaml`'s `version`
/// — otherwise the "About" screen shows a version that does not exist.
void main() {
  test('kAppVersion matches pubspec.yaml', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final match = RegExp(
      r'^version:\s*([0-9]+\.[0-9]+\.[0-9]+)',
      multiLine: true,
    ).firstMatch(pubspec);
    expect(match, isNotNull, reason: 'no version found in pubspec.yaml');
    expect(kAppVersion, match!.group(1));
  });
}
