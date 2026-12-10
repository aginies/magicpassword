import 'dart:typed_data';

import 'package:kdbx/kdbx.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:test/test.dart';

/// Import/export KDBX : lecture d'un coffre MPQ1 et d'un KDBX standard
/// (export KeePassXC…), photographie des entrées, exclusion de la corbeille,
/// erreur « mot de passe incorrect ».
void main() {
  const password = 'master pw';
  const config = VaultConfig(kdfMemoryKiB: 16 * 1024);

  group('MPQ1 envelope import', () {
    test('snapshots typed fields, custom fields and favorite', () async {
      final vault = await VaultFile.create(password, config: config);
      final group = vault.rootGroup.createGroup('Web');
      final entry = group.createEntry()
        ..title = 'GitHub'
        ..url = 'https://github.com'
        ..username = 'me'
        ..password = 'pw1'
        ..otpAuth = 'otpauth://totp/GitHub:me?secret=JBSWY3DPEHPK3PXP'
        ..setCustomField('branch', 'main');
      entry.isFavorite = true;
      // Carte bancaire : champ typé non couvert par ImportedEntry.
      vault.rootGroup.createEntry()
        ..title = 'Card'
        ..entryType = EntryType.card.toStorage()
        ..cardNumber = '4111111111111111'
        ..cardCVV = '123';
      final bytes = await vault.save();
      vault.lock();

      final imported = await parseKdbxForImport(bytes, password);
      expect(imported.name, 'MagicPassword');
      final gh = imported.entries.firstWhere((e) => e.title == 'GitHub');
      expect(gh.url, 'https://github.com');
      expect(gh.password, 'pw1');
      expect(gh.otpAuth, startsWith('otpauth://'));
      expect(gh.fields[EntryField.otpAuth], gh.otpAuth);
      expect(gh.customFields['branch'], 'main');
      expect(gh.isFavorite, isTrue);

      final c = imported.entries.firstWhere((e) => e.title == 'Card');
      expect(c.fields[EntryField.cardNumber], '4111111111111111');
      expect(c.fields[EntryField.cardCVV], '123');
      expect(c.entryType, 'card');
    });

    test('attachments are photographed (not lost on import)', () async {
      final vault = await VaultFile.create(password, config: config);
      final entry = vault.rootGroup.createEntry()..title = 'Doc';
      entry.setAttachment('rapport.txt', Uint8List.fromList([1, 2, 3]));
      final bytes = await vault.save();
      vault.lock();

      final imported = await parseKdbxForImport(bytes, password);
      final doc = imported.entries.singleWhere((e) => e.title == 'Doc');
      expect(doc.attachments, hasLength(1));
      expect(doc.attachments.single.name, 'rapport.txt');
      expect(doc.attachments.single.bytes, <int>[1, 2, 3]);
    });

    test('trash entries are excluded', () async {
      final vault = await VaultFile.create(password, config: config);
      vault.rootGroup.createEntry()
        ..title = 'kept'
        ..password = 'a';
      final doomed = vault.rootGroup.createEntry()
        ..title = 'doomed'
        ..password = 'b';
      // Suppression classique : passe par la corbeille KDBX4.
      vault.rootGroup.removeEntry(doomed);
      final bytes = await vault.save();
      vault.lock();

      final imported = await parseKdbxForImport(bytes, password);
      expect(imported.entries.map((e) => e.title), ['kept']);
    });

    test('wrong password raises KdbxImportException(wrongPassword)',
        () async {
      final vault = await VaultFile.create(password, config: config);
      final bytes = await vault.save();
      vault.lock();

      await expectLater(
        () => parseKdbxForImport(bytes, 'nope'),
        throwsA(
          isA<KdbxImportException>().having((e) => e.wrongPassword, 'wrongPassword', isTrue),
        ),
      );
    });
  });

  group('standard KDBX import (KeePassXC-style)', () {
    // Écrit un KDBX standard via le chemin tiers documenté (KdbxFormat +
    // PasswordCredentials) : c'est ce que produit KeePassXC.
    Future<Uint8List> writeStandardKdbx(String password) async {
      final file = KdbxFormat().create(
        Credentials(ProtectedValue.fromString(password)),
        'Exported',
      );
      final root = file.body.rootGroup;
      final entry = KdbxEntry.create(file, root)
        ..setString(
          KdbxKeyCommon.TITLE,
          PlainValue('KeePass entry'),
        )
        ..setString(
          KdbxKeyCommon.URL,
          PlainValue('https://example.org'),
        )
        ..setString(
          KdbxKeyCommon.USER_NAME,
          PlainValue('user'),
        )
        ..setString(
          KdbxKeyCommon.PASSWORD,
          ProtectedValue.fromString('secret'),
        )
        ..setString(KdbxKey('Notes'), PlainValue('hello'));
      root.addEntry(entry);
      return file.save();
    }

    test('reads entries with protected values decrypted', () async {
      final bytes = await writeStandardKdbx('kdbx pw');
      final imported = await parseKdbxForImport(bytes, 'kdbx pw');
      expect(imported.name, 'Exported');
      expect(imported.entries, hasLength(1));
      final e = imported.entries.single;
      expect(e.title, 'KeePass entry');
      expect(e.url, 'https://example.org');
      expect(e.username, 'user');
      expect(e.password, 'secret');
      expect(e.notes, 'hello');
      expect(e.toImportedEntry().matchKey, isNotEmpty);
    });

    test('wrong password is reported as wrongPassword', () async {
      final bytes = await writeStandardKdbx('kdbx pw');
      await expectLater(
        () => parseKdbxForImport(bytes, 'bad'),
        throwsA(
          isA<KdbxImportException>()
              .having((e) => e.wrongPassword, 'wrongPassword', isTrue),
        ),
      );
    });

    test("KeePassXC favorite ('True') is detected and not a stray custom field",
        () async {
      // KeePass/KeePassXC stockent Favorite='True' (majuscule) ; le coffre
      // MPQ1 utilise 'true'. Les deux doivent détecter le favori, et la clé
      // ne doit pas fuir dans customFields (sinon EntryDraft.applyTo
      // réécrit 'Favorite=True' par-dessus le flag).
      Future<Uint8List> writeWithFavorite(String favoriteValue) async {
        final file = KdbxFormat().create(
          Credentials(ProtectedValue.fromString('kdbx pw')),
          'Exported',
        );
        final root = file.body.rootGroup;
        final entry = KdbxEntry.create(file, root)
          ..setString(KdbxKeyCommon.TITLE, PlainValue('Fav'))
          ..setString(KdbxKey('Favorite'), PlainValue(favoriteValue));
        root.addEntry(entry);
        return file.save();
      }

      for (final value in ['True', 'true']) {
        final bytes = await writeWithFavorite(value);
        final imported = await parseKdbxForImport(bytes, 'kdbx pw');
        final e = imported.entries.single;
        expect(e.title, 'Fav', reason: 'Favorite=$value');
        expect(e.isFavorite, isTrue, reason: 'Favorite=$value non détecté');
        expect(
          e.customFields.keys.map((k) => k.toLowerCase()),
          isNot(contains('favorite')),
          reason: 'Favorite=$value fuit dans customFields',
        );
      }
    });

    test('garbage bytes raise a non-password KdbxImportException',
        () async {
      await expectLater(
        () => parseKdbxForImport(Uint8List.fromList([1, 2, 3]), 'x'),
        throwsA(
          isA<KdbxImportException>()
              .having((e) => e.wrongPassword, 'wrongPassword', isFalse),
        ),
      );
    });
  });

  group('plan integration', () {
    test('imported entries classify against existing vault entries',
        () async {
      final vault = await VaultFile.create(password, config: config);
      vault.rootGroup.createEntry()
        ..title = 'GitHub'
        ..url = 'https://github.com'
        ..username = 'me'
        ..password = 'pw1';
      final sourceBytes = await vault.save();
      final existing = vault.entries;
      vault.lock();

      final imported = await parseKdbxForImport(sourceBytes, password);
      final plan = planImport(
        existing: existing,
        incoming: imported.entries.map((e) => e.toImportedEntry()),
      );
      // Même hôte + utilisateur + mot de passe : doublon, pas conflit.
      expect(plan.duplicateCount, greaterThanOrEqualTo(1));
      expect(plan.conflictCount, 0);
    });
  });
}