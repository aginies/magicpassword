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
import 'package:magicpassword/sync/sync_service.dart';
import 'package:magicpassword/ui/settings_screen.dart';
import 'package:magicpassword/ui/text_scale.dart';

import 'support/temp_dir.dart';

/// "Text size" setting (Appearance): 10 % steps, clamped, persisted, and applied
/// on top of the system scaling.
const _fastConfig = VaultConfig(kdfMemoryKiB: 16 * 1024);

void main() {
  group('Settings.textScale', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('starts at 100 %, goes up and down in 10 % steps', () async {
      final settings = await Settings.load();
      expect(settings.textScale, 1);
      expect(settings.textScalePercent, 100);

      settings.increaseTextScale();
      expect(settings.textScalePercent, 110);
      settings.increaseTextScale();
      expect(settings.textScalePercent, 120);
      settings.decreaseTextScale();
      expect(settings.textScalePercent, 110);

      // Exact steps: no 1.2000000000000002 after several round trips.
      for (var i = 0; i < 3; i++) {
        settings.decreaseTextScale();
      }
      expect(settings.textScale, 0.8);
    });

    test('clamped between 80 % and 150 %', () async {
      final settings = await Settings.load();
      settings.textScale = 5;
      expect(settings.textScale, Settings.textScaleMax);
      expect(settings.canIncreaseTextScale, isFalse);
      settings.increaseTextScale();
      expect(settings.textScale, Settings.textScaleMax);

      settings.textScale = 0.1;
      expect(settings.textScale, Settings.textScaleMin);
      expect(settings.canDecreaseTextScale, isFalse);
      settings.decreaseTextScale();
      expect(settings.textScale, Settings.textScaleMin);
    });

    test('persisted and read back (corrupted value → normal size)', () async {
      final settings = await Settings.load();
      settings.textScale = 1.3;
      expect((await Settings.load()).textScale, 1.3);

      SharedPreferences.setMockInitialValues({'text_scale': 42.0});
      expect((await Settings.load()).textScale, 1);
      SharedPreferences.setMockInitialValues({'text_scale': double.nan});
      expect((await Settings.load()).textScale, 1);
    });
  });

  group('ScaledTextScaler', () {
    test('multiplies the system scale instead of replacing it', () {
      // System at 130 % + app setting at 120 %: 10 px → 15.6 px.
      const scaler = ScaledTextScaler(TextScaler.linear(1.3), 1.2);
      expect(scaler.scale(10), closeTo(15.6, 1e-9));
      expect(scaler.textScaleFactor, closeTo(1.56, 1e-9));

      // Identity when the setting is neutral.
      const neutral = ScaledTextScaler(TextScaler.linear(1.3), 1);
      expect(neutral.scale(10), closeTo(13, 1e-9));
      expect(neutral, const ScaledTextScaler(TextScaler.linear(1.3), 1));
      expect(
        neutral,
        isNot(const ScaledTextScaler(TextScaler.linear(1.3), 1.1)),
      );
    });
  });

  group('application', () {
    late Directory tempDir;
    late VaultController vault;
    late Settings settings;
    late SyncService sync;
    late GroupController groups;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      tempDir = await Directory.systemTemp.createTemp('magicpassword-textsize');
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
      // L'onglet « Groupes » du shell construit GroupsScreen dès le premier
      // frame (IndexedStack) : son contrôleur doit exister.
      groups = GroupController(
        clientFactory: sync.openGroupClient,
        selfEmail: () => sync.email,
      );
    });

    tearDown(() async {
      groups.dispose();
      await deleteTempDir(tempDir);
    });

    Future<void> pumpApp(WidgetTester tester) async {
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<Settings>.value(value: settings),
            ChangeNotifierProvider<VaultController>.value(value: vault),
            ChangeNotifierProvider<SyncService>.value(value: sync),
            ChangeNotifierProvider<GroupController>.value(value: groups),
          ],
          child: const MagicPasswordApp(),
        ),
      );
      await tester.pumpAndSettle();
    }

    /// Effective text scale in the given subtree.
    double scale(WidgetTester tester, Finder finder) =>
        MediaQuery.textScalerOf(tester.element(finder)).scale(10);

    testWidgets('the chosen size applies to the whole screen', (tester) async {
      await pumpApp(tester);
      final probe = find.byType(Scaffold).first;
      expect(scale(tester, probe), closeTo(10, 1e-9));

      settings.textScale = 1.3;
      await tester.pumpAndSettle();
      expect(scale(tester, probe), closeTo(13, 1e-9));
    });

    testWidgets('the −/+ buttons of the settings change the size', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1000, 4000);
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
            home: const SettingsScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Taille du texte'), findsOneWidget);
      expect(find.text('100 %'), findsOneWidget);

      await tester.tap(find.byTooltip('Agrandir le texte'));
      await tester.pumpAndSettle();
      expect(settings.textScalePercent, 110);
      expect(find.text('110 %'), findsOneWidget);

      await tester.tap(find.byTooltip('Réduire le texte'));
      await tester.pumpAndSettle();
      expect(find.text('100 %'), findsOneWidget);

      // Bounds: the button is disabled, it does not go past the step.
      settings.textScale = Settings.textScaleMin;
      await tester.pumpAndSettle();
      expect(find.text('80 %'), findsOneWidget);
      expect(
        tester
            .widget<IconButton>(
              find.ancestor(
                of: find.byIcon(Icons.remove_circle_outline),
                matching: find.byType(IconButton),
              ),
            )
            .onPressed,
        isNull,
      );
    });
  });
}
