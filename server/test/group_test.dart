import 'dart:convert';
import 'dart:typed_data';

import 'package:test/test.dart';

import 'support/harness.dart';

/// Group sharing tests (plan « partage v2 » : a group **is** a shared KDBX
/// vault — one blob, one version, one checksum, one client-side key `K_g` the
/// server never sees).
///
/// Accounts and sessions are seeded directly in the database: these routes
/// never verify a password, and going through `POST /api/register` would pay
/// an Argon2 hash (~1 s) per test for nothing.
void main() {
  // Une heure : ces tests ne font pas expirer de session, mais une durée de
  // production les rendrait dépendants de l'horloge.
  final h = Harness(sessionTtl: const Duration(hours: 1));
  final List<String> audit = h.auditLines;

  setUp(h.start);
  tearDown(h.close);

  final now = DateTime.now().millisecondsSinceEpoch;

  /// Creates an account without Argon2 (no password ever checked here).
  int seedUser(String email) =>
      h.db.createUser(email, Uint8List(32), Uint8List(16), now);

  /// Creates a valid session token for [userId].
  String seedToken(int userId) {
    final token = 'tok-$userId';
    h.db.createSession(token, userId, now, now + 3600 * 1000);
    return token;
  }

  /// Creates a group as [ownerToken] and returns its id.
  Future<int> createGroup(String ownerToken, [String name = 'Family']) async {
    final r = await h.call('POST', 'api/groups',
        token: ownerToken, body: {'name': name});
    final text = await r.readAsString();
    expect(r.statusCode, 201, reason: text);
    return (jsonDecode(text) as Map<String, dynamic>)['id'] as int;
  }

  group('creation', () {
    test('creates a group whose creator is owner', () async {
      final alice = seedUser('alice@x.com');
      final token = seedToken(alice);

      final id = await createGroup(token, 'Family');
      expect(id, greaterThan(0));

      final list = await h.jsonList(await h.call('GET', 'api/groups', token: token));
      expect(list, hasLength(1));
      expect(list.single, {
        'id': id,
        'name': 'Family',
        'key_version': 1,
        'role': 'owner',
      });
    });

    test('a fresh account has no group', () async {
      final token = seedToken(seedUser('new@x.com'));
      expect(await h.jsonList(await h.call('GET', 'api/groups', token: token)), isEmpty);
    });

    test('rejects an empty or oversized name', () async {
      final token = seedToken(seedUser('alice@x.com'));
      expect((await h.call('POST', 'api/groups', token: token, body: {'name': ' '}))
          .statusCode, 400);
      expect(
          (await h.call('POST', 'api/groups',
                  token: token, body: {'name': 'x' * 65}))
              .statusCode,
          400);
    });

    test('requires authentication', () async {
      expect((await h.call('GET', 'api/groups')).statusCode, 401);
      expect(
          (await h.call('POST', 'api/groups', body: {'name': 'Family'}))
              .statusCode,
          401);
    });

    test('rejects a non-numeric group id', () async {
      final token = seedToken(seedUser('alice@x.com'));
      expect((await h.call('GET', 'api/groups/abc', token: token)).statusCode, 400);
    });
  });

  group('membership', () {
    test('owner adds a member by email; the member sees the group', () async {
      final alice = seedUser('alice@x.com');
      final bob = seedUser('bob@x.com');
      final aliceToken = seedToken(alice);
      final bobToken = seedToken(bob);
      final id = await createGroup(aliceToken);

      expect(
          (await h.call('POST', 'api/groups/$id/members',
                  token: aliceToken, body: {'email': 'bob@x.com'}))
              .statusCode,
          204);

      final bobList = await h.jsonList(await h.call('GET', 'api/groups', token: bobToken));
      expect(bobList, hasLength(1));
      expect(bobList.single['role'], 'member');

      final detail = await h.json(await h.call('GET', 'api/groups/$id', token: bobToken));
      expect(detail['name'], 'Family');
      expect(detail['key_version'], 1);
      expect(detail['role'], 'member');
      expect((detail['members'] as List).map((m) => (m as Map)['email']).toList(),
          ['alice@x.com', 'bob@x.com']);
    });

    test('a plain member cannot add another member', () async {
      final alice = seedUser('alice@x.com');
      final bob = seedUser('bob@x.com');
      seedUser('carol@x.com');
      final aliceToken = seedToken(alice);
      final bobToken = seedToken(bob);
      final id = await createGroup(aliceToken);
      await h.call('POST', 'api/groups/$id/members',
          token: aliceToken, body: {'email': 'bob@x.com'});

      final r = await h.call('POST', 'api/groups/$id/members',
          token: bobToken, body: {'email': 'carol@x.com'});
      expect(r.statusCode, 403);
    });

    test('adding an unknown email is a 404, re-adding is idempotent', () async {
      final token = seedToken(seedUser('alice@x.com'));
      final id = await createGroup(token);

      expect(
          (await h.call('POST', 'api/groups/$id/members',
                  token: token, body: {'email': 'nobody@x.com'}))
              .statusCode,
          404);

      final bob = seedUser('bob@x.com');
      seedToken(bob);
      for (var i = 0; i < 2; i++) {
        expect(
            (await h.call('POST', 'api/groups/$id/members',
                    token: token, body: {'email': 'bob@x.com'}))
                .statusCode,
            204);
      }
      final detail = await h.json(await h.call('GET', 'api/groups/$id', token: token));
      expect((detail['members'] as List), hasLength(2));
      // Re-adding is not a rotation: the key version must not move.
      expect(detail['key_version'], 1);
    });

    test('outsiders and unknown groups get 404 uniformly (anti-enumeration)', () async {
      final aliceToken = seedToken(seedUser('alice@x.com'));
      final id = await createGroup(aliceToken);
      final outsiderToken = seedToken(seedUser('eve@x.com'));

      expect((await h.call('GET', 'api/groups/$id', token: outsiderToken)).statusCode,
          404);
      expect((await h.call('GET', 'api/groups/9999', token: outsiderToken)).statusCode,
          404);
      expect(
          (await h.call('GET', 'api/groups/9999/vault', token: outsiderToken))
              .statusCode,
          404);
    });

    test('a member can leave; key_version rotates', () async {
      final aliceToken = seedToken(seedUser('alice@x.com'));
      final bob = seedUser('bob@x.com');
      final bobToken = seedToken(bob);
      final id = await createGroup(aliceToken);
      await h.call('POST', 'api/groups/$id/members',
          token: aliceToken, body: {'email': 'bob@x.com'});

      expect(
          (await h.call('DELETE', 'api/groups/$id/members/$bob', token: bobToken))
              .statusCode,
          204);

      final detail = await h.json(await h.call('GET', 'api/groups/$id', token: aliceToken));
      expect(detail['key_version'], 2, reason: 'revocation must rotate K_g');
      expect((detail['members'] as List), hasLength(1));
      expect(await h.jsonList(await h.call('GET', 'api/groups', token: bobToken)),
          isEmpty);
    });

    test('owners remove others; the revocation rotates the key', () async {
      final aliceToken = seedToken(seedUser('alice@x.com'));
      final bob = seedUser('bob@x.com');
      seedToken(bob);
      final id = await createGroup(aliceToken);
      await h.call('POST', 'api/groups/$id/members',
          token: aliceToken, body: {'email': 'bob@x.com'});

      expect(
          (await h.call('DELETE', 'api/groups/$id/members/$bob', token: aliceToken))
              .statusCode,
          204);
      final detail = await h.json(await h.call('GET', 'api/groups/$id', token: aliceToken));
      expect(detail['key_version'], 2);
    });

    test('a member cannot remove someone else', () async {
      final alice = seedUser('alice@x.com');
      final bob = seedUser('bob@x.com');
      final carol = seedUser('carol@x.com');
      final aliceToken = seedToken(alice);
      final bobToken = seedToken(bob);
      seedToken(carol);
      final id = await createGroup(aliceToken);
      for (final email in ['bob@x.com', 'carol@x.com']) {
        await h.call('POST', 'api/groups/$id/members',
            token: aliceToken, body: {'email': email});
      }

      final r = await h.call('DELETE', 'api/groups/$id/members/$carol', token: bobToken);
      expect(r.statusCode, 403);
    });

    test('removing a non-member is a 404', () async {
      final aliceToken = seedToken(seedUser('alice@x.com'));
      final eve = seedUser('eve@x.com');
      seedToken(eve);
      final id = await createGroup(aliceToken);
      expect(
          (await h.call('DELETE', 'api/groups/$id/members/$eve', token: aliceToken))
              .statusCode,
          404);
    });

    test('the oldest remaining member is promoted when the owner leaves',
        () async {
      final alice = seedUser('alice@x.com');
      final bob = seedUser('bob@x.com');
      final carol = seedUser('carol@x.com');
      final aliceToken = seedToken(alice);
      final bobToken = seedToken(bob);
      final carolToken = seedToken(carol);
      final id = await createGroup(aliceToken);
      for (final email in ['bob@x.com', 'carol@x.com']) {
        await h.call('POST', 'api/groups/$id/members',
            token: aliceToken, body: {'email': email});
      }

      expect(
          (await h.call('DELETE', 'api/groups/$id/members/$alice', token: aliceToken))
              .statusCode,
          204);

      final detail = await h.json(await h.call('GET', 'api/groups/$id', token: bobToken));
      expect(detail['role'], 'owner');
      final carols = await h.json(await h.call('GET', 'api/groups/$id', token: carolToken));
      expect(carols['role'], 'member');
    });

    test('a group whose last member leaves is deleted', () async {
      final alice = seedUser('alice@x.com');
      final aliceToken = seedToken(alice);
      final id = await createGroup(aliceToken);

      expect(
          (await h.call('DELETE', 'api/groups/$id/members/$alice', token: aliceToken))
              .statusCode,
          204);
      expect((await h.call('GET', 'api/groups/$id', token: aliceToken)).statusCode, 404);
      expect(h.db.groupById(id), isNull);
      expect(h.db.getGroupVault(id), isNull);
    });

    test('deleting an account removes the groups it leaves behind', () async {
      final alice = seedUser('alice@x.com');
      final aliceToken = seedToken(alice);
      final bob = seedUser('bob@x.com');
      final bobToken = seedToken(bob);
      final id = await createGroup(aliceToken);
      await h.call('POST', 'api/groups/$id/members',
          token: aliceToken, body: {'email': 'bob@x.com'});
      await h.call('PUT', 'api/groups/$id/vault',
          token: bobToken,
          body: {
            'blob': base64.encode([1, 2, 3]),
            'version': 1,
            'timestamp': now,
            'checksum': 'c1',
          });

      h.db.deleteUser(bob);
      // alice is still there: the group survives.
      expect(h.db.groupById(id), isNotNull);
      h.db.deleteUser(alice);
      // Nobody left: group and blob are gone.
      expect(h.db.groupById(id), isNull);
      expect(h.db.getGroupVault(id), isNull);
    });

    test('purgeStaleUsers also drops the groups left empty', () async {
      final alice = seedUser('alice@x.com');
      final id = await createGroup(seedToken(alice));
      h.db.purgeStaleUsers(now + 1000);
      expect(h.db.groupById(id), isNull);
    });
  });

  group('group vault (same protocol as the personal vault)', () {
    Future<Map<String, dynamic>> push(String token, int id,
        {int version = 1,
        int? timestamp,
        String checksum = 'c1',
        List<int> blob = const [1, 2, 3]}) async {
      final r = await h.call('PUT', 'api/groups/$id/vault',
          token: token,
          body: {
            'blob': base64.encode(blob),
            'version': version,
            'timestamp': timestamp ?? now,
            'checksum': checksum,
          });
      final body = await h.json(r);
      return {'status': r.statusCode, ...body};
    }

    test('404 while empty, then push and pull', () async {
      final token = seedToken(seedUser('alice@x.com'));
      final id = await createGroup(token);

      expect((await h.call('GET', 'api/groups/$id/vault', token: token)).statusCode,
          404);

      final pushed = await push(token, id, blob: [1, 2, 3, 4]);
      expect(pushed['status'], 200);
      expect(pushed['stored'], isTrue);

      final pulled = await h.json(await h.call('GET', 'api/groups/$id/vault', token: token));
      expect(base64.decode(pulled['blob'] as String), [1, 2, 3, 4]);
      expect(pulled['version'], 1);
      expect(pulled['timestamp'], greaterThanOrEqualTo(now),
          reason: 'server-assigned, not the client\'s');
      expect(pulled['checksum'], 'c1');
    });

    test('a member pushes too (no per-entry permission)', () async {
      final aliceToken = seedToken(seedUser('alice@x.com'));
      final bobToken = seedToken(seedUser('bob@x.com'));
      final id = await createGroup(aliceToken);
      await h.call('POST', 'api/groups/$id/members',
          token: aliceToken, body: {'email': 'bob@x.com'});

      expect((await push(bobToken, id, blob: [9, 9]))['status'], 200);
      final pulled = await h.json(await h.call('GET', 'api/groups/$id/vault',
          token: aliceToken));
      expect(base64.decode(pulled['blob'] as String), [9, 9]);
    });

    test('a push with an OLD client timestamp is accepted (server clock wins)',
        () async {
      final token = seedToken(seedUser('alice@x.com'));
      final id = await createGroup(token);
      final first = await push(token, id, version: 2, timestamp: now + 1000, blob: [7]);

      // A member whose clock lags behind the stored timestamp pushes: the
      // push is accepted (last write wins, ordered by the server) and the
      // server timestamp stays monotonic.
      final stale = await push(token, id, version: 1, timestamp: now, blob: [1]);
      expect(stale['status'], 200);
      expect(stale['stored'], isTrue);
      expect(stale['timestamp'], greaterThan(first['timestamp'] as int),
          reason: 'monotonic, independent of the client clock');

      final pulled = await h.json(await h.call('GET', 'api/groups/$id/vault', token: token));
      expect(base64.decode(pulled['blob'] as String), [1],
          reason: 'the last push wins');
    });

    test('rejects an oversized blob (8 MiB cap)', () async {
      final token = seedToken(seedUser('alice@x.com'));
      final id = await createGroup(token);
      final pushed = await push(token, id, blob: Uint8List(8 * 1024 * 1024 + 1));
      expect(pushed['status'], 413);
    });

    test('rejects a malformed payload', () async {
      final token = seedToken(seedUser('alice@x.com'));
      final id = await createGroup(token);
      expect((await h.call('PUT', 'api/groups/$id/vault', token: token, body: {}))
          .statusCode, 400);
      expect(
          (await h.call('PUT', 'api/groups/$id/vault',
                  token: token,
                  body: {
                    'blob': 'not base64!!',
                    'version': 1,
                    'timestamp': now,
                    'checksum': 'c',
                  }))
              .statusCode,
          400);
      // A far-future client timestamp is no longer rejected: the client
      // clock is not trusted, the server assigns its own.
      final future = await push(token, id, timestamp: now + 3600 * 1000);
      expect(future['status'], 200);
      expect(future['timestamp'], lessThan(now + 3600 * 1000));
    });

    test('a non-member can neither read nor write the blob', () async {
      final aliceToken = seedToken(seedUser('alice@x.com'));
      final id = await createGroup(aliceToken);
      await push(aliceToken, id);
      final eveToken = seedToken(seedUser('eve@x.com'));

      expect((await h.call('GET', 'api/groups/$id/vault', token: eveToken)).statusCode,
          404);
      expect((await push(eveToken, id))['status'], 404);
    });

    test('meta: same state as the blob, without the blob', () async {
      final token = seedToken(seedUser('alice@x.com'));
      final id = await createGroup(token);
      expect(
          (await h.call('GET', 'api/groups/$id/vault/meta', token: token))
              .statusCode,
          404);

      await push(token, id, version: 3, blob: [1, 2, 3, 4, 5]);

      final meta = await h.json(
          await h.call('GET', 'api/groups/$id/vault/meta', token: token));
      expect(meta['version'], 3);
      expect(meta['timestamp'], greaterThanOrEqualTo(now),
          reason: 'server-assigned, not the client\'s');
      expect(meta['checksum'], 'c1');
      expect(meta['size'], 5);
      expect(meta.containsKey('blob'), isFalse,
          reason: 'the meta endpoint must not ship the envelope');
    });

    test('meta: a non-member gets the same 404 as for the blob', () async {
      final aliceToken = seedToken(seedUser('alice@x.com'));
      final id = await createGroup(aliceToken);
      await push(aliceToken, id);
      final eveToken = seedToken(seedUser('eve@x.com'));
      expect(
          (await h.call('GET', 'api/groups/$id/vault/meta', token: eveToken))
              .statusCode,
          404);
    });
  });

  group('sealed group key (K_g for the member\'s other devices)', () {
    /// A seal is opaque here: any small payload stands for the 118-byte blob
    /// a client produces (`GroupKeySeal` in core).
    String seal(int n) => base64.encode(Uint8List.fromList(List.filled(n, 7)));

    Map<String, dynamic>? maybeJson(String text) {
      try {
        return jsonDecode(text) as Map<String, dynamic>;
      } on FormatException {
        return null;
      }
    }

    Future<Map<String, dynamic>> putKey(String token, int id,
        {int keyVersion = 1, Object? sealedKey}) async {
      final r = await h.call('PUT', 'api/groups/$id/key',
          token: token,
          body: {
            'key_version': keyVersion,
            'sealed_key': sealedKey ?? seal(118),
          });
      final text = await r.readAsString();
      return {'status': r.statusCode, ...?maybeJson(text)};
    }

    test('a member stores its seal and reads it back unchanged', () async {
      final token = seedToken(seedUser('alice@x.com'));
      final id = await createGroup(token);

      // Nothing stored yet: the device must fall back to the QR code.
      expect(
          (await h.call('GET', 'api/groups/$id/key', token: token)).statusCode,
          404);

      final put = await putKey(token, id);
      expect(put['status'], 200);
      expect(put['stored'], isTrue);
      expect(put['key_version'], 1);

      final got = await h.json(await h.call('GET', 'api/groups/$id/key', token: token));
      expect(got['key_version'], 1);
      expect(got['sealed_key'], seal(118),
          reason: 'the server stores the blob verbatim (it cannot read it)');
    });

    test('the seal is per member: another account reads nothing', () async {
      final aliceToken = seedToken(seedUser('alice@x.com'));
      final bobToken = seedToken(seedUser('bob@x.com'));
      final eveToken = seedToken(seedUser('eve@x.com'));
      final id = await createGroup(aliceToken);
      await h.call('POST', 'api/groups/$id/members',
          token: aliceToken, body: {'email': 'bob@x.com'});
      await putKey(aliceToken, id);

      // Bob is a member but has no seal of his own: Alice's is not his to
      // read (it is sealed with *her* vault key anyway).
      expect(
          (await h.call('GET', 'api/groups/$id/key', token: bobToken)).statusCode,
          404);
      // Bob may store his own without touching Alice's.
      expect((await putKey(bobToken, id))['status'], 200);
      final aliceSeal =
          await h.json(await h.call('GET', 'api/groups/$id/key', token: aliceToken));
      expect(aliceSeal['sealed_key'], seal(118));

      // A non-member gets the same 404 as for the blob (no oracle).
      expect(
          (await h.call('GET', 'api/groups/$id/key', token: eveToken)).statusCode,
          404);
      expect((await putKey(eveToken, id))['status'], 404);
      expect((await h.call('GET', 'api/groups/$id/key')).statusCode, 401);
    });

    test('a key rotation drops every seal and refuses a stale one', () async {
      final aliceToken = seedToken(seedUser('alice@x.com'));
      final bob = seedUser('bob@x.com');
      final bobToken = seedToken(bob);
      final id = await createGroup(aliceToken);
      await h.call('POST', 'api/groups/$id/members',
          token: aliceToken, body: {'email': 'bob@x.com'});
      await putKey(aliceToken, id);
      await putKey(bobToken, id);

      // Bob leaves: `key_version` becomes 2, and the seals describe the old
      // K_g — a device reading one would fail to open the vault.
      expect(
          (await h.call('DELETE', 'api/groups/$id/members/$bob',
                  token: aliceToken))
              .statusCode,
          204);
      final detail = await h.json(await h.call('GET', 'api/groups/$id', token: aliceToken));
      expect(detail['key_version'], 2);
      expect(
          (await h.call('GET', 'api/groups/$id/key', token: aliceToken)).statusCode,
          404,
          reason: 'the rotated seal must not be served');

      // Stale version refused; the current one accepted.
      expect((await putKey(aliceToken, id, keyVersion: 1))['status'], 409);
      expect((await putKey(aliceToken, id, keyVersion: 2))['status'], 200);
      final got = await h.json(await h.call('GET', 'api/groups/$id/key', token: aliceToken));
      expect(got['key_version'], 2);
    });

    test('a re-store replaces the previous seal', () async {
      final token = seedToken(seedUser('alice@x.com'));
      final id = await createGroup(token);

      await putKey(token, id, sealedKey: seal(60));
      await putKey(token, id, sealedKey: seal(118));

      final got = await h.json(await h.call('GET', 'api/groups/$id/key', token: token));
      expect(got['sealed_key'], seal(118));
      expect(h.db.countGroupMemberKeys(id), 1);
    });

    test('rejects a malformed seal', () async {
      final token = seedToken(seedUser('alice@x.com'));
      final id = await createGroup(token);

      expect(
          (await h.call('PUT', 'api/groups/$id/key',
                  token: token, body: {'sealed_key': seal(118)}))
              .statusCode,
          400,
          reason: 'key_version missing');
      expect(
          (await h.call('PUT', 'api/groups/$id/key',
                  token: token, body: {'key_version': 1}))
              .statusCode,
          400,
          reason: 'sealed_key missing');
      expect((await putKey(token, id, sealedKey: 'not base64!'))['status'], 400);
      expect((await putKey(token, id, sealedKey: ''))['status'], 400);
      expect((await putKey(token, id, sealedKey: seal(4097)))['status'], 413);
      expect(
          (await h.call('GET', 'api/groups/$id/key', token: token)).statusCode,
          404,
          reason: 'nothing was stored by the rejected attempts');
    });

    test('audit lines carry no key material', () async {
      final token = seedToken(seedUser('alice@x.com'));
      final id = await createGroup(token);
      await putKey(token, id);
      await h.call('GET', 'api/groups/$id/key', token: token);

      expect(
          audit.any(
              (l) => l.contains('GROUP_KEY_PUSH') && l.contains('size=118B')),
          isTrue);
      expect(audit.any((l) => l.contains('GROUP_KEY_PULL')), isTrue);
      // Neither the blob nor its base64 shows up in the log.
      expect(audit.any((l) => l.contains(seal(118))), isFalse);
      expect(audit.any((l) => l.contains('BwcH')), isFalse);
    });
  });

  group('housekeeping', () {
    test('purges inactive groups', () async {
      final token = seedToken(seedUser('alice@x.com'));
      final id = await createGroup(token);
      // Seuil pris **après** la création, pas le `now` du début de `main` :
      // celui-ci précédait la création de plus d'une seconde dès que la suite
      // ralentissait, et le groupe (créé entre-temps) n'était plus purgé.
      final created = DateTime.now().millisecondsSinceEpoch;
      expect(h.db.purgeStaleGroups(created + 1000), 1);
      expect(h.db.groupById(id), isNull);
    });

    test('group activity postpones the purge', () {
      // DB-level and clock-free: creation stamps `last_activity_at = now`,
      // a push stamps it at the server time it is given.
      final userId = seedUser('alice@x.com');
      final id = h.db.createGroup('Family', userId, now);

      h.db.putGroupVault(id, Uint8List.fromList([1]), 1, 'c', now + 5000);

      expect(h.db.purgeStaleGroups(now + 1000), 0,
          reason: 'a push moves last_activity_at forward');
      expect(h.db.purgeStaleGroups(now + 6000), 1);
    });

    test('audit lines carry no content', () async {
      final token = seedToken(seedUser('alice@x.com'));
      final id = await createGroup(token, 'Family');
      await h.call('POST', 'api/groups/$id/members',
          token: token, body: {'email': 'missing@x.com'});

      expect(audit.any((l) => l.contains('GROUP_CREATE') && l.contains('Family')),
          isTrue);
      expect(audit.any((l) => l.contains('GROUP_JOIN') && l.contains('404')), isTrue);
      expect(audit.any((l) => l.contains('alice@x.com')), isTrue);
    });
  });
}
