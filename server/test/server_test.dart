import 'dart:convert';

import 'package:magicpassword_server/server.dart';
import 'package:pointycastle/key_derivators/api.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

/// Sync server tests (E2E: the server only stores encrypted data). The shelf
/// handler is called directly (no socket).
void main() {
  final h = Harness();

  setUp(h.start);
  tearDown(h.close);

  test('register → token', () async {
    final token = await h.register('a@b.com', 'secret123');
    expect(token, isNotEmpty);
  });

  test('register duplicate email → 409', () async {
    await h.register('a@b.com', 'secret123');
    final r =
        await h.call('POST', 'api/register', body: {'email': 'a@b.com', 'password': 'secret123'});
    expect(r.statusCode, 409);
  });

  test('register missing fields → 400', () async {
    final r = await h.call('POST', 'api/register', body: {'email': 'a@b.com'});
    expect(r.statusCode, 400);
  });

  test('register: email or password too long → 400', () async {
    expect(
        (await h.call('POST', 'api/register',
            body: {'email': 'a@${'b' * 300}.com', 'password': 'secret123'}))
            .statusCode,
        400);
    expect(
        (await h.call('POST', 'api/register',
            body: {'email': 'a@b.com', 'password': 'x' * 300}))
            .statusCode,
        400);
    // The bounds themselves pass.
    expect(
        (await h.call('POST', 'api/register',
            body: {'email': 'a@${'b' * 247}.com', 'password': 'x' * 256}))
            .statusCode,
        200);
  });

  test('login: email or password too long → 400', () async {
    await h.register('a@b.com', 'secret123');
    expect(
        (await h.call('POST', 'api/login',
            body: {'email': 'a@${'b' * 300}.com', 'password': 's'}))
            .statusCode,
        400);
    expect(
        (await h.call('POST', 'api/login',
            body: {'email': 'a@b.com', 'password': 'x' * 300}))
            .statusCode,
        400);
  });

  test('vault: checksum too long → 400', () async {
    final token = await h.register('a@b.com', 'secret123');
    final r = await h.call('PUT', 'api/vault', token: token, body: {
      'blob': base64.encode([1]),
      'version': 1,
      'timestamp': 1000,
      'checksum': 'c' * 200,
    });
    expect(r.statusCode, 400);
  });

  test('registration open by default (no token configured)', () async {
    expect(
        (await h.call('POST', 'api/register',
            body: {'email': 'a@b.com', 'password': 'secret123'}))
            .statusCode,
        200);
  });

  test('registration token: missing/wrong → 403, correct → 200', () async {
    final guarded = SyncServer(h.db, null, const Duration(hours: 24), null, 'let-me-in');

    Future<Response> reg(Map<String, dynamic> body) async => guarded.handler(
        Request(
            'POST',
            Uri.parse('http://localhost/api/register'),
            headers: {'content-type': 'application/json'},
            body: jsonEncode(body)));

    // Missing token.
    expect((await reg({'email': 'a@b.com', 'password': 'secret123'})).statusCode, 403);
    // Wrong token.
    expect(
        (await reg(
                {'email': 'a@b.com', 'password': 'secret123', 'registrationToken': 'wrong'}))
            .statusCode,
        403);
    // Correct token → account created.
    expect(
        (await reg(
                {'email': 'a@b.com', 'password': 'secret123', 'registrationToken': 'let-me-in'}))
            .statusCode,
        200);
    // No oracle: without a valid token, an already-taken email returns 403 (not 409).
    expect(
        (await reg(
                {'email': 'a@b.com', 'password': 'otherpass', 'registrationToken': 'wrong'}))
            .statusCode,
        403);
    // Login stays reachable without a token.
    final login = await guarded.handler(Request(
        'POST',
        Uri.parse('http://localhost/api/login'),
        headers: {'content-type': 'application/json'},
        body: jsonEncode({'email': 'a@b.com', 'password': 'secret123'})));
    expect(login.statusCode, 200);
  });

  test('sessions: capped per user, the oldest are purged',
      () async {
    await h.register('a@b.com', 'secret123');
    final tokens = <String>[];
    for (var i = 0; i < Db.maxSessionsPerUser + 3; i++) {
      // Spaced out so that created_at is strictly increasing (the purge order
      // relies on it).
      if (i > 0) await Future<void>.delayed(const Duration(milliseconds: 2));
      final r = await h.call('POST', 'api/login',
          body: {'email': 'a@b.com', 'password': 'secret123'});
      expect(r.statusCode, 200);
      tokens.add((await h.json(r))['token'] as String);
    }
    // The 3 oldest sessions are purged (401) — including the registration one,
    // the oldest of all.
    for (final old in tokens.take(3)) {
      expect((await h.call('GET', 'api/vault', token: old)).statusCode, 401);
    }
    // The [maxSessionsPerUser] most recent ones stay valid (404 = authenticated,
    // no vault yet).
    for (final fresh in tokens.skip(3)) {
      expect((await h.call('GET', 'api/vault', token: fresh)).statusCode, 404);
    }
  });

  test('login correct → token', () async {
    await h.register('a@b.com', 'secret123');
    final r =
        await h.call('POST', 'api/login', body: {'email': 'a@b.com', 'password': 'secret123'});
    expect(r.statusCode, 200);
    expect((await h.json(r))['token'], isNotEmpty);
  });

  test('login wrong password → 401', () async {
    await h.register('a@b.com', 'secret123');
    final r =
        await h.call('POST', 'api/login', body: {'email': 'a@b.com', 'password': 'wrong'});
    expect(r.statusCode, 401);
  });

  test('vault: 404 → put → get round-trip', () async {
    final token = await h.register('a@b.com', 'secret123');
    // No vault yet.
    var r = await h.call('GET', 'api/vault', token: token);
    expect(r.statusCode, 404);
    // Push (the client timestamp is ignored: the server assigns its own).
    final blob = base64.encode([1, 2, 3, 4]);
    final before = DateTime.now().millisecondsSinceEpoch;
    r = await h.call('PUT', 'api/vault', token: token,
        body: {'blob': blob, 'version': 1, 'timestamp': 1000, 'checksum': 'abc'});
    expect(r.statusCode, 200);
    expect((await h.json(r))['stored'], true);
    // Pull.
    r = await h.call('GET', 'api/vault', token: token);
    expect(r.statusCode, 200);
    final v = await h.json(r);
    expect(base64Decode(v['blob'] as String), [1, 2, 3, 4]);
    expect(v['version'], 1);
    expect(v['timestamp'], greaterThanOrEqualTo(before),
        reason: 'server-assigned timestamp, not the client\'s');
    expect(v['checksum'], 'abc');
  });

  test(
      'vault: push with an OLD client timestamp is accepted (server clock is the only clock)',
      () async {
    final token = await h.register('a@b.com', 'secret123');
    await h.call('PUT', 'api/vault', token: token,
        body: {'blob': base64.encode([1]), 'version': 1, 'timestamp': 2000, 'checksum': 'a'});
    // A device whose clock is BEHIND the stored timestamp (set by another
    // device with a correct clock) pushes: previously rejected with 409, and
    // the app silently dropped the change — a deletion on a lagging phone
    // never reached the server. Now: accepted, server-assigned timestamp.
    final r = await h.call('PUT', 'api/vault', token: token,
        body: {'blob': base64.encode([9]), 'version': 2, 'timestamp': 1000, 'checksum': 'b'});
    expect(r.statusCode, 200);
    final v = await h.json(r);
    expect(v['stored'], true);
    expect(v['timestamp'], greaterThan(2000),
        reason: 'monotonic, independent of the client clock');
    // The last push wins.
    final pulled = await h.json(await h.call('GET', 'api/vault', token: token));
    expect(base64Decode(pulled['blob'] as String), [9]);
  });

  test('vault: timestamps are strictly increasing (monotonic) across pushes',
      () async {
    final token = await h.register('a@b.com', 'secret123');
    var previous = 0;
    for (var i = 0; i < 5; i++) {
      final r = await h.call('PUT', 'api/vault', token: token,
          body: {'blob': base64.encode([i]), 'version': i + 1, 'timestamp': 1000, 'checksum': 'c'});
      final ts = (await h.json(r))['timestamp'] as int;
      expect(ts, greaterThan(previous),
          reason: 'even for rapid pushes the server timestamp must advance');
      previous = ts;
    }
  });

  test('vault: newer timestamp stored', () async {
    final token = await h.register('a@b.com', 'secret123');
    await h.call('PUT', 'api/vault', token: token,
        body: {'blob': base64.encode([1]), 'version': 1, 'timestamp': 1000, 'checksum': 'a'});
    final r = await h.call('PUT', 'api/vault', token: token,
        body: {'blob': base64.encode([2]), 'version': 2, 'timestamp': 2000, 'checksum': 'b'});
    expect(r.statusCode, 200);
    expect((await h.json(r))['stored'], true);
  });

  test('vault: meta returns version/timestamp/checksum/size, no blob', () async {
    final token = await h.register('a@b.com', 'secret123');
    var r = await h.call('GET', 'api/vault/meta', token: token);
    expect(r.statusCode, 404, reason: 'no vault yet');

    final blob = base64.encode([1, 2, 3, 4]);
    await h.call('PUT', 'api/vault', token: token,
        body: {'blob': blob, 'version': 7, 'timestamp': 1234, 'checksum': 'abc'});

    r = await h.call('GET', 'api/vault/meta', token: token);
    expect(r.statusCode, 200);
    final meta = await h.json(r);
    expect(meta['version'], 7);
    expect(meta['timestamp'], greaterThan(0),
        reason: 'server-assigned, not the client\'s 1234');
    expect(meta['checksum'], 'abc');
    expect(meta['size'], 4);
    expect(meta.containsKey('blob'), isFalse,
        reason: 'the whole point: no envelope over the wire');
  });

  test('vault: meta requires a valid session (401)', () async {
    expect((await h.call('GET', 'api/vault/meta')).statusCode, 401);
    expect((await h.call('GET', 'api/vault/meta', token: 'nope')).statusCode, 401);
  });

  test('vault: invalid base64 blob → 400', () async {
    final token = await h.register('a@b.com', 'secret123');
    final r = await h.call('PUT', 'api/vault', token: token,
        body: {'blob': '!!!', 'version': 1, 'timestamp': 1000, 'checksum': 'a'});
    expect(r.statusCode, 400);
  });

  test('vault: far-future or negative client timestamp is ignored (not trusted)',
      () async {
    final token = await h.register('a@b.com', 'secret123');
    final futureTs =
        DateTime.now().millisecondsSinceEpoch + const Duration(hours: 1).inMilliseconds;
    final now = DateTime.now().millisecondsSinceEpoch;
    // Previously → 400. Now the client clock is simply not trusted: the push
    // is accepted and the server assigns its own timestamp.
    final r1 = await h.call('PUT', 'api/vault', token: token,
        body: {'blob': base64.encode([1]), 'version': 1, 'timestamp': futureTs, 'checksum': 'a'});
    expect(r1.statusCode, 200);
    expect((await h.json(r1))['timestamp'], lessThan(futureTs),
        reason: 'the far-future client value must not be stored');

    final r2 = await h.call('PUT', 'api/vault', token: token,
        body: {'blob': base64.encode([2]), 'version': 2, 'timestamp': -1, 'checksum': 'b'});
    expect(r2.statusCode, 200);
    expect((await h.json(r2))['timestamp'], greaterThanOrEqualTo(now));
  });

  test('unauthenticated request → 401', () async {
    expect((await h.call('GET', 'api/vault')).statusCode, 401);
    expect((await h.call('PUT', 'api/vault', body: {'blob': 'x'})).statusCode, 401);
  });

  test('deleting the account → login impossible', () async {
    final token = await h.register('a@b.com', 'secret123');
    expect((await h.call('DELETE', 'api/account', token: token)).statusCode, 204);
    final login =
        await h.call('POST', 'api/login', body: {'email': 'a@b.com', 'password': 'secret123'});
    expect(login.statusCode, 401);
  });

  test('change password: correct current → 200, login with the new one', () async {
    final token = await h.register('a@b.com', 'secret123');
    final r = await h.call('POST', 'api/password', token: token,
        body: {'currentPassword': 'secret123', 'newPassword': 'nouveau123'});
    expect(r.statusCode, 200);
    expect((await h.json(r))['changed'], true);
    // The old password no longer works.
    expect(
        (await h.call('POST', 'api/login',
            body: {'email': 'a@b.com', 'password': 'secret123'}))
            .statusCode,
        401);
    // The new password works.
    expect(
        (await h.call('POST', 'api/login',
            body: {'email': 'a@b.com', 'password': 'nouveau123'}))
            .statusCode,
        200);
  });

  test('change password: wrong current → 401, password unchanged', () async {
    final token = await h.register('a@b.com', 'secret123');
    final r = await h.call('POST', 'api/password', token: token,
        body: {'currentPassword': 'wrong', 'newPassword': 'nouveau123'});
    expect(r.statusCode, 401);
    // The original password still works.
    expect(
        (await h.call('POST', 'api/login',
            body: {'email': 'a@b.com', 'password': 'secret123'}))
            .statusCode,
        200);
  });

  test('change password: missing/empty fields → 400', () async {
    final token = await h.register('a@b.com', 'secret123');
    // Missing newPassword.
    expect(
        (await h.call('POST', 'api/password',
            token: token, body: {'currentPassword': 'secret123'}))
            .statusCode,
        400);
    // Missing currentPassword.
    expect(
        (await h.call('POST', 'api/password',
            token: token, body: {'newPassword': 'nouveau123'}))
            .statusCode,
        400);
    // Empty newPassword.
    expect(
        (await h.call('POST', 'api/password',
            token: token,
            body: {'currentPassword': 'secret123', 'newPassword': ''}))
            .statusCode,
        400);
  });

  test('change password: new one too long → 400', () async {
    final token = await h.register('a@b.com', 'secret123');
    expect(
        (await h.call('POST', 'api/password',
            token: token,
            body: {'currentPassword': 'secret123', 'newPassword': 'x' * 300}))
            .statusCode,
        400);
  });

  test('change password: unauthenticated → 401', () async {
    await h.register('a@b.com', 'secret123');
    expect(
        (await h.call('POST', 'api/password',
            body: {'currentPassword': 'secret123', 'newPassword': 'nouveau123'}))
            .statusCode,
        401);
  });

  test('change password: logs out the other sessions, keeps the current one',
      () async {
    final token = await h.register('a@b.com', 'secret123');
    // A second session (another device).
    final login = await h.call('POST', 'api/login',
        body: {'email': 'a@b.com', 'password': 'secret123'});
    final otherToken = (await h.json(login))['token'] as String;
    expect(otherToken, isNot(token));
    // Both sessions are valid before the change (404 = authenticated, no
    // vault yet).
    expect((await h.call('GET', 'api/vault', token: token)).statusCode, 404);
    expect((await h.call('GET', 'api/vault', token: otherToken)).statusCode, 404);
    // Changes the password from the current session.
    final r = await h.call('POST', 'api/password', token: token,
        body: {'currentPassword': 'secret123', 'newPassword': 'nouveau123'});
    expect(r.statusCode, 200);
    // The current session stays valid.
    expect((await h.call('GET', 'api/vault', token: token)).statusCode, 404);
    // The other session is logged out.
    expect((await h.call('GET', 'api/vault', token: otherToken)).statusCode, 401);
  });

  test('two isolated accounts (distinct blobs)', () async {
    final t1 = await h.register('a@b.com', 'secret1aa');
    final t2 = await h.register('c@d.com', 'secret2aa');
    await h.call('PUT', 'api/vault', token: t1,
        body: {'blob': base64.encode([1]), 'version': 1, 'timestamp': 1000, 'checksum': 'a'});
    await h.call('PUT', 'api/vault', token: t2,
        body: {'blob': base64.encode([2]), 'version': 1, 'timestamp': 1000, 'checksum': 'b'});
    final v1 = await h.json(await h.call('GET', 'api/vault', token: t1));
    final v2 = await h.json(await h.call('GET', 'api/vault', token: t2));
    expect(base64Decode(v1['blob'] as String), [1]);
    expect(base64Decode(v2['blob'] as String), [2]);
  });

  const day = 24 * 60 * 60 * 1000;

  test('purge: inactive account deleted, active account kept', () async {
    await h.register('a@b.com', 'secret1aa');
    await h.register('c@d.com', 'secret2aa');
    // Ages a@b.com (inactive for 60 days).
    final now = DateTime.now().millisecondsSinceEpoch;
    final userA = h.db.userByEmail('a@b.com')!;
    h.db.setLastAccessAt(userA.$1, now - 60 * day);
    // Purge beyond 30 days of inactivity.
    final purged = h.db.purgeStaleUsers(now - 30 * day);
    expect(purged, 1); // only a@b.com is purged
    expect(h.db.userByEmail('a@b.com'), isNull);
    expect(h.db.userByEmail('c@d.com'), isNotNull); // active, kept
  });

  test('purge: a vault access refreshes last_access_at (account kept)',
      () async {
    final token = await h.register('a@b.com', 'secret123');
    final now = DateTime.now().millisecondsSinceEpoch;
    final user = h.db.userByEmail('a@b.com')!;
    h.db.setLastAccessAt(user.$1, now - 60 * day); // inactive for 60 days
    // An access (pull, even without a vault → 404) refreshes last_access_at.
    await h.call('GET', 'api/vault', token: token);
    // The account is now active: nothing to purge.
    final purged = h.db.purgeStaleUsers(now - 30 * day);
    expect(purged, 0);
    expect(h.db.userByEmail('a@b.com'), isNotNull);
  });

  test('audit: register/push/pull logged (who, what, when)', () async {
    final lines = <String>[];
    final audited = SyncServer(h.db, null, const Duration(hours: 24), lines.add);

    Future<Map<String, dynamic>> callAudited(String method, String path,
        {Map<String, dynamic>? body, String? token}) async {
      final headers = <String, Object>{'content-type': 'application/json'};
      if (token != null) headers['authorization'] = 'Bearer $token';
      final r = await audited.handler(Request(method,
          Uri.parse('http://localhost/$path'),
          headers: headers,
          body: body == null ? null : jsonEncode(body)));
      final text = await r.readAsString();
      return text.isEmpty ? <String, dynamic>{} : jsonDecode(text) as Map<String, dynamic>;
    }

    final reg = await callAudited('POST', 'api/register',
        body: {'email': 'audit@x.com', 'password': 'secret123'});
    final token = reg['token'] as String;
    await callAudited('PUT', 'api/vault', token: token, body: {
      'blob': base64Encode([1, 2]),
      'version': 4,
      'timestamp': 1000,
      'checksum': 'c',
    });
    await callAudited('GET', 'api/vault', token: token);

    expect(lines.any((l) => l.contains('REGISTER audit@x.com ok')), isTrue);
    expect(
        lines.any((l) =>
            l.contains('PUSH audit@x.com v=4') && l.contains('stored')),
        isTrue);
    expect(lines.any((l) => l.contains('PULL audit@x.com v=4')), isTrue);
    // Every line starts with an ISO-8601 timestamp ("when").
    expect(
        lines.every((l) => RegExp(r'^\d{4}-\d{2}-\d{2}T').hasMatch(l)), isTrue);
    // No secret in the log: no password, no token, no blob.
    expect(lines.any((l) => l.contains('secret123')), isFalse);
    expect(lines.any((l) => l.contains(token)), isFalse);
  });

  test('rate limit: repeated login failures return 429', () async {
    final limiter = RateLimiter(maxFailures: 3, window: const Duration(minutes: 1));
    final throttledServer = SyncServer(h.db, null, const Duration(hours: 24), null, '', limiter);

    Future<Response> loginAttempt(String pwd) async {
      final req = Request(
        'POST',
        Uri.parse('http://localhost/api/login'),
        headers: {'content-type': 'application/json'},
        body: jsonEncode({'email': 'target@x.com', 'password': pwd}),
      );
      return await throttledServer.handler(req);
    }

    // 3 failures (401)
    for (var i = 0; i < 3; i++) {
      expect((await loginAttempt('wrong$i')).statusCode, 401);
    }
    // The 4th failure is blocked by the rate limiter (429)
    expect((await loginAttempt('wrong4')).statusCode, 429);
  });

  test('rate limit: excessive registrations from the same IP return 429', () async {
    final limiter = RateLimiter(maxRegistrations: 2, window: const Duration(minutes: 1));
    final throttledServer = SyncServer(h.db, null, const Duration(hours: 24), null, '', limiter);

    Future<Response> regAttempt(String email) async {
      final req = Request(
        'POST',
        Uri.parse('http://localhost/api/register'),
        headers: {'content-type': 'application/json'},
        body: jsonEncode({'email': email, 'password': 'secret123'}),
      );
      return await throttledServer.handler(req);
    }

    expect((await regAttempt('user1@x.com')).statusCode, 200);
    expect((await regAttempt('user2@x.com')).statusCode, 200);
    // 3rd attempt exceeds the limit
    expect((await regAttempt('user3@x.com')).statusCode, 429);
  });

  test('auth: verifyPassword accepte les hashs Argon2id et les hashs legacy Argon2d', () {
    final auth = Auth();
    final salt = auth.randomSalt();
    final hashId = auth.hashPassword('test-pw', salt, type: Argon2Parameters.ARGON2_id);
    final hashD = auth.hashPassword('test-pw', salt, type: Argon2Parameters.ARGON2_d);

    expect(auth.verifyPassword('test-pw', salt, hashId), isTrue);
    expect(auth.verifyPassword('test-pw', salt, hashD), isTrue);
    expect(auth.verifyPassword('wrong-pw', salt, hashId), isFalse);
    expect(auth.verifyPassword('wrong-pw', salt, hashD), isFalse);
  });

  test('login migre automatiquement un compte legacy Argon2d vers Argon2id', () async {
    final auth = Auth();
    final salt = auth.randomSalt();
    final legacyHash = auth.hashPassword('secret123', salt, type: Argon2Parameters.ARGON2_d);
    h.db.createUser('legacy@x.com', legacyHash, salt, DateTime.now().millisecondsSinceEpoch);

    // Vérifie que le hash initial est bien Argon2d
    final userBefore = h.db.userByEmail('legacy@x.com')!;
    expect(auth.verifyPasswordWithUpgradeCheck('secret123', userBefore.$3, userBefore.$2).$2, isTrue);

    // Connexion réussie
    final r = await h.call('POST', 'api/login', body: {'email': 'legacy@x.com', 'password': 'secret123'});
    expect(r.statusCode, 200);

    // Vérifie que le hash stocké a été automatiquement migré vers Argon2id (needsUpgrade == false)
    final userAfter = h.db.userByEmail('legacy@x.com')!;
    final check = auth.verifyPasswordWithUpgradeCheck('secret123', userAfter.$3, userAfter.$2);
    expect(check.$1, isTrue);
    expect(check.$2, isFalse);
  });

  test('erreur inattendue → 500 avec id corrélé et ligne de journal', () async {
    // Une base fermée sous les pieds du serveur : la requête lève une exception
    // sqlite (pas une _ApiError), qui tombe dans le catch global de `_route`.
    final lines = <String>[];
    final db = Db.open(':memory:');
    final server = SyncServer(db, null, const Duration(hours: 24), lines.add);
    db.close();

    final res = await server.handler(Request(
      'POST',
      Uri.parse('http://localhost/api/login'),
      headers: {'content-type': 'application/json'},
      body: jsonEncode({'email': 'a@b.com', 'password': 'secret123'}),
    ));

    expect(res.statusCode, 500);
    final body = jsonDecode(await res.readAsString()) as Map<String, dynamic>;
    expect(body['error'], 'internal error');
    // L'id de corrélation : 8 caractères hex, présent dans la réponse…
    expect(body['id'], matches(RegExp(r'^[0-9a-f]{8}$')));
    // …et dans le journal, avec la pile et le chemin (rien de secret).
    final logged =
        lines.where((l) => l.contains('id=${body['id']}')).toList();
    expect(logged, isNotEmpty);
    expect(logged.first, contains('INTERNAL'));
    expect(logged.first, contains('/api/login'));
    // La pile est journalisée (au moins une ligne « # » de StackTrace).
    expect(logged.first, contains(RegExp(r'#\d+\s+')));
    // Le corps de la réponse ne fuite pas la pile.
    expect(jsonEncode(body), isNot(contains('#0 ')));
  });
}
