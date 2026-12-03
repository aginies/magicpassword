import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import 'package:magicpassword/l10n/app_localizations.dart';
import 'package:magicpassword/l10n/delegates.dart';
import 'package:magicpassword/state/group_controller.dart';
import 'package:magicpassword/state/vault_controller.dart';
import 'package:magicpassword/sync/group_client.dart';
import 'package:magicpassword/ui/entry_detail_screen.dart';
import 'package:magicpassword/ui/groups_screen.dart';

import 'support/fake_group_server.dart';
import 'support/temp_dir.dart';

/// Widget-level tests of the groups UI: partager une entrée depuis le coffre
/// personnel (copie dans le groupe + tag local) et rejoindre un groupe avec un
/// code de partage.
final _fastConfig = const VaultConfig(kdfMemoryKiB: 16 * 1024);

Widget _app(Widget home) {
  return MaterialApp(
    localizationsDelegates: appLocalizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    locale: const Locale('fr'),
    home: home,
  );
}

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
      config: _fastConfig,
    );

    // Coffre personnel réel (KDF rapide) avec une entrée à partager.
    tempDir = await Directory.systemTemp.createTemp('magicpassword-groups');
    final file = File(p.join(tempDir.path, 'test.mpvault'));
    final created = await VaultFile.create('master', config: _fastConfig);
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
      config: _fastConfig,
    );
    group.blob = await groupVault.save();
    group.version = 1;
    group.timestamp = DateTime.now().millisecondsSinceEpoch;
    return code;
  }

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
        child: _app(EntryDetailScreen(entry: entry)),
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
        child: _app(const GroupsScreen()),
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
        child: _app(const GroupsScreen()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.qr_code_scanner));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'PAS UN CODE');
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Rejoindre'));
    await tester.pumpAndSettle();

    expect(find.text('Code illisible.'), findsOneWidget);
    expect(store.values, isEmpty, reason: 'aucune clé ne doit être gardée');
  });
}
