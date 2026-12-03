import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:magicpassword/app.dart';
import 'package:magicpassword/l10n/app_localizations.dart';
import 'package:magicpassword/l10n/delegates.dart';
import 'package:magicpassword/state/group_controller.dart';
import 'package:magicpassword/state/settings.dart';
import 'package:magicpassword/state/vault_controller.dart';
import 'package:magicpassword/sync/group_client.dart';
import 'package:magicpassword/sync/sync_service.dart';
import 'package:magicpassword/ui/widgets/group_code_dialog.dart';

import 'support/fake_group_server.dart';
import 'support/temp_dir.dart';

/// La vue **Groupes de partage** doit suivre les mutations (création, sortie,
/// adhésion) sans qu'on aille-retourne sur un autre onglet.
///
/// Régression : `GroupController` notifiait ses écouteurs pendant la phase de
/// construction (cas du `refresh` déclenché par `didUpdateWidget`), ce qui est
/// refusé par `provider` — l'opération avortait et la liste restait celle
/// d'avant.
void main() {
  late Directory tempDir;
  late FakeGroupServer server;
  late GroupController groups;
  late VaultController vault;
  late Settings settings;
  late SyncService sync;

  const fastConfig = VaultConfig(kdfMemoryKiB: 16 * 1024);

  /// Laisse tourner l'event loop réel (E/S du coffre) puis pompe une frame.
  Future<void> pumpReal(
    WidgetTester tester,
    Finder finder, {
    int steps = 80,
  }) async {
    for (var i = 0; i < steps; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      if (finder.evaluate().isNotEmpty) return;
    }
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    server = FakeGroupServer();
    groups = GroupController(
      clientFactory: () => GroupClient(
        'https://sync.example',
        token: 'tok',
        httpClient: server.client,
      ),
      selfEmail: () => server.selfEmail,
      store: MemorySecretStore(),
      config: fastConfig,
    );
    tempDir = await Directory.systemTemp.createTemp('groups-refresh');
    final file = File(p.join(tempDir.path, 'v.mpvault'));
    final created = await VaultFile.create('master', config: fastConfig);
    await file.writeAsBytes(await created.save(), flush: true);
    vault = VaultController(vaultPath: file.path);
    await vault.unlock('master');
    settings = await Settings.load();
    sync = SyncService(
      vaultPath: vault.vaultPath,
      prefs: await SharedPreferences.getInstance(),
    );
    addTearDown(() => deleteTempDir(tempDir));
  });

  /// Monte le shell déverrouillé et ouvre l'onglet Groupes.
  Future<void> pumpShell(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1000, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<Settings>.value(value: settings),
          ChangeNotifierProvider<VaultController>.value(value: vault),
          ChangeNotifierProvider<SyncService>.value(value: sync),
          ChangeNotifierProvider<GroupController>.value(value: groups),
        ],
        child: MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('fr'),
          home: const UnlockedShell(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.groups_outlined).last);
    await tester.pumpAndSettle();
  }

  /// Ferme le dialogue du code de partage s'il s'est ouvert après création.
  Future<void> closeCodeDialog(WidgetTester tester) async {
    if (find.byType(GroupCodeDialog).evaluate().isEmpty) return;
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Terminé'));
  }

  testWidgets('créer un groupe met la liste à jour sans changer d\'onglet',
      (tester) async {
    await pumpShell(tester);
    expect(groups.groups, isEmpty);

    await tester.tap(find.byIcon(Icons.add));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Ma famille');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Créer'));
    await pumpReal(tester, find.byType(GroupCodeDialog));
    await closeCodeDialog(tester);

    expect(groups.groups.map((g) => g.name), contains('Ma famille'));
    expect(find.widgetWithText(Card, 'Ma famille'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('quitter un groupe le retire de la liste', (tester) async {
    server.addGroup('Ancien groupe');
    await pumpShell(tester);
    await tester.runAsync(() => groups.refresh());
    await tester.pumpAndSettle();
    expect(find.widgetWithText(Card, 'Ancien groupe'), findsOneWidget);

    final id = groups.groups.single.id;
    await tester.runAsync(() => groups.leave(id));
    await tester.pumpAndSettle();

    expect(groups.groups, isEmpty);
    expect(find.widgetWithText(Card, 'Ancien groupe'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('repasser sur l\'onglet Groupes ne lève pas d\'exception',
      (tester) async {
    server.addGroup('Ancien groupe');
    await pumpShell(tester);

    // Réglages puis retour sur Groupes : `didUpdateWidget` déclenche un
    // `refresh()` — c'est là que la notification tombait pendant la
    // construction.
    await tester.tap(find.byIcon(Icons.settings_outlined));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.groups_outlined).last);
    await tester.pumpAndSettle();
    await pumpReal(tester, find.widgetWithText(Card, 'Ancien groupe'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.widgetWithText(Card, 'Ancien groupe'), findsOneWidget);
  });
}
