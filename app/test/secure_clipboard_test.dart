import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:magicpassword/platform/secure_clipboard.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  String? mockClipboardText;

  setUp(() {
    mockClipboardText = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (MethodCall methodCall) async {
      if (methodCall.method == 'Clipboard.setData') {
        final args = methodCall.arguments as Map<dynamic, dynamic>;
        mockClipboardText = args['text'] as String?;
        return null;
      } else if (methodCall.method == 'Clipboard.getData') {
        return {'text': mockClipboardText};
      }
      return null;
    });
  });

  test('copySecret copies value and clears after timeout', () async {
    await SecureClipboard.copySecret(
      'my-secret-password',
      timeout: const Duration(milliseconds: 50),
    );

    final before = await Clipboard.getData(Clipboard.kTextPlain);
    expect(before?.text, 'my-secret-password');

    await Future<void>.delayed(const Duration(milliseconds: 70));

    final after = await Clipboard.getData(Clipboard.kTextPlain);
    expect(after?.text, isEmpty);
  });

  test('clearIfSecretPresent immediately wipes copied secret', () async {
    await SecureClipboard.copySecret(
      'another-secret',
      timeout: const Duration(minutes: 5),
    );

    expect((await Clipboard.getData(Clipboard.kTextPlain))?.text, 'another-secret');

    await SecureClipboard.clearIfSecretPresent();

    expect((await Clipboard.getData(Clipboard.kTextPlain))?.text, isEmpty);
  });

  test('timeout does not wipe clipboard if user copied something else', () async {
    await SecureClipboard.copySecret(
      'initial-secret',
      timeout: const Duration(milliseconds: 50),
    );

    // User copies something else in between
    await Clipboard.setData(const ClipboardData(text: 'unrelated-text'));

    await Future<void>.delayed(const Duration(milliseconds: 70));

    // 'unrelated-text' should be preserved
    final current = await Clipboard.getData(Clipboard.kTextPlain);
    expect(current?.text, 'unrelated-text');
  });
}
