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

/// Tests of the [SyncService] orchestration around the new endpoints:
/// `restoreVaultVersion` (restore server-side, then pull so the local file
/// and the unlocked vault follow) and the sessions (« Vos appareils »)
/// pass-through.
void main() {
  late Map<String, dynamic> state;
  late Directory tempDir;
  late String vaultPath;
  late SharedPreferences prefs;

  http.Response json(dynamic body, [int status = 200]) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
  );

  http.Client makeMock() => MockClient((request) async {
    final path = request.url.path;
    final method = request.method;
    if (path == '/api/login') return json({'token': 'tok'});
    final authed = request.headers['authorization'] == 'Bearer tok';
    if (!authed) return json({'error': 'unauthorized'}, 401);

    if (path == '/api/vault/meta' && method == 'GET') {
      final v = state['vault'] as Map<String, dynamic>?;
      if (v == null) return json({'error': 'no vault'}, 404);
      return json({
        'version': v['version'],
        'timestamp': v['timestamp'],
        'checksum': v['checksum'],
        'size': (v['blob'] as String).length,
      });
    }
    if (path == '/api/vault' && method == 'GET') {
      final v = state['vault'] as Map<String, dynamic>?;
      if (v == null) return json({'error': 'no vault'}, 404);
      return json(v);
    }
    final restoreMatch =
        RegExp(r'^/api/vault/history/(\d+)/restore$').firstMatch(path);
    if (restoreMatch != null && method == 'PUT') {
      final id = int.parse(restoreMatch.group(1)!);
      if (id != 7) return json({'error': 'not found'}, 404);
      // Le serveur restaure : timestamp monotone réassigné (plus récent que
      // tout ce que l'appareil a vu).
      state['vault'] = {
        'blob': base64.encode(Uint8List.fromList([9, 9, 9])),
        'version': 3,
        'timestamp': (state['vault']['timestamp'] as int) + 1000,
        'checksum': 'ff' * 32,
      };
      return json({
        'restored': true,
        'version': 3,
        'timestamp': state['vault']['timestamp'],
        'checksum': 'ff' * 32,
      });
    }
    if (path == '/api/sessions' && method == 'GET') {
      return json({
        'sessions': [
          {
            'id': 1,
            'label': 'Linux',
            'created_at': 1,
            'expires_at': 2,
            'current': true,
          },
        ],
      });
    }
    final revokeMatch = RegExp(r'^/api/sessions/(\d+)$').firstMatch(path);
    if (revokeMatch != null && method == 'DELETE') {
      final id = int.parse(revokeMatch.group(1)!);
      if (id != 1) return json({'error': 'not found'}, 404);
      return json({'revoked': true});
    }
    return json({'error': 'not found'}, 404);
  });

  SyncService makeService() => SyncService(
    vaultPath: vaultPath,
    prefs: prefs,
    clientFactory: (url) => SyncClient(url, httpClient: makeMock()),
    credentials: SyncCredentials(store: FakeSecretStore()),
  );

  setUp(() async {
    state = {
      'vault': {
        'blob': base64.encode(Uint8List.fromList([1, 2, 3])),
        'version': 1,
        'timestamp': 1700000000000,
        'checksum': 'aa' * 32,
      },
    };
    tempDir = await Directory.systemTemp.createTemp('sync_restore');
    vaultPath = '${tempDir.path}/vault.mpvault';
    await File(vaultPath)
        .writeAsBytes(Uint8List.fromList([1, 2, 3]), flush: true);
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  tearDown(() async => deleteTempDir(tempDir));

  test('restoreVaultVersion: restores server-side then pulls the result',
      () async {
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw');

    var replaced = false;
    s.onLocalReplaced = () async => replaced = true;

    final ok = await s.restoreVaultVersion(7);
    expect(ok, isTrue);

    // Le fichier local a été remplacé par le blob restauré…
    final local = await File(vaultPath).readAsBytes();
    expect(local, [9, 9, 9]);
    // …et l'app a été notifiée (rechargement du coffre déverrouillé).
    expect(replaced, isTrue);
  });

  test('restoreVaultVersion: unknown id → false, local untouched', () async {
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw');

    expect(await s.restoreVaultVersion(999), isFalse);
    expect(await File(vaultPath).readAsBytes(), [1, 2, 3]);
  });

  test('fetchSessions / revokeSession pass through to the client', () async {
    final s = makeService();
    await s.connect('https://x', 'a@b.com', 'pw');

    final sessions = (await s.fetchSessions())!;
    expect(sessions.single.label, 'Linux');
    expect(sessions.single.current, isTrue);

    expect(await s.revokeSession(1), isTrue);
    expect(await s.revokeSession(999), isFalse);
  });
}