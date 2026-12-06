import 'dart:io';

import 'package:flutter/services.dart';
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
/// dupliquer (sans confirmation), **vers la droite** = supprimer vers la
/// corbeille (avec confirmation). Chaque geste révèle l'étiquette qui
/// correspond à son action, et le snackbar qui suit est informatif : plus de
/// fenêtre « Annuler » / « Ouvrir » (le retour arrière est la corbeille).
/// Le mode sélection désactive les gestes ; le menu du détail offre
/// « Dupliquer » (accessibilité : le geste n'a pas d'équivalent sémantique).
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

  setUp(() {
    // Retour haptique (flutter/platform) : sans gestionnaire, il lèverait
    // MissingPluginException dans les tests de widget. No-op global pour ce
    // fichier uniquement — le config global ne touche pas au binding (il
    // casserait `http_transport_test`, dont le HttpOverrides renvoie 400).
    TestWidgetsFlutterBinding.ensureInitialized();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (_) async => null);
  });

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

  /// Amorce un glissement horizontal de [dx] px sur la ligne [title],
  /// **doigt posé** (le geste n'est pas lâché) : le fond révélé par un
  /// `Dismissible` n'est dans l'arbre que pendant le glissement.
  ///
  /// Le mouvement est découpé en pas d'une frame : un unique `moveBy` de 120 px
  /// ne déclenchait aucun `onHorizontalDragUpdate` exploitable (le seuil de
  /// `kTouchSlop` est franchi puis le geste est perdu sans frame intermédiaire).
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
    // Le pop du dialogue doit se terminer (temps simulé) : sinon son
    // bouton « Annuler » reste dans l'arbre et entre en conflit avec celui
    // du snackbar.
    await tester.pumpAndSettle();

    // L'entrée ne disparaît qu'après l'enregistrement réel (corbeille +
    // sauvegarde du coffre), pas au simple pumpAndSettle.
    await pumpUntil(tester, find.text('GitHub'), present: false);
    expect(find.text('GitHub'), findsNothing);
    expect(find.text('Mail'), findsOneWidget);
    expect(vault.trashCount, 1);
    expect(vault.allEntries.length, 1); // Mail reste ; GitHub est à la corbeille.

    // La suppression s'accompagne d'un simple constat, sans action : le
    // retour arrière passe par la corbeille.
    await pumpUntil(tester, find.text('Entrée supprimée'));
    expect(find.text('Entrée supprimée'), findsOneWidget);
    expect(find.text('Annuler'), findsNothing);
  });

  testWidgets('suppression par lot : snackbar pluriel, les deux entrées partent à la corbeille', (tester) async {
    await pump(tester);

    // Appui long → mode sélection (GitHub) ; le tap ajoute Mail.
    await tester.longPress(find.text('GitHub'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Mail'));
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithIcon(IconButton, Icons.delete_outline));
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(
      of: find.byType(AlertDialog),
      matching: find.text('Supprimer'),
    ));
    await tester.pumpAndSettle(); // pop du dialogue (cf. plus haut).

    // Pluriel (2 entrées), rien à annuler dans le snackbar : la corbeille
    // contient les deux et la liste est vide.
    await pumpUntil(tester, find.text('2 entrées supprimées'));
    expect(find.text('Annuler'), findsNothing);
    expect(vault.trashCount, 2);
    expect(vault.allEntries, isEmpty);
  });

  testWidgets('le fond révélé annonce l\'action du geste', (tester) async {
    await pump(tester);

    // Glissement vers la droite (sans lâcher) : la zone dégagée est à gauche
    // et annonce « Supprimer » — c'était « Dupliquer » quand les deux fonds
    // étaient inversés (`background` / `secondaryBackground` permutés).
    var gesture = await startSwipe(tester, 'GitHub', 200);
    expect(find.text('Supprimer'), findsOneWidget);
    expect(find.text('Dupliquer'), findsNothing);
    await gesture.up();
    await tester.pumpAndSettle();
    // Lâcher au-delà du seuil : la confirmation demandée est bien celle de la
    // suppression (l'étiquette et l'action concordent).
    expect(find.text('Supprimer cette entrée ?'), findsOneWidget);
    await tester.tap(find.descendant(
      of: find.byType(AlertDialog),
      matching: find.text('Annuler'),
    ));
    await tester.pumpAndSettle();

    // Glissement vers la gauche : zone dégagée à droite, « Dupliquer ».
    gesture = await startSwipe(tester, 'GitHub', -200);
    expect(find.text('Dupliquer'), findsOneWidget);
    expect(find.text('Supprimer'), findsNothing);
    await gesture.up();
    await tester.pumpAndSettle();
    // Et l'action suivie est bien la duplication (aucun dialogue).
    await pumpUntil(tester, find.text('GitHub (copie)'));
    expect(find.byType(AlertDialog), findsNothing);
    expect(vault.trashCount, 0);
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