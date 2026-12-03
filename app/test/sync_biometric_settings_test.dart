import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:magicpassword/l10n/app_localizations.dart';
import 'package:magicpassword/l10n/delegates.dart';
import 'package:magicpassword/platform/biometric_backend.dart';
import 'package:magicpassword/state/settings.dart';
import 'package:magicpassword/state/vault_controller.dart';
import 'package:magicpassword/sync/sync_credentials.dart';
import 'package:magicpassword/sync/sync_service.dart';
import 'package:magicpassword/ui/settings_screen.dart';

import 'fakes/fake_biometric_backend.dart';
import 'fakes/fake_secret_store.dart';
import 'support/temp_dir.dart';

/// Réglages : l'interrupteur « Reconnexion par biométrie » demande le mot de
/// passe du compte **une fois** (keystore) et l'oublie quand on le désactive.
final _fastConfig = const VaultConfig(kdfMemoryKiB: 16 * 1024);

void main() {
  late Directory tempDir;
  late Settings settings;
  late VaultController vault;
  late SyncService sync;
  late FakeSecretStore store;
  late FakeBiometricBackend biometric;

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'sync.serverUrl': 'https://srv',
      'sync.email': 'a@b.com',
      'sync.token': 'tok',
    });
    tempDir = await Directory.systemTemp.createTemp('sync-biometric-settings');
    final file = File(p.join(tempDir.path, 'test.mpvault'));
    final created = await VaultFile.create('master', config: _fastConfig);
    await file.writeAsBytes(await created.save(), flush: true);
    vault = VaultController(vaultPath: file.path);
    await vault.unlock('master');
    settings = await Settings.load();
    store = FakeSecretStore();
    biometric = FakeBiometricBackend();
    sync = SyncService(
      vaultPath: vault.vaultPath,
      prefs: await SharedPreferences.getInstance(),
      credentials: SyncCredentials(store: store),
    );
    addTearDown(() => deleteTempDir(tempDir));
  });

  Future<void> pumpSettings(WidgetTester tester) async {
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
          home: SettingsScreen(biometric: biometric),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('activer demande le mot de passe une fois, puis le mémorise', (
    tester,
  ) async {
    await pumpSettings(tester);
    expect(find.text('Reconnexion par biométrie'), findsOneWidget);
    expect(sync.biometricReconnect, false);

    await tester.tap(find.text('Reconnexion par biométrie'));
    await tester.pumpAndSettle();

    // Le mot de passe du compte est demandé (jamais gardé en mémoire au-delà).
    expect(find.text('Mot de passe du compte'), findsOneWidget);
    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      'pw-compte',
    );
    await tester.tap(find.text('Enregistrer'));
    await tester.pumpAndSettle();

    expect(sync.biometricReconnect, true);
    expect(await sync.hasStoredPassword, true);
    expect(store.values, isNotEmpty);
  });

  testWidgets('annuler la saisie laisse le réglage désactivé', (tester) async {
    await pumpSettings(tester);

    await tester.tap(find.text('Reconnexion par biométrie'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Annuler'));
    await tester.pumpAndSettle();

    expect(sync.biometricReconnect, false);
    expect(store.values, isEmpty);
  });

  testWidgets('désactiver oublie le mot de passe mémorisé', (tester) async {
    await pumpSettings(tester);
    sync.biometricReconnect = true;
    await sync.rememberPassword('pw-compte');
    await tester.pumpAndSettle();

    await tester.tap(find.text('Reconnexion par biométrie'));
    await tester.pumpAndSettle();

    expect(sync.biometricReconnect, false);
    expect(store.values, isEmpty);
    expect(await sync.hasStoredPassword, false);
  });

  testWidgets("matériel biométrique absent : pas d'interrupteur", (
    tester,
  ) async {
    biometric.availabilityResult = BiometricAvailability.unavailable;
    await pumpSettings(tester);
    expect(find.text('Reconnexion par biométrie'), findsNothing);
  });
}
