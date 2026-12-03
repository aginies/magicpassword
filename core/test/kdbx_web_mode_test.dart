import 'dart:typed_data';

import 'package:kdbx/kdbx.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:test/test.dart';

/// Variante « dart2js » des lecteurs/écrivains 64 bits du fork `kdbx`, choisie
/// par `KdbxFormat.dartWebWorkaround`.
///
/// `dart2js` **n'implémente pas les accesseurs 64 bits**
/// (`ByteData.getUint64`/`setUint64` lèvent « Unsupported operation: Uint64
/// accessor not supported by dart2js ») et ses décalages de 32 bits ou plus ne
/// sont pas fiables (`x >> 32` vaut 0 dans le JS produit) : le fork remplace
/// ces accès par deux mots de 32 bits. L'application ne cible plus le web, mais
/// ce chemin reste exposé par le fork — ces tests le gardent juste.
///
/// Ils exécutent la **branche dart2js sur la VM** : le mode est choisi par
/// `KdbxFormat.dartWebWorkaround`, pas par la plateforme. Les octets produits
/// sont comparés à ceux de la VM (référence) — c'est la garantie que les deux
/// chemins encodent le même KDBX4.
void main() {
  tearDown(() => KdbxFormat.dartWebWorkaround = false);

  /// Valeurs dont les deux mots de 32 bits comptent (c'est là que
  /// `x >> 32` — faux sous `dart2js` — se voyait).
  const unsignedCases = <int>[
    0,
    1,
    255,
    6000, // TransformRounds par défaut
    0xFFFFFFFF, // un mot plein
    0x100000000, // 2^32 : premier bit du mot haut
    0x100000004,
    64 * 1024 * 1024, // mémoire Argon2 en octets
    0x123456789, // deux mots non nuls
    0x1FFFFFFFFFFFFF, // 2^53 - 1 : plus grande valeur exacte en JS
  ];

  const signedCases = <int>[
    0,
    1,
    -1,
    -2,
    -6000,
    0x100000000,
    -0x100000000,
    -0x100000001, // deux mots négatifs
  ];

  Uint8List writeUint(int value, {required bool web}) {
    KdbxFormat.dartWebWorkaround = web;
    return (WriterHelper()..writeUint64(value)).output.toBytes();
  }

  Uint8List writeInt(int value, {required bool web}) {
    KdbxFormat.dartWebWorkaround = web;
    return (WriterHelper()..writeInt64(value)).output.toBytes();
  }

  int readUint(Uint8List bytes, {required bool web}) {
    KdbxFormat.dartWebWorkaround = web;
    return ReaderHelper(bytes).readUint64();
  }

  int readInt(Uint8List bytes, {required bool web}) {
    KdbxFormat.dartWebWorkaround = web;
    return ReaderHelper(bytes).readInt64();
  }

  group('uint64 : octets identiques à la VM', () {
    for (final value in unsignedCases) {
      test('$value', () {
        final native = writeUint(value, web: false);
        final web = writeUint(value, web: true);

        expect(native.length, 8);
        expect(web, native, reason: 'écriture différente pour $value');
        expect(readUint(web, web: true), value);
        expect(readUint(web, web: false), value, reason: 'relu par la VM');
      });
    }
  });

  group('int64 : octets identiques à la VM', () {
    for (final value in signedCases) {
      test('$value', () {
        final native = writeInt(value, web: false);
        final web = writeInt(value, web: true);

        expect(web, native, reason: 'écriture différente pour $value');
        expect(readInt(web, web: true), value);
        expect(readInt(web, web: false), value, reason: 'relu par la VM');
      });
    }
  });

  test('un coffre créé en mode web se relit hors mode web', () async {
    const password = 'mode web vers natif';
    const config = VaultConfig(kdfMemoryKiB: 16 * 1024);

    KdbxFormat.dartWebWorkaround = true;
    final created = await VaultFile.create(password, config: config);
    created.rootGroup.createEntry().title = 'Entrée web';
    final bytes = await created.save();

    // Relecture par le chemin natif (VM) : prouve que le KDBX4 écrit en mode
    // « dart2js » est un KDBX4 ordinaire, pas un format à part.
    KdbxFormat.dartWebWorkaround = false;
    final reopened = await VaultFile.open(Uint8List.fromList(bytes), password);
    expect(reopened.rootGroup.entries.map((e) => e.title), contains('Entrée web'));
  });

  test('un coffre créé hors mode web se relit en mode web', () async {
    const password = 'natif vers web';
    const config = VaultConfig(kdfMemoryKiB: 16 * 1024);

    final created = await VaultFile.create(password, config: config);
    created.rootGroup.createEntry().title = 'Entrée native';
    final bytes = await created.save();

    KdbxFormat.dartWebWorkaround = true;
    final reopened = await VaultFile.open(Uint8List.fromList(bytes), password);
    expect(
      reopened.rootGroup.entries.map((e) => e.title),
      contains('Entrée native'),
    );
  });

  test('l\'OTP (compteur 64 bits) n\'utilise plus d\'accesseur web interdit', () {
    // `totpCode` écrivait le compteur avec `ByteData.setUint64` — interdit sous
    // `dart2js` : l'OTP était inutilisable sur le web. Le vecteur de référence
    // RFC 6238 doit sortir quel que soit le mode kdbx.
    final key = Uint8List.fromList('12345678901234567890'.codeUnits);
    final codes = <String>{};
    for (final web in [false, true]) {
      KdbxFormat.dartWebWorkaround = web;
      codes.add(totpCode(key, 1, digits: 8));
    }
    expect(codes, hasLength(1));
    expect(codes.single, '94287082'); // RFC 6238, annexe B (T=59 s ⇔ C=1)
  });
}
