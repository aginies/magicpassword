import 'dart:convert';

import 'package:magicpassword_server/server.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

/// `GET/PUT /api/vault/history…` : historique append-only des versions du
/// coffre et restauration.
///
/// Un push accidentel (ou corrompu) ne doit pas être une perte définitive :
/// le serveur conserve les [Db.maxVaultHistoryPerUser] dernières versions et
/// permet de restaurer n'importe laquelle comme coffre courant.
void main() {
  final h = Harness();

  setUp(h.start);
  tearDown(h.close);

  /// Pousse un blob minimal et renvoie la réponse.
  Future<int> push(String token, int version, String checksum,
          {List<int> blob = const [1]}) =>
      h
          .call('PUT', 'api/vault',
              token: token,
              body: {
                'blob': base64.encode(blob),
                'version': version,
                'checksum': checksum,
              })
          .then((r) => r.statusCode);

  test('l\'historique liste les versions poussées, de la plus récente à la '
      'plus ancienne, sans le blob', () async {
    final token = await h.register('a@b.com');
    await push(token, 1, 'aaa', blob: [1]);
    await push(token, 2, 'bbb', blob: [1, 2]);
    await push(token, 3, 'ccc', blob: [1, 2, 3]);

    final res = await h.call('GET', 'api/vault/history', token: token);
    expect(res.statusCode, 200);
    final body = await h.json(res);
    final entries = (body['entries'] as List).cast<Map<String, dynamic>>();
    expect(entries, hasLength(3));
    // Plus récent en premier.
    expect(entries.first['version'], 3);
    expect(entries.last['version'], 1);
    // Le blob ne voyage pas dans la liste (méta seules + taille).
    expect(entries.first.containsKey('blob'), isFalse);
    expect(entries.first['size'], 3);
    expect(entries.first['checksum'], 'ccc');
    expect(entries.first['timestamp'], isA<int>());
    expect(entries.first['id'], isA<int>());
  });

  test('un push identique à la dernière version n\'empile pas de doublon',
      () async {
    final token = await h.register('a@b.com');
    await push(token, 1, 'aaa');
    await push(token, 1, 'aaa'); // même checksum : dédupliqué
    await push(token, 2, 'bbb');
    await push(token, 2, 'bbb');

    final body = await h.json(
        await h.call('GET', 'api/vault/history', token: token));
    expect(body['entries'], hasLength(2));
  });

  test('GET /api/vault/history/{id} renvoie le blob de la version', () async {
    final token = await h.register('a@b.com');
    await push(token, 1, 'aaa', blob: [7, 7]);
    await push(token, 2, 'bbb', blob: [8]);

    final list = await h.json(
        await h.call('GET', 'api/vault/history', token: token));
    final oldest = (list['entries'] as List)
        .cast<Map<String, dynamic>>()
        .lastWhere((e) => e['version'] == 1);

    final res =
        await h.call('GET', 'api/vault/history/${oldest['id']}', token: token);
    expect(res.statusCode, 200);
    final body = await h.json(res);
    expect(base64Decode(body['blob'] as String), [7, 7]);
    expect(body['version'], 1);
    expect(body['checksum'], 'aaa');
  });

  test('PUT /api/vault/history/{id}/restore restaure la version comme '
      'coffre courant', () async {
    final token = await h.register('a@b.com');
    await push(token, 1, 'aaa', blob: [1]);
    await push(token, 2, 'bbb', blob: [2]);

    final list = await h.json(
        await h.call('GET', 'api/vault/history', token: token));
    final v1 = (list['entries'] as List)
        .cast<Map<String, dynamic>>()
        .lastWhere((e) => e['version'] == 1);

    final res = await h.call('PUT', 'api/vault/history/${v1['id']}/restore',
        token: token);
    expect(res.statusCode, 200);
    final body = await h.json(res);
    expect(body['restored'], true);
    expect(body['checksum'], 'aaa');

    // Le coffre courant est bien la version restaurée…
    final pulled =
        await h.json(await h.call('GET', 'api/vault', token: token));
    expect(base64Decode(pulled['blob'] as String), [1]);
    expect(pulled['checksum'], 'aaa');
    // …avec un timestamp neuf (monotone) : les autres appareils tireront.
    expect(body['timestamp'], greaterThan(v1['timestamp'] as int));
  });

  test('la restauration est bornée : id inconnu ou d\'un autre compte → 404',
      () async {
    final token = await h.register('a@b.com');
    final other = await h.register('c@d.com');
    await push(token, 1, 'aaa');
    await push(other, 1, 'zzz');

    final list = await h.json(
        await h.call('GET', 'api/vault/history', token: other));
    final otherId =
        (list['entries'] as List).cast<Map<String, dynamic>>().first['id'];

    // Id d'un autre compte : 404 (pas d'oracle, pas de fuite croisée).
    expect(
        (await h.call('GET', 'api/vault/history/$otherId', token: token))
            .statusCode,
        404);
    expect(
        (await h.call('PUT', 'api/vault/history/$otherId/restore',
                token: token))
            .statusCode,
        404);
    // Id inexistant : 404 aussi.
    expect(
        (await h.call('GET', 'api/vault/history/999999', token: token))
            .statusCode,
        404);
    expect(
        (await h.call('PUT', 'api/vault/history/999999/restore',
                token: token))
            .statusCode,
        404);
    // Le coffre de l'autre compte n'a pas bougé.
    final pulled =
        await h.json(await h.call('GET', 'api/vault', token: other));
    expect(pulled['checksum'], 'zzz');
  });

  test('les routes d\'historique exigent une session valide', () async {
    await h.register('a@b.com');
    expect((await h.call('GET', 'api/vault/history')).statusCode, 401);
    expect((await h.call('GET', 'api/vault/history', token: 'inconnu'))
        .statusCode, 401);
    expect(
        (await h.call('PUT', 'api/vault/history/1/restore', token: 'inconnu'))
            .statusCode,
        401);
  });

  test('l\'historique est borné à maxVaultHistoryPerUser versions', () async {
    final token = await h.register('a@b.com');
    for (var i = 1; i <= Db.maxVaultHistoryPerUser + 5; i++) {
      await push(token, i, 'checksum-$i');
    }
    final body = await h.json(
        await h.call('GET', 'api/vault/history', token: token));
    final entries = (body['entries'] as List);
    expect(entries, hasLength(Db.maxVaultHistoryPerUser));
    // Les plus récentes sont conservées.
    final versions =
        entries.cast<Map<String, dynamic>>().map((e) => e['version']).toList();
    expect(versions.first, Db.maxVaultHistoryPerUser + 5);
    expect(versions.last, 6);
  });

  test('l\'historique est borné en octets par utilisateur (quota binaire)',
      () async {
    // Quota ridicule pour le test : 25 octets, blobs de 10 octets → seules
    // 2 versions tiennent (20 o ≤ 25 o) ; chaque push au-delà purge la plus
    // ancienne. Le plafond en nombre (20) ne protège pas de blobs volumineux :
    // c'est le rôle de ce quota (20 × 24 Mo ≈ 480 Mo/coffre sinon).
    final h2 = Harness();
    h2.start(historyBytesQuota: 25);
    addTearDown(h2.close);
    final token = await h2.register('q@b.com');

    Future<int> push(int version, int size) => h2
        .call(
          'PUT',
          'api/vault',
          token: token,
          body: {
            'blob': base64.encode(List<int>.filled(size, version)),
            'version': version,
            'checksum': 'checksum-$version',
          },
        )
        .then((r) => r.statusCode);

    for (var i = 1; i <= 5; i++) {
      expect(await push(i, 10), 200);
    }
    var body =
        await h2.json(await h2.call('GET', 'api/vault/history', token: token));
    var entries =
        (body['entries'] as List).cast<Map<String, dynamic>>();
    expect(entries.map((e) => e['version']).toList(), [5, 4]);

    // Un blob plus gros que le quota ne vide jamais l'historique : la
    // dernière version est toujours conservée, même au-delà du quota.
    await push(6, 100);
    body =
        await h2.json(await h2.call('GET', 'api/vault/history', token: token));
    entries = (body['entries'] as List).cast<Map<String, dynamic>>();
    expect(entries.map((e) => e['version']).toList(), [6]);
  });

  test('la restauration supprime l\'entrée d\'un compte supprimé (cascade)',
      () async {
    final token = await h.register('a@b.com');
    await push(token, 1, 'aaa');
    final list = await h.json(
        await h.call('GET', 'api/vault/history', token: token));
    final id = (list['entries'] as List)
        .cast<Map<String, dynamic>>()
        .first['id'];

    h.db.deleteUser(h.db.userByEmail('a@b.com')!.$1);
    // La table d'historique suit la cascade : plus rien pour cet id.
    expect(h.db.getVaultHistoryEntry(1, id as int), isNull);
  });
}