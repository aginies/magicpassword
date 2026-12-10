import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import 'package:magicpassword/state/vault_controller.dart';
import 'package:magicpassword/ui/csv_export.dart';
import 'package:magicpassword/ui/csv_import.dart';
import 'package:magicpassword/ui/import_screen.dart';

import 'support/fast_config.dart';
import 'support/temp_dir.dart';
import 'support/pump.dart';

const _chromeCsv =
    'name,url,username,password,note\r\n'
    'GitHub,https://github.com,alice,S3cr3t!,compte perso\r\n'
    'Fresh,fresh.io,carol,pw,\r\n'
    'Passkey,https://example.com,alice,,\r\n';

/// CSV import/export tests: decoding, file writing, the import screen (summary,
/// selection, write into the vault) and the vault export.
void main() {
  group('decodeCsv', () {
    test('nominal UTF-8', () {
      expect(decodeCsv(Uint8List.fromList(utf8.encode('Été'))), 'Été');
    });

    test('latin-1 fallback when UTF-8 fails', () {
      // 0xE9 = "é" in latin-1, an invalid UTF-8 sequence.
      expect(decodeCsv(Uint8List.fromList([0xE9, 0x74, 0xE9])), 'été');
    });
  });

  group('writeCsvFile', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('magicpassword-export');
    });

    tearDown(() async {
      await deleteTempDir(tempDir);
    });

    test('writes the CSV to the chosen location, as UTF-8', () async {
      final target = p.join(tempDir.path, 'out.csv');
      final path = await writeCsvFile(
        'name,url\nÉté,https://example.com\n',
        saveLocation: (name) async => target,
      );
      expect(path, target);
      final file = File(target);
      expect(file.existsSync(), isTrue);
      expect(file.readAsStringSync(), contains('Été'));
    });

    test('cancelled → null, no file', () async {
      final path = await writeCsvFile('x', saveLocation: (name) async => null);
      expect(path, isNull);
    });

    test('suggested name carries a timestamp', () async {
      String? suggested;
      await writeCsvFile(
        'x',
        now: DateTime.utc(2026, 12, 1),
        saveLocation: (name) async {
          suggested = name;
          return p.join(tempDir.path, name);
        },
      );
      expect(suggested, 'magicpassword-2026-12-01.csv');
    });
  });

  group('ImportScreen', () {
    late VaultController vault;
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('magicpassword-import');
      final file = File(p.join(tempDir.path, 'test.mpvault'));
      final created = await VaultFile.create('master', config: fastConfig);
      await file.writeAsBytes(await created.save(), flush: true);
      vault = VaultController(vaultPath: file.path);
      await vault.unlock('master');
    });

    tearDown(() async {
      await deleteTempDir(tempDir);
    });

    Widget screen({
      String content = _chromeCsv,
      String name = 'passwords.csv',
    }) {
      return ChangeNotifierProvider<VaultController>.value(
        value: vault,
        child: testApp(
          ImportScreen(
            picker: () async => CsvFile(name: name, content: content),
          ),
        ),
      );
    }

    /// Picks the fake file and lets the screen move to the preview.
    ///
    /// No `pumpAndSettle`: the progress indicator is an endless animation, and
    /// the vault reads/writes are real I/O (to be advanced through
    /// [WidgetTester.runAsync]).
    Future<void> chooseFile(WidgetTester tester) async {
      await tester.tap(find.text('Choisir un fichier CSV…'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
    }

    testWidgets('summary: additions, duplicates, skipped', (tester) async {
      // Entry already present with the same password → duplicate.
      await tester.runAsync(() async {
        await vault.importEntries(const [
          ImportedEntry(
            title: 'GitHub',
            url: 'https://github.com',
            username: 'alice',
            password: 'S3cr3t!',
          ),
        ]);
      });

      await tester.pumpWidget(screen());
      await chooseFile(tester);

      // 3 rows: 1 duplicate (GitHub), 1 addition (Fresh), 1 skipped (passkey).
      expect(find.textContaining('passwords.csv'), findsOneWidget);
      expect(find.text('1 à ajouter'), findsOneWidget);
      expect(find.text('1 doublon'), findsOneWidget);
      expect(find.text('1 ignorée'), findsOneWidget);
    });

    testWidgets('imports the checked rows into the requested group', (
      tester,
    ) async {
      await tester.pumpWidget(screen());
      await chooseFile(tester);

      // The group field is pre-filled ("Import navigateur YYYY-MM-DD").
      final groupField = tester.widget<TextField>(find.byType(TextField));
      expect(groupField.controller!.text, contains('Import navigateur'));

      await tester.tap(find.text('Importer 2'));
      // Real vault save: let the I/O complete.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 500)),
      );
      await tester.pump();

      final groups = vault.allEntries.map((e) => e.group?.name).toSet();
      expect(groups, contains('Import navigateur ${_today()}'));
      final github = vault.allEntries.firstWhere(
        (e) => e.url.contains('github'),
      );
      expect(github.password, 'S3cr3t!');
      expect(github.username, 'alice');
      expect(github.tags, 'import');
      expect(github.entryType, EntryType.web.name);
      // The URL without a scheme was normalised.
      final fresh = vault.allEntries.firstWhere((e) => e.title == 'Fresh');
      expect(fresh.url, 'https://fresh.io');
      expect(vault.allEntries, hasLength(2));
    });

    testWidgets('detects the type of the imported entries', (tester) async {
      const csv =
          'name,url,username,password,note\r\n'
          'Web,https://github.com,alice,S3cr3t!,\r\n'
          'VPS,ssh://deploy@192.168.1.10,deploy,P@ss,serveur\r\n'
          'Postgres,postgres://app@db.internal:5432/shop,app,P@ss,\r\n'
          'Carte,https://www.mabank.com,alice,P@ss,"cardName: Alice\ncardNumber: 4111 1111 1111 1111"\r\n'
          'Identité,https://www.ameli.fr,alice,P@ss,"fullName: Alice Martin\ncity: Paris"\r\n'
          'Compte,https://www.autrebanque.fr,alice,P@ss,type: bankAccount\r\n'
          'App,android://com.example.app,alice,P@ss,\r\n';
      await tester.pumpWidget(screen(content: csv));
      await chooseFile(tester);

      await tester.tap(find.text('Importer 7'));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 500)),
      );
      await tester.pump();

      Entry byTitle(String t) =>
          vault.allEntries.firstWhere((e) => e.title == t);
      expect(byTitle('Web').entryType, EntryType.web.name);
      expect(byTitle('VPS').entryType, EntryType.server.name);
      expect(byTitle('Postgres').entryType, EntryType.database.name);
      expect(byTitle('Carte').entryType, EntryType.card.name);
      expect(byTitle('Identité').entryType, EntryType.identity.name);
      expect(byTitle('Compte').entryType, EntryType.bankAccount.name);
      expect(byTitle('App').entryType, EntryType.other.name);
      // The type: row is consumed, not kept in the note.
      expect(byTitle('Compte').notes, isEmpty);
    });

    testWidgets('unreadable file: error message, no import', (tester) async {
      await tester.pumpWidget(screen(content: 'nope\n'));
      await chooseFile(tester);

      expect(find.textContaining('Fichier illisible'), findsOneWidget);
      // Still on step 1: no import button.
      expect(find.text('Choisir un fichier CSV…'), findsOneWidget);
      expect(vault.allEntries, isEmpty);
    });

    testWidgets('conflicts unchecked by default', (tester) async {
      await tester.runAsync(() async {
        await vault.importEntries(const [
          ImportedEntry(
            title: 'GitHub',
            url: 'https://github.com',
            username: 'alice',
            password: 'ancien',
          ),
        ]);
      });
      const csv =
          'name,url,username,password,note\r\n'
          'GitHub,https://github.com,alice,nouveau,\r\n';
      await tester.pumpWidget(screen(content: csv));
      await chooseFile(tester);

      expect(find.text('1 conflit'), findsOneWidget);
      expect(find.text('0 sélectionnées'), findsOneWidget);

      // Checked by hand → becomes an addition (the vault keeps its password).
      await tester.tap(find.byType(CheckboxListTile));
      await tester.pump();
      expect(find.text('1 sélectionnée'), findsOneWidget);
      expect(find.text('Importer 1'), findsOneWidget);
    });
  });

  group('vault export', () {
    late Directory tempDir;
    late VaultController vault;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('magicpassword-exp');
      final file = File(p.join(tempDir.path, 'test.mpvault'));
      final created = await VaultFile.create('master', config: fastConfig);
      await file.writeAsBytes(await created.save(), flush: true);
      vault = VaultController(vaultPath: file.path);
      await vault.unlock('master');
    });

    tearDown(() async {
      await deleteTempDir(tempDir);
    });

    test('exports ALL entries: root, group, without password', () async {
      await vault.importEntries(const [
        ImportedEntry(
          title: 'GitHub',
          url: 'https://github.com',
          username: 'alice',
          password: 'S3cr3t!',
          notes: 'note',
        ),
      ]);
      // Entry inside a group → must come out too.
      await vault.importEntries(const [
        ImportedEntry(
          title: 'Fresh',
          url: 'https://fresh.io',
          username: 'carol',
          password: 'pw',
        ),
      ], groupName: 'Boulot');
      // Entry without a password (card) → exported anyway, the fields go into
      // the note column.
      await vault.addEntry(
        EntryDraft.fromFields({
          EntryField.title: 'CB',
          EntryField.entryType: EntryType.card.name,
          EntryField.cardNumber: '4111111111111111',
          EntryField.cardExpirationDate: '12/29',
        }),
      );

      final csv = vault.exportCsv();
      expect(csv.split('\n').first, 'name,url,username,password,note');
      // 3 entries → 3 records (counting is done by the parser: a multiline
      // note spans several physical lines of the file).
      expect(csv, contains('GitHub'));
      expect(csv, contains('Fresh'));
      expect(csv, contains('CB'));
      expect(csv, contains('cardNumber: 4111111111111111'));

      // The CSV reads back: 3 records, all usable — the card has no password
      // but its note (`cardNumber: …`) is now enough to keep it.
      final back = parsePasswordCsv(csv);
      expect(back.total, 3);
      expect(back.entries, hasLength(3));
      expect(back.skipped, 0);
      expect(
        back.entries.firstWhere((e) => e.title == 'GitHub').password,
        'S3cr3t!',
      );
    });

    test('does not export the recycle bin', () async {
      await vault.importEntries(const [
        ImportedEntry(
          title: 'Supprimée',
          url: 'https://gone.example',
          username: 'alice',
          password: 'pw',
        ),
        ImportedEntry(
          title: 'Gardée',
          url: 'https://kept.example',
          username: 'alice',
          password: 'pw',
        ),
      ]);
      final gone = vault.allEntries.firstWhere((e) => e.title == 'Supprimée');
      await vault.deleteEntry(gone);

      final csv = vault.exportCsv();
      expect(csv, contains('Gardée'));
      expect(csv, isNot(contains('Supprimée')));
    });

    test('reports OTP and custom fields in the note', () async {
      await vault.addEntry(
        EntryDraft.fromFields({
          EntryField.title: 'Totp',
          EntryField.url: 'https://totp.example',
          EntryField.username: 'alice',
          EntryField.password: 'pw',
          EntryField.otpAuth: 'otpauth://totp/x?secret=ABC',
        })..customFields = {'série': '42'},
      );
      final csv = vault.exportCsv();
      expect(csv, contains('otpauth: otpauth://totp/x?secret=ABC'));
      expect(csv, contains('série: 42'));
    });
  });
  group('passkey (CSV import/export)', () {
    late Directory tempDir;
    late VaultController vault;

    const pem =
        '-----BEGIN PRIVATE KEY-----\n'
        'MIIEvQIBADANBgkqhkiG9w0BAQEFAASCBKcwggSjAgEAAoIBAQC7\n'
        '-----END PRIVATE KEY-----';

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('magicpassword-pk');
      final file = File(p.join(tempDir.path, 'test.mpvault'));
      final created = await VaultFile.create('master', config: fastConfig);
      await file.writeAsBytes(await created.save(), flush: true);
      vault = VaultController(vaultPath: file.path);
      await vault.unlock('master');
    });

    tearDown(() async {
      await deleteTempDir(tempDir);
    });

    test('importing a passkey row sets the KPEX attributes', () async {
      final csv =
          'name,url,username,password,note\r\n'
          'Example,https://example.com,alice,,"passkeyRelyingParty: example.com\n'
          'passkeyUsername: alice@example.com\n'
          'passkeyCredentialId: Y3JlZC1pZA\n'
          'passkeyUserHandle: dXNlci1oYW5kbGU\n'
          'passkeyPrivateKeyPem: ${base64Encode(utf8.encode(pem))}"\r\n';
      final parsed = parsePasswordCsv(csv);
      await vault.importEntries(parsed.entries);

      final e = vault.allEntries.single;
      expect(e.hasPasskey, isTrue);
      expect(e.passkeyRelyingParty, 'example.com');
      expect(e.passkeyCredentialId, 'Y3JlZC1pZA');
      expect(e.passkeyPrivateKeyPem, pem);
      // The attributes do not leak into the custom fields.
      expect(e.customFields, isEmpty);
    });

    test(
      'export withholds the passkey but keeps the entry (2026-12-10)',
      () async {
        await vault.importEntries([
          ImportedEntry(
            title: 'Example',
            url: 'https://example.com',
            username: 'alice',
            password: 's3cr3t!',
            passkeyRelyingParty: 'example.com',
            passkeyUsername: 'alice@example.com',
            passkeyCredentialId: 'Y3JlZC1pZA',
            passkeyUserHandle: 'dXNlci1oYW5kbGU',
            passkeyPrivateKeyPem: pem,
          ),
        ]);

        final csv = vault.exportCsv();

        // No credential material leaves the vault: neither the PEM, nor its
        // base64 form (which is an encoding, not protection), nor the
        // identifiers that go with it.
        expect(csv, isNot(contains('BEGIN PRIVATE KEY')));
        expect(csv, isNot(contains(base64Encode(utf8.encode(pem)))));
        expect(csv, isNot(contains('Y3JlZC1pZA')));
        expect(csv, isNot(contains('dXNlci1oYW5kbGU')));
        expect(csv, isNot(contains('passkeyRelyingParty')));
        expect(csv, isNot(contains('passkeyPrivateKeyPem')));

        // The row itself is kept: dropping the whole entry would lose its
        // password, which is a worse outcome than withholding the passkey.
        expect(csv, contains('Example'));
        expect(csv, contains('s3cr3t!'));
        // The withholding is announced, so nothing disappears silently.
        expect(csv, contains('passkey: withheld'));
        expect(vault.passkeyEntryCount, 1);

        // Re-importing a fresh vault: the row comes back usable, with no
        // passkey. The marker is an ordinary note line — `passkey` is not one
        // of the keys `extractPasskeyFromNotes` recognises.
        final file2 = File(p.join(tempDir.path, 'test2.mpvault'));
        final created2 = await VaultFile.create('master', config: fastConfig);
        await file2.writeAsBytes(await created2.save(), flush: true);
        final vault2 = VaultController(vaultPath: file2.path);
        await vault2.unlock('master');
        await vault2.importEntries(parsePasswordCsv(csv).entries);

        final e = vault2.allEntries.single;
        expect(e.title, 'Example');
        expect(e.password, 's3cr3t!');
        expect(e.hasPasskey, isFalse);
        expect(e.hasAnyPasskey, isFalse);
        expect(e.notes, contains('passkey: withheld'));
      },
    );

    test('an entry dropped for GnuPG is not counted as a withheld passkey', () async {
      await vault.importEntries([
        ImportedEntry(
          title: 'Both',
          url: 'https://both.example',
          username: 'alice',
          password: 'pw',
          passkeyRelyingParty: 'both.example',
          passkeyCredentialId: 'Y3JlZC1pZA',
          passkeyPrivateKeyPem: pem,
        ),
      ]);
      final e = vault.allEntries.single;
      expect(vault.passkeyEntryCount, 1);
      expect(vault.gnupgEntryCount, 0);

      // Adding GnuPG material takes the entry out of the CSV export entirely.
      // It must then be counted once (as GnuPG), not twice: the dialog would
      // otherwise announce two losses for a single omitted entry.
      e.gnupgPrivateKey = 'secret-key-material';
      expect(vault.gnupgEntryCount, 1);
      expect(vault.passkeyEntryCount, 0);
    });

    test('editing other fields does not erase the passkey', () async {
      await vault.importEntries([
        ImportedEntry(
          title: 'Example',
          url: 'https://example.com',
          username: 'alice',
          password: '',
          passkeyCredentialId: 'Y3JlZC1pZA',
          passkeyPrivateKeyPem: pem,
        ),
      ]);
      final e = vault.allEntries.single;
      expect(e.hasPasskey, isTrue);

      // Simulates an edit through the form: the draft is rebuilt from the
      // entry, one field is changed, the custom fields are resynchronised.
      final draft = EntryDraft.fromEntry(e);
      draft[EntryField.notes] = 'modifié';
      draft.customFields = {'Autre': 'valeur'};
      await vault.updateEntry(e, draft);

      final e2 = vault.allEntries.single;
      expect(e2.hasPasskey, isTrue);
      expect(e2.passkeyCredentialId, 'Y3JlZC1pZA');
      expect(e2.passkeyPrivateKeyPem, pem);
      expect(e2.notes, 'modifié');
      expect(e2.customFields, {'Autre': 'valeur'});
    });
  });
}

String _today() => DateTime.now().toIso8601String().substring(0, 10);
