import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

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

/// Ligne « Taille du coffre » des réglages (section Données) : jauge avec
/// pourcentage, utilisé/restant face au plafond de synchro
/// ([maxVaultBlobBytes]).
void main() {
  late Directory tempDir;
  late VaultController vault;
  late Settings settings;
  late SyncService sync;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('magicpassword-vaultsize');
    final file = File(p.join(tempDir.path, 'vault.mpvault'));
    final created = await VaultFile.create('master', config: fastConfig);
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
    // Écran haut : la section Données est visible sans défilement.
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

  testWidgets('shows the size, the percentage and the sync limit', (
    tester,
  ) async {
    await pumpSettings(tester);

    expect(find.text('Taille du coffre'), findsOneWidget);
    // Ligne de détail : « … utilisés — … restants (limite de synchro : 16 Mo). »
    expect(find.textContaining('utilisés'), findsOneWidget);
    expect(find.textContaining('16 Mo'), findsOneWidget);
    // La jauge est présente.
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
  });

  testWidgets('the percentage follows the saved blob size', (tester) async {
    await pumpSettings(tester);
    // Coffre vide : ~2 Ko sur 16 Mio → 0 %.
    expect(find.text('0 %'), findsOneWidget);

    // Une pièce jointe de 200 Ko (octets aléatoires : incompressibles, le
    // blob grossit de la taille exacte) : le pourcentage passe à 1 %.
    // I/O réelles : la zone FakeAsync de testWidgets ne les compléterait
    // pas (voir flutter_test_config.dart).
    await tester.runAsync(() async {
      final entry = await vault.addEntry(
        EntryDraft.fromFields({EntryField.title: 'E'}),
      );
      final rnd = Random(7);
      await vault.setAttachment(
        entry,
        'img.png',
        Uint8List.fromList(
          Iterable<int>.generate(200 * 1024, (_) => rnd.nextInt(256)).toList(),
        ),
      );
    });
    await tester.pumpAndSettle();
    expect(find.text('1 %'), findsOneWidget);
  });
}
