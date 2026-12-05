import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:magicpassword/platform/biometric_backend.dart';
import 'package:magicpassword/sync/sync_client.dart';
import 'package:magicpassword/sync/sync_credentials.dart';
import 'package:magicpassword/sync/sync_service.dart';
import 'package:magicpassword/ui/widgets/sync_status.dart';

import 'fakes/fake_biometric_backend.dart';
import 'fakes/fake_secret_store.dart';
import 'support/pump.dart';
import 'support/temp_dir.dart';

/// Top bar: the "Offline" indicator (expired session) is clickable and opens the
/// reconnect dialog — with biometrics when enabled and a password is remembered.
void main() {
  late Directory tempDir;
  late String vaultPath;
  late FakeSecretStore store;
  late FakeBiometricBackend biometric;
  bool loginAccepted = true;

  /// Login pending until completed: lets a test observe the UI *during* the
  /// reconnection (veil, dialog).
  Completer<void>? loginGate;

  /// Simulated server: login, vault (404 on the first pull) and push.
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
    if ((path == '/api/vault' || path == '/api/vault/meta') &&
        request.method == 'GET') {
      return http.Response(
        '{"error":"no vault"}',
        404,
        headers: {'content-type': 'application/json'},
      );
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
    return http.Response(
      '{"error":"not found"}',
      404,
      headers: {'content-type': 'application/json'},
    );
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
      tokens: SyncTokenStore(store: store),
    );
    await tester.pumpWidget(
      ChangeNotifierProvider<SyncService>.value(
        value: sync,
        child: testApp(
          Scaffold(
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

  testWidgets('"Offline" opens the reconnect dialog', (tester) async {
    await pumpStatus(tester);
    expect(find.text('Hors ligne'), findsOneWidget);

    await tester.tap(find.text('Hors ligne'));
    await tester.pumpAndSettle();

    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.text('https://srv'), findsOneWidget);
    // Without the biometric setting: password entry only.
    expect(find.text('Reconnecter par biométrie'), findsNothing);
  });

  testWidgets('active session: the indicator opens nothing', (tester) async {
    await pumpStatus(tester);
    // Session restored from storage: green indicator, no dialog.
    SharedPreferences.setMockInitialValues({
      'sync.serverUrl': 'https://srv',
      'sync.email': 'a@b.com',
      'sync.token': 'tok',
    });
    final sync = await pumpStatus(tester);
    await sync.restoreSession();
    await tester.pumpAndSettle();
    expect(sync.isAuthenticated, true);
    // Le jeton legacy (prefs en clair) a été migré vers le trousseau, et
    // l'ancienne clé prefs supprimée.
    expect(
      await SyncTokenStore(store: store)
          .read(serverUrl: 'https://srv', email: 'a@b.com'),
      'tok',
    );
    final sp = await SharedPreferences.getInstance();
    expect(sp.getString('sync.token'), isNull);

    await tester.tap(find.byType(SyncStatusIndicator));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets(
    'biometrics enabled: the fingerprint reconnects without password',
    (tester) async {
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
    },
  );

  testWidgets('fingerprint denied: message, session not restored', (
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

  testWidgets('remembered password expired: new message, manual entry', (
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
    expect(
      find.textContaining('Le mot de passe enregistré a été refusé'),
      findsOneWidget,
    );
    // The expired secret is forgotten: manual entry stays possible.
    expect(await sync.hasStoredPassword, false);
    expect(find.byType(AlertDialog), findsOneWidget);
  });

  testWidgets('biometric probe that never answers: the dialog still opens', (
    tester,
  ) async {
    final sync = await pumpStatus(tester);
    sync.biometricReconnect = true;
    await sync.rememberPassword('pw');
    // Mute fprintd / locked keyring: `availability()` never returns.
    biometric.availabilityGate = Completer<BiometricAvailability>();

    await tester.tap(find.text('Hors ligne'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    // The dialog is there right away (no wait on the probe) and manual entry
    // stays possible; the fingerprint button, for its part, does not appear.
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.text('Reconnecter par biométrie'), findsNothing);
    await tester.enterText(find.byType(TextField), 'pw');
    await tester.tap(find.text('Se reconnecter').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(sync.isAuthenticated, true);
    // Let the probe timeout (2 s) expire: no orphan timer.
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('reconnecting does not raise the full-screen veil', (
    tester,
  ) async {
    final sync = await pumpStatus(tester);
    loginGate = Completer<void>();

    await tester.tap(find.text('Hors ligne'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'pw');
    await tester.tap(find.text('Se reconnecter').last);
    await tester.pump();

    // During the login the dialog carries the visual feedback (progress
    // button), not a modal veil dimming the whole app — in the AMOLED theme
    // that veil blended into the background and produced a black screen.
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
