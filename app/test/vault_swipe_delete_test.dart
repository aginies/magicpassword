import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:path/path.dart' as p;

import 'package:magicpassword/state/vault_controller.dart';

import 'support/fast_config.dart';
import 'support/pump.dart';
import 'support/temp_dir.dart';

/// Vue principale du coffre : glisser une entrée latéralement (droite ou
/// gauche) = supprimer vers la corbeille, **avec confirmation**. Annuler
/// garde l'entrée ; confirmer la déplace ; le mode sélection désactive le
/// geste.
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

  /// Laisse tourner l'event loop **réel** par petits pas jusqu'à ce que
  /// [finder] ne trouve plus rien : la suppression enregistre le coffre
  /// (vraie E/S) et `pumpAndSettle` n'avance que le temps simulé (même
  /// remarque que dans `group_share_widget_test`).
  Future<void> pumpUntilGone(
    WidgetTester tester,
    Finder finder, {
    int steps = 40,
  }) async {
    for (var i = 0; i < steps; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      if (finder.evaluate().isEmpty) return;
    }
  }

  /// Le bouton du dialogue de confirmation — pas le label « Supprimer » du
  /// fond rouge, encore dans l'arbre pendant le glissement.
  Finder confirmButton() => find.descendant(
    of: find.byType(AlertDialog),
    matching: find.text('Supprimer'),
  );

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await pumpVaultScreen(tester, vault);
  }

  testWidgets('swipe left asks for confirmation; cancel keeps the entry',
      (tester) async {
    await pump(tester);

    await tester.fling(find.text('GitHub'), const Offset(-400, 0), 1000);
    await tester.pumpAndSettle();

    // La confirmation nomme l'entrée et parle de la corbeille (réversible).
    expect(find.text('Supprimer cette entrée ?'), findsOneWidget);
    expect(
      find.text('« GitHub » sera déplacée vers la corbeille.'),
      findsOneWidget,
    );

    await tester.tap(find.descendant(
      of: find.byType(AlertDialog),
      matching: find.text('Annuler'),
    ));
    await tester.pumpAndSettle();

    expect(find.text('GitHub'), findsOneWidget);
    expect(vault.trashCount, 0);
  });

  testWidgets('swipe right (slide right) confirms and moves to the trash',
      (tester) async {
    await pump(tester);

    await tester.fling(find.text('GitHub'), const Offset(400, 0), 1000);
    await tester.pumpAndSettle();
    expect(find.text('Supprimer cette entrée ?'), findsOneWidget);

    await tester.tap(confirmButton());
    await tester.pumpAndSettle();

    // L'entrée a quitté la liste (la sauvegarde a réussi) et la corbeille
    // la contient ; l'autre entrée est intacte.
    await pumpUntilGone(tester, find.text('GitHub'));
    expect(find.text('GitHub'), findsNothing);
    expect(find.text('Mail'), findsOneWidget);
    expect(vault.trashCount, 1);
  });

  testWidgets('selection mode disables the swipe gesture', (tester) async {
    await pump(tester);

    // Appui long → mode sélection : le glissement ne doit plus proposer de
    // suppression (le tap y bascule la sélection).
    await tester.longPress(find.text('GitHub'));
    await tester.pumpAndSettle();

    await tester.fling(find.text('GitHub'), const Offset(-400, 0), 1000);
    await tester.pumpAndSettle();

    expect(find.text('Supprimer cette entrée ?'), findsNothing);
    expect(find.text('GitHub'), findsOneWidget);
    expect(vault.trashCount, 0);
  });
}
