import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:magicpassword/l10n/app_localizations.dart';
import 'package:magicpassword/l10n/delegates.dart';
import 'package:magicpassword/state/settings.dart';
import 'package:magicpassword/state/vault_controller.dart';
import 'package:magicpassword/sync/sync_client.dart';
import 'package:magicpassword/sync/sync_credentials.dart';
import 'package:magicpassword/sync/sync_service.dart';
import 'package:magicpassword/ui/devices_screen.dart';
import 'package:magicpassword/ui/settings_screen.dart';

import 'fakes/fake_secret_store.dart';
import 'support/fast_config.dart';
import 'support/temp_dir.dart';

/// Settings: dedicated « Appareils » group (sync-account sessions) — out of
/// the Sync section, hidden without an active session.
void main() {
  late Directory tempDir;
  late Settings settings;
  late VaultController vault;
  late SyncService sync;
  late FakeSecretStore store;

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'sync.serverUrl': 'https://srv',
      'sync.email': 'a@b.com',
    });
    tempDir = await Directory.systemTemp.createTemp('settings-devices');
    final file = File(p.join(tempDir.path, 'test.mpvault'));
    final created = await VaultFile.create('master', config: fastConfig);
    await file.writeAsBytes(await created.save(), flush: true);
    vault = VaultController(vaultPath: file.path);
    await vault.unlock('master');
    settings = await Settings.load();
    store = FakeSecretStore();
    sync = SyncService(
      vaultPath: vault.vaultPath,
      prefs: await SharedPreferences.getInstance(),
      clientFactory: (url) => SyncClient(
        url,
        httpClient: MockClient((request) async {
          if (request.url.path == '/api/sessions' &&
              request.method == 'GET') {
            return http.Response(
              jsonEncode({
                'sessions': [
                  {
                    'id': 1,
                    'label': 'Mon PC',
                    'created_at': 1760000000000,
                    'expires_at': 1760086400000,
                    'current': true,
                  },
                ],
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          return http.Response('{}', 404);
        }),
      ),
      credentials: SyncCredentials(store: store),
      tokens: SyncTokenStore(store: store),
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
          home: const SettingsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Active session: token in the keystore, read by
  /// `SyncService.restoreSession` (same binding as the mock prefs above).
  Future<void> authenticate() async {
    await store.write(
      'sync_token',
      jsonEncode({
        'serverUrl': 'https://srv',
        'email': 'a@b.com',
        'token': 'tok',
      }),
    );
    expect(await sync.restoreSession(), true);
  }

  testWidgets('active session: dedicated « Appareils » group', (tester) async {
    await authenticate();
    await pumpSettings(tester);

    // The dedicated section, out of « Synchronisation ».
    expect(find.text('Appareils'), findsOneWidget);
    expect(find.text('Vos appareils'), findsOneWidget);
    expect(
      find.text('Sessions connectées à votre compte de synchronisation.'),
      findsOneWidget,
    );

    // Tapping opens the devices screen, which lists the account sessions.
    await tester.tap(find.text('Vos appareils'));
    await tester.pumpAndSettle();
    expect(find.byType(DevicesScreen), findsOneWidget);
    expect(find.text('Mon PC'), findsOneWidget);
  });

  testWidgets('no active session: the « Appareils » group is hidden', (
    tester,
  ) async {
    await pumpSettings(tester);
    expect(find.text('Appareils'), findsNothing);
    expect(find.text('Vos appareils'), findsNothing);
  });
}
