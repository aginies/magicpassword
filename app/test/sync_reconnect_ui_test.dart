import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:magicpassword/l10n/app_localizations.dart';
import 'package:magicpassword/l10n/delegates.dart';
import 'package:magicpassword/platform/biometric_backend.dart';
import 'package:magicpassword/sync/sync_client.dart';
import 'package:magicpassword/sync/sync_credentials.dart';
import 'package:magicpassword/sync/sync_service.dart';
import 'package:magicpassword/ui/widgets/sync_status.dart';

import 'fakes/fake_biometric_backend.dart';
import 'fakes/fake_secret_store.dart';
import 'support/temp_dir.dart';

/// Barre supérieure : l'indicateur « Hors ligne » (session expirée) est
/// cliquable et ouvre le dialogue de reconnexion — avec la biométrie quand elle
/// est activée et qu'un mot de passe est mémorisé.
void main() {
  late Directory tempDir;
  late String vaultPath;
  late FakeSecretStore store;
  late FakeBiometricBackend biometric;
  bool loginAccepted = true;

  /// Login en attente tant qu'il n'est pas complété : permet d'observer l'UI
  /// *pendant* la reconnexion (voile, dialogue).
  Completer<void>? loginGate;

  /// Serveur simulé : login, vault (404 au premier pull) et push.
  http.Client mockClient() => MockClient((request) async {
    final path = request.url.path;
    if (path == '/api/login') {
      final gate = loginGate;
      if (gate != null) await gate.future;
      return loginAccepted
          ? http.Response(
              jsonEncode({'token': 'tok'}),
              200,
              headers: {'content-type': 'application/json'},
            )
          : http.Response(
              jsonEncode({'error': 'invalid credentials'}),
              401,
              headers: {'content-type': 'application/json'},
            );
    }
    if (path == '/api/vault' && request.method == 'GET') {
      return http.Response('{"error":"no vault"}', 404,
          headers: {'content-type': 'application/json'});
    }
    if (path == '/api/vault' && request.method == 'PUT') {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      return http.Response(
        jsonEncode({
          'stored': true,
          'version': body['version'],
          'timestamp': body['timestamp'],
          'checksum': body['checksum'],
        }),
        200,
        headers: {'content-type': 'application/json'},
      );
    }
    return http.Response('{"error":"not found"}', 404,
        headers: {'content-type': 'application/json'});
  });

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('sync-reconnect-ui');
    vaultPath = '${tempDir.path}/vault.mpvault';
    store = FakeSecretStore();
    biometric = FakeBiometricBackend();
    loginAccepted = true;
    SharedPreferences.setMockInitialValues({
      'sync.serverUrl': 'https://srv',
      'sync.email': 'a@b.com',
    });
  });

  tearDown(() async => deleteTempDir(tempDir));

  Future<SyncService> pumpStatus(WidgetTester tester) async {
    final sync = SyncService(
      vaultPath: vaultPath,
      prefs: await SharedPreferences.getInstance(),
      clientFactory: (url) => SyncClient(url, httpClient: mockClient()),
      credentials: SyncCredentials(store: store),
    );
    await tester.pumpWidget(
      ChangeNotifierProvider<SyncService>.value(
        value: sync,
        child: MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('fr'),
          home: Scaffold(
            appBar: AppBar(
              actions: [SyncStatusIndicator(biometric: biometric)],
            ),
            body: const SizedBox.shrink(),
          ),
        ),
      ),
    );
    return sync;
  }

  testWidgets('« Hors ligne » ouvre le dialogue de reconnexion', (tester) async {
    await pumpStatus(tester);
    expect(find.text('Hors ligne'), findsOneWidget);

    await tester.tap(find.text('Hors ligne'));
    await tester.pumpAndSettle();

    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.text('https://srv'), findsOneWidget);
    // Sans réglage biométrique : saisie du mot de passe uniquement.
    expect(find.text('Reconnecter par biométrie'), findsNothing);
  });

  testWidgets("session active : l'indicateur n'ouvre rien", (tester) async {
    await pumpStatus(tester);
    // Session restaurée depuis le stockage : indicateur vert, pas de dialogue.
    SharedPreferences.setMockInitialValues({
      'sync.serverUrl': 'https://srv',
      'sync.email': 'a@b.com',
      'sync.token': 'tok',
    });
    final sync = await pumpStatus(tester);
    await sync.restoreSession();
    await tester.pumpAndSettle();
    expect(sync.isAuthenticated, true);

    await tester.tap(find.byType(SyncStatusIndicator));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets("biométrie activée : l'empreinte reconnecte sans mot de passe", (
    tester,
  ) async {
    final sync = await pumpStatus(tester);
    sync.biometricReconnect = true;
    await sync.rememberPassword('pw');
    await tester.pumpAndSettle();

    await tester.tap(find.text('Hors ligne'));
    await tester.pumpAndSettle();
    expect(find.text('Reconnecter par biométrie'), findsOneWidget);

    await tester.tap(find.text('Reconnecter par biométrie'));
    await tester.pumpAndSettle();

    expect(biometric.authCalls, 1);
    expect(sync.isAuthenticated, true);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('empreinte refusée : message, session non rétablie', (
    tester,
  ) async {
    final sync = await pumpStatus(tester);
    biometric.result = BiometricResult.cancelled;
    sync.biometricReconnect = true;
    await sync.rememberPassword('pw');
    await tester.pumpAndSettle();

    await tester.tap(find.text('Hors ligne'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Reconnecter par biométrie'));
    await tester.pumpAndSettle();

    expect(sync.isAuthenticated, false);
    expect(find.text('Biométrie refusée.'), findsOneWidget);
    expect(find.byType(AlertDialog), findsOneWidget);
  });

  testWidgets('mot de passe mémorisé périmé : nouveau message, saisie', (
    tester,
  ) async {
    final sync = await pumpStatus(tester);
    sync.biometricReconnect = true;
    await sync.rememberPassword('pw');
    loginAccepted = false;
    await tester.pumpAndSettle();

    await tester.tap(find.text('Hors ligne'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Reconnecter par biométrie'));
    await tester.pumpAndSettle();

    expect(sync.isAuthenticated, false);
    expect(find.textContaining('Le mot de passe enregistré a été refusé'),
        findsOneWidget);
    // Le secret périmé est oublié : la saisie manuelle reste possible.
    expect(await sync.hasStoredPassword, false);
    expect(find.byType(AlertDialog), findsOneWidget);
  });

  testWidgets("sonde biométrique qui ne répond pas : le dialogue s'ouvre", (
    tester,
  ) async {
    final sync = await pumpStatus(tester);
    sync.biometricReconnect = true;
    await sync.rememberPassword('pw');
    // fprintd muet / trousseau verrouillé : `availability()` ne rend jamais.
    biometric.availabilityGate = Completer<BiometricAvailability>();

    await tester.tap(find.text('Hors ligne'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    // Le dialogue est là tout de suite (aucune attente de la sonde) et la
    // saisie reste possible ; le bouton empreinte, lui, n'apparaît pas.
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.text('Reconnecter par biométrie'), findsNothing);
    await tester.enterText(find.byType(TextField), 'pw');
    await tester.tap(find.text('Se reconnecter').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(sync.isAuthenticated, true);
    // Laisse expirer le délai de la sonde (2 s) : aucun timer orphelin.
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('la reconnexion ne lève pas le voile plein écran', (
    tester,
  ) async {
    final sync = await pumpStatus(tester);
    loginGate = Completer<void>();

    await tester.tap(find.text('Hors ligne'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'pw');
    await tester.tap(find.text('Se reconnecter').last);
    await tester.pump();

    // Pendant le login : le dialogue porte le retour visuel (bouton en
    // progression), pas un voile modal assombrissant toute l'app — en thème
    // AMOLED, ce voile se confondait avec le fond et donnait un écran noir.
    expect(sync.isBusy, isTrue);
    expect(sync.isSyncBlocking, isFalse);
    expect(find.byType(AlertDialog), findsOneWidget);

    loginGate!.complete();
    loginGate = null;
    await tester.pumpAndSettle();
    expect(sync.isAuthenticated, true);
    expect(sync.isSyncBlocking, isFalse);
    expect(find.byType(AlertDialog), findsNothing);
  });
}
