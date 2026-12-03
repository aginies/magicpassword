import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:magicpassword/sync/sync_client.dart';
import 'package:magicpassword/sync/sync_credentials.dart';
import 'package:magicpassword/sync/sync_service.dart';

import 'fakes/fake_secret_store.dart';
import 'support/temp_dir.dart';

/// Tests du service de sync (serveur simulé, SharedPreferences mock, fichier
/// temporaire).
void main() {
  late Map<String, dynamic> state; // état simulé du serveur
  late Directory tempDir;
  late String vaultPath;
  late SharedPreferences prefs;

  http.Response json(dynamic body, [int status = 200]) => http.Response(
      jsonEncode(body), status, headers: {'content-type': 'application/json'});

  http.Client makeMock() => MockClient((request) async {
        // `state['unreachable']` simule un serveur injoignable (refus de
        // connexion) — pour tester l'indicateur rouge/vert.
        if (state['unreachable'] as bool? ?? false) {
          throw http.ClientException('connection refused');
        }
        final path = request.url.path;
        if (path == '/api/register' || path == '/api/login') {
          // `state['authFails']` simule un serveur injoignable/refusant.
          if (state['authFails'] as bool? ?? false) {
            return json({'error': 'invalid credentials'}, 401);
          }
          return json({'token': 'tok'});
        }
        // Les requêtes authentifiées exigent un jeton valide : le flag
        // `state['tokenValid']` (défaut true) simule l'expiration du jeton.
        final authed = request.headers['authorization'] == 'Bearer tok' &&
            (state['tokenValid'] as bool? ?? true);
        if (path == '/api/vault' && request.method == 'GET') {
          state['pulls'] = (state['pulls'] as int? ?? 0) + 1;
          if (!authed) return json({'error': 'unauthorized'}, 401);
          final v = state['vault'];
          if (v == null) return json({'error': 'no vault'}, 404);
          return json(v);
        }
        if (path == '/api/vault' && request.method == 'PUT') {
          if (!authed) return json({'error': 'unauthorized'}, 401);
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final current = state['vault'] as Map<String, dynamic>?;
          if (current != null &&
              (current['timestamp'] as int) > (body['timestamp'] as int)) {
            return json({'stored': false, ...current}, 409);
          }
          state['vault'] = body;
          return json({
            'stored': true,
            'version': body['version'],
            'timestamp': body['timestamp'],
            'checksum': body['checksum'],
          });
        }
        if (path == '/api/account' && request.method == 'DELETE') {
          if (!authed) return json({'error': 'unauthorized'}, 401);
          state['deleted'] = true;
          return http.Response('', 204);
        }
        if (path == '/api/password' && request.method == 'POST') {
          if (!authed) return json({'error': 'unauthorized'}, 401);
          state['passwordChanged'] = true;
          return json({'changed': true});
        }
        return json({'error': 'not found'}, 404);
      });

  SyncService makeService() => SyncService(
        vaultPath: vaultPath,
        prefs: prefs,
        clientFactory: (url) => SyncClient(url, httpClient: makeMock()),
        // Keystore simulé : le vrai plugin n'existe pas sous `flutter test`.
        credentials: SyncCredentials(store: FakeSecretStore()),
      );

  /// Attend que [condition] devienne vraie (échec après [timeout]).
  ///
  /// Préférable à `pumpEventQueue()` seul : un pull implique une requête HTTP
  /// simulée **et** une écriture disque, dont la durée n'est pas bornée sur un
  /// runner CI chargé — un nombre fixe de tours de boucle d'événements rend le
  /// test flaky (168 tests passaient, celui-ci échouait sur GitHub Actions).
  Future<void> waitFor(
    bool Function() condition, {
    Duration timeout = const Duration(seconds: 10),
    String? reason,
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (!condition()) {
      if (DateTime.now().isAfter(deadline)) {
        fail(reason ?? 'condition non satisfaite après $timeout');
      }
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  setUp(() async {
    state = {};
    tempDir = await Directory.systemTemp.createTemp('sync_test');
    vaultPath = '${tempDir.path}/vault.mpvault';
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  tearDown(() async => deleteTempDir(tempDir));

  test('connect (register) → état configuré', () async {
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw', register: true);
    expect(s.isConfigured, true);
    expect(s.serverUrl, 'https://x');
    expect(s.email, 'a@b.com');
  });

  test('connect (login) → état configuré', () async {
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw');
    expect(s.isConfigured, true);
  });

  test('disconnect → état effacé', () async {
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw', register: true);
    await s.disconnect();
    expect(s.isConfigured, false);
    expect(s.serverUrl, isNull);
    expect(s.email, isNull);
  });

  test('disconnect → dernière adresse/email mémorisées (pré-remplissage)',
      () async {
    final s = makeService();
    await s.connect('https://srv', 'a@b.com', 'pw', register: true);
    await s.disconnect();
    // La config active est effacée…
    expect(s.isConfigured, false);
    expect(s.serverUrl, isNull);
    // …mais la dernière adresse/email sont conservées pour pré-remplir le
    // dialogue de connexion (on ne re-saisit que le mot de passe).
    expect(s.lastUrl, 'https://srv');
    expect(s.lastEmail, 'a@b.com');
  });

  test('checkUrlReachable → true si joignable, false sinon', () async {
    final s = makeService();
    expect(await s.checkUrlReachable('https://srv'), true);
    state['unreachable'] = true;
    expect(await s.checkUrlReachable('https://srv'), false);
    // URL malformée (pas http/https) → false sans requête.
    expect(await s.checkUrlReachable('srv'), false);
    expect(await s.checkUrlReachable(''), false);
  });

  test('restoreSession → session restaurée', () async {
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw', register: true);
    final s2 = makeService();
    expect(await s2.restoreSession(), true);
    expect(s2.isConfigured, true);
  });

  test('pullIfNeeded (serveur plus récent) → remplace le fichier local',
      () async {
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw', register: true);
    File(vaultPath).writeAsBytesSync([1]);
    await prefs.setInt('sync.timestamp', 1000);
    state['vault'] = {
      'blob': base64.encode([9]),
      'version': 5,
      'timestamp': 2000,
      'checksum': 'x'
    };
    await s.pullIfNeeded();
    expect(File(vaultPath).readAsBytesSync(), [9]);
    expect(s.timestamp, 2000);
    expect(s.version, 5);
  });

  test('pullIfNeeded (serveur plus ancien) → pas de changement', () async {
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw', register: true);
    File(vaultPath).writeAsBytesSync([1]);
    await prefs.setInt('sync.timestamp', 2000);
    state['vault'] = {
      'blob': base64.encode([9]),
      'version': 5,
      'timestamp': 1000,
      'checksum': 'x'
    };
    await s.pullIfNeeded();
    expect(File(vaultPath).readAsBytesSync(), [1]); // inchangé
    expect(s.timestamp, 2000);
  });

  test('pushAfterSave → pousse le blob + met à jour version/timestamp',
      () async {
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw', register: true);
    await s.pushAfterSave(Uint8List.fromList([1, 2, 3]));
    expect(state['vault'], isNotNull);
    expect(base64Decode((state['vault'] as Map)['blob'] as String), [1, 2, 3]);
    expect(s.version, 1);
    expect(s.timestamp, greaterThan(0));
  });

  test('pushAfterSave conflit (serveur plus récent) → serverHasNewer', () async {
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw', register: true);
    final futureTs = DateTime.now().millisecondsSinceEpoch + 100000;
    state['vault'] = {
      'blob': base64.encode([9]),
      'version': 5,
      'timestamp': futureTs,
      'checksum': 'x'
    };
    await s.pushAfterSave(Uint8List.fromList([1]));
    expect(s.serverHasNewer, true);
  });

  test('pushAfterSave sans connexion → aucun effet', () async {
    final s = makeService();
    await s.pushAfterSave(Uint8List.fromList([1]));
    expect(state['vault'], isNull);
  });

  test('push hors ligne → pushPending, rejoué au retour au premier plan',
      () async {
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw', register: true);
    File(vaultPath).writeAsBytesSync([1, 2, 3]);
    s.setVaultUnlocked(true);
    state['unreachable'] = true;
    await s.pushAfterSave(Uint8List.fromList([1, 2, 3]));
    expect(s.pushPending, true);
    expect(state['vault'], isNull);

    // Réseau revenu : le retour au premier plan tire (rien de plus récent)
    // puis REJOUE le push échoué — la modification atteint le serveur sans
    // nouvelle édition.
    state['unreachable'] = false;
    s.didChangeAppLifecycleState(AppLifecycleState.resumed);
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(state['vault'], isNotNull);
    expect(base64Decode((state['vault'] as Map)['blob'] as String), [1, 2, 3]);
    expect(s.pushPending, false);
    s.dispose();
  });

  test('push 401 → session perdue + pushPending ; reconnexion → poussé',
      () async {
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw', register: true);
    File(vaultPath).writeAsBytesSync([1, 2, 3]);
    state['tokenValid'] = false;
    await s.pushAfterSave(Uint8List.fromList([1, 2, 3]));
    expect(s.isAuthenticated, false);
    expect(s.pushPending, true);
    expect(state['vault'], isNull);

    state['tokenValid'] = true;
    await s.reconnect('pw');
    expect(state['vault'], isNotNull);
    expect(s.pushPending, false);
  });

  test('push en attente + pull plus récent → pushPending effacé (serveur gagne)',
      () async {
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw', register: true);
    File(vaultPath).writeAsBytesSync([1]);
    state['unreachable'] = true;
    await s.pushAfterSave(Uint8List.fromList([1]));
    expect(s.pushPending, true);

    state['unreachable'] = false;
    state['vault'] = {
      'blob': base64.encode([9]),
      'version': 5,
      'timestamp': DateTime.now().millisecondsSinceEpoch + 100000,
      'checksum': 'x'
    };
    await s.pullIfNeeded();
    expect(File(vaultPath).readAsBytesSync(), [9]);
    expect(s.pushPending, false);
  });

  test('pullIfNeeded (jeton expiré 401) → garde la config, perd la session',
      () async {
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw', register: true);
    expect(s.isConfigured, true);
    expect(s.isAuthenticated, true);
    // Le jeton expire côté serveur.
    state['tokenValid'] = false;
    await s.pullIfNeeded();
    // La config (serveur + email) est GARDEE, la session (jeton) est perdue.
    expect(s.isConfigured, true);
    expect(s.serverUrl, 'https://x');
    expect(s.email, 'a@b.com');
    expect(s.isAuthenticated, false);
    expect(s.error, isNotNull);
  });

  test('redémarrage (jeton expiré) → l’app se souvient du serveur', () async {
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw', register: true);
    // Le jeton expire (serveur redémarré / TTL dépassé).
    state['tokenValid'] = false;
    // Redémarrage : nouveau service, restauration de la session.
    final s2 = makeService();
    expect(await s2.restoreSession(), true);
    await s2.pullIfNeeded();
    // L’app se souvient du serveur + email (config), mais la session est perdue.
    expect(s2.isConfigured, true);
    expect(s2.serverUrl, 'https://x');
    expect(s2.email, 'a@b.com');
    expect(s2.isAuthenticated, false);
  });

  test('reconnect (après expiration) → session restaurée', () async {
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw', register: true);
    state['tokenValid'] = false;
    await s.pullIfNeeded();
    expect(s.isAuthenticated, false);
    // Le jeton redevient valide (re-login).
    state['tokenValid'] = true;
    await s.reconnect('pw');
    expect(s.isAuthenticated, true);
    expect(s.isConfigured, true);
    expect(s.error, isNull);
  });

  test('deleteAccount → supprime le compte serveur + efface l’état local',
      () async {
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw', register: true);
    await s.deleteAccount();
    expect(state['deleted'], true); // le serveur a bien reçu le DELETE
    expect(s.isConfigured, false);
    expect(s.isAuthenticated, false);
    expect(s.lastUrl, isNull);
    expect(s.lastEmail, isNull);
  });

  test('changePassword → le serveur reçoit la requête, session conservée',
      () async {
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw', register: true);
    await s.changePassword('pw', 'nouveau');
    expect(state['passwordChanged'], true); // le serveur a bien reçu le POST
    // Le jeton courant est conservé (le serveur le préserve) : pas de
    // reconnexion, la config et la session restent intactes.
    expect(s.isAuthenticated, true);
    expect(s.isConfigured, true);
    expect(s.error, isNull);
  });

  test('changePassword sans session → SyncException', () async {
    final s = makeService();
    await expectLater(
      s.changePassword('pw', 'nouveau'),
      throwsA(isA<SyncException>()),
    );
  });

  test('lastSyncAt → mis à jour après un sync effectif (push)', () async {
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw', register: true);
    expect(s.lastSyncAt, 0); // pas encore de sync effectif
    await s.pushAfterSave(Uint8List.fromList([1, 2, 3]));
    expect(s.lastSyncAt, greaterThan(0));
  });

  test('pull qui remplace le fichier local → onLocalReplaced appelé', () async {
    await File(vaultPath).writeAsBytes([1]);
    state['vault'] = {
      'blob': base64.encode([9, 9]),
      'version': 3,
      'timestamp': DateTime.now().millisecondsSinceEpoch + 60000,
      'checksum': 'x',
    };
    final s = makeService();
    var replaced = 0;
    s.onLocalReplaced = () async => replaced++;
    await s.connect('https://x', 'a@b.com', 'pw', register: true);
    // connect() tire le coffre serveur plus récent : fichier remplacé,
    // callback appelé (l'app recharge le coffre déverrouillé).
    expect(replaced, 1);
    expect(await File(vaultPath).readAsBytes(), [9, 9]);
    expect(s.version, 3);
    expect(s.lastSyncAt, greaterThan(0));
  });

  test('connexion échouée → adresse + email mémorisés, pas de session',
      () async {
    state['authFails'] = true;
    final s = makeService();
    await expectLater(
      s.connect('https://srv', 'a@b.com', 'pw'),
      throwsA(isA<SyncException>()),
    );
    // Les valeurs saisies sont mémorisées pour pré-remplir le dialogue…
    expect(s.lastUrl, 'https://srv');
    expect(s.lastEmail, 'a@b.com');
    // …mais aucune session n'est établie (et aucun mot de passe stocké).
    expect(s.isConfigured, false);
    expect(s.isAuthenticated, false);
    expect(prefs.getString('sync.token'), isNull);
  });

  test('connect → le coffre local est poussé si le serveur n\'en a pas',
      () async {
    // Cas réel du « PULL 404 no vault » : un appareil avec un coffre rempli
    // se connecte à un serveur neuf — il doit téléverser son coffre tout de
    // suite, pas à la première modification.
    await File(vaultPath).writeAsBytes([7, 7, 7]);
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw', register: true);
    expect(state['vault'], isNotNull);
    final v = state['vault'] as Map<String, dynamic>;
    expect(v['version'], 1);
    expect(base64.decode(v['blob'] as String), [7, 7, 7]);
    expect(s.version, 1);
    expect(s.lastSyncAt, greaterThan(0));
  });

  test('connect → un coffre tiré du serveur n\'est pas repoussé', () async {
    await File(vaultPath).writeAsBytes([1]);
    state['vault'] = {
      'blob': base64.encode([9, 9]),
      'version': 3,
      'timestamp': DateTime.now().millisecondsSinceEpoch + 60000,
      'checksum': 'x',
    };
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw', register: true);
    // Le pull a remplacé le local : pas de push redondant (version inchangée).
    final v = state['vault'] as Map<String, dynamic>;
    expect(v['version'], 3);
    expect(await File(vaultPath).readAsBytes(), [9, 9]);
    expect(s.version, 3);
  });

  // --- Synchro automatique -------------------------------------------------

  test('setAutoSync → persiste le réglage (on/off + intervalle)', () async {
    final s = makeService();
    expect(s.autoSyncEnabled, true); // défaut
    expect(s.autoSyncIntervalMinutes, 5); // défaut
    await s.setAutoSync(false, 10);
    expect(s.autoSyncEnabled, false);
    expect(s.autoSyncIntervalMinutes, 10);
    // Persistance : un nouveau service lit les mêmes valeurs.
    final s2 = makeService();
    expect(s2.autoSyncEnabled, false);
    expect(s2.autoSyncIntervalMinutes, 10);
  });

  test('déverrouillage → sync immédiat (pull) si connecté + auto-sync',
      () async {
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw', register: true);
    // Le connect a déjà fait un pull : on remet le compteur à zéro.
    state['pulls'] = 0;
    // Le serveur a un coffre plus récent.
    await prefs.setInt('sync.timestamp', 1000);
    state['vault'] = {
      'blob': base64.encode([9]),
      'version': 5,
      'timestamp': 2000,
      'checksum': 'x',
    };
    // Coffre verrouillé (état initial) : pas de sync. Déverrouillage →
    // sync immédiat.
    s.setVaultUnlocked(true);
    // Le pull est asynchrone (HTTP simulé + écriture fichier) : attendre son
    // effet observable, pas un nombre fixe de tours de boucle.
    await waitFor(() => s.version == 5);
    expect(state['pulls'], 1);
    // Le pull a remplacé le fichier local.
    expect(await File(vaultPath).readAsBytes(), [9]);
    expect(s.version, 5);
  });

  test('synchro auto désactivée → pas de sync immédiat à l’ouverture',
      () async {
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw', register: true);
    state['pulls'] = 0;
    await s.setAutoSync(false, 5);
    await prefs.setInt('sync.timestamp', 1000);
    state['vault'] = {
      'blob': base64.encode([9]),
      'version': 5,
      'timestamp': 2000,
      'checksum': 'x',
    };
    s.setVaultUnlocked(true);
    await pumpEventQueue();
    // Pas de sync automatique : le serveur n'a pas été tiré.
    expect(state['pulls'], 0);
  });

  test('coffre verrouillé → pas de sync automatique (invariant)', () async {
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw', register: true);
    state['pulls'] = 0;
    await prefs.setInt('sync.timestamp', 1000);
    state['vault'] = {
      'blob': base64.encode([9]),
      'version': 5,
      'timestamp': 2000,
      'checksum': 'x',
    };
    // Le coffre reste verrouillé : la synchro automatique (minuterie + retour
    // au premier plan) est inerte tant que le coffre n'est pas ouvert — aucun
    // pull n'a lieu de lui-même.
    await pumpEventQueue();
    expect(state['pulls'], 0);
    // Déverrouiller puis reverrouiller : le sync a lieu à l'ouverture, pas
    // pendant le verrouillage.
    s.setVaultUnlocked(true);
    await waitFor(() => state['pulls'] == 1);
    s.setVaultUnlocked(false);
    state['pulls'] = 0;
    await pumpEventQueue();
    expect(state['pulls'], 0);
  });

  // -------------------------------------------------------------------
  // Reconnexion par biométrie (mot de passe du compte mémorisé)
  // -------------------------------------------------------------------
  group('reconnexion par biométrie', () {
    late FakeSecretStore store;

    /// Service partageant le keystore simulé (les autres créés par
    /// [makeService] utilisent un keystore réel, non utilisé par ces tests).
    SyncService makeBiometricService() => SyncService(
          vaultPath: vaultPath,
          prefs: prefs,
          clientFactory: (url) => SyncClient(url, httpClient: makeMock()),
          credentials: SyncCredentials(store: store),
        );

    /// Simule l'expiration de la session : le serveur refuse le jeton, le
    /// service efface la session (mais garde la config et le secret).
    Future<void> expireSession(SyncService s) async {
      await s.connect('https://x', 'a@b.com', 'pw', register: true);
      state['tokenValid'] = false;
      await s.pullNow();
      expect(s.isAuthenticated, false);
    }

    setUp(() => store = FakeSecretStore());

    test('connect mémorise le mot de passe si le réglage est activé',
        () async {
      final s = makeBiometricService()..biometricReconnect = true;
      await s.connect('https://x', 'a@b.com', 'pw', register: true);
      expect(await s.hasStoredPassword, true);
      expect(
        await SyncCredentials(store: store)
            .read(serverUrl: 'https://x', email: 'a@b.com'),
        'pw',
      );
    });

    // Trousseau verrouillé sans agent de déverrouillage (libsecret/Keychain) :
    // les appels restent suspendus. Sans borne, `connect`/`reconnect` ne
    // rendaient jamais la main — dialogue de reconnexion figé, voile de sync
    // impossible à lever.
    test('keystore bloqué : connect et reconnect aboutissent quand même',
        () async {
      final s = SyncService(
        vaultPath: vaultPath,
        prefs: prefs,
        clientFactory: (url) => SyncClient(url, httpClient: makeMock()),
        credentials: SyncCredentials(
          store: store,
          timeout: const Duration(milliseconds: 50),
        ),
      )..biometricReconnect = true;
      store.readGate = Completer<String?>();
      store.writeGate = Completer<void>();

      await s
          .connect('https://x', 'a@b.com', 'pw', register: true)
          .timeout(const Duration(seconds: 10));
      expect(s.isAuthenticated, true);

      state['tokenValid'] = false;
      await s.pullNow();
      expect(s.isAuthenticated, false);
      state['tokenValid'] = true;
      await s.reconnect('pw').timeout(const Duration(seconds: 10));
      expect(s.isAuthenticated, true);
      s.dispose();
    });

    test("connect sans le réglage n'enregistre rien", () async {
      final s = makeBiometricService();
      await s.connect('https://x', 'a@b.com', 'pw', register: true);
      expect(await s.hasStoredPassword, false);
      expect(store.values, isEmpty);
    });

    test('le réglage est persisté', () async {
      final s = makeBiometricService();
      expect(s.biometricReconnect, false);
      s.biometricReconnect = true;
      expect(makeBiometricService().biometricReconnect, true);
    });

    test('reconnectWithStoredPassword → session restaurée', () async {
      final s = makeBiometricService()..biometricReconnect = true;
      await expireSession(s);
      state['tokenValid'] = true;
      expect(await s.reconnectWithStoredPassword(), true);
      expect(s.isAuthenticated, true);
      // Le pull de reconnexion ramène le coffre (serveur vide ici : le local
      // est poussé à la place).
      expect(await s.hasStoredPassword, true);
    });

    test("reconnectWithStoredPassword sans secret → false (saisie requise)",
        () async {
      final s = makeBiometricService()..biometricReconnect = true;
      final s2 = SyncService(
        vaultPath: vaultPath,
        prefs: prefs,
        clientFactory: (url) => SyncClient(url, httpClient: makeMock()),
        credentials: SyncCredentials(store: FakeSecretStore()),
      );
      await s.connect('https://x', 'a@b.com', 'pw', register: true);
      expect(await s2.reconnectWithStoredPassword(), false);
      expect(s2.isAuthenticated, false);
    });

    test('mot de passe mémorisé refusé (401) → secret oublié', () async {
      final s = makeBiometricService()..biometricReconnect = true;
      await expireSession(s);
      // Le mot de passe a changé sur un autre appareil.
      state['authFails'] = true;
      await expectLater(
        s.reconnectWithStoredPassword(),
        throwsA(isA<SyncAuthException>()),
      );
      expect(s.isAuthenticated, false);
      expect(await s.hasStoredPassword, false);
    });

    test('disconnect oublie le mot de passe mémorisé', () async {
      final s = makeBiometricService()..biometricReconnect = true;
      await s.connect('https://x', 'a@b.com', 'pw', register: true);
      await s.disconnect();
      expect(await s.hasStoredPassword, false);
      expect(store.values, isEmpty);
    });

    test('deleteAccount oublie le mot de passe mémorisé', () async {
      final s = makeBiometricService()..biometricReconnect = true;
      await s.connect('https://x', 'a@b.com', 'pw', register: true);
      await s.deleteAccount();
      expect(await s.hasStoredPassword, false);
      expect(store.values, isEmpty);
    });

    test('changement de mot de passe → secret mis à jour', () async {
      final s = makeBiometricService()..biometricReconnect = true;
      await s.connect('https://x', 'a@b.com', 'pw', register: true);
      await s.changePassword('pw', 'pw2');
      expect(await s.hasStoredPassword, true);
      final stored = await SyncCredentials(store: store)
          .read(serverUrl: 'https://x', email: 'a@b.com');
      expect(stored, 'pw2');
    });

    test('changement de mot de passe, réglage désactivé → rien de gardé',
        () async {
      final s = makeBiometricService()..biometricReconnect = true;
      await s.connect('https://x', 'a@b.com', 'pw', register: true);
      s.biometricReconnect = false;
      await s.changePassword('pw', 'pw2');
      expect(await s.hasStoredPassword, false);
    });

    test('keystore indisponible → la connexion aboutit quand même', () async {
      final s = makeBiometricService()..biometricReconnect = true;
      store.writeError = Exception('keystore indisponible');
      await s.connect('https://x', 'a@b.com', 'pw', register: true);
      expect(s.isConfigured, true);
      expect(s.isAuthenticated, true);
      expect(await s.hasStoredPassword, false);
    });
  });
}
