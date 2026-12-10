import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import 'package:magicpassword/state/vault_controller.dart';
import 'package:magicpassword/ui/kdbx_file.dart';
import 'package:magicpassword/ui/kdbx_import_screen.dart';

import 'support/fast_config.dart';
import 'support/temp_dir.dart';
import 'support/pump.dart';

/// KDBX import/export côté app : export chiffré du coffre (octets MPQ1),
/// import sans perte dans un groupe dédié, et l'écran d'import de bout en
/// bout (choix du fichier → mot de passe → récapitulatif → écriture).
void main() {
  group('writeKdbxFile', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('magicpassword-kdbx');
    });

    tearDown(() async {
      await deleteTempDir(tempDir);
    });

    test('writes the bytes verbatim to the chosen location', () async {
      final target = p.join(tempDir.path, 'out.kdbx');
      final path = await writeKdbxFile(
        Uint8List.fromList([1, 2, 3]),
        saveLocation: (name) async => target,
      );
      expect(path, target);
      expect(File(target).readAsBytesSync(), [1, 2, 3]);
    });

    test('cancelled → null, no file', () async {
      final path = await writeKdbxFile(
        Uint8List(0),
        saveLocation: (name) async => null,
      );
      expect(path, isNull);
    });

    test('suggested name carries a timestamp', () async {
      String? suggested;
      await writeKdbxFile(
        Uint8List(0),
        now: DateTime.utc(2026, 12, 1),
        saveLocation: (name) async {
          suggested = name;
          return p.join(tempDir.path, name);
        },
      );
      // .mpvault (et non .kdbx) : le contenu est l'enveloppe MPQ1 du
      // coffre, pas un KDBX standard que KeePassXC saurait ouvrir.
      expect(suggested, 'magicpassword-2026-12-01.mpvault');
    });
  });

  group('VaultController KDBX roundtrip', () {
    late VaultController vault;
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('magicpassword-kdbx');
      final file = File(p.join(tempDir.path, 'test.mpvault'));
      final created = await VaultFile.create('master', config: fastConfig);
      await file.writeAsBytes(await created.save(), flush: true);
      vault = VaultController(vaultPath: file.path);
      await vault.unlock('master');
    });

    tearDown(() async {
      await deleteTempDir(tempDir);
    });

    test('exportKdbx produces a file that reopens with the same entries',
        () async {
      await vault.addEntry(
        EntryDraft.fromFields({
          EntryField.title: 'GitHub',
          EntryField.url: 'https://github.com',
          EntryField.username: 'alice',
          EntryField.password: 'S3cr3t!',
        })..customFields = {'branch': 'main'},
      );

      final bytes = await vault.exportKdbx();
      // Enveloppe MPQ1 : la signature du coffre, pas un KDBX nu.
      expect(bytes.sublist(0, 4), Envelope.magic);

      final imported = await parseKdbxForImport(bytes, 'master');
      final gh = imported.entries.singleWhere((e) => e.title == 'GitHub');
      expect(gh.password, 'S3cr3t!');
      expect(gh.customFields['branch'], 'main');
    });

    test('importKdbxEntries writes typed fields, custom fields and favorite',
        () async {
      // Amorce : une entrée existante dans le coffre cible.
      await vault.addEntry(
        EntryDraft.fromFields({EntryField.title: 'Existant'}),
      );
      const source = KdbxImportEntry(
        title: 'Card',
        url: '',
        username: '',
        entryType: 'card',
        fields: {
          EntryField.title: 'Card',
          EntryField.entryType: 'card',
          EntryField.cardNumber: '4111111111111111',
          EntryField.cardCVV: '123',
        },
        customFields: {'issuer': 'Visa'},
        isFavorite: true,
      );

      final count = await vault.importKdbxEntries(
        const [source],
        groupName: 'Imported',
      );
      expect(count, 1);

      final entry = vault.allEntries.singleWhere((e) => e.title == 'Card');
      expect(entry.cardNumber, '4111111111111111');
      expect(entry.cardCVV, '123');
      expect(entry.customFields['issuer'], 'Visa');
      expect(entry.isFavorite, isTrue);
      // L'entrée existante est intacte, la nouvelle est à côté.
      expect(vault.allEntries.map((e) => e.title), containsAll(<String>[
        'Existant',
        'Card',
      ]));

      // Et le résultat survit à une sauvegarde/rouverture.
      final bytes = await vault.exportKdbx();
      final reopened = await parseKdbxForImport(bytes, 'master');
      final c = reopened.entries.singleWhere((e) => e.title == 'Card');
      expect(c.fields[EntryField.cardNumber], '4111111111111111');
      expect(c.isFavorite, isTrue);
    });

    test('importKdbxEntries copies attachments', () async {
      final source = KdbxImportEntry(
        title: 'Doc',
        url: '',
        username: '',
        // Le brouillon s'écrit depuis `fields` : le titre y doit être présent
        // (comme dans la photographie produite par parseKdbxForImport).
        fields: const {EntryField.title: 'Doc'},
        attachments: [
          EntryAttachment(name: 'a.txt', bytes: Uint8List.fromList([1, 2])),
        ],
      );
      await vault.importKdbxEntries([source], groupName: 'G');
      final doc = vault.allEntries.singleWhere((e) => e.title == 'Doc');
      expect(doc.attachments.single.name, 'a.txt');
      expect(doc.attachments.single.bytes, <int>[1, 2]);
    });

    test('empty import is a no-op', () async {
      expect(await vault.importKdbxEntries(const []), 0);
    });
  });

  group('KdbxImportScreen', () {
    late VaultController vault;
    late Directory tempDir;
    late Uint8List sourceBytes;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('magicpassword-kdbx');
      final file = File(p.join(tempDir.path, 'test.mpvault'));
      final created = await VaultFile.create('master', config: fastConfig);
      // Source : deux entrées, dont une qui existera déjà dans la cible
      // (GitHub, même mot de passe → doublon).
      final group = created.rootGroup.createGroup('Web');
      group.createEntry()
        ..title = 'GitHub'
        ..url = 'https://github.com'
        ..username = 'alice'
        ..password = 'S3cr3t!';
      group.createEntry()
        ..title = 'Fresh'
        ..url = 'https://fresh.io'
        ..username = 'carol'
        ..password = 'pw';
      await file.writeAsBytes(await created.save(), flush: true);

      // Coffre cible : GitHub déjà présent avec le même mot de passe.
      final targetFile = File(p.join(tempDir.path, 'target.mpvault'));
      final target = await VaultFile.create('master', config: fastConfig);
      target.rootGroup.createEntry()
        ..title = 'GitHub'
        ..url = 'https://github.com'
        ..username = 'alice'
        ..password = 'S3cr3t!';
      await targetFile.writeAsBytes(await target.save(), flush: true);

      vault = VaultController(vaultPath: targetFile.path);
      await vault.unlock('master');
      // Lu ici (hors zone FakeAsync du testWidgets) : dart:io ne se
      // complète que dans runAsync.
      sourceBytes = await File(
        p.join(tempDir.path, 'test.mpvault'),
      ).readAsBytes();
    });

    tearDown(() async {
      await deleteTempDir(tempDir);
    });

    Widget screen(Uint8List bytes) {
      return ChangeNotifierProvider<VaultController>.value(
        value: vault,
        child: testApp(
          KdbxImportScreen(
            picker: () async =>
                KdbxFileBytes(name: 'export.mpvault', bytes: bytes),
          ),
        ),
      );
    }

    testWidgets('pick → password → summary → import adds only the new entry',
        (tester) async {
      await tester.pumpWidget(screen(sourceBytes));
      await tester.tap(find.text('Choisir un fichier KDBX…'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('export.mpvault'), findsOneWidget);

      await tester.enterText(find.byType(TextField).first, 'master');
      await tester.pump();

      await tester.tap(find.text('Lire le fichier'));
      await tester.pump();
      // Lecture du fichier + KDF : I/O réelles, on les laisse se terminer.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 500)),
      );
      await tester.pump();

      // Récapitulatif : 1 nouvelle entrée (Fresh), 1 doublon (GitHub).
      expect(
        find.textContaining('1 nouvelle entrée · 1 doublon · 0 conflit'),
        findsOneWidget,
      );
      expect(find.text('Fresh'), findsOneWidget);
      expect(find.text('GitHub'), findsOneWidget);

      // L'ajout est coché par défaut : on importe.
      await tester.tap(find.text('Importer 1'));
      // Sauvegarde réelle du coffre : on laisse l'I/O se terminer.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 500)),
      );
      await tester.pump();

      expect(vault.allEntries.where((e) => e.title == 'Fresh'), hasLength(1));
      final fresh = vault.allEntries.singleWhere((e) => e.title == 'Fresh');
      expect(fresh.password, 'pw');
    });

    testWidgets('regression: same matchKey and empty matchKey entries all '
        'import distinctly', (tester) async {
      // Création du coffre source + I/O réelles : hors zone FakeAsync
      // (runAsync), comme le setUp des autres tests — sinon le test attend
      // une I/O que le faux horloge ne complétera jamais.
      late Uint8List bytes;
      final targetFile = File(p.join(tempDir.path, 'target2.mpvault'));
      final targetVault = VaultController(vaultPath: targetFile.path);
      await tester.runAsync(() async {
        // Source : deux entrées de MÊME clé hôte+utilisateur (GitHub/alice
        // avec des mots de passe différents) et deux entrées SANS URL ni
        // utilisateur (clé de match vide : GnuPG, clé API…) — collision
        // possible si la sélection repassait par matchKey.
        final source = await VaultFile.create('master', config: fastConfig);
        final g = source.rootGroup.createGroup('Web');
        g.createEntry()
          ..title = 'GitHub work'
          ..url = 'https://github.com'
          ..username = 'alice'
          ..password = 'pw-work';
        g.createEntry()
          ..title = 'GitHub perso'
          ..url = 'https://github.com'
          ..username = 'alice'
          ..password = 'pw-perso';
        source.rootGroup.createEntry()
          ..title = 'GnuPG key'
          ..notes = 'cle de signature';
        source.rootGroup.createEntry()
          ..title = 'API key'
          ..apiKey = 'ak-123';
        final sourceFile = File(p.join(tempDir.path, 'collide.mpvault'));
        await sourceFile.writeAsBytes(await source.save(), flush: true);
        bytes = await sourceFile.readAsBytes();

        // Coffre cible vide : tout est « ajout » et coché par défaut.
        final target = await VaultFile.create('master', config: fastConfig);
        await targetFile.writeAsBytes(await target.save(), flush: true);
        // Déverrouillage (I/O + KDF réelles) : dans runAsync également.
        await targetVault.unlock('master');
      });

      await tester.pumpWidget(
        ChangeNotifierProvider<VaultController>.value(
          value: targetVault,
          child: testApp(
            KdbxImportScreen(
              picker: () async =>
                  KdbxFileBytes(name: 'collide.mpvault', bytes: bytes),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Choisir un fichier KDBX…'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.enterText(find.byType(TextField).first, 'master');
      await tester.pump();
      await tester.tap(find.text('Lire le fichier'));
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 500)),
      );
      await tester.pump();

      // 4 ajouts, tous cochés par défaut.
      await tester.tap(find.text('Importer 4'));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 500)),
      );
      await tester.pump();

      // Les 4 entrées sont écrites, chacune avec SA valeur : ni doublon de
      // la mauvaise entrée, ni entrée perdue (ancienne collision matchKey).
      expect(targetVault.allEntries, hasLength(4));
      expect(
        targetVault.allEntries.singleWhere((e) => e.title == 'GitHub work')
            .password,
        'pw-work',
      );
      expect(
        targetVault.allEntries.singleWhere((e) => e.title == 'GitHub perso')
            .password,
        'pw-perso',
      );
      expect(targetVault.allEntries.singleWhere((e) => e.title == 'GnuPG key')
          .notes, 'cle de signature');
      expect(
        targetVault.allEntries.singleWhere((e) => e.title == 'API key')
            .apiKey,
        'ak-123',
      );
      targetVault.lock();
    });
  });
}