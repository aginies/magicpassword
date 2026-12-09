import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:provider/provider.dart';

import 'package:magicpassword/state/vault_controller.dart';
import 'package:magicpassword/ui/entry_detail_screen.dart';

import 'support/fast_config.dart';
import 'support/temp_dir.dart';
import 'support/pump.dart';

/// Pièces jointes dans l'écran de détail : section visible (même vide, pour
/// rendre l'ajout découvable), liste nom + taille, suppression avec
/// confirmation, et persistance via le contrôleur.
///
/// Toutes les écritures fichier (coffre, entrées, pièces jointes) ont lieu
/// dans `setUp` : sous `testWidgets`, la zone FakeAsync ne complèterait pas
/// les I/O dart:io (voir `flutter_test_config.dart`).
void main() {
  late Directory tempDir;
  late String vaultPath;
  late VaultController vault;
  late Entry simple;
  late Entry withFiles;
  late Entry removable;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('mp-attachments-ui');
    vaultPath = '${tempDir.path}/vault.mpvault';
    final created = await VaultFile.create('master', config: fastConfig);
    await File(vaultPath).writeAsBytes(await created.save(), flush: true);
    vault = VaultController(vaultPath: vaultPath);
    await vault.unlock('master');

    simple = await vault.addEntry(
      EntryDraft.fromFields({EntryField.title: 'Simple'}),
    );
    withFiles = await vault.addEntry(
      EntryDraft.fromFields({EntryField.title: 'Doc'}),
    );
    withFiles.setAttachment(
      'rapport.txt',
      Uint8List.fromList(utf8.encode('hello')),
    );
    removable = await vault.addEntry(
      EntryDraft.fromFields({EntryField.title: ' removable'.trim()}),
    );
    removable.setAttachment('a.txt', Uint8List.fromList([1]));
    removable.setAttachment('b.txt', Uint8List.fromList([2]));
    await vault.save();
  });

  tearDown(() async => deleteTempDir(tempDir));

  testWidgets('section shown even when empty (add is discoverable)', (
    tester,
  ) async {
    await tester.pumpWidget(
      ChangeNotifierProvider<VaultController>.value(
        value: vault,
        child: testApp(EntryDetailScreen(entry: simple)),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Pièces jointes'), findsOneWidget);
    expect(find.text('Ajouter un fichier'), findsOneWidget);
  });

  testWidgets('lists attachment name and size; read-only in group mode', (
    tester,
  ) async {
    await tester.pumpWidget(
      ChangeNotifierProvider<VaultController>.value(
        value: vault,
        child: testApp(EntryDetailScreen(entry: withFiles, groupName: 'Groupe')),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Pièces jointes'), findsOneWidget);
    expect(find.text('rapport.txt'), findsOneWidget);
    expect(find.text('5 o'), findsOneWidget);
    // Mode groupe : lecture seule — ni ajout ni suppression.
    expect(find.text('Ajouter un fichier'), findsNothing);
    expect(find.byIcon(Icons.delete_outline), findsNothing);
    // L'enregistrement sur disque reste proposé.
    expect(find.byIcon(Icons.download_outlined), findsOneWidget);
  });

  testWidgets('remove asks confirmation then deletes from the entry', (
    tester,
  ) async {
    await tester.pumpWidget(
      ChangeNotifierProvider<VaultController>.value(
        value: vault,
        child: testApp(EntryDetailScreen(entry: removable)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('a.txt'), findsOneWidget);
    expect(find.text('b.txt'), findsOneWidget);

    // Suppression de b.txt (second bouton delete).
    await tester.tap(find.byIcon(Icons.delete_outline).last);
    await tester.pumpAndSettle();
    // Dialogue de confirmation.
    expect(find.text('Retirer la pièce jointe'), findsOneWidget);
    expect(find.textContaining('b.txt'), findsWidgets);
    await tester.tap(find.text('Retirer').last);
    // Sauvegarde réelle du coffre : I/O à laisser se terminer.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 500)),
    );
    await tester.pumpAndSettle();

    expect(find.text('b.txt'), findsNothing);
    expect(find.text('a.txt'), findsOneWidget);
    expect(removable.attachments.map((a) => a.name), <String>['a.txt']);
  });

  test('controller add/remove persists to disk', () async {
    final doc = await vault.addEntry(
      EntryDraft.fromFields({EntryField.title: 'Persistée'}),
    );
    await vault.setAttachment(doc, 'f.bin', Uint8List.fromList([9, 8, 7]));

    // Rouverture : la pièce jointe est sur le disque.
    final reopened = VaultController(vaultPath: vaultPath);
    await reopened.unlock('master');
    final found = reopened.allEntries.singleWhere((e) => e.title == 'Persistée');
    expect(found.attachments.single.name, 'f.bin');
    expect(found.attachments.single.bytes, <int>[9, 8, 7]);

    await reopened.removeAttachment(found, 'f.bin');
    final still = VaultController(vaultPath: vaultPath);
    await still.unlock('master');
    final doc2 = still.allEntries.singleWhere((e) => e.title == 'Persistée');
    expect(doc2.hasAttachments, isFalse);
  });
}