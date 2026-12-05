import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:magicpassword/sync/sync_client.dart';

/// Tests of the sync client's new endpoint groups: vault history
/// (`GET/PUT api/vault/history…`) and sessions ("Your devices",
/// `GET/DELETE api/sessions`). The server is simulated by [MockClient];
/// a 404 on a route stands for an **old server** that does not know it —
/// the client returns `null` so the app can hide the screen.
void main() {
  late Map<String, dynamic> state;
  const goodToken = 'Bearer good-token';

  http.Response json(dynamic body, [int status = 200]) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
  );

  http.Client makeMock() => MockClient((request) async {
    final path = request.url.path;
    final method = request.method;
    if (path == '/api/login' && method == 'POST') {
      // Route anonyme : le corps est capturé pour le test du deviceLabel.
      state['loginBody'] = jsonDecode(request.body) as Map<String, dynamic>;
      return json({'token': 'good-token'});
    }
    // `state['oldServer']` : les routes inconnues renvoient le 404 générique
    // d'un serveur qui ne connaît pas l'historique / les sessions.
    final authed = request.headers['authorization'] == goodToken;
    if (!authed) return json({'error': 'unauthorized'}, 401);

    if (path == '/api/vault/history' && method == 'GET') {
      if (state['oldServer'] == true) return json({'error': 'not found'}, 404);
      return json({
        'entries': state['history'] ??
            [
              {
                'id': 7,
                'version': 3,
                'timestamp': 1700000000000,
                'checksum': 'ab' * 32,
                'size': 1234,
              },
            ],
      });
    }
    final restoreMatch =
        RegExp(r'^/api/vault/history/(\d+)/restore$').firstMatch(path);
    if (restoreMatch != null && method == 'PUT') {
      if (state['oldServer'] == true) return json({'error': 'not found'}, 404);
      final id = int.parse(restoreMatch.group(1)!);
      if (id != 7) return json({'error': 'not found'}, 404);
      state['restored'] = id;
      return json({
        'restored': true,
        'version': 3,
        'timestamp': 1700000001000,
        'checksum': 'cd' * 32,
        'size': 1234,
      });
    }
    if (path == '/api/sessions' && method == 'GET') {
      if (state['oldServer'] == true) return json({'error': 'not found'}, 404);
      return json({
        'sessions': state['sessions'] ??
            [
              {
                'id': 1,
                'label': 'Linux',
                'created_at': 1699999000000,
                'expires_at': 1700085400000,
                'current': true,
              },
              {
                'id': 2,
                'label': '',
                'created_at': 1699999100000,
                'expires_at': 1700085500000,
                'current': false,
              },
            ],
      });
    }
    final sessionMatch = RegExp(r'^/api/sessions/(\d+)$').firstMatch(path);
    if (sessionMatch != null && method == 'DELETE') {
      if (state['oldServer'] == true) return json({'error': 'not found'}, 404);
      final id = int.parse(sessionMatch.group(1)!);
      final revoked = (state['revoked'] as List? ?? []).contains(id) || id == 2;
      state['revoked'] = [...(state['revoked'] as List? ?? []), id];
      if (!revoked) return json({'error': 'not found'}, 404);
      return json({'revoked': true});
    }
    if (sessionMatch != null && method == 'PUT') {
      if (state['oldServer'] == true) return json({'error': 'not found'}, 404);
      final id = int.parse(sessionMatch.group(1)!);
      if (id != 1 && id != 2) return json({'error': 'not found'}, 404);
      final label = (jsonDecode(request.body) as Map)['label'];
      state['renamed'] = {'id': id, 'label': label};
      return json({'renamed': true, 'label': label});
    }
    return json({'error': 'not found'}, 404);
  });

  SyncClient makeClient() =>
      SyncClient('https://srv', httpClient: makeMock());

  setUp(() => state = {});

  group('vault history', () {
    test('lists versions (newest first, no blob)', () async {
      final entries = (await makeClient().vaultHistory('good-token'))!;
      expect(entries, hasLength(1));
      expect(entries.single.id, 7);
      expect(entries.single.version, 3);
      expect(entries.single.timestamp, 1700000000000);
      expect(entries.single.size, 1234);
    });

    test('old server (404 on the route) → null, not an error', () async {
      state['oldServer'] = true;
      expect(await makeClient().vaultHistory('good-token'), isNull);
    });

    test('restore PUTs the right route and returns the new meta', () async {
      final meta = await makeClient().restoreVault('good-token', 7);
      expect(state['restored'], 7);
      expect(meta, isNotNull);
      expect(meta!.timestamp, 1700000001000);
      expect(meta.checksum, 'cd' * 32);
    });

    test('restoring an unknown id → null (404)', () async {
      expect(await makeClient().restoreVault('good-token', 999), isNull);
    });

    test('a refused token raises SyncAuthException', () async {
      expect(
        () => makeClient().vaultHistory('mauvais-jeton'),
        throwsA(isA<SyncAuthException>()),
      );
    });
  });

  group('sessions ("Your devices")', () {
    test('lists sessions with the caller marked current', () async {
      final sessions = (await makeClient().sessions('good-token'))!;
      expect(sessions, hasLength(2));
      expect(sessions.where((s) => s.current), hasLength(1));
      expect(sessions.first.current, isTrue);
      expect(sessions.first.label, 'Linux');
      expect(sessions.last.label, '');
      expect(sessions.first.createdAt, 1699999000000);
      expect(sessions.first.expiresAt, 1700085400000);
    });

    test('old server (404 on the route) → null, not an error', () async {
      state['oldServer'] = true;
      expect(await makeClient().sessions('good-token'), isNull);
    });

    test('revoking a known session → true', () async {
      expect(await makeClient().revokeSession('good-token', 2), isTrue);
      expect(state['revoked'], [2]);
    });

    test('revoking an unknown session → false (no oracle)', () async {
      expect(await makeClient().revokeSession('good-token', 999), isFalse);
    });

    test('renaming a known session → true, label sent as {label}', () async {
      expect(
        await makeClient().renameSession('good-token', 2, 'Tablette de Marie'),
        isTrue,
      );
      expect(state['renamed'],
          {'id': 2, 'label': 'Tablette de Marie'});
    });

    test('renaming an unknown session → false (no oracle)', () async {
      expect(await makeClient().renameSession('good-token', 999, 'x'), isFalse);
    });

    test('renaming on an old server (404) → false, not an error', () async {
      state['oldServer'] = true;
      expect(await makeClient().renameSession('good-token', 1, 'x'), isFalse);
    });
  });

  group('device label', () {
    test('login sends deviceLabel when provided', () async {
      await makeClient()
          .login('a@b.com', 'pw', deviceLabel: 'Android');
      expect(state['loginBody']['deviceLabel'], 'Android');
    });

    test('login omits deviceLabel when empty (old servers untouched)',
        () async {
      await makeClient().login('a@b.com', 'pw');
      expect(
        (state['loginBody'] as Map).containsKey('deviceLabel'),
        isFalse,
      );
    });
  });
}