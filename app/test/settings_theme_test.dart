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

import 'support/temp_dir.dart';

/// Écran Réglages : le thème AMOLED fait partie de la liste des thèmes (et non
/// d'une case à cocher séparée), et le pied de page ne claironne plus
/// « 100 % PQC ».
final _fastConfig = const VaultConfig(kdfMemoryKiB: 16 * 1024);

void main() {
  late Directory tempDir;
  late VaultController vault;
  late Settings settings;
  late SyncService sync;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('magicpassword-settings');
    final file = File(p.join(tempDir.path, 'test.mpvault'));
    final created = await VaultFile.create('master', config: _fastConfig);
    created.rootGroup.createEntry()
      ..title = 'GitHub'
      ..password = 'pw-1';
    await file.writeAsBytes(await created.save(), flush: true);
    vault = VaultController(vaultPath: file.path);
    await vault.unlock('master');
    settings = await Settings.load();
    sync = SyncService(
      vaultPath: vault.vaultPath,
      prefs: await SharedPreferences.getInstance(),
    );
  });

  tearDown(() async => deleteTempDir(tempDir));

  Future<void> pumpSettings(WidgetTester tester) async {
    // Écran haut : tout le réglage est rendu sans défilement, donc le pied de
    // page est atteignable par un simple finder.
    tester.view.physicalSize = const Size(1000, 4000);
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
          home: const SettingsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('la liste des thèmes contient « Sombre AMOLED »', (tester) async {
    await pumpSettings(tester);

    // Une seule entrée « Thème » : pas de case à cocher AMOLED séparée.
    expect(find.text('Sombre AMOLED'), findsNothing);
    expect(find.byType(SwitchListTile), findsOneWidget); // biométrie seule

    await tester.tap(find.byType(DropdownButton<AppThemeMode>));
    await tester.pumpAndSettle();
    expect(find.text('Sombre AMOLED'), findsOneWidget);
    expect(find.text('Clair'), findsOneWidget);
    expect(find.text('Sombre'), findsOneWidget);

    // Sélectionner l'AMOLED bascule le thème (mode sombre, surfaces noires).
    await tester.tap(find.text('Sombre AMOLED'));
    await tester.pumpAndSettle();
    expect(settings.theme, AppThemeMode.amoled);
    expect(settings.themeMode, ThemeMode.dark);
    expect(settings.amoled, isTrue);
    expect(find.text('Sombre AMOLED'), findsOneWidget); // affiché replié
  });

  testWidgets('pas de pied de page marketing (ni PQC ni GPL-3.0)', (
    tester,
  ) async {
    await pumpSettings(tester);
    expect(find.textContaining('100 % PQC'), findsNothing);
    expect(find.textContaining('100% PQC'), findsNothing);
    expect(find.textContaining('offline-first'), findsNothing);
    expect(find.textContaining('GPL-3.0'), findsNothing);
  });
}
