import 'dart:convert';

import 'package:magicpassword_server/server.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

/// Tests du serveur de synchronisation (E2E : le serveur ne stocke que du
/// chiffré). On appelle le handler shelf directement (pas de socket).
void main() {
  late Db db;
  late SyncServer server;

  setUp(() {
    db = Db.open(':memory:');
    server = SyncServer(db);
  });

  Future<Response> call(String method, String path,
      {Map<String, dynamic>? body, String? token}) async {
    final headers = <String, Object>{'content-type': 'application/json'};
    if (token != null) headers['authorization'] = 'Bearer $token';
    final request = Request(
      method,
      Uri.parse('http://localhost/$path'),
      headers: headers,
      body: body == null ? null : jsonEncode(body),
    );
    return server.handler(request);
  }

  Future<Map<String, dynamic>> json(Response r) async =>
      jsonDecode(await r.readAsString()) as Map<String, dynamic>;

  Future<String> register(String email, String password) async {
    final r = await call('POST', 'api/register',
        body: {'email': email, 'password': password});
    final body = await json(r);
    expect(r.statusCode, 200, reason: body.toString());
    return body['token'] as String;
  }

  test('register → token', () async {
    final token = await register('a@b.com', 'secret');
    expect(token, isNotEmpty);
  });

  test('register duplicate email → 409', () async {
    await register('a@b.com', 'secret');
    final r =
        await call('POST', 'api/register', body: {'email': 'a@b.com', 'password': 'x'});
    expect(r.statusCode, 409);
  });

  test('register missing fields → 400', () async {
    final r = await call('POST', 'api/register', body: {'email': 'a@b.com'});
    expect(r.statusCode, 400);
  });

  test('login correct → token', () async {
    await register('a@b.com', 'secret');
    final r =
        await call('POST', 'api/login', body: {'email': 'a@b.com', 'password': 'secret'});
    expect(r.statusCode, 200);
    expect((await json(r))['token'], isNotEmpty);
  });

  test('login wrong password → 401', () async {
    await register('a@b.com', 'secret');
    final r =
        await call('POST', 'api/login', body: {'email': 'a@b.com', 'password': 'wrong'});
    expect(r.statusCode, 401);
  });

  test('vault: 404 → put → get round-trip', () async {
    final token = await register('a@b.com', 'secret');
    // Pas encore de coffre.
    var r = await call('GET', 'api/vault', token: token);
    expect(r.statusCode, 404);
    // Push.
    final blob = base64.encode([1, 2, 3, 4]);
    r = await call('PUT', 'api/vault', token: token,
        body: {'blob': blob, 'version': 1, 'timestamp': 1000, 'checksum': 'abc'});
    expect(r.statusCode, 200);
    expect((await json(r))['stored'], true);
    // Pull.
    r = await call('GET', 'api/vault', token: token);
    expect(r.statusCode, 200);
    final v = await json(r);
    expect(base64Decode(v['blob'] as String), [1, 2, 3, 4]);
    expect(v['version'], 1);
    expect(v['timestamp'], 1000);
    expect(v['checksum'], 'abc');
  });

  test('vault: timestamp plus ancien rejeté (409) + coffre courant renvoyé',
      () async {
    final token = await register('a@b.com', 'secret');
    await call('PUT', 'api/vault', token: token,
        body: {'blob': base64.encode([1]), 'version': 1, 'timestamp': 2000, 'checksum': 'a'});
    // Push plus ancien → rejeté, le coffre courant (plus récent) est renvoyé.
    final r = await call('PUT', 'api/vault', token: token,
        body: {'blob': base64.encode([9]), 'version': 2, 'timestamp': 1000, 'checksum': 'b'});
    expect(r.statusCode, 409);
    final v = await json(r);
    expect(v['stored'], false);
    expect(v['timestamp'], 2000);
    expect(base64Decode(v['blob'] as String), [1]);
  });

  test('vault: timestamp plus récent stocké', () async {
    final token = await register('a@b.com', 'secret');
    await call('PUT', 'api/vault', token: token,
        body: {'blob': base64.encode([1]), 'version': 1, 'timestamp': 1000, 'checksum': 'a'});
    final r = await call('PUT', 'api/vault', token: token,
        body: {'blob': base64.encode([2]), 'version': 2, 'timestamp': 2000, 'checksum': 'b'});
    expect(r.statusCode, 200);
    expect((await json(r))['stored'], true);
  });

  test('vault: blob base64 invalide → 400', () async {
    final token = await register('a@b.com', 'secret');
    final r = await call('PUT', 'api/vault', token: token,
        body: {'blob': '!!!', 'version': 1, 'timestamp': 1000, 'checksum': 'a'});
    expect(r.statusCode, 400);
  });

  test('requête non authentifiée → 401', () async {
    expect((await call('GET', 'api/vault')).statusCode, 401);
    expect((await call('PUT', 'api/vault', body: {'blob': 'x'})).statusCode, 401);
  });

  test('supprimer le compte → login impossible', () async {
    final token = await register('a@b.com', 'secret');
    expect((await call('DELETE', 'api/account', token: token)).statusCode, 204);
    final login =
        await call('POST', 'api/login', body: {'email': 'a@b.com', 'password': 'secret'});
    expect(login.statusCode, 401);
  });

  test('deux comptes isolés (blobs distincts)', () async {
    final t1 = await register('a@b.com', 'secret1');
    final t2 = await register('c@d.com', 'secret2');
    await call('PUT', 'api/vault', token: t1,
        body: {'blob': base64.encode([1]), 'version': 1, 'timestamp': 1000, 'checksum': 'a'});
    await call('PUT', 'api/vault', token: t2,
        body: {'blob': base64.encode([2]), 'version': 1, 'timestamp': 1000, 'checksum': 'b'});
    final v1 = await json(await call('GET', 'api/vault', token: t1));
    final v2 = await json(await call('GET', 'api/vault', token: t2));
    expect(base64Decode(v1['blob'] as String), [1]);
    expect(base64Decode(v2['blob'] as String), [2]);
  });

  const day = 24 * 60 * 60 * 1000;

  test('purge : compte inactif supprimé, compte actif conservé', () async {
    await register('a@b.com', 'secret1');
    await register('c@d.com', 'secret2');
    // Fait vieillir a@b.com (inactif depuis 60 jours).
    final now = DateTime.now().millisecondsSinceEpoch;
    final userA = db.userByEmail('a@b.com')!;
    db.touchUser(userA.$1, now - 60 * day);
    // Purge au-delà de 30 jours d'inactivité.
    final purged = db.purgeStaleUsers(now - 30 * day);
    expect(purged, 1); // seul a@b.com est purgé
    expect(db.userByEmail('a@b.com'), isNull);
    expect(db.userByEmail('c@d.com'), isNotNull); // actif, conservé
  });

  test('purge : un accès vault rafraîchit last_access_at (compte conservé)',
      () async {
    final token = await register('a@b.com', 'secret');
    final now = DateTime.now().millisecondsSinceEpoch;
    final user = db.userByEmail('a@b.com')!;
    db.touchUser(user.$1, now - 60 * day); // inactif depuis 60 jours
    // Un accès (pull, même sans coffre → 404) rafraîchit last_access_at.
    await call('GET', 'api/vault', token: token);
    // Le compte est maintenant actif : rien à purger.
    final purged = db.purgeStaleUsers(now - 30 * day);
    expect(purged, 0);
    expect(db.userByEmail('a@b.com'), isNotNull);
  });

  test('audit : register/push/pull journalisés (qui, quoi, quand)', () async {
    final lines = <String>[];
    final audited = SyncServer(db, null, const Duration(hours: 24), lines.add);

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
        body: {'email': 'audit@x.com', 'password': 'secret'});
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
    // Chaque ligne commence par un horodatage ISO-8601 (« quand »).
    expect(
        lines.every((l) => RegExp(r'^\d{4}-\d{2}-\d{2}T').hasMatch(l)), isTrue);
    // Aucun secret dans le journal : ni mot de passe, ni jeton, ni blob.
    expect(lines.any((l) => l.contains('secret')), isFalse);
    expect(lines.any((l) => l.contains(token)), isFalse);
  });
}
