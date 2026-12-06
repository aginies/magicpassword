import 'dart:typed_data';

import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:test/test.dart';

/// `K_g` scellée pour les autres appareils du même compte ([GroupKeySeal]).
///
/// Le serveur ne stocke que ce blob opaque : il ne peut pas le lire (la clé de
/// scellement vient du coffre personnel, qu'il ne déchiffre pas non plus), et
/// un appareil du compte retrouve la clé sans rescanner le QR.
void main() {
  /// Clé KDF factice mais de la bonne taille (32 octets).
  Uint8List vaultKey(int seed) =>
      Uint8List.fromList(List.generate(32, (i) => (i * 7 + seed) % 256));

  test('scelle puis descelle le code de groupe à l\'identique', () {
    final code = GroupKeyCode.generate(42, keyVersion: 3);

    final blob = GroupKeySeal.seal(code, vaultKey(1));
    expect(blob, hasLength(GroupKeySeal.blobLength));

    final back = GroupKeySeal.unseal(blob, vaultKey(1));
    expect(back, code);
    expect(back.groupId, 42);
    expect(back.keyVersion, 3);
    expect(back.key, code.key);
  });

  test('deux sceaux de la même clé diffèrent (sel et nonce frais)', () {
    final code = GroupKeyCode.generate(7);

    final a = GroupKeySeal.seal(code, vaultKey(2));
    final b = GroupKeySeal.seal(code, vaultKey(2));

    // Non déterministe : impossible de comparer deux sceaux pour savoir si
    // deux comptes partagent un groupe.
    expect(a, isNot(equals(b)));
    expect(GroupKeySeal.unseal(a, vaultKey(2)), code);
    expect(GroupKeySeal.unseal(b, vaultKey(2)), code);
  });

  test('une autre clé de coffre ne descelle rien', () {
    final blob = GroupKeySeal.seal(GroupKeyCode.generate(1), vaultKey(3));

    expect(
      () => GroupKeySeal.unseal(blob, vaultKey(4)),
      throwsA(isA<GroupKeySealException>()),
    );
  });

  test('un blob altéré est rejeté', () {
    final blob = GroupKeySeal.seal(GroupKeyCode.generate(9), vaultKey(5));

    // Ciphertext, en-tête lié en AAD et sel : chaque bit retourné casse le
    // tag GCM (aucune substitution silencieuse de clé possible).
    for (final index in [
      GroupKeySeal.blobLength - 1,
      GroupKeySeal.blobLength ~/ 2,
      4, // octet de version (dans l'AAD)
      8, // sel (dans l'AAD)
    ]) {
      final tampered = Uint8List.fromList(blob)..[index] ^= 0x01;
      expect(
        () => GroupKeySeal.unseal(tampered, vaultKey(5)),
        throwsA(isA<GroupKeySealException>()),
        reason: 'byte $index',
      );
    }
  });

  test('un en-tête recollé sur un autre ciphertext est rejeté', () {
    final key = vaultKey(6);
    final a = GroupKeySeal.seal(GroupKeyCode.generate(1), key);
    final b = GroupKeySeal.seal(GroupKeyCode.generate(2), key);

    // Magic + version + sel de `a`, ciphertext de `b`.
    final mixed = Uint8List.fromList(b)..setRange(0, 21, a);
    expect(
      () => GroupKeySeal.unseal(mixed, key),
      throwsA(isA<GroupKeySealException>()),
    );
  });

  test('taille, magic et version inconnus sont rejetés', () {
    final key = vaultKey(7);
    final blob = GroupKeySeal.seal(GroupKeyCode.generate(3), key);

    expect(
      () => GroupKeySeal.unseal(Uint8List(0), key),
      throwsA(isA<GroupKeySealException>()),
    );
    expect(
      () => GroupKeySeal.unseal(Uint8List.fromList(blob.sublist(0, 40)), key),
      throwsA(isA<GroupKeySealException>()),
    );

    final otherMagic = Uint8List.fromList(blob)..[0] = 0x58; // 'XPGK'
    expect(
      () => GroupKeySeal.unseal(otherMagic, key),
      throwsA(isA<GroupKeySealException>()),
    );

    final futureVersion = Uint8List.fromList(blob)..[4] = 2;
    expect(
      () => GroupKeySeal.unseal(futureVersion, key),
      throwsA(isA<GroupKeySealException>()),
    );
  });

  test('une clé de coffre trop courte est refusée (argument invalide)', () {
    final code = GroupKeyCode.generate(1);
    expect(
      () => GroupKeySeal.seal(code, Uint8List(16)),
      throwsArgumentError,
    );
    expect(
      () => GroupKeySeal.unseal(Uint8List(GroupKeySeal.blobLength), Uint8List(8)),
      throwsArgumentError,
    );
  });
}
