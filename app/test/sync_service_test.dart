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

/// Tests of the sync service (simulated server, mocked SharedPreferences,
/// temporary file).
void main() {
  late Map<String, dynamic> state; // simulated server state
  late Directory tempDir;
  late String vaultPath;
  late SharedPreferences prefs;
  // Simulated keystore for session tokens, shared by every service of a test:
  // services must see the same persisted session, exactly like `prefs`.
  late FakeSecretStore tokenStore;

  http.Response json(dynamic body, [int status = 200]) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
  );

  http.Client makeMock() => MockClient((request) async {
    // `state['unreachable']` simulates an unreachable server (connection
    // refused) — used to test the red/green indicator.
    if (state['unreachable'] as bool? ?? false) {
      throw http.ClientException('connection refused');
    }
    final path = request.url.path;
    if (path == '/api/register' || path == '/api/login') {
      // `state['authFails']` simulates a server refusing the credentials.
      if (state['authFails'] as bool? ?? false) {
        return json({'error': 'invalid credentials'}, 401);
      }
      return json({'token': 'tok'});
    }
    // Authenticated requests require a valid token: the flag
    // `state['tokenValid']` (true by default) simulates token expiry.
    final authed =
        request.headers['authorization'] == 'Bearer tok' &&
        (state['tokenValid'] as bool? ?? true);
    // `state['failAfterLock']` : le réseau tombe après l'acquisition du
    // verrou — pull/push en échec **et** le unlock best-effort échoue aussi
    // (seul le POST d'acquisition passe, sinon rien à libérer).
    if (state['failAfterLock'] as bool? ?? false) {
      final isLockAcquire =
          path == '/api/vault/lock' && request.method == 'POST';
      if (!isLockAcquire) {
        throw http.ClientException('connection refused');
      }
    }
    if (path == '/api/vault/meta' && request.method == 'GET') {
      state['metas'] = (state['metas'] as int? ?? 0) + 1;
      if (!authed) return json({'error': 'unauthorized'}, 401);
      final v = state['vault'];
      if (v == null) return json({'error': 'no vault'}, 404);
      return json({
        'version': v['version'],
        'timestamp': v['timestamp'],
        'checksum': v['checksum'],
        'size': (v['blob'] as String).length,
      });
    }
    if (path == '/api/vault' && request.method == 'GET') {
      state['pulls'] = (state['pulls'] as int? ?? 0) + 1;
      if (!authed) return json({'error': 'unauthorized'}, 401);
      final v = state['vault'];
      if (v == null) return json({'error': 'no vault'}, 404);
      return json(v);
    }
    if (path == '/api/vault/lock' && request.method == 'POST') {
      if (!authed) return json({'error': 'unauthorized'}, 401);
      state['locks'] = (state['locks'] as int? ?? 0) + 1;
      // `state['lockedByOther']` simule un verrou tenu par un autre appareil.
      if (state['lockedByOther'] as bool? ?? false) {
        return json({
          'error': 'vault is locked by another device',
          'locked_by': 'Autre appareil',
          'expires_at':
              DateTime.now().add(const Duration(minutes: 1)).millisecondsSinceEpoch,
        }, 423);
      }
      return json({
        'locked': true,
        'expires_at':
            DateTime.now().add(const Duration(minutes: 1)).millisecondsSinceEpoch,
      });
    }
    if (path == '/api/vault/lock' && request.method == 'DELETE') {
      if (!authed) return json({'error': 'unauthorized'}, 401);
      state['unlocks'] = (state['unlocks'] as int? ?? 0) + 1;
      return json({'released': true});
    }
    if (path == '/api/vault' && request.method == 'PUT') {
      state['pushes'] = (state['pushes'] as int? ?? 0) + 1;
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
    if (path == '/api/session' && request.method == 'DELETE') {
      if (!authed) return json({'error': 'unauthorized'}, 401);
      state['logouts'] = (state['logouts'] as int? ?? 0) + 1;
      return json({'revoked': true});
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
    // Simulated keystore: the real plugin does not exist under
    // `flutter test`.
    credentials: SyncCredentials(store: FakeSecretStore()),
    tokens: SyncTokenStore(store: tokenStore),
  );

  /// Waits until [condition] becomes true (fails after [timeout]).
  ///
  /// Better than `pumpEventQueue()` alone: a pull involves a simulated HTTP
  /// request **and** a disk write, whose duration is unbounded on a loaded CI
  /// runner — a fixed number of event-loop turns makes the test flaky (168
  /// tests passed, this one failed on GitHub Actions).
  Future<void> waitFor(
    bool Function() condition, {
    Duration timeout = const Duration(seconds: 10),
    String? reason,
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (!condition()) {
      if (DateTime.now().isAfter(deadline)) {
        fail(reason ?? 'condition not met after $timeout');
      }
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  setUp(() async {
    state = {};
    tempDir = await Directory.systemTemp.createTemp('sync_test');
    vaultPath = '${tempDir.path}/vault.mpvault';
    tokenStore = FakeSecretStore();
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  tearDown(() async => deleteTempDir(tempDir));

  test('connect (register) → configured state', () async {
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw', register: true);
    expect(s.isConfigured, true);
    expect(s.serverUrl, 'https://x');
    expect(s.email, 'a@b.com');
  });

  test('connect (login) → configured state', () async {
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw');
    expect(s.isConfigured, true);
  });

  test('disconnect → state cleared', () async {
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw', register: true);
    await s.disconnect();
    expect(s.isConfigured, false);
    expect(s.serverUrl, isNull);
    expect(s.email, isNull);
  });

  test('disconnect → the session is revoked on the server', () async {
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw', register: true);
    await s.disconnect();
    // Forgetting the token locally is not enough: a copy of it must stop
    // working (DELETE /api/session), otherwise it lives for 24 h.
    expect(state['logouts'], 1);
  });

  test('disconnect → succeeds even if the server is unreachable', () async {
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw', register: true);
    state['unreachable'] = true;
    await s.disconnect();
    expect(s.isConfigured, false, reason: 'une panne réseau ne doit pas bloquer');
  });

  test('disconnect → last address/e-mail remembered (pre-filling)', () async {
    final s = makeService();
    await s.connect('https://srv', 'a@b.com', 'pw', register: true);
    await s.disconnect();
    // The active config is cleared…
    expect(s.isConfigured, false);
    expect(s.serverUrl, isNull);
    // …but the last address/e-mail are kept to pre-fill the connection dialog
    // (only the password is typed again).
    expect(s.lastUrl, 'https://srv');
    expect(s.lastEmail, 'a@b.com');
  });

  test('checkUrlReachable → true when reachable, false otherwise', () async {
    final s = makeService();
    expect(await s.checkUrlReachable('https://srv'), true);
    state['unreachable'] = true;
    expect(await s.checkUrlReachable('https://srv'), false);
    // Malformed URL (not http/https) → false without any request.
    expect(await s.checkUrlReachable('srv'), false);
    expect(await s.checkUrlReachable(''), false);
  });

  test('restoreSession → session restored', () async {
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw', register: true);
    final s2 = makeService();
    expect(await s2.restoreSession(), true);
    expect(s2.isConfigured, true);
  });

  test('connect stores the session token in the keystore, not in prefs',
      () async {
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw', register: true);
    // SharedPreferences (clair sur Android) ne doit plus contenir le jeton…
    expect(prefs.getString('sync.token'), isNull);
    // …le trousseau oui, lié au serveur et à l'e-mail.
    expect(
      await SyncTokenStore(store: tokenStore)
          .read(serverUrl: 'https://x', email: 'a@b.com'),
      'tok',
    );
    // Un jeton mémorisé pour un autre compte n'est jamais restauré.
    expect(
      await SyncTokenStore(store: tokenStore)
          .read(serverUrl: 'https://y', email: 'a@b.com'),
      isNull,
    );
  });

  test('legacy prefs token is migrated to the keystore on restoreSession',
      () async {
    // Installation ancienne : jeton en clair dans SharedPreferences.
    await prefs.setString('sync.serverUrl', 'https://x');
    await prefs.setString('sync.email', 'a@b.com');
    await prefs.setString('sync.token', 'legacy-tok');
    final s = makeService();
    expect(await s.restoreSession(), true);
    expect(s.isAuthenticated, true);
    // La session vient du trousseau ; l'ancienne clé prefs a été supprimée.
    expect(prefs.getString('sync.token'), isNull);
    expect(
      await SyncTokenStore(store: tokenStore)
          .read(serverUrl: 'https://x', email: 'a@b.com'),
      'legacy-tok',
    );
  });

  test('disconnect forgets the keystore token (restart → no session)',
      () async {
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw', register: true);
    await s.disconnect();
    final s2 = makeService();
    expect(await s2.restoreSession(), false);
    expect(s2.isConfigured, false);
  });

  test('pullIfNeeded (newer server) → replaces the local file', () async {
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw', register: true);
    File(vaultPath).writeAsBytesSync([1]);
    await prefs.setInt('sync.timestamp', 1000);
    state['vault'] = {
      'blob': base64.encode([9]),
      'version': 5,
      'timestamp': 2000,
      'checksum': 'x',
    };
    await s.pullIfNeeded();
    expect(File(vaultPath).readAsBytesSync(), [9]);
    expect(s.timestamp, 2000);
    expect(s.version, 5);
  });

  test('pullIfNeeded (older server) → no change', () async {
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw', register: true);
    File(vaultPath).writeAsBytesSync([1]);
    await prefs.setInt('sync.timestamp', 2000);
    state['vault'] = {
      'blob': base64.encode([9]),
      'version': 5,
      'timestamp': 1000,
      'checksum': 'x',
    };
    await s.pullIfNeeded();
    expect(File(vaultPath).readAsBytesSync(), [1]); // unchanged
    expect(s.timestamp, 2000);
  });

  test('pullIfNeeded (server unchanged) → only the meta is fetched', () async {
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw', register: true);
    File(vaultPath).writeAsBytesSync([1]);
    await prefs.setInt('sync.timestamp', 2000);
    state['vault'] = {
      'blob': base64.encode([9]),
      'version': 5,
      'timestamp': 2000, // même timestamp : rien de neuf
      'checksum': 'x',
    };
    state['pulls'] = 0;
    state['metas'] = 0; // `connect` en a déjà fait un
    expect(await s.pullIfNeeded(), isFalse);
    expect(File(vaultPath).readAsBytesSync(), [1]); // unchanged
    expect(state['metas'], 1);
    expect(state['pulls'], 0,
        reason: 'the envelope must not cross the wire when nothing moved');
    expect(state['pushes'], isNull);
  });

  test('pullIfNeeded (newer server) → the envelope is downloaded once',
      () async {
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw', register: true);
    await prefs.setInt('sync.timestamp', 1000);
    state['vault'] = {
      'blob': base64.encode([9]),
      'version': 5,
      'timestamp': 2000,
      'checksum': 'x',
    };
    state['metas'] = 0; // `connect` en a déjà fait un
    expect(await s.pullIfNeeded(), isTrue);
    expect(state['metas'], 1);
    expect(state['pulls'], 1);
  });

  test('pushAfterSave (blob already on the server) → no PUT', () async {
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw', register: true);
    final blob = Uint8List.fromList([1, 2, 3]);
    await s.pushAfterSave(blob);
    expect(state['pushes'], 1);
    // Même contenu (favori re-basculé, sauvegarde à l'identique) : le serveur
    // détient déjà ce checksum, rien ne part.
    await s.pushAfterSave(blob);
    expect(state['pushes'], 1, reason: 'identical blob → no upload');
    // Contenu différent : le push repart.
    await s.pushAfterSave(Uint8List.fromList([1, 2, 4]));
    expect(state['pushes'], 2);
  });

  test('pushAfterSave → pushes the blob + updates version/timestamp', () async {
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw', register: true);
    await s.pushAfterSave(Uint8List.fromList([1, 2, 3]));
    expect(state['vault'], isNotNull);
    expect(base64Decode((state['vault'] as Map)['blob'] as String), [1, 2, 3]);
    expect(s.version, 1);
    expect(s.timestamp, greaterThan(0));
  });

  test('pushAfterSave conflict (newer server) → serverHasNewer', () async {
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw', register: true);
    final futureTs = DateTime.now().millisecondsSinceEpoch + 100000;
    state['vault'] = {
      'blob': base64.encode([9]),
      'version': 5,
      'timestamp': futureTs,
      'checksum': 'x',
    };
    await s.pushAfterSave(Uint8List.fromList([1]));
    expect(s.serverHasNewer, true);
  });

  test('pushAfterSave without a connection → no effect', () async {
    final s = makeService();
    await s.pushAfterSave(Uint8List.fromList([1]));
    expect(state['vault'], isNull);
  });

  test(
    'offline push → pushPending, replayed when back to the foreground',
    () async {
      final s = makeService();
      await s.connect('https://x', 'a@b.com', 'pw', register: true);
      File(vaultPath).writeAsBytesSync([1, 2, 3]);
      s.setVaultUnlocked(true);
      state['unreachable'] = true;
      await s.pushAfterSave(Uint8List.fromList([1, 2, 3]));
      expect(s.pushPending, true);
      expect(state['vault'], isNull);

      // Network is back: returning to the foreground pulls (nothing newer) then
      // REPLAYS the failed push — the change reaches the server without any new
      // edit.
      state['unreachable'] = false;
      s.didChangeAppLifecycleState(AppLifecycleState.resumed);
      for (var i = 0; i < 20; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(state['vault'], isNotNull);
      expect(base64Decode((state['vault'] as Map)['blob'] as String), [
        1,
        2,
        3,
      ]);
      expect(s.pushPending, false);
      s.dispose();
    },
  );

  test(
    'push verrouillé par un autre appareil → 423 → pushPending, coffre intact',
    () async {
      final s = makeService();
      await s.connect('https://x', 'a@b.com', 'pw', register: true);
      // Le serveur détient déjà un coffre : le push divergent ne doit PAS
      // l'écraser pendant que l'autre appareil synchronise.
      state['vault'] = {
        'blob': base64.encode([7, 7]),
        'version': 3,
        'timestamp': 1000,
        'checksum': 'c-server',
      };
      state['lockedByOther'] = true;
      final started = DateTime.now();
      await s.pushAfterSave(Uint8List.fromList([1, 2, 3]));
      expect(s.pushPending, true);
      expect(state['vault']['blob'], base64.encode([7, 7]));
      expect(s.error, contains('Autre appareil'));
      // Une seule tentative à l'appel : le réessai est **différé** (timer), pas
      // en attente active — la sauvegarde qui précède ne bloque pas.
      expect(state['locks'], 1);
      expect(
        DateTime.now().difference(started),
        lessThan(const Duration(seconds: 1)),
        reason: 'le push ne doit pas dormir en attendant le verrou',
      );
      s.dispose();
    },
  );

  test(
    'push refusé (423) puis verrou libéré → le réessai différé aboutit',
    () async {
      final s = makeService();
      await s.connect('https://x', 'a@b.com', 'pw', register: true);
      state['vault'] = {
        'blob': base64.encode([7, 7]),
        'version': 3,
        'timestamp': 1000,
        'checksum': 'c-server',
      };
      // Le réessai différé repart du **fichier local** (c'est ce que
      // `_pushLocalVault` relit) : il doit donc exister. Et le local doit
      // paraître plus récent que le serveur, sinon le pull sous verrou conclut
      // à un conflit (comportement voulu : le serveur gagne).
      File(vaultPath).writeAsBytesSync([1, 2, 3]);
      await prefs.setInt('sync.timestamp', 5000);
      state['lockedByOther'] = true;
      await s.pushAfterSave(Uint8List.fromList([1, 2, 3]));
      expect(s.pushPending, true);
      // L'autre appareil a fini : son verrou est parti, le réessai différé
      // (2 s) pousse le coffre local.
      state['lockedByOther'] = false;
      await waitFor(() => (state['pushes'] as int? ?? 0) > 0,
          reason: 'le réessai différé n\'a pas repoussé le push');
      expect(base64Decode((state['vault'] as Map)['blob'] as String), [1, 2, 3]);
      expect(s.pushPending, false);
      s.dispose();
    },
  );

  test('push sous verrou : serveur plus récent → conflit, pas d’écrasement',
      () async {
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw', register: true);
    // Autre appareil vient de pousser entre-temps (timestamp plus récent que
    // le dernier vu) : le pullMeta sous verrou le détecte, on ne pousse pas.
    state['vault'] = {
      'blob': base64.encode([8, 8]),
      'version': 4,
      'timestamp': 99999999999999,
      'checksum': 'c-fresh',
    };
    final pushed = await s.pushAfterSave(Uint8List.fromList([1, 2, 3]));
    expect(pushed, false);
    expect(s.serverHasNewer, true);
    expect(state['vault']['blob'], base64.encode([8, 8]));
    // Le verrou acquis a été libéré (best-effort dans le finally).
    expect(state['unlocks'], 1);
    s.dispose();
  });

  test('push réussi → verrou pris, PAS d\'unlock de confirmation', () async {
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw', register: true);
    final pushed = await s.pushAfterSave(Uint8List.fromList([1, 2, 3]));
    expect(pushed, true);
    expect(state['locks'], 1);
    // Le PUT réussi libère le verrou côté serveur : aucun DELETE de plus
    // (aller-retour économisé sur chaque sauvegarde).
    expect(state['unlocks'], isNull,
        reason: 'la libération est implicite au push réussi');
    s.dispose();
  });

  test('push hors ligne sous verrou possible → unlock best-effort échoue sans ' 
      'planter, pushPending conservé', () async {
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw', register: true);
    // Le verrou s'acquiert, puis le réseau tombe pendant le pull/push.
    state['failAfterLock'] = true;
    await s.pushAfterSave(Uint8List.fromList([1, 2, 3]));
    expect(s.pushPending, true);
    s.dispose();
  });

  test(
    'push 401 → session lost + pushPending; reconnecting → pushed',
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
    },
  );

  test(
    'pending push + newer pull → pushPending cleared (server wins)',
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
        'checksum': 'x',
      };
      await s.pullIfNeeded();
      expect(File(vaultPath).readAsBytesSync(), [9]);
      expect(s.pushPending, false);
    },
  );

  test(
    'pullIfNeeded (expired token 401) → keeps the config, loses the session',
    () async {
      final s = makeService();
      await s.connect('https://x', 'a@b.com', 'pw', register: true);
      expect(s.isConfigured, true);
      expect(s.isAuthenticated, true);
      // The token expires on the server side.
      state['tokenValid'] = false;
      await s.pullIfNeeded();
      // The config (server + e-mail) is KEPT, the session (token) is lost.
      expect(s.isConfigured, true);
      expect(s.serverUrl, 'https://x');
      expect(s.email, 'a@b.com');
      expect(s.isAuthenticated, false);
      expect(s.error, isNotNull);
    },
  );

  test('restart (expired token) → the app remembers the server', () async {
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw', register: true);
    // The token expires (server restarted / TTL exceeded).
    state['tokenValid'] = false;
    // Restart: new service, session restored.
    final s2 = makeService();
    expect(await s2.restoreSession(), true);
    await s2.pullIfNeeded();
    // The app remembers the server + e-mail (config), but the session is lost.
    expect(s2.isConfigured, true);
    expect(s2.serverUrl, 'https://x');
    expect(s2.email, 'a@b.com');
    expect(s2.isAuthenticated, false);
  });

  test('reconnect (after expiry) → session restored', () async {
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw', register: true);
    state['tokenValid'] = false;
    await s.pullIfNeeded();
    expect(s.isAuthenticated, false);
    // The token is valid again (re-login).
    state['tokenValid'] = true;
    await s.reconnect('pw');
    expect(s.isAuthenticated, true);
    expect(s.isConfigured, true);
    expect(s.error, isNull);
  });

  test(
    'deleteAccount → deletes the server account + clears the local state',
    () async {
      final s = makeService();
      await s.connect('https://x', 'a@b.com', 'pw', register: true);
      await s.deleteAccount();
      expect(state['deleted'], true); // the server did receive the DELETE
      expect(s.isConfigured, false);
      expect(s.isAuthenticated, false);
      expect(s.lastUrl, isNull);
      expect(s.lastEmail, isNull);
    },
  );

  test(
    'changePassword → the server receives the request, session kept',
    () async {
      final s = makeService();
      await s.connect('https://x', 'a@b.com', 'pw', register: true);
      await s.changePassword('pw', 'nouveau');
      expect(state['passwordChanged'], true); // the server did receive the POST
      // The current token is kept (the server preserves it): no reconnection,
      // config and session stay intact.
      expect(s.isAuthenticated, true);
      expect(s.isConfigured, true);
      expect(s.error, isNull);
    },
  );

  test('changePassword without a session → SyncException', () async {
    final s = makeService();
    await expectLater(
      s.changePassword('pw', 'nouveau'),
      throwsA(isA<SyncException>()),
    );
  });

  test('lastSyncAt → updated after an effective sync (push)', () async {
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw', register: true);
    expect(s.lastSyncAt, 0); // no effective sync yet
    await s.pushAfterSave(Uint8List.fromList([1, 2, 3]));
    expect(s.lastSyncAt, greaterThan(0));
  });

  test('pull replacing the local file → onLocalReplaced called', () async {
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
    // connect() pulls the newer server vault: the file is replaced and the
    // callback called (the app reloads the unlocked vault).
    expect(replaced, 1);
    expect(await File(vaultPath).readAsBytes(), [9, 9]);
    expect(s.version, 3);
    expect(s.lastSyncAt, greaterThan(0));
  });

  test('failed connection → address + e-mail remembered, no session', () async {
    state['authFails'] = true;
    final s = makeService();
    await expectLater(
      s.connect('https://srv', 'a@b.com', 'pw'),
      throwsA(isA<SyncException>()),
    );
    // The entered values are remembered to pre-fill the dialog…
    expect(s.lastUrl, 'https://srv');
    expect(s.lastEmail, 'a@b.com');
    // …but no session is established (and no password stored).
    expect(s.isConfigured, false);
    expect(s.isAuthenticated, false);
    expect(prefs.getString('sync.token'), isNull);
  });

  test('connect → the local vault is pushed when the server has none', () async {
    // Real case of "PULL 404 no vault": a device with a filled vault connects
    // to a fresh server — it must upload its vault right away, not at the first
    // modification.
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

  test('connect → a vault pulled from the server is not pushed back', () async {
    await File(vaultPath).writeAsBytes([1]);
    state['vault'] = {
      'blob': base64.encode([9, 9]),
      'version': 3,
      'timestamp': DateTime.now().millisecondsSinceEpoch + 60000,
      'checksum': 'x',
    };
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw', register: true);
    // The pull replaced the local file: no redundant push (version unchanged).
    final v = state['vault'] as Map<String, dynamic>;
    expect(v['version'], 3);
    expect(await File(vaultPath).readAsBytes(), [9, 9]);
    expect(s.version, 3);
  });

  // --- Automatic sync ------------------------------------------------------

  test('setAutoSync → persists the setting (on/off + interval)', () async {
    final s = makeService();
    expect(s.autoSyncEnabled, true); // default
    expect(s.autoSyncIntervalMinutes, 5); // default
    await s.setAutoSync(false, 10);
    expect(s.autoSyncEnabled, false);
    expect(s.autoSyncIntervalMinutes, 10);
    // Persistence: a new service reads the same values.
    final s2 = makeService();
    expect(s2.autoSyncEnabled, false);
    expect(s2.autoSyncIntervalMinutes, 10);
  });

  test('unlock → immediate sync (pull) when connected + auto-sync', () async {
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw', register: true);
    // connect already pulled: reset the counter.
    state['pulls'] = 0;
    // The server has a newer vault.
    await prefs.setInt('sync.timestamp', 1000);
    state['vault'] = {
      'blob': base64.encode([9]),
      'version': 5,
      'timestamp': 2000,
      'checksum': 'x',
    };
    // Vault locked (initial state): no sync. Unlocking → immediate sync.
    s.setVaultUnlocked(true);
    // The pull is asynchronous (simulated HTTP + file write): wait for its
    // observable effect, not a fixed number of loop turns.
    await waitFor(() => s.version == 5);
    expect(state['pulls'], 1);
    // The pull replaced the local file.
    expect(await File(vaultPath).readAsBytes(), [9]);
    expect(s.version, 5);
  });

  test('auto-sync disabled → no immediate sync on opening', () async {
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
    // No automatic sync: the server was not pulled.
    expect(state['pulls'], 0);
  });

  test('locked vault → no automatic sync (invariant)', () async {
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
    // The vault stays locked: the automatic sync (timer + return to the
    // foreground) is inert as long as the vault is not open — no pull happens
    // on its own.
    await pumpEventQueue();
    expect(state['pulls'], 0);
    // Unlock then lock again: the sync happens on opening, not while locked.
    s.setVaultUnlocked(true);
    await waitFor(() => state['pulls'] == 1);
    s.setVaultUnlocked(false);
    state['pulls'] = 0;
    await pumpEventQueue();
    expect(state['pulls'], 0);
  });

  // -------------------------------------------------------------------
  // Biometric reconnect (account password remembered)
  // -------------------------------------------------------------------
  group('biometric reconnect', () {
    late FakeSecretStore store;

    /// Service sharing the simulated keystore (the others created by
    /// [makeService] use a real keystore, unused by these tests).
    SyncService makeBiometricService() => SyncService(
      vaultPath: vaultPath,
      prefs: prefs,
      clientFactory: (url) => SyncClient(url, httpClient: makeMock()),
      credentials: SyncCredentials(store: store),
    );

    /// Simulates the session expiry: the server refuses the token, the service
    /// clears the session (but keeps the config and the secret).
    Future<void> expireSession(SyncService s) async {
      await s.connect('https://x', 'a@b.com', 'pw', register: true);
      state['tokenValid'] = false;
      await s.pullNow();
      expect(s.isAuthenticated, false);
    }

    setUp(() => store = FakeSecretStore());

    test('connect remembers the password when the setting is on', () async {
      final s = makeBiometricService()..biometricReconnect = true;
      await s.connect('https://x', 'a@b.com', 'pw', register: true);
      expect(await s.hasStoredPassword, true);
      expect(
        await SyncCredentials(store: store)
            .read(serverUrl: 'https://x', email: 'a@b.com'),
        'pw',
      );
    });

    // Locked keyring with no unlock agent (libsecret/Keychain): the calls stay
    // suspended. Unbounded, `connect`/`reconnect` never returned — frozen
    // reconnect dialog, sync veil impossible to lift.
    test('blocked keystore: connect and reconnect still complete', () async {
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

    test('connect without the setting stores nothing', () async {
      final s = makeBiometricService();
      await s.connect('https://x', 'a@b.com', 'pw', register: true);
      expect(await s.hasStoredPassword, false);
      expect(store.values, isEmpty);
    });

    test('the setting is persisted', () async {
      final s = makeBiometricService();
      expect(s.biometricReconnect, false);
      s.biometricReconnect = true;
      expect(makeBiometricService().biometricReconnect, true);
    });

    test('reconnectWithStoredPassword → session restored', () async {
      final s = makeBiometricService()..biometricReconnect = true;
      await expireSession(s);
      state['tokenValid'] = true;
      expect(await s.reconnectWithStoredPassword(), true);
      expect(s.isAuthenticated, true);
      // The reconnect pull brings the vault back (empty server here: the local
      // one is pushed instead).
      expect(await s.hasStoredPassword, true);
    });

    test(
      'reconnectWithStoredPassword without a secret → false (input needed)',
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
      },
    );

    test('remembered password refused (401) → secret forgotten', () async {
      final s = makeBiometricService()..biometricReconnect = true;
      await expireSession(s);
      // The password changed on another device.
      state['authFails'] = true;
      await expectLater(
        s.reconnectWithStoredPassword(),
        throwsA(isA<SyncAuthException>()),
      );
      expect(s.isAuthenticated, false);
      expect(await s.hasStoredPassword, false);
    });

    test('disconnect forgets the remembered password', () async {
      final s = makeBiometricService()..biometricReconnect = true;
      await s.connect('https://x', 'a@b.com', 'pw', register: true);
      await s.disconnect();
      expect(await s.hasStoredPassword, false);
      expect(store.values, isEmpty);
    });

    test('deleteAccount forgets the remembered password', () async {
      final s = makeBiometricService()..biometricReconnect = true;
      await s.connect('https://x', 'a@b.com', 'pw', register: true);
      await s.deleteAccount();
      expect(await s.hasStoredPassword, false);
      expect(store.values, isEmpty);
    });

    test('password change → secret updated', () async {
      final s = makeBiometricService()..biometricReconnect = true;
      await s.connect('https://x', 'a@b.com', 'pw', register: true);
      await s.changePassword('pw', 'pw2');
      expect(await s.hasStoredPassword, true);
      final stored = await SyncCredentials(store: store)
          .read(serverUrl: 'https://x', email: 'a@b.com');
      expect(stored, 'pw2');
    });

    test('password change with the setting off → nothing kept', () async {
      final s = makeBiometricService()..biometricReconnect = true;
      await s.connect('https://x', 'a@b.com', 'pw', register: true);
      s.biometricReconnect = false;
      await s.changePassword('pw', 'pw2');
      expect(await s.hasStoredPassword, false);
    });

    test('keystore unavailable → the connection still succeeds', () async {
      final s = makeBiometricService()..biometricReconnect = true;
      store.writeError = Exception('keystore unavailable');
      await s.connect('https://x', 'a@b.com', 'pw', register: true);
      expect(s.isConfigured, true);
      expect(s.isAuthenticated, true);
      expect(await s.hasStoredPassword, false);
    });
  });
}
