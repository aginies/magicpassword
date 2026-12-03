import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import 'package:magicpassword/l10n/app_localizations.dart';
import 'package:magicpassword/l10n/delegates.dart';
import 'package:magicpassword/state/vault_controller.dart';
import 'package:magicpassword/ui/csv_export.dart';
import 'package:magicpassword/ui/csv_import.dart';
import 'package:magicpassword/ui/import_screen.dart';

/// Tests de l'import/export CSV : décodage, écriture du fichier, écran
/// d'import (récapitulatif, sélection, écriture dans le coffre) et export du
/// coffre.
///
/// KDF allégé pour des tests rapides (logique identique au défaut).
final _fastConfig = const VaultConfig(kdfMemoryKiB: 16 * 1024);

const _chromeCsv = 'name,url,username,password,note\r\n'
    'GitHub,https://github.com,alice,S3cr3t!,compte perso\r\n'
    'Fresh,fresh.io,carol,pw,\r\n'
    'Passkey,https://example.com,alice,,\r\n';

Widget _app(Widget home) {
  return MaterialApp(
    localizationsDelegates: appLocalizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    locale: const Locale('fr'),
    home: home,
  );
}

void main() {
  group('decodeCsv', () {
    test('UTF-8 nominal', () {
      expect(decodeCsv(Uint8List.fromList(utf8.encode('Été'))), 'Été');
    });

    test('repli latin-1 quand l’UTF-8 échoue', () {
      // 0xE9 = « é » en latin-1, séquence UTF-8 invalide.
      expect(decodeCsv(Uint8List.fromList([0xE9, 0x74, 0xE9])), 'été');
    });
  });

  group('writeCsvFile', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('magicpassword-export');
    });

    tearDown(() async {
      await tempDir.delete(recursive: true);
    });

    test('écrit le CSV à l’emplacement choisi, en UTF-8', () async {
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

    test('annulation → null, aucun fichier', () async {
      final path = await writeCsvFile(
        'x',
        saveLocation: (name) async => null,
      );
      expect(path, isNull);
    });

    test('nom suggéré horodaté', () async {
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
      final created = await VaultFile.create('master', config: _fastConfig);
      await file.writeAsBytes(await created.save(), flush: true);
      vault = VaultController(vaultPath: file.path);
      await vault.unlock('master');
    });

    tearDown(() async {
      await tempDir.delete(recursive: true);
    });

    Widget screen({
      String content = _chromeCsv,
      String name = 'passwords.csv',
    }) {
      return ChangeNotifierProvider<VaultController>.value(
        value: vault,
        child: _app(
          ImportScreen(
            picker: () async => CsvFile(name: name, content: content),
          ),
        ),
      );
    }

    /// Choisit le fichier factice et laisse l'écran passer à l'aperçu.
    ///
    /// Pas de `pumpAndSettle` : l'indicateur d'activité est une animation
    /// infinie, et les lectures/écritures du coffre sont de vraies E/S (à
    /// laisser progresser via [WidgetTester.runAsync]).
    Future<void> chooseFile(WidgetTester tester) async {
      await tester.tap(find.text('Choisir un fichier CSV…'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
    }

    testWidgets('récapitulatif : ajouts, doublons, ignorées', (tester) async {
      // Entrée déjà présente avec le même mot de passe → doublon.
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

      // 3 lignes : 1 doublon (GitHub), 1 ajout (Fresh), 1 ignorée (passkey).
      expect(find.textContaining('passwords.csv'), findsOneWidget);
      expect(find.text('1 à ajouter'), findsOneWidget);
      expect(find.text('1 doublon'), findsOneWidget);
      expect(find.text('1 ignorée'), findsOneWidget);
    });

    testWidgets('importe les lignes cochées dans le groupe demandé', (
      tester,
    ) async {
      await tester.pumpWidget(screen());
      await chooseFile(tester);

      // Le champ groupe est prérempli (« Import navigateur AAAA-MM-JJ »).
      final groupField = tester.widget<TextField>(find.byType(TextField));
      expect(groupField.controller!.text, contains('Import navigateur'));

      await tester.tap(find.text('Importer 2'));
      // Vraie sauvegarde du coffre : laisser les E/S se terminer.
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
      // L'URL sans schéma a été normalisée.
      final fresh = vault.allEntries.firstWhere((e) => e.title == 'Fresh');
      expect(fresh.url, 'https://fresh.io');
      expect(vault.allEntries, hasLength(2));
    });

    testWidgets('détecte le type des entrées importées', (tester) async {
      const csv = 'name,url,username,password,note\r\n'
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
      // La ligne type: est consommée, pas conservée dans la note.
      expect(byTitle('Compte').notes, isEmpty);
    });

    testWidgets('fichier illisible : message d’erreur, pas d’import', (
      tester,
    ) async {
      await tester.pumpWidget(screen(content: 'nope\n'));
      await chooseFile(tester);

      expect(find.textContaining('Fichier illisible'), findsOneWidget);
      // Toujours sur l'étape 1 : aucun bouton d'import.
      expect(find.text('Choisir un fichier CSV…'), findsOneWidget);
      expect(vault.allEntries, isEmpty);
    });

    testWidgets('conflit décoché par défaut', (tester) async {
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
      const csv = 'name,url,username,password,note\r\n'
          'GitHub,https://github.com,alice,nouveau,\r\n';
      await tester.pumpWidget(screen(content: csv));
      await chooseFile(tester);

      expect(find.text('1 conflit'), findsOneWidget);
      expect(find.text('0 sélectionnées'), findsOneWidget);

      // Coché à la main → devient un ajout (le coffre garde son mot de passe).
      await tester.tap(find.byType(CheckboxListTile));
      await tester.pump();
      expect(find.text('1 sélectionnée'), findsOneWidget);
      expect(find.text('Importer 1'), findsOneWidget);
    });
  });

  group('export du coffre', () {
    late Directory tempDir;
    late VaultController vault;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('magicpassword-exp');
      final file = File(p.join(tempDir.path, 'test.mpvault'));
      final created = await VaultFile.create('master', config: _fastConfig);
      await file.writeAsBytes(await created.save(), flush: true);
      vault = VaultController(vaultPath: file.path);
      await vault.unlock('master');
    });

    tearDown(() async {
      await tempDir.delete(recursive: true);
    });

    test('exporte TOUTES les entrées : racine, groupe, sans mot de passe',
        () async {
      await vault.importEntries(const [
        ImportedEntry(
          title: 'GitHub',
          url: 'https://github.com',
          username: 'alice',
          password: 'S3cr3t!',
          notes: 'note',
        ),
      ]);
      // Entrée dans un groupe → doit sortir aussi.
      await vault.importEntries(const [
        ImportedEntry(
          title: 'Fresh',
          url: 'https://fresh.io',
          username: 'carol',
          password: 'pw',
        ),
      ], groupName: 'Boulot');
      // Entrée sans mot de passe (carte) → exportée quand même, champs dans la
      // colonne note.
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
      // 3 entrées → 3 enregistrements (le compte se fait au parseur : une note
      // multiligne tient sur plusieurs lignes physiques du fichier).
      expect(csv, contains('GitHub'));
      expect(csv, contains('Fresh'));
      expect(csv, contains('CB'));
      expect(csv, contains('cardNumber: 4111111111111111'));

      // Le CSV se relit : 3 enregistrements, tous exploitables — la carte n'a
      // pas de mot de passe mais sa note (`cardNumber: …`) suffit désormais à
      // la conserver.
      final back = parsePasswordCsv(csv);
      expect(back.total, 3);
      expect(back.entries, hasLength(3));
      expect(back.skipped, 0);
      expect(back.entries.firstWhere((e) => e.title == 'GitHub').password,
          'S3cr3t!');
    });

    test('n’exporte pas la corbeille', () async {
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
      final gone =
          vault.allEntries.firstWhere((e) => e.title == 'Supprimée');
      await vault.deleteEntry(gone);

      final csv = vault.exportCsv();
      expect(csv, contains('Gardée'));
      expect(csv, isNot(contains('Supprimée')));
    });

    test('reporter OTP et champs personnalisés dans la note', () async {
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
  group('passkey (import/export CSV)', () {
    late Directory tempDir;
    late VaultController vault;

    const pem = '-----BEGIN PRIVATE KEY-----\n'
        'MIIEvQIBADANBgkqhkiG9w0BAQEFAASCBKcwggSjAgEAAoIBAQC7\n'
        '-----END PRIVATE KEY-----';

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('magicpassword-pk');
      final file = File(p.join(tempDir.path, 'test.mpvault'));
      final created = await VaultFile.create('master', config: _fastConfig);
      await file.writeAsBytes(await created.save(), flush: true);
      vault = VaultController(vaultPath: file.path);
      await vault.unlock('master');
    });

    tearDown(() async {
      await tempDir.delete(recursive: true);
    });

    test('l’import d’une ligne passkey pose les attributs KPEX', () async {
      final csv = 'name,url,username,password,note\r\n'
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
      // Les attributs ne fuient pas dans les champs personnalisés.
      expect(e.customFields, isEmpty);
    });

    test('l’export reporte les attributs dans la note, l’aller-retour les restaure',
        () async {
      await vault.importEntries([
        ImportedEntry(
          title: 'Example',
          url: 'https://example.com',
          username: 'alice',
          password: '',
          passkeyRelyingParty: 'example.com',
          passkeyUsername: 'alice@example.com',
          passkeyCredentialId: 'Y3JlZC1pZA',
          passkeyUserHandle: 'dXNlci1oYW5kbGU',
          passkeyPrivateKeyPem: pem,
        ),
      ]);

      final csv = vault.exportCsv();
      expect(csv, contains('passkeyRelyingParty: example.com'));
      expect(
        csv,
        contains('passkeyPrivateKeyPem: ${base64Encode(utf8.encode(pem))}'),
      );

      // Re-import dans un coffre neuf : les attributs survivent.
      final file2 = File(p.join(tempDir.path, 'test2.mpvault'));
      final created2 = await VaultFile.create('master', config: _fastConfig);
      await file2.writeAsBytes(await created2.save(), flush: true);
      final vault2 = VaultController(vaultPath: file2.path);
      await vault2.unlock('master');
      await vault2.importEntries(parsePasswordCsv(csv).entries);

      final e = vault2.allEntries.single;
      expect(e.hasPasskey, isTrue);
      expect(e.passkeyRelyingParty, 'example.com');
      expect(e.passkeyCredentialId, 'Y3JlZC1pZA');
      expect(e.passkeyUserHandle, 'dXNlci1oYW5kbGU');
      expect(e.passkeyPrivateKeyPem, pem);
    });

    test('éditer d’autres champs n’efface pas le passkey', () async {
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

      // Simulation d'une édition via le formulaire : le draft est reconstruit
      // depuis l'entrée, un champ est modifié, les champs personnalisés sont
      // resynchronisés.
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
