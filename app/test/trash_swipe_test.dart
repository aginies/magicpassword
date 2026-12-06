import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import 'package:magicpassword/state/vault_controller.dart';
import 'package:magicpassword/ui/trash_screen.dart';

import 'support/fast_config.dart';
import 'support/pump.dart';
import 'support/temp_dir.dart';

/// Écran « Corbeille » : glisser **vers la gauche** restaure l'entrée
/// (immédiat, réversible), **vers la droite** la supprime définitivement
/// (avec confirmation) — la même grammaire de gestes que la vue principale,
/// le destructif restant à droite.
void main() {
  late Directory tempDir;
  late VaultController vault;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('trash-swipe');
    final file = File(p.join(tempDir.path, 'test.mpvault'));
    final created = await VaultFile.create('master', config: fastConfig);
    created.rootGroup.createEntry()
      ..title = 'GitHub'
      ..entryType = 'web'
      ..password = 'pw-web-1234';
    created.rootGroup.createEntry()
      ..title = 'Mail'
      ..password = 'pw-mail-5678';
    await file.writeAsBytes(await created.save(), flush: true);
    vault = VaultController(vaultPath: file.path);
    await vault.unlock('master');
    // GitHub part à la corbeille ; Mail reste dans le coffre.
    await vault.deleteEntry(
      vault.allEntries.firstWhere((e) => e.title == 'GitHub'),
    );
  });

  tearDown(() async => deleteTempDir(tempDir));

  setUp(() {
    // Retour haptique (flutter/platform) : même no-op que dans
    // `vault_swipe_actions_test`.
    TestWidgetsFlutterBinding.ensureInitialized();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (_) async => null);
  });

  /// Laisse le **vrai** event loop tourner par petits pas jusqu'à ce que
  /// [finder] corresponde (ou non, selon [present]) — même remarque que dans
  /// `vault_swipe_actions_test`.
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

  /// Glissement horizontal de [dx] px sur la ligne [title], **doigt posé** :
  /// le fond révélé par le `Dismissible` n'est dans l'arbre que pendant le
  /// geste, et le mouvement doit être découpé en frames (un seul `moveBy`
  /// brutal ne produit aucun `onHorizontalDragUpdate` exploitable — même note
  /// que dans `vault_swipe_actions_test`).
  Future<TestGesture> startSwipe(
    WidgetTester tester,
    String title,
    double dx,
  ) async {
    final gesture = await tester.startGesture(
      tester.getCenter(find.text(title)),
    );
    await tester.pump();
    for (var i = 0; i < 6; i++) {
      await gesture.moveBy(Offset(dx / 6, 0));
      await tester.pump();
    }
    return gesture;
  }

  Future<void> pumpTrash(WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ChangeNotifierProvider<VaultController>.value(
        value: vault,
        child: testApp(const TrashScreen()),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('un glissement vers la gauche restaure l\'entrée', (tester) async {
    await pumpTrash(tester);
    expect(vault.trashCount, 1);

    await tester.fling(find.text('GitHub'), const Offset(-400, 0), 1000);
    await tester.pumpAndSettle();

    await pumpUntil(tester, find.text('Entrée restaurée'));
    expect(vault.trashCount, 0);
    expect(
      vault.allEntries.map((e) => e.title),
      containsAll(<String>['GitHub', 'Mail']),
    );
  });

  testWidgets('un glissement vers la droite demande confirmation ; annuler laisse en corbeille', (tester) async {
    await pumpTrash(tester);

    await tester.fling(find.text('GitHub'), const Offset(400, 0), 1000);
    await tester.pumpAndSettle();

    // Le dialogue parle de suppression définitive (irréversible). Le label
    // « Supprimer définitivement » est aussi dans le fond rouge : on borne au
    // dialogue.
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text(
          '« GitHub » sera supprimée définitivement. Cette action est irréversible.',
        ),
      ),
      findsOneWidget,
    );

    await tester.tap(find.descendant(
      of: find.byType(AlertDialog),
      matching: find.text('Annuler'),
    ));
    await tester.pumpAndSettle();

    expect(vault.trashCount, 1);
    expect(find.text('GitHub'), findsOneWidget);
  });

  testWidgets('un glissement vers la droite confirmé supprime définitivement', (tester) async {
    await pumpTrash(tester);

    await tester.fling(find.text('GitHub'), const Offset(400, 0), 1000);
    await tester.pumpAndSettle();
    // Titre et bouton partagent le même label : on cible le bouton (rempli).
    await tester.tap(find.descendant(
      of: find.byType(AlertDialog),
      matching: find.widgetWithText(FilledButton, 'Supprimer définitivement'),
    ));
    // Le pop du dialogue doit se terminer (temps simulé), sinon la tuile et
    // ses fonds restent dans l'arbre pendant que la sauvegarde tourne.
    await tester.pumpAndSettle();

    await pumpUntil(tester, find.text('GitHub'), present: false);
    expect(vault.trashCount, 0);
    expect(vault.allEntries.length, 1); // Mail uniquement.
  });

  testWidgets('le fond révélé annonce l\'action du geste', (tester) async {
    await pumpTrash(tester);

    // Vers la droite : la zone dégagée est à gauche et annonce la suppression
    // définitive (l'inverse était affiché quand les deux fonds étaient
    // inversés).
    var gesture = await startSwipe(tester, 'GitHub', 200);
    expect(find.text('Supprimer définitivement'), findsOneWidget);
    expect(find.text('Restaurer'), findsNothing);
    await gesture.up();
    await tester.pumpAndSettle();
    // Le lâcher dépasse le seuil : la confirmation demandée est bien celle de
    // la suppression définitive. On l'annule pour enchaîner sur le second
    // geste.
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.textContaining('irréversible'),
      ),
      findsOneWidget,
    );
    await tester.tap(find.descendant(
      of: find.byType(AlertDialog),
      matching: find.text('Annuler'),
    ));
    await tester.pumpAndSettle();
    expect(vault.trashCount, 1);

    // Vers la gauche : zone dégagée à droite, « Restaurer ».
    gesture = await startSwipe(tester, 'GitHub', -200);
    expect(find.text('Restaurer'), findsOneWidget);
    expect(find.text('Supprimer définitivement'), findsNothing);
    await gesture.up();
    await tester.pumpAndSettle();

    // Et l'action suivie est bien la restauration (aucun dialogue).
    await pumpUntil(tester, find.text('Entrée restaurée'));
    expect(find.byType(AlertDialog), findsNothing);
    expect(vault.trashCount, 0);
  });
}