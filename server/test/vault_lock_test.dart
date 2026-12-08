import 'dart:convert';

import 'package:test/test.dart';

import 'support/harness.dart';

/// Verrou de push du coffre (`POST/DELETE /api/vault/lock`, 423 sur
/// `PUT /api/vault`) : le protocole « lock → pull → push → unlock ».
///
/// Avant de pousser, un appareil acquiert un verrou (TTL 60 s) ; pendant ce
/// temps, tout autre appareil — y compris un client ancien qui pousse sans
/// connaître le protocole — se voit répondre **423** : exclusion réelle, pas
/// juste coordination. Le push du détenteur libère le verrou automatiquement.
void main() {
  final h = Harness();

  setUp(h.start);
  tearDown(h.close);

  /// TTL court pour tester l'expiration sans attendre une minute : assez
  /// long pour que l'assertion 423 précède l'expiration, assez court pour
  /// l'attendre sans patience.
  void shortTtl() => h.server.vaultLockTtl = const Duration(milliseconds: 200);

  /// Un appareil = une session distincte du même compte. Le verrou
  /// identifie son détenteur au rowid de session, donc deux jetons du même
  /// compte se comportent comme deux appareils.
  Future<String> secondSession(String email) async {
    final res = await h.call('POST', 'api/login',
        body: {'email': email, 'password': 'secret123', 'deviceLabel': 'Phone'});
    return (await h.json(res))['token'] as String;
  }

  Future<int> putVault(String token, {int version = 1, String checksum = 'aaa'}) =>
      h
          .call('PUT', 'api/vault',
              token: token,
              body: {
                'blob': base64.encode([1, 2, 3]),
                'version': version,
                'checksum': checksum,
              })
          .then((r) => r.statusCode);

  test('POST /api/vault/lock acquiert le verrou, DELETE le libère', () async {
    final token = await h.register('a@b.com');

    final acq = await h.call('POST', 'api/vault/lock', token: token);
    expect(acq.statusCode, 200);
    final body = await h.json(acq);
    expect(body['locked'], true);
    expect(body['expires_at'], isA<int>());
    expect(body['expires_at'],
        greaterThan(DateTime.now().millisecondsSinceEpoch));

    final rel = await h.call('DELETE', 'api/vault/lock', token: token);
    expect(rel.statusCode, 200);
    expect((await h.json(rel))['released'], true);

    // Re-acquisition possible : le verrou est bien relâché.
    expect((await h.call('POST', 'api/vault/lock', token: token)).statusCode, 200);
  });

  test('la re-prise par la même session renouvelle le verrou (200)', () async {
    final token = await h.register('a@b.com');
    expect((await h.call('POST', 'api/vault/lock', token: token)).statusCode, 200);
    expect((await h.call('POST', 'api/vault/lock', token: token)).statusCode, 200);
  });

  test('un autre appareil (même compte) reçoit 423 avec le label du '
      'détenteur', () async {
    // Le détenteur s'identifie par son label de session (« Vos appareils »).
    final reg = await h.call('POST', 'api/register', body: {
      'email': 'a@b.com',
      'password': 'secret123',
      'deviceLabel': 'Pixel 8',
    });
    final holder = (await h.json(reg))['token'] as String;
    final other = await secondSession('a@b.com');

    expect((await h.call('POST', 'api/vault/lock', token: holder)).statusCode, 200);
    final res = await h.call('POST', 'api/vault/lock', token: other);
    expect(res.statusCode, 423);
    final body = await h.json(res);
    expect(body['locked_by'], 'Pixel 8');
    expect(body['expires_at'], isA<int>());
  });

  test('le verrou expiré est repris (TTL court)', () async {
    shortTtl();
    final holder = await h.register('a@b.com');
    final other = await secondSession('a@b.com');

    expect((await h.call('POST', 'api/vault/lock', token: holder)).statusCode, 200);
    expect((await h.call('POST', 'api/vault/lock', token: other)).statusCode, 423);
    // Après expiration : un autre appareil peut l'acquérir.
    await Future<void>.delayed(const Duration(milliseconds: 250));
    expect((await h.call('POST', 'api/vault/lock', token: other)).statusCode, 200);
  });

  test('PUT /api/vault d\'un AUTRE appareil sous verrou → 423, coffre intact',
      () async {
    final holder = await h.register('a@b.com');
    final other = await secondSession('a@b.com');
    // Un premier push, pour avoir un coffre à protéger.
    expect(await putVault(holder), 200);

    expect((await h.call('POST', 'api/vault/lock', token: holder)).statusCode, 200);
    final res = await putVault(other, version: 2, checksum: 'bbb');
    expect(res, 423);

    // Le coffre n'a pas bougé : pas d'écrasement silencieux.
    final pulled = await h.json(await h.call('GET', 'api/vault', token: other));
    expect(pulled['checksum'], 'aaa');
    // Le verrou tient toujours (le PUT refusé ne le libère pas).
    expect((await h.call('POST', 'api/vault/lock', token: holder)).statusCode, 200);
  });

  test('le push du détenteur stocke ET libère le verrou', () async {
    final holder = await h.register('a@b.com');
    final other = await secondSession('a@b.com');

    expect((await h.call('POST', 'api/vault/lock', token: holder)).statusCode, 200);
    expect(await putVault(holder, version: 1), 200);

    // Libération automatique : l'autre appareil peut désormais acquérir…
    expect((await h.call('POST', 'api/vault/lock', token: other)).statusCode, 200);
    // …et pousser (le verrou de l'autre ne bloque pas son propre push).
    expect(await putVault(other, version: 2, checksum: 'bbb'), 200);
  });

  test('un push sans verrou passe (client ancien) tant que personne ne tient '
      'le verrou', () async {
    final token = await h.register('a@b.com');
    expect(await putVault(token), 200);
    // Rétrocompat : DELETE d'un verrou inexistant est idempotent (200).
    final rel = await h.call('DELETE', 'api/vault/lock', token: token);
    expect(rel.statusCode, 200);
    expect((await h.json(rel))['released'], true);
  });

  test('un appareil ne peut pas libérer le verrou d\'un autre', () async {
    final holder = await h.register('a@b.com');
    final other = await secondSession('a@b.com');
    expect((await h.call('POST', 'api/vault/lock', token: holder)).statusCode, 200);

    // DELETE de l'autre appareil : sans effet sur le verrou du détenteur.
    expect((await h.call('DELETE', 'api/vault/lock', token: other)).statusCode, 200);
    expect((await h.call('POST', 'api/vault/lock', token: other)).statusCode, 423);
    // Libération par le PUT du vrai détenteur.
    expect(await putVault(holder), 200);
    expect((await h.call('POST', 'api/vault/lock', token: other)).statusCode, 200);
  });

  test('la restauration est soumise au verrou : 423 pour un autre appareil, '
      'libération auto pour le détenteur', () async {
    final holder = await h.register('a@b.com');
    final other = await secondSession('a@b.com');
    await putVault(holder, version: 1, checksum: 'aaa');
    await putVault(holder, version: 2, checksum: 'bbb');
    final list = await h.json(
        await h.call('GET', 'api/vault/history', token: holder));
    final v1 = (list['entries'] as List)
        .cast<Map<String, dynamic>>()
        .lastWhere((e) => e['version'] == 1);

    // Sous le verrou du détenteur, un autre appareil ne peut pas restaurer.
    expect((await h.call('POST', 'api/vault/lock', token: holder)).statusCode, 200);
    final denied = await h.call(
        'PUT', 'api/vault/history/${v1['id']}/restore', token: other);
    expect(denied.statusCode, 423);

    // La restauration du détenteur passe et libère le verrou.
    final ok = await h.call(
        'PUT', 'api/vault/history/${v1['id']}/restore', token: holder);
    expect(ok.statusCode, 200);
    expect((await h.call('POST', 'api/vault/lock', token: other)).statusCode, 200);
  });

  test('la révocation d\'une session libère son verrou de push', () async {
    final reg = await h.call('POST', 'api/register', body: {
      'email': 'a@b.com',
      'password': 'secret123',
      'deviceLabel': 'Pixel 8',
    });
    final holder = (await h.json(reg))['token'] as String;
    final other = await secondSession('a@b.com');
    expect((await h.call('POST', 'api/vault/lock', token: holder)).statusCode, 200);

    // « Vos appareils » : le détenteur se fait révoquer par l'autre.
    final sessions = await h.json(await h.call('GET', 'api/sessions', token: other));
    final holderRow = (sessions['sessions'] as List)
        .cast<Map<String, dynamic>>()
        .firstWhere((s) => s['label'] == 'Pixel 8');

    final revoked = await h.call(
        'DELETE', 'api/sessions/${holderRow['id']}', token: other);
    expect(revoked.statusCode, 200);

    // Le verrou est parti avec la session : l'autre appareil peut acquérir.
    expect((await h.call('POST', 'api/vault/lock', token: other)).statusCode, 200);
  });

  test('les routes du verrou exigent une session valide', () async {
    await h.register('a@b.com');
    expect((await h.call('POST', 'api/vault/lock')).statusCode, 401);
    expect((await h.call('DELETE', 'api/vault/lock')).statusCode, 401);
    expect((await h.call('POST', 'api/vault/lock', token: 'inconnu')).statusCode, 401);
    expect(
        (await h.call('DELETE', 'api/vault/lock', token: 'inconnu')).statusCode, 401);
  });

  test('les verrous sont par utilisateur : un autre compte n\'est pas bloqué',
      () async {
    final a = await h.register('a@b.com');
    final b = await h.register('b@b.com');
    expect((await h.call('POST', 'api/vault/lock', token: a)).statusCode, 200);
    expect((await h.call('POST', 'api/vault/lock', token: b)).statusCode, 200);
    expect(await putVault(b, checksum: 'zzz'), 200);
  });

  test('la suppression du compte emporte son verrou (cascade)', () async {
    final token = await h.register('a@b.com');
    expect((await h.call('POST', 'api/vault/lock', token: token)).statusCode, 200);
    h.db.deleteUser(h.db.userByEmail('a@b.com')!.$1);
    // Pas de verrou orphelin : table vidée pour cet utilisateur.
    expect(h.db.vaultLockInfo(1, DateTime.now().millisecondsSinceEpoch), isNull);
  });

  test('la déconnexion d\'un appareil libère son verrou de push', () async {
    final token = await h.register('a@b.com');
    expect((await h.call('POST', 'api/vault/lock', token: token)).statusCode, 200);
    // DELETE /api/session → la déconnexion explicite purge le verrou tenu.
    expect((await h.call('DELETE', 'api/session', token: token)).statusCode, 200);
    expect(h.db.vaultLockInfo(1, DateTime.now().millisecondsSinceEpoch), isNull);
  });

  test('la purge d\'une session expirée libère son verrou de push', () async {
    // TTL de session très court : la session du détenteur expire sans
    // déconnexion explicite — seule la purge de `createSession` la retirera.
    final h2 = Harness(sessionTtl: const Duration(milliseconds: 150));
    h2.start();
    addTearDown(h2.close);
    final holder = await h2.register('a@b.com');
    await h2.call('POST', 'api/vault/lock', token: holder);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    // Nouvelle session → purge des expirées → le verrou part avec la session.
    await h2.register('b@b.com');
    final userIdA = h2.db.userByEmail('a@b.com')!.$1;
    expect(
        h2.db.vaultLockInfo(userIdA, DateTime.now().millisecondsSinceEpoch),
        isNull);
  });

  test('l\'éviction maxSessionsPerUser libère le verrou de la session évincée',
      () async {
    final holder = await h.register('a@b.com');
    final userId = h.db.userByEmail('a@b.com')!.$1;
    await h.call('POST', 'api/vault/lock', token: holder);
    // Cinq sessions plus récentes : la plus ancienne (celle du verrou) est
    // évincée à la création de la dernière.
    final now = DateTime.now().millisecondsSinceEpoch;
    for (var i = 1; i <= 5; i++) {
      h.db.createSession('tok-$i', userId, now + i, now + 3600000,
          label: 'dev-$i');
    }
    expect(h.db.vaultLockInfo(userId, now), isNull);
  });

  test('le label affiché est borné au compte : un rowid de session réattribué '
      'à un autre compte ne fuit pas', () async {
    // `sessions` n'a pas d'AUTOINCREMENT : un rowid supprimé peut être
    // réattribué à un autre compte. La jointure de `vaultLockInfo` est bornée
    // au compte du verrou : un label étranger ne peut jamais fuiter dans un
    // 423.
    final tokenA = await h.register('a@b.com');
    await h.register('b@b.com'); // le second compte du test
    final userIdA = h.db.userByEmail('a@b.com')!.$1;
    final userIdB = h.db.userByEmail('b@b.com')!.$1;
    await h.call('POST', 'api/vault/lock', token: tokenA);

    // Le verrou de A est relâché (tout chemin de suppression de session le
    // libère), puis la session de A disparaît : son rowid redevient libre.
    await h.call('DELETE', 'api/vault/lock', token: tokenA);
    h.db.deleteSession(tokenA);

    // Une session du compte **B** (créée directement, label lisible) occupe un
    // rowid de `sessions`.
    final now = DateTime.now().millisecondsSinceEpoch;
    h.db.createSession('tok-b', userIdB, now + 3600000, now + 7200000,
        label: 'Appareil de B');
    final rowIdB = h.db.sessionRowIdForToken('tok-b')!;

    // Que le rowid ait été réattribué ou non, le garde de la jointure joue :
    // un verrou de A pointant sur un rowid de session du compte B ne doit
    // renvoyer un label **vide**, pas « Appareil de B » (fuite inter-comptes
    // dans le message 423).
    h.db.acquireVaultLock(userIdA, rowIdB, now, 60000);
    final infoA = h.db.vaultLockInfo(userIdA, now)!;
    expect(infoA.lockedBy, '',
        reason: 'le label de session appartient à un autre compte');

    // Inversement, le verrou légitime de B affiche bien son label.
    h.db.releaseVaultLockFor(userIdA, rowIdB);
    h.db.acquireVaultLock(userIdB, rowIdB, now, 60000);
    expect(h.db.vaultLockInfo(userIdB, now)!.lockedBy, 'Appareil de B',
        reason: 'le label du compte légitime est bien affiché');
  });
}