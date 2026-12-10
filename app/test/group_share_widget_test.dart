import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import 'package:shared_preferences/shared_preferences.dart';

import 'package:magicpassword/state/group_controller.dart';
import 'package:magicpassword/state/vault_controller.dart';
import 'package:magicpassword/sync/group_client.dart';
import 'package:magicpassword/sync/sync_service.dart';
import 'package:magicpassword/ui/entry_detail_screen.dart';
import 'package:magicpassword/ui/groups_screen.dart';
import 'package:magicpassword/ui/vault_screen.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'support/fake_group_server.dart';
import 'support/fast_config.dart';
import 'support/temp_dir.dart';
import 'support/pump.dart';

/// Laisse tourner l'event loop **réel** par petits pas, puis pompe une frame,
/// jusqu'à ce que [finder] trouve quelque chose (ou abandonne).
///
/// Nécessaire quand un callback d'UI déclenche de vraies E/S (sauvegarde du
/// coffre) : `pumpAndSettle` n'avance que le temps simulé.
Future<void> _pumpRealAsync(
  WidgetTester tester,
  Finder finder, {
  int steps = 40,
}) async {
  for (var i = 0; i < steps; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
    if (finder.evaluate().isNotEmpty) return;
  }
}

/// Widget-level tests of the groups UI: partager une entrée depuis le coffre
/// personnel (copie dans le groupe + tag local) et rejoindre un groupe avec un
/// code de partage.
void main() {
  late Directory tempDir;
  late FakeGroupServer server;
  late MemorySecretStore store;
  late GroupController groups;
  late VaultController vault;
  late Entry entry;

  setUp(() async {
    server = FakeGroupServer();
    store = MemorySecretStore();
    groups = GroupController(
      clientFactory: () => GroupClient(
        'https://sync.example',
        token: 'tok',
        httpClient: server.client,
      ),
      selfEmail: () => server.selfEmail,
      store: store,
      config: fastConfig,
    );

    // Coffre personnel réel (KDF rapide) avec une entrée à partager.
    tempDir = await Directory.systemTemp.createTemp('magicpassword-groups');
    final file = File(p.join(tempDir.path, 'test.mpvault'));
    final created = await VaultFile.create('master', config: fastConfig);
    created.rootGroup.createEntry()
      ..title = 'GitHub'
      ..username = 'team'
      ..password = 'hunter2';
    await file.writeAsBytes(await created.save(), flush: true);
    vault = VaultController(vaultPath: file.path);
    await vault.unlock('master');
    entry = vault.allEntries.single;
  });

  tearDown(() async {
    groups.dispose();
    await deleteTempDir(tempDir);
  });

  /// Crée le groupe [FakeGroup] côté serveur **et** son coffre vide (comme
  /// `GroupController.createGroup`, mais sans passer par l'UI), puis mémorise
  /// sa clé comme si elle avait été scannée.
  Future<GroupKeyCode> seedGroup({
    String name = 'Family',
    String ownerEmail = 'me@x.com',
    bool withKey = true,
  }) async {
    final group = server.addGroup(name, ownerEmail: ownerEmail);
    if (ownerEmail != server.selfEmail) group.roles[server.selfUserId] = 'member';
    final code = GroupKeyCode.generate(group.id);
    if (withKey) await store.write('group.${group.id}.key', code.encode());
    final groupVault = await VaultFile.create(
      code.vaultPassword,
      name: name,
      config: fastConfig,
    );
    group.blob = await groupVault.save();
    group.version = 1;
    group.timestamp = DateTime.now().millisecondsSinceEpoch;
    return code;
  }

  /// Monte [VaultScreen] dans un arbre complet (sync configurée) : nécessaire
  /// pour inspecter la barre du haut et ses boutons.
  Future<SyncService> pumpVault(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({
      'sync.serverUrl': 'https://sync.example',
      'sync.email': 'me@x.com',
    });
    final prefs = await SharedPreferences.getInstance();
    final service = SyncService(vaultPath: vault.vaultPath, prefs: prefs);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<VaultController>.value(value: vault),
          ChangeNotifierProvider<SyncService>.value(value: service),
          ChangeNotifierProvider<GroupController>.value(value: groups),
        ],
        child: testApp(const VaultScreen()),
      ),
    );
    await tester.pumpAndSettle();
    return service;
  }

  /// Ouvre le groupe [name] depuis la liste et attend son coffre déchiffré.
  Future<void> openGroup(
    WidgetTester tester,
    String name, {
    Finder? until,
  }) async {
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<VaultController>.value(value: vault),
          ChangeNotifierProvider<GroupController>.value(value: groups),
        ],
        child: testApp(const GroupsScreen()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(name));
    await tester.pump();
    await _pumpRealAsync(tester, until ?? find.byIcon(Icons.link_off).hitTestable());
  }

  testWidgets('une entrée de groupe s\'ouvre dans la vue détail du coffre', (
    tester,
  ) async {
    await seedGroup();
    await groups.open(server.groups.values.single.id);
    await groups.shareEntry(entry);
    groups.closeGroup();

    await openGroup(tester, 'Family', until: find.text('GitHub'));
    await tester.tap(find.text('GitHub'));
    await tester.pumpAndSettle();

    // Même écran que dans le coffre personnel (et plus une feuille maison) :
    // le nom du groupe est rappelé en tête, les champs sont ceux de la vue
    // standard.
    expect(find.byType(EntryDetailScreen), findsOneWidget);
    final detail = find.byType(EntryDetailScreen);
    expect(
      find.descendant(of: detail, matching: find.text('Family')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: detail, matching: find.text('Utilisateur')),
      findsOneWidget,
    );

    // Menu réduit au retrait du groupe : ni édition ni suppression locale
    // depuis un coffre partagé.
    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
    expect(find.text('Retirer du groupe'), findsOneWidget);
    expect(find.text('Modifier'), findsNothing);
    expect(find.text('Supprimer'), findsNothing);
  });

  testWidgets('« Retirer du groupe » depuis le détail de l\'entrée', (
    tester,
  ) async {
    await seedGroup();
    // Le groupe contient une entrée partagée.
    await groups.open(server.groups.values.single.id);
    await groups.shareEntry(entry);
    groups.closeGroup();

    await openGroup(tester, 'Family', until: find.text('GitHub'));
    await tester.tap(find.text('GitHub'));
    await tester.pumpAndSettle();

    // Le retrait est dans le menu d'actions de l'écran de détail.
    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Retirer du groupe'));
    await tester.pumpAndSettle();
    expect(find.textContaining('pour tous les membres'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Retirer du groupe'));
    await tester.pump();
    await _pumpRealAsync(tester, find.text('Aucune entrée dans ce groupe.'));
    // L'écran de détail se referme : la transition de sortie demande des
    // frames d'animation (`pump()` seul n'avance pas l'horloge simulée).
    await tester.pumpAndSettle();

    expect(find.text('GitHub'), findsNothing);
    expect(find.text('Aucune entrée dans ce groupe.'), findsOneWidget);
    // Le retrait est bien enregistré côté serveur (blob de groupe à jour).
    expect(groups.entries, isEmpty);
  });

  testWidgets('glisser une entrée vers la gauche la retire du groupe', (
    tester,
  ) async {
    await seedGroup();
    await groups.open(server.groups.values.single.id);
    await groups.shareEntry(entry);
    groups.closeGroup();

    await openGroup(tester, 'Family', until: find.text('GitHub'));
    await tester.drag(find.text('GitHub'), const Offset(-500, 0));
    await tester.pumpAndSettle();

    // Le geste demande confirmation avant de retirer.
    expect(find.textContaining('pour tous les membres'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Retirer du groupe'));
    await tester.pump();
    await _pumpRealAsync(tester, find.text('Aucune entrée dans ce groupe.'));

    expect(find.text('GitHub'), findsNothing);
    expect(groups.entries, isEmpty);
  });

  testWidgets('la recherche en haut de la vue groupe filtre les entrées', (
    tester,
  ) async {
    await seedGroup();
    await groups.open(server.groups.values.single.id);
    await groups.shareEntry(entry);
    groups.closeGroup();

    await openGroup(tester, 'Family', until: find.text('GitHub'));
    expect(find.byType(SearchBar), findsOneWidget);

    // Rien ne correspond : état « aucun résultat » (et pas « groupe vide »).
    await tester.enterText(find.byType(SearchBar), 'inexistant');
    await tester.pumpAndSettle();
    expect(find.text('GitHub'), findsNothing);
    expect(find.text('Aucun résultat'), findsOneWidget);

    // Le filtre porte sur tous les champs indexables : l'identifiant aussi.
    await tester.enterText(find.byType(SearchBar), 'TEAM');
    await tester.pumpAndSettle();
    expect(find.text('Aucun résultat'), findsNothing);
    expect(find.text('GitHub'), findsOneWidget);

    // La croix vide le champ et réaffiche tout le coffre du groupe.
    await tester.tap(find.byIcon(Icons.clear));
    await tester.pumpAndSettle();
    expect(find.text('GitHub'), findsOneWidget);
    expect(find.byIcon(Icons.clear), findsNothing);
    expect(groups.entries.map((e) => e.title), ['GitHub']);
  });

  testWidgets('VaultScreen — logo + verrou à gauche, plus d\'icône Groupes', (
    tester,
  ) async {
    final sync = await pumpVault(tester);
    addTearDown(sync.dispose);

    // Le bouton Verrouiller est passé à gauche, collé au logo : les deux
    // gestes de sortie sont groupés, la droite reste aux indicateurs de sync.
    final leading = find.byType(AppBar);
    expect(
      find.descendant(
        of: leading,
        matching: find.byTooltip('Verrouiller'),
      ),
      findsOneWidget,
    );
    final lockCx = tester.getCenter(find.byTooltip('Verrouiller')).dx;
    final logoCx = tester.getCenter(find.byType(Image)).dx;
    expect(lockCx, greaterThan(logoCx));
    // Les groupes sont dans la barre du bas, plus dans la barre du haut.
    expect(find.byIcon(Icons.groups_outlined), findsNothing);
  });

  testWidgets('« Partager dans un groupe… » copie l\'entrée et la tague', (
    tester,
  ) async {
    await seedGroup();

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<VaultController>.value(value: vault),
          ChangeNotifierProvider<GroupController>.value(value: groups),
        ],
        child: testApp(EntryDetailScreen(entry: entry)),
      ),
    );
    await tester.pumpAndSettle();

    // Menu de l'entrée → « Partager dans un groupe… ».
    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Partager dans un groupe…'));
    await tester.pumpAndSettle();

    // Le dialogue liste les groupes du compte (chargés à la volée).
    expect(find.text('Family'), findsOneWidget);
    await tester.tap(find.text('Family'));
    await tester.pump();
    // Le partage fait de vraies E/S (sauvegarde du coffre personnel pour le
    // tag) : on alterne fenêtres `runAsync` (event loop réel) et `pump`
    // jusqu'à ce que le message de confirmation apparaisse.
    await _pumpRealAsync(tester, find.text('Partagé dans « Family ».'));
    // La copie est dans le coffre du groupe (poussée au serveur)…
    expect(groups.entries.single.title, 'GitHub');
    expect(groups.entries.single.username, 'team');
    expect(groups.entries.single.password, 'hunter2');
    expect(server.groups.values.single.version, greaterThan(1));
    expect(find.text('Partagé dans « Family ».'), findsOneWidget);

    // … et l'entrée personnelle porte le tag de provenance.
    expect(entry.tags, contains('partagé:Family'));

    // Le tag est écrit par une sauvegarde différée (400 ms,
    // `VaultController.scheduleSave`) : on la vide ici, sinon flutter_test
    // échoue en fin de test sur un timer encore en attente.
    await tester.runAsync(() => vault.save());
    await tester.pump();
  });

  test('pruneSharedTags removes only orphaned partagé tags', () async {
    // Marquage de partage + tag normal mélangés : seul le `partagé:` dont le
    // groupe n'existe plus doit partir (sinon l'entrée afficherait un
    // partage fantôme après suppression/départ du groupe).
    entry.tags = 'boss, partagé:Family, partagé:OldGroup';

    await vault.pruneSharedTags({'Family'});
    expect(entry.tags.split(RegExp(r'[,.]\s*|\s+')),
        containsAll(<String>['boss', 'partagé:Family']));
    expect(entry.tags, isNot(contains('OldGroup')));

    // Plus aucun groupe connu : tous les tags de partage partent, les autres
    // restent.
    await vault.pruneSharedTags({});
    expect(entry.tags, isNot(contains('partagé:')));
    expect(entry.tags, contains('boss'));

    // Sauvegarde différée : on la vide pour ne pas laisser de timer en vol.
    await vault.save();
  });

  testWidgets('GroupsScreen — rejoindre avec un code', (tester) async {
    // Le compte est membre du groupe (côté serveur) mais n'a pas la clé : elle
    // arrive par le code de partage.
    final code = await seedGroup(ownerEmail: 'bob@x.com', withKey: false);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<VaultController>.value(value: vault),
          ChangeNotifierProvider<GroupController>.value(value: groups),
        ],
        child: testApp(const GroupsScreen()),
      ),
    );
    await tester.pumpAndSettle();
    // Le groupe du serveur est déjà listé ; c'est la clé qui manque.
    expect(find.text('Family'), findsOneWidget);

    // AppBar → « Rejoindre » (icône QR).
    await tester.tap(find.byIcon(Icons.qr_code_scanner));
    await tester.pumpAndSettle();
    expect(find.text('Rejoindre un groupe'), findsOneWidget);

    await tester.enterText(find.byType(TextField), code.encode());
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Rejoindre'));
    await tester.pumpAndSettle();

    // Le groupe apparaît dans la liste, et la clé est mémorisée.
    expect(find.text('Family'), findsOneWidget);
    expect(store.values.containsKey('group.${code.groupId}.key'), isTrue);
  });

  testWidgets('créer un groupe affiche son QR (aucun scan demandé)', (
    tester,
  ) async {
    // Régression : le créateur possède la clé qu'il vient de générer — l'app
    // ne doit pas lui demander de scanner le QR de son propre groupe.
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<VaultController>.value(value: vault),
          ChangeNotifierProvider<GroupController>.value(value: groups),
        ],
        child: testApp(const GroupsScreen()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.add));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Family');
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Créer'));
    await tester.pump();
    await _pumpRealAsync(tester, find.byType(QrImageView));

    // Le QR du groupe s'ouvre tout seul, avec le code en clair dessous.
    expect(find.byType(QrImageView), findsOneWidget);
    final code = await groups.storedCode(server.groups.keys.single);
    expect(code, isNotNull, reason: 'le créateur garde K_g');
    expect(find.text(code!.encode()), findsOneWidget);

    // Fermer puis ouvrir le groupe : il s'ouvre, sans demande de scan.
    await tester.tap(find.widgetWithText(FilledButton, 'Terminé'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Family'));
    await tester.pump();
    await _pumpRealAsync(tester, find.text('Aucune entrée dans ce groupe.'));
    expect(find.text('Aucune entrée dans ce groupe.'), findsOneWidget);
    expect(find.text('Aucune clé pour ce groupe : scannez le QR du propriétaire.'),
        findsNothing);
  });

  testWidgets('GroupsScreen — sur mobile, le scan est le chemin principal', (
    tester,
  ) async {
    await seedGroup(ownerEmail: 'bob@x.com', withKey: false);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<VaultController>.value(value: vault),
          ChangeNotifierProvider<GroupController>.value(value: groups),
        ],
        child: testApp(const GroupsScreen()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.qr_code_scanner));
    await tester.pumpAndSettle();

    // Bouton plein largeur au-dessus du champ (le collage reste possible).
    expect(
      find.widgetWithText(FilledButton, 'Scanner un QR code'),
      findsOneWidget,
    );
    expect(find.byType(TextField), findsOneWidget);
  });

  testWidgets('Groupes — le QR de partage s\'agrandit d\'un tap', (
    tester,
  ) async {
    await seedGroup();

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<VaultController>.value(value: vault),
          ChangeNotifierProvider<GroupController>.value(value: groups),
        ],
        child: testApp(const GroupsScreen()),
      ),
    );
    await tester.pumpAndSettle();

    // Menu du groupe → « QR de partage ».
    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
    await tester.tap(find.text('QR de partage'));
    await tester.pumpAndSettle();
    expect(find.byType(QrImageView), findsOneWidget);

    // Tap sur le QR → plein écran (fond blanc, QR agrandi).
    await tester.tap(find.byType(QrImageView));
    await tester.pumpAndSettle();
    // Page plein écran : le nom du groupe en titre, une croix, un grand QR.
    expect(find.widgetWithText(AppBar, 'Family'), findsOneWidget);
    expect(find.byIcon(Icons.close), findsOneWidget);
    expect(find.byType(QrImageView), findsOneWidget);
  });

  testWidgets('QR de partage — QR et code visibles sur un petit écran', (
    tester,
  ) async {
    // Fenêtre de téléphone : le dialogue doit tenir (QR non coupé) et le code
    // en clair rester lisible sous le QR (recopie à la main sur desktop).
    tester.view.physicalSize = const Size(400, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final code = await seedGroup();

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<VaultController>.value(value: vault),
          ChangeNotifierProvider<GroupController>.value(value: groups),
        ],
        child: testApp(const GroupsScreen()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
    await tester.tap(find.text('QR de partage'));
    await tester.pumpAndSettle();

    expect(find.byType(QrImageView), findsOneWidget);
    // Le code complet est affiché (sélectionnable) sous le QR.
    expect(find.text(code.encode()), findsOneWidget);
    // Rien n'est coupé : la page ne débordait pas.
    expect(tester.takeException(), isNull);
  });

  testWidgets('GroupsScreen — un code illisible ne rejoint rien', (
    tester,
  ) async {
    await seedGroup(ownerEmail: 'bob@x.com', withKey: false);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<VaultController>.value(value: vault),
          ChangeNotifierProvider<GroupController>.value(value: groups),
        ],
        child: testApp(const GroupsScreen()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.qr_code_scanner));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'PAS UN CODE');
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Rejoindre'));
    await tester.pumpAndSettle();

    // Le détail technique (longueur du code) est ajouté entre parenthèses,
    // comme `vaultErrorText` le fait pour les erreurs du coffre.
    expect(
      find.textContaining('Code illisible.'),
      findsOneWidget,
      reason: 'message traduit + détail technique entre parenthèses',
    );
    expect(store.values, isEmpty, reason: 'aucune clé ne doit être gardée');
  });
}
