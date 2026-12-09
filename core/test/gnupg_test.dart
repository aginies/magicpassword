import 'package:kdbx/kdbx.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:test/test.dart';

/// Tests du bloc GnuPG : validation structurelle de l'armure
/// ([GnuPGArmor]) et champs typés de [Entry].
///
/// Les blocs armored ci-dessous sont de vrais exports `gpg 2.5` (clé ed25519,
/// sans phrase secrète) — le parseur ne dépend pas de gpg, mais les fixtures
/// restent représentatives de la production.
final _fastConfig = const VaultConfig(kdfMemoryKiB: 16 * 1024);

const _pubArmor = '''
-----BEGIN PGP PUBLIC KEY BLOCK-----

mDMEaxltqBYJKwYBBAHaRw8BAQdAVAFeOHWjkoN6JQOnyw3mk3LP2GVtZILrUDmS
pE7WIvy0KE1hZ2ljUGFzc3dvcmQgVGVzdCA8Zml4dHVyZUBleGFtcGxlLmNvbT6I
rwQTFgoAVxYhBGa7i3fLz4+nJlL0rvkEaZLfUKHaBQJrGW2oGxSAAAAAAAQADm1h
bnUyLDIuNSsxLjEyLDIsMgIbIwULCQgHAgIiAgYVCgkICwIEFgIDAQIeBwIXgAAK
CRD5BGmS31Ch2k+UAQDMURTZRXdDHiygcfvswRSFQtzwPvouaE/sjjGurD7ohQEA
oQuyFStwyCPwDYHB22vxSGcMu71qtl2CQRT/h9OOmwo=
=ukwg
-----END PGP PUBLIC KEY BLOCK-----
''';

const _secArmor = '''
-----BEGIN PGP PRIVATE KEY BLOCK-----

lFgEaxltqBYJKwYBBAHaRw8BAQdAVAFeOHWjkoN6JQOnyw3mk3LP2GVtZILrUDmS
pE7WIvwAAP4tTNctbyJ3UaVdrvq9hMr9DVT47JJwCx5pscQj9saaIRFutChNYWdp
Y1Bhc3N3b3JkIFRlc3QgPGZpeHR1cmVAZXhhbXBsZS5jb20+iK8EExYKAFcWIQRm
u4t3y8+PpyZS9K75BGmS31Ch2gUCaxltqBsUgAAAAAAEAA5tYW51MiwyLjUrMS4x
MiwyLDICGyMFCwkIBwICIgIGFQoJCAsCBBYCAwECHgcCF4AACgkQ+QRpkt9QodpP
lAEAzFEU2UV3Qx4soHH77MEUhULc8D76LmhP7I4xrqw+6IUBAKELshUrcMgj8A2B
wdtr8UhnDLu9arZdgkEU/4fTjpsK
=ce6m
-----END PGP PRIVATE KEY BLOCK-----
''';

void main() {
  group('GnuPGArmor.parse', () {
    test('valid public key block', () {
      final blocks = GnuPGArmor.parse(_pubArmor);
      expect(blocks, hasLength(1));
      expect(blocks.single.kind, GnuPGBlockKind.publicKey);
      // L'armure conservée est valide elle aussi (re-parsable).
      expect(GnuPGArmor.parse(blocks.single.armor).single.armor.trim(),
          blocks.single.armor.trim());
    });

    test('valid private key block', () {
      final blocks = GnuPGArmor.parse(_secArmor);
      expect(blocks.single.kind, GnuPGBlockKind.privateKey);
    });

    test('a gpg keyring export (public + private in one file)', () {
      final blocks = GnuPGArmor.parse('$_pubArmor\n$_secArmor');
      expect(blocks.map((b) => b.kind), [
        GnuPGBlockKind.publicKey,
        GnuPGBlockKind.privateKey,
      ]);
    });

    test('text without any PGP block is rejected', () {
      expect(
        () => GnuPGArmor.parse('just some text\nwith lines'),
        throwsA(
          isA<FormatException>().having((e) => e.message, 'message',
              'gnuPGArmorNoBlock'),
        ),
      );
    });

    test('tampered checksum is rejected', () {
      final tampered = _pubArmor.replaceAll('=ukwg', '=AAAA');
      expect(
        () => GnuPGArmor.parse(tampered),
        throwsA(
          isA<FormatException>().having((e) => e.message, 'message',
              'gnuPGArmorBadChecksum'),
        ),
      );
    });

    test('tampered base64 body is rejected', () {
      // Un caractère du corps remplacé : le base64 reste décodable mais le CRC
      // ne correspond plus (le corps décodé change).
      final tampered = _pubArmor.replaceFirst('mDME', 'mDMF');
      expect(
        () => GnuPGArmor.parse(tampered),
        throwsA(isA<FormatException>()),
      );
    });

    test('invalid base64 is rejected', () {
      final broken = _pubArmor.replaceFirst(
        'mDMEaxltqBYJKwYBBAHaRw8BAQdAVAFeOHWjkoN6JQOnyw3mk3LP2GVtZILrUDmS',
        '!!!!pas du base64!!!!',
      );
      expect(
        () => GnuPGArmor.parse(broken),
        throwsA(
          isA<FormatException>().having((e) => e.message, 'message',
              'gnuPGArmorBadBase64'),
        ),
      );
    });

    test('truncated block (no END) is rejected', () {
      final truncated = _pubArmor.split('\n').take(4).join('\n');
      expect(
        () => GnuPGArmor.parse(truncated),
        throwsA(
          isA<FormatException>().having((e) => e.message, 'message',
              'gnuPGArmorTruncated'),
        ),
      );
    });

    test('signature / message armor is rejected with a clear reason', () {
      expect(
        () => GnuPGArmor.parse(
          '-----BEGIN PGP MESSAGE-----\n\nquWNqxjns6RREAAKC\n\n=abcd\n'
          '-----END PGP MESSAGE-----\n',
        ),
        throwsA(
          isA<FormatException>()
              .having((e) => e.message, 'message', 'gnuPGArmorWrongType:message'),
        ),
      );
    });

    test('armor headers (Comment) are extracted', () {
      final withComment = _pubArmor.replaceFirst(
        '-----BEGIN PGP PUBLIC KEY BLOCK-----\n',
        '-----BEGIN PGP PUBLIC KEY BLOCK-----\nComment: fixture@example.com\n',
      );
      final blocks = GnuPGArmor.parse(withComment);
      expect(blocks.single.comment, 'fixture@example.com');
    });

    test('CRLF line endings are accepted', () {
      final crlf = _pubArmor.replaceAll('\n', '\r\n');
      expect(GnuPGArmor.parse(crlf).single.kind, GnuPGBlockKind.publicKey);
    });
  });

  group('Entry gnupg fields', () {
    test('round-trip through the vault, protected at rest', () async {
      final vault = await VaultFile.create(
        'master password',
        config: _fastConfig,
      );
      final entry = vault.rootGroup.createEntry();
      entry.title = 'Ma clé';
      entry.username = 'fixture@example.com';
      entry.entryType = EntryType.gnupg.toStorage();
      entry.gnupgFingerprint = '66BB8B77CBCF8FA72652F4AEF9046992DF50A1DA';
      entry.gnupgPublicKey = _pubArmor;
      entry.gnupgPrivateKey = _secArmor;
      entry.gnupgPassphrase = 's3cr3t passphrase!';

      final read = vault.entries.single;
      expect(read.gnupgFingerprint,
          '66BB8B77CBCF8FA72652F4AEF9046992DF50A1DA');
      expect(read.gnupgPublicKey.trim(), _pubArmor.trim());
      expect(read.gnupgPrivateKey.trim(), _secArmor.trim());
      expect(read.gnupgPassphrase, 's3cr3t passphrase!');
      expect(read.hasGnupg, isTrue);
      expect(read.resolvedType, EntryType.gnupg);

      // « vide == absent » : vider un champ gnupg le supprime.
      read.gnupgPassphrase = '';
      expect(read.gnupgPassphrase, '');
      expect(read.kdbxEntry.getString(KdbxKey('GnuGPPassphrase')), isNull);
    });

    test('private key and passphrase are ProtectedValue, public key plain',
        () async {
      final vault = await VaultFile.create(
        'master password',
        config: _fastConfig,
      );
      final entry = vault.rootGroup.createEntry();
      entry.gnupgPublicKey = _pubArmor;
      entry.gnupgPrivateKey = _secArmor;
      entry.gnupgPassphrase = 'pw';
      final raw = entry.kdbxEntry;
      expect(
        raw.getString(KdbxKey('GnuPGPublicKey')),
        isA<PlainValue>(),
      );
      expect(
        raw.getString(KdbxKey('GnuPGPrivateKey')),
        isA<ProtectedValue>(),
      );
      expect(
        raw.getString(KdbxKey('GnuGPPassphrase')),
        isA<ProtectedValue>(),
      );
    });

    test('private key and passphrase never reach the search index',
        () async {
      final vault = await VaultFile.create(
        'master password',
        config: _fastConfig,
      );
      final entry = vault.rootGroup.createEntry();
      entry.gnupgPrivateKey = _secArmor;
      entry.gnupgPassphrase = 'trouvedevol';
      entry.gnupgFingerprint = 'AABB';
      final index = entry.searchText;
      expect(index, contains('aabb')); // l'empreinte est indexée
      expect(index, isNot(contains('trouvedevol')));
      expect(index, isNot(contains(_secArmor.trim().substring(38, 78))));
    });

    test('gnupg fields are standard fields, not custom fields', () {
      expect(EntryField.values, containsAll(<EntryField>[
        EntryField.gnupgFingerprint,
        EntryField.gnupgPublicKey,
        EntryField.gnupgPassphrase,
        EntryField.gnupgPrivateKey,
      ]));
      expect(EntryField.gnupgPassphrase.protected, isTrue);
      expect(EntryField.gnupgPrivateKey.protected, isTrue);
      expect(EntryField.gnupgPublicKey.protected, isFalse);
      expect(EntryField.gnupgFingerprint.protected, isFalse);
    });

    test('EntryType.gnupg round-trips through storage', () {
      expect(EntryType.parse('gnupg'), EntryType.gnupg);
      expect(EntryType.gnupg.toStorage(), 'gnupg');
    });
  });
}