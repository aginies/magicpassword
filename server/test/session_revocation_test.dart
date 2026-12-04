import 'dart:convert';

import 'package:magicpassword_server/server.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

/// `DELETE /api/session` : une déconnexion révoque le jeton côté serveur.
///
/// « Se déconnecter » côté client ne faisait qu'oublier le jeton local : une
/// copie de `browser.storage.local`, une sauvegarde de disque ou le jeton
/// persisté de l'extension rejouaient la session jusqu'à son expiration (24 h).
/// La session doit mourir côté serveur, et seulement celle-là.
void main() {
  late Db db;
  late SyncServer server;

  setUp(() {
    db = Db.open(':memory:');
    server = SyncServer(db);
  });

  tearDown(() => db.close());

  Future<Response> call(String method, String path,
      {String? token, Object? body}) async {
    return await server.handler(Request(
      method,
      Uri.parse('http://localhost/$path'),
      headers: {
        if (body != null) 'content-type': 'application/json',
        if (token != null) 'authorization': 'Bearer $token',
      },
      body: body == null ? null : jsonEncode(body),
    ));
  }

  Future<String> register(String email) async {
    final response =
        await call('POST', 'api/register', body: {'email': email, 'password': 'secret123'});
    expect(response.statusCode, 200);
    final body = jsonDecode(await response.readAsString()) as Map<String, dynamic>;
    return body['token'] as String;
  }

  /// Route authentifiée quelconque : 404 « no vault » prouve que l'auth passe.
  Future<int> authedStatus(String token) async {
    final response = await call('GET', 'api/vault/meta', token: token);
    return response.statusCode;
  }

  test('la session courante est révoquée', () async {
    final token = await register('a@b.com');
    expect(await authedStatus(token), 404);

    final response = await call('DELETE', 'api/session', token: token);
    expect(response.statusCode, 200);
    expect(jsonDecode(await response.readAsString()), {'revoked': true});

    // Le jeton ne vaut plus rien, y compris sur les routes déjà autorisées.
    expect(await authedStatus(token), 401);
    expect(db.userIdForToken(token), isNull);
  });

  test('les autres sessions du compte restent valides', () async {
    final first = await register('a@b.com');
    final login = await call('POST', 'api/login',
        body: {'email': 'a@b.com', 'password': 'secret123'});
    final second =
        (jsonDecode(await login.readAsString()) as Map<String, dynamic>)['token']
            as String;

    expect((await call('DELETE', 'api/session', token: first)).statusCode, 200);
    expect(await authedStatus(first), 401);
    expect(await authedStatus(second), 404); // toujours authentifié
  });

  test('sans jeton valide → 401, pas d\'oracle sur la validité d\'un jeton',
      () async {
    await register('a@b.com');
    expect((await call('DELETE', 'api/session')).statusCode, 401);
    expect((await call('DELETE', 'api/session', token: 'inconnu')).statusCode,
        401);
  });

  test('rejouer la déconnexion → 401 (le premier appel a bien supprimé)', () async {
    final token = await register('a@b.com');
    expect((await call('DELETE', 'api/session', token: token)).statusCode, 200);
    expect((await call('DELETE', 'api/session', token: token)).statusCode, 401);
  });

  test('aucune ligne de session ne subsiste en base', () async {
    final token = await register('a@b.com');
    await call('DELETE', 'api/session', token: token);
    // Le compteur de sessions suit la suppression (pas de ligne fantôme qui
    // occuperait une des 5 places du plafond par utilisateur).
    final userId = db.userByEmail('a@b.com')!.$1;
    final login = await call('POST', 'api/login',
        body: {'email': 'a@b.com', 'password': 'secret123'});
    expect(login.statusCode, 200);
    expect(db.userIdForToken(token), isNull);
    expect(db.userIdForToken(
            (jsonDecode(await login.readAsString()) as Map<String, dynamic>)['token']
                as String),
        userId);
  });
}
