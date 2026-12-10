import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:provider/provider.dart';

import 'package:magicpassword/state/vault_controller.dart';
import 'package:magicpassword/ui/entry_detail_screen.dart';
import 'package:magicpassword/ui/entry_edit_screen.dart';

import 'support/fast_config.dart';
import 'support/temp_dir.dart';
import 'support/pump.dart';

/// Passkey (WebAuthn) — v1 stockage + UI : la section d'édition apparaît
/// (ou via « Ajouter une passkey »), les attributs s'écrivent dans le
/// coffre, et l'écran de détail les affiche (copie/export déjà couverts
/// ailleurs : CSV, KDBX).
///
/// Fenêtre de test agrandie : tout le formulaire tient sans défilement —
/// les labels `InputDecoration` ne sont pas des widgets `Text` trouvables,
/// `scrollUntilVisible` sur un label ne fonctionne donc pas.
void main() {
  late Directory tempDir;
  late String vaultPath;
  late VaultController vault;

  // Coffre créé dans setUp (hors zone FakeAsync) : les I/O dart:io n'y se
  // complètent que dans runAsync (voir flutter_test_config.dart).
  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('mp-passkey-ui');
    vaultPath = '${tempDir.path}/vault.mpvault';
    final created = await VaultFile.create('master', config: fastConfig);
    await File(vaultPath).writeAsBytes(await created.save(), flush: true);
    vault = VaultController(vaultPath: vaultPath);
    await vault.unlock('master');
  });

  tearDown(() async => deleteTempDir(tempDir));

  Future<void> bigScreen(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 2600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
  }

  /// Champ par label : les `InputDecoration` ne portent pas de `Text`
  /// trouvable ; le `labelText` vit sur le `TextField` interne.
  Finder fieldByLabel(String label) => find.byWidgetPredicate(
    (w) => w is TextField && w.decoration?.labelText == label,
  );

  testWidgets('edit form: passkey section hidden by default, addable', (
    tester,
  ) async {
    await bigScreen(tester);
    await tester.pumpWidget(
      ChangeNotifierProvider<VaultController>.value(
        value: vault,
        child: testApp(EntryEditScreen()),
      ),
    );
    await tester.pumpAndSettle();

    // Masquée par défaut ; le bouton d'ajout la révèle.
    expect(find.text('Site (relying party)'), findsNothing);
    await tester.tap(find.text('Ajouter une passkey'));
    await tester.pumpAndSettle();

    expect(find.text('Site (relying party)'), findsOneWidget);
    expect(find.text('Identifiant de credential'), findsOneWidget);
    expect(find.text('User handle'), findsOneWidget);
    expect(find.text('Clé privée'), findsOneWidget);
  });

  testWidgets('save writes the passkey attributes; detail shows them', (
    tester,
  ) async {
    await bigScreen(tester);
    await tester.pumpWidget(
      ChangeNotifierProvider<VaultController>.value(
        value: vault,
        child: testApp(EntryEditScreen()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Ajouter une passkey'));
    await tester.pumpAndSettle();

    await tester.enterText(fieldByLabel('Titre *'), 'GitHub');
    await tester.enterText(fieldByLabel('Site (relying party)'), 'github.com');
    await tester.enterText(fieldByLabel('Utilisateur passkey'), 'alice');
    // Credential ID + clé privée : sans eux, `hasPasskey` reste faux et la
    // section du détail ne s'affiche pas (badge = passkey complet).
    await tester.enterText(
      fieldByLabel('Identifiant de credential'),
      'credential-1',
    );
    await tester.enterText(fieldByLabel('Clé privée'), 'PEM-CLE');

    // Créer (nouvelle entrée). La sauvegarde est une I/O réelle et le
    // bouton affiche un spinner infini pendant ce temps : pumpAndSettle
    // ne peut pas settle — on laisse l'I/O se terminer dans runAsync,
    // puis un simple pump.
    await tester.ensureVisible(find.text('Créer'));
    await tester.tap(find.text('Créer'));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 800)),
    );
    await tester.pump();

    final entry = vault.allEntries.singleWhere((e) => e.title == 'GitHub');
    expect(entry.passkeyRelyingParty, 'github.com');
    expect(entry.passkeyUsername, 'alice');
    expect(entry.passkeyCredentialId, 'credential-1');
    expect(entry.passkeyPrivateKeyPem, 'PEM-CLE');
    // Credential ID + clé privée posés : passkey complet (badge).
    expect(entry.hasPasskey, isTrue);

    // L'écran de détail affiche la section passkey.
    await tester.pumpWidget(
      ChangeNotifierProvider<VaultController>.value(
        value: vault,
        child: testApp(EntryDetailScreen(entry: entry)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Passkey'), findsOneWidget);
    expect(find.text('github.com'), findsOneWidget);
  });

  testWidgets('editing an existing passkey entry opens the section', (
    tester,
  ) async {
    await bigScreen(tester);
    // Écriture réelle (addEntry → disque) : hors zone FakeAsync.
    late Entry entry;
    await tester.runAsync(() async {
      entry = await vault.addEntry(
        EntryDraft.fromFields({
          EntryField.title: 'Site',
          EntryField.passkeyRelyingParty: 'example.com',
          EntryField.passkeyCredentialId: 'abc123',
          EntryField.passkeyPrivateKeyPem: '-----BEGIN PRIVATE KEY-----',
        }),
      );
    });
    expect(entry.hasPasskey, isTrue);

    await tester.pumpWidget(
      ChangeNotifierProvider<VaultController>.value(
        value: vault,
        child: testApp(EntryEditScreen(entry: entry)),
      ),
    );
    await tester.pumpAndSettle();

    // Section ouverte d'office (l'entrée en porte une) : plus de bouton
    // d'ajout, et les champs sont là.
    expect(find.text('Ajouter une passkey'), findsNothing);
    expect(find.text('Site (relying party)'), findsOneWidget);
    expect(find.text('Clé privée'), findsOneWidget);
  });

  testWidgets('partial passkey (relying party only) shows in detail', (
    tester,
  ) async {
    await bigScreen(tester);
    // Passkey PARTIEL : seulement le relying party — pas de credential ID
    // ni de clé privée (hasPasskey faux). La section du détail doit quand
    // même s'afficher (même critère que le formulaire d'édition), sinon
    // l'entrée serait invisible et non corrigeable.
    late Entry entry;
    await tester.runAsync(() async {
      entry = await vault.addEntry(
        EntryDraft.fromFields({
          EntryField.title: 'Partial',
          EntryField.passkeyRelyingParty: 'partial.example.com',
        }),
      );
    });
    expect(entry.hasPasskey, isFalse);
    expect(entry.hasAnyPasskey, isTrue);

    await tester.pumpWidget(
      ChangeNotifierProvider<VaultController>.value(
        value: vault,
        child: testApp(EntryDetailScreen(entry: entry)),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Passkey'), findsOneWidget);
    expect(find.text('partial.example.com'), findsOneWidget);
    // Attributs absents : pas de lignes vides trompeuses.
    expect(find.text('Identifiant de credential'), findsNothing);
    expect(find.text('Clé privée'), findsNothing);
  });

  testWidgets('remove passkey clears the fields and collapses the section', (
    tester,
  ) async {
    await bigScreen(tester);
    late Entry entry;
    await tester.runAsync(() async {
      entry = await vault.addEntry(
        EntryDraft.fromFields({
          EntryField.title: 'Site',
          EntryField.passkeyRelyingParty: 'example.com',
          EntryField.passkeyCredentialId: 'abc123',
          EntryField.passkeyPrivateKeyPem: '-----BEGIN PRIVATE KEY-----',
        }),
      );
    });

    await tester.pumpWidget(
      ChangeNotifierProvider<VaultController>.value(
        value: vault,
        child: testApp(EntryEditScreen(entry: entry)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Site (relying party)'), findsOneWidget);

    // « Retirer la passkey » : la section se referme, le bouton d'ajout
    // revient.
    await tester.ensureVisible(find.text('Retirer la passkey'));
    await tester.tap(find.text('Retirer la passkey'));
    await tester.pumpAndSettle();

    expect(find.text('Site (relying party)'), findsNothing);
    expect(find.text('Ajouter une passkey'), findsOneWidget);

    // Enregistrer après retrait : les attributs passkey ont disparu du
    // coffre (convention « vide == absent »).
    await tester.ensureVisible(find.text('Enregistrer'));
    await tester.tap(find.text('Enregistrer'));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 800)),
    );
    await tester.pump();

    final saved = vault.allEntries.singleWhere((e) => e.title == 'Site');
    expect(saved.hasAnyPasskey, isFalse);
    expect(saved.passkeyCredentialId, isEmpty);
    expect(saved.passkeyPrivateKeyPem, isEmpty);
  });
}
