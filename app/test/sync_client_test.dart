import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:magicpassword/sync/sync_client.dart';

/// Tests of the sync HTTP client (the server is simulated by [MockClient]).
void main() {
  late Map<String, dynamic> state; // simulated server state
  const goodToken = 'Bearer good-token';

  http.Response json(dynamic body, [int status = 200]) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
  );

  http.Client makeMock() => MockClient((request) async {
    final path = request.url.path;
    final authed = request.headers['authorization'] == goodToken;
    if (path == '/api/register') return json({'token': 'good-token'});
    if (path == '/api/login') return json({'token': 'good-token'});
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
    if (path == '/api/password' && request.method == 'POST') {
      if (!authed) return json({'error': 'unauthorized'}, 401);
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      // Simulates the check of the current password.
      if (body['currentPassword'] != state['password']) {
        return json({'error': 'invalid current password'}, 401);
      }
      state['password'] = body['newPassword'];
      return json({'changed': true});
    }
    return json({'error': 'not found'}, 404);
  });

  setUp(() => state = {'password': 'pw'});

  test('register → token', () async {
    final client = SyncClient('http://localhost:8888/', httpClient: makeMock());
    expect(await client.register('a@b.com', 'pw'), 'good-token');
  });

  test(
    'register: the registration token is sent when provided, absent otherwise',
    () async {
      Map<String, dynamic>? captured;
      final mock = MockClient((request) async {
        if (request.url.path == '/api/register') {
          captured = jsonDecode(request.body) as Map<String, dynamic>;
          return json({'token': 'good-token'});
        }
        return json({'error': 'not found'}, 404);
      });
      final client = SyncClient('https://x', httpClient: mock);

      await client.register('a@b.com', 'pw');
      expect(
        captured!.containsKey('registrationToken'),
        isFalse,
        reason: 'without a token, the field must not be sent',
      );

      await client.register('a@b.com', 'pw', registrationToken: 'let-me-in');
      expect(captured!['registrationToken'], 'let-me-in');
    },
  );

  test('login → token', () async {
    final client = SyncClient('https://x', httpClient: makeMock());
    expect(await client.login('a@b.com', 'pw'), 'good-token');
  });

  test('pull without a vault → null', () async {
    final client = SyncClient('https://x', httpClient: makeMock());
    expect(await client.pull('good-token'), isNull);
  });

  test('pull with a vault → VaultMeta', () async {
    state['vault'] = {
      'blob': base64.encode([1, 2, 3]),
      'version': 1,
      'timestamp': 1000,
      'checksum': 'abc',
    };
    final client = SyncClient('https://x', httpClient: makeMock());
    final meta = await client.pull('good-token');
    expect(meta, isNotNull);
    expect(meta!.blob, [1, 2, 3]);
    expect(meta.version, 1);
    expect(meta.timestamp, 1000);
    expect(meta.checksum, 'abc');
  });

  test('push stored → PushResult(stored: true)', () async {
    final client = SyncClient('https://x', httpClient: makeMock());
    final meta = VaultMeta(
      blob: Uint8List.fromList([1]),
      version: 1,
      timestamp: 1000,
      checksum: 'abc',
    );
    final result = await client.push('good-token', meta);
    expect(result.stored, true);
    expect(result.version, 1);
  });

  test(
    'push conflict (newer server) → SyncConflictException + current blob',
    () async {
      state['vault'] = {
        'blob': base64.encode([9]),
        'version': 2,
        'timestamp': 2000,
        'checksum': 'x',
      };
      final client = SyncClient('https://x', httpClient: makeMock());
      final meta = VaultMeta(
        blob: Uint8List.fromList([1]),
        version: 1,
        timestamp: 1000,
        checksum: 'abc',
      );
      await expectLater(
        client.push('good-token', meta),
        throwsA(
          isA<SyncConflictException>().having(
            (e) => e.currentBlob,
            'currentBlob',
            [9],
          ),
        ),
      );
    },
  );

  test('pull with an invalid token → SyncAuthException', () async {
    final client = SyncClient('https://x', httpClient: makeMock());
    await expectLater(
      client.pull('bad-token'),
      throwsA(isA<SyncAuthException>()),
    );
  });

  test('network error → SyncNetworkException', () async {
    final client = SyncClient(
      'https://x',
      httpClient: MockClient(
        (_) async => throw http.ClientException('no server'),
      ),
    );
    await expectLater(
      client.pull('good-token'),
      throwsA(isA<SyncNetworkException>()),
    );
  });

  test('changePassword → the server receives both current and new', () async {
    final client = SyncClient('https://x', httpClient: makeMock());
    await client.changePassword('good-token', 'pw', 'nouveau');
    expect(state['password'], 'nouveau');
  });

  test('changePassword with a wrong current → SyncAuthException', () async {
    final client = SyncClient('https://x', httpClient: makeMock());
    await expectLater(
      client.changePassword('good-token', 'wrong', 'nouveau'),
      throwsA(isA<SyncAuthException>()),
    );
  });

  test('changePassword with an invalid token → SyncAuthException', () async {
    final client = SyncClient('https://x', httpClient: makeMock());
    await expectLater(
      client.changePassword('bad-token', 'pw', 'nouveau'),
      throwsA(isA<SyncAuthException>()),
    );
  });

  group('HTTPS security of the sync server', () {
    test('isAllowedServerUrl accepts https and localhost/127.0.0.1/[::1]', () {
      expect(isAllowedServerUrl('https://sync.example.com'), isTrue);
      expect(isAllowedServerUrl('https://my-server.org:8888'), isTrue);
      expect(isAllowedServerUrl('http://localhost'), isTrue);
      expect(isAllowedServerUrl('http://localhost:8888'), isTrue);
      expect(isAllowedServerUrl('http://127.0.0.1:8888'), isTrue);
      expect(isAllowedServerUrl('http://[::1]:8888'), isTrue);
    });

    test('isAllowedServerUrl rejects remote http and non-http schemes', () {
      expect(isAllowedServerUrl('http://sync.example.com'), isFalse);
      expect(isAllowedServerUrl('http://192.168.1.10:8888'), isFalse);
      expect(isAllowedServerUrl('ftp://sync.example.com'), isFalse);
      expect(isAllowedServerUrl(''), isFalse);
      expect(isAllowedServerUrl('invalid-url'), isFalse);
    });

    test('SyncClient rejects remote http with a SyncException', () {
      expect(
        () => SyncClient('http://sync.example.com:8888'),
        throwsA(isA<SyncException>()),
      );
    });
  });
}
