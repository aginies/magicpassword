// « Récupérer un coffre existant » à la première ouverture (UnlockScreen →
// dialogue `_ServerRecoverDialog`) : le flux qui connecte un serveur de sync
// **sans créer de coffre d'abord** — login, téléchargement du blob chiffré
// (qui remplace le fichier local), déverrouillage avec le mot de passe maître.
//
// Couvre : récupération réussie (coffre déverrouillé + fichier local écrit),
// mot de passe maître erroné (dialogue ouvert, coffre verrouillé), serveur
// sans coffre (erreur explicite, aucun fichier écrit). Serveur = `MockClient`
// (aucun socket), coffre réel créé avec le KDF allégé des tests.
//
// Usage: flutter test test/unlock_recover_test.dart

import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:magicpassword/state/settings.dart';
import 'package:magicpassword/state/vault_controller.dart';
import 'package:magicpassword/sync/sync_client.dart';
import 'package:magicpassword/sync/sync_service.dart';
import 'package:magicpassword/ui/unlock_screen.dart';

import 'support/fast_config.dart';
import 'support/pump.dart';
import 'support/temp_dir.dart';

void main() {
  late Directory tempDir;
  late String vaultPath;
  late List<int> vaultBytes;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('unlock-recover');
    vaultPath = '${tempDir.path}/recovered.mpvault';
    final created = await VaultFile.create('master-pw', config: fastConfig);
    vaultBytes = await created.save();
  });

  tearDown(() => deleteTempDir(tempDir));

  /// Serveur de sync en mémoire : login + (éventuellement) coffre.
  /// `hasVault=false` → le compte n'a pas de coffre côté serveur (404) ;
  /// `loginOk=false` → identifiants refusés (401).
  http.Client fakeServer({bool hasVault = true, bool loginOk = true}) {
    return MockClient((request) async {
      final path = request.url.path;
      if (path == '/api/login') {
        return loginOk
            ? http.Response('{"token":"tok"}', 200)
            : http.Response('{"error":"invalid credentials"}', 401);
      }
      if (!hasVault) {
        return http.Response('{"error":"no vault"}', 404);
      }
      if (path == '/api/vault/meta') {
        return http.Response(
          jsonEncode({
            'version': 3,
            'timestamp': 1893456000000,
            'checksum': 'abc',
            'size': vaultBytes.length,
          }),
          200,
        );
      }
      if (path == '/api/vault') {
        return http.Response(
          jsonEncode({
            'blob': base64Encode(vaultBytes),
            'version': 3,
            'timestamp': 1893456000000,
            'checksum': 'abc',
          }),
          200,
        );
      }
      return http.Response('{"error":"not found"}', 404);
    });
  }

  /// Monte l'UnlockScreen (mode création : le fichier local n'existe pas)
  /// avec un serveur factice ; renvoie le contrôleur du coffre.
  Future<VaultController> pumpUnlock(
    WidgetTester tester, {
    bool hasVault = true,
    bool loginOk = true,
  }) async {
    SharedPreferences.setMockInitialValues({});
    final settings = await Settings.load();
    final vault = VaultController(vaultPath: vaultPath);
    final prefs = await SharedPreferences.getInstance();
    final sync = SyncService(
      vaultPath: vaultPath,
      prefs: prefs,
      clientFactory: (_) => SyncClient(
        'http://127.0.0.1:1',
        httpClient: fakeServer(hasVault: hasVault, loginOk: loginOk),
      ),
    );
    addTearDown(sync.dispose);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<Settings>.value(value: settings),
          ChangeNotifierProvider<VaultController>.value(value: vault),
          ChangeNotifierProvider<SyncService>.value(value: sync),
        ],
        child: testApp(const UnlockScreen()),
      ),
    );
    await tester.pumpAndSettle();
    return vault;
  }

  /// Remplit les quatre champs du dialogue (restreints à l'`AlertDialog` :
  /// l'écran derrière porte déjà ses propres champs mot de passe).
  Future<void> fillDialog(
    WidgetTester tester, {
    String masterPw = 'master-pw',
  }) async {
    final fields = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(TextField),
    );
    await tester.enterText(fields.at(0), 'http://127.0.0.1:1');
    await tester.enterText(fields.at(1), 'me@x.com');
    await tester.enterText(fields.at(2), 'server-pw');
    await tester.enterText(fields.at(3), masterPw);
  }

  Future<void> openDialog(WidgetTester tester) async {
    await tester.tap(find.text('Récupérer un coffre existant'));
    await tester.pumpAndSettle();
    expect(find.text('Récupérer depuis un serveur'), findsOneWidget);
  }

  /// Alterne fenêtres `runAsync` (event loop réel : E/S dart:io du pull et
  /// du déverrouillage) et `pump` (microtasks fake : la chaîne du dialogue)
  /// jusqu'à [done] — même motif que `_pumpRealAsync` de
  /// group_share_widget_test : ni l'un ni l'autre seul ne fait avancer la
  /// chaîne complète (et `pumpAndSettle` n'y parvient jamais : la sonde
  /// biométrique D-Bus suspendue de `_init` recadre des frames sans fin).
  Future<void> pumpUntilDone(
    WidgetTester tester,
    bool Function() done, {
    int steps = 60,
  }) async {
    for (var i = 0; i < steps; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      if (done()) return;
    }
  }

  testWidgets('recovers the server vault and unlocks it', (tester) async {
    final vault = await pumpUnlock(tester);
    // Première ouverture : mode création — l'option « récupérer » est proposée.
    expect(find.text('Récupérer un coffre existant'), findsOneWidget);

    await openDialog(tester);
    await fillDialog(tester);
    await tester.tap(find.text('Récupérer'));
    await pumpUntilDone(tester, () => vault.isUnlocked);

    expect(vault.isUnlocked, isTrue);
    expect(File(vaultPath).existsSync(), isTrue);
  });

  testWidgets('wrong master password: dialog stays open, vault locked',
      (tester) async {
    final vault = await pumpUnlock(tester);
    await openDialog(tester);
    await fillDialog(tester, masterPw: 'wrong');
    await tester.tap(find.text('Récupérer'));
    await pumpUntilDone(
      tester,
      () => find.text('Mot de passe incorrect.').evaluate().isNotEmpty,
    );

    expect(vault.isUnlocked, isFalse);
    // Le dialogue reste ouvert (champs conservés) avec l'erreur traduite.
    expect(find.text('Récupérer depuis un serveur'), findsOneWidget);
    expect(find.text('Mot de passe incorrect.'), findsOneWidget);
  });

  testWidgets('server without a vault: clear error, nothing written',
      (tester) async {
    final vault = await pumpUnlock(tester, hasVault: false);
    await openDialog(tester);
    await fillDialog(tester);
    await tester.tap(find.text('Récupérer'));
    await tester.pumpAndSettle();

    expect(vault.isUnlocked, isFalse);
    expect(
      find.textContaining('Aucun coffre sur ce serveur'),
      findsOneWidget,
    );
    expect(File(vaultPath).existsSync(), isFalse);
  });

  testWidgets('refused login: server error shown, vault locked',
      (tester) async {
    final vault = await pumpUnlock(tester, loginOk: false);
    await openDialog(tester);
    await fillDialog(tester);
    await tester.tap(find.text('Récupérer'));
    await tester.pumpAndSettle();

    expect(vault.isUnlocked, isFalse);
    // Le message du serveur remonte tel quel (champ `error` du corps JSON,
    // voir [SyncTransport.requireOk]) dans le dialogue, qui reste ouvert.
    expect(find.text('Récupérer depuis un serveur'), findsOneWidget);
    expect(find.text('invalid credentials'), findsOneWidget);
  });
}