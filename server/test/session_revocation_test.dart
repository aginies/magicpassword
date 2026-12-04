import 'dart:convert';

import 'package:test/test.dart';

import 'support/harness.dart';

/// `DELETE /api/session` : une déconnexion révoque le jeton côté serveur.
///
/// « Se déconnecter » côté client ne faisait qu'oublier le jeton local : une
/// copie de `browser.storage.local`, une sauvegarde de disque ou le jeton
/// persisté de l'extension rejouaient la session jusqu'à son expiration (24 h).
/// La session doit mourir côté serveur, et seulement celle-là.
void main() {
  final h = Harness();

  setUp(h.start);
  tearDown(h.close);

  /// Route authentifiée quelconque : 404 « no vault » prouve que l'auth passe.
  Future<int> authedStatus(String token) async =>
      (await h.call('GET', 'api/vault/meta', token: token)).statusCode;

  test('la session courante est révoquée', () async {
    final token = await h.register('a@b.com');
    expect(await authedStatus(token), 404);

    final response = await h.call('DELETE', 'api/session', token: token);
    expect(response.statusCode, 200);
    expect(jsonDecode(await response.readAsString()), {'revoked': true});

    // Le jeton ne vaut plus rien, y compris sur les routes déjà autorisées.
    expect(await authedStatus(token), 401);
    expect(h.db.userIdForToken(token), isNull);
  });

  test('les autres sessions du compte restent valides', () async {
    final first = await h.register('a@b.com');
    final login = await h.call('POST', 'api/login',
        body: {'email': 'a@b.com', 'password': 'secret123'});
    final second =
        (jsonDecode(await login.readAsString()) as Map<String, dynamic>)['token']
            as String;

    expect((await h.call('DELETE', 'api/session', token: first)).statusCode, 200);
    expect(await authedStatus(first), 401);
    expect(await authedStatus(second), 404); // toujours authentifié
  });

  test('sans jeton valide → 401, pas d\'oracle sur la validité d\'un jeton',
      () async {
    await h.register('a@b.com');
    expect((await h.call('DELETE', 'api/session')).statusCode, 401);
    expect((await h.call('DELETE', 'api/session', token: 'inconnu')).statusCode,
        401);
  });

  test('rejouer la déconnexion → 401 (le premier appel a bien supprimé)', () async {
    final token = await h.register('a@b.com');
    expect((await h.call('DELETE', 'api/session', token: token)).statusCode, 200);
    expect((await h.call('DELETE', 'api/session', token: token)).statusCode, 401);
  });

  test('aucune ligne de session ne subsiste en base', () async {
    final token = await h.register('a@b.com');
    await h.call('DELETE', 'api/session', token: token);
    // Le compteur de sessions suit la suppression (pas de ligne fantôme qui
    // occuperait une des 5 places du plafond par utilisateur).
    final userId = h.db.userByEmail('a@b.com')!.$1;
    final login = await h.call('POST', 'api/login',
        body: {'email': 'a@b.com', 'password': 'secret123'});
    expect(login.statusCode, 200);
    expect(h.db.userIdForToken(token), isNull);
    expect(h.db.userIdForToken(
            (jsonDecode(await login.readAsString()) as Map<String, dynamic>)['token']
                as String),
        userId);
  });
}
