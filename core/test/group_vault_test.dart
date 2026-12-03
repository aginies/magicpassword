import 'dart:typed_data';

import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:test/test.dart';

/// A group vault is an ordinary KDBX vault whose master password is `hex(K_g)`.
/// No new crypto: `VaultFile.create/open/save` + `changePassword` must be all
/// that is needed to create it, share it, and rotate its key.
final _fastConfig = const VaultConfig(kdfMemoryKiB: 16 * 1024);

void main() {
  test('a group vault is created, saved and reopened with hex(K_g)', () async {
    final code = GroupKeyCode.generate(12);
    final vault = await VaultFile.create(
      code.vaultPassword,
      name: 'Family',
      config: _fastConfig,
    );
    vault.rootGroup.createEntry()
      ..title = 'Wi-Fi'
      ..password = 'guest-wifi';

    final bytes = await vault.save();
    final reopened = await VaultFile.open(bytes, code.vaultPassword);
    expect(reopened.name, 'Family');
    expect(reopened.rootGroup.entries.single.title, 'Wi-Fi');
    expect(reopened.rootGroup.entries.single.password, 'guest-wifi');
  });

  test('the group blob opens with the code alone (no server secret)', () async {
    final code = GroupKeyCode.generate(3);
    final vault = await VaultFile.create(code.vaultPassword, config: _fastConfig);
    vault.rootGroup.createEntry().title = 'shared';
    final bytes = await vault.save();

    // Exactly what a joiner does: decode the QR, open the blob.
    final fromQr = GroupKeyCode.decode(code.encode());
    final opened = await VaultFile.open(bytes, fromQr.vaultPassword);
    expect(opened.rootGroup.entries.single.title, 'shared');
  });

  test('a revoked member key no longer opens the rotated blob', () async {
    final code = GroupKeyCode.generate(9);
    final vault = await VaultFile.create(code.vaultPassword, config: _fastConfig);
    vault.rootGroup.createEntry().title = 'before rotation';

    // Rotation: new key, same vault (changePassword + save).
    final rotated = code.rotated();
    await vault.changePassword(rotated.vaultPassword);
    final bytes = await vault.save();

    final reopened = await VaultFile.open(bytes, rotated.vaultPassword);
    expect(reopened.rootGroup.entries.single.title, 'before rotation',
        reason: 'rotation re-encrypts the same content');

    await expectLater(
      VaultFile.open(bytes, code.vaultPassword),
      throwsA(isA<WrongPasswordException>()),
      reason: 'the old K_g must not open the group any more',
    );
  });

  test('an unrelated key never opens the group blob', () async {
    final code = GroupKeyCode.generate(4);
    final vault = await VaultFile.create(code.vaultPassword, config: _fastConfig);
    final bytes = await vault.save();

    await expectLater(
      VaultFile.open(bytes, GroupKeyCode.generate(4).vaultPassword),
      throwsA(isA<WrongPasswordException>()),
    );
  });

  test('a group vault round-trips through bytes (sync payload)', () async {
    final code = GroupKeyCode.generate(1);
    final vault = await VaultFile.create(code.vaultPassword, config: _fastConfig);
    vault.rootGroup.createEntry()
      ..title = 'GitHub'
      ..username = 'team'
      ..password = 'tok';
    final bytes = await vault.save();

    // The server stores exactly these bytes; a member pulls and opens them.
    final pulled = Uint8List.fromList(bytes);
    final member = await VaultFile.open(pulled, code.vaultPassword);
    final entry = member.rootGroup.entries.single;
    expect((entry.title, entry.username, entry.password),
        ('GitHub', 'team', 'tok'));
  });
}
