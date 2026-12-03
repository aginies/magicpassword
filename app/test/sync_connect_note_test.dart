import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:magicpassword/l10n/app_localizations.dart';
import 'package:magicpassword/l10n/delegates.dart';
import 'package:magicpassword/state/settings.dart';
import 'package:magicpassword/state/vault_controller.dart';
import 'package:magicpassword/sync/sync_service.dart';
import 'package:magicpassword/ui/settings_screen.dart';

import 'fakes/fake_biometric_backend.dart';
import 'support/temp_dir.dart';

/// Le dialogue « Se connecter » au serveur de sync avertit que le mot de passe
/// maître qui déverrouille le coffre après la synchro est celui du coffre
/// **du serveur** (il peut différer de celui du compte, et de celui du coffre
/// local).
final _fastConfig = const VaultConfig(kdfMemoryKiB: 16 * 1024);

void main() {
  late Directory tempDir;
  late Settings settings;
  late VaultController vault;
  late SyncService sync;

  setUp(() async {
    // Aucune synchro configurée : la tuile « Se connecter » est affichée.
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('sync-connect-note');
    final file = File(p.join(tempDir.path, 'test.mpvault'));
    final created = await VaultFile.create('master', config: _fastConfig);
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

  Future<void> pumpSettings(WidgetTester tester, {Size? size}) async {
    tester.view.physicalSize = size ?? const Size(1000, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<Settings>.value(value: settings),
          ChangeNotifierProvider<VaultController>.value(value: vault),
          ChangeNotifierProvider<SyncService>.value(value: sync),
        ],
        child: MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('fr'),
          home: SettingsScreen(biometric: FakeBiometricBackend()),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('le dialogue de connexion dit quel mot de passe déverrouille le '
      'coffre', (tester) async {
    await pumpSettings(tester);
    expect(find.text('Se connecter'), findsOneWidget);

    await tester.tap(find.text('Se connecter'));
    await tester.pumpAndSettle();

    final dialog = find.byType(AlertDialog);
    expect(dialog, findsOneWidget);
    expect(
      find.descendant(
        of: dialog,
        matching: find.text('Mot de passe maître et serveur'),
      ),
      findsOneWidget,
    );
    // Le point clé : c'est le mot de passe du coffre **du serveur** qui
    // s'applique après la synchro — donc celui changé depuis un autre appareil.
    expect(
      find.descendant(
        of: dialog,
        matching: find.textContaining('celui du serveur'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: dialog,
        matching: find.textContaining('irrécupérable'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('la note tient dans une petite fenêtre (pas de débordement)', (
    tester,
  ) async {
    await pumpSettings(tester, size: const Size(900, 500));

    // Fenêtre courte : la tuile est plus bas dans la liste des réglages.
    final connect = find.text('Se connecter');
    await tester.scrollUntilVisible(
      connect,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(connect);
    await tester.pumpAndSettle();

    expect(find.text('Mot de passe maître et serveur'), findsOneWidget);
    // Le contenu du dialogue est défilable : aucun débordement de mise en page.
    expect(tester.takeException(), isNull);
  });
}
