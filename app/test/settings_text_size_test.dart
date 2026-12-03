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
import 'package:magicpassword/state/settings.dart';
import 'package:magicpassword/state/vault_controller.dart';
import 'package:magicpassword/sync/sync_service.dart';
import 'package:magicpassword/ui/settings_screen.dart';
import 'package:magicpassword/ui/text_scale.dart';

import 'support/temp_dir.dart';

/// Réglage « Taille du texte » (Apparence) : pas de 10 %, borné, persisté, et
/// appliqué par-dessus la mise à l'échelle du système.
const _fastConfig = VaultConfig(kdfMemoryKiB: 16 * 1024);

void main() {
  group('Settings.textScale', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('part de 100 %, avance et recule par pas de 10 %', () async {
      final settings = await Settings.load();
      expect(settings.textScale, 1);
      expect(settings.textScalePercent, 100);

      settings.increaseTextScale();
      expect(settings.textScalePercent, 110);
      settings.increaseTextScale();
      expect(settings.textScalePercent, 120);
      settings.decreaseTextScale();
      expect(settings.textScalePercent, 110);

      // Pas exacts : pas de 1.2000000000000002 après plusieurs allers-retours.
      for (var i = 0; i < 3; i++) {
        settings.decreaseTextScale();
      }
      expect(settings.textScale, 0.8);
    });

    test('borné entre 80 % et 150 %', () async {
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

    test('persisté, et relu (valeur corrompue → taille normale)', () async {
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
    test("multiplie l'échelle du système au lieu de la remplacer", () {
      // Système à 130 % + réglage app à 120 % : 10 px → 15,6 px.
      const scaler = ScaledTextScaler(TextScaler.linear(1.3), 1.2);
      expect(scaler.scale(10), closeTo(15.6, 1e-9));
      expect(scaler.textScaleFactor, closeTo(1.56, 1e-9));

      // Identité quand le réglage est neutre.
      const neutral = ScaledTextScaler(TextScaler.linear(1.3), 1);
      expect(neutral.scale(10), closeTo(13, 1e-9));
      expect(neutral, const ScaledTextScaler(TextScaler.linear(1.3), 1));
      expect(neutral, isNot(const ScaledTextScaler(TextScaler.linear(1.3), 1.1)));
    });
  });

  group('application', () {
    late Directory tempDir;
    late VaultController vault;
    late Settings settings;
    late SyncService sync;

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
    });

    tearDown(() async => deleteTempDir(tempDir));

    Future<void> pumpApp(WidgetTester tester) async {
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<Settings>.value(value: settings),
            ChangeNotifierProvider<VaultController>.value(value: vault),
            ChangeNotifierProvider<SyncService>.value(value: sync),
          ],
          child: const MagicPasswordApp(),
        ),
      );
      await tester.pumpAndSettle();
    }

    /// Échelle de texte effective dans le sous-arbre donné.
    double scale(WidgetTester tester, Finder finder) =>
        MediaQuery.textScalerOf(tester.element(finder)).scale(10);

    testWidgets('la taille réglée s’applique à tout l’écran', (tester) async {
      await pumpApp(tester);
      final probe = find.byType(Scaffold).first;
      expect(scale(tester, probe), closeTo(10, 1e-9));

      settings.textScale = 1.3;
      await tester.pumpAndSettle();
      expect(scale(tester, probe), closeTo(13, 1e-9));
    });

    testWidgets('les boutons −/+ des réglages changent la taille', (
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

      // Bornes : le bouton se désactive, il ne déborde pas du pas.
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
