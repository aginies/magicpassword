import 'dart:io';

import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:test/test.dart';

/// Interoperability test (TS → Dart): a vault sealed by the extension must
/// open with the master password and contain exactly the canonical patches.
///
/// The fixture is produced by the extension's own write path —
/// `patchKdbx` + `sealVault` (the `syncPush` flow under lock, no master
/// password) — see `extension/tool/gen_sealed_fixture.ts`:
///
///   npx tsx tool/gen_sealed_fixture.ts   (from extension/)
///
/// which patches the Dart-generated `fixture.mpvault` (`gen_test_vault.dart`)
/// with `set-credentials` on Example and an `add-login`, then re-seals it.
///
/// This test checks what the TS DOM round-trip must preserve:
///   - the patched credentials are readable through the standard KDBX path
///     (ProtectedString streams re-encrypted by the extension),
///   - the untouched entries survive,
///   - custom fields (unknown to the TS model) survive,
///   - the entry history (revisions) survives.
void main() {
  const password = 'test-master-password';
  final fixturePath = File(
    '${Directory.current.path}${Platform.pathSeparator}'
    '..${Platform.pathSeparator}extension${Platform.pathSeparator}test'
    '${Platform.pathSeparator}fixture_ts_sealed.mpvault',
  );

  setUpAll(() {
    if (!fixturePath.existsSync()) {
      throw StateError(
        'fixture not found: ${fixturePath.path}\n'
        'generate it with (from core/ then extension/):\n'
        '  dart run tool/gen_test_vault.dart ../extension/test/fixture.mpvault\n'
        '  npx tsx tool/gen_sealed_fixture.ts',
      );
    }
  });

  test('the TS-sealed vault opens with the master password', () async {
    final vault = await VaultFile.open(fixturePath.readAsBytesSync(), password);
    expect(vault.entries, isNotEmpty);
  });

  test('the patched credentials are readable (ProtectedString streams)', () async {
    final vault = await VaultFile.open(fixturePath.readAsBytesSync(), password);
    final example =
        vault.entries.firstWhere((e) => e.title == 'Example');
    expect(example.password, 'P@ssw0rd!Patched');
    expect(example.username, 'alice-patched@example.com');
    expect(example.url, 'https://example.com/login');
  });

  test('the added login is present with its credentials', () async {
    final vault = await VaultFile.open(fixturePath.readAsBytesSync(), password);
    final added =
        vault.entries.firstWhere((e) => e.title == 'Nouvelle entrée');
    expect(added.username, 'neo');
    expect(added.password, 'wake-up');
    expect(added.url, 'https://matrix.org');
  });

  test('the untouched entries survive the round-trip', () async {
    final vault = await VaultFile.open(fixturePath.readAsBytesSync(), password);
    final gh = vault.entries.firstWhere((e) => e.title == 'GitHub');
    expect(gh.username, 'agines');
    expect(gh.password, 'gh-token-12345');
    final cb = vault.entries.firstWhere((e) => e.title == 'Carte bleue');
    expect(cb.password, '123');
    expect(cb.notes, 'CB test');
    // Exactly the four entries: three original + one added.
    expect(vault.entries.length, 4);
  });

  test('custom fields unknown to the TS model survive', () async {
    final vault = await VaultFile.open(fixturePath.readAsBytesSync(), password);
    final example =
        vault.entries.firstWhere((e) => e.title == 'Example');
    expect(example.customFields['custom-note'], 'keep-me');
  });

  test('the entry history (revisions) survives', () async {
    final vault = await VaultFile.open(fixturePath.readAsBytesSync(), password);
    final example =
        vault.entries.firstWhere((e) => e.title == 'Example');
    final history = example.kdbxEntry.history;
    expect(history, hasLength(2));
    // The revisions hold the two passwords that preceded the patch, in the
    // order they were recorded.
    final passwords = history.map((h) => Entry(h).password).toList();
    expect(passwords, ['old-pass-1', 'old-pass-2']);
  });
}