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

import 'support/fast_config.dart';
import 'support/temp_dir.dart';

/// Settings screen: the AMOLED theme is part of the theme list (not a separate
/// checkbox), and the footer no longer boasts "100 % PQC".
void main() {
  late Directory tempDir;
  late VaultController vault;
  late Settings settings;
  late SyncService sync;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('magicpassword-settings');
    final file = File(p.join(tempDir.path, 'test.mpvault'));
    final created = await VaultFile.create('master', config: fastConfig);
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
    // Tall screen: the whole setting is rendered without scrolling, so the
    // footer is reachable with a plain finder.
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

  testWidgets('the theme list contains "Sombre AMOLED"', (tester) async {
    await pumpSettings(tester);

    // A single "Theme" entry: no separate AMOLED checkbox.
    expect(find.text('Sombre AMOLED'), findsNothing);
    // Biométrie + vérification des fuites (opt-in) : pas de case AMOLED
    // séparée — le thème vit dans le menu déroulant ci-dessous.
    expect(find.byType(SwitchListTile), findsNWidgets(2));

    await tester.tap(find.byType(DropdownButton<AppThemeMode>));
    await tester.pumpAndSettle();
    expect(find.text('Sombre AMOLED'), findsOneWidget);
    expect(find.text('Clair'), findsOneWidget);
    expect(find.text('Sombre'), findsOneWidget);

    // Selecting AMOLED switches the theme (dark mode, black surfaces).
    await tester.tap(find.text('Sombre AMOLED'));
    await tester.pumpAndSettle();
    expect(settings.theme, AppThemeMode.amoled);
    expect(settings.themeMode, ThemeMode.dark);
    expect(settings.amoled, isTrue);
    expect(find.text('Sombre AMOLED'), findsOneWidget); // shown collapsed
  });

  testWidgets('no marketing footer (neither PQC nor GPL-3.0)', (tester) async {
    await pumpSettings(tester);
    expect(find.textContaining('100 % PQC'), findsNothing);
    expect(find.textContaining('100% PQC'), findsNothing);
    expect(find.textContaining('offline-first'), findsNothing);
    expect(find.textContaining('GPL-3.0'), findsNothing);
  });
}
