import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import 'package:magicpassword/state/vault_controller.dart';
import 'package:magicpassword/ui/entry_detail_screen.dart';
import 'package:magicpassword/ui/entry_edit_screen.dart';
import 'package:magicpassword/ui/widgets/strength_meter.dart';

import 'support/fast_config.dart';
import 'support/temp_dir.dart';
import 'support/pump.dart';

/// UI GnuPG : le formulaire affiche la section « Clé GnuPG » (import fichier,
/// clé publique, clé privée, phrase secrète masquée) et masque les champs de
/// connexion ; l'écran de détail affiche l'empreinte et le matériel armored.
///
/// Les allers-retours coffre (addEntry/updateEntry → disque) sont des tests
/// simples : sous `testWidgets`, la zone FakeAsync bloque toute écriture
/// fichier réelle (voir `flutter_test_config.dart` pour le même piège côté
/// isolate).
void main() {
  const pubArmor =
      '-----BEGIN PGP PUBLIC KEY BLOCK-----\n\nmDMEaxltqBYJKwYBBAHaRw8BAQdAVAFe\n=ukwg\n'
      '-----END PGP PUBLIC KEY BLOCK-----\n';

  late Directory tempDir;
  late String vaultPath;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('mp-gnupg-ui');
    vaultPath = p.join(tempDir.path, 'vault.mpvault');
    final vault = await VaultFile.create('master', config: fastConfig);
    await File(vaultPath).writeAsBytes(await vault.save(), flush: true);
  });

  tearDown(() async => deleteTempDir(tempDir));

  Future<VaultController> openVault() async {
    final ctrl = VaultController(vaultPath: vaultPath);
    await ctrl.unlock('master');
    return ctrl;
  }

  group('gnupg vault round trip', () {
    test('create → save → edit keeps the armored material', () async {
      final vault = await openVault();
      final draft = EntryDraft.fromFields({
        EntryField.title: 'Clé GnuPG',
        EntryField.entryType: EntryType.gnupg.name,
        EntryField.username: 'fixture@example.com',
        EntryField.gnupgFingerprint: 'E6BC8B77CBAF87',
        EntryField.gnupgPublicKey: pubArmor,
        EntryField.gnupgPassphrase: 'phrase secrète',
      });
      await vault.addEntry(draft);

      // The saved entry carries the material.
      final saved = vault.allEntries.single;
      expect(saved.hasGnupg, isTrue);
      expect(saved.gnupgFingerprint, 'E6BC8B77CBAF87');
      expect(saved.gnupgPublicKey, pubArmor);
      expect(saved.gnupgPassphrase, 'phrase secrète');

      // Reopen through the form's draft: the draft is rebuilt from the
      // entry, one field is changed, the armored block must survive.
      final draft2 = EntryDraft.fromEntry(saved)
        ..[EntryField.gnupgFingerprint] = 'NOUVELLE_EMPREINTE';
      await vault.updateEntry(saved, draft2);
      final e3 = vault.allEntries.single;
      expect(e3.gnupgFingerprint, 'NOUVELLE_EMPREINTE');
      expect(e3.gnupgPublicKey, pubArmor);
      expect(e3.gnupgPassphrase, 'phrase secrète');
    });
  });

  group('EntryEditScreen — gnupg', () {
    testWidgets('type gnupg: GnuPG section shown, login fields hidden', (
      tester,
    ) async {
      final vault = await openVault();
      await tester.pumpWidget(
        ChangeNotifierProvider<VaultController>.value(
          value: vault,
          child: testApp(EntryEditScreen()),
        ),
      );
      await tester.pumpAndSettle();
      // Select the "Clé GnuPG" type in the dropdown.
      await tester.tap(find.byType(DropdownButtonFormField<EntryType>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Clé GnuPG').last);
      await tester.pumpAndSettle();

      // The GnuPG section: import button + the three material fields. The
      // section sits below the fold — scroll it into view first.
      expect(find.text('Importer depuis un fichier…'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Phrase secrète'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.text('Clé publique', skipOffstage: false), findsOneWidget);
      expect(find.text('Clé privée', skipOffstage: false), findsOneWidget);
      expect(find.text('Phrase secrète'), findsOneWidget);
      // No login fields for a key (no URL, no password): the secret is the
      // private key.
      expect(find.text('Mot de passe'), findsNothing);
      expect(find.byType(StrengthMeterWidget), findsNothing);
      // No 2FA either: a GnuPG key has no TOTP second factor.
      expect(find.text('Code 2FA (TOTP)'), findsNothing);
    });

    testWidgets('editing a saved key: section rendered from the entry', (
      tester,
    ) async {
      // Entry built directly (no controller writes: see the file header).
      final vault = await VaultFile.create('master', config: fastConfig);
      final entry = vault.rootGroup.createEntry()
        ..title = 'Clé GnuPG'
        ..entryType = EntryType.gnupg.name
        ..username = 'fixture@example.com'
        ..gnupgPublicKey = pubArmor;
      await tester.pumpWidget(
        ChangeNotifierProvider<VaultController>.value(
          value: VaultController(),
          child: testApp(EntryEditScreen(entry: entry)),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Importer depuis un fichier…'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Phrase secrète'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.text('Clé publique', skipOffstage: false), findsOneWidget);
      expect(find.text('Clé privée', skipOffstage: false), findsOneWidget);
      expect(find.text('Phrase secrète'), findsOneWidget);
    });
  });

  group('EntryDetailScreen — gnupg', () {
    testWidgets('fingerprint, public key and secrets are shown', (
      tester,
    ) async {
      final vault = await VaultFile.create('master', config: fastConfig);
      final entry = vault.rootGroup.createEntry()
        ..title = 'Clé GnuPG'
        ..gnupgFingerprint = 'E6BC8B77CBAF87'
        ..gnupgPublicKey = pubArmor
        ..gnupgPrivateKey =
            '-----BEGIN PGP PRIVATE KEY BLOCK-----\n\ndef\n=abcd\n'
            '-----END PGP PRIVATE KEY BLOCK-----';
      await tester.pumpWidget(
        ChangeNotifierProvider<VaultController>.value(
          value: VaultController(),
          child: testApp(EntryDetailScreen(entry: entry)),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Clé GnuPG'), findsWidgets);
      expect(find.text('E6BC8B77CBAF87'), findsOneWidget);
      // Public key: stored as an armored block, not secret — a copy row.
      expect(find.text('bloc ASCII-armored (non secret)'), findsOneWidget);
      // Private key and passphrase: masked secret widgets.
      expect(find.text('Clé privée'), findsOneWidget);
    });

    testWidgets('no GnuPG section for a plain entry', (tester) async {
      final vault = await VaultFile.create('master', config: fastConfig);
      final entry = vault.rootGroup.createEntry()
        ..title = 'GitHub'
        ..password = 'pw';
      await tester.pumpWidget(
        ChangeNotifierProvider<VaultController>.value(
          value: VaultController(),
          child: testApp(EntryDetailScreen(entry: entry)),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Clé GnuPG'), findsNothing);
    });
  });
}