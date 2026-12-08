import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:magicpassword/sync/sync_client.dart';
import 'package:magicpassword/sync/sync_credentials.dart';
import 'package:magicpassword/sync/sync_service.dart';

import 'fakes/fake_secret_store.dart';
import 'support/temp_dir.dart';

/// Reproduction of the field report:
///
/// - Linux app deletes an entry → the server gets it → Android pulls it. OK.
/// - Android app deletes an entry → "sync" → Linux "sync" → the entry is
///   STILL on the server.
///
/// Root cause: the server (before the fix) accepted a push only when
/// `stored.timestamp <= pushed.timestamp`, and the client stamps its push
/// with its OWN clock (`DateTime.now()`). When the Android device's clock is
/// BEHIND the timestamp already stored on the server (set by the Linux
/// machine, whose clock is correct), the push is rejected with 409. The app
/// then treats it as "server has a newer vault" (serverHasNewer), clears the
/// pending-push flag, and — because the local timestamp equals the server
/// timestamp — the next pull concludes "not newer" and does nothing.
/// The deletion is silently lost: local file has it gone, server keeps it.
///
/// Fix (server side): the server assigns the timestamp itself (its own
/// clock, monotonic) and no longer trusts the client's clock. The first test
/// below documents the bug against the OLD server rule; the second verifies
/// the fix against the NEW server rule.
void main() {
  late Map<String, dynamic> state;
  late Directory tempDir;
  late String vaultPath;
  late SharedPreferences prefs;
  /// Timestamp du coffre « poussé par Linux » : 2 minutes AHEAD de
  /// l'horloge du téléphone (c'est le retard d'horloge Android qui déclenche
  /// le bug).
  late int t0;

  http.Response json(dynamic body, [int status = 200]) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
  );

  /// `serverAssignedTs`:
  /// - `false` = OLD server rule (accept only if `stored.ts <= client.ts`,
  ///   store the client's timestamp) — the buggy behaviour.
  /// - `true` = NEW server rule (always accept, store the server's own
  ///   timestamp, monotonic: `max(now, stored + 1)`).
  http.Client makeMock({required bool serverAssignedTs}) =>
      MockClient((request) async {
        final path = request.url.path;
        if (path == '/api/register' || path == '/api/login') {
          return json({'token': 'tok'});
        }
        final authed = request.headers['authorization'] == 'Bearer tok';
        if (path == '/api/vault/meta' && request.method == 'GET') {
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
          if (!authed) return json({'error': 'unauthorized'}, 401);
          final v = state['vault'];
          if (v == null) return json({'error': 'no vault'}, 404);
          return json(v);
        }
        if (path == '/api/vault/lock' && request.method == 'POST') {
          if (!authed) return json({'error': 'unauthorized'}, 401);
          return json({
            'locked': true,
            'expires_at':
                DateTime.now().add(const Duration(minutes: 1)).millisecondsSinceEpoch,
          });
        }
        if (path == '/api/vault/lock' && request.method == 'DELETE') {
          if (!authed) return json({'error': 'unauthorized'}, 401);
          return json({'released': true});
        }
        if (path == '/api/vault' && request.method == 'PUT') {
          if (!authed) return json({'error': 'unauthorized'}, 401);
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final current = state['vault'] as Map<String, dynamic>?;
          if (serverAssignedTs) {
            // NEW rule: the client's timestamp is ignored; the server
            // assigns its own (monotonic).
            final storedTs = current?['timestamp'] as int? ?? 0;
            final now = DateTime.now().millisecondsSinceEpoch;
            final ts = now > storedTs ? now : storedTs + 1;
            state['vault'] = {
              'blob': body['blob'],
              'version': body['version'],
              'timestamp': ts,
              'checksum': body['checksum'],
            };
            return json({
              'stored': true,
              'version': body['version'],
              'timestamp': ts,
              'checksum': body['checksum'],
            });
          }
          // OLD rule: accept only if stored.ts <= client.ts.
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
        return json({'error': 'not found'}, 404);
      });

  SyncService makeService(
    SharedPreferences p, {
    required bool serverAssignedTs,
  }) =>
      SyncService(
        vaultPath: vaultPath,
        prefs: p,
        clientFactory: (url) =>
            SyncClient(url, httpClient: makeMock(serverAssignedTs: serverAssignedTs)),
        credentials: SyncCredentials(store: FakeSecretStore()),
      );

  /// Met en place l'état commun aux deux scénarios : le serveur détient le
  /// coffre poussé par le POSTE LINUX (horloge juste, timestamp T0 — 2 minutes
  /// AHEAD de l'horloge du téléphone), et l'app Android est déjà synchronisée
  /// avec cet état (même version/timestamp, même blob local).
  Future<SyncService> setupAndroid({required bool serverAssignedTs}) async {
    t0 = DateTime.now().millisecondsSinceEpoch + 120000;
    state['vault'] = {
      'blob': base64.encode([1, 2, 3]), // l'entrée est encore présente
      'version': 7,
      'timestamp': t0,
      'checksum': 'c-linux',
    };
    final s = makeService(prefs, serverAssignedTs: serverAssignedTs);
    await s.connect('https://x', 'a@b.com', 'pw', register: true);
    // connect() a pullé le coffre (plus récent que l'état local vide) :
    // fichier local remplacé, version/timestamp locaux = ceux du serveur.
    expect(await File(vaultPath).readAsBytes(), [1, 2, 3]);
    expect(s.version, 7);
    expect(s.timestamp, t0);
    return s;
  }

  setUp(() async {
    state = {};
    tempDir = await Directory.systemTemp.createTemp('sync_repro');
    vaultPath = '${tempDir.path}/vault.mpvault';
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  tearDown(() async => deleteTempDir(tempDir));

  test(
    'OLD server: Android clock behind → deletion silently lost (the bug)',
    () async {
      final s = await setupAndroid(serverAssignedTs: false);

      // L'utilisateur SUPPRIME une entrée sur Android : le contrôleur écrit
      // le nouveau fichier local et appelle onSaved → pushAfterSave. Le push
      // est horodaté à l'horloge Android (now), en RETARD sur T0.
      final blobDeleted = Uint8List.fromList([1, 2]); // entrée supprimée
      await File(vaultPath).writeAsBytes(blobDeleted);
      await s.pushAfterSave(blobDeleted);

      // Le push est rejeté (409) : l'app croit que le serveur est plus
      // récent, et le drapeau « push en attente » est effacé — le changement
      // ne sera jamais retenté.
      expect(s.serverHasNewer, true);
      expect(s.pushPending, false,
          reason: 'a 409 clears the pending-push flag — the change will '
              'never be retried');

      // L'utilisateur tape « Synchroniser » (bouton → syncNow : pull puis
      // push du local si le serveur n'a rien de plus récent).
      final result = await s.syncNow();

      // Le timestamp serveur est égal au local (le push rejeté ne l'a pas
      // fait avancer) : « pas plus récent » → rien n'est pullé, le push est
      // retenté…
      // …et rejeté une seconde fois (409). Le bouton renvoie pourtant
      // « à jour » — c'est le message trompeur vu dans le bug — pendant que
      // le drapeau serverHasNewer lève un avertissement orange dans les
      // réglages.
      expect(result, SyncNowResult.upToDate,
          reason: 'the button reports "up to date"…');
      expect(s.serverHasNewer, true, reason: '…while the warning flag is set');
      // Le serveur A ENCORE le blob Linux, entrée comprise.
      final serverBlob =
          (state['vault'] as Map<String, dynamic>)['blob'] as String;
      expect(serverBlob, base64.encode([1, 2, 3]),
          reason: 'BUG: the Android deletion never reached the server');
      // …tandis que le fichier local a l'entrée supprimée. Les deux côtés
      // divergent.
      expect(await File(vaultPath).readAsBytes(), [1, 2]);
      s.dispose();
    },
  );

  test(
    'syncNow: pulls a newer server, pushes a diverged local, else up to date',
    () async {
      // 1) Le local diverge (l'utilisateur a modifié le coffre hors ligne),
      //    le serveur n'a rien de plus récent → push.
      final s = await setupAndroid(serverAssignedTs: true);
      await File(vaultPath).writeAsBytes([1, 2, 4]);
      expect(await s.syncNow(), SyncNowResult.pushed);
      expect((state['vault'] as Map<String, dynamic>)['blob'],
          base64.encode([1, 2, 4]));

      // 2) Tout est à jour → upToDate (aucun push inutile).
      expect(await s.syncNow(), SyncNowResult.upToDate);

      // 3) Le serveur est plus récent (un autre appareil a poussé) → pull.
      state['vault'] = {
        'blob': base64.encode([9, 9]),
        'version': 9,
        'timestamp': t0 + 10000, // au-delà du ts local (t0 + 1)
        'checksum': 'c-other',
      };
      expect(await s.syncNow(), SyncNowResult.pulled);
      expect(await File(vaultPath).readAsBytes(), [9, 9]);
      s.dispose();
    },
  );

  test(
    'NEW server: Android clock behind → deletion reaches the server (the fix)',
    () async {
      final s = await setupAndroid(serverAssignedTs: true);

      // L'utilisateur SUPPRIME une entrée sur Android : pushAfterSave. Le
      // push est horodaté à l'horloge Android (en retard), mais le serveur
      // ignore l'horloge client et assigne son propre timestamp.
      final blobDeleted = Uint8List.fromList([1, 2]); // entrée supprimée
      await File(vaultPath).writeAsBytes(blobDeleted);
      await s.pushAfterSave(blobDeleted);

      // Accepté : pas de 409, pas de « serveur plus récent » fantôme.
      expect(s.serverHasNewer, false);
      expect(s.pushPending, false);
      final serverTs = (state['vault'] as Map<String, dynamic>)['timestamp'] as int;
      expect(serverTs, greaterThan(t0),
          reason: 'server-assigned timestamp, ahead of the stored one');
      // Le timestamp local est mis à jour avec celui assigné par le serveur.
      expect(s.timestamp, serverTs);

      // Le serveur a bien le blob « entrée supprimée ».
      final serverBlob =
          (state['vault'] as Map<String, dynamic>)['blob'] as String;
      expect(serverBlob, base64.encode([1, 2]));

      // Côté LINUX : un client synchronisé sur l'ANCIEN état (v7, ts T0),
      // dont le fichier local contient encore l'entrée (il n'a pas
      // synchronisé depuis la suppression).
      SharedPreferences.setMockInitialValues({
        'sync.version': 7,
        'sync.timestamp': t0,
      });
      final linuxPrefs = await SharedPreferences.getInstance();
      await File(vaultPath).writeAsBytes([1, 2, 3]); // entrée encore présente
      final linux = makeService(linuxPrefs, serverAssignedTs: true);
      await linux.connect('https://x', 'linux@b.com', 'pw', register: true);
      // connect() a pullé l'état serveur (plus récent que v7/T0).
      expect(await File(vaultPath).readAsBytes(), [1, 2],
          reason: 'the Linux pull brings the deletion');
      linux.dispose();
      s.dispose();
    },
  );
}
