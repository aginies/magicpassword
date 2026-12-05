import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:path/path.dart' as p;

import 'package:magicpassword/state/vault_controller.dart';
import 'package:magicpassword/ui/entry_detail_screen.dart';

import 'support/fast_config.dart';
import 'support/pump.dart';
import 'support/temp_dir.dart';

/// Vue principale du coffre : glissement latéral — **vers la gauche** =
/// dupliquer (sans confirmation, snackbar « Ouvrir »), **vers la droite** =
/// supprimer vers la corbeille (avec confirmation). Le mode sélection
/// désactive les deux gestes ; le menu du détail offre « Dupliquer »
/// (accessibilité : le geste n'a pas d'équivalent sémantique).
void main() {
  late Directory tempDir;
  late VaultController vault;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('vault-swipe');
    final file = File(p.join(tempDir.path, 'test.mpvault'));
    final created = await VaultFile.create('master', config: fastConfig);
    created.rootGroup.createEntry()
      ..title = 'GitHub'
      ..url = 'https://github.com'
      ..entryType = 'web'
      ..password = 'pw-web-1234';
    created.rootGroup.createEntry()
      ..title = 'Mail'
      ..password = 'pw-mail-5678';
    await file.writeAsBytes(await created.save(), flush: true);
    vault = VaultController(vaultPath: file.path);
    await vault.unlock('master');
    // Le filtre par défaut est « Favoris » : nos entrées ne le sont pas.
    vault.setFilter(EntryFilter.all);
  });

  tearDown(() async => deleteTempDir(tempDir));

  /// Laisse le **vrai** event loop tourner par petits pas jusqu'à ce que
  /// [finder] corresponde (ou non, selon [present]) : dupliquer/supprimer
  /// enregistre le coffre (vraies I/O) et `pumpAndSettle` ne fait avancer que
  /// le temps simulé (même note que dans `group_share_widget_test`).
  Future<void> pumpUntil(
    WidgetTester tester,
    Finder finder, {
    bool present = true,
    int steps = 40,
  }) async {
    for (var i = 0; i < steps; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      if (finder.evaluate().isNotEmpty == present) return;
    }
  }

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await pumpVaultScreen(tester, vault);
  }

  testWidgets('un glissement vers la gauche duplique sans confirmation', (tester) async {
    await pump(tester);

    await tester.fling(find.text('GitHub'), const Offset(-400, 0), 1000);
    // Le fling ne se résout qu'avec l'avancée du temps simulé (sinon la
    // vitesse reste non calculée et le [Dismissible] reste bloqué en plein
    // glissement) — puis on laisse tourner les vraies E/S de la sauvegarde.
    await tester.pumpAndSettle();

    // Geste non destructif : aucun dialogue, la copie apparaît (le titre
    // porte le suffixe localisé), l'originale reste, un snackbar l'annonce
    // (affiché après le rebuild de la liste — on attend les deux).
    await pumpUntil(tester, find.text('GitHub (copie)'));
    await pumpUntil(tester, find.text('Entrée dupliquée'));
    expect(find.text('GitHub (copie)'), findsOneWidget);
    expect(find.text('GitHub'), findsOneWidget);
    expect(find.text('Entrée dupliquée'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    expect(vault.trashCount, 0);
    expect(vault.allEntries.length, 3);
  });

  testWidgets('un glissement vers la droite demande confirmation ; annuler garde l\'entrée', (tester) async {
    await pump(tester);

    await tester.fling(find.text('GitHub'), const Offset(400, 0), 1000);
    await tester.pumpAndSettle();

    expect(find.text('Supprimer cette entrée ?'), findsOneWidget);
    expect(find.text('« GitHub » sera déplacée vers la corbeille.'), findsOneWidget);

    await tester.tap(find.descendant(
      of: find.byType(AlertDialog),
      matching: find.text('Annuler'),
    ));
    await tester.pumpAndSettle();

    expect(find.text('GitHub'), findsOneWidget);
    expect(vault.trashCount, 0);
    expect(vault.allEntries.length, 2);
  });

  testWidgets('un glissement vers la droite confirmé déplace vers la corbeille', (tester) async {
    await pump(tester);

    await tester.fling(find.text('GitHub'), const Offset(400, 0), 1000);
    await tester.pumpAndSettle();

    await tester.tap(find.descendant(
      of: find.byType(AlertDialog),
      matching: find.text('Supprimer'),
    ));

    // L'entrée ne disparaît qu'après l'enregistrement réel (corbeille +
    // sauvegarde du coffre), pas au simple pumpAndSettle.
    await pumpUntil(tester, find.text('GitHub'), present: false);
    expect(find.text('GitHub'), findsNothing);
    expect(find.text('Mail'), findsOneWidget);
    expect(vault.trashCount, 1);
    expect(vault.allEntries.length, 1); // Mail reste ; GitHub est à la corbeille.
  });

  testWidgets('le mode sélection désactive les deux gestes', (tester) async {
    await pump(tester);

    await tester.longPress(find.text('GitHub'));
    await tester.pumpAndSettle();

    await tester.fling(find.text('GitHub'), const Offset(-400, 0), 1000);
    await tester.fling(find.text('GitHub'), const Offset(400, 0), 1000);
    await tester.pumpAndSettle();

    // Aucun geste : ni duplication, ni dialogue de suppression.
    expect(find.text('GitHub (copie)'), findsNothing);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('Entrée dupliquée'), findsNothing);
    expect(vault.trashCount, 0);
    expect(vault.allEntries.length, 2);
  });

  testWidgets('le menu du détail propose Dupliquer (accès accessible)', (tester) async {
    await pump(tester);

    await tester.tap(find.text('GitHub'));
    await tester.pumpAndSettle();

    // Le menu d'actions de l'écran de détail (derrière lui, la liste a ses
    // propres menus : on restreint au détail).
    await tester.tap(find.descendant(
      of: find.byType(EntryDetailScreen),
      matching: find.byType(PopupMenuButton<String>),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Dupliquer'));
    await tester.pumpAndSettle();

    await pumpUntil(tester, find.text('Entrée dupliquée'));
    expect(vault.allEntries.length, 3);
    expect(vault.trashCount, 0);
  });
}