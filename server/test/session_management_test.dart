import 'package:test/test.dart';

import 'support/harness.dart';

/// `GET /api/sessions` et `DELETE /api/sessions/{id}` : gestion des sessions
/// (« Vos appareils »). L'utilisateur doit voir sur quels appareils son compte
/// est connecté et pouvoir révoquer ceux qu'il ne reconnaît pas.
void main() {
  final h = Harness();

  setUp(h.start);
  tearDown(h.close);

  /// Se connecte (ou s'inscrit) avec un nom d'appareil.
  Future<String> login(String email, {String deviceLabel = ''}) async {
    final res = await h.call('POST', 'api/login', body: {
      'email': email,
      'password': 'secret123',
      if (deviceLabel.isNotEmpty) 'deviceLabel': deviceLabel,
    });
    if (res.statusCode != 200) {
      // Pas encore de compte : inscription.
      final reg = await h.call('POST', 'api/register', body: {
        'email': email,
        'password': 'secret123',
        if (deviceLabel.isNotEmpty) 'deviceLabel': deviceLabel,
      });
      final body = await h.json(reg);
      expect(reg.statusCode, 200, reason: body.toString());
      return body['token'] as String;
    }
    final body = await h.json(res);
    return body['token'] as String;
  }

  test('le label d\'appareil est stocké à la connexion', () async {
    final token = await login('a@b.com', deviceLabel: 'Pixel 7');
    final body = await h.json(await h.call('GET', 'api/sessions', token: token));
    final sessions = (body['sessions'] as List).cast<Map<String, dynamic>>();
    expect(sessions, hasLength(1));
    expect(sessions.single['label'], 'Pixel 7');
    expect(sessions.single['current'], isTrue);
  });

  test('un `deviceLabel` non-chaîne ne casse pas la connexion (pas de 500)',
      () async {
    // JSON malformé côté client : le label est traité comme vide.
    final res = await h.call('POST', 'api/register', body: {
      'email': 'weird@b.com',
      'password': 'secret123',
      'deviceLabel': 123,
    });
    expect(res.statusCode, 200);
    final token = (await h.json(res))['token'] as String;

    final sessions =
        ((await h.json(await h.call('GET', 'api/sessions', token: token)))
                ['sessions']
            as List)
        .cast<Map<String, dynamic>>();
    expect(sessions.single['label'], '');

    // Idem au login (même garde partagée).
    final loginRes = await h.call('POST', 'api/login', body: {
      'email': 'weird@b.com',
      'password': 'secret123',
      'deviceLabel': {'nested': true},
    });
    expect(loginRes.statusCode, 200);
  });

  test('tous les appareils du compte sont listés, l\'appelant marqué '
      '« current »', () async {
    await login('a@b.com', deviceLabel: 'Linux');
    final second = await login('a@b.com', deviceLabel: 'Android');

    final body =
        await h.json(await h.call('GET', 'api/sessions', token: second));
    final sessions = (body['sessions'] as List).cast<Map<String, dynamic>>();
    expect(sessions, hasLength(2));
    expect(sessions.map((s) => s['label']), containsAll(['Linux', 'Android']));
    // Une seule session marquée courante : celle qui appelle.
    expect(sessions.where((s) => s['current'] == true), hasLength(1));
    expect(sessions.firstWhere((s) => s['current'] == true)['label'],
        'Android');
    // Les empreintes de jetons ne fuient pas.
    for (final s in sessions) {
      expect(s.containsKey('token'), isFalse);
      expect(s.containsKey('token_hash'), isFalse);
    }
  });

  test('DELETE /api/sessions/{id} révoque la session ciblée seulement',
      () async {
    final first = await login('a@b.com', deviceLabel: 'Linux');
    final second = await login('a@b.com', deviceLabel: 'Android');

    final body =
        await h.json(await h.call('GET', 'api/sessions', token: second));
    final linux = (body['sessions'] as List)
        .cast<Map<String, dynamic>>()
        .firstWhere((s) => s['label'] == 'Linux');

    final res =
        await h.call('DELETE', 'api/sessions/${linux['id']}', token: second);
    expect(res.statusCode, 200);
    expect(await h.json(res), {'revoked': true});

    // La session révoquée ne vaut plus rien…
    expect(
        (await h.call('GET', 'api/vault/meta', token: first)).statusCode, 401);
    // …et l'appelante est toujours connectée.
    expect(
        (await h.call('GET', 'api/vault/meta', token: second)).statusCode,
        404);
  });

  test('on ne peut pas révoker la session d\'un autre compte (404, pas '
      'd\'oracle)', () async {
    final mine = await login('a@b.com');
    final theirs = await login('c@d.com');

    final body =
        await h.json(await h.call('GET', 'api/sessions', token: theirs));
    final theirSession =
        (body['sessions'] as List).cast<Map<String, dynamic>>().single;

    final res = await h.call('DELETE', 'api/sessions/${theirSession['id']}',
        token: mine);
    expect(res.statusCode, 404);
    // La session de l'autre compte est intacte.
    expect(
        (await h.call('GET', 'api/vault/meta', token: theirs)).statusCode, 404);
  });

  test('révoquer sa propre session courante fonctionne (déconnexion ciblée)',
      () async {
    final token = await login('a@b.com');
    final body = await h.json(await h.call('GET', 'api/sessions', token: token));
    final current = (body['sessions'] as List)
        .cast<Map<String, dynamic>>()
        .singleWhere((s) => s['current'] == true);

    expect(
        (await h.call('DELETE', 'api/sessions/${current['id']}',
                token: token))
            .statusCode,
        200);
    expect(
        (await h.call('GET', 'api/sessions', token: token)).statusCode, 401);
  });

  test('id inconnu → 404 ; sans jeton → 401', () async {
    final token = await login('a@b.com');
    expect(
        (await h.call('DELETE', 'api/sessions/999999', token: token))
            .statusCode,
        404);
    expect((await h.call('GET', 'api/sessions')).statusCode, 401);
    expect(
        (await h.call('GET', 'api/sessions', token: 'inconnu')).statusCode, 401);
  });

  test('le label d\'appareil est plafonné (pas de ligne SQLite géante)',
      () async {
    final token =
        await login('a@b.com', deviceLabel: 'x' * 500);
    final body =
        await h.json(await h.call('GET', 'api/sessions', token: token));
    final label =
        (body['sessions'] as List).cast<Map<String, dynamic>>().single['label']
            as String;
    expect(label.length, 64);
  });

  test('la révocation est journalisée dans l\'audit', () async {
    final first = await login('a@b.com', deviceLabel: 'Linux');
    await login('a@b.com', deviceLabel: 'Android');
    final body =
        await h.json(await h.call('GET', 'api/sessions', token: first));
    final android = (body['sessions'] as List)
        .cast<Map<String, dynamic>>()
        .firstWhere((s) => s['label'] == 'Android');

    await h.call('DELETE', 'api/sessions/${android['id']}', token: first);
    expect(h.auditLines.any((l) => l.contains('SESSION_REVOKE') &&
        l.contains('a@b.com')), isTrue);
  });

  test('PUT /api/sessions/{id} renomme la session ciblée seulement',
      () async {
    await login('a@b.com', deviceLabel: 'Linux');
    final second = await login('a@b.com', deviceLabel: 'Android');

    final body =
        await h.json(await h.call('GET', 'api/sessions', token: second));
    final linux = (body['sessions'] as List)
        .cast<Map<String, dynamic>>()
        .firstWhere((s) => s['label'] == 'Linux');

    final res = await h.call('PUT', 'api/sessions/${linux['id']}',
        token: second, body: {'label': 'PC du salon'});
    expect(res.statusCode, 200);
    expect(await h.json(res), {'renamed': true, 'label': 'PC du salon'});

    // Le nouveau nom est visible dans la liste…
    final after =
        await h.json(await h.call('GET', 'api/sessions', token: second));
    final labels =
        (after['sessions'] as List).cast<Map<String, dynamic>>().map((s) => s['label']);
    expect(labels, containsAll(['PC du salon', 'Android']));
    // …et la session de l'autre compte n'est pas touchée.
    expect(labels, isNot(contains('Linux')));
  });

  test('PUT renomme sa propre session courante (se reconnaître)', () async {
    final token = await login('a@b.com', deviceLabel: 'Android');
    final body =
        await h.json(await h.call('GET', 'api/sessions', token: token));
    final current = (body['sessions'] as List)
        .cast<Map<String, dynamic>>()
        .singleWhere((s) => s['current'] == true);

    final res = await h.call('PUT', 'api/sessions/${current['id']}',
        token: token, body: {'label': 'Pixel de Marie'});
    expect(res.statusCode, 200);
    expect(await h.json(res), {'renamed': true, 'label': 'Pixel de Marie'});
  });

  test('on ne peut pas renommer la session d\'un autre compte (404, pas '
      'd\'oracle)', () async {
    final mine = await login('a@b.com');
    final theirs = await login('c@d.com', deviceLabel: 'Tablette');

    final body =
        await h.json(await h.call('GET', 'api/sessions', token: theirs));
    final theirSession =
        (body['sessions'] as List).cast<Map<String, dynamic>>().single;

    final res = await h.call('PUT', 'api/sessions/${theirSession['id']}',
        token: mine, body: {'label': 'pirate'});
    expect(res.statusCode, 404);
    // Le label de l'autre compte est intact.
    final after =
        await h.json(await h.call('GET', 'api/sessions', token: theirs));
    expect(
        (after['sessions'] as List)
            .cast<Map<String, dynamic>>()
            .single['label'],
        'Tablette');
  });

  test('PUT : id inconnu → 404 ; sans jeton → 401 ; label plafonné',
      () async {
    final token = await login('a@b.com');
    expect(
        (await h.call('PUT', 'api/sessions/999999',
                token: token, body: {'label': 'x'}))
            .statusCode,
        404);
    expect(
        (await h.call('PUT', 'api/sessions/1', body: {'label': 'x'}))
            .statusCode,
        401);

    // Label trop long : tronqué à 64 caractères (comme au login).
    final body =
        await h.json(await h.call('GET', 'api/sessions', token: token));
    final current = (body['sessions'] as List)
        .cast<Map<String, dynamic>>()
        .singleWhere((s) => s['current'] == true);
    final res = await h.call('PUT', 'api/sessions/${current['id']}',
        token: token, body: {'label': 'y' * 500});
    expect(await h.json(res), {'renamed': true, 'label': 'y' * 64});
  });

  test('le renommage est journalisé dans l\'audit', () async {
    final token = await login('a@b.com', deviceLabel: 'Linux');
    final body =
        await h.json(await h.call('GET', 'api/sessions', token: token));
    final current = (body['sessions'] as List)
        .cast<Map<String, dynamic>>()
        .singleWhere((s) => s['current'] == true);

    await h.call('PUT', 'api/sessions/${current['id']}',
        token: token, body: {'label': 'Serveur maison'});
    expect(h.auditLines.any((l) => l.contains('SESSION_RENAME') &&
        l.contains('a@b.com')), isTrue);
  });
}