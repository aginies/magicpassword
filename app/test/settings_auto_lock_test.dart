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

/// Réglage « Auto-verrouillage » : la liste des délais va jusqu'à l'heure
/// (1, 2, 5, 10, 30, 60 min, puis « Jamais » en dernier).
final _fastConfig = const VaultConfig(kdfMemoryKiB: 16 * 1024);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('Settings.autoLockOptions', () {
    test('couvre 10, 30 et 60 minutes, « Jamais » en dernier', () async {
      expect(Settings.autoLockOptions, containsAll(<int>[10, 30, 60]));

      // Les délais montent, « Jamais » (0) ferme la liste.
      final delays = Settings.autoLockOptions
          .where((m) => m != 0)
          .toList(growable: false);
      expect(delays, orderedEquals([...delays]..sort()));
      expect(Settings.autoLockOptions.last, 0);
    });

    test('30 et 60 minutes sont persistées et relues', () async {
      final settings = await Settings.load();
      expect(settings.autoLockMinutes, 2);

      settings.autoLockMinutes = 30;
      expect((await Settings.load()).autoLockMinutes, 30);
      expect(settings.autoLockDuration, const Duration(minutes: 30));

      settings.autoLockMinutes = 60;
      final reloaded = await Settings.load();
      expect(reloaded.autoLockMinutes, 60);
      expect(reloaded.autoLockDuration, const Duration(minutes: 60));
      expect(reloaded.autoLockNever, isFalse);

      settings.autoLockMinutes = 0;
      expect((await Settings.load()).autoLockNever, isTrue);
    });

    test('valeur hors liste (prefs corrompues) → défaut 2 min', () async {
      // 45 n'est pas proposé : garder 45 ferait planter le DropdownButton des
      // réglages (« no item with value »), on retombe sur le défaut.
      SharedPreferences.setMockInitialValues({'auto_lock_minutes': 45});
      expect((await Settings.load()).autoLockMinutes, 2);

      SharedPreferences.setMockInitialValues({'auto_lock_minutes': -7});
      expect((await Settings.load()).autoLockMinutes, 2);
    });
  });

  group('écran Réglages', () {
    late Directory tempDir;
    late VaultController vault;
    late Settings settings;
    late SyncService sync;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      tempDir = await Directory.systemTemp.createTemp('magicpassword-autolock');
      final file = File(p.join(tempDir.path, 'vault.mpvault'));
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
      // Écran haut : la tuile « Auto-verrouillage » est atteignable sans
      // défilement.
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

    testWidgets('le menu propose 10, 30 et 60 minutes', (tester) async {
      await pumpSettings(tester);

      await tester.tap(find.byType(DropdownButton<int>));
      await tester.pumpAndSettle();

      expect(find.text('10 min'), findsOneWidget);
      expect(find.text('30 min'), findsOneWidget);
      expect(find.text('60 min'), findsOneWidget);
      expect(find.text('Jamais'), findsOneWidget);

      // On choisit une heure : le réglage suit et se replie sur « 60 min ».
      await tester.tap(find.text('60 min'));
      await tester.pumpAndSettle();
      expect(settings.autoLockMinutes, 60);
      expect(
        find.descendant(
          of: find.byType(DropdownButton<int>),
          matching: find.text('60 min'),
        ),
        findsOneWidget,
      );
      expect((await Settings.load()).autoLockMinutes, 60);
    });

    testWidgets('une valeur hors liste persistée ne casse pas l’écran', (
      tester,
    ) async {
      // Cas d'un réglage écrit par une version future : le menu n'a pas cette
      // entrée, l'écran doit s'ouvrir quand même (valeur ramenée au défaut).
      // Le setter refuse une valeur hors liste : l'état garde le défaut et le
      // menu s'ouvre normalement.
      settings.autoLockMinutes = 45;
      expect(settings.autoLockMinutes, 2);

      await pumpSettings(tester);

      expect(tester.takeException(), isNull);
      expect(find.text('Auto-verrouillage'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(DropdownButton<int>),
          matching: find.text('2 min'),
        ),
        findsOneWidget,
      );
    });
  });
}
